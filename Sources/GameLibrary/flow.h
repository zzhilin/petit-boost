// flow.h: long command buffers go to the graphics chip in smaller pieces. Switch "flow" (hidden), on unless there is a
// file off-flow.
//
// Counted from the start of the oldest command buffer that is not finished, Metal's driver hands at most 80 drawing
// steps to the chip (136 if that buffer alone has more than 80), and it only goes on when a whole command buffer is
// finished. DXMT puts most of a frame, about 71 steps, into one. So the chip gets just the first 8 steps of the next
// frame, is through with them in no time, and then has nothing to do until the driver has noticed the end of the last
// frame and sent the rest: 0.24 to 0.43 ms in every frame (seen in all recordings of the game where the chip is the
// limit, when such a frame is replayed, and in a test program that draws through Wine and DXMT). In smaller pieces the
// places come back in time and the chip never waits. The order of the steps stays the same: Metal starts the buffers of
// a queue in the order in which they are handed over, and DXMT's fences work across buffers.
//
// How: when DXMT opens the 49th step of a command buffer, the buffer is handed over as it is, and that step and all
// further ones go into a new one of the same queue. DXMT knows only the first buffer, so everything it asks that one is
// answered for all pieces: finished means that the last piece is finished, which Metal reports only after all earlier
// ones; signals at the end keep the same order. Command buffers with fewer steps are left alone.
//
// These hooks must sit below all others (flowDevice comes first), so that the other parts see one command buffer, like
// DXMT.

#ifndef FLOW_STEPS
// steps per piece: 12 to 48 gain the same, and every cut costs the chip about 7 us; the speed test makes this a
// variable
#define FLOW_STEPS 48
#endif
// DXMT's queue takes 32 unfinished buffers and then makes the caller wait, so we always leave some for DXMT itself
enum { FLOW_PIECES = 60, FLOW_OPEN_PIECES = 20 };

// follow-up pieces that still exist: DXMT lets go of a command buffer soon after it is finished
static _Atomic uint32_t flowPieces;

@interface PetitFlow : NSObject { // what we know about one command buffer of DXMT; lives as long as that one
@public
  uint32_t steps;         // steps in the piece that is being filled
  BOOL whole;             // must not be cut
  _Atomic BOOL sent;      // DXMT has handed it over
  _Atomic uint32_t count; // pieces after the first one, which is DXMT's own buffer
  id<MTLCommandBuffer> piece[FLOW_PIECES];
  // who wants to be told; handed on at the end, when the last piece is known
  NSMutableArray *finished, *scheduled;
}
@end
@implementation PetitFlow

- (void)dealloc {
  uint32_t n = atomic_load(&count);
  for (uint32_t i = 0; i < n; i++) [piece[i] release];
  atomic_fetch_sub(&flowPieces, n);
  [finished release];
  [scheduled release];
  [super dealloc];
}

@end

typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} FlowHook;

static char flowKey;
static BOOL flowOn;
static _Atomic uint64_t flowCuts;
// Metal's own methods call each other on the same buffer: only the outermost call counts
static _Thread_local int flowInside;
#define FLOW_IN(call) (flowInside++, (void)(call), flowInside--)

static void (*flowRealCommit)(id, SEL), (*flowRealWait)(id, SEL), (*flowRealWaitSent)(id, SEL),
    (*flowRealEnqueue)(id, SEL), (*flowRealPop)(id, SEL), (*flowRealPush)(id, SEL, id), (*flowRealSet)(id, SEL, id);
static void (*flowRealSets)(id, SEL, const void *, NSUInteger), (*flowRealSignal)(id, SEL, id, uint64_t),
    (*flowRealAwait)(id, SEL, id, uint64_t), (*flowRealAwaitFor)(id, SEL, id, uint64_t, uint32_t),
    (*flowRealFinished)(id, SEL, id), (*flowRealScheduled)(id, SEL, id), (*flowRealNotify)(id, SEL, id);
static void (*flowRealPresent)(id, SEL, id), (*flowRealPresentAfter)(id, SEL, id, double),
    (*flowRealPresentAt)(id, SEL, id, double);
static NSUInteger (*flowRealStatus)(id, SEL);
static id (*flowRealError)(id, SEL);
static double (*flowRealEnd)(id, SEL), (*flowRealKernelEnd)(id, SEL);
typedef id (*FlowOpen)(id, SEL);
typedef id (*FlowOpenWith)(id, SEL, id);
static FlowOpen flowRealCompute, flowRealBlit, flowRealState, flowRealAccel;
static id (*flowRealComputeType)(id, SEL, NSUInteger);
static FlowOpenWith flowRealRender, flowRealParallel, flowRealComputeWith, flowRealBlitWith, flowRealStateWith,
    flowRealAccelWith;

static PetitFlow *flowOf(id b) { return objc_getAssociatedObject(b, &flowKey); }

static PetitFlow *flowMake(id b) { // only on the thread that fills the buffer
  PetitFlow *f = flowOf(b);
  if (f) return f;
  f = [[PetitFlow alloc] init];
  objc_setAssociatedObject(b, &flowKey, f, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [f release];
  return f;
}

static id flowLast(id b) {
  PetitFlow *f = flowInside ? nil : flowOf(b);
  uint32_t n = f ? atomic_load_explicit(&f->count, memory_order_acquire) : 0;
  return n ? f->piece[n - 1] : b;
}

// Where does the next step of this command buffer go?
static id flowNext(id b) {
  PetitFlow *f = flowMake(b);
  uint32_t n = atomic_load_explicit(&f->count, memory_order_relaxed);
  id<MTLCommandBuffer> now = n ? f->piece[n - 1] : b, next = nil;
  if (f->steps >= FLOW_STEPS && n < FLOW_PIECES && !f->whole && atomic_load(&flowPieces) < FLOW_OPEN_PIECES)
    @autoreleasepool {
      next = [[[(id<MTLCommandBuffer>)b commandQueue] commandBuffer] retain];
    }
  if (next) {
    f->piece[n] = next;
    atomic_fetch_add(&flowPieces, 1);
    f->steps = 0;
    atomic_store_explicit(&f->count, n + 1, memory_order_release);
    FLOW_IN(flowRealCommit(now, @selector(commit)));
    now = next;
    atomic_fetch_add_explicit(&flowCuts, 1, memory_order_relaxed);
  }
  f->steps++;
  return now;
}

#define FLOW_OPEN(call) \
  if (flowInside) { \
    id self_ = b; \
    return call; \
  } \
  id self_ = flowNext(b); \
  flowInside++; \
  id e = nil; \
  @try { \
    e = call; \
  } @finally { flowInside--; } \
  return e

static id flowRenderHook(id b, SEL s, id d) { FLOW_OPEN(flowRealRender(self_, s, d)); }

static id flowParallelHook(id b, SEL s, id d) { FLOW_OPEN(flowRealParallel(self_, s, d)); }

static id flowComputeHook(id b, SEL s) { FLOW_OPEN(flowRealCompute(self_, s)); }

static id flowComputeWithHook(id b, SEL s, id d) { FLOW_OPEN(flowRealComputeWith(self_, s, d)); }

static id flowComputeTypeHook(id b, SEL s, NSUInteger t) { FLOW_OPEN(flowRealComputeType(self_, s, t)); }

static id flowBlitHook(id b, SEL s) { FLOW_OPEN(flowRealBlit(self_, s)); }

static id flowBlitWithHook(id b, SEL s, id d) { FLOW_OPEN(flowRealBlitWith(self_, s, d)); }

static id flowStateHook(id b, SEL s) { FLOW_OPEN(flowRealState(self_, s)); }

static id flowStateWithHook(id b, SEL s, id d) { FLOW_OPEN(flowRealStateWith(self_, s, d)); }

static id flowAccelHook(id b, SEL s) { FLOW_OPEN(flowRealAccel(self_, s)); }

static id flowAccelWithHook(id b, SEL s, id d) { FLOW_OPEN(flowRealAccelWith(self_, s, d)); }

// it also holds back all later buffers of the queue, so once is enough
static void flowAwaitHook(id b, SEL s, id e, uint64_t v) {
  id to = flowLast(b);
  FLOW_IN(flowRealAwait(to, s, e, v));
}

static void flowAwaitForHook(id b, SEL s, id e, uint64_t v, uint32_t t) {
  id to = flowLast(b);
  FLOW_IN(flowRealAwaitFor(to, s, e, v, t));
}

// comes after the work of all earlier buffers of the queue (tested)
static void flowSignalHook(id b, SEL s, id e, uint64_t v) {
  id to = flowLast(b);
  FLOW_IN(flowRealSignal(to, s, e, v));
}

static void flowPresentHook(id b, SEL s, id d) {
  id to = flowLast(b);
  FLOW_IN(flowRealPresent(to, s, d));
}

static void flowPresentAfterHook(id b, SEL s, id d, double t) {
  id to = flowLast(b);
  FLOW_IN(flowRealPresentAfter(to, s, d, t));
}

static void flowPresentAtHook(id b, SEL s, id d, double t) {
  id to = flowLast(b);
  FLOW_IN(flowRealPresentAt(to, s, d, t));
}

static void flowPushHook(id b, SEL s, id t) {
  id to = flowLast(b);
  FLOW_IN(flowRealPush(to, s, t));
}

// Metal's own: MetalFX asks to be told when the buffer it was given is handed over
static void flowNotifyHook(id b, SEL s, id block) {
  id to = flowLast(b);
  FLOW_IN(flowRealNotify(to, s, block));
}

static void flowPopHook(id b, SEL s) {
  id to = flowLast(b);
  FLOW_IN(flowRealPop(to, s));
}

// would have to be repeated for every piece; DXMT does not use these for Direct3D 11
static void flowSetHook(id b, SEL s, id r) {
  if (!flowInside) flowMake(b)->whole = YES;
  id to = flowLast(b);
  FLOW_IN(flowRealSet(to, s, r));
}

static void flowSetsHook(id b, SEL s, const void *r, NSUInteger n) {
  if (!flowInside) flowMake(b)->whole = YES;
  id to = flowLast(b);
  FLOW_IN(flowRealSets(to, s, r, n));
}

static void flowEnqueueHook(id b, SEL s) {
  PetitFlow *f = flowInside ? nil : flowMake(b);
  if (f && atomic_load(&f->count)) return;
  if (f) f->whole = YES;
  FLOW_IN(flowRealEnqueue(b, s));
}

// Who wants to be told gets told about the whole: the call is kept until the last piece is known, and names DXMT's
// buffer.
static void flowFinishedHook(id b, SEL s, id block) {
  PetitFlow *f = flowInside || !block ? nil : flowMake(b);
  if (!f || atomic_load(&f->sent)) {
    id to = flowLast(b);
    FLOW_IN(flowRealFinished(to, s, block));
    return;
  }
  if (!f->finished) f->finished = [[NSMutableArray alloc] init];
  id copy = [block copy];
  [f->finished addObject:copy];
  [copy release];
}

static void flowScheduledHook(id b, SEL s, id block) {
  PetitFlow *f = flowInside || !block ? nil : flowMake(b);
  if (!f || atomic_load(&f->sent)) {
    id to = flowLast(b);
    FLOW_IN(flowRealScheduled(to, s, block));
    return;
  }
  if (!f->scheduled) f->scheduled = [[NSMutableArray alloc] init];
  id copy = [block copy];
  [f->scheduled addObject:copy];
  [copy release];
}

static void flowCommitHook(id b, SEL s) {
  PetitFlow *f = flowInside ? nil : flowOf(b);
  if (!f) {
    flowInside++;
    flowRealCommit(b, s);
    flowInside--;
    return;
  }
  if (atomic_exchange(&f->sent, YES)) return;
  uint32_t n = atomic_load(&f->count);
  id last = n ? f->piece[n - 1] : b;
  NSArray *scheduled = f->scheduled, *finished = f->finished;
  f->scheduled = f->finished = nil;
  flowInside++;
  for (MTLCommandBufferHandler h in scheduled)
    flowRealScheduled(last, @selector(addScheduledHandler:), n ? (id) ^ (id<MTLCommandBuffer> c) { h(b); } : (id)h);
  for (MTLCommandBufferHandler h in finished)
    flowRealFinished(last, @selector(addCompletedHandler:), n ? (id) ^ (id<MTLCommandBuffer> c) { h(b); } : (id)h);
  flowRealCommit(last, s);
  flowInside--;
  [scheduled release];
  [finished release];
}

// Answers for the whole. Metal reports the buffers of a queue as finished in their order, so the last piece decides.
static void flowWaitHook(id b, SEL s) {
  PetitFlow *f = flowInside ? nil : flowOf(b);
  FLOW_IN(flowRealWait(b, s));
  for (uint32_t i = 0, n = f ? atomic_load_explicit(&f->count, memory_order_acquire) : 0; i < n; i++)
    FLOW_IN(flowRealWait(f->piece[i], s));
}

static void flowWaitSentHook(id b, SEL s) {
  id to = flowLast(b);
  FLOW_IN(flowRealWaitSent(to, s));
}

static NSUInteger flowStatusHook(id b, SEL s) {
  PetitFlow *f = flowInside ? nil : flowOf(b);
  uint32_t n = f ? atomic_load_explicit(&f->count, memory_order_acquire) : 0;
  if (!n) return flowRealStatus(b, s);
  if (!atomic_load(&f->sent)) return MTLCommandBufferStatusNotEnqueued;
  NSUInteger last = flowRealStatus(f->piece[n - 1], s);
  if (last != MTLCommandBufferStatusCompleted) return last;
  if (flowRealStatus(b, s) == MTLCommandBufferStatusError) return MTLCommandBufferStatusError;
  for (uint32_t i = 0; i + 1 < n; i++)
    if (flowRealStatus(f->piece[i], s) == MTLCommandBufferStatusError) return MTLCommandBufferStatusError;
  return last;
}

static id flowErrorHook(id b, SEL s) {
  id e = flowRealError(b, s);
  PetitFlow *f = flowInside ? nil : flowOf(b);
  for (uint32_t i = 0, n = f ? atomic_load_explicit(&f->count, memory_order_acquire) : 0; !e && i < n; i++)
    e = flowRealError(f->piece[i], s);
  return e;
}

static double flowEndHook(id b, SEL s) {
  double t = flowRealEnd(b, s);
  PetitFlow *f = flowInside ? nil : flowOf(b);
  for (uint32_t i = 0, n = f ? atomic_load_explicit(&f->count, memory_order_acquire) : 0; i < n; i++) {
    double x = flowRealEnd(f->piece[i], s);
    if (x > t) t = x;
  }
  return t;
}

static double flowKernelEndHook(id b, SEL s) { return flowRealKernelEnd(flowLast(b), s); }

static BOOL flowSwap(const FlowHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = class_getInstanceMethod(h[i].c, sel_registerName(h[i].name));
    if (!m || strcmp(method_getTypeEncoding(m) ?: "", h[i].types)) {
      note("flow: %s is not as expected on this macOS\n", h[i].name);
      return NO;
    }
  }
  for (int i = 0; i < n; i++) {
    SEL s = sel_registerName(h[i].name);
    Method m = class_getInstanceMethod(h[i].c, s);
    // the original first, so no call can arrive without one to go to
    IMP was = method_getImplementation(m);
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

static void flowDevice(id<MTLDevice> d) {
  @autoreleasepool { // at the first image DXMT makes, before the other parts
    if (flowOn || !isGame() || !featureOn("flow") || ![d supportsFamily:MTLGPUFamilyApple7]) return;
    id<MTLCommandQueue> q = [d newCommandQueue];
    Class c = object_getClass([q commandBuffer]);
    [q release];
    if (!c) return;
    const FlowHook hooks[] = {
        {c, "commit", "v16@0:8", (IMP)flowCommitHook, &flowRealCommit},
        {c, "waitUntilCompleted", "v16@0:8", (IMP)flowWaitHook, &flowRealWait},
        {c, "waitUntilScheduled", "v16@0:8", (IMP)flowWaitSentHook, &flowRealWaitSent},
        {c, "status", "Q16@0:8", (IMP)flowStatusHook, &flowRealStatus},
        {c, "error", "@16@0:8", (IMP)flowErrorHook, &flowRealError},
        {c, "GPUEndTime", "d16@0:8", (IMP)flowEndHook, &flowRealEnd},
        {c, "kernelEndTime", "d16@0:8", (IMP)flowKernelEndHook, &flowRealKernelEnd},
        {c, "enqueue", "v16@0:8", (IMP)flowEnqueueHook, &flowRealEnqueue},
        {c, "addCompletedHandler:", "v24@0:8@?16", (IMP)flowFinishedHook, &flowRealFinished},
        {c, "addScheduledHandler:", "v24@0:8@?16", (IMP)flowScheduledHook, &flowRealScheduled},
        {c, "encodeSignalEvent:value:", "v32@0:8@16Q24", (IMP)flowSignalHook, &flowRealSignal},
        {c, "encodeWaitForEvent:value:", "v32@0:8@16Q24", (IMP)flowAwaitHook, &flowRealAwait},
        {c, "presentDrawable:", "v24@0:8@16", (IMP)flowPresentHook, &flowRealPresent},
        {c, "presentDrawable:afterMinimumDuration:", "v32@0:8@16d24", (IMP)flowPresentAfterHook, &flowRealPresentAfter},
        {c, "presentDrawable:atTime:", "v32@0:8@16d24", (IMP)flowPresentAtHook, &flowRealPresentAt},
        {c, "pushDebugGroup:", "v24@0:8@16", (IMP)flowPushHook, &flowRealPush},
        {c, "popDebugGroup", "v16@0:8", (IMP)flowPopHook, &flowRealPop},
        {c, "useResidencySet:", "v24@0:8@16", (IMP)flowSetHook, &flowRealSet},
        {c, "useResidencySets:count:", "v32@0:8r^@16Q24", (IMP)flowSetsHook, &flowRealSets},
        {c, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)flowRenderHook, &flowRealRender},
        {c, "parallelRenderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)flowParallelHook, &flowRealParallel},
        {c, "computeCommandEncoder", "@16@0:8", (IMP)flowComputeHook, &flowRealCompute},
        {c, "computeCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)flowComputeWithHook, &flowRealComputeWith},
        {c, "computeCommandEncoderWithDispatchType:", "@24@0:8Q16", (IMP)flowComputeTypeHook, &flowRealComputeType},
        {c, "blitCommandEncoder", "@16@0:8", (IMP)flowBlitHook, &flowRealBlit},
        {c, "blitCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)flowBlitWithHook, &flowRealBlitWith},
        {c, "resourceStateCommandEncoder", "@16@0:8", (IMP)flowStateHook, &flowRealState},
        {c, "resourceStateCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)flowStateWithHook, &flowRealStateWith},
        {c, "accelerationStructureCommandEncoder", "@16@0:8", (IMP)flowAccelHook, &flowRealAccel},
        {c, "accelerationStructureCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)flowAccelWithHook,
         &flowRealAccelWith}};
    // Metal's own, not promised to exist
    const FlowHook inner[] = {
        {c, "addSynchronizationNotification:", "v24@0:8@?16", (IMP)flowNotifyHook, &flowRealNotify},
        {c, "encodeWaitForEvent:value:timeout:", "v36@0:8@16Q24I32", (IMP)flowAwaitForHook, &flowRealAwaitFor}};
    for (int i = 0; i < 2; i++)
      if (!class_getInstanceMethod(c, sel_registerName(inner[i].name)))
        note("flow: %s does not exist on this macOS, so it is not watched\n", inner[i].name);
    BOOL ok = YES;
    for (int i = 0; i < 2; i++)
      ok = ok && (!class_getInstanceMethod(c, sel_registerName(inner[i].name)) || flowSwap(inner + i, 1));
    if (ok && flowSwap(hooks, sizeof hooks / sizeof *hooks)) {
      flowOn = YES;
      note("flow: long command buffers go to the chip in pieces of %d steps\n", FLOW_STEPS);
    } else note("flow: this macOS version is different, doing nothing\n");
  }
}
