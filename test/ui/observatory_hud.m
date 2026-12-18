// Exercise the presenter without a view, application, daemon or live clock.
#import "UI/MMObservatoryHUD.h"
#include <stdio.h>

static unsigned failures;
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "observatory_hud.m:%d: %s\n", __LINE__, #expr); failures++; } } while (0)

@interface MMTestMinnie : NSObject <MMMinnieDisplaying>
@property (nonatomic) MMMinnieMood mood;
@property (nonatomic) BOOL reduced;
@property (nonatomic) NSUInteger frames;
@end

@implementation MMTestMinnie
- (void)showMood:(MMMinnieMood)mood reduceMotion:(BOOL)reduceMotion {
    _frames = MMMinnieFaceFrames(48, _mood, mood, reduceMotion).count;
    _mood = mood;
    _reduced = reduceMotion;
}
@end

static NSData *snapshot(NSString *summary, unsigned seq) {
    NSString *text = [NSString stringWithFormat:
        @"{\"v\":\"hud.state.v1\",\"host\":\"air\",\"epoch\":2,\"run\":\"run_1\",\"seq\":%u,"
         "\"ts\":1000,\"staleAfterSec\":15,\"summary\":{%@},"
         "\"rows\":[{\"kind\":\"trees\",\"count\":5},{\"kind\":\"protected\",\"count\":2}]}", seq, summary];
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

static NSString *const pressure =
    @"\"phase\":\"pressure\",\"cpuPct\":18,\"freeMiB\":18432,\"battery\":false,\"quiet\":true";

static void presentation(void) {
    MMTestMinnie *face = [MMTestMinnie new];
    MMObservatoryHUD *hud = [[MMObservatoryHUD alloc] initWithHost:@"air" minnie:face];
    CHECK(!hud.card.state && !hud.card.error && hud.card.freshness.pulse == MMHUDUnavailable);
    CHECK(!hud.card.canReview && face.mood == MMMinnieResting && face.frames == 1);

    NSData *data = snapshot(pressure, 8);
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:NULL completedReceipt:NO reduceMotion:NO]);
    MMObservatoryCard *card = hud.card;
    CHECK(card.freshness.pulse == MMHUDCurrent && !card.pulseNotice.length && !card.error);
    CHECK([card.phaseLabel isEqual:@"▲ Under press"] && [card.cpuLabel isEqual:@"18 %"]);
    CHECK([card.freeSpaceLabel isEqual:@"18 GiB"] && card.state.quiet && [card.state.battery isEqual:@NO]);
    CHECK(card.state.rows.count == 2 && [card.state.rows.firstObject.kind isEqual:@"trees"]);
    CHECK([card.state.rows.lastObject.kind isEqual:@"protected"] && card.state.rows.lastObject.count == 2);
    CHECK(!card.canReview && [card.estimateNotice isEqual:@"Må oppdateres"] && face.mood == MMMinnieResting);

    MMHUDReclaim reclaim = {.ageSec = 884, .cleanable = YES};
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(hud.card.canReview && !hud.card.estimateNotice.length && hud.card.mood == MMMinnieHungry);
    CHECK(face.mood == hud.card.mood && !face.reduced && face.frames == 3);
    CHECK(!card.canReview && card.mood == MMMinnieResting); // previous card stays immutable
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:YES]);
    CHECK(face.reduced && face.mood == MMMinnieHungry && face.frames == 1);

    reclaim.ageSec++;
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(!hud.card.canReview && hud.card.freshness.estimateStale && face.mood == MMMinnieResting);
    reclaim.ageSec = 0;
    reclaim.dirty = YES;
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(!hud.card.canReview && hud.card.freshness.estimateStale && face.mood == MMMinnieResting);
    reclaim.dirty = NO;
    reclaim.cleanable = NO;
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(!hud.card.canReview && !hud.card.freshness.estimateStale && face.mood == MMMinnieResting);
    reclaim.cleanable = YES;
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:YES]);
    CHECK(hud.card.canReview && face.mood == MMMinnieHungry && face.reduced && face.frames == 1);
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:NULL completedReceipt:YES reduceMotion:NO]);
    CHECK(!hud.card.canReview && hud.card.mood == MMMinnieJoyful && face.mood == MMMinnieJoyful);

    // Wall time rolls back. Continuous time still ages the same sequence through sleep.
    CHECK([hud presentData:data now:1000 monotonicSec:11 reclaim:&reclaim completedReceipt:YES reduceMotion:NO]);
    CHECK(hud.card.freshness.pulse == MMHUDReadOnly && [hud.card.pulseNotice isEqual:@"16 s siden"]);
    CHECK(hud.card.state.rows.count == 2 && !hud.card.canReview && face.mood == MMMinnieResting);
    CHECK([hud presentData:data now:1000 monotonicSec:55 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK([hud.card.pulseNotice isEqual:@"60 s siden"] && [hud.card.freeSpaceLabel isEqual:@"18 GiB"]);
    CHECK([hud presentData:data now:1000 monotonicSec:56 reclaim:&reclaim completedReceipt:YES reduceMotion:NO]);
    CHECK(!hud.card.state && !hud.card.error && [hud.card.pulseNotice isEqual:@"Sensor utilgjengelig"]);
    CHECK([hud.card.phaseLabel isEqual:@"Fase ukjent"] && [hud.card.cpuLabel isEqual:@"Ukjent"]);
    CHECK([hud.card.freeSpaceLabel isEqual:@"Ukjent"] && !hud.card.canReview && face.mood == MMMinnieResting);
}

static void rejectionAndRecovery(void) {
    MMTestMinnie *face = [MMTestMinnie new];
    MMObservatoryHUD *hud = [[MMObservatoryHUD alloc] initWithHost:@"air" minnie:face];
    MMHUDReclaim reclaim = {.cleanable = YES};
    NSData *data = snapshot(pressure, 8);
    MMObservatoryHUD *other = [[MMObservatoryHUD alloc] initWithHost:@"sea" minnie:face];
    CHECK(![other presentData:data now:1000 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(other.card.error && !other.card.state && face.mood == MMMinnieResting);
    CHECK([hud presentData:data now:1015 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(hud.card.canReview && face.mood == MMMinnieHungry);
    for (NSData *bad in @[NSData.data, snapshot(pressure, 7), snapshot([pressure stringByAppendingString:@" "], 8)]) {
        CHECK(![hud presentData:bad now:1000 monotonicSec:11 reclaim:&reclaim completedReceipt:YES reduceMotion:NO]);
        CHECK([hud.card.error.domain isEqual:@"hud.state.v1"] && hud.card.freshness.pulse == MMHUDUnavailable);
        CHECK(!hud.card.state && !hud.card.canReview && face.mood == MMMinnieResting);
    }
    CHECK([hud presentData:data now:1000 monotonicSec:11 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(!hud.card.error && hud.card.freshness.pulseAgeSec == 16 && !hud.card.canReview);

    NSString *unknown = @"\"phase\":null,\"cpuPct\":null,\"freeMiB\":null,\"battery\":null,\"quiet\":false";
    CHECK([hud presentData:snapshot(unknown, 9) now:1000 monotonicSec:12 reclaim:NULL completedReceipt:NO reduceMotion:NO]);
    CHECK(hud.card.state && !hud.card.state.battery && [hud.card.phaseLabel isEqual:@"Fase ukjent"]);
    CHECK([hud.card.cpuLabel isEqual:@"Ukjent"] && [hud.card.freeSpaceLabel isEqual:@"Ukjent"]);
    NSString *zero = @"\"phase\":\"idle\",\"cpuPct\":0,\"freeMiB\":0,\"battery\":true,\"quiet\":false";
    CHECK([hud presentData:snapshot(zero, 10) now:1000 monotonicSec:13 reclaim:NULL completedReceipt:NO reduceMotion:NO]);
    CHECK([hud.card.cpuLabel isEqual:@"0 %"] && [hud.card.freeSpaceLabel isEqual:@"0 GiB"]);
    // One MiB under 10 GiB on the wire reads as 10 GiB, the same as 10240 MiB, not 10,00 GiB.
    NSString *edge = [zero stringByReplacingOccurrencesOfString:@"\"freeMiB\":0" withString:@"\"freeMiB\":10239"];
    CHECK([hud presentData:snapshot(edge, 12) now:1000 monotonicSec:14 reclaim:NULL completedReceipt:NO reduceMotion:NO]);
    CHECK([hud.card.freeSpaceLabel isEqual:@"10 GiB"]);
    NSString *huge = [pressure stringByReplacingOccurrencesOfString:@"18432" withString:@"18446744073709551615"];
    CHECK([hud presentData:snapshot(huge, 13) now:1000 monotonicSec:15 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK([hud.card.freeSpaceLabel isEqual:@"Ukjent"] && hud.card.canReview && face.mood == MMMinnieHungry);
}

int main(void) { @autoreleasepool {
    presentation();
    rejectionAndRecovery();
    return failures ? 1 : 0;
} }
