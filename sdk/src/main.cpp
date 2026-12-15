#include "frame_booster.hpp"
#include <iostream>
#include <stdexcept>

int main(int argc,char** argv) {
    if(argc<3 || argc>4) { std::cerr<<"Usage: frame-booster-cli INPUT OUTPUT.mkv|OUTPUT.mp4 [INSERTS]\n"; return 2; }
    try {
        framebooster::Options options; if(argc==4) options.inserts=std::stoul(argv[3]);
        auto r=framebooster::interpolate_video(argv[1],argv[2],options);
        std::cout<<r.width<<"x"<<r.height<<", "<<r.input_fps<<" -> "<<r.output_fps<<" fps; "<<r.input_frames<<" -> "<<r.output_frames<<" frames\n";
    } catch(const std::exception& e) { std::cerr<<"frame-booster: "<<e.what()<<"\n"; return 1; }
}
