// `minmacs gains`: the kept log of what came back, MMGains.h, as totals by day, by kind and by who did it, and the
// actions that gave back the most memory and the most disk.
// It reads the gains table only. It samples nothing and changes nothing but dropping rows past 30 days and
// settling rows whose items left the Trash, as every read of the table does.
#import "CLI/MMCLI.h"
#import "Core/MMExpert.h"
#import "Core/Store/MMGains.h"
#import "Core/MMCore.h"
#import "UI/MMFormat.h"
#import "UI/Window/MMWindowModel.h"

static NSString *Bytes(id n) {
    static NSByteCountFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ f = [NSByteCountFormatter new]; f.countStyle = NSByteCountFormatterCountStyleMemory; f.allowsNonnumericFormatting = NO; });
    return [f stringFromByteCount:[n longLongValue]];
}
static NSString *Pad(NSString *s, NSUInteger n) {
    s = s ?: @"";
    return s.length >= n ? [s stringByAppendingString:@" "] : [s stringByPaddingToLength:n withString:@" " startingAtIndex:0];
}
/// A total's disk number in the menu window's words: as it is, "or more" when a row in it was not measured, and
/// "not measured yet" when no row in it was. key is diskBack or diskInTrash, with its Partial beside it.
static NSString *Disk(NSDictionary *t, NSString *key) {
    return MMWindowBackText(Bytes(t[key]), [t[key] longLongValue] == 0, [t[[key stringByAppendingString:@"Partial"]] boolValue]);
}
static NSString *Line(NSString *label, NSDictionary *t) {
    NSInteger n = [t[@"actions"] integerValue];
    BOOL none = [t[@"diskBackPartial"] boolValue] && ![t[@"diskBack"] longLongValue];
    NSMutableString *s = [NSMutableString stringWithFormat:none ? @"%@%@ memory, disk %@, %ld action%@" : @"%@%@ memory, %@ disk, %ld action%@",
                          Pad(label, 13), Bytes(t[@"memoryBack"]), Disk(t, @"diskBack"), (long)n, n == 1 ? @"" : @"s"];
    if ([t[@"diskInTrash"] longLongValue] > 0) [s appendFormat:@", %@ still in the Trash", Disk(t, @"diskInTrash")];
    return s;
}

/// A row's kind in plain words: a Wrap Up's part says what it was.
static NSString *KindWords(NSDictionary *g) {
    NSString *kind = [g[@"kind"] isKindOfClass:NSString.class] ? g[@"kind"] : @"", *part = [g[@"part"] isKindOfClass:NSString.class] ? g[@"part"] : nil;
    if (![kind isEqualToString:MMGainWorkstream]) return kind.length ? kind : @"action";
    return part.length ? [part stringByAppendingString:@" in a Wrap Up"] : @"Wrap Up";
}
/// The biggest rows of one side, up to 5, biggest first: memory back, or disk back with what waits in the Trash.
/// A row with no number, not measured, or with 0 is never ranked. Memory and disk stay two lists.
static void Most(MMArgs *a, NSArray<NSDictionary *> *gains, BOOL memory) {
    NSMutableArray *rows = [NSMutableArray new];
    for (NSDictionary *g in gains) {
        id n = g[memory ? @"memoryBack" : @"diskBack"];
        BOOL trash = NO;
        if (!memory && !([n isKindOfClass:NSNumber.class] && [n longLongValue] > 0)) { n = g[@"diskInTrash"]; trash = YES; }
        if (![n isKindOfClass:NSNumber.class] || [n longLongValue] <= 0) continue;
        [rows addObject:@{@"g": g, @"n": n, @"trash": @(trash)}];
    }
    if (!rows.count) return;
    // Biggest first; the list is newest first, so a tie keeps the newer row first.
    [rows sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [y[@"n"] compare:x[@"n"]]; }];
    [a print:@""];
    [a print:@"%@", memory ? @"Most memory back" : @"Most disk back"];
    for (NSDictionary *r in [rows subarrayWithRange:NSMakeRange(0, MIN(rows.count, (NSUInteger)5))]) {
        NSDictionary *g = r[@"g"];
        NSString *subject = [g[@"subject"] isKindOfClass:NSString.class] && [(NSString *)g[@"subject"] length] ? g[@"subject"] : KindWords(g);
        NSString *ago = MMAgo([NSDate dateWithTimeIntervalSince1970:[g[@"at"] doubleValue]]);
        [a print:@"  %@, %@, %@%@, %@", subject, KindWords(g), Bytes(r[@"n"]), [r[@"trash"] boolValue] ? @" still in the Trash" : @"",
                 [ago isEqualToString:@"now"] ? @"just now" : ago];
    }
}

static BOOL Arguments(MMArgs *a, NSInteger *days) {
    if (a.words.count || ![a hasOnlyFlags:nil valueFlags:@[@"--days"]]) return NO;
    NSInteger n = 7;
    NSString *d = [a option:@"--days"];
    if (d) {
        NSScanner *sc = [NSScanner scannerWithString:d];
        sc.charactersToBeSkipped = nil;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 1 || n > MMGainsKeepDays) {
            [a error:@"--days takes a whole number from 1 to %ld", (long)MMGainsKeepDays];
            return NO;
        }
    }
    if (days) *days = n;
    return YES;
}

static int Gains(MMArgs *a) {
    NSInteger days;
    if (!Arguments(a, &days)) return [a usageError];
    NSMutableDictionary *j = [[MMGains.shared summary:days now:NSDate.date] mutableCopy];
    // The Trash, Act/MMTrashPurge.h: what MinMacs put there waits out its undo window, then is deleted from the Trash. A dry run
    // reads MinMacs's own lists and deletes nothing.
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    MMPaceDecision pace = MMPaceNow(NULL);
    BOOL own = MMTrashPurgeOwnOn();
    MMTrashPurgeResult *wait = MMTrashPurge(now, pace.trashWindow, own, YES);
    MMTrashPurgeResult *last = MMTrashPurgeLast();
    j[@"trash"] = @{@"windowHours": @(round(wait.window / 360) / 10), @"purgeOwnTrash": @(own), @"waiting": @(wait.waiting),
                    @"nextAt": wait.nextAt > 0 ? @(wait.nextAt) : NSNull.null, @"dueNow": @(wait.deleted), @"dueNowBytes": @(wait.freedBytes),
                    @"lastPass": last ? [last json] : NSNull.null};
    NSMutableDictionary *meaning = [j[@"meaning"] mutableCopy];
    meaning[@"trash"] = @"MinMacs's own items in the Trash: each waits windowHours from when it moved, then is deleted from the Trash, and its row moves from diskInTrash to diskBack";
    j[@"meaning"] = meaning;
    if (a.json) { [a printJSON:j]; return 0; }
    [a print:@"What came back. Memory and disk are two numbers and are never added together."];
    [a print:@"%@", Line(@"Today", j[@"today"])];
    [a print:@"%@", Line([NSString stringWithFormat:@"%ld day%@", (long)days, days == 1 ? @"" : @"s"], j[@"total"])];
    if (days > 1) {
        [a print:@""];
        // The Disk column is as wide as its widest cell and a space, at least 12, so "2.9 MB or more" on a
        // partial day does not push that row's Actions out of line.
        NSUInteger disk = 12;
        for (NSDictionary *x in j[@"byDay"]) disk = MAX(disk, Disk(x, @"diskBack").length + 1);
        [a print:@"%@%@%@%@", Pad(@"Day", 13), Pad(@"Memory", 12), Pad(@"Disk", disk), @"Actions"];
        for (NSDictionary *x in j[@"byDay"])
            [a print:@"%@%@%@%@", Pad(x[@"day"], 13), Pad(Bytes(x[@"memoryBack"]), 12), Pad(Disk(x, @"diskBack"), disk), x[@"actions"]];
    }
    NSDictionary *kinds = j[@"byKind"], *who = j[@"byWho"];
    NSMutableArray *k = [NSMutableArray new];
    for (NSString *name in [kinds.allKeys sortedArrayUsingSelector:@selector(compare:)])
        if ([kinds[name][@"actions"] integerValue]) [k addObject:name];
    if (k.count) {
        [a print:@""];
        [a print:@"By kind"];
        for (NSString *name in k) [a print:@"  %@", Line(name, kinds[name])];
    }
    NSMutableArray *w = [NSMutableArray new];
    for (NSString *name in @[MMGainByYou, MMGainByAuto, MMGainByRun]) if ([who[name][@"actions"] integerValue]) [w addObject:name];
    if (w.count) {
        [a print:@""];
        [a print:@"By who did it"];
        for (NSString *name in w) [a print:@"  %@", Line(name, who[name])];
    }
    Most(a, j[@"gains"], YES);
    Most(a, j[@"gains"], NO);
    if (![j[@"total"][@"actions"] integerValue]) [a print:@"Nothing came back in these days."];
    [a print:@""];
    NSString *next = wait.nextAt > 0 ? [NSString stringWithFormat:@", the next goes in %.1f h", MAX(0, wait.nextAt - now) / 3600] : @"";
    [a print:@"Freed is back on disk. In the Trash can still come back, for %.0f h after it moved, then it goes. %@ of MinMacs's wait%@.",
             wait.window / 3600, MMPlural(wait.waiting, @"item"), next];
    [a print:@"%@", own ? @"Your own Trash items go too after the same time: the opt-in is on." : @"Your own Trash items stay: the opt-in is off."];
    return 0;
}

MMVerbSpec *MMGainsVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"gains" usage:@"gains [--days <n>] [--json]   what came back: memory and disk by day, by kind and by who did it"
                             mutates:NO run:^int(MMArgs *a) { return Gains(a); }];
    v.reads = MMVerbReadsNoWorktrees;
    v.validate = ^BOOL(MMArgs *a) { return Arguments(a, NULL); };
    return v;
}
