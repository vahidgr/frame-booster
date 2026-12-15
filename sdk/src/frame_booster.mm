#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "frame_booster.hpp"
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <stdexcept>
#include <sstream>
#include <vector>
#include <unistd.h>

#ifndef FB_FFMPEG_PATH
#define FB_FFMPEG_PATH "ffmpeg"
#endif
#ifndef FB_FFPROBE_PATH
#define FB_FFPROBE_PATH "ffprobe"
#endif
#ifndef FB_METALLIB_PATH
#define FB_METALLIB_PATH ""
#endif

namespace framebooster {
namespace {
struct SearchParams { uint32_t width, height; int32_t radius; uint32_t block, baseX, baseY; };
struct WarpParams { uint32_t width, height, block, blocksX, baseX, baseY; float t; };
std::mutex gpuWorkMutex;
std::string quote(const std::string& s) { std::string q="'"; for(char c:s) q += c=='\'' ? "'\\''" : std::string(1,c); return q+"'"; }
std::string executable(const char* configured, const char* name) {
    std::vector<std::string> candidates;
    if(configured && *configured) candidates.emplace_back(configured);
    candidates.emplace_back(std::string("/opt/homebrew/bin/")+name);
    candidates.emplace_back(std::string("/usr/local/bin/")+name);
    if(const char* path=std::getenv("PATH")) {
        std::istringstream paths(path); std::string directory;
        while(std::getline(paths,directory,':')) if(!directory.empty()) candidates.push_back(directory+"/"+name);
    }
    for(const auto& candidate:candidates) if(access(candidate.c_str(),X_OK)==0) return candidate;
    throw std::runtime_error(std::string("Could not find ")+name+". Install FFmpeg and make it available in /opt/homebrew/bin or /usr/local/bin.");
}
std::string capture(const std::string& cmd) {
    FILE* p=popen(cmd.c_str(), "r"); if(!p) throw std::runtime_error("Could not start ffprobe");
    std::string s; char b[256]; while(fgets(b,sizeof b,p)) s+=b;
    if(pclose(p)!=0) throw std::runtime_error("ffprobe failed: "+s); return s;
}
uint64_t read_frame(FILE* f, std::vector<uint8_t>& v) {
    size_t n=fread(v.data(),1,v.size(),f); if(n==0 && feof(f)) return 0;
    if(n!=v.size()) throw std::runtime_error("Truncated frame from ffmpeg"); return 1;
}
}

Result interpolate_video(const std::string& input, const std::string& output, const Options& opt, const ProgressCallback& progress) {
    if(opt.inserts<1 || opt.inserts>8) throw std::invalid_argument("inserts must be between 1 and 8");
    if(opt.search_radius<1 || opt.search_radius>64) throw std::invalid_argument("search_radius must be between 1 and 64");
    // Keep multiple SDK calls from competing for the GPU at the same time.
    std::lock_guard<std::mutex> gpuWorkLock(gpuWorkMutex);
    const std::string ffmpeg=executable(FB_FFMPEG_PATH,"ffmpeg"), ffprobe=executable(FB_FFPROBE_PATH,"ffprobe");
    std::string probe=capture(quote(ffprobe)+" -v error -select_streams v:0 -show_entries stream=width,height,r_frame_rate,duration:format=duration -of default=noprint_wrappers=1 "+quote(input));
    unsigned w=0,h=0; std::string rate; double duration=0; std::istringstream lines(probe); std::string line;
    while(std::getline(lines,line)) { auto pos=line.find('='); if(pos==line.npos) continue; auto k=line.substr(0,pos),v=line.substr(pos+1); if(k=="width") w=static_cast<unsigned>(std::stoul(v)); else if(k=="height") h=static_cast<unsigned>(std::stoul(v)); else if(k=="r_frame_rate") rate=v; else if(k=="duration" && v!="N/A") { try { duration=std::stod(v); } catch(...) {} } }
    if(!w||!h) throw std::runtime_error("Input has no readable video stream");
    auto slash=rate.find('/'); double fps=slash==rate.npos?std::stod(rate):std::stod(rate.substr(0,slash))/std::stod(rate.substr(slash+1));
    if(fps<=0) throw std::runtime_error("Invalid source frame rate");
    const uint64_t estimatedFrames=duration>0?uint64_t(duration*fps+0.5):0;
    id<MTLDevice> device=MTLCreateSystemDefaultDevice(); if(!device) throw std::runtime_error("No Metal GPU is available");
    NSError* error=nil; NSString* libPath=[[NSBundle mainBundle] pathForResource:@"default" ofType:@"metallib"];
    if(!libPath && std::strlen(FB_METALLIB_PATH)) libPath=[NSString stringWithUTF8String:FB_METALLIB_PATH];
    if(!libPath) throw std::runtime_error("Could not find the Metal shader library in the app bundle");
    id<MTLLibrary> lib=[device newLibraryWithURL:[NSURL fileURLWithPath:libPath] error:&error];
    if(!lib) throw std::runtime_error(std::string("Could not load Metal library: ")+[[error localizedDescription] UTF8String]);
    id<MTLFunction> flowFn=[lib newFunctionWithName:@"estimate_flow"], midFn=[lib newFunctionWithName:@"make_middle"];
    id<MTLComputePipelineState> flowPSO=[device newComputePipelineStateWithFunction:flowFn error:&error];
    id<MTLComputePipelineState> midPSO=[device newComputePipelineStateWithFunction:midFn error:&error];
    if(!flowPSO||!midPSO) throw std::runtime_error("Could not create Metal pipelines");
    id<MTLCommandQueue> queue=[device newCommandQueue];
    size_t bytes=size_t(w)*h*4; constexpr uint32_t block=8; uint32_t nx=(w+block-1)/block, ny=(h+block-1)/block; size_t flowBytes=size_t(nx)*ny*sizeof(float)*2;
    id<MTLBuffer> a=[device newBufferWithLength:bytes options:MTLResourceStorageModeShared], b=[device newBufferWithLength:bytes options:MTLResourceStorageModeShared], m=[device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> f=[device newBufferWithLength:flowBytes options:MTLResourceStorageModeShared], r=[device newBufferWithLength:flowBytes options:MTLResourceStorageModeShared];
    std::string dec=quote(ffmpeg)+" -v error -i "+quote(input)+" -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt rgba -";
    FILE* in=popen(dec.c_str(),"r"); if(!in) throw std::runtime_error("Could not start ffmpeg decoder");
    std::string enc=quote(ffmpeg)+" -y -v error -f rawvideo -pixel_format rgba -video_size "+std::to_string(w)+"x"+std::to_string(h)+" -framerate "+std::to_string(fps*(opt.inserts+1))+" -i - -i "+quote(input)+" -map 0:v:0 -map '1:a?' -map '1:s?' -c:a copy -c:s copy -c:v "+quote(opt.encoder)+" -preset medium -crf "+quote(opt.quality)+" -pix_fmt yuv420p -f matroska "+quote(output);
    FILE* out=popen(enc.c_str(),"w"); if(!out) { pclose(in); throw std::runtime_error("Could not start ffmpeg encoder"); }
    Result result{w,h,fps,fps*(opt.inserts+1),0,0}; std::vector<uint8_t> frame(bytes);
    auto write=[&](const void* p){ if(fwrite(p,1,bytes,out)!=bytes) throw std::runtime_error("Failed writing encoded frame"); result.output_frames++; };
    // Each dispatch is one threadgroup; Metal executes these compute commands in order.
    auto search=[&](id<MTLBuffer> src,id<MTLBuffer> dst,id<MTLBuffer> flow){
        SearchParams sp{w,h,opt.search_radius,block,0,0}; id<MTLCommandBuffer> cb=[queue commandBuffer]; id<MTLComputeCommandEncoder> ce=[cb computeCommandEncoder];
        [ce setComputePipelineState:flowPSO]; [ce setBuffer:src offset:0 atIndex:0]; [ce setBuffer:dst offset:0 atIndex:1]; [ce setBuffer:flow offset:0 atIndex:2];
        const MTLSize tg=MTLSizeMake(8,8,1);
        for(uint32_t y=0;y<ny;y+=8) for(uint32_t x=0;x<nx;x+=8) {
            sp.baseX=x; sp.baseY=y; [ce setBytes:&sp length:sizeof(sp) atIndex:3];
            MTLSize grid=MTLSizeMake(std::min(8u,nx-x),std::min(8u,ny-y),1); [ce dispatchThreads:grid threadsPerThreadgroup:tg];
        }
        [ce endEncoding]; [cb commit]; [cb waitUntilCompleted];
    };
    try {
        if(!read_frame(in,frame)) throw std::runtime_error("Input video contains no frames"); memcpy([a contents],frame.data(),bytes); result.input_frames++; write([a contents]); if(progress) progress(result.input_frames,estimatedFrames);
        while(read_frame(in,frame)) {
            memcpy([b contents],frame.data(),bytes); result.input_frames++; if(progress) progress(result.input_frames,estimatedFrames); search(a,b,f); search(b,a,r);
            for(unsigned k=1;k<=opt.inserts;k++) {
                WarpParams wp{w,h,block,nx,0,0,float(k)/float(opt.inserts+1)}; id<MTLCommandBuffer> cb=[queue commandBuffer]; id<MTLComputeCommandEncoder> ce=[cb computeCommandEncoder];
                [ce setComputePipelineState:midPSO]; [ce setBuffer:a offset:0 atIndex:0]; [ce setBuffer:b offset:0 atIndex:1]; [ce setBuffer:f offset:0 atIndex:2]; [ce setBuffer:r offset:0 atIndex:3]; [ce setBuffer:m offset:0 atIndex:4];
                const MTLSize tg=MTLSizeMake(16,16,1);
                for(uint32_t y=0;y<h;y+=16) for(uint32_t x=0;x<w;x+=16) {
                    wp.baseX=x; wp.baseY=y; [ce setBytes:&wp length:sizeof(wp) atIndex:5];
                    MTLSize grid=MTLSizeMake(std::min(16u,w-x),std::min(16u,h-y),1); [ce dispatchThreads:grid threadsPerThreadgroup:tg];
                }
                [ce endEncoding]; [cb commit]; [cb waitUntilCompleted]; write([m contents]);
            }
            write([b contents]); memcpy([a contents],[b contents],bytes);
        }
    } catch(...) { pclose(in); pclose(out); throw; }
    int di=pclose(in), eo=pclose(out); if(di!=0||eo!=0) throw std::runtime_error("ffmpeg decode or encode failed"); return result;
}
}
