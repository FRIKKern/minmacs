// The checks of the disk's pace, Core/MMPace.h, and of the Trash emptied of what MinMacs put there, Act/MMTrashPurge.h.
// test/pace.sh builds this with all of Sources/Core and -DMM_TESTS. Usage: pacetest <fixture dir>
// Every file it acts on is a fixture it made inside $MINMACS_HOME. With MINMACS_HOME set, MMUndo moves files into
// $MINMACS_HOME/Trash, the purge looks only there, and the wall refuses any other Trash.
// The purge is given a time in the future, so an undo window passes without waiting for it.
// It prints one line per check, CHECK<tab>name<tab>want<tab>got, and pace.sh hands each to check.
#import "Core/MMCore.h"
#import <sys/stat.h>

static void T(NSString *name, id want, id got) {
    printf("CHECK\t%s\t%s\t%s\n", name.UTF8String, [want description].UTF8String ?: "", [got description].UTF8String ?: "(nil)");
    fflush(stdout);
}
static NSString *YN(BOOL b) { return b ? @"yes" : @"no"; }
static const double GiB = 1073741824.0;
static NSString *gDir;

#pragma mark - The fit

static NSData *Points(NSInteger n, NSTimeInterval start, NSTimeInterval step, double (^value)(NSInteger i, NSTimeInterval at)) {
    NSMutableData *d = [NSMutableData new];
    for (NSInteger i = 0; i < n; i++) {
        MMTrendPoint p = {start + i * step, value(i, start + i * step)};
        [d appendBytes:&p length:sizeof p];
    }
    return d;
}
static NSData *Join(NSData *a, NSData *b) { NSMutableData *d = [a mutableCopy]; [d appendData:b]; return d; }
static NSString *Rate(MMPaceFit f) { return f.measured ? [NSString stringWithFormat:@"%.2f", f.fillBytesPerHour / GiB] : @"not measured"; }

static void Fit(void) {
    NSTimeInterval now = 1800000000;
    // Rising: free space falls 1 GiB every 5 minutes for 2 hours, so the disk fills 12 GiB an hour.
    MMPaceFit rising = MMPaceFitOf(Points(25, now - 2 * 3600, 300, ^double(NSInteger i, NSTimeInterval at) { return 200 * GiB - i * GiB; }), now);
    T(@"pace: a disk that fills 1 GiB every 5 minutes fills 12 GiB an hour", @"12.00", Rate(rising));
    T(@"pace: the fit counts the points in the window", @"25", @(rising.points));
    // Falling: free space grows, so the disk frees, and the rate is below zero.
    MMPaceFit falling = MMPaceFitOf(Points(25, now - 2 * 3600, 300, ^double(NSInteger i, NSTimeInterval at) { return 100 * GiB + i * 0.5 * GiB; }), now);
    T(@"pace: a disk that frees has a rate below zero", @"-6.00", Rate(falling));
    // Flat: nothing moves.
    MMPaceFit flat = MMPaceFitOf(Points(25, now - 2 * 3600, 300, ^double(NSInteger i, NSTimeInterval at) { return 150 * GiB; }), now);
    T(@"pace: a flat disk has a rate of zero", @"0.00", Rate(flat));
    // Noise: a few points far off the line move the median nothing that matters.
    MMPaceFit noisy = MMPaceFitOf(Points(25, now - 2 * 3600, 300, ^double(NSInteger i, NSTimeInterval at) {
        return 200 * GiB - i * GiB + (i % 7 == 3 ? 8 * GiB : 0);
    }), now);
    T(@"pace: three wild points leave the fit within 10 percent", @"yes", YN(noisy.measured && fabs(noisy.fillBytesPerHour / GiB - 12) < 1.2));
    // One jump: a cleanup that freed 30 GiB in the middle moves only the pairs that span it.
    MMPaceFit jump = MMPaceFitOf(Points(25, now - 2 * 3600, 300, ^double(NSInteger i, NSTimeInterval at) {
        return 200 * GiB - i * GiB + (i >= 12 ? 30 * GiB : 0);
    }), now);
    T(@"pace: a cleanup's jump in the middle leaves the rate at 12 GiB an hour", @"yes", YN(jump.measured && fabs(jump.fillBytesPerHour / GiB - 12) < 0.5));
    // Gaps: an hour of points, a sleep of 80 minutes with free space 40 GiB higher after it, then an hour more.
    NSData *before = Points(13, now - 3 * 3600 + 60, 300, ^double(NSInteger i, NSTimeInterval at) { return 300 * GiB - i * 0.5 * GiB; });
    NSData *after = Points(13, now - 3600, 300, ^double(NSInteger i, NSTimeInterval at) { return 340 * GiB - i * 0.5 * GiB; });
    MMPaceFit gap = MMPaceFitOf(Join(before, after), now);
    T(@"pace: a pair across a gap is never fitted, so a sleep's jump moves nothing", @"6.00", Rate(gap));
    // Too few: three points, or four over 10 minutes.
    MMPaceFit three = MMPaceFitOf(Points(3, now - 3600, 1200, ^double(NSInteger i, NSTimeInterval at) { return 100 * GiB - i * GiB; }), now);
    T(@"pace: three points are not measured", @"not measured", Rate(three));
    MMPaceFit short_ = MMPaceFitOf(Points(5, now - 600, 150, ^double(NSInteger i, NSTimeInterval at) { return 100 * GiB - i * GiB; }), now);
    T(@"pace: five points over 10 minutes are not measured", @"not measured", Rate(short_));
    MMPaceFit none = MMPaceFitOf([NSData data], now);
    T(@"pace: no points are not measured", @"not measured", Rate(none));
    // Points only far apart: each pair spans a gap, so nothing is fitted.
    MMPaceFit apart = MMPaceFitOf(Points(5, now - 2.9 * 3600, 2400, ^double(NSInteger i, NSTimeInterval at) { return 100 * GiB - i * GiB; }), now);
    T(@"pace: points 40 minutes apart give no pairs and are not measured", @"not measured 0", [NSString stringWithFormat:@"%@ %ld", Rate(apart), (long)apart.pairs]);
    // Stopped: a good hour of points whose newest is 2 hours old gives no rate, and one 5 minutes newer still does.
    double (^fall)(NSInteger, NSTimeInterval) = ^double(NSInteger i, NSTimeInterval at) { return 200 * GiB - i * GiB; };
    T(@"pace: with the newest point 2 hours old there is no rate, and just before that there is", @"not measured 12.00", [NSString stringWithFormat:@"%@ %@",
      Rate(MMPaceFitOf(Points(10, now - 2 * 3600 - 9 * 300, 300, fall), now)), Rate(MMPaceFitOf(Points(10, now - 2 * 3600 - 8 * 300, 300, fall), now))]);
    NSMutableArray *waits = [NSMutableArray new];
    for (NSInteger n = 0; n <= 9; n++) [waits addObject:[NSString stringWithFormat:@"%.0f", MMPaceRetryAfter(n) / 60]];
    T(@"pace: a log that does not open is tried again after 1 minute, then twice as long, and at least hourly", @"0 1 2 4 8 16 32 60 60 60 60",
      [[waits componentsJoinedByString:@" "] stringByAppendingFormat:@" %.0f", MMPaceRetryAfter(NSIntegerMax) / 60]);
    // The window: points older than 3 hours, or after now, are left out.
    NSData *old = Points(20, now - 8 * 3600, 300, ^double(NSInteger i, NSTimeInterval at) { return 500 * GiB - i * 5 * GiB; });
    NSData *fresh = Points(20, now - 100 * 60, 300, ^double(NSInteger i, NSTimeInterval at) { return 200 * GiB - i * 0.25 * GiB; });
    NSData *future = Points(5, now + 300, 300, ^double(NSInteger i, NSTimeInterval at) { return 0; });
    MMPaceFit windowed = MMPaceFitOf(Join(Join(old, fresh), future), now);
    T(@"pace: only the last 3 hours count, and nothing after now", @"3.00 20", [NSString stringWithFormat:@"%@ %ld", Rate(windowed), (long)windowed.points]);
}

#pragma mark - The decision and its bounds

static MMPaceFit Measured(double gibPerHour) { MMPaceFit f = {YES, 24, 100, 7200, gibPerHour * GiB, 0, 0}; return f; }

static void Decide(void) {
    uint64_t total = 460ull << 30;
    T(@"pace: the limit is 5 percent of 460 GiB, as MinMacs calls nearly full", @"23", @((MMPaceLimit(total) + (1ull << 29)) >> 30));
    T(@"pace: the limit is never under 10 GiB", @"10", @(MMPaceLimit(100ull << 30) >> 30));
    // The Studio on the morning of the task: 118 GiB free of 460, falling 27 GiB an hour.
    MMPaceDecision studio = MMPaceDecide(Measured(27), 118ull << 30, total);
    T(@"pace: 118 of 460 GiB falling 27 GiB an hour is urgent, full in about 3.5 h", @"urgent 3.5",
      [NSString stringWithFormat:@"%@ %.1f", MMPaceLevelName(studio.level), studio.hoursToLimit]);
    T(@"pace: urgent runs every 18 min, one tier deeper, with the Trash window at its 1 h floor", @"18 yes 1.0",
      [NSString stringWithFormat:@"%.0f %@ %.1f", studio.interval / 60, YN(studio.deeper), studio.trashWindow / 3600]);
    T(@"pace: the words say rate and time to full", @"rate 27.0 GiB/h, time to full 3.5 h", MMPaceWords(Measured(27), studio));
    MMPaceDecision edge = studio;
    edge.hoursToLimit = 9.96;
    NSString *nearTen = MMPaceWords(Measured(27), edge);
    edge.hoursToLimit = 9.94;
    T(@"pace: a time to full that shows as 10 h reads 10 h, not 10.0 h; just under stays 9.9 h", @"10 h|9.9 h",
      [NSString stringWithFormat:@"%@|%@", [nearTen componentsSeparatedByString:@"full "].lastObject,
                                          [MMPaceWords(Measured(27), edge) componentsSeparatedByString:@"full "].lastObject]);
    MMPaceDecision busy = MMPaceDecide(Measured(3), 118ull << 30, total);
    T(@"pace: 3 GiB an hour is busy, full in about 32 h, runs every 2.6 h, not deeper, window 8 h", @"busy 31.7 2.6 no 7.9",
      [NSString stringWithFormat:@"%@ %.1f %.1f %@ %.1f", MMPaceLevelName(busy.level), busy.hoursToLimit, busy.interval / 3600, YN(busy.deeper), busy.trashWindow / 3600]);
    MMPaceDecision slow = MMPaceDecide(Measured(0.5), 118ull << 30, total);
    T(@"pace: half a GiB an hour is calm: no run of its own and the full 24 h window", @"calm 0 24",
      [NSString stringWithFormat:@"%@ %.0f %.0f", MMPaceLevelName(slow.level), slow.interval, slow.trashWindow / 3600]);
    MMPaceDecision freeing = MMPaceDecide(Measured(-4), 118ull << 30, total);
    T(@"pace: a disk that frees is calm and never full", @"calm -1 0", [NSString stringWithFormat:@"%@ %.0f %.0f", MMPaceLevelName(freeing.level), freeing.hoursToLimit, freeing.interval]);
    MMPaceFit unknown = {NO, 2, 0, 300, 0, 0, 0};
    MMPaceDecision blind = MMPaceDecide(unknown, 118ull << 30, total);
    T(@"pace: not measured asks for nothing: the schedule is the backstop", @"calm 0 no", [NSString stringWithFormat:@"%@ %.0f %@", MMPaceLevelName(blind.level), blind.interval, YN(blind.deeper)]);
    MMPaceDecision full = MMPaceDecide(unknown, 20ull << 30, total);
    T(@"pace: at the limit it is full even before a fit: every 10 min, deeper, window 1 h", @"full 0 10 yes 1",
      [NSString stringWithFormat:@"%@ %.0f %.0f %@ %.0f", MMPaceLevelName(full.level), full.hoursToLimit, full.interval / 60, YN(full.deeper), full.trashWindow / 3600]);
    // The bounds: every interval the pace can ask for lies between 10 minutes and 6 hours, or is 0 for none.
    BOOL bounded = YES;
    for (double h = 0; h <= 200; h += 0.05) {
        NSTimeInterval i = MMPaceIntervalFor(h);
        if (i != 0 && (i < MMPaceMinInterval || i > MMPaceMaxInterval)) bounded = NO;
        if (h <= 48 && i == 0) bounded = NO;
    }
    for (double gib = 0.01; gib < 2000; gib *= 1.3) {
        MMPaceDecision d = MMPaceDecide(Measured(gib), 118ull << 30, total);
        if (d.interval != 0 && (d.interval < MMPaceMinInterval || d.interval > MMPaceMaxInterval)) bounded = NO;
        if (d.trashWindow < MMPaceTrashWindowFloor || d.trashWindow > MMPaceTrashWindowDefault) bounded = NO;
    }
    T(@"pace: every interval is 0 or within 10 min and 6 h, and every Trash window within 1 h and 24 h", @"yes", YN(bounded));
    T(@"pace: a minute to full still waits 10 min between runs", @"600", @(MMPaceIntervalFor(1.0 / 60)));
    T(@"pace: 48 h to full runs every 4 h; 49 h runs on the schedule alone", @"14400 0", [NSString stringWithFormat:@"%.0f %.0f", MMPaceIntervalFor(48), MMPaceIntervalFor(49)]);
    T(@"pace: the Trash window shrinks with the time to full: 24 h, 24 h, 2 h, 1 h", @"24 24 2 1",
      [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f", MMPaceTrashWindowFor(-1) / 3600, MMPaceTrashWindowFor(500) / 3600, MMPaceTrashWindowFor(8) / 3600, MMPaceTrashWindowFor(0.2) / 3600]);
    T(@"pace: Careful runs as Eager only while deeper, and Off stays Off", @"1 0", [NSString stringWithFormat:@"%ld %ld", (long)MMPaceModeFor(1), (long)MMPaceModeFor(0)]);
}

/// The series in the log: points noted a minute apart keep one per 5 minutes, and the JSON reads them back.
static void Series(void) {
    MMLog *log = [[MMLog alloc] initWithPath:[gDir stringByAppendingPathComponent:@"pace.sqlite"]];
    NSTimeInterval now = floor(NSDate.date.timeIntervalSince1970 / 300) * 300;
    for (NSInteger m = 120; m >= 0; m--) MMPaceNote(log, 200 * GiB - (120 - m) * (5 * GiB / 60), now - m * 60);
    NSData *pts = [log points:MMPaceSeries since:[NSDate dateWithTimeIntervalSince1970:now - 3 * 3600]];
    T(@"pace: two hours noted each minute keep one point per 5 minutes", @"25", @(pts.length / sizeof(MMTrendPoint)));
    // The last run survives a restart: it is read back from the log's pace table, and the 10 minutes hold across it.
    T(@"pace: with no run in the log there is no last run", @"0", @(MMPaceLastRunAt(log)));
    [log append:MMPaceTable rid:nil expert:@"core" subject:@"disk" state:@"run" body:@{@"why": @"a fixture run"}];
    NSTimeInterval seeded = MMPaceLastRunAt(log);
    T(@"pace: the newest pace row gives the last run", @"yes", YN(fabs(seeded - NSDate.date.timeIntervalSince1970) < 60));
    MMPaceDecision urgent = MMPaceDecide(Measured(27), 118ull << 30, 460ull << 30);
    MMPaceDecision fullNow = MMPaceDecide(Measured(27), 5ull << 30, 460ull << 30);
    T(@"pace: after a restart, a run 5 min ago keeps the next one waiting, even at the limit", @"no no",
      [NSString stringWithFormat:@"%@ %@", YN(MMPaceRunDue(fullNow, seeded, seeded + 300)), YN(MMPaceRunDue(urgent, seeded, seeded + 300))]);
    T(@"pace: 10 min after it the full disk runs, and 18 min after it the urgent one", @"yes no yes",
      [NSString stringWithFormat:@"%@ %@ %@", YN(MMPaceRunDue(fullNow, seeded, seeded + 600)), YN(MMPaceRunDue(urgent, seeded, seeded + 600)), YN(MMPaceRunDue(urgent, seeded, seeded + 1060))]);
    T(@"pace: a calm decision is never due, and a last run after now is not due", @"no no no",
      [NSString stringWithFormat:@"%@ %@ %@", YN(MMPaceRunDue(MMPaceDecide(Measured(0.1), 118ull << 30, 460ull << 30), 0, seeded)),
       YN(MMPaceRunDue(fullNow, seeded + 3600, seeded + 300)), YN(MMPaceRunDue(fullNow, seeded + 3600, seeded + 600))]);
    NSDictionary *j = MMPaceNowJSON(log, now + 1);
    T(@"pace: the JSON has the rate, the time to the limit, the limit and the level", @"yes",
      YN([j[@"measured"] boolValue] && fabs([j[@"fillBytesPerHour"] doubleValue] / GiB - 5) < 0.2 && j[@"limitBytes"] && j[@"level"] && j[@"intervalSeconds"] && j[@"trashWindowHours"]));
}

#pragma mark - The Trash

@interface PTAction : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property (copy) NSString *kind;
@end
@implementation PTAction
- (NSString *)recheck { return nil; }
- (NSString *)dryRun { return @"would move a fixture to the test's Trash"; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    NSError *e = nil;
    NSURL *to = [MMUndo.shared trash:[NSURL fileURLWithPath:self.finding.path] record:record error:&e];
    if (!to && error) *error = e.localizedDescription ?: @"the trash failed";
    return to != nil;
}
@end

@interface PTPolicy : NSObject <MMExpertPolicy>
@end
@implementation PTPolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts { return nil; }
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

@interface PTSource : NSObject <MMFactSource>
@end
@implementation PTSource
- (MMFacts *)factsFor:(uint64_t)generation { return nil; }
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [MMFacts generation:0 sample:nil power:nil agents:nil sessions:nil worktrees:nil clutter:nil git:nil]; }
@end

static void OffMain(void (^block)(void)) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"pacetest", @"run", QOS_CLASS_USER_INITIATED), ^{ block(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

static NSString *Path(NSString *name) { return [gDir stringByAppendingPathComponent:name]; }
static BOOL Exists(NSString *p) { struct stat st; return p && lstat(p.fileSystemRepresentation, &st) == 0; }
static NSString *Make(NSString *name) {
    NSString *p = Path(name);
    [[@"fixture cache " stringByAppendingString:name] writeToFile:p atomically:NO encoding:NSUTF8StringEncoding error:nil];
    return p;
}

static MMUndoRecord *TrashIt(NSString *path) {
    MMFinding *f = [MMFinding expert:@"pacetest" kind:@"clutter" stableKey:path.lastPathComponent build:^(MMFindingBuilder *b) {
        b.title = path.lastPathComponent; b.path = path; b.keepReasons = @[]; b.facts = @{};
        MMCost c = {0}; c.diskFreed = 5000000; c.cpuPercent = -1; b.cost = c;
        b.proposal = [MMProposal verb:@"clean" title:@"Move to Trash" reversibility:MMReversibleTrash];
    }];
    PTAction *a = [PTAction new]; a.kind = @"trash"; a.finding = f;
    __block MMUndoRecord *r = nil;
    OffMain(^{ NSString *e = nil; r = MMRunAction(a, [PTPolicy new], nil, @"manual", @"pace test", &e); });
    return r;
}
static NSString *To(MMUndoRecord *r) { return [MMRecordTrashed(r.payload) firstObject][@"to"]; }

static MMTrashPurgeResult *Purge(NSTimeInterval now, NSTimeInterval window, BOOL own, BOOL dry) {
    __block MMTrashPurgeResult *res = nil;
    OffMain(^{ res = MMTrashPurge(now, window, own, dry); });
    return res;
}
static NSString *SkipWhy(MMTrashPurgeResult *r, NSString *to) {
    for (NSDictionary *s in r.skipped) if ([s[@"to"] isEqual:to]) return s[@"why"];
    return @"not skipped";
}
static NSDictionary *ListEntry(MMUndoRecord *r) { return [MMRemovalTrashListItems(r.rid, NULL) firstObject]; }

static void Trash(void) {
    NSTimeInterval t0 = NSDate.date.timeIntervalSince1970;
    MMUndoRecord *ra = TrashIt(Make(@"cache-a")), *rc = TrashIt(Make(@"cache-c")), *rd = TrashIt(Make(@"cache-d")),
                 *rf = TrashIt(Make(@"cache-f"));
    NSString *ta = To(ra), *tc = To(rc), *td = To(rd), *tf = To(rf);
    T(@"purge: the fixtures went to the test's Trash", @"yes",
      YN(Exists(ta) && Exists(tc) && Exists(td) && Exists(tf) && [ta hasPrefix:MMTrashFolder()] && ra.state == MMUndoDone));
    NSDictionary *le = ListEntry(ra);
    T(@"purge: MinMacs's own list records the path in the Trash, the inode and the time it moved", @"yes",
      YN([le[@"to"] isEqual:ta] && le[@"ino"] && [le[@"at"] doubleValue] >= floor(t0) - 1 && [le[@"at"] doubleValue] <= t0 + 60));
    MMGain *ga = [MMGains.shared gain:ra.rid];
    T(@"gains split: before the purge the bytes wait in the Trash", @"trash", ga.diskState);

    // The owner replaced C in the Trash with another file of the same name, and put D back where it was.
    unlink(tc.fileSystemRepresentation);
    [@"the person's own file" writeToFile:tc atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSString *dHome = [MMRecordTrashed(rd.payload) firstObject][@"from"];
    if (dHome.length) rename(td.fileSystemRepresentation, dHome.fileSystemRepresentation);
    // F came back through Undo.
    __block NSString *undo = nil;
    OffMain(^{ undo = [MMUndo.shared restore:rf.rid]; });
    T(@"purge: Undo still brings an item back inside its window", @"nil yes", [NSString stringWithFormat:@"%@ %@", undo ?: @"nil", YN(Exists(Path(@"cache-f")))]);

    // Younger than the window: nothing goes, and every one counts as waiting.
    MMTrashPurgeResult *young = Purge(t0 + 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge: an item younger than its 24 h window stays", @"0 yes", [NSString stringWithFormat:@"%ld %@", (long)young.deleted, YN(Exists(ta))]);
    T(@"purge: the young items wait, and the next goes about 24 h after it moved", @"yes",
      YN(young.waiting >= 3 && young.nextAt >= t0 + MMPaceTrashWindowDefault - 60 && young.nextAt <= t0 + MMPaceTrashWindowDefault + 120));
    MMTrashPurgeResult *three = Purge(t0 + 3 * 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge: 3 h later the calm window still keeps A", @"0 yes", [NSString stringWithFormat:@"%ld %@", (long)three.deleted, YN(Exists(ta))]);

    // Under pressure the window shrinks: 8 h to full makes it 2 h, so 3 h after the move A goes.
    MMTrashPurgeResult *dry = Purge(t0 + 3 * 3600, MMPaceTrashWindowFor(8), NO, YES);
    T(@"purge: a dry run says A would go and deletes nothing", @"1 yes", [NSString stringWithFormat:@"%ld %@", (long)dry.deleted, YN(Exists(ta))]);
    MMTrashPurgeResult *pressed = Purge(t0 + 3 * 3600, MMPaceTrashWindowFor(8), NO, NO);
    T(@"purge: with the window shrunk to 2 h, A is deleted from the Trash", @"1 no", [NSString stringWithFormat:@"%ld %@", (long)pressed.deleted, YN(Exists(ta))]);
    T(@"purge: the bytes it says it freed are A's", @"yes", YN(pressed.freedBytes > 0 && pressed.freedBytes < (1 << 20)));
    T(@"purge: C, whose inode changed, is skipped and stays", @"another file is at its place in the Trash: its inode changed yes",
      [NSString stringWithFormat:@"%@ %@", SkipWhy(pressed, tc), YN(Exists(tc))]);
    T(@"purge: D, put back by hand, is skipped and stays where it is", @"it was put back at its old path yes",
      [NSString stringWithFormat:@"%@ %@", SkipWhy(pressed, td), YN(Exists(dHome))]);
    T(@"purge: F, brought back by Undo, is not touched", @"yes not skipped", [NSString stringWithFormat:@"%@ %@", YN(Exists(Path(@"cache-f"))), SkipWhy(pressed, tf)]);
    T(@"purge: the list marks A purged and C skipped, so neither is tried again", @"yes yes",
      [NSString stringWithFormat:@"%@ %@", YN(ListEntry(ra)[@"purged"] != nil), YN(ListEntry(rc)[@"purgeSkipped"] != nil)]);
    MMTrashPurgeResult *again = Purge(t0 + 30 * 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge: a second pass deletes nothing more and repeats no skip", @"0 0 yes", [NSString stringWithFormat:@"%ld %lu %@", (long)again.deleted, (unsigned long)again.skipped.count, YN(Exists(tc))]);

    // The gains split: A's row moved from in the Trash to freed.
    NSDictionary *s = [MMGains.shared summary:1 now:NSDate.date];
    T(@"gains split: once purged, A's row is freed", @"freed", [MMGains.shared gain:ra.rid].diskState);
    T(@"gains split: today counts A as freed and C as still in the Trash", @"5000000 5000000",
      [NSString stringWithFormat:@"%@ %@", s[@"today"][@"diskBack"], s[@"today"][@"diskInTrash"]]);

    // A record MinMacs wrote but whose list names a file elsewhere: no file outside a Trash is ever deleted.
    NSString *outside = Make(@"outside");
    NSString *why = MMRemovalPurgeTrashed(outside, MMFileIdentity(outside), @"x", 0, NO, NULL, NULL);
    T(@"purge: the one delete refuses a file that is not directly in the Trash", @"it does not lie directly in the Trash yes",
      [NSString stringWithFormat:@"%@ %@", why, YN(Exists(outside))]);

    // The person's own items: off by default, and only once they were there as long as the window.
    NSString *theirs = [MMTrashFolder() stringByAppendingPathComponent:@"their-old-notes.txt"];
    [@"the person's own" writeToFile:theirs atomically:NO encoding:NSUTF8StringEncoding error:nil];
    T(@"purge: the opt-in for the person's own items is off by default", @"no", YN(MMTrashPurgeOwnOn()));
    MMTrashPurgeResult *off = Purge(t0 + 48 * 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge: with the opt-in off the person's own item stays", @"0 yes", [NSString stringWithFormat:@"%ld %@", (long)off.ownDeleted, YN(Exists(theirs))]);
    MMTrashPurgeResult *fresh = Purge(t0 + 3600, MMPaceTrashWindowDefault, YES, NO);
    T(@"purge: with it on, an item of theirs younger than the window stays", @"0 yes", [NSString stringWithFormat:@"%ld %@", (long)fresh.ownDeleted, YN(Exists(theirs))]);
    MMTrashPurgeResult *on = Purge(t0 + 48 * 3600, MMPaceTrashWindowDefault, YES, NO);
    T(@"purge: with it on, their item older than the window goes, and C's replacement, which MinMacs's list names, stays", @"1 no yes",
      [NSString stringWithFormat:@"%ld %@ %@", (long)on.ownDeleted, YN(Exists(theirs)), YN(Exists(tc))]);

    // The log keeps one row per pass that did or skipped something.
    MMLogEntry *row = [MMLog.shared rows:@[@"purge"] before:0 limit:1].firstObject;
    T(@"purge: the log's purge table holds the pass with what went and what was skipped", @"yes", YN(row && row.body[@"gone"] && row.body[@"skipped"]));
}

/// Writes the time rid's list says its one item moved, as if the move had been earlier. Only a check's own list.
static void Backdate(MMUndoRecord *r, NSTimeInterval at) {
    NSMutableArray *items = [NSMutableArray new];
    for (NSDictionary *e in MMRemovalTrashListItems(r.rid, NULL)) { NSMutableDictionary *x = [e mutableCopy]; x[@"at"] = @(at); [items addObject:x]; }
    NSString *path = [[MMExpertDir(@"core") stringByAppendingPathComponent:@"trashed"] stringByAppendingPathComponent:[r.rid stringByAppendingPathExtension:@"json"]];
    [[NSJSONSerialization dataWithJSONObject:@{@"items": items} options:NSJSONWritingWithoutEscapingSlashes error:nil] writeToFile:path atomically:YES];
}

/// Put back by hand, then trashed again: the same name and, on APFS, the same inode. Only the date added the Trash
/// keeps for it says it came back in after MinMacs moved it, so it is the person's now and never MinMacs's to delete.
static void TrashedAgain(void) {
    NSTimeInterval t1 = NSDate.date.timeIntervalSince1970;
    MMUndoRecord *rr = TrashIt(Make(@"node-modules-r")), *rn = TrashIt(Make(@"cache-n")), *ru = TrashIt(Make(@"cache-u"));
    NSString *tr = To(rr), *tn = To(rn), *tu = To(ru), *home = [MMRecordTrashed(rr.payload) firstObject][@"from"];
    struct stat before, after;
    lstat(tr.fileSystemRepresentation, &before);
    // MinMacs moved it ten minutes ago, as its list says; the person put it back and moved it to the Trash again now.
    Backdate(rr, floor(t1) - 600);
    rename(tr.fileSystemRepresentation, home.fileSystemRepresentation);
    rename(home.fileSystemRepresentation, tr.fileSystemRepresentation);
    lstat(tr.fileSystemRepresentation, &after);
    T(@"purge, trashed again: the same name and the same inode wait in the Trash", @"yes", YN(Exists(tr) && before.st_ino == after.st_ino));
    // The date added cannot be read for U this pass: it stays, unmarked, and goes on the next pass.
    setenv("MINMACS_TEST_NO_ADDED_TIME", "1", 1);
    MMTrashPurgeResult *blind = Purge(t1 + 25 * 3600, MMPaceTrashWindowDefault, NO, NO);
    unsetenv("MINMACS_TEST_NO_ADDED_TIME");
    T(@"purge: a date added that cannot be read keeps the item this pass, and its entry is not marked", @"cannot read when it was added to the Trash yes no",
      [NSString stringWithFormat:@"%@ %@ %@", SkipWhy(blind, tu), YN(Exists(tu)), YN(ListEntry(ru)[@"purgeSkipped"] != nil)]);
    MMTrashPurgeResult *pass = Purge(t1 + 25 * 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge: an item trashed again after MinMacs moved it is skipped and stays", @"it was put in the Trash again after MinMacs moved it there yes",
      [NSString stringWithFormat:@"%@ %@", SkipWhy(pass, tr), YN(Exists(tr))]);
    T(@"purge: its entry is marked, so it is never tried again", @"yes", YN(ListEntry(rr)[@"purgeSkipped"] != nil));
    T(@"purge: the normal item and the one whose date added is readable again are deleted", @"no no", [NSString stringWithFormat:@"%@ %@", YN(Exists(tn)), YN(Exists(tu))]);
    MMTrashPurgeResult *later = Purge(t1 + 50 * 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge: a later pass leaves the trashed-again item alone and says nothing of it", @"0 not skipped yes",
      [NSString stringWithFormat:@"%ld %@ %@", (long)later.deleted, SkipWhy(later, tr), YN(Exists(tr))]);
}

/// A check that passes the item it was made for: the aged-cache and temp rows, or a Chrome clone, with no scan.
@interface PTCheck : MMClutterTrashCheck
@property (copy) NSString *of;
@property (copy) NSDictionary *is;
@property BOOL clone;
@end
@implementation PTCheck
- (NSDictionary *)identity { return self.is; }
- (BOOL)isChromeClone { return self.clone; }
- (BOOL)matchesPath:(NSString *)path { return [self matchesIdentityAtPath:path]; }
- (NSString *)payloadUseProblemAtPath:(NSString *)path inUse:(BOOL *)inUse { return nil; }
- (BOOL)matchesIdentityAtPath:(NSString *)path { return [path isEqualToString:self.of] && [MMFileIdentity(path)[@"ino"] isEqual:self.is[@"ino"]]; }
@end

/// Where the file with that identity lies directly in folder, or nil.
static NSString *Lies(NSString *folder, NSDictionary *was) {
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        NSString *p = [folder stringByAppendingPathComponent:name];
        if ([MMFileIdentity(p)[@"ino"] isEqual:was[@"ino"]]) return p;
    }
    return nil;
}

/// Runs act with every look in the test's Trash refused from right after the move, as without Full Disk Access. at runs
/// at each point the move passes.
static void Unseen(void (^at)(const char *point), void (^act)(void)) {
    MMRemovalTestAtPoint = ^(const char *point) {
        if (at) at(point);
        if (!strcmp(point, "trash-moved")) (void)chmod(MMTrashFolder().fileSystemRepresentation, 0);
    };
    act();
    MMRemovalTestAtPoint = nil;
    (void)chmod(MMTrashFolder().fileSystemRepresentation, 0700);
}

/// Sends path to the Trash with a check, unseen. Its record ends done, as when other items of the same clean went.
static MMUndoRecord *CheckedUnseen(NSString *path, BOOL clone, void (^at)(const char *point)) {
    PTCheck *check = [PTCheck new];
    check.of = path; check.is = MMFileIdentity(path); check.clone = clone;
    __block MMUndoRecord *r = nil;
    Unseen(at, ^{ OffMain(^{
        r = [MMUndo.shared begin:@"pacetest" kind:@"trash" finding:path subject:path.lastPathComponent why:@"pace test" by:@"manual" parent:nil payload:@{@"asked": @[path]}];
        [MMUndo.shared trash:[NSURL fileURLWithPath:path] checked:check record:r error:nil];
        [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    }); });
    return [MMUndo.shared record:r.rid];
}

/// Sends two members to the Trash as one folder. other, when given, takes the first one's name right before it moves, and a
/// new file there keeps it from going back. full: MinMacs's list takes no write from then on until the act is over.
static MMUndoRecord *FamilyOf(NSString *name, NSString *other, BOOL full) {
    NSString *root = Path(name), *m1 = [root stringByAppendingPathComponent:@"m1"], *m2 = [root stringByAppendingPathComponent:@"m2"];
    NSString *lists = [MMExpertDir(@"core") stringByAppendingPathComponent:@"trashed"];
    [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *m in @[m1, m2]) [m writeToFile:m atomically:NO encoding:NSUTF8StringEncoding error:nil];
    __block BOOL swapped = NO;
    __block MMUndoRecord *r = nil;
    MMRemovalTestAtPoint = ^(const char *point) {
        if (!strcmp(point, "member-move") && other && !swapped) {
            swapped = YES;
            (void)renamex_np(m1.fileSystemRepresentation, other.fileSystemRepresentation, RENAME_SWAP);
            if (full) (void)chmod(lists.fileSystemRepresentation, 0500);
        }
        if (!strcmp(point, "put-back")) [@"new" writeToFile:m1 atomically:NO encoding:NSUTF8StringEncoding error:nil];
    };
    OffMain(^{
        r = [MMUndo.shared begin:@"pacetest" kind:@"trash" finding:root subject:name why:@"pace test" by:@"manual" parent:nil payload:nil];
        (void)[MMUndo.shared trashMembers:@[m1, m2] checked:nil asFolder:name record:r refused:[NSMutableArray new] error:nil];
        [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    });
    MMRemovalTestAtPoint = nil;
    (void)chmod(lists.fileSystemRepresentation, 0700);
    return [MMUndo.shared record:r.rid];
}
static NSString *HeldAt(MMUndoRecord *r) { return MMRecordString(MMRecordDict(r.payload, @"held"), @"to"); }

/// What the purge leaves once every window passed, with the person's own items let go too: what MinMacs moved and could
/// not look at in the Trash, and another item that went in an item's place and could not go back.
static void NeverLookedAt(void) {
    NSTimeInterval t2 = NSDate.date.timeIntervalSince1970;
    NSString *clone = Make(@"unseen-clone"), *plain = Make(@"unseen-plain"), *aged = Make(@"unseen-aged"), *asked = Make(@"unseen-asked"), *other = Make(@"unseen-other");
    NSDictionary *cloneIs = MMFileIdentity(clone), *plainIs = MMFileIdentity(plain), *agedIs = MMFileIdentity(aged), *otherIs = MMFileIdentity(other);
    MMUndoRecord *rClone = CheckedUnseen(clone, YES, nil), *rAged = CheckedUnseen(aged, NO, nil);
    (void)CheckedUnseen(asked, NO, ^(const char *point) {
        if (!strcmp(point, "after-final-check")) (void)renamex_np(asked.fileSystemRepresentation, other.fileSystemRepresentation, RENAME_SWAP);
    });
    __block MMUndoRecord *rPlain = nil;
    Unseen(nil, ^{ rPlain = TrashIt(plain); });
    // A family: another file takes the first member's name, and something new keeps it from going back. The same once more
    // with a list that takes no write from the first member's move on, as on a full disk. Then one with nothing else in it.
    NSString *third = Make(@"unseen-third"), *fourth = Make(@"unseen-fourth"), *m2 = Path(@"unseen-family/m2");
    NSDictionary *thirdIs = MMFileIdentity(third), *fourthIs = MMFileIdentity(fourth);
    MMUndoRecord *family = FamilyOf(@"unseen-family", third, NO), *full = FamilyOf(@"unseen-full", fourth, YES), *whole = FamilyOf(@"unseen-whole", nil, NO);
    NSString *trash = MMTrashFolder(), *folder = HeldAt(family), *fullIn = HeldAt(full), *wholeIn = HeldAt(whole);
    T(@"purge, unseen: each of them lies in the test's Trash", @"yes yes yes yes yes",
      [NSString stringWithFormat:@"%@ %@ %@ %@ %@", YN(nil != Lies(trash, cloneIs)), YN(nil != Lies(trash, agedIs)), YN(nil != Lies(trash, otherIs)), YN(nil != Lies(trash, plainIs)), YN(folder && Lies(folder, thirdIs) != nil)]);
    NSString *(^left)(void) = ^NSString *{
        return [NSString stringWithFormat:@"%@ %@ %@ %@", YN(nil != Lies(trash, cloneIs)), YN(nil != Lies(trash, otherIs)), YN(nil != Lies(trash, plainIs)), YN(folder && Lies(folder, thirdIs) != nil)];
    };
    (void)Purge(t2 + 48 * 3600, MMPaceTrashWindowDefault, NO, NO);
    T(@"purge, unseen: a Chrome clone has no record, and the purge leaves it", @"0 yes", [NSString stringWithFormat:@"%lu %@", (unsigned long)MMRecordTrashed(rClone.payload).count, YN(nil != Lies(trash, cloneIs))]);
    T(@"purge, unseen: another file that went, an item without a check and a family folder that holds another file all stay", @"yes yes yes yes", left());
    T(@"purge, unseen: so does a family folder with another file in it when the list took no write once the members moved", @"yes yes",
      [NSString stringWithFormat:@"%@ %@", YN(fullIn != nil), YN(fullIn && Lies(fullIn, fourthIs) != nil)]);
    T(@"purge, unseen: a family folder with nothing but its members goes once its window passed", @"yes no", [NSString stringWithFormat:@"%@ %@", YN(wholeIn != nil), YN(Exists(wholeIn))]);
    T(@"purge, unseen: an aged cache its record names goes once its window passed", @"1 no", [NSString stringWithFormat:@"%lu %@", (unsigned long)MMRecordTrashed(rAged.payload).count, YN(nil != Lies(trash, agedIs))]);
    (void)Purge(t2 + 48 * 3600, MMPaceTrashWindowDefault, YES, NO);
    T(@"purge, unseen: with the opt-in for the person's own items on, all of them stay", @"yes yes yes yes yes", [left() stringByAppendingFormat:@" %@", YN(fullIn && Lies(fullIn, fourthIs) != nil)]);
    // Undo still brings back what a record names, and the family's folder stays with the other file in it.
    __block NSString *one = nil, *many = nil;
    OffMain(^{ one = [MMUndo.shared restore:rPlain.rid]; many = [MMUndo.shared restore:family.rid]; });
    T(@"purge, unseen: after both passes Undo brings back the item without a check and the member that went", @"nil yes nil yes",
      [NSString stringWithFormat:@"%@ %@ %@ %@", one ?: @"nil", YN([MMFileIdentity(plain)[@"ino"] isEqual:plainIs[@"ino"]]), many ?: @"nil", YN(Exists(m2))]);
    (void)Purge(t2 + 48 * 3600, MMPaceTrashWindowDefault, YES, NO);
    T(@"purge, unseen: and after that Undo the other file in the family's folder still stays", @"yes", YN(folder && Lies(folder, thirdIs) != nil));
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: pacetest <dir>\n"); return 2; }
        if (!NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) { fprintf(stderr, "MINMACS_HOME is not set\n"); return 2; }
        gDir = @(argv[1]);
        MMGraph.shared.source = [PTSource new];
        Fit();
        Decide();
        // "math" runs the pure checks alone: no file, no log, no Trash.
        if (argc > 2 && !strcmp(argv[2], "math")) { printf("END\n"); return 0; }
        Series();
        Trash();
        TrashedAgain();
        NeverLookedAt();
        printf("END\n");
    }
    return 0;
}
