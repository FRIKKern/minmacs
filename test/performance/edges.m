// Included by performance.m. The sample, history, and findings are fixtures.
#import <float.h>
#import <math.h>

@interface TEdgeHistoryRing : MMHistoryRing
@property float newest;
@end
@implementation TEdgeHistoryRing
- (MMHistoryMinute)minuteAt:(NSUInteger)i {
    if (i == MMHistoryMinutes - 1) return (MMHistoryMinute){.passes = 1, .megabytes = self.newest};
    return (MMHistoryMinute){.passes = 1, .megabytes = 128};
}
@end

@interface TEdgeHistory : MMHistoryView
@property (strong) TEdgeHistoryRing *fixtureRing;
@end
@implementation TEdgeHistory
- (MMHistoryRing *)mac { return self.fixtureRing; }
@end

@interface TThrowingPerformance : MMPerformance
@end
@implementation TThrowingPerformance
+ (instancetype)build:(MMSnapshot *)s history:(MMHistoryView *)history lookBack:(MMPerformanceLookBack *)lookBack
          includeTrash:(BOOL)includeTrash wrapUpPaths:(NSSet<NSString *> *)paths {
    T(@"performance: the failing build reads only its snapshot", @"yes", YN(MMWrapUpOnSnapshot));
    [NSException raise:@"FixtureBuild" format:@"fixture stopped the build"];
    return nil;
}
@end

static void PerformanceEdges(void) {
    Reset();
    MMSnapshot *s = Snapshot(0, 0, 0);
    TEdgeHistory *history = [TEdgeHistory new];
    history.fixtureRing = [TEdgeHistoryRing new];
    const float bad[] = {NAN, INFINITY, -1, FLT_MAX};
    NSMutableArray<NSNumber *> *readings = [NSMutableArray new];
    for (NSUInteger i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        history.fixtureRing.newest = bad[i];
        [readings addObject:@([MMPerformance from:s history:history lookBack:nil].memory.used)];
    }
    NSNumber *prior = @(128 * MB);
    T(@"performance: invalid history minutes fall back to the last valid reading",
      [@[prior, prior, prior, prior] componentsJoinedByString:@","], [readings componentsJoinedByString:@","]);

    history.fixtureRing.newest = (float)(NSProcessInfo.processInfo.physicalMemory / MB) + 1024;
    MMPerformanceSideRing *ring = [MMPerformance from:s history:history lookBack:nil].memory;
    T(@"performance: a memory ring cannot show more used than total", @(ring.total), @(ring.used));
    T(@"performance: the other slice uses the bounded amount", @(ring.total), ring.parts[MMPerformanceOther]);

    Reset();
    Proc(95001, 40 * MB);
    Proc(95002, 20 * MB);
    gProcs[@95002].startSec = 8;
    gChildren[@95001] = @[@95002];
    gFindings[@"locohost"] = @[Finding(@"locohost", @"server", @"server", @"Server", nil, 95001,
                                        60 * MB, 0, P(@"stop", MMReversibleRestart), nil)];
    gFindings[@"minmacs"] = @[Finding(@"minmacs", @"app", @"app", @"App", nil, 95002,
                                       50 * MB, 0, P(@"quit", MMReversibleRestart), nil)];
    MMPerformance *p = [MMPerformance from:Snapshot(0, 0, 0) history:Hour(1024 * MB) lookBack:nil];
    T(@"performance: a reused app pid does not suppress the finding's fallback cost", @(110 * MB), @(p.memoryBackOnce));

    Reset();
    Proc(95101, UINT64_MAX - 7);
    Proc(95102, 12);
    gChildren[@95101] = @[@95102];
    gFindings[@"locohost"] = @[
        Finding(@"locohost", @"server", @"large", @"Large", nil, 95101, UINT64_MAX - 7, 0, P(@"stop", MMReversibleRestart), nil),
        Finding(@"locohost", @"server", @"small", @"Small", nil, 95102, 12, 0, P(@"stop", MMReversibleRestart), nil)];
    gFindings[@"workforest"] = @[Finding(@"workforest", @"worktree", @"tree", @"Tree", @"/fixture-tree", 0, 0, UINT64_MAX, nil, nil)];
    gFindings[@"noonoo"] = @[
        Finding(@"noonoo", @"clutter", @"large", @"Large cache", @"/fixture-large", 0, 0, UINT64_MAX - 7, nil, nil),
        Finding(@"noonoo", @"clutter", @"small", @"Small cache", @"/fixture-small", 0, 0, 12, nil, nil)];
    p = [MMPerformance from:Snapshot(1000, 500, 0) history:Hour(1024 * MB) lookBack:nil];
    T(@"performance: tree footprints saturate before the memory ring is cut", @(p.memory.used), p.memory.parts[MMPerformanceServers]);
    T(@"performance: fix totals saturate at the largest byte count", @(UINT64_MAX), @(p.fixes.firstObject.memoryBack));
    T(@"performance: the sum of overlapping fixes cannot wrap", @(UINT64_MAX), @(p.memoryBackOnce));
    T(@"performance: overflow in clutter sums and cut bytes saturates", @(UINT64_MAX), @(p.disk.cut));

    BOOL caught = NO;
    @try { (void)[TThrowingPerformance from:s history:nil lookBack:nil]; }
    @catch (NSException *e) { caught = [e.name isEqualToString:@"FixtureBuild"]; }
    T(@"performance: a failed build restores its thread's snapshot flag", @"yes", YN(caught && !MMWrapUpOnSnapshot));
}
