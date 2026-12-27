// replaces ps_7dc4725f_4b4b89ac1d4568875f28f5b50d2bc1041a43714a
// Puts the half-size picture of the clouds over the scene: smooth (cubic) enlargement with a little noise on the position, hidden where the scene is nearer, with the fog in front of the clouds.
// The original step by step, so every value is the same to the last bit, but with two early ways out: most pixels have no cloud, some have one behind the scene.
// They end after four or six of the reads; the pixel's ray, the fog and the light are only worked out where a cloud is seen.
struct T1 { sampler s0, cube_s0; ulong meta_s0; sampler s1, cube_s1; ulong meta_s1; sampler s2, cube_s2; ulong meta_s2; const device uint *t0; ulong meta_t0; texture2d<float> t1; ulong meta_t1; texture3d<float> t2; ulong meta_t2; texture2d<float> t3; ulong meta_t3; texture2d<float> t4; ulong meta_t4; texture2d<float> t5; ulong meta_t5; };
struct T0 { constant float4 *cb0; constant float4 *cb1; };
struct In { float4 pos [[position]]; float4 uv [[user(reg1_0)]]; };
fragment float4 ps_7dc4725f_4b4b89ac1d4568875f28f5b50d2bc1041a43714a(In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  constant float4 *cb = c.cb0; constant uint4 *ci = (constant uint4 *)c.cb0, *cj = (constant uint4 *)c.cb1; float b0 = as_type<float>(uint(t.meta_s0)), b1 = as_type<float>(uint(t.meta_s1)), b2 = as_type<float>(uint(t.meta_s2));
  // a little noise on the position, to hide the half size
  float2 uv = in.uv.xy, px = float2(uint2(uv * cb[272].zw)); const float2 K = float2(0.0671105608344078f, 0.005837149918079376f); float n0 = fract(dot(px, K)) * 52.98291778564453f, n1 = fract(dot(px + float2(2.0829999446868896f, 4.867000102996826f), K)) * 52.98291778564453f;
  float2 at = fma(0.5f - fract(float2(n0, n1)), cb[272].xy, uv);
  // four reads that make a smooth (cubic) enlargement
  float2 s = fma(at, cb[271].zw, 0.5f), i = floor(s), f = fract(s), w1 = fma(f * f, fma(f, 0.5f, -1.0f), 0.6666666865348816f), w2 = fma(f, fma(f, fma(-f, 0.5f, 0.5f), 0.5f), 0.1666666716337204f), w0 = fma(f, fma(f, fma(-f, 0.1666666716337204f, 0.5f), -0.5f), 0.1666666716337204f), w3 = 1 - (w1 + w2 + w0), g0 = w1 + w0, g1 = w3 + w2, h0 = fma(w1, 1 / g0, -1.0f), h1 = fma(w3, 1 / g1, 1.0f);
  float4 p0 = min((float4(i, i) + float4(h0.x, h0.y, h1.x, h0.y) - 0.5f) * cb[271].xyxy, cb[271].zwzw), p1 = min((float4(i, i) + float4(h0.x, h1.y, h1.x, h1.y) - 0.5f) * cb[271].xyxy, cb[271].zwzw);
  float4 c0 = t.t1.sample(t.s0, p0.xy, level(b0)), c1 = t.t1.sample(t.s0, p0.zw, level(b0)), c2 = t.t1.sample(t.s0, p1.xy, level(b0)), c3 = t.t1.sample(t.s0, p1.zw, level(b0));
  float a = fma(g0.y, fma(g0.x, c0.w, c1.w * g1.x), fma(g0.x, c2.w, c3.w * g1.x) * g1.y);
  // Two early ways out, only while all constants of the fog are ordinary numbers and fog in cells is off (it reads one more picture for every pixel). The original then multiplies the cloud by exactly 0;
  // the products here do the same with the four values that were read, so that a NaN or infinity in the clouds' picture gives the same result.
  float all = 0; for (int k : {14, 137, 138, 212, 213, 214, 215, 216, 217, 218, 219, 220}) all += dot(cb[k], float4(0)); bool early = ci[210].x != 1 && all == 0 && cb[215].w >= 0;
  if (a == 0 && early) return float4((c0.xyz + c1.xyz + c2.xyz + c3.xyz) * 0, 1); // no cloud here
  float3 ahead = float3(cb[58].z, cb[59].z, cb[60].z), mx = cb[62].xyz * cb[66].x + cb[63].xyz * cb[66].y + cb[64].xyz * cb[66].z, my = cb[62].xyz * cb[67].x + cb[63].xyz * cb[67].y + cb[64].xyz * cb[67].z, mz = cb[62].xyz * cb[69].x + cb[63].xyz * cb[69].y + cb[64].xyz * cb[69].z; mz = mx - my - mz; mx *= -2; my *= 2; // the ray's three parts, once for the whole picture
  // Is the cloud behind the scene? That needs no ray: its length cancels out. (sure: an ordinary camera, all rays point forward; the place on the screen stays far below 8)
  bool sure = cb[17].z >= 0 && cb[17].w > 0 && dot(ahead, mz) > 8 * (fabs(dot(ahead, mx)) + fabs(dot(ahead, my)));
  float cd = t.t5.sample(t.s0, at, level(b0)).w, sd = t.t3.sample(t.s0, uv, level(b0)).x; if (sure && early && sd > 0 && cd * fma(cb[17].z, sd, cb[17].w) > 1.0001f) return float4((c0.xyz + c1.xyz + c2.xyz + c3.xyz) * (0 * a), 1 + 0 * a);
  float3 col = fma(g0.y, fma(g0.x, c0.xyz, c1.xyz * g1.x), fma(g0.x, c2.xyz, c3.xyz * g1.x) * g1.y);
  float2 ndc = fma(float2(at.x, 1 - at.y), 2.0f, -1.0f); float3 v = fma(cb[66].xyz, -ndc.xxx, -ndc.yyy * cb[67].xyz) - cb[69].xyz, d = fma(cb[64].xyz, v.zzz, fma(cb[62].xyz, v.xxx, v.yyy * cb[63].xyz)); d *= rsqrt(dot(d, d));
  float ic = 1 / dot(ahead, d), dist = ic * cd; float3 rgb = col / max(a, 0.00048828125f);
  if (!(cj[15].x == 1 || cb[167].x != 0 || cb[212].x == 0)) { float fog = 0;
    if (cj[14].y == 0) { // fog by height
      float q = sqrt(fma(d.y, d.y, dot(-d.xz, -d.xz))) * cb[217].z / -d.y, len = d.y < 0 ? min(q, dist) : dist, x = saturate((len - cb[217].x) / (cb[217].y - cb[217].x)), ss = x * x * fma(x, -2.0f, 3.0f), h = cb[14].y - cb[212].z; float2 k = float2(h, fma(-d.y, dist, h)) * -cb[212].yy, k2 = k * 1.4426950216293335f;
      float A = dist * cb[212].x * k.x, B = cb[212].x * (exp2(k2.x) - exp2(k2.y)) / (-d.y * cb[212].y); fog = ss > 0 ? ss * (d.y == 0 ? A : B) : 0; }
    else { // fog around the planet
      float3 rel = cb[14].xyz - (float3(-0.0f, -cb[137].y, -0.0f) + cb[138].xyz); float rr = dot(rel, rel);
      if (cb[213].w * cb[213].w < rr) { float b = dot(-d, rel), p = max(fma(-b, b, rr), 0.0f), out = max(sqrt(fma(cb[213].z, cb[213].z, -p)) - b, 0.0f), len = min(dist, out), x = saturate((len - cb[217].x) / (cb[217].y - cb[217].x)), ss = x * x * fma(x, -2.0f, 3.0f);
        if (ss > 0) { float e = fma(cd, ic, b), q = p - cb[213].x, r0 = fma(b, b, q), a0 = fabs(b) * cb[214].w, r1 = fma(e, e, q), a1 = fabs(e) * cb[214].w; bool both = e >= 0 && b < 0;
          float l0 = t.t4.sample(t.s2, float2(fma(sqrt(saturate(fma(cb[213].y, r0, -cb[220].x) * cb[220].y)), 0.9921875f, 0.00390625f), fma(saturate(a0 * cb[220].z), 0.9921875f, 0.00390625f)), level(b2)).x;
          float l1 = t.t4.sample(t.s2, float2(fma(sqrt(saturate(fma(cb[213].y, r1, -cb[220].x) * cb[220].y)), 0.9921875f, 0.00390625f), fma(saturate(a1 * cb[220].z), 0.9921875f, 0.00390625f)), level(b2)).x;
          float l2 = t.t4.sample(t.s2, float2(fma(sqrt(saturate(fma(cb[213].y, q, -cb[220].x) * cb[220].y)), 0.9921875f, 0.00390625f), 0.00390625f), level(b2)).x, m = both ? l2 : 0;
          fog = ss * (fma(float(int(b > 0) - int(b < 0)), l0 - m, (m - l1) * float(int(e > 0) - int(e < 0))) * cb[216].w); } } }
    uint bytes = uint(t.meta_t0); float3 light = float3(bytes < 4 ? 0 : as_type<float>(t.t0[0]), bytes > 7 ? as_type<float>(t.t0[1]) : 0, bytes > 11 ? as_type<float>(t.t0[2]) : 0);
    float ph = exp2(log2(saturate(dot(light, -d) * 0.5f + 0.5f)) * cb[215].w), dens = fma(ph, cb[218].x - cb[218].y, cb[218].y), mu = dot(cb[219].xyz, -d), g = cb[212].w, r = rsqrt(max(fma(g + g, mu, fma(g, g, 1.0f)), 0.00048828125f)), hg = r * (r * r) * fma(-g, g, 1.0f) * 0.07957746833562851f; float3 ins = fma(float3(hg), cb[216].xyz, fma(float3(ph), cb[214].xyz - cb[215].xyz, cb[215].xyz));
    float T = fma(dens, exp2(fog * -1.4426950216293335f) - 1, 1.0f); rgb = fog > 0 ? fma(rgb, float3(T), ins * (1 - T)) : rgb; }
  if (ci[210].x == 1) { // fog in cells
    float3 P = fma(-d, float3(dist), cb[14].xyz); float ex = cb[167].x == 0 && cb[144].y > 0 ? cb[144].y : 1; float2 sc = in.pos.xy / cb[4].xy, cl = fma(cb[72].zw, P.zz, fma(cb[70].zw, P.xx, P.yy * cb[71].zw)) + cb[73].zw; float zz = cl.x / cl.y; bool flat = cb[18].w == 1;
    float w = flat ? fma(1 - zz, cb[15].z - cb[15].y, cb[15].y) : 1 / fma(cb[17].z, zz, cb[17].w), nr = max(cb[15].y, cb[187].y), range = cb[187].z - nr, u = min(range, max(w - nr, 0.0f)) / range; float4 q = t.t2.sample(t.s1, saturate(float3(sc.x, 1 - fma(sc.y, cb[20].x, cb[20].y), exp2(log2(fabs(u)) * cb[188].y))), level(b1)); rgb = fma(q.xyz, float3(ex), rgb * q.w); }
  float z = sd == 0 ? -INFINITY : -ic / fma(cb[17].z, sd, cb[17].w), x = saturate(fma(cd, ic, z) * -4), fade = x * x * fma(x, -2.0f, 3.0f); return float4(fade * a * rgb, fma(-a, fade, 1.0f));
}
