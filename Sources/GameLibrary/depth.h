// depth.h: what the reflections have to know about the depth picture. Hidden switch "depth" (part of "graphics"), on
// unless there is a file off-depth.
//
// Three times per frame the game draws its depth image, which only the chip's drawing hardware writes, into an ordinary
// image of numbers for its shaders to read. With that:
//   1. (switch "mirror") The reflections walk through the depth picture in big steps, see mirror.h. The notes they need
//      for that are taken by the pyramid on its way, because it reads every depth anyway.
// Two more things are in here, tested, and off for good (depthLeaves and depthReads below are constants), because in
// the game they bring next to nothing:
//   2. The pyramid can read the depth image itself, which is stored compressed, instead of the copy: 59 MB less to
//      fetch from memory, but next to the short reflections that is only about 0.04 ms per frame. And it is the only
//      thing here that needs a fence of its own.
//   3. The third copy can be left out when nothing has written to the depth image since the second one. That saves 0.24
//      ms, but only in frames without any figure in the picture (62 of 1527 recorded ones): figures are drawn after the
//      light, and they write their depth then.
//
// How does the library know what is in an image? It never looks, and it never guesses: the contents of an image have a
// number.
//   - Whatever writes to an image takes the number away. Every way in which DXMT can write to an image is watched, and
//     a test at the start checks that none of them is missed on this macOS. A drawing step that has the depth image but
//     does not change it (no depth state that writes, or only where the depth is equal; nothing cleared, everything
//     kept) leaves the number.
//   - The game's copy draw gives the number of the depth image to the copy. This happens only if it is certain that it
//     copies pixel by pixel: the known pair of shaders, one triangle over all of the picture, no blending, both images
//     of the same size, an ordinary sampler, and the four constants that could move or stretch the picture are 1, 1, 0,
//     0. The constants are read where the chip will read them.
//   - So equal numbers mean equal contents, whatever happened in between. If anything is not exactly as expected, there
//     is no number, and everything is drawn as ever.
//
// Order, only for 2: DXMT orders its steps with fences and does not know that the pyramid reads the depth image. For
// what was written before that is no problem: the pyramid waits for the copy, and the copy has waited for the depth
// image. If any other step had the depth image in between, the pyramid reads the copy. The next step that has the depth
// image, or copies into it, waits for the pyramid with a fence of our own.
//
// groups.h asks depthPyramid() for the program of the pyramid's first job.
//
// On a chip other than the M5 the notes are tested first, see depthProof. If they are wrong, nothing here is used.

#define PETIT_DEPTH 1
#include <os/lock.h>
#ifndef DEPTH_COPY // test builds look for the names of their own shaders
// draws the depth into an image of its own
#define DEPTH_COPY "ps_16e29026_4b4b89ac1d4568875f28f5b50d2bc1041a43714a"
// its corners: they depend on nothing but the number of the corner, and row 130 of the constants moves the picture.
// Seen from the side where they run counterclockwise
#define DEPTH_CORNERS \
  "vs_02203985_d68856551ac5f524770480744c4605d1bfb64fa2", "vs_02203985_4e7a2e11c12c8803708e402296a41ba5a01f4d5a"
// the reflections, for mirror.h
#define DEPTH_MIRROR "ps_a886a432_4b4b89ac1d4568875f28f5b50d2bc1041a43714a"
#endif
enum {
  DEPTH_IMAGES = 16,
  DEPTH_USES = 32,
  DEPTH_STATES = 512,
  DEPTH_SAMPLERS = 512,
  DEPTH_PIPES = 48,
  DEPTH_COPIES = 1,
  DEPTH_REFLECTS = 2,
  DEPTH_ROW = 130,
  DEPTH_KEPT = 64,
  DEPTH_GUARDS = 4
};

#define DEPTH_TEXT(...) @ #__VA_ARGS__
static NSString *const depthHead = @"#include <metal_stdlib>\nusing namespace metal;\n";
static NSString *const depthSource = DEPTH_TEXT(
    struct PyramidTable {
      sampler s0, c0;
      ulong ms0;
      texture2d<float> t0;
      ulong mt0;
      texture2d<float, access::write> u0;
      ulong mu0;
      texture2d<float, access::write> u1;
      ulong mu1;
      texture2d<float, access::write> u2;
      ulong mu2;
      texture2d<float, access::write> u3;
      ulong mu3;
      texture2d<float, access::write> u4;
      ulong mu4;
    };
    struct T0 { constant float4 *cb0; };
    constant bool deep [[function_constant(1)]];   // reads the depth image itself instead of the copy
    constant bool noting [[function_constant(2)]]; // takes notes for mirror.h
    // for mirror.h: four ranges per doubling of the depth, from 1/1024 to 1/4
    static int range(float d) { return clamp((as_type<int>(d) >> 21) - 468, 0, 31); }
    // The first job of the depth pyramid, word for word as in groups.h but for the image it reads, and for the notes:
    // 16 threads look at 16x16 pixels of the depth picture, which is one block of the notes. x = the nearest depth in
    // it (the bits of a float), y = which of 32 ranges of depth occur at all, z = number of these notes. What is no
    // depth (not a number, outside 0 to 1) counts as infinitely near and in all ranges, so nothing is skipped there.
    kernel void pyramid(uint3 gr [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
                        ushort sg [[simdgroup_index_in_threadgroup]], constant PyramidTable &t [[buffer(1)]],
                        constant T0 &k [[buffer(0)]], texture2d<float> z [[texture(29), function_constant(deep)]],
                        texture2d<uint, access::write> tiles [[texture(30), function_constant(noting)]],
                        constant uint &stamp [[buffer(28), function_constant(noting)]]) {
      texture2d<float> d = t.t0;
      if (deep) d = z;
      constant float4 *c = k.cb0;
      uint wide = uint(c[0].z + 1e-10) + 7, across = wide >> 3,
           tile = uint(c[1].x + 1e-10) + gr.x * 4 + sg * 2 + (lane >> 4);
      uint2 at = wide < 8 ? uint2(~0u) : uint2(tile % across, tile / across),
            p = at * 4 + uint2((lane & 1) | (lane >> 1 & 2), (lane >> 1 & 1) | (lane >> 2 & 2));
      uint first = uint(c[0].x * 4), end = uint(min((c[0].x + 1) * 4, c[0].y));
      float2 size = c[0].x == 0 ? c[3].xy * 0.5 : c[0].zw, from = float2(d.get_width(), d.get_height());
      float4 v;
      bool whole = all(from == size * 2) && all(abs(c[2].zw * from - 1) < 1e-4);
      float4 g[4];
      if (whole)
        for (uint i = 0; i < 4; i++)
          g[i] = d.gather(t.s0, min((float2(p * 2 + uint2(i & 1, i >> 1)) + 0.5) / size, 1.0));
      else
        for (uint i = 0; i < 4; i++) {
          float2 uv = (float2(p * 2 + uint2(i & 1, i >> 1)) + 0.5) / size;
          float4 a = min(c[2].zwzw * float4(-0.5, 0.5, 0.5, 0.5) + uv.xyxy, 1.0),
                 b = min(c[2].zwzw * float4(-0.5, -0.5, 0.5, -0.5) + uv.xyxy, 1.0);
          g[i] = float4(d.sample(t.s0, a.xy, level(0)).x, d.sample(t.s0, a.zw, level(0)).x,
                        d.sample(t.s0, b.zw, level(0)).x, d.sample(t.s0, b.xy, level(0)).x);
        }
      if (noting) {
        constexpr sampler N(filter::nearest, address::clamp_to_edge, coord::pixel);
        float m = 0;
        uint u = 0;
        bool in = all(at < uint2(tiles.get_width(), tiles.get_height()));
        // if it is not exactly two to one, these are other pixels
        if (in)
          for (uint i = 0; i < 4; i++) {
            float4 q = whole ? g[i] : d.gather(N, float2(p * 4 + uint2(i & 1, i >> 1) * 2 + 1));
            // the same ranges as in range()
            bool4 ok = q >= 0 && q <= 1;
            float4 x = select(float4(INFINITY), q, ok);
            m = max(m, max(max(x.x, x.y), max(x.z, x.w)));
            uint4 b = uint4(1) << uint4(clamp((as_type<int4>(q) >> 21) - 468, 0, 31));
            u |= all(ok) ? b.x | b.y | b.z | b.w : ~0u;
          }
        m = quad_max(m);
        u = quad_or(u);
        m = max(m, simd_shuffle_xor(m, 4));
        u |= simd_shuffle_xor(u, 4);
        m = max(m, simd_shuffle_xor(m, 8));
        u |= simd_shuffle_xor(u, 8);
        if (!(lane & 15) && in) tiles.write(uint4(as_type<uint>(m), u, stamp, 0), at);
      }
      v = min(min(float4(g[0].y, g[1].y, g[2].y, g[3].y), float4(g[0].z, g[1].z, g[2].z, g[3].z)),
              min(float4(g[0].x, g[1].x, g[2].x, g[3].x), float4(g[0].w, g[1].w, g[2].w, g[3].w)));
      for (uint i = 0; i < 4; i++) t.u0.write(float4(v[i]), p * 2 + uint2(i & 1, i >> 1));
      if (first + 1 >= end) return;
      float x = min(min(v.z, v.w), min(v.x, v.y));
      t.u1.write(float4(x), p);
      if (first + 2 >= end) return;
      x = min(x, quad_shuffle_xor(x, 1));
      x = min(quad_shuffle_xor(x, 2), x);
      if (!(lane & 3)) t.u2.write(float4(x), p >> 1);
      if (first + 3 >= end) return;
      x = min(x, simd_shuffle_xor(x, 4));
      x = min(simd_shuffle_xor(x, 8), x);
      if (!(lane & 15)) {
        t.u3.write(float4(x), at);
        t.u4.write(float4(x), at);
      }
    }
    // The same notes, taken by a job of their own: for the case that the game's own program does the pyramid. Each 32
    // threads of a group look at one block.
    kernel void notes(uint2 gr [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
                      ushort sg [[simdgroup_index_in_threadgroup]], texture2d<float> z [[texture(29)]],
                      texture2d<uint, access::write> tiles [[texture(30)]], constant uint &stamp [[buffer(28)]]) {
      uint2 at = gr * uint2(4, 2) + uint2(sg & 3, sg >> 2);
      if (any(at >= uint2(tiles.get_width(), tiles.get_height()))) return;
      constexpr sampler N(filter::nearest, address::clamp_to_edge, coord::pixel);
      float m = 0;
      uint u = 0;
      for (uint i = 0; i < 2; i++) {
        uint n = lane * 2 + i;
        float4 q = z.gather(N, float2(at * 16 + uint2(n & 7, n >> 3) * 2 + 1));
        bool4 ok = q >= 0 && q <= 1;
        float4 x = select(float4(INFINITY), q, ok);
        m = max(m, max(max(x.x, x.y), max(x.z, x.w)));
        u |= all(ok) ? 1u << range(q.x) | 1u << range(q.y) | 1u << range(q.z) | 1u << range(q.w) : ~0u;
      }
      m = simd_max(m);
      u = simd_or(u);
      if (!lane) tiles.write(uint4(as_type<uint>(m), u, stamp, 0), at);
    });

// an image and the number of its contents
typedef struct {
  void *image;
  uint64_t is;
} DepthImage;

// one of the game's programs; for the reflections: 1 our own two are ready, -1 never
typedef struct {
  id pipe;
  int kind;
  _Atomic int state;
  id own[2];
} DepthPipe;

// the open drawing step of this thread, if it draws into one image and has no depth image
typedef struct {
  id step, target, root, table[2], corners, use[DEPTH_USES], from;
  NSUInteger at[2], cornersAt, w, h, cull, winding;
  unsigned uses;
  DepthPipe *pipe;
  // had, gets: number of the contents before, and after this step
  BOOL whole, keeps, covers, inside, lines, other;
  uint64_t had, gets;
} DepthStep;

// the switch, and the two things that are off for good | 1 the test has passed, -1 never | the programs are made there,
// one after the other
static BOOL depthOn;
static const BOOL depthLeaves = NO, depthReads = NO;
static _Atomic int depthReady;
static id<MTLDevice> depthGpu;
static id<MTLLibrary> depthLibrary;
static dispatch_queue_t depthWork;
// for the next three lines and depthGuards
static os_unfair_lock depthLock = OS_UNFAIR_LOCK_INIT;
// numbers are never given twice
static DepthImage depthImages[DEPTH_IMAGES];
static _Atomic int depthImageCount;
static uint64_t depthNumber;

static struct {
  uint64_t number;
  uint8_t kind;
} depthSamplers[DEPTH_SAMPLERS];

static unsigned depthSamplerCount;
// depth states that change no depth, kept, so that no other state can get the address of one
static id depthStates[DEPTH_STATES];
static unsigned depthStateCount;
// only added to, and kept for ever
static DepthPipe depthPipes[DEPTH_PIPES];
static _Atomic int depthPipeCount;
// the pyramid's first job: [reads the depth image itself][takes notes] | the job that only takes notes
static _Atomic(id) depthPyramids[2][2], depthNoter;
// depthQueue: where that step went (only compared) | depthNow: the step in depthStep, for a quick compare | the open
// step that has a depth image with a number, and that image
static __thread DepthStep depthStep;
static __thread void *depthQueue;
static _Atomic(void *) depthNow, depthLayer, depthLayerImage;

// the depth image (kept) that the last copy was made from, and the copy: what the pyramid may read instead
static __thread struct {
  id image, root;
  void *to;
  uint64_t is;
  unsigned steps;
} depthDeep;

// the open computing step: what it uses, number of the contents it takes notes about, the last contents it has read,
// the fence of the depth image it reads
static __thread struct {
  id step, use[DEPTH_USES];
  unsigned uses;
  uint64_t notes, seen;
  id<MTLFence> fence;
} depthJob;

// the next step that has this depth image must wait for the pyramid that read it (depthLock) | how many there are
static struct {
  void *root;
  id<MTLFence> fence;
} depthGuards[DEPTH_GUARDS];

static _Atomic int depthGuarded;
// when did the chip last get the order to write into a buffer? Each buffer has two places: two buffers may share one of
// them, but hardly ever both
static _Atomic uint32_t depthWritten[2][16384];
// copies, left out, pyramids, of the depth image itself
static _Atomic unsigned depthTold;
static unsigned long depthTally[4];

// each reason once
static void depthTell(unsigned what, const char *text) {
  if (!(atomic_fetch_or(&depthTold, 1u << what) & 1u << what)) note("depth: %s\n", text);
}

// nothing may ever be thrown into DXMT
static void depthOops(NSException *x) {
  atomic_store(&depthReady, -1);
  atomic_store(&depthNow, NULL);
  atomic_store(&depthLayer, NULL);
  note("depth: %s, doing nothing from now on\n", x.reason.UTF8String ?: "?");
}

// ---- which contents have a number? ----
// a view shows the memory of another image
static id depthRoot(id t) { return czRoot(t); }

static uint64_t depthDrop(void *image) { // something writes to this image. What was its number?
  uint64_t is = 0;
  if (!atomic_load_explicit(&depthImageCount, memory_order_acquire)) return 0;
  os_unfair_lock_lock(&depthLock);
  int n = atomic_load(&depthImageCount);
  for (int i = 0; i < n; i++)
    if (depthImages[i].image == image) {
      is = depthImages[i].is;
      depthImages[i] = depthImages[n - 1];
      atomic_store(&depthImageCount, n - 1);
      break;
    }
  os_unfair_lock_unlock(&depthLock);
  return is;
}

// a free fence for the reader of this depth image; or, ends: the fence of a reader that nobody has waited for yet. Else
// nil
static id<MTLFence> depthGuard(void *root, BOOL ends) {
  id<MTLFence> f = nil;
  if (ends && !atomic_load_explicit(&depthGuarded, memory_order_acquire)) return nil;
  os_unfair_lock_lock(&depthLock);
  for (int i = 0; i < DEPTH_GUARDS && !f; i++)
    if (depthGuards[i].root == (ends ? root : NULL)) {
      f = depthGuards[i].fence;
      depthGuards[i].root = ends ? NULL : root;
      atomic_fetch_add(&depthGuarded, ends ? -1 : 1);
    }
  os_unfair_lock_unlock(&depthLock);
  return f;
}

// hangs on an image and goes with it: another image may get the same address
@interface PetitDepthEnd : NSObject {
@public
  void *image;
}
@end
@implementation PetitDepthEnd

- (void)dealloc {
  depthDrop(image);
  while (depthGuard(image, YES)) {}
  [super dealloc];
}

@end
static char depthKey;

static void depthPut(id image, uint64_t is) {
  if (!objc_getAssociatedObject(image, &depthKey)) {
    PetitDepthEnd *e = [[PetitDepthEnd alloc] init];
    e->image = image;
    objc_setAssociatedObject(image, &depthKey, e, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [e release];
  }
  os_unfair_lock_lock(&depthLock);
  int n = atomic_load(&depthImageCount), i = 0;
  while (i < n && depthImages[i].image != image) i++;
  // full: the first one has to go, nobody has asked for it for long
  if (i == DEPTH_IMAGES) {
    memmove(depthImages, depthImages + 1, sizeof depthImages - sizeof *depthImages);
    i--;
  } else if (i == n) n++;
  depthImages[i] = (DepthImage){image, is};
  atomic_store_explicit(&depthImageCount, n, memory_order_release);
  os_unfair_lock_unlock(&depthLock);
}

static uint64_t depthIs(id image) {
  uint64_t is = 0;
  if (!atomic_load_explicit(&depthImageCount, memory_order_acquire)) return 0;
  os_unfair_lock_lock(&depthLock);
  for (int i = 0, n = atomic_load(&depthImageCount); i < n && !is; i++)
    if (depthImages[i].image == image) is = depthImages[i].is;
  os_unfair_lock_unlock(&depthLock);
  return is;
}

// from now on it has one
static uint64_t depthNumberOf(id image) {
  uint64_t is = depthIs(image);
  if (is) return is;
  os_unfair_lock_lock(&depthLock);
  is = ++depthNumber;
  os_unfair_lock_unlock(&depthLock);
  depthPut(image, is);
  return is;
}

// in 1/15 seconds
static uint32_t depthClock(void) { return (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >> 26); }

// not by the object: a new one often gets the place of one that has just gone
static _Atomic uint32_t *depthWhen(id<MTLBuffer> b, int i) {
  return &depthWritten[i][(b.gpuAddress + b.length) * (i ? 0x9FB21C651E98DF25ull : 0x9E3779B97F4A7C15ull) >> 50];
}

// written in the last second?
static BOOL depthRecent(id buffer) {
  uint32_t t = depthClock();
  return t - atomic_load_explicit(depthWhen(buffer, 0), memory_order_relaxed) < 15 &&
         t - atomic_load_explicit(depthWhen(buffer, 1), memory_order_relaxed) < 15;
}

static void depthWrites(id r) { // the chip is about to write to this image or buffer
  if (!r) return;
  if (![r respondsToSelector:@selector(parentTexture)]) {
    if (![r respondsToSelector:@selector(gpuAddress)]) return;
    uint32_t t = depthClock();
    atomic_store_explicit(depthWhen(r, 0), t, memory_order_relaxed);
    atomic_store_explicit(depthWhen(r, 1), t, memory_order_relaxed);
    return;
  }
  if (atomic_load_explicit(&depthImageCount, memory_order_relaxed)) depthDrop(depthRoot(r));
}

// ---- the depth image itself ----
static void depthForget(void) {
  id z = depthDeep.image;
  depthDeep.image = depthDeep.root = nil;
  depthDeep.to = NULL;
  [z release];
}

static void depthKeep(id z, id to, uint64_t is) {
  [z retain];
  depthForget();
  depthDeep.image = z;
  depthDeep.root = depthRoot(z);
  depthDeep.to = to;
  depthDeep.is = is;
  depthDeep.steps = 0;
}

static void depthTouched(id e, id image, BOOL draws) { // this step has the depth image itself, or copies into it
  if (image == depthDeep.root) depthForget(); // now the pyramid may no longer read it: nobody would know the order
  // later ones wait for this one: DXMT sees to that
  for (id<MTLFence> f; image && (f = depthGuard(image, YES));) {
    if (draws) [(id<MTLRenderCommandEncoder>)e waitForFence:f beforeStages:MTLRenderStageFragment];
    else [(id<MTLBlitCommandEncoder>)e waitForFence:f];
  }
}

static id (*depthRealSampler)(id, SEL, MTLSamplerDescriptor *), (*depthRealState)(id, SEL, MTLDepthStencilDescriptor *);

// 1: the nearest pixel, 2: smooth, and at the edge the last pixel, 3: anything else. Metal gives the number of a
// sampler that is gone to the next one: the last one counts
static id depthSamplerHook(id d, SEL s, MTLSamplerDescriptor *x) {
  id p = depthRealSampler(d, s, x);
  if (!p || !x.supportArgumentBuffers) return p;
  uint64_t number = [(id<MTLSamplerState>)p gpuResourceID]._impl;
  uint8_t kind =
      !x.normalizedCoordinates || x.maxAnisotropy > 1 || x.compareFunction != MTLCompareFunctionNever            ? 3
      : x.minFilter == MTLSamplerMinMagFilterNearest && x.magFilter == MTLSamplerMinMagFilterNearest             ? 1
      : x.sAddressMode == MTLSamplerAddressModeClampToEdge && x.tAddressMode == MTLSamplerAddressModeClampToEdge ? 2
                                                                                                                 : 3;
  os_unfair_lock_lock(&depthLock);
  unsigned i = 0;
  while (i < depthSamplerCount && depthSamplers[i].number != number) i++;
  if (i < DEPTH_SAMPLERS) {
    depthSamplers[i].number = number;
    depthSamplers[i].kind = kind;
    if (i == depthSamplerCount) depthSamplerCount++;
  }
  os_unfair_lock_unlock(&depthLock);
  return p;
}

static uint8_t depthSampler(uint64_t number) {
  uint8_t k = 0;
  os_unfair_lock_lock(&depthLock);
  for (unsigned i = 0; i < depthSamplerCount && !k; i++)
    if (depthSamplers[i].number == number) k = depthSamplers[i].kind;
  os_unfair_lock_unlock(&depthLock);
  return k;
}

// notes the ones that write no depth, or only where it is the same already
static id depthStateHook(id d, SEL s, MTLDepthStencilDescriptor *x) {
  id p = depthRealState(d, s, x);
  if (!p || (x.depthWriteEnabled && x.depthCompareFunction != MTLCompareFunctionEqual &&
             x.depthCompareFunction != MTLCompareFunctionNever))
    return p;
  os_unfair_lock_lock(&depthLock);
  unsigned i = 0;
  while (i < depthStateCount && depthStates[i] != p) i++;
  if (i == depthStateCount && i < DEPTH_STATES) depthStates[depthStateCount++] = [p retain];
  os_unfair_lock_unlock(&depthLock);
  return p;
}

static BOOL depthQuiet(id state) {
  BOOL q = NO;
  os_unfair_lock_lock(&depthLock);
  for (unsigned i = 0; i < depthStateCount && !q; i++) q = depthStates[i] == state;
  os_unfair_lock_unlock(&depthLock);
  return q;
}

// ---- does this draw copy the depth image pixel by pixel? ----
// the image with this number in a shader's table
static id<MTLTexture> depthNamed(id const *use, unsigned uses, uint64_t number) {
  return czListed(use, MIN(uses, (unsigned)DEPTH_USES), number);
}

// one picture, seen as it is, in memory of its own that only the chip can reach
static BOOL depthPlain(id<MTLTexture> t) {
  id<MTLTexture> r = depthRoot(t);
  return t.swizzle.red == MTLTextureSwizzleRed && t.textureType == MTLTextureType2D &&
         r.textureType == MTLTextureType2D && r.mipmapLevelCount == 1 && r.arrayLength == 1 && r.sampleCount == 1 &&
         r.storageMode == MTLStorageModePrivate && !r.heap && !r.buffer && !r.iosurface;
}

static BOOL depthIsDepth(MTLPixelFormat f) {
  return f == MTLPixelFormatDepth32Float_Stencil8 || f == MTLPixelFormatDepth32Float;
}

// four numbers, as the chip will see them
static BOOL depthConstants(DepthStep *c, uint64_t from, float *to, BOOL say) {
  for (unsigned i = 0; i < MIN(c->uses, (unsigned)DEPTH_USES); i++) {
    if ([c->use[i] respondsToSelector:@selector(parentTexture)] ||
        ![c->use[i] respondsToSelector:@selector(gpuAddress)])
      continue;
    id<MTLBuffer> b = c->use[i];
    uint64_t at = b.gpuAddress, size = b.length;
    if (from < at || from >= at + size) continue;
    // then they are not there yet
    if (b.storageMode == MTLStorageModePrivate || !b.contents) {
      if (say) depthTell(2, "the constants of the copy are in memory that only the chip can read");
      return NO;
    }
    if (depthRecent(b)) {
      if (say) depthTell(3, "the chip itself writes the constants of the copy");
      return NO;
    }
    if (from - at + 16 > size) return NO;
    memcpy(to, (const char *)b.contents + (from - at), 16);
    return YES;
  }
  if (say) depthTell(4, "the constants of the copy are in a buffer that is not known");
  return NO;
}

static BOOL depthCopies(DepthStep *c, id *from) {
  id<MTLTexture> to = c->target;
  if (!c->whole || !c->covers || !c->inside || c->lines ||
      (c->cull && (c->cull == MTLCullModeFront) == (c->winding == MTLWindingCounterClockwise)) ||
      to.pixelFormat != MTLPixelFormatR32Float || !depthPlain(to)) {
    depthTell(5, "a copy is drawn in another way");
    return NO;
  }
  const char *t = [(id<MTLBuffer>)c->table[1] contents], *v = [(id<MTLBuffer>)c->corners contents];
  if (!t || !v || c->at[1] + 40 > [(id<MTLBuffer>)c->table[1] length] ||
      c->cornersAt + 8 > [(id<MTLBuffer>)c->corners length]) {
    depthTell(6, "the tables of the copy cannot be read");
    return NO;
  }
  // sampler, sampler for cubes, detail bias, depth image, -
  uint64_t n[5], at;
  memcpy(n, t + c->at[1], sizeof n);
  memcpy(&at, v + c->cornersAt, 8);
  id<MTLTexture> z = depthNamed(c->use, c->uses, n[3]);
  if (!z) {
    depthTell(7, "the depth image was not found");
    return NO;
  }
  if (!depthIsDepth(z.pixelFormat) || !depthPlain(z) || z.width != to.width || z.height != to.height) {
    depthTell(8, "a copy of another kind or size");
    return NO;
  }
  // a smooth one is as good, as every pixel is met in its middle: no difference in 160 copies of 80 sizes
  uint8_t kind = depthSampler(n[0]);
  if (kind != 1 && kind != 2) {
    depthTell(9,
              kind ? "the copy is made with an unusual sampler" : "the copy is made with a sampler that is not known");
    return NO;
  }
  float k[4];
  if (!at || !depthConstants(c, at + DEPTH_ROW * 16, k, YES)) return NO;
  if (k[0] != 1 || k[1] != 1 || k[2] != 0 || k[3] != 0) {
    if (!(atomic_load(&depthTold) & 1u << 10))
      note("depth: the copy is moved or stretched: %g %g %g %g\n", k[0], k[1], k[2], k[3]);
    atomic_fetch_or(&depthTold, 1u << 10);
    return NO;
  }
  *from = z;
  return YES;
}

// the last one is only called
static void (*depthRealSet)(id, SEL, id), (*depthRealTex)(id, SEL, id, NSUInteger), (*depthRealEndC)(id, SEL);
static id (*depthRealNewC)(id, SEL, NSUInteger);
#include "mirror.h"

// before a draw. 1: leave it out. *back: our own program is in place, this one has to come back afterwards
static int depthDraws(id e, BOOL plain, id *back) {
  DepthStep *c = &depthStep;
  DepthPipe *p = c->pipe;
  if (!p) {
    c->other = YES;
    return 0;
  }
  @try {
    if (p->kind == DEPTH_REFLECTS) {
      c->other = YES;
      int own = mirrorBefore(e, c);
      if (own >= 0) {
        depthRealSet(e, @selector(setRenderPipelineState:), p->own[own]);
        *back = p->pipe;
      }
      return 0;
    }
    id z = nil;
    BOOL first = !c->other && !c->gets, yes = plain && first && depthCopies(c, &z);
    depthTally[0]++;
    c->gets = 0;
    if (!yes) {
      c->other = YES;
      return 0;
    }
    c->gets = depthNumberOf(depthRoot(z));
    c->from = z;
    depthTell(11, "the copy shows the depth image pixel by pixel");
    BOOL same = c->had == c->gets && c->keeps && depthLeaves;
    if (same) {
      depthTally[1]++;
      depthTell(12, "a copy of a depth image that has not changed is left out");
    }
    if (depthTally[0] == 1800 || depthTally[0] == 108000)
      note("depth: %lu of the first %lu copies were left out, %lu of %lu depth pyramids read the depth image itself\n",
           depthTally[1], depthTally[0], depthTally[3], depthTally[2]);
    return same;
  } @catch (NSException *x) { depthOops(x); }
  return 0;
}

// ---- the depth pyramid ----
typedef struct {
  id<MTLTexture> from, notes;
  uint64_t is;
  uint32_t stamp;
  BOOL deep;
} DepthLook;

// a job of the pyramid: does it read a depth picture, and may ours read the depth image itself, and take notes?
static BOOL depthLook(id table, NSUInteger offset, DepthLook *l) {
  const char *p = [(id<MTLBuffer>)table contents];
  if (!p) return NO;
  uint64_t number;
  memcpy(&number, p + offset + 24, 8);
  id<MTLTexture> d = depthNamed(depthJob.use, depthJob.uses, number);
  if (!d) {
    depthTell(13, "the image the depth pyramid reads was not found");
    return NO;
  }
  // the later jobs read the pyramid itself, which has several levels
  if ((d.pixelFormat != MTLPixelFormatR32Float && !depthIsDepth(d.pixelFormat)) || !depthPlain(d)) return NO;
  id root = depthRoot(d);
  l->is = depthNumberOf(root);
  l->deep = depthReads && depthDeep.image && depthDeep.to == (void *)root && depthDeep.is == l->is;
  if (l->deep && !depthJob.fence && !(depthJob.fence = depthGuard(depthDeep.root, NO))) l->deep = NO;
  l->from = l->deep ? depthDeep.image : d;
  l->notes = !depthJob.notes || depthJob.notes == l->is ? mirrorTakes(d, !depthJob.notes, &l->stamp) : nil;
  return YES;
}

// the images of our own program: DXMT uses none of these places
static void depthBind(id<MTLComputeCommandEncoder> e, const DepthLook *l, BOOL reads) {
  if (reads) depthRealTex(e, @selector(setTexture:atIndex:), czNow(l->from), 29);
  if (l->deep) depthTell(14, "the depth pyramid reads the depth image itself");
  if (l->notes) {
    depthRealTex(e, @selector(setTexture:atIndex:), l->notes, 30);
    [e setBytes:&l->stamp length:4 atIndex:28];
    depthJob.notes = l->is;
  }
  if (depthJob.seen != l->is) {
    depthJob.seen = l->is;
    depthTally[2]++;
    depthTally[3] += l->deep;
  }
}

// groups.h starts a job of the pyramid and has looked at everything else. Our program for it, or nil
static id depthPyramid(id e, id table, NSUInteger offset) {
  if (atomic_load_explicit(&depthReady, memory_order_relaxed) != 1 || depthJob.step != e) return nil;
  id pipe = nil;
  @try {
    DepthLook l;
    if (depthLook(table, offset, &l) &&
        (pipe = atomic_load_explicit(&depthPyramids[l.deep][l.notes != nil], memory_order_acquire)))
      depthBind(e, &l, l.deep);
  } @catch (NSException *x) {
    depthOops(x);
    pipe = nil;
  }
  return pipe;
}

// the game's own program does this job, because it has another sampler or an unusual size: the notes for the
// reflections are taken by a job of their own
static void depthNotes(id<MTLComputeCommandEncoder> e, id table, NSUInteger offset, id before) {
  id pipe = atomic_load_explicit(&depthNoter, memory_order_acquire);
  if (!pipe || atomic_load_explicit(&depthReady, memory_order_relaxed) != 1 || depthJob.step != e || depthJob.notes)
    return;
  @try {
    DepthLook l;
    if (!depthLook(table, offset, &l) || !l.notes) return;
    depthBind(e, &l, YES);
    [e setComputePipelineState:pipe];
    [e dispatchThreads:MTLSizeMake((l.notes.width + 3) / 4 * 16, (l.notes.height + 1) / 2 * 16, 1)
        threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    [e setComputePipelineState:before];
    depthTell(17, "the notes for the reflections are taken by a job of their own");
  } @catch (NSException *x) { depthOops(x); }
}

static void depthMake(void) {
  @autoreleasepool { // in the background: the programs
    if (!groupsLanes(depthGpu)) {
      atomic_store(&depthReady, -1);
      return;
    }
    if (@available(macOS 15.0, *)) {
    } else {
      depthTell(15, "this macOS is too old for the faster pyramid and the reflections");
      return;
    }
    NSError *e = nil;
    // as DXMT's own shaders
    if (@available(macOS 15.0, *)) {
      MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
      o.mathMode = MTLMathModeRelaxed;
      o.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsFast;
      o.languageVersion = MTLLanguageVersion3_1;
      depthLibrary =
          [depthGpu newLibraryWithSource:[NSString stringWithFormat:@"%@%@\n%@", depthHead, depthSource, mirrorSource]
                                 options:o
                                   error:&e];
    }
    for (int i = 0; i < 4 && depthLibrary; i++) {
      BOOL deep = i & 1, notes = i >> 1, no = NO;
      if (!i || (deep && !depthReads) || (notes && !mirrorOn)) continue;
      MTLFunctionConstantValues *v = [[[MTLFunctionConstantValues alloc] init] autorelease];
      [v setConstantValue:&no type:MTLDataTypeBool atIndex:0];
      [v setConstantValue:&deep type:MTLDataTypeBool atIndex:1];
      [v setConstantValue:&notes type:MTLDataTypeBool atIndex:2];
      id<MTLFunction> f = [depthLibrary newFunctionWithName:@"pyramid" constantValues:v error:&e];
      id<MTLComputePipelineState> p = f ? [depthGpu newComputePipelineStateWithFunction:f error:&e] : nil;
      [f release];
      if (!p || p.threadExecutionWidth != 32 || p.maxTotalThreadsPerThreadgroup < 64) {
        [p release];
        note("depth: no faster pyramid: %s\n", e.localizedDescription.UTF8String ?: "this chip works in other groups");
        break;
      }
      atomic_store_explicit(&depthPyramids[deep][notes], (id)p, memory_order_release);
    }
    if (depthLibrary && mirrorOn) {
      id<MTLFunction> f = [depthLibrary newFunctionWithName:@"notes"];
      id<MTLComputePipelineState> p = f ? [depthGpu newComputePipelineStateWithFunction:f error:&e] : nil;
      [f release];
      if (p && p.threadExecutionWidth == 32 && p.maxTotalThreadsPerThreadgroup >= 256)
        atomic_store_explicit(&depthNoter, (id)p, memory_order_release);
      else [p release];
    }
    if (!depthLibrary) note("depth: the programs could not be made: %s\n", e.localizedDescription.UTF8String ?: "?");
    else mirrorPrograms();
  }
}

// (depthWork) On a chip that nobody has measured: a small picture with all kinds of numbers in it goes through the
// pyramid and through the job that only takes notes, and the notes are compared with what the processor finds
static BOOL depthProof(void) {
  enum { W = 456, H = 328, X = (W + 15) / 16, Y = (H + 15) / 16 };

  id<MTLComputePipelineState> pipe[2] = {atomic_load(&depthPyramids[0][1]), atomic_load(&depthNoter)};
  if (!pipe[0] && !pipe[1]) return YES; // then nothing here is ever used
  static float z[H][W];
  uint32_t x = 2463534242u;
  for (int i = 0; i < H; i++)
    for (int k = 0; k < W; k++) {
      x ^= x << 13;
      x ^= x >> 17;
      x ^= x << 5;
      // each block has its own distance, some have sky in them
      z[i][k] = (k / 50 + i / 50) % 5 ? ldexpf((x & 65535) / 65536.0f, -((i / 16 * 5 + k / 16) % 12)) : 0;
    }
  // and what is no depth, also at the edges
  z[5][20] = NAN;
  z[70][90] = INFINITY;
  z[100][200] = -1;
  z[H - 1][330] = 1.5f;
  z[200][W - 1] = -INFINITY;
  z[300][440] = 1;
  z[H - 1][W - 1] = 0.75f;
  // the depth, the first three levels in one image (nobody looks at them), the fourth, and the notes of both jobs
  id<MTLTexture> t[5];
  static const int wide[5] = {W, W / 2, X, X, X}, high[5] = {H, H / 2, Y, Y, Y};
  for (int i = 0; i < 5; i++) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:i < 3 ? MTLPixelFormatR32Float : MTLPixelFormatRGBA32Uint
                                     width:wide[i]
                                    height:high[i]
                                 mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (!(t[i] = [[depthGpu newTextureWithDescriptor:d] autorelease])) return NO;
  }
  [t[0] replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:z bytesPerRow:sizeof *z];
  MTLSamplerDescriptor *near = [[[MTLSamplerDescriptor alloc] init] autorelease];
  near.supportArgumentBuffers = YES;
  id<MTLSamplerState> s = [[depthGpu newSamplerStateWithDescriptor:near] autorelease];

  // the tables as DXMT fills them for the first job of the pyramid
  struct {
    uint64_t sampler[3], from[2], to[5][2], constants;
    float c[4][4];
  } in = {{s.gpuResourceID._impl},
          {t[0].gpuResourceID._impl},
          {{0}},
          0,
          {{0, 4, W / 2, H / 2}, {0}, {W, H, 1.0f / W, 1.0f / H}, {W, H}}};

  for (int i = 0; i < 5; i++) in.to[i][0] = t[i < 3 ? 1 : 2].gpuResourceID._impl;
  id<MTLBuffer> table = [[depthGpu newBufferWithLength:sizeof in options:MTLResourceStorageModeShared] autorelease];
  if (!s || !table) return NO;
  in.constants = table.gpuAddress + offsetof(typeof(in), c);
  memcpy(table.contents, &in, sizeof in);
  id<MTLCommandBuffer> b = [[[depthGpu newCommandQueue] autorelease] commandBuffer];
  id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
  const uint32_t stamp = 77;
  [e setBuffer:table offset:0 atIndex:1];
  [e setBuffer:table offset:offsetof(typeof(in), constants) atIndex:0];
  [e setBytes:&stamp length:4 atIndex:28];
  [e setTexture:t[0] atIndex:29];
  [e useResource:t[0] usage:MTLResourceUsageRead];
  for (int i = 1; i < 3; i++) [e useResource:t[i] usage:MTLResourceUsageWrite];
  for (int i = 0; i < 2; i++) {
    if (!pipe[i]) continue;
    [e setComputePipelineState:pipe[i]];
    [e setTexture:t[3 + i] atIndex:30];
    // the last group of the pyramid's list is not full
    [e dispatchThreads:i ? MTLSizeMake((X + 3) / 4 * 16, (Y + 1) / 2 * 16, 1) : MTLSizeMake(X * Y * 16, 1, 1)
        threadsPerThreadgroup:i ? MTLSizeMake(16, 16, 1) : MTLSizeMake(64, 1, 1)];
  }
  [e endEncoding];
  [b commit];
  [b waitUntilCompleted];
  if (b.status != MTLCommandBufferStatusCompleted) return NO;
  static uint32_t got[2][Y][X][4];
  static float least[Y][X];
  [t[2] getBytes:least bytesPerRow:sizeof *least fromRegion:MTLRegionMake2D(0, 0, X, Y) mipmapLevel:0];
  for (int i = 0; i < 2; i++)
    [t[3 + i] getBytes:got[i] bytesPerRow:sizeof *got[i] fromRegion:MTLRegionMake2D(0, 0, X, Y) mipmapLevel:0];
  for (int q = 0; q < X * Y; q++) {
    float low = INFINITY, most = 0;
    uint32_t ranges = 0, bits;
    for (int i = q / X * 16; i < MIN(q / X * 16 + 16, H); i++)
      for (int k = q % X * 16; k < MIN(q % X * 16 + 16, W); k++) {
        float v = z[i][k];
        BOOL depth = v >= 0 && v <= 1;
        memcpy(&bits, &v, 4);
        low = MIN(low, v);
        most = MAX(most, depth ? v : INFINITY);
        ranges |= depth ? 1u << MIN(MAX((int)(bits >> 21) - 468, 0), 31) : ~0u;
      }
    memcpy(&bits, &most, 4);
    if (pipe[0] && most < INFINITY && least[q / X][q % X] != low) return NO;
    for (int i = 0; i < 2; i++) {
      const uint32_t *n = got[i][q / X][q % X];
      if (pipe[i] && (n[0] != bits || n[1] != ranges || n[2] != stamp)) return NO;
    }
  }
  return chipPretends("PRETEND_WRONG") != 2;
}

// ---- hooks: for most calls one compare ----
#define DEPTH_MINE(e) (e == (id)atomic_load_explicit(&depthNow, memory_order_relaxed) && e == depthStep.step)

static void depthLeave(void) {
  depthStep.step = nil;
  atomic_store_explicit(&depthNow, NULL, memory_order_relaxed);
}

static id (*depthRealNew)(id, SEL, MTLRenderPassDescriptor *),
    (*depthRealPipe)(id, SEL, MTLRenderPipelineDescriptor *, NSUInteger, void *, NSError **);
static void (*depthRealEnd)(id, SEL), (*depthRealDepth)(id, SEL, id), (*depthRealUseC)(id, SEL, id, NSUInteger),
    (*depthRealTo)(id, SEL, id, id);
static void (*depthRealBuffer)(id, SEL, id, NSUInteger, NSUInteger),
    (*depthRealOffset)(id, SEL, NSUInteger, NSUInteger), (*depthRealBufferV)(id, SEL, id, NSUInteger, NSUInteger),
    (*depthRealOffsetV)(id, SEL, NSUInteger, NSUInteger), (*depthRealUse)(id, SEL, id, NSUInteger, NSUInteger),
    (*depthRealViews)(id, SEL, const MTLViewport *, NSUInteger),
    (*depthRealCuts)(id, SEL, const MTLScissorRect *, NSUInteger);
static void (*depthRealCull)(id, SEL, NSUInteger), (*depthRealWinding)(id, SEL, NSUInteger),
    (*depthRealFill)(id, SEL, NSUInteger),
    (*depthRealDraw)(id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger, NSUInteger),
    (*depthRealDrawT)(id, SEL, NSUInteger, id, NSUInteger);
static void (*depthRealDrawI)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSInteger,
                              NSUInteger),
    (*depthRealDrawIT)(id, SEL, NSUInteger, NSUInteger, id, NSUInteger, id, NSUInteger),
    (*depthRealMesh)(id, SEL, MTLSize, MTLSize, MTLSize), (*depthRealMeshT)(id, SEL, id, NSUInteger, MTLSize, MTLSize);

static id depthPipeHook(id d, SEL s, MTLRenderPipelineDescriptor *x, NSUInteger o, void *r, NSError **e) {
  id p = depthRealPipe(d, s, x, o, r, e);
  if (!p) return p;
  static const char *const corners[] = {DEPTH_CORNERS};
  @autoreleasepool {
    @try {
      const char *name = x.fragmentFunction.name.UTF8String;
      int kind = !name                                                      ? 0
                 : !strcmp(name, DEPTH_COPY) && (depthLeaves || depthReads) ? DEPTH_COPIES
                 : !strcmp(name, DEPTH_MIRROR) && mirrorOn                  ? DEPTH_REFLECTS
                                                                            : 0;
      if (!kind) return p;
      if (kind == DEPTH_COPIES) {
        MTLRenderPipelineColorAttachmentDescriptor *a = x.colorAttachments[0];
        const char *v = x.vertexFunction.name.UTF8String;
        BOOL known = NO;
        for (int i = 0; v && i < (int)(sizeof corners / sizeof *corners); i++) known |= !strcmp(v, corners[i]);
        if (!known || a.pixelFormat != MTLPixelFormatR32Float || a.blendingEnabled ||
            !(a.writeMask & MTLColorWriteMaskRed) || x.rasterSampleCount > 1 || x.alphaToCoverageEnabled ||
            !x.rasterizationEnabled) {
          if (!(atomic_load(&depthTold) & 1u << 16))
            note("depth: the copy has another kind of program (%s, format %lu)\n", v ?: "?",
                 (unsigned long)a.pixelFormat);
          atomic_fetch_or(&depthTold, 1u << 16);
          return p;
        }
      }
      os_unfair_lock_lock(&depthLock);
      int n = atomic_load(&depthPipeCount), k = 0;
      while (k < n && depthPipes[k].pipe != p) k++;
      BOOL fresh = k == n && n < DEPTH_PIPES;
      if (fresh) {
        depthPipes[n].pipe = [p retain];
        depthPipes[n].kind = kind;
        atomic_store_explicit(&depthPipeCount, n + 1, memory_order_release);
      }
      os_unfair_lock_unlock(&depthLock);
      if (fresh && kind == DEPTH_REFLECTS) {
        MTLRenderPipelineDescriptor *own = [x copy];
        dispatch_async(depthWork, ^{
          @autoreleasepool {
            @try {
              mirrorMake(&depthPipes[n], own);
            } @catch (NSException *y) { depthOops(y); }
            [own release];
          }
        });
      }
    } @catch (NSException *y) { depthOops(y); }
  }
  return p;
}

// a drawing step begins: which images does it write, and may it be one of those this file is about?
static id depthNewHook(id b, SEL s, MTLRenderPassDescriptor *d) {
  if (mirrorDue) @try {
      mirrorWiden(b);
    } @catch (NSException *x) { depthOops(x); }
  id e = depthRealNew(b, s, d);
  BOOL ready = atomic_load_explicit(&depthReady, memory_order_relaxed) == 1;
  if (!e || (!ready && !atomic_load_explicit(&depthImageCount, memory_order_relaxed))) return e;
  // it only has the address of an old one
  if (e == (id)atomic_load_explicit(&depthNow, memory_order_relaxed)) depthLeave();
  if (e == (id)atomic_load_explicit(&depthLayer, memory_order_relaxed))
    atomic_store_explicit(&depthLayer, NULL, memory_order_relaxed);
  @try {
    MTLRenderPassColorAttachmentDescriptorArray *a = d.colorAttachments;
    id t[8], u;
    uint64_t had = 0;
    int n = 0;
    if (depthDeep.image && ++depthDeep.steps > DEPTH_KEPT) depthForget();
    for (int i = 0; i < 8; i++) {
      MTLRenderPassColorAttachmentDescriptor *x = a[i];
      if ((t[i] = x.texture)) {
        n = i + 1;
        uint64_t h = atomic_load_explicit(&depthImageCount, memory_order_relaxed) ? depthDrop(depthRoot(t[i])) : 0;
        if (!i) had = h;
        if ((u = x.resolveTexture)) depthDrop(depthRoot(u));
      }
    }
    MTLRenderPassDepthAttachmentDescriptor *q = d.depthAttachment;
    id z = q.texture, y = d.stencilAttachment.texture;
    if (y && y != z) depthTouched(e, depthRoot(y), YES);
    // two such steps at the same time: only one can be watched
    if (z) {
      id r = depthRoot(z);
      depthTouched(e, r, YES);
      if ((u = q.resolveTexture)) depthDrop(depthRoot(u));
      if (q.loadAction != MTLLoadActionLoad || q.storeAction != MTLStoreActionStore) depthDrop(r);
      else if (depthIs(r)) {
        void *none = NULL;
        if (atomic_compare_exchange_strong(&depthLayer, &none, (void *)e))
          atomic_store_explicit(&depthLayerImage, r, memory_order_relaxed);
        else depthDrop(r);
      }
    }
    if (!ready || n != 1 || z || y || d.visibilityResultBuffer ||
        !atomic_load_explicit(&depthPipeCount, memory_order_relaxed))
      return e;
    DepthStep *c = &depthStep;
    memset(c, 0, sizeof *c);
    id<MTLTexture> to = t[0];
    MTLRenderPassColorAttachmentDescriptor *x = a[0];
    NSUInteger w = d.renderTargetWidth, h = d.renderTargetHeight;
    c->target = to;
    c->root = depthRoot(to);
    c->w = to.width;
    c->h = to.height;
    c->had = had;
    c->covers = c->inside = YES;
    c->keeps = x.loadAction == MTLLoadActionLoad;
    c->whole = x.storeAction == MTLStoreActionStore && !x.level && !x.slice && !x.depthPlane && (!w || w >= c->w) &&
               (!h || h >= c->h) && d.renderTargetArrayLength <= 1;
    depthQueue = (void *)[(id<MTLCommandBuffer>)b commandQueue];
    c->step = e;
    atomic_store_explicit(&depthNow, e, memory_order_relaxed);
  } @catch (NSException *x) { depthOops(x); }
  return e;
}

static void depthSetHook(id e, SEL s, id p) {
  if (DEPTH_MINE(e)) {
    DepthPipe *f = NULL;
    for (int i = 0, n = atomic_load_explicit(&depthPipeCount, memory_order_acquire); i < n && !f; i++)
      if (depthPipes[i].pipe == p) f = &depthPipes[i];
    depthStep.pipe = f;
  }
  depthRealSet(e, s, p);
}

static void depthBufferHook(id e, SEL s, id b, NSUInteger o, NSUInteger i) {
  if (i < 2 && DEPTH_MINE(e)) {
    depthStep.table[i] = b;
    depthStep.at[i] = o;
  }
  depthRealBuffer(e, s, b, o, i);
}

static void depthOffsetHook(id e, SEL s, NSUInteger o, NSUInteger i) {
  if (i < 2 && DEPTH_MINE(e)) depthStep.at[i] = o;
  depthRealOffset(e, s, o, i);
}

static void depthBufferVHook(id e, SEL s, id b, NSUInteger o, NSUInteger i) {
  if (!i && DEPTH_MINE(e)) {
    depthStep.corners = b;
    depthStep.cornersAt = o;
  }
  depthRealBufferV(e, s, b, o, i);
}

static void depthOffsetVHook(id e, SEL s, NSUInteger o, NSUInteger i) {
  if (!i && DEPTH_MINE(e)) depthStep.cornersAt = o;
  depthRealOffsetV(e, s, o, i);
}

static void depthUseHook(id e, SEL s, id r, NSUInteger u, NSUInteger g) {
  if (u & MTLResourceUsageWrite) depthWrites(r);
  if (DEPTH_MINE(e)) {
    if (u & MTLResourceUsageWrite && [r respondsToSelector:@selector(parentTexture)] && depthRoot(r) == depthStep.root)
      depthStep.other = YES;
    depthStep.use[depthStep.uses++ % DEPTH_USES] = r;
  }
  depthRealUse(e, s, r, u, g);
}

// from here on this step may write depth
static void depthDepthHook(id e, SEL s, id x) {
  if (e == (id)atomic_load_explicit(&depthLayer, memory_order_relaxed) && !depthQuiet(x)) {
    depthDrop(atomic_load(&depthLayerImage));
    atomic_store_explicit(&depthLayer, NULL, memory_order_relaxed);
  }
  depthRealDepth(e, s, x);
}

static void depthViewsHook(id e, SEL s, const MTLViewport *v, NSUInteger n) {
  if (n && DEPTH_MINE(e))
    depthStep.covers = v->originX == 0 && v->originY == 0 && v->width == depthStep.w && v->height == depthStep.h &&
                       v->znear == 0 && v->zfar == 1;
  depthRealViews(e, s, v, n);
}

static void depthCutsHook(id e, SEL s, const MTLScissorRect *r, NSUInteger n) {
  if (n && DEPTH_MINE(e)) depthStep.inside = !r->x && !r->y && r->width >= depthStep.w && r->height >= depthStep.h;
  depthRealCuts(e, s, r, n);
}

static void depthCullHook(id e, SEL s, NSUInteger m) {
  if (DEPTH_MINE(e)) depthStep.cull = m;
  depthRealCull(e, s, m);
}

static void depthWindingHook(id e, SEL s, NSUInteger m) {
  if (DEPTH_MINE(e)) depthStep.winding = m;
  depthRealWinding(e, s, m);
}

static void depthFillHook(id e, SEL s, NSUInteger m) {
  if (DEPTH_MINE(e)) depthStep.lines = m != MTLTriangleFillModeFill;
  depthRealFill(e, s, m);
}

static void depthEndHook(id e, SEL s) {
  BOOL mine = DEPTH_MINE(e);
  if (e == (id)atomic_load_explicit(&depthLayer, memory_order_relaxed))
    atomic_store_explicit(&depthLayer, NULL, memory_order_relaxed);
  depthRealEnd(e, s);
  if (!mine) return;
  DepthStep *c = &depthStep;
  depthLeave();
  if (c->gets && !c->other && atomic_load(&depthReady) == 1) @try {
      depthPut(c->root, c->gets);
      depthKeep(c->from, c->root, c->gets);
    } @catch (NSException *x) { depthOops(x); }
}

#define DEPTH_DRAW(plain, call) \
  id back = nil; \
  if (DEPTH_MINE(e) && depthDraws(e, plain, &back)) return; \
  call; \
  if (back) depthRealSet(e, @selector(setRenderPipelineState:), back)

// a draw of any other kind
static void depthOther(id e) {
  if (DEPTH_MINE(e)) depthStep.other = YES;
}

static void depthDrawHook(id e, SEL s, NSUInteger t, NSUInteger v, NSUInteger n, NSUInteger i, NSUInteger b) {
  DEPTH_DRAW(t == MTLPrimitiveTypeTriangle && !v && n == 3 && i == 1 && !b, depthRealDraw(e, s, t, v, n, i, b));
}

static void depthDrawIHook(id e, SEL s, NSUInteger t, NSUInteger n, NSUInteger it, id ib, NSUInteger o, NSUInteger i,
                           NSInteger v, NSUInteger b) {
  DEPTH_DRAW(NO, depthRealDrawI(e, s, t, n, it, ib, o, i, v, b));
}

static void depthDrawTHook(id e, SEL s, NSUInteger t, id b, NSUInteger o) {
  depthOther(e);
  depthRealDrawT(e, s, t, b, o);
}

static void depthDrawITHook(id e, SEL s, NSUInteger t, NSUInteger it, id ib, NSUInteger o, id b, NSUInteger p) {
  depthOther(e);
  depthRealDrawIT(e, s, t, it, ib, o, b, p);
}

static void depthMeshHook(id e, SEL s, MTLSize a, MTLSize o, MTLSize m) {
  depthOther(e);
  depthRealMesh(e, s, a, o, m);
}

static void depthMeshTHook(id e, SEL s, id b, NSUInteger at, MTLSize o, MTLSize m) {
  depthOther(e);
  depthRealMeshT(e, s, b, at, o, m);
}

// ---- all other ways to write: jobs and copies ----
static void (*depthRealBB)(id, SEL, id, NSUInteger, id, NSUInteger, NSUInteger),
    (*depthRealFillB)(id, SEL, id, NSRange, uint8_t),
    (*depthRealBT)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin),
    (*depthRealBTO)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin,
                    NSUInteger);
static void (*depthRealTT)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                           MTLOrigin),
    (*depthRealTTS)(id, SEL, id, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSUInteger, NSUInteger),
    (*depthRealTexs)(id, SEL, const id *, NSRange);

static void depthUseCHook(id e, SEL s, id r, NSUInteger u) {
  if (u & MTLResourceUsageWrite) depthWrites(r);
  if (atomic_load_explicit(&depthReady, memory_order_relaxed) == 1) {
    if (depthJob.step != e) {
      memset(&depthJob, 0, sizeof depthJob);
      depthJob.step = e;
    }
    depthJob.use[depthJob.uses++ % DEPTH_USES] = r;
  }
  depthRealUseC(e, s, r, u);
}

// DXMT's own small jobs get images this way and do not say whether they write
static void depthTexHook(id e, SEL s, id t, NSUInteger i) {
  if (t) depthWrites(t);
  depthRealTex(e, s, t, i);
}

static void depthTexsHook(id e, SEL s, const id *t, NSRange r) {
  for (NSUInteger i = 0; t && i < r.length; i++)
    if (t[i]) depthWrites(t[i]);
  depthRealTexs(e, s, t, r);
}

static void depthEndCHook(id e, SEL s) { // the pyramid's step ends
  if (depthJob.step == e) {
    if (depthJob.notes) mirrorDue = depthJob.notes;
    @try {
      if (depthJob.fence) [(id<MTLComputeCommandEncoder>)e updateFence:depthJob.fence];
    } @catch (NSException *x) { depthOops(x); }
    depthJob.step = nil;
    depthJob.notes = depthJob.seen = 0;
    depthJob.fence = nil;
  }
  depthRealEndC(e, s);
}

// a copy into an image
static void depthInto(id e, id t) {
  if (!t) return;
  id r = depthRoot(t);
  depthDrop(r);
  @try {
    depthTouched(e, r, NO);
  } @catch (NSException *x) { depthOops(x); }
}

static void depthBBHook(id e, SEL s, id a, NSUInteger ao, id b, NSUInteger bo, NSUInteger n) {
  depthWrites(b);
  depthRealBB(e, s, a, ao, b, bo, n);
}

static void depthFillBHook(id e, SEL s, id b, NSRange r, uint8_t v) {
  depthWrites(b);
  depthRealFillB(e, s, b, r, v);
}

static void depthBTHook(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                        NSUInteger l, MTLOrigin g) {
  depthInto(e, t);
  depthRealBT(e, s, b, o, r, m, z, t, sl, l, g);
}

static void depthBTOHook(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                         NSUInteger l, MTLOrigin g, NSUInteger x) {
  depthInto(e, t);
  depthRealBTO(e, s, b, o, r, m, z, t, sl, l, g, x);
}

static void depthTTHook(id e, SEL s, id a, NSUInteger as, NSUInteger al, MTLOrigin ao, MTLSize z, id t, NSUInteger sl,
                        NSUInteger l, MTLOrigin g) {
  depthInto(e, t);
  depthRealTT(e, s, a, as, al, ao, z, t, sl, l, g);
}

static void depthTTSHook(id e, SEL s, id a, NSUInteger as, NSUInteger al, id t, NSUInteger sl, NSUInteger l,
                         NSUInteger sc, NSUInteger lc) {
  depthInto(e, t);
  depthRealTTS(e, s, a, as, al, t, sl, l, sc, lc);
}

static void depthToHook(id e, SEL s, id a, id t) {
  depthInto(e, t);
  depthRealTo(e, s, a, t);
}

// ---- start ----
typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} DepthHook;

static BOOL depthSwap(const DepthHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    if (!t || strcmp(t, h[i].types)) {
      note("depth: this macOS is different (%s %s), doing nothing\n", h[i].name, t ?: "missing");
      return NO;
    }
  }
  // the original first, so no call can arrive without one to go to
  for (int i = 0; i < n; i++) {
    SEL s = sel_registerName(h[i].name);
    IMP was = method_getImplementation(class_getInstanceMethod(h[i].c, s));
    *(IMP *)h[i].was = was;
    atomic_thread_fence(memory_order_seq_cst);
    // another part may hook the same method at this very moment
    if (!class_addMethod(h[i].c, s, h[i].to, h[i].types)) {
      IMP before = method_setImplementation(class_getInstanceMethod(h[i].c, s), h[i].to);
      if (before != was) *(IMP *)h[i].was = before;
    }
  }
  return YES;
}

// samplers and depth states: as early as possible, the game may make them before its first image
static void depthWatch(id<MTLDevice> d) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const DepthHook h[] = {
        {object_getClass(d), "newSamplerStateWithDescriptor:", "@24@0:8@16", (IMP)depthSamplerHook, &depthRealSampler},
        {object_getClass(d), "newDepthStencilStateWithDescriptor:", "@24@0:8@16", (IMP)depthStateHook,
         &depthRealState}};
    if (!depthSwap(h, 2)) atomic_store(&depthReady, -1);
  });
}

static MTLRenderPassDescriptor *depthPass(id colour, id depth, id resolve, int at) { // for the test: keeps everything
  MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
  if (colour) {
    p.colorAttachments[at].texture = colour;
    p.colorAttachments[at].loadAction = MTLLoadActionLoad;
    p.colorAttachments[at].storeAction = resolve ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
    p.colorAttachments[at].resolveTexture = resolve;
  }
  if (depth) {
    p.depthAttachment.texture = depth;
    p.depthAttachment.loadAction = MTLLoadActionLoad;
    p.depthAttachment.storeAction = MTLStoreActionStore;
  }
  return p;
}

// is every way to write to an image noticed, and is what writes nothing left alone? Nothing of this is sent to the chip
static void depthTest(void) {
  @autoreleasepool {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint
                                                                                 width:32
                                                                                height:32
                                                                             mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite |
              MTLTextureUsagePixelFormatView;
    id<MTLTexture> t = [[depthGpu newTextureWithDescriptor:d] autorelease],
                   other = [[depthGpu newTextureWithDescriptor:d] autorelease],
                   view = [[t newTextureViewWithPixelFormat:MTLPixelFormatR32Float] autorelease],
                   again = [[view newTextureViewWithPixelFormat:MTLPixelFormatR32Uint] autorelease], even = nil,
                   sharp = nil, z = nil, z2 = nil, zv = nil;
    d.pixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    z = [[depthGpu newTextureWithDescriptor:d] autorelease];
    z2 = [[depthGpu newTextureWithDescriptor:d] autorelease];
    zv = [[z newTextureViewWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8] autorelease];
    d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.usage = MTLTextureUsageRenderTarget;
    even = [[depthGpu newTextureWithDescriptor:d] autorelease];
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 4;
    sharp = [[depthGpu newTextureWithDescriptor:d] autorelease];
    MTLDepthStencilDescriptor *q = [[[MTLDepthStencilDescriptor alloc] init] autorelease];
    q.depthCompareFunction = MTLCompareFunctionGreaterEqual;
    id<MTLDepthStencilState> looks = [[depthGpu newDepthStencilStateWithDescriptor:q] autorelease];
    q.depthWriteEnabled = YES;
    id<MTLDepthStencilState> writes = [[depthGpu newDepthStencilStateWithDescriptor:q] autorelease];
    q.depthCompareFunction = MTLCompareFunctionEqual;
    id<MTLDepthStencilState> equal = [[depthGpu newDepthStencilStateWithDescriptor:q] autorelease];
    id<MTLBuffer> data = [[depthGpu newBufferWithLength:16384 options:MTLResourceStorageModePrivate] autorelease],
                  unused = [[depthGpu newBufferWithLength:16384 options:MTLResourceStorageModePrivate] autorelease];
    id<MTLCommandBuffer> b = [[[depthGpu newCommandQueue] autorelease] commandBuffer];
    if (!t || !other || !view || !again || !data || !unused || !b || !even || !sharp || !z || !z2 || !zv || !looks ||
        !writes || !equal) {
      atomic_store(&depthReady, -1);
      return;
    }
    MTLSize n = MTLSizeMake(8, 8, 1);
    MTLOrigin o = MTLOriginMake(0, 0, 0);
    uint64_t wrong = 0;
    id<MTLRenderCommandEncoder> r;
    id<MTLComputeCommandEncoder> k;
    id<MTLBlitCommandEncoder> l;

    enum { WAYS = 31 };

    // the first 21 write to the image, the others do not
    for (int way = 0; way < WAYS; way++) {
      BOOL counts = way < 21, deep = way > 14 && way != 21 && way < 27;
      id<MTLTexture> image = deep ? z : way == 3 ? even : t;
      depthPut(image, 7);
      MTLRenderPassDescriptor *p = nil;
      r = nil;
      k = nil;
      l = nil;
      if (deep) {
        depthKeep(z, t, 7);
        if (way == 20 || way == 26) depthGuard(z, NO);
      }
      switch (way) {
      case 0: r = [b renderCommandEncoderWithDescriptor:depthPass(t, nil, nil, 0)]; break;
      case 1: r = [b renderCommandEncoderWithDescriptor:depthPass(again, nil, nil, 0)]; break;
      case 2:
        p = depthPass(t, nil, nil, 5);
        p.colorAttachments[0].texture = other;
        r = [b renderCommandEncoderWithDescriptor:p];
        break;
      case 3: r = [b renderCommandEncoderWithDescriptor:depthPass(sharp, nil, even, 0)]; break;
      case 4:
        r = [b renderCommandEncoderWithDescriptor:depthPass(other, nil, nil, 0)];
        [r useResource:view usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
        break;
      case 5:
        k = [b computeCommandEncoder];
        [k useResource:t usage:MTLResourceUsageWrite];
        break;
      case 6:
        k = [b computeCommandEncoder];
        [k useResource:again usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        break;
      case 7:
        k = [b computeCommandEncoder];
        [k setTexture:view atIndex:0];
        break;
      case 8:
        k = [b computeCommandEncoder];
        [k setTextures:&t withRange:NSMakeRange(0, 1)];
        break;
      case 9:
        l = [b blitCommandEncoder];
        [l copyFromBuffer:data
                   sourceOffset:0
              sourceBytesPerRow:256
            sourceBytesPerImage:8192
                     sourceSize:n
                      toTexture:t
               destinationSlice:0
               destinationLevel:0
              destinationOrigin:o];
        break;
      case 10:
        l = [b blitCommandEncoder];
        [l copyFromBuffer:data
                   sourceOffset:0
              sourceBytesPerRow:256
            sourceBytesPerImage:8192
                     sourceSize:n
                      toTexture:view
               destinationSlice:0
               destinationLevel:0
              destinationOrigin:o
                        options:MTLBlitOptionNone];
        break;
      case 11:
        l = [b blitCommandEncoder];
        [l copyFromTexture:other
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:o
                   sourceSize:n
                    toTexture:t
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:o];
        break;
      case 12:
        l = [b blitCommandEncoder];
        [l copyFromTexture:other
                 sourceSlice:0
                 sourceLevel:0
                   toTexture:t
            destinationSlice:0
            destinationLevel:0
                  sliceCount:1
                  levelCount:1];
        break;
      case 13:
        l = [b blitCommandEncoder];
        [l copyFromTexture:other toTexture:again];
        break;
      case 14:
        l = [b blitCommandEncoder];
        [l copyFromBuffer:data sourceOffset:0 toBuffer:unused destinationOffset:0 size:64];
        if (depthRecent(unused)) depthDrop(t);
        break;
      case 15:
        p = depthPass(other, z, nil, 0);
        p.depthAttachment.loadAction = MTLLoadActionClear;
        r = [b renderCommandEncoderWithDescriptor:p];
        break;
      case 16:
        p = depthPass(nil, zv, nil, 0);
        p.depthAttachment.storeAction = MTLStoreActionDontCare;
        r = [b renderCommandEncoderWithDescriptor:p];
        break;
      case 17:
        r = [b renderCommandEncoderWithDescriptor:depthPass(other, z, nil, 0)];
        [r setDepthStencilState:looks];
        [r setDepthStencilState:writes];
        break;
      case 18:
        r = [b renderCommandEncoderWithDescriptor:depthPass(nil, zv, nil, 0)];
        [r setDepthStencilState:writes];
        break;
      case 19:
        l = [b blitCommandEncoder];
        [l copyFromTexture:z2 toTexture:z];
        break;
      case 20:
        l = [b blitCommandEncoder];
        [l copyFromTexture:z2
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:o
                   sourceSize:MTLSizeMake(32, 32, 1)
                    toTexture:z
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:o];
        break;
      case 21:
        l = [b blitCommandEncoder];
        [l copyFromTexture:t toTexture:other];
        break;
      case 22:
        r = [b renderCommandEncoderWithDescriptor:depthPass(other, z2, nil, 0)];
        [r setDepthStencilState:writes];
        [r useResource:z usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        break;
      case 23:
        r = [b renderCommandEncoderWithDescriptor:depthPass(other, z, nil, 0)];
        [r setDepthStencilState:looks];
        [r setDepthStencilState:equal];
        break;
      case 24: r = [b renderCommandEncoderWithDescriptor:depthPass(nil, zv, nil, 0)]; break;
      case 25:
        k = [b computeCommandEncoder];
        [k useResource:z usage:MTLResourceUsageRead];
        break;
      case 26:
        p = depthPass(other, nil, nil, 0);
        p.stencilAttachment.texture = z;
        p.stencilAttachment.loadAction = MTLLoadActionLoad;
        p.stencilAttachment.storeAction = MTLStoreActionStore;
        r = [b renderCommandEncoderWithDescriptor:p];
        break;
      case 27: r = [b renderCommandEncoderWithDescriptor:depthPass(other, nil, nil, 0)]; break;
      case 28:
        k = [b computeCommandEncoder];
        [k useResource:view usage:MTLResourceUsageRead];
        break;
      case 29:
        r = [b renderCommandEncoderWithDescriptor:depthPass(other, nil, nil, 0)];
        [r useResource:t usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        break;
      case 30:
        k = [b computeCommandEncoder];
        [k setTexture:other atIndex:0];
        break;
      }
      [r endEncoding];
      [k endEncoding];
      [l endEncoding];
      if ((depthDrop(image) == 0) != counts) wrong |= 1ull << way;
      if (deep && (depthDeep.image != nil) != (way == 22 || way == 25)) wrong |= 1ull << (way + 32);
      if (depthGuard(z, YES)) wrong |= 1ull << (way + 32);
      depthForget();
    }
    if (wrong)
      note("depth: not every way to write to an image is noticed on this macOS (%llx), doing nothing\n", wrong);
    int none = 0;
    atomic_compare_exchange_strong(&depthReady, &none, wrong ? -1 : 1);
    if (!wrong) note("depth: ready\n");
  }
}

static void depthStart(void) { // when the library is loaded, next to the other parts of "graphics"
  if (!isGame() || !featureOn("depth")) return;
  depthOn = YES;
  mirrorOn = featureOn("mirror");
  depthWork = dispatch_queue_create(
      "petit.depth", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
  // never on a thread of the game
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    @autoreleasepool {
      id<MTLDevice> d = MTLCreateSystemDefaultDevice();
      if (d) depthWatch(d);
      [d release];
    }
  });
}

// at the first image DXMT makes. After groups.h, swaps.h and empty.h, before smooth.h: it has to know DXMT's own
// programs
static void depthDevice(id<MTLDevice> d) {
  @autoreleasepool {
    if (!depthOn || depthGpu || !chipHas(d, 7)) return;
    depthGpu = [d retain];
    BOOL good = YES;
    for (int i = 0; i < DEPTH_GUARDS; i++) good &= (depthGuards[i].fence = [d newFence]) != nil;
    depthWatch(d);
    MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:16
                                                                                height:16
                                                                             mipmapped:NO];
    x.storageMode = MTLStorageModePrivate;
    x.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [[d newTextureWithDescriptor:x] autorelease];
    // never sent to the chip, only asked for their classes
    id<MTLCommandBuffer> b = [[[d newCommandQueue] autorelease] commandBuffer];
    id c = [b computeCommandEncoder];
    [c endEncoding];
    id l = [b blitCommandEncoder];
    [l endEncoding];
    id r = t ? [b renderCommandEncoderWithDescriptor:depthPass(t, nil, nil, 0)] : nil;
    [r endEncoding];
    Class dc = object_getClass(d), bc = object_getClass(b), cc = object_getClass(c), lc = object_getClass(l),
          rc = object_getClass(r);
#define DEPTH_Z "{?=QQQ}"
    const DepthHook hooks[] = {
        {cc, "useResource:usage:", "v32@0:8@16Q24", (IMP)depthUseCHook, &depthRealUseC},
        {cc, "setTexture:atIndex:", "v32@0:8@16Q24", (IMP)depthTexHook, &depthRealTex},
        {cc, "setTextures:withRange:", "v40@0:8r^@16{_NSRange=QQ}24", (IMP)depthTexsHook, &depthRealTexs},
        {cc, "endEncoding", "v16@0:8", (IMP)depthEndCHook, &depthRealEndC},
        {lc, "copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:", "v56@0:8@16Q24@32Q40Q48", (IMP)depthBBHook,
         &depthRealBB},
        {lc, "fillBuffer:range:value:", "v44@0:8@16{_NSRange=QQ}24C40", (IMP)depthFillBHook, &depthRealFillB},
        {lc,
         "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
         "v120@0:8@16Q24Q32Q40" DEPTH_Z "48@72Q80Q88" DEPTH_Z "96", (IMP)depthBTHook, &depthRealBT},
        {lc,
         "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:",
         "v128@0:8@16Q24Q32Q40" DEPTH_Z "48@72Q80Q88" DEPTH_Z "96Q120", (IMP)depthBTOHook, &depthRealBTO},
        {lc,
         "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
         "v136@0:8@16Q24Q32" DEPTH_Z "40" DEPTH_Z "64@88Q96Q104" DEPTH_Z "112", (IMP)depthTTHook, &depthRealTT},
        {lc,
         "copyFromTexture:sourceSlice:sourceLevel:toTexture:destinationSlice:destinationLevel:sliceCount:levelCount:",
         "v80@0:8@16Q24Q32@40Q48Q56Q64Q72", (IMP)depthTTSHook, &depthRealTTS},
        {lc, "copyFromTexture:toTexture:", "v32@0:8@16@24", (IMP)depthToHook, &depthRealTo},
        {rc, "setRenderPipelineState:", "v24@0:8@16", (IMP)depthSetHook, &depthRealSet},
        {rc, "setFragmentBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)depthBufferHook, &depthRealBuffer},
        {rc, "setFragmentBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)depthOffsetHook, &depthRealOffset},
        {rc, "setVertexBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)depthBufferVHook, &depthRealBufferV},
        {rc, "setVertexBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)depthOffsetVHook, &depthRealOffsetV},
        {rc, "useResource:usage:stages:", "v40@0:8@16Q24Q32", (IMP)depthUseHook, &depthRealUse},
        {rc, "setDepthStencilState:", "v24@0:8@16", (IMP)depthDepthHook, &depthRealDepth},
        {rc, "setViewports:count:", "v32@0:8r^{?=dddddd}16Q24", (IMP)depthViewsHook, &depthRealViews},
        {rc, "setScissorRects:count:", "v32@0:8r^{?=QQQQ}16Q24", (IMP)depthCutsHook, &depthRealCuts},
        {rc, "setCullMode:", "v24@0:8Q16", (IMP)depthCullHook, &depthRealCull},
        {rc, "setFrontFacingWinding:", "v24@0:8Q16", (IMP)depthWindingHook, &depthRealWinding},
        {rc, "setTriangleFillMode:", "v24@0:8Q16", (IMP)depthFillHook, &depthRealFill},
        {rc, "endEncoding", "v16@0:8", (IMP)depthEndHook, &depthRealEnd},
        {rc, "drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:", "v56@0:8Q16Q24Q32Q40Q48",
         (IMP)depthDrawHook, &depthRealDraw},
        {rc, "drawPrimitives:indirectBuffer:indirectBufferOffset:", "v40@0:8Q16@24Q32", (IMP)depthDrawTHook,
         &depthRealDrawT},
        {rc,
         "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:",
         "v80@0:8Q16Q24Q32@40Q48Q56q64Q72", (IMP)depthDrawIHook, &depthRealDrawI},
        {rc, "drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:",
         "v64@0:8Q16Q24@32Q40@48Q56", (IMP)depthDrawITHook, &depthRealDrawIT},
        {rc, "drawMeshThreadgroups:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:",
         "v88@0:8" DEPTH_Z "16" DEPTH_Z "40" DEPTH_Z "64", (IMP)depthMeshHook, &depthRealMesh},
        {rc,
         "drawMeshThreadgroupsWithIndirectBuffer:indirectBufferOffset:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:",
         "v80@0:8@16Q24" DEPTH_Z "32" DEPTH_Z "56", (IMP)depthMeshTHook, &depthRealMeshT},
        // the last one: it starts everything
        {bc, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)depthNewHook, &depthRealNew},
        {dc, "newRenderPipelineStateWithDescriptor:options:reflection:error:", "@48@0:8@16Q24^@32^@40",
         (IMP)depthPipeHook, &depthRealPipe}};
    // behind the measuring parts: they do not see this step
    Method n = class_getInstanceMethod(bc, @selector(computeCommandEncoderWithDispatchType:));
    good &= n && !strcmp(method_getTypeEncoding(n) ?: "", "@24@0:8Q16");
    if (good) depthRealNewC = (void *)method_getImplementation(n);
    if (!c || !l || !r || !good || !depthSwap(hooks, sizeof hooks / sizeof *hooks)) {
      atomic_store(&depthReady, -1);
      return;
    }
    dispatch_async(depthWork, ^{
      @try {
        depthMake();
        if (chipIsNew(depthGpu) && !atomic_load(&depthReady)) {
          BOOL good = NO;
          @autoreleasepool {
            good = depthProof();
          }
          note(good ? "depth: the notes are right on this chip\n"
                    : "depth: the notes are wrong on this chip, the game's own programs draw\n");
          if (!good) atomic_store(&depthReady, -1);
        }
        if (!atomic_load(&depthReady)) depthTest();
      } @catch (NSException *x) { depthOops(x); }
    });
  }
}
