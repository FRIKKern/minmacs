// Foundation-only fixtures. The HUD needs no running daemon, window or real disk.
#import "UI/MMObservatory.h"
#include <math.h>
#include <stdio.h>

static unsigned failures;
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "observatory.m:%d: %s\n", __LINE__, #expr); failures++; } } while (0)
#define TEXT(actual, expected) CHECK([(actual) isEqualToString:(expected)])
#define NEAR(actual, expected) CHECK(fabs((actual) - (expected)) < 0.005)

static void MMCheckColors(void) {
    // Read across each appearance independently of the production palette's row order.
    const MMHUDToken tokens[] = {
        MMHUDGlass, MMHUDStage, MMHUDDock, MMHUDInk, MMHUDSub, MMHUDGreen, MMHUDGlow, MMHUDOn,
        MMHUDBlue, MMHUDRed, MMHUDNut, MMHUDMinEdge
    };
    const uint32_t expected[][MMHUDTokenCount] = {
        [MMHUDLight] = {0xFAFDFB, 0xFFFFFF, 0xF6F6F6, 0x09090B, 0x525955, 0x15804E,
                        0xF58A1F, 0x1A0F00, 0x0053D6, 0xB42222, 0xDDBC91, 0x775332},
        [MMHUDDark] = {0x151A17, 0x1F2421, 0x101411, 0xF2F2F2, 0xB9C1BB, 0x3FCF8E,
                       0xFF9F45, 0x1A0F00, 0x8BB8FF, 0xFF9090, 0xDDBC91, 0xF6DBAC},
        [MMHUDHighContrastLight] = {0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0x000000, 0x282828, 0x00492B,
                                    0xB84A00, 0xFFFFFF, 0x003EA8, 0x810000, 0xDDBC91, 0x000000},
        [MMHUDHighContrastDark] = {0x000000, 0x000000, 0x000000, 0xFFFFFF, 0xE5E5E5, 0x98FFD0,
                                   0xFFB46B, 0x000000, 0x9CC0FF, 0xFFAAAA, 0xDDBC91, 0xFFFFFF}
    };
    _Static_assert(sizeof tokens / sizeof *tokens == MMHUDTokenCount, "cover every token");
    _Static_assert(sizeof expected / sizeof *expected == MMHUDModeCount, "cover every mode");
    for (NSUInteger mode = 0; mode < MMHUDModeCount; mode++) {
        for (NSUInteger i = 0; i < MMHUDTokenCount; i++) {
            if (MMHUDEvergreen[tokens[i]][mode] != expected[mode][i]) {
                fprintf(stderr, "Evergreen mode %lu, token %lu\n", mode, tokens[i]);
                failures++;
            }
        }
    }
}

static void MMCheckGeometry(void) {
    CHECK(NSEqualSizes(MMHUDPanelSize, NSMakeSize(1020, 728)));
    CHECK(NSEqualSizes(MMHUDZoomSize, NSMakeSize(380, 56)));
    const struct { CGFloat width; MMHUDLayout layout; CGFloat side, stage; } cases[] = {
        {1280, MMHUDThreeColumns, 288, 380}, {1020, MMHUDThreeColumns, 288, 380},
        {1019, MMHUDFlexibleSides, 287.5, 380}, {960, MMHUDFlexibleSides, 258, 380},
        {959, MMHUDTabbedSides, 531, 380}, {740, MMHUDTabbedSides, 312, 380},
        {739, MMHUDSingleWithBack, 0, 707}, {0, MMHUDSingleWithBack, 0, 0}
    };
    for (NSUInteger i = 0; i < sizeof cases / sizeof *cases; i++) {
        MMHUDColumns c = MMHUDColumnsForWidth(cases[i].width);
        CHECK(c.layout == cases[i].layout && c.sideWidth == cases[i].side && c.stageWidth == cases[i].stage);
    }

    const uint64_t gib = 1024; // pulse disk fields are MiB
    MMHUDDisk d = MMHUDHorizon(953869, 41 * gib, 8 * gib);
    CHECK(d.valid && !d.underPressure && d.thresholdMiB == 20 * gib);
    CHECK(d.horizon.width == 988 && d.zoom.width == 380);
    NEAR(d.zoom.freeWidth, 173.95);
    NEAR(d.zoom.reclaimWidth, 33.94);
    NEAR(d.zoom.pressureWidth, 84.85);
    CHECK(d.zoom.freeWidth == 4 * d.horizon.freeWidth);
    CHECK(d.zoom.reclaimWidth == 4 * d.horizon.reclaimWidth);
    CHECK(d.zoom.pressureWidth == 4 * d.horizon.pressureWidth);
    CHECK(MMHUDHorizon(953869, 20 * gib, 0).underPressure);
    CHECK(!MMHUDHorizon(953869, 20 * gib + 1, 0).underPressure);
    d = MMHUDHorizon(100 * gib, 10 * gib, 0);
    CHECK(d.thresholdMiB == 10 * gib && d.underPressure);
    CHECK(!MMHUDHorizon(100 * gib, 10 * gib + 1, 0).underPressure);
    d = MMHUDHorizon(200 * gib + 1, 16 * gib, 0);
    NEAR(d.thresholdMiB, 16384.08);
    CHECK(d.underPressure && !MMHUDHorizon(200 * gib + 1, 16 * gib + 1, 0).underPressure);
    d = MMHUDHorizon(200 * gib, 18 * gib, 20 * gib);
    NEAR(d.zoom.freeWidth, 355.68);
    NEAR(d.zoom.reclaimWidth, 24.32); // crop left of free space
    d = MMHUDHorizon(8 * gib, 8 * gib, UINT64_MAX);
    CHECK(d.horizon.pressureWidth == 988 && d.zoom.pressureWidth == 380);
    CHECK(d.zoom.freeWidth == 380 && !d.zoom.reclaimWidth && !d.horizon.reclaimWidth);
    CHECK(!MMHUDHorizon(0, 0, 0).valid && !MMHUDHorizon(100, 101, 0).valid);
    CHECK(MMHUDHorizon(100, 0, 0).underPressure);
}

static void MMCheckStatus(void) {
    TEXT(MMHUDPhaseLabel(MMHUDResolvePhase(YES, YES, YES, YES)), @"▲ Under press");
    TEXT(MMHUDPhaseLabel(MMHUDResolvePhase(NO, YES, YES, YES)), @"◈ Høy takt");
    TEXT(MMHUDPhaseLabel(MMHUDResolvePhase(NO, NO, YES, YES)), @"○ Hviler");
    TEXT(MMHUDPhaseLabel(MMHUDResolvePhase(NO, NO, NO, YES)), @"● Rolig");
    TEXT(MMHUDPhaseLabel(MMHUDResolvePhase(NO, NO, NO, NO)), @"Fase ukjent");
    CHECK(MMHUDResolvePhase(YES, NO, NO, NO) == MMHUDPressure);

    MMHUDFreshness fresh = MMHUDAges(15, 884, NO);
    CHECK(fresh.pulse == MMHUDCurrent && !fresh.estimateStale && MMHUDCanReview(fresh, YES));
    TEXT(MMHUDPulseNotice(fresh), @"");
    TEXT(MMHUDEstimateNotice(fresh), @"");
    CHECK(!MMHUDCanReview(fresh, NO));
    MMHUDFreshness old = MMHUDAges(16, 0, NO);
    CHECK(old.pulse == MMHUDReadOnly && !old.estimateStale && !MMHUDCanReview(old, YES));
    TEXT(MMHUDPulseNotice(old), @"16 s siden");
    old = MMHUDAges(60, 840, NO);
    CHECK(old.pulse == MMHUDReadOnly && old.estimateStale && !MMHUDCanReview(old, YES));
    TEXT(MMHUDPulseNotice(old), @"60 s siden");
    old = MMHUDAges(61, 0, NO);
    CHECK(old.pulse == MMHUDUnavailable && !MMHUDCanReview(old, YES));
    TEXT(MMHUDPulseNotice(old), @"Sensor utilgjengelig");
    MMHUDFreshness stale[] = {MMHUDAges(15, 885, NO), MMHUDAges(0, 900, NO), MMHUDAges(0, 0, YES),
                              MMHUDAges(1, UINT64_MAX, NO), MMHUDAges(UINT64_MAX, 1, NO)};
    for (NSUInteger i = 0; i < sizeof stale / sizeof *stale; i++) {
        CHECK(stale[i].estimateStale && !MMHUDCanReview(stale[i], YES));
        TEXT(MMHUDEstimateNotice(stale[i]), @"Må oppdateres");
        CHECK(MMMinnieMoodFor(stale[i], YES, NO) == MMMinnieResting);
    }
}

static void MMCheckNumbers(void) {
    const int64_t mib = 1LL << 20, gib = 1LL << 30;
    TEXT(MMHUDBytes(-1, NO), @"Ukjent");
    TEXT(MMHUDBytes(-1, YES), @"Ukjent");
    TEXT(MMHUDBytes(0, NO), @"0 GiB");
    TEXT(MMHUDBytes(0, YES), @"0 GiB");
    TEXT(MMHUDBytes(1, NO), @"under 1 MiB");
    TEXT(MMHUDBytes(mib - 1, YES), @"ca. under 1 MiB");
    TEXT(MMHUDBytes(mib, NO), @"1 MiB");
    TEXT(MMHUDBytes(3 * mib / 2, YES), @"ca. 2 MiB");
    // Unit and decimals follow the rounded value: no 1024 MiB and no 10,00 GiB.
    TEXT(MMHUDBytes(gib - mib / 2 - 1, NO), @"1023 MiB");
    TEXT(MMHUDBytes(gib - mib / 2 - 1, YES), @"ca. 1023 MiB");
    TEXT(MMHUDBytes(gib - mib / 2, NO), @"1,00 GiB");
    TEXT(MMHUDBytes(gib - mib / 2, YES), @"ca. 1 GiB");
    TEXT(MMHUDBytes(gib - 1, NO), @"1,00 GiB");
    TEXT(MMHUDBytes(gib - 1, YES), @"ca. 1 GiB");
    TEXT(MMHUDBytes(gib, NO), @"1,00 GiB");
    TEXT(MMHUDBytes(5 * gib / 4, NO), @"1,25 GiB");
    TEXT(MMHUDBytes(5 * gib / 4, YES), @"ca. 1,3 GiB");
    TEXT(MMHUDBytes(8 * gib, YES), @"ca. 8 GiB");
    TEXT(MMHUDBytes(10 * gib - gib / 200 - 1, NO), @"9,99 GiB");
    TEXT(MMHUDBytes(10 * gib - gib / 200, NO), @"10 GiB");
    TEXT(MMHUDBytes(10239 * mib, NO), @"10 GiB");
    TEXT(MMHUDBytes(10 * gib - 1, NO), @"10 GiB");
    TEXT(MMHUDBytes(10 * gib - 1, YES), @"ca. 10 GiB");
    TEXT(MMHUDBytes(10 * gib, NO), @"10 GiB");
    TEXT(MMHUDBytes(41 * gib + gib / 2, NO), @"41,5 GiB");
    TEXT(MMHUDBytes(INT64_MAX, YES), @"ca. 8589934592 GiB");
}

static void MMCheckMinnie(void) {
    CHECK(NSEqualRects(MMMinnieDockSlot, NSMakeRect(20, 660, 48, 48)));
    CHECK(NSEqualPoints(MMMinnieBowlHit, NSMakePoint(61, 699)));
    CHECK(NSPointInRect(MMMinnieBowlHit, MMMinnieDockSlot));
    CHECK(MMMinnieStitches(36) == 18 && MMMinnieStitches(48) == 24 && MMMinnieStitches(240) == 24);
    CHECK(MMMinnieStitches(40) == 0);
    CHECK(MMMinnieGrowth(0) == MMMinniePuppy);
    CHECK(MMMinnieGrowth(1) == MMMinnieYoungPup && MMMinnieGrowth(2) == MMMinnieYoungPup);
    CHECK(MMMinnieGrowth(3) == MMMinnieAdolescent && MMMinnieGrowth(5) == MMMinnieAdolescent);
    CHECK(MMMinnieGrowth(6) == MMMinnieAdult && MMMinnieGrowth(9) == MMMinnieAdult);
    CHECK(MMMinnieGrowth(10) == MMMinnieMaster && MMMinnieGrowth(NSUIntegerMax) == MMMinnieMaster);
    CHECK(MMMinnieStageMarks[MMMinniePuppy] == (MMMinnieShortPaws | MMMinnieRoomyEvergreenCollar));
    CHECK(MMMinnieStageMarks[MMMinnieYoungPup] == MMMinnieTightCurl);
    CHECK(MMMinnieStageMarks[MMMinnieAdolescent] == MMMinnieBroaderChest);
    CHECK(MMMinnieStageMarks[MMMinnieAdult] == MMMinnieDoubleCurl);
    CHECK(MMMinnieStageMarks[MMMinnieMaster] == MMMinnieSilverSnout);
    MMHUDFreshness now = MMHUDAges(0, 0, NO);
    CHECK(MMMinnieMoodFor(now, YES, NO) == MMMinnieHungry);
    CHECK(MMMinnieMoodFor(now, NO, NO) == MMMinnieResting);
    CHECK(MMMinnieMoodFor(MMHUDAges(16, 0, NO), YES, NO) == MMMinnieResting);
    CHECK(MMMinnieMoodFor(MMHUDAges(61, 0, NO), YES, NO) == MMMinnieResting);
    CHECK(MMMinnieMoodFor(now, NO, YES) == MMMinnieJoyful && MMMinnieTongueRGB == 0xE5577A);
    CHECK(MMMinnieMoodFor(now, YES, YES) == MMMinnieJoyful);
}

int main(void) { @autoreleasepool {
    MMCheckColors();
    MMCheckGeometry();
    MMCheckStatus();
    MMCheckNumbers();
    MMCheckMinnie();
    return failures ? 1 : 0;
} }
