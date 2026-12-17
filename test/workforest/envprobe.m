// Issue #132: the keep and stop times, built as the app is, with no MM_TESTS. Prints the two WorkForest times of
// MMWFTree.m and the three LocoHost times of MMLHScan.m, in seconds, for the process's own environment. A check runs
// it with and without WORKFOREST_*_HOURS and LOCOHOST_*_MINUTES, MINMACS_HOME set both times, and wants one answer:
// a switch read by the shipped app could drop a keep ("session active", "files changed", "made N ago") or stop a
// server early. Built with every .m under Sources but main.m.
#import <Foundation/Foundation.h>
#import "Experts/WorkForest/MMWFTree.h"
#import "Experts/LocoHost/MMLHScan.h"

int main(int argc, const char **argv) {
    @autoreleasepool {
        // "nopref": idle is "-". Without MINMACS_HOME, MMLHIdleSeconds reads the person's locohost.idleMinutes pref,
        // which a check must not depend on. LOCOHOST_IDLE_MINUTES goes through the same gate as the other two.
        BOOL nopref = argc > 1 && strcmp(argv[1], "nopref") == 0;
        NSString *idle = nopref ? @"-" : [NSString stringWithFormat:@"%.0f", MMLHIdleSeconds()];
        printf("recent %.0f proactive %.0f idle %s uptime %.0f lh-proactive %.0f\n", MMWFRecent(), MMWFProactiveQuiet(),
               idle.UTF8String, MMLHMinUptime(), MMLHProactiveQuiet());
    }
    return 0;
}
