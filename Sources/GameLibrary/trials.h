// trials.h: is each faster shader really faster on this chip? The game finds out while it is played.
//
// Everything here was measured on an M5 Max. On another chip a part may gain less, nothing, or even lose. So on a chip
// that is new to us (chip.h) every part is tried out: during heavy play it draws 40 frames, the game's own shaders draw
// the next 40, and so on, five times in all. The time the chip needs decides. A part that is not at least as fast stays
// off on this chip. On an M5 nothing of this is installed.
//
// 1 SWITCH   One bit for each part, which only changes between two frames. Off means: this part leaves its draws to the
//            game's own shader. That is safe at any time, because every part can do it for every single draw anyway: it
//            has to when a draw does not look as expected. What a part keeps for the next frame carries a number or the
//            image it was made from, so nothing old is ever taken for new.
// 2 TRIAL    Compared is the time of the chip per frame, with overlapping times counted once. It only counts if the
//            scene stayed the same: the three windows with the part agree, and so do the two without. 3 percent in both
//            comparisons are clear at once, else three trials are added up. Only while the chip is the limit, never
//            together with a trial of compression.h, and not while smooth.h shows the pictures.
// 3 RESULT   trials.txt in the support folder keeps it for 30 days, for this chip, this macOS and this version of Petit
//            Boost. Anything unexpected in there: every part is on, as without this file. The app shows it in its report.
//
// Not tried out: empty.h and flow.h, which only leave work out, and the changes inside the game's own shaders (texture
// reads, divisions, the patches of swaps.h): switching those would need every shader a second time.
#include <math.h>
#include <os/lock.h>
#ifndef TRIALS_FIRST      // tests wait less
#define TRIALS_FIRST 60.0 // seconds of play before the first trial
#define TRIALS_NEXT 90.0  // from one to the next
#endif
#define TRIALS_FILE "trials.txt"
#define TRIALS_BUSY 0.85   // the chip works for so much of the time: it is the limit
#define TRIALS_HEAVY 0.005 // seconds per frame
#define TRIALS_CLEAR 1.03
#define TRIALS_DAYS 30

enum { TRIALS_SWAPS, TRIALS_GROUPS, TRIALS_CORNER, TRIALS_MIRROR, TRIALS_WATER, TRIALS_CLOUDS, TRIALS_PARTS };

enum { TRIALS_FRAMES = 40, TRIALS_USED = 30, TRIALS_WINDOWS = 5, TRIALS_ENOUGH = 3, TRIALS_TRIES = 10 };

static const char *const trialsNames[TRIALS_PARTS] = {"swaps", "groups", "corner", "mirror", "water", "clouds"};

static BOOL compressionTrying(void); // compression.h

// ---------- what the parts ask at every draw ----------
static _Atomic uint32_t trialsOff, trialsUse; // one bit each: is off | has drawn in this frame
static char trialsChip[160]; // what the results are for: chip, macOS, this version. Empty: no trials here

static inline BOOL trialsMay(int part) {
#ifdef TRIALS_SHAKE // test builds: another answer every time, which is worse than any trial
  if (trialsChip[0]) return arc4random_uniform(2);
#endif
  return !(atomic_load_explicit(&trialsOff, memory_order_relaxed) >> part & 1);
}

static inline void trialsUsed(int part) {
  if (!(atomic_load_explicit(&trialsUse, memory_order_relaxed) >> part & 1)) atomic_fetch_or(&trialsUse, 1u << part);
}

// ---------- the results ----------
typedef struct {
  int trials;                 // 3: decided
  double with, without, when; // milliseconds per frame, the middle of all trials
} TrialsResult;

static TrialsResult trialsResult[TRIALS_PARTS];

static BOOL trialsSlower(const TrialsResult *r) { return r->trials >= TRIALS_ENOUGH && r->with > r->without; }

static uint32_t trialsLosers(void) {
  uint32_t off = 0;
  for (int p = 0; p < TRIALS_PARTS; p++) off |= (uint32_t)trialsSlower(&trialsResult[p]) << p;
  return off;
}

static void trialsRead(void) { // in thousandths of a millisecond: whole numbers look the same in every language
  char text[1500], name[16], *line = text, *next;
  if (!readText(TRIALS_FILE, text, sizeof text)) return;
  BOOL mine = NO;
  for (; line; line = next) {
    if ((next = strchr(line, '\n'))) *next++ = 0;
    if (!strncmp(line, "chip ", 5)) mine = !strcmp(line + 5, trialsChip);
    int trials;
    long with, without, when, now = time(NULL);
    if (!mine || !next || sscanf(line, "%15s %d %ld %ld %ld", name, &trials, &with, &without, &when) != 5) continue;
    BOOL good = trials > 0 && trials <= TRIALS_ENOUGH && with > 0 && without > 0 && with < 1e6 && without < 1e6 &&
                when <= now && now - when < TRIALS_DAYS * 86400;
    for (int p = 0; p < TRIALS_PARTS && good; p++)
      if (!strcmp(name, trialsNames[p])) trialsResult[p] = (TrialsResult){trials, with / 1e3, without / 1e3, when};
  }
}

static void trialsWrite(void) {
  char text[1500];
  int n = snprintf(text, sizeof text,
                   "Is each part of Petit Boost faster on this chip? Trials, with it, without it (in 1/1000 ms), when\n"
                   "chip %s\n",
                   trialsChip);
  for (int p = 0; p < TRIALS_PARTS; p++) {
    const TrialsResult *r = &trialsResult[p];
    if (r->trials)
      n += snprintf(text + n, sizeof text - n, "%s %d %.0f %.0f %.0f\n", trialsNames[p], r->trials, r->with * 1e3,
                    r->without * 1e3, r->when);
  }
  writeText(TRIALS_FILE, text);
}

// ---------- a trial, all on the thread that writes DXMT's commands ----------
// window 0 is ordinary play, 1 to 5 are the trial (the part is off in 2 and 4), 6 waits for the chip
static struct {
  int part, window, frames, tries[TRIALS_PARTS], seen[TRIALS_PARTS]; // seen: how many of these frames each part drew
  double start, last, since, before; // the first frame | the last trial | this window | time per frame in the last one
  BOOL good;
} trials = {.part = -1};

static _Atomic(void *) trialsQueue; // where DXMT presents (only compared)
static _Thread_local BOOL trialsShown;

static os_unfair_lock trialsLock = OS_UNFAIR_LOCK_INIT; // for these: Metal tells us on a thread of its own
static double trialsWork[TRIALS_WINDOWS + 2], trialsUntil;
static int trialsOpen[TRIALS_WINDOWS + 2], trialsRound;
static BOOL trialsBad;

static BOOL trialsRunning(void) { return trials.part >= 0; }

static void trialsBegin(int part) { // or -1: back to ordinary play
  os_unfair_lock_lock(&trialsLock);
  trialsRound++; // what is still on its way does not count any more
  memset(trialsWork, 0, sizeof trialsWork);
  memset(trialsOpen, 0, sizeof trialsOpen);
  trialsBad = NO;
  os_unfair_lock_unlock(&trialsLock);
  trials.part = part;
  trials.window = part >= 0;
  trials.good = YES;
  trials.before = 0;
  atomic_store(&trialsOff, trialsLosers());
}

static void trialsJudge(double wall) {
  double r[TRIALS_WINDOWS], work = 0;
  os_unfair_lock_lock(&trialsLock);
  BOOL good = trials.good && !trialsBad;
  for (int i = 0; i < TRIALS_WINDOWS; i++) {
    work += trialsWork[i + 1];
    r[i] = trialsWork[i + 1] * 1e3 / TRIALS_FRAMES;
    good &= !trialsOpen[i + 1] && r[i] > 0;
  }
  os_unfair_lock_unlock(&trialsLock);
  const char *name = trialsNames[trials.part];
  BOOL same = good;
  for (int i = 2; i < TRIALS_WINDOWS; i++) same &= fmax(r[i], r[i - 2]) < fmin(r[i], r[i - 2]) * TRIALS_CLEAR;
  if (!same || work < wall * TRIALS_BUSY) {
    if (++trials.tries[trials.part] == 1) note("trial: %s gave no result, the scene changed\n", name);
    return;
  }
  // against the windows on both sides, so a steady change of the scene cancels out
  double with = (r[0] + 2 * r[2] + r[4]) / 4, without = (r[1] + r[3]) / 2, first = r[1] * 2 / (r[0] + r[2]),
         second = r[3] * 2 / (r[2] + r[4]);
  TrialsResult *q = &trialsResult[trials.part];
  if (fmin(first, second) > TRIALS_CLEAR || fmax(first, second) < 1 / TRIALS_CLEAR)
    *q = (TrialsResult){TRIALS_ENOUGH, with, without}; // whatever earlier unclear ones said
  else {
    q->with = (q->with * q->trials + with) / (q->trials + 1);
    q->without = (q->without * q->trials + without) / (q->trials + 1);
    q->trials++;
  }
  q->when = time(NULL);
  if (trialsSlower(q))
    note("trial: %s is slower on this chip (%.1f ms per frame with it, %.1f without), off from now on\n", name, q->with,
         q->without);
  else if (q->trials >= TRIALS_ENOUGH)
    note("trial: %s %.1f ms faster per frame (%.1f with it, %.1f without)\n", name, q->without - q->with, q->with,
         q->without);
  else note("trial: %s makes no clear difference so far (%.1f ms with it, %.1f without)\n", name, with, without);
  trialsWrite();
}

// which part has to be tried out next? One that draws in this scene, the one with the fewest trials first
static int trialsNext(void) {
  int best = -1, least = 0;
  for (int p = 0; p < TRIALS_PARTS; p++) {
    int n = trials.tries[p] + trialsResult[p].trials;
    if (trialsResult[p].trials >= TRIALS_ENOUGH || trials.tries[p] >= TRIALS_TRIES || trials.seen[p] < TRIALS_USED ||
        (best >= 0 && n >= least))
      continue;
    best = p;
    least = n;
  }
  return best;
}

static void trialsWindow(double now) { // 40 frames are over
  double wall = now - trials.since;
  trials.since = now;
  if (trialsRunning()) {
    int w = trials.window++;
    if (w <= TRIALS_WINDOWS && w % 2) trials.good &= trials.seen[trials.part] >= TRIALS_USED;
    if (w > TRIALS_WINDOWS) {
      trialsJudge(now - trials.last - wall);
      trialsBegin(-1);
    } else atomic_store(&trialsOff, trialsLosers() | (uint32_t)(w == 1 || w == 3) << trials.part);
    return;
  }
  os_unfair_lock_lock(&trialsLock);
  double work = trialsWork[0];
  trialsWork[0] = 0;
  os_unfair_lock_unlock(&trialsLock);
  BOOL heavy = work > TRIALS_HEAVY * TRIALS_FRAMES && work > wall * TRIALS_BUSY,
       steady = fmax(work, trials.before) < fmin(work, trials.before) * TRIALS_CLEAR;
  trials.before = work;
  if (!heavy || !steady || now - trials.start < TRIALS_FIRST || now - trials.last < TRIALS_NEXT || compressionTrying())
    return;
  int part = trialsNext();
  if (part < 0) return;
  trials.last = now;
  trialsBegin(part);
}

static void trialsFrame(void) { // the last commands of a frame are written, none of the next one
  double now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
  if (!trials.start) trials.start = trials.since = now, trials.last = now - TRIALS_NEXT;
  uint32_t used = atomic_exchange(&trialsUse, 0);
  for (int p = 0; p < TRIALS_PARTS; p++) trials.seen[p] += used >> p & 1;
  if (++trials.frames == TRIALS_FRAMES) {
    trialsWindow(now);
    trials.frames = 0;
    memset(trials.seen, 0, sizeof trials.seen);
  }
}

// ---------- hooks ----------
static void (*trialsRealCommit)(id, SEL), (*trialsRealPresent)(id, SEL, id),
    (*trialsRealAfter)(id, SEL, id, CFTimeInterval);

// smooth.h presents by itself: then nothing is seen here, and nothing tried
static void trialsPresent(id b, void *from) {
  if ((uintptr_t)from < layerStart || (uintptr_t)from >= layerEnd) return;
  void *q = (void *)[(id<MTLCommandBuffer>)b commandQueue];
  if (atomic_exchange(&trialsQueue, q) != q) trialsBegin(-1);
  trialsShown = YES;
}

static void trialsPresentHook(id b, SEL s, id d) {
  trialsPresent(b, __builtin_return_address(0));
  __attribute__((musttail)) return trialsRealPresent(b, s, d);
}

static void trialsAfterHook(id b, SEL s, id d, CFTimeInterval t) {
  trialsPresent(b, __builtin_return_address(0));
  __attribute__((musttail)) return trialsRealAfter(b, s, d, t);
}

static void trialsCommitHook(id b, SEL s) {
  void *q = atomic_load_explicit(&trialsQueue, memory_order_relaxed);
  if (q && q == (void *)[(id<MTLCommandBuffer>)b commandQueue]) {
    int w = trials.window;
    os_unfair_lock_lock(&trialsLock);
    int round = trialsRound;
    trialsOpen[w]++;
    os_unfair_lock_unlock(&trialsLock);
    [(id<MTLCommandBuffer>)b addCompletedHandler:^(id<MTLCommandBuffer> c) {
      double from = c.GPUStartTime, to = c.GPUEndTime;
      BOOL bad = c.status == MTLCommandBufferStatusError;
      os_unfair_lock_lock(&trialsLock);
      if (from < trialsUntil) from = trialsUntil;
      if (to > trialsUntil) trialsUntil = to;
      if (round == trialsRound) {
        trialsOpen[w]--;
        trialsBad |= bad;
        if (to > from) trialsWork[w] += to - from;
      }
      os_unfair_lock_unlock(&trialsLock);
    }];
    if (trialsShown) {
      trialsShown = NO;
      trialsFrame();
    }
  }
  __attribute__((musttail)) return trialsRealCommit(b, s);
}

// after flowDevice(), whose hooks must sit below, and before all parts that are tried out
static void trialsDevice(id<MTLDevice> d) {
  @autoreleasepool {
    if (trialsChip[0] || !isGame() || !chipIsNew(d) || !featureOn("trials")) return;
    snprintf(trialsChip, sizeof trialsChip, "%s", chipSignature(d).UTF8String);
    trialsRead();
    id<MTLCommandQueue> q = [d newCommandQueue];
    Class c = object_getClass([q commandBuffer]);
    [q release];
    const FlowHook hooks[] = {
        {c, "commit", "v16@0:8", (IMP)trialsCommitHook, &trialsRealCommit},
        {c, "presentDrawable:afterMinimumDuration:", "v32@0:8@16d24", (IMP)trialsAfterHook, &trialsRealAfter},
        {c, "presentDrawable:", "v24@0:8@16", (IMP)trialsPresentHook, &trialsRealPresent}};
    if (!c || !flowSwap(hooks, sizeof hooks / sizeof *hooks)) {
      note("trial: this macOS version is different, nothing is tried out\n");
      return;
    }
    atomic_store(&trialsOff, trialsLosers());
    note("trial: this chip is new to Petit Boost, its parts are tried out one by one during heavy play\n");
    for (int p = 0; p < TRIALS_PARTS; p++)
      if (trialsSlower(&trialsResult[p])) note("trial: %s was slower on this chip, it stays off\n", trialsNames[p]);
  }
}
