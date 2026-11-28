// Made-up permission models for the render and the checks, MMPermsUI.h. Each is built through MMPermsModelFrom, so
// it carries the app's own words and cannot show a row the app does not have.
#import "UI/Window/MMPermsUI.h"

static MMPermsFact *F(NSString *p, MMPermsLook look) { return [MMPermsFact fact:p look:look]; }

NSArray<NSString *> *MMPermsFixtureNames(void) {
    return @[@"start", @"fulldisk-off", @"notifications", @"lockscreen", @"spots", @"optional", @"done", @"unknown"];
}

MMPermsModel *MMPermsFixture(NSString *name) {
    MMPermsFact *disk = F(MMPermsFullDisk, MMPermsLookNotAdded), *notes = F(MMPermsNotifications, MMPermsLookNotAdded),
                *autom = F(MMPermsAutomation, MMPermsLookNotAdded);
    autom.waitingOn = @[@"Google Chrome"];
    NSString *active = MMPermsFullDisk;
    if ([name isEqualToString:@"fulldisk-off"]) { disk.look = MMPermsLookAddedOff; disk.dropped = YES; }
    if ([@[@"notifications", @"lockscreen", @"spots", @"optional", @"done"] containsObject:name]) { disk.look = MMPermsLookGranted; active = MMPermsNotifications; }
    if ([name isEqualToString:@"lockscreen"]) { notes.look = MMPermsLookAddedOff; notes.offSpots = @[@"lockScreen"]; }
    if ([name isEqualToString:@"spots"]) { notes.look = MMPermsLookAddedOff; notes.offSpots = @[@"style", @"center", @"lockScreen"]; }
    if ([@[@"optional", @"done"] containsObject:name]) { notes.look = MMPermsLookGranted; active = MMPermsAutomation; }
    if ([name isEqualToString:@"done"]) { autom.look = MMPermsLookGranted; autom.waitingOn = @[]; active = nil; }
    if ([name isEqualToString:@"unknown"]) {
        notes.look = MMPermsLookUnknown; autom.look = MMPermsLookUnknown; autom.waitingOn = @[];
        disk.look = MMPermsLookGranted; active = MMPermsNotifications;
    }
    return MMPermsModelFrom(@[disk, notes, autom], active, [NSURL fileURLWithPath:@"/Users/dev/Applications/MinMacs.app"], @"Applications in your home folder");
}
