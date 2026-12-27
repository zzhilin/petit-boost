// Water, up to 6 ms per frame at 5120x2880 when the player looks over the open sea. Two things make it cheaper, with
// the same picture.
//
// 1. The material's numbers become part of the program. 13 of the game's shaders draw water. Each reads 50 to 190
//    numbers that never
// change while the game runs (colours, wave heights, switches) and calculates with them again for every pixel. Here a
// second program is made while the game runs, with these numbers written into it: so the chip's compiler works out what
// can be worked out, leaves out what is multiplied by zero and drops the branches that are never taken. That takes a
// sixth to a fifth off the water's time, on top of the leaner versions of these shaders in Sources/GameLibrary/Shaders.
// Before every single draw the processor compares the numbers in the game's constant blocks with those in the program,
// bit by bit; if one differs, the program without numbers draws. Numbers that have a say in where a reflected ray runs,
// or where the depth behind the water is looked up, are not written in: there the smallest rounding decides what is
// met. So both meet what they met before, and all that is left of a difference is one step in the last place of the
// 16-bit image, in less than 100 of a million pixels.
//
// 2. Notes about the depth, for the three shaders of the sea. Nearly every pixel of the sea nearer than 25 m looks for
//    its reflection: it follows a ray through the depth picture, up to 30 steps of up to
// 67 pixels up the picture. Over open sea it meets nothing: the floor of the sea lies behind the ray all the way, then
// comes the sky. These steps take half of the sea's time. Now a small job right before the drawing step takes notes:
// for every 64x64 pixels a line, so that everything a ray can come across from there on lies behind it. "1 / distance"
// is a straight line in a picture, for a ray as well as for a surface, so one look at the notes and two comparisons, at
// the ray's first and at its last step, can prove that it meets nothing. Then the pixel goes on as it would after 30
// steps in vain. If the look proves nothing, the ray is followed as ever. So a pixel that meets something meets the
// same place. At 5120x2880, notes included: sea on 60 % of the picture 4.12 -> 2.00 ms, on 80 % 5.21 -> 2.62.
//   - The job takes 0.11 ms, so it is done only while the sea covers enough of the picture. The lakes' shaders have no
//     use for it: there the bank is in every ray's way.
//   - Which step will draw the water is not known before it does. It is guessed from its place in the frame before. A
//     wrong guess costs the job, never the picture: before every draw the processor compares the depth picture and the
//     camera's numbers that the shader will read with those that the notes were made from. If they are not the same,
//     the shader finds an image in which nothing is ever proven.
//   - Metal does not keep DXMT's images in order. So the job waits for every step that has ended since the depth
//     picture was written, with the fences that DXMT itself uses.
//   - At the start the notes about a test picture are compared with what the processor finds.
//
// Nothing happens while no water is seen. The game issues its water draws in every frame, also far away from any water,
// and lets the chip leave them out; so the chip counts their pixels, in one of 15 frames. The program without numbers
// draws whenever something is not as expected:
//   - The shaders are recognised by their names, which DXMT makes from their contents, and the text DXMT made of them
//     by its length and checksum.
//   - A constant block counts only if the processor wrote it. Copies made by the chip into a buffer are noticed; such a
//     buffer is not trusted any more.
//   - A number that changes is left a number to be read. Which ones change is learnt by watching: the program is made
//     when the others have been the same for a while.
//   - Water comes in many pieces. Those that differ in a few numbers only (their size, for example) get one program for
//     all, which reads these few.
//   - The switch in front of a shader's only "discard" stays a read, though it is always off: without the discard the
//     chip would sort out hidden pixels before the program runs instead of after it. That is a little faster (0.05 of 1
//     ms), but single pixels at edges then get another colour, up to 41 last places of the 16-bit image. With it none
//     is more than one last place off.
//
// Needs from petit_boost.m: note(), isGame(), featureOn(); gpu_fix.h (DXMT's tools for shaders) and swaps.h (the leaner
// versions of the same shaders). Hidden switches: featureOn("water"), and "water-notes" for the second part alone.
#include <os/lock.h>
#include <smmintrin.h> // SSE4.1, for waterTake()
#ifndef WATER_CALM
#define WATER_CALM 60 // so many frames nothing may change before a program is made
#endif
#ifndef WATER_ASK
// while water is seen, its pixels are counted once in so many frames; four times as often while none is seen
#define WATER_ASK 60
#endif
#ifndef WATER_TELL
#define WATER_TELL 20000 // after so many draws a line in the log
#endif
// "%value = load": which row of the list, one number or four, which of the four components count
typedef struct {
  uint16_t value;
  uint8_t row;
  char kind;
  uint8_t used;
} WaterLoad;

// a row of a constant block: the components that may be written in, those of them that whole branches hang on, those
// that are only compared as whole numbers
typedef struct {
  uint16_t row;
  uint8_t block, used, decides, whole;
} WaterRow;

// number x of row a and number y of row b: the shader divides by their difference (b = 255: by the first one itself)
typedef struct {
  uint8_t a, x, b, y;
} WaterEnds;

// how a shader looks at the notes: its patch, the places of the depth picture and of its sampler in its table, the rows
// of block 0 with the size of a pixel, the numbers that make a distance of a depth, the reach of a ray
typedef struct {
  SwapsFile patch;
  uint16_t depth, sampler, pixel, near, far;
} WaterGate;

// length and checksum of the function as DXMT writes it
typedef struct {
  const char *name, *shader;
  uint32_t length, sum;
  int loads, rows, ends;
  const WaterLoad *load;
  const WaterRow *row;
  const WaterEnds *end;
  const WaterGate *gate;
} WaterFile;
#if __has_include("water_files.h")
#include "water_files.h" // made by Tools/water.py: waterFiles, WATER_FILES
#else
#define WATER_FILES 0
static const WaterFile waterFiles[1];
#endif
enum { WATER_ROWS = 96, WATER_BLOCKS = 8 };

typedef uint32_t WaterNumbers[WATER_ROWS][4];

// which of these numbers may become part of the program: all ones in "fixed"
static void waterChoose(const WaterFile *f, const uint32_t (*v)[4], uint32_t (*fixed)[4]) {
  // Not those that are tiny (denormal: the chip takes them for zero, a compiler does not), infinite or no numbers at
  // all. Those that are only compared as whole numbers may be anything.
  memset(fixed, 0, sizeof(WaterNumbers));
  for (int r = 0; r < f->rows; r++)
    for (int k = 0; k < 4; k++) {
      uint32_t x = v[r][k], e = x & 0x7F800000;
      BOOL sound = e ? e != 0x7F800000 : !(x & 0x7FFFFFFF);
      if ((f->row[r].used >> k & 1) && (sound || (f->row[r].whole >> k & 1))) fixed[r][k] = ~0u;
    }
  // Not those that a division hangs on, if they are zero or (nearly) the same: out of (x - a) / (b - a) the compiler
  // makes x * c - a * c, which is senseless for c = 1 / 0 and inexact for a huge c.
  for (int i = 0; i < f->ends; i++) {
    const WaterEnds *n = &f->end[i];
    BOOL two = n->b != 255;
    float x[2] = {0, 0};
    for (int k = 0; k <= two; k++) {
      uint32_t u = k ? v[n->b][n->y] : v[n->a][n->x];
      if (u & 0x7F800000) memcpy(&x[k], &u, 4);
    }
    if (fabsf(x[0] - x[1]) * 4096 > MAX(fabsf(x[0]), fabsf(x[1]))) continue;
    fixed[n->a][n->x] = 0;
    if (two) fixed[n->b][n->y] = 0;
  }
}

// ======== the program: DXMT's text with the numbers in it ========
static uint32_t waterSum(const char *p, size_t n) { // CRC-32
  uint32_t t[256], c = ~0u;
  for (uint32_t i = 0; i < 256; i++) {
    uint32_t x = i;
    for (int k = 0; k < 8; k++) x = x >> 1 ^ (x & 1 ? 0xEDB88320u : 0);
    t[i] = x;
  }
  while (n--) c = t[(c ^ (uint8_t)*p++) & 255] ^ c >> 8;
  return ~c;
}

// The numbers named by "fixed" (ones in all bits) are written into the text in place of the reads: "%973 = load float,
// .." becomes "%973 = bitcast i32 1065353216 to float", so not a bit is lost.
static char *waterWrite(const WaterFile *f, const char *text, const uint32_t (*v)[4], const uint32_t (*fixed)[4]) {
  struct Cut {
    const char *at, *end;
    int load;
  } *cut = calloc((size_t)f->loads, sizeof *cut);

  char *new = malloc(strlen(text) + 1 + (size_t)f->loads * 460), *to = new;
  const char *from = text, *p = text;
  int n = 0, lost = 0;
  for (int i = 0; cut && new && i < f->loads; i++) {
    char want[40];
    const WaterLoad *l = &f->load[i];
    const uint32_t *w = fixed[l->row];
    BOOL any = NO;
    for (int k = 0; k < 4; k++) any |= (l->used >> k & 1) && w[k];
    if (!any) continue;
    // mostly in the same order as in the list
    snprintf(want, sizeof want, "\n  %%%u = load %s, ", l->value,
             l->kind == 'f'   ? "float"
             : l->kind == 'i' ? "i32"
             : l->kind == 'F' ? "<4 x float>"
                              : "<4 x i32>");
    // the patch had no use for it any more
    const char *at = strstr(p, want);
    if (!at && !(at = strstr(text, want))) {
      lost++;
      continue;
    }
    p = at;
    int k = n++;
    for (; k > 0 && cut[k - 1].at > at; k--) cut[k] = cut[k - 1];
    cut[k] = (struct Cut){at + 1, strchr(at + 1, '\n'), i};
  }
  if (!cut || !new || lost * 4 > f->loads) {
    free(cut);
    free(new);
    return NULL;
  }
  for (int i = 0; i < n; i++) {
    const WaterLoad *l = &f->load[cut[i].load];
    const uint32_t *w = fixed[l->row], *x = v[l->row];
    unsigned id = l->value, some = 0;
    for (int k = 0; k < 4; k++)
      if ((l->used >> k & 1) && w[k]) some |= 1u << k;
    memcpy(to, from, cut[i].at - from);
    to += cut[i].at - from;
    from = cut[i].end;
    const char *type = l->kind == 'F' ? "float" : "i32";
    if (l->kind == 'f' || l->kind == 'i') {
      to += sprintf(to, "  %%%u = bitcast i32 %u to %s", id, x[__builtin_ctz(some)], l->kind == 'f' ? "float" : "i32");
      continue;
    }
    if (some == l->used) {
      to += sprintf(to, "  %%%u = bitcast <4 x i32> <i32 %u, i32 %u, i32 %u, i32 %u> to <4 x %s>", id,
                    some & 1 ? x[0] : 0, some & 2 ? x[1] : 0, some & 4 ? x[2] : 0, some & 8 ? x[3] : 0, type);
      continue;
    }
    // some of the four stay reads
    const char *rest = strstr(cut[i].at, " = ");
    to += sprintf(to, "  %%pw%u.0%.*s", id, (int)(cut[i].end - rest), rest);
    int step = 0;
    for (int k = 0; k < 4; k++)
      if (some >> k & 1) {
        char name[24];
        BOOL last = !(some >> (k + 1));
        if (last) snprintf(name, sizeof name, "%%%u", id);
        else snprintf(name, sizeof name, "%%pw%u.%d", id, step + 1);
        to += sprintf(
            to, "\n  %%pw%u.n%d = bitcast i32 %u to %s\n  %s = insertelement <4 x %s> %%pw%u.%d, %s %%pw%u.n%d, i64 %d",
            id, k, x[k], type, name, type, id, step, type, id, k, k);
        step++;
      }
  }
  strcpy(to, from);
  free(cut);
  return new;
}

// From DXMT's file to the changed one (to be freed with free), NULL if anything is not as expected
// gate: with a look at the notes about the depth
static char *waterConvert(const WaterFile *f, BOOL gate, const uint8_t *b, size_t n, size_t *size,
                          const uint32_t (*v)[4], const uint32_t (*fixed)[4]) {
  // gpu_fix.h has looked at the rest when it came
  uint64_t at;
  if (n < 200) return NULL;
  memcpy(&at, b + 72, 8);
  if (at < 96 || at >= n) return NULL;
  uint64_t context[8] = {0};
  void *module = NULL, *changed = NULL, *problem = calloc(1, 4096);
  char *code = malloc(n - at + 16), *text = NULL, writer[16] = {0};
  GfBytes made = {malloc(1 << 19), 0, 1 << 19}, out = {malloc(1 << 16), 0, 1 << 16};
  GfCallback layout = {(void *)gfNoLayout, 0};
  if (!problem || !code || !made.p || !out.p) {
    free(problem);
    free(code);
    free(made.p);
    free(out.p);
    return NULL;
  }
  memcpy(code, b + at, n - at);
  memset(code + n - at, 0, 16);
  gf.newContext(context);
  gf.oldPointers(context, false);
  gf.parse(&module, (GfMem){{code, n - at}, {"dxmt", 4}}, problem, context, layout);
  if (module) {
    GfStream s = gfStream(&made, 1);
    gf.print(module, &s, NULL, false, false);
    gf.freeStream(&s);
    char *q = realloc(made.p, made.n + 1);
    if (q) {
      made.p = q;
      q[made.n] = 0;
    }
    // the leaner version is part of that patch
    const char *head = q ? strstr(q, "\ndefine ") : NULL, *stop = head ? strstr(head, "\n}\n") : NULL;
    const void *lean = swapsPatchFor(f->shader);
    if (gate) lean = lean && f->gate ? &f->gate->patch : NULL;
    if (stop && (lean || !gate) && (size_t)(stop + 3 - head) == f->length && waterSum(head, f->length) == f->sum &&
        (text = lean ? swapsPatch(lean, q) : strdup(q)) && fixed) {
      char *more = waterWrite(f, text, v, fixed);
      free(text);
      text = more;
    }
  }
  if (text) {
    gf.parse(&changed, (GfMem){{text, strlen(text)}, {"water", 5}}, problem, context, layout);
    if (changed && !gf.broken(changed, NULL, NULL)) {
      GfStream w = gfStream(&out, 0);
      gf.write(writer, changed, &w);
      gf.freeStream(&w);
    }
  }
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
  free(text);
  free(made.p);
  if (!out.n) {
    free(out.p);
    return NULL;
  }
  *size = out.n;
  return out.p;
}
#ifndef WATER_TEXT_ONLY // tests of the text part alone end here

// ======== the notes about the depth ========
// K = 1 / distance of a pixel, counted from the camera's plane. A ray that runs up the picture and away from the camera
// is a straight line in (row, K), and it can only meet what lies nearer than itself. The notes hold, for a cell of
// 64x64 pixels, the largest K + slope * row of all pixels further up in a narrow fan, for four slopes and three
// directions of the fan. If the ray lies above such a line at its first and at its last step, it does so all the way.
// Rows count from the cell's first one, up the picture (the first row in memory is the lowest one on the screen). The
// same numbers are in the patches (Sources/GameLibrary/Water/*.patch). The patch of 0223 also has a short way past the
// surf along the coast. The game works out its pattern and ripples for all of the sea, with six reads, but a map gives
// it a strength of exactly 0 everywhere except in a band of a few metres along the shore. Without strength the place is
// not moved, and the second look at the map finds what the first one found: one read is left, and the result is the
// same.
// plain code instead of quotes
#define WATER_SHADER(...) @"#include <metal_stdlib>\nusing namespace metal;\n" #__VA_ARGS__
static NSString *const waterSource = WATER_SHADER(
    // STRIDE: no step is longer than so many pixels | the directions of the fans, half their width, both in columns per
    // row
    // | nothing there that a ray could meet
    constant int SIDE = 64; constant int STRIDE = 84; constant float4 SLOPE = 7.75e-6 * float4(1, 2, 4, 8);
    constant float TILT = 0.25; constant float WIDE = 0.15; constant float NONE = -1;
    struct Camera { float za, zb, far; };
    // Half cells of 64x32 pixels: 32 threads with 8x8 pixels each. What is no depth (not a number, outside 0 to 1)
    // counts as infinitely near. What is farther than a ray ever goes does not count at all
    kernel void waterCells(texture2d<float, access::sample> z [[texture(0)]],
                           texture2d<float, access::write> o [[texture(1)]], constant Camera &c [[buffer(0)]],
                           uint2 p [[thread_position_in_grid]], uint2 g [[threadgroup_position_in_grid]]) {
      constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::nearest);
      float2 a = float2(p * 8) + 1;
      float m = 0;
      bool bad = false;
      for (int y = 0; y < 4; y++) {
        float4 q[4];
        for (int x = 0; x < 4; x++) q[x] = z.gather(s, a + 2 * float2(x, y));
        for (int x = 0; x < 4; x++) {
          bad |= !all(q[x] >= 0 && q[x] <= 1);
          float2 u = max(q[x].xy, q[x].zw);
          m = max(m, max(u.x, u.y));
        }
      }
      // the last row counts for all behind it: there the ray reads the picture's edge
      float k = c.za * m + c.zb;
      int h = z.get_height(), top = min(int(p.y) * 8 + 7, h - 1), row = int(p.y * 8 / SIDE) * SIDE;
      if (top == h - 1) top += STRIDE;
      float4 r = k * c.far < 0.999 ? float4(NONE) : k + SLOPE * float(top - row);
      if (bad || !(k < INFINITY)) r = INFINITY;
      r = simd_max(r);
      if (simd_is_first()) o.write(r, g);
    }
    // The fans: one group of 32 threads per cell and direction, each takes some of the half rows
    kernel void waterFans(texture2d<float, access::read> n [[texture(0)]],
                          texture2d_array<float, access::write> o [[texture(1)]],
                          uint3 g [[threadgroup_position_in_grid]], uint l [[thread_index_in_simdgroup]]) {
      int w = n.get_width(), h = n.get_height();
      float lo = (float(g.z) - 1) * TILT - WIDE, hi = lo + 2 * WIDE, x0 = float(g.x * SIDE), x1 = x0 + SIDE;
      float4 m = NONE;
      // so many rows can lie between the ray's first step and this half row
      for (int r = int(g.y * 2 + l); r < h; r += 32) {
        int up = (r / 2 - int(g.y)) * SIDE;
        float q0 = max(0, up - SIDE), q1 = up + SIDE;
        int a = clamp(int(floor((x0 + min(lo * q0, lo * q1) - 2) / SIDE)), 0, w - 1),
            b = clamp(int(floor((x1 + max(hi * q0, hi * q1) + 2) / SIDE)), 0, w - 1);
        for (int x = a; x <= b; x += 4) {
          float4 t[4];
          for (int i = 0; i < 4; i++) t[i] = n.read(uint2(min(x + i, b), r));
          for (int i = 0; i < 4; i++) m = max(m, t[i] + select(float4(0), SLOPE * float(up), t[i] > NONE));
        }
      }
      m = simd_max(m);
      if (simd_is_first()) o.write(m, g.xy, g.z);
    });

// ======== inside the game ========
// ---- what is remembered ----
// WATER_PIECES: two draws that differ in so few numbers are pieces of the same water | WATER_DRAWS, WATER_COUNTS: so
// many draws of a frame are looked at for numbers that change, so many have their pixels counted (one place of the game
// has 117 pieces) | WATER_LATE: so many of the draws looked at are kept for programs that had none yet in this frame.
// Else those that come after 64 pieces of other water would never get their numbers | WATER_SIDE: the cells of the
// notes, as in the patches | WATER_REST: after so many depth pictures (three per frame) without water the game's is let
// go
enum {
  WATER_PIPES = 64,
  WATER_PLACES = 256,
  WATER_SETS = 6,
  WATER_PIECES = 8,
  WATER_DRAWS = 64,
  WATER_LATE = 8,
  WATER_COUNTS = 512,
  WATER_USES = 2048,
  WATER_ROOMS = 512,
  WATER_FENCES = 96,
  WATER_KEYS = 4,
  WATER_SIDE = 64,
  WATER_EDGES = 4096,
  WATER_KEEP = 300,
  WATER_REST = 360,
  WATER_MOST = 200
};

// the numbers of one material: their values, all ones for those that never changed | the last frame it was seen, for
// how many frames nothing changed, how many it takes | 0 nothing, 1 being made, 2 there, -1 cannot be made | it looks
// at the notes about the depth
typedef struct {
  WaterNumbers v, fixed;
  unsigned long seen;
  unsigned calm, need, version;
  _Atomic int state;
  id<MTLRenderPipelineState> twin;
  BOOL gate;
} WaterSet;

// one of the game's programs, DXMT's order for it, its materials, the one that fitted last | the last frame it has
// drawn in, the one before that, the last one in which a draw of it was looked at | a version with the look at the
// notes but without numbers, for the time until those are known, its state as above
typedef struct {
  id pipe;
  int file;
  MTLRenderPipelineDescriptor *wish;
  WaterSet set[WATER_SETS];
  int hit;
  unsigned long now, before, looked;
  _Atomic int ownState;
  id<MTLRenderPipelineState> own;
} WaterPipe;

// where a buffer lies for the chip and for the processor (NULL: the chip has written to it) | nil once that has been
// asked
typedef struct {
  uint64_t from, to;
  const char *memory;
  id buffer;
} WaterRoom;

// a depth picture that the water reads: DXMT's object for it, the image behind that, its number in the shaders' tables
// | the last frame that read it, when it was written | it is of the kind the notes are made for
typedef struct {
  id<MTLTexture> view;
  void *root;
  uint64_t number;
  unsigned long read, wrote;
  BOOL fine;
} WaterDepth;

// where in the frame a step with water was (see waterComes), how often there was none since
typedef struct {
  uint32_t place;
  int missed;
  BOOL on;
} WaterKey;

// what the notes hang on besides the picture: 1 / distance = za * depth + zb, how far a ray goes
typedef struct {
  float za, zb, far;
} WaterCamera;

// what a thread knows about the see-through step it is writing. DXMT writes all steps on one thread, so there is only
// one of these
typedef struct {
  // Metal's encoder, the shader's list of constant blocks and its table of images (fragment buffers 0 and 1), the water
  // program that is set (NULL: something else)
  id step, blocks, table;
  NSUInteger blocksAt, tableAt;
  WaterPipe *water;
  id<MTLCommandBuffer> buffer;
  // pictures of single numbers written since the last water, see-through steps since the last of those, other steps
  // since this one | its place, and which of the expected ones that is (-1: none) | its size
  unsigned writes, steps, others;
  uint32_t place;
  int key;
  NSUInteger w, h;
  // what it uses is written down, it has drawn water, the chip can count its pixels | here the chip writes the numbers
  // of pixels, so many draws so far
  BOOL kept, sea, counts;
  id<MTLBuffer> count;
  unsigned counted;
  // every buffer and image DXMT has named for this step, how many of them were looked at | the memory of the buffers
  // among them, where each block was found last
  unsigned uses, looked, rooms;
  int hit[WATER_BLOCKS];
  id use[WATER_USES];
  WaterRoom room[WATER_ROOMS];
  // the last draw of this step: its numbers in waterDrawn, the addresses of its blocks
  const WaterFile *lastFile;
  int lastPlace;
  uint64_t lastAt[WATER_BLOCKS];
  // the notes were made for this step: from the depth picture with this number (0: none), with this camera | the draw
  // last looked at for that, and what came out
  uint64_t noted, fitNumber, fitEdge, fitAt;
  WaterCamera camera;
  BOOL fits;
  // the fences of all steps since the depth picture was written: the notes have to wait for them
  BOOL fencing;
  unsigned fences;
  id fence[WATER_FENCES];
} WaterStep;

// programs are made one after the other, in the background: in the same queue as those of swaps.h
static BOOL waterWanted;
static _Atomic BOOL waterOn;
static id<MTLDevice> waterGpu;
static dispatch_queue_t waterWork;

// DXMT's own files of the water shaders
static struct {
  uint8_t *bytes;
  size_t size;
} waterBytes[WATER_FILES + 1];

static os_unfair_lock waterBytesLock = OS_UNFAIR_LOCK_INIT;
// only added to; the places are found by address | programs so far
static WaterPipe *waterPipes[WATER_PIPES];
static _Atomic int waterPipeCount;
static _Atomic uint8_t waterPlace[WATER_PLACES];
static os_unfair_lock waterPipeLock = OS_UNFAIR_LOCK_INIT;
static _Atomic int waterMade;
// waterNow: the step worth watching, for a quick compare
static __thread WaterStep *waterStep;
static _Atomic(void *) waterNow;
// the two steps for the notes, they work | programs that look at them
static BOOL waterNotesOn;
static id<MTLComputePipelineState> waterKernel[2];
static _Atomic BOOL waterReady;
static _Atomic int waterLookers;
#define WATER_MINE(e) \
  ((void *)(e) == atomic_load_explicit(&waterNow, memory_order_relaxed) && waterStep && waterStep->step == (e))

// for everything below. DXMT's thread never waits for it: if it is taken, the program without numbers draws
static os_unfair_lock waterLock = OS_UNFAIR_LOCK_INIT;
// frames with water | draws, those with a twin | what the log has already
static unsigned long waterRound, waterDraws, waterFast;
static unsigned waterTold, waterActive;
// a new frame may have begun, too little water to be worth anything | its share of the screen | when this frame began,
// how many draws the last one had
static BOOL waterOver = YES, waterSmall = YES;
static float waterShare;
static uint64_t waterBegan;
static unsigned waterMany, waterManyNow;
// the pixels are to be counted: so many see-through steps may still try | a buffer for it that was not needed | the
// share of the screen, of all water and of that with notes, as the bits of two floats, how often it was counted
static int waterAsk;
static id<MTLBuffer> waterSpare;
static _Atomic uint64_t waterPixels;
static _Atomic int waterAnswers;

// the water of this frame
static struct {
  WaterPipe *pipe;
  WaterNumbers v;
} waterDrawn[WATER_DRAWS + 1];

static unsigned waterDrawnMany;
// two depth pictures may take turns | the camera of the last draw
static WaterDepth waterDepth[2];
static WaterKey waterKey[WATER_KEYS];
static WaterCamera waterCamera;
// the notes: per half cell, for the shaders | notes that never prove anything | the command queue they belong to
static id<MTLTexture> waterHalf, waterLines, waterNever;
static id waterQueue;
static int waterQueues;
// by the number of a sampler: 1 it goes on with the last row beyond the edge of a picture, 2 it does something else
// there, 0 not known
static _Atomic uint8_t waterEdge[WATER_EDGES];
// is it enough for notes, how much of the screen the shaders with notes cover | pictures of numbers like the depth
// written so far, how many at the last water that was seen | how often notes were made, how many draws had them | so
// many times in a row for nothing, and until which frame there are none for that | which shaders the log has already
// named
static BOOL waterPays;
static float waterSea;
static unsigned long waterCopies, waterLast, waterNotes, waterHelped, waterAgain;
static unsigned waterVain, waterKnown;
// the thread that draws the water, when it last began such a step. DXMT has only one. Should there ever be another, it
// draws with the game's own programs, unless the first has been silent for a second
static _Atomic(WaterStep *) waterOwner;
static uint64_t waterOwned;

// each only once
static void waterTell(unsigned what, const char *text) {
  if (!(waterTold & 1u << what)) {
    waterTold |= 1u << what;
    note("water: %s\n", text);
  }
}

// nothing may ever be thrown into DXMT
static void waterOops(NSException *x) {
  atomic_store(&waterOn, NO);
  atomic_store(&waterNow, NULL);
  note("water: %s, the game's own programs draw from now on\n", x.reason.UTF8String ?: "?");
}

static inline uint32_t waterMix(const void *p) {
  uint64_t h = (uint64_t)(uintptr_t)p * 0x9E3779B97F4A7C15ull;
  return (uint32_t)(h >> 40);
}

// buffers the chip has copied into get a mark, which goes away with the buffer: the processor may not see what is in
// them
static char waterMark;

static void waterStain(id b) {
  if (b && !objc_getAssociatedObject(b, &waterMark))
    objc_setAssociatedObject(b, &waterMark, (id)kCFBooleanTrue, OBJC_ASSOCIATION_ASSIGN);
}

static BOOL waterClean(id b) { return !objc_getAssociatedObject(b, &waterMark); }

// a view shows the memory of another image
static void *waterRoot(id t) { return czRoot(t); }

// ---- what was there before the hooks ----
typedef id (*WaterNew)(id, SEL, MTLRenderPassDescriptor *);
static WaterNew waterRealNew;
typedef id (*WaterNewPipe)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, void *, NSError **);
static WaterNewPipe waterRealPipe;
typedef id (*WaterNewLibrary)(id, SEL, dispatch_data_t, NSError **);
static WaterNewLibrary waterRealLibrary;
typedef void (*WaterSet1)(id, SEL, id);
static WaterSet1 waterRealSet, waterRealFenceK, waterRealFenceB;
typedef void (*WaterOne)(id, SEL, id, NSUInteger);
static WaterOne waterRealFence, waterRealTexture;
typedef void (*WaterBuffer)(id, SEL, id, NSUInteger, NSUInteger);
static WaterBuffer waterRealBuffer, waterRealUse;
typedef void (*WaterTwo)(id, SEL, NSUInteger, NSUInteger);
static WaterTwo waterRealOffset, waterRealCount;
typedef void (*WaterEnd)(id, SEL);
static WaterEnd waterRealEnd;
typedef void (*WaterDraw)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger);
static WaterDraw waterRealDraw;
typedef void (*WaterIndexed)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger, NSInteger,
                             NSUInteger);
static WaterIndexed waterRealIndexed;
typedef void (*WaterIndirect)(id, SEL, MTLPrimitiveType, id, NSUInteger);
static WaterIndirect waterRealIndirect;
typedef void (*WaterBoth)(id, SEL, MTLPrimitiveType, MTLIndexType, id, NSUInteger, id, NSUInteger);
static WaterBoth waterRealBoth;
typedef void (*WaterCopy)(id, SEL, id, NSUInteger, id, NSUInteger, NSUInteger);
static WaterCopy waterRealCopy;
typedef void (*WaterFill)(id, SEL, id, NSRange, uint8_t);
static WaterFill waterRealFill;
typedef id (*WaterSampler)(id, SEL, MTLSamplerDescriptor *);
static WaterSampler waterRealSampler;

// ---- programs, made in the background ----
// DXMT hands Metal a shader. Those of the water are kept, as DXMT made them
static void waterSeen(dispatch_data_t data) {
  const void *b = NULL;
  size_t n = 0;
  dispatch_data_t whole = dispatch_data_create_map(data, &b, &n);
  if (!whole) return;
  const uint8_t *name = n > 200 && n < 4u << 20 && !memcmp(b, "MTLB", 4) ? memmem(b, MIN(n, 1000), "NAME", 4) : NULL;
  const char *s = (const char *)name + 6;
  size_t room = name ? MIN(n, 1000) - (size_t)((const uint8_t *)s - (const uint8_t *)b) : 0;
  for (int i = 0; name && i < WATER_FILES; i++) {
    size_t k = strlen(waterFiles[i].shader) + 1;
    if (k > room || memcmp(s, waterFiles[i].shader, k)) continue;
    os_unfair_lock_lock(&waterBytesLock);
    if (!waterBytes[i].bytes && (waterBytes[i].bytes = malloc(n))) {
      memcpy(waterBytes[i].bytes, b, n);
      waterBytes[i].size = n;
    }
    os_unfair_lock_unlock(&waterBytesLock);
    break;
  }
  dispatch_release(whole);
}

// (waterWork) gate: with a look at the notes, if this shader has any use for them
static id<MTLRenderPipelineState> waterProgram(WaterPipe *p, const uint32_t (*v)[4], const uint32_t (*fixed)[4],
                                               BOOL *gate) {
  // never exchanged once they are there
  const WaterFile *f = &waterFiles[p->file];
  size_t size = 0;
  NSError *e = nil;
  id<MTLRenderPipelineState> r = nil;
  os_unfair_lock_lock(&waterBytesLock);
  const uint8_t *bytes = waterBytes[p->file].bytes;
  size_t many = waterBytes[p->file].size;
  os_unfair_lock_unlock(&waterBytesLock);
  if (!bytes) return nil;
  char *code = *gate && atomic_load(&waterReady) ? waterConvert(f, YES, bytes, many, &size, v, fixed) : NULL;
  *gate = code != NULL;
  if (!code && fixed) code = waterConvert(f, NO, bytes, many, &size, v, fixed);
  if (!code) {
    note("water: %s: the text is not as expected, no numbers are written in\n", f->name);
    return nil;
  }
  // below gpu_fix.h, which has nothing to do here
  dispatch_data_t d = dispatch_data_create(code, size, NULL, DISPATCH_DATA_DESTRUCTOR_FREE);
  id<MTLLibrary> l = (gfRealNewLibrary ?: waterRealLibrary)(waterGpu, @selector(newLibraryWithData:error:), d, &e);
  dispatch_release(d);
  id<MTLFunction> x = [l newFunctionWithName:@(f->shader)];
  // below swaps.h: that part must not take it for a program of DXMT
  if (x) {
    MTLRenderPipelineDescriptor *w = [p->wish copy];
    w.fragmentFunction = x;
    r = (swapsRealRender ?: waterRealPipe)(waterGpu,
                                           @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:), w,
                                           MTLPipelineOptionNone, NULL, &e);
    [w release];
  }
  [x release];
  [l release];
  if (!r)
    note("water: %s: Metal does not take the program with its numbers: %s\n", f->name,
         e.localizedDescription.UTF8String ?: "?");
  return r;
}

// a twin with the numbers of this material, or (s = NULL) one that only looks at the notes
static void waterOrder(WaterPipe *p, WaterSet *s) {
  static int lines;
  WaterNumbers *copy = calloc(2, sizeof *copy);
  if (!copy) return;
  unsigned version = s ? s->version : 0;
  if (s) {
    memcpy(copy, s->v, sizeof *copy);
    memcpy(copy + 1, s->fixed, sizeof *copy);
  }
  atomic_store(s ? &s->state : &p->ownState, 1);
  dispatch_async(waterWork, ^{
    @autoreleasepool {
      @try {
        uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        BOOL gate = YES;
        id<MTLRenderPipelineState> r = waterProgram(p, s ? copy[0] : NULL, s ? copy[1] : NULL, &gate), drop = nil;
        const WaterFile *f = &waterFiles[p->file];
        // meanwhile a number has changed: made for nothing
        os_unfair_lock_lock(&waterLock);
        if (!s) {
          p->own = r;
          atomic_store(&p->ownState, r ? 2 : -1);
        } else if (s->version != version) drop = r;
        else {
          s->twin = r;
          s->gate = gate;
          atomic_store(&s->state, r ? 2 : -1);
        }
        os_unfair_lock_unlock(&waterLock);
        int many = 0;
        for (int i = 0; i < f->rows; i++)
          for (int k = 0; k < 4; k++) many += (f->row[i].used >> k & 1) && copy[1][i][k];
        if (r && gate) atomic_fetch_add(&waterLookers, 1);
        if (r) {
          atomic_fetch_add(&waterMade, 1);
          if (lines++ < 60)
            note("water: %s with %d numbers written in%s, made in %.0f ms%s\n", f->name, many,
                 gate ? " and a look at the notes" : "", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6,
                 drop ? ", but they have changed since" : "");
        }
        [drop release];
      } @catch (NSException *x) { waterOops(x); }
      free(copy);
    }
  });
}

static void waterNoteDown(id<MTLComputeCommandEncoder> k, id<MTLTexture> depth, id<MTLTexture> half,
                          id<MTLTexture> lines, const WaterCamera *c) {
  [k setComputePipelineState:waterKernel[0]];
  [k setTexture:depth atIndex:0];
  [k setTexture:half atIndex:1];
  [k setBytes:c length:sizeof *c atIndex:0];
  [k dispatchThreadgroups:MTLSizeMake(half.width, half.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
  // one after the other: Metal watches over our own images
  [k setComputePipelineState:waterKernel[1]];
  [k setTexture:half atIndex:0];
  [k setTexture:lines atIndex:1];
  [k dispatchThreadgroups:MTLSizeMake(lines.width, lines.height, 3) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
}

// the two images for the notes about a picture of this size, 0.3 MB at 5120x2880
static BOOL waterImages(NSUInteger w, NSUInteger h, id<MTLTexture> out[2]) {
  MTLTextureDescriptor *d =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                         width:(w + WATER_SIDE - 1) / WATER_SIDE
                                                        height:(h + WATER_SIDE - 1) / WATER_SIDE * 2
                                                     mipmapped:NO];
  d.storageMode = MTLStorageModePrivate;
  d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
  out[0] = [waterGpu newTextureWithDescriptor:d];
  d.height /= 2;
  d.textureType = MTLTextureType2DArray;
  d.arrayLength = 3;
  out[1] = [waterGpu newTextureWithDescriptor:d];
  out[0].label = out[1].label = @"petit water";
  if (out[0] && out[1]) return YES;
  [out[0] release];
  [out[1] release];
  out[0] = out[1] = nil;
  return NO;
}

// (waterWork) the notes about a picture with all kinds of numbers in it, compared with what the processor finds
static BOOL waterProof(void) {
  enum { W = 456, H = 328, CX = (W + 63) / 64, CY = (H + 63) / 64 };

  const WaterCamera c = {4, 0.002f, 25};
  const float slope[4] = {7.75e-6f, 1.55e-5f, 3.1e-5f, 6.2e-5f};
  float (*z)[W] = malloc(sizeof(float[H][W])), (*n)[CX][4] = malloc(sizeof(float[CY * 2][CX][4]));
  id<MTLTexture> made[2] = {nil, nil};
  BOOL good = z && n && waterImages(W, H, made);
  uint32_t x = 2463534242u;
  // a floor, above it sky and things that stand in it
  for (int i = 0; good && i < H; i++)
    for (int k = 0; k < W; k++) {
      x ^= x << 13;
      x ^= x >> 17;
      x ^= x << 5;
      z[i][k] = i < 200 ? 0.05f - i * 2e-4f + (x & 255) * 1e-6f : (k / 50 + i / 50) & 1 ? 0 : 0.012f;
    }
  // and what is no depth
  if (good) {
    z[5][20] = NAN;
    z[70][90] = INFINITY;
    z[10][200] = -1;
    z[60][330] = 1.5f;
    z[300][440] = 0.4f;
    z[H - 1][W - 1] = 0.03f;
    for (int r = 0; r < CY * 2; r++)
      for (int q = 0; q < CX; q++)
        for (int j = 0; j < 4; j++) {
          float m = -1;
          for (int i = r * 32; i < MIN(H, r * 32 + 32); i++)
            for (int k = q * 64; k < MIN(W, q * 64 + 64); k++) {
              float v = z[i][k], a = c.za * v + c.zb;
              if (!(v >= 0 && v <= 1)) m = INFINITY;
              else if (a * c.far >= 0.999f)
                m = MAX(m, a + slope[j] * (MIN(i / 8 * 8 + 7, H - 1) - r / 2 * 64 + (i / 8 * 8 + 7 >= H - 1 ? 84 : 0)));
            }
          n[r][q][j] = m;
        }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                                 width:W
                                                                                height:H
                                                                             mipmapped:NO];
    id<MTLTexture> t = [[waterGpu newTextureWithDescriptor:d] autorelease];
    [t replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:z bytesPerRow:W * 4];
    id<MTLBuffer> back = [[waterGpu newBufferWithLength:CX * CY * 3 * 16
                                                options:MTLResourceStorageModeShared] autorelease];
    id<MTLCommandQueue> own = [[waterGpu newCommandQueue] autorelease];
    compressionOwnQueue(own);
    id<MTLCommandBuffer> b = [own commandBuffer];
    id<MTLComputeCommandEncoder> k = [b computeCommandEncoder];
    waterNoteDown(k, t, made[0], made[1], &c);
    [k endEncoding];
    id<MTLBlitCommandEncoder> l = [b blitCommandEncoder];
    for (int s = 0; s < 3; s++)
      [l copyFromTexture:made[1]
                       sourceSlice:s
                       sourceLevel:0
                      sourceOrigin:MTLOriginMake(0, 0, 0)
                        sourceSize:MTLSizeMake(CX, CY, 1)
                          toBuffer:back
                 destinationOffset:s * CX * CY * 16
            destinationBytesPerRow:CX * 16
          destinationBytesPerImage:CX * CY * 16];
    [l endEncoding];
    [b commit];
    [b waitUntilCompleted];
    const float (*got)[CY][CX][4] = back.contents;
    good = t && back && b.status == MTLCommandBufferStatusCompleted;
    int proven = 0;
    // the same sums as on the chip, but one after the other
    for (int e = 0; e < 3 * CY * CX * 4 && good; e++) {
      int j = e % 4, q = e / 4 % CX, i = e / 4 / CX % CY, s = e / 4 / CX / CY;
      float lo = (s - 1) * 0.25f - 0.15f, hi = lo + 0.3f, most = -1;
      for (int r = i * 2; r < CY * 2; r++) {
        int up = (r / 2 - i) * 64;
        float q0 = MAX(0, up - 64), q1 = up + 64;
        int from = MIN(MAX((int)floorf((q * 64 + MIN(lo * q0, lo * q1) - 2) / 64), 0), CX - 1),
            to = MIN(MAX((int)floorf((q * 64 + 64 + MAX(hi * q0, hi * q1) + 2) / 64), 0), CX - 1);
        for (int y = from; y <= to; y++)
          if (n[r][y][j] > -1) most = MAX(most, n[r][y][j] + slope[j] * up);
      }
      float is = got[s][i][q][j];
      good &= most < INFINITY ? fabsf(is - most) <= 1e-5f * fabsf(most) : is == most;
      proven += most < INFINITY;
    }
    good &= proven > CX * CY * 6;
  } // more than half of them must say something
  [made[0] release];
  [made[1] release];
  free(z);
  free(n);
  return good;
}

// what does this sampler do beyond the edge of a picture? Metal gives the number of one that is gone to the next one,
// so the last one counts
static void waterSampled(id<MTLSamplerState> p, MTLSamplerDescriptor *x) {
  uint64_t n = p && x.supportArgumentBuffers ? p.gpuResourceID._impl : WATER_EDGES;
  if (n < WATER_EDGES)
    atomic_store(&waterEdge[n], x.sAddressMode == MTLSamplerAddressModeClampToEdge &&
                                        x.tAddressMode == MTLSamplerAddressModeClampToEdge && x.normalizedCoordinates
                                    ? 1
                                    : 2);
}

// (waterWork) once: the two steps for the notes, and an image that never proves anything
static void waterPrepare(void) {
  // "safe": what is not a number has to be noticed
  if (@available(macOS 15.0, *)) {
    NSError *e = nil;
    MTLCompileOptions *o = [[[MTLCompileOptions alloc] init] autorelease];
    o.mathMode = MTLMathModeSafe;
    id<MTLLibrary> l = [waterGpu newLibraryWithSource:waterSource options:o error:&e];
    NSString *const name[2] = {@"waterCells", @"waterFans"};
    BOOL good = l != nil;
    // their threads work together in groups of 32
    for (int i = 0; i < 2 && good; i++) {
      id<MTLFunction> f = [l newFunctionWithName:name[i]];
      waterKernel[i] = f ? [waterGpu newComputePipelineStateWithFunction:f error:&e] : nil;
      [f release];
      good = waterKernel[i] && waterKernel[i].threadExecutionWidth == 32 &&
             waterKernel[i].maxTotalThreadsPerThreadgroup >= 32;
    }
    [l release];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                                 width:1
                                                                                height:1
                                                                             mipmapped:NO];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = 3;
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [waterGpu newTextureWithDescriptor:d];
    const float never[4] = {INFINITY, INFINITY, INFINITY, INFINITY};
    for (int i = 0; t && i < 3; i++)
      [t replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
            mipmapLevel:0
                  slice:i
              withBytes:never
            bytesPerRow:16
          bytesPerImage:16];
    waterNever = t;
    // the one the game reads its depth picture with. Metal makes only one of a kind,
    MTLSamplerDescriptor *s = [[[MTLSamplerDescriptor alloc] init] autorelease];
    s.supportArgumentBuffers = YES;
    s.mipFilter = MTLSamplerMipFilterNearest;
    s.sAddressMode = s.tAddressMode = s.rAddressMode = MTLSamplerAddressModeClampToEdge;
    s.borderColor = MTLSamplerBorderColorOpaqueWhite;
    s.lodMinClamp = -FLT_MAX;
    s.lodMaxClamp = FLT_MAX;
    // so this is it, even if the game made it before we watched. It is kept, so its number stays
    waterSampled([waterGpu newSamplerStateWithDescriptor:s], s);
    if (!good || !t)
      note("water: the notes about the depth could not be made: %s\n", e.localizedDescription.UTF8String ?: "?");
    else if (!waterProof()) note("water: the notes about the depth are wrong on this Mac, working without them\n");
    else atomic_store(&waterReady, YES);
  }
}

static void waterNewWater(id p, MTLRenderPipelineDescriptor *x) { // DXMT has made a program: is it water?
  const char *name = x.fragmentFunction.name.UTF8String;
  int f = 0;
  while (name && f < WATER_FILES && strcmp(name, waterFiles[f].shader)) f++;
  if (!name || f == WATER_FILES) return;
  os_unfair_lock_lock(&waterPipeLock);
  int n = atomic_load(&waterPipeCount), k = 0;
  while (k < n && waterPipes[k]->pipe != p) k++;
  WaterPipe *w = k == n && n < WATER_PIPES ? calloc(1, sizeof *w) : NULL;
  // kept for ever, so no other program can get this address
  if (w) {
    w->pipe = [p retain];
    w->file = f;
    w->wish = [x copy];
    w->wish.binaryArchives = nil;
    w->wish.label = @"petit water";
    waterPipes[n] = w;
    uint32_t at = waterMix(p) % WATER_PLACES;
    while (atomic_load(&waterPlace[at])) at = (at + 1) % WATER_PLACES;
    atomic_store_explicit(&waterPlace[at], n + 1, memory_order_release);
    atomic_store_explicit(&waterPipeCount, n + 1, memory_order_release);
  }
  os_unfair_lock_unlock(&waterPipeLock);
  // before any program is made: they are made one after the other
  static dispatch_once_t once;
  if (w)
    dispatch_once(&once, ^{
      note("water: the game has loaded its water\n");
      if (waterNotesOn)
        dispatch_async(waterWork, ^{
          @autoreleasepool {
            @try {
              waterPrepare();
            } @catch (NSException *y) { waterOops(y); }
          }
        });
    });
}

static inline WaterPipe *waterPipeOf(id p) {
  uint32_t at = waterMix(p) % WATER_PLACES;
  for (uint8_t k; (k = atomic_load_explicit(&waterPlace[at], memory_order_acquire)); at = (at + 1) % WATER_PLACES)
    if (waterPipes[k - 1]->pipe == p) return waterPipes[k - 1];
  return NULL;
}

// ---- which numbers belong to which material, and which of them change ----
static BOOL waterSame(const WaterFile *f, const WaterSet *s, const uint32_t (*v)[4]) {
  uint32_t d = 0;
  const uint32_t *a = v[0], *b = s->v[0], *m = s->fixed[0];
  for (int i = 0, n = f->rows * 4; i < n; i++) d |= (a[i] ^ b[i]) & m[i];
  return !d;
}

// the command buffers keep what they still need
static void waterForget(WaterSet *s) {
  [s->twin release];
  s->twin = nil;
  atomic_store(&s->state, 0);
  s->version++;
}

static void waterLearn(void) { // once per frame, for the water of the last one
  // first those that are as they were
  for (unsigned i = 0; i < waterDrawnMany; i++) {
    WaterPipe *p = waterDrawn[i].pipe;
    const WaterFile *f = &waterFiles[p->file];
    WaterSet *next = NULL;
    BOOL there = NO;
    if (p->now != waterRound) {
      p->before = p->now;
      p->now = waterRound;
    }
    for (int k = 0; k < WATER_SETS; k++) {
      WaterSet *s = &p->set[k];
      if (!s->need || !waterSame(f, s, waterDrawn[i].v)) continue;
      if (s->seen != waterRound) s->calm++;
      s->seen = waterRound;
      waterDrawn[i].pipe = NULL;
      int state = atomic_load(&s->state);
      if (state > 0) there = YES;
      else if (!state && s->calm >= s->need && !next) next = s;
    }
    if (next && !there) {
      if (atomic_load(&waterMade) < WATER_MOST) waterOrder(p, next);
      else waterTell(5, "enough programs have been made, no more");
    }
  }
  for (unsigned i = 0; i < waterDrawnMany; i++) {
    WaterPipe *p = waterDrawn[i].pipe;
    if (!p) continue;
    const WaterFile *f = &waterFiles[p->file];
    const uint32_t (*v)[4] = waterDrawn[i].v;
    WaterSet *best = NULL, *old = NULL;
    int least = 0;
    // a free place, else the one not seen for the longest time | this one was there the last time and is not there now:
    // most likely some of its numbers have changed. If it is there now as well: perhaps another piece of the same water
    for (int k = 0; k < WATER_SETS; k++) {
      WaterSet *s = &p->set[k];
      BOOL now = s->seen == waterRound;
      if (!old || (old->need && (!s->need || s->seen < old->seen))) old = s;
      if (!s->need || (!now && s->seen != p->before)) continue;
      int other = 0, all = 0;
      BOOL turns = NO;
      for (int r = 0; r < f->rows; r++)
        for (int c = 0; c < 4; c++)
          if (f->row[r].used >> c & 1) {
            all++;
            if (s->fixed[r][c] && s->v[r][c] != v[r][c]) {
              other++;
              turns |= f->row[r].decides >> c & 1;
            }
          }
      if (!turns && (now ? other <= WATER_PIECES : other * 2 <= all) && (!best || other < least)) {
        best = s;
        least = other;
      }
    }
    if (best && best->seen == waterRound && !least) continue; // like a draw before it
    // a finished program stays: the number may well come back
    if (best) {
      BOOL made = atomic_load(&best->state);
      WaterSet *s = made && old != best && (!old->need || old->seen < p->before) ? old : best;
      unsigned need = made && best->seen != waterRound ? MIN(best->need * 2, 8u * WATER_CALM) : best->need;
      waterForget(s);
      if (s != best) {
        memcpy(s->v, best->v, sizeof s->v);
        memcpy(s->fixed, best->fixed, sizeof s->fixed);
      }
      for (int r = 0; r < f->rows; r++)
        for (int c = 0; c < 4; c++)
          if (s->v[r][c] != v[r][c]) s->fixed[r][c] = 0;
      memcpy(s->v, v, sizeof s->v);
      s->need = need;
      s->calm = 0;
      s->seen = waterRound;
    }
    // a material not seen before
    else if (!old->need || old->seen + WATER_KEEP < waterRound) {
      waterForget(old);
      memcpy(old->v, v, sizeof old->v);
      waterChoose(f, v, old->fixed);
      old->need = WATER_CALM;
      old->calm = 0;
      old->seen = waterRound;
    }
  }
  waterDrawnMany = 0;
}

// ---- the draw ----
// where the processor sees this constant block, NULL if it cannot be sure of it
static const char *waterMemory(WaterStep *c, uint64_t at, size_t size, int block) {
  WaterRoom *r = &c->room[c->hit[block]];
  if (c->hit[block] < (int)c->rooms && at >= r->from && at + size <= r->to && !r->buffer)
    return r->memory ? r->memory + (at - r->from) : NULL;
  for (; c->looked < c->uses && c->uses <= WATER_USES && c->rooms < WATER_ROOMS; c->looked++) {
    id<MTLBuffer> b = c->use[c->looked];
    if (![b respondsToSelector:@selector(contents)] || b.storageMode == MTLStorageModePrivate) continue;
    const char *m = b.contents;
    if (!m) continue;
    uint64_t from = b.gpuAddress;
    c->room[c->rooms++] = (WaterRoom){from, from + b.length, m, b};
  }
  for (int i = (int)c->rooms - 1; i >= 0; i--)
    if (at >= c->room[i].from && at + size <= c->room[i].to) {
      r = &c->room[c->hit[block] = i];
      if (r->buffer && !waterClean(r->buffer)) r->memory = NULL;
      r->buffer = nil;
      return r->memory ? r->memory + (at - r->from) : NULL;
    }
  return NULL;
}

// much of this memory is not cached: there "movntdqa" is four times as fast as an ordinary read (0.05 us per row), and
// nowhere slower
__attribute__((target("sse4.1"))) static void waterTake(uint32_t (*v)[4], const WaterRow *r, int n, const char *m) {
  _mm_mfence();
  for (int i = 0; i < n; i++) _mm_storeu_si128((__m128i *)v[i], _mm_stream_load_si128((__m128i *)(m + r[i].row * 16)));
}

// the numbers of this draw, from the game's constant blocks
static BOOL waterRead(WaterStep *c, const WaterFile *f, const char *blocks, int place) {
  uint64_t at[WATER_BLOCKS];
  memcpy(at, blocks, sizeof at);
  uint32_t (*v)[4] = waterDrawn[place].v, (*last)[4] = c->lastFile == f ? waterDrawn[c->lastPlace].v : NULL;
  c->lastFile = NULL;
  for (int i = 0, n; i < f->rows; i += n) {
    const WaterRow *r = &f->row[i];
    for (n = 1; i + n < f->rows && r[n].block == r->block;) n++;
    // the same block as a draw before it in this step: the chip will find the same numbers for both, whenever it looks
    if (last && at[r->block] == c->lastAt[r->block]) {
      if (last != v) memcpy(v + i, last + i, n * sizeof *v);
      continue;
    }
    const char *m = waterMemory(c, at[r->block], (size_t)(r[n - 1].row + 1) * 16, r->block);
    if (!m || (uintptr_t)m & 15) return NO;
    waterTake(v + i, r, n, m);
  }
  c->lastFile = f;
  c->lastPlace = place;
  memcpy(c->lastAt, at, sizeof at);
  return YES;
}

// ---- the notes ----
static void waterLeave(int k) {
  [waterDepth[k].view release];
  memset(&waterDepth[k], 0, sizeof waterDepth[k]);
}

static BOOL waterSpace(NSUInteger w, NSUInteger h, id queue) { // room for the notes
  if (waterLines && waterLines.width == (w + WATER_SIDE - 1) / WATER_SIDE &&
      waterLines.height == (h + WATER_SIDE - 1) / WATER_SIDE && waterQueue == queue)
    return YES;
  // Metal keeps the order of the notes and the water only within one queue
  if (waterQueue != queue && ++waterQueues > 8) {
    waterTell(6, "the game draws with many command queues, no notes about the depth");
    return NO;
  }
  waterQueue = queue;
  // the command buffers keep the old ones as long as the chip needs them
  [waterHalf release];
  [waterLines release];
  id<MTLTexture> t[2];
  BOOL good = waterImages(w, h, t);
  waterHalf = t[0];
  waterLines = t[1];
  return good;
}

// the notes, in a step of their own right before the one that will most likely draw water. Gives the number of the
// depth picture they are about, 0: none were made
static uint64_t waterNote(WaterStep *c, id<MTLCommandBuffer> b) {
  // the one written last is the one it will read
  WaterDepth *z = &waterDepth[waterDepth[1].wrote > waterDepth[0].wrote];
  if (!z->fine || !(waterCamera.far > 0) || !c->fencing || !c->fences || c->fences > WATER_FENCES ||
      waterRound < waterAgain || ![b retainedReferences] ||
      !waterSpace(z->view.width, z->view.height, [b commandQueue]))
    return 0;
  if (++waterVain > 60) {
    waterVain = 0;
    waterAgain = waterRound + 600;
    waterTell(7, "the notes about the depth were made 60 times and no draw could use them, none for a while");
    return 0;
  }
  id<MTLComputeCommandEncoder> k = [b computeCommandEncoder];
  if (!k) return 0;
  // Metal does not watch over DXMT's images: these are the steps that may have written this one
  @try {
    k.label = @"petit water";
    for (unsigned i = 0; i < c->fences; i++) [k waitForFence:c->fence[i]];
    waterNoteDown(k, czNow(z->view), waterHalf, waterLines, &waterCamera);
  } @finally { [k endEncoding]; }
  c->camera = waterCamera;
  waterNotes++;
  return z->number;
}

// the depth picture with this number in the table. DXMT names every image a step uses
static WaterDepth *waterDepthOf(WaterStep *c, uint64_t number) {
  for (int k = 0; k < 2; k++)
    if (waterDepth[k].view && waterDepth[k].number == number) return &waterDepth[k];
  static unsigned long again;
  if (waterRound < again) return NULL; // looked for in vain not long ago
  id<MTLTexture> d = czListed(c->use, MIN(c->uses, (unsigned)WATER_USES), number);
  // the one not read for longer makes room
  if (!d) {
    again = waterRound + WATER_CALM;
    waterTell(2, "the depth picture was not found, no notes about it");
    return NULL;
  }
  int k = waterDepth[1].read < waterDepth[0].read;
  waterLeave(k);
  BOOL fine = d.pixelFormat == MTLPixelFormatR32Float && d.textureType == MTLTextureType2D && d.mipmapLevelCount == 1 &&
              !d.parentRelativeLevel && !d.parentRelativeSlice && d.swizzle.red == MTLTextureSwizzleRed &&
              d.width >= 256 && d.height >= 256 && d.width <= 16384 && d.height <= 16384;
  if (!(waterTold & 1u << 3)) {
    waterTold |= 1u << 3;
    note("water: the depth picture is %lux%lu, format %lu, kind %lu, %lu levels, usage %lu%s\n", (unsigned long)d.width,
         (unsigned long)d.height, (unsigned long)d.pixelFormat, (unsigned long)d.textureType,
         (unsigned long)d.mipmapLevelCount, (unsigned long)d.usage, fine ? "" : ": not as expected, no notes about it");
  }
  waterDepth[k] = (WaterDepth){[d retain], waterRoot(d), number, waterRound, 0, fine};
  return &waterDepth[k];
}

// are the notes of this step about the picture that this draw will read, with the camera it will have?
static BOOL waterAbout(WaterStep *c, const WaterGate *g, const char *blocks) {
  const char *t =
      [c->table respondsToSelector:@selector(contents)] ? (const char *)[(id<MTLBuffer>)c->table contents] : NULL;
  if (!t || c->tableAt + MAX(g->depth, g->sampler) + 8 > [(id<MTLBuffer>)c->table length]) {
    waterTell(4, "the table of images cannot be read, no notes about the depth");
    return NO;
  }
  // like the draw before it
  uint64_t number, edge, at;
  memcpy(&number, t + c->tableAt + g->depth, 8);
  memcpy(&edge, t + c->tableAt + g->sampler, 8);
  memcpy(&at, blocks, 8);
  if (number == c->fitNumber && edge == c->fitEdge && at == c->fitAt) return c->fits;
  c->fitNumber = number;
  c->fitEdge = edge;
  c->fitAt = at;
  c->fits = NO;
  // the notes are true for one that goes on with the last row above the picture
  if (edge >= WATER_EDGES || atomic_load(&waterEdge[edge]) != 1) {
    waterTell(9, "the depth picture is read with another sampler than expected, no notes about it");
    return NO;
  }
  WaterDepth *z = waterDepthOf(c, number);
  const WaterRow r[3] = {{.row = g->near}, {.row = g->pixel}, {.row = g->far}};
  const char *m = waterMemory(c, at, (size_t)(MAX(MAX(g->near, g->pixel), g->far) + 1) * 16, 0);
  if (!z || !m || (uintptr_t)m & 15) return NO;
  z->read = waterRound;
  if (!z->fine) return NO;
  // the ray counts in pixels of this picture
  float v[3][4];
  waterTake((uint32_t (*)[4])v, r, 3, m);
  WaterCamera now = {v[0][2], v[0][3], v[2][2]};
  BOOL fine = now.za > 0 && now.zb >= 0 && now.far > 0 && now.za < 1e6f && now.zb < 1e6f && now.far < 1e6f &&
              fabsf(v[1][0] * z->view.width - 1) < 1e-5f && fabsf(v[1][1] * z->view.height - 1) < 1e-5f;
  // for the next frame
  if (!fine) {
    waterCamera = (WaterCamera){0};
    waterTell(8, "the camera's numbers are not as expected, no notes about the depth");
    return NO;
  }
  waterCamera = now;
  if (!c->noted || c->noted != number || memcmp(&now, &c->camera, sizeof now) || waterQueue != [c->buffer commandQueue])
    return NO;
  waterVain = 0;
  return c->fits = YES;
}

static void waterBegin(WaterStep *c) { // the first water of a drawing step, seen or not
  // the next frame is most likely like this one
  c->sea = YES;
  if (c->key < 0) {
    int k = 0;
    for (int i = 0; i < WATER_KEYS; i++)
      if (!waterKey[i].on || (waterKey[k].on && waterKey[i].missed > waterKey[k].missed)) k = i;
    waterKey[c->key = k] = (WaterKey){c->place, 0, YES};
  }
  waterKey[c->key].missed = 0;
  c->writes = 0;
  if (!waterSmall) waterLast = waterCopies;
  // the second such step of this frame. (A frame that does not write a depth picture as it should ends after 0.1 s)
  uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  if (!waterOver && t - waterBegan < 100000000) return;
  waterOver = NO;
  waterBegan = t;
  waterRound++;
  waterMany = waterManyNow;
  waterManyNow = 0;
  if (waterDrawnMany) waterLearn();
  waterDrawnMany = 0;
  c->lastFile = NULL;
  // the game has another one now
  for (int k = 0; k < 2; k++)
    if (waterDepth[k].view && waterDepth[k].read + WATER_KEEP < waterRound) waterLeave(k);
  if (waterRound == 1 || waterRound % (waterSmall ? MAX(1, WATER_ASK / 4) : WATER_ASK) == 0) waterAsk = 40;
}

// which program may draw now? nil: the one without numbers. notes: what it has to find at place 0, nil: it does not
// look there
static id waterFits(WaterStep *c, id<MTLTexture> *notes) {
  // nothing of it is seen, or only a handful of pixels: not worth reading its numbers | what this step uses was not
  // written down
  WaterPipe *p = c->water;
  const WaterFile *f = &waterFiles[p->file];
  if (!c->sea) waterBegin(c);
  waterManyNow++;
  if (waterSmall || !c->kept) return nil;
  waterDraws++;
  const char *b =
      [c->blocks respondsToSelector:@selector(contents)] ? (const char *)[(id<MTLBuffer>)c->blocks contents] : NULL;
  if (!b || c->blocksAt + WATER_BLOCKS * 8 > [(id<MTLBuffer>)c->blocks length] || ![c->buffer retainedReferences]) {
    waterTell(0, "the constant blocks cannot be found, no numbers are written in");
    return nil;
  }
  // it helps until the numbers are known, and whenever they are not
  BOOL there = f->gate && waterPays && waterAbout(c, f->gate, b + c->blocksAt);
  *notes = there ? waterLines : waterNever;
  if (f->gate && waterPays && !atomic_load(&p->ownState)) waterOrder(p, NULL);
  BOOL full = waterDrawnMany >= (p->looked == waterRound ? WATER_DRAWS - WATER_LATE : WATER_DRAWS);
  int place = full ? WATER_DRAWS : (int)waterDrawnMany;
  WaterNumbers *v = &waterDrawn[place].v;
  BOOL read = waterRead(c, f, b + c->blocksAt, place);
  if (!read) waterTell(1, "a constant block cannot be read, its water draws without numbers written in");
  else if (!full) {
    waterDrawn[waterDrawnMany++].pipe = p;
    p->looked = waterRound;
  }
  for (int i = 0; read && i < WATER_SETS; i++) {
    int k = (p->hit + i) % WATER_SETS;
    WaterSet *s = &p->set[k];
    if (!s->need || atomic_load(&s->state) != 2 || !waterSame(f, s, *v)) continue;
    p->hit = k;
    if (!s->gate) *notes = nil;
    return s->twin;
  }
  return there && atomic_load(&p->ownState) == 2 ? p->own : nil;
}

static void waterHear(WaterStep *c) { // this step counts the pixels of its water
  id<MTLBuffer> b = c->count;
  float all = (float)c->w * c->h;
  waterAsk = 0;
  [c->buffer addCompletedHandler:^(id<MTLCommandBuffer> x) {
    const uint64_t *n = b.contents;
    const uint8_t *gate = (const uint8_t *)(n + WATER_COUNTS);
    if (x.status != MTLCommandBufferStatusCompleted) return;
    uint64_t s = 0, g = 0, bits;
    for (int i = 0; i < WATER_COUNTS; i++) {
      s += n[i];
      if (gate[i]) g += n[i];
    }
    float share[2] = {s / MAX(1.0f, all), g / MAX(1.0f, all)};
    memcpy(&bits, share, 8);
    atomic_store(&waterPixels, bits);
    atomic_fetch_add(&waterAnswers, 1);
  }];
}

static BOOL waterBefore(id e, WaterStep *c) { // DXMT draws water. YES: waterAfter() has to put something back
  if (!os_unfair_lock_trylock(&waterLock)) return NO;
  if (atomic_load(&waterOwner) != c) {
    os_unfair_lock_unlock(&waterLock);
    return NO;
  }
  id twin = nil;
  id<MTLTexture> notes = nil;
  BOOL count = NO;
  // DXMT hands over all images in tables, so place 0 is free
  @try {
    twin = waterFits(c, &notes); // it also learns, so it is asked in any case
    if (!trialsMay(TRIALS_WATER)) twin = nil;
    if (twin) {
      trialsUsed(TRIALS_WATER);
      waterFast++;
      if (notes) waterRealTexture(e, @selector(setFragmentTexture:atIndex:), notes, 0);
      waterRealSet(e, @selector(setRenderPipelineState:), twin);
      int f = c->water->file;
      if (notes && notes == waterLines) {
        waterHelped++;
        if (!(waterKnown >> f & 1)) {
          waterKnown |= 1u << f;
          note("water: active, %s draws with notes about the depth from now on\n", waterFiles[f].name);
        }
      }
      if (twin != c->water->own && !(waterActive >> f & 1)) {
        waterActive |= 1u << f;
        note("water: active, %s draws with its numbers written in from now on\n", waterFiles[f].name);
      }
    }
    if (c->counts && c->counted < WATER_COUNTS) {
      if (!c->counted) waterHear(c);
      ((uint8_t *)c->count.contents)[WATER_COUNTS * 8 + c->counted] = waterFiles[c->water->file].gate != NULL;
      waterRealCount(e, @selector(setVisibilityResultMode:offset:), MTLVisibilityResultModeCounting, 8 * c->counted++);
      count = YES;
    }
    if (waterDraws && waterDraws % WATER_TELL == 0 && !waterSmall && waterDraws <= 20ul * WATER_TELL)
      note(
          "water: %lu of the first %lu draws were faster ones, %lu of them with notes about the depth (made %lu times); it covers %.0f%% of the picture\n",
          waterFast, waterDraws, waterHelped, waterNotes, waterShare * 100);
  } @catch (NSException *x) { waterOops(x); }
  os_unfair_lock_unlock(&waterLock);
  return twin || count;
}

// everything as DXMT left it
static void waterAfter(id e, WaterStep *c) {
  waterRealSet(e, @selector(setRenderPipelineState:), c->water->pipe);
  if (c->counts) waterRealCount(e, @selector(setVisibilityResultMode:offset:), MTLVisibilityResultModeDisabled, 0);
}

// ---- the drawing steps ----
static void waterWeigh(void) { // the chip has counted the pixels: is there enough water to be worth anything?
  static int heard, lines;
  int n = atomic_load(&waterAnswers);
  if (n == heard) return;
  heard = n;
  uint64_t bits = atomic_load(&waterPixels);
  float share[2];
  memcpy(share, &bits, 8);
  waterShare = share[0];
  waterSea = share[1];
  BOOL was = waterSmall;
  // a full screen gains about 1 ms, a draw costs the processor about 1.5 us
  waterSmall = waterShare < (was ? 1.5f : 1.0f) * MAX(0.02f, waterMany * 0.0015f);
  if (was && !waterSmall && lines++ < 20) note("water: seen, it covers %.0f%% of the picture\n", waterShare * 100);
  // measured: they are made in 0.11 to 0.15 ms and save 3.4 ms on a full screen
  BOOL pays = atomic_load(&waterReady) && !waterSmall && waterSea > (waterPays ? 0.05f : 0.08f);
  if (pays && !waterPays && lines++ < 20)
    note("water: the sea covers %.0f%% of the picture, so notes about the depth are worth it\n", waterSea * 100);
  waterPays = pays;
}

static void waterOverNow(WaterStep *c) { // the last see-through step is over, with all its parts
  // water was expected there
  if (c->key >= 0 && !c->sea && ++waterKey[c->key].missed > 2) waterKey[c->key].on = NO;
  c->key = -1;
  c->noted = 0;
  c->sea = NO;
}

static void waterUnfence(WaterStep *c) {
  for (unsigned i = MIN(c->fences, (unsigned)WATER_FENCES); i--;) [c->fence[i] release];
  c->fences = 0;
  c->fencing = NO;
}

// a step will write a picture of single numbers. The depth picture the water reads is one: the game copies its depth
// three times per frame, always into the same image
static void waterWrote(WaterStep *c, id<MTLTexture> t) {
  // no notes this time
  if (!os_unfair_lock_trylock(&waterLock)) {
    c->fencing = NO;
    return;
  }
  // no water any more
  @try {
    waterOverNow(c);
    waterCopies++;
    c->writes++;
    c->steps = 0;
    if (!waterPays) waterUnfence(c);
    if (waterCopies - waterLast > WATER_REST)
      for (int k = 0; k < 2; k++)
        if (waterDepth[k].view) waterLeave(k);
    void *root = waterDepth[0].view || waterDepth[1].view ? waterRoot(t) : NULL;
    for (int k = 0; root && k < 2; k++)
      if (waterDepth[k].root == root) {
        waterDepth[k].wrote = waterCopies;
        waterUnfence(c);
        c->fencing = waterPays;
      }
  } @catch (NSException *x) { waterOops(x); }
  os_unfair_lock_unlock(&waterLock);
}

static BOOL waterComes(id b, MTLRenderPassDescriptor *d) { // DXMT begins a drawing step. YES: it may draw water
  MTLRenderPassColorAttachmentDescriptorArray *a = d.colorAttachments;
  id<MTLTexture> t = a[0].texture;
  MTLPixelFormat f = t ? t.pixelFormat : MTLPixelFormatInvalid;
  id<MTLTexture> z = d.depthAttachment.texture;
  WaterStep *c = waterStep;
  // not the kind of step that draws see-through things. (Two steps of the game's cloud layer have a depth picture of
  // twice their size. If the chip counted pixels there, empty.h could not leave these steps out, nor the seven after
  // them)
  if (f != MTLPixelFormatRGBA16Float || !z || a[1].texture || z.width != t.width || z.height != t.height) {
    // the game copies its depth into such a picture three times per frame, before the water
    if (!c || c != atomic_load(&waterOwner)) return NO;
    c->others++;
    if (f == MTLPixelFormatR32Float && !a[1].texture && t.width >= 256 && t.height >= 256) {
      waterOver = YES;
      waterWrote(c, t);
    }
    return NO;
  }
  if (!c) {
    if (!(waterStep = c = calloc(1, sizeof *c))) return NO;
    c->key = -1;
  }
  // no other step in between: the same step in parts. Counting goes on in the same buffer, and the notes are still true
  if (c == atomic_load(&waterOwner) && c->steps && !c->others && c->w == t.width && c->h == t.height &&
      a[0].loadAction == MTLLoadActionLoad)
    return YES;
  if (!os_unfair_lock_trylock(&waterLock)) {
    c->others++;
    return NO;
  }
  WaterStep *who = atomic_load(&waterOwner);
  uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  if (who && who != c && now - waterOwned < 1000000000) {
    os_unfair_lock_unlock(&waterLock);
    c->others++;
    return NO;
  }
  atomic_store(&waterOwner, c);
  waterOwned = now;
  BOOL may = YES;
  @try {
    id<MTLBuffer> n = c->count;
    c->count = nil;
    if (n && !c->counted && !waterSpare) waterSpare = n;
    else [n release];
    c->counted = 0;
    waterOverNow(c);
    c->w = t.width;
    c->h = t.height;
    waterWeigh();
    // so many depth pictures since the last water, so many see-through steps since the last of them
    c->steps++;
    c->place = MIN(c->writes, 65535u) << 16 | MIN(c->steps, 65535u);
    for (int i = 0; i < WATER_KEYS; i++)
      if (waterKey[i].on && waterKey[i].place == c->place) c->key = i;
    if (c->key >= 0 && waterPays && atomic_load(&waterLookers) && trialsMay(TRIALS_WATER)) c->noted = waterNote(c, b);
    if (waterAsk > 0 && (waterAsk--, !d.visibilityResultBuffer) &&
        (c->count =
             waterSpare ?: [waterGpu newBufferWithLength:WATER_COUNTS * 9 options:MTLResourceStorageModeShared])) {
      memset(c->count.contents, 0, WATER_COUNTS * 9);
      waterSpare = nil;
    }
  } @catch (NSException *x) {
    waterOops(x);
    may = NO;
  }
  os_unfair_lock_unlock(&waterLock);
  return may;
}

// ---- the calls of DXMT. While no see-through step is open, each costs one comparison ----
static id waterNewHook(id b, SEL s, MTLRenderPassDescriptor *d) {
  if (!atomic_load_explicit(&waterPipeCount, memory_order_relaxed) ||
      !atomic_load_explicit(&waterOn, memory_order_relaxed)) {
    __attribute__((musttail)) return waterRealNew(b, s, d);
  }
  BOOL may = NO, count = NO;
  @try {
    may = waterComes(b, d);
    if (may && waterStep->count && !d.visibilityResultBuffer) {
      d.visibilityResultBuffer = waterStep->count;
      count = YES;
    }
  } @catch (NSException *x) { waterOops(x); }
  id e = waterRealNew(b, s, d);
  if (count) d.visibilityResultBuffer = nil;
  WaterStep *c = waterStep;
  if (may && e) {
    c->step = e;
    c->buffer = b;
    c->blocks = c->table = nil;
    c->blocksAt = c->tableAt = 0;
    c->fitNumber = c->fitEdge = c->fitAt = 0;
    c->water = NULL;
    c->others = 0;
    c->counts = count;
    c->kept = !waterSmall;
    c->uses = c->looked = c->rooms = 0;
    memset(c->hit, 0, sizeof c->hit);
    c->lastFile = NULL;
    atomic_store_explicit(&waterNow, e, memory_order_relaxed);
  }
  // only has the address of an old one
  else if (e == (id)atomic_load_explicit(&waterNow, memory_order_relaxed))
    atomic_store(&waterNow, NULL);
  return e;
}

static void waterSetHook(id e, SEL s, id p) {
  if (WATER_MINE(e)) waterStep->water = waterPipeOf(p);
  __attribute__((musttail)) return waterRealSet(e, s, p);
}

static void waterBufferHook(id e, SEL s, id b, NSUInteger o, NSUInteger i) {
  if (i < 2 && WATER_MINE(e)) {
    WaterStep *c = waterStep;
    if (i) {
      c->table = b;
      c->tableAt = o;
    } else {
      c->blocks = b;
      c->blocksAt = o;
    }
  }
  __attribute__((musttail)) return waterRealBuffer(e, s, b, o, i);
}

static void waterOffsetHook(id e, SEL s, NSUInteger o, NSUInteger i) {
  if (i < 2 && WATER_MINE(e)) {
    if (i) waterStep->tableAt = o;
    else waterStep->blocksAt = o;
  }
  __attribute__((musttail)) return waterRealOffset(e, s, o, i);
}

static void waterUseHook(id e, SEL s, id r, NSUInteger u, NSUInteger g) {
  if (WATER_MINE(e) && waterStep->kept) {
    WaterStep *c = waterStep;
    if (c->uses < WATER_USES) c->use[c->uses] = r;
    c->uses++;
  }
  __attribute__((musttail)) return waterRealUse(e, s, r, u, g);
}

static void waterEndHook(id e, SEL s) {
  if (WATER_MINE(e)) {
    atomic_store_explicit(&waterNow, NULL, memory_order_relaxed);
    waterStep->step = nil;
    waterStep->water = NULL;
  }
  __attribute__((musttail)) return waterRealEnd(e, s);
}

// every step of DXMT ends with one of these
static inline void waterFenced(id e, id f) {
  WaterStep *c = waterStep;
  if (!c) return;
  if (e != c->step) c->others++;
  if (c->fencing) {
    if (c->fences < WATER_FENCES) c->fence[c->fences] = [f retain];
    c->fences++;
  }
}

static void waterFenceHook(id e, SEL s, id f, NSUInteger g) {
  waterFenced(e, f);
  __attribute__((musttail)) return waterRealFence(e, s, f, g);
}

static void waterFenceKHook(id e, SEL s, id f) {
  waterFenced(e, f);
  __attribute__((musttail)) return waterRealFenceK(e, s, f);
}

static void waterFenceBHook(id e, SEL s, id f) {
  waterFenced(e, f);
  __attribute__((musttail)) return waterRealFenceB(e, s, f);
}

#define WATER_DRAW(call) \
  if (!WATER_MINE(e) || !waterStep->water) { __attribute__((musttail)) return call; } \
  BOOL back = waterBefore(e, waterStep); \
  call; \
  if (back) waterAfter(e, waterStep)

static void waterDrawHook(id e, SEL s, MTLPrimitiveType t, NSUInteger v0, NSUInteger n, NSUInteger i, NSUInteger b) {
  WATER_DRAW(waterRealDraw(e, s, t, v0, n, i, b));
}

static void waterIndexedHook(id e, SEL s, MTLPrimitiveType t, NSUInteger n, MTLIndexType it, id ib, NSUInteger o,
                             NSUInteger i, NSInteger bv, NSUInteger b) {
  WATER_DRAW(waterRealIndexed(e, s, t, n, it, ib, o, i, bv, b));
}

static void waterIndirectHook(id e, SEL s, MTLPrimitiveType t, id b, NSUInteger o) {
  WATER_DRAW(waterRealIndirect(e, s, t, b, o));
}

static void waterBothHook(id e, SEL s, MTLPrimitiveType t, MTLIndexType it, id ib, NSUInteger io, id b, NSUInteger o) {
  WATER_DRAW(waterRealBoth(e, s, t, it, ib, io, b, o));
}

static void waterCopyHook(id e, SEL s, id a, NSUInteger ao, id b, NSUInteger bo, NSUInteger n) {
  waterStain(b);
  __attribute__((musttail)) return waterRealCopy(e, s, a, ao, b, bo, n);
}

static void waterFillHook(id e, SEL s, id b, NSRange r, uint8_t v) {
  waterStain(b);
  waterRealFill(e, s, b, r, v);
}

static id waterPipeHook(id g, SEL s, MTLRenderPipelineDescriptor *x, MTLPipelineOption o, void *r, NSError **e) {
  id p = waterRealPipe(g, s, x, o, r, e);
  if (p && atomic_load(&waterOn)) @try {
      waterNewWater(p, x);
    } @catch (NSException *y) { waterOops(y); }
  return p;
}

static id waterSamplerHook(id g, SEL s, MTLSamplerDescriptor *x) {
  id p = waterRealSampler(g, s, x);
  if (p) @try {
      waterSampled(p, x);
    } @catch (NSException *y) { waterOops(y); }
  return p;
}

// gpu_fix.h looks who calls it, and has to go on seeing DXMT
static id waterLibraryHook(id g, SEL s, dispatch_data_t data, NSError **e) {
  if (data && atomic_load(&waterOn)) waterSeen(data);
  __attribute__((musttail)) return waterRealLibrary(g, s, data, e);
}

// ---- what petit_boost.m calls ----
typedef struct {
  Class c;
  const char *name, *types;
  IMP to;
  void *was;
} WaterHook;

// all of them, or none if one is not as expected. to = NULL: only called
static BOOL waterSwap(const WaterHook *h, int n) {
  for (int i = 0; i < n; i++) {
    Method m = h[i].c ? class_getInstanceMethod(h[i].c, sel_registerName(h[i].name)) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    if (!t || strcmp(t, h[i].types)) {
      note("water: this macOS is different (%s %s), doing nothing\n", h[i].name, t ?: "missing");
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
    if (h[i].to && !class_addMethod(h[i].c, s, h[i].to, h[i].types)) {
      IMP before = method_setImplementation(class_getInstanceMethod(h[i].c, s), h[i].to);
      if (before != was) *(IMP *)h[i].was = before;
    }
  }
  return YES;
}

// when DXMT is loaded, after gpu_fixStart()
static void waterStart(void) { waterWanted = isGame() && WATER_FILES > 0 && featureOn("water"); }

// at the first image DXMT makes, after emptyDevice() and before smoothDevice(): no constant block has been copied yet
static void waterDevice(id<MTLDevice> d) {
  @autoreleasepool {
    if (!waterWanted || waterGpu) return;
    if (!gf.newContext) {
      note("water: DXMT's tools are missing, doing nothing\n");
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
    id c = [b computeCommandEncoder];
    [c endEncoding];
    id<MTLBlitCommandEncoder> l = [b blitCommandEncoder];
    [l endEncoding];
    id r = [b renderCommandEncoderWithDescriptor:a];
    [r endEncoding];
    Class dc = object_getClass(d), bc = object_getClass(b), rc = object_getClass(r), cc = object_getClass(c),
          lc = object_getClass(l);
    waterGpu = [d retain];
    waterNotesOn = featureOn("water-notes");
    // never two programs at once
    waterWork = swapsQueue
                    ?: dispatch_queue_create("petit water", dispatch_queue_attr_make_with_qos_class(
                                                                DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    const WaterHook hooks[] = {
        {rc, "setVisibilityResultMode:offset:", "v32@0:8Q16Q24", NULL, &waterRealCount},
        {rc, "setFragmentTexture:atIndex:", "v32@0:8@16Q24", NULL, &waterRealTexture},
        {rc, "updateFence:afterStages:", "v32@0:8@16Q24", (IMP)waterFenceHook, &waterRealFence},
        {cc, "updateFence:", "v24@0:8@16", (IMP)waterFenceKHook, &waterRealFenceK},
        {lc, "updateFence:", "v24@0:8@16", (IMP)waterFenceBHook, &waterRealFenceB},
        {rc, "setRenderPipelineState:", "v24@0:8@16", (IMP)waterSetHook, &waterRealSet},
        {rc, "setFragmentBuffer:offset:atIndex:", "v40@0:8@16Q24Q32", (IMP)waterBufferHook, &waterRealBuffer},
        {rc, "setFragmentBufferOffset:atIndex:", "v32@0:8Q16Q24", (IMP)waterOffsetHook, &waterRealOffset},
        {rc, "useResource:usage:stages:", "v40@0:8@16Q24Q32", (IMP)waterUseHook, &waterRealUse},
        {rc, "endEncoding", "v16@0:8", (IMP)waterEndHook, &waterRealEnd},
        {rc, "drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:", "v56@0:8Q16Q24Q32Q40Q48",
         (IMP)waterDrawHook, &waterRealDraw},
        {rc, "drawPrimitives:indirectBuffer:indirectBufferOffset:", "v40@0:8Q16@24Q32", (IMP)waterIndirectHook,
         &waterRealIndirect},
        {rc,
         "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:",
         "v80@0:8Q16Q24Q32@40Q48Q56q64Q72", (IMP)waterIndexedHook, &waterRealIndexed},
        {rc, "drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:indirectBufferOffset:",
         "v64@0:8Q16Q24@32Q40@48Q56", (IMP)waterBothHook, &waterRealBoth},
        {lc, "copyFromBuffer:sourceOffset:toBuffer:destinationOffset:size:", "v56@0:8@16Q24@32Q40Q48",
         (IMP)waterCopyHook, &waterRealCopy},
        {lc, "fillBuffer:range:value:", "v44@0:8@16{_NSRange=QQ}24C40", (IMP)waterFillHook, &waterRealFill},
        {dc, "newSamplerStateWithDescriptor:", "@24@0:8@16", (IMP)waterSamplerHook, &waterRealSampler},
        {dc, "newLibraryWithData:error:", "@32@0:8@16^@24", (IMP)waterLibraryHook, &waterRealLibrary},
        {dc, "newRenderPipelineStateWithDescriptor:options:reflection:error:", "@48@0:8@16Q24^@32^@40",
         (IMP)waterPipeHook, &waterRealPipe},
        {bc, "renderCommandEncoderWithDescriptor:", "@24@0:8@16", (IMP)waterNewHook, &waterRealNew}};
    if (!r || !c || !l || !waterSwap(hooks, sizeof hooks / sizeof *hooks)) return;
    // is a copy really noticed?
    id<MTLBuffer> x[3];
    for (int i = 0; i < 3; i++) x[i] = [[d newBufferWithLength:256 options:MTLResourceStorageModeShared] autorelease];
    l = [b blitCommandEncoder];
    [l copyFromBuffer:x[0] sourceOffset:0 toBuffer:x[1] destinationOffset:0 size:256];
    [l fillBuffer:x[2] range:NSMakeRange(0, 256) value:0];
    [l endEncoding];
    if (!waterClean(x[0]) || waterClean(x[1]) || waterClean(x[2])) {
      note("water: copies into buffers are not noticed on this macOS, doing nothing\n");
      return;
    }
    atomic_store(&waterOn, YES);
    note("water: ready, %d of the game's water shaders are known\n", WATER_FILES);
  }
}
#endif
