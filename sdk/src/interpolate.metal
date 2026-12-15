#include <metal_stdlib>
using namespace metal;

struct SearchParams { uint width, height; int radius; uint block, baseX, baseY; };

// One thread estimates a translation for one 8x8 block using luminance SAD.
kernel void estimate_flow(device const uchar4* a [[buffer(0)]],
                          device const uchar4* b [[buffer(1)]],
                          device float2* flow [[buffer(2)]],
                          constant SearchParams& p [[buffer(3)]],
                          uint2 gid [[thread_position_in_grid]]) {
    gid += uint2(p.baseX, p.baseY);
    uint blocksX = (p.width + p.block - 1) / p.block;
    uint blocksY = (p.height + p.block - 1) / p.block;
    if (gid.x >= blocksX || gid.y >= blocksY) return;
    int ox = int(gid.x * p.block), oy = int(gid.y * p.block);
    float best = INFINITY; int bestX = 0, bestY = 0;
    for (int dy = -p.radius; dy <= p.radius; dy += 2) {
        for (int dx = -p.radius; dx <= p.radius; dx += 2) {
            float cost = 0; uint n = 0;
            for (uint y = 0; y < p.block; y += 2) for (uint x = 0; x < p.block; x += 2) {
                int ax = ox + int(x), ay = oy + int(y);
                int bx = ax + dx, by = ay + dy;
                if (ax >= int(p.width) || ay >= int(p.height) || bx < 0 || by < 0 || bx >= int(p.width) || by >= int(p.height)) continue;
                uchar4 ca = a[ay * p.width + ax], cb = b[by * p.width + bx];
                float la = (float(ca.r) * 0.299 + float(ca.g) * 0.587 + float(ca.b) * 0.114);
                float lb = (float(cb.r) * 0.299 + float(cb.g) * 0.587 + float(cb.b) * 0.114);
                cost += abs(la - lb); n++;
            }
            if (n && cost / float(n) < best) { best = cost / float(n); bestX = dx; bestY = dy; }
        }
    }
    flow[gid.y * blocksX + gid.x] = float2(float(bestX), float(bestY));
}

struct WarpParams { uint width, height, block, blocksX, baseX, baseY; float t; };
kernel void make_middle(device const uchar4* a [[buffer(0)]],
                        device const uchar4* b [[buffer(1)]],
                        device const float2* forward [[buffer(2)]],
                        device const float2* backward [[buffer(3)]],
                        device uchar4* out [[buffer(4)]],
                        constant WarpParams& p [[buffer(5)]],
                        uint2 gid [[thread_position_in_grid]]) {
    gid += uint2(p.baseX, p.baseY);
    if (gid.x >= p.width || gid.y >= p.height) return;
    uint i = gid.y * p.width + gid.x;
    float2 f = forward[(gid.y / p.block) * p.blocksX + gid.x / p.block];
    float2 r = backward[(gid.y / p.block) * p.blocksX + gid.x / p.block];
    float2 posA = float2(gid) - f * p.t;
    float2 posB = float2(gid) - r * (1.0 - p.t);
    int ax = clamp(int(round(posA.x)), 0, int(p.width) - 1), ay = clamp(int(round(posA.y)), 0, int(p.height) - 1);
    int bx = clamp(int(round(posB.x)), 0, int(p.width) - 1), by = clamp(int(round(posB.y)), 0, int(p.height) - 1);
    float wa = 1.0 - p.t, wb = p.t;
    uchar4 ca = a[ay * p.width + ax], cb = b[by * p.width + bx];
    out[i] = uchar4(uchar(round(float(ca.r) * wa + float(cb.r) * wb)),
                    uchar(round(float(ca.g) * wa + float(cb.g) * wb)),
                    uchar(round(float(ca.b) * wa + float(cb.b) * wb)), 255);
}
