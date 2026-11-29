// Insomnia's actions. See MMINActions.h.
#import "Experts/Insomnia/MMINActions.h"
#include <sys/sysctl.h>

/// MinMacs' own process, for the hold Keep Mac Awake takes. Read once from the kernel.
MMProcKey MMINSelfKey(void) {
    static MMProcKey k; static dispatch_once_t once;
    dispatch_once(&once, ^{
        struct kinfo_proc kp; size_t len = sizeof kp;
        int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
        k.pid = getpid();
        if (sysctl(mib, 4, &kp, &len, NULL, 0) == 0 && len == sizeof kp) k.startSec = (uint64_t)kp.kp_proc.p_starttime.tv_sec;
    });
    return k;
}

MMProcKey MMINKeyFrom(NSString *s) {
    NSArray *parts = [s componentsSeparatedByString:@":"];
    MMProcKey k = { 0, 0 };
    if (parts.count == 2) { k.pid = (pid_t)[parts[0] intValue]; k.startSec = (uint64_t)[parts[1] longLongValue]; }
    return k;
}


@implementation MMINLidAction
- (NSString *)kind { return @"lid"; }
- (NSString *)recheck { return [MMLidOverride unavailableReason]; }
- (NSString *)dryRun { return [NSString stringWithFormat:@"sudo -n /usr/bin/pmset -a disablesleep %d", self.want]; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    [MMUndo.shared note:record payload:@{@"lid": @(self.want), @"command": [self dryRun]}];
    return [MMLidOverride set:self.want error:error];
}
@end

@implementation MMINHoldAction
- (NSString *)kind { return @"hold"; }
- (NSString *)recheck { return self.key.pid > 1 ? nil : @"no process"; }
- (NSString *)dryRun { return [NSString stringWithFormat:@"keeps the Mac awake until pid %d exits: %@", self.key.pid, self.why]; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    [MMUndo.shared note:record payload:@{@"pid": @(self.key.pid), @"process": MMProcKeyString(self.key), @"reason": self.why ?: @""}];
    [MMGraph.shared holdAwake:self.why pid:self.key];
    return YES;
}
@end

@implementation MMINSetting
- (NSString *)kind { return @"setting"; }
- (NSString *)recheck { return self.key.length && self.value ? nil : @"no value"; }
- (NSString *)dryRun { return [NSString stringWithFormat:@"%@ becomes %@", self.key, self.value]; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    [MMUndo.shared note:record payload:@{@"key": self.key, @"from": self.old ?: NSNull.null, @"to": self.value}];
    MMSetPref(self.key, self.value);
    return YES;
}
@end
