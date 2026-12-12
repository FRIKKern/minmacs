// `minmacs permissions [open [full-disk]] [--json]`: what macOS lets MinMacs do, read by the running app, and `open` shows the
// permissions panel beside System Settings. macOS answers a permission for the process that asks, and from a
// terminal that is the terminal, so only the app reads them: run cold, the verb says so and reads nothing.
#import "Shell/MMPermsController.h"
#import "CLI/MMCLI.h"
#import "UI/MMFormat.h"
#import "Core/MMExpert.h"

static NSString *Word(MMPermsFact *f) {
    if (f.look == MMPermsLookGranted) return @"granted";
    return MMPermsStatusWords(f) ?: @"not granted";
}

static NSDictionary *Elevated(MMPermState fullDisk) {
    BOOL measure = MMElevatedEnabled(MMElevatedTrashMeasurement);
    BOOL active = measure && fullDisk == MMPermGranted;
    return @{@"fullDiskAccess": MMPermStateWord(fullDisk),
             @"measureTrash": @{@"optedIn": @(measure), @"active": active ? @YES : @NO},
             @"tempCleanup": @{@"optedIn": @(MMElevatedEnabled(MMElevatedTempCleanup)), @"onRequest": @YES},
             // The person's own Trash items, deleted once they were there for the undo window. Off unless opted in.
             @"purgeOwnTrash": @{@"optedIn": @(MMElevatedEnabled(MMElevatedPurgeOwnTrash))}};
}

static void PrintElevated(MMArgs *a, MMPermState fullDisk) {
    NSDictionary *e = Elevated(fullDisk);
    NSString *access = fullDisk == MMPermGranted ? @"granted" : fullDisk == MMPermUnknown ? @"could not verify" : @"off";
    [a print:@"Elevated Settings"];
    [a print:@"  Full Disk Access: %@", access];
    [a print:@"  Measure the home Trash: %@", [e[@"measureTrash"][@"active"] boolValue] ? @"on (read-only)" :
        [e[@"measureTrash"][@"optedIn"] boolValue] ? @"waiting for Full Disk Access" : @"off"];
    [a print:@"  System and agent temp cleanup: %@", [e[@"tempCleanup"][@"optedIn"] boolValue] ? @"on (on request)" : @"off"];
    [a print:@"  Empty my own Trash items too: %@", [e[@"purgeOwnTrash"][@"optedIn"] boolValue] ? @"on (your items go after the undo window)" : @"off"];
}

static BOOL ValidArguments(MMArgs *a) {
    NSString *what = a.words.firstObject;
    BOOL fullDiskPane = a.words.count == 2 && [a.words[1] isEqualToString:@"full-disk"];
    if ((a.words.count > 1 && !fullDiskPane) || (what && ![what isEqualToString:@"open"])) return NO;
    for (NSString *arg in a.all) {
        if ([arg isEqualToString:@"--"]) break;
        if ([arg hasPrefix:@"--"] && ![@[@"--json", @"--dry-run"] containsObject:arg]) return NO;
    }
    return YES;
}

static int Permissions(MMArgs *a) {
    if (!ValidArguments(a)) return [a usageError];
    NSString *what = a.words.firstObject;
    BOOL fullDiskPane = a.words.count == 2;
    if (what && a.dryRun) {
        if (a.json) [a printJSON:@{@"app": @(a.inApp), @"opened": @NO}];
        else [a print:@"minmacs permissions open shows the panel beside System Settings."];
        return MMExitOK;
    }
    if (!a.inApp) {
        if (what) { [a error:@"MinMacs is not running, so no panel can open. Open MinMacs first."]; return MMExitNeedsApp; }
        if (a.json) { [a printJSON:@{@"app": @NO, @"permissions": NSNull.null, @"elevated": Elevated(MMPermUnknown)}]; return MMExitOK; }
        [a print:@"Only the running MinMacs can read its own permissions: macOS answers for the app that asks, and here that would be this terminal."];
        PrintElevated(a, MMPermUnknown);
        return MMExitOK;
    }
    if (what) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (fullDiskPane) [MMPermsController.shared openFullDisk:@"cli"];
            else [MMPermsController.shared open:@"cli"];
        });
        if (a.json) [a printJSON:@{@"app": @YES, @"opened": @YES}];
        else [a print:@"The permissions panel opens beside System Settings."];
        return MMExitOK;
    }
    // One read now, off main, as the panel reads each second while it is open.
    __block NSArray<MMPermStatus *> *got = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    MMPermReadAll(MMPermProbeNow(), NO, ^(NSArray<MMPermStatus *> *s) { got = s; dispatch_semaphore_signal(done); });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))) != 0) {
        // No answer is not "nothing granted": say so, and print no rows.
        if (a.json) [a printJSON:@{@"app": @YES, @"permissions": NSNull.null, @"timedOut": @YES, @"elevated": Elevated(MMPermUnknown)}];
        else [a error:@"macOS did not answer in 5 seconds; try again."];
        return MMExitFailed;
    }
    MMPermState fullDisk = MMPermUnknown;
    for (MMPermStatus *s in got) if ([s.permID isEqualToString:MMPermFullDisk]) fullDisk = s.state;
    if (a.json) {
        NSMutableArray *rows = [NSMutableArray new];
        for (MMPermStatus *s in got) [rows addObject:s.json];
        [a printJSON:@{@"app": @YES, @"permissions": rows, @"requiredDone": @(MMPermRequiredDone(got ?: @[])), @"elevated": Elevated(fullDisk)}];
        return MMExitOK;
    }
    NSArray<MMPermsFact *> *facts = MMPermsFacts(got ?: @[]);
    MMPermsModel *m = MMPermsModelFrom(facts, nil, nil, nil);
    for (NSUInteger i = 0; i < facts.count && i < m.rows.count; i++)
        [a print:@"%@ %@%@", MMColumn(m.rows[i].title, 18), Word(facts[i]), m.rows[i].optional ? @", optional" : @""];
    [a print:@"%@", m.summary];
    PrintElevated(a, fullDisk);
    if (!m.done) [a print:@"minmacs permissions open shows the panel beside System Settings."];
    return MMExitOK;
}

MMVerbSpec *MMPermsVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"permissions" usage:@"permissions [open [full-disk]] [--json]   show macOS permissions and Elevated Settings status. open shows the panel beside System Settings"
                    mutates:NO run:^int(MMArgs *a) { return Permissions(a); }];
    v.mutatingForms = @[@"open"];
    v.validate = ^BOOL(MMArgs *a) { return ValidArguments(a); };
    return v;
}

MMVerbSpec *MMSettingsVerbSpec(void) {
    return [MMVerbSpec verb:@"settings" usage:@"settings [--json]   show Elevated Settings opt-ins and verified Full Disk Access"
                    mutates:NO run:^int(MMArgs *a) {
        if (a.words.count) return [a usageError];
        MMPermState disk = a.inApp ? MMPermFromFullDisk(MMPermFullDiskFresh(), NO).state : MMPermUnknown;
        if (a.json) [a printJSON:@{@"app": @(a.inApp), @"elevated": Elevated(disk)}];
        else PrintElevated(a, disk);
        return MMExitOK;
    }];
}
