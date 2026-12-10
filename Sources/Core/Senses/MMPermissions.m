// Permissions, MMPermissions.h: the ids, the panes, the pure readings and the track of reads. The probes are in
// MMPermProbe.m and the docking in MMPermDock.m.
#import "Core/Senses/MMPermissions.h"
#import "Core/Store/MMStore.h"

NSString *const MMPermFullDisk = @"fullDisk";
NSString *const MMPermNotifications = @"notifications";
NSString *const MMPermAutomation = @"automation";

NSString *MMElevatedPrefKey(MMElevatedScope scope) {
    switch (scope) {
        case MMElevatedTrashMeasurement: return @"core.elevated.measureTrash";
        case MMElevatedTempCleanup: return @"core.elevated.tempCleanup";
        case MMElevatedPurgeOwnTrash: return @"core.elevated.purgeOwnTrash";
    }
    return @"core.elevated.unknown";
}

BOOL MMElevatedEnabled(MMElevatedScope scope) {
    id value = MMPref(MMElevatedPrefKey(scope));
    return value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() && [value boolValue];
}

BOOL MMElevatedMayMeasureTrash(MMPermState fullDisk) {
    return fullDisk == MMPermGranted && MMElevatedEnabled(MMElevatedTrashMeasurement);
}
NSString *const MMNoteSpotAllow = @"allow", *const MMNoteSpotStyle = @"style", *const MMNoteSpotCenter = @"center", *const MMNoteSpotLockScreen = @"lockScreen";

NSString *MMPermStateWord(MMPermState state) {
    switch (state) {
        case MMPermNotAdded: return @"notAdded";
        case MMPermAddedOff: return @"addedOff";
        case MMPermGranted: return @"granted";
        case MMPermUnknown: break;
    }
    return @"unknown";
}

NSArray<NSString *> *MMPermIDs(void) { return @[MMPermFullDisk, MMPermNotifications, MMPermAutomation]; }
BOOL MMPermOptional(NSString *permID) { return [permID isEqualToString:MMPermAutomation]; }
BOOL MMPermByDrag(NSString *permID) { return [permID isEqualToString:MMPermFullDisk]; }

NSString *MMPermPaneURL(NSString *permID, NSString *bundleID) {
    if ([permID isEqualToString:MMPermFullDisk]) return @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles";
    if ([permID isEqualToString:MMPermAutomation]) return @"x-apple.systempreferences:com.apple.preference.security?Privacy_Automation";
    // MinMacs's own page in Notifications, by its bundle id. Without one, the list of every app.
    NSString *pane = @"x-apple.systempreferences:com.apple.Notifications-Settings.extension";
    NSCharacterSet *valid = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    if (bundleID.length && [bundleID rangeOfCharacterFromSet:valid.invertedSet].location == NSNotFound)
        return [pane stringByAppendingFormat:@"?id=%@", bundleID];
    return pane;
}

NSArray<NSString *> *MMAutoBrowsers(void) {
    return @[@"com.google.Chrome", @"com.brave.Browser", @"com.microsoft.edgemac", @"com.vivaldi.Vivaldi",
             @"com.operasoftware.Opera", @"com.google.Chrome.canary", @"org.chromium.Chromium"];
}

@implementation MMAutoTarget
+ (instancetype)target:(NSString *)bundleID name:(NSString *)name answer:(MMAutoAnswer)answer {
    MMAutoTarget *t = [self new];
    t.bundleID = bundleID; t.name = name; t.answer = answer;
    return t;
}
@end

@implementation MMPermStatus
- (instancetype)init {
    if ((self = [super init])) { _offSpots = @[]; _waitingOn = @[]; _deniedBy = @[]; }
    return self;
}
- (NSDictionary *)json {
    NSMutableDictionary *j = [@{@"id": self.permID, @"state": MMPermStateWord(self.state), @"optional": @(MMPermOptional(self.permID)),
                                @"byDrag": @(MMPermByDrag(self.permID))} mutableCopy];
    if (self.offSpots.count) j[@"offSpots"] = self.offSpots;
    if ([self.permID isEqualToString:MMPermFullDisk]) j[@"dropSeen"] = @(self.dropped);
    if (self.waitingOn.count) j[@"waitingOn"] = self.waitingOn;
    if (self.deniedBy.count) j[@"deniedBy"] = self.deniedBy;
    return j;
}
@end

static MMPermStatus *Status(NSString *permID, MMPermState state) {
    MMPermStatus *s = [MMPermStatus new];
    s.permID = permID; s.state = state;
    return s;
}

MMPermStatus *MMPermFromNotes(MMNoteSettings n) {
    switch (n.auth) {
        // Not asked yet: MinMacs is not in Notifications' list until it asks once.
        case MMNoteAuthNotDetermined: return Status(MMPermNotifications, MMPermNotAdded);
        // Denied, or delivered quietly to Notification Center only: Allow notifications is off.
        case MMNoteAuthDenied:
        case MMNoteAuthProvisional: {
            MMPermStatus *s = Status(MMPermNotifications, MMPermAddedOff);
            s.offSpots = @[MMNoteSpotAllow];
            return s;
        }
        case MMNoteAuthAuthorized: break;
        default: return Status(MMPermNotifications, MMPermUnknown);
    }
    if (n.style < MMNoteStyleNone || n.style > MMNoteStyleAlert ||
        n.center < MMNoteSwitchNotSupported || n.center > MMNoteSwitchOn ||
        n.lockScreen < MMNoteSwitchNotSupported || n.lockScreen > MMNoteSwitchOn)
        return Status(MMPermNotifications, MMPermUnknown);
    // Allowed. Granted only when a notification is shown in every spot that matters.
    NSMutableArray *off = [NSMutableArray new];
    if (n.style == MMNoteStyleNone) [off addObject:MMNoteSpotStyle];
    if (n.center == MMNoteSwitchOff) [off addObject:MMNoteSpotCenter];
    if (n.lockScreen == MMNoteSwitchOff) [off addObject:MMNoteSpotLockScreen];
    MMPermStatus *s = Status(MMPermNotifications, off.count ? MMPermAddedOff : MMPermGranted);
    s.offSpots = off;
    return s;
}

MMPermStatus *MMPermFromFullDisk(NSInteger probe, BOOL dropped) {
    MMPermState state = MMPermUnknown;
    if (probe == 1) state = MMPermGranted;
    if (probe == 0) state = dropped ? MMPermAddedOff : MMPermNotAdded;
    MMPermStatus *s = Status(MMPermFullDisk, state);
    s.dropped = dropped;
    return s;
}

MMPermStatus *MMPermFromAutomation(NSArray<MMAutoTarget *> *targets) {
    NSMutableArray *waiting = [NSMutableArray new], *denied = [NSMutableArray new];
    BOOL granted = NO, unknown = NO;
    for (MMAutoTarget *t in targets) {
        NSString *name = t.name.length ? t.name : t.bundleID ?: @"";
        switch (t.answer) {
            case MMAutoNotRunning: break;
            case MMAutoGranted: granted = YES; break;
            case MMAutoDenied: [denied addObject:name]; break;
            case MMAutoWouldAsk: [waiting addObject:name]; break;
            default: unknown = YES; break;
        }
    }
    // No browser runs: macOS cannot be asked about one, so nothing is claimed.
    MMPermState st = denied.count ? MMPermAddedOff : waiting.count ? MMPermNotAdded : granted && !unknown ? MMPermGranted : MMPermUnknown;
    MMPermStatus *s = Status(MMPermAutomation, st);
    s.waitingOn = waiting; s.deniedBy = denied;
    return s;
}

NSString *MMPermActive(NSArray<MMPermStatus *> *statuses, NSString *picked) {
    for (MMPermStatus *s in statuses) if (picked && [s.permID isEqualToString:picked] && s.state != MMPermGranted) return picked;
    for (MMPermStatus *s in statuses) if (!MMPermOptional(s.permID) && s.state != MMPermGranted) return s.permID;
    for (MMPermStatus *s in statuses) if (MMPermOptional(s.permID) && s.state != MMPermGranted) return s.permID;
    return nil;
}

BOOL MMPermRequiredDone(NSArray<MMPermStatus *> *statuses) {
    BOOL disk = NO, notes = NO;
    for (MMPermStatus *s in statuses) {
        BOOL isDisk = [s.permID isEqualToString:MMPermFullDisk];
        BOOL isNotes = [s.permID isEqualToString:MMPermNotifications];
        if (!isDisk && !isNotes) continue;
        if (s.state != MMPermGranted) return NO;
        disk |= isDisk;
        notes |= isNotes;
    }
    return disk && notes;
}

@implementation MMPermTrack {
    NSArray<MMPermStatus *> *_last;
    NSArray<NSString *> *_lost;
    NSDictionary<NSString *, NSNumber *> *_states;
}
- (NSArray<MMPermStatus *> *)last { @synchronized (self) { return _last ?: @[]; } }
- (NSArray<NSString *> *)lost { @synchronized (self) { return _lost ?: @[]; } }
- (NSArray<NSString *> *)take:(NSArray<MMPermStatus *> *)now {
    @synchronized (self) {
        NSMutableArray *flipped = [NSMutableArray new], *lost = [NSMutableArray new];
        NSMutableDictionary *states = [NSMutableDictionary new];
        for (MMPermStatus *s in now) {
            if (!s.permID.length || states[s.permID]) continue;
            states[s.permID] = @(s.state);
            NSNumber *previous = _states[s.permID];
            if (!previous) continue;
            if (s.state == MMPermGranted && previous.integerValue != MMPermGranted) [flipped addObject:s.permID];
            if (s.state != MMPermGranted && previous.integerValue == MMPermGranted) [lost addObject:s.permID];
        }
        _states = states;
        _last = [now copy];
        _lost = [lost copy];
        return [flipped copy];
    }
}
@end
