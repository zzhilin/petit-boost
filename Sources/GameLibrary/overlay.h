// The FPS overlay, which is a part of macOS: the frame rate and how busy the graphics chip is, drawn over the game.
// Petit Mac asks for it with the variable MTL_HUD_ENABLED when it starts the game. The switch in our panel can't change
// what Petit Mac does. It leaves a file "fps-overlay" instead with two digits, "1 0" or "0 1": what you want, and what
// Petit Mac's own switch said at that time. It counts only while Petit Mac still says the same (see Overlay in
// Sources/App/PetitMac.swift).
//
// macOS looks at the variable only once, the first time a program uses the graphics chip. In the game Wine's window
// does that, before this library is loaded. So we load Apple's part for the overlay ourselves if it is wanted and not
// there, and tell every picture of the game whether to show it, also while you play. The rest of the time this does
// nothing at all: macOS tells us when something in our folder has changed.
static BOOL overlayTheirs, overlayNow;
static dispatch_semaphore_t overlayReady; // Apple's part is in place
static void (*overlayRealDevice)(CAMetalLayer *, SEL, id);

static BOOL overlayWanted(void) {
  char b[8];
  if (!readText("fps-overlay", b, sizeof b)) return overlayTheirs;
  return !strcmp(b, "1 0") && !overlayTheirs ? YES : !strcmp(b, "0 1") && overlayTheirs ? NO : overlayTheirs;
}

static void overlayTell(CAMetalLayer *picture) {
  picture.developerHUDProperties = @{@"mode" : overlayNow ? @"default" : @"disabled"};
}

// a new picture
static void overlayDeviceHook(CAMetalLayer *picture, SEL s, id device) {
  if (!overlayNow) overlayTell(picture);
  overlayRealDevice(picture, s, device);
}

static int overlaySet(NSView *view) { // the game's picture and everything in it. Main thread
  int n = 0;
  if (!view) return 0;
  if ([view.layer isKindOfClass:[CAMetalLayer class]]) {
    overlayTell((CAMetalLayer *)view.layer);
    n++;
  }
  for (NSView *v in view.subviews) n += overlaySet(v);
  return n;
}

static void overlayLoad(void) { // what the variable does in time, for this program and for those it starts
  if (!overlayNow) {
    unsetenv("MTL_HUD_ENABLED");
    return;
  }
  setenv("MTL_HUD_ENABLED", "1", 1);
  if (overlayReady) return;
  if (!dlopen("/usr/lib/libMTLHud.dylib", RTLD_LAZY)) {
    note("fps overlay: %s\n", dlerror());
    return;
  }
  // it puts itself in place on the main thread, a moment later
  overlayReady = dispatch_semaphore_create(0);
  dispatch_async(dispatch_get_main_queue(), ^{ dispatch_semaphore_signal(overlayReady); });
}

// smoother motion runs without Apple's part. Loaded now, that would sit between DXMT and smooth.h, which then stops. So
// it comes with the next start
static BOOL overlayLater;

static void overlayWait(void) { // before our hooks go in
  if (overlayReady && !pthread_main_np())
    dispatch_semaphore_wait(overlayReady, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
  overlayLater = smoothOn && !overlayNow && !dlopen("/usr/lib/libMTLHud.dylib", RTLD_LAZY | RTLD_NOLOAD);
  if (overlayLater) note("fps overlay: comes only with the next start, now it would stop smoother motion\n");
}

static void overlayChanged(void) {
  @autoreleasepool { // main thread
    BOOL on = overlayWanted();
    if (on == overlayNow) return;
    overlayNow = on;
    if (on && overlayLater) {
      note("fps overlay: on with the next start\n");
      return;
    }
    overlayLoad();
    int n = 0;
    for (NSWindow *w in NSApp.windows) n += overlaySet(w.contentView);
    note("fps overlay: %s now, %d pictures\n", on ? "on" : "off", n);
  }
}

static void overlayStart(void) { // while the library is loaded
  const char *v = getenv("MTL_HUD_ENABLED");
  overlayTheirs = v && !strcmp(v, "1");
  overlayNow = overlayWanted();
  if (overlayNow != overlayTheirs) overlayLoad();
  Method m = class_getInstanceMethod([CAMetalLayer class], @selector(setDevice:));
  overlayRealDevice = (void *)method_getImplementation(m);
  method_setImplementation(m, (IMP)overlayDeviceHook);
  note("fps overlay: %s%s\n", overlayNow ? "on" : "off",
       overlayNow != overlayTheirs ? ", by the switch in the panel" : "");
  int f = open(support, O_EVTONLY | O_CLOEXEC);
  if (f < 0) return;
  static dispatch_source_t folder;
  folder = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, f, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
  dispatch_source_set_event_handler(folder, ^{ overlayChanged(); });
  dispatch_source_set_cancel_handler(folder, ^{ close(f); });
  dispatch_resume(folder);
}
