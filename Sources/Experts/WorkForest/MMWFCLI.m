// WorkForest's verbs: `minmacs trees <command>`, and WorkForest 0.1's commands through the workforest name.
// Ported from RunCLI in WorkForest 0.1's main.m. Every verb prints through MMArgs, and every change runs through
// MMRunAction or MMUndo. A command that changes things needs the app, unless it is given --dry-run.
#import "Experts/WorkForest/MMWorkForest.h"
#import "CLI/MMArgs.h"
#import "Core/Know/MMTreeDisk.h"
#import "Core/Senses/MMVolumes.h"
#import "Core/Act/MMWorktreeAct.h"
#import "UI/MMFormat.h"
#import "UI/Window/MMWindowModel.h"

static NSString *const kExpert = @"workforest";

static NSString *Real(NSString *path) {
    char buf[PATH_MAX];
    return path.length && realpath(path.fileSystemRepresentation, buf) ? @(buf) : path.stringByStandardizingPath;
}

/// A path from the person: ~ expanded, relative to the folder they ran the CLI in, symlinks resolved.
static NSString *Absolute(NSString *path, MMArgs *a) {
    if (!path.length) return nil;
    path = path.stringByExpandingTildeInPath;
    if (!path.isAbsolutePath) path = [a.cwd ?: NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:path];
    return Real(path);
}

static NSString *Pad(NSString *s, NSUInteger n) { return MMWFPad(s, n); }

/// The snapshot a verb reads. A snapshot built for this verb walks disk facts fresh; the app's own is used as it is.
static MMSnapshot *Snapshot(MMArgs *a) {
    if (!(a.inApp && MMGraph.shared.latest)) MMWFReadNow = YES;
    return a.snapshot;
}

static NSArray<MMFinding *> *Findings(MMSnapshot *s) { return [s findingsFor:kExpert]; }

static MMFinding *FindingAt(MMSnapshot *s, NSString *path) {
    MMFinding *best = nil;
    for (MMFinding *f in Findings(s))
        if (([path isEqualToString:f.path] || [path hasPrefix:[f.path stringByAppendingString:@"/"]]) && f.path.length > best.path.length) best = f;
    return best;
}

static NSInteger ModeArg(MMArgs *a) {
    NSString *m = [a option:@"--mode"];
    return m ? MMModeFrom(m.lowercaseString) : MMModeFor(kExpert);
}

/// DESIGN.md rule 15: a project is a worktree's repo. Its worktrees by last work, newest first, a tie to the bigger,
/// and the projects in the order of their most active worktree.
static NSArray<NSArray<MMFinding *> *> *ByProject(NSArray<MMFinding *> *shown) {
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary new];
    NSMutableArray<NSString *> *order = [NSMutableArray new];
    for (MMFinding *f in shown) {
        NSString *k = MMWFTreeOf(f).repo ?: @"";
        if (!groups[k]) { groups[k] = [NSMutableArray new]; [order addObject:k]; }
        [groups[k] addObject:f];
    }
    NSComparator byWork = ^NSComparisonResult(MMFinding *x, MMFinding *y) {
        MMWFTree *a = MMWFTreeOf(x), *b = MMWFTreeOf(y);
        NSTimeInterval ta = a.lastWork ? a.lastWork.timeIntervalSince1970 : 0, tb = b.lastWork ? b.lastWork.timeIntervalSince1970 : 0;
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        if (a.diskBytes != b.diskBytes) return a.diskBytes > b.diskBytes ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    };
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *k in order) [out addObject:[groups[k] sortedArrayWithOptions:NSSortStable usingComparator:byWork]];
    [out sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *x, NSArray *y) { return byWork(x.firstObject, y.firstObject); }];
    return out;
}

static NSArray *PlanJSON(NSArray<MMPlanEntry *> *plan) {
    NSMutableArray *o = [NSMutableArray new];
    for (MMPlanEntry *p in plan) {
        MMWFTree *t = MMWFTreeOf(p.finding);
        [o addObject:@{@"path": t.path ?: @"", @"branch": t.branch ?: NSNull.null, @"remove": @(p.act), @"why": p.why ?: @"",
                       @"diskBytes": t.sized ? @(t.diskBytes) : NSNull.null,
                       @"freedBytes": t.sized ? @(t.freedBytes) : NSNull.null, @"id": p.finding.findingID}];
    }
    return o;
}

/// Every linked worktree, or the one --path names. Nil when --path names no linked worktree, so a typo is not an empty list.
static NSArray<MMFinding *> *Scope(MMArgs *a, MMSnapshot *s) {
    NSArray *linked = MMWFReviewable(Findings(s));
    NSString *p = [a option:@"--path"];
    if (!p) return linked;
    MMFinding *f = FindingAt(s, Absolute(p, a));
    return f && [linked containsObject:f] ? @[f] : nil;
}

/// As remove does: a --path with no linked worktree there says so and exits 1.
static int NoTreeAt(MMArgs *a) {
    [a error:@"no linked worktree at %@", [a option:@"--path"]];
    return MMExitFailed;
}

static NSString *ModelOf(MMReview *r) {
    NSString *m = nil;
    for (MMUsage *u in r.calls) if (u.model.length) m = u.model;
    return m;
}

#pragma mark - Commands

static int List(MMArgs *a) {
    MMSnapshot *s = Snapshot(a);
    MMReview *r = [s reviewFor:kExpert];
    BOOL all = [a has:@"--all"];
    NSMutableArray *shown = [NSMutableArray new];
    for (MMFinding *f in Findings(s)) if (all || [MMWFReviewable(@[f]) count]) [shown addObject:f];
    NSInteger m = ModeArg(a);
    if (m < 0) { [a error:@"modes are idle, proactive and eager"]; return [a usageError]; }
    if (a.json) {
        NSMutableArray *o = [NSMutableArray new];
        for (MMFinding *f in shown) [o addObject:MMWFTreeJSON(f, s, r)];
        NSMutableArray *projects = [NSMutableArray new];
        for (NSArray<MMFinding *> *g in ByProject(shown)) {
            MMWFTree *top = MMWFTreeOf(g.firstObject);
            [projects addObject:@{@"name": top.repoName, @"repo": top.repo ?: NSNull.null, @"count": @(g.count),
                                  @"lastWork": top.lastWork ? @(top.lastWork.timeIntervalSince1970) : NSNull.null}];
        }
        [a printJSON:@{@"trees": o, @"projects": projects, @"mode": MMModeName((MMMode)m),
                       @"plan": PlanJSON(MMPlan(MMWFReviewable(Findings(s)), s.facts, r, (MMMode)m, MMWFModePolicy())),
                       @"candidates": [MMWFCandidates(Findings(s), s.facts, r) valueForKey:@"path"],
                       @"watchedLongEnough": @(MMWatchedLongEnough(kExpert)), @"inApp": @(a.inApp)}];
        return 0;
    }
    if (!shown.count) {
        NSArray<NSString *> *roots = MMRepoIndex.shared.roots;
        if (!roots.count) {
            // No root folder exists, so nothing is watched: say so, and name the file whose roots list takes one.
            [a print:@"No folder is watched for worktrees. Add one to the roots list in %@.",
                     [MMStateFile fileNamed:@"rules" expert:@"core"].path.stringByAbbreviatingWithTildeInPath];
            return 0;
        }
        [a print:@"No worktrees found under %@.", [[roots valueForKey:@"lastPathComponent"] componentsJoinedByString:@", "]];
        return 0;
    }
    [a print:@"  %@%@%@%@%@", Pad(@"worktree", 44), Pad(@"branch", 30), Pad(@"quiet", 7), Pad(@"frees", 9), @"state"];
    uint64_t freed = 0;
    BOOL anySized = NO, unsized = NO;
    NSMutableSet *repos = [NSMutableSet new];
    NSArray<NSArray<MMFinding *> *> *projects = ByProject(shown);
    for (NSArray<MMFinding *> *g in projects) {
        // With two or more projects, each has a header: its name, how many and what removing them frees, by the same
        // "or more" rule as the total below.
        if (projects.count > 1) {
            uint64_t pFreed = 0;
            BOOL pSized = NO, pUnsized = NO;
            for (MMFinding *f in g) { MMWFTree *t = MMWFTreeOf(f); pFreed += t.freedBytes; if (t.sized) pSized = YES; else pUnsized = YES; }
            if (g != projects.firstObject) [a print:@""];
            [a print:pSized ? @"%@ · %@, frees %@" : @"%@ · %@, what removing them frees is %@", MMWFTreeOf(g.firstObject).repoName,
                     MMPlural(g.count, @"worktree"), MMWindowBackText(MMBytes(pFreed), !pSized, pUnsized)];
        }
        for (MMFinding *f in g) {
            MMWFTree *t = MMWFTreeOf(f);
            freed += t.freedBytes;
            if (t.sized) anySized = YES; else unsized = YES;
            if (t.repo) [repos addObject:t.repo];
            NSString *cat = MMWFCategory(t, r.verdicts[f.findingID].word);
            NSString *mark = [cat isEqualToString:@"active"] ? @"●" : [cat isEqualToString:@"merged"] ? @"◆" : [cat isEqualToString:@"stale"] ? @"◇" : @"○";
            [a print:@"%@ %@%@%@%@%@", mark, Pad([NSString stringWithFormat:@"%@/%@", t.repoName, t.isMain ? @"" : t.name], 44), Pad(t.branch ?: @"detached", 30),
                     Pad(MMShortDuration(t.quiet), 7), Pad(t.sized ? MMBytes(t.freedBytes) : @"?", 9), MMWFStateWords(t)];
        }
    }
    [a print:@""];
    // A tree not measured yet adds 0, so the sum is then no total: the window's words, "or more" or "not measured yet".
    NSString *back = MMWindowBackText(MMBytes(freed), !anySized, unsized);
    [a print:anySized ? @"%@ in %@, %@ freed if all were removed." : @"%@ in %@, what removing all frees is %@.",
             MMPlural(shown.count, @"worktree"), MMPlural(repos.count, @"repo"), back];
    if (r) [a print:@"Last review %@ by %@%@.", MMAgo(r.at), ModelOf(r) ?: @"the model", r.error ? [@", failed: " stringByAppendingString:r.error] : @""];
    return 0;
}

static int Explain(MMArgs *a, NSString *arg) {
    if (!arg) return [a usageError];
    MMSnapshot *s = Snapshot(a);
    MMFinding *f = FindingAt(s, Absolute(arg, a));
    if (!f) { [a error:@"no worktree at %@", arg]; return MMExitFailed; }
    return MMWFExplain(a, f, s);
}

static int Review(MMArgs *a) {
    NSInteger m = ModeArg(a);
    if (m < 0) { [a error:@"modes are idle, proactive and eager"]; return [a usageError]; }
    MMSnapshot *s = Snapshot(a);
    NSArray *scope = Scope(a, s);
    if (!scope) return NoTreeAt(a);
    MMReviewRequest *q = MMWFReviewRequest(scope, s, @"manual", (MMMode)m, [a option:@"--model"]);
    if (!q) { [a print:@"No linked worktrees to review."]; return 0; }
    q.ignoreCache = [a has:@"--fresh"];
    if (a.dryRun) {
        NSMutableArray *facts = [NSMutableArray new];
        for (MMFinding *f in q.findings) [facts addObject:q.factsFor(f)];
        if (a.json) [a printJSON:@{@"would": @"review", @"model": q.model ?: @"auto", @"worktrees": facts}];
        else [a print:@"Would review %@ with %@.", MMPlural(q.findings.count, @"worktree"), q.model ?: @"auto"];
        return 0;
    }
    if (!a.json) [a error:@"Reviewing %@ with %@.", MMPlural(q.findings.count, @"worktree"), q.model ?: @"auto"];
    MMReview *r = [MMReviewBroker.shared run:q];
    if (a.json) {
        NSMutableArray *o = [NSMutableArray new];
        for (MMFinding *f in q.findings) [o addObject:MMWFTreeJSON(f, s, r)];
        [a printJSON:@{@"trees": o, @"model": ModelOf(r) ?: q.model ?: @"auto", @"note": r.note ?: NSNull.null, @"summary": r.summary ?: NSNull.null,
                       @"error": r.error ?: NSNull.null, @"judgeError": r.judgeError ?: NSNull.null, @"mode": MMModeName((MMMode)m)}];
        return r.error ? MMExitFailed : 0;
    }
    if (r.error) { [a error:@"The review failed: %@", r.error]; return MMExitFailed; }
    if (r.note) [a error:@"%@, so %@ answered.", r.note, ModelOf(r) ?: @"another model"];
    for (MMFinding *f in q.findings) {
        MMVerdict *v = r.verdicts[f.findingID];
        [a print:@"%@%@%3.0f%%%@  %@", Pad(f.title, 44), Pad(v.word ?: @"-", 7), v.confidence * 100, v.judged ? @" judged" : @"", v.reason ?: @"no verdict"];
    }
    if (r.summary.length) { [a print:@""]; [a print:@"%@", r.summary]; }
    return 0;
}

/// summary and auto: the mode's plan, and with auto and no --dry-run, the removals it decides.
static int Plan(MMArgs *a, BOOL act) {
    NSInteger m = ModeArg(a);
    if (m < 0) { [a error:@"modes are idle, proactive and eager"]; return [a usageError]; }
    MMMode mode = (MMMode)m;
    BOOL dry = !act || a.dryRun;
    if (!dry) {
        int needs = [a needsApp];
        if (needs) return needs;
        // A mode acts only when it is the mode set, as MMRunAction checks again right before it removes anything.
        if (mode != MMModeFor(kExpert)) {
            [a error:@"the mode is %@, so %@ does not act. Set it first with: %@ %@", MMModeName(MMModeFor(kExpert)), MMModeName(mode),
                     [a.program isEqualToString:@"workforest"] ? @"workforest mode" : @"minmacs mode workforest", MMModeName(mode)];
            return MMExitUsage;
        }
    }
    MMSnapshot *s = Snapshot(a);
    NSArray *scope = Scope(a, s);
    if (!scope) return NoTreeAt(a);
    MMReview *r = [s reviewFor:kExpert];
    // A dry run asks no model and logs no review: it says it would review first and plans on the last review.
    MMReviewRequest *wouldReview = nil;
    if (act && [a has:@"--review"]) {
        MMReviewRequest *q = MMWFReviewRequest(Findings(s), s, @"manual", mode, [a option:@"--model"]);
        if (q && dry) wouldReview = q;
        else if (q) {
            r = [MMReviewBroker.shared run:q];
            // As locohost auto: a failed review stops the round before any removal, and says so.
            if (r.error) { [a error:@"review failed: %@", r.error]; return MMExitFailed; }
        }
    }
    NSArray<MMPlanEntry *> *plan = MMPlan(scope, s.facts, r, mode, MMWFModePolicy());
    NSMutableArray *actions = [NSMutableArray new];
    int status = 0;
    if (!dry) for (MMPlanEntry *p in plan) {
        if (!p.act) continue;
        NSString *err = nil;
        MMUndoRecord *rec = MMRunAction(MMWFRemoveAction(p.finding), MMWFModePolicy(), r, MMModeName(mode), p.why, &err);
        BOOL done = rec && rec.state == MMUndoDone;
        MMWFTree *t = MMWFTreeOf(p.finding);
        [actions addObject:@{@"path": t.path ?: @"", @"branch": t.branch ?: @"", @"removed": @(done), @"id": rec.rid ?: NSNull.null,
                             @"error": err ?: rec.error ?: NSNull.null, @"why": p.why ?: @""}];
        if (!done) status = MMExitFailed;
    }
    if (a.json) {
        [a printJSON:@{@"mode": MMModeName(mode), @"summary": r.summary ?: NSNull.null, @"plan": PlanJSON(plan), @"actions": actions,
                       @"reviewAt": r.at ?: NSNull.null, @"dryRun": @(dry),
                       @"wouldReview": wouldReview ? @{@"worktrees": @(wouldReview.findings.count), @"model": wouldReview.model ?: @"auto"} : NSNull.null}];
        return status;
    }
    if (!act) { [a print:@"%@", r.summary.length ? r.summary : [NSString stringWithFormat:@"No summary yet. Run %@ review.", [a.program isEqualToString:@"workforest"] ? @"workforest" : @"minmacs trees"]]; [a print:@""]; }
    if (wouldReview) [a print:@"Would review %@ with %@ first. This plan uses the last review.", MMPlural(wouldReview.findings.count, @"worktree"), wouldReview.model ?: @"auto"];
    [a print:@"%@ mode%@:", MMWFModeLabel(MMModeName(mode)), act && dry ? @", dry run" : @""];
    for (MMPlanEntry *p in plan) {
        MMWFTree *t = MMWFTreeOf(p.finding);
        [a print:@"  %@%@%@%@", Pad(p.act ? @"remove" : @"keep", 7), Pad(p.finding.title, 44), Pad(t.sized ? MMBytes(t.freedBytes) : @"?", 9), p.why ?: @""];
    }
    if (!plan.count) [a print:@"  no linked worktrees"];
    for (NSDictionary *x in actions)
        [a print:@"%@ %@%@", [x[@"removed"] boolValue] ? @"removed" : @"kept", [x[@"path"] stringByAbbreviatingWithTildeInPath],
                 [x[@"removed"] boolValue] ? [NSString stringWithFormat:@", restore with: minmacs trees restore %@", x[@"id"]] : [NSString stringWithFormat:@": %@", x[@"error"]]];
    return status;
}

static int Remove(MMArgs *a, NSString *arg) {
    if (!arg) return [a usageError];
    MMSnapshot *s = Snapshot(a);
    NSString *path = Absolute(arg, a);
    MMFinding *f = FindingAt(s, path);
    if (!f || ![f.path isEqualToString:path]) { [a error:@"not removed: no linked worktree at %@", arg]; return MMExitFailed; }
    id<MMAction> action = MMWFRemoveAction(f);
    if (a.dryRun) {
        NSString *keep = MMMustKeep(f, s.facts, nil, MMWFManualPolicy());
        if (a.json) [a printJSON:@{@"path": path, @"would": [action dryRun], @"kept": keep ?: NSNull.null, @"dryRun": @YES}];
        else [a print:@"%@", keep ? [@"kept: " stringByAppendingString:keep] : [action dryRun]];
        return keep ? MMExitFailed : 0;
    }
    // D3: with nobody at the terminal the answer is the yes --yes gives, since a removed worktree keeps a way back.
    if (![a yesKeepingAWayBack]) { [a error:@"remove asks no questions on the command line. Add --yes to remove %@.", arg]; return MMExitUsage; }
    int needs = [a needsApp];
    if (needs) return needs;
    NSString *err = nil;
    MMUndoRecord *rec = MMRunAction(action, MMWFManualPolicy(), nil, @"cli", @"removed from the command line", &err);
    if (!rec || rec.state != MMUndoDone) { [a error:@"not removed: %@", err ?: rec.error ?: @"it failed"]; return MMExitFailed; }
    BOOL deleted = [rec.payload[@"branchDeleted"] boolValue];
    NSDictionary *removal = MMRecordDict(rec.payload, @"removal");
    BOOL forGood = [MMRecordString(removal, @"choice") isEqualToString:@"permanent"] && rec.deletedNow;
    if (a.json) [a printJSON:@{@"id": rec.rid, @"path": path, @"branchDeleted": @(deleted), @"saved": rec.payload[@"recovery"][@"saved"] ?: @[],
                               @"canRestore": @(rec.canRestore), @"deleted": @(rec.deletedNow), @"forGood": @(forGood),
                               @"why": MMRecordString(removal, @"why") ?: @"", @"recreate": MMRecordString(removal, @"recreate") ?: NSNull.null}];
    else if (forGood)
        // Proven merged right before it went: the code is on the remote's default branch, and the caches went with it.
        [a print:@"deleted %@ for good, id %@, %@: %@. minmacs trees restore %@ recreates it from that commit, or: %@",
                 path.stringByAbbreviatingWithTildeInPath, rec.rid, deleted ? @"merged branch deleted" : @"branch kept",
                 MMRecordString(removal, @"why") ?: @"", rec.rid, MMRecordString(removal, @"recreate") ?: @""];
    else {
        // There is no Delete choice: say where the worktree went and how it comes back, or the record's own error.
        NSString *dir = rec.payload[@"recovery"][@"dir"];
        NSString *back = rec.canRestore ? [NSString stringWithFormat:@". Git keeps its commits%@; minmacs trees restore %@ brings it back",
                                           dir.length ? [@", its ignored files are in " stringByAppendingString:dir.stringByAbbreviatingWithTildeInPath] : @"", rec.rid]
                                        : [NSString stringWithFormat:@". Restore is not offered: %@", rec.error.length ? rec.error : @"the record holds no way back"];
        [a print:@"removed %@, id %@, %@%@", path.stringByAbbreviatingWithTildeInPath, rec.rid, deleted ? @"merged branch deleted" : @"branch kept", back];
    }
    return 0;
}

static int Restore(MMArgs *a, NSString *arg) {
    if (!arg) return [a usageError];
    MMWFImportLegacy();
    NSString *rid = MMWFRecordFor(arg, a.cwd);
    if (!rid) {
        [a error:@"restore failed: no removed worktree with id or path %@. See what can be restored with: minmacs trees removed", arg];
        return MMExitFailed;
    }
    MMUndoRecord *rec = [MMUndo.shared record:rid];
    if (a.dryRun) {
        BOOL can = rec && rec.canRestore && rec.state == MMUndoDone;
        static NSString *const states[] = {@"pending", @"done", @"failed", @"restored"};
        NSString *state = rec && rec.state >= MMUndoPending && rec.state <= MMUndoRestored ? states[rec.state] : @"unknown";
        if (a.json) [a printJSON:@{@"rid": rid, @"subject": rec.subject ?: @"", @"canRestore": @(can), @"state": state, @"dryRun": @YES}];
        else if (can) [a print:@"would restore %@", rec.subject ?: rid];
        else [a print:@"would not restore %@: its record is %@%@", rec.subject ?: rid, state,
                      rec && !rec.canRestore && rec.state == MMUndoDone ? @" and keeps no way back" : @""];
        return can ? 0 : MMExitFailed;
    }
    int needs = [a needsApp];
    if (needs) return needs;
    NSString *problem = [MMUndo.shared restore:rid];
    if (problem) { [a error:@"restore failed: %@", problem]; return MMExitFailed; }
    if (a.json) [a printJSON:@{@"rid": rid, @"restored": @YES}]; else [a print:@"restored %@", rec.subject ?: rid];
    return 0;
}

static int Removed(MMArgs *a) {
    MMWFImportLegacy();
    NSArray *all = MMWFRemoved(50);
    if (a.json) { [a printJSON:all]; return 0; }
    if (!all.count) { [a print:@"Nothing removed."]; return 0; }
    for (NSDictionary *r in all) {
        NSString *by = r[@"by"];
        [a print:@"%@%@%@%@ by %@, %@", Pad(r[@"rid"], 13), Pad([r[@"path"] stringByAbbreviatingWithTildeInPath], 44),
                 Pad([r[@"branch"] isKindOfClass:NSString.class] ? r[@"branch"] : @"detached", 26),
                 MMAgo([NSDate dateWithTimeIntervalSince1970:[r[@"at"] doubleValue]]), by, r[@"state"]];
        NSArray *saved = r[@"saved"];
        if ([r[@"why"] length] || saved.count)
            [a print:@"             %@%@", r[@"why"], saved.count ? [NSString stringWithFormat:@". Saved %@", [saved componentsJoinedByString:@", "]] : @""];
    }
    return 0;
}

static int Keep(MMArgs *a, NSString *arg) {
    if (!arg) return [a usageError];
    NSString *path = Absolute(arg, a);
    BOOL off = [a has:@"--off"];
    NSInteger days = 7;
    NSString *d = [a option:@"--days"];
    if (d) {
        // integerValue reads 'x' as 0 and takes '-3', a keep that has already ended.
        NSScanner *sc = [NSScanner scannerWithString:d];
        NSInteger n = 0;
        if (![sc scanInteger:&n] || !sc.isAtEnd || n < 1) {
            [a error:@"--days takes a whole number from 1 up"];
            return [a usageError];
        }
        days = n;
    }
    // A keep is matched by a worktree's own path, so one on any other path holds nothing. --off still clears any path,
    // so a keep left by a worktree removed since can go.
    MMFinding *f = off ? nil : FindingAt(Snapshot(a), path);
    if (!off && (!f || ![f.path isEqualToString:path])) { [a error:@"not kept: no worktree at %@", arg]; return MMExitFailed; }
    if (a.dryRun) {
        if (a.json) [a printJSON:@{@"path": path, @"kept": @(!off), @"days": @(off ? 0 : days), @"dryRun": @YES}];
        else [a print:off ? @"would stop keeping %@" : @"would keep %@ for %@", path.stringByAbbreviatingWithTildeInPath, MMPlural(days, @"day")];
        return 0;
    }
    // A keep changes what the modes may remove, so it runs in the app, as remove and restore do.
    int needs = [a needsApp];
    if (needs) return needs;
    [MMKeep keep:path expert:kExpert until:off ? nil : [NSDate dateWithTimeIntervalSinceNow:days * 86400] by:@"cli" name:path.lastPathComponent];
    if (a.json) [a printJSON:@{@"path": path, @"kept": @(!off), @"days": @(off ? 0 : days)}];
    else [a print:off ? @"%@ is no longer kept" : @"%@ is kept for %@", path.stringByAbbreviatingWithTildeInPath, MMPlural(days, @"day")];
    return 0;
}

static int Protect(MMArgs *a, NSString *arg) {
    if (!arg) return [a usageError];
    NSString *path = Absolute(arg, a);
    BOOL off = [a has:@"--off"];
    if (a.dryRun) {
        if (a.json) [a printJSON:@{@"path": path, @"protected": @(!off), @"dryRun": @YES}];
        else [a print:off ? @"would stop protecting %@" : @"would protect %@", path.stringByAbbreviatingWithTildeInPath];
        return 0;
    }
    int needs = [a needsApp];
    if (needs) return needs;
    [MMWFRules() set:!off value:path inList:@"protect" key:nil];
    if (a.json) [a printJSON:@{@"path": path, @"protected": @(!off)}];
    else [a print:off ? @"%@ is no longer protected" : @"%@ is protected", path.stringByAbbreviatingWithTildeInPath];
    return 0;
}

static int Prune(MMArgs *a, NSString *arg) {
    if (!arg) return [a usageError];
    MMWorktree *w = [MMRepoIndex.shared worktreeAt:Absolute(arg, a)];
    if (!w.repo.length) { [a error:@"not in a git repo"]; return MMExitFailed; }
    if (a.dryRun) {
        if (a.json) [a printJSON:@{@"repo": w.repo, @"dryRun": @YES, @"ok": @YES, @"would": @"git worktree prune"}];
        else [a print:@"would run git worktree prune in %@", w.repo.stringByAbbreviatingWithTildeInPath];
        return 0;
    }
    int needs = [a needsApp];
    if (needs) return needs;
    NSString *out = nil;
    BOOL ok = MMWorktreePrune(w.repo, &out);
    if (a.json) [a printJSON:@{@"repo": w.repo, @"dryRun": @NO, @"ok": @(ok), @"output": out ?: @""}];
    else [a print:@"%@", out.length ? out : @"nothing to prune"];
    return ok ? 0 : MMExitFailed;
}

static int RulesCommand(MMArgs *a) {
    MMWFRules();   // makes the file with its defaults
    NSString *path = [MMExpertDir(kExpert) stringByAppendingPathComponent:@"rules.json"];
    NSArray *roots = MMRepoIndex.shared.roots ?: @[];
    // D3: a root on a removable or network volume, or in Documents and the like, is left alone without Full Disk Access.
    NSMutableDictionary<NSString *, NSString *> *alone = [NSMutableDictionary new];
    for (NSString *r in roots) { NSString *why = MMBackgroundReadWhyNot(r); if (why) alone[r] = why; }
    if (a.json) { [a printJSON:@{@"rules": path, @"roots": roots, @"leftAlone": alone}]; return 0; }
    [a print:@"%@", path];
    // With no root, name the file whose roots list takes one, as trees list does; that is core's rules, not this one.
    if (!roots.count)
        [a print:@"No folder is watched for worktrees. Add one to the roots list in %@.",
                 [MMStateFile fileNamed:@"rules" expert:@"core"].path.stringByAbbreviatingWithTildeInPath];
    for (NSString *r in roots)
        [a print:@"  %@ %@%@", alone[r] ? @"leaves alone" : @"scans", r.stringByAbbreviatingWithTildeInPath,
         alone[r] ? [NSString stringWithFormat:@", %@: it needs Full Disk Access", alone[r]]
                  : [NSFileManager.defaultManager fileExistsAtPath:r] ? @"" : @", missing"];
    return 0;
}

/// The merged worktrees a manual remove would take now: every work keep and Core's keeps pass, with no review asked.
/// Issue #88. `remove <path>` holds each one to the same keeps.
static NSArray<MMFinding *> *MergedAndFree(NSArray<MMFinding *> *scope, MMFacts *facts) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in scope)
        if (MMWFTreeOf(f).merged.length && !MMMustKeep(f, facts, nil, MMWFManualPolicy())) [out addObject:f];
    return out;
}

static int CleanUp(MMArgs *a) {
    MMSnapshot *s = Snapshot(a);
    MMReview *r = [s reviewFor:kExpert];
    BOOL merged = [a has:@"--merged"];
    NSArray<MMFinding *> *scope = Scope(a, s);
    if (!scope) return NoTreeAt(a);
    NSArray<MMFinding *> *c = merged ? MergedAndFree(scope, s.facts) : MMWFCandidates(scope, s.facts, r);
    if (a.json) {
        NSMutableArray *o = [NSMutableArray new];
        for (MMFinding *f in c)
            [o addObject:@{@"path": f.path ?: @"", @"title": f.title ?: @"",
                           @"why": (merged ? MMWFStateWords(MMWFTreeOf(f)) : r.verdicts[f.findingID].reason) ?: @""}];
        if (a.dryRun || !c.count) {
            [a printJSON:@{@"candidates": o, @"merged": @(merged), @"reviewed": @(r != nil), @"dryRun": @(a.dryRun)}];
            return 0;
        }
    } else {
        if (!merged && !r) {
            [a print:@"No review yet. Run %@ review.", [a.program isEqualToString:@"workforest"] ? @"workforest" : @"minmacs trees"];
            NSUInteger n = MergedAndFree(scope, s.facts).count;
            if (n) [a print:@"%@ merged and %@ every keep. clean-up --merged removes %@ with no review.", MMPlural(n, @"worktree"),
                            n == 1 ? @"passes" : @"pass", n == 1 ? @"it" : @"them"];
        }
        if (!c.count) { [a print:@"Nothing to clean up."]; return 0; }
        for (MMFinding *f in c) [a print:@"  %@%@", Pad(f.title, 44), merged ? MMWFStateWords(MMWFTreeOf(f)) : r.verdicts[f.findingID].reason ?: @""];
        if (a.dryRun) { [a print:@"Dry run. Nothing was changed."]; return 0; }
    }
    if (![a yesKeepingAWayBack]) { [a error:@"clean-up asks no questions on the command line. Add --yes to remove %@.", MMPlural(c.count, @"worktree")]; return MMExitUsage; }
    int needs = [a needsApp];
    if (needs) return needs;
    int status = 0;
    NSMutableArray *results = [NSMutableArray new];
    for (MMFinding *f in c) {
        NSString *err = nil;
        NSString *why = merged ? @"merged, removed by clean-up --merged" : r.verdicts[f.findingID].reason ?: @"Clean Up";
        MMUndoRecord *rec = MMRunAction(MMWFRemoveAction(f), MMWFManualPolicy(), nil, @"cli", why, &err);
        BOOL done = rec && rec.state == MMUndoDone;
        NSString *kept = done ? @"" : err ?: rec.error ?: @"it failed";
        // As trees auto and remove do, each removal names its record, so the way back is one command.
        BOOL forGood = done && rec.deletedNow && [MMRecordString(MMRecordDict(rec.payload, @"removal"), @"choice") isEqualToString:@"permanent"];
        if (a.json) [results addObject:@{@"path": f.path ?: @"", @"title": f.title ?: @"", @"removed": @(done), @"why": done ? why : kept,
                                         @"id": rec.rid ?: NSNull.null, @"forGood": @(forGood)}];
        else [a print:@"%@ %@%@%@", done ? @"removed" : @"kept", f.title,
                 !done ? [@": " stringByAppendingString:kept]
                       : rec.rid.length ? [NSString stringWithFormat:@", restore with: minmacs trees restore %@", rec.rid] : @"",
                 forGood ? @". It was deleted for good: merged into main" : @""];
        if (!done) status = MMExitFailed;
    }
    // A caller that asked for JSON gets one object: each worktree, whether it went, and why.
    if (a.json) [a printJSON:@{@"results": results, @"merged": @(merged), @"reviewed": @(r != nil), @"dryRun": @NO}];
    return status;
}

/// prs on|off: whether the window may ask the person's gh about a worktree's pull request, the pref
/// workforest.pullRequests, on by default. A pref, as unattended is, so it needs no app. PRIVACY.md says what it sends.
static int Prs(MMArgs *a) {
    NSString *w = [a word:1].lowercaseString;
    if (w && ![w isEqualToString:@"on"] && ![w isEqualToString:@"off"]) return [a usageError];
    if (w && !a.dryRun) MMSetSetting(MMPullsPrefKey, @([w isEqualToString:@"on"]), @"cli");
    BOOL on = w && a.dryRun ? [w isEqualToString:@"on"] : [MMPulls enabled];
    if (a.json) { [a printJSON:@{@"pullRequests": @(on), @"dryRun": @(a.dryRun)}]; return 0; }
    // A dry run sets nothing, so it says what would happen, not that it happened.
    if (w && a.dryRun) { [a print:@"Pull requests would turn %@. Dry run. Nothing was changed.", w]; return 0; }
    [a print:@"%@", on ? @"on: pointing at a worktree in the window asks GitHub about its pull request through your own gh login, which sends the repo and the branch name"
                       : @"off: MinMacs asks GitHub nothing about pull requests"];
    return 0;
}

/// delete-merged on|off: Delete merged worktrees permanently, the pref workforest.deleteMerged, on by default. A pref,
/// as prs is, so it needs no app. Every removal reads it again right before it runs.
static int DeleteMerged(MMArgs *a) {
    NSString *w = [a word:1].lowercaseString;
    if (w && ![w isEqualToString:@"on"] && ![w isEqualToString:@"off"]) return [a usageError];
    if (w && !a.dryRun) MMSetSetting(MMWorktreeDeleteMergedKey, @([w isEqualToString:@"on"]), @"cli");
    BOOL on = w && a.dryRun ? [w isEqualToString:@"on"] : MMWorktreeDeleteMergedOn();
    if (a.json) { [a printJSON:@{@"deleteMerged": @(on), @"dryRun": @(a.dryRun)}]; return 0; }
    if (w && a.dryRun) { [a print:@"Delete merged worktrees permanently would turn %@. Dry run. Nothing was changed.", w]; return 0; }
    [a print:@"%@", on ? @"on: the menu's Remove, after you confirm Delete for Good by name, deletes a worktree proven merged into main on its remote right before it goes, with nothing in it but node_modules or Python caches, with no recovery copy; the CLI and everything else keeps a way back"
                       : @"off: every removed worktree keeps a way back, its ignored files in a recovery folder"];
    return 0;
}

static int Trees(MMArgs *a) {
    NSString *cmd = [a word:0] ?: @"list";
    NSString *arg = [a word:1];
    // A trailing --path has no value, and one followed by a flag takes that flag. Scope would then take every worktree.
    NSString *path = [a option:@"--path"];
    if ([a has:@"--path"] && (!path.length || [path hasPrefix:@"--"])) {
        [a error:@"--path takes a worktree path"];
        return [a usageError];
    }
    if ([cmd isEqualToString:@"list"]) return List(a);
    if ([cmd isEqualToString:@"explain"]) return Explain(a, arg);
    if ([cmd isEqualToString:@"review"]) return Review(a);
    if ([cmd isEqualToString:@"plan"]) return Plan(a, NO);
    if ([cmd isEqualToString:@"auto"]) return Plan(a, YES);
    if ([cmd isEqualToString:@"clean-up"]) return CleanUp(a);
    if ([cmd isEqualToString:@"remove"]) return Remove(a, arg);
    if ([cmd isEqualToString:@"restore"]) return Restore(a, arg);
    if ([cmd isEqualToString:@"removed"]) return Removed(a);
    if ([cmd isEqualToString:@"keep"]) return Keep(a, arg);
    if ([cmd isEqualToString:@"protect"]) return Protect(a, arg);
    if ([cmd isEqualToString:@"prune"]) return Prune(a, arg);
    if ([cmd isEqualToString:@"rules"]) return RulesCommand(a);
    if ([cmd isEqualToString:@"prs"]) return Prs(a);
    if ([cmd isEqualToString:@"delete-merged"]) return DeleteMerged(a);
    if ([cmd isEqualToString:@"fetch"]) {
        [a error:@"MinMacs never fetches. Run git fetch --all --prune in the repo, and the next walk reads the new state."];
        return MMExitFailed;
    }
    // A path alone explains it, as `minmacs hosts 3000` explains one port.
    if ([cmd hasPrefix:@"/"] || [cmd hasPrefix:@"~"] || [cmd hasPrefix:@"."]) return Explain(a, cmd);
    return [a usageError];
}

static NSString *const kUsage =
    @"trees [list|explain <path>|review|plan|auto|clean-up|remove <path>|restore <id|path>|removed|keep <path>|protect <path>|prune <path>|rules|prs on|off|delete-merged on|off] "
    @"[--all] [--mode <mode>] [--model <model>] [--path <path>] [--days <n>] [--off] [--fresh] [--review] [--merged] [--yes] [--dry-run] [--json]"
    @"   every git worktree, whether it is merged, and what removing it frees";

NSArray<MMVerbSpec *> *MMWFVerbs(void) {
    static NSArray *verbs; static dispatch_once_t once;
    dispatch_once(&once, ^{
        verbs = @[[MMVerbSpec verb:@"trees" usage:kUsage mutates:NO run:^int(MMArgs *a) { return Trees(a); }],
                  [MMVerbSpec verb:@"worktrees" usage:[@"worktrees" stringByAppendingString:[kUsage substringFromIndex:5]] mutates:NO
                               run:^int(MMArgs *a) { return Trees(a); }]];
        // The forms that change a worktree or the rules run in the app. Each also says so itself through needsApp.
        for (MMVerbSpec *v in verbs) v.mutatingForms = @[@"auto", @"clean-up", @"remove", @"restore", @"keep", @"protect", @"prune"];
    });
    return verbs;
}
