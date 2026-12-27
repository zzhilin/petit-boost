// Petit Boost: the library that makes Petit Planet run better in Petit Mac.
//
// Petit Mac's graphics layer (DXMT) is one file, winemetal.so, which Wine loads into the game. This library takes that
// name and passes everything on to the original, kept next to it as winemetal_real.so. So it starts by itself with
// every launch of the game.
//
// Each part has its own file, which explains what it does and why:
//   compression.h   images stay losslessly compressed in memory
//   compression_new.h  the same on other chips than the M5: tests first what is right there
//   gpu_fix.h       cheaper texture reads and divisions in the game's shaders
//   swaps.h         faster versions of single shaders, from the folder Shaders
//   groups.h        faster versions of compute jobs, which need another group size
//   corner.h        the corner shading (GTAO)
//   depth.h         knows what is in the depth picture, for the reflections in mirror.h
//   water.h         the water, with the lists and patches in the folder Water
//   clouds.h        the clouds
//   empty.h         skips drawing steps that have nothing to draw
//   flow.h          the order of DXMT's command buffers
//   window_fix.h    the game fills the screen after the displays have changed
//   pointer_fix.h   the pointer can leave the game
//   timer_fix.h     short waits end on time
//   dock.h          one icon in the Dock while Petit Mac is open
//   smooth.h        generated pictures between the real ones, off until it is turned on
//   overlay.h       the FPS overlay of macOS
//   fits.h          tells the app whether the game still uses the shaders that are known here
//   chip.h          which graphics chip this is
//   trials.h        finds out on a chip that is new to us which of these parts are faster there
//   safety.h        the switches, and a pause after failed starts
//
// It opens no file of the game, sends no input and changes nothing in the game's own memory. It changes how Wine and
// DXMT talk to macOS, and DXMT's translated shaders in memory. Built without automatic reference counting on purpose:
// images are handed back exactly as Metal made them.

#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <pthread.h>
#import <signal.h>
#import <stdatomic.h>
#import <sys/stat.h>
#import <sys/sysctl.h>

typedef void (*SetUsage)(id, SEL, MTLTextureUsage);
static SetUsage realSetUsage;
static uintptr_t layerStart, layerEnd; // where DXMT's own code sits in memory
static int logFile = -1;

#ifndef NOTE_MOST
#define NOTE_MOST (8 << 20) // bytes. 21 minutes of play write 0.07 MB, so only a line that repeats for ever gets here
#endif
static _Atomic long noteLeft = NOTE_MOST;

static void note(const char *format, ...) {
  if (logFile < 0 || atomic_load_explicit(&noteLeft, memory_order_relaxed) <= 0) return;
  va_list a;
  va_start(a, format);
  int n = vdprintf(logFile, format, a);
  va_end(a);
  if (n <= 0) return;
  long before = atomic_fetch_sub(&noteLeft, n);
  if (before > 0 && before <= n) dprintf(logFile, "the log is full, nothing more is written\n");
}

// Only the game itself gets the fixes and writes the log. Its helper programs load this library too, and some carry the
// game's path in their options, so only the first .exe on the command line counts.
static BOOL isGame(void) {
  // asked first while the library is loaded, before it has threads of its own
  static int answer = -1;
  if (answer >= 0) return answer;
  int mib[3] = {CTL_KERN, KERN_PROCARGS2, getpid()};
  size_t size = 0;
  answer = NO;
  if (sysctl(mib, 3, NULL, &size, NULL, 0) || size < sizeof(int)) return NO;
  char *b = calloc(1, size + 1);
  if (!b) return NO;
  if (!sysctl(mib, 3, b, &size, NULL, 0)) {
    int count = *(int *)b;
    char *p = b + sizeof(int), *end = b + size;
    p += strlen(p);
    while (p < end && !*p) p++; // skips the path of Wine itself
    for (; count > 0 && p < end; count--, p += strlen(p) + 1) {
      const char *dot = strcasestr(p, ".exe"), *name = dot;
      if (!dot) continue;
      while (name > p && name[-1] != '\\' && name[-1] != '/') name--;
      answer = dot - name == 11 && !strncasecmp(name, "PetitPlanet", 11);
      break;
    }
  }
  free(b);
  return answer;
}

#include "safety.h"
#include "chip.h"
#include "flow.h"
#include "trials.h"
#include "compression.h"
#include "fits.h"
#include "gpu_fix.h"
#include "swaps.h"
#include "groups.h"
#include "empty.h"
#include "water.h"
#include "depth.h"
#include "corner.h"
#include "clouds.h"
#include "window_fix.h"
#include "pointer_fix.h"
#include "timer_fix.h"
#include "dock.h"
#include "smooth.h"
#include "overlay.h"

// the parts that need the graphics chip; a part that was not started does nothing here
static void hookDevice(void) {
  @autoreleasepool {
    note("the first image is made\n"); // the app reads this, too: without it the game never came as far as drawing
    overlayWait();                     // our hooks must sit above those of Apple's overlay
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    BOOL graphics = featureOn("graphics");
    if (graphics) flowDevice(device);   // first: its hooks must sit below all others
    if (graphics) trialsDevice(device); // before the parts it tries out
    compressionDevice(device);
    gpu_fixDevice(device);
    if (graphics) groupsDevice(device); // before swaps.h and smooth.h: they go on seeing DXMT's own jobs
    swapsDevice(device); // before smooth.h: it must go on seeing DXMT's own programs, not their faster twins
    emptyDevice(device); // after swaps.h, before smooth.h: it has to know DXMT's own programs
    depthDevice(device); // the same; and after groups.h, whose pyramid asks it for a program
    // after groups.h: from here the depth pyramid is made by the game's own program. Before smooth.h: it must see
    // DXMT's calls first
    cornerDevice(device);
    cloudsDevice(device); // after swaps.h; before smooth.h: it must see the draws as DXMT wrote them, not ours
    waterDevice(device);  // after swaps.h, before smooth.h: it has to know DXMT's own programs
    smoothDevice(device); // after compression.h, whose hooks must see the images it makes
    if (smoothQueue) compressionOwnQueue(smoothQueue); // what this queue draws never goes into an image of DXMT
  }
}

// The first image description DXMT fills in: Metal is ready by then, so this is the safe moment to go on.
static void watchSetUsage(id t, SEL s, MTLTextureUsage usage) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  uintptr_t caller = (uintptr_t)__builtin_return_address(0);
  if (caller >= layerStart && caller < layerEnd) pthread_once(&once, hookDevice);
  realSetUsage(t, s, usage);
}

__attribute__((constructor)) static void start(void) {
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *name = _dyld_get_image_name(i), *base = name ? strrchr(name, '/') : NULL;
    if (!base || strcmp(base, "/winemetal_real.so")) continue;
    unsigned long size = 0;
    uint8_t *code = getsegmentdata((const struct mach_header_64 *)_dyld_get_image_header(i), "__TEXT", &size);
    layerStart = (uintptr_t)code;
    layerEnd = layerStart + size;
  }
  if (!layerStart || !isGame()) return; // the helper programs get Petit Mac's layer as it is
  safetyStart();
  const char *home = getenv("HOME");
  char path[1200];
  if (home) {
    snprintf(path, sizeof path, "%s/Library/Logs/PetitBoost.txt", home);
    logFile = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
  }
  note("Petit Boost %s\n", BUILD_ID);
  if (paused) {
    note("paused after failed starts, doing nothing\n");
    return;
  }

  // One line per switch in the app. A switch that is off means that nothing of that part is installed at all.
  if (featureOn("graphics")) {
    // Divisions: about 110 of the game's pixel and compute shaders divide with full precision (730 divisions), all
    // others may calculate x * (1 / y) already. With this they all may. Outside the game this made those 110 shaders
    // 12% faster. In a still 5K test picture 1 of 11,000 pixels changed by one step of 255, in a moving test scene 1 of
    // 500, nearly all by one step. Hidden switch "divisions", for comparisons.
    gpu_fixDivision = featureOn("divisions");
    // swaps.h tells gpu_fix.h which shaders have a patch
    compressionStart();
    swapsStart();
    gpu_fixStart();
    groupsStart();
    emptyStart();
    waterStart();
    cornerStart();
    depthStart();
    cloudsStart();
  }
  if (featureOn("window")) window_fixStart();
  if (featureOn("pointer")) pointer_fixStart();
  if (featureOn("timer")) timer_fixStart();
  if (featureOn("dock")) dockStart();
  if (featureOn("smooth")) smoothStart();
  overlayStart();
  Class c = NSClassFromString(@"MTLTextureDescriptorInternal");
  Method m = c ? class_getInstanceMethod(c, @selector(setUsage:)) : NULL;
  if (!m) {
    note("this macOS version is different, the graphics part does nothing\n");
    return;
  }
  realSetUsage = (SetUsage)method_getImplementation(m);
  if (!class_addMethod(c, @selector(setUsage:), (IMP)watchSetUsage, method_getTypeEncoding(m)))
    method_setImplementation(m, (IMP)watchSetUsage);
  note("loaded, waiting for the first image\n");
}
