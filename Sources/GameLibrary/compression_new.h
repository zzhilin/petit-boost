// Image compression on a chip that nobody here has measured. A part of compression.h, which explains the whole.
//
// 1. What can this chip compress? Before the M5 no chip compresses an image that shaders may write. There only the
//    images that are drawn can gain, and all the rest of compression.h stays off. Metal tells without any work for the
//    chip: a compressed image needs a little more memory, for the notes about its blocks.
// 2. Is it right on this chip? Pairs of images, one compressed and one as DXMT makes them, get the same treatment:
//    drawing with and without mixing, clearing, half covered blocks, and all kinds of copies, in every format, with odd
//    sizes, several levels and slices. After each step both must show the same in every pixel, read by a compute job or
//    while drawing, with and without a filter. Until this has passed, all images stay as DXMT makes them.
//    A new chip, macOS or build of this library gets the long test once, some thousand copies, because one known fault
//    shows only once in a thousand copies. Later starts repeat a short one.
#define CZ_SHORT 12
#define CZ_LONG 600
#define CZ_ROOM (5 << 20) // bytes for the copies from and to memory

// the option "pixel format view" makes a difference for such an image: it would be compressed without
static BOOL czGains(id<MTLDevice> device, MTLTextureDescriptor *d) {
  MTLTextureUsage usage = d.usage;
  d.usage = usage & ~MTLTextureUsagePixelFormatView;
  NSUInteger without = [device heapTextureSizeAndAlignWithDescriptor:d].size;
  d.usage = usage | MTLTextureUsagePixelFormatView;
  NSUInteger with = [device heapTextureSizeAndAlignWithDescriptor:d].size;
  d.usage = usage;
  return without > with;
}

enum { CZ_DRAWN = 1, CZ_WRITTEN = 2 }; // images that are only drawn, and those that shaders may write

static int czCan(id<MTLDevice> device) {
  if (!chipIsNew(device)) return CZ_DRAWN | CZ_WRITTEN;
  if (!chipHas(device, 7)) return 0; // not a chip of an Apple silicon Mac
  int can = 0;
  @autoreleasepool {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:2048
                                                                                height:2048
                                                                             mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    if (czGains(device, d)) can |= CZ_DRAWN;
    d.usage |= MTLTextureUsageShaderWrite;
    if (can && chipHas(device, 10) && czGains(device, d)) can |= CZ_WRITTEN;
  }
  return can;
}

// ---------- copies into a part of an image ----------
// The M5 has a weak spot there, see compression.h, and nobody knows about the others. So on a new chip such a copy
// takes a way around: the whole level goes into a plain image, the copy goes there, and the whole level comes back.
// That is slow, so this kind of image is remembered and not compressed again.

static BOOL czNew;  // not an M5
static char czOurs; // on each image compressed on a new chip: the usage DXMT wanted, 0 = an image of the test
static void (*czWholeTT)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                         MTLOrigin);
static _Thread_local id<MTLTexture> czSpare; // the plain image, for one level

static void czLevel(id e, id t, NSUInteger slice, NSUInteger level, BOOL back) { // into the plain image, or back
  SEL s = @selector(copyFromTexture:
                        sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel
                                   :destinationOrigin:);
  MTLOrigin o = {0, 0, 0};
  MTLSize z = {czSpare.width, czSpare.height, 1};
  if (back) czWholeTT(e, s, czSpare, 0, 0, o, z, t, slice, level, o);
  else czWholeTT(e, s, t, slice, level, o, z, czSpare, 0, 0, o);
}

CZ_RARE static void czAvoid(id<MTLTexture> t, uint32_t usage) {
  CzKind k = {(uint32_t)t.pixelFormat, usage, (uint32_t)t.width, (uint32_t)t.height, (uint32_t)t.mipmapLevelCount,
              (uint32_t)t.arrayLength};
  if (!usage || czIsUnsafe(&k)) return;
  if (czUnsafeCount == CZ_KINDS) { // too many to remember: no new ones at all
    atomic_store(&czHold, 1);
    return;
  }
  czRemember(k);
  note("compression: %ux%u format %u usage %u gets copies into a part, new ones like it stay as they are\n", k.w, k.h,
       k.format, k.usage);
}

// gives the plain image, or nil: copy as usual. The caller copies into it and then calls czLevel()
static id<MTLTexture> czAround(id e, id<MTLTexture> t, NSUInteger slice, NSUInteger level, MTLSize z) {
  NSNumber *usage = czNew ? objc_getAssociatedObject(t.parentTexture ?: t, &czOurs) : nil;
  if (!usage) return nil;
  MTLSize all = {MAX(t.width >> level, 1ul), MAX(t.height >> level, 1ul), 1};
  if (z.width >= all.width && z.height >= all.height) return nil;
  czAvoid(t.parentTexture ?: t, usage.unsignedIntValue);
  // kept for the next copy: the chip does everything in the order in which it was written down
  if (czSpare.width != all.width || czSpare.height != all.height || czSpare.pixelFormat != t.pixelFormat) {
    [czSpare release];
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.pixelFormat = t.pixelFormat;
    d.width = all.width;
    d.height = all.height;
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
    czSpare = [t.device newTextureWithDescriptor:d];
    [d release];
  }
  if (czSpare) czLevel(e, t, slice, level, NO);
  return czSpare;
}

// ---------- the test ----------

// DXMT's format for typeless images, the bits of a channel, and all formats such an image is looked at with
static const struct {
  uint8_t image, bits, count, view[5];
} czSorts[] = {{70, 8, 5, {70, 71, 72, 73, 74}},
               {115, 16, 5, {115, 110, 112, 113, 114}},
               {80, 8, 2, {80, 81}},
               {63, 16, 5, {63, 60, 62, 64, 65}},
               {91, 10, 2, {91, 90}},
               {13, 8, 4, {13, 10, 12, 14}},
               {23, 16, 5, {23, 20, 22, 24, 25}},
               {33, 8, 4, {33, 30, 32, 34}},
               {53, 32, 3, {53, 54, 55}},
               {103, 32, 3, {103, 104, 105}},
               {123, 32, 3, {123, 124, 125}}};

enum { CZ_SORTS = sizeof czSorts / sizeof *czSorts };

static NSString *const czShaderPairs =
    @"#include <metal_stdlib>\nusing namespace metal; constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);\n"
     // noise, one colour, or a slope, in turns of 32 pixels: some blocks can be packed well, some not at all
     "static uint4 v(uint2 p, uint k) { uint n = p.x * 73856093u ^ p.y * 19349663u ^ k; n = (n ^ n >> 13) * 1540483477u; n ^= n >> 15; uint b = (p.x >> 5) * 7 + (p.y >> 5) * 13 + k & 3; return (b == 0 ? uint4(n, n >> 8, n >> 16, n >> 24) : b == 1 ? uint4(k, k >> 3, k >> 5, k >> 7) : uint4(p.x + k, p.y, p.x + p.y, p.x * 2)) * 0x01010101u; }\n"
     "vertex float4 area(uint i [[vertex_id]], constant uint4 &k [[buffer(0)]]) { if (!k.w) return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); float2 c[3] = {{-1.2, -1.1}, {0.8, -0.6}, {-0.4, 0.7}}; return float4(c[i] + float2(k.x >> i * 4 & 15, k.x >> i * 4 + 12 & 15) / 30, 0, 1); }\n"
     "fragment float4 draw0(float4 p [[position]], constant uint4 &k [[buffer(0)]]) { return float4(v(uint2(p.xy), k.x) & k.y) / k.y; }\n"
     "fragment uint4 draw1(float4 p [[position]], constant uint4 &k [[buffer(0)]]) { return v(uint2(p.xy), k.x) & uint4(k.yyy, k.z); }\n"
     "fragment int4 draw2(float4 p [[position]], constant uint4 &k [[buffer(0)]]) { return int4(v(uint2(p.xy), k.x) & k.y >> 1); }\n"
     "static bool mixed(texture2d<float> a, texture2d<float> b, uint2 p, uint l) { float2 c = (float2(p) + 0.8) / float2(a.get_width(l), a.get_height(l)); return any(as_type<uint4>(a.sample(s, c, level(l + 0.5))) != as_type<uint4>(b.sample(s, c, level(l + 0.5)))); }\n"
     "static bool mixed(texture2d<uint>, texture2d<uint>, uint2, uint) { return false; }\nstatic bool mixed(texture2d<int>, texture2d<int>, uint2, uint) { return false; }\n"
     "template <typename T> static void look(texture2d<T> a, texture2d<T> b, uint2 p, uint2 k, device atomic_uint *n) { if (any(as_type<uint4>(a.read(p, k.x)) != as_type<uint4>(b.read(p, k.x))) || (k.y && mixed(a, b, p, k.x))) atomic_fetch_add_explicit(n, 1, memory_order_relaxed); }\n"
     "#define LOOK(T, N) kernel void look##N(texture2d<T> a [[texture(0)]], texture2d<T> b [[texture(1)]], constant uint2 &k [[buffer(0)]], device atomic_uint *n [[buffer(1)]], uint2 p [[thread_position_in_grid]]) { look(a, b, p, k, n); } fragment void see##N(float4 p [[position]], texture2d<T> a [[texture(0)]], texture2d<T> b [[texture(1)]], constant uint2 &k [[buffer(0)]], device atomic_uint *n [[buffer(1)]]) { look(a, b, uint2(p.xy), k, n); }\nLOOK(float, 0)\nLOOK(uint, 1)\nLOOK(int, 2)\n";

typedef struct {
  id<MTLTexture> image[2]; // 0 compressed, 1 as DXMT makes it
  int sort, w, h, levels, slices;
} CzPair;

enum { CZ_LOOKS = 16 }; // in one round

typedef struct {
  id<MTLDevice> device;
  id<MTLCommandQueue> queue;
  id<MTLCommandBuffer> cb;
  id<MTLLibrary> lib;
  id<MTLRenderPipelineState> draw[126], see[3];
  id<MTLComputePipelineState> look[3];
  id<MTLBuffer> count, from, to;
  uint32_t dice;
  int looks;
  NSUInteger back;             // bytes copied to memory in this round
  const char *after[CZ_LOOKS]; // what was done before each look
  BOOL failed;                 // something could not be made
} CzPairs;

static int czDice(CzPairs *t, int sides) {
  t->dice ^= t->dice << 13;
  t->dice ^= t->dice >> 17;
  t->dice ^= t->dice << 5;
  return (int)(t->dice % (uint32_t)sides);
}

// what a shader gets from this format: 0 fractions, 1 whole numbers, 2 whole numbers with a sign
static int czNumbers(int format) { return format == 91 || format % 10 == 3 ? 1 : format % 10 == 4 ? 2 : 0; }

static id<MTLTexture> czPairView(CzPairs *t, id<MTLTexture> image, int format, int level, int levels, int slice) {
  id<MTLTexture> v = [[image newTextureViewWithPixelFormat:format
                                               textureType:MTLTextureType2D
                                                    levels:NSMakeRange(level, levels)
                                                    slices:NSMakeRange(slice, 1)] autorelease];
  if (!v) t->failed = YES;
  return v;
}

static id<MTLRenderPipelineState> czPairPipe(CzPairs *t, NSString *name, int format, BOOL mix) {
  MTLRenderPipelineDescriptor *d = [[[MTLRenderPipelineDescriptor alloc] init] autorelease];
  d.vertexFunction = [[t->lib newFunctionWithName:@"area"] autorelease];
  d.fragmentFunction = [[t->lib newFunctionWithName:name] autorelease];
  MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
  c.pixelFormat = format;
  c.blendingEnabled = mix;
  c.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
  c.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
  id<MTLRenderPipelineState> p = [t->device newRenderPipelineStateWithDescriptor:d error:NULL];
  if (!p) t->failed = YES;
  return p;
}

enum { CZ_WIPE = 1, CZ_PAINT = 2 };

// Clears a level or draws a triangle that covers a part of it, or both. Its edges run right through the blocks.
static void czPairDraw(CzPairs *t, CzPair *p, int level, int slice, int what, int first) {
  int bits = czSorts[p->sort].bits, format = czSorts[p->sort].view[czDice(t, czSorts[p->sort].count)],
      numbers = czNumbers(format);
  // without the bits that make a 16 or 32-bit fraction "not a number"
  uint32_t most = bits == 32 ? (numbers ? 0xbfffffff : 0xffffff) : bits == 16 ? 0xbfff : (1 << bits) - 1;
  uint32_t k[4] = {czDice(t, 1 << 30), most, bits == 10 ? 3 : most, 1};
  if ((what & CZ_PAINT) && !t->draw[format])
    t->draw[format] = czPairPipe(t, [NSString stringWithFormat:@"draw%d", numbers], format, !numbers && bits < 32);
  // only fractions that need no rounding: there a clear colour may differ by one step, which is harmless
  // (not sRGB, not with a sign, not 16 bits)
  double part = numbers ? 25 : bits < 16 && format != 71 && format != 81 && format % 10 != 2 ? 1 / 3.0 : 1;
  int colour = czDice(t, 256);
  for (int i = first; i < 2; i++) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.texture = czPairView(t, p->image[i], format, level, 1, slice);
    c.loadAction = what & CZ_WIPE ? MTLLoadActionClear : MTLLoadActionLoad;
    c.clearColor = MTLClearColorMake((colour & 3) * part, (colour >> 2 & 3) * part, (colour >> 4 & 3) * part,
                                     (colour >> 6) * (bits == 10 && numbers ? 1 : part));
    c.storeAction = MTLStoreActionStore;
    if (t->failed) return;
    id<MTLRenderCommandEncoder> e = [t->cb renderCommandEncoderWithDescriptor:d];
    if (what & CZ_PAINT) {
      [e setRenderPipelineState:t->draw[format]];
      [e setVertexBytes:k length:sizeof k atIndex:0];
      [e setFragmentBytes:k length:sizeof k atIndex:0];
      [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }
    [e endEncoding];
  }
}

// Counts the pixels that differ, in all levels and slices. The fault known from the M5 shows only in the first look
// after a copy, so there is one after each step.
static void czPairLook(CzPairs *t, CzPair *p, const char *after, int format) {
  if (!format) format = czSorts[p->sort].view[czDice(t, czSorts[p->sort].count)];
  int numbers = czNumbers(format), at = t->looks++, drawing = czDice(t, 2);
  t->after[at] = after;
  if (drawing && !t->see[numbers])
    t->see[numbers] = czPairPipe(t, [NSString stringWithFormat:@"see%d", numbers], 0, NO);
  for (int i = 0; i < p->slices * p->levels; i++) {
    int s = i / p->levels, l = i % p->levels, w = MAX(p->w >> l, 1), h = MAX(p->h >> l, 1);
    id<MTLTexture> v[2];
    for (int j = 0; j < 2; j++) v[j] = czPairView(t, p->image[j], format, 0, p->levels, s);
    if (t->failed) return;
    uint32_t k[4] = {l, !numbers && czSorts[p->sort].bits < 32, 0, 0}; // the level, and whether a filter is possible
    if (drawing) {
      MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
      d.renderTargetWidth = w;
      d.renderTargetHeight = h;
      d.defaultRasterSampleCount = 1;
      id<MTLRenderCommandEncoder> e = [t->cb renderCommandEncoderWithDescriptor:d];
      [e setRenderPipelineState:t->see[numbers]];
      [e setVertexBytes:k length:sizeof k atIndex:0];
      [e setFragmentBytes:k length:sizeof k atIndex:0];
      [e setFragmentTextures:v withRange:NSMakeRange(0, 2)];
      [e setFragmentBuffer:t->count offset:at * 4 atIndex:1];
      [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [e endEncoding];
    } else {
      id<MTLComputeCommandEncoder> e = [t->cb computeCommandEncoder];
      [e setComputePipelineState:t->look[numbers]];
      [e setBytes:k length:sizeof k atIndex:0];
      [e setTextures:v withRange:NSMakeRange(0, 2)];
      [e setBuffer:t->count offset:at * 4 atIndex:1];
      [e dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
      [e endEncoding];
    }
  }
}

enum { CZ_FROM_MEMORY, CZ_FROM_IMAGE, CZ_TO_MEMORY };

// one copy for each of the two images; q: the other pair, when images are copied
static void czPairCopy(CzPairs *t, id<MTLBlitCommandEncoder> e, int how, CzPair *p, CzPair *q, int level, int slice,
                       MTLOrigin o, MTLSize z) {
  NSUInteger row = z.width * czBytes(czSorts[p->sort].image), all = row * z.height, at = t->back;
  if (how != CZ_FROM_IMAGE && at + all > CZ_ROOM) return;
  if (how == CZ_TO_MEMORY) t->back += (all + 255) & ~255ul;
  for (int j = 0; j < 2; j++)
    if (how == CZ_FROM_MEMORY)
      [e copyFromBuffer:t->from
                 sourceOffset:at
            sourceBytesPerRow:row
          sourceBytesPerImage:all
                   sourceSize:z
                    toTexture:p->image[j]
             destinationSlice:slice
             destinationLevel:level
            destinationOrigin:o];
    else if (how == CZ_FROM_IMAGE) // from the same place, or for a part from the opposite one
      [e copyFromTexture:q->image[j]
                sourceSlice:slice
                sourceLevel:level
               sourceOrigin:MTLOriginMake((p->w >> level) - o.x - z.width, o.y, 0)
                 sourceSize:z
                  toTexture:p->image[j]
           destinationSlice:slice
           destinationLevel:level
          destinationOrigin:o];
    else
      [e copyFromTexture:p->image[j]
                       sourceSlice:slice
                       sourceLevel:level
                      sourceOrigin:o
                        sourceSize:z
                          toBuffer:t->to
                 destinationOffset:at + j * CZ_ROOM
            destinationBytesPerRow:row
          destinationBytesPerImage:all];
}

static void czPairWhole(CzPairs *t, int how, CzPair *p, CzPair *q, int level, int slice) {
  id<MTLBlitCommandEncoder> e = [t->cb blitCommandEncoder];
  czPairCopy(t, e, how, p, q, level, slice, MTLOriginMake(0, 0, 0),
             MTLSizeMake(MAX(p->w >> level, 1), MAX(p->h >> level, 1), 1));
  [e endEncoding];
}

// a border at a multiple of 8, 16, 32 or 64 pixels, or right beside it
static int czBorder(CzPairs *t, int least, int most) {
  int step = 8 << czDice(t, 4), at = (least + czDice(t, most - least + 1)) / step * step + czDice(t, 3) - 1;
  return at < least ? least : at > most ? most : at;
}

// where a part ends. Mostly a few pixels into a new piece of 256: there the known fault of the M5 sits
static int czPartEnd(CzPairs *t, int start, int size) {
  int end = (start & ~15) + 256 * (1 + czDice(t, size / 256)) + 1 + czDice(t, 15);
  return end <= size && czDice(t, 4) ? end : czBorder(t, start + 1, size);
}

// Eight large parts, one over the other, because that fault needs blocks that were filled by such a copy before. If the
// copies went straight into the compressed image, this test would find it on an M5 after some 20 rounds.
static void czPairParts(CzPairs *t, int how, CzPair *p, CzPair *q) {
  id<MTLBlitCommandEncoder> e = [t->cb blitCommandEncoder];
  for (int i = 0; i < 8; i++) {
    int x = czBorder(t, 0, p->w / 2), y = czBorder(t, 0, p->h / 2);
    czPairCopy(t, e, how, p, q, 0, 0, MTLOriginMake(x, y, 0),
               MTLSizeMake(czPartEnd(t, x, p->w) - x, czPartEnd(t, y, p->h) - y, 1));
  }
  [e endEncoding];
}

static BOOL czPairMake(CzPairs *t, CzPair *p, BOOL written) {
  MTLTextureDescriptor *d = [[[MTLTextureDescriptor alloc] init] autorelease];
  d.textureType = p->slices > 1 ? MTLTextureType2DArray : MTLTextureType2D;
  d.pixelFormat = czSorts[p->sort].image;
  d.width = p->w;
  d.height = p->h;
  d.mipmapLevelCount = p->levels;
  d.arrayLength = p->slices;
  d.storageMode = MTLStorageModePrivate;
  d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | (written ? MTLTextureUsageShaderWrite : 0);
  if (!czGains(t->device, d)) return NO; // both would be the same, and nothing would be tested
  for (int i = 0; i < 2; i++) {
    if (i) d.usage |= MTLTextureUsagePixelFormatView;
    p->image[i] = [[t->device newTextureWithDescriptor:d] autorelease];
    if (!p->image[i]) t->failed = YES;
    else if (!i) objc_setAssociatedObject(p->image[i], &czOurs, @0, OBJC_ASSOCIATION_RETAIN); // see czAround()
  }
  return !t->failed;
}

static BOOL czPairRun(CzPairs *t) {
  [t->cb commit];
  [t->cb waitUntilCompleted];
  BOOL ok = t->cb.status == MTLCommandBufferStatusCompleted;
  t->cb = [t->queue commandBuffer];
  return ok;
}

typedef struct {
  int wrong, rounds; // wrong: pixels, -1 = the test could not run
  int layout;        // was damage seen through another channel layout? 1 yes, 2 no
  char where[160];
} CzResult;

static void czPairRound(CzPairs *t, int round, BOOL written, CzResult *r) {
  // the sizes of a game are rarely multiples of anything; every 50th round has a big image
  static const int sizes[][2] = {{1288, 719}, {333, 777}, {1025, 1023}, {256, 256}};
  int s = round % CZ_SORTS, any = czDice(t, 6), level, slice;
  BOOL big = round % 50 == 1;
  CzPair p = {.sort = s, .w = 256 + czDice(t, 900), .h = 256 + czDice(t, 900)}, q;
  if (any < 4) p.w = sizes[any][0], p.h = sizes[any][1];
  if (big) p.w = 2560, p.h = 1440;
  p.levels = big || czDice(t, 2) ? 1 : 1 + czDice(t, 7);
  p.slices = big || czDice(t, 4) ? 1 : 2;
  q = p;
  uint32_t *n = t->count.contents;
  memset(n, 0, CZ_LOOKS * 4);
  t->looks = 0;
  t->back = 0;
  t->cb = [t->queue commandBuffer];
  if (!czPairMake(t, &p, written) || !czPairMake(t, &q, written)) return;
  for (int i = 0; i < p.levels * p.slices; i++) {
    czPairDraw(t, &p, i % p.levels, i / p.levels, CZ_WIPE | CZ_PAINT, 0);
    czPairDraw(t, &q, i % p.levels, i / p.levels, CZ_WIPE | CZ_PAINT, 0);
  }
  czPairLook(t, &p, "clearing and drawing", 0);
#define CZ_SOMEWHERE level = czDice(t, p.levels), slice = czDice(t, p.slices)
  CZ_SOMEWHERE;
  czPairDraw(t, &p, level, slice, CZ_PAINT, 0);
  czPairLook(t, &p, "drawing on top", 0);
  CZ_SOMEWHERE;
  czPairDraw(t, &p, level, slice, CZ_WIPE, 0);
  czPairLook(t, &p, "clearing", 0);
  czPairDraw(t, &p, 0, 0, CZ_PAINT, 0);
  czPairParts(t, CZ_TO_MEMORY, &p, NULL);
  czPairWhole(t, CZ_TO_MEMORY, &p, NULL, level, slice);
  NSUInteger back = t->back;
  t->back = czDice(t, 1000) * 16;
  czPairWhole(t, CZ_FROM_MEMORY, &p, NULL, level, slice);
  czPairLook(t, &p, "a copy from memory", 0);
  czPairParts(t, CZ_FROM_MEMORY, &p, NULL);
  czPairLook(t, &p, "copies of parts from memory", 0);
  czPairParts(t, CZ_FROM_IMAGE, &p, &q);
  czPairLook(t, &p, "copies of parts from an image", 0);
  CZ_SOMEWHERE;
  czPairWhole(t, CZ_FROM_IMAGE, &q, &p, level, slice);
  czPairLook(t, &q, "a copy from an image", 0);
  czPairParts(t, CZ_FROM_IMAGE, &q, &p);
  czPairLook(t, &q, "copies of parts from an image", 0);
  if (t->failed || !czPairRun(t)) {
    r->wrong = -1;
    return;
  }
  const char *where = NULL;
  int wrong = 0;
  for (int i = 0; i < t->looks; i++) {
    if (n[i] && !where) where = t->after[i];
    wrong += n[i];
  }
  if (memcmp(t->to.contents, (char *)t->to.contents + CZ_ROOM, back)) {
    wrong++;
    if (!where) where = "copies to memory";
  }
  if (wrong)
    snprintf(r->where, sizeof r->where, "after %s, %dx%d format %d, %d levels, %d slices, round %d", where, p.w, p.h,
             czSorts[s].image, p.levels, p.slices, round);
  r->wrong = wrong;
  r->rounds++;
  if (round || wrong) return;
  // Would this test notice wrong pixels? Drawing into only one of the two must be noticed. And a look through another
  // channel layout shows damage on the M5; a chip where it does not is no worse, but good to know.
  t->looks = 0;
  czPairLook(t, &q, "", MTLPixelFormatR32Uint);
  t->failed = NO; // no such view: also fine
  r->layout = czPairRun(t) && n[0] ? 1 : 2;
  t->looks = 1;
  czPairDraw(t, &p, 0, 0, CZ_WIPE | CZ_PAINT, 1);
  czPairLook(t, &p, "", 0);
  if (t->failed || !czPairRun(t) || !n[1]) r->wrong = -1;
}

// in the background, stops at the first fault
static CzResult czTestPairs(id<MTLDevice> device, int rounds, BOOL written) {
  CzResult r = {0};
  @autoreleasepool {
    CzPairs t = {.device = device, .dice = (uint32_t)czNanos() | 1}; // other sizes and places at every start
    t.queue = [[device newCommandQueue] autorelease];
    t.lib = [[device newLibraryWithSource:czShaderPairs options:nil error:NULL] autorelease];
    for (int i = 0; i < 3; i++) {
      id<MTLFunction> f = [[t.lib newFunctionWithName:[NSString stringWithFormat:@"look%d", i]] autorelease];
      t.look[i] = f ? [[device newComputePipelineStateWithFunction:f error:NULL] autorelease] : nil;
      if (!t.look[i]) t.failed = YES;
    }
    t.count = [[device newBufferWithLength:CZ_LOOKS * 4 options:MTLResourceStorageModeShared] autorelease];
    t.from = [[device newBufferWithLength:CZ_ROOM options:MTLResourceStorageModeShared] autorelease];
    t.to = [[device newBufferWithLength:CZ_ROOM * 2 options:MTLResourceStorageModeShared] autorelease];
    if (!t.queue || !t.count || !t.from || !t.to) t.failed = YES;
    uint32_t *b = t.from.contents; // noise and slopes in turns, and never "not a number"
    for (uint32_t i = 0; b && i < CZ_ROOM / 4; i++)
      b[i] = (i >> 12 & 1 ? i * 0x01010101 : i * 2654435761u) & 0xbfffbfff;
    for (int i = 0; i < rounds && !t.failed && !r.wrong; i++) @autoreleasepool {
        czPairRound(&t, i, written && (i & 1), &r);
      }
    if (t.failed || (!r.wrong && !r.layout)) r.wrong = -1;
    [czSpare release];
    czSpare = nil;
    for (int i = 0; i < 126; i++) [t.draw[i] release];
    for (int i = 0; i < 3; i++) [t.see[i] release];
  }
  return r;
}
