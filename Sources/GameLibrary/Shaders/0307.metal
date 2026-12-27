// replaces ps_6f592ea3_883a5585e9d5244a6edd204127f5273fe7a69b63
// The many small lights (lamps): lists of bits, one per screen tile and one per slice of depth, say which of up to 256 lights can reach the pixel. Result: colour, main direction and gloss of their sum. This variant: some lamps throw a picture.
// Same operations as the original. What is saved: a pixel without lights in its lists returns at once; a light that is too far away, turned away or cut off is left out after its first
// numbers; each light's numbers are read four at a time and without a length test for each; the loop carries only the sums. Must be compiled "relaxed" like the original (strict mathematics rounds differently).
struct T1 { sampler s0, cube_s0; ulong meta_s0; sampler s1, cube_s1; ulong meta_s1; sampler s2, cube_s2; ulong meta_s2; constant uint *t0; ulong meta_t0; depth2d<float> t1; ulong meta_t1; texture2d<float> t2; ulong meta_t2; texture2d<float> t3; ulong meta_t3; texture2d<float> t4; ulong meta_t4; };
struct T0 { constant float4 *cb0, *cb1, *cb2, *cb3; };
struct In { float4 a [[user(reg1_0)]]; };
struct Out { float4 c0 [[color(0)]]; float4 c1 [[color(1)]]; };
constant float3 LUM = float3(0.2126729041337967, 0.7151522040367126, 0.07217500358819962);
constant float LOWER = 7.843137609597761e-06f;
constant uint WHOLE = 133488; // bytes of the engine's buffer with all its 256 lights

// The buffer of lights. As in the original, a word behind its end counts as 0. That needs a test (word, first) wherever the place comes out of the lists; the numbers of one of
// the 256 lights (one, four) need none if the buffer is WHOLE, and that is known once per draw. EXACT: the buffer is shorter, every word has its test.
template <bool EXACT> struct Lights { constant uint *p; uint words;
  uint word(uint i) const { return i < words ? p[i] : 0u; }
  uint one(uint i) const { return EXACT ? word(i) : p[i]; }
  float4 load(uint i) const { return as_type<float4>(uint4(*(constant packed_uint4 *)(p + i))); }
  float4 first(uint i) const { return i + 3 < words ? load(i) : float4(0); } // colour and flags: without flags the colour does not matter
  float4 four(uint i) const { return !EXACT || i + 3 < words ? load(i) : as_type<float4>(uint4(word(i), word(i + 1), word(i + 2), 0)); } };

static float4 lower(float4 x) { // a last subtraction that must not be joined with the multiplication before it
#pragma METAL fp math_mode(safe)
  return x - LOWER; }
static float size1(float3 d) { // this order of the sum gives the same last bit
#pragma METAL fp math_mode(safe)
  return fabs(d.x) + (fabs(d.z) + fabs(d.y)); }

static float tent(depth2d<float> map, sampler s, float2 uv, float z, float4 size) { // soft shadow edge: 9 comparisons with the weights of a 5x5 tent
  float2 b = floor(fma(uv, size.zw, 0.5f)), f = fma(uv, size.zw, -b), q = (f + 0.5f) * (f + 0.5f), one = f + 1, m = min(f, 0.0f), M = max(f, 0.0f), h = q * 0.07999999821186066f, inv = 1 - f;
  float2 a = fma(q, 0.5f, -f) * 0.1599999964237213f, l = inv * 0.1599999964237213f, c = fma(-m, m, inv) * 0.1599999964237213f + 0.1599999964237213f, e = fma(-M, M, one) * 0.1599999964237213f + 0.1599999964237213f, g = one * 0.1599999964237213f;
  float3 wx = float3(l.x + a.x, e.x + c.x, h.x + g.x), wy = float3(a.y + l.y, c.y + e.y, g.y + h.y), ox = (float3(l.x, e.x, h.x) / wx + float3(-2.5, -0.5, 1.5)) * size.x, oy = (float3(l.y, e.y, h.y) / wy + float3(-2.5, -0.5, 1.5)) * size.y;
  float3 x = fma(float3(b.x), float3(size.x), ox), y = fma(float3(b.y), float3(size.y), oy);
#define AT(i, j) map.sample_compare(s, float2(x[i], y[j]), z, level(0))
  float r = wx.y * wy.x * AT(1, 0); r = fma(wx.x * wy.x, AT(0, 0), r); r = fma(wx.z * wy.x, AT(2, 0), r); r = fma(wx.x * wy.y, AT(0, 1), r); r = fma(wx.y * wy.y, AT(1, 1), r); r = fma(wx.z * wy.y, AT(2, 1), r); r = fma(wx.x * wy.z, AT(0, 2), r); r = fma(wx.y * wy.z, AT(1, 2), r); return fma(wx.z * wy.z, AT(2, 2), r);
}
static float3 thrown(texture2d<float> pictures, sampler s, float bias, constant float4 *cp, int i, float3 pos) { // the picture that lamp i throws, at this position
  if (!(as_type<uint>(cp[4 + (i >> 5)].x) >> (i & 31) & 1)) return 1; // most lamps have none
  constant float4 *M = cp + 12 + 4 * i; float4 part = cp[1036 + i]; int kind = int(cp[1292 + i].x); float2 uv;
  if (kind == 0) { float3 h = fma(M[2].xyw, float3(pos.z), fma(M[0].xyw, float3(pos.x), pos.y * M[1].xyw)) + M[3].xyw; uv = saturate(fma(h.xy / h.z, 0.5f, 0.5f)); } // a cone
  else if (kind == 1) uv = fract(fma(fma(M[2].xy, float2(pos.z), fma(M[0].xy, float2(pos.x), pos.y * M[1].xy)) + M[3].xy, 0.5f, 0.5f)); // side by side
  else { float4 h = fma(M[2], float4(pos.z), fma(M[0], float4(pos.x), M[1] * pos.y)) + M[3]; float3 v = h.xyz / h.w; v = rsqrt(dot(v, v)) * v; // all around: the sphere on a square
    float k = 1 / max(dot(fabs(v), float3(1)), 9.999999974752427e-07f); float3 q = k * v.zxy; float m = saturate(-q.x); uv = saturate(fma(fma(v.xy, float2(k), select(float2(-m), float2(m), q.yz >= 0)), 0.5f, 0.5f)); }
  float4 c = pictures.sample(s, fma(part.xy, uv, part.zw), level(bias)); float v = cp[11].z; return v == 0 ? c.xyz : float3(v == 1 ? c.w : c.x);
}
static float3 normalOf(float3 e3) { uint3 e = uint3(fma(e3, 255.0f, 0.5f)); float2 f = fma(float2(uint2(e.x | (e.z << 8 & 3840), e.y | (e.z << 4 & ~255u))), 0.0004884005174972117f, -1.0f); float nz = 1 - (fabs(f.x) + fabs(f.y)), m = max(-nz, 0.0f); f += select(float2(-m), float2(m), !(f >= 0)); float3 n = float3(f, nz); return n * rsqrt(dot(n, n)); }

struct Bits { uint start, tile, last, cursor, bits; // walks over the lights that are in both lists of the pixel, 32 at a time
  template <bool EXACT> bool next(thread const Lights<EXACT> &b, thread int &i) {
    for (uint n = 0; n < 64 && bits == 0 && (cursor & 65535) <= last; n++) { uint w = cursor >> 5 & 2047, at = start + w; if (at > 2047) break;
      bits = b.word((tile + w + 7196) & 0x3fffffff) & b.one(at + 5148) & (~0u << (cursor & 31)) & (~0u >> (31 - min(last - 32 * w, 31u))); cursor = (cursor + 32) & ~31u; }
    if (bits == 0) return false; i = int(ctz(bits) + ((cursor - 32) & 65504)); bits &= bits - 1; return true; } };

template <bool EXACT> static Out lamps(float2 uv, constant T1 &t, constant T0 &c) {
  Out o; o.c0 = float4(0); o.c1 = float4(-LOWER); constant float4 *cb = c.cb0; float bias = as_type<float>(uint(t.meta_s0)); float d = t.t3.sample(t.s0, uv, level(bias)).x; if (d == 0) return o;
  float2 q = uv * cb[114].xy; float4 h = fma(cb[123], float4(d), fma(cb[121], float4(q.x), cb[122] * q.y)) + cb[124]; float rw = 1 / h.w; float3 pos = rw * h.xyz;
  if (as_type<uint>(cb[130].x) != 0 && c.cb2[44].x == 0) { // the small round planet laid out flat
    float4 k = cb[129]; float3 v = fma(h.xyz, float3(rw), -float3(k.y, k.z - k.x, k.w)); float r = sqrt(dot(v, v)), l = sqrt(dot(v.xz, v.xz)), y = fabs(v.y), ta = l / y, x = min(ta, 1.0f) / max(ta, 1.0f), x2 = x * x;
    float p = fma(x2, fma(x2, fma(x2, fma(x2, 0.02083509974181652f, -0.08513300120830536f), 0.18014100193977356f), -0.3302994966506958f), 0.9998660087585449f), an = fma(x, p, ta > 1 ? fma(p * x, -2.0f, 1.5707963705062866f) : 0.0f) * 0.5f; an = y < 1.000000013351432e-10f ? 0.7853981852531433f : an;
    float tn = sin(an) / cos(an), f = (tn + tn) * (r * (r + k.x)) / fma(-k.x, tn + tn, r * fma(tn, 2.0f, 2.0f)); float2 xz = fma(l < 1.000000013351432e-10f ? float2(0) : v.xz / l, float2(f), k.yw); pos = float3(xz.x, k.z - k.x + r, xz.y); }
  Lights<EXACT> b = {t.t0, uint(t.meta_t0) >> 2}; float3 away = pos - cb[14].xyz; float depth = dot(float3(-cb[58].z, -cb[59].z, -cb[60].z), away); if (cb[18].w == 0) depth = log2(depth);
  float4 k0 = b.four(12), k1 = b.four(16); uint W = uint(k1.w), bins = uint(as_type<float>(b.one(20))), start = min(uint(fma(depth, k0.x, k0.y)), max(bins, 1u) - 1) * (W + 2), head = b.word((start + 5148) & 0x3fffffff), base = uint(k0.w);
  Bits list = {start + 2, W * (uint(uv.x * k1.x) + uint(uv.y * k1.y) * uint(k1.z)), head >> 16, head, 0};
  int i; if (!list.next(b, i)) return o; // no light here
  float3 N = normalOf(t.t4.sample(t.s0, uv, level(bias)).xyz);
  bool some = false; uint count = 0, round = 1; float3 sumA = 0, sumB = 0, sumC = 0, dirA = 0, dirC = 0; float gl = 0, lum = 0;
  do {
    i = int(base + uint(i)); float4 C = b.first((1052 + 4 * uint(i)) & 0x3fffffff); if ((as_type<uint>(C.w) & ~2u) == 0) continue; if (++count > 64) break; if (i < 0 || i > 255) continue;
    float4 A = b.four(3100 + 4 * i), at = b.four(28 + 4 * i); float3 L = fma(-pos, at.w, at.xyz); float d2 = max(dot(L, L), 6.103515625e-05f), r = A.x * d2, att;
    constant float4 *cs = c.cb1; float4 sh = cs[48 + i]; int k = int(sh.w);
    float gloss = as_type<float>(b.one(2078 + 4 * i)), odd = (C.x + C.y + C.z + L.x + L.y + L.z + gloss + (k >= 0 ? sh.x : 0.0f)) * 0;
    // 0, or "not a number" if a number of the light is broken: such a light is never left out
    if (!EXACT && r + odd >= 1) continue; // too far away: it adds exactly 0
    float3 S = b.four(4124 + 4 * i).xyz;
    if (A.x < 0) { float up = saturate(fma(L.y, S.y, 0.1304347813129425f)); float2 e = saturate(A.z * float2(fma(-fabs(L.x), S.x, A.y), fma(-fabs(L.z), S.x, S.z))); float m = e.y * e.x; att = up > 0 ? up * (m * m) : 0; L *= rsqrt(d2); } // the light of a room
    else { L *= rsqrt(d2); float s = max(fma(-r, r, 1.0f), 0.0f), g = saturate(fma(dot(S, L), A.z, A.w)); att = (A.y > 0 ? exp2(log2(1 - saturate(r)) * A.y) : s * s / d2) * (g * g); }
    uint pl = 29276 + 16 * i; float4 p = b.four(pl); if (!(p.w >= 1.0e8f)) { // four planes that cut the light off
      float4 p1 = b.four(pl + 4), p2 = b.four(pl + 8), p3 = b.four(pl + 12); float m = min(min(min(dot(p1.xyz, pos) + p1.w, dot(p.xyz, pos) + p.w), dot(p2.xyz, pos) + p2.w), dot(p3.xyz, pos) + p3.w); att *= m >= 0 ? 1.0f : 0.0f; }
    if (!EXACT && att + odd == 0) continue; // outside of its cone or cut off: it adds exactly 0
    some = true;
    float lit = 1;
    if (k >= 0) { float fade = saturate(fma(dot(away, away), cs[46].x, cs[46].y)); if (fade < 1 || !(odd == 0)) { // is it in the shadow of something?
      if (sh.z != 0) { float3 m = fabs(L); float f = m.z >= m.x && m.z >= m.y ? (L.z > 0 ? 5.0f : 4.0f) : m.y >= m.x ? (L.y > 0 ? 3.0f : 2.0f) : L.x > 0 ? 1.0f : 0.0f; k = int(f + trunc(sh.w)); }
      constant float4 *M = cs + 304 + 4 * k; float4 h = fma(M[2], float4(pos.z), fma(M[0], float4(pos.x), M[1] * pos.y)) + M[3]; float3 u = h.xyz / h.w;
      if (!(u.z <= 0 || u.z >= 1)) {
        float r = sh.y > 0 ? tent(t.t1, t.s2, u.xy, u.z, cs[47]) : t.t1.sample_compare(t.s2, u.xy, u.z, level(0));
        lit = fma(r, sh.x, 1 - sh.x); }
      lit = fma(fade, 1 - lit, lit); } }
    float nl = saturate(dot(N, L)); float3 K = att * (C.xyz * thrown(t.t2, t.s1, as_type<float>(uint(t.meta_s1)), c.cb3, i, pos));
    float3 KS = K * lit, KN = KS * nl;
    float a = dot(KN, LUM), e = dot(KS, LUM);
    sumA = fma(KS, nl, sumA); sumB = fma(KN, gloss, sumB);
    sumC = fma(K, lit, sumC);
    dirA = fma(L.zxy, a, dirA); dirC = fma(L.zxy, e, dirC); gl = fma(gloss, a, gl); lum += a;
  } while (++round < 128 && list.next(b, i));
  if (!some) return o;
  bool any1 = lum > 0; float ratio = any1 ? saturate(gl / lum) : 0, l2 = dot(dirC, dirC); bool any2 = !any1 && l2 > 9.999999960041972e-13f; float3 D1 = rsqrt(dot(dirA, dirA)) * dirA, D = any1 ? D1 : any2 ? rsqrt(l2) * dirC : float3(1, 0, 0);
  float3 oc = D / size1(D); float2 f = oc.x >= 0 ? oc.yz : (1 - fabs(oc.zy)) * select(float2(-1), float2(1), oc.yz >= 0); f = any1 || any2 ? fma(f, 0.5f, 0.5f) : float2(0); // direction on two numbers
  float back = 1 / max(any1 ? saturate(dot(N, D1.yzx)) : 0.0f, 0.0010000000474974513f), gz = gl > 0 ? saturate(dot(sumB, LUM) / max(dot(sumA, LUM), 9.999999747378752e-06f)) : 0;
  o.c0 = float4(any1 ? min(sumC, back * sumA) : sumA, 0); uint4 z = uint4(fma(float4(saturate(f), gz, ratio), float4(2047, 2047, 31, 31), 0.5f));
  o.c1 = lower(float4(uint4(z.x >> 3, z.y >> 3, (z.x << 5 & 224 | z.y << 2 & 28) + (z.z >> 3), z.w + (z.z << 5 & 224))) * 0.003921568859368563f); return o;
}

fragment Out ps_6f592ea3_883a5585e9d5244a6edd204127f5273fe7a69b63(In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  if (uint(t.meta_t0) >= WHOLE) return lamps<false>(in.a.xy, t, c);
  return lamps<true>(in.a.xy, t, c); // a shorter buffer: every number with its test, as in the original
}
