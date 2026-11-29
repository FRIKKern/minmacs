// MMStall.h: the work that may sit in a call MinMacs cannot bound, and which of it sits there now.
#import "Core/Runtime/MMStall.h"
#include <os/lock.h>

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<MMStall *> *gOpen;        // entered and not left, oldest first

@interface MMStall ()
@property (readwrite, copy) NSString *what;
@property (readwrite) NSDate *since;
@property BOOL named;                           // under gLock: MMStallsNewlyStuck handed it back
@end

@implementation MMStall

+ (instancetype)enter:(NSString *)what {
    MMStall *s = [MMStall new];
    s.what = what ?: @"work";
    s.since = NSDate.date;
    os_unfair_lock_lock(&gLock);
    if (!gOpen) gOpen = [NSMutableArray new];
    [gOpen addObject:s];
    os_unfair_lock_unlock(&gLock);
    return s;
}

- (void)leave {
    os_unfair_lock_lock(&gLock);
    [gOpen removeObjectIdenticalTo:self];
    os_unfair_lock_unlock(&gLock);
}

@end

static NSArray<MMStall *> *Stuck(NSTimeInterval seconds, BOOL onlyNew) {
    NSMutableArray *out = [NSMutableArray new];
    os_unfair_lock_lock(&gLock);
    for (MMStall *s in gOpen) {
        if (-s.since.timeIntervalSinceNow < seconds || (onlyNew && s.named)) continue;
        if (onlyNew) s.named = YES;
        [out addObject:s];
    }
    os_unfair_lock_unlock(&gLock);
    return out;
}

NSArray<MMStall *> *MMStallsStuck(NSTimeInterval seconds) { return Stuck(seconds, NO); }
NSArray<MMStall *> *MMStallsNewlyStuck(NSTimeInterval seconds) { return Stuck(seconds, YES); }
