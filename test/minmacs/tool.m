// The MinMacs expert's test tool. test/minmacs.sh builds it with all of Core, the kit and the expert, under -DMM_TESTS.
// It runs Core cold, as the CLI does: a fact source reads Senses, the registry with the fixture rows only,
// and the sessions under the test's agent homes. The expert's verbs run through their MMVerbSpec blocks.
//   tool verb <apps|status|restore> [words...]   one verb, as `minmacs <verb>` runs it
//   tool cli <apps|status|restore> [words...]    one verb through MMCLIReply, off main, as core.sock runs it in the
//                                                app; prints the reply {status, out, err} as JSON
//   tool stale <bundle-id> <seconds>              snapshot, wait, then quit with the old snapshot's finding
//   tool plan <mode>                              MMPlan over the fixture apps, with a review the list rule made
//   tool list <list> | verdict <id> | serving <id> | undo | render <folder>
//   tool localtab <url>                           yes or no for a localhost host, then the URL's port
// Safety: quit and trim accept only the fixture prefix or, for trim, a synthetic Safari on the test tool's own pid.
// They never accept --all.
// MMM_ROWS names the registry rows. MMM_TABS names the fake tab bridge's file, and MMM_BROWSER the fixture browser.
#import <Cocoa/Cocoa.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import "Core/MMCore.h"
#import "Experts/MinMacs/MMMinMacs.h"
#import "Experts/MinMacs/MMMinMacsSpecs.h"
#import "CLI/MMArgs.h"
#import "CLI/MMCLI.h"
#import "UI/MMUI.h"
#import "UI/MMSpecMenu.h"

static NSString *Env(NSString *k) { return NSProcessInfo.processInfo.environment[k]; }
static NSString *const kSafari = @"com.apple.Safari";

#pragma mark Facts

@interface TSource : NSObject <MMFactSource>
@property (strong) MMRegistry *registry;
@end
@implementation TSource
- (MMFacts *)factsFor:(uint64_t)generation {
    MMSample *s = [MMSenses.shared sampleNow];
    MMPower *p = Env(@"MMM_PRESSURE") ? MMPowerFrom(@{@"memoryPressure": @(Env(@"MMM_PRESSURE").integerValue)}) : MMSenses.shared.power;
    NSArray *agents = self.registry ? [self.registry agentsIn:s power:p] : @[];
    [MMSessions.shared refresh];
    return [MMFacts generation:generation sample:s power:p agents:agents ?: @[] sessions:MMSessions.shared.all ?: @[]
                     worktrees:@[] clutter:@[] git:@{}];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [self factsFor:0]; }
@end

#pragma mark The fake tab bridge

/// Tabs live in a JSON file the test writes: {"tabs": [{pid, window, id, url, title, mode}], "closed": [], "opened": []}.
/// moveHost makes the tab on that host navigate away right before it would close, as a person might.
@interface TBridge : NSObject <MMMinMacsTabBridge>
@property (copy) NSString *path, *moveHost;
@property pid_t defaultPID;
@end
@implementation TBridge
- (NSMutableDictionary *)load {
    NSData *d = [NSData dataWithContentsOfFile:self.path];
    NSMutableDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
    if (![j isKindOfClass:NSMutableDictionary.class]) j = [NSMutableDictionary new];
    for (NSString *k in @[@"tabs", @"closed", @"opened"]) if (![j[k] isKindOfClass:NSMutableArray.class]) j[k] = [NSMutableArray new];
    return j;
}
- (void)save:(NSDictionary *)j {
    [[NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted error:nil] writeToFile:self.path atomically:YES];
}
static NSString *Host(NSString *url) {
    NSString *h = [NSURL URLWithString:url].host.lowercaseString ?: @"";
    return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}
- (NSArray<MMMinMacsTab *> *)tabsOf:(pid_t)pid bundleID:(NSString *)bundleID error:(NSString **)error {
    NSMutableArray *out = [NSMutableArray new];
    for (NSDictionary *t in [self load][@"tabs"]) {
        if ((t[@"pid"] ? [t[@"pid"] intValue] : self.defaultPID) != pid || [t[@"mode"] isEqual:@"incognito"]) continue;
        MMMinMacsTab *x = [MMMinMacsTab new];
        x.url = t[@"url"]; x.title = t[@"title"] ?: t[@"url"]; x.host = Host(x.url);
        x.windowID = t[@"window"]; x.tabID = t[@"id"];
        x.privateWindow = [t[@"private"] boolValue];
        [out addObject:x];
    }
    return out;
}
- (NSArray<MMMinMacsTab *> *)close:(NSArray<MMMinMacsTab *> *)tabs pid:(pid_t)pid bundleID:(NSString *)bundleID {
    NSMutableDictionary *j = [self load];
    NSMutableArray *closed = [NSMutableArray new];
    for (MMMinMacsTab *t in tabs) {
        for (NSMutableDictionary *e in [j[@"tabs"] copy]) {
            if ((e[@"pid"] ? [e[@"pid"] intValue] : self.defaultPID) != pid ||
                ![e[@"window"] isEqual:t.windowID] || ![e[@"id"] isEqual:t.tabID]) continue;
            if (self.moveHost && [Host(e[@"url"]) isEqualToString:self.moveHost]) e[@"url"] = @"https://moved.example.org/";
            if (![e[@"url"] isEqualToString:t.url]) continue;
            [j[@"tabs"] removeObject:e];
            [j[@"closed"] addObject:t.url];
            [closed addObject:t];
        }
    }
    [self save:j];
    return closed;
}
- (NSString *)open:(NSArray<NSString *> *)urls bundleID:(NSString *)bundleID appPath:(NSString *)appPath {
    if (Env(@"MMM_FAIL_OPEN").boolValue) return [NSString stringWithFormat:@"could not open %@", urls.firstObject];
    NSMutableDictionary *j = [self load];
    [j[@"opened"] addObjectsFromArray:urls];
    [self save:j];
    return nil;
}
@end

#pragma mark ScriptingBridge fixtures

@interface TScriptElements : NSObject
- (instancetype)initWithElements:(NSArray *)elements;
@property (readonly) NSArray *elements;
@property (readonly) NSMutableArray *idLookups, *readKeys;
@end

@interface TScriptElement : NSObject
@property (strong) id scriptID;
@property (copy) NSString *mode, *URL, *title;
@property (strong) TScriptElements *tabs;
@property BOOL closed;
@end

@implementation TScriptElement
- (NSError *)lastError { return nil; }
- (id)sendEvent:(AEEventClass)eventClass id:(AEEventID)eventID parameters:(DescType)firstParamCode, ... {
    self.closed = eventClass == 'core' && eventID == 'clos' && firstParamCode == 0;
    return nil;
}
@end

@implementation TScriptElements
- (instancetype)initWithElements:(NSArray *)elements {
    if ((self = [super init])) {
        _elements = [elements copy];
        _idLookups = [NSMutableArray new];
        _readKeys = [NSMutableArray new];
    }
    return self;
}
- (NSArray *)arrayByApplyingSelector:(SEL)selector {
    NSString *key = NSStringFromSelector(selector);
    [self.readKeys addObject:key];
    // As in a bulk ScriptingBridge read, an absent value occupies its slot as NSNull.
    return [self.elements valueForKey:[key isEqualToString:@"id"] ? @"scriptID" : key];
}
- (id)objectWithID:(id)identifier {
    [self.idLookups addObject:identifier ?: NSNull.null];
    for (TScriptElement *element in self.elements) if ([element.scriptID isEqual:identifier]) return element;
    return nil;
}
@end

static int BridgeIDs(NSString *style) {
    BOOL text = [style isEqualToString:@"text"];
    BOOL invalid = [style isEqualToString:@"invalid"];
    NSString *bundleID = @"com.google.Chrome";
    id windowID = text ? @"  window-0042  " : @42;
    id tabID = text ? @"0007" : @7;
    TScriptElement *tab = [TScriptElement new];
    tab.scriptID = tabID;
    tab.URL = @"http://localhost:3000/one";
    NSMutableArray *fixtureTabs = [NSMutableArray new], *fixtureWindows = [NSMutableArray new];
    if (invalid) {
        NSArray *invalidIDs = @[NSNull.null, @"", @" \t\n", @{}, @[], @YES, @0, @1.5];
        // The last entry has one omitted ID at each level.
        for (NSUInteger i = 0; i <= invalidIDs.count; i++) {
            id identifier = i < invalidIDs.count ? invalidIDs[i] : nil;
            TScriptElement *badTab = [TScriptElement new], *badWindow = [TScriptElement new];
            badTab.scriptID = identifier;
            badTab.URL = tab.URL;
            badWindow.scriptID = identifier;
            badWindow.mode = @"normal";
            badWindow.tabs = [[TScriptElements alloc] initWithElements:@[tab]];
            [fixtureTabs addObject:badTab];
            [fixtureWindows addObject:badWindow];
        }
    }
    [fixtureTabs addObject:tab];
    TScriptElement *window = [TScriptElement new];
    window.scriptID = windowID;
    window.mode = @"normal";
    window.tabs = [[TScriptElements alloc] initWithElements:fixtureTabs];
    [fixtureWindows addObject:window];
    TScriptElements *windows = [[TScriptElements alloc] initWithElements:fixtureWindows];
    id<MMMinMacsTabBridge> bridge = MMMinMacsTabBridgeForTestApp(@{@"windows": windows});
    NSString *error = nil;
    NSArray<MMMinMacsTab *> *read = [bridge tabsOf:getpid() bundleID:bundleID error:&error];
    if (error || read.count != 1 || ![read.firstObject.url isEqual:tab.URL] ||
        read.firstObject.windowID != windowID || windows.idLookups.count != 1 || windows.idLookups.firstObject != windowID) {
        fprintf(stderr, "bridge discovery returned unexpected tabs or window IDs\n");
        return 1;
    }
    if (read.firstObject.tabID != tabID) {
        fprintf(stderr, "bridge discovery changed the tab IDs\n");
        return 1;
    }
    [windows.idLookups removeAllObjects];
    NSArray *targets = read;
    if (invalid) {
        MMMinMacsTab *missingID = [MMMinMacsTab new];
        missingID.windowID = windowID;
        missingID.url = tab.URL;
        targets = [read arrayByAddingObject:missingID];
    }
    NSArray *closed = [bridge close:targets pid:getpid() bundleID:bundleID];
    if (closed.count != read.count || !tab.closed || windows.idLookups.count != read.count || windows.idLookups.firstObject != windowID) {
        fprintf(stderr, "bridge close used unexpected window IDs or closed the wrong tabs\n");
        return 1;
    }
    return window.tabs.idLookups.count != 1 || window.tabs.idLookups.firstObject != tabID;
}

static int BridgePrivacy(BOOL safari) {
    NSString *bid = safari ? kSafari : @"com.google.Chrome";
    TScriptElement *tab = [TScriptElement new];
    tab.scriptID = @1;
    tab.URL = @"https://youtube.com/private-fixture";
    TScriptElement *window = [TScriptElement new];
    window.scriptID = @1;
    if (!safari) window.mode = @"incognito";
    window.tabs = [[TScriptElements alloc] initWithElements:@[tab]];
    TScriptElements *windows = [[TScriptElements alloc] initWithElements:@[window]];
    id<MMMinMacsTabBridge> bridge = MMMinMacsTabBridgeForTestApp(@{@"windows": windows});
    if (!bridge) return 1;
    NSString *error = nil;
    NSArray *read = [bridge tabsOf:getpid() bundleID:bid error:&error];
    if (window.tabs.readKeys.count) return 1;
    if (safari ? (read || !error || windows.readKeys.count) : (!read || read.count || error)) return 1;

    MMMinMacsTab *candidate = [MMMinMacsTab new];
    candidate.windowID = window.scriptID;
    candidate.tabID = tab.scriptID;
    candidate.url = tab.URL;
    NSArray *closed = [bridge close:@[candidate] pid:getpid() bundleID:bid];
    return closed.count || tab.closed || window.tabs.idLookups.count || (safari && windows.idLookups.count);
}

#pragma mark Drawing specs with the kit

/// The menu as the app draws it, through Sources/UI/MMSpecMenu, and each row's card, for the layout checks and the PNGs.
static NSMenu *MenuFrom(MMMenuSpec *m, MMSnapshot *s, id<MMExpert> e, NSMutableDictionary<NSString *, MMCard *> *cards,
                        NSMutableDictionary<NSString *, NSMenu *> *cardMenus) {
    MMCardProvider provider = ^MMCardSpec *(NSString *fid) { MMFinding *f = [s finding:fid]; return f ? [e cardFor:f snapshot:s] : nil; };
    for (MMSectionSpec *sec in m.sections) for (MMRowSpec *r in sec.rows) {
        MMCardSpec *c = r.findingID ? provider(r.findingID) : nil;
        if (!c) continue;
        cards[r.findingID] = MMCardFromSpec(c);
        cardMenus[r.findingID] = [cards[r.findingID] menu];
    }
    return MMMenuFromSpec(m, provider, nil, nil);
}

#pragma mark The render fixture

static MMMinMacsApp *App(pid_t pid, NSString *name, NSString *bid, uint64_t mb, double cpu, double energy, NSInteger procs) {
    MMMinMacsApp *a = [MMMinMacsApp new];
    a.name = name; a.bundleID = bid; a.memory = mb << 20; a.cpuPercent = cpu; a.energyRank = energy; a.processCount = procs;
    a.pid = pid; a.startSec = 1761000000; a.pids = @[@(a.pid)];
    return a;
}

static MMMinMacsInput *FixtureInput(MMFacts *facts) {
    MMMinMacsInput *in = [MMMinMacsInput new];
    MMMinMacsApp *figma = App(4204, @"Figma", @"com.figma.Desktop", 1130, 9, 0.4, 6);
    figma.agentName = @"Claude Code";
    MMMinMacsApp *notion = App(4205, @"Notion", @"notion.id", 640, 1, 0.1, 5);
    notion.loopbackPorts = @[@51789];
    in.apps = @[App(4200, @"Spotify", @"com.spotify.client", 1310, 6, 0.6, 9), App(4201, @"Slack", @"com.tinyspeck.slackmacgap", 820, 2, 0.2, 7),
                App(4202, @"Photos", @"com.apple.Photos", 410, 0, 0, 3), App(4203, @"Google Chrome", @"com.google.Chrome", 2450, 18, 1.0, 31),
                figma, notion, App(4206, @"Terminal", @"com.apple.Terminal", 210, 1, 0.05, 2), App(4207, @"Xcode", @"com.apple.dt.Xcode", 1900, 3, 0.3, 4),
                App(4208, @"Linear", @"com.linear", 300, 0, 0.02, 4)];
    MMMinMacsAgent *claude = [MMMinMacsAgent new];
    claude.name = @"Claude Code"; claude.harnessID = @"claude-code"; claude.sessionID = @"fixture-1";
    claude.project = [NSHomeDirectory() stringByAppendingPathComponent:@"code/acme-web"]; claude.why = @"status file busy";
    claude.state = MMAgentWorking; claude.key = (MMProcKey){ 5100, 1761000100 }; claude.memory = 720ull << 20; claude.cpuPercent = 14;
    MMMinMacsAgent *codex = [MMMinMacsAgent new];
    codex.name = @"Codex"; codex.harnessID = @"codex"; codex.sessionID = @"fixture-2";
    codex.project = [NSHomeDirectory() stringByAppendingPathComponent:@"code/orbit-api"]; codex.why = @"newest turn completed";
    codex.state = MMAgentIdle; codex.key = (MMProcKey){ 5200, 1761000200 }; codex.memory = 180ull << 20;
    in.agents = @[claude, codex];
    in.memoryPressure = facts.power.memoryPressure ?: 1;
    in.thermal = NSProcessInfoThermalStateNominal;
    return in;
}

static int Render(NSString *out) {
    [NSApplication sharedApplication];
    [NSFileManager.defaultManager createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil];
    MMMinMacsExpert *e = MMMinMacsExpert.shared;
    e.inputFrom = ^MMMinMacsInput *(MMFacts *f) { return FixtureInput(f); };
    // Slack was asked to quit and did not, and Music was quit an hour ago, so Force Quit and Restore show.
    MMUndoRecord *r = [MMUndo.shared begin:@"minmacs" kind:@"quit" finding:@"minmacs:app:com.tinyspeck.slackmacgap" subject:@"Slack"
                                       why:@"fixture" by:@"manual" parent:nil payload:@{@"relaunch": @{@"bundleID": @"com.tinyspeck.slackmacgap", @"pid": @"4201:1761000000"}}];
    [MMUndo.shared finish:r ok:NO freed:0 error:@"it did not quit"];
    r = [MMUndo.shared begin:@"minmacs" kind:@"quit" finding:@"minmacs:app:com.apple.Music" subject:@"Music"
                         why:@"fixture" by:@"manual" parent:nil payload:@{@"relaunch": @{@"bundleID": @"com.apple.Music", @"pid": @"4100:1761000000"}}];
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    MMFacts *facts = [MMFacts generation:1 sample:nil power:MMPowerFrom(@{@"memoryPressure": @2}) agents:@[] sessions:@[] worktrees:@[] clutter:@[] git:@{}];
    MMSnapshot *s = [MMSnapshot snapshotFrom:facts experts:@[e] reviews:nil holds:nil];
    NSMutableDictionary *cards = [NSMutableDictionary new], *cardMenus = [NSMutableDictionary new];
    // The snapshot was built above, on this thread, as the graph queue builds it. The menu and the cards then read
    // only what it holds: no query of the undo log runs on main while they are drawn.
    NSUInteger queries = MMLogMainThreadQueries();
    MMMenuSpec *spec = [e menuFor:s];
    NSMenu *menu = MenuFrom(spec, s, e, cards, cardMenus);
    (void)[e badgeFor:s]; (void)[e accessibilityStateFor:s];
    queries = MMLogMainThreadQueries() - queries;
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (NSString *p in MMMenuProblems(menu)) [lines addObject:[@"FAIL menu: " stringByAppendingString:p]];
    for (NSString *k in cards) for (NSString *p in [cards[k] layoutProblems]) [lines addObject:[NSString stringWithFormat:@"FAIL card %@: %@", k, p]];
    NSDictionary *names = @{@"minmacs:app:com.spotify.client": @"spotify", @"minmacs:app:com.tinyspeck.slackmacgap": @"slack",
                            @"minmacs:app:com.google.Chrome": @"chrome", @"minmacs:app:com.figma.Desktop": @"figma",
                            @"minmacs:app:notion.id": @"notion", @"minmacs:agent:claude-code:fixture-1": @"agent"};
    NSDictionary<NSString *, NSAppearance *> *aps = MMRenderAppearances();
    BOOL first = YES;
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) {
        NSAppearance *ap = aps[mode];
        if (!ap) { [lines addObject:[@"FAIL appearance missing: " stringByAppendingString:mode]]; continue; }
        NSArray *cut = MMRenderMenu(menu, [out stringByAppendingFormat:@"/minmacs-menu-%@.png", mode], ap);
        if (!cut) [lines addObject:@"FAIL menu PNG not written"];
        if (first && cut.count) [lines addObject:[@"FAIL menu cut off: " stringByAppendingString:[cut componentsJoinedByString:@", "]]];
        for (NSString *k in names) {
            if (!cardMenus[k]) { if (first) [lines addObject:[@"FAIL no card for " stringByAppendingString:k]]; continue; }
            cut = MMRenderMenu(cardMenus[k], [out stringByAppendingFormat:@"/minmacs-card-%@-%@.png", names[k], mode], ap);
            if (!cut) [lines addObject:[@"FAIL card PNG not written: " stringByAppendingString:names[k]]];
            if (first && cut.count) [lines addObject:[NSString stringWithFormat:@"FAIL card %@ cut off: %@", names[k], [cut componentsJoinedByString:@", "]]];
        }
        first = NO;
    }
    // The visible text, so the test can check words and the render check can be read without the PNGs.
    [lines addObject:[NSString stringWithFormat:@"TEXT header %@ %@ | %@", spec.headerBig, spec.headerUnit, spec.headerLine]];
    [lines addObject:[@"TEXT summary " stringByAppendingString:spec.summary]];
    for (MMActionSpec *a in spec.actions) [lines addObject:[NSString stringWithFormat:@"TEXT action %@ | %@", a.title, a.tail ?: @""]];
    for (MMSectionSpec *sec in spec.sections) {
        [lines addObject:[@"TEXT section " stringByAppendingString:sec.title]];
        for (MMRowSpec *row in sec.rows) [lines addObject:[NSString stringWithFormat:@"TEXT row %@ | %@ | %ld", row.name, [row.facts componentsJoinedByString:@" · "], (long)row.mark]];
    }
    for (MMActionSpec *a in spec.more) [lines addObject:[NSString stringWithFormat:@"TEXT more %@ | %@", a.title, a.tail ?: @""]];
    for (NSString *k in [names.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        MMCardSpec *c = [e cardFor:[s finding:k] snapshot:s];
        [lines addObject:[NSString stringWithFormat:@"TEXT card %@ | %@ | %@ %@", names[k], c.title, c.statusWord, c.statusText]];
        for (MMCardFact *f in c.facts) [lines addObject:[NSString stringWithFormat:@"TEXT fact %@ | %@ | %@", names[k], f.label, f.value]];
        for (MMActionSpec *a in c.actions) [lines addObject:[NSString stringWithFormat:@"TEXT cardaction %@ | %@ | %@", names[k], a.title, a.disabledReason ?: @""]];
    }
    [lines addObject:[@"TEXT a11y " stringByAppendingString:[e accessibilityStateFor:s]]];
    [lines addObject:[NSString stringWithFormat:@"TEXT mainqueries %lu", (unsigned long)queries]];
    [[[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:[out stringByAppendingPathComponent:@"checks.txt"]
                                                                                atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return 0;
}

#pragma mark Commands

static MMFinding *AppFinding(MMSnapshot *s, NSString *bid) {
    for (MMFinding *f in [s findingsFor:@"minmacs"]) if ([f.facts[@"bundleID"] isEqual:bid]) return f;
    return nil;
}

static void PrintJSON(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
}

static int ReplaceRules(MMMinMacsRules *rules, NSString *bundleID, NSString *old, NSString *replacement) {
    NSString *path = rules.path;
    NSString *before = MMMinMacsVerdictName([rules verdictFor:bundleID]);
    struct stat original;
    if (stat(path.fileSystemRepresentation, &original) != 0) return 1;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSString *updated = [text stringByReplacingOccurrencesOfString:old withString:replacement];
    NSString *next = [path stringByAppendingString:@".fixture"];
    if (![updated writeToFile:next atomically:YES encoding:NSUTF8StringEncoding error:nil]) return 1;
    struct timespec times[] = {original.st_atimespec, original.st_mtimespec};
    if (utimensat(AT_FDCWD, next.fileSystemRepresentation, times, 0) ||
        rename(next.fileSystemRepresentation, path.fileSystemRepresentation)) return 1;
    printf("%s %s\n", before.UTF8String, MMMinMacsVerdictName([rules verdictFor:bundleID]).UTF8String);
    return 0;
}

@interface TReplacingRulesFile : MMStateFile
@property NSUInteger reads;
@property int renamed;
@end
@implementation TReplacingRulesFile
- (id)read {
    id disk = [super read];
    if (++_reads == 1) {
        NSString *replacement = [self.path stringByAppendingPathExtension:@"replacement"];
        _renamed = rename(replacement.fileSystemRepresentation, self.path.fileSystemRepresentation);
    }
    return disk;
}
@end

static int ReplaceRulesDuringReload(MMMinMacsRules *rules, NSString *bundleID) {
    TReplacingRulesFile *file = [TReplacingRulesFile fileNamed:@"rules" expert:@"minmacs"];
    [rules setValue:file forKey:@"file"];
    [rules reload];
    if (file.renamed != 0 || file.reads != 2) return 1;
    puts(MMMinMacsVerdictName([rules verdictFor:bundleID]).UTF8String);
    return 0;
}

@interface TUnreadableRulesFile : MMStateFile
@property BOOL unreadable;
@property NSUInteger reads;
@end

@implementation TUnreadableRulesFile
- (id)readWithError:(NSError **)error {
    _reads++;
    if (!_unreadable) return [super readWithError:error];
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EIO userInfo:nil];
    return nil;
}
@end

static int RetryRulesAfterReadError(MMMinMacsRules *rules, NSString *bundleID) {
    id good = rules.current;
    if ([rules verdictFor:bundleID] != MMMinMacsKeep) return 1;

    TUnreadableRulesFile *file = [TUnreadableRulesFile fileNamed:@"rules" expert:@"minmacs"];
    [rules setValue:file forKey:@"file"];
    file.unreadable = YES;
    if ([rules setVerdict:MMMinMacsClose forBundleID:bundleID]) return 1;
    [rules reload];
    NSUInteger reads = file.reads;
    if (rules.current != good || [rules verdictFor:bundleID] != MMMinMacsKeep || file.reads != reads) return 1;

    file.unreadable = NO;
    // The error cleared without changing the file. Access retries when the backoff elapses.
    [NSThread sleepForTimeInterval:1.1];
    if (rules.current == good || [rules verdictFor:bundleID] != MMMinMacsKeep) return 1;
    return 0;
}

static MMCardSpec *RuleCard(MMMinMacsExpert *expert, NSString *bid, NSString *group, NSString *verdict) {
    MMFinding *f = [MMFinding expert:@"minmacs" kind:@"app" stableKey:bid build:^(MMFindingBuilder *b) {
        b.title = @"Fixture App";
        b.facts = @{@"bundleID": bid, @"group": group, @"verdict": verdict, @"processes": @1, @"ports": @[@1234]};
    }];
    return [expert cardFor:f snapshot:nil];
}

static int RefuseCardRuleEdits(MMMinMacsExpert *expert, MMMinMacsRules *rules) {
    NSString *closed = @"com.example.menu-close", *kept = @"com.example.menu-keep";
    id good = rules.current;
    if ([rules verdictFor:closed] != MMMinMacsClose || [rules verdictFor:kept] != MMMinMacsKeep) return 1;
    MMCardSpec *closeCard = RuleCard(expert, closed, @"spared", @"close");
    MMCardSpec *keepCard = RuleCard(expert, kept, @"keep", @"keep");
    TUnreadableRulesFile *file = [TUnreadableRulesFile fileNamed:@"rules" expert:@"minmacs"];
    [rules setValue:file forKey:@"file"];
    file.unreadable = YES;
    [rules reload];
    NSUInteger presses = 0;
    for (MMCardSpec *card in @[closeCard, keepCard]) {
        for (MMActionSpec *action in card.actions) {
            if (![@[@"Always Keep", @"Quit on MinMacs", @"Leave Unsorted", @"Close Even When Serving", @"Spare When Serving"]
                  containsObject:action.title]) continue;
            for (NSUInteger i = 0; i < 2; i++) {
                action.run(NO);
                // The same queue the card uses. By the time it reaches here the notice must be in the log.
                dispatch_sync(MMQueue(@"minmacs", @"act", QOS_CLASS_USER_INITIATED), ^{});
                presses++;
                NSArray *notices = [MMLog.shared latest:@"notice" expert:@"minmacs" subject:@"App Rule Could Not Be Saved" since:nil limit:0];
                if (notices.count != presses || rules.current != good) return 1;
            }
        }
    }
    return presses == 12 && ![rules ignoresServing:closed] && [rules ignoresServing:kept] ? 0 : 1;
}

static int SaveBrowserUndoFixture(NSString *kind, NSString *rid, NSString *json, NSString *parent, NSString *state) {
    if (!Env(@"MINMACS_HOME").length || !Env(@"MMM_TABS").length) return 2;
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![payload isKindOfClass:NSDictionary.class]) return 2;
    NSMutableDictionary *body = [@{@"rid": rid, @"expert": @"minmacs", @"state": state, @"kind": kind, @"subject": @"Safari",
                                    @"at": @(NSDate.date.timeIntervalSince1970), @"payload": payload} mutableCopy];
    body[@"parentRid"] = parent;
    if ([state isEqualToString:@"failed"]) body[@"error"] = @"Could not close Private Wrap Title at https://private-wrap.invalid/safari-wrap-url";
    return [MMLog.shared append:@"undo" rid:rid expert:@"minmacs" subject:@"Safari" state:state body:body] ? 0 : 1;
}

static int ReloadRulesAfterParentRemoval(MMMinMacsRules *rules) {
    NSString *home = Env(@"MINMACS_HOME");
    NSString *parent = rules.path.stringByDeletingLastPathComponent;
    if (!home.length || ![parent isEqualToString:[home stringByAppendingPathComponent:@"minmacs"]]) return 2;
    if (![NSFileManager.defaultManager moveItemAtPath:parent toPath:[parent stringByAppendingPathExtension:@"removed"] error:nil]) return 1;
    [rules reload];
    return 0;
}

static int WrapTabs(MMMinMacsExpert *expert, TSource *source, TBridge *bridge, BOOL stale, BOOL safari) {
    __block int result = 1;
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMFacts *facts = [source factsFor:1];
        MMSnapshot *snapshot = [MMSnapshot snapshotFrom:facts experts:@[expert] reviews:nil holds:nil];
        MMWrapUpSubject *subject = [MMWrapUpSubject subjectAt:Env(@"MINMACS_HOME") facts:facts snapshot:nil];
        [subject setValue:@[@3000] forKey:@"serverPorts"];
        MMWrapUpPart *part = [expert wrapUpPartsAfter:@[] subject:subject snapshot:snapshot].firstObject;
        if (stale) {
            printf("%s\n", part ? "planned" : "skipped");
            result = 0;
            return;
        }
        if (!part && !safari) return;
        NSMutableDictionary *j = [bridge load];
        NSMutableDictionary *replacement = [j[@"tabs"][0] mutableCopy];
        replacement[@"title"] = @"Replacement tab";
        // The replacement has the same URL and position. Chromium gives it a new ID, Safari reuses its index.
        if (!safari) replacement[@"id"] = @99;
        j[@"tabs"][0] = replacement;
        [bridge save:j];
        if (!part) { puts("skipped"); result = 0; return; }
        NSString *error = nil;
        MMUndoRecord *r = MMRunAction(part.action, part.policy, nil, @"cli", @"fixture", &error);
        if (r.state != MMUndoDone || !r) { fprintf(stderr, "%s\n", error.UTF8String ?: "missing record"); return; }
        PrintJSON(r.payload);
        result = 0;
    });
    while (dispatch_group_wait(group, DISPATCH_TIME_NOW) != 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return result;
}

#pragma mark The card link under a linked root

/// Issue #122: the Worktree fact of an agent's card, for an agent in a checkout under a root that is a link. dir holds
/// code/shop and a link root to code. The index keeps the checkout as root/shop, and WorkForest names its finding
/// workforest:worktree: and the resolved folder, so the card's link must name that one, whichever name the owner holds.
/// One line per owner: its name, then the fact's link, with dir as @.
static int LinkCard(NSString *dir) {
    NSString *kept = [dir stringByAppendingPathComponent:@"root/shop"], *real = [dir stringByAppendingPathComponent:@"code/shop"];
    MMWorktree *w = [MMWorktree path:kept repo:kept branch:@"main" locked:NO];
    MMFacts *facts = [MMFacts generation:1 sample:nil power:MMPowerFrom(@{@"memoryPressure": @1}) agents:@[] sessions:@[]
                               worktrees:@[w] clutter:@[] git:@{}];
    MMSnapshot *s = [MMSnapshot snapshotFrom:facts experts:@[] reviews:nil holds:nil];
    NSArray<NSArray *> *owners = @[
        @[@"workstream", @(MMOwnerWorkstream), kept],
        @[@"resolved", @(MMOwnerWorkstream), real],
        @[@"worktree", @(MMOwnerWorktree), kept],
        @[@"outside", @(MMOwnerWorkstream), [dir stringByAppendingPathComponent:@"elsewhere"]],
    ];
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (NSArray *o in owners) {
        NSString *key = o[2];
        MMOwner *owner = [MMOwner kind:(MMOwnerKind)[o[1] integerValue] key:key name:key.lastPathComponent path:key parent:nil];
        MMFinding *f = [[MMFinding expert:@"minmacs" kind:@"agent" stableKey:[@"fixture:" stringByAppendingString:o[0]]
                                    build:^(MMFindingBuilder *b) {
            b.title = @"Fixture Agent";
            b.facts = @{@"state": @"working", @"project": kept};
        }] withOwner:owner];
        MMCardSpec *c = [MMMinMacsExpert.shared cardFor:f snapshot:s];
        NSString *link = @"none";
        for (MMCardFact *x in c.facts)
            if ([x.label isEqualToString:@"Worktree"]) link = [NSString stringWithFormat:@"%@ %@", x.linkExpert, x.linkFindingID];
        [lines addObject:[NSString stringWithFormat:@"%@ %@", o[0], [link stringByReplacingOccurrencesOfString:dir withString:@"@"]]];
    }
    printf("%s\n", [lines componentsJoinedByString:@"|"].UTF8String);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: tool <command> ...\n"); return 2; }
        NSMutableArray<NSString *> *args = [NSMutableArray new];
        for (int i = 1; i < argc; i++) [args addObject:@(argv[i])];
        NSString *cmd = args[0];
        if ([cmd isEqualToString:@"bridge-ids"] && args.count == 2) return BridgeIDs(args[1]);
        if ([cmd isEqualToString:@"bridge-privacy"] && args.count == 2) return BridgePrivacy([args[1] isEqualToString:@"safari"]);
        if ([cmd isEqualToString:@"save-browser-undo-fixture"] && args.count >= 4)
            return SaveBrowserUndoFixture(args[1], args[2], args[3], args.count > 4 ? args[4] : nil, args.count > 5 ? args[5] : @"done");
        if ([cmd isEqualToString:@"import-browser-fixture"]) {
            NSString *testHome = Env(@"MINMACS_HOME");
            if (!testHome.length) return 2;
            MMImportLegacy([testHome stringByAppendingPathComponent:@"legacy-browser"]);
            return 0;
        }
        MMMinMacsExpert *e = MMMinMacsExpert.shared;
        if ([cmd isEqualToString:@"render"]) return args.count > 1 ? Render(args[1]) : 2;
        if ([cmd isEqualToString:@"localtab"] && args.count > 1) {
            printf("%s %ld\n", MMMinMacsIsLocalHost([NSURL URLWithString:args[1]].host) ? "yes" : "no", (long)MMMinMacsPortOf(args[1]));
            return 0;
        }
        if ([cmd isEqualToString:@"link-card"] && args.count == 2) return LinkCard(args[1]);
        if ([cmd isEqualToString:@"grace"]) { printf("%g\n", e.grace); return 0; }
        if ([cmd isEqualToString:@"row-facts"]) {
            NSMutableString *first = [@"first" mutableCopy];
            MMRowSpec *row = MMMinMacsRow(@"fixture", (id)@[NSNull.null, @42, @"", first, @"second", @"third", @"fourth"], 0, nil);
            [first appendString:@" changed"];
            PrintJSON(row.facts);
            return 0;
        }
        if ([cmd isEqualToString:@"helper-keys"]) {
            PrintJSON(MMMinMacsHelperKeys(@"/fixture", @[@"watch", @"watch", @"watch#2"]));
            return 0;
        }

        TSource *src = [TSource new];
        if (Env(@"MMM_ROWS").length) src.registry = [[MMRegistry alloc] initWithRowDirectories:@[Env(@"MMM_ROWS")]];
        src.registry.holdSeconds = 0;
        MMGraph.shared.source = src;
        TBridge *bridge = nil;
        if (Env(@"MMM_TABS").length) { bridge = [TBridge new]; bridge.path = Env(@"MMM_TABS"); bridge.moveHost = Env(@"MMM_MOVE_HOST"); MMMinMacsUseTabBridge(bridge); }
        if (Env(@"MMM_BROWSER").length) MMMinMacsAddTestBrowser(Env(@"MMM_BROWSER"));
        NSString *only = Env(@"MMM_ONLY");
        BOOL safariFixture = NO;
        if ([Env(@"MMM_HEADLESS_FIXTURES") isEqualToString:@"1"] && bridge && only.length && [Env(@"MMM_BROWSER") hasPrefix:only]) {
            BOOL wrapSafari = [cmd isEqualToString:@"wrap-safari-tabs"];
            safariFixture = wrapSafari || [Env(@"MMM_SAFARI_FIXTURE") isEqualToString:@"1"];
            NSString *browser = safariFixture ? kSafari : Env(@"MMM_BROWSER");
            bridge.defaultPID = getpid();
            e.inputFrom = ^MMMinMacsInput *(MMFacts *facts) {
                MMMinMacsApp *app = App(getpid(), @"Fixture Browser", browser, 1, 0, 0, 1);
                app.startSec = [facts.sample proc:getpid()].startSec + [Env(@"MMM_STALE") intValue];
                MMMinMacsInput *input = [MMMinMacsInput new];
                input.apps = @[app];
                return input;
            };
            if (wrapSafari || [cmd isEqualToString:@"wrap-tabs"]) return WrapTabs(e, src, bridge, Env(@"MMM_STALE").intValue != 0, wrapSafari);
            if ([cmd isEqualToString:@"restore-fixture"] && args.count == 2) {
                NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:[args[1] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                if (![payload isKindOfClass:NSDictionary.class]) return 2;
                MMUndo *undo = MMUndo.shared;
                MMUndoRecord *r = [undo begin:@"minmacs" kind:@"tabs" finding:@"fixture" subject:@"fixture" why:nil by:@"cli"
                                       parent:nil payload:@{@"reopen": payload}];
                [undo finish:r ok:YES freed:0 error:nil];
                NSString *problem = [undo restore:r.rid];
                PrintJSON(@{@"refused": problem ? @YES : @NO, @"restorable": @([undo record:r.rid].canRestore)});
                return 0;
            }
        }

        if (([cmd isEqualToString:@"verb"] || [cmd isEqualToString:@"cli"]) && args.count > 1) {
            NSArray *words = [args subarrayWithRange:NSMakeRange(2, args.count - 2)];
            MMArgs *parsed = [MMArgs verb:args[1] words:words usage:@"[--only-host <host>]"];
            NSArray *plain = parsed.words;
            BOOL acts = [args[1] isEqualToString:@"apps"] && plain.count && [@[@"quit", @"trim"] containsObject:plain[0]];
            BOOL trimSafariFixture = safariFixture && [plain.firstObject isEqualToString:@"trim"] && plain.count >= 2 && [plain[1] isEqualToString:kSafari];
            if (acts && (!only.length || [parsed has:@"--all"] || plain.count < 2 || (!trimSafariFixture && ![plain[1] hasPrefix:only]))) {
                fprintf(stderr, "tool: quit and trim run only on fixture browsers or apps\n");
                return 9;
            }
        }
        if ([cmd isEqualToString:@"cli"] && args.count > 1) {
            if (![@[@"apps", @"status", @"restore"] containsObject:args[1]]) { fprintf(stderr, "tool: cli runs apps, status or restore\n"); return 2; }
            MMRegisterExpert(e);
            NSArray *words = [args subarrayWithRange:NSMakeRange(1, args.count - 1)];
            __block NSDictionary *r = nil;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                r = MMCLIReply(@{@"cli": words, @"program": @"minmacs", @"cwd": NSFileManager.defaultManager.currentDirectoryPath});
                dispatch_semaphore_signal(done);
            });
            while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW))
                [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            PrintJSON(@{@"status": r[@"status"] ?: @(MMExitFailed), @"out": r[@"out"] ?: @"", @"err": r[@"err"] ?: @""});
            return [r[@"status"] intValue];
        }
        if ([cmd isEqualToString:@"verb"] && args.count > 1) {
            NSArray *words = [args subarrayWithRange:NSMakeRange(2, args.count - 2)];
            for (MMVerbSpec *v in e.verbs) if ([v.verb isEqualToString:args[1]]) {
                MMArgs *a = [MMArgs verb:v.verb words:words usage:v.usage];
                a.inApp = YES; a.noPerson = MMNoPersonAtTerminal(); a.program = @"minmacs"; a.cwd = NSFileManager.defaultManager.currentDirectoryPath;
                return v.run(a);
            }
            fprintf(stderr, "tool: no verb %s\n", args[1].UTF8String);
            return 2;
        }
        if ([cmd isEqualToString:@"stale"] && args.count > 2) {
            if (!only.length || ![args[1] hasPrefix:only]) return 9;
            MMFinding *f = AppFinding([e snapshotNow], args[1]);
            if (!f) { printf("no finding\n"); return 1; }
            printf("old %s\n", f.instanceKey.UTF8String);
            fflush(stdout);
            [NSThread sleepForTimeInterval:args[2].doubleValue];
            __block MMUndoRecord *r = nil; __block NSString *err = nil;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                r = MMRunAction([e actionFor:f step:MMStopTerm], e.policy, nil, @"cli", @"stale test", &err);
                dispatch_semaphore_signal(done);
            });
            dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
            printf("%s\n", r ? "ran" : [@"refused: " stringByAppendingString:err ?: @""].UTF8String);
            return r ? 0 : 1;
        }
        if ([cmd isEqualToString:@"plan"] && args.count > 1) {
            MMSnapshot *s = [e snapshotNow];
            NSMutableArray *mine = [NSMutableArray new];
            for (MMFinding *f in [s findingsFor:@"minmacs"]) if (only.length && [f.facts[@"bundleID"] hasPrefix:only]) [mine addObject:f];
            MMReview *review = [MMReview new];
            review.expert = @"minmacs"; review.at = NSDate.date;
            NSMutableDictionary *verdicts = [NSMutableDictionary new];
            id<MMRule> rule = e.rules.firstObject;
            for (MMFinding *f in mine) { MMVerdict *v = [rule decide:f facts:s.facts]; if (v) verdicts[f.findingID] = v; }
            review.verdicts = verdicts;
            NSInteger mode = MMModeFrom(args[1]);
            for (MMPlanEntry *p in MMPlan(mine, s.facts, review, (MMMode)MAX(0, mode), e.policy))
                printf("%s\t%s\t%s\n", [p.finding.facts[@"bundleID"] UTF8String], p.act ? "act" : "keep", p.why.UTF8String);
            return 0;
        }
        MMMinMacsRules *rules = MMMinMacsRules.shared;
        if ([cmd isEqualToString:@"replace-rules"] && args.count == 4) return ReplaceRules(rules, args[1], args[2], args[3]);
        if ([cmd isEqualToString:@"replace-rules-during-reload"] && args.count == 2) return ReplaceRulesDuringReload(rules, args[1]);
        if ([cmd isEqualToString:@"refuse-card-rule-edits"]) return RefuseCardRuleEdits(e, rules);
        if ([cmd isEqualToString:@"retry-rules-after-read-error"] && args.count == 2) return RetryRulesAfterReadError(rules, args[1]);
        if ([cmd isEqualToString:@"reload-rules-after-parent-removal"]) return ReloadRulesAfterParentRemoval(rules);
        if ([cmd isEqualToString:@"list"] && args.count > 1) {
            NSDictionary *lists = @{@"keep": rules.keep, @"close": rules.close, @"unsorted": rules.unsorted, @"noise": rules.noiseHosts,
                                    @"work": rules.workHosts, @"ignoreServing": rules.ignoreServing};
            for (NSString *x in lists[args[1]]) printf("%s\n", x.UTF8String);
            return 0;
        }
        if ([cmd isEqualToString:@"verdict"] && args.count > 1) { printf("%s\n", MMMinMacsVerdictName([rules verdictFor:args[1]]).UTF8String); return 0; }
        if ([cmd isEqualToString:@"serving"] && args.count > 1) { printf("%s\n", [rules ignoresServing:args[1]] ? "yes" : "no"); return 0; }
        if ([cmd isEqualToString:@"undo"]) {
            NSMutableArray *out = [NSMutableArray new];
            for (MMUndoRecord *r in [MMUndo.shared recent:@"minmacs" limit:100])
                [out addObject:@{@"rid": r.rid, @"kind": r.kind ?: @"", @"state": @[@"pending", @"done", @"failed", @"restored"][r.state],
                                 @"findingID": r.findingID ?: @"", @"by": r.by ?: @"", @"payload": r.payload ?: @{}, @"error": r.error ?: @""}];
            PrintJSON(out);
            return 0;
        }
        fprintf(stderr, "tool: unknown command %s\n", cmd.UTF8String);
        return 2;
    }
}
