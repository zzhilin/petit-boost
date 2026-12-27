// clouds_files.h: the three programs of clouds.h. Part of "graphics".
//
// cloudLay    the game's first draw: lays the clouds over the picture. Ours also leaves a note for every pixel: is the
// cloud solid here? cloudDepth  the game's second draw: writes the depth where the cloud is solid. Ours reads the note
// and nothing else cloudCheck  only now and then, on top of the game's own second draw: counts the pixels where the
// note says something else than that draw has just done

#define CLOUDS_TEXT(...) @ #__VA_ARGS__ // plain code instead of quotes; the comments in it are only for readers
static NSString *const cloudsSource = CLOUDS_TEXT(
    // ---- what the game hands over ---- g = its global numbers, w = where the clouds are, m = their material
    struct LayBlocks { constant float4 *g, *w, *o, *m; }; struct DepthBlocks { constant float4 *g, *w, *m; };
    struct LayPictures {
      sampler s0, c0;
      ulong m0;
      sampler s1, c1;
      ulong m1;
      device const uint *light;
      ulong n0;
      texture2d<float> haze;
      ulong n1;
      texture2d<float> base;
      ulong n2;
      texture2d<float> bend;
      ulong n3;
      texture2d<float> fine;
      ulong n4;
    };
    struct LayIn {
      float4 uv [[user(reg1_0)]];
      float4 flat [[user(reg1_2)]];
      float4 place [[user(reg2_0)]];
      float4 normal [[user(reg3_0)]];
      float4 way [[user(reg4_0)]];
      float4 up [[user(reg6_0)]];
      float4 screen [[user(reg7_0)]];
      float4 sun [[user(reg8_0)]];
      float4 middle [[user(reg9_0)]];
    };

    // ---- the note ---- It lies in the chip's tile memory, next to the colours, and is gone at the end of the drawing
    // so that whatever lay there before (tile memory is not emptied) can never be taken for a note
    struct Note { uint solid [[raster_order_group(0)]]; };
    static uint word(constant float4 * g) { return 0x5A3C96E1u ^ as_type<uint>(g[150].x); }

    // ---- the way through the clouds ---- They lie on a curved face as if they had a height between 0 and 1. The ray g
    struct Sky {
      float slope, edge, a, b, lod, rise, dim;
      float2 shift;
      bool first, bent;
    };
    static Sky sky(constant float4 * g, constant float4 *w, constant float4 *m, float2 flat, ulong lod) {
      // fewer clouds toward the rim
      Sky s;
      float2 far = as_type<int>(m[8].z) > 0 ? -m[8].ww * w[3].xz / max(m[1].z, 0.001f) + flat : flat;
      far -= 0.5f;
      far += far;
      float edge = min(sqrt(dot(far, far)), 1.0f);
      s.dim = fma(m[1].w, 1 - edge, edge * m[2].x);
      s.slope = fma(m[2].z, 4.0f, 1 / m[2].y);
      s.edge = fma(-s.dim, m[2].w, 1.0f);
      s.first = m[3].x <= 1;
      s.a = saturate(m[3].x);
      s.b = saturate(m[3].x - 1);
      s.bent = m[7].y >= 0.0001f;
      s.lod = as_type<float>(uint(lod));
      float2 t = (as_type<uint>(m[6].y) == 0 ? g[9].y : g[151].y) * m[6].wz;
      s.shift = fract(t);
      s.rise = fract(t.y * 1.67f);
      return s;
    }
    // how thick the cloud is at this place
    static float thick(thread const Sky &s, constant float4 *m, float2 p, float2 middle, sampler k,
                       texture2d<float> base, texture2d<float> bend, texture2d<float> fine) {
      if (s.bent)
        p = fma(bend.sample(k, s.shift.xx + fma(p - middle, m[7].xx, middle), level(s.lod)).xy - 0.5f, m[7].yy, p);
      float2 d = float2(s.shift.y, 0);
      float3 one = base.sample(k, p - d, level(s.lod)).xyz, two = base.sample(k, d + p, level(s.lod)).xww;
      float x = fine.sample(k, fma(p - middle, m[7].zz, middle) + float2(0, s.rise), level(s.lod)).x,
            y = fma(m[7].w, 1 - x, x);
      float3 e = fma(one, float3(y), (1 - y) * two);
      float2 r = e.yz - e.xy;
      return saturate(s.slope * ((s.first ? fma(s.a, r.x, e.x) : fma(s.b, r.y, e.y)) - s.edge));
    }
    // how thick it is where the ray meets it, 0 if it meets none. at: that place
    static float meet(thread const Sky &s, constant float4 *g, constant float4 *m, float2 uv, float3 way, float3 screen,
                      float2 middle, sampler k, texture2d<float> base, texture2d<float> bend, texture2d<float> fine,
                      thread float2 &at) {
      at = uv;
      int n = as_type<int>(m[9].y);
      if (as_type<int>(m[9].x) < 1 || n < 1) return thick(s, m, uv, middle, k, base, bend, fine);
      float part = 1 / float(n),
            noise = fract(fract(dot(screen.xy * g[16].xy / screen.z, float2(0.06711056f, 0.00583715f))) * 52.982918f),
            high = 1, last = 0;
      float2 all = ((m[9].z * m[9].w) * way.xy) / max(fabs(way.z), 0.001f), hop = part * all, p = uv;
      if (m[10].y > 0.001f) {
        p = fma(hop * noise, m[10].yy, uv);
        high = fma(-noise * part, m[10].y, 1.0f);
      }
      for (int i = 0; i < n; i++) {
        float now = thick(s, m, p, middle, k, base, bend, fine) * m[10].x;
        if (now > high) {
          float gap = part + high - last;
          at = fma(hop, float2(gap / max(gap + (now - high), 0.001f)), fma(-all, float2(part), p));
          return thick(s, m, at, middle, k, base, bend, fine);
        }
        // rounded like the game does it: with many or long steps a pixel here and there would show another place of the
        // cloud otherwise
        last = now;
        p = fma(all, float2(part), p);
        high -= part;
      }
      return 0;
    } static float shaped(constant float4 *m, float p) {
      float a = saturate(p / fma(m[11].y, 0.3f, 0.01f));
      return float(as_type<int>(m[10].z)) >= 0.5f
                 ? exp2(log2(saturate(fma(m[11].x, p * p, 1.0f) * (p * (a * a * fma(a, -2.0f, 3.0f))))) * m[10].w)
                 : p;
    }
    // the game's rule for the second draw. It is the same as: the first one covers at least half of the picture here
    static bool solid(constant float4 *g, constant float4 *m, float2 flat, float cloud) {
      float a = saturate(cloud + cloud), b = 1 - a;
      float2 far = flat - 0.5f;
      far += far;
      float rim = saturate((m[3].y - 1 + min(sqrt(dot(far, far)), 1.0f)) / m[3].y);
      return !(fma(fma(-fma(rim, -2.0f, 3.0f), rim * rim, 1.0f) * fma(a * a, b, a * fma(-b, b, 1.0f)),
                   saturate(1 - g[248].x), -0.5f) < 0);
    }

    // ---- the three programs ----
    struct LayOut {
      float4 colour [[color(0)]];
      Note note [[imageblock_data]];
    };
    // light and haze, as the game does it (translated by a program, that is where the names come from)
    static float4 lay(LayIn i, float4 at, constant LayPictures &t, constant float4 *g, constant float4 *o,
                      constant float4 *m, Sky s, float p6, float p5, float p7, thread float &cloud) {
      float p8 = 0, p9 = 0, p12 = 0, p13 = 0, p14 = 0, p16 = 0, p17 = 0, p18 = 0, p19 = 0, p20 = 0, p21 = 0, p23 = 0,
            p24 = 0, p25 = 0, p26 = 0, p27 = 0, p28 = 0;
      float4 p10 = 0, p11 = 0;
      uint p15 = 0, p22 = 0;
      float v281 = shaped(m, p6);
      cloud = v281;
      if (v281 < 0.01f) {
        p11 = float4(0.0f);
      } else {
        float3 v285 = float3(rsqrt(dot(g[130].xyz, g[130].xyz))) * g[130].xyz;
        uint v289 = (int(as_type<uint>(m[4].w)) > 0) ? uint(min(int(as_type<uint>(m[4].w)), int(4u))) : 0u;
        if (int(v289) > 0) {
          float v292 = sqrt(dot(i.sun.xy, i.sun.xy));
          if (!(v292 >= 0.0001f)) {
            p8 = 1.0f;
          } else {
            float2 v297 = (float2((fabs(i.sun.z) + 1.0f)) * i.sun.xy) / float2(v292);
            uint v300 = uint(max(int(as_type<uint>(g[150].x)), int((0u - as_type<uint>(g[150].x))))) % 1000u;
            float v306 = dot(fma(float2(float(int(((int(as_type<uint>(g[150].x)) < 0) ? (0u - v300) : v300)))),
                                 float2(2.083f, 4.867f), at.xy),
                             float2(0.06711056f, 0.00583715f));
            float v309 = fract((fract(v306) * 52.982918f));
            if (float(int(as_type<uint>(m[5].x))) > 0.5f) {
              float v313 = m[5].y / float(int(v289));
              float2 v315 = fma((v297 * float2(v313)), float2(v309), float2(p7, p5));
              bool v316 = !(m[7].y >= 0.0001f);
              float2 v319 = float2(((as_type<uint>(m[6].y) == 0u) ? g[9].y : g[151].y)) * m[6].wz;
              float2 v320 = fract(v319);
              float v322 = fract((v319.y * 1.67f));
              bool v323 = m[3].x <= 1.0f;
              float v324 = saturate(m[3].x);
              float v326 = saturate((m[3].x + -1.0f));
              float v328 = fma(m[2].z, 4.0f, (1.0f / m[2].y));
              float v330 = fma((-s.dim), m[2].w, 1.0f);
              float v332 = float(int((v289 + 1u)));
              p22 = 1u;
              p23 = 0.0f;
              p24 = v315.y;
              p25 = v315.x;
              p26 = 0.0f;
              while (true) {
                if (int(v289) < int(p22)) {
                  break;
                } else {
                  float2 v334 = fma(v297, float2(v313), float2(p25, p24));
                  if (v316) {
                    p27 = v334.y;
                    p28 = v334.x;
                  } else {
                    float4 s339 = t.bend.sample(t.s0, (v320.xx + fma((v334 - i.middle.xy), m[7].xx, i.middle.xy)),
                                                level((as_type<float>(uint(t.m0)) + 0.0f)));
                    float2 v341 = fma((s339.xy + float2((-0.5f))), m[7].yy, v334);
                    p27 = v341.y;
                    p28 = v341.x;
                  }
                  float v343 = as_type<float>(uint(t.m0)) + 0.0f;
                  float4 s344 = t.base.sample(t.s0, (float2(p28, p27) - float2(v320.y, 0.0f)), level(v343));
                  float4 s346 = t.base.sample(t.s0, (float2(v320.y, 0.0f) + float2(p28, p27)), level(v343));
                  float4 s350 = t.fine.sample(
                      t.s0, (fma((float2(p28, p27) - i.middle.xy), m[7].zz, i.middle.xy) + float2(0.0f, v322)),
                      level(v343));
                  float v352 = fma(m[7].w, (1.0f - s350.x), s350.x);
                  float3 v355 = fma(s344.xyz, float3(v352), (float3((1.0f - v352)) * s346.xww));
                  float2 v356 = v355.yz - v355.xy;
                  float v362 =
                      saturate((v328 * ((v323 ? fma(v324, v356.x, v355.x) : fma(v326, v356.y, v355.y)) - v330)));
                  float v366 = fma(((-float(int(p22))) / v332), m[5].w, 1.0f);
                  float v368 = fma((-v281), 0.5f, v362);
                  p22 = p22 + 1u;
                  p23 = p23 + v366;
                  p24 = v334.y;
                  p25 = v334.x;
                  p26 = fma((saturate((v368 + v368)) * v362), v366, p26);
                  continue;
                }
              }
              p21 = p26 / fmax(p23, 0.001f);
            } else {
              float v377 = float(int(v289));
              float v378 = m[5].y / v377;
              float2 v380 = fma((v297 * float2(v378)), float2(v309), float2(p7, p5));
              bool v381 = !(m[7].y >= 0.0001f);
              float2 v384 = float2(((as_type<uint>(m[6].y) == 0u) ? g[9].y : g[151].y)) * m[6].wz;
              float2 v385 = fract(v384);
              float v387 = fract((v384.y * 1.67f));
              bool v388 = m[3].x <= 1.0f;
              float v389 = saturate(m[3].x);
              float v391 = saturate((m[3].x + -1.0f));
              float v393 = fma(m[2].z, 4.0f, (1.0f / m[2].y));
              float v395 = fma((-s.dim), m[2].w, 1.0f);
              p15 = 1u;
              p16 = v380.y;
              p17 = v380.x;
              p18 = 0.0f;
              while (true) {
                if (int(v289) < int(p15)) {
                  break;
                } else {
                  float2 v397 = fma(v297, float2(v378), float2(p17, p16));
                  if (v381) {
                    p19 = v397.y;
                    p20 = v397.x;
                  } else {
                    float4 s402 = t.bend.sample(t.s0, (v385.xx + fma((v397 - i.middle.xy), m[7].xx, i.middle.xy)),
                                                level((as_type<float>(uint(t.m0)) + 0.0f)));
                    float2 v404 = fma((s402.xy + float2((-0.5f))), m[7].yy, v397);
                    p19 = v404.y;
                    p20 = v404.x;
                  }
                  float v406 = as_type<float>(uint(t.m0)) + 0.0f;
                  float4 s407 = t.base.sample(t.s0, (float2(p20, p19) - float2(v385.y, 0.0f)), level(v406));
                  float4 s409 = t.base.sample(t.s0, (float2(v385.y, 0.0f) + float2(p20, p19)), level(v406));
                  float4 s413 = t.fine.sample(
                      t.s0, (fma((float2(p20, p19) - i.middle.xy), m[7].zz, i.middle.xy) + float2(0.0f, v387)),
                      level(v406));
                  float v415 = fma(m[7].w, (1.0f - s413.x), s413.x);
                  float3 v418 = fma(s407.xyz, float3(v415), (float3((1.0f - v415)) * s409.xww));
                  float2 v419 = v418.yz - v418.xy;
                  p15 = p15 + 1u;
                  p16 = v397.y;
                  p17 = v397.x;
                  p18 =
                      p18 + saturate((v393 * ((v388 ? fma(v389, v419.x, v418.x) : fma(v391, v419.y, v418.y)) - v395)));
                  continue;
                }
              }
              p21 = p18 / v377;
            }
            p8 = exp2(((((m[5].z * (-p21)) * m[3].w) * m[6].x) * 1.442695f));
          }
        } else {
          p8 = 1.0f;
        }
        uint2 v436 = select(uint2(0u), uint2(~0u), (m[18].yz > float2(0.001f)));
        if (v436.x == 0u) {
          p9 = 0.0f;
        } else {
          float v439 = sqrt(dot(i.sun.xy, i.sun.xy));
          float2 v447 =
              fma(as_type<float2>((uint2(((v439 > 0.0001f) ? ~0u : 0u)) &
                                   as_type<uint2>(((float2((fabs(i.sun.z) + 1.0f)) * i.sun.xy) / float2(v439))))),
                  m[18].yy, float2(p7, p5));
          if (!(m[7].y >= 0.0001f)) {
            p13 = v447.y;
            p14 = v447.x;
          } else {
            float2 v455 = float2(fract((((as_type<uint>(m[6].y) == 0u) ? g[9].y : g[151].y) * m[6].w))) +
                          fma((v447 - i.middle.xy), m[7].xx, i.middle.xy);
            float4 s457 = t.bend.sample(t.s0, v455, level((as_type<float>(uint(t.m0)) + 0.0f)));
            float2 v459 = fma((s457.xy + float2((-0.5f))), m[7].yy, v447);
            p13 = v459.y;
            p14 = v459.x;
          }
          float v462 = ((as_type<uint>(m[6].y) == 0u) ? g[9].y : g[151].y) * m[6].z;
          float v463 = fract(v462);
          float v465 = as_type<float>(uint(t.m0)) + 0.0f;
          float4 s466 = t.base.sample(t.s0, (float2(p14, p13) - float2(v463, 0.0f)), level(v465));
          float4 s468 = t.base.sample(t.s0, (float2(p14, p13) + float2(v463, 0.0f)), level(v465));
          float4 s474 = t.fine.sample(
              t.s0, (fma((float2(p14, p13) - i.middle.xy), m[7].zz, i.middle.xy) + float2(0.0f, fract((v462 * 1.67f)))),
              level(v465));
          float v476 = fma(m[7].w, (1.0f - s474.x), s474.x);
          float3 v479 = fma(s466.xyz, float3(v476), (float3((1.0f - v476)) * s468.xww));
          float2 v482 = v479.yz - v479.xy;
          float v492 = ((m[3].x <= 1.0f) ? fma(saturate(m[3].x), v482.x, v479.x)
                                         : fma(saturate((m[3].x + -1.0f)), v482.y, v479.y)) -
                       fma((-s.dim), m[2].w, 1.0f);
          p9 = saturate((v281 - saturate((fma(m[2].z, 4.0f, (1.0f / m[2].y)) * v492))));
        }
        float v498 = saturate(fma(v285.y, 0.5f, 0.5f));
        float v499 = 1.0f - v281;
        float v500 = dot(i.normal.xyz, v285);
        float v503 = fma(saturate(fma(v500, 0.5f, 0.5f)), 0.3f, 0.7f);
        float v506 = saturate(v500);
        float2 v511 =
            float2(v503) * float2((v499 * (exp2(((v281 * m[3].w) * (-0.7213475f))) * (v506 * v506))), (p8 * v498));
        float v514 = saturate(fma(v511.y, m[4].x, (v511.x * 0.5f)));
        float3 v515 = -i.up.xyz;
        float4 v519 = i.up.yzzx * i.up.xyzz;
        float3 v526 = fma(g[175].xyz, float3(fma(i.up.x, i.up.x, (i.up.y * (-i.up.y)))),
                          float3(dot(g[172], v519), dot(g[173], v519), dot(g[174], v519)));
        float3 v531 = fma(float3(fma(i.up.y, 0.5f, 0.5f)), (g[244].xyz - g[246].xyz), g[246].xyz);
        float2 v532 = i.flat.zw + float2((-0.5f));
        float2 v533 = v532 + v532;
        float v536 = fmin(sqrt(dot(v533, v533)), 1.0f);
        float3 v539 = fmax((v526 + float3(dot(g[169], float4(v515, 1.0f)), dot(g[170], float4(v515, 1.0f)),
                                          dot(g[171], float4(v515, 1.0f)))),
                           float3(0.0f)) *
                      fma((v531 - m[13].xyz), float3(0.5f), m[13].xyz);
        float3 v547 =
            fma((select(v539, v531, (as_type<uint3>(m[16].zzz) == uint3(0u)).xxx) * m[4].yyy), float3((1.0f - v514)),
                fma(float3(v514), fma(g[245].xyz, m[13].xyz, (-m[14].xyz)), m[14].xyz));
        uint v551 = (uint(t.n0) > 19u) ? t.light[4] : uint(0);
        uint v553 = (uint(t.n0) > 23u) ? t.light[5] : uint(0);
        uint v555 = (uint(t.n0) > 27u) ? t.light[6] : uint(0);
        float3 v558 =
            fma(float3((v503 * (v498 * p9))),
                fma(m[18].xxx, (float3(as_type<float>(v551), as_type<float>(v553), as_type<float>(v555)) - m[17].xyz),
                    m[17].xyz),
                v547);
        float3 v573 = fma(float3(exp2(((fma(m[18].z, 5.0f, m[20].x) *
                                        (exp2((log2(v281) * m[20].y)) * (-fma((1.0f - p8), 0.5f, 1.0f)))) *
                                       1.442695f))),
                          (v558 - m[19].xyz), m[19].xyz);
        float3 v583 = float3((fma((-v498), 0.5f, 1.0f) * (v499 * exp2((log2(v506) * m[16].x))))) *
                      float3(as_type<float>(v551), as_type<float>(v553), as_type<float>(v555));
        float3 v585 =
            fma((v583 * m[15].xyz), m[16].yyy,
                select(v573, v558, (uint3(((m[20].x > 0.001f) ? 0xffffffffu : v436.y), 0u, 0u) == uint3(0u)).xxx));
        float v587 = saturate((v281 + v281));
        float v595 = saturate((((m[3].y + -1.0f) + v536) / m[3].y));
        float3 v601 = i.place.xyz - g[14].xyz;
        float v603 = sqrt(dot(v601, v601));
        float2 v605 = float2(v603) - g[239].zw;
        float v607 = saturate((v605.x / (g[239].w - g[239].z)));
        float3 v612 = fma(float3(((v607 * v607) * fma(v607, -2.0f, 3.0f))), (g[242].xyz - g[241].xyz), g[241].xyz);
        float v615 = saturate((v605.y / (g[240].x - g[239].w)));
        float3 v624 =
            fma(float3(as_type<float>(((g[239].w < v603) ? 0x3f800000u : 0u))),
                (fma(float3(((v615 * v615) * fma(v615, -2.0f, 3.0f))), (g[243].xyz - g[242].xyz), g[242].xyz) - v612),
                v612);
        float v627 = exp2((log2(v536) / m[3].z));
        float3 v630 = fma(v624, float3(v627), (v585 * float3((1.0f - v627))));
        float3 v633 = fma(v630, float3(0.5f), (fmax(v585, v630) * float3(0.5f)));
        bool v638 = ((g[154].x != 0.0f) || (as_type<uint>(o[15].x) == 1u)) || (g[205].x == 0.0f);
        float4 v639 = v638 ? v633.xyzz : float4(0);
        if (v638) {
          p10 = v639;
        } else {
          float3 v640 = v601 / float3(v603);
          if (as_type<uint>(o[14].y) == 0u) {
            float v652 = saturate(
                ((((v640.y > 0.0f) ? fmin(((sqrt(dot(v640, v640)) * g[210].z) / v640.y), v603) : v603) - g[210].x) /
                 (g[210].y - g[210].x)));
            float v655 = (v652 * v652) * fma(v652, -2.0f, 3.0f);
            float v657 = g[14].y - g[205].z;
            float v661 = -g[205].y;
            float v662 = v657 * v661;
            float v673 = (v640.y == 0.0f)
                             ? ((v603 * g[205].x) * v662)
                             : ((g[205].x * (exp2((v662 * 1.442695f)) - exp2((((v601.y + v657) * v661) * 1.442695f)))) /
                                (g[205].y * v640.y));
            p12 = (v655 > 0.0f) ? (v655 * v673) : 0.0f;
          } else {
            float3 v678 = g[14].xyz - (float3((-0.0f), (-g[200].x), (-0.0f)) + g[200].yzw);
            float v679 = dot(v678, v678);
            if ((g[206].w * g[206].w) < v679) {
              float v682 = dot(v640, v678);
              float v685 = fmax(fma((-v682), v682, v679), 0.0f);
              float v695 =
                  saturate(((fmin(fmax((sqrt(fma(g[206].z, g[206].z, (-v685))) - v682), 0.0f), v603) - g[210].x) /
                            (g[210].y - g[210].x)));
              float v698 = (v695 * v695) * fma(v695, -2.0f, 3.0f);
              if (v698 > 0.0f) {
                float v700 = v682 + v603;
                float v701 = v685 - g[206].x;
                bool v703 = v682 < 0.0f;
                float v712 = -g[213].x;
                float v721 = as_type<float>(uint(t.m1)) + 0.0f;
                float4 s722 =
                    t.haze.sample(t.s1,
                                  float2(fma(sqrt(saturate((fma(g[206].y, fma(v682, v682, v701), v712) * g[213].y))),
                                             0.9921875f, 0.00390625f),
                                         fma(saturate(((fabs(v682) * g[207].w) * g[213].z)), 0.9921875f, 0.00390625f)),
                                  level(v721));
                float4 s731 =
                    t.haze.sample(t.s1,
                                  float2(fma(sqrt(saturate((fma(g[206].y, fma(v700, v700, v701), v712) * g[213].y))),
                                             0.9921875f, 0.00390625f),
                                         fma(saturate(((fabs(v700) * g[207].w) * g[213].z)), 0.9921875f, 0.00390625f)),
                                  level(v721));
                float4 s737 = t.haze.sample(
                    t.s1,
                    float2(fma(sqrt(saturate((fma(g[206].y, v701, v712) * g[213].y))), 0.9921875f, 0.00390625f),
                           0.00390625f),
                    level(v721));
                float v742 = (v703 && (v700 >= 0.0f)) ? s737.x : 0.0f;
                float v752 =
                    fma(float(int((((v682 > 0.0f) ? 1u : 0u) + (v703 ? ~0u : 0u)))), (s722.x - v742),
                        ((v742 - s731.x) * float(int((((v700 > 0.0f) ? 1u : 0u) + ((v700 < 0.0f) ? ~0u : 0u))))));
                p12 = v698 * (v752 * g[209].w);
              } else {
                p12 = 0.0f;
              }
            } else {
              p12 = 0.0f;
            }
          }
          float v763 = dot(float3(as_type<float>(((!(uint(t.n0) < 4u)) ? t.light[0] : uint(0))),
                                  as_type<float>(((uint(t.n0) > 7u) ? t.light[1] : uint(0))),
                                  as_type<float>(((uint(t.n0) > 11u) ? t.light[2] : uint(0)))),
                           v640);
          float v769 = exp2((log2(saturate(((v763 * 0.5f) + 0.5f))) * g[208].w));
          float v781 = rsqrt(
              fmax(fma((g[205].w + g[205].w), dot(g[212].xyz, v640), fma(g[205].w, g[205].w, 1.0f)), 0.00048828125f));
          float3 v786 = fma(float3((((v781 * (v781 * v781)) * fma((-g[205].w), g[205].w, 1.0f)) * 0.07957747f)),
                            g[209].xyz, fma(float3(v769), (g[207].xyz - g[208].xyz), g[208].xyz));
          float v790 = fma(fma(v769, (g[211].x - g[211].y), g[211].y), (exp2((p12 * (-1.442695f))) + -1.0f), 1.0f);
          float4 v794 = select(float4((v786 * float3((1.0f - v790))), v790), float4(0.0f, 0.0f, 0.0f, 1.0f),
                               (uint4(((p12 > 0.0f) ? ~0u : 0u), 0u, 0u, 0u) == uint4(0u)).xxxx);
          p10 = float4(fma(v633, v794.www, v794.xyz), v639.w);
        }
        p11 = float4(p10.xyz, (saturate((1.0f - g[248].x)) * ((fma((-v587), 2.0f, 3.0f) * (v587 * v587)) *
                                                              fma((-fma(v595, -2.0f, 3.0f)), (v595 * v595), 1.0f))));
      }
      return p11;
    } fragment LayOut cloudLay(LayIn i [[stage_in]], float4 at [[position]], constant LayPictures &t [[buffer(1)]],
                               constant LayBlocks &c [[buffer(0)]]) {
      Sky s = sky(c.g, c.w, c.m, i.flat.zw, t.m0);
      float2 p;
      float cloud,
          thickness = meet(s, c.g, c.m, i.uv.xy, i.way.xyz, i.screen.xyw, i.middle.xy, t.s0, t.base, t.bend, t.fine, p);
      LayOut r;
      r.colour = lay(i, at, t, c.g, c.o, c.m, s, thickness, p.y, p.x, cloud);
      r.note.solid = solid(c.g, c.m, i.flat.zw, cloud) ? word(c.g) : 0;
      return r;
    } fragment void cloudDepth(Note note [[imageblock_data]], constant DepthBlocks &c [[buffer(0)]]) {
      if (note.solid != word(c.g)) discard_fragment();
    }
    // Drawn twice. First where the depth is that of the cloud: there the game has found it solid, "solid" is 1. Then
    // where the cloud is in front of the depth: there it has not, "solid" is 0
    struct Count {
      uint solid;
      atomic_uint seen, wrong;
    };
    [[early_fragment_tests]] fragment void cloudCheck(float4 at [[position]], Note note [[imageblock_data]],
                                                      constant DepthBlocks &c [[buffer(0)]],
                                                      device Count &n [[buffer(26)]]) {
      if (all((uint2(at.xy) & 7) == 0)) atomic_fetch_add_explicit(&n.seen, 1, memory_order_relaxed); // one of 64 pixels
      // every one that is wrong
      if (uint(note.solid == word(c.g)) != n.solid) atomic_fetch_add_explicit(&n.wrong, 1, memory_order_relaxed);
    });
