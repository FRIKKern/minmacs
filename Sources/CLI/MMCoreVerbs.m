// Core's own verbs: version, help, status, net, work, review, investigate, tidy, where, restore, history, gains, mode,
// removal, self, device, unattended and quiet.
// Each reads the snapshot and the Store through Core. None samples, scans or asks the model on its own.
// Experts add hosts, apps and their other verbs through -[MMExpert verbs].
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#import "Core/MMStabilization.h"
#import "UI/MMFormat.h"
#import "UI/Window/MMWindowModel.h"
#import "Core/Runtime/MMWorker.h"

// From MMInvestigateCLI.m.
int MMInvestigateVerb(MMArgs *a);
int MMInvestigateToolsVerb(MMArgs *a);
// From MMHistoryCLI.m.
int MMHistoryVerb(MMArgs *a);
BOOL MMHistoryValid(MMArgs *a);
// From MMGainsCLI.m.
int MMGainsVerb(MMArgs *a);
BOOL MMGainsValid(MMArgs *a);
// From MMSelfCLI.m.
int MMSelfVerb(MMArgs *a);
BOOL MMSelfValid(MMArgs *a);
// From MMPerformanceCLI.m.
int MMPerformanceVerb(MMArgs *a);
BOOL MMPerformanceValid(MMArgs *a);
// From MMDeviceCLI.m: device and quiet.
NSArray<MMVerbSpec *> *MMDeviceVerbs(void);

#pragma mark - Words

/// The plain name status, review, tidy and restore --list print for an expert, so text names what it looks after, not an old app.
/// JSON keeps the expert's own name.
/// MMExpertPlainName in Core, or name for an expert with no plain name.
static NSString *PlainName(NSString *expertID, NSString *name) {
    NSString *p = expertID ? MMExpertPlainName(expertID) : nil;
    return p && ![p isEqualToString:expertID] ? p : name ?: expertID;
}

static NSString *Pad(NSString *s, NSUInteger n) {
    s = s ?: @"";
    return s.length >= n ? [s stringByAppendingString:@" "] : [s stringByPaddingToLength:n withString:@" " startingAtIndex:0];
}

static NSString *AgentStateWord(MMAgentState st) {
    switch (st) {
        case MMAgentWorking: return @"working";
        case MMAgentWaiting: return @"waiting";
        case MMAgentIdle: return @"idle";
        default: return @"unknown";
    }
}

static NSString *PlaceKindWord(MMPlaceKind k) {
    switch (k) {
        case MMPlaceCmux: return @"cmux";
        case MMPlaceTmux: return @"tmux";
        case MMPlaceTerminal: return @"terminal";
        case MMPlaceITerm: return @"iterm";
        case MMPlaceApp: return @"app";
        default: return @"unknown";
    }
}

static NSString *UndoStateWord(MMUndoState s) {
    switch (s) {
        case MMUndoPending: return @"pending";
        case MMUndoDone: return @"done";
        case MMUndoFailed: return @"failed";
        case MMUndoRestored: return @"restored";
    }
    return @"unknown";
}

static id Or(id v) { return v ?: NSNull.null; }

#pragma mark - JSON shapes

static NSDictionary *FindingJSON(MMFinding *f) {
    MMCost c = f.cost;
    NSMutableDictionary *j = [@{@"id": f.findingID ?: @"", @"expert": f.expert ?: @"", @"kind": f.kind ?: @"",
                                @"title": f.title ?: @"", @"kept": @(f.kept), @"keepReasons": f.keepReasons ?: @[],
                                // A size not measured yet is null with measured false, as a row of `performance --json` is.
                                @"ramBytes": @(c.ramBytes), @"diskFreed": f.unmeasured ? NSNull.null : @(c.diskFreed),
                                @"measured": f.unmeasured ? @NO : @YES} mutableCopy];
    if (c.cpuPercent >= 0) j[@"cpuPercent"] = @(round(c.cpuPercent * 10) / 10);
    if (f.path) j[@"path"] = f.path;
    if (f.owner) j[@"owner"] = f.owner.ownerID;
    if (f.proposal) j[@"proposal"] = f.proposal.verb ?: @"";
    if (f.facts.count) j[@"facts"] = MMJSONSafe(f.facts);
    return j;
}

static NSDictionary *WorkstreamJSON(MMWorkstream *w) {
    NSMutableDictionary *j = [NSMutableDictionary new];
    j[@"id"] = w.owner.ownerID ?: @"";
    j[@"name"] = w.owner.name ?: @"";
    j[@"path"] = Or(w.owner.path);
    j[@"agentState"] = AgentStateWord(w.agentState);
    if (w.session) j[@"session"] = @{@"agent": Or(w.session.agent), @"id": Or(w.session.sessionID), @"title": Or(w.session.title),
                                     @"cwd": Or(w.session.cwd), @"branch": Or(w.session.branch), @"pid": @(w.session.pid),
                                     @"liveStatus": Or(w.session.liveStatus)};
    if (w.agent) j[@"agent"] = @{@"harness": Or(w.agent.harnessID), @"pid": @(w.agent.key.pid), @"state": AgentStateWord(w.agent.state),
                                 @"why": Or(w.agent.why)};
    if (w.worktree) j[@"worktree"] = @{@"path": Or(w.worktree.path), @"repo": Or(w.worktree.repo), @"branch": Or(w.worktree.branch)};
    NSMutableArray *fs = [NSMutableArray new];
    for (MMFinding *f in w.findings) [fs addObject:FindingJSON(f)];
    j[@"findings"] = fs;
    return j;
}

static NSDictionary *RecordJSON(MMUndoRecord *r) {
    NSMutableDictionary *row = [@{@"rid": r.rid ?: @"", @"expert": Or(r.expert), @"kind": Or(r.kind), @"subject": Or(r.subject), @"why": Or(r.why),
             @"by": Or(r.by), @"state": UndoStateWord(r.state), @"at": Or(r.at), @"canRestore": @(r.canRestore),
             @"freedBytes": @(r.freedBytes), @"error": Or(r.error),
             // Where its thing went, Core/Act/MMRemoval.h, with the choice it ran under: "trash" now, and "smart" or
             // "delete" in a record an older MinMacs wrote. null for a stop, a quit or a record older than that.
             @"deleted": @(r.deletedNow), @"removal": Or([r.payload[@"removal"] isKindOfClass:NSDictionary.class] ? r.payload[@"removal"] : nil)} mutableCopy];
    row[@"restartState"] = r.restartState;
    row[@"restartGroup"] = r.restartGroup;
    row[@"restartProblem"] = MMRecordString(r.payload, @"restartProblem");
    return row;
}

#pragma mark - Expert arguments

/// The experts a verb's first word names, or every expert when it names none. nil when the word names no expert.
static NSArray<id<MMExpert>> *ExpertsFrom(NSString *word) {
    if (!word.length) return MMExperts();
    NSString *w = word.lowercaseString;
    NSString *legacy = MMLegacyNames()[w];
    for (id<MMExpert> e in MMExperts())
        if ([e.expertID isEqualToString:w] || [e.name.lowercaseString isEqualToString:w] || [e.expertID isEqualToString:legacy]) return @[e];
    return nil;
}

// The ids a word may name, for the error a word that names none gets.
static NSString *ExpertIDs(void) {
    return [[MMExperts() valueForKey:@"expertID"] componentsJoinedByString:@", "];
}

#pragma mark - The verbs

static int Version(MMArgs *a) {
    if (a.json) { [a printJSON:@{@"version": @MM_VERSION, @"phase": MMPhase}]; return 0; }
    [a print:@"MinMacs %s, %@", MM_VERSION, MMPhase];
    return 0;
}

/// A verb an expert keeps from its standalone 1.x app, such as LocoHost's list. Its usage starts with the old name.
static BOOL IsLegacyVerb(id<MMExpert> e, MMVerbSpec *v) {
    NSString *old = [e respondsToSelector:@selector(legacyName)] ? e.legacyName : nil;
    return old.length && [v.usage hasPrefix:[old stringByAppendingString:@" "]];
}

/// The verbs help lists for program, by section. minmacs lists the verbs `minmacs <verb>` runs: Core's, then each
/// expert's 2.0 verbs that no Core verb of the same name hides. A legacy name such as locohost lists its expert's
/// verbs first, the 1.x ones too, then the rest it runs.
static NSArray<NSArray *> *HelpSections(NSString *program) {
    NSMutableArray *sections = [NSMutableArray new];
    NSMutableSet *shown = [NSMutableSet new];
    void (^add)(id<MMExpert>, NSArray<MMVerbSpec *> *, BOOL (^)(MMVerbSpec *)) = ^(id<MMExpert> e, NSArray *verbs, BOOL (^keep)(MMVerbSpec *)) {
        NSMutableArray *out = [NSMutableArray new];
        for (MMVerbSpec *v in verbs) {
            if ([v.verb hasPrefix:@"_"] || [shown containsObject:v.verb] || !keep(v)) continue;
            // Only the spec this program runs for the word, so a verb is never listed under a name that runs another.
            // An expert may make its specs again on each call, so the usage says which one runs.
            MMVerbSpec *runs = MMFindVerb(program, v.verb);
            if (runs != v && ![runs.usage isEqualToString:v.usage]) continue;
            [shown addObject:v.verb];
            [out addObject:v];
        }
        // Each section holds its title, its verbs and its expert ID, which text help maps to the plain name.
        if (out.count) [sections addObject:@[e.name ?: @"", out, e.expertID ?: @""]];
    };
    id<MMExpert> own = nil;
    for (id<MMExpert> e in MMExperts())
        if ([e respondsToSelector:@selector(legacyName)] && [e.legacyName.lowercaseString isEqualToString:program]) own = e;
    if (own) add(own, [own verbs], ^BOOL(MMVerbSpec *v) { return YES; });
    add(nil, [MMCoreVerbs() arrayByAddingObjectsFromArray:MMAddedVerbs()], ^BOOL(MMVerbSpec *v) { return YES; });
    for (id<MMExpert> e in MMExperts()) {
        if (e == own) continue;
        add(e, [e verbs], ^BOOL(MMVerbSpec *v) { return !IsLegacyVerb(e, v); });
    }
    return sections;
}

static int Help(MMArgs *a) {
    NSString *program = a.program ?: @"minmacs";
    NSArray *sections = HelpSections(program);
    if (a.json) {
        NSMutableArray *v = [NSMutableArray new];
        for (NSArray *sec in sections) for (MMVerbSpec *s in sec[1])
            [v addObject:@{@"verb": s.verb, @"usage": s.usage ?: s.verb, @"mutates": @((BOOL)(s.mutates || s.mutatingForms.count > 0)),
                           @"mutatingForms": s.mutates ? @[] : s.mutatingForms ?: @[], @"section": [sec[0] length] ? sec[0] : @"MinMacs"}];
        [a printJSON:@{@"program": program, @"verbs": v}];
        return 0;
    }
    [a print:@"usage: %@ <verb> [--json] [--dry-run]", program];
    for (NSArray *sec in sections) {
        if ([sec[0] length]) [a print:@"%@", PlainName([sec[2] length] ? sec[2] : nil, sec[0])];
        for (MMVerbSpec *s in sec[1]) [a print:@"  %@", s.usage];
    }
    return 0;
}

static int Walk(MMArgs *a) { return MMWorkerChildMain(); }

/// One expert's line: its header as the menu shows it, its badge and its state.
static NSDictionary *ExpertStatus(id<MMExpert> e, MMSnapshot *s) {
    __block MMMenuSpec *m; __block NSString *badge, *state; __block BOOL empty;
    MMOnMain(^{ m = [e menuFor:s]; badge = [e badgeFor:s]; state = [e accessibilityStateFor:s]; empty = [e fieldEmptyIn:s]; });
    NSString *head = [@[m.headerBig ?: @"", m.headerUnit ?: @""] componentsJoinedByString:@" "];
    head = [head stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return @{@"expert": e.expertID, @"name": e.name ?: e.expertID, @"header": head, @"line": Or(m.headerLine),
             @"summary": Or(m.summary), @"badge": Or(badge), @"state": Or(state), @"fieldEmpty": @(empty),
             @"iconVisible": @(MMIconVisible(e.expertID)), @"mode": MMModeName(MMModeFor(e.expertID)),
             @"findings": @([s findingsFor:e.expertID].count)};
}

/// The whole Mac's network and the home volume from one power sheet, for status --json and net --json.
static NSDictionary *MacNet(MMPower *p) {
    return @{@"net": p.net ? [p.net json] : NSNull.null,
             @"volume": @{@"freeBytes": @(p.diskFree), @"totalBytes": @(p.diskTotal)}};
}

static int Status(MMArgs *a) {
    MMSnapshot *s = a.snapshot;
    NSArray<NSDictionary *> *unreadableRoots = MMRepoIndex.shared.unreadableRoots;
    NSNumber *free = s.facts.power.dataVolumeFreeBytes;
    NSString *warning = free && free.unsignedLongLongValue < 10000000000ULL
        ? [NSString stringWithFormat:@"Only %@ free on the data volume (under 10 GB).", MMBytes(free.unsignedLongLongValue)] : nil;
    NSMutableArray *experts = [NSMutableArray new];
    for (id<MMExpert> e in MMExperts()) [experts addObject:ExpertStatus(e, s)];
    NSDictionary *j = @{@"version": @MM_VERSION, @"app": @(a.inApp), @"generation": @(s.generation),
                        @"workingAgents": @([s workingAgents]), @"workstreams": @(s.workstreams.count), @"experts": experts};
    if (a.json) {
        NSMutableDictionary *full = [j mutableCopy];
        [full addEntriesFromDictionary:MacNet(s.facts.power)];
        full[@"warnings"] = warning ? @[warning] : @[];
        full[@"unreadableWorktreeRoots"] = unreadableRoots;
        full[@"disk"] = s.facts.diskAccount.json ?: NSNull.null;
        [a printJSON:full];
        return 0;
    }
    [a print:@"MinMacs %s, %@", MM_VERSION, a.inApp ? @"app running" : @"no app running, read cold"];
    if (warning) [a print:@"Warning: %@", warning];
    if (!experts.count) [a print:@"No experts are registered."];
    for (NSDictionary *x in experts) {
        NSMutableArray *parts = [NSMutableArray new];
        if ([x[@"header"] length]) [parts addObject:x[@"header"]];
        if (x[@"line"] != NSNull.null && [x[@"line"] length]) [parts addObject:x[@"line"]];
        if (x[@"badge"] != NSNull.null) [parts addObject:[NSString stringWithFormat:@"%@ to act on", x[@"badge"]]];
        if (![x[@"iconVisible"] boolValue]) [parts addObject:@"icon hidden"];
        [a print:@"%@%@", Pad(PlainName(x[@"expert"], x[@"name"]), 12), parts.count ? [parts componentsJoinedByString:@", "] : @"nothing found"];
        // The account behind Noo-Noo's header, in the menu's own words.
        if ([x[@"expert"] isEqualToString:@"noonoo"] && s.facts.diskAccount.words) [a print:@"  %@", s.facts.diskAccount.words];
        if ([x[@"expert"] isEqualToString:@"workforest"])
            for (NSDictionary *root in unreadableRoots) [a print:@"  %@", MMUnreadableWorktreeRootWords(root)];
    }
    return 0;
}

#pragma mark - Wrap Up

/// Runs block off the main thread and waits. A cold CLI runs its verb on main, where fresh facts are never read.
static void OffMain(dispatch_block_t block) {
    if (!NSThread.isMainThread) { block(); return; }
    dispatch_group_t g = dispatch_group_create();
    dispatch_group_async(g, MMQueue(@"core", @"wrapup", QOS_CLASS_USER_INITIATED), block);
    dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
}

/// The worktree a Wrap Up id names: a WorkForest finding id, an owner id such as workstream:/path, or a path.
static NSString *WrapUpPath(NSString *key, MMArgs *a, MMSnapshot *s) {
    for (NSString *prefix in @[@"workforest:worktree:", @"core:workstream:", @"workstream:", @"worktree:"])
        if ([key hasPrefix:prefix]) return [key substringFromIndex:prefix.length];
    MMFinding *f = [s finding:key];
    if (f.path.length) return f.path;
    NSString *path = key.isAbsolutePath ? key : [a.cwd ?: NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:key];
    return path.stringByStandardizingPath;
}

static NSString *Bytes(uint64_t n) { return [NSByteCountFormatter stringFromByteCount:(long long)n countStyle:NSByteCountFormatterCountStyleFile]; }

#pragma mark - Net

/// Bytes in figures, so nothing reads "Zero KB".
static NSString *Figures(uint64_t n) {
    NSByteCountFormatter *f = [NSByteCountFormatter new];
    f.countStyle = NSByteCountFormatterCountStyleFile;
    f.allowsNonnumericFormatting = NO;
    return [f stringFromByteCount:(long long)n];
}

static NSString *PerSecond(double r) { return r < 0 ? @"unknown" : [Figures((uint64_t)llround(r)) stringByAppendingString:@"/s"]; }

static NSString *KindWord(MMNetKind k) {
    switch (k) {
        case MMNetKindWiFi: return @"Wi-Fi";
        case MMNetKindEthernet: return @"Ethernet";
        case MMNetKindPhone: return @"a phone";
        case MMNetKindTunnel: return @"a VPN tunnel";
        default: return @"another interface";
    }
}

/// The whole Mac's network and the home volume, from the last Senses pass, which may be newer than the snapshot's.
/// A cold run has one pass, so it takes a second one a second later for the rate.
static int Net(MMArgs *a) {
    MMPower *p = MMSenses.shared.power ?: a.snapshot.facts.power;
    if (!a.inApp && p.net.inPerSecond < 0) {
        usleep(1000 * 1000);
        (void)[MMSenses.shared sampleNow];
        p = MMSenses.shared.power ?: p;
    }
    if (a.json) { [a printJSON:MacNet(p)]; return 0; }
    MMNet *n = p.net;
    if (!n) [a print:@"No network reading yet."];
    else {
        if (n.online) [a print:@"Online over %@, %@", KindWord(n.kind), n.primaryInterface];
        else [a print:@"Offline: no primary route"];
        [a print:@"Down %@, up %@%@", PerSecond(n.inPerSecond), PerSecond(n.outPerSecond),
                 n.rateSeconds > 0 ? [NSString stringWithFormat:@" over %.1f s", n.rateSeconds] : @""];
        [a print:@"Since boot %@ in, %@ out", Figures(n.bytesIn), Figures(n.bytesOut)];
        if (n.tunnelBytesIn || n.tunnelBytesOut)
            [a print:@"Tunnels, counted apart: %@ in, %@ out, down %@, up %@", Figures(n.tunnelBytesIn), Figures(n.tunnelBytesOut),
                     PerSecond(n.tunnelInPerSecond), PerSecond(n.tunnelOutPerSecond)];
    }
    if (p.diskTotal) [a print:@"Home volume %@ free of %@", Figures(p.diskFree), Figures(p.diskTotal)];
    return 0;
}

static int WrapUp(MMArgs *a) {
    NSString *key = [a word:1];
    if (!key.length || a.words.count != 2) return [a usageError];
    if (!a.dryRun) { int r = [a needsApp]; if (r) return r; }
    MMSnapshot *s = a.snapshot;
    NSString *path = WrapUpPath(key, a, s);
    MMWrapUpPlan *plan = MMWrapUpPlanFor(path, s);
    __block MMUndoRecord *rec = nil;
    __block NSString *err = nil;
    __block NSDictionary *planJSON = nil;
    // The check reads fresh facts, and the run writes the record and runs each part. Neither runs on main.
    OffMain(^{
        // The fresh check decides, so a size the snapshot had not walked yet does not keep a worktree here.
        // MMRunWrapUp runs the same check before it starts anything.
        if (!plan.subject.whyNot) {
            if (a.dryRun) (void)MMWrapUpCheck(plan);
            else rec = MMRunWrapUp(plan, @"cli", &err);
        }
        planJSON = [plan json:a.dryRun || !rec];
    });
    NSString *name = plan.subject.path.lastPathComponent ?: path.lastPathComponent;
    NSMutableDictionary *j = [planJSON mutableCopy];
    j[@"dryRun"] = @(a.dryRun);
    if (rec) {
        j[@"rid"] = rec.rid;
        j[@"state"] = UndoStateWord(rec.state);
        j[@"error"] = Or(rec.error);
        // What the run freed is the record's own count, a reading whatever the plan knew before.
        j[@"freedBytes"] = @(rec.freedBytes);
        j[@"freedBytesPartial"] = @NO;
        if (rec.payload[@"failedPart"]) j[@"failedPart"] = rec.payload[@"failedPart"];
        NSMutableArray *records = [NSMutableArray new];
        for (MMUndoRecord *r in [MMUndo.shared recent:nil limit:500]) if ([r.parentRid isEqualToString:rec.rid]) [records insertObject:RecordJSON(r) atIndex:0];
        j[@"records"] = records;
    } else if (err) j[@"error"] = err;
    int status = plan.whyNot || (!a.dryRun && (!rec || rec.state != MMUndoDone)) ? MMExitFailed : 0;
    if (a.json) { [a printJSON:j]; return status; }
    if (plan.whyNot && !rec) {
        [a print:@"Wrap Up %@ cannot run: %@.", name, plan.whyNot];
        for (MMWrapUpPart *p in plan.parts) if (p.whyNot) [a print:@"  %@%@: %@", Pad(MMWrapUpStepName(p.step), 10), p.title, p.whyNot];
        return status;
    }
    if (a.dryRun) {
        // A part not measured yet has no number: the sum is that much or more, or with nothing measured it has none.
        uint64_t freed = plan.freedBytes;
        NSString *back = MMWindowBackText(Bytes(freed), freed == 0, plan.freedPartial);
        NSString *parts = MMPlural((NSInteger)plan.parts.count, @"part");
        [a print:plan.freedPartial && !freed ? @"Wrap Up %@ would run %@, disk back %@:" : @"Wrap Up %@ would run %@ and free %@:",
                 name, parts, back];
        for (NSDictionary *p in j[@"parts"])
            [a print:@"  %@%@%@", Pad(p[@"step"], 10), p[@"title"], p[@"dryRun"] != NSNull.null ? [@": " stringByAppendingString:p[@"dryRun"]] : @""];
        [a print:@"Dry run. Nothing was changed."];
        return status;
    }
    if (rec.state == MMUndoDone) [a print:@"Wrapped up %@ in %@. minmacs restore %@ takes it all back.", name, MMPlural((NSInteger)plan.parts.count, @"part"), rec.rid];
    else [a print:@"Wrap Up %@ %@. minmacs restore %@ takes back the parts that ran.", name, rec.error ?: err ?: @"failed", rec.rid];
    return status;
}

static int Work(MMArgs *a) {
    if ([[a word:0] isEqualToString:@"wrap-up"]) return WrapUp(a);
    if (a.words.count > 1) return [a usageError];
    MMSnapshot *s = a.snapshot;
    if ([a has:@"--here"] || a.words.count) {
        NSString *path = [a word:0] ?: a.cwd;
        if (![path isAbsolutePath]) path = [a.cwd stringByAppendingPathComponent:path];
        path = path.stringByStandardizingPath;
        // A workstream's folder is known as its root gave it and as the kernel names it, with every link resolved.
        // The path typed here can be a third way to the same folder, so it is resolved first.
        char real[PATH_MAX];
        MMWorkstream *w = (realpath(path.fileSystemRepresentation, real) ? [s workstreamAt:@(real)] : nil) ?: [s workstreamAt:path];
        if (a.json) { [a printJSON:@{@"path": path, @"workstream": w ? WorkstreamJSON(w) : NSNull.null}]; return 0; }
        if (!w) { [a print:@"No workstream holds %@.", path]; return 0; }
        NSDictionary *j = WorkstreamJSON(w);
        [a print:@"%@, agent %@", j[@"name"], j[@"agentState"]];
        for (NSDictionary *f in j[@"findings"]) [a print:@"  %@%@", Pad(PlainName(f[@"expert"], nil), 11), f[@"title"]];
        return 0;
    }
    NSMutableArray *all = [NSMutableArray new];
    for (MMWorkstream *w in s.workstreams) [all addObject:WorkstreamJSON(w)];
    if (a.json) { [a printJSON:@{@"workingAgents": @([s workingAgents]), @"workstreams": all}]; return 0; }
    if (!all.count) { [a print:@"No workstreams."]; return 0; }
    for (NSDictionary *j in all) {
        NSUInteger n = [j[@"findings"] count];
        [a print:@"%@%@%@", Pad(j[@"name"], 24), Pad(j[@"agentState"], 9), n ? [NSString stringWithFormat:@"%lu found", (unsigned long)n] : @""];
    }
    [a print:@"%@, %@ working", MMPlural((NSInteger)all.count, @"workstream"), MMPlural([s workingAgents], @"agent")];
    return 0;
}

static BOOL ValidExpert(MMArgs *a) {
    if (a.words.count > 1) return NO;
    if (ExpertsFrom([a word:0])) return YES;
    [a error:@"no expert named %@; the experts are %@", [a word:0], ExpertIDs()];
    return NO;
}

static BOOL ReviewValid(MMArgs *a) {
    if (!MMModelExecutionAllowed() && [a.words isEqual:@[@"-h"]]) return YES;
    if (!ValidExpert(a)) return NO;
    if (![a has:@"--model"] || [MMReviewModelNames() containsObject:[a option:@"--model"].lowercaseString ?: @""]) return YES;
    [a error:@"the models are %@", [MMReviewModelNames() componentsJoinedByString:@", "]];
    return NO;
}

static int ShowReviews(MMArgs *a, NSArray<id<MMExpert>> *experts, MMSnapshot *s);

int MMReadOnlyReview(MMArgs *a, NSString *expert) {
    if ([a has:@"--help"] || [a.words containsObject:@"-h"]) {
        [a print:@"usage: %@ %@\nDuring M0 use --last, --list or --status to read saved reviews, or --dry-run to preview.", a.program, a.usage];
        return 0;
    }
    NSArray<id<MMExpert>> *experts = ExpertsFrom(expert);
    if (a.dryRun) {
        if ([a.program isEqual:@"minmacs"] && [a.verb isEqual:@"review"] && [a has:@"--model"]) {
            NSString *model = [a option:@"--model"].lowercaseString;
            if (a.json) [a printJSON:@{@"model": model, @"dryRun": @YES}];
            else [a print:@"Reviews would ask %@. Dry run. Nothing was changed.", model];
            return 0;
        }
        if (a.json) { [a printJSON:@{@"wouldStart": [experts valueForKey:@"expertID"], @"dryRun": @YES}]; return 0; }
        for (id<MMExpert> e in experts) [a print:@"Would start a review for %@. Dry run. Nothing was changed.", PlainName(e.expertID, e.name)];
        return 0;
    }
    return ShowReviews(a, experts, MMGraph.shared.latest);
}

static int Review(MMArgs *a) {
    if (!ReviewValid(a)) return [a usageError];
    if (!MMModelExecutionAllowed()) { [a error:@"%@", MMM0ReadOnlyReason]; return MMExitNeedsApp; }
    NSArray<id<MMExpert>> *experts = ExpertsFrom([a word:0]);
    if (a.dryRun && ([a has:@"--model"] || [a has:@"--now"])) return MMReadOnlyReview(a, [a word:0]);
    // The model every review asks, the pref review.model. A pref, as mode and removal are, so it needs no app.
    if ([a has:@"--model"]) {
        NSString *model = [a option:@"--model"].lowercaseString;
        MMSetSetting(MMReviewModelKey, model, @"cli");
        if (a.json) [a printJSON:@{@"model": model, @"dryRun": @NO}];
        else [a print:@"Reviews ask %@.", model];
        return 0;
    }
    if ([a has:@"--now"]) {
        int r = [a needsApp];
        if (r) return r;
        if (!MMReviewPriced(MMPrefString(MMReviewModelKey, @"auto")) || ![MMBudget.shared allows:@"manual"]) {
            [a error:@"Review unavailable. Check the model price and daily budget."];
            return MMExitFailed;
        }
        for (id<MMExpert> e in experts) [MMReviewBroker.shared wake:@"manual" expert:e.expertID];
        if (a.json) { [a printJSON:@{@"started": [experts valueForKey:@"expertID"]}]; return 0; }
        for (id<MMExpert> e in experts) [a print:@"Review started for %@.", PlainName(e.expertID, e.name)];
        return 0;
    }
    return ShowReviews(a, experts, a.snapshot);
}

static int ShowReviews(MMArgs *a, NSArray<id<MMExpert>> *experts, MMSnapshot *s) {
    // Opening the log for the first time would create it even for a query.
    BOOL hasLog = [NSFileManager.defaultManager fileExistsAtPath:[MMSupportDir() stringByAppendingPathComponent:@"minmacs.sqlite"]];
    NSMutableArray *out = [NSMutableArray new];
    for (id<MMExpert> e in experts) {
        MMReview *r = [s reviewFor:e.expertID] ?: (hasLog ? [MMReview lastFor:e.expertID] : nil);
        NSMutableDictionary *j = [@{@"expert": e.expertID, @"name": e.name ?: e.expertID} mutableCopy];
        if (r) {
            NSMutableDictionary *counts = [NSMutableDictionary new];
            MMVerdictWords *words = e.words;
            for (MMVerdict *v in r.verdicts.allValues) {
                NSString *w = v.word ?: [words wordFor:v.kind] ?: @"unsure";
                counts[w] = @([counts[w] integerValue] + 1);
            }
            [j addEntriesFromDictionary:@{@"at": Or(r.at), @"trigger": Or(r.trigger), @"summary": Or(r.summary), @"error": Or(r.error),
                                          @"mode": MMModeName((MMMode)r.mode), @"verdicts": counts}];
        }
        [out addObject:j];
    }
    if (a.json) { [a printJSON:@{@"reviews": out}]; return 0; }
    for (NSDictionary *j in out) {
        if (!j[@"at"]) { [a print:@"%@no review yet", Pad(PlainName(j[@"expert"], j[@"name"]), 12)]; continue; }
        NSString *when = j[@"at"] == NSNull.null ? @"" : [NSDateFormatter localizedStringFromDate:j[@"at"] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
        NSMutableArray *c = [NSMutableArray new];
        for (NSString *k in [[j[@"verdicts"] allKeys] sortedArrayUsingSelector:@selector(compare:)]) [c addObject:[NSString stringWithFormat:@"%@ %@", j[@"verdicts"][k], k]];
        [a print:@"%@%@, %@%@", Pad(PlainName(j[@"expert"], j[@"name"]), 12), when, j[@"mode"], c.count ? [@", " stringByAppendingString:[c componentsJoinedByString:@", "]] : @""];
        if (j[@"summary"] != NSNull.null && [j[@"summary"] length]) [a print:@"  %@", j[@"summary"]];
        if (j[@"error"] != NSNull.null && [j[@"error"] length]) [a print:@"  The review failed: %@", j[@"error"]];
    }
    return 0;
}

static BOOL TidyValid(MMArgs *a) {
    if (!ValidExpert(a)) return NO;
    if (![a has:@"--mode"] || MMModeFrom([a option:@"--mode"]) >= 0) return YES;
    [a error:@"modes are idle, proactive and eager"];
    return NO;
}

static int Tidy(MMArgs *a) {
    if (!TidyValid(a)) return [a usageError];
    NSArray<id<MMExpert>> *experts = ExpertsFrom([a word:0]);
    NSInteger forced = [a option:@"--mode"] ? MMModeFrom([a option:@"--mode"]) : -2;
    // Its words are checked first, so a wrong expert or mode is named even with no app; only then is the app needed.
    if (!a.dryRun) { int r = [a needsApp]; if (r) return r; }
    MMSnapshot *s = a.snapshot;
    NSMutableArray *out = [NSMutableArray new];
    int status = 0;
    for (id<MMExpert> e in experts) {
        MMMode mode = forced >= 0 ? (MMMode)forced : MMModeFor(e.expertID);
        MMReview *r = [s reviewFor:e.expertID];
        id<MMExpertPolicy> policy = [e policy];
        NSArray<MMPlanEntry *> *plan = MMPlan([s findingsFor:e.expertID], s.facts, r, mode, policy);
        NSMutableArray *entries = [NSMutableArray new];
        for (MMPlanEntry *p in plan) {
            NSMutableDictionary *j = [@{@"finding": p.finding.findingID ?: @"", @"title": p.finding.title ?: @"", @"act": @(p.act),
                                        @"why": Or(p.why), @"verb": Or(p.finding.proposal.verb)} mutableCopy];
            if (p.act) {
                id<MMAction> action = [e actionFor:p.finding step:MMStopTerm];
                if (!action) { j[@"act"] = @NO; j[@"why"] = @"no action for it"; }
                else if (a.dryRun) j[@"dryRun"] = Or([action dryRun]);
                else {
                    NSString *err = nil;
                    MMUndoRecord *rec = MMRunAction(action, policy, r, @"cli", p.why, &err);
                    j[@"done"] = rec && rec.state == MMUndoDone ? @YES : @NO;
                    if (rec) j[@"rid"] = rec.rid;
                    if (err || rec.error) j[@"error"] = err ?: rec.error;
                    if (![j[@"done"] boolValue]) status = MMExitFailed;
                }
            }
            [entries addObject:j];
        }
        [out addObject:@{@"expert": e.expertID, @"name": e.name ?: e.expertID, @"mode": MMModeName(mode), @"entries": entries}];
    }
    if (a.json) { [a printJSON:@{@"dryRun": @(a.dryRun), @"experts": out}]; return status; }
    for (NSDictionary *x in out) {
        NSArray *acts = [x[@"entries"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"act == YES"]];
        [a print:@"%@, %@: %lu to act on, %lu stay", PlainName(x[@"expert"], x[@"name"]), x[@"mode"], (unsigned long)acts.count,
                 (unsigned long)([x[@"entries"] count] - acts.count)];
        for (NSDictionary *j in x[@"entries"]) {
            NSString *word = [j[@"act"] boolValue] ? (j[@"verb"] != NSNull.null ? j[@"verb"] : @"act") : @"stays";
            NSString *tail = j[@"error"] ?: (j[@"dryRun"] != nil && j[@"dryRun"] != NSNull.null ? j[@"dryRun"] : (j[@"why"] != NSNull.null ? j[@"why"] : @""));
            if (j[@"done"]) word = [j[@"done"] boolValue] ? @"done" : @"failed";
            [a print:@"  %@%@%@", Pad(word, 8), Pad(j[@"title"], 28), tail];
        }
    }
    if (a.dryRun) [a print:@"Dry run. Nothing was changed."];
    return status;
}

/// The pid that listens on port in the sample, or 0.
static pid_t ListenerOn(MMSample *s, NSInteger port) {
    if (![s respondsToSelector:@selector(sockets:)]) return 0;
    NSUInteger n = 0;
    const MMSocket *socks = [s sockets:&n];
    for (NSUInteger i = 0; i < n; i++) if (socks[i].state == MMSocketListen && socks[i].localPort == port) return socks[i].pid;
    return 0;
}

static BOOL WhereTarget(MMArgs *a, NSInteger *portOut, pid_t *pidOut) {
    NSString *w = [a word:0];
    NSString *portArg = [a option:@"--port"];
    if (a.words.count > 1 || (portArg && w)) return NO;
    if (!portArg && [w hasPrefix:@":"]) portArg = [w substringFromIndex:1];
    // The whole value is the number: '1x' or '3000x' is refused, not read as 1 or 3000.
    NSScanner *sc = [NSScanner scannerWithString:(portArg ?: w) ?: @""];
    sc.charactersToBeSkipped = nil;
    NSInteger n = 0;
    if (![sc scanInteger:&n] || !sc.isAtEnd) return NO;
    NSInteger port = portArg ? n : 0;
    pid_t pid = (portArg || n > INT_MAX) ? 0 : (pid_t)n;
    if ((portArg && (port <= 0 || port > 65535)) || (!portArg && pid <= 0)) return NO;
    if (portOut) *portOut = port;
    if (pidOut) *pidOut = pid;
    return YES;
}

static int Where(MMArgs *a) {
    NSInteger port;
    pid_t pid;
    if (!WhereTarget(a, &port, &pid)) return [a usageError];
    MMSample *s = a.snapshot.facts.sample;
    if (port) {
        pid = ListenerOn(s, port);
        if (!pid) {
            if (a.json) [a printJSON:@{@"port": @(port), @"pid": NSNull.null}]; else [a print:@"Nothing of yours listens on :%ld.", (long)port];
            return MMExitFailed;
        }
    }
    MMProc *p = [s respondsToSelector:@selector(proc:)] ? [s proc:pid] : nil;
    if (!p) {
        if (a.json) [a printJSON:@{@"pid": @(pid), @"running": @NO}]; else [a print:@"No process %d runs.", pid];
        return MMExitFailed;
    }
    MMPlace *place = MMWhereIs(p.key, s, YES);
    NSMutableDictionary *j = [@{@"pid": @(pid), @"running": @YES, @"name": Or(p.name), @"kind": PlaceKindWord(place.kind),
                                @"app": Or(place.app), @"label": Or(place.label), @"tab": Or(place.tab), @"tty": Or(place.tty),
                                @"target": Or(place.target)} mutableCopy];
    if (port) j[@"port"] = @(port);
    // A dry run moves no focus, but says where --go would have gone, so it shows --go was understood.
    BOOL wouldGo = [a has:@"--go"] && a.dryRun && place;
    if (wouldGo) { j[@"wouldGo"] = @YES; j[@"dryRun"] = @YES; }
    if ([a has:@"--go"] && !a.dryRun && place) {
        BOOL went = NO; NSString *err = nil;
        // MMGoTo can block for seconds. A verb runs off main in the app, on core.sock's queue, so it runs right here.
        NSString *e = nil; went = MMGoTo(place, &e); err = e;
        j[@"went"] = @(went);
        if (err) j[@"error"] = err;
    }
    if (a.json) { [a printJSON:j]; return 0; }
    [a print:@"%@%d %@, %@", port ? [NSString stringWithFormat:@":%ld, pid ", (long)port] : @"pid ", pid, p.name,
             place.label.length ? place.label : @"no terminal or app found"];
    if (j[@"error"]) [a print:@"Could not go there: %@", j[@"error"]];
    if (wouldGo) [a print:@"Would go to %@. Dry run. Nothing was changed.", place.label.length ? place.label : @"its terminal or app"];
    return 0;
}

static BOOL RestorableAction(MMUndoRecord *r) {
    return (r.state == MMUndoDone || r.state == MMUndoPending) && r.canRestore;
}

static NSString *RestoreExpert(MMArgs *a) {
    NSString *w = [a option:@"--expert"].lowercaseString;
    return (w.length ? ExpertsFrom(w).firstObject.expertID : nil) ?: MMLegacyNames()[w] ?: ([w isEqual:@"core"] || [w isEqual:@"minmacs"] ? w : nil);
}

// integerValue accepts a prefix such as the 5 in "5x". Check the entire word before IPC.
static NSInteger RestoreLimit(MMArgs *a) {
    if (![a has:@"--limit"]) return 20;
    NSScanner *sc = [NSScanner scannerWithString:[a option:@"--limit"] ?: @""];
    NSInteger n;
    return [sc scanInteger:&n] && sc.isAtEnd && n > 0 ? n : 0;
}

static BOOL RestoreValid(MMArgs *a) {
    if ([a has:@"--expert"] && !RestoreExpert(a)) {
        [a error:@"no expert named %@; the experts are %@, core", [a option:@"--expert"], ExpertIDs()];
        return NO;
    }
    if (!RestoreLimit(a)) {
        [a error:@"--limit takes a whole number from 1 up"];
        return NO;
    }
    return a.words.count <= 1;
}

static int Restore(MMArgs *a) {
    if (!RestoreValid(a)) return [a usageError];
    MMUndo *u = MMUndo.shared;
    NSString *expert = [a has:@"--expert"] ? RestoreExpert(a) : nil;
    if ([a has:@"--list"]) {
        NSArray *recs = [u recent:expert limit:(NSUInteger)RestoreLimit(a)];
        NSMutableArray *j = [NSMutableArray new];
        for (MMUndoRecord *r in recs) [j addObject:RecordJSON(r)];
        if (a.json) { [a printJSON:@{@"records": j}]; return 0; }
        if (!recs.count) { [a print:@"Nothing to restore."]; return 0; }
        for (MMUndoRecord *r in recs) {
            NSString *state = r.restartState;
            if (!state) state = RestorableAction(r) ? @"restorable"
                              : r.state == MMUndoDone && r.deletedNow ? @"deleted" : UndoStateWord(r.state);
            NSNumber *group = r.restartGroup;
            NSString *groupText = group ? [NSString stringWithFormat:@" (process group %@)", group] : @"";
            [a print:@"%@%@%@%@%@%@", Pad(r.rid, 14), Pad(PlainName(r.expert, nil), 11), Pad(r.kind, 8),
                     Pad(state, 11), r.subject ?: @"", groupText];
        }
        return 0;
    }
    // One record by id, or every restorable record of the newest minute of actions: the last run.
    NSMutableArray<MMUndoRecord *> *targets = [NSMutableArray new];
    NSString *rid = [a word:0];
    if (rid) {
        MMUndoRecord *r = [u record:rid];
        if (!r) { [a error:@"no undo record %@. See minmacs restore --list.", rid]; return MMExitFailed; }
        [targets addObject:r];
    } else {
        NSArray<MMUndoRecord *> *recent = [u recent:expert limit:200];
        NSDate *newest = nil;
        for (MMUndoRecord *r in recent) {
            if (!RestorableAction(r) || r.parentRid) continue;
            if (!newest) newest = r.at;
            if ([newest timeIntervalSinceDate:r.at] <= 60) [targets addObject:r];
        }
    }
    if (!targets.count) {
        if (a.json) [a printJSON:@{@"restored": @[], @"dryRun": @(a.dryRun)}]; else [a print:@"Nothing to restore."];
        return 0;
    }
    if (!a.dryRun) { int r = [a needsApp]; if (r) return r; }
    NSMutableArray *j = [NSMutableArray new];
    int status = 0;
    for (MMUndoRecord *r in targets) {
        NSMutableDictionary *x = [RecordJSON(r) mutableCopy];
        if (a.dryRun && !RestorableAction(r)) {
            // A record already restored, failed or keeping no way back would not be restored, as trees restore says.
            x[@"canRestore"] = @NO;
            x[@"problem"] = [NSString stringWithFormat:@"its record is %@%@", UndoStateWord(r.state), r.state == MMUndoDone ? @" and keeps no way back" : @""];
            status = MMExitFailed;
        }
        if (!a.dryRun) {
            NSString *problem = [u restore:r.rid];
            x[@"restored"] = problem ? @NO : @YES;
            if (problem) { x[@"problem"] = problem; status = MMExitFailed; }
            // The parts of a Wrap Up that were deleted at once stay gone, and the answer counts them.
            NSInteger gone = 0;
            for (MMUndoRecord *part in [u recent:nil limit:0]) if ([part.parentRid isEqualToString:r.rid] && part.state == MMUndoDone && part.deletedNow && !part.canRestore) gone++;
            if (gone) x[@"deletedParts"] = @(gone);
        }
        [j addObject:x];
    }
    if (a.json) { [a printJSON:@{@"restored": j, @"dryRun": @(a.dryRun)}]; return status; }
    for (NSDictionary *x in j) {
        NSString *word = a.dryRun ? (x[@"problem"] ? @"would not restore" : @"would restore") : [x[@"restored"] boolValue] ? @"restored" : @"could not restore";
        NSInteger gone = [x[@"deletedParts"] integerValue];
        [a print:@"%@ %@%@%@", word, x[@"subject"] != NSNull.null ? x[@"subject"] : x[@"rid"], x[@"problem"] ? [@": " stringByAppendingString:x[@"problem"]] : @"",
                 gone ? [NSString stringWithFormat:@". %ld part%@ deleted and cannot be brought back", (long)gone, gone == 1 ? @" was" : @"s were"] : @""];
    }
    return status;
}

static int Mode(MMArgs *a) {
    if ([a has:@"--help"] || [a.words containsObject:@"-h"]) { [a print:@"%@", a.usage]; return 0; }
    if (!a.words.count && [a.program isEqual:@"minmacs"]) {
        NSMutableArray *experts = [NSMutableArray new];
        for (id<MMExpert> e in MMExperts()) {
            NSString *mode = MMModeName(MMModeFor(e.expertID));
            if (a.json) [experts addObject:@{@"expert": e.expertID, @"mode": mode}];
            else [a print:@"%@ %@", Pad(PlainName(e.expertID, e.name), 12), mode];
        }
        if (a.json) [a printJSON:@{@"experts": experts}];
        return 0;
    }
    NSString *w = [a word:0].lowercaseString;
    if (!w.length || a.words.count > 2) return [a usageError];
    // An id, a display name or a legacy name, as ExpertsFrom takes them; a legacy name stands even when its expert is not linked in.
    NSString *expert = ExpertsFrom(w).firstObject.expertID ?: MMLegacyNames()[w] ?: ([w isEqualToString:@"minmacs"] ? w : nil);
    if (!expert) { [a error:@"no expert named %@; the experts are %@", [a word:0], ExpertIDs()]; return [a usageError]; }
    NSString *name = [a word:1];
    if (name) {
        NSInteger m = MMModeFrom(name.lowercaseString);
        if (m < 0) { [a error:@"modes are idle, proactive and eager"]; return [a usageError]; }
        if (!a.dryRun) MMSetMode(expert, (MMMode)m, @"cli");
    }
    BOOL would = name && a.dryRun;
    NSString *now = would ? name.lowercaseString : MMModeName(MMModeFor(expert));
    if (a.json) [a printJSON:@{@"expert": expert, @"mode": now, @"dryRun": @(a.dryRun)}];
    else if (would) [a print:@"%@ would be set to %@. Dry run. Nothing was changed.", PlainName(expert, nil), now];
    else [a print:@"%@", now];
    return 0;
}

/// removal --waiting: what waits in a staging folder that MinMacs cannot settle, MMRemovalWaiting, and with --delete
/// or --put-back the person's act on one. With --close the person closes a Wrap Up whose state cannot be read, once
/// nothing of it waits: MMRemovalCloseUnread, which moves and deletes no file. The list reads only and runs cold. An
/// act runs in the app, as restore does.
/// One line of text: a newline or a return in a name or a path is shown as \n or \r, so each item stays two lines.
static NSString *OneLine(NSString *s) {
    return [[s stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"];
}

static BOOL RemovalValid(MMArgs *a) {
    if (![a has:@"--waiting"] && [a word:0]) {
        [a error:@"there is nothing to choose: everything MinMacs removes keeps a way back"];
        return NO;
    }
    // An empty --to= names no path; taken as none, it would put the item back at its old path.
    NSString *del = [a option:@"--delete"], *back = [a option:@"--put-back"], *to = [a option:@"--to"], *close = [a option:@"--close"];
    if ([a word:0] || (del != nil) + (back != nil) + (close != nil) > 1 || (to && !back) || [a has:@"--delete"] != (del != nil) || [a has:@"--put-back"] != (back != nil) ||
        [a has:@"--close"] != (close != nil) || (to && !to.length)) return NO;
    // A flag is never taken for an id or a path: "--delete --dry-run" deletes nothing and says so.
    for (NSString *v in @[del ?: @"", back ?: @"", to ?: @"", close ?: @""]) if ([v hasPrefix:@"-"]) return NO;
    if (![a has:@"--waiting"] && (del || back || close)) return NO;
    return YES;
}

static int RemovalWaiting(MMArgs *a) {
    if (!RemovalValid(a)) return [a usageError];
    NSString *del = [a option:@"--delete"], *back = [a option:@"--put-back"], *to = [a option:@"--to"], *close = [a option:@"--close"];
    if (close) {
        if (a.dryRun) {
            NSString *no = MMRemovalCloseUnreadWhyNot(close);
            if (a.json) [a printJSON:@{@"wrapUp": close, @"dryRun": @YES, @"act": @"close", @"done": @NO, @"problem": Or(no)}];
            else if (no) [a error:@"The Wrap Up %@ would not be closed: %@. Dry run. Nothing was changed.", close, no];
            else [a print:@"Would close the Wrap Up %@. That moves no file and deletes none. Dry run. Nothing was changed.", close];
            return no ? MMExitFailed : 0;
        }
        int r = [a needsApp]; if (r) return r;
        NSString *problem = MMRemovalCloseUnread(close);
        if (a.json) [a printJSON:@{@"wrapUp": close, @"act": @"close", @"done": problem ? @NO : @YES, @"problem": Or(problem)}];
        else if (problem) [a error:@"The Wrap Up %@ was not closed: %@", close, problem];
        else [a print:@"Closed the Wrap Up %@. No file was moved or deleted.", close];
        return problem ? MMExitFailed : 0;
    }
    NSArray<MMRemovalWaitingItem *> *items = MMRemovalWaiting();
    if (del || back) {
        NSString *itemID = del ?: back;
        MMRemovalWaitingItem *item = nil;
        for (MMRemovalWaitingItem *i in items) if ([i.itemID isEqualToString:itemID]) item = i;
        if (!item) { [a error:@"Nothing waits in MinMacs's staging folder under %@. See minmacs removal --waiting.", itemID]; return MMExitFailed; }
        NSString *where = to ?: item.oldPath;
        if (a.dryRun) {
            // What the real run would refuse, the dry run refuses too, with the same words.
            NSString *no = del ? MMRemovalDeleteWaitingWhyNot(item) : MMRemovalPutBackWaitingWhyNot(item, to);
            if (no) {
                if (a.json) [a printJSON:@{@"item": item.json, @"dryRun": @YES, @"act": del ? @"delete" : @"put-back", @"done": @NO, @"problem": no, @"to": Or(back ? where : nil)}];
                else [a error:@"%@ would not be %@: %@. Dry run. Nothing was changed.", item.name, del ? @"deleted" : @"put back", no];
                return MMExitFailed;
            }
            NSString *would = del ? [NSString stringWithFormat:@"Would delete %@, %@, from MinMacs's staging folder.", item.name, MMBytes((uint64_t)item.bytes)]
                                  : [NSString stringWithFormat:@"Would put %@ back at %@.", item.name, where ?: @"the path you give with --to"];
            if (a.json) [a printJSON:@{@"item": item.json, @"dryRun": @YES, @"act": del ? @"delete" : @"put-back", @"to": Or(back ? where : nil)}];
            else [a print:@"%@ Dry run. Nothing was changed.", would];
            return 0;
        }
        int r = [a needsApp]; if (r) return r;
        int64_t freed = 0;
        NSString *problem = del ? MMRemovalDeleteWaiting(itemID, &freed) : MMRemovalPutBackWaiting(itemID, to);
        if (a.json) [a printJSON:@{@"item": item.json, @"act": del ? @"delete" : @"put-back", @"done": problem ? @NO : @YES, @"problem": Or(problem), @"to": Or(back ? where : nil), @"freed": @(freed)}];
        else if (problem) [a error:@"%@ was not %@: %@", item.name, del ? @"deleted" : @"put back", problem];
        else [a print:del ? @"Deleted %@. It cannot be brought back." : @"Put %@ back at %@.", item.name, where];
        return problem ? MMExitFailed : 0;
    }
    if (a.json) {
        NSMutableArray *j = [NSMutableArray new];
        for (MMRemovalWaitingItem *i in items) [j addObject:i.json];
        [a printJSON:@{@"waiting": j, @"unread": MMRemovalUnreadWrapUps()}];
        return 0;
    }
    // What a record sent to the Trash and does not name comes after, under its own line, issue #113, and the Git
    // metadata an interrupted worktree removal set aside last, under its own line, issue #305.
    NSUInteger inTrash = 0, staged = 0, gitAdmin = 0;
    for (MMRemovalWaitingItem *i in items) {
        if (i.why == MMRemovalWaitInTrash) inTrash++;
        else if (i.why == MMRemovalWaitGitAdmin) gitAdmin++;
        else staged++;
    }
    if (!staged) [a print:@"Nothing waits in MinMacs's staging folder."];
    else [a print:@"%lu %@ in MinMacs's staging folder for you to decide:", (unsigned long)staged, staged == 1 ? @"item waits" : @"items wait"];
    for (MMRemovalWaitingItem *i in items) {
        if (i.why == MMRemovalWaitInTrash && inTrash) {
            [a print:@"%lu %@ MinMacs sent to the Trash %@ where no record MinMacs can undo names it:", (unsigned long)inTrash, inTrash == 1 ? @"item" : @"items", inTrash == 1 ? @"lies" : @"lie"];
            inTrash = 0;
        }
        if (i.why == MMRemovalWaitGitAdmin && gitAdmin) {
            [a print:@"%lu %@ of Git metadata that an interrupted worktree removal set aside:", (unsigned long)gitAdmin, gitAdmin == 1 ? @"folder" : @"folders"];
            gitAdmin = 0;
        }
        [a print:@"%@", OneLine([NSString stringWithFormat:@"%@  %@, %@: %@%@.", i.itemID, i.name, MMBytes((uint64_t)i.bytes), i.whyWords, i.detail.length ? [@": " stringByAppendingString:i.detail] : @""])];
        if (i.why == MMRemovalWaitGitAdmin) {
            [a print:@"%@", OneLine([NSString stringWithFormat:@"    %@ MinMacs does not act on it. Its worktree is gone, so delete it by hand from %@ once you no longer want it.", i.wasWords, i.stagedAt])];
            continue;
        }
        // What MinMacs may not act on is moved by hand: the exact path it waits at, and where it was.
        [a print:@"%@", OneLine([NSString stringWithFormat:@"    %@ %@", i.wasWords,
                 i.canDelete && i.canPutBack ? @"Delete it with --delete, or put it back with --put-back." : i.canDelete ? @"Delete it with --delete."
                 : i.canPutBack ? @"Put it back with --put-back."
                 : [NSString stringWithFormat:@"MinMacs does not act on it. To keep it, move it by hand from %@%@.", i.stagedAt, i.oldPath ? [@" back to " stringByAppendingString:i.oldPath] : @""]])];
    }
    // A Wrap Up whose state cannot be read stays open until the person closes it.
    for (NSDictionary *u in MMRemovalUnreadWrapUps()) {
        NSString *problem = MMRecordString(u, @"problem"), *rid = MMRecordString(u, @"rid"), *subject = MMRecordString(u, @"subject");
        [a print:@"%@", OneLine([NSString stringWithFormat:@"The Wrap Up %@%@ has a state MinMacs cannot read, so it stays open. %@", rid,
                 subject.length ? [NSString stringWithFormat:@": %@. It", subject] : @"",
                 problem ? [NSString stringWithFormat:@"It cannot be closed yet: %@.", problem] : [NSString stringWithFormat:@"Nothing of it waits. Close it with --close %@.", rid]])];
    }
    return 0;
}

/// removal: what happens to a thing MinMacs removes, Core/Act/MMRemoval.h. It only reads: there is no choice to set,
/// since everything MinMacs removes keeps a way back.
static int Removal(MMArgs *a) {
    if ([a has:@"--waiting"]) return RemovalWaiting(a);
    if (!RemovalValid(a)) return [a usageError];
    if (a.json) [a printJSON:@{@"removal": MMRemovalChoiceName(MMRemovalChoiceNow()), @"explain": MMRemovalExplain()}];
    else [a print:@"%@", MMRemovalExplain()];
    return 0;
}

/// unattended: D3, whether this Mac runs with nobody at it, the pref core.unattended. A pref, as mode is, so it needs
/// no app. Run in the app, it also skips a welcome nobody will answer, MMUnattendedChangedNotification.
static int Unattended(MMArgs *a) {
    NSString *w = [a word:0].lowercaseString;
    if (w && ![w isEqualToString:@"on"] && ![w isEqualToString:@"off"]) return [a usageError];
    if (w && !a.dryRun) {
        MMSetSetting(MMUnattendedKey, [w isEqualToString:@"on"] ? @YES : @NO, @"cli");
        if (a.inApp) [NSNotificationCenter.defaultCenter postNotificationName:MMUnattendedChangedNotification object:nil];
    }
    BOOL pref = w && a.dryRun ? [w isEqualToString:@"on"] : MMPrefBool(MMUnattendedKey, NO);
    NSString *env = NSProcessInfo.processInfo.environment[@"MINMACS_UNATTENDED"];
    BOOL now = [env isEqualToString:@"1"] ? YES : [env isEqualToString:@"0"] ? NO : pref;
    if (a.json) { [a printJSON:@{@"unattended": @(now), @"pref": @(pref), @"env": env.length ? env : NSNull.null, @"dryRun": @(a.dryRun)}]; return 0; }
    // A dry run sets nothing, so it says what would happen, not that it happened.
    if (w && a.dryRun) { [a print:@"Unattended would turn %@. Dry run. Nothing was changed.", w]; return 0; }
    [a print:@"%@", now ? @"on: nothing waits for a person, no confirm is shown and the welcome is skipped"
                        : @"off: a person's own press in the window or a menu may still be confirmed"];
    if (env.length && ([env isEqualToString:@"1"] || [env isEqualToString:@"0"]) && now != pref)
        [a print:@"MINMACS_UNATTENDED=%@ in this environment decides over the pref, which is %@.", env, pref ? @"on" : @"off"];
    return 0;
}

static BOOL WorkValid(MMArgs *a) {
    return [[a word:0] isEqual:@"wrap-up"] ? (a.words.count == 2 && [a word:1].length) : a.words.count <= 1;
}

static BOOL InvestigateValid(MMArgs *a) { return [a word:0].length && ![a option:@"--yes"]; }
static BOOL WhereValid(MMArgs *a) { return WhereTarget(a, NULL, NULL); }
static BOOL UnattendedValid(MMArgs *a) {
    return !a.words.count || (a.words.count == 1 && [@[@"on", @"off"] containsObject:[a word:0].lowercaseString]);
}

/// The spec with what a cold run reads and the forms that change things.
static MMVerbSpec *Reads(MMVerbSpec *v, MMVerbReads reads, NSArray<NSString *> *forms) { v.reads = reads; v.mutatingForms = forms; return v; }
/// A verb with a closed list of flags, checked before the CLI asks the app, issue #326. An older app ignores a flag
/// it does not know, so a misspelled one must stop here. The verb's run checks the same again.
static MMVerbSpec *Checked(MMVerbSpec *v, BOOL (*valid)(MMArgs *)) { v.validate = ^BOOL(MMArgs *a) { return valid(a); }; return v; }

NSArray<MMVerbSpec *> *MMCoreVerbs(void) {
    static NSArray *verbs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<MMVerbSpec *> *device = MMDeviceVerbs();
        MMVerbSpec *restore = Reads([MMVerbSpec verb:@"restore" usage:@"restore [rid] [--list] [--expert <expert>] [--limit <n>] [--dry-run] [--json]   undo the last run, or one record; a thing deleted at once cannot be brought back" mutates:NO run:^(MMArgs *a) { return Restore(a); }],
                                      MMVerbReadsNoWorktrees, @[@"!--list"]);
        restore.runsConcurrently = ^BOOL(MMArgs *a) { return ![a has:@"--list"]; };
        verbs = @[
            Reads([MMVerbSpec verb:@"status" usage:@"status [--json]   what each expert sees, as its menu header says it" mutates:NO run:^(MMArgs *a) { return Status(a); }],
                  MMVerbReadsCachedGit, nil),
            Reads([MMVerbSpec verb:@"net" usage:@"net [--json]   the whole Mac's network: the route out, bytes and rates, and the home volume's size" mutates:NO run:^(MMArgs *a) { return Net(a); }],
                  MMVerbReadsNoWorktrees, nil),
            Checked(Reads([MMVerbSpec verb:@"work" usage:@"work [path] [--here] [--json] | work wrap-up <id> [--dry-run] [--json]   each workstream, or Wrap Up of a finished one" mutates:NO run:^(MMArgs *a) { return Work(a); }],
                  MMVerbReadsAll, @[@"wrap-up"]), WorkValid),
            Checked(Reads([MMVerbSpec verb:@"review" usage:@"review [expert] [--now] [--model <model>] [--dry-run] [--json]   the last review, a new one with --now, or with --model the model reviews ask: auto, opus, sonnet or haiku" mutates:NO run:^(MMArgs *a) { return Review(a); }],
                  MMVerbReadsCachedGit, @[@"--now"]), ReviewValid),
            Checked([MMVerbSpec verb:@"investigate" usage:@"investigate <finding|workstream|path> [question] [--yes] [--json]   look deeper into one, after you confirm its cost" mutates:NO run:^(MMArgs *a) { return MMInvestigateVerb(a); }], InvestigateValid),
            Checked(Reads([MMVerbSpec verb:@"tidy" usage:@"tidy [expert] [--dry-run] [--mode <mode>] [--json]   what each mode would act on, and act on it" mutates:NO run:^(MMArgs *a) { return Tidy(a); }],
                  MMVerbReadsAll, @[@"!--dry-run"]), TidyValid),
            Checked(Reads([MMVerbSpec verb:@"where" usage:@"where <pid> | where --port <port> [--go] [--dry-run] [--json]   the terminal tab, pane or app it runs in" mutates:NO run:^(MMArgs *a) { return Where(a); }],
                  MMVerbReadsNoWorktrees, nil), WhereValid),
            Checked(restore, RestoreValid),
            Checked(Reads([MMVerbSpec verb:@"history" usage:@"history [--days <n>] [--json]   the last hour in memory: Mac, disk, agent and server rings, one value a minute; with --days, memory used and disk free one value an hour over the last 1 to 8 days, kept in the log" mutates:NO run:^(MMArgs *a) { return MMHistoryVerb(a); }],
                  MMVerbReadsNoWorktrees, nil), MMHistoryValid),
            Checked(Reads([MMVerbSpec verb:@"gains" usage:@"gains [--days <n>] [--json]   what came back: memory and disk by day, by kind and by who did it" mutates:NO run:^(MMArgs *a) { return MMGainsVerb(a); }],
                  MMVerbReadsNoWorktrees, nil), MMGainsValid),
            Checked(Reads([MMVerbSpec verb:@"performance" usage:@"performance [--json]   the Performance tab: memory and disk by holder, the fixes ranked, and what came back" mutates:NO run:^(MMArgs *a) { return MMPerformanceVerb(a); }],
                  MMVerbReadsCachedGit, nil), MMPerformanceValid),
            Reads([MMVerbSpec verb:@"mode" usage:@"mode [<expert> [idle|proactive|eager]] [--dry-run] [--json]   show every expert's mode, or read or set one" mutates:NO run:^(MMArgs *a) { return Mode(a); }],
                  MMVerbReadsNoWorktrees, nil),
            Checked(Reads([MMVerbSpec verb:@"removal" usage:@"removal [--json] | removal --waiting [--delete <id> | --put-back <id> [--to <path>] | --close <wrap-up>] [--dry-run] [--json]   show how the legacy app handles reversible removals; with --waiting, what MinMacs could not delete or put back, and delete one or put it back; --close ends a Wrap Up whose state cannot be read, once nothing of it waits" mutates:NO run:^(MMArgs *a) { return Removal(a); }],
                  MMVerbReadsNoWorktrees, @[@"--delete", @"--put-back", @"--close"]), RemovalValid),
            Checked(Reads([MMVerbSpec verb:@"self" usage:@"self [--window <seconds>] [--json]   what the running MinMacs app costs this Mac: its CPU now and since launch, the tools it ran, memory, disk writes and wakeups, against its budgets" mutates:NO run:^(MMArgs *a) { return MMSelfVerb(a); }], MMVerbReadsNoWorktrees, nil), MMSelfValid),
            device[0], device[1],
            Checked(Reads([MMVerbSpec verb:@"unattended" usage:@"unattended [on|off] [--dry-run] [--json]   show or set whether this Mac runs with nobody at it: then nothing waits for a person, no confirm is shown and the welcome is skipped; MINMACS_UNATTENDED=1 or 0 decides over it for one process" mutates:NO run:^(MMArgs *a) { return Unattended(a); }],
                  MMVerbReadsNoWorktrees, nil), UnattendedValid),
            Reads([MMVerbSpec verb:@"version" usage:@"version [--json]   the version" mutates:NO run:^(MMArgs *a) { return Version(a); }], MMVerbReadsNoWorktrees, nil),
            Reads([MMVerbSpec verb:@"help" usage:@"help [--json]   every verb" mutates:NO run:^(MMArgs *a) { return Help(a); }], MMVerbReadsNoWorktrees, nil),
            Reads([MMVerbSpec verb:@"_walk" usage:@"_walk" mutates:NO run:^(MMArgs *a) { return Walk(a); }], MMVerbReadsNoWorktrees, nil),
            Reads([MMVerbSpec verb:@"_investigate-tools" usage:@"_investigate-tools --folder <path> --audit <file>" mutates:NO run:^(MMArgs *a) { return MMInvestigateToolsVerb(a); }],
                  MMVerbReadsNoWorktrees, nil),
        ];
    });
    return verbs;
}
