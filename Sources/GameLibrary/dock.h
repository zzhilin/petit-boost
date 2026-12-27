// One icon in the Dock: while Petit Mac is open, the game shows none of its own. Petit Mac's icon stands for both.
//
// How it is without this: the game is a program of its own. Just before its first window appears, Wine's Mac driver
// makes it a normal app, with a menu bar and a second, square icon in the Dock.
// macOS has another kind of app, called "accessory". Its windows, the keyboard and the front work as usual, and in
// front it gets the same priority as any app (measured: role 1 for both kinds). It only has no icon, no menu bar and no
// place in Command-Tab. That is what the game becomes here. The background part of Petit Boost does the rest: a click
// on Petit Mac's icon leads back to the game, and quitting Petit Mac quits the game.
//
// The game must never be out of reach. So it gets an icon of its own after all
//  - when Petit Mac or our background part is not there: nobody could lead back to the game then,
//  - when it doesn't come to the front with its first window, or not when our background part asks for it, until it was
//    in front again,
//  - when macOS gives it a lower priority without an icon (never seen so far, but it would cost frames).
// An icon that appears changes nothing else. An icon that goes away while its app is in front takes the front away with
// it: macOS then brings the next app forward, on purpose. So the icon only ever goes away while another app is in
// front.
// If Petit Mac ends and the game goes on (Petit Mac crashed, or its icon was dragged out of the menu bar), the game is
// on its own from then on and keeps its icon.
//
// The front: Wine asks for it before its first window is there, and macOS refuses that to a normal app. The window then
// lands behind Petit Mac's and has to be clicked (so it was in all four starts that were looked at). An app without an
// icon may ask again as soon as its window is there, and gets it. This only happens while Petit Mac is still in front.
// Somebody who has gone to another app meanwhile is left in peace.
//
// Whenever the icon shows, it has the shape of a Mac icon.
//
// How: Wine's own method that makes the game a normal app is wrapped. It runs once, as always (it also sets up the
// menus and keeps the game from being slowed down by App Nap), only the one step "show an icon" is replaced. Later
// calls would do nothing in a normal app, so they do nothing here. Everything runs on the main thread, and nothing at
// all while the game is in front: no cost per frame. Our background part reads two of the lines in the log: "Petit
// Mac's icon stands for both" and "the game is on its own". The last one counts.

#import <AppKit/AppKit.h>
#import <notify.h>
#import <sys/resource.h>

#define DK_PETIT_MAC @"dev.petitmac.launcher"
// our background part sends this, with the game's process number, when the game should come to the front
#define DK_COME "com.user.petitboost.come."
#define DK_ROLE 6 // for getpriority: the role macOS gives a program, 1 = the app in front

static void (*dkWineShow)(id, SEL, BOOL);        // Wine's method: become a normal app
static BOOL (*dkSetKind)(id, SEL, NSInteger);    // AppKit's setActivationPolicy:
static void (*dkSetPicture)(id, SEL, NSImage *); // AppKit's setApplicationIconImage:
static BOOL dkInWine;                            // Wine's method runs right now, and the game may go without an icon
static BOOL dkShown;      // Wine's method has run, so there is a window or will be one in a moment
static BOOL dkHidden;     // the game has no icon, because of us
static BOOL dkMissed;     // the game should have come to the front and did not; until it was there, it needs its icon
static const char *dkOwn; // set: the game keeps an icon of its own until it ends, and this is why
static NSImage *dkIcon;   // the last picture Wine gave the game, with round corners
static int dkTurn;        // counts up when the game comes to the front: whatever was planned before is off then
static int dkNobody;      // so many looks in a row macOS named no app in front

static void dkSay(const char *format, ...) {
  static int lines;
  if (lines >= 200) return;
  lines++;
  char b[400];
  va_list a;
  va_start(a, format);
  vsnprintf(b, sizeof b, format, a);
  va_end(a);
  note("dock: %s\n", b);
}

static void dkLater(double seconds, void (^what)(void)) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), what);
}

static NSArray *dkPetitMac(void) {
  NSMutableArray *open = [NSMutableArray array];
  for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:DK_PETIT_MAC])
    if (!a.terminated) [open addObject:a];
  return open;
}

// Our background part holds a lock on its file "background" as long as it runs. This only asks whether somebody holds
// it, and never takes it.
static BOOL dkHelper(void) {
  char p[1000];
  snprintf(p, sizeof p, "%s/background", support);
  int f = open(p, O_RDONLY | O_CLOEXEC);
  if (f < 0) return NO;
  struct flock l = {.l_type = F_WRLCK, .l_whence = SEEK_SET};
  BOOL held = !fcntl(f, F_GETLK, &l) && l.l_type != F_UNLCK;
  close(f);
  return held;
}

// Why the game needs an icon of its own right now. NULL: it can do without.
static const char *dkWhy(void) {
  return dkOwn
             ?: dkMissed          ? "it did not come to the front"
            : !dkPetitMac().count ? "Petit Mac is not open"
            : !dkHelper()         ? "the background part of Petit Boost is not running"
                                  : NULL;
}

static pid_t dkFront(void) { return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier; }

static BOOL dkSet(NSInteger kind) {
  dkSetKind(NSApp, @selector(setActivationPolicy:), kind);
  return NSApp.activationPolicy == kind;
}

static void dkRefused(void) {
  dkOwn = "macOS does not let it go without one";
  dkSay("the game keeps its own icon: %s", dkOwn);
  dkSet(NSApplicationActivationPolicyRegular);
}

static void dkShow(const char *why) { // harmless at any time, also in front
  if (!dkHidden) return;
  dkHidden = !dkSet(NSApplicationActivationPolicyRegular);
  // a new place in the Dock starts without the picture
  if (dkIcon) dkSetPicture(NSApp, @selector(setApplicationIconImage:), dkIcon);
  dkSay("the game shows its own icon%s: %s", dkHidden ? " (macOS refused)" : "", why);
}

static void dkHide(void) { // only while another app is in front
  if (dkHidden || NSApp.active || dkFront() == getpid()) return;
  dkHidden = dkSet(NSApplicationActivationPolicyAccessory);
  if (dkHidden) dkSay("the game's own icon is gone again");
  else dkRefused();
}

// Looks after the game while it is not in front: may its icon go, or does it need one? A reason to show it has to hold
// for two seconds, because our background part is away for a moment while it is being updated.
static void dkWatch(double seconds, BOOL before) {
  int mine = ++dkTurn;
  dkLater(seconds, ^{
    if (mine != dkTurn || NSApp.active) return;
    const char *why = dkWhy();
    if (!why) dkHide();
    else if (before) dkShow(why);
    dkWatch(why && !before ? 2 : 5, why != NULL);
  });
}

// Brings the game to the front. "over": our background part asks for it while this program is in front. 0: the first
// window, which may only come in front of Petit Mac. If somebody goes to another app in the meantime, that one stays in
// front.
static void dkCome(int step, pid_t over, double seconds) {
  static const double pause[] = {.3, .6, 1, 1};
  int mine = ++dkTurn;
  dkLater(seconds, ^{
    if (mine != dkTurn || NSApp.active) return;
    NSRunningApplication *a = NSWorkspace.sharedWorkspace.frontmostApplication;
    pid_t p = a.processIdentifier;
    dkNobody = a ? 0 : dkNobody + 1;
    if (dkNobody == 1) dkSay("macOS names no app in front, so the game waits");
    // some milliseconds are usual. If it ever lasts, the game must not be out of reach
    if (dkNobody >= 10) {
      dkMissed = YES;
      dkShow(dkWhy());
    }
    if (!a || (p != getpid() && p != over && ![a.bundleIdentifier isEqual:DK_PETIT_MAC])) {
      // the lock screen, a question from macOS, or macOS can't say who is in front: look again. After three seconds
      // without a name the wish is too old to go over the app you work in
      if (!a || (!over && a.activationPolicy != NSApplicationActivationPolicyRegular)) {
        dkCome(step, dkNobody < 3 ? over : 0, 1);
        return;
      }
      dkSay("another app is in front, so the game waits behind it");
      dkWatch(2, NO);
      return;
    }
    if (step == 4) {
      dkMissed = YES;
      dkShow(dkWhy());
    }
#pragma clang diagnostic push
// the newer -activate is refused until the game was in front once
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (NSApp.hidden) [NSApp unhideWithoutActivation];
    [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
    if (step < 4) dkCome(step + 1, over, pause[step]);
    else dkWatch(5, YES);
  });
}

// Three seconds after the game came to the front: does macOS treat it like any app in front?
static void dkPriority(void) {
  static BOOL waiting;
  if (waiting) return;
  waiting = YES;
  dkLater(3, ^{
    static int last = -100;
    waiting = NO;
    if (!NSApp.active) return;
    errno = 0;
    int role = getpriority(DK_ROLE, 0);
    if (errno) role = -1;
    if (role != last)
      dkSay("in front %s an icon of its own, priority role %d (1 is usual for the app in front)",
            dkHidden ? "without" : "with", role);
    last = role;
    // and look how it is with an icon
    if (dkHidden && role > 1) {
      dkOwn = "without one macOS gives it a lower priority";
      dkShow(dkOwn);
      dkPriority();
    }
  });
}

// Petit Mac's icon stands for the game as long as this Petit Mac runs. If it ends and the game is still there three
// seconds later, nobody wanted that to end.
static void dkFollow(void) {
  NSArray *open = dkPetitMac();
  if (!open.count) {
    dkOwn = "Petit Mac is not open";
    dkSay("the game is on its own: %s", dkOwn);
    return;
  }
  dkSay("Petit Mac's icon stands for both");
  for (NSRunningApplication *a in open) {
    pid_t p = a.processIdentifier;
    dispatch_source_t s =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, p, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    if (!s) continue;
    dispatch_source_set_event_handler(s, ^{
      dispatch_source_cancel(s);
      // a second copy of it is still open
      for (NSRunningApplication *b in dkPetitMac())
        if (b.processIdentifier != p && [open containsObject:b]) return;
      dkLater(3, ^{
        dkOwn = "Petit Mac has ended";
        dkSay("the game is on its own: %s", dkOwn);
        dkShow(dkOwn);
      });
    });
    dispatch_resume(s);
  }
}

// Wine wants the game to be a normal app, before it shows a window. It asks every time and expects that nothing happens
// after the first.
static void dkTransform(id c, SEL s, BOOL activate) {
  if (dkHidden) return;
  if (dkShown || NSApp.activationPolicy == NSApplicationActivationPolicyRegular) {
    dkWineShow(c, s, activate);
    return;
  }
  dkShown = YES;
  dkFollow();
  const char *why = dkWhy();
  // its window lands behind Petit Mac's, so the icon stays until the game was in front
  if (why) {
    dkMissed = !NSApp.active;
    dkSay("the game shows its own icon: %s", why);
    dkWineShow(c, s, activate);
    dkWatch(5, YES);
    return;
  }
  dkInWine = YES;
  dkWineShow(c, s, activate);
  dkInWine = NO;
  dkHidden = NSApp.activationPolicy == NSApplicationActivationPolicyAccessory;
  if (dkHidden) dkSay("the game has no icon of its own");
  else dkRefused();
  dkCome(0, 0, .1);
}

static BOOL dkKind(id app, SEL s, NSInteger kind) {
  return dkSetKind(
      app, s, dkInWine && kind == NSApplicationActivationPolicyRegular ? NSApplicationActivationPolicyAccessory : kind);
}

// Apple's grid for icons: on a canvas of 1024 a tile of 824, with corners of 186. Here everything is half as big, which
// is still more than the Dock shows. The picture fills the tile.
static NSImage *dkRound(NSImage *picture) {
  const int n = 512;
  NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                pixelsWide:n
                                                                pixelsHigh:n
                                                             bitsPerSample:8
                                                           samplesPerPixel:4
                                                                  hasAlpha:YES
                                                                  isPlanar:NO
                                                            colorSpaceName:NSDeviceRGBColorSpace
                                                               bytesPerRow:0
                                                              bitsPerPixel:0];
  NSGraphicsContext *c = b ? [NSGraphicsContext graphicsContextWithBitmapImageRep:b] : nil;
  if (!c) {
    [b release];
    return nil;
  }
  NSRect tile = NSMakeRect(50, 50, 412, 412);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = c;
  c.imageInterpolation = NSImageInterpolationHigh;
  [[NSBezierPath bezierPathWithRoundedRect:tile xRadius:93 yRadius:93] addClip];
  [picture drawInRect:tile
             fromRect:NSZeroRect
            operation:NSCompositingOperationSourceOver
             fraction:1
       respectFlipped:NO
                hints:nil];
  [c flushGraphics];
  [NSGraphicsContext restoreGraphicsState];
  NSImage *round = [[[NSImage alloc] initWithSize:NSMakeSize(n, n)] autorelease];
  [round addRepresentation:b];
  [b release];
  return round;
}

static void dkPicture(id app, SEL s, NSImage *picture) {
  NSImage *round = picture.valid ? dkRound(picture) : nil;
  [dkIcon release];
  dkIcon = [round retain];
  dkSetPicture(app, s, round); // nil is the usual icon
}

// puts a method of Wine's app class in front of AppKit's
static BOOL dkAdd(Class k, SEL s, const char *type, IMP mine, void *old) {
  Method m = class_getInstanceMethod(k, s);
  if (!m || strcmp(method_getTypeEncoding(m) ?: "", type)) return NO;
  *(IMP *)old = method_getImplementation(m);
  return class_addMethod(k, s, mine, type);
}

// Runs on the main thread. Answers NO only while Wine's Mac driver is not loaded yet.
static BOOL dkInstall(void) {
  Class k = objc_getClass("WineApplicationController"), a = objc_getClass("WineApplication");
  if (!k || !a) return NO;
  [k class]; // lets Wine set its class up now
  Method show = class_getInstanceMethod(k, sel_registerName("transformProcessToForeground:"));
  if (!show || strcmp(method_getTypeEncoding(show) ?: "", "v20@0:8c16") || ![a isSubclassOfClass:NSApplication.class] ||
      (NSApp && ![NSApp isKindOfClass:a]) ||
      !dkAdd(a, @selector(setActivationPolicy:), "c24@0:8q16", (IMP)dkKind, &dkSetKind) ||
      !dkAdd(a, @selector(setApplicationIconImage:), "v24@0:8@16", (IMP)dkPicture, &dkSetPicture)) {
    // a method that was added already only passes on
    dkSay("this version of Wine or macOS is different, doing nothing");
    return YES;
  }
  NSNotificationCenter *n = NSNotificationCenter.defaultCenter;
  [n addObserverForName:NSApplicationDidBecomeActiveNotification
                 object:nil
                  queue:nil
             usingBlock:^(NSNotification *x) {
               dkTurn++;
               dkMissed = NO;
               dkNobody = 0;
               if (dkShown) dkPriority();
             }];
  [n addObserverForName:NSApplicationDidResignActiveNotification
                 object:nil
                  queue:nil
             usingBlock:^(NSNotification *x) {
               if (dkShown) dkWatch(.5, NO);
             }];
  char name[100];
  int token;
  snprintf(name, sizeof name, DK_COME "%d", getpid());
  notify_register_dispatch(name, &token, dispatch_get_main_queue(), ^(int t) {
    if (dkShown && !NSApp.active) dkCome(0, dkFront(), 0);
  });
  dkWineShow = (void *)method_getImplementation(show);
  method_setImplementation(show, (IMP)dkTransform);
  dkSay("ready");
  // too late, the icon is there: it goes when the game was in front and another app is now
  if (NSApp && NSApp.activationPolicy == NSApplicationActivationPolicyRegular) {
    dkSay("the game has its own icon already");
    dkShown = YES;
    dkMissed = !NSApp.active;
    dkFollow();
    dkWatch(2, NO);
  }
  return YES;
}

// Wine loads its Mac driver with the first window, which can be a little later than the graphics layer.
static void dkTry(int left) {
  dkLater(left == 1200 ? 0 : .25, ^{
    if (!dkInstall() && left > 0) dkTry(left - 1);
  });
}

static void dockStart(void) {
  if (isGame() && featureOn("dock")) dkTry(1200);
}
