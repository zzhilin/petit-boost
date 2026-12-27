// corner.h: the corner shading (the game's "GTAO"), dark corners where things meet. It was the most expensive step of a
// frame. Hidden switch "corner" (part of "graphics"), on unless there is a file off-corner.
//
// For every pixel of a 5120x2880 picture the game's shader looks at the depth of a dozen places, up to 680 pixels away
// and different for each pixel. It takes the depth from the first level of a "pyramid" that the game makes once per
// frame: one number for 2x2 pixels, the farthest of the four. These far reads are what takes the time, every one of
// them has to come from memory. This file does two things:
//   - After the game has made the pyramid, a small own step makes two small copies of its first level, for blocks of 8
//     and 16 pixels (2.8 MB, 0.02 to 0.04 ms). An entry is the exact surface at ONE real place of its block, never a
//     mean value. Samples from 128 pixels on read these, so neighbours read the same few entries; nearer samples read
//     the game's pyramid as before.
//   - The game's shader is replaced by one that calculates the same with less work.
// Same number of samples, same reach, same noise. A far sample may take a neighbour of the place the original takes,
// another one in every frame, so on a flat surface the result is the same, and at edges it is the same on average
// (measured over 72 frames with the depth of two real pictures of the game: 0.00016 and 0.00025 darker on the whole, a
// twentieth of a step of 255, and in no square of 16x16 pixels off by half a step). What differs in a single frame is
// smaller, after the game's own blur, than what the original's noise changes from one frame to the next. Outside the
// game, at 5120x2880, own step included: a whole frame rebuilt from a recording, with the depth, normals and settings
// of a real picture, 11.6 -> 9.7 ms; the step alone in two real pictures 2.9 -> 0.8 ms. The three blur steps after it
// stay as they are: done in one step they would save another 0.05 ms, too little for the risk.
//
// A wrong picture must be impossible, so the game's own program always draws, unless everything is as expected:
//   - The two shaders are recognised by their names, which DXMT makes from the contents of the game's shaders. After an
//     update of the game that changes them, nothing happens.
//   - The image in the shader's table is exactly the one the copies were made from, and nothing has written to it
//     since: every step that draws into an image, writes to one from a shader or copies into one is looked at. A test
//     at every start checks that each of these ways is really noticed.
//   - The sampler ends at the edge of the image ("clamp to edge").
//   - The shader itself looks at the game's constants. Where they are not what the short way counts on, it does exactly
//     what the original does, step by step.
//
// DXMT orders all steps with fences only. The own step waits for the fence of the step that made the pyramid and
// updates the same one again, so whatever waits for the pyramid waits for the copies too. The small copies are an
// ordinary buffer, which Metal itself keeps in order, also from one command buffer to the next: the game makes the
// pyramid at the end of one and draws the corner shading at the start of the next.
//
// Needs from petit_boost.m: note(), featureOn(), isGame(), layerStart, layerEnd. Gives: cornerStart() when the library
// is loaded, and cornerDevice(), to call after compression.h, gpu_fix.h, groups.h and everything else that exchanges
// programs or command buffers (then the pyramid is made by the game's own program as seen from here, whatever really
// runs), but BEFORE smooth.h: that must see DXMT's calls first.
#include <dlfcn.h>
#include <os/lock.h>
#ifndef CORNER_SHADING // test builds look for the names of their own shaders
#define CORNER_SHADING "ps_6fee5571_4b4b89ac1d4568875f28f5b50d2bc1041a43714a" // the corner shading
#define CORNER_PYRAMID "cs_260791e3_9069ca78e7450a285173431b3e52c5c25299e473" // makes the pyramid
#endif
#ifndef CORNER_AGAIN
// for so many frames the original draws when the fast way is of no use, then it is tried again
#define CORNER_AGAIN 3000
#endif
#ifndef CORNER_REPORT
// after so many frames the shader writes down the game's constants again: the player may have changed a setting
#define CORNER_REPORT 600
#endif
#define CORNER_TURNS 24 // the game's noise comes back after so many frames: 6 angles for each of 4 distances
#ifndef CORNER_FAR
// from this distance on samples read the small copies. Tests also use "1e9f": then the picture must be the original's
// but for rounding
#define CORNER_FAR "128.0f"
#endif

// ======== the programs for the graphics chip ========
static NSString *const cornerHead = @"#include <metal_stdlib>\nusing namespace metal;\n#define FAR " CORNER_FAR "\n";
#define CORNER_TEXT(...) @ #__VA_ARGS__ // plain code instead of quotes; the comments in it are only for readers
static NSString *const cornerSource = CORNER_TEXT(
    // DXMT's table: sampler, normals, pyramid
    struct T1 {
      sampler s0, cube_s0;
      ulong meta_s0;
      texture2d<float> t0;
      ulong meta_t0;
      texture2d<float> t1;
      ulong meta_t1;
    };
    struct T0 { constant float4 *cb0; }; struct In { float4 reg1 [[user(reg1_0)]]; };
    // places of the picture in the pyramid's first level | the first place beyond it, if there is one | entries per row
    // of the small copies, number of the frame, first row of the second copy, does the game's sampler mix the four
    // nearest places? size of the picture | its share of the pyramid | places per block | from a position on the screen
    // (0 to 1) to an entry
    struct Own {
      uint2 size, last;
      uint wide, turn, row, mixes;
      float2 full, map, per, none;
      float4 k;
    };

    // ---- the small copies ----
    // of the depth at b: the flatter side, 0 where the two sides disagree (a thing one place wide)
    static float slope(float a, float b, float c) {
      float l = b - a, r = c - b, x = fabs(l), y = fabs(r);
      return l * r > 0 || max(x, y) > 8 * min(x, y) ? x < y ? l : r : 0;
    } static uint hash(uint2 q, uint l) {
      uint h = q.x * 0x9E3779B1u ^ q.y * 0x85EBCA77u ^ l * 0xC2B2AE3Du;
      h ^= h >> 15;
      h *= 0x2C1B3C6Du;
      h ^= h >> 12;
      h *= 0x297A2D39u;
      return h ^ h >> 15;
    }
    // Two small copies of the first level, for blocks of 4x4 and 8x8 places (8 and 16 pixels). An entry is the plane
    // through ONE real place of its block, never a mean value: A, B with depth = A + B.x * x + B.y * y, x and y from 0
    // to 1 across the picture. At its own place that is exactly the depth there, and on a flat surface (depth is linear
    // on the screen) everywhere. Which place it is moves on with every frame and comes back after 24, like the game's
    // noise: by then each place of a small block had its turn, and 24 of the 64 places of a large one. A larger block
    // takes the entry of one of its four parts. Around the picture lie more entries with the values at its border: that
    // is what the game gets when it reads beyond it.
    kernel void copies(texture2d<float, access::read> d [[texture(0)]], constant Own &k [[buffer(0)]],
                       device uint2 *o [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
      uint i = (hash(g, 0) >> 8) + k.turn;
      int2 size = int2(k.size), b = int2(g) - 2,
           s = int2((i & 1) << 1 | (i >> 2 & 1), ((i >> 1 ^ i) & 1) << 1 | ((i >> 3 ^ i >> 2) & 1));
      bool2 before = b < 0, after = b >= int2(k.wide, k.row) - 4;
      int2 p = select(
          select(clamp(int2((float2(b) + (float2(s) + 0.5f) * 0.25f) * k.per), 1, size - 2), int2(k.last), after), 0,
          before);
      uint2 low = uint2(max(p - 1, 0)), high = uint2(min(p + 1, size - 1));
      float m = d.read(uint2(p)).x;
      float2 per = float2(slope(d.read(uint2(low.x, p.y)).x, m, d.read(uint2(high.x, p.y)).x),
                          slope(d.read(uint2(p.x, low.y)).x, m, d.read(uint2(p.x, high.y)).x));
      per = select(per, 0, before || after);
      // then an entry is what the sampler gives between the places, somewhere else in every frame
      float2 off = 0;
      if (k.mixes) {
        uint r = hash(g, 7);
        off = select(
            fract(float2(r & 65535, r >> 16) / 65536.0f + float(k.turn & 4095) * float2(0.75487767f, 0.56984029f)) -
                0.5f,
            0, before || after);
        float2 w = fabs(off);
        uint2 n = uint2(off.x < 0 ? low.x : high.x, off.y < 0 ? low.y : high.y);
        float beside = d.read(uint2(n.x, p.y)).x, below = d.read(uint2(p.x, n.y)).x, across = d.read(n).x,
              a = m + w.x * (beside - m);
        m = a + w.y * (below + w.x * (across - below) - a);
      }
      float2 middle = k.full * 0.5f;
      for (uint l = 0; l < 2; l++) { // never more than half the depth per block
        float most = 0.125f / (1 << l) * m;
        half2 keep = half2(clamp(per, -most, most) * middle);
        o[(l * k.row + g.y) * k.wide + g.x] =
            uint2(as_type<uint>(m - dot(float2(keep), (float2(p) + 0.5f + off) / middle)), as_type<uint>(keep));
        uint part = (g.x & 1) | (g.y & 1) << 1;
        g >>= 1;
        if ((((hash(g, 1) >> 8) + k.turn + (k.turn >> 4)) & 3) != part) break;
      }
    }

    // ---- the corner shading ----
    // one pixel writes down the constants the game uses; only in the first frames
    constant bool ask [[function_constant(0)]];
    // for pictures that are not 16:9, for pixels that are not square and for a view from below: there the two
    // directions are not alike. Takes a little longer
    constant bool uneven [[function_constant(1)]];
    // the game's own rough formula
    template <typename T> static T acosFast(T x) {
      T a = fabs(x), r = fma(a, T(-0.15658299624919891), T(1.5707963705062866)) * sqrt(saturate(1 - a));
      return select(r, T(3.1415927410125732) - r, x < 0);
    }
    // for |x| up to pi / 2; largest error 6e-7 before rounding
    template <typename T>
    static T sinFast(T x) {
      T q = x * x;
      return x * fma(fma(fma(q, T(-0.00018363654h), T(0.00830632523h)), q, T(-0.166648284h)), q, T(0.999996616h));
    }

    // The game's shader step by step, for everything the short way below does not cover. Comparisons are written so
    // that "not a number" takes the same way as in the original.
    static float4 original(constant T1 & t, constant float4 *cb, float2 uv, float bias, float d, float z) {
      if (d <= 1.0e-7f) return float4(1, z, 0, 0);
      float2 rad = min(max(cb[182].zw * float2(0.13333334028720856, 0.23703703284263611), 64.0f),
                       cb[176].xy * cb[177].y / max(z, 0.00048828125f));
      if (!(max(rad.x, rad.y) >= 1.2999999523162842f)) return float4(fma(cb[177].x, 0.0f, 1.0f), z, 0, 0);
      float3 e = t.t0.sample(t.s0, uv, level(bias)).xyz;
      uint3 q = uint3(fma(e, 255.0f, 0.5f));
      uint2 o = uint2(q.x | (q.z << 8 & 3840), q.y | (q.z << 4 & ~255u));
      float2 f = fma(float2(o), 0.00048851978499442339f, -1.0f);
      float nz = 1 - (fabs(f.x) + fabs(f.y)), m = max(-nz, 0.0f);
      f += select(float2(-m), float2(m), !(f >= 0));
      float3 n = normalize(float3(f, nz));
      n = normalize(cb[183].xyz * n.x + cb[184].xyz * n.y + cb[185].xyz * n.z);
      n.z = -n.z;
      float3 P = float3(fma(uv, cb[180].xy, cb[180].zw) * z, z), V = -P * rsqrt(dot(P, P));
      float inv = 2 / (cb[177].y * cb[177].y), steps = cb[176].w;
      float2 pf = uv * cb[182].zw;
      int2 px = int2(pf);
      float off = fract(fma(float((px.y - px.x) & 3), 0.25f, cb[179].x)),
            phi = (fract(fract(dot(pf, float2(0.06711056083440781, 0.0058371499180793762))) * 52.98291778564453f) +
                   cb[179].y) *
                  1.5707963705062866f;
      float co = cos(phi), si = sin(phi);
      float4 dir = float4(co, si, -si, co), h = -1, cg, sg, len;
      for (int k = 0; k < 2; k++) {
        float2 D = k ? dir.zw : dir.xy;
        float3 D3 = float3(D, 0), ax = cross(D3, V), pn = n - ax * dot(n, ax);
        float l = max(length(pn), 9.9999997473787516e-05f), w = dot(pn, D3 - V * dot(D, V.xy));
        float g = min(max(dot(pn, V) / l, -1.0f), 1.0f), s = w > 0 ? -1.0f : w < 0 ? 1.0f : 0.0f;
        if (k) {
          cg.zw = g;
          sg.zw = s;
          len.zw = l;
        } else {
          cg.xy = g;
          sg.xy = s;
          len.xy = l;
        }
      }
      float4 gam = acosFast(cg) * sg;
      for (float i = 0; i < steps; i += 1) {
        float4 r = max(float4(i + 1), rad.xyxy * (off + i) / steps), v = dir * r * cb[182].xyxy;
        float lod = clamp(0.5f * log2(max(dot(v.xy, v.xy), dot(v.zw, v.zw))), 0.0f, 3.0f) + bias;
        float4 a = fma(v.xyxy, float4(1, 1, -1, -1), uv.xyxy), b = fma(v.zwzw, float4(1, 1, -1, -1), uv.xyxy),
               as = a * cb[191].xyxy, bs = b * cb[191].xyxy;
        float4 D = float4(t.t1.sample(t.s0, as.xy, level(lod)).x, t.t1.sample(t.s0, as.zw, level(lod)).x,
                          t.t1.sample(t.s0, bs.xy, level(lod)).x, t.t1.sample(t.s0, bs.zw, level(lod)).x);
        float4 zz = 1 / fma(float4(cb[17].z), D, float4(cb[17].w)), pa = fma(a, cb[180].xyxy, cb[180].zwzw),
               pb = fma(b, cb[180].xyxy, cb[180].zwzw);
        float3 d1 = float3(pa.xy * zz.x, zz.x) - P, d2 = float3(pa.zw * zz.y, zz.y) - P,
               d3 = float3(pb.xy * zz.z, zz.z) - P, d4 = float3(pb.zw * zz.w, zz.w) - P;
        float4 q2 = float4(dot(d1, d1), dot(d2, d2), dot(d3, d3), dot(d4, d4)),
               cc = float4(dot(d1, V), dot(d2, V), dot(d3, V), dot(d4, V)) * rsqrt(max(q2, 0.0078125f)),
               fall = min(inv * q2, 1.0f);
        h = select(h, fma(fall, h - cc, cc), cc > h);
      }
      float4 a = clamp(fma(acosFast(h), float4(-1, 1, -1, 1), -gam), -1.5707963705062866f, 1.5707963705062866f),
             h2 = 2 * (gam + a), tt = fma(h2, sin(gam), cg - cos(h2 - gam));
      float ao = 0.25f * (len.x * (tt.x + tt.y) + len.z * (tt.z + tt.w));
      ao = min(exp2(log2(fabs(ao) * 0.5f) * cb[177].z), 1.0f);
      return float4(fma(cb[177].x, ao - 1, 1.0f), z, 0, 0);
    }

    // The same calculation, arranged for the graphics chip: all four rays at once, short numbers where they are enough
    // (they alone change no pixel by more than half a step of 255; one pixel in ten thousand differs more, because a
    // sample on the border between two depths falls on the other side), samples from FAR pixels on from the small
    // copies.
    fragment float4 corner(In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]],
                           constant Own &own [[buffer(27)]], device const uint2 *small [[buffer(28)]],
                           device float4 *say [[buffer(29), function_constant(ask)]]) {
      constant float4 *cb = c.cb0;
      float bias = as_type<float>(uint(t.meta_s0));
      float2 map = cb[191].xy;
      float2 uv = fma(-(cb[192].zw / cb[182].zw - 1) * 0.5f, cb[192].xy, in.reg1.xy), at = uv * map;
      float d = t.t1.sample(t.s0, at, level(bias)).x, w = fma(cb[17].z, d, cb[17].w), z = 1 / w;
      // What the short way counts on: the constants describe the picture the copies were made for, the depth grows
      // towards the eye, sizes are not extreme; and, unless "uneven", both directions are alike (a thousandth of a
      // difference moves a sample by less than a pixel)
      float2 unit = cb[182].xy * cb[180].xy,
             most = max(cb[182].zw * float2(0.13333334028720856, 0.23703703284263611), 64.0f);
      constexpr float near = 1.0e-3f;
      bool usual =
          all(cb[182].zw == own.full) & all(fabs(map - own.map) < 1.0e-6f) &
          all(fabs(cb[182].xy * cb[182].zw - 1) < 1.0e-4f) & (cb[17].z >= 0) & (cb[17].w >= 0) & (cb[177].y >= 0.05f) &
          (cb[177].y <= 100) & all(cb[176].xy > 0) & (cb[176].w <= 64) & all(fabs(unit) < 1) &
          (uneven | ((fabs(cb[176].x - cb[176].y) <= near * cb[176].x) &
                     (fabs(unit.x - unit.y) <= near * fabs(unit.x)) & (fabs(most.x - most.y) <= near * most.x)));
      if (ask && all(uv * cb[182].zw < 1)) {
        say[0] = float4(usual, cb[176].w, cb[177].y, cb[177].x);
        say[1] = float4(cb[179].xy, cb[177].z, bias);
        say[2] = float4(cb[182].zw, cb[17].zw);
        say[3] = float4(map, cb[176].xy);
        say[4] = float4(unit, cb[192].zw);
      }
      if (!(usual & (d > 1.0e-7f) & (w < INFINITY))) return original(t, cb, uv, bias, d, z);
      float2 reach = min(most, cb[176].xy * cb[177].y * min(w, 2048.0f));
      if (!((uneven ? max(reach.x, reach.y) : reach.x) >= 1.2999999523162842f)) return float4(1, z, 0, 0);
      // the normal: two 12-bit numbers in three bytes, folded onto an octahedron
      constexpr float o1 = 0.00048851978499442339f;
      float3 e = t.t0.sample(t.s0, uv, level(bias)).xyz;
      float high = floor(fma(e.z, 15.9375f, 0.03125f));
      float2 f = float2(fma(e.x, 255 * o1, fma(e.z, 65280 * o1, fma(high, -4096 * o1, -1.0f))),
                        fma(e.y, 255 * o1, fma(high, 256 * o1, -1.0f)));
      float nz = 1 - (fabs(f.x) + fabs(f.y)), m = saturate(-nz);
      f += select(float2(-m), float2(m), f < 0);
      float3 n = cb[183].xyz * f.x + cb[184].xyz * f.y + cb[185].xyz * nz;
      n.z = -n.z;
      float nn = dot(n, n);
      // everything is seen along the ray E (depth 1): point = E * depth, V = direction to the eye
      float2 E = fma(uv, cb[180].xy, cb[180].zw);
      float ee = fma(E.x, E.x, E.y * E.y), EE = ee + 1, k = rsqrt(EE), len0 = EE * k, up = len0 * z;
      float3 V = float3(-E * k, -k);
      // where the samples lie: the game's noise. It is turned by a fixed angle of this frame, so the sines only have to
      // cover an eighth of a circle on both sides
      float2 pf = uv * cb[182].zw, whole = floor(pf);
      float off = fract(fma(whole.y - whole.x, 0.25f, cb[179].x)),
            noise = fract(fract(dot(pf, float2(0.06711056083440781, 0.0058371499180793762))) * 52.98291778564453f);
      float ph = (noise - 0.5f) * 1.5707963705062866f, qh = ph * ph,
            c0 = fma(fma(fma(qh, -1.35859084642914662e-03f, 4.16550268805345111e-02f), qh, -4.99998566957939150e-01f),
                     qh, 1.0f),
            s0 = ph *
                 fma(fma(fma(qh, -1.95040219327521615e-04f, 8.33203687463448042e-03f), qh, -1.66666506991958618e-01f),
                     qh, 1.0f);
      float turn = (cb[179].y + 0.5f) * 1.5707963705062866f, ct = cos(turn), st = sin(turn), co = ct * c0 - st * s0,
            si = st * c0 + ct * s0;
      // both directions at once; the second is the first turned by 90 degrees. gam: angle between the eye and the
      // normal in the plane of the direction, len: length of the normal in it
      float nV = dot(n, V), dv = fma(V.x, co, V.y * si);
      float2 tn = n.xy - V.xy * nV, side = float2(tn.x * co + tn.y * si, tn.y * co - tn.x * si),
             dd = float2(dv * dv, fma(-dv, dv, ee * k * k)), flat = 1 - dd;
      float2 na = fma(flat, nn - nV * nV, -side * side), l2 = max(fma(na, -1 - dd, nn), 9.9999994e-9f * nn),
             rl = rsqrt(l2), len = l2 * rl * rsqrt(nn), cg = nV * rl, ca = fabs(cg),
             ag = fma(ca, -0.15658299624919891f, 1.5707963705062866f) * sqrt(saturate(1 - ca));
      half2 sg = sinFast(half2(ag));
      sg = select(sg, -sg, side > 0);
      float2 gam = select(ag, 3.1415927410125732f - ag, cg < 0);
      gam = select(gam, -gam, side > 0);
      // a sample at distance r: height above this pixel along V = |E| z - zz (|E| - r T), distance beside V = zz r bs
      float2 tilt = -unit.x * float2(dv, V.y * co - V.x * si), bs = unit.x * sqrt(flat), lean = -V.xy * unit;
      float4 T = float4(-tilt.x, tilt.x, -tilt.y, tilt.y), dx = cb[182].x * float4(co, -co, -si, si),
             dy = cb[182].y * float4(si, -si, co, -co);
      half4 h = -1;
      half inv = half(2 / (cb[177].y * cb[177].y));
      float steps = cb[176].w;
      float2 rs = reach / steps, r0 = rs * off;
      for (float i = 0; i < steps; i += 1) {
        float r = max(i + 1, fma(i, rs.x, r0.x));
        float4 X = r * dx, Y = r * dy, D, up1 = r * T;
        float2 beside = r * bs;
        if (uneven) {
          float s = max(i + 1, fma(i, rs.y, r0.y));
          float2 x = r * float2(co, -si), y = s * float2(si, co), u = lean.x * x + lean.y * y;
          Y = s * dy;
          up1 = float4(-u.x, u.x, -u.y, u.y);
          x *= unit.x;
          y *= unit.y;
          beside = sqrt(max(x * x + y * y - u * u, 0.0f));
          r = min(r, s);
        }
        // the scale is a hair too large, so that 0 and 1, the border and all beyond, fall into the entries around the
        // picture
        if (r >= FAR) {
          bool big = r >= 2 * FAR;
          float4 a = saturate(uv.x + X), b = saturate(uv.y + Y),
                 k = big ? own.k * 0.5f + float4(0, 0, 0, own.row) : own.k;
          ushort4 x = ushort4(fma(a, k.x, k.z)), y = ushort4(fma(b, k.y, k.w));
          uint4 at = uint4(y) * ushort(own.wide) + uint4(x);
          uint2 g0 = small[at.x], g1 = small[at.y], g2 = small[at.z], g3 = small[at.w];
          half2 h0 = as_type<half2>(g0.y), h1 = as_type<half2>(g1.y), h2 = as_type<half2>(g2.y),
                h3 = as_type<half2>(g3.y);
          D = fma(a, float4(h0.x, h1.x, h2.x, h3.x),
                  fma(b, float4(h0.y, h1.y, h2.y, h3.y), as_type<float4>(uint4(g0.x, g1.x, g2.x, g3.x))));
        } else {
          float4 a = fma(X, map.x, at.x), b = fma(Y, map.y, at.y);
          D = float4(
              t.t1.sample(t.s0, float2(a.x, b.x), level(bias)).x, t.t1.sample(t.s0, float2(a.y, b.y), level(bias)).x,
              t.t1.sample(t.s0, float2(a.z, b.z), level(bias)).x, t.t1.sample(t.s0, float2(a.w, b.w), level(bias)).x);
        }
        float4 zz = 1 / fma(D, cb[17].z, cb[17].w);
        half4 u = half4(fma(zz, up1 - len0, up)), p = half4(zz * beside.xxyy), q2 = fma(u, u, p * p),
              keep = saturate(1 - inv * q2);
        // "not a number", from a sample too far away for a short number, counts for nothing
        h = fma(keep, fmax(fma(u, rsqrt(max(q2, 0.0078125h)), -h), 0.0h), h);
      }
      // angles of the horizons, held inside the half circle around the normal, and the visible part between them.
      // cos(x) = sin(||x| - pi| - pi / 2) up to 2 pi
      half4 H = acosFast(h), g4 = half4(gam.xxyy);
      H = clamp(H * half4(-1, 1, -1, 1), g4 - 1.5707963705062866h, g4 + 1.5707963705062866h);
      half4 C = sinFast(half4(fabs(fabs(fma(float4(H), 2.0f, -gam.xxyy)) - 3.14159265f) - 1.57079633f));
      float2 seen = fma(float2(H.xz + H.yw), 2 * float2(sg), 2 * cg - float2(C.xz + C.yw));
      float ao = 0.25f * dot(len, seen);
      ao = min(exp2(log2(fabs(ao) * 0.5f) * cb[177].z), 1.0f);
      return float4(fma(cb[177].x, ao - 1, 1.0f), z, 0, 0);
    }

    // ---- what does a sampler do? ----
    struct T2 {
      sampler s;
      texture2d<float> t;
    };
    // the image has 4x4 places with the numbers 1 to 16, its smaller level the number 100. Beyond all four edges, and
    // between two places
    kernel void trial(constant T2 &t [[buffer(0)]], device float *o [[buffer(1)]]) {
      o[0] = t.t.sample(t.s, float2(1.625f, 0.125f), level(0)).x;
      o[1] = t.t.sample(t.s, float2(0.125f, 1.625f), level(0)).x;
      o[2] = t.t.sample(t.s, float2(0.3f, 0.125f), level(0)).x;
      o[3] = t.t.sample(t.s, float2(-0.375f, 0.125f), level(0)).x;
      o[4] = t.t.sample(t.s, float2(0.125f, -0.375f), level(0)).x;
    });

// ======== inside the game ========
// ---- what is remembered ----
// = Own above
typedef struct {
  uint32_t size[2], last[2], wide, turn, row, mixes;
  float full[2], map[2], per[2], none[2], k[4];
} CornerOwn;

_Static_assert(sizeof(CornerOwn) == 80 && offsetof(CornerOwn, k) == 64, "must look the same in both languages");

// one of the game's programs for the corner shading | ours: + 1 also reports, + 2 for directions that are not alike | 1
// there, -1 cannot be made
typedef struct {
  id pipe;
  MTLPixelFormat format;
  id<MTLRenderPipelineState> own[4];
  _Atomic int state;
} CornerPipe;

// SAY: numbers in one report, BYTES: size of the shader's table
enum {
  CORNER_PIPES = 16,
  CORNER_MAKERS = 4,
  CORNER_USES = 32,
  CORNER_FENCES = 8,
  CORNER_ASKS = 24,
  CORNER_SAY = 24,
  CORNER_SAMPLERS = 2048,
  CORNER_BYTES = 56
};

// the drawing step this thread is writing, if it is one to look at: its command buffer, the program set now, its table,
// the images and buffers it uses
typedef struct {
  id step, buffer;
  const CornerPipe *pipe;
  id table;
  NSUInteger at;
  id use[CORNER_USES];
  unsigned uses;
} CornerStep;

// the same for a compute step. makes: the program that makes the pyramid is set | the first level (a view), the image
// behind it, and the size of the picture it was made from
typedef struct {
  id step, buffer;
  BOOL makes;
  id table;
  NSUInteger at;
  id use[CORNER_USES];
  unsigned uses;
  id fence[CORNER_FENCES];
  unsigned fences;
  uint64_t seen;
  id target, root;
  uint32_t full[2];
} CornerMaker;

// DXMT writes all steps on one thread; should there be two, each has its own notes | the drawing step to look at, for a
// quick first compare
static _Thread_local CornerStep cornerStep;
static _Thread_local CornerMaker cornerMaker;
static _Atomic(void *) cornerNow;

static BOOL cornerOn;                       // this is the game, and the switch was on when it started
static uintptr_t cornerSelf, cornerSelfEnd; // where our own library sits in memory
static id<MTLDevice> cornerGpu;
static dispatch_queue_t cornerWork; // everything slow happens on this queue
static _Atomic int cornerReady;     // 1 all is there, -1 never
// the game's programs, only added to
static CornerPipe cornerPipes[CORNER_PIPES];
static _Atomic int cornerPipeCount;
static _Atomic(id) cornerMakers[CORNER_MAKERS];
static os_unfair_lock cornerPipeLock = OS_UNFAIR_LOCK_INIT;
static id<MTLLibrary> cornerLibrary;
static id<MTLComputePipelineState> cornerCopier, cornerTrier; // (cornerWork)

static struct {
  uint64_t number;
  BOOL edge, mixes;
  uint8_t kind;
} cornerSampler[CORNER_SAMPLERS];

static unsigned cornerSamplers;
static os_unfair_lock cornerSamplerLock = OS_UNFAIR_LOCK_INIT;
// the pyramid whose first level the small copies show; nil as soon as anything writes to it. Only compared, never used
static _Atomic(void *) cornerImage;

// for everything below. Nobody ever waits for it: who does not get it lets the original draw
static os_unfair_lock cornerLock = OS_UNFAIR_LOCK_INIT;
// the small copies, their layout, the command queue and the thread they belong to (only compared), and the frame in
// which that began
static id<MTLBuffer> cornerSmall;
static CornerOwn cornerOwn;
static id cornerQueue;
static pthread_t cornerThread;
static unsigned long cornerBorn;
// use the program for directions that are not alike | the game's sampler mixes the four nearest places
static BOOL cornerUneven, cornerMixed;
// the last pyramid that was made (only compared), and how many since the last corner shading
static void *cornerLast;
static unsigned cornerIdle;
// for the log, why there is nothing to use: has the program that makes the pyramid ever run | how the last one was
// written to again (cornerWays), -1 = no copies were made
static _Atomic BOOL cornerRan;
static _Atomic int cornerWay;
// reports of the shader, how many are ordered, what they said (0 nothing new, 1 the short way fits, 2 only the program
// for other shapes does, -1 neither | this picture needs that one | the game's noise is another one in every frame),
// and the how manieth time this is
static id<MTLBuffer> cornerSay;
static unsigned cornerAsked = CORNER_ASKS;
static _Atomic int cornerVerdict, cornerShape, cornerMoves;
static _Atomic unsigned cornerRound;
// so many frames the original draws before the next try | how many times in a row it had to draw
static unsigned cornerPause, cornerMissed;
// corner shadings so far, how many of them the fast way, and when the reports were ordered | what the log has already
static unsigned long cornerFrames, cornerFast, cornerAskedAt;
static unsigned cornerTold;

// DXMT, or another part of this library that passes DXMT's call on
static BOOL cornerOurs(void *from) {
  uintptr_t a = (uintptr_t)from;
  return (a >= layerStart && a < layerEnd) || (a >= cornerSelf && a < cornerSelfEnd);
}

// nothing may ever be thrown into DXMT
static void cornerOops(NSException *x) {
  atomic_store(&cornerReady, -1);
  atomic_store(&cornerImage, NULL);
  note("corner: %s, the original draws from now on\n", x.reason.UTF8String ?: "?");
}

// each reason once
static void cornerTell(unsigned what, const char *text) {
  if (!(cornerTold & 1u << what)) {
    cornerTold |= 1u << what;
    note("corner: %s\n", text);
  }
}

typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} CornerHook;

static BOOL cornerSwap(const CornerHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    if (!t || strcmp(t, h[i].types)) {
      note("corner: %s is not as expected on this macOS (%s), doing nothing\n", h[i].name, t ?: "missing");
      return NO;
    }
  }
  for (int i = 0; i < n; i++) {
    SEL s = sel_registerName(h[i].name);
    Method m = class_getInstanceMethod(h[i].c, s);
    IMP was = method_getImplementation(m);
    // the original first, so no call can arrive without one to go to
    *(IMP *)h[i].was = was;
    atomic_thread_fence(memory_order_seq_cst);
    // another part may hook the same method at this very moment
    if (!class_addMethod(h[i].c, s, h[i].to, h[i].types)) {
      IMP before = method_setImplementation(class_getInstanceMethod(h[i].c, s), h[i].to);
      if (before != was) *(IMP *)h[i].was = before;
    }
  }
  return YES;
}

// the image with this number in a shader's table
static id<MTLTexture> cornerFind(const id *use, unsigned uses, uint64_t number) {
  return czListed(use, MIN(uses, (unsigned)CORNER_USES), number);
}

// seen as what it is, from its first level on
static BOOL cornerPlain(id<MTLTexture> t) {
  return t.pixelFormat == MTLPixelFormatR32Float && t.textureType == MTLTextureType2D && !t.parentRelativeLevel &&
         !t.parentRelativeSlice && t.swizzle.red == MTLTextureSwizzleRed;
}

// ---- who writes to the image? ----
static const char *const cornerWays[] = {"",
                                         "a drawing step",
                                         "a shader of a drawing step",
                                         "a compute shader",
                                         "one of DXMT's own small jobs",
                                         "a copy from a buffer",
                                         "a copy from an image"};

// t is about to be written, at this level. A few compares while there are copies, else nothing
static void cornerWrote(id t, NSUInteger level, int way) {
  // the smaller levels do not matter: only the largest one is read
  void *image = atomic_load_explicit(&cornerImage, memory_order_relaxed);
  if (!image || !t || level || czCopying) return;
  t = czOwner(t);
  if (t == (id)image || ([t respondsToSelector:@selector(parentTexture)] && czRoot(t) == (id)image &&
                         ![(id<MTLTexture>)t parentRelativeLevel])) {
    atomic_store_explicit(&cornerImage, NULL, memory_order_relaxed);
    atomic_store_explicit(&cornerWay, way, memory_order_relaxed);
  }
}

#define CORNER_MINE(e) (e == (id)atomic_load_explicit(&cornerNow, memory_order_relaxed) && e == cornerStep.step)
// there are only few compute steps, and smooth.h makes its own on another thread
#define CORNER_MAKES(e) (e == cornerMaker.step)
#define CORNER_SIZE "{?=QQQ}"
typedef void (*CornerUseC)(id, SEL, id, NSUInteger);
static CornerUseC cornerRealUseC;

static void cornerUseCHook(id e, SEL s, id r, NSUInteger u) {
  if (u & MTLResourceUsageWrite) cornerWrote(r, 0, 3);
  if (CORNER_MAKES(e)) cornerMaker.use[cornerMaker.uses++ % CORNER_USES] = r;
  cornerRealUseC(e, s, r, u);
}

typedef void (*CornerTex)(id, SEL, id, NSUInteger);
static CornerTex cornerRealTex;

// only DXMT's own small jobs pass images this way, and it clears images like that without announcing a write
static void cornerTexHook(id e, SEL s, id t, NSUInteger i) {
  cornerWrote(t, 0, 4);
  cornerRealTex(e, s, t, i);
}

typedef void (*CornerBT)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger,
                         MTLOrigin);
static CornerBT cornerRealBT;

static void cornerBTHook(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                         NSUInteger l, MTLOrigin g) {
  cornerWrote(t, l, 5);
  cornerRealBT(e, s, b, o, r, m, z, t, sl, l, g);
}

typedef void (*CornerBTO)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger,
                          MTLOrigin, NSUInteger);
static CornerBTO cornerRealBTO;

static void cornerBTOHook(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                          NSUInteger l, MTLOrigin g, NSUInteger x) {
  cornerWrote(t, l, 5);
  cornerRealBTO(e, s, b, o, r, m, z, t, sl, l, g, x);
}

typedef void (*CornerTT)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                         MTLOrigin);
static CornerTT cornerRealTT;

static void cornerTTHook(id e, SEL s, id a, NSUInteger as, NSUInteger al, MTLOrigin ao, MTLSize z, id t, NSUInteger sl,
                         NSUInteger l, MTLOrigin g) {
  cornerWrote(t, l, 6);
  cornerRealTT(e, s, a, as, al, ao, z, t, sl, l, g);
}

typedef void (*CornerTo)(id, SEL, id, id);
static CornerTo cornerRealTo;

static void cornerToHook(id e, SEL s, id a, id t) {
  cornerWrote(t, 0, 6);
  cornerRealTo(e, s, a, t);
}

// ---- samplers ----
typedef id (*CornerNewSampler)(id, SEL, MTLSamplerDescriptor *);
static CornerNewSampler cornerRealNewSampler;

// 1 = ends at the edge, 0 = does something else there (kind: Metal's two address modes, 4 bits each), -1 = not known
static int cornerFindSampler(uint64_t number, BOOL *mixes, int *kind) {
  int r = -1;
  os_unfair_lock_lock(&cornerSamplerLock);
  for (unsigned i = 0; i < cornerSamplers && r < 0; i++)
    if (cornerSampler[i].number == number) {
      r = cornerSampler[i].edge;
      *mixes = cornerSampler[i].mixes;
      *kind = cornerSampler[i].kind;
    }
  os_unfair_lock_unlock(&cornerSamplerLock);
  return r;
}

// seen: made just now. Metal gives the number of a released sampler to the next one, so the last one counts
static void cornerKnow(uint64_t number, BOOL edge, BOOL mixes, uint8_t kind, BOOL seen) {
  os_unfair_lock_lock(&cornerSamplerLock);
  unsigned i = 0;
  while (i < cornerSamplers && cornerSampler[i].number != number) i++;
  BOOL fresh = i == cornerSamplers;
  if (i < CORNER_SAMPLERS && (seen || fresh)) {
    cornerSampler[i].number = number;
    cornerSampler[i].edge = edge;
    cornerSampler[i].mixes = mixes;
    cornerSampler[i].kind = kind;
    if (fresh) cornerSamplers++;
  }
  os_unfair_lock_unlock(&cornerSamplerLock);
}

static id cornerNewSamplerHook(id d, SEL s, MTLSamplerDescriptor *x) {
  id<MTLSamplerState> p = cornerRealNewSampler(d, s, x);
  if (!p || !x.supportArgumentBuffers) return p;
  cornerKnow(p.gpuResourceID._impl,
             x.sAddressMode == MTLSamplerAddressModeClampToEdge && x.tAddressMode == MTLSamplerAddressModeClampToEdge &&
                 x.normalizedCoordinates && x.lodMinClamp <= 0,
             x.magFilter == MTLSamplerMinMagFilterLinear, (uint8_t)(x.sAddressMode << 4 | x.tAddressMode), YES);
  return p;
}

// (cornerWork) this sampler was made before we could watch: a small test on the chip shows what it does
static void cornerTry(uint64_t number) {
  MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                               width:4
                                                                              height:4
                                                                           mipmapped:YES];
  d.mipmapLevelCount = 2;
  d.storageMode = MTLStorageModeShared;
  d.usage = MTLTextureUsageShaderRead;
  id<MTLTexture> t = [[cornerGpu newTextureWithDescriptor:d] autorelease];
  id<MTLBuffer> b = [[cornerGpu newBufferWithLength:64 options:MTLResourceStorageModeShared] autorelease];
  if (!t || !b) return;
  float v[16];
  for (int i = 0; i < 16; i++) v[i] = 1 + i;
  [t replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:v bytesPerRow:16];
  for (int i = 0; i < 4; i++) v[i] = 100;
  [t replaceRegion:MTLRegionMake2D(0, 0, 2, 2) mipmapLevel:1 withBytes:v bytesPerRow:8];
  uint64_t table[2] = {number, t.gpuResourceID._impl};
  id<MTLCommandBuffer> c = [[[cornerGpu newCommandQueue] autorelease] commandBuffer];
  id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
  [k setComputePipelineState:cornerTrier];
  [k setBytes:table length:sizeof table atIndex:0];
  [k useResource:t usage:MTLResourceUsageRead];
  [k setBuffer:b offset:0 atIndex:1];
  [k dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
  [k endEncoding];
  [c commit];
  [c waitUntilCompleted];
  const float *r = b.contents;
  if (c.status != MTLCommandBufferStatusCompleted) return;
  BOOL edge = r[0] == 4 && r[1] == 13 && r[3] == 1 && r[4] == 1, near = r[2] == 2, mixes = fabsf(r[2] - 1.7f) < 0.02f;
  note("corner: the sampler was made early, the test says: %s, %s\n",
       edge ? "ends at the edge" : "does not end at the edge",
       near    ? "takes the nearest place"
       : mixes ? "mixes four places"
               : "neither the nearest place nor four");
  cornerKnow(number, edge && (near || mixes), mixes, 255, NO);
}

// as early as possible: the game may make its samplers before its first image
static void cornerWatchSamplers(id<MTLDevice> d) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const CornerHook h = {object_getClass(d), "newSamplerStateWithDescriptor:", "@24@0:8@16", (IMP)cornerNewSamplerHook,
                          &cornerRealNewSampler};
    if (!cornerSwap(&h, 1)) atomic_store(&cornerReady, -1);
  });
}

// ---- our programs, made in the background ----
typedef id (*CornerNewPipe)(id, SEL, MTLRenderPipelineDescriptor *, NSUInteger, void *, NSError **);
static CornerNewPipe cornerRealNewPipe;
typedef id (*CornerNewMaker)(id, SEL, MTLComputePipelineDescriptor *, NSUInteger, void *, NSError **);
static CornerNewMaker cornerRealNewMaker;
static BOOL cornerWatchCopies(void);

static BOOL cornerPrograms(void) { // (cornerWork) once
  static BOOL done, good;
  if (done) return good;
  done = YES;
  NSError *e = nil;
  // relaxed: "not a number" and infinity are kept, as in the game's shaders
  if (@available(macOS 15.0, *)) {
    MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
    o.mathMode = MTLMathModeRelaxed;
    o.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsFast;
    o.languageVersion = MTLLanguageVersion3_1;
    cornerLibrary = [cornerGpu newLibraryWithSource:[cornerHead stringByAppendingString:cornerSource]
                                            options:o
                                              error:&e];
  }
  id<MTLFunction> f = [cornerLibrary newFunctionWithName:@"copies"];
  if (f) cornerCopier = [cornerGpu newComputePipelineStateWithFunction:f error:&e];
  [f release];
  f = [cornerLibrary newFunctionWithName:@"trial"];
  if (f) cornerTrier = [cornerGpu newComputePipelineStateWithFunction:f error:&e];
  [f release];
  if (!cornerCopier || !cornerTrier || cornerCopier.maxTotalThreadsPerThreadgroup < 256) {
    note("corner: the program could not be made, the original draws: %s\n",
         e.localizedDescription.UTF8String ?: "needs macOS 15");
    return NO;
  }
  return good = cornerWatchCopies();
}

// (cornerWork) the same program as the game's with our shader in it
static void cornerMake(CornerPipe *p, MTLRenderPipelineDescriptor *x) {
  uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  if (atomic_load(&cornerReady) < 0 || !cornerPrograms()) {
    atomic_store(&p->state, -1);
    atomic_store(&cornerReady, -1);
    return;
  }
  // not number 28: the chip fills the small copies after they are bound. Number 29 is written by our shader, but DXMT
  // promises for its own that nobody writes to it
  id<MTLRenderPipelineState> made[4] = {nil, nil, nil, nil};
  BOOL all = YES;
  NSError *e = nil;
  x.binaryArchives = nil;
  x.label = @"petit corner";
  x.fragmentBuffers[27].mutability = MTLMutabilityImmutable;
  x.fragmentBuffers[29].mutability = MTLMutabilityMutable;
  for (int i = 0; i < 4 && all; i++) {
    bool asks = i & 1, uneven = i & 2;
    MTLFunctionConstantValues *v = [[[MTLFunctionConstantValues alloc] init] autorelease];
    [v setConstantValue:&asks type:MTLDataTypeBool atIndex:0];
    [v setConstantValue:&uneven type:MTLDataTypeBool atIndex:1];
    id<MTLFunction> f = [cornerLibrary newFunctionWithName:@"corner" constantValues:v error:&e];
    x.fragmentFunction = f;
    made[i] = f ? [cornerGpu newRenderPipelineStateWithDescriptor:x error:&e] : nil;
    all = made[i] != nil;
    [f release];
  }
  if (!all) {
    note("corner: the program does not fit the game's, the original draws: %s\n",
         e.localizedDescription.UTF8String ?: "?");
    for (int i = 0; i < 4; i++) [made[i] release];
    atomic_store(&p->state, -1);
    return;
  }
  memcpy(p->own, made, sizeof made);
  atomic_store_explicit(&p->state, 1, memory_order_release);
  int none = 0;
  if (atomic_compare_exchange_strong(&cornerReady, &none, 1))
    note("corner: ready, made in %.0f ms\n", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6);
}

static id cornerNewPipeHook(id d, SEL s, MTLRenderPipelineDescriptor *x, NSUInteger o, void *r, NSError **e) {
  id p = cornerRealNewPipe(d, s, x, o, r, e);
  if (!p) return p;
  @autoreleasepool {
    @try {
      const char *name = x.fragmentFunction.name.UTF8String;
      if (!name || strcmp(name, CORNER_SHADING)) return p;
      os_unfair_lock_lock(&cornerPipeLock);
      int n = atomic_load(&cornerPipeCount), k = 0;
      while (k < n && cornerPipes[k].pipe != p) k++;
      BOOL fresh = k == n && n < CORNER_PIPES;
      // kept for ever, so no other program can get this address
      if (fresh) {
        cornerPipes[n].pipe = [p retain];
        cornerPipes[n].format = x.colorAttachments[0].pixelFormat;
        atomic_store_explicit(&cornerPipeCount, n + 1, memory_order_release);
      }
      os_unfair_lock_unlock(&cornerPipeLock);
      if (fresh) {
        MTLRenderPipelineDescriptor *own = [x copy];
        CornerPipe *c = &cornerPipes[n];
        dispatch_async(cornerWork, ^{
          @autoreleasepool {
            @try {
              cornerMake(c, own);
            } @catch (NSException *y) { cornerOops(y); }
            [own release];
          }
        });
      }
    } @catch (NSException *y) { cornerOops(y); }
  }
  return p;
}

static id cornerNewMakerHook(id d, SEL s, MTLComputePipelineDescriptor *x, NSUInteger o, void *r, NSError **e) {
  id p = cornerRealNewMaker(d, s, x, o, r, e);
  const char *name = p ? x.computeFunction.name.UTF8String : NULL;
  if (!name || strcmp(name, CORNER_PYRAMID)) return p;
  // kept for ever, too
  os_unfair_lock_lock(&cornerPipeLock);
  int i = 0;
  while (i < CORNER_MAKERS && atomic_load(&cornerMakers[i]) && atomic_load(&cornerMakers[i]) != p) i++;
  if (i < CORNER_MAKERS && !atomic_load(&cornerMakers[i])) atomic_store(&cornerMakers[i], [p retain]);
  os_unfair_lock_unlock(&cornerPipeLock);
  return p;
}

static const CornerPipe *cornerPipeOf(id p) {
  int n = atomic_load_explicit(&cornerPipeCount, memory_order_acquire);
  for (int i = 0; i < n; i++)
    if (cornerPipes[i].pipe == p) return &cornerPipes[i];
  return NULL;
}

static BOOL cornerIsMaker(id p) {
  for (int i = 0; i < CORNER_MAKERS; i++) {
    id m = atomic_load_explicit(&cornerMakers[i], memory_order_relaxed);
    if (!m) return NO;
    if (m == p) return YES;
  }
  return NO;
}

// ---- the small copies ----
// what the shader wrote down in the first frames, for the log and to stop copying when it is no use
static void cornerHeard(id<MTLBuffer> say, unsigned round, BOOL uneven) {
  const float *f = say.contents, *l = NULL;
  int usual = 0, kinds = 0, count = 0, same = 0;
  float seen[CORNER_ASKS][2], least = INFINITY, most = 0;
  // the last one tells what the game draws now. A draw that did not cover the first pixel has left nothing
  for (int i = 0; i < CORNER_ASKS; i++)
    if (f[i * CORNER_SAY + 8] > 0) l = f + i * CORNER_SAY;
  for (int i = 0; l && i < CORNER_ASKS; i++) {
    const float *v = f + i * CORNER_SAY;
    if (!(v[8] > 0)) continue;
    count++;
    if (v[20] == l[20] && v[21] == l[21]) {
      same++;
      usual += v[0] == 1;
    } /* a picture of another size, from before a change, says nothing about the program to take now */
    least = fminf(least, v[1]);
    most = fmaxf(most, v[1]);
    int k = 0;
    while (k < kinds && (seen[k][0] != v[4] || seen[k][1] != v[5])) k++;
    if (k == kinds) {
      seen[k][0] = v[4];
      seen[kinds++][1] = v[5];
    }
  }
  if (!l) return;
  static char before[500];
  static int lines;
  char text[500], of[40] = "them";
  if (same < count) snprintf(of, sizeof of, "the %d of this size", same);
  int n = snprintf(
      text, sizeof text,
      "corner: %gx%g, the game takes %g to %g steps, radius %g, strength %g, power %g, %d kinds of noise in %d frames; the short way%s fits %d of %s\n",
      l[8], l[9], least, most, l[2], l[3], l[6], kinds, count, uneven ? " for any shape" : "", usual, of);
  if (usual * 2 < same)
    snprintf(
        text + n, sizeof text - n,
        "corner: what does not fit is one of these: made for %gx%g in %g %g of the pyramid, the game says %g %g; depth %g %g, scale %g %g, pixel %g %g, target %gx%g, bias %g\n",
        l[20], l[21], l[22], l[23], l[12], l[13], l[10], l[11], l[14], l[15], l[16], l[17], l[18], l[19], l[7]);
  // only news
  if (strcmp(text, before) && lines++ < 20) {
    strlcpy(before, text, sizeof before);
    note("%s", text);
  }
  // as in the shader
  float a = fmaxf(l[8] * 0.13333334f, 64), b = fmaxf(l[9] * 0.23703703f, 64);
  BOOL alike = fabsf(l[14] - l[15]) <= 1e-3f * l[14] && fabsf(l[16] - l[17]) <= 1e-3f * fabsf(l[16]) &&
               fabsf(a - b) <= 1e-3f * a;
  if (round == atomic_load(&cornerRound)) {
    atomic_store(&cornerMoves, kinds > 1);
    atomic_store(&cornerShape, !alike);
    atomic_store(&cornerVerdict, usual * 2 >= same ? 1 : uneven || alike ? -1 : 2);
  }
}

// room for the copies of this pyramid, and how they lie in it
static BOOL cornerRoom(id<MTLTexture> t, const uint32_t full[2], id queue) {
  if (!full[0]) {
    cornerTell(8, "the image that the pyramid is made from was not found, the original draws");
    return NO;
  }
  const NSUInteger all[2] = {t.width, t.height};
  const float e = 1e-5f;
  if (full[0] < 640 || full[1] < 360 || full[0] > 16384 || full[1] > 16384 || (full[0] + 1) / 2 > all[0] ||
      (full[1] + 1) / 2 > all[1]) {
    cornerTell(9, "this picture is too small or too large, the original draws");
    return NO;
  }
  // blocks of 4x4 places, a hair less if the picture cannot be divided evenly; around them 2 entries more on each side:
  // what a read outside the picture gives
  CornerOwn o = {.turn = cornerOwn.turn, .mixes = cornerMixed};
  for (int i = 0; i < 2; i++) {
    uint32_t n = ((full[i] + 1) / 2 + 7) / 8 * 2;
    o.size[i] = (full[i] + 1) / 2;
    o.last[i] = (uint32_t)MIN(o.size[i], all[i] - 1);
    o.full[i] = full[i];
    o.map[i] = full[i] * 0.5f / all[i];
    o.per[i] = full[i] * 0.5f / n;
    o.k[i] = n * (1 + 2 * e);
    o.k[2 + i] = 2 - n * e;
    if (i) o.row = n + 4;
    else o.wide = n + 4;
  }
  // Metal keeps the uses of a buffer in order only within one command queue, so another queue never gets the same
  // buffer
  NSUInteger bytes = (NSUInteger)o.wide * (o.row + o.row / 2) * 8;
  BOOL same = cornerQueue == queue && cornerThread == pthread_self();
  // two queues in turn: only one of them can have copies
  if (!cornerSmall || !same || cornerSmall.length < bytes) {
    if (cornerSmall && !same && cornerFrames - cornerBorn < 60) return NO;
    // Metal keeps the old one until the chip is done with it (cornerCopy asks for that)
    [cornerSmall release];
    cornerSmall = [cornerGpu newBufferWithLength:bytes options:MTLResourceStorageModePrivate];
    if (!cornerSmall) return NO;
    cornerSmall.label = @"petit corner";
    cornerQueue = queue;
    cornerThread = pthread_self();
    cornerBorn = cornerFrames;
  }
  cornerOwn = o;
  return YES;
}

// the program that makes the pyramid is about to run: does it write the first level, and of which image?
static void cornerLook(CornerMaker *c) {
  @autoreleasepool {
    @try {
      const char *p =
          [c->table respondsToSelector:@selector(contents)] ? (const char *)[(id<MTLBuffer>)c->table contents] : NULL;
      if (!p || c->at + 48 > [(id<MTLBuffer>)c->table length]) return;
      // the game needs three runs for the first level
      uint64_t from, to;
      memcpy(&from, p + c->at + 24, 8);
      memcpy(&to, p + c->at + 40, 8);
      if (to == c->seen) return;
      c->seen = to;
      // one of the smaller levels
      id<MTLTexture> t = cornerFind(c->use, c->uses, to), depth = cornerFind(c->use, c->uses, from);
      if (!t || t.parentRelativeLevel) return;
      c->target = t;
      c->root = czRoot(t);
      c->full[0] = (uint32_t)depth.width;
      c->full[1] = (uint32_t)depth.height;
    } @catch (NSException *x) { cornerOops(x); }
  }
}

static void cornerCopy(const CornerMaker *c) { // the step that has just ended has made a pyramid
  if (atomic_load(&cornerReady) != 1 || !os_unfair_lock_trylock(&cornerLock)) return;
  id<MTLComputeCommandEncoder> k = nil;
  id<MTLTexture> t = c->target;
  id<MTLCommandBuffer> b = c->buffer;
  // else nobody has read the last ones
  @autoreleasepool {
    @try {
      cornerLast = c->root;
      atomic_store(&cornerImage, NULL);
      BOOL read = cornerIdle < 32;
      if (read) cornerIdle++;
      atomic_store(&cornerWay, -1);
      BOOL known = c->fences && c->fences <= CORNER_FENCES && cornerPlain(t) && (t.usage & MTLTextureUsageShaderRead) &&
                   b.retainedReferences;
      if (!known) {
        char text[200];
        snprintf(
            text, sizeof text,
            "the step that makes the pyramid is not as expected (%u fences, format %lu, level %lu, usage %lu, %d), no copies",
            c->fences, (unsigned long)t.pixelFormat, (unsigned long)t.parentRelativeLevel, (unsigned long)t.usage,
            b.retainedReferences);
        cornerTell(10, text);
      }
      if (known && read && !cornerPause && trialsMay(TRIALS_CORNER) && cornerRoom(t, c->full, b.commandQueue) &&
          (k = [b computeCommandEncoder])) {
        // other places for the copies in every frame, but only if the game's own noise moves too: else a still picture
        // has to stay still. After as many frames as the game's noise needs they come back, so that a still picture
        // stays as still as it was after the game's mixing with earlier frames
        cornerOwn.turn = (cornerOwn.turn + (uint32_t)atomic_load(&cornerMoves)) % CORNER_TURNS;
        k.label = @"petit corner";
        for (unsigned i = 0; i < c->fences; i++) [k waitForFence:c->fence[i]];
        [k setComputePipelineState:cornerCopier];
        [k setTexture:czNow(t) atIndex:0];
        [k setBytes:&cornerOwn length:sizeof cornerOwn atIndex:0];
        [k setBuffer:cornerSmall offset:0 atIndex:1];
        [k dispatchThreads:MTLSizeMake(cornerOwn.wide, cornerOwn.row, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
        // last: our own step has just looked like a write
        for (unsigned i = 0; i < c->fences; i++) [k updateFence:c->fence[i]];
        [k endEncoding];
        k = nil;
        atomic_store(&cornerWay, 0);
        atomic_store(&cornerImage, c->root);
      }
    } @catch (NSException *x) {
      cornerOops(x);
      @try {
        [k endEncoding];
      } @catch (NSException *y) {}
    }
  }
  os_unfair_lock_unlock(&cornerLock);
}

// ---- the draw ----
typedef void (*CornerSet)(id, SEL, id);
static CornerSet cornerRealSet, cornerRealSetC;

// the original draws this time. After many times in a row there are no copies for a while
static BOOL cornerMiss(unsigned what, const char *why) {
  if (why) cornerTell(what, why);
  if (++cornerMissed >= 240) {
    cornerMissed = 0;
    cornerPause = CORNER_AGAIN;
    atomic_store(&cornerImage, NULL);
  }
  return NO;
}

static BOOL cornerFits(CornerStep *c) { // may our program draw now?
  const char *p =
      [c->table respondsToSelector:@selector(contents)] ? (const char *)[(id<MTLBuffer>)c->table contents] : NULL;
  if (!p || c->at + CORNER_BYTES > [(id<MTLBuffer>)c->table length])
    return cornerMiss(0, "the table cannot be read, the original draws");
  // sampler, sampler for cubes, detail bias, normals, -, depth, -
  uint64_t t[CORNER_BYTES / 8];
  memcpy(t, p + c->at, sizeof t);
  if (cornerPause) {
    cornerPause--;
    return NO;
  }
  int heard = atomic_exchange(&cornerVerdict, 0);
  if (heard < 0) {
    cornerPause = CORNER_AGAIN;
    return cornerMiss(1, "the short way does not fit these settings, the original draws for a while");
  }
  if (heard) cornerUneven = atomic_load(&cornerShape);
  if (heard == 2) {
    cornerAsked = 0;
    atomic_fetch_add(&cornerRound, 1);
  }
  id<MTLTexture> depth = cornerFind(c->use, c->uses, t[5]);
  if (!depth) return cornerMiss(2, "the depth image was not found, the original draws");
  id root = czRoot(depth);
  // something wrote to it since, or this is another image. That can happen now and then, for example in the first frame
  if (atomic_load(&cornerImage) != (void *)root || !cornerSmall ||
      cornerQueue != [(id<MTLCommandBuffer>)c->buffer commandQueue] || cornerThread != pthread_self()) {
    if (cornerMissed < 239) return cornerMiss(3, NULL);
    int way = atomic_load(&cornerWay);
    char text[300];
    snprintf(text, sizeof text,
             "the depth comes from an image of %lux%lu (format %lu, %lu levels) %s%s, the original draws for a while",
             (unsigned long)depth.width, (unsigned long)depth.height, (unsigned long)depth.pixelFormat,
             (unsigned long)depth.mipmapLevelCount,
             !cornerLast ? atomic_load(&cornerRan) ? "and the image that the pyramid's program writes was not found"
                                                   : "and the pyramid's program has not run"
             : cornerLast != (void *)root ? "that is not the last pyramid"
             : way > 0                    ? "that is written again before it is read, by "
             : way < 0                    ? "that no copies were made of"
                                          : "and there are copies, but from another command queue or thread",
             cornerLast == (void *)root && way > 0 ? cornerWays[way] : "");
    return cornerMiss(3, text);
  }
  if (!cornerPlain(depth)) return cornerMiss(4, "the pyramid is seen in another way, the original draws");
  float bias;
  memcpy(&bias, &t[2], 4);
  if (!(bias <= 0)) return cornerMiss(5, "the sampler asks for smaller images, the original draws");
  BOOL mixes = NO;
  int kind = 0, edge = cornerFindSampler(t[0], &mixes, &kind);
  if (!edge) {
    char text[120];
    snprintf(text, sizeof text,
             kind ? "the sampler does not end at the edge (Metal's address modes %d and %d), the original draws"
                  : "the sampler never reads the largest level, the original draws",
             kind >> 4, kind & 15);
    return cornerMiss(6, text);
  }
  // the answer is there in a moment
  if (edge < 0) {
    static uint64_t tried;
    static unsigned tries;
    uint64_t number = t[0];
    if (tried != number && tries < 8) {
      tried = number;
      tries++;
      dispatch_async(cornerWork, ^{
        @autoreleasepool {
          @try {
            cornerTry(number);
          } @catch (NSException *x) { cornerOops(x); }
        }
      });
    }
    return cornerMiss(7, cornerMissed < 60 ? NULL : "the sampler is not known, the original draws");
  }
  // the next copies are made for this kind of sampler
  cornerMixed = mixes;
  if (cornerOwn.mixes != mixes) return cornerMiss(3, NULL);
  cornerMissed = 0;
  return YES;
}

// DXMT draws. Our program takes over if everything fits; then the game's, which has to come back afterwards, is
// returned
static id cornerBefore(id e) {
  CornerStep *c = &cornerStep;
  if (!c->pipe || atomic_load_explicit(&c->pipe->state, memory_order_acquire) != 1 || atomic_load(&cornerReady) != 1 ||
      !os_unfair_lock_trylock(&cornerLock))
    return nil;
  id<MTLRenderCommandEncoder> r = e;
  id back = nil;
  cornerIdle = 0;
  if (!trialsMay(TRIALS_CORNER)) { // no copies were made: that is not a miss
    os_unfair_lock_unlock(&cornerLock);
    return nil;
  }
  @autoreleasepool {
    @try {
      cornerFrames++;
      if (cornerFits(c)) {
        trialsUsed(TRIALS_CORNER);
        if (cornerAsked == CORNER_ASKS && (!cornerFast || cornerFrames - cornerAskedAt >= CORNER_REPORT)) {
          cornerAsked = 0;
          atomic_fetch_add(&cornerRound, 1);
        }
        BOOL asks = cornerAsked < CORNER_ASKS;
        if (asks && !cornerAsked) {
          cornerAskedAt = cornerFrames;
          [cornerSay release];
          cornerSay = [cornerGpu newBufferWithLength:CORNER_ASKS * CORNER_SAY * 4 options:MTLResourceStorageModeShared];
        }
        if (!cornerSay) asks = NO;
        [r setFragmentBytes:&cornerOwn length:sizeof cornerOwn atIndex:27];
        [r setFragmentBuffer:cornerSmall offset:0 atIndex:28];
        if (asks) {
          memcpy((float *)cornerSay.contents + cornerAsked * CORNER_SAY + 20, cornerOwn.full, 16);
          [r setFragmentBuffer:cornerSay offset:cornerAsked * CORNER_SAY * 4 atIndex:29];
          if (++cornerAsked == CORNER_ASKS) {
            id<MTLBuffer> say = cornerSay;
            unsigned round = atomic_load(&cornerRound);
            BOOL uneven = cornerUneven;
            [(id<MTLCommandBuffer>)c->buffer addCompletedHandler:^(id<MTLCommandBuffer> b) {
              if (b.status == MTLCommandBufferStatusCompleted) cornerHeard(say, round, uneven);
            }];
          }
        }
        if (!cornerFast++)
          note("corner: in use, first for %.0fx%.0f pixels and a pyramid of %.0fx%.0f, in corner shading number %lu\n",
               cornerOwn.full[0], cornerOwn.full[1], cornerOwn.full[0] / 2 / cornerOwn.map[0],
               cornerOwn.full[1] / 2 / cornerOwn.map[1], cornerFrames);
        // the other parts go on seeing the game's program
        cornerRealSet(e, @selector(setRenderPipelineState:), c->pipe->own[(asks ? 1 : 0) + (cornerUneven ? 2 : 0)]);
        back = c->pipe->pipe;
      }
      if (cornerFrames == 600 || cornerFrames == 36000)
        note("corner: %lu of the first %lu frames were drawn the fast way\n", cornerFast, cornerFrames);
    } @catch (NSException *x) { cornerOops(x); }
  }
  os_unfair_lock_unlock(&cornerLock);
  return back;
}

// ---- hooks: a compare or two per call, no locks ----
typedef id (*CornerNew)(id, SEL, MTLRenderPassDescriptor *);
static CornerNew cornerRealNew;

static id cornerNewHook(id b, SEL s, MTLRenderPassDescriptor *d) { // a drawing step begins
  void *from = __builtin_return_address(0);
  id e = cornerRealNew(b, s, d);
  if (!e) return e;
  @try {
    MTLRenderPassColorAttachmentDescriptorArray *a = d.colorAttachments;
    if (atomic_load_explicit(&cornerImage, memory_order_relaxed))
      for (int i = 0; i < 8; i++) {
        MTLRenderPassColorAttachmentDescriptor *x = a[i];
        id t = x.texture;
        if (!t) continue;
        cornerWrote(t, x.level, 1);
        if ((t = x.resolveTexture)) cornerWrote(t, x.resolveLevel, 1);
      }
    // most steps draw something else
    id<MTLTexture> t = atomic_load_explicit(&cornerReady, memory_order_relaxed) == 1 ? a[0].texture : nil;
    BOOL look = NO;
    if (t && cornerOurs(from)) {
      MTLPixelFormat f = t.pixelFormat;
      int n = atomic_load_explicit(&cornerPipeCount, memory_order_acquire);
      for (int i = 0; i < n && !look; i++) look = cornerPipes[i].format == f;
    }
    if (look) {
      CornerStep *c = &cornerStep;
      c->step = e;
      c->buffer = b;
      c->pipe = NULL;
      c->table = nil;
      c->uses = 0;
      atomic_store_explicit(&cornerNow, e, memory_order_relaxed);
    }
    // only has the address of an old one
    else if (e == (id)atomic_load_explicit(&cornerNow, memory_order_relaxed))
      atomic_store_explicit(&cornerNow, NULL, memory_order_relaxed);
  } @catch (NSException *y) { cornerOops(y); }
  return e;
}

static void cornerSetHook(id e, SEL s, id p) {
  if (CORNER_MINE(e)) cornerStep.pipe = cornerPipeOf(p);
  cornerRealSet(e, s, p);
}

typedef void (*CornerBuffer)(id, SEL, id, NSUInteger, NSUInteger);
static CornerBuffer cornerRealBuffer, cornerRealBufferC;

static void cornerBufferHook(id e, SEL s, id b, NSUInteger o, NSUInteger i) {
  if (i == 1 && CORNER_MINE(e)) {
    cornerStep.table = b;
    cornerStep.at = o;
  }
  cornerRealBuffer(e, s, b, o, i);
}

typedef void (*CornerOffset)(id, SEL, NSUInteger, NSUInteger);
static CornerOffset cornerRealOffset, cornerRealOffsetC;

static void cornerOffsetHook(id e, SEL s, NSUInteger o, NSUInteger i) {
  if (i == 1 && CORNER_MINE(e)) cornerStep.at = o;
  cornerRealOffset(e, s, o, i);
}

typedef void (*CornerUse)(id, SEL, id, NSUInteger, NSUInteger);
static CornerUse cornerRealUse;

static void cornerUseHook(id e, SEL s, id r, NSUInteger u, NSUInteger g) {
  if (u & MTLResourceUsageWrite) cornerWrote(r, 0, 2);
  if (CORNER_MINE(e)) cornerStep.use[cornerStep.uses++ % CORNER_USES] = r;
  cornerRealUse(e, s, r, u, g);
}

typedef void (*CornerDraw)(id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger, NSUInteger);
static CornerDraw cornerRealDraw;

static void cornerDrawHook(id e, SEL s, NSUInteger t, NSUInteger v, NSUInteger n, NSUInteger i, NSUInteger b) {
  id back = CORNER_MINE(e) ? cornerBefore(e) : nil;
  cornerRealDraw(e, s, t, v, n, i, b);
  if (back) cornerRealSet(e, @selector(setRenderPipelineState:), back);
}

typedef void (*CornerDrawI)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSInteger,
                            NSUInteger);
static CornerDrawI cornerRealDrawI;

static void cornerDrawIHook(id e, SEL s, NSUInteger t, NSUInteger n, NSUInteger it, id ib, NSUInteger o, NSUInteger i,
                            NSInteger v, NSUInteger b) {
  id back = CORNER_MINE(e) ? cornerBefore(e) : nil;
  cornerRealDrawI(e, s, t, n, it, ib, o, i, v, b);
  if (back) cornerRealSet(e, @selector(setRenderPipelineState:), back);
}

static id cornerOpened(id e, id b) { // a compute step begins
  CornerMaker *c = &cornerMaker;
  c->step = atomic_load_explicit(&cornerReady, memory_order_relaxed) == 1 ? e : nil;
  if (!c->step) return e;
  c->buffer = b;
  c->makes = NO;
  c->table = nil;
  c->uses = c->fences = 0;
  c->seen = 0;
  c->target = c->root = nil;
  return e;
}

// DXMT opens all of its own this way
typedef id (*CornerOpen)(id, SEL, NSUInteger);
static CornerOpen cornerRealOpen;

static id cornerOpenHook(id b, SEL s, NSUInteger t) { return cornerOpened(cornerRealOpen(b, s, t), b); }

typedef id (*CornerOpenWith)(id, SEL, id);
static CornerOpenWith cornerRealOpenWith;

static id cornerOpenWithHook(id b, SEL s, id d) { return cornerOpened(cornerRealOpenWith(b, s, d), b); }

static void cornerSetCHook(id e, SEL s, id p) {
  if (CORNER_MAKES(e)) cornerMaker.makes = cornerIsMaker(p);
  cornerRealSetC(e, s, p);
}

static void cornerBufferCHook(id e, SEL s, id b, NSUInteger o, NSUInteger i) {
  if (i == 1 && CORNER_MAKES(e)) {
    cornerMaker.table = b;
    cornerMaker.at = o;
  }
  cornerRealBufferC(e, s, b, o, i);
}

static void cornerOffsetCHook(id e, SEL s, NSUInteger o, NSUInteger i) {
  if (i == 1 && CORNER_MAKES(e)) cornerMaker.at = o;
  cornerRealOffsetC(e, s, o, i);
}

typedef void (*CornerRun)(id, SEL, MTLSize, MTLSize);
static CornerRun cornerRealRun;

static void cornerRunHook(id e, SEL s, MTLSize n, MTLSize z) {
  if (CORNER_MAKES(e) && cornerMaker.makes) {
    atomic_store_explicit(&cornerRan, YES, memory_order_relaxed);
    cornerLook(&cornerMaker);
  }
  cornerRealRun(e, s, n, z);
}

typedef void (*CornerFence)(id, SEL, id);
static CornerFence cornerRealFence;

static void cornerFenceHook(id e, SEL s, id f) {
  if (CORNER_MAKES(e)) {
    if (cornerMaker.fences < CORNER_FENCES) cornerMaker.fence[cornerMaker.fences] = f;
    cornerMaker.fences++;
  }
  cornerRealFence(e, s, f);
}

typedef void (*CornerEnd)(id, SEL);
static CornerEnd cornerRealEnd;

// a copy, because our own step writes notes, too
static void cornerEndHook(id e, SEL s) {
  BOOL mine = CORNER_MAKES(e);
  cornerRealEnd(e, s);
  if (!mine) return;
  cornerMaker.step = nil;
  if (cornerMaker.root) {
    const CornerMaker done = cornerMaker;
    cornerCopy(&done);
  }
}

// ---- start ----
static MTLRenderPassDescriptor *cornerPass(id<MTLTexture> t, NSUInteger level) {
  MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
  d.colorAttachments[0].texture = t;
  d.colorAttachments[0].level = level;
  d.colorAttachments[0].loadAction = MTLLoadActionClear;
  d.colorAttachments[0].storeAction = MTLStoreActionStore;
  return d;
}

// (cornerWork) hooks for copies, then a test: is every way to write to an image noticed? Nothing of this is sent to the
// chip
static BOOL cornerWatchCopies(void) {
  @autoreleasepool {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint
                                                                                 width:32
                                                                                height:32
                                                                             mipmapped:YES];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite |
              MTLTextureUsagePixelFormatView;
    id<MTLTexture> t = [[cornerGpu newTextureWithDescriptor:d] autorelease],
                   other = [[cornerGpu newTextureWithDescriptor:d] autorelease], view[2];
    id<MTLBuffer> data = [[cornerGpu newBufferWithLength:8192 options:MTLResourceStorageModePrivate] autorelease];
    for (int i = 0; i < 2; i++)
      view[i] = [[t newTextureViewWithPixelFormat:MTLPixelFormatR32Float
                                      textureType:MTLTextureType2D
                                           levels:NSMakeRange(i, 1)
                                           slices:NSMakeRange(0, 1)] autorelease];
    id<MTLCommandQueue> q = [[cornerGpu newCommandQueue] autorelease];
    id<MTLCommandBuffer> b = [q commandBuffer];
    id<MTLBlitCommandEncoder> l = [b blitCommandEncoder];
    [l endEncoding];
    Class c = object_getClass(l);
    if (!t || !other || !view[0] || !view[1] || !data || !l) return NO;
    const CornerHook hooks[] = {
        {c,
         "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
         "v120@0:8@16Q24Q32Q40" CORNER_SIZE "48@72Q80Q88" CORNER_SIZE "96", (IMP)cornerBTHook, &cornerRealBT},
        {c,
         "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:",
         "v128@0:8@16Q24Q32Q40" CORNER_SIZE "48@72Q80Q88" CORNER_SIZE "96Q120", (IMP)cornerBTOHook, &cornerRealBTO},
        {c,
         "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
         "v136@0:8@16Q24Q32" CORNER_SIZE "40" CORNER_SIZE "64@88Q96Q104" CORNER_SIZE "112", (IMP)cornerTTHook,
         &cornerRealTT},
        {c, "copyFromTexture:toTexture:", "v32@0:8@16@24", (IMP)cornerToHook, &cornerRealTo}};
    if (!cornerSwap(hooks, sizeof hooks / sizeof *hooks)) return NO;
    MTLSize z = MTLSizeMake(8, 8, 1);
    MTLOrigin o = MTLOriginMake(0, 0, 0);
    id<MTLRenderCommandEncoder> r;
    id<MTLComputeCommandEncoder> k;
    unsigned wrong = 0;
    // the first ten write to the large picture, the others to a smaller level or to another image
    for (int way = 0; way < 15; way++) {
      BOOL counts = way < 10;
      atomic_store(&cornerImage, t);
      switch (way) {
      case 0:
      case 1:
      case 10:
        r = [b renderCommandEncoderWithDescriptor:cornerPass(way == 0 ? t : view[way == 10], 0)];
        [r endEncoding];
        break;
      case 2:
      case 11:
        r = [b renderCommandEncoderWithDescriptor:cornerPass(other, 0)];
        [r useResource:way == 2 ? view[0] : view[1]
                 usage:MTLResourceUsageRead | MTLResourceUsageWrite
                stages:MTLRenderStageFragment];
        [r endEncoding];
        break;
      case 3:
      case 12:
        k = [b computeCommandEncoder];
        [k useResource:way == 3 ? view[0] : view[1] usage:MTLResourceUsageWrite];
        [k endEncoding];
        break;
      case 4:
      case 13:
        k = [b computeCommandEncoder];
        if (way == 4) [k useResource:t usage:MTLResourceUsageWrite];
        else {
          [k useResource:view[0] usage:MTLResourceUsageRead];
          [k useResource:data usage:MTLResourceUsageWrite];
        }
        [k endEncoding];
        break;
      case 9:
        k = [b computeCommandEncoder];
        [k setTexture:view[0] atIndex:0];
        [k endEncoding];
        break;
      default:
        l = [b blitCommandEncoder];
        if (way == 5)
          [l copyFromBuffer:data
                     sourceOffset:0
                sourceBytesPerRow:128
              sourceBytesPerImage:4096
                       sourceSize:z
                        toTexture:t
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:o];
        if (way == 6)
          [l copyFromBuffer:data
                     sourceOffset:0
                sourceBytesPerRow:128
              sourceBytesPerImage:4096
                       sourceSize:z
                        toTexture:t
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:o
                          options:MTLBlitOptionNone];
        if (way == 7 || way == 14)
          [l copyFromTexture:other
                    sourceSlice:0
                    sourceLevel:0
                   sourceOrigin:o
                     sourceSize:z
                      toTexture:t
               destinationSlice:0
               destinationLevel:way == 14
              destinationOrigin:o];
        if (way == 8) [l copyFromTexture:other toTexture:t];
        [l endEncoding];
      }
      if ((atomic_exchange(&cornerImage, NULL) == NULL) != counts) wrong |= 1u << way;
    }
    if (wrong)
      note("corner: not every way to write to an image is noticed on this macOS (%x), the original draws\n", wrong);
    return !wrong;
  }
}

static void cornerStart(void) { // when the library is loaded
  if (!isGame() || !featureOn("corner")) return;
  Dl_info at;
  if (dladdr((void *)cornerStart, &at)) {
    unsigned long n = 0;
    uint8_t *code = getsegmentdata((const struct mach_header_64 *)at.dli_fbase, "__TEXT", &n);
    cornerSelf = (uintptr_t)code;
    cornerSelfEnd = cornerSelf + n;
  }
  if (!cornerSelf) return;
  // never on a thread of the game
  cornerOn = YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    @autoreleasepool {
      id<MTLDevice> d = MTLCreateSystemDefaultDevice();
      if (d) cornerWatchSamplers(d);
      [d release];
    }
  });
}

static void cornerDevice(id<MTLDevice> d) {
  @autoreleasepool { // at the first image DXMT makes
    if (!cornerOn || cornerGpu || !chipHas(d, 7)) return;
    if (@available(macOS 15.0, *)) {
    } else {
      note("corner: needs macOS 15, doing nothing\n");
      return;
    }
    cornerGpu = [d retain];
    cornerWork = dispatch_queue_create(
        "petit corner", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    cornerWatchSamplers(d);
    MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:16
                                                                                height:16
                                                                             mipmapped:NO];
    x.storageMode = MTLStorageModePrivate;
    x.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [[d newTextureWithDescriptor:x] autorelease];
    // never sent to the chip, only asked for their classes
    id<MTLCommandBuffer> b = [[[d newCommandQueue] autorelease] commandBuffer];
    id c = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    [c endEncoding];
    id r = t ? [b renderCommandEncoderWithDescriptor:cornerPass(t, 0)] : nil;
    [r endEncoding];
    Class dc = object_getClass(d), bc = object_getClass(b), cc = object_getClass(c), rc = object_getClass(r);
    const CornerHook hooks[] = {
        {dc, "newRenderPipelineStateWithDescriptor:options:reflection:error:", "@48@0:8@16Q24^@32^@40",
         (IMP)cornerNewPipeHook, &cornerRealNewPipe},
        {dc, "newComputePipelineStateWithDescriptor:options:reflection:error:", "@48@0:8@16Q24^@32^@40",
         (IMP)cornerNewMakerHook, &cornerRealNewMaker},
        {cc, "useResource:usage:", "v32@0:8@16Q24", (IMP)cornerUseCHook, &cornerRealUseC},
        {cc, "setTexture:atIndex:", "v32@0:8@16Q24", (IMP)cornerTexHook, &cornerRealTex},
        {cc, "setComputePipelineState:", "v24@0:8@16", (IMP)cornerSetCHook, &cornerRealSetC},
        {cc, "setBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)cornerBufferCHook, &cornerRealBufferC},
        {cc, "setBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)cornerOffsetCHook, &cornerRealOffsetC},
        {cc, "dispatchThreadgroups:threadsPerThreadgroup:", "v64@0:8" CORNER_SIZE "16" CORNER_SIZE "40",
         (IMP)cornerRunHook, &cornerRealRun},
        {cc, "updateFence:", "v24@0:8@16", (IMP)cornerFenceHook, &cornerRealFence},
        {cc, "endEncoding", "v16@0:8", (IMP)cornerEndHook, &cornerRealEnd},
        {rc, "setRenderPipelineState:", "v24@0:8@16", (IMP)cornerSetHook, &cornerRealSet},
        {rc, "setFragmentBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)cornerBufferHook, &cornerRealBuffer},
        {rc, "setFragmentBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)cornerOffsetHook, &cornerRealOffset},
        {rc, "useResource:usage:stages:", "v40@0:8@16Q24Q32", (IMP)cornerUseHook, &cornerRealUse},
        {rc, "drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:", "v56@0:8Q16Q24Q32Q40Q48",
         (IMP)cornerDrawHook, &cornerRealDraw},
        {rc,
         "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:",
         "v80@0:8Q16Q24Q32@40Q48Q56q64Q72", (IMP)cornerDrawIHook, &cornerRealDrawI},
        // the last ones: they start everything
        {bc, "computeCommandEncoderWithDispatchType:", "@24@0:8Q16", (IMP)cornerOpenHook, &cornerRealOpen},
        {bc, "computeCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)cornerOpenWithHook, &cornerRealOpenWith},
        {bc, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)cornerNewHook, &cornerRealNew}};
    if (!c || !r || cc == rc || !cornerSwap(hooks, sizeof hooks / sizeof *hooks)) {
      atomic_store(&cornerReady, -1);
      return;
    }
    note("corner: waiting for the game's corner shading\n");
  }
}
