// The pace, MMPace.h: the fit, the decision, and the minute timer that keeps the points and starts the runs.
#import "Core/MMStabilization.h"
#import "Core/MMPace.h"
#import "Core/Graph/MMHistory.h"
#import "Core/Graph/MMHistoryWeek.h"
#import "Core/Graph/MMGraph.h"
#import "Core/Know/MMClutter.h"
#import "Core/Review/MMReview.h"
#import "Core/Act/MMAct.h"
#import "Core/Act/MMTrashPurge.h"
#import "Core/Runtime/MMRuntime.h"
#import <os/lock.h>
#import <os/log.h>
#import <sys/mount.h>

NSString *const MMPaceSeries = @"core.disk.free.recent";
NSString *const MMPaceTable = @"pace";

const NSTimeInterval MMPaceMinInterval = 600;
const NSTimeInterval MMPaceMaxInterval = 6 * 3600;
const NSTimeInterval MMPaceWindow = 3 * 3600;
const NSTimeInterval MMPaceMaxPairGap = 30 * 60;
const NSTimeInterval MMPaceStaleAfter = 2 * 3600;
const NSTimeInterval MMPaceSilentAfter = 15 * 60;
const NSInteger MMPaceMinPoints = 4;
const NSTimeInterval MMPaceMinSpan = 20 * 60;
const NSTimeInterval MMPaceTrashWindowDefault = 24 * 3600;
const NSTimeInterval MMPaceTrashWindowFloor = 3600;

static const NSTimeInterval kBucket = 300;              // one point per 5 minutes
static const NSTimeInterval kKeep = 12 * 3600;          // the series keeps 12 hours
static const double kUrgentHours = 6, kBusyHours = 48;
static const double kRunsBeforeFull = 12;               // the interval gives about 12 runs before the limit
static const double kWindowShare = 4;                   // the Trash window is a quarter of the time to the limit

static const double GiB = 1073741824.0;

static os_log_t PaceLog(void) {
    static os_log_t l; static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("no.guerrilla.minmacs", "pace"); });
    return l;
}

#pragma mark - The fit

static int CompareDoubles(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

MMPaceFit MMPaceFitOf(NSData *points, NSTimeInterval now) {
    MMPaceFit f = {NO, 0, 0, 0, 0, 0, 0};
    const MMTrendPoint *p = points.bytes;
    NSUInteger n = points.length / sizeof *p;
    // The points in the window, oldest first, that hold a real value. The log keeps them oldest first already.
    NSMutableData *keptData = [NSMutableData dataWithLength:MAX(n, 1) * sizeof(MMTrendPoint)];
    MMTrendPoint *kept = keptData.mutableBytes;
    NSUInteger k = 0;
    for (NSUInteger i = 0; i < n; i++) {
        if (!isfinite(p[i].at) || !isfinite(p[i].value) || p[i].value < 0) continue;
        if (p[i].at > now || p[i].at < now - MMPaceWindow) continue;
        if (k && p[i].at <= kept[k - 1].at) continue;   // one value per time, in order
        kept[k++] = p[i];
    }
    f.points = (NSInteger)k;
    if (!k) return f;
    f.span = kept[k - 1].at - kept[0].at;
    f.newestFree = kept[k - 1].value;
    f.newestAt = kept[k - 1].at;
    if (now - f.newestAt >= MMPaceStaleAfter) return f;   // nothing newer was measured, so there is no rate now
    if (f.points < MMPaceMinPoints || f.span < MMPaceMinSpan) return f;
    // Theil-Sen over the pairs no further apart than the pair gap: a pair across a longer gap is never fitted.
    NSMutableData *slopeData = [NSMutableData dataWithLength:k * k / 2 * sizeof(double) + sizeof(double)];
    double *slopes = slopeData.mutableBytes;
    NSUInteger m = 0;
    for (NSUInteger i = 0; i < k; i++)
        for (NSUInteger j = i + 1; j < k; j++) {
            double dt = kept[j].at - kept[i].at;
            if (dt > MMPaceMaxPairGap) break;
            slopes[m++] = (kept[j].value - kept[i].value) / dt;
        }
    f.pairs = (NSInteger)m;
    if (m < 3) return f;
    qsort(slopes, m, sizeof *slopes, CompareDoubles);
    double median = m % 2 ? slopes[m / 2] : (slopes[m / 2 - 1] + slopes[m / 2]) / 2;
    f.measured = YES;
    f.fillBytesPerHour = -median * 3600;   // free space that falls is a disk that fills
    if (f.fillBytesPerHour == 0) f.fillBytesPerHour = 0;   // no -0 in the words
    return f;
}

#pragma mark - The decision

NSString *MMPaceLevelName(MMPaceLevel level) {
    switch (level) {
        case MMPaceCalm: return @"calm";
        case MMPaceBusy: return @"busy";
        case MMPaceUrgent: return @"urgent";
        case MMPaceFull: return @"full";
    }
    return @"calm";
}

uint64_t MMPaceLimit(uint64_t total) { return MAX(10ull << 30, total / 20); }

NSTimeInterval MMPaceIntervalFor(double hours) {
    if (!(hours >= 0) || !isfinite(hours) || hours > kBusyHours) return 0;
    return MIN(MMPaceMaxInterval, MAX(MMPaceMinInterval, hours * 3600 / kRunsBeforeFull));
}

NSTimeInterval MMPaceTrashWindowFor(double hours) {
    if (!(hours >= 0) || !isfinite(hours)) return MMPaceTrashWindowDefault;
    return MIN(MMPaceTrashWindowDefault, MAX(MMPaceTrashWindowFloor, hours * 3600 / kWindowShare));
}

MMPaceDecision MMPaceDecide(MMPaceFit fit, uint64_t freeBytes, uint64_t totalBytes) {
    MMPaceDecision d = {MMPaceCalm, MMPaceLimit(totalBytes), -1, 0, NO, MMPaceTrashWindowDefault};
    if (totalBytes && freeBytes <= d.limitBytes) {
        d.level = MMPaceFull; d.hoursToLimit = 0;
    } else if (fit.measured && fit.fillBytesPerHour > 0) {
        d.hoursToLimit = (double)(freeBytes - d.limitBytes) / fit.fillBytesPerHour;
        d.level = d.hoursToLimit <= kUrgentHours ? MMPaceUrgent : d.hoursToLimit <= kBusyHours ? MMPaceBusy : MMPaceCalm;
    }
    if (d.level == MMPaceCalm) return d;   // the backstop schedule alone, and the full 24 hours of undo
    d.interval = MMPaceIntervalFor(d.hoursToLimit);
    d.deeper = d.level >= MMPaceUrgent;
    d.trashWindow = MMPaceTrashWindowFor(d.hoursToLimit);
    return d;
}

/// Tenths under 10 h, whole hours from there. The choice reads the value as shown: 9.96 h shows as "10 h", never "10.0 h".
static NSString *Hours(double h) {
    return round(h * 10) < 100 ? [NSString stringWithFormat:@"%.1f h", h] : [NSString stringWithFormat:@"%.0f h", h];
}

NSString *MMPaceWords(MMPaceFit fit, MMPaceDecision d) {
    if (!fit.measured) return [NSString stringWithFormat:@"rate not measured yet (%ld points over %.0f min), %@",
                               (long)fit.points, fit.span / 60, d.level == MMPaceFull ? @"at the limit now" : @"time to full unknown"];
    NSString *rate = [NSString stringWithFormat:@"rate %.1f GiB/h", fit.fillBytesPerHour / GiB];
    if (d.level == MMPaceFull) return [rate stringByAppendingString:@", at the limit now"];
    if (d.hoursToLimit < 0) return [rate stringByAppendingString:@", not filling"];
    return [NSString stringWithFormat:@"%@, time to full %@", rate, Hours(d.hoursToLimit)];
}

static id Num(double x, BOOL ok) { return ok && isfinite(x) ? @(x) : (id)NSNull.null; }

NSDictionary *MMPaceJSON(MMPaceFit fit, MMPaceDecision d, uint64_t freeBytes, uint64_t totalBytes) {
    return @{@"measured": @(fit.measured), @"level": MMPaceLevelName(d.level),
             @"fillBytesPerHour": Num(round(fit.fillBytesPerHour), fit.measured),
             @"hoursToLimit": Num(round(d.hoursToLimit * 10) / 10, d.hoursToLimit >= 0),
             @"limitBytes": @(d.limitBytes), @"freeBytes": @(freeBytes), @"totalBytes": @(totalBytes),
             @"points": @(fit.points), @"spanMinutes": @(round(fit.span / 60)),
             @"intervalSeconds": @(d.interval), @"deeper": @(d.deeper), @"trashWindowHours": @(round(d.trashWindow / 360) / 10),
             @"words": MMPaceWords(fit, d)};
}

#pragma mark - The running pace

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static MMPaceFit gFit;
static MMPaceDecision gDecision = {MMPaceCalm, 0, -1, 0, NO, 0};
static NSTimeInterval gLastRun, gLastPurge, gLastPrune;
static BOOL gSeeded;
static BOOL gTicked;
static dispatch_source_t gTimer;

MMPaceDecision MMPaceCurrent(MMPaceFit *fit) {
    os_unfair_lock_lock(&gLock);
    MMPaceDecision d = gDecision;
    if (fit) *fit = gFit;
    os_unfair_lock_unlock(&gLock);
    if (!d.trashWindow) d.trashWindow = MMPaceTrashWindowDefault;
    return d;
}

NSTimeInterval MMPaceLastRunAt(MMLog *log) {
    MMLogEntry *last = log ? [log rows:@[MMPaceTable] before:0 limit:1].firstObject : nil;
    NSTimeInterval at = last.at.timeIntervalSince1970;
    return at > 0 && isfinite(at) ? at : 0;
}

BOOL MMPaceRunDue(MMPaceDecision d, NSTimeInterval lastRun, NSTimeInterval now) {
    if (d.interval <= 0) return NO;
    if (lastRun > now) return NO;   // it ran just now as far as this clock can tell
    return now - lastRun >= MAX(d.interval, MMPaceMinInterval);
}

static void DiskNow(uint64_t *freeBytes, uint64_t *totalBytes);

MMPaceDecision MMPaceNow(MMPaceFit *fit) {
    os_unfair_lock_lock(&gLock);
    BOOL ticked = gTicked;
    os_unfair_lock_unlock(&gLock);
    // On main in the app the log is never read: before the first tick the pace says nothing yet.
    if (ticked || (NSThread.isMainThread && NSBundle.mainBundle.bundleIdentifier.length)) return MMPaceCurrent(fit);
    MMLog *log = MMLog.shared;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    uint64_t f, t;
    DiskNow(&f, &t);
    MMPaceFit x = log ? MMPaceFitOf([log points:MMPaceSeries since:[NSDate dateWithTimeIntervalSince1970:now - MMPaceWindow]], now)
                      : (MMPaceFit){NO, 0, 0, 0, 0, 0, 0};
    if (fit) *fit = x;
    return MMPaceDecide(x, f, t);
}

BOOL MMPaceDeeper(void) { return MMPaceCurrent(NULL).deeper; }

NSInteger MMPaceModeFor(NSInteger mode) { return mode == MMModeProactive && MMPaceDeeper() ? MMModeEager : mode; }

void MMPaceNote(MMLog *log, double freeBytes, NSTimeInterval at) {
    if (!log || !(freeBytes >= 0) || !isfinite(at)) return;
    [log addPoint:MMPaceSeries value:freeBytes at:[NSDate dateWithTimeIntervalSince1970:at] bucket:kBucket];
    if (at - gLastPrune >= 3600) { gLastPrune = at; [log prunePoints:MMPaceSeries before:[NSDate dateWithTimeIntervalSince1970:at - kKeep]]; }
}

/// Free and total bytes on the home volume, from statfs. A check may set both through the environment.
static void DiskNow(uint64_t *freeBytes, uint64_t *totalBytes) {
    struct statfs s;
    *freeBytes = 0; *totalBytes = 0;
    if (statfs(NSHomeDirectory().fileSystemRepresentation, &s) == 0) {
        *freeBytes = (uint64_t)s.f_bavail * s.f_bsize;
        *totalBytes = (uint64_t)s.f_blocks * s.f_bsize;
    }
#ifdef MM_TESTS
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    if ([env[@"MINMACS_TEST_DISK_FREE"] length]) *freeBytes = (uint64_t)[env[@"MINMACS_TEST_DISK_FREE"] longLongValue];
    if ([env[@"MINMACS_TEST_DISK_TOTAL"] length]) *totalBytes = (uint64_t)[env[@"MINMACS_TEST_DISK_TOTAL"] longLongValue];
#endif
}

NSDictionary *MMPaceNowJSON(MMLog *log, NSTimeInterval now) {
    log = log ?: MMLog.shared;
    if (now <= 0) now = NSDate.date.timeIntervalSince1970;
    uint64_t f, t;
    DiskNow(&f, &t);
    // The whole series, 12 hours of points, so the newest is known even when it is older than the window.
    NSData *points = [log points:MMPaceSeries since:nil];
    MMPaceFit fit = points ? MMPaceFitOf(points, now) : (MMPaceFit){NO, 0, 0, 0, 0, 0, 0};
    MMPaceDecision d = MMPaceDecide(fit, f, t);
    NSMutableDictionary *j = [MMPaceJSON(fit, d, f, t) mutableCopy];
    NSTimeInterval newest = 0;
    const MMTrendPoint *p = points.bytes;
    for (NSUInteger i = 0; i < points.length / sizeof *p; i++) if (p[i].at <= now) newest = MAX(newest, p[i].at);
    j[@"newestAt"] = newest > 0 ? @(newest) : NSNull.null;
    // && gives an int in C, and --json would print 1.
    j[@"measuring"] = @((BOOL)(newest > 0 && now - newest < MMPaceSilentAfter));
    j[@"stale"] = @((BOOL)(newest > 0 && now - newest >= MMPaceStaleAfter));
    MMLogEntry *last = log ? [log rows:@[MMPaceTable] before:0 limit:1].firstObject : nil;
    j[@"lastRun"] = last ? @(last.at.timeIntervalSince1970) : NSNull.null;
    j[@"lastRunWhy"] = [last.body[@"why"] isKindOfClass:NSString.class] ? last.body[@"why"] : NSNull.null;
    return j;
}

/// The newest minute of the disk ring MMHistory holds, in bytes, or -1.
static double NewestDisk(MMHistoryView *v) {
    MMHistoryRing *r = v.disk;
    if (!r) return -1;
    for (NSInteger i = MMHistoryMinutes - 1; i >= MMHistoryMinutes - 5; i--) {
        MMHistoryMinute m = [r minuteAt:(NSUInteger)i];
        if (m.passes && m.megabytes >= 0) return m.megabytes * 1048576.0;
    }
    return -1;
}

/// Each ended hour that has 5-minute points and no hourly point yet gets one, their mean. The points are in the log, so
/// an hour MinMacs quit in is kept at the next start. Once an hour. Pace queue only.
static void KeepHours(MMLog *log, NSTimeInterval now) {
    static NSTimeInterval kept;
    NSTimeInterval current = floor(now / 3600) * 3600, from = current - kKeep;
    if (kept == current) return;
    kept = current;
    NSDate *since = [NSDate dateWithTimeIntervalSince1970:from];
    NSData *have = [log points:MMHistoryWeekDisk since:since], *points = [log points:MMPaceSeries since:since];
    const MMTrendPoint *h = have.bytes, *p = points.bytes;
    for (NSTimeInterval hour = from; hour < current; hour += 3600) {
        BOOL held = NO;
        for (NSUInteger i = 0; i < have.length / sizeof *h; i++) held |= h[i].at >= hour && h[i].at < hour + 3600;
        double sum = 0;
        NSUInteger n = 0;
        for (NSUInteger i = 0; i < points.length / sizeof *p; i++)
            if (p[i].at >= hour && p[i].at < hour + 3600) { sum += p[i].value; n++; }
        if (n && !held) MMHistoryWeekWrite(log, hour, -1, sum / n, now);   // -1: no memory is measured here
    }
}

static void Run(MMPaceFit fit, MMPaceDecision d, uint64_t freeBytes, NSTimeInterval now, MMLog *log) {
    NSString *why = MMPaceWords(fit, d);
    os_log(PaceLog(), "cleanup run: %{public}@, %{public}@, every %.0f min%{public}s", why, MMPaceLevelName(d.level),
           d.interval / 60, d.deeper ? ", one tier deeper" : "");
    [log append:MMPaceTable rid:nil expert:@"core" subject:@"disk" state:@"run"
           body:@{@"why": why, @"level": MMPaceLevelName(d.level), @"fillBytesPerHour": Num(round(fit.fillBytesPerHour), fit.measured),
                  @"hoursToLimit": Num(d.hoursToLimit, d.hoursToLimit >= 0), @"freeBytes": @(freeBytes),
                  @"intervalSeconds": @(d.interval), @"deeper": @(d.deeper), @"trashWindowSeconds": @(d.trashWindow)}];
    // Rows older than the interval are scanned now, then Noo-Noo is reviewed, and its mode pass acts on what it finds.
    NSTimeInterval within = d.interval;
    dispatch_async(MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY), ^{
        [MMClutterCatalog.shared scanDueWithin:within];
        // The scan's change asks the graph for a rebuild. The review reads the newest snapshot, so it waits a little.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), MMQueue(@"core", @"pace", QOS_CLASS_UTILITY), ^{
            if (MMReviewAutomatic(@"noonoo")) [MMReviewBroker.shared wake:@"pace" expert:@"noonoo"];
        });
    });
}

NSTimeInterval MMPaceRetryAfter(NSInteger failures) {
    return failures < 1 ? 0 : MIN(3600, 60 * pow(2, MIN(failures, 10) - 1));
}

/// YES once the log is open. A log that did not open at the start would else stay shut until MinMacs starts again, and
/// nothing would be measured until then. Pace queue only.
static BOOL LogOpens(MMLog *log) {
    static NSInteger failures;
    static NSTimeInterval next;                  // on the clock that also runs while the Mac sleeps
    if (log.isOpen) return YES;
    NSTimeInterval up = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9;
    // The first failure was the open at the start. The timer turns once a minute, so half a turn early is due.
    if (failures && up + 30 < next) return NO;
    if (failures && [log reopen]) {
        os_log(PaceLog(), "the log opened after %ld failed tries: measuring again", (long)failures);
        failures = 0;
        return YES;
    }
    failures++;
    next = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9 + MMPaceRetryAfter(failures);
    os_log_error(PaceLog(), "the log does not open, so the disk is not measured: next try in %.0f min", MMPaceRetryAfter(failures) / 60);
    return NO;
}

void MMPaceTick(void) {
    MMLog *log = MMLog.shared;
    if (!log || !LogOpens(log)) return;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    uint64_t f, t;
    DiskNow(&f, &t);
    double newest = NewestDisk(MMHistory.shared.latest);
    if (newest >= 0) MMPaceNote(log, newest, now);
    else if (t) {   // no graph fills the history, as in the release app: the volume's own number, and the hours from it
        MMPaceNote(log, f, now);
        KeepHours(log, now);
    }
    MMPaceFit fit = MMPaceFitOf([log points:MMPaceSeries since:[NSDate dateWithTimeIntervalSince1970:now - MMPaceWindow]], now);
    MMPaceDecision d = MMPaceDecide(fit, f, t);
    os_unfair_lock_lock(&gLock);
    gFit = fit; gDecision = d; gTicked = YES;
    os_unfair_lock_unlock(&gLock);
    if (!MMLegacyEffectsAllowed()) return;
    // The last run before a restart counts too, so a restart never runs sooner than the interval allows.
    // A row from a clock that ran ahead counts as now, so it holds the next run for the interval and no longer.
    if (!gSeeded) { gSeeded = YES; gLastRun = MIN(MAX(gLastRun, MMPaceLastRunAt(log)), now); }
    if (MMPaceRunDue(d, gLastRun, now)) {
        gLastRun = now;
        Run(fit, d, f, now, log);
    }
    if (now - gLastPurge >= MMPaceMinInterval) {
        gLastPurge = now;
        MMTrashPurgeResult *r = MMTrashPurge(now, d.trashWindow, MMTrashPurgeOwnOn(), NO);
        if (r.deleted || r.ownDeleted) [MMGraph.shared rebuild:@"pace.purge"];
    }
}

void MMPaceStart(void) {
    if (gTimer) return;
    dispatch_queue_t q = MMQueue(@"core", @"pace", QOS_CLASS_UTILITY);
    gTimer = MMTimer(q, 60, 10, ^{ MMPaceTick(); });
    // A read-only tick only measures, so the first need not wait a minute.
    if (!MMLegacyEffectsAllowed()) dispatch_async(q, ^{ MMPaceTick(); });
}

void MMPaceStop(void) {
    if (gTimer) dispatch_source_cancel(gTimer);
    gTimer = nil;
}
