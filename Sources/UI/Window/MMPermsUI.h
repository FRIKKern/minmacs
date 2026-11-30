// The permissions panel's views: what the shell sees. They run on main and draw only an MMPermsModel, so the render
// tool and the checks link them with Sources/UI alone. Sources/Shell/MMPermsController.m owns the panel, reads the
// states and docks the panel beside System Settings.
//
//   +--------------------------------------------+
//   | [M] Permissions                         (x)|
//   |     1 of 2 on. Automation is optional.     |
//   | +----------------------------------------+ |
//   | |            [ the app's icon ]          | |   only for a row added by a drag
//   | |        Drag MinMacs into the list      | |
//   | +----------------------------------------+ |
//   | | the one instruction, and what is lost  | |   for the row worked on
//   | +----------------------------------------+ |
//   | [i] Full Disk Access ^            [Grant…] |   a row: tile, title, its pane, two lines,
//   |     two lines of what it unlocks           |   its state, and the press
//   |     o Not on yet                           |
//   | ...                                        |
//   | Read again each second while this is open. |
//   +--------------------------------------------+
#import <Cocoa/Cocoa.h>
#import "UI/Window/MMPermsModel.h"

NS_ASSUME_NONNULL_BEGIN

/// The panel's width, and the least height its parts need.
extern const CGFloat MMPermsWidth, MMPermsMinHeight;

/// The app's icon, large. A real drag source: its pasteboard carries the bundle's own file URL, so a drop into a
/// list in System Settings adds MinMacs itself, never a helper.
@interface MMPermsIconView : NSView <NSDraggingSource>
@property (copy, nullable) NSURL *bundleURL;
@property (strong, nullable) NSImage *image;
@property (nonatomic) BOOL lifted;                       // while it is dragged, its place shows faint
@property (copy, nullable) void (^onBegan)(void);
@property (copy, nullable) void (^onEnded)(BOOL accepted);
/// The item a drag carries: the bundle URL as its pasteboard writer, the full icon as its image. nil with no bundle.
- (nullable NSDraggingItem *)draggingItem;
/// The end of a drag, as AppKit calls it: accepted is any operation but none.
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation;
@end

typedef NS_ENUM(NSInteger, MMPermsButtonKind) { MMPermsButtonGrant = 0, MMPermsButtonDone, MMPermsButtonClose, MMPermsButtonPane };

/// A press the panel draws itself. Grant reads "Grant…" while there is something to do, and turns into a soft green
/// pill with a check once granted; the turn is animated unless Reduce Motion is on.
@interface MMPermsButton : NSButton
@property MMPermsButtonKind kind;
@property (copy, nullable) NSString *rowID;
/// The row's title, such as "Full Disk Access", so VoiceOver names the permission a Grant press is for.
@property (copy, nullable) NSString *rowTitle;
@property (nonatomic) BOOL granted;
- (void)setGranted:(BOOL)granted animated:(BOOL)animated;
+ (instancetype)kind:(MMPermsButtonKind)kind;
@end

@interface MMPermsView : NSView
@property (nonatomic, strong, nullable) MMPermsModel *model;
/// Where System Settings stands from the panel: -1 to its left, 1 to its right, 0 not found. Under Reduce Motion the
/// still hint points that way.
@property (nonatomic) NSInteger settingsSide;
@property (nonatomic) CGFloat cornerRadius;
@property (copy, nullable) void (^onGrant)(NSString *rowID);
@property (copy, nullable) void (^onPane)(NSString *rowID);
@property (copy, nullable) void (^onPick)(NSString *rowID);
@property (copy, nullable) void (^onClose)(void);
@property (readonly) MMPermsIconView *icon;
/// The icon's rect on screen, for the ghost. Zero when it does not show.
- (NSRect)iconOnScreen;
- (nullable MMPermsButton *)buttonFor:(NSString *)rowID;
- (NSArray<MMPermsButton *> *)buttons;
/// Each row's frame, in the view's flipped coordinates, in the model's order.
- (NSArray<NSValue *> *)rowFrames;
/// Whether the still arrow of Reduce Motion shows now.
@property (readonly) BOOL showsStillHint;
@end

/// The ghost: a faint copy of the icon that travels, again and again, from the panel's icon into System Settings'
/// list, and fades and shrinks a little as it lands. Layer animations in a window that takes no clicks, so no timer
/// runs for it. The shell plays it only while MMPermsGhostWanted says so.
@interface MMPermsGhost : NSObject
- (void)playFrom:(NSRect)iconOnScreen to:(NSPoint)target image:(NSImage *)image;
- (void)stop;
@property (readonly) BOOL playing;
@end

/// Where the ghost lands in a System Settings window of this frame, in AppKit's coordinates: in the list of the pane
/// beside its sidebar.
NSPoint MMPermsGhostTarget(NSRect settings);

/// A made-up model, for the render and the checks: "start", "fulldisk-off", "notifications", "lockscreen", "spots",
/// "optional", "done", "unknown". The words are the app's own, from MMPermsModelFrom.
MMPermsModel *MMPermsFixture(NSString *name);
/// Every fixture name, in the order the render draws them.
NSArray<NSString *> *MMPermsFixtureNames(void);

NS_ASSUME_NONNULL_END
