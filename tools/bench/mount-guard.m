// Issue #312. The path guard used by MMRepoIndex ReadableAt, over 300 fixture worktrees.
#import "Core/Senses/MMVolumes.h"
#import "Core/Senses/MMPermissions.h"
#include "mount-fixture.h"
#include <sys/stat.h>
#include <time.h>

enum { kWorktrees = 300, kChecksPerWorktree = 24, kPasses = 7 };
static struct statfs gFixture[kMMFixtureMountCount];
static NSUInteger gReads;

// No permissions are needed for fixture checkouts. Link only the volume guard.
NSInteger MMPermFullDiskQuick(void) { return 0; }

static int ReadFixture(struct statfs **mounts, int flags) {
    gReads++;
    *mounts = malloc(sizeof gFixture);
    if (!*mounts) return 0;
    memcpy(*mounts, gFixture, sizeof gFixture);
    return kMMFixtureMountCount;
}

static double Median(NSArray<NSNumber *> *samples) {
    return [samples sortedArrayUsingSelector:@selector(compare:)][samples.count / 2].doubleValue;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        const char *home = getenv("MINMACS_HOME");
        if (argc != 2 || !home || !*home) return 2;
        struct stat startup, data;
        if (lstat("/", &startup) != 0 || lstat(home, &data) != 0) return 2;
        MMFillFixtureMounts(gFixture, startup.st_dev, data.st_dev);
        NSData *json = [NSData dataWithContentsOfFile:@(argv[1])];
        NSArray<NSString *> *paths = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil][@"worktrees"] : nil;
        if (paths.count != kWorktrees) return 2;
        NSString *prefix = [@(home) stringByAppendingString:@"/roots/"];
        for (NSString *path in paths) if (![path hasPrefix:prefix]) return 2;
        MMVolumesUseMountReader(ReadFixture);

        printf("%d worktrees, %d checks each, %d mount rows, median of %d passes\n",
               kWorktrees, kChecksPerWorktree, kMMFixtureMountCount, kPasses);
        for (int changes = -1; changes <= 0; changes++) {
            NSMutableArray<NSNumber *> *wall = [NSMutableArray new], *cpu = [NSMutableArray new], *reads = [NSMutableArray new];
            MMVolumesUseMountChangeReader(^int{ return changes; });
            for (int pass = 0; pass < kPasses; pass++) {
                MMVolumesForget();
                gReads = 0;
                uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
                uint64_t cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
                for (NSString *path in paths) {
                    @autoreleasepool {
                        for (int check = 0; check < kChecksPerWorktree; check++) {
                            NSString *why = MMBackgroundReadWhyNot(path);
                            if (why) {
                                fprintf(stderr, "fixture path refused: %s: %s\n", path.fileSystemRepresentation, why.UTF8String);
                                return 1;
                            }
                        }
                    }
                }
                uint64_t cpuElapsed = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart;
                uint64_t elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start;
                [wall addObject:@(elapsed / 1e6)];
                [cpu addObject:@(cpuElapsed / 1e6)];
                [reads addObject:@(gReads)];
            }
            printf("%s: %.0f table reads/pass, %.2f ms CPU, %.2f ms wall\n",
                   changes < 0 ? "notifications unavailable" : "notifications quiet", Median(reads), Median(cpu), Median(wall));
        }
    }
    return 0;
}
