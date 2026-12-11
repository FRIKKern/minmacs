// Standalone fixture. Link Sources except Sources/main.m with -fobjc-arc -DMM_TESTS and the frameworks in build.sh.
// Run with a temporary MINMACS_HOME, a tripwire file path and temporary agent and git config paths.
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#import "Shell/MMAsk.h"
#import "Shell/MMPermsController.h"
#import "Shell/MMWindowCLI.h"
#import "Shell/MMWindowJSON.h"
#import "Shell/MMWindowLog.h"

static NSUInteger passed, failed;

static void Check(BOOL ok, NSString *name) {
    if (ok) passed++;
    else { failed++; fprintf(stderr, "FAIL %s\n", name.UTF8String); }
}

static NSDictionary *JSON(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id value = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static NSDictionary *Reply(NSArray<NSString *> *words) { return MMCLIReply(@{@"cli": words}); }
static BOOL Usage(NSArray<NSString *> *words) {
    NSDictionary *reply = Reply(words);
    return [reply[@"status"] intValue] == MMExitUsage && [reply[@"err"] containsString:@"usage:"] && ![reply[@"out"] length];
}

@interface MMFixtureArgs : MMArgs
@end

@implementation MMFixtureArgs
- (MMSnapshot *)snapshot {
    MMFacts *facts = [MMFacts generation:42 sample:nil power:nil agents:@[] sessions:@[] worktrees:@[] clutter:@[] git:@{}];
    return [MMSnapshot snapshotFrom:facts experts:@[] reviews:nil holds:nil];
}
@end

static MMArgs *FixtureArgs(MMVerbSpec *verb, NSArray<NSString *> *words, BOOL inApp) {
    MMArgs *a = [MMFixtureArgs verb:verb.verb words:words usage:verb.usage];
    a.inApp = inApp;
    a.outBuffer = [NSMutableString new];
    a.errBuffer = [NSMutableString new];
    return a;
}

@interface MMFixturePermProbe : NSObject <MMPermProbe>
@property NSUInteger reads;
@end

@implementation MMFixturePermProbe
- (NSInteger)fullDiskAccess { self.reads++; return 1; }
- (void)notificationSettings:(void (^)(MMNoteSettings))done { done((MMNoteSettings){0}); }
- (NSArray<MMAutoTarget *> *)automation { return @[]; }
- (BOOL)settingsWindow:(CGRect *)frame { abort(); }
@end

static void CLIVerbs(void) {
    for (NSArray<NSString *> *words in @[
        @[@"gains", @"--days"], @[@"gains", @"--days= 2"], @[@"gains", @"--days=31"], @[@"gains", @"--dayz=2"],
        @[@"history", @"--days="], @[@"history", @"--days=8\t"], @[@"history", @"--days=9"], @[@"history", @"--days=2x"],
        @[@"performance", @"--json=no"], @[@"performance", @"extra"], @[@"self", @"--window=nan"],
        @[@"self", @"--window=1e400"], @[@"self", @"--window=0.499"], @[@"self", @"--window=60.01"],
        @[@"window", @"--open"], @[@"window", @"--", @"--json"], @[@"window", @"extra"],
        @[@"ask", @"--no-modle", @"what would you fix"], @[@"ask", @"--no-model=false", @"what would you fix"],
        @[@"ask", @"--no-model", @"\n \t"], @[@"permissions", @"open", @"--dry-rnu"],
        @[@"permissions", @"open", @"extra"], @[@"permissions", @"close"]
    ]) Check(Usage(words), [words componentsJoinedByString:@" "]);
    Check(Usage(@[@"gains", @"--days", @"--", @"--days=2"]), @"gains rejects a flag in place of days");
    Check(Usage(@[@"history", @"--days", @"--json", @"--days=2"]), @"history rejects a flag in place of days");
    Check(Usage(@[@"self", @"--window", @"--", @"--window=0.5"]), @"self rejects a flag in place of seconds");

    NSDictionary *gains = Reply(@[@"gains", @"--days=1", @"--json"]);
    Check([gains[@"status"] intValue] == 0 && [JSON(gains[@"out"])[@"byDay"] count] == 1, @"gains equals flag");
    [MMLog.shared addPoint:MMHistoryWeekMemory value:1048576 at:[NSDate dateWithTimeIntervalSinceNow:-7200] bucket:3600];
    NSDictionary *week = Reply(@[@"history", @"--days", @"8", @"--json"]);
    NSDictionary *weekJSON = JSON(week[@"out"]);
    Check([week[@"status"] intValue] == 0 && [weekJSON[@"hours"] intValue] == 192 && [weekJSON[@"held"][@"memory"] intValue] == 1,
          @"history maximum window includes a stored point");
    MMVerbSpec *history = MMFindVerb(@"minmacs", @"history");
    MMArgs *hour = FixtureArgs(history, @[], YES);
    Check(history.run(hour) == 0 && [hour.outBuffer containsString:@"0 of 60 minutes filled"], @"history before the first sample has no filled minutes");

    MMVerbSpec *performance = MMFindVerb(@"minmacs", @"performance");
    MMArgs *perf = FixtureArgs(performance, @[@"--json", @"--dry-run", @"--"], NO);
    int status = performance.run(perf);
    NSDictionary *report = JSON(perf.outBuffer);
    Check(status == 0 && [report[@"generation"] intValue] == 42 && [report[@"app"] isEqual:@NO], @"performance fixture snapshot");

    MMVerbSpec *ask = MMAskVerbSpec();
    MMArgs *question = FixtureArgs(ask, @[@"--json", @"--no-model", @"--", @"what would you fix --today"], NO);
    Check(ask.run(question) == 0 && [JSON(question.outBuffer)[@"question"] hasSuffix:@"--today"], @"ask keeps literal words after --");

    MMFixturePermProbe *probe = [MMFixturePermProbe new];
    MMUsePermProbe(probe);
    MMVerbSpec *permissions = MMPermsVerbSpec();
    MMArgs *cold = FixtureArgs(permissions, @[@"--json"], NO);
    Check(permissions.run(cold) == 0 && JSON(cold.outBuffer)[@"permissions"] == NSNull.null && probe.reads == 0, @"permissions cold skips probes");
    MMArgs *open = FixtureArgs(permissions, @[@"open"], NO);
    Check(permissions.run(open) == MMExitNeedsApp, @"permissions open requires the app");
    MMArgs *dry = FixtureArgs(permissions, @[@"open", @"--dry-run", @"--json"], NO);
    Check(permissions.run(dry) == 0 && [JSON(dry.outBuffer)[@"opened"] isEqual:@NO], @"permissions cold preview");
    NSDictionary *preview = Reply(@[@"permissions", @"open", @"--dry-run", @"--json"]);
    Check([preview[@"status"] intValue] == 0 && [JSON(preview[@"out"])[@"opened"] isEqual:@NO] && probe.reads == 0, @"permissions app preview");
    NSDictionary *read = Reply(@[@"permissions", @"--json"]);
    Check([read[@"status"] intValue] == 0 && [JSON(read[@"out"])[@"permissions"] count] == 3 && probe.reads == 1, @"permissions fake probe");
}

/// What a verb's validate says of words, as MMRunCLI asks it before any ping. NO for a verb without one.
static BOOL Valid(NSString *verb, NSArray<NSString *> *words) {
    MMVerbSpec *v = MMFindVerb(@"minmacs", verb);
    MMArgs *a = [MMArgs verb:verb words:words usage:v.usage];
    a.errBuffer = [NSMutableString new];
    return v.validate && v.validate(a);
}

/// Issue #326: every verb with a closed flag list refuses a bad form in its validate, before the CLI asks the app, and
/// passes a good one. test/shell.sh runs the same forms against an older app's socket and checks that none reaches it.
static void Validate(void) {
    NSDictionary<NSString *, NSArray<NSArray<NSString *> *> *> *bad = @{
        @"ask": @[@[@"--no-modle", @"what would you fix"], @[@"--no-model=false", @"what"], @[@"--no-model", @" \n\t"], @[]],
        @"gains": @[@[@"--dayz=2"], @[@"--days=0"], @[@"--days=31"], @[@"--days", @"--json"], @[@"--json=no"], @[@"week"]],
        @"history": @[@[@"--days=9"], @[@"--days", @"2x"], @[@"--days", @"--", @"--days=2"], @[@"week"]],
        @"performance": @[@[@"--json=no"], @[@"extra"], @[@"--", @"--json"]],
        @"window": @[@[@"--open"], @[@"extra"], @[@"--", @"--json"]],
        @"permissions": @[@[@"close"], @[@"open", @"extra"], @[@"open", @"--dry-rnu"], @[@"--dry-run=1"]],
        @"self": @[@[@"--windw=1"], @[@"--window=0.1"], @[@"--window=nan"], @[@"--window", @"--json"], @[@"now"]],
    };
    NSDictionary<NSString *, NSArray<NSArray<NSString *> *> *> *good = @{
        @"ask": @[@[@"what", @"would", @"you", @"fix"], @[@"--json", @"--no-model", @"--", @"what --today"], @[@"-n", @"why"]],
        @"gains": @[@[], @[@"--days=2", @"--json"], @[@"--days", @"30"], @[@"--dry-run", @"--"]],
        @"history": @[@[], @[@"--days", @"8", @"--json"], @[@"--days=1"]],
        @"performance": @[@[], @[@"--json", @"--dry-run", @"--"]],
        @"window": @[@[], @[@"--json"]],
        @"permissions": @[@[], @[@"--json"], @[@"open"], @[@"open", @"full-disk", @"--dry-run", @"--json"]],
        @"self": @[@[], @[@"--window=0.5", @"--json"], @[@"--window", @"60"]],
    };
    for (NSString *verb in bad) {
        Check(MMFindVerb(@"minmacs", verb).validate != nil, [verb stringByAppendingString:@" has a validate"]);
        for (NSArray *words in bad[verb])
            Check(!Valid(verb, words), [NSString stringWithFormat:@"validate refuses %@ %@", verb, [words componentsJoinedByString:@" "]]);
        for (NSArray *words in good[verb])
            Check(Valid(verb, words), [NSString stringWithFormat:@"validate passes %@ %@", verb, [words componentsJoinedByString:@" "]]);
    }
}

static void SelfSocket(void) {
    NSObject *lock = [NSObject new];
    __block NSDictionary *ping;
    NSString *error = nil;
    MMCoreSocket *socket = [MMCoreSocket serve:^NSDictionary *(NSDictionary *request) {
        if (![request[@"verb"] isEqual:@"ping"]) return @{};
        @synchronized (lock) { return ping; }
    } error:&error];
    Check(socket != nil, error ?: @"fixture socket starts");
    if (!socket) return;

    for (id pid in @[NSNull.null, @[], @(getpid()).stringValue, @(getpid() + 0.5), @((UINT64_C(1) << 32) + getpid())]) {
        @synchronized (lock) { ping = @{@"ok": @YES, @"pid": pid}; }
        NSDictionary *reply = Reply(@[@"self", @"--window=0.5", @"--json"]);
        Check([reply[@"status"] intValue] == MMExitFailed && ![reply[@"out"] length], [NSString stringWithFormat:@"self rejects pid %@", pid]);
    }
    @synchronized (lock) { ping = @{@"ok": @NO, @"pid": @(getpid())}; }
    Check([Reply(@[@"self", @"--window=0.5"])[@"status"] intValue] == MMExitFailed, @"self rejects unsuccessful ping");
    @synchronized (lock) { ping = @{@"ok": @2, @"pid": @(getpid())}; }
    Check([Reply(@[@"self", @"--window=0.5"])[@"status"] intValue] == MMExitFailed, @"self rejects malformed ping status");
    @synchronized (lock) { ping = @{@"ok": @YES, @"pid": @(getpid()), @"version": @"fixture"}; }
    NSDictionary *reply = Reply(@[@"self", @"--window=0.5", @"--json"]);
    NSDictionary *j = JSON(reply[@"out"]);
    Check([reply[@"status"] intValue] == 0 && [j[@"pid"] intValue] == getpid() && [j[@"version"] isEqual:@"fixture"] &&
          [j[@"now"][@"seconds"] doubleValue] == 0.5, @"self measures the fixture process");
    [socket stop];
}

static MMWindowRow *WindowRow(NSString *key, NSString *name, MMWindowKind kind) {
    MMWindowRow *r = [MMWindowRow new];
    r.key = key;
    r.name = name;
    r.kind = kind;
    return r;
}

static void WindowJSON(void) {
    MMWindowRow *workspace = WindowRow(@"workspace", @"Project \"🐙\"\nName", MMWindowWorktree);
    workspace.cpuPercent = INFINITY;
    workspace.workedAt = INFINITY;
    workspace.unmeasured = YES;
    MMWindowRow *server = WindowRow(@"server", @":3100", MMWindowServer);
    server.cpuPercent = 4.567;
    MMWindowRow *process = WindowRow(@"process", @"fixture", MMWindowHelper);
    process.cpuPercent = NAN;
    MMWindowRow *category = WindowRow(@"category", @"Fixture processes", MMWindowSystem);
    category.cpuPercent = INFINITY;
    category.members = @[process];

    MMWindowGroup *disk = [MMWindowGroup new], *memory = [MMWindowGroup new];
    disk.rows = @[workspace];
    memory.key = MMWindowRestGroup;
    memory.rows = @[server, category];
    MMWindowModel *model = [MMWindowModel new];
    model.diskGroups = @[disk];
    model.memoryGroups = @[memory];
    NSData *data = [NSJSONSerialization dataWithJSONObject:model.json options:0 error:nil];
    NSDictionary *j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : @{};
    Check(data != nil, @"window JSON serializes with non-finite numbers");
    NSDictionary *tree = [j[@"disk"] firstObject][@"rows"][0];
    Check(tree[@"cpuPercent"] == NSNull.null && tree[@"workedAt"] == NSNull.null, @"window JSON marks invalid readings null");
    Check(tree[@"bytes"] == NSNull.null && [tree[@"measured"] isEqual:@NO], @"window JSON preserves unknown sizes");
    Check([tree[@"name"] isEqual:workspace.name], @"window JSON preserves quotes, emoji and newline");
    Check([[j[@"memory"] firstObject][@"rows"][0][@"cpuPercent"] isEqual:@4.6], @"window JSON rounds known CPU");
    NSDictionary *rest = [j[@"categories"] lastObject];
    Check(rest[@"cpuPercent"] == NSNull.null && rest[@"processes"][0][@"cpuPercent"] == NSNull.null, @"window categories mark invalid CPU null");
}

static MMLogEntry *LogRow(int64_t row, NSString *table, NSDate *at, NSDictionary *body) {
    MMLogEntry *entry = [MMLogEntry new];
    [entry setValuesForKeysWithDictionary:@{@"row": @(row), @"table": table, @"at": at, @"body": body}];
    if (body[@"rid"]) [entry setValue:body[@"rid"] forKey:@"rid"];
    if (body[@"state"]) [entry setValue:body[@"state"] forKey:@"state"];
    return entry;
}

static MMLogEntry *Failure(int64_t row, NSString *kind, NSDate *at, NSString *name, NSString *error) {
    return LogRow(row, @"undo", at, @{@"rid": @(row).stringValue, @"kind": kind, @"state": @"failed",
                                      @"at": @(at.timeIntervalSince1970), @"subject": name, @"error": error});
}

@interface MMFixtureLog : MMLog
@property NSArray<MMLogEntry *> *fixtureRows;
@property NSUInteger pages;
@end

@implementation MMFixtureLog
- (NSArray<MMLogEntry *> *)rows:(NSArray<NSString *> *)tables before:(int64_t)before limit:(NSUInteger)limit {
    self.pages++;
    NSMutableArray *page = [NSMutableArray new];
    for (MMLogEntry *row in self.fixtureRows) {
        if (before && row.row >= before) continue;
        [page addObject:row];
        if (page.count == limit) break;
    }
    return page;
}
@end

static void Logs(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:1770000000];
    NSArray *failures = @[Failure(3, @"trash", now, @"first", @"\U00010428 reason"),
                          Failure(2, @"trash", now, @"second", @"\U00010428 reason")];
    MMWindowLogEntry *fold = MMWindowLogFrom(failures, now, 1, 0, 0).entries.firstObject;
    Check([fold.sentence containsString:@"2 items"] && [fold.more isEqual:@"first and second."], @"log limit retains the last failure fold");
    Check([fold.sentence containsString:@"\U00010400 reason"], @"log capitalizes a supplementary letter");
    NSArray *collision = @[Failure(3, @"trash", now, @"first", @"one\ntwo"), Failure(2, @"trash\none", now, @"second", @"two")];
    Check(MMWindowLogFrom(collision, now, 2, 0, 0).entries.count == 2, @"log separates distinct failure keys");

    NSMutableArray *grouped = [NSMutableArray new];
    for (int64_t i = 13; i > 0; i--) [grouped addObject:Failure(i, @"trash", now, i == 1 ? @"item" : @"group*", @"reason")];
    MMWindowLogEntry *many = MMWindowLogFrom(grouped, now, 1, 0, 0).entries.firstObject;
    Check([many.more hasSuffix:@"and 1 more."] && [many.sentence containsString:@"13 items"], @"log counts failures beyond the preview");

    NSDictionary *quiet = @{@"trigger": @"schedule", @"calls": @[@{@"uncached": @1}, @{@"uncached": NSNull.null}]};
    NSMutableArray *rows = [NSMutableArray arrayWithObject:LogRow(602, @"review", now, quiet)];
    for (int64_t i = 601; i > 1; i--) [rows addObject:LogRow(i, MMLogNoticeTable, now, @{@"title": @"Fixture"})];
    [rows addObject:LogRow(1, @"review", now, quiet)];
    MMFixtureLog *log = [MMFixtureLog new];
    log.fixtureRows = rows;
    MMWindowLog *view = MMWindowLogRead(log, now, 1, 0);
    MMWindowLogEntry *reviews = view.entries.firstObject;
    Check(view.entries.count == 1 && [reviews.key isEqual:@"reviews:1"] && reviews.tokens == 2 && log.pages == 2,
          @"log includes same-day reviews beyond the first page");
    Check(MMWindowLogRead(log, now, 0, 0).entries.count == 0 && log.pages == 2, @"zero log limit reads no pages");

    NSArray *damaged = @[LogRow(3, @"investigate", now, @{@"usage": @{@"uncached": @[]}}),
                         LogRow(2, MMLogSettingTable, now, @{@"key": MMUnattendedKey, @"new": NSNull.null}),
                         LogRow(1, MMLogQuietTable, now, @{@"pid": NSNull.null})];
    NSArray<MMWindowLogEntry *> *entries = MMWindowLogFrom(damaged, now, 3, 0, 0).entries;
    Check(entries.count == 3 && entries.firstObject.tokens == 0 && ![entries.lastObject.sentence containsString:@"pid 0"],
          @"log accepts malformed optional fields");
    NSDictionary *large = @{@"trigger": @"schedule", @"calls": @[@{@"uncached": @(NSIntegerMax)}, @{@"uncached": @10}]};
    NSArray *overflow = @[LogRow(2, @"review", now, large), LogRow(1, @"review", now, large)];
    Check(MMWindowLogFrom(overflow, now, 1, 0, 0).entries.firstObject.tokens == NSIntegerMax, @"log token totals stay in range");
    NSMutableArray *skips = [NSMutableArray arrayWithObject:NSNull.null];
    for (NSUInteger i = 0; i < 13; i++)
        [skips addObject:@{@"subject": @"fixture", @"why": [NSString stringWithFormat:@"reason %lu", (unsigned long)i], @"as": @"kept"}];
    MMLogEntry *run = LogRow(1, MMLogRunTable, now, @{@"what": MMLogRunFixEverything, @"skipped": skips});
    MMWindowLogEntry *runEntry = MMWindowLogFrom(@[run], now, 1, 0, 0).entries.firstObject;
    Check([runEntry.more hasSuffix:@"And 1 more."] && [MMWindowLogEntryJSON(runEntry)[@"skipped"] count] == 13,
          @"log run keeps the structured skips when the text is shortened");
}

static void Ask(void) {
    MMWindowRow *server = WindowRow(@"server", @":3001 Web", MMWindowServer);
    MMWindowRow *unicode = WindowRow(@"unicode", @"\U00010428\U00010429\U0001042A", MMWindowWorktree);
    MMWindowGroup *group = [MMWindowGroup new];
    group.rows = @[server, unicode];
    MMAskWorld *world = [MMAskWorld new];
    world.model = [MMWindowModel new];
    world.model.memoryGroups = @[group];
    world.now = NSDate.date;
    Check(!MMAskTier0(@"keep :300", world).suggest, @"ask requires a whole port");
    Check([MMAskTier0(@"keep :3001", world).suggest.target isEqual:@"server"], @"ask matches a full port");
    Check([MMAskTier0(@"what is \U00010400\U00010401\U00010402", world).row isEqual:@"unicode"], @"ask matches supplementary letters");
    NSString *prefix = [@"x" stringByPaddingToLength:MMAskMost - 1 withString:@"x" startingAtIndex:0];
    Check([MMAskQuestion([prefix stringByAppendingString:@"🐙x"]) isEqual:prefix], @"ask clips before a split character");

    NSString *rid = @"--name with 'quotes'";
    world.rows = @[LogRow(1, @"undo", world.now, @{@"rid": rid, @"kind": @"stop", @"state": @"done",
                                                 @"at": @(world.now.timeIntervalSince1970), @"subject": @"fixture",
                                                 @"payload": @{@"restart": @{@"command": @"fixture", @"cwd": MMSupportDir()}}})];
    Check([MMAskTier0(@"undo last", world).suggest.command isEqual:@"minmacs restore -- '--name with '\\''quotes'\\'''"],
          @"ask quotes undo arguments and separates option-like ids");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (!getenv("MINMACS_HOME") || !getenv("MINMACS_PREFS_TRIPWIRE") || !getenv("CLAUDE_CONFIG_DIR") ||
            !getenv("CODEX_HOME") || !getenv("GIT_CONFIG_GLOBAL")) return 2;
        MMAddVerb(MMAskVerbSpec());
        MMAddVerb(MMPermsVerbSpec());
        MMAddVerb(MMWindowVerbSpec());
        if (argc > 1) return MMRunCLI(argc, argv);
        MMSetPref(MMAskClaudeKey, @NO);
        CLIVerbs();
        Validate();
        SelfSocket();
        WindowJSON();
        Logs();
        Ask();
        printf("%lu passed / %lu failed\n", (unsigned long)passed, (unsigned long)failed);
        return failed ? 1 : 0;
    }
}
