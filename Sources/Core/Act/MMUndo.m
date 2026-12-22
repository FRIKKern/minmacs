// The one undo engine: records, the Trash, the recovery folder, git bundles, restore and tool commands.
// Ported from WorkForest's WFRemove and WFRestore, LocoHost's restart command and Noo-Noo's Grave.
// Records go to the log of P38 as append-only rows. Nothing here deletes a file. What goes from the Trash goes through MMTrashPurge.h.
// The one place Act deletes is MMRemovalApply in MMRemovalApply.m, and MMRemovalDecide never asks it to: everything
// MinMacs removes keeps a way back.
#import "Core/MMStabilization.h"
#import <AppKit/AppKit.h>
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMRemoval.h"
#include <sys/stat.h>
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>
#include <copyfile.h>
#include <arpa/inet.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <stdio.h>
#include <os/lock.h>
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMGains.h"
#import "Core/Know/MMGit.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Runtime/MMTCPPort.h"
#import "Core/Senses/MMSenses.h"

static NSString *const kTable = @"undo";

static NSTimeInterval RestartClock(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / (double)NSEC_PER_SEC; }

static const NSTimeInterval kRestartTimeout = 30;

static NSString *RestartBootSession(void) {
    static NSString *boot;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lock);
    if (!boot) {
        char uuid[64] = {0};
        size_t size = sizeof uuid;
        if (sysctlbyname("kern.bootsessionuuid", uuid, &size, NULL, 0) == 0 && size < sizeof uuid && uuid[0]) boot = @(uuid);
    }
    NSString *session = boot;
    os_unfair_lock_unlock(&lock);
    return session;
}

static NSNumber *RestartGroup(NSDictionary *attempt);
static pid_t ProbeRestart(NSDictionary *attempt, BOOL *running, NSString **foreign);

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
static BOOL IsFlag(id v) { return v && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID(); }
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
NSDictionary *MMFileIdentity(NSString *path) {
    struct stat st;
    if (!path.length || lstat(path.fileSystemRepresentation, &st) != 0) return nil;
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
    if (!path.length || lstat(path.fileSystemRepresentation, &st) != 0) return 0;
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
    for (NSString *k in @[@"removal", @"bundle", @"recovery", @"worktree", @"restart", @"relaunch", @"askedAs"]) if (p[k] && !MMRecordDict(p, k)) return [k stringByAppendingString:@" is no dictionary"];
    for (NSString *k in @[@"stagedIn", @"path"]) if (p[k] && !MMRecordString(p, k)) return [k stringByAppendingString:@" is no text"];
    if (p[@"finishing"] && !IsFlag(p[@"finishing"])) return @"finishing is neither yes nor no";
    return nil;
}

#pragma mark - Records

/// One family record's lock, family-undo/<rid>.lock in the support folder, issue #340. The clean holds it from its
/// committed move plan through its final record, Undo holds it while it moves members back, and the listing asks for
/// it shared. Each record has its own, so a running clean holds back only the Undo of its own record. The log and the
/// locks are shared by the app and CLI processes. nil for a rid that is not one plain name.
static NSString *HeldUndoLockPath(NSString *rid) {
    if (!rid.length || rid.length > 64) return nil;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"].invertedSet;
    if ([rid rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    return [[MMSupportDir() stringByAppendingPathComponent:@"family-undo"] stringByAppendingPathComponent:[rid stringByAppendingPathExtension:@"lock"]];
}

/// Whether the lock file's path still names the very file fd locked: one removed or replaced is no lock. A live look
/// at the open file and its path, in Store, never a device number a record keeps.
static BOOL HeldUndoLockIntact(NSString *path, int fd) { return path && MMStoreFileStillAt(path, fd); }

/// The one way the clean, Undo and the listing take a record's lock: the file is made when it is missing, and the
/// lock counts only while its path still names the file that was locked, so a lock file removed or replaced while
/// another process waited is never taken for the lock. Returns the open file, or -1 with *busy YES when another
/// process holds it.
static int HeldUndoLock(NSString *rid, int operation, BOOL *busy) {
    if (busy) *busy = NO;
    NSString *path = HeldUndoLockPath(rid);
    if (!path) return -1;
    NSString *dir = path.stringByDeletingLastPathComponent;
    struct stat ds;
    // Issue #179: an inherited umask such as 0177 makes it 0600, and then no lock file can be made in it.
    if (mkdir(dir.fileSystemRepresentation, 0700) == 0) MMOwnerOpensMadeFolder(AT_FDCWD, dir.fileSystemRepresentation);
    else if (errno != EEXIST) return -1;
    // A link there would put every lock wherever it points.
    if (lstat(dir.fileSystemRepresentation, &ds) != 0 || !S_ISDIR(ds.st_mode) || ds.st_uid != getuid()) return -1;
    for (int tries = 0; tries < 8; tries++) {
        // Through Store's one no-follow lock open, so Undo itself opens only the file it saves entry by entry, issue #97.
        int fd = MMLockStoreFileWith(path, operation, YES, YES);
        if (fd < 0) {
            if (busy) *busy = errno == EWOULDBLOCK;
            return -1;
        }
        if (HeldUndoLockIntact(path, fd)) return fd;
        close(fd);   // its holder removed it on the way out: the next open makes it again
    }
    return -1;
}

/// Lets go of an exclusive lock, and removes its file first while still holding it, so a finished clean or Undo leaves
/// no file in the family-undo folder. A process that opened the file before then sees it is gone once it gets the
/// lock, and opens it again. Only the listing's shared look leaves one, for a pending record, until its Undo.
static void HeldUndoUnlock(NSString *rid, int fd) {
    if (fd < 0) return;
    // The one place in Act that deletes does it, and only this lock file while fd still holds it.
    MMRemovalDropUndoLock(HeldUndoLockPath(rid), fd);
    close(fd);
}

@interface MMUndoRecord ()
@property (readwrite, copy) NSString *rid, *expert, *kind, *findingID, *subject, *why, *by, *parentRid, *error;
@property (readwrite) MMUndoState state;
@property (readwrite) NSDate *at;
@property (readwrite) NSDictionary *payload;
@property (readwrite) int64_t freedBytes;
@property BOOL hasParts;
@property (copy) NSString *bodyDamage;
@property (readwrite) BOOL stateUnread;
- (BOOL)lockHeldUndo;
- (BOOL)heldUndoLocked;
- (void)unlockHeldUndo;
@property (readonly) BOOL pendingHeld;
@property (readonly) NSString *heldDamage;
@end

static BOOL MMSafariRecord(MMUndoRecord *record) {
    if (![record.expert isEqualToString:@"minmacs"]) return NO;
    NSDictionary *p = record.payload;
    return [MMRecordString(MMRecordDict(p, @"relaunch"), @"bundleID") isEqualToString:@"com.apple.Safari"] ||
           [MMRecordString(MMRecordDict(p, @"reopen"), @"bundleID") isEqualToString:@"com.apple.Safari"] ||
           [MMRecordString(p, @"browser") isEqualToString:@"com.apple.Safari"];
}

static NSString *MMUndoSafeError(MMUndoRecord *record, NSString *error) {
    if (!error.length || !MMSafariRecord(record)) return error;
    NSDictionary *p = record.payload;
    if ([record.kind isEqualToString:@"tabs"] || [record.kind isEqualToString:@"trim"] || p[@"reopen"] ||
        MMRecordHas(MMRecordDict(p, @"relaunch"), @"tabs")) return @"the Safari action did not finish";
    return error;
}

@implementation MMUndoRecord {
    int _heldUndoLock;
}
- (instancetype)init {
    if ((self = [super init])) _heldUndoLock = -1;
    return self;
}
- (void)dealloc { [self unlockHeldUndo]; }
- (BOOL)lockHeldUndo {
    [self unlockHeldUndo];
    _heldUndoLock = HeldUndoLock(self.rid, LOCK_EX, NULL);
    return _heldUndoLock >= 0;
}
/// Whether this process still holds the record's lock: NO once its file was removed or replaced, so an Undo may run.
- (BOOL)heldUndoLocked { return HeldUndoLockIntact(HeldUndoLockPath(self.rid), _heldUndoLock); }
- (void)unlockHeldUndo {
    if (_heldUndoLock < 0) return;
    HeldUndoUnlock(self.rid, _heldUndoLock);
    _heldUndoLock = -1;
}
/// A family clean that committed its member list and never wrote its final record.
- (BOOL)pendingHeld { return self.state == MMUndoPending && MMRecordFlag(self.payload, @"heldCheckpoint"); }
/// What the Undo of a pending family reads, the record's body and its "held", and why it cannot be read, or nil.
/// The listing and the Undo ask this one question, so a record listed as restorable is one Undo acts on.
- (NSString *)heldDamage { return self.bodyDamage ?: HeldDamage(self.payload); }

- (NSString *)restartState {
    if (MMRecordHas(self.payload, @"restartAttempt")) {
        NSDictionary *attempt = MMRecordDict(self.payload, @"restartAttempt");
        BOOL running = NO;
        if (RestartClock() < MMRecordNumber(attempt, @"deadline").doubleValue) ProbeRestart(attempt, &running, NULL);
        return running ? @"starting" : @"expired";
    }
    return MMRecordString(self.payload, @"restartProblem") ? @"failed" : nil;
}

- (NSNumber *)restartGroup { return RestartGroup(MMRecordDict(self.payload, @"restartAttempt")); }

- (BOOL)restartOwnsListener {
    BOOL running;
    return ProbeRestart(MMRecordDict(self.payload, @"restartAttempt"), &running, NULL) > 0;
}

- (NSInteger)restartPort {
    NSNumber *port = MMRecordNumber(MMRecordDict(self.payload, @"restart"), @"port");
    if (!port && [self.expert isEqualToString:@"locohost"])
        port = MMRecordNumber(MMRecordDict(self.payload, @"legacy"), @"port");
    NSInteger value = port.integerValue;
    return value >= 1 && value <= UINT16_MAX && port.doubleValue == value ? value : 0;
}

+ (instancetype)fromBody:(NSDictionary *)b {
    if (![b isKindOfClass:NSDictionary.class] || ![b[@"rid"] isKindOfClass:NSString.class]) return nil;
    MMUndoRecord *r = [MMUndoRecord new];
    id (^str)(NSString *) = ^id(NSString *k) { return [b[k] isKindOfClass:NSString.class] ? b[k] : nil; };
    r.rid = b[@"rid"]; r.expert = str(@"expert"); r.kind = str(@"kind"); r.findingID = str(@"findingID");
    r.subject = str(@"subject"); r.why = str(@"why"); r.by = str(@"by"); r.parentRid = str(@"parentRid");
    r.state = StateFrom(str(@"state"));
    r.stateUnread = b[@"state"] && ![@[@"pending", @"done", @"failed", @"restored"] containsObject:str(@"state") ?: @""];
    r.at = [NSDate dateWithTimeIntervalSince1970:MMRecordNumber(b, @"at").doubleValue];
    r.payload = MMRecordDict(b, @"payload") ?: @{};
    r.error = MMUndoSafeError(r, str(@"error"));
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
    if (self.pendingHeld) {
        if (self.heldDamage || !MMRecordList(MMRecordDict(self.payload, @"held"), @"members").count) return NO;
        // The same lock Undo takes, made when it is missing, so a crashed clean is listed as Undo finds it.
        int lock = HeldUndoLock(self.rid, LOCK_SH | LOCK_NB, NULL);
        if (lock < 0) return NO;
        close(lock);
        return YES;
    }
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
/// With rawOutput, output holds exact UTF-8 stdout. Otherwise it includes stderr for the error tails below.
static int RunGit(NSString *dir, NSArray<NSString *> *args, NSData *input, BOOL rawOutput, NSString **output) {
    if (output) *output = nil;
    NSString *git = MMGitPath();
    if (!git) { if (output && !rawOutput) *output = @"no git is installed"; return -1; }
    NSMutableDictionary *env = [MMGitEnvironment() mutableCopy];
    env[@"GIT_NO_REPLACE_OBJECTS"] = @"1";
    env[@"GIT_GRAFT_FILE"] = @"/dev/null";
    NSData *o = nil, *x = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir ?: @"/"] arrayByAddingObjectsFromArray:args], input, env, nil, 120, &o, &x);
    if (rawOutput) {
        if (r.status < 0 || !r.inputComplete) return -1;
        if (output) {
            *output = [[NSString alloc] initWithData:o encoding:NSUTF8StringEncoding];
            if (!*output) return -1;
        }
    } else if (output) {
        NSMutableData *all = [o ?: NSData.data mutableCopy];
        [all appendData:x ?: NSData.data];
        NSString *out = !r.didRun ? @"git would not start" : r.timedOut ? @"git ran past two minutes"
                      : [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding] ?: @"";
        *output = [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    return r.inputComplete ? r.status : -1;
}

static int Git(NSString *dir, NSArray<NSString *> *args, NSString **output) {
    return RunGit(dir, args, nil, NO, output);
}

/// Identity reads take only stdout and remove Git's terminating newline, preserving whitespace in paths.
static int GitLine(NSString *dir, NSArray<NSString *> *args, NSString **output) {
    NSString *raw = nil;
    int status = RunGit(dir, args, nil, YES, &raw);
    if (status != 0) return status;
    if (![raw hasSuffix:@"\n"]) return -1;
    *output = [raw substringToIndex:raw.length - 1];
    return 0;
}

static NSString *Quoted(NSArray<NSString *> *argv) {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *a in argv) {
        BOOL plain = a.length && [a rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\"'\\$`*?&|;<>()"]].location == NSNotFound;
        [parts addObject:plain ? a : [NSString stringWithFormat:@"'%@'", [a stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]]];
    }
    return [parts componentsJoinedByString:@" "];
}

/// The last max UTF-16 units of s, never starting inside an emoji or other composed character: a cut that would land
/// in one starts after it, so the tail is never half a character and never longer than max.
static NSString *Tail(NSString *s, NSUInteger max) {
    if (s.length <= max) return s ?: @"";
    NSUInteger from = s.length - max;
    NSRange first = [s rangeOfComposedCharacterSequenceAtIndex:from];
    return [s substringFromIndex:first.location == from ? from : NSMaxRange(first)];
}

#ifdef MM_TESTS
NSString *MMUndoTailForTests(NSString *s, NSUInteger max) { return Tail(s, max); }
#endif

#pragma mark - The engine

@implementation MMUndo

+ (instancetype)shared {
    static MMUndo *u;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ u = [MMUndo new]; });
    return u;
}

/// Older Trim rows stored tab dictionaries beside relaunch. Imported 1.2 rows stored URLs inside relaunch.
static NSDictionary *MMLegacyReopen(MMUndoRecord *record) {
    NSDictionary *payload = record.payload;
    NSDictionary *relaunch = MMRecordDict(payload, @"relaunch");
    if (!relaunch || payload[@"reopen"] || ![record.expert isEqualToString:@"minmacs"]) return nil;

    id urls = relaunch[@"tabs"];
    if ([record.kind isEqualToString:@"trim"] && payload[@"tabs"]) {
        NSMutableArray *fromTabs = [NSMutableArray new];
        if ([payload[@"tabs"] isKindOfClass:NSArray.class]) {
            for (id tab in payload[@"tabs"]) [fromTabs addObject:MMRecordString(tab, @"url") ?: NSNull.null];
        }
        urls = fromTabs;
    } else if (![record.kind isEqualToString:@"trim"] &&
               (!urls || ([urls isKindOfClass:NSArray.class] && ![urls count]))) {
        return nil;   // An imported quit with no saved tabs still relaunches the app.
    }
    NSMutableDictionary *reopen = [NSMutableDictionary new];
    reopen[@"bundleID"] = relaunch[@"bundleID"];
    reopen[@"appPath"] = relaunch[@"url"];
    reopen[@"urls"] = urls;
    return reopen;
}

static NSString *const MMSafariTabsInHistory = @"safariTabsInHistory";

/// The original undo rows keep the saved tabs. Every subsequent write keeps only what identifies the restore.
static NSDictionary *MMUndoLogBody(MMUndoRecord *record) {
    NSDictionary *body = record.body;
    if (!MMSafariRecord(record)) return body;
    NSMutableDictionary *payload = [record.payload mutableCopy];
    NSDictionary *saved = MMRecordDict(payload, @"reopen") ?: MMLegacyReopen(record);
    NSMutableDictionary *relaunch = [MMRecordDict(payload, @"relaunch") mutableCopy];
    [relaunch removeObjectForKey:@"tabs"];
    payload[@"relaunch"] = relaunch;
    [payload removeObjectsForKeys:@[@"tabs", @"closed", @"reopen", @"note"]];
    if (record.state == MMUndoDone && (saved[@"urls"] || MMRecordFlag(payload, MMSafariTabsInHistory))) {
        NSMutableDictionary *reopen = [saved mutableCopy];
        [reopen removeObjectForKey:@"urls"];
        payload[@"reopen"] = reopen;
        payload[MMSafariTabsInHistory] = @YES;
        [payload removeObjectForKey:@"relaunch"];
    } else {
        [payload removeObjectForKey:MMSafariTabsInHistory];
    }
    NSMutableDictionary *out = [body mutableCopy];
    out[@"payload"] = payload;
    return out;
}

- (BOOL)write:(MMUndoRecord *)r { return LogAppend(MMUndoLogBody(r)); }

- (MMUndoRecord *)begin:(NSString *)expert kind:(NSString *)kind finding:(NSString *)findingID subject:(NSString *)subject
                    why:(NSString *)why by:(NSString *)by parent:(NSString *)parent payload:(NSDictionary *)payload {
    MMUndoRecord *r = [MMUndoRecord new];
    r.rid = [[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] substringToIndex:12].lowercaseString;
    r.expert = expert; r.kind = kind; r.findingID = findingID; r.subject = subject; r.why = why; r.by = by;
    r.parentRid = parent; r.state = MMUndoPending; r.at = NSDate.date; r.payload = payload ?: @{};
    @synchronized (self) { if (![self write:r]) return nil; }
    return r;
}

- (void)note:(MMUndoRecord *)record payload:(NSDictionary *)more {
    if (!record || !more.count) return;
    @synchronized (self) {
        NSMutableDictionary *p = [record.payload mutableCopy] ?: [NSMutableDictionary new];
        [p addEntriesFromDictionary:more];
        record.payload = p;
        [self write:record];
    }
}

- (void)replacePayload:(NSDictionary *)payload forRecord:(MMUndoRecord *)record {
    @synchronized (self) {
        record.payload = payload;
        [self write:record];
    }
}

- (BOOL)finish:(MMUndoRecord *)record ok:(BOOL)ok freed:(int64_t)bytes error:(NSString *)error {
    if (!record) return NO;
    @synchronized (self) {
        @try {
            record.state = ok ? MMUndoDone : MMUndoFailed;
            record.freedBytes = bytes;
            record.error = MMUndoSafeError(record, error);
            return [self write:record];
        } @finally { [record unlockHeldUndo]; }
    }
}

NSString *MMTrashFolder(void) {
    // MMSupportDir is MINMACS_HOME then, spelled as the test gave it, so paths in records match the test's own.
    return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length ? [MMSupportDir() stringByAppendingPathComponent:@"Trash"] : nil;
}

static NSError *TrashItemChanged(void) {
    return [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: @"it changed since MinMacs looked"}];
}

/// What a move to the Trash says when MinMacs could not write what brings the item back. stays is where it is and why,
/// or nil when it is back at its old place.
static NSError *TrashUnwritten(NSString *what, NSString *stays) {
    NSString *words = stays ? [NSString stringWithFormat:@"MinMacs could not write %@, and could not put the item back: %@", what, stays]
                            : [NSString stringWithFormat:@"MinMacs could not write %@, so it put the item back where it was", what];
    return [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: words}];
}

static NSError *TrashItemInUse(void) {
    return [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: @"a running process has a file open in it"}];
}

static NSError *CheckedTrashProblem(MMClutterTrashCheck *check, NSString *path, BOOL emptyDirectory) {
    if (!check) return nil;
    if (!emptyDirectory && ![check matchesPath:path]) return TrashItemChanged();
    MM_TEST_STOP_TRASH("after-match");
    if (emptyDirectory) {
        // The family was checked in one census during inspection. Check this empty directory's vnode just before its move.
        int useError = [check emptyDirectoryUseErrorAtPath:path];
        if (useError == EBUSY) return TrashItemInUse();
        if (useError == ESTALE || useError == ENOENT) return TrashItemChanged();
        if (useError) return [NSError errorWithDomain:@"MMUndo" code:useError
                                           userInfo:@{NSLocalizedDescriptionKey: @"could not verify that no process has it open"}];
        return nil;
    }
    if (MMOpenUnder(@[path]).count) return TrashItemInUse();
    BOOL inUse = NO;
    NSString *payload = [check payloadUseProblemAtPath:path inUse:&inUse];
    if (payload) return [NSError errorWithDomain:@"MMUndo" code:inUse ? EBUSY : EPERM
                                        userInfo:@{NSLocalizedDescriptionKey: payload}];
    return [check matchesIdentityAtPath:path] ? nil : TrashItemChanged();
}

/// identity for MinMacs's own list, with the mark that keeps the purge from ever taking what lies there, MMTrashPurge.h:
/// neither as an item of MinMacs's nor as one of the person's own, since the list names its place.
static NSDictionary *NeverPurged(NSDictionary *identity, NSString *why) {
    NSMutableDictionary *is = [identity mutableCopy];
    is[@"purgeSkipped"] = why;
    is[@"purgeSkippedAt"] = @(floor(NSDate.date.timeIntervalSince1970));
    return is;
}

/// YES when the list's entry for what went from from to to keeps the purge from it.
static BOOL ListedMark(NSString *rid, NSString *from, NSString *to) {
    for (NSDictionary *e in MMRemovalTrashListItems(rid, NULL))
        if ([MMRecordString(e, @"from") isEqualToString:from] && [MMRecordString(e, @"to") isEqualToString:to] && MMRecordHas(e, @"purgeSkipped")) return YES;
    return NO;
}

/// Holds the item a check has just passed, for the moment of its move. Not sooner: an open of it counts as a use. The
/// check is asked once more which item lies there, so what is held is the item it passed.
static NSError *HoldChecked(MMClutterTrashCheck *check, NSString *path, MMRemovalHeld *held) {
    if (MMRemovalHold(path, held) && [@(held->st.st_ino) isEqual:check.identity[@"ino"]] && [@(held->st.st_dev) isEqual:check.identity[@"dev"]]
        && [check matchesIdentityAtPath:path]) {
        MMRemovalHoldName(held, path);
        return nil;
    }
    return TrashItemChanged();
}

/// Moves item into folder under a name nothing there holds yet, as the Finder does: "name", then "name 2".
static NSURL *MoveInto(NSString *folder, NSURL *item, MMClutterTrashCheck *check, MMRemovalHeld *held, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!MMMakeFolders(folder)) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno ?: EACCES userInfo:nil];
        return nil;
    }
    NSString *name = item.path.lastPathComponent, *base = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    NSString *to = [folder stringByAppendingPathComponent:name];
    for (NSUInteger n = 2; [fm fileExistsAtPath:to] || [fm destinationOfSymbolicLinkAtPath:to error:nil]; n++) {
        NSString *next = [NSString stringWithFormat:@"%@ %lu", base, (unsigned long)n];
        to = [folder stringByAppendingPathComponent:ext.length ? [next stringByAppendingPathExtension:ext] : next];
    }
    if (!check) return [fm moveItemAtPath:item.path toPath:to error:error] ? [NSURL fileURLWithPath:to] : nil;
    NSString *from = item.path;
    NSError *problem = CheckedTrashProblem(check, from, NO) ?: HoldChecked(check, from, held);
    if (problem) { if (error) *error = problem; return nil; }
    MM_TEST_STOP_TRASH("after-final-check");
    // A checked directory moves in one same-volume rename, without a copy or a fallback lookup.
    if (renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) != 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }
    return [NSURL fileURLWithPath:to];
}

- (NSURL *)trash:(NSURL *)item record:(MMUndoRecord *)record error:(NSError **)error {
    return [self trash:item checked:nil asked:nil record:record error:error];
}
- (NSURL *)trash:(NSURL *)item asked:(NSDictionary *)asked record:(MMUndoRecord *)record error:(NSError **)error {
    return [self trash:item checked:nil asked:asked record:record error:error];
}

- (NSURL *)trash:(NSURL *)item checked:(MMClutterTrashCheck *)check record:(MMUndoRecord *)record error:(NSError **)error {
    return [self trash:item checked:check asked:nil record:record error:error];
}
- (NSURL *)trash:(NSURL *)item checked:(MMClutterTrashCheck *)check asked:(NSDictionary *)asked record:(MMUndoRecord *)record error:(NSError **)error {
    if (!MMLegacyEffectsAllowed()) return nil;
    NSDictionary *identity = nil;
    NSString *was = MMRemovalOldPlace(item.path);
    NSURL *to = [self moveToTrash:item checked:check asked:asked record:record identity:&identity error:error];
    if (!to) return nil;
    // The very file that now waits there, MMFileIdentity, so nothing else at that Trash path is ever taken for it when it
    // goes back.
    NSMutableDictionary *entry = [@{@"from": item.path, @"to": to.path} mutableCopy];
    [entry addEntriesFromDictionary:identity ?: @{}];
    @synchronized (self) {
        NSMutableArray *t = [MMRecordList(record.payload, @"trashed") mutableCopy] ?: [NSMutableArray new];
        [t addObject:entry];
        NSMutableDictionary *payload = [record.payload mutableCopy] ?: [NSMutableDictionary new];
        payload[@"trashed"] = t;
        record.payload = payload;
        if (!record.rid.length || [self write:record]) return to;
    }
    // A full disk, as one case: Undo reads the record, and with no record the item goes back. When it cannot, the record
    // still names it here, so the row that ends the action may write it.
    NSString *stays = MMRemovalBackFromTrash(to.path, was, identity);
    if (!stays) {
        @synchronized (self) {
            NSMutableDictionary *payload = [record.payload mutableCopy];
            NSMutableArray *t = [MMRecordList(payload, @"trashed") mutableCopy];
            [t removeObject:entry];
            payload[@"trashed"] = t.count ? t : nil;
            record.payload = payload;
        }
        MMRemovalTrashListDrop(record.rid, item.path, to.path);
    }
    if (error) *error = TrashUnwritten(@"the record that Undo reads", stays);
    return nil;
}

/// The move to the Trash and MinMacs's own list of it, before and after, for -trash:record:error: and for a family's
/// folder. *identity is the identity the list holds for it in the Trash. The record is not written here.
/// With no check the item is held with its folder until it is over, and must be the one asked names when that is given.
/// An item with a check is held only once that check is over, HoldChecked: an open of it before would count as a use.
- (NSURL *)moveToTrash:(NSURL *)item checked:(MMClutterTrashCheck *)check asked:(NSDictionary *)asked record:(MMUndoRecord *)record
             identity:(NSDictionary **)identityOut error:(NSError **)error {
    if (check) {
        MMRemovalHeld late = {.folder = -1, .item = -1};
        @try { return [self moveToTrash:item checked:check held:&late record:record identity:identityOut error:error]; }
        @finally { MMRemovalLetGo(&late); }
    }
    MMRemovalHeld held;
    NSString *why = nil;
    if (!MMRemovalHold(item.path, &held)) {
        struct stat st;
        BOOL gone = lstat(item.path.fileSystemRepresentation, &st) != 0 && (errno == ENOENT || errno == ENOTDIR);
        why = gone ? @"it is gone" : @"MinMacs could not hold it to check which item it is, so it stays";
    } else if (asked && !MMRemovalHeldIs(&held, asked)) why = @"another item lies there than the one MinMacs was to remove, so it stays";
    @try {
        if (!why) return [self moveToTrash:item checked:nil held:&held record:record identity:identityOut error:error];
    } @finally { MMRemovalLetGo(&held); }
    if (error) *error = [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: why}];
    return nil;
}

- (NSURL *)moveToTrash:(NSURL *)item checked:(MMClutterTrashCheck *)check held:(MMRemovalHeld *)held record:(MMUndoRecord *)record
             identity:(NSDictionary **)identityOut error:(NSError **)error {
    // Issue #74: MinMacs's own list names the item before it moves, so only what MinMacs sent there ever comes back
    // from the Trash. When that list cannot be written the item stays where it is.
    NSDictionary *before = check ? check.identity : MMRemovalHeldIdentity(held);
    NSString *vol = check ? VolumeOf(item.path) : nil;
    if (vol) {
        NSMutableDictionary *withVolume = [before mutableCopy];
        withVolume[@"vol"] = vol;
        before = withVolume;
    }
    if (record.rid.length && before && !MMRemovalTrashListNote(record.rid, item.path, nil, before)) {
        if (error) *error = [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey: MMRemovalTrashListUnwritten}];
        return nil;
    }
    MM_TEST_STOP_TRASH("before-move");   // a check stops here, and at the two below, as a crash would, issue #113
    NSString *was = MMRemovalOldPlace(item.path);
    if (!check) MMRemovalHoldName(held, item.path);
    // The last look, right before the one call that takes a name. An item with a check gets its own after that check.
    if (!check && !MMRemovalHeldStill(held, item.path)) {
        if (record.rid.length) MMRemovalTrashListDrop(record.rid, item.path, nil);
        if (error) *error = TrashItemChanged();
        return nil;
    }
    MM_TEST_STOP_TRASH("trash-move");
    NSURL *to = nil;
    NSString *folder = MMTrashFolder();
    if (folder) to = MoveInto(folder, item, check, held, error);
    else {
        NSError *problem = check ? CheckedTrashProblem(check, item.path, NO) ?: HoldChecked(check, item.path, held) : nil;
        if (problem) { if (error) *error = problem; }
        else if (![NSFileManager.defaultManager trashItemAtURL:item resultingItemURL:&to error:error]) to = nil;
        else if (!to) {
            // It went, and the system does not say where. The list keeps the entry from before the move, for --waiting.
            char at[PATH_MAX];
            NSString *where = held->item >= 0 && fcntl(held->item, F_GETPATH, at) == 0 ? @(at) : nil;
            if (error) *error = [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:@"macOS moved it to the Trash and did not say under which name, so Undo does not name it%@", where ? [@". It is now at " stringByAppendingString:where] : @""]}];
            return nil;
        }
    }
    if (!to) { if (record.rid.length) MMRemovalTrashListDrop(record.rid, item.path, nil); return nil; }
    MM_TEST_STOP_TRASH("trash-moved");
    // Whatever the look before said, what went is looked at again, or asked of the held item when macOS refuses the look.
    NSDictionary *moved = MMFileIdentity(to.path);
    MMRemovalWent went = MMRemovalWhatWent(held, item.path, to.path, moved != nil);
    // A Chrome clone counts only once it was looked at in the Trash, since its check asks for more.
    if (went == MMRemovalWentAsked && check.isChromeClone && !moved) went = MMRemovalWentUnknown;
    if (went == MMRemovalWentUnknown) {
        // Nothing says which item it is, so MinMacs does not touch it and no record names it. The list keeps the identity
        // read before the move, so --waiting finds the asked item once the Trash can be looked in, and the purge leaves
        // what lies there.
        if (record.rid.length) (void)MMRemovalTrashListNote(record.rid, item.path, to.path, NeverPurged(before, @"MinMacs could not check which item it is"));
        if (error) *error = [NSError errorWithDomain:@"MMUndo" code:1 userInfo:@{NSLocalizedDescriptionKey:
            [NSString stringWithFormat:@"MinMacs could not check which item went to the Trash, so Undo does not name it: it waits in the Trash at %@", to.path]}];
        return nil;
    }
    if (went == MMRemovalWentAnother) {
        // Another item took the name, and that one goes back, never over what lies at the old name now. When it cannot, it
        // stays in the Trash and no record names it. The error says where it is, and the list only keeps the purge from it.
        MM_TEST_STOP_TRASH("put-back");
        NSString *stays = MMRemovalBackFromTrash(to.path, was, moved);
        if (record.rid.length && (!stays || !MMRemovalTrashListNote(record.rid, item.path, to.path, NeverPurged(moved ?: before, @"it is another item than the one MinMacs was to remove"))))
            MMRemovalTrashListDrop(record.rid, item.path, nil);
        NSError *changed = TrashItemChanged();
        if (error) *error = stays ? [NSError errorWithDomain:changed.domain code:changed.code userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@. MinMacs could not put it back: %@", changed.localizedDescription, stays]
        }] : changed;
        return nil;
    }
    MM_TEST_STOP_TRASH("after-move");
    // The identity in the Trash, written into the list after the move. The record's entry takes what the list holds, so
    // the two always agree. It is the held item's own, with the volume read before the move when macOS refuses the look.
    NSDictionary *identity = MMRemovalWentIdentity(held, moved ?: before);
    if (record.rid.length) {
        // One that was not looked at in the Trash comes back with Undo and is never purged. One with a check may be, as its
        // check names it.
        NSDictionary *noted = MMRemovalTrashListNote(record.rid, item.path, to.path,
            moved || check ? identity : NeverPurged(identity, @"MinMacs could not look at it in the Trash when it went"));
        if (!noted) {
            // Undo asks that list, so an item it does not name goes back. When it cannot, the entry from before the move
            // stays, and --waiting finds the item by it.
            NSString *stays = MMRemovalBackFromTrash(to.path, was, identity);
            if (!stays) MMRemovalTrashListDrop(record.rid, item.path, nil);
            if (error) *error = TrashUnwritten(@"its own list of where the item went", stays);
            return nil;
        }
        identity = noted;
    }
    MM_TEST_STOP_TRASH("after-list");
    if (identityOut) *identityOut = identity;
    return to;
}

#pragma mark A family's members, in one folder in the Trash

static NSString *HeldWhyNot(MMUndoRecord *r, NSDictionary *h);

/// The empty folder trashMembers made and sent to the Trash, when it stops before the record names it: removed while
/// it is still that very folder and empty, rmdir, and dropped from MinMacs's list of what the record sent there. A
/// folder that holds anything, or is another one, stays where it is.
static void DropEmptyHolder(MMUndoRecord *r, NSDictionary *h) {
    NSString *from = MMRecordString(h, @"from"), *to = MMRecordString(h, @"to");
    if (!from.length || !to.length) return;
    // The one place in Act that deletes removes it, MMRemovalApply.m, only while it is that very folder.
    if (MMRemovalDropEmptyTrashHolder(to, h)) MMRemovalTrashListDrop(r.rid, from, to);
}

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

- (NSInteger)trashMembers:(NSArray<NSString *> *)paths checked:(NSDictionary<NSString *, MMClutterTrashCheck *> *)checks
                 asFolder:(NSString *)name record:(MMUndoRecord *)record
                  refused:(NSMutableArray<NSString *> *)refused error:(NSError **)error {
    if (!MMLegacyEffectsAllowed()) return 0;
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
    MMOwnerOpensMadeFolder(AT_FDCWD, holder.fileSystemRepresentation);   // issue #179: an inherited umask took its x bit
    NSDictionary *identity = nil;
    NSURL *to = [self moveToTrash:[NSURL fileURLWithPath:holder] checked:nil asked:nil record:record identity:&identity error:error];
    // An empty folder MinMacs just made stays where it is when the Trash refuses it. Nothing is deleted.
    if (!to) return 0;
    struct stat ts;
    if (lstat(to.path.fileSystemRepresentation, &ts) != 0 || !S_ISDIR(ts.st_mode)) {
        if (error) *error = problem([NSString stringWithFormat:@"the empty folder MinMacs made for them in the Trash, %@, cannot be read, so they stay where they are", to.path]);
        return 0;
    }
    // The record names the folder and every member before the first one moves, using the scoped check's identity.
    // A rename keeps the id, so the same entry names it in the Trash.
    NSMutableArray<NSDictionary *> *planned = [NSMutableArray arrayWithCapacity:paths.count];
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:paths.count];
    for (NSString *p in paths) @autoreleasepool {
        struct stat st;
        NSString *n = p.lastPathComponent;
        MMClutterTrashCheck *check = checks[p];
        if ([p.pathComponents containsObject:@".."] || [p.pathComponents containsObject:@"."] ||
            (checks ? !check : lstat(p.fileSystemRepresentation, &st) != 0)) {
            [refused addObject:[n stringByAppendingString:@": it is gone or its path is not a real path"]]; continue;
        }
        NSNumber *ino = check ? check.identity[@"ino"] : @(st.st_ino);
        [planned addObject:@{@"name": n, @"ino": ino}];
        [names addObject:p];
    }
    NSMutableDictionary *held = [@{@"from": holder, @"to": to.path, @"members": planned, @"memberDev": @(ts.st_dev)} mutableCopy];
    [held addEntriesFromDictionary:identity ?: @{}];
    NSString *vol = VolumeOf([to.path stringByAppendingPathComponent:@"x"]);
    if (vol) held[@"memberVol"] = vol;
    // An exit from here on, before the record names the folder, takes the empty folder back out of the Trash and out
    // of MinMacs's list, so removal --waiting never shows it as stranded, issue #340.
    if (!planned.count) { DropEmptyHolder(record, held); return 0; }
    // Both folders by the links that lead to them now. One that comes later stops a rename, whichever way it goes.
    NSString *rootNow = MMRemovalOldPlace([root stringByAppendingPathComponent:@"x"]).stringByDeletingLastPathComponent;
    NSString *holderNow = MMRemovalOldPlace([to.path stringByAppendingPathComponent:@"x"]).stringByDeletingLastPathComponent;
    NSString *why = HeldWhyNot(record, held);
    if (!why && MMFileIsEntry(holderNow, held) != 1) why = @"the folder in the Trash is not the one the record names";
    if (why) { if (error) *error = problem(why); DropEmptyHolder(record, held); return 0; }
    if (![record lockHeldUndo]) { if (error) *error = problem(@"MinMacs could not lock the family undo record"); DropEmptyHolder(record, held); return 0; }
    // The purge takes the family's folder whole. So the list keeps it from the folder before the first member moves, and
    // lets it go only once every member is in and nothing else is. A mark the folder got as it went is not taken off.
    NSDictionary *mark = NeverPurged(@{}, @"it may hold an item that is not of the family");
    BOOL marked = ListedMark(record.rid, holder, to.path);
    if (!marked && !MMRemovalTrashListMark(record.rid, holder, to.path, mark)) {
        [record unlockHeldUndo];
        DropEmptyHolder(record, held);
        if (error) *error = problem(MMRemovalTrashListUnwritten);
        return 0;
    }
    MM_TEST_STOP_TRASH("before-held-record");
    @synchronized (self) {
        NSDictionary *before = record.payload;
        NSMutableDictionary *payload = [before mutableCopy];
        payload[@"held"] = [held copy];
        payload[@"heldCheckpoint"] = @YES;
        record.payload = payload;
        if (![self write:record]) {
            record.payload = before;
            [record unlockHeldUndo];
            DropEmptyHolder(record, held);
            if (error) *error = problem(@"MinMacs could not write the family undo record, so its members stay where they are");
            return 0;
        }
    }
    // One rename each, never over a name the folder holds, and only for the very file the record names.
    NSMutableArray<NSDictionary *> *moved = [NSMutableArray arrayWithCapacity:planned.count], *unseen = [NSMutableArray new];
    BOOL foreign = NO;   // something that is not known to be a member stayed in the folder
    for (NSUInteger i = 0; i < planned.count; i++) @autoreleasepool {
        NSString *p = names[i], *n = planned[i][@"name"];
        NSString *src = [rootNow stringByAppendingPathComponent:n], *dst = [holderNow stringByAppendingPathComponent:n];
        // An Undo may run once the lock's file was removed, so with it gone no other member moves, issue #340.
        if (![record heldUndoLocked]) {
            for (NSUInteger j = i; j < planned.count; j++)
                [refused addObject:[planned[j][@"name"] stringByAppendingString:@": the family's undo lock was removed, so MinMacs moved no more members"]];
            break;
        }
        NSError *failure = CheckedTrashProblem(checks[p], p, YES);
        if (failure) {
            [refused addObject:[NSString stringWithFormat:@"%@: %@", n, failure.localizedDescription]]; continue;
        }
        struct stat st;
        if (!checks && (lstat(p.fileSystemRepresentation, &st) != 0 || st.st_ino != [planned[i][@"ino"] unsignedLongLongValue])) {
            [refused addObject:[n stringByAppendingString:@": it changed since MinMacs looked"]]; continue;
        }
        // A member on another volume than the Trash fails here with EXDEV and stays where it is: never a copy.
        // No link on the way to either place is followed, and nothing is written over.
        MM_TEST_STOP_TRASH("member-move");
        if (renamex_np(src.fileSystemRepresentation, dst.fileSystemRepresentation, RENAME_EXCL | RENAME_NOFOLLOW_ANY) != 0) {
            [refused addObject:[NSString stringWithFormat:@"%@: %s", n, strerror(errno)]]; continue;
        }
        // Another item may have taken the name since the look. What went must be the member the record names.
        errno = 0;
        BOOL seen = lstat(dst.fileSystemRepresentation, &st) == 0, denied = !seen && (errno == EACCES || errno == EPERM);
        if (!seen || st.st_ino != [planned[i][@"ino"] unsignedLongLongValue]) {
            MM_TEST_STOP_TRASH("put-back");
            BOOL back = renamex_np(dst.fileSystemRepresentation, src.fileSystemRepresentation, RENAME_EXCL | RENAME_NOFOLLOW_ANY) == 0;
            int e = errno;
            NSString *what = denied ? @"MinMacs could not look at it in the Trash to check it" : @"it changed since MinMacs looked";
            [refused addObject:back ? [NSString stringWithFormat:@"%@: %@", n, what]
                                    : [NSString stringWithFormat:@"%@: %@, and what went under its name waits in the Trash at %@: %s", n, what, [to.path stringByAppendingPathComponent:n], strerror(e)]];
            // Perhaps the member itself. The record keeps naming it by the id read before the move, which Undo asks for.
            if (!back && denied) [unseen addObject:planned[i]];
            if (!back) foreign = YES;
            continue;
        }
        [moved addObject:planned[i]];
        MM_TEST_STOP_TRASH("after-member-move");
    }
    // The record names what went, so an Undo looks for no member that never left.
    if (moved.count + unseen.count != planned.count) {
        held[@"members"] = [moved arrayByAddingObjectsFromArray:unseen];
        [self note:record payload:@{@"held": held}];
    }
    // When this cannot be written the folder only stays longer in the Trash.
    if (!marked && !foreign) (void)MMRemovalTrashListUnmark(record.rid, holder, to.path, mark.allKeys);
    return (NSInteger)moved.count;
}

/// YES when errno e of a look says that macOS refused it, so nothing is known of what lies there.
static BOOL LookRefused(int e) { return e == EACCES || e == EPERM; }
static NSString *const kTrashRefused = @"the Trash refused a look, which Full Disk Access allows, and Undo can then be asked again";

/// Why the "held" folder h of record r may not give back its members, or nil: it waits directly in a Trash, it is the
/// very folder MinMacs made, and MinMacs's own list of what r sent to the Trash names it, as for a "trashed" entry.
static NSString *TrashedWhyNot(MMUndoRecord *r, NSDictionary *x);
static NSString *HeldWhyNot(MMUndoRecord *r, NSDictionary *h) {
    NSString *to = MMRecordString(h, @"to");
    struct stat st;
    if (!to.length) return @"the record does not say where it is";
    if (lstat(to.fileSystemRepresentation, &st) != 0) return LookRefused(errno) ? kTrashRefused : @"the Trash no longer holds the folder they went to";
    if (MMFileIsEntry(to, h) != 1) return @"the folder in the Trash is not the one the record names";
    return TrashedWhyNot(r, h);
}

/// The first three of a list of reasons, and how many more.
static NSString *FirstThree(NSArray<NSString *> *all) {
    if (all.count <= 3) return [all componentsJoinedByString:@"; "];
    return [NSString stringWithFormat:@"%@; and %lu more", [[all subarrayWithRange:NSMakeRange(0, 3)] componentsJoinedByString:@"; "], (unsigned long)(all.count - 3)];
}

/// Back from the folder in the Trash: each member to its old name, as -moveBack:from: moves a "trashed" item. The
/// folder stays in the Trash, empty, and leaves MinMacs's list, so nothing names it any more. Returns nil, or what is
/// not back, in words: the first three reasons and how many more.
/// A member no retry can bring back is not a problem: it goes in missing with why, issue #340. That is one that is
/// neither in the folder in the Trash nor at its old path as that very file, as a temp folder that went by itself
/// before an interrupted clean moved it, or one deleted from the Trash, and one whose place in the folder another file
/// holds. What a retry may still bring back stays a problem, so the record stays open: a member whose old path another
/// file holds while the member waits in the Trash, one whose volume's id cannot be read now, or a move that failed.
- (NSString *)unhold:(NSDictionary *)h of:(MMUndoRecord *)r missing:(NSMutableArray<NSString *> *)missing {
    NSString *why = HeldWhyNot(r, h);
    if (why) return [NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(h, @"to") ?: @"the folder", why];
    NSArray<NSDictionary *> *items = HeldMembers(h);
    if (items.count != MMRecordList(h, @"members").count) return @"the record names a member it does not say how to put back, so MinMacs moves none";
    // A pending record lists every member the clean meant to move, so one that is not in the Trash may never have gone.
    BOOL planOnly = r.state == MMUndoPending;
    NSMutableArray<NSDictionary *> *waiting = [NSMutableArray arrayWithCapacity:items.count];
    for (NSDictionary *x in items) @autoreleasepool {
        NSString *from = MMRecordString(x, @"from"), *to = MMRecordString(x, @"to"), *name = from.lastPathComponent;
        struct stat st;
        BOOL there = lstat(to.fileSystemRepresentation, &st) == 0, refused = !there && LookRefused(errno), taken = lstat(from.fileSystemRepresentation, &st) == 0;
        BOOL unread = NO;
        // It may wait there, so it is not missing: -moveBack:from: says what stands in the way.
        if (refused) { [waiting addObject:x]; continue; }
        if (there && MMFileIsEntryCheck(to, x, &unread) == 0 && !unread) {
            [missing addObject:[NSString stringWithFormat:@"%@: another file sits at %@ in the Trash, not the member MinMacs put there, so it stays", name, to]];
            continue;
        }
        if (there) { [waiting addObject:x]; continue; }
        if (taken && MMFileIsEntry(from, x) == 1) continue;   // at its old path: it never moved, or it is back already
        if (taken) [missing addObject:[NSString stringWithFormat:@"%@: it is not in the folder in the Trash, and another file now sits at %@, which MinMacs leaves alone", name, from]];
        else [missing addObject:[NSString stringWithFormat:@"%@: it is neither in the folder in the Trash nor at %@%@", name, from,
                                 planOnly ? @". It went before the clean moved it, or it was deleted from the Trash" : @". It was deleted from the Trash"]];
    }
    NSString *problem = waiting.count ? [self moveBack:waiting from:@"the Trash"] : nil;
    if (!problem) {
        // A folder the list keeps the purge from stays listed while something is left in it, or while nobody can tell.
        NSString *was = MMRecordString(h, @"from"), *to = MMRecordString(h, @"to");
        NSArray *left = [NSFileManager.defaultManager contentsOfDirectoryAtPath:to error:nil];
        if (ListedMark(r.rid, was, to) && (!left || left.count)) return nil;
        MMRemovalTrashListDrop(r.rid, was, to);
        return nil;
    }
    return FirstThree([problem componentsSeparatedByString:@"; "]);
}

/// The record's answer once it closed with members that cannot come back, or nil when none is missing.
static NSString *MissingWords(NSArray<NSString *> *missing) {
    if (!missing.count) return nil;
    return [NSString stringWithFormat:@"MinMacs put back every member it could and closed the record. %lu member%@ cannot come back: %@",
            (unsigned long)missing.count, missing.count == 1 ? @"" : @"s", FirstThree(missing)];
}

/// What a restored record keeps of its missing members: how many, and the first 20 reasons.
static void NoteMissing(NSMutableDictionary *restored, NSArray<NSString *> *missing) {
    if (!missing.count) return;
    restored[@"missing"] = missing.count > 20 ? [missing subarrayWithRange:NSMakeRange(0, 20)] : [missing copy];
    restored[@"missingCount"] = @(missing.count);
}

/// One plain file or symlink of a folder, by itself. A file is opened without following a link and without waiting,
/// and copied only when it is still a plain file, so a pipe, a socket or a device put in its place is never read.
/// With hold, a plain file is first given a second name in the recovery folder, as -linkTracked: does for tracked files,
/// issue #305: the inode itself stays, so a write through a descriptor opened before the removal is kept too. The
/// kernel refuses a link to another volume, and then the file is copied as before.
static BOOL RecoverOne(NSString *from, NSString *to, const struct stat *st, BOOL hold) {
    if (hold && S_ISREG(st->st_mode)) {
        struct stat after;
        if (link(from.fileSystemRepresentation, to.fileSystemRepresentation) == 0)
            return lstat(to.fileSystemRepresentation, &after) == 0 && S_ISREG(after.st_mode) && after.st_ino == st->st_ino;
    }
    if (S_ISLNK(st->st_mode)) {
        char target[PATH_MAX + 1], had[PATH_MAX + 1];
        ssize_t n = readlink(from.fileSystemRepresentation, target, PATH_MAX);
        if (n < 0) return NO;
        target[n] = 0;
        if (symlink(target, to.fileSystemRepresentation) == 0) return YES;
        ssize_t m = errno == EEXIST ? readlink(to.fileSystemRepresentation, had, PATH_MAX) : -1;
        return m == n && memcmp(had, target, (size_t)n) == 0;
    }
    int in = open(from.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (in < 0) return NO;
    struct stat now;
    BOOL ok = NO;
    if (fstat(in, &now) == 0 && S_ISREG(now.st_mode)) {
        // O_EXCL, never a truncating open: a name already there, such as .ENV beside .env on a disk that folds case or a hard
        // link this save just made, is refused and skipped, never written over, issue #305.
        int out = open(to.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (out >= 0) { ok = fcopyfile(in, out, NULL, COPYFILE_ALL) == 0; if (close(out)) ok = NO; }
    }
    close(in);
    return ok;
}

/// A folder entry by entry, when it holds a pipe, a socket or a device or its whole copy failed, issue #97: each plain
/// file and symlink by itself, so they are saved, and what is not saved is named in skipped by its own path.
static void RecoverEach(NSString *src, NSString *dst, NSString *rel, NSMutableArray *saved, NSMutableArray *skipped, BOOL hold) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!MMMakeFolders(dst)) { [skipped addObject:rel]; return; }
    NSDirectoryEnumerator *e = [fm enumeratorAtPath:src];
    if (!e) { [skipped addObject:rel]; return; }
    for (NSString *sub in e) @autoreleasepool {
        NSString *from = [src stringByAppendingPathComponent:sub], *to = [dst stringByAppendingPathComponent:sub];
        NSString *name = [rel stringByAppendingPathComponent:sub];
        struct stat st;
        if (lstat(from.fileSystemRepresentation, &st) != 0) { [skipped addObject:name]; continue; }
        if (S_ISDIR(st.st_mode)) {
            if (!MMMakeFolders(to)) { [skipped addObject:name]; [e skipDescendants]; }
            continue;
        }
        if ((S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) && RecoverOne(from, to, &st, hold)) [saved addObject:name];
        else [skipped addObject:name];
    }
}

- (NSString *)recover:(NSArray<NSString *> *)files from:(NSString *)root record:(MMUndoRecord *)record error:(NSString **)error {
    return [self recover:files from:root restoreTo:root hold:NO record:record error:error];
}

- (NSString *)recover:(NSArray<NSString *> *)files from:(NSString *)root restoreTo:(NSString *)original
               record:(MMUndoRecord *)record error:(NSString **)error {
    return [self recover:files from:root restoreTo:original hold:YES record:record error:error];
}

/// With hold, each plain file is linked in where the volume allows, RecoverOne, and a folder is saved entry by entry.
- (NSString *)recover:(NSArray<NSString *> *)files from:(NSString *)root restoreTo:(NSString *)original hold:(BOOL)hold
               record:(MMUndoRecord *)record error:(NSString **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!MMLegacyEffectsAllowed()) { if (error) *error = MMM0ReadOnlyReason; return nil; }
    NSString *dir = [[MMExpertDir(record.expert ?: @"core") stringByAppendingPathComponent:@"recovery"] stringByAppendingPathComponent:record.rid];
    if (!MMMakeFolders(dir)) {
        if (error) *error = @"the recovery folder could not be made";
        return nil;
    }
    NSMutableArray *saved = [NSMutableArray new], *skipped = [NSMutableArray new];
    for (NSString *rel in files) {
        if (!rel.length || [rel hasPrefix:@"/"] || [rel.pathComponents containsObject:@".."]) { [skipped addObject:rel ?: @""]; continue; }
        NSString *src = [root stringByAppendingPathComponent:rel];
        BOOL isDir = NO, odd = NO;
        if (![fm fileExistsAtPath:src isDirectory:&isDir]) { [skipped addObject:rel]; continue; }
        if (isDir) {
            NSDirectoryEnumerator *e = [fm enumeratorAtPath:src];
            while ([e nextObject]) {
                NSString *type = e.fileAttributes.fileType;
                odd = odd || !([type isEqualToString:NSFileTypeRegular] || [type isEqualToString:NSFileTypeDirectory] || [type isEqualToString:NSFileTypeSymbolicLink]);
            }
        }
        NSString *to = [dir stringByAppendingPathComponent:rel];
        MMMakeFolders(to.stringByDeletingLastPathComponent);
        struct stat own;
        BOOL there = lstat(src.fileSystemRepresentation, &own) == 0, folder = there && S_ISDIR(own.st_mode);
        if (hold && there && S_ISREG(own.st_mode)) {
            if (RecoverOne(src, to, &own, YES)) [saved addObject:rel];
            else [skipped addObject:rel];
        } else if (hold && folder) RecoverEach(src, to, rel, saved, skipped, YES);
        else if (!odd && [fm copyItemAtPath:src toPath:to error:nil]) [saved addObject:rel];
        else if (folder) RecoverEach(src, to, rel, saved, skipped, NO);
        else [skipped addObject:rel];
    }
    [self note:record payload:@{@"recovery": @{@"dir": dir, @"root": original ?: @"", @"saved": saved, @"skipped": skipped}}];
    return dir;
}

- (NSString *)bundle:(NSString *)worktree record:(MMUndoRecord *)record error:(NSString **)error {
    NSString *common = nil, *head = nil, *branch = nil, *count = nil, *out = nil;
    if (GitLine(worktree, @[@"rev-parse", @"--path-format=absolute", @"--git-common-dir"], &common) != 0 || !common.isAbsolutePath) {
        if (error) *error = @"not a git worktree";
        return nil;
    }
    NSString *repo = [common.lastPathComponent isEqualToString:@".git"] ? common.stringByDeletingLastPathComponent : common;
    if (GitLine(worktree, @[@"rev-parse", @"--verify", @"HEAD^{commit}"], &head) != 0 ||
        (head.length != 40 && head.length != 64) ||
        [head rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location != NSNotFound) {
        if (error) *error = @"its HEAD could not be read";
        return nil;
    }
    int branchStatus = GitLine(worktree, @[@"symbolic-ref", @"--quiet", @"HEAD"], &branch);
    if (branchStatus != 1 && (branchStatus != 0 || ![branch hasPrefix:@"refs/heads/"] || branch.length <= 11)) {
        if (error) *error = @"its branch could not be read";
        return nil;
    }
    branch = branchStatus == 0 ? [branch substringFromIndex:11] : @"";
    NSNumber *commits = RunGit(worktree, @[@"rev-list", @"--count", head, @"--not", @"--remotes"], nil, YES, &count) == 0
        ? MMGitParseCount(count) : nil;
    if (!commits) {
        if (error) *error = @"its commits could not be counted";
        return nil;
    }
    NSDictionary *snapshot = @{@"repo": repo, @"worktree": worktree, @"head": head, @"branch": branch ?: @""};
    if (commits.unsignedLongLongValue == 0) {
        [self note:record payload:@{@"worktree": snapshot}];
        if (error) *error = @"every commit is on a remote, so no bundle is needed";
        return nil;
    }
    NSString *dir = [MMExpertDir(record.expert ?: @"core") stringByAppendingPathComponent:@"bundles"];
    MMMakeFolders(dir);
    NSString *path = [dir stringByAppendingPathComponent:[record.rid stringByAppendingPathExtension:@"bundle"]];
    if (Git(worktree, @[@"bundle", @"create", path, @"HEAD", @"--not", @"--remotes"], &out) != 0) {
        if (error) *error = [@"git bundle create failed: " stringByAppendingString:Tail(out, 300)];
        return nil;
    }
    if (Git(worktree, @[@"bundle", @"verify", path], &out) != 0) {
        if (error) *error = [@"git bundle verify failed: " stringByAppendingString:Tail(out, 300)];
        return nil;
    }
    if (GitLine(worktree, @[@"bundle", @"list-heads", path, @"HEAD"], &out) != 0 ||
        ![out isEqualToString:[head stringByAppendingString:@" HEAD"]]) {
        if (error) *error = @"its HEAD changed while the bundle was taken";
        return nil;
    }
    NSMutableDictionary *b = [snapshot mutableCopy];
    b[@"path"] = path;
    b[@"commits"] = commits;
    [self note:record payload:@{@"bundle": b}];
    return path;
}

#pragma mark Restore

#if defined(MM_TESTS) || defined(MM_RESTART_TESTS)
static NSTimeInterval gRestartTestTimeout = 30;
static dispatch_block_t gRestartBeforeRelease;
void MMSetRestartTestTimeout(NSTimeInterval seconds) { gRestartTestTimeout = seconds; }
void MMSetRestartBeforeReleaseForTest(dispatch_block_t block) { gRestartBeforeRelease = [block copy]; }
#endif

static void ReapRestartLauncher(pid_t pid) {
    dispatch_source_t exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT,
                                                    dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    void (^reap)(void) = ^{
        pid_t result;
        do { result = waitpid(pid, NULL, WNOHANG); } while (result < 0 && errno == EINTR);
        if (result != 0) dispatch_source_cancel(exit);
    };
    dispatch_source_set_event_handler(exit, reap);
    dispatch_source_set_registration_handler(exit, reap);  // also catch a launcher that exited before registration
    dispatch_activate(exit);
}

static int SpawnRestart(NSString *command, NSString *cwd, NSDictionary *env, int logFD, int gate, pid_t *pid) {
    BOOL login = !env[@"PATH"];
    const char *shell = login ? "/bin/zsh" : "/bin/sh";
    char *option = login ? "-lc" : "-c";
    char *args[] = {(char *)shell, option, (char *)command.UTF8String, NULL};
    char *gated[] = {"/bin/sh", "-c", "IFS= read -r ready && [ \"$ready\" = go ] && exec \"$@\" </dev/null",
                     "minmacs-restart", (char *)shell, option, (char *)command.UTF8String, NULL};
    NSMutableDictionary *merged = [NSProcessInfo.processInfo.environment mutableCopy];
    [merged addEntriesFromDictionary:env ?: @{}];
    // Keep the strings alive while posix_spawn reads their UTF-8 representations.
    __attribute__((objc_precise_lifetime)) NSMutableArray<NSString *> *entries = [NSMutableArray new];
    NSMutableData *environment = [NSMutableData dataWithLength:(merged.count + 1) * sizeof(char *)];
    char **values = environment.mutableBytes;
    for (NSString *key in merged) {
        NSString *entry = [NSString stringWithFormat:@"%@=%@", key, merged[key]];
        values[entries.count] = (char *)entry.UTF8String;
        [entries addObject:entry];
    }

    posix_spawnattr_t attr;
    posix_spawn_file_actions_t files;
    int error = posix_spawnattr_init(&attr);
    if (error) return error;
    error = posix_spawn_file_actions_init(&files);
    if (error) { posix_spawnattr_destroy(&attr); return error; }
    // Starting a private session creates a process group with the launcher's pid and keeps outsiders from joining it.
    // The server starts with no signal blocked and every signal at its default action, as NSTask started it before.
    // Restore runs on a dispatch worker thread, which blocks SIGTERM, SIGCHLD and the other asynchronous signals. A
    // mask passes through posix_spawn and exec, so a server started with it never ended on the SIGTERM of a later Stop.
    sigset_t none, all;
    sigemptyset(&none);
    sigfillset(&all);
    error = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT |
                                               POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    if (!error) error = posix_spawnattr_setsigmask(&attr, &none);
    if (!error) error = posix_spawnattr_setsigdefault(&attr, &all);
    // addchdir without the suffix was introduced in macOS 26. MinMacs also runs on 14 and 15.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (!error && cwd.length) error = posix_spawn_file_actions_addchdir_np(&files, cwd.fileSystemRepresentation);
#pragma clang diagnostic pop
    // Pass the verified log descriptor to the child before replacing stdin, in case stdin was closed.
    if (!error) error = posix_spawn_file_actions_adddup2(&files, logFD, STDOUT_FILENO);
    if (!error) error = posix_spawn_file_actions_adddup2(&files, STDOUT_FILENO, STDERR_FILENO);
    if (!error && gate >= 0) error = posix_spawn_file_actions_adddup2(&files, gate, STDIN_FILENO);
    if (!error && gate < 0) error = posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (!error) error = posix_spawn(pid, gate >= 0 ? "/bin/sh" : shell, &files, &attr, gate >= 0 ? gated : args, values);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attr);
    if (!error) ReapRestartLauncher(*pid);
    return error;
}

/// Starts a stopped process again with its recorded command. With PATH in the recorded env it runs through /bin/sh,
/// else through a login zsh, so PATH matches the person's terminal, as LocoHost's Restart does.
- (NSString *)launchRestart:(NSString *)cmd options:(NSDictionary *)r gate:(int)gate group:(pid_t *)group {
    NSString *dir = MMExpertDir(@"core");
    NSString *log = [dir stringByAppendingPathComponent:@"restart.log"];
    int fd = MMOpenOwnPlainForAppend(log);
    if (fd < 0) return [NSString stringWithFormat:@"could not open restart.log: %s", strerror(errno)];
    dprintf(fd, "\n%s $ %s\n", NSDate.date.description.UTF8String, cmd.UTF8String);
    int error = SpawnRestart(cmd, MMRecordString(r, @"cwd"), MMRecordDict(r, @"env"), fd, gate, group);
    close(fd);
    return error ? [NSString stringWithFormat:@"the restart command would not start: %s", strerror(error)] : nil;
}

static NSTimeInterval RestartTimeout(void) {
#if defined(MM_TESTS) || defined(MM_RESTART_TESTS)
    return gRestartTestTimeout;
#else
    return kRestartTimeout;
#endif
}

static NSTimeInterval RestartReservationUntil(NSDictionary *attempt) {
    return MMRecordNumber(attempt, @"deadline").doubleValue + 30;
}

static NSArray<NSNumber *> *RestartPorts(NSInteger port, NSArray<NSDictionary *> *endpoints) {
    NSMutableOrderedSet<NSNumber *> *ports = [NSMutableOrderedSet new];
    if (port < 0 || port > UINT16_MAX) return nil;
    if (port) [ports addObject:@(port)];
    for (NSDictionary *endpoint in endpoints) {
        NSInteger family = MMRecordNumber(endpoint, @"family").integerValue;
        NSString *address = MMRecordString(endpoint, @"address");
        NSNumber *number = MMRecordNumber(endpoint, @"port");
        struct in6_addr bytes;
        if ((family != AF_INET && family != AF_INET6) || !address.length || !inet_pton((int)family, address.UTF8String, &bytes) ||
            number.integerValue < 1 || number.integerValue > UINT16_MAX || number.doubleValue != number.integerValue) return nil;
        [ports addObject:number];
    }
    return ports.array;
}

static NSNumber *RestartGroup(NSDictionary *attempt) {
    if (!attempt) return nil;
    NSNumber *group = MMRecordNumber(attempt, @"group");
    NSTimeInterval deadline = MMRecordNumber(attempt, @"deadline").doubleValue;
    if (group.integerValue <= 1 || group.integerValue > INT_MAX || group.doubleValue != group.integerValue ||
        MMRecordNumber(attempt, @"start").longLongValue <= 0 || !MMRecordString(attempt, @"token").length ||
        !(deadline > 0 && deadline <= RestartClock() + kRestartTimeout)) return nil;
    NSString *boot = RestartBootSession();
    return [boot isEqualToString:MMRecordString(attempt, @"boot")] ? group : nil;
}

// A listener counts only when no other socket holds a more specific address that its clients would reach instead.
static pid_t ProbeRestart(NSDictionary *attempt, BOOL *running, NSString **foreign) {
    *running = NO;
    NSNumber *group = RestartGroup(attempt);
    if (!group) return 0;
    NSNumber *port = MMRecordNumber(attempt, @"port");
    NSArray *endpoints = MMRecordList(attempt, @"endpoints");
    if (!port || port.doubleValue != port.integerValue ||
        ![attempt[@"endpoints"] isKindOfClass:NSArray.class] || endpoints.count != [attempt[@"endpoints"] count] ||
        !RestartPorts(port.integerValue, endpoints).count) return 0;
    NSArray<NSDictionary *> *owned = nil;
    pid_t pid = MMProcessGroupTCPListener(group.intValue, MMRecordNumber(attempt, @"start").unsignedLongLongValue,
                                          MMRecordString(attempt, @"token"), port.unsignedShortValue, endpoints, running, &owned);
    if (!pid) return 0;
    NSString *other = MMTCPForeignListener(port.unsignedShortValue, owned, !endpoints.count);
    if (foreign) *foreign = other;
    return other ? 0 : pid;
}

static pid_t WaitForRestart(NSDictionary *attempt, NSTimeInterval until, BOOL *running, NSString **foreign) {
    NSTimeInterval deadline = MIN(until, MMRecordNumber(attempt, @"deadline").doubleValue);
    // The foreign address is held strongly outside the pool, so draining the pool cannot free what the caller reads.
    NSString *found = nil;
    pid_t pid = 0;
    for (;;) {
        BOOL done;
        @autoreleasepool {
            NSString *probed = nil;
            pid = ProbeRestart(attempt, running, &probed);
            found = probed;
            done = pid || !*running || RestartClock() >= deadline;
        }
        if (done) break;
        usleep(100000);
    }
    if (foreign) *foreign = found;
    return pid;
}

- (BOOL)writeRestartAttempt:(NSDictionary *)attempt problem:(NSString *)problem record:(MMUndoRecord *)record {
    NSDictionary *old = record.payload;
    NSMutableDictionary *payload = [old mutableCopy];
    payload[@"restartAttempt"] = attempt;
    payload[@"restartProblem"] = problem;
    record.payload = payload;
    if ([self write:record]) return YES;
    record.payload = old;
    return NO;
}

- (NSString *)startRestart:(MMUndoRecord *)record command:(NSString *)command options:(NSDictionary *)restart
                 endpoints:(NSArray<NSDictionary *> *)endpoints deadline:(NSTimeInterval)deadline pid:(pid_t *)pid {
    NSString *boot = RestartBootSession();
    if (!boot.length) return @"the current boot session could not be read";
    int gate[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, gate) != 0) return @"could not prepare the restart command";
    int input = fcntl(gate[0], F_DUPFD_CLOEXEC, 3);
    close(gate[0]);
    if (input < 0 || fcntl(gate[1], F_SETFD, FD_CLOEXEC) != 0 || fcntl(gate[1], F_SETNOSIGPIPE, 1) != 0) {
        if (input >= 0) close(input);
        close(gate[1]);
        return @"could not prepare the restart command";
    }

    NSString *token = NSUUID.UUID.UUIDString;
    NSMutableDictionary *options = [restart mutableCopy];
    NSMutableDictionary *env = [MMRecordDict(restart, @"env") mutableCopy] ?: [NSMutableDictionary new];
    env[MMRestartTokenEnv] = token;
    options[@"env"] = env;
    @try {
        NSString *problem = [self launchRestart:command options:options gate:input group:pid];
        close(input);
        input = -1;
        if (problem) return problem;
        uint64_t start = MMRestartGroupStart(*pid);
        if (!start) return @"the restart command's identity could not be read";
        NSDictionary *attempt = @{@"boot": boot, @"group": @(*pid), @"start": @(start), @"token": token,
                                  @"port": @(record.restartPort), @"endpoints": endpoints, @"deadline": @(deadline)};
        if (![self writeRestartAttempt:attempt problem:nil record:record]) return @"could not save the restart attempt";
        // The private launcher only runs its command after the commit. A stop before then closes the gate at EOF.
#if defined(MM_TESTS) || defined(MM_RESTART_TESTS)
        if (gRestartBeforeRelease) gRestartBeforeRelease();
#endif
        return write(gate[1], "go\n", 3) == 3 ? nil : @"could not release the restart command";
    } @finally {
        if (input >= 0) close(input);
        close(gate[1]);
    }
}

static NSArray<MMUndoRecord *> *RestartRecords(void) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMLogEntry *entry in [MMLog.shared latest:kTable holding:@"\"restartAttempt\""]) {
        MMUndoRecord *record = [MMUndoRecord fromBody:entry.body];
        if (record.state == MMUndoDone && MMRecordHas(record.payload, @"restartAttempt")) [out addObject:record];
    }
    return out;
}

- (NSString *)restart:(MMUndoRecord *)record resumeOnly:(BOOL)resume pid:(pid_t *)pid {
    NSDictionary *restart = MMRecordDict(record.payload, @"restart");
    NSString *command = MMRecordString(restart, @"command");
    if (!command.length) return @"the record has no restart command";
    NSInteger port = record.restartPort;
    NSArray<NSDictionary *> *endpoints = MMRecordList(restart, @"endpoints") ?: @[];
    id saved = restart[@"endpoints"];
    if (saved && (![saved isKindOfClass:NSArray.class] || !endpoints.count || endpoints.count != [saved count]))
        return @"the record's restart endpoints are damaged";
    NSArray<NSNumber *> *ports = RestartPorts(port, endpoints);
    if (!ports) return @"the record's restart endpoints are damaged";
    if (!ports.count) return resume ? @"the record has no listener to verify" : [self launchRestart:command options:restart gate:-1 group:pid];

    NSTimeInterval timeout = RestartTimeout();
    NSTimeInterval deadline = RestartClock() + timeout;
    NSDictionary *attempt = MMRecordDict(record.payload, @"restartAttempt");
    if (resume && !RestartGroup(attempt)) return @"the saved restart attempt has expired";
    if (attempt && (![MMRecordNumber(attempt, @"port") isEqual:@(port)] || ![MMRecordList(attempt, @"endpoints") isEqual:endpoints])) {
        BOOL running;
        ProbeRestart(attempt, &running, NULL);
        if (running || resume) return @"the saved restart attempt has different endpoints";
        attempt = nil;
    } else if (attempt && !resume) {
        BOOL running;
        *pid = ProbeRestart(attempt, &running, NULL);
        if (*pid) return nil;
        if (!running) attempt = nil;
    }

    while (!attempt && !resume) {
        NSDictionary *other = nil;
        NSNumber *sharedPort = nil;
        NSString *blockingRID = nil;
        @synchronized (self) {
            // The check, spawn and committed reservation are one step for all records with an overlapping port.
            for (MMUndoRecord *candidate in RestartRecords()) {
                if ([candidate.rid isEqualToString:record.rid]) continue;
                NSDictionary *savedAttempt = MMRecordDict(candidate.payload, @"restartAttempt");
                if (RestartClock() >= RestartReservationUntil(savedAttempt)) continue;
                NSArray *held = RestartPorts(MMRecordNumber(savedAttempt, @"port").integerValue, MMRecordList(savedAttempt, @"endpoints"));
                for (NSNumber *required in ports) {
                    if (![held containsObject:required]) continue;
                    BOOL running;
                    ProbeRestart(savedAttempt, &running, NULL);
                    if (!running) break;
                    sharedPort = required;
                    other = savedAttempt;
                    blockingRID = candidate.rid;
                    break;
                }
                if (other) break;
            }
            if (!other) {
                for (NSNumber *required in ports)
                    if (!MMTCPPortAvailable(required.integerValue, YES)) return [NSString stringWithFormat:@":%@ is already taken", required];
                deadline = RestartClock() + timeout;
                pid_t group = 0;
                NSString *problem = [self startRestart:record command:command options:restart endpoints:endpoints deadline:deadline pid:&group];
                if (problem) return problem;
                attempt = MMRecordDict(record.payload, @"restartAttempt");
            }
        }
        if (other) {
            BOOL running;
            NSString *owner = [NSString stringWithFormat:@"record %@ (process group %@)", blockingRID, MMRecordNumber(other, @"group")];
            if (WaitForRestart(other, deadline, &running, NULL))
                return [NSString stringWithFormat:@":%@ is already taken by %@", sharedPort, owner];
            if (running && RestartClock() < RestartReservationUntil(other))
                return [NSString stringWithFormat:@"another restart is still running for :%@ from %@", sharedPort, owner];
            if (RestartClock() >= deadline)
                return [NSString stringWithFormat:@"timed out waiting for :%@ held by %@", sharedPort, owner];
        }
    }
    if (!attempt) return @"there is no restart attempt to resume";

    BOOL running;
    NSString *foreign = nil;
    *pid = WaitForRestart(attempt, deadline, &running, &foreign);
    if (*pid) return nil;
    if (!running) {
        // A server that the command hands to a service manager does not carry the launch's token, so it is never this Undo's.
        NSString *problem = [NSString stringWithFormat:@"the restart command exited before listening on :%@; see restart.log. "
                             "Undo confirms only a server that the command starts itself, also through setsid, "
                             "not one a service manager starts for it", ports.firstObject];
        @synchronized (self) { [self writeRestartAttempt:nil problem:problem record:record]; }
        return problem;
    }
    // Retain the identity so this record can adopt a late listener. Other records stop waiting for this
    // reservation after its grace period and still do the fresh port occupancy check.
    if (foreign)
        return [NSString stringWithFormat:@"the restarted server listens on :%@, but another process holds %@, so its clients "
                         "would not reach it. Stop that process and Undo again", ports.firstObject, foreign];
    return [NSString stringWithFormat:@"the restart command did not restore its listeners on :%@ within %.0f seconds; see restart.log", ports.firstObject, timeout];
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

/// Why the "trashed" entry x of record r may not be moved back, or nil. Something must wait at its "to", directly in a
/// Trash, MMPathLiesInTrash, and the entry must say which file it is, so a file the person trashed is never taken for
/// it. The record is a claim, and anyone who can read the Trash can give a file's true inode, issue #74: MinMacs's own
/// list of what r sent there must name the entry too, MMRemovalTrashListWhyNot.
static NSString *TrashedWhyNot(MMUndoRecord *r, NSDictionary *x) {
    NSString *to = MMRecordString(x, @"to");
    struct stat st;
    if (!to.length || lstat(to.fileSystemRepresentation, &st) != 0) return nil;   // nothing waits there, so nothing moves
    BOOL test = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length > 0;
    // By its folder's real path and its own name, so an item its owner may not open is named too.
    NSString *folder = MMRemovalRealPath([to.stringByDeletingLastPathComponent stringByAppendingString:@"/."]);
    NSString *real = [folder stringByAppendingPathComponent:to.lastPathComponent];
    if (!real || !MMPathLiesInTrash(real, MMRemovalRealPath(NSHomeDirectory()), getuid(), test ? (MMRemovalRealPath(MMTrashFolder() ?: @"") ?: @"") : nil))
        return @"it does not lie in the Trash";
    if (MMFileIsEntry(to, x) < 0) return @"the record does not say which file it is, so MinMacs does not move it";
    return MMRemovalTrashListWhyNot(r.rid, x);
}

/// What restore and moveBackOnly would refuse to move back for r, in words, or nil: each "trashed" entry asked of
/// TrashedWhyNot and each "staged" one of MMRemovalStagedEntryWhyNot. An entry that is refused stays where it is.
- (NSString *)refusedOf:(MMUndoRecord *)r {
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    for (NSDictionary *x in MMRecordList(r.payload, @"trashed")) {
        NSString *why = TrashedWhyNot(r, x);
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(x, @"to") ?: @"one item", why]];
    }
    for (NSDictionary *x in MMRecordList(r.payload, @"staged")) {
        NSString *why = MMRemovalStagedEntryWhyNot(r, x);
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(x, @"to") ?: @"one item", why]];
    }
    NSDictionary *held = MMRecordDict(r.payload, @"held");
    if (held) {
        NSString *why = HeldWhyNot(r, held);
        if (why) [problems addObject:[NSString stringWithFormat:@"%@ stays where it is: %@", MMRecordString(held, @"to") ?: @"the folder", why]];
    }
    return problems.count ? [problems componentsJoinedByString:@"; "] : nil;
}

/// Asks no of each entry, and moves back only those it has nothing against. One it refuses stays where it is and is
/// reported with why, so a record never moves a file that MinMacs did not move away itself.
- (NSString *)moveBack:(NSArray<NSDictionary *> *)items from:(NSString *)place unless:(NSString *(^)(NSDictionary *entry))no {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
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

/// YES when the file x names is at from and no longer at to. A refused look at to says nothing of what lies there. A file
/// with one name, or a folder, that is at from can still not be there. One with a second name, a hard link, can.
static BOOL BackAlready(NSString *from, NSString *to, NSDictionary *x) {
    struct stat st;
    if (MMFileIsEntry(from, x) != 1 || lstat(to.fileSystemRepresentation, &st) == 0) return NO;
    if (errno == ENOENT || errno == ENOTDIR) return YES;
    return lstat(from.fileSystemRepresentation, &st) == 0 && (S_ISDIR(st.st_mode) || st.st_nlink < 2);
}

/// Back from the Trash: only what lies in a Trash now, is the file the entry names, and MinMacs's own list says r sent
/// there. What is back at its old path is taken out of that list, so a record written again never takes the same file
/// out of the Trash a second time.
- (NSString *)untrash:(NSArray<NSDictionary *> *)items of:(MMUndoRecord *)r {
    NSString *problem = [self moveBack:items from:@"the Trash" unless:^NSString *(NSDictionary *x) { return TrashedWhyNot(r, x); }];
    for (NSDictionary *x in items) {
        NSString *from = MMRecordString(x, @"from"), *to = MMRecordString(x, @"to");
        if (from.length && to.length && BackAlready(from, to, x)) MMRemovalTrashListDrop(r.rid, from, to);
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
///   the look at to is refused .................... reported with to, never called gone
/// An entry that does not say which file, as one written before that was kept, is moved when something waits at to
/// and from is free, and is never taken to be back. "Is it there" is always lstat, never a check that follows links:
/// a relative symlink points nowhere while it waits, and is still there. items come from MMRecordList.
/// Returns nil when every item is back, else what is not, in words.
- (NSString *)moveBack:(NSArray<NSDictionary *> *)items from:(NSString *)place {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    for (NSDictionary *i in items.reverseObjectEnumerator) {
        NSString *from = MMRecordString(i, @"from"), *to = MMRecordString(i, @"to");
        if (!from.length || !to.length) { [problems addObject:@"the record does not say where one item was"]; continue; }
        struct stat st;
        BOOL there = lstat(to.fileSystemRepresentation, &st) == 0, refused = !there && LookRefused(errno), taken = lstat(from.fileSystemRepresentation, &st) == 0;
        BOOL unread = NO;
        if (there && MMFileIsEntryCheck(to, i, &unread) == 0) {
            [problems addObject:unread ? [NSString stringWithFormat:@"%@ holds a file at %@ that MinMacs cannot tell is the one it put there, since its volume's UUID cannot be read now, so it stays", place, to]
                                       : [NSString stringWithFormat:@"%@ holds another file at %@, not the one MinMacs put there, so it stays", place, to]];
            continue;
        }
        if (!there && BackAlready(from, to, i)) continue;   // from a put-back that stopped after this one
        if (refused) {
            [problems addObject:[place isEqualToString:@"the Trash"] ? [NSString stringWithFormat:@"%@ went to %@: %@", from.lastPathComponent, to, kTrashRefused]
                                                                     : [NSString stringWithFormat:@"%@ went to %@, where MinMacs may not look now", from.lastPathComponent, to]];
            continue;
        }
        if (!there) {
            [problems addObject:taken ? [NSString stringWithFormat:@"%@ no longer holds %@, and something else sits at %@", place, from.lastPathComponent, from]
                                      : [NSString stringWithFormat:@"%@ no longer holds %@", place, from.lastPathComponent]];
            continue;
        }
        if (taken) { [problems addObject:[NSString stringWithFormat:@"something already exists at %@, so %@ waits at %@", from, from.lastPathComponent, to]]; continue; }
        // Issue #179: a folder above from that is gone is made again with its owner's rwx, whatever the umask. One
        // that is there is left as it is.
        MMMakeFolders(from.stringByDeletingLastPathComponent);
        // One rename that never writes over what came to from meanwhile. A volume that has no such rename, and a move to
        // another volume, take Foundation's.
        if (renamex_np(to.fileSystemRepresentation, from.fileSystemRepresentation, RENAME_EXCL) == 0) continue;
        int err = errno;
        NSError *e = nil;
        if ((err == EXDEV || err == ENOTSUP || err == EINVAL) && [fm moveItemAtPath:to toPath:from error:&e]) continue;
        [problems addObject:[NSString stringWithFormat:@"%@ could not leave %@, and waits at %@: %@", from.lastPathComponent, place, to, e.localizedDescription ?: @(strerror(err))]];
    }
    return problems.count ? [problems componentsJoinedByString:@"; "] : nil;
}

// The recovery folder and the checkout must share a volume. A hard link keeps the actual inode alive while Git
// unlinks the checkout name. The file can still receive writes through a descriptor already open before removal.
static NSString *TrackedRecoveryDir(MMUndoRecord *record) {
    NSString *dir = [MMExpertDir(@"workforest") stringByAppendingPathComponent:@"recovery"];
    return [dir stringByAppendingPathComponent:[record.rid stringByAppendingString:@".tracked"]];
}

static BOOL PlainRelativePath(NSString *rel) {
    return rel.length && !rel.isAbsolutePath && ![rel.pathComponents containsObject:@".."] &&
           ![rel.pathComponents containsObject:@"."] && ![rel.pathComponents.firstObject.lowercaseString isEqualToString:@".git"];
}

- (BOOL)linkTracked:(NSArray<NSString *> *)files from:(NSString *)root record:(MMUndoRecord *)record {
    if (!files.count) return YES;
    NSString *dir = TrackedRecoveryDir(record);
    NSFileManager *fm = NSFileManager.defaultManager;
    // Each folder made here asks for 0700 itself, which Foundation sets after the mkdir, so an inherited umask such as
    // 0177 cannot leave it 0600 and refuse the link() below, issue #179. Folders that are there already stay as they are.
    // The record's own folder must still be new: with no intermediates a folder that is there already is refused, as
    // mkdir refused it.
    if (![fm createDirectoryAtPath:dir.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil] ||
        ![fm createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions: @0700} error:nil]) return NO;
    for (NSString *rel in files) {
        if (!PlainRelativePath(rel)) return NO;
        NSString *src = [root stringByAppendingPathComponent:rel], *dst = [dir stringByAppendingPathComponent:rel];
        struct stat before, after;
        if (lstat(src.fileSystemRepresentation, &before) != 0 || !S_ISREG(before.st_mode) ||
            ![fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil] ||
            link(src.fileSystemRepresentation, dst.fileSystemRepresentation) != 0 ||
            lstat(dst.fileSystemRepresentation, &after) != 0 || !S_ISREG(after.st_mode) || before.st_ino != after.st_ino)
            return NO;
    }
    [self note:record payload:@{@"trackedRecovery": files}];
    return YES;
}

static NSString *CheckoutWithTrackedRecovery(NSString *path, NSString *head, MMUndoRecord *record) {
    // Populate the index from the pinned commit. Check out only paths that have no original inode in recovery.
    if (Git(path, @[@"read-tree", head], nil) != 0) return @"the checkout index could not be restored";
    NSString *nul = [NSString stringWithFormat:@"%C", (unichar)0];
    NSString *paths = nil;
    if (RunGit(path, @[@"ls-files", @"-z"], nil, YES, &paths) != 0 || (paths.length && ![paths hasSuffix:nul]))
        return @"the checkout index could not be read";
    NSArray<NSString *> *saved = MMRecordStrings(record.payload, @"trackedRecovery");
    NSMutableSet *remaining = [NSMutableSet setWithArray:saved];
    NSMutableString *others = [NSMutableString new];
    NSString *dir = TrackedRecoveryDir(record);
    for (NSString *rel in [paths componentsSeparatedByString:nul]) {
        if (!rel.length) continue;
        if (!PlainRelativePath(rel)) return @"the checkout index contains an invalid path";
        if (![remaining containsObject:rel]) { [others appendFormat:@"%@%@", rel, nul]; continue; }
        NSString *src = [dir stringByAppendingPathComponent:rel], *dst = [path stringByAppendingPathComponent:rel];
        struct stat st;
        // A folder made here for a file from recovery is in the person's worktree, so it gets the mode the umask gives,
        // 0755 under the usual 022, as Git's checkout would, plus its owner's rwx: a umask such as 0177 then leaves it
        // 0700, not 0600, and the link() below goes through, issue #179. Folders Git made, and the worktree itself,
        // keep the modes Git gave them.
        if (lstat(src.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode) ||
            !MMMakeFolders(dst.stringByDeletingLastPathComponent) ||
            link(src.fileSystemRepresentation, dst.fileSystemRepresentation) != 0)
            return @"a tracked file could not be restored from recovery";
        [remaining removeObject:rel];
    }
    if (remaining.count) return @"the tracked recovery files did not match the recorded commit";
    if (others.length && RunGit(path, @[@"checkout-index", @"--stdin", @"-z"],
                                [others dataUsingEncoding:NSUTF8StringEncoding], NO, NULL) != 0)
        return @"the other tracked files could not be checked out";
    return nil;
}

/// Recreates a worktree at its commit, as WFRestore does. The commit comes from the bundle when the repo lost it.
- (NSString *)unbundle:(NSDictionary *)b record:(MMUndoRecord *)record {
    NSString *repo = MMRecordString(b, @"repo"), *path = MMRecordString(b, @"worktree"), *head = MMRecordString(b, @"head"), *bundle = MMRecordString(b, @"path");
    if (!repo.length || !path.length || !head.length) return @"the record does not say which worktree it was";
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) return @"something already exists at that path";
    NSString *out = nil;
    // The bundle is needed only when the repo lost the commit. A worktree whose commits are all on a remote has none.
    if (Git(repo, @[@"cat-file", @"-e", [head stringByAppendingString:@"^{commit}"]], nil) != 0) {
        if (!bundle.length || ![NSFileManager.defaultManager fileExistsAtPath:bundle])
            return bundle.length ? @"the bundle is missing" : @"the commit is gone from the repo, and no bundle was taken";
        if (Git(repo, @[@"fetch", @"--no-tags", bundle, @"HEAD"], &out) != 0)
            return [@"the commits could not be read back from the bundle: " stringByAppendingString:Tail(out, 300)];
    }
    BOOL raw = MMRecordStrings(record.payload, @"trackedRecovery").count > 0;
    NSMutableArray *args = [@[@"worktree", @"add"] mutableCopy];
    if (raw) [args addObject:@"--no-checkout"];
    // A branch can move while Git checks out files or be in use by another worktree.
    NSArray *detached = [args arrayByAddingObjectsFromArray:@[@"--detach", path, head]];
    if (Git(repo, detached, &out) != 0) return [@"git worktree add failed: " stringByAppendingString:Tail(out, 300)];
    return raw ? CheckoutWithTrackedRecovery(path, head, record) : nil;
}

- (NSString *)unrecover:(NSDictionary *)r {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = MMRecordString(r, @"dir"), *root = MMRecordString(r, @"root");
    if (!dir.length || !root.length) return @"the record does not say where its saved files are";
    NSMutableArray *missed = [NSMutableArray new];
    for (NSString *rel in MMRecordStrings(r, @"saved")) {
        NSString *to = [root stringByAppendingPathComponent:rel];
        if ([fm fileExistsAtPath:to]) continue;   // never write over what is there now
        MMMakeFolders(to.stringByDeletingLastPathComponent);   // issue #179, as -moveBack:from: does
        if (![fm copyItemAtPath:[dir stringByAppendingPathComponent:rel] toPath:to error:nil]) [missed addObject:rel];
    }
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

/// A failed restore may have made undoAsked the latest row. Read the saved URLs only for another restore.
static id MMSafariURLsForRestore(MMUndoRecord *record) {
    for (MMLogEntry *entry in [MMLog.shared history:record.rid].reverseObjectEnumerator) {
        if (![entry.table isEqualToString:kTable] || ![entry.state isEqualToString:@"done"]) continue;
        MMUndoRecord *prior = [MMUndoRecord fromBody:entry.body];
        if (prior.state != MMUndoDone || !MMSafariRecord(prior) || prior.damage || ![prior.kind isEqualToString:record.kind] ||
            ![(prior.parentRid ?: @"") isEqualToString:record.parentRid ?: @""]) continue;
        NSDictionary *reopen = MMRecordDict(prior.payload, @"reopen") ?: MMLegacyReopen(prior);
        if ([MMRecordString(reopen, @"bundleID") isEqualToString:@"com.apple.Safari"] && reopen[@"urls"])
            return reopen[@"urls"];
    }
    return nil;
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

- (NSString *)restore:(NSString *)rid { return [self restore:rid resumeOnly:NO]; }

- (void)resumeRestartAttempts {
    if (!MMLegacyEffectsAllowed()) return;
    for (MMUndoRecord *r in RestartRecords()) [self restore:r.rid resumeOnly:YES];
}

- (NSString *)restore:(NSString *)rid resumeOnly:(BOOL)resume {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    if (!rid.length) return @"no undo record with that id";
    @synchronized (Restoring()) {
        if ([Restoring() containsObject:rid]) return @"a restore of it is already running";
        [Restoring() addObject:rid];
    }
    NSString *problem = nil;
    // Whatever a record makes this raise, the rid is let go, so a later restore is not refused for ever.
    @try { problem = [self restoreOnce:rid resumeOnly:resume]; }
    @finally { @synchronized (Restoring()) { [Restoring() removeObject:rid]; } }
    return problem;
}

- (NSString *)moveBackOnly:(NSString *)rid {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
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
    if (!MMRecordFlag(r.payload, @"heldCheckpoint")) return [self moveBackRecord:r];
    // A family's members move back only under its lock, as in restore, so this never races its Undo in another process.
    return [self underHeldLock:rid do:^NSString *(MMUndoRecord *now) {
        if (now.state == MMUndoRestored) return @"it was already restored";
        if (now.state == MMUndoPending) return @"the action has not finished";
        return [self moveBackRecord:now];
    }];
}

/// Runs body with the family record rid's lock held and the record read again under it, since its last row may
/// have changed since the first read. Refused while its clean or another Undo of it holds the lock.
- (NSString *)underHeldLock:(NSString *)rid do:(NSString *(^)(MMUndoRecord *now))body {
    BOOL busy = NO;
    int lock = HeldUndoLock(rid, LOCK_EX | LOCK_NB, &busy);
    if (lock < 0) return busy ? @"the family clean or another Undo of it is still running" : @"MinMacs could not open the family's undo lock";
    @try {
        MM_TEST_STOP_TRASH("family-undo-locked");
        MMUndoRecord *now = [self record:rid];
        return now ? body(now) : @"no undo record with that id";
    } @finally { HeldUndoUnlock(rid, lock); }
}

- (NSString *)moveBackRecord:(MMUndoRecord *)r {
    // A pending family checkpoint only authorizes moving the named members back, so only its body and "held" are
    // read, the same question its listing asks, canRestore. Otherwise only the body and the lists are read here, so
    // another damaged field does not hold these items.
    BOOL planOnly = r.pendingHeld;
    NSString *damage = planOnly ? r.heldDamage : r.moveDamage;
    if (damage) return [@"its record is damaged, so MinMacs does not act on it: " stringByAppendingString:damage];
    NSArray<NSDictionary *> *trashed = planOnly ? nil : MMRecordList(r.payload, @"trashed");
    NSArray<NSDictionary *> *staged = planOnly ? nil : MMRecordList(r.payload, @"staged");
    NSDictionary *held = MMRecordDict(r.payload, @"held");
    if (!trashed.count && !staged.count && !held) return @"the record holds nothing to move back";
    NSMutableArray<NSString *> *missing = [NSMutableArray new];
    NSString *a = trashed.count ? [self untrash:trashed of:r] : nil;
    NSString *b = staged.count ? [self unstage:staged of:r] : nil;
    NSString *c = held ? [self unhold:held of:r missing:missing] : nil;
    NSArray *ps = [@[a ?: @"", b ?: @"", c ?: @""] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (ps.count) return [ps componentsJoinedByString:@"; "];
    @synchronized (self) {
        // Preserve the fields that describe what moved, including damage.
        NSMutableDictionary *np = [r.payload mutableCopy];
        NSMutableDictionary *done = [@{@"restoredAt": @(NSDate.date.timeIntervalSince1970), @"movedBackOnly": @YES} mutableCopy];
        NoteMissing(done, missing);
        np[@"restored"] = done;
        r.payload = np;
        r.state = MMUndoRestored;
        [self write:r];
    }
    [MMGains.shared takeBack:r.rid];
    return MissingWords(missing);
}

- (NSString *)restoreOnce:(NSString *)rid resumeOnly:(BOOL)resume {
    MMUndoRecord *r = [self record:rid];
    if (!MMRecordFlag(r.payload, @"heldCheckpoint")) return [self restoreRecord:r resumeOnly:resume];
    // Do not undo a live or already restored action: the record is read again under the lock.
    return [self underHeldLock:rid do:^NSString *(MMUndoRecord *now) {
        if (!now.pendingHeld) return [self restoreRecord:now resumeOnly:resume];
        // Startup resume only continues a restart; it never moves a family's members back.
        if (resume) return @"the rest of this Undo needs an explicit restore";
        // The pending plan is undone exactly when its listing says it can be, canRestore.
        if (now.heldDamage) return [@"its record is damaged, so MinMacs does not act on it: " stringByAppendingString:now.heldDamage];
        if (!MMRecordList(MMRecordDict(now.payload, @"held"), @"members").count) return @"the record holds nothing to move back";
        return [self moveBackRecord:now];
    }];
}

- (NSString *)restoreRecord:(MMUndoRecord *)r resumeOnly:(BOOL)resume {
    if (!r) return @"no undo record with that id";
    if (r.state == MMUndoRestored) return @"it was already restored";
    if (r.state == MMUndoPending) return @"the action has not finished";
    if ([r.kind isEqualToString:@"tool"]) return @"a tool's own cleanup cannot be undone; its dry-run output is in the record";
    // A record that cannot be read is never acted on.
    if (r.damage) return [@"its record is damaged, so MinMacs does not act on it: " stringByAppendingString:r.damage];
    if (resume) {
        // Startup only continues verification of a server launch the person already requested.
        if (r.state != MMUndoDone || !MMRecordDict(r.payload, @"restartAttempt") || ![r.kind isEqualToString:@"stop"] ||
            r.hasParts || r.payload[@"trashed"] || r.payload[@"staged"] || r.payload[@"held"] ||
            r.payload[@"bundle"] || r.payload[@"worktree"] || r.payload[@"recovery"] || r.payload[@"relaunch"])
            return @"the rest of this Undo needs an explicit restore";
        for (NSString *key in RestorerKeys()) if (r.payload[key]) return @"the rest of this Undo needs an explicit restore";
    }
    // The person wants a Wrap Up back, even when this Undo cannot finish: from now on its leftovers are only put back
    // or listed, never deleted, MMRemovalDeletesBegan.
    if (([r.kind isEqualToString:@"wrapup"] || r.parentRid.length) && !MMRecordFlag(r.payload, @"undoAsked")) [self note:r payload:@{@"undoAsked": @YES}];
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
    NSArray<MMUndoRecord *> *parts = [self partsOf:r.rid];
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
    NSDictionary *p = r.payload;
    NSMutableDictionary *done = [NSMutableDictionary new];
    NSString *problem = nil;
    BOOL failed = r.state == MMUndoFailed;   // only what it moved aside comes back, never a restart or a relaunch
    if (!problem && MMRecordDict(p, @"restart") && !failed) {
        pid_t pid = 0;
        problem = [self restart:r resumeOnly:resume pid:&pid];
        if (pid) done[@"restartedPid"] = @(pid);
    }
    NSArray<NSDictionary *> *trashed = MMRecordList(p, @"trashed"), *staged = MMRecordList(p, @"staged");
    NSDictionary *held = MMRecordDict(p, @"held");
    NSMutableArray<NSString *> *missing = [NSMutableArray new];
    if (!problem && (trashed.count || staged.count || held)) {
        // All are tried, so what waits in one place does not hold what waits in another.
        NSString *a = trashed.count ? [self untrash:trashed of:r] : nil;
        // What a Wrap Up part staged for a delete that never came: back from MinMacs's staging folder, MMRemoval.h.
        NSString *b = staged.count ? [self unstage:staged of:r] : nil;
        // A family's members, from the one folder they went to in the Trash.
        NSString *c = held ? [self unhold:held of:r missing:missing] : nil;
        NSArray *ps = [@[a ?: @"", b ?: @"", c ?: @""] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        problem = ps.count ? [ps componentsJoinedByString:@"; "] : nil;
    }
    if (!problem && MMRecordDict(p, @"bundle")) problem = [self unbundle:MMRecordDict(p, @"bundle") record:r];
    // A removed worktree with no bundle: its commit is still in the repo, so it is recreated from there.
    // A failed removal left the worktree in place, so it is not recreated.
    else if (!problem && !failed && MMRecordDict(p, @"worktree")) problem = [self unbundle:MMRecordDict(p, @"worktree") record:r];
    if (!problem && MMRecordDict(p, @"recovery")) problem = [self unrecover:MMRecordDict(p, @"recovery")];
    // Opening tabs also opens the browser. A second launch by a stale saved path could fail after the tabs opened.
    NSDictionary *legacyReopen = failed ? nil : MMLegacyReopen(r);
    if (!problem && legacyReopen) {
        NSString *(^reopen)(id) = RestorerFor(@"reopen");
        problem = reopen ? reopen(legacyReopen) : @"nothing here can reopen the browser tabs";
    } else if (!problem && MMRecordDict(p, @"relaunch") && !failed) {
        problem = [self relaunch:MMRecordDict(p, @"relaunch")];
    }
    // What an expert registered with MMUndoRestoreKey, such as MinMacs's reopen of closed tabs. Never for a failed record.
    for (NSString *k in [RestorerKeys() sortedArrayUsingSelector:@selector(compare:)]) {
        if (problem || failed || !p[k]) continue;
        NSString *(^restore)(id) = RestorerFor(k);
        id value = p[k];
        if ([k isEqualToString:@"reopen"] && MMSafariRecord(r) && MMRecordFlag(p, MMSafariTabsInHistory)) {
            NSMutableDictionary *reopen = [MMRecordDict(p, k) mutableCopy];
            reopen[@"urls"] = MMSafariURLsForRestore(r);
            value = reopen;
        }
        problem = restore ? restore(value) : [NSString stringWithFormat:@"nothing here can restore %@", k];
    }
    if (problem) [problems addObject:problem];
    if (problems.count) return [problems componentsJoinedByString:@"; "];
    done[@"restoredAt"] = @(NSDate.date.timeIntervalSince1970);
    NoteMissing(done, missing);
    @synchronized (self) {
        NSMutableDictionary *np = [r.payload mutableCopy];
        np[@"restored"] = done;
        [np removeObjectForKey:@"restartAttempt"];
        [np removeObjectForKey:@"restartProblem"];
        r.payload = np;
        r.state = MMUndoRestored;
        if (![self write:r]) return @"could not save the restored record";
    }
    // An undone action takes its gain back, MMGains.h.
    [MMGains.shared takeBack:r.rid];
    return MissingWords(missing);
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
