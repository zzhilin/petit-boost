// If the game fails to start three times in a row, Petit Boost pauses itself instead of getting in the way.
// A marker is written when the game loads this library, and removed after a minute of play or at a normal exit.
#ifndef BUILD_ID
#define BUILD_ID __DATE__ " " __TIME__
#endif
#define SETTLE_SECONDS 60
#define FAILED_STARTS 3
static char support[900];
static BOOL paused;
static _Atomic BOOL settled;

static BOOL readText(const char *name, char *b, size_t n) {
  char p[1000];
  snprintf(p, sizeof p, "%s/%s", support, name);
  int f = open(p, O_RDONLY | O_CLOEXEC);
  if (f < 0) return NO;
  ssize_t k = read(f, b, n - 1);
  close(f);
  b[k > 0 ? k : 0] = 0;
  return YES;
}

static void writeText(const char *name, const char *text) { // whole file or nothing
  char p[1000], t[1040];
  snprintf(p, sizeof p, "%s/%s", support, name);
  snprintf(t, sizeof t, "%s.%d", p, getpid());
  int f = open(t, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
  if (f < 0) return;
  size_t n = strlen(text);
  BOOL ok = write(f, text, n) == (ssize_t)n;
  close(f);
  if (!ok || rename(t, p)) unlink(t);
}

static void removeText(const char *name) {
  char p[1000];
  snprintf(p, sizeof p, "%s/%s", support, name);
  unlink(p);
}

static void settle(void) {
  if (!atomic_exchange(&settled, YES)) removeText("starting");
}

static void safetyStart(void) { // only called inside the game itself
  const char *home = getenv("HOME");
  if (!home) return;
  snprintf(support, sizeof support, "%s/Library/Application Support/Petit Boost", home);
  mkdir(support, 0755);
  char b[200], build[100] = "";
  int failed = 0, pid = 0;
  if (readText("paused", b, sizeof b)) {
    if (!strcmp(b, BUILD_ID)) {
      paused = YES;
      return;
    }
    removeText("paused"); // a newer build gets a fresh chance
  }
  // failed starts of another build do not count
  if (readText("starting", b, sizeof b) && sscanf(b, "%d %d %99[^\n]", &failed, &pid, build) == 3 &&
      !strcmp(build, BUILD_ID)) {
    // a second process of the same launch
    if (pid > 0 && kill(pid, 0) == 0 && pid != getpid()) {
      atomic_store(&settled, YES);
      return;
    }
    if (++failed >= FAILED_STARTS) {
      writeText("paused", BUILD_ID);
      removeText("starting");
      paused = YES;
      return;
    }
  } else failed = 0;
  snprintf(b, sizeof b, "%d %d %s", failed, getpid(), BUILD_ID);
  writeText("starting", b);
  atexit(settle);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, SETTLE_SECONDS * NSEC_PER_SEC),
                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ settle(); });
}

// A switch that is off is an empty file off-<name>. "smooth" and "timing" are the other way round: off unless there is
// a file on-<name>.
static BOOL featureOn(const char *name) {
  BOOL asked = !strcmp(name, "smooth") || !strcmp(name, "timing");
  if (paused) return NO;
  if (!support[0]) return !asked;
  char p[1000];
  struct stat st;
  snprintf(p, sizeof p, "%s/%s-%s", support, asked ? "on" : "off", name);
  return (stat(p, &st) == 0) == asked;
}
