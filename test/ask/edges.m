#import <Foundation/Foundation.h>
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

static void StartWatchdog(dispatch_semaphore_t sampled, dispatch_semaphore_t finished, dispatch_block_t beforePublish) {
    MMWatchdogSetTestHook(^(MMWatchdogTestPhase phase) {
        switch (phase) {
            case MMWatchdogTestSampled: dispatch_semaphore_signal(sampled); break;
            case MMWatchdogTestBeforePublish: if (beforePublish) beforePublish(); break;
            case MMWatchdogTestAfterPublish: dispatch_semaphore_signal(finished); break;
        }
    });
    MMWatchdogStart(40);
    MMWatchdogSetTestHook(nil);
}

static BOOL Stall(dispatch_semaphore_t sampled) {
    __block BOOL caught = NO;
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{ caught = WaitForWatchdog(sampled); });
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false);
    return caught;
}

static BOOL DiscardPendingStall(NSString *path, dispatch_block_t boundary) {
    MMWatchdogReset();
    dispatch_semaphore_t sampled = dispatch_semaphore_create(0), finished = dispatch_semaphore_create(0);
    dispatch_semaphore_t pending = dispatch_semaphore_create(0), resume = dispatch_semaphore_create(0);
    StartWatchdog(sampled, finished, ^{
        dispatch_semaphore_signal(pending);
        dispatch_semaphore_wait(resume, DISPATCH_TIME_FOREVER);
    });
    BOOL paused = Stall(sampled) && WaitForWatchdog(pending);
    boundary();
    dispatch_semaphore_signal(resume);
    BOOL attempted = WaitForWatchdog(finished);
    MMWatchdogStop();
    return paused && attempted && MMWatchdogStalls().count == 0 && ![[NSFileManager defaultManager] fileExistsAtPath:path];
}

static void WatchdogEdges(NSString *home) {
    NSString *path = [home stringByAppendingPathComponent:@"stalls.log"];
    if (mkfifo(path.fileSystemRepresentation, 0600) != 0) {
        Check(@"watchdog: the FIFO fixture was created", NO);
        return;
    }
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {}];
    dispatch_semaphore_t sampled = dispatch_semaphore_create(0), finished = dispatch_semaphore_create(0);
    StartWatchdog(sampled, finished, nil);
    BOOL first = Stall(sampled) && WaitForWatchdog(finished);
    BOOL second = Stall(sampled) && WaitForWatchdog(finished);
    MMWatchdogStop();
    Check(@"watchdog: a blocked log path does not stall the worker", first && second && MMWatchdogStalls().count == 2);
    unlink(path.fileSystemRepresentation);

    Check(@"watchdog: stop discards a pending stall", DiscardPendingStall(path, ^{ MMWatchdogStop(); }));
    Check(@"watchdog: reset discards a pending stall from the current worker", DiscardPendingStall(path, ^{ MMWatchdogReset(); }));
    Check(@"watchdog: a stopped worker cannot publish after reset and restart", DiscardPendingStall(path, ^{
        MMWatchdogStop();
        MMWatchdogReset();
        MMWatchdogStart(40);
    }));
    for (NSUInteger i = 0; i < 12; i++) { MMWatchdogStart(40); MMWatchdogStop(); }
    sampled = dispatch_semaphore_create(0);
    finished = dispatch_semaphore_create(0);
    StartWatchdog(sampled, finished, nil);
    BOOL recorded = Stall(sampled) && WaitForWatchdog(finished);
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
