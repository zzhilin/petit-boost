// replaces ps_9af41f35_4b4b89ac1d4568875f28f5b50d2bc1041a43714a
// Light from the surroundings: diffuse light and reflections of every pixel, from the sky's simple light (7 rows), up to 64 reflection probes (kept in one picture, listed per screen tile and distance slice), the sky's cube and the reflections found on the screen.
// Same result as the original (equal within rounding), about half the time. What was slow there is pure arithmetic: every number of the probe list was fetched behind its own length check, and rare cases (blending probes, two pictures per probe, other settings) were worked out along with the ordinary one.
// Here the whole list is checked once, whole rows are read, and the ordinary pixel (inside its first probe) has its own short way through. Anything unusual in the tables goes through slow(), a literal copy of the original.
struct T1 { sampler s0, cube_s0; ulong meta_s0; sampler s1, cube_s1; ulong meta_s1; sampler s2, cube_s2; ulong meta_s2; constant uint *t0; ulong meta_t0; texturecube<float> t1; ulong meta_t1; texture2d_array<float> t2; ulong meta_t2;
  texture2d<float> t3; ulong meta_t3; texture2d<float> t4; ulong meta_t4; texture2d<float> t5; ulong meta_t5; texture2d<float> t6; ulong meta_t6; texture2d<float> t7; ulong meta_t7; texture2d<float> t8; ulong meta_t8; };
struct T0 { constant float4 *cb0; constant float4 *cb1; };
struct Out { float4 a [[color(0)]]; float4 b [[color(1)]]; };
typedef constant packed_float4 *Rows;
static uint hidden(float4 pos) { return uint(pos.x) >> 20; } // always 0, but not known in advance: constants read with it are loaded only where they are needed, instead of up front with everything else

// 7 rows of simple light in direction n (length 1, so z*z = 1 - x*x - y*y), times k (0 or more, the same for all pixels)
static float light(float4 c, float4 q, float s, float3 n, float k) { return fma(n.x, fma(n.x, (s - q.z) * k, fma(n.y, q.x * k, fma(n.z, q.w * k, c.x * k))), fma(n.y, fma(n.y, (-s - q.z) * k, fma(n.z, q.y * k, c.y * k)), fma(n.z, c.z * k, (c.w + q.z) * k))); }
static float3 sky(constant float4 *c, float3 n, float k) { return max(float3(light(c[0], c[3], c[6].x, n, k), light(c[1], c[4], c[6].y, n, k), light(c[2], c[5], c[6].z, n, k)), 0.0f); }
// the same for a direction of any length
static float3 skyAny(constant float4 *c, float3 d) { float4 a = float4(d, 1), b = d.yzzx * d.xyzz; return max(float3(dot(c[0], a), dot(c[1], a), dot(c[2], a)) + (c[6].xyz * fma(d.x, d.x, -d.y * d.y) + float3(dot(c[3], b), dot(c[4], b), dot(c[5], b))), 0.0f); }
static float2 fold(float3 d) { float k = 1 / max(fabs(d.x) + fabs(d.y) + fabs(d.z), 1e-6f), s = saturate(-d.z * k); return saturate(fma(d.xy, float2(k), select(float2(-s), float2(s), d.xy >= 0)) * 0.5f + 0.5f); }
static float3 leave(float3 d, float3 below, float3 above, float3 off) { float3 f = select(below, above, d > 0) / max(fabs(d), 0.00048828125f); return fma(d, float3(min3(f.x, f.y, f.z)), off); } // where the ray leaves the box, seen from the probe

struct Pixel { float3 P, n, D; float2 oct; float mipF, b2; int top; };
// the pictures of probe i in the pixel's directions, as they are. two: a second set of pictures is mixed in (ex). box: the directions are bent as if the room were a box
template <bool two, bool box> static void look(constant T1 &t, constant uint *B, bool both, thread const Pixel &x, uint i, float4 ex, float4 pp, uint last, float3 below, float3 above, thread float3 &spec, thread float3 &diff) {
  float L = float(last), mip = min(L, x.mipF * L), m0 = floor(mip), m1 = min(L, m0 + 1); int la = clamp(int(as_type<float>((B + 27420)[i])), 0, x.top);
  float2 u, v = x.oct; if (box) { float3 off = x.P - pp.xyz; u = fold(leave(x.D, below, above, off)); if (both) v = fold(leave(x.n, below, above, off)); } else u = fold(x.D);
  uint row = 6 * i, r2 = row + last, r0 = row + uint(m0), r1 = min(r0 + 1, r2); Rows place = (Rows)(B + 25884); float4 o0 = float4(place[r0]), o1 = float4(place[r1]);
  float3 c0 = t.t2.sample(t.s2, fma(u, o0.xy, o0.zw), la, level(m0 + x.b2)).xyz, c1 = t.t2.sample(t.s2, fma(u, o1.xy, o1.zw), la, level(m1 + x.b2)).xyz, c2 = 0; if (both) { float4 o2 = float4(place[r2]); c2 = t.t2.sample(t.s2, fma(v, o2.xy, o2.zw), la, level(L + x.b2)).xyz; }
  if (two) { int lb = clamp(int(ex.z), 0, x.top); Rows other = (Rows)(B + 27740); float4 o3 = float4(other[r0]), o4 = float4(other[r1]); c0 = mix(c0, t.t2.sample(t.s2, fma(u, o3.xy, o3.zw), lb, level(m0 + x.b2)).xyz, ex.y); c1 = mix(c1, t.t2.sample(t.s2, fma(u, o4.xy, o4.zw), lb, level(m1 + x.b2)).xyz, ex.y);
    if (both) { float4 o5 = float4(other[r2]); c2 = mix(c2, t.t2.sample(t.s2, fma(v, o5.xy, o5.zw), lb, level(L + x.b2)).xyz, ex.y); } }
  spec = mix(c0, c1, mip - m0); diff = c2;
}
static void lookAny(constant T1 &t, constant uint *B, bool both, thread const Pixel &x, uint i, float4 pp, uint last, float3 below, float3 above, thread float3 &spec, thread float3 &diff) {
  float4 ex = float4(((Rows)(B + 27484))[i]); if (pp.w > 0) { if (ex.x > 0.5f) look<true, true>(t, B, both, x, i, ex, pp, last, below, above, spec, diff); else look<false, true>(t, B, both, x, i, ex, pp, last, below, above, spec, diff); }
  else { if (ex.x > 0.5f) look<true, false>(t, B, both, x, i, ex, pp, last, below, above, spec, diff); else look<false, false>(t, B, both, x, i, ex, pp, last, below, above, spec, diff); }
}

// mixes the reflections found on the screen in (how 2), or none of them (1), or takes nothing at all
static float3 finish(constant T1 &t, constant float4 *cb, uint how, float2 uv, float b2, float3 spec) {
  if (how == 2) { float mask = t.t6.sample(t.s2, uv, level(b2)).x; spec = fma(mask, t.t5.sample(t.s2, uv, level(b2)).xyz - spec, spec); } else if (how != 1) spec = 0; return spec * cb[212].y;
}
// the diffuse light that does not come from probes
template <bool usual> static float3 plain(constant T1 &t, constant float4 *cb, uint mode, float3 n, float2 uv, float b2) {
  float s = cb[178].x, all = cb[212].x; if (mode == 2) return s != 1 ? (usual ? sky(cb + 179, n, (1 - s) * all) : sky(cb + 179, n, 1) * ((1 - s) * all)) : 0;
  if (mode == 1) return sky(cb + 171, n, 1) * all; if (mode == 3 && cb[204].w != 0) return cb[205].x * all * t.t4.sample(t.s2, uv, level(b2)).xyz; return 0;
}
static float3 cube(constant T1 &t, constant float4 *cb, thread const Pixel &x) { float4 h = t.t1.sample(t.cube_s0, x.D, level(x.mipF * 7 + as_type<float>(uint(t.meta_s0)))); return exp2(log2(max(fma(cb[3].w, h.w - 1, 1.0f), 0.0f)) * cb[3].y) * cb[3].x * h.xyz; }

// The original, step by step: only for tables that are not as expected (every word outside counts as 0)
struct Buf { constant uint *p; uint n; uint u(uint i) const { return i < n ? p[i] : 0; } float f(uint i) const { return as_type<float>(u(i)); } float2 f2(uint i) const { return float2(f(i), f(i + 1)); } float3 f3(uint i) const { return float3(f(i), f(i + 1), f(i + 2)); } float4 f4(uint i) const { return float4(f(i), f(i + 1), f(i + 2), f(i + 3)); } };
static float3 sh(constant float4 *c, float3 n) { float4 a = float4(n, 1), b = a.yzzx * a.xyzz; return float3(dot(c[0], a), dot(c[1], a), dot(c[2], a)) + (c[6].xyz * fma(n.x, n.x, -n.y * n.y) + float3(dot(c[3], b), dot(c[4], b), dot(c[5], b))); }
static float2 oct(float3 d) { float k = 1 / max(dot(fabs(d), float3(1)), 1e-6f); float3 q = k * d.zxy; float s = saturate(-q.x); float2 o = fma(d.xy, float2(k), select(float2(-s), float2(s), q.yz >= 0)); return saturate(o * 0.5f + 0.5f); }
struct Cluster { uint tile, bin, first, state, bits, count; bool over;
  bool next(Buf b, float weight, thread uint &probe) {
    uint hi = state >> 16; over = false;
    for (uint n = 0; n <= 63 && bits == 0 && (state & 65535) <= hi; n++) { uint w = state >> 5 & 2047; if (bin + 2 + w > 2047) { over = true; break; }
      uint m = b.u((tile + w + 7196) & 1073741823) & b.u((bin + 2 + w + 5148) & 1073741823); m &= ~0u << (state & 31); m &= ~0u >> ((31 - min(hi - w * 32, 31u)) & 31); bits = m; state = (state + 32) & ~31u; }
    bool found = bits != 0 && !over; if (!(weight < 0.99000000953674316f) || int(count) > 63 || !found) return false;
    probe = ctz(bits) + ((state + 65504) & 65504) - first; bits &= bits - 1; count++; return true; } };
static float3 project(float3 dir, float3 sgn, float3 P, float3 lo, float3 hi, float4 pp) { if (!(pp.w > 0)) return dir; float3 f = (select(hi, lo, !(dir > 0)) - P) / sgn; return fma(dir, float3(min3(f.x, f.y, f.z)), P - pp.xyz); }
static float3 signedSize(float3 d) { float3 a = max(fabs(d), 0.00048828125f); return select(a, -a, !(d > 0)); }
static Out slow(float4 pos, constant T1 &t, constant T0 &c0) {
  uint hide = hidden(pos); struct { constant float4 *cb0, *cb1; } c = {c0.cb0 + hide, c0.cb1 + hide}; constant float4 *cb = c.cb0; constant uint4 *ci = (constant uint4 *)c.cb0; float b0 = as_type<float>(uint(t.meta_s0)), b1 = as_type<float>(uint(t.meta_s1)), b2 = as_type<float>(uint(t.meta_s2)); Out o; o.a = o.b = 0;
  float2 uv = pos.xy * cb[210].xy; float depth = t.t3.sample(t.s1, uv, level(b1)).x; if (depth == 0) return o;
  float rough = max(t.t7.sample(t.s1, uv, level(b1)).x, 0.045000001788139343f); float3 e = t.t8.sample(t.s1, uv, level(b1)).xyz;
  uint3 q = uint3(fma(e, 255.0f, 0.5f)); uint2 oc = uint2(q.x | (q.z << 8 & 3840), q.y | (q.z << 4 & ~255u)); float2 f = fma(float2(oc), 0.0004884005174972117f, -1.0f); float nz = 1 - (fabs(f.x) + fabs(f.y)), m = max(-nz, 0.0f);
  f += select(float2(m), float2(-m), f >= 0); float3 n = float3(f, nz); n *= rsqrt(dot(n, n));
  float2 s = cb[210].xy * cb[211].zw * pos.xy; float4 p = cb[123] * depth + fma(cb[121], s.x, cb[122] * s.y) + cb[124]; float3 P = p.xyz * (1 / p.w);
  if (ci[206].w != 0 && c.cb1[44].x == 0) { // the world is a small planet: back to flat coordinates
    float R = cb[205].z; float3 mid = float3(cb[206].x, cb[206].y - R, cb[206].z), d = P - mid; float r = sqrt(dot(d, d)), h = sqrt(dot(d.xz, d.xz)), ay = fabs(d.y), v = h / ay, k = min(v, 1.0f) / max(v, 1.0f), k2 = k * k;
    float a = fma(k2, fma(k2, fma(k2, fma(k2, 0.02083509974181652f, -0.08513300120830536f), 0.18014100193977356f), -0.3302994966506958f), 0.99986600875854492f), ang = fma(k, a, v > 1 ? fma(a * k, -2.0f, 1.5707963705062866f) : 0.0f) * 0.5f;
    if (ay < 1.0000000133514320e-10f) ang = 0.78539818525314331f; float tn = sin(ang) / cos(ang), t2 = tn + tn, w = (t2 * (r * (r + R))) / fma(-R, t2, fma(tn, 2.0f, 2.0f) * r); float2 dir = h < 1.0000000133514320e-10f ? float2(0) : d.xz / h;
    float2 xz = fma(dir, w, cb[206].xz); P = float3(xz.x, mid.y + r, xz.y); }
  bool persp = cb[18].w == 0; float3 V = float3(cb[58].z, cb[59].z, cb[60].z), fw = -V; if (persp) { V = cb[14].xyz - P; V *= rsqrt(dot(V, V)); }
  float3 R = fma(2 * dot(V, n), n, -V); float a1 = fma(-rough, rough, 1.0f), k = a1 * fma(rough, rough, sqrt(a1)); float3 D = fma(float3(k), R - n, n);
  uint mode = ci[203].w; float3 diff = 0, spec = 0; bool flat_ = cb[154].x == 1; float mipF = rough * fma(-rough, 0.69999998807907104f, 1.7000000476837158f);
  if (mode == 1) diff = max(sh(cb + 171, n), 0.0f); else if (mode == 3) { if (cb[204].w != 0) diff = cb[205].x * t.t4.sample(t.s2, uv, level(b2)).xyz; }
  float3 base = 0; if (mode == 2) { float3 raw = sh(cb + 171, n); base = max(raw, 0.0f); }
  if (flat_) spec = mode == 2 ? base : max(sh(cb + 171, D), 0.0f);
  else {
    Buf b = {t.t0 + hide, uint(t.meta_t0) >> 2}; uint2 tl = uint2(uv * b.f2(16)); uint across = uint(b.f(18)), words = uint(b.f(19)); float z = dot(fw, P - cb[14].xyz); if (persp) z = log2(z);
    Cluster cl; cl.tile = words * (tl.y * across + tl.x); cl.bin = min(uint(fma(z, b.f(12), b.f(13))), max(uint(b.f(20)), 1u) - 1) * (words + 2); cl.state = b.u((cl.bin + 5149) & 1073741823); cl.first = uint(b.f(14)); cl.bits = 0; cl.count = 0;
    float tw = 0, sum = 0, dw = 0; float3 sp = 0, dp = 0, sD = signedSize(D), sN = signedSize(n); uint j;
    while (cl.next(b, tw, j)) { if (j >= 64) continue; uint i = j; float4 lo = b.f4(23836 + 4 * i), hi = b.f4(23580 + 4 * i); float3 g = min(P - lo.xyz, hi.xyz - P) / max(hi.w, 0.10000000149011612f); float x = saturate(min3(g.x, g.y, g.z)), w = x * x * fma(x, -2.0f, 3.0f), rest = saturate(1 - tw), ww = w * rest; sum += w;
      if (ww > 0.0010000000474974513f) { float4 pp = b.f4(24092 + 4 * i), ex = float4(b.f3(27484 + 4 * i), 0); uint last = uint(max(fabs(pp.w) - 1, 0.0f)); float L = float(last); int top = int(uint(t.meta_t2 >> 32)) - 1; int la = min(max(int(rint(trunc(b.f(27420 + i)))), 0), top), lb = min(max(int(rint(trunc(ex.z))), 0), top); bool two = ex.x > 0.5f;
        float mip = min(L, mipF * L), m0 = floor(mip), m1 = min(L, m0 + 1), fr = mip - m0; float2 u = oct(project(D, sD, P, lo.xyz, hi.xyz, pp)); uint i0 = 4 * (6 * i + uint(m0)), i1 = 4 * (6 * i + uint(m1));
        float4 o0 = b.f4(25884 + i0), o1 = b.f4(25884 + i1); float3 c0 = t.t2.sample(t.s2, fma(u, o0.xy, o0.zw), la, level(m0 + b2)).xyz, c1 = t.t2.sample(t.s2, fma(u, o1.xy, o1.zw), la, level(m1 + b2)).xyz;
        if (two) { float4 o2 = b.f4(27740 + i0), o3 = b.f4(27740 + i1); c0 = fma(ex.y, t.t2.sample(t.s2, fma(u, o2.xy, o2.zw), lb, level(m0 + b2)).xyz - c0, c0); c1 = fma(ex.y, t.t2.sample(t.s2, fma(u, o3.xy, o3.zw), lb, level(m1 + b2)).xyz - c1, c1); }
        sp = fma(ww * fma(fr, c1 - c0, c0), lo.w, sp); tw = fma(w, rest, tw);
        if (mode == 2) { float2 un = oct(project(n, sN, P, lo.xyz, hi.xyz, pp)); uint il = 4 * (6 * i + last); float4 o4 = b.f4(25884 + il); float3 cd = t.t2.sample(t.s2, fma(un, o4.xy, o4.zw), la, level(L + b2)).xyz;
          if (two) { float4 o5 = b.f4(27740 + il); cd = fma(ex.y, t.t2.sample(t.s2, fma(un, o5.xy, o5.zw), lb, level(L + b2)).xyz - cd, cd); } dp = fma(ww * cd, lo.w, dp); dw += ww; } } }
    float cover = saturate(sum); bool any = !(tw <= 0), part = !(cover >= 1); float3 cube = 0;
    if (!any || part) { float4 h = t.t1.sample(t.cube_s0, D, level(mipF * 7 + b0)); cube = exp2(log2(max(fma(cb[3].w, h.w - 1, 1.0f), 0.0f)) * cb[3].y) * cb[3].x * h.xyz; }
    spec = !any ? cube : part ? fma(cover, sp / tw - cube, cube) : sp / tw;
    if (mode == 2) base = dw <= 0 ? base : fma(cover, dp / dw - base, base);
  }
  if (mode == 2) { float3 other = max(sh(cb + 179, n), 0.0f); diff = fma(cb[178].x, base - other, other); }
  uint how = ci[204].x; if (how == 2) { float3 r = t.t5.sample(t.s2, uv, level(b2)).xyz; float k2 = t.t6.sample(t.s2, uv, level(b2)).x; spec = fma(k2, r - spec, spec); } else if (how != 1) spec = 0;
  o.a.xyz = diff * cb[212].x; o.b.xyz = spec * cb[212].y; return o;
}

// usual: diffuse light from the probes, reflections from the screen and an ordinary camera, the way the game does it. Otherwise the settings are looked up. (Two copies, so that the ordinary one stays short.)
template <bool usual> static Out shade(float4 pos, constant T1 &t, constant T0 &c, constant uint *B, uint mode, uint how) {
  constant float4 *cb = c.cb0; constant uint4 *ci = (constant uint4 *)c.cb0; float b1 = as_type<float>(uint(t.meta_s1)), b2 = as_type<float>(uint(t.meta_s2)); Out o; o.a = o.b = 0;
  bool both = mode == 2;
  // the head of the list, the same for all pixels
  uint size = uint(t.meta_t0) >> 2; float h12 = as_type<float>(B[12]), h13 = as_type<float>(B[13]), h16 = as_type<float>(B[16]), h17 = as_type<float>(B[17]); uint first = uint(as_type<float>(B[14])), across = uint(as_type<float>(B[18])), words = uint(as_type<float>(B[19])), slices = max(uint(as_type<float>(B[20])), 1u), limit = min(first + 64, words * 32);
  float2 uv = pos.xy * cb[210].xy; float depth = t.t3.sample(t.s1, uv, level(b1)).x; if (depth == 0) return o;
  float rough = max(t.t7.sample(t.s1, uv, level(b1)).x, 0.045000001788139343f); float3 e = floor(fma(t.t8.sample(t.s1, uv, level(b1)).xyz, 255.0f, 0.5f));
  float up = floor(e.z * 0.0625f); float2 flat2 = fma(fma(float2(fma(up, -16.0f, e.z), up), 256.0f, e.xy), 0.0004884005174972117f, -1.0f); float nz = 1 - (fabs(flat2.x) + fabs(flat2.y)), m = max(-nz, 0.0f); float3 n = float3(flat2 + select(float2(m), float2(-m), flat2 >= 0), nz); n *= rsqrt(dot(n, n));
  float2 at2 = cb[210].xy * cb[211].zw * pos.xy; float4 p = cb[123] * depth + fma(cb[121], at2.x, cb[122] * at2.y) + cb[124]; float pw = 1 / p.w; float3 P;
  if (ci[206].w != 0 && c.cb1[44].x == 0) { // the world is a small planet: back to flat coordinates. The original takes tan(atan(h / a) / 2) with a 5-term atan, sin and cos; g is that same curve (its small error included) as one polynomial, exact to 1e-7. (r added up in the original's order: the last digit of so large a number is a step a close surface can show.)
    float R = cb[205].z; float3 mid = float3(cb[206].x, cb[206].y - R, cb[206].z), d = fma(p.xyz, float3(pw), -mid); float hh = dot(d.xz, d.xz), r = sqrt(dot(d, d)), h = sqrt(hh), a = fabs(d.y), k = min(h, a) / max(h, a), k2 = k * k;
    float g = k * fma(k2, fma(k2, fma(k2, fma(k2, fma(k2, fma(k2, fma(k2, 0.0003695826925215268f, -0.002442084039276898f), 0.008822878531813265f), -0.008987785510246604f), -0.012941598802823341f), 0.05296651743033465f), -0.12350024609481784f), 0.4999330077548993f);
    float hi = h > a ? 1 - g : g, low = h > a ? 1 + g : 1, w = hi * (r * (r + R)) / (h * fma(hi, r - R, low * r)); if (h < 1.0000000133514320e-10f) w = 0; P = float3(fma(d.x, w, cb[206].x), mid.y + r, fma(d.z, w, cb[206].z)); }
  else P = p.xyz * pw;
  float3 ahead = float3(cb[58].z, cb[59].z, cb[60].z), to = cb[14].xyz - P; float z = dot(ahead, to), turn = 1; if (usual || cb[18].w == 0) { z = log2(z); turn = rsqrt(dot(to, to)); } else to = ahead;
  float a1 = fma(-rough, rough, 1.0f), k = a1 * fma(rough, rough, sqrt(a1)), kt = k * turn; Pixel x; x.P = P; x.n = n; x.D = fma(to, float3(-kt), n * fma(kt, 2 * dot(to, n), 1 - k)); x.oct = saturate(fma(select(-fabs(flat2), fabs(flat2), n.xy >= 0), 0.5f, 0.5f)); x.mipF = rough * fma(-rough, 0.69999998807907104f, 1.7000000476837158f); x.b2 = b2; x.top = int(uint(t.meta_t2 >> 32)) - 1;
  float fromProbes = cb[178].x * cb[212].x;
  if (!usual && cb[154].x == 1) { float3 v = both ? sky(cb + 171, n, 1) : skyAny(cb + 171, x.D); o.b.xyz = finish(t, cb, how, uv, b2, v); if (both) o.a.xyz = v * fromProbes; o.a.xyz += plain<usual>(t, cb, mode, n, uv, b2); return o; } // no probes and no cube at all, the simple light alone
  // the list of this pixel's distance slice and screen tile
  uint bin = min(uint(fma(z, h12, h13)), slices - 1) * (words + 2), span = (B + 5149)[bin], at = span & 65535, end = span >> 16;
  uint2 tl = uint2(uv * float2(h16, h17)); uint tile = words * (tl.y * across + tl.x), w = at >> 5;
  if (at > end || at < first || end >= limit || tile >= size - 7196 - 64) {
    if (at > end) { constant float4 *cc = cb + (usual ? hidden(pos) : 0); o.b.xyz = finish(t, cb, how, uv, b2, cube(t, cc, x)); if (both) o.a.xyz = sky(cc + 171, n, 1) * fromProbes; o.a.xyz += plain<usual>(t, cb, mode, n, uv, b2); return o; } // no probe near: the sky's cube and simple light alone
    return slow(pos, t, c); }
  uint bits = (B + 7196)[tile + w] & (B + 5150)[bin + w] & (~0u << (at & 31)) & (~0u >> (~min(end - w * 32, 31u) & 31)), i = min(ctz(bits) + w * 32 - first, 63u); bool found = bits != 0;
  float4 lo = float4(((Rows)(B + 23836))[i]), hi = float4(((Rows)(B + 23580))[i]), pp = float4(((Rows)(B + 24092))[i]); float3 below = P - lo.xyz, above = hi.xyz - P, g = min(below, above); float gap = min3(g.x, g.y, g.z), blend = max(hi.w, 0.10000000149011612f); uint last = uint(max(fabs(pp.w) - 1, 0.0f));
  if (gap >= blend && found && last <= 5) { // the ordinary pixel lies well inside the first probe's box: that probe alone counts
#define ORDINARY(two, box) { float3 spec, diff; look<two, box>(t, B, both, x, i, ex, pp, last, below, above, spec, diff); o.b.xyz = finish(t, cb, how, uv, b2, spec * lo.w); if (both) o.a.xyz = diff * (lo.w * fromProbes); o.a.xyz += plain<usual>(t, cb, mode, n, uv, b2); return o; }
    float4 ex = float4(((Rows)(B + 27484))[i]); if (pp.w > 0) { if (ex.x > 0.5f) ORDINARY(true, true) else ORDINARY(false, true) } else { if (ex.x > 0.5f) ORDINARY(true, false) else ORDINARY(false, false) } }
  // probes one after the other until they cover the pixel, behind them the sky's cube and simple light
  float3 spec = 0, diff = 0; float weight = 0, q = saturate(gap / blend), cover = found ? q * q * fma(q, -2.0f, 3.0f) : 0; bits &= bits - 1;
  if (cover > 0.0010000000474974513f) { if (last > 5) return slow(pos, t, c); weight = cover; lookAny(t, B, both, x, i, pp, last, below, above, spec, diff); spec *= weight * lo.w; diff *= weight * lo.w; }
  if (weight < 0.99000000953674316f && (bits != 0 || (w + 1) * 32 <= end)) do {
    if (bits == 0) { w++; if (w * 32 > end) break; bits = (B + 7196)[tile + w] & (B + 5150)[bin + w] & (~0u >> (~min(end - w * 32, 31u) & 31)); continue; }
    i = ctz(bits) + w * 32 - first; bits &= bits - 1; lo = float4(((Rows)(B + 23836))[i]); hi = float4(((Rows)(B + 23580))[i]); below = P - lo.xyz; above = hi.xyz - P; g = min(below, above);
    q = saturate(min3(g.x, g.y, g.z) / max(hi.w, 0.10000000149011612f)); float share = q * q * fma(q, -2.0f, 3.0f), ww = share * saturate(1 - weight); cover += share; if (!(ww > 0.0010000000474974513f)) continue;
    pp = float4(((Rows)(B + 24092))[i]); last = uint(max(fabs(pp.w) - 1, 0.0f)); if (last > 5) return slow(pos, t, c); float3 s1, d1; lookAny(t, B, both, x, i, pp, last, below, above, s1, d1); weight += ww; ww *= lo.w; spec = fma(s1, ww, spec); diff = fma(d1, ww, diff);
  } while (weight < 0.99000000953674316f);
  cover = saturate(cover); bool some = !(weight <= 0), full = cover >= 1; float inv = 1 / weight; spec *= inv; diff *= inv;
  if (!some || !full) { constant float4 *cc = cb + hidden(pos); float3 far = cube(t, cc, x), wide = both ? sky(cc + 171, n, 1) : 0; spec = some ? fma(cover, spec - far, far) : far; diff = some ? fma(cover, diff - wide, wide) : wide; }
  o.b.xyz = finish(t, cb, how, uv, b2, spec); if (both) o.a.xyz = diff * fromProbes;
  o.a.xyz += plain<usual>(t, cb, mode, n, uv, b2); return o;
}

fragment Out ps_9af41f35_4b4b89ac1d4568875f28f5b50d2bc1041a43714a(float4 pos [[position]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  // fits: the list is there and everything that is read from it without a check lies inside. (Without a list its head is looked up in the table instead: any place that can be read will do, the values are not used.)
  constant float4 *cb = c.cb0; uint size = uint(t.meta_t0) >> 2; bool there = size > 29275; constant uint *B = there ? t.t0 : (constant uint *)&t; uint mode = ((constant uint4 *)cb)[203].w, how = ((constant uint4 *)cb)[204].x;
  float across = as_type<float>(B[18]), words = as_type<float>(B[19]), slices = as_type<float>(B[20]), first = as_type<float>(B[14]);
  bool fits = there && across < 65536 && words < 64 && slices <= 2048 && first < 65536 && max(uint(slices), 1u) * (uint(words) + 2) <= 2048, flat = cb[154].x == 1;
  // tame: no number of the simple light is infinite or huge (worked out once for the whole picture)
  float4 top = max(fabs(float4(cb[177].xyz, 0)), fabs(float4(cb[185].xyz, 0))); for (int r = 171; r < 177; r++) top = max(top, max(fabs(cb[r]), fabs(cb[r + 8]))); bool tame = max(max(top.x, top.y), max(top.z, top.w)) < 16384;
  bool good = cb[178].x <= 1 && cb[212].x >= 0 && (fits || flat) && tame;
  if (good && mode == 2 && how == 2 && !flat && cb[18].w == 0) return shade<true>(pos, t, c, B, 2, 2);
  return good ? shade<false>(pos, t, c, B, mode, how) : slow(pos, t, c);
}
