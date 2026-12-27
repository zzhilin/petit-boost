// clouds.h: the way through the clouds is gone once per frame, not twice. Hidden switch "clouds" (part of "graphics"),
// on unless there is a file off-clouds.
//
// The game draws its clouds with two draws, one right after the other. The first one lays them over the picture. The
// second one writes the depth of the places where the cloud is solid, so that later steps know of it. Both follow the
// ray of view through the clouds for every pixel, up to 16 steps with four reads each, with the same numbers and the
// same pictures. And "solid" means nothing else than: the first draw has just covered at least half of the picture
// here. So the first draw now leaves a note for every pixel, and the second one only reads it. The notes lie in the
// chip's tile memory next to the colours. They never go to main memory and are gone at the end of the drawing step. At
// 5120x2880, on a frame of the game: the whole step 1.95 -> 1.73 ms, with the same depth in every pixel and the same
// colours up to rounding (2 of a million pixels, one step of the 16-bit image).
//
// The game's own programs draw unless all of this is so:
//   - Both shaders have the names that DXMT makes from their contents, and the second draw follows the first one in the
//     same step, with nothing but its own settings in between.
//   - Both draw the same triangles, with the same blocks of constants, pictures and samplers. The game keeps the
//     material twice; the two copies are compared.
//   - Both test the depth in the same way and nothing else, so they show the same pixels. The first one leaves the
//     depth as it is.
//   - One side of the triangles is left out. Otherwise two layers of clouds may lie over each other, and there is only
//     one note per pixel.
//   - The notes have proven right with these two rules for depth, this side of the triangles, this many corners and
//     these vertex shaders. First, and later once in 300 frames, the game's own second draw is used, and then two small
//     draws of our own count the pixels where the note says something else than that draw has written. More than 8 and
//     1 of 100,000, and the part stops until the next start.
//
// Needs from petit_boost.m: note(), isGame(), featureOn(); clouds_files.h has the programs.
#include <os/lock.h>
#include "clouds_files.h"
#ifndef CLOUDS_FIRST
#define CLOUDS_FIRST 8   // so many comparisons must have gone well before the notes are used
#define CLOUDS_LATER 300 // from then on every so many frames
#endif
#define CLOUDS_TRIES 100 // after so many comparisons without a result it gives up: something keeps changing
#ifndef CLOUDS_LAY
#define CLOUDS_LAY "ps_949ba694_09294cb027c6533290aba4a0ddbac736ab3dd05e"
#define CLOUDS_DEPTH "ps_64aca7ab_09294cb027c6533290aba4a0ddbac736ab3dd05e"
#endif
// bytes per pixel of tile memory: the colours and the note | the game has one program of each kind | buffers and images
// named in a step | size of the material's block | so many see-through steps may keep room for notes after the last
// clouds | where our counting draw finds its buffer: DXMT uses the numbers 0 to 7, 29 and 30
enum {
  CLOUDS_ROOM = 16,
  CLOUDS_PIPES = 8,
  CLOUDS_USES = 4096,
  CLOUDS_MATERIAL = 21 * 16,
  CLOUDS_WANTED = 1200,
  CLOUDS_COUNT = 26
};

// one of the game's programs, is it the second draw, a number for its vertex shader, DXMT's order for it, ours | 1
// ready, -1 does not work
typedef struct {
  id pipe;
  BOOL depth;
  uint64_t vertex;
  MTLRenderPipelineDescriptor *wish;
  id<MTLRenderPipelineState> own, check;
  _Atomic int state;
} CloudsPipe;

// what is drawn
typedef struct {
  uint64_t kind, count, type, start, instances, first;
  int64_t vertex;
  id indices;
} CloudsShape;

// the four lists that the shaders read: constants and pictures of the pixel shader, constants and vertices of the
// vertex shader
typedef struct {
  uint64_t blocks[4], pictures[16], where[3], corners[2];
} CloudsLists;

// what a proof is about: the rule for depth and stencil, which side of a triangle is left out, how many corners the
// clouds have, the vertex shader. Where two layers of clouds lie over each other, only the last note counts
typedef struct {
  id depth;
  uint64_t cull, winding, corners, vertex;
} CloudsRule;

// what a thread knows of the see-through step it is writing. DXMT writes all steps on one thread, so there is only one
// of these
typedef struct {
  // Metal's encoder, is there room for notes, the program that is set (NULL: something else), the rules, now and at the
  // first draw, the lists for [vertex, pixel][constants, pictures, vertices]
  id step;
  BOOL room;
  CloudsPipe *pipe;
  CloudsRule rule, first;
  id buffer[2][3];
  NSUInteger at[2][3];
  // the first draw has just left its notes: what it drew, and with what
  BOOL laid;
  CloudsShape shape;
  CloudsLists lists;
  id<MTLCommandBuffer> commands;
  // everything DXMT has named for this step
  unsigned uses;
  id use[CLOUDS_USES];
} CloudsStep;

// 1: the hooks are in place | 1: may be used, -1: has failed
static BOOL cloudsWanted;
static _Atomic int cloudsReady, cloudsOn;
static id<MTLDevice> cloudsGpu;
static id<MTLLibrary> cloudsLibrary;
static id<MTLDepthStencilState> cloudsLook[2];
static dispatch_queue_t cloudsWork;
// only added to
static CloudsPipe cloudsPipes[CLOUDS_PIPES];
static _Atomic int cloudsPipeCount;
static os_unfair_lock cloudsLock = OS_UNFAIR_LOCK_INIT;
// cloudsNow: the step worth watching, for a quick compare | so many steps still get room for notes
static __thread CloudsStep *cloudsStep;
static _Atomic(void *) cloudsNow;
static _Atomic int cloudsRoom;
#define CLOUDS_MINE(e) \
  ((void *)(e) == atomic_load_explicit(&cloudsNow, memory_order_relaxed) && cloudsStep && cloudsStep->step == (e))
// comparisons that went well, those not answered yet, those since the notes were last found right, goes up with every
// other pair of rules | pairs of draws, those with the short way, the last comparison
static _Atomic int cloudsGood, cloudsOpen, cloudsTries, cloudsTurn;
static unsigned long cloudsPairs, cloudsShort, cloudsLast;
// the pair of rules that the comparisons are about
static CloudsRule cloudsRules[2];
// each only once
static _Atomic unsigned cloudsTold;

static void cloudsTell(unsigned what, const char *text) {
  if (!(atomic_fetch_or(&cloudsTold, 1u << what) & 1u << what)) note("clouds: %s\n", text);
}

// nothing may ever be thrown into DXMT
static void cloudsOops(NSException *x) {
  atomic_store(&cloudsOn, -1);
  atomic_store(&cloudsNow, NULL);
  note("clouds: %s, the game's own programs draw from now on\n", x.reason.UTF8String ?: "?");
}

// ---- what was there before the hooks ----
typedef id (*CloudsNew)(id, SEL, MTLRenderPassDescriptor *);
static CloudsNew cloudsRealNew;
typedef id (*CloudsNewPipe)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, void *, NSError **);
static CloudsNewPipe cloudsRealPipe;
typedef void (*CloudsSet)(id, SEL, id);
static CloudsSet cloudsRealSet, cloudsRealDepth;
typedef id (*CloudsMakeRule)(id, SEL, id);
static CloudsMakeRule cloudsRealRule;
typedef void (*CloudsBuffer)(id, SEL, id, NSUInteger, NSUInteger);
static CloudsBuffer cloudsRealPixel, cloudsRealVertex, cloudsRealUse;
typedef void (*CloudsTwo)(id, SEL, NSUInteger, NSUInteger);
static CloudsTwo cloudsRealPixelAt, cloudsRealVertexAt;
typedef void (*CloudsOne)(id, SEL, NSUInteger);
static CloudsOne cloudsRealCull, cloudsRealWinding, cloudsRealClip, cloudsRealFill;
typedef void (*CloudsMany)(id, SEL, const void *, NSUInteger);
static CloudsMany cloudsRealViews, cloudsRealCuts;
typedef void (*CloudsBias)(id, SEL, float, float, float);
static CloudsBias cloudsRealBias;
typedef void (*CloudsEnd)(id, SEL);
static CloudsEnd cloudsRealEnd;
typedef void (*CloudsDraw)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger);
static CloudsDraw cloudsRealDraw;
typedef void (*CloudsIndexed)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger,
                              NSInteger, NSUInteger);
static CloudsIndexed cloudsRealIndexed;
typedef void (*CloudsIndirect)(id, SEL, MTLPrimitiveType, id, NSUInteger);
static CloudsIndirect cloudsRealIndirect;
typedef void (*CloudsBoth)(id, SEL, MTLPrimitiveType, MTLIndexType, id, NSUInteger, id, NSUInteger);
static CloudsBoth cloudsRealBoth;

// ---- the programs, made in the background ----
// the same program as the game's with our shader in it
static id<MTLRenderPipelineState> cloudsProgram(CloudsPipe *p, NSString *name, NSError **e) {
  id<MTLFunction> f = [cloudsLibrary newFunctionWithName:name];
  if (!f) return nil;
  MTLRenderPipelineDescriptor *x = [p->wish copy];
  x.fragmentFunction = f;
  id<MTLRenderPipelineState> r =
      cloudsRealPipe(cloudsGpu, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:), x,
                     MTLPipelineOptionNone, NULL, e);
  if (r && r.imageblockSampleLength > CLOUDS_ROOM) {
    [r release];
    r = nil;
  }
  [x release];
  [f release];
  return r;
}

static void cloudsMake(CloudsPipe *p) {
  dispatch_async(cloudsWork, ^{
    @autoreleasepool {
      @try {
        NSError *e = nil;
        if (!cloudsLibrary)
          if (@available(macOS 15.0, *)) {
            MTLCompileOptions *o = [[MTLCompileOptions new] autorelease];
            o.languageVersion = MTLLanguageVersion3_2;
            o.mathMode = MTLMathModeRelaxed;
            o.preserveInvariance = YES;
            cloudsLibrary = [cloudsGpu newLibraryWithSource:[@"#include <metal_stdlib>\nusing namespace metal;\n"
                                                                stringByAppendingString:cloudsSource]
                                                    options:o
                                                      error:&e];
          }
        p->own = cloudsLibrary ? cloudsProgram(p, p->depth ? @"cloudDepth" : @"cloudLay", &e) : nil;
        if (p->own && p->depth && !(p->check = cloudsProgram(p, @"cloudCheck", &e))) {
          [p->own release];
          p->own = nil;
        }
        if (!p->own)
          note("clouds: the programs could not be made, the game's own draw: %s\n",
               e.localizedDescription.UTF8String ?: "they need more tile memory than expected");
        atomic_store_explicit(&p->state, p->own ? 1 : -1, memory_order_release);
      } @catch (NSException *x) { cloudsOops(x); }
    }
  });
}

static void cloudsNewPipe(id p, MTLRenderPipelineDescriptor *x) { // DXMT has made a program: is it one of the two?
  const char *name = x.fragmentFunction.name.UTF8String;
  BOOL depth = name && !strcmp(name, CLOUDS_DEPTH);
  if (!depth && (!name || strcmp(name, CLOUDS_LAY))) return;
  if (x.rasterSampleCount > 1 || x.colorAttachments[0].pixelFormat != MTLPixelFormatRGBA16Float ||
      x.colorAttachments[1].pixelFormat != MTLPixelFormatInvalid || x.alphaToCoverageEnabled) {
    cloudsTell(0, "the game draws them in another way than known, its own programs stay");
    return;
  }
  os_unfair_lock_lock(&cloudsLock);
  int n = atomic_load(&cloudsPipeCount), i = 0;
  while (i < n && cloudsPipes[i].pipe != p) i++;
  CloudsPipe *c = i == n && n < CLOUDS_PIPES ? &cloudsPipes[n] : NULL;
  // kept for ever, so no other program can get this address
  if (c) {
    c->pipe = [p retain];
    c->depth = depth;
    c->vertex = 14695981039346656037ull;
    for (const char *q = x.vertexFunction.name.UTF8String; q && *q; q++)
      c->vertex = (c->vertex ^ (uint8_t)*q) * 1099511628211ull;
    c->wish = [x copy];
    c->wish.binaryArchives = nil;
    c->wish.label = @"petit clouds";
    atomic_store_explicit(&cloudsPipeCount, n + 1, memory_order_release);
  }
  os_unfair_lock_unlock(&cloudsLock);
  if (c) cloudsMake(c);
}

static inline CloudsPipe *cloudsPipeOf(id p) {
  for (int i = 0, n = atomic_load_explicit(&cloudsPipeCount, memory_order_acquire); i < n; i++)
    if (cloudsPipes[i].pipe == p) return &cloudsPipes[i];
  return NULL;
}

// ---- the rules for depth and stencil ----
// those that let everything pass that is not hidden, whatever the stencil says; only added to. Kept for ever, so no
// other rule can get such an address
static struct {
  id rule;
  BOOL writes;
} cloudsPlain[128];

static _Atomic int cloudsPlainCount;

static void cloudsNewRule(id made, MTLDepthStencilDescriptor *d) {
  MTLStencilDescriptor *f = d.frontFaceStencil, *b = d.backFaceStencil;
  if (d.depthCompareFunction != MTLCompareFunctionGreaterEqual ||
      (f && f.stencilCompareFunction != MTLCompareFunctionAlways) ||
      (b && b.stencilCompareFunction != MTLCompareFunctionAlways))
    return;
  os_unfair_lock_lock(&cloudsLock);
  int n = atomic_load(&cloudsPlainCount), i = 0;
  while (i < n && cloudsPlain[i].rule != made) i++;
  if (i == n && n < 128) {
    cloudsPlain[n].rule = [made retain];
    cloudsPlain[n].writes = d.depthWriteEnabled;
    atomic_store_explicit(&cloudsPlainCount, n + 1, memory_order_release);
  }
  os_unfair_lock_unlock(&cloudsLock);
}

static BOOL cloudsIsPlain(id p, BOOL writes) {
  for (int i = 0, n = atomic_load_explicit(&cloudsPlainCount, memory_order_acquire); i < n; i++)
    if (cloudsPlain[i].rule == p) return cloudsPlain[i].writes == writes;
  return NO;
}

// ---- do both draws show the same clouds? ----
static BOOL cloudsList(id b, NSUInteger at, void *to, size_t n) {
  const char *m = [b respondsToSelector:@selector(contents)] ? [(id<MTLBuffer>)b contents] : NULL;
  if (!m || at + n > [(id<MTLBuffer>)b length]) return NO;
  memcpy(to, m + at, n);
  return YES;
}

// the lists of the draw that comes now
static BOOL cloudsRead(CloudsStep *c, BOOL depth, CloudsLists *l) {
  memset(l, 0, sizeof *l);
  return cloudsList(c->buffer[1][0], c->at[1][0], l->blocks, depth ? 24 : 32) &&
         cloudsList(c->buffer[1][1], c->at[1][1], l->pictures, depth ? 72 : 128) &&
         cloudsList(c->buffer[0][0], c->at[0][0], l->where, 24) &&
         cloudsList(c->buffer[0][2], c->at[0][2], l->corners, 16);
}

// where the processor sees this block, NULL if it does not
static const char *cloudsMemory(CloudsStep *c, uint64_t at) {
  for (unsigned i = MIN(c->uses, (unsigned)CLOUDS_USES); i > 0; i--) {
    id<MTLBuffer> b = c->use[i - 1];
    if (![b respondsToSelector:@selector(contents)]) continue;
    uint64_t from = b.gpuAddress;
    if (at < from || at + CLOUDS_MATERIAL > from + b.length) continue;
    const char *m = b.storageMode == MTLStorageModePrivate ? NULL : b.contents;
    return m ? m + (at - from) : NULL;
  }
  return NULL;
}

static BOOL cloudsSame(CloudsStep *c, const CloudsShape *s, const CloudsLists *l) {
  const CloudsLists *k = &c->lists;
  if (memcmp(s, &c->shape, sizeof *s)) return NO;
  // the blocks of constants, the vertices
  if (k->blocks[0] != l->blocks[0] || k->blocks[1] != l->blocks[1] ||
      memcmp(k->corners, l->corners, sizeof k->corners) || k->where[0] != l->where[0] || k->where[1] != l->where[1])
    return NO;
  // the vertex shader sees the same blocks as the pixel shader
  if (k->where[0] != k->blocks[0] || k->where[1] != k->blocks[1] || k->where[2] != k->blocks[3] ||
      l->where[2] != l->blocks[2])
    return NO;
  // the sampler, the three pictures of the clouds
  if (memcmp(k->pictures, l->pictures, 24) || memcmp(k->pictures + 10, l->pictures + 3, 48)) return NO;
  uint64_t x = k->blocks[3], y = l->blocks[2];
  if (x == y) return YES;
  const char *a = cloudsMemory(c, x), *b = cloudsMemory(c, y);
  if (!a || !b) {
    cloudsTell(1, "the material cannot be read, the game's own programs draw");
    return NO;
  }
  return !memcmp(a, b, CLOUDS_MATERIAL);
}

// ---- the two draws ----
static void cloudsJudge(id<MTLCommandBuffer> b, id<MTLBuffer> count) { // when the chip is done: were the notes right?
  int turn = atomic_load(&cloudsTurn);
  atomic_fetch_add(&cloudsOpen, 1);
  atomic_fetch_add(&cloudsTries, 1);
  // next to nothing to be seen: says nothing
  [b addCompletedHandler:^(id<MTLCommandBuffer> x) {
    const uint32_t *n = count.contents;
    double seen = 64.0 * (n[1] + n[5]), other = n[2] + n[6];
    atomic_fetch_sub(&cloudsOpen, 1);
    if (x.status != MTLCommandBufferStatusCompleted || seen < 20000) {
      atomic_fetch_sub(&cloudsTries, 1);
      return;
    }
    if (other > seen / 100000 + 8) {
      atomic_store(&cloudsOn, -1);
      if (!(atomic_fetch_or(&cloudsTold, 1u << 2) & 1u << 2))
        note("clouds: the notes are wrong in %.0f of %.0f pixels, the game's own programs draw from now on\n", other,
             seen);
      return;
    }
    // about another pair of rules
    if (turn != atomic_load(&cloudsTurn)) return;
    int good = atomic_fetch_add(&cloudsGood, 1) + 1;
    if (good >= CLOUDS_FIRST) atomic_store(&cloudsTries, 0);
    if (good == CLOUDS_FIRST && !(atomic_fetch_or(&cloudsTold, 1u << 4) & 1u << 4))
      note("clouds: in use, the notes were right in %d comparisons (the last one: %.0f of %.0f pixels differed)\n",
           CLOUDS_FIRST, other, seen);
  }];
}

// on top of the game's own second draw. It changes neither colours nor depth
static void cloudsCompare(id e, CloudsStep *c, CloudsPipe *p, const CloudsShape *s) {
  // four numbers for each of the two draws
  const uint32_t none[8] = {1};
  id<MTLBuffer> count = [[cloudsGpu newBufferWithBytes:none length:sizeof none
                                               options:MTLResourceStorageModeShared] autorelease];
  if (!count || !c->rule.depth) return;
  cloudsJudge(c->commands, count);
  cloudsRealSet(e, @selector(setRenderPipelineState:), p->check);
  for (int i = 0; i < 2; i++) {
    cloudsRealDepth(e, @selector(setDepthStencilState:), cloudsLook[i]);
    cloudsRealPixel(e, @selector(setFragmentBuffer:offset:atIndex:), count, 16 * i, CLOUDS_COUNT);
    cloudsRealIndexed(
        e,
        @selector(drawIndexedPrimitives:
                             indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:),
        s->kind, s->count, s->type, s->indices, s->start, s->instances, s->vertex, s->first);
  }
  cloudsRealPixel(e, @selector(setFragmentBuffer:offset:atIndex:), nil, 0, CLOUDS_COUNT);
  cloudsRealDepth(e, @selector(setDepthStencilState:), c->rule.depth);
  cloudsRealSet(e, @selector(setRenderPipelineState:), p->pipe);
}

// 0: the game's own program draws, 1: ours, 2: the game's own, and then we compare
static int cloudsBefore(CloudsStep *c, CloudsPipe *p, const CloudsShape *s) {
  BOOL laid = c->laid;
  c->laid = NO;
  if (atomic_load_explicit(&p->state, memory_order_acquire) != 1 || atomic_load(&cloudsOn) != 1) return 0;
  c->rule.corners = s->count;
  c->rule.vertex = p->vertex;
  // the first draw leaves notes whenever there is room
  if (!p->depth) {
    atomic_store_explicit(&cloudsRoom, CLOUDS_WANTED, memory_order_relaxed);
    if (!c->room || !cloudsRead(c, NO, &c->lists)) return 0;
    c->shape = *s;
    c->first = c->rule;
    c->laid = YES;
    return 1;
  }
  CloudsLists l;
  if (!laid || !c->rule.cull) return 0;
  if (!cloudsIsPlain(c->first.depth, NO) || !cloudsIsPlain(c->rule.depth, YES) || !cloudsRead(c, YES, &l) ||
      !cloudsSame(c, s, &l)) {
    cloudsTell(3, "the two draws do not show the same, the game's own programs draw");
    return 0;
  }
  // other rules: to be proven again
  if (memcmp(&cloudsRules[0], &c->first, sizeof c->first) || memcmp(&cloudsRules[1], &c->rule, sizeof c->rule)) {
    cloudsRules[0] = c->first;
    cloudsRules[1] = c->rule;
    atomic_fetch_add(&cloudsTurn, 1);
    atomic_store(&cloudsGood, 0);
  }
  if (atomic_load(&cloudsTries) > CLOUDS_TRIES) {
    cloudsTell(5, "the notes could not be proven, the game's own programs draw from now on");
    atomic_store(&cloudsOn, -1);
    return 0;
  }
  cloudsPairs++;
  BOOL proven = atomic_load(&cloudsGood) >= CLOUDS_FIRST;
  if (!atomic_load(&cloudsOpen) && cloudsPairs - cloudsLast >= (proven ? CLOUDS_LATER : 3)) {
    cloudsLast = cloudsPairs;
    return 2;
  }
  if (!proven) return 0;
  cloudsShort++;
  if (cloudsPairs == 3000) note("clouds: %lu of the first %lu times the short way\n", cloudsShort, cloudsPairs);
  return 1;
}

// ---- the calls of DXMT. While no see-through step is open, each costs one comparison ----
// DXMT begins a drawing step. Is it one that draws see-through things over the finished picture?
static BOOL cloudsComes(MTLRenderPassDescriptor *d) {
  MTLRenderPassColorAttachmentDescriptorArray *a = d.colorAttachments;
  MTLRenderPassColorAttachmentDescriptor *x = a[0];
  id<MTLTexture> t = x.texture;
  return t && t.pixelFormat == MTLPixelFormatRGBA16Float && t.textureType == MTLTextureType2D &&
         x.loadAction == MTLLoadActionLoad && d.depthAttachment.texture && !a[1].texture && !d.renderTargetArrayLength;
}

static id cloudsNewHook(id b, SEL s, MTLRenderPassDescriptor *d) {
  if (!atomic_load_explicit(&cloudsPipeCount, memory_order_relaxed) ||
      atomic_load_explicit(&cloudsOn, memory_order_relaxed) != 1) {
    __attribute__((musttail)) return cloudsRealNew(b, s, d);
  }
  BOOL may = NO, room = NO;
  NSUInteger was = 0;
  @try {
    if ((may = cloudsComes(d)) && atomic_load_explicit(&cloudsRoom, memory_order_relaxed) > 0 &&
        trialsMay(TRIALS_CLOUDS)) {
      atomic_fetch_sub_explicit(&cloudsRoom, 1, memory_order_relaxed);
      was = d.imageblockSampleLength;
      if (!was) {
        d.imageblockSampleLength = CLOUDS_ROOM;
        room = YES;
      }
    }
  } @catch (NSException *x) { cloudsOops(x); }
  id e = cloudsRealNew(b, s, d);
  if (room) d.imageblockSampleLength = was;
  CloudsStep *c = cloudsStep;
  if (may && !c) c = cloudsStep = calloc(1, sizeof *c);
  if (may && e && c) {
    c->step = e;
    c->room = room;
    c->commands = b;
    c->pipe = NULL;
    c->rule = (CloudsRule){0};
    c->laid = NO;
    c->uses = 0;
    memset(c->buffer, 0, sizeof c->buffer);
    memset(c->at, 0, sizeof c->at);
    atomic_store_explicit(&cloudsNow, e, memory_order_relaxed);
  }
  // only has the address of an old one
  else if (e == (id)atomic_load_explicit(&cloudsNow, memory_order_relaxed))
    atomic_store(&cloudsNow, NULL);
  return e;
}

static void cloudsSetHook(id e, SEL s, id p) {
  if (CLOUDS_MINE(e)) {
    CloudsStep *c = cloudsStep;
    c->pipe = cloudsPipeOf(p);
    if (!c->pipe || !c->pipe->depth) c->laid = NO;
  }
  __attribute__((musttail)) return cloudsRealSet(e, s, p);
}

static void cloudsDepthHook(id e, SEL s, id p) {
  if (CLOUDS_MINE(e)) cloudsStep->rule.depth = p;
  __attribute__((musttail)) return cloudsRealDepth(e, s, p);
}

#define CLOUDS_BIND(name, stage) \
  static void clouds##name##Hook(id e, SEL s, id b, NSUInteger o, NSUInteger i) { \
    if (i < 3 && CLOUDS_MINE(e)) { \
      cloudsStep->buffer[stage][i] = b; \
      cloudsStep->at[stage][i] = o; \
    } \
    __attribute__((musttail)) return cloudsReal##name(e, s, b, o, i); \
  } \
  static void clouds##name##AtHook(id e, SEL s, NSUInteger o, NSUInteger i) { \
    if (i < 3 && CLOUDS_MINE(e)) cloudsStep->at[stage][i] = o; \
    __attribute__((musttail)) return cloudsReal##name##At(e, s, o, i); \
  }

CLOUDS_BIND(Vertex, 0) CLOUDS_BIND(Pixel, 1) static void cloudsUseHook(id e, SEL s, id r, NSUInteger u, NSUInteger g) {
  if (CLOUDS_MINE(e) && cloudsStep->room) {
    CloudsStep *c = cloudsStep;
    if (c->uses < CLOUDS_USES) c->use[c->uses++] = r;
  }
  __attribute__((musttail)) return cloudsRealUse(e, s, r, u, g);
}

// something else than the program changes, or something else is drawn
#define CLOUDS_OTHER \
  if (CLOUDS_MINE(e)) cloudsStep->laid = NO; \
  __attribute__((musttail)) return

static void cloudsCullHook(id e, SEL s, NSUInteger x) {
  if (CLOUDS_MINE(e)) cloudsStep->rule.cull = x;
  CLOUDS_OTHER cloudsRealCull(e, s, x);
}

static void cloudsWindingHook(id e, SEL s, NSUInteger x) {
  if (CLOUDS_MINE(e)) cloudsStep->rule.winding = x;
  CLOUDS_OTHER cloudsRealWinding(e, s, x);
}

static void cloudsClipHook(id e, SEL s, NSUInteger x) { CLOUDS_OTHER cloudsRealClip(e, s, x); }

static void cloudsFillHook(id e, SEL s, NSUInteger x) { CLOUDS_OTHER cloudsRealFill(e, s, x); }

static void cloudsViewsHook(id e, SEL s, const void *v, NSUInteger n) { CLOUDS_OTHER cloudsRealViews(e, s, v, n); }

static void cloudsCutsHook(id e, SEL s, const void *v, NSUInteger n) { CLOUDS_OTHER cloudsRealCuts(e, s, v, n); }

static void cloudsBiasHook(id e, SEL s, float a, float b, float c) { CLOUDS_OTHER cloudsRealBias(e, s, a, b, c); }

static void cloudsDrawHook(id e, SEL s, MTLPrimitiveType t, NSUInteger v0, NSUInteger n, NSUInteger i, NSUInteger b) {
  CLOUDS_OTHER cloudsRealDraw(e, s, t, v0, n, i, b);
}

static void cloudsIndirectHook(id e, SEL s, MTLPrimitiveType t, id b, NSUInteger o) {
  CLOUDS_OTHER cloudsRealIndirect(e, s, t, b, o);
}

static void cloudsBothHook(id e, SEL s, MTLPrimitiveType t, MTLIndexType it, id ib, NSUInteger io, id b, NSUInteger o) {
  CLOUDS_OTHER cloudsRealBoth(e, s, t, it, ib, io, b, o);
}

static void cloudsIndexedHook(id e, SEL s, MTLPrimitiveType t, NSUInteger n, MTLIndexType it, id ib, NSUInteger o,
                              NSUInteger i, NSInteger bv, NSUInteger b) {
  if (!CLOUDS_MINE(e) || !cloudsStep->pipe) {
    __attribute__((musttail)) return cloudsRealIndexed(e, s, t, n, it, ib, o, i, bv, b);
  }
  CloudsStep *c = cloudsStep;
  CloudsPipe *p = c->pipe;
  const CloudsShape shape = {t, n, it, o, i, b, bv, ib};
  int how = 0;
  @try {
    how = cloudsBefore(c, p, &shape);
    if (how == 1) {
      trialsUsed(TRIALS_CLOUDS);
      cloudsRealSet(e, @selector(setRenderPipelineState:), p->own);
    }
  } @catch (NSException *x) {
    how = 0;
    c->laid = NO;
    cloudsOops(x);
  }
  cloudsRealIndexed(e, s, t, n, it, ib, o, i, bv, b);
  if (!how) return;
  // everything as DXMT left it
  if (how == 1) cloudsRealSet(e, @selector(setRenderPipelineState:), p->pipe);
  else @try {
      cloudsCompare(e, c, p, &shape);
    } @catch (NSException *x) { cloudsOops(x); }
}

static void cloudsEndHook(id e, SEL s) {
  if (CLOUDS_MINE(e)) {
    atomic_store_explicit(&cloudsNow, NULL, memory_order_relaxed);
    cloudsStep->step = nil;
    cloudsStep->pipe = NULL;
  }
  __attribute__((musttail)) return cloudsRealEnd(e, s);
}

static id cloudsPipeHook(id g, SEL s, MTLRenderPipelineDescriptor *x, MTLPipelineOption o, void *r, NSError **e) {
  id p = cloudsRealPipe(g, s, x, o, r, e);
  if (p && atomic_load(&cloudsOn) == 1) @try {
      cloudsNewPipe(p, x);
    } @catch (NSException *y) { cloudsOops(y); }
  return p;
}

static id cloudsRuleHook(id g, SEL s, id d) {
  id p = cloudsRealRule(g, s, d);
  if (p && d) @try {
      cloudsNewRule(p, d);
    } @catch (NSException *y) { cloudsOops(y); }
  return p;
}

// ---- what petit_boost.m calls ----
typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} CloudsHook;

static BOOL cloudsSwap(const CloudsHook *h, int n) { // all of them, or none if one is not as expected
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    if (!t || strcmp(t, h[i].types)) {
      note("clouds: this macOS is different (%s %s), doing nothing\n", h[i].name, t ?: "missing");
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

// when DXMT is loaded
static void cloudsStart(void) { cloudsWanted = isGame() && featureOn("clouds"); }

// at the first image DXMT makes, after swapsDevice() and before smoothDevice(): those two must go on seeing DXMT's own
// programs
static void cloudsDevice(id<MTLDevice> d) {
  @autoreleasepool {
    if (!cloudsWanted || cloudsGpu) return;
    cloudsGpu = [d retain];
    BOOL fit = chipHas(d, 7);
    if (@available(macOS 15.0, *)) {
    } else fit = NO;
    if (!fit) {
      note("clouds: this chip or this macOS cannot leave notes, doing nothing\n");
      return;
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:16
                                                                                height:16
                                                                             mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModePrivate;
    MTLRenderPassDescriptor *a = [MTLRenderPassDescriptor renderPassDescriptor];
    a.colorAttachments[0].texture = [[d newTextureWithDescriptor:t] autorelease];
    a.colorAttachments[0].loadAction = MTLLoadActionClear;
    // never sent to the chip, only asked for their classes
    id<MTLCommandBuffer> b = [[[d newCommandQueue] autorelease] commandBuffer];
    id r = [b renderCommandEncoderWithDescriptor:a];
    [r endEncoding];
    Class dc = object_getClass(d), bc = object_getClass(b), rc = object_getClass(r);
    // the game's rule cut in two, without writing
    MTLDepthStencilDescriptor *z = [[MTLDepthStencilDescriptor new] autorelease];
    z.depthWriteEnabled = NO;
    z.depthCompareFunction = MTLCompareFunctionEqual;
    cloudsLook[0] = [d newDepthStencilStateWithDescriptor:z];
    z.depthCompareFunction = MTLCompareFunctionGreater;
    cloudsLook[1] = [d newDepthStencilStateWithDescriptor:z];
    // never two programs at once
    cloudsWork = swapsQueue
                     ?: dispatch_queue_create("petit clouds", dispatch_queue_attr_make_with_qos_class(
                                                                  DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    const CloudsHook hooks[] = {
        {rc, "setRenderPipelineState:", "v24@0:8@16", (IMP)cloudsSetHook, &cloudsRealSet},
        {rc, "setDepthStencilState:", "v24@0:8@16", (IMP)cloudsDepthHook, &cloudsRealDepth},
        {rc, "setFragmentBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)cloudsPixelHook, &cloudsRealPixel},
        {rc, "setFragmentBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)cloudsPixelAtHook, &cloudsRealPixelAt},
        {rc, "setVertexBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)cloudsVertexHook, &cloudsRealVertex},
        {rc, "setVertexBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)cloudsVertexAtHook, &cloudsRealVertexAt},
        {rc, "useResource:usage:stages:", "v40@0:8@16Q24Q32", (IMP)cloudsUseHook, &cloudsRealUse},
        {rc, "endEncoding", "v16@0:8", (IMP)cloudsEndHook, &cloudsRealEnd},
        {rc, "setCullMode:", "v24@0:8Q16", (IMP)cloudsCullHook, &cloudsRealCull},
        {rc, "setFrontFacingWinding:", "v24@0:8Q16", (IMP)cloudsWindingHook, &cloudsRealWinding},
        {rc, "setDepthClipMode:", "v24@0:8Q16", (IMP)cloudsClipHook, &cloudsRealClip},
        {rc, "setTriangleFillMode:", "v24@0:8Q16", (IMP)cloudsFillHook, &cloudsRealFill},
        {rc, "setDepthBias:slopeScale:clamp:", "v28@0:8f16f20f24", (IMP)cloudsBiasHook, &cloudsRealBias},
        {rc, "setViewports:count:", "v32@0:8r^{?=dddddd}16Q24", (IMP)cloudsViewsHook, &cloudsRealViews},
        {rc, "setScissorRects:count:", "v32@0:8r^{?=QQQQ}16Q24", (IMP)cloudsCutsHook, &cloudsRealCuts},
        {rc, "drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:", "v56@0:8Q16Q24Q32Q40Q48",
         (IMP)cloudsDrawHook, &cloudsRealDraw},
        {rc, "drawPrimitives:indirectBuffer:indirectBufferOffset:", "v40@0:8Q16@24Q32", (IMP)cloudsIndirectHook,
         &cloudsRealIndirect},
        {rc,
         "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:",
         "v80@0:8Q16Q24Q32@40Q48Q56q64Q72", (IMP)cloudsIndexedHook, &cloudsRealIndexed},
        {rc, "drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:",
         "v64@0:8Q16Q24@32Q40@48Q56", (IMP)cloudsBothHook, &cloudsRealBoth},
        {dc, "newDepthStencilStateWithDescriptor:", "@24@0:8@16", (IMP)cloudsRuleHook, &cloudsRealRule},
        {dc, "newRenderPipelineStateWithDescriptor:options:reflection:error:", "@48@0:8@16Q24^@32^@40",
         (IMP)cloudsPipeHook, &cloudsRealPipe},
        {bc, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)cloudsNewHook, &cloudsRealNew}};
    if (!r || !cloudsLook[0] || !cloudsLook[1] || !cloudsSwap(hooks, sizeof hooks / sizeof *hooks)) return;
    atomic_store(&cloudsRoom, CLOUDS_WANTED);
    atomic_store(&cloudsOn, 1);
    atomic_store(&cloudsReady, 1);
    note("clouds: ready\n");
  }
}
