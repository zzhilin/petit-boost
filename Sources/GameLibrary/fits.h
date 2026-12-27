// fits.h: does the game still use the shaders that Petit Boost knows? A module of Petit Boost.
//
// Why: the faster shaders are found by the names that DXMT gives to the game's shaders, and with the code of a shader
// its name changes. So after an update of the game, also one that comes without a new version number, parts of Petit
// Boost may find nothing to do any more. Nothing breaks then. The game is only slower, and nobody would notice.
// What: counts how many of the names below are made. These 41 were there in all four sessions recorded before ,
// wherever the person played, out of 118 names that the library knows. In any five minutes of those recordings at least
// 37 of them were drawn, although a recording sees only a few frames now and then. The title screen makes 34 shaders
// and none of these 41, the world makes more than 600. So counting starts to matter when the 200th shader is made, and
// five minutes later the log gets a line like
//   fits: 41 of 41 usual shaders, 655 in all, after 5 minutes
// When some are missing, their names follow in a second line, and both lines come again whenever the number has changed
// five minutes later. The background part of the app reads the last of them after the game has closed
// (Sources/App/Sessions.swift) and decides what it means. Cost: one look at the name when a shader is made, about 700
// times a session, and nothing per frame.
//
// After a change of the faster shaders this list needs the new names too: those that every long session has.
// build.sh tells about names here that no other part knows.
//
// Used by gpu_fix.h, which sees every shader DXMT hands to Metal. Uses from petit_boost.m: note().

#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#define FITS_DRAWS 10  // so many shaders are made only when the game begins to draw
#define FITS_WORLD 200 // and so many only when the world is loaded
#define FITS_ROUNDS 24 // looks at most so often
#ifndef FITS_MINUTE
#define FITS_MINUTE 60 // seconds; the tests have shorter ones
#endif
static const char *const fitsUsual[] = {
    "cs_260791e3_9069ca78e7450a285173431b3e52c5c25299e473", "cs_59126437_9069ca78e7450a285173431b3e52c5c25299e473",
    "cs_831def62_9069ca78e7450a285173431b3e52c5c25299e473", "cs_9adc6be7_9069ca78e7450a285173431b3e52c5c25299e473",
    "cs_f19b063a_9069ca78e7450a285173431b3e52c5c25299e473", "ps_16e29026_4b4b89ac1d4568875f28f5b50d2bc1041a43714a",
    "ps_1ec3387c_99e49795ad7649086e51fcf2726a05df42cc17d3", "ps_23d0a772_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_2fd77d61_fa7736829a5d060f2b886d7654fa0a57b9b959da", "ps_38f3e493_4b4b89ac1d4568875f28f5b50d2bc1041a43714a",
    "ps_3cc9b547_99e49795ad7649086e51fcf2726a05df42cc17d3", "ps_3cdd1d6d_99e49795ad7649086e51fcf2726a05df42cc17d3",
    "ps_53e55947_fa7736829a5d060f2b886d7654fa0a57b9b959da", "ps_5a801869_4b4b89ac1d4568875f28f5b50d2bc1041a43714a",
    "ps_5d6b06cc_fa7736829a5d060f2b886d7654fa0a57b9b959da", "ps_6c818341_a2248a63337e691a2cb3a78ba45cd146c8431100",
    "ps_6d780d3b_09294cb027c6533290aba4a0ddbac736ab3dd05e", "ps_6f592ea3_883a5585e9d5244a6edd204127f5273fe7a69b63",
    "ps_6fee5571_4b4b89ac1d4568875f28f5b50d2bc1041a43714a", "ps_7dc4725f_4b4b89ac1d4568875f28f5b50d2bc1041a43714a",
    "ps_83823230_09294cb027c6533290aba4a0ddbac736ab3dd05e", "ps_85b0867d_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_8bb6a5c7_09294cb027c6533290aba4a0ddbac736ab3dd05e", "ps_8f97b5ba_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_911d9a29_99e49795ad7649086e51fcf2726a05df42cc17d3", "ps_92b21052_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_97b3fe4a_fa7736829a5d060f2b886d7654fa0a57b9b959da", "ps_9af41f35_4b4b89ac1d4568875f28f5b50d2bc1041a43714a",
    "ps_9bf1a241_4b4b89ac1d4568875f28f5b50d2bc1041a43714a", "ps_a1f9f591_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_a4142178_883a5585e9d5244a6edd204127f5273fe7a69b63", "ps_a654a85f_883a5585e9d5244a6edd204127f5273fe7a69b63",
    "ps_a886a432_4b4b89ac1d4568875f28f5b50d2bc1041a43714a", "ps_b1371eb6_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_b8e23131_abda47a34c8c5c6f7926d4d67172dbcee1165770", "ps_cdc04892_4b4b89ac1d4568875f28f5b50d2bc1041a43714a",
    "ps_dc85e420_09294cb027c6533290aba4a0ddbac736ab3dd05e", "ps_dd4311d2_99e49795ad7649086e51fcf2726a05df42cc17d3",
    "ps_dea74896_4b4b89ac1d4568875f28f5b50d2bc1041a43714a", "ps_f1862996_09294cb027c6533290aba4a0ddbac736ab3dd05e",
    "ps_ff2cb12d_09294cb027c6533290aba4a0ddbac736ab3dd05e"};

enum { fitsMany = sizeof fitsUsual / sizeof *fitsUsual, fitsLength = 3 + 8 + 1 + 40 };

static _Atomic BOOL fitsSeen[fitsMany];
static _Atomic int fitsFound, fitsMade;

static void fitsTell(int round) { // every five minutes, until all are there
  static int before = -1;
  int found = atomic_load(&fitsFound);
  if (found != before) {
    before = found;
    note("fits: %d of %d usual shaders, %d in all, after %d minutes\n", found, fitsMany, atomic_load(&fitsMade),
         5 * round);
    char list[fitsMany * 12 + 1];
    size_t n = 0;
    list[0] = 0;
    for (int i = 0; i < fitsMany; i++)
      if (!atomic_load(&fitsSeen[i])) n += snprintf(list + n, sizeof list - n, " %.11s", fitsUsual[i]);
    if (n) note("fits: without%s\n", list);
  }
  if (found < fitsMany && round < FITS_ROUNDS)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * FITS_MINUTE * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ fitsTell(round + 1); });
}

// A Metal library with one shader, as DXMT makes them. Its name stands in plain bytes before the code. Called by
// several threads at once.
static void fitsLibrary(dispatch_data_t data) {
  const void *bytes = NULL;
  size_t n = 0;
  uint64_t code = 0;
  dispatch_data_t whole = dispatch_data_create_map(data, &bytes, &n);
  if (!whole) return;
  const char *b = bytes;
  if (b && n > 96 && !memcmp(b, "MTLB", 4)) memcpy(&code, b + 72, 8);
  const char *name = code && code <= n ? memmem(b, code, "NAME", 4) : NULL;
  if (name && b + code - name > 6 + fitsLength && !name[6 + fitsLength])
    for (int i = 0; i < fitsMany; i++)
      if (!memcmp(name + 6, fitsUsual[i], fitsLength)) {
        if (!atomic_exchange(&fitsSeen[i], YES)) atomic_fetch_add(&fitsFound, 1);
        break;
      }
  dispatch_release(whole);
  int made = atomic_fetch_add(&fitsMade, 1) + 1;
  if (made == FITS_DRAWS) note("fits: the game draws\n");
  if (made == FITS_WORLD)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * FITS_MINUTE * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ fitsTell(1); });
}
