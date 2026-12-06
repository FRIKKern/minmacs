// MMAwakeOthers, MMSenses.h: the other processes that ask the Mac or its display to stay up, from the last Senses pass.
// `device` and `awake` both read it. It reads only the pass's assertions and sample, and runs nothing.
#import "Core/Senses/MMSenses.h"
#include <unistd.h>

NSArray<NSDictionary *> *MMAwakeOthers(MMPower *power, MMSample *sample, NSUInteger limit) {
    static NSSet *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ kinds = [NSSet setWithArray:@[@"PreventUserIdleSystemSleep", @"PreventSystemSleep", @"PreventUserIdleDisplaySleep",
                                                          @"NoIdleSleepAssertion", @"NoDisplaySleepAssertion"]]; });
    NSMutableArray *others = [NSMutableArray new];
    NSDictionary<NSNumber *, NSArray<NSDictionary *> *> *byPid = power.assertionsByPid;
    for (NSNumber *pid in [byPid.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (pid.intValue == getpid()) continue;
        for (NSDictionary *x in byPid[pid]) {
            if (![x isKindOfClass:NSDictionary.class] || ![kinds containsObject:x[@"AssertType"] ?: @""]) continue;
            if (others.count >= limit) return others;
            NSString *name = [sample proc:pid.intValue].name ?: ([x[@"Process Name"] isKindOfClass:NSString.class] ? x[@"Process Name"] : nil);
            [others addObject:@{@"pid": pid, @"process": name ?: NSNull.null, @"type": x[@"AssertType"],
                                @"name": [x[@"AssertName"] isKindOfClass:NSString.class] ? x[@"AssertName"] : @""}];
        }
    }
    return others;
}
