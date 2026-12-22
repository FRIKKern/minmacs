// The hourly points of the last days, MMHistoryWeek.h. Written from what MMHistory already holds, never sampled.
#import "Core/Graph/MMHistoryWeek.h"

NSString *const MMHistoryWeekMemory = @"core.memory.used";
NSString *const MMHistoryWeekDisk = @"core.disk.free";

// The migration actor needs only the two series names, never the graph or log.
#ifndef MM_ACTOR_BUILD
#import "Core/Runtime/MMRuntime.h"
#import <stdatomic.h>

static atomic_uint gWrites, gMainWrites, gReads;
NSUInteger MMHistoryWeekWrites(void) { return atomic_load(&gWrites); }
NSUInteger MMHistoryWeekMainWrites(void) { return atomic_load(&gMainWrites); }
NSUInteger MMHistoryWeekReads(void) { return atomic_load(&gReads); }

static dispatch_queue_t Queue(void) { return MMQueue(@"core", @"history.week", QOS_CLASS_UTILITY); }

static NSInteger DaysInRange(NSInteger days) { return MIN(MAX(days, 1), MMHistoryWeekKeepDays); }
static BOOL ValidBytes(double value) { return value >= 0 && value < 0x1p63; }
static BOOL ValidTime(NSTimeInterval time) { return fabs(time) < 0x1p53; }

void MMHistoryWeekWrite(MMLog *log, NSTimeInterval hourStart, double memoryUsed, double diskFree, NSTimeInterval now) {
    if (!log || !ValidTime(now) || !ValidTime(hourStart)) return;
    NSTimeInterval current = floor(now / 3600) * 3600;
    if (hourStart >= current) return;
    atomic_fetch_add(&gWrites, 1);
    if (NSThread.isMainThread) atomic_fetch_add(&gMainWrites, 1);
    NSDate *at = [NSDate dateWithTimeIntervalSince1970:hourStart];
    if (ValidBytes(memoryUsed)) [log addPoint:MMHistoryWeekMemory value:memoryUsed at:at bucket:3600];
    if (ValidBytes(diskFree)) [log addPoint:MMHistoryWeekDisk value:diskFree at:at bucket:3600];
    NSDate *keep = [NSDate dateWithTimeIntervalSince1970:current - MMHistoryWeekKeepDays * 86400.0];
    [log prunePoints:MMHistoryWeekMemory before:keep];
    [log prunePoints:MMHistoryWeekDisk before:keep];
}

MMHistoryHourDone MMHistoryWeekKeeper(MMLog *log) {
    return ^(NSTimeInterval hourStart, double memoryUsed, double diskFree) {
        // The graph queue hands it over mid-build. The write waits on its own queue, so the build never waits on SQLite.
        dispatch_async(Queue(), ^{
            MMLog *to = log ?: MMLog.shared;
            MMHistoryWeekWrite(to, hourStart, memoryUsed, diskFree, NSDate.date.timeIntervalSince1970);
        });
    };
}

void MMHistoryWeekStart(void) { MMHistory.shared.onHour = MMHistoryWeekKeeper(nil); }
void MMHistoryWeekStop(void) { MMHistory.shared.onHour = nil; }

NSArray *MMHistoryWeekHours(MMLog *log, NSString *series, NSTimeInterval now, NSInteger days, NSTimeInterval *firstAt) {
    NSInteger hours = DaysInRange(days) * 24;
    BOOL valid = ValidTime(now);
    if (!valid) now = 0;
    long long last = (long long)floor(now / 3600) - 1, first = last - hours + 1;
    if (firstAt) *firstAt = (NSTimeInterval)first * 3600;
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:(NSUInteger)hours];
    for (NSInteger i = 0; i < hours; i++) [out addObject:NSNull.null];
    if (!valid) return out;
    atomic_fetch_add(&gReads, 1);
    NSData *data = [log points:series since:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)first * 3600]];
    const MMTrendPoint *p = data.bytes;
    for (NSUInteger i = 0; i < data.length / sizeof *p; i++) {
        if (!ValidTime(p[i].at) || !ValidBytes(p[i].value)) continue;
        long long h = (long long)floor(p[i].at / 3600);
        if (h < first || h > last) continue;
        out[(NSUInteger)(h - first)] = @((uint64_t)round(p[i].value));
    }
    return out;
}

NSTimeInterval MMHistoryWeekNewestEnd(MMLog *log, NSString *series, NSTimeInterval now) {
    if (!ValidTime(now)) return 0;
    NSData *data = [log points:series since:nil];
    const MMTrendPoint *p = data.bytes;
    NSTimeInterval current = floor(now / 3600) * 3600, newest = 0;
    for (NSUInteger i = 0; i < data.length / sizeof *p; i++)
        if (ValidBytes(p[i].value) && p[i].at > 0 && p[i].at < current) newest = MAX(newest, floor(p[i].at / 3600) * 3600 + 3600);
    return newest;
}

BOOL MMHistoryWeekStale(NSTimeInterval newestEnd, NSTimeInterval now) {
    return newestEnd > 0 && now - newestEnd >= MMHistoryWeekStaleHours * 3600.0;
}

MMHistoryWeekTrend MMHistoryWeekTrendOf(NSArray *values) {
    MMHistoryWeekTrend t = {NO, 0, 0, 0, 0, -1, NO};
    double n = 0, sx = 0, sy = 0, sxx = 0, sxy = 0;
    NSInteger first = -1, last = -1;
    for (NSInteger i = 0; i < (NSInteger)values.count; i++) {
        if (![values[i] isKindOfClass:NSNumber.class]) continue;
        double x = i, y = [values[i] doubleValue];
        if (!ValidBytes(y)) continue;
        n++; sx += x; sy += y; sxx += x * x; sxy += x * y;
        if (first < 0) first = i;
        last = i;
    }
    t.hours = (NSInteger)n;
    t.stale = last >= 0 && (NSInteger)values.count - 1 - last >= MMHistoryWeekStaleHours;
    if (t.stale || t.hours < MMHistoryWeekTrendHours) return t;
    double d = n * sxx - sx * sx;
    if (d <= 0) return t;
    t.measured = YES;
    t.spanHours = last - first;
    t.perDayBytes = (n * sxy - sx * sy) / d * 24;
    t.newestBytes = [values[(NSUInteger)last] doubleValue];
    if (t.perDayBytes < 0) t.fullInDays = t.newestBytes / -t.perDayBytes;
    return t;
}

static id MB(id v) { return [v isKindOfClass:NSNumber.class] ? @(round([v doubleValue] / 1048576.0)) : NSNull.null; }

NSDictionary *MMHistoryWeekJSON(MMLog *log, NSTimeInterval now, NSInteger days) {
    NSTimeInterval from = 0;
    NSArray *memory = MMHistoryWeekHours(log, MMHistoryWeekMemory, now, days, &from), *disk = MMHistoryWeekHours(log, MMHistoryWeekDisk, now, days, NULL);
    NSMutableArray *memoryMB = [NSMutableArray new], *diskMB = [NSMutableArray new], *points = [NSMutableArray new];
    NSUInteger heldMemory = 0, heldDisk = 0;
    for (NSUInteger i = 0; i < memory.count; i++) {
        id m = MB(memory[i]), d = MB(disk[i]);
        [memoryMB addObject:m]; [diskMB addObject:d];
        heldMemory += m != NSNull.null; heldDisk += d != NSNull.null;
        if (m != NSNull.null || d != NSNull.null) [points addObject:@{@"at": @(from + i * 3600.0), @"memoryUsedMB": m, @"diskFreeMB": d}];
    }
    MMHistoryWeekTrend t = MMHistoryWeekTrendOf(disk);
    NSTimeInterval newest = MMHistoryWeekNewestEnd(log, MMHistoryWeekDisk, now);
    NSDictionary *trend = @{@"hours": @(t.hours), @"newestAt": newest > 0 ? @(newest) : NSNull.null, @"stale": @(MMHistoryWeekStale(newest, now)),
                            @"perDayBytes": t.measured ? @(round(t.perDayBytes)) : NSNull.null,
                            @"fullInDays": t.measured && isfinite(t.fullInDays) && t.fullInDays >= 0 ? @(round(t.fullInDays * 10) / 10) : NSNull.null};
    return @{@"days": @(DaysInRange(days)), @"diskTrend": trend, @"hours": @(memory.count), @"stepSeconds": @3600, @"keepDays": @(MMHistoryWeekKeepDays),
             @"from": @(from), @"to": @(from + memory.count * 3600.0), @"memoryUsedMB": memoryMB, @"diskFreeMB": diskMB,
             @"held": @{@"memory": @(heldMemory), @"disk": @(heldDisk)}, @"points": points};
}
#endif
