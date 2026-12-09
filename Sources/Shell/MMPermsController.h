// The permissions panel's controller: it opens System Settings at the exact pane, shows MinMacs's own panel docked
// beside it, reads every permission for real and turns a row green only once it is granted in every spot.
//
// It works only while the panel is open, D11: one dispatch timer on no.guerrilla.minmacs.core.permissions looks for
// System Settings' window four times a second, so the panel follows it, and reads the permissions once a second, off
// main. Closed, there is no timer, no read and no window: the panel is let go.
//
// What it opens and asks goes through MMPermsActor, and what it reads through Core's MMPermProbe, so the checks pass
// fakes and never meet a prompt or System Settings. `headless` makes the panel without ever putting it on screen.
#import <Cocoa/Cocoa.h>
#import "Core/Senses/MMPermissions.h"
#import "UI/Window/MMPermsUI.h"

NS_ASSUME_NONNULL_BEGIN

@protocol MMPermsActor <NSObject>
/// Opens System Settings at this x-apple.systempreferences URL.
- (void)openPane:(NSString *)url;
/// Asks macOS once for notifications, the way the notifier does, so MinMacs shows up in Notifications' list.
- (void)askNotifications:(void (^)(void))done;
/// Asks macOS about Apple events to each supported browser that runs, so each question shows once.
- (void)askAutomation:(void (^)(void))done;
@end

@interface MMPermsController : NSObject
+ (instancetype)shared;
@property (strong) id<MMPermsActor> actor;              // the real one unless a check sets a fake
@property BOOL headless;                                // the panel is made but never shown, for the checks
/// Shows the panel, reads at once, and opens System Settings at the pane of the first row that is not granted.
/// A second open brings the panel back and opens nothing new.
- (void)open:(NSString *)from;
/// Opens the Full Disk Access pane and verifies the status in the companion panel.
- (void)openFullDisk:(NSString *)from;
- (void)close;
@property (readonly) BOOL isOpen;
@property (readonly, nullable) MMPermsModel *model;
@property (readonly, nullable) MMPermsView *view;
@property (readonly, nullable) NSPanel *panel;
@property (readonly) MMDock dock;
@property (readonly) BOOL settingsFound;
@property (readonly) BOOL ghostWanted;
@property (readonly) NSInteger reads, looks;            // full reads and window looks since launch
@property (readonly) BOOL ticking;                      // the timer runs
/// The presses of the panel, as its view sends them.
- (void)grant:(NSString *)rowID;
- (void)pane:(NSString *)rowID;
- (void)pick:(NSString *)rowID;
- (void)dragBegan;
- (void)dragEnded:(BOOL)accepted;
/// Docks the panel now from the frame of System Settings in CoreGraphics' coordinates, for the checks.
- (void)dockTo:(BOOL)found frame:(CGRect)cg;
/// Applies a read as the timer does, for the checks.
- (void)take:(NSArray<MMPermStatus *> *)statuses;
@end

@class MMVerbSpec;
/// The permissions panel and read-only status verbs, MMPermsCLI.m.
MMVerbSpec *MMPermsVerbSpec(void);
MMVerbSpec *MMSettingsVerbSpec(void);

/// The statuses as the panel's facts, plain values for the UI.
NSArray<MMPermsFact *> *MMPermsFacts(NSArray<MMPermStatus *> *statuses);

NS_ASSUME_NONNULL_END
