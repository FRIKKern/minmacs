// The support folder, prefs, rules files and state files. Patterns P34 to P37.
// Ported from LocoHost's LHSupportDir and SaveActivity, WorkForest's WFRules and WFPref, and MinMacs 1.2's wildcards.
#import "Core/MMStabilization.h"
#import "Core/Store/MMStore.h"
#import <sys/file.h>
#import <stdatomic.h>
#import <os/lock.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

NSString *const MMPrefsDomain = @"no.guerrilla.minmacs";
NSString *const MMReviewModelKey = @"review.model";
NSArray<NSString *> *MMReviewModelNames(void) { return @[@"auto", @"opus", @"sonnet", @"haiku"]; }
NSString *const MMOneIconKey = @"core.oneIcon";
NSString *const MMAskClaudeKey = @"ask.claude";

#pragma mark Folders

/// MINMACS_HOME read with getenv, which sees a change made after launch as NSProcessInfo does, without copying
/// the whole environment on every call. Issue #52: the tick asks for the support folder many times a rebuild.
static NSString *HomeEnv(void) {
    const char *h = getenv("MINMACS_HOME");
    return h && *h ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:h length:strlen(h)] : nil;
}

BOOL MMOwnerOpensMadeFolder(int dirfd, const char *name) {
    struct stat st;
    if (fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != getuid()) return NO;
    if ((st.st_mode & S_IRWXU) == S_IRWXU) return YES;
    // The umask is the whole process's and inherited, so it is never changed here: the bits it took go back on the
    // folder alone. AT_SYMLINK_NOFOLLOW: should a link take the name after the stat, the link's own mode is what changes.
    return fchmodat(dirfd, name, (st.st_mode & 07777) | S_IRWXU, AT_SYMLINK_NOFOLLOW) == 0;
}

BOOL MMMakeFolders(NSString *dir) {
    if (!dir.length) return NO;
    struct stat st;
    if (stat(dir.fileSystemRepresentation, &st) == 0) return S_ISDIR(st.st_mode);
    NSString *parent = dir.stringByDeletingLastPathComponent;
    if (parent.length && ![parent isEqualToString:dir] && !MMMakeFolders(parent)) return NO;
    // 0777 less the umask, as NSFileManager and mkdir -p make it, so a usual umask gives the usual 0755.
    if (mkdir(dir.fileSystemRepresentation, 0777) != 0)
        return errno == EEXIST && stat(dir.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode);
    return MMOwnerOpensMadeFolder(AT_FDCWD, dir.fileSystemRepresentation);
}

static BOOL WriteVia(NSString *path, NSData *data, NSString *tmp);

BOOL MMWriteOwnFile(NSString *path, NSData *data) {
    if (!path.length || !data) return NO;
    NSString *tmp = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                     [NSString stringWithFormat:@".%@.%d.%@.tmp", path.lastPathComponent, (int)getpid(), NSUUID.UUID.UUIDString]];
    return WriteVia(path, data, tmp);
}

BOOL MMWriteCacheFile(NSString *path, NSData *data) {
    if (!path.length || !data) return NO;
    return WriteVia(path, data, [path stringByAppendingFormat:@".tmp.%d.%@", getpid(), NSUUID.UUID.UUIDString]);
}

static BOOL WriteVia(NSString *path, NSData *data, NSString *tmp) {
    int fd = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    const char *at = data.bytes;
    size_t left = data.length;
    BOOL ok = YES;
    while (ok && left) {
        ssize_t n = write(fd, at, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) ok = NO;
        else { at += n; left -= (size_t)n; }
    }
    if (close(fd) != 0) ok = NO;
    if (ok && rename(tmp.fileSystemRepresentation, path.fileSystemRepresentation) == 0) return YES;
    unlink(tmp.fileSystemRepresentation);
    return NO;
}

static NSString *MakeDir(NSString *dir) {
    // One stat when the folder is there, issue #52: the tick asks for these paths many times a rebuild.
    struct stat st;
    if (stat(dir.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) return dir;
    MMMakeFolders(dir);
    return dir;
}

/// A file's identity and change time from one stat, with no extended attributes read. nil when it is missing.
static NSString *FileStamp(NSString *path) {
    struct stat st;
    if (!path || stat(path.fileSystemRepresentation, &st) != 0) return nil;
    return [NSString stringWithFormat:@"%llu:%ld.%ld:%lld", (unsigned long long)st.st_ino, (long)st.st_mtimespec.tv_sec,
                                      st.st_mtimespec.tv_nsec, (long long)st.st_size];
}

NSString *MMSupportDir(void) {
    // Read each time, so a test that sets MINMACS_HOME after launch still gets its own folder.
    NSString *env = HomeEnv();
    if (env.length) return MakeDir(env);
    return MakeDir([NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MinMacs"]);
}

NSString *MMExpertDir(NSString *expert) {
    return MakeDir([MMSupportDir() stringByAppendingPathComponent:expert.length ? expert : @"core"]);
}

NSArray<NSString *> *MMRemoveStaleFiles(void) {
    NSMutableArray *gone = [NSMutableArray new];
    // repos.eventid: the one FSEvents id of the first repo watch. Each root's stream keeps repos.<hash>.eventid now.
    for (NSString *name in @[@"repos.eventid"]) {
        NSString *path = [MMSupportDir() stringByAppendingPathComponent:name];
        struct stat st;
        // Only a plain file of that name, never a folder or a link someone put there.
        if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        if (unlink(path.fileSystemRepresentation) == 0) [gone addObject:name];
    }
    return gone;
}

/// YES when path is a real folder of this uid's, not a link. *repaired says whether it lacked an owner bit and was
/// set to 0700 now. NO for anything else, which is then neither changed nor looked into.
#ifdef MM_TESTS
static MMFolderOwner gOwnerOf;
void MMUseFolderOwner(MMFolderOwner owner) { gOwnerOf = [owner copy]; }
#endif

static BOOL OwnFolder(NSString *path, BOOL *repaired) {
    *repaired = NO;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return NO;
    uid_t owner = st.st_uid;
#ifdef MM_TESTS
    if (gOwnerOf) owner = gOwnerOf(path, owner);
#endif
    if (owner != getuid()) return NO;
    if ((st.st_mode & S_IRWXU) == S_IRWXU) return YES;
    // AT_SYMLINK_NOFOLLOW: should a link take the name after the lstat, the link's own mode is what changes.
    if (fchmodat(AT_FDCWD, path.fileSystemRepresentation, S_IRWXU, AT_SYMLINK_NOFOLLOW) != 0) return NO;
    *repaired = YES;
    return YES;
}

/// The names of the folders in dir, which must be a folder OwnFolder said yes to.
static NSArray<NSString *> *FolderNames(NSString *dir) {
    return [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)] ?: @[];
}

NSArray<NSString *> *MMRepairOwnFolders(void) {
    NSMutableArray<NSString *> *fixed = [NSMutableArray new];
    NSString *support = MMSupportDir();
    // Each folder is set before it is looked into, since a folder with no x bit can be neither listed nor entered.
    BOOL (^own)(NSString *) = ^BOOL(NSString *rel) {
        BOOL repaired = NO;
        BOOL ok = OwnFolder(rel.length ? [support stringByAppendingPathComponent:rel] : support, &repaired);
        if (repaired) [fixed addObject:rel.length ? rel : @"."];
        return ok;
    };
    if (!own(@"")) return fixed;
    for (NSString *top in FolderNames(support)) @autoreleasepool {
        // The Trash of a test home holds what was sent there, which is not MinMacs's own.
        if (!own(top) || [top isEqualToString:@"Trash"]) continue;
        BOOL staged = [top isEqualToString:@"staged"];
        for (NSString *name in FolderNames([support stringByAppendingPathComponent:top])) {
            if (!staged && ![@[@"trashed", @"recovery", @"bundles", @"investigate", @"agents", @"clutter"] containsObject:name]) continue;
            NSString *rel = [top stringByAppendingPathComponent:name];
            if (!own(rel) || ![name isEqualToString:@"recovery"]) continue;
            // A record's own recovery folder, and never what it saved there.
            for (NSString *rid in FolderNames([support stringByAppendingPathComponent:rel])) own([rel stringByAppendingPathComponent:rid]);
        }
    }
    return fixed;
}

#pragma mark Prefs

int MMLockStoreFile(NSString *path, BOOL exclusive) {
    return MMLockStoreFileWith(path, exclusive ? LOCK_EX : LOCK_SH, YES, NO);
}

int MMLockStoreFileWith(NSString *path, int operation, BOOL create, BOOL owned) {
    int fd = open(path.fileSystemRepresentation, O_RDWR | (create ? O_CREAT : 0) | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (fd < 0) return -1;
    struct stat st;
    int failed = EPERM;   // not a plain file of the right owner
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && (!owned || st.st_uid == getuid())) {
        int rc;
        do { rc = flock(fd, operation); } while (rc < 0 && errno == EINTR);
        if (rc == 0) return fd;
        failed = errno;
    }
    close(fd);
    errno = failed;
    return -1;
}

BOOL MMStoreFileStillAt(NSString *path, int fd) {
    struct stat held, now;
    return path.length && fd >= 0 && fstat(fd, &held) == 0 && lstat(path.fileSystemRepresentation, &now) == 0 &&
        held.st_dev == now.st_dev && held.st_ino == now.st_ino;
}

NSString *MMPrefsTarget(void) {
    NSString *env = HomeEnv();
    if (!env.length) return MMPrefsDomain;
    // The test prefs stay inside MINMACS_HOME, in a plist that MMPref and MMSetPref read and write themselves.
    return [MakeDir([env stringByAppendingPathComponent:@"Preferences"]) stringByAppendingPathComponent:@"no.guerrilla.minmacs.plist"];
}

/// The test plist, or nil for the person's own domain. With MINMACS_HOME set every read and write goes to this
/// file alone, under an flock, and never through CFPreferences or cfprefsd, so no test can reach the real domain.
static NSString *FilePrefsPath(void) {
    NSString *t = MMPrefsTarget();
    return [t isEqualToString:MMPrefsDomain] ? nil : t;
}

/// Runs body with the test plist locked, shared to read and exclusive to write.
static void WithPrefsFile(NSString *path, BOOL write, void (^body)(void)) {
    int fd = MMLockStoreFile([path stringByAppendingString:@".lock"], write);
    if (fd < 0) return;
    @try { body(); }
    @finally { close(fd); }
}

/// The test plist, parsed again only when its inode, change time or size moved. MMSetPref writes it atomically,
/// so every write gives a new inode.
static NSString *gKeptPrefsPath, *gKeptPrefsStamp;
static NSDictionary *gKeptPrefs;
static NSDictionary *KeptPrefs(NSString *path) {
    NSString *stamp = FileStamp(path);
    @synchronized (NSFileManager.class) {
        if (stamp && gKeptPrefs && [gKeptPrefsPath isEqualToString:path] && [gKeptPrefsStamp isEqualToString:stamp]) return gKeptPrefs;
    }
    return nil;
}

static NSDictionary *ReadPrefsFile(NSString *path) {
    NSString *stamp = FileStamp(path);
    NSDictionary *have = KeptPrefs(path);
    if (have) return have;
    NSData *d = [NSData dataWithContentsOfFile:path];
    id j = d ? [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListImmutable format:NULL error:nil] : nil;
    NSDictionary *out = [j isKindOfClass:NSDictionary.class] ? j : @{};
    @synchronized (NSFileManager.class) { gKeptPrefs = out; gKeptPrefsPath = path; gKeptPrefsStamp = stamp; }
    return out;
}

id MMPref(NSString *key) {
    if (!key.length) return nil;
    NSString *path = FilePrefsPath();
    if (path) {
        // The parse of an unchanged file needs no lock: the stamp says nothing wrote it since.
        NSDictionary *kept = KeptPrefs(path);
        if (kept) return kept[key];
        __block id v = nil;
        WithPrefsFile(path, NO, ^{ v = ReadPrefsFile(path)[key]; });
        return v;
    }
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)MMPrefsDomain));
}

void MMSetPref(NSString *key, id value) {
    if (!key.length) return;
    NSString *path = FilePrefsPath();
    if (path) {
        if (!MMLegacyEffectsAllowed()) return;
        WithPrefsFile(path, YES, ^{
            NSMutableDictionary *all = [ReadPrefsFile(path) mutableCopy];
            if (value) all[key] = value; else [all removeObjectForKey:key];
            NSData *d = [NSPropertyListSerialization dataWithPropertyList:all format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
            [d writeToFile:path atomically:YES];
        });
        return;
    }
    if (MMRealPrefsRefused()) {
        // A test lost MINMACS_HOME on the way. The key goes to the tripwire, which test.sh reads after each section,
        // and the process stops before CFPreferences or cfprefsd hear of it. _exit leaves no crash report.
        const char *trip = getenv("MINMACS_PREFS_TRIPWIRE");
        if (trip && *trip) {
            int fd = open(trip, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0600);
            if (fd >= 0) { dprintf(fd, "%d %s %s\n", getpid(), getprogname(), key.UTF8String); close(fd); }
        }
        fprintf(stderr, "minmacs: a test process tried to write %s to the person's own prefs, %s; refused\n",
                key.UTF8String, MMPrefsDomain.UTF8String);
        _exit(70);
    }
    if (!MMLegacyEffectsAllowed()) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, (__bridge CFStringRef)MMPrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)MMPrefsDomain);
}

BOOL MMRealPrefsRefused(void) {
#ifdef MM_TESTS
    return YES;
#else
    const char *trip = getenv("MINMACS_PREFS_TRIPWIRE");
    return trip && *trip;
#endif
}

BOOL MMPrefBool(NSString *key, BOOL dflt) {
    id v = MMPref(key);
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : dflt;
}

NSInteger MMPrefInt(NSString *key, NSInteger dflt) {
    id v = MMPref(key);
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : dflt;
}

double MMPrefDouble(NSString *key, double dflt) {
    id v = MMPref(key);
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : dflt;
}

NSString *MMPrefString(NSString *key, NSString *dflt) {
    id v = MMPref(key);
    return [v isKindOfClass:NSString.class] && [v length] ? v : dflt;
}

NSString *MMIconVisibleKey(NSString *expert) {
    return [@"NSStatusItem Visible minmacs." stringByAppendingString:expert.lowercaseString ?: @""];
}

BOOL MMIconVisible(NSString *expert) { return MMPrefBool(MMIconVisibleKey(expert), YES); }

#pragma mark State files

static NSData *MMStateFileJSON(id value) {
    if (!value || ![NSJSONSerialization isValidJSONObject:value]) return nil;
    return [NSJSONSerialization dataWithJSONObject:value
                                          options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes
                                            error:nil];
}

@implementation MMStateFile

+ (instancetype)fileNamed:(NSString *)name expert:(NSString *)expert {
    MMStateFile *f = [self new];
    f->_path = [[MMExpertDir(expert) stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"json"];
    return f;
}

- (id)read { return [self readWithError:nil]; }

- (id)readWithError:(NSError **)error {
    NSError *failure = nil;
    NSData *d = [NSData dataWithContentsOfFile:_path options:0 error:&failure];
    if (!d && [failure.domain isEqualToString:NSCocoaErrorDomain] &&
        (failure.code == NSFileReadNoSuchFileError || failure.code == NSFileNoSuchFileError)) failure = nil;
    id value = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:&failure] : nil;
    if (error) *error = failure;
    return value;
}

- (BOOL)createDataIfMissing:(NSData *)data {
    NSString *temp = [_path stringByAppendingPathExtension:NSUUID.UUID.UUIDString];
    if (![data writeToFile:temp atomically:YES]) return NO;
    if (renamex_np(temp.fileSystemRepresentation, _path.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
    unlink(temp.fileSystemRepresentation);
    return NO;
}

- (void)createIfMissing:(id)value {
    MakeDir(_path.stringByDeletingLastPathComponent);
    [self createDataIfMissing:MMStateFileJSON(value)];
}

/// flock on a lock file beside the state file, so the app and the CLI take turns. The write goes to a
/// temp file in the same folder and is renamed over the old one, so a reader never sees half a file.
- (BOOL)update:(id (^)(id disk))change requireReadable:(BOOL)requireReadable {
    MakeDir(_path.stringByDeletingLastPathComponent);
    int fd = MMLockStoreFile([_path stringByAppendingString:@".lock"], YES);
    if (fd < 0) return NO;
    @try {
        NSError *error = nil;
        id disk = requireReadable ? [self readWithError:&error] : [self read];
        if (error) return NO;
        id next = change(disk);
        // nil from change: update: has nothing to write (YES); updateIfReadable: did not write (NO).
        if (!next) return !requireReadable;
        NSData *data = MMStateFileJSON(next);
        if (!data) return NO;
        if (requireReadable && !disk) return [self createDataIfMissing:data];
        return [data writeToFile:_path atomically:YES];
    } @finally {
        close(fd);
    }
}

- (BOOL)update:(id (^)(id disk))change { return [self update:change requireReadable:NO]; }
- (BOOL)updateIfReadable:(id (^)(id disk))change { return [self update:change requireReadable:YES]; }

@end

#pragma mark Rules

/// rules.json holds each named list at the top level, and under "_defaults" every default entry it has
/// ever added. A default that is listed there and missing from its list was removed by the person, so it stays out.
/// Every set: in this process, by any instance, so another instance's cache is checked again at once.
static _Atomic uint64_t gRulesWrites;

void MMRulesCheckNow(void) { atomic_fetch_add(&gRulesWrites, 1); }

@implementation MMRules {
    MMStateFile *_file;
    NSDictionary *_defaults;
    NSDictionary *_cache;
    NSString *_cacheStamp;                 // inode, change time and size of the file when _cache was read
    uint64_t _checkedAt;                   // when the stamp was last read, in CLOCK_UPTIME_RAW ns
    uint64_t _checkedWrites;               // gRulesWrites then
}

+ (instancetype)rulesFor:(NSString *)expert defaults:(NSDictionary<NSString *, NSArray *> *)defaults {
    NSDictionary *wanted = [defaults copy] ?: @{};
    // Issue #52: MMKeep asks for the expert's and core's rules for each finding on every build, and each ask made the
    // file's path with a stat of the support folder and one of the expert's, stated the file and made a string of the
    // stamp: about 400 stats a build in the field. The same rules again while one stat of the file reads as at the
    // last merge, with no write through MMRules since and the same support folder.
    static os_unfair_lock quickLock = OS_UNFAIR_LOCK_INIT;
    static NSMutableDictionary<NSString *, NSArray *> *quick;   // expert to [home, wanted, rules, path, stat, writes]
    const char *he = getenv("MINMACS_HOME");
    NSString *homeKey = he ? @(he) : @"";
    NSString *qkey = expert.length ? expert : @"core";
    uint64_t writes = atomic_load(&gRulesWrites);
    os_unfair_lock_lock(&quickLock);
    NSArray *q = quick[qkey];
    os_unfair_lock_unlock(&quickLock);
    if (q && [q[0] isEqualToString:homeKey] && [q[1] isEqual:wanted] && [q[5] unsignedLongLongValue] == writes) {
        struct stat st;
        NSData *was = q[4];
        if (stat([q[3] fileSystemRepresentation], &st) == 0 && was.length == 4 * sizeof(uint64_t)) {
            const uint64_t *w = was.bytes;
            if (w[0] == (uint64_t)st.st_ino && w[1] == (uint64_t)st.st_mtimespec.tv_sec && w[2] == (uint64_t)st.st_mtimespec.tv_nsec &&
                w[3] == (uint64_t)st.st_size) return q[2];
        }
    }
    MMRules *r = [self slowRulesFor:expert defaults:wanted];
    NSString *path = r->_file.path;
    struct stat st;
    if (path && stat(path.fileSystemRepresentation, &st) == 0) {
        uint64_t w[4] = {(uint64_t)st.st_ino, (uint64_t)st.st_mtimespec.tv_sec, (uint64_t)st.st_mtimespec.tv_nsec, (uint64_t)st.st_size};
        os_unfair_lock_lock(&quickLock);
        if (!quick) quick = [NSMutableDictionary new];
        if (quick.count > 64) [quick removeAllObjects];
        quick[qkey] = @[homeKey, wanted, r, path, [NSData dataWithBytes:w length:sizeof w], @(writes)];
        os_unfair_lock_unlock(&quickLock);
    }
    return r;
}

+ (instancetype)slowRulesFor:(NSString *)expert defaults:(NSDictionary<NSString *, NSArray *> *)wanted {
    MMStateFile *file = [MMStateFile fileNamed:@"rules" expert:expert];
    // Issue #54: the same rules again, while the file is the one the last call merged into. WorkForest asks for
    // its protect list once per worktree on each build, and each call took the file's lock and parsed it,
    // 300 times a build with 300 worktrees. A changed or missing file merges its defaults again, as before.
    static NSMutableDictionary<NSString *, NSArray *> *made;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ made = [NSMutableDictionary new]; });
    id stamp = FileStamp(file.path) ?: NSNull.null;
    @synchronized (made) {
        NSArray *hit = made[file.path];
        if (hit && [hit[0] isEqual:wanted] && [hit[2] isEqual:stamp]) return hit[1];
    }
    MMRules *r = [self new];
    r->_file = file;
    r->_defaults = wanted;
    // During M0, current merges defaults in memory only.
    if (MMLegacyEffectsAllowed()) [r->_file update:^id(id disk) {
        BOOL changed = ![disk isKindOfClass:NSDictionary.class];
        NSMutableDictionary *j = [r merged:disk changed:&changed];
        if (changed) atomic_fetch_add(&gRulesWrites, 1);
        return changed ? j : nil;
    }];
    id after = FileStamp(file.path);
    @synchronized (made) {
        if (made.count > 64) [made removeAllObjects];
        if (after || !MMLegacyEffectsAllowed()) made[file.path] = @[wanted, r, after ?: NSNull.null];
        else [made removeObjectForKey:file.path];
    }
    return r;
}

/// The file with every new default added once. *changed says whether anything was added.
- (NSMutableDictionary *)merged:(id)disk changed:(BOOL *)changed {
    NSMutableDictionary *j = [disk isKindOfClass:NSMutableDictionary.class] ? disk : [NSMutableDictionary new];
    NSMutableDictionary *seen = [j[@"_defaults"] isKindOfClass:NSMutableDictionary.class] ? j[@"_defaults"] : [NSMutableDictionary new];
    j[@"_defaults"] = seen;
    for (NSString *list in _defaults) {
        NSMutableArray *l = [j[list] isKindOfClass:NSMutableArray.class] ? j[list] : [NSMutableArray new];
        NSMutableArray *s = [seen[list] isKindOfClass:NSMutableArray.class] ? seen[list] : [NSMutableArray new];
        j[list] = l; seen[list] = s;
        for (id v in _defaults[list]) {
            if ([s containsObject:v]) continue;
            [s addObject:v];
            if (![l containsObject:v]) [l addObject:v];
            if (changed) *changed = YES;
        }
    }
    return j;
}

- (NSDictionary *)current {
    @synchronized (self) {
        // The file is checked at most once a second, issue #52: a rebuild asks every list for every server.
        // A change through set: drops the cache at once, so only an edit from outside waits up to a second.
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), writes = atomic_load(&gRulesWrites);
        if (_cache && now - _checkedAt < NSEC_PER_SEC && writes == _checkedWrites) return _cache;
        _checkedAt = now; _checkedWrites = writes;
        NSString *stamp = FileStamp(_file.path);
        if (!_cache || !(stamp == _cacheStamp || [stamp isEqual:_cacheStamp])) {
            _cache = [self merged:[_file read] changed:NULL];
            _cacheStamp = stamp;
        }
        return _cache;
    }
}

static NSString *Field(id entry, NSString *key) {
    id v = key && [entry isKindOfClass:NSDictionary.class] ? entry[key] : entry;
    if ([v isKindOfClass:NSString.class]) return v;
    if ([v isKindOfClass:NSNumber.class]) return [v stringValue];
    return nil;
}

/// MinMacs 1.2's Match, Rules.m: *x* is a substring in any case, x* a prefix, and anything else exact.
static BOOL Matches(NSString *pattern, NSString *value) {
    if (!pattern.length || !value) return NO;
    if (pattern.length > 2 && [pattern hasPrefix:@"*"] && [pattern hasSuffix:@"*"])
        return [value.lowercaseString containsString:[pattern substringWithRange:NSMakeRange(1, pattern.length - 2)].lowercaseString];
    if ([pattern hasSuffix:@"*"]) return [value hasPrefix:[pattern substringToIndex:pattern.length - 1]];
    return [value isEqualToString:pattern];
}

- (BOOL)list:(NSString *)list key:(NSString *)key matches:(NSString *)value {
    id l = self.current[list];
    if (![l isKindOfClass:NSArray.class]) return NO;
    for (id e in l) if (Matches(Field(e, key), value)) return YES;
    return NO;
}

- (NSArray *)entries:(NSString *)list {
    id l = self.current[list];
    return [l isKindOfClass:NSArray.class] ? [l copy] : @[];
}

/// MinMacs 1.2's setVerdict: removed every pattern that matched, so keeping one JetBrains app dropped com.jetbrains.*.
/// This removes the one entry equal to value, or with the same key field, and nothing else.
- (void)set:(BOOL)on value:(id)value inList:(NSString *)list key:(NSString *)key {
    if (!MMLegacyEffectsAllowed()) return;
    if (!value || !list.length) return;
    NSString *ident = Field(value, key);
    @synchronized (self) {
        [_file update:^id(id disk) {
            NSMutableDictionary *j = [self merged:disk changed:NULL];
            NSMutableArray *l = [j[list] isKindOfClass:NSMutableArray.class] ? j[list] : [NSMutableArray new];
            j[list] = l;
            NSIndexSet *same = [l indexesOfObjectsPassingTest:^BOOL(id e, NSUInteger i, BOOL *stop) {
                return [e isEqual:value] || (key && ident && [Field(e, key) isEqualToString:ident]);
            }];
            [l removeObjectsAtIndexes:same];
            if (on) [l addObject:value];
            return j;
        }];
        _cache = nil;
        atomic_fetch_add(&gRulesWrites, 1);
    }
}

@end
