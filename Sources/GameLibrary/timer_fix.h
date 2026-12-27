// Timer fix: the game's waits end on time. Only inside the game, only while it runs.
//
// Why: to save power macOS lets the timers of ordinary programs fire late (kern.timer.coalescing_enabled, on by
// default). Wine makes Windows' Sleep() with select(), and its server marks normal Windows threads as "a quarter late,
// at most 5 ms, is fine" (threads of low priority: four times the wait!). A game that sleeps between frames to hold 60
// per second then ends up near 50. While nobody touches mouse or keyboard macOS doubles this.
//
// What, part 1: Wine's three timed waits are replaced. Each asks macOS for a little less than what is left, then for a
// little less than the rest, and so on, until the end has really come. The last piece is so short that a quarter of it
// does not matter. It costs a few extra wake-ups per wait. Nothing spins, no priority changes, a wait that gets its
// signal still ends at once, and none ends early.
//
// What, part 2: waitable timers and alertable sleeps are timed by wineserver, a separate program this library is not
// loaded in. For those a helper thread sleeps with a "critical" macOS timer (those are exact) and then knocks on
// wineserver's door: 8 bytes on the connection the game already has, which wineserver reads and which changes nothing.
// Being awake, it notices the timer that is due.
//
// Everything is looked up and checked first. If something is not as expected that part does nothing and says so in the
// log. Not covered: later rounds of repeating waitable timers and WM_TIMER (they jitter by up to 1-2 ms but keep their
// average rate). Switches: featureOn("timers") for everything, featureOn("server-timers") for part 2 alone.
// Include after note(), isGame() and featureOn(). Call timer_fixStart() once when the library loads.

#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <libproc.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <mach/mach_vm.h>
#import <os/os_sync_wait_on_address.h>
#import <pthread.h>
#import <signal.h>
#import <stdatomic.h>
#import <sys/event.h>
#import <sys/select.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <sys/un.h>
#import <unistd.h>

// what Wine itself uses
extern int __ulock_wait2(uint32_t operation, void *address, uint64_t value, uint64_t nanoseconds, uint64_t value2);

enum { TF_SLEEP, TF_OBJECT, TF_ADDRESS, TF_KINDS };

enum { TF_LONGEST = 100000000 }; // waits above 0.1 s are left alone: a few milliseconds do not matter there

enum { TF_GOOD_ENOUGH = 40000 }; // once a piece can be at most 0.04 ms late, ask for all of it

// wait while a number has a value (own memory / shared memory), errors as negative results
enum { TF_OP_OWN = 0x1000001, TF_OP_WINE = 0x1000003 };

// ---- How late may macOS be right now? Asked at most twice a second. ----
static uint32_t tfNumer = 1, tfDenom = 1, tfShift = 2; // clock units; "a quarter" as a shift
static int tfLateMib[8], tfIdleMib[8];
static size_t tfLateLen, tfIdleLen;
static _Atomic uint64_t tfNextLook;
static _Atomic int tfLate = 1, tfIdle = 0;

static inline uint64_t tfNanos(uint64_t ticks) {
  return tfNumer == tfDenom ? ticks : (uint64_t)((unsigned __int128)ticks * tfNumer / tfDenom);
}

static inline uint64_t tfTicks(uint64_t nanos) {
  return tfNumer == tfDenom ? nanos : (uint64_t)((unsigned __int128)nanos * tfDenom / tfNumer);
}

static BOOL tfMacIsLate(uint64_t now) {
  uint64_t next = atomic_load_explicit(&tfNextLook, memory_order_relaxed);
  if (now >= next && atomic_compare_exchange_strong(&tfNextLook, &next, now + tfTicks(500000000))) {
    int saved = errno, v = 0;
    size_t n = sizeof v;
    if (tfLateLen && !sysctl(tfLateMib, (u_int)tfLateLen, &v, &n, NULL, 0))
      atomic_store_explicit(&tfLate, v != 0, memory_order_relaxed);
    n = sizeof v;
    if (tfIdleLen && !sysctl(tfIdleMib, (u_int)tfIdleLen, &v, &n, NULL, 0) && v >= 0 && v <= 128)
      atomic_store_explicit(&tfIdle, v, memory_order_relaxed);
    errno = saved;
  }
  return atomic_load_explicit(&tfLate, memory_order_relaxed);
}

// How much to ask for, so that even the latest moment macOS may pick is not after the end.
static inline uint64_t tfAsk(uint64_t left) {
  uint64_t idle = (uint64_t)atomic_load_explicit(&tfIdle, memory_order_relaxed), one = 128ull << tfShift;
  return left * (128 + idle) / one <= TF_GOOD_ENOUGH ? left : left * one / (one + 128 + idle);
}

// ---- Two lines for the log: which waits the game really uses and how late they end. ----
static struct {
  _Atomic uint64_t ended, longer, late, worst, pieces;
} tfSeen[TF_KINDS];

static _Atomic uint64_t tfKnocks;

static void tfCount(int kind, uint64_t asked, uint64_t late, unsigned pieces) {
  atomic_fetch_add_explicit(&tfSeen[kind].ended, 1, memory_order_relaxed);
  if (asked >= 3000000) atomic_fetch_add_explicit(&tfSeen[kind].longer, 1, memory_order_relaxed);
  atomic_fetch_add_explicit(&tfSeen[kind].late, late, memory_order_relaxed);
  atomic_fetch_add_explicit(&tfSeen[kind].pieces, pieces, memory_order_relaxed);
  uint64_t worst = atomic_load_explicit(&tfSeen[kind].worst, memory_order_relaxed);
  while (late > worst && !atomic_compare_exchange_weak(&tfSeen[kind].worst, &worst, late)) {}
}

static void tfReport(const char *when) {
  static const char *name[TF_KINDS] = {"sleeps", "object waits", "address waits"};
  for (int i = 0; i < TF_KINDS; i++) {
    double n = (double)atomic_load(&tfSeen[i].ended);
    if (n > 0)
      note(
          "timers, %s: %.0f %s ran to their end (%llu of them 3 ms or longer), %.3f ms late on average, worst %.2f, %.1f wake-ups each\n",
          when, n, name[i], atomic_load(&tfSeen[i].longer), atomic_load(&tfSeen[i].late) / n / 1e6,
          atomic_load(&tfSeen[i].worst) / 1e6, atomic_load(&tfSeen[i].pieces) / n);
  }
  note("timers, %s: %llu server timers helped, macOS timers are %s, idle level %d\n", when, atomic_load(&tfKnocks),
       atomic_load(&tfLate) ? "late by default (corrected)" : "already exact", atomic_load(&tfIdle));
}

// ---- Part 1: the waits ----
// One kernel wait. Result as Wine's own call gives it: 0 or more = woken, otherwise minus the error number.
static inline int tfOnce(int kind, uint32_t op, void *address, uint64_t value, uint64_t nanos, uint64_t extra) {
  if (kind != TF_ADDRESS) return __ulock_wait2(op, address, value, nanos, extra);
  int r = os_sync_wait_on_address_with_timeout(address, value, op, (os_sync_wait_on_address_flags_t)extra,
                                               OS_CLOCK_MACH_ABSOLUTE_TIME, nanos);
  return r < 0 ? -errno : r;
}

static int tfWait(int kind, uint32_t op, void *address, uint64_t value, uint64_t nanos, uint64_t extra) {
  uint64_t start = mach_absolute_time(), left = nanos;
  BOOL late = tfMacIsLate(start);
  for (unsigned pieces = 1;; pieces++) {
    int r = tfOnce(kind, op, address, value, late ? tfAsk(left) : left, extra);
    if (r != -ETIMEDOUT) return r; // signalled, the number changed, or a Unix signal came: Wine deals with it
    uint64_t gone = tfNanos(mach_absolute_time() - start);
    if (gone >= nanos || !late) {
      tfCount(kind, nanos, gone > nanos ? gone - nanos : 0, pieces);
      return r;
    }
    left = nanos - gone;
  }
}

// Wine's Sleep() is a select() that waits for nothing
static int tfSelect(int n, fd_set *r, fd_set *w, fd_set *x, struct timeval *t) {
  uint64_t nanos = !n && !r && !w && !x && t && t->tv_sec == 0 && t->tv_usec > 0 ? (uint64_t)t->tv_usec * 1000 : 0;
  if (!nanos || nanos > TF_LONGEST) return select(n, r, w, x, t);
  uint64_t start = mach_absolute_time();
  if (!tfMacIsLate(start)) { // nothing to correct: Wine's own way
    int done = select(n, r, w, x, t);
    if (!done) {
      uint64_t gone = tfNanos(mach_absolute_time() - start);
      tfCount(TF_SLEEP, nanos, gone > nanos ? gone - nanos : 0, 1);
    }
    return done;
  }
  uint32_t nobody = 0;
  int got = tfWait(TF_SLEEP, TF_OP_OWN, &nobody, 0, nanos, 0);
  if (got == -ETIMEDOUT) return 0;
  if (got < 0 && got != -EINTR) return select(n, r, w, x, t); // never seen; then the old way
  errno = EINTR;
  return -1; // a Unix signal: Wine works out what is left and calls again
}

// WaitForSingleObject and friends with MSync
static int tfObjectWait(uint32_t op, void *address, uint64_t value, uint64_t nanos, uint64_t extra) {
  if (op != TF_OP_WINE || !nanos || nanos > TF_LONGEST) return __ulock_wait2(op, address, value, nanos, extra);
  return tfWait(TF_OBJECT, op, address, value, nanos, extra);
}

// condition variables
static int tfAddressWait(void *address, uint64_t value, size_t size, os_sync_wait_on_address_flags_t flags,
                         os_clockid_t clock, uint64_t nanos) {
  if (clock != OS_CLOCK_MACH_ABSOLUTE_TIME || !nanos || nanos > TF_LONGEST)
    return os_sync_wait_on_address_with_timeout(address, value, size, flags, clock, nanos);
  int r = tfWait(TF_ADDRESS, (uint32_t)size, address, value, nanos, flags);
  if (r < 0) {
    errno = -r;
    return -1;
  }
  return r;
}

// ---- Part 2: timers kept by wineserver ----
// Narrow arguments are declared as whole registers: Windows leaves rubbish in the upper bits and Wine's own code tidies
// that up later.
typedef int32_t (*TfSetTimer)(void *, const int64_t *, void *, void *, uint64_t, uint64_t, uint8_t *);
typedef int32_t (*TfDelay)(uint64_t, const int64_t *);
static TfSetTimer tfRealSetTimer;
static TfDelay tfRealDelay;
static int tfQueue = -1, tfDoor = -1;

// The message must carry the number of a living thread of the game. With any other number wineserver notes down an
// error, and if it happens to be in the middle of another thread's request, that request fails (seen in a stress test:
// new threads were refused). So one thread lends its number, normally the one that loaded us; when it ends, the next
// one that uses a timer takes over. Do not "simplify" this to number 0, which wineserver takes as "the first thread":
// while the game quits there is a moment without any thread, and wineserver would crash then (receive_fd calls
// grab_object with the NULL of get_process_first_thread).
static void *(*tfTeb)(void);
static pthread_key_t tfKey;
static _Atomic uint32_t tfThread;

static void tfThreadEnds(void *number) {
  uint32_t me = (uint32_t)(uintptr_t)number;
  atomic_compare_exchange_strong(&tfThread, &me, 0);
}

static void tfLendNumber(void) {
  if (atomic_load_explicit(&tfThread, memory_order_relaxed)) return;
  // the same field Wine reads for its own messages
  char *teb = tfTeb();
  uint32_t me = teb ? *(uint32_t *)(teb + 0x48) : 0, nobody = 0;
  if (!me || pthread_setspecific(tfKey, (void *)(uintptr_t)me)) return;
  if (!atomic_compare_exchange_strong(&tfThread, &nobody, me)) pthread_setspecific(tfKey, NULL);
}

// Have the helper knock when a Windows time has come (negative: from now on, positive: a date; both in units of 100
// ns).
static void tfKnockAt(uint64_t id, int64_t when, int64_t margin) {
  if (when > 0) {
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    when = (t.tv_sec + 11644473600ll) * 10000000 + t.tv_nsec / 100 - when;
  }
  if (when >= 0 || when < -(TF_LONGEST / 100)) return;
  tfLendNumber();
  struct kevent64_s k;
  EV_SET64(&k, id, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_CRITICAL | NOTE_NSECONDS, -when * 100 + margin, 0, 0, 0);
  int saved = errno;
  kevent64(tfQueue, &k, 1, NULL, 0, 0, NULL);
  errno = saved;
}

static int32_t tfSetTimer(void *timer, const int64_t *when, void *callback, void *context, uint64_t resume,
                          uint64_t period, uint8_t *state) {
  int32_t r = tfRealSetTimer(timer, when, callback, context, resume, period, state);
  if (r >= 0 && tfMacIsLate(mach_absolute_time())) tfKnockAt((uintptr_t)timer, *when, 0);
  return r;
}

static int32_t tfDelay(uint64_t alertable, const int64_t *when) { // SleepEx(..., TRUE); ordinary sleeps are part 1
  if ((uint8_t)alertable && when && tfMacIsLate(mach_absolute_time()))
    tfKnockAt((uint64_t)(uintptr_t)pthread_self() | 1, *when, 10000);
  return tfRealDelay(alertable, when);
}

// Wine hangs up on wineserver before it runs the exit handlers: so the game counts as over at once, and if a handler
// gets stuck, wineserver ends the process about a second later. Our copy would keep that line open, and a stuck game
// would never go away. So hang up at the same moment. Shut down and not closed: the helper may be about to send, and
// the number of a closed file could already belong to something else.
static void tfExit(int status) {
  if (tfDoor >= 0) shutdown(tfDoor, SHUT_RDWR);
  exit(status);
}

static void *tfHelper(void *unused) {
  pthread_setname_np("petit boost timers");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0); // needs a few microseconds per timer, but promptly

  // Wine's own message "thread n sends file x", but without a file: nothing happens
  struct {
    uint32_t thread;
    int32_t file;
  } hello = {0, -1};

  for (;;) {
    struct kevent64_s e[16];
    BOOL knock = NO;
    int n = kevent64(tfQueue, NULL, 0, e, 16, 0, NULL);
    if (n < 0 && errno != EINTR) return NULL;
    for (int i = 0; i < n; i++)
      if (e[i].udata) tfReport((const char *)(uintptr_t)e[i].udata);
      else knock = YES;
    hello.thread = atomic_load(&tfThread);
    if (knock && hello.thread && tfDoor >= 0 && send(tfDoor, &hello, sizeof hello, MSG_DONTWAIT) == sizeof hello)
      atomic_fetch_add_explicit(&tfKnocks, 1, memory_order_relaxed);
  }
}

// Part 2 relies on how wineserver reads a message, so it only runs with Wine builds that were checked: compares the
// build number inside the program file. After an update of Petit Mac: check request.c (receive_fd) and thread.c
// (thread_add_inflight_fd) of the new wineserver, run the stress test, add the numbers.
static BOOL tfKnown(const void *file, size_t size) {
  static const uint8_t known[][16] = {
      // ntdll.so   \ Sikarugir 11.0
      {0x04, 0x8c, 0xdd, 0x8f, 0x38, 0x78, 0x3f, 0x6c, 0xb0, 0x98, 0x03, 0xf9, 0x2b, 0xc7, 0x32, 0xd5},
      // wineserver / as in Petit Mac 0.2.5
      {0xe4, 0x3f, 0x00, 0xae, 0x78, 0x08, 0x3f, 0x75, 0xa8, 0xb0, 0x86, 0xfb, 0xc9, 0x41, 0xc3, 0x7f}};
  const struct mach_header_64 *head = file;
  const char *at = (const char *)(head + 1);
  if (size < sizeof *head || head->magic != MH_MAGIC_64 || head->sizeofcmds > size - sizeof *head) return NO;
  for (const char *end = at + head->sizeofcmds; at + sizeof(struct uuid_command) <= end;) {
    const struct load_command *c = (const void *)at;
    if (c->cmdsize < sizeof *c || c->cmdsize % 4) return NO;
    if (c->cmd == LC_UUID) {
      for (size_t k = 0; k < sizeof known / 16; k++)
        if (!memcmp(((const struct uuid_command *)c)->uuid, known[k], 16)) return YES;
      return NO;
    }
    at += c->cmdsize;
  }
  return NO;
}

static BOOL tfKnownFile(const char *path) {
  int f = open(path, O_RDONLY | O_CLOEXEC);
  if (f < 0) return NO;

  enum { FIRST = 32768 };

  void *start = malloc(FIRST);
  ssize_t n = start ? read(f, start, FIRST) : 0;
  close(f);
  BOOL yes = n > 0 && tfKnown(start, (size_t)n);
  free(start);
  return yes;
}

// The one connection to wineserver over which Wine hands over open files. Returns our own copy of it, or -1 if it is
// not beyond doubt.
static int tfFindDoor(void) {
  int found = -1, count = 0, size = 8192 * (int)sizeof(struct proc_fdinfo);
  struct proc_fdinfo *list = malloc(size);
  int n = list ? proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, list, size) / (int)sizeof *list : 0;
  for (int i = 0; i < n; i++) {
    int fd = list[i].proc_fd, type = 0;
    pid_t peer = 0;
    socklen_t a = sizeof type, b = sizeof peer;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    struct sockaddr_un who;
    socklen_t c = sizeof who;
    if (list[i].proc_fdtype != PROX_FDTYPE_SOCKET || getsockname(fd, (struct sockaddr *)&who, &c) ||
        who.sun_family != AF_UNIX)
      continue;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &a) || type != SOCK_STREAM ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &b) || peer <= 0)
      continue;
    if (proc_pidpath(peer, path, sizeof path) <= 0) continue;
    const char *base = strrchr(path, '/');
    if (base && !strcmp(base, "/wineserver") && tfKnownFile(path)) {
      found = fd;
      count++;
    }
  }
  free(list);
  return count == 1 ? fcntl(found, F_DUPFD_CLOEXEC, 0) : -1;
}

// ---- Looking things up in Wine's ntdll.so ----
static BOOL tfSwap(void **slot, void *to) { // exchange one entry of a read-only table
  mach_vm_address_t page = (mach_vm_address_t)slot & ~(mach_vm_address_t)(vm_page_size - 1), at = page;
  mach_vm_size_t size = 0;
  vm_region_basic_info_data_64_t was;
  mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object = MACH_PORT_NULL;
  if (mach_vm_region(mach_task_self(), &at, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&was, &n, &object) ||
      at > page)
    return NO;
  if (mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY))
    return NO;
  atomic_store((_Atomic(void *) *)slot, to);
  mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, was.protection);
  return YES;
}

// the one entry of the import table that points to this function
static void **tfFindImport(const struct mach_header_64 *image, void *function) {
  unsigned long size = 0;
  void **table = (void **)getsectiondata(image, "__DATA_CONST", "__got", &size), **found = NULL;
  int count = 0;
  for (unsigned long i = 0; table && i < size / sizeof *table; i++)
    if (table[i] == function) {
      found = &table[i];
      count++;
    }
  return count == 1 ? found : NULL;
}

// the one entry of Wine's system call table that leads to this function
static void **tfFindSystemCall(const struct mach_header_64 *image, void *function) {
  unsigned long size = 0, codeSize = 0;
  int count = 0;
  void **found = NULL, **table = (void **)getsectiondata(image, "__DATA_CONST", "__const", &size);
  uint8_t *code = getsectiondata(image, "__TEXT", "__text", &codeSize);
  for (unsigned long i = 0; table && code && function && i < size / sizeof *table; i++) {
    uint8_t *p = table[i];
    if (p < code || p + 16 > code + codeSize) continue;
    // Wine first tidies up a one-byte argument ...
    if (p[0] >= 0x40 && p[0] <= 0x4f && p[1] == 0x0f && p[2] == 0xb6) p += 4;
    else if (p[0] == 0x0f && p[1] == 0xb6) p += 3;
    // ... and then jumps to the function
    if (p != table[i] && p[0] == 0xe9) {
      int32_t far;
      memcpy(&far, p + 1, 4);
      p += 5 + (int64_t)far;
    }
    if (p == function) {
      found = &table[i];
      count++;
    }
  }
  return count == 1 ? found : NULL;
}

static void timer_fixStart(void) {
  if (!featureOn("timers") || !isGame()) return;
  const struct mach_header_64 *wine = NULL;
  const char *path = NULL;
  for (uint32_t i = 0; i < _dyld_image_count() && !wine; i++) {
    const char *name = _dyld_get_image_name(i), *base = name ? strrchr(name, '/') : NULL;
    if (base && !strcmp(base, "/ntdll.so")) {
      path = name;
      wine = (const struct mach_header_64 *)_dyld_get_image_header(i);
    }
  }
  void **sleeps = wine ? tfFindImport(wine, (void *)select) : NULL,
       **objects = wine ? tfFindImport(wine, (void *)__ulock_wait2) : NULL;
  void **addresses = wine ? tfFindImport(wine, (void *)os_sync_wait_on_address_with_timeout) : NULL,
       **exits = wine ? tfFindImport(wine, (void *)exit) : NULL;
  if (!sleeps || !objects || !addresses) {
    note("timers: this Wine is built differently, doing nothing\n");
    return;
  }

  mach_timebase_info_data_t base;
  if (!mach_timebase_info(&base) && base.numer && base.denom) {
    tfNumer = base.numer;
    tfDenom = base.denom;
  }
  tfLateLen = tfIdleLen = 8;
  if (sysctlnametomib("kern.timer.coalescing_enabled", tfLateMib, &tfLateLen)) tfLateLen = 0;
  // not readable: assume the worst
  if (sysctlnametomib("machdep.user_idle_level", tfIdleMib, &tfIdleLen)) tfIdleLen = 0, tfIdle = 128;
  // even later one day?
  int shift;
  size_t n = sizeof shift;
  if (!sysctlbyname("kern.timer_coalesce_tier1_scale", &shift, &n, NULL, 0) && shift >= 0 && shift < 2)
    tfShift = (uint32_t)shift;
  BOOL late = tfMacIsLate(mach_absolute_time());

  // Wine will point into this library from now on: never unload it
  Dl_info me;
  if (dladdr((void *)timer_fixStart, &me)) dlopen(me.dli_fname, RTLD_LAZY | RTLD_NODELETE);

  // Part 2 first, so that its thread exists before anything points to it.
  const char *server = "left alone";
  void *lib = dlopen(path, RTLD_LAZY | RTLD_NOLOAD);
  void **setTimer = lib ? tfFindSystemCall(wine, dlsym(lib, "NtSetTimer")) : NULL,
       **delay = lib ? tfFindSystemCall(wine, dlsym(lib, "NtDelayExecution")) : NULL;
  tfQueue = kqueue();
  if (tfQueue >= 0) fcntl(tfQueue, F_SETFD, FD_CLOEXEC);
  if (lib) *(void **)&tfTeb = dlsym(lib, "NtCurrentTeb");
  if (featureOn("server-timers") && tfKnown(wine, SIZE_MAX) && setTimer && delay && exits && tfTeb &&
      !pthread_key_create(&tfKey, tfThreadEnds)) {
    tfDoor = tfFindDoor();
    tfLendNumber();
  }
  // Wine uses Unix signals for its own threads: none for this one
  sigset_t all, old;
  sigfillset(&all);
  pthread_sigmask(SIG_SETMASK, &all, &old);
  pthread_t t;
  BOOL running = tfQueue >= 0 && !pthread_create(&t, NULL, tfHelper, NULL);
  if (running) pthread_detach(t);
  pthread_sigmask(SIG_SETMASK, &old, NULL);
  // could not hang up later: do not hold the line at all
  if (tfDoor >= 0 && (!running || !tfSwap(exits, (void *)tfExit))) {
    int copy = tfDoor;
    tfDoor = -1;
    close(copy);
  }
  if (tfDoor >= 0) {
    tfRealSetTimer = (TfSetTimer)*setTimer;
    tfRealDelay = (TfDelay)*delay;
    if (tfSwap(setTimer, (void *)tfSetTimer) && tfSwap(delay, (void *)tfDelay)) server = "exact too";
  }
  BOOL ok = tfSwap(sleeps, (void *)tfSelect) && tfSwap(objects, (void *)tfObjectWait) &&
            tfSwap(addresses, (void *)tfAddressWait);
  note("timers: waits up to 0.1 s now end on time%s (macOS %s), timers kept by wineserver are %s\n",
       ok ? "" : " only partly", late ? "would let them be late" : "is exact anyway at the moment", server);
  if (running) {
    static const struct {
      int seconds;
      const char *text;
    } plan[] = {{60, "after 1 minute"}, {900, "after 15 minutes"}};

    for (int i = 0; i < 2; i++) {
      struct kevent64_s k;
      EV_SET64(&k, i + 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_SECONDS, plan[i].seconds,
               (uint64_t)(uintptr_t)plan[i].text, 0, 0);
      kevent64(tfQueue, &k, 1, NULL, 0, 0, NULL);
    }
  }
}
