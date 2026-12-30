// Exercise the view's text and button gate with the real presenter but no AppKit objects.
#import "UI/MMObservatoryView.h"
#include <stdio.h>

static unsigned failures;
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "observatory_view.m:%d: %s\n", __LINE__, #expr); failures++; } } while (0)

@interface MMViewFace : NSObject <MMMinnieDisplaying>
@property (nonatomic) MMMinnieMood mood;
@property (nonatomic) BOOL reduced;
@end

@implementation MMViewFace
- (void)showMood:(MMMinnieMood)mood reduceMotion:(BOOL)reduceMotion {
    _mood = mood;
    _reduced = reduceMotion;
}
@end

static NSData *snapshot(unsigned seq, NSString *summary, NSString *rows) {
    NSString *text = [NSString stringWithFormat:
        @"{\"v\":\"hud.state.v1\",\"host\":\"air\",\"epoch\":2,\"run\":\"run_1\",\"seq\":%u,"
         "\"ts\":1000,\"staleAfterSec\":15,\"summary\":{%@},\"rows\":[%@]}", seq, summary, rows];
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

static MMObservatoryHUDCard *display(MMObservatoryHUD *hud) {
    MMObservatoryHUDCard *card = [[MMObservatoryHUDCard alloc] initWithCard:hud.card];
    CHECK(card.reviewEnabled == hud.card.canReview);
    __block unsigned presses = 0;
    [card requestReview:^{ presses++; }];
    CHECK(presses == (hud.card.canReview ? 1u : 0u));
    return card;
}

static void unavailable(MMObservatoryHUDCard *card) {
    CHECK([card.banner isEqual:@"Sensor utilgjengelig"]);
    CHECK([card.title isEqual:@"Fase ukjent"] && !card.summary.length && !card.rows.count);
    CHECK(!card.reviewEnabled);
}

static void checkPulseAges(void) {
    NSDictionary *pulse = @{@"phase": @"sprint", @"cpuPct": @34,
                            @"disk": @{@"freeMiB": @41984, @"reclaimMiB": @6144,
                                       @"reclaimAgeSec": @884, @"reclaimDirty": @NO}};
    MMObservatoryHUDCard *missing = [[MMObservatoryHUDCard alloc] initWithPulse:nil state:nil age:UINT64_MAX kept:@[]];
    CHECK([missing.title isEqual:@"Ingen måling"] && [missing.summary containsString:@"MinMacs får ikke lest en måling"]);
    CHECK([missing.summary containsString:@"Sjekk at måletjenesten er installert og kjører"] && ![missing.banner containsString:@"s siden"]);
    CHECK(!missing.reviewEnabled && !missing.rows.count);
    for (NSNumber *seconds in @[@15, @16, @60, @61]) {
        uint64_t age = seconds.unsignedLongLongValue;
        MMObservatoryHUDCard *card = [[MMObservatoryHUDCard alloc] initWithPulse:pulse state:nil age:age kept:@[]];
        NSString *rows = [card.rows componentsJoinedByString:@"\n"];
        CHECK([rows containsString:@"Kan frigjøres · ca. 6 GiB"]);
        NSString *when = [NSString stringWithFormat:@"Anslaget målt · %llu s siden", 884 + age];
        CHECK([rows containsString:when] && [rows containsString:@"Må oppdateres"] == (age >= 16));
        NSString *elapsed = [NSString stringWithFormat:@"%llu s siden", age];
        CHECK([card.banner containsString:elapsed]);
        CHECK([card.banner hasPrefix:@"Målt for "] == (age == 15));
        CHECK([card.banner hasPrefix:@"Kun status"] == (age > 15 && age <= 60));
        CHECK([card.title isEqual:@"Målingen er for gammel"] == (age == 61));
        CHECK([card.summary containsString:@"CPU 34 %"] == (age <= 60));
        CHECK(!card.reviewEnabled);
    }
}

int main(void) { @autoreleasepool {
    checkPulseAges();
    MMViewFace *face = [MMViewFace new];
    MMObservatoryHUD *hud = [[MMObservatoryHUD alloc] initWithHost:@"air" minnie:face];
    unavailable(display(hud));

    NSString *summary = @"\"phase\":\"normal\",\"cpuPct\":0,\"freeMiB\":18432,\"battery\":false,\"quiet\":true";
    NSString *rows = @"{\"kind\":\"trees\",\"count\":5},{\"kind\":\"protected\",\"count\":2},"
                      "{\"kind\":\"agents\",\"count\":0},{\"kind\":\"builds\",\"count\":18446744073709551615},"
                      "{\"kind\":\"trees\",\"count\":1}";
    NSData *data = snapshot(1, summary, rows);
    MMHUDReclaim reclaim = {.cleanable = YES};
    CHECK([hud presentData:data now:1000 monotonicSec:0 reclaim:&reclaim completedReceipt:NO reduceMotion:YES]);
    MMObservatoryHUDCard *fresh = display(hud);
    CHECK(fresh.reviewEnabled && !fresh.banner.length && face.reduced && face.mood == MMMinnieHungry);
    CHECK([fresh.title isEqual:@"● Rolig"]);
    CHECK([fresh.summary isEqual:@"CPU 0 % · Ledig 18 GiB\nNettstrøm · Stillemodus på"]);
    NSArray *lines = @[@"Arbeidstrær  5", @"Beskyttet  2", @"Agenter  0", @"Bygg  18446744073709551615", @"Arbeidstrær  1"];
    CHECK([fresh.rows isEqual:lines]);

    reclaim.cleanable = NO;
    CHECK([hud presentData:data now:1000 monotonicSec:1 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    MMObservatoryHUDCard *nothing = display(hud);
    CHECK(!nothing.reviewEnabled && !nothing.banner.length && [nothing.rows isEqual:lines]);
    reclaim.cleanable = YES;
    CHECK([hud presentData:data now:1000 monotonicSec:1 reclaim:NULL completedReceipt:YES reduceMotion:NO]);
    MMObservatoryHUDCard *estimate = display(hud);
    CHECK(!estimate.reviewEnabled && [estimate.banner isEqual:@"Må oppdateres"]);
    CHECK(face.mood == MMMinnieJoyful && !face.reduced);
    CHECK([hud presentData:data now:1000 monotonicSec:16 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    MMObservatoryHUDCard *stale = display(hud);
    CHECK(!stale.reviewEnabled && [stale.banner isEqual:@"16 s siden"]);
    CHECK([stale.rows isEqual:fresh.rows] && [stale.summary isEqual:fresh.summary]);
    CHECK([hud presentData:data now:1000 monotonicSec:60 reclaim:NULL completedReceipt:NO reduceMotion:NO]);
    CHECK([display(hud).banner isEqual:@"60 s siden · Må oppdateres"]);
    CHECK([hud presentData:data now:1000 monotonicSec:61 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    unavailable(display(hud));

    NSString *unknown = @"\"phase\":null,\"cpuPct\":null,\"freeMiB\":null,\"battery\":null,\"quiet\":false";
    NSData *next = snapshot(2, unknown, @"");
    CHECK([hud presentData:next now:1000 monotonicSec:62 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    MMObservatoryHUDCard *restored = display(hud);
    CHECK(restored.reviewEnabled && !restored.rows.count && !restored.banner.length);
    CHECK([restored.summary isEqual:@"CPU Ukjent · Ledig Ukjent\nUkjent strømkilde · Stillemodus av"]);
    CHECK(![hud presentData:data now:1000 monotonicSec:63 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    unavailable(display(hud));
    return failures ? 1 : 0;
} }
