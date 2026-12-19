// Milestone 6, residual: the production residual (fill_residual, from the levels with the bit-exact inverse) equals the
// decoder's debug residual plane (patch 0013, export_resid) on every sample of the first pictures.
//   residual_test STREAM [PICTURES]
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "../src/decoder_source.h"
#include "../src/residual.h"

using namespace tgv;

int main(int argc, char **argv)
{
    if (argc < 2) {
        std::fprintf(stderr, "usage: residual_test STREAM [PICTURES]\n");
        return 2;
    }
    const long want = argc > 2 ? std::atol(argv[2]) : 10;
    DecoderSource src;
    std::string err;
    if (!src.open(argv[1], true, err)) {
        std::fprintf(stderr, "%s\n", err.c_str());
        return 2;
    }
    long pictures = 0, samples = 0, mismatches = 0, nonzero = 0;
    while (pictures < want) {
        DecodedPicture pic;
        if (!src.next(pic, err))
            break;
        if (!pic.pk.has_resid) {
            std::printf("picture %ld: the decoder did not export the residual\n", pic.index);
            return 1;
        }
        const std::vector<int16_t> decoder = pic.pk.resid;
        pic.pk.has_resid = false;
        fill_residual(pic.pk);
        for (size_t i = 0; i < decoder.size(); i++) {
            samples++;
            nonzero += decoder[i] != 0;
            if (decoder[i] != pic.pk.resid[i])
                mismatches++;
        }
        pictures++;
    }
    const bool ok = pictures > 0 && mismatches == 0;
    std::printf("residual pictures=%ld samples=%ld nonzero=%ld mismatches=%ld %s\n", pictures, samples, nonzero, mismatches,
                ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
