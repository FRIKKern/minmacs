// The permissions panel's model: plain values and the words, with no AppKit view and no Core type, so the render
// tool and the checks link it with Sources/UI alone. Sources/Shell/MMPermsController.m reads the states through
// Core/Senses/MMPermissions.h and hands them here as MMPermsFact. Every string in a model is shown as is.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MMPermsLook) { MMPermsLookUnknown = 0, MMPermsLookNotAdded, MMPermsLookAddedOff, MMPermsLookGranted };

/// The row ids, the same words as Core's: "fullDisk", "notifications", "automation".
extern NSString *const MMPermsFullDisk, *const MMPermsNotifications, *const MMPermsAutomation;

/// What the shell read about one permission.
@interface MMPermsFact : NSObject
@property (copy) NSString *permID;
@property MMPermsLook look;
@property (copy) NSArray<NSString *> *offSpots;          // "allow", "style", "center", "lockScreen"
@property (copy) NSArray<NSString *> *waitingOn, *deniedBy;   // browser names, Automation only
@property BOOL dropped;                                  // System Settings took a drop of MinMacs
+ (instancetype)fact:(NSString *)permID look:(MMPermsLook)look;
@end

@interface MMPermsRow : NSObject
@property (copy) NSString *rowID, *title, *say, *paneHelp;
@property (copy, nullable) NSString *status;             // "Lock Screen is off", nil once granted
@property MMPermsLook look;
@property BOOL optional, drag;
@end

@interface MMPermsModel : NSObject
@property (copy) NSArray<MMPermsRow *> *rows;
@property (copy, nullable) NSString *active;             // the row worked on, gently lit
@property (copy) NSString *title, *summary;
@property (copy, nullable) NSString *step, *without;     // the one instruction, for the active row
@property BOOL done;                                     // every required row is granted
@property BOOL allDone;                                  // every row is granted: the panel may close itself
@property BOOL dragWanted;                               // the active row is added by a drag: the icon shows
@property (copy, nullable) NSString *dragCaption;
@property (copy, nullable) NSURL *bundleURL;             // what the icon carries: the app bundle itself
@property (copy) NSArray<NSString *> *flipped;           // granted with this read, so their buttons turn
@property (copy, nullable) NSString *doneTitle, *doneSay;
- (nullable MMPermsRow *)row:(NSString *)rowID;
@end

/// The model from what was read, in the order given. active is the row worked on, from MMPermActive. appFolder says
/// where MinMacs lies for the + button: "Applications in your home folder". Pure.
MMPermsModel *MMPermsModelFrom(NSArray<MMPermsFact *> *facts, NSString *_Nullable active, NSURL *_Nullable bundleURL, NSString *_Nullable appFolder);

/// Where a bundle at path lies, in words for the + button: "Applications", "Applications in your home folder", or the
/// folder's name. home is the person's home folder.
NSString *MMPermsFolderWords(NSString *bundlePath, NSString *home);

/// The words of one row's state, nil once granted.
NSString *_Nullable MMPermsStatusWords(MMPermsFact *fact);

/// The state line of Settings' Permissions row: what a missing Full Disk Access holds back, "Full Disk Access is off,
/// so the Trash goes unmeasured.", and nil when it is on or could not be read.
NSString *_Nullable MMPermsSettingsNote(MMPermsLook fullDisk);

/// Whether the ghost icon plays its way from the panel into System Settings' list: only for a row added by a drag
/// that is not granted, while Settings' window is found, nobody drags, and Reduce Motion is off.
BOOL MMPermsGhostWanted(MMPermsModel *_Nullable model, BOOL settingsFound, BOOL dragging, BOOL reduceMotion);

/// Reduce Motion, with a check's override: -1 follows the system, 0 off, 1 on.
BOOL MMPermsReduceMotion(void);
void MMPermsForceReduceMotion(NSInteger on);

/// The press that opens the panel, from the welcome and Settings. The shell sets it at launch, and with none set
/// those presses do nothing. from is "welcome", "settings" or "cli".
extern void (^_Nullable MMPermsOpener)(NSString *from);

NS_ASSUME_NONNULL_END
