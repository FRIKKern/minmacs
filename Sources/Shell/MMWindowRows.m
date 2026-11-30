// One window row from one finding, MMWindowFeed.h. Each expert's finding carries its own facts as a dictionary, the
// same one its --json prints, so every key read here is one an expert writes. test/window.sh checks they still do.
// A fact that is missing leaves its line out. Nothing is guessed.
#import "Shell/MMWindowFeed.h"
#import "UI/MMFormat.h"

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }
static NSNumber *Num(id v) { return [v isKindOfClass:NSNumber.class] ? v : nil; }
static NSDate *Date(id v) { return Num(v) && [v doubleValue] > 0 ? [NSDate dateWithTimeIntervalSince1970:[v doubleValue]] : nil; }
static NSString *Folder(NSString *path) { return path.length ? path.stringByAbbreviatingWithTildeInPath : nil; }

static BOOL Is(MMFinding *f, NSString *expert, NSString *kind) { return [f.expert isEqualToString:expert] && [f.kind isEqualToString:kind]; }

static MMWindowKind KindOf(MMFinding *f, NSString *group) {
    if (Is(f, @"locohost", @"server")) return MMWindowServer;
    if (Is(f, @"minmacs", @"agent")) return MMWindowAgent;
    if ([f.kind isEqualToString:@"helper"]) return MMWindowHelper;
    if ([f.kind isEqualToString:@"tabs"]) return MMWindowTabs;
    if (Is(f, @"workforest", @"worktree")) return MMWindowWorktree;
    if (Is(f, @"noonoo", @"clutter")) return MMWindowCache;
    if ([group isEqualToString:MMPerformanceWorktrees]) return MMWindowWorktree;
    if ([group isEqualToString:MMPerformanceClutter]) return MMWindowCache;
    return MMWindowApp;
}

NSString *MMWindowNameOf(MMFinding *f) {
    NSDictionary *x = f.facts;
    NSString *title = f.title.length ? f.title : f.stableKey ?: @"";
    if (Is(f, @"locohost", @"server")) {
        NSInteger port = [Num(x[@"port"]) integerValue];
        if (port <= 0) return title;
        NSString *what = Str(x[@"framework"]) ?: Str(x[@"project"]);
        return what ? [NSString stringWithFormat:@":%ld %@", (long)port, what] : [NSString stringWithFormat:@":%ld", (long)port];
    }
    if (Is(f, @"workforest", @"worktree")) {
        // A branch name alone does not tell trees apart: every repo has a main. A repo's main checkout is named by its
        // repo, a linked worktree by its repo and branch, "minmacs · seam-130". Without a repo, the branch as before.
        NSString *repo = Str(Str(x[@"repo"]).lastPathComponent), *branch = Str(x[@"branch"]);
        if (repo && [Num(x[@"main"]) boolValue]) return repo;
        if (repo && branch) return [NSString stringWithFormat:@"%@ · %@", repo, branch];
        return branch ?: repo ?: f.path.lastPathComponent ?: title;
    }
    return Str(x[@"name"]) ?: title;
}

/// The session an agent's finding stands for: the one its stable key names, or the one its process runs.
static MMSession *SessionOf(MMFinding *f, MMSnapshot *s) {
    NSString *harness = Str(f.facts[@"harnessID"]), *stable = f.stableKey ?: @"";
    NSRange colon = [stable rangeOfString:@":"];
    NSString *sid = colon.location == NSNotFound ? nil : [stable substringFromIndex:colon.location + 1];
    pid_t pid = (pid_t)[Num(f.facts[@"pid"]) intValue];
    MMSession *byPid = nil;
    for (MMSession *x in s.facts.sessions) {
        if (harness && x.agent.length && ![x.agent isEqualToString:harness]) continue;
        if (sid.length && [x.sessionID isEqualToString:sid]) return x;
        if (pid > 0 && x.pid == pid) byPid = x;
    }
    return byPid;
}

/// One line, with no line breaks and no space at either end.
static NSString *OneLine(NSString *t) {
    NSArray *parts = [t componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [[parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
}

/// A session's title when it is a name. Codex titles an untitled thread with its first prompt, which is no name:
/// a row never cuts text, so a prompt of 600 characters wrapped to 18 lines and pushed the list under the dock.
/// Pasted-image markers such as "[Image #1]" are no words. A title longer than kTitleMost is a prompt, and the
/// row falls back to the project folder.
static const NSUInteger kTitleMost = 60;
static NSString *SessionTitle(NSString *raw) {
    NSString *t = raw ?: @"";
    t = [t stringByReplacingOccurrencesOfString:@"\\[(Image|Pasted text) #[0-9]+[^\\]]*\\]" withString:@" "
                                        options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
    t = OneLine(t);
    return t.length <= kTitleMost ? t : nil;
}

/// What tells this agent from the others, most telling first: its session's title, then its project folder.
/// The harness is the row's icon and a line of its story. With neither fact, the harness's name is all there is.
static NSString *AgentName(MMFinding *f, MMSnapshot *s) {
    NSString *title = SessionTitle(SessionOf(f, s).title);
    if (title.length) return title;
    NSString *project = Str(f.facts[@"project"]).stringByStandardizingPath;
    if ([project isEqualToString:NSHomeDirectory()]) return @"Home folder";
    // A folder inside a hidden one, such as ~/.hermes/hermes-agent, is where the harness lives and no project.
    for (NSString *part in project.pathComponents) if ([part hasPrefix:@"."]) return MMWindowNameOf(f);
    NSString *folder = project.lastPathComponent;
    return folder.length && ![folder isEqualToString:@"/"] ? folder : MMWindowNameOf(f);
}

#pragma mark - The quiet word

static NSString *StateOf(MMFinding *f, MMWindowKind kind) {
    NSDictionary *x = f.facts;
    NSString *state = Str(x[@"state"]);
    switch (kind) {
        case MMWindowServer:
            if (Num(x[@"keptUntil"]) || [Num(x[@"protected"]) boolValue]) return @"kept";
            return [state isEqualToString:@"idle"] ? @"idle" : nil;
        case MMWindowAgent:
            if ([state isEqualToString:@"waits on you"]) return @"asks";
            return [state isEqualToString:@"working"] || [state isEqualToString:@"idle"] ? state : nil;
        case MMWindowApp: {
            NSString *g = Str(x[@"group"]);
            return [g isEqualToString:@"kept"] || [g isEqualToString:@"spared"] ? @"kept" : nil;
        }
        case MMWindowHelper: return @"left behind";
        case MMWindowTabs: return nil;
        case MMWindowWorktree:
            if ([Num(x[@"dirty"]) integerValue] + [Num(x[@"untracked"]) integerValue] > 0) return @"changed";
            if (Str(x[@"merged"])) return @"merged";
            return [Num(x[@"protected"]) boolValue] ? @"kept" : nil;
        case MMWindowCache:
            if ([state isEqualToString:@"kept"]) return @"kept";
            return [state isEqualToString:@"live"] ? @"in use" : nil;
        case MMWindowSystem: return nil;   // the rest of the memory has rows of its own, MMWindowRest.m
    }
    return nil;
}

#pragma mark - The story

static void Add(NSMutableArray<MMWindowFact *> *out, MMWindowFact *fact) { if (fact) [out addObject:fact]; }

/// A row's facts. The words of each are the model's, MMWindowFact… in UI/Window/MMWindowModel.m: one function a fact,
/// so the render's made-up days say them the same way. An agent's why, a raw word about its processes such as
/// "child caffeinate" or "status file busy", is not for a person and is left out.
static NSArray<MMWindowFact *> *FactsOf(MMFinding *f, MMWindowKind kind) {
    NSMutableArray<MMWindowFact *> *out = [NSMutableArray new];
    NSDictionary *x = f.facts;
    NSString *stays = f.keepReasons.firstObject;
    NSArray *ports = [x[@"ports"] isKindOfClass:NSArray.class] ? x[@"ports"] : nil;
    switch (kind) {
        case MMWindowServer: {
            // An agent's own port, kind agent: the server is that agent, so its facts name the agent and its session,
            // and who started the agent. LocoHost names such a server by the agent, as MMWindowNameOf shows it.
            BOOL agentOwn = [Str(x[@"kind"]) isEqualToString:@"agent"];
            Add(out, MMWindowFactPort([Num(x[@"port"]) integerValue]));
            if (agentOwn) {
                Add(out, MMWindowFactAgent(Str(x[@"agent"])));
                Add(out, MMWindowFactSession(SessionTitle(Str(x[@"agentTitle"]))));
            }
            // With no folder of its own, Core names a server's project by its process, "node": that is no folder.
            Add(out, MMWindowFactProject(Str(x[@"repo"]) || Str(x[@"worktree"]) || ![Str(x[@"project"]) isEqualToString:Str(x[@"name"])] ? Str(x[@"project"]) : nil));
            Add(out, MMWindowFactRunsIn(Str(x[@"where"]) ?: Str(x[@"whereApp"])));
            Add(out, MMWindowFactStartedBy(agentOwn ? Str(x[@"launcher"]) : Str(x[@"agent"]) ?: Str(x[@"launcher"])));
            NSDate *last = Date(x[@"lastActive"]);
            if (last) Add(out, [Str(x[@"state"]) isEqualToString:@"idle"] ? MMWindowFactIdle(-last.timeIntervalSinceNow) : MMWindowFactLastUsed(-last.timeIntervalSinceNow));
            if ([Num(x[@"uptimeSeconds"]) doubleValue] > 0) Add(out, MMWindowFactUp([x[@"uptimeSeconds"] doubleValue]));
            NSDate *kept = Date(x[@"keptUntil"]);
            if (kept && kept.timeIntervalSinceNow > 0) Add(out, MMWindowFactKept(kept.timeIntervalSinceNow));
            break;
        }
        case MMWindowAgent:
            // MMWindowAgentFacts tells an agent's story, from the whole snapshot. MMWindowRowFrom calls it.
            break;
        case MMWindowApp:
            Add(out, MMWindowFactUsedBy(Str(x[@"agent"])));
            Add(out, MMWindowFactServes(ports));
            Add(out, MMWindowFactStays(stays ?: Str(x[@"reason"])));
            stays = nil;
            break;
        case MMWindowHelper:
            Add(out, MMWindowFactLeftBy(Str(x[@"worktree"]).lastPathComponent));
            Add(out, MMWindowFactFolder(Folder(Str(x[@"cwd"]))));
            break;
        case MMWindowTabs: {
            NSArray *urls = [x[@"urls"] isKindOfClass:NSArray.class] ? x[@"urls"] : @[];
            Add(out, MMWindowFactOpenTabs((NSInteger)urls.count));
            Add(out, MMWindowFactOnPorts(ports));
            Add(out, MMWindowFactLeftBy(Str(x[@"worktree"]).lastPathComponent));
            break;
        }
        case MMWindowWorktree: {
            // Its git, from WorkForest's facts as Know read them: no git runs here. Merged is the row's own word; the
            // story says how and into what. Each fact only when it is known.
            BOOL git = [Num(x[@"gitKnown"]) boolValue], main = [Num(x[@"main"]) boolValue];
            NSString *def = Str(x[@"defaultBranch"]);
            Add(out, MMWindowFactBranch(Str(x[@"branch"])));
            if (git && Date(x[@"lastCommitAt"])) Add(out, MMWindowFactLastCommit(Str(x[@"subject"]), Str(x[@"head"]), -Date(x[@"lastCommitAt"]).timeIntervalSinceNow));
            if (git && !main) Add(out, MMWindowFactAgainst([Num(x[@"notInDefault"]) integerValue], Num(x[@"behindDefault"]) ? [x[@"behindDefault"] integerValue] : -1, def));
            if (git && !main) Add(out, MMWindowFactMerged(Str(x[@"merged"]), def));
            if (git && !main && Str(x[@"branch"])) Add(out, MMWindowFactRemote(Str(x[@"upstream"])));
            Add(out, MMWindowFactFiles([Num(x[@"dirty"]) integerValue], [Num(x[@"untracked"]) integerValue]));
            Add(out, MMWindowFactNotPushed([Num(x[@"unpushed"]) integerValue]));
            // The time of the last work, to the second: quietDays is rounded to tenths of a day, so 0 can be 72 minutes.
            if (Date(x[@"lastWorkAt"])) Add(out, MMWindowFactUntouched(-Date(x[@"lastWorkAt"]).timeIntervalSinceNow));
            NSDictionary *session = [x[@"session"] isKindOfClass:NSDictionary.class] ? x[@"session"] : nil;
            Add(out, MMWindowFactMadeBy(Str(x[@"maker"]), [Str(session[@"agent"]) isEqualToString:Str(x[@"maker"])] ? SessionTitle(Str(session[@"title"])) : nil));
            Add(out, MMWindowFactFolder(Folder(f.path ?: Str(x[@"path"]))));
            break;
        }
        case MMWindowCache:
            Add(out, MMWindowFactKind(Str(x[@"kindTitle"])));
            Add(out, MMWindowFactOwner(Str(x[@"owner"])));
            if (Date(x[@"lastUsed"])) Add(out, MMWindowFactLastUsed(-Date(x[@"lastUsed"]).timeIntervalSinceNow));
            Add(out, MMWindowFactFolder(Folder(f.path ?: Str(x[@"path"]))));
            Add(out, MMWindowFactStays(stays ?: Str(x[@"keep"]) ?: Str(x[@"why"])));
            stays = nil;
            break;
        case MMWindowSystem: break;
    }
    Add(out, MMWindowFactStays(stays));
    return out;
}

#pragma mark - The pull request

/// What MMPulls knows of a linked worktree's branch, from memory alone: no gh runs here. Only the window's story asks
/// gh, through MMWindowController. nil while nothing is known, and for a main checkout or a detached HEAD.
MMWindowPull *MMWindowPullOf(NSDictionary *x) {
    NSString *repo = Str(x[@"repo"]), *branch = Str(x[@"branch"]);
    if (!repo || !branch || [Num(x[@"main"]) boolValue] || [Num(x[@"protected"]) boolValue]) return nil;
    return MMWindowPullFrom([MMPulls.shared knownFor:repo branch:branch head:Str(x[@"head"])]);
}

MMWindowPull *MMWindowPullFrom(MMPullAnswer *a) {
    if (!a || a.known == MMPullNothing) return nil;
    MMWindowPull *p = [MMWindowPull new];
    p.known = a.known == MMPullLooking ? MMWindowPullLooking : a.known == MMPullNone ? MMWindowPullNone : MMWindowPullFound;
    MMPull *pr = a.pull;
    if (pr) {
        p.number = pr.number; p.state = pr.stateWord; p.draft = pr.draft; p.review = pr.review;
        p.checksPassing = pr.checksPassing; p.checksFailing = pr.checksFailing; p.checksPending = pr.checksPending;
        p.mergedAgo = pr.mergedAt ? MAX(0, -pr.mergedAt.timeIntervalSinceNow) : -1;
        p.title = pr.title.length ? OneLine(pr.title) : nil; p.url = pr.url.length ? pr.url : nil;
        p.milestone = pr.milestone.length ? OneLine(pr.milestone) : nil;
    }
    return p;
}

#pragma mark - The kin

/// What lets rows that read alike stand as one, DESIGN rule 16: a cache's registry row, with the words its expert
/// gives for it, or a helper's name and the worktree that left it. nil for every other row.
static MMWindowKin *KinOf(MMFinding *f, MMWindowRow *row) {
    NSDictionary *x = f.facts;
    MMWindowKin *k = [MMWindowKin new];
    if (row.kind == MMWindowCache) {
        NSString *kindID = Str(x[@"kindID"]);
        if (!kindID) return nil;
        NSDictionary *words = [x[@"collapse"] isKindOfClass:NSDictionary.class] ? x[@"collapse"] : @{};
        k.key = [NSString stringWithFormat:@"%@:%@", f.expert ?: @"", kindID];
        k.title = Str(words[@"title"]) ?: Str(x[@"kindTitle"]) ?: row.name;
        k.one = Str(words[@"one"]) ?: @"folder"; k.many = Str(words[@"many"]) ?: @"folders";
        k.innerOne = Str(words[@"innerOne"]); k.innerMany = Str(words[@"innerMany"]);
        if (k.innerOne && k.innerMany) k.inner = [Num(x[@"members"]) integerValue];
        k.path = Str(x[@"path"]) ?: f.path;
        // It may go when it is free and nothing keeps it: what Noo-Noo would act on. A report row never goes.
        k.canGo = [Str(x[@"state"]) isEqualToString:@"free"] && !f.keepReasons.count && ![Num(x[@"reportOnly"]) boolValue];
        if (!k.canGo) k.why = f.keepReasons.firstObject ?: Str(x[@"keep"]) ?: Str(x[@"why"]);
        return k;
    }
    if (row.kind == MMWindowHelper) {
        // The feed sets canGo once it knows which helpers Fix Everything ends, and leaves helpers apart whose process
        // trees hold one another, MMWindowFeed.m.
        NSString *worktree = Str(x[@"worktree"]) ?: @"";
        k.key = [NSString stringWithFormat:@"helper:%@|%@", row.name, worktree];
        k.title = row.name; k.one = @"process"; k.many = @"processes";
        return k;
    }
    return nil;
}

#pragma mark - The row

/// The key of WorkForest's worktree at path, the row a helper's or tabs row's Left by is a press to. nil when no
/// worktree finding has that path.
static NSString *WorktreeKeyAt(NSString *path, MMSnapshot *s) {
    NSString *want = path.stringByStandardizingPath;
    if (!want.length) return nil;
    for (MMFinding *w in [s findingsFor:@"workforest"])
        if ([w.kind isEqualToString:@"worktree"] && [(w.path ?: Str(w.facts[@"path"])).stringByStandardizingPath isEqualToString:want]) return w.findingID;
    return nil;
}

MMWindowRow *MMWindowRowFrom(MMPerformanceRow *r, MMSnapshot *s) {
    MMFinding *f = r.finding ?: [s finding:r.findingID];
    MMWindowRow *row = [MMWindowRow new];
    row.key = r.key;
    row.kind = KindOf(f, r.group);
    row.name = !f ? r.name ?: @"" : row.kind == MMWindowAgent ? AgentName(f, s) : MMWindowNameOf(f);
    row.needsYou = r.needsYou;
    if (r.unit == MMPerformanceTabs) row.tabs = (NSInteger)r.number; else row.bytes = r.number;
    // A worktree whose size is not measured yet holds 0, which is no reading. The model's row says which, issue #76.
    row.unmeasured = r.unmeasured;
    if (!f) return row;
    NSDictionary *x = f.facts;
    switch (row.kind) {
        case MMWindowServer: row.iconHint = Str(x[@"framework"]); break;
        case MMWindowAgent: row.iconHint = Str(x[@"harnessID"]); break;
        case MMWindowApp: case MMWindowTabs: row.iconHint = Str(x[@"bundleID"]); break;
        default: break;
    }
    row.state = StateOf(f, row.kind);
    // CPU is a fact of a process only. A worktree or a cache has none, and its cost holds 0 there, not a reading.
    BOOL runs = row.kind == MMWindowServer || row.kind == MMWindowAgent || row.kind == MMWindowApp || row.kind == MMWindowHelper;
    row.cpuPercent = runs && f.cost.cpuPercent >= 0 ? f.cost.cpuPercent : -1;
    // Quiet: nothing is going on in it now, by its own facts. The window draws such a name a step quieter.
    NSString *state = Str(x[@"state"]);
    switch (row.kind) {
        // Only a fact that is there makes a row quiet: an app whose CPU is not known, a worktree whose files were not
        // counted and a cache with no state are not called quiet.
        case MMWindowServer: case MMWindowAgent: row.quiet = [state isEqualToString:@"idle"]; break;
        case MMWindowApp: row.quiet = row.cpuPercent >= 0 && row.cpuPercent < 0.5; break;
        case MMWindowHelper: case MMWindowTabs: row.quiet = YES; break;
        case MMWindowWorktree: row.quiet = Num(x[@"dirty"]) && Num(x[@"untracked"]) && [Num(x[@"dirty"]) integerValue] + [Num(x[@"untracked"]) integerValue] == 0; break;
        case MMWindowCache: row.quiet = state.length && ![state isEqualToString:@"live"]; break;
        case MMWindowSystem: break;
    }
    // Core keeps an hour for an agent's tree and a server's tree, keyed by the first process the finding names.
    if ((row.kind == MMWindowServer || row.kind == MMWindowAgent) && f.procs.count) {
        MMProcKey k = {0, 0};
        [f.procs.firstObject getValue:&k size:sizeof k];
        row.hour = MMWindowRingHour([s.history treeFor:k]);
    }
    // A worktree's project is its repo. Under the project's sub-header the header names the repo, so the row needs only
    // its branch, or says it is the main checkout. Its last work orders the group, MMWindowByProject.
    if (row.kind == MMWindowWorktree) {
        row.project = Str(Str(x[@"repo"]).lastPathComponent);
        row.nameInProject = !row.project ? nil : [Num(x[@"main"]) boolValue] ? MMWindowMainCheckout : Str(x[@"branch"]);
        row.workedAt = [Num(x[@"lastWorkAt"]) doubleValue] > 0 ? [x[@"lastWorkAt"] doubleValue] : 0;
    }
    row.facts = FactsOf(f, row.kind);
    if (row.kind == MMWindowHelper || row.kind == MMWindowTabs) {
        // Left by names the worktree that left it, a press to that worktree's row. MMWindowResolveLinks drops it there
        // when the window does not show that row.
        NSString *tree = WorktreeKeyAt(Str(x[@"worktree"]), s);
        for (MMWindowFact *fact in row.facts) if ([fact.label isEqualToString:@"Left by"]) fact.link = tree;
    }
    if (row.kind == MMWindowWorktree) row.pull = MMWindowPullOf(x);
    if (row.kind == MMWindowAgent) {
        NSString *goTo = nil;
        NSArray<MMWindowFact *> *story = MMWindowAgentFacts(f, SessionOf(f, s), row.name, s, &goTo);
        row.facts = [story arrayByAddingObjectsFromArray:row.facts];
        row.goTo = goTo;
    }
    row.kin = KinOf(f, row);
    return row;
}
