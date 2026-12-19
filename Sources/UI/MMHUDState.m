#import "MMHUDState.h"
#include <string.h>

static void MMHUDReject(NSError **error, NSString *reason) {
    if (error) *error = [NSError errorWithDomain:@"hud.state.v1" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: reason}];
}

// Foundation's JSON decoder collapses duplicate keys and accepts non-integer number
// syntax. Read only the contract's literal ASCII tokens and unsigned decimal integers.
typedef struct { const char *next, *end; } MMHUDReader;

static void MMHUDSpaces(MMHUDReader *r) {
    while (r->next < r->end && (*r->next == ' ' || *r->next == '\t' ||
                                *r->next == '\r' || *r->next == '\n')) r->next++;
}

static BOOL MMHUDTake(MMHUDReader *r, const char *literal) {
    MMHUDSpaces(r);
    size_t n = strlen(literal);
    if ((size_t)(r->end - r->next) < n || memcmp(r->next, literal, n)) return NO;
    r->next += n;
    return YES;
}

static NSString *MMHUDReadToken(MMHUDReader *r, BOOL identifier) {
    if (!MMHUDTake(r, "\"")) return nil;
    const char *start = r->next;
    while (r->next < r->end && *r->next != '"') {
        char c = *r->next++;
        if (r->next - start > 32 || !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '_' || c == '-' || (!identifier && ((c >= 'A' && c <= 'Z') || c == '.')))) return nil;
    }
    if (r->next == r->end || r->next - start < (identifier ? 2 : 1)) return nil;
    NSUInteger length = r->next - start;
    r->next++;
    return [[NSString alloc] initWithBytes:start length:length encoding:NSASCIIStringEncoding];
}

static NSNumber *MMHUDInteger(MMHUDReader *r, uint64_t min, uint64_t max) {
    MMHUDSpaces(r);
    const char *start = r->next;
    uint64_t value = 0;
    while (r->next < r->end && *r->next >= '0' && *r->next <= '9') {
        unsigned digit = *r->next++ - '0';
        if (value > (UINT64_MAX - digit) / 10) return nil;
        value = value * 10 + digit;
    }
    if (r->next == start || (r->next - start > 1 && *start == '0')) return nil;
    return value >= min && value <= max ? @(value) : nil;
}

static NSDictionary *MMHUDObject(MMHUDReader *r, NSArray<NSString *> *keys, NSString *path, NSError **error);

static NSArray *MMHUDRows(MMHUDReader *r, NSError **error) {
    if (!MMHUDTake(r, "[")) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    if (MMHUDTake(r, "]")) return @[];
    do {
        if (rows.count == 32) {
            MMHUDReject(error, @"rows exceeds 32 items");
            return nil;
        }
        NSString *path = [NSString stringWithFormat:@"rows[%lu]", rows.count];
        NSDictionary *row = MMHUDObject(r, @[@"kind", @"count"], path, error);
        if (!row) return nil;
        [rows addObject:row];
    } while (MMHUDTake(r, ","));
    return MMHUDTake(r, "]") ? [rows copy] : nil;
}

static NSDictionary *MMHUDPhases(void) {
    return @{@"normal": @(MMHUDNormal), @"idle": @(MMHUDIdle),
             @"sprint": @(MMHUDSprint), @"pressure": @(MMHUDPressure)};
}

MMHUDPhase MMHUDPhaseFromToken(id token) {
    return [MMHUDPhases()[token] unsignedIntegerValue];
}

// Only the root admits summary and rows. Their own closed key sets bound the nesting.
static id MMHUDValue(MMHUDReader *r, NSString *key, NSError **error) {
    if ([key isEqual:@"summary"])
        return MMHUDObject(r, @[@"phase", @"cpuPct", @"freeMiB", @"battery", @"quiet"], key, error);
    if ([key isEqual:@"rows"]) return MMHUDRows(r, error);
    if ([key isEqual:@"v"]) return MMHUDTake(r, "\"hud.state.v1\"") ? @"hud.state.v1" : nil;
    if ([key isEqual:@"host"] || [key isEqual:@"run"]) return MMHUDReadToken(r, YES);
    if ([key isEqual:@"epoch"] || [key isEqual:@"seq"]) return MMHUDInteger(r, 1, UINT64_MAX);
    if ([key isEqual:@"staleAfterSec"]) return MMHUDInteger(r, 15, 15);
    if ([key isEqual:@"ts"] || [key isEqual:@"count"]) return MMHUDInteger(r, 0, UINT64_MAX);
    if ([key isEqual:@"kind"]) {
        NSString *kind = MMHUDReadToken(r, NO);
        return kind && [@[@"builds", @"agents", @"trees", @"protected"] containsObject:kind] ? kind : nil;
    }
    if (![key isEqual:@"quiet"] && MMHUDTake(r, "null")) return NSNull.null;
    if ([key isEqual:@"phase"]) {
        NSString *phase = MMHUDReadToken(r, NO);
        return phase && MMHUDPhases()[phase] ? phase : nil;
    }
    if ([key isEqual:@"cpuPct"]) return MMHUDInteger(r, 0, 100);
    if ([key isEqual:@"freeMiB"]) return MMHUDInteger(r, 0, UINT64_MAX);
    if ([key isEqual:@"battery"] || [key isEqual:@"quiet"]) {
        if (MMHUDTake(r, "true")) return @YES;
        if (MMHUDTake(r, "false")) return @NO;
    }
    return nil;
}

static NSDictionary *MMHUDObject(MMHUDReader *r, NSArray<NSString *> *keys, NSString *path, NSError **error) {
    NSMutableDictionary *object = [NSMutableDictionary dictionary];
    if (!MMHUDTake(r, "{")) {
        MMHUDReject(error, [path stringByAppendingString:@" must be an object"]);
        return nil;
    }
    for (NSUInteger i = 0; i < keys.count; i++) {
        if (i && !MMHUDTake(r, ",")) break;
        NSString *key = MMHUDReadToken(r, NO);
        if (!key || ![keys containsObject:key] || object[key] || !MMHUDTake(r, ":")) {
            MMHUDReject(error, [path stringByAppendingString:@" has an invalid or duplicate key"]);
            return nil;
        }
        NSError *nested = nil;
        id value = MMHUDValue(r, key, &nested);
        if (!value) {
            if (nested) {
                if (error) *error = nested;
            } else {
                MMHUDReject(error, [NSString stringWithFormat:@"Invalid value for %@.%@", path, key]);
            }
            return nil;
        }
        object[key] = value;
    }
    if (object.count != keys.count || !MMHUDTake(r, "}")) {
        MMHUDReject(error, [path stringByAppendingString:@" has missing or extra fields or invalid syntax"]);
        return nil;
    }
    return [object copy];
}

@implementation MMHUDRow
- (instancetype)initWithRow:(NSDictionary *)row {
    if ((self = [super init])) {
        _kind = row[@"kind"];
        _count = [row[@"count"] unsignedLongLongValue];
    }
    return self;
}
@end

@interface MMHUDState ()
@property (nonatomic, readonly) NSData *wire;
@end

@implementation MMHUDState {
    NSDictionary *_document;
}

- (instancetype)initWithData:(NSData *)data error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (!data.length || data.length > MMHUDStateMaxBytes) {
        MMHUDReject(error, @"hud.state.v1 must be 1 to 65535 bytes");
        return nil;
    }
    _wire = [data copy];
    const char *bytes = _wire.bytes;
    MMHUDReader reader = {bytes, bytes + _wire.length};
    _document = MMHUDObject(&reader, @[@"v", @"host", @"epoch", @"run", @"seq", @"ts",
                                      @"staleAfterSec", @"summary", @"rows"], @"hud.state.v1", error);
    if (!_document) return nil;
    MMHUDSpaces(&reader);
    if (reader.next != reader.end) {
        MMHUDReject(error, @"Trailing data after hud.state.v1");
        return nil;
    }
    _host = _document[@"host"];
    _run = _document[@"run"];
    _epoch = [_document[@"epoch"] unsignedLongLongValue];
    _seq = [_document[@"seq"] unsignedLongLongValue];
    _ts = [_document[@"ts"] unsignedLongLongValue];
    NSDictionary *summary = _document[@"summary"];
    _phase = MMHUDPhaseFromToken(summary[@"phase"]);
    _cpuPct = summary[@"cpuPct"] == NSNull.null ? nil : summary[@"cpuPct"];
    _freeMiB = summary[@"freeMiB"] == NSNull.null ? nil : summary[@"freeMiB"];
    _battery = summary[@"battery"] == NSNull.null ? nil : summary[@"battery"];
    _quiet = [summary[@"quiet"] boolValue];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *row in _document[@"rows"]) [rows addObject:[[MMHUDRow alloc] initWithRow:row]];
    _rows = [rows copy];
    return self;
}

- (NSData *)canonicalJSON {
    return [NSJSONSerialization dataWithJSONObject:_document options:NSJSONWritingSortedKeys error:NULL];
}
@end

@implementation MMHUDStateCursor {
    NSString *_host;
    MMHUDState *_previous;
    uint64_t _age, _mono;
}

- (instancetype)initWithHost:(NSString *)host {
    if ((self = [super init])) _host = [host copy];
    return self;
}

- (BOOL)acceptState:(MMHUDState *)state now:(uint64_t)now monotonicSec:(uint64_t)mono error:(NSError **)error {
    if (![state.host isEqual:_host] || state.ts > now) {
        MMHUDReject(error, @"Unexpected HUD host or future timestamp");
        return NO;
    }
    BOOL sameEpoch = state.epoch == _previous.epoch;
    BOOL repeat = sameEpoch && state.seq == _previous.seq;
    if (state.epoch < _previous.epoch || (sameEpoch && (![state.run isEqual:_previous.run] ||
        state.seq < _previous.seq)) || (repeat && ![state.wire isEqual:_previous.wire])) {
        MMHUDReject(error, @"HUD epoch, run or sequence conflicts with the previous snapshot");
        return NO;
    }
    uint64_t age = now - state.ts;
    if (repeat) {
        // A delayed replay must not rewind the baseline and count the same interval twice.
        mono = MAX(mono, _mono);
        uint64_t elapsed = mono - _mono;
        uint64_t advanced = elapsed > UINT64_MAX - _age ? UINT64_MAX : _age + elapsed;
        age = MAX(age, advanced);
    }
    _previous = state;
    _age = age;
    _mono = mono;
    return YES;
}

- (MMHUDFreshness)freshness {
    // The HUD carries no reclaim age. A current HUD alone can never authorize review.
    return MMHUDAges(_previous ? _age : UINT64_MAX, UINT64_MAX, NO);
}
@end
