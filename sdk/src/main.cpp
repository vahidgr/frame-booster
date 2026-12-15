#include "frame_booster.hpp"
#include <iostream>
#include <vector>
#include <stdexcept>

int main(int argc,char** argv) {
    std::vector<std::string> args(argv + 1, argv + argc);
    framebooster::Options options;
    for(auto it=args.begin(); it!=args.end();) {
        if(*it=="--classical") { options.method=framebooster::Method::Classical; it=args.erase(it); }
        else ++it;
    }
    if(args.size()<2 || args.size()>3) { std::cerr<<"Usage: frame-booster-cli [--classical] INPUT OUTPUT.mkv|OUTPUT.mp4 [INSERTS]\n"; return 2; }
    try {
        if(args.size()==3) options.inserts=std::stoul(args[2]);
        auto r=framebooster::interpolate_video(args[0],args[1],options);
        std::cout<<r.width<<"x"<<r.height<<", "<<r.input_fps<<" -> "<<r.output_fps<<" fps; "<<r.input_frames<<" -> "<<r.output_frames<<" frames ("<<(r.learned?"learned":"classical")<<")\n";
    } catch(const std::exception& e) { std::cerr<<"frame-booster: "<<e.what()<<"\n"; return 1; }
}
