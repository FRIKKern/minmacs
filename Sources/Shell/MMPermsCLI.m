// `minmacs permissions [open] [--json]`: what macOS lets MinMacs do, read by the running app, and `open` shows the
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

static BOOL ValidArguments(MMArgs *a) {
    NSString *what = a.words.firstObject;
    if (a.words.count > 1 || (what && ![what isEqualToString:@"open"])) return NO;
    for (NSString *arg in a.all) {
        if ([arg isEqualToString:@"--"]) break;
        if ([arg hasPrefix:@"--"] && ![@[@"--json", @"--dry-run"] containsObject:arg]) return NO;
    }
    return YES;
}

static int Permissions(MMArgs *a) {
    if (!ValidArguments(a)) return [a usageError];
    NSString *what = a.words.firstObject;
    if (what && a.dryRun) {
        if (a.json) [a printJSON:@{@"app": @(a.inApp), @"opened": @NO}];
        else [a print:@"minmacs permissions open shows the panel beside System Settings."];
        return MMExitOK;
    }
    if (!a.inApp) {
        if (what) { [a error:@"MinMacs is not running, so no panel can open. Open MinMacs first."]; return MMExitNeedsApp; }
        if (a.json) { [a printJSON:@{@"app": @NO, @"permissions": NSNull.null}]; return MMExitOK; }
        [a print:@"Only the running MinMacs can read its own permissions: macOS answers for the app that asks, and here that would be this terminal."];
        return MMExitOK;
    }
    if (what) {
        dispatch_async(dispatch_get_main_queue(), ^{ [MMPermsController.shared open:@"cli"]; });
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
        if (a.json) [a printJSON:@{@"app": @YES, @"permissions": NSNull.null, @"timedOut": @YES}];
        else [a error:@"macOS did not answer in 5 seconds; try again."];
        return MMExitFailed;
    }
    if (a.json) {
        NSMutableArray *rows = [NSMutableArray new];
        for (MMPermStatus *s in got) [rows addObject:s.json];
        [a printJSON:@{@"app": @YES, @"permissions": rows, @"requiredDone": @(MMPermRequiredDone(got ?: @[]))}];
        return MMExitOK;
    }
    NSArray<MMPermsFact *> *facts = MMPermsFacts(got ?: @[]);
    MMPermsModel *m = MMPermsModelFrom(facts, nil, nil, nil);
    for (NSUInteger i = 0; i < facts.count && i < m.rows.count; i++)
        [a print:@"%@ %@%@", MMColumn(m.rows[i].title, 18), Word(facts[i]), m.rows[i].optional ? @", optional" : @""];
    [a print:@"%@", m.summary];
    if (!m.done) [a print:@"minmacs permissions open shows the panel beside System Settings."];
    return MMExitOK;
}

MMVerbSpec *MMPermsVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"permissions" usage:@"permissions [open] [--json]   what macOS lets MinMacs do: Full Disk Access, Notifications and Automation, each granted or what is still off. open shows the panel beside System Settings"
                    mutates:NO run:^int(MMArgs *a) { return Permissions(a); }];
    v.mutatingForms = @[@"open"];
    v.validate = ^BOOL(MMArgs *a) { return ValidArguments(a); };
    return v;
}
