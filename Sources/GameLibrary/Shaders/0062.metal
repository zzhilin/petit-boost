// replaces ps_6c818341_a2248a63337e691a2cb3a78ba45cd146c8431100
// How far every pixel has moved since the last frame, from its depth and the two cameras. The world is drawn round: a place is first put back on the flat map,
// then bent again around where the player was one frame ago. The way onto the flat map uses one polynomial for tan(atan(x) / 2) instead of atan, sin and cos; it contains
// the small error of the game's own atan polynomial. Three things stay exactly as the game works them out, because their last digit is multiplied by the radius of the
// world and moves near ground in the picture: the place of the pixel, the length "len" and the cosine of the way back. With a still camera in the flat world the result
// is bit for bit the untouched game's.
struct T1 { sampler s0, c0; ulong m0; texture2d<float> depth; ulong n0; };
struct T0 { constant float4 *cb0, *cb1; };
// a = atan(e) as the game approximates it, e in 0..1: tan(a / 2) / e and tan(a) / e, x = e * e
static float half1(float x) { return fma(fma(fma(fma(fma(fma(fma(0.000371891302f, x, -0.00245021964f), x, 0.0088341589f), x, -0.00899555746f), x, -0.0129388418f), x, 0.0529660496f), x, -0.123500216f), x, 0.499933007f); }
static float full1(float x) { return fma(fma(fma(fma(fma(fma(fma(-0.00101768089f, x, 0.00553769142f), x, 0.00587921313f), x, -0.0345886246f), x, 0.038321035f), x, -0.0168768588f), x, 0.00290211455f), x, 0.999865992f); }
static float3 unbend(float3 q, float4 w) { // round -> flat, w: radius and the player's place
  float R = w.x, cy = w.z - R; float3 v = q - float3(w.y, cy, w.w); float s2 = dot(v.xz, v.xz), up = fabs(v.y), rs = rsqrt(max(s2, 1e-20f)), side = s2 * rs, len = sqrt(dot(v, v));
  float e = min(side, up) / max(max(side, up), 1e-20f), h = e * half1(e * e), n = side > up ? 1 - h : h, m = side > up ? 1 + h : 1; // n / m = tan(half the angle)
  float k = n * (len + R) * len / fma(n, len - R, m * len); return float3(fma(v.x * rs, k, w.y), cy + len, fma(v.z * rs, k, w.w)); }
static float3 bend(float3 p, float4 w) { // flat -> round, w: the player's place one frame ago and the radius
  float R = w.w, cy = w.y - R, v = p.y - cy; if (!(v >= 0)) return float3(w.x, cy, w.z);
  float2 g = p.xz - w.xz; float s2 = dot(g, g), rs = rsqrt(max(s2, 1e-20f)), dist = s2 * rs, t = max(v, R * 0.2f);
  float a = min(dist / fma(fma(min(dist / max(t, 0.00048828125f), 1.0f), -0.5f, 0.5f), t - R, R), 3.0f) * 0.5f, e = a > 1 ? 1 / a : a, x = e * e, at = e * fma(fma(fma(fma(0.0208351f, x, -0.085133f), x, 0.180141f), x, -0.3302995f), x, 0.999866f), an = 2 * (a > 1 ? 1.5707964f - at : at);
  if (dist < 0.00048828125f) an = 0; return float3(fma(g.x * rs, sin(an) * t, w.x), fma(cos(an), t, cy), fma(g.y * rs, sin(an) * t, w.z)); }
fragment float4 ps_6c818341_a2248a63337e691a2cb3a78ba45cd146c8431100(float4 at [[position]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  constant float4 *cb = c.cb0; float d = t.depth.sample(t.s0, at.xy / cb[4].xy, bias(cb[5].x + as_type<float>(uint(t.m0)))).x; bool ball = as_type<uint>(cb[130].x) == 1;
  float2 nd = fma(at.xy / cb[4].xy, 2.0f, -1.0f); float4 h = fma(cb[76], d, fma(cb[74], nd.x, cb[75] * -nd.y)) + cb[77]; float3 q = h.xyz / h.w, p = q;
  if (ball && d != 0) { if (c.cb1[44].x == 0) p = unbend(q, cb[129]); p = bend(p, cb[134]); }
  float3 a = fma(cb[87].xyw, q.z, fma(cb[85].xyw, q.x, q.y * cb[86].xyw)) + cb[88].xyw, b = fma(cb[83].xyw, p.z, fma(cb[81].xyw, p.x, p.y * cb[82].xyw)) + cb[84].xyw;
  float2 m = (a.xy / a.z - b.xy / b.z) * float2(0.5f, -0.5f); if (ball && dot(m, m) < 0.00016f * 0.00016f) m = 0;
  return float4(fma(m, 0.5f, 0.5f), 0, 0);
}
