// Pointer fix: the visible pointer can leave the game.
//
// What goes wrong without it: whenever the game shows the pointer (menus, or while Alt is held) it asks Windows to keep
// it inside a rectangle as large as its window (ClipCursor; the game does the same on Windows). Wine's Mac driver then
// makes macOS hold the pointer inside the window, and also stops that window from being moved or resized. So the
// pointer cannot reach the other display, or anything outside a game window that is smaller than the screen.
//
// For the camera the game asks for an empty rectangle: the pointer is hidden and pinned, only its movement counts.
// That request goes to Wine untouched.
//
// What this changes, only for the large rectangle:
//  - The window fills a display and there is another display: the edge stays closed, but a push against it opens it,
//    after about a quarter of a second. No jump: the pointer simply moves on.
//    The edge closes again when the pointer is back over the game.
//  - Anything else (the window is smaller than the display): Wine is told there is no rectangle. The pointer is free at
//    once, and Wine also lets the window be moved and resized again.
//  - While the pointer is out, the game may not pull it back. If it wants the camera meanwhile (Alt was released), the
//    camera starts when the pointer is over the game again. Clicking something else ends all of this, as usual.
//  - A drag that began in the game stays in the game, as before.
// The game keeps the keyboard until something else is clicked. It never sees positions outside its rectangle through
// mouse messages, because Wine's server limits those separately. With only one display Wine never holds the pointer in
// full screen.
//
// How: five methods of Wine's WineApplicationController are wrapped. They only run on the main thread, the old code is
// always kept and called, and nothing is installed unless every method and field looks exactly as in the version this
// was made for. Switches: "pointer" turns everything off, "pointer-edge" removes the push, so that the pointer leaves
// without resistance.

#import <AppKit/AppKit.h> // declarations only, nothing to link
#import <math.h>
#import <objc/runtime.h>

#define PF_PUSH 150.0 // points of travel against the edge
#define PF_PAUSE 0.3  // a longer pause than this ends the push
// seconds after touching the edge that can still be the end of a flick: they count for half a push at most
#define PF_FIRST 0.15
#define PF_CAMERA 32.0 // a rectangle narrower or lower than this (points) is a camera lock, not a window
#define PF_INSIDE 8.0  // once opened, the edge closes again when the pointer is this far inside the game

@protocol PfWine // the parts of Wine's controller that are called from here
- (BOOL)clippingCursor;
- (NSWindow *)frontWineWindow;
@end

static BOOL (*pfRealStart)(id, SEL, CGRect), (*pfRealStop)(id, SEL), (*pfRealPlace)(id, SEL, CGPoint);
static void (*pfRealMove)(id, SEL, NSEvent *), (*pfRealCursor)(id, SEL, BOOL);
static CGPoint (*pfEventPoint)(void *); // CGEventGetLocation
static Ivar pfOverIvar;                 // Wine's note of which of its windows the pointer is over
// Wine's notes that the game wants the pointer hidden, and which buttons went down in the game
static ptrdiff_t pfHiddenAt, pfDownAt;
static Class pfWineWindow;

static enum { pfNothing, pfLarge, pfCamera } pfAsk; // what the game asks for right now

// the rectangle it asked for; everything here is in points from the top left
static CGRect pfRect;
static BOOL pfWaiting;    // that is a camera lock which waits for the pointer to come back
static BOOL pfLetOut;     // the user may have taken the pointer out of the game
static BOOL pfCameraSeen; // a camera lock was asked for since the pointer was last visible
static BOOL pfRemade;     // the last request let go of the pointer and took hold of it again
// push wanted; window fills a display that has a neighbour; look again
static BOOL pfResist, pfFills, pfStale = YES;
static __unsafe_unretained NSWindow *pfGame; // the game's window, only compared, never used
static CGRect pfWindow, pfScreen[16];        // where it is, and the displays
// the part of it on the display it fills (it can be larger for a moment)
static CGRect pfArea;
static int pfScreens;

static struct {
  int side;
  double since, last, travel;
} pfPush;

static BOOL pfIn(CGRect r, CGPoint p, double margin) {
  return p.x >= r.origin.x + margin && p.x < r.origin.x + r.size.width - margin && p.y >= r.origin.y + margin &&
         p.y < r.origin.y + r.size.height - margin;
}

static BOOL pfCovers(CGRect a, CGRect b) { // allows for two points of rounding
  return a.origin.x <= b.origin.x + 2 && a.origin.y <= b.origin.y + 2 &&
         a.origin.x + a.size.width >= b.origin.x + b.size.width - 2 &&
         a.origin.y + a.size.height >= b.origin.y + b.size.height - 2;
}

static BOOL pfSame(CGRect a, CGRect b) {
  return a.origin.x == b.origin.x && a.origin.y == b.origin.y && a.size.width == b.size.width &&
         a.size.height == b.size.height;
}

static CGRect pfFlip(NSRect r, double top) {
  return CGRectMake(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height);
}

static NSArray *pfAllScreens(void) { return [objc_getClass("NSScreen") screens]; }

static double pfTop(NSArray *all) { return all.count ? NSMaxY([(NSScreen *)all[0] frame]) : 0; }

static CGPoint pfPointer(void) {
  NSPoint p = [objc_getClass("NSEvent") mouseLocation];
  return CGPointMake(p.x, pfTop(pfAllScreens()) - p.y);
}

static NSApplication *pfApp(void) { return [objc_getClass("NSApplication") sharedApplication]; }

static BOOL pfInFront(void) { return [pfApp() isActive]; }

// Where are the displays and the game's window? Only looked up again when something changed.
static void pfLook(void) {
  pfStale = NO;
  pfFills = NO;
  pfScreens = 0;
  pfWindow = CGRectMake(0, 0, 0, 0);
  pfGame = nil;
  NSArray *all = pfAllScreens();
  double top = pfTop(all), most = 0;
  for (NSScreen *s in all)
    if (pfScreens < 16) pfScreen[pfScreens++] = pfFlip(s.frame, top);
  for (NSWindow *w in [pfApp() windows]) { // the game's window is the biggest one on screen; title bars do not count
    if (![w isKindOfClass:pfWineWindow] || !w.visible || w.miniaturized) continue;
    CGRect r = pfFlip([w contentRectForFrameRect:w.frame], top);
    double size = r.size.width * r.size.height;
    if (size > most) {
      most = size;
      pfWindow = r;
      pfGame = w;
    }
  }
  pfArea = pfWindow;
  for (int i = 0; i < pfScreens; i++)
    if (pfCovers(pfWindow, pfScreen[i]) && pfCovers(pfRect, pfScreen[i])) {
      pfFills = YES;
      pfArea = pfScreen[i];
    }
}

// In exclusive full screen Wine widens the camera's empty rectangle to the whole window, so a large rectangle can also
// be a camera lock. Then the window fills a display, the pointer is hidden and no small rectangle came along with that.
// Such a lock is left exactly as it is. In a smaller window a hidden pointer alone means nothing (the game may simply
// not have shown one yet).
// the game does not want the pointer to be seen
static BOOL pfHidden(id c) { return *(BOOL *)((char *)c + pfHiddenAt); }

static BOOL pfLargeIsCamera(id c) {
  if (!pfHidden(c)) pfCameraSeen = NO;
  return pfFills && pfHidden(c) && !pfCameraSeen;
}

static BOOL pfClosed(id c) { return pfLargeIsCamera(c) || (pfFills && pfResist); }

// Wine ties the rectangle to its front-most window. With a small window of the game's own on top the pointer would get
// stuck in that one.
static BOOL pfRightWindow(id<PfWine> c) { return pfLargeIsCamera(c) || [c frontWineWindow] == pfGame; }

static BOOL pfInBoth(CGPoint p) { return pfIn(pfRect, p, 1) && pfIn(pfWindow, p, 0); }

// a button went down in the game and is not up yet
static BOOL pfDragging(id c) { return *(NSUInteger *)((char *)c + pfDownAt) != 0; }

// Is this place over the game's own window, with no other app's window in front of it?
static BOOL pfOver(CGPoint p) {
  if (pfStale) pfLook();
  if (!pfIn(pfWindow, p, 0)) return NO;
  NSInteger n = [objc_getClass("NSWindow") windowNumberAtPoint:NSMakePoint(p.x, pfTop(pfAllScreens()) - p.y)
                                   belowWindowWithWindowNumber:0];
  return [pfApp() windowWithWindowNumber:n] != nil;
}

static BOOL pfOutside(void) {
  if (pfStale) pfLook();
  return pfWindow.size.width > 0 && !pfIn(pfWindow, pfPointer(), 0);
}

// Did the user take the pointer out of the game, and is it still out while the game has the keyboard?
static BOOL pfAway(void) { return pfLetOut && pfInFront() && pfOutside(); }

// A deliberate push against an edge with another display on that side. A flick that ends at the edge, resting there,
// sliding along it or two separate flicks do not count.
static BOOL pfPushed(CGPoint p, double dx, double dy, double now) {
  int home = -1, side = pfPush.side;
  for (int i = 0; i < pfScreens; i++)
    if (pfIn(pfScreen[i], p, 0)) home = i;
  if (home < 0) {
    pfPush.side = 0;
    return NO;
  }
  double l = pfScreen[home].origin.x, t = pfScreen[home].origin.y, r = l + pfScreen[home].size.width,
         b = t + pfScreen[home].size.height;
  BOOL at[5] = {NO, p.x >= r - 2, p.x <= l + 1, p.y >= b - 2, p.y <= t + 1}, next[5] = {NO};
  double out[5] = {0, dx, -dx, dy, -dy};
  for (int i = 0; i < pfScreens; i++) {
    CGRect s = pfScreen[i];
    next[1] |= s.origin.x >= r - 1;
    next[2] |= s.origin.x + s.size.width <= l + 1;
    next[3] |= s.origin.y >= b - 1;
    next[4] |= s.origin.y + s.size.height <= t + 1;
  }
  if (!side || !at[side] || now - pfPush.last > PF_PAUSE) { // a new push?
    for (side = 1; side < 5 && !(at[side] && next[side] && out[side] > 0); side++) {}
    pfPush.side = side < 5 ? side : 0;
    if (!pfPush.side) return NO;
    pfPush.since = pfPush.last = now;
    pfPush.travel = 0;
  }
  double go = out[side], along = fabs(side < 3 ? dy : dx);
  if (go < 0) pfPush.travel = fmax(0, pfPush.travel + go);
  if (go <= 0 || along > 2 * go) return NO;
  pfPush.last = now;
  pfPush.travel += go;
  if (now - pfPush.since < PF_FIRST) pfPush.travel = fmin(pfPush.travel, PF_PUSH / 2);
  if (pfPush.travel < PF_PUSH) return NO;
  pfPush.side = 0;
  return YES;
}

static void pfSay(const char *what) {
  static int lines;
  if (lines < 300) {
    lines++;
    note("pointer: %s\n", what);
  }
}

// Wine locks the window while it holds the pointer. After each change of that macOS shows its normal arrow until the
// mouse moves, even during camera control. This puts the pointer the game chose (or none) back a moment later.
static void pfShapeAgain(id c) {
  for (int i = 1; i <= 2; i++)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * i * 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      if (!pfWaiting && pfInFront() && pfOver(pfPointer())) pfRealCursor(c, @selector(updateCursor:), YES);
    });
}

// The game (through Wine) wants the pointer inside r.
static BOOL pfAsked(id c, SEL s, CGRect r) {
  BOOL small = r.size.width < PF_CAMERA || r.size.height < PF_CAMERA, waited = pfWaiting, held = [c clippingCursor];
  BOOL same = pfAsk == pfLarge && !pfStale && pfSame(r, pfRect);
  if (small) pfCameraSeen = YES;
  // it was made for the old window, so make it again
  else if (pfStale && held) {
    pfRealStop(c, @selector(stopClippingCursor));
    pfRemade = YES;
  }
  pfAsk = small ? pfCamera : pfLarge;
  pfRect = r;
  pfWaiting = NO;
  if (!small && !same) pfLook();
  if (small || pfLargeIsCamera(c)) {
    // with a button held that went down in the game, the hand is still in the game
    pfPush.side = 0;
    pfWaiting = pfAway() && !pfDragging(c);
    if (!pfWaiting && (small || pfInFront())) {
      pfLetOut = NO;
      return pfRealStart(c, s, r);
    }
    if (pfWaiting && !waited) pfSay("the camera waits until the pointer is back over the game");
    pfRealStop(c, @selector(stopClippingCursor));
    return YES;
  }
  if (pfWindow.size.width <= 0) return pfRealStart(c, s, r); // no window to judge by
  // What is held already stays held while the edge is closed or a drag is going on (Wine itself sees when nothing
  // changed). Otherwise the edge only closes around a pointer that is inside: nobody gets pulled in from another
  // display.
  BOOL closed = pfClosed(c) && pfInFront(), drag = held && pfDragging(c),
       hold = same && held
                  ? closed || drag
                  : pfRightWindow(c) && (drag || (closed && pfIn(pfArea, pfPointer(), pfLetOut ? PF_INSIDE : 0)));
  if (hold) {
    pfLetOut = NO;
    return pfRealStart(c, s, r);
  }
  pfRealStop(c, @selector(stopClippingCursor));
  if (!pfLetOut) pfLetOut = pfInFront() && (pfDragging(c) || !pfOutside()); // free from here on
  return YES;
}

static BOOL pfStart(id c, SEL s, CGRect r) {
  if (![NSThread isMainThread]) return pfRealStart(c, s, r);
  pfRemade = NO;
  BOOL held = [c clippingCursor], answer = pfAsked(c, s, r);
  if (pfRemade || [c clippingCursor] != held) pfShapeAgain(c);
  return answer;
}

// The game (through Wine) lets go of the pointer. A push that is under way goes on, in case the game asks again right
// away.
static BOOL pfStop(id c, SEL s) {
  if ([NSThread isMainThread]) {
    pfAsk = pfNothing;
    pfWaiting = NO;
  }
  return pfRealStop(c, s);
}

// The game wants to put the pointer somewhere (Wine does the same when it starts to hold it). It may not fetch the
// pointer from outside while the user has it there, nor while another app is in front.
static BOOL pfPlace(id c, SEL s, CGPoint p) {
  if ([NSThread isMainThread] && (pfAway() || (!pfInFront() && pfOutside()))) return YES;
  return pfRealPlace(c, s, p);
}

// Wine shows, hides or changes the pointer. While it is out, the game's wishes wait until it is back over the game.
static void pfCursor(id c, SEL s, BOOL force) {
  if (pfCameraSeen && !pfHidden(c)) pfCameraSeen = NO;
  if (pfLetOut && [NSThread isMainThread] && pfAway()) {
    if (object_getIvar(c, pfOverIvar)) return;
    force = NO;
  }
  pfRealCursor(c, s, force);
}

// Every mouse movement the game's process gets. With the camera locked this costs three comparisons.
static void pfMove(id c, SEL s, NSEvent *e) {
  if ((pfAsk != pfLarge && !pfWaiting && !pfLetOut) || ![NSThread isMainThread]) {
    pfRealMove(c, s, e);
    return;
  }
  BOOL held = !pfWaiting && [c clippingCursor], moved = e.type == NSEventTypeMouseMoved; // moved: no button is held
  // it was made for the old window
  if (pfStale) {
    pfLook();
    if (held) {
      pfRealStop(c, @selector(stopClippingCursor));
      held = NO;
    }
  }
  CGPoint p = pfEventPoint((void *)e.CGEvent);

  if (pfWaiting && pfAsk == pfLarge && !pfLargeIsCamera(c)) pfWaiting = NO; // meanwhile it is an ordinary rectangle
  if (pfWaiting) {
    // The game believes it has the camera. It gets no movement until the pointer is back, or the way back would swing
    // the camera around.
    // still out: Wine only shows the normal arrow
    if (!pfOver(p)) {
      pfRealMove(c, s, e);
      return;
    }
    if (!(moved || pfDragging(c)) || !pfInFront()) return; // (other drags: the window is being moved by its title bar)
    pfWaiting = pfLetOut = NO;
    // the window was moved away: wait for the next request
    if (!pfRealStart(c, @selector(startClippingCursor:), pfRect)) {
      pfWaiting = pfLetOut = YES;
      return;
    }
    pfRealCursor(c, @selector(updateCursor:), YES);
    pfShapeAgain(c);
    pfSay("back over the game, the camera starts");
    return;
  }

  // A drag that began in the game stays in the game. Outside the rectangle Wine's server would also add up wrong
  // movements. The hold begins two movements before the edge, because Wine skips the movement that starts it.
  if (!moved && !held && pfAsk == pfLarge && pfDragging(c) &&
      !(pfInBoth(p) && pfInBoth(CGPointMake(p.x + 2 * e.deltaX, p.y + 2 * e.deltaY))) && pfRightWindow(c)) {
    pfLetOut = NO;
    if (pfRealStart(c, @selector(startClippingCursor:), pfRect)) pfShapeAgain(c);
  }
  pfRealMove(c, s, e); // exactly as before
  // nothing is let out while a button is held
  if (!moved) {
    pfPush.side = 0;
    return;
  }
  BOOL large = pfAsk == pfLarge, closed = large && pfClosed(c);
  if (held) {
    if (!closed) {
      pfLetOut = YES;
      pfRealStop(c, @selector(stopClippingCursor));
    } else if (pfLargeIsCamera(c)) pfPush.side = 0;
    else if (pfPushed(p, e.deltaX, e.deltaY, e.timestamp)) {
      pfLetOut = YES;
      pfRealStop(c, @selector(stopClippingCursor));
      pfSay("pushed out of the game");
    }
  } else if ((closed || pfLetOut != large) && pfIn(pfArea, p, pfLetOut ? PF_INSIDE : 0) && pfOver(p) && pfInFront()) {
    // back over the game
    BOOL hold = closed && pfRightWindow(c);
    pfPush.side = 0;
    pfLetOut = large && !hold;
    if (hold) {
      pfRealStart(c, @selector(startClippingCursor:), pfRect);
      pfShapeAgain(c);
    }
  }
}

static Method pfMethod(Class k, const char *name, const char *type) {
  Method m = class_getInstanceMethod(k, sel_registerName(name));
  return m && !strcmp(method_getTypeEncoding(m) ?: "", type) ? m : NULL;
}

// Runs on the main thread. Answers NO only while Wine's Mac driver is not loaded yet.
static BOOL pfInstall(void) {
  Class k = objc_getClass("WineApplicationController");
  if (!k) return NO;
  // lets Wine set its class up now; otherwise that happens while the notification centre is locked (the block below
  // keeps k)
  [k class];
  pfWineWindow = objc_getClass("WineWindow");
  Method start = pfMethod(k, "startClippingCursor:", "c48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16"),
         stop = pfMethod(k, "stopClippingCursor", "c16@0:8"),
         place = pfMethod(k, "setCursorPosition:", "c32@0:8{CGPoint=dd}16"),
         move = pfMethod(k, "handleMouseMove:", "v24@0:8@16"), cursor = pfMethod(k, "updateCursor:", "v20@0:8c16");
  Ivar hidden = class_getInstanceVariable(k, "clientWantsCursorHidden"),
       down = class_getInstanceVariable(k, "unmatchedMouseDowns");
  pfOverIvar = class_getInstanceVariable(k, "lastTargetWindow");
  pfEventPoint = dlsym(RTLD_DEFAULT, "CGEventGetLocation");
  if (!start || !stop || !place || !move || !cursor || !pfMethod(k, "clippingCursor", "c16@0:8") ||
      !pfMethod(k, "frontWineWindow", "@16@0:8") || !pfMethod(object_getClass(k), "sharedController", "@16@0:8") ||
      ![pfWineWindow isSubclassOfClass:objc_getClass("NSWindow")] || !hidden ||
      strcmp(ivar_getTypeEncoding(hidden) ?: "", "c") || !down || strcmp(ivar_getTypeEncoding(down) ?: "", "Q") ||
      !pfOverIvar || (ivar_getTypeEncoding(pfOverIvar) ?: "")[0] != '@' || !pfEventPoint) {
    note("pointer: this version of Wine is different, doing nothing\n");
    return YES;
  }
  pfHiddenAt = ivar_getOffset(hidden);
  pfDownAt = ivar_getOffset(down);
  pfResist = featureOn("pointer-edge");
  NSNotificationCenter *n = [NSNotificationCenter defaultCenter];
  for (NSString *name in @[
         @"NSApplicationDidChangeScreenParametersNotification", @"NSWindowDidMoveNotification",
         @"NSWindowDidResizeNotification", @"NSWindowDidBecomeKeyNotification"
       ])
    [n addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *x) { pfStale = YES; }];
  [n addObserverForName:@"NSApplicationDidResignActiveNotification"
                 object:nil
                  queue:nil
             usingBlock:^(NSNotification *x) {
               id c = [k
                   performSelector:@selector(sharedController)]; // nothing large is held while the game is not in front
               pfLetOut = NO;
               pfPush.side = 0;
               if (pfAsk == pfLarge && [c clippingCursor]) pfRealStop(c, @selector(stopClippingCursor));
             }];
  pfRealStart = (void *)method_getImplementation(start);
  pfRealStop = (void *)method_getImplementation(stop);
  pfRealPlace = (void *)method_getImplementation(place);
  pfRealMove = (void *)method_getImplementation(move);
  pfRealCursor = (void *)method_getImplementation(cursor);
  method_setImplementation(start, (IMP)pfStart);
  method_setImplementation(stop, (IMP)pfStop);
  method_setImplementation(place, (IMP)pfPlace);
  method_setImplementation(move, (IMP)pfMove);
  method_setImplementation(cursor, (IMP)pfCursor);
  note("pointer: ready, %s\n",
       pfResist ? "a push against the edge of the screen lets it out" : "no resistance at the edge");
  return YES;
}

// Wine loads its Mac driver with the first window, which can be a little later than the graphics layer.
static void pfTry(int left) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, left == 1200 ? 0 : NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
    if (!pfInstall() && left > 0) pfTry(left - 1);
  });
}

static void pointer_fixStart(void) {
  if (isGame() && featureOn("pointer")) pfTry(1200);
}
