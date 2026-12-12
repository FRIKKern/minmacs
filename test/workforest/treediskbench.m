// The bench and check of MMTreeDisk's background walks, issue #352. Built with -DMM_TESTS.
// Usage: treediskbench [--one] <tree>...
// It reads every tree as the graph does, with a cached read, then lets 15 minutes pass rounds times through
// MMTreeDiskTestSkew, BENCH_ROUNDS or 4, with no change, and reads every tree again after each. Then it changes a
// source file in the first tree and adds a file to the second tree's node_modules, lets 15 minutes pass once more,
// and reads again. It prints the walks, the entries they read and the CPU time of those rounds, and then checks
// every tree's kept walk against a walk now: "mismatches" must be 0.
// --one walks the first tree once, now, so /usr/bin/time -l gives one walk's peak memory.
// --checks <tree> prints key=value lines for test/workforest.sh: when the watch vouches for a walk and when not.
#import <Foundation/Foundation.h>
#import "Core/Know/MMTreeDisk.h"
#include <sys/resource.h>

static double CPU(void) {
    struct rusage u; getrusage(RUSAGE_SELF, &u);
    return u.ru_utime.tv_sec + u.ru_utime.tv_usec / 1e6 + u.ru_stime.tv_sec + u.ru_stime.tv_usec / 1e6;
}

static void ReadAll(NSArray<NSString *> *trees) {
    for (NSString *t in trees) [MMTreeDisk.shared factsFor:t read:MMTreeDiskCached];
    [MMTreeDisk.shared waitForWalksForTesting];
}

static void Call(NSString *name);
/// Lets events in flight land: the watch's latency is 0.5 s.
static void Settle(void) {
    [NSThread sleepForTimeInterval:1.5];
    Call(@"flushWatchForTesting");
}

/// After a change: waits until the watch reported it in at least n more checkouts, at most BENCH_WAIT seconds, 10 by
/// default, as CI has delivered FSEvents 6 seconds late. Then lets the rest land.
static void SettleChange(uint64_t marksBefore, uint64_t n) {
    double limit = getenv("BENCH_WAIT") ? atof(getenv("BENCH_WAIT")) : 10;
    NSDate *start = NSDate.date;
    while (-start.timeIntervalSinceNow < limit) {
        Call(@"flushWatchForTesting");
        if ([MMTreeDisk.shared.stats[@"marks"] unsignedLongLongValue] >= marksBefore + n) break;
        [NSThread sleepForTimeInterval:0.2];
    }
    Settle();
}
static uint64_t Marks(void) { return [MMTreeDisk.shared.stats[@"marks"] unsignedLongLongValue]; }

static NSDictionary *Plain(MMTreeDiskFacts *f) {
    NSMutableDictionary *j = [f.json mutableCopy];
    [j removeObjectForKey:@"at"];
    return j;
}


static void Call(NSString *name) {
    SEL s = NSSelectorFromString(name);
    if ([MMTreeDisk.shared respondsToSelector:s]) ((void (*)(id, SEL))[MMTreeDisk.shared methodForSelector:s])(MMTreeDisk.shared, s);
}

static NSUInteger Walks(void) { return [MMTreeDisk.shared.stats[@"walks"] unsignedIntegerValue]; }
static BOOL Trusted(void) { return [MMTreeDisk.shared.stats[@"trusted"] unsignedIntegerValue] > 0; }
/// Lets 15 minutes pass, reads t cached and says whether that read walked.
static const char *Later(NSString *t) {
    NSUInteger w = Walks();
    MMTreeDiskTestSkew += 15 * 60 + 1;
    [MMTreeDisk.shared factsFor:t read:MMTreeDiskCached];
    [MMTreeDisk.shared waitForWalksForTesting];
    return Walks() > w ? "walked" : "kept";
}

static int Checks(NSString *t) {
    MMTreeDisk *d = MMTreeDisk.shared;
    Call(@"startWatching");
    [d factsFor:t read:MMTreeDiskNow];   // read before the watch covered it
    Settle();
    printf("uncovered=%d %s\n", Trusted(), Later(t));
    Settle();
    printf("covered=%d %s\n", Trusted(), Later(t));
    // A walk that finds what the last one found moves no generation; one that finds a change does.
    uint64_t g = d.generation;
    [d factsFor:t read:MMTreeDiskNow];
    printf("same_walk_generation=%s\n", d.generation == g ? "still" : "moved");
    NSString *deep = [t stringByAppendingPathComponent:@"src/m01/s1/f1.ts"];
    uint64_t m = Marks();
    [@"export const deep = 2;\n" writeToFile:deep atomically:NO encoding:NSUTF8StringEncoding error:nil];
    SettleChange(m, 1);
    printf("deep_change=%d %s\n", Trusted(), Later(t));
    printf("changed_walk_generation=%s\n", d.generation == g ? "still" : "moved");
    Settle();
    printf("quiet_again=%d %s\n", Trusted(), Later(t));
    // A change inside node_modules and one inside .git count as much.
    m = Marks();
    [@"x" writeToFile:[t stringByAppendingPathComponent:@"node_modules/pkg001/lib/more.js"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    SettleChange(m, 1);
    printf("cache_change=%d %s\n", Trusted(), Later(t));
    Settle(); Later(t);
    m = Marks();
    [@"x" writeToFile:[t stringByAppendingPathComponent:@".git/objects/o-new"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    SettleChange(m, 1);
    printf("git_change=%d %s\n", Trusted(), Later(t));
    Settle(); Later(t);
    // A file dated an hour ahead: kept while the clock is short of it, walked once it is within a minute.
    NSString *ahead = [t stringByAppendingPathComponent:@"src/m02/s2/ahead.ts"];
    m = Marks();
    [@"x" writeToFile:ahead atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSDate *when = [NSDate dateWithTimeIntervalSinceNow:3600 + MMTreeDiskTestSkew];
    [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: when} ofItemAtPath:ahead error:nil];
    SettleChange(m, 1); Later(t); Settle();
    printf("ahead_short=%s\n", Later(t));
    MMTreeDiskTestSkew += 3600;
    printf("ahead_reached=%s\n", Later(t));
    m = Marks();
    [NSFileManager.defaultManager removeItemAtPath:ahead error:nil];
    SettleChange(m, 1); Later(t); Settle(); Later(t);
    // Other cache names split the bytes another way.
    printf("before_names=%d\n", Trusted());
    d.cacheNames = [d.cacheNames arrayByAddingObject:@"src"];
    printf("names_changed=%d %s\n", Trusted(), Later(t));
    Settle(); Later(t);
    // A clone inside shares blocks, so what deleting frees can move with no event inside: never vouched for.
    NSString *a = [t stringByAppendingPathComponent:@"src/clone-a.md"], *b = [t stringByAppendingPathComponent:@"src/clone-b.md"];
    m = Marks();
    [[@"" stringByPaddingToLength:40000 withString:@"y" startingAtIndex:0] writeToFile:a atomically:NO encoding:NSUTF8StringEncoding error:nil];
    int rc = system([NSString stringWithFormat:@"cp -c '%@' '%@'", a, b].UTF8String);
    SettleChange(m, 1); Later(t); Settle();
    printf("clone_inside=%d %s rc=%d\n", Trusted(), Later(t), rc);
    m = Marks();
    [NSFileManager.defaultManager removeItemAtPath:a error:nil];
    [NSFileManager.defaultManager removeItemAtPath:b error:nil];
    SettleChange(m, 1); Later(t); Settle(); Later(t);
    printf("before_stop=%d\n", Trusted());
    Call(@"stopWatching");
    printf("stopped=%d %s\n", Trusted(), Later(t));
    NSDictionary *kept = Plain([d lastWalkOf:t]), *now = Plain([d factsFor:t read:MMTreeDiskNow]);
    printf("kept_matches_now=%d\n", [kept isEqualToDictionary:now]);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 2 && !strcmp(argv[1], "--checks")) return Checks(@(argv[2]));
        BOOL one = argc > 1 && !strcmp(argv[1], "--one");
        NSMutableArray<NSString *> *trees = [NSMutableArray new];
        for (int i = one ? 2 : 1; i < argc; i++) [trees addObject:@(argv[i])];
        if (!trees.count) return 2;
        if (one) {
            MMTreeDiskFacts *f = [MMTreeDisk.shared factsFor:trees[0] read:MMTreeDiskNow];
            struct rusage u; getrusage(RUSAGE_SELF, &u);
            printf("files %ld cpu %.3f maxrss_mb %.1f\n", (long)f.files, CPU(), u.ru_maxrss / 1048576.0);
            return 0;
        }
        int rounds = getenv("BENCH_ROUNDS") ? atoi(getenv("BENCH_ROUNDS")) : 4;
        Call(@"startWatching");
        ReadAll(trees);                       // the first look: every tree walks once, before and after
        Settle();
        ReadAll(trees);
        NSDictionary *s0 = MMTreeDisk.shared.stats; double c0 = CPU(); uint64_t g0 = MMTreeDisk.shared.generation;
        for (int r = 0; r < rounds; r++) {
            NSDictionary *a = MMTreeDisk.shared.stats; double c = CPU();
            MMTreeDiskTestSkew += 15 * 60 + 1; ReadAll(trees);
            NSDictionary *b = MMTreeDisk.shared.stats;
            printf("round %d: walks %llu entries %llu cpu %.3f\n", r + 1, [b[@"walks"] unsignedLongLongValue] - [a[@"walks"] unsignedLongLongValue],
                   [b[@"entries"] unsignedLongLongValue] - [a[@"entries"] unsignedLongLongValue], CPU() - c);
        }
        NSDictionary *s1 = MMTreeDisk.shared.stats; double c1 = CPU(); uint64_t g1 = MMTreeDisk.shared.generation;
        // One change among a tree's sources, and one inside another tree's node_modules.
        uint64_t m = Marks();
        NSString *a = [trees[0] stringByAppendingPathComponent:@"src/m00/s0/f0.ts"];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:a];
        [h seekToEndOfFile]; [h writeData:[@"export const changed = 1;\n" dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
        NSString *b = trees.count > 1 ? trees[1] : trees[0];
        [[@"module.exports = 'new';\n" stringByPaddingToLength:20000 withString:@"x" startingAtIndex:0]
            writeToFile:[b stringByAppendingPathComponent:@"node_modules/pkg000/lib/new.js"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
        // The code before #352 has no watch and counts no marks, so it waits the whole limit once.
        SettleChange(m, trees.count > 1 ? 2 : 1);
        double c2 = CPU();
        MMTreeDiskTestSkew += 15 * 60 + 1; ReadAll(trees);
        NSDictionary *s2 = MMTreeDisk.shared.stats; double c3 = CPU(); uint64_t g2 = MMTreeDisk.shared.generation;
        struct rusage u; getrusage(RUSAGE_SELF, &u);
        printf("trees %lu rounds %d\n", (unsigned long)trees.count, rounds);
        printf("idle: walks %llu entries %llu cpu %.3f\n", [s1[@"walks"] unsignedLongLongValue] - [s0[@"walks"] unsignedLongLongValue],
               [s1[@"entries"] unsignedLongLongValue] - [s0[@"entries"] unsignedLongLongValue], c1 - c0);
        printf("change: walks %llu entries %llu cpu %.3f\n", [s2[@"walks"] unsignedLongLongValue] - [s1[@"walks"] unsignedLongLongValue],
               [s2[@"entries"] unsignedLongLongValue] - [s1[@"entries"] unsignedLongLongValue], c3 - c2);
        // The generation moves once for each walk WorkForest's digest, and so the graph, would build again for.
        printf("generation: idle %llu change %llu\n", g1 - g0, g2 - g1);
        printf("maxrss_mb %.1f\n", u.ru_maxrss / 1048576.0);
        // Every kept walk against a walk now.
        int bad = 0;
        for (NSString *t in trees) {
            NSDictionary *kept = Plain([MMTreeDisk.shared lastWalkOf:t]), *now = Plain([MMTreeDisk.shared factsFor:t read:MMTreeDiskNow]);
            if (![kept isEqualToDictionary:now]) { bad++; fprintf(stderr, "%s kept %s now %s\n", t.UTF8String, kept.description.UTF8String, now.description.UTF8String); }
        }
        printf("mismatches %d\n", bad);
        return 0;
    }
}
