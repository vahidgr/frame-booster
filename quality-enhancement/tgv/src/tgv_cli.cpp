// tgv-restore: the restoration of an HEVC stream decoded by the patched libavcodec (milestone 6, SPEC.md section 3).
//
//   tgv-restore INPUT OUTPUT [--dump DIR] [--frames N] [--iterations N]
//
// INPUT: an HEVC stream the patched decoder reads (10-bit 4:2:0). OUTPUT: the restored stream, encoded by ffmpeg
// (libx265 Main10, crf 18, aq-mode 3, the settings of the gate's V3 variant). Chroma is copied from the decoder.
// --dump DIR: also writes DIR/restored.yuv (raw yuv420p10le, the frames as encoded before the encoder) and DIR/stats.txt.
// --frames N: restore the first N pictures only. --iterations N: cap of the solver (SPEC default 300).
//
// Exit status: 0 on success, 1 on error (message on stderr).
#include <sys/stat.h>
#include <sys/wait.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "decoder_source.h"
#include "dither.h"
#include "residual.h"
#include "restore.h"

using namespace tgv;

namespace {

std::string shell_quote(const std::string &s)
{
    std::string out = "'";
    for (char ch : s) {
        if (ch == '\'')
            out += "'\\''";
        else
            out += ch;
    }
    return out + "'";
}

bool put16(std::FILE *f, const std::vector<uint16_t> &v)
{
    std::vector<uint8_t> bytes(v.size() * 2);
    for (size_t i = 0; i < v.size(); i++) {
        bytes[2 * i] = static_cast<uint8_t>(v[i] & 0xff);
        bytes[2 * i + 1] = static_cast<uint8_t>(v[i] >> 8);
    }
    return std::fwrite(bytes.data(), 1, bytes.size(), f) == bytes.size();
}

void usage()
{
    std::fprintf(stderr, "usage: tgv-restore INPUT OUTPUT [--dump DIR] [--frames N] [--iterations N]\n");
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc < 3) {
        usage();
        return 1;
    }
    const std::string input = argv[1], output = argv[2];
    std::string dump_dir;
    long max_frames = -1;
    RestoreOptions opt;
    for (int i = 3; i < argc; i++) {
        const std::string a = argv[i];
        if (a == "--dump" && i + 1 < argc)
            dump_dir = argv[++i];
        else if (a == "--frames" && i + 1 < argc)
            max_frames = std::atol(argv[++i]);
        else if (a == "--iterations" && i + 1 < argc)
            opt.max_iterations = std::atoi(argv[++i]);
        else {
            usage();
            return 1;
        }
    }

    DecoderSource src;
    std::string err;
    if (!src.open(input, false, err)) {
        std::fprintf(stderr, "tgv-restore: %s\n", err.c_str());
        return 1;
    }
    if (src.bit_depth() != 10) {
        std::fprintf(stderr, "tgv-restore: 10-bit input required\n");
        return 1;
    }
    const int W = src.width(), H = src.height();

    std::FILE *dump = nullptr, *stats = nullptr;
    if (!dump_dir.empty()) {
        mkdir(dump_dir.c_str(), 0755);
        dump = std::fopen((dump_dir + "/restored.yuv").c_str(), "wb");
        stats = std::fopen((dump_dir + "/stats.txt").c_str(), "w");
        if (!dump || !stats) {
            std::fprintf(stderr, "tgv-restore: cannot write to %s\n", dump_dir.c_str());
            return 1;
        }
        std::fprintf(stats, "# index delta_median h_blocks s_blocks iterations rms_change mean_abs_change\n");
    }
    const std::string cmd = "ffmpeg -v error -y -f rawvideo -pix_fmt yuv420p10le -s " + std::to_string(W) + "x" +
                            std::to_string(H) + " -r " + src.frame_rate() +
                            " -i - -c:v libx265 -preset medium -crf 18 -x265-params aq-mode=3 -pix_fmt yuv420p10le " +
                            shell_quote(output);
    std::FILE *enc = popen(cmd.c_str(), "w");
    if (!enc) {
        std::fprintf(stderr, "tgv-restore: cannot start ffmpeg\n");
        return 1;
    }

    long frames = 0;
    bool ok = true;
    while (max_frames < 0 || frames < max_frames) {
        DecodedPicture pic;
        if (!src.next(pic, err)) {
            if (!err.empty()) {
                std::fprintf(stderr, "tgv-restore: %s\n", err.c_str());
                ok = false;
            }
            break;
        }
        if (!pic.pk.has_resid && !fill_residual(pic.pk)) {
            std::fprintf(stderr, "tgv-restore: residual failed at picture %ld\n", pic.index);
            ok = false;
            break;
        }
        std::vector<float> luma;
        RestoreStats st;
        if (!restore_luma(pic, opt, luma, st)) {
            std::fprintf(stderr, "tgv-restore: restoration failed at picture %ld\n", pic.index);
            ok = false;
            break;
        }
        std::vector<uint16_t> y;
        dither_luma(luma, W, H, 10, y);
        if (!(put16(enc, y) && put16(enc, pic.cb) && put16(enc, pic.cr))) {
            std::fprintf(stderr, "tgv-restore: the encoder stopped accepting frames\n");
            ok = false;
            break;
        }
        if (dump) {
            if (!(put16(dump, y) && put16(dump, pic.cb) && put16(dump, pic.cr))) {
                std::fprintf(stderr, "tgv-restore: the dump stopped accepting frames\n");
                ok = false;
                break;
            }
            std::fprintf(stats, "%ld %.6g %d %d %d %.6g %.6g\n", pic.index, st.delta_median, st.h_blocks, st.s_blocks,
                         st.iterations, st.rms_change, st.mean_abs_change);
        }
        frames++;
    }
    const int rc = pclose(enc);
    if (dump) {
        std::fclose(dump);
        std::fclose(stats);
    }
    const int encoder_status = WIFEXITED(rc) ? WEXITSTATUS(rc) : -1;
    if (!ok || encoder_status != 0) {
        std::fprintf(stderr, "tgv-restore: encoding failed (ffmpeg status %d)\n", encoder_status);
        return 1;
    }
    std::printf("tgv-restore: %ld pictures restored to %s\n", frames, output.c_str());
    return 0;
}
