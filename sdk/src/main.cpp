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
        if(*it=="--classical") { options.method=framebooster::Method::Classical; it=args.erase(it); }
        else if(*it=="--learned") { options.method=framebooster::Method::Learned; it=args.erase(it); }
        else if(*it=="--hybrid") { options.method=framebooster::Method::Hybrid; it=args.erase(it); }
        else if(*it=="--ensemble") { options.method=framebooster::Method::Ensemble; it=args.erase(it); }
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
        else if(*it=="--amt") {
            auto value=std::next(it);
            if(value==args.end()) { std::cerr<<"frame-booster: --amt needs a path\n"; return 2; }
            options.amt_model_path=*value;
            it=args.erase(it, std::next(value));
        }
        else if(*it=="--model") {
            auto value=std::next(it);
            if(value==args.end()) { std::cerr<<"frame-booster: --model needs a path\n"; return 2; }
            options.model_path=*value;
            it=args.erase(it, std::next(value));
        }
        else if(*it=="--reference") {
            auto value=std::next(it);
            if(value==args.end()) { std::cerr<<"frame-booster: --reference needs a file\n"; return 2; }
            options.reference_path=*value;
            it=args.erase(it, std::next(value));
        }
        else ++it;
    }
    if(args.size()<2 || args.size()>3) { std::cerr<<"Usage: frame-booster-cli [--ensemble|--hybrid|--learned|--classical] [--lossless] [--model PATH] [--amt PATH] [--reference REF.mkv|REF.mp4] INPUT OUTPUT.mkv|OUTPUT.mp4 [INSERTS]\n"; return 2; }
    try {
        if(args.size()==3) options.inserts=std::stoul(args[2]);
        auto r=framebooster::interpolate_video(args[0],args[1],options);
        std::cout<<r.width<<"x"<<r.height<<", "<<r.input_fps<<" -> "<<r.output_fps<<" fps; "<<r.input_frames<<" -> "<<r.output_frames<<" frames ("<<(options.method==framebooster::Method::Ensemble?(r.amt?"ensemble":"hybrid"):options.method==framebooster::Method::Hybrid?"hybrid":(r.learned?"learned":"classical"))<<")\n";
        if(r.has_psnr) {
            std::cout<<std::fixed<<std::setprecision(2)
                     <<"PSNR (interpolated frames vs reference): "<<r.psnr_mean_interpolated<<" dB, min "<<r.psnr_min_interpolated
                     <<" dB; all frames mean "<<r.psnr_mean_all<<" dB\n";
        } else if(!options.reference_path.empty()) {
            std::cout<<"PSNR not computed: the reference must match the output size and have at least as many frames\n";
        }
    } catch(const std::exception& e) { std::cerr<<"frame-booster: "<<e.what()<<"\n"; return 1; }
}
