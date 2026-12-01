// Ask MinMacs, tier 0, MMAsk.h: the rule for what came back, from the gains table's summary that MMAskWorld holds.
// Like MMAsk.m it reads nothing, asks no model and acts on nothing.
#import "Shell/MMAsk.h"
#import "Shell/MMWindowLog.h"
#import "Core/MMCore.h"

const NSInteger MMAskGainsDays = 7;

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }
static NSDictionary *Dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }

static BOOL Has(NSArray<NSString *> *words, NSArray<NSString *> *any) {
    for (NSString *w in any) if ([words containsObject:w]) return YES;
    return NO;
}

static NSString *Sentence(NSString *s) {
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return s;
    s = [[s substringToIndex:1].uppercaseString stringByAppendingString:[s substringFromIndex:1]];
    return [s hasSuffix:@"."] ? s : [s stringByAppendingString:@"."];
}

/// "1.2 GB memory and 3.0 GB or more disk", as the plan's answer says it. nil for nothing.
static NSString *Gains(uint64_t memory, uint64_t disk, BOOL partial) {
    NSMutableArray *parts = [NSMutableArray new];
    if (memory) [parts addObject:[MMWindowSizeText(memory, NO) stringByAppendingString:@" memory"]];
    if (disk) [parts addObject:[MMWindowSizeText(disk, YES) stringByAppendingString:partial ? @" or more disk" : @" disk"]];
    return parts.count ? [parts componentsJoinedByString:@" and "] : nil;
}

static uint64_t U64(id v) { return [v isKindOfClass:NSNumber.class] && [v longLongValue] > 0 ? (uint64_t)[v unsignedLongLongValue] : 0; }

/// "what did you free this week", "how much came back today": memory and disk back over that span, from the gains
/// table's summary, and its newest actions, each with its entry in the log. It says what came back, never that the
/// Mac is clean, and a sum with a row nobody measured says "or more".
MMWindowAnswer *MMAskCameBack(NSArray<NSString *> *words, MMAskWorld *w, MMWindowAnswer *a) {
    a.kind = @"gains";
    BOOL week = Has(words, @[@"week", @"weeks"]);
    NSString *span = week ? [NSString stringWithFormat:@"in the last %ld days", (long)MMAskGainsDays] : @"today";
    NSDictionary *g = Dict(w.gains), *t = Dict(g[week ? @"total" : @"today"]);
    if (!t) { a.answer = @"MinMacs could not read what came back."; return a; }
    uint64_t memory = U64(t[@"memoryBack"]), disk = U64(t[@"diskBack"]), trash = U64(t[@"diskInTrash"]);
    BOOL partial = [t[@"diskBackPartial"] boolValue];
    NSInteger actions = [t[@"actions"] integerValue];
    NSString *back = Gains(memory, disk, partial);
    if (!back && partial) back = @"disk whose size was not measured";
    NSMutableArray *lead = [NSMutableArray new];
    if (back) [lead addObject:[NSString stringWithFormat:@"%@ came back %@, from %@.", [[back substringToIndex:1].uppercaseString stringByAppendingString:[back substringFromIndex:1]], span,
                                                         MMWindowCount(actions, @"action", @"actions")]];
    else [lead addObject:[NSString stringWithFormat:@"Nothing came back %@%@.", span,
                                                    actions ? [NSString stringWithFormat:@" from %@", MMWindowCount(actions, @"action", @"actions")] : @""]];
    if (trash) [lead addObject:[NSString stringWithFormat:@"%@%@ disk waits in the Trash, not back yet.", MMWindowSizeText(trash, YES), [t[@"diskInTrashPartial"] boolValue] ? @" or more" : @""]];
    a.answer = [lead componentsJoinedByString:@" "];
    // The newest actions of the span, each once, a part of a Wrap Up as its Wrap Up's entry in the log.
    NSDate *from = week ? [NSDate dateWithTimeIntervalSince1970:[g[@"since"] doubleValue]] : [NSCalendar.currentCalendar startOfDayForDate:w.now];
    MMWindowLog *log = MMWindowLogFrom(w.rows, w.now, 100000, 0, 0);
    NSMutableDictionary<NSNumber *, MMWindowLogEntry *> *byRow = [NSMutableDictionary new];
    for (MMWindowLogEntry *e in log.entries) byRow[@(e.row)] = e;
    NSMutableDictionary<NSString *, MMWindowLogEntry *> *entryOf = [NSMutableDictionary new];
    for (MMLogEntry *e in w.rows)
        if ([e.table isEqualToString:@"undo"] && e.rid.length && !entryOf[e.rid] && byRow[@(e.row)]) entryOf[e.rid] = byRow[@(e.row)];
    // A Wrap Up's parts add up to the one action they were.
    NSMutableArray<NSString *> *order = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *sums = [NSMutableDictionary new];
    for (id x0 in [g[@"gains"] isKindOfClass:NSArray.class] ? g[@"gains"] : @[]) {
        NSDictionary *x = Dict(x0);
        if (!x || [x[@"at"] doubleValue] < from.timeIntervalSince1970) continue;
        NSString *rid = Str(x[@"run"]) ?: Str(x[@"rid"]);
        if (!rid) continue;
        NSMutableDictionary *sum = sums[rid];
        if (!sum) { sums[rid] = sum = [@{@"rid": Str(x[@"rid"]) ?: rid, @"subject": Str(x[@"subject"]) ?: @"", @"memory": @0ULL, @"disk": @0ULL, @"partial": @NO} mutableCopy]; [order addObject:rid]; }
        sum[@"memory"] = @([sum[@"memory"] unsignedLongLongValue] + U64(x[@"memoryBack"]));
        sum[@"disk"] = @([sum[@"disk"] unsignedLongLongValue] + U64(x[@"diskBack"]));
        if ([x[@"measured"] isEqual:@NO]) sum[@"partial"] = @YES;
    }
    NSMutableArray<MMWindowAnswerEntry *> *out = [NSMutableArray new];
    for (NSString *rid in order) {
        if (out.count >= 5) break;
        NSDictionary *sum = sums[rid];
        MMWindowLogEntry *le = entryOf[rid] ?: entryOf[sum[@"rid"]];
        MMWindowAnswerEntry *e = [MMWindowAnswerEntry new];
        e.sentence = le.sentence ?: Sentence([sum[@"subject"] length] ? sum[@"subject"] : @"an action");
        e.logKey = le.key;
        NSString *one = Gains([sum[@"memory"] unsignedLongLongValue], [sum[@"disk"] unsignedLongLongValue], [sum[@"partial"] boolValue]);
        e.detail = one ? [@"+" stringByAppendingString:one] : nil;
        [out addObject:e];
    }
    a.entries = out;
    return a;
}
