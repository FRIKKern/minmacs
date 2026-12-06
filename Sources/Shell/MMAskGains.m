// Ask MinMacs, MMAsk.h: the gains rule. "what did you free this week", "how much came back today": the memory and
// disk that came back over the span, from the gains summary MMAskWorld read, and the newest actions as entries that
// show their log entry. It reads nothing itself and asks no model. It says what came back, never that the Mac is clean.
#import "Shell/MMAsk.h"
#import "Shell/MMWindowLog.h"
#import "Core/MMCore.h"

static const NSUInteger kShown = 5;             // the newest actions an answer shows

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }

static BOOL Has(NSArray<NSString *> *words, NSArray<NSString *> *any) {
    for (NSString *w in any) if ([words containsObject:w]) return YES;
    return NO;
}

BOOL MMAskAsksGains(NSArray<NSString *> *words) {
    // What would come back is the plan's.
    if (Has(words, @[@"would", @"will", @"could", @"can", @"should"])) return NO;
    if (Has(words, @[@"freed", @"reclaimed", @"gains", @"gained"])) return YES;
    NSUInteger back = [words indexOfObject:@"back"];
    if (back != NSNotFound && back > 0 && [@[@"came", @"got", @"gave", @"given"] containsObject:words[back - 1]]) return YES;
    BOOL span = Has(words, @[@"today", @"week", @"month", @"lately", @"recently"]);
    return Has(words, @[@"free", @"clean", @"cleaned", @"back"]) && (span || [words containsObject:@"did"]);
}

/// One finished action: a record, or a Wrap Up with its parts, as the summary counts actions.
@interface MMAskGainAct : NSObject
@property (copy) NSString *key, *kind, *subject;
@property BOOL run, diskPartial, trashPartial;
@property double at;                            // its newest row
@property uint64_t memory, disk, trash;
@end
@implementation MMAskGainAct
@end

/// Adds one row of the summary to an action or a total: a disk number only when measured, else the sum is no total.
static void Add(MMAskGainAct *x, NSDictionary *g) {
    x.memory += [g[@"memoryBack"] unsignedLongLongValue];
    NSString *state = Str(g[@"diskState"]);
    if ([state isEqualToString:MMGainDiskFreed]) {
        if ([g[@"diskBack"] isKindOfClass:NSNumber.class]) x.disk += [g[@"diskBack"] unsignedLongLongValue]; else x.diskPartial = YES;
    } else if ([state isEqualToString:MMGainDiskTrash]) {
        if ([g[@"diskInTrash"] isKindOfClass:NSNumber.class]) x.trash += [g[@"diskInTrash"] unsignedLongLongValue]; else x.trashPartial = YES;
    }
}

/// "1.0 GB memory and 2.0 GB or more disk". nil when neither came back.
static NSString *Back(MMAskGainAct *t, BOOL plus, NSString *join) {
    NSMutableArray *parts = [NSMutableArray new];
    NSString *p = plus ? @"+" : @"";
    if (t.memory) [parts addObject:[NSString stringWithFormat:@"%@%@ memory", p, MMWindowSizeText(t.memory, NO)]];
    if (t.disk) [parts addObject:[NSString stringWithFormat:@"%@%@ %@", p, MMWindowSizeText(t.disk, YES), t.diskPartial ? @"or more disk" : @"disk"]];
    return parts.count ? [parts componentsJoinedByString:join] : nil;
}

static NSString *Clock(double at) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; f.dateFormat = @"HH:mm";
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:at]];
}

/// For an action the log no longer holds: "Stopped :3000.", "Wrapped up a workstream."
static NSString *Fallback(MMAskGainAct *x) {
    if (x.run) return @"Wrapped up a workstream.";
    NSString *verb = @{MMGainServer: @"Stopped", MMGainApp: @"Quit", MMGainTab: @"Closed the tabs of", MMGainHelper: @"Stopped",
                       MMGainCache: @"Cleaned", MMGainWorktree: @"Removed the worktree"}[x.kind ?: @""] ?: @"Acted on";
    return [NSString stringWithFormat:@"%@ %@.", verb, x.subject ?: @"something"];
}

MMWindowAnswer *MMAskGains(NSArray<NSString *> *words, MMAskWorld *w, MMWindowAnswer *a) {
    a.kind = @"gains";
    NSInteger days = [words containsObject:@"today"] ? 1 : [words containsObject:@"month"] ? MMGainsKeepDays : 7;
    NSDate *now = w.now ?: NSDate.date;
    NSCalendar *cal = NSCalendar.currentCalendar;
    double start = [cal dateByAddingUnit:NSCalendarUnitDay value:-(days - 1) toDate:[cal startOfDayForDate:now] options:0].timeIntervalSince1970;
    NSString *span = days == 1 ? @"today" : [NSString stringWithFormat:@"in the last %ld days", (long)days];
    MMAskGainAct *total = [MMAskGainAct new];
    NSMutableArray<MMAskGainAct *> *acts = [NSMutableArray new];
    NSMutableDictionary<NSString *, MMAskGainAct *> *byKey = [NSMutableDictionary new];
    NSArray *rows = [w.gains[@"gains"] isKindOfClass:NSArray.class] ? w.gains[@"gains"] : @[];
    for (NSDictionary *g in rows) {   // newest first
        if (![g isKindOfClass:NSDictionary.class] || [g[@"undone"] boolValue]) continue;
        double at = [g[@"at"] doubleValue];
        if (at < start || at > now.timeIntervalSince1970) continue;
        NSString *run = Str(g[@"run"]), *key = run ?: Str(g[@"rid"]);
        if (!key) continue;
        MMAskGainAct *x = byKey[key];
        if (!x) {
            x = [MMAskGainAct new];
            x.key = key; x.run = run != nil; x.kind = Str(g[@"kind"]); x.subject = Str(g[@"subject"]); x.at = at;
            byKey[key] = x; [acts addObject:x];
        }
        Add(x, g);
        Add(total, g);
    }
    if (!acts.count) {
        a.answer = [NSString stringWithFormat:@"Nothing came back %@.", span];
        return a;
    }
    // Each action shows its entry of the log, by the record's rid, which is the entry's key.
    MMWindowLog *log = MMWindowLogFrom(w.rows, now, MMWindowLogMost, 0, 0);
    NSMutableDictionary<NSString *, MMWindowLogEntry *> *entries = [NSMutableDictionary new];
    for (MMWindowLogEntry *e in log.entries) if (e.key.length && !entries[e.key]) entries[e.key] = e;
    NSMutableArray<MMWindowAnswerEntry *> *out = [NSMutableArray new];
    for (MMAskGainAct *x in acts) {
        if (out.count >= kShown) break;
        MMWindowLogEntry *le = entries[x.key];
        MMWindowAnswerEntry *e = [MMWindowAnswerEntry new];
        e.sentence = le.sentence ?: Fallback(x);
        NSMutableArray *quiet = [NSMutableArray new];
        NSString *back = Back(x, YES, @" · ");
        if (back) [quiet addObject:back];
        if (x.trash || x.trashPartial) [quiet addObject:@"in the Trash"];
        [quiet addObject:le.detail ?: Clock(x.at)];
        e.detail = [quiet componentsJoinedByString:@" · "];
        e.logKey = le.key;
        [out addObject:e];
    }
    a.entries = out;
    NSString *lead = days == 1 ? @"Today" : [NSString stringWithFormat:@"In the last %ld days", (long)days];
    NSString *count = MMWindowCount((NSInteger)acts.count, @"action", @"actions");
    NSString *back = Back(total, NO, @" and ");
    NSMutableString *s = back ? [NSMutableString stringWithFormat:@"%@, %@ came back, from %@.", lead, back, count]
                              : [NSMutableString stringWithFormat:@"%@, %@ finished, and no memory or disk is counted back yet.", lead, count];
    if (total.diskPartial && !total.disk) [s appendString:@" What some freed on disk is not measured."];
    if (total.trash || total.trashPartial)
        [s appendFormat:@" %@ waits in the Trash, and counts once it is emptied.",
                        total.trash ? [MMWindowSizeText(total.trash, YES) stringByAppendingString:total.trashPartial ? @" or more" : @""] : @"More"];
    if (acts.count > out.count) [s appendFormat:@" The newest %lu are here.", (unsigned long)out.count];
    a.answer = s;
    return a;
}
