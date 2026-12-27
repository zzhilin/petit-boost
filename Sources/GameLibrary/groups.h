// groups.h: the game's depth of field and its depth pyramid in bigger groups of threads. Hidden switch "groups" (part
// of "graphics"), on unless there is a file off-groups.
//
// The chip starts about one group of threads per clock, whatever the group does. The ten jobs that blur what is out of
// focus work in groups of 64 threads: 57,600 groups for 2560x1440 pixels, 0.04 ms for a job that does nothing at all,
// and the game runs them in every frame, also when everything is sharp. With 256 or 512 threads per group the start
// costs almost nothing. A bigger group also has room to share work: neighbours use each other's running minimum or sum,
// and one read of four pixels serves four threads. Nine of the ten jobs are written anew that way. Not one bit of the
// result changes. Outside the game, at 5K: nothing blurred 0.49 -> 0.23 ms, blurred background 0.94 -> 0.55 ms,
// background and foreground 1.17 -> 0.73 ms. The depth pyramid (one tile of 8x8 pixels per group, 131,586 groups: the
// game makes it 4096x2048 for a picture of 5120x2880) gets four tiles per group: 0.27 -> 0.24 ms, or 0.22 -> 0.20 if
// its image is compressed. The rest of that time goes to memory.
//
// The shaders are in groups_files.h. Their size is not part of a shader's inputs, so a normal
// exchange of shaders (swaps.h) is not enough: DXMT hands the number and the size of the groups to Metal, and both have
// to be changed.
//   - When DXMT asks Metal for one of the ten programs, found by its full name, a twin is compiled in the background.
//     Nothing waits for it.
//   - When DXMT starts the job, the twin goes to the chip with its own number of groups. DXMT's program is put back
//     right after that.
//   - The original does the job if the picture cannot be divided into the bigger groups, if the job is not as expected,
//     if a shader that relies on a sampler for the nearest pixel gets another one, or if a detail bias asks for a
//     smaller picture of an image. After an update of the game with other shaders this file does nothing.

// groups of w x h threads do the work of coverW x coverH threads of the original, which came in groups of wasW x wasH.
// part: the groups are a list, and the last one may be smaller. sampler, bias: places in table 1. Only a bias: any
// sampler will do
typedef struct {
  const char *name, *shader;
  int w, h, coverW, coverH, wasW, wasH, part, sampler, bias;
  const char *source;
} GroupsFile;

#include "groups_files.h"

enum { GROUPS_FILES = sizeof groupsFiles / sizeof *groupsFiles, GROUPS_SAMPLERS = 128 };

// pipe is written last. Both are kept for good: then no other program can get the same address
static struct {
  _Atomic int asked;
  _Atomic(id) pipe;
  id twin;
} groupsTwins[GROUPS_FILES];

// samplers that take the nearest pixel and stop at the edge, as shaders see them
static _Atomic uint64_t groupsNearest[GROUPS_SAMPLERS];

// the open encoder of this thread
static _Thread_local struct {
  id encoder, pipe, table;
  NSUInteger offset;
  int file;
} groupsNow;

static id (*groupsRealNew)(id, SEL, id, NSUInteger, void *, NSError **),
    (*groupsRealSampler)(id, SEL, MTLSamplerDescriptor *);
static void (*groupsRealSet)(id, SEL, id);
static void (*groupsRealBuffer)(id, SEL, id, NSUInteger, NSUInteger),
    (*groupsRealOffset)(id, SEL, NSUInteger, NSUInteger), (*groupsRealRun)(id, SEL, MTLSize, MTLSize),
    (*groupsRealThreads)(id, SEL, MTLSize, MTLSize);

static void groupsMake(int i, id pipe) {
  @autoreleasepool { // in the background
    GroupsFile *f = &groupsFiles[i];
    NSError *e = nil;
    const char *problem = NULL;
    id<MTLDevice> gpu = [(id<MTLComputePipelineState>)pipe device];
    MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
    o.languageVersion = MTLLanguageVersion3_1;
    if (@available(macOS 15.0, *)) {
      o.languageVersion = MTLLanguageVersion3_2;
      o.mathMode = MTLMathModeRelaxed;
    } else o.fastMathEnabled = NO;
    id<MTLLibrary> l =
        [[gpu newLibraryWithSource:[NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n%s",
                                                              f->source]
                           options:o
                             error:&e] autorelease];
    id<MTLFunction> fn = [[l newFunctionWithName:@(f->shader)] autorelease];
    id<MTLComputePipelineState> twin = fn ? [gpu newComputePipelineStateWithFunction:fn error:&e] : nil;
    if (!twin) problem = e.localizedDescription.UTF8String ?: "it does not compile";
    else if (twin.threadExecutionWidth != 32 || twin.maxTotalThreadsPerThreadgroup < (NSUInteger)(f->w * f->h))
      problem = "this chip works in other groups";
    if (problem) {
      note("groups: %s is not used: %.*s\n", f->name, (int)strcspn(problem, "\n"), problem);
      [twin release];
      return;
    }
    groupsTwins[i].twin = twin;
    atomic_store_explicit(&groupsTwins[i].pipe, [pipe retain], memory_order_release);
    note("groups: %s is ready\n", f->name);
  }
}

static id groupsNew(id gpu, SEL s, MTLComputePipelineDescriptor *d, NSUInteger options, void *r, NSError **e) {
  id p = groupsRealNew(gpu, s, d, options, r, e);
  const char *name = p ? d.computeFunction.name.UTF8String : NULL;
  for (int i = 0; name && i < GROUPS_FILES; i++)
    if (!strcmp(name, groupsFiles[i].shader) && !atomic_exchange(&groupsTwins[i].asked, 1))
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ groupsMake(i, p); });
  return p;
}

static id groupsSampler(id gpu, SEL s, MTLSamplerDescriptor *d) {
  id<MTLSamplerState> p = groupsRealSampler(gpu, s, d);
  if (!p || !d.supportArgumentBuffers) return p;
  uint64_t me = [p gpuResourceID]._impl;
  BOOL fits = d.minFilter == MTLSamplerMinMagFilterNearest && d.magFilter == MTLSamplerMinMagFilterNearest &&
              d.sAddressMode == MTLSamplerAddressModeClampToEdge &&
              d.tAddressMode == MTLSamplerAddressModeClampToEdge && d.normalizedCoordinates && d.lodMinClamp <= 0;
  // the number may have belonged to another sampler that is gone
  for (int i = 0; me && i < GROUPS_SAMPLERS; i++) {
    uint64_t old = me;
    atomic_compare_exchange_strong(&groupsNearest[i], &old, 0);
  }
  for (int i = 0; me && fits && i < GROUPS_SAMPLERS; i++) {
    uint64_t none = 0;
    if (atomic_compare_exchange_strong(&groupsNearest[i], &none, me)) break;
  }
  return p;
}

static void groupsSet(id e, SEL s, id pipe) {
  if (groupsNow.encoder != e) {
    groupsNow.encoder = e;
    groupsNow.table = nil;
  }
  groupsNow.pipe = pipe;
  groupsNow.file = -1;
  for (int i = 0; i < GROUPS_FILES; i++)
    if (atomic_load_explicit(&groupsTwins[i].pipe, memory_order_acquire) == pipe && pipe) groupsNow.file = i;
  groupsRealSet(e, s, pipe);
}

static void groupsBuffer(id e, SEL s, id b, NSUInteger offset, NSUInteger n) {
  if (n == 1) {
    if (groupsNow.encoder != e) {
      groupsNow.encoder = e;
      groupsNow.file = -1;
    }
    groupsNow.table = b;
    groupsNow.offset = offset;
  }
  groupsRealBuffer(e, s, b, offset, n);
}

static void groupsOffset(id e, SEL s, NSUInteger offset, NSUInteger n) {
  if (n == 1 && groupsNow.encoder == e) groupsNow.offset = offset;
  groupsRealOffset(e, s, offset, n);
}

static BOOL groupsNearestThere(const GroupsFile *f) { // DXMT has filled the table before it opens the encoder
  const char *t = [(id<MTLBuffer>)groupsNow.table contents];
  if (!t) return NO;
  uint64_t sampler, bias;
  memcpy(&bias, t + groupsNow.offset + f->bias, 8);
  // these shaders only read the biggest picture of an image. A detail bias above 0 would ask for a smaller one
  if (f->sampler < 0) return (int32_t)bias <= 0;
  memcpy(&sampler, t + groupsNow.offset + f->sampler, 8);
  if (!sampler || (uint32_t)bias) return NO;
  for (int i = 0; i < GROUPS_SAMPLERS; i++)
    if (atomic_load_explicit(&groupsNearest[i], memory_order_relaxed) == sampler) return YES;
  return NO;
}

static void groupsTell(int i, BOOL used, NSUInteger x, NSUInteger y) { // once each: is it really used in this game?
  static _Atomic char told[GROUPS_FILES][2];
  if (atomic_load_explicit(&told[i][used], memory_order_relaxed) || atomic_exchange(&told[i][used], 1)) return;
  note(
      used
          ? "groups: %s is used, first for %lu x %lu threads\n"
          : "groups: %s stays as it is for a job of %lu x %lu threads: the size does not fit, or its sampler is another one\n",
      groupsFiles[i].name, (unsigned long)x, (unsigned long)y);
}

// depth.h: a program that does the first job of the depth pyramid with less memory traffic, or nil
static id depthPyramid(id e, id table, NSUInteger offset);
// depth.h: the original has just started a job of the pyramid. "before" is the program that has to come back
static void depthNotes(id e, id table, NSUInteger offset, id before);

static void groupsRun(id e, SEL s, MTLSize count, MTLSize size) {
  if (groupsNow.encoder == e && groupsNow.file >= 0) {
    const GroupsFile *f = &groupsFiles[groupsNow.file];
    NSUInteger x = count.width * size.width, y = count.height * size.height;
    BOOL whole = x % f->coverW == 0 && y % f->coverH == 0;
    if (size.width == (NSUInteger)f->wasW && size.height == (NSUInteger)f->wasH && size.depth == 1 &&
        count.depth == 1 && x && y && (whole || (f->part && y == (NSUInteger)f->coverH)) &&
        (f->bias < 0 || groupsNearestThere(f))) {
      groupsTell(groupsNow.file, YES, x, y);
      id own = strcmp(f->name, "0065") ? nil : depthPyramid(e, groupsNow.table, groupsNow.offset);
      groupsRealSet(e, @selector(setComputePipelineState:), own ?: groupsTwins[groupsNow.file].twin);
      if (whole) groupsRealRun(e, s, MTLSizeMake(x / f->coverW, y / f->coverH, 1), MTLSizeMake(f->w, f->h, 1));
      else
        groupsRealThreads(e, @selector(dispatchThreads:threadsPerThreadgroup:),
                          MTLSizeMake(x * f->w / f->coverW, f->h, 1), MTLSizeMake(f->w, f->h, 1));
      groupsRealSet(e, @selector(setComputePipelineState:), groupsNow.pipe);
      return;
    }
    groupsTell(groupsNow.file, NO, x, y);
    if (!strcmp(f->name, "0065")) {
      groupsRealRun(e, s, count, size);
      depthNotes(e, groupsNow.table, groupsNow.offset, groupsNow.pipe);
      return;
    }
  }
  groupsRealRun(e, s, count, size);
}

typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} GroupsHook;

static BOOL groupsSwap(const GroupsHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    if (!t || strcmp(t, h[i].types)) {
      note("groups: this macOS version is different (%s %s), doing nothing\n", h[i].name, t ?: "missing");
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

// as early as possible: the game may make its samplers before its first image
static BOOL groupsWatchSamplers(id<MTLDevice> gpu) {
  static dispatch_once_t once;
  static BOOL good;
  dispatch_once(&once, ^{
    const GroupsHook h = {object_getClass(gpu), "newSamplerStateWithDescriptor:", "@24@0:8@16", (IMP)groupsSampler,
                          &groupsRealSampler};
    good = groupsSwap(&h, 1);
  });
  return good;
}

// when the library is loaded, next to the other parts of "graphics". Without this call the two jobs that need a sampler
// may stay as they are
static void groupsStart(void) {
  if (isGame() && featureOn("groups"))
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        if (d) groupsWatchSamplers(d);
        [d release];
      }
    });
}

// once, when Metal is ready; before smooth.h, which must go on seeing DXMT's own programs and numbers
static void groupsDevice(id<MTLDevice> gpu) {
  @autoreleasepool {
    if (groupsRealRun || !isGame() || !featureOn("groups") || ![gpu supportsFamily:MTLGPUFamilyApple8] ||
        !groupsWatchSamplers(gpu))
      return;
    // never sent to the chip, only asked for its class
    id<MTLComputeCommandEncoder> c = [[[[gpu newCommandQueue] autorelease] commandBuffer]
        computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    [c endEncoding];
    Class k = object_getClass(c);
    const GroupsHook h[] = {
        {k, "setComputePipelineState:", "v24@0:8@16", (IMP)groupsSet, &groupsRealSet},
        {k, "setBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)groupsBuffer, &groupsRealBuffer},
        {k, "setBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)groupsOffset, &groupsRealOffset},
        // the last one: it starts everything
        {k, "dispatchThreadgroups:threadsPerThreadgroup:", "v64@0:8{?=QQQ}16{?=QQQ}40", (IMP)groupsRun, &groupsRealRun},
        {object_getClass(gpu), "newComputePipelineStateWithDescriptor:options:reflection:error:",
         "@48@0:8@16Q24^@32^@40", (IMP)groupsNew, &groupsRealNew}};
    // only called, not hooked
    Method m = class_getInstanceMethod(k, @selector(dispatchThreads:threadsPerThreadgroup:));
    if (!m || strcmp(method_getTypeEncoding(m) ?: "", h[3].types)) {
      note("groups: this macOS version is different (dispatchThreads), doing nothing\n");
      return;
    }
    *(IMP *)&groupsRealThreads = method_getImplementation(m);
    if (groupsSwap(h, sizeof h / sizeof *h)) note("groups: ready for %d shaders\n", GROUPS_FILES);
  }
}
