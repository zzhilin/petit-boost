// replaces ps_ff2cb12d_09294cb027c6533290aba4a0ddbac736ab3dd05e
// The lighting of the whole picture from the material pictures: sun, lamps, light from around, reflections, and a bright edge around things that stand far in
// front of what is behind them (one edge for the sun, one for the lamps).
// Same result as the original (rounding aside), less work:
// - All pictures are read side by side before anything is worked out, so the chip waits once. The original reads some of them inside small branches; a branch
//   that decides about a single read costs more than the read. The edge's profile is read once instead of twice.
// - Left out is what the original multiplies by 0: the sun's edge where no sun arrives, everything about lamps where no lamp shines. The products themselves stay:
//   0 * infinite is no number, and for such a pixel the original leaves out all light.
// - The way back from the round world to the flat map (an atan, its sine and its cosine) is one quotient of two polynomials.
struct T1 { sampler s0, c0; ulong m0; sampler s1, c1; ulong m1; sampler s2, c2; ulong m2; sampler s3, c3; ulong m3; device const uint *t0; ulong n0;
  texture2d<float> ao; ulong n1; texture2d<float> shadow; ulong n2; texture2d<float> depth; ulong n3; texture2d<float> profile; ulong n4; texture2d<float> table; ulong n5; texture2d<float> around; ulong n6;
  texture2d<float> mirror; ulong n7; texture2d<float> base; ulong n8; texture2d<float> mat; ulong n9; texture2d<float> normal; ulong n10; texture2d<float> lamps; ulong n11; texture2d<float> lampDir; ulong n12; };
struct T0 { constant float4 *cb0, *cb1; };
struct In { float4 a [[user(reg1_0)]]; };
#define TINY 0.00048828125f
static float low(ulong m) { return as_type<float>(uint(m)); }
static float3 unfold(float2 f, float z, float k) { return float3(f + select(float2(-k), float2(k), !(f >= 0)), z); }
// a = atan(e) as the game approximates it, e in 0..1: tan(a / 2) / e, x = e * e; then round -> flat, w: radius and the player's place
static float half1(float x) { return fma(fma(fma(fma(fma(fma(fma(0.000371891302f, x, -0.00245021964f), x, 0.0088341589f), x, -0.00899555746f), x, -0.0129388418f), x, 0.0529660496f), x, -0.123500216f), x, 0.499933007f); }
static float3 unbend(float3 place, float iw, float4 w) { float R = w.x, cy = w.z - R; float3 v = fma(place, iw, -float3(w.y, cy, w.w)); float s2 = dot(v.xz, v.xz), up = fabs(v.y), rs = rsqrt(max(s2, 1e-20f)), side = s2 * rs, len = sqrt(dot(v, v));
  float e = min(side, up) / max(max(side, up), 1e-20f), h = e * half1(e * e), n = side > up ? 1 - h : h, m = side > up ? 1 + h : 1; // n / m = tan(half the angle)
  float k = n * (len + R) * len / fma(n, len - R, m * len); return float3(fma(v.x * rs, k, w.y), cy + len, fma(v.z * rs, k, w.w)); }
// highlight: D * V, and the share of the edge colour
static float3 shine(float NH, float NL, float NV, float VH, float x, float3 F) { float a = x * x, a2 = a * a, e = 1 - VH, e2 = e * e, e4 = e2 * e2, k = fma(fma(NH, a2, -NH), NH, 1.0f), r = fma(-x, x, 1.0f);
  return fma(float3(saturate(F.y * 50)), float3(e * e4), F * fma(-e4, e, 1.0f)) * (a2 * 0.5f / (max(fma(NL, fma(NV, r, a), NV * fma(NL, r, a)), TINY) * (k * k * 3.1415927f))); }
// brightness of the edge that light from direction L (V * L = VL) makes at this place: strong where the depth a little further toward the light lies far behind
static float edge(constant T1 &t, constant float4 *cb, float2 uv, float dist, float3 L, float VL, float3 p /* thickness, strength, width */) {
  float gain = (p.y + p.y) * fma(saturate((fma(VL, 0.5f, 0.5f) - cb[139].y) / (cb[139].z - cb[139].y)), cb[139].x - cb[138].w, cb[138].w), px = cb[28].y / (cb[114].w * dist), thin = p.x * p.x, wide = p.z * p.z;
  if (!(cb[138].x > TINY) || !(px > TINY) || !(gain > TINY && wide > TINY)) return 0;
  float2 off = (px * wide * 0.5f * cb[138].z) * fma(cb[37].xy, L.z, fma(cb[35].xy, L.x, L.y * cb[36].xy));
  float behind = 1 / fma(cb[17].z, t.depth.sample(t.s3, fma(off, cb[114].zw, uv), bias(cb[5].x + low(t.m3))).x, cb[17].w) - dist;
  return saturate(fma(saturate(fma(-thin, 25.0f, behind) / (thin * 50)), 20.0f, -4.0f)) * gain * cb[138].x; }
fragment float4 ps_ff2cb12d_09294cb027c6533290aba4a0ddbac736ab3dd05e(In in [[stage_in]], float4 at [[position]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  constant float4 *cb = c.cb0; float2 uv = in.a.xy / in.a.z; float b0 = low(t.m0), b1 = low(t.m1), d = t.depth.sample(t.s0, uv, level(b0)).x;
  if (d == 0) return float4(0, 0, 0, 1);
  float4 base = t.base.sample(t.s0, uv, level(b0)), mat = t.mat.sample(t.s0, uv, level(b0)), nor = t.normal.sample(t.s0, uv, level(b0)), dirs = t.lampDir.sample(t.s0, uv, level(b0));
  float occ = t.ao.sample(t.s2, uv, bias(cb[5].x + low(t.m2)), min_lod_clamp(low(t.n1))).x; // the limit keeps this read behind the return above, as in the original
  float3 lamp = t.lamps.sample(t.s1, uv, level(b1)).xyz, sky = t.around.sample(t.s1, uv, level(b1)).xyz, mir = t.mirror.sample(t.s1, uv, level(b1)).xyz;
  float s = t.shadow.sample(t.s0, uv, bias(cb[5].x + b0)).x;
  uint4 q = uint4(fma(nor, 255.0f, 0.5f)); uint kind = uint(fma(base.w, 255.0f, 0.5f)), model = kind >> 4 & 15;
  float2 f = fma(float2(q.xy | uint2(q.z << 8 & 3840, q.z << 4 & ~255u)), 0.0004884005f, -1.0f); float nz = 1 - (fabs(f.x) + fabs(f.y)); float3 N = unfold(f, nz, max(-nz, 0.0f)); N = rsqrt(dot(N, N)) * N;
  bool skin = model == 1, leaf = model == 0 && (kind & 4) != 0; uint id = q.w & 7; float amount = float(q.w >> 3 & 31) * 0.032258064f, metal = skin ? 0 : mat.y, curve = skin ? mat.y : 1, rough = max(mat.x, 0.045f);
  float3 body = (1 - metal) * base.xyz, F = fma(metal, fma(-mat.z, 0.08f, base.xyz), mat.z * 0.08f);
  float4 h = fma(cb[123], d, fma(cb[121], at.x, at.y * cb[122])) + cb[124]; float iw = 1 / h.w; float3 p = iw * h.xyz;
  if (as_type<uint>(cb[173].x) != 0 && c.cb1[44].x == 0) { // the world is drawn round: where would this place be on the flat map?
    p = unbend(h.xyz, iw, cb[172]); }
  float3 V = cb[14].xyz - p; V = rsqrt(dot(V, V)) * V; if (cb[18].w != 0) V = float3(cb[58].z, cb[59].z, cb[60].z);
  uint many = uint(t.n0); float3 L = float3(many >= 4 ? as_type<float>(t.t0[0]) : 0, many > 7 ? as_type<float>(t.t0[1]) : 0, many > 11 ? as_type<float>(t.t0[2]) : 0), sun = float3(many > 19 ? as_type<float>(t.t0[4]) : 0, many > 23 ? as_type<float>(t.t0[5]) : 0, many > 27 ? as_type<float>(t.t0[6]) : 0);
  float open = skin ? fma(amount, occ, -amount) + 1 : occ, dist = 1 / fma(cb[17].z, d, cb[17].w), NVs = dot(N, V), NV = min(fabs(NVs) + TINY, 1.0f), NVc = saturate(NVs);
  float3 lit = 0, glow = 0; bool edges = cb[154].x == 0 && id != 1;
  if (!all(sun < TINY) && !(s < TINY && curve > 0.99f && !leaf)) {
    float3 l = any(cb[130].xyz != 0) && as_type<uint>(cb[130].w) != 0 ? cb[130].xyz : L; float nl = dot(N, l), NL = saturate(nl), k = s * NL;
    { float VL = dot(V, l), n = rsqrt(max(fma(VL, 2.0f, 2.0f), TINY)), a = min(rough, 1.0f); float3 E = k * sun, o = body * 0.31830987f, hi = min(shine(saturate(n * (nl + NVs)), NL, NV, saturate(fma(n, VL, n)), a, F), 128.0f);
      hi = select(hi, fma((NL + 1) * (amount * amount), 12.0f, hi), leaf && amount * amount > TINY);
      if (skin) { float w = saturate(fma(-VL, 0.7f, 0.7f)), thin = 1 - curve, u = saturate(thin), x = sqrt(u * (u * u)); float3 m = fma(-curve, curve, 1.0f) * float3(0.5f, 0.0325f, 0.0275f); float bright = dot(body, float3(0.2126729f, 0.7151522f, 0.072175f)) * dot(sun, float3(0.2126729f, 0.7151522f, 0.072175f)), y = fabs(nl), z = fma(1 - y, m.x, y);
        float3 through = saturate(fma(saturate(-nl) * float3(m.y, m.z, 0), saturate(bright), o)) * sun; through *= (1 - fma(m.x, exp2(log2(NL) * 2.2f) - NL, NL)) * fma(fma(-z, 0.4f, 1.0f), s, z * 0.4f);
        glow = through * saturate(fma(thin, fma(-w, 0.5f, w + 0.5f), curve) * (saturate(fma(1 - x, fma(dot(N, -l), 0.5f, 0.5f), x)) * m.x)); }
      lit = (leaf ? fma(fma(-NL, s, 1.0f), 0.12f, k) * (o * sun) : E * o); lit += E * hi; } }
  bool shines = any(lamp != 0), sunny = s != 0 && any(sun != 0);
  float2 tab = t.table.sample(t.s1, float2(NVc, cb[15].x < 0 ? 1 - rough : rough), level(b1)).xy; float3 prof = t.profile.sample(t.s1, float2(saturate(dist * 0.01f), saturate((float(id + as_type<uint>(cb[208].y)) + 0.5f) * cb[207].y)), level(b1)).xzw;
  float3 rims = sun * ((edges && sunny ? edge(t, cb, uv, dist, L, dot(V, L), prof) : 0) * s * mat.w * open); // always multiplied out, see above
  float side = 0;
  if (shines) { uint4 u = uint4(fma(dirs, 255.0f, 0.5f)); float2 g = fma(float2(u.z >> 5 | u.x << 3, (u.z >> 2 & 7) | u.y << 3), 0.0009770396f, -1.0f); float gz = 1 - (fabs(g.x) + fabs(g.y)); float3 l = unfold(g, gz, saturate(-gz)); l = rsqrt(dot(l, l)) * l; l = rsqrt(max(dot(l, l), 6.1035156e-05f)) * l; float ln = rsqrt(dot(l, l)); float3 l1 = l; l = ln * l;
    float NL = saturate(dot(N, l)), focus = float(u.w & 31); float3 E = NL * lamp; lit = fma(body * E, 0.31830987f, lit);
    if (!(focus < 0.015136719f) || !(metal < TINY)) { float3 H = fma(l1, ln, V); H = rsqrt(dot(H, H)) * H; float z = focus * 0.032258064f, part = float((u.z << 3 & 24) | u.w >> 5) * 0.032258064f; if (focus > 0.031000003f) part *= fma(fma(-metal, rough, 1.0f), z, rough * metal) / z; lit += part * (E * min(shine(saturate(dot(N, H)), NL, NV, saturate(dot(V, H)), rough, F), 128.0f)); }
    if (edges) side = edge(t, cb, uv, dist, l, dot(V, l), prof); }
  rims = fma(lamp, side * mat.w * open, rims); if (cb[154].x == 0) rims *= fma(base.xyz, 0.9f, 0.1f);
  mir *= (fma(cb[209].z, saturate(exp2(log2(max(NVc + open, 0.0f)) * (rough * rough)) + open - 1), -cb[209].z) + 1) * fma(F, tab.x, saturate(F.y * 50) * tab.y);
  float3 all = fma(body * sky, fma(cb[209].y, min(mat.w, open), -cb[209].y) + 1, mir) + max(fma(-dot(rims, float3(0.3333f)), saturate(cb[138].y), rims + lit) + glow, 0.0f);
  return float4((cb[131].y > 0 && cb[154].x == 0 ? cb[131].y : 1.0f) * all, 1);
}
