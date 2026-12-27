// replaces ps_3cc9b547_99e49795ad7649086e51fcf2726a05df42cc17d3
// Brings the half-width shadows to full width: of the two neighbours in the row, the one whose surface lies closer to the pixel's counts more.
// Where both neighbours have the same shadow the weights cancel each other and nothing has to be compared: that is nearly everywhere.
#pragma METAL fp math_mode(safe)
struct T1 { sampler s0, cube_s0; ulong meta_s0; texture2d<float> t0; ulong meta_t0; texture2d<float> t1; ulong meta_t1; texture2d<uint, access::read> t2; ulong meta_t2; };
struct T0 { constant float4 *cb0; };
struct In { float4 reg1 [[user(reg1_0)]]; };
template <typename T> static T div(T a, T b) {
#pragma METAL fp math_mode(relaxed)
  return a / b; }
static float bits(ulong m) { return as_type<float>(uint(m)); }
fragment float4 ps_3cc9b547_99e49795ad7649086e51fcf2726a05df42cc17d3(float4 pos [[position]], In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &tb [[buffer(0)]]) {
  constant float4 *a = tb.cb0; const float E = -7.8431376e-06f; float more = a[5].x + bits(t.meta_s0);
  float2 ratio = div(a[189].zw, a[188].zw); int2 cell = int2(floor(div(pos.xy, ratio))); uint2 left = uint2(cell), right = uint2(min(int(a[188].z) - 1, cell.x + 1), cell.y);
  auto depth = [&](float2 at) { return t.t1.sample(t.s0, at, bias(more)).x; };
  float d = depth(in.reg1.xy); if (d == 0) return 1 + E; // the sky first, like the original: it needs no shadow at all
  float s0 = t.t0.read(left).x, s1 = t.t0.read(right).x; if (quad_all(s0 == s1)) return s0 + E;
  int2 q = max(int2(rint(ratio)), 1); float2 p = float2(q * cell) + 0.5f, u = p * a[189].xy; float d0 = depth(u), d1 = depth(float2(fma(p.x, a[189].x, a[188].x), u.y)); uint mark = t.t2.read(uint2(pos.xy)).y & 1; float2 s(t.t0.read(left).y, t.t0.read(right).y);
  float2 away = max(fabs(div(float2(1), fma(a[17].z, float2(d0, d1), a[17].w)) - div(1.0f, fma(a[17].z, d, a[17].w))), 0.00048828125f), w = max(div(select(float2(0), float2(1), mark ? s == 0 : s > 0), away), 0.00048828125f);
  int x = int(floor(pos.x)); uint r = uint(max(x, -x)) % uint(q.x); float f = div(float(x < 0 ? -int(r) : int(r)) + 0.5f, float(q.x)), l = w.x * s0;
  return div(fma(f, fma(s1, w.y, -l), l), fma(f, w.y - w.x, w.x)) + E;
}
