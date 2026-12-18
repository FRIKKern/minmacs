#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#import "UI/MMFormat.h"
#include <stdio.h>

// This fixture checks how `minmacs self` writes a CPU percent, linked against the real MMSelfCLI.m. Core and the shell
// stay out: what MMSelfCLI.m and MMArgs.m call of them is stubbed, and none of it runs.
NSString *MMSelfCPUText(double v);

MMSnapshot *MMCLISnapshot(BOOL inApp) { return nil; }
MMSnapshot *MMCLISettledSnapshot(BOOL inApp) { return nil; }
const double MMSelfBudgetCPU = 0.3, MMSelfBudgetWakeups = 1;
const uint64_t MMSelfBudgetMemory = 45ull << 20;
MMSelfRead MMSelfReadPid(pid_t pid) { return (MMSelfRead){0}; }
NSDictionary *MMSelfReportWith(pid_t pid, MMSelfRead before, MMSelfRead now, double secs, NSString *version, NSString *build) { return @{}; }
NSString *MMDuration(NSTimeInterval seconds) { return nil; }
// Only ask:timeout: is called; the rest of the class is not.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation MMCoreSocket
+ (NSDictionary *)ask:(NSDictionary *)request timeout:(NSTimeInterval)timeout { return nil; }
@end
#pragma clang diagnostic pop

int main(void) {
    @autoreleasepool {
        // Each line: a percent, and how self writes it. Just under 10 rounds to 10 and takes one decimal, as 10 does.
        NSMutableString *out = [NSMutableString new];
        for (NSNumber *v in @[@0, @0.004, @0.3, @9.994, @9.996, @9.9999, @10, @10.04, @123.456])
            [out appendFormat:@"%g -> %@\n", v.doubleValue, MMSelfCPUText(v.doubleValue)];
        fputs(out.UTF8String, stdout);
    }
    return 0;
}
