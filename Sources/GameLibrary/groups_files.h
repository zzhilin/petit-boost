// The jobs of the game that groups.h replaces, and the text of each replacement. The fields are explained at GroupsFile
// in groups.h.
#define GROUPS_TEXT(...) #__VA_ARGS__ // plain code instead of quotes; the comments in it are only for readers
static GroupsFile groupsFiles[] = {
    {"0065", "cs_260791e3_9069ca78e7450a285173431b3e52c5c25299e473", 64, 1, 256, 1, 64, 1, 1, 0, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::write> u0 [[id(5)]];
           ulong mu0 [[id(6)]];
           texture2d<float, access::write> u1 [[id(7)]];
           ulong mu1 [[id(8)]];
           texture2d<float, access::write> u2 [[id(9)]];
           ulong mu2 [[id(10)]];
           texture2d<float, access::write> u3 [[id(11)]];
           ulong mu3 [[id(12)]];
           texture2d<float, access::write> u4 [[id(13)]];
           ulong mu4 [[id(14)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         // The depth pyramid: every pixel of a level is the smallest of four pixels of the level before, four levels
         // per job. The original has one tile of 8x8 pixels per group, numbered row by row, one pixel per thread, and
         // hands the values on through shared memory with three barriers. Here one group does four tiles and a thread
         // four pixels; it reads everything before it writes (one after the other costs 10% more). The minimums are
         // taken in the original's order: with 0 and -0 that makes a difference.
         kernel void cs_260791e3_9069ca78e7450a285173431b3e52c5c25299e473(
             uint3 gr [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
             ushort sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &k [[buffer(0)]]) {
           constant float4 *c = k.cb0;
           uint wide = uint(c[0].z + 1e-10) + 7, across = wide >> 3,
                tile = uint(c[1].x + 1e-10) + gr.x * 4 + sg * 2 + (lane >> 4);
           // the tile, and this thread's pixel of the second level
           uint2 at = wide < 8 ? uint2(~0u) : uint2(tile % across, tile / across),
                 p = at * 4 + uint2((lane & 1) | (lane >> 1 & 2), (lane >> 1 & 1) | (lane >> 2 & 2));
           uint first = uint(c[0].x * 4), end = uint(min((c[0].x + 1) * 4, c[0].y));
           float2 size = c[0].x == 0 ? c[3].xy * 0.5 : c[0].zw, from = float2(t.t0.get_width(), t.t0.get_height());
           float4 v;
           // exactly two to one: then the four samples are the four pixels of one gather
           bool whole = all(from == size * 2) && all(abs(c[2].zw * from - 1) < 1e-4);
           // lower left, lower right, upper right, upper left
           float4 g[4];
           if (whole)
             for (uint i = 0; i < 4; i++)
               g[i] = t.t0.gather(t.s0, min((float2(p * 2 + uint2(i & 1, i >> 1)) + 0.5) / size, 1.0));
           else
             for (uint i = 0; i < 4; i++) {
               float2 uv = (float2(p * 2 + uint2(i & 1, i >> 1)) + 0.5) / size;
               float4 a = min(c[2].zwzw * float4(-0.5, 0.5, 0.5, 0.5) + uv.xyxy, 1.0),
                      b = min(c[2].zwzw * float4(-0.5, -0.5, 0.5, -0.5) + uv.xyxy, 1.0);
               g[i] = float4(t.t0.sample(t.s0, a.xy, level(0)).x, t.t0.sample(t.s0, a.zw, level(0)).x,
                             t.t0.sample(t.s0, b.zw, level(0)).x, t.t0.sample(t.s0, b.xy, level(0)).x);
             }
           v = min(min(float4(g[0].y, g[1].y, g[2].y, g[3].y), float4(g[0].z, g[1].z, g[2].z, g[3].z)),
                   min(float4(g[0].x, g[1].x, g[2].x, g[3].x), float4(g[0].w, g[1].w, g[2].w, g[3].w)));
           for (uint i = 0; i < 4; i++) t.u0.write(float4(v[i]), p * 2 + uint2(i & 1, i >> 1));
           if (first + 1 >= end) return;
           float x = min(min(v.z, v.w), min(v.x, v.y));
           t.u1.write(float4(x), p);
           if (first + 2 >= end) return;
           x = min(x, quad_shuffle_xor(x, 1));
           x = min(quad_shuffle_xor(x, 2), x);
           if (!(lane & 3)) t.u2.write(float4(x), p >> 1);
           if (first + 3 >= end) return;
           x = min(x, simd_shuffle_xor(x, 4));
           x = min(simd_shuffle_xor(x, 8), x);
           if (!(lane & 15)) {
             t.u3.write(float4(x), at);
             t.u4.write(float4(x), at);
           }
         })},
    {"0442", "cs_f19b063a_9069ca78e7450a285173431b3e52c5c25299e473", 16, 32, 16, 32, 1, 64, 0, -1, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::read_write> u0 [[id(5)]];
           ulong mu0 [[id(6)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_f19b063a_9069ca78e7450a285173431b3e52c5c25299e473(
             uint2 gr [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
             uint sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 id = gr * uint2(16, 32) + uint2(sg % 16, sg / 16 * 32 + lane);
           float2 sz = float2(t.u0.get_width(), t.u0.get_height()), uv = (float2(id) + 0.5) / sz;
           float s = c.cb0[2].x;
           float2 A = float2((t.t0.sample(t.s0, uv, level(0), int2(0, -6)).xy - 0.5) * s), B = float2(16384);
           if (lane < 12) B = float2((t.t0.sample(t.s0, uv + float2(0, 26 / sz.y), level(0)).xy - 0.5) * s);
           float2 E = float2(16384), A2 = min(A, simd_shuffle_and_fill_down(A, B, 1)),
                  B2 = min(B, simd_shuffle_and_fill_down(B, E, 1));
           float2 A4 = min(A2, simd_shuffle_and_fill_down(A2, B2, 2)),
                  B4 = min(B2, simd_shuffle_and_fill_down(B2, E, 2));
           float2 A8 = min(A4, simd_shuffle_and_fill_down(A4, B4, 4)),
                  B8 = min(B4, simd_shuffle_and_fill_down(B4, E, 4));
           float2 m = min(A8, simd_shuffle_and_fill_down(A8, B8, 5));
           if (all(id < uint2(sz))) t.u0.write(float4(m * c.cb0[2].y + 0.5, 0, 0), id);
         })},
    {"0444", "cs_59126437_9069ca78e7450a285173431b3e52c5c25299e473", 32, 16, 32, 16, 64, 1, 0, -1, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::read_write> u0 [[id(5)]];
           ulong mu0 [[id(6)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_59126437_9069ca78e7450a285173431b3e52c5c25299e473(
             uint2 gr [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
             uint row [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 id = gr * uint2(32, 16) + uint2(lane, row);
           float2 sz = float2(t.u0.get_width(), t.u0.get_height()), uv = (float2(id) + 0.5) / sz;
           float s = c.cb0[2].x;
           float a = (t.t0.sample(t.s0, uv, level(0), int2(-6, 0)).x - 0.5) * s, b = 16384;
           if (lane < 12) b = (t.t0.sample(t.s0, uv + float2(26 / sz.x, 0), level(0)).x - 0.5) * s;
           float2 A = float2(a, -fabs(a)), B = float2(b, lane < 12 ? -fabs(b) : 16384.0f);
           float2 A2 = min(A, simd_shuffle_and_fill_down(A, B, 1)),
                  B2 = min(B, simd_shuffle_and_fill_down(B, float2(16384), 1));
           float2 A4 = min(A2, simd_shuffle_and_fill_down(A2, B2, 2)),
                  B4 = min(B2, simd_shuffle_and_fill_down(B2, float2(16384), 2));
           float2 A8 = min(A4, simd_shuffle_and_fill_down(A4, B4, 4)),
                  B8 = min(B4, simd_shuffle_and_fill_down(B4, float2(16384), 4));
           float2 m = min(A8, simd_shuffle_and_fill_down(A8, B8, 5));
           if (all(id < uint2(sz))) t.u0.write(float4(m.y * c.cb0[2].y + 0.5, m.x * c.cb0[2].y + 0.5, 0, 0), id);
         })},
    {"0446", "cs_9adc6be7_9069ca78e7450a285173431b3e52c5c25299e473", 16, 32, 16, 32, 1, 64, 0, -1, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::read_write> u0 [[id(5)]];
           ulong mu0 [[id(6)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_9adc6be7_9069ca78e7450a285173431b3e52c5c25299e473(
             uint2 gr [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
             uint sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 id = gr * uint2(16, 32) + uint2(sg % 16, sg / 16 * 32 + lane);
           float2 sz = float2(t.u0.get_width(), t.u0.get_height()), uv = (float2(id) + 0.5) / sz;
           float s = c.cb0[2].x;
           float2 A = (t.t0.sample(t.s0, uv, level(0), int2(0, -6)).xy - 0.5) * s, B = 0;
           if (lane < 12) B = (t.t0.sample(t.s0, uv + float2(0, 26 / sz.y), level(0)).xy - 0.5) * s;
           float2 A2 = A + simd_shuffle_and_fill_down(A, B, 1), B2 = B + simd_shuffle_and_fill_down(B, float2(0), 1);
           float2 A4 = A2 + simd_shuffle_and_fill_down(A2, B2, 2),
                  B4 = B2 + simd_shuffle_and_fill_down(B2, float2(0), 2);
           float2 m = A4 + simd_shuffle_and_fill_down(A4, B4, 4) + simd_shuffle_and_fill_down(A4, B4, 8) +
                      simd_shuffle_and_fill_down(A, B, 12);
           if (all(id < uint2(sz))) t.u0.write(float4(m * 0.07692308 * c.cb0[2].y + 0.5, 0, 0), id);
         })},
    {"0447", "cs_831def62_9069ca78e7450a285173431b3e52c5c25299e473", 32, 16, 32, 16, 64, 1, 0, -1, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::read_write> u0 [[id(5)]];
           ulong mu0 [[id(6)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_831def62_9069ca78e7450a285173431b3e52c5c25299e473(
             uint2 gr [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
             uint sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 id = gr * uint2(32, 16) + uint2(lane, sg);
           float2 sz = float2(t.u0.get_width(), t.u0.get_height()), uv = (float2(id) + 0.5) / sz;
           float s = c.cb0[2].x;
           float2 A = (t.t0.sample(t.s0, uv, level(0), int2(-6, 0)).xy - 0.5) * s, B = 0;
           if (lane < 12) B = (t.t0.sample(t.s0, uv + float2(26 / sz.x, 0), level(0)).xy - 0.5) * s;
           float2 A2 = A + simd_shuffle_and_fill_down(A, B, 1), B2 = B + simd_shuffle_and_fill_down(B, float2(0), 1);
           float2 A4 = A2 + simd_shuffle_and_fill_down(A2, B2, 2),
                  B4 = B2 + simd_shuffle_and_fill_down(B2, float2(0), 2);
           float2 m = A4 + simd_shuffle_and_fill_down(A4, B4, 4) + simd_shuffle_and_fill_down(A4, B4, 8) +
                      simd_shuffle_and_fill_down(A, B, 12);
           if (all(id < uint2(sz))) t.u0.write(float4(m * 0.07692308 * c.cb0[2].y + 0.5, 0, 0), id);
         })},
    {"0452", "cs_bda8b130_9069ca78e7450a285173431b3e52c5c25299e473", 256, 1, 32, 16, 8, 8, 0, -1, -1,
     GROUPS_TEXT(
         struct T1 {
           texture2d<float> t0 [[id(0)]];
           ulong mt0 [[id(1)]];
           texture2d<float> t1 [[id(2)]];
           ulong mt1 [[id(3)]];
           texture2d<float, access::write> u0 [[id(4)]];
           ulong mu0 [[id(5)]];
           texture2d<float, access::write> u1 [[id(6)]];
           ulong mu1 [[id(7)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_bda8b130_9069ca78e7450a285173431b3e52c5c25299e473(
             uint3 gr [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
             ushort sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 tile = gr.xy * uint2(4, 2) + uint2(sg % 4, sg / 4), p = tile * 8 + uint2(lane & 7, lane >> 3),
                 e = uint2(t.t0.get_width(), t.t0.get_height()) - 1;
           uint2 a = min(p, e), b = min(p + uint2(0, 4), e);
           float2 n0 = float2(t.t1.read(a).xy), n1 = float2(t.t1.read(b).xy);
           float f0 = float(t.t0.read(a).x), f1 = float(t.t0.read(b).x);
           float3 lo = simd_min(min(float3(n0, f0), float3(n1, f1))),
                  hi = simd_max(max(float3(n0, f0), float3(n1, f1)));
           if (lane == 0) {
             float s = c.cb0[2].x, k = c.cb0[2].y;
             float3 l = (float3(lo) - 0.5) * s, h = (float3(hi) - 0.5) * s, m = min(l, h), M = max(l, h);
             t.u0.write(float4(min(m.x, 0.0f), min(M.x, 0.0f), min(m.y, 0.0f), min(M.y, 0.0f)) * k + 0.5, tile);
             t.u1.write(float4(max(m.z, 0.0f) * k + 0.5, max(M.z, 0.0f) * k + 0.5, 0, 0), tile);
           }
         })},
    {"0456", "cs_477553e2_9069ca78e7450a285173431b3e52c5c25299e473", 32, 16, 32, 16, 8, 8, 0, -1, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::read> t1 [[id(5)]];
           ulong mt1 [[id(6)]];
           texture2d<float, access::read_write> u0 [[id(7)]];
           ulong mu0 [[id(8)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_477553e2_9069ca78e7450a285173431b3e52c5c25299e473(
             uint2 gr [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
             ushort sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 id = gr * uint2(32, 16) + uint2(sg % 4, sg / 4) * uint2(8, 4) +
                      uint2((lane & 1) | (lane >> 1 & 6), (lane >> 1 & 1) | (lane >> 3 & 2)),
                 e = uint2(t.u0.get_width(), t.u0.get_height());
           float3 o = 0;
           // two of the four neighbours are in the same group of four threads
           if (!((0.5 - t.t1.read(id / 8).z) * c.cb0[2].x <= 0.2)) {
             float2 uv = (float2(id) + 0.5) / float2(e);
             // left and right may be exchanged, so may up and down
             float3 m = t.t0.sample(t.s0, uv, level(0)).xyz, r = quad_shuffle_xor(m, 1), d = quad_shuffle_xor(m, 2),
                    l = t.t0.sample(t.s0, uv + float2(lane & 1 ? 1.0f : -1.0f, 0) / float2(e), level(0)).xyz,
                    u = t.t0.sample(t.s0, uv + float2(0, lane & 2 ? 1.0f : -1.0f) / float2(e), level(0)).xyz;
             float3 lo = max(min(d, u), min(l, r)), hi = min(max(d, u), max(l, r));
             o = max(min(m, max(hi, lo)), min(hi, lo));
           }
           if (all(id < e)) t.u0.write(float4(o, 0), id);
         })},
    {"0457", "cs_30b8c26c_9069ca78e7450a285173431b3e52c5c25299e473", 32, 16, 32, 16, 8, 8, 0, -1, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           texture2d<float> t0 [[id(3)]];
           ulong mt0 [[id(4)]];
           texture2d<float, access::read> t1 [[id(5)]];
           ulong mt1 [[id(6)]];
           texture2d<float, access::read_write> u0 [[id(7)]];
           ulong mu0 [[id(8)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         kernel void cs_30b8c26c_9069ca78e7450a285173431b3e52c5c25299e473(
             uint2 gr [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
             ushort sg [[simdgroup_index_in_threadgroup]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
           uint2 id = gr * uint2(32, 16) + uint2(sg % 4, sg / 4) * uint2(8, 4) +
                      uint2((lane & 1) | (lane >> 1 & 6), (lane >> 1 & 1) | (lane >> 3 & 2)),
                 e = uint2(t.u0.get_width(), t.u0.get_height());
           float3 o = 0;
           // two of the four neighbours are in the same group of four threads
           if (!((t.t1.read(id / 8).y - 0.5) * c.cb0[2].x <= 0.2)) {
             float2 uv = (float2(id) + 0.5) / float2(e);
             // left and right may be exchanged, so may up and down
             float3 m = t.t0.sample(t.s0, uv, level(0)).xyz, r = quad_shuffle_xor(m, 1), d = quad_shuffle_xor(m, 2),
                    l = t.t0.sample(t.s0, uv + float2(lane & 1 ? 1.0f : -1.0f, 0) / float2(e), level(0)).xyz,
                    u = t.t0.sample(t.s0, uv + float2(0, lane & 2 ? 1.0f : -1.0f) / float2(e), level(0)).xyz;
             float3 lo = max(min(d, u), min(l, r)), hi = min(max(d, u), max(l, r));
             o = max(min(m, max(hi, lo)), min(hi, lo));
           }
           if (all(id < e)) t.u0.write(float4(o, 0), id);
         })},
    {"0459", "cs_7d67483f_9069ca78e7450a285173431b3e52c5c25299e473", 32, 16, 32, 16, 8, 8, 0, 0, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           sampler s1 [[id(3)]];
           sampler c1 [[id(4)]];
           ulong ms1 [[id(5)]];
           texture2d<float> t0 [[id(6)]];
           ulong mt0 [[id(7)]];
           texture2d<float> t1 [[id(8)]];
           ulong mt1 [[id(9)]];
           texture2d<float, access::read> t2 [[id(10)]];
           ulong mt2 [[id(11)]];
           texture2d<float, access::read_write> u0 [[id(12)]];
           ulong mu0 [[id(13)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         // All pixels of a tile look at the same offsets. Only the reads of the sharpness are shared: one gather reads
         // one offset for 2x2 pixels, four threads read four offsets, then each one gets the four numbers of its own
         // pixel. Everything else is computed in exactly the original's order, so not one bit is different. Where it
         // says fma() and s0..s3, the order matters: written as a plain sum, Metal's compiler regroups it, and the last
         // bit changes. v[me ^ 0], v[me ^ 1], v[me ^ 2], v[me ^ 3]
         static inline float4 turn(float4 v, ushort me) {
           v = me & 1 ? v.yxwz : v;
           return me & 2 ? v.zwxy : v;
         }
         // g: gather's order (lower left, lower right, upper right, upper left)
         static inline float4 mine(float4 g, ushort me) {
           float4 v = turn(g.wzxy, me);
           return turn(float4(v.x, simd_shuffle_xor(v.y, ushort(4)), simd_shuffle_xor(v.z, ushort(8)),
                              simd_shuffle_xor(v.w, ushort(12))),
                       me);
         }
         // All 48 offsets of a tile have only 12 different distances per axis (here for a radius of 1). Where one of
         // them ends so near to the border between two pixels that the sampler, which rounds, may take another pixel
         // than floor(), each thread of the tile reads its own pixels, as the original does. Every lane checks one
         // distance.
         constant float away[12] = {0.827936488, 0.221844913, 0.742307548, 0.428571462, 0.606091575, 0.857142925,
                                    0.475125514, 0.317468719, 0.111480189, 0.560448757, 0.202030518, 0.285714298};
         static inline bool border(float r, float2 texel, float2 size, ushort lane) {
           return simd_any(any(fabs(texel * size - 1) > 1e-6) ||
                           fabs(fract(r * away[lane % 12]) - 0.5) < max(size.x, size.y) * 4e-7);
         } struct Sum {
           float3 a;
           float w;
         };
         template <bool own>
         static inline void ring(constant T1 &t, float2 texel, float2 uv, float2 corner, float2 size, ushort me,
                                 float s, float r, float k, float2 v, float2 turnBy, int n, thread Sum &z) {
           // this thread's offset, in pixels
           for (int i = 0; i < n; i++) {
             v = float2(dot(v, float2(turnBy.x, -turnBy.y)), dot(v, turnBy.yx));
             float2 u = float2(-v.y, v.x), o = me & 2 ? u : v;
             o = (me & 1 ? -o : o) * texel * size;
             float4 e;
             if (own)
               e = float4(t.t1.sample(t.s0, v * texel + uv, level(0)).x, t.t1.sample(t.s0, -v * texel + uv, level(0)).x,
                          t.t1.sample(t.s0, u * texel + uv, level(0)).x,
                          t.t1.sample(t.s0, -u * texel + uv, level(0)).x);
             else e = mine(t.t1.gather(t.s0, (floor(corner + o) + 1) / size), me); // the point between the four texels
             e -= 0.5;
             float4 c = e * s, m = saturate(fma(e, float4(s), float4(-0.2)));
             float w0 =
                       c.x < 0 ? 0 : m.x * saturate(fma(-r, k, fabs(c.x)) + 0.5) * 0.318309873 / max(c.x * c.x, 0.0625),
                   w1 =
                       c.y < 0 ? 0 : m.y * saturate(fma(-r, k, fabs(c.y)) + 0.5) * 0.318309873 / max(c.y * c.y, 0.0625);
             float2 q = 1 / (max(c.zw * c.zw, 0.0625) * 3.141592741);
             float w2 = c.z < 0 ? 0 : q.x * (m.z * saturate(fma(-r, k, fabs(c.z)) + 0.5)),
                   w3 = c.w < 0 ? 0 : q.y * (m.w * saturate(fma(-r, k, fabs(c.w)) + 0.5));
             z.w = w3 + (w2 + (w1 + (w0 + z.w)));
             float3 s0 = t.t0.sample(t.s0, v * texel + uv, level(0)).xyz,
                    s1 = t.t0.sample(t.s0, -v * texel + uv, level(0)).xyz,
                    s2 = t.t0.sample(t.s0, u * texel + uv, level(0)).xyz,
                    s3 = t.t0.sample(t.s0, -u * texel + uv, level(0)).xyz;
             z.a = fma(s3, w3, fma(s2, w2, fma(s1, w1, fma(s0, w0, z.a))));
           }
         } kernel void cs_7d67483f_9069ca78e7450a285173431b3e52c5c25299e473(uint2 gr [[threadgroup_position_in_grid]],
                                                                            ushort lane [[thread_index_in_simdgroup]],
                                                                            ushort sg
                                                                            [[simdgroup_index_in_threadgroup]],
                                                                            constant T1 &t [[buffer(1)]],
                                                                            constant T0 &c [[buffer(0)]]) {
           uint2 four = gr * uint2(32, 16) + uint2(sg % 4, sg / 4) * uint2(8, 4) + uint2(lane >> 4 << 2, 0),
                 e = uint2(t.u0.get_width(), t.u0.get_height()),
                 id = four + uint2((lane & 1) | (lane >> 1 & 2), (lane >> 1 & 1) | (lane >> 2 & 2));
           ushort me = lane >> 2 & 3;
           float s = c.cb0[2].x;
           float2 size = float2(e), tile = t.t2.read(id / 8).xy;
           float r = (tile.y - 0.5) * s;
           float4 o = 0;
           if (!(r <= 0.2)) {
             if ((0.5 - tile.x) * s + r < max(r * 0.05, 0.1)) {
               float2 uv = (float2(id) + 0.5) / size, v = r * float2(0.784628212, 0.156072259);
               float3 a = 0;
               for (int i = 0; i < 4; i++) {
                 v = float2(dot(v, float2(0.923879504, -0.382683456)), dot(v, float2(0.382683456, 0.923879504)));
                 float2 d = v * c.cb0[0].xy, f = float2(-v.y, v.x) * c.cb0[0].xy;
                 a += t.t0.sample(t.s1, uv + d, level(0)).xyz;
                 a += t.t0.sample(t.s1, uv - d, level(0)).xyz;
                 a += t.t0.sample(t.s1, uv + f, level(0)).xyz;
                 a += t.t0.sample(t.s1, uv - f, level(0)).xyz;
               }
               v = float2(r * 0.4, 0);
               for (int i = 0; i < 2; i++) {
                 v = float2(dot(v, float2(0.707106769, -0.707106769)), dot(v, float2(0.707106769)));
                 float2 d = v * c.cb0[0].xy, f = float2(-v.y, v.x) * c.cb0[0].xy;
                 a += t.t0.sample(t.s1, uv + d, level(0)).xyz;
                 a += t.t0.sample(t.s1, uv - d, level(0)).xyz;
                 a += t.t0.sample(t.s1, uv + f, level(0)).xyz;
                 a += t.t0.sample(t.s1, uv - f, level(0)).xyz;
               }
               o = float4((a + t.t0.sample(t.s1, uv, level(0)).xyz) * 0.04, 1);
             } else {
               uint2 block = four + uint2(lane & 1, lane >> 1 & 1) * 2;
               id = block + uint2(me & 1, me >> 1);
               float2 uv = (float2(id) + 0.5) / size, k = float2(block) + 0.5, texel = c.cb0[0].xy;
               Sum z = {float3(0), 0};
               if (border(r, texel, size, lane)) {
                 ring<true>(t, texel, uv, k, size, me, s, r, 0.857142925, float2(r * 0.857142925, 0),
                            float2(0.965925813, 0.258819044), 6, z);
                 ring<true>(t, texel, uv, k, size, me, s, r, 0.571428597, r * float2(0.560448766, 0.111480191),
                            float2(0.923879504, 0.382683456), 4, z);
                 ring<true>(t, texel, uv, k, size, me, s, r, 0.285714298, float2(r * 0.285714298, 0),
                            float2(0.707106769, 0.707106769), 2, z);
               } else {
                 ring<false>(t, texel, uv, k, size, me, s, r, 0.857142925, float2(r * 0.857142925, 0),
                             float2(0.965925813, 0.258819044), 6, z);
                 ring<false>(t, texel, uv, k, size, me, s, r, 0.571428597, r * float2(0.560448766, 0.111480191),
                             float2(0.923879504, 0.382683456), 4, z);
                 ring<false>(t, texel, uv, k, size, me, s, r, 0.285714298, float2(r * 0.285714298, 0),
                             float2(0.707106769, 0.707106769), 2, z);
               }
               float e0 = t.t1.sample(t.s0, uv, level(0)).x - 0.5, x = e0 * s,
                     w = x < 0 ? 0 : saturate(fma(e0, s, -0.2f)) * 0.318309873 / max(x * x, 0.0625);
               float all_ = w + z.w;
               o = float4((all_ == 0 ? 0 : 1 / all_) * (t.t0.sample(t.s0, uv, level(0)).xyz * w + z.a), 0);
             }
           }
           if (all(id < e)) t.u0.write(o, id);
         })},
    {"0460", "cs_f0973164_9069ca78e7450a285173431b3e52c5c25299e473", 32, 16, 32, 16, 8, 8, 0, 0, 16,
     GROUPS_TEXT(
         struct T1 {
           sampler s0 [[id(0)]];
           sampler c0 [[id(1)]];
           ulong ms0 [[id(2)]];
           sampler s1 [[id(3)]];
           sampler c1 [[id(4)]];
           ulong ms1 [[id(5)]];
           texture2d<float> t0 [[id(6)]];
           ulong mt0 [[id(7)]];
           texture2d<float> t1 [[id(8)]];
           ulong mt1 [[id(9)]];
           texture2d<float, access::read> t2 [[id(10)]];
           ulong mt2 [[id(11)]];
           texture2d<float, access::read_write> u0 [[id(12)]];
           ulong mu0 [[id(13)]];
           texture2d<float, access::write> u1 [[id(14)]];
           ulong mu1 [[id(15)]];
         };
         struct T0 { constant float4 *cb0 [[id(0)]]; };
         // All pixels of a tile look at the same offsets. Only the reads of the sharpness are shared: one gather reads
         // one offset for 2x2 pixels, four threads read four offsets, then each one gets the four numbers of its own
         // pixel. Everything else is computed in exactly the original's order, so not one bit is different. Where it
         // says fma() and s0..s3, the order matters: written as a plain sum, Metal's compiler regroups it, and the last
         // bit changes. v[me ^ 0], v[me ^ 1], v[me ^ 2], v[me ^ 3]
         static inline float4 turn(float4 v, ushort me) {
           v = me & 1 ? v.yxwz : v;
           return me & 2 ? v.zwxy : v;
         }
         // g: gather's order (lower left, lower right, upper right, upper left)
         static inline float4 mine(float4 g, ushort me) {
           float4 v = turn(g.wzxy, me);
           return turn(float4(v.x, simd_shuffle_xor(v.y, ushort(4)), simd_shuffle_xor(v.z, ushort(8)),
                              simd_shuffle_xor(v.w, ushort(12))),
                       me);
         }
         // All 48 offsets of a tile have only 12 different distances per axis (here for a radius of 1). Where one of
         // them ends so near to the border between two pixels that the sampler, which rounds, may take another pixel
         // than floor(), each thread of the tile reads its own pixels, as the original does. Every lane checks one
         // distance.
         constant float away[12] = {0.827936488, 0.221844913, 0.742307548, 0.428571462, 0.606091575, 0.857142925,
                                    0.475125514, 0.317468719, 0.111480189, 0.560448757, 0.202030518, 0.285714298};
         static inline bool border(float r, float2 texel, float2 size, ushort lane) {
           return simd_any(any(fabs(texel * size - 1) > 1e-6) ||
                           fabs(fract(r * away[lane % 12]) - 0.5) < max(size.x, size.y) * 4e-7);
         } struct Sum {
           float3 a;
           float w, n;
         };
         template <bool own>
         static inline void ring(constant T1 &t, float2 texel, float2 uv, float2 corner, float2 size, ushort me,
                                 float s, float r, float k, float2 v, float2 turnBy, int n, thread Sum &z) {
           // the point between the four texels
           for (int i = 0; i < n; i++) {
             v = float2(dot(v, float2(turnBy.x, -turnBy.y)), dot(v, turnBy.yx));
             float2 u = float2(-v.y, v.x), o = me & 2 ? u : v;
             o = (me & 1 ? -o : o) * texel * size;
             o = (floor(corner + o) + 1) / size;
             float4 c, e;
             if (own) {
               float2 g0 = t.t1.sample(t.s0, v * texel + uv, level(0)).xy,
                      g1 = t.t1.sample(t.s0, -v * texel + uv, level(0)).xy,
                      g2 = t.t1.sample(t.s0, u * texel + uv, level(0)).xy,
                      g3 = t.t1.sample(t.s0, -u * texel + uv, level(0)).xy;
               c = float4(g0.x, g1.x, g2.x, g3.x);
               e = float4(g0.y, g1.y, g2.y, g3.y);
             } else {
               c = mine(t.t1.gather(t.s0, o, int2(0), component::x), me);
               e = mine(t.t1.gather(t.s0, o, int2(0), component::y), me);
             }
             c = (c - 0.5) * s;
             e -= 0.5;
             float4 y = e * s;
             float4 q = saturate(fma(float4(r), float4(-k), fabs(c)) + 0.5), p = 0.318309873 / max(c * c, 0.0625),
                    m = select(float4(0), float4(1), y < 0) * saturate(fma(-e, float4(s), float4(-0.2)));
             z.n = m.w + (m.z + (m.y + (m.x + z.n)));
             z.w = fma(q.w, p.w, fma(q.z, p.z, fma(q.y, p.y, fma(q.x, p.x, z.w))));
             float3 s0 = t.t0.sample(t.s0, v * texel + uv, level(0)).xyz,
                    s1 = t.t0.sample(t.s0, -v * texel + uv, level(0)).xyz,
                    s2 = t.t0.sample(t.s0, u * texel + uv, level(0)).xyz,
                    s3 = t.t0.sample(t.s0, -u * texel + uv, level(0)).xyz;
             z.a = fma(s3, q.w * p.w, fma(s2, q.z * p.z, fma(s1, q.y * p.y, fma(s0, q.x * p.x, z.a))));
           }
         }
         // four offsets at right angles, evenly weighted
         static inline void even(constant T1 &t, float2 uv, float2 v, float2 texel, float s, thread float3 &a,
                                 thread float &n) {
           float2 d[4] = {v * texel, -v * texel, float2(-v.y, v.x) * texel, float2(v.y, -v.x) * texel};
           for (int j = 0; j < 4; j++) {
             n += saturate(fma(t.t1.sample(t.s1, uv + d[j], level(0)).y - 0.5f, -s, -0.2f));
             a += t.t0.sample(t.s1, uv + d[j], level(0)).xyz;
           }
         } kernel void cs_f0973164_9069ca78e7450a285173431b3e52c5c25299e473(uint2 gr [[threadgroup_position_in_grid]],
                                                                            ushort lane [[thread_index_in_simdgroup]],
                                                                            ushort sg
                                                                            [[simdgroup_index_in_threadgroup]],
                                                                            constant T1 &t [[buffer(1)]],
                                                                            constant T0 &c [[buffer(0)]]) {
           uint2 four =
                     gr * uint2(32, 16) + uint2(sg % (32 / 8), sg / (32 / 8)) * uint2(8, 4) + uint2(lane >> 4 << 2, 0),
                 e = uint2(t.u0.get_width(), t.u0.get_height()),
                 id = four + uint2((lane & 1) | (lane >> 1 & 2), (lane >> 1 & 1) | (lane >> 2 & 2));
           ushort me = lane >> 2 & 3;
           float s = c.cb0[2].x;
           float2 size = float2(e);
           float4 tile = t.t2.read(id / 8);
           float near = (0.5 - tile.z) * s;
           float3 o = 0;
           float alpha = 0;
           if (!(near <= 0.2)) {
             float x0 = (tile.x - 0.5) * s, T = max(x0 * -0.05, 0.1), r = -x0;
             if ((tile.w - 0.5) * s + near < T && (tile.y - 0.5) * s - x0 < T) {
               float2 uv = (float2(id) + 0.5) / size;
               float3 a = t.t0.sample(t.s1, uv, level(0)).xyz;
               float n = saturate(fma(t.t1.sample(t.s1, uv, level(0)).y - 0.5f, -s, -0.2f));
               float2 v = float2(r * 0.4, 0);
               for (int i = 0; i < 2; i++) {
                 v = float2(dot(v, float2(0.707106769, -0.707106769)), dot(v, float2(0.707106769)));
                 even(t, uv, v, c.cb0[0].xy, s, a, n);
               }
               v = r * float2(0.784628212, 0.156072259);
               for (int i = 0; i < 4; i++) {
                 v = float2(dot(v, float2(0.923879504, -0.382683456)), dot(v, float2(0.382683456, 0.923879504)));
                 even(t, uv, v, c.cb0[0].xy, s, a, n);
               }
               o = a * 0.04;
               alpha = n * 0.04;
             }
             // r is -x0, the original writes x0 * -0.28...
             else {
               uint2 block = four + uint2(lane & 1, lane >> 1 & 1) * 2;
               id = block + uint2(me & 1, me >> 1);
               float2 uv = (float2(id) + 0.5) / size, k = float2(block) + 0.5, texel = c.cb0[0].xy,
                      e0 = t.t1.sample(t.s0, uv, level(0)).xy - 0.5, y = e0 * s;
               float w = 0.318309873 / max(y.x * y.x, 0.0625);
               Sum z = {w * t.t0.sample(t.s0, uv, level(0)).xyz, w,
                        (y.y < 0 ? 1.0f : 0.0f) * saturate(fma(-e0.y, s, -0.2f))};
               if (border(r, texel, size, lane)) {
                 ring<true>(t, texel, uv, k, size, me, s, r, 0.285714298, float2(x0 * -0.285714298, x0 * -0.0),
                            float2(0.707106769, 0.707106769), 2, z);
                 ring<true>(t, texel, uv, k, size, me, s, r, 0.571428597, x0 * float2(-0.560448766, -0.111480191),
                            float2(0.923879504, 0.382683456), 4, z);
                 ring<true>(t, texel, uv, k, size, me, s, r, 0.857142925, float2(x0 * -0.857142925, x0 * -0.0),
                            float2(0.965925813, 0.258819044), 6, z);
               } else {
                 ring<false>(t, texel, uv, k, size, me, s, r, 0.285714298, float2(x0 * -0.285714298, x0 * -0.0),
                             float2(0.707106769, 0.707106769), 2, z);
                 ring<false>(t, texel, uv, k, size, me, s, r, 0.571428597, x0 * float2(-0.560448766, -0.111480191),
                             float2(0.923879504, 0.382683456), 4, z);
                 ring<false>(t, texel, uv, k, size, me, s, r, 0.857142925, float2(x0 * -0.857142925, x0 * -0.0),
                             float2(0.965925813, 0.258819044), 6, z);
               }
               o = (z.w == 0 ? 0 : 1 / z.w) * z.a;
               alpha = z.w > 0 ? z.n * 0.020408163 : 0;
             }
           }
           if (all(id < e)) {
             t.u0.write(float4(o, 0), id);
             t.u1.write(float4(alpha, 0, 0, 0), id);
           }
         })},
};
