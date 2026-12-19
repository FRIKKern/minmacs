// The shell's fixture binary: the real CLI and shell from Sources, with two fixture experts in place of
// MinMacs and LocoHost, and facts built by hand. Built by test/shell.sh from every .m under Sources except main.m.
// Nothing is sampled or scanned: the experts read the fixture facts only, as AGENTS.md invariant 2 asks.
// Every path lives under $MINMACS_HOME/fx. The only process it touches is itself.
// Hidden verbs, for test/shell.sh only:
//   _serve      serves core.sock the way the app does, with no status items, until it is stopped
//   _review     saves a review that lets the idle fixture server go
//   _selftest   prints the router, legacy name and login item checks as name, want and got, split by tabs
#import <Foundation/Foundation.h>
#include <string.h>
#include <sys/socket.h>
#import "Core/MMCore.h"
#import "Experts/LocoHost/MMLocoHost.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "CLI/MMCLI.h"
#import "CLI/MMRouter.h"
#import "Shell/MMShell.h"
#import "Shell/MMWindowController.h"
#import "Shell/MMWindowFeed.h"
#import "UI/MMStatusItem.h"
#import "UI/Window/MMWindowParts.h"
#import "../window/welcome-animation.h"

@interface MMWindowController (RaceTest)
- (void)take:(MMSnapshot *)s;
@end

@interface FAskRaceHost : NSObject <MMWindowHost, MMWindowLogin>
@property (weak) MMWindowController *controller;
@property NSInteger asks;
@property (copy) NSString *lastAsk;
@end
@implementation FAskRaceHost
- (BOOL)loginEnabled { return NO; }
- (void)setLogin:(BOOL)on {}
- (void)windowRunFixEverything {}
- (void)windowStopRun {}
- (void)windowSetRule:(NSString *)ruleID picked:(NSInteger)choice {}
- (void)windowSetSwitch:(NSString *)switchID on:(BOOL)on {}
- (void)windowWelcomeStart:(BOOL)openAtLogin { [self.controller windowWelcomeStart:openAtLogin]; }
- (void)windowQuit {}
- (void)windowUndo:(NSString *)rid {}
- (void)windowAsk:(NSString *)question row:(NSString *)rowKey { self.asks++; self.lastAsk = [question copy]; }
@end

/// The shell's way to Settings, which its header keeps to itself.
@protocol EarlySettings
- (void)showSettings:(id)sender;
@end

static NSString *Home(void) { return [NSProcessInfo.processInfo.environment[@"MINMACS_HOME"] stringByAppendingPathComponent:@"fx"]; }

#pragma mark - Fakes for Senses and Know, as in test/graph/graph.m

@interface FProc : NSObject
@property pid_t pid, ppid; @property uid_t uid; @property uint64_t startSec;
@property (copy) NSString *name, *cwd;
@property double cpuPercent, energyRank; @property uint64_t footprint;
@end
@implementation FProc
- (MMProcKey)key { return (MMProcKey){ self.pid, self.startSec }; }
@end

@interface FSample : NSObject
@property NSDate *at; @property uint64_t generation;
@property NSDictionary<NSNumber *, FProc *> *procs;
@end
@implementation FSample
- (FProc *)proc:(pid_t)pid { return self.procs[@(pid)]; }
- (NSArray *)argsOf:(pid_t)pid { return @[]; }
- (NSString *)cwdOf:(pid_t)pid { return self.procs[@(pid)].cwd; }
- (NSArray *)childrenOf:(pid_t)pid {
    NSMutableArray *k = [NSMutableArray new];
    for (FProc *p in self.procs.allValues) if (p.ppid == pid) [k addObject:@(p.pid)];
    return k;
}
- (NSArray *)ancestorsOf:(pid_t)pid limit:(NSUInteger)hops {
    NSMutableArray *a = [NSMutableArray new];
    for (FProc *p = self.procs[@(self.procs[@(pid)].ppid)]; p && a.count < hops; p = p.pid == 1 ? nil : self.procs[@(p.ppid)]) [a addObject:@(p.pid)];
    return a;
}
@end

@interface FAgent : NSObject
@property (copy) NSString *harnessID, *sessionID, *cwd, *why;
@property MMProcKey key; @property MMAgentState state;
@end
@implementation FAgent @end

@interface FSession : NSObject
@property (copy) NSString *agent, *sessionID, *title, *cwd, *branch, *transcript, *liveStatus;
@property NSDate *started, *lastActive; @property pid_t pid; @property BOOL stillWorking;
@end
@implementation FSession @end

@interface FTree : NSObject
@property (copy) NSString *path, *realPath, *repo, *branch; @property BOOL isMain, locked, missing;
@end
@implementation FTree @end

static FProc *P(pid_t pid, pid_t ppid, NSString *name, NSString *cwd) {
    FProc *p = [FProc new]; p.pid = pid; p.ppid = ppid; p.startSec = 1000 + pid; p.name = name; p.cwd = cwd;
    p.cpuPercent = 1; p.footprint = (uint64_t)pid << 20;
    return p;
}

/// The fixture Mac: one agent at work in the app checkout with its server on 3000, an idle server on 3001
/// in an old folder, and a Notes app.
@interface FSource : NSObject <MMFactSource>
@end
@implementation FSource
- (MMFacts *)factsFor:(uint64_t)generation {
    NSString *h = Home();
    NSString *app = [h stringByAppendingPathComponent:@"app"], *old = [h stringByAppendingPathComponent:@"old"];
    NSArray *ps = @[P(1, 0, @"launchd", @"/"), P(50, 1, @"Terminal", @"/"), P(100, 50, @"claude", app),
                    P(110, 100, @"node", [app stringByAppendingPathComponent:@"web"]), P(130, 50, @"node", old),
                    P(500, 1, @"Notes", @"/")];
    NSMutableDictionary *procs = [NSMutableDictionary new];
    for (FProc *p in ps) procs[@(p.pid)] = p;
    FSample *s = [FSample new]; s.at = NSDate.date; s.generation = generation; s.procs = procs;
    FAgent *a = [FAgent new]; a.harnessID = @"claude-code"; a.sessionID = @"s1"; a.cwd = app; a.key = ((FProc *)procs[@100]).key;
    a.state = MMAgentWorking; a.why = @"status file busy";
    FSession *ss = [FSession new]; ss.agent = @"claude-code"; ss.sessionID = @"s1"; ss.title = @"Checkout flow"; ss.cwd = app;
    ss.pid = 100; ss.started = [NSDate dateWithTimeIntervalSinceNow:-3600]; ss.lastActive = NSDate.date; ss.liveStatus = @"busy"; ss.stillWorking = YES;
    FTree *t = [FTree new]; t.path = app; t.repo = app; t.branch = @"main"; t.isMain = YES;
    return [MMFacts generation:generation sample:(MMSample *)s power:nil agents:[NSArray arrayWithObject:a] sessions:[NSArray arrayWithObject:ss]
                     worktrees:[NSArray arrayWithObject:t] clutter:@[] git:@{}];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [self factsFor:0]; }
@end

#pragma mark - The fixture experts

static NSInteger PortOf(FProc *p) { return p.pid == 110 ? 3000 : 3001; }

@interface FPolicy : NSObject <MMExpertPolicy>
@end
@implementation FPolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts { return [f.facts[@"inUse"] boolValue] ? @"an agent works here" : nil; }
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

/// Stops a fixture server by writing a file. Its undo record restarts it by writing another.
@interface FStop : NSObject <MMAction>
@property MMFinding *finding;
@end
@implementation FStop
- (NSString *)kind { return @"stop"; }
- (NSString *)recheck { return nil; }
- (NSString *)dryRun { return [NSString stringWithFormat:@"would stop :%@", self.finding.facts[@"port"]]; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    NSString *port = [self.finding.facts[@"port"] description];
    NSString *marker = [Home() stringByAppendingPathComponent:[@"stopped-" stringByAppendingString:port]];
    [MMUndo.shared note:record payload:@{@"restart": @{@"command": [NSString stringWithFormat:@"echo restarted > '%@/restarted-%@'", Home(), port],
                                                       @"env": @{@"PATH": @"/usr/bin:/bin"}, @"cwd": Home()}}];
    return [@"stopped\n" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
@end

static int SelfTest(MMArgs *a);

@interface FExpert : NSObject <MMExpert>
@property (copy) NSString *expertID, *name, *symbol;
@end

@implementation FExpert
- (MMVerdictWords *)words {
    return [self.expertID isEqual:@"locohost"] ? [MMVerdictWords keep:@"in_use" go:@"idle" unsure:@"unsure"]
                                               : [MMVerdictWords keep:@"keep" go:@"quit" unsure:@"unsure"];
}
- (NSString *)legacyName { return [self.expertID isEqual:@"locohost"] ? @"locohost" : nil; }

- (NSArray<MMFinding *> *)findingsFrom:(MMFacts *)facts {
    NSMutableArray *out = [NSMutableArray new];
    FSample *s = (FSample *)facts.sample;
    for (NSNumber *n in [s.procs.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        FProc *p = s.procs[n];
        BOOL server = [p.name isEqual:@"node"], app = [p.name isEqual:@"Notes"];
        if (!([self.expertID isEqual:@"locohost"] ? server : app)) continue;
        NSString *kind = server ? @"server" : @"app";
        NSString *stable = server ? [p.cwd stringByAppendingString:@"#dev"] : @"com.apple.Notes";
        [out addObject:[MMFinding expert:self.expertID kind:kind stableKey:stable build:^(MMFindingBuilder *b) {
            b.instanceKey = [NSString stringWithFormat:@"%d:%llu", p.pid, p.startSec];
            b.title = server ? [NSString stringWithFormat:@"Vite :%ld", (long)PortOf(p)] : @"Notes";
            b.path = server ? p.cwd : nil;
            b.fingerprint = stable;
            b.cost = (MMCost){ .ramBytes = p.footprint, .cpuPercent = p.cpuPercent };
            MMProcKey k = p.key;
            b.procs = @[[NSValue valueWithBytes:&k objCType:@encode(MMProcKey)]];
            if (server) {
                b.facts = @{@"port": @(PortOf(p)), @"inUse": @(p.pid == 110)};
                b.proposal = [MMProposal verb:@"stop" title:@"Stop" reversibility:MMReversibleRestart];
            } else b.facts = @{@"bundleID": @"com.apple.Notes"};
        }]];
    }
    return out;
}
- (id<MMExpertPolicy>)policy { return [FPolicy new]; }
- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step {
    if (!f.proposal) return nil;
    FStop *a = [FStop new]; a.finding = f; return a;
}
- (NSDictionary *)reviewFactsFor:(MMFinding *)f { return f.facts; }
- (NSArray<id<MMRule>> *)rules { return @[]; }
- (MMReviewRequest *)reviewRequest:(NSString *)trigger snapshot:(MMSnapshot *)s { return nil; }

- (MMMenuSpec *)menuFor:(MMSnapshot *)s {
    NSArray *fs = [s findingsFor:self.expertID];
    MMMenuSpec *m = [MMMenuSpec new];
    m.headerBig = [NSString stringWithFormat:@"%lu", (unsigned long)fs.count];
    m.headerUnit = [self.expertID isEqual:@"locohost"] ? @"servers" : @"apps";
    m.headerLine = [self.expertID isEqual:@"locohost"] ? @"1 in use · 1 quiet" : @"Notes is open";
    MMSectionSpec *sec = [MMSectionSpec new];
    sec.title = @"Running";
    NSMutableArray *rows = [NSMutableArray new];
    for (MMFinding *f in fs) {
        MMRowSpec *r = [MMRowSpec new]; r.name = f.title; r.facts = @[f.expert, @"quiet"]; r.mark = MMRowMarkQuiet; r.findingID = f.findingID;
        [rows addObject:r];
    }
    sec.rows = rows;
    m.sections = @[sec];
    return m;
}
- (MMCardSpec *)cardFor:(MMFinding *)f snapshot:(MMSnapshot *)s {
    MMCardSpec *c = [MMCardSpec new];
    c.title = f.title; c.statusWord = @"Stays."; c.statusText = @"A fixture."; c.mark = MMRowMarkQuiet;
    c.facts = @[[MMCardFact label:@"Kind" value:f.kind]];
    return c;
}
- (NSString *)badgeFor:(MMSnapshot *)s { return [self.expertID isEqual:@"locohost"] ? @"1" : nil; }
- (NSString *)accessibilityStateFor:(MMSnapshot *)s { return [self.expertID isEqual:@"locohost"] ? @"1 idle server" : @"1 app"; }
- (BOOL)fieldEmptyIn:(MMSnapshot *)s { return [s findingsFor:self.expertID].count == 0; }

static NSDictionary *Row(MMFinding *f) {
    return @{@"id": f.findingID, @"title": f.title, @"facts": f.facts ?: @{}};
}

- (NSArray<MMVerbSpec *> *)verbs {
    if ([self.expertID isEqual:@"minmacs"]) return @[
        [MMVerbSpec verb:@"apps" usage:@"apps [--json]   the apps open now" mutates:NO run:^int(MMArgs *a) {
            NSMutableArray *rows = [NSMutableArray new];
            for (MMFinding *f in [a.snapshot findingsFor:@"minmacs"]) [rows addObject:Row(f)];
            if (a.json) [a printJSON:@{@"apps": rows, @"inApp": @(a.inApp)}]; else for (NSDictionary *r in rows) [a print:@"%@", r[@"title"]];
            return 0;
        }],
    ];
    NSArray<MMVerbSpec *> *verbs = @[
        [MMVerbSpec verb:@"hosts" usage:@"hosts [port] [--json]   every localhost, or one port" mutates:NO run:^int(MMArgs *a) {
            NSString *port = [a word:0];
            NSMutableArray *rows = [NSMutableArray new];
            for (MMFinding *f in [a.snapshot findingsFor:@"locohost"])
                if (!port || [[f.facts[@"port"] description] isEqualToString:port]) [rows addObject:Row(f)];
            if (port && !rows.count) { [a error:@"nothing listens on :%@", port]; return MMExitFailed; }
            if (a.json) [a printJSON:@{@"hosts": rows, @"inApp": @(a.inApp), @"program": a.program}];
            else for (NSDictionary *r in rows) [a print:@"%@", r[@"title"]];
            return 0;
        }],
        [MMVerbSpec verb:@"close" usage:@"close <port>   stop one server" mutates:YES run:^int(MMArgs *a) {
            [a print:@"closed %@", [a word:0]];
            return 0;
        }],
        [MMVerbSpec verb:@"_restart-record" usage:@"_restart-record <port> <command> [port-only|wrap-up <tree> <repo> <head>]" mutates:NO run:^int(MMArgs *a) {
            NSNumber *port = @([a word:0].intValue);
            NSDictionary *endpoint = @{@"family": @AF_INET, @"address": @"127.0.0.1", @"port": port};
            NSMutableDictionary *restart = [@{@"command": [a word:1], @"env": @{@"PATH": @"/usr/bin:/bin"},
                                              @"port": port} mutableCopy];
            if (![[a word:2] isEqual:@"port-only"]) restart[@"endpoints"] = @[endpoint];
            MMUndo *undo = MMUndo.shared;
            MMUndoRecord *parent = nil;
            if ([[a word:2] isEqual:@"wrap-up"]) {
                NSString *tree = [a word:3], *repo = [a word:4], *head = [a word:5];
                if (!tree || !repo || !head) return [a usageError];
                parent = [undo begin:@"core" kind:@"wrapup" finding:@"wrap-up" subject:@"wrap-up"
                                 why:@"test" by:@"cli" parent:nil payload:nil];
                if (!parent) return MMExitFailed;
                NSDictionary *worktree = @{@"repo": repo, @"worktree": tree, @"head": head};
                MMUndoRecord *removed = [undo begin:@"workforest" kind:@"remove" finding:@"tree" subject:@"tree"
                                                why:@"test" by:@"cli" parent:parent.rid
                                            payload:@{@"removed": @{@"path": tree}, @"worktree": worktree, @"part": @1}];
                if (!removed) return MMExitFailed;
                [undo finish:removed ok:YES freed:0 error:nil];
            }
            MMUndoRecord *record = [undo begin:@"locohost" kind:@"stop" finding:@"restart" subject:@"restart"
                                           why:@"test" by:@"cli" parent:parent.rid payload:@{@"restart": restart, @"part": @0}];
            if (!record) return MMExitFailed;
            [undo finish:record ok:YES freed:0 error:nil];
            if (parent) [undo finish:parent ok:YES freed:0 error:nil];
            [a print:@"%@", record.rid];
            return 0;
        }],
        [MMVerbSpec verb:@"_serve" usage:@"_serve" mutates:NO run:^int(MMArgs *a) {
            NSString *timeout = NSProcessInfo.processInfo.environment[@"SHELL_RESTART_TIMEOUT"];
            if (timeout.length) MMSetRestartTestTimeout(timeout.doubleValue);
            if ([[a word:0] isEqual:@"hold-release"]) MMSetRestartBeforeReleaseForTest(^{
                puts("restart committed");
                fflush(stdout);
                dispatch_semaphore_wait(dispatch_semaphore_create(0), DISPATCH_TIME_FOREVER);
            });
            NSString *err = nil;
            MMCoreSocket *s = [MMCoreSocket serve:^NSDictionary *(NSDictionary *req) {
                if ([req[@"verb"] isEqual:@"ping"]) return @{@"ok": @YES, @"pid": @(getpid())};
                return [req[@"verb"] isEqual:@"cli"] ? MMCLIReply(req) : @{@"error": @"no such verb"};
            } concurrentRequest:^BOOL(NSDictionary *req) { return MMCLIRequestRunsConcurrently(req); } error:&err];
            if (!s) { [a error:@"%@", err]; return MMExitFailed; }
            [a print:@"serving %@", MMCoreSocketPath()];
            fflush(stdout);
            if ([[a word:0] isEqualToString:@"recover"]) {
                dispatch_async(MMQueue(@"core", @"undo.recover", QOS_CLASS_UTILITY), ^{
                    [MMUndo.shared resumeRestartAttempts];
                    puts("restart recovery complete");
                    fflush(stdout);
                });
            }
            dispatch_main();
        }],
        [MMVerbSpec verb:@"_review" usage:@"_review" mutates:NO run:^int(MMArgs *a) {
            MMSnapshot *s = a.snapshot;
            NSMutableDictionary *v = [NSMutableDictionary new];
            for (MMFinding *f in [s findingsFor:@"locohost"]) {
                MMVerdict *x = [MMVerdict new];
                BOOL idle = ![f.facts[@"inUse"] boolValue];
                x.kind = idle ? MMVerdictGo : MMVerdictKeep; x.word = idle ? @"idle" : @"in_use"; x.confidence = 0.95;
                x.findingID = f.findingID; x.fingerprint = f.fingerprint; x.reason = idle ? @"quiet for 3 hours" : @"an agent uses it";
                x.decidedBy = @"model";
                v[f.findingID] = x;
            }
            MMReview *r = [MMReview new];
            r.expert = @"locohost"; r.trigger = @"manual"; r.at = NSDate.date; r.mode = MMModeProactive; r.verdicts = v;
            r.summary = @"One server is quiet.";
            [r save];
            [a print:@"saved"];
            return 0;
        }],
        [MMVerbSpec verb:@"_selftest" usage:@"_selftest" mutates:NO run:^int(MMArgs *a) { return SelfTest(a); }],
    ];
    if (!NSProcessInfo.processInfo.environment[@"SHELL_RESTART_FIXTURE"]) return verbs;
    NSMutableArray *restartVerbs = [verbs mutableCopy];
    for (MMVerbSpec *verb in MMLHVerbs())
        if ([verb.verb isEqual:@"restore"] || [verb.verb isEqual:@"restart"]) [restartVerbs addObject:verb];
    return restartVerbs;
}

static void C(MMArgs *a, NSString *name, id want, id got) { [a print:@"%@\t%@\t%@", name, want ?: @"nil", got ?: @"nil"]; }

static MMWindowAskBar *FindAskBar(NSView *root) {
    if ([root isKindOfClass:MMWindowAskBar.class]) return (MMWindowAskBar *)root;
    for (NSView *v in root.subviews) {
        MMWindowAskBar *found = FindAskBar(v);
        if (found) return found;
    }
    return nil;
}

static BOOL SpinMainUntil(NSTimeInterval seconds, BOOL (^done)(void)) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done() && until.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return done();
}

static NSEvent *ReturnKey(NSWindow *w, BOOL repeat) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                        windowNumber:w ? w.windowNumber : 0 context:nil characters:@"\r"
         charactersIgnoringModifiers:@"\r" isARepeat:repeat keyCode:36];
}

static MMWindowPanel *OpenAskWelcome(MMWindowController **outC, FAskRaceHost **outLogin, NSInteger *models) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    MMSetPref(MMWindowWelcomedKey, nil);
    MMSetPref(MMAskClaudeKey, @NO);
    MMWindowController *c = [MMWindowController new];
    FAskRaceHost *login = [FAskRaceHost new];
    login.controller = c;
    c.shell = login;
    MMWindowPanel *panel = [[MMWindowPanel alloc] initWithHost:c];
    __block NSInteger *mc = models;
    c.onModel = ^(MMWindowModel *m) { if (mc) (*mc)++; [panel show:m]; };
    [panel openInFrame:NSMakeRect(-30000, -30000, MMWindowSize.width, MMWindowSize.height) key:NO];
    [c setOpen:YES];
    MMFacts *facts = [MMFacts generation:1 sample:nil power:nil agents:@[] sessions:@[] worktrees:@[] clutter:@[] git:@{}];
    [c take:[MMSnapshot snapshotFrom:facts experts:@[] reviews:nil holds:nil]];
    *outC = c; *outLogin = login;
    return panel;
}

static void CloseAskWelcome(MMWindowController *c, MMWindowPanel *panel) {
    dispatch_queue_t wq = MMQueue(@"core", @"window", QOS_CLASS_USER_INITIATED);
    [c setOpen:NO];
    [panel emptyOut];
    dispatch_sync(wq, ^{});
    MMSetPref(MMWindowWelcomedKey, nil);
    MMSetPref(MMAskClaudeKey, nil);
}

/// P2-1: Link A on Welcome -> Start -> window queue blocked -> Link B before Start guard ends -> Return immediately
/// after guard ends while queue is STILL held -> release queue -> controller must answer "link B", field empty.
static void CheckAskLinkQueueRace(MMArgs *a) {
    __block NSInteger models = 0;
    MMWindowController *c = nil; FAskRaceHost *login = nil;
    MMWindowPanel *panel = OpenAskWelcome(&c, &login, &models);
    BOOL welcomeReady = SpinMainUntil(5, ^BOOL { return panel.view.showsWelcome && panel.view.model.generation == 1; });
    MMWindowAskBar *bar = FindAskBar(panel.view);
    NSInteger beforeA = models;
    [c askFromLink:@"link A"];
    BOOL gotA = SpinMainUntil(5, ^BOOL { return models > beforeA; }) && panel.view.showsWelcome && bar.field.stringValue.length == 0 && !bar.focused;
    panel.view.welcomeView.arrival = 1;
    MMFixtureStartWelcome(^{ [panel.view.welcomeView.controls.lastObject performClick:nil]; });
    dispatch_queue_t wq = MMQueue(@"core", @"window", QOS_CLASS_USER_INITIATED);
    dispatch_semaphore_t hold = dispatch_semaphore_create(0);
    dispatch_async(wq, ^{ dispatch_semaphore_wait(hold, DISPATCH_TIME_FOREVER); });
    BOOL stillGuarded = !MMWindowTakesPresses(bar.field);
    [c askFromLink:@"link B"];
    BOOL guardEnded = SpinMainUntil(5, ^BOOL { return MMWindowTakesPresses(bar.field); });
    BOOL readyToSubmit = guardEnded && bar.focused && bar.field.currentEditor != nil;
    // Press Return immediately while the window queue is STILL held.
    [bar.field.currentEditor keyDown:ReturnKey(panel, NO)];
    dispatch_semaphore_signal(hold);
    BOOL answered = SpinMainUntil(5, ^BOOL { return panel.view.model.answer != nil; });
    dispatch_sync(wq, ^{});
    SpinMainUntil(0.1, ^BOOL { return NO; });
    BOOL answeredB = answered && [panel.view.model.answer.question isEqualToString:@"link B"]
                     && bar.field.stringValue.length == 0 && (!bar.field.currentEditor || bar.field.currentEditor.string.length == 0);
    CloseAskWelcome(c, panel);
    C(a, @"window: Return after Start guard while window queue is blocked submits superseding link B and leaves Ask empty",
      @"1 1 1 1 1",
      [NSString stringWithFormat:@"%d %d %d %d %d", welcomeReady, gotA, stillGuarded, readyToSubmit, answeredB]);
}

/// Companion check: once Link A has filled unedited after Start guard, a later Link B still replaces unedited Link A,
/// while a user-edited draft stays protected against a subsequent Link C.
static void CheckAskLinkLaterReplace(MMArgs *a) {
    __block NSInteger models = 0;
    MMWindowController *c = nil; FAskRaceHost *login = nil;
    MMWindowPanel *panel = OpenAskWelcome(&c, &login, &models);
    BOOL welcomeReady = SpinMainUntil(5, ^BOOL { return panel.view.showsWelcome && panel.view.model.generation == 1; });
    MMWindowAskBar *bar = FindAskBar(panel.view);
    NSInteger beforeA = models;
    [c askFromLink:@"link A"];
    BOOL gotA = SpinMainUntil(5, ^BOOL { return models > beforeA; }) && panel.view.showsWelcome;
    panel.view.welcomeView.arrival = 1;
    MMFixtureStartWelcome(^{ [panel.view.welcomeView.controls.lastObject performClick:nil]; });
    BOOL filledA = SpinMainUntil(5, ^BOOL {
        return MMWindowTakesPresses(bar.field) && bar.focused && [bar.field.stringValue isEqualToString:@"link A"]
               && [bar.field.currentEditor.string isEqualToString:@"link A"];
    });
    NSInteger beforeB = models;
    [c askFromLink:@"link B"];
    BOOL gotB = SpinMainUntil(5, ^BOOL { return models > beforeB; });
    NSTextView *ed = (NSTextView *)bar.field.currentEditor;
    BOOL replacedB = gotB && bar.focused && ed != nil && [bar.field.stringValue isEqualToString:@"link B"]
                     && [ed.string isEqualToString:@"link B"]
                     && NSEqualRanges(ed.selectedRange, NSMakeRange(@"link B".length, 0));
    [ed insertText:@"!" replacementRange:NSMakeRange(ed.string.length, 0)];
    NSInteger beforeC = models;
    [c askFromLink:@"link C"];
    BOOL gotC = SpinMainUntil(5, ^BOOL { return models > beforeC; });
    BOOL keptDraft = gotC && [bar.field.stringValue isEqualToString:@"link B!"]
                     && [bar.field.currentEditor.string isEqualToString:@"link B!"];
    CloseAskWelcome(c, panel);
    C(a, @"window: a later link replaces an unedited link fill after Start while a user-edited draft stays preserved",
      @"1 1 1 1 1",
      [NSString stringWithFormat:@"%d %d %d %d %d", welcomeReady, gotA, filledA, replacedB, keptDraft]);
}

/// P2-2: Holding Return on Welcome must not auto-submit the deferred link via key-repeat events once Ask takes focus,
/// while a fresh non-repeat Return submits it.
static void CheckAskHoldReturnWelcome(MMArgs *a) {
    __block NSInteger models = 0;
    MMWindowController *c = nil; FAskRaceHost *login = nil;
    MMWindowPanel *panel = OpenAskWelcome(&c, &login, &models);
    BOOL welcomeReady = SpinMainUntil(5, ^BOOL { return panel.view.showsWelcome && panel.view.model.generation == 1; });
    MMWindowAskBar *bar = FindAskBar(panel.view);
    NSInteger beforeA = models;
    [c askFromLink:@"link A"];
    BOOL gotA = SpinMainUntil(5, ^BOOL { return models > beforeA; }) && panel.view.showsWelcome;
    panel.view.welcomeView.arrival = 1;
    // Key-repeat Return on Welcome does not start onboarding; a non-repeat Return does.
    [panel.view keyDown:ReturnKey(panel, YES)];
    BOOL repeatWelcomeIgnored = panel.view.showsWelcome && MMWindowTakesPresses(panel.view.welcomeView.controls.lastObject);
    MMFixtureStartWelcome(^{ [panel.view keyDown:ReturnKey(panel, NO)]; });
    BOOL ready = SpinMainUntil(5, ^BOOL {
        return MMWindowTakesPresses(bar.field) && bar.focused && [bar.field.stringValue isEqualToString:@"link A"];
    });
    NSEvent *repeatRet = ReturnKey(panel, YES);
    [bar.field.currentEditor keyDown:repeatRet];
    [panel sendEvent:repeatRet];
    dispatch_sync(MMQueue(@"core", @"window", QOS_CLASS_USER_INITIATED), ^{});
    SpinMainUntil(0.1, ^BOOL { return NO; });
    BOOL repeatAskIgnored = ready && panel.view.model.answer == nil
                            && [bar.field.stringValue isEqualToString:@"link A"]
                            && [bar.field.currentEditor.string isEqualToString:@"link A"];
    [bar.field.currentEditor keyDown:ReturnKey(panel, NO)];
    BOOL freshAnswered = SpinMainUntil(5, ^BOOL { return panel.view.model.answer != nil; })
                         && [panel.view.model.answer.question isEqualToString:@"link A"]
                         && bar.field.stringValue.length == 0;
    CloseAskWelcome(c, panel);
    C(a, @"window: key-repeat Return never starts Welcome or submits a deferred link while fresh Return submits it",
      @"1 1 1 1 1 1",
      [NSString stringWithFormat:@"%d %d %d %d %d %d", welcomeReady, gotA, repeatWelcomeIgnored, ready, repeatAskIgnored, freshAnswered]);
}

/// P2 TOCTOU: concurrent background askFromLink: calls racing with close/reopen must never drop or overwrite the
/// reopened window's fresh link fill.
static void CheckAskLinkCloseReopenRace(MMArgs *a) {
    MMSetPref(MMWindowWelcomedKey, @YES);
    MMWindowController *c = [MMWindowController new];
    FAskRaceHost *login = [FAskRaceHost new];
    login.controller = c;
    c.shell = login;
    __block NSString *seenFill = nil;
    __block BOOL sawStale = NO;
    c.onModel = ^(MMWindowModel *m) {
        if (!m.askFill) return;
        if ([m.askFill isEqualToString:@"stale"]) sawStale = YES;
        seenFill = m.askFill;
    };
    dispatch_queue_t wq = MMQueue(@"core", @"window", QOS_CLASS_USER_INITIATED);
    dispatch_queue_t bg = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    uint64_t snapGen = MMGraph.shared.current.generation + 1;
    MMFacts *facts = [MMFacts generation:snapGen sample:nil power:nil agents:@[] sessions:@[] worktrees:@[] clutter:@[] git:@{}];
    MMSnapshot *snap = [MMSnapshot snapshotFrom:facts experts:@[] reviews:nil holds:nil];
    [c setOpen:YES];
    NSInteger cycles = 60, freshOK = 0, staleSeen = 0;
    for (NSInteger i = 0; i < cycles; i++) {
        seenFill = nil;
        sawStale = NO;
        dispatch_group_t g = dispatch_group_create();
        for (int t = 0; t < 4; t++) {
            dispatch_group_async(g, bg, ^{
                for (int k = 0; k < 8; k++) [c askFromLink:@"stale"];
            });
        }
        [c setOpen:NO];
        [c setOpen:YES];
        dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
        if (i & 1) {
            [c take:snap];
            dispatch_sync(wq, ^{});
            [c askFromLink:@"fresh"];
        } else {
            [c askFromLink:@"fresh"];
            [c take:snap];
        }
        BOOL got = SpinMainUntil(5, ^BOOL { return [seenFill isEqualToString:@"fresh"]; });
        dispatch_sync(wq, ^{});
        __block BOOL drained = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
        SpinMainUntil(2, ^BOOL { return drained; });
        if (got && [seenFill isEqualToString:@"fresh"] && !sawStale) freshOK++;
        if (sawStale) staleSeen++;
    }
    [c setOpen:NO];
    dispatch_sync(wq, ^{});
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    SpinMainUntil(2, ^BOOL { return done; });
    MMSetPref(MMWindowWelcomedKey, nil);
    C(a, @"window: concurrent background askFromLink racing close/reopen delivers every reopened fresh fill without stale fills",
      [NSString stringWithFormat:@"%ld 0", (long)cycles],
      [NSString stringWithFormat:@"%ld %ld", (long)freshOK, (long)staleSeen]);
}

static NSString *RouteWords(NSString *url) {
    MMRoute *r = MMRouteURL([NSURL URLWithString:url], nil);
    NSArray *kinds = @[@"none", @"quit", @"login-on", @"login-off", @"settings", @"expert", @"ask"];
    NSString *k = kinds[r.kind];
    if (r.kind == MMRouteExpert) k = [NSString stringWithFormat:@"%@ %@ %@", k, r.expert, r.url.absoluteString];
    if (r.words) k = [k stringByAppendingFormat:@" [%@]", [r.words componentsJoinedByString:@" "]];
    if (r.question) k = [k stringByAppendingFormat:@" '%@'", r.question];
    return k;
}

static int SelfTest(MMArgs *a) {
    C(a, @"router: locohost://quit quits", @"quit", RouteWords(@"locohost://quit"));
    C(a, @"router: minmacs://quit quits", @"quit", RouteWords(@"minmacs://quit"));
    C(a, @"router: locohost://login-on is the router's", @"login-on", RouteWords(@"locohost://login-on"));
    C(a, @"router: minmacs://login-off is the router's", @"login-off", RouteWords(@"minmacs://login-off"));
    C(a, @"router: minmacs:// opens Settings", @"settings", RouteWords(@"minmacs://"));
    C(a, @"router: locohost://review goes to LocoHost", @"expert locohost locohost://review [review locohost --now]", RouteWords(@"locohost://review"));
    C(a, @"router: minmacs://locohost/review is the same", @"expert locohost locohost://review [review locohost --now]", RouteWords(@"minmacs://locohost/review"));
    C(a, @"router: minmacs://locohost/quit still quits", @"quit", RouteWords(@"minmacs://locohost/quit"));
    C(a, @"router: minmacs://restore is MinMacs 1.x restore", @"expert minmacs minmacs://restore [restore --expert minmacs]", RouteWords(@"minmacs://restore"));
    C(a, @"router: minmacs://run-now runs tidy", @"expert minmacs minmacs://run-now [tidy minmacs]", RouteWords(@"minmacs://run-now"));
    C(a, @"router: minmacs://run asks first, so no CLI fallback", @"expert minmacs minmacs://run", RouteWords(@"minmacs://run"));
    C(a, @"router: another scheme is not ours", @"none", RouteWords(@"https://quit"));
    C(a, @"router: minmacs://ask?q= carries the decoded question to Ask's field", @"ask 'what is 3000'", RouteWords(@"minmacs://ask?q=what%20is%203000"));
    C(a, @"router: minmacs://ask with no q opens Settings", @"settings", RouteWords(@"minmacs://ask"));
    C(a, @"router: minmacs://ask with an empty q opens Settings", @"settings", RouteWords(@"minmacs://ask?q=%20"));
    C(a, @"router: Info.plist schemes", @"minmacs,locohost,insomnia", [MMURLSchemes() componentsJoinedByString:@","]);

    C(a, @"program: a locohost symlink is locohost", @"locohost", MMProgramName("/x/bin/locohost"));
    C(a, @"program: the bundle binary is minmacs", @"minmacs", MMProgramName("/x/MinMacs.app/Contents/MacOS/MinMacs"));
    C(a, @"program: an unknown name is minmacs", @"minmacs", MMProgramName("/x/bin/mmshell-copy"));
    C(a, @"legacy: locohost list is hosts", @"hosts --json", [MMLegacyWords(@"locohost", @[@"list", @"--json"]) componentsJoinedByString:@" "]);
    C(a, @"legacy: locohost where 3000 is where --port 3000", @"where --port 3000 --json",
      [MMLegacyWords(@"locohost", @[@"where", @"3000", @"--json"]) componentsJoinedByString:@" "]);
    C(a, @"legacy: minmacs plan is tidy minmacs --dry-run", @"tidy minmacs --dry-run --json",
      [MMLegacyWords(@"minmacs", @[@"plan", @"--json"]) componentsJoinedByString:@" "]);
    C(a, @"legacy: no alias for a 2.0 verb", @"nil", MMLegacyWords(@"minmacs", @[@"status"]) ? @"alias" : @"nil");

    C(a, @"login item: never under MINMACS_HOME", @"NO", MMMayRegisterLoginItem(@{@"MINMACS_HOME": @"/tmp/x"}, @"/Applications/MinMacs.app") ? @"YES" : @"NO");
    C(a, @"login item: never outside an .app bundle", @"NO", MMMayRegisterLoginItem(@{}, @"/x/bin") ? @"YES" : @"NO");
    C(a, @"login item: the real app registers", @"YES", MMMayRegisterLoginItem(@{}, @"/Applications/MinMacs.app") ? @"YES" : @"NO");
    C(a, @"login item: this test process may not", @"NO",
      MMMayRegisterLoginItem(NSProcessInfo.processInfo.environment, NSBundle.mainBundle.bundlePath) ? @"YES" : @"NO");
    C(a, @"login item: the first launch adds it by itself only without the menu window, whose welcome asks first", @"YES NO",
      [NSString stringWithFormat:@"%@ %@", MMFirstLaunchAddsLogin(NO) ? @"YES" : @"NO", MMFirstLaunchAddsLogin(YES) ? @"YES" : @"NO"]);
    MMSetPref(@"core.window", nil);
    BOOL windowDefault = MMWindowMode();
    MMSetPref(@"core.window", @NO);
    BOOL windowOff = MMWindowMode();
    MMSetPref(@"core.window", nil);
    C(a, @"window: the menu window is the default, and the pref core.window set to NO brings the menus back", @"YES NO",
      [NSString stringWithFormat:@"%@ %@", windowDefault ? @"YES" : @"NO", windowOff ? @"YES" : @"NO"]);
    // A URL that starts MinMacs asks for Settings before the launch. It waits, and makes no Settings window.
    MMShell *early = [MMShell new];
    [(id<EarlySettings>)early showSettings:nil];
    C(a, @"window: Settings asked for before the launch waits for it and makes no Settings window", @"nil YES",
      [NSString stringWithFormat:@"%@ %@", [early valueForKey:@"settings"] ? @"made" : @"nil", [[early valueForKey:@"settingsWaits"] boolValue] ? @"YES" : @"NO"]);
    C(a, @"icon: an empty field starts hidden", @"0", [MMIconVisibleFor(YES, NO, YES) description]);
    C(a, @"icon: it shows once the field appears", @"1", [MMIconVisibleFor(NO, NO, NO) description]);
    C(a, @"icon: after that the person decides", @"nil", MMIconVisibleFor(YES, YES, NO) ? @"set" : @"nil");
    C(a, @"icon: an empty field later leaves the icon alone", @"nil", MMIconVisibleFor(YES, NO, NO) ? @"set" : @"nil");
    C(a, @"one icon: a hidden expert has no section", @"NO", MMOneIconShows(@"locohost", NO, NO) ? @"YES" : @"NO");
    C(a, @"one icon: an empty field has no section", @"NO", MMOneIconShows(@"locohost", YES, YES) ? @"YES" : @"NO");
    C(a, @"one icon: a visible expert has a section", @"YES", MMOneIconShows(@"locohost", NO, YES) ? @"YES" : @"NO");
    C(a, @"one icon: MinMacs keeps its section", @"YES", MMOneIconShows(@"minmacs", NO, NO) ? @"YES" : @"NO");
    // Hide Icon on the one icon sets the Visible state of its own name, never MinMacs's own item's.
    C(a, @"one icon: its saved position and Visible state are its own", @"minmacs.oneicon minmacs.minmacs",
      [NSString stringWithFormat:@"%@ %@", MMOneIconAutosaveName, MMStatusAutosaveName(@"minmacs")]);
    C(a, @"experts: built-in classes in menu bar order", @"MMMinMacsExpert MMLocoHost MMWorkForestExpert MMNooNooExpert MMInsomniaExpert",
      [MMBuiltInExpertClasses() componentsJoinedByString:@" "]);
    C(a, @"experts: registered once, in order", @"minmacs locohost", [[MMExperts() valueForKey:@"expertID"] componentsJoinedByString:@" "]);
    MMRegisterExpert(MMExperts().lastObject);
    C(a, @"experts: a second registration is ignored", @"2", [@(MMExperts().count) description]);
    C(a, @"experts: MMExpertNamed finds one", @"LocoHost", MMExpertNamed(@"locohost").name);
    C(a, @"socket: the path is in the support folder", @"core.sock", MMCoreSocketPath().lastPathComponent);
    CheckAskLinkQueueRace(a);
    CheckAskLinkLaterReplace(a);
    CheckAskHoldReturnWelcome(a);
    CheckAskLinkCloseReopenRace(a);
    return 0;
}
@end

extern int MMCheckObservatory(void);

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "_observatory")) return MMCheckObservatory();
        [NSFileManager.defaultManager createDirectoryAtPath:Home() withIntermediateDirectories:YES attributes:nil error:nil];
        FSource *src = [FSource new];
        MMSetCLIFactSource(src);
        MMGraph.shared.source = src;
        NSArray *experts = @[@[@"minmacs", @"MinMacs", @"gauge.with.dots.needle.33percent"], @[@"locohost", @"LocoHost", @"server.rack"]];
        for (NSArray *e in experts) {
            FExpert *x = [FExpert new]; x.expertID = e[0]; x.name = e[1]; x.symbol = e[2];
            MMRegisterExpert(x);
        }
        if (NSProcessInfo.processInfo.environment[@"SHELL_RESTART_FIXTURE"])
            for (MMVerbSpec *verb in MMWFVerbs()) MMAddVerb(verb);
        return MMMain(argc, argv);
    }
}
