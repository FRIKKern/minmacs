#import "MMObservatoryHUD.h"

@implementation MMObservatoryCard

- (instancetype)initWithState:(MMHUDState *)state freshness:(MMHUDFreshness)freshness
                    cleanable:(BOOL)cleanable completedReceipt:(BOOL)completed error:(NSError *)error {
    if ((self = [super init])) {
        _state = freshness.pulse == MMHUDUnavailable ? nil : state;
        _error = error;
        _freshness = freshness;
        _phaseLabel = MMHUDPhaseLabel(_state ? _state.phase : MMHUDUnknown);
        _cpuLabel = _state.cpuPct ? [NSString stringWithFormat:@"%@ %%", _state.cpuPct] : @"Ukjent";
        // The wire accepts uint64 MiB, while MMHUDBytes takes signed bytes.
        uint64_t mib = _state.freeMiB.unsignedLongLongValue;
        int64_t bytes = _state.freeMiB && mib <= (INT64_MAX >> 20) ? (int64_t)mib << 20 : -1;
        _freeSpaceLabel = MMHUDBytes(bytes, NO);
        _pulseNotice = MMHUDPulseNotice(freshness);
        _estimateNotice = MMHUDEstimateNotice(freshness);
        _canReview = MMHUDCanReview(freshness, cleanable);
        _mood = MMMinnieMoodFor(freshness, cleanable, completed && freshness.pulse == MMHUDCurrent);
    }
    return self;
}

@end

@implementation MMObservatoryHUD {
    MMHUDStateCursor *_cursor;
    __weak id<MMMinnieDisplaying> _minnie;
}

- (instancetype)initWithHost:(NSString *)host minnie:(id<MMMinnieDisplaying>)minnie {
    if ((self = [super init])) {
        _cursor = [[MMHUDStateCursor alloc] initWithHost:host];
        _minnie = minnie;
        _card = [[MMObservatoryCard alloc] initWithState:nil freshness:_cursor.freshness
                                              cleanable:NO completedReceipt:NO error:nil];
        [_minnie showMood:_card.mood reduceMotion:YES];
    }
    return self;
}

- (BOOL)presentData:(NSData *)data now:(uint64_t)now monotonicSec:(uint64_t)mono
            reclaim:(const MMHUDReclaim *)reclaim completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion {
    NSError *error = nil;
    MMHUDState *state = [[MMHUDState alloc] initWithData:data error:&error];
    BOOL accepted = state && [_cursor acceptState:state now:now monotonicSec:mono error:&error];
    MMHUDFreshness freshness = accepted ? _cursor.freshness : MMHUDAges(UINT64_MAX, UINT64_MAX, NO);
    if (accepted && reclaim)
        freshness = MMHUDAges(freshness.pulseAgeSec, reclaim->ageSec, reclaim->dirty);

    _card = [[MMObservatoryCard alloc] initWithState:state freshness:freshness
                                          cleanable:reclaim && reclaim->cleanable completedReceipt:completed error:error];
    [_minnie showMood:_card.mood reduceMotion:reduceMotion];
    return accepted;
}

@end
