#include "frame_booster.hpp"
#include <iomanip>
#include <iterator>
#include <iostream>
#include <vector>
#include <stdexcept>

int main(int argc,char** argv) {
    std::vector<std::string> args(argv + 1, argv + argc);
    framebooster::Options options;
    for(auto it=args.begin(); it!=args.end();) {
        if(*it=="--classical") { it=args.erase(it); }
        else if(*it=="--lossless") { options.lossless=true; it=args.erase(it); }
        else if(*it=="--encoder-params") {
            auto value=std::next(it);
            if(value==args.end()) { std::cerr<<"frame-booster: --encoder-params needs a value\n"; return 2; }
            options.encoder_params=*value;
            it=args.erase(it, std::next(value));
        }
        else if(*it=="--encoder" || *it=="--preset" || *it=="--crf") {
            auto value=std::next(it);
            if(value==args.end()) { std::cerr<<"frame-booster: "<<*it<<" needs a value\n"; return 2; }
            if(*it=="--encoder") options.encoder=*value;
            else if(*it=="--preset") options.preset=*value;
            else options.quality=*value;
            it=args.erase(it, std::next(value));
        }
        else if(*it=="--reference") {
            auto value=std::next(it);
            if(value==args.end()) { std::cerr<<"frame-booster: --reference needs a file\n"; return 2; }
            options.reference_path=*value;
            it=args.erase(it, std::next(value));
        }
        else if(it->rfind("--", 0)==0) { std::cerr<<"frame-booster: unknown option "<<*it<<"\n"; return 2; }
        else ++it;
    }
    if(args.size()<2 || args.size()>3) { std::cerr<<"Usage: frame-booster-cli [--lossless] [--encoder NAME] [--preset NAME] [--crf N] [--encoder-params P] [--reference REF] INPUT OUTPUT [INSERTS]\n"; return 2; }
    try {
        if(args.size()==3) options.inserts=std::stoul(args[2]);
        auto r=framebooster::interpolate_video(args[0],args[1],options);
        std::cout<<r.width<<"x"<<r.height<<", "<<r.input_fps<<" -> "<<r.output_fps<<" fps; "<<r.input_frames<<" -> "<<r.output_frames<<" frames (classical)\n";
        if(r.has_psnr) {
            std::cout<<std::fixed<<std::setprecision(2)
                     <<"PSNR (interpolated frames vs reference): "<<r.psnr_mean_interpolated<<" dB, min "<<r.psnr_min_interpolated
                     <<" dB; all frames mean "<<r.psnr_mean_all<<" dB\n";
        } else if(!options.reference_path.empty()) {
            std::cout<<"PSNR not computed: the reference must match the output size and have at least as many frames\n";
        }
    } catch(const std::exception& e) { std::cerr<<"frame-booster: "<<e.what()<<"\n"; return 1; }
}
