// Noo-Noo on the shared core. Issues #28, #29 and #30.
// Findings come from MMFacts only: the clutter items Know's catalog found, the worktrees and their git facts, and the
// sessions. Finished projects come first: build output whose worktree is merged, lost its remote branch or is gone.
// Every action runs through MMRunAction with MMClutterAction, which checks fresh, writes the undo record first,
// and removes the item or runs the tool's own command. Every removed item keeps a way back,
// Core/Act/MMRemoval.h: the Trash, or a recovery copy for a tool's command.
// Ported from Noo-Noo 0.7: the dev, caches and leaks modules, the trend and cache velocity math, and its CLI verbs.
#import "Core/MMStabilization.h"
#import <AppKit/AppKit.h>
#import <os/log.h>
#import "Experts/NooNoo/MMNooNoo.h"
#import "CLI/MMArgs.h"
#import "CLI/MMCLI.h"
#import "UI/MMFormat.h"

static NSString *const kExpert = @"noonoo";
static NSString *const kKind = @"clutter";
static const NSTimeInterval kKeepFor = 7 * 86400;

static dispatch_queue_t ActQueue(void) { return MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED); }

#pragma mark - Words

static NSString *MergeWord(MMMergeKind k) {
    switch (k) {
        case MMMergedNone: return nil;
        case MMMergedSquash: case MMMergedPatch: return @"squash-merged";
        case MMMergedPR: return @"merged through a pull request";
        default: return @"merged";
    }
}

/// How finished an owner is, for the order "Finished projects first": merged, then remote branch deleted,
/// then gone, then an agent session that ended. 0 while it is active.
static NSInteger FinishedRank(NSString *state) {
    if (!state.length) return 0;
    // Made once: the sort of every item asked for it at each compare, an array a compare, issue #52.
    static NSArray *order; static dispatch_once_t once;
    dispatch_once(&once, ^{ order = @[@"agent session ended", @"gone", @"worktree gone", @"remote branch deleted", @"merged through a pull request", @"squash-merged", @"merged"]; });
    NSUInteger i = [order indexOfObject:state];
    return i == NSNotFound ? 1 : (NSInteger)i + 1;
}

static NSString *Tilde(NSString *p) { return p.stringByAbbreviatingWithTildeInPath; }

static BOOL Within(NSString *path, NSString *folder) {
    if (!path.length || !folder.length || ![path hasPrefix:folder]) return NO;   // no string made: a build asks this for
    return path.length == folder.length || [path characterAtIndex:folder.length] == '/';   // each item and session
}

static NSString *SectionName(MMNNSection s) { return @[@"finished", @"leftovers", @"caches", @"kept"][s]; }

#pragma mark - The expert

@interface MMNNPolicyObject : NSObject <MMExpertPolicy>
@end

@interface MMNNOwnerRule : NSObject <MMRule>
@end

/// Issue #52. One item's finding with everything findingsFrom: made it from, so a build whose digest moved makes again
/// only the items whose inputs moved. On the owner's Mac 665 scratch folders made 672 findings, 18 to 54 ms a build,
/// and the digest moved with every session read while an agent ran a process in a checkout.
@interface MMNNMade : NSObject
@property MMClutterItem *item;
@property MMClutterKind *kind;
@property MMWorktree *tree;
@property NSString *ownerState;
@property NSArray<NSString *> *keep;
@property NSDictionary *dryRun;
@property int64_t ago;
@property MMMode mode;
@property BOOL watched;
@property MMFinding *finding;
@end
@implementation MMNNMade @end

@implementation MMNooNooExpert {
    MMVerdictWords *_words;
    NSDictionary<NSString *, MMNNMade *> *_made;   // under @synchronized (self): the last findingsFrom:'s, by item key
    NSMapTable *_rows;                             // under @synchronized (self): the last view's rows, by the facts they read
    NSDictionary *_keeps;               // stableKey to until, read once per rebuild when the file changed
    NSDate *_keepsMtime;
    NSArray<MMUndoRecord *> *_undo;     // the restorable records, read at most once a minute on the graph queue
    NSDate *_undoRead, *_reviewRead;
    BOOL _hooked;
    NSDate *_actedOn;
    BOOL _toldNoTrash;      // a mode pass said once that the Trash list cannot be written; set again once it can
    double _growthMin;
}

+ (instancetype)shared {
    static MMNooNooExpert *e; static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [MMNooNooExpert new]; });
    return e;
}

- (instancetype)init {
    if ((self = [super init])) {
        _words = [MMVerdictWords keep:@"keep" go:@"clean" unsure:@"unsure"];
        _catalog = MMClutterCatalog.shared;
    }
    return self;
}

- (NSString *)expertID { return kExpert; }
- (NSString *)name { return @"Noo-Noo"; }
- (NSString *)symbol { return @"trash.square"; }
- (NSString *)legacyName { return @"noo-noo"; }
- (MMVerdictWords *)words { return _words; }
- (id<MMExpertPolicy>)policy { return MMNNPolicy(); }

#pragma mark Owners

/// The worktree that holds path, deepest first, from the facts, by its path as kept or its resolved one, issue #101.
static MMWorktree *TreeOf(NSString *path, MMFacts *facts) { return MMWorktreeHolding(facts.worktrees, path); }

/// YES when the checkout lies inside folder and is not folder itself, in either of its forms.
static BOOL Below(MMWorktree *w, NSString *folder) {
    return (Within(w.path, folder) && ![w.path isEqualToString:folder]) || (Within(w.realPath, folder) && ![w.realPath isEqualToString:folder]);
}

/// The checkouts in which a working agent session started above them runs a process now, each with that session.
/// Issue #91. It reads the process tree only of a session whose folder holds a checkout, so a session that works in
/// its own checkout costs nothing here. A process's folder comes from the kernel, resolved, and a session's as its
/// agent wrote it, so both are matched with the checkout's path as kept and its resolved one.
static NSDictionary<NSString *, MMSession *> *AgentRuns(MMFacts *facts) {
    NSMutableDictionary<NSString *, MMSession *> *out = [NSMutableDictionary new];
    MMSample *sample = facts.sample;
    if (!sample) return out;
    for (MMSession *s in facts.sessions) {
        if (!s.stillWorking || s.pid <= 0 || !s.cwd.length) continue;
        BOOL holds = NO;
        for (MMWorktree *w in facts.worktrees) if (Below(w, s.cwd)) { holds = YES; break; }
        if (!holds) continue;
        for (NSNumber *pid in [sample treeOf:s.pid limit:500]) {
            MMWorktree *w = TreeOf([sample cwdOf:pid.intValue], facts);
            if (w && Below(w, s.cwd) && !out[w.path]) out[w.path] = s;
        }
    }
    return out;
}

/// Why a working agent session keeps folder, or nil. A session keeps the folder it works in, and a folder below its
/// own while no checkout starts between the two. Issue #91: a session started in the folder that holds every repo
/// is in none of them, so it keeps a checkout only while one of its processes runs there, which runs says.
static NSString *AgentKeeps(NSString *folder, MMFacts *facts, NSDictionary<NSString *, MMSession *> *runs) {
    if (!folder.length) return nil;
    MMWorktree *tree = TreeOf(folder, facts);
    // Issue #101: the same folder through the checkout's other form, so a session named either way keeps it.
    NSString *other = tree ? MMWorktreeOtherForm(tree, folder) : folder;
    for (MMSession *s in facts.sessions) {
        if (!s.stillWorking) continue;
        if (Within(s.cwd, folder) || Within(s.cwd, other)) return [NSString stringWithFormat:@"an agent works in %@", folder.lastPathComponent];
        if ((Within(folder, s.cwd) || Within(other, s.cwd)) && (!tree || MMWorktreeFolderFor(tree, s.cwd)))
            return [NSString stringWithFormat:@"an agent works in %@, which holds it", s.cwd.lastPathComponent];
    }
    MMSession *s = tree ? runs[tree.path] : nil;
    if (s) return [NSString stringWithFormat:@"an agent started in %@ runs a process in %@", s.cwd.lastPathComponent, tree.path.lastPathComponent];
    return nil;
}

/// What the owner's state says about build output: merged, its remote branch deleted, gone, or its agent session ended.
static NSString *OwnerState(MMClutterItem *i, MMFacts *facts, MMWorktree **treeOut) {
    if (i.ownerGone) return @"gone";
    NSString *owner = i.ownerPath ?: i.path;
    MMWorktree *w = TreeOf(owner, facts);
    if (treeOut) *treeOut = w;
    if (!w) return nil;
    if (w.missing) return @"worktree gone";
    MMGitFacts *g = [facts gitFor:w];
    NSString *merged = g ? MergeWord(g.merged) : nil;
    if (merged && !w.isMain) return merged;
    if (g.upstreamGone && !w.isMain) return @"remote branch deleted";
    if (w.maker == MMMakerClaudeCode && w.makerSession.length) {
        BOOL live = NO;
        for (MMSession *s in facts.sessions) if ([s.sessionID isEqualToString:w.makerSession] && (s.pid > 0 || s.stillWorking)) live = YES;
        if (!live) return @"agent session ended";
    }
    return nil;
}

static MMNNSection SectionOf(MMClutterItem *i, NSString *ownerState) {
    if (i.state != MMClutterFree) return MMNNKept;
    if (i.kind.klass == MMClutterBuild && ownerState.length) return MMNNFinished;
    if (i.kind.klass == MMClutterLeak || i.ownerGone) return MMNNLeftovers;
    return MMNNCaches;
}

static NSString *RowName(MMClutterItem *i) {
    if (i.databaseName.length) return i.databaseName;
    if (i.kind.names.count) return i.path.lastPathComponent;
    if ([i.kind.signature isEqualToString:@"family"]) return [NSString stringWithFormat:@"%@ folders", i.path.lastPathComponent];
    return i.kind.title;
}

/// The words the window uses when it shows a row's items as one, DESIGN rule 16: the row's `collapse` object where it
/// has one, such as tmpdir-families' "Temp folders left by tools", else the row's title and what each item
/// is by how the row finds it. Each noun has both forms written out.
static NSDictionary *CollapseWords(MMClutterKind *k) {
    NSMutableDictionary *w = [NSMutableDictionary dictionaryWithObject:k.title forKey:@"title"];
    if ([k.signature isEqualToString:@"family"]) [w addEntriesFromDictionary:@{@"one": @"group", @"many": @"groups", @"innerOne": @"folder", @"innerMany": @"folders"}];
    else if (k.names.count) [w addEntriesFromDictionary:@{@"one": @"project", @"many": @"projects"}];
    else if ([k.owner isEqualToString:@"session"]) [w addEntriesFromDictionary:@{@"one": @"session", @"many": @"sessions"}];
    else [w addEntriesFromDictionary:@{@"one": @"folder", @"many": @"folders"}];
    NSDictionary *own = [k.json[@"collapse"] isKindOfClass:NSDictionary.class] ? k.json[@"collapse"] : @{};
    for (NSString *key in @[@"title", @"one", @"many", @"innerOne", @"innerMany"])
        if ([own[key] isKindOfClass:NSString.class] && [own[key] length]) w[key] = own[key];
    return w;
}

/// For a row whose paths end in a wildcard, the part the wildcard matched, so two items of one row read apart:
/// a session id cut to 8 characters, a project folder, a browser revision.
static NSString *WildPart(MMClutterItem *i) {
    if (i.kind.names.count || [i.kind.signature isEqualToString:@"family"]) return nil;
    BOOL wild = NO;
    NSString *last = i.path.lastPathComponent;
    for (NSString *p in i.kind.paths) {
        if ([p.lastPathComponent isEqualToString:last]) return nil;   // a literal path of the row, such as _cacache
        if ([p.lastPathComponent rangeOfString:@"*"].location != NSNotFound) wild = YES;
    }
    if (!wild) return nil;
    if (last.length == 36 && [[NSUUID alloc] initWithUUIDString:last]) return [@"session " stringByAppendingString:[last substringToIndex:8]];
    return last;
}

#pragma mark Findings

/// Timed keeps, read from the keeps file only when it changed.
- (NSDictionary *)keepsNow {
    NSString *path = [MMExpertDir(kExpert) stringByAppendingPathComponent:@"keeps.json"];
    NSDate *m = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
    @synchronized (self) {
        if (_keeps && ((!m && !_keepsMtime) || [m isEqualToDate:_keepsMtime])) return _keeps;
    }
    NSData *d = m ? [NSData dataWithContentsOfFile:path] : nil;
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSDictionary *k = [j isKindOfClass:NSDictionary.class] ? j : @{};
    @synchronized (self) { _keeps = k; _keepsMtime = m; }
    return k;
}

- (void)forgetUndo { @synchronized (self) { _undoRead = nil; } }

static BOOL CleanCanUndo(MMUndoRecord *r) {
    return (r.state == MMUndoDone || r.state == MMUndoPending) && r.canRestore;
}

/// The records Undo can take back, newest first. Read on the graph queue, at most once a minute.
- (NSArray<MMUndoRecord *> *)undoNow {
    @synchronized (self) { if (_undoRead && -_undoRead.timeIntervalSinceNow < 60) return _undo ?: @[]; }
    NSMutableArray *out = [NSMutableArray new];
    for (MMUndoRecord *r in [MMUndo.shared recent:kExpert limit:50]) if (CleanCanUndo(r)) [out addObject:r];
    @synchronized (self) { _undo = out; _undoRead = NSDate.date; }
    return out;
}

/// The broker saves each review to the log. The graph carries the newest one, so menus read it without a query.
- (void)syncReview {
    @synchronized (self) { if (_reviewRead && -_reviewRead.timeIntervalSinceNow < 60) return; _reviewRead = NSDate.date; }
    MMReview *r = [MMReview lastFor:kExpert];
    if (r) [MMGraph.shared saveReview:r forExpert:kExpert];
}

static BOOL InApp(void) { return NSBundle.mainBundle.bundleIdentifier.length > 0 && !getenv("MINMACS_HOME"); }

- (NSArray<MMFinding *> *)findingsFrom:(MMFacts *)facts {
    NSDictionary *keeps = [self keepsNow];
    double now = NSDate.date.timeIntervalSince1970;
    MMMode mode = MMModeFor(kExpert);
    BOOL watched = MMWatchedLongEnough(kExpert);
    @synchronized (self) { _growthMin = MMPrefDouble(@"noonoo.growthMinBytes", 1024.0 * 1024 * 1024); }
    (void)[self undoNow];
    NSMutableArray *rows = [NSMutableArray new];
    for (MMClutterItem *i in facts.clutter) {
        MMWorktree *tree = nil;
        NSString *ownerState = i.kind.klass == MMClutterBuild || i.ownerGone ? OwnerState(i, facts, &tree) : nil;
        if (!tree && i.ownerPath) tree = TreeOf(i.ownerPath, facts);
        [rows addObject:@[i, ownerState ?: @"", tree ?: NSNull.null, i.key]];   // the key made once, not per compare
    }
    // Finished projects first, the most finished first, then by what deleting frees.
    [rows sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        NSInteger ra = FinishedRank(a[1]), rb = FinishedRank(b[1]);
        if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
        MMClutterItem *x = a[0], *y = b[0];
        if (x.size.freedIfDeleted != y.size.freedIfDeleted) return x.size.freedIfDeleted > y.size.freedIfDeleted ? NSOrderedAscending : NSOrderedDescending;
        return [(NSString *)a[3] compare:b[3]];
    }];
    NSMutableArray *out = [NSMutableArray new];
    NSDictionary<NSString *, MMSession *> *runs = AgentRuns(facts);
    NSDictionary<NSString *, MMNNMade *> *was;
    @synchronized (self) { was = _made; }
    NSMutableDictionary<NSString *, MMNNMade *> *made = [NSMutableDictionary dictionaryWithCapacity:rows.count];
    for (NSArray *row in rows) {
        MMClutterItem *i = row[0];
        NSString *ownerState = [row[1] length] ? row[1] : nil;
        MMWorktree *tree = row[2] == NSNull.null ? nil : row[2];
        NSString *key = row[3];
        MMClutterKind *k = i.kind;
        MMNNSection section = SectionOf(i, ownerState);
        NSMutableArray *keep = [NSMutableArray new];
        if (i.state != MMClutterFree) [keep addObject:i.why ?: @"it is in use"];
        NSString *agent = AgentKeeps(i.ownerPath ?: tree.path, facts, runs);
        if (agent) [keep addObject:agent];
        double until = [keeps[key] doubleValue];
        if (until > now) [keep addObject:[NSString stringWithFormat:@"kept by you until %@", [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:until] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterNoStyle]]];
        if (keep.count && section != MMNNKept) section = MMNNKept;
        MMProposal *proposal = nil;
        if (!k.reportOnly) {
            proposal = k.klass == MMClutterTool
                ? [MMProposal verb:@"clean" title:[@"Clean with " stringByAppendingString:k.cleanupArgs.firstObject] reversibility:MMReversibleToolCommand]
                : [MMProposal verb:@"remove" title:@"Move to Trash" reversibility:MMReversibleTrash];
        }
        BOOL goes = proposal && !keep.count && watched && mode != MMModeIdle && k.klass != MMClutterTool && !MMClutterElevatedTemp(k.kindID) &&
                    (section == MMNNFinished || section == MMNNLeftovers || (mode == MMModeEager && k.klass == MMClutterCache));
        // The same item, row, owner, keeps, mode and last dry run, with the same words for its age: the same finding.
        NSDictionary *dry = k.cleanupArgs.count && !k.reportOnly ? MMClutterLastDryRun(k.kindID) : nil;
        int64_t ago = MMAgoStep(i.lastUsed);
        MMNNMade *m = was[key];
        if (m && m.item == i && m.kind == k && m.tree == tree && m.mode == mode && m.watched == watched && m.ago == ago &&
            (m.ownerState == ownerState || [m.ownerState isEqualToString:ownerState]) && [m.keep isEqualToArray:keep] &&
            (m.dryRun == dry || [m.dryRun isEqualToDictionary:dry])) {
            made[key] = m;
            [out addObject:m.finding];
            continue;
        }
        MMClutterTrend t = i.trend;
        NSMutableDictionary *fx = [@{@"kindID": k.kindID, @"kindTitle": k.title, @"class": MMClutterClassName(k.klass), @"path": i.path,
                                     @"members": @(i.members.count), @"state": i.state == MMClutterFree ? @"free" : i.state == MMClutterLive ? @"live" : @"kept",
                                     @"section": SectionName(section), @"allocated": @(i.size.allocated), @"freed": @(i.size.freedIfDeleted),
                                     @"name": RowName(i), @"goes": @(goes), @"reportOnly": @(k.reportOnly), @"folder": @(k.names.count > 0),
                                     @"trend": @{@"ok": @(t.ok), @"bytesPerDay": @(t.bytesPerDay), @"windowDays": @(t.windowDays),
                                                 @"firstBytes": @(t.firstBytes), @"lastBytes": @(t.lastBytes), @"weekRatio": @(t.weekRatio)}} mutableCopy];
        if (i.why) fx[@"why"] = i.why;
        if (i.size.permissionDenied) {
            fx[@"permissionDenied"] = @YES;
            fx[@"sized"] = @NO;
        }
        fx[@"collapse"] = CollapseWords(k);
        // A family is judged member by member: how many of its members go, the rest stay. Core/Know/MMClutter.h.
        if ([k.signature isEqualToString:@"family"]) fx[@"leftovers"] = @(i.leftovers.count);
        if (keep.count) fx[@"keep"] = keep.firstObject;
        if (ownerState) fx[@"ownerState"] = ownerState;
        if (i.ownerPath) fx[@"ownerPath"] = i.ownerPath;
        NSString *ownerName = i.ownerPath.lastPathComponent ?: tree.path.lastPathComponent;
        if (!ownerName.length && !i.databaseName) ownerName = WildPart(i);
        if (ownerName.length) fx[@"owner"] = ownerName;
        NSString *treeID = tree.realPath ?: tree.path;   // the form WorkForest's finding id holds, issue #101
        if (treeID) fx[@"worktree"] = treeID;
        if (i.lastUsed) fx[@"lastUsed"] = @(i.lastUsed.timeIntervalSince1970);
        if (k.rebuild) fx[@"rebuild"] = k.rebuild;
        if (k.cleanup) fx[@"cleanup"] = k.cleanup;
        if (k.cleanupArgs.count && !k.reportOnly) {
            // Designs 74 and 75: the row's own command, run for good when the person presses it. The last dry run is
            // Core's, kept in the store, so this reads no tool.
            NSMutableDictionary *cmd = [@{@"line": k.cleanup, @"title": MMClutterCommandTitle(k), @"undo": @NO,
                                          @"askOnly": @YES, @"hasDryRun": @((BOOL)(k.dryRunArgs.count > 0))} mutableCopy];
            if (k.dryRun) cmd[@"dryRun"] = k.dryRun;
            if (k.quitFirst.count) cmd[@"quitFirst"] = k.quitFirst;
            NSDictionary *last = dry;
            if (last) cmd[@"lastDryRun"] = @{@"at": last[@"at"] ?: @0, @"exit": last[@"exit"] ?: @-1, @"wouldFree": last[@"wouldFree"] ?: @-1};
            fx[@"command"] = cmd;
        }
        if (k.ownerSetting && !i.databaseName) fx[@"ownerSetting"] = k.ownerSetting;
        if (i.sessionID) fx[@"sessionID"] = i.sessionID;
        if (i.databaseName) fx[@"databaseName"] = i.databaseName;
        MMFinding *finding = [MMFinding expert:kExpert kind:kKind stableKey:key build:^(MMFindingBuilder *b) {
            b.instanceKey = i.chromeCloneIdentity ?: key;
            b.title = ownerName.length && k.names.count ? [NSString stringWithFormat:@"%@ in %@", RowName(i), ownerName] : RowName(i);
            b.path = [k.signature isEqualToString:@"family"] ? i.path.stringByDeletingLastPathComponent : i.path;
            b.ownerPath = i.ownerPath ?: tree.path;
            b.cost = (MMCost){ .cpuPercent = -1, .diskFreed = i.size.freedIfDeleted, .diskAllocated = i.size.allocated };
            NSMutableArray *ev = [NSMutableArray new];
            if (!i.size.permissionDenied) [ev addObject:[MMEvidence label:@"Size" value:MMBytes(i.size.freedIfDeleted) raw:@(i.size.freedIfDeleted)]];
            if (i.lastUsed) [ev addObject:[MMEvidence label:@"Last used" value:MMAgo(i.lastUsed) raw:i.lastUsed]];
            if (ownerState) [ev addObject:[MMEvidence label:@"Owner" value:ownerState raw:ownerState
                                                linkExpert:@"workforest" findingID:treeID ? [@"workforest:worktree:" stringByAppendingString:treeID] : nil]];
            b.evidence = ev;
            b.keepReasons = keep;
            b.proposal = proposal;
            b.facts = fx;
            // What must change for the review to look again: the state, the owner and a size bucket of 256 MB.
            b.fingerprint = [NSString stringWithFormat:@"%@|%@|%@|%llu", k.kindID, fx[@"state"], ownerState ?: @"", i.size.freedIfDeleted >> 28];
        }];
        m = [MMNNMade new];
        m.item = i; m.kind = k; m.tree = tree; m.ownerState = ownerState; m.keep = [keep copy]; m.dryRun = dry;
        m.ago = ago; m.mode = mode; m.watched = watched; m.finding = finding;
        made[key] = m;
        [out addObject:finding];
    }
    @synchronized (self) { _made = made; }
    if (MMLegacyEffectsAllowed() && InApp()) {
        [self syncReview];
        BOOL hook = NO;
        @synchronized (self) { if (!_hooked) { _hooked = YES; hook = YES; } }
        if (hook) dispatch_async(dispatch_get_main_queue(), ^{ [MMGraph.shared observe:^(MMSnapshot *s) { [self watch:s]; }]; });
    }
    return out;
}

/// Issue #52. What findingsFrom: reads, so the graph hands back the last findings when none of it moved. Know replaces
/// a clutter item when a scan changed it, a worktree when the repo index walked it again and a git fact when it moved,
/// and arrays may be copied, so each element's identity counts: that is the catalog scan's generation and the index's.
/// Then each session's id, folder, pid and whether it works, the checkouts that a working
/// session started above them runs a process in, the timed keeps that hold now with their dates, the mode, the day of
/// watching, the growth threshold and each tool row's last dry run. Ages, such as "last used 3 days ago", move only
/// at the heartbeat build, at most 30 seconds later, as LocoHost's do.
static uint64_t NNMix(uint64_t x) {
    x ^= x >> 33; x *= 0xff51afd7ed558ccdull; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ull; x ^= x >> 33;
    return x;
}
static uint64_t NNObj(id o, uint64_t salt) { return NNMix((uint64_t)(uintptr_t)(__bridge void *)o ^ NNMix(salt)); }
static uint64_t NNStr(NSString *s, uint64_t salt) { return NNMix((s ? s.hash ^ ((uint64_t)s.length << 40) : 0x5bd1e995ull) ^ NNMix(salt)); }

- (uint64_t)inputDigestFrom:(MMFacts *)facts {
    uint64_t h = NNMix(facts.clutter.count + 1);
    h += NNObj(facts.diskAccount, 30);           // a new object only when its words changed
    for (MMClutterItem *i in facts.clutter) {
        h += NNObj(i, 1) + NNObj(i.kind, 2);
        MMClutterKind *k = i.kind;
        if (k.cleanupArgs.count && !k.reportOnly) {
            NSDictionary *last = MMClutterLastDryRun(k.kindID);
            if (last) h += NNMix([last[@"at"] doubleValue] * 1000 + 3) ^ NNMix([last[@"exit"] longLongValue] + 4) ^ NNMix([last[@"wouldFree"] longLongValue] + 5);
        }
    }
    // Of a worktree, what TreeOf, Below, AgentKeeps and OwnerState read, in order, since the first of two entries
    // of one folder wins: not the object, which the repo index makes anew when it walks the checkout after an edit.
    // Its git facts count only where a clutter item's owner state reads them, a build folder's or a gone owner's
    // tree, and only the two that state reads. An edit in a worktree that holds no such item moves nothing here.
    h += NNMix(facts.worktrees.count + 6);
    uint64_t trees = NNMix(7);
    for (MMWorktree *w in facts.worktrees)
        trees = NNMix(trees ^ NNStr(w.path, 21) ^ NNStr(w.realPath, 22) ^ NNStr(w.makerSession, 23) ^
                      NNMix(((uint64_t)w.maker << 3 | (uint64_t)w.isMain << 1 | (uint64_t)w.missing) + 24));
    h += trees;
    NSMutableSet<MMWorktree *> *owned = [NSMutableSet new];
    for (MMClutterItem *i in facts.clutter) {
        if (i.kind.klass != MMClutterBuild && !i.ownerGone) continue;
        MMWorktree *w = TreeOf(i.ownerPath ?: i.path, facts);
        if (w && !w.missing && ![owned containsObject:w]) {
            [owned addObject:w];
            MMGitFacts *g = [facts gitFor:w];
            h += NNStr(w.path, 8) ^ NNMix(g ? ((uint64_t)g.merged << 2 | (uint64_t)g.upstreamGone << 1 | 1) + 25 : 26);
        }
    }
    // Of a session, only what the owner state and the agent keeps read: not its last activity or title, which an
    // agent at work moves with every append to its transcript.
    h += NNMix(facts.sessions.count + 9);
    for (MMSession *x in facts.sessions)
        h += NNStr(x.sessionID, 10) ^ NNStr(x.cwd, 18) ^ NNMix(((uint64_t)(uint32_t)x.pid << 1 | (uint64_t)x.stillWorking) + 19);
    // The one input from the sample: the checkouts a working session started above them runs a process in.
    NSDictionary<NSString *, MMSession *> *runs = AgentRuns(facts);
    // By the session's id and folder, which AgentKeeps reads: the session index makes new session objects at every
    // read, and with agents at work it reads at every pass, so the object moved the digest each build, issue #52.
    for (NSString *path in runs) h += NNStr(path, 11) ^ NNStr(runs[path].sessionID, 12) ^ NNStr(runs[path].cwd, 20);
    NSDictionary *keeps = [self keepsNow];
    double now = NSDate.date.timeIntervalSince1970;
    for (NSString *key in keeps) {
        double until = [keeps[key] doubleValue];
        if (until > now) h += NNStr(key, 13) ^ NNMix((uint64_t)until + 14);
    }
    h ^= NNMix((uint64_t)MMModeFor(kExpert) + 15);
    h ^= NNMix((uint64_t)MMWatchedLongEnough(kExpert) + 16);
    h ^= NNMix((uint64_t)MMPrefDouble(@"noonoo.growthMinBytes", 1024.0 * 1024 * 1024) + 17);
    return h;
}

- (MMClutterItem *)itemFor:(MMFinding *)f facts:(MMFacts *)facts {
    for (MMClutterItem *i in facts.clutter ?: self.catalog.items) if ([i.key isEqualToString:f.stableKey]) return i;
    return nil;
}

#pragma mark Actions

- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step {
    if (![f.expert isEqualToString:kExpert] || !f.proposal || step != MMStopTerm) return nil;
    MMClutterItem *i = [self itemFor:f facts:nil];
    return i ? [MMClutterAction actionFor:f item:i catalog:self.catalog] : nil;
}

/// Move to Trash from a row's menu in the window: the menu's own clean, only where it sends the item to the Trash.
/// A tool's own cleanup waits for its own press in the menus, so the window's row menu never runs it.
- (id<MMAction>)pressAction:(NSString *)what finding:(MMFinding *)f step:(MMStopStep)step policy:(id<MMExpertPolicy> *)policy {
    if (![what isEqualToString:@"trash"]) return nil;
    id<MMAction> a = [self actionFor:f step:step];
    if (![a.kind isEqualToString:@"trash"]) return nil;
    if (policy) *policy = self.policy;
    return a;
}

/// Wrap Up, issue #27: one part per cache or build folder the worktree owns, by back-link or by place, that goes to
/// the Trash, MMRemoval.h. A tool's own cleanup is for the whole Mac, not one
/// workstream, so it is never a part.
- (NSArray<MMWrapUpPart *> *)wrapUpParts:(MMWrapUpSubject *)subject snapshot:(MMSnapshot *)s {
    NSMutableArray *parts = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) {
        if (!f.proposal || f.proposal.reversibility != MMReversibleTrash) continue;
        if (MMClutterElevatedTemp(f.facts[@"kindID"])) continue;
        if (![subject holds:f.ownerPath] && ![subject holds:f.path]) continue;
        id<MMAction> a = [self actionFor:f step:MMStopTerm];
        NSString *title = [NSString stringWithFormat:@"Move %@ to the Trash", f.facts[@"name"] ?: f.title];
        MMWrapUpPart *p = a ? [MMWrapUpPart step:MMWrapUpCaches expert:kExpert title:title action:a policy:self.policy] : nil;
        if (p) [parts addObject:p];
    }
    return parts;
}

/// Runs block off main and waits. On main the run loop keeps turning, so AppKit callbacks still arrive.
static void RunOffMain(dispatch_block_t block) {
    if (!NSThread.isMainThread) { block(); return; }
    dispatch_group_t g = dispatch_group_create();
    dispatch_group_async(g, ActQueue(), block);
    while (dispatch_group_wait(g, DISPATCH_TIME_NOW) != 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

- (MMUndoRecord *)clean:(MMFinding *)f by:(NSString *)by error:(NSString **)error {
    id<MMAction> a = [self actionFor:f step:MMStopTerm];
    if (!a) { if (error) *error = f.proposal ? @"it is gone from the last scan" : @"its row only reports it"; return nil; }
    __block MMUndoRecord *r = nil;
    __block NSString *err = nil;
    RunOffMain(^{ r = MMRunAction(a, self.policy, nil, by, [@"asked from the " stringByAppendingString:[by isEqualToString:@"cli"] ? @"CLI" : @"menu"], &err); });
    [self forgetUndo];
    if (error) *error = err ?: (r.state == MMUndoFailed ? r.error : nil);
    return r;
}

- (MMClutterCommandAction *)commandFor:(MMFinding *)f by:(NSString *)by {
    if (![f.expert isEqualToString:kExpert]) return nil;
    MMClutterItem *i = [self itemFor:f facts:nil];
    return i ? [MMClutterCommandAction actionFor:f item:i catalog:self.catalog by:by] : nil;
}

- (MMUndoRecord *)runCommand:(MMFinding *)f by:(NSString *)by error:(NSString **)error {
    MMClutterCommandAction *a = [self commandFor:f by:by];
    if (!a) { if (error) *error = f.facts[@"command"] ? @"it is gone from the last scan" : @"its row names no command of its own"; return nil; }
    __block MMUndoRecord *r = nil;
    __block NSString *err = nil;
    RunOffMain(^{ r = MMRunAction(a, self.policy, nil, by, [@"pressed in the " stringByAppendingString:[by isEqualToString:@"cli"] ? @"CLI" : @"menu"], &err); });
    [self forgetUndo];
    if (error) *error = err ?: (r.state == MMUndoFailed ? r.error : nil);
    return r;
}

- (MMFinding *)findingWithID:(NSString *)fid {
    return [MMGraph.shared.latest finding:fid] ?: [[self snapshotNow] finding:fid];
}

/// Menu actions: run off main, then rebuild the graph. A failure goes to the log as a notice.
- (void)menuClean:(NSArray<NSString *> *)ids {
    MMSnapshot *s = MMGraph.shared.current;
    NSMutableArray *fs = [NSMutableArray new];
    for (NSString *fid in ids) { MMFinding *f = [s finding:fid]; if (f) [fs addObject:f]; }
    dispatch_async(ActQueue(), ^{
        NSMutableArray *problems = [NSMutableArray new];
        // A move to the Trash needs MinMacs's own list of it. When that list cannot be written, none is tried, and one
        // notice says why.
        NSMutableArray<NSString *> *unmoved = [NSMutableArray new];
        NSString *noTrash = nil;
        for (MMFinding *f in fs) if ([[self actionFor:f step:MMStopTerm].kind isEqualToString:@"trash"]) { noTrash = MMRemovalTrashListCannot(); break; }
        for (MMFinding *f in fs) {
            if (noTrash && [[self actionFor:f step:MMStopTerm].kind isEqualToString:@"trash"]) { [unmoved addObject:f.path ?: @""]; continue; }
            NSString *err = nil;
            MMUndoRecord *r = [self clean:f by:@"manual" error:&err];
            if (!r || r.state == MMUndoFailed) [problems addObject:@[f.title ?: @"", err ?: @"it failed"]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [MMGraph.shared rebuild:@"noonoo.action"];
        });
        // D3: a failure is a notice in the log, with at most one notification. No alert waits for a person.
        if (unmoved.count) MMNoticeTrashUnwritten(kExpert, unmoved, @"MinMacs");
        if (problems.count)
            MMNotice(kExpert, problems.count == 1 ? @"MinMacs Could Not Clean It" : [NSString stringWithFormat:@"MinMacs Could Not Clean %lu Items", (unsigned long)problems.count],
                     MMNoticeLines(problems));
    });
}

- (void)keepForAWeek:(NSString *)fid {
    MMFinding *f = [MMGraph.shared.current finding:fid];
    if (!f) return;
    NSString *key = f.stableKey, *name = f.title;
    dispatch_async(ActQueue(), ^{
        // Core's timed keep, in <noonoo>/keeps.json, which findingsFrom reads once per rebuild when it changed.
        [MMKeep keep:key expert:kExpert until:[NSDate dateWithTimeIntervalSinceNow:kKeepFor] by:@"manual" name:name];
        [MMGraph.shared rebuild:@"noonoo.keep"];
    });
}

- (MMNNHandlers *)handlers {
    MMNNHandlers *h = [MMNNHandlers new];
    __weak MMNooNooExpert *me = self;
    h.clean = ^(NSArray<NSString *> *ids) { [me menuClean:ids]; };
    h.keep = ^(NSString *fid) { [me keepForAWeek:fid]; };
    h.reveal = ^(NSString *fid) {
        MMFinding *f = [MMGraph.shared.current finding:fid];
        NSString *p = f.facts[@"path"];
        if ([p hasSuffix:@"*"]) p = p.stringByDeletingLastPathComponent;
        if (p.length) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:p]]];
    };
    h.restoreLast = ^{
        dispatch_async(ActQueue(), ^{
            MMUndoRecord *last = [me undoNow].firstObject;
            if (last) (void)[MMUndo.shared restore:last.rid];
            [me forgetUndo];
            [MMGraph.shared rebuild:@"noonoo.undo"];
        });
    };
    h.scanNow = ^{
        MMClutterCatalog *c = me.catalog;
        dispatch_async(MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY), ^{ [c scan]; });
        MMDiskAccountMeasureNow();
    };
    return h;
}

#pragma mark The app: the mode after a review

/// Main thread, once per snapshot. A new review: the mode's plan runs on fresh facts, through MMRunAction,
/// and one notification says what it did.
/// The mode comes from what the graph queue prepared for the snapshot, so main reads no pref. A snapshot with
/// nothing prepared, which only a test makes, acts on nothing.
- (void)watch:(MMSnapshot *)s {
    if (!MMLegacyEffectsAllowed()) return;
    MMNNView *prepared = [s preparedFor:kExpert];
    if (![prepared isKindOfClass:MMNNView.class]) return;
    MMReview *r = [s reviewFor:kExpert];
    if (!r.at || (_actedOn && [r.at compare:_actedOn] != NSOrderedDescending)) return;
    _actedOn = r.at;
    NSInteger m = MMModeFrom(prepared.modeName.lowercaseString);
    MMMode mode = m < 0 ? MMModeIdle : (MMMode)m;
    if (mode == MMModeIdle || r.error.length) return;
    // While the disk fills fast, Core/MMPace.h, this pass runs one tier deeper: Careful as Eager, never from Off.
    MMMode chosen = mode;
    mode = (MMMode)MMPaceModeFor(mode);
    if (mode != chosen) os_log(OS_LOG_DEFAULT, "noonoo: the disk fills fast, so this pass runs as %{public}@", MMModeName(mode));
    NSArray *findings = [s findingsFor:kExpert];
    MMFacts *facts = s.facts;
    dispatch_async(ActQueue(), ^{
        NSMutableArray *done = [NSMutableArray new];
        NSMutableArray<MMUndoRecord *> *recs = [NSMutableArray new];
        uint64_t freed = 0;
        NSString *lastRid = nil;
        NSInteger planned = 0;
        NSMutableArray<NSDictionary *> *skipped = [NSMutableArray new];
        // Before acting, what the acts need: a move to the Trash needs MinMacs's own list of it. When that list cannot
        // be written no move is tried, and one notice says why, once until the list can be written again.
        NSArray<MMPlanEntry *> *plan = MMPlan(findings, facts, r, mode, self.policy);
        NSMutableDictionary<NSString *, id<MMAction>> *acts = [NSMutableDictionary new];
        BOOL trashes = NO;
        for (MMPlanEntry *e in plan) {
            id<MMAction> a = e.act ? [self actionFor:e.finding step:MMStopTerm] : nil;
            if (a && e.finding.findingID) { acts[e.finding.findingID] = a; if ([a.kind isEqualToString:@"trash"]) trashes = YES; }
        }
        NSString *noTrash = trashes ? MMRemovalTrashListCannot() : nil;
        NSMutableArray<NSString *> *unmoved = [NSMutableArray new];
        for (MMPlanEntry *e in plan) {
            if (!e.act) continue;
            planned++;
            id<MMAction> a = e.finding.findingID ? acts[e.finding.findingID] : nil;
            if (noTrash && [a.kind isEqualToString:@"trash"]) {
                [skipped addObject:MMLogRunSkip(e.finding.title, noTrash, @"blocked")];
                [unmoved addObject:e.finding.path ?: @""];
                continue;
            }
            NSString *err = nil;
            MMUndoRecord *rec = a ? MMRunAction(a, self.policy, r, MMModeName(mode), e.why, &err) : nil;
            if (rec.state != MMUndoDone) {
                NSString *why = !a ? @"MinMacs has no action for it" : rec ? (rec.error ?: err) : err;
                BOOL kept = !rec && [why hasPrefix:@"kept: "];
                [skipped addObject:MMLogRunSkip(e.finding.title, kept ? [why substringFromIndex:6] : why, kept ? @"kept" : rec ? @"failed" : @"blocked")];
                continue;
            }
            [done addObject:e.finding.title];
            [recs addObject:rec];
            freed += e.finding.cost.diskFreed;
            // Undo is offered only for a record that can come back, so a deleted item never shows one.
            if (rec.canRestore) lastRid = rec.rid;
        }
        [self forgetUndo];
        // The pass's row in the log, when it planned anything: what it did and what it skipped, with why.
        if (planned) MMLogRun(kExpert, MMModeName(mode), planned, (NSInteger)done.count, skipped, 0, freed);
        @synchronized (self) {
            if (unmoved.count && !self->_toldNoTrash) MMNoticeTrashUnwritten(kExpert, unmoved, MMCapitalized(MMModeName(mode)));
            if (trashes) self->_toldNoTrash = noTrash != nil;
        }
        if (!done.count) return;
        // The words say where each thing went in this run, from its record: deleted, or to the Trash.
        NSString *title = [NSString stringWithFormat:@"Cleaned Up %@", MMPlural((NSInteger)done.count, @"Item").capitalizedString];
        NSString *body = [NSString stringWithFormat:@"%@ cleaned up %@, about %@. %@ %@",
                          MMCapitalized(MMModeName(mode)), [done componentsJoinedByString:@", "], MMBytes(freed), MMRemovalWhereWords(recs) ?: @"",
                          lastRid ? @"Undo moves the last one in the Trash back." : @"minmacs restore --list shows what can come back."];
        MMNotify(kExpert, title, body, lastRid);
        [MMGraph.shared rebuild:@"noonoo.mode"];
    });
}

#pragma mark Review

- (NSDictionary *)reviewFactsFor:(MMFinding *)f {
    NSMutableDictionary *d = [NSMutableDictionary new];
    for (NSString *k in @[@"kindID", @"class", @"section", @"state", @"ownerState", @"members"]) if (f.facts[k]) d[k] = f.facts[k];
    d[@"freedMB"] = @(f.cost.diskFreed >> 20);
    if (f.facts[@"lastUsed"]) d[@"idleDays"] = @(floor((NSDate.date.timeIntervalSince1970 - [f.facts[@"lastUsed"] doubleValue]) / 86400));
    if (f.facts[@"why"]) d[@"why"] = MMClip(f.facts[@"why"], 120);
    return d;
}

- (NSArray<id<MMRule>> *)rules { return @[[MMNNOwnerRule new]]; }

- (MMReviewRequest *)reviewRequest:(NSString *)trigger snapshot:(MMSnapshot *)s {
    NSMutableArray *fs = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) if (f.proposal) [fs addObject:f];
    if (!fs.count) return nil;
    MMReviewRequest *r = [MMReviewRequest new];
    r.expert = kExpert; r.trigger = trigger; r.model = MMPrefString(MMReviewModelKey, @"auto");
    r.findings = fs; r.facts = s.facts; r.words = self.words; r.mode = MMModeFor(kExpert);
    r.system = @"You review developer clutter on a Mac: caches, build output and leftovers. Each item names its row, "
               @"its owner's state and what deleting frees. Say clean only for an item nothing needs now. Say keep when anything suggests it is in use.";
    __weak MMNooNooExpert *me = self;
    r.factsFor = ^NSDictionary *(MMFinding *f) { return [me reviewFactsFor:f]; };
    return r;
}

#pragma mark Snapshots

- (MMSnapshot *)snapshotNow {
    MMSnapshot *s = MMGraph.shared.latest;
    if (s) return s;
    id<MMFactSource> src = MMGraph.shared.source;
    MMFacts *facts = src ? [src factsFor:1] : nil;
    if (!facts) facts = [MMFacts generation:1 sample:nil power:nil agents:@[] sessions:MMSessions.shared.all ?: @[] worktrees:@[]
                                    clutter:self.catalog.items git:@{}];
    MMReview *r = [MMReview lastFor:kExpert];
    return [MMSnapshot snapshotFrom:facts experts:@[self] reviews:r ? @{kExpert: r} : @{} holds:nil];
}

/// The snapshot a verb reads. Issue #85: with no app and no source, the CLI's cold facts, so the worktrees and their
/// git facts are there and a build folder knows its owner. A test tool sets a source of its own and keeps it.
- (MMSnapshot *)snapshotFor:(MMArgs *)a {
    if (MMGraph.shared.latest || MMGraph.shared.source) return [self snapshotNow];
    return a.snapshot ?: [self snapshotNow];
}

#pragma mark Menu

- (MMNNRow *)rowFor:(MMFinding *)f {
    NSDictionary *x = f.facts;
    MMNNRow *r = [MMNNRow new];
    r.findingID = f.findingID; r.kindID = x[@"kindID"]; r.name = x[@"name"]; r.kindTitle = x[@"kindTitle"];
    r.owner = x[@"owner"]; r.ownerState = x[@"ownerState"]; r.path = Tilde(x[@"path"]);
    NSUInteger s = [@[@"finished", @"leftovers", @"caches", @"kept"] indexOfObject:x[@"section"] ?: @""];
    r.section = s == NSNotFound ? MMNNKept : (MMNNSection)s;
    r.freed = f.cost.diskFreed; r.allocated = f.cost.diskAllocated;
    r.reportsDiskUse = x[@"databaseName"] != nil;
    if ([x[@"lastUsed"] doubleValue] > 0) r.lastUsed = [NSDate dateWithTimeIntervalSince1970:[x[@"lastUsed"] doubleValue]];
    r.live = [x[@"state"] isEqual:@"live"] || (f.keepReasons.count && ![x[@"reportOnly"] boolValue] && [x[@"state"] isEqual:@"free"]);
    r.kept = [x[@"reportOnly"] boolValue] || [x[@"state"] isEqual:@"kept"];
    r.permissionDenied = [x[@"permissionDenied"] boolValue];
    r.why = f.keepReasons.firstObject ?: x[@"why"];
    r.rebuild = x[@"rebuild"]; r.ownerSetting = x[@"ownerSetting"];
    r.actionTitle = f.proposal.title;
    r.undoWords = f.proposal.reversibility == MMReversibleToolCommand ? @"A recovery copy is made first, and Undo copies back what the tool removed."
                                                                      : @"It goes to the Trash, and Undo moves it back.";
    r.goesOnItsOwn = [x[@"goes"] boolValue];
    r.members = [x[@"members"] integerValue];
    r.folder = [x[@"folder"] boolValue];
    if (x[@"worktree"] && x[@"ownerState"]) { r.ownerLinkExpert = @"workforest"; r.ownerLinkID = [@"workforest:worktree:" stringByAppendingString:x[@"worktree"]]; }
    return r;
}

/// The menu's view, made on the graph queue once per snapshot, so main never reads the mode or the day of watching.
- (id)prepareFor:(MMSnapshot *)s {
    MMNNView *v = [self makeViewForFindings:[s findingsFor:kExpert]];
    v.chromeCloneLine = s.facts.chromeCloneInventory.line;
    v.disk = s.facts.diskAccount;
    return v;
}

/// On main, what the graph queue prepared for the snapshot. A snapshot made by hand has none and is built here.
- (MMNNView *)viewFor:(MMSnapshot *)s {
    if (NSThread.isMainThread) {
        MMNNView *p = [s preparedFor:kExpert];
        if ([p isKindOfClass:MMNNView.class]) return p;
    }
    return [self prepareFor:s];
}

- (MMNNView *)makeViewForFindings:(NSArray<MMFinding *> *)findings {
    MMNNView *v = [MMNNView new];
    NSMutableArray *rows = [NSMutableArray new];
    NSString *growth = nil;
    double best = 0, minBytes;
    @synchronized (self) { minBytes = _growthMin > 0 ? _growthMin : 1024.0 * 1024 * 1024; }
    NSMutableSet *seenKinds = [NSMutableSet new];
    // Issue #52. A row reads only the finding's id, facts, cost, keep reasons and proposal, and the graph's copy of a
    // finding for each build shares them, so a finding the graph reused gives the row of the last view.
    NSMapTable *was, *made = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                                    valueOptions:NSPointerFunctionsStrongMemory];
    @synchronized (self) { was = _rows; }
    for (MMFinding *f in findings) {
        NSDictionary *x = f.facts;
        if ([x[@"kindID"] isEqual:@"trash"]) {
            if ([x[@"permissionDenied"] boolValue]) v.trashPermissionDenied = YES;
            else v.trashBytes += [x[@"allocated"] unsignedLongLongValue];
            continue;
        }
        NSArray *kept = [was objectForKey:x];
        MMNNRow *row = kept && kept[1] == f.keepReasons && kept[2] == (f.proposal ?: (id)NSNull.null) && [kept[3] isEqualToString:f.findingID] &&
                       ((MMNNRow *)kept[0]).freed == f.cost.diskFreed && ((MMNNRow *)kept[0]).allocated == f.cost.diskAllocated
            ? kept[0] : [self rowFor:f];
        [made setObject:@[row, f.keepReasons, f.proposal ?: NSNull.null, f.findingID] forKey:x];
        [rows addObject:row];
        NSDictionary *t = x[@"trend"];
        if ([t[@"ok"] boolValue] && ![seenKinds containsObject:x[@"kindID"]]) {
            [seenKinds addObject:x[@"kindID"]];
            NSString *line = MMNNGrowthLine(x[@"kindTitle"], [t[@"ok"] boolValue], [t[@"bytesPerDay"] doubleValue], [t[@"windowDays"] integerValue],
                                            [t[@"firstBytes"] doubleValue], [t[@"lastBytes"] doubleValue], [t[@"weekRatio"] doubleValue], minBytes);
            if (line && [t[@"bytesPerDay"] doubleValue] > best) { best = [t[@"bytesPerDay"] doubleValue]; growth = line; }
        }
    }
    @synchronized (self) { _rows = made; }
    v.rows = rows;
    v.growthLine = growth;
    MMMode mode = MMModeFor(kExpert);
    v.modeName = MMCapitalized(MMModeName(mode));
    v.watchingLeft = mode == MMModeIdle ? 0 : MMWatchingLeft(kExpert);
    NSArray *undo;
    @synchronized (self) { undo = _undo; }
    v.restorable = (NSInteger)undo.count;
    v.lastClean = ((MMUndoRecord *)undo.firstObject).at;
    v.lastScan = self.catalog.lastScan;
    return v;
}

- (MMMenuSpec *)menuFor:(MMSnapshot *)s {
    BOOL includeTrash = !MMCoreRunning() || [self.catalog hasVerifiedTrashMeasurementIn:s.facts.clutter];
    return MMNNMenuWithTrash([self viewFor:s], [self handlers], includeTrash);
}

- (MMCardSpec *)cardFor:(MMFinding *)f snapshot:(MMSnapshot *)s {
    if (![f.expert isEqualToString:kExpert]) return nil;
    if (MMCoreRunning() && [f.facts[@"kindID"] isEqualToString:@"trash"] &&
        ![self.catalog hasVerifiedTrashMeasurementIn:s.facts.clutter]) return nil;
    return MMNNCardFor([self rowFor:f], nil, [self handlers]);
}

- (NSString *)badgeFor:(MMSnapshot *)s { return nil; }
- (NSString *)accessibilityStateFor:(MMSnapshot *)s { return MMNNAccessibility([self viewFor:s]); }
- (BOOL)fieldEmptyIn:(MMSnapshot *)s { return [s findingsFor:kExpert].count == 0 && !s.facts.chromeCloneInventory.stale && !s.facts.diskAccount.headline; }

#pragma mark Verbs

/// The findings a target names: a finding id, an item path, or a row id. --finished and --leftovers take a section.
- (NSArray<MMFinding *> *)targets:(NSArray<NSString *> *)words args:(MMArgs *)a in:(MMSnapshot *)s {
    NSMutableArray *out = [NSMutableArray new];
    NSArray *fs = [s findingsFor:kExpert];
    for (MMFinding *f in fs) {
        if ([a has:@"--finished"] && [f.facts[@"section"] isEqual:@"finished"] && f.proposal) { [out addObject:f]; continue; }
        if ([a has:@"--leftovers"] && [f.facts[@"section"] isEqual:@"leftovers"] && f.proposal) { [out addObject:f]; continue; }
        for (NSString *w in words) {
            NSString *p = [w hasPrefix:@"/"] || [w hasPrefix:@"~"] ? w.stringByExpandingTildeInPath : nil;
            NSString *fp = f.facts[@"path"];
            // A member of a temp family names the family: same folder, and the name starts with the family's prefix.
            BOOL member = p && [fp hasSuffix:@"*"] && [p.stringByDeletingLastPathComponent isEqualToString:fp.stringByDeletingLastPathComponent] &&
                          [p.lastPathComponent hasPrefix:[fp.lastPathComponent substringToIndex:fp.lastPathComponent.length - 1]];
            if ([f.findingID isEqualToString:w] || [f.stableKey isEqualToString:w] || [f.facts[@"kindID"] isEqual:w] || member ||
                (p && ([fp isEqual:p] || [fp.stringByResolvingSymlinksInPath isEqual:p.stringByResolvingSymlinksInPath]))) {
                [out addObject:f]; break;
            }
        }
    }
    return out;
}

static NSDictionary *ItemJSON(MMFinding *f) {
    NSMutableDictionary *j = [NSMutableDictionary new];
    for (NSString *k in @[@"kindID", @"class", @"section", @"state", @"path", @"owner", @"ownerState", @"why", @"keep", @"members", @"leftovers", @"allocated", @"freed", @"lastUsed", @"trend", @"command", @"databaseName"])
        if (f.facts[k]) j[k] = f.facts[k];
    if ([f.facts[@"permissionDenied"] boolValue]) {
        j[@"permissionDenied"] = @YES;
        j[@"allocated"] = NSNull.null;
        j[@"freed"] = NSNull.null;
    }
    j[@"id"] = f.findingID; j[@"title"] = f.title ?: @"";
    if (f.proposal) j[@"action"] = f.proposal.title;
    return j;
}

- (int)clutter:(MMArgs *)a {
    NSString *sub = [a word:0] ?: @"list";
    MMClutterCatalog *c = self.catalog;
    if ([sub isEqualToString:@"check"]) {
        NSString *p = [a word:1];
        if (!p.length) return [a usageError];
        p = [p hasPrefix:@"~"] ? p.stringByExpandingTildeInPath : p;
        __block NSString *why = nil;
        RunOffMain(^{ why = [c whyNot:p kind:nil]; });
        MMClutterKind *k = [c kindFor:p];
        if (a.json) [a printJSON:@{@"path": p, @"allowed": @(why == nil), @"why": why ?: @"", @"kind": k.kindID ?: @""}];
        else [a print:@"%@", why ? [@"never: " stringByAppendingString:why] : [NSString stringWithFormat:@"may go: the %@ row lists it", k.title]];
        return why ? MMExitFailed : MMExitOK;
    }
    if ([sub isEqualToString:@"scan"]) {
        if (a.dryRun) {
            if (a.json) [a printJSON:@{@"dryRun": @YES, @"would": @"scan every clutter row now"}];
            else [a print:@"would scan every clutter row now"];
            return MMExitOK;
        }
        if (a.inApp && MMGraph.shared.latest) {
            dispatch_async(MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY), ^{ [c scan]; });
            MMDiskAccountMeasureNow();
            if (a.json) [a printJSON:@{@"started": @YES}];
            else [a print:@"Scan of every row started"];
            return MMExitOK;
        }
        NSArray<MMClutterItem *> *items = [c scan];
        NSString *trashWhy = nil;
        for (MMClutterItem *i in items) if (i.size.permissionDenied) { trashWhy = i.why; break; }
        if (a.json) {
            NSMutableDictionary *j = [@{@"items": @(items.count)} mutableCopy];
            if (trashWhy) j[@"trashPermissionDenied"] = @YES;
            [a printJSON:j];
        } else {
            [a print:@"Scanned every row and found %@", MMPlural((NSInteger)items.count, @"item")];
            if (trashWhy) [a print:@"Permission denied. %@", trashWhy];
        }
        return MMExitOK;
    }
    MMSnapshot *s = [self snapshotFor:a];
    NSArray<MMFinding *> *fs = [s findingsFor:kExpert];
    NSPredicate *visible = nil;
    // Invalidation asks the graph to rebuild. A CLI reply can still see the last snapshot in the meantime.
    if (![c hasVerifiedTrashMeasurementIn:s.facts.clutter]) {
        visible = [NSPredicate predicateWithBlock:^BOOL(MMFinding *f, id _) {
            return ![f.facts[@"kindID"] isEqualToString:@"trash"];
        }];
        fs = [fs filteredArrayUsingPredicate:visible];
    }
    if ([sub isEqualToString:@"disk"]) {
        MMDiskAccount *disk = s.facts.diskAccount;
        if (!disk) { [a error:@"minmacs: the disk's own numbers cannot be read"]; return MMExitFailed; }
        if (a.json) [a printJSON:disk.json];
        else for (NSString *line in disk.lines) [a print:@"%@", line];
        return MMExitOK;
    }
    if ([sub isEqualToString:@"trends"]) {
        NSMutableArray *out = [NSMutableArray new];
        NSMutableSet *seen = [NSMutableSet new];
        for (MMFinding *f in fs) {
            NSDictionary *t = f.facts[@"trend"];
            if ([seen containsObject:f.facts[@"kindID"]] || ![t[@"ok"] boolValue]) continue;
            [seen addObject:f.facts[@"kindID"]];
            [out addObject:@{@"kindID": f.facts[@"kindID"], @"title": f.facts[@"kindTitle"], @"trend": t}];
        }
        MMNNView *v = [self makeViewForFindings:fs];
        // Issue #89: the whole volume beside the rows, so growth that no row names shows up as the difference.
        MMClutterTrend vt = [MMClutterCatalog.shared volumeTrend];
        double explained = 0;
        for (NSDictionary *x in out) explained += [x[@"trend"][@"bytesPerDay"] doubleValue];
        uint64_t swap = MMClutterSwapUsed();
        if (a.json) {
            NSMutableDictionary *j = [@{@"trends": out, @"growthLine": v.growthLine ?: @"", @"swapBytes": @(swap)} mutableCopy];
            if (vt.ok) j[@"volume"] = @{@"bytesPerDay": @(vt.bytesPerDay), @"windowDays": @(vt.windowDays), @"firstBytes": @(vt.firstBytes),
                                        @"lastBytes": @(vt.lastBytes), @"rowsBytesPerDay": @(explained)};
            [a printJSON:j];
            return MMExitOK;
        }
        if (v.growthLine) [a print:@"%@", v.growthLine];
        for (NSDictionary *x in out) {
            NSDictionary *t = x[@"trend"];
            double rate = [t[@"bytesPerDay"] doubleValue];
            [a print:@"  %-28@ %@%@ a day over %@, now %@", MMCut(x[@"title"], 28), rate < 0 ? @"-" : @"+", MMBytes((uint64_t)fabs(rate)),
                     MMPlural([t[@"windowDays"] integerValue], @"day"), MMBytes((uint64_t)[t[@"lastBytes"] doubleValue])];
        }
        if (!out.count) [a print:@"Fewer than two days of sizes for every row"];
        if (vt.ok) {
            [a print:@"  %-28@ %@%@ a day over %@, now %@ used", @"The whole disk", vt.bytesPerDay < 0 ? @"-" : @"+", MMBytes((uint64_t)fabs(vt.bytesPerDay)),
                     MMPlural(vt.windowDays, @"day"), MMBytes((uint64_t)vt.lastBytes)];
            if (vt.bytesPerDay > 0 && explained < vt.bytesPerDay) {
                double rest = vt.bytesPerDay - MAX(0, explained);
                [a print:@"The rows explain %@ a day of that. %@ a day grows in folders no row names.", MMBytes((uint64_t)MAX(0, explained)), MMBytes((uint64_t)rest)];
            }
        }
        if (swap >= 1024ull * 1024 * 1024) [a print:@"Swap holds %@ of the disk now. It comes back when memory does.", MMBytes(swap)];
        return MMExitOK;
    }
    if ([sub isEqualToString:@"show"]) {
        if (![a word:1].length) return [a usageError];
        NSArray *ts = [self targets:[a.words subarrayWithRange:NSMakeRange(1, a.words.count - 1)] args:a in:s];
        if (visible) ts = [ts filteredArrayUsingPredicate:visible];
        if (!ts.count) { [a error:@"minmacs: nothing matches %@", [a word:1] ?: @""]; return MMExitFailed; }
        if (a.json) { NSMutableArray *j = [NSMutableArray new]; for (MMFinding *f in ts) [j addObject:ItemJSON(f)]; [a printJSON:j]; return MMExitOK; }
        for (MMFinding *f in ts) {
            MMCardSpec *card = [self cardFor:f snapshot:s];   // pure: the card reads only the finding
            [a print:@"%@", card.title];
            [a print:@"%@ %@", card.statusWord, card.statusText];
            for (MMCardFact *x in card.facts) [a print:@"  %-10@ %@", x.label, x.value];
        }
        return MMExitOK;
    }
    if (![sub isEqualToString:@"list"]) return [a usageError];
    MMNNView *v = [self makeViewForFindings:fs];
    MMChromeCloneInventory *inventory = MMCLIChromeCloneInventory(s.facts.clutter);
    if (a.json) {
        NSMutableArray *items = [NSMutableArray new];
        for (MMFinding *f in fs) [items addObject:ItemJSON(f)];
        NSMutableDictionary *out = [@{@"expert": kExpert, @"items": items, @"growthLine": v.growthLine ?: @"",
                                      @"trashBytes": v.trashPermissionDenied ? NSNull.null : @(v.trashBytes),
                                      @"trashPermissionDenied": @(v.trashPermissionDenied)} mutableCopy];
        if (inventory) out[@"chromeClones"] = inventory.json;
        [a printJSON:out];
        return MMExitOK;
    }
    v.chromeCloneLine = inventory.line;
    v.disk = s.facts.diskAccount;
    MMMenuSpec *m = MMNNMenuFor(v, nil);
    [a print:@"Disk: %@ %@ · %@", m.headerBig, m.headerUnit, m.headerLine];
    if (m.summary.length) [a print:@"%@", m.summary];
    if (v.trashBytes) [a print:@"  %-24@ %@ on disk", @"Trash", MMBytes(v.trashBytes)];
    for (MMSectionSpec *sec in m.sections) {
        [a print:@"%@", sec.title];
        for (MMRowSpec *r in sec.rows) {
            NSString *database = [s finding:r.findingID].facts[@"databaseName"];
            [a print:@"  %-24@ %@", database ?: MMCut(r.name, 24), [r.facts componentsJoinedByString:@" · "]];
        }
    }
    return MMExitOK;
}

static BOOL ValidClean(MMArgs *a) {
    return a.words.count || [a has:@"--undo"] || [a has:@"--finished"] || [a has:@"--leftovers"];
}

- (int)cleanVerb:(MMArgs *)a {
    if (!ValidClean(a)) return [a usageError];
    if ([a has:@"--undo"]) {
        NSString *rid = [a word:0];
        NSArray *recs = [MMUndo.shared recent:kExpert limit:50];
        MMUndoRecord *r = nil;
        for (MMUndoRecord *x in recs) if (rid ? [x.rid isEqualToString:rid] : CleanCanUndo(x)) { r = x; break; }
        if (!r && rid) { [a error:@"minmacs: no clean record %@. See minmacs restore --list --expert noonoo.", rid]; return MMExitFailed; }
        if (!r) { [a error:@"minmacs: no clean to undo"]; return MMExitFailed; }
        // A dry run says what a real undo would refuse: a record restored already, failed, or keeping no way back.
        if (a.dryRun && !CleanCanUndo(r)) {
            NSString *word = r.state == MMUndoRestored ? @"restored" : r.state == MMUndoFailed ? @"failed" : r.state == MMUndoPending ? @"pending" : @"done";
            NSString *problem = [NSString stringWithFormat:@"its record is %@%@", word, r.state == MMUndoDone ? @" and keeps no way back" : @""];
            if (a.json) [a printJSON:@{@"rid": r.rid ?: @"", @"subject": r.subject ?: @"", @"dryRun": @YES, @"canUndo": @NO, @"problem": problem}];
            else [a print:@"would not undo %@: %@", r.subject, problem];
            return MMExitFailed;
        }
        if (a.dryRun) {
            if (a.json) [a printJSON:@{@"rid": r.rid ?: @"", @"subject": r.subject ?: @"", @"dryRun": @YES, @"canUndo": @YES, @"problem": NSNull.null}];
            else [a print:@"would undo %@, record %@", r.subject, r.rid];
            return MMExitOK;
        }
        int need = [a needsApp];
        if (need) return need;
        __block NSString *problem = nil;
        RunOffMain(^{ problem = [MMUndo.shared restore:r.rid]; });
        [self forgetUndo];
        if (problem) { [a error:@"minmacs: %@: %@", r.subject, problem]; return MMExitFailed; }
        if (a.json) [a printJSON:@{@"rid": r.rid, @"restored": @YES}]; else [a print:@"Put back %@", r.subject];
        return MMExitOK;
    }
    if ([a has:@"--command"]) return [self commandVerb:a];
    BOOL finished = [a has:@"--finished"], leftovers = [a has:@"--leftovers"];
    MMSnapshot *s = [self snapshotFor:a];
    NSArray<MMFinding *> *ts = [self targets:a.words args:a in:s];
    if (!ts.count && !a.words.count) {
        [a error:@"minmacs: %@ has nothing to clean", finished && leftovers ? @"finished projects and leftovers" : finished ? @"finished projects" : @"leftovers"];
        return MMExitFailed;
    }
    if (!ts.count) {
        // A path no finding names still gets the walls' answer, so a refusal always says why.
        NSString *p = [a word:0];
        NSString *why = p.length ? [self.catalog whyNot:[p hasPrefix:@"~"] ? p.stringByExpandingTildeInPath : p kind:nil] : nil;
        [a error:@"minmacs: nothing to clean matches %@%@", p ?: @"", why ? [@": " stringByAppendingString:why] : @""];
        return MMExitFailed;
    }
    if (a.dryRun) {
        // A kept target exits 1, as the real run would refuse it.
        NSMutableArray *j = [NSMutableArray new];
        NSInteger kept = 0;
        for (MMFinding *f in ts) {
            id<MMAction> act = [self actionFor:f step:MMStopTerm];
            __block NSString *why = nil;
            RunOffMain(^{ why = act ? [act recheck] : @"its row only reports it"; });
            NSString *keep = why ?: f.keepReasons.firstObject;
            NSString *line = keep ? [NSString stringWithFormat:@"keeps %@: %@", f.title, keep] : [act dryRun];
            kept += keep != nil;
            [j addObject:@{@"id": f.findingID, @"would": line, @"ok": @(keep == nil)}];
            if (!a.json) [a print:@"%@", line];
        }
        if (a.json) [a printJSON:j];
        return kept ? MMExitFailed : MMExitOK;
    }
    int need = [a needsApp];
    if (need) return need;
    NSMutableArray *results = [NSMutableArray new];
    NSInteger bad = 0;
    for (MMFinding *f in ts) {
        NSString *err = nil;
        MMUndoRecord *r = [self clean:f by:@"cli" error:&err];
        BOOL ok = r && r.state == MMUndoDone;
        bad += !ok;
        [results addObject:@{@"id": f.findingID, @"ok": @(ok), @"rid": r.rid ?: @"", @"problem": err ?: @"", @"freedBytes": @(r.freedBytes),
                             @"deleted": ok && r.deletedNow ? @YES : @NO, @"canRestore": ok && r.canRestore ? @YES : @NO}];
        if (!a.json) [a print:@"%@", !ok ? [NSString stringWithFormat:@"%@: %@", f.title, err ?: @"it failed"]
                                   : r.canRestore ? [NSString stringWithFormat:@"cleaned %@, undo with: minmacs clean --undo %@", f.title, r.rid]
                                                  : [NSString stringWithFormat:@"deleted %@. It cannot be brought back.", f.title]];
    }
    if (a.json) [a printJSON:results];
    [MMGraph.shared rebuild:@"noonoo.cli"];
    return bad ? MMExitFailed : MMExitOK;
}

/// clean <id|path|row> --command: the row's own cleanup command, for good. --dry-run runs only its dry-run form and
/// says what it would free. Without it the command runs in the app, by "cli", after the dry run.
- (int)commandVerb:(MMArgs *)a {
    MMSnapshot *s = [self snapshotFor:a];
    NSArray<MMFinding *> *ts = [self targets:a.words args:a in:s];
    if (!ts.count) { [a error:@"minmacs: nothing matches %@", [a word:0] ?: @""]; return MMExitFailed; }
    NSMutableArray *j = [NSMutableArray new];
    NSInteger bad = 0;
    if (a.dryRun) {
        for (MMFinding *f in ts) {
            MMClutterCommandAction *act = [self commandFor:f by:@"cli"];
            __block NSString *why = nil, *line = nil;
            RunOffMain(^{ why = act ? [act recheck] : @"its row names no command of its own"; if (!why) line = [act dryRun]; });
            NSDictionary *last = act.lastDryRun;
            NSString *text = why ? [NSString stringWithFormat:@"keeps %@: %@", f.title, why] : line;
            BOOL ok = why == nil && (!last || [last[@"exit"] intValue] == 0);
            bad += !ok;
            NSMutableDictionary *x = [@{@"id": f.findingID, @"would": text, @"ok": @(ok), @"undo": @NO, @"title": act.title ?: @""} mutableCopy];
            if (last) { x[@"wouldFree"] = last[@"wouldFree"]; x[@"dryRunExit"] = last[@"exit"]; x[@"dryRunOutput"] = last[@"output"]; }
            [j addObject:x];
            if (!a.json) [a print:@"%@", text];
        }
        if (a.json) [a printJSON:j];
        return bad ? MMExitFailed : MMExitOK;
    }
    int need = [a needsApp];
    if (need) return need;
    for (MMFinding *f in ts) {
        NSString *err = nil;
        MMUndoRecord *r = [self runCommand:f by:@"cli" error:&err];
        BOOL ok = r && r.state == MMUndoDone;
        bad += !ok;
        NSDictionary *p = r.payload ?: @{};
        [j addObject:@{@"id": f.findingID, @"ok": @(ok), @"rid": r.rid ?: @"", @"problem": err ?: @"", @"freedBytes": @(r.freedBytes),
                       @"exit": p[@"exit"] ?: @-1, @"sizeBefore": p[@"sizeBefore"] ?: @0, @"sizeAfter": p[@"sizeAfter"] ?: @0,
                       @"undo": @NO, @"undoWords": p[@"undo"] ?: @""}];
        if (!a.json) [a print:@"%@", ok ? [NSString stringWithFormat:@"ran %@ for %@, now %@. It cannot be undone.", f.facts[@"cleanup"], f.title,
                                                    MMBytes([p[@"sizeAfter"] unsignedLongLongValue])]
                                        : [NSString stringWithFormat:@"%@: %@", f.title, err ?: @"it failed"]];
    }
    if (a.json) [a printJSON:j];
    [MMGraph.shared rebuild:@"noonoo.cli"];
    return bad ? MMExitFailed : MMExitOK;
}

- (NSArray<MMVerbSpec *> *)verbs {
    __weak MMNooNooExpert *me = self;
    MMVerbSpec *clutter = [MMVerbSpec verb:@"clutter" usage:@"clutter [list | show <id|path> | trends | disk | check <path> | scan] [--json] [--dry-run]   the caches, build output and leftovers on disk, who owns each and what deleting it frees" mutates:NO
                                       run:^int(MMArgs *a) { return [me clutter:a]; }];
    // Issue #85. With no app it walks the roots for the checkouts and takes the git facts the cache holds, as the menu does.
    clutter.reads = MMVerbReadsCachedGit;
    // clean checks its usage first and asks for the app itself before each change, so a bare clean is a usage
    // error with no app too. Every run without --dry-run runs in the app.
    MMVerbSpec *clean = [MMVerbSpec verb:@"clean" usage:@"clean <id|path|row> ... [--command] | --finished | --leftovers | --undo [rid] [--json] [--dry-run]   removes clutter to the Trash with undo, or with --command runs the row's own cleanup, which cannot be undone" mutates:NO
                                     run:^int(MMArgs *a) { return [me cleanVerb:a]; }];
    clean.validate = ^BOOL(MMArgs *a) { return ValidClean(a); };
    clean.mutatingForms = @[@"!--dry-run"];
    return @[clutter, clean];
}

@end

#pragma mark - Policy

@implementation MMNNPolicyObject

/// On facts read now: the item is still listed and free, and no agent works in its project.
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    MMClutterItem *i = [MMNooNooExpert.shared itemFor:f facts:facts];
    if (!i) return @"it is gone from the last scan";
    if (i.state != MMClutterFree) return i.why ?: @"it is in use";
    if (i.kind.reportOnly) return i.kind.ownerSetting ?: @"its row only reports it";
    return AgentKeeps(i.ownerPath ?: f.ownerPath, facts, AgentRuns(facts));
}

- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }

/// Proactive takes finished projects and leftovers. Eager adds caches. A tool's cleanup runs only when you ask.
- (NSString *)modeKeeps:(MMFinding *)f mode:(MMMode)m review:(MMReview *)r {
    NSString *sec = f.facts[@"section"];
    if (MMClutterElevatedTemp(f.facts[@"kindID"])) return @"Temp cleanup runs only when you ask";
    if (f.proposal.reversibility == MMReversibleToolCommand) return @"A tool's own cleanup runs only when you ask";
    if ([sec isEqual:@"finished"] || [sec isEqual:@"leftovers"]) return nil;
    if (m == MMModeEager && [f.facts[@"class"] isEqual:@"cache"]) return nil;
    return m == MMModeEager ? @"Eager cleans finished projects, leftovers and caches only" : @"Proactive cleans finished projects and leftovers only";
}

@end

id<MMExpertPolicy> MMNNPolicy(void) {
    static MMNNPolicyObject *p; static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [MMNNPolicyObject new]; });
    return p;
}

#pragma mark - The rule

/// Decides every clutter finding from its owner's state and its row, so the model is never asked about clutter.
@implementation MMNNOwnerRule
- (NSString *)ruleID { return @"noonoo.owner-state"; }
- (MMVerdict *)decide:(MMFinding *)f facts:(MMFacts *)facts {
    if (![f.expert isEqualToString:kExpert]) return nil;
    MMVerdict *v = [MMVerdict new];
    v.findingID = f.findingID; v.fingerprint = f.fingerprint; v.decidedBy = self.ruleID;
    NSString *sec = f.facts[@"section"];
    if (f.keepReasons.count || !f.proposal) {
        v.kind = MMVerdictKeep; v.confidence = 0.95; v.reason = f.keepReasons.firstObject ?: @"its row only reports it";
    } else if ([sec isEqual:@"finished"]) {
        v.kind = MMVerdictGo; v.confidence = 0.95; v.reason = [@"its project is " stringByAppendingString:f.facts[@"ownerState"] ?: @"finished"];
    } else if ([sec isEqual:@"leftovers"]) {
        v.kind = MMVerdictGo; v.confidence = 0.9; v.reason = f.facts[@"why"] ?: @"nothing uses it";
    } else if ([f.facts[@"class"] isEqual:@"cache"]) {
        v.kind = MMVerdictGo; v.confidence = 0.7; v.reason = @"a cache its tool rebuilds";
    } else {
        v.kind = MMVerdictKeep; v.confidence = 0.9; v.reason = @"its project is still active";
    }
    v.word = [MMNooNooExpert.shared.words wordFor:v.kind];
    v.about = v.reason;
    return v;
}
@end
