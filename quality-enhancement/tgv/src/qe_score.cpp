#include "qe_score.h"

#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <vector>

extern char **environ;

namespace tgv {

namespace {

constexpr int kBlock = 4;
constexpr double kPeak = 1023.0;
constexpr double kTauR = 1.0;   // residual variance threshold of the flat mask (code^2)
constexpr double kTauG = 4.0;   // structure-tensor threshold of the flat mask
constexpr double kBlurSigma = 0.7;
constexpr int kGrids[5] = {4, 8, 16, 32, 64};

// Reads one frame's luma as float codes. Returns false at end of file.
bool read_luma(std::FILE *f, int w, int h, size_t frame_bytes, std::vector<float> &y, std::vector<uint8_t> &buf)
{
    buf.resize(frame_bytes);
    if (std::fread(buf.data(), 1, frame_bytes, f) != frame_bytes)
        return false;
    const size_t n = static_cast<size_t>(w) * h;
    y.resize(n);
    for (size_t i = 0; i < n; i++)
        y[i] = static_cast<float>(buf[2 * i] | (buf[2 * i + 1] << 8));
    return true;
}

// Separable Gaussian, sigma 0.7, radius ceil(3 sigma) = 3, edge-replicated (r1_core.blur). The kernel is computed in
// float32 as numpy does (float32 squares and exp, float32 normalisation).
std::vector<float> blur_luma(const std::vector<float> &a, int w, int h)
{
    const int r = 3;
    const float denom = static_cast<float>(2.0 * kBlurSigma * kBlurSigma);
    float k[7];
    for (int i = -r; i <= r; i++) {
        const float x = static_cast<float>(i);
        k[i + r] = std::exp(-(x * x) / denom);
    }
    float sum = 0.0f;  // numpy's sum of 7 float32 values: sequential
    for (int i = 0; i < 2 * r + 1; i++)
        sum += k[i];
    for (int i = 0; i < 2 * r + 1; i++)
        k[i] = k[i] / sum;
    std::vector<float> t(a.size()), out(a.size());
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            float acc = 0.0f;
            for (int i = 0; i < 2 * r + 1; i++) {
                const int xx = std::min(std::max(x + i - r, 0), w - 1);
                acc += k[i] * a[static_cast<size_t>(y) * w + xx];
            }
            t[static_cast<size_t>(y) * w + x] = acc;
        }
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            float acc = 0.0f;
            for (int i = 0; i < 2 * r + 1; i++) {
                const int yy = std::min(std::max(y + i - r, 0), h - 1);
                acc += k[i] * t[static_cast<size_t>(yy) * w + x];
            }
            out[static_cast<size_t>(y) * w + x] = acc;
        }
    return out;
}

// Flat mask per 4x4 block of the pristine luma (r1_core.block_stats): plane-fit residual variance <= tau_r and
// lambda1 of the structure tensor of the blurred luma <= tau_g. The recorded statistics are float32 numpy results, and
// the decision at an exact tie depends on rounding; this follows their operation order: the projection as a float32
// matmul with fused multiply-adds (BLAS), numpy's pairwise sum of 16 squares, and a float32 structure tensor. Build
// with -ffp-contract=off so that the compiler adds no fusions of its own. Reproduces the recorded flat masks of the
// V0 runs except one block in one frame of clip B (a structure-tensor rounding at the threshold, about 1e-7 of flicker).
std::vector<uint8_t> flat_blocks(const std::vector<float> &y, int w, int h)
{
    // P = D (D^T D)^-1 D^T with D = [1, x - 1.5, y - 1.5] over the 16 samples, in float32 as numpy's _PROJ
    double dtd[3][3] = {{0, 0, 0}, {0, 0, 0}, {0, 0, 0}};
    double d[16][3];
    for (int r = 0; r < 4; r++)
        for (int c = 0; c < 4; c++) {
            const int k = r * 4 + c;
            d[k][0] = 1.0;
            d[k][1] = c - 1.5;
            d[k][2] = r - 1.5;
        }
    for (int k = 0; k < 16; k++)
        for (int i = 0; i < 3; i++)
            for (int j = 0; j < 3; j++)
                dtd[i][j] += d[k][i] * d[k][j];
    const double a = dtd[0][0], b = dtd[0][1], c = dtd[0][2], e = dtd[1][1], f = dtd[1][2], g = dtd[2][2];
    const double det = a * (e * g - f * f) - b * (b * g - f * c) + c * (b * f - e * c);
    const double inv[3][3] = {{(e * g - f * f) / det, (c * f - b * g) / det, (b * f - c * e) / det},
                              {(c * f - b * g) / det, (a * g - c * c) / det, (b * c - a * f) / det},
                              {(b * f - c * e) / det, (b * c - a * f) / det, (a * e - b * b) / det}};
    float proj[16][16];
    for (int p = 0; p < 16; p++)
        for (int q = 0; q < 16; q++) {
            double v = 0.0;
            for (int i = 0; i < 3; i++)
                for (int j = 0; j < 3; j++)
                    v += d[p][i] * inv[i][j] * d[q][j];
            proj[p][q] = static_cast<float>(v);
        }

    const int bh = h / kBlock, bw = w / kBlock;
    const std::vector<float> G = blur_luma(y, w, h);
    std::vector<float> gx(y.size(), 0.0f), gy(y.size(), 0.0f);
    for (int yy = 0; yy < h; yy++)
        for (int xx = 1; xx < w - 1; xx++)
            gx[static_cast<size_t>(yy) * w + xx] =
                (G[static_cast<size_t>(yy) * w + xx + 1] - G[static_cast<size_t>(yy) * w + xx - 1]) * 0.5f;
    for (int yy = 1; yy < h - 1; yy++)
        for (int xx = 0; xx < w; xx++)
            gy[static_cast<size_t>(yy) * w + xx] =
                (G[static_cast<size_t>(yy + 1) * w + xx] - G[static_cast<size_t>(yy - 1) * w + xx]) * 0.5f;

    std::vector<uint8_t> flat(static_cast<size_t>(bh) * bw, 0);
    for (int by = 0; by < bh; by++)
        for (int bx = 0; bx < bw; bx++) {
            float blk[16];
            for (int r = 0; r < 4; r++)
                for (int c = 0; c < 4; c++)
                    blk[r * 4 + c] = y[static_cast<size_t>(by * 4 + r) * w + bx * 4 + c];
            float sq[16];
            for (int p = 0; p < 16; p++) {
                float pb = 0.0f;
                for (int q = 0; q < 16; q++)
                    pb = std::fma(proj[p][q], blk[q], pb);
                const float rr = blk[p] - pb;
                sq[p] = rr * rr;
            }
            // numpy's pairwise sum of 16 values: eight accumulators, then the tree
            float r8[8];
            for (int j = 0; j < 8; j++)
                r8[j] = sq[j] + sq[8 + j];
            const float tot = ((r8[0] + r8[1]) + (r8[2] + r8[3])) + ((r8[4] + r8[5]) + (r8[6] + r8[7]));
            const float resvar = tot / 16.0f;

            float jxx = 0.0f, jyy = 0.0f, jxy = 0.0f;
            for (int r = 0; r < 4; r++)
                for (int c = 0; c < 4; c++) {
                    const size_t i = static_cast<size_t>(by * 4 + r) * w + bx * 4 + c;
                    jxx += gx[i] * gx[i];
                    jyy += gy[i] * gy[i];
                    jxy += gx[i] * gy[i];
                }
            jxx /= 16.0f;
            jyy /= 16.0f;
            jxy /= 16.0f;
            const float lam1 = 0.5f * ((jxx + jyy) + std::sqrt((jxx - jyy) * (jxx - jyy) + 4.0f * jxy * jxy));
            flat[static_cast<size_t>(by) * bw + bx] = (resvar <= static_cast<float>(kTauR) &&
                                                       lam1 <= static_cast<float>(kTauG)) ? 1 : 0;
        }
    return flat;
}

// Blockiness at each grid for one frame (r1_score.blockiness): per axis, the mean jump on the grid lines divided by
// the mean jump elsewhere; the two axes averaged.
void blockiness_frame(const std::vector<float> &y, int w, int h, double out[5])
{
    std::vector<double> col(w - 1, 0.0), row(h - 1, 0.0);
    for (int yy = 0; yy < h; yy++)
        for (int x = 0; x + 1 < w; x++)
            col[x] += std::fabs(static_cast<double>(y[static_cast<size_t>(yy) * w + x + 1]) -
                                y[static_cast<size_t>(yy) * w + x]);
    for (int x = 0; x < w; x++)
        for (int yy = 0; yy + 1 < h; yy++)
            row[yy] += std::fabs(static_cast<double>(y[static_cast<size_t>(yy + 1) * w + x]) -
                                 y[static_cast<size_t>(yy) * w + x]);
    for (auto &v : col)
        v /= h;
    for (auto &v : row)
        v /= w;
    for (int gi = 0; gi < 5; gi++) {
        const int g = kGrids[gi];
        double ratios[2];
        for (int axis = 0; axis < 2; axis++) {
            const std::vector<double> &j = axis == 0 ? col : row;
            double on_sum = 0.0, off_sum = 0.0;
            int on_n = 0, off_n = 0;
            for (size_t k = 0; k < j.size(); k++) {
                const int pos = static_cast<int>(k) + 1;  // jump k lies between samples k and k+1, position k+1
                if (pos % g == 0) {
                    on_sum += j[k];
                    on_n++;
                } else {
                    off_sum += j[k];
                    off_n++;
                }
            }
            const double on_mean = on_n ? on_sum / on_n : 0.0;
            const double off_mean = off_n ? off_sum / off_n : 0.0;
            ratios[axis] = on_mean / std::max(off_mean, 1e-9);
        }
        out[gi] = 0.5 * (ratios[0] + ratios[1]);
    }
}

// Mean of the pooled metric `key` in a libvmaf JSON log ("pooled_metrics": {"key": {"min", "max", "mean", ...}}).
bool pooled_mean(const std::string &json_text, const std::string &key, double &value)
{
    const size_t pm = json_text.find("\"pooled_metrics\"");
    if (pm == std::string::npos)
        return false;
    const size_t k = json_text.find("\"" + key + "\"", pm);
    if (k == std::string::npos)
        return false;
    const size_t m = json_text.find("\"mean\"", k);
    if (m == std::string::npos)
        return false;
    const size_t colon = json_text.find(':', m);
    if (colon == std::string::npos)
        return false;
    value = std::strtod(json_text.c_str() + colon + 1, nullptr);
    return true;
}

// Runs ffmpeg with the given arguments, output discarded. Returns true on exit status 0.
bool run_ffmpeg(const std::vector<std::string> &args)
{
    std::vector<char *> argv;
    argv.push_back(const_cast<char *>("ffmpeg"));
    std::vector<std::string> copy = args;
    for (auto &a : copy)
        argv.push_back(&a[0]);
    argv.push_back(nullptr);
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
    pid_t pid = 0;
    const int rc = posix_spawnp(&pid, "ffmpeg", &fa, nullptr, argv.data(), environ);
    posix_spawn_file_actions_destroy(&fa);
    if (rc != 0)
        return false;
    int status = 0;
    if (waitpid(pid, &status, 0) < 0)
        return false;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

// libvmaf pooled mean of one model or feature against the pristine, both raw inputs cut to `frames` frames.
bool libvmaf_pooled(const QeScoreInput &in, const std::string &tmpdir, const std::string &opts, const std::string &key,
                    double &value, std::string &err)
{
    const std::string log = tmpdir + "/log_" + key + ".json";
    const std::string filter = "[0:v][1:v]libvmaf=" + opts + ":log_fmt=json:log_path=" + log + ":n_threads=1";
    const std::string size = std::to_string(in.width) + "x" + std::to_string(in.height);
    const std::vector<std::string> args = {
        "-v", "error", "-f", "rawvideo", "-pix_fmt", "yuv420p10le", "-s", size, "-r", in.fps, "-i",
        tmpdir + "/variant.yuv", "-f", "rawvideo", "-pix_fmt", "yuv420p10le", "-s", size, "-r", in.fps, "-i",
        tmpdir + "/pristine.yuv", "-lavfi", filter, "-f", "null", "-"};
    if (!run_ffmpeg(args)) {
        err = "ffmpeg libvmaf failed (" + key + ")";
        return false;
    }
    std::ifstream f(log);
    if (!f) {
        err = "no libvmaf log for " + key;
        return false;
    }
    std::stringstream ss;
    ss << f.rdbuf();
    if (!pooled_mean(ss.str(), key, value)) {
        err = "no pooled mean for " + key;
        return false;
    }
    return true;
}

// Copies the first `frames` frames of src to dst (libvmaf runs on exactly the scored frames).
bool copy_frames(const std::string &src, const std::string &dst, size_t bytes, std::string &err)
{
    std::FILE *in = std::fopen(src.c_str(), "rb");
    if (!in) {
        err = "cannot open " + src;
        return false;
    }
    std::FILE *out = std::fopen(dst.c_str(), "wb");
    if (!out) {
        std::fclose(in);
        err = "cannot write " + dst;
        return false;
    }
    std::vector<char> buf(1 << 20);
    size_t left = bytes;
    while (left > 0) {
        const size_t want = std::min(left, buf.size());
        const size_t got = std::fread(buf.data(), 1, want, in);
        if (got == 0)
            break;
        std::fwrite(buf.data(), 1, got, out);
        left -= got;
    }
    std::fclose(in);
    std::fclose(out);
    if (left > 0) {
        err = "input too short: " + src;
        return false;
    }
    return true;
}

}  // namespace

bool qe_score(const QeScoreInput &in, QeScores &out, std::string &err)
{
    const int w = in.width, h = in.height, n = in.frames;
    if (w <= 0 || h <= 0 || w % kBlock != 0 || h % kBlock != 0 || n < 1) {
        err = "geometry or frame count not supported";
        return false;
    }
    const size_t fsize = static_cast<size_t>(w) * h * 3 / 2 * 2;
    // the directory name goes into the ffmpeg filter graph, so only plain characters are accepted; otherwise /tmp
    const char *tmp_env = std::getenv("TMPDIR");
    std::string base = tmp_env && *tmp_env ? tmp_env : "/tmp";
    for (char ch : base)
        if (!(std::isalnum(static_cast<unsigned char>(ch)) || ch == '/' || ch == '_' || ch == '.' || ch == '-'))
            base = "/tmp";
    std::string tmpl = base + "/qe_score.XXXXXX";
    std::vector<char> tbuf(tmpl.begin(), tmpl.end());
    tbuf.push_back('\0');
    if (!mkdtemp(tbuf.data())) {
        err = "cannot create a temporary directory";
        return false;
    }
    const std::string tmpdir(tbuf.data());
    // the temporary directory is removed on every return path (known files only; no shell)
    struct Cleanup {
        std::string dir;
        ~Cleanup() {
            for (const char *name : {"variant.yuv", "pristine.yuv", "log_vmaf.json", "log_cambi.json"})
                std::remove((dir + "/" + name).c_str());
            rmdir(dir.c_str());
        }
    } cleanup{tmpdir};

    if (!copy_frames(in.variant_raw, tmpdir + "/variant.yuv", fsize * n, err))
        return false;
    if (!copy_frames(in.pristine_raw, tmpdir + "/pristine.yuv", fsize * n, err))
        return false;

    // per-frame metrics, streamed
    std::FILE *fp = std::fopen((tmpdir + "/pristine.yuv").c_str(), "rb");
    std::FILE *fv = std::fopen((tmpdir + "/variant.yuv").c_str(), "rb");
    if (!fp || !fv) {
        if (fp) std::fclose(fp);
        if (fv) std::fclose(fv);
        err = "cannot reopen the temporary inputs";
        return false;
    }
    std::vector<float> p, v, prev;
    std::vector<uint8_t> buf;
    double psnr_sum = 0.0, flick_sum = 0.0, blk_sum[5] = {0, 0, 0, 0, 0};
    int flick_n = 0;
    for (int i = 0; i < n; i++) {
        if (!read_luma(fp, w, h, fsize, p, buf) || !read_luma(fv, w, h, fsize, v, buf)) {
            std::fclose(fp);
            std::fclose(fv);
            err = "short frame";
            return false;
        }
        double mse = 0.0;
        for (size_t k = 0; k < p.size(); k++) {
            const double d = static_cast<double>(p[k]) - v[k];
            mse += d * d;
        }
        mse /= static_cast<double>(p.size());
        psnr_sum += 10.0 * std::log10(kPeak * kPeak / std::max(mse, 1e-12));
        double bl[5];
        blockiness_frame(v, w, h, bl);
        for (int gi = 0; gi < 5; gi++)
            blk_sum[gi] += bl[gi];
        const std::vector<uint8_t> flat = flat_blocks(p, w, h);
        if (i > 0) {
            double acc = 0.0;
            size_t cnt = 0;
            const int bw = w / kBlock;
            for (int yy = 0; yy < h; yy++)
                for (int xx = 0; xx < w; xx++)
                    if (flat[static_cast<size_t>(yy / kBlock) * bw + xx / kBlock]) {
                        const size_t k = static_cast<size_t>(yy) * w + xx;
                        acc += std::fabs(v[k] - prev[k]);
                        cnt++;
                    }
            flick_sum += cnt ? acc / static_cast<double>(cnt) : 0.0;
            flick_n++;
        }
        prev = v;
    }
    std::fclose(fp);
    std::fclose(fv);

    out = QeScores{};
    out.frames = n;
    out.psnr = psnr_sum / n;
    out.flicker = flick_n ? flick_sum / flick_n : 0.0;
    for (int gi = 0; gi < 5; gi++)
        out.blk[gi] = blk_sum[gi] / n;
    if (!libvmaf_pooled(in, tmpdir, "model=version=vmaf_v0.6.1neg", "vmaf", out.vmaf_neg, err))
        return false;
    if (!libvmaf_pooled(in, tmpdir, "feature=name=cambi", "cambi", out.cambi, err))
        return false;
    return true;
}

std::string qe_scores_json(const QeScores &s)
{
    char buf[1024];
    std::snprintf(buf, sizeof buf,
                  "{\n  \"frames\": %d,\n  \"psnr\": %.17g,\n  \"vmaf_neg\": %.17g,\n  \"cambi\": %.17g,\n"
                  "  \"flicker\": %.17g,\n  \"blk_4\": %.17g,\n  \"blk_8\": %.17g,\n  \"blk_16\": %.17g,\n"
                  "  \"blk_32\": %.17g,\n  \"blk_64\": %.17g\n}\n",
                  s.frames, s.psnr, s.vmaf_neg, s.cambi, s.flicker, s.blk[0], s.blk[1], s.blk[2], s.blk[3],
                  s.blk[4]);
    return buf;
}

}  // namespace tgv
