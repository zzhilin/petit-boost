// Smooth: shows about twice as many pictures as the game draws. Part of Petit Boost, switch "smooth".
//
// Between two real frames it puts one invented picture that lies half way: 44 real frames a second are seen as about
// 88. The game itself does not get faster, it gets slightly slower, and a real frame is shown half a frame later.
// Whenever something is not as expected, the invented pictures stop and DXMT goes on as if we were not here.
//
// One frame, in the order in which DXMT's thread writes it for the graphics chip:
//   1 MOTION    The game's temporal step (FSR 2 or alike) reads an image that says how far every pixel has moved. We
//   find it, find out what its numbers
//               mean by measuring, and add a small job to that step which writes the motion down for us.
//   2 WORLD     The interface is drawn on top of the finished world in one drawing step. Right before its first part is
//   drawn we copy the world. 3 STAND-IN  DXMT asks the window for a drawable and gets an object that looks like one but
//   holds an image of ours. DXMT never waits for the display. 4 WAY       When DXMT presents the stand-in, a job at the
//   end of the same command buffer works out where everything is half way. 5 SCREEN    When the chip has finished, a
//   thread of our own draws the invented picture into a real drawable, and half a frame later the real one.
// The invented picture moves only the world and puts the interface back on top, so text and half-transparent panels
// stand still.
//
// Uses from petit_boost.m: note(), featureOn(), isGame(), layerStart, layerEnd. Everything marked (writer) belongs to
// the one thread that writes DXMT's commands; everything marked (lock) is guarded by smoothLock. The writer never waits
// for us in normal play; when stand-ins end, or no image is free, for 0.2 s at most.

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <dlfcn.h>
#import <mach-o/getsect.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <mach/semaphore.h>
#import <mach/thread_policy.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <pthread.h>
#import <signal.h>
#import <stdatomic.h>
#ifndef SMOOTH_TESTED // the test programs look in here; nothing in the real library
#define SMOOTH_TESTED(drawable, number, middle, due)
#endif
static BOOL isGame(void);

// ======== programs for the graphics chip ========

#define SMOOTH_SOURCE(...) @"#include <metal_stdlib>\nusing namespace metal;\n" #__VA_ARGS__
static NSString *const smoothSource = SMOOTH_SOURCE(
    constexpr sampler lin(coord::pixel, filter::linear, address::clamp_to_edge),
    one(coord::pixel, filter::nearest, address::clamp_to_edge);
    static half far3(half3 a, half3 b) {
      half3 d = abs(a - b);
      return max(max(d.x, d.y), d.z);
    }

    // ---- 1 motion ----
    // In the game's step: motion and nearness of the nearest pixel of every 2x2 block. xy = pixels from now to before,
    // z = nearness 0..1, 1 = near
    struct Gather {
      float2 scale;
      uint reversed, pad;
    };
    kernel void gather(texture2d<float> mv [[texture(0)]], texture2d<float> z [[texture(1)]],
                       texture2d<float, access::write> o [[texture(2)]], constant Gather &s [[buffer(0)]],
                       uint2 g [[thread_position_in_grid]]) {
      // in this order: below left, below right, above right, above left
      float4 q = z.gather(one, float2(g * 2 + 1));
      if (!s.reversed) q = 1 - q;
      float d = max(max(q.x, q.y), max(q.z, q.w));
      uint2 best = g * 2 + (q.w == d ? uint2(0, 0) : q.z == d ? uint2(1, 0) : q.x == d ? uint2(0, 1) : uint2(1, 1));
      // never let a broken number through
      float2 v = mv.read(min(best, uint2(mv.get_width() - 1, mv.get_height() - 1))).xy * s.scale;
      bool2 broken = (as_type<uint2>(v) & 0x7f800000) == 0x7f800000;
      o.write(float4(clamp(select(v, float2(0), broken), -8192.0f, 8192.0f),
                     (as_type<uint>(d) & 0x7f800000) == 0x7f800000 ? 0 : saturate(d), 0),
              g);
    }
    // The measuring: 960 spots a frame, another place every time
    // deep: 0 far = 1, 1 far = 0, 2 no depth image. world: 0 none, 1 full size, 32 only every 32nd pixel
    struct Ask {
      uint2 size;
      uint seed, first, images, best[6], deep, world, pad;
    };
    static float2 place(uint i, constant Ask &a) {
      uint h = i * 2654435761u ^ a.seed * 2246822519u;
      h ^= h >> 15;
      h *= 2246822519u;
      h ^= h >> 13;
      h *= 3266489917u;
      h ^= h >> 16;
      return (float2(i % 40, i / 40) + float2(h & 0xffff, h >> 16) / 65536.0) / float2(40, 24);
    }
    // In the game's step: notes motion and depth on the spots, for every image that may hold motion. An outline moves
    // with the thing in front
    kernel void spots(array<texture2d<float>, 6> m [[texture(0)]], texture2d<float> z [[texture(6)]],
                      constant Ask &a [[buffer(0)]], device float4 *o [[buffer(1)]],
                      uint i [[thread_position_in_grid]]) {
      uint2 p = min(uint2(place(i, a) * float2(a.size)), a.size - 1), near = p;
      float d = z.read(p).x, top = -1, r = max(2.0, float(a.size.y) / 360);
      if (a.deep < 2)
        for (int k = 0; k < 9; k++) {
          uint2 q =
              uint2(clamp(float2(p) + float2((k + 4) % 9 % 3 - 1, (k + 4) % 9 / 3 - 1) * r, 0.0, float2(a.size - 1)));
          float v = z.read(q).x;
          if (!a.deep) v = 1 - v;
          if (v > top) {
            top = v;
            near = q;
          }
        }
      for (uint c = 0; c < a.images; c++) o[i * 6 + a.first + c] = float4(m[c].read(near).xy, d, 0);
    }
    // 3x3 brightness values around p, without their average
    static void patch(texture2d<float> t, float2 p, float r, thread float *v) {
      float s = 0;
      for (int k = 0; k < 9; k++) {
        v[k] = dot(t.sample(lin, p + float2(k % 3 - 1, k / 3 - 1) * r).rgb, float3(0.3, 0.59, 0.11));
        s += v[k];
      }
      for (int k = 0; k < 9; k++) v[k] -= s / 9;
    } static float gap(thread const float *v, thread const float *w) {
      float s = 0;
      for (int k = 0; k < 9; k++) s += abs(v[k] - w[k]);
      return s;
    } static void add(device atomic_uint *n, uint i) { atomic_fetch_add_explicit(n + i, 1, memory_order_relaxed); }
    // At the end of the frame: which meaning of the numbers explains the step from the last picture to this one? Kind 0
    // = nothing moves, 1..12 = sign of x and y, unit. And: is that copy really the world as it was before the
    // interface? Then it shows what the final picture shows, wherever that has changed since the last frame (last
    // frame's picture would fit where nothing moves)
    kernel void meaning(texture2d<float> now [[texture(0)]], texture2d<float> was [[texture(1)]],
                        texture2d<float> world [[texture(2)]], constant Ask &a [[buffer(0)]],
                        device const float4 *o [[buffer(1)]], device atomic_uint *n [[buffer(2)]],
                        uint i [[thread_position_in_grid]]) {
      float2 size = float2(a.size), p = floor(place(i, a) * size) + 0.5;
      float v[9], w[9], l = max(2.0, size.y / 360), z = o[i * 6].z;
      uint2 cell = uint2(p) / 32, c = min(cell * 32 + 16, a.size - 1);
      float3 f = now.read(c).rgb, d = abs(f - was.read(c).rgb);
      if (max(max(d.x, d.y), d.z) > 0.012) {
        add(n, 7);
        d = abs(f - world.read(a.world == 32 ? cell : c).rgb);
        if (a.world && max(max(d.x, d.y), d.z) < 0.006) add(n, 8);
      }
      add(n, 2 + (z == 0 ? 0 : z > 0 && z < 0.5 ? 1 : z >= 0.5 && z < 1 ? 2 : z == 1 ? 3 : 4));
      // a plain area says nothing
      patch(now, p, l, v);
      float t = 0;
      for (int k = 0; k < 9; k++) t += abs(v[k]);
      if (!(t > 0.05)) return;
      add(n, 0);
      t = 1 / t;
      patch(was, p, l, w);
      float still = gap(v, w) * t;
      bool fits0 = still < 0.45, fails0 = still > 0.8;
      if (fails0) add(n, 1);
      uint yes[6], no[6];
      for (uint c = 0; c < a.images; c++) {
        float2 r = o[i * 6 + c].xy;
        uint fit = fits0, fail = fails0;
        device atomic_uint *q = n + 9 + c * 214;
        for (uint k = 1; k < 13; k++) {
          float2 d = r *
                     (k < 5   ? size
                      : k < 9 ? float2(1)
                              : size * 0.5) *
                     float2((k - 1) & 1 ? -1 : 1, (k - 1) & 2 ? -1 : 1);
          // claims no movement here: can only lose
          if (!(dot(d, d) >= 2.25)) {
            fail |= uint(fails0) << k;
            continue;
          }
          float2 s = p + d;
          if (any(s < 8) || any(s > size - 8)) {
            fail |= 1u << k;
            continue;
          }
          patch(was, s, l, w);
          float e = gap(v, w) * t;
          if (e < 0.45) fit |= 1u << k;
          else if (e > 0.8) fail |= 1u << k;
          if (fails0) add(q, 169 + (e < 0.45 ? 0 : 13) + k);
          else if (fits0 && e > 0.8) add(q, 195 + k);
        }
        for (uint x = 0; x < 13; x++)
          if (fit >> x & 1)
            for (uint y = 0; y < 13; y++)
              if (fail >> y & 1) add(q, x * 13 + y);
        yes[c] = a.best[c] ? fit >> a.best[c] & 1 : 0;
        no[c] = a.best[c] ? fail >> a.best[c] & 1 : 0;
      }
      for (uint c = 0; c < a.images; c++)
        if (yes[c])
          for (uint y = 0; y < a.images; y++)
            if (no[y]) add(n + 9 + c * 214, 208 + y);
    }

    // ---- 2 world ----
    // In the game's interface step: copies what has been drawn so far, all of it or only every 32nd pixel. One thread
    // per tile, which hands over the whole tile at once: half the time of pixel by pixel
    struct Pixel { half4 c [[color(0)]]; };
    kernel void grab(imageblock<Pixel, imageblock_layout_implicit> tile,
                     texture2d<half, access::write> o [[texture(0)]], constant uint &every [[buffer(0)]],
                     uint2 g [[threadgroup_position_in_grid]]) {
      uint2 n = uint2(tile.get_width(), tile.get_height()), a = g * n;
      if (every == 1) {
        o.write(tile.slice<half4>(0), a);
        return;
      }
      uint2 first = (a + every / 2 - 1) / every;
      for (uint2 c = first; c.y * every + every / 2 < a.y + n.y; c.y++)
        for (c.x = first.x; c.x * every + every / 2 < a.x + n.x; c.x++)
          o.write(tile.read(ushort2(c * every + every / 2 - a)).c, c);
    }

    // ---- 4 way ----
    // Does the new world follow from the old one? 14400 looks; after a cut most of them do not fit, then no picture is
    // invented
    kernel void compare(texture2d<half> now [[texture(0)]], texture2d<half> was [[texture(1)]],
                        texture2d<float> m [[texture(2)]], device atomic_uint *bad [[buffer(0)]],
                        uint2 g [[thread_position_in_grid]], uint2 n [[threads_per_grid]]) {
      float2 z = float2(now.get_width(), now.get_height()), p = floor((float2(g) + .5f) / float2(n) * z) + .5f,
             v = m.read(uint2(p) / 2).xy;
      half3 a = now.sample(lin, p).rgb, b = was.sample(lin, p).rgb;
      half fits = far3(a, b);
      if (all(p + v > 0) && all(p + v < z)) fits = min(fits, far3(a, was.sample(lin, p + v).rgb));
      if (all(p - v > 0) && all(p - v < z)) fits = min(fits, far3(b, now.sample(lin, p - v).rgb));
      uint miss = simd_sum(uint(fits > .1h));
      if (simd_is_first() && miss) atomic_fetch_add_explicit(bad, miss, memory_order_relaxed);
    }
    // nearness on a logarithmic scale, 1638 steps for every doubling
    static uint code(float z) { return uint(clamp((log2(max(z, 1e-6f)) + 20) * 1638, 0.0f, 32767.0f)); }
    // a different surface, in front of b
    static bool nearer(float a, float b) { return a > b * 1.02f + 2e-5f; }
    // Move every 2x2 block half way; the nearest one wins. An entry: 15 bits nearness, bit 16 = comes from the new
    // frame, 8 + 8 bits distance from where it was. The blocks of the old frame move on as they did before, but only
    // those the new frame no longer shows (covered, or gone from the screen); such a block wins only when it is clearly
    // (5 percent) in front of the new frame's
    kernel void clean(device uint4 *f [[buffer(0)]], uint i [[thread_position_in_grid]]) {
      f[i] = 0;
    } constant uint FRESH = 1u << 16;
    static void drop(device atomic_uint *f, float3 v, float way, uint mark, int2 g, int2 s) {
      float2 t = float2(g) + v.xy * way, c = floor(t);
      int2 n = 1 + int2(t - c > .05f);
      uint near = (code(mark ? v.z : v.z / 1.05f) & ~1u) << 16 | mark;
      for (int y = 0; y < n.y; y++)
        for (int x = 0; x < n.x; x++) {
          int2 q = int2(c) + int2(x, y), o = q - g;
          if (all(q >= 0) && all(q < s) && all(abs(o) <= 126))
            atomic_fetch_max_explicit(&f[q.y * s.x + q.x], near | uint(o.x + 128) << 8 | uint(o.y + 128),
                                      memory_order_relaxed);
        }
    } kernel void splat(texture2d<float> m [[texture(0)]], texture2d<float> mw [[texture(1)]],
                        device atomic_uint *f [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
      int2 s = int2(m.get_width(), m.get_height());
      drop(f, m.read(g).xyz, .25f, FRESH, int2(g), s);
      float3 v = mw.read(g).xyz;
      float2 l = float2(g) + .5f - v.xy * .5f;
      if (any(l < 0) || any(l > float2(s)) || nearer(m.sample(one, l).z, v.z)) drop(f, v, -.25f, 0, int2(g), s);
    }
    // For every 2x2 block of the invented picture: the nearest and the farthest motion around it, and which of the two
    // frames shows each of them
    static bool outside(float2 at, float2 s) {
      return any(at < 0) || any(at >= s);
    } static bool hidden(float2 at, float z, texture2d<float> m, float2 s) {
      float4 q = m.gather(lin, at, int2(0), component::z);
      return outside(at, s) || nearer(max(max(q.x, q.y), max(q.z, q.w)), z);
    } static uint shares(bool a, bool b) { return a == b ? 1
                                                  : a    ? 0
                                                         : 2; }
    // Which frame shows this thing? Lowest two bits: share of the new frame (0, 1 = half, 2 = all), the rest: nearness.
    // Hidden in both: the way is bent to the closest spot where the same background can be seen
    static uint seen(float2 h, thread float2 &v, float z, texture2d<float> m, texture2d<float> mw, float2 s) {
      float2 a = h - v * .25f, b = h + v * .25f;
      bool na = hidden(a, z, m, s), nb = hidden(b, z, mw, s);
      uint k = shares(na, nb);
      if (na && nb) {
        na = outside(a, s) || nearer(m.sample(one, a).z, z);
        nb = outside(b, s) || nearer(mw.sample(one, b).z, z);
        k = shares(na, nb);
      }
      if (na && nb) {
        const float2 dir[8] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {.7, .7}, {-.7, -.7}, {.7, -.7}, {-.7, .7}};
        bool found = false;
        for (float r = 2; r < 24 && !found; r *= 1.5f)
          for (int i = 0; i < 8 && !found; i++) {
            float2 d = dir[i] * r;
            if (!hidden(a + d, z, m, s)) {
              v -= 4 * d;
              k = 2;
              found = true;
            } else if (!hidden(b + d, z, mw, s)) {
              v += 4 * d;
              k = 0;
              found = true;
            }
          }
      }
      return (code(z) & ~3u) | k;
    }
    // the motion behind an entry
    static float3 follow(uint k, int2 q, texture2d<float> m, texture2d<float> mw) {
      uint2 at = uint2(q - int2(int(k >> 8 & 255) - 128, int(k & 255) - 128));
      return k & FRESH ? m.read(at).xyz : mw.read(at).xyz;
    } kernel void settle(texture2d<float> m [[texture(0)]], texture2d<float> mw [[texture(1)]],
                         texture2d<float, access::write> o [[texture(2)]],
                         texture2d<uint, access::write> share [[texture(3)]], device const uint *f [[buffer(0)]],
                         uint2 g [[thread_position_in_grid]]) {
      int2 s = int2(m.get_width(), m.get_height()), h = int2(g), pn = h, pf = h;
      uint own = f[h.y * s.x + h.x], kn = 0, kf = 0;
      const uint ALL = ~FRESH;
      // three at once
      for (int y = -1; y < 2; y++) {
        if (h.y + y < 0 || h.y + y >= s.y) continue;
        uint3 r = uint3(*(device const packed_uint3 *)(f + (h.y + y) * s.x + h.x - 1));
        for (int x = -1; x < 2; x++) {
          uint k = r[x + 1];
          if (!k || h.x + x < 0 || h.x + x >= s.x) continue;
          if (!kn || (k & ALL) > (kn & ALL)) {
            kn = k;
            pn = h + int2(x, y);
          }
          if (!kf || (k & ALL) < (kf & ALL)) {
            kf = k;
            pf = h + int2(x, y);
          }
        }
      }
      // nothing lands here: look around for the background
      if (!own) {
        const int2 dir[8] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {-1, -1}, {1, -1}, {-1, 1}};
        uint best = 0;
        int2 at = h;
        for (int d = 0; d < 8; d++)
          for (int r = 2; r < 80; r += r / 2 + 1) {
            int2 q = h + r * dir[d];
            if (any(q < 0) || any(q >= s)) break;
            uint k = f[q.y * s.x + q.x];
            if (k) {
              if (!best || (k & ALL) < (best & ALL)) {
                best = k;
                at = q;
              }
              break;
            }
          }
        if (best) {
          kf = best;
          pf = at;
          if (!kn) {
            kn = best;
            pn = at;
          }
        }
      }
      float2 c = float2(h) + .5f, z = float2(s);
      float3 a = kn ? follow(kn, pn, m, mw) : float3(0), b = kf ? follow(kf, pf, m, mw) : a;
      float2 va = a.xy, vb = b.xy;
      bool same = all(abs(va - vb) < .3f);
      uint sa = seen(c, va, a.z, m, mw, z), sb;
      if (kn && !(kn & FRESH)) sa &= ~3u;
      if (same) {
        vb = va;
        sb = sa;
      } else {
        sb = seen(c, vb, b.z, m, mw, z);
        if (kf && !(kf & FRESH)) sb &= ~3u;
      }
      o.write(float4(va, vb), g);
      share.write(uint4(sa, sb, 0, 0), g);
    }

    // ---- 5 screen ----
    vertex float4 whole(uint i [[vertex_id]]) {
      return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);
    } fragment half4 copy(float4 at [[position]], texture2d<half> t [[texture(0)]]) { return t.read(uint2(at.xy)); }
    // Sharp fetch between pixels (Catmull-Rom): a plain linear fetch would blur every second picture. Of the outer
    // samples only the heavier ones are taken, which can hardly be seen
    static half3 sharp(texture2d<half> t, float2 p) {
      float2 c = floor(p - .5f) + .5f, f = p - c, w0 = f * (-.5f + f * (1 - .5f * f)),
             w1 = 1 + f * f * (-2.5f + 1.5f * f), w2 = f * (.5f + f * (2 - 1.5f * f)), w3 = f * f * (-.5f + .5f * f),
             w = w1 + w2, q = c + w2 / w;
      bool2 first = f < .5f;
      float2 e = select(c + 2, c - 1, first), k = select(w3, w0, first) * w.yx;
      float m = w.x * w.y;
      float3 r = float3(t.sample(lin, float2(q.x, e.y)).rgb) * k.y + float3(t.sample(lin, float2(e.x, q.y)).rgb) * k.x +
                 float3(t.sample(lin, q).rgb) * m;
      return half3(saturate(r / (k.x + k.y + m)));
    }
    // Both frames together, by weight. Only the heavier one is fetched sharply, the other adds its difference: looks
    // the same as two sharp fetches, for less time. Where they clearly disagree (petals, sparks: things without motion
    // data) only the heavier one counts: one solid petal, slightly off its place, instead of two pale ones
    static half3 both(texture2d<half> now, texture2d<half> was, float2 pa, float2 pb, half wa, half wb) {
      bool n = wa >= wb;
      half low = n ? wb : wa;
      half3 r = n ? sharp(now, pa) : sharp(was, pb);
      if (low < .01h) return r;
      half3 x = was.sample(lin, pb).rgb - now.sample(lin, pa).rgb, y = abs(x);
      low *= 1 - smoothstep(.1h, .25h, max(max(y.x, y.y), y.z));
      return saturate(r + low * (n ? x : -x));
    }
    // Which way does this pixel go? At outlines two are possible: the near thing's, if both frames really show it at
    // the end of that way, else the background's. xy = motion, z = share of the new frame
    static float3 choose(float2 p, uint2 h, texture2d<float> way, texture2d<uint> share, texture2d<half> now,
                         texture2d<half> was, texture2d<float> m, texture2d<float> mw) {
      float4 s = way.read(h);
      uint2 k = share.read(h).xy;
      float2 part = float2(k & 3) * .5f;
      if (all(s.xy == s.zw)) return float3(s.xy, part.x);
      float2 x = s.xy * .5f, y = s.zw * .5f;
      uint nz = k.x >> 2, fz = k.y >> 2;
      bool near = true;
      if (nz > fz + 20) {
        uint middle = (nz + fz) / 2;
        bool za = code(m.sample(one, (p - x) * .5f).z) >> 2 > middle,
             zb = code(mw.sample(one, (p + x) * .5f).z) >> 2 > middle;
        if (za && zb) return float3(s.xy, part.x);
        near = za || zb;
      }
      if (near && part.x == .5f) {
        half en = far3(now.sample(lin, p - x).rgb, was.sample(lin, p + x).rgb);
        if (en > .03h) {
          half ef = part.y == .5f ? far3(now.sample(lin, p - y).rgb, was.sample(lin, p + y).rgb) : .1h;
          near = en <= ef;
        }
      }
      return near ? float3(s.xy, part.x) : float3(s.zw, part.y);
    }
    // The invented picture. The world is moved; where there is interface: final = its own colour + see-through * world,
    // so what the world has changed by is let through by that much. How see-through it is follows from how much of the
    // world's last change arrived in the final picture. Where the world has not changed, the neighbours are asked,
    // above all those of the same colour
    fragment half4 middle(float4 at [[position]], texture2d<half> now [[texture(0)]],
                          texture2d<half> was [[texture(1)]], texture2d<half> world [[texture(2)]],
                          texture2d<half> worldWas [[texture(3)]], texture2d<float> way [[texture(4)]],
                          texture2d<uint> share [[texture(5)]], texture2d<float> m [[texture(6)]],
                          texture2d<float> mw [[texture(7)]]) {
      float2 p = at.xy;
      uint2 g = uint2(p);
      float3 c = choose(p, g / 2, way, share, world, worldWas, m, mw);
      half3 r = both(world, worldWas, p - c.xy * .5f, p + c.xy * .5f, half(c.z), half(1 - c.z));
      half3 f = now.read(g).rgb, w = world.read(g).rgb;
      bool here = quad_any(far3(f, w) > .003h);
      // no interface. White on white and black on black cannot be told by this frame alone
      if (!here && !quad_any(all(f > .98h) || all(f < .02h))) return half4(r, 1);
      half3 d = was.read(g).rgb, x = worldWas.read(g).rgb;
      bool before = quad_any(far3(d, x) > .003h);
      if (!here && !before) return half4(r, 1);
      float3 df = float3(f - d), dw = float3(w - x), bf = quad_sum(df) * .25f, bw = quad_sum(dw) * .25f;
      float2 mine = float2(dot(df, dw), dot(dw, dw)), sum = quad_sum(mine) * .25f;
      if (sum.y < .003f && far3(r, w) > .01h)
        for (int i = 0; i < 8; i++) {
          const int2 dir[8] = {{5, 0}, {-5, 0}, {0, 5}, {0, -5}, {3, 3}, {-3, -3}, {3, -3}, {-3, 3}};
          uint2 q = uint2(clamp(int2(g) + dir[i], int2(0), int2(now.get_width(), now.get_height()) - 1));
          half3 a = now.read(q).rgb;
          float3 u = float3(a - was.read(q).rgb), v = float3(world.read(q).rgb - worldWas.read(q).rgb);
          sum += (far3(a, f) < .1h ? .1f : .005f) * float2(dot(u, v), dot(v, v));
        }
      // the interface is another one than before
      float t = saturate((sum.x + (before ? .5e-5f : 1e-5f)) / (sum.y + 1e-5f));
      bool changed = far3(half3(bf), half3(t * bw)) > .06h;
      // there is some interface (or its colour happens to be that of the world)
      if (far3(f, w) > .003h || (!changed && far3(d, x) > .003h)) {
        float3 top = select(float3(1.004h - f) / float3(1.004h - w), float3(f + .004h) / float3(w + .004h), f < w);
        float most = saturate(min(top.x, min(top.y, top.z)));
        // nearly solid counts as solid
        float q = clamp((mine.x + .0008f * t) / (mine.y + .0008f), 0.0f, most);
        r = saturate(f + half(q * smoothstep(.03f, .08f, q)) * (r - w));
      }
      return half4(r, 1);
    });

// ======== what all parts share ========

static BOOL smoothOn;                       // this is the game, and the switch was on when it started
static uintptr_t smoothSelf, smoothSelfEnd; // where our own library sits in memory
static id<MTLDevice> smoothGpu;
static id<MTLCommandQueue> smoothQueue; // our own, for drawing into the window
// (writer) DXMT's queue for the game's frames; it has a second one for clearing new images
static id smoothGameQueue;
static os_unfair_lock smoothLock = OS_UNFAIR_LOCK_INIT; // only ever held for a moment
static NSUInteger smoothW, smoothH;                     // (writer) size of the final picture
static uint32_t smoothCount = 1;                        // (writer) frames so far

// DXMT is calling, or another part of this library that passes DXMT's call on
static BOOL smoothOurs(void *from) {
  uintptr_t a = (uintptr_t)from;
  return (a >= layerStart && a < layerEnd) || (a >= smoothSelf && a < smoothSelfEnd);
}

static MTLPixelFormat smoothPlain(MTLPixelFormat f) {
  return f == MTLPixelFormatRGBA8Unorm_sRGB   ? MTLPixelFormatRGBA8Unorm
         : f == MTLPixelFormatBGRA8Unorm_sRGB ? MTLPixelFormatBGRA8Unorm
                                              : f;
}

// finished pictures; no HDR
static BOOL smoothColour(MTLPixelFormat f) {
  return f == MTLPixelFormatRGBA8Unorm || f == MTLPixelFormatBGRA8Unorm || f == MTLPixelFormatRGB10A2Unorm ||
         f == MTLPixelFormatBGR10A2Unorm;
}

static void screenFail(const char *why, BOOL forGood);

// nothing may ever be thrown into DXMT
static void smoothOops(NSException *e) {
  note("smooth: %s\n", e.reason.UTF8String ?: "?");
  screenFail("an unexpected exception", YES);
}

typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} SmoothHook;

static BOOL smoothSwap(const SmoothHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m) ?: "", h[i].types)) return NO;
  }
  for (int i = 0; i < n; i++) {
    SEL s = sel_registerName(h[i].name);
    Method m = class_getInstanceMethod(h[i].c, s);
    // the original first, so no call can arrive without one to go to
    IMP was = method_getImplementation(m);
    *(IMP *)h[i].was = was;
    atomic_thread_fence(memory_order_seq_cst);
    // compression.h may hook the same method at this very moment
    if (!class_addMethod(h[i].c, s, h[i].to, h[i].types)) {
      IMP before = method_setImplementation(class_getInstanceMethod(h[i].c, s), h[i].to);
      if (before != was) *(IMP *)h[i].was = before;
    }
  }
  return YES;
}

// ---- programs, made in the background ----
enum {
  SMOOTH_GATHER,
  SMOOTH_SPOTS,
  SMOOTH_MEANING,
  SMOOTH_COMPARE,
  SMOOTH_CLEAN,
  SMOOTH_SPLAT,
  SMOOTH_SETTLE,
  SMOOTH_KERNELS
};

enum { SMOOTH_COPY, SMOOTH_MIDDLE, SMOOTH_GRAB, SMOOTH_DRAWN }; // these depend on the pixel format they draw into

static id<MTLComputePipelineState> smoothKernel[SMOOTH_KERNELS];
static id<MTLLibrary> smoothLibrary;
static _Atomic int smoothReady; // 1 all kernels are there, -1 something could not be made

// state: 0 free, 1 being made, 2 there, 3 failed
static struct {
  _Atomic int state;
  MTLPixelFormat format;
  id<MTLRenderPipelineState> pipe;
} smoothDrawn[SMOOTH_DRAWN][4];

static void smoothBroken(NSError *e) {
  note("smooth: a program for the graphics chip could not be made: %s\n", e.localizedDescription.UTF8String ?: "?");
  atomic_store(&smoothReady, -1);
}

static void smoothCompile(void) {
  @autoreleasepool {
    static NSString *const names[] = {@"gather", @"spots", @"meaning", @"compare", @"clean", @"splat", @"settle"};
    NSError *e = nil;
    MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
    o.languageVersion = MTLLanguageVersion3_1;
    if (!(smoothLibrary = [smoothGpu newLibraryWithSource:smoothSource options:o error:&e])) {
      smoothBroken(e);
      return;
    }
    for (int i = 0; i < SMOOTH_KERNELS; i++) {
      id<MTLFunction> f = [smoothLibrary newFunctionWithName:names[i]];
      smoothKernel[i] = f ? [smoothGpu newComputePipelineStateWithFunction:f error:&e] : nil;
      [f release];
      if (!smoothKernel[i]) {
        smoothBroken(e);
        return;
      }
    }
    atomic_store(&smoothReady, 1);
  }
}

// nil while it is being made. "make" only from the writer's thread
static id<MTLRenderPipelineState> smoothDraw(int what, MTLPixelFormat f, BOOL make) {
  for (int k = 0; k < 4; k++) {
    int s = atomic_load(&smoothDrawn[what][k].state);
    if (s && smoothDrawn[what][k].format == f) return s == 2 ? smoothDrawn[what][k].pipe : nil;
    if (s || !make || atomic_load(&smoothReady) != 1) continue;
    smoothDrawn[what][k].format = f;
    atomic_store(&smoothDrawn[what][k].state, 1);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      @autoreleasepool {
        NSError *e = nil;
        id<MTLRenderPipelineState> p = nil;
        id<MTLFunction> g = [[smoothLibrary newFunctionWithName:what == SMOOTH_GRAB   ? @"grab"
                                                                : what == SMOOTH_COPY ? @"copy"
                                                                                      : @"middle"] autorelease],
                        v = [[smoothLibrary newFunctionWithName:@"whole"] autorelease];
        if (g && v && what == SMOOTH_GRAB) {
          MTLTileRenderPipelineDescriptor *d = [[[MTLTileRenderPipelineDescriptor alloc] init] autorelease];
          d.tileFunction = g;
          d.colorAttachments[0].pixelFormat = f;
          p = [smoothGpu newRenderPipelineStateWithTileDescriptor:d
                                                          options:MTLPipelineOptionNone
                                                       reflection:nil
                                                            error:&e];
        } else if (g && v) {
          MTLRenderPipelineDescriptor *d = [[[MTLRenderPipelineDescriptor alloc] init] autorelease];
          d.vertexFunction = v;
          d.fragmentFunction = g;
          d.colorAttachments[0].pixelFormat = f;
          p = [smoothGpu newRenderPipelineStateWithDescriptor:d error:&e];
        }
        smoothDrawn[what][k].pipe = p;
        atomic_store(&smoothDrawn[what][k].state, p ? 2 : 3);
        if (!p) smoothBroken(e);
      }
    });
    return nil;
  }
  return nil;
}

// ---- images ----
// Everything that belongs to one real frame. Every holder counts as one user; the images are used again only when
// nobody holds them.
typedef struct {
  // the final picture | the world before the interface, in the game's format | the same as plain numbers
  id<MTLTexture> real, world, worldRead;
  // half size: motion | where everything is half way | which frame shows it
  id<MTLTexture> motion, way, share;
  id<MTLBuffer> bad; // on how many spots the world does not follow from the last one
  // what to use as the world: worldRead, or real if there is no interface; nil = unknown
  id<MTLTexture> clean;
  // old: of another size, to be given up | moves: the motion of this frame is in it
  int users;
  BOOL old, moves;
} SmoothFrame;

typedef struct {
  NSUInteger w, h;
  MTLPixelFormat real, world;
} SmoothSize;

enum { SMOOTH_FRAMES = 8 };

static SmoothFrame smoothFrames[SMOOTH_FRAMES];
static SmoothSize smoothWant;     // (lock)
static id<MTLBuffer> smoothSplat; // (writer) work space, only used inside one frame
static SmoothFrame *smoothNow;    // (writer) the frame DXMT is writing, while stand-ins are on

static id<MTLTexture> smoothImage(MTLPixelFormat f, NSUInteger w, NSUInteger h, MTLTextureUsage more) {
  MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
  d.storageMode = MTLStorageModePrivate;
  d.usage = MTLTextureUsageShaderRead | more;
  return [smoothGpu newTextureWithDescriptor:d];
}

// work on its way holds on to them
static void smoothFree(SmoothFrame *f) {
  [f->real release];
  [f->world release];
  [f->worldRead release];
  [f->motion release];
  [f->way release];
  [f->share release];
  [f->bad release];
  *f = (SmoothFrame){0};
}

static BOOL smoothMake(SmoothFrame *f, SmoothSize s) { // about 190 MB at 5120x2880
  NSUInteger x = (s.w + 1) / 2, y = (s.h + 1) / 2;

  enum { DRAW = MTLTextureUsageRenderTarget, WRITE = MTLTextureUsageShaderWrite };

  *f = (SmoothFrame){0};
  f->real = smoothImage(s.real, s.w, s.h, DRAW);
  f->world = smoothImage(s.world, s.w, s.h, WRITE);
  f->worldRead = smoothPlain(s.world) == s.world ? [f->world retain]
                                                 : [f->world newTextureViewWithPixelFormat:smoothPlain(s.world)];
  f->motion = smoothImage(MTLPixelFormatRGBA16Float, x, y, WRITE);
  f->way = smoothImage(MTLPixelFormatRGBA16Float, x, y, WRITE);
  f->share = smoothImage(MTLPixelFormatRG16Uint, x, y, WRITE);
  f->bad = [smoothGpu newBufferWithLength:16 options:MTLResourceStorageModeShared];
  if (f->real && f->world && f->worldRead && f->motion && f->way && f->share && f->bad) return YES;
  smoothFree(f);
  return NO;
}

static BOOL smoothSame(SmoothSize a, SmoothSize b) {
  return a.w == b.w && a.h == b.h && a.real == b.real && a.world == b.world;
}

static SmoothSize smoothSizeOf(SmoothFrame *f) {
  return (SmoothSize){f->real.width, f->real.height, f->real.pixelFormat, f->world.pixelFormat};
}

static void smoothGiveLocked(SmoothFrame *f) {
  if (f && --f->users <= 0 && f->old) smoothFree(f);
}

static void smoothGive(SmoothFrame *f) {
  os_unfair_lock_lock(&smoothLock);
  smoothGiveLocked(f);
  os_unfair_lock_unlock(&smoothLock);
}

static void smoothSizeLocked(SmoothSize s) { // from now on images like this; the others go as soon as nobody uses them
  smoothWant = s;
  for (int k = 0; k < SMOOTH_FRAMES; k++) {
    SmoothFrame *f = &smoothFrames[k];
    if (!f->real || f->old || smoothSame(smoothSizeOf(f), s)) continue;
    if (f->users) f->old = YES;
    else smoothFree(f);
  }
}

// Images for one more frame: free ones, or new ones while there are fewer than "most" (that takes about 0.1 ms)
static SmoothFrame *smoothTake(int most) {
  SmoothFrame *f = NULL, *empty = NULL, made;
  int have = 0;
  os_unfair_lock_lock(&smoothLock);
  SmoothSize s = smoothWant;
  for (int k = 0; k < SMOOTH_FRAMES && !f; k++) {
    SmoothFrame *p = &smoothFrames[k];
    if (p->real && !p->old) {
      have++;
      if (!p->users) f = p;
    } else if (!p->real && !p->users) empty = p;
  }
  BOOL fresh = !f && have < most && empty && s.w;
  if (fresh) f = empty;
  if (f) {
    f->users = 1;
    f->moves = NO;
    f->clean = nil;
  }
  os_unfair_lock_unlock(&smoothLock);
  if (!fresh) return f;
  BOOL good = smoothMake(&made, s);
  os_unfair_lock_lock(&smoothLock);
  if (good) {
    made.users = 1;
    made.old = !smoothSame(s, smoothWant);
    *f = made;
  } else f->users = 0;
  os_unfair_lock_unlock(&smoothLock);
  return good ? f : NULL;
}

static void smoothDropNow(void) {
  smoothGive(smoothNow);
  smoothNow = NULL;
}

// smoothNow, taken when it is first needed; NULL while DXMT gets real drawables
static SmoothFrame *smoothCurrent(void);

// ======== 1 MOTION: which image of the game says how far everything has moved? ========
// DXMT names every image a compute step uses, so the step that reads a full-size motion image and a full-size depth
// image without writing them can be found without knowing the game. Our jobs go in right before DXMT closes the step:
// there the images are still safe to read, all later work of the game waits for them, and nothing DXMT has set is
// needed any more. What the numbers mean (sign, unit) is measured, not assumed: on 960 spots the last final picture is
// compared with this one for every possible meaning. If no input fits, the step's own cleaned-up copy of the motion is
// used; FSR 2 always writes one.

enum {
  MOTION_USES = 256,
  MOTION_PICKS = 6,
  MOTION_KINDS = 13,
  MOTION_PLACES = 12,
  MOTION_LOOKS = 4,
  MOTION_WRITTEN = 64,
  MOTION_SPOTS = 960,
  MOTION_HEAD = 9,
  MOTION_COUNTS = MOTION_HEAD + MOTION_PICKS * (MOTION_KINDS * MOTION_KINDS + 3 * MOTION_KINDS + MOTION_PICKS),
  MOTION_STRIDE = (MOTION_COUNTS * 4 + 255) & ~255,
  MOTION_NOTES = MOTION_SPOTS * MOTION_PICKS * 16
};

typedef enum { MotionUnknown, MotionSure, MotionDoubt } MotionState; // nothing fits yet | found | it stopped fitting

// as the shader reads it
typedef struct {
  uint32_t w, h, seed, first, images, best[MOTION_PICKS], deep, world, pad;
} MotionAsk;

// one image in one frame, as the shader counts
typedef struct {
  uint32_t m[MOTION_KINDS][MOTION_KINDS], good[MOTION_KINDS], bad[MOTION_KINDS], still[MOTION_KINDS],
      cross[MOTION_PICKS];
} MotionCount;

typedef struct { // one place in the frame where a motion image may be read
  uint32_t key, seen, frames;
  BOOL own;
  int best; // own: a result of that step itself, only used when no input fits
  float m[MOTION_KINDS][MOTION_KINDS], good[MOTION_KINDS], bad[MOTION_KINDS], still[MOTION_KINDS], cross[MOTION_PLACES];
  uint32_t wins[MOTION_KINDS];
} MotionPlace;

// one measurement on its way. all: every candidate, not only the chosen one
typedef struct {
  id<MTLCommandBuffer> b;
  uint32_t frame, images, key[MOTION_PICKS];
  BOOL taken, all;
} MotionLook;

typedef id (*MotionNew)(id, SEL, MTLDispatchType);
typedef void (*MotionUsing)(id, SEL, id, MTLResourceUsage);
typedef void (*MotionGroups)(id, SEL, MTLSize, MTLSize);
typedef void (*MotionIndirect)(id, SEL, id, NSUInteger, MTLSize);
typedef void (*MotionFence)(id, SEL, id);
typedef void (*MotionEnd)(id, SEL);
static MotionNew motionRealNew;
static MotionUsing motionRealUse;
static MotionGroups motionRealGroups, motionRealThreads;
static MotionIndirect motionRealIndirect;
static MotionFence motionRealFence;
static MotionEnd motionRealEnd;

// the compute step DXMT is writing right now, if it is one of the game's
static _Atomic(id) motionStep;
static _Atomic BOOL motionWatch; // the game's steps are only looked at while this is on
static Class motionBuffer;       // Metal's class for buffers: DXMT names those too

// all of these: (writer)
static struct {
  id<MTLTexture> image;
  NSUInteger use;
} motionUses[MOTION_USES];

static unsigned motionUsed, motionJobs, motionLate, motionTries;
static id motionClosed;
static id<MTLBuffer> motionNotes, motionCounts;
static MotionLook motionLooks[MOTION_LOOKS];
static int motionLooking = -1;
static unsigned motionColumns, motionSteps;

// what the steps wrote lately
static struct {
  id base;
  uint32_t frame, step;
} motionWritten[MOTION_WRITTEN];

static unsigned motionWrittenNext;
static MotionPlace motionPlaces[MOTION_PLACES];
static MotionState motionNow;
static int motionPlace = -1, motionKind;
static unsigned motionGood, motionBad, motionMissing, motionLines;
static uint32_t motionSeen;
static float motionCovered;
static uint32_t motionDepth[5];
static unsigned motionDepthAt;

static const char *motionName(int k) {
  static const char *const n[] = {"nothing",
                                  "+x +y, unit screen",
                                  "-x +y, unit screen",
                                  "+x -y, unit screen",
                                  "-x -y, unit screen",
                                  "+x +y, unit pixel",
                                  "-x +y, unit pixel",
                                  "+x -y, unit pixel",
                                  "-x -y, unit pixel",
                                  "+x +y, unit half screen",
                                  "-x +y, unit half screen",
                                  "+x -y, unit half screen",
                                  "-x -y, unit half screen"};
  return n[k];
}

// could hold motion: likely, possible
static int motionPair(NSUInteger f) {
  return f == MTLPixelFormatRG16Float || f == MTLPixelFormatRG32Float || f == MTLPixelFormatRG16Snorm ? 2
         : f == MTLPixelFormatRGBA16Float || f == MTLPixelFormatRGBA32Float                           ? 1
                                                                                                      : 0;
}

static int motionDeep(NSUInteger f) {
  return f == MTLPixelFormatDepth32Float_Stencil8 || f == MTLPixelFormatDepth32Float || f == MTLPixelFormatDepth16Unorm
             ? 2
         : f == MTLPixelFormatR32Float ? 1
                                       : 0;
}

static BOOL motionColour(NSUInteger f) {
  return f == MTLPixelFormatRGBA16Float || f == MTLPixelFormatRG11B10Float || f == MTLPixelFormatRGBA32Float ||
         smoothColour(smoothPlain(f));
}

// one line per change, never per frame; a restless scene must not fill the log
static void motionTell(MotionPlace *r, const char *what) {
  if (++motionLines > 60) return;
  int k = r->best;
  float all = r->good[k] + r->bad[k];
  note(
      "smooth: motion %s: step %u %s %u format %u, %s; %.0f spots moved, %.0f%% of them explained, %.0f stood still against it (frame %u)\n",
      what, r->key >> 16, r->own ? "own result" : "image", r->key >> 8 & 127, r->key & 255, motionName(k), all,
      all ? 100 * r->good[k] / all : 0, r->still[k], smoothCount);
}

static void motionForget(void) {
  memset(motionPlaces, 0, sizeof motionPlaces);
  motionNow = MotionUnknown;
  motionPlace = -1;
  motionGood = motionBad = motionTries = 0;
  motionCovered = 0;
}

static int motionFind(uint32_t key) {
  for (int i = 0; key && i < MOTION_PLACES; i++)
    if (motionPlaces[i].key == key) return i;
  return -1;
}

// measure every candidate in this frame? Once sure, only now and then
static BOOL motionFull(void) { return motionNow != MotionSure || !(smoothCount & 15); }

static BOOL motionFine(void) {
  return motionNow == MotionSure && !motionBad && motionCovered < .7f && motionSeen == smoothCount;
}

static BOOL motionProven(MotionPlace *r) { // enough different frames, and clearly better than every other meaning
  // wrong images explain about 1 %; particles and the like are never explained
  int k = r->best;
  if (!r->key || !k || r->wins[k] < 8 || r->good[k] < 240 || r->good[k] < .3f * (r->good[k] + r->bad[k])) return NO;
  for (int s = 1; s < MOTION_KINDS; s++)
    if (s != k && !(r->m[k][s] >= 60 && r->m[s][k] <= .25f * r->m[k][s])) return NO;
  return YES;
}

// a fits where b does not, clearly more often than the other way round
static BOOL motionBetter(int a, int b) { return motionPlaces[a].cross[b] > 1.5f * motionPlaces[b].cross[a] + 20; }

static void motionChoose(int i, const char *what) {
  motionPlace = i;
  motionKind = motionPlaces[i].best;
  motionNow = MotionSure;
  motionGood = motionBad = motionMissing = 0;
  motionCovered = 0;
  motionTell(&motionPlaces[i], what);
}

static void motionDecide(void) {
  int pick = -1;
  for (int own = 0; own < 2 && pick < 0; own++)
    for (int i = 0; i < MOTION_PLACES; i++)
      if (motionPlaces[i].own == own && motionProven(&motionPlaces[i]) &&
          (pick < 0 || motionPlaces[i].cross[pick] > motionPlaces[pick].cross[i]))
        pick = i;
  if (pick < 0) return;
  MotionPlace *r = &motionPlaces[pick];
  if (motionNow != MotionUnknown) {
    MotionPlace *was = &motionPlaces[motionPlace];
    if (motionNow == MotionDoubt && motionProven(was) && was->best != motionKind)
      motionChoose(motionPlace, "changed its meaning");
    // for example last frame's motion was taken by mistake
    else if (pick != motionPlace && !(r->own && !was->own) && motionProven(was) && motionBetter(pick, motionPlace))
      motionChoose(pick, "changed to a better image");
    return;
  }
  // wait a while...
  for (int i = 0; i < MOTION_PLACES; i++) {
    MotionPlace *o = &motionPlaces[i];
    if (i == pick || !o->key || !o->best) continue;
    // ...if two images fit, until one is clearly better, unless they say the same thing
    if (r->frames < 150 && o->own == r->own && motionProven(o) && !motionBetter(pick, i) &&
        r->cross[i] + o->cross[pick] > .02f * r->good[r->best])
      return;
    // ...if an input fits nearly as often, until it has enough evidence
    if (r->frames < 300 && r->own && !o->own && o->good[o->best] > .5f * r->good[r->best]) return;
  }
  motionChoose(pick, "found");
}

static void motionLearn(MotionLook *s, const uint32_t *n) { // one finished measurement
  uint32_t depth = 0;
  for (int i = 0; i < 5; i++) depth += motionDepth[i] += n[2 + i];
  // values outside 0..1 are no depth image: take the next one
  if (depth > 3000 && motionDepth[4] > depth / 20) {
    motionDepthAt++;
    memset(motionDepth, 0, sizeof motionDepth);
  } else if (depth > 60000)
    for (int i = 0; i < 5; i++) motionDepth[i] /= 2;
  const MotionCount *c = (const MotionCount *)(n + MOTION_HEAD);
  for (unsigned i = 0; i < s->images; i++, c++) {
    int at = motionFind(s->key[i]);
    if (at < 0) continue;
    MotionPlace *r = &motionPlaces[at];
    if (motionNow != MotionUnknown && at == motionPlace) { // watch over the choice
      float g = c->good[motionKind], b = c->bad[motionKind], still = c->still[motionKind];
      // for example a map or a menu over the whole picture
      if (g + b + still >= 48)
        motionCovered += .1f * ((still > .85f * (g + b + still) && g < .05f * (g + b + still) ? 1 : 0) - motionCovered);
      else motionCovered *= .97f;
      // less movement says nothing
      if (g + b >= 24) {
        if (g < .25f * (g + b)) {
          motionBad++;
          motionGood = 0;
        } else if (g > .4f * (g + b)) {
          motionGood++;
          motionBad = 0;
        }
        if (motionNow == MotionSure && motionBad >= 3) {
          motionNow = MotionDoubt;
          motionTell(r, "in doubt");
        } else if (motionNow == MotionDoubt && motionGood >= 3) {
          motionNow = MotionSure;
          motionTell(r, "sure again");
        } else if (motionNow == MotionDoubt && motionBad >= 600) {
          motionTell(r, "lost");
          motionForget();
          return;
        }
      }
    }
    if (!s->all) continue;
    float sum = 0;
    int k = 0;
    for (int a = 0; a < MOTION_KINDS; a++) {
      for (int b = 0; b < MOTION_KINDS; b++) r->m[a][b] += c->m[a][b];
      r->good[a] += c->good[a];
      r->bad[a] += c->bad[a];
      r->still[a] += c->still[a];
    }
    for (int a = 1; a < MOTION_KINDS; a++) {
      if (c->good[a] >= 8 && c->good[a] > .3f * (c->good[a] + c->bad[a])) r->wins[a]++;
      if (r->good[a] > (k ? r->good[k] : 0)) k = a;
      sum = MAX(sum, r->good[a] + r->bad[a]);
    }
    for (unsigned j = 0; j < s->images; j++) {
      int o = motionFind(s->key[j]);
      if (o >= 0) r->cross[o] += c->cross[j];
    }
    r->best = k;
    r->frames++;
    if (motionNow == MotionUnknown && !i && n[1] >= 24) motionTries++;
    // old evidence fades, but only when new evidence arrives, and not before 12 frames (960 spots each): motionProven
    // wants 8
    if (sum > 12000)
      for (int a = 0; a < MOTION_KINDS; a++) {
        for (int b = 0; b < MOTION_KINDS; b++) r->m[a][b] *= .5f;
        r->good[a] *= .5f;
        r->bad[a] *= .5f;
        r->still[a] *= .5f;
        r->wins[a] /= 2;
      }
  }
  // the comparison of two images fades on both sides at once
  for (int i = 0; i < MOTION_PLACES; i++)
    for (int j = 0; j < i; j++)
      if (motionPlaces[i].cross[j] + motionPlaces[j].cross[i] > 3000) {
        motionPlaces[i].cross[j] *= .5f;
        motionPlaces[j].cross[i] *= .5f;
      }
  if (s->all) motionDecide();
}

// ---- inside the game's step ----
static void motionPlaceOf(uint32_t key, BOOL own) { // a new place gets a free line, or the one not seen for longest
  int free = -1;
  for (int i = 0; i < MOTION_PLACES; i++) {
    if (motionPlaces[i].key == key) {
      motionPlaces[i].seen = smoothCount;
      motionPlaces[i].own = own;
      return;
    }
    if (free < 0 || !motionPlaces[i].key || (motionPlaces[free].key && motionPlaces[i].seen < motionPlaces[free].seen))
      free = i;
  }
  if (motionPlaces[free].key &&
      (smoothCount - motionPlaces[free].seen < 600 || (motionNow != MotionUnknown && free == motionPlace)))
    return;
  for (int i = 0; i < MOTION_PLACES; i++) motionPlaces[i].cross[free] = 0;
  motionPlaces[free] = (MotionPlace){.key = key, .seen = smoothCount, .own = own};
}

// looked for long without success: what does such a step look like here? Once, for every step of one frame
static void motionTellStep(void) {
  static unsigned looked;
  static uint32_t frame;
  if (motionNow != MotionUnknown || (frame ? frame != smoothCount : ++looked < 3000)) return;
  if (!frame) {
    frame = smoothCount + 1;
    int k = 0;
    for (int i = 1; i < MOTION_PLACES; i++)
      if (motionPlaces[i].good[motionPlaces[i].best] > motionPlaces[k].good[motionPlaces[k].best]) k = i;
    if (motionPlaces[k].key) motionTell(&motionPlaces[k], "not found, this comes closest");
    return;
  }
  char t[1800];
  size_t k = 0;
  t[0] = 0;
  for (unsigned i = 0; i < motionUsed && k < sizeof t - 80; i++) {
    id<MTLTexture> x = motionUses[i].image;
    if (object_getClass(x) != motionBuffer && [x respondsToSelector:@selector(parentTexture)])
      k += (size_t)snprintf(t + k, sizeof t - k, " %lux%lu:%lu%s%s", (unsigned long)x.width, (unsigned long)x.height,
                            (unsigned long)x.pixelFormat, motionUses[i].use & 1 ? "r" : "",
                            motionUses[i].use & 2 ? "w" : "");
  }
  note("smooth: a step with %u jobs uses (size, format, r read, w written):%s\n", motionJobs, t);
}

static void motionClose(id<MTLComputeCommandEncoder> e) { // DXMT has written all its jobs of this step
  if (motionJobs < 2 || motionUsed < 4 || motionUsed >= MOTION_USES || !smoothW || motionSteps > 7 ||
      atomic_load(&smoothReady) != 1)
    return;
  motionTellStep();

  // the full-size images, each once
  struct {
    id<MTLTexture> view;
    id base;
    NSUInteger format, use;
  } im[64];

  unsigned n = 0;
  for (unsigned i = 0; i < motionUsed; i++) {
    id<MTLTexture> t = motionUses[i].image;
    if (object_getClass(t) == motionBuffer || ![t respondsToSelector:@selector(parentTexture)] || t.width != smoothW ||
        t.height != smoothH)
      continue;
    id base = t.parentTexture ?: t;
    NSUInteger f = t.pixelFormat;
    unsigned j = 0;
    while (j < n && im[j].base != base) j++;
    if (j < n) {
      im[j].use |= motionUses[i].use;
      if (!motionPair(im[j].format) && !motionDeep(im[j].format) && (motionPair(f) || motionDeep(f))) {
        im[j].view = t;
        im[j].format = f;
      }
      continue;
    }
    if (n == 64) return;
    im[n].view = t;
    im[n].base = base;
    im[n].format = f;
    im[n++].use = motionUses[i].use;
  }
  BOOL colour = NO;
  id<MTLTexture> depth = nil, motion[MOTION_PICKS];
  uint32_t key[MOTION_PICKS];
  BOOL own[MOTION_PICKS];
  unsigned found = 0, deep = 0;
  for (unsigned i = 0; i < n; i++) {
    if (im[i].use & MTLResourceUsageWrite && motionColour(im[i].format)) colour = YES;
    if (im[i].view.textureType != MTLTextureType2D) im[i].format = 0;
  }
  // inputs in likely (0) and in possible formats (1), then what the step wrote itself (2); each in the order the step
  // names them
  for (int c = 0; c < 3; c++) {
    unsigned place = 0;
    for (unsigned i = 0; i < n; i++) {
      NSUInteger f = im[i].format;
      BOOL wrote = (im[i].use & MTLResourceUsageWrite) != 0, history = NO;
      if (!wrote && c < 2 && motionDeep(f) == 2 - c && !depth && deep++ == motionDepthAt) depth = im[i].view;
      if (wrote != (c == 2) || motionPair(f) != (c == 1 ? 1 : 2)) continue;
      if (!wrote)
        for (int j = 0; j < MOTION_WRITTEN && !history; j++)
          history = motionWritten[j].base == im[i].base && motionWritten[j].step == motionSteps &&
                    smoothCount - motionWritten[j].frame < 8;
      // what this step wrote in the last frame is old motion
      if (history || (wrote && im[i].view.usage && !(im[i].view.usage & MTLTextureUsageShaderRead))) continue;
      if (found < MOTION_PICKS && place < 128) {
        motion[found] = im[i].view;
        own[found] = wrote;
        key[found++] = (motionSteps + 1) << 16 | (wrote ? 32768 : 0) | place << 8 | (uint32_t)f;
      }
      place++;
    }
  }
  if (!colour || !found) return;
  for (unsigned i = 0; i < n; i++)
    if (im[i].use & MTLResourceUsageWrite) {
      unsigned j = 0;
      while (j < MOTION_WRITTEN && motionWritten[j].base != im[i].base) j++;
      if (j == MOTION_WRITTEN) j = motionWrittenNext++ % MOTION_WRITTEN;
      motionWritten[j].base = im[i].base;
      motionWritten[j].frame = smoothCount;
      motionWritten[j].step = motionSteps;
    }
  motionSteps++;
  id<MTLTexture> chosen = nil;
  if (motionNow != MotionUnknown)
    for (unsigned i = 0; i < found; i++)
      if (key[i] == motionPlaces[motionPlace].key) {
        chosen = motion[i];
        motionSeen = smoothCount;
        if (!motionFull()) {
          motion[0] = motion[i];
          key[0] = key[i];
          own[0] = own[i];
          found = 1;
        }
      }

  if (!chosen && !motionFull()) return;
  // written by the jobs before ours
  for (unsigned i = 0; i < found; i++)
    if (own[i]) {
      [e memoryBarrierWithScope:MTLBarrierScopeTextures];
      break;
    }
  SmoothFrame *now = motionNow == MotionSure && chosen && depth ? smoothCurrent() : NULL;
  // the motion of this frame, in pixels
  if (now && now->motion.width == (smoothW + 1) / 2 && now->motion.height == (smoothH + 1) / 2) {
    float ux = motionKind < 5   ? smoothW
               : motionKind < 9 ? 1
                                : smoothW * .5f,
          uy = motionKind < 5   ? smoothH
               : motionKind < 9 ? 1
                                : smoothH * .5f;

    struct {
      float x, y;
      uint32_t reversed, pad;
    } a = {(motionKind - 1) & 1 ? -ux : ux, (motionKind - 1) & 2 ? -uy : uy, motionDepth[1] >= motionDepth[2], 0};

    [e setComputePipelineState:smoothKernel[SMOOTH_GATHER]];
    [e setTexture:chosen atIndex:0];
    [e setTexture:depth atIndex:1];
    [e setTexture:now->motion atIndex:2];
    [e setBytes:&a length:sizeof a atIndex:0];
    motionRealThreads(e, @selector(dispatchThreads:threadsPerThreadgroup:),
                      MTLSizeMake(now->motion.width, now->motion.height, 1), MTLSizeMake(8, 8, 1));
    now->moves = YES;
  }

  // sure: every second frame is enough; nothing found for long: look less often
  if (motionNow == MotionSure ? !motionFull() && !motionBad && smoothCount & 1
                              : motionNow == MotionUnknown && motionTries > 3000 && smoothCount & 7)
    return;
  if (motionLooking < 0)
    for (int i = 0; i < MOTION_LOOKS && motionLooking < 0; i++)
      if (!motionLooks[i].taken) {
        motionLooking = i;
        motionLooks[i] = (MotionLook){.taken = YES, .all = motionFull()};
        motionColumns = 0;
      }
  if (motionLooking < 0) return; // the chip is far behind: measure another frame instead
  MotionLook *s = &motionLooks[motionLooking];
  MotionAsk a = {.w = (uint32_t)smoothW,
                 .h = (uint32_t)smoothH,
                 .seed = smoothCount,
                 .first = motionColumns,
                 .deep = !depth ? 2 : motionDepth[1] >= motionDepth[2]};
  found = MIN(found, MOTION_PICKS - motionColumns);
  if (!found) return;
  for (unsigned i = 0; i < MOTION_PICKS; i++) {
    [e setTexture:motion[i < found ? i : 0] atIndex:i];
    if (i < found) {
      motionPlaceOf(key[i], own[i]);
      s->key[motionColumns + i] = key[i];
    }
  }
  a.images = found;
  motionColumns += found;
  s->images = motionColumns;
  [e setTexture:depth ?: motion[0] atIndex:MOTION_PICKS];
  [e setComputePipelineState:smoothKernel[SMOOTH_SPOTS]];
  [e setBytes:&a length:sizeof a atIndex:0];
  [e setBuffer:motionNotes offset:motionLooking * MOTION_NOTES atIndex:1];
  motionRealThreads(e, @selector(dispatchThreads:threadsPerThreadgroup:), MTLSizeMake(MOTION_SPOTS, 1, 1),
                    MTLSizeMake(64, 1, 1));
}

// ---- hooks: a few compares per call, no locks, no memory requests ----
static id motionNewHook(id b, SEL s, MTLDispatchType t) {
  void *from = __builtin_return_address(0);
  id e = motionRealNew(b, s, t);
  if (e && atomic_load_explicit(&motionWatch, memory_order_relaxed) && smoothOurs(from) &&
      [b commandQueue] == smoothGameQueue) {
    motionUsed = motionJobs = 0;
    motionClosed = nil;
    atomic_store_explicit(&motionStep, e, memory_order_relaxed);
  }
  return e;
}

#define MOTION_MINE(e) (e == atomic_load_explicit(&motionStep, memory_order_relaxed))

static void motionUseHook(id e, SEL s, id r, MTLResourceUsage u) {
  if (MOTION_MINE(e) && motionUsed < MOTION_USES) {
    motionUses[motionUsed].image = r;
    motionUses[motionUsed++].use = u;
  }
  motionRealUse(e, s, r, u);
}

static void motionJob(id e) {
  if (MOTION_MINE(e)) motionJobs++;
  else if (e == motionClosed) motionLate++;
}

static void motionGroupsHook(id e, SEL s, MTLSize g, MTLSize t) {
  motionJob(e);
  motionRealGroups(e, s, g, t);
}

static void motionThreadsHook(id e, SEL s, MTLSize g, MTLSize t) {
  motionJob(e);
  motionRealThreads(e, s, g, t);
}

static void motionIndirectHook(id e, SEL s, id b, NSUInteger o, MTLSize t) {
  motionJob(e);
  motionRealIndirect(e, s, b, o, t);
}

static void motionFenceHook(id e, SEL s, id f) {
  if (MOTION_MINE(e)) {
    atomic_store_explicit(&motionStep, nil, memory_order_relaxed);
    @try {
      motionClose(e);
    } @catch (NSException *x) { smoothOops(x); }
    motionClosed = e;
  }
  motionRealFence(e, s, f);
}

static void motionEndHook(id e, SEL s) {
  if (MOTION_MINE(e)) atomic_store_explicit(&motionStep, nil, memory_order_relaxed);
  if (e == motionClosed) motionClosed = nil;
  motionRealEnd(e, s);
}

// ======== 2 WORLD: the picture before the interface is drawn on top ========
// The interface step first draws the whole world into a full-size picture, then boxes and letters with other programs.
// So the world may be complete whenever the program changes, or at the start of a step that goes on with an older
// picture. These places are tried out in the order of the frame, with small copies, until one shows what the final
// picture shows. From then on it is recognised by the program its step begins with. Earlier places are tried again now
// and then: the earliest one that fits is the right one, later ones hold parts of the interface. The copy is made by a
// tile program inside the step; it needs nothing DXMT has set and leaves nothing behind that DXMT does not set again.

// the first program of the step | how many programs have drawn by then | format of the picture
typedef struct {
  id first;
  unsigned drawn;
  MTLPixelFormat format;
} WorldPlace;

typedef id (*WorldNew)(id, SEL, MTLRenderPassDescriptor *);
typedef void (*WorldSet)(id, SEL, id);
static WorldNew worldRealNew;
static WorldSet worldRealSet;
// the drawing step DXMT is writing right now, if the interface may be drawn in it
static _Atomic(id) worldStep;
// all of these: (writer)
// of this step: its picture, the last program, does it go on with an older picture? | where DXMT is now
static id worldTarget, worldProgram;
static BOOL worldLoaded;
static WorldPlace worldHere;
// the right place, first == nil: not known | looks at it that fitted (10 = trusted), looks in a row that did not
static WorldPlace worldHome;
static int worldGood, worldPoor;
// the place being tried out, counted from the motion step | looks in a row that fitted there
static int worldTry = 1, worldTried;
// what this frame's look is about: that place, or -1 = the right one, 0 = nothing can be learned
static int worldAsk = 1;
// in this frame: places so far | which one of them was the right one, 0 = none
static int worldPassed, worldReached;
// in this frame: the picture the world was drawn into | nothing has been drawn on top of it so far
static id worldInto;
static BOOL worldBare;
// the copy to look at, where it was made, all of it (1) or every 32nd pixel (32)
static id<MTLTexture> worldGot;
static WorldPlace worldGotAt;
static uint32_t worldEvery;
static id<MTLTexture> worldSmall, worldSmallRead; // for small copies

static struct {
  int ask;
  WorldPlace place;
} worldLooks[MOTION_LOOKS];

static BOOL worldSame(WorldPlace a, WorldPlace b) { return a.first == b.first && a.drawn == b.drawn; }

static BOOL worldFine(void) { return worldGood >= 10 && (worldReached || worldBare); }

static BOOL worldCopy(id<MTLRenderCommandEncoder> e, id<MTLTexture> to, id<MTLTexture> read, uint32_t every,
                      BOOL look) {
  id<MTLRenderPipelineState> p = smoothDraw(SMOOTH_GRAB, worldHere.format, YES);
  if (!p || to.pixelFormat != worldHere.format) return NO;
  worldRealSet(e, @selector(setRenderPipelineState:), p);
  [e setTileTexture:to atIndex:0];
  [e setTileBytes:&every length:4 atIndex:0];
  [e dispatchThreadsPerTile:MTLSizeMake(1, 1, 1)];
  if (look) {
    worldGot = [read retain];
    worldGotAt = worldHere;
    worldEvery = every;
  }
  return YES;
}

static void worldPlace(id<MTLRenderCommandEncoder> e) { // the world may be complete now
  int at = ++worldPassed;
  BOOL home = !worldReached && worldHome.first && worldSame(worldHere, worldHome),
       look = motionLooking >= 0 && !worldGot && (worldAsk < 0 ? home : worldAsk == at);
  if (home) {
    worldReached = at;
    worldHome.format = worldHere.format;
    SmoothFrame *now = smoothCurrent();
    if (now && now->world.width == smoothW && now->world.height == smoothH &&
        worldCopy(e, now->world, now->worldRead, 1, look)) {
      now->clean = now->worldRead;
      return;
    }
  }
  if (!look) return;
  NSUInteger w = (smoothW + 31) / 32, h = (smoothH + 31) / 32;
  MTLPixelFormat f = worldHere.format;
  if (worldSmall.width != w || worldSmall.height != h || worldSmall.pixelFormat != f) {
    [worldSmall release];
    [worldSmallRead release];
    worldSmall = smoothImage(f, w, h, MTLTextureUsageShaderWrite);
    worldSmallRead =
        smoothPlain(f) == f ? [worldSmall retain] : [worldSmall newTextureViewWithPixelFormat:smoothPlain(f)];
  }
  if (!worldCopy(e, worldSmall, worldSmallRead, 32, YES)) worldAsk = 0; // the program for it is still being made
}

static id worldNewHook(id b, SEL s, MTLRenderPassDescriptor *d) {
  void *from = __builtin_return_address(0);
  id e = worldRealNew(b, s, d);
  // only has the address of an old one
  if (e && e == atomic_load_explicit(&worldStep, memory_order_relaxed))
    atomic_store_explicit(&worldStep, nil, memory_order_relaxed);
  if (!e || !atomic_load_explicit(&motionWatch, memory_order_relaxed) || !smoothOurs(from) ||
      [b commandQueue] != smoothGameQueue)
    return e;
  // the interface comes after the motion step
  atomic_store_explicit(&worldStep, nil, memory_order_relaxed);
  if (motionNow != MotionSure || motionSeen != smoothCount) return e;
  MTLRenderPassColorAttachmentDescriptorArray *c = d.colorAttachments;
  id<MTLTexture> t = c[0].texture;
  MTLPixelFormat f = t.pixelFormat;
  if (!t || t.width != smoothW || t.height != smoothH || !smoothColour(smoothPlain(f)) ||
      t.textureType != MTLTextureType2D)
    return e;
  for (int i = 1; i < 8; i++)
    if (c[i].texture) return e;
  worldTarget = t.parentTexture ?: t;
  worldLoaded = c[0].loadAction == MTLLoadActionLoad;
  worldProgram = nil;
  worldHere = (WorldPlace){nil, 0, f};
  atomic_store_explicit(&worldStep, e, memory_order_relaxed);
  return e;
}

static void worldSetHook(id e, SEL s, id p) { // DXMT sets a program, so it will draw something next
  if (e == atomic_load_explicit(&worldStep, memory_order_relaxed) && p != worldProgram) {
    if (!worldProgram) worldHere.first = p;
    if (worldProgram || worldLoaded) @try {
        worldPlace(e);
      } @catch (NSException *x) { smoothOops(x); }
    worldProgram = p;
    worldHere.drawn++;
    if (worldSame(worldHere, worldHome)) {
      worldBare = YES;
      worldInto = worldTarget;
    } else if (worldInto == worldTarget) worldBare = NO;
  }
  worldRealSet(e, s, p);
}

// One finished look. moved: spots where the final picture has changed since the last frame, same: spots of these where
// the copy shows the final picture
static void worldLearn(int ask, WorldPlace at, uint32_t moved, uint32_t same) {
  static uint32_t sum[2][2];
  BOOL home = ask < 0;
  if (!ask || (home ? at.first && !worldSame(at, worldHome) : ask != worldTry)) return;
  if ((sum[home][0] += moved, sum[home][1] += same, sum[home][0]) < 48) return; // not enough to judge by
  BOOL fits = sum[home][1] > .2f * sum[home][0];
  int part = (int)(100 * sum[home][1] / sum[home][0]);
  sum[home][0] = sum[home][1] = 0;
  // a menu may cover it for long
  if (home) {
    if (fits) {
      worldPoor = 0;
      if (worldGood < 10) worldGood++;
    } else {
      if (++worldPoor >= 3) worldGood = 0;
      if (worldPoor > 600) worldHome = (WorldPlace){0};
    }
    return;
  }
  if (!fits) {
    worldTry++;
    worldTried = 0;
    return;
  }
  if (++worldTried < 10) return;
  note(
      "smooth: the picture before the interface was found (place %d, after %u programs; %d%% of what moves is not covered)\n",
      ask, at.drawn, part);
  worldHome = at;
  worldGood = 10;
  worldPoor = 0;
  worldTry = 1;
  worldTried = 0;
}

static void worldTurn(BOOL looked) { // the end of a frame: what shall the next look be about?
  static unsigned n;
  n += looked;
  if (worldReached ? worldTry >= worldReached : worldTry > worldPassed && worldPassed) {
    worldTry = 1;
    worldTried = 0;
  }
  worldAsk = worldHome.first && (worldReached == 1 || n % (worldGood ? 8 : 2)) ? -1 : worldTry;
  worldPassed = worldReached = 0;
  [worldGot release];
  worldGot = nil;
  worldGotAt = (WorldPlace){0};
  worldInto = nil;
  worldBare = NO;
}

// ======== the end of a frame ========

static void motionRead(void) { // takes in finished measurements, oldest first; never waits
  for (;;) {
    int k = -1;
    for (int i = 0; i < MOTION_LOOKS; i++)
      if (motionLooks[i].b && (k < 0 || motionLooks[i].frame < motionLooks[k].frame)) k = i;
    if (k < 0 || motionLooks[k].b.status < MTLCommandBufferStatusCompleted) return;
    MotionLook *s = &motionLooks[k];
    const uint32_t *n = (const uint32_t *)((const char *)motionCounts.contents + k * MOTION_STRIDE);
    if (s->b.status == MTLCommandBufferStatusCompleted) {
      worldLearn(worldLooks[k].ask, worldLooks[k].place, n[7], n[8]);
      motionLearn(s, n);
    }
    [s->b release];
    s->b = nil;
    s->taken = NO;
  }
}

static void smoothRun(id<MTLComputeCommandEncoder> e, int kernel, NSUInteger w, NSUInteger h, NSUInteger gw,
                      NSUInteger gh) {
  [e setComputePipelineState:smoothKernel[kernel]];
  motionRealThreads(e, @selector(dispatchThreads:threadsPerThreadgroup:), MTLSizeMake(w, h, 1), MTLSizeMake(gw, gh, 1));
}

static void motionMeasure(id<MTLComputeCommandEncoder> e, id<MTLCommandBuffer> b, int k, id<MTLTexture> now,
                          id<MTLTexture> before) {
  MotionLook *s = &motionLooks[k];
  MotionAsk a = {.w = (uint32_t)smoothW,
                 .h = (uint32_t)smoothH,
                 .seed = smoothCount,
                 .images = s->images,
                 .world = worldGot ? worldEvery : 0};
  for (unsigned i = 0; i < s->images; i++) {
    int r = motionFind(s->key[i]);
    a.best[i] = r >= 0 ? (uint32_t)motionPlaces[r].best : 0;
  }
  worldLooks[k].ask = worldPassed && !(worldBare && worldAsk < 0) ? worldAsk : 0;
  worldLooks[k].place = worldGotAt;
  memset((char *)motionCounts.contents + k * MOTION_STRIDE, 0, MOTION_COUNTS * 4);
  [e setTexture:now atIndex:0];
  [e setTexture:before atIndex:1];
  [e setTexture:worldGot ?: now atIndex:2];
  [e setBytes:&a length:sizeof a atIndex:0];
  [e setBuffer:motionNotes offset:k * MOTION_NOTES atIndex:1];
  [e setBuffer:motionCounts offset:k * MOTION_STRIDE atIndex:2];
  smoothRun(e, SMOOTH_MEANING, MOTION_SPOTS, 1, 32, 1);
  s->b = [b retain];
  s->frame = smoothCount;
}

enum { SMOOTH_LOOKS_X = 160, SMOOTH_LOOKS_Y = 90 };

// only when the chip has finished it: nothing fits, so nothing can be invented
static BOOL smoothCut(SmoothFrame *f) {
  return *(const uint32_t *)f->bad.contents > SMOOTH_LOOKS_X * SMOOTH_LOOKS_Y / 2;
}

// where is everything half way between w and f? The encoder must be a concurrent one
static void smoothWay(id<MTLComputeCommandEncoder> e, SmoothFrame *f, SmoothFrame *w) {
  NSUInteger x = f->motion.width, y = f->motion.height;
  *(uint32_t *)f->bad.contents = 0;
  [e setTexture:f->clean atIndex:0];
  [e setTexture:w->clean atIndex:1];
  [e setTexture:f->motion atIndex:2];
  [e setBuffer:f->bad offset:0 atIndex:0];
  smoothRun(e, SMOOTH_COMPARE, SMOOTH_LOOKS_X, SMOOTH_LOOKS_Y, 8, 4);
  [e setBuffer:smoothSplat offset:16 atIndex:0];
  smoothRun(e, SMOOTH_CLEAN, (x * y + 3) / 4, 1, 64, 1);
  [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
  [e setTexture:f->motion atIndex:0];
  [e setTexture:w->motion atIndex:1];
  smoothRun(e, SMOOTH_SPLAT, x, y, 8, 8);
  [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
  [e setTexture:f->way atIndex:2];
  [e setTexture:f->share atIndex:3];
  smoothRun(e, SMOOTH_SETTLE, x, y, 8, 8);
}

// Called for every frame, with the command buffer that shows it. now, before: the last two final pictures, nil if they
// cannot be read. f, w: work out the way between these two, or NULL
static void smoothTurn(id<MTLCommandBuffer> b, id<MTLTexture> now, id<MTLTexture> before, SmoothFrame *f,
                       SmoothFrame *w) {
  smoothGameQueue = b.commandQueue;
  atomic_store_explicit(&worldStep, nil, memory_order_relaxed);
  // a job after our own: we may have disturbed it
  if (motionLate) {
    if (smoothOn) note("smooth: DXMT works differently than expected, no in-between pictures\n");
    smoothOn = NO;
    atomic_store(&motionWatch, NO);
    motionNow = MotionUnknown;
    return;
  }
  atomic_store_explicit(&motionWatch, YES, memory_order_relaxed);
  motionRead();
  int k = motionLooking;
  motionLooking = -1;
  if (now && (now.width != smoothW || now.height != smoothH)) {
    smoothW = now.width;
    smoothH = now.height;
    memset(motionWritten, 0, sizeof motionWritten);
    before = nil;
    if (++motionLines < 60)
      note("smooth: looking for images of %lux%lu\n", (unsigned long)smoothW, (unsigned long)smoothH);
  }
  BOOL look = k >= 0 && now && before && motionLooks[k].images;
  if (k >= 0 && !look) motionLooks[k].taken = NO;
  if (look || f) {
    id<MTLComputeCommandEncoder> e =
        motionRealNew(b, @selector(computeCommandEncoderWithDispatchType:), MTLDispatchTypeConcurrent);
    if (look) motionMeasure(e, b, k, now, before);
    if (f) smoothWay(e, f, w);
    motionRealEnd(e, @selector(endEncoding));
  }
  // the step looks different now: search again
  if (motionNow != MotionUnknown && motionSteps) {
    if (motionSeen == smoothCount) motionMissing = 0;
    else if (++motionMissing > 120) {
      motionTell(&motionPlaces[motionPlace], "gone");
      motionForget();
      motionMissing = 0;
    }
  }
  motionSteps = 0;
  worldTurn(look);
  smoothCount++;
}

// ======== 3 STAND-IN and 5 SCREEN: getting the pictures onto the display ========

#define SCREEN_SLOWEST (1.0 / 24) // no in-between pictures when real frames take longer than this
#define SCREEN_SPARE 0.001        // time kept in hand, so that a slightly late frame does not disturb the rhythm
#define SCREEN_EARLY 0.0007       // a picture is drawn this much before it has to be ready
#define SCREEN_START 12           // so many good frames in a row before it starts
// seconds without any in-between picture before it steps aside until they make sense again
#define SCREEN_REST 5.0
// so often may the window stop giving drawables, or no image be free, each time less than SCREEN_CALM seconds after the
// last, before it steps
#define SCREEN_STALLS 5
// aside for good. Rare ones do not add up: going to another space alone can hold a drawable back for 0.5 to 1.1 s
#define SCREEN_CALM 10

// real drawables for now | stand-ins | real drawables until the game is started again
enum { SCREEN_DIRECT, SCREEN_SMOOTH, SCREEN_GONE };

// ways to leave: show what is on its way first | throw it away | that, and never come back
enum { SCREEN_GENTLY, SCREEN_AT_ONCE, SCREEN_FOR_GOOD };

enum { SCREEN_LINE = 16 };

// before: only if an in-between picture can be drawn | done: when the chip finished it, 0 = not yet
typedef struct {
  SmoothFrame *now, *before;
  uint64_t number;
  double done;
} ScreenEntry;

typedef id (*ScreenNext)(id, SEL);
typedef void (*ScreenPresent)(id, SEL, id);
typedef void (*ScreenPresentTime)(id, SEL, id, CFTimeInterval);
static ScreenNext screenRealNext;
static ScreenPresent screenRealPresent;
static ScreenPresentTime screenRealAfter, screenRealAt;
static semaphore_t screenWake; // tells our thread that there is something to do
// one game thread at a time in here (there is normally only one)
static pthread_mutex_t screenSide = PTHREAD_MUTEX_INITIALIZER;
// held while a picture goes out, and while everything is thrown away
static pthread_mutex_t screenGate = PTHREAD_MUTEX_INITIALIZER;
// these: (lock)
// frames on their way to the display, oldest first
static ScreenEntry screenLine[SCREEN_LINE];
static uint64_t screenHead, screenTail;
static BOOL screenBusy;          // our thread is showing a frame
static uint64_t screenRound = 1; // goes up when everything on its way is thrown away
static const char *screenTrouble;
static BOOL screenForGood;               // set when something failed: step aside
static BOOL screenAsked, screenPrepared; // our thread should make images | they are there
static CAMetalLayer *screenLayer;        // the game's main layer
// how long the last pictures shown had to wait in the window's own queue
static double screenWaited[8];
static unsigned screenWaits;

static _Atomic int screenMode;
// user's switch | game is closing | our thread has stopped | the display really shows our pictures
static _Atomic BOOL screenAllowed = YES, screenQuitting, screenParked, screenSeen = YES;
static _Atomic int screenRate = 120; // fastest refresh of the display the game is on
// when our thread last did something | when the window last changed its size
static _Atomic double screenAlive, screenChanged;
// from sending until the picture is ready, measured: real one, in-between one
static _Atomic double screenTime[2] = {.0012, .0018};

// the same clock as GPUEndTime and presentedTime
static double screenNow(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }

static void screenSleep(double until) {
  static mach_timebase_info_data_t b;
  if (!b.denom) mach_timebase_info(&b);
  if (until > screenNow()) mach_wait_until((uint64_t)(until * 1e9 * b.denom / b.numer));
}

static void screenFail(const char *why, BOOL forGood) {
  os_unfair_lock_lock(&smoothLock);
  if (!screenTrouble || (forGood && !screenForGood)) {
    screenTrouble = why;
    screenForGood = forGood;
  }
  os_unfair_lock_unlock(&smoothLock);
}

typedef struct {
  int count;
  double end;
} ScreenTrouble; // one kind of trouble: how often in a row, when it last ended

static BOOL screenTooOften(ScreenTrouble *w, double began) {
  w->count = began - w->end < SCREEN_CALM ? w->count + 1 : 1;
  w->end = screenNow();
  return w->count >= SCREEN_STALLS;
}

static void screenDropLocked(void) {
  ScreenEntry *f = &screenLine[screenHead++ % SCREEN_LINE];
  smoothGiveLocked(f->now);
  smoothGiveLocked(f->before);
}

static SmoothFrame *smoothCurrent(void) {
  if (!smoothNow && atomic_load(&screenMode) == SCREEN_SMOOTH) smoothNow = smoothTake(SMOOTH_FRAMES - 1);
  return smoothNow;
}

// ---- the stand-in: DXMT only asks it for its texture; Metal never sees it because our presentDrawable: takes it first
@interface PetitStandIn : NSObject <CAMetalDrawable> {
@public
  SmoothFrame *frame;
  id<MTLTexture> picture;
  CAMetalLayer *home;
  uint64_t round, number;
  BOOL used;
}
@end
@implementation PetitStandIn

- (id<MTLTexture>)texture {
  return picture;
}

- (CAMetalLayer *)layer {
  return home;
}

- (NSUInteger)drawableID {
  return number;
}

- (CFTimeInterval)presentedTime {
  return 0;
}

- (void)present {
}

- (void)presentAtTime:(CFTimeInterval)t {
}

- (void)presentAfterMinimumDuration:(CFTimeInterval)t {
}

- (void)presentWithOptions:(id)o {
}

- (void)addPresentedHandler:(MTLDrawablePresentedHandler)h {
}

- (void)dealloc {
  if (!used) smoothGive(frame);
  [picture release];
  [home release];
  [super dealloc];
}

@end

// ---- our own thread ----
static struct {
  long real, middle, late, skipped, dropped, cuts;
  double since;
} screenCount;

// when the last real picture was due | when the chip finished it | when the last picture went out
static double screenClock, screenDone, screenLast;
static double screenStep; // smoothed time between real frames
static uint64_t screenLastNumber;
static int screenPlain; // real frames in a row without an in-between picture

// the display's refresh rate: AppKit wants this on the main thread; nobody waits for it
static void screenAskRate(CAMetalLayer *layer) {
  [layer retain];
  dispatch_async(dispatch_get_main_queue(), ^{
    @autoreleasepool {
      id view = layer.delegate, screen = nil;
      if ([view respondsToSelector:@selector(window)])
        screen = [[view performSelector:@selector(window)] performSelector:@selector(screen)];
      if (!screen) screen = [NSClassFromString(@"NSScreen") performSelector:@selector(mainScreen)];
      if ([screen respondsToSelector:@selector(maximumFramesPerSecond)]) {
        long n = (long)((NSInteger (*)(id, SEL))objc_msgSend)(screen, @selector(maximumFramesPerSecond));
        if (n >= 24 && n <= 1000) atomic_store(&screenRate, (int)n);
      }
      [layer release];
    }
  });
}

// Makes the images before they are needed, and touches the drawn ones once so that the first real use is not slow.
static void screenPrepare(void) {
  os_unfair_lock_lock(&smoothLock);
  SmoothSize s = smoothWant;
  BOOL todo = screenAsked && !screenPrepared && !screenTrouble;
  os_unfair_lock_unlock(&smoothLock);
  if (!todo) return;
  SmoothFrame *made[4];
  int n = 0;
  while (n < 4 && (made[n] = smoothTake(4))) n++;
  id<MTLCommandBuffer> b = [smoothQueue commandBuffer];
  for (int k = 0; k < n; k++) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = made[k]->real;
    d.colorAttachments[0].loadAction = MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    [[b renderCommandEncoderWithDescriptor:d] endEncoding];
  }
  [b commit];
  [b waitUntilCompleted];
  BOOL good = n == 4 && b.status == MTLCommandBufferStatusCompleted;
  for (int k = 0; k < n; k++) smoothGive(made[k]);
  if (!good) {
    screenFail("the images could not be made", YES);
    return;
  }
  os_unfair_lock_lock(&smoothLock);
  if (smoothSame(s, smoothWant)) screenPrepared = YES;
  os_unfair_lock_unlock(&smoothLock);
}

static id<MTLTexture> screenPicture; // (screenSide) the last final picture, ours or a real drawable's
static void screenForget(void);

// Not needed for ten seconds (window closed or minimised, or no motion data): give the memory back. It all starts again
// when it makes sense.
// NO: the game's thread is asking for a stand-in or handing one in right now. It would suddenly find no images and
// switch us off for good: try again later
static BOOL screenIdle(void) {
  if (pthread_mutex_trylock(&screenSide)) return NO;
  screenForget();
  [screenPicture release];
  screenPicture = nil;
  os_unfair_lock_lock(&smoothLock);
  smoothSizeLocked((SmoothSize){0});
  screenPrepared = screenAsked = NO;
  CAMetalLayer *l = screenLayer;
  screenLayer = nil;
  os_unfair_lock_unlock(&smoothLock);
  pthread_mutex_unlock(&screenSide);
  if (l) dispatch_async(dispatch_get_main_queue(), ^{ [l release]; });
  return YES;
}

// before == NULL: the real picture
static void screenDraw(id<MTLRenderCommandEncoder> e, SmoothFrame *f, SmoothFrame *before) {
  id<MTLTexture> t[] = {
      f->real,   before ? before->real : nil,  f->clean, before ? before->clean : nil, f->way, f->share,
      f->motion, before ? before->motion : nil};
  [e setFragmentTextures:t withRange:NSMakeRange(0, before ? 8 : 1)];
  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

// Draws one picture into a real drawable and shows it at the given moment. The drawable is taken as late as possible.
static BOOL screenPut(CAMetalLayer *layer, SmoothFrame *f, SmoothFrame *before, uint64_t round, uint64_t number,
                      double due) {
  if (!layer) return NO; // the window has just been given up, see screenIdle
  BOOL middle = before != NULL;
  screenSleep(due - screenTime[middle] - SCREEN_EARLY);
  // the window has changed since
  id<MTLTexture> from = f->real;
  CGSize size = layer.drawableSize;
  if (size.width != from.width || size.height != from.height) return NO;
  double t = screenNow();
  atomic_store(&screenAlive, t);
  id<CAMetalDrawable> d = screenRealNext(layer, @selector(nextDrawable));
  // Real drawables would not come to DXMT either, and it cannot live without: the game keeps its stand-ins until one
  // arrives.
  if (!d || screenNow() - t > .5) {
    // the first one of a new size can take macOS a second, with or without us (seen while the screen was locked)
    static ScreenTrouble stalls;
    BOOL normal = t - atomic_load(&screenChanged) < 3;
    if (!normal) note("smooth: no drawable for %.1f s\n", screenNow() - t);
    while (!d && layer == screenLayer && !atomic_load(&screenQuitting)) {
      usleep(20000);
      atomic_store(&screenAlive, screenNow());
      d = screenRealNext(layer, @selector(nextDrawable));
    }
    if (d && !normal) screenFail("the window gave no drawable", screenTooOften(&stalls, t));
    return NO;
  }
  id<MTLTexture> to = d.texture;
  id<MTLRenderPipelineState> p = smoothDraw(middle ? SMOOTH_MIDDLE : SMOOTH_COPY, to.pixelFormat, NO);
  // the window has just changed: not shown
  if (!to || !p || to.width != from.width || to.height != from.height || to.pixelFormat != from.pixelFormat) return NO;
  id<MTLCommandBuffer> b = [smoothQueue commandBuffer];
  MTLRenderPassDescriptor *a = [MTLRenderPassDescriptor renderPassDescriptor];
  a.colorAttachments[0].texture = to;
  a.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  a.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:a];
  if (!e) {
    screenFail("a picture could not be drawn", YES);
    return NO;
  }
  [e setRenderPipelineState:p];
  screenDraw(e, f, before);
  [e endEncoding];
  // until it is drawn
  os_unfair_lock_lock(&smoothLock);
  f->users++;
  if (before) before->users++;
  os_unfair_lock_unlock(&smoothLock);
  double sent = screenNow();
  [b addCompletedHandler:^(id<MTLCommandBuffer> c) {
    os_unfair_lock_lock(&smoothLock);
    smoothGiveLocked(f);
    smoothGiveLocked(before);
    os_unfair_lock_unlock(&smoothLock);
    if (c.status == MTLCommandBufferStatusError) {
      screenFail("the graphics chip reported an error while drawing", YES);
      return;
    }
    double x = c.GPUEndTime - sent, old = screenTime[middle];
    if (x > 0 && x < .02) screenTime[middle] = fmin(.004, fmax(.0003, old + (x > old ? .3 : .03) * (x - old)));
  }];
  // macOS tells when the picture was really shown, 0 = not at all (hidden window, locked screen)
  [d addPresentedHandler:^(id<MTLDrawable> z) {
    static _Atomic int unseen;
    static _Atomic BOOL told;
    double shown = z.presentedTime;
    if (shown > 0) {
      atomic_store(&told, YES);
      atomic_store(&unseen, 0);
      atomic_store(&screenSeen, YES);
      os_unfair_lock_lock(&smoothLock);
      screenWaited[screenWaits++ % 8] = shown - due;
      os_unfair_lock_unlock(&smoothLock);
    }
    // only believed when a time has ever been told
    else if (atomic_load(&told) && atomic_fetch_add(&unseen, 1) > 30)
      atomic_store(&screenSeen, NO);
  }];
  SMOOTH_TESTED(d, number, middle, due);
  [b commit];
  [b waitUntilScheduled];
  screenSleep(due);
  pthread_mutex_lock(&screenGate); // from here to the unlock the game's thread cannot switch to real drawables
  // after an error the drawable still holds an old picture
  BOOL go = screenRound == round && !atomic_load(&screenQuitting) && b.status != MTLCommandBufferStatusError;
  if (go) [d present];
  pthread_mutex_unlock(&screenGate);
  if (go) screenLast = screenNow();
  return go;
}

// Pictures that once queued up in the window stay late for good when the display is at its fastest (60 real frames on
// 120 Hz), and now and then without any visible reason. Leaving out one in-between picture lets all later ones catch
// up. When that changes nothing, the wait is this window's normal one, and it is tried less and less often.
static BOOL screenCatchUp(double refresh) {
  static double before, normal, next, pause = 1;
  double now = screenNow(), least = 1;
  os_unfair_lock_lock(&smoothLock);
  unsigned n = screenWaits;
  for (int k = 0; k < 8; k++) least = fmin(least, screenWaited[k]);
  os_unfair_lock_unlock(&smoothLock);
  // the first ones may still be from before; and a display with time to spare normally catches up by itself
  if (n < 12 || (screenStep > 2.2 * refresh && least < 1.5 * refresh)) return NO;
  if (before > 0) {
    if (least > before - .25 * refresh) {
      normal = least;
      next = now + pause;
      pause = fmin(60, 2 * pause);
    } else {
      normal = 0;
      pause = 1;
    }
    before = 0;
  }
  if (least < normal) normal = least;
  if (least < .3 * refresh || (now < next && least < normal + .7 * refresh)) return NO;
  before = least;
  os_unfair_lock_lock(&smoothLock);
  screenWaits = 0;
  os_unfair_lock_unlock(&smoothLock);
  screenCount.skipped++;
  return YES;
}

static void screenShow(CAMetalLayer *layer, ScreenEntry *f, uint64_t round) {
  double gap = f->done - screenDone, fastest = .99 / atomic_load(&screenRate);
  screenDone = f->done;
  SmoothFrame *before = f->before;
  if (before && smoothCut(f->now)) {
    before = NULL;
    screenCount.cuts++;
  }
  BOOL fresh = !screenClock || f->number != screenLastNumber + 1 || gap <= 0 || gap > fmin(.1, 2.2 * screenStep);
  screenLastNumber = f->number;
  if (!fresh) screenStep += .15 * (fmin(fmax(gap, .6 * screenStep), 1.6 * screenStep) - screenStep);
  if (f->before && !fresh) screenPlain = 0;
  else if (screenPlain < 100) screenPlain++;
  // The best moment for the real picture: half a frame after it is finished while there are in-between ones, at once
  // when there are none.
  double soonest = screenNow(),
         due = f->done + fmax(screenTime[0], screenTime[1]) + (screenPlain < 3 ? screenStep / 2 + SCREEN_SPARE : 0);
  if (fresh) due = soonest + screenTime[0]; // first frame, or after a pause: show it at once and start a new rhythm
  // follow the smoothed clock, correct half of the difference each time
  else {
    double rhythm = screenClock + screenStep;
    due = rhythm + .5 * (due - rhythm);
  }
  if (before && !fresh && !screenCatchUp(fastest)) {
    double at = (screenClock + due) / 2, can = soonest + screenTime[1];
    if (at < can) {
      if (can - at > .0005) screenCount.late++;
      at = can;
    }
    at = fmax(at, screenLast + fastest);
    if (screenPut(layer, f->now, before, round, f->number, at)) screenCount.middle++;
    due = fmax(due, at + fastest);
  }
  due = fmax(fmax(due, screenNow() + screenTime[0]), screenLast + fastest);
  if (screenPut(layer, f->now, NULL, round, f->number, due)) screenCount.real++;
  screenClock = due;
}

static void *screenThread(void *unused) {
  pthread_setname_np("petit-smooth");
  mach_timebase_info_data_t tb;
  mach_timebase_info(&tb);
  double ms = 1e6 * tb.denom / tb.numer;
  // real-time: its waits end on time even when macOS stretches everybody else's
  thread_time_constraint_policy_data_t p = {0, 1 * ms, 4 * ms, 1};
  thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p,
                    THREAD_TIME_CONSTRAINT_POLICY_COUNT);
  double look = 0, used = 0;
  while (!atomic_load(&screenQuitting)) @autoreleasepool {
      ScreenEntry f = {0};
      @try {
        double t = screenNow();
        atomic_store(&screenAlive, t);
        os_unfair_lock_lock(&smoothLock);
        uint64_t round = screenRound, newest = screenTail;
        CAMetalLayer *layer = [[screenLayer retain] autorelease];
        // the newest finished frame counts:
        while (newest > screenHead && !screenLine[(newest - 1) % SCREEN_LINE].done) newest--;
        // older ones that nobody has shown yet are dropped
        while (screenHead + 1 < newest) {
          screenDropLocked();
          screenCount.dropped++;
        }
        if (screenHead < newest) {
          if (screenTrouble) screenDropLocked();
          else f = screenLine[screenHead++ % SCREEN_LINE];
        }
        screenBusy = f.now != NULL;
        os_unfair_lock_unlock(&smoothLock);
        if (f.now) {
          used = t;
          if (!screenCount.since) screenCount.since = t;
          screenShow(layer, &f, round);
        } else {
          screenPrepare();
          if (used && t - used > 10 && screenIdle()) used = 0;
          mach_timespec_t w = {0, 500000000};
          semaphore_timedwait(screenWake, w);
        }
        t = screenNow();
        double s = t - screenCount.since;
        if (t - look > 1) {
          look = t;
          atomic_store(&screenAllowed, featureOn("smooth"));
          if (layer) screenAskRate(layer);
        }
        if (s > 60 && screenCount.real) {
          note(
              "smooth: per second %.1f real and %.1f in-between pictures (%ld late, %ld left out, %ld cuts), %ld real ones dropped, a real frame every %.1f ms, drawing %.2f and %.2f ms\n",
              screenCount.real / s, screenCount.middle / s, screenCount.late, screenCount.skipped, screenCount.cuts,
              screenCount.dropped, screenStep * 1e3, screenTime[1] * 1e3, screenTime[0] * 1e3);
          memset(&screenCount, 0, sizeof screenCount);
        }
      } @catch (NSException *e) { smoothOops(e); }
      os_unfair_lock_lock(&smoothLock);
      smoothGiveLocked(f.now);
      smoothGiveLocked(f.before);
      screenBusy = NO;
      os_unfair_lock_unlock(&smoothLock);
    }
  atomic_store(&screenParked, YES);
  for (;;) pause();
}

// ---- the game's side: everything below runs on the writer's thread, with screenSide held ----
// the last frame that went into a stand-in
static SmoothFrame *screenBefore;
static uint64_t screenBeforeNumber;
static id screenBeforeQueue;
static double screenLastAsk, screenLastPresent, screenPace, screenLimit, screenLastMiddle;
static int screenGood;
static uint64_t screenNumber;
static BOOL screenSpeedFine;

static void screenForget(void) {
  smoothGive(screenBefore);
  screenBefore = NULL;
  [screenBeforeQueue release];
  screenBeforeQueue = nil;
}

// nobody needs motion data for now
static void screenWatchNot(void) {
  atomic_store(&motionWatch, NO);
  atomic_store(&worldStep, nil);
}

// Back to real drawables. Our thread shows nothing more once this returns, so everything that comes next is newer than
// what it has shown.
static void screenLeave(const char *why, int how) {
  BOOL was = atomic_load(&screenMode) == SCREEN_SMOOTH, held = NO;
  // the chip is already busy with this frame, so nothing is lost by waiting for the last ones to be shown
  if (was && how == SCREEN_GENTLY)
    for (int k = 0; k < 150; k++) {
      os_unfair_lock_lock(&smoothLock);
      BOOL empty = screenHead == screenTail && !screenBusy;
      os_unfair_lock_unlock(&smoothLock);
      if (empty) break;
      usleep(1000);
    }
  for (int k = 0; k < 100 && !(held = pthread_mutex_trylock(&screenGate) == 0); k++) usleep(200);
  os_unfair_lock_lock(&smoothLock);
  screenRound++;
  while (screenHead < screenTail) screenDropLocked();
  if (how == SCREEN_FOR_GOOD) {
    screenPrepared = screenAsked = NO;
    smoothSizeLocked((SmoothSize){0});
  }
  os_unfair_lock_unlock(&smoothLock);
  if (held) pthread_mutex_unlock(&screenGate);
  screenForget();
  smoothDropNow();
  screenGood = 0;
  atomic_store(&screenMode, how == SCREEN_FOR_GOOD ? SCREEN_GONE : SCREEN_DIRECT);
  if (how == SCREEN_FOR_GOOD) {
    [screenPicture release];
    screenPicture = nil;
    [smoothSplat release];
    smoothSplat = nil;
    screenWatchNot();
  }
  if (was || how == SCREEN_FOR_GOOD)
    note("smooth: %s, %s\n", why,
         how == SCREEN_FOR_GOOD ? "off until the game is started again" : "real frames only for now");
}

// Only the game's main window: the largest layer. Another one takes over when it is larger or the old one is no longer
// used.
static BOOL screenAdopt(CAMetalLayer *layer, NSUInteger w, NSUInteger h, double now) {
  if (w * h < 1280 * 720 || (screenLayer && w * h <= smoothWant.w * smoothWant.h && now - screenLastAsk < 1)) return NO;
  screenLeave(screenLayer ? "another window took over" : "back after a break", SCREEN_AT_ONCE);
  os_unfair_lock_lock(&smoothLock);
  CAMetalLayer *old = screenLayer;
  screenLayer = [layer retain];
  os_unfair_lock_unlock(&smoothLock);
  if (old) dispatch_async(dispatch_get_main_queue(), ^{ [old release]; });
  screenPace = 0;
  return YES;
}

// work space for the way; a few numbers more in front and behind, because several are read or cleaned at once
static BOOL screenRoom(void) {
  NSUInteger n = (((smoothWant.w + 1) / 2) * ((smoothWant.h + 1) / 2) + 12) * 4;
  if (smoothSplat.length != n) {
    [smoothSplat release];
    smoothSplat = [smoothGpu newBufferWithLength:n options:MTLResourceStorageModePrivate];
  }
  return smoothSplat != nil;
}

// A stand-in for this frame, or nil when DXMT should get a real drawable.
static PetitStandIn *screenStandIn(CAMetalLayer *layer) {
  CGSize size = layer.drawableSize;
  SmoothSize s = {size.width, size.height, layer.pixelFormat, worldHome.format};
  double now = screenNow();
  if (layer != screenLayer && !screenAdopt(layer, s.w, s.h, now)) return nil;
  screenLastAsk = now;
  BOOL smooth = atomic_load(&screenMode) == SCREEN_SMOOTH,
       fits = s.w >= 256 && s.h >= 256 && s.w <= 16384 && s.h <= 16384 && smoothColour(s.real);
  if (smooth) s.world = smoothWant.world;
  os_unfair_lock_lock(&smoothLock);
  const char *trouble = screenTrouble;
  BOOL forGood = screenForGood, prepared = screenPrepared, same = smoothSame(s, smoothWant);
  if (!forGood) screenTrouble = NULL;
  os_unfair_lock_unlock(&smoothLock);
  // our thread gives a sign of life about once a second or more;
  static double silent;
  if (now - atomic_load(&screenAlive) < 3) silent = 0;
  else if (!silent) silent = now;
  // seen twice, because the whole game may just have been halted
  if (!trouble && silent && now - silent > .5) {
    trouble = "our thread is stuck";
    forGood = YES;
  }
  if (atomic_load(&smoothReady) < 0 || !smoothOn) {
    trouble = "something is missing";
    forGood = YES;
  }
  if (trouble) {
    screenLeave(trouble, forGood ? SCREEN_FOR_GOOD : SCREEN_AT_ONCE);
    return nil;
  }
  // go on with images of the new size, so the game does not even notice
  if (!same) {
    BOOL stay = smooth && fits && s.real == smoothWant.real;
    if (smooth && !stay) screenLeave("the window changed its size or colours", SCREEN_AT_ONCE);
    if (stay) {
      screenForget();
      smoothDropNow();
      screenLastMiddle = now;
      note("smooth: new size %lux%lu\n", (unsigned long)s.w, (unsigned long)s.h);
    }
    os_unfair_lock_lock(&smoothLock);
    smoothSizeLocked(s);
    if (!stay) screenPrepared = screenAsked = NO;
    os_unfair_lock_unlock(&smoothLock);
    atomic_store(&screenChanged, now);
    if (!stay) return nil;
    if (!screenRoom()) {
      screenLeave("no memory", SCREEN_FOR_GOOD);
      return nil;
    }
  }
  if (!atomic_load(&screenAllowed)) {
    if (smooth) screenLeave("switched off", SCREEN_GENTLY);
    screenWatchNot();
    return nil;
  }
  if (smooth && now - screenLastMiddle > SCREEN_REST) {
    screenLeave("no in-between pictures for a while", SCREEN_GENTLY);
    return nil;
  }
  if (!smooth) {
    if (!fits || !s.world || screenGood < SCREEN_START) return nil;
    BOOL programs = smoothDraw(SMOOTH_COPY, s.real, YES) != nil;
    programs &= smoothDraw(SMOOTH_MIDDLE, s.real, YES) != nil;
    if (!programs) return nil;
    if (!prepared) {
      os_unfair_lock_lock(&smoothLock);
      screenAsked = YES;
      os_unfair_lock_unlock(&smoothLock);
      semaphore_signal(screenWake);
      return nil;
    }
    if (!screenRoom()) {
      screenLeave("no memory", SCREEN_FOR_GOOD);
      return nil;
    }
    screenStep = screenPace;
    screenClock = 0;
    screenPlain = 0;
    screenLastMiddle = now;
    atomic_store(&screenSeen, YES);
    atomic_store(&screenMode, SCREEN_SMOOTH);
    note("smooth: on at %lux%lu, a real frame every %.1f ms, display up to %d per second\n", (unsigned long)s.w,
         (unsigned long)s.h, screenPace * 1e3, atomic_load(&screenRate));
  }
  // DXMT's frame limit, which waiting for drawables used to keep. In pieces, because macOS may stretch a wait by a
  // quarter.
  static double given;
  for (double left; screenLimit > 0 && (left = fmin(screenLimit, given + screenLimit - screenNow())) > 0;)
    if (left > .0001) screenSleep(screenNow() + left * .75);
  // all busy only when the display takes no pictures: give up the oldest finished one
  SmoothFrame *f = NULL;
  for (int k = 0; !(f = smoothCurrent()); k++) {
    os_unfair_lock_lock(&smoothLock);
    BOOL drop = screenHead < screenTail && screenLine[screenHead % SCREEN_LINE].done;
    if (drop) screenDropLocked();
    os_unfair_lock_unlock(&smoothLock);
    // one very long frame while the game is five or more ahead
    if (!drop && k > 100) {
      static ScreenTrouble often;
      screenLeave("no image was free", screenTooOften(&often, now) ? SCREEN_FOR_GOOD : SCREEN_AT_ONCE);
      return nil;
    }
    if (!drop) usleep(1000);
  }
  given = screenNow();
  smoothNow = NULL; // from here on it belongs to the stand-in
  PetitStandIn *x = [[PetitStandIn alloc] init];
  x->frame = f;
  x->picture = [f->real retain];
  x->home = [layer retain];
  x->round = screenRound;
  x->number = ++screenNumber;
  return [x autorelease];
}

// Does DXMT ask? Petit Mac's Wine gives the window a layer class of its own (WineMetalLayer) whose nextDrawable tells
// Wine about the new picture and then calls Apple's, so the call can also come from the library which holds the code of
// that class.
static BOOL screenDxmtAsks(CAMetalLayer *layer, void *caller) {
  static Class known;
  static uintptr_t from, to;
  if (smoothOurs(caller)) return YES;
  Class c = object_getClass(layer);
  if (c != known) {
    IMP apple = class_getMethodImplementation(NSClassFromString(@"CAMetalLayer"), @selector(nextDrawable)),
        own = class_getMethodImplementation(c, @selector(nextDrawable));
    Dl_info i;
    unsigned long size = 0;
    from = to = 0;
    known = c;
    if (own != apple && dladdr((void *)own, &i)) {
      from = (uintptr_t)getsegmentdata((const struct mach_header_64 *)i.dli_fbase, "__TEXT", &size);
      to = from + size;
    }
  }
  return (uintptr_t)caller >= from && (uintptr_t)caller < to;
}

static id screenNextHook(CAMetalLayer *layer, SEL s) {
  void *caller = __builtin_return_address(0);
  if (atomic_load(&screenMode) == SCREEN_GONE) return screenRealNext(layer, s);
  // other windows never wait for the main one
  if (layer == screenLayer) pthread_mutex_lock(&screenSide);
  else if (pthread_mutex_trylock(&screenSide)) return screenRealNext(layer, s);
  id x = nil;
  @try {
    if (screenDxmtAsks(layer, caller)) x = screenStandIn(layer);
  } @catch (NSException *e) {
    smoothOops(e);
    screenLeave("an unexpected exception", SCREEN_FOR_GOOD);
  }
  pthread_mutex_unlock(&screenSide);
  return x ?: screenRealNext(layer, s);
}

// Do in-between pictures make sense at the speed the game runs at? Not below 24 real frames per second, and not when
// the display cannot show twice as many.
static BOOL screenSpeed(double now) {
  static double last[5];
  static unsigned n;
  double gap = now - screenLastPresent, room = 1.0 / atomic_load(&screenRate), s[5];
  screenLastPresent = now;
  // a pause
  if (gap > .25) {
    screenPace = 0;
    return NO;
  }
  if (screenPace == 0) {
    screenPace = gap;
    for (int k = 0; k < 5; k++) last[k] = gap;
  }
  last[n++ % 5] = gap;
  memcpy(s, last, sizeof s);
  for (int i = 1; i < 5; i++)
    for (int k = i; k && s[k] < s[k - 1]; k--) {
      double x = s[k];
      s[k] = s[k - 1];
      s[k - 1] = x;
    }
  screenPace += .2 * (s[2] - screenPace); // the middle one of the last five: a single hiccup does not count
  // A game that can reach 60 real frames keeps them: with us a frame takes about 1.2 ms longer (measured: 60 became
  // 56), so leave at 55 per second and come back only below 52
  screenSpeedFine = screenSpeedFine ? screenPace > fmax(1.94 * room, 1 / 55.0) && screenPace < SCREEN_SLOWEST
                                    : screenPace > fmax(1.98 * room, 1 / 52.0) && screenPace < .94 * SCREEN_SLOWEST;
  return screenSpeedFine && gap < 3 * screenPace;
}

static void screenTurn(id<MTLCommandBuffer> b, id<MTLTexture> now, SmoothFrame *f, SmoothFrame *w) {
  id<MTLTexture> was = screenPicture;
  if (now.framebufferOnly) now = nil;
  smoothTurn(b, now,
             was.width == now.width && was.height == now.height && was.pixelFormat == now.pixelFormat ? was : nil, f,
             w);
  [now retain];
  [was release];
  screenPicture = now;
}

// A stand-in that comes back after everything on its way was thrown away: copy it into a real drawable right here.
static void screenInline(id<MTLCommandBuffer> b, PetitStandIn *x, double after) {
  id<CAMetalDrawable> d = screenRealNext(x->home, @selector(nextDrawable));
  id<MTLTexture> to = d.texture, from = x->picture;
  if (!to || to.framebufferOnly || to.width != from.width || to.height != from.height ||
      to.pixelFormat != from.pixelFormat)
    return;
  id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
  [e copyFromTexture:from toTexture:to];
  [e endEncoding];
  if (after > 0) screenRealAfter(b, @selector(presentDrawable:afterMinimumDuration:), d, after);
  else screenRealPresent(b, @selector(presentDrawable:), d);
}

static void screenFinished(uint64_t round, uint64_t number, id<MTLCommandBuffer> b) { // on one of Metal's threads
  double end = b.GPUEndTime;
  if (b.status == MTLCommandBufferStatusError) {
    note("smooth: %s\n", b.error.localizedDescription.UTF8String);
    screenFail("the graphics chip reported an error", YES);
  }
  os_unfair_lock_lock(&smoothLock);
  if (round == screenRound)
    for (uint64_t k = screenHead; k < screenTail; k++)
      if (screenLine[k % SCREEN_LINE].number == number) screenLine[k % SCREEN_LINE].done = end > 0 ? end : screenNow();
  os_unfair_lock_unlock(&smoothLock);
  semaphore_signal(screenWake);
}

static void screenTake(id<MTLCommandBuffer> b, PetitStandIn *x, double after) { // a stand-in is presented
  if (x->used) return;
  double now = screenNow();
  BOOL speed = screenSpeed(now);
  screenLimit = after;
  SmoothFrame *f = x->frame, *w = screenBefore;
  id q = b.commandQueue;
  if (x->round != screenRound || atomic_load(&screenMode) != SCREEN_SMOOTH) {
    screenTurn(b, x->picture, NULL, NULL);
    screenInline(b, x, after);
    return;
  }
  if (!f->clean && worldBare) f->clean = f->real; // the world was drawn, but no interface on top of it
  BOOL seen = atomic_load(&screenSeen), middle = motionFine() && worldFine() && speed && seen && w &&
                                                 screenBeforeNumber + 1 == x->number && screenBeforeQueue == q &&
                                                 f->moves && w->moves && f->clean && w->clean;
  screenTurn(b, f->real, middle ? f : NULL, w);
  if (!smoothOn) middle = NO;
  if (middle || !seen) screenLastMiddle = now;
  // one for the line, one for "before"
  os_unfair_lock_lock(&smoothLock);
  f->users++;
  if (middle) w->users++;
  x->used = YES;
  screenLine[screenTail++ % SCREEN_LINE] = (ScreenEntry){f, middle ? w : NULL, x->number, 0};
  os_unfair_lock_unlock(&smoothLock);
  [q retain];
  screenForget();
  screenBefore = f;
  screenBeforeNumber = x->number;
  screenBeforeQueue = q;
  uint64_t round = x->round, number = x->number;
  [b addCompletedHandler:^(id<MTLCommandBuffer> c) { screenFinished(round, number, c); }];
}

static void screenTakeSafely(id b, PetitStandIn *x, double after) {
  pthread_mutex_lock(&screenSide);
  @try {
    screenTake(b, x, after);
  } @catch (NSException *e) { smoothOops(e); }
  pthread_mutex_unlock(&screenSide);
}

// Real drawables go straight on. Only the motion data and the speed are looked at, to see when stand-ins make sense.
static void screenWatch(id b, id d, double after) {
  if (atomic_load(&screenMode) != SCREEN_DIRECT || !atomic_load(&screenAllowed) || [d layer] != screenLayer ||
      pthread_mutex_trylock(&screenSide))
    return;
  @try {
    BOOL good = screenSpeed(screenNow()) && motionFine() && worldFine();
    screenTurn(b, [(id<CAMetalDrawable>)d texture], NULL, NULL);
    screenLimit = after;
    screenGood = good ? screenGood + 1 : 0;
  } @catch (NSException *e) { smoothOops(e); }
  pthread_mutex_unlock(&screenSide);
}

static BOOL screenIsStandIn(id d) { return d && object_getClass(d) == PetitStandIn.class; }

static void screenPresentHook(id b, SEL s, id d) {
  if (screenIsStandIn(d)) {
    screenTakeSafely(b, d, 0);
    return;
  }
  if (smoothOurs(__builtin_return_address(0))) screenWatch(b, d, 0);
  screenRealPresent(b, s, d);
}

static void screenAfterHook(id b, SEL s, id d, CFTimeInterval after) {
  if (screenIsStandIn(d)) {
    screenTakeSafely(b, d, after);
    return;
  }
  if (smoothOurs(__builtin_return_address(0))) screenWatch(b, d, after);
  screenRealAfter(b, s, d, after);
}

static void screenAtHook(id b, SEL s, id d, CFTimeInterval at) {
  if (screenIsStandIn(d)) screenTakeSafely(b, d, 0);
  else screenRealAt(b, s, d, at);
}

// ======== start ========

static void screenQuit(void) {
  atomic_store(&screenQuitting, YES);
  semaphore_signal(screenWake);
  for (int k = 0; k < 40 && !atomic_load(&screenParked); k++) usleep(1000);
}

static void smoothStart(void) { // when DXMT is loaded
  if (!isGame() || !featureOn("smooth")) return;
  Dl_info me;
  unsigned long size = 0;
  if (!dladdr((void *)smoothStart, &me)) return;
  smoothSelf = (uintptr_t)getsegmentdata((const struct mach_header_64 *)me.dli_fbase, "__TEXT", &size);
  smoothSelfEnd = smoothSelf + size;
  smoothOn = smoothSelf != 0;
}

static void smoothDevice(id<MTLDevice> d) {
  @autoreleasepool { // at the first image DXMT makes
    if (!smoothOn || smoothGpu || !chipHas(d, 7)) return;
    if (chipMemory() < 12) { // it takes 1 GB, which the game itself needs on a Mac with 8
      note("smooth: needs a Mac with at least 16 GB of memory, is off\n");
      smoothOn = NO;
      return;
    }
    smoothGpu = [d retain];
    smoothQueue = [d newCommandQueueWithMaxCommandBufferCount:16];
    smoothQueue.label = @"petit smooth";
    motionNotes = [d newBufferWithLength:MOTION_NOTES * MOTION_LOOKS options:MTLResourceStorageModeShared];
    motionCounts = [d newBufferWithLength:MOTION_STRIDE * MOTION_LOOKS options:MTLResourceStorageModeShared];
    motionBuffer = object_getClass(motionCounts);
    id<MTLTexture> t = smoothImage(MTLPixelFormatRGBA8Unorm, 16, 16, MTLTextureUsageRenderTarget);
    MTLRenderPassDescriptor *a = [MTLRenderPassDescriptor renderPassDescriptor];
    a.colorAttachments[0].texture = t;
    a.colorAttachments[0].loadAction = MTLLoadActionClear;
    // never sent to the chip, only asked for their classes
    id<MTLCommandBuffer> b = [smoothQueue commandBuffer];
    id c = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    [c endEncoding];
    id r = [b renderCommandEncoderWithDescriptor:a];
    [r endEncoding];
    [t release];
    Class bc = object_getClass(b), cc = object_getClass(c), rc = object_getClass(r),
          lc = NSClassFromString(@"CAMetalLayer");
    Method present = class_getInstanceMethod(NSClassFromString(@"CAMetalDrawable"), @selector(present));
    const SmoothHook hooks[] = {
        {cc, "useResource:usage:", "v32@0:8@16Q24", (IMP)motionUseHook, &motionRealUse},
        {cc, "dispatchThreadgroups:threadsPerThreadgroup:", "v64@0:8{?=QQQ}16{?=QQQ}40", (IMP)motionGroupsHook,
         &motionRealGroups},
        {cc, "dispatchThreads:threadsPerThreadgroup:", "v64@0:8{?=QQQ}16{?=QQQ}40", (IMP)motionThreadsHook,
         &motionRealThreads},
        {cc, "dispatchThreadgroupsWithIndirectBuffer:indirectBufferOffset:threadsPerThreadgroup:",
         "v56@0:8@16Q24{?=QQQ}32", (IMP)motionIndirectHook, &motionRealIndirect},
        {cc, "updateFence:", "v24@0:8@16", (IMP)motionFenceHook, &motionRealFence},
        {cc, "endEncoding", "v16@0:8", (IMP)motionEndHook, &motionRealEnd},
        {bc, "computeCommandEncoderWithDispatchType:", "@24@0:8Q16", (IMP)motionNewHook, &motionRealNew},
        {rc, "setRenderPipelineState:", "v24@0:8@16", (IMP)worldSetHook, &worldRealSet},
        {bc, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)worldNewHook, &worldRealNew},
        {bc, "presentDrawable:", "v24@0:8@16", (IMP)screenPresentHook, &screenRealPresent},
        {bc, "presentDrawable:afterMinimumDuration:", "v32@0:8@16d24", (IMP)screenAfterHook, &screenRealAfter},
        {bc, "presentDrawable:atTime:", "v32@0:8@16d24", (IMP)screenAtHook, &screenRealAt},
        {lc, "nextDrawable", "@16@0:8", (IMP)screenNextHook, &screenRealNext}}; // the last one: it starts everything
    if (!smoothQueue || !motionNotes || !motionCounts || !c || !r || cc == rc || cc == bc || !present ||
        strcmp(method_getTypeEncoding(present) ?: "", "v16@0:8") ||
        semaphore_create(mach_task_self(), &screenWake, SYNC_POLICY_FIFO, 0) ||
        !smoothSwap(hooks, sizeof hooks / sizeof *hooks)) {
      note("smooth: this macOS version is different, doing nothing\n");
      smoothOn = NO;
      return;
    }
    // Wine's signals are not for our thread
    sigset_t all, was;
    sigfillset(&all);
    pthread_sigmask(SIG_BLOCK, &all, &was);
    pthread_t thread;
    int bad = pthread_create(&thread, NULL, screenThread, NULL);
    pthread_sigmask(SIG_SETMASK, &was, NULL);
    if (bad) {
      note("smooth: no thread, doing nothing\n");
      atomic_store(&screenMode, SCREEN_GONE);
      smoothOn = NO;
      return;
    }
    pthread_detach(thread);
    atexit(screenQuit);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ smoothCompile(); });
    note("smooth: ready, waiting for motion data\n");
  }
}
