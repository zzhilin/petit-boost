// Image compression.
//
// The graphics chip can keep images in memory with lossless compression. DXMT gives every "typeless" image the option
// "pixel format view", and that option switches the compression off. This file takes the option away again.
//
// Is that safe? The chip packs pixels by the channel layout of the view that writes them (measured bit by bit):
//   views with the same layout as the image are always right (RGBA8 with BGRA8, RG16, RGB10A2: every number type),
//   views with another layout read and write damaged pixels, no matter how they are used.
// Windows allows such a view in exactly one place: a game may write to a 32-bit image as if it held one plain number
// per pixel (an R32 view). So there are two groups:
//   1. Images that cannot get such a view. The option is removed and that is all.
//   2. 32-bit images the game can write to directly. They get compressed too, but with an exact way back:
//      - DXMT does not learn Metal's own number of such an image, but the number of a slot in a table of ours
//        (MTLTextureViewPool). The number stays the same for ever, what the slot shows can be changed.
//      - DXMT asks Metal for a view before anything can use it, at a moment when no drawing step is open and everything
//        older is already on its way (dxmt_command_queue.hpp, CommandChunk::encode). If that view has another layout,
//        we wait for the chip to finish, copy the image into a plain one, exactly as DXMT wanted it, and let all slots
//        show the plain one. Where DXMT passes the image itself, it is replaced on the way. From then on everything is
//        as if we had never touched it.
//      - Such a kind of image is remembered (also for the next start) and not compressed again.
//      R32 images (one number per pixel: the game's copy of the depth picture and its smaller levels) are the opposite
//      case. Windows allows only R32 looks at them, and those are always right. But the game may use atomic operations
//      on them, which damage a compressed image (measured, 24 of 24 cases), and nobody asks for a view before that. So
//      every shader is looked at on its way to the chip. The first one with such an operation makes all R32 images
//      plain, for good and before anything can use it, in the same way as above: see "atomic operations" below.
// Copies into a part of a compressed image need one more thing, see "copies into a part of an image" below.
// All other images with the "atomic" option stay as they are.
// Apple does not promise any of this, so a small test on the real chip checks it at every start, in the background when
// the library is loaded (50 to 200 ms). Until it has passed, and for ever if it finds one wrong pixel, all images stay
// exactly as DXMT makes them.
//
// Is it faster? Drawing, whole-image compute, blurs and upscaling were as fast or faster in all tests. But compression
// costs time where shaders read places far apart (more than about 50 pixels, different for each pixel) or write single
// scattered pixels. Whether a game does that cannot be known in advance, so group 2 is measured in the running game:
// see "is it faster in this game?" below.
//
// All this was measured on an M5 Max. On another chip compression_new.h finds out first what can be compressed there and
// tests it; before the M5 that is only group 1, without the images that shaders may write.
//
// Two harmless differences were found, both only rounding: the colour of a pass that only clears an sRGB or a 16-bit
// unorm or snorm image (one step), and small levels that Metal itself makes from big ones (one or two steps of 255;
// group 2 leaves such images out, group 1 has it like the older rule, for R32 images czSmaller() makes exact ones).
//
// Needs from petit_boost.m: note(), featureOn(), isGame(). Gives: compressionStart() and compressionDevice() to call,
// and for other parts:
//   czNow(image)          the image that holds the contents now. A part that keeps a pointer to one of DXMT's images
//   must ask each time. czOwner(image)        the other way round: DXMT's own object, for remembering an image.
//   czRoot(image): the same of the image a view belongs to. czListed(...)         which image has this number in the
//   lists that DXMT writes for the shaders? compressionMoves()    changes when images were replaced. A part that
//   recognises images from frame to frame can skip a frame then. compressionOwnQueue() tells that work on this command
//   queue never writes DXMT's images, so that nothing has to wait for it.
// Switches: featureOn("compression") for everything here, "compression-all" for group 2, "compression-r32" for R32
// images, "compression-trial" for the measuring.
#include <dlfcn.h>
#include <fcntl.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#pragma clang diagnostic push
// everything new in macOS 26 is only reached behind the check in compressionDevice()
#pragma clang diagnostic ignored "-Wunguarded-availability-new"

#define CZ_SLOTS 8192   // numbers for images and views that can be switched back
#define CZ_FLIGHT 128   // command buffers on their way; DXMT never has more than 34
#define CZ_KINDS 64     // remembered kinds that must stay uncompressed
#define CZ_KEEP_DAYS 14 // after that a kind gets a new chance (the game may have changed)
#ifndef CZ_R32_PIXELS
#define CZ_R32_PIXELS 1000000 // smaller R32 images stay plain: hardly anything to gain
#endif
#ifndef CZ_MANY
#define CZ_MANY 8 // that many surprises in one session: stop trying
#endif
#ifndef CZ_FIRST      // the trials in the running game:
#define CZ_FIRST 40.0 // seconds of heavy play before the first one
#define CZ_NEXT 90.0  // and between two
#define CZ_AGAIN 15.0 // and after one that was no use because the scene changed
// heavy = at least that many seconds of chip time per frame, and the chip is busy nearly all the time
#define CZ_HEAVY 0.005
#define CZ_BUSY 0.85
#endif
#define CZ_FRAMES 40  // frames in one window
#define CZ_WINDOWS 5  // compressed, plain, compressed, plain, compressed
#define CZ_TRIALS 3   // unclear results: so many trials (one for each start of the game) decide together
#define CZ_CLEAR 1.03 // a difference of 3 percent in both comparisons of one trial is clear at once
// For test builds only: CZ_FORGET compresses a kind again although it needed a way back, CZ_STRESS switches one image
// in 16 back for no reason, CZ_SHAKE moves many images to plain twins and back all the time.

typedef id (*CzNewTexture)(id, SEL, MTLTextureDescriptor *);
typedef id (*CzNewView)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange, MTLTextureSwizzleChannels);
typedef MTLResourceID (*CzNumber)(id, SEL);
typedef void (*CzCommit)(id, SEL);
typedef id (*CzGet)(id, SEL);
typedef void (*CzPresent)(id, SEL, id);
typedef void (*CzPresentAfter)(id, SEL, id, double);
static CzNewTexture czRealNewTexture;
static CzNewView czRealNewView;
static CzNumber czRealNumber;
static CzCommit czRealCommit;
static CzGet czRealBuffer;
static CzPresent czRealPresent;
static CzPresentAfter czRealPresentAfter;

static uintptr_t czLayerStart, czLayerEnd; // where DXMT's own code sits in memory
// czPool is an id<MTLTextureViewPool>
static id<MTLDevice> czDevice;
static id<MTLCommandQueue> czQueue;
static id czPool;
static _Atomic int czReady; // group 2 may be compressed
// group 1 may not be compressed: the test is still running, or it found wrong pixels, or copies cannot be guarded
static _Atomic int czHold;
// something needed for the trials is not as expected: only move an image when it must be moved
static _Atomic int czTrialsOff;
static _Atomic int czR32; // R32 images may be compressed: their part of the test has passed
// 1: a shader with atomic operations on images has arrived, all R32 images must become plain before the next step; 2:
// they are
static _Atomic int czAtomics;
static BOOL czKnown; // this is the DXMT whose inner workings group 2 was made for
// images count their owners like every object. Only then is a weak reference to one safe: the trials and the way back
// of the R32 images need that
static BOOL czOrdinary;
static pthread_mutex_t czGate = PTHREAD_RECURSIVE_MUTEX_INITIALIZER; // slots, lists, remembered kinds
// the slot that was free the longest is used first
static uint16_t czFree[CZ_SLOTS];
static uint32_t czFreeHead, czFreeCount;
static Class czBufferClass, czRenderClass, czComputeClass, czBlitClass;
static char czKey;

// Hands the call on so that a hook below ours still sees DXMT as the caller. Never use it for functions that take
// structures (MTLSize, NSRange): the compiler makes wrong code for those (seen in the picture tests).
#define CZ_PASS __attribute__((musttail)) return
// kept out of the hooks, so that those stay small and can see who called them
#define CZ_RARE __attribute__((noinline, cold))

static uint64_t czNanos(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static BOOL czFromDXMT(void *caller) { return (uintptr_t)caller >= czLayerStart && (uintptr_t)caller < czLayerEnd; }

// ---------- which images ----------

static int czBytes(MTLPixelFormat f) { // colour formats DXMT uses for typeless images, each checked bit by bit
  switch (f) {
  case MTLPixelFormatR8Uint: return 1;
  case MTLPixelFormatR16Uint:
  case MTLPixelFormatRG8Uint: return 2;
  case MTLPixelFormatRGBA8Unorm:
  case MTLPixelFormatBGRA8Unorm:
  case MTLPixelFormatRGB10A2Uint:
  case MTLPixelFormatRG16Uint:
  case MTLPixelFormatR32Uint: return 4;
  case MTLPixelFormatRGBA16Float:
  case MTLPixelFormatRG32Uint: return 8;
  case MTLPixelFormatRGBA32Uint: return 16;
  default: return 0; // anything else is left alone
  }
}

enum { CZ_R32 = 4, CZ_LAYOUTS = 5 }; // the layouts of group 2 are 1 to 4

static int czLayout(MTLPixelFormat f) { // formats with the same number can look at each other's compressed pixels
  switch (f) {
  case MTLPixelFormatRGBA8Unorm:
  case MTLPixelFormatRGBA8Unorm_sRGB:
  case MTLPixelFormatRGBA8Snorm:
  case MTLPixelFormatRGBA8Uint:
  case MTLPixelFormatRGBA8Sint:
  case MTLPixelFormatBGRA8Unorm:
  case MTLPixelFormatBGRA8Unorm_sRGB: return 1;
  case MTLPixelFormatRG16Unorm:
  case MTLPixelFormatRG16Snorm:
  case MTLPixelFormatRG16Uint:
  case MTLPixelFormatRG16Sint:
  case MTLPixelFormatRG16Float: return 2;
  case MTLPixelFormatRGB10A2Unorm:
  case MTLPixelFormatRGB10A2Uint: return 3;
  case MTLPixelFormatR32Uint:
  case MTLPixelFormatR32Sint:
  case MTLPixelFormatR32Float: return CZ_R32;
  default: return 0; // everything else: never on a compressed image of group 2
  }
}

typedef struct {
  uint32_t format, usage, w, h, mips, slices;
  long long when;
} CzKind;

static CzKind czUnsafe[CZ_KINDS];
static int czUnsafeCount;
static _Atomic int czSwitched;
static char czFile[1100];

static CzKind czKindOf(MTLTextureDescriptor *t) {
  return (CzKind){(uint32_t)t.pixelFormat,
                  (uint32_t)t.usage,
                  (uint32_t)t.width,
                  (uint32_t)t.height,
                  (uint32_t)t.mipmapLevelCount,
                  (uint32_t)t.arrayLength,
                  0};
}

static BOOL czIsUnsafe(const CzKind *k) {
#ifdef CZ_FORGET
  return NO;
#endif
  pthread_mutex_lock(&czGate);
  BOOL found = NO;
  for (int i = 0; i < czUnsafeCount && !found; i++) found = !memcmp(&czUnsafe[i], k, offsetof(CzKind, when));
  pthread_mutex_unlock(&czGate);
  return found;
}

// What the trials found, for each layout (1 RGBA8 and BGRA8, 2 RG16, 3 RGB10A2, 4 R32): seconds of chip time per frame,
// summed over the trials.
typedef struct {
  double packed, plain;
  int trials;
  long long when;
} CzSpeed; // trials = CZ_TRIALS: decided

// czSlower: this layout is faster uncompressed
static CzSpeed czSpeed[CZ_LAYOUTS];
static _Atomic int czSlower[CZ_LAYOUTS];
static const char *const czNames[CZ_LAYOUTS] = {"", "RGBA8", "RG16", "RGB10A2", "R32"};

// less than one percent is noise: then nothing changes
static BOOL czLoses(const CzSpeed *v) { return v->trials >= CZ_TRIALS && v->packed > v->plain * 1.01; }

static void czLoadFile(void) { // a missing or damaged file only means that things are found out once more
  FILE *f = fopen(czFile, "re");
  if (!f) return;
  char line[200];
  long long now = time(NULL);
  CzKind k;
  CzSpeed v;
  int l;
  while (fgets(line, sizeof line, f)) {
    if (czUnsafeCount < CZ_KINDS &&
        sscanf(line, "plain %u %u %u %u %u %u %lld", &k.format, &k.usage, &k.w, &k.h, &k.mips, &k.slices, &k.when) ==
            7 &&
        k.when <= now && now - k.when < CZ_KEEP_DAYS * 86400LL)
      czUnsafe[czUnsafeCount++] = k;
    if (sscanf(line, "speed %d %lf %lf %d %lld", &l, &v.packed, &v.plain, &v.trials, &v.when) == 5 && l > 0 &&
        l < CZ_LAYOUTS && v.packed > 0 && v.packed < 100 && v.plain > 0 && v.plain < 100 && v.trials > 0 &&
        v.trials <= CZ_TRIALS && v.when <= now && now - v.when < CZ_KEEP_DAYS * 86400LL) {
      czSpeed[l] = v;
      atomic_store(&czSlower[l], czLoses(&v));
      if (czLoses(&v)) note("compression: %s images stay plain, an earlier trial found that faster\n", czNames[l]);
    }
  }
  fclose(f);
}

CZ_RARE static void czSaveFile(void) {
  char text[CZ_KINDS * 100 + 700], part[1130];
  int n = snprintf(
      text, sizeof text,
      "What Petit Boost found out about the game's images. Safe to delete.\nplain: also used as plain numbers, stays uncompressed. speed: chip seconds per frame compressed and plain, trials.\n");
  pthread_mutex_lock(&czGate);
  for (int l = 1; l < CZ_LAYOUTS; l++)
    if (czSpeed[l].trials)
      n += snprintf(text + n, sizeof text - n, "speed %d %.6f %.6f %d %lld\n", l, czSpeed[l].packed, czSpeed[l].plain,
                    czSpeed[l].trials, czSpeed[l].when);
  for (int i = 0; i < czUnsafeCount && n < (int)sizeof text - 100; i++) {
    CzKind *u = &czUnsafe[i];
    n += snprintf(text + n, sizeof text - n, "plain %u %u %u %u %u %u %lld\n", u->format, u->usage, u->w, u->h, u->mips,
                  u->slices, u->when);
  }
  pthread_mutex_unlock(&czGate);
  if (!czFile[0]) return;
  snprintf(part, sizeof part, "%s.%d", czFile, getpid());
  int f = open(part, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
  if (f < 0) return;
  // the whole file or nothing
  BOOL ok = write(f, text, n) == n;
  close(f);
  if (!ok || rename(part, czFile)) unlink(part);
}

CZ_RARE static void czRemember(CzKind k) {
  pthread_mutex_lock(&czGate);
  k.when = time(NULL);
  if (!czIsUnsafe(&k)) {
    if (czUnsafeCount < CZ_KINDS) czUnsafe[czUnsafeCount++] = k;
    else czUnsafe[k.w % CZ_KINDS] = k;
  }
  pthread_mutex_unlock(&czGate);
  czSaveFile();
}

#include "compression_new.h"

// ---------- copies into a part of an image ----------
// The chip has a weak spot of its own (seen with macOS 26.7.3 on an M5 Max). After a copy into a part of a compressed
// image, the FIRST read shows a few wrong 8x8 blocks in about one of a thousand copies, if the right or the lower edge
// of that part is not at a multiple of 16 pixels. Later reads are right. Stock DXMT has this with ordinary images;
// without the lines below, this file would bring it to the typeless ones. The same copy cut at the last multiple of 16
// was right every time, and so are copies of a whole level.
// (27 Dec 2026: with the cuts about one of 300,000 copies of the test in compression_new.h was still wrong.)
// Nobody knows how other chips do here, so on a new chip nothing is copied into a part of a compressed image at all:
// see czAround().

typedef struct {
  Class *owner;
  const char *name, *types;
  IMP ours;
  void *real;
} CzHook;

#define CZ_SZ "{?=QQQ}"
#define CZ_BT \
  "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:", \
      "v120@0:8@16Q24Q32Q40" CZ_SZ "48@72Q80Q88" CZ_SZ "96"
#define CZ_BTO \
  "copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:", \
      "v128@0:8@16Q24Q32Q40" CZ_SZ "48@72Q80Q88" CZ_SZ "96Q120"
#define CZ_TT \
  "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:", \
      "v136@0:8@16Q24Q32" CZ_SZ "40" CZ_SZ "64@88Q96Q104" CZ_SZ "112"

// Keeps the way to the original first, then installs ours, so that no call can arrive in between without an original to
// go to.
static BOOL czHook(Class c, SEL s, const char *types, IMP ours, void *real, BOOL install) {
  Method m = class_getInstanceMethod(c, s);
  const char *t = m ? method_getTypeEncoding(m) : NULL;
  if (!t || (types && strcmp(t, types))) {
    note("compression: %s is not as expected on this macOS (%s)\n", sel_getName(s), t ? t : "missing");
    return NO;
  }
  if (!install) return YES;
  IMP was = method_getImplementation(m);
  *(IMP *)real = was;
  atomic_thread_fence(memory_order_seq_cst);
  // another part may hook the same call at this very moment (we are on a background thread): never drop its hook
  if (!class_addMethod(c, s, ours, t)) {
    IMP before = method_setImplementation(class_getInstanceMethod(c, s), ours);
    if (before != was) *(IMP *)real = before;
  }
  return YES;
}

typedef struct {
  NSUInteger x, y, w, h;
} CzPart; // measured from the corner of the copied rectangle

// how many pieces; 0 = leave the copy as it is
static int czCut(id<MTLTexture> t, NSUInteger level, MTLSize z, MTLOrigin g, CzPart part[4]) {
  NSUInteger x = (g.x + z.width) & 15, y = (g.y + z.height) & 15;
  if (!(x | y) || z.depth != 1) return 0;
  MTLTextureUsage u = t.usage;
  int bytes = czBytes(t.pixelFormat); // larger pixels are not affected
  if (!bytes || bytes > 4 || !(u & (MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite)) ||
      (u & (MTLTextureUsagePixelFormatView | MTLTextureUsageShaderAtomic)))
    return 0;
  if (!g.x && !g.y && z.width >= MAX(t.width >> level, 1ul) && z.height >= MAX(t.height >> level, 1ul)) return 0;
  NSUInteger w[2] = {z.width, 0}, h[2] = {z.height, 0};
  int n = 0;
  if (x && x < z.width) {
    w[0] = z.width - x;
    w[1] = x;
  }
  if (y && y < z.height) {
    h[0] = z.height - y;
    h[1] = y;
  }
  for (int i = 0; i < 2; i++)
    for (int j = 0; j < 2; j++)
      if (w[j] && h[i]) part[n++] = (CzPart){j ? w[0] : 0, i ? h[0] : 0, w[j], h[i]};
  return n > 1 ? n : 0;
}

static void (*czWholeBT)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger,
                         MTLOrigin);

static void czCutBT(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                    NSUInteger l, MTLOrigin g) {
  id<MTLTexture> around = czAround(e, t, sl, l, z);
  if (around) {
    czWholeBT(e, s, b, o, r, m, z, around, 0, 0, g);
    czLevel(e, t, sl, l, YES);
    return;
  }
  CzPart p[4];
  int n = czCut(t, l, z, g, p);
  if (!n) {
    czWholeBT(e, s, b, o, r, m, z, t, sl, l, g);
    return;
  }
  for (int i = 0; i < n; i++)
    czWholeBT(e, s, b, o + p[i].y * r + p[i].x * (NSUInteger)czBytes([(id<MTLTexture>)t pixelFormat]), r, m,
              MTLSizeMake(p[i].w, p[i].h, 1), t, sl, l, MTLOriginMake(g.x + p[i].x, g.y + p[i].y, g.z));
}

static void (*czWholeBTO)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger,
                          MTLOrigin, NSUInteger);

static void czCutBTO(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                     NSUInteger l, MTLOrigin g, NSUInteger x) {
  id<MTLTexture> around = czAround(e, t, sl, l, z);
  if (around) {
    czWholeBTO(e, s, b, o, r, m, z, around, 0, 0, g, x);
    czLevel(e, t, sl, l, YES);
    return;
  }
  CzPart p[4];
  int n = czCut(t, l, z, g, p);
  if (!n) {
    czWholeBTO(e, s, b, o, r, m, z, t, sl, l, g, x);
    return;
  }
  for (int i = 0; i < n; i++)
    czWholeBTO(e, s, b, o + p[i].y * r + p[i].x * (NSUInteger)czBytes([(id<MTLTexture>)t pixelFormat]), r, m,
               MTLSizeMake(p[i].w, p[i].h, 1), t, sl, l, MTLOriginMake(g.x + p[i].x, g.y + p[i].y, g.z), x);
}

static void czCutTT(id e, SEL s, id t, NSUInteger sl, NSUInteger l, MTLOrigin g, MTLSize z, id u, NSUInteger sl2,
                    NSUInteger l2, MTLOrigin g2) {
  id<MTLTexture> around = czAround(e, u, sl2, l2, z);
  if (around) {
    czWholeTT(e, s, t, sl, l, g, z, around, 0, 0, g2);
    czLevel(e, u, sl2, l2, YES);
    return;
  }
  CzPart p[4];
  int n = czCut(u, l2, z, g2, p);
  if (!n) {
    czWholeTT(e, s, t, sl, l, g, z, u, sl2, l2, g2);
    return;
  }
  for (int i = 0; i < n; i++)
    czWholeTT(e, s, t, sl, l, MTLOriginMake(g.x + p[i].x, g.y + p[i].y, g.z), MTLSizeMake(p[i].w, p[i].h, 1), u, sl2,
              l2, MTLOriginMake(g2.x + p[i].x, g2.y + p[i].y, g2.z));
}

static const CzHook czCuts[] = {{&czBlitClass, CZ_BT, (IMP)czCutBT, &czWholeBT},
                                {&czBlitClass, CZ_BTO, (IMP)czCutBTO, &czWholeBTO},
                                {&czBlitClass, CZ_TT, (IMP)czCutTT, &czWholeTT}};

// in the background, before the first image is compressed. NO = then nothing may be compressed
static BOOL czGuardCopies(void) {
  @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLBlitCommandEncoder> e = [[queue commandBuffer] blitCommandEncoder];
    [e endEncoding];
    czBlitClass = object_getClass(e);
    BOOL ok = e != nil;
    [queue release];
    [device release];
    for (int install = 0; install < 2; install++)
      for (size_t i = 0; ok && i < sizeof czCuts / sizeof *czCuts; i++)
        ok = czHook(czBlitClass, sel_registerName(czCuts[i].name), czCuts[i].types, czCuts[i].ours, czCuts[i].real,
                    install);
    if (!ok) note("compression: copies are not as expected, all images stay as they are\n");
    return ok;
  }
}

// ---------- slots ----------

typedef struct {
  MTLPixelFormat format;
  MTLTextureType type;
  NSRange levels, slices;
  MTLTextureSwizzleChannels swizzle;
} CzView;

// One for each compressed image of group 2 and one for each of its views. It hangs on the Metal object and disappears
// with it.
@interface PetitCompressionSlot : NSObject {
@public
  PetitCompressionSlot *root, *next, *prev; // the image comes first (its own root), then its views
  PetitCompressionSlot *later, *earlier;    // images only: the list of all of them
  // not retained, the owner holds us; weak turns nil when the owner is on its way out
  id<MTLTexture> owner;
  id weak;
  id<MTLTexture> plain; // the plain image or view that can take the owner's place (retained)
  _Atomic(void *) twin; // the same while it does take that place, else nil
  _Atomic int forever;  // it will never be compressed again
  uint64_t born;        // czBuffers when it was made
  MTLResourceID number;
  uint32_t index;
  CzView view; // of a view: how it was made
  CzKind kind; // of an image
}
@end
// the list of all images | who has which slot, and the number of the first one
static PetitCompressionSlot *czImages, *czAt[CZ_SLOTS];
static uint64_t czFirstNumber;
static _Atomic uint64_t czBuffers; // command buffers DXMT has started so far
static _Atomic long czTwins;       // so many slots show a plain twin right now
static char czTwinKey;             // on a plain twin: DXMT's own object, whose place it takes (not retained)

static void czNameTwin(id twin, id owner) {
  if (twin) objc_setAssociatedObject(twin, &czTwinKey, owner, OBJC_ASSOCIATION_ASSIGN);
}

@implementation PetitCompressionSlot

- (void)dealloc {
  pthread_mutex_lock(&czGate);
  if (prev) prev->next = next;
  if (next) next->prev = prev;
  if (earlier) earlier->later = later;
  else if (czImages == self) czImages = later;
  if (later) later->earlier = earlier;
  if (atomic_load(&twin)) atomic_fetch_sub(&czTwins, 1);
  // DXMT lets go of an image only when the chip is done with it
  if (number._impl) {
    czAt[index] = nil;
    czFree[(czFreeHead + czFreeCount++) % CZ_SLOTS] = index;
  }
  pthread_mutex_unlock(&czGate);
  // another part may still hold the twin
  objc_storeWeak(&weak, nil);
  czNameTwin(plain, nil);
  [plain release];
  if (root != self) [root release];
  [super dealloc];
}

@end
typedef PetitCompressionSlot CzSlot;

static CzSlot *czSlotOf(id object) { return object ? objc_getAssociatedObject(object, &czKey) : nil; }

// lets one slot show the plain image or view, or the compressed one again; inside czGate
static BOOL czShow(CzSlot *s, BOOL plain) {
  CzView *w = &s->view;
  id<MTLTexture> t = nil;
  if (plain && !s->plain && s != s->root) {
    s->plain =
        czRealNewView(s->root->plain, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:),
                      w->format, w->type, w->levels, w->slices, w->swizzle);
    czNameTwin(s->plain, s->owner);
  }
  // on its way out: nobody will use it again
  if (plain) t = s->plain;
  else if (!(t = objc_loadWeak(&s->weak))) return YES;
  if (!t) return NO;
  [(id<MTLTextureViewPool>)czPool setTextureView:t atIndex:s->index];
  void *was = atomic_exchange(&s->twin, plain ? (void *)t : NULL);
  atomic_fetch_add(&czTwins, plain - (was != NULL));
  return YES;
}

static CzSlot *czAttach(id<MTLTexture> t, CzSlot *root, CzView view, CzKind kind) { // nil when all slots are taken
  CzSlot *s = [[CzSlot alloc] init];
  if (!s) return nil;
  pthread_mutex_lock(&czGate);
  BOOL ok = czFreeCount > 0;
  if (ok) {
    s->index = czFree[czFreeHead];
    czFreeHead = (czFreeHead + 1) % CZ_SLOTS;
    czFreeCount--;
    s->number = [(id<MTLTextureViewPool>)czPool setTextureView:t atIndex:s->index];
    czAt[s->index] = s;
    ok = s->number._impl == czFirstNumber + s->index;
  }
  s->owner = t;
  objc_storeWeak(&s->weak, t);
  s->root = root ? [root retain] : s;
  s->view = view;
  s->kind = kind;
  s->born = atomic_load(&czBuffers);
  if (ok && root) {
    s->next = root->next;
    s->prev = root;
    if (s->next) s->next->prev = s;
    root->next = s;
    if (atomic_load(&root->twin)) ok = czShow(s, YES);
  }
  if (ok && !root) {
    s->later = czImages;
    if (czImages) czImages->earlier = s;
    czImages = s;
  }
  pthread_mutex_unlock(&czGate);
  if (ok) objc_setAssociatedObject(t, &czKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [s release];
  return ok ? s : nil;
}

// ---------- the way back ----------

static pthread_mutex_t czFlightLock = PTHREAD_MUTEX_INITIALIZER;
// in the order in which they were handed over
static id<MTLCommandBuffer> czFlight[CZ_FLIGHT];
static int czFlying;
static BOOL czLost;
// seconds the chip has worked: part 0 = normal play, then one for each window of a trial
static uint8_t czFlightPart[CZ_FLIGHT];
static double czWork[CZ_WINDOWS + 1], czWorkedUntil;
static int czPart;
static _Atomic(void *) czOwnQueues[8];
static _Atomic int czOwnCount;

// For the other parts of Petit Boost: work on this queue never writes to DXMT's images, so a switch need not wait for
// it.
__attribute__((unused)) static void compressionOwnQueue(id<MTLCommandQueue> q) {
  int i = atomic_fetch_add(&czOwnCount, 1);
  if (i < 8) atomic_store(&czOwnQueues[i], (void *)[q retain]); // kept, or a later queue could get its address
}

// remembers what is on its way to the chip, so that a switch can wait for it, and adds up how long the chip worked
static void czKeep(id<MTLCommandBuffer> cb) {
  @autoreleasepool {
    if (cb) {
      void *queue = (void *)cb.commandQueue;
      for (int i = 0; i < 8; i++)
        if (queue && atomic_load_explicit(&czOwnQueues[i], memory_order_relaxed) == queue) return;
    }
    id done[CZ_FLIGHT];
    int n = 0, left = 0;
    [cb retain];
    pthread_mutex_lock(&czFlightLock);
    for (int i = 0; i < czFlying; i++) {
      id<MTLCommandBuffer> c = czFlight[i];
      int part = czFlightPart[i];
      if (c.status < MTLCommandBufferStatusCompleted) {
        czFlightPart[left] = part;
        czFlight[left++] = c;
        continue;
      }
      double a = c.GPUStartTime, z = c.GPUEndTime;
      if (a < czWorkedUntil) a = czWorkedUntil;
      if (z > a && a > 0) {
        czWork[part] += z - a;
        czWorkedUntil = z;
      }
      done[n++] = c;
    }
    czFlying = left;
    BOOL room = czFlying < CZ_FLIGHT;
    if (cb && room) {
      czFlightPart[czFlying] = czPart;
      czFlight[czFlying++] = cb;
    } else if (cb) czLost = YES;
    pthread_mutex_unlock(&czFlightLock);
    if (!room) [cb release];
    for (int i = 0; i < n; i++) [done[i] release];
  }
}

// what is handed over from now on counts there
static void czSetPart(int part) {
  pthread_mutex_lock(&czFlightLock);
  czPart = part;
  if (part) czWork[part] = 0;
  pthread_mutex_unlock(&czFlightLock);
}

static double czWorkOf(int part) { // -1 while some of it is still on its way
  czKeep(nil);
  pthread_mutex_lock(&czFlightLock);
  double work = czWork[part];
  for (int i = 0; part && i < czFlying; i++)
    if (czFlightPart[i] == part) work = -1;
  pthread_mutex_unlock(&czFlightLock);
  return work;
}

// Nothing may be moved while a thread of DXMT writes commands: it may have named an image already. DXMT has two such
// threads for each device, one for the game's work and one that fills new images. A thread is inside from the first
// step it opens in a command buffer until it has handed the buffer over. (Only with R32 images, whose way back can
// start on either of them; see czSteps.)
static pthread_mutex_t czDoor = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t czDoorMoves = PTHREAD_COND_INITIALIZER;
static int czInside;
static BOOL czClosed;
// the last command buffer that DXMT has started on this thread, while no step is open in it yet | the one this thread
// is inside for (both only compared)
static _Thread_local id czFresh, czCounted;

static void czEnter(id b) {
  pthread_mutex_lock(&czDoor);
  while (czClosed) pthread_cond_wait(&czDoorMoves, &czDoor);
  czInside++;
  pthread_mutex_unlock(&czDoor);
  czCounted = b;
}

static void czLeave(void) {
  czCounted = nil;
  pthread_mutex_lock(&czDoor);
  czInside--;
  pthread_cond_broadcast(&czDoorMoves);
  pthread_mutex_unlock(&czDoor);
}

// nobody comes in any more, and all others have left. NO: after three seconds somebody was still inside
static BOOL czClose(void) {
  struct timespec end;
  clock_gettime(CLOCK_REALTIME, &end);
  end.tv_sec += 3;
  int me = czCounted != nil, late = 0;
  pthread_mutex_lock(&czDoor);
  while (czClosed) pthread_cond_wait(&czDoorMoves, &czDoor);
  czClosed = YES;
  while (czInside > me && !late) late = pthread_cond_timedwait(&czDoorMoves, &czDoor, &end);
  pthread_mutex_unlock(&czDoor);
  return !late;
}

static void czOpen(void) {
  pthread_mutex_lock(&czDoor);
  czClosed = NO;
  pthread_cond_broadcast(&czDoorMoves);
  pthread_mutex_unlock(&czDoor);
}

static void czCommitHook(id cb, SEL s) {
  czKeep(cb);
  CZ_PASS czRealCommit(cb, s);
}

// for everything handed over so far, at most three seconds (a frame takes a hundredth of that)
static BOOL czWaitForChip(void) {
  id<MTLCommandBuffer> wait[CZ_FLIGHT];
  pthread_mutex_lock(&czFlightLock);
  int n = czFlying;
  BOOL ok = !czLost;
  for (int i = 0; i < n; i++) wait[i] = [czFlight[i] retain];
  pthread_mutex_unlock(&czFlightLock);
  uint64_t end = czNanos() + 3000000000ULL;
  for (int i = 0; i < n; i++) {
    while (wait[i].status < MTLCommandBufferStatusCompleted && czNanos() < end) usleep(100);
    ok &= wait[i].status >= MTLCommandBufferStatusCompleted;
    [wait[i] release];
  }
  return ok;
}

// After a switch DXMT still holds the old image object. These put the plain one in its place wherever DXMT passes the
// object itself. They are installed at the first switch or trial only: a later session without surprises never runs
// them.
static id czNow(id t) {
  if (!atomic_load_explicit(&czTwins, memory_order_acquire)) return t;
  CzSlot *s = czSlotOf(t);
  id n = s ? (id)atomic_load_explicit(&s->twin, memory_order_acquire) : nil;
  return n ? n : t;
}

// The other way round: a call that has come past these replacements names the plain twin. This gives DXMT's own object,
// which stays the same whichever of the two holds the contents. Only this one is good for remembering an image; czNow()
// tells what to hand to Metal.
__attribute__((unused)) static id czOwner(id t) {
  if (!t || !atomic_load_explicit(&czTwins, memory_order_acquire)) return t;
  id o = objc_getAssociatedObject(t, &czTwinKey);
  return o ? o : t;
}

// the image whose memory a view shows
__attribute__((unused)) static id czRoot(id t) {
  t = czOwner(t);
  for (id p; (p = [(id<MTLTexture>)t parentTexture]);) t = czOwner(p);
  return t;
}

// Which of these images has this number in the lists that DXMT writes for the shaders? DXMT names every image a step
// uses. Again its own object.
__attribute__((unused)) static id<MTLTexture> czListed(id const *use, unsigned n, uint64_t number) {
  if (!number) return nil;
  uint64_t at = number - czFirstNumber;
  // one of our slots
  if (czFirstNumber && at < CZ_SLOTS) {
    pthread_mutex_lock(&czGate);
    id t = czAt[at] ? czAt[at]->owner : nil;
    pthread_mutex_unlock(&czGate);
    for (unsigned i = 0; t && i < n; i++)
      if (use[i] == t || czOwner(use[i]) == t) return t;
    return nil;
  }
  for (unsigned i = 0; i < n; i++)
    if ([use[i] respondsToSelector:@selector(parentTexture)] && [(id<MTLTexture>)use[i] gpuResourceID]._impl == number)
      return czOwner(use[i]);
  return nil;
}

static void czTurn(MTLRenderPassDescriptor *d) { // the images a drawing step writes
  for (int i = 0; i < 8; i++) {
    MTLRenderPassColorAttachmentDescriptor *a = d.colorAttachments[i];
    id t = a.texture, n = czNow(t);
    if (n != t) a.texture = n;
    t = a.resolveTexture;
    n = czNow(t);
    if (n != t) a.resolveTexture = n;
  }
}

static id (*czRealRender)(id, SEL, MTLRenderPassDescriptor *);

static id czRender(id cb, SEL s, MTLRenderPassDescriptor *d) {
  czTurn(d);
  CZ_PASS czRealRender(cb, s, d);
}

static void (*czRealFragment)(id, SEL, id, NSUInteger);

static void czFragment(id e, SEL s, id t, NSUInteger i) { CZ_PASS czRealFragment(e, s, czNow(t), i); }

static void (*czRealCompute)(id, SEL, id, NSUInteger);

static void czCompute(id e, SEL s, id t, NSUInteger i) { CZ_PASS czRealCompute(e, s, czNow(t), i); }

static void (*czRealUseR)(id, SEL, id, NSUInteger, NSUInteger);

static void czUseR(id e, SEL s, id r, NSUInteger u, NSUInteger g) { CZ_PASS czRealUseR(e, s, czNow(r), u, g); }

static void (*czRealUseC)(id, SEL, id, NSUInteger);

static void czUseC(id e, SEL s, id r, NSUInteger u) { CZ_PASS czRealUseC(e, s, czNow(r), u); }

static void (*czRealBT)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger,
                        MTLOrigin);

static void czBT(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                 NSUInteger l, MTLOrigin g) {
  czRealBT(e, s, b, o, r, m, z, czNow(t), sl, l, g);
}

static void (*czRealBTO)(id, SEL, id, NSUInteger, NSUInteger, NSUInteger, MTLSize, id, NSUInteger, NSUInteger,
                         MTLOrigin, NSUInteger);

static void czBTO(id e, SEL s, id b, NSUInteger o, NSUInteger r, NSUInteger m, MTLSize z, id t, NSUInteger sl,
                  NSUInteger l, MTLOrigin g, NSUInteger x) {
  czRealBTO(e, s, b, o, r, m, z, czNow(t), sl, l, g, x);
}

static void (*czRealTB)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                        NSUInteger);

static void czTB(id e, SEL s, id t, NSUInteger sl, NSUInteger l, MTLOrigin g, MTLSize z, id b, NSUInteger o,
                 NSUInteger r, NSUInteger m) {
  czRealTB(e, s, czNow(t), sl, l, g, z, b, o, r, m);
}

static void (*czRealTBO)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                         NSUInteger, NSUInteger);

static void czTBO(id e, SEL s, id t, NSUInteger sl, NSUInteger l, MTLOrigin g, MTLSize z, id b, NSUInteger o,
                  NSUInteger r, NSUInteger m, NSUInteger x) {
  czRealTBO(e, s, czNow(t), sl, l, g, z, b, o, r, m, x);
}

static void (*czRealTT)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger, MTLOrigin);

static void czTT(id e, SEL s, id t, NSUInteger sl, NSUInteger l, MTLOrigin g, MTLSize z, id u, NSUInteger sl2,
                 NSUInteger l2, MTLOrigin g2) {
  czRealTT(e, s, czNow(t), sl, l, g, z, czNow(u), sl2, l2, g2);
}

static void (*czRealCopy)(id, SEL, id, id);

static void czCopy(id e, SEL s, id t, id u) { CZ_PASS czRealCopy(e, s, czNow(t), czNow(u)); }

static void (*czRealMips)(id, SEL, id);

static void czMips(id e, SEL s, id t) { CZ_PASS czRealMips(e, s, czNow(t)); }

// every call of DXMT 0.81 that takes an image, with the argument types this macOS must have
static const CzHook czHooks[] = {
    {&czBufferClass, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)czRender, &czRealRender},
    {&czRenderClass, "setFragmentTexture:atIndex:", "v32@0:8@16Q24", (IMP)czFragment, &czRealFragment},
    {&czRenderClass, "useResource:usage:stages:", "v40@0:8@16Q24Q32", (IMP)czUseR, &czRealUseR},
    {&czComputeClass, "setTexture:atIndex:", "v32@0:8@16Q24", (IMP)czCompute, &czRealCompute},
    {&czComputeClass, "useResource:usage:", "v32@0:8@16Q24", (IMP)czUseC, &czRealUseC},
    {&czBlitClass, CZ_BT, (IMP)czBT, &czRealBT},
    {&czBlitClass, CZ_BTO, (IMP)czBTO, &czRealBTO},
    {&czBlitClass,
     "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:",
     "v120@0:8@16Q24Q32" CZ_SZ "40" CZ_SZ "64@88Q96Q104Q112", (IMP)czTB, &czRealTB},
    {&czBlitClass,
     "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:options:",
     "v128@0:8@16Q24Q32" CZ_SZ "40" CZ_SZ "64@88Q96Q104Q112Q120", (IMP)czTBO, &czRealTBO},
    {&czBlitClass, CZ_TT, (IMP)czTT, &czRealTT},
    {&czBlitClass, "copyFromTexture:toTexture:", "v32@0:8@16@24", (IMP)czCopy, &czRealCopy},
    {&czBlitClass, "generateMipmapsForTexture:", "v24@0:8@16", (IMP)czMips, &czRealMips},
};

static void czInstallRedirects(void) {
  for (size_t i = 0; i < sizeof czHooks / sizeof *czHooks; i++)
    czHook(*czHooks[i].owner, sel_registerName(czHooks[i].name), czHooks[i].types, czHooks[i].ours, czHooks[i].real,
           YES);
  // Apple's MetalFX scalers take images as properties. DXMT can use them; look only in that library, asking for all
  // classes takes 100 ms.
  static const char *names[] = {
      "setColorTexture:", "setOutputTexture:", "setDepthTexture:", "setMotionTexture:", "setExposureTexture:"};
  const char *fx = NULL;
  for (uint32_t i = 0; i < _dyld_image_count() && !fx; i++) {
    const char *p = _dyld_get_image_name(i);
    if (p && strstr(p, "/MetalFX.framework/")) fx = p;
  }
  unsigned n = 0;
  const char **all = fx ? objc_copyClassNamesForImage(fx, &n) : NULL;
  for (unsigned i = 0; all && i < n; i++) {
    unsigned k = 0;
    Method *m = class_copyMethodList(objc_getClass(all[i]), &k);
    for (unsigned j = 0; m && j < k; j++)
      for (int q = 0; q < 5; q++)
        if (!strcmp(sel_getName(method_getName(m[j])), names[q]) &&
            !strcmp(method_getTypeEncoding(m[j]) ?: "", "v24@0:8@16")) {
          SEL name = method_getName(m[j]);
          void (*real)(id, SEL, id) = (void *)method_getImplementation(m[j]);
          method_setImplementation(m[j], imp_implementationWithBlock(^(id o, id t) { real(o, name, czNow(t)); }));
        }
    free(m);
  }
  free(all);
}

static id<MTLTexture> czNewPlain(CzSlot *root) { // an image exactly as DXMT wanted it
  id<MTLTexture> old = root->owner;
  MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
  d.textureType = old.textureType;
  d.pixelFormat = old.pixelFormat;
  d.width = old.width;
  d.height = old.height;
  d.mipmapLevelCount = old.mipmapLevelCount;
  d.arrayLength = old.arrayLength;
  d.storageMode = MTLStorageModePrivate;
  d.hazardTrackingMode = old.hazardTrackingMode;
  d.usage = root->kind.usage;
  id<MTLTexture> t = [czDevice newTextureWithDescriptor:d];
  [d release];
  czNameTwin(t, old);
  return t;
}

static pthread_mutex_t czMoving = PTHREAD_MUTEX_INITIALIZER; // one move at a time
// When the game quits, Wine ends its other threads with SIGQUIT, wherever they happen to be. In the middle of a move
// that went wrong: of the test runs that quit right then, 15 of 61 lost their exit code. So the signal waits until the
// move is done.
static _Thread_local sigset_t czSignals;

static void czBegin(void) {
  sigset_t q;
  sigemptyset(&q);
  sigaddset(&q, SIGQUIT);
  pthread_sigmask(SIG_BLOCK, &q, &czSignals);
  pthread_mutex_lock(&czMoving);
}

static void czEnd(void) {
  pthread_mutex_unlock(&czMoving);
  pthread_sigmask(SIG_SETMASK, &czSignals, NULL);
}

// Moves the contents of images into their plain twins and lets all slots show those, or back. Only on a thread that
// writes DXMT's commands, while it has no step open and everything it has written is handed over. The caller holds the
// images. If the chip does not finish in time, nothing is moved, unless it must be. Returns CZ_MOVED, or with CZ_LATE
// and CZ_FAILED what went wrong.
enum { CZ_MOVED = 1, CZ_LATE = 2, CZ_FAILED = 4 };

static _Atomic unsigned czMoves;
// this thread is copying images between twins right now: for the other parts nothing is written then, the contents stay
// as they are
static _Thread_local BOOL czCopying;
// the first copy into the memory of a new twin, made ahead for a trial (guarded by czMoving, like every move)
static id<MTLCommandBuffer> czTouch;

static int czMove(CzSlot **list, int n, BOOL plain, BOOL must) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, czInstallRedirects);
  id fresh = czFresh;
  czFresh = nil; // our own steps in here are not the ones that czSteps waits for
  int result = CZ_MOVED;
  if (!czClose() || !czWaitForChip()) {
    if (!must) {
      czOpen();
      czFresh = fresh;
      return CZ_LATE;
    }
    result |= CZ_LATE;
  }
  [czTouch waitUntilCompleted]; // it holds older contents and may not come after this one
  id<MTLCommandBuffer> cb = [czQueue commandBuffer];
  id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
  // not through our own redirect
  czCopying = YES;
  for (int i = 0; i < n; i++)
    czRealCopy(e, @selector(copyFromTexture:toTexture:), plain ? list[i]->owner : list[i]->plain,
               plain ? list[i]->plain : list[i]->owner);
  czCopying = NO;
  [e endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status != MTLCommandBufferStatusCompleted) result |= CZ_FAILED;
  pthread_mutex_lock(&czGate);
  for (int i = 0; i < n; i++)
    for (CzSlot *s = list[i]; s; s = s->next)
      if (!czShow(s, plain)) result |= CZ_FAILED;
  pthread_mutex_unlock(&czGate);
  atomic_fetch_add(&czMoves, 1);
  czOpen();
  czFresh = fresh;
  return result;
}

// For other parts that remember images from frame to frame: when this number changes, some images were just replaced by
// twins or back.
__attribute__((unused)) static unsigned compressionMoves(void) { return atomic_load(&czMoves); }

// Called on the thread that writes DXMT's commands, before it opens the first step of its current work.
CZ_RARE static void czSwitchBack(CzSlot *root, MTLPixelFormat asked) {
  @autoreleasepool {
    czBegin();
    if (atomic_load(&root->forever)) {
      czEnd();
      return;
    }
    uint64_t start = czNanos();
    if (!root->plain) root->plain = czNewPlain(root);
    if (!root->plain) {
      czEnd();
      note("compression: no memory for a plain image, this one may show wrong pixels\n");
      return;
    }
    // during a trial it may be plain already
    int result = atomic_load(&root->twin) ? CZ_MOVED : czMove(&root, 1, YES, YES);
    atomic_store(&root->forever, 1);
    czEnd();
    int n = atomic_fetch_add(&czSwitched, 1) + 1;
    CzKind k = root->kind;
    czRemember(k);
    note("compression: %ux%u format %u is also used as format %lu, now uncompressed (%.1f ms, switch %d)%s%s\n", k.w,
         k.h, k.format, (unsigned long)asked, (czNanos() - start) / 1e6, n,
         result & CZ_LATE ? ", NOT everything was finished in time" : "", result & CZ_FAILED ? ", COPY FAILED" : "");
  }
}

// ---------- is it faster in this game? ----------
// Compression helps most work and slows down some (see the top), so the running game decides, not a guess. When the
// chip has been the bottleneck for a while, the images of one layout are compressed for 40 frames, plain for 40 frames
// and so on, and the chip's time per frame is compared. Each change makes one frame some milliseconds late. There is
// one trial for each layout and start of the game, until the answer is clear. The answer is logged and remembered.
// Contents are copied exactly each time, so nothing of this can be seen in the pictures.

static _Atomic uint64_t czFrames; // pictures DXMT has presented
static _Atomic(void *) czWriter;  // DXMT's thread that writes its commands

enum { CZ_SET = 256 };

typedef struct {
  CzSlot *slot[CZ_SET];
  int count;
  long pixels;
} CzSet;

static struct { // everything about the running trial; guarded by czMoving
  // layout 0 = none is running; window -1 = the twins are being made, 5 = the chip is finishing the last one
  int layout, window, tries, images;
  // layouts that had their trial since the start; seconds of heavy play so far
  BOOL had[CZ_LAYOUTS];
  double heavy;
  uint64_t frames, since, count[CZ_WINDOWS];
  double worked, result[CZ_WINDOWS], slowest;
} czTrial;

static void czPresentHook(id cb, SEL s, id d) {
  if (czFromDXMT(__builtin_return_address(0))) atomic_fetch_add(&czFrames, 1);
  CZ_PASS czRealPresent(cb, s, d);
}

static void czPresentAfterHook(id cb, SEL s, id d, double after) {
  if (czFromDXMT(__builtin_return_address(0))) atomic_fetch_add(&czFrames, 1);
  CZ_PASS czRealPresentAfter(cb, s, d, after);
}

// some seconds after the start, so that these two sit on top of what other parts have put there
CZ_RARE static void czCountFrames(void) {
  if (!czHook(czBufferClass, @selector(presentDrawable:), "v24@0:8@16", (IMP)czPresentHook, &czRealPresent, YES) ||
      !czHook(czBufferClass, @selector(presentDrawable:afterMinimumDuration:), "v32@0:8@16d24", (IMP)czPresentAfterHook,
              &czRealPresentAfter, YES))
    atomic_store(&czTrialsOff, 1);
}

// Is this DXMT's thread for writing commands? DXMT gives it a name. A game with two Direct3D devices at work at the
// same time has two of them; then no image may be moved while the other one could be using it, so the trials end.
CZ_RARE static BOOL czNewWriter(void) {
  static void *seen[8];
  static int count;
  void *me = (void *)pthread_self();
  char name[32] = "";
  pthread_getname_np(pthread_self(), name, sizeof name);
  if (strcmp(name, "dxmt-encode-thr")) return NO;
  czBegin(); // a move for the other one ends first
  BOOL again = count == 8 || czTrial.layout;
  for (int i = 0; i < count; i++) again |= seen[i] == me;
  if (!again) seen[count++] = me;
  else if (!atomic_exchange(&czTrialsOff, 1))
    note("compression: more than one Direct3D device is at work, no trials\n");
  czTrial.heavy = 0;
  atomic_store(&czWriter, me);
  czEnd();
  return YES;
}

static BOOL czOnWriter(void) {
  return atomic_load_explicit(&czWriter, memory_order_relaxed) == (void *)pthread_self() || czNewWriter();
}

// The images of a layout that can be moved now. New ones have to wait: DXMT fills an image on another thread and hands
// that work over together with the next command buffer it plans. It plans at most 32 ahead, so after 40 more the
// filling is on its way for sure.
enum { CZ_ALL = -1 }; // instead of plain: both kinds, and the new ones as well

static void czCollect(CzSet *set, int layout, int plain) { // inside an autorelease pool, which holds the images
  set->count = 0;
  set->pixels = 0;
  uint64_t now = atomic_load(&czBuffers);
  pthread_mutex_lock(&czGate);
  for (CzSlot *s = czImages; s && set->count < CZ_SET; s = s->later)
    if (czLayout(s->kind.format) == layout && !atomic_load(&s->forever) &&
        (plain == CZ_ALL || ((atomic_load(&s->twin) != NULL) == plain && now - s->born > 40)) &&
        objc_loadWeak(&s->weak)) {
      set->slot[set->count++] = s;
      set->pixels += (long)s->kind.w * s->kind.h * s->kind.slices;
    }
  pthread_mutex_unlock(&czGate);
}

static void czDropTwins(int layout) { // the ones that are not in use, after everything is finished on the chip
  NSMutableArray *old = [[NSMutableArray alloc] init];
  pthread_mutex_lock(&czGate);
  for (CzSlot *r = czImages; r; r = r->later)
    if (czLayout(r->kind.format) == layout && !atomic_load(&r->twin))
      for (CzSlot *s = r; s; s = s->next)
        if (s->plain) {
          czNameTwin(s->plain, nil);
          [old addObject:s->plain];
          [s->plain release];
          s->plain = nil;
        }
  // giving back big images takes time
  pthread_mutex_unlock(&czGate);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [old release]; });
}

// this layout is slower compressed: its images become plain for good
CZ_RARE static void czSettle(int layout) {
  @autoreleasepool {
    CzSet set;
    czCollect(&set, layout, NO);
    int n = 0;
    for (int i = 0; i < set.count; i++) {
      CzSlot *s = set.slot[i];
      if (!s->plain) s->plain = czNewPlain(s);
      if (s->plain) set.slot[n++] = s;
    }
    if (n && czMove(set.slot, n, YES, NO) == CZ_MOVED)
      for (int i = 0; i < n; i++) atomic_store(&set.slot[i]->forever, 1);
  }
}

static BOOL czWanted(int l) { return !czTrial.had[l] && czSpeed[l].trials < CZ_TRIALS; }

CZ_RARE static void czEndTrial(int layout, BOOL valid) {
  // plain against the compressed windows on both sides, so a steady change of the scene cancels out
  double *r = czTrial.result, first = r[1] / ((r[0] + r[2]) / 2), second = r[3] / ((r[2] + r[4]) / 2);
  czTrial.layout = 0;
  czSetPart(0);
  // the scene changed: once more, soon
  if (!valid || !(fabs(first - second) < 0.10)) {
    czDropTwins(layout);
    czTrial.heavy = CZ_FIRST - CZ_AGAIN;
    if (++czTrial.tries >= 10) atomic_store(&czTrialsOff, 1);
    return;
  }
  CzSpeed *v = &czSpeed[layout];
  v->packed += (r[0] + 2 * r[2] + r[4]) / 4;
  v->plain += (r[1] + r[3]) / 2;
  v->when = time(NULL);
  v->trials++;
  BOOL better = fmin(first, second) > CZ_CLEAR, worse = fmax(first, second) < 1 / CZ_CLEAR;
  if (better || worse) v->trials = CZ_TRIALS;
  // the clear answer counts, whatever earlier unclear ones said
  if (worse) { v->packed = fmax(v->packed, v->plain * 1.02); }
  if (better) { v->plain = fmax(v->plain, v->packed); }
  // here a trial can only find a clear loss: the gain is one or two percent, less than its noise. So one is enough,
  // each makes four frames late
  if (layout == CZ_R32 && !better && !worse) {
    v->trials = CZ_TRIALS;
    v->packed = fmin(v->packed, v->plain);
  }
  BOOL loses = czLoses(v);
  note(
      "compression: trial in the running game, %s (%d images): chip time per frame %.2f ms compressed, %.2f plain, %.2f compressed, %.2f plain, %.2f compressed, slowest change %.1f ms. %s\n",
      czNames[layout], czTrial.images, r[0] * 1e3, r[1] * 1e3, r[2] * 1e3, r[3] * 1e3, r[4] * 1e3,
      czTrial.slowest * 1e3,
      loses                   ? "Faster plain: compression is off for these"
      : v->trials < CZ_TRIALS ? "Not clear, once more after the next start"
                              : "They stay compressed");
  if (loses) {
    atomic_store(&czSlower[layout], 1);
    czSettle(layout);
  }
  czDropTwins(layout);
  czSaveFile();
  czTrial.had[layout] = YES;
  czTrial.heavy = CZ_FIRST - CZ_NEXT;
}

// is macOS short of memory? 1 = no
static BOOL czShort(void) {
  int level = 1;
  size_t n = sizeof level;
  return !sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &n, NULL, 0) && level > 1;
}

static BOOL compressionTrying(void) { return czTrial.layout; } // for trials.h, on the same thread

static void czConsider(void) { // every 40 frames: is this heavy play, and is it time for a trial?
  uint64_t frames = atomic_load(&czFrames), now = czNanos();
  double worked = czWorkOf(0), wall = (now - czTrial.since) / 1e9, work = worked - czTrial.worked;
  BOOL heavy = wall < 10 && work > CZ_HEAVY * (frames - czTrial.frames) && work > wall * CZ_BUSY;
  czTrial.frames = frames;
  czTrial.since = now;
  czTrial.worked = worked;
  if (!heavy || (czTrial.heavy += wall) < CZ_FIRST || trialsRunning()) return;
  // the twins need up to 2.4 GB for a moment, and other apps come first
  if (czShort()) {
    static BOOL said;
    if (!said) {
      said = YES;
      note("compression: macOS is short of memory, so no trial starts for now\n");
    }
    czTrial.heavy = CZ_FIRST - CZ_AGAIN;
    return;
  }
  // the most pixels first; at least one large image, and at most 2.4 GB of twins
  CzSet set;
  long most = 3000000, room = 600000000;
  if (czNew) room = MIN(room, (long)(chipMemory() * 16e6)); // on a new chip also at most a sixteenth of the memory
  for (int l = 1; l < CZ_LAYOUTS; l++)
    if (czWanted(l)) {
      czCollect(&set, l, NO);
      if (set.pixels > most && set.pixels < room) {
        most = set.pixels;
        czTrial.layout = l;
      }
    }
  if (czTrial.layout) {
    czTrial.window = -1;
    czTrial.slowest = 0;
  } else czTrial.heavy = CZ_FIRST - CZ_AGAIN;
}

// every image stays where it is, which is always right
static void czGiveUp(const char *why) {
  note("compression: trial stopped, %s\n", why);
  atomic_store(&czTrialsOff, 1);
  czSetPart(0);
  czDropTwins(czTrial.layout);
  czTrial.layout = 0;
}

// one image for each command buffer: the first use of new memory takes some milliseconds
static void czPrepareTwins(void) {
  if (czTouch && czTouch.status < MTLCommandBufferStatusCompleted) return;
  [czTouch release];
  czTouch = nil;
  CzSet set;
  czCollect(&set, czTrial.layout, NO);
  CzSlot *next = nil;
  for (int i = 0; i < set.count && !next; i++)
    if (!set.slot[i]->plain) next = set.slot[i];
  uint64_t frames = atomic_load(&czFrames);
  BOOL fresh = frames != czTrial.frames;
  czTrial.frames = frames;
  if (next) {
    if (!(next->plain = czNewPlain(next))) {
      czGiveUp("not enough memory");
      return;
    }
    id<MTLCommandBuffer> cb = [czQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    czCopying = YES;
    [e copyFromTexture:next->owner toTexture:next->plain];
    czCopying = NO;
    [e endEncoding];
    [cb commit];
    czTouch = [cb retain];
  } else if (fresh) {
    czTrial.window = 0;
    czSetPart(1);
  } // a new frame begins here
}

static void czNextWindow(void) {
  uint64_t start = czNanos(), frames = atomic_load(&czFrames);
  int l = czTrial.layout, w = czTrial.window;
  if (w == CZ_WINDOWS) { // only the results are missing
    for (int i = 0; i < CZ_WINDOWS; i++) {
      double work = czWorkOf(i + 1);
      if (work < 0) return;
      czTrial.result[i] = work / czTrial.count[i];
    }
    czEndTrial(l, YES);
    return;
  }
  czTrial.count[w] = frames - czTrial.frames;
  if (w < CZ_WINDOWS - 1) {
    // one without a twin was made after the trial began and stays as it is
    BOOL plain = !(w & 1);
    CzSet set;
    czCollect(&set, l, !plain);
    int n = 0;
    for (int i = 0; i < set.count; i++)
      if (set.slot[i]->plain) set.slot[n++] = set.slot[i];
    if (!w) czTrial.images = n;
    if (n && czMove(set.slot, n, plain, NO) != CZ_MOVED) {
      czGiveUp("the images could not be moved");
      return;
    }
    // the game made or freed images meanwhile
    if (!n || n != czTrial.images) {
      if (plain && n) czMove(set.slot, n, NO, NO);
      czEndTrial(l, NO);
      return;
    }
  }
  czTrial.window++;
  czSetPart((w + 2) % (CZ_WINDOWS + 1));
  czTrial.frames = frames;
  czTrial.slowest = fmax(czTrial.slowest, (czNanos() - start) / 1e9);
}

// every 40 frames, and for every command buffer while twins are made or results are missing
CZ_RARE static void czLook(void) {
  czBegin();
  @autoreleasepool {
    // images that were too new at the time of the verdict
    for (int l = 1; l < CZ_LAYOUTS; l++)
      if (atomic_load(&czSlower[l]) && czImages) czSettle(l);
    if (!czTrial.layout && (czWanted(1) || czWanted(2) || czWanted(3) || czWanted(CZ_R32))) czConsider();
    else if (!czTrial.layout) czTrial.frames = atomic_load(&czFrames);
    else if (czTrial.window < 0) czPrepareTwins();
    else czNextWindow();
  }
  czEnd();
}

#ifdef CZ_SHAKE
static void czShake(void) { // test builds: some images of one layout, again and again
  static unsigned turn, moves;
  if (++turn % CZ_SHAKE) return;
  CzSet set;
  unsigned k = turn / CZ_SHAKE;
  BOOL plain = k / (CZ_LAYOUTS - 1) & 1;
  int n = 0;
  czBegin();
  @autoreleasepool {
    czCollect(&set, 1 + k % (CZ_LAYOUTS - 1), !plain);
    for (int i = 0; i < set.count; i++) {
      CzSlot *x = set.slot[i];
      if (!x->plain) x->plain = czNewPlain(x);
      if ((turn * 31 + i * 17) % 4) set.slot[n++] = x;
    }
    int r = n ? czMove(set.slot, n, plain, YES) : CZ_MOVED;
    if (n && (r != CZ_MOVED || ++moves % 50 == 1))
      note("shake %u: %d images %s%s\n", moves, n, plain ? "plain" : "compressed", r != CZ_MOVED ? ", NOT right" : "");
    if (!plain && k % 7 == 0) czDropTwins(1 + k % (CZ_LAYOUTS - 1));
  }
  czEnd();
}
#endif

// ---------- atomic operations: all R32 images go back ----------
// The one thing that damages a compressed R32 image is an atomic operation on it, and a shader may do that without
// anybody asking for a view first (DXMT uses the image itself for a view that shows all of it). But no shader comes to
// the chip without its code going through newLibraryWithData:, and there the operations have names,
// "air.atomic_fetch_max_explicit_texture_2d..." (those on buffers are called "air.atomic.global..."). Of the 1,534
// shaders of the game known to us four have them, all of FSR 2; of DXMT's own none.
// So: the first time such a code arrives, on whatever thread, a flag goes up before DXMT gets the library back. DXMT
// makes the program from it later, and waits for all programs of a command buffer before it opens the first step in it
// (CommandChunk::encode: first everything recorded runs, GetPipeline() is called there; then flushCommands() opens the
// steps). So whoever opens the first step of a command buffer sees the flag in time, and moves all R32 images into
// plain twins with all options, for good. Images made after the flag are plain from the start.
// the class of the device whose shaders are looked at. The hook was there before DXMT's own first one
static Class czWatched;
static id (*czRealLibrary)(id, SEL, dispatch_data_t, NSError **), (*czRealListener)(id, SEL);

// what in this code speaks against compressed R32 images? Whatever cannot be read does
CZ_RARE static const char *czAlarming(dispatch_data_t data) {
  const void *b = NULL;
  size_t n = 0;
  dispatch_data_t whole = dispatch_data_create_map(data, &b, &n);
  if (!whole) return "a shader has arrived that cannot be read";
  // the second one has not been seen in the game, and is not proven to be right
  const char *why = memmem(b, n, "air.atomic_", 11) ? "a shader with atomic operations on images has arrived"
                    : memmem(b, n, ".device_coherent", 16)
                        ? "a shader has arrived that shares images between its threads"
                        : NULL;
  dispatch_release(whole);
  return why;
}

CZ_RARE static void czAlarm(const char *why) {
  int none = 0;
  if (atomic_compare_exchange_strong(&czAtomics, &none, 1))
    note("compression: %s, R32 images are plain from now on\n", why);
}

static id czLibraryHook(id device, SEL s, dispatch_data_t data, NSError **e) {
  if (data && !atomic_load_explicit(&czAtomics, memory_order_acquire)) {
    const char *why = czAlarming(data);
    if (why) czAlarm(why);
  }
  CZ_PASS czRealLibrary(device, s, data, e);
}

static void czWatch(void) {
  @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    if (d && (czCan(d) & CZ_WRITTEN) &&
        czHook(object_getClass(d), @selector(newLibraryWithData:error:), "@32@0:8@16^@24", (IMP)czLibraryHook,
               &czRealLibrary, YES))
      czWatched = object_getClass(d);
    [d release];
  }
}

// The first image is too late to start watching: a game may well hand over its shaders before. DXMT makes one of these
// objects for each of its devices, right before it loads its own shaders (the constructor of CommandQueue), and the
// game cannot have a shader without a device. (Metal may make such objects too, while it makes the device: asking for
// the device then would never end.)
static id czListenerHook(id l, SEL s) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  if (czFromDXMT(__builtin_return_address(0))) pthread_once(&once, czWatch);
  CZ_PASS czRealListener(l, s);
}

CZ_RARE static void czAllPlain(void) {
  czBegin();
  @autoreleasepool {
    if (atomic_load(&czAtomics) == 1) { // else another thread has just done it
      static int tries;
      uint64_t start = czNanos();
      int moved = 0, missing = 0, result = CZ_MOVED;
      CzSet set;
      // the question has answered itself
      if (czTrial.layout == CZ_R32) {
        czSetPart(0);
        czTrial.layout = 0;
        czTrial.heavy = CZ_FIRST - CZ_AGAIN;
      }
      for (czCollect(&set, CZ_R32, CZ_ALL); set.count && !missing; czCollect(&set, CZ_R32, CZ_ALL)) {
        int n = 0;
        // plain already, by a trial
        for (int i = 0; i < set.count; i++) {
          CzSlot *s = set.slot[i];
          if (atomic_load(&s->twin)) {
            atomic_store(&s->forever, 1);
            moved++;
            continue;
          }
          if (!s->plain) s->plain = czNewPlain(s);
          if (s->plain) set.slot[n++] = s;
          else missing++;
        }
        if (n) result |= czMove(set.slot, n, YES, YES);
        for (int i = 0; i < n; i++) atomic_store(&set.slot[i]->forever, 1);
        moved += n;
      }
      if (!missing || ++tries == 5) atomic_store(&czAtomics, 2); // no memory: once more with the next command buffer
      if (moved || missing)
        note("compression: %d R32 images are plain now (%.1f ms)%s%s%s\n", moved, (czNanos() - start) / 1e6,
             result & CZ_LATE ? ", NOT everything was finished in time" : "", result & CZ_FAILED ? ", COPY FAILED" : "",
             missing ? ", no memory for the others, they may show wrong pixels" : "");
    }
  }
  czEnd();
}

// DXMT opens the first step of a command buffer, and later it hands the buffer over.
CZ_RARE static void czFirst(id b) {
  czFresh = nil;
  if (atomic_load(&czAtomics) == 1) czAllPlain();
  czEnter(b);
}

static void (*czRealSCommit)(id, SEL);

static void czSCommit(id b, SEL s) {
  czRealSCommit(b, s);
  if (b == czFresh) czFresh = nil;
  if (b == czCounted) czLeave();
}

static id (*czRealSRender)(id, SEL, id), (*czRealSCompute)(id, SEL), (*czRealSComputeT)(id, SEL, NSUInteger),
    (*czRealSComputeD)(id, SEL, id), (*czRealSBlit)(id, SEL), (*czRealSBlitD)(id, SEL, id);

// A drawing step was described before the images moved. They need not have moved in this very call: another part may
// have opened a step of its own in front of it (mirror.h does, for the notes of the depth pyramid; the snapshot too),
// and then this is not the first step any more.
static id czSRender(id b, SEL s, id d) {
  if (b == czFresh) czFirst(b);
  if (atomic_load_explicit(&czTwins, memory_order_acquire)) czTurn(d);
  CZ_PASS czRealSRender(b, s, d);
}

static id czSCompute(id b, SEL s) {
  if (b == czFresh) czFirst(b);
  CZ_PASS czRealSCompute(b, s);
}

static id czSComputeT(id b, SEL s, NSUInteger t) {
  if (b == czFresh) czFirst(b);
  CZ_PASS czRealSComputeT(b, s, t);
}

static id czSComputeD(id b, SEL s, id d) {
  if (b == czFresh) czFirst(b);
  CZ_PASS czRealSComputeD(b, s, d);
}

static id czSBlit(id b, SEL s) {
  if (b == czFresh) czFirst(b);
  CZ_PASS czRealSBlit(b, s);
}

static id czSBlitD(id b, SEL s, id d) {
  if (b == czFresh) czFirst(b);
  CZ_PASS czRealSBlitD(b, s, d);
}

// Metal makes the smaller levels of a compressed image with slightly other roundings than those of a plain one: from
// the third level on up to 4 units in the last place
// . So they are made in a plain image and copied: the same bits as without compression. The game makes the levels of
// its R32 images with shaders.
static void (*czRealSmaller)(id, SEL, id);

static void czSmaller(id e, SEL s, id t) {
  id<MTLTexture> v = czOwner(t);
  CzSlot *slot = czSlotOf(v), *root = slot ? slot->root : nil;
  if (!root || czLayout(root->kind.format) != CZ_R32 || atomic_load(&root->twin)) CZ_PASS czRealSmaller(e, s, t);
  id<MTLTexture> all = root->owner, plain = czNewPlain(root);
  NSUInteger level = 0, slice = 0, levels = v.mipmapLevelCount, slices = v.arrayLength;
  if (v != all) {
    level = v.parentRelativeLevel;
    slice = v.parentRelativeSlice;
  }
  id<MTLTexture> small = [plain newTextureViewWithPixelFormat:v.pixelFormat
                                                  textureType:v.textureType
                                                       levels:NSMakeRange(level, levels)
                                                       slices:NSMakeRange(slice, slices)];
  if (!small) {
    [plain release];
    CZ_PASS czRealSmaller(e, s, t);
  }
  [e copyFromTexture:all
           sourceSlice:slice
           sourceLevel:level
             toTexture:plain
      destinationSlice:slice
      destinationLevel:level
            sliceCount:slices
            levelCount:1];
  czRealSmaller(e, s, small);
  if (levels > 1)
    [e copyFromTexture:plain
             sourceSlice:slice
             sourceLevel:level + 1
               toTexture:all
        destinationSlice:slice
        destinationLevel:level + 1
              sliceCount:slices
              levelCount:levels - 1];
  [small release];
  [plain release]; // the command buffer keeps them as long as the chip needs them
  // new memory each time is slow
  static _Atomic int often;
  if (atomic_fetch_add(&often, 1) == 7)
    czAlarm("the game lets Metal make the smaller levels of R32 images again and again");
}

// For R32 images only: every way to open a step, the end of a buffer, and the smaller levels. They go in with the first
// image, before there is any of these, and above those of flow.h: that one hands a long buffer over in pieces, and for
// us it must stay one.
static BOOL czStepsOn;
static const CzHook czSteps[] = {
    {&czBufferClass, "commit", "v16@0:8", (IMP)czSCommit, &czRealSCommit},
    {&czBufferClass, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)czSRender, &czRealSRender},
    {&czBufferClass, "computeCommandEncoder", "@16@0:8", (IMP)czSCompute, &czRealSCompute},
    {&czBufferClass, "computeCommandEncoderWithDispatchType:", "@24@0:8Q16", (IMP)czSComputeT, &czRealSComputeT},
    {&czBufferClass, "computeCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)czSComputeD, &czRealSComputeD},
    {&czBufferClass, "blitCommandEncoder", "@16@0:8", (IMP)czSBlit, &czRealSBlit},
    {&czBufferClass, "blitCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)czSBlitD, &czRealSBlitD},
    {&czBlitClass, "generateMipmapsForTexture:", "v24@0:8@16", (IMP)czSmaller, &czRealSmaller},
};

static void czWatchSteps(id<MTLDevice> device) {
  @autoreleasepool {
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e endEncoding];
    [queue release];
    if (!e) return;
    // the same ones that the test finds
    czBufferClass = object_getClass(cb);
    czBlitClass = object_getClass(e);
    BOOL ok = YES;
    for (int install = 0; install < 2; install++)
      for (size_t i = 0; ok && i < sizeof czSteps / sizeof *czSteps; i++)
        ok = czHook(*czSteps[i].owner, sel_registerName(czSteps[i].name), czSteps[i].types, czSteps[i].ours,
                    czSteps[i].real, install);
    czStepsOn = ok;
  }
}

// DXMT starts a new command buffer: the one moment when it has nothing open and everything older is handed over
// (CommandQueue::CommitChunkInternal).
static id czBufferHook(id queue, SEL s) {
  if (!czFromDXMT(__builtin_return_address(0))) CZ_PASS czRealBuffer(queue, s);
  if (czOnWriter()) {
    uint64_t n = atomic_fetch_add(&czBuffers, 1);
#ifdef CZ_SHAKE
    czShake();
    (void)n;
    (void)czLook;
    (void)czCountFrames;
#else
    if (n == 300) czCountFrames();
    if (!atomic_load_explicit(&czTrialsOff, memory_order_relaxed) &&
        (atomic_load_explicit(&czFrames, memory_order_relaxed) - czTrial.frames >= CZ_FRAMES ||
         (czTrial.layout && (czTrial.window < 0 || czTrial.window == CZ_WINDOWS))))
      czLook();
#endif
  }
  if (czCounted) czLeave(); // the last one was thrown away
  return czFresh = czRealBuffer(queue, s);
}

// ---------- what DXMT calls ----------

static _Atomic long czChanged, czChangedBytes;

// may this image of R32 numbers, which the game can write to directly, be compressed?
static BOOL czMayR32(id device, long area) {
  if (area < CZ_R32_PIXELS || !atomic_load(&czR32) || atomic_load(&czAtomics)) return NO;
  if (czStepsOn && czWatched == object_getClass(device)) return YES;
  static _Atomic int told;
  if (!atomic_exchange(&told, 1))
    note("compression: R32 images stay plain, %s\n",
         czStepsOn ? "the look at the shaders could not start in time" : "the steps could not be watched");
  return NO;
}

static _Atomic int czWrites; // on a new chip: images that shaders may write have passed their test, too

// may this image of group 1 be compressed on a new chip?
static BOOL czMayNew(id device, MTLTextureDescriptor *t) {
  CzKind k = czKindOf(t);
  return (!(t.usage & MTLTextureUsageShaderWrite) || atomic_load(&czWrites)) && !czIsUnsafe(&k) && czGains(device, t);
}

static id czNewTextureHook(id device, SEL s, MTLTextureDescriptor *t) {
  if (!t || !czFromDXMT(__builtin_return_address(0))) CZ_PASS czRealNewTexture(device, s, t);
  MTLTextureUsage usage = t.usage;
  long area = (long)(t.width * t.height);
  int bytes = czBytes(t.pixelFormat), group = 0;
  // DXMT gives all of these the option "atomic", because Windows allows such operations on them
  BOOL numbers = t.pixelFormat == MTLPixelFormatR32Uint && (usage & MTLTextureUsageShaderWrite);
  if ((usage & MTLTextureUsagePixelFormatView) &&
      (usage & (MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite)) &&
      (numbers ? czMayR32(device, area) : !(usage & MTLTextureUsageShaderAtomic)) && bytes && area >= 256 * 256 &&
      t.storageMode == MTLStorageModePrivate && t.sampleCount == 1 &&
      (t.textureType == MTLTextureType2D || t.textureType == MTLTextureType2DArray))
    group = bytes == 4 && (usage & MTLTextureUsageShaderWrite) ? 2 : 1;
  // Metal rounds differently when it makes the smaller levels of a compressed image (by one step, not damage). For R32
  // images czSmaller() sees to that
  if (group == 2 && t.mipmapLevelCount != 1 && !numbers) group = 0;
  if (group == 1 && (atomic_load(&czHold) || (czNew && !czMayNew(device, t)))) group = 0;
  CzKind kind = {0};
  if (group == 2) {
    kind = czKindOf(t);
    if (!atomic_load(&czReady) || device != czDevice || !czLayout(t.pixelFormat) ||
        atomic_load(&czSlower[czLayout(t.pixelFormat)]) || atomic_load(&czSwitched) >= CZ_MANY || czIsUnsafe(&kind))
      group = 0;
  }
  if (group) {
    t.usage = usage & ~(MTLTextureUsagePixelFormatView | (numbers ? MTLTextureUsageShaderAtomic : 0));
    id image = czRealNewTexture(device, s, t);
    t.usage = usage; // hand the description back as it was
    CzSlot *slot = nil;
    // the flag went up meanwhile: czAllPlain() may have been too early to find this one
    if (image && group == 2) {
      slot = czAttach(image, nil, (CzView){0}, kind);
      if (!slot || (numbers && atomic_load(&czAtomics))) {
        [image release];
        image = nil;
      }
    }
    if (image) {
      if (czNew) objc_setAssociatedObject(image, &czOurs, @(usage), OBJC_ASSOCIATION_RETAIN);
      long size = area * (long)t.arrayLength * bytes, n = atomic_fetch_add(&czChanged, 1) + 1,
           total = atomic_fetch_add(&czChangedBytes, size) + size;
      if (n <= 400 || n % 500 == 0)
        note("%ld: %lux%lu format %lu usage %lu storage %lu, %.1f MB (total created %.2f GB)%s\n", n,
             (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.pixelFormat, (unsigned long)usage,
             (unsigned long)t.storageMode, size / 1e6, total / 1e9, slot ? " with a way back" : "");
      return image;
    }
  }
  static _Atomic long kept;
  if ((usage & (MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite)) && area >= 1000000 &&
      atomic_fetch_add(&kept, 1) < 600)
    note("as is: %lux%lu format %lu usage %lu storage %lu samples %lu\n", (unsigned long)t.width,
         (unsigned long)t.height, (unsigned long)t.pixelFormat, (unsigned long)usage, (unsigned long)t.storageMode,
         (unsigned long)t.sampleCount);
  return czRealNewTexture(device, s, t);
}

static id czNewViewHook(id t, SEL s, MTLPixelFormat f, MTLTextureType k, NSRange l, NSRange a,
                        MTLTextureSwizzleChannels w) {
  CzSlot *slot = czFromDXMT(__builtin_return_address(0)) ? czSlotOf(t) : nil;
  if (!slot) return czRealNewView(t, s, f, k, l, a, w);
  CzSlot *root = slot->root;
#ifdef CZ_STRESS
  static _Atomic unsigned dice;
  if (!atomic_load(&root->forever) && atomic_fetch_add(&dice, 1) * 2654435761u >> 28 == 0) czSwitchBack(root, f);
#endif
  // a view made from another view does not happen in DXMT 0.81; it would go back, which is always right
  if (!atomic_load(&root->forever) && slot == root && czLayout(f) && czLayout(f) == czLayout(root->kind.format)) {
    id v = czRealNewView(t, s, f, k, l, a, w);
    if (!v) return nil;
    if (czAttach(v, root, (CzView){f, k, l, a, w}, (CzKind){0}) && !atomic_load(&root->forever)) return v;
    [v release]; // no slot left: without one there is no way back later, so go back now
  }
  if (!atomic_load(&root->forever)) czSwitchBack(root, f);
  return czRealNewView(czNow(t), s, f, k, l, a, w);
}

static MTLResourceID czNumberHook(id t, SEL s) { // DXMT writes this number into its lists of images for the shaders
  if (czFromDXMT(__builtin_return_address(0))) {
    CzSlot *slot = czSlotOf(t);
    if (slot) return slot->number;
  }
  return czRealNumber(t, s);
}

// ---------- the test before group 2 is switched on ----------

static NSString *const czShader =
    @"#include <metal_stdlib>\nusing namespace metal; struct F { texture2d<float> a, b; }; struct U { texture2d<uint> a, b; }; struct X { texture2d<float, access::write> t; }; struct Y { texture2d<uint, access::write> t; };\n"
     "static uint v(uint2 p, uint k) { uint n = p.x * 73856093u ^ p.y * 19349663u ^ k; n = (n ^ n >> 13) * 1540483477u; n ^= n >> 15; return k & 1 ? (p.y & 16 ? n : ((p.x + k) & 255) * 0x01010101u) : (p.x + k) >> 1 & 127 | (p.y + k & 255) << 8 | (p.x + p.y >> 2 & 255) << 16 | 0x7f000000u; }\n"
     "kernel void cf(constant F &t [[buffer(0)]], device atomic_uint *n [[buffer(1)]], uint2 p [[thread_position_in_grid]]) { if (any(as_type<uint4>(t.a.read(p)) != as_type<uint4>(t.b.read(p)))) atomic_fetch_add_explicit(n, 1, memory_order_relaxed); }\n"
     "kernel void cu(constant U &t [[buffer(0)]], device atomic_uint *n [[buffer(1)]], uint2 p [[thread_position_in_grid]]) { if (any(t.a.read(p) != t.b.read(p))) atomic_fetch_add_explicit(n, 1, memory_order_relaxed); }\n"
     "kernel void wf(constant X &t [[buffer(0)]], constant uint2 &k [[buffer(1)]], uint2 p [[thread_position_in_grid]]) { if (k.x > 1 && (p.x * 7 + p.y * 3) % 5) return; t.t.write(unpack_unorm4x8_to_float(v(p, k.x)), p); }\n"
     "kernel void wu(constant Y &t [[buffer(0)]], constant uint2 &k [[buffer(1)]], uint2 p [[thread_position_in_grid]]) { if (k.x > 1 && (p.x * 7 + p.y * 3) % 5) return; uint x = v(p, k.x); t.t.write(uint4(x & 255, x >> 8 & 255, x >> 16 & 255, x >> 24 & 3) * k.y, p); }\n";

static void czRun(id<MTLComputeCommandEncoder> e, id<MTLComputePipelineState> p, uint64_t a, uint64_t b,
                  id<MTLResource> r0, id<MTLResource> r1, MTLResourceUsage u) {
  uint64_t arg[2] = {a, b};
  [e setComputePipelineState:p];
  [e setBytes:arg length:sizeof arg atIndex:0];
  if (r0) [e useResource:r0 usage:u];
  if (r1) [e useResource:r1 usage:u];
  [e dispatchThreads:MTLSizeMake(256, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}

// 0 = a format read as fractions, else whole numbers and what to multiply 0 to 255 with to fill the channel
static uint32_t czWhole(int f) {
  return f == 73 || f == 63 || f == 91 || f == 13 || f == 33 ? 1
         : f == 113 || f == 23                               ? 257
         : f == 103 || f == 123 || f == 53                   ? 0x01010101
                                                             : 0;
}

// Every pair of formats of a layout: write through one, read through the other, on a compressed and on a plain image.
// All through slots. Returns 0 = all right, more = that many wrong pixels, -1 = the test could not run. first gets the
// wrong pixels in formats of group 1.
static int czTest(int *first) {
  @autoreleasepool {
    enum { GROUP2 = 4, SETS = 11 };

    static const uint8_t set[SETS][8] = {{70, 71, 73, 80, 81}, {80, 81, 70, 73}, {63, 65, 60}, {91, 90},
                                         {115, 113, 110},      {13, 10},         {23, 25, 20}, {33, 30},
                                         {103, 105},           {123, 125},       {53, 55}};
    id<MTLTextureViewPool> pool = czPool;
    NSError *err = nil;
    int wrong = -1;
    id<MTLComputePipelineState> pipe[4] = {nil};
    id<MTLLibrary> lib = [czDevice newLibraryWithSource:czShader options:nil error:&err];
    NSString *names[4] = {@"cf", @"cu", @"wf", @"wu"};
    for (int i = 0; lib && i < 4; i++) {
      id<MTLFunction> f = [lib newFunctionWithName:names[i]];
      if (f) pipe[i] = [czDevice newComputePipelineStateWithFunction:f error:&err];
      [f release];
    }
    id<MTLBuffer> n = [czDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
    NSMutableArray *keep = [NSMutableArray array];
    if (pipe[0] && pipe[1] && pipe[2] && pipe[3] && n) {
      uint32_t *count = n.contents;
      memset(count, 0, 64);
      uint32_t slot = CZ_SLOTS;
      id<MTLCommandBuffer> cb = [czQueue commandBuffer];
      BOOL made = YES;
      for (int f = 0; f < SETS && made; f++) {
        id<MTLTexture> image[2];
        uint64_t number[2][8] = {{0}};
        int k = 0;
        while (set[f][k]) k++;
        for (int i = 0; i < 2; i++) { // 0 compressed, 1 plain
          MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
          d.pixelFormat = set[f][0];
          d.width = 256;
          d.height = 64;
          d.storageMode = MTLStorageModePrivate;
          d.usage = i ? 23 : 7;
          image[i] = [czDevice newTextureWithDescriptor:d];
          [d release];
          if (!image[i]) {
            made = NO;
            break;
          }
          [keep addObject:image[i]];
          [image[i] release];
          for (int j = 0; j < k; j++) {
            id<MTLTexture> v = [image[i] newTextureViewWithPixelFormat:set[f][j]];
            if (!v) {
              made = NO;
              break;
            }
            [keep addObject:v];
            [v release];
            number[i][j] = [pool setTextureView:v atIndex:slot++]._impl;
          }
        }
        // the whole image, then scattered pixels on top
        for (int w = 0; w < k && made; w++)
          for (uint32_t part = 0; part < 2; part++) {
            uint32_t whole = czWhole(set[f][w]), what[2] = {part ? w * 2 + 5 : w & 1, whole};
            id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
            [e setBytes:what length:8 atIndex:1];
            for (int i = 0; i < 2; i++)
              czRun(e, pipe[whole ? 3 : 2], number[i][w], 0, image[i], nil, MTLResourceUsageWrite);
            [e endEncoding];
            e = [cb computeCommandEncoder];
            [e setBuffer:n offset:f < GROUP2 ? 0 : 48 atIndex:1];
            for (int r = 0; r < k; r++)
              czRun(e, pipe[czWhole(set[f][r]) ? 1 : 0], number[0][r], number[1][r], image[0], image[1],
                    MTLResourceUsageRead);
            [e endEncoding];
          }
        if (f || !made) continue;
        // Does a slot really show another image after a change? Write to the plain one only, move the slots of the
        // compressed one there.
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) {
          made = NO;
          break;
        }
        uint32_t what[2] = {1, 1};
        cb = [czQueue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setBytes:what length:8 atIndex:1];
        czRun(e, pipe[2], number[1][0], 0, image[1], nil, MTLResourceUsageWrite);
        [e endEncoding];
        e = [cb computeCommandEncoder];
        [e setBuffer:n offset:16 atIndex:1];
        czRun(e, pipe[0], number[0][0], number[1][0], image[0], image[1], MTLResourceUsageRead);
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (![pool setTextureView:image[1] atIndex:CZ_SLOTS]._impl) made = NO;
        cb = [czQueue commandBuffer];
        e = [cb computeCommandEncoder];
        [e setBuffer:n offset:32 atIndex:1];
        czRun(e, pipe[0], number[0][0], number[1][0], image[1], nil, MTLResourceUsageRead);
        [e endEncoding];
      }
      if (made) {
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status == MTLCommandBufferStatusCompleted) {
          *first = count[12];
          wrong = count[0] + count[8] + count[12] + (count[4] ? 0 : 1000000);
        }
      }
    }
    for (int i = 0; i < 4; i++) [pipe[i] release];
    if (wrong < 0) note("compression: %s\n", err.localizedDescription.UTF8String ?: "the test could not run");
    [lib release];
    [n release];
    return wrong;
  }
}

// The same for R32 images, with two levels: written by a kernel through each of the three looks and by drawing, all of
// it and scattered pixels, then the way to the plain twin, an atomic operation there, and the way back. After each step
// all three looks are compared with a plain image, through slots.
static NSString *const czShaderR32 =
    @"#include <metal_stdlib>\nusing namespace metal; struct L { texture2d<uint> u; texture2d<int> i; texture2d<float> f; texture2d<uint> p; }; struct W { texture2d<uint, access::write> u; texture2d<int, access::write> i; texture2d<float, access::write> f; }; struct A { texture2d<uint, access::read_write> t; };\n"
     // fractions from 0.125 to 0.5: noise, or smooth like a depth picture
     "static uint v(uint2 p, uint k) { uint n = p.x * 73856093u ^ p.y * 19349663u ^ k * 83492791u; n = (n ^ n >> 13) * 1540483477u; n ^= n >> 15; return 0x3e000000u + (k & 1 ? n & 0xffffffu : ((p.x * 3 + p.y * 5 + k) & 0xffff) * 129u); }\n"
     "kernel void look(constant L &t [[buffer(0)]], device atomic_uint *n [[buffer(1)]], constant uint2 &k [[buffer(2)]], uint2 p [[thread_position_in_grid]]) { uint x = t.p.read(p, k.x).x; if (t.u.read(p, k.x).x != x || as_type<uint>(t.i.read(p, k.x).x) != x || as_type<uint>(t.f.read(p, k.x).x) != x) atomic_fetch_add_explicit(n, 1, memory_order_relaxed); }\n"
     "kernel void put(constant W &t [[buffer(0)]], constant uint2 &k [[buffer(2)]], uint2 p [[thread_position_in_grid]]) { if (k.x > 4 && (p.x * 7 + p.y * 3) % 5) return; uint x = v(p, k.x); if (k.y == 0) t.u.write(uint4(x), p); else if (k.y == 1) t.i.write(int4(x), p); else t.f.write(float4(as_type<float>(x)), p); }\n"
     "kernel void most(constant A &t [[buffer(0)]], constant uint2 &k [[buffer(2)]], uint2 p [[thread_position_in_grid]]) { t.t.atomic_fetch_max(p / 2, uint4(v(p, k.x))); }\n"
     "vertex float4 all(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
     "fragment float draw(float4 p [[position]], constant uint2 &k [[buffer(0)]]) { if (k.x > 4 && (uint(p.x) * 7 + uint(p.y) * 3) % 5) discard_fragment(); return as_type<float>(v(uint2(p.xy), k.x)); }\n";

// image: 0 compressed, 1 plain, 2 the twin; view: [image][all levels, the second one][whole numbers, with a sign,
// fractions]; number: slots of the first two; now: which image the slots of the first one show
typedef struct {
  id<MTLTexture> image[3], view[3][2][3];
  uint64_t number[2][2][3];
  id<MTLComputePipelineState> pipe[3];
  id<MTLRenderPipelineState> draw;
  id<MTLBuffer> n;
  id<MTLCommandBuffer> cb;
  int now;
} CzProof;

enum { CZ_LOOK, CZ_PUT, CZ_MOST, CZ_PROOF_SLOT = CZ_SLOTS + 64 };

// the game may be using the table already
static uint64_t czProofShow(id<MTLTexture> v, int slot) {
  pthread_mutex_lock(&czGate);
  uint64_t n = [(id<MTLTextureViewPool>)czPool setTextureView:v atIndex:CZ_PROOF_SLOT + slot]._impl;
  pthread_mutex_unlock(&czGate);
  return n;
}

static void czProofRun(CzProof *t, id<MTLComputeCommandEncoder> e, int kernel, const uint64_t *arg, int args, id r0,
                       id r1, uint32_t a, uint32_t b, int level) {
  uint32_t k[2] = {a, b};
  [e setComputePipelineState:t->pipe[kernel]];
  [e setBytes:arg length:args * 8 atIndex:0];
  [e setBytes:k length:8 atIndex:2];
  MTLResourceUsage u = kernel == CZ_LOOK  ? MTLResourceUsageRead
                       : kernel == CZ_PUT ? MTLResourceUsageWrite
                                          : MTLResourceUsageRead | MTLResourceUsageWrite;
  [e useResource:r0 usage:u];
  if (r1) [e useResource:r1 usage:u];
  [e dispatchThreads:MTLSizeMake(256 >> level, 64 >> level, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}

static void czProofLook(CzProof *t, int count) { // compares both levels
  id<MTLComputeCommandEncoder> e = [t->cb computeCommandEncoder];
  [e setBuffer:t->n offset:count * 4 atIndex:1];
  uint64_t a[4] = {t->number[0][0][0], t->number[0][0][1], t->number[0][0][2], t->number[1][0][0]};
  for (int l = 0; l < 2; l++) czProofRun(t, e, CZ_LOOK, a, 4, t->image[t->now], t->image[1], l, 0, l);
  [e endEncoding];
}

// kind above 4: only scattered pixels. way: which look, 3 = by drawing
static void czProofPut(CzProof *t, int i, uint32_t kind, uint32_t way, int level) {
  int real = i ? 1 : t->now;
  if (way < 3) {
    id<MTLComputeCommandEncoder> e = [t->cb computeCommandEncoder];
    czProofRun(t, e, CZ_PUT, t->number[i][level], 3, t->image[real], nil, kind, way, level);
    [e endEncoding];
    return;
  }
  MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
  p.colorAttachments[0].texture = t->view[real][level][2];
  p.colorAttachments[0].loadAction = kind > 4 ? MTLLoadActionLoad : MTLLoadActionClear;
  p.colorAttachments[0].storeAction = MTLStoreActionStore;
  uint32_t k[2] = {kind, 0};
  id<MTLRenderCommandEncoder> e = [t->cb renderCommandEncoderWithDescriptor:p];
  [e setRenderPipelineState:t->draw];
  [e setFragmentBytes:k length:8 atIndex:0];
  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [e endEncoding];
}

static BOOL czProofMove(CzProof *t, int to) { // the contents and the slots
  id<MTLBlitCommandEncoder> e = [t->cb blitCommandEncoder];
  [e copyFromTexture:t->image[t->now] toTexture:t->image[to]];
  [e endEncoding];
  [t->cb commit];
  [t->cb waitUntilCompleted];
  if (t->cb.status != MTLCommandBufferStatusCompleted) return NO;
  for (int l = 0; l < 2; l++)
    for (int k = 0; k < 3; k++) czProofShow(t->view[to][l][k], l * 3 + k);
  t->now = to;
  t->cb = [czQueue commandBuffer];
  return YES;
}

// 0 = all right, more = that many wrong pixels, -1 = the test could not run
static int czTestR32(void) {
  @autoreleasepool {
    CzProof t = {0};
    NSError *err = nil;
    int wrong = -1;
    NSString *const names[3] = {@"look", @"put", @"most"};
    id<MTLLibrary> lib = [[czDevice newLibraryWithSource:czShaderR32 options:nil error:&err] autorelease];
    BOOL made = lib != nil;
    for (int i = 0; i < 3 && made; i++) {
      id<MTLFunction> f = [[lib newFunctionWithName:names[i]] autorelease];
      t.pipe[i] = f ? [[czDevice newComputePipelineStateWithFunction:f error:&err] autorelease] : nil;
      made = t.pipe[i] != nil;
    }
    MTLRenderPipelineDescriptor *x = [[[MTLRenderPipelineDescriptor alloc] init] autorelease];
    x.vertexFunction = [[lib newFunctionWithName:@"all"] autorelease];
    x.fragmentFunction = [[lib newFunctionWithName:@"draw"] autorelease];
    x.colorAttachments[0].pixelFormat = MTLPixelFormatR32Float;
    if (made) t.draw = [[czDevice newRenderPipelineStateWithDescriptor:x error:&err] autorelease];
    t.n = [[czDevice newBufferWithLength:64 options:MTLResourceStorageModeShared] autorelease];
    made = made && t.draw && t.n;
    for (int i = 0; i < 3 && made; i++) {
      MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint
                                                                                   width:256
                                                                                  height:64
                                                                               mipmapped:YES];
      d.mipmapLevelCount = 2;
      d.storageMode = MTLStorageModePrivate;
      d.usage = i ? 55 : 7;
      t.image[i] = [[czDevice newTextureWithDescriptor:d] autorelease];
      made = t.image[i] != nil;
      for (int l = 0; l < 2 && made; l++)
        for (int k = 0; k < 3 && made; k++) {
          id<MTLTexture> v = t.view[i][l][k] =
              [[t.image[i] newTextureViewWithPixelFormat:(MTLPixelFormat)(MTLPixelFormatR32Uint + k)
                                             textureType:MTLTextureType2D
                                                  levels:NSMakeRange(l, 2 - l)
                                                  slices:NSMakeRange(0, 1)] autorelease];
          made = v != nil;
          if (made && i < 2) made = (t.number[i][l][k] = czProofShow(v, i * 6 + l * 3 + k)) != 0;
        }
    }
    if (made) {
      uint32_t *count = t.n.contents;
      memset(count, 0, 64);
      t.cb = [czQueue commandBuffer];
      for (uint32_t way = 0; way < 4; way++) {
        for (int i = 0; i < 2; i++)
          for (int l = 0; l < 2; l++) czProofPut(&t, i, way + 1, way, l);
        czProofLook(&t, 0);
        for (int i = 0; i < 2; i++) {
          czProofPut(&t, i, way + 5, way, 0);
          czProofPut(&t, i, way + 6, (way + 2) & 3, 1);
        }
        czProofLook(&t, 0);
      }
      made = czProofMove(&t, 2);
      czProofLook(&t, 0); // everything is plain now, behind the same numbers
      for (int i = 0; i < 2; i++) {
        czProofPut(&t, i, 2, 0, 0);
        id<MTLComputeCommandEncoder> e = [t.cb computeCommandEncoder];
        czProofRun(&t, e, CZ_MOST, &t.number[i][0][0], 1, t.image[i ? 1 : t.now], nil, 3, 0, 0);
        [e endEncoding];
      }
      czProofLook(&t, 0);
      // the last time only one of the two was changed: that must be noticed
      made = czProofMove(&t, 0) && made;
      czProofLook(&t, 0);
      for (int i = 0; i < 2; i++) czProofPut(&t, i, 9, 2, 0);
      czProofLook(&t, 0);
      czProofPut(&t, 0, 8, 0, 1);
      czProofLook(&t, 1);
      [t.cb commit];
      [t.cb waitUntilCompleted];
      if (made && t.cb.status == MTLCommandBufferStatusCompleted) wrong = (int)count[0] + (count[1] ? 0 : 1000000);
    }
    if (wrong < 0)
      note("compression: %s\n", err.localizedDescription.UTF8String ?: "the test of R32 images could not run");
    return wrong;
  }
}

// ---------- start ----------

static BOOL czTested; // group 1 was right in czTest()

// On a background thread: looks at everything group 2 needs, tests it, and only then switches it on. Returns NO when
// group 1 may not be compressed either. When there is nothing to test with (older macOS), group 1 works as it always
// did.
static BOOL czPrepare(void) {
  @autoreleasepool {
    uint64_t start = czNanos();
    if (@available(macOS 26.0, *)) {
      id<MTLDevice> device = MTLCreateSystemDefaultDevice(); // stays for ever
      if (!device || !(czCan(device) & CZ_WRITTEN) ||
          ![device respondsToSelector:@selector(newTextureViewPoolWithDescriptor:error:)]) {
        note("compression: this chip or macOS is not known, 32-bit images stay as they are\n");
        return YES;
      }
      // the last 96 are for the tests (60 and 12)
      MTLResourceViewPoolDescriptor *p = [[MTLResourceViewPoolDescriptor alloc] init];
      p.resourceViewCount = CZ_SLOTS + 96;
      czPool = [device newTextureViewPoolWithDescriptor:p error:NULL];
      [p release];
      MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:16
                                                                                  height:16
                                                                               mipmapped:NO];
      d.storageMode = MTLStorageModePrivate;
      d.usage = 7;
      czDevice = device;
      czQueue = [device newCommandQueue];
      id<MTLTexture> t = [[device newTextureWithDescriptor:d] autorelease];
      id<MTLCommandBuffer> cb = [czQueue commandBuffer];
      if (!czPool || !t || !cb) {
        note("compression: no slots, 32-bit images stay as they are\n");
        return YES;
      }
      czFirstNumber = [(id<MTLResourceViewPool>)czPool baseResourceID]._impl;
      if ([(id<MTLTextureViewPool>)czPool setTextureView:t atIndex:CZ_SLOTS + 95]._impl !=
          czFirstNumber + CZ_SLOTS + 95) {
        note("compression: the slots have no numbers in a row, 32-bit images stay as they are\n");
        return YES;
      }
      MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor renderPassDescriptor];
      r.colorAttachments[0].texture = t;
      r.colorAttachments[0].loadAction = MTLLoadActionClear;
      r.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:r];
      czRenderClass = object_getClass(e);
      [e endEncoding];
      e = [cb computeCommandEncoder];
      czComputeClass = object_getClass(e);
      [e endEncoding];
      e = [cb blitCommandEncoder];
      czBlitClass = object_getClass(e);
      [e endEncoding];
      czBufferClass = object_getClass(cb);
      Class image = object_getClass(t);
      [cb commit];
      SEL view = @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:);
      BOOL ok = czHook(image, view, "@68@0:8Q16Q24{_NSRange=QQ}32{_NSRange=QQ}48{?=CCCC}64", NULL, NULL, NO);
      ok = czHook(image, @selector(gpuResourceID), "{MTLResourceID=Q}16@0:8", NULL, NULL, NO) && ok;
      ok = czHook(czBufferClass, @selector(commit), "v16@0:8", NULL, NULL, NO) && ok;
      ok = czHook(object_getClass(czQueue), @selector(commandBuffer), "@16@0:8", NULL, NULL, NO) && ok;
      for (size_t i = 0; i < sizeof czHooks / sizeof *czHooks; i++)
        ok = czHook(*czHooks[i].owner, sel_registerName(czHooks[i].name), czHooks[i].types, NULL, NULL, NO) && ok;
      if (!ok) {
        note("compression: 32-bit images stay as they are\n");
        return YES;
      }
      int first = 0, wrong = czTest(&first);
      czTested = wrong >= 0 && !first;
      double took = (czNanos() - start) / 1e6;
      if (wrong) {
        note(
            "compression: test NOT passed (%d wrong, %d of them in other formats, %.0f ms), %s images stay as they are\n",
            wrong, first, took, first ? "all" : "32-bit");
        return first == 0;
      }
      if (!czKnown) {
        note("compression: test passed, but this version of DXMT is not known, 32-bit images stay as they are\n");
        return YES;
      }
      czOrdinary = class_getMethodImplementation(image, @selector(release)) ==
                   class_getMethodImplementation(NSObject.class, @selector(release));
      if (!featureOn("compression-trial") || !czOrdinary) atomic_store(&czTrialsOff, 1);
      for (int i = 0; i < CZ_SLOTS; i++) czFree[i] = i;
      czFreeCount = CZ_SLOTS;
      compressionOwnQueue(czQueue);
      czHook(image, view, NULL, (IMP)czNewViewHook, &czRealNewView, YES);
      czHook(image, @selector(gpuResourceID), NULL, (IMP)czNumberHook, &czRealNumber, YES);
      czHook(czBufferClass, @selector(commit), NULL, (IMP)czCommitHook, &czRealCommit, YES);
      czHook(object_getClass(czQueue), @selector(commandBuffer), NULL, (IMP)czBufferHook, &czRealBuffer, YES);
      atomic_store(&czReady, 1);
      note("compression: test passed in %.0f ms, 32-bit images are compressed too (%d kinds left out)\n", took,
           czUnsafeCount);
    } else note("compression: 32-bit images need macOS 26\n");
    return YES;
  }
}

// A step of its own, so that the others do not wait for it: the first start after an update has to translate its
// shaders, which takes a quarter of a second.
static void czPrepareR32(void) {
  if (!czRealListener || !atomic_load(&czReady)) return;
  if (!czOrdinary) {
    note("compression: R32 images stay plain, images are counted in another way on this macOS\n");
    return;
  }
  uint64_t start = czNanos();
  int wrong = czTestR32();
  atomic_store(&czR32, !wrong);
  if (wrong) note("compression: test of R32 images NOT passed (%d wrong), they stay plain\n", wrong);
  else
    note(
        "compression: test of R32 images passed in %.0f ms, they are compressed until a shader with atomic operations on images arrives\n",
        (czNanos() - start) / 1e6);
}

// All of it on a new chip. A line for each decision: people send us these logs. (None may end like "the whole part does
// nothing", the app would take that for the switch "graphics".)
static void czStartNew(id<MTLDevice> device, BOOL all) {
  czNew = YES;
  int can = czCan(device), found = 0, at = 0;
  if (!can || !czGuardCopies()) return;
  // the file says how many pixels were wrong, on which chip, macOS and build, and in the next line where
  char old[500], name[200];
  size_t n = snprintf(name, sizeof name, "%s\n", chipSignature(device).UTF8String);
  BOOL known = readText("compression-test.txt", old, sizeof old) && sscanf(old, "%d %n", &found, &at) == 1 &&
               !strncmp(old + at, name, n);
  if (known && found) {
    note("compression: is off, an earlier start found %d wrong pixels %s\n", found, old + at + n);
    return;
  }
  if (!known) { // what compression.txt says was found out on another chip, macOS or build
    pthread_mutex_lock(&czGate);
    czUnsafeCount = 0;
    memset(czSpeed, 0, sizeof czSpeed);
    for (int l = 0; l < CZ_LAYOUTS; l++) atomic_store(&czSlower[l], 0);
    pthread_mutex_unlock(&czGate);
    czSaveFile();
    note("compression: first start of this build on this chip and macOS, nothing is compressed before the long test\n");
  }
  uint64_t start = czNanos();
  CzResult r = czTestPairs(device, known ? CZ_SHORT : CZ_LONG, can & CZ_WRITTEN);
  if (r.wrong < 0) {
    note("compression: is off, the test could not run\n");
    return;
  }
  snprintf(old, sizeof old, "%d %s%s", r.wrong, name, r.where);
  if (r.wrong || !known) writeText("compression-test.txt", old);
  if (r.wrong) {
    note("compression: is off, the test found %d wrong pixels %s\n", r.wrong, r.where);
    return;
  }
  note("compression: %s test passed, %d rounds in %.0f ms%s. Images that are only drawn are compressed from now on\n",
       known ? "short" : "long", r.rounds, (czNanos() - start) / 1e6,
       r.layout == 2 ? " (a look through another layout shows no damage here)" : "");
  atomic_store(&czHold, 0);
  if (!(can & CZ_WRITTEN)) return;
  if (!all || !chipMacOS(26)) note("compression: images that shaders may write need macOS 26 and stay as they are\n");
  else if (!czPrepare()) atomic_store(&czHold, 1); // wrong pixels in formats of group 1: nothing at all
  else if (czTested) {
    atomic_store(&czWrites, 1);
    czPrepareR32();
  }
}

static void compressionStart(void) { // when the library is loaded
  if (!isGame() || !featureOn("compression")) return;
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *name = _dyld_get_image_name(i), *base = name ? strrchr(name, '/') : NULL;
    if (!base || strcmp(base, "/winemetal_real.so")) continue;
    const struct mach_header_64 *head = (const struct mach_header_64 *)_dyld_get_image_header(i);
    unsigned long size = 0;
    uint8_t *code = getsegmentdata(head, "__TEXT", &size);
    if (code) {
      czLayerStart = (uintptr_t)code;
      czLayerEnd = czLayerStart + size;
    }
    // DXMT 0.81 of Petit Mac 0.2.5. Group 2 relies on when it makes views and which calls get images
    static const uint8_t build[16] = {0x5A, 0x8B, 0xF9, 0xF8, 0x3E, 0xAB, 0x35, 0x3C,
                                      0xA3, 0xBB, 0x7E, 0x88, 0xDE, 0xE0, 0x90, 0x76};
    const struct load_command *c = (const void *)(head + 1);
    for (uint32_t k = 0; k < head->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize))
      if (c->cmd == LC_UUID) czKnown = !memcmp(((const struct uuid_command *)c)->uuid, build, 16);
#ifdef CZ_ANYBUILD // my thread tests use a stand-in for DXMT
    czKnown = YES;
#endif
  }
  if (!czLayerStart) return;
  const char *home = getenv("HOME");
  BOOL all = home && featureOn("compression-all");
  if (all) {
    char dir[1024];
    snprintf(dir, sizeof dir, "%s/Library/Application Support/Petit Boost", home);
    mkdir(dir, 0755);
    snprintf(czFile, sizeof czFile, "%s/compression.txt", dir);
    czLoadFile();
  }
  // Metal makes objects of another class
  if (all && czKnown && featureOn("compression-r32")) @autoreleasepool {
      id l = [[[NSClassFromString(@"MTLSharedEventListener") alloc] init] autorelease];
      czHook(object_getClass(l), @selector(init), "@16@0:8", (IMP)czListenerHook, &czRealListener, YES);
    }
  // never on a thread of the game
  atomic_store(&czHold, 1);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice(); // stays for ever
    if (device && chipIsNew(device)) {
      @autoreleasepool {
        czStartNew(device, all);
      }
      return;
    }
    if (czGuardCopies() && (!all || czPrepare())) atomic_store(&czHold, 0);
    czPrepareR32();
  });
}

static void compressionDevice(id<MTLDevice> device) { // before the first image
  if (!czLayerStart || czRealNewTexture) return;
  int can = czCan(device);
  if (!can) {
    note("compression: is off, %s would not compress more images than it does\n", device.name.UTF8String);
    return;
  }
  czNew = chipIsNew(device);
  if (can == CZ_DRAWN)
    note("compression: this chip can't compress images that shaders may write, they stay as they are\n");
  if (czRealListener && (can & CZ_WRITTEN)) czWatchSteps(device);
  if (czHook(object_getClass(device), @selector(newTextureWithDescriptor:), "@24@0:8@16", (IMP)czNewTextureHook,
             &czRealNewTexture, YES))
    note("active on %s\n", device.name.UTF8String);
}

#pragma clang diagnostic pop
