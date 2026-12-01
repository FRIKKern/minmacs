// `minmacs gains`: the kept log of what came back, MMGains.h, as totals by day, by kind and by who did it,
// and the actions that gave back the most memory and the most disk.
// It reads the gains table only. It samples nothing and changes nothing but dropping rows past 30 days and
// settling rows whose items left the Trash, as every read of the table does.
#import "CLI/MMCLI.h"
#import "Core/Store/MMGains.h"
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

/// A row's kind in plain words. A Wrap Up's part says what it was.
static NSString *KindWords(NSDictionary *g) {
    NSString *k = g[@"kind"], *part = [g[@"part"] isKindOfClass:NSString.class] ? g[@"part"] : nil;
    if ([k isEqualToString:MMGainWorkstream]) return part.length ? [NSString stringWithFormat:@"%@ in a Wrap Up", part] : @"Wrap Up";
    if ([k isEqualToString:MMGainTab]) return @"browser tabs";
    if ([k isEqualToString:MMGainHelper]) return @"helper process";
    return k.length ? k : @"action";
}
/// Up to 5 rows that gave back the most of one thing, biggest first: memoryBack, or disk freed or still in the Trash.
/// A row not measured, null in --json, is never ranked, and a row that gave back none of it is not listed.
static void PrintMost(MMArgs *a, NSString *title, NSArray<NSDictionary *> *gains, BOOL disk) {
    NSMutableArray *rows = [NSMutableArray new];
    for (NSDictionary *g in gains) {
        id n = disk ? ([g[@"diskInTrash"] isKindOfClass:NSNumber.class] && [g[@"diskInTrash"] longLongValue] > 0 ? g[@"diskInTrash"] : g[@"diskBack"])
                    : g[@"memoryBack"];
        if ([n isKindOfClass:NSNumber.class] && [n longLongValue] > 0) [rows addObject:@{@"n": n, @"g": g}];
    }
    if (!rows.count) return;
    [rows sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [y[@"n"] compare:x[@"n"]]; }];
    [a print:@""];
    [a print:@"%@", title];
    for (NSDictionary *r in [rows subarrayWithRange:NSMakeRange(0, MIN(rows.count, (NSUInteger)5))]) {
        NSDictionary *g = r[@"g"];
        BOOL trash = disk && [g[@"diskState"] isEqual:MMGainDiskTrash];
        NSString *when = MMAgo([NSDate dateWithTimeIntervalSince1970:[g[@"at"] doubleValue]]);
        [a print:@"  %@, %@, %@%@, %@", [g[@"subject"] length] ? g[@"subject"] : @"(unnamed)", KindWords(g), Bytes(r[@"n"]),
                 trash ? @" still in the Trash" : @"", when];
    }
}

int MMGainsVerb(MMArgs *a) {
    NSInteger days = 7;
    NSString *d = [a option:@"--days"];
    if (d) {
        NSScanner *sc = [NSScanner scannerWithString:d];
        NSInteger n = 0;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 1 || n > MMGainsKeepDays) {
            [a error:@"--days takes a whole number from 1 to %ld", (long)MMGainsKeepDays];
            return [a usageError];
        }
        days = n;
    }
    if (a.words.count) return [a usageError];
    NSDictionary *j = [MMGains.shared summary:days now:NSDate.date];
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
    PrintMost(a, @"Most memory back", j[@"gains"], NO);
    PrintMost(a, @"Most disk back", j[@"gains"], YES);
    if (![j[@"total"][@"actions"] integerValue]) [a print:@"Nothing came back in these days."];
    return 0;
}
