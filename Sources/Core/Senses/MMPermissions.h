// Permissions: what macOS guards that MinMacs uses, read honestly and only while someone looks, D11.
//
// Three, each with a real reason in MinMacs's own code:
//   fullDisk       Full Disk Access. The Trash and the folders macOS guards (other apps' data, Documents, Desktop,
//                  Downloads) refuse a look without it: the gains check what went to the Trash, MMGains.m, the
//                  recovery looks there, MMRemovalTrashStranded.m, and the Sizer measures worktrees and caches there.
//   notifications  The one notifier, P55 in MMAct.h, with Undo in the notification.
//   automation     Optional Apple events to supported Chromium browsers. Wrap Up closes a finished worktree's
//                  localhost tabs, MMMinMacsBrowser.m.
// Accessibility and Screen Recording are not asked for: nothing in MinMacs reads another app's interface or pixels.
// The window bounds that dock the companion panel come from CGWindowListCopyWindowInfo, which needs neither.
//
// Each state is read for real, never assumed from a press:
//   Full Disk Access  a read-only open() of the TCC database, which only succeeds with Full Disk Access. Nothing is
//                     written. macOS has no way to tell "not in the list" from "in the list, switched off" without
//                     that access, so the second is said only after System Settings accepted a drop of MinMacs.
//   Notifications     UNUserNotificationCenter's settings: Granted only when allowed and shown in every spot that
//                     matters, the alert style, Notification Center and the Lock Screen. Otherwise it names the spot.
//   Automation        AEDeterminePermissionToAutomateTarget with askUserIfNeeded off, for each browser that runs.
// The probes and the window lookup sit behind MMPermProbe, so the checks pass a fake and never meet a real prompt.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const MMPermFullDisk;         // "fullDisk"
extern NSString *const MMPermNotifications;    // "notifications"
extern NSString *const MMPermAutomation;       // "automation"

/// Where a permission stands. Granted is the only state that unlocks anything.
typedef NS_ENUM(NSInteger, MMPermState) {
    MMPermUnknown = 0,      // it could not be read, such as Automation with no browser running
    MMPermNotAdded,         // MinMacs is not in the list yet, or, for Full Disk Access, it is not on and no drop was seen
    MMPermAddedOff,         // MinMacs is in the list, but off, or off in a spot that matters
    MMPermGranted,
};
/// "unknown", "notAdded", "addedOff", "granted".
NSString *MMPermStateWord(MMPermState state);

typedef NS_ENUM(NSInteger, MMElevatedScope) {
    MMElevatedTrashMeasurement,
    MMElevatedTempCleanup,
    MMElevatedPurgeOwnTrash,    // empty the person's own Trash items too once their window passed; off by default
};

/// MinMacs opt-ins, independent of macOS grants. Only a stored Boolean true enables a scope.
NSString *MMElevatedPrefKey(MMElevatedScope scope);
BOOL MMElevatedEnabled(MMElevatedScope scope);

/// Whether a fresh app permission read is enough to enable an opted-in Trash measurement.
BOOL MMElevatedMayMeasureTrash(MMPermState fullDisk);

/// The ids in the order the panel lists them: required first, then the optional one.
NSArray<NSString *> *MMPermIDs(void);
BOOL MMPermOptional(NSString *permID);
/// Whether MinMacs is added to its list by dragging the app's icon in. Only Full Disk Access.
BOOL MMPermByDrag(NSString *permID);
/// The exact pane of System Settings, an x-apple.systempreferences URL. Notifications opens MinMacs's own page.
NSString *MMPermPaneURL(NSString *permID, NSString *_Nullable bundleID);

#pragma mark Notifications

typedef NS_ENUM(NSInteger, MMNoteAuth) { MMNoteAuthUnknown = 0, MMNoteAuthNotDetermined, MMNoteAuthDenied, MMNoteAuthAuthorized, MMNoteAuthProvisional };
/// A spot's switch, as UNNotificationSetting has it. NotSupported never counts as off.
typedef NS_ENUM(NSInteger, MMNoteSwitch) { MMNoteSwitchNotSupported = 0, MMNoteSwitchOff, MMNoteSwitchOn };
/// The alert style, as UNAlertStyle has it.
typedef NS_ENUM(NSInteger, MMNoteStyle) { MMNoteStyleNone = 0, MMNoteStyleBanner, MMNoteStyleAlert };

/// MinMacs's notification settings, as plain values.
typedef struct {
    MMNoteAuth auth;
    MMNoteStyle style;
    MMNoteSwitch center, lockScreen;
} MMNoteSettings;

/// The spots, by the id MMPermStatus.offSpots carries: "allow", "style", "center", "lockScreen".
extern NSString *const MMNoteSpotAllow, *const MMNoteSpotStyle, *const MMNoteSpotCenter, *const MMNoteSpotLockScreen;

#pragma mark Automation

typedef NS_ENUM(NSInteger, MMAutoAnswer) { MMAutoNotRunning = 0, MMAutoGranted, MMAutoDenied, MMAutoWouldAsk, MMAutoUnknown };
/// One running browser and what macOS says about Apple events to it.
@interface MMAutoTarget : NSObject
@property (copy) NSString *bundleID, *name;
@property MMAutoAnswer answer;
+ (instancetype)target:(NSString *)bundleID name:(NSString *)name answer:(MMAutoAnswer)answer;
@end
/// The supported Chromium browsers for both the Automation probe and the Grant request.
NSArray<NSString *> *MMAutoBrowsers(void);

#pragma mark One permission's state

@interface MMPermStatus : NSObject
@property (copy) NSString *permID;
@property MMPermState state;
/// Off spots that keep it from Granted, in the order System Settings shows them. Notifications only.
@property (copy) NSArray<NSString *> *offSpots;
/// Full Disk Access: System Settings took a drop of MinMacs while the panel was open.
@property BOOL dropped;
/// Automation: the browsers that run, with names, and which of them still need a yes.
@property (copy) NSArray<NSString *> *waitingOn, *deniedBy;
- (NSDictionary *)json;
@end

/// The pure readings: each takes plain facts and gives the state.
MMPermStatus *MMPermFromNotes(MMNoteSettings s);
/// probe: 1 the guarded read succeeded, 0 it was refused, -1 nothing to read.
MMPermStatus *MMPermFromFullDisk(NSInteger probe, BOOL dropped);
MMPermStatus *MMPermFromAutomation(NSArray<MMAutoTarget *> *targets);

/// Which row the person works on: the one they picked while it is not granted, else the first required one that is
/// not granted, else the first optional one. nil when every row is granted.
NSString *_Nullable MMPermActive(NSArray<MMPermStatus *> *statuses, NSString *_Nullable picked);
/// Every required permission is granted.
BOOL MMPermRequiredDone(NSArray<MMPermStatus *> *statuses);

/// The reads one after another: what became granted since the last read, and what was lost.
@interface MMPermTrack : NSObject
@property (readonly, copy) NSArray<MMPermStatus *> *last;
/// Takes a read and returns the ids that became granted with it. The first read flips nothing.
- (NSArray<NSString *> *)take:(NSArray<MMPermStatus *> *)now;
@property (readonly, copy) NSArray<NSString *> *lost;     // were granted and are not now, from the last take
@end

#pragma mark The probes

@protocol MMPermProbe <NSObject>
/// 1 granted, 0 refused, -1 nothing to probe. Touches disk: call it off main.
- (NSInteger)fullDiskAccess;
/// Calls done once, on any queue.
- (void)notificationSettings:(void (^)(MMNoteSettings settings))done;
/// One target per supported browser that runs now. Never asks.
- (NSArray<MMAutoTarget *> *)automation;
/// System Settings' biggest window, in CoreGraphics' global coordinates, top-left origin. NO when none shows.
- (BOOL)settingsWindow:(CGRect *)frame;
@end

/// The probe in use: the real one unless a check passed a fake.
id<MMPermProbe> MMPermProbeNow(void);
#ifdef MM_TESTS
/// A fake in place of the real probe. nil goes back to the real one. Compiled only with -DMM_TESTS.
void MMUsePermProbe(id<MMPermProbe> _Nullable probe);
/// The guarded open against fixture paths, with an injectable open for interrupted reads.
NSInteger MMProbeDiskPaths(NSArray<NSString *> *paths, int (*MMOpenPath)(const char *, int, ...));
/// The quick read with a fixture callback once it has joined or started a refresh.
NSInteger MMReadFullDiskQuick(dispatch_block_t _Nullable onMiss);
#endif

/// Full Disk Access alone, as the probe's fullDiskAccess answers, kept for a minute: the menu window's Settings says
/// what its absence holds back while the window is open, and never pays more than one open() a minute for it.
NSInteger MMPermFullDiskQuick(void);
/// Read the current app probe again and apply loss of access before returning.
NSInteger MMPermFullDiskFresh(void);
extern NSNotificationName const MMPermFullDiskDidChange;
extern NSString *const MMPermFullDiskGrantedKey;

/// One full read through the probe, off main: the block gets the three states in MMPermIDs' order, once, on any queue.
/// dropped is what the panel saw.
void MMPermReadAll(id<MMPermProbe> probe, BOOL dropped, void (^)(NSArray<MMPermStatus *> *statuses));

#pragma mark Docking beside System Settings

typedef NS_ENUM(NSInteger, MMDockSide) { MMDockCentered = 0, MMDockRight, MMDockLeft, MMDockOver };
/// "centered", "right", "left", "over".
NSString *MMDockSideWord(MMDockSide side);
typedef struct {
    CGRect frame;          // the panel's frame, in AppKit's coordinates
    MMDockSide side;
    NSInteger screen;      // the index into the screens given
} MMDock;

/// A CoreGraphics global rect, top-left origin, as AppKit's bottom-left one. primaryHeight is the first screen's height.
CGRect MMDockFromCG(CGRect cg, CGFloat primaryHeight);

/// Where the panel stands. With System Settings found: on its screen, its top level with Settings' top, as tall as
/// Settings when that is at least minHeight, flush to its right with gap between, or to its left when the right has
/// no room, or over Settings' right edge when neither has. Never past the screen's visible frame. Without it:
/// centered on the first screen. frames are each screen's frame and visible frames, count of them. Pure.
MMDock MMDockPlace(CGSize panel, CGFloat minHeight, BOOL found, CGRect settings, const CGRect *_Nullable frames,
                   const CGRect *_Nullable visible, NSInteger count, CGFloat gap);

/// The corner radius System Settings' window has on this macOS, so the two read as a pair.
CGFloat MMDockCornerRadius(NSInteger macOSMajor);

NS_ASSUME_NONNULL_END
