// swaps.h: faster versions of single shaders of the game. A module of Petit Boost.
//
// Why: Metal's compiler translates the game's shaders well, but it has to do exactly what they say. A person who knows
// what a shader is for can often get the same picture with less work. This file puts such versions in the place of the
// originals, one shader at a time. The versions are the files in Sources/GameLibrary/Shaders. The build turns them into
// C text (Tools/shaders.py), so they travel inside this library:
//   <name>.metal   a whole shader, written anew in Metal. First line: "// replaces <full name of the game's shader>".
//   Metal compiles it in the
//                  background while the game runs. Until then, and if anything goes wrong, the original draws: nothing
//                  ever waits for it.
//   <name>.patch   exchanges some lines in the text form of a shader (LLVM 15 text, as DXMT writes it). First line: ";
//   patches <full name>".
//                  gpu_fix.h applies it before Metal sees the shader for the first time, so it works from the first
//                  picture on.
// No shader of the game is in here: DXMT names each one after its fingerprint, and only this name is written down. When
// an update of the game changes a shader, its name changes too, and the file for it simply does nothing any more. The
// same holds for another version of DXMT.
//
// How a .metal file gets in: DXMT asks Metal for a program ("pipeline") made of a vertex and a pixel shader. If one of
// them has a faster version, a twin of the program is made with it. DXMT keeps its own program and never learns about
// the twin; only at the last moment, when it hands the program to the graphics chip (setRenderPipelineState:,
// setComputePipelineState:), the twin goes there instead. So this file must be the one closest to Metal: corner.h and
// smooth.h compare DXMT's programs, and have to install their hooks after this one.
//
// Uses from petit_boost.m: note(), isGame(), featureOn(). Uses from gpu_fix.h: the way in for patches, and its check
// that this is the DXMT we know. Hidden switches, for comparisons: "swaps" (all of this), "swap-<name>" (one file).

#define PETIT_SWAPS 1
#include <pthread.h>

typedef struct {
  const char *old, *now;
} SwapsLines;

typedef struct {
  const char *name, *shader; // of the file, of the game's shader (in full)
  // .metal: its text; may sums ignore infinite numbers and those that are not numbers?
  const char *source;
  int fast;
  int many;
  const SwapsLines *lines; // .patch: what is exchanged
  // is it wanted | 0 not needed yet, 1 in use, 2 does not work | .metal: the faster shader, once compiled; .patch: the
  // shader without the patch
  BOOL on;
  _Atomic int state;
  id function;
} SwapsFile;
#if __has_include("swaps_files.h")
#include "swaps_files.h" // made by Tools/shaders.py: swapsCommon, swapsFiles, SWAPS_FILES
#else
#define SWAPS_FILES 0
static const char swapsCommon[] = "";
static SwapsFile swapsFiles[1];
#endif

static void swapsFail(SwapsFile *f, const char *why) { // says it once; the original stays in place
  if (atomic_exchange(&f->state, 2) != 2) note("swaps: %s is not used: %.*s\n", f->name, (int)strcspn(why, "\n"), why);
}

static void swapsWorks(SwapsFile *f) {
  int none = 0;
  if (atomic_compare_exchange_strong(&f->state, &none, 1)) note("swaps: %s is in use\n", f->name);
}

// ---------- .patch: called by gpu_fix.h, on any thread ----------
static const void *swapsPatchFor(const char *shader) {
  for (int i = 0; i < SWAPS_FILES; i++) {
    SwapsFile *f = &swapsFiles[i];
    if (f->on && f->many && !strcmp(f->shader, shader) && atomic_load(&f->state) != 2) return f;
  }
  return NULL;
}

// Every old text must be there exactly once, else the shader is not the one the patch was written for. All of them are
// looked up in the text as DXMT wrote it, so the order of the blocks does not matter, and no block can hit what another
// one has just written.
static char *swapsPatch(const void *patch, const char *text) {
  const SwapsFile *f = patch;
  size_t size = strlen(text) + 1;

  struct Cut {
    const char *from, *to, *now;
  } *cut = calloc((size_t)f->many, sizeof *cut);

  if (!cut) return NULL;
  for (int i = 0; i < f->many; i++) {
    const char *old = f->lines[i].old, *at = strstr(text, old);
    int k = i;
    if (!*old || !at || strstr(at + 1, old)) {
      free(cut);
      return NULL;
    }
    for (; k > 0 && cut[k - 1].from > at; k--) cut[k] = cut[k - 1]; // sorted by place
    cut[k] = (struct Cut){at, at + strlen(old), f->lines[i].now};
    size += strlen(f->lines[i].now);
  }
  char *new = malloc(size), *to = new;
  const char *from = text;
  for (int i = 0; new && i < f->many; i++) {
    // two blocks want the same line
    if (cut[i].from < from) {
      free(new);
      new = NULL;
      break;
    }
    memcpy(to, from, cut[i].from - from);
    to += cut[i].from - from;
    to = stpcpy(to, cut[i].now);
    from = cut[i].to;
  }
  if (new) strcpy(to, from);
  free(cut);
  return new;
}

static BOOL swapsPatched(const void *patch, const char *problem, id patched, id unpatched) {
  static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;
  SwapsFile *f = (SwapsFile *)patch;
  if (problem) {
    swapsFail(f, problem);
    return NO;
  }
  NSString *name = [[NSString alloc] initWithUTF8String:f->shader];
  id<MTLFunction> new = [ patched newFunctionWithName : name ], old = [ unpatched newFunctionWithName : name ];
  [name release];
  BOOL fine = new && old &&new.functionType == old.functionType;
  [new release];
  // the old one: see swapsRescued
  if (fine) {
    pthread_mutex_lock(&one);
    if (!f->function) f->function = [old retain];
    pthread_mutex_unlock(&one);
    swapsWorks(f);
  } else swapsFail(f, "the shader is gone");
  [old release];
  return fine;
}

// ---------- which program has a twin? ----------
// Asked for every change of program, thousands of times per frame, so without a lock: a table that is only read there.
// Those who write take turns. A place in the table is free (0), taken, or was taken once (1): then the search for
// others goes on behind it.
#define SWAPS_PLACES 4096 // a power of two
// no search is longer: places that were taken once can pile up, and must never make a change of program slow. No place
// this near: the program keeps the original
#define SWAPS_NEAR 32

static struct {
  _Atomic uintptr_t pipe, twin;
} swapsTable[SWAPS_PLACES];

static _Atomic int swapsCount;
static pthread_mutex_t swapsLock = PTHREAD_MUTEX_INITIALIZER;

static inline uint32_t swapsPlace(uintptr_t p, uint32_t step) {
  return (((uint32_t)(p >> 4) * 2654435761u >> 20) + step) % SWAPS_PLACES;
}

static inline id swapsTwin(id pipe) {
  if (!atomic_load_explicit(&swapsCount, memory_order_relaxed)) return pipe;
  for (uint32_t k = 0; k < SWAPS_NEAR; k++) {
    uint32_t i = swapsPlace((uintptr_t)pipe, k);
    uintptr_t p = atomic_load_explicit(&swapsTable[i].pipe, memory_order_acquire);
    if (!p) break;
    if (p != (uintptr_t)pipe) continue;
    if (!trialsMay(TRIALS_SWAPS)) return pipe;
    trialsUsed(TRIALS_SWAPS);
    return (id)atomic_load_explicit(&swapsTable[i].twin, memory_order_relaxed);
  }
  return pipe;
}

static BOOL swapsAdd(id pipe, id twin) {
  BOOL done = NO;
  pthread_mutex_lock(&swapsLock);
  if (atomic_load(&swapsCount) < SWAPS_PLACES / 2)
    for (uint32_t k = 0; k < SWAPS_NEAR && !done; k++) {
      uint32_t i = swapsPlace((uintptr_t)pipe, k);
      if (atomic_load(&swapsTable[i].pipe) > 1) continue;
      // the twin first, so nobody finds a place without one
      atomic_store(&swapsTable[i].twin, (uintptr_t)twin);
      atomic_store_explicit(&swapsTable[i].pipe, (uintptr_t)pipe, memory_order_release);
      atomic_fetch_add(&swapsCount, 1);
      done = YES;
    }
  pthread_mutex_unlock(&swapsLock);
  return done;
}

static void swapsForget(uintptr_t pipe) {
  pthread_mutex_lock(&swapsLock);
  for (uint32_t k = 0; k < SWAPS_NEAR; k++) {
    uint32_t i = swapsPlace(pipe, k);
    uintptr_t p = atomic_load(&swapsTable[i].pipe);
    if (!p) break;
    if (p != pipe) continue;
    atomic_store(&swapsTable[i].pipe, 1);
    atomic_fetch_sub(&swapsCount, 1);
    // nothing behind it: free again, and so are those before it that only pointed here
    if (!atomic_load(&swapsTable[(i + 1) % SWAPS_PLACES].pipe))
      for (; atomic_load(&swapsTable[i].pipe) == 1; i = (i + SWAPS_PLACES - 1) % SWAPS_PLACES)
        atomic_store(&swapsTable[i].pipe, 0);
    break;
  }
  pthread_mutex_unlock(&swapsLock);
}

// Hangs on DXMT's program and goes with it. Then the place in the table is given back before another program can get
// the same address.
@interface PetitSwapsTwin : NSObject {
@public
  id pipe, twin;
}
@end // pipe: only its address, not kept alive
@implementation PetitSwapsTwin

- (void)dealloc {
  swapsForget((uintptr_t)pipe);
  [twin release];
  [super dealloc];
}

@end

// ---------- .metal: the twins, made one after the other on a queue of our own ----------
typedef id (*SwapsNewRender)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, void *, NSError **);
typedef id (*SwapsNewCompute)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, void *, NSError **);
typedef void (*SwapsSet)(id, SEL, id);
static SwapsNewRender swapsRealRender;
static SwapsNewCompute swapsRealCompute;
static SwapsSet swapsRealSetRender, swapsRealSetCompute;
static id<MTLDevice> swapsGpu;
static dispatch_queue_t swapsQueue;
static char swapsKey;

// is there a faster version of this shader? Names are compared in full
static SwapsFile *swapsFor(id<MTLFunction> f, BOOL patch) {
  const char *name = f.name.UTF8String;
  for (int i = 0; name && i < SWAPS_FILES; i++) {
    SwapsFile *x = &swapsFiles[i];
    if (x->on && (patch ? x->many && x->function : x->source && atomic_load(&x->state) != 2) &&
        !strcmp(x->shader, name))
      return x;
  }
  return NULL;
}

// the first time it is needed; nil: does not work. Only on our queue
static id<MTLFunction> swapsCompile(SwapsFile *f, id<MTLFunction> old) {
  if (!f || f->function || atomic_load(&f->state) == 2) return f ? f->function : nil;
  NSString *text = [[NSString stringWithUTF8String:swapsCommon]
      stringByAppendingFormat:@"\n#line 1 \"%s.metal\"\n%@", f->name, [NSString stringWithUTF8String:f->source]];
  // else [[position, invariant]] of a vertex shader is ignored
  MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
  NSError *e = nil;
  o.languageVersion = MTLLanguageVersion3_1;
  o.preserveInvariance = YES;
  if (@available(macOS 15.0, *)) {
    o.languageVersion = MTLLanguageVersion3_2;
    o.mathMode = f->fast ? MTLMathModeFast : MTLMathModeRelaxed;
  } else o.fastMathEnabled = f->fast != 0;
  id<MTLLibrary> l = [swapsGpu newLibraryWithSource:text options:o error:&e];
  if (!l) {
    swapsFail(f, e.localizedDescription.UTF8String ?: "it does not compile");
    return nil;
  }
  id<MTLFunction> new = [ l newFunctionWithName : old.name ];
  [l release];
  if (!new || new.functionType != old.functionType) {
    swapsFail(f, "it holds another kind of shader");
    [new release];
    return nil;
  }
  return f->function = new;
}

// wish: a copy of DXMT's wish list; a: file for the pixel or compute shader, b: for the vertex shader
static void swapsMake(id pipe, id wish, SwapsFile *a, SwapsFile *b) {
  if (objc_getAssociatedObject(pipe, &swapsKey)) return;
  id twin = nil;
  NSError *e = nil;
  if ([wish isKindOfClass:MTLComputePipelineDescriptor.class]) {
    MTLComputePipelineDescriptor *d = wish;
    id<MTLFunction> f = swapsCompile(a, d.computeFunction);
    if (!f) return;
    d.computeFunction = f;
    d.binaryArchives = nil;
    d.label = [NSString stringWithFormat:@"swap:%s", a->name];
    twin = swapsRealCompute(swapsGpu, @selector(newComputePipelineStateWithDescriptor:options:reflection:error:), d,
                            MTLPipelineOptionNone, NULL, &e);
    // DXMT writes the size of a group into its shaders
    if (twin && [twin maxTotalThreadsPerThreadgroup] < [pipe maxTotalThreadsPerThreadgroup]) {
      swapsFail(a, "its groups are too small");
      [twin release];
      return;
    }
  } else {
    MTLRenderPipelineDescriptor *d = wish;
    id<MTLFunction> f = a ? swapsCompile(a, d.fragmentFunction) : nil, v = b ? swapsCompile(b, d.vertexFunction) : nil;
    if (!f && !v) return;
    if (f) d.fragmentFunction = f;
    else a = NULL;
    if (v) d.vertexFunction = v;
    else b = NULL;
    d.binaryArchives = nil;
    d.label = [NSString stringWithFormat:@"swap:%s%s%s", (a ?: b)->name, a && b ? "+" : "", a && b ? b->name : ""];
    twin = swapsRealRender(swapsGpu, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:), d,
                           MTLPipelineOptionNone, NULL, &e);
  }
  if (!twin) {
    swapsFail(a ?: b, e.localizedDescription.UTF8String ?: "Metal does not make the program");
    return;
  }
  PetitSwapsTwin *t = [[PetitSwapsTwin alloc] init];
  t->twin = twin;
  if (swapsAdd(pipe, twin)) {
    t->pipe = pipe;
    objc_setAssociatedObject(pipe, &swapsKey, t, OBJC_ASSOCIATION_RETAIN);
    if (a) swapsWorks(a);
    if (b) swapsWorks(b);
  }
  [t release];
}

static void swapsLater(id pipe, id descriptor, SwapsFile *a, SwapsFile *b) { // DXMT goes on at once
  id wish = [descriptor copy]; // the block keeps the program and the copy until the twin is made
  dispatch_async(swapsQueue, ^{
    @autoreleasepool {
      @try {
        swapsMake(pipe, wish, a, b);
      } @catch (NSException *x) { swapsFail(a ?: b, x.reason.UTF8String ?: "an exception"); }
    }
  });
  [wish release];
}

// A patched shader was fine as a library, but Metal cannot make a program with it: once more with the shader as it was.
// The patch is not used again. (DXMT v0.81 never asks "only if you have it in store", where nil would be no failure.)
static void swapsRescued(SwapsFile *a, SwapsFile *b, NSError **e) {
  if (e) *e = nil;
  if (a) swapsFail(a, "Metal does not make a program with it");
  if (b) swapsFail(b, "Metal does not make a program with it");
}

static id swapsNewRender(id gpu, SEL s, MTLRenderPipelineDescriptor *d, MTLPipelineOption o, void *r, NSError **e) {
  id p = swapsRealRender(gpu, s, d, o, r, e);
  if (!p && o & MTLPipelineOptionFailOnBinaryArchiveMiss) return p;
  SwapsFile *a = swapsFor(d.fragmentFunction, !p), *b = swapsFor(d.vertexFunction, !p);
  if (!a && !b) return p;
  if (p) {
    swapsLater(p, d, a, b);
    return p;
  }
  MTLRenderPipelineDescriptor *old = [d copy];
  if (a) old.fragmentFunction = a->function;
  if (b) old.vertexFunction = b->function;
  p = swapsRealRender(gpu, s, old, o, r, e);
  [old release];
  if (p) swapsRescued(a, b, e);
  return p;
}

static id swapsNewCompute(id gpu, SEL s, MTLComputePipelineDescriptor *d, MTLPipelineOption o, void *r, NSError **e) {
  id p = swapsRealCompute(gpu, s, d, o, r, e);
  if (!p && o & MTLPipelineOptionFailOnBinaryArchiveMiss) return p;
  SwapsFile *a = swapsFor(d.computeFunction, !p);
  if (!a) return p;
  if (p) {
    swapsLater(p, d, a, NULL);
    return p;
  }
  MTLComputePipelineDescriptor *old = [d copy];
  old.computeFunction = a->function;
  p = swapsRealCompute(gpu, s, old, o, r, e);
  [old release];
  if (p) swapsRescued(a, NULL, e);
  return p;
}

static void swapsSetRender(id e, SEL s, id pipe) {
  __attribute__((musttail)) return swapsRealSetRender(e, s, swapsTwin(pipe));
}

static void swapsSetCompute(id e, SEL s, id pipe) {
  __attribute__((musttail)) return swapsRealSetCompute(e, s, swapsTwin(pipe));
}

// ---------- what petit_boost.m calls ----------
static void swapsStart(void) { // when DXMT is loaded, before gpu_fixStart()
  if (!isGame() || !featureOn("swaps")) return;
  char name[120];
  int shaders = 0, patches = 0;
  for (int i = 0; i < SWAPS_FILES; i++) {
    SwapsFile *f = &swapsFiles[i];
    snprintf(name, sizeof name, "swap-%s", f->name);
    f->on = featureOn(name);
    if (f->on && f->source) shaders++;
    if (f->on && f->many) patches++;
  }
  gpu_fixTools = shaders || patches;
  if (patches) {
    gpu_fixPatch = swapsPatch;
    gpu_fixPatched = swapsPatched;
    gpu_fixPatchFor = swapsPatchFor;
  }
  if (gpu_fixTools) note("swaps: %d shaders and %d patches ready\n", shaders, patches);
}

// once, when Metal is ready; before cornerDevice(), smoothDevice() and hookTiming()
static void swapsDevice(id<MTLDevice> gpu) {
  @autoreleasepool {
    BOOL any = NO;
    for (int i = 0; i < SWAPS_FILES; i++) any |= swapsFiles[i].on;
    if (!any || !gf.from || swapsGpu) return; // gf.from: this is the DXMT the files were written for
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:16
                                                                                height:16
                                                                             mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModePrivate;
    id<MTLTexture> to = [[gpu newTextureWithDescriptor:t] autorelease];
    MTLRenderPassDescriptor *a = [MTLRenderPassDescriptor renderPassDescriptor];
    a.colorAttachments[0].texture = to;
    a.colorAttachments[0].loadAction = MTLLoadActionClear;
    // never sent to the chip, only asked for their classes
    id<MTLCommandBuffer> b = [[[gpu newCommandQueue] autorelease] commandBuffer];
    id c = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    [c endEncoding];
    id r = [b renderCommandEncoderWithDescriptor:a];
    [r endEncoding];

    // all of them, or none if one is not as expected
    struct {
      Class c;
      SEL s;
      const char *types;
      IMP to;
      void *was;
    } h[] = {{object_getClass(r), @selector(setRenderPipelineState:), "v24@0:8@16", (IMP)swapsSetRender,
              &swapsRealSetRender},
             {object_getClass(c), @selector(setComputePipelineState:), "v24@0:8@16", (IMP)swapsSetCompute,
              &swapsRealSetCompute},
             {object_getClass(gpu), @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:),
              "@48@0:8@16Q24^@32^@40", (IMP)swapsNewRender, &swapsRealRender},
             {object_getClass(gpu), @selector(newComputePipelineStateWithDescriptor:options:reflection:error:),
              "@48@0:8@16Q24^@32^@40", (IMP)swapsNewCompute, &swapsRealCompute}};

    for (int install = 0; install < 2; install++)
      for (size_t i = 0; i < sizeof h / sizeof *h; i++) {
        Method m = h[i].c ? class_getInstanceMethod(h[i].c, h[i].s) : NULL;
        if (!install) {
          if (!m || strcmp(method_getTypeEncoding(m) ?: "", h[i].types)) {
            note("swaps: this macOS version is different, only the patches work\n");
            return;
          }
          continue;
        }
        if (!i) {
          swapsGpu = [gpu retain];
          swapsQueue = dispatch_queue_create(
              "petit swaps", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        }
        // the original first, so no call can arrive without one to go to
        IMP was = method_getImplementation(m);
        *(IMP *)h[i].was = was;
        atomic_thread_fence(memory_order_seq_cst);
        // compression.h may hook the same method at this very moment
        if (!class_addMethod(h[i].c, h[i].s, h[i].to, h[i].types)) {
          IMP before = method_setImplementation(class_getInstanceMethod(h[i].c, h[i].s), h[i].to);
          if (before != was) *(IMP *)h[i].was = before;
        }
      }
  }
}
