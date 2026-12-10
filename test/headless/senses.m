#import <Foundation/Foundation.h>
#import "Core/Senses/MMDisplay.h"
#import "Core/Senses/MMPermissions.h"
#import "Core/Store/MMStore.h"

// This fixture covers permission replies without reading preferences or probing the system.
id MMPref(NSString *key) { abort(); }

static int passed, failed;

static void MMCheck(BOOL ok, const char *name) {
    if (ok) passed++;
    else { failed++; fprintf(stderr, "FAIL %s\n", name); }
}

static uint32_t displayCount, countCalls, listCalls;
static BOOL growOnce, neverStable, listError;

CGError CGGetOnlineDisplayList(uint32_t capacity, CGDirectDisplayID *ids, uint32_t *count) {
    if (listError) return kCGErrorFailure;
    if (!ids) {
        countCalls++;
        *count = displayCount;
        return kCGErrorSuccess;
    }
    listCalls++;
    if (growOnce && listCalls == 1) displayCount += 4;
    *count = neverStable ? capacity : MIN(capacity, displayCount);
    for (uint32_t i = 0; i < *count; i++) ids[i] = *count - i;
    return kCGErrorSuccess;
}

boolean_t CGDisplayIsBuiltin(CGDirectDisplayID d) { return d == 7; }
boolean_t CGDisplayIsAsleep(CGDirectDisplayID d) { return d == 8; }
boolean_t CGDisplayIsActive(CGDirectDisplayID d) { return d != 8 && d != 9; }
boolean_t CGDisplayIsMain(CGDirectDisplayID d) { return d == 7; }
CGDirectDisplayID CGDisplayMirrorsDisplay(CGDirectDisplayID d) { return d == 9 ? 7 : kCGNullDirectDisplay; }
uint32_t CGDisplayVendorNumber(CGDirectDisplayID d) { return d + 100; }
uint32_t CGDisplayModelNumber(CGDirectDisplayID d) { return d + 200; }
size_t CGDisplayPixelsWide(CGDirectDisplayID d) { return d == 10 ? SIZE_MAX : 1920; }
size_t CGDisplayPixelsHigh(CGDirectDisplayID d) { return 1080; }

static void MMCheckDisplays(void) {
    displayCount = 40;
    growOnce = YES;
    NSArray<MMDisplay *> *displays = MMDisplaysNow();
    MMCheck(countCalls == 2 && listCalls == 2 && displays.count == 44, "retry after a display joins a full reply");
    MMCheck(displays.firstObject.displayID == 7 && displays[1].displayID == 1 &&
            displays.lastObject.displayID == 44, "built-in first, then sorted ids");
    MMDisplay *sleeping = displays[7], *mirror = displays[8];
    MMCheck(sleeping.displayID == 8 && sleeping.asleep && !sleeping.width && !sleeping.height, "sleeping dimensions");
    MMCheck(mirror.displayID == 9 && mirror.mirrored && !mirror.active, "hardware mirror fields");
    MMCheck(!displays[9].width && !displays[9].height, "dimension overflow");
    MMCheck([displays.firstObject.json[@"vendor"] isEqual:@107] && displays.firstObject.main, "main display metadata");
    MMCheck(!MMDisplayStateFrom(@[mirror], NO, NO, NO).canCapture, "inactive mirror cannot capture");
    MMCheck([MMDisplayActiveWord(MMDisplayStateFrom(@[sleeping], NO, NO, NO)) isEqual:@"asleep"], "asleep state");
    MMCheck(MMDisplayStateFrom(@[displays.firstObject], NO, NO, YES).builtinLit, "lid open");
    MMCheck(!MMDisplayStateFrom(@[displays.firstObject], YES, NO, NO).canCapture, "lid closed");
    MMCheck(MMDisplayStateFrom(@[displays.firstObject], YES, YES, NO).canCapture, "lid override leaves screen on");
    MMCheck(!MMDisplayStateFrom(@[displays.firstObject], YES, YES, YES).canCapture, "lid override with screen off");
    MMCheck([MMDisplayActiveWord(MMDisplayStateFrom(@[displays[1], displays[0]], NO, NO, NO)) isEqual:@"external"],
            "external display takes precedence");

    displayCount = 0;
    MMCheck(MMDisplaysNow() != nil && MMDisplaysNow().count == 0, "empty display reply is known");
    listError = YES;
    MMCheck([MMDisplayActiveWord(MMDisplayStateFrom(MMDisplaysNow(), NO, NO, NO)) isEqual:@"unknown"], "display read error");
    listError = NO;
    neverStable = YES;
    unsigned before = listCalls;
    MMCheck(MMDisplaysNow() == nil && listCalls - before == 3, "bounded retry for a changing list");
    neverStable = NO;

    NSMutableDictionary *row = [@{@"displayID": @2, @"asleep": @YES, @"width": @1234, @"unknown": @3} mutableCopy];
    NSArray *fixture = @[NSNull.null, row, @{@"displayID": @1, @"active": NSNull.null}, @{@"displayID": @1, @"vendor": @6}];
    MMUseDisplays(fixture);
    row[@"displayID"] = @99;
    displays = MMDisplaysNow();
    MMCheck(displays.count == 3 && displays.lastObject.displayID == 2, "fixture skips invalid rows and snapshots mutable input");
    MMCheck(!displays.firstObject.active && displays.lastObject.width == 0, "fixture ignores malformed fields and zeroes sleeping size");
    MMUseDisplays(@[]);
    MMCheck(MMDisplaysNow() != nil && MMDisplaysNow().count == 0, "empty fixture overrides enumeration");
}

static void MMCheckDock(void) {
    CGRect frames[] = {CGRectMake(0, 0, 1728, 1117), CGRectMake(-1920, -100, 1920, 1080)};
    CGRect visible[] = {CGRectMake(0, 0, 1728, 1080), CGRectMake(-1919.6, -99.6, 1900.2, 1000.2)};
    CGSize panel = CGSizeMake(420, 700);
    MMDock right = MMDockPlace(panel, 700, YES, CGRectMake(200, 220, 715, 760), frames, visible, 2, 10);
    MMCheck(right.side == MMDockRight && CGRectEqualToRect(right.frame, CGRectMake(925, 220, 420, 760)), "right docking and top alignment");
    MMDock left = MMDockPlace(panel, 700, YES, CGRectMake(993, 220, 715, 760), frames, visible, 2, 10);
    MMCheck(left.side == MMDockLeft && CGRectEqualToRect(left.frame, CGRectMake(563, 220, 420, 760)), "left docking");
    MMDock straddles = MMDockPlace(panel, 700, YES, CGRectMake(-600, 100, 650, 200), frames, visible, 2, 10);
    MMCheck(straddles.screen == 1 && CGRectContainsRect(visible[1], straddles.frame), "largest overlap on a negative-origin screen");
    MMDock wide = MMDockPlace(CGSizeMake(2400, 1300), 1300, YES, CGRectMake(-1800, -90, 1700, 800), frames, visible, 2, 10);
    MMCheck(wide.side == MMDockOver && CGRectEqualToRect(wide.frame, visible[1]), "oversized dock fits fractional visible bounds");
    MMDock centered = MMDockPlace(CGSizeMake(2200, 1200), 700, NO, CGRectNull, frames, visible, 2, 10);
    MMCheck(centered.side == MMDockCentered && CGRectEqualToRect(centered.frame, visible[0]), "oversized centered panel fits");
    visible[0] = CGRectNull;
    MMDock invalid = MMDockPlace(panel, 700, YES, CGRectMake(NAN, 0, 700, 600), frames, visible, 2, 10);
    MMCheck(invalid.screen == 1 && invalid.side == MMDockCentered && CGRectContainsRect(visible[1], invalid.frame), "invalid settings or screen is skipped");
    MMCheck(CGRectEqualToRect(MMDockPlace(panel, 700, YES, CGRectZero, NULL, NULL, 2, 10).frame, CGRectMake(0, 0, 420, 700)),
            "missing screens preserve default frame");
    MMCheck(CGRectEqualToRect(MMDockFromCG(CGRectMake(200, 240, 715, 760), 1117), CGRectMake(200, 117, 715, 760)),
            "CoreGraphics coordinates convert");
    MMCheck(CGRectIsNull(MMDockFromCG(CGRectMake(0, 0, 2, 2), NAN)), "invalid primary height");
}

static MMNoteSettings MMNotes(void) {
    return (MMNoteSettings){MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchOn, MMNoteSwitchOn};
}

static void MMCheckPermissionState(void) {
    MMPermStatus *disk = MMPermFromFullDisk(1, NO);
    MMPermStatus *notes = MMPermFromNotes(MMNotes());
    MMCheck(MMPermFromFullDisk(2, YES).state == MMPermUnknown, "unrecognized disk reply");
    MMCheck(MMPermFromFullDisk(0, YES).state == MMPermAddedOff, "refused disk after drop");
    MMNoteSettings settings = MMNotes();
    settings.auth = (MMNoteAuth)99;
    MMCheck(MMPermFromNotes(settings).state == MMPermUnknown, "unrecognized authorization");
    settings = MMNotes();
    settings.lockScreen = (MMNoteSwitch)99;
    MMCheck(MMPermFromNotes(settings).state == MMPermUnknown, "unrecognized switch");
    settings = (MMNoteSettings){MMNoteAuthAuthorized, MMNoteStyleNone, MMNoteSwitchOff, MMNoteSwitchOff};
    MMCheck([MMPermFromNotes(settings).offSpots isEqual:@[MMNoteSpotStyle, MMNoteSpotCenter, MMNoteSpotLockScreen]], "disabled spots in order");
    settings = (MMNoteSettings){MMNoteAuthAuthorized, MMNoteStyleAlert, MMNoteSwitchNotSupported, MMNoteSwitchNotSupported};
    MMCheck(MMPermFromNotes(settings).state == MMPermGranted, "unsupported notification spots");
    MMAutoTarget *yes = [MMAutoTarget target:@"chrome" name:@"Chrome" answer:MMAutoGranted];
    MMAutoTarget *unknown = [MMAutoTarget target:@"safari" name:@"Safari" answer:MMAutoUnknown];
    MMCheck(MMPermFromAutomation(@[yes, unknown]).state == MMPermUnknown, "partial automation reply");
    unknown.answer = MMAutoNotRunning;
    MMCheck(MMPermFromAutomation(@[yes, unknown]).state == MMPermGranted, "stopped browser is ignored");
    unknown.answer = MMAutoDenied;
    MMCheck([MMPermFromAutomation(@[yes, unknown]).deniedBy isEqual:@[@"Safari"]], "denied browser is named");
    MMCheck(!MMPermRequiredDone(@[disk, disk]), "duplicate cannot stand in for required permission");
    MMCheck(MMPermRequiredDone(@[disk, notes, MMPermFromAutomation(@[])]), "both required permissions");
    MMCheck(![MMPermPaneURL(MMPermNotifications, @"com.example&id=other") containsString:@"?"], "malformed bundle id cannot add URL parameters");
    MMCheck([MMPermPaneURL(MMPermNotifications, @"com.example") hasSuffix:@"?id=com.example"], "notification URL for a bundle");

    MMPermTrack *track = [MMPermTrack new];
    MMPermStatus *changing = MMPermFromFullDisk(0, NO);
    MMCheck([track take:@[changing]].count == 0, "first observation");
    changing.state = MMPermGranted;
    MMCheck([[track take:@[changing]] isEqual:@[MMPermFullDisk]], "prior observation survives status mutation");
    changing.state = MMPermUnknown;
    [track take:@[changing]];
    MMCheck([track.lost isEqual:@[MMPermFullDisk]], "grant loss survives status mutation");
}

int main(void) {
    @autoreleasepool {
        MMCheckDisplays();
        MMCheckDock();
        MMCheckPermissionState();
        printf("Senses: %d passed / %d failed\n", passed, failed);
        return failed != 0;
    }
}
