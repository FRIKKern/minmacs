// The review broker, patterns P41 and P43 to P47, and the daily budget of decision 10.
// Ported from WorkForest's Review.m: batches in parallel, the judge through the same batches, and the summary
// with totals from code. New here: rules first, the fingerprint cache, one block per workstream and the budget.
#import "Core/MMStabilization.h"
#import "Core/Review/MMReview.h"
#import "Core/Act/MMAct.h"
#import "Core/Store/MMStore.h"
#import "Core/Review/MMInvestigate.h"
#import "Core/Store/MMLog.h"
#import "Core/Runtime/MMRuntime.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

const double MMMinConfidence = 0.6;
const double MMSureConfidence = 0.8;

@interface MMModel (MMBroker)
+ (MMAnswer *)ask:(NSString *)model system:(NSString *)system schema:(NSDictionary *)schema
            input:(NSDictionary *)input effort:(NSString *)effort ttl:(NSString *)ttl request:(MMReviewRequest *)request;
@end

@interface MMUsage (MMBroker)
- (MMUsage *)adding:(MMUsage *)o;
@end

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
static NSDictionary *Dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSArray *List(id v) { return [v isKindOfClass:NSArray.class] ? v : nil; }
static NSNumber *Num(id v) { return [v isKindOfClass:NSNumber.class] && isfinite([v doubleValue]) ? v : nil; }

static NSNumber *ConfidenceNumber(id v) {
    NSNumber *n = Num(v);
    return n && CFGetTypeID((__bridge CFTypeRef)n) != CFBooleanGetTypeID() && n.doubleValue >= 0 && n.doubleValue <= 1 ? n : nil;
}

static double Confidence(id v) { return ConfidenceNumber(v).doubleValue; }

// Used by both review and investigation when loading stored usage.
MMUsage *MMReviewStoredUsage(id value) {
    NSDictionary *j = Dict(value);
    if (!j) return nil;
    for (NSString *key in @[@"input", @"cache_write_5m", @"cache_write_1h", @"cache_read", @"output", @"thinking",
                            @"list_cost_usd", @"seconds"]) {
        if (!j[key]) continue;
        NSNumber *n = Num(j[key]);
        if (!n || n.doubleValue < 0 || n.doubleValue >= 0x1p53) return nil;
    }
    return [MMUsage fromJSON:j];
}

static NSString *Now(void) {
    return [NSISO8601DateFormatter stringFromDate:NSDate.date timeZone:NSTimeZone.localTimeZone formatOptions:NSISO8601DateFormatWithInternetDateTime];
}

#pragma mark - Storage

// Rows go to the SQLite log of P38, one row per review, verdict or usage record.

static void StoreAppend(NSString *table, NSString *expert, NSDictionary *body) {
    [MMLog.shared append:table rid:nil expert:expert subject:nil state:nil body:body];
}

/// Bodies of one table, newest first. expert nil means all, since nil means no limit, limit 0 means all.
static NSArray<NSDictionary *> *StoreRows(NSString *table, NSString *expert, NSDate *since, NSUInteger limit) {
    NSMutableArray *rows = [NSMutableArray new];
    for (MMLogEntry *e in [MMLog.shared latest:table expert:expert subject:nil since:since limit:limit])
        if (Dict(e.body)) [rows addObject:e.body];
    return rows;
}

#pragma mark - Verdict words, P41

@interface MMVerdictWords ()
@property (readwrite, copy) NSString *keep, *go, *unsure;
@end

@implementation MMVerdictWords

+ (instancetype)keep:(NSString *)keep go:(NSString *)go unsure:(NSString *)unsure {
    MMVerdictWords *w = [MMVerdictWords new];
    w.keep = keep; w.go = go; w.unsure = unsure;
    return w;
}

- (NSString *)wordFor:(MMVerdictKind)kind {
    return kind == MMVerdictKeep ? self.keep : kind == MMVerdictGo ? self.go : self.unsure;
}

- (MMVerdictKind)kindFor:(NSString *)word {
    if (![word isKindOfClass:NSString.class]) return MMVerdictUnsure;
    if ([word isEqualToString:self.keep]) return MMVerdictKeep;
    if ([word isEqualToString:self.go]) return MMVerdictGo;
    return MMVerdictUnsure;
}

@end

static MMVerdictWords *WordsFor(MMReviewRequest *q) { return q.words ?: [MMVerdictWords keep:@"keep" go:@"go" unsure:@"unsure"]; }

#pragma mark - Verdict

@interface MMVerdict ()
- (NSDictionary *)json;
+ (instancetype)fromJSON:(NSDictionary *)j;
- (MMVerdict *)copyVerdict;
@end

@interface MMReview ()
- (NSDictionary *)json;
+ (instancetype)fromJSON:(NSDictionary *)j;
@end

static NSString *const kKinds[] = {@"unsure", @"keep", @"go"};

@implementation MMVerdict

- (NSDictionary *)json {
    MMVerdictKind kind = self.kind >= MMVerdictUnsure && self.kind <= MMVerdictGo ? self.kind : MMVerdictUnsure;
    NSMutableDictionary *j = [@{@"kind": kKinds[kind], @"confidence": @(Confidence(@(self.confidence))), @"judged": @(self.judged)} mutableCopy];
    j[@"word"] = self.word; j[@"finding"] = self.findingID; j[@"fingerprint"] = self.fingerprint;
    j[@"about"] = self.about; j[@"reason"] = self.reason; j[@"keep_evidence"] = self.keepEvidence; j[@"decided_by"] = self.decidedBy;
    j[@"instance"] = self.instanceKey; j[@"context"] = self.context;
    j[@"investigated_by"] = self.investigatedBy; j[@"evidence"] = self.evidence;
    if (self.madeAt) j[@"made_at"] = @(self.madeAt.timeIntervalSince1970);
    return j;
}

+ (instancetype)fromJSON:(NSDictionary *)j {
    if (!Dict(j)) return nil;
    MMVerdict *v = [MMVerdict new];
    NSString *k = Str(j[@"kind"]);
    v.kind = [k isEqualToString:@"keep"] ? MMVerdictKeep : [k isEqualToString:@"go"] ? MMVerdictGo : MMVerdictUnsure;
    NSNumber *confidence = ConfidenceNumber(j[@"confidence"]);
    if (v.kind == MMVerdictGo && !confidence) return nil;
    v.confidence = confidence.doubleValue; v.judged = Num(j[@"judged"]).boolValue;
    v.word = Str(j[@"word"]); v.findingID = Str(j[@"finding"]); v.fingerprint = Str(j[@"fingerprint"]);
    v.about = Str(j[@"about"]); v.reason = Str(j[@"reason"]); v.keepEvidence = Str(j[@"keep_evidence"]); v.decidedBy = Str(j[@"decided_by"]);
    v.instanceKey = Str(j[@"instance"]); v.context = Str(j[@"context"]);
    v.investigatedBy = Str(j[@"investigated_by"]); v.evidence = Str(j[@"evidence"]);
    NSNumber *made = Num(j[@"made_at"]);
    if (made) v.madeAt = [NSDate dateWithTimeIntervalSince1970:made.doubleValue];
    return v;
}

- (MMVerdict *)copyVerdict { return [MMVerdict fromJSON:[self json]]; }

@end

#pragma mark - Review, P41

@implementation MMReview

- (NSDictionary *)json {
    // Rules are recomputed on each pass. Keep their counts and the actual pass time.
    // Only a model decision can be carried, with its original made_at.
    NSMutableDictionary *v = [NSMutableDictionary new];
    if (MMModelExecutionAllowed()) for (NSString *k in self.verdicts) {
        MMVerdict *x = self.verdicts[k];
        if (self.calls.count || [x.decidedBy isEqual:@"model"] || [x.decidedBy isEqual:@"judge"]) v[k] = [x json];
    }
    NSMutableArray *calls = [NSMutableArray new];
    for (MMUsage *u in self.calls) [calls addObject:u.json];
    NSMutableDictionary *j = [@{@"at": @(self.at.timeIntervalSince1970), @"mode": @(self.mode), @"finding_count": @(self.verdicts.count), @"verdicts": v, @"calls": calls,
                                @"actions": self.actions ?: @[], @"decided": self.decided ?: @{}, @"sent": @(self.sent)} mutableCopy];
    j[@"expert"] = self.expert; j[@"trigger"] = self.trigger; j[@"summary"] = self.summary; j[@"error"] = self.error;
    j[@"judge_error"] = self.judgeError; j[@"note"] = self.note; j[@"summary_words"] = self.summaryWords;
    return j;
}

+ (instancetype)fromJSON:(NSDictionary *)j {
    if (!Dict(j)) return nil;
    MMReview *r = [MMReview new];
    r.expert = Str(j[@"expert"]); r.trigger = Str(j[@"trigger"]); r.summary = Str(j[@"summary"]);
    r.error = Str(j[@"error"]); r.judgeError = Str(j[@"judge_error"]); r.note = Str(j[@"note"]); r.summaryWords = Str(j[@"summary_words"]);
    r.at = [NSDate dateWithTimeIntervalSince1970:Num(j[@"at"]).doubleValue];
    r.mode = Num(j[@"mode"]).integerValue;
    NSMutableDictionary *v = [NSMutableDictionary new];
    NSDictionary *vj = Dict(j[@"verdicts"]) ?: @{};
    for (NSString *k in vj) { MMVerdict *x = [MMVerdict fromJSON:vj[k]]; if (x) v[k] = x; }
    r.verdicts = v;
    NSMutableArray *calls = [NSMutableArray new];
    for (id c in List(j[@"calls"]) ?: @[]) { MMUsage *u = MMReviewStoredUsage(c); if (u) [calls addObject:u]; }
    r.calls = calls;
    r.actions = List(j[@"actions"]) ?: @[];
    r.decided = Dict(j[@"decided"]) ?: @{};
    r.sent = Num(j[@"sent"]).integerValue;
    return r;
}

- (MMVerdict *)verdictFor:(MMFinding *)f {
    MMVerdict *v = self.verdicts[f.findingID];
    if (!v) return nil;
    if (!(v.fingerprint == f.fingerprint || [v.fingerprint isEqualToString:f.fingerprint])) return nil;
    // The finding id outlives a restart, so a verdict made for an earlier instance says nothing about this one.
    // LocoHost 0.1 keyed its verdicts by pid and start time. The same rule holds for every expert.
    if (v.instanceKey.length && ![v.instanceKey isEqualToString:f.instanceKey ?: @""]) return nil;
    return v;
}

- (void)save { StoreAppend(@"review", self.expert, [self json]); }

+ (instancetype)lastFor:(NSString *)expert {
    return [self fromJSON:StoreRows(@"review", expert, nil, 1).firstObject];
}

+ (NSArray<MMReview *> *)historyFor:(NSString *)expert since:(NSDate *)since {
    NSMutableArray *l = [NSMutableArray new];
    for (NSDictionary *j in StoreRows(@"review", expert, since, 0)) { MMReview *r = [self fromJSON:j]; if (r) [l addObject:r]; }
    return l;
}

@end

#pragma mark - Budget, decision 10

@implementation MMBudget

+ (instancetype)shared {
    static MMBudget *b; static dispatch_once_t once;
    dispatch_once(&once, ^{ b = [MMBudget new]; b.dailyUncached = 652000; b.dailyListCostUSD = 1; });
    return b;
}

static NSDate *StartOfToday(void) { return [NSCalendar.currentCalendar startOfDayForDate:NSDate.date]; }

static BOOL Amount(id value) {
    NSNumber *n = Num(value);
    return n && CFGetTypeID((__bridge CFTypeRef)n) != CFBooleanGetTypeID() && n.doubleValue >= 0 && n.doubleValue < 0x1p53;
}

static BOOL Count(id value) {
    return Amount(value) && [value doubleValue] == [value integerValue];
}

- (NSDictionary<NSString *, MMUsage *> *)todayByExpert {
    NSArray<MMLogEntry *> *rows = nil;
    if (![MMLog.shared usageSince:StartOfToday() rows:&rows]) return nil;
    NSMutableDictionary *by = [NSMutableDictionary new];
    NSInteger total = 0;
    for (MMLogEntry *row in rows) {
        NSDictionary *j = Dict(row.body[@"usage"]);
        if (![row.expert isEqual:row.body[@"expert"]] || !Amount(row.body[@"at"]) || !Str(j[@"model"]).length ||
            !Amount(j[@"list_cost_usd"]) || !Amount(j[@"seconds"])) return nil;
        for (NSString *k in @[@"input", @"cache_write_5m", @"cache_write_1h", @"cache_read", @"output", @"thinking", @"uncached"])
            if (!Count(j[k])) return nil;
        MMUsage *u = MMReviewStoredUsage(j);
        if (!u || u.uncached != [j[@"uncached"] integerValue] || (u.uncached && !u.listCostUSD) ||
            u.uncached > NSIntegerMax - total) return nil;
        total += u.uncached;
        MMUsage *prior = by[row.expert];
        if (u.cacheRead > NSIntegerMax - prior.cacheRead || u.thinking > NSIntegerMax - prior.thinking) return nil;
        by[row.expert] = prior ? [prior adding:u] : u;
    }
    return by;
}

- (NSInteger)uncachedToday {
    NSInteger n = 0;
    for (MMUsage *u in self.todayByExpert.allValues) n += u.uncached;
    return n;
}

- (double)listCostToday {
    double c = 0;
    for (MMUsage *u in self.todayByExpert.allValues) c += u.listCostUSD;
    return c;
}

- (MMStateFile *)holdsToday {
    return [MMStateFile fileNamed:[NSString stringWithFormat:@"holds-%.0f", StartOfToday().timeIntervalSince1970] expert:@"review"];
}

// The cheapest supported uncached token costs at least $1 per million.
// Reserve at that rate, in whole units of the CLI's $0.0001 precision.
- (NSInteger)unitsWithHolds:(NSDictionary *)holds {
    if (!MMModelExecutionAllowed() || self.dailyUncached <= 0 || !isfinite(self.dailyListCostUSD) ||
        self.dailyListCostUSD <= 0 || (holds && !Dict(holds))) return 0;
    NSDictionary *usage = self.todayByExpert;
    if (!usage) return 0;
    NSInteger tokens = self.dailyUncached;
    double left = self.dailyListCostUSD;
    for (MMUsage *u in usage.allValues) {
        tokens -= u.uncached;
        left -= u.listCostUSD;
    }
    for (id value in holds.allValues) {
        NSDictionary *hold = Dict(value);
        if (!hold) return 0;
        if (hold[@"completed"]) {
            if (!Amount(hold[@"completed"]) || hold.count != 1) return 0;
            continue;
        }
        if (!Count(hold[@"units"]) || !Count(hold[@"tokens"])) return 0;
        NSInteger units = [hold[@"units"] integerValue];
        if (units < 1 || units > 2500 || [hold[@"tokens"] integerValue] != units * 100 || tokens < units * 100) return 0;
        tokens -= units * 100;
        left -= units / 10000.0;
    }
    if (tokens < 100 || !isfinite(left) || left < 0.0001) return 0;
    return MIN(tokens / 100, (NSInteger)floor(MIN(0.25, left) * 10000));
}

- (BOOL)allows:(NSString *)trigger {
    if (!MMModelExecutionAllowed()) return NO;
    NSError *error = nil;
    id holds = [self.holdsToday readWithError:&error];
    return !error && [self unitsWithHolds:holds] > 0;
}

// The same lock covers the complete usage read, both limits and the request identity.
// Missing receipts hold both budgets until tomorrow. Completed requests cool down for a minute.
- (double)reserve:(NSString *)key inFile:(MMStateFile *)file {
    __block NSInteger units = 0;
    BOOL wrote = [file updateIfReadable:^id(id disk) {
        units = [self unitsWithHolds:disk];
        if (!units || !key.length) return nil;
        NSMutableDictionary *holds = [disk mutableCopy] ?: [NSMutableDictionary new];
        NSDate *(^clock)(void) = MMReviewBroker.shared.clock;
        double cutoff = (clock ? clock() : NSDate.date).timeIntervalSince1970 - 60;
        for (NSString *k in disk) {
            NSNumber *at = disk[k][@"completed"];
            if (at && at.doubleValue <= cutoff) [holds removeObjectForKey:k];
        }
        if (holds[key]) return nil;
        holds[key] = @{@"units": @(units), @"tokens": @(units * 100)};
        return holds;
    }];
    return wrote ? units / 10000.0 : 0;
}

- (BOOL)record:(MMUsage *)usage expert:(NSString *)expert {
    if (!usage) return NO;
    return [MMLog.shared append:@"usage" rid:nil expert:expert subject:nil state:nil
                          body:@{@"at": @(NSDate.date.timeIntervalSince1970), @"expert": expert ?: @"", @"usage": usage.json}] != nil;
}

@end

// A missing mode still gives local cleanup its existing default. It never authorizes a model call.
BOOL MMReviewAutomatic(NSString *expert) {
    if (!MMModelExecutionAllowed()) return NO;
    if (!expert.length) return NO;
    NSString *mode = MMPrefString([expert stringByAppendingString:@".mode"], @"");
    return MMModeFrom(mode) > MMModeIdle;
}

BOOL MMReviewPermitted(MMReviewRequest *q) {
    if (!MMModelExecutionAllowed()) return NO;
    return [q.trigger isEqualToString:@"manual"] ||
        ((q.mode == MMModeProactive || q.mode == MMModeEager) && MMReviewAutomatic(q.expert));
}

static BOOL CanCall(MMReviewRequest *q) {
    return MMReviewPermitted(q) && MMReviewPriced(q.model) && [MMBudget.shared allows:q.trigger];
}

#pragma mark - Request

@implementation MMReviewRequest

- (instancetype)init {
    if ((self = [super init])) { _model = @"auto"; _trigger = @"manual"; _batchSize = 25; _parallel = 3; }
    return self;
}

@end

#pragma mark - Prompts and schemas

/// F6. The routine schema of one finding, in the expert's words. The enum lists keep, go, unsure in that order.
static NSDictionary *ItemSchema(MMVerdictWords *w) {
    return @{@"type": @"object", @"additionalProperties": @NO,
             @"required": @[@"about", @"confidence", @"id", @"keep_evidence", @"reason", @"verdict"],
             @"properties": @{@"id": @{@"type": @"string"}, @"verdict": @{@"type": @"string", @"enum": @[w.keep, w.go, w.unsure]},
                              @"confidence": @{@"type": @"number"}, @"about": @{@"type": @"string"},
                              @"reason": @{@"type": @"string"}, @"keep_evidence": @{@"type": @"string"}}};
}

/// The dispatch field of the first pass: who should look into the finding's folders before its verdict stands.
static NSDictionary *DispatchSchema(void) {
    return @{@"type": @"object", @"additionalProperties": @NO, @"required": @[@"question", @"to"],
             @"properties": @{@"to": @{@"type": @"string", @"enum": @[@"none", @"haiku", @"sonnet", @"opus"]},
                              @"question": @{@"type": @"string"}}};
}

/// The item schema with dispatch added, whatever schema the expert gave.
static NSDictionary *WithDispatch(NSDictionary *item) {
    NSMutableDictionary *i = [item mutableCopy];
    NSMutableDictionary *props = [Dict(item[@"properties"]) mutableCopy] ?: [NSMutableDictionary new];
    props[@"dispatch"] = DispatchSchema();
    i[@"properties"] = props;
    NSMutableArray *req = [List(item[@"required"]) mutableCopy] ?: [NSMutableArray new];
    if (![req containsObject:@"dispatch"]) [req addObject:@"dispatch"];
    i[@"required"] = [req sortedArrayUsingSelector:@selector(compare:)];
    return i;
}

static NSDictionary *ReviewSchemaWith(MMReviewRequest *q, BOOL dispatch) {
    NSDictionary *item = q.schema ?: ItemSchema(WordsFor(q));
    if (dispatch) item = WithDispatch(item);
    return @{@"type": @"object", @"additionalProperties": @NO, @"required": @[@"items", @"summary"],
             @"properties": @{@"items": @{@"type": @"array", @"items": item}, @"summary": @{@"type": @"string"}}};
}

static NSDictionary *ReviewSchema(MMReviewRequest *q) { return ReviewSchemaWith(q, YES); }

static NSDictionary *JudgeSchema(MMVerdictWords *w) {
    return @{@"type": @"object", @"additionalProperties": @NO, @"required": @[@"items"], @"properties": @{@"items": @{@"type": @"array", @"items": @{
        @"type": @"object", @"additionalProperties": @NO, @"required": @[@"confidence", @"decision", @"evidence", @"id", @"reason"],
        @"properties": @{@"id": @{@"type": @"string"}, @"decision": @{@"type": @"string", @"enum": @[w.keep, w.go]},
                         @"confidence": @{@"type": @"number"}, @"evidence": @{@"type": @"string"}, @"reason": @{@"type": @"string"}}}}}};
}

static BOOL MatchesReviewRow(NSDictionary *row, NSDictionary *schema) {
    for (NSString *key in schema[@"required"]) if (!row[key]) return NO;
    NSDictionary *properties = schema[@"properties"];
    for (NSString *key in row) {
        NSDictionary *field = properties[key];
        if (!field && [schema[@"additionalProperties"] isEqual:@NO]) return NO;
        id value = row[key];
        NSString *type = field[@"type"];
        if ([type isEqualToString:@"string"] && !Str(value)) return NO;
        if ([type isEqualToString:@"number"] && (!Num(value) || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID())) return NO;
        if ([type isEqualToString:@"object"] && (!Dict(value) || !MatchesReviewRow(value, field))) return NO;
        NSArray *choices = field[@"enum"];
        if (choices && ![choices containsObject:value]) return NO;
    }
    return YES;
}

/// Each entry is a valid row or a failure reason. A failure stays for that ID through all later rows.
static void CollectReviewRows(NSMutableDictionary<NSString *, id> *results, NSDictionary *response, NSArray<MMFinding *> *batch,
                              NSDictionary *schema, NSArray<NSString *> *agreementFields, NSString *conflictReason) {
    NSDictionary *item = schema[@"properties"][@"items"][@"items"];
    NSMutableDictionary<NSString *, NSString *> *byID = [NSMutableDictionary new];
    for (MMFinding *f in batch) byID[f.findingID] = f.findingID;
    for (id value in List(response[@"items"])) {
        NSDictionary *row = Dict(value);
        NSString *modelID = Str(row[@"id"]);
        NSString *findingID = modelID ? byID[modelID] : nil;
        if (!findingID || Str(results[findingID])) continue;
        if (!ConfidenceNumber(row[@"confidence"]) || !MatchesReviewRow(row, item)) {
            results[findingID] = @"the model returned a malformed row";
            continue;
        }
        NSDictionary *previous = Dict(results[findingID]);
        if (!previous) {
            results[findingID] = row;
            continue;
        }
        for (NSString *key in agreementFields) {
            if (previous[key] == row[key] || [previous[key] isEqual:row[key]]) continue;
            results[findingID] = conflictReason;
            break;
        }
    }
}

static void CollectVerdictRows(NSMutableDictionary<NSString *, id> *results, NSDictionary *response, NSArray<MMFinding *> *batch,
                               NSDictionary *schema) {
    CollectReviewRows(results, response, batch, schema, @[@"verdict", @"confidence", @"keep_evidence", @"dispatch"],
                      @"the model returned conflicting verdicts");
}

static MMVerdict *VerdictFromReviewRow(id result, MMFinding *f, MMVerdictWords *words, NSString *context, NSDate *now) {
    MMVerdict *w = [MMVerdict new];
    NSString *failure = Str(result);
    if (failure) {
        w.kind = MMVerdictKeep;
        w.reason = [NSString stringWithFormat:@"The review failed, so it stays: %@", failure];
        w.decidedBy = @"review-failed";
    } else {
        NSDictionary *row = Dict(result);
        w.confidence = Confidence(row[@"confidence"]);
        w.kind = w.confidence < MMMinConfidence ? MMVerdictUnsure : [words kindFor:row[@"verdict"]];
        w.about = Str(row[@"about"]); w.reason = Str(row[@"reason"]); w.keepEvidence = Str(row[@"keep_evidence"]) ?: @"";
        w.decidedBy = @"model";
    }
    w.word = [words wordFor:w.kind];
    w.findingID = f.findingID; w.fingerprint = f.fingerprint; w.instanceKey = f.instanceKey; w.context = context; w.madeAt = now;
    return w;
}

static NSDictionary *SummarySchema(void) {
    return @{@"type": @"object", @"additionalProperties": @NO, @"required": @[@"summary"], @"properties": @{@"summary": @{@"type": @"string"}}};
}

/// The judge's prompt, from WF and LH kJudge, in the expert's words.
static NSString *JudgeSystem(MMReviewRequest *q) {
    if (q.judgeSystem.length) return q.judgeSystem;
    MMVerdictWords *w = WordsFor(q);
    return [NSString stringWithFormat:
        @"You are the judge in %@'s Eager mode. Each finding below is quiet, has nothing that must keep it, "
        @"and a first review was not sure enough to act on it. The burden of proof is on the finding: "
        @"decide %@ only when a concrete fact shows that someone still needs it. Otherwise decide %@. "
        @"Every action MinMacs takes can be undone.\n\n"
        @"Evidence that counts: recent activity, an agent session active in the last hours, work that exists nowhere else, "
        @"or a name or message that says the work is ongoing or parked on purpose.\n"
        @"Not evidence: that it exists, that it is still running, activity from days ago, or that it might be useful someday.\n\n"
        @"first is the first pass, for reference. Weigh the facts, not its verdict. "
        @"For every finding return: id (copied exactly), decision (%@ or %@), confidence from 0 to 1, "
        @"evidence (the deciding fact for %@, empty otherwise), and reason (one plain sentence of at most 25 words naming the facts). "
        @"Return exactly one entry for every id.", q.expert ?: @"MinMacs", w.keep, w.go, w.keep, w.go, w.keep];
}

/// The summary prompt of WF kSummary, for any expert.
static NSString *SummarySystem(MMReviewRequest *q) {
    return [NSString stringWithFormat:
        @"You write the summary at the top of %@'s menu in MinMacs, a menu bar app on a developer's Mac. "
        @"Below is one line per finding with the review's verdict. Write two or three plain sentences: what stands out, "
        @"what is left over, and what you would act on. MinMacs writes the totals itself, so do not count. Name projects and branches, not paths.",
        q.expert ?: @"an expert"];
}

#pragma mark - Broker

@interface MMReviewBroker ()
@property NSMutableDictionary<NSString *, NSArray<id<MMRule>> *> *rules;
@property NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *ageMarks;
@property NSMutableDictionary<NSString *, MMReviewRequest *(^)(NSString *, MMSnapshot *)> *makers;
@property NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *counts;
@property NSMutableDictionary<NSString *, NSDate *> *lastWake;
@property NSMutableSet<NSString *> *pending;
@property dispatch_queue_t queue;
@end

static void *kOnReviewQueue = &kOnReviewQueue;

@implementation MMReviewBroker

+ (instancetype)shared {
    static MMReviewBroker *b; static dispatch_once_t once;
    dispatch_once(&once, ^{ b = [MMReviewBroker new]; });
    return b;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _rules = [NSMutableDictionary new]; _ageMarks = [NSMutableDictionary new]; _makers = [NSMutableDictionary new];
    _counts = [NSMutableDictionary new]; _lastWake = [NSMutableDictionary new]; _pending = [NSMutableSet new];
    _minGap = 600;
    _queue = MMQueue(@"core", @"review", QOS_CLASS_UTILITY);
    dispatch_queue_set_specific(_queue, kOnReviewQueue, kOnReviewQueue, NULL);
    return self;
}

- (void)registerRules:(NSArray<id<MMRule>> *)rules expert:(NSString *)expert {
    @synchronized (self) { self.rules[expert] = [rules copy] ?: @[]; }
}

- (void)setAgeMarks:(NSArray<NSNumber *> *)seconds expert:(NSString *)expert {
    @synchronized (self) { self.ageMarks[expert] = [seconds copy] ?: @[]; }
}

- (void)setRequestMaker:(MMReviewRequest *(^)(NSString *, MMSnapshot *))maker expert:(NSString *)expert {
    @synchronized (self) { if (maker) self.makers[expert] = [maker copy]; else [self.makers removeObjectForKey:expert]; }
}

- (void)count:(NSString *)key expert:(NSString *)expert by:(NSInteger)n {
    if (!n) return;
    @synchronized (self) {
        NSMutableDictionary *c = self.counts[expert ?: @""] ?: (self.counts[expert ?: @""] = [NSMutableDictionary new]);
        c[key] = @([c[key] integerValue] + n);
    }
}

- (NSDictionary<NSString *, NSNumber *> *)decidedCounts:(NSString *)expert {
    @synchronized (self) { return [self.counts[expert ?: @""] copy] ?: @{}; }
}

#pragma mark P46, the wake queue

- (void)skipped:(NSString *)reason expert:(NSString *)expert {
    if (!MMModelExecutionAllowed()) return;
    MMReview *blocked = [MMReview new];
    blocked.expert = expert; blocked.trigger = reason; blocked.at = NSDate.date;
    blocked.summary = @"Review skipped."; blocked.calls = @[]; blocked.verdicts = @{}; blocked.actions = @[];
    blocked.error = @"Review unavailable. Check the model price and daily budget.";
    [MMGraph.shared saveReview:blocked forExpert:expert];
}

- (void)wake:(NSString *)reason expert:(NSString *)expert {
    // M0 leaves the current review in place, even for a manual wake.
    if (!MMModelExecutionAllowed()) return;
    // A signal may arrive on main. Read prefs and the log off main, before queuing a review.
    if (NSThread.isMainThread) {
        dispatch_async(MMQueue(@"core", @"review.permission", QOS_CLASS_UTILITY), ^{ [self wake:reason expert:expert]; });
        return;
    }
    if (![reason isEqual:@"manual"] && !MMReviewAutomatic(expert)) return;
    if (![MMBudget.shared allows:reason] || !MMReviewPriced(MMPrefString(MMReviewModelKey, @"auto"))) {
        if ([reason isEqual:@"manual"]) [self skipped:reason expert:expert];
        return;
    }
    dispatch_async(self.queue, ^{
        BOOL manual = [reason isEqualToString:@"manual"];
        NSDate *last = self.lastWake[expert];
        NSTimeInterval since = last ? -last.timeIntervalSinceNow : INFINITY;
        if (!manual && since < self.minGap) {
            // Coalesced: one review runs when the gap has passed, however many wakes came in.
            if ([self.pending containsObject:expert]) return;
            [self.pending addObject:expert];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((self.minGap - since) * NSEC_PER_SEC)), self.queue, ^{
                [self.pending removeObject:expert];
                [self fire:reason expert:expert];
            });
            return;
        }
        [self fire:reason expert:expert];
    });
}

/// Runs on the review queue.
- (void)fire:(NSString *)reason expert:(NSString *)expert {
    if (![reason isEqual:@"manual"] && !MMReviewAutomatic(expert)) return;
    if (![MMBudget.shared allows:reason]) {
        [self skipped:reason expert:expert];
        return;
    }
    self.lastWake[expert] = NSDate.date;
    MMReviewRequest *(^maker)(NSString *, MMSnapshot *);
    @synchronized (self) { maker = self.makers[expert]; }
    if (!maker) return;
    MMSnapshot *s = MMGraph.shared.latest;
    MMReviewRequest *q = maker(reason, s);
    if (!q) return;
    if (!q.expert) q.expert = expert;
    if (!q.trigger.length || [q.trigger isEqualToString:@"manual"]) q.trigger = reason;
    MMReview *review = [self run:q];
    // Deliver in-memory rule verdicts with the terminal result.
    [MMGraph.shared saveReview:review forExpert:expert];
}

#pragma mark P43, P44, P47: the run

- (MMReview *)run:(MMReviewRequest *)q {
    NSMutableSet *ids = [NSMutableSet new];
    for (MMFinding *f in q.findings) {
        if (!f.findingID.length || [ids containsObject:f.findingID]) break;
        [ids addObject:f.findingID];
    }
    BOOL duplicate = ids.count != q.findings.count;
    if (duplicate || !CanCall(q)) {
        MMReview *r = [MMReview new];
        r.expert = q.expert; r.trigger = q.trigger; r.mode = q.mode; r.at = NSDate.date;
        r.verdicts = @{}; r.calls = @[]; r.actions = @[]; r.summary = @"Review skipped.";
        r.error = duplicate ? @"A finding ID is empty or duplicated." :
            !MMReviewPriced(q.model) ? @"The model price is unknown." : @"The review mode or daily budget does not allow a call.";
        return r;
    }
    if (dispatch_get_specific(kOnReviewQueue)) return [self runHere:q];
    __block MMReview *r;
    dispatch_sync(self.queue, ^{ r = [self runHere:q]; });
    return r;
}

/// The top owner of a finding, the workstream when it has one. Findings with the same top owner share a block.
static MMOwner *TopOwner(MMFinding *f) {
    MMOwner *o = f.owner;
    while (o.parent) o = o.parent;
    return o;
}

static NSString *BlockKey(MMFinding *f) {
    MMOwner *o = TopOwner(f);
    return o ? [NSString stringWithFormat:@"%ld:%@", (long)o.kind, o.key ?: @""] : @"";
}

#pragma mark The context key and the work keeps rule

NSString *const MMWorkKeepsRuleID = @"core.work-keeps";

/// /private/var and /private/tmp as /var and /tmp, so a real path and the path git or a session wrote compare equal.
static NSString *Plain(NSString *p) {
    if ([p hasPrefix:@"/private/var/"] || [p hasPrefix:@"/private/tmp/"]) p = [p substringFromIndex:8];
    return p.length > 1 && [p hasSuffix:@"/"] ? [p substringToIndex:p.length - 1] : p;
}

static BOOL Inside(NSString *path, NSString *folder) {
    if (!path.length || !folder.length) return NO;
    path = Plain(path); folder = Plain(folder);
    return [path isEqualToString:folder] || [path hasPrefix:[folder stringByAppendingString:@"/"]];
}

/// YES when path is in w's folder, by its path as kept or its resolved one, issue #101.
static BOOL InTree(NSString *path, MMWorktree *w) { return Inside(path, w.path) || Inside(path, w.realPath); }

/// The deepest worktree in facts that holds folder, in either form, else as before with /private as /var and /tmp,
/// or nil.
static MMWorktree *WorktreeHolding(NSString *folder, MMFacts *facts) {
    MMWorktree *best = MMWorktreeHolding(facts.worktrees, folder);
    if (best) return best;
    for (MMWorktree *w in facts.worktrees)
        if (Inside(folder, w.path) && (!best || w.path.length > best.path.length)) best = w;
    return best;
}

/// The newest session whose folder is in the worktree w, else in folder, or nil.
static MMSession *NewestSessionIn(MMWorktree *w, NSString *folder, MMFacts *facts) {
    MMSession *best = nil;
    for (MMSession *x in facts.sessions) {
        if (w ? !InTree(x.cwd, w) : !Inside(x.cwd, folder)) continue;
        if (!best || (x.lastActive && (!best.lastActive || [x.lastActive compare:best.lastActive] == NSOrderedDescending))) best = x;
    }
    return best;
}

/// The same buckets as the graph's workstream fingerprint, MMGraph.m.
static NSString *ActivityBucket(MMSession *x) {
    if (!x) return @"-";
    NSString *working = x.stillWorking ? @"w" : @"";
    if (!x.lastActive) return [working stringByAppendingString:@"?"];
    NSTimeInterval age = -x.lastActive.timeIntervalSinceNow;
    return [working stringByAppendingString:age < 15 * 60 ? @"0" : age < 2 * 3600 ? @"1" : age < 86400 ? @"2" : @"3"];
}

static NSString *SizeBucketOf(uint64_t bytes) {
    if (bytes < (1ull << 20)) return @"0";
    int b = 0;
    for (uint64_t v = bytes >> 20; v >= 4; v >>= 2) b++;
    return [NSString stringWithFormat:@"%d", b + 1];
}

NSString *MMReviewContext(MMFinding *f, MMFacts *facts) {
    NSString *folder = TopOwner(f).path ?: f.path;
    MMWorktree *w = folder.length ? WorktreeHolding(folder, facts) : nil;
    NSString *head = w ? [facts gitFor:w].head : nil;
    MMSession *x = folder.length ? NewestSessionIn(w, folder, facts) : nil;
    return [NSString stringWithFormat:@"g%@|a%@|z%@", head.length > 12 ? [head substringToIndex:12] : head.length ? head : @"-",
            ActivityBucket(x), SizeBucketOf(f.cost.diskFreed)];
}

/// Core's rule after the expert's own: work keeps decide keep with no model call.
static MMVerdict *WorkKeep(MMFinding *f) {
    if (!f.kept) return nil;
    MMVerdict *v = [MMVerdict new];
    v.kind = MMVerdictKeep; v.confidence = 1; v.reason = f.keepReasons.firstObject; v.keepEvidence = @"";
    v.decidedBy = MMWorkKeepsRuleID;
    return v;
}

#pragma mark The input

/// Appended to every system prompt, so the model reads the blocks the same way for every expert. It never changes,
/// so the prompt stays one cached prefix.
static NSString *const kInputNote =
    @"\n\nHow the input is laid out: blocks holds one block per workstream. w names its folder, ws holds the facts that every "
    @"finding in the block shares, and f lists the findings. all holds the facts that every finding in this call shares. "
    @"A fact in ws or all belongs to each of those findings as if it were listed with it. "
    @"0 and false are measured facts, such as no open connections. A fact that is left out was not known.";

static NSString *WithNote(NSString *system) { return [system ?: @"" stringByAppendingString:kInputNote]; }

/// The first pass decides, per finding, who looks into its folders before the verdict stands.
static NSString *const kDispatchNote =
    @"\n\nFor every finding also return dispatch. Someone can look into the finding's folders with Read, Grep and Glob "
    @"before your verdict stands. to is none when the facts settle it, which is most findings. "
    @"haiku sends Haiku for fast evidence: a few concrete facts, such as whether a file exists, what a script runs or when "
    @"the folder last changed. You get its evidence back and decide. "
    @"sonnet sends Sonnet for fast evidence and a conclusion: it looks and decides the verdict itself, for an ordinary question. "
    @"opus sends Opus, for a question where you are not sure Sonnet is smart enough: subtle work, facts that disagree, "
    @"or a mistake that would cost the developer. Dispatch only when what they find could change the verdict. "
    @"question is one concrete question for them, empty for none.";

/// The second look of the review's model, at findings Haiku gathered evidence for.
static NSString *const kEvidenceNote =
    @"\n\nThese findings were looked into before. first is your first verdict, and evidence is what a look into the "
    @"finding's folders found. Weigh the evidence with the facts and decide again.";

/// Haiku's system: evidence only, no verdict.
static NSString *const kEvidenceSystem =
    @"You gather evidence for MinMacs, a menu bar app on a developer's Mac, about one finding. Your only tools are Read, "
    @"Grep and Glob, and they open only the folders the message names. Never print secrets, keys, tokens or the contents "
    @"of .env files. Be fast: a few tool calls that answer the question, then stop. Return evidence: at most five short "
    @"plain facts you found, each naming the file or path it came from. No verdict and no advice.";

/// What Sonnet and Opus add to the expert's prompt when they look and conclude.
static NSString *const kConcludeNote =
    @"\n\nYou look into one finding yourself. Your only tools are Read, Grep and Glob, and they open only the folders "
    @"the message names. Never print secrets, keys, tokens or the contents of .env files. Read what answers the question, "
    @"then decide. Return verdict, confidence from 0 to 1, reason (one plain sentence of at most 25 words naming the facts) "
    @"and evidence (the files and facts you used, at most three sentences).";

static NSDictionary *ConcludeSchema(MMVerdictWords *w) {
    return @{@"type": @"object", @"additionalProperties": @NO, @"required": @[@"confidence", @"evidence", @"reason", @"verdict"],
             @"properties": @{@"verdict": @{@"type": @"string", @"enum": @[w.keep, w.go, w.unsure]}, @"confidence": @{@"type": @"number"},
                              @"reason": @{@"type": @"string"}, @"evidence": @{@"type": @"string"}}};
}

static NSDictionary *EvidenceSchema(void) {
    return @{@"type": @"object", @"additionalProperties": @NO, @"required": @[@"evidence"],
             @"properties": @{@"evidence": @{@"type": @"string"}}};
}

/// The most findings one review sends someone to look into. The pref review.dispatchMax, 5 by default; 0 turns it off.
static NSInteger DispatchMax(void) { return (NSInteger)MMPrefDouble(@"review.dispatchMax", 5); }

/// What the model gets for one batch: one block per workstream, its shared facts once, then each finding's own facts.
/// extra adds fields per finding, such as the judge's first review. MMModel compacts and redacts it all.
/// F5 and issue #34: a sharedKeys value that every finding of a block of two or more holds goes once in the block's ws,
/// and a value that every finding of a call of two or more holds goes once in all. Nothing is dropped, so the model
/// sees the same facts.
static NSDictionary *BatchInput(NSArray<MMFinding *> *batch, MMReviewRequest *q, NSDictionary *(^extra)(MMFinding *)) {
    NSMutableArray *blocks = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byKey = [NSMutableDictionary new];
    NSMutableArray<NSMutableDictionary *> *all = [NSMutableArray new];
    for (MMFinding *f in batch) {
        NSString *k = BlockKey(f);
        NSMutableDictionary *b = byKey[k];
        if (!b) {
            b = [NSMutableDictionary new];
            MMOwner *o = TopOwner(f);
            if (o) b[@"w"] = o.path ?: o.name ?: o.key;
            b[@"f"] = [NSMutableArray new];
            byKey[k] = b; [blocks addObject:b];
        }
        NSMutableDictionary *x = [(q.factsFor ? q.factsFor(f) : f.facts) ?: @{} mutableCopy];
        x[@"id"] = f.findingID;
        NSDictionary *more = extra ? extra(f) : nil;
        if (more) [x addEntriesFromDictionary:more];
        [b[@"f"] addObject:x];
        [all addObject:x];
    }
    for (NSMutableDictionary *b in blocks) {
        NSArray<NSMutableDictionary *> *fs = b[@"f"];
        if (fs.count < 2) continue;   // a block of one finding would only add the ws wrapper
        NSMutableDictionary *ws = [NSMutableDictionary new];
        for (NSString *key in q.sharedKeys) {
            id first = fs.firstObject[key];
            if (!first) continue;
            BOOL same = YES;
            for (NSDictionary *x in fs) if (![x[key] isEqual:first]) { same = NO; break; }
            if (!same) continue;
            ws[key] = first;
            for (NSMutableDictionary *x in fs) [x removeObjectForKey:key];
        }
        if (ws.count) b[@"ws"] = ws;
    }
    NSMutableDictionary *same = [NSMutableDictionary new];
    if (all.count > 1) {
        for (NSString *key in [all.firstObject.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            if ([key isEqualToString:@"id"]) continue;
            id first = all.firstObject[key];
            BOOL equal = YES;
            for (NSDictionary *x in all) if (![x[key] isEqual:first]) { equal = NO; break; }
            if (equal) same[key] = first;
        }
        for (NSMutableDictionary *x in all) [x removeObjectsForKeys:same.allKeys];
    }
    // Sorted keys put all and blocks before now, so the facts that stay the same come first.
    return same.count ? @{@"all": same, @"blocks": blocks, @"now": Now()} : @{@"blocks": blocks, @"now": Now()};
}

/// F4. Five minutes when this expert's last review was more than an hour ago, so one-shot facts are written at
/// 1.25 times input. One hour otherwise, so the system prompt stays cached between reviews.
static NSString *TTLFor(MMReview *prev) {
    return prev.at && -prev.at.timeIntervalSinceNow < 3600 ? @"1h" : @"5m";
}

/// libc keeps one process-wide list of powers of five for printing and reading doubles, and grows it on first need.
/// That growth is not safe across threads: __pow5mult_D2A links a new entry into the list before it clears the entry's
/// own next, with no barrier, so a second thread can walk into a stale or freed Bigint and crash in __mult_D2A. Issue
/// #394: three batches of one wrote their usage rows at once, and each row's time was the process's first double with
/// an exponent of 9. Grown here once, before the first parallel call, to its top: the largest and smallest doubles, and
/// a decimal longer than strtod reads directly. After that the list only is read.
static void GrowNumberTables(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static char text[1200];
        snprintf(text, sizeof text, "%.17g %.17g %.17g", 1.7976931348623157e308, 2.2250738585072014e-308, 4.9406564584124654e-324);
        (void)strtod("2.2250738585072011e-308", NULL);
        memset(text, '7', 1000);
        strlcpy(text + 1000, "e-1330", sizeof text - 1000);
        (void)strtod(text, NULL);
    });
}

/// WF Batches, Review.m:410. One call per batch of q.batchSize, q.parallel at a time. Every call's usage goes to
/// r.calls and the budget. Each answer goes through parse. Returns the indexes of the batches that failed.
- (NSIndexSet *)batches:(NSArray<MMFinding *> *)findings request:(MMReviewRequest *)q review:(MMReview *)r
                 system:(NSString *)system schema:(NSDictionary *)schema ttl:(NSString *)ttl
                  input:(NSDictionary *(^)(NSArray<MMFinding *> *))input
                  parse:(void (^)(NSDictionary *so, NSArray<MMFinding *> *batch))parse
                 errors:(NSMutableArray<NSString *> *)errors
             batchesOut:(NSArray<NSArray<MMFinding *> *> **)batchesOut {
    if (!CanCall(q)) { [errors addObject:@"The review mode or budget changed."]; return [NSIndexSet indexSet]; }
    NSUInteger size = q.batchSize ?: 25;
    // Findings of one workstream stay together, so their block is sent once. A batch takes whole blocks while they fit,
    // and only a block larger than a batch is split.
    NSMutableArray<NSString *> *order = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSMutableArray *> *blocks = [NSMutableDictionary new];
    for (MMFinding *f in findings) {
        NSString *k = BlockKey(f);
        if (!blocks[k]) { blocks[k] = [NSMutableArray new]; [order addObject:k]; }
        [blocks[k] addObject:f];
    }
    NSMutableArray *batches = [NSMutableArray new];
    NSMutableArray *cur = [NSMutableArray new];
    for (NSString *k in order) {
        NSArray *b = blocks[k];
        if (cur.count && cur.count + b.count > size) { [batches addObject:cur]; cur = [NSMutableArray new]; }
        for (MMFinding *f in b) {
            [cur addObject:f];
            if (cur.count == size) { [batches addObject:cur]; cur = [NSMutableArray new]; }
        }
    }
    if (cur.count) [batches addObject:cur];
    if (batchesOut) *batchesOut = batches;
    NSMutableIndexSet *failed = [NSMutableIndexSet new];
    NSMutableArray *calls = [r.calls mutableCopy] ?: [NSMutableArray new];
    dispatch_semaphore_t gate = dispatch_semaphore_create((long)MAX(1, q.parallel ?: 3));
    GrowNumberTables();
    dispatch_apply(batches.count, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) {
        dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
        MMAnswer *a = CanCall(q) ? [MMModel ask:q.model system:system schema:schema input:input(batches[i])
                                       effort:@"medium" ttl:ttl request:q] : nil;
        dispatch_semaphore_signal(gate);
        @synchronized (r) {
            if (a.usage) [calls addObject:a.usage];
            if (a.note && !r.note) r.note = a.note;
            NSDictionary *answer = Dict(a.json);
            if (answer) parse(answer, batches[i]);
            else {
                [failed addIndex:i];
                [errors addObject:batches.count > 1 ? [NSString stringWithFormat:@"batch %zu of %lu: %@", i + 1, (unsigned long)batches.count, a.error ?: @"review budget exhausted"]
                                                    : a.error ?: @"the model did not answer"];
            }
        }
    });
    r.calls = calls;
    return failed;
}

/// A verdict that may be carried to the next review while its fingerprint, instance and context hold: one the model
/// or the judge made. A rule decides again on every review, so a rule's verdict is never carried, and a failed judge
/// is asked again.
/// It also holds at most MMVerdictMaxAgeNow after the call that made it.
/// Part of every verdict's context. A verdict of an older era never carries over: bump it when the model reviews ask
/// or the facts they get change in a way that makes earlier verdicts worth less. e2: Opus and Sol replaced Haiku and
/// Luna, and 0 and false are sent, so a Haiku verdict made without "no connections" is asked again. e3: Opus dispatches
/// looks, so a verdict made without the chance of one is asked again. e4: ask again for verdicts made before row checks.
static NSString *const kVerdictEra = @"|e4";

static BOOL Carries(MMVerdict *v, NSString *context, NSDate *now, NSTimeInterval maxAge) {
    if (![v.decidedBy isEqualToString:@"model"] && ![v.decidedBy isEqualToString:@"judge"]) return NO;
    if (!v.madeAt || [now timeIntervalSinceDate:v.madeAt] > maxAge) return NO;
    return [v.context isEqualToString:context];   // a verdict saved before contexts, or before this era, is asked again
}

const NSTimeInterval MMVerdictMaxAge = 24 * 3600;

NSTimeInterval MMVerdictMaxAgeNow(void) {
    double h = MMPrefDouble(@"review.verdictMaxHours", 0);
    return h > 0 ? h * 3600 : MMVerdictMaxAge;
}

- (MMReview *)runHere:(MMReviewRequest *)q {
    MMReview *r = [MMReview new];
    r.expert = q.expert; r.trigger = q.trigger; r.mode = q.mode; r.at = NSDate.date; r.calls = @[]; r.actions = @[];
    MMVerdictWords *words = WordsFor(q);
    MMReview *prev = [MMReview lastFor:q.expert];
    NSDate *now = self.clock ? self.clock() : nil;
    if (!now) now = NSDate.date;
    NSTimeInterval maxAge = MMVerdictMaxAgeNow();
    NSArray<id<MMRule>> *rules;
    @synchronized (self) { rules = self.rules[q.expert ?: @""] ?: @[]; }

    // P47 first, then the fingerprint cache. Only what neither decides goes to the model.
    NSMutableDictionary<NSString *, MMVerdict *> *v = [NSMutableDictionary new];
    NSMutableArray<MMFinding *> *send = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSNumber *> *decided = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSString *> *contexts = [NSMutableDictionary new];
    for (MMFinding *f in q.findings) {
        NSString *ctx = [MMReviewContext(f, q.facts) ?: @"" stringByAppendingString:kVerdictEra];
        contexts[f.findingID] = ctx;
        MMVerdict *x = nil;
        for (id<MMRule> rule in rules) {
            x = [rule decide:f facts:q.facts];
            if (!x) continue;
            x.decidedBy = rule.ruleID;
            break;
        }
        if (!x) x = WorkKeep(f);
        if (!x) {
            MMVerdict *old = q.ignoreCache ? nil : [prev verdictFor:f];
            // A verdict saved before madeAt existed counts from the review that carried it last.
            if (old && !old.madeAt) { old = [old copyVerdict]; old.madeAt = prev.at; }
            if (Carries(old, ctx, now, maxAge)) { x = [old copyVerdict]; decided[@"cache"] = @([decided[@"cache"] integerValue] + 1); }
        } else decided[x.decidedBy] = @([decided[x.decidedBy] integerValue] + 1);
        if (!x) { [send addObject:f]; continue; }
        x.findingID = f.findingID; x.fingerprint = f.fingerprint; x.instanceKey = f.instanceKey; x.context = ctx;
        if (!x.word) x.word = [words wordFor:x.kind];
        v[f.findingID] = x;
    }

    NSMutableArray<NSString *> *summaries = [NSMutableArray new];
    NSUInteger batchCount = 0;
    NSMutableDictionary<NSString *, NSDictionary *> *dispatches = nil;
    if (send.count && !CanCall(q)) {
        r.error = @"The review mode or daily budget does not allow a call.";
    } else if (send.count) {
        r.sent = (NSInteger)send.count;   // a review the budget stops sends nothing
        NSMutableDictionary<NSString *, id> *results = [NSMutableDictionary new];
        NSDictionary *schema = ReviewSchema(q);
        NSMutableArray *errors = [NSMutableArray new];
        NSArray *batches = nil;
        dispatches = [NSMutableDictionary new];
        [self batches:send request:q review:r system:[WithNote(q.system) stringByAppendingString:kDispatchNote] schema:schema ttl:TTLFor(prev)
                input:^NSDictionary *(NSArray<MMFinding *> *batch) { return BatchInput(batch, q, nil); }
                parse:^(NSDictionary *so, NSArray<MMFinding *> *batch) {
            CollectVerdictRows(results, so, batch, schema);
            if (Str(so[@"summary"]).length) [summaries addObject:so[@"summary"]];
        } errors:errors batchesOut:&batches];
        NSInteger byModel = 0;
        for (MMFinding *f in send) {
            NSString *findingID = f.findingID;
            id result = results[findingID];
            if (!result || v[findingID]) continue;
            v[findingID] = VerdictFromReviewRow(result, f, words, contexts[findingID], now);
            NSDictionary *row = Dict(result);
            if (!row) continue;
            byModel++;
            NSDictionary *dispatch = Dict(row[@"dispatch"]);
            NSString *to = Str(dispatch[@"to"]);
            if ([@[@"haiku", @"sonnet", @"opus"] containsObject:to ?: @""]) dispatches[findingID] = dispatch;
        }
        batchCount = batches.count;
        decided[@"model"] = @(byModel);
        if (errors.count) r.error = errors.firstObject;
        NSUInteger answered = 0;
        for (MMFinding *f in send) if (v[f.findingID]) answered++;
        if (!r.error && answered < send.count)
            r.error = [NSString stringWithFormat:@"the answer covered %lu of %lu finding%@", (unsigned long)answered, (unsigned long)send.count, send.count == 1 ? @"" : @"s"];
    }
    // The first pass decides who looks into which finding before its verdict stands.
    if (dispatches.count && !r.error) {
        NSInteger looked = [self dispatch:dispatches request:q review:r verdicts:v contexts:contexts now:now];
        if (looked) decided[@"investigated"] = @(looked);
    }
    r.verdicts = v;
    for (NSString *k in decided) [self count:k expert:q.expert by:decided[k].integerValue];
    r.decided = decided;

    // P44. The judge looks at what the review keeps: free to decide, decided by the model, not judged and not a sure go.
    if (q.judge && !r.error) {
        NSMutableArray *j = [NSMutableArray new];
        for (MMFinding *f in q.findings) {
            MMVerdict *x = v[f.findingID];
            if (!x || f.kept || x.judged || ![x.decidedBy isEqualToString:@"model"]) continue;
            if (x.kind == MMVerdictGo && x.confidence >= MMSureConfidence) continue;
            [j addObject:f];
        }
        if (j.count) [self judge:j request:q into:r];
        // Only the judge's verdicts of this review count. A judge verdict the cache carried counts as cache.
        NSInteger judged = 0;
        for (MMFinding *f in j) if ([r.verdicts[f.findingID].decidedBy isEqualToString:@"judge"]) judged++;
        if (judged) { NSMutableDictionary *d = [r.decided mutableCopy]; d[@"judge"] = @(judged); r.decided = d; }
    }

    // P45. Words from the model, numbers from code.
    NSMutableDictionary *counts = [NSMutableDictionary new];
    for (MMVerdict *x in r.verdicts.allValues) counts[x.word ?: @"none"] = @([counts[x.word ?: @"none"] integerValue] + 1);
    NSUInteger missing = q.findings.count > r.verdicts.count ? q.findings.count - r.verdicts.count : 0;
    if (missing) counts[@"not reviewed"] = @(missing);
    NSString *wordsText = nil;
    if (batchCount == 1 || (r.error && summaries.count)) wordsText = summaries.firstObject;
    else if (batchCount > 1 && summaries.count) {
        r.summaryWords = nil;
        NSString *s = [self summarize:r counts:@{} request:q];
        wordsText = r.summaryWords ?: [summaries componentsJoinedByString:@" "];
        (void)s;
    } else if (batchCount == 0) wordsText = prev.summaryWords;   // no model call, so the last words still hold
    r.summaryWords = wordsText;
    r.summary = [self summaryText:counts words:wordsText];
    [r save];
    return r;
}

static NSString *CountsSentence(NSDictionary<NSString *, NSNumber *> *counts) {
    NSArray *keys = [counts.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSComparisonResult c = [counts[b] compare:counts[a]];
        return c != NSOrderedSame ? c : [a compare:b];
    }];
    NSInteger total = 0;
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *k in keys) {
        total += counts[k].integerValue;
        [parts addObject:[NSString stringWithFormat:@"%ld %@", (long)counts[k].integerValue, [k stringByReplacingOccurrencesOfString:@"_" withString:@" "]]];
    }
    if (!parts.count) return @"Nothing to review.";
    return [NSString stringWithFormat:@"%ld finding%@: %@.", (long)total, total == 1 ? @"" : @"s", [parts componentsJoinedByString:@", "]];
}

- (NSString *)summaryText:(NSDictionary *)counts words:(NSString *)words {
    NSString *c = CountsSentence(counts);
    return words.length ? [NSString stringWithFormat:@"%@ %@", c, words] : c;
}

#pragma mark Dispatch: Haiku for evidence, Sonnet for evidence and a conclusion, Opus where Sonnet may not be enough

/// The finding's facts as the review sent them, compacted and redacted the same way.
static NSString *FactsText(MMFinding *f, MMReviewRequest *q) {
    NSDictionary *facts = q.factsFor ? q.factsFor(f) : f.facts;
    return [[NSString alloc] initWithData:MMReviewJSON(MMCompactFacts(facts ?: @{}, nil) ?: @{}) encoding:NSUTF8StringEncoding] ?: @"{}";
}

/// Runs the looks the first pass asked for, at most DispatchMax, three at a time, and writes what they decide into v.
/// Haiku's evidence goes back to the review's model in one more call. Returns how many
/// verdicts a look changed or confirmed.
- (NSInteger)dispatch:(NSDictionary<NSString *, NSDictionary *> *)dispatches request:(MMReviewRequest *)q review:(MMReview *)r
             verdicts:(NSMutableDictionary<NSString *, MMVerdict *> *)v contexts:(NSDictionary *)contexts now:(NSDate *)now {
    NSInteger max = DispatchMax();
    if (max <= 0 || !CanCall(q)) return 0;
    MMVerdictWords *words = WordsFor(q);
    // Opus first, then Sonnet, then Haiku, in the order the findings came, so the cap keeps the hardest questions.
    // Only a finding with a folder to read counts against the cap.
    NSMutableArray<MMFinding *> *picked = [NSMutableArray new];
    NSMutableArray<MMInvestigateSubject *> *subjects = [NSMutableArray new];
    for (NSString *tier in @[@"opus", @"sonnet", @"haiku"])
        for (MMFinding *f in q.findings) {
            if (![dispatches[f.findingID][@"to"] isEqualToString:tier] || f.kept || (NSInteger)picked.count >= max) continue;
            if ([tier isEqual:@"opus"] && ![q.model isEqual:@"opus"]) continue;
            MMInvestigateSubject *x = [MMInvestigateSubject finding:f snapshot:nil];
            if (!x) continue;
            [picked addObject:f]; [subjects addObject:x];
        }
    if (!picked.count) return 0;
    NSMutableDictionary<NSString *, NSString *> *evidence = [NSMutableDictionary new];
    __block NSInteger looked = 0;
    NSMutableArray *calls = [r.calls mutableCopy] ?: [NSMutableArray new];
    dispatch_semaphore_t gate = dispatch_semaphore_create(3);
    GrowNumberTables();
    dispatch_apply(picked.count, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) {
        // Like batches, check the budget once a slot is available. Three calls
        // can temporarily reserve every remaining token until their receipts arrive.
        dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
        if (!CanCall(q)) { dispatch_semaphore_signal(gate); return; }
        MMFinding *f = picked[i];
        NSString *tier = dispatches[f.findingID][@"to"];
        BOOL gather = [tier isEqualToString:@"haiku"];
        MMInvestigateSubject *subject = subjects[i];
        MMVerdict *first = nil;
        @synchronized (r) { first = v[f.findingID]; }
        NSString *question = [NSString stringWithFormat:@"%@\n\nThe facts MinMacs has: %@\nThe review's first verdict: %@, %.0f%%: %@",
                              dispatches[f.findingID][@"question"] ?: @"", FactsText(f, q), first.word ?: words.unsure,
                              first.confidence * 100, first.reason ?: @""];
        NSDictionary *so = nil; NSString *err = nil;
        MMInvestigation *run = [MMInvestigations.shared dispatch:subject request:q tier:tier question:question
                                                         system:gather ? kEvidenceSystem : [(q.system ?: @"") stringByAppendingString:kConcludeNote]
                                                         schema:gather ? EvidenceSchema() : ConcludeSchema(words) json:&so error:&err];
        dispatch_semaphore_signal(gate);
        if (!run) return;
        @synchronized (r) {
            if (run.usage) [calls addObject:run.usage];
            if (!run.answer || !Dict(so)) return;
            if (gather) { if (Str(so[@"evidence"]).length) evidence[f.findingID] = so[@"evidence"]; return; }
            MMVerdict *w = [MMVerdict new];
            w.confidence = Confidence(so[@"confidence"]);
            w.kind = [words kindFor:so[@"verdict"]];
            if (w.confidence < MMMinConfidence) w.kind = MMVerdictUnsure;
            w.word = [words wordFor:w.kind];
            w.about = first.about; w.reason = Str(so[@"reason"]); w.keepEvidence = w.kind == MMVerdictKeep ? Str(so[@"evidence"]) ?: @"" : @"";
            w.evidence = Str(so[@"evidence"]); w.investigatedBy = run.model ?: tier;
            w.findingID = f.findingID; w.fingerprint = f.fingerprint; w.decidedBy = @"model";
            w.instanceKey = f.instanceKey; w.context = contexts[f.findingID]; w.madeAt = now;
            v[f.findingID] = w; looked++;
        }
    });
    r.calls = calls;
    if (!evidence.count) return looked;
    // Haiku found; the review's model concludes, in one call per batch, with its first verdict and the evidence.
    NSMutableArray<MMFinding *> *again = [NSMutableArray new];
    for (MMFinding *f in picked) if (evidence[f.findingID]) [again addObject:f];
    NSDictionary<NSString *, MMVerdict *> *firsts = [v copy];
    NSMutableDictionary<NSString *, id> *results = [NSMutableDictionary new];
    NSDictionary *schema = ReviewSchemaWith(q, NO);
    NSMutableArray *errors = [NSMutableArray new];
    [self batches:again request:q review:r system:[WithNote(q.system) stringByAppendingString:kEvidenceNote]
           schema:schema ttl:@"1h"
            input:^NSDictionary *(NSArray<MMFinding *> *batch) {
                return BatchInput(batch, q, ^NSDictionary *(MMFinding *f) {
                    MMVerdict *w = firsts[f.findingID];
                    return @{@"first": @{@"verdict": w.word ?: words.unsure, @"confidence": @(w.confidence), @"reason": w.reason ?: @""},
                             @"evidence": evidence[f.findingID] ?: @""};
                });
            }
            parse:^(NSDictionary *so, NSArray<MMFinding *> *batch) {
                CollectVerdictRows(results, so, batch, schema);
            } errors:errors batchesOut:nil];
    for (MMFinding *f in again) {
        NSString *findingID = f.findingID;
        id result = results[findingID];
        if (!result || v[findingID] != firsts[findingID]) continue;
        MMVerdict *w = VerdictFromReviewRow(result, f, words, contexts[findingID], now);
        w.evidence = evidence[findingID]; w.investigatedBy = @"haiku";
        v[findingID] = w;
        if (Dict(result)) looked++;
    }
    return looked;
}

#pragma mark P44, the judge

- (void)judge:(NSArray<MMFinding *> *)findings request:(MMReviewRequest *)q into:(MMReview *)r {
    if (!findings.count) return;
    MMVerdictWords *words = WordsFor(q);
    NSDictionary<NSString *, MMVerdict *> *first = [r.verdicts copy] ?: @{};
    NSMutableArray *errors = [NSMutableArray new];
    NSMutableDictionary<NSString *, id> *results = [NSMutableDictionary new];
    NSDictionary *schema = JudgeSchema(words);
    [self batches:findings request:q review:r system:WithNote(JudgeSystem(q)) schema:schema ttl:@"1h"
        input:^NSDictionary *(NSArray<MMFinding *> *batch) {
            return BatchInput(batch, q, ^NSDictionary *(MMFinding *f) {
                MMVerdict *w = first[f.findingID];
                return w ? @{@"first": @{@"verdict": w.word ?: words.unsure, @"confidence": @(w.confidence), @"reason": w.reason ?: @"",
                                         @"keep_evidence": w.keepEvidence ?: @""}} : nil;
            });
        }
        parse:^(NSDictionary *so, NSArray<MMFinding *> *batch) {
            CollectReviewRows(results, so, batch, schema, @[@"decision"], @"the model returned conflicting decisions");
        } errors:errors batchesOut:nil];
    // Every finding without a valid judge answer stays. The next review asks again.
    NSMutableDictionary<NSString *, MMVerdict *> *v = [first mutableCopy];
    NSInteger answered = 0;
    NSString *rowFailure = nil;
    for (MMFinding *f in findings) {
        MMVerdict *old = first[f.findingID], *w = [MMVerdict new];
        if (v[f.findingID] != old) continue;
        id result = results[f.findingID];
        NSDictionary *row = Dict(result);
        if (row) {
            BOOL keep = [row[@"decision"] isEqualToString:words.keep];
            w.kind = keep ? MMVerdictKeep : MMVerdictGo;
            w.confidence = Confidence(row[@"confidence"]);
            w.keepEvidence = keep ? row[@"evidence"] : @"";
            w.reason = row[@"reason"];
            w.judged = YES; w.decidedBy = @"judge";
            w.madeAt = (self.clock ? self.clock() : nil) ?: NSDate.date;
            answered++;
        } else {
            NSString *failure = Str(result);
            if (failure && !rowFailure) rowFailure = failure;
            w.kind = MMVerdictKeep; w.confidence = old.confidence;
            w.reason = [NSString stringWithFormat:@"The judge failed, so it stays: %@", failure ?: errors.firstObject ?: @"no answer"];
            w.keepEvidence = @""; w.decidedBy = @"judge-failed";
        }
        w.word = [words wordFor:w.kind]; w.about = old.about;
        w.findingID = f.findingID; w.fingerprint = f.fingerprint; w.instanceKey = f.instanceKey; w.context = old.context;
        v[f.findingID] = w;
    }
    if ((NSUInteger)answered < findings.count)
        r.judgeError = rowFailure ?: errors.firstObject ?: @"the model did not answer";
    r.verdicts = v;
    [self count:@"judge" expert:q.expert by:answered];
}

#pragma mark P45, the summary

- (NSString *)summarize:(MMReview *)r counts:(NSDictionary<NSString *, NSNumber *> *)counts request:(MMReviewRequest *)q {
    if (!CanCall(q)) return [self summaryText:counts words:r.summaryWords];
    NSMutableArray *lines = [NSMutableArray new];
    for (MMFinding *f in q.findings) {
        MMVerdict *w = r.verdicts[f.findingID];
        [lines addObject:@{@"id": f.findingID, @"title": f.title ?: @"", @"verdict": w.word ?: @"none", @"about": w.about ?: @""}];
    }
    MMAnswer *a = [MMModel ask:q.model system:SummarySystem(q) schema:SummarySchema() input:@{@"lines": lines} effort:@"low" ttl:@"1h" request:q];
    if (a.usage) r.calls = [r.calls ?: @[] arrayByAddingObject:a.usage];
    NSString *words = Str(a.json[@"summary"]);
    if (words.length) r.summaryWords = words;
    NSMutableDictionary *all = [counts mutableCopy];
    if (!all.count) for (MMVerdict *x in r.verdicts.allValues) all[x.word ?: @"none"] = @([all[x.word ?: @"none"] integerValue] + 1);
    return [self summaryText:all words:words];
}

#pragma mark Investigate

/// The older entry, kept for its callers: one workstream through MMInvestigations, which MMInvestigate.h describes.
- (NSString *)investigate:(MMWorkstream *)workstream question:(NSString *)question usage:(MMUsage **)usage error:(NSString **)error {
    MMInvestigateSubject *subject = [MMInvestigateSubject workstream:workstream];
    if (!subject) { if (error) *error = @"the workstream has no folder to look in"; return nil; }
    MMInvestigation *r = [MMInvestigations.shared run:subject question:question error:error];
    if (usage) *usage = r.usage;
    return r.answer;
}

@end
