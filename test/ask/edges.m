#import <Foundation/Foundation.h>
#import <stdatomic.h>
#import <sys/stat.h>
#import <unistd.h>
#import "CLI/MMRouter.h"
#import "Shell/MMAsk.h"
#import "Shell/MMFixRunner.h"
#import "Shell/MMWatchdog.h"

static void Check(NSString *name, BOOL ok) {
    printf("CHECK\t%s\tyes\t%s\n", name.UTF8String, ok ? "yes" : "no");
}

@interface AskFixtureSnapshot : MMSnapshot
@end
@implementation AskFixtureSnapshot
- (NSArray<MMFinding *> *)findings {
    return @[[MMFinding expert:@"noonoo" kind:@"clutter" stableKey:@"fixture-cache" build:^(MMFindingBuilder *b) {
        b.title = @"";
        b.facts = @{@"name": @"Fixture Cache"};
    }]];
}
@end

@interface AskFixtureFix : MMPerformanceFix
@end
@implementation AskFixtureFix
- (NSString *)kind { return @"stop"; }
- (uint64_t)diskBack { return 42; }
@end

@interface AskFixturePerformance : MMPerformance
@end
@implementation AskFixturePerformance
- (NSArray<MMPerformanceFix *> *)fixes { return @[[AskFixtureFix new]]; }
@end

static void AskEdges(void) {
    MMSnapshot *snap = [AskFixtureSnapshot new];
    Check(@"keep: a cache without a title matches only its name",
          MMKeepFind(snap, @"Unrelated") == nil && MMKeepFind(snap, @"Fixture Cache") != nil);

    NSString *question = [@"" stringByPaddingToLength:995 withString:@"文" startingAtIndex:0];
    NSString *q = [@"" stringByPaddingToLength:260 withString:@"文" startingAtIndex:0];
    NSString *a = [@"" stringByPaddingToLength:400 withString:@"文" startingAtIndex:0];
    NSString *emoji = [@"" stringByPaddingToLength:400 withString:@"😀" startingAtIndex:0];
    MMAskTurn *early = [MMAskTurn question:q answer:a];
    NSArray *turns = @[early, early, [MMAskTurn question:q answer:emoji]];
    MMAskWorld *world = [MMAskWorld new];
    BOOL valid = YES;
    for (NSUInteger i = 0; i < 4; i++) {
        NSString *suffix = [@"" stringByPaddingToLength:i withString:@"x" startingAtIndex:0];
        NSString *context = MMAskContext([question stringByAppendingString:suffix], world, [MMWindowAnswer new], turns);
        NSData *data = [context dataUsingEncoding:NSUTF8StringEncoding];
        valid &= data.length >= MMAskContextMost - 3 && data.length <= MMAskContextMost;
    }
    Check(@"ask: a capped context preserves whole UTF-8 characters", valid);

    NSURL *url = [NSURL URLWithString:@"minmacs://locohost/review?filter=a%26b%3Dc%2B%2520"];
    MMRoute *route = MMRouteURL(url, nil);
    NSArray *query = [NSURLComponents componentsWithURL:route.url resolvingAgainstBaseURL:NO].queryItems;
    Check(@"router: an expert URL keeps the original query values",
          route.kind == MMRouteExpert && [query isEqual:@[[NSURLQueryItem queryItemWithName:@"filter" value:@"a&b=c+%20"]]]);
}

static void RunnerEdges(void) {
    [MMGraph.shared stop];
    MMFixRunner *runner = [[MMFixRunner alloc] initWithPerformance:[AskFixturePerformance new]];
    dispatch_queue_t q = MMQueue(@"core", @"fix-everything", QOS_CLASS_USER_INITIATED);
    __block NSMutableArray<NSNumber *> *planned = [NSMutableArray new];
    runner.onProgress = ^(MMWindowRun *run) { if (!run.running) [planned addObject:@(run.diskPlanned)]; };
    dispatch_sync(q, ^{ [runner start]; [runner start]; });
    dispatch_sync(q, ^{});
    Check(@"fix runner: duplicate starts produce one run", [planned isEqual:@[@42]]);
    [runner start];
    dispatch_sync(q, ^{});
    Check(@"fix runner: a later run starts with its own totals", planned.count >= 2 && [planned.lastObject isEqual:@42]);
}

static BOOL WaitForWatchdog(dispatch_semaphore_t signal) {
    return dispatch_semaphore_wait(signal, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0;
}

@interface WatchdogStall : NSObject {
@public
    _Atomic uint64_t pass;
    dispatch_semaphore_t sampled, finished;
}
@end

@implementation WatchdogStall
- (instancetype)init {
    if ((self = [super init])) {
        atomic_init(&pass, 0);
        sampled = dispatch_semaphore_create(0);
        finished = dispatch_semaphore_create(0);
    }
    return self;
}
@end

static void StartWatchdog(NSArray<WatchdogStall *> *stalls, void (^onPhase)(MMWatchdogTestPhase)) {
    MMWatchdogSetTestHook(^(MMWatchdogTestPhase phase, uint64_t pass) {
        for (WatchdogStall *stall in stalls) {
            if (pass != atomic_load(&stall->pass)) continue;
            if (phase == MMWatchdogTestSampled) dispatch_semaphore_signal(stall->sampled);
            if (phase == MMWatchdogTestAfterPublish) dispatch_semaphore_signal(stall->finished);
            if (onPhase) onPhase(phase);
            break;
        }
    });
    MMWatchdogStart(40);
    MMWatchdogSetTestHook(nil);
}

static BOOL Stall(WatchdogStall *stall) {
    __block BOOL caught = NO;
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
        // Only a sample from the pass executing this block can release it.
        atomic_store(&stall->pass, MMWatchdogPasses());
        caught = WaitForWatchdog(stall->sampled);
    });
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false);
    return caught;
}

static BOOL DiscardPendingStall(NSString *path, dispatch_block_t boundary) {
    MMWatchdogReset();
    WatchdogStall *stall = [WatchdogStall new];
    dispatch_semaphore_t pending = dispatch_semaphore_create(0), resume = dispatch_semaphore_create(0);
    StartWatchdog(@[stall], ^(MMWatchdogTestPhase phase) {
        if (phase != MMWatchdogTestBeforePublish) return;
        dispatch_semaphore_signal(pending);
        dispatch_semaphore_wait(resume, DISPATCH_TIME_FOREVER);
    });
    BOOL paused = Stall(stall) && WaitForWatchdog(pending);
    boundary();
    dispatch_semaphore_signal(resume);
    BOOL attempted = WaitForWatchdog(stall->finished);
    MMWatchdogStop();
    return paused && attempted && MMWatchdogStalls().count == 0 && ![[NSFileManager defaultManager] fileExistsAtPath:path];
}

static BOOL FenceLogAppend(NSString *path, dispatch_block_t boundary, NSUInteger stallsAfter) {
    MMWatchdogReset();
    WatchdogStall *stall = [WatchdogStall new];
    dispatch_semaphore_t logPaused = dispatch_semaphore_create(0), boundaryReturned = dispatch_semaphore_create(0);
    StartWatchdog(@[stall], ^(MMWatchdogTestPhase phase) {
        if (phase != MMWatchdogTestBeforeAppend) return;
        dispatch_semaphore_signal(logPaused);
        // A fenced boundary waits until this timeout lets the append finish. An unfenced one returns with an empty log.
        dispatch_semaphore_wait(boundaryReturned, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC));
    });
    BOOL paused = Stall(stall) && WaitForWatchdog(logPaused);
    BOOL readable = MMWatchdogStalls().count == 1;
    NSData *before = [NSData dataWithContentsOfFile:path];
    boundary();
    NSData *atReturn = [NSData dataWithContentsOfFile:path];
    dispatch_semaphore_signal(boundaryReturned);
    BOOL finished = WaitForWatchdog(stall->finished);
    NSData *after = [NSData dataWithContentsOfFile:path];
    BOOL memoryFenced = MMWatchdogStalls().count == stallsAfter;
    MMWatchdogStop();
    unlink(path.fileSystemRepresentation);
    return paused && readable && before && before.length == 0 && atReturn.length > 0 &&
           finished && [atReturn isEqualToData:after] && memoryFenced;
}

static void WatchdogEdges(NSString *home) {
    NSString *path = [home stringByAppendingPathComponent:@"stalls.log"];
    if (mkfifo(path.fileSystemRepresentation, 0600) != 0) {
        Check(@"watchdog: the FIFO fixture was created", NO);
        return;
    }
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {}];
    WatchdogStall *firstStall = [WatchdogStall new], *secondStall = [WatchdogStall new];
    StartWatchdog(@[firstStall, secondStall], nil);
    BOOL first = Stall(firstStall) && WaitForWatchdog(firstStall->finished);
    BOOL second = Stall(secondStall) && WaitForWatchdog(secondStall->finished);
    MMWatchdogStop();
    Check(@"watchdog: a blocked log path does not stall the worker", first && second && MMWatchdogStalls().count == 2);
    unlink(path.fileSystemRepresentation);

    Check(@"watchdog: stop fences an admitted log append", FenceLogAppend(path, ^{ MMWatchdogStop(); }, 1));
    Check(@"watchdog: reset fences an admitted log append", FenceLogAppend(path, ^{ MMWatchdogReset(); }, 0));
    Check(@"watchdog: stop discards a pending stall", DiscardPendingStall(path, ^{ MMWatchdogStop(); }));
    Check(@"watchdog: reset discards a pending stall from the current worker", DiscardPendingStall(path, ^{ MMWatchdogReset(); }));
    Check(@"watchdog: a stopped worker cannot publish after reset and restart", DiscardPendingStall(path, ^{
        MMWatchdogStop();
        MMWatchdogReset();
        MMWatchdogStart(40);
    }));
    for (NSUInteger i = 0; i < 12; i++) { MMWatchdogStart(40); MMWatchdogStop(); }
    WatchdogStall *restartedStall = [WatchdogStall new];
    StartWatchdog(@[restartedStall], nil);
    BOOL recorded = Stall(restartedStall) && WaitForWatchdog(restartedStall->finished);
    MMWatchdogStop();
    NSString *line = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *logged = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    Check(@"watchdog: a restart records one stall", recorded && MMWatchdogStalls().count == 1 && [logged[@"ms"] doubleValue] >= 40);
    [timer invalidate];
}

int main(void) {
    @autoreleasepool {
        NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
        if (!home.length) return 2;
        AskEdges();
        RunnerEdges();
        WatchdogEdges(home);
        puts("END");
    }
    return 0;
}
