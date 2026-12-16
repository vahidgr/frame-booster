#include <metal_stdlib>
using namespace metal;

// Dense optical flow and frame synthesis for frame interpolation. The
// parameter structs must match the layouts in frame_booster.mm; keep the field
// order identical.

struct ScaleParams {
    uint inWidth;
    uint inHeight;
    uint outWidth;
    uint outHeight;
};

struct ImageParams {
    uint width;
    uint height;
};

struct ResizeParams {
    uint srcWidth;
    uint srcHeight;
    uint width;
    uint height;
};

struct BlockFieldParams {
    uint width;
    uint height;
    uint blocksX;
    uint blocksY;
    uint block;
};

struct MotionParams {
    uint width;
    uint height;
    uint blocksX;
    uint blocksY;
    uint block;
    int radius;
    float penalty;
    uint hasPrediction;
};

struct BoxParams {
    uint width;
    uint height;
    int radius;
    uint vertical;
};

struct WarpParams {
    uint width;
    uint height;
    float t;
    float tau;
    uint hold;
    uint compose;
    uint fusion;
    float s0;
};

inline float luma(uchar4 c) {
    return 0.299f * float(c.r) + 0.587f * float(c.g) + 0.114f * float(c.b);
}

inline int clampInt(int value, int low, int high) {
    return value < low ? low : (value > high ? high : value);
}

// Bilinear sample of a float or float2 image, clamped to the border.
template <typename T>
inline T sampleLinear(device const T* image, float2 p, uint width, uint height) {
    p = clamp(p, float2(0.0f), float2(float(width - 1), float(height - 1)));
    const uint x0 = uint(floor(p.x));
    const uint y0 = uint(floor(p.y));
    const uint x1 = min(x0 + 1, width - 1);
    const uint y1 = min(y0 + 1, height - 1);
    const float2 f = p - float2(float(x0), float(y0));
    const T top = mix(image[y0 * width + x0], image[y0 * width + x1], f.x);
    const T bottom = mix(image[y1 * width + x0], image[y1 * width + x1], f.x);
    return mix(top, bottom, f.y);
}

// Bilinear RGB sample of the frame, clamped to the border.
inline float3 sampleRGB(device const uchar4* image, float2 p, uint width, uint height) {
    p = clamp(p, float2(0.0f), float2(float(width - 1), float(height - 1)));
    const uint x0 = uint(floor(p.x));
    const uint y0 = uint(floor(p.y));
    const uint x1 = min(x0 + 1, width - 1);
    const uint y1 = min(y0 + 1, height - 1);
    const float2 f = p - float2(float(x0), float(y0));
    const float3 c00 = float3(image[y0 * width + x0].rgb);
    const float3 c10 = float3(image[y0 * width + x1].rgb);
    const float3 c01 = float3(image[y1 * width + x0].rgb);
    const float3 c11 = float3(image[y1 * width + x1].rgb);
    return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}

// Luma of the frame at full resolution.
kernel void luma_from_rgba(device const uchar4* src [[buffer(0)]],
                           device float* dst [[buffer(1)]],
                           constant ScaleParams& p [[buffer(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.outWidth || gid.y >= p.outHeight) return;
    dst[gid.y * p.outWidth + gid.x] = luma(src[gid.y * p.inWidth + gid.x]);
}

// Halves the resolution. A separable [1 3 3 1] / 8 filter is centred between
// input samples 2x and 2x + 1, which keeps coarse levels aligned with the
// finer ones. A plain 2x2 box is off-centre by half a pixel and biases the
// coarse flow that seeds each finer level.
kernel void downsample_luma(device const float* src [[buffer(0)]],
                            device float* dst [[buffer(1)]],
                            constant ScaleParams& p [[buffer(2)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.outWidth || gid.y >= p.outHeight) return;
    // Binomial [1 5 10 10 5 1] / 32 per axis, centred between samples 2x and 2x + 1. It keeps
    // more of the low frequencies than [1 3 3 1] and aliases less, which helps the coarse seeds.
    const int inW = int(p.inWidth);
    const int inH = int(p.inHeight);
    const int cx = int(gid.x) * 2;
    const int cy = int(gid.y) * 2;
    const float w6[6] = {1.0f, 5.0f, 10.0f, 10.0f, 5.0f, 1.0f};
    float sum = 0.0f;
    for (int j = 0; j < 6; j++) {
        const int sy = clampInt(cy - 2 + j, 0, inH - 1);
        float row = 0.0f;
        for (int i = 0; i < 6; i++) {
            const int sx = clampInt(cx - 2 + i, 0, inW - 1);
            row += w6[i] * src[sy * inW + sx];
        }
        sum += w6[j] * row;
    }
    dst[gid.y * p.outWidth + gid.x] = sum / 1024.0f;
}

// Central-difference gradient of a luma image, (d/dx, d/dy) per pixel.
kernel void luma_gradient(device const float* img [[buffer(0)]],
                          device float2* grad [[buffer(1)]],
                          constant ImageParams& p [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const int w = int(p.width);
    const int h = int(p.height);
    const int x = int(gid.x);
    const int y = int(gid.y);
    const float left = img[y * w + clampInt(x - 1, 0, w - 1)];
    const float right = img[y * w + clampInt(x + 1, 0, w - 1)];
    const float up = img[clampInt(y - 1, 0, h - 1) * w + x];
    const float down = img[clampInt(y + 1, 0, h - 1) * w + x];
    grad[y * w + x] = float2(0.5f * (right - left), 0.5f * (down - up));
}

// Mean absolute difference between the source block and the destination
// block displaced by (dx, dy), clamped to the frame border.
inline float blockMad(device const float* dst, thread const float* tmpl,
                      int width, int height, int block, int ox, int oy, int dx, int dy) {
    float sum = 0.0f;
    for (int y = 0; y < block; y++) {
        const int sy = clampInt(oy + dy + y, 0, height - 1);
        for (int x = 0; x < block; x++) {
            const int sx = clampInt(ox + dx + x, 0, width - 1);
            sum += fabs(tmpl[y * block + x] - dst[sy * width + sx]);
        }
    }
    return sum / float(block * block);
}

// Vertex of the parabola through three equally spaced costs, as an offset
// from the centre sample, clamped to half a sample.
inline float parabolicOffset(float left, float centre, float right) {
    const float curvature = left - 2.0f * centre + right;
    if (curvature <= 1e-6f) return 0.0f;
    return clamp(0.5f * (left - right) / curvature, -0.5f, 0.5f);
}

// Block matching error plus a penalty on distance from the predicted vector.
inline float searchCost(device const float* dst, thread const float* tmpl, int width, int height,
                        int block, int ox, int oy, int dx, int dy, float2 predicted, float penalty) {
    return blockMad(dst, tmpl, width, height, block, ox, oy, dx, dy) +
           penalty * (fabs(float(dx) - predicted.x) + fabs(float(dy) - predicted.y));
}

// Block search at one level. Each thread finds the integer displacement with the
// lowest matching error for one block, searching a window centred on the
// predicted vector at the block centre (zero when there is no prediction), then
// refines to sub-pixel accuracy. The output holds (vx, vy, mean absolute error
// at the integer optimum, unused).
kernel void estimate_block_motion(device const float* src [[buffer(0)]],
                                  device const float* dst [[buffer(1)]],
                                  device const float2* prediction [[buffer(2)]],
                                  device float4* motion [[buffer(3)]],
                                  constant MotionParams& p [[buffer(4)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.blocksX || gid.y >= p.blocksY) return;

    const int width = int(p.width);
    const int height = int(p.height);
    const int block = int(p.block);  // The host limits block to 8 (64 samples).
    const int ox = int(gid.x) * block;
    const int oy = int(gid.y) * block;

    float2 predicted = float2(0.0f);
    if (p.hasPrediction != 0) {
        const int cx = clampInt(ox + block / 2, 0, width - 1);
        const int cy = clampInt(oy + block / 2, 0, height - 1);
        predicted = prediction[cy * width + cx];
    }

    float tmpl[64];
    for (int y = 0; y < block; y++) {
        const int sy = clampInt(oy + y, 0, height - 1);
        for (int x = 0; x < block; x++) {
            const int sx = clampInt(ox + x, 0, width - 1);
            tmpl[y * block + x] = src[sy * width + sx];
        }
    }

    // Matching error plus a penalty on distance from the prediction, which
    // settles ties in flat areas on the predicted motion.
    const int centreX = int(round(predicted.x));
    const int centreY = int(round(predicted.y));
    float bestCost = INFINITY;
    int bestX = centreX;
    int bestY = centreY;
    for (int dy = centreY - p.radius; dy <= centreY + p.radius; dy++) {
        for (int dx = centreX - p.radius; dx <= centreX + p.radius; dx++) {
            const float cost = searchCost(dst, tmpl, width, height, block, ox, oy, dx, dy, predicted, p.penalty);
            if (cost < bestCost) {
                bestCost = cost;
                bestX = dx;
                bestY = dy;
            }
        }
    }

    const float error = blockMad(dst, tmpl, width, height, block, ox, oy, bestX, bestY);
    const float costLeft = searchCost(dst, tmpl, width, height, block, ox, oy, bestX - 1, bestY, predicted, p.penalty);
    const float costRight = searchCost(dst, tmpl, width, height, block, ox, oy, bestX + 1, bestY, predicted, p.penalty);
    const float costUp = searchCost(dst, tmpl, width, height, block, ox, oy, bestX, bestY - 1, predicted, p.penalty);
    const float costDown = searchCost(dst, tmpl, width, height, block, ox, oy, bestX, bestY + 1, predicted, p.penalty);
    const float subX = parabolicOffset(costLeft, bestCost, costRight);
    const float subY = parabolicOffset(costUp, bestCost, costDown);

    motion[gid.y * p.blocksX + gid.x] = float4(float(bestX) + subX, float(bestY) + subY, error, 0.0f);
}

// Bilinear interpolation of a block field at pixel position p. Block i is
// centred at i * block + (block - 1) / 2.
inline float4 sampleBlockField(device const float4* field, float2 p, uint block, uint blocksX, uint blocksY) {
    const float centre = (float(block) - 1.0f) * 0.5f;
    float2 g = (p - centre) / float(block);
    g = clamp(g, float2(0.0f), float2(float(blocksX - 1), float(blocksY - 1)));
    const uint x0 = uint(floor(g.x));
    const uint y0 = uint(floor(g.y));
    const uint x1 = min(x0 + 1, blocksX - 1);
    const uint y1 = min(y0 + 1, blocksY - 1);
    const float2 f = g - float2(float(x0), float(y0));
    const float4 top = mix(field[y0 * blocksX + x0], field[y0 * blocksX + x1], f.x);
    const float4 bottom = mix(field[y1 * blocksX + x0], field[y1 * blocksX + x1], f.x);
    return mix(top, bottom, f.y);
}

// Expands a block field to a dense per-pixel flow field.
kernel void blocks_to_flow(device const float4* blocks [[buffer(0)]],
                           device float2* flow [[buffer(1)]],
                           constant BlockFieldParams& p [[buffer(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const float4 v = sampleBlockField(blocks, float2(gid), p.block, p.blocksX, p.blocksY);
    flow[gid.y * p.width + gid.x] = v.xy;
}

// Moves a flow field to the next finer level. Vectors scale with the size ratio.
kernel void upsample_flow(device const float2* src [[buffer(0)]],
                          device float2* dst [[buffer(1)]],
                          constant ResizeParams& p [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const float2 srcSize = float2(float(p.srcWidth), float(p.srcHeight));
    const float2 size = float2(float(p.width), float(p.height));
    const float2 sp = (float2(gid) + 0.5f) * srcSize / size - 0.5f;
    dst[gid.y * p.width + gid.x] = sampleLinear(src, sp, p.srcWidth, p.srcHeight) * (size / srcSize);
}

// One Lucas-Kanade normal-equation term per pixel. The flow u maps a pixel of
// frame A onto frame B, so the warped B sample at x + u is compared with A(x),
// and its gradient gives the linear model. Terms are stored as
// (gx*gx, gx*gy, gy*gy, gx*e) and (gy*e), where e = A(x) - B(x + u).
kernel void lk_products(device const float* a [[buffer(0)]],
                        device const float* b [[buffer(1)]],
                        device const float2* gradA [[buffer(2)]],
                        device const float2* gradB [[buffer(3)]],
                        device const float2* flow [[buffer(4)]],
                        device float4* products [[buffer(5)]],
                        device float* productsY [[buffer(6)]],
                        constant ImageParams& p [[buffer(7)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const float2 q = float2(gid) + flow[i];
    const float warped = sampleLinear(b, q, p.width, p.height);
    // Symmetric gradient: the mean of the gradients at the two matched points.
    // This removes the first-order bias of a gradient taken from one frame alone.
    const float2 g = 0.5f * (gradA[i] + sampleLinear(gradB, q, p.width, p.height));
    const float e = a[i] - warped;
    products[i] = float4(g.x * g.x, g.x * g.y, g.y * g.y, g.x * e);
    productsY[i] = g.y * e;
}

// Sums the per-pixel terms over a (2r + 1)^2 window, separably. Horizontal
// pass when vertical == 0, vertical pass when vertical != 0. Coordinates clamp
// to the frame, so border windows reuse edge samples.
kernel void box_filter(device const float4* in [[buffer(0)]],
                       device const float* inY [[buffer(1)]],
                       device float4* out [[buffer(2)]],
                       device float* outY [[buffer(3)]],
                       constant BoxParams& p [[buffer(4)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const int w = int(p.width);
    const int h = int(p.height);
    const int x = int(gid.x);
    const int y = int(gid.y);
    float4 sum = float4(0.0f);
    float sumY = 0.0f;
    for (int k = -p.radius; k <= p.radius; k++) {
        const int sx = p.vertical != 0 ? x : clampInt(x + k, 0, w - 1);
        const int sy = p.vertical != 0 ? clampInt(y + k, 0, h - 1) : y;
        sum += in[sy * w + sx];
        sumY += inY[sy * w + sx];
    }
    out[y * w + x] = sum;
    outY[y * w + x] = sumY;
}

// Solves the windowed 2x2 system for the flow update and applies it. A small
// regulariser keeps untextured areas at their current estimate. Updates are
// capped at 1.5 pixels per iteration.
kernel void lk_solve(device const float4* sums [[buffer(0)]],
                     device const float* sumsY [[buffer(1)]],
                     device float2* flow [[buffer(2)]],
                     constant ImageParams& p [[buffer(3)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const float4 s = sums[i];
    const float rhsY = sumsY[i];
    const float regulariser = 1.0f + 0.01f * (s.x + s.z);
    const float a = s.x + regulariser;
    const float b = s.y;
    const float c = s.z + regulariser;
    const float det = a * c - b * b;
    if (det <= 0.0f) return;
    const float2 update = float2(c * s.w - b * rhsY, a * rhsY - b * s.w) / det;
    flow[i] += clamp(update, float2(-1.5f), float2(1.5f));
}

// Flow reliability per pixel: the forward-backward cycle error, the length of
// forward(x) + backward(x + forward(x)), plus a photometric term that compares
// the source pixel with its match. A reliable flow has near-zero cycle error
// and matches the source colour, so both terms are small there.
kernel void flow_consistency(device const float2* forward [[buffer(0)]],
                             device const float2* backward [[buffer(1)]],
                             device const float* source [[buffer(2)]],
                             device const float* target [[buffer(3)]],
                             device float* error [[buffer(4)]],
                             constant ImageParams& p [[buffer(5)]],
                             constant float& photometricWeight [[buffer(6)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const float2 v = forward[i];
    const float2 q = float2(gid) + v;
    const float2 back = sampleLinear(backward, q, p.width, p.height);
    const float matched = sampleLinear(target, q, p.width, p.height);
    error[i] = length(v + back) + photometricWeight * fabs(source[i] - matched);
}

// Synthesises the frame at time t in (0, 1) between a (t = 0) and b (t = 1).
// A pixel of the result is taken from a at x - t * forward and from b at
// x - (1 - t) * backward. The two predictions are blended by temporal distance
// and by how consistent each side's flow is at its source, so an occluded side
// gives way to the side that is visible. When hold is set (scene cut), the
// nearer source frame is copied unchanged.
kernel void make_middle(device const uchar4* a [[buffer(0)]],
                        device const uchar4* b [[buffer(1)]],
                        device const float2* forward [[buffer(2)]],
                        device const float2* backward [[buffer(3)]],
                        device const float* forwardError [[buffer(4)]],
                        device const float* backwardError [[buffer(5)]],
                        device uchar4* out [[buffer(6)]],
                        constant WarpParams& p [[buffer(7)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;

    const uint i = gid.y * p.width + gid.x;
    float3 colour;
    if (p.hold != 0) {
        colour = p.t < 0.5f ? float3(a[i].rgb) : float3(b[i].rgb);
    } else {
        const float2 x = float2(gid);
        // The flow is looked up at the source point, not at the output pixel. Each extra
        // composition step refines that source estimate (fixed-point iteration).
        float2 posA = x - p.t * forward[i];
        for (uint k = 1; k < p.compose; ++k) posA = x - p.t * sampleLinear(forward, posA, p.width, p.height);
        float2 posB = x - (1.0f - p.t) * backward[i];
        for (uint k = 1; k < p.compose; ++k) posB = x - (1.0f - p.t) * sampleLinear(backward, posB, p.width, p.height);
        const float3 fromA = sampleRGB(a, posA, p.width, p.height);
        const float3 fromB = sampleRGB(b, posB, p.width, p.height);
        const float errorA = sampleLinear(forwardError, posA, p.width, p.height);
        const float errorB = sampleLinear(backwardError, posB, p.width, p.height);

        float weightA, weightB;
        if (p.fusion != 0) {
            // Inverse-variance weights: each prediction's variance is modelled as s0 + error.
            weightA = (1.0f - p.t) / (p.s0 + errorA);
            weightB = p.t / (p.s0 + errorB);
        } else {
            // Subtract the smaller error before exponentiating so the weights
            // cannot both underflow to zero.
            const float best = min(errorA, errorB);
            weightA = (1.0f - p.t) * exp(-(errorA - best) / p.tau);
            weightB = p.t * exp(-(errorB - best) / p.tau);
        }
        const float total = weightA + weightB;
        colour = total > 0.0f ? (weightA * fromA + weightB * fromB) / total
                              : mix(fromA, fromB, p.t);
    }

    out[i] = uchar4(uchar(clamp(round(colour.r), 0.0f, 255.0f)),
                    uchar(clamp(round(colour.g), 0.0f, 255.0f)),
                    uchar(clamp(round(colour.b), 0.0f, 255.0f)), 255);
}

// Learned synthesis (RIFE flows). The flow fields are the bidirectional
// middle-to-frame displacements predicted at t = 0.5: xy = middle -> frame A,
// zw = middle -> frame B. For another time t they scale linearly. The
// acceleration term, from the neighbouring pairs' flows, corrects the straight
// line assumption. Output: blended colour (0..255) and warp disagreement in w.
struct LearnedParams {
    uint width;
    uint height;
    float t;
    float accelScale;
    uint hasPrev;
    uint hasNext;
};

kernel void learned_synthesis(device const uchar4* a [[buffer(0)]],
                              device const uchar4* b [[buffer(1)]],
                              device const float4* flow [[buffer(2)]],
                              device const float4* prevFlow [[buffer(3)]],
                              device const float4* nextFlow [[buffer(4)]],
                              device const float* mask [[buffer(5)]],
                              device float4* mid [[buffer(6)]],
                              constant LearnedParams& p [[buffer(7)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    float2 acceleration = float2(0.0f);
    if (p.hasPrev != 0 && p.hasNext != 0) {
        acceleration = prevFlow[i].xy - nextFlow[i].xy;
    }
    // Quadratic motion: displacement corrections are a (t - t^2) / 2 at time t.
    const float2 correction = p.accelScale * acceleration * (p.t - p.t * p.t) * 0.5f;
    const float2 fromA = 2.0f * p.t * flow[i].xy + correction;
    const float2 fromB = 2.0f * (1.0f - p.t) * flow[i].zw + correction;
    const float2 x = float2(gid);
    const float3 warpA = sampleRGB(a, x + fromA, p.width, p.height);
    const float3 warpB = sampleRGB(b, x + fromB, p.width, p.height);
    const float m = mask[i];
    const float3 colour = m * warpA + (1.0f - m) * warpB;
    const float disagreement = (fabs(warpA.x - warpB.x) + fabs(warpA.y - warpB.y) + fabs(warpA.z - warpB.z)) / 3.0f;
    mid[i] = float4(colour, disagreement);
}

// One Jacobi step of Laplace's equation. Pixels whose warp disagreement is at
// or below the threshold stay fixed at their synthesised colour. The others
// take the mean of their four neighbours, so occluded holes are filled from the
// visible boundary.
struct HarmonicParams {
    uint width;
    uint height;
    float threshold;
};

kernel void harmonic_step(device const float4* synthesised [[buffer(0)]],
                          device const float4* current [[buffer(1)]],
                          device float4* next [[buffer(2)]],
                          constant HarmonicParams& p [[buffer(3)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const int w = int(p.width);
    const int h = int(p.height);
    const int x = int(gid.x);
    const int y = int(gid.y);
    const uint i = gid.y * p.width + gid.x;
    const float4 known = synthesised[i];
    if (known.w <= p.threshold) {
        next[i] = float4(known.xyz, known.w);
        return;
    }
    const float4 left = current[y * w + clampInt(x - 1, 0, w - 1)];
    const float4 right = current[y * w + clampInt(x + 1, 0, w - 1)];
    const float4 up = current[clampInt(y - 1, 0, h - 1) * w + x];
    const float4 down = current[clampInt(y + 1, 0, h - 1) * w + x];
    next[i] = float4(0.25f * (left.xyz + right.xyz + up.xyz + down.xyz), known.w);
}

// Converts the filled colour to 8-bit RGBA.
kernel void to_rgba(device const float4* src [[buffer(0)]],
                    device uchar4* out [[buffer(1)]],
                    constant ImageParams& p [[buffer(2)]],
                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const float3 c = clamp(round(src[i].xyz), float3(0.0f), float3(255.0f));
    out[i] = uchar4(uchar(c.x), uchar(c.y), uchar(c.z), 255);
}

// Multi-scale harmonic fill. The fill is first solved on a quarter-resolution
// grid, where each Jacobi step spreads information four times as far, and then
// refined at full resolution. Downsampling averages colour and disagreement
// over each 4x4 block; upsampling is nearest-neighbour, and the refinement
// removes its blockiness.
struct HarmonicScaleParams {
    uint fullWidth;
    uint fullHeight;
    uint lowWidth;
    uint lowHeight;
    float threshold;
};

kernel void harmonic_downsample(device const float4* full [[buffer(0)]],
                                device float4* low [[buffer(1)]],
                                constant HarmonicScaleParams& p [[buffer(2)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.lowWidth || gid.y >= p.lowHeight) return;
    float3 colour = float3(0.0f);
    float disagreement = 0.0f;
    for (uint dy = 0; dy < 4; dy++) {
        const uint sy = min(gid.y * 4 + dy, p.fullHeight - 1);
        for (uint dx = 0; dx < 4; dx++) {
            const uint sx = min(gid.x * 4 + dx, p.fullWidth - 1);
            const float4 v = full[sy * p.fullWidth + sx];
            colour += v.xyz;
            disagreement += v.w;
        }
    }
    low[gid.y * p.lowWidth + gid.x] = float4(colour / 16.0f, disagreement / 16.0f);
}

kernel void harmonic_upsample(device const float4* low [[buffer(0)]],
                              device const float4* full [[buffer(1)]],
                              device float4* out [[buffer(2)]],
                              constant HarmonicScaleParams& p [[buffer(3)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.fullWidth || gid.y >= p.fullHeight) return;
    const uint i = gid.y * p.fullWidth + gid.x;
    const uint lx = min(gid.x / 4, p.lowWidth - 1);
    const uint ly = min(gid.y / 4, p.lowHeight - 1);
    out[i] = float4(low[ly * p.lowWidth + lx].xyz, full[i].w);
}

// Averages two 8-bit RGBA canvases into the first one (in place is safe: each thread touches one pixel).
kernel void average_rgba(device uchar4* a [[buffer(0)]],
                         device const uchar4* b [[buffer(1)]],
                         device uchar4* out [[buffer(2)]],
                         constant ImageParams& p [[buffer(3)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const uchar4 x = a[i];
    const uchar4 y = b[i];
    out[i] = uchar4(uchar((uint(x.r) + uint(y.r) + 1) / 2), uchar((uint(x.g) + uint(y.g) + 1) / 2),
                    uchar((uint(x.b) + uint(y.b) + 1) / 2), 255);
}

struct EnsembleParams {
    uint width;
    uint height;
    uint hasClassical;
    uint hasAmt;
    float amtCount;  // number of AMT variants summed in amtSum
};

// Per-pixel mean of the layers that are present: learned (always), classical and AMT. AMT is a planar float
// sum over its variants (0...1), averaged here over amtCount and scaled to 0...255. Each channel is rounded once, so the result matches
// the float mean of the layers rather than a chain of 8-bit averages. Learned and output may alias.
kernel void ensemble_rgba(device const uchar4* learned [[buffer(0)]],
                          device const uchar4* classical [[buffer(1)]],
                          device const float* amtSum [[buffer(2)]],
                          device uchar4* out [[buffer(3)]],
                          constant EnsembleParams& p [[buffer(4)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= p.width || gid.y >= p.height) return;
    const uint i = gid.y * p.width + gid.x;
    const uchar4 l = learned[i];
    const uchar4 c = classical[i];
    const uint n = p.width * p.height;  // amtSum is planar: three planes of n floats, in 0...1 units
    const float3 a = float3(amtSum[i], amtSum[n + i], amtSum[2 * n + i]) * (255.0f / p.amtCount);
    float count = 1.0f;
    float3 sum = float3(l.r, l.g, l.b);
    if (p.hasClassical) { sum += float3(c.r, c.g, c.b); count += 1.0f; }
    if (p.hasAmt) { sum += a; count += 1.0f; }
    const float3 mean = clamp(sum / count + 0.5f, 0.0f, 255.0f);
    out[i] = uchar4(uchar(mean.x), uchar(mean.y), uchar(mean.z), 255);
}
