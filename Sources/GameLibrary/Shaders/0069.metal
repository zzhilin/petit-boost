// replaces ps_a654a85f_883a5585e9d5244a6edd204127f5273fe7a69b63
// Last step of the reflections found on the screen: takes them from the copy that is as blurred as the surface is rough, and lets them fade where the mirrored ray comes back towards the eye.
// Where nothing was found (strength exactly 0) the result does not depend on the fading, so the full-size depth and normal are not read there: this half-size step spends nearly all its time on reading full-size images.
struct T1 { sampler s0, cube_s0; ulong meta_s0; sampler s1, cube_s1; ulong meta_s1; sampler s2, cube_s2; ulong meta_s2; sampler s3, cube_s3; ulong meta_s3; texture2d<float> t0; ulong meta_t0; texture2d<float> t1; ulong meta_t1; texture2d<float> t2; ulong meta_t2; texture2d<float> t3; ulong meta_t3; };
struct T0 { constant float4 *cb0; };
struct In { float4 a [[user(reg1_0)]]; float4 b [[user(reg1_2)]]; };
struct Out { float4 a [[color(0)]]; float4 b [[color(1)]]; };
static float lod(ulong m) { return as_type<float>(uint(m)); }
fragment Out ps_a654a85f_883a5585e9d5244a6edd204127f5273fe7a69b63(In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  constant float4 *cb = c.cb0; float2 uv = in.a.xy, at = in.b.zw, dx = dfdx(at), dy = dfdy(at); Out o;
  float rough = saturate(t.t2.sample(t.s0, uv, bias(cb[44].x + lod(t.meta_s0)), min_lod_clamp(lod(t.meta_t2))).x); float4 c1 = t.t1.sample(t.s2, uv, level(rough * cb[191].w + lod(t.meta_s2)));
  // (a normal image with smaller copies, or one read with a bias, is read here, like in the original: the chip's exact choice cannot be repeated inside a branch)
  bool single = t.t3.get_num_mip_levels() == 1 && lod(t.meta_s3) == 0; float3 e = 0; if (!single) e = t.t3.sample(t.s3, at, bias(lod(t.meta_s3)), min_lod_clamp(lod(t.meta_t3))).xyz;
  o.a = float4(c1.xyz, 0); o.b = -7.843137609597761e-06f; if (c1.w == 0) return o;
  if (single) e = t.t3.sample(t.s3, at, gradient2d(dx, dy), min_lod_clamp(lod(t.meta_t3))).xyz; float d = t.t0.sample(t.s1, uv, level(lod(t.meta_s1))).x;
  uint3 q = uint3(fma(e, 255.0f, 0.5f)); float2 f = fma(float2(uint2(q.x | (q.z << 8 & 3840), q.y | (q.z << 4 & ~255u))), 0.0004884005174972117f, -1.0f); float nz = 1 - (fabs(f.x) + fabs(f.y)), m = max(-nz, 0.0f); f += select(float2(-m), float2(m), !(f >= 0)); float3 n = float3(f, nz); n *= rsqrt(dot(n, n));
  float2 p = fma(uv, 2.0f, -1.0f); float3 v = float3(p.x * cb[70].x, p.y * cb[71].y, fma(d, cb[72].z, cb[73].z)) / fma(cb[56].z, d, cb[56].w); v *= rsqrt(dot(v, v)); v = -fma(cb[183].xyz, v.zzz, fma(cb[181].xyz, v.xxx, v.yyy * cb[182].xyz));
  float3 r = fma(n, float3(-2 * dot(v, n)), v); r *= rsqrt(dot(r, r)); float fade = saturate(2 * dot(v, r)) * c1.w; o.a.w = fade; o.b = fade - 7.843137609597761e-06f; return o;
}
