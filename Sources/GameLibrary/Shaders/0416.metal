// replaces ps_a1f9f591_09294cb027c6533290aba4a0ddbac736ab3dd05e
// The fog over the whole picture: fog that gets thinner with height, its colour changes with distance and toward the light; and the air of the planet, from a table.
// Same result as the original (rounding aside). Less work: direction and length of the view ray are worked out once instead of three times, everything
// that is the same for all pixels is folded into constants, the air's light is left out where there is no air in between, the third table read where it is not used.
// A distance that is negative or infinite (no camera of the game gives one) counts like in the original: the first turns the way around, the second leaves the fog out.
struct T1 { sampler s0, c0; ulong m0; sampler s1, c1; ulong m1; sampler s2, c2; ulong m2; device const uint *t0; ulong n0; texture2d<float> table; ulong n1; texture2d<float> depth; ulong n2; texture2d<float> sky; ulong n3; };
struct T0 { constant float4 *cb0, *cb1, *cb2; };
struct In { float4 a [[user(reg1_0)]]; };
#define TINY 0.00048828125f
#define LN 1.442695f
static float low(ulong m) { return as_type<float>(uint(m)); }
static float full1(float x) { return fma(fma(fma(fma(fma(fma(fma(-0.00101768089f, x, 0.00553769142f), x, 0.00587921313f), x, -0.0345886246f), x, 0.038321035f), x, -0.0168768588f), x, 0.00290211455f), x, 0.999865992f); }
static float3 bend(float3 p, float4 w) { // flat -> round, w: the player's place and the radius
  float R = w.w, cy = w.y - R, v = p.y - cy; if (!(v >= 0)) return float3(w.x, cy, w.z);
  float2 g = p.xz - w.xz; float s2 = dot(g, g), rs = rsqrt(max(s2, 1e-20f)), dist = s2 * rs, t = max(v, R * 0.2f);
  float a = min(dist / fma(fma(min(dist / max(t, TINY), 1.0f), -0.5f, 0.5f), t - R, R), 3.0f) * 0.5f; bool over = a > 1; float e = over ? 1 / a : a, T = e * full1(e * e), D = 2 / fma(T, T, 1.0f);
  float s = dist < TINY ? 0 : T * D, k = dist < TINY ? 1 : over ? fma(T, s, -1.0f) : fma(-T, s, 1.0f); return float3(fma(g.x * rs, s * t, w.x), fma(k, t, cy), fma(g.y * rs, s * t, w.z)); }
static float phase(float g, float vl) { float r = rsqrt(max(fma(g + g, vl, fma(g, g, 1.0f)), TINY)); return r * (r * r) * (fma(-g, g, 1.0f) * 0.07957747f); }
// thickness of the air from a place up, x: how far the place is from the point of the ray nearest to the planet, q: its height number there
static float air(constant T1 &t, constant float4 *a, float x, float q) { return t.table.sample(t.s2, float2(fma(sqrt(saturate(fma(a[180].y * a[187].y, fma(x, x, q), -a[187].x * a[187].y))), 0.9921875f, 0.00390625f), fma(saturate(fabs(x) * (a[181].w * a[187].z)), 0.9921875f, 0.00390625f)), level(low(t.m2))).x; }
fragment float4 ps_a1f9f591_09294cb027c6533290aba4a0ddbac736ab3dd05e(In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  constant float4 *a = c.cb0, *f = c.cb2; float2 uv = in.a.xy; float d = t.depth.sample(t.s0, uv, bias(a[5].x + low(t.m0))).x; bool sky = d <= 1e-05f, simple = as_type<uint>(f[15].x) == 1;
  float3 A = a[189].xyz - a[14].xyz, B = a[190].xyz - a[189].xyz, C = a[191].xyz - a[189].xyz, D = a[192].xyz - a[191].xyz - B, ray = fma(fma(D, uv.x, C), uv.y, fma(B, uv.x, A));
  float z = 1 / fma(a[17].z, d, a[17].w), rr = dot(ray, ray), n = rsqrt(max(rr, TINY)), unit = rr * n, len = z * unit; float3 dir = n * ray;
  uint many = uint(t.n0); float VL = dot(dir, float3(many >= 4 ? as_type<float>(t.t0[0]) : 0, many > 7 ? as_type<float>(t.t0[1]) : 0, many > 11 ? as_type<float>(t.t0[2]) : 0));
  float seen = 1; float3 light = 0; // how much of the picture stays, light of the fog
  if (!(f[8].x <= 0) && !(sky && as_type<uint>(f[14].w) == 0)) {
    bool thin = as_type<uint>(f[14].w) == 1;
    if (simple) { float3 p = fma(ray, z, a[14].xyz); if (c.cb1[44].x == 0 && as_type<uint>(a[175].x) != 0) p = bend(p, float4(a[174].yzw, a[174].x));
      float w = thin ? 0.00014648438f : f[8].z * 0.3f, u = saturate((p.y - (f[8].y - w)) / ((w + f[8].y) - (f[8].y - w))), v = saturate((f[16].y - f[16].x + p.z) / (f[16].y + f[16].y));
      seen = fma(f[0].w, fma(fma(u, -2.0f, 3.0f), u * u, -1.0f) * (v * v * fma(v, -2.0f, 3.0f)), 1.0f); light = fma(seen, -f[0].xyz, f[0].xyz);
    } else { float side = z < 0 ? -1.0f : 1.0f, up = side * dir.y, far = fabs(len) < INFINITY ? fabs(len) : NAN; float start = f[17].x != 0 ? 0 : f[8].w, h = fma(up, start, a[14].y), way = far - start, w = max(way, 0.0f), lo = min(h, fma(up, w, h)), s = max(fabs(up), TINY), under = min(w, max((f[8].y - lo) / s, 0.0f)), k = thin ? -TINY : -f[8].z, ks = k * s;
      float2 much = saturate(f[8].x * f[10].xy); float sum = much.x + much.y, flat = fabs(z) * sqrt(sky ? rr : dot(ray.xz, ray.xz)); bool behind = f[3].x < flat;
      float g1 = f[3].x - f[1].x, g2 = f[5].x - f[3].x, t1 = fabs(g1) < TINY ? 0 : saturate((flat - f[1].x) / g1), t2 = fabs(g2) < TINY ? 0 : saturate((flat - f[3].x) / g2); float4 col = fma(behind ? 1 : t1, f[2] - f[0], fma(behind ? t2 : 0, f[4] - f[2], f[0]));
      float o1 = exp2(max(flat - start, 0.0f) * (-sum * LN)), o2 = exp2(fma(exp2(k * LN * max(lo - f[8].y, 0.0f)) / ks, exp2(ks * LN * (w - under)) - 1, under) * (-sum * LN)), o = o1 * o2; float3 rgb = fma(t2 * f[6].w * (1 - o2), f[6].xyz - col.xyz, col.xyz);
      seen = fma(saturate(way / max(f[10].w, 1.0f)) * col.w, fma(float(int(as_type<uint>(f[15].y))), o2 - o, o) - 1, 1.0f); // way through the fog, along the ground and with height
      light = clamp((1 - seen) * (much.x / max(sum, 6.1035156e-05f) * (a[131].y > 0 && a[154].x == 0 ? a[131].y : 1.0f)) * fma(phase(f[10].z, -side * VL), f[7].xyz - rgb, rgb), 0.0f, 10.0f); } }
  float4 more = float4(0, 0, 0, 1); // the planet's air
  if (!(a[154].x != 0 || simple || a[179].x == 0)) { float3 o = float3(0, a[174].x, 0) - a[174].yzw + a[14].xyz; float oo = dot(o, o);
    if (a[180].w * a[180].w < oo) { float x = dot(dir, o), q = max(fma(-x, x, oo), 0.0f), m = saturate((min(max(sqrt(fma(a[180].z, a[180].z, -q)) - x, 0.0f), len) - a[184].x) / (a[184].y - a[184].x)); m = m * m * fma(m, -2.0f, 3.0f);
      if (m > 0) { float y = fma(unit, z, x), b = q - a[180].x, lo = air(t, a, 0, b), ax = air(t, a, x, b), ay = air(t, a, y, b), base = y >= 0 && x < 0 ? lo : 0, thick = m * (fma(sign(x), ax - base, (base - ay) * sign(y)) * a[183].w);
        if (thick > 0) { float u = exp2(log2(saturate(fma(VL, 0.5f, 0.5f))) * a[182].w), k = fma(u, a[185].x - a[185].y, a[185].y) * (1 - exp2(thick * -LN));
          more = float4(fma(phase(a[179].w, dot(a[186].xyz, dir)), a[183].xyz, fma(u, a[181].xyz - a[182].xyz, a[182].xyz)) * k, 1 - k); } } } }
  float3 all = fma(light, more.w, more.xyz); if (!sky) return float4(all, seen * more.w);
  all *= f[14].z; float keep = fma(f[14].z, fma(seen, more.w, -1.0f), 1.0f); if (as_type<uint>(a[193].x) != 1) return float4(all, keep);
  float r = 1 / max(dot(fabs(dir), float3(1)), 1e-06f), size = float(int(as_type<uint>(a[193].y))); float3 e = r * dir.zxy; float w = saturate(-e.x); // the sky's picture, folded into a square
  return float4(fma(t.sky.sample(t.s1, fma(fma(fma(dir.xy, r, select(float2(w), float2(-w), !(e.yz >= 0))), 0.5f, 0.5f), size, 1.0f) / (size + 2), bias(a[5].x + low(t.m1))).xyz, keep, all), 0);
}
