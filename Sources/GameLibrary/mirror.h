// mirror.h: the reflections. The game walks along the mirrored ray through the depth picture, dozens of steps per
// pixel. This part finds the same places with far fewer reads. Hidden switch "mirror".
//
// The depth pyramid (depth.h) takes notes of each 16x16 pixels of the depth picture on its way: the nearest depth, and
// which of 32 ranges of depth occur at all. Two tiny jobs in a step of their own right after it widen the notes to the
// surroundings of each block. A ray can only hit something where a depth lies between the ray and the ray plus the
// thickness the game allows. So where the notes say that all around there is nothing nearer than the ray, or nothing in
// just these ranges (the ray passes between near leaves and the far background), two to eight steps are taken at once,
// with the same sums as one by one. Every step that could find something is done exactly like the game does it. The
// result is the game's own, not only on average: in tests about one pixel in 20 million differed at all, by one
// rounding step of the image's 16-bit numbers.
//
// The game's program draws unless the image in its table has the very contents the notes are about (depth.h knows that;
// it does not matter whether the reflections read the depth image or the copy). The shader looks at the game's
// constants and at the size of the notes itself, and walks step by step where the short way is not proven.
//
// Included by depth.h, uses its hooks, its numbers for the contents of images and its list of samplers.

static NSString *const mirrorSource = DEPTH_TEXT(
    // ---- the surroundings ---- x = nearest depth (the bits of a float), y = the ranges of depth that occur, one bit e
    // 5 to 9: 1 block to the left and right, 1 to 5 up and down. 10 to 14: 1 up and down, 1 to 5 to the left and right.
    // First to the left and right (slices 0 to 4), then up and down
    static uint2 both(uint2 a, uint2 b) {
      return uint2(as_type<uint>(max(as_type<float>(a.x), as_type<float>(b.x))), a.y | b.y);
    }
    // a block that this pyramid has not looked at: nothing is known about it
    static uint2 note(texture2d<uint, access::read> from, int x, uint y, uint stamp) {
      uint4 n = from.read(uint2(x, y));
      return n.z == stamp ? n.xy : uint2(as_type<uint>(INFINITY), ~0u);
    } kernel void wideRows(texture2d<uint, access::read> from [[texture(0)]],
                           texture2d_array<uint, access::write> to [[texture(1)]], constant uint &stamp [[buffer(0)]],
                           uint2 p [[thread_position_in_grid]]) {
      int w = from.get_width();
      uint2 m = note(from, p.x, p.y, stamp);
      for (int r = 1; r <= 5; r++) {
        m = both(m,
                 both(note(from, max(int(p.x) - r, 0), p.y, stamp), note(from, min(int(p.x) + r, w - 1), p.y, stamp)));
        to.write(uint4(m, 0, 0), p, r - 1);
      }
    } static uint2 pair(texture2d_array<uint, access::read> t, uint2 p, int d, int h, uint s) {
      return both(t.read(uint2(p.x, max(int(p.y) - d, 0)), s).xy, t.read(uint2(p.x, min(int(p.y) + d, h - 1)), s).xy);
    } kernel void wideColumns(texture2d_array<uint, access::read> from [[texture(0)]],
                              texture2d_array<uint, access::write> to [[texture(1)]],
                              uint2 p [[thread_position_in_grid]]) {
      int h = from.get_height();
      uint2 tall = from.read(p, 0).xy;
      for (int r = 1; r <= 5; r++) {
        uint2 m = from.read(p, r - 1).xy;
        for (int d = 1; d <= r; d++) {
          m = both(m, pair(from, p, d, h, r - 1));
          if (d == 1) to.write(uint4(m, 0, 0), p, r + 9);
        }
        to.write(uint4(m, 0, 0), p, r - 1);
        tall = both(tall, pair(from, p, r, h, 0));
        to.write(uint4(tall, 0, 0), p, r + 4);
      }
    }

    // ---- the reflections ----
    // DXMT's table
    struct T1 {
      sampler s0, c0;
      ulong m0;
      sampler s1, c1;
      ulong m1;
      sampler s2, c2;
      ulong m2;
      sampler s3, c3;
      ulong m3;
      sampler s4, c4;
      ulong m4;
      texture2d<float> depth;
      ulong n0;
      texture2d<float> motion;
      ulong n1;
      texture2d<float> noise;
      ulong n2;
      texture2d<float> picture;
      ulong n3;
      texture2d<float> normal;
      ulong n4;
    };
    struct In {
      float4 a [[user(reg1_0)]];
      float4 b [[user(reg1_2)]];
    };
    static float low(ulong m) { return as_type<float>(uint(m)); }
    // the last picture, moved to where things were then
    static float4 colourAt(constant T1 &t, constant float4 *cb, float2 u) {
      if (cb[196].x != 0) u -= fma(t.motion.sample(t.s1, u, bias(cb[44].x + low(t.m1))).xy, 2.0f, -1.0f);
      return float4(t.picture.sample(t.s3, u, bias(low(t.m3))).xyz, 0);
    }
    // the depth is not read as single pixels, so what is read may lie between two depths: then only the nearest depth
    // counts
    constant bool smooth [[function_constant(0)]];
    fragment float4 mirror(In in [[stage_in]], constant T1 &t [[buffer(1)]], constant T0 &c [[buffer(0)]],
                           texture2d_array<uint, access::read> tiles [[texture(0)]]) {
      constant float4 *cb = c.cb0;
      float2 uv = in.a.xy, uv2 = in.b.zw;
      float4 e = t.normal.sample(t.s4, uv2, bias(low(t.m4)));
      if (dot(e, float4(1)) == 0) return colourAt(t, cb, uv);
      // 1 / distance = A * depth + B
      float A = cb[56].z, B = cb[56].w, far = cb[191].z, thick = cb[192].z, lod = low(t.m0),
            d = t.depth.sample(t.s0, uv, level(lod)).x;
      float4 R = cb[175];
      float2 ndc = fma((floor(uv * R.zw) + 0.5f) * R.xy, 2.0f, -1.0f);
      float3 P = float3(ndc.x * cb[70].x, ndc.y * cb[71].y, fma(d, cb[72].z, cb[73].z)) / fma(A, d, B);
      if (P.z < -far) return colourAt(t, cb, uv);
      // the normal (two 12-bit numbers), turned to the camera; the ray r
      uint3 q = uint3(fma(e.xyz, 255.0f, 0.5f));
      uint2 o = q.xy | uint2(q.z << 8 & 3840, q.z << 4 & ~255u);
      float2 f = fma(float2(o), 0.0004884005174972117f, -1.0f);
      float nz = 1 - (fabs(f.x) + fabs(f.y)), m = max(-nz, 0.0f);
      f = select(float2(-m), float2(m), !(f >= 0)) + f;
      float3 n = float3(f, nz);
      n = rsqrt(dot(n, n)) * n;
      float3 N = fma(cb[187].xyz, n.z, fma(cb[185].xyz, n.x, n.y * cb[186].xyz)), V = rsqrt(dot(P, P)) * P;
      float vn = dot(V, N);
      float3 r = fma(N, -(vn + vn), V);
      r = rsqrt(dot(r, r)) * r;
      if (r.z > 0) return colourAt(t, cb, uv);
      // start and end of the ray in the picture (h, in pixels of the target), 1 / distance there (k), and the way per
      // step: x along the longer axis, y along the other, z of 1 / distance, w of a number that stays -1
      float stride = (1 - min(P.z * -0.0099999997764825820f, 1.0f)) * cb[193].x, near = -cb[54].y,
            len = fma(r.z, far, P.z) > near ? (near - P.z) / r.z : far;
      float3 Q = fma(r, len, P);
      float3 a3 = P.z * cb[179].xyw, b3 = Q.z * cb[179].xyw;
      float2 h0 = float2(fma(cb[177].x, P.x, a3.x), fma(cb[178].y, P.y, a3.y)),
             h1 = float2(fma(cb[177].x, Q.x, b3.x), fma(cb[178].y, Q.y, b3.y));
      float k0 = 1 / a3.z, k1 = 1 / b3.z;
      float2 p0 = h0 * k0, p1 = h1 * k1, dd = fma(h1, k1, -p0);
      if (sqrt(dot(dd, dd)) < 9.9999997473787516e-05f) p1 = fma(h1, k1, max(R.x, R.y));
      float2 del = fma(-h0, k0, p1);
      bool steep = fabs(del.x) < fabs(del.y);
      float2 s0 = steep ? p0.yx : p0, dm = steep ? del.yx : del;
      float dir = float(int(dm.x > 0) - int(dm.x < 0)), inv = dir / dm.x, q0 = P.z * k0;
      float4 g = float4(dir, inv * dm.y, inv * (k1 - k0), inv * fma(Q.z, k1, -q0)), D = stride * g;
      float2 nuv = fma(float2(cb[193].y * 13.0f), cb[176].zw, float2(uv.x * 2, uv.y * cb[192].x * 2));
      float j = t.noise.sample(t.s2, nuv, level(low(t.m2))).x;
      float4 s = fma(float4(j), D, float4(s0, k0, q0));
      float2 pu = (steep ? s0.yx : s0) * R.xy, hu = 0;
      float pz = P.z, z = 0;
      bool hit = false;
      float2 sp = steep ? s.yx : s.xy, sk = s.zw, gp = steep ? g.yx : g.xy, gk = g.zw;
      // steps to do; as shares of the picture: the way per step, the start
      float last = any(uv < 0) || any(uv > 1) ? 0.0f : cb[192].w;
      float2 way = (steep ? D.yx : D.xy) * R.xy, start = sp * R.xy;
      // When the step before and this step lie beyond the same edge (0.1% to spare), nothing found and something found
      // out there give the same: the colour of this place, alpha 0.
      if (all(uv == uv2)) {
        float2 x = select(float2(INFINITY), (select(float2(-0.001f), float2(1.001f), way > 0) - start) / way, way != 0);
        last = min(last, min(x.x, x.y) + 2);
      }
      // from 100 m on the game's steps have no length: all steps from the second one on are the same
      if (stride == 0) last = min(last, 2.0f);
      // The loop carries as little as possible from step to step: the more values are alive while the chip waits for
      // the image, the fewer pixels it can work on meanwhile (12 more cost 10% of this whole step of the frame). "zero"
      // is always 0, but the compiler cannot know that, so it does not work out ahead, and keep, what only the short
      // way needs.
      uint2 size = uint2(t.depth.get_width(), t.depth.get_height());
      float2 dsz = float2(size), toTile = R.xy * dsz * 0.0625f, rim = max(0.0005f, 1 / dsz) / R.xy,
             rim2 = 1 / R.xy - rim;
      float A1 = 1 / A, far1 = 1 / far, zero = float(tiles.get_num_mip_levels() - 1);
      // the cases for which the short way is proven, up to 1000 steps
      bool usable = A > 0 && B >= 0 && thick >= 0 && cb[192].w <= 1000 && lod <= 0 &&
                    all(uint2(tiles.get_width(), tiles.get_height()) == (size + 15) / 16);
      // so many steps make a block: then it is never longer than the notes reach | steps to do
      float longest = fabs(cb[193].x) * max(toTile.x, toTile.y),
            K = longest <= 1.4f    ? 8.0f
                : longest <= 3.26f ? 4.0f
                                   : 2.0f,
            left = last;
      if (left > 0) do {
          // like the game: the first step, which comes from the place without noise
          {
            float2 np = fma(gp, stride, sp);
            sk = fma(gk, stride, sk);
            float2 x = fma(gk * stride, 0.5f, sk);
            float zn = x.y / x.x;
            if (zn < -far) break;
            float lo = zn < pz ? zn : pz, hi = zn < pz ? pz : zn,
                  sz = -1 / fma(A, t.depth.sample(t.s0, np * R.xy, level(lod)).x, B);
            if (sz - thick < hi && lo < sz) {
              hit = true;
              break;
            }
            sp = np;
            pz = zn;
            left -= 1;
          }
          // so many steps like the game's (many rays end in the first ones), then as many blocks as possible
          for (int todo = 3;; todo = 8) {
            for (; todo > 0 && left > 0; todo--) {
              float2 np = fma(gp, stride, sp);
              sk = fma(gk, stride, sk);
              float2 x = fma(gk * stride, 0.5f, sk);
              float zn = x.y / x.x;
              if (zn < -far) break;
              float lo = zn < pz ? zn : pz, hi = zn < pz ? pz : zn,
                    sz = -1 / fma(A, t.depth.sample(t.s0, np * R.xy, level(lod)).x, B);
              if (sz - thick < hi && lo < sz) {
                hit = true;
                pu = sp * R.xy;
                break;
              }
              sp = np;
              pz = zn;
              left -= 1;
            }
            if (todo > 0) break; // hit, too far away, or no steps left
            // The places of a block lie within ((K - 1) * way / 2) pixels of the middle one; that / 16 rounded up is
            // how many blocks of the notes around it are needed. 1.5 pixels to spare for rounding and smooth samplers
            if (usable) {
              float s1 = fma(zero, left, stride);
              float2 way = gp * s1, dk = gk * s1, td = way * toTile,
                     need = ceil(fma(fabs(td), (K - 1) * 0.5f, 0.09375f));
              bool tall = need.x <= 1, flat = need.y <= 1;
              // from here to the middle of the next block
              int slice = int(tall ? need.y : flat ? need.x : max(need.x, need.y)) - 1 + (tall ? 5 : flat ? 10 : 0);
              td *= (K + 1) * 0.5f;
              // not near the edges of the picture, where the sampler decides what is read: "limit" steps must be left
              float2 rest = select(float2(INFINITY), (select(rim, rim2, way > 0) - sp) / way, way != 0);
              float limit = max(left + K - min(rest.x, rest.y), 0.001f), one = dk.x * 0.5f, end = dk.x * (K + 0.5f),
                    dlow = min(one, end) * 0.9999f, dhigh = max(one, end) * 1.0001f;
              if (max(need.x, need.y) <= 5 && fabs(sk.y + 1) < 1e-5f && fabs(dk.y) * left < 1e-5f && all(sp > rim) &&
                  all(sp < rim2))
                while (left >= limit) {
                  // low1 and high1: 1 / distance of the ray in this block and the step before it is surely between them
                  // (0.01% to spare, a thousand times the rounding errors). A hit needs a depth between "from" and "to"
                  float low1 = fma(sk.x, 0.99989f, dlow), high1 = fma(sk.x, 1.00011f, dhigh), from = (low1 - B) * A1,
                        to = (high1 / max(1 - high1 * thick, 1e-20f) - B) * A1;
                  uint2 around = tiles.read(uint2(fma(sp, toTile, td)), slice).xy;
                  int a = range(from), b = range(to);
                  if (!(low1 > far1 &&
                        (from > as_type<float>(around.x) || (!smooth && (around.y >> a << a << (31 - b)) == 0))))
                    break;
                  // the same sums as step by step, so that every later step is exactly the same
                  for (int i = 0; i < 2; i++) {
                    sp = fma(gp, stride, sp);
                    sk = fma(gk, stride, sk);
                  }
                  if (K > 2)
                    for (int i = 0; i < 2; i++) {
                      sp = fma(gp, stride, sp);
                      sk = fma(gk, stride, sk);
                    }
                  if (K > 4)
                    for (int i = 0; i < 4; i++) {
                      sp = fma(gp, stride, sp);
                      sk = fma(gk, stride, sk);
                    }
                  left -= K;
                }
            }
            // the ray's distance at the place where it is now
            {
              float2 x = fma(gk * stride, 0.5f, sk);
              pz = x.y / x.x;
            }
          }
        } while (false);
      // the place of the step that hit, and the distance there. "pu" and "pz" are those of the step before
      if (hit) {
        hu = fma(gp, stride, sp) * R.xy;
        float2 x = fma(gk * stride, 0.5f, sk);
        z = x.y / x.x;
      }
      float2 at = uv;
      // halve the step five times; hi is nearer to the eye
      if (hit) {
        float3 c0 = float3(hu, z), c1 = float3(pu, pz), hi = z > pz ? c0 : c1, lo = z > pz ? c1 : c0, mid;
        for (int i = 0; i < 5; i++) {
          mid = fma(hi - lo, 0.5f, lo);
          float sz = -1 / fma(A, t.depth.sample(t.s0, mid.xy, level(lod)).x, B);
          if (sz < mid.z) hi = mid;
          else lo = mid;
        }
        at = fma(hi.xy - lo.xy, 0.5f, lo.xy);
      }
      if (any(at < 0) || any(at > 1)) {
        at = uv2;
        hit = false;
      }
      // fades out toward the edges
      float2 w = fabs(uv - 0.5f) * cb[191].x;
      w.x = cb[176].z * cb[176].y * w.x;
      float2 y = saturate(fabs(at - 0.5f) * 5.0000004768371582f - 1.5000002384185791f),
             v = fma(-fma(y, -2.0f, 3.0f), y * y, 1.0f);
      float fade = v.y * v.x / rsqrt(max(1 - dot(w, w), 0.0f));
      float4 res = colourAt(t, cb, at);
      res.w = hit ? fade : 0;
      return res;
    });

// ---- inside the game ----
// size of the shader's table | where in it the depth image is (the first entry is its sampler) | so many pyramids take
// notes after the last reflections | see mirrorBefore() | room for another size at the earliest after so many
// reflections
enum {
  MIRROR_BYTES = 200,
  MIRROR_DEPTH = 120,
  MIRROR_WANTED = 120,
  MIRROR_MISSES = 60,
  MIRROR_TRIES = 2,
  MIRROR_AGAIN = 30,
  MIRROR_ROOM = 60
};

// 1: the two jobs are ready
static BOOL mirrorOn;
static id<MTLComputePipelineState> mirrorRows, mirrorColumns;
static _Atomic int mirrorReady;
static os_unfair_lock mirrorLock = OS_UNFAIR_LOCK_INIT; // for the rest
// the notes: per block, widened to the left and right, widened all around | the thread they belong to (only compared):
// Metal keeps the uses of an image in order only within one queue, and each queue of DXMT has one thread
static id<MTLTexture> mirrorTile, mirrorAcross, mirrorTiles;
static pthread_t mirrorThread;
// number of the last notes | number of the contents they are about, 0: they are not complete
static uint32_t mirrorStamp;
static uint64_t mirrorIs;
// these notes still have to be widened. Not in the pyramid's own step: the drawing steps after it wait for that one,
// but not for the notes
static __thread uint64_t mirrorDue;
// so many more pyramids take notes | how many times in a row the notes were of no use | so many reflections without
// notes until the next try | notes were made since the last reflections | reflections so far, how many of them the
// short way, and how many when the room was made
static int mirrorWanted, mirrorMissed, mirrorPause;
static BOOL mirrorMade;
static unsigned long mirrorFrames, mirrorFast, mirrorRoomAt;
// each reason once
static _Atomic unsigned mirrorTold;

static void mirrorTell(unsigned what, const char *text) {
  if (!(atomic_fetch_or(&mirrorTold, 1u << what) & 1u << what)) note("mirror: %s\n", text);
}

static void mirrorPrograms(void) { // (depthWork) once
  if (!mirrorOn) return;
  NSError *e = nil;
  id<MTLComputePipelineState> p[2] = {nil, nil};
  NSString *const name[2] = {@"wideRows", @"wideColumns"};
  BOOL good = YES;
  for (int i = 0; i < 2 && good; i++) {
    id<MTLFunction> f = [depthLibrary newFunctionWithName:name[i]];
    p[i] = f ? [depthGpu newComputePipelineStateWithFunction:f error:&e] : nil;
    [f release];
    good = p[i] && p[i].maxTotalThreadsPerThreadgroup >= 32;
  }
  if (!good) {
    note("mirror: the programs could not be made, the original draws: %s\n", e.localizedDescription.UTF8String ?: "?");
    return;
  }
  mirrorRows = p[0];
  mirrorColumns = p[1];
  atomic_store_explicit(&mirrorReady, 1, memory_order_release);
}

// (depthWork) the same program as the game's with our shader in it
static void mirrorMake(DepthPipe *p, MTLRenderPipelineDescriptor *x) {
  if (atomic_load(&mirrorReady) != 1) {
    atomic_store(&p->state, -1);
    return;
  }
  NSError *e = nil;
  x.binaryArchives = nil;
  x.label = @"petit mirror";
  // own[1] is for smooth samplers
  for (int i = 0; i < 2; i++) {
    MTLFunctionConstantValues *v = [[[MTLFunctionConstantValues alloc] init] autorelease];
    BOOL smooth = i, no = NO;
    [v setConstantValue:&smooth type:MTLDataTypeBool atIndex:0];
    for (int k = 1; k < 3; k++) [v setConstantValue:&no type:MTLDataTypeBool atIndex:k];
    id<MTLFunction> f = [depthLibrary newFunctionWithName:@"mirror" constantValues:v error:&e];
    x.fragmentFunction = f;
    p->own[i] = f ? [depthGpu newRenderPipelineStateWithDescriptor:x error:&e] : nil;
    [f release];
  }
  if (!p->own[0] || !p->own[1]) {
    note("mirror: the program does not fit the game's, the original draws: %s\n",
         e.localizedDescription.UTF8String ?: "?");
    atomic_store(&p->state, -1);
    return;
  }
  atomic_store_explicit(&p->state, 1, memory_order_release);
  mirrorTell(0, "ready");
}

// ---- the notes ----
// room for the notes about an image of this size (10 MB at 5120x2880)
static BOOL mirrorRoom(NSUInteger dw, NSUInteger dh) {
  NSUInteger w = (dw + 15) / 16, h = (dh + 15) / 16;
  if (mirrorTiles && mirrorTiles.width == w && mirrorTiles.height == h && mirrorThread == pthread_self()) return YES;
  if (dw < 1024 || dh < 576 || dw * dh > 150000000) {
    mirrorTell(1, "this picture is too small or too large, the original draws");
    return NO;
  }
  // two sizes or threads in turn: only one of them can have notes
  if (mirrorTiles && mirrorFrames - mirrorRoomAt < MIRROR_ROOM) return NO;
  // Metal keeps the old ones until the chip is done with them
  [mirrorTile release];
  [mirrorAcross release];
  [mirrorTiles release];
  mirrorIs = 0;
  mirrorThread = pthread_self();
  mirrorRoomAt = mirrorFrames;
  MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Uint
                                                                               width:w
                                                                              height:h
                                                                           mipmapped:NO];
  d.storageMode = MTLStorageModePrivate;
  d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  mirrorTile = [depthGpu newTextureWithDescriptor:d];
  d.pixelFormat = MTLPixelFormatRG32Uint;
  d.textureType = MTLTextureType2DArray;
  d.arrayLength = 5;
  mirrorAcross = [depthGpu newTextureWithDescriptor:d];
  d.arrayLength = 15;
  mirrorTiles = [depthGpu newTextureWithDescriptor:d];
  if (mirrorTile && mirrorAcross && mirrorTiles) return YES;
  [mirrorTile release];
  [mirrorAcross release];
  [mirrorTiles release];
  mirrorTile = mirrorAcross = mirrorTiles = nil;
  return NO;
}

// a job of the depth pyramid is about to read this image. Shall it take notes? first: it is the first one of this step
static id<MTLTexture> mirrorTakes(id<MTLTexture> depth, BOOL first, uint32_t *stamp) {
  if (atomic_load_explicit(&mirrorReady, memory_order_acquire) != 1 || !os_unfair_lock_trylock(&mirrorLock)) return nil;
  id<MTLTexture> t = nil;
  if (!first) {
    if (mirrorThread == pthread_self()) t = mirrorTile;
  } else if (mirrorWanted > 0 && trialsMay(TRIALS_MIRROR) && mirrorRoom(depth.width, depth.height)) {
    mirrorWanted--;
    mirrorIs = mirrorDue = 0;
    if (!++mirrorStamp) mirrorStamp = 1;
    t = mirrorTile;
  }
  *stamp = mirrorStamp;
  os_unfair_lock_unlock(&mirrorLock);
  return t;
}

// a drawing step is about to begin in this command buffer: the notes of the last pyramid are widened first, in a step
// of our own. The notes are ordinary images, which Metal keeps in order; only within this step we have to say it
static void mirrorWiden(id b) {
  uint64_t is = mirrorDue;
  mirrorDue = 0;
  if ((void *)[(id<MTLCommandBuffer>)b commandQueue] != depthQueue || !os_unfair_lock_trylock(&mirrorLock)) return;
  id<MTLComputeCommandEncoder> k =
      mirrorThread == pthread_self() && mirrorTiles
          ? depthRealNewC(b, @selector(computeCommandEncoderWithDispatchType:), MTLDispatchTypeConcurrent)
          : nil;
  if (k) {
    MTLSize n = MTLSizeMake(mirrorTile.width, mirrorTile.height, 1), s = MTLSizeMake(8, 4, 1);
    SEL set = @selector(setTexture:atIndex:);
    [k setComputePipelineState:mirrorRows];
    depthRealTex(k, set, mirrorTile, 0);
    depthRealTex(k, set, mirrorAcross, 1);
    [k setBytes:&mirrorStamp length:4 atIndex:0];
    [k dispatchThreads:n threadsPerThreadgroup:s];
    [k memoryBarrierWithScope:MTLBarrierScopeTextures];
    [k setComputePipelineState:mirrorColumns];
    depthRealTex(k, set, mirrorAcross, 0);
    depthRealTex(k, set, mirrorTiles, 1);
    [k dispatchThreads:n threadsPerThreadgroup:s];
    depthRealEndC(k, @selector(endEncoding));
    mirrorIs = is;
    mirrorMade = YES;
  }
  os_unfair_lock_unlock(&mirrorLock);
}

// ---- the reflections ----
// once: what the game asks for, and what the shader makes of it. It looks at the same numbers in every frame
static void mirrorSay(DepthStep *c, id<MTLTexture> d) {
  if (atomic_fetch_or(&mirrorTold, 1u << 10) & 1u << 10) return;
  const char *v = [(id<MTLBuffer>)c->table[0] contents];
  uint64_t at = 0;
  float r[5][4];
  static const int row[5] = {56, 175, 191, 192, 193};
  BOOL known = v && c->at[0] + 8 <= [(id<MTLBuffer>)c->table[0] length];
  if (known) memcpy(&at, v + c->at[0], 8);
  for (int i = 0; i < 5 && known; i++) known = at && depthConstants(c, at + row[i] * 16, r[i], NO);
  if (!known) {
    note("mirror: the game's constants are not known here\n");
    return;
  }
  float A = r[0][2], B = r[0][3], thick = r[3][2], steps = r[3][3],
        longest = fabsf(r[4][0]) * fmaxf(r[1][0] * d.width, r[1][1] * d.height) / 16;
  note("mirror: %g steps of %g pixels in a picture of %gx%g, %g m far, %g m thick, depth %g %g: %s\n", steps, r[4][0],
       r[1][2], r[1][3], r[2][2], thick, A, B,
       !(A > 0 && B >= 0 && thick >= 0 && steps <= 1000) ? "step by step like the game"
       : longest <= 1.4f                                 ? "up to 8 at once"
       : longest <= 3.26f                                ? "up to 4 at once"
                                                         : "up to 2 at once");
}

static BOOL mirrorFits(DepthStep *c, int *own) { // may our program draw now?
  const char *p = [(id<MTLBuffer>)c->table[1] contents];
  if (!p || c->at[1] + MIRROR_BYTES > [(id<MTLBuffer>)c->table[1] length]) {
    mirrorTell(2, "the table cannot be read, the original draws");
    return NO;
  }
  uint64_t number;
  memcpy(&number, p + c->at[1] + MIRROR_DEPTH, 8);
  id<MTLTexture> d = depthNamed(c->use, c->uses, number);
  if (!d) {
    mirrorTell(3, "the depth image was not found, the original draws");
    return NO;
  }
  id<MTLTexture> root = depthRoot(d);
  if (!(atomic_fetch_or(&mirrorTold, 1u << 4) & 1u << 4))
    note("mirror: the reflections read a depth image of %lux%lu, format %lu of %lu, %lu levels, usage %lu: %s\n",
         (unsigned long)d.width, (unsigned long)d.height, (unsigned long)d.pixelFormat, (unsigned long)root.pixelFormat,
         (unsigned long)root.mipmapLevelCount, (unsigned long)root.usage,
         depthIsDepth(d.pixelFormat) ? "a depth image itself"
         : root.mipmapLevelCount > 1 ? "with smaller levels"
         : depthIs(root)             ? "the copy"
                                     : "an unknown one");
  uint64_t is = depthIs(root);
  if (!is || is != mirrorIs || mirrorThread != pthread_self()) {
    if (mirrorMade)
      mirrorTell(5, is ? "the notes are about another image, the original draws"
                       : "something writes to the depth image after the notes were made, the original draws");
    return NO;
  }
  if ((d.pixelFormat != MTLPixelFormatR32Float && !depthIsDepth(d.pixelFormat)) || !depthPlain(d)) {
    mirrorTell(6, "the depth image is seen in another way, the original draws");
    return NO;
  }
  // sizes, constants and the detail level are looked at by the shader
  memcpy(&number, p + c->at[1], 8);
  uint8_t kind = depthSampler(number);
  *own = kind != 1;
  if (*own) mirrorTell(7, "the depth is read smoothly, so only the nearest depth counts");
  mirrorSay(c, d);
  return YES;
}

// DXMT draws the reflections. Which of our programs may do it? -1: the game's own
static int mirrorBefore(id e, DepthStep *c) {
  if (!trialsMay(TRIALS_MIRROR) || atomic_load_explicit(&c->pipe->state, memory_order_acquire) != 1 ||
      !os_unfair_lock_trylock(&mirrorLock))
    return -1;
  int own = -1;
  BOOL fits = NO;
  @try {
    mirrorFrames++;
    if (mirrorPause) mirrorPause--;
    BOOL made = mirrorMade;
    mirrorMade = NO;
    fits = mirrorFits(c, &own);
    if (fits) mirrorMissed = 0;
    else if (made && ++mirrorMissed >= MIRROR_MISSES) {
      mirrorMissed = MIRROR_MISSES - MIRROR_TRIES;
      mirrorPause = MIRROR_AGAIN;
      mirrorTell(8, "the notes are of no use here, they are only tried now and then");
    }
    mirrorWanted = mirrorPause ? 0 : MIRROR_WANTED;
    if (fits) {
      trialsUsed(TRIALS_MIRROR);
      [(id<MTLRenderCommandEncoder>)e setFragmentTexture:mirrorTiles atIndex:0];
      mirrorFast++;
      mirrorTell(9, "the reflections are drawn the short way");
    }
    if (mirrorFrames == 600 || mirrorFrames == 36000)
      note("mirror: %lu of the first %lu reflections were drawn the short way\n", mirrorFast, mirrorFrames);
  } @catch (NSException *x) {
    depthOops(x);
    fits = NO;
  }
  os_unfair_lock_unlock(&mirrorLock);
  return fits ? own : -1;
}
