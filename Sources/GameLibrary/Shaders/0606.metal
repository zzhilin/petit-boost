// replaces ps_1ec3387c_99e49795ad7649086e51fcf2726a05df42cc17d3
// Soft shadow of one figure, from its own shadow map, drawn as a box over the picture of the sun's shadows.
// Same operations as the original in the same order. What is saved: points outside the box end at once (the original goes on although they are thrown away),
// so do the figure's own points (their result is always 1), and points without any caster around skip the filter; tests against the border of the map only where the disc touches it.
#pragma METAL fp math_mode(safe)
struct T1 { sampler s0, cube_s0; ulong meta_s0; sampler s1, cube_s1; ulong meta_s1; sampler s2, cube_s2; ulong meta_s2; texture2d<float> t0; ulong meta_t0; texture2d<float> t1; ulong meta_t1;
  texture2d<float> t2; ulong meta_t2; texture2d<uint, access::read> t3; ulong meta_t3; depth2d<float> t4; ulong meta_t4; };
struct T0 { constant float4 *cb0, *cb1, *cb2, *cb3, *cb4; };
struct In { float4 reg1 [[user(reg1_0)]]; uint4 reg2 [[user(reg2_0), flat]]; };
constant float2 DIR[16] = { {1.0f, 0.0f}, {-0.737368882f, 0.67549032f}, {0.0874257237f, -0.996171057f}, {0.608438849f, 0.793600738f},
  {-0.984713495f, -0.174181953f}, {0.843755305f, -0.536728024f}, {-0.259604305f, 0.965715051f}, {-0.460907012f, -0.88744843f},
  {0.93932128f, 0.343038619f}, {-0.924345553f, 0.381556422f}, {0.423846006f, -0.905734301f}, {0.299283862f, 0.954164147f},
  {-0.865211189f, -0.501407564f}, {0.976675749f, -0.21471943f}, {-0.575129449f, 0.818062425f}, {-0.128510684f, -0.9917081f} };
constant float3 PCF[16] = { {0.176776692f, 0.0f, 0.176776692f}, {-0.225772202f, 0.206825837f, 0.306186229f}, {0.0345580503f, -0.393771201f, 0.395284712f}, {0.28457123f, 0.371172756f, 0.467707187f},
  {-0.522223175f, -0.0923739225f, 0.530330062f}, {0.494695395f, -0.314684719f, 0.586301982f}, {-0.165465921f, 0.615525007f, 0.637377441f}, {-0.315561473f, -0.60759443f, 0.684653223f},
  {0.684642136f, 0.25003019f, 0.728868961f}, {-0.712256074f, 0.29400897f, 0.770551741f}, {0.343354493f, -0.733728647f, 0.810092568f}, {0.253730237f, 0.808932006f, 0.847791255f},
  {-0.764745891f, -0.443185866f, 0.883883476f}, {0.897133946f, -0.197232395f, 0.918558657f}, {-0.547506928f, 0.778772235f, 0.95197165f}, {-0.126486763f, -0.976089656f, 0.984250963f} }; // sqrt(i / 16 + 1 / 32) times the direction, and that radius
template <typename T> static T inverse(T b) { // the chip's quick 1 / b
#pragma METAL fp math_mode(relaxed)
  return 1 / b; }
template <typename T> static T div(T a, T b) { return a * inverse(b); } // the product by strict rules: else a / (b / c) becomes (a * c) / b, and that rounds differently
// a / sqrt(b) is written a * precise::rsqrt(b): the chip's compiler makes exactly that of the original (tested bit by bit; with the quick rsqrt 4% of the numbers are one step off)
static float bits(ulong m) { return as_type<float>(uint(m)); }
static float away(float v, float least) { float m = max(least, fabs(v)); return v >= 0 ? m : -m; } // not closer to 0 than this
fragment float4 ps_1ec3387c_99e49795ad7649086e51fcf2726a05df42cc17d3(float4 pos [[position]], In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &tb [[buffer(0)]]) {
  constant float4 *a = tb.cb0, *b = tb.cb1; const float E = -7.8431376e-06f; int i = int(in.reg2.x) + as_type<int>(tb.cb2[0].x); constant float4 *o = tb.cb4 + 7 * i;
  float2 uv = div(in.reg1.xy, in.reg1.ww) - a[193].xy; float d = t.t0.sample(t.s0, uv, bias(a[5].x + bits(t.meta_s0))).x;
  float2 clip = fma(uv, 2.0f, -1.0f); float4 w = fma(a[76], float4(d), fma(a[74], clip.xxxx, a[75] * -clip.yyyy)) + a[77]; float3 W = div(w.xyz, w.www);
  if (as_type<int>(a[176].w) != 0 && tb.cb3[3 * i + 2].x == 0) { // the small round planet laid out flat
    float R = a[175].y, top = a[176].y - R; float3 q = W - float3(a[176].x, top, a[176].z); float len = sqrt(dot(q, q)), h = sqrt(dot(q.xz, q.xz)), y = fabs(q.y), ra = div(h, y), m = div(1.0f, max(ra, 1.0f)) * min(ra, 1.0f), m2 = m * m;
    float po = fma(m2, fma(m2, fma(m2, fma(m2, 0.0208350997f, -0.0851330012f), 0.180141002f), -0.330299497f), 0.999866009f), an = fma(m, po, ra > 1 ? fma(m * po, -2.0f, 1.57079637f) : 0.0f) * 0.5f; an = y < 1.00000001e-10f ? 0.785398185f : an;
    float ta = div(sin(an), cos(an)), t2 = ta + ta, s = div(t2 * (len * (len + R)), fma(-R, t2, len * fma(ta, 2.0f, 2.0f))); float2 dir = h < 1.00000001e-10f ? float2(0) : q.xz * precise::rsqrt(dot(q.xz, q.xz)), g = fma(dir, float2(s), a[176].xz); W = float3(g.x, top + len, g.y); }
  uint mark = t.t3.read(uint2(min(a[186].zw - 1, max(uv * a[186].zw, 0.0f)))).y & 1;
  if (b[39].x == 1) { // away from the surface, against shadows of a surface on itself
    float3 e = t.t2.sample(t.s1, uv, bias(a[5].x + bits(t.meta_s1))).xyz; uint3 q = uint3(fma(e, 255.0f, 0.5f)); uint2 c = uint2(q.x | (q.z << 8 & 3840), q.y | (q.z << 4 & ~255u));
    float2 f = fma(float2(c), 0.000488400517f, -1.0f); float nz = 1 - fabs(f.x) - fabs(f.y), m = max(-nz, 0.0f); f = f + select(float2(-m), float2(m), !(f >= 0)); float3 n = float3(f, nz); n = rsqrt(dot(n, n)) * n; if (mark) n = float3(0, 1, 0);
    float3 L = a[138].xyz; float nl = dot(n, L), si = sqrt(max(fma(-nl, nl, 1.0f), 0.0f)), ta = div(si, max(nl, 0.0500000007f)), k = div(o[6].y, a[194].z * o[0].x) * 5; W = fma(n, float3(k * si * 3 * b[29].y), fma(L, float3(k * ta * 3 * b[29].x), W)); }
  w = fma(o[4], W.zzzz, fma(o[2], W.xxxx, W.yyyy * o[3])) + o[5]; float3 p = div(w.xyz, w.www); if (any(0.5f - fabs(p) < 0)) discard_fragment();
  if (any(0.5f - fabs(p) < 0)) return E;
  if (mark && int(fma(t.t1.sample(t.s0, uv, level(bits(t.meta_s0))).x, 31.0f, 0.5f)) == as_type<int>(o[6].x)) return float4(1, 0, 0, 0) + E; // the figure itself
  p += 0.5f; float2 size = o[0].xy, lo = o[0].zw, hi = size + lo, u = fma(p.xy, size, lo); float z = 1 - p.z;
  // the softness of the sun's first cascade, put into the units of this map
  float3 axis(o[2].z, o[3].z, o[4].z); float len = sqrt(dot(axis, axis)), sc = div(0.5f, away(o[6].y, 9.99999975e-05f)) * div((uint(max(b[39].y - 1, 0.0f)) ? 0.5f : 1.0f) * (fabs(b[33].w) * b[33].x), away(div(b[25].y, b[43].z), 9.99999997e-07f)) * precise::rsqrt(dot(axis, axis));
  float2 K = div(b[33].yz, float2(div(sc, max(b[33].x, 9.99999997e-07f)))); float scale = max(sc, 5.96046448e-08f), least = a[194].x * b[37].z, most = len * b[37].x, R = max(least, scale * min(most, 1 - z));
  float an = fract(52.9829178f * fract(dot(fma(float2(float(as_type<int>(a[158].x))), float2(2.08299994f, 4.8670001f), pos.xy), float2(0.0671105608f, 0.00583714992f)))) * 6.28318548f, co = cos(an), si = sin(an), sum = 0, found = 0, power = b[37].w, res = 1; float2 edge = fabs(R * size) * 1.001f;
#define RADIUS(i) exp2(log2(float(i) * 0.0625f) * power)
#define PLACE(v, r) fma(r * float2(fma(v.y, si, co * v.x), fma(v.x, -si, co * v.y)), size, u)
#define LOOK(i, TEST) { float r = RADIUS(i), dist = R * r, zb = fma(dist, dist < least ? K.x : K.y, z); float2 v = r * DIR[i], s = PLACE(v, R); float s0 = t.t4.sample(t.s0, s, level(bits(t.meta_s0))); bool ok = zb < s0 TEST; sum += ok ? s0 : 0.0f; found += ok ? 1.0f : 0.0f; }
#define FOUR(X, i, TEST) X(i, TEST) X(i + 1, TEST) X(i + 2, TEST) X(i + 3, TEST)
#define ALL(X, TEST) FOUR(X, 0, TEST) FOUR(X, 4, TEST) FOUR(X, 8, TEST) FOUR(X, 12, TEST)
  if (power > 0 && all(u - edge >= lo) && all(u + edge <= hi)) { ALL(LOOK, ) } else { ALL(LOOK, && !(any(s < lo) || any(hi < s))) }
  if (found > 0) { float pen = min(most, fabs(div(sum, found) - z) * 0.899999976f), Rf = scale * pen;
    if (least >= Rf) { // small: 3x3 tent in four reads
      float2 e = a[194].x * size, g = div(float2(1), e), q = floor(fma(u, g, 0.5f)), f = fma(u, g, -q); float4 h = f.xxyy + float4(0.5f, 1, 0.5f, 1); float2 sq = h.xz * h.xz, m1 = fma(sq, 0.5f, -f), lo1 = min(f, 0.0f), m2 = fma(-lo1, lo1, 1 - f), hi1 = max(f, 0.0f), m3 = fma(-hi1, hi1, h.yw);
      const float4 KK(0.444440007f, 0.444440007f, 0.444440007f, 0.222220004f); float4 wx = float4(m1.x, m2.x, m3.x, sq.x) * KK, wy = float4(m1.y, m2.y, m3.y, sq.y) * KK, gx = wx.ywyw + wx.xzxz, gy = wy.yyww + wy.xxzz;
      float2 ox = e.x * (div(wx.yw, gx.zw) + float2(-1.5f, 0.5f)), oy = e.y * (div(wy.yw, gy.yw) + float2(-1.5f, 0.5f)); float4 A = fma(q.xyxy, e.xyxy, float4(ox.x, oy.x, ox.y, oy.x)), B = fma(q.xyxy, e.xyxy, float4(ox.x, oy.y, ox.y, oy.y)), ww = gx * gy;
      float r0 = t.t4.sample_compare(t.s2, A.xy, z, level(0)), r1 = t.t4.sample_compare(t.s2, A.zw, z, level(0)), r2 = t.t4.sample_compare(t.s2, B.xy, z, level(0)), r3 = t.t4.sample_compare(t.s2, B.zw, z, level(0)); res = fma(ww.w, r3, fma(ww.z, r2, fma(ww.x, r0, r1 * ww.y))); }
    else { float cap = min(len * b[37].y, pen * 0.25f), Rm = max(least, Rf), got = 0; sum = 0; edge = fabs(Rm * size) * 1.001f;
#define SUM(i, TEST) { float2 s = PLACE(PCF[i].xy, Rm); TEST { sum += t.t4.sample_compare(t.s2, s, z + min(cap, Rf * PCF[i].z * K.x), level(0)); got += 1; } }
      if (all(u - edge >= lo) && all(u + edge <= hi)) { ALL(SUM, ) got = 16; } else { ALL(SUM, if (!(any(s < lo) || any(hi < s)))) }
      res = got > 0 ? div(sum, got) : 1.0f; } }
  float shadow = fma(res, b[42].x, 1 - b[42].x); float3 f = W - a[14].xyz; float fade = saturate(fma(dot(f, f), a[192].x, a[192].y)); return float4(fma(fade, 1 - shadow, shadow), mark ? 0 : 1, 0, 0) + E;
}
