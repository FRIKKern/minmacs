// The permissions panel's words and model, MMPermsModel.h. Written once: the shell's feed and the render's fixtures
// both build their models here, so a fixture cannot show a row the app does not have.
#import <AppKit/AppKit.h>
#import "UI/Window/MMPermsModel.h"
#import "UI/MMSettings.h"
#import "UI/Window/MMWindowModel.h"

NSString *const MMPermsFullDisk = @"fullDisk", *const MMPermsNotifications = @"notifications", *const MMPermsAutomation = @"automation";
void (^MMPermsOpener)(NSString *from);

NSString *const MMSettingsElevatedCard = @"Elevated Settings";
NSString *const MMSettingsMeasureTrash = @"measureTrash";
NSString *const MMSettingsTempCleanup = @"tempCleanup";
NSString *const MMSettingsPurgeOwnTrash = @"purgeOwnTrash";

NSArray<MMWindowSwitch *> *MMSettingsElevatedSwitches(BOOL trash, BOOL temp, BOOL own, MMPermsLook disk) {
    MMWindowSwitch *measure = [MMWindowSwitch new];
    measure.switchID = MMSettingsMeasureTrash; measure.card = MMSettingsElevatedCard;
    measure.title = @"Measure the home Trash"; measure.on = trash;
    measure.note = !trash ? @"Off · reports disk usage only" : disk == MMPermsLookGranted ? @"On · read-only" : @"Waiting for Full Disk Access";
    measure.help = @"Reports space used by the Trash on this Mac. On its own MinMacs empties only what it put in the Trash, a day after.";
    MMWindowSwitch *cleanup = [MMWindowSwitch new];
    cleanup.switchID = MMSettingsTempCleanup; cleanup.card = MMSettingsElevatedCard;
    cleanup.title = @"System and agent temp cleanup"; cleanup.on = temp;
    cleanup.note = temp ? @"On · cleanup on request" : @"Off · old temp folders and agent scratch";
    cleanup.help = @"Offers to move old empty temp folders and idle Claude Code scratch to the Trash. Personal folders and external drives stay protected.";
    MMWindowSwitch *purge = [MMWindowSwitch new];
    purge.switchID = MMSettingsPurgeOwnTrash; purge.card = MMSettingsElevatedCard;
    purge.title = @"Empty my own Trash items too"; purge.on = own;
    purge.note = !own ? @"Off · only what MinMacs put there" : disk == MMPermsLookGranted ? @"On · after the undo window, 24 h or less" : @"On · waiting for Full Disk Access";
    purge.help = @"MinMacs deletes what it put in the Trash once its undo window has passed: 24 hours, shorter while the disk is "
                 @"filling toward full, never under 1 hour. With this on it also deletes what you put in the Trash, once it has been "
                 @"there as long. They cannot come back.";
    return @[measure, cleanup, purge];
}

@implementation MMPermsFact
- (instancetype)init {
    if ((self = [super init])) { _offSpots = @[]; _waitingOn = @[]; _deniedBy = @[]; }
    return self;
}
+ (instancetype)fact:(NSString *)permID look:(MMPermsLook)look {
    MMPermsFact *f = [self new];
    f.permID = permID; f.look = look;
    return f;
}
@end

@implementation MMPermsRow
@end

@implementation MMPermsModel
- (MMPermsRow *)row:(NSString *)rowID {
    for (MMPermsRow *r in self.rows) if ([r.rowID isEqualToString:rowID]) return r;
    return nil;
}
@end

static NSInteger gForceReduce = -1;
void MMPermsForceReduceMotion(NSInteger on) { gForceReduce = on; }
BOOL MMPermsReduceMotion(void) { return gForceReduce >= 0 ? gForceReduce == 1 : NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

#pragma mark The words

static NSString *Title(NSString *p) {
    return @{MMPermsFullDisk: @"Full Disk Access", MMPermsNotifications: @"Notifications", MMPermsAutomation: @"Automation"}[p] ?: p;
}

/// What it unlocks, in at most two lines of the row.
static NSString *Say(NSString *p) {
    return @{MMPermsFullDisk: @"Reads guarded folders and lets Elevated Settings measure the Trash.",
             MMPermsNotifications: @"Tells you what MinMacs did on its own, with Undo right in the notification.",
             MMPermsAutomation: @"Lets Wrap Up close a finished worktree's localhost tabs in Chromium browsers."}[p] ?: @"";
}

/// What is lost without it, under the instruction.
static NSString *Without(NSString *p) {
    return @{MMPermsFullDisk: @"Without it, the Trash, guarded folders and external drives go unread, and some disk gains stay unconfirmed.",
             MMPermsNotifications: @"Without it, MinMacs still acts and logs each step, but nothing tells you and no Undo waits there.",
             MMPermsAutomation: @"Without it, Wrap Up leaves those tabs open. Nothing else changes."}[p] ?: @"";
}

/// "Google Chrome", "Google Chrome and Brave Browser", "A, B and C".
static NSString *Joined(NSArray<NSString *> *names) {
    if (names.count <= 1) return names.firstObject ?: @"";
    return [NSString stringWithFormat:@"%@ and %@", [[names subarrayWithRange:NSMakeRange(0, names.count - 1)] componentsJoinedByString:@", "], names.lastObject];
}

/// The spots by the names System Settings gives them on MinMacs's page.
static NSString *SpotName(NSString *spot) {
    return @{@"allow": @"Allow notifications", @"center": @"Notification Center", @"lockScreen": @"Lock Screen"}[spot] ?: spot;
}

NSString *MMPermsStatusWords(MMPermsFact *f) {
    NSString *p = f.permID;
    switch (f.look) {
        case MMPermsLookGranted: return nil;
        case MMPermsLookUnknown:
            if ([p isEqualToString:MMPermsAutomation]) return @"Open a supported browser to check";
            return @"Could not be read";
        case MMPermsLookNotAdded:
            if ([p isEqualToString:MMPermsFullDisk]) return @"Not on yet";
            if ([p isEqualToString:MMPermsAutomation] && f.waitingOn.count)
                return [NSString stringWithFormat:@"%@ %@ for a yes", Joined(f.waitingOn), f.waitingOn.count == 1 ? @"waits" : @"wait"];
            return @"Not in the list yet";
        case MMPermsLookAddedOff: break;
    }
    if ([p isEqualToString:MMPermsFullDisk]) return @"In the list, switched off";
    if ([p isEqualToString:MMPermsAutomation]) return [@"Switched off for " stringByAppendingString:Joined(f.deniedBy)];
    // Notifications: name exactly which spot is off.
    NSMutableArray *parts = [NSMutableArray new], *off = [NSMutableArray new];
    for (NSString *s in f.offSpots) {
        if ([s isEqualToString:@"style"]) [parts addObject:@"Alert style is None"];
        else [off addObject:SpotName(s)];
    }
    if (off.count) [parts addObject:[NSString stringWithFormat:@"%@ %@ off", Joined(off), off.count == 1 ? @"is" : @"are"]];
    return parts.count ? [parts componentsJoinedByString:@", "] : @"Switched off";
}

/// The one instruction for the row worked on.
static NSString *Step(MMPermsFact *f, NSString *folder) {
    NSString *p = f.permID;
    if ([p isEqualToString:MMPermsFullDisk]) {
        if (f.look == MMPermsLookAddedOff)
            return @"MinMacs is in the list: switch it on. Already on? After an update macOS may no longer know it. Select MinMacs, press the minus button, then drag it in again.";
        return [NSString stringWithFormat:@"Drag the icon into the Full Disk Access list, then switch MinMacs on. The plus button works as well: choose MinMacs in %@.", folder ?: @"Applications"];
    }
    if ([p isEqualToString:MMPermsNotifications]) {
        if (f.look == MMPermsLookNotAdded) return @"Press Grant and choose Allow when macOS asks. MinMacs then has its own page in Notifications.";
        if (f.look == MMPermsLookUnknown) return @"Open MinMacs's page in Notifications to see how it stands.";
        NSMutableArray *todo = [NSMutableArray new];
        for (NSString *s in f.offSpots) {
            if ([s isEqualToString:@"allow"]) [todo addObject:@"switch on Allow notifications"];
            if ([s isEqualToString:@"style"]) [todo addObject:@"choose Banners or Alerts"];
            if ([s isEqualToString:@"center"]) [todo addObject:@"switch on Show in Notification Center"];
            if ([s isEqualToString:@"lockScreen"]) [todo addObject:@"switch on Show on Lock Screen"];
        }
        return [NSString stringWithFormat:@"On MinMacs's page in Notifications, %@.", Joined(todo.count ? todo : @[@"switch on Allow notifications"])];
    }
    if (f.look == MMPermsLookAddedOff) return [NSString stringWithFormat:@"In Automation, open MinMacs and switch on %@.", Joined(f.deniedBy)];
    if (f.look == MMPermsLookUnknown) return @"Open a supported browser like Chrome, then press Grant and choose Allow when macOS asks.";
    return @"Press Grant and choose Allow when macOS asks, once for each browser.";
}

NSString *MMPermsFolderWords(NSString *path, NSString *home) {
    NSString *dir = path.stringByDeletingLastPathComponent.stringByStandardizingPath;
    if ([dir isEqualToString:@"/Applications"]) return @"Applications";
    if (home.length && [dir isEqualToString:[home stringByAppendingPathComponent:@"Applications"].stringByStandardizingPath]) return @"Applications in your home folder";
    return [NSString stringWithFormat:@"the folder %@", dir.lastPathComponent.length ? dir.lastPathComponent : @"/"];
}

MMPermsModel *MMPermsModelFrom(NSArray<MMPermsFact *> *facts, NSString *active, NSURL *bundleURL, NSString *folder) {
    MMPermsModel *m = [MMPermsModel new];
    NSMutableArray *rows = [NSMutableArray new];
    NSInteger required = 0, requiredOn = 0, optionalLeft = 0, left = 0;
    MMPermsFact *activeFact = nil;
    for (MMPermsFact *f in facts) {
        MMPermsRow *r = [MMPermsRow new];
        r.rowID = f.permID; r.title = Title(f.permID); r.say = Say(f.permID);
        r.look = f.look; r.status = MMPermsStatusWords(f);
        r.optional = [f.permID isEqualToString:MMPermsAutomation];
        r.drag = [f.permID isEqualToString:MMPermsFullDisk];
        r.paneHelp = [NSString stringWithFormat:@"Open %@ in System Settings", r.title];
        [rows addObject:r];
        BOOL on = f.look == MMPermsLookGranted;
        if (!r.optional) { required++; if (on) requiredOn++; }
        else if (!on) optionalLeft++;
        if (!on) left++;
        if (active && [f.permID isEqualToString:active]) activeFact = f;
    }
    m.rows = rows;
    m.flipped = @[];
    m.title = @"Permissions";
    m.done = required > 0 && requiredOn == required;
    m.allDone = m.done && left == 0;
    NSString *optional = optionalLeft ? @"Automation is optional." : nil;
    m.summary = [NSString stringWithFormat:@"%ld of %ld on.%@", (long)requiredOn, (long)required, optional ? [@" " stringByAppendingString:optional] : @""];
    if (m.done) {
        m.doneTitle = @"Everything MinMacs needs is on";
        m.doneSay = m.allDone ? @"This panel closes in a moment. Settings can open it again."
                              : @"Automation is optional: grant it below, or close this panel.";
    }
    if (activeFact && activeFact.look != MMPermsLookGranted) {
        m.active = activeFact.permID;
        m.step = Step(activeFact, folder);
        m.without = Without(activeFact.permID);
        m.dragWanted = [activeFact.permID isEqualToString:MMPermsFullDisk];
        if (m.dragWanted) m.dragCaption = @"Drag MinMacs into the list";
    }
    m.bundleURL = bundleURL;
    return m;
}

NSString *MMPermsSettingsNote(MMPermsLook fullDisk) {
    if (fullDisk == MMPermsLookGranted) return @"Granted by macOS";
    if (fullDisk == MMPermsLookUnknown) return @"Could not verify access";
    return @"Off in System Settings";
}

BOOL MMPermsGhostWanted(MMPermsModel *m, BOOL found, BOOL dragging, BOOL reduce) {
    return m && m.dragWanted && found && !dragging && !reduce && [m row:m.active].look != MMPermsLookGranted;
}
