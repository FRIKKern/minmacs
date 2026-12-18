// The model call of the review broker, patterns P39, P40 and P42.
// Ported from WorkForest's Review.m, which LocoHost's Review.m shares line for line, with three changes:
// every call gets its own temp folder, the usage is split as the CLI reports it, and the input is compacted.
#import "Core/MMStabilization.h"
#import "Core/Review/MMReview.h"
#import "Core/Review/MMInvestigate.h"
#import "Core/Know/MMGit.h"
#import "Core/Store/MMStore.h"
#import "Core/Runtime/MMRuntime.h"
#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

static const NSTimeInterval kTimeout = 240;

@interface MMModelStop ()
- (BOOL)hold:(NSTask *)t;
@end

/// <support folder>/review, made on first use.
static NSString *MMReviewDir(void) { return MMExpertDir(@"review"); }

#pragma mark - Usage

@interface MMUsage ()
@property (readwrite) NSInteger input, cacheWrite5m, cacheWrite1h, cacheRead, output, thinking;
@property (readwrite) double listCostUSD, seconds;
@property (readwrite, copy) NSString *model;
@end

@implementation MMUsage

- (NSInteger)uncached { return self.input + self.cacheWrite5m + self.cacheWrite1h + self.output; }

- (NSDictionary *)json {
    return @{@"model": self.model ?: @"", @"input": @(self.input), @"cache_write_5m": @(self.cacheWrite5m),
             @"cache_write_1h": @(self.cacheWrite1h), @"cache_read": @(self.cacheRead), @"output": @(self.output),
             @"thinking": @(self.thinking), @"uncached": @(self.uncached), @"list_cost_usd": @(self.listCostUSD),
             @"seconds": @(self.seconds)};
}

+ (instancetype)fromJSON:(NSDictionary *)j {
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    MMUsage *u = [MMUsage new];
    u.model = [j[@"model"] isKindOfClass:NSString.class] ? j[@"model"] : nil;
    u.input = [j[@"input"] integerValue]; u.cacheWrite5m = [j[@"cache_write_5m"] integerValue];
    u.cacheWrite1h = [j[@"cache_write_1h"] integerValue]; u.cacheRead = [j[@"cache_read"] integerValue];
    u.output = [j[@"output"] integerValue]; u.thinking = [j[@"thinking"] integerValue];
    u.listCostUSD = [j[@"list_cost_usd"] doubleValue]; u.seconds = [j[@"seconds"] doubleValue];
    return u;
}

/// The sum of two calls. The model is the second one's when it has one.
- (MMUsage *)adding:(MMUsage *)o {
    if (!o) return self;
    MMUsage *u = [MMUsage new];
    u.input = self.input + o.input; u.cacheWrite5m = self.cacheWrite5m + o.cacheWrite5m;
    u.cacheWrite1h = self.cacheWrite1h + o.cacheWrite1h; u.cacheRead = self.cacheRead + o.cacheRead;
    u.output = self.output + o.output; u.thinking = self.thinking + o.thinking;
    u.listCostUSD = self.listCostUSD + o.listCostUSD; u.seconds = self.seconds + o.seconds;
    u.model = o.model.length ? o.model : self.model;
    return u;
}

/// The usage in `claude -p --output-format json`. Cache writes are split by TTL when the CLI says how.
/// A write it does not split goes to the TTL the call asked for, and to one hour when it asked for none,
/// since Claude Code asks for one hour on a subscription. Research F, sections 1.2 and 2.1.
+ (instancetype)fromClaude:(NSDictionary *)j ttl:(NSString *)ttl {
    MMUsage *u = [MMUsage new];
    NSDictionary *x = [j[@"usage"] isKindOfClass:NSDictionary.class] ? j[@"usage"] : @{};
    u.input = [x[@"input_tokens"] integerValue];
    u.cacheRead = [x[@"cache_read_input_tokens"] integerValue];
    u.output = [x[@"output_tokens"] integerValue];
    NSDictionary *details = [x[@"output_tokens_details"] isKindOfClass:NSDictionary.class] ? x[@"output_tokens_details"] : @{};
    u.thinking = [details[@"thinking_tokens"] integerValue];
    NSInteger writes = [x[@"cache_creation_input_tokens"] integerValue];
    NSDictionary *split = [x[@"cache_creation"] isKindOfClass:NSDictionary.class] ? x[@"cache_creation"] : @{};
    u.cacheWrite5m = [split[@"ephemeral_5m_input_tokens"] integerValue];
    u.cacheWrite1h = [split[@"ephemeral_1h_input_tokens"] integerValue];
    NSInteger rest = writes - u.cacheWrite5m - u.cacheWrite1h;
    if (rest > 0) { if ([ttl isEqualToString:@"5m"]) u.cacheWrite5m += rest; else u.cacheWrite1h += rest; }
    u.listCostUSD = [j[@"total_cost_usd"] doubleValue];
    return u;
}

@end

#pragma mark - Answer

@interface MMAnswer ()
@property (readwrite) NSDictionary *json;
@property (readwrite, copy) NSString *model, *error, *note;
@property (readwrite) MMUsage *usage;
@end

@implementation MMAnswer @end

#pragma mark - Running a CLI

/// A CLI by name: the test variable, the pref, the usual install paths, then a login shell's PATH.
/// The test variable wins even when it names nothing, so a test never reaches the real CLI.
static NSString *FindTool(NSString *name, NSString *envKey, NSString *prefKey, NSArray<NSString *> *paths) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *env = NSProcessInfo.processInfo.environment[envKey];
    if (env.length) return env;
#ifdef MM_TESTS
    // A fixture without a tool override must never fall through to an installed CLI.
    return nil;
#endif
    id pref = MMPref(prefKey);
    if ([pref isKindOfClass:NSString.class] && [fm isExecutableFileAtPath:pref]) return pref;
    for (NSString *p in paths)
        if ([fm isExecutableFileAtPath:p.stringByExpandingTildeInPath]) return p.stringByExpandingTildeInPath;
    // Last resort: ask a login shell, which knows the person's PATH. whence -p skips aliases.
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/bin/zsh"]; t.arguments = @[@"-lc", [@"whence -p " stringByAppendingString:name]];
    NSData *out = nil;
    MMRunResult r = MMRunTask(t, nil, 5, &out, NULL);   // a slow login shell gets 5 seconds
    if (r.status != 0 || !out) return nil;
    NSString *p = [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding]
                   stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [fm isExecutableFileAtPath:p] ? p : nil;
}

/// A fresh folder for one call, under <support>/review/calls. Parallel calls never share a file.
static NSString *CallDir(void) {
    NSString *root = [MMReviewDir() stringByAppendingPathComponent:@"calls"];
    MMMakeFolders(root);
    char tmpl[PATH_MAX];
    snprintf(tmpl, sizeof tmpl, "%s/call.XXXXXX", root.fileSystemRepresentation);
    return mkdtemp(tmpl) && MMOwnerOpensMadeFolder(AT_FDCWD, tmpl) ? @(tmpl) : nil;
}

/// Runs a CLI with input on stdin, in cwd, with the given variables removed and env added.
/// Returns NO with *error set when it could not start or did not finish in time.
/// timeout 0 is kTimeout. A stop that is pressed sends the running child SIGTERM, and the call then says it was stopped.
static BOOL Run(NSString *path, NSArray *args, NSData *input, NSString *cwd, NSDictionary *add, BOOL (^drop)(NSString *key),
                NSTimeInterval timeout, MMModelStop *stop, NSData **outData, NSData **errData, int *status, NSString **error) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:path];
    t.arguments = args;
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    for (NSString *k in env.allKeys) if (drop(k)) [env removeObjectForKey:k];
    env[@"PATH"] = [NSString stringWithFormat:@"%@:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", [@"~/.local/bin" stringByExpandingTildeInPath]];
    [env addEntriesFromDictionary:add ?: @{}];
    t.environment = env;
    t.currentDirectoryURL = [NSURL fileURLWithPath:cwd];   // a fresh folder, so no project CLAUDE.md or AGENTS.md is picked up
    // MMRunTask feeds stdin and drains both pipes on one thread. Past the limit it sends SIGTERM, then SIGKILL
    // one second later, and closes the pipes, so no reader outlives the call.
    NSData *o = nil, *x = nil;
    NSTimeInterval limit = timeout > 0 ? timeout : kTimeout;
    if (stop && ![stop hold:t]) { *error = @"stopped"; return NO; }
    MMRunResult r = MMRunTask(t, input ?: NSData.data, limit, &o, &x);
    [stop hold:nil];
    if (stop.stopped) { *error = @"stopped"; return NO; }
    if (!r.didRun) { *error = [NSString stringWithFormat:@"could not start %@", path.lastPathComponent]; return NO; }
    if (r.timedOut) {
        *error = [NSString stringWithFormat:@"%@ did not answer within %.0f seconds", path.lastPathComponent, limit];
        return NO;
    }
    *outData = o; *errData = x; *status = r.status;
    return YES;
}

static NSString *Trimmed(NSData *d, NSUInteger max) {
    NSString *s = [[[NSString alloc] initWithData:d ?: NSData.data encoding:NSUTF8StringEncoding] ?: @""
                   stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s.length <= max) return s;
    // Cut before a character that does not fit whole. An emoji is two UTF-16 units, and its first half alone is no
    // character: the review's JSON could not carry the error then.
    return [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:max].location];
}

static NSString *JSONText(id obj) { return [[NSString alloc] initWithData:MMReviewJSON(obj) encoding:NSUTF8StringEncoding]; }

#pragma mark - Claude

/// What one claude call needs. tools "" turns every tool off. schema nil asks for words. cwd nil makes a fresh folder.
@interface MMClaudeCall : NSObject
@property (copy) NSString *model, *system, *tools, *effort, *ttl, *cwd;
@property NSDictionary *schema;
@property id identity;
@property (copy) NSString *allowed;                     // --allowedTools; nil takes tools
@property (copy) NSArray<NSString *> *extra;            // more flags, such as --mcp-config
@property NSTimeInterval timeout;                       // 0 is kTimeout
@property (strong) MMReviewRequest *request;
@property (copy) NSString *expert;
@property (strong) MMModelStop *stop;                   // nil: the call cannot be stopped
@end
@implementation MMClaudeCall @end

// These aliases support --max-budget-usd and report total_cost_usd. An unknown price (including
// Codex, which reports tokens alone) must never be treated as a free call.
BOOL MMReviewPriced(NSString *model) {
    return [MMReviewModelNames() containsObject:model ?: @""];
}

static BOOL Allowed(MMClaudeCall *c) {
    return MMModelExecutionAllowed() && MMReviewPriced(c.model) && (!c.request || MMReviewPermitted(c.request)) &&
        [MMBudget.shared allows:c.request.trigger ?: @"manual"];
}

@interface MMBudget (MMReservations)
- (MMStateFile *)holdsToday;
- (double)reserve:(NSString *)key inFile:(MMStateFile *)file;
@end

static NSDictionary *RunClaude(MMAnswer *a, NSString *claude, MMClaudeCall *c, NSData *prompt, double limit) {
    NSMutableArray *args = [@[@"-p", @"--model", c.model, @"--output-format", @"json", @"--tools", c.tools ?: @"",
                              @"--no-session-persistence", @"--strict-mcp-config", @"--setting-sources", @"",
                              @"--system-prompt", c.system ?: @""] mutableCopy];
    [args addObjectsFromArray:@[@"--max-budget-usd", [NSString stringWithFormat:@"%.4f", limit]]];
    if (c.effort.length) [args addObjectsFromArray:@[@"--effort", c.effort]];
    if (c.schema) [args addObjectsFromArray:@[@"--json-schema", JSONText(c.schema)]];
    NSString *allowed = c.allowed ?: c.tools;
    if (allowed.length) [args addObjectsFromArray:@[@"--allowedTools", allowed]];
    if (c.extra.count) [args addObjectsFromArray:c.extra];
    // The person's own Claude login, never an API key from the environment, and not a nested session of the agent that launched us.
    NSArray *dropped = @[@"ANTHROPIC_API_KEY", @"ANTHROPIC_AUTH_TOKEN", @"CLAUDECODE", @"CLAUDE_CODE_ENTRYPOINT", @"CLAUDE_CODE_SSE_PORT"];
    NSDictionary *add = c.ttl.length ? @{@"CLAUDE_CODE_PROMPT_CACHE_TTL": c.ttl} : nil;
    NSString *dir = c.cwd ? nil : CallDir();
    NSData *out, *err; int status; NSString *e = nil;
    a.model = c.model;
    NSDate *start = NSDate.date;
    if (!MMModelExecutionAllowed() || (c.request && !MMReviewPermitted(c.request))) {
        if (dir) [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        a.error = @"The mode changed before the call.";
        return nil;
    }
    BOOL ran = Run(claude, args, prompt, c.cwd ?: dir ?: NSTemporaryDirectory(), add,
                   ^BOOL(NSString *k) { return [dropped containsObject:k]; }, c.timeout, c.stop, &out, &err, &status, &e);
    if (dir) [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    if (!ran) { a.error = e; return nil; }

    NSDictionary *j = out.length ? [NSJSONSerialization JSONObjectWithData:out options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class]) {
        NSString *msg = Trimmed(err.length ? err : out, 300);
        a.error = msg.length ? msg : [NSString stringWithFormat:@"claude exited with status %d", status];
        return nil;
    }
    id cost = j[@"total_cost_usd"];
    if (![cost isKindOfClass:NSNumber.class] || !isfinite([cost doubleValue]) || [cost doubleValue] < 0 ||
        CFGetTypeID((__bridge CFTypeRef)cost) == CFBooleanGetTypeID() || (![j[@"is_error"] boolValue] && ![cost doubleValue])) {
        a.error = @"The model did not report a price.";
        return nil;
    }
    NSDictionary *usage = [j[@"usage"] isKindOfClass:NSDictionary.class] ? j[@"usage"] : nil;
    if (!usage || (![j[@"is_error"] boolValue] && (!usage[@"input_tokens"] || !usage[@"output_tokens"]))) {
        a.error = @"The model did not report token usage.";
        return nil;
    }
    for (NSString *field in @[@"input_tokens", @"output_tokens", @"cache_read_input_tokens", @"cache_creation_input_tokens",
                               @"cache_creation.ephemeral_5m_input_tokens", @"cache_creation.ephemeral_1h_input_tokens",
                               @"output_tokens_details.thinking_tokens"]) {
        NSArray *path = [field componentsSeparatedByString:@"."];
        id n = usage[path.firstObject];
        if (n && path.count == 2) n = [n isKindOfClass:NSDictionary.class] ? n[path.lastObject] : NSNull.null;
        if (n && (![n isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID() ||
                  !isfinite([n doubleValue]) || [n doubleValue] < 0 || [n doubleValue] > INT_MAX || [n doubleValue] != [n integerValue])) {
            a.error = @"The model returned invalid token usage.";
            return nil;
        }
    }
    MMUsage *u = [MMUsage fromClaude:j ttl:c.ttl];
    u.model = c.model; u.seconds = -start.timeIntervalSinceNow;
    a.usage = u;
    if ([j[@"is_error"] boolValue]) { a.error = [j[@"result"] description] ?: @"claude reported an error"; return nil; }
    if (!c.schema) return [j[@"result"] isKindOfClass:NSString.class] ? @{@"text": j[@"result"]} : nil;
    id so = j[@"structured_output"];
    if (![so isKindOfClass:NSDictionary.class]) {
        NSData *d = [[j[@"result"] description] dataUsingEncoding:NSUTF8StringEncoding];
        so = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    }
    if (![so isKindOfClass:NSDictionary.class]) { a.error = @"the answer did not match the schema"; return nil; }
    return so;
}

// BatchInput may move equal ages into all or ws as they round. Reassemble the
// facts for the hash only, leaving the model's prompt and policy thresholds intact.
static NSDictionary *ReviewIdentity(NSDictionary *input) {
    if (!input[@"blocks"]) return input;
    NSArray *ages = @[@"uptime_minutes", @"minutes_since_activity", @"watched_minutes", @"repo_touched_minutes_ago",
                      @"last_commit_days_ago", @"created_days_ago", @"newest_file_days_ago", @"quiet_days"];
    NSMutableArray *blocks = [NSMutableArray new];
    for (NSDictionary *block in input[@"blocks"]) {
        NSMutableArray *findings = [NSMutableArray new];
        for (NSDictionary *finding in block[@"f"]) {
            NSMutableDictionary *facts = [NSMutableDictionary dictionaryWithDictionary:input[@"all"] ?: @{}];
            [facts addEntriesFromDictionary:block[@"ws"] ?: @{}];
            [facts addEntriesFromDictionary:finding];
            [facts removeObjectsForKeys:ages];
            if ([facts[@"agent_session"] isKindOfClass:NSDictionary.class]) {
                NSMutableDictionary *session = [facts[@"agent_session"] mutableCopy];
                [session removeObjectsForKeys:@[@"started_minutes_ago", @"last_active_minutes_ago"]];
                facts[@"agent_session"] = session;
            }
            [findings addObject:facts];
        }
        [blocks addObject:@{@"w": block[@"w"] ?: NSNull.null, @"f": findings}];
    }
    return @{@"blocks": blocks};
}

// Hash the logical request, excluding the broker clock, audit filename and
// process-specific paths. Persist only the digest. A changed finding is a new request.
static NSString *RequestKey(MMClaudeCall *c) {
    NSMutableDictionary *versions = [NSMutableDictionary new];
    for (MMFinding *f in c.request.findings) {
        if (f.findingID.length) versions[f.findingID] = @[f.instanceKey ?: @"", f.fingerprint ?: @""];
    }
    NSArray *parts = @[c.expert, c.model, c.system ?: @"", c.schema ?: @{}, c.effort ?: @"", c.identity, versions];
    if (![NSJSONSerialization isValidJSONObject:parts]) return nil;
    NSData *bytes = MMReviewJSON(parts);
    if (!bytes.length || bytes.length > UINT32_MAX) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    return [[NSData dataWithBytes:digest length:sizeof digest] base64EncodedStringWithOptions:0];
}

static NSDictionary *AskClaude(MMAnswer *a, MMClaudeCall *c, NSData *(^prompt)(void)) {
    if (!Allowed(c)) { a.error = @"The model price, mode or review budget does not permit a call."; return nil; }
    NSString *claude = [MMModel claudePath];
    if (!claude) { a.error = @"the claude CLI was not found on this Mac"; return nil; }
    MMStateFile *file = [MMBudget.shared holdsToday];
    NSString *key = RequestKey(c);
    double limit = [MMBudget.shared reserve:key inFile:file];
    if (!limit) { a.error = @"The daily review budget is unavailable or used."; return nil; }
    NSDictionary *result = RunClaude(a, claude, c, prompt(), limit);
    if (a.usage && [MMBudget.shared record:a.usage expert:c.expert]) {
        [file updateIfReadable:^id(id disk) {
            if (![disk isKindOfClass:NSDictionary.class] || !disk[key]) return nil;
            NSMutableDictionary *holds = [disk mutableCopy];
            NSDate *(^clock)(void) = MMReviewBroker.shared.clock;
            holds[key] = @{@"completed": @((clock ? clock() : NSDate.date).timeIntervalSince1970)};
            return holds;
        }];
    }
    return result;
}

NSString *const MMModelClaudeFirst = @"haiku";

@implementation MMModel

+ (NSString *)claudePath {
    return FindTool(@"claude", @"MINMACS_CLAUDE", @"review.claudePath",
                    @[@"~/.local/bin/claude", @"~/.claude/local/claude", @"/opt/homebrew/bin/claude", @"/usr/local/bin/claude", @"~/.npm-global/bin/claude", @"~/.bun/bin/claude"]);
}

+ (NSString *)codexPath {
    return FindTool(@"codex", @"MINMACS_CODEX", @"review.codexPath",
                    @[@"~/.local/bin/codex", @"/opt/homebrew/bin/codex", @"/usr/local/bin/codex", @"~/.npm-global/bin/codex", @"~/.bun/bin/codex"]);
}

+ (MMAnswer *)ask:(NSString *)model system:(NSString *)system schema:(NSDictionary *)schema
            input:(NSDictionary *)input effort:(NSString *)effort {
    return [self ask:model system:system schema:schema input:input effort:effort ttl:nil request:nil];
}

/// The broker's call: ask:system:schema:input:effort: with the cache TTL of research F4. ttl nil leaves Claude Code's own.
+ (MMAnswer *)ask:(NSString *)model system:(NSString *)system schema:(NSDictionary *)schema
            input:(NSDictionary *)input effort:(NSString *)effort ttl:(NSString *)ttl request:(MMReviewRequest *)request {
    MMAnswer *a = [MMAnswer new];
    NSMutableDictionary *originalIDs = [NSMutableDictionary new];
    MMClaudeCall *c = [MMClaudeCall new];
    c.model = [model isEqual:@"auto"] ? MMModelClaudeFirst : model;
    c.request = request; c.expert = request.expert ?: @"review";
    c.system = system; c.tools = @""; c.effort = effort.length ? effort : @"medium";
    c.identity = request ? ReviewIdentity(input) : input ?: @{};
    c.ttl = ttl; c.schema = schema ?: @{@"type": @"object"};
    NSDictionary *so = AskClaude(a, c, ^{ return MMReviewPrompt(input, originalIDs); });
    a.json = MMReviewRestoreIDs(so, originalIDs);
    if (!a.usage) { a.usage = [MMUsage new]; a.usage.model = a.model; }
    return a;
}

/// Ask MinMacs, tier 1: words from Claude, never Sol, on the person's own claude login, with every tool off, in a
/// fresh folder, within timeout seconds, and stoppable. The model is the reviews' pref when that names a Claude model,
/// else MMModelClaudeFirst. a.json[@"text"] holds the answer. Blocks. Never on main.
+ (MMAnswer *)askClaude:(NSString *)prompt system:(NSString *)system timeout:(NSTimeInterval)timeout stop:(MMModelStop *)stop {
    MMAnswer *a = [MMAnswer new];
    id pref = MMPref(MMReviewModelKey);
    NSString *model = [pref isKindOfClass:NSString.class] && [@[@"opus", @"sonnet", @"haiku"] containsObject:pref] ? pref : MMModelClaudeFirst;
    a.model = model;
    MMClaudeCall *c = [MMClaudeCall new];
    c.model = model; c.system = system; c.tools = @""; c.effort = @"low"; c.schema = nil; c.timeout = timeout; c.stop = stop;
    c.expert = @"ask"; c.identity = prompt ?: @"";
    NSDictionary *so = AskClaude(a, c, ^{ return [prompt dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data; });
    if (so && ![so[@"text"] isKindOfClass:NSString.class]) { so = nil; a.error = @"claude gave no answer"; }
    a.json = so;
    if (!a.usage) { a.usage = [MMUsage new]; a.usage.model = model; }
    return a;
}

/// The effort and turn limit of each tier. Haiku gathers fast evidence, Sonnet gathers and concludes, Opus looks where
/// Sonnet may not be smart enough.
static NSString *TierEffort(NSString *tier) {
    return [tier isEqualToString:@"haiku"] ? @"low" : [tier isEqualToString:@"sonnet"] ? @"medium" : @"high";
}
NSInteger MMInvestigateTurns(NSString *tier) {
    return [tier isEqualToString:@"haiku"] ? 6 : [tier isEqualToString:@"sonnet"] ? 10 : 16;
}

/// Only MinMacs's scoped tools are enabled. Explicit Investigate and a dispatched look
/// share the same priced call path as the first pass.
+ (MMAnswer *)investigate:(NSString *)question system:(NSString *)system folders:(NSArray<NSString *> *)folders
                    audit:(NSString *)audit maxTurns:(NSInteger)maxTurns tier:(NSString *)tier schema:(NSDictionary *)schema request:(MMReviewRequest *)request {
    MMAnswer *a = [MMAnswer new];
    MMClaudeCall *c = [MMClaudeCall new];
    c.request = request; c.expert = @"investigate"; c.model = tier;
    if (!Allowed(c)) { a.error = @"The review mode or budget does not permit Investigate."; return a; }
    NSString *me = NSBundle.mainBundle.executablePath;
    if (!me.length) { a.error = @"could not find the MinMacs binary for the tools"; a.usage = [MMUsage new]; return a; }
    NSMutableArray *serverArgs = [@[@"_investigate-tools"] mutableCopy];
    for (NSString *f in folders) [serverArgs addObjectsFromArray:@[@"--folder", f]];
    if (audit.length) [serverArgs addObjectsFromArray:@[@"--audit", audit]];
    NSDictionary *mcp = @{@"mcpServers": @{@"minmacs": @{@"type": @"stdio", @"command": me, @"args": serverArgs, @"env": @{}}}};
    c.system = system; c.tools = @""; c.effort = TierEffort(tier); c.schema = schema;
    c.identity = @[question ?: @"", folders ?: @[], @(maxTurns)];
    c.allowed = @"mcp__minmacs__Read,mcp__minmacs__Grep,mcp__minmacs__Glob";
    c.extra = @[@"--mcp-config", JSONText(mcp), @"--max-turns", [NSString stringWithFormat:@"%ld", (long)maxTurns]];
    a.json = AskClaude(a, c, ^{ return [MMRedact(question) dataUsingEncoding:NSUTF8StringEncoding]; });
    if (!a.usage) a.usage = [MMUsage new];
    return a;
}

@end
