// gpu_fix.h: cheaper texture reads and divisions in the shaders DXMT hands to Metal. A module of Petit Boost.
//
// Why: DXMT writes "never go below detail level X" into every ordinary texture read (Sample, SampleBias, SampleCmp,
// SampleGrad), but it always fills in 0 for X, and below 0 there is nothing. The picture is the same without it. The
// graphics chip, however, reads some pictures at half speed when such a limit is there (above all depth pictures
// without smoothing), and the shader needs extra steps for it. What: just before a pixel shader goes to Metal, X
// becomes the fixed number 0, which Metal's compiler then leaves out. Nothing else changes. Gain, in tests only
// (5120x2880, M5 Max): full-screen effects that read textures this way took up to 46% less time, random ones 11 to 13%
// less in total. Effects that name the detail level themselves (SampleLevel, Load, Gather) are fast already and stay as
// they are. Why pictures stay the same: 0 is exactly what DXMT v0.81 supplies (TextureMetadata(.., 0) in
// src/dxmt/dxmt_context.cpp), and the chip treats "not below 0" and "no limit" alike (1746 million reads compared, 37
// pixel formats, all kinds of textures). Metal may also rearrange sums when a value disappears, so the value stays in
// use, see gfRewrite. 4314 random shaders gave the same picture as before, down to the last bit of every 32-bit number.
// All of this was tested with macOS 26.7.3 on an M5 Max, and the 50 test pictures again with 27.3.1. How: DXMT's
// library contains the tools that turn a Metal library into text and back. This module borrows them. It works on a copy
// in memory. DXMT's shader store on disk is not touched, so switching this off brings the old shaders back at the next
// start. Any doubt (another DXMT build, text that looks different, a limit from the game itself) means: the shader
// stays exactly as DXMT made it.
//
// Uses from petit_boost.m: note(), isGame(), featureOn(), and fitsLibrary() from fits.h. Switch name: "texture-reads"
// (on by default). A second change makes divisions cheaper. Its pictures are equal only within rounding:
// gpu_fixDivision, see below. petit_boost.m switches it on.

#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <CommonCrypto/CommonDigest.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// Which shaders are changed? Every one costs 1 to 2 ms of processor time when it is loaded, and Metal has to translate
// it once more. So only those that gained something in the tests: at least one picture is read 3 times (or with the
// shader's own slopes, SampleGrad), and there are at most 4 inputs from the vertex shader. Full-screen effects have one
// or two inputs, materials more, and materials gained nothing.
static int gpu_fixReads = 3, gpu_fixInputs = 4;

// Set to YES before gpu_fixStart() to let x / y be calculated as x * (1 / y) in pixel and compute shaders that carry no
// permission to rearrange calculations. In the game these are about 110 shaders with 730 divisions. All its other
// shaders have that permission already. Direct3D 11 explicitly allows this, but THE PICTURE CHANGES: in tests in 0.002%
// to 0.6% of the pixels, nearly always only in the last digit of a 32-bit number. In a still 5K test picture 1 of
// 11,000 pixels changed by one brightness step of 255, in a moving test scene 1 of 500, nearly all by one step. Where a
// rounding decides a comparison (the edge of a shadow) a single pixel can change visibly. Gain in tests with the game's
// own shaders on random pictures: 12% less time in total, 20 to 49% in the four for soft shadows. It also costs
// processor time, because then every pixel and compute shader is looked at.
static BOOL gpu_fixDivision = NO;

// swaps.h exchanges a few lines in single shaders (its files *.patch). It uses the same way in: a shader is turned into
// text only once. Order: the patch first, on DXMT's own text, then the two changes above on what came out. NULL: there
// are no patches.
// is there a patch for the shader with this full name?
static const void *(*gpu_fixPatchFor)(const char *shader);
// the patched text (freed here), or NULL if the patch does not fit this text
static char *(*gpu_fixPatch)(const void *patch, const char *text);
// how it went. No problem: here is the library with the patch, and one without it. Returns if it can be used
static BOOL (*gpu_fixPatched)(const void *patch, const char *problem, id patched, id unpatched);
// swaps.h needs DXMT's tools, even if "texture-reads" is off
static BOOL gpu_fixTools = NO;

// ---------- DXMT's own tools (LLVM 15 inside winemetal_real.so) ----------
// All sizes and layouts below belong to exactly this build, DXMT v0.81 as shipped with Petit Mac 0.2.5. Any other
// build: do nothing.
static const uint8_t gfBuild[16] = {0x5A, 0x8B, 0xF9, 0xF8, 0x3E, 0xAB, 0x35, 0x3C,
                                    0xA3, 0xBB, 0x7E, 0x88, 0xDE, 0xE0, 0x90, 0x76};

typedef struct {
  const char *p;
  size_t n;
} GfRef;

typedef struct {
  GfRef bytes, name;
} GfMem;

typedef struct {
  void *call;
  long with;
} GfCallback;

// llvm::SmallVector<char>
typedef struct {
  char *p;
  uint64_t n, room;
} GfBytes;

// llvm::raw_svector_ostream
typedef struct {
  void *table;
  int kind;
  char *a, *b, *c;
  bool colour;
  void *tied;
  int mode;
  GfBytes *to;
} GfStream;

static struct {
  void (*newContext)(void *), (*freeContext)(void *), (*oldPointers)(void *, bool);
  void (*parse)(void **module, GfMem in, void *problem, void *context, GfCallback layout);
  void (*print)(void *module, GfStream *to, void *notes, bool order, bool debug);
  bool (*broken)(void *module, void *to, bool *debugInfo);
  void (*write)(void *writer, void *module, GfStream *to);
  void (*freeModule)(void *), (*freeStream)(void *), (*release)(void *);
  char *streamTable;
  uintptr_t from, to; // where DXMT's code sits in memory
} gf;

static BOOL gfOwn; // the two changes of this file are wanted
static _Atomic long gfSeen, gfChanged, gfReads, gfDivisions, gfFailed, gfMicros;

static bool gfFindTools(void) {
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *file = _dyld_get_image_name(i), *base = file ? strrchr(file, '/') : NULL;
    if (!base || strcmp(base, "/winemetal_real.so")) continue;
    const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(i);
    bool same = false;
    if (!h || h->magic != MH_MAGIC_64) return false;
    const struct load_command *c = (const struct load_command *)(h + 1);
    for (uint32_t k = 0; k < h->ncmds; k++, c = (const struct load_command *)((const char *)c + c->cmdsize))
      if (c->cmd == LC_UUID) same = !memcmp(((const struct uuid_command *)c)->uuid, gfBuild, 16);
    if (!same) {
      note("texture reads: this is another DXMT build, doing nothing\n");
      return false;
    }
    unsigned long size = 0;
    uint8_t *code = getsegmentdata(h, "__TEXT", &size);
    void *lib = dlopen(file, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
    if (!code || !lib) return false;

    struct {
      void *to;
      const char *name;
    } need[] = {
        {&gf.newContext, "_ZN4llvm11LLVMContextC1Ev"},
        {&gf.freeContext, "_ZN4llvm11LLVMContextD1Ev"},
        {&gf.oldPointers, "_ZNK4llvm11LLVMContext17setOpaquePointersEb"},
        {&gf.parse,
         "_ZN4llvm7parseIRENS_15MemoryBufferRefERNS_12SMDiagnosticERNS_11LLVMContextENS_12function_refIFNS_8OptionalINSt3__112basic_stringIcNS7_11char_traitsIcEENS7_9allocatorIcEEEEEENS_9StringRefEEEE"},
        {&gf.print, "_ZNK4llvm6Module5printERNS_11raw_ostreamEPNS_24AssemblyAnnotationWriterEbb"},
        {&gf.broken, "_ZN4llvm12verifyModuleERKNS_6ModuleEPNS_11raw_ostreamEPb"},
        {&gf.write, "_ZN4dxmt8metallib14MetallibWriter5WriteERKN4llvm6ModuleERNS2_11raw_ostreamE"},
        {&gf.freeModule, "_ZN4llvm6ModuleD1Ev"},
        {&gf.freeStream, "_ZN4llvm11raw_ostreamD2Ev"},
        {&gf.streamTable, "_ZTVN4llvm19raw_svector_ostreamE"}};

    for (size_t k = 0; k < sizeof need / sizeof *need; k++)
      if (!(*(void **)need[k].to = dlsym(lib, need[k].name))) {
        note("texture reads: %s is missing, doing nothing\n", need[k].name);
        return false;
      }
    if (!(*(void **)&gf.release = dlsym(RTLD_DEFAULT, "_ZdlPv"))) return false;
    gf.from = (uintptr_t)code;
    gf.to = gf.from + size;
    return true;
  }
  return false;
}

_Static_assert(offsetof(GfStream, a) == 0x10 && offsetof(GfStream, mode) == 0x38 && offsetof(GfStream, to) == 0x40,
               "as in DXMT's library");

static GfStream gfStream(GfBytes *to, int buffered) {
  return (GfStream){gf.streamTable + 16, 0, NULL, NULL, NULL, false, NULL, buffered, to};
}

// "keep the layout written in the file"
static void *gfNoLayout(void *none, long with, const char *p, size_t n) {
  memset(none, 0, 32);
  return none;
}

// ---------- the change itself ----------
typedef struct {
  const char *p;
  size_t n;
} GfStr;

// the function in the text, and the limits found in it
typedef struct {
  const char *head, *stop;

  struct {
    GfStr name;
    int entry;
  } known[128];

  int many;
} GfText;

static inline bool gfIs(const char **p, const char *word) {
  size_t n = strlen(word);
  if (strncmp(*p, word, n)) return false;
  *p += n;
  return true;
}

static bool gfName(const char **p, GfStr *s) { // a value's name, for example %12
  const char *q = *p;
  if (*q++ != '%') return false;
  while ((*q >= '0' && *q <= '9') || (*q >= 'a' && *q <= 'z') || (*q >= 'A' && *q <= 'Z') || *q == '.' || *q == '_')
    q++;
  if (q == *p + 1) return false;
  *s = (GfStr){*p, (size_t)(q - *p)};
  *p = q;
  return true;
}

// The calculation behind a value: the text after "%12 = ". NULL if there is none.
static const char *gfRight(const GfText *t, GfStr v) {
  char want[80];
  int n = snprintf(want, sizeof want, "\n  %.*s = ", (int)v.n, v.p);
  if (n >= (int)sizeof want) return NULL;
  const char *p = strstr(t->head, want);
  return p && p < t->stop ? p + n : NULL;
}

// Is this number the limit that DXMT keeps next to a picture in the shader's table of inputs? It must be the lower half
// of a whole entry of that table, and the description of this entry must call it "meta_t" and the picture's number.
// Returns the entry, or -1.
static int gfIsLimit(const GfText *t, GfStr v) {
  const char *p = gfRight(t, v), *key = "!\"air.arg_name\", !\"";
  GfStr a;
  char want[64], *e;
  int found = 0;
  if (!p || !gfIs(&p, "bitcast i32 ") || !gfName(&p, &a) || !gfIs(&p, " to float\n")) return -1;
  if (!(p = gfRight(t, a)) || !gfIs(&p, "trunc i64 ") || !gfName(&p, &a) || !gfIs(&p, " to i32\n")) return -1;
  if (!(p = gfRight(t, a)) || !gfIs(&p, "load i64, i64 addrspace(2)* ") || !gfName(&p, &a) || !gfIs(&p, ", align 8\n"))
    return -1;
  if (!(p = gfRight(t, a)) || !gfIs(&p, "getelementptr inbounds %argument_buffer_struct")) return -1;
  while (*p && *p != '\n' && strncmp(p, ", i64 0, i32 ", 13)) p++;
  if (!gfIs(&p, ", i64 0, i32 ") || *p < '0' || *p > '9') return -1;
  long entry = strtol(p, &e, 10);
  if (*e != '\n') return -1;
  snprintf(want, sizeof want, " = !{i32 %ld, !\"air.indirect_constant\", ", entry);
  for (const char *q = t->stop; (q = strstr(q, want)); q++, found++) {
    const char *end = strchr(q, '\n'), *n = end ? memmem(q, end - q, key, strlen(key)) : NULL;
    if (!n || strncmp(n + strlen(key), "meta_t", 6)) return -1;
  }
  return found && entry < 256 ? (int)entry : -1;
}

// Finds the limit in a call that reads a picture, and the input before it. The two forms DXMT writes:
//   @air.sample_texture_2d.v4f32(picture, sampler, place, i1 true, <2 x i32> shift, i1 false, float BEFORE, float
//   LIMIT, i32 0) @air.sample_texture_2d_grad.v4f32(picture, sampler, place, <2 x float> slope, <2 x float> BEFORE,
//   float LIMIT, i1 true, <2 x i32> shift, i32 0)
// "i1 true, float .." in the first form means that the shader names the detail level itself. Such reads have no limit.
// Returns the table entry that the limit comes from, or -1.
static int gfLimit(GfText *t, const char *call, GfStr *before, GfStr *limit, int *wide) {
  const char *end = strchr(call, '\n'), *with = end ? memchr(call, '(', end - call) : NULL, *p;
  if (!with) return -1;
  *wide = 1;
  if (memmem(call, with - call, "_grad.", 6)) {
    if (!(p = memmem(with, end - with, ", float %", 9))) return -1;
    limit->p = p + 8;
    const char *q = p;
    while (q > with && strncmp(q, ", <2 x float> ", 14) && strncmp(q, ", <3 x float> ", 14)) q--;
    if (q == with) return -1;
    *wide = q[3] - '0';
    *before = (GfStr){q + 14, (size_t)(p - q - 14)};
    p += 8;
    if (!gfName(&p, limit) || (!gfIs(&p, ", i1 ") && !gfIs(&p, ", i32 0)\n"))) return -1;
  } else {
    if (!(p = memmem(with, end - with, ", i1 false, float ", 18))) return -1;
    before->p = p += 18;
    while (p < end && *p != ',') p++;
    before->n = p - before->p;
    if (!gfIs(&p, ", float ") || !gfName(&p, limit) || !gfIs(&p, ", i32 0)\n")) return -1;
  }
  if (before->n > 90 || limit->n > 60) return -1;
  for (int i = 0; i < t->many; i++)
    if (t->known[i].name.n == limit->n && !memcmp(t->known[i].name.p, limit->p, limit->n)) return t->known[i].entry;
  int entry = gfIsLimit(t, *limit);
  if (t->many < 128) {
    t->known[t->many].name = *limit;
    t->known[t->many++].entry = entry;
  }
  return entry;
}

// Returns the new text, or NULL when there is nothing to do (or anything looks unfamiliar).
// Metal may rearrange sums, and it orders their terms by what was read before them. If the limits simply disappeared,
// their table entries would not be read any more, and the last digit of a sum could change (it did in a quarter of the
// test shaders). So the entry stays in use: 0 times the limit is added to the input before it. The chip works that out
// once per draw, not per pixel. With this, not one bit changed in any test.
static char *gfRewrite(const char *text, long *reads) {
  static const char call[] = " @air.sample_";
  GfText t = {.head = strstr(text, "\ndefine ")};
  GfStr before, limit;
  int wide, entry, often[256] = {0};
  size_t many = 0;
  bool worth = false;
  // exactly one function, as DXMT makes them
  if (!t.head || !(t.stop = strstr(t.head, "\n}\n")) || strstr(t.stop, "\ndefine ") || strstr(text, "%pb0."))
    return NULL;
  for (const char *p = t.head; (p = strstr(p, call)) && p < t.stop; p++, many++)
    if ((entry = gfLimit(&t, p, &before, &limit, &wide)) >= 0) worth |= ++often[entry] >= gpu_fixReads || wide > 1;
  char *new = worth ? malloc(strlen(text) + many * 600 + 1) : NULL, *to = new;
  const char *from = text;
  if (!new) return NULL;
  for (const char *p = t.head; (p = strstr(p, call)) && p < t.stop; p++) {
    if (gfLimit(&t, p, &before, &limit, &wide) < 0) continue;
    const char *line = p;
    while (line[-1] != '\n') line--;
    long k = (*reads)++;
    int n = (int)before.n;
    memcpy(to, from, line - from);
    to += line - from;
    to += snprintf(to, 120, "  %%pb%ld.z = fmul float %.*s, 0.000000e+00\n", k, (int)limit.n, limit.p);
    if (wide == 1) to += snprintf(to, 160, "  %%pb%ld.b = fadd float %.*s, %%pb%ld.z\n", k, n, before.p, k);
    else
      to += snprintf(
          to, 440,
          "  %%pb%ld.v = insertelement <%d x float> undef, float %%pb%ld.z, i64 0\n  %%pb%ld.w = shufflevector <%d x float> %%pb%ld.v, <%d x float> undef, <%d x i32> zeroinitializer\n  %%pb%ld.b = fadd <%d x float> %.*s, %%pb%ld.w\n",
          k, wide, k, k, wide, k, wide, wide, k, wide, n, before.p, k);
    memcpy(to, line, before.p - line);
    to += before.p - line;
    to += snprintf(to, 60, "%%pb%ld.b, float 0.000000e+00", k);
    from = limit.p + limit.n;
  }
  strcpy(to, from);
  return new;
}

// The option gpu_fixDivision: writes "arcp" (may use 1 / y) into every division that has to be exact today. Returns the
// new text, or NULL if there is none.
static bool gfExact(const char *p) {
  for (; *p && *p != '%' && *p != '<' && *p != '\n'; p++)
    if (!strncmp(p, "arcp ", 5) || !strncmp(p, "fast ", 5)) return false;
  return true;
}

static char *gfDivide(const char *text, long *divisions) {
  static const char word[] = " = fdiv ";
  const char *head = strstr(text, "\ndefine "), *stop = head ? strstr(head, "\n}\n") : NULL, *from = text;
  if (!stop || strstr(stop, "\ndefine ")) return NULL;
  for (const char *p = head; (p = strstr(p, word)) && p < stop; p += 8) *divisions += gfExact(p + 8);
  char *new = *divisions ? malloc(strlen(text) + (size_t)*divisions * 5 + 1) : NULL, *to = new;
  if (!new) return NULL;
  for (const char *p = head; (p = strstr(p, word)) && p < stop; p += 8)
    if (gfExact(p + 8)) {
      memcpy(to, from, p + 8 - from);
      to += p + 8 - from;
      memcpy(to, "arcp ", 5);
      to += 5;
      from = p + 8;
    }
  strcpy(to, from);
  return new;
}

// Is this a shader written by DXMT that is worth a look? Looks only at names that stand in plain bytes in the file.
// "reads" says if it is a pixel shader that reads pictures and has few inputs, "patch" is the patch of swaps.h for it.
static bool gfCandidate(const uint8_t *b, size_t n, size_t *code, bool *reads, const void **patch) {
  uint64_t size, at, length;
  uint32_t count;
  int inputs = 0;
  *patch = NULL;
  *reads = false;
  if (n < 200 || n > 32u << 20 || memcmp(b, "MTLB", 4)) return false;
  memcpy(&size, b + 16, 8);
  memcpy(&at, b + 72, 8);
  memcpy(&length, b + 80, 8);
  memcpy(&count, b + 88, 4);
  if (size != n || count != 1 || at < 96 || at >= n || length != n - at || length < 64) return false;
  const uint8_t *name = memmem(b, at, "NAME", 4);
  if (!name || name + 9 > b + at) return false;
  if (gpu_fixPatchFor && memchr(name + 6, 0, b + at - name - 6)) *patch = gpu_fixPatchFor((const char *)name + 6);
  *reads = gfOwn && !memcmp(name + 6, "ps_", 3) && memmem(b + at, length, "air.sample_", 11) &&
           memmem(b + at, length, "meta_t", 6);
  for (const uint8_t *p = b + at; *reads && (p = memmem(p, b + n - p, "user(", 5)); p += 5)
    *reads = ++inputs <= gpu_fixInputs;
  if (!*reads && !*patch && !(gfOwn && gpu_fixDivision && (!memcmp(name + 6, "ps_", 3) || !memcmp(name + 6, "cs_", 3))))
    return false;
  if (!memmem(b + at, length, "airconv_generated.metal", 23)) return false;
  // DXMT stores a checksum of the code. A damaged file (its store on disk could be) must never reach the reader below.
  uint8_t sum[CC_SHA256_DIGEST_LENGTH];
  const uint8_t *tag = memmem(b, at, "HASH\x20\x00", 6);
  if (!tag || tag + 38 > b + at) return false;
  CC_SHA256(b + at, (CC_LONG)length, sum);
  if (memcmp(sum, tag + 6, 32)) return false;
  *code = at;
  return true;
}

// Takes a Metal library, returns a better one (to be freed with free) or NULL to keep it as it is. "patch" becomes the
// patch that is in it.
static char *gfConvert(const uint8_t *b, size_t n, size_t *size, long *reads, long *divisions, bool patches,
                       const void **patch) {
  size_t at;
  bool look;
  *reads = *divisions = 0;
  if (!gfCandidate(b, n, &at, &look, patch)) return NULL;
  if (!patches) *patch = NULL;
  uint64_t context[8] = {0};
  void *module = NULL, *changed = NULL, *problem = calloc(1, 4096);
  char *code = malloc(n - at + 16), *fresh = NULL, writer[16] = {0};
  bool failed = false;
  GfBytes text = {malloc(1 << 17), 0, 1 << 17}, out = {malloc(1 << 15), 0, 1 << 15};
  GfCallback layout = {(void *)gfNoLayout, 0};
  if (!problem || !code || !text.p || !out.p) {
    free(problem);
    free(code);
    free(text.p);
    free(out.p);
    return NULL;
  }
  memcpy(code, b + at, n - at);
  memset(code + n - at, 0, 16);
  gf.newContext(context);
  gf.oldPointers(context, false);
  gf.parse(&module, (GfMem){{code, n - at}, {"dxmt", 4}}, problem, context, layout);
  if (module) {
    GfStream s = gfStream(&text, 1);
    gf.print(module, &s, NULL, false, false);
    gf.freeStream(&s);
    if (text.n == text.room) {
      char *q = realloc(text.p, text.n + 1);
      if (q) text.p = q;
      else text.n = 0;
    }
    text.p[text.n] = 0;
    if (*patch) {
      fresh = gpu_fixPatch(*patch, text.p);
      if (fresh) {
        free(text.p);
        text.p = fresh;
      } else {
        gpu_fixPatched(*patch, "it does not fit this shader", nil, nil);
        *patch = NULL;
      }
    }
    char *read = look ? gfRewrite(text.p, reads) : NULL;
    if (read) fresh = read;
    // The motion picture (0062) keeps its divisions: with a still camera it must give exactly 0, and the anti-aliasing
    // repeats the smallest error in every frame.
    if (gpu_fixDivision && gfOwn && !strstr(text.p, "@ps_6c818341_a2248a63337e691a2cb3a78ba45cd146c8431100")) {
      char *more = gfDivide(fresh ?: text.p, divisions);
      if (more) {
        if (fresh != text.p) free(fresh);
        fresh = more;
      }
    }
    if (fresh) {
      gf.parse(&changed, (GfMem){{fresh, strlen(fresh)}, {"boost", 5}}, problem, context, layout);
      if (changed && !gf.broken(changed, NULL, NULL)) {
        GfStream w = gfStream(&out, 0);
        gf.write(writer, changed, &w);
        gf.freeStream(&w);
      }
      failed = !out.n;
    }
  } else failed = true;
  if (changed) {
    gf.freeModule(changed);
    gf.release(changed);
  }
  if (module) {
    gf.freeModule(module);
    gf.release(module);
  }
  gf.freeContext(context);
  free(problem);
  free(code);
  if (fresh != text.p) free(fresh);
  free(text.p);
  // everything else without the patch
  if (failed && *patch) {
    free(out.p);
    gpu_fixPatched(*patch, "the changed text is not valid", nil, nil);
    return gfConvert(b, n, size, reads, divisions, false, patch);
  }
  if (failed && atomic_fetch_add(&gfFailed, 1) < 8)
    note("texture reads: a shader could not be changed, using the old one\n");
  if (!out.n) {
    free(out.p);
    return NULL;
  }
  *size = out.n;
  return out.p;
}

// ---------- between DXMT and Metal ----------
typedef id (*GfNewLibrary)(id, SEL, dispatch_data_t, NSError **);
static GfNewLibrary gfRealNewLibrary;

static id gfNewLibrary(id device, SEL s, dispatch_data_t data, NSError **error) {
  uintptr_t caller = (uintptr_t)__builtin_return_address(0);
  if (!data || caller < gf.from || caller >= gf.to) return gfRealNewLibrary(device, s, data, error);
  fitsLibrary(data); // counts it, even when nothing is changed any more
  if (atomic_load(&gfFailed) > 8) return gfRealNewLibrary(device, s, data, error);
  uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  const void *bytes = NULL, *patch = NULL;
  size_t size = 0, better = 0;
  long reads = 0, divisions = 0;
  id library = nil;
  NSError *e = nil;
  char *fresh = NULL;
  dispatch_data_t whole = dispatch_data_create_map(data, &bytes, &size);
  // with the patch, and without it if Metal does not take it
  for (int patches = gpu_fixPatchFor != NULL; whole && bytes && !library && patches >= 0; patches--) {
    if (!(fresh = gfConvert(bytes, size, &better, &reads, &divisions, patches, &patch))) break;
    dispatch_data_t d = dispatch_data_create(fresh, better, NULL, DISPATCH_DATA_DESTRUCTOR_FREE);
    if (d) {
      library = gfRealNewLibrary(device, s, d, &e);
      dispatch_release(d);
    } else free(fresh);
    if (!patch) break;
    id old = library ? gfRealNewLibrary(device, s, data, NULL) : nil;
    if (!gpu_fixPatched(patch, library ? NULL : e.localizedDescription.UTF8String ?: "Metal does not take it", library, old)) {
      [library release];
      library = nil;
    }
    [old release];
  }
  if (whole) dispatch_release(whole);
  long micros = (long)((clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1000);
  micros += atomic_fetch_add(&gfMicros, micros);
  long seen = atomic_fetch_add(&gfSeen, 1) + 1;
  if (!library) {
    if (fresh && !patch && atomic_fetch_add(&gfFailed, 1) < 8)
      note("texture reads: Metal refused a changed shader, using the old one\n");
    return gfRealNewLibrary(device, s, data, error);
  }
  long n = atomic_fetch_add(&gfChanged, 1) + 1;
  reads += atomic_fetch_add(&gfReads, reads);
  divisions += atomic_fetch_add(&gfDivisions, divisions);
  if (n <= 10 || n % 100 == 0)
    note(
        "texture reads: %ld of %ld shaders changed, %ld reads without the needless limit, %ld divisions, %.0f ms in all\n",
        n, seen, reads, divisions, micros / 1e3);
  return library;
}

// ---------- what petit_boost.m calls ----------
static void gpu_fixStart(void) { // when DXMT is loaded, after swapsStart()
  gfOwn = isGame() && featureOn("texture-reads");
  if (isGame() && (gfOwn || gpu_fixTools) && !gfFindTools()) memset(&gf, 0, sizeof gf);
}

static void gpu_fixDevice(id<MTLDevice> device) { // once, when Metal is ready
  Class c = object_getClass(device);
  SEL s = @selector(newLibraryWithData:error:);
  Method m = c ? class_getInstanceMethod(c, s) : NULL;
  if (!gf.from || gfRealNewLibrary || !m || strcmp(method_getTypeEncoding(m) ?: "", "@32@0:8@16^@24")) return;
  // the original first, so no call can arrive without one
  gfRealNewLibrary = (GfNewLibrary)method_getImplementation(m);
  atomic_thread_fence(memory_order_seq_cst);
  if (!class_addMethod(c, s, (IMP)gfNewLibrary, method_getTypeEncoding(m)))
    method_setImplementation(m, (IMP)gfNewLibrary);
  note("texture reads: active\n");
}
