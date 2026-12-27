// window_fix.h: keeps the game's window covering its whole display when the displays change during play
// (lid opened or closed, another main display, a display unplugged and plugged in again, another resolution).
//
// Why it is needed: Wine keeps three notes about the displays in its temporary registry and never brings them up to
// date.
// 1. "Initial Display Mode": the mode every display had when Wine started. Only while a display is still in that mode
//    does Wine tell Windows its full (Retina) pixel size. Opening the lid gives the Studio Display another mode, so
//    Windows is suddenly told half the size, while the driver goes on drawing at double density: the game's window ends
//    up as a quarter of the screen, with the pointer kept inside it.
// 2. The numbered list of displays (links that are never changed once they exist). When another display takes a number,
//    for example because the Studio Display was unplugged, Windows is told about a display that is gone and falls back
//    to 1024x768.
// 3. The normal mode of every display: the one to go back to when a program asks for it. An old one would make Wine
//    switch the real display.
// What this does: the moment the displays change it brings the first two up to date, so everything is as if the game
// had just been started with the present displays, and Wine's own update, which runs a few hundredths of a second
// later, gets it right. Once the displays have been quiet for a moment it checks the result, brings the third note up
// to date, and only if the result is wrong it asks Wine to read the displays again.
//
// Wine's update has a dangerous spot: if a display disappears while it runs, it is cut short and its locks stay taken
// for good, and whoever waits for them freezes. Inside the game this spot is closed (wfCopyMode). The update that
// Wine's desktop process does cannot be protected from here, so the game never asks for an update while displays are
// changing, and never waits for a lock that is taken.
//
// It uses only those notes, a few Objective-C methods of Wine's Mac driver and one entry in that driver's list of macOS
// functions. It does not touch the game's files, code or memory, sends no input, starts no thread and changes no
// display. Needs from the file that includes it: note(), featureOn(), isGame(). Link with AppKit, QuartzCore and
// CoreGraphics. Call window_fixStart() once, when the library is loaded. Switch: "window_fix".

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/graphics/IOGraphicsTypes.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach/mach.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>

// ---- the few Windows types and Wine functions used here -------------------------------------------------------------
// UNICODE_STRING
typedef struct {
  uint16_t bytes, room;
  const uint16_t *text;
} wfString;

// OBJECT_ATTRIBUTES
typedef struct {
  uint32_t size;
  void *parent;
  const wfString *name;
  uint32_t flags;
  void *a, *b;
} wfPlace;

// KEY_VALUE_PARTIAL_INFORMATION
typedef struct {
  uint32_t index, type, bytes;
  uint8_t data[1024];
} wfValue;

typedef struct {
  uint16_t name[32], spec, driver, size, extra;
  uint32_t fields;
  int32_t x, y;
  uint32_t turn, fixed;
  int16_t s[5];
  uint16_t form[32], logpix;
  uint32_t bits, w, h, flags, hz, rest[8];
} wfMode; // DEVMODEW

_Static_assert(sizeof(wfPlace) == 48 && offsetof(wfValue, data) == 12 && sizeof(wfMode) == 220 &&
                   offsetof(wfMode, fields) == 72 && offsetof(wfMode, w) == 172,
               "Windows types");

enum {
  wfText_ = 1 /* REG_SZ */,
  wfBytes_ = 3 /* REG_BINARY */,
  wfNumber_ = 4 /* REG_DWORD */,
  wfLink_ = 6 /* REG_LINK */,
  wfTheLinkItself = 0x100 /* OBJ_OPENLINK */
};

static struct {
  int32_t (*openKey)(void **, uint32_t, const wfPlace *, uint32_t);
  int32_t (*createKey)(void **, uint32_t, const wfPlace *, uint32_t, const wfString *, uint32_t, uint32_t *);
  int32_t (*readValue)(void *, const wfString *, int, void *, uint32_t, uint32_t *);
  int32_t (*writeValue)(void *, const wfString *, uint32_t, uint32_t, const void *, uint32_t);
  int32_t (*closeKey)(void *);
  int32_t (*displayMode)(const wfString *, uint32_t, wfMode *, uint32_t);
  int32_t (*postMessage)(void *, uint32_t, uintptr_t, intptr_t);
  int32_t (*openLock)(void **, uint32_t, const wfPlace *, uint8_t);
  int32_t (*waitFor)(void *, uint8_t, const int64_t *);
  int32_t (*giveBack)(void *, int32_t *);
  void *(*thisThread)(void);
} wf;

typedef void (*wfSend)(id, SEL, BOOL);
typedef id (*wfGet)(id, SEL, uint64_t);
static wfSend wfRealSend;
static wfGet wfRealGet;
static Class wfController, wfWindow, wfView;

// Shared between the Mac main thread and the game's window threads.
static _Atomic int wfLook; // 1: a window thread should look at the displays
static _Atomic int wfBusy; // 1: a window thread is doing so
// 1: something is not as expected, or there is nothing to do here: leave everything alone
static _Atomic int wfOff;
static _Atomic int wfQuiet;    // 1: the displays have not changed for a moment
static _Atomic int wfRight;    // 1: Windows is told the full pixel size of every display
static _Atomic int wfRepairs;  // how often Wine was asked to read the displays again since the last change
static _Atomic int wfStuck;    // 1: Wine's list of displays is locked
static _Atomic int wfOwnMode;  // 1: Wine itself switched a display mode (exclusive full screen): that is wanted
static _Atomic int wfDoubt;    // 1: Windows is told the size in points: is Wine's Retina mode off?
static _Atomic int wfAgain;    // 1: the density was switched back: have Wine read the displays once more
static _Atomic(void *) wfTell; // a window of the game that should be told about the change
static BOOL wfGuarded;         // Wine's update cannot freeze the game any more (see wfCopyMode)
// main thread only: number of the present change; a new one ends the looks that belong to the last one
static int wfChange;
// main thread only: how often the density was switched back; a few times at most, in case it never helps
static int wfSwitched;

static id wfDriver(void) {
  return ((id (*)(id, SEL))objc_msgSend)((id)wfController, sel_registerName("sharedController"));
}

static void wfSendChanged(id driver, BOOL readAgain) {
  wfRealSend(driver, sel_registerName("sendDisplaysChanged:"), readAgain);
}

static BOOL wfAsk(id object, const char *question) {
  return ((BOOL (*)(id, SEL))objc_msgSend)(object, sel_registerName(question));
}

static void wfFollowUp(int step, int waits);

// The method, but only if it looks exactly as expected.
static Method wfMethod(Class c, const char *name, const char *types) {
  Method m = c ? class_getInstanceMethod(c, sel_registerName(name)) : NULL;
  const char *is = m ? method_getTypeEncoding(m) : NULL;
  return is && !strcmp(is, types) ? m : NULL;
}

// ---- the registry ---------------------------------------------------------------------------------------------------
#define WF_SYSTEM "\\Registry\\Machine\\System\\CurrentControlSet"

typedef struct {
  uint16_t t[256];
  wfString s;
} wfName;

static const wfString *wfWide(wfName *n, const char *ascii) {
  uint16_t i = 0;
  while (ascii[i] && i < 255) {
    n->t[i] = (uint8_t)ascii[i];
    i++;
  }
  n->t[i] = 0;
  n->s = (wfString){i * 2, i * 2 + 2, n->t};
  return &n->s;
}

static void *wfOpen(void *parent, const char *path, uint32_t flags) { // NULL if it does not exist
  wfName n;
  wfPlace p = {sizeof p, parent, wfWide(&n, path), flags, NULL, NULL};
  void *key = NULL;
  return wf.openKey(&key, 0x2000000 /* MAXIMUM_ALLOWED */, &p, 0) ? NULL : key;
}

static BOOL wfRead(void *key, const char *name, uint32_t type, wfValue *v) {
  wfName n;
  uint32_t got = 0;
  return !wf.readValue(key, wfWide(&n, name), 2 /* KeyValuePartialInformation */, v, sizeof *v, &got) &&
         v->type == type;
}

static BOOL wfReadPath(void *key, const char *name, uint32_t type, char path[256]) { // as plain text
  wfValue v;
  if (!wfRead(key, name, type, &v) || v.bytes / 2 > 255) return NO;
  uint32_t i = 0;
  for (; i < v.bytes / 2; i++) {
    uint16_t c;
    memcpy(&c, v.data + 2 * i, 2);
    path[i] = c < 128 ? (char)c : '?';
  }
  path[i] = 0;
  return YES;
}

static BOOL wfWrite(void *key, const char *name, uint32_t type, const void *data, uint32_t bytes) {
  wfName n;
  return !wf.writeValue(key, wfWide(&n, name), 0, type, data, bytes);
}

// ---- on a window thread of the game: Wine's notes about the displays ------------------------------------------------
// size in points, and what Windows is told
typedef struct {
  CGDirectDisplayID id;
  uint32_t w, h, toldW, toldH, bits;
} wfDisplay;

// The displays as Wine counts them (a mirror does not count), in Wine's order: the main display first. Returns how
// many.
static uint32_t wfDisplays(wfDisplay out[16]) {
  CGDirectDisplayID all[16];
  uint32_t count = 0, n = 0, first = 0;
  if (CGGetOnlineDisplayList(16, all, &count)) return 0;
  for (uint32_t i = 0; i < count; i++)
    if (CGDisplayMirrorsDisplay(all[i]) == kCGNullDirectDisplay) {
      if (CGDisplayIsMain(all[i])) first = n;
      out[n++] = (wfDisplay){.id = all[i]};
    }
  if (n) {
    wfDisplay t = out[0];
    out[0] = out[first];
    out[first] = t;
  }
  return n;
}

// Note 1: makes the stored first mode of every connected display equal to its present mode. Also fills in the sizes in
// points. Returns how many were out of date, or -1 if there is nothing to compare with (yet).
static int wfUpdateModes(wfDisplay *display, uint32_t count) {
  void *all = wfOpen(NULL, "\\Registry\\Machine\\Software\\Wine\\Mac Driver\\Initial Display Mode", 0);
  int stale = 0;
  if (!all) return -1; // Wine writes it itself when it first needs it
  for (uint32_t i = 0; i < count; i++) {
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display[i].id);
    if (!mode) continue;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CFStringRef pixels = CGDisplayModeCopyPixelEncoding(mode); // Wine compares this too
#pragma clang diagnostic pop
    double hz = CGDisplayModeGetRefreshRate(mode);
    uint32_t old[6] = {0}, now[6] = {(uint32_t)CGDisplayModeGetWidth(mode),
                                     (uint32_t)CGDisplayModeGetHeight(mode),
                                     (uint32_t)(hz * 100),
                                     CGDisplayModeGetIOFlags(mode),
                                     (uint32_t)CGDisplayModeGetPixelWidth(mode),
                                     (uint32_t)CGDisplayModeGetPixelHeight(mode)};
    static const char *const names[6] = {"Width",   "Height",     "RefreshRateTimes100",
                                         "IOFlags", "PixelWidth", "PixelHeight"};
    CGDisplayModeRelease(mode);
    CFIndex length = pixels ? CFStringGetLength(pixels) : 0;
    UniChar text[101] = {0};
    if (length > 0 && length <= 100) CFStringGetCharacters(pixels, CFRangeMake(0, length), text);
    if (pixels) CFRelease(pixels);
    if (length <= 0 || length > 100 || !now[0] || !now[1]) continue;
    display[i].w = now[0];
    display[i].h = now[1];

    char name[24];
    snprintf(name, sizeof name, "Display 0x%08x", CGDisplayUnitNumber(display[i].id));
    wfName n;
    wfPlace p = {sizeof p, all, wfWide(&n, name), 0, NULL, NULL};
    void *key = NULL;
    uint32_t made = 0;
    wfValue v;
    // opens it if it exists
    if (wf.createKey(&key, 0x2000000, &p, 0, NULL, 1 /* REG_OPTION_VOLATILE: gone when Wine ends */, &made)) continue;
    BOOL same = YES;
    for (int k = 0; k < 6; k++)
      if (wfRead(key, names[k], wfNumber_, &v) && v.bytes == 4) memcpy(&old[k], v.data, 4);
      else same = NO;
    // The same comparison as Wine's own (dlls/winemac.drv/display.c, display_mode_matches_descriptor).
    const uint32_t flags = kDisplayModeValidFlag | kDisplayModeSafeFlag | kDisplayModeStretchedFlag |
                           kDisplayModeInterlacedFlag | kDisplayModeTelevisionFlag;
    same = same && old[0] == now[0] && old[1] == now[1] && old[4] == now[4] && old[5] == now[5] &&
           !((old[3] ^ now[3]) & flags) && fabs((old[2] ? old[2] / 100.0 : 60) - (hz > 0 ? hz : 60)) <= 0.1 &&
           wfRead(key, "PixelEncoding", wfText_, &v) && v.bytes == (length + 1) * 2 && !memcmp(v.data, text, v.bytes);
    if (!same) {
      BOOL ok = wfWrite(key, "PixelEncoding", wfText_, text, (uint32_t)(length + 1) * 2);
      for (int k = 0; k < 6; k++) ok &= wfWrite(key, names[k], wfNumber_, &now[k], 4);
      note(
          "window: display %u had %ux%u points (%ux%u pixels, %.2f Hz) in Wine's notes, now %ux%u (%ux%u, %.2f Hz)%s\n",
          display[i].id, old[0], old[1], old[4], old[5], old[2] / 100.0, now[0], now[1], now[4], now[5], hz,
          ok ? "" : ", but writing it failed");
      if (ok) stale++;
      else atomic_store(&wfOff, 1);
    }
    wf.closeKey(key);
  }
  wf.closeKey(all);
  return stale;
}

// Where the numbered list is: ...\Video\{graphics chip}, below which 0000, 0001, ... are links to Sources\{display
// number}. Found once and kept: it stays the same while Wine runs, but Wine empties the place where it is written down
// during each update.
static const char *wfLinks(void) {
  static char links[256];
  if (links[0]) return links; // only used while wfBusy is held
  char path[256], video[256] = "";
  const char *start = WF_SYSTEM "\\Control\\Video\\{";
  void *map = wfOpen(NULL, "\\Registry\\Machine\\HARDWARE\\DEVICEMAP\\VIDEO", 0);
  if (!map) return NULL;
  for (uint32_t i = 0; i < 16; i++) {
    char name[24];
    snprintf(name, sizeof name, "\\Device\\Video%u", i);
    if (!wfReadPath(map, name, wfText_, path)) break;
    char *end = strrchr(path, '\\');
    if (!end || strncmp(path, start, strlen(start))) {
      video[0] = 0;
      break;
    }
    // more than one graphics chip: leave it alone
    *end = 0;
    if (i && strcmp(video, path)) {
      video[0] = 0;
      break;
    }
    strlcpy(video, path, sizeof video);
  }
  wf.closeKey(map);
  if (!video[0] || snprintf(path, sizeof path, WF_SYSTEM "\\Hardware Profiles\\Current%s",
                            video + strlen("\\Registry\\Machine")) > 230)
    return NULL;
  strlcpy(links, path, sizeof links);
  return links;
}

// Note 2: points the numbered links at the displays that are there now, but only if one of them would be missing
// otherwise. (Wine means to do this in dlls/win32u/sysparams.c, write_source_to_registry, but opens the display behind
// the link instead of the link.)
static int wfUpdateLinks(const wfDisplay *display, uint32_t count) {
  const char *links = wfLinks();
  char path[256];
  int changed = 0;
  void *link[16] = {0};
  uint32_t target[16];
  if (!links) return 0;
  for (uint32_t i = 0; i < count; i++) {
    // a link that does not exist yet will be made right by Wine
    char name[256];
    snprintf(name, sizeof name, "%s\\%04x", links, i);
    target[i] = display[i].id;
    if (!(link[i] = wfOpen(NULL, name, wfTheLinkItself))) continue;
    char *id = wfReadPath(link[i], "SymbolicLinkValue", wfLink_, path) ? strrchr(path, '\\') : NULL;
    if (id) target[i] = (uint32_t)strtoul(id + 1, NULL, 16);
    else {
      wf.closeKey(link[i]);
      link[i] = NULL;
    }
  }
  BOOL complete = YES;
  for (uint32_t i = 0; i < count; i++) {
    int seen = 0;
    for (uint32_t k = 0; k < count; k++) seen += target[k] == display[i].id;
    complete &= seen == 1;
  }
  for (uint32_t i = 0; i < count; i++)
    if (link[i]) {
      if (!complete && target[i] != display[i].id) {
        wfName n;
        char to[256];
        snprintf(to, sizeof to, "%s\\Sources\\%04x", links, display[i].id);
        wfWide(&n, to);
        BOOL ok = wfWrite(link[i], "SymbolicLinkValue", wfLink_, n.t, n.s.bytes);
        changed += ok;
        note("window: number %u in Wine's list of displays was display %u, now display %u%s\n", i, target[i],
             display[i].id, ok ? "" : ", but writing it failed");
      }
      wf.closeKey(link[i]);
    }
  return changed;
}

// Note 3: makes the stored normal mode of every display equal to its present one.
static void wfUpdateNormal(const wfDisplay *display, uint32_t count) {
  const char *links = wfLinks();
  if (!links) return;
  for (uint32_t i = 0; i < count; i++) {
    char path[256];
    snprintf(path, sizeof path, "%s\\Sources\\%04x", links, display[i].id);
    void *key = wfOpen(NULL, path, 0);
    if (!key) continue;

    // Wine stores a DEVMODEW from dmFields on
    enum { size = sizeof(wfMode) - offsetof(wfMode, fields) };

    wfValue now, old;
    wfMode was = {0}, is = {0};
    if (wfRead(key, "Current", wfBytes_, &now) && now.bytes == size && wfRead(key, "Registry", wfBytes_, &old) &&
        old.bytes == size && memcmp(old.data, now.data, size)) {
      memcpy(&was.fields, old.data, size);
      memcpy(&is.fields, now.data, size);
      BOOL ok = wfWrite(key, "Registry", wfBytes_, now.data, size);
      if (was.w != is.w || was.h != is.h || was.hz != is.hz || !ok)
        note("window: the normal mode of display %u was %ux%u, %u Hz, now %ux%u, %u Hz%s\n", display[i].id, was.w,
             was.h, was.hz, is.w, is.h, is.hz, ok ? "" : ", but writing it failed");
    }
    wf.closeKey(key);
  }
}

// What Windows is told: NULL if every display has twice its size in points, otherwise the first one that has not.
static const wfDisplay *wfToldWrong(wfDisplay *display, uint32_t count) {
  const wfDisplay *wrong = NULL;
  for (uint32_t i = 0; i < count; i++) {
    wfDisplay *d = &display[i];
    wfName n;
    char name[24];
    snprintf(name, sizeof name, "\\\\.\\DISPLAY%u", i + 1);
    wfMode m = {.size = sizeof m};
    if (wf.displayMode(wfWide(&n, name), (uint32_t)-1 /* ENUM_CURRENT_SETTINGS */, &m, 0)) {
      d->toldW = m.w;
      d->toldH = m.h;
      d->bits = m.bits;
    }
    if (!wrong && (!d->w || d->toldW != d->w * 2 || d->toldH != d->h * 2)) wrong = d;
  }
  return wrong;
}

// Is Wine's lock for its list of displays free? Looks only, never waits.
static BOOL wfListIsFree(void) {
  uint8_t *thread = wf.thisThread(), *process = thread ? *(uint8_t **)(thread + 0x60) /* TEB: PEB */ : NULL;
  if (!process) return NO;
  char name[80];
  snprintf(name, sizeof name, "\\Sessions\\%u\\BaseNamedObjects\\display_device_init",
           *(uint32_t *)(process + 0x2c0) /* PEB: SessionId */);
  wfName n;
  wfPlace p = {sizeof p, NULL, wfWide(&n, name), 0x80 /* OBJ_OPENIF */, NULL, NULL};
  void *lock = NULL;
  const int64_t now = 0;
  if (wf.openLock(&lock, 0x1f0001 /* MUTEX_ALL_ACCESS */, &p, 0) < 0 || !lock) return NO;
  int32_t got = wf.waitFor(lock, 0, &now);
  BOOL isFree = got == 0 || got == 0x80 /* STATUS_ABANDONED: its owner is gone, now it is ours */;
  if (isFree) wf.giveBack(lock, NULL);
  wf.closeKey(lock);
  return isFree;
}

// Runs on a window thread of the game while Wine collects its events: the same moment at which Wine itself deals with
// display changes.
static void wfCheck(void) {
  static int first = 1, waits, changed; // only used while wfBusy is held
  id driver = wfDriver();
  if (!driver || atomic_load(&wfOwnMode)) return;
  wfDisplay display[16];
  uint32_t count = wfDisplays(display);
  if (!count) return; // all displays are off for a moment
  int stale = wfUpdateModes(display, count);
  if (stale < 0) {
    if (first && ++waits < 200) atomic_store(&wfLook, 1);
    return;
  }
  stale += wfUpdateLinks(display, count);
  if (stale) changed = 1;
  // a change has just begun: Wine's own update follows, and we look at the result a little later
  if (!first && !atomic_load(&wfQuiet)) return;

  // From here on: the game has just been started, or the displays have been quiet for a moment.
  // m: the main display
  BOOL isFree = wfListIsFree();
  const wfDisplay *wrong = isFree ? wfToldWrong(display, count) : NULL, *m = display;
  BOOL right = isFree && !wrong;
  BOOL news = atomic_exchange(&wfStuck, !isFree) == isFree, again = news; // news starts a new round of looks
  if (news) note("window: Wine's list of displays is %s\n", isFree ? "free again" : "locked, trying again later");
  if (first) {
    // Nothing out of date and yet only the size in points: Wine's Retina mode is off and there is nothing to put right,
    // or the game was started again before the last one could put things right. The driver knows which of the two it
    // is; wfFollowUp asks it.
    if (wrong && !stale && m->toldW == m->w && m->toldH == m->h) atomic_store(&wfDoubt, 1);
    again = !right || stale;
    first = 0; // the displays changed after Wine was started
  }
  if (again)
    dispatch_async(dispatch_get_main_queue(), ^{
      wfChange++;
      wfFollowUp(0, 0);
    });
  if (!isFree || atomic_load(&wfDoubt)) return;
  if (right) {
    if (!atomic_exchange(&wfRight, 1))
      note("window: main display %ux%u points, Windows is told %ux%u\n", m->w, m->h, m->toldW, m->toldH);
    if (changed) {
      wfUpdateNormal(display, count);
      changed = 0;
    }
    if (atomic_exchange(&wfAgain, 0) && wfGuarded) wfSendChanged(driver, YES);
  } else {
    atomic_store(&wfRight, 0);
    int tries = atomic_fetch_add(&wfRepairs, 1);
    // Ask Wine to read the displays again, exactly as it does itself each time the game becomes the active app: the
    // first window thread that collects events does it, normally this one, right after we return.
    if (tries <= 3)
      note("window: display %u has %ux%u points, but Windows is told %ux%u: %s\n", wrong->id, wrong->w, wrong->h,
           wrong->toldW, wrong->toldH,
           !wfGuarded  ? "right again when the game becomes the active app"
           : tries < 3 ? "asking Wine to read the displays again"
                       : "giving up until the next change");
    if (wfGuarded && tries < 3) wfSendChanged(driver, YES);
  }
  void *window = atomic_exchange(&wfTell, NULL);
  // Windows sends WM_DISPLAYCHANGE to every window; Wine only to the desktop when macOS changed a display
  if (window && right) {
    wf.postMessage(window, 0x7e, m->bits, (intptr_t)(m->toldW | m->toldH << 16));
    note("window: told the game's window about the change (WM_DISPLAYCHANGE %ux%u)\n", m->toldW, m->toldH);
  }
}

static id wfGetEvent(id queue, SEL name, uint64_t mask) {
  // All bits set: the thread collects events of every kind. Other masks are waits inside other work.
  if (mask == ~0ULL && atomic_load_explicit(&wfLook, memory_order_relaxed) && !atomic_load(&wfOff) &&
      !atomic_exchange(&wfBusy, 1)) {
    if (atomic_exchange(&wfLook, 0)) @autoreleasepool {
        @try {
          wfCheck();
        } @catch (id e) {
          atomic_store(&wfOff, 1);
          note("window: unexpected problem, switched off\n");
        }
      }
    atomic_store(&wfBusy, 0);
  }
  return wfRealGet(queue, name, mask);
}

// ---- on the Mac main thread: notice a change, and look at the result a little later ---------------------------------
static NSWindow *wfGameWindow(void) { // the biggest visible one
  NSWindow *best = nil;
  double most = 0;
  for (NSWindow *w in NSApp.windows)
    if ([w isKindOfClass:wfWindow] && w.visible) {
      NSSize s = w.frame.size;
      if (s.width * s.height > most) {
        most = s.width * s.height;
        best = w;
      }
    }
  return best;
}

static BOOL wfCovers(NSWindow *w) {
  for (NSScreen *s in [NSScreen screens])
    if (NSContainsRect(w.frame, s.frame)) return YES;
  return NO;
}

// Puts every window back to where Windows believes it is: macOS calls the same method on each window when the displays
// change.
static void wfReplaceWindows(void) {
  if (wfMethod(wfWindow, "_displayChanged", "@16@0:8") &&
      [NSWindow instancesRespondToSelector:sel_registerName("_displayChanged")])
    for (NSWindow *w in NSApp.windows)
      if ([w isKindOfClass:wfWindow] && w.visible)
        ((id (*)(id, SEL))objc_msgSend)(w, sel_registerName("_displayChanged"));
}

// The driver has one switch per process: draw at double density or not. A new view that is never shown tells how it is
// set (2 or 1).
static double wfDensity(void) {
  NSView *v = [[wfView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)];
  double d = v.layer.contentsScale;
  [v release];
  return d;
}

static void wfFollowUp(int step, int waits) { // looks again 0.25, 1 and 3 seconds after the last change
  static const double after[3] = {0.25, 0.75, 2};
  int change = wfChange;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after[step] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    @autoreleasepool {
      @try {
        // the displays changed again: that change has its own follow-up
        if (change != wfChange || atomic_load(&wfOff)) return;
        if (atomic_exchange(&wfDoubt, 0) && wfDensity() == 1) {
          atomic_store(&wfOff, 1);
          note("window: Wine's Retina mode is off, nothing to do\n");
          return;
        }
        atomic_store(&wfQuiet, 1);
        // the game has not collected events yet (it is loading, for example)
        if (atomic_load(&wfLook) && waits < 100) {
          wfSendChanged(wfDriver(), NO);
          wfFollowUp(step, waits + 1);
          return;
        }
        id driver = wfDriver();
        atomic_store(&wfOwnMode, wfAsk(driver, "areDisplaysCaptured"));
        if (atomic_load(&wfOwnMode)) return;
        if (step > 0 && atomic_load(&wfRight)) {
          NSWindow *game = wfGameWindow();
          NSSize s = game ? game.frame.size : NSZeroSize;
          // the game was started while the notes were out of date, so this process draws at single density: switch it
          // back, as Wine does
          if (wfSwitched < 3 && wfDensity() == 1) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(driver, sel_registerName("setRetinaMode:"), YES);
            note("window: this process draws at double density again\n");
            wfReplaceWindows();
            // The places of the displays were read at single density, and the window has the wrong size if the game has
            // not noticed the change by itself: have the displays read once more and begin a new round of looks, which
            // also tells the game's window if that is still needed.
            wfSwitched++;
            atomic_store(&wfAgain, 1);
            atomic_store(&wfLook, 1);
            wfSendChanged(driver, NO);
            wfChange++;
            wfFollowUp(0, 0);
            return;
          } else if (game && wfCovers(game)) {
            note("window: the game's window covers its display (%gx%g points)\n", s.width, s.height);
            return;
          } else if (game && step == 1) {
            wfReplaceWindows();
            atomic_store(&wfTell, ((void *(*)(id, SEL))objc_msgSend)(game, sel_registerName("hwnd")));
          } else if (game)
            note(
                "window: the game's window has %gx%g points and does not cover a display (normal if the game runs in a window)\n",
                s.width, s.height);
        }
        atomic_store(&wfLook, 1);
        wfSendChanged(driver, NO); // wakes the window threads; they ignore the event itself
        if (step < 2) wfFollowUp(step + 1, 0);
        else if (atomic_load(&wfStuck) && waits < 100) wfFollowUp(2, waits + 1);
      } @catch (id e) { atomic_store(&wfOff, 1); }
    }
  });
}

// Wine's driver calls this when macOS reports changed displays (active = NO) and each time the game becomes the active
// app (active = YES).
static void wfDisplaysChanged(id driver, SEL name, BOOL active) {
  if (!atomic_load(&wfOff)) @try {
      atomic_store(&wfOwnMode, wfAsk(driver, "areDisplaysCaptured"));
      if (!active) {
        wfChange++;
        atomic_store(&wfQuiet, 0);
        atomic_store(&wfRepairs, 0);
        atomic_store(&wfRight, 0);
        wfFollowUp(0, 0);
      }
      // before the event goes out: the first window thread that hears about it brings the notes up to date
      atomic_store(&wfLook, 1);
      // Wine would now make the game wait for its locked list of displays, for good: only wake the window threads
      if (atomic_load(&wfStuck)) active = NO;
    } @catch (id e) { atomic_store(&wfOff, 1); }
  wfRealSend(driver, name, active);
}

// ---- the dangerous spot in Wine's update, closed for this process ---------------------------------------------------
// When a display disappears while Wine reads the displays, the driver (dlls/winemac.drv/display.c,
// display_get_current_mode) releases a mode that it did not get. That stops the update half way, with its locks held,
// and the game freezes for good. Here the driver gets the mode of another display instead. The result is only right
// again after the next reading, which macOS causes by reporting the missing display; to be sure we look, too.
static CGDisplayModeRef wfSpare;

static CGDisplayModeRef wfCopyMode(CGDirectDisplayID display) {
  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
  if (mode) return mode;
  note("window: display %u disappeared while Wine was reading the displays: kept Wine from freezing the game\n",
       display);
  dispatch_async(dispatch_get_main_queue(), ^{
    wfChange++;
    wfFollowUp(0, 0);
  });
  return CGDisplayModeRetain(wfSpare);
}

// Puts wfCopyMode into the driver's list of macOS functions. NO if that list does not look exactly as expected.
static BOOL wfGuard(void) {
  const struct mach_header_64 *driver = NULL;
  unsigned long bytes = 0;
  void **entry = NULL;
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *path = _dyld_get_image_name(i), *base = path ? strrchr(path, '/') : NULL;
    if (base && !strcmp(base + 1, "winemac.so")) driver = (const void *)_dyld_get_image_header(i);
  }
  void **list =
      driver && driver->magic == MH_MAGIC_64 ? (void **)getsectiondata(driver, "__DATA_CONST", "__got", &bytes) : NULL;
  for (unsigned long i = 0; list && i < bytes / sizeof *list; i++)
    if (list[i] == (void *)CGDisplayCopyDisplayMode) {
      if (entry) return NO;
      entry = list + i;
    }
  if (!entry || !(wfSpare = CGDisplayCopyDisplayMode(CGMainDisplayID()))) return NO;
  vm_address_t area = (vm_address_t)entry, page = trunc_page((vm_address_t)entry);
  vm_size_t size = 0;
  vm_region_basic_info_data_64_t now;
  mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object = 0;
  if (vm_region_64(mach_task_self(), &area, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&now, &n, &object) ||
      now.protection & VM_PROT_EXECUTE)
    return NO;
  if (vm_protect(mach_task_self(), page, vm_page_size, NO, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) return NO;
  atomic_store((_Atomic(void *) *)entry, (void *)wfCopyMode);
  vm_protect(mach_task_self(), page, vm_page_size, NO, now.protection); // as it was
  return YES;
}

// ---- start ----------------------------------------------------------------------------------------------------------
static void *wfLoaded(const char *file) { // a library that is already loaded
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const char *path = _dyld_get_image_name(i), *base = path ? strrchr(path, '/') : NULL;
    if (base && !strcmp(base + 1, file)) return dlopen(path, RTLD_LAZY | RTLD_NOLOAD);
  }
  return NULL;
}

static void window_fixStart(void) {
  if (!isGame() || !featureOn("window_fix")) return;
  wfController = objc_getClass("WineApplicationController");
  wfWindow = objc_getClass("WineWindow");
  wfView = objc_getClass("WineContentView");
  Class queue = objc_getClass("WineEventQueue");
  Method send = wfMethod(wfController, "sendDisplaysChanged:", "v20@0:8c16"),
         get = wfMethod(queue, "getEventMatchingMask:", "@24@0:8Q16");
  void *nt = wfLoaded("ntdll.so"), *user = wfLoaded("win32u.so");
  if (!send || !get || !nt || !user || ![wfView isSubclassOfClass:[NSView class]] ||
      ![wfWindow isSubclassOfClass:[NSWindow class]] || !wfMethod(wfController, "areDisplaysCaptured", "c16@0:8") ||
      !wfMethod(wfController, "setRetinaMode:", "v20@0:8c16") ||
      !wfMethod(object_getClass(wfController), "sharedController", "@16@0:8") ||
      !wfMethod(wfWindow, "hwnd", "^v16@0:8")) {
    note("window: Wine's Mac driver is different here, doing nothing\n");
    return;
  }
  *(void **)&wf.openKey = dlsym(nt, "NtOpenKeyEx");
  *(void **)&wf.createKey = dlsym(nt, "NtCreateKey");
  *(void **)&wf.closeKey = dlsym(nt, "NtClose");
  *(void **)&wf.readValue = dlsym(nt, "NtQueryValueKey");
  *(void **)&wf.writeValue = dlsym(nt, "NtSetValueKey");
  *(void **)&wf.displayMode = dlsym(user, "NtUserEnumDisplaySettings");
  *(void **)&wf.postMessage = dlsym(user, "NtUserPostMessage");
  *(void **)&wf.openLock = dlsym(nt, "NtCreateMutant");
  *(void **)&wf.waitFor = dlsym(nt, "NtWaitForSingleObject");
  *(void **)&wf.giveBack = dlsym(nt, "NtReleaseMutant");
  *(void **)&wf.thisThread = dlsym(nt, "NtCurrentTeb");
  if (!wf.openKey || !wf.createKey || !wf.closeKey || !wf.readValue || !wf.writeValue || !wf.displayMode ||
      !wf.postMessage || !wf.openLock || !wf.waitFor || !wf.giveBack || !wf.thisThread) {
    note("window: a function of Wine is missing, doing nothing\n");
    return;
  }
  // Do Wine's functions take their arguments the Mac way? NtClose answers 0 for the "this process" handle (-1) without
  // doing anything. If it looked at the fourth argument instead (the Windows way), it would find a handle that does not
  // exist and complain.
  if (((int32_t (*)(intptr_t, intptr_t, intptr_t, intptr_t))(void *)wf.closeKey)(-1, 0, 0, 0x7ffffff0)) {
    note("window: Wine's functions are called differently here, doing nothing\n");
    return;
  }
  Dl_info me;
  if (!dladdr((void *)window_fixStart, &me) || !dlopen(me.dli_fname, RTLD_LAZY | RTLD_NOLOAD | RTLD_NODELETE)) {
    note("window: cannot stay loaded, doing nothing\n");
    return;
  }
  wfRealSend = (wfSend)method_getImplementation(send);
  wfRealGet = (wfGet)method_getImplementation(get);
  if (!(wfGuarded = wfGuard()))
    note("window: Wine's display reading cannot be protected here, so it is never repeated on our own initiative\n");
  atomic_store(&wfLook, 1); // one look at the start: the displays may have changed since Wine was started
  method_setImplementation(send, (IMP)wfDisplaysChanged);
  method_setImplementation(get, (IMP)wfGetEvent);
  note("window: ready\n");
}
