// The permissions onboarding's checks, test/perms.sh. Built with all of Core, Sources/UI and the panel's controller
// under -DMM_TESTS. The probe and the actor are fakes: nothing here asks macOS a question, reads a real permission,
// opens System Settings or shows a window. The panel is made headless and never put on screen.
//   perms <mode>    state | full-disk | words | dock | drag | controller | motion | elevated
// Each check is one line, CHECK<tab>name<tab>want<tab>got, and the last line is END.
#import <Cocoa/Cocoa.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#import "Core/Senses/MMPermissions.h"
#import "Core/MMExpert.h"
#import "Core/Store/MMStore.h"
#import "CLI/MMArgs.h"
#import "UI/Window/MMPermsUI.h"
#import "UI/Window/MMWindowModel.h"
#import "UI/MMSettings.h"
#import "Shell/MMPermsController.h"

static void T(NSString *name, NSString *want, NSString *got) { printf("CHECK\t%s\t%s\t%s\n", name.UTF8String, want.UTF8String, (got ?: @"(nil)").UTF8String); }
static NSString *YN(BOOL b) { return b ? @"yes" : @"no"; }
static void Spin(NSTimeInterval s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

static NSString *Word(MMPermStatus *s) {
    NSString *w = MMPermStateWord(s.state);
    return s.offSpots.count ? [NSString stringWithFormat:@"%@:%@", w, [s.offSpots componentsJoinedByString:@","]] : w;
}
static MMNoteSettings N(MMNoteAuth a, MMNoteStyle st, MMNoteSwitch c, MMNoteSwitch l) { return (MMNoteSettings){a, st, c, l}; }

#pragma mark The fakes

@interface FakeProbe : NSObject <MMPermProbe>
@property NSInteger disk, diskCalls, notesCalls, windowCalls;
@property MMNoteSettings notes;
@property (copy) NSArray<MMAutoTarget *> *autos;
@property BOOL found;
@property CGRect frame;
@end
@implementation FakeProbe
- (NSInteger)fullDiskAccess { @synchronized (self) { self.diskCalls++; return self.disk; } }
- (void)notificationSettings:(void (^)(MMNoteSettings))done {
    MMNoteSettings n;
    @synchronized (self) { self.notesCalls++; n = self.notes; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ done(n); });
}
- (NSArray<MMAutoTarget *> *)automation { @synchronized (self) { return self.autos ?: @[]; } }
- (BOOL)settingsWindow:(CGRect *)frame { @synchronized (self) { self.windowCalls++; if (self.found) *frame = self.frame; return self.found; } }
@end

@interface BlockingDiskProbe : FakeProbe
@property dispatch_semaphore_t entered, resume;
@end
@implementation BlockingDiskProbe
- (NSInteger)fullDiskAccess {
    NSInteger got = [super fullDiskAccess];
    if (self.resume) {
        dispatch_semaphore_signal(self.entered);
        dispatch_semaphore_wait(self.resume, DISPATCH_TIME_FOREVER);
    }
    return got;
}
@end

@interface FakeActor : NSObject <MMPermsActor>
@property NSMutableArray<NSString *> *did;
@end
@implementation FakeActor
- (instancetype)init { if ((self = [super init])) _did = [NSMutableArray new]; return self; }
- (void)openPane:(NSString *)url { [self.did addObject:[@"open " stringByAppendingString:url]]; }
- (void)askNotifications:(void (^)(void))done { [self.did addObject:@"ask notifications"]; dispatch_async(dispatch_get_main_queue(), done); }
- (void)askAutomation:(void (^)(void))done { [self.did addObject:@"ask automation"]; dispatch_async(dispatch_get_main_queue(), done); }
@end

#pragma mark state

static void State(void) {
    T(@"notifications: not asked yet is not in the list", @"notAdded", Word(MMPermFromNotes(N(MMNoteAuthNotDetermined, 0, 0, 0))));
    T(@"notifications: denied is in the list with Allow notifications off", @"addedOff:allow", Word(MMPermFromNotes(N(MMNoteAuthDenied, 1, 2, 2))));
    T(@"notifications: delivered quietly counts as Allow notifications off", @"addedOff:allow", Word(MMPermFromNotes(N(MMNoteAuthProvisional, 1, 2, 2))));
    T(@"notifications: allowed and shown everywhere is granted", @"granted", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchOn, MMNoteSwitchOn))));
    T(@"notifications: alerts count as a style", @"granted", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleAlert, MMNoteSwitchOn, MMNoteSwitchOn))));
    T(@"notifications: the Lock Screen off keeps it from granted", @"addedOff:lockScreen", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchOn, MMNoteSwitchOff))));
    T(@"notifications: Notification Center off", @"addedOff:center", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchOff, MMNoteSwitchOn))));
    T(@"notifications: alert style None", @"addedOff:style", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleNone, MMNoteSwitchOn, MMNoteSwitchOn))));
    T(@"notifications: every spot off, in System Settings' order", @"addedOff:style,center,lockScreen", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleNone, MMNoteSwitchOff, MMNoteSwitchOff))));
    T(@"notifications: a spot macOS does not support never counts as off", @"granted", Word(MMPermFromNotes(N(MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchNotSupported, MMNoteSwitchNotSupported))));
    T(@"notifications: unreadable is unknown, never granted", @"unknown", Word(MMPermFromNotes(N(MMNoteAuthUnknown, 0, 0, 0))));
    T(@"full disk: the guarded open succeeds: granted", @"granted", Word(MMPermFromFullDisk(1, NO)));
    T(@"full disk: refused and no drop seen: not added", @"notAdded", Word(MMPermFromFullDisk(0, NO)));
    T(@"full disk: refused after System Settings took the drop: in the list, off", @"addedOff", Word(MMPermFromFullDisk(0, YES)));
    T(@"full disk: a drop never makes it granted", @"granted notAdded", [NSString stringWithFormat:@"%@ %@", Word(MMPermFromFullDisk(1, YES)), Word(MMPermFromFullDisk(0, NO))]);
    T(@"full disk: nothing to probe is unknown", @"unknown", Word(MMPermFromFullDisk(-1, YES)));
    T(@"automation: the Grant request excludes Safari", @"no", YN([MMAutoBrowsers() containsObject:@"com.apple.Safari"]));
    MMAutoTarget *chrome = [MMAutoTarget target:@"com.google.Chrome" name:@"Google Chrome" answer:MMAutoGranted];
    MMAutoTarget *brave = [MMAutoTarget target:@"com.brave.Browser" name:@"Brave Browser" answer:MMAutoWouldAsk];
    T(@"automation: no browser runs: unknown", @"unknown", Word(MMPermFromAutomation(@[])));
    T(@"automation: every running browser allows: granted", @"granted", Word(MMPermFromAutomation(@[chrome])));
    MMPermStatus *wait = MMPermFromAutomation(@[chrome, brave]);
    T(@"automation: one still to ask: not added, naming it", @"notAdded Brave Browser", [NSString stringWithFormat:@"%@ %@", Word(wait), [wait.waitingOn componentsJoinedByString:@","]]);
    brave.answer = MMAutoDenied;
    MMPermStatus *denied = MMPermFromAutomation(@[chrome, brave]);
    T(@"automation: one said no: in the list, off, naming it", @"addedOff Brave Browser", [NSString stringWithFormat:@"%@ %@", Word(denied), [denied.deniedBy componentsJoinedByString:@","]]);
    brave.answer = MMAutoNotRunning;
    T(@"automation: a browser that does not run is not asked about", @"granted", Word(MMPermFromAutomation(@[chrome, brave])));

    MMPermStatus *d = MMPermFromFullDisk(0, NO), *n = MMPermFromNotes(N(MMNoteAuthNotDetermined, 0, 0, 0)), *a = MMPermFromAutomation(@[]);
    T(@"active: the first required row not granted", @"fullDisk", MMPermActive(@[d, n, a], nil));
    T(@"active: the person's pick while it is not granted", @"notifications", MMPermActive(@[d, n, a], @"notifications"));
    d = MMPermFromFullDisk(1, NO);
    T(@"active: a pick that is granted gives way to the next required one", @"notifications", MMPermActive(@[d, n, a], @"fullDisk"));
    n = MMPermFromNotes(N(MMNoteAuthAuthorized, 1, 2, 2));
    T(@"active: then the optional one", @"automation", MMPermActive(@[d, n, a], nil));
    T(@"required done: both required granted, the optional one waits", @"yes", YN(MMPermRequiredDone(@[d, n, a])));
    T(@"required done: not with one required off", @"no", YN(MMPermRequiredDone(@[MMPermFromFullDisk(0, YES), n, a])));
    T(@"active: none once every row is granted", @"(nil)", MMPermActive(@[d, n, MMPermFromAutomation(@[chrome])], nil));

    MMPermTrack *track = [MMPermTrack new];
    NSArray *off = @[MMPermFromFullDisk(0, NO), MMPermFromNotes(N(MMNoteAuthNotDetermined, 0, 0, 0))];
    NSArray *on = @[MMPermFromFullDisk(1, NO), MMPermFromNotes(N(MMNoteAuthNotDetermined, 0, 0, 0))];
    T(@"track: the first read flips nothing, even what is granted", @"", [[track take:on] componentsJoinedByString:@","]);
    [track take:off];
    T(@"track: that read lost Full Disk Access", @"fullDisk", [track.lost componentsJoinedByString:@","]);
    T(@"track: granted again flips it, once", @"fullDisk|", [NSString stringWithFormat:@"%@|%@", [[track take:on] componentsJoinedByString:@","], [[track take:on] componentsJoinedByString:@","]]);
    NSDictionary *j = MMPermFromNotes(N(MMNoteAuthAuthorized, 1, 2, 1)).json;
    T(@"json: id, state, optional and the spots", @"notifications addedOff 0 lockScreen", [NSString stringWithFormat:@"%@ %@ %@ %@", j[@"id"], j[@"state"], j[@"optional"], [j[@"offSpots"] componentsJoinedByString:@","]]);
    T(@"panes: Full Disk Access, Automation, and MinMacs's own page in Notifications",
      @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles x-apple.systempreferences:com.apple.preference.security?Privacy_Automation x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=no.guerrilla.minmacs",
      [NSString stringWithFormat:@"%@ %@ %@", MMPermPaneURL(MMPermFullDisk, nil), MMPermPaneURL(MMPermAutomation, nil), MMPermPaneURL(MMPermNotifications, @"no.guerrilla.minmacs")]);
    T(@"order and kinds: Full Disk Access by drag, Automation optional", @"fullDisk,notifications,automation yes no no yes",
      [NSString stringWithFormat:@"%@ %@ %@ %@ %@", [MMPermIDs() componentsJoinedByString:@","], YN(MMPermByDrag(MMPermFullDisk)), YN(MMPermByDrag(MMPermNotifications)), YN(MMPermOptional(MMPermNotifications)), YN(MMPermOptional(MMPermAutomation))]);
}

#pragma mark Full Disk Access

static int OpenInterruptedOnce(const char *path, int flags, ...) {
    static BOOL interrupted;
    if (!interrupted) {
        interrupted = YES;
        errno = EINTR;
        return -1;
    }
    return open(path, flags);
}

static dispatch_time_t DiskDeadline(void) { return dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC); }

static void ConcurrentDiskReads(void) {
    BlockingDiskProbe *probe = [BlockingDiskProbe new];
    probe.disk = -1;
    probe.entered = dispatch_semaphore_create(0);
    probe.resume = dispatch_semaphore_create(0);
    MMUsePermProbe(probe);
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_group_t finished = dispatch_group_create();
    const NSUInteger readers = 12;
    for (NSUInteger i = 0; i < readers; i++) {
        dispatch_group_enter(finished);
        [NSThread detachNewThreadWithBlock:^{
            @autoreleasepool {
                (void)MMReadFullDiskQuick(^{ dispatch_semaphore_signal(entered); });
            }
            dispatch_group_leave(finished);
        }];
    }
    dispatch_time_t deadline = DiskDeadline();
    BOOL ready = dispatch_semaphore_wait(probe.entered, deadline) == 0;
    for (NSUInteger i = 0; ready && i < readers; i++) ready = dispatch_semaphore_wait(entered, deadline) == 0;
    for (NSUInteger i = 0; i < readers; i++) dispatch_semaphore_signal(probe.resume);
    BOOL done = dispatch_group_wait(finished, DiskDeadline()) == 0;
    T(@"twelve concurrent cache misses share one probe even when it returns unknown", @"yes yes 1",
      [NSString stringWithFormat:@"%@ %@ %ld", YN(ready), YN(done), (long)probe.diskCalls]);
}

static void FullDisk(void) {
    NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
    if (!home.length) { T(@"disk fixtures need a test home", @"yes", @"no"); return; }
    NSString *root = [home stringByAppendingPathComponent:[NSString stringWithFormat:@"disk-probe-%d", getpid()]];
    NSString *file = [root stringByAppendingPathComponent:@"file"];
    NSString *pipe = [root stringByAppendingPathComponent:@"fifo"];
    NSString *link = [root stringByAppendingPathComponent:@"symlink"];
    BOOL made = [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:NULL] &&
        [@"fixture" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL] &&
        mkfifo(pipe.fileSystemRepresentation, 0600) == 0 && symlink(file.fileSystemRepresentation, link.fileSystemRepresentation) == 0;
    T(@"disk probe fixtures created", @"yes", YN(made));
    if (!made) return;
    T(@"nonregular disk paths do not prove access", @"-1",
      @(MMProbeDiskPaths(@[root, pipe, link], open)).stringValue);
    T(@"the next disk path can prove access", @"1", @(MMProbeDiskPaths(@[pipe, file], open)).stringValue);
    T(@"the disk probe retries an interrupted open", @"1", @(MMProbeDiskPaths(@[file], OpenInterruptedOnce)).stringValue);

    ConcurrentDiskReads();
    BlockingDiskProbe *probe = [BlockingDiskProbe new];
    probe.disk = 1;
    MMUsePermProbe(probe);
    (void)MMPermFullDiskFresh();

    __block NSNumber *granted;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:MMPermFullDiskDidChange object:nil queue:nil
                                                               usingBlock:^(NSNotification *note) { granted = note.userInfo[MMPermFullDiskGrantedKey]; }];
    probe.disk = 2;
    probe.entered = dispatch_semaphore_create(0);
    probe.resume = dispatch_semaphore_create(0);
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    dispatch_group_t finished = dispatch_group_create();
    __block NSInteger fresh, cached;
    dispatch_group_async(finished, q, ^{ fresh = MMPermFullDiskFresh(); });
    BOOL reading = dispatch_semaphore_wait(probe.entered, DiskDeadline()) == 0;
    dispatch_semaphore_t quickDone = dispatch_semaphore_create(0);
    dispatch_group_async(finished, q, ^{
        cached = MMPermProbeNow() == probe ? MMPermFullDiskQuick() : -1;
        dispatch_semaphore_signal(quickDone);
    });
    BOOL hit = dispatch_semaphore_wait(quickDone, DiskDeadline()) == 0 && cached == 1;
    T(@"the probe getter and a valid cache hit finish while a fresh probe is blocked", @"yes yes",
      [NSString stringWithFormat:@"%@ %@", YN(reading), YN(hit)]);
    dispatch_semaphore_signal(probe.resume);
    BOOL done = dispatch_group_wait(finished, DiskDeadline()) == 0;
    T(@"a malformed fresh reply is cached as unknown", @"-1 -1 2",
      done ? [NSString stringWithFormat:@"%ld %ld %ld", (long)fresh, (long)MMPermFullDiskQuick(), (long)probe.diskCalls] : @"timed out");
    T(@"a malformed reply after a grant reports access lost", @"0", done ? granted.stringValue : nil);
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    MMUsePermProbe(nil);
}

#pragma mark words

static NSString *Status(NSString *p, MMPermsLook look, NSArray *spots) {
    MMPermsFact *f = [MMPermsFact fact:p look:look];
    f.offSpots = spots ?: @[];
    return MMPermsStatusWords(f);
}

static void Words(void) {
    T(@"words: the one spot off is named", @"Lock Screen is off", Status(MMPermsNotifications, MMPermsLookAddedOff, @[@"lockScreen"]));
    T(@"words: two spots", @"Notification Center and Lock Screen are off", Status(MMPermsNotifications, MMPermsLookAddedOff, @[@"center", @"lockScreen"]));
    T(@"words: the style and a spot", @"Alert style is None, Lock Screen is off", Status(MMPermsNotifications, MMPermsLookAddedOff, @[@"style", @"lockScreen"]));
    T(@"words: Allow notifications", @"Allow notifications is off", Status(MMPermsNotifications, MMPermsLookAddedOff, @[@"allow"]));
    T(@"words: Full Disk Access, not on and dropped", @"Not on yet|In the list, switched off", [NSString stringWithFormat:@"%@|%@", Status(MMPermsFullDisk, MMPermsLookNotAdded, nil), Status(MMPermsFullDisk, MMPermsLookAddedOff, nil)]);
    T(@"words: granted has no state line", @"(nil)", Status(MMPermsFullDisk, MMPermsLookGranted, nil));
    MMPermsModel *m = MMPermsFixture(@"lockscreen");
    T(@"model: the instruction names the exact switch", @"On MinMacs's page in Notifications, switch on Show on Lock Screen.", m.step);
    T(@"model: the summary counts required rows only", @"1 of 2 on. Automation is optional.", m.summary);
    m = MMPermsFixture(@"start");
    T(@"model: the drag row says either way works, and where MinMacs lies",
      @"yes yes yes", [NSString stringWithFormat:@"%@ %@ %@", YN([m.step containsString:@"Drag the icon"]), YN([m.step containsString:@"The plus button works as well"]), YN([m.step containsString:@"Applications in your home folder"])]);
    T(@"model: each row says what is lost without it", @"Without it, the Trash, guarded folders and external drives go unread, and some disk gains stay unconfirmed.", m.without);
    T(@"model: done once both required rows are granted, all done only with the optional one too", @"yes no yes yes",
      [NSString stringWithFormat:@"%@ %@ %@ %@", YN(MMPermsFixture(@"optional").done), YN(MMPermsFixture(@"optional").allDone), YN(MMPermsFixture(@"done").done), YN(MMPermsFixture(@"done").allDone)]);
    T(@"folder: the + button's words", @"Applications|Applications in your home folder|the folder build",
      [NSString stringWithFormat:@"%@|%@|%@", MMPermsFolderWords(@"/Applications/MinMacs.app", @"/Users/a"), MMPermsFolderWords(@"/Users/a/Applications/MinMacs.app", @"/Users/a"), MMPermsFolderWords(@"/tmp/build/MinMacs.app", @"/Users/a")]);
    T(@"settings: Full Disk Access shows off, granted and unknown", @"Off in System Settings|Granted by macOS|Could not verify access",
      [NSString stringWithFormat:@"%@|%@|%@", MMPermsSettingsNote(MMPermsLookAddedOff), MMPermsSettingsNote(MMPermsLookGranted), MMPermsSettingsNote(MMPermsLookUnknown)]);
}

static NSDictionary *ReadVerb(MMVerbSpec *verb, BOOL inApp) {
    MMArgs *args = [MMArgs verb:verb.verb words:@[@"--json"] usage:verb.usage];
    args.inApp = inApp;
    args.outBuffer = [NSMutableString new];
    if (verb.run(args) != 0) return @{};
    return [NSJSONSerialization JSONObjectWithData:[args.outBuffer dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}

static void ElevatedSettings(void) {
    NSString *trash = MMElevatedPrefKey(MMElevatedTrashMeasurement), *temp = MMElevatedPrefKey(MMElevatedTempCleanup);
    T(@"elevated scopes default off, even with access", @"no no",
      [NSString stringWithFormat:@"%@ %@", YN(MMElevatedMayMeasureTrash(MMPermGranted)), YN(MMElevatedEnabled(MMElevatedTempCleanup))]);
    MMSetPref(trash, @"true");
    MMSetPref(temp, @1);
    T(@"non-Boolean preferences fail closed", @"no no",
      [NSString stringWithFormat:@"%@ %@", YN(MMElevatedEnabled(MMElevatedTrashMeasurement)), YN(MMElevatedEnabled(MMElevatedTempCleanup))]);
    MMSetPref(trash, @YES);
    MMSetPref(temp, @YES);
    FakeProbe *probe = [FakeProbe new];
    MMUsePermProbe(probe);
    NSDictionary *off = ReadVerb(MMSettingsVerbSpec(), YES)[@"elevated"];
    T(@"opt-in alone cannot authorize a Trash read", @"notAdded yes no", [NSString stringWithFormat:@"%@ %@ %@",
      off[@"fullDiskAccess"], YN([off[@"measureTrash"][@"optedIn"] boolValue]), YN([off[@"measureTrash"][@"active"] boolValue])]);
    NSArray<MMWindowSwitch *> *switches = MMSettingsElevatedSwitches(YES, YES, NO, MMPermsLookNotAdded);
    T(@"settings shows why the opted-in read is waiting", @"Waiting for Full Disk Access", switches.firstObject.note);
    probe.disk = 1;
    NSDictionary *settings = ReadVerb(MMSettingsVerbSpec(), YES)[@"elevated"];
    NSDictionary *permissions = ReadVerb(MMPermsVerbSpec(), YES)[@"elevated"];
    T(@"both app verbs show the same verified scopes", @"granted yes yes yes", [NSString stringWithFormat:@"%@ %@ %@ %@",
      settings[@"fullDiskAccess"], YN([settings[@"measureTrash"][@"active"] boolValue]), YN([settings[@"tempCleanup"][@"optedIn"] boolValue]),
      YN([permissions isEqualToDictionary:settings])]);
    probe.disk = -1;
    NSDictionary *unknown = ReadVerb(MMPermsVerbSpec(), YES)[@"elevated"];
    T(@"a failed verification closes the measurement scope", @"unknown no", [NSString stringWithFormat:@"%@ %@",
      unknown[@"fullDiskAccess"], YN([unknown[@"measureTrash"][@"active"] boolValue])]);
    MMUsePermProbe(nil);
}

#pragma mark dock

static NSString *RectWords(CGRect r) { return [NSString stringWithFormat:@"%.0f,%.0f %.0fx%.0f", r.origin.x, r.origin.y, r.size.width, r.size.height]; }
static NSString *Dock(MMDock d) { return [NSString stringWithFormat:@"%@ %@ s%ld", MMDockSideWord(d.side), RectWords(d.frame), (long)d.screen]; }

static void DockChecks(void) {
    CGSize panel = CGSizeMake(420, 700);
    CGRect one[1] = {CGRectMake(0, 0, 1728, 1117)}, oneV[1] = {CGRectMake(0, 0, 1728, 1080)};
    // System Settings at the left, 715 x 760, its top 100 points under the menu bar.
    CGRect s = CGRectMake(200, 220, 715, 760);
    T(@"dock: flush right of Settings, its top level with Settings' top, as tall as Settings", @"right 925,220 420x760 s0", Dock(MMDockPlace(panel, 700, YES, s, one, oneV, 1, 10)));
    s.origin.x = 1728 - 715 - 20;
    T(@"dock: no room on the right: flush left", @"left 563,220 420x760 s0", Dock(MMDockPlace(panel, 700, YES, s, one, oneV, 1, 10)));
    CGRect small[1] = {CGRectMake(0, 0, 1100, 800)}, smallV[1] = {CGRectMake(0, 0, 1100, 775)};
    T(@"dock: room on neither side: over Settings' right edge, still on screen", @"over 680,15 420x760 s0", Dock(MMDockPlace(panel, 700, YES, CGRectMake(100, 15, 900, 760), small, smallV, 1, 10)));
    T(@"dock: a short Settings: the panel keeps its least height, top level with Settings", @"right 925,280 420x700 s0", Dock(MMDockPlace(panel, 700, YES, CGRectMake(200, 380, 715, 600), one, oneV, 1, 10)));
    T(@"dock: never past the screen's foot", @"right 925,0 420x700 s0", Dock(MMDockPlace(panel, 700, YES, CGRectMake(200, 0, 715, 400), one, oneV, 1, 10)));
    T(@"dock: no Settings window: centered on the first screen", @"centered 654,228 420x700 s0", Dock(MMDockPlace(panel, 700, NO, CGRectZero, one, oneV, 1, 10)));
    CGRect two[2] = {CGRectMake(0, 0, 1728, 1117), CGRectMake(1728, -200, 2560, 1440)}, twoV[2] = {CGRectMake(0, 0, 1728, 1080), CGRectMake(1728, -200, 2560, 1415)};
    T(@"dock: Settings on the second screen: the panel stands there too", @"right 2900,100 420x900 s1", Dock(MMDockPlace(panel, 700, YES, CGRectMake(2000, 100, 890, 900), two, twoV, 2, 10)));
    T(@"dock: Settings at the second screen's right edge: left of it, on that screen", @"left 3420,100 420x900 s1", Dock(MMDockPlace(panel, 700, YES, CGRectMake(3850, 100, 430, 900), two, twoV, 2, 10)));
    CGRect left[2] = {CGRectMake(0, 0, 1728, 1117), CGRectMake(-1920, 0, 1920, 1080)}, leftV[2] = {CGRectMake(0, 0, 1728, 1080), CGRectMake(-1920, 0, 1920, 1055)};
    T(@"dock: a screen left of the main one, at negative x", @"right -1050,200 420x760 s1", Dock(MMDockPlace(panel, 700, YES, CGRectMake(-1775, 200, 715, 760), left, leftV, 2, 10)));
    T(@"dock: a Settings window straddling two screens goes with the screen holding most of it", @"s1", [NSString stringWithFormat:@"s%ld", (long)MMDockPlace(panel, 700, YES, CGRectMake(1500, 100, 715, 760), two, twoV, 2, 10).screen]);
    T(@"dock: CoreGraphics' top-left rect as AppKit's", @"200,117 715x760", RectWords(MMDockFromCG(CGRectMake(200, 240, 715, 760), 1117)));
    T(@"dock: no screen at all leaves the panel where it is", @"centered 0,0 420x700 s0", Dock(MMDockPlace(panel, 700, YES, s, one, oneV, 0, 10)));
    T(@"dock: the corner radius matches System Settings on each macOS", @"10 10 26 26", [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f", MMDockCornerRadius(14), MMDockCornerRadius(15), MMDockCornerRadius(26), MMDockCornerRadius(27)]);
    NSPoint target = MMPermsGhostTarget(NSMakeRect(200, 220, 715, 760));
    T(@"ghost: it lands in the pane's list, right of the sidebar, inside Settings", @"yes", YN(target.x > 200 + 214 && target.x < 915 && target.y > 220 && target.y < 980));
}

#pragma mark drag

static void Drag(void) {
    NSURL *bundle = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@/Fixture %d/MinMacs.app", NSProcessInfo.processInfo.environment[@"MINMACS_HOME"], getpid()]];
    MMPermsIconView *icon = [[MMPermsIconView alloc] initWithFrame:NSMakeRect(0, 0, 118, 118)];
    T(@"drag: no bundle, no drag", @"(nil)", [icon draggingItem] ? @"item" : @"(nil)");
    icon.bundleURL = bundle;
    icon.image = [NSImage imageWithSize:NSMakeSize(512, 512) flipped:NO drawingHandler:^BOOL(NSRect r) { [NSColor.orangeColor setFill]; NSRectFill(r); return YES; }];
    NSDraggingItem *item = [icon draggingItem];
    T(@"drag: the item's pasteboard writer is the app bundle's own file URL", @"yes", YN([item.item isKindOfClass:NSURL.class] && [(NSURL *)item.item isEqual:bundle.absoluteURL]));
    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
    [pb clearContents];
    [pb writeObjects:@[item.item]];
    NSURL *back = [[pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}] firstObject];
    T(@"drag: the pasteboard reads back as a file URL to MinMacs.app, the bundle itself and no helper", @"yes MinMacs.app public.file-url",
      [NSString stringWithFormat:@"%@ %@ %@", YN([back.path isEqualToString:bundle.path]), back.lastPathComponent, [pb.types containsObject:NSPasteboardTypeFileURL] ? @"public.file-url" : @"none"]);
    [pb releaseGlobally];
    T(@"drag: the drag image is the big icon, as large as it shows", @"yes", YN(item.draggingFrame.size.width >= 96 && item.imageComponents.count > 0));
    // The source's answers do not read the session, so a stand-in does.
    NSDraggingSession *none = (NSDraggingSession *)(id)[NSObject new];
    T(@"drag: outside MinMacs it offers copy, inside nothing", @"yes yes",
      [NSString stringWithFormat:@"%@ %@", YN(([icon draggingSession:none sourceOperationMaskForDraggingContext:NSDraggingContextOutsideApplication] & NSDragOperationCopy) != 0),
       YN([icon draggingSession:none sourceOperationMaskForDraggingContext:NSDraggingContextWithinApplication] == NSDragOperationNone)]);
    __block NSMutableArray *ended = [NSMutableArray new];
    icon.onEnded = ^(BOOL accepted) { [ended addObject:YN(accepted)]; };
    icon.lifted = YES;
    [icon draggingSession:none endedAtPoint:NSZeroPoint operation:NSDragOperationCopy];
    [icon draggingSession:none endedAtPoint:NSZeroPoint operation:NSDragOperationNone];
    T(@"drag: a drop taken counts as accepted, one refused does not, and the icon lands back", @"yes,no no", [NSString stringWithFormat:@"%@ %@", [ended componentsJoinedByString:@","], YN(icon.lifted)]);
}

#pragma mark controller

static void Controller(void) {
    // Motion is pinned on: a runner may read the system's Reduce Motion as on, and then no ghost is wanted at all.
    MMPermsForceReduceMotion(0);
    FakeProbe *probe = [FakeProbe new];
    probe.disk = 0; probe.notes = N(MMNoteAuthNotDetermined, 0, 0, 0);
    MMUsePermProbe(probe);
    FakeActor *actor = [FakeActor new];
    MMPermsController *c = [MMPermsController new];
    c.actor = actor; c.headless = YES;
    T(@"closed: no timer before the panel opens", @"no 0 0", [NSString stringWithFormat:@"%@ %ld %ld", YN(c.ticking), (long)probe.diskCalls, (long)probe.windowCalls]);
    [c open:@"check"];
    Spin(1.4);
    T(@"open: a panel, never shown in a check, and the timer runs", @"yes no yes", [NSString stringWithFormat:@"%@ %@ %@", YN(c.isOpen), YN(c.panel.isVisible), YN(c.ticking)]);
    T(@"open: it reads at once and once a second, and looks for Settings four times as often", @"yes yes",
      [NSString stringWithFormat:@"%@ %@", YN(c.reads >= 2 && c.reads <= 3), YN(c.looks >= 5 && c.looks <= 8)]);
    T(@"open: the first read opens System Settings at the first row not granted, once", @"open x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
      [actor.did componentsJoinedByString:@" | "]);
    T(@"open: the model is the read's, with Full Disk Access worked on", @"fullDisk Not on yet", [NSString stringWithFormat:@"%@ %@", c.model.active, [c.model row:MMPermsFullDisk].status]);
    // Settings found on the main screen: the panel stands as the pure placement says.
    NSScreen *main = NSScreen.screens.firstObject;
    CGRect cg = CGRectMake(40, 60, 715, 700);
    [c dockTo:YES frame:cg];
    NSInteger n = MIN((NSInteger)NSScreen.screens.count, 16);
    CGRect frames[16], vis[16];
    for (NSInteger i = 0; i < n; i++) { frames[i] = NSScreen.screens[i].frame; vis[i] = NSScreen.screens[i].visibleFrame; }
    MMDock want = MMDockPlace(CGSizeMake(MMPermsWidth, MMPermsMinHeight), MMPermsMinHeight, YES, MMDockFromCG(cg, main.frame.size.height), frames, vis, n, 10);
    T(@"dock: the panel takes the frame the placement gives, and points the still hint at Settings", @"yes yes",
      [NSString stringWithFormat:@"%@ %@", YN(NSEqualRects(c.panel.frame, want.frame)), YN(c.view.settingsSide == (want.side == MMDockLeft ? 1 : -1))]);
    T(@"ghost: wanted for the drag row with Settings found", @"yes", YN(c.ghostWanted));
    [c dragBegan];
    T(@"ghost: away while the person drags", @"no", YN(c.ghostWanted));
    // A drop System Settings took: the next read says MinMacs is in the list, off.
    [c dragEnded:YES];
    Spin(0.7);
    T(@"drop: the next read says in the list, switched off", @"In the list, switched off", [c.model row:MMPermsFullDisk].status);
    MMPermsForceReduceMotion(1);
    [c dockTo:YES frame:cg];
    T(@"Reduce Motion: no ghost, the still arrow instead", @"no yes", [NSString stringWithFormat:@"%@ %@", YN(c.ghostWanted), YN(c.view.showsStillHint)]);
    MMPermsForceReduceMotion(0);
    // Full Disk Access turns on: the read that sees it flips the row, its press turns green, and the ghost goes.
    probe.disk = 1;
    __block NSArray *flips = nil;
    for (NSInteger i = 0; i < 30 && !flips.count; i++) { Spin(0.1); if (c.model.flipped.count) flips = c.model.flipped; }
    T(@"flip: the read that grants it flips it, the press is the green pill, the work moves on", @"fullDisk yes notifications no",
      [NSString stringWithFormat:@"%@ %@ %@ %@", [flips componentsJoinedByString:@","], YN([c.view buttonFor:MMPermsFullDisk].granted), c.model.active, YN(c.ghostWanted)]);
    Spin(1.1);
    T(@"flip: the next read flips nothing again", @"", [c.model.flipped componentsJoinedByString:@","]);
    [actor.did removeAllObjects];
    [c grant:MMPermNotifications];
    Spin(0.2);
    T(@"grant notifications: asks first, so MinMacs is in the list, then opens its own page", @"ask notifications | open x-apple.systempreferences:com.apple.Notifications-Settings.extension",
      [actor.did componentsJoinedByString:@" | "]);
    probe.notes = N(MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchOn, MMNoteSwitchOff);
    Spin(1.1);
    [actor.did removeAllObjects];
    [c grant:MMPermNotifications];
    T(@"grant notifications once asked: only the page, with the spot named", @"open x-apple.systempreferences:com.apple.Notifications-Settings.extension Lock Screen is off",
      [NSString stringWithFormat:@"%@ %@", [actor.did componentsJoinedByString:@" | "], [c.model row:MMPermsNotifications].status]);
    MMAutoTarget *chrome = [MMAutoTarget target:@"com.google.Chrome" name:@"Google Chrome" answer:MMAutoWouldAsk];
    probe.autos = @[chrome];
    Spin(1.1);
    [actor.did removeAllObjects];
    [c grant:MMPermAutomation];
    Spin(0.1);
    probe.autos = @[[MMAutoTarget target:@"com.google.Chrome" name:@"Google Chrome" answer:MMAutoDenied]];
    Spin(1.1);
    // The model reads the probe on its own beat: on a busy runner 1.1 s can pass before it has, so wait for the refusal, 5 s at most.
    for (NSInteger i = 0; i < 40 && ![[c.model row:MMPermsAutomation].status isEqualToString:@"Switched off for Google Chrome"]; i++) Spin(0.1);
    T(@"automation: the browser that said no is named", @"Switched off for Google Chrome", [c.model row:MMPermsAutomation].status);
    [c grant:MMPermAutomation];
    [c pane:MMPermFullDisk];
    T(@"grant automation: asks while it would ask, opens Automation once refused; the pane press opens its pane",
      @"ask automation | open x-apple.systempreferences:com.apple.preference.security?Privacy_Automation | open x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
      [actor.did componentsJoinedByString:@" | "]);
    [c pick:MMPermAutomation];
    T(@"pick: a press on a row makes it the one worked on", @"automation", c.model.active);
    // Closed: no timer, no read, no look, nothing kept.
    [c close];
    NSInteger reads = c.reads, looks = c.looks, disk = probe.diskCalls, win = probe.windowCalls;
    Spin(1.3);
    T(@"close: the timer stops and nothing reads or looks again, D11", @"no no yes",
      [NSString stringWithFormat:@"%@ %@ %@", YN(c.ticking), YN(c.isOpen), YN(c.reads == reads && c.looks == looks && probe.diskCalls == disk && probe.windowCalls == win)]);
    // Everything granted: the panel says so and closes itself.
    probe.notes = N(MMNoteAuthAuthorized, MMNoteStyleBanner, MMNoteSwitchOn, MMNoteSwitchOn);
    probe.autos = @[[MMAutoTarget target:@"com.google.Chrome" name:@"Google Chrome" answer:MMAutoGranted]];
    [actor.did removeAllObjects];
    [c open:@"check"];
    Spin(0.6);
    T(@"all granted: the done state, and System Settings is not opened", @"yes yes 0", [NSString stringWithFormat:@"%@ %@ %lu", YN(c.model.done), YN(c.model.allDone), (unsigned long)actor.did.count]);
    Spin(4.4);
    T(@"all granted: the panel closes itself and stops its timer", @"no no", [NSString stringWithFormat:@"%@ %@", YN(c.isOpen), YN(c.ticking)]);
    [actor.did removeAllObjects];
    probe.disk = 0;
    [c openFullDisk:@"settings"];
    Spin(0.7);
    T(@"Elevated Settings opens the exact pane and verifies Full Disk Access", @"yes 0", [NSString stringWithFormat:@"%@ %ld",
      YN([actor.did isEqualToArray:@[[NSString stringWithFormat:@"open %@", MMPermPaneURL(MMPermFullDisk, nil)]]]), (long)MMPermFullDiskQuick()]);
    [c close];
    MMUsePermProbe(nil);
    MMPermsForceReduceMotion(-1);
}

#pragma mark motion

static void Motion(void) {
    MMPermsView *v = [[MMPermsView alloc] initWithFrame:NSMakeRect(0, 0, MMPermsWidth, MMPermsMinHeight)];
    v.settingsSide = -1;
    v.model = MMPermsFixture(@"start");
    MMPermsForceReduceMotion(1);
    T(@"motion: under Reduce Motion the still hint shows and no ghost is wanted", @"yes no", [NSString stringWithFormat:@"%@ %@", YN(v.showsStillHint), YN(MMPermsGhostWanted(v.model, YES, NO, MMPermsReduceMotion()))]);
    MMPermsForceReduceMotion(0);
    T(@"motion: with motion the ghost plays instead", @"no yes", [NSString stringWithFormat:@"%@ %@", YN(v.showsStillHint), YN(MMPermsGhostWanted(v.model, YES, NO, MMPermsReduceMotion()))]);
    T(@"motion: no ghost without Settings' window, for a row not dragged, or once granted", @"no no no",
      [NSString stringWithFormat:@"%@ %@ %@", YN(MMPermsGhostWanted(v.model, NO, NO, NO)), YN(MMPermsGhostWanted(MMPermsFixture(@"notifications"), YES, NO, NO)), YN(MMPermsGhostWanted(MMPermsFixture(@"done"), YES, NO, NO))]);
    MMPermsForceReduceMotion(-1);
    // A flip in a window that does not show turns the press at once, with no animation left behind.
    MMPermsModel *m = MMPermsFixture(@"notifications");
    m.flipped = @[MMPermsFullDisk];
    v.model = m;
    T(@"motion: a flipped row's press is granted, takes no press, and VoiceOver says so", @"yes no Full Disk Access, granted",
      [NSString stringWithFormat:@"%@ %@ %@", YN([v buttonFor:MMPermsFullDisk].granted), YN([v buttonFor:MMPermsFullDisk].enabled), [v buttonFor:MMPermsFullDisk].accessibilityLabel]);
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 2) { fprintf(stderr, "usage: perms state|full-disk|words|dock|drag|controller|motion|elevated\n"); return 2; }
    [NSApplication sharedApplication];
    NSString *mode = @(argv[1]);
    if ([mode isEqualToString:@"state"]) State();
    else if ([mode isEqualToString:@"full-disk"]) FullDisk();
    else if ([mode isEqualToString:@"words"]) Words();
    else if ([mode isEqualToString:@"elevated"]) ElevatedSettings();
    else if ([mode isEqualToString:@"dock"]) DockChecks();
    else if ([mode isEqualToString:@"drag"]) Drag();
    else if ([mode isEqualToString:@"controller"]) Controller();
    else if ([mode isEqualToString:@"motion"]) Motion();
    else { fprintf(stderr, "unknown mode %s\n", argv[1]); return 2; }
    printf("END\n");
    return 0;
}}
