// A check of MMTreeDisk for test/workforest.sh. Usage: treedisk <folder>
// The test writes treedisk.json with a walk of <folder> from an hour ago, under the folder's current change time.
// A fresh read must walk again and keep the new walk, so a cached read after it is new. A kept old walk would
// make every cached read start one more background walk, and every walk one more graph rebuild.
// Prints the age in seconds of the cached read, and of the fresh read, each "none" when the read gave no walk.
#import <Foundation/Foundation.h>
#import "Core/Know/MMTreeDisk.h"

static const char *AgeOf(MMTreeDiskFacts *f) {
    return f.at ? [NSString stringWithFormat:@"%.0f", -f.at.timeIntervalSinceNow].UTF8String : "none";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) return 2;
        NSString *path = @(argv[1]);
        MMTreeDiskFacts *fresh = [MMTreeDisk.shared factsFor:path read:MMTreeDiskFresh];
        MMTreeDiskFacts *cached = [MMTreeDisk.shared factsFor:path read:MMTreeDiskCached];
        printf("%s %s\n", AgeOf(cached), AgeOf(fresh));
        return 0;
    }
}
