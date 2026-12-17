// Foundation-only snapshots and caller-supplied clocks.
#import "UI/MMHUDState.h"
#include <stdio.h>

static unsigned failures;
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "hud_state.m:%d: %s\n", __LINE__, #expr); failures++; } } while (0)

static NSString *const canonical =
    @"{\"epoch\":2,\"host\":\"air\",\"rows\":[{\"count\":1,\"kind\":\"builds\"}],\"run\":\"run_1\","
     "\"seq\":8,\"staleAfterSec\":15,\"summary\":{\"battery\":false,\"cpuPct\":18,\"freeMiB\":18432,"
     "\"phase\":\"pressure\",\"quiet\":false},\"ts\":1000,\"v\":\"hud.state.v1\"}";

static NSData *bytes(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

static NSData *change(NSString *from, NSString *to) {
    CHECK([canonical containsString:from]);
    return bytes([canonical stringByReplacingOccurrencesOfString:from withString:to]);
}

static MMHUDState *decode(NSData *data) {
    NSError *error = nil;
    MMHUDState *state = [[MMHUDState alloc] initWithData:data error:&error];
    if (!state) fprintf(stderr, "Unexpected rejection: %s\n", error.localizedDescription.UTF8String);
    CHECK(state && !error);
    return state;
}

static void reject(NSData *data) {
    NSError *error = nil;
    MMHUDState *state = [[MMHUDState alloc] initWithData:data error:&error];
    CHECK(!state && [error.domain isEqual:@"hud.state.v1"] && error.localizedDescription.length);
}

static void fixtures(void) {
    NSData *valid = [NSData dataWithContentsOfFile:@"docs/2.0/contracts/valid/hud.state.v1.json"];
    NSData *invalid = [NSData dataWithContentsOfFile:@"docs/2.0/contracts/invalid/hud.state.v1.json"];
    CHECK(valid.length && invalid.length);
    MMHUDState *state = decode(valid);
    CHECK([state.canonicalJSON isEqual:bytes(canonical)]);
    CHECK([state.host isEqual:@"air"] && [state.run isEqual:@"run_1"]);
    CHECK(state.epoch == 2 && state.seq == 8 && state.ts == 1000);
    CHECK(state.phase == MMHUDPressure && [MMHUDPhaseLabel(state.phase) isEqual:@"▲ Under press"]);
    CHECK([state.cpuPct isEqual:@18] && [state.freeMiB isEqual:@18432]);
    CHECK(state.battery && !state.battery.boolValue && !state.quiet);
    CHECK(state.rows.count == 1 && [state.rows.firstObject.kind isEqual:@"builds"] && state.rows.firstObject.count == 1);
    reject(invalid);
    NSError *error = nil;
    CHECK(![[MMHUDState alloc] initWithData:invalid error:&error]);
    CHECK([error.localizedDescription containsString:@"rows[0].kind"]);
}

static void boundaries(void) {
    NSArray *phases = @[@"null", @"\"normal\"", @"\"idle\"", @"\"sprint\"", @"\"pressure\""];
    for (NSUInteger i = 0; i < phases.count; i++)
        CHECK(decode(change(@"\"pressure\"", phases[i])).phase == i);

    MMHUDState *state = decode(change(@"\"battery\":false,\"cpuPct\":18,\"freeMiB\":18432,\"phase\":\"pressure\",\"quiet\":false",
                                     @"\"battery\":null,\"cpuPct\":null,\"freeMiB\":null,\"phase\":null,\"quiet\":true"));
    CHECK(!state.battery && !state.cpuPct && !state.freeMiB && state.phase == MMHUDUnknown && state.quiet);
    CHECK(decode(change(@"false", @"true")).battery.boolValue);
    CHECK([decode(change(@":18,", @":0,")).cpuPct isEqual:@0]);
    CHECK([decode(change(@":18,", @":100,")).cpuPct isEqual:@100]);
    CHECK([decode(change(@":18432", @":0")).freeMiB isEqual:@0]);
    CHECK(decode(change(@":1000", @":0")).ts == 0);
    CHECK(decode(change(@"air", @"_-")).host.length == 2);
    CHECK(decode(change(@"run_1", @"0123456789abcdefghijklmnopqrstuv")).run.length == 32);

    NSString *maximum = @"18446744073709551615";
    for (NSString *field in @[@"\"epoch\":2", @"\"seq\":8", @"\"ts\":1000", @"\"freeMiB\":18432", @"\"count\":1"]) {
        NSString *prefix = [field substringToIndex:[field rangeOfString:@":"].location + 1];
        NSData *maxData = change(field, [prefix stringByAppendingString:maximum]);
        state = decode(maxData);
        CHECK([state.canonicalJSON isEqual:maxData]);
        CHECK(state.epoch == UINT64_MAX || state.seq == UINT64_MAX || state.ts == UINT64_MAX ||
              state.freeMiB.unsignedLongLongValue == UINT64_MAX || state.rows.firstObject.count == UINT64_MAX);
        for (NSString *bad in @[@"18446744073709551616", @"-1", @"01", @"1.0", @"1e0", @"true", @"\"1\""])
            reject(change(field, [prefix stringByAppendingString:bad]));
    }

    NSString *row = @"{\"count\":1,\"kind\":\"builds\"}";
    CHECK(!decode(change(row, @"")).rows.count);
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < 8; i++) {
        for (NSString *kind in @[@"builds", @"agents", @"trees", @"protected"])
            [rows addObject:[NSString stringWithFormat:@"{\"kind\":\"%@\",\"count\":0}", kind]];
    }
    state = decode(change(row, [rows componentsJoinedByString:@","]));
    CHECK(state.rows.count == 32 && [state.rows.lastObject.kind isEqual:@"protected"] && !state.rows.lastObject.count);
    [rows addObject:row];
    reject(change(row, [rows componentsJoinedByString:@","]));

    NSMutableData *padded = [bytes([canonical stringByPaddingToLength:65535 withString:@" " startingAtIndex:0]) mutableCopy];
    state = decode(padded);
    [padded appendBytes:" " length:1];
    reject(padded);
    CHECK([state.canonicalJSON isEqual:bytes(canonical)]);
}

static void malformed(void) {
    for (NSArray *pair in @[
        @[@"hud.state.v1", @"hud.state.v2"], @[@"air", @"a"], @[@"air", @"Air"], @[@"air", @"åir"],
        @[@"air", @"a\\u0069r"], @[@"run_1", @"ab.cd"], @[@"run_1", @"0123456789abcdefghijklmnopqrstuvw"],
        @[@"\"epoch\":2", @"\"epoch\":0"], @[@"\"seq\":8", @"\"seq\":0"], @[@":15,", @":16,"],
        @[@"\"pressure\"", @"\"other\""], @[@":18,", @":101,"], @[@":18,", @":false,"],
        @[@"\"battery\":false", @"\"battery\":0"], @[@"\"quiet\":false", @"\"quiet\":null"],
        @[@"\"quiet\":false", @"\"quiet\":1"], @[@"\"builds\"", @"null"], @[@"builds", @"other"],
        @[@"\"summary\":{", @"\"summary\":{\"extra\":1,"], @[@"\"seq\":8,", @""],
        @[@"\"ts\":1000", @"\"seq\":8"], @[@"\"battery\":false,", @""],
        @[@"\"battery\"", @"\"quiet\""], @[@"\"count\":1", @"\"kind\":\"trees\""],
        @[@"\"count\":1,", @""], @[@"\"count\":1", @"\"count\":1,\"extra\":0"],
        @[@"\"rows\":[", @"\"rows\":[null,"], @[@"}]", @"},]"], @[@"}]", @"}] ,\"extra\":true"],
        @[@"\"rows\":[{\"count\":1,\"kind\":\"builds\"}]", @"\"rows\":{}"],
        @[@"\"summary\":{", @"\"summary\":null,\"summary\":{"], @[@"v\"", @"v\\\""]
    ]) reject(change(pair[0], pair[1]));
    for (NSString *bad in @[@"", @"[]", @"null", @"{", [canonical stringByAppendingString:@"{}"],
                             [canonical stringByAppendingString:@","]]) reject(bytes(bad));
    NSMutableData *bad = [bytes(canonical) mutableCopy];
    [bad appendBytes:"\0" length:1];
    reject(bad);
}

static void observations(void) {
    MMHUDStateCursor *cursor = [[MMHUDStateCursor alloc] initWithHost:@"air"];
    CHECK(cursor.freshness.pulse == MMHUDUnavailable);
    MMHUDState *state = decode(bytes(canonical));
    CHECK(![cursor acceptState:state now:999 monotonicSec:0 error:NULL]);
    CHECK([cursor acceptState:state now:1015 monotonicSec:10 error:NULL]);
    CHECK(cursor.freshness.pulse == MMHUDCurrent && cursor.freshness.estimateStale);
    CHECK(!MMHUDCanReview(cursor.freshness, YES));
    for (NSData *bad in @[change(@"air", @"sea"), change(@"run_1", @"run_2"), change(@":2,", @":1,"),
                           change(@":8,", @":7,"), change(@":18,", @":19,"), change(@":18,", @":18, ")]) {
        NSError *error = nil;
        CHECK(![cursor acceptState:decode(bad) now:1050 monotonicSec:99 error:&error] && error);
        CHECK(cursor.freshness.pulseAgeSec == 15);
    }
    CHECK([cursor acceptState:decode(bytes(canonical)) now:1000 monotonicSec:11 error:NULL]);
    CHECK(cursor.freshness.pulse == MMHUDReadOnly && [MMHUDPulseNotice(cursor.freshness) isEqual:@"16 s siden"]);
    CHECK([cursor acceptState:state now:1060 monotonicSec:12 error:NULL]);
    CHECK(cursor.freshness.pulse == MMHUDReadOnly && cursor.freshness.pulseAgeSec == 60);
    CHECK([cursor acceptState:state now:1000 monotonicSec:13 error:NULL]);
    CHECK(cursor.freshness.pulse == MMHUDUnavailable && cursor.freshness.pulseAgeSec == 61);
    CHECK([cursor acceptState:state now:1000 monotonicSec:UINT64_MAX error:NULL]);
    CHECK(cursor.freshness.pulseAgeSec == UINT64_MAX);
    CHECK([cursor acceptState:decode(change(@":8,", @":9,")) now:1001 monotonicSec:UINT64_MAX error:NULL]);
    CHECK(cursor.freshness.pulseAgeSec == 1);
    NSData *restart = change(@"\"epoch\":2", @"\"epoch\":3");
    NSString *next = [[NSString alloc] initWithData:restart encoding:NSUTF8StringEncoding];
    next = [next stringByReplacingOccurrencesOfString:@"run_1" withString:@"run_2"];
    next = [next stringByReplacingOccurrencesOfString:@"\"seq\":8" withString:@"\"seq\":1"];
    CHECK([cursor acceptState:decode(bytes(next)) now:1000 monotonicSec:UINT64_MAX error:NULL]);
    CHECK(cursor.freshness.pulseAgeSec == 0);
}

int main(void) { @autoreleasepool {
    fixtures();
    boundaries();
    malformed();
    observations();
    return failures ? 1 : 0;
} }
