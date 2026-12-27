// replaces ps_911d9a29_99e49795ad7649086e51fcf2726a05df42cc17d3
// Sun shadows with soft edges: look for casters around the point (16 reads), then filter with a radius that follows from their distance.
// Same operations as the original in the same order. What is saved: a point without any caster around is lit, its filter reads are skipped;
// tests that every read lies in its tile only where the disc touches the border; numbers that are the same for all pixels once per draw.
#pragma METAL fp math_mode(safe)
struct T1 { sampler s0, cube_s0; ulong meta_s0; sampler s1, cube_s1; ulong meta_s1; sampler s2, cube_s2; ulong meta_s2; sampler s3, cube_s3; ulong meta_s3;
  depth2d<float> t0; ulong meta_t0; texture2d<float> t1; ulong meta_t1; texture2d<uint, access::read> t2; ulong meta_t2; texture2d<float> t3; ulong meta_t3; texture2d<float> t4; ulong meta_t4; };
struct T0 { constant float4 *cb0, *cb1, *cb2, *cb3; };
struct In { float4 reg1 [[user(reg1_0)]]; };
constant float2 DIR[16] = { {1.0f, 0.0f}, {-0.737368882f, 0.67549032f}, {0.0874257237f, -0.996171057f}, {0.608438849f, 0.793600738f},
  {-0.984713495f, -0.174181953f}, {0.843755305f, -0.536728024f}, {-0.259604305f, 0.965715051f}, {-0.460907012f, -0.88744843f},
  {0.93932128f, 0.343038619f}, {-0.924345553f, 0.381556422f}, {0.423846006f, -0.905734301f}, {0.299283862f, 0.954164147f},
  {-0.865211189f, -0.501407564f}, {0.976675749f, -0.21471943f}, {-0.575129449f, 0.818062425f}, {-0.128510684f, -0.9917081f} };
constant float3 PCF[16] = { {0.176776692f, 0.0f, 0.176776692f}, {-0.225772202f, 0.206825837f, 0.306186229f}, {0.0345580503f, -0.393771201f, 0.395284712f}, {0.28457123f, 0.371172756f, 0.467707187f},
  {-0.522223175f, -0.0923739225f, 0.530330062f}, {0.494695395f, -0.314684719f, 0.586301982f}, {-0.165465921f, 0.615525007f, 0.637377441f}, {-0.315561473f, -0.60759443f, 0.684653223f},
  {0.684642136f, 0.25003019f, 0.728868961f}, {-0.712256074f, 0.29400897f, 0.770551741f}, {0.343354493f, -0.733728647f, 0.810092568f}, {0.253730237f, 0.808932006f, 0.847791255f},
  {-0.764745891f, -0.443185866f, 0.883883476f}, {0.897133946f, -0.197232395f, 0.918558657f}, {-0.547506928f, 0.778772235f, 0.95197165f}, {-0.126486763f, -0.976089656f, 0.984250963f} }; // sqrt(i / 16 + 1 / 32) times the direction, and that radius
constant float2 TILE[10] = { {0, 0}, {0, 0}, {0.5f, 0}, {0, 0}, {0.5f, 0}, {0, 0.5f}, {0, 0}, {0.5f, 0}, {0, 0.5f}, {0.5f, 0.5f} }; // corners of the tiles for 1, 2, 3 and 4 cascades
constant int FIRST[4] = { 0, 1, 3, 6 };
constant float4 ONE[4] = { {1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {0, 0, 0, 1} };
template <typename T> static T inverse(T b) { // the chip's quick 1 / b
#pragma METAL fp math_mode(relaxed)
  return 1 / b; }
template <typename T> static T div(T a, T b) { return a * inverse(b); } // the product by strict rules: else a / (b / c) becomes (a * c) / b, and that rounds differently
// a / sqrt(b) is written a * precise::rsqrt(b): the chip's compiler makes exactly that of the original (tested bit by bit; with the quick rsqrt 4% of the numbers are one step off)
static float bits(ulong m) { return as_type<float>(uint(m)); }
static float dither(float2 p, float frame) { return fract(52.9829178f * fract(dot(fma(float2(frame), float2(2.08299994f, 4.8670001f), p), float2(0.0671105608f, 0.00583714992f)))); }
static float cloudOf(constant T1 &t, constant float4 *a, constant float4 *d, float3 W) {
  float3 m(d[0].x, d[1].x, d[2].x); float2 uv = div(W.xz, float2(2.0f * precise::rsqrt(dot(m, m)))) - a[174].zw;
  float3 k = fma(a[187].www, t.t3.sample(t.s3, uv, bias(a[5].x + bits(t.meta_s3))).xyz - 1, 1.0f); float s = a[154].z;
  float x = s <= 1 ? fma(saturate(s), k.y - k.x, k.x) : fma(saturate(s - 1), k.z - k.y, k.y), e = saturate(a[151].w), lo = a[151].z - e, hi = e + a[151].z;
  float v = saturate(div(1.0f, hi - lo) * ((1 - x) - lo)); return fma(a[151].y, min(v * v * fma(v, -2.0f, 3.0f), 1.0f) - 1, 1.0f);
}
static float3 moved(constant float4 *a, constant float4 *b, int c, float3 W, float3 n) { // away from the surface, against shadows of a surface on itself
  float3 L = a[138].xyz; float nl = dot(n, L), si = sqrt(max(fma(-nl, nl, 1.0f), 0.0f)), ta = div(si, max(nl, 0.0500000007f)), k = b[29 + c].z * 5;
  return fma(n, float3(k * si * 3 * b[29 + c].y), fma(L, float3(ta * k * 3 * b[29 + c].x), W)); }
static float3 toMap(constant float4 *b, int c, float3 W) { return fma(b[4 * c + 2].xyz, W.zzz, fma(b[4 * c].xyz, W.xxx, W.yyy * b[4 * c + 1].xyz)) + b[4 * c + 3].xyz; }
fragment float4 ps_911d9a29_99e49795ad7649086e51fcf2726a05df42cc17d3(float4 pos [[position]], In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &tb [[buffer(0)]]) {
  constant float4 *a = tb.cb0, *b = tb.cb1; const float E = -7.8431376e-06f;
  float2 uv = in.reg1.xy - a[190].xy; float d = t.t1.sample(t.s0, uv, bias(a[5].x + bits(t.meta_s0))).x; if (d == 0) return 1 + E;
  float2 clip = fma(uv, 2.0f, -1.0f); float4 p = fma(a[193], float4(d), fma(a[191], clip.xxxx, a[192] * -clip.yyyy)) + a[194]; float3 W = div(p.xyz, p.www);
  if (as_type<int>(a[179].x) != 0 && tb.cb2[44].x == 0) { // the small round planet laid out flat
    float R = a[178].x, top = a[178].z - R; float3 q = W - float3(a[178].y, top, a[178].w); float len = sqrt(dot(q, q)), h = sqrt(dot(q.xz, q.xz)), y = fabs(q.y), ra = div(h, y), m = min(ra, 1.0f) * div(1.0f, max(ra, 1.0f)), m2 = m * m;
    float po = fma(m2, fma(m2, fma(m2, fma(m2, 0.0208350997f, -0.0851330012f), 0.180141002f), -0.330299497f), 0.999866009f), an = fma(m, po, ra > 1 ? fma(m * po, -2.0f, 1.57079637f) : 0.0f) * 0.5f; an = y < 1.00000001e-10f ? 0.785398185f : an;
    float ta = div(sin(an), cos(an)), t2 = ta + ta, s = div(t2 * (len * (len + R)), fma(-R, t2, len * fma(ta, 2.0f, 2.0f))); float2 dir = h < 1.00000001e-10f ? float2(0) : q.xz * precise::rsqrt(dot(q.xz, q.xz)), g = fma(dir, float2(s), a[178].yw); W = float3(g.x, top + len, g.y); }
  float cloud = tb.cb3[11].y != -1 ? cloudOf(t, a, tb.cb3, W) : 1.0f;
  bool offset = b[39].x == 1; float3 n = 0;
  if (offset) { uint st = t.t2.read(uint2(uv * a[177].zw)).y & 1; float3 e = t.t4.sample(t.s1, uv, bias(a[5].x + bits(t.meta_s1))).xyz; uint3 q = uint3(fma(e, 255.0f, 0.5f)); uint2 o = uint2(q.x | (q.z << 8 & 3840), q.y | (q.z << 4 & ~255u));
    float2 f = fma(float2(o), 0.000488400517f, -1.0f); float nz = 1 - fabs(f.x) - fabs(f.y), m = max(-nz, 0.0f); f = select(float2(-m), float2(m), !(f >= 0)) + f; n = float3(f, nz); n = rsqrt(dot(n, n)) * n; if (st) n = float3(0, 1, 0); }
  // which cascade: the first sphere around the point, in its outer zone by dithering also the next one
  float3 v0 = W - b[20].xyz, v1 = W - b[21].xyz, v2 = W - b[22].xyz, v3 = W - b[23].xyz; float4 d2(dot(v0, v0), dot(v1, v1), dot(v2, v2), dot(v3, v3)), far2 = b[24]; bool4 is = d2 < far2;
  float fc = b[39].y; int c = fc != 1 ? 4 - ((is.x ? 4 : 0) + (is.y && !is.x ? 3 : 0) + (is.z && !is.y ? 2 : 0) + (is.w && !is.z ? 1 : 0)) : 0, count = int(fc), k0 = clamp(count - 1, 0, 3); float2 size(k0 ? 0.5f : 1.0f, k0 && count != 2 ? 0.5f : 1.0f);
  float bl = min(max(a[176].x, 0.0f), 0.200000003f);
  if (!(bl <= 0) && count >= 2 && count <= 4 && c >= 0 && c < count - 1) { float s = 1 - bl, ss = s * -s, r2 = dot(far2, ONE[c]), over = fma(ss, r2, dot(d2, ONE[c])), frame = fabs(a[176].y) < INFINITY ? trunc(a[176].y) : NAN;
    if (!(over <= 0) || !(fabs(frame) < INFINITY)) { float x = saturate(div(over, max(max(r2 * 9.99999997e-07f, 1e-30f), fma(ss, r2, r2)))), sm = fma(-x, 2.0f, 3.0f) * (x * x);
      if (!(dither(trunc(pos.xy) + float2(37, 17), frame) >= sm) && !(dot(d2, ONE[c + 1]) >= dot(far2, ONE[c + 1]))) { float3 u = toMap(b, c + 1, offset ? moved(a, b, c + 1, W, n) : W); float2 lo = TILE[c + 1 + count * (count - 1) / 2], e = b[43].xy;
        if (all(fma(e, 4.0f, lo) < u.xy) && all(fma(-e, 4.0f, lo + size) > u.xy) && u.z > 0 && u.z < 1) c++; } } }
  float shadow = 1;
  if (c >= 0 && c < count && c <= 3) {
    float3 u = toMap(b, c, offset ? moved(a, b, c, W, n) : W); float z = u.z; float2 lo = TILE[c + FIRST[k0]], hi = size + lo; constant float4 &K = b[33 + c]; float scale = max(5.96046448e-08f, K.x), least = b[37].z * b[43].x, most = b[37].x * fabs(K.w), R = max(least, scale * min(most, 1 - z));
    float an = dither(trunc(pos.xy), float(as_type<int>(a[158].x))) * 6.28318548f, co = cos(an), si = sin(an), sum = 0, found = 0, power = b[37].w, res = 1; float2 edge = fabs(R) * size * 1.001f;
#define RADIUS(i) exp2(log2(float(i) * 0.0625f) * power)
#define PLACE(v, r) fma(r * float2(fma(v.y, si, co * v.x), fma(v.x, -si, co * v.y)), size, u.xy)
#define LOOK(i, TEST) { float r = RADIUS(i), dist = R * r, zb = fma(dist, dist < least ? K.y : K.z, z); float2 v = r * DIR[i], s = PLACE(v, R); float s0 = t.t0.sample(t.s0, s, level(bits(t.meta_s0))); bool ok = zb < s0 TEST; sum += ok ? s0 : 0.0f; found += ok ? 1.0f : 0.0f; }
#define FOUR(X, i, TEST) X(i, TEST) X(i + 1, TEST) X(i + 2, TEST) X(i + 3, TEST)
#define ALL(X, TEST) FOUR(X, 0, TEST) FOUR(X, 4, TEST) FOUR(X, 8, TEST) FOUR(X, 12, TEST)
    if (power > 0 && all(u.xy - edge >= lo) && all(u.xy + edge <= hi)) { ALL(LOOK, ) } else { ALL(LOOK, && !(any(s < lo) || any(hi < s))) }
    if (found > 0) { float pen = min(most, fabs(div(sum, found) - z) * 0.899999976f), Rf = scale * pen;
      if (least >= Rf) { // small: 3x3 tent in four reads
        float2 e = b[43].x * size, g = div(float2(1), e), q = floor(fma(u.xy, g, 0.5f)), f = fma(u.xy, g, -q); float4 h = f.xxyy + float4(0.5f, 1, 0.5f, 1); float2 sq = h.xz * h.xz, m1 = fma(sq, 0.5f, -f), lo1 = min(f, 0.0f), m2 = fma(-lo1, lo1, 1 - f), hi1 = max(f, 0.0f), m3 = fma(-hi1, hi1, h.yw);
        const float4 KK(0.444440007f, 0.444440007f, 0.444440007f, 0.222220004f); float4 wx = float4(m1.x, m2.x, m3.x, sq.x) * KK, wy = float4(m1.y, m2.y, m3.y, sq.y) * KK, gx = wx.ywyw + wx.xzxz, gy = wy.yyww + wy.xxzz;
        float2 ox = e.x * (div(wx.yw, gx.zw) + float2(-1.5f, 0.5f)), oy = e.y * (div(wy.yw, gy.yw) + float2(-1.5f, 0.5f)); float4 A = fma(q.xyxy, e.xyxy, float4(ox.x, oy.x, ox.y, oy.x)), B = fma(q.xyxy, e.xyxy, float4(ox.x, oy.y, ox.y, oy.y)), ww = gx * gy;
        float r0 = t.t0.sample_compare(t.s2, A.xy, z, level(0)), r1 = t.t0.sample_compare(t.s2, A.zw, z, level(0)), r2 = t.t0.sample_compare(t.s2, B.xy, z, level(0)), r3 = t.t0.sample_compare(t.s2, B.zw, z, level(0)); res = fma(ww.w, r3, fma(ww.z, r2, fma(ww.x, r0, r1 * ww.y))); }
      else { float cap = min(pen * 0.25f, b[37].y * fabs(K.w)), Rm = max(least, Rf), got = 0; sum = 0; edge = fabs(Rm) * size * 1.001f;
#define SUM(i, TEST) { float2 s = PLACE(PCF[i].xy, Rm); TEST { sum += t.t0.sample_compare(t.s2, s, z + min(cap, Rf * PCF[i].z * K.y), level(0)); got += 1; } }
        if (all(u.xy - edge >= lo) && all(u.xy + edge <= hi)) { ALL(SUM, ) got = 16; } else { ALL(SUM, if (!(any(s < lo) || any(hi < s)))) }
        res = got > 0 ? div(sum, got) : 1.0f; } }
    shadow = fma(res, b[42].x, 1 - b[42].x); if (z <= 0 || z >= 1) shadow = 1;
  }
  float3 f = W - a[14].xyz; float fade = saturate(fma(dot(f, f), b[42].z, b[42].w)); return float4(min(fma(fade, 1 - shadow, shadow), cloud) + E, 1 + E, 0, 0);
}
