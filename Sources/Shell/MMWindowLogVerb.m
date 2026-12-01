// The log verb, cut from MMWindowLog.m: "minmacs log [--limit <n>] [--since <span>] [--kind <kind>] [--json]" reads
// the same entries the window shows, through MMWindowLogRead, and prints them by day, or as JSON.
#import "Shell/MMWindowLogParts.h"
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"

/// The entry kinds each word of --kind takes in. An undo record is told as what it did, what failed, began or came back.
static NSDictionary<NSString *, NSArray<NSString *> *> *Kinds(void) {
    return @{@"setting": @[@"setting"], @"keep": @[@"keep"], @"undo": @[@"action", @"failed", @"began", @"restored"],
             @"review": @[@"review", @"reviews"], @"quiet": @[@"quiet"], @"run": @[@"run"], @"ask": @[@"ask"],
             @"notice": @[@"notice"], @"investigate": @[@"investigate"]};
}

/// Seconds back from now for --since: "30m", "2h", "1d", "1w", "45s" or "today", the time since midnight. 0 when
/// the value is none of these.
static NSTimeInterval SinceSeconds(NSString *v, NSDate *now) {
    if ([v isEqualToString:@"today"])
        return MAX(1.0, [now timeIntervalSinceDate:[NSCalendar.currentCalendar startOfDayForDate:now]]);
    if (v.length < 2 || v.length > 7) return 0;
    NSString *digits = [v substringToIndex:v.length - 1];
    NSCharacterSet *notDigit = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    if ([digits rangeOfCharacterFromSet:notDigit].location != NSNotFound || digits.integerValue < 1) return 0;
    NSDictionary *unit = @{@"s": @1, @"m": @60, @"h": @3600, @"d": @86400, @"w": @604800};
    NSNumber *u = unit[[v substringFromIndex:v.length - 1]];
    return u ? (NSTimeInterval)digits.integerValue * u.doubleValue : 0;
}

static int LogVerb(MMArgs *a) {
    if (a.words.count) return [a usageError];
    NSString *lim = [a option:@"--limit"];
    // integerValue reads '5x' as 5, so the scanner must reach the end of the value.
    NSInteger n = 50;
    if (lim || [a has:@"--limit"]) {
        NSScanner *sc = lim ? [NSScanner scannerWithString:lim] : nil;
        if (!sc || ![sc scanInteger:&n] || !sc.isAtEnd || n < 1 || n > 100000) { [a error:@"--limit takes a number from 1"]; return [a usageError]; }
    }
    NSUInteger most = (NSUInteger)n;
    NSDate *now = NSDate.date;
    NSString *since = [a option:@"--since"], *kind = [a option:@"--kind"];
    NSTimeInterval maxAge = 0;
    if (since || [a has:@"--since"]) {
        maxAge = SinceSeconds(since, now);
        if (maxAge <= 0) { [a error:@"--since takes a span such as 30m, 2h, 1d or 1w, or today"]; return [a usageError]; }
    }
    NSArray<NSString *> *kinds = nil;
    if (kind || [a has:@"--kind"]) {
        kinds = kind ? Kinds()[kind] : nil;
        if (!kinds) {
            [a error:@"--kind takes one of %@", [[Kinds().allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]];
            return [a usageError];
        }
    }
    MMLog *log = MMLog.shared;
    if (!log) { [a error:@"the log cannot be opened"]; return MMExitFailed; }
    // The verb reads the same entries the window shows, as many as asked for and back as far as --since says. A
    // kind is picked from all a read reaches, then cut to the limit, so --limit counts entries of that kind.
    MMWindowLog *l = MMWindowLogRead(log, now, kinds ? 100000 : most, maxAge);
    NSMutableArray<MMWindowLogEntry *> *entries = [NSMutableArray new];
    for (MMWindowLogEntry *e in l.entries) {
        if (entries.count >= most) break;
        if (!kinds || [kinds containsObject:e.kind ?: @""]) [entries addObject:e];
    }
    if (a.json) {
        NSMutableArray *j = [NSMutableArray new];
        for (MMWindowLogEntry *e in entries) [j addObject:MMWindowLogEntryJSON(e)];
        NSMutableDictionary *out = [@{@"entries": j, @"note": l.note ?: NSNull.null, @"limit": @(most)} mutableCopy];
        if (since) out[@"since"] = since;
        if (kind) out[@"kind"] = kind;
        [a printJSON:out];
        return 0;
    }
    if (l.note) [a print:@"%@", l.note];
    if (!entries.count && (kinds || maxAge > 0)) [a print:@"No entries%@%@.", kind ? [@" of kind " stringByAppendingString:kind] : @"", since ? [@" since " stringByAppendingString:since] : @""];
    NSString *day = nil;
    for (MMWindowLogEntry *e in entries) {
        if (![e.day isEqualToString:day]) { day = e.day; [a print:@"%@", day]; }
        [a print:@"  %@", e.sentence];
        [a print:@"    %@", e.detail];
        if (e.more) [a print:@"    %@", e.more];
    }
    return 0;
}

MMVerbSpec *MMLogVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"log" usage:@"log [--limit <n>] [--since <span>] [--kind <kind>] [--json]   what MinMacs did and decided, and each setting that changed, newest first, 50 entries unless --limit says; --since 30m, 2h, 1d, 1w or today and --kind setting, keep, undo, review, quiet, run, ask, notice or investigate show only those"
                             mutates:NO run:^int(MMArgs *a) { return LogVerb(a); }];
    v.reads = MMVerbReadsNoWorktrees;
    return v;
}
