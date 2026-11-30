// The log verb, cut from MMWindowLog.m: "minmacs log [--limit <n>] [--json]" reads the same entries the window shows,
// through MMWindowLogRead, and prints them by day, or as JSON.
#import "Shell/MMWindowLogParts.h"
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"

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
    MMLog *log = MMLog.shared;
    if (!log) { [a error:@"the log cannot be opened"]; return MMExitFailed; }
    // The verb reads the same entries the window shows, as many as asked for and with no limit in days.
    MMWindowLog *l = MMWindowLogRead(log, NSDate.date, most, 0);
    if (a.json) {
        NSMutableArray *j = [NSMutableArray new];
        for (MMWindowLogEntry *e in l.entries) [j addObject:MMWindowLogEntryJSON(e)];
        [a printJSON:@{@"entries": j, @"note": l.note ?: NSNull.null, @"limit": @(most)}];
        return 0;
    }
    if (l.note) [a print:@"%@", l.note];
    NSString *day = nil;
    for (MMWindowLogEntry *e in l.entries) {
        if (![e.day isEqualToString:day]) { day = e.day; [a print:@"%@", day]; }
        [a print:@"  %@", e.sentence];
        [a print:@"    %@", e.detail];
        if (e.more) [a print:@"    %@", e.more];
    }
    return 0;
}

MMVerbSpec *MMLogVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"log" usage:@"log [--limit <n>] [--json]   what MinMacs did and decided, and each setting that changed, newest first, 50 entries unless --limit says"
                             mutates:NO run:^int(MMArgs *a) { return LogVerb(a); }];
    v.reads = MMVerbReadsNoWorktrees;
    return v;
}
