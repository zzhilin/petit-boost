// empty.h: leaves out drawing that changes nothing. Hidden switch "empty" (part of "graphics"), on unless there is a
// file off-empty.
//
// 1. The game draws its clouds into a layer of their own. Ten full-screen steps work on this layer in every frame: one
//    fills it with zeros, eight make it smaller, look for edges and blur it, the last one lays it over the picture. In
//    all 214 recorded frames that have the layer nothing else was drawn into it. It was empty, and the ten steps took
//    1.2 ms of chip time to lay nothing over the picture. Outside the game, at 5K: 0.99 -> 0.06 ms.
// 2. Light shafts: one step looks where the light comes through, three blur that away from the sun, one lays the light
//    over the picture (0.31 ms in the game). The first one multiplies everything by a factor made of constants, which
//    is 0 if the sun is behind the camera or far outside the picture. Then all five do nothing. How often that is so in
//    the game is not known. Outside the game, at 5K: 0.25 -> 0.03 ms.
//
// Nothing here is guessed, and nothing on the chip is looked at. Three rules:
//   1. An image "is of one colour" from the moment a step has filled all of it with one colour until anything else
//      writes to it. The first step of a chain writes zeros. The steps in the middle compute a pixel only from pixels
//      of other images and from a few constants; the position only decides where they read. So from images of one
//      colour they make images of one colour.
//      Which colour that is does not matter. It gets a number, and the same shader with the same images and the same
//      constants always gives the same number.
//   2. If all images that a step writes have the number already that they would get, its draw is left out. The step
//      itself stays, with all its fences.
//   3. The last step of a chain multiplies all light it computes by what it reads from the layer. If that is zero, it
//      writes 0, 0, 0 and 1, and with the game's way of blending that leaves the picture as it is: this draw is left
//      out too.
// The first step of the clouds also sets the depth image of the layer: the game empties the layer by drawing over it.
// So the same is known about depth images: "all of it holds depth 0 and stencil 0" from the moment a clear or such a
// draw has set all of it, until anything else writes to it. A draw that would write the values again that are there
// already changes nothing.
// If the game used an image for something else in between, it is no longer of one colour and the step has to draw. Some
// steps then get a cheaper program that reads one pixel instead of 4, 9 or 17, because all pixels are the same, or none
// at all (at worst, with all images used for something else, the ten steps take 0.47 ms). With clouds in the layer, or
// the sun in the picture, everything is drawn as ever. To be sure of rule 1, every way in which DXMT can write to an
// image is watched, and a test at the start checks that none of them is missed on this macOS. Whatever is not exactly
// as expected (shader, vertex shader, size, state, sampler, kind of image) is drawn as ever. And no image stays undrawn
// more than 240 times in a row, so that not even a mistake that nobody thought of could last.

#define PETIT_EMPTY 1
#include <os/lock.h>
#define EMPTY_P "_09294cb027c6533290aba4a0ddbac736ab3dd05e"
#define EMPTY_V "_d68856551ac5f524770480744c4605d1bfb64fa2"
#define EMPTY_R "_99e49795ad7649086e51fcf2726a05df42cc17d3"
#define EMPTY_O "_4b4b89ac1d4568875f28f5b50d2bc1041a43714a"

enum {
  EMPTY_IMAGES = 64,
  EMPTY_RECIPES = 64,
  EMPTY_PIPES = 128,
  EMPTY_USES = 16,
  EMPTY_STATES = 512,
  EMPTY_AGAIN = 240,
  EMPTY_ZERO = 1,
  EMPTY_NUMBERS = 14,
  EMPTY_F16 = MTLPixelFormatRGBA16Float,
  EMPTY_R8 = MTLPixelFormatR8Unorm
};

// zero: with these constants, and these colours in the images it reads
typedef struct {
  const char *name, *cheap;
  uint8_t writes, format, reads[2], sampler;

  struct {
    uint16_t row, first, count;
  } number[2];

  BOOL (*zero)(const float *k, const uint32_t *from);
} EmptyShader;

static BOOL emptyAlways(const float *k, const uint32_t *from) { return YES; }

// the first image is the blurred second one
static BOOL emptyLayer(const float *k, const uint32_t *from) { return from[1] == EMPTY_ZERO; }

// k: 191.x to 194.y. The factor is (191.z > 0) * smoothstep(how far the sun is from the middle of the picture, 194.y:
// factor 0, 194.x: factor 1). An 8 bit image turns NaN into 0, too
static BOOL emptySun(const float *k, const uint32_t *from) {
  float place = (hypotf(k[0] - 0.5f, k[1] - 0.5f) - k[13]) / (k[12] - k[13]);
  return !(k[2] > 0) || (place < -0.001f && isfinite(place));
}

// k: 190.z, 190.w, 189.x. The last of the three can add 190.z * 189.x everywhere: less than half a step of 8 bits is
// still 0
static BOOL emptyShafts(const float *k, const uint32_t *from) {
  return from[0] == EMPTY_ZERO && (!(k[1] > 0.5f) || (isfinite(k[0]) && isfinite(k[2]) && k[0] * k[2] < 0.001f));
}

typedef struct {
  const char *name;
  float depth;
  BOOL left;
} EmptyCorner;

// the shader | a cheaper one | how many images it writes, of which kind | where the images it reads and their sampler
// are in its table | constants that take part in the colour: row, first, how many | when is the first image zero?
static const EmptyShader emptyShaders[] = {
    // clouds: fills the layer with zeros
    {"ps_dc85e420" EMPTY_P, NULL, 2, EMPTY_F16, {0, 0}, 0, {{0, 0, 0}}, emptyAlways},
    // half the size
    {"ps_23d0a772" EMPTY_P, "empty75", 1, EMPTY_F16, {24, 0}, 0, {{0, 0, 0}}, NULL},
    // edges
    {"ps_85b0867d" EMPTY_P, "empty82", 1, EMPTY_F16, {24, 0}, 0, {{0, 0, 0}}, NULL},
    // how far to blur, twice
    {"ps_83823230" EMPTY_P, "empty78", 2, EMPTY_F16, {24, 0}, 0, {{260, 3, 1}, {263, 0, 3}}, NULL},
    // blurs that, twice
    {"ps_92b21052" EMPTY_P, NULL, 2, EMPTY_F16, {24, 40}, 0, {{260, 3, 1}, {263, 1, 1}}, NULL},
    // blurs the layer, twice
    {"ps_6d780d3b" EMPTY_P, NULL, 2, EMPTY_F16, {24, 40}, 0, {{263, 0, 1}}, emptyLayer},
    // lays it over the picture
    {"ps_7dc4725f" EMPTY_O, "empty87", 0, EMPTY_F16, {88, 0}, 0, {{0, 0, 0}}, NULL},
    // light shafts: where does the light come through?
    {"ps_3cdd1d6d" EMPTY_R, "empty0", 1, EMPTY_R8, {0, 0}, 0, {{191, 0, EMPTY_NUMBERS}}, emptySun},
    // blurs that away from the sun, three times
    {"ps_dd4311d2" EMPTY_R, "empty0", 1, EMPTY_R8, {24, 0}, 0, {{190, 2, 2}, {189, 0, 1}}, emptyShafts},
    // lays the light over the picture
    {"ps_38f3e493" EMPTY_O, "empty87", 0, EMPTY_F16, {80, 0}, 24, {{0, 0, 0}}, NULL},
};
// all vertex shaders of the game whose three corners depend on nothing but the number of the corner. Each covers the
// whole picture | depth | seen from the side where they run counterclockwise?
static const EmptyCorner emptyCorners[] = {
    {"vs_02203985_4e7a2e11c12c8803708e402296a41ba5a01f4d5a", 1, 1},
    {"vs_17cfd528" EMPTY_V, 0, 1},
    {"vs_17cfd528_7bd0373381e942eb825fb5e6e79d3074f6e0200c", 0, 1},
    {"vs_2bbdb1a3" EMPTY_V, 1, 1},
    {"vs_02203985" EMPTY_V, 1, 1},
    {"vs_59e6e028" EMPTY_V, 1, 1},
    {"vs_552fdcd1" EMPTY_V, 1, 1},
    {"vs_7c4361c1" EMPTY_V, 0, 0},
    {"vs_db3d89b7" EMPTY_V, 0, 1},
    {"vs_07a51686" EMPTY_V, 1, 1},
    {"vs_9d89d7d8" EMPTY_V, 1, 1},
    {"vs_744de2c2" EMPTY_V, 0, 0},
    {"vs_21914fd4" EMPTY_V, 0, 1},
    {"vs_fed731b0_fe0ad3b5ef27963f86ce78fad41d92027793e04f", 1, 1},
    {"vs_40423040" EMPTY_V, 0, 1},
    {"vs_2bbdb1a3_7bd0373381e942eb825fb5e6e79d3074f6e0200c", 1, 1},
    {"vs_e9761cb7" EMPTY_V, 1, 1},
    {"vs_7d93f091" EMPTY_V, 1, 1},
    {"vs_fb93b2c7" EMPTY_V, 1, 1},
    {"vs_f76ef47e" EMPTY_V, 1, 1},
    {"vs_8e3504e4" EMPTY_V, .5, 0},
    {"vs_bd7d6227" EMPTY_V, 0, 0},
};

enum {
  EMPTY_SHADERS = sizeof emptyShaders / sizeof *emptyShaders,
  EMPTY_CORNER_COUNT = sizeof emptyCorners / sizeof *emptyCorners
};

static NSString *const emptySource =
    @"#include <metal_stdlib>\nusing namespace metal;\n"
     "struct T { sampler s, c; ulong b; texture2d<float> i; ulong l; }; struct K { constant float4 *c; }; struct O { float4 a [[color(0)]], b [[color(1)]]; };\n"
     "fragment float4 empty75(constant T &t [[buffer(1)]]) { float4 c = t.i.read(uint2(0)); return c.w == 0 ? float4(0, 0, c.z, 65504) : c; }\n"
     "fragment float4 empty82(constant T &t [[buffer(1)]]) { float4 c = t.i.read(uint2(0)); float s = dot(c.xy, c.xy), e = saturate((s + max(1 - s, 0.0f)) * -5.000000477f + 4.750000477f); return float4(e * e * (3 - 2 * e), 0, max(c.z, 0.0f), c.w); }\n"
     "fragment O empty78(constant K &k [[buffer(0)]], constant T &t [[buffer(1)]]) { float4 c = t.i.read(uint2(0)), z = k.c[263]; float h = float(as_type<int>(k.c[260].w)), y = (h * z.y) * (1 / h) * 0.0625f, g = saturate(z.z / c.w) * (z.y - z.x) + z.x, a = 0, b = 0, n = as_type<float>(1232348144), w = 0;\n"
     "  for (int i = -4; i <= 4; i++) { bool in = g >= fabs(dot(float2(y), float2(i))); if (in && c.x > a) a = c.x; b = fmax(b, c.z); if (in && n >= c.w) { n = c.w; w = g; } } return {float4(a, b, w, n), float4(a, n, b, n)}; }\n"
     "fragment float4 empty87() { return float4(0, 0, 0, 1); } fragment float4 empty0() { return 0; }\n";

// an image of one colour: the colour's number, and how many times in a row its draw was left out
enum { EMPTY_DEEP = 1u << 31 };

typedef struct {
  void *image;
  uint32_t is, left;
} EmptyImage;

// gives: number of the colour in the first image; the second image gets the next number
typedef struct {
  uint32_t shader, from[2];
  float number[EMPTY_NUMBERS];
  uint32_t gives;
} EmptyRecipe;

// same: blending 0, 0, 0, 1 changes nothing
typedef struct {
  id pipe;
  const EmptyShader *is;
  const EmptyCorner *corner;
  BOOL same;
  _Atomic(id) cheap;
} EmptyPipe;

typedef struct { // the open step of this thread
  id step, image[2], table[2], use[EMPTY_USES];
  NSUInteger at[2], w, h;
  unsigned uses;
  const EmptyPipe *pipe;
  int images;
  NSUInteger cull, winding;
  BOOL keeps, whole, covers, inside, lines, biased, drawn, over;
  uint32_t had[2], left, now[2];
  // deep: the depth image. Are its depth and its stencil values part of this step, is all of it? is: what it holds at
  // this moment
  const struct EmptyState *state;
  id deep;
  uint8_t ref[2];
  BOOL depth, stencil, all, hidden;
  uint32_t is;
} EmptyStep;

// ready: 1 the test has passed, -1 never
static BOOL emptyOn;
static _Atomic int emptyReady;
static id<MTLDevice> emptyGpu;
static os_unfair_lock emptyLock = OS_UNFAIR_LOCK_INIT; // for the next three lines
static EmptyImage emptyImages[EMPTY_IMAGES];
static _Atomic int emptyImageCount;
// numbers are never given twice
static EmptyRecipe emptyRecipes[EMPTY_RECIPES];
static unsigned emptyNextRecipe;
static uint32_t emptyNextNumber = 2;

static struct {
  uint64_t number;
  uint8_t kind;
} emptySamplers[EMPTY_STATES];

static unsigned emptySamplerCount;

// the stencil part, seen from the front or from behind: compare function, three operations, two masks
typedef struct {
  uint8_t test, fail, depthFail, pass, reads, writes;
} EmptySide;

// the depth part: compare function, does it write?
typedef struct EmptyState {
  id state;
  uint8_t test, writes;
  EmptySide side[2];
} EmptyState;

static EmptyState emptyStates[EMPTY_STATES];
static unsigned emptyStateCount;
static const EmptyState emptyNoState = {
    .test = MTLCompareFunctionAlways, .side = {{.test = MTLCompareFunctionAlways}, {.test = MTLCompareFunctionAlways}}};
// only added to, and kept for ever, so no other program can get the same address
static EmptyPipe emptyPipes[EMPTY_PIPES];
static _Atomic int emptyPipeCount;
// emptyNow: the step worth watching, for a quick compare
static __thread EmptyStep emptyStep;
static _Atomic(void *) emptyNow;
// when did the chip last get the order to write into a buffer? Each buffer has two places: two buffers may share one of
// them, but hardly ever both
static _Atomic uint32_t emptyWritten[2][16384];
// drawn, left out, cheaper program
static _Atomic unsigned emptyTold[EMPTY_SHADERS + 1];
static unsigned long emptyTally[EMPTY_SHADERS][3];

// each reason once for each shader
static BOOL emptyNews(unsigned what, const EmptyShader *is) {
  return !(atomic_fetch_or(&emptyTold[is ? is - emptyShaders : EMPTY_SHADERS], 1u << what) & 1u << what);
}

static void emptyTell(unsigned what, const EmptyShader *is, const char *text) {
  if (emptyNews(what, is)) note("empty: %.11s: %s\n", is ? is->name : "", text);
}

// nothing may ever be thrown into DXMT
static void emptyOops(NSException *x) {
  atomic_store(&emptyReady, -1);
  atomic_store(&emptyNow, NULL);
  note("empty: %s, everything is drawn from now on\n", x.reason.UTF8String ?: "?");
}

typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} EmptyHook;

static BOOL emptySwap(const EmptyHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    if (!t || strcmp(t, h[i].types)) {
      note("empty: this macOS is different (%s %s), doing nothing\n", h[i].name, t ?: "missing");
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

// ---- which images are of one colour? ----
// a view shows the memory of another image
static id emptyRoot(id t) { return czRoot(t); }

static uint32_t emptyDrop(void *image, uint32_t *left) { // forgets an image, and tells what it was
  uint32_t is = 0;
  if (!atomic_load_explicit(&emptyImageCount, memory_order_acquire)) return 0;
  os_unfair_lock_lock(&emptyLock);
  int n = atomic_load(&emptyImageCount);
  for (int i = 0; i < n; i++)
    if (emptyImages[i].image == image) {
      is = emptyImages[i].is;
      if (left) *left = emptyImages[i].left;
      emptyImages[i] = emptyImages[n - 1];
      atomic_store(&emptyImageCount, n - 1);
      break;
    }
  os_unfair_lock_unlock(&emptyLock);
  return is;
}

// hangs on an image and goes with it: another image may get the same address
@interface PetitEmptyEnd : NSObject {
@public
  void *image;
}
@end
@implementation PetitEmptyEnd

- (void)dealloc {
  emptyDrop(image, NULL);
  [super dealloc];
}

@end
static char emptyKey;

static void emptyPut(id image, uint32_t is, uint32_t left) {
  if (!objc_getAssociatedObject(image, &emptyKey)) {
    PetitEmptyEnd *e = [[PetitEmptyEnd alloc] init];
    e->image = image;
    objc_setAssociatedObject(image, &emptyKey, e, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [e release];
  }
  os_unfair_lock_lock(&emptyLock);
  int n = atomic_load(&emptyImageCount), i = 0;
  while (i < n && emptyImages[i].image != image) i++;
  // full: a depth image that was only cleared makes room
  if (i == EMPTY_IMAGES)
    for (i = 0; i < EMPTY_IMAGES && (!(emptyImages[i].is & EMPTY_DEEP) || emptyImages[i].left); i++) {}
  if (i < EMPTY_IMAGES) {
    emptyImages[i] = (EmptyImage){image, is, left};
    if (i == n) atomic_store_explicit(&emptyImageCount, n + 1, memory_order_release);
  }
  os_unfair_lock_unlock(&emptyLock);
}

static uint32_t emptyIs(id image) {
  uint32_t is = 0;
  os_unfair_lock_lock(&emptyLock);
  for (int i = 0, n = atomic_load(&emptyImageCount); i < n && !is; i++)
    if (emptyImages[i].image == image) is = emptyImages[i].is;
  os_unfair_lock_unlock(&emptyLock);
  return is;
}

// a depth image is in the same list. Its number: bit 31, then the depth that all of it holds (1: 0.0, 2: 1.0, 0: not
// known), then which bits of the stencil values are known, and these bits
static uint32_t emptyDeep(int depth, int known, int stencil) {
  return EMPTY_DEEP | (uint32_t)depth << 16 | (uint32_t)known << 8 | (uint32_t)(stencil & known);
}

static int emptyEnd(double depth) { return depth == 0 ? 1 : depth == 1 ? 2 : 0; }

static uint32_t emptyNumber(EmptyRecipe *r) { // the number of the colour this recipe gives
  os_unfair_lock_lock(&emptyLock);
  uint32_t gives = 0;
  for (int i = 0; i < EMPTY_RECIPES && !gives; i++)
    if (emptyRecipes[i].gives && !memcmp(&emptyRecipes[i], r, offsetof(EmptyRecipe, gives)))
      gives = emptyRecipes[i].gives;
  // a recipe that had to go gets a new number next time
  if (!gives && emptyNextNumber < UINT32_MAX - 2) {
    gives = r->gives = emptyNextNumber;
    emptyNextNumber += 2;
    emptyRecipes[emptyNextRecipe++ % EMPTY_RECIPES] = *r;
  }
  os_unfair_lock_unlock(&emptyLock);
  return gives;
}

// in 1/15 seconds
static uint32_t emptyClock(void) { return (uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >> 26); }

// not by the object: a new one often gets the place of one that has just gone
static _Atomic uint32_t *emptyWhen(id<MTLBuffer> b, int i) {
  return &emptyWritten[i][(b.gpuAddress + b.length) * (i ? 0x9FB21C651E98DF25ull : 0x9E3779B97F4A7C15ull) >> 50];
}

// written in the last second?
static BOOL emptyRecent(id buffer) {
  uint32_t t = emptyClock();
  return t - atomic_load_explicit(emptyWhen(buffer, 0), memory_order_relaxed) < 15 &&
         t - atomic_load_explicit(emptyWhen(buffer, 1), memory_order_relaxed) < 15;
}

static void emptyWrites(id r) { // the chip is about to write to this image or buffer
  if (!r) return;
  if (![r respondsToSelector:@selector(parentTexture)]) {
    if (![r respondsToSelector:@selector(gpuAddress)]) return;
    uint32_t t = emptyClock();
    atomic_store_explicit(emptyWhen(r, 0), t, memory_order_relaxed);
    atomic_store_explicit(emptyWhen(r, 1), t, memory_order_relaxed);
    return;
  }
  if (atomic_load_explicit(&emptyImageCount, memory_order_relaxed)) emptyDrop(emptyRoot(r), NULL);
}

// ---- samplers and depth states: watched from the start of the library, the game may make them before its first image
static id (*emptyRealSampler)(id, SEL, MTLSamplerDescriptor *), (*emptyRealDepth)(id, SEL, MTLDepthStencilDescriptor *);

// Metal gives the number of a sampler that is gone to the next one: the last one counts
static void emptyNoteSampler(uint64_t number, uint8_t kind) {
  os_unfair_lock_lock(&emptyLock);
  unsigned i = 0;
  while (i < emptySamplerCount && emptySamplers[i].number != number) i++;
  if (i < EMPTY_STATES) {
    emptySamplers[i].number = number;
    emptySamplers[i].kind = kind;
    if (i == emptySamplerCount) emptySamplerCount++;
  }
  os_unfair_lock_unlock(&emptyLock);
}

// 1: outside the image it goes on with pixels of the image, 2: with a colour of its own
static id emptySamplerHook(id d, SEL s, MTLSamplerDescriptor *x) {
  id p = emptyRealSampler(d, s, x);
  if (p && x.supportArgumentBuffers)
    emptyNoteSampler([(id<MTLSamplerState>)p gpuResourceID]._impl,
                     x.sAddressMode <= MTLSamplerAddressModeMirrorRepeat &&
                             x.tAddressMode <= MTLSamplerAddressModeMirrorRepeat && x.normalizedCoordinates
                         ? 1
                         : 2);
  return p;
}

static uint8_t emptySampler(uint64_t number) {
  uint8_t k = 0;
  os_unfair_lock_lock(&emptyLock);
  for (unsigned i = 0; i < emptySamplerCount && !k; i++)
    if (emptySamplers[i].number == number) k = emptySamplers[i].kind;
  os_unfair_lock_unlock(&emptyLock);
  return k;
}

static id emptyDepthHook(id d, SEL s, MTLDepthStencilDescriptor *x) {
  id p = emptyRealDepth(d, s, x);
  if (!p) return p;
  EmptyState n = {.state = p,
                  .test = (uint8_t)x.depthCompareFunction,
                  .writes = x.depthWriteEnabled,
                  .side = {emptyNoState.side[0], emptyNoState.side[1]}};
  MTLStencilDescriptor *f[2] = {x.frontFaceStencil, x.backFaceStencil};
  // a stencil value has 8 bits
  for (int i = 0; i < 2; i++)
    if (f[i])
      n.side[i] = (EmptySide){(uint8_t)f[i].stencilCompareFunction,
                              (uint8_t)f[i].stencilFailureOperation,
                              (uint8_t)f[i].depthFailureOperation,
                              (uint8_t)f[i].depthStencilPassOperation,
                              (uint8_t)f[i].readMask,
                              (uint8_t)f[i].writeMask};
  // kept, so no other state can get its address
  os_unfair_lock_lock(&emptyLock);
  unsigned i = 0;
  while (i < emptyStateCount && emptyStates[i].state != p) i++;
  if (i == emptyStateCount && i < EMPTY_STATES) {
    [p retain];
    emptyStates[i] = n;
    emptyStateCount++;
  }
  os_unfair_lock_unlock(&emptyLock);
  return p;
}

// an entry never changes and never moves
static const EmptyState *emptyStateOf(id state) {
  const EmptyState *k = NULL;
  os_unfair_lock_lock(&emptyLock);
  for (unsigned i = 0; i < emptyStateCount && !k; i++)
    if (emptyStates[i].state == state) k = &emptyStates[i];
  os_unfair_lock_unlock(&emptyLock);
  return k;
}

static void emptyWatch(id<MTLDevice> d) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const EmptyHook h[] = {
        {object_getClass(d), "newSamplerStateWithDescriptor:", "@24@0:8@16", (IMP)emptySamplerHook, &emptyRealSampler},
        {object_getClass(d), "newDepthStencilStateWithDescriptor:", "@24@0:8@16", (IMP)emptyDepthHook,
         &emptyRealDepth}};
    if (!emptySwap(h, 2)) atomic_store(&emptyReady, -1);
  });
}

// ---- programs ----
static id (*emptyRealPipe)(id, SEL, MTLRenderPipelineDescriptor *, NSUInteger, void *, NSError **);

// is a pixel still the same after 0, 0, 0, 1 has been blended with it?
static BOOL emptySame(MTLRenderPipelineColorAttachmentDescriptor *a) {
#define EMPTY_ONE(f) ((f) == MTLBlendFactorOne || (f) == MTLBlendFactorSourceAlpha)
  MTLBlendFactor c = a.sourceRGBBlendFactor, w = a.sourceAlphaBlendFactor;
  if (!a.blendingEnabled) return !a.writeMask;
  return (!(a.writeMask & ~MTLColorWriteMaskAlpha) ||
          (a.rgbBlendOperation == MTLBlendOperationAdd &&
           (c <= MTLBlendFactorSourceColor || c == MTLBlendFactorSourceAlpha ||
            c == MTLBlendFactorOneMinusSourceAlpha) &&
           EMPTY_ONE(a.destinationRGBBlendFactor))) &&
         (!(a.writeMask & MTLColorWriteMaskAlpha) ||
          (a.alphaBlendOperation == MTLBlendOperationAdd &&
           (w == MTLBlendFactorZero || w == MTLBlendFactorOneMinusSourceAlpha) &&
           EMPTY_ONE(a.destinationAlphaBlendFactor)));
}

// in the background: the same program with the cheaper shader
static void emptyMake(EmptyPipe *p, MTLRenderPipelineDescriptor *x) {
  @autoreleasepool {
    static id<MTLLibrary> library;
    static dispatch_once_t once;
    NSError *e = nil;
    dispatch_once(&once, ^{
      NSError *y = nil;
      MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
      if (@available(macOS 15.0, *)) o.mathMode = MTLMathModeRelaxed;
      library = [emptyGpu newLibraryWithSource:emptySource options:o error:&y];
      if (!library) note("empty: no cheaper programs: %s\n", y.localizedDescription.UTF8String ?: "?");
    });
    id<MTLFunction> f = [library newFunctionWithName:@(p->is->cheap)];
    if (!f) return;
    x.fragmentFunction = f;
    x.binaryArchives = nil;
    x.label = @"petit empty";
    [f release];
    id made = [emptyGpu newRenderPipelineStateWithDescriptor:x error:&e];
    if (made) atomic_store_explicit(&p->cheap, made, memory_order_release);
    else note("empty: %s is not used: %s\n", p->is->cheap, e.localizedDescription.UTF8String ?: "?");
  }
}

static id emptyPipeHook(id d, SEL s, MTLRenderPipelineDescriptor *x, NSUInteger o, void *r, NSError **e) {
  id p = emptyRealPipe(d, s, x, o, r, e);
  if (!p) return p;
  @autoreleasepool {
    @try {
      const char *name = x.fragmentFunction.name.UTF8String;
      const EmptyShader *is = NULL;
      const EmptyCorner *v = NULL;
      for (int i = 0; name && i < EMPTY_SHADERS && !is; i++)
        if (!strcmp(name, emptyShaders[i].name)) is = &emptyShaders[i];
      if (!is) return p;
      name = x.vertexFunction.name.UTF8String;
      for (int i = 0; name && i < EMPTY_CORNER_COUNT && !v; i++)
        if (!strcmp(name, emptyCorners[i].name)) v = &emptyCorners[i];
      if (!v) {
        if (emptyNews(0, is)) note("empty: %.11s: its vertex shader is not known: %s\n", is->name, name ?: "none");
        return p;
      }
      BOOL fits =
          x.rasterSampleCount <= 1 && !x.alphaToCoverageEnabled && !x.alphaToOneEnabled && x.rasterizationEnabled;
      for (int i = 0; i < 8 && fits; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *a = x.colorAttachments[i];
        if (i >= MAX(is->writes, 1)) fits = a.pixelFormat == MTLPixelFormatInvalid;
        else
          fits = a.pixelFormat == is->format &&
                 (!is->writes || (!a.blendingEnabled && a.writeMask == MTLColorWriteMaskAll));
      }
      if (!fits) {
        emptyTell(1, is, "its program writes in another way");
        return p;
      }
      os_unfair_lock_lock(&emptyLock);
      int n = atomic_load(&emptyPipeCount), k = 0;
      while (k < n && emptyPipes[k].pipe != p) k++;
      BOOL fresh = k == n && n < EMPTY_PIPES;
      if (fresh) {
        EmptyPipe *q = &emptyPipes[n];
        q->pipe = [p retain];
        q->is = is;
        q->corner = v;
        q->same = !is->writes && emptySame(x.colorAttachments[0]);
        atomic_store_explicit(&emptyPipeCount, n + 1, memory_order_release);
      }
      os_unfair_lock_unlock(&emptyLock);
      if (fresh && is->cheap && !emptyPipes[n].same) {
        MTLRenderPipelineDescriptor *own = [x copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
          emptyMake(&emptyPipes[n], own);
          [own release];
        });
      }
    } @catch (NSException *y) { emptyOops(y); }
  }
  return p;
}

static const EmptyPipe *emptyPipeOf(id p) {
  int n = atomic_load_explicit(&emptyPipeCount, memory_order_acquire);
  for (int i = 0; i < n; i++)
    if (emptyPipes[i].pipe == p) return &emptyPipes[i];
  return NULL;
}

// ---- one draw ----
// one picture, seen as it is, in memory of its own that only the chip can reach. DXMT makes some images in another
// format of the same size and always uses them through a view
static BOOL emptyPlain(id<MTLTexture> t) {
  id<MTLTexture> r = emptyRoot(t);
  MTLTextureSwizzleChannels z = t.swizzle;
  if (z.red != MTLTextureSwizzleRed || z.green != MTLTextureSwizzleGreen || z.blue != MTLTextureSwizzleBlue ||
      z.alpha != MTLTextureSwizzleAlpha)
    return NO;
  return (t.pixelFormat == EMPTY_F16 || t.pixelFormat == EMPTY_R8) && t.textureType == MTLTextureType2D &&
         r.textureType == MTLTextureType2D && r.mipmapLevelCount == 1 && r.arrayLength == 1 && r.sampleCount == 1 &&
         r.storageMode == MTLStorageModePrivate && !r.heap && !r.buffer && !r.iosurface;
}

// which image, and what is different?
static void emptyTellImage(unsigned what, const char *why, const EmptyShader *is, id<MTLTexture> t) {
  if (!t || !emptyNews(what, is)) return;
  id<MTLTexture> r = emptyRoot(t);
  note(
      "empty: %.11s: %s: %lux%lu, format %lu of %lu, type %lu of %lu, %lu levels, %lu layers, %lu samples, storage %lu%s%s%s\n",
      is->name, why, (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.pixelFormat,
      (unsigned long)r.pixelFormat, (unsigned long)t.textureType, (unsigned long)r.textureType,
      (unsigned long)r.mipmapLevelCount, (unsigned long)r.arrayLength, (unsigned long)r.sampleCount,
      (unsigned long)r.storageMode, r.heap ? ", heap" : "", r.buffer ? ", buffer" : "", r.iosurface ? ", shared" : "");
}

static BOOL emptyConstants(EmptyStep *c, uint64_t from, const EmptyShader *is, float *to) { // as the chip will see them
  for (unsigned i = 0; i < MIN(c->uses, (unsigned)EMPTY_USES); i++) {
    if ([c->use[i] respondsToSelector:@selector(parentTexture)] ||
        ![c->use[i] respondsToSelector:@selector(gpuAddress)])
      continue;
    id<MTLBuffer> b = c->use[i];
    uint64_t at = b.gpuAddress, size = b.length;
    if (from < at || from >= at + size) continue;
    // then they are not there yet
    if (b.storageMode == MTLStorageModePrivate || !b.contents) {
      emptyTell(2, is, "the constants are in memory that only the chip can read");
      return NO;
    }
    if (emptyRecent(b)) {
      emptyTell(7, is, "the chip itself writes the constants");
      return NO;
    }
    const char *p = (const char *)b.contents + (from - at);
    for (int k = 0, n = 0; k < 2; n += is->number[k++].count) {
      uint64_t o = is->number[k].row * 16 + is->number[k].first * 4, m = is->number[k].count * 4;
      if (!m) break;
      if (from - at + o + m > size) {
        emptyTell(9, is, "there are fewer constants than expected");
        return NO;
      }
      memcpy(to + n, p + o, m);
    }
    return YES;
  }
  emptyTell(10, is, "the constants are in a buffer that is not known");
  return NO;
}

// is the triangle seen from the front?
static BOOL emptyFront(const EmptyStep *c) {
  return (c->winding == MTLWindingCounterClockwise) == c->pipe->corner->left;
}

static BOOL emptyCompare(int test, int a, int b) {
  return test == MTLCompareFunctionAlways || (test == MTLCompareFunctionLess && a < b) ||
         (test == MTLCompareFunctionLessEqual && a <= b) || (test == MTLCompareFunctionEqual && a == b) ||
         (test == MTLCompareFunctionNotEqual && a != b) || (test == MTLCompareFunctionGreaterEqual && a >= b) ||
         (test == MTLCompareFunctionGreater && a > b);
}

// does this draw write depth or stencil values for which the step has no image? The chip keeps them until the end of
// the step and compares the next draw with them. DXMT switches such writing off in the state
static BOOL emptyHides(const EmptyStep *c) {
  const EmptyState *z = c->state;
  if (!z || (!c->depth && z->writes)) return YES;
  if (!c->stencil)
    for (int i = 0; i < 2; i++)
      if (z->side[i].writes && (z->side[i].fail | z->side[i].depthFail | z->side[i].pass)) return YES;
  return NO;
}

static BOOL emptyFits(const EmptyStep *c) { // would this draw fill all of the picture, once?
  const EmptyState *z = c->state;
  if (!z || c->hidden || !c->covers || !c->inside || c->lines ||
      (c->cull && (c->cull == MTLCullModeFront) == emptyFront(c)))
    return NO;
  // without a depth image Metal compares with depth 1 and stencil 0
  if (c->biased && (z->test != MTLCompareFunctionAlways || z->writes)) return NO;
  const EmptySide *f = &z->side[!emptyFront(c)];
  int d = emptyEnd(c->pipe->corner->depth), there = c->depth ? c->is >> 16 & 3 : 2,
      known = c->stencil ? c->is >> 8 & 255 : 255, v = c->stencil ? c->is & 255 : 0, ref = c->ref[!emptyFront(c)];
  // nothing is nearer than 1, nothing farther than 0
  BOOL deep = z->test == MTLCompareFunctionAlways || (z->test == MTLCompareFunctionLessEqual && d == 1) ||
              (z->test == MTLCompareFunctionGreaterEqual && d == 2) || (d && there && emptyCompare(z->test, d, there));
  return deep && (f->test == MTLCompareFunctionAlways ||
                  (!(f->reads & ~known) && emptyCompare(f->test, ref & f->reads, v & f->reads)));
}

// what does the depth image hold after a draw that fills all of the picture?
static uint32_t emptyThen(const EmptyStep *c) {
  const EmptyState *z = c->state;
  const EmptySide *f = &z->side[!emptyFront(c)];
  int d = c->is >> 16 & 3, known = c->is >> 8 & 255, v = c->is & 255, m = f->writes;
  if (c->depth && z->writes) d = emptyEnd(c->pipe->corner->depth);
  if (c->stencil && f->pass != MTLStencilOperationKeep) {
    known &= ~m;
    if (f->pass == MTLStencilOperationZero || f->pass == MTLStencilOperationReplace) {
      known |= m;
      v = (v & ~m) | (f->pass == MTLStencilOperationZero ? 0 : c->ref[!emptyFront(c)] & m);
    }
  }
  return emptyDeep(d, known, v);
}

// is that the same as before? For the values that the draw writes it has to be known
static BOOL emptyCalm(const EmptyStep *c) {
  const EmptyState *z = c->state;
  const EmptySide *f = &z->side[!emptyFront(c)];
  uint32_t n = emptyThen(c), m = f->writes;
  BOOL counts = c->stencil && f->pass != MTLStencilOperationKeep && m;
  return !emptyHides(c) && (!c->depth || !z->writes || ((n >> 16 & 3) && (n >> 16 & 3) == (c->is >> 16 & 3))) &&
         (!counts || ((f->pass == MTLStencilOperationZero || f->pass == MTLStencilOperationReplace) &&
                      !(m & ~(c->is >> 8)) && !((n ^ c->is) & m)));
}

// for the log: how does the game use this shader? Once for each of them
static void emptyShow(const EmptyStep *c, const char *says) {
  const EmptyState *z = c->state ?: &emptyNoState;
  const EmptySide *f = &z->side[0], *g = &z->side[1];
  id<MTLTexture> t = c->deep;
  note(
      "empty: %.11s, first draw: %lux%lu, %s. Viewport %d, scissor %d, lines %d, cull %lu, winding %lu, bias %d, state%s: test %d, writes %d, front %d %d %d %d mask %d %d, back %d %d %d %d mask %d %d, reference %d. Depth image %lux%lu format %lu, depth %d, stencil %d, all %d, holds %x\n",
      c->pipe->is->name, (unsigned long)c->w, (unsigned long)c->h, says, c->covers, c->inside, c->lines,
      (unsigned long)c->cull, (unsigned long)c->winding, c->biased, c->state ? "" : " NOT KNOWN", z->test, z->writes,
      f->test, f->fail, f->depthFail, f->pass, f->reads, f->writes, g->test, g->fail, g->depthFail, g->pass, g->reads,
      g->writes, c->ref[0], (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.pixelFormat, c->depth,
      c->stencil, c->all, c->is);
}

static int emptyDecide(EmptyStep *c) { // 0 it has to draw, 1 it can be left out, 2 the cheaper program can do it
  const EmptyShader *is = c->pipe->is;
  uint32_t from[2] = {0, 0}, now[2] = {EMPTY_ZERO, EMPTY_ZERO};
  EmptyRecipe r = {.shader = (uint32_t)(is - emptyShaders)};
  BOOL fits = emptyFits(c), calm = fits && emptyCalm(c);
  c->hidden |= emptyHides(c);
  if (emptyNews(3, is))
    emptyShow(c, !fits  ? "it does not fill all of it"
                 : calm ? "it fills all of it"
                        : "it fills all of it and changes the depth image");
  c->is = fits ? emptyThen(c) : emptyDeep(0, 0, 0);
  if (!fits) return 0;
  if (is->reads[0]) { // its table: sampler, sampler for cubes, detail bias, images
    const char *t = [(id<MTLBuffer>)c->table[1] contents];
    if (!t || c->at[1] + is->reads[0] + 24 > [(id<MTLBuffer>)c->table[1] length]) {
      emptyTell(4, is, "the table cannot be read");
      return 0;
    }
    uint64_t n;
    t += c->at[1];
    for (int i = 0; i < 2 && is->reads[i]; i++) {
      memcpy(&n, t + is->reads[i], 8);
      id<MTLTexture> x = czListed(c->use, MIN(c->uses, (unsigned)EMPTY_USES), n);
      // smaller: some shaders read outside of it then
      if (!x) {
        emptyTell(11, is, "an image is not known");
        return 0;
      }
      if (!(from[i] = emptyIs(emptyRoot(x)))) {
        emptyTell(15, is, "an image it reads is not of one colour");
        return 0;
      }
      if (!emptyPlain(x) || (is->writes && (x.width < c->w || x.height < c->h))) {
        emptyTellImage(12, "an image is read in another way", is, x);
        return 0;
      }
    }
    memcpy(&n, t + is->sampler, 8);
    uint8_t k = emptySampler(n);
    if (k != 1) {
      emptyTell(5, is, k ? "a sampler adds a colour of its own" : "a sampler is not known");
      return 0;
    }
  }
  if (!is->writes) return from[0] != EMPTY_ZERO ? 0 : c->pipe->same && calm ? 1 : 2;
  if (c->images != is->writes || !c->whole ||
      (c->images > 1 && ([(id<MTLTexture>)c->image[1] width] != c->w || [(id<MTLTexture>)c->image[1] height] != c->h ||
                         emptyRoot(c->image[0]) == emptyRoot(c->image[1])))) {
    emptyTell(6, is, "the step does not write whole images");
    return 0;
  }
  for (int i = 0; i < c->images; i++)
    if (!emptyPlain(c->image[i])) {
      emptyTellImage(13, "an image is of another kind", is, c->image[i]);
      return 0;
    }
  r.from[0] = from[0];
  r.from[1] = from[1];
  if (is->number[0].count) {
    uint64_t at;
    const char *t = [(id<MTLBuffer>)c->table[0] contents];
    if (!t || c->at[0] + 8 > [(id<MTLBuffer>)c->table[0] length]) {
      emptyTell(4, is, "the table cannot be read");
      return 0;
    }
    memcpy(&at, t + c->at[0], 8);
    if (!emptyConstants(c, at, is, r.number)) return 0;
  }
  BOOL zero = is->zero && is->zero(r.number, from);
  if (!is->reads[0] && !zero) return 0; // it makes a real picture
  if (is->reads[0]) {
    if (!(now[0] = emptyNumber(&r))) return 0;
    now[1] = now[0] + 1;
    if (zero) now[0] = EMPTY_ZERO;
  }
  c->drawn = YES;
  c->now[0] = now[0];
  c->now[1] = now[1];
  BOOL there =
      c->keeps && calm && c->had[0] == now[0] && (c->images == 1 || c->had[1] == now[1]) && c->left < EMPTY_AGAIN;
  c->left = there ? c->left + 1 : 0;
  if (there) return 1;
  // the cheaper programs are only proven for usual numbers
  if (is->zero) return zero ? 2 : 0;
  for (int i = 0, k = is->number[0].count; i < is->number[1].count; i++)
    if (!(r.number[k + i] >= 0 && r.number[k + i] <= 1e6f)) return 0;
  return 2;
}

// for the log: after 600 and after 36000 frames, what became of the steps of this chain
static void emptyCount(int q, int way) {
  if (++emptyTally[q][way] == 1 && way == 1)
    note("empty: %.11s is left out, for the first time after %lu draws\n", emptyShaders[q].name,
         emptyTally[q][0] + emptyTally[q][2]);
  unsigned long n = emptyTally[q][0] + emptyTally[q][1] + emptyTally[q][2];
  if (emptyShaders[q].writes || (n != 600 && n != 36000)) return;
  int i = q;
  char x[512];
  size_t k = 0;
  while (i && emptyShaders[i - 1].writes) i--;
  for (; i <= q && k < sizeof x; i++)
    k += snprintf(x + k, sizeof x - k, " %.11s %lu/%lu/%lu", emptyShaders[i].name, emptyTally[i][0], emptyTally[i][2],
                  emptyTally[i][1]);
  note("empty: %lu frames. Drawn/with a cheaper program/left out:%s\n", n, x);
}

// ---- hooks: for most calls one compare ----
#define EMPTY_MINE(e) (e == (id)atomic_load_explicit(&emptyNow, memory_order_relaxed) && e == emptyStep.step)

// this step is of no more interest: the images it writes stay forgotten
static void emptyLeave(void) {
  emptyStep.step = nil;
  atomic_store_explicit(&emptyNow, NULL, memory_order_relaxed);
}

// a draw of any other kind
static void emptyOther(void) {
  if (emptyStep.pipe) emptyTell(14, emptyStep.pipe->is, "the step draws something else, too");
  emptyLeave();
}

static id (*emptyRealNew)(id, SEL, MTLRenderPassDescriptor *);
static void (*emptyRealSet)(id, SEL, id), (*emptyRealEnd)(id, SEL), (*emptyRealState)(id, SEL, id),
    (*emptyRealTex)(id, SEL, id, NSUInteger), (*emptyRealUseC)(id, SEL, id, NSUInteger),
    (*emptyRealTo)(id, SEL, id, id);
static void (*emptyRealBuffer)(id, SEL, id, NSUInteger, NSUInteger),
    (*emptyRealOffset)(id, SEL, NSUInteger, NSUInteger), (*emptyRealUse)(id, SEL, id, NSUInteger, NSUInteger),
    (*emptyRealViews)(id, SEL, const MTLViewport *, NSUInteger),
    (*emptyRealCuts)(id, SEL, const MTLScissorRect *, NSUInteger);
static void (*emptyRealCull)(id, SEL, NSUInteger), (*emptyRealWinding)(id, SEL, NSUInteger),
    (*emptyRealFill)(id, SEL, NSUInteger), (*emptyRealBias)(id, SEL, float, float, float),
    (*emptyRealDraw)(id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger, NSUInteger),
    (*emptyRealDrawT)(id, SEL, NSUInteger, id, NSUInteger);
static void (*emptyRealDrawI)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSInteger,
                              NSUInteger),
    (*emptyRealDrawIT)(id, SEL, NSUInteger, NSUInteger, id, NSUInteger, id, NSUInteger),
    (*emptyRealMesh)(id, SEL, MTLSize, MTLSize, MTLSize), (*emptyRealMeshT)(id, SEL, id, NSUInteger, MTLSize, MTLSize);

static id emptyNewHook(id b, SEL s, MTLRenderPassDescriptor *d) {
  id e = emptyRealNew(b, s, d);
  if (!e) return e;
  int ready = atomic_load_explicit(&emptyReady, memory_order_relaxed);
  BOOL look = ready == 1 && atomic_load_explicit(&emptyPipeCount, memory_order_relaxed);
  // only has the address of an old one
  if (e == (id)atomic_load_explicit(&emptyNow, memory_order_relaxed)) emptyLeave();
  @try {
    MTLRenderPassDepthAttachmentDescriptor *da = d.depthAttachment;
    MTLRenderPassStencilAttachmentDescriptor *sa = d.stencilAttachment;
    id<MTLTexture> dt = da.texture, st = sa.texture, deep = dt ?: st;
    BOOL clears =
        ready >= 0 && ((dt && da.loadAction == MTLLoadActionClear) || (st && sa.loadAction == MTLLoadActionClear));
    if (!look && !clears && !atomic_load_explicit(&emptyImageCount, memory_order_relaxed)) return e;
    MTLRenderPassColorAttachmentDescriptorArray *a = d.colorAttachments;
    EmptyStep *c = &emptyStep;
    id t[8], u;
    uint32_t had[2] = {0, 0}, left[2] = {0, 0}, is = emptyDeep(0, 0, 0);
    int n = 0;
    for (int i = 0; i < 8; i++) {
      MTLRenderPassColorAttachmentDescriptor *x = a[i];
      if ((t[i] = x.texture)) {
        n = i + 1;
        uint32_t l = 0, h = emptyDrop(emptyRoot(t[i]), &l);
        if (i < 2) {
          had[i] = h;
          left[i] = l;
        }
        if ((u = x.resolveTexture)) emptyDrop(emptyRoot(u), NULL);
      }
    }
    if (deep) {
      deep = emptyRoot(deep);
      uint32_t h = emptyDrop(deep, NULL);
      if (h & EMPTY_DEEP) is = h;
      if ((u = da.resolveTexture)) emptyDrop(emptyRoot(u), NULL);
      if ((u = sa.resolveTexture)) emptyDrop(emptyRoot(u), NULL);
      if (dt && st && emptyRoot(st) != deep) {
        emptyDrop(emptyRoot(st), NULL);
        is = emptyDeep(0, 0, 0);
        clears = NO;
        deep = nil;
      }
    }
    // a step that only clears a depth image is of interest, too
    NSUInteger f = [(id<MTLTexture>)t[0] pixelFormat];
    BOOL chain = look && n && n <= 2 && (f == EMPTY_F16 || f == EMPTY_R8) && !d.visibilityResultBuffer;
    if (!chain && !(clears && deep)) return e;
    memset(c, 0, sizeof *c);
    c->image[0] = t[0];
    c->image[1] = t[1];
    c->images = chain ? n : 0;
    c->w = chain ? [(id<MTLTexture>)t[0] width] : deep.width;
    c->h = chain ? [(id<MTLTexture>)t[0] height] : deep.height;
    c->had[0] = had[0];
    c->had[1] = had[1];
    c->left = MAX(left[0], left[1]);
    c->covers = c->inside = c->keeps = c->whole = YES;
    c->state = &emptyNoState;
    id<MTLTexture> z = dt ?: st;
    NSUInteger w = d.renderTargetWidth, h = d.renderTargetHeight;
    BOOL part = (w && w < c->w) || (h && h < c->h) || d.renderTargetArrayLength > 1;
    if (part || (z && (z.width < c->w || z.height < c->h))) c->whole = NO; // only a part of the image is drawn
    // clears a bigger depth image than it draws: how much of it that clears depends on whether anything is drawn. Drawn
    // as ever
    if (chain && clears && (part || z.width != c->w || z.height != c->h)) return e;
    for (int i = 0; i < c->images; i++) {
      MTLRenderPassColorAttachmentDescriptor *x = a[i];
      if (x.loadAction != MTLLoadActionLoad) c->keeps = NO;
      if (x.storeAction != MTLStoreActionStore || x.level || x.slice || x.depthPlane) c->whole = NO;
    }
    if (z) {
      int k = is >> 16 & 3, known = is >> 8 & 255, v = is & 255;
      if (dt && da.loadAction != MTLLoadActionLoad)
        k = da.loadAction == MTLLoadActionClear ? emptyEnd(da.clearDepth) : 0;
      if (st && sa.loadAction != MTLLoadActionLoad) {
        known = sa.loadAction == MTLLoadActionClear ? 255 : 0;
        v = sa.clearStencil & 255;
      }
      c->is = emptyDeep(k, known, v);
      c->depth = dt != nil;
      c->stencil = st != nil;
      c->deep = deep;
      c->all = deep && !part && z.width == c->w && z.height == c->h && deep.width == c->w && deep.height == c->h &&
               deep.textureType == MTLTextureType2D && deep.mipmapLevelCount == 1 && deep.arrayLength == 1 &&
               deep.sampleCount == 1 && deep.storageMode == MTLStorageModePrivate && !deep.heap && !deep.buffer &&
               !deep.iosurface &&
               (!dt || (da.storeAction == MTLStoreActionStore && !da.level && !da.slice && !da.depthPlane)) &&
               (!st || (sa.storeAction == MTLStoreActionStore && !sa.level && !sa.slice && !sa.depthPlane));
    }
    c->step = e;
    atomic_store_explicit(&emptyNow, e, memory_order_relaxed);
  } @catch (NSException *y) { emptyOops(y); }
  return e;
}

static void emptySetHook(id e, SEL s, id p) {
  if (EMPTY_MINE(e) && (emptyStep.drawn || !emptyStep.images || !(emptyStep.pipe = emptyPipeOf(p)))) emptyLeave();
  emptyRealSet(e, s, p);
}

static void emptyBufferHook(id e, SEL s, id b, NSUInteger o, NSUInteger i) {
  if (i < 2 && EMPTY_MINE(e)) {
    if (emptyStep.drawn) emptyLeave();
    emptyStep.table[i] = b;
    emptyStep.at[i] = o;
  }
  emptyRealBuffer(e, s, b, o, i);
}

static void emptyOffsetHook(id e, SEL s, NSUInteger o, NSUInteger i) {
  if (i < 2 && EMPTY_MINE(e)) {
    if (emptyStep.drawn) emptyLeave();
    emptyStep.at[i] = o;
  }
  emptyRealOffset(e, s, o, i);
}

static void emptyUseHook(id e, SEL s, id r, NSUInteger u, NSUInteger g) {
  if (u & MTLResourceUsageWrite) {
    emptyWrites(r);
    if (EMPTY_MINE(e)) emptyLeave();
  } else if (EMPTY_MINE(e)) emptyStep.use[emptyStep.uses++ % EMPTY_USES] = r;
  emptyRealUse(e, s, r, u, g);
}

static void emptyStateHook(id e, SEL s, id x) {
  if (EMPTY_MINE(e)) emptyStep.state = emptyStateOf(x);
  emptyRealState(e, s, x);
}

static void (*emptyRealRef)(id, SEL, uint32_t), (*emptyRealRefs)(id, SEL, uint32_t, uint32_t);

// above 255 Metal takes 255, not the low bits. DXMT never sends that
static void emptyRefHook(id e, SEL s, uint32_t v) {
  if (EMPTY_MINE(e)) {
    emptyStep.ref[0] = emptyStep.ref[1] = (uint8_t)v;
    if (v > 255) emptyLeave();
  }
  emptyRealRef(e, s, v);
}

static void emptyRefsHook(id e, SEL s, uint32_t v, uint32_t back) {
  if (EMPTY_MINE(e)) {
    emptyStep.ref[0] = (uint8_t)v;
    emptyStep.ref[1] = (uint8_t)back;
    if ((v | back) > 255) emptyLeave();
  }
  emptyRealRefs(e, s, v, back);
}

static void emptyViewsHook(id e, SEL s, const MTLViewport *v, NSUInteger n) {
  if (n && EMPTY_MINE(e))
    emptyStep.covers = v->originX == 0 && v->originY == 0 && v->width == emptyStep.w && v->height == emptyStep.h &&
                       v->znear == 0 && v->zfar == 1;
  emptyRealViews(e, s, v, n);
}

static void emptyCutsHook(id e, SEL s, const MTLScissorRect *r, NSUInteger n) {
  if (n && EMPTY_MINE(e)) emptyStep.inside = !r->x && !r->y && r->width >= emptyStep.w && r->height >= emptyStep.h;
  emptyRealCuts(e, s, r, n);
}

static void emptyCullHook(id e, SEL s, NSUInteger m) {
  if (EMPTY_MINE(e)) emptyStep.cull = m;
  emptyRealCull(e, s, m);
}

static void emptyWindingHook(id e, SEL s, NSUInteger m) {
  if (EMPTY_MINE(e)) emptyStep.winding = m;
  emptyRealWinding(e, s, m);
}

static void emptyFillHook(id e, SEL s, NSUInteger m) {
  if (EMPTY_MINE(e)) emptyStep.lines = m != MTLTriangleFillModeFill;
  emptyRealFill(e, s, m);
}

static void emptyBiasHook(id e, SEL s, float b, float k, float l) {
  if (EMPTY_MINE(e)) emptyStep.biased = b != 0 || k != 0;
  emptyRealBias(e, s, b, k, l);
}

static void emptyEndHook(id e, SEL s) {
  BOOL mine = EMPTY_MINE(e);
  emptyRealEnd(e, s);
  if (!mine) return;
  EmptyStep *c = &emptyStep;
  int ready = atomic_load(&emptyReady);
  emptyLeave();
  @try {
    if (c->drawn && ready == 1)
      for (int i = 0; i < c->images; i++) emptyPut(emptyRoot(c->image[i]), c->now[i], c->left);
    // all of its draws were looked at, or it had none
    if (c->all && ready >= 0 && c->is != emptyDeep(0, 0, 0)) emptyPut(c->deep, c->is, c->images > 0);
  } @catch (NSException *x) { emptyOops(x); }
}

static void emptyDrawHook(id e, SEL s, NSUInteger t, NSUInteger v, NSUInteger n, NSUInteger i, NSUInteger b) {
  if (EMPTY_MINE(e)) {
    EmptyStep *c = &emptyStep;
    const EmptyPipe *p = c->pipe;
    int way = 0;
    if (p && !c->drawn && !(c->over && p->is->writes) && t == MTLPrimitiveTypeTriangle && !v && n == 3 && i == 1 && !b)
      @try {
        way = emptyDecide(c);
        id cheap = way == 2 ? atomic_load_explicit(&p->cheap, memory_order_acquire) : nil;
        if (way == 2 && !cheap) way = 0;
        emptyCount((int)(p->is - emptyShaders), way);
        // DXMT may put two last steps into one: the second one is looked at, too, but nothing else after the first one
        if (!p->is->writes) c->over = YES;
        else if (!c->drawn) emptyLeave();
        if (way == 1) return;
        if (way == 2) {
          SEL set = @selector(setRenderPipelineState:);
          emptyRealSet(e, set, cheap);
          emptyRealDraw(e, s, t, v, n, i, b);
          emptyRealSet(e, set, p->pipe);
          return;
        }
      } @catch (NSException *x) { emptyOops(x); }
    else emptyOther();
  }
  emptyRealDraw(e, s, t, v, n, i, b);
}

static void emptyDrawTHook(id e, SEL s, NSUInteger t, id b, NSUInteger o) {
  if (EMPTY_MINE(e)) emptyOther();
  emptyRealDrawT(e, s, t, b, o);
}

static void emptyDrawIHook(id e, SEL s, NSUInteger t, NSUInteger n, NSUInteger it, id ib, NSUInteger o, NSUInteger i,
                           NSInteger v, NSUInteger b) {
  if (EMPTY_MINE(e)) emptyOther();
  emptyRealDrawI(e, s, t, n, it, ib, o, i, v, b);
}

static void emptyDrawITHook(id e, SEL s, NSUInteger t, NSUInteger it, id ib, NSUInteger o, id b, NSUInteger p) {
  if (EMPTY_MINE(e)) emptyOther();
  emptyRealDrawIT(e, s, t, it, ib, o, b, p);
}

static void emptyMeshHook(id e, SEL s, MTLSize a, MTLSize o, MTLSize m) {
  if (EMPTY_MINE(e)) emptyOther();
  emptyRealMesh(e, s, a, o, m);
}

static void emptyMeshTHook(id e, SEL s, id b, NSUInteger at, MTLSize o, MTLSize m) {
  if (EMPTY_MINE(e)) emptyOther();
  emptyRealMeshT(e, s, b, at, o, m);
}

// ---- all other ways to write: jobs and copies ----
static void (*emptyRealBB)(id, SEL, id, NSUInteger, id, NSUInteger, NSUInteger),
    (*emptyRealFillB)(id, SEL, id, NSRange, uint8_t),
    (*emptyRealBT)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin),
    (*emptyRealBTO)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin,
                    NSUInteger);
static void (*emptyRealTT)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                           MTLOrigin),
    (*emptyRealTTS)(id, SEL, id, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSUInteger, NSUInteger),
    (*emptyRealTexs)(id, SEL, const id *, NSRange);

static void emptyUseCHook(id e, SEL s, id r, NSUInteger u) {
  if (u & MTLResourceUsageWrite) emptyWrites(r);
  emptyRealUseC(e, s, r, u);
}

// DXMT's own small jobs get images this way and do not say whether they write
static void emptyTexHook(id e, SEL s, id t, NSUInteger i) {
  if (t) emptyWrites(t);
  emptyRealTex(e, s, t, i);
}

static void emptyTexsHook(id e, SEL s, const id *t, NSRange r) {
  for (NSUInteger i = 0; t && i < r.length; i++)
    if (t[i]) emptyWrites(t[i]);
  emptyRealTexs(e, s, t, r);
}

static void emptyBBHook(id e, SEL s, id a, NSUInteger ao, id b, NSUInteger bo, NSUInteger n) {
  emptyWrites(b);
  emptyRealBB(e, s, a, ao, b, bo, n);
}

static void emptyFillBHook(id e, SEL s, id b, NSRange r, uint8_t v) {
  emptyWrites(b);
  emptyRealFillB(e, s, b, r, v);
}

static void emptyBTHook(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                        NSUInteger l, MTLOrigin g) {
  emptyWrites(t);
  emptyRealBT(e, s, b, o, r, m, z, t, sl, l, g);
}

static void emptyBTOHook(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                         NSUInteger l, MTLOrigin g, NSUInteger x) {
  emptyWrites(t);
  emptyRealBTO(e, s, b, o, r, m, z, t, sl, l, g, x);
}

static void emptyTTHook(id e, SEL s, id a, NSUInteger as, NSUInteger al, MTLOrigin ao, MTLSize z, id t, NSUInteger sl,
                        NSUInteger l, MTLOrigin g) {
  emptyWrites(t);
  emptyRealTT(e, s, a, as, al, ao, z, t, sl, l, g);
}

static void emptyTTSHook(id e, SEL s, id a, NSUInteger as, NSUInteger al, id t, NSUInteger sl, NSUInteger l,
                         NSUInteger sc, NSUInteger lc) {
  emptyWrites(t);
  emptyRealTTS(e, s, a, as, al, t, sl, l, sc, lc);
}

static void emptyToHook(id e, SEL s, id a, id t) {
  emptyWrites(t);
  emptyRealTo(e, s, a, t);
}

// Apple's temporal upscaler fills its output image in a way that none of these hooks sees (part of it does not run in
// this command buffer). So when it runs, all images are forgotten.
static void (*emptyRealScale)(id, SEL, id);
static id (*emptyRealScaler)(id, SEL, id);
static Class emptyScaler;

static void emptyScaleHook(id x, SEL s, id b) {
  os_unfair_lock_lock(&emptyLock);
  atomic_store(&emptyImageCount, 0);
  os_unfair_lock_unlock(&emptyLock);
  emptyRealScale(x, s, b);
}

static id emptyScalerHook(id x, SEL s, id d) {
  // the class is only known now
  id p = emptyRealScaler(x, s, d);
  if (!p) return p;
  static os_unfair_lock one = OS_UNFAIR_LOCK_INIT;
  os_unfair_lock_lock(&one);
  Class c = object_getClass(p);
  if (!emptyScaler) {
    const EmptyHook h[] = {{c, "encodeToCommandBuffer:", "v24@0:8@16", (IMP)emptyScaleHook, &emptyRealScale}};
    if (emptySwap(h, 1)) emptyScaler = c;
    else atomic_store(&emptyReady, -1);
  } else if (c != emptyScaler) {
    atomic_store(&emptyReady, -1);
    note("empty: another kind of upscaler, doing nothing from now on: %s\n", class_getName(c));
  }
  os_unfair_lock_unlock(&one);
  return p;
}

// ---- start ----
// is every way to write to an image noticed? Nothing of this is sent to the chip
static void emptyTest(void) {
  @autoreleasepool {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                 width:32
                                                                                height:32
                                                                             mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite |
              MTLTextureUsagePixelFormatView;
    id<MTLTexture> t = [[emptyGpu newTextureWithDescriptor:d] autorelease],
                   other = [[emptyGpu newTextureWithDescriptor:d] autorelease],
                   view = [[t newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Float] autorelease],
                   again = [[view newTextureViewWithPixelFormat:MTLPixelFormatRG32Uint] autorelease], sharp = nil;
    id<MTLBuffer> data = [[emptyGpu newBufferWithLength:16384 options:MTLResourceStorageModePrivate] autorelease],
                  unused = [[emptyGpu newBufferWithLength:16384 options:MTLResourceStorageModePrivate] autorelease];
    id<MTLCommandBuffer> b = [[[emptyGpu newCommandQueue] autorelease] commandBuffer];
    d.textureType = MTLTextureType2DMultisample;
    d.sampleCount = 4;
    d.usage = MTLTextureUsageRenderTarget;
    sharp = [[emptyGpu newTextureWithDescriptor:d] autorelease];
    if (!t || !other || !view || !again || !data || !unused || !b || !sharp) {
      atomic_store(&emptyReady, -1);
      return;
    }
    MTLSize z = MTLSizeMake(8, 8, 1);
    MTLOrigin o = MTLOriginMake(0, 0, 0);
    unsigned wrong = 0;
    id<MTLRenderCommandEncoder> r;
    id<MTLComputeCommandEncoder> k;
    id<MTLBlitCommandEncoder> l;
    MTLRenderPassDescriptor *p;
    d.textureType = MTLTextureType2D;
    d.sampleCount = 1;
    d.pixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    id<MTLTexture> deep = [[emptyGpu newTextureWithDescriptor:d] autorelease],
                   deep2 = [[emptyGpu newTextureWithDescriptor:d] autorelease];
    if (!deep || !deep2) {
      atomic_store(&emptyReady, -1);
      return;
    }
    // attached for its depth or its stencil values, copied from a buffer, twice from an image, and a clear: then
    // something else is known
    int tries = 0;
    for (int way = 0; way < 6; way++) {
      emptyPut(deep, emptyDeep(1, 255, 0), 0);
      p = [MTLRenderPassDescriptor renderPassDescriptor];
      p.colorAttachments[0].texture = other;
      p.colorAttachments[0].loadAction = MTLLoadActionLoad;
      BOOL two = way < 2;
      if (two) {
        if (way) {
          p.stencilAttachment.texture = deep;
          p.stencilAttachment.loadAction = MTLLoadActionLoad;
        } else {
          p.depthAttachment.texture = deep;
          p.depthAttachment.loadAction = MTLLoadActionLoad;
        }
        r = [b renderCommandEncoderWithDescriptor:p];
        [r endEncoding];
      } else if (way < 5) {
        l = [b blitCommandEncoder];
        if (way == 2)
          [l copyFromBuffer:data
                     sourceOffset:0
                sourceBytesPerRow:256
              sourceBytesPerImage:8192
                       sourceSize:MTLSizeMake(32, 32, 1)
                        toTexture:deep
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:o
                          options:MTLBlitOptionDepthFromDepthStencil];
        if (way == 3)
          [l copyFromTexture:deep2
                    sourceSlice:0
                    sourceLevel:0
                   sourceOrigin:o
                     sourceSize:MTLSizeMake(32, 32, 1)
                      toTexture:deep
               destinationSlice:0
               destinationLevel:0
              destinationOrigin:o];
        if (way == 4) [l copyFromTexture:deep2 toTexture:deep];
        [l endEncoding];
      } else {
        p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.depthAttachment.texture = p.stencilAttachment.texture = deep;
        p.depthAttachment.loadAction = p.stencilAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.clearDepth = 1;
        p.stencilAttachment.clearStencil = 5;
        p.depthAttachment.storeAction = p.stencilAttachment.storeAction = MTLStoreActionStore;
        r = [b renderCommandEncoderWithDescriptor:p];
        [r endEncoding];
      }
      // a clear on another thread at the same moment makes this one go unseen: once more
      BOOL good = emptyDrop(deep, NULL) == (way == 5 ? emptyDeep(2, 255, 5) : 0);
      if (!good && way == 5 && tries++ < 200) {
        usleep(1000);
        way--;
        continue;
      }
      if (!good) wrong |= 1u << (20 + way);
    }
    // the first 15 write to the image, the others do not
    for (int way = 0; way < 19; way++) {
      BOOL counts = way < 15;
      emptyPut(t, 7, 0);
      if (way < 4 || way == 15 || way == 16) {
        p = [MTLRenderPassDescriptor renderPassDescriptor];
        MTLRenderPassColorAttachmentDescriptor *a = p.colorAttachments[way == 2 ? 5 : 0];
        a.texture = way == 0 || way == 2 ? t : way == 1 ? again : way == 3 ? sharp : other;
        a.loadAction = MTLLoadActionLoad;
        a.storeAction = way == 3 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
        if (way == 3) a.resolveTexture = t;
        if (way == 2) {
          p.colorAttachments[0].texture = other;
          p.colorAttachments[0].loadAction = MTLLoadActionLoad;
        }
        r = [b renderCommandEncoderWithDescriptor:p];
        if (way == 16) [r useResource:t usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        [r endEncoding];
      } else if (way == 4) {
        p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = other;
        r = [b renderCommandEncoderWithDescriptor:p];
        [r useResource:view usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
        [r endEncoding];
      } else if (way < 9 || way == 17) {
        k = [b computeCommandEncoder];
        if (way == 5) [k useResource:t usage:MTLResourceUsageWrite];
        if (way == 6) [k useResource:again usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        if (way == 7) [k setTexture:view atIndex:0];
        if (way == 8) [k setTextures:&t withRange:NSMakeRange(0, 1)];
        if (way == 17) [k useResource:view usage:MTLResourceUsageRead];
        [k endEncoding];
      } else {
        l = [b blitCommandEncoder];
        if (way == 9)
          [l copyFromBuffer:data
                     sourceOffset:0
                sourceBytesPerRow:256
              sourceBytesPerImage:8192
                       sourceSize:z
                        toTexture:t
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:o];
        if (way == 10)
          [l copyFromBuffer:data
                     sourceOffset:0
                sourceBytesPerRow:256
              sourceBytesPerImage:8192
                       sourceSize:z
                        toTexture:view
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:o
                          options:MTLBlitOptionNone];
        if (way == 11)
          [l copyFromTexture:other
                    sourceSlice:0
                    sourceLevel:0
                   sourceOrigin:o
                     sourceSize:z
                      toTexture:t
               destinationSlice:0
               destinationLevel:0
              destinationOrigin:o];
        if (way == 12)
          [l copyFromTexture:other
                   sourceSlice:0
                   sourceLevel:0
                     toTexture:t
              destinationSlice:0
              destinationLevel:0
                    sliceCount:1
                    levelCount:1];
        if (way == 13) [l copyFromTexture:other toTexture:view];
        if (way == 14) {
          [l copyFromBuffer:data sourceOffset:0 toBuffer:unused destinationOffset:0 size:64];
          emptyDrop(t, NULL);
          if (!emptyRecent(unused)) emptyPut(t, 7, 0);
        }
        if (way == 18) [l copyFromTexture:t toTexture:other];
        [l endEncoding];
      }
      if ((emptyDrop(t, NULL) == 0) != counts) wrong |= 1u << way;
    }
    if (wrong) note("empty: not every way to write to an image is noticed on this macOS (%x), doing nothing\n", wrong);
    int none = 0;
    atomic_compare_exchange_strong(&emptyReady, &none, wrong ? -1 : 1);
    if (!wrong) note("empty: ready\n");
  }
}

static void emptyStart(void) { // when the library is loaded, next to the other parts of "graphics"
  // never on a thread of the game
  if (!isGame() || !featureOn("empty")) return;
  emptyOn = YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    @autoreleasepool {
      id<MTLDevice> d = MTLCreateSystemDefaultDevice();
      if (d) emptyWatch(d);
      [d release];
    }
  });
}

// at the first image DXMT makes. After swaps.h, corner.h and groups.h, before smooth.h: it has to know DXMT's own
// programs
static void emptyDevice(id<MTLDevice> d) {
  @autoreleasepool {
    if (!emptyOn || emptyGpu || ![d supportsFamily:MTLGPUFamilyApple7]) return;
    emptyGpu = [d retain];
    emptyWatch(d);
    MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:16
                                                                                height:16
                                                                             mipmapped:NO];
    x.storageMode = MTLStorageModePrivate;
    x.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [[d newTextureWithDescriptor:x] autorelease];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    // never sent to the chip, only asked for their classes
    id<MTLCommandBuffer> b = [[[d newCommandQueue] autorelease] commandBuffer];
    id c = [b computeCommandEncoder];
    [c endEncoding];
    id l = [b blitCommandEncoder];
    [l endEncoding];
    id r = t ? [b renderCommandEncoderWithDescriptor:p] : nil;
    [r endEncoding];
    Class dc = object_getClass(d), bc = object_getClass(b), cc = object_getClass(c), lc = object_getClass(l),
          rc = object_getClass(r);
#define EMPTY_Z "{?=QQQ}"
    const EmptyHook hooks[] = {
        {cc, "useResource:usage:", "v32@0:8@16Q24", (IMP)emptyUseCHook, &emptyRealUseC},
        {cc, "setTexture:atIndex:", "v32@0:8@16Q24", (IMP)emptyTexHook, &emptyRealTex},
        {cc, "setTextures:withRange:", "v40@0:8r^@16{_NSRange=QQ}24", (IMP)emptyTexsHook, &emptyRealTexs},
        {lc, "copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:", "v56@0:8@16Q24@32Q40Q48", (IMP)emptyBBHook,
         &emptyRealBB},
        {lc, "fillBuffer:range:value:", "v44@0:8@16{_NSRange=QQ}24C40", (IMP)emptyFillBHook, &emptyRealFillB},
        {lc,
         "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
         "v120@0:8@16Q24Q32Q40" EMPTY_Z "48@72Q80Q88" EMPTY_Z "96", (IMP)emptyBTHook, &emptyRealBT},
        {lc,
         "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:",
         "v128@0:8@16Q24Q32Q40" EMPTY_Z "48@72Q80Q88" EMPTY_Z "96Q120", (IMP)emptyBTOHook, &emptyRealBTO},
        {lc,
         "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
         "v136@0:8@16Q24Q32" EMPTY_Z "40" EMPTY_Z "64@88Q96Q104" EMPTY_Z "112", (IMP)emptyTTHook, &emptyRealTT},
        {lc,
         "copyFromTexture:sourceSlice:sourceLevel:toTexture:destinationSlice:destinationLevel:sliceCount:levelCount:",
         "v80@0:8@16Q24Q32@40Q48Q56Q64Q72", (IMP)emptyTTSHook, &emptyRealTTS},
        {lc, "copyFromTexture:toTexture:", "v32@0:8@16@24", (IMP)emptyToHook, &emptyRealTo},
        {rc, "setRenderPipelineState:", "v24@0:8@16", (IMP)emptySetHook, &emptyRealSet},
        {rc, "setFragmentBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)emptyBufferHook, &emptyRealBuffer},
        {rc, "setFragmentBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)emptyOffsetHook, &emptyRealOffset},
        {rc, "useResource:usage:stages:", "v40@0:8@16Q24Q32", (IMP)emptyUseHook, &emptyRealUse},
        {rc, "setDepthStencilState:", "v24@0:8@16", (IMP)emptyStateHook, &emptyRealState},
        {rc, "setStencilReferenceValue:", "v20@0:8I16", (IMP)emptyRefHook, &emptyRealRef},
        {rc, "setStencilFrontReferenceValue:backReferenceValue:", "v24@0:8I16I20", (IMP)emptyRefsHook, &emptyRealRefs},
        {rc, "setViewports:count:", "v32@0:8r^{?=dddddd}16Q24", (IMP)emptyViewsHook, &emptyRealViews},
        {rc, "setScissorRects:count:", "v32@0:8r^{?=QQQQ}16Q24", (IMP)emptyCutsHook, &emptyRealCuts},
        {rc, "setCullMode:", "v24@0:8Q16", (IMP)emptyCullHook, &emptyRealCull},
        {rc, "setFrontFacingWinding:", "v24@0:8Q16", (IMP)emptyWindingHook, &emptyRealWinding},
        {rc, "setTriangleFillMode:", "v24@0:8Q16", (IMP)emptyFillHook, &emptyRealFill},
        {rc, "setDepthBias:slopeScale:clamp:", "v28@0:8f16f20f24", (IMP)emptyBiasHook, &emptyRealBias},
        {rc, "endEncoding", "v16@0:8", (IMP)emptyEndHook, &emptyRealEnd},
        {rc, "drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:", "v56@0:8Q16Q24Q32Q40Q48",
         (IMP)emptyDrawHook, &emptyRealDraw},
        {rc, "drawPrimitives:indirectBuffer:indirectBufferOffset:", "v40@0:8Q16@24Q32", (IMP)emptyDrawTHook,
         &emptyRealDrawT},
        {rc,
         "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:",
         "v80@0:8Q16Q24Q32@40Q48Q56q64Q72", (IMP)emptyDrawIHook, &emptyRealDrawI},
        {rc, "drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:",
         "v64@0:8Q16Q24@32Q40@48Q56", (IMP)emptyDrawITHook, &emptyRealDrawIT},
        {rc, "drawMeshThreadgroups:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:",
         "v88@0:8" EMPTY_Z "16" EMPTY_Z "40" EMPTY_Z "64", (IMP)emptyMeshHook, &emptyRealMesh},
        {rc,
         "drawMeshThreadgroupsWithIndirectBuffer:indirectBufferOffset:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:",
         "v80@0:8@16Q24" EMPTY_Z "32" EMPTY_Z "56", (IMP)emptyMeshTHook, &emptyRealMeshT},
        // the last one: it starts everything
        {bc, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)emptyNewHook, &emptyRealNew},
        {dc, "newRenderPipelineStateWithDescriptor:options:reflection:error:", "@48@0:8@16Q24^@32^@40",
         (IMP)emptyPipeHook, &emptyRealPipe}};
    if (!c || !l || !r || !emptySwap(hooks, sizeof hooks / sizeof *hooks)) {
      atomic_store(&emptyReady, -1);
      return;
    }
    // DXMT brings the framework with it. Without the framework nobody can use it
    Class fx = objc_getClass("MTLFXTemporalScalerDescriptor");
    const EmptyHook scaler[] = {
        {fx, "newTemporalScalerWithDevice:", "@24@0:8@16", (IMP)emptyScalerHook, &emptyRealScaler}};
    if (fx && !emptySwap(scaler, 1)) {
      atomic_store(&emptyReady, -1);
      return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      @try {
        emptyTest();
      } @catch (NSException *x) { emptyOops(x); }
    });
  }
}
