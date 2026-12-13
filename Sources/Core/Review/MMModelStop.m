#import "Core/Review/MMReview.h"

@interface MMModelStop ()
- (BOOL)hold:(NSTask *)t;
@end

@implementation MMModelStop {
    NSTask *_task;          // the child that runs now, under @synchronized(self)
    BOOL _stopped;
}
- (BOOL)stopped { @synchronized (self) { return _stopped; } }
- (void)stop {
    NSTask *t;
    @synchronized (self) { _stopped = YES; t = _task; }
    if (t.isRunning) [t terminate];   // SIGTERM; MMRunTask then reaps it and returns
}
/// The child of the call, or nil once it ended. NO when the stop was pressed before the child started.
- (BOOL)hold:(NSTask *)t { @synchronized (self) { if (t && _stopped) return NO; _task = t; return YES; } }
@end
