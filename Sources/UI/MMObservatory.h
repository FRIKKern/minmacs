// Quiet Observatory presentation values. No views, clocks, sampling or action authority.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSUInteger, MMHUDMode) {
    MMHUDLight, MMHUDDark, MMHUDHighContrastLight, MMHUDHighContrastDark, MMHUDModeCount
};
typedef NS_ENUM(NSUInteger, MMHUDToken) {
    MMHUDGlass, MMHUDStage, MMHUDDock, MMHUDInk, MMHUDSub, MMHUDGreen, MMHUDGlow,
    MMHUDOn, MMHUDBlue, MMHUDRed, MMHUDNut, MMHUDMinEdge, MMHUDTokenCount
};
/// Evergreen, opaque sRGB 0xRRGGBB. Indexed by token, then appearance.
extern const uint32_t MMHUDEvergreen[MMHUDTokenCount][MMHUDModeCount];

extern const NSSize MMHUDPanelSize;
extern const NSSize MMHUDZoomSize;
typedef NS_ENUM(NSUInteger, MMHUDLayout) {
    MMHUDThreeColumns, MMHUDFlexibleSides, MMHUDTabbedSides, MMHUDSingleWithBack
};
typedef struct {
    MMHUDLayout layout;
    CGFloat sideWidth, stageWidth; // One shared side for tabs. Single uses only stageWidth.
} MMHUDColumns;
MMHUDColumns MMHUDColumnsForWidth(CGFloat width);

typedef struct {
    CGFloat width, freeWidth, reclaimWidth, pressureWidth;
} MMHUDBar; // Free and pressure end at width. Reclaim ends at width - freeWidth.
typedef struct {
    BOOL valid, underPressure;
    double thresholdMiB;
    MMHUDBar horizon, zoom;
} MMHUDDisk;
/// A missing or inconsistent capacity/free pair gives an invalid, empty result.
MMHUDDisk MMHUDHorizon(uint64_t totalMiB, uint64_t freeMiB, uint64_t reclaimMiB);

typedef NS_ENUM(NSUInteger, MMHUDPhase) {
    MMHUDUnknown, MMHUDNormal, MMHUDIdle, MMHUDSprint, MMHUDPressure
};
MMHUDPhase MMHUDResolvePhase(BOOL pressure, BOOL sprint, BOOL idle, BOOL known);
NSString *MMHUDPhaseLabel(MMHUDPhase phase);

typedef NS_ENUM(NSUInteger, MMHUDPulse) {
    MMHUDUnavailable, MMHUDReadOnly, MMHUDCurrent
};
typedef struct {
    MMHUDPulse pulse;
    uint64_t pulseAgeSec;
    BOOL estimateStale;
} MMHUDFreshness;
/// Use UINT64_MAX for an unknown age. Freshness can gate presentation only.
MMHUDFreshness MMHUDAges(uint64_t pulseAgeSec, uint64_t reclaimAgeSec, BOOL reclaimDirty);
NSString *MMHUDPulseNotice(MMHUDFreshness freshness);
NSString *MMHUDEstimateNotice(MMHUDFreshness freshness);
BOOL MMHUDCanReview(MMHUDFreshness freshness, BOOL cleanable);

/// Negative means unknown. Estimates use at most one decimal even below 10 GiB.
/// Unit and decimals follow the rounded value, so no label reads 1024 MiB or 10,00 GiB.
NSString *MMHUDBytes(int64_t bytes, BOOL estimate);

extern const NSRect MMMinnieDockSlot;
extern const NSPoint MMMinnieBowlHit;
extern const uint32_t MMMinnieTongueRGB;
NSUInteger MMMinnieStitches(NSUInteger points); // square grid, zero for unsupported sizes

typedef NS_ENUM(NSUInteger, MMMinnieStage) {
    MMMinniePuppy, MMMinnieYoungPup, MMMinnieAdolescent, MMMinnieAdult, MMMinnieMaster
};
MMMinnieStage MMMinnieGrowth(NSUInteger completedRings);

/// Distinguishing stitches introduced at each stage.
typedef NS_OPTIONS(NSUInteger, MMMinnieMark) {
    MMMinnieShortPaws = 1 << 0, MMMinnieRoomyEvergreenCollar = 1 << 1,
    MMMinnieTightCurl = 1 << 2, MMMinnieBroaderChest = 1 << 3,
    MMMinnieDoubleCurl = 1 << 4, MMMinnieSilverSnout = 1 << 5
};
extern const MMMinnieMark MMMinnieStageMarks[MMMinnieMaster + 1];

typedef NS_ENUM(NSUInteger, MMMinnieMood) {
    MMMinnieResting, MMMinnieHungry, MMMinnieJoyful
};
/// Only the completed receipt gets the joyful pink tongue.
MMMinnieMood MMMinnieMoodFor(MMHUDFreshness freshness, BOOL cleanable, BOOL completedReceipt);
