// The one undo engine: records, the Trash, the recovery folder, git bundles, restore and tool commands.
// Ported from WorkForest's WFRemove and WFRestore, LocoHost's restart command and Noo-Noo's Grave.
// Records go to the log of P38 as append-only rows. Only temporary copies made by Restore are discarded here.
// The one place Act deletes is MMRemovalApply in MMRemovalApply.m, and MMRemovalDecide never asks it to: everything
// MinMacs removes keeps a way back.
#import <AppKit/AppKit.h>
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMRemoval.h"
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <copyfile.h>
#include <dirent.h>
#include <stdio.h>
#include <os/lock.h>
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMGains.h"
#import "Core/Know/MMGit.h"

static const uint64_t kRecoverFileMax = 20ull << 20, kRecoverTotalMax = 100ull << 20;   // as WorkForest's SaveIgnored
static NSString *const kTable = @"undo";

static NSString *StateName(MMUndoState s) {
    switch (s) {
        case MMUndoPending: return @"pending";
        case MMUndoDone: return @"done";
        case MMUndoFailed: return @"failed";
        case MMUndoRestored: return @"restored";
    }
    return @"pending";
}
static MMUndoState StateFrom(NSString *s) {
    if ([s isEqualToString:@"done"]) return MMUndoDone;
    if ([s isEqualToString:@"failed"]) return MMUndoFailed;
    if ([s isEqualToString:@"restored"]) return MMUndoRestored;
    return MMUndoPending;
}

#pragma mark - The log

static BOOL LogAppend(NSDictionary *body) {
    MMLogEntry *entry = [MMLog.shared append:kTable rid:body[@"rid"] expert:body[@"expert"] subject:body[@"subject"] state:body[@"state"] body:body];
    return [MMRecordString(entry.body, @"rid") isEqualToString:body[@"rid"]];
}
/// Issue #52. What the log said for a question, kept until MMLogTableStamp(kTable) moves, so a list asked again with nothing
/// written since parses nothing: the stranded and waiting lists each read every record, and Noo-Noo's Undo list read
/// all 404 of its records, 10 MB of JSON, each minute to keep 50. The bodies are immutable, so callers share them.
/// An answer goes 30 seconds after it was read, so the whole log that recovery reads at launch is not held after.
static NSArray *Kept(NSString *question, NSArray *(^ask)(void)) {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSMutableDictionary<NSString *, NSArray *> *kept;   // question to [stamp, answer]
    // Issue #52: the undo table's own stamp, so a write to another table or a trend point keeps the answers.
    NSString *stamp = MMLogTableStamp(kTable);   // read before the query, so a write during it reads again next time
    os_unfair_lock_lock(&lock);
    NSArray *hit = [kept[question].firstObject isEqualToString:stamp] ? kept[question].lastObject : nil;
    os_unfair_lock_unlock(&lock);
    if (hit) return hit;
    NSArray *answer = ask() ?: @[];
    NSArray *entry = @[stamp, answer];
    os_unfair_lock_lock(&lock);
    if (!kept || kept.count > 32) kept = [NSMutableDictionary new];
    kept[question] = entry;
    os_unfair_lock_unlock(&lock);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * (int64_t)NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        os_unfair_lock_lock(&lock);
        if (kept[question] == entry) [kept removeObjectForKey:question];
        os_unfair_lock_unlock(&lock);
    });
    return answer;
}

/// The newest body of each record, newest first: all of them with limit 0, else the newest limit.
static NSArray<NSDictionary *> *LogLatest(NSString *expert, NSUInteger limit) {
    NSString *q = [NSString stringWithFormat:@"latest|%@|%lu", expert ?: @"*", (unsigned long)limit];
    return Kept(q, ^NSArray *{
        NSMutableArray *out = [NSMutableArray new];
        for (MMLogEntry *e in [MMLog.shared latest:kTable expert:expert subject:nil since:nil limit:limit ?: 100000]) if (e.body) [out addObject:e.body];
        return [out copy];
    });
}
/// The records that have parts: the parents the newest bodies name. Issue #52: only the ids are kept, until a row is
/// added to the undo table, with no limit in time, since each ask read every row of the table with its body.
static NSSet<NSString *> *LogParents(void) {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSString *keptStamp; static NSSet<NSString *> *kept;
    NSString *stamp = MMLogTableStamp(kTable);   // read before the query, as Kept reads it
    os_unfair_lock_lock(&lock);
    NSSet *hit = [keptStamp isEqualToString:stamp] ? kept : nil;
    os_unfair_lock_unlock(&lock);
    if (hit) return hit;
    NSMutableSet<NSString *> *parents = [NSMutableSet new];
    for (MMLogEntry *e in [MMLog.shared latest:kTable holding:@"\"parentRid\""])
        if (MMRecordString(e.body, @"parentRid")) [parents addObject:MMRecordString(e.body, @"parentRid")];
    NSSet *answer = [parents copy];
    os_unfair_lock_lock(&lock);
    keptStamp = stamp; kept = answer;
    os_unfair_lock_unlock(&lock);
    return answer;
}
static NSDictionary *LogLatestOf(NSString *rid) {
    return rid ? [MMLog.shared history:rid].lastObject.body : nil;
}

#pragma mark - Restores an expert does

static NSMutableDictionary<NSString *, NSString *(^)(id)> *Restorers(void) {
    static NSMutableDictionary *d; static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [NSMutableDictionary new]; });
    return d;
}
void MMUndoRestoreKey(NSString *key, NSString *(^restore)(id value)) {
    if (!key.length) return;
    @synchronized (Restorers()) { Restorers()[key] = [restore copy]; }
}
static NSArray<NSString *> *RestorerKeys(void) { @synchronized (Restorers()) { return Restorers().allKeys; } }
static NSString *(^RestorerFor(NSString *key))(id) { @synchronized (Restorers()) { return Restorers()[key]; } }

#pragma mark - The one checked reader

static id Field(id from, NSString *key) { return [from isKindOfClass:NSDictionary.class] && key ? ((NSDictionary *)from)[key] : nil; }
static BOOL IsFlag(id v) { return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID(); }
NSString *MMRecordString(id from, NSString *key) { id v = Field(from, key); return [v isKindOfClass:NSString.class] ? v : nil; }
NSNumber *MMRecordNumber(id from, NSString *key) { id v = Field(from, key); return [v isKindOfClass:NSNumber.class] && !IsFlag(v) ? v : nil; }
BOOL MMRecordFlag(id from, NSString *key) { id v = Field(from, key); return IsFlag(v) && [v boolValue]; }
BOOL MMRecordIsFlag(id from, NSString *key) { return IsFlag(Field(from, key)); }
BOOL MMRecordHas(id from, NSString *key) { return Field(from, key) != nil; }
NSDictionary *MMRecordDict(id from, NSString *key) { id v = Field(from, key); return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSArray *ListOf(id from, NSString *key, Class kind) {
    id v = Field(from, key);
    if (![v isKindOfClass:NSArray.class]) return nil;
    NSMutableArray *out = [NSMutableArray new];
    for (id x in (NSArray *)v) if ([x isKindOfClass:kind]) [out addObject:x];
    return out;
}
NSArray<NSDictionary *> *MMRecordList(id from, NSString *key) { return ListOf(from, key, NSDictionary.class); }
NSArray<NSString *> *MMRecordStrings(id from, NSString *key) { return ListOf(from, key, NSString.class); }
NSArray<NSDictionary *> *MMRecordTrashed(id payload) {
    NSArray<NSDictionary *> *t = MMRecordList(payload, @"trashed") ?: @[];
    NSDictionary *h = MMRecordDict(payload, @"held");
    if (!h) return t;
    NSMutableDictionary *e = [NSMutableDictionary new];
    for (NSString *k in @[@"from", @"to", @"ino", @"dev", @"vol"]) if (h[k]) e[k] = h[k];
    return [t arrayByAddingObject:e];
}

/// The UUID of the volume that holds the folder of path, or nil when it has none. The folder is asked, not the item,
/// so a symlink is never followed to another volume.
static NSString *VolumeOf(NSString *path) {
#ifdef MM_TESTS
    // A check can make the UUID unreadable, as on a volume that has none. Only with MINMACS_HOME set.
    if (getenv("MINMACS_TEST_NO_VOLUME_UUID") && NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) return nil;
#endif
    NSString *uuid = nil;
    [[NSURL fileURLWithPath:path.stringByDeletingLastPathComponent] getResourceValue:&uuid forKey:NSURLVolumeUUIDStringKey error:nil];
    return [uuid isKindOfClass:NSString.class] && uuid.length ? uuid : nil;
}

static BOOL HasPathBytes(NSString *path) {
    const char *utf8 = path.UTF8String;
    return utf8 && strlen(utf8) == [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

NSDictionary *MMFileIdentity(NSString *path) {
    struct stat st;
    if (!path.length || !HasPathBytes(path) || lstat(path.fileSystemRepresentation, &st) != 0) return nil;
    NSMutableDictionary *d = [@{@"ino": @(st.st_ino), @"dev": @(st.st_dev)} mutableCopy];
    NSString *vol = VolumeOf(path);
    if (vol) d[@"vol"] = vol;
    return d;
}
int MMFileIsEntry(NSString *path, NSDictionary *entry) { return MMFileIsEntryCheck(path, entry, NULL); }
int MMFileIsEntryCheck(NSString *path, NSDictionary *entry, BOOL *uuidUnread) {
    if (uuidUnread) *uuidUnread = NO;
    NSNumber *ino = MMRecordNumber(entry, @"ino");
    NSString *vol = MMRecordString(entry, @"vol");
    if (!ino || (!vol && !MMRecordNumber(entry, @"dev"))) return -1;
    struct stat st;
    if (!path.length || !HasPathBytes(path) || lstat(path.fileSystemRepresentation, &st) != 0) return 0;
    if ((unsigned long long)st.st_ino != ino.unsignedLongLongValue) return 0;
    // The device number changes when a volume comes back, so it is never compared. The volume's UUID is. An entry
    // written on a volume with no UUID has none, and is matched by its inode alone at that path.
    if (!vol) return 1;
    NSString *now = VolumeOf(path);
    // A UUID that cannot be read now cannot say it is the same file, so it is not, and the caller says why.
    if (!now && uuidUnread) *uuidUnread = YES;
    return [now isEqualToString:vol] ? 1 : 0;
}

/// Why the list k of a payload cannot be read, or nil when it reads or is not there.
static NSString *ListDamage(NSDictionary *p, NSString *k) {
    id v = p[k];
    if (!v) return nil;
    if (![v isKindOfClass:NSArray.class]) return [k stringByAppendingString:@" is no list"];
    for (id x in (NSArray *)v) {
        if (![x isKindOfClass:NSDictionary.class]) return [k stringByAppendingString:@" holds an entry that is no entry"];
        if (![k isEqualToString:@"staged"] && ![k isEqualToString:@"trashed"]) continue;
        // An empty path says nothing either, and would raise where a path is asked of the disk.
        if (!MMRecordString(x, @"from").length || !MMRecordString(x, @"to").length) return [k stringByAppendingString:@" holds an entry that does not say where its item was"];
        for (NSString *n in @[@"dev", @"ino"]) if (x[n] && !MMRecordNumber(x, n)) return [NSString stringWithFormat:@"%@ holds an entry whose %@ is no number", k, n];
        if (x[@"vol"] && !MMRecordString(x, @"vol")) return [k stringByAppendingString:@" holds an entry whose vol is no text"];
    }
    return nil;
}

/// Why a family's "held" folder cannot be read, or nil when it reads or is not there.
static NSString *HeldDamage(NSDictionary *p) {
    id v = p[@"held"];
    if (!v) return nil;
    if (![v isKindOfClass:NSDictionary.class]) return @"held is no dictionary";
    NSDictionary *h = v;
    if (!MMRecordString(h, @"from").length || !MMRecordString(h, @"to").length) return @"held does not say where its folder was";
    for (NSString *n in @[@"dev", @"ino", @"memberDev"]) if (h[n] && !MMRecordNumber(h, n)) return [NSString stringWithFormat:@"held's %@ is no number", n];
    for (NSString *n in @[@"vol", @"memberVol"]) if (h[n] && !MMRecordString(h, n)) return [NSString stringWithFormat:@"held's %@ is no text", n];
    id m = h[@"members"];
    if (![m isKindOfClass:NSArray.class]) return @"held's members are no list";
    for (id x in (NSArray *)m)
        if (![x isKindOfClass:NSDictionary.class] || !MMRecordString(x, @"name").length || !MMRecordNumber(x, @"ino")) return @"held names a member that does not say which file it is";
    return nil;
}

/// Why a payload cannot be read, or nil. Only fields Act acts on, and only when they are there.
static NSString *PayloadDamage(NSDictionary *p) {
    for (NSString *k in @[@"staged", @"trashed", @"deleted", @"unstaged"]) { NSString *d = ListDamage(p, k); if (d) return d; }
    NSString *hd = HeldDamage(p);
    if (hd) return hd;
    if (p[@"asked"] && (![p[@"asked"] isKindOfClass:NSArray.class] || [MMRecordStrings(p, @"asked") count] != [p[@"asked"] count])) return @"asked is no list of paths";
    for (NSString *k in @[@"removal", @"bundle", @"recovery", @"worktree", @"restart", @"relaunch"]) if (p[k] && !MMRecordDict(p, k)) return [k stringByAppendingString:@" is no dictionary"];
    for (NSString *k in @[@"stagedIn", @"path"]) if (p[k] && !MMRecordString(p, k)) return [k stringByAppendingString:@" is no text"];
    if (p[@"finishing"] && !IsFlag(p[@"finishing"])) return @"finishing is neither yes nor no";
    return nil;
}

#pragma mark - Records

@interface MMUndoRecord ()
@property (readwrite, copy) NSString *rid, *expert, *kind, *findingID, *subject, *why, *by, *parentRid, *error;
@property (readwrite) MMUndoState state;
@property (readwrite) NSDate *at;
@property (readwrite) NSDictionary *payload;
@property (readwrite) int64_t freedBytes;
@property BOOL hasParts;
@property (copy) NSString *bodyDamage;
@property (readwrite) BOOL stateUnread;
@end

@implementation MMUndoRecord
+ (instancetype)fromBody:(NSDictionary *)b {
    if (![b isKindOfClass:NSDictionary.class] || ![b[@"rid"] isKindOfClass:NSString.class]) return nil;
    MMUndoRecord *r = [MMUndoRecord new];
    id (^str)(NSString *) = ^id(NSString *k) { return [b[k] isKindOfClass:NSString.class] ? b[k] : nil; };
    r.rid = b[@"rid"]; r.expert = str(@"expert"); r.kind = str(@"kind"); r.findingID = str(@"findingID");
    r.subject = str(@"subject"); r.why = str(@"why"); r.by = str(@"by"); r.parentRid = str(@"parentRid"); r.error = str(@"error");
    r.state = StateFrom(str(@"state"));
    r.stateUnread = b[@"state"] && ![@[@"pending", @"done", @"failed", @"restored"] containsObject:str(@"state") ?: @""];
    r.at = [NSDate dateWithTimeIntervalSince1970:MMRecordNumber(b, @"at").doubleValue];
    r.payload = MMRecordDict(b, @"payload") ?: @{};
    r.freedBytes = MMRecordNumber(b, @"freedBytes").longLongValue;
    if (!MMRecordNumber(b, @"at")) r.bodyDamage = @"its time is no number";
    else if (b[@"freedBytes"] && !MMRecordNumber(b, @"freedBytes")) r.bodyDamage = @"its freed bytes are no number";
    else if (b[@"payload"] && !MMRecordDict(b, @"payload")) r.bodyDamage = @"its payload is no dictionary";
    // What says which record it is and where it stands. One of another type would hide a Wrap Up from recovery or a
    // part from its Wrap Up, so it is damage, named like the rest.
    else for (NSArray *k in @[@[@"kind", @"kind"], @[@"state", @"state"], @[@"parentRid", @"parent"]])
        if (b[k[0]] && !str(k[0])) { r.bodyDamage = [NSString stringWithFormat:@"its %@ is no text", k[1]]; break; }
    if (!r.bodyDamage && r.stateUnread) r.bodyDamage = @"its state is none MinMacs writes";
    return r;
}
+ (instancetype)fromBody:(NSDictionary *)body hasParts:(BOOL)parts {
    MMUndoRecord *r = [self fromBody:body];
    r.hasParts = parts;
    return r;
}
- (NSDictionary *)body {
    NSMutableDictionary *b = [NSMutableDictionary new];
    b[@"rid"] = self.rid; b[@"state"] = StateName(self.state); b[@"at"] = @(self.at.timeIntervalSince1970);
    b[@"payload"] = self.payload ?: @{}; b[@"freedBytes"] = @(self.freedBytes);
    b[@"expert"] = self.expert; b[@"kind"] = self.kind; b[@"findingID"] = self.findingID; b[@"subject"] = self.subject;
    b[@"why"] = self.why; b[@"by"] = self.by; b[@"parentRid"] = self.parentRid; b[@"error"] = self.error;
    return b;
}
- (NSString *)damage { return self.bodyDamage ?: PayloadDamage(self.payload); }
- (NSString *)moveDamage { return self.bodyDamage ?: ListDamage(self.payload, @"staged") ?: ListDamage(self.payload, @"trashed") ?: HeldDamage(self.payload); }
- (BOOL)deletedNow { return MMRecordFlag(MMRecordDict(self.payload, @"removal"), @"deleted"); }
- (BOOL)canRestore {
    if (self.state != MMUndoDone && self.state != MMUndoFailed) return NO;
    if ([self.kind isEqualToString:@"tool"]) return NO;
    NSDictionary *p = self.payload;
    // A record an older MinMacs wrote under the Delete choice kept no way back. A git bundle was still taken, and
    // restore names it.
    // Only once the thing is gone: what a Wrap Up part staged in MinMacs's folder can still come back.
    if (self.state == MMUndoDone && self.deletedNow && [MMRecordString(MMRecordDict(p, @"removal"), @"choice") isEqualToString:@"delete"]) return NO;
    // Every field through the checked reader: a field of another shape reads as absent.
    BOOL moved = MMRecordList(p, @"trashed").count || MMRecordList(p, @"staged").count || MMRecordList(MMRecordDict(p, @"held"), @"members").count;
    // A failed action may have moved some files aside before it stopped, and those come back. A failed stop or quit
    // left its server or app running, so its restart or relaunch would start a second copy: it restores nothing.
    if (self.state == MMUndoFailed) return self.hasParts || moved || MMRecordDict(p, @"bundle") || MMRecordDict(p, @"recovery");
    if (self.hasParts || moved || MMRecordDict(p, @"restart") || MMRecordDict(p, @"bundle") || MMRecordDict(p, @"worktree") || MMRecordDict(p, @"recovery") || MMRecordDict(p, @"relaunch")) return YES;
    for (NSString *k in RestorerKeys()) if (p[k]) return YES;
    return NO;
}
@end

#pragma mark - Running a command

/// Runs a binary with a timeout and returns its status, or -1 when it would not start or ran too long.
/// Only the process started here is ever signaled.
static int RunTool(NSString *path, NSArray<NSString *> *args, NSString *cwd, NSDictionary *env, NSTimeInterval timeout,
                   NSString **output) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:path];
    t.arguments = args ?: @[];
    if (cwd) t.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
    if (env.count) {
        NSMutableDictionary *e = [NSProcessInfo.processInfo.environment mutableCopy];
        [e addEntriesFromDictionary:env];
        t.environment = e;
    }
    // MMRunTask drains both pipes on one thread, and past the limit sends SIGTERM, then SIGKILL, and stops reading.
    NSData *o = nil, *x = nil;
    MMRunResult r = MMRunTask(t, nil, timeout > 0 ? timeout : 600, &o, &x);
    if (!r.didRun) { if (output) *output = @"the command would not start"; return -1; }
    if (output) {
        NSMutableData *all = [o ?: NSData.data mutableCopy];
        [all appendData:x ?: NSData.data];
        *output = [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding] ?: @"";
    }
    return r.timedOut ? -1 : r.status;
}

/// git through MMGitPath and MMRun, with MMGit's environment, so $MINMACS_GIT and a test's git config apply here too.
/// Returns git's status, or -1 when no git is installed, it would not start or it ran past two minutes.
/// output holds stdout and then stderr, trimmed, for the error tails below.
static int RunGit(NSArray<NSString *> *args, int directory, NSString **output) {
    NSString *git = MMGitPath();
    if (!git) { if (output) *output = @"no git is installed"; return -1; }
    NSData *o = nil, *x = nil;
    MMRunResult r = directory < 0 ? MMRun(git, args, nil, MMGitEnvironment(), nil, 120, &o, &x)
                                  : MMRunInDirectory(git, args, MMGitEnvironment(), directory, 120, &o, &x);
    if (output) {
        NSMutableData *all = [o ?: NSData.data mutableCopy];
        [all appendData:x ?: NSData.data];
        NSString *out = !r.didRun ? @"git would not start" : r.timedOut ? @"git ran past two minutes"
                      : [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding] ?: @"";
        *output = [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    return !r.didRun || r.timedOut ? -1 : r.status;
}

static int Git(NSString *dir, NSArray<NSString *> *args, NSString **output) {
    return RunGit([@[@"-C", dir ?: @"/"] arrayByAddingObjectsFromArray:args], -1, output);
}

static NSString *Quoted(NSArray<NSString *> *argv) {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *a in argv) {
        BOOL plain = a.length && [a rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\"'\\$`*?&|;<>()"]].location == NSNotFound;
        [parts addObject:plain ? a : [NSString stringWithFormat:@"'%@'", [a stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]]];
    }
    return [parts componentsJoinedByString:@" "];
}

static NSString *Tail(NSString *s, NSUInteger max) {
    return s.length > max ? [s substringFromIndex:s.length - max] : (s ?: @"");
}

static BOOL RelativePath(NSString *path) {
    if (!HasPathBytes(path)) return NO;
    for (NSString *component in [path componentsSeparatedByString:@"/"])
        if (!component.length || [component isEqualToString:@"."] || [component isEqualToString:@".."]) return NO;
    return YES;
}

static const int kRecoveryDirFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;

static int OpenRecoveryChild(int dir, const char *name, int flags, BOOL create) {
    int next = openat(dir, name, flags);
    if (next < 0 && errno == ENOENT && create && (mkdirat(dir, name, 0777) == 0 || errno == EEXIST))
        next = openat(dir, name, flags);
    return next;
}

static int OpenRecoveryRoot(NSString *path, BOOL create) {
    if (![path hasPrefix:@"/"] || !HasPathBytes(path)) return -1;
    NSArray<NSString *> *names = path.pathComponents;
    if ([names containsObject:@"."] || [names containsObject:@".."]) return -1;
    // macOS spells these root aliases with and without /private. Start at the fixed directory and open every name.
    BOOL systemAlias = names.count > 1 && [@[@"tmp", @"var", @"etc"] containsObject:names[1]];
    const int flags = O_SEARCH | O_NOFOLLOW | O_CLOEXEC;
    int dir = open(systemAlias ? "/private" : "/", flags);
    for (NSUInteger i = 1; dir >= 0 && i < names.count; i++) {
        NSString *name = names[i];
        if ([name isEqualToString:@"/"]) break;   // a trailing slash is its own path component
        int next = OpenRecoveryChild(dir, name.fileSystemRepresentation, flags, create);
        close(dir);
        dir = next;
    }
    return dir;
}

static NSData *RecoveryLinkTarget(int dir, const char *name, char *target) {
    ssize_t n = readlinkat(dir, name, target, PATH_MAX);
    if (n < 0 || n == PATH_MAX) return nil;
    target[n] = '\0';
    return [NSData dataWithBytes:target length:(NSUInteger)n];
}

/// Recovery lists name entries beneath their root. A link inside that root cannot stand in for a directory.
static BOOL CaptureParents(NSString *root, NSString *rel) {
    NSArray<NSString *> *names = [rel componentsSeparatedByString:@"/"];
    NSString *path = root;
    for (NSUInteger i = 0; i + 1 < names.count; i++) {
        path = [path stringByAppendingPathComponent:names[i]];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0) return errno == ENOENT;
        if (!S_ISDIR(st.st_mode)) return NO;
    }
    return YES;
}

#pragma mark - The engine

@implementation MMUndo

+ (instancetype)shared {
    static MMUndo *u;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ u = [MMUndo new]; });
    return u;
}

- (BOOL)write:(MMUndoRecord *)r { return LogAppend(r.body); }

- (MMUndoRecord *)begin:(NSString *)expert kind:(NSString *)kind finding:(NSString *)findingID subject:(NSString *)subject
                    why:(NSString *)why by:(NSString *)by parent:(NSString *)parent payload:(NSDictionary *)payload {
    MMUndoRecord *r = [MMUndoRecord new];
    r.rid = [[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] substringToIndex:12].lowercaseString;
    r.expert = expert; r.kind = kind; r.findingID = findingID; r.subject = subject; r.why = why; r.by = by;
    r.parentRid = parent; r.state = MMUndoPending; r.at = NSDate.date; r.payload = payload ?: @{};
    @synchronized (self) { if (![self write:r]) return nil; }
    return r;
}

- (BOOL)note:(MMUndoRecord *)record payload:(NSDictionary *)more {
    if (!record || !more.count) return NO;
    @synchronized (self) {
        NSMutableDictionary *p = [record.payload mutableCopy] ?: [NSMutableDictionary new];
        [p addEntriesFromDictionary:more];
        record.payload = p;
        return [self write:record];
    }
}

- (void)finish:(MMUndoRecord *)record ok:(BOOL)ok freed:(int64_t)bytes error:(NSString *)error {
    if (!record) return;
    @synchronized (self) {
        record.state = ok ? MMUndoDone : MMUndoFailed;
        record.freedBytes = bytes;
        record.error = error;
        [self write:record];
    }
}

NSString *MMTrashFolder(void) {
    // MMSupportDir is MINMACS_HOME then, spelled as the test gave it, so paths in records match the test's own.
    return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length ? [MMSupportDir() stringByAppendingPathComponent:@"Trash"] : nil;
}

/// Moves item into folder under a name nothing there holds yet, as the Finder does: "name", then "name 2".
static NSURL *MoveInto(NSString *folder, NSURL *item, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    NSString *name = item.path.lastPathComponent, *base = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    NSString *to = [folder stringByAppendingPathComponent:name];
    for (NSUInteger n = 2; [fm fileExistsAtPath:to] || [fm destinationOfSymbolicLinkAtPath:to error:nil]; n++) {
        NSString *next = [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)n];
        to = [folder stringByAppendingPathComponent:ext.length ? [next stringByAppendingPathExtension:ext] : next];
    }
    return [fm moveItemAtPath:item.path toPath:to error:error] ? [NSURL fileURLWithPath:to] : nil;
}

- (NSURL *)trash:(NSURL *)item record:(MMUndoRecord *)record error:(NSError **)error {
    NSDictionary *identity = nil;
    NSURL *to = [self moveToTrash:item record:record identity:&identity error:error];
    if (!to) return nil;
    @synchronized (self) {
        NSMutableArray *t = [MMRecordList(record.payload, @"trashed") mutableCopy] ?: [NSMutableArray new];
        // The very file that now waits there, MMFileIdentity, so nothing else at that Trash path is ever taken for
        // it when it goes back.
        NSMutableDictionary *entry = [@{@"from": item.path, @"to": to.path} mutableCopy];
        [entry addEntriesFromDictionary:identity ?: @{}];
        [t addObject:entry];
        [self note:record payload:@{@"trashed": t}];
    }
    return to;
}

/// The move to the Trash and MinMacs's own list of it, before and after, for -trash:record:error: and for a family's
/// folder. *identity is the identity the list holds for it in the Trash. The record is not written here.
- (NSURL *)moveToTrash:(NSURL *)item record:(MMUndoRecord *)record identity:(NSDictionary **)identityOut error:(NSError **)error {
    // Issue #74: MinMacs's own list names the item before it moves, so only what MinMacs sent there ever comes back
    // from the Trash. When that list cannot be written the item stays where it is. With nothing at the path the move
    // below fails and says so in its own words, and should something come there in between, no list names it.
    NSDictionary *before = MMFileIdentity(item.path);
    if (!before) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:@{NSFilePathErrorKey: item.path ?: @""}];
        return nil;
    }
    if (record.rid.length && !MMRemovalTrashListNote(record.rid, item.path, nil, before)) {
        if (error) *error = [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: MMRemovalTrashListUnwritten}];
        return nil;
    }
    MM_TEST_STOP_TRASH("before-move");   // a check stops here, and at the two below, as a crash would, issue #113
    NSURL *to = nil;
    NSString *folder = MMTrashFolder();
    if (folder) to = MoveInto(folder, item, error);
    else if (![NSFileManager.defaultManager trashItemAtURL:item resultingItemURL:&to error:error]) to = nil;
    if (!to) { if (record.rid.length) MMRemovalTrashListDrop(record.rid, item.path, nil); return nil; }
    MM_TEST_STOP_TRASH("after-move");
    // The identity in the Trash, written into the list after the move. The record's entry takes what the list holds,
    // so the two always agree. When that write fails the item is in the Trash and named in the record, and recovery
    // and an Undo leave it there and say why.
    NSDictionary *identity = MMFileIdentity(to.path);
    identity = (record.rid.length ? MMRemovalTrashListNote(record.rid, item.path, to.path, identity) : nil) ?: identity;
    MM_TEST_STOP_TRASH("after-list");
    if (identityOut) *identityOut = identity;
    return to;
}

#pragma mark A family's members, in one folder in the Trash

/// The members' entries of a "held" folder, each {from, to, ino, vol | dev} as -moveBack:from: takes them: from is
/// the folder's old place's own folder plus the member's name, to the folder in the Trash plus that name. A name that
/// is not one plain name, or an entry with no inode, gives none, so a record can only ever move a file out of that
/// one folder into the one folder the family lay in.
static NSArray<NSDictionary *> *HeldMembers(NSDictionary *h) {
    NSString *from = MMRecordString(h, @"from"), *to = MMRecordString(h, @"to");
    if (!from.length || !to.length) return @[];
    NSString *root = from.stringByDeletingLastPathComponent, *vol = MMRecordString(h, @"memberVol");
    NSNumber *dev = MMRecordNumber(h, @"memberDev");
    NSMutableArray *out = [NSMutableArray new];
    for (NSDictionary *m in MMRecordList(h, @"members")) @autoreleasepool {
        NSString *name = MMRecordString(m, @"name");
        NSNumber *ino = MMRecordNumber(m, @"ino");
        if (!name.length || !ino || [name rangeOfString:@"/"].location != NSNotFound || [name isEqualToString:@"."] || [name isEqualToString:@".."]) continue;
        NSMutableDictionary *e = [@{@"from": [root stringByAppendingPathComponent:name], @"to": [to stringByAppendingPathComponent:name], @"ino": ino} mutableCopy];
        if (vol) e[@"vol"] = vol; else if (dev) e[@"dev"] = dev;
        [out addObject:e];
    }
    return out;
}

- (NSInteger)trashMembers:(NSArray<NSString *> *)paths asFolder:(NSString *)name record:(MMUndoRecord *)record
                  refused:(NSMutableArray<NSString *> *)refused error:(NSError **)error {
    NSError *(^problem)(NSString *) = ^NSError *(NSString *w) { return [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: w}]; };
    NSString *root = paths.firstObject.stringByDeletingLastPathComponent;
    if (!paths.count || !root.length || !name.length || [name rangeOfString:@"/"].location != NSNotFound || !record.rid.length) {
        if (error) *error = problem(@"cannot verify what to move");
        return 0;
    }
    for (NSString *p in paths)
        if (![p.stringByDeletingLastPathComponent isEqualToString:root]) { if (error) *error = problem(@"the members do not lie in one folder"); return 0; }
    NSFileManager *fm = NSFileManager.defaultManager;
    // A new folder of MinMacs's own beside the members, under a name nothing there holds yet. It goes to the Trash
    // empty, through the same list as any item, and the members follow it there one rename each.
    NSString *holder = [root stringByAppendingPathComponent:name];
    for (NSUInteger n = 2; [fm fileExistsAtPath:holder] || [fm destinationOfSymbolicLinkAtPath:holder error:nil]; n++)
        holder = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu", name, (unsigned long)n]];
    if (mkdir(holder.fileSystemRepresentation, 0700) != 0) { if (error) *error = problem([NSString stringWithFormat:@"no folder could be made for them: %s", strerror(errno)]); return 0; }
    NSDictionary *identity = nil;
    NSURL *to = [self moveToTrash:[NSURL fileURLWithPath:holder] record:record identity:&identity error:error];
    // An empty folder MinMacs just made stays where it is when the Trash refuses it. Nothing is deleted.
    if (!to) return 0;
    struct stat ts;
    if (lstat(to.path.fileSystemRepresentation, &ts) != 0 || !S_ISDIR(ts.st_mode)) { if (error) *error = problem(@"the folder in the Trash cannot be read"); return 0; }
    // The record names the folder and every member before the first one moves, each by its id where it lies now.
    // A rename keeps the id, so the same entry names it in the Trash.
    NSMutableArray<NSDictionary *> *planned = [NSMutableArray arrayWithCapacity:paths.count];
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:paths.count];
    for (NSString *p in paths) @autoreleasepool {
        struct stat st;
        NSString *n = p.lastPathComponent;
        if ([p.pathComponents containsObject:@".."] || [p.pathComponents containsObject:@"."] || lstat(p.fileSystemRepresentation, &st) != 0) {
            [refused addObject:[n stringByAppendingString:@": it is gone or its path is not a real path"]]; continue;
        }
        [planned addObject:@{@"name": n, @"ino": @(st.st_ino)}];
        [names addObject:p];
    }
    NSMutableDictionary *held = [@{@"from": holder, @"to": to.path, @"members": planned, @"memberDev": @(ts.st_dev)} mutableCopy];
    [held addEntriesFromDictionary:identity ?: @{}];
    NSString *vol = VolumeOf([to.path stringByAppendingPathComponent:@"x"]);
    if (vol) held[@"memberVol"] = vol;
    if (![self note:record payload:@{@"held": held}]) {
        if (error) *error = problem(@"the action failed");
        return 0;
    }
    // One rename each, never over a name the folder holds, and only for the very file the record names.
    NSMutableArray<NSDictionary *> *moved = [NSMutableArray arrayWithCapacity:planned.count];
    for (NSUInteger i = 0; i < planned.count; i++) @autoreleasepool {
        NSString *p = names[i], *n = planned[i][@"name"];
        struct stat st;
        if (lstat(p.fileSystemRepresentation, &st) != 0 || st.st_ino != [planned[i][@"ino"] unsignedLongLongValue]) {
            [refused addObject:[n stringByAppendingString:@": it changed since MinMacs looked"]]; continue;
        }
        NSString *dst = [to.path stringByAppendingPathComponent:n];
        // A member on another volume than the Trash fails here with EXDEV and stays where it is: never a copy.
        if (renamex_np(p.fileSystemRepresentation, dst.fileSystemRepresentation, RENAME_EXCL) != 0) {
            [refused addObject:[NSString stringWithFormat:@"%@: %s", n, strerror(errno)]]; continue;
        }
        [moved addObject:planned[i]];
    }
    // The record names what went, so an Undo looks for no member that never left.
    if (moved.count != planned.count) {
        held[@"members"] = moved;
        [self note:record payload:@{@"held": held}];
    }
    return (NSInteger)moved.count;
}

/// Why the "held" folder h of record r may not give back its members, or nil: it waits directly in a Trash, it is the
/// very folder MinMacs made, and MinMacs's own list of what r sent to the Trash names it, as for a "trashed" entry.
static NSString *TrashedWhyNot(MMUndoRecord *r, NSDictionary *x);
static NSString *HeldWhyNot(MMUndoRecord *r, NSDictionary *h) {
    NSString *to = MMRecordString(h, @"to");
    struct stat st;
    if (!to.length || lstat(to.fileSystemRepresentation, &st) != 0) return @"the Trash no longer holds the folder they went to";
    return TrashedWhyNot(r, h);
}

/// Back from the folder in the Trash: each member to its old name, as -moveBack:from: moves a "trashed" item. The
/// folder stays in the Trash, empty, and leaves MinMacs's list, so nothing names it any more. Returns nil, or what is
/// not back, in words: the first three reasons and how many more.
- (NSString *)unhold:(NSDictionary *)h of:(MMUndoRecord *)r {
    NSString *why = HeldWhyNot(r, h);
    if (why) return [NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(h, @"to") ?: @"the folder", why];
    NSArray *items = HeldMembers(h);
    if (items.count != MMRecordList(h, @"members").count) return @"the record names a member it does not say how to put back, so MinMacs moves none";
    NSString *problem = [self moveBack:items from:@"the Trash"];
    if (!problem) { MMRemovalTrashListDrop(r.rid, MMRecordString(h, @"from"), MMRecordString(h, @"to")); return nil; }
    NSArray *all = [problem componentsSeparatedByString:@"; "];
    if (all.count <= 3) return problem;
    return [NSString stringWithFormat:@"%@; and %lu more", [[all subarrayWithRange:NSMakeRange(0, 3)] componentsJoinedByString:@"; "], (unsigned long)(all.count - 3)];
}

/// One plain file or symlink of a folder, by itself. A file is opened without following a link and without waiting,
/// and copied only when it is still a plain file, so a pipe, a socket or a device put in its place is never read.
static BOOL RecoverOne(NSString *from, NSString *to, const struct stat *st, NSString *rel, NSMutableDictionary *links) {
    if (S_ISLNK(st->st_mode)) {
        char target[PATH_MAX + 1], had[PATH_MAX + 1];
        NSData *data = RecoveryLinkTarget(AT_FDCWD, from.fileSystemRepresentation, target);
        if (!data) return NO;
        if (symlink(target, to.fileSystemRepresentation) != 0
            && (errno != EEXIST || ![data isEqualToData:RecoveryLinkTarget(AT_FDCWD, to.fileSystemRepresentation, had)])) return NO;
        // A restore can recreate this link as saved, and refuse a link substituted for a saved file.
        links[rel] = [data base64EncodedStringWithOptions:0];
        return YES;
    }
    int in = open(from.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (in < 0) return NO;
    struct stat now;
    BOOL ok = NO;
    if (fstat(in, &now) == 0 && S_ISREG(now.st_mode)) {
        int out = open(to.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (out >= 0) { ok = fcopyfile(in, out, NULL, COPYFILE_ALL) == 0; close(out); }
    }
    close(in);
    return ok;
}

/// A folder entry by entry, when it holds a pipe, a socket or a device or its whole copy failed, issue #97: each plain
/// file and symlink by itself, so they are saved, and what is not saved is named in skipped by its own path.
static void RecoverEach(NSString *src, NSString *dst, NSString *rel, NSMutableArray *saved, NSMutableArray *skipped,
                        NSMutableDictionary *links, uint64_t *total) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil]) { [skipped addObject:rel]; return; }
    NSDirectoryEnumerator *e = [fm enumeratorAtPath:src];
    for (NSString *sub in e) @autoreleasepool {
        NSString *from = [src stringByAppendingPathComponent:sub], *to = [dst stringByAppendingPathComponent:sub];
        NSString *name = [rel stringByAppendingPathComponent:sub];
        struct stat st;
        if (lstat(from.fileSystemRepresentation, &st) != 0) { [skipped addObject:name]; continue; }
        if (S_ISDIR(st.st_mode)) {
            if (![fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil]) { [skipped addObject:name]; [e skipDescendants]; }
            continue;
        }
        if ((S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) && RecoverOne(from, to, &st, name, links)) { [saved addObject:name]; *total += (uint64_t)st.st_size; }
        else [skipped addObject:name];
    }
}

- (NSString *)recover:(NSArray<NSString *> *)files from:(NSString *)root record:(MMUndoRecord *)record error:(NSString **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [[MMExpertDir(record.expert ?: @"core") stringByAppendingPathComponent:@"recovery"] stringByAppendingPathComponent:record.rid];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) {
        if (error) *error = @"the recovery folder could not be made";
        return nil;
    }
    NSMutableArray *saved = [NSMutableArray new], *skipped = [NSMutableArray new];
    NSMutableDictionary *links = [NSMutableDictionary new];
    uint64_t total = 0;
    for (NSString *rel in files) {
        if (!RelativePath(rel) || !CaptureParents(root, rel) || !CaptureParents(dir, rel)) { [skipped addObject:rel ?: @""]; continue; }
        NSString *src = [root stringByAppendingPathComponent:rel];
        uint64_t size = 0;
        struct stat own;
        if (lstat(src.fileSystemRepresentation, &own) != 0) { [skipped addObject:rel]; continue; }
        BOOL folder = S_ISDIR(own.st_mode), odd = !folder && !S_ISREG(own.st_mode) && !S_ISLNK(own.st_mode);
        NSMutableDictionary *folderLinks = nil;
        if (folder) {
            folderLinks = [NSMutableDictionary new];
            NSDirectoryEnumerator *e = [fm enumeratorAtPath:src];
            for (NSString *sub in e) @autoreleasepool {
                NSDictionary *attrs = e.fileAttributes;
                NSString *type = attrs.fileType;
                if ([type isEqualToString:NSFileTypeSymbolicLink]) {
                    // Record the original's target before copying it into the recovery folder.
                    char target[PATH_MAX + 1];
                    NSString *path = [src stringByAppendingPathComponent:sub];
                    NSData *data = RecoveryLinkTarget(AT_FDCWD, path.fileSystemRepresentation, target);
                    if (data) folderLinks[[rel stringByAppendingPathComponent:sub]] = [data base64EncodedStringWithOptions:0];
                    else odd = YES;
                } else if (![type isEqualToString:NSFileTypeRegular] && ![type isEqualToString:NSFileTypeDirectory]) odd = YES;
                size += attrs.fileSize;
                if (size > kRecoverTotalMax) break;
            }
        } else size = (uint64_t)own.st_size;
        if (size > kRecoverFileMax || total + size > kRecoverTotalMax) { [skipped addObject:rel]; continue; }
        NSString *to = [dir stringByAppendingPathComponent:rel];
        [fm createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        BOOL copied = !odd && (folder ? [fm copyItemAtPath:src toPath:to error:nil] : RecoverOne(src, to, &own, rel, links));
        if (copied) {
            if (folderLinks.count) [links addEntriesFromDictionary:folderLinks];
            [saved addObject:rel];
            total += size;
        }
        else if (folder) RecoverEach(src, to, rel, saved, skipped, links, &total);
        else [skipped addObject:rel];
    }
    if (![self note:record payload:@{@"recovery": @{@"dir": dir, @"root": root ?: @"", @"saved": saved, @"skipped": skipped, @"links": links}}]) {
        if (error) *error = @"it did not run";
        return nil;
    }
    return dir;
}

- (NSString *)bundle:(NSString *)worktree record:(MMUndoRecord *)record error:(NSString **)error {
    NSString *common = nil, *head = nil, *branch = nil, *count = nil, *out = nil;
    if (Git(worktree, @[@"rev-parse", @"--path-format=absolute", @"--git-common-dir"], &common) != 0 || !common.length) {
        if (error) *error = @"not a git worktree";
        return nil;
    }
    NSString *repo = [common.lastPathComponent isEqualToString:@".git"] ? common.stringByDeletingLastPathComponent : common;
    if (Git(worktree, @[@"rev-parse", @"HEAD"], &head) != 0 || !head.length) {
        if (error) *error = @"its HEAD could not be read";
        return nil;
    }
    if (Git(worktree, @[@"symbolic-ref", @"--quiet", @"--short", @"HEAD"], &branch) != 0) branch = nil;
    if (Git(worktree, @[@"rev-list", @"--count", @"HEAD", @"--not", @"--remotes"], &count) != 0) {
        if (error) *error = @"its commits could not be counted";
        return nil;
    }
    if (count.integerValue == 0) {
        if (error) *error = @"every commit is on a remote, so no bundle is needed";
        return nil;
    }
    NSString *dir = [MMExpertDir(record.expert ?: @"core") stringByAppendingPathComponent:@"bundles"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:[record.rid stringByAppendingPathExtension:@"bundle"]];
    if (Git(worktree, @[@"bundle", @"create", path, @"HEAD", @"--not", @"--remotes"], &out) != 0) {
        if (error) *error = [@"git bundle create failed: " stringByAppendingString:Tail(out, 300)];
        return nil;
    }
    if (Git(worktree, @[@"bundle", @"verify", path], &out) != 0) {
        if (error) *error = [@"git bundle verify failed: " stringByAppendingString:Tail(out, 300)];
        return nil;
    }
    NSMutableDictionary *b = [@{@"path": path, @"repo": repo, @"worktree": worktree, @"head": head,
                                @"commits": @(count.integerValue)} mutableCopy];
    if (branch.length) b[@"branch"] = branch;
    if (![self note:record payload:@{@"bundle": b}]) {
        if (error) *error = @"it did not run";
        return nil;
    }
    return path;
}

#pragma mark Restore

/// Starts a stopped process again with its recorded command. With PATH in the recorded env it runs through /bin/sh,
/// else through a login zsh, so PATH matches the person's terminal, as LocoHost's Restart does.
- (NSString *)restart:(NSDictionary *)r pid:(pid_t *)pid {
    NSString *cmd = r[@"command"];
    if (![cmd isKindOfClass:NSString.class] || !cmd.length) return @"the record has no restart command";
    NSDictionary *env = [r[@"env"] isKindOfClass:NSDictionary.class] ? r[@"env"] : nil;
    NSString *dir = MMExpertDir(@"core");
    NSString *log = [dir stringByAppendingPathComponent:@"restart.log"];
    if (![NSFileManager.defaultManager fileExistsAtPath:log]) [NSData.data writeToFile:log atomically:YES];
    NSFileHandle *out = [NSFileHandle fileHandleForWritingAtPath:log];
    [out seekToEndOfFile];
    [out writeData:[[NSString stringWithFormat:@"\n%@ $ %@\n", NSDate.date, cmd] dataUsingEncoding:NSUTF8StringEncoding]];
    NSTask *t = [NSTask new];
    BOOL login = !env[@"PATH"];
    t.executableURL = [NSURL fileURLWithPath:login ? @"/bin/zsh" : @"/bin/sh"];
    t.arguments = login ? @[@"-lc", cmd] : @[@"-c", cmd];
    NSString *cwd = r[@"cwd"];
    if ([cwd isKindOfClass:NSString.class] && cwd.length) t.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
    if (env) {
        NSMutableDictionary *e = [NSProcessInfo.processInfo.environment mutableCopy];
        [e addEntriesFromDictionary:env];
        t.environment = e;
    }
    t.standardInput = NSFileHandle.fileHandleWithNullDevice; t.standardOutput = out; t.standardError = out;
    NSError *err = nil;
    if (![t launchAndReturnError:&err]) return [@"the restart command would not start: " stringByAppendingString:err.localizedDescription];
    if (pid) *pid = t.processIdentifier;
    return nil;
}

BOOL MMPathLiesInTrash(NSString *real, NSString *home, uid_t uid, NSString *testTrash) {
    NSString *holder = real.stringByDeletingLastPathComponent;
    if (!real.length || !holder.length) return NO;
    // A check has one Trash, its own.
    if (testTrash) return testTrash.length && [holder isEqualToString:testTrash];
    if (home.length > 1 && [holder isEqualToString:[home stringByAppendingPathComponent:@".Trash"]]) return YES;
    NSArray<NSString *> *names = [holder componentsSeparatedByString:@"/"];   // "", Volumes, <volume>, .Trashes, <uid>
    return names.count == 5 && [names[1] isEqualToString:@"Volumes"] && names[2].length && [names[3] isEqualToString:@".Trashes"] &&
           [names[4] isEqualToString:[NSString stringWithFormat:@"%u", (unsigned)uid]];
}

static NSString *OtherMoveEntry(NSString *place, NSString *to, BOOL unread) {
    return unread ? [NSString stringWithFormat:@"%@ holds a file at %@ that MinMacs cannot tell is the one it put there, since its volume's UUID cannot be read now, so it stays", place, to]
                  : [NSString stringWithFormat:@"%@ holds another file at %@, not the one MinMacs put there, so it stays", place, to];
}

/// Why the "trashed" entry x of record r may not be moved back, or nil. Something must wait at its "to", directly in a
/// Trash, MMPathLiesInTrash, and the entry must say which file it is, so a file the person trashed is never taken for
/// it. The record is a claim, and anyone who can read the Trash can give a file's true inode, issue #74: MinMacs's own
/// list of what r sent there must name the entry too, MMRemovalTrashListWhyNot.
static NSString *TrashedWhyNot(MMUndoRecord *r, NSDictionary *x) {
    NSString *to = MMRecordString(x, @"to");
    struct stat st;
    if (!to.length) return nil;
    if (lstat(to.fileSystemRepresentation, &st) != 0)
        return errno == ENOENT || errno == ENOTDIR ? nil : @"the folder in the Trash cannot be read";
    BOOL test = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length > 0;
    NSString *real = MMRemovalRealPath(to);
    if (!real || !MMPathLiesInTrash(real, MMRemovalRealPath(NSHomeDirectory()), getuid(), test ? (MMRemovalRealPath(MMTrashFolder() ?: @"") ?: @"") : nil))
        return @"it does not lie in the Trash";
    BOOL unread = NO;
    int same = MMFileIsEntryCheck(to, x, &unread);
    if (same < 0) return @"the record does not say which file it is, so MinMacs does not move it";
    if (same == 0) return OtherMoveEntry(@"the Trash", to, unread);
    return MMRemovalTrashListWhyNot(r.rid, x);
}

static NSString *MoveBackError(NSString *from, NSString *place, int code) {
    NSError *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
    return [NSString stringWithFormat:@"%@ could not leave %@: %@", from.lastPathComponent, place, error.localizedDescription];
}

/// Checks a move without creating its destination folder. A previous put-back may already have moved it.
static NSString *MoveBackWhyNot(NSDictionary *entry, NSString *place, BOOL *back) {
    if (back) *back = NO;
    NSString *from = MMRecordString(entry, @"from"), *to = MMRecordString(entry, @"to");
    if (![from hasPrefix:@"/"] || ![to hasPrefix:@"/"] || !HasPathBytes(from) || !HasPathBytes(to))
        return @"the record does not say where one item was";
    struct stat st;
    BOOL there = lstat(to.fileSystemRepresentation, &st) == 0;
    if (!there && errno != ENOENT && errno != ENOTDIR) return MoveBackError(from, place, errno);
    BOOL taken = lstat(from.fileSystemRepresentation, &st) == 0;
    if (!taken && errno != ENOENT && errno != ENOTDIR) return MoveBackError(from, place, errno);
    BOOL unread = NO;
    if (there && MMFileIsEntryCheck(to, entry, &unread) == 0)
        return OtherMoveEntry(place, to, unread);
    if (!there && taken && MMFileIsEntry(from, entry) == 1) { if (back) *back = YES; return nil; }
    if (!there) return taken ? [NSString stringWithFormat:@"%@ no longer holds %@, and something else sits at %@", place, from.lastPathComponent, from]
                             : [NSString stringWithFormat:@"%@ no longer holds %@", place, from.lastPathComponent];
    return taken ? [NSString stringWithFormat:@"something already exists at %@", from] : nil;
}

/// What restore and moveBackOnly would refuse to move back for r, in words, or nil: each "trashed" entry asked of
/// TrashedWhyNot and each "staged" one of MMRemovalStagedEntryWhyNot. An entry that is refused stays where it is.
- (NSString *)refusedOf:(MMUndoRecord *)r {
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    for (NSDictionary *x in MMRecordList(r.payload, @"trashed")) {
        NSString *why = TrashedWhyNot(r, x) ?: MoveBackWhyNot(x, @"the Trash", NULL);
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(x, @"to") ?: @"one item", why]];
    }
    for (NSDictionary *x in MMRecordList(r.payload, @"staged")) {
        NSString *why = MMRemovalStagedEntryWhyNot(r, x) ?: MoveBackWhyNot(x, @"MinMacs's staging folder", NULL);
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(x, @"to") ?: @"one item", why]];
    }
    NSDictionary *held = MMRecordDict(r.payload, @"held");
    if (held) {
        NSString *why = HeldWhyNot(r, held);
        NSArray *items = HeldMembers(held);
        if (!why && items.count != MMRecordList(held, @"members").count)
            why = @"the record names a member it does not say how to put back, so MinMacs moves none";
        for (NSDictionary *x in items) { if (why) break; why = MoveBackWhyNot(x, @"the Trash", NULL); }
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(held, @"to") ?: @"the folder", why]];
    }
    return problems.count ? [problems componentsJoinedByString:@"; "] : nil;
}

/// Asks no of each entry, and moves back only those it has nothing against. One it refuses stays where it is and is
/// reported with why, so a record never moves a file that MinMacs did not move away itself.
- (NSString *)moveBack:(NSArray<NSDictionary *> *)items from:(NSString *)place unless:(NSString *(^)(NSDictionary *entry))no {
    NSMutableArray<NSDictionary *> *may = [NSMutableArray new];
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    for (NSDictionary *x in items) {
        NSString *why = no(x);
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(x, @"to") ?: @"one item", why]];
        else [may addObject:x];
    }
    NSString *moved = may.count ? [self moveBack:may from:place] : nil;
    if (moved) [problems addObject:moved];
    return problems.count ? [problems componentsJoinedByString:@"; "] : nil;
}

/// Back from the Trash: only what lies in a Trash now, is the file the entry names, and MinMacs's own list says r sent
/// there. What is back at its old path is taken out of that list, so a record written again never takes the same file
/// out of the Trash a second time.
- (NSString *)untrash:(NSArray<NSDictionary *> *)items of:(MMUndoRecord *)r {
    NSString *problem = [self moveBack:items from:@"the Trash" unless:^NSString *(NSDictionary *x) { return TrashedWhyNot(r, x); }];
    for (NSDictionary *x in items) {
        NSString *from = MMRecordString(x, @"from"), *to = MMRecordString(x, @"to");
        struct stat st;
        if (from.length && to.length && lstat(to.fileSystemRepresentation, &st) != 0 && MMFileIsEntry(from, x) == 1) MMRemovalTrashListDrop(r.rid, from, to);
    }
    return problem;
}

/// Back from MinMacs's staging folder: only what lies in the staging folder MinMacs made for r's Wrap Up, its marker
/// inside, MMRemovalStagedEntryWhyNot. It is the check the delete of a staged item passes too, MMRemovalApply.m.
- (NSString *)unstage:(NSArray<NSDictionary *> *)items of:(MMUndoRecord *)r {
    return [self moveBack:items from:@"MinMacs's staging folder" unless:^NSString *(NSDictionary *x) { return MMRemovalStagedEntryWhyNot(r, x); }];
}

/// Moves each {from, to, ino, vol} back from to, its place in the Trash or in MinMacs's staging folder, to from, its
/// exact old path. Each item on its own, so one that cannot go back does not hold the others, and a second call
/// moves the rest. The entry names the very file that was moved away, MMFileIsEntry, and only that file goes back:
///   it waits at to, and from is free ............ moved
///   another file sits at to ...................... left there, reported: it is not MinMacs's to move
///   it is gone from to, and from holds it ........ already back, counts as done
///   it is gone from to, and from holds another ... reported as gone, never called put back
///   something sits at from ....................... left where it waits, never written over, reported
///   it is at neither place ....................... reported
/// An entry that does not say which file, as one written before that was kept, is moved when something waits at to
/// and from is free, and is never taken to be back. "Is it there" is always lstat, never a check that follows links:
/// a relative symlink points nowhere while it waits, and is still there. items come from MMRecordList.
/// Returns nil when every item is back, else what is not, in words.
- (NSString *)moveBack:(NSArray<NSDictionary *> *)items from:(NSString *)place {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    for (NSDictionary *i in items.reverseObjectEnumerator) {
        NSString *from = MMRecordString(i, @"from"), *to = MMRecordString(i, @"to");
        BOOL back = NO;
        NSString *why = MoveBackWhyNot(i, place, &back);
        if (why) { [problems addObject:why]; continue; }
        if (back) continue;
        NSError *e = nil;
        if (![fm createDirectoryAtPath:from.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&e])
            [problems addObject:[NSString stringWithFormat:@"%@ could not leave %@: %@", from.lastPathComponent, place, e.localizedDescription]];
        else if (renamex_np(to.fileSystemRepresentation, from.fileSystemRepresentation, RENAME_EXCL) != 0)
            [problems addObject:MoveBackError(from, place, errno)];
    }
    return problems.count ? [problems componentsJoinedByString:@"; "] : nil;
}

static BOOL SameDirectory(int a, int b) {
    struct stat held, current;
    return fstat(a, &held) == 0 && fstat(b, &current) == 0 && held.st_dev == current.st_dev && held.st_ino == current.st_ino;
}

static BOOL DirectoryMatchesPath(int dir, NSString *path) {
    int named = OpenRecoveryRoot(path, NO);
    if (named < 0) return NO;
    BOOL same = SameDirectory(dir, named);
    close(named);
    return same;
}

static NSString *ReadWorktreeFile(int dir, const char *name) {
    struct stat named, held;
    if (fstatat(dir, name, &named, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISREG(named.st_mode)) return nil;
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    char buf[PATH_MAX + 16];
    BOOL same = fstat(fd, &held) == 0 && named.st_dev == held.st_dev && named.st_ino == held.st_ino && S_ISREG(held.st_mode);
    ssize_t n = same ? read(fd, buf, sizeof buf) : -1;
    close(fd);
    if (n <= 0 || n == (ssize_t)sizeof buf || memchr(buf, 0, (size_t)n)) return nil;
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) n--;
    return [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
}

/// Follow the held checkout's forward link only as far as a direct registration in this repository.
static int WorktreeRegistration(int checkout, int common) {
    NSString *file = ReadWorktreeFile(checkout, ".git"), *prefix = @"gitdir: ";
    if (![file hasPrefix:prefix]) return -1;
    NSString *path = [file substringFromIndex:prefix.length], *name = path.lastPathComponent;
    if (!HasPathBytes(path) || !RelativePath(name)) return -1;
    int worktrees = openat(common, "worktrees", kRecoveryDirFlags);
    if (worktrees < 0) return -1;
    int reg = openat(worktrees, name.fileSystemRepresentation, kRecoveryDirFlags);
    close(worktrees);
    if (reg < 0) return -1;
    int pointed = openat(checkout, path.fileSystemRepresentation, kRecoveryDirFlags);
    BOOL same = pointed >= 0 && SameDirectory(reg, pointed);
    if (pointed >= 0) close(pointed);
    if (same) return reg;
    close(reg);
    return -1;
}

static BOOL BacklinkMatches(int reg, int checkout, NSString *backlink) {
    if (!HasPathBytes(backlink) || ![backlink.lastPathComponent isEqualToString:@".git"]) return NO;
    NSString *path = backlink.stringByDeletingLastPathComponent;
    if ([backlink hasPrefix:@"/"]) return DirectoryMatchesPath(checkout, path);
    int named = openat(reg, path.fileSystemRepresentation, kRecoveryDirFlags);
    if (named < 0) return NO;
    BOOL same = SameDirectory(checkout, named);
    close(named);
    return same;
}

static BOOL ReplaceBacklink(int reg, int checkout, NSString *path) {
    if (!DirectoryMatchesPath(checkout, path)) return NO;
    NSString *backlink = [path stringByAppendingPathComponent:@".git"];
    NSData *line = [[backlink stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSString *tempName = [@"gitdir.minmacs-write-" stringByAppendingString:NSUUID.UUID.UUIDString];
    const char *tmp = tempName.fileSystemRepresentation;
    int fd = openat(reg, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
    if (fd < 0) return NO;
    BOOL wrote = write(fd, line.bytes, line.length) == (ssize_t)line.length;
    BOOL closed = close(fd) == 0;
    if (wrote && closed && DirectoryMatchesPath(checkout, path) && renameat(reg, tmp, reg, "gitdir") == 0) return YES;
    (void)unlinkat(reg, tmp, 0);
    return NO;
}

/// Git may write a cached absolute path after an ancestor moves. Change only the registration Git locked for this Undo.
static BOOL ReconcileWorktree(int parent, int common, NSString *path, NSString *head, NSString *lock, BOOL added) {
    int checkout = openat(parent, path.lastPathComponent.fileSystemRepresentation, kRecoveryDirFlags);
    if (checkout < 0) return NO;
    int reg = WorktreeRegistration(checkout, common);
    BOOL ok = NO;
    if (reg >= 0) {
        BOOL ours = [ReadWorktreeFile(reg, "locked") isEqualToString:lock];
        NSString *current = nil;
        BOOL correctCommit = added || (RunGit(@[@"rev-parse", @"HEAD"], checkout, &current) == 0 && [current isEqualToString:head]);
        BOOL atPath = DirectoryMatchesPath(checkout, path);
        BOOL matches = BacklinkMatches(reg, checkout, ReadWorktreeFile(reg, "gitdir"));
        if (!matches && ours) {
            char actual[PATH_MAX];
            BOOL repaired = fcntl(checkout, F_GETPATH, actual) == 0 && ReplaceBacklink(reg, checkout, @(actual));
            atPath = repaired && DirectoryMatchesPath(checkout, path);
            matches = repaired && BacklinkMatches(reg, checkout, ReadWorktreeFile(reg, "gitdir"));
            // If the held checkout has no verifiable name, park the backlink so Git cannot act on its stale path.
            // The registration remains locked against pruning and the forward link still identifies it on retry.
            if (!matches) {
                NSString *saved = [@"gitdir.minmacs-" stringByAppendingString:NSUUID.UUID.UUIDString];
                (void)renameatx_np(reg, "gitdir", reg, saved.fileSystemRepresentation, RENAME_EXCL);
            }
        }
        ok = matches && atPath && correctCommit && (!added || ours);
        if (ok && ours) ok = unlinkat(reg, "locked", 0) == 0;
        close(reg);
    }
    close(checkout);
    return ok;
}

static NSString *RestoreWorktree(NSDictionary *b, NSString *repo, NSString *head, NSString *path, int parent, int common, NSString *lock) {
    NSString *parentPath = path.stringByDeletingLastPathComponent, *name = path.lastPathComponent;
    if (!DirectoryMatchesPath(parent, parentPath)) return @"it did not run";
    NSString *branch = MMRecordString(b, @"branch"), *bundle = MMRecordString(b, @"path");
    struct stat st;
    if (fstatat(parent, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0) {
        // A retry after the worktree was recreated can finish copying its saved files.
        if (S_ISDIR(st.st_mode) && ReconcileWorktree(parent, common, path, head, lock, NO)) return nil;
        return @"something already exists at that path";
    }
    if (errno != ENOENT) return @"it did not run";
    NSString *out = nil;
    // The bundle is needed only when the repo lost the commit. A worktree whose commits are all on a remote has none.
    if (Git(repo, @[@"cat-file", @"-e", [head stringByAppendingString:@"^{commit}"]], nil) != 0) {
        if (!bundle.length || ![NSFileManager.defaultManager fileExistsAtPath:bundle])
            return bundle.length ? @"the bundle is missing" : @"the commit is gone from the repo, and no bundle was taken";
        if (!DirectoryMatchesPath(parent, parentPath)) return @"it did not run";
        if (Git(repo, @[@"fetch", @"--no-tags", bundle, @"HEAD"], &out) != 0)
            return [@"the commits could not be read back from the bundle: " stringByAppendingString:Tail(out, 300)];
    }
    NSString *gitDir = nil;
    if (Git(repo, @[@"rev-parse", @"--absolute-git-dir"], &gitDir) != 0 || ![gitDir hasPrefix:@"/"])
        return @"not a git worktree";
    // An explicit Git directory keeps Git from discovering a repo through the checkout parent's ancestors.
    // The child starts in the held directory, so the checkout name never needs those ancestors.
    // Absolute forward links keep locating the registration when the checkout parent moves across directories.
    NSString *leaf = [@"./" stringByAppendingString:name];
    NSArray *add = @[[@"--git-dir=" stringByAppendingString:gitDir], @"--work-tree=.", @"-c", @"worktree.useRelativePaths=false",
                     @"worktree", @"add", @"--lock", @"--reason", lock];
    NSArray *args;
    if (branch.length) {
        NSString *tip = nil;
        NSString *ref = [@"refs/heads/" stringByAppendingString:branch];
        if (Git(repo, @[@"rev-parse", @"--verify", @"--quiet", ref], &tip) != 0)
            args = @[@"-b", branch, @"--", leaf, head];
        else if ([tip isEqualToString:head]) args = @[@"--", leaf, branch];
    }
    if (!args) args = @[@"--detach", @"--", leaf, head];
    if (!DirectoryMatchesPath(parent, parentPath)) return @"it did not run";
    if (fstatat(parent, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0) return @"something already exists at that path";
    if (errno != ENOENT) return @"it did not run";
    int status = RunGit([add arrayByAddingObjectsFromArray:args], parent, &out);
    BOOL registered = ReconcileWorktree(parent, common, path, head, lock, YES);
    if (status != 0) return [@"git worktree add failed: " stringByAppendingString:Tail(out, 300)];
    return registered ? nil : @"it did not run";
}

/// Recreates a worktree at its commit, as WFRestore does. The commit comes from the bundle when the repo lost it.
- (NSString *)unbundle:(NSDictionary *)b rid:(NSString *)rid {
    NSString *repo = MMRecordString(b, @"repo"), *path = MMRecordString(b, @"worktree"), *head = MMRecordString(b, @"head");
    NSString *parentPath = path.stringByDeletingLastPathComponent, *name = path.lastPathComponent;
    if (![repo hasPrefix:@"/"] || ![path hasPrefix:@"/"] || !HasPathBytes(repo) || !HasPathBytes(path)
        || !head.length || [head hasPrefix:@"-"] || !RelativePath(name)) return @"the record does not say which worktree it was";
    int parent = OpenRecoveryRoot(parentPath, YES);
    if (parent < 0) return @"it did not run";
    int common = -1;
    @try {
        NSString *commonPath = nil;
        if (Git(repo, @[@"rev-parse", @"--path-format=absolute", @"--git-common-dir"], &commonPath) != 0)
            return @"not a git worktree";
        commonPath = MMRemovalRealPath([commonPath stringByAppendingString:@"/."]);
        common = OpenRecoveryRoot(commonPath, NO);
        if (common < 0) return @"it did not run";
        return RestoreWorktree(b, repo, head, path, parent, common, [@"minmacs-" stringByAppendingString:rid]);
    } @finally {
        if (common >= 0) close(common);
        close(parent);
    }
}

/// Each component is opened relative to the held directory. The final name is handled separately.
static int RecoveryParent(int root, NSArray<NSString *> *names, BOOL create) {
    int dir = fcntl(root, F_DUPFD_CLOEXEC, 0);
    for (NSUInteger i = 0; dir >= 0 && i + 1 < names.count; i++) {
        int next = OpenRecoveryChild(dir, names[i].fileSystemRepresentation, kRecoveryDirFlags, create);
        close(dir);
        dir = next;
    }
    return dir;
}

static BOOL ReadMatchingRecoveryLink(int dir, const char *name, char *target, NSString *encoded) {
    if (!encoded.length) return NO;
    NSData *expected = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    return expected && [RecoveryLinkTarget(dir, name, target) isEqualToData:expected];
}

/// Look up each recorded descendant, including ones absent from the directory walk.
static BOOL RecoveryDescendantLinksMatch(int dir, const char *name, NSString *rel, NSDictionary *links) {
    if (!links.count) return YES;
    NSString *prefix = [rel stringByAppendingString:@"/"];
    int root = -1;
    BOOL ok = YES;
    for (NSString *path in links) {
        if ([path rangeOfString:prefix options:NSAnchoredSearch | NSLiteralSearch].location == NSNotFound) continue;
        NSString *child = [path substringFromIndex:prefix.length];
        if (!RelativePath(child)) { ok = NO; break; }
        if (root < 0) root = openat(dir, name, kRecoveryDirFlags);
        if (root < 0) { ok = NO; break; }
        NSArray<NSString *> *names = [child componentsSeparatedByString:@"/"];
        int parent = RecoveryParent(root, names, NO);
        if (parent < 0) { ok = NO; break; }
        char target[PATH_MAX + 1];
        ok = ReadMatchingRecoveryLink(parent, names.lastObject.fileSystemRepresentation, target, MMRecordString(links, path));
        close(parent);
        if (!ok) break;
    }
    if (root >= 0) close(root);
    return ok;
}

static DIR *RecoveryEntries(int dir) {
    int fd = openat(dir, ".", kRecoveryDirFlags);
    if (fd < 0) return NULL;
    DIR *entries = fdopendir(fd);
    if (!entries) close(fd);
    return entries;
}

static BOOL DotEntry(const char *name) { return strcmp(name, ".") == 0 || strcmp(name, "..") == 0; }

/// Copies into a private temporary folder without following links. New records verify the recorded target at every depth.
static BOOL CopyRecovered(int from, int to, const char *name, NSString *rel, NSDictionary *links) {
    struct stat st;
    if (fstatat(from, name, &st, AT_SYMLINK_NOFOLLOW) != 0) return NO;
    NSString *expected = MMRecordString(links, rel);
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX + 1];
        BOOL read = links ? ReadMatchingRecoveryLink(from, name, target, expected) : RecoveryLinkTarget(from, name, target) != nil;
        return read && symlinkat(target, to, name) == 0;
    }
    if (expected) return NO;
    if (S_ISREG(st.st_mode)) {
        int in = openat(from, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (in < 0) return NO;
        int out = fstat(in, &st) == 0 && S_ISREG(st.st_mode)
                  ? openat(to, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600) : -1;
        BOOL ok = out >= 0 && fcopyfile(in, out, NULL, COPYFILE_ALL) == 0;
        if (out >= 0) close(out);
        close(in);
        return ok;
    }
    if (!S_ISDIR(st.st_mode)) return NO;
    int in = openat(from, name, kRecoveryDirFlags);
    if (in < 0) return NO;
    int out = mkdirat(to, name, 0700) == 0 ? openat(to, name, kRecoveryDirFlags) : -1;
    DIR *entries = out >= 0 ? RecoveryEntries(in) : NULL;
    BOOL ok = entries != NULL;
    while (ok) {
        errno = 0;
        struct dirent *entry = readdir(entries);
        if (!entry) { ok = errno == 0; break; }
        if (!DotEntry(entry->d_name)) @autoreleasepool {
            NSString *part = [NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->d_name length:entry->d_namlen];
            NSString *child = part ? [rel stringByAppendingPathComponent:part] : nil;
            ok = CopyRecovered(in, out, entry->d_name, child, links);
        }
    }
    if (ok) ok = fcopyfile(in, out, NULL, COPYFILE_METADATA) == 0;
    if (entries) closedir(entries);
    if (out >= 0) close(out);
    close(in);
    return ok;
}

/// Discards only MinMacs's temporary copies. A failed copy never leaves a partial file at its final name.
static void ClearRecoveryCopy(int dir) {
    (void)fchmod(dir, 0700);
    DIR *entries = RecoveryEntries(dir);
    if (!entries) return;
    struct dirent *entry;
    while ((entry = readdir(entries))) {
        const char *name = entry->d_name;
        if (DotEntry(name)) continue;
        int child = openat(dir, name, kRecoveryDirFlags);
        if (child >= 0) { ClearRecoveryCopy(child); close(child); }
        (void)unlinkat(dir, name, child >= 0 ? AT_REMOVEDIR : 0);
    }
    closedir(entries);
}

static BOOL RestoreRecovered(int from, int to, const char *name, NSString *rel, NSDictionary *links) {
    struct stat st;
    if (fstatat(to, name, &st, AT_SYMLINK_NOFOLLOW) == 0) {
        NSString *expected = MMRecordString(links, rel);
        char target[PATH_MAX + 1];
        // Never write over an existing name. A saved link can already be back after a partial restore.
        if (links) {
            if ((expected || S_ISLNK(st.st_mode)) && !ReadMatchingRecoveryLink(to, name, target, expected)) return NO;
        } else if (S_ISLNK(st.st_mode)) {
            char savedTarget[PATH_MAX + 1];
            if (![RecoveryLinkTarget(from, name, savedTarget) isEqualToData:RecoveryLinkTarget(to, name, target)]) return NO;
        }
        return RecoveryDescendantLinksMatch(to, name, rel, links);
    }
    if (errno != ENOENT) return NO;
    char tmp[] = ".minmacs-copy.XXXXXXXX";
    if (!mkdtempat_np(to, tmp)) return NO;
    int work = openat(to, tmp, kRecoveryDirFlags);
    if (work < 0) return NO;
    BOOL ok = CopyRecovered(from, work, name, rel, links) && RecoveryDescendantLinksMatch(work, name, rel, links)
              && renameatx_np(work, name, to, name, RENAME_EXCL) == 0;
    if (!ok) ClearRecoveryCopy(work);
    struct stat held, named;
    if (fstat(work, &held) == 0 && fstatat(to, tmp, &named, AT_SYMLINK_NOFOLLOW) == 0
        && held.st_dev == named.st_dev && held.st_ino == named.st_ino) (void)unlinkat(to, tmp, AT_REMOVEDIR);
    close(work);
    return ok;
}

- (NSString *)unrecover:(NSDictionary *)r {
    NSString *dir = MMRecordString(r, @"dir"), *root = MMRecordString(r, @"root");
    if (![dir hasPrefix:@"/"] || ![root hasPrefix:@"/"] || !HasPathBytes(dir) || !HasPathBytes(root))
        return @"the record does not say where its saved files are";
    int backup = OpenRecoveryRoot(dir, NO), checkout = OpenRecoveryRoot(root, NO);
    // Older Core and imported WorkForest records have no links field. Present metadata never gets that fallback.
    NSDictionary *links = MMRecordDict(r, @"links");
    BOOL damagedLinks = r[@"links"] && !links;
    NSMutableArray *missed = [NSMutableArray new];
    for (NSString *rel in MMRecordStrings(r, @"saved")) {
        if (damagedLinks || backup < 0 || checkout < 0 || !RelativePath(rel)) { [missed addObject:rel]; continue; }
        NSArray<NSString *> *names = [rel componentsSeparatedByString:@"/"];
        int from = RecoveryParent(backup, names, NO);
        if (from < 0) { [missed addObject:rel]; continue; }
        int to = RecoveryParent(checkout, names, YES);
        if (to < 0 || !RestoreRecovered(from, to, names.lastObject.fileSystemRepresentation, rel, links)) [missed addObject:rel];
        if (to >= 0) close(to);
        close(from);
    }
    if (backup >= 0) close(backup);
    if (checkout >= 0) close(checkout);
    return missed.count ? [@"these files could not be put back: " stringByAppendingString:[missed componentsJoinedByString:@", "]] : nil;
}

/// Opens the app again from its path in "url", or from its "bundleID" when the record has no path,
/// as the rows imported from MinMacs 1.2 do.
- (NSString *)relaunch:(NSDictionary *)r {
    NSString *path = [r[@"url"] isKindOfClass:NSString.class] ? r[@"url"] : nil;
    if (!path && [r[@"bundleID"] isKindOfClass:NSString.class])
        path = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:r[@"bundleID"]].path;
    if (!path.length) return @"the record does not say where the app lives";
    NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
    cfg.activates = NO;
    __block NSString *problem = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:path] configuration:cfg
                                    completionHandler:^(NSRunningApplication *app, NSError *e) {
        if (e) problem = [@"the app would not open: " stringByAppendingString:e.localizedDescription];
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)) != 0) return @"the app took too long to open";
    return problem;
}

/// The parts of a Wrap Up record, newest first: by the "part" index each was run with, else as the log returns them.
- (NSArray<MMUndoRecord *> *)partsOf:(NSString *)rid {
    NSMutableArray *parts = [NSMutableArray new];
    // Only the latest bodies that hold rid as a JSON string are read, by SQLite, and then checked exactly. Every
    // record of every expert was parsed here before, twice for each action through -record:, and one Careful run
    // of 32 actions over a log of 376 records peaked at 659 MB in the field, 2026-11-25.
    NSData *quoted = rid.length ? [NSJSONSerialization dataWithJSONObject:@[rid] options:0 error:nil] : nil;
    NSString *needle = quoted.length > 2 ? [[NSString alloc] initWithData:[quoted subdataWithRange:NSMakeRange(1, quoted.length - 2)]
                                                                 encoding:NSUTF8StringEncoding] : nil;
    for (MMLogEntry *e in needle ? [MMLog.shared latest:kTable holding:needle] : @[]) @autoreleasepool {
        NSDictionary *b = e.body;
        MMUndoRecord *part = [MMRecordString(b, @"parentRid") isEqualToString:rid] ? [MMUndoRecord fromBody:b] : nil;
        if (part) [parts addObject:part];
    }
    NSMutableArray *indexed = [NSMutableArray new];
    for (NSUInteger i = 0; i < parts.count; i++) [indexed addObject:@[parts[i], @(i)]];
    [indexed sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        id x = [a[0] payload][@"part"], y = [b[0] payload][@"part"];
        if ([x isKindOfClass:NSNumber.class] && [y isKindOfClass:NSNumber.class] && ![x isEqual:y]) return [y compare:x];
        return [a[1] compare:b[1]];
    }];
    // A part that asks to come back last, such as tabs that need their servers, goes after the others.
    NSMutableArray *out = [NSMutableArray new], *last = [NSMutableArray new];
    for (NSArray *x in indexed) [(MMRecordFlag([x[0] payload], @"restoreLast") || MMRecordNumber([x[0] payload], @"restoreLast").boolValue ? last : out) addObject:x[0]];
    [out addObjectsFromArray:last];
    return out;
}

/// The rids a restore runs on now. The notification's Undo and the menu's Undo can ask at once,
/// and a second restore of the same record would run its restart command twice.
static NSMutableSet<NSString *> *Restoring(void) {
    static NSMutableSet *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSMutableSet new]; });
    return s;
}

- (NSString *)restore:(NSString *)rid {
    if (!rid.length) return @"no undo record with that id";
    @synchronized (Restoring()) {
        if ([Restoring() containsObject:rid]) return @"a restore of it is already running";
        [Restoring() addObject:rid];
    }
    NSString *problem = nil;
    // Whatever a record makes this raise, the rid is let go, so a later restore is not refused for ever.
    @try { problem = [self restoreOnce:rid]; }
    @finally { @synchronized (Restoring()) { [Restoring() removeObject:rid]; } }
    return problem;
}

- (NSString *)moveBackOnly:(NSString *)rid {
    if (!rid.length) return @"no undo record with that id";
    @synchronized (Restoring()) {
        if ([Restoring() containsObject:rid]) return @"a restore of it is already running";
        [Restoring() addObject:rid];
    }
    NSString *problem = nil;
    @try { problem = [self moveBackOnce:rid]; }
    @finally { @synchronized (Restoring()) { [Restoring() removeObject:rid]; } }
    return problem;
}

- (NSString *)moveBackOnce:(NSString *)rid {
    MMUndoRecord *r = [self record:rid];
    if (!r) return @"no undo record with that id";
    if (r.state == MMUndoRestored) return @"it was already restored";
    if (r.state == MMUndoPending) return @"the action has not finished";
    // Only the body and the two lists are read here, so another damaged field does not hold these items.
    if (r.moveDamage) return [@"its record is damaged, so MinMacs does not act on it: " stringByAppendingString:r.moveDamage];
    NSArray<NSDictionary *> *trashed = MMRecordList(r.payload, @"trashed"), *staged = MMRecordList(r.payload, @"staged");
    NSDictionary *held = MMRecordDict(r.payload, @"held");
    if (!trashed.count && !staged.count && !held) return @"the record holds nothing to move back";
    NSString *a = trashed.count ? [self untrash:trashed of:r] : nil;
    NSString *b = staged.count ? [self unstage:staged of:r] : nil;
    NSString *c = held ? [self unhold:held of:r] : nil;
    NSArray *ps = [@[a ?: @"", b ?: @"", c ?: @""] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (ps.count) return [ps componentsJoinedByString:@"; "];
    @synchronized (self) {
        // The payload is written back as it was read, damaged field and all, so the damage is still named.
        NSMutableDictionary *np = [r.payload mutableCopy];
        np[@"restored"] = @{@"restoredAt": @(NSDate.date.timeIntervalSince1970), @"movedBackOnly": @YES};
        r.payload = np;
        r.state = MMUndoRestored;
        [self write:r];
    }
    [MMGains.shared takeBack:rid];
    return nil;
}

- (NSString *)restoreOnce:(NSString *)rid {
    MMUndoRecord *r = [self record:rid];
    if (!r) return @"no undo record with that id";
    if (r.state == MMUndoRestored) return @"it was already restored";
    if (r.state == MMUndoPending) return @"the action has not finished";
    if ([r.kind isEqualToString:@"tool"]) return @"a tool's own cleanup cannot be undone; its dry-run output is in the record";
    // A record that cannot be read is never acted on.
    if (r.damage) return [@"its record is damaged, so MinMacs does not act on it: " stringByAppendingString:r.damage];
    // The person wants a Wrap Up back, even when this Undo cannot finish: from now on its leftovers are only put back
    // or listed, never deleted, MMRemovalDeletesBegan.
    if (([r.kind isEqualToString:@"wrapup"] || r.parentRid.length) && !MMRecordFlag(r.payload, @"undoAsked")
        && ![self note:r payload:@{@"undoAsked": @YES}]) return @"it did not run";
    if (!r.canRestore && r.state == MMUndoDone && r.deletedNow) {
        NSString *bundle = MMRecordString(MMRecordDict(r.payload, @"bundle"), @"path");
        return bundle.length ? [NSString stringWithFormat:@"it was deleted and cannot be brought back. Its commits on no remote are in the git bundle %@", bundle]
                             : @"it was deleted and cannot be brought back";
    }
    if (!r.canRestore && r.state == MMUndoFailed) {
        // A delete that stopped partway did change things, and the record lists what went.
        NSMutableArray *paths = [NSMutableArray new];
        for (NSDictionary *d in MMRecordList(r.payload, @"deleted")) [paths addObject:MMRecordString(d, @"path") ?: @"?"];
        return paths.count ? [NSString stringWithFormat:@"the action failed partway. What it had deleted by then cannot be brought back: %@",
                       [paths componentsJoinedByString:@", "]]
                    : @"the action failed and changed nothing, so there is nothing to restore";
    }
    if (!r.canRestore) return @"the record holds nothing to restore";
    // Every entry is asked before anything is done. One that would be refused stops this Undo here: no command is
    // run, no app opened, no part restored and no file moved for a record with an entry MinMacs does not believe.
    NSString *refused = [self refusedOf:r];
    if (refused) return refused;
    NSMutableArray *problems = [NSMutableArray new];
    // A Wrap Up comes back in reverse order, and a part that cannot come back stops the rest, since each earlier part
    // may need it, as a server needs its worktree. Parts already restored are skipped, so a second restore goes on.
    NSArray<MMUndoRecord *> *parts = [self partsOf:rid];
    for (MMUndoRecord *part in parts) {
        if (part.state == MMUndoRestored || !part.canRestore) continue;
        NSString *p = part.damage ?: [self refusedOf:part];
        if (p) return [NSString stringWithFormat:@"%@: %@", part.subject ?: part.rid, p];
    }
    for (NSUInteger i = 0; i < parts.count; i++) {
        MMUndoRecord *part = parts[i];
        if (part.state == MMUndoRestored || !part.canRestore) continue;
        NSString *p = [self restore:part.rid];
        if (!p) continue;
        NSUInteger left = 0;
        for (NSUInteger j = i + 1; j < parts.count; j++) if (parts[j].state != MMUndoRestored && parts[j].canRestore) left++;
        [problems addObject:[NSString stringWithFormat:@"%@: %@%@", part.subject ?: part.rid, p,
                             left ? [NSString stringWithFormat:@". Restore stopped there, and %lu earlier part%@ did not come back", (unsigned long)left, left == 1 ? @"" : @"s"] : @""]];
        break;
    }
    if (problems.count) return [problems componentsJoinedByString:@"; "];
    NSDictionary *p = r.payload;
    NSMutableDictionary *done = [NSMutableDictionary new];
    NSString *problem = nil;
    BOOL failed = r.state == MMUndoFailed;   // only what it moved aside comes back, never a restart or a relaunch
    NSArray<NSDictionary *> *trashed = MMRecordList(p, @"trashed"), *staged = MMRecordList(p, @"staged");
    NSDictionary *held = MMRecordDict(p, @"held");
    if (!problem && (trashed.count || staged.count || held)) {
        // All are tried, so what waits in one place does not hold what waits in another.
        NSString *a = trashed.count ? [self untrash:trashed of:r] : nil;
        // What a Wrap Up part staged for a delete that never came: back from MinMacs's staging folder, MMRemoval.h.
        NSString *b = staged.count ? [self unstage:staged of:r] : nil;
        // A family's members, from the one folder they went to in the Trash.
        NSString *c = held ? [self unhold:held of:r] : nil;
        NSArray *ps = [@[a ?: @"", b ?: @"", c ?: @""] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        problem = ps.count ? [ps componentsJoinedByString:@"; "] : nil;
    }
    if (!problem && MMRecordDict(p, @"bundle")) problem = [self unbundle:MMRecordDict(p, @"bundle") rid:rid];
    // A removed worktree with no bundle: its commit is still in the repo, so it is recreated from there.
    // A failed removal left the worktree in place, so it is not recreated.
    else if (!problem && !failed && MMRecordDict(p, @"worktree")) problem = [self unbundle:MMRecordDict(p, @"worktree") rid:rid];
    if (!problem && MMRecordDict(p, @"recovery")) problem = [self unrecover:MMRecordDict(p, @"recovery")];
    if (!problem && MMRecordDict(p, @"restart") && !failed) {
        pid_t pid = 0;
        problem = [self restart:MMRecordDict(p, @"restart") pid:&pid];
        if (pid) done[@"restartedPid"] = @(pid);
    }
    if (!problem && MMRecordDict(p, @"relaunch") && !failed) problem = [self relaunch:MMRecordDict(p, @"relaunch")];
    // What an expert registered with MMUndoRestoreKey, such as MinMacs's reopen of closed tabs. Never for a failed record.
    for (NSString *k in [RestorerKeys() sortedArrayUsingSelector:@selector(compare:)]) {
        if (problem || failed || !p[k]) continue;
        NSString *(^restore)(id) = RestorerFor(k);
        problem = restore ? restore(p[k]) : [NSString stringWithFormat:@"nothing here can restore %@", k];
    }
    if (problem) [problems addObject:problem];
    if (problems.count) return [problems componentsJoinedByString:@"; "];
    done[@"restoredAt"] = @(NSDate.date.timeIntervalSince1970);
    @synchronized (self) {
        NSMutableDictionary *np = [r.payload mutableCopy];
        np[@"restored"] = done;
        r.payload = np;
        r.state = MMUndoRestored;
        [self write:r];
    }
    // An undone action takes its gain back, MMGains.h.
    [MMGains.shared takeBack:rid];
    return nil;
}

- (NSArray<MMUndoRecord *> *)recent:(NSString *)expert limit:(NSUInteger)limit {
    // Issue #52. An expert's records come from its own rows, and the parents from the few bodies that name one, so an
    // expert with no records reads none. Parsing every record of every expert took 35 to 45 ms a build in the field,
    // with 373 records, 365 of them Noo-Noo's, when WorkForest's prepareFor: asked for its six.
    // With a bound, the newest rows of that many records are read. Should some not make a record, the whole list is
    // read, so a bound never gives fewer records than before.
    NSArray *all = LogLatest(expert, limit);
    BOOL whole = !limit;
    NSSet<NSString *> *parents = LogParents();
    while (YES) {
        NSMutableArray *out = [NSMutableArray new];
        for (NSDictionary *b in all) {
            if (expert && ![MMRecordString(b, @"expert") isEqualToString:expert]) continue;
            MMUndoRecord *r = [MMUndoRecord fromBody:b];
            if (!r) continue;
            r.hasParts = [parents containsObject:r.rid];
            [out addObject:r];
            if (limit && out.count >= limit) break;
        }
        if (whole || out.count >= limit || all.count < limit) return out;
        all = LogLatest(expert, 0);
        whole = YES;
    }
}

- (MMUndoRecord *)record:(NSString *)rid {
    MMUndoRecord *r = [MMUndoRecord fromBody:LogLatestOf(rid)];
    if (r) r.hasParts = [self partsOf:rid].count > 0;
    return r;
}
@end

#pragma mark - Tool commands

@interface MMToolCommand ()
@property (readwrite, copy) NSString *tool, *path;
@property (readwrite) NSArray<NSString *> *args, *dryRunArgs;
@property (readwrite) NSDictionary<NSString *, NSString *> *env;
@property (readwrite) NSTimeInterval timeout;
@end

@implementation MMToolCommand
+ (instancetype)tool:(NSString *)tool path:(NSString *)path args:(NSArray<NSString *> *)args
          dryRunArgs:(NSArray<NSString *> *)dryRunArgs env:(NSDictionary<NSString *, NSString *> *)env {
    MMToolCommand *c = [MMToolCommand new];
    c.tool = tool; c.path = path; c.args = args ?: @[]; c.dryRunArgs = dryRunArgs; c.env = env; c.timeout = 600;
    return c;
}

- (NSString *)commandLine:(NSArray<NSString *> *)args { return Quoted([@[self.path ?: @""] arrayByAddingObjectsFromArray:args]); }

- (NSString *)dryRun:(NSString **)error {
    if (error) *error = nil;
    if (!self.dryRunArgs) return nil;
    NSString *out = nil;
    int st = RunTool(self.path, self.dryRunArgs, nil, self.env, self.timeout, &out);
    if (st != 0) {
        if (error) *error = [NSString stringWithFormat:@"the dry run %@: %@", st < 0 ? @"did not finish" : [NSString stringWithFormat:@"exited %d", st], Tail(out, 500)];
        return nil;
    }
    return out;
}

- (BOOL)runWithRecord:(MMUndoRecord *)record output:(NSString **)output error:(NSString **)error {
    NSString *e = nil;
    NSString *dry = [self dryRun:&e];
    NSString *line = [self commandLine:self.args];
    if (e) {
        [MMUndo.shared note:record payload:@{@"tool": self.tool ?: @"", @"command": line, @"dryRunError": e}];
        if (error) *error = e;
        return NO;
    }
    [MMUndo.shared note:record payload:@{@"tool": self.tool ?: @"", @"command": line,
                                         @"dryRun": self.dryRunArgs ? Tail(dry, 64 << 10) : line}];
    NSString *out = nil;
    int st = RunTool(self.path, self.args, nil, self.env, self.timeout, &out);
    [MMUndo.shared note:record payload:@{@"output": Tail(out, 64 << 10), @"exit": @(st)}];
    if (output) *output = out;
    if (st != 0) {
        if (error) *error = [NSString stringWithFormat:@"%@ %@", self.tool ?: @"the tool", st < 0 ? @"did not finish" : [NSString stringWithFormat:@"exited %d", st]];
        return NO;
    }
    return YES;
}
@end
