#import "MMObservatory.h"

const uint32_t MMHUDEvergreen[MMHUDTokenCount][MMHUDModeCount] = {
    //                 Light     Dark      HC light  HC dark
    [MMHUDGlass]   = { 0xFAFDFB, 0x151A17, 0xFFFFFF, 0x000000 },
    [MMHUDStage]   = { 0xFFFFFF, 0x1F2421, 0xFFFFFF, 0x000000 },
    [MMHUDDock]    = { 0xF6F6F6, 0x101411, 0xFFFFFF, 0x000000 },
    [MMHUDInk]     = { 0x09090B, 0xF2F2F2, 0x000000, 0xFFFFFF },
    [MMHUDSub]     = { 0x525955, 0xB9C1BB, 0x282828, 0xE5E5E5 },
    [MMHUDGreen]   = { 0x15804E, 0x3FCF8E, 0x00492B, 0x98FFD0 },
    [MMHUDGlow]    = { 0xF58A1F, 0xFF9F45, 0xB84A00, 0xFFB46B },
    [MMHUDOn]      = { 0x1A0F00, 0x1A0F00, 0xFFFFFF, 0x000000 },
    [MMHUDBlue]    = { 0x0053D6, 0x8BB8FF, 0x003EA8, 0x9CC0FF },
    [MMHUDRed]     = { 0xB42222, 0xFF9090, 0x810000, 0xFFAAAA },
    [MMHUDNut]     = { 0xDDBC91, 0xDDBC91, 0xDDBC91, 0xDDBC91 },
    [MMHUDMinEdge] = { 0x775332, 0xF6DBAC, 0x000000, 0xFFFFFF },
};

const NSSize MMHUDPanelSize = {1020, 728};
const NSSize MMHUDZoomSize = {380, 56};

MMHUDColumns MMHUDColumnsForWidth(CGFloat width) {
    const CGFloat stage = MMHUDZoomSize.width, gap = 16;
    if (width >= MMHUDPanelSize.width) return (MMHUDColumns){MMHUDThreeColumns, 288, stage};
    if (width >= 960) return (MMHUDColumns){MMHUDFlexibleSides, (width - stage - 4 * gap) / 2, stage};
    if (width >= 740) return (MMHUDColumns){MMHUDTabbedSides, width - stage - 3 * gap, stage};
    return (MMHUDColumns){MMHUDSingleWithBack, 0, MAX(0, width - 2 * gap)};
}

static MMHUDBar MMHUDBarAtScale(CGFloat width, double scale, uint64_t freeMiB, uint64_t reclaimMiB, double threshold) {
    CGFloat freeWidth = MIN(width, freeMiB * scale);
    return (MMHUDBar){width, freeWidth, MIN(width - freeWidth, reclaimMiB * scale), MIN(width, threshold * scale)};
}

MMHUDDisk MMHUDHorizon(uint64_t totalMiB, uint64_t freeMiB, uint64_t reclaimMiB) {
    if (!totalMiB || freeMiB > totalMiB) return (MMHUDDisk){0};
    double threshold = MIN(20 * 1024, MAX(10 * 1024, 0.08 * totalMiB));
    const CGFloat width = MMHUDPanelSize.width - 32;
    double scale = width / totalMiB; // Zoom crops the right edge of the same bar, at four times its scale.
    return (MMHUDDisk){
        .valid = YES, .underPressure = freeMiB <= threshold, .thresholdMiB = threshold,
        .horizon = MMHUDBarAtScale(width, scale, freeMiB, reclaimMiB, threshold),
        .zoom = MMHUDBarAtScale(MMHUDZoomSize.width, 4 * scale, freeMiB, reclaimMiB, threshold)
    };
}

MMHUDPhase MMHUDResolvePhase(BOOL pressure, BOOL sprint, BOOL idle, BOOL known) {
    if (pressure) return MMHUDPressure;
    if (!known) return MMHUDUnknown;
    if (sprint) return MMHUDSprint;
    return idle ? MMHUDIdle : MMHUDNormal;
}

NSString *MMHUDPhaseLabel(MMHUDPhase phase) {
    switch (phase) {
        case MMHUDPressure: return @"▲ Under press";
        case MMHUDSprint:   return @"◈ Høy takt";
        case MMHUDIdle:     return @"○ Hviler";
        case MMHUDNormal:   return @"● Rolig";
        default:            return @"Fase ukjent";
    }
}

MMHUDFreshness MMHUDAges(uint64_t pulseAgeSec, uint64_t reclaimAgeSec, BOOL reclaimDirty) {
    MMHUDPulse pulse = pulseAgeSec <= 15 ? MMHUDCurrent : pulseAgeSec <= 60 ? MMHUDReadOnly : MMHUDUnavailable;
    // Compare before subtracting so unknown ages cannot wrap into the fresh range.
    BOOL stale = reclaimDirty || pulseAgeSec >= 900 || reclaimAgeSec >= 900 - pulseAgeSec;
    return (MMHUDFreshness){pulse, pulseAgeSec, stale};
}

NSString *MMHUDPulseNotice(MMHUDFreshness freshness) {
    switch (freshness.pulse) {
        case MMHUDCurrent: return @"";
        case MMHUDReadOnly: return [NSString stringWithFormat:@"%llu s siden", freshness.pulseAgeSec];
        default: return @"Sensor utilgjengelig";
    }
}

NSString *MMHUDEstimateNotice(MMHUDFreshness freshness) {
    return freshness.estimateStale ? @"Må oppdateres" : @"";
}

BOOL MMHUDCanReview(MMHUDFreshness freshness, BOOL cleanable) {
    return cleanable && freshness.pulse == MMHUDCurrent && !freshness.estimateStale;
}

// GiB in 1/scale steps, rounded half up. Round only the remainder so INT64_MAX cannot overflow.
static int64_t MMHUDGiBUnits(int64_t bytes, int64_t scale) {
    const int64_t gib = 1LL << 30;
    return bytes / gib * scale + (bytes % gib * scale + gib / 2) / gib;
}

NSString *MMHUDBytes(int64_t bytes, BOOL estimate) {
    const int64_t mib = 1LL << 20, gib = 1LL << 30;
    if (bytes < 0) return @"Ukjent";
    if (!bytes) return @"0 GiB";
    NSString *prefix = estimate ? @"ca. " : @"";
    if (bytes < mib) return [prefix stringByAppendingString:@"under 1 MiB"];
    // Pick unit and decimals from the rounded value, never the raw one: 1023.5 MiB reads
    // 1,00 GiB, not 1024 MiB, and 10239 MiB reads 10 GiB, not 10,00 GiB beside 10240's 10 GiB.
    if (bytes < gib - mib / 2) return [NSString stringWithFormat:@"%@%lld MiB", prefix, (bytes + mib / 2) / mib];

    // Keep the comma independent of the system locale.
    int64_t units = MMHUDGiBUnits(bytes, 100);
    BOOL hundredths = !estimate && units < 1000;
    int64_t scale = hundredths ? 100 : 10;
    if (!hundredths) units = MMHUDGiBUnits(bytes, scale);
    if (hundredths) return [NSString stringWithFormat:@"%lld,%02lld GiB", units / scale, units % scale];
    if (units % scale == 0) return [NSString stringWithFormat:@"%@%lld GiB", prefix, units / scale];
    return [NSString stringWithFormat:@"%@%lld,%lld GiB", prefix, units / scale, units % scale];
}

const NSRect MMMinnieDockSlot = {{20, 660}, {48, 48}};
const NSPoint MMMinnieBowlHit = {61, 699};
const uint32_t MMMinnieTongueRGB = 0xE5577A;

NSUInteger MMMinnieStitches(NSUInteger points) {
    if (points == 36) return 18;
    return points == 48 || points == 240 ? 24 : 0;
}

const MMMinnieMark MMMinnieStageMarks[MMMinnieMaster + 1] = {
    [MMMinniePuppy] = MMMinnieShortPaws | MMMinnieRoomyEvergreenCollar,
    [MMMinnieYoungPup] = MMMinnieTightCurl,
    [MMMinnieAdolescent] = MMMinnieBroaderChest,
    [MMMinnieAdult] = MMMinnieDoubleCurl,
    [MMMinnieMaster] = MMMinnieSilverSnout,
};

MMMinnieStage MMMinnieGrowth(NSUInteger completedRings) {
    if (completedRings >= 10) return MMMinnieMaster;
    if (completedRings >= 6) return MMMinnieAdult;
    if (completedRings >= 3) return MMMinnieAdolescent;
    return completedRings ? MMMinnieYoungPup : MMMinniePuppy;
}

MMMinnieMood MMMinnieMoodFor(MMHUDFreshness freshness, BOOL cleanable, BOOL completedReceipt) {
    if (completedReceipt) return MMMinnieJoyful;
    return MMHUDCanReview(freshness, cleanable) ? MMMinnieHungry : MMMinnieResting;
}
