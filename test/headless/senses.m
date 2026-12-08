#import <Foundation/Foundation.h>
#import "Core/Senses/MMDisplay.h"
#import "Core/Senses/MMPermissions.h"
#include <stdatomic.h>
#include <sys/stat.h>
#include <unistd.h>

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

@interface MMFixtureProbe : NSObject <MMPermProbe>
@property NSInteger disk, diskCalls;
@property BOOL waits;
@property (copy) void (^notificationReply)(MMNoteSettings);
@end

@implementation MMFixtureProbe
- (NSInteger)fullDiskAccess { self.diskCalls++; return self.disk; }
- (void)notificationSettings:(void (^)(MMNoteSettings))done {
    if (self.waits) self.notificationReply = done;
    else {
        done(MMNotes());
        done((MMNoteSettings){0});
    }
}
- (NSArray<MMAutoTarget *> *)automation { return @[]; }
- (BOOL)settingsWindow:(CGRect *)frame { abort(); }
@end

static NSDictionary *MMWindow(NSNumber *pid, CGRect rect) {
    return @{(__bridge NSString *)kCGWindowOwnerPID: pid, (__bridge NSString *)kCGWindowLayer: @0,
             (__bridge NSString *)kCGWindowAlpha: @1,
             (__bridge NSString *)kCGWindowBounds: CFBridgingRelease(CGRectCreateDictionaryRepresentation(rect))};
}

static void MMCheckProbes(NSString *root) {
    NSString *file = [root stringByAppendingPathComponent:@"file"];
    NSString *pipe = [root stringByAppendingPathComponent:@"fifo"];
    NSString *link = [root stringByAppendingPathComponent:@"symlink"];
    MMCheck([@"fixture" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL] &&
            mkfifo(pipe.fileSystemRepresentation, 0600) == 0 &&
            symlink(file.fileSystemRepresentation, link.fileSystemRepresentation) == 0, "disk fixtures created");
    MMCheck(MMProbeDiskPaths(@[root, pipe, link, [root stringByAppendingPathComponent:@"missing"]]) == -1, "nonregular disk paths never grant");
    MMCheck(MMProbeDiskPaths(@[pipe, file]) == 1, "regular disk file grants");

    CGRect expected = CGRectMake(-300, 50, 900, 400), out = CGRectZero;
    NSMutableDictionary *bad = [MMWindow(@42, CGRectMake(0, 0, 2000, 2000)) mutableCopy];
    [bad removeObjectForKey:(__bridge NSString *)kCGWindowLayer];
    NSMutableDictionary *badBounds = [bad mutableCopy];
    badBounds[(__bridge NSString *)kCGWindowLayer] = @0;
    badBounds[(__bridge NSString *)kCGWindowBounds] = @{@"X": @"bad", @"Y": @0, @"Width": @2000, @"Height": @2000};
    NSMutableDictionary *badAlpha = [MMWindow(@42, CGRectMake(0, 0, 2000, 2000)) mutableCopy];
    badAlpha[(__bridge NSString *)kCGWindowAlpha] = @(NAN);
    MMCheck(MMFindSettingsWindow(@[NSNull.null, bad, badBounds, badAlpha, MMWindow(@43, CGRectMake(0, 0, 3000, 3000)),
                                  MMWindow(@42, CGRectMake(0, 0, 400, 300)), MMWindow(@42, expected)], 42, &out) &&
            CGRectEqualToRect(out, expected), "largest valid Settings window of the right process");
    MMCheck(!MMFindSettingsWindow(@[bad, badBounds], 42, &out) && CGRectEqualToRect(out, expected), "no window leaves output alone");

    MMFixtureProbe *probe = [MMFixtureProbe new];
    probe.disk = 1;
    MMUsePermProbe(probe);
    dispatch_apply(12, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) { (void)MMPermFullDiskQuick(); });
    MMCheck(probe.diskCalls == 1 && MMPermFullDiskQuick() == 1, "concurrent disk reads share cache");
    probe = [MMFixtureProbe new];
    probe.disk = 0;
    MMUsePermProbe(probe);
    MMCheck(MMPermFullDiskQuick() == 0 && probe.diskCalls == 1, "probe replacement clears the cache");

    __block _Atomic int replies = 0;
    __block NSArray<MMPermStatus *> *result;
    MMPermReadAll(probe, YES, ^(NSArray<MMPermStatus *> *statuses) { result = statuses; atomic_fetch_add(&replies, 1); });
    MMCheck(atomic_load(&replies) == 1 && [[result valueForKey:@"permID"] isEqual:MMPermIDs()] &&
            result[0].state == MMPermAddedOff && result[1].state == MMPermGranted, "read order and duplicate callback");
    probe.waits = YES;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block MMPermState note = MMPermGranted;
    MMPermReadAll(probe, NO, ^(NSArray<MMPermStatus *> *statuses) {
        note = statuses[1].state;
        atomic_fetch_add(&replies, 1);
        dispatch_semaphore_signal(done);
    });
    MMCheck(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0 &&
            note == MMPermUnknown && atomic_load(&replies) == 2, "notification timeout completes as unknown");
    probe.notificationReply(MMNotes());
    MMCheck(atomic_load(&replies) == 2, "late callback is ignored");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        MMCheckDisplays();
        MMCheckDock();
        MMCheckPermissionState();
        MMCheckProbes(@(argv[1]));
        printf("Senses: %d passed / %d failed\n", passed, failed);
        return failed != 0;
    }
}
