// The bench and check of MMTreeDisk's background walks, issue #352. Built with -DMM_TESTS.
// Usage: treediskbench [--one] <tree>...
// It reads every tree as the graph does, with a cached read, then lets 15 minutes pass rounds times through
// MMTreeDiskTestSkew, BENCH_ROUNDS or 4, with no change, and reads every tree again after each. Then it changes a
// source file in the first tree and adds a file to the second tree's node_modules, lets 15 minutes pass once more,
// and reads again. It prints the walks, the entries they read and the CPU time of those rounds, and then checks
// every tree's kept walk against a walk now: "mismatches" must be 0.
// --one walks the first tree once, now, so /usr/bin/time -l gives one walk's peak memory.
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

static void Settle(void) {
    SEL flush = NSSelectorFromString(@"flushWatchForTesting");
    [NSThread sleepForTimeInterval:1.5];   // the watch's latency is 0.5 s
    if ([MMTreeDisk.shared respondsToSelector:flush]) ((void (*)(id, SEL))[MMTreeDisk.shared methodForSelector:flush])(MMTreeDisk.shared, flush);
}

static NSDictionary *Plain(MMTreeDiskFacts *f) {
    NSMutableDictionary *j = [f.json mutableCopy];
    [j removeObjectForKey:@"at"];
    return j;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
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
        SEL start = NSSelectorFromString(@"startWatching");
        if ([MMTreeDisk.shared respondsToSelector:start]) ((void (*)(id, SEL))[MMTreeDisk.shared methodForSelector:start])(MMTreeDisk.shared, start);
        ReadAll(trees);                       // the first look: every tree walks once, before and after
        Settle();
        ReadAll(trees);
        NSDictionary *s0 = MMTreeDisk.shared.stats; double c0 = CPU();
        for (int r = 0; r < rounds; r++) { MMTreeDiskTestSkew += 15 * 60 + 1; ReadAll(trees); }
        NSDictionary *s1 = MMTreeDisk.shared.stats; double c1 = CPU();
        // One change among a tree's sources, and one inside another tree's node_modules.
        NSString *a = [trees[0] stringByAppendingPathComponent:@"src/m00/s0/f0.ts"];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:a];
        [h seekToEndOfFile]; [h writeData:[@"export const changed = 1;\n" dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
        NSString *b = trees.count > 1 ? trees[1] : trees[0];
        [[@"module.exports = 'new';\n" stringByPaddingToLength:20000 withString:@"x" startingAtIndex:0]
            writeToFile:[b stringByAppendingPathComponent:@"node_modules/pkg000/lib/new.js"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
        Settle();
        double c2 = CPU();
        MMTreeDiskTestSkew += 15 * 60 + 1; ReadAll(trees);
        NSDictionary *s2 = MMTreeDisk.shared.stats; double c3 = CPU();
        struct rusage u; getrusage(RUSAGE_SELF, &u);
        printf("trees %lu rounds %d\n", (unsigned long)trees.count, rounds);
        printf("idle: walks %llu entries %llu cpu %.3f\n", [s1[@"walks"] unsignedLongLongValue] - [s0[@"walks"] unsignedLongLongValue],
               [s1[@"entries"] unsignedLongLongValue] - [s0[@"entries"] unsignedLongLongValue], c1 - c0);
        printf("change: walks %llu entries %llu cpu %.3f\n", [s2[@"walks"] unsignedLongLongValue] - [s1[@"walks"] unsignedLongLongValue],
               [s2[@"entries"] unsignedLongLongValue] - [s1[@"entries"] unsignedLongLongValue], c3 - c2);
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
