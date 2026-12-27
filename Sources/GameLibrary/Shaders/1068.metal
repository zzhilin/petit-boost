// replaces ps_b8e23131_abda47a34c8c5c6f7926d4d67172dbcee1165770
// math: relaxed
// Temporal anti-aliasing (file 1068): motion of the nearest of five depths, five-tap Catmull-Rom of the last picture, sharpened 4x4 average of the new one limited to its
// smallest and largest value, limits for the old colour from two soft reads, blend by age. Same reads, same formulas as the game's; what is faster:
// - The colour images are RGBA16F or RG11B10F. Reads of these formats give the same bits as half (all of them, smooth ones too: bench/halfreads), and an unfiltered half read costs
//   half as much. Smallest and largest value of the 16 are taken in half: exact, they only pick one of the values.
// - The game's weight  b * (a * 1.5625 - 0.5625),  a = (0.4 dd - 1)^2, b = (dd / 4 - 1)^2, dd = min(distance^2, 4)  is  v^3 (4 v - 3)  with v = 1 - dd / 4 (never below 0).
//   With G = 4/3 v that is 81/64 (G^4 - G^3); the squares of the four columns and four rows are shared, the factor 81/64 = 1.265625 is put on the sum at the end.
// - All reads that need nothing from other reads come first and in this order (tried 24 orders: up to 0.07 ms apart).
struct T1 { sampler s0, c0; ulong m0; texture2d<float> t0; ulong n0; texture2d<float> t1; ulong n1; texture2d<float, access::read> t2; ulong n2; texture2d<float, access::read> t3; ulong n3;
  texture2d<float> t4; ulong n4; texture2d<float> t5; ulong n5; texture2d<float, access::read> t6; ulong n6; };
struct T1h { sampler s0, c0; ulong m0; texture2d<half> t0; ulong n0; texture2d<half> x1; ulong n1; texture2d<half, access::read> x2; ulong n2; texture2d<half, access::read> x3; ulong n3;
  texture2d<half> x4; ulong n4; texture2d<half> t5; }; // the same table, colour images read as half
struct T0 { constant float4 *cb0; };
struct Out { float4 a [[color(0)]]; float4 b [[color(1)]]; };
fragment Out ps_b8e23131_abda47a34c8c5c6f7926d4d67172dbcee1165770(float4 pos [[position]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]]) {
  constant float4 *cb = c.cb0; constant T1h &h1 = reinterpret_cast<constant T1h &>(t); texture2d<half> now = h1.t0, old = h1.t5; float b0 = as_type<float>(uint(t.m0));
  float2 px = pos.xy, inv = cb[130].zw, inS = trunc(cb[129].xy), sp = px * (inv * inS); int2 ip = int2(sp), size = int2(cb[129].xy);
  // where the 16 pixels lie around the unshaken place
  float2 sc = fma(inS, cb[131].xy, sp), fl = floor(sc), off = fl + 0.5f - sc; bool2 one = off != 0; int2 first = int2(fl) + select(int2(-1), int2(-2), one); float2 base = select(float2(-1), float2(-2), one) + off;
  // five depths: own place and the corners two pixels away (outside the picture they do not count)
  int2 a = ip - 2, z = ip + 2; bool2 la = a >= 0, lz = z < size, ha = a < size, hz = z >= 0; bool x0 = la.x && ha.x, x1 = lz.x && hz.x, y0 = la.y && ha.y, y1 = lz.y && hz.y;
  float d = t.t2.read(uint2(ip)).x, e0 = t.t2.read(uint2(a)).x, e1 = t.t2.read(uint2(z.x, a.y)).x, e2 = t.t2.read(uint2(a.x, z.y)).x, e3 = t.t2.read(uint2(z)).x; int2 best = ip;
  int4 ix = min(size.x - 1, max(first.x + int4(0, 1, 2, 3), 0)), iy = min(size.y - 1, max(first.y + int4(0, 1, 2, 3), 0));
  half3 v00 = now.read(uint2(ix[0], iy[0])).xyz, v01 = now.read(uint2(ix[1], iy[0])).xyz, v02 = now.read(uint2(ix[2], iy[0])).xyz, v03 = now.read(uint2(ix[3], iy[0])).xyz;
  half3 v10 = now.read(uint2(ix[0], iy[1])).xyz, v11 = now.read(uint2(ix[1], iy[1])).xyz, v12 = now.read(uint2(ix[2], iy[1])).xyz, v13 = now.read(uint2(ix[3], iy[1])).xyz;
  half3 v20 = now.read(uint2(ix[0], iy[2])).xyz, v21 = now.read(uint2(ix[1], iy[2])).xyz, v22 = now.read(uint2(ix[2], iy[2])).xyz, v23 = now.read(uint2(ix[3], iy[2])).xyz;
  half3 v30 = now.read(uint2(ix[0], iy[3])).xyz, v31 = now.read(uint2(ix[1], iy[3])).xyz, v32 = now.read(uint2(ix[2], iy[3])).xyz, v33 = now.read(uint2(ix[3], iy[3])).xyz;
  float table = t.t1.sample(t.s0, fabs(off) + fabs(off), level(b0)).x; float2 uvj = fma(px, inv, cb[131].xy);
  half3 p0 = now.sample(t.s0, fma(-cb[129].zw, 0.5f, uvj), level(b0)).xyz, p1 = now.sample(t.s0, fma(cb[129].zw, 0.5f, uvj), level(b0)).xyz;
  if (x0 && y0 && e0 > d) { d = e0; best = a; } if (x1 && y0 && e1 > d) { d = e1; best = int2(z.x, a.y); } if (x0 && y1 && e2 > d) { d = e2; best = int2(a.x, z.y); } if (x1 && y1 && e3 > d) best = z;
  float2 mv = fma(t.t3.read(uint2(best)).xy, 2.0f, -1.0f); float m6 = t.t6.read(uint2(best)).w; float2 prev = fma(px, inv, -mv); float3 h = 0; float2 hm = 0;
  if (all(prev >= 0) && all(prev <= 1)) { // the last picture there: Catmull-Rom with five smooth reads, limited to what they returned
    float2 outS = float2(int2(uint2(cb[130].xy))), q = fma(prev, outS, -0.5f), fq = floor(q), f = q - fq, w = fma(f, f, -f), w2 = f * fma(f, fma(f, -1.5f, 2.0f), 0.5f), mid = w2 / fma(w, -0.5f, 1.0f) + fq;
    float2 tc0 = fma(fq, inv, -0.5f * inv), tc3 = fma(fq, inv, 2.5f * inv), tc12 = fma(mid, inv, 0.5f * inv);
    half3 A = old.sample(t.s0, float2(tc0.x, tc12.y), level(b0)).xyz, B = old.sample(t.s0, float2(tc3.x, tc12.y), level(b0)).xyz, C = old.sample(t.s0, float2(tc12.x, tc0.y), level(b0)).xyz;
    half3 D = old.sample(t.s0, float2(tc12.x, tc3.y), level(b0)).xyz, E = old.sample(t.s0, tc12, level(b0)).xyz; w *= 0.45f; float norm = 1 / (w.x + w.y + 1);
    float3 sum = (fma(fma(float3(f.x), float3(B) - float3(A), float3(A)), w.x, fma(float3(f.y), float3(D) - float3(C), float3(C)) * w.y) + float3(E)) * norm;
    h = min(float3(max(E, max(D, C))), max(float3(min(E, min(D, C))), sum)); hm = t.t4.sample(t.s0, prev, level(b0)).xy; }
  float speed = sqrt(dot(mv, mv)); bool mat = uint(m6 * 255) > 31; float3 hist = max(h, 0.0f); float k = mat ? 1.0f : 1 - hm.y, c1 = min(min(k, hm.x), 1.0f), c2 = saturate(fma(c1, 12.0f * 0.3333333432674408f, -0.5f * 0.3333333432674408f));
  // sharpness of the 16 weights; half of the game's value (1.99 / 2 = 0.995), then times 2 / sqrt(3) for G
  float ks = min(fma(k, 0.25f, 0.25f) * fma(cb[131].z, c2, 1.0f), 0.99500000476837158f), kq = min(ks, table) * 1.1547005383792515f; float2 kx = kq * base;
  float4 X = kx.x + kq * float4(0, 1, 2, 3), Y = kx.y + kq * float4(0, 1, 2, 3), Xh = fma(-X, X, 1.3333333333f), Yh = Y * Y; float sumW; float3 col; half3 mn, mx;
  { float g = max(0.0f, Xh[0] - Yh[0]), w = (g * g) * fma(g, g, -g); sumW = w; col = w * float3(v00); mn = mx = v00; }
  { float g = max(0.0f, Xh[1] - Yh[0]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v01), col); mn = min(v01, mn); mx = max(v01, mx); }
  { float g = max(0.0f, Xh[2] - Yh[0]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v02), col); mn = min(v02, mn); mx = max(v02, mx); }
  { float g = max(0.0f, Xh[3] - Yh[0]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v03), col); mn = min(v03, mn); mx = max(v03, mx); }
  { float g = max(0.0f, Xh[0] - Yh[1]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v10), col); mn = min(v10, mn); mx = max(v10, mx); }
  { float g = max(0.0f, Xh[1] - Yh[1]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v11), col); mn = min(v11, mn); mx = max(v11, mx); }
  { float g = max(0.0f, Xh[2] - Yh[1]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v12), col); mn = min(v12, mn); mx = max(v12, mx); }
  { float g = max(0.0f, Xh[3] - Yh[1]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v13), col); mn = min(v13, mn); mx = max(v13, mx); }
  { float g = max(0.0f, Xh[0] - Yh[2]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v20), col); mn = min(v20, mn); mx = max(v20, mx); }
  { float g = max(0.0f, Xh[1] - Yh[2]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v21), col); mn = min(v21, mn); mx = max(v21, mx); }
  { float g = max(0.0f, Xh[2] - Yh[2]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v22), col); mn = min(v22, mn); mx = max(v22, mx); }
  { float g = max(0.0f, Xh[3] - Yh[2]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v23), col); mn = min(v23, mn); mx = max(v23, mx); }
  { float g = max(0.0f, Xh[0] - Yh[3]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v30), col); mn = min(v30, mn); mx = max(v30, mx); }
  { float g = max(0.0f, Xh[1] - Yh[3]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v31), col); mn = min(v31, mn); mx = max(v31, mx); }
  { float g = max(0.0f, Xh[2] - Yh[3]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v32), col); mn = min(v32, mn); mx = max(v32, mx); }
  { float g = max(0.0f, Xh[3] - Yh[3]), w = (g * g) * fma(g, g, -g); sumW += w; col = fma(float3(w), float3(v33), col); mn = min(v33, mn); mx = max(v33, mx); }
  sumW = max(sumW, 0.0f); float3 cur = min(float3(mx), max(col / (sumW > 0.0010000000474974513f / 1.265625f ? sumW : 1.0f / 1.265625f), float3(mn))); sumW *= 1.265625f;
  // how far the old colour may lie from the two soft reads: brightness of (4 (p0 + p1) - cur) / 7 - cur, less where the picture moves
  const float3 lw = float3(0.2125999927520752f, 0.7152000069618225f, 0.0722000002861023f), lp = lw * (4 * 0.14285700023174286f), lq = lw * -1.14285700023174286f;
  float lum = fabs(fma(cur.z, lq.z, fma(cur.y, lq.y, fma(cur.x, lq.x, fma(float(p1.z), lp.z, fma(float(p1.y), lp.y, fma(float(p1.x), lp.x, fma(float(p0.z), lp.z, fma(float(p0.y), lp.y, float(p0.x) * lp.x)))))))));
  float2 v = max(fma(speed, float2(-60000, -152), float2(12, 2)), float2(2, 2.0f - 1.8999999761581421f)); float vl = v.y * lum; float3 lo = float3(min(p0, p1)) - vl, hi = float3(max(p1, p0)) + vl, hc = min(hi, max(hist, lo));
  float n = fma(c1, 12.0f, sumW), al = sumW / n; float3 res = max(fma(al, cur - hc, hc), 0.0f); float age = min(v.x, max(n, 0.0f)); Out o;
  o.a = float4(select(float3(0), res, fabs(res) < INFINITY), mat ? 1.0f : 0.0f); o.b = float4(fma(age, 0.0833333358168602f, -7.843137609597761e-06f), mat ? 1.0f - 7.843137609597761e-06f : -7.843137609597761e-06f, 0, 0); return o; }
