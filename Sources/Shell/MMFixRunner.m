// Fix Everything's runner, MMFixRunner.h.
#import <stdatomic.h>
#import "Shell/MMFixRunner.h"
#import "Shell/MMWindowFeed.h"
#import "UI/MMFormat.h"
#import "UI/MMHUDState.h"
#include <CommonCrypto/CommonDigest.h>
#include <string.h>
#include <unistd.h>

@implementation MMFixResult
@end

NSString *MMFixStepText(NSString *kind, NSString *name) {
    if ([kind isEqualToString:@"wrapup"]) return [@"Wrapping up " stringByAppendingString:name];
    if ([kind isEqualToString:@"stop"]) return [@"Stopping " stringByAppendingString:name];
    if ([kind isEqualToString:@"quit"]) return [@"Quitting " stringByAppendingString:name];
    if ([kind isEqualToString:@"remove"]) return [@"Removing " stringByAppendingString:name];
    // Everything MinMacs removes keeps a way back, MMRemoval.h.
    if ([kind isEqualToString:@"trash"]) return [NSString stringWithFormat:@"Moving %@ to the Trash", name];
    return [@"Fixing " stringByAppendingString:name];
}

NSString *MMFixStepAction(NSString *kind) {
    // The same words as MMFixStepText with no name: "Stopping", "Wrapping up", "Moving to the Trash".
    NSString *words = [MMFixStepText(kind, @"") stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    return [words stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

@implementation MMFixRunner {
    MMPerformance *_p;
    atomic_bool _stop, _running;
    NSMutableArray<MMFixResult *> *_results;
    NSInteger _done, _total;
    uint64_t _memoryBack, _diskBack, _memoryPlanned, _diskPlanned;
    NSInteger _unmeasuredLeft;                  // fixes with a part not measured yet that have not landed
    BOOL _recovered;
    NSMutableArray<MMUndoRecord *> *_removed;   // each finished record of the run, a Wrap Up as its parts
    NSMutableArray<NSDictionary *> *_notReached; // what a stop left, as the run row's skips
}

- (instancetype)initWithPerformance:(MMPerformance *)p {
    if ((self = [super init])) { _p = p; _results = [NSMutableArray new]; _removed = [NSMutableArray new]; _notReached = [NSMutableArray new]; }
    return self;
}

- (BOOL)running { return atomic_load(&_running); }
- (void)stop { atomic_store(&_stop, true); }
- (NSArray<MMFixResult *> *)results { @synchronized (self) { return [_results copy]; } }

- (void)start {
    if (atomic_exchange(&_running, true)) return;
    dispatch_async(MMQueue(@"core", @"fix-everything", QOS_CLASS_USER_INITIATED), ^{ (void)[self runClaimed]; });
}

- (MMWindowRun *)progress:(NSString *)step { return [self progress:step action:nil]; }

/// A step with its words apart from the name they act on, for a button too small for a long name.
- (MMWindowRun *)progress:(NSString *)step action:(NSString *)action {
    MMWindowRun *r = [MMWindowRun new];
    r.running = YES; r.step = step; r.stepAction = action; r.done = _done; r.total = _total;
    r.memoryBack = _memoryBack; r.diskBack = _diskBack; r.memoryPlanned = _memoryPlanned; r.diskPlanned = _diskPlanned;
    r.diskPlannedPartial = _unmeasuredLeft > 0;
    return r;
}

- (void)tell:(MMWindowRun *)r { void (^b)(MMWindowRun *) = self.onProgress; if (b) b(r); }

- (MMFixResult *)note:(MMPerformanceFix *)fix name:(NSString *)name record:(MMUndoRecord *)rec error:(NSString *)err {
    MMFixResult *x = [MMFixResult new];
    x.fix = fix.key; x.kind = fix.kind; x.name = name; x.rid = rec.rid;
    if (rec && rec.state == MMUndoDone) x.outcome = @"done";
    else if (rec) { x.outcome = @"failed"; x.why = err ?: rec.error; }
    // MMRunAction says "kept: ..." when MustKeep holds it on fresh facts, and anything else when it could not start.
    else { x.outcome = [err hasPrefix:@"kept: "] ? @"kept" : @"blocked"; x.why = err; }
    @synchronized (self) { [_results addObject:x]; }
    return x;
}

/// Where a finished record's removed things went, from its payload: deleted, the Trash, a recovery folder, or none.
/// The records are kept for the end note, which MMRemovalWhereWords counts from them.
- (void)readWhere:(MMUndoRecord *)rec {
    if (!rec) return;
    NSMutableArray<MMUndoRecord *> *all = [NSMutableArray arrayWithObject:rec];
    id parts = rec.payload[@"done"];
    if ([parts isKindOfClass:NSArray.class])
        for (id rid in parts) { MMUndoRecord *part = [rid isKindOfClass:NSString.class] ? [MMUndo.shared record:rid] : nil; if (part) [all addObject:part]; }
    for (MMUndoRecord *r in all) {
        [_removed addObject:r];
        id rec2 = r.payload[@"recovery"];
        if ([rec2 isKindOfClass:NSDictionary.class] && [rec2[@"saved"] isKindOfClass:NSArray.class] && [rec2[@"saved"] count]) _recovered = YES;
    }
}

/// The memory one finished record gave back: the footprint Act read on fresh facts right before the action ran, as
/// the gains log holds it. A record that failed, was kept or never started has no row there, and gives 0.
- (uint64_t)memoryOf:(MMUndoRecord *)rec {
    if (!rec || rec.state != MMUndoDone || !rec.rid.length) return 0;
    return [MMGains.shared gain:rec.rid].memoryBytes;
}

- (MMWindowRun *)run {
    if (NSThread.isMainThread || atomic_exchange(&_running, true)) {
        MMWindowRun *end = [MMWindowRun new];
        end.endTitle = MMWindowEndTitle(0, 0); end.endNote = @"Nothing ran.";
        return end;
    }
    return [self runClaimed];
}

- (MMWindowRun *)runClaimed {
    self.endedAt = nil;
    @synchronized (self) { [_results removeAllObjects]; }
    [_removed removeAllObjects];
    [_notReached removeAllObjects];
    _done = 0; _memoryBack = 0; _diskBack = 0; _diskPlanned = 0;
    _unmeasuredLeft = 0; _recovered = NO;
    NSMutableArray<MMPerformanceFix *> *fixes = [NSMutableArray new];
    NSInteger needYou = 0;
    for (MMPerformanceFix *f in _p.fixes) {
        if (f.needsYou) { needYou++; continue; }
        [fixes addObject:f];
        _diskPlanned += f.diskBack;
        // A fix with a part not measured yet adds only its measured parts, so until it landed the sum is no total.
        if (f.diskPartial) _unmeasuredLeft++;
    }
    // Memory planned counts each process once: a server's stop and its app's quit would end that server once.
    _memoryPlanned = _p.memoryBackOnce;
    _total = (NSInteger)fixes.count;
    BOOL treesMoved = NO;
    NSInteger notRun = 0, notReached = 0;
    // Before acting, what the acts need. A move to the Trash needs MinMacs's own list of what it sends there, issue
    // #74, so when that list cannot be written no item is tried: each would fail the same way, and one notice says why.
    NSString *noTrash = nil;
    for (MMPerformanceFix *f in fixes) if ([f.kind isEqualToString:@"trash"] && !f.wrapUp) { noTrash = MMRemovalTrashListCannot(); break; }
    NSMutableArray<NSString *> *unmoved = [NSMutableArray new];
    for (MMPerformanceFix *f in fixes) {
        if (atomic_load(&_stop)) { notRun++; [self notReached:f from:0]; continue; }
        if (noTrash && [f.kind isEqualToString:@"trash"] && !f.wrapUp) {
            for (id<MMAction> a in f.actions) { [self note:f name:MMWindowNameOf(a.finding) record:nil error:noTrash]; [unmoved addObject:a.finding.path ?: @""]; }
            continue;
        }
        BOOL landed = NO, sizeUnknown = NO;   // sizeUnknown: a thing not measured was kept or failed, so its size is still not known
        uint64_t diskWas = _diskBack;
        if (f.wrapUp) {
            NSString *name = f.wrapUp.subject.worktree.branch.length ? f.wrapUp.subject.worktree.branch : f.wrapUp.subject.path.lastPathComponent;
            [self tell:[self progress:MMFixStepText(f.kind, name ?: @"") action:MMFixStepAction(f.kind)]];
            NSString *err = nil;
            MMUndoRecord *rec = MMRunWrapUp(f.wrapUp, @"manual", &err);
            MMFixResult *x = [self note:f name:name ?: @"" record:rec error:err];
            if (rec) { _diskBack += (uint64_t)MAX(rec.freedBytes, 0); treesMoved = YES; [self readWhere:rec]; }
            // A Wrap Up that ended at a failed part still stopped the parts before it, and those count.
            id parts = rec.payload[@"done"];
            if ([parts isKindOfClass:NSArray.class]) for (id rid in parts) if ([rid isKindOfClass:NSString.class]) _memoryBack += [self memoryOf:[MMUndo.shared record:rid]];
            if ([x.outcome isEqualToString:@"done"]) landed = YES;
        } else {
            NSInteger reached = 0;
            for (id<MMAction> a in f.actions) {
                if (atomic_load(&_stop)) break;
                reached++;
                NSString *name = MMWindowNameOf(a.finding);
                [self tell:[self progress:MMFixStepText(f.kind, name) action:MMFixStepAction(f.kind)]];
                NSString *err = nil;
                MMUndoRecord *rec = MMRunAction(a, f.policy, nil, @"manual", @"Fix Everything", &err);
                MMFixResult *x = [self note:f name:name record:rec error:err];
                if (rec) { _diskBack += (uint64_t)MAX(rec.freedBytes, 0); [self readWhere:rec]; }
                if (![x.outcome isEqualToString:@"done"]) { if (a.finding.unmeasured) sizeUnknown = YES; continue; }
                landed = YES;
                _memoryBack += [self memoryOf:rec];
                if ([f.kind isEqualToString:@"remove"]) treesMoved = YES;
            }
            // Stopped inside the fix: it is not done. What it did stays in the results, and the rest is counted as not reached.
            NSInteger left = (NSInteger)f.actions.count - reached;
            if (left > 0) {
                [self notReached:f from:reached];
                landed = NO;
                if (reached) notReached += left; else notRun++;
            }
        }
        if (landed) _done++;
        // It landed, so what it gave back is counted now: the removal's own count is its size, and the plan holds
        // that in place of the part nobody had measured. One that did not land leaves the plan no total, and so does
        // one of several things that kept the one not measured while another went.
        if (landed && f.diskPartial && !sizeUnknown) {
            uint64_t got = _diskBack - diskWas;
            if (got > f.diskBack) _diskPlanned += got - f.diskBack;
            _unmeasuredLeft--;
        }
    }
    if (unmoved.count) MMNoticeTrashUnwritten(@"core", unmoved, @"Fix Everything");
    self.endedAt = NSDate.date;
    // What the menus do after a removal: the repo index reads the worktrees again, then the graph builds anew.
    if (treesMoved) [MMRepoIndex.shared refresh:nil];
    [MMGraph.shared rebuild:@"fix everything"];

    MMWindowRun *end = [self progress:nil];
    end.running = NO;
    end.endTitle = MMWindowEndTitle(_done, _total);
    end.endNote = [self endNote:needYou notRun:notRun notReached:notReached];
    [self logRun];
    // A stop asked for before the run began is kept, so it ends the run at once. It is spent here, at the end.
    atomic_store(&_stop, false);
    atomic_store(&_running, false);
    [self tell:end];
    return end;
}

/// The things of a fix from its index on, which a stop left. A Wrap Up is one thing.
- (void)notReached:(MMPerformanceFix *)f from:(NSInteger)index {
    if (f.wrapUp) {
        NSString *name = f.wrapUp.subject.worktree.branch.length ? f.wrapUp.subject.worktree.branch : f.wrapUp.subject.path.lastPathComponent;
        [_notReached addObject:MMLogRunSkip(name, @"the run was stopped before it", @"stopped")];
        return;
    }
    for (NSInteger i = index; i < (NSInteger)f.actions.count; i++)
        [_notReached addObject:MMLogRunSkip(MMWindowNameOf(f.actions[(NSUInteger)i].finding), @"the run was stopped before it", @"stopped")];
}

/// The run's row in the log, MMLogRun: what it planned, what it did, and each thing it skipped with why. The agents
/// that ask and the fixes that wait for their own press are skipped as the end note says.
- (void)logRun {
    NSMutableArray<NSDictionary *> *skipped = [NSMutableArray new];
    NSInteger planned = 0, done = 0;
    for (MMPerformanceGroup *g in _p.memoryGroups) for (MMPerformanceRow *r in g.rows)
        if (r.needsYou) [skipped addObject:MMLogRunSkip(r.name, @"it asks you", @"asks")];
    for (MMPerformanceFix *f in _p.fixes) {
        planned += f.wrapUp ? 1 : (NSInteger)f.actions.count;
        if (!f.needsYou) continue;
        for (id<MMAction> a in f.actions) [skipped addObject:MMLogRunSkip(MMWindowNameOf(a.finding), @"it waits for your own press", @"press")];
    }
    for (MMFixResult *x in self.results) {
        if ([x.outcome isEqualToString:@"done"]) { done++; continue; }
        NSString *why = x.why.length ? x.why : nil;
        if ([why hasPrefix:@"kept: "]) why = [why substringFromIndex:6];
        [skipped addObject:MMLogRunSkip(x.name, why, x.outcome)];
    }
    [skipped addObjectsFromArray:_notReached];
    MMLogRun(MMLogRunFixEverything, @"manual", planned, done, skipped, _memoryBack, _diskBack);
}

/// One or two short sentences: what was skipped and why, then where removed things went in this run, counted from the
/// records: "Deleted 3, moved 2 to the Trash." Every step left a record, and a deleted thing's record says so.
- (NSString *)endNote:(NSInteger)needYou notRun:(NSInteger)notRun notReached:(NSInteger)notReached {
    NSInteger kept = 0, stuck = 0;
    for (MMFixResult *x in self.results) {
        if ([x.outcome isEqualToString:@"kept"]) kept++;
        else if (![x.outcome isEqualToString:@"done"]) stuck++;
    }
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    // D9: a press still runs during a quiet hold, and the note says the hold is there, so nobody is surprised.
    NSString *quiet = MMQuietWhy();
    if (quiet) [out addObject:[NSString stringWithFormat:@"%@%@. MinMacs acts on nothing on its own until it ends; what you press still runs.",
                               [quiet substringToIndex:1].uppercaseString, [quiet substringFromIndex:1]]];
    NSString *skipped = MMWindowSkippedNote(_p.needsYou, needYou, kept, stuck, notReached, notRun);
    if (skipped) [out addObject:skipped];
    NSString *where = MMRemovalWhereWords(_removed);
    if (where) [out addObject:where];
    if (_recovered) [out addObject:@"Files git ignores were saved in a recovery folder."];
    return out.count ? [out componentsJoinedByString:@" "] : nil;
}

@end

static BOOL MMFixHex(id value, NSUInteger length) {
    return [value isKindOfClass:NSString.class] && [value length] == length &&
           strspn([value UTF8String], "0123456789abcdef") == length;
}

static BOOL MMFixNumber(id n) {
    return [n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n) == CFNumberGetTypeID() &&
           !CFNumberIsFloatType((__bridge CFNumberRef)n) && [n longLongValue] >= 0;
}

static NSString *MMFixDigest(NSString *prefix, id value) {
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:value
        options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:NULL];
    if (!bytes || bytes.length > 65536) return nil;
    NSMutableData *input = [[prefix dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
    [input appendData:bytes];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(input.bytes, (CC_LONG)input.length, hash);
    NSMutableString *hex = [NSMutableString string];
    for (unsigned i = 0; i < sizeof hash; i++) [hex appendFormat:@"%02x", hash[i]];
    return hex;
}

static BOOL MMFixPath(id path) {
    return [path isKindOfClass:NSString.class] && [path hasPrefix:@"/"] && [path length] > 1 &&
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound &&
        [path rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound;
}

static NSString *MMFixSize(NSNumber *bytes) {
    return [NSString stringWithFormat:@"%.3f GiB (%@ byte)", bytes.doubleValue / 1073741824., bytes];
}

static BOOL MMFixItem(NSDictionary *item) {
    return [item isKindOfClass:NSDictionary.class] && MMFixHex(item[@"id"], 32) &&
        MMFixHex(item[@"fingerprint"], 64) && MMFixPath(item[@"path"]) && MMFixNumber(item[@"bytes"]);
}

NSString *MMFixPreview(NSDictionary *plan, MMHUDState *state, NSString *mode, NSArray<NSString *> *ids, uint64_t now) {
    if (![plan isKindOfClass:NSDictionary.class] || plan[@"truncated"] || !state || ![plan[@"mode"] isEqual:mode] ||
        !MMFixNumber(plan[@"expiresAtMonoMs"]) || ![plan[@"pending"] isEqual:@[]] ||
        ![plan[@"rejected"] isEqual:@[]] || !MMFixHex(plan[@"planHash"], 64)) return nil;
    BOOL permanent = [mode isEqual:@"permanent"];
    if (permanent ? ids.count < 2 : (![mode isEqual:@"reversible"] || ids.count != 1)) return nil;
    uint64_t ms = [plan[@"expiresAtMonoMs"] unsignedLongLongValue], expiry = ms / 1000;
    if (ms % 1000 || expiry <= now || expiry - now >= 300) return nil;
    NSArray *preview = plan[@"preview"], *exclusions = plan[@"exclusions"];
    if (![preview isKindOfClass:NSArray.class] || preview.count != ids.count || ids.count > 64 ||
        ![exclusions isKindOfClass:NSArray.class]) return nil;
    NSString *excluded = MMFixDigest(@"", exclusions);
    if (!excluded) return nil;
    NSArray *ordered = [ids sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *targets = [NSMutableArray array], *lines = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    uint64_t total = 0;
    for (NSUInteger i = 0; i < preview.count; i++) {
        NSDictionary *item = preview[i];
        if (!MMFixItem(item) || item.count != 6 || ![ordered[i] isEqual:item[@"id"]] ||
            [seen containsObject:ordered[i]]) return nil;
        [seen addObject:ordered[i]];
        NSString *kind = item[@"class"];
        if (![kind isEqual:@"P1"] && ![kind isEqual:@"P2"] && (permanent || ![kind isEqual:@"R"])) return nil;
        NSArray *children = item[@"subtargets"];
        if (![children isKindOfClass:NSArray.class] || children.count > 1 ||
            (children.count && ![kind isEqual:@"P1"])) return nil;
        uint64_t size = [item[@"bytes"] unsignedLongLongValue];
        if (size > INT64_MAX - total) return nil;
        total += size;
        [lines addObject:[NSString stringWithFormat:@"%@ · %@\n%@", kind, MMFixSize(item[@"bytes"]), item[@"path"]]];
        for (NSDictionary *child in children) {
            if (!MMFixItem(child) || child.count != 4 || [seen containsObject:child[@"id"]] ||
                ![child[@"path"] hasPrefix:[item[@"path"] stringByAppendingString:@"/"]]) return nil;
            [seen addObject:child[@"id"]];
            [lines addObject:[NSString stringWithFormat:@"  Inkludert P2 · %@\n%@",
                              MMFixSize(child[@"bytes"]), child[@"path"]]];
        }
        NSString *hash = MMFixDigest(excluded, item);
        if (!hash) return nil;
        [targets addObject:@{@"id": ordered[i], @"fingerprint": hash}];
    }
    if (![targets isEqual:plan[@"targets"]] || ![plan[@"estimateMiB"] isEqual:@(total >> 20)]) return nil;
    NSDictionary *canonical = @{@"expiresAt": @(expiry), @"host": state.host, @"mode": mode, @"policyVersion": @1,
                                @"run": state.run, @"targets": targets, @"uid": @(getuid())};
    NSString *hash = MMFixDigest(@"", canonical);
    if (![hash isEqual:plan[@"planHash"]] || ![[hash substringToIndex:32] isEqual:plan[@"planId"]]) return nil;
    [lines insertObject:[NSString stringWithFormat:@"%@ · %lu mål · ca. %@\nPlan %@",
                         state.host, (unsigned long)ids.count, MMFixSize(@(total)), [hash substringToIndex:12]] atIndex:0];
    [lines addObject:exclusions.count ? @"Beholdes" : @"Ingen utelatelser"];
    for (NSDictionary *row in exclusions) {
        if (![row isKindOfClass:NSDictionary.class] || row.count != 4 || !MMFixHex(row[@"id"], 32) ||
            [seen containsObject:row[@"id"]] || ![row[@"reason"] isKindOfClass:NSString.class] ||
            (![row[@"path"] isEqual:@""] && !MMFixPath(row[@"path"])) ||
            (row[@"bytes"] != NSNull.null && !MMFixNumber(row[@"bytes"]))) return nil;
        [seen addObject:row[@"id"]];
        NSString *size = row[@"bytes"] == NSNull.null ? @"Ukjent størrelse" : MMFixSize(row[@"bytes"]);
        [lines addObject:[NSString stringWithFormat:@"%@ · %@\n%@", row[@"reason"], size,
                          [row[@"path"] length] ? row[@"path"] : row[@"id"]]];
    }
    return [lines componentsJoinedByString:@"\n\n"];
}

BOOL MMFixCanUndo(NSDictionary *receipt) {
    if (![receipt isKindOfClass:NSDictionary.class] || ![receipt[@"status"] isEqual:@"done"] ||
        receipt[@"canRestore"] != (__bridge id)kCFBooleanTrue) return NO;
    NSString *rid = receipt[@"rid"];
    if ([receipt[@"mode"] isEqual:@"reversible"]) return MMFixHex(rid, 32);
    // Imported roots have the actor's MMName grammar, not a generated v2 ID.
    if (![receipt[@"mode"] isEqual:@"migration"] || !MMFixHex(receipt[@"jobId"], 32) ||
        ![rid isKindOfClass:NSString.class] || !rid.length || rid.length > 64 ||
        [rid isEqual:@"."] || [rid isEqual:@".."]) return NO;
    static NSCharacterSet *invalid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        invalid = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"].invertedSet;
    });
    return [rid rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

NSString *MMFixReceipt(NSDictionary *receipt) {
    NSString *status = receipt[@"status"], *mode = receipt[@"mode"];
    if ([status isEqual:@"restored"] && [mode isEqual:@"undo"]) return @"Gjenopprettet";
    if (![status isEqual:@"done"]) return [NSString stringWithFormat:@"Resultat · %@ · %@",
                                            status ?: @"Uavklart", receipt[@"reason"] ?: @"Ukjent årsak"];
    BOOL reversible = MMFixCanUndo(receipt);
    if (!reversible && (![mode isEqual:@"permanent"] || ![receipt[@"outcome"] isEqual:@"deleted"]))
        return @"Uavklart kvittering";
    NSString *label = reversible ? @"Fullført · Kan angres" : @"Slettet";
    NSNumber *before = receipt[@"beforeBytes"], *after = receipt[@"afterBytes"];
    if (!MMFixNumber(before) || !MMFixNumber(after))
        return [label stringByAppendingString:@" · Måling utilgjengelig"];
    long long change = after.longLongValue - before.longLongValue;
    return [NSString stringWithFormat:@"%@\nEndring i ledig plass · %.3f GiB (%lld byte)\nFør · %@\nEtter · %@",
            label, change / 1073741824., change, MMFixSize(before), MMFixSize(after)];
}
