// `minmacs history`: the last hour that Core holds in memory, from Graph/MMHistory.h.
// In the app it reads the copy the latest snapshot carries. A cold CLI has no hour, since the hour is in memory only.
// `minmacs history --days 7`: the hourly points of Graph/MMHistoryWeek.h, read from the log, so a cold CLI has them too.
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#import "UI/MMFormat.h"
#import "UI/Window/MMWindowModel.h"

static NSString *Last(MMHistoryRing *r, BOOL cpu) {
    if (!r) return nil;
    for (NSInteger i = MMHistoryMinutes - 1; i >= 0; i--) {
        MMHistoryMinute m = [r minuteAt:(NSUInteger)i];
        if (!m.passes) continue;
        return cpu ? [NSString stringWithFormat:@"%.0f %%", m.cpuPercent]
                   : [NSByteCountFormatter stringFromByteCount:(long long)(m.megabytes * 1048576.0) countStyle:NSByteCountFormatterCountStyleMemory];
    }
    return nil;
}

static NSUInteger Filled(MMHistoryRing *r) {
    NSUInteger n = 0;
    for (NSUInteger i = 0; i < MMHistoryMinutes; i++) if ([r minuteAt:i].passes) n++;
    return n;
}

/// The hours that hold a value, and how long ago the first of them began, as a line says it.
static NSString *Held(NSArray *values, NSString *name, BOOL disk) {
    NSInteger first = -1, n = 0, last = -1;
    for (NSInteger i = 0; i < (NSInteger)values.count; i++) if (values[i] != NSNull.null) { if (first < 0) first = i; last = i; n++; }
    if (!n) return [NSString stringWithFormat:@"%@: no hour kept yet.", name];
    NSString *now = [NSByteCountFormatter stringFromByteCount:[values[last] longLongValue]
                                                   countStyle:disk ? NSByteCountFormatterCountStyleFile : NSByteCountFormatterCountStyleMemory];
    return [NSString stringWithFormat:@"%@: %ld of %lu hours kept, the first %ld h ago, the newest %@.", name, (long)n,
            (unsigned long)values.count, (long)((NSInteger)values.count - first), now];
}

/// The disk's trend in one sentence: how much free space fell or grew, how much a day, and when the disk is full at that
/// pace. Under a day of kept hours it says how many it has and claims nothing. Sizes count in thousands, DESIGN.md rule 10.
static NSString *DiskTrend(MMHistoryWeekTrend t) {
    if (!t.measured)
        return [NSString stringWithFormat:@"Disk trend: not measured yet. It needs a day of kept hours and has %ld of %d.",
                (long)t.hours, MMHistoryWeekTrendHours];
    NSString *span = t.spanHours < 48 ? MMPlural(t.spanHours, @"hour") : MMPlural(lround(t.spanHours / 24.0), @"day");
    double perDay = fabs(t.perDayBytes);
    if (perDay < 1e8) return [NSString stringWithFormat:@"Disk free held steady over %@, within 100 MB a day.", span];
    NSString *moved = MMWindowSizeText((uint64_t)llround(perDay * t.spanHours / 24.0), YES);
    NSString *line = [NSString stringWithFormat:@"Disk free %@ %@ in %@, about %@ a day.", t.perDayBytes < 0 ? @"fell" : @"grew",
                      moved, span, MMWindowSizeText((uint64_t)llround(perDay), YES)];
    if (t.fullInDays < 0) return line;
    NSString *full = t.fullInDays < 1 ? @"within a day" : [NSString stringWithFormat:@"in about %@", MMPlural(lround(t.fullInDays), @"day")];
    return [NSString stringWithFormat:@"%@ At that pace the disk is full %@.", line, full];
}

/// The disk's pace in one line, Core/MMPace.h: how fast it fills, how long until nearly full, and what the pace asks.
static NSString *PaceLine(NSDictionary *p) {
    if (![p[@"measured"] boolValue]) return [NSString stringWithFormat:@"Disk pace: not measured yet, %@ of 5-minute points in the last 3 hours. The schedule runs cleanup meanwhile.", p[@"points"]];
    double per = [p[@"fillBytesPerHour"] doubleValue];
    NSString *rate = fabs(per) < 50e6 ? @"steady" : [NSString stringWithFormat:@"%@ %@ an hour", per > 0 ? @"filling" : @"freeing", MMWindowSizeText((uint64_t)llround(fabs(per)), YES)];
    id h = p[@"hoursToLimit"];
    NSString *full = [h isKindOfClass:NSNumber.class] ? ([h doubleValue] <= 0 ? @", under the limit now" : [NSString stringWithFormat:@", full in about %@ h", h]) : @"";
    NSString *runs = [p[@"intervalSeconds"] doubleValue] > 0 ? [NSString stringWithFormat:@" Cleanup runs every %.0f min%@.", [p[@"intervalSeconds"] doubleValue] / 60, [p[@"deeper"] boolValue] ? @", one tier deeper" : @""]
                                                             : @" Cleanup keeps its schedule.";
    return [NSString stringWithFormat:@"Disk pace: %@%@ (%@, the limit is %@ free).%@", rate, full, p[@"level"], MMWindowSizeText([p[@"limitBytes"] unsignedLongLongValue], YES), runs];
}

/// What came back on disk today, split: freed, and moved to the Trash where it can still come back.
static NSDictionary *Split(void) {
    NSDictionary *s = [MMGains.shared summary:1 now:NSDate.date];
    NSDictionary *t = [s[@"today"] isKindOfClass:NSDictionary.class] ? s[@"today"] : @{};
    id week = [MMGains.shared summary:7 now:NSDate.date][@"total"];
    NSDictionary *w = [week isKindOfClass:NSDictionary.class] ? week : @{};
    return @{@"freedToday": t[@"diskBack"] ?: @0, @"freedTodayPartial": t[@"diskBackPartial"] ?: @NO,
             @"inTrash": w[@"diskInTrash"] ?: @0, @"inTrashPartial": w[@"diskInTrashPartial"] ?: @NO};
}

static NSString *SplitLine(NSDictionary *g) {
    return [NSString stringWithFormat:@"Disk back today: %@ freed; %@ still in the Trash, where it can come back.",
            MMWindowSizeText([g[@"freedToday"] unsignedLongLongValue], YES), MMWindowSizeText([g[@"inTrash"] unsignedLongLongValue], YES)];
}

static BOOL Arguments(MMArgs *a, NSInteger *days) {
    if (a.words.count || ![a hasOnlyFlags:nil valueFlags:@[@"--days"]]) return NO;
    NSInteger n = 0;
    NSString *d = [a option:@"--days"];
    if (d) {
        NSScanner *sc = [NSScanner scannerWithString:d];
        sc.charactersToBeSkipped = nil;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 1 || n > MMHistoryWeekKeepDays) {
            [a error:@"--days takes a whole number from 1 to %d", MMHistoryWeekKeepDays];
            return NO;
        }
    }
    if (days) *days = n;
    return YES;
}

static int Week(MMArgs *a, NSInteger days) {
    MMLog *log = MMLog.shared;
    if (!log) { [a error:@"the log is not open yet"]; return 1; }
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (a.json) {
        NSMutableDictionary *j = [MMHistoryWeekJSON(log, now, days) mutableCopy];
        j[@"app"] = @(a.inApp);
        j[@"pace"] = MMPaceNowJSON(log, now);
        j[@"gains"] = Split();
        [a printJSON:j];
        return 0;
    }
    [a print:@"The last %ld day%@, one value an hour, kept in the log. An hour with none is one the Mac was off or asleep, or MinMacs was not running.",
             (long)days, days == 1 ? @"" : @"s"];
    [a print:@"%@", Held(MMHistoryWeekHours(log, MMHistoryWeekMemory, now, days, NULL), @"Memory used", NO)];
    NSArray *disk = MMHistoryWeekHours(log, MMHistoryWeekDisk, now, days, NULL);
    [a print:@"%@", Held(disk, @"Disk free", YES)];
    [a print:@"%@", DiskTrend(MMHistoryWeekTrendOf(disk))];
    [a print:@"%@", PaceLine(MMPaceNowJSON(log, now))];
    [a print:@"%@", SplitLine(Split())];
    return 0;
}

static int History(MMArgs *a) {
    NSInteger days;
    if (!Arguments(a, &days)) return [a usageError];
    if (days) return Week(a, days);
    MMHistoryView *v = a.inApp ? (a.snapshot.history ?: MMHistory.shared.latest) : MMHistory.shared.latest;
    if (a.json) {
        NSMutableDictionary *j = [v.json mutableCopy];
        j[@"app"] = @(a.inApp);
        if (MMLog.shared) j[@"pace"] = MMPaceNowJSON(MMLog.shared, 0);
        j[@"gains"] = Split();
        [a printJSON:j];
        return 0;
    }
    if (!a.inApp) { [a print:@"No app is running. The last hour lives in the app's memory only, so there is none to show."]; return 0; }
    NSUInteger agents = 0, servers = 0, gone = 0;
    for (MMHistoryRing *r in v.trees) {
        if (r.kind == MMHistoryAgent) agents++; else servers++;
        if (r.goneAt > 0) gone++;
    }
    [a print:@"The last hour: %lu of %d minutes filled, %@ of %d.", (unsigned long)Filled(v.mac), MMHistoryMinutes,
             MMPlural((NSInteger)v.rings, @"ring"), MMHistoryMaxRings];
    NSString *cpu = Last(v.mac, YES), *mem = Last(v.mac, NO), *disk = Last(v.disk, NO);
    if (cpu) [a print:@"Mac: CPU %@, memory used %@.", cpu, mem];
    if (disk) [a print:@"Disk: %@ free.", disk];
    if (MMLog.shared) [a print:@"%@", PaceLine(MMPaceNowJSON(MMLog.shared, 0))];
    [a print:@"%@", SplitLine(Split())];
    [a print:@"%@ and %@, %lu of them gone. %@ started.", MMPlural((NSInteger)agents, @"agent"),
             MMPlural((NSInteger)servers, @"server"), (unsigned long)gone, MMPlural((NSInteger)v.subagentStarts.count, @"subagent")];
    return 0;
}

MMVerbSpec *MMHistoryVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"history" usage:@"history [--days <n>] [--json]   the last hour in memory: Mac, disk, agent and server rings, one value a minute; with --days, memory used and disk free one value an hour over the last 1 to 8 days, kept in the log"
                             mutates:NO run:^int(MMArgs *a) { return History(a); }];
    v.reads = MMVerbReadsNoWorktrees;
    v.validate = ^BOOL(MMArgs *a) { return Arguments(a, NULL); };
    return v;
}
