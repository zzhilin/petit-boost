// chip.h: which graphics chip is this? Every other file asks here.
//
// Everything was built and measured on an M5 Max. On an M5 the parts work as they were measured. On any other chip
// ("new") they have to prove themselves on the chip first, and nothing stays on that is wrong or slower there.
//
// Test builds (-DPRETEND) can be told to take the chip for an older one: PRETEND_FAMILY=7 (M1), 8 (M2), 9 (M3, M4),
// PRETEND_MACOS=15, PRETEND_MEMORY=8 (GB). That tests what this library decides, not how such a chip behaves.
// PRETEND_WRONG=1: the test of the threads' order (groups.h) fails, 2: the test of the notes about the depth (depth.h).
#ifdef PRETEND
static int chipPretends(const char *what) {
  const char *v = getenv(what);
  return v ? atoi(v) : 0;
}
#else
#define chipPretends(what) 0
#endif

static BOOL chipHas(id<MTLDevice> d, int family) { // 7: M1, 8: M2, 9: M3 and M4, 10: M5
  int most = chipPretends("PRETEND_FAMILY");
  return (!most || family <= most) && [d supportsFamily:(MTLGPUFamily)(MTLGPUFamilyApple1 + family - 1)];
}

static BOOL chipIsNew(id<MTLDevice> d) { return chipPretends("PRETEND_FAMILY") || ![d.name hasPrefix:@"Apple M5"]; }

static BOOL chipMacOS(int version) { // at least this one
  int most = chipPretends("PRETEND_MACOS");
  return (!most || version <= most) &&
         [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){version, 0, 0}];
}

static double chipMemory(void) { // of this Mac, in GB
  int gb = chipPretends("PRETEND_MEMORY");
  return gb ?: NSProcessInfo.processInfo.physicalMemory / 1073741824.0;
}

// "Apple M1 Pro, macOS 26.3 (25D125), <build of this library>": what was found out holds for exactly this
static NSString *chipSignature(id<MTLDevice> d) {
  int f = chipPretends("PRETEND_FAMILY");
  char build[32] = "";
  size_t size = sizeof build;
  sysctlbyname("kern.osversion", build, &size, NULL, 0);
  return [NSString stringWithFormat:@"%@%@, %s, %s", d.name, f ? [NSString stringWithFormat:@" as family %d", f] : @"",
                                    build, BUILD_ID];
}
