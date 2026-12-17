// Investigate, issue #35. MMInvestigate.h says what it does and why the tools are MinMacs's own.
#import "Core/MMStabilization.h"
#import "Core/Review/MMInvestigate.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#include <fcntl.h>
#include <fts.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

NSString *const MMInvestigateModel = @"haiku";
const NSInteger MMInvestigateMaxTurns = 12;
const NSInteger MMInvestigateDefaultEstimate = 35000;

@interface MMModel (MMInvestigate)
+ (MMAnswer *)investigate:(NSString *)question system:(NSString *)system folders:(NSArray<NSString *> *)folders
                    audit:(NSString *)audit maxTurns:(NSInteger)maxTurns tier:(NSString *)tier schema:(NSDictionary *)schema request:(MMReviewRequest *)request;
@end

MMUsage *MMReviewStoredUsage(id value);

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
static NSDictionary *Dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }

static NSInteger NonnegativeInteger(id v) {
    if (![v isKindOfClass:NSNumber.class]) return 0;
    double n = [v doubleValue];
    if (!isfinite(n) || n < 0) return 0;
    return n < (double)NSIntegerMax ? (NSInteger)n : NSIntegerMax;
}

static NSString *Prefix(NSString *s, NSUInteger length) {
    if (s.length <= length) return s;
    return [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:length].location];
}

static NSString *Ellipsize(NSString *s, NSUInteger length) {
    return s.length > length ? [Prefix(s, length - 1) stringByAppendingString:@"…"] : s;
}

static NSString *Tilde(NSString *s) {
    NSString *home = NSHomeDirectory();
    if (home.length <= 1 || !s) return s;
    if ([s isEqualToString:home]) return @"~";
    return [s hasPrefix:[home stringByAppendingString:@"/"]] ? [@"~" stringByAppendingString:[s substringFromIndex:home.length]] : s;
}

static NSString *Real(NSString *path) {
    if (!Str(path).length) return nil;
    unichar nul = 0;
    if ([path rangeOfString:[NSString stringWithCharacters:&nul length:1] options:NSLiteralSearch].location != NSNotFound) return nil;
    char input[PATH_MAX], real[PATH_MAX];
    if (![path getFileSystemRepresentation:input maxLength:sizeof input] || !realpath(input, real)) return nil;
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:real length:strlen(real)];
}

/// YES when path is folder or lies below it. Both are real paths.
static BOOL Inside(NSString *path, NSString *folder) {
    if (!path.length || !folder.length) return NO;
    if ([folder isEqualToString:@"/"]) return YES;
    return [path isEqualToString:folder] || [path hasPrefix:[folder stringByAppendingString:@"/"]];
}

#pragma mark - Scope

NSString *MMInvestigateScoped(NSArray<NSString *> *folders, NSString *path, NSString **reason) {
    if (reason) *reason = nil;
    if (!Str(folders.firstObject).length) { if (reason) *reason = @"no folder is in scope"; return nil; }
    if (path && !Str(path)) { if (reason) *reason = @"file_path is missing"; return nil; }
    NSString *p = path.length ? path : folders.firstObject;
    if ([p isEqualToString:@"~"] || [p hasPrefix:@"~/"]) p = p.stringByExpandingTildeInPath;
    if (!p.isAbsolutePath) p = [folders.firstObject stringByAppendingPathComponent:p];
    // realpath resolves every symlink and every .. before the check, so neither can lead out.
    NSString *real = Real(p);
    if (!real) { if (reason) *reason = [NSString stringWithFormat:@"%@ does not exist", Tilde(p)]; return nil; }
    for (NSString *f in folders) if (Str(f) && Inside(real, f)) return real;
    if (reason) *reason = [NSString stringWithFormat:@"%@ is outside the folders of this investigation", Tilde(p)];
    return nil;
}

NSArray<NSString *> *MMInvestigateFolders(NSArray<NSString *> *candidates) {
    NSString *home = Real(NSHomeDirectory());
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    for (NSString *c in candidates) {
        if (![c isKindOfClass:NSString.class] || !c.length) continue;
        NSString *r = Real([c hasPrefix:@"~"] ? c.stringByExpandingTildeInPath : c);
        BOOL dir = NO;
        if (!r || ![NSFileManager.defaultManager fileExistsAtPath:r isDirectory:&dir]) continue;
        if (!dir) r = r.stringByDeletingLastPathComponent;
        if ([r isEqualToString:@"/"] || r.pathComponents.count < 3) continue;   // the root and folders like /Users
        if (home && Inside(home, r)) continue;                                  // the home folder or above it
        BOOL covered = NO;
        for (NSString *o in out) if (Inside(r, o)) covered = YES;
        if (covered) continue;
        [out filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *o, NSDictionary *b) { return !Inside(o, r); }]];
        [out addObject:r];
    }
    return [out copy];
}

#pragma mark - A run

@implementation MMInvestigation

- (NSDictionary *)json {
    NSMutableDictionary *j = [@{@"subject": self.subjectID ?: @"", @"title": self.title ?: @"", @"question": self.question ?: @"",
                                @"model": self.model ?: MMInvestigateModel, @"folders": self.folders ?: @[],
                                @"tool_calls": @(self.toolCalls), @"refused": @(self.refused), @"bytes_read": @(self.bytesRead),
                                @"running": @(self.running)} mutableCopy];
    if (self.answer) j[@"answer"] = self.answer;
    if (self.error) j[@"error"] = self.error;
    if (self.usage) j[@"usage"] = self.usage.json;
    if (self.at) j[@"at"] = @(self.at.timeIntervalSince1970);
    return j;
}

+ (instancetype)fromJSON:(NSDictionary *)j {
    if (!Dict(j) || !Str(j[@"subject"]).length) return nil;
    MMInvestigation *r = [MMInvestigation new];
    r.subjectID = j[@"subject"]; r.title = Str(j[@"title"]); r.question = Str(j[@"question"]);
    r.answer = Str(j[@"answer"]); r.error = Str(j[@"error"]); r.model = Str(j[@"model"]);
    NSMutableArray *folders = [NSMutableArray new];
    if ([j[@"folders"] isKindOfClass:NSArray.class])
        for (id f in j[@"folders"]) if (Str(f).length) [folders addObject:f];
    r.folders = folders;
    r.usage = MMReviewStoredUsage(j[@"usage"]);
    r.toolCalls = NonnegativeInteger(j[@"tool_calls"]); r.refused = NonnegativeInteger(j[@"refused"]);
    r.bytesRead = NonnegativeInteger(j[@"bytes_read"]);
    if ([j[@"at"] isKindOfClass:NSNumber.class] && isfinite([j[@"at"] doubleValue])) r.at = [NSDate dateWithTimeIntervalSince1970:[j[@"at"] doubleValue]];
    return r;
}

@end

@implementation MMInvestigateEstimate

- (NSString *)sentence {
    NSString *model = MMInvestigateModel.capitalizedString;
    if (self.model.length) {
        NSRange first = [self.model rangeOfComposedCharacterSequenceAtIndex:0];
        model = [[self.model substringWithRange:first].uppercaseString stringByAppendingString:[self.model substringFromIndex:NSMaxRange(first)]];
    }
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.numberStyle = NSNumberFormatterDecimalStyle; f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
    NSString *n = [f stringFromNumber:@(self.tokens)];
    NSString *basis = self.basedOn == 0 ? @"an estimate before the first run" :
        self.basedOn == 1 ? @"the cost of the last run" : [NSString stringWithFormat:@"the median of the last %ld runs", (long)self.basedOn];
    return [NSString stringWithFormat:@"About %@ tokens on %@, %@.", n, model, basis];
}

- (NSDictionary *)json { return @{@"model": self.model ?: MMInvestigateModel, @"tokens": @(self.tokens), @"based_on": @(self.basedOn)}; }

@end

#pragma mark - Subjects

@implementation MMInvestigateSubject

static NSString *const kFindingQuestion = @"What is this, what is it for, and does anything still need it?";
static NSString *const kWorkstreamQuestion = @"What is this piece of work, how far along is it, and what is left to do?";

+ (instancetype)finding:(MMFinding *)f snapshot:(MMSnapshot *)s {
    if (!f) return nil;
    NSMutableArray *c = [NSMutableArray new];
    for (NSString *p in @[f.path ?: @"", f.ownerPath ?: @"", f.owner.path ?: @""]) if (p.length) [c addObject:p];
    MMWorkstream *w = [s workstreamAt:f.path ?: f.ownerPath];
    if (w.worktree.path) [c addObject:w.worktree.path];
    NSArray *folders = MMInvestigateFolders(c);
    if (!folders.count) return nil;
    MMInvestigateSubject *x = [MMInvestigateSubject new];
    x.subjectID = f.findingID; x.title = f.title; x.expert = f.expert; x.folders = folders; x.question = kFindingQuestion;
    return x;
}

+ (instancetype)workstream:(MMWorkstream *)w {
    if (!w) return nil;
    NSArray *folders = MMInvestigateFolders(@[w.worktree.path ?: @"", w.owner.path ?: @""]);
    if (!folders.count) return nil;
    MMInvestigateSubject *x = [MMInvestigateSubject new];
    x.subjectID = w.owner.ownerID; x.title = w.owner.name ?: w.worktree.path.lastPathComponent; x.expert = @"workstream";
    x.folders = folders; x.question = kWorkstreamQuestion;
    return x;
}

+ (instancetype)folder:(NSString *)path {
    NSArray *folders = MMInvestigateFolders(path.length ? @[path] : @[]);
    if (!folders.count) return nil;
    MMInvestigateSubject *x = [MMInvestigateSubject new];
    x.subjectID = [@"folder:" stringByAppendingString:Tilde(folders[0])]; x.title = [folders[0] lastPathComponent];
    x.expert = @"folder"; x.folders = folders; x.question = kWorkstreamQuestion;
    return x;
}

+ (instancetype)named:(NSString *)name snapshot:(MMSnapshot *)s cwd:(NSString *)cwd {
    if (!name.length) return nil;
    MMFinding *f = [s finding:name];
    if (f) return [self finding:f snapshot:s];
    for (MMWorkstream *w in s.workstreams) if ([w.owner.ownerID isEqualToString:name]) return [self workstream:w];
    NSString *p = [name hasPrefix:@"~"] ? name.stringByExpandingTildeInPath : name;
    if (!p.isAbsolutePath) p = [(cwd ?: NSFileManager.defaultManager.currentDirectoryPath) stringByAppendingPathComponent:p];
    NSString *real = Real(p);
    if (!real) return nil;
    MMFinding *at = nil;
    for (MMFinding *x in s.findings) {
        NSString *xp = Real(x.path);
        if (xp && [xp isEqualToString:real] && (!at || [x.kind isEqualToString:@"worktree"])) at = x;
    }
    // Each step that finds no folder it may read falls through to the next, down to the folder itself.
    MMInvestigateSubject *x = at ? [self finding:at snapshot:s] : nil;
    if (!x) x = [self workstream:[s workstreamAt:real]];
    return x ?: [self folder:real];
}

@end

#pragma mark - The store and the run

/// Asks the graph to rebuild, so a card shows the new state. Only once the graph has built, so a cold CLI never
/// starts a build of its own for this.
static void Rebuild(NSString *why) {
    if (MMGraph.shared.latest) [MMGraph.shared rebuild:why];
}

static NSString *const kSystem =
    @"You look into one finding or one piece of work on a developer's Mac for MinMacs, a menu bar app. "
    @"Your only tools are Read, Grep and Glob, and they open only the folders the message names. A path outside them is refused. "
    @"Never print secrets, keys, tokens or the contents of .env files. Use few tool calls: read what answers the question, then stop. "
    @"Answer in at most five plain sentences, and name the files and facts you used.";

static BOOL MMInvestigateCountsForEstimate(MMInvestigation *run) {
    return [run.model isEqualToString:MMInvestigateModel] && run.answer && run.usage.uncached > 0;
}

@implementation MMInvestigations {
    NSMutableDictionary<NSString *, MMInvestigation *> *_latest;
    NSMutableArray<NSNumber *> *_costs;                 // uncached tokens of finished default-model runs, newest first
    BOOL _loaded, _loading;
    dispatch_queue_t _queue;                            // runs, one at a time
    dispatch_queue_t _prepare;                          // loads and estimates, so an alert never waits on a run
}

+ (instancetype)shared {
    static MMInvestigations *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MMInvestigations new]; });
    return s;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _latest = [NSMutableDictionary new]; _costs = [NSMutableArray new];
    _queue = MMQueue(@"core", @"investigate", QOS_CLASS_UTILITY);
    _prepare = MMQueue(@"core", @"investigate-prepare", QOS_CLASS_USER_INITIATED);
    return self;
}

/// On main a read never touches the log. The first read there loads it on the investigate queue, and the graph
/// rebuilds when it is done, so an open card shows what was saved.
- (void)loadSoon {
    @synchronized (self) { if (_loaded || _loading) return; _loading = YES; }
    dispatch_async(_prepare, ^{
        [self load];
        BOOL any;
        @synchronized (self) { any = self->_latest.count > 0; }
        if (any) Rebuild(@"investigations loaded");   // only when a card has something new to show
    });
}

- (MMInvestigation *)latestFor:(NSString *)subjectID {
    if (!subjectID) return nil;
    BOOL loaded;
    @synchronized (self) { loaded = _loaded; }
    if (!loaded) { if (NSThread.isMainThread) [self loadSoon]; else [self load]; }
    @synchronized (self) { return _latest[subjectID]; }
}

- (MMInvestigateEstimate *)estimate {
    if (NSThread.isMainThread) [self loadSoon]; else [self load];
    MMInvestigateEstimate *e = [MMInvestigateEstimate new];
    e.model = MMInvestigateModel;
    NSArray *last;
    @synchronized (self) { last = [_costs subarrayWithRange:NSMakeRange(0, MIN(_costs.count, (NSUInteger)5))]; }
    if (!last.count) { e.tokens = MMInvestigateDefaultEstimate; return e; }
    NSArray *sorted = [last sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger n = sorted.count;
    NSInteger hi = [sorted[n / 2] integerValue], lo = [sorted[(n - 1) / 2] integerValue];
    e.tokens = lo + (hi - lo) / 2;
    e.basedOn = (NSInteger)n;
    return e;
}

- (void)load {
    @synchronized (self) { if (_loaded) return; }
    NSArray<MMLogEntry *> *rows = [MMLog.shared latest:@"investigate" expert:nil subject:nil since:nil limit:500];
    @synchronized (self) {
        if (_loaded) return;
        for (MMLogEntry *e in rows) {   // newest first
            MMInvestigation *r = [MMInvestigation fromJSON:e.body];
            if (!r) continue;
            if (!_latest[r.subjectID]) _latest[r.subjectID] = r;
            if (MMInvestigateCountsForEstimate(r)) [_costs addObject:@(r.usage.uncached)];
        }
        _loaded = YES; _loading = NO;
    }
}

- (void)remember:(MMInvestigation *)run {
    if (!run.subjectID) return;
    @synchronized (self) {
        _loaded = YES;
        _latest[run.subjectID] = run;
        if (MMInvestigateCountsForEstimate(run)) [_costs insertObject:@(run.usage.uncached) atIndex:0];
    }
}

/// The audit lines the tool server wrote: how many calls, how many refused, and the bytes handed over.
static void ReadAudit(NSString *path, MMInvestigation *r) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length;) {
        const uint8_t *end = memchr(bytes + i, '\n', data.length - i);
        NSUInteger n = end ? (NSUInteger)(end - bytes) - i : data.length - i;
        NSData *line = [NSData dataWithBytes:bytes + i length:n];
        i += n + (end != NULL);
        NSDictionary *j = n ? Dict([NSJSONSerialization JSONObjectWithData:line options:0 error:nil]) : nil;
        if (!Str(j[@"tool"])) continue;
        r.toolCalls++;
        if (Str(j[@"refused"])) r.refused++;
        r.bytesRead += MIN(NonnegativeInteger(j[@"bytes"]), NSIntegerMax - r.bytesRead);
    }
}

/// The running record for subject, put in memory, or nil when one already runs for it.
- (MMInvestigation *)reserve:(MMInvestigateSubject *)subject question:(NSString *)question {
    if (!subject.subjectID.length) return nil;
    MMInvestigation *r = [MMInvestigation new];
    r.subjectID = subject.subjectID; r.title = subject.title; r.folders = subject.folders; r.model = MMInvestigateModel;
    r.question = question.length ? question : subject.question; r.at = NSDate.date; r.running = YES;
    @synchronized (self) {
        if (_latest[r.subjectID].running) return nil;
        _latest[r.subjectID] = r;
    }
    return r;
}

- (MMInvestigation *)run:(MMInvestigateSubject *)subject question:(NSString *)question error:(NSString **)error {
    if (!MMModelExecutionAllowed()) { if (error) *error = MMM0ReadOnlyReason; return nil; }
    if (!subject.folders.count) { if (error) *error = @"there is no folder to look in"; return nil; }
    [self load];
    MMInvestigation *r = [self reserve:subject question:question];
    if (!r) { if (error) *error = @"an investigation of this already runs"; return nil; }
    return [self runReserved:r subject:subject error:error];
}

- (MMInvestigation *)runReserved:(MMInvestigation *)r subject:(MMInvestigateSubject *)subject error:(NSString **)error {
    return [self runReserved:r subject:subject request:nil tier:MMInvestigateModel system:kSystem schema:nil json:nil error:error];
}

- (MMInvestigation *)runReserved:(MMInvestigation *)r subject:(MMInvestigateSubject *)subject request:(MMReviewRequest *)request tier:(NSString *)tier
                          system:(NSString *)system schema:(NSDictionary *)schema json:(NSDictionary **)json error:(NSString **)error {
    if ((request && !MMReviewPermitted(request)) || !MMReviewPriced(tier) || ![MMBudget.shared allows:request.trigger ?: @"manual"]) {
        @synchronized (self) { if (_latest[r.subjectID] == r) [_latest removeObjectForKey:r.subjectID]; }
        if (error) *error = @"The mode or budget does not permit this investigation.";
        return nil;
    }
    [self load];
    Rebuild(@"investigate started");
    NSString *dir = [MMExpertDir(@"review") stringByAppendingPathComponent:@"investigate"];
    MMMakeFolders(dir);
    NSString *audit = [dir stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".jsonl"]];
    NSMutableArray *shown = [NSMutableArray new];
    for (NSString *f in subject.folders) [shown addObject:Tilde(f)];
    NSString *prompt = [NSString stringWithFormat:@"Subject: %@\nFolders: %@\nQuestion: %@\n", Ellipsize(MMClip(subject.title, 0), 200) ?: @"a folder",
                        [shown componentsJoinedByString:@", "], Ellipsize(MMClip(r.question, 0), 1000) ?: @""];
    MMAnswer *a = [MMModel investigate:prompt system:system folders:subject.folders audit:audit
                              maxTurns:[tier isEqualToString:MMInvestigateModel] && !schema ? MMInvestigateMaxTurns : MMInvestigateTurns(tier)
                                  tier:tier schema:schema request:request];
    NSDictionary *answer = Dict(a.json);
    if (json) *json = answer;
    MMInvestigation *done = [MMInvestigation fromJSON:r.json];
    ReadAudit(audit, done);
    [NSFileManager.defaultManager removeItemAtPath:audit error:nil];
    done.usage = a.usage;
    done.model = a.model ?: MMInvestigateModel;
    NSString *text = Str(answer[@"text"]) ?: Str(answer[@"evidence"]);
    if (schema && Str(answer[@"reason"]).length)
        text = [NSString stringWithFormat:@"%@ %@", Str(answer[@"evidence"]) ?: @"", Str(answer[@"reason"])];
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // The answer is redacted with the home folder as ~, as everything the review sends or saves.
    if (text.length) done.answer = MMRedact(Tilde(text));
    else done.error = a.error ?: @"the model did not answer";
    [MMLog.shared append:@"investigate" rid:nil expert:subject.expert ?: @"investigate" subject:done.subjectID
                   state:done.answer ? @"done" : @"failed" body:done.json];
    @synchronized (self) {
        _latest[done.subjectID] = done;
        if (MMInvestigateCountsForEstimate(done)) [_costs insertObject:@(done.usage.uncached) atIndex:0];
    }
    if (!done.answer && error) *error = done.error;
    return done;
}

- (void)prepare:(NSString *)subjectID snapshot:(MMSnapshot *)s
           done:(void (^)(MMInvestigateSubject *, MMInvestigateEstimate *))done {
    dispatch_async(_prepare, ^{
        MMInvestigateSubject *x = [MMInvestigateSubject named:subjectID snapshot:s cwd:nil];
        MMInvestigateEstimate *e = [self estimate];
        dispatch_async(dispatch_get_main_queue(), ^{ done(x, e); });
    });
}

- (NSString *)costText:(MMInvestigateSubject *)x estimate:(MMInvestigateEstimate *)e {
    NSMutableArray *shown = [NSMutableArray new];
    for (NSString *f in x.folders) [shown addObject:Tilde(f)];
    return [NSString stringWithFormat:@"%@ It reads only %@, with Read, Grep and Glob.", e.sentence ?: @"", [shown componentsJoinedByString:@" and "]];
}

- (void)ask:(NSString *)subjectID snapshot:(MMSnapshot *)s
    confirm:(NSString *(^)(NSString *, NSString *, NSString *))confirm failed:(void (^)(NSString *))failed {
    if (!MMModelExecutionAllowed()) { if (failed) failed(MMM0ReadOnlyReason); return; }
    [self prepare:subjectID snapshot:s done:^(MMInvestigateSubject *x, MMInvestigateEstimate *e) {
        if (!x) { if (failed) failed(@"it has no folder to look in"); return; }
        NSMutableString *text = [[self costText:x estimate:e] mutableCopy];
        MMInvestigation *last = [self latestFor:x.subjectID];
        if (last.answer) {
            NSString *a = Ellipsize(last.answer, 600);
            [text appendFormat:@"\n\nThe last answer: %@", a];
        }
        NSString *title = Ellipsize(x.title, 60);
        NSString *q = confirm ? confirm([NSString stringWithFormat:@"Investigate %@?", title ?: @"this"], text, x.question) : nil;
        if (!q) return;
        [self start:x question:q.length ? q : nil done:^(MMInvestigation *run, NSString *error) {
            if (!run.answer && failed) failed(error ?: run.error);
        }];
    }];
}

- (MMInvestigation *)dispatch:(MMInvestigateSubject *)subject request:(MMReviewRequest *)request tier:(NSString *)tier question:(NSString *)question
                       system:(NSString *)system schema:(NSDictionary *)schema json:(NSDictionary **)json error:(NSString **)error {
    if (!MMReviewPermitted(request) || !MMReviewPriced(tier) || ![MMBudget.shared allows:request.trigger] ||
        ([tier isEqual:@"opus"] && ![request.model isEqual:@"opus"])) {
        if (error) *error = @"The mode or budget does not permit this investigation.";
        return nil;
    }
    if (!subject.folders.count) { if (error) *error = @"there is no folder to look in"; return nil; }
    [self load];
    MMInvestigation *r = [self reserve:subject question:question];
    if (!r) { if (error) *error = @"an investigation of this already runs"; return nil; }
    r.model = tier;
    MMInvestigation *done = [self runReserved:r subject:subject request:request tier:tier system:system schema:schema json:json error:error];
    Rebuild(@"investigate done");
    return done;
}

- (void)start:(MMInvestigateSubject *)subject question:(NSString *)question done:(void (^)(MMInvestigation *, NSString *))done {
    // Check the log on the preparation queue. It never waits for a model and main never waits for it.
    if (NSThread.isMainThread) {
        dispatch_async(_prepare, ^{ [self start:subject question:question done:done]; });
        return;
    }
    if (![MMBudget.shared allows:@"manual"]) {
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(nil, @"The daily review budget is unavailable or used."); });
        return;
    }
    // The run is marked as running before it queues, so a second ask for the same subject while one waits or runs
    // is refused at once and the card dims its action, and no subject is paid for twice.
    MMInvestigation *reserved = subject.folders.count ? [self reserve:subject question:question] : nil;
    if (!reserved) {
        NSString *e = subject.folders.count ? @"an investigation of this already runs" : @"there is no folder to look in";
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(nil, e); });
        return;
    }
    Rebuild(@"investigate queued");
    dispatch_async(_queue, ^{
        NSString *e = nil;
        MMInvestigation *r = [self runReserved:reserved subject:subject error:&e];
        Rebuild(@"investigate done");
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(r, e); });
    });
}

@end

#pragma mark - The tool server

static const NSUInteger kMaxReadBytes = 512 * 1024;       // a file past this is read only to here
static const NSUInteger kMaxOutput = 100 * 1024;          // what one call hands the model
static const NSUInteger kMaxWalk = 50000;                 // entries one Grep or Glob walks
static const NSUInteger kMaxFileForGrep = 1024 * 1024;

/// Files that hold secrets by their name. Read refuses them and Grep skips them.
static BOOL SecretName(NSString *name) {
    NSString *n = name.lowercaseString;
    if ([n hasPrefix:@".env"]) return !([n hasSuffix:@".example"] || [n hasSuffix:@".sample"] || [n hasSuffix:@".template"]);
    for (NSString *x in @[@".pem", @".key", @".p12", @".pfx", @".keychain"]) if ([n hasSuffix:x]) return YES;
    for (NSString *x in @[@"id_rsa", @"id_dsa", @"id_ecdsa", @"id_ed25519"]) if ([n hasPrefix:x]) return YES;
    return [@[@".netrc", @".npmrc", @".pypirc", @"credentials", @"credentials.json", @".git-credentials"] containsObject:n];
}

static BOOL Binary(NSData *d) {
    return d.length && memchr(d.bytes, 0, MIN(d.length, (NSUInteger)8192)) != NULL;
}

/// The trailing bytes of a UTF-8 scalar that could be completed, or zero.
static NSUInteger IncompleteUTF8Suffix(NSData *data) {
    const uint8_t *bytes = data.bytes;
    NSUInteger start = data.length - 1;
    while (start > 0 && data.length - start < 3 && (bytes[start] & 0xC0) == 0x80) start--;
    uint8_t lead = bytes[start];
    if (lead < 0xC2 || lead > 0xF4) return 0;
    NSUInteger width = lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4;
    NSUInteger tail = data.length - start;
    if (tail >= width) return 0;
    if (tail > 1) {
        // These lead bytes restrict the second byte to the Unicode scalar range and exclude overlong encodings.
        uint8_t second = bytes[start + 1];
        if ((lead == 0xE0 && second < 0xA0) || (lead == 0xED && second >= 0xA0) ||
            (lead == 0xF0 && second < 0x90) || (lead == 0xF4 && second >= 0x90)) return 0;
    }
    return tail;
}

static NSString *ReadText(NSData *data, BOOL truncated) {
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text && truncated) {
        NSUInteger tail = IncompleteUTF8Suffix(data);
        if (tail)
            text = [[NSString alloc] initWithBytes:data.bytes length:data.length - tail encoding:NSUTF8StringEncoding];
    }
    return text ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
}

static NSString *BoundedOutput(NSString *text) {
    if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= kMaxOutput) return text;
    NSString *marker = @"[cut here: the output limit]\n";
    NSMutableData *prefix = [NSMutableData dataWithLength:kMaxOutput - [marker lengthOfBytesUsingEncoding:NSUTF8StringEncoding]];
    NSUInteger used = 0;
    [text getBytes:prefix.mutableBytes maxLength:prefix.length usedLength:&used encoding:NSUTF8StringEncoding
           options:0 range:NSMakeRange(0, text.length) remainingRange:NULL];
    prefix.length = used;
    return [[[NSString alloc] initWithData:prefix encoding:NSUTF8StringEncoding] stringByAppendingString:marker];
}

/// Hard links. A file with more than one link is one file under several names, and a name inside the folders may be
/// the same file as a name outside them, such as a key linked in with ln. F_GETPATH names only one of the names, and
/// macOS keeps no list of the others, so the only way to know that every name lies inside is to find them all there.
/// One walk per tool call counts the names inside the folders of each file with more than one link. A file whose
/// link count is higher than the names found inside has a name outside, and is refused. The walk does not skip .git
/// or node_modules. When it stops at its limit it cannot count, and every file with more than one link is refused.
@interface MMInvestigateLinks : NSObject
- (instancetype)initWithFolders:(NSArray<NSString *> *)folders;
/// YES when every one of the st_nlink names of this file lies inside the folders.
- (BOOL)allInside:(const struct stat *)st;
@end
@implementation MMInvestigateLinks {
    NSArray<NSString *> *_folders;
    NSMutableDictionary<NSString *, NSNumber *> *_names;   // "dev:ino" of each file with more than one link
    BOOL _complete;
}
- (instancetype)initWithFolders:(NSArray<NSString *> *)folders { if ((self = [super init])) _folders = [folders copy]; return self; }
- (void)count {
    _names = [NSMutableDictionary new];
    _complete = YES;
    NSUInteger seen = 0;
    for (NSString *f in _folders) {
        char *roots[] = {(char *)f.fileSystemRepresentation, NULL};
        FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
        if (!fts) { _complete = NO; continue; }
        for (;;) {
            errno = 0;
            FTSENT *e = fts_read(fts);
            if (!e) { if (errno) _complete = NO; break; }
            if (++seen > kMaxWalk * 4) { _complete = NO; break; }
            if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS || e->fts_info == FTS_DC)
                _complete = NO;
            if (e->fts_info != FTS_F || e->fts_statp->st_nlink < 2) continue;
            NSString *k = [NSString stringWithFormat:@"%d:%llu", e->fts_statp->st_dev, (unsigned long long)e->fts_statp->st_ino];
            _names[k] = @(_names[k].integerValue + 1);
        }
        fts_close(fts);
    }
}
- (BOOL)allInside:(const struct stat *)st {
    if (st->st_nlink < 2) return YES;
    if (!_names) [self count];
    if (!_complete) return NO;
    NSString *k = [NSString stringWithFormat:@"%d:%llu", st->st_dev, (unsigned long long)st->st_ino];
    return _names[k].integerValue >= (NSInteger)st->st_nlink;
}
@end

/// Opens a real path for reading and checks the file it got, so a swap after the check cannot lead out.
/// A file with more than one hard link is read only when links finds every one of its names inside the folders.
static NSData *ReadScoped(NSArray *folders, MMInvestigateLinks *links, NSString *real, NSUInteger max,
                          BOOL *truncated, NSString **reason) {
    // O_NONBLOCK, so a named pipe or a device in the folder never holds the tool server. A regular file reads as before.
    int fd = open(real.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) { *reason = [NSString stringWithFormat:@"%@ could not be opened", Tilde(real)]; return nil; }
    struct stat st;
    char got[PATH_MAX];
    BOOL ok = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= 0 && fcntl(fd, F_GETPATH, got) == 0;
    if (ok) {
        NSString *opened = [NSFileManager.defaultManager stringWithFileSystemRepresentation:got length:strlen(got)];
        ok = NO;
        for (NSString *f in folders) if (Inside(opened, f)) { ok = YES; break; }
        if (ok && SecretName(opened.lastPathComponent)) ok = NO;
    }
    if (!ok) { close(fd); *reason = [NSString stringWithFormat:@"%@ is not a file inside the folders", Tilde(real)]; return nil; }
    if (![links allInside:&st]) {
        close(fd);
        *reason = [NSString stringWithFormat:@"%@ has a hard link outside the folders, so it is not read", Tilde(real)];
        return nil;
    }
    NSMutableData *d = [NSMutableData dataWithLength:MIN((NSUInteger)st.st_size, max)];
    uint8_t *bytes = d.mutableBytes;
    NSUInteger used = 0;
    while (used < d.length) {
        ssize_t n = read(fd, bytes + used, d.length - used);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { close(fd); *reason = @"the file could not be read"; return nil; }
        if (n == 0) break;
        used += (NSUInteger)n;
    }
    if (truncated) *truncated = used == max && fstat(fd, &st) == 0 && st.st_size > (off_t)used;
    close(fd);
    d.length = used;
    return d;
}

/// A glob as a regular expression on a path relative to the walk's base. ** crosses folders and * does not.
static NSRegularExpression *GlobRegex(NSString *glob) {
    NSMutableString *r = [NSMutableString stringWithString:@"^"];
    NSUInteger i = 0, n = glob.length;
    BOOL brace = NO;
    while (i < n) {
        unichar c = [glob characterAtIndex:i];
        if (c == '*' && i + 1 < n && [glob characterAtIndex:i + 1] == '*') {
            BOOL slash = i + 2 < n && [glob characterAtIndex:i + 2] == '/';
            [r appendString:slash ? @"(?:.*/)?" : @".*"]; i += slash ? 3 : 2; continue;
        }
        if (c == '*') [r appendString:@"[^/]*"];
        else if (c == '?') [r appendString:@"[^/]"];
        else if (c == '{') { [r appendString:@"(?:"]; brace = YES; }
        else if (c == '}' && brace) { [r appendString:@")"]; brace = NO; }
        else if (c == ',' && brace) [r appendString:@"|"];
        else {
            NSUInteger end = NSMaxRange([glob rangeOfComposedCharacterSequenceAtIndex:i]);
            [r appendString:[NSRegularExpression escapedPatternForString:[glob substringWithRange:NSMakeRange(i, end - i)]]];
            i = end;
            continue;
        }
        i++;
    }
    [r appendString:@"$"];
    return [NSRegularExpression regularExpressionWithPattern:r options:0 error:nil];
}

static BOOL Matches(NSRegularExpression *re, NSString *s) {
    return re && [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] != nil;
}

/// Walks base without following any symlink, and calls visit with each regular file's real path and its path
/// relative to base. Skips .git and node_modules. Returns NO when it stopped at kMaxWalk.
static BOOL Walk(NSString *base, BOOL (^visit)(NSString *path, NSString *rel, off_t size)) {
    char *roots[] = {(char *)base.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return NO;
    NSUInteger seen = 0;
    BOOL whole = YES;
    for (;;) {
        errno = 0;
        FTSENT *e = fts_read(fts);
        if (!e) { if (errno) whole = NO; break; }
        if (++seen > kMaxWalk) { whole = NO; break; }
        if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS || e->fts_info == FTS_DC)
            whole = NO;
        if (e->fts_info == FTS_D && e->fts_level > 0 && (!strcmp(e->fts_name, ".git") || !strcmp(e->fts_name, "node_modules"))) {
            fts_set(fts, e, FTS_SKIP); continue;
        }
        if (e->fts_info != FTS_F) continue;   // a symlink is FTS_SL under FTS_PHYSICAL, and is never read
        NSString *p = [NSFileManager.defaultManager stringWithFileSystemRepresentation:e->fts_path length:e->fts_pathlen];
        if (!p || !Inside(p, base)) continue;
        NSString *rel = p.length > base.length ? [p substringFromIndex:base.length + 1] : p.lastPathComponent;
        if (!visit(p, rel, e->fts_statp->st_size)) { whole = NO; break; }
    }
    fts_close(fts);
    return whole;
}

static NSDictionary *Schema(NSDictionary *props, NSArray *required) {
    return @{@"type": @"object", @"properties": props, @"required": required ?: @[], @"additionalProperties": @NO};
}

static NSArray *ToolList(void) {
    return @[
        @{@"name": @"Read", @"description": @"Reads one text file inside the folders of this investigation, with line numbers. "
                                            @"offset is the first line, from 1, and limit the number of lines, 2000 at most.",
          @"inputSchema": Schema(@{@"file_path": @{@"type": @"string"}, @"offset": @{@"type": @"integer"}, @"limit": @{@"type": @"integer"}}, @[@"file_path"])},
        @{@"name": @"Grep", @"description": @"Searches the files inside the folders for a regular expression. path narrows it to one "
                                            @"folder or file, and glob to file names such as *.ts. Prints path:line: text.",
          @"inputSchema": Schema(@{@"pattern": @{@"type": @"string"}, @"path": @{@"type": @"string"}, @"glob": @{@"type": @"string"},
                                   @"case_insensitive": @{@"type": @"boolean"}}, @[@"pattern"])},
        @{@"name": @"Glob", @"description": @"Lists the files inside the folders whose path matches a glob such as **/*.json. "
                                            @"path is the folder to start from.",
          @"inputSchema": Schema(@{@"pattern": @{@"type": @"string"}, @"path": @{@"type": @"string"}}, @[@"pattern"])},
    ];
}

/// One tool call. Returns the text for the model, or nil with *refused.
static NSString *CallTool(NSArray *folders, NSString *name, NSDictionary *args, NSString **subject, NSString **refused) {
    NSString *reason = nil;
    MMInvestigateLinks *links = [[MMInvestigateLinks alloc] initWithFolders:folders];   // walks only when a file has two links
    if ([name isEqualToString:@"Read"]) {
        NSString *path = Str(args[@"file_path"]);
        *subject = path;
        if (!path.length) { *refused = @"file_path is missing"; return nil; }
        NSString *real = MMInvestigateScoped(folders, path, &reason);
        if (!real) { *refused = reason; return nil; }
        if (SecretName(real.lastPathComponent) || SecretName(path.lastPathComponent)) {
            *refused = [NSString stringWithFormat:@"%@ may hold secrets and is not read", Tilde(real)]; return nil;
        }
        BOOL truncated;
        NSData *d = ReadScoped(folders, links, real, kMaxReadBytes, &truncated, &reason);
        if (!d) { *refused = reason; return nil; }
        if (Binary(d)) { *refused = [NSString stringWithFormat:@"%@ is not a text file", Tilde(real)]; return nil; }
        NSString *text = ReadText(d, truncated);
        NSArray *lines = [text componentsSeparatedByString:@"\n"];
        NSInteger offset = MAX(1, NonnegativeInteger(args[@"offset"])), limit = NonnegativeInteger(args[@"limit"]);
        if (limit <= 0 || limit > 2000) limit = 2000;
        NSMutableString *out = [NSMutableString new];
        for (NSInteger i = offset - 1; i < (NSInteger)lines.count && i - (offset - 1) < limit; i++) {
            [out appendFormat:@"%6ld\t%@\n", (long)i + 1, Prefix(MMRedact(lines[i]), 2000)];
            if (out.length > kMaxOutput) { [out appendString:@"[cut here: the output limit]\n"]; break; }
        }
        if (!out.length) [out appendString:@"[no lines in this range]\n"];
        return out;
    }
    if ([name isEqualToString:@"Grep"] || [name isEqualToString:@"Glob"]) {
        BOOL grep = [name isEqualToString:@"Grep"];
        NSString *pattern = Str(args[@"pattern"]), *path = Str(args[@"path"]), *glob = grep ? Str(args[@"glob"]) : pattern;
        *subject = path ?: pattern;
        if (!pattern.length) { *refused = @"pattern is missing"; return nil; }
        if ([glob hasPrefix:@"/"] || [glob hasPrefix:@"~"] || [glob.pathComponents containsObject:@".."]) {
            *refused = @"a glob must be relative and stay inside the folder"; return nil;
        }
        NSArray *bases = folders;
        if (path.length) {
            NSString *real = MMInvestigateScoped(folders, path, &reason);
            if (!real) { *refused = reason; return nil; }
            bases = @[real];
        }
        NSRegularExpression *re = nil, *whole = nil;
        if (grep) {
            id fold = args[@"case_insensitive"];
            NSRegularExpressionOptions o = [fold isKindOfClass:NSNumber.class] && [fold boolValue] ? NSRegularExpressionCaseInsensitive : 0;
            re = [NSRegularExpression regularExpressionWithPattern:pattern options:o error:nil];
            // One pass over the whole file first, with ^ and $ at each line, so a file with no match is never split.
            whole = [NSRegularExpression regularExpressionWithPattern:pattern options:o | NSRegularExpressionAnchorsMatchLines error:nil];
            if (!re || !whole) { *refused = @"the pattern is not a valid regular expression"; return nil; }
        }
        NSRegularExpression *g = glob.length ? GlobRegex(glob) : nil;
        if (glob.length && !g) { *refused = @"the pattern is not a valid regular expression"; return nil; }
        BOOL nameOnly = glob.length && ![glob containsString:@"/"];
        NSMutableString *out = [NSMutableString new];
        __block NSUInteger hits = 0, more = 0;
        NSUInteger cap = grep ? 100 : 300;
        BOOL complete = YES;
        for (NSString *base in bases) {
            BOOL dir = NO;
            [NSFileManager.defaultManager fileExistsAtPath:base isDirectory:&dir];
            NSString *walkBase = dir ? base : base.stringByDeletingLastPathComponent;
            complete &= Walk(walkBase, ^BOOL(NSString *p, NSString *rel, off_t size) {
                if (!dir && ![p isEqualToString:base]) return YES;
                if (g && !Matches(g, nameOnly ? rel.lastPathComponent : rel)) return YES;
                if (!grep) {
                    if (hits < cap) [out appendFormat:@"%@\n", Tilde(p)]; else more++;
                    hits++;
                    return YES;
                }
                if (SecretName(p.lastPathComponent) || size > (off_t)kMaxFileForGrep) return YES;
                NSString *why = nil;
                NSData *d = ReadScoped(folders, links, p, kMaxFileForGrep, NULL, &why);
                if (!d || Binary(d)) return YES;
                NSString *text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
                if (!text || !Matches(whole, text)) return YES;
                __block NSInteger lineNo = 0;
                [text enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
                    lineNo++;
                    if (!Matches(re, line)) return;
                    if (hits < cap) {
                        [out appendFormat:@"%@:%ld: %@\n", Tilde(p), (long)lineNo, Prefix(MMRedact(line), 300)];
                    } else more++;
                    hits++;
                }];
                return out.length < kMaxOutput;
            });
        }
        if (!hits) [out appendString:grep ? @"No matches.\n" : @"No files match.\n"];
        if (more) [out appendFormat:@"%lu more not shown.\n", (unsigned long)more];
        if (!complete) [out appendString:@"The walk stopped at its limit, so the list may be short.\n"];
        return out;
    }
    *refused = [NSString stringWithFormat:@"there is no tool named %@", name ?: @"(none)"];
    return nil;
}

static NSString *Line(id obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingWithoutEscapingSlashes error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{}";
}

int MMInvestigateServeTools(NSArray<NSString *> *folders, NSString *audit, MMInvestigateReadLine readLine, MMInvestigateWriteLine write) {
    if (!MMLegacyEffectsAllowed()) return 3; // Read-only, before opening the audit file or reading stdin.
    // Only keep original, canonical directories and count overlapping roots once.
    NSMutableArray *roots = [NSMutableArray new];
    for (NSString *folder in MMInvestigateFolders(folders)) if ([folders containsObject:folder]) [roots addObject:folder];
    NSFileHandle *log = nil;
    if (audit.length) {
        int fd = open(audit.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
        if (fd >= 0) {
            struct stat st;
            if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) log = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
            else close(fd);
        }
    }
    NSString *line;
    while ((line = readLine())) {
        @autoreleasepool {
            NSDictionary *m = Dict([NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data options:0 error:nil]);
            if (!m) continue;
            id rid = m[@"id"];
            NSString *method = Str(m[@"method"]);
            if (!Str(rid) && ![rid isKindOfClass:NSNumber.class]) continue;
            NSDictionary *params = Dict(m[@"params"]) ?: @{};
            id result = nil;
            if ([method isEqualToString:@"initialize"]) {
                result = @{@"protocolVersion": Str(params[@"protocolVersion"]) ?: @"2025-06-18", @"capabilities": @{@"tools": @{}},
                           @"serverInfo": @{@"name": @"minmacs", @"version": @"2.0"}};
            } else if ([method isEqualToString:@"ping"]) {
                result = @{};
            } else if ([method isEqualToString:@"tools/list"]) {
                result = @{@"tools": ToolList()};
            } else if ([method isEqualToString:@"tools/call"]) {
                NSString *subject = nil, *refused = nil;
                NSString *text = BoundedOutput(CallTool(roots, Str(params[@"name"]), Dict(params[@"arguments"]) ?: @{}, &subject, &refused));
                NSString *body = text ?: [NSString stringWithFormat:@"Refused: %@.", refused];
                result = @{@"content": @[@{@"type": @"text", @"text": body}], @"isError": text ? @NO : @YES};
                NSMutableDictionary *a = [@{@"tool": Str(params[@"name"]) ?: @"", @"bytes": @(text ? [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : 0)} mutableCopy];
                if (subject) a[@"path"] = Tilde(subject);
                if (refused) a[@"refused"] = MMRedact(Tilde(refused)) ?: @"";
                if (log && ![log writeData:[[Line(a) stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding] error:nil]) {
                    [log closeAndReturnError:nil];
                    log = nil;
                }
            }
            if (result) write(Line(@{@"jsonrpc": @"2.0", @"id": rid, @"result": result}));
            else write(Line(@{@"jsonrpc": @"2.0", @"id": rid, @"error": @{@"code": @(-32601), @"message": @"method not found"}}));
        }
    }
    [log closeAndReturnError:nil];
    return 0;
}
