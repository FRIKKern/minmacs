// MMRepoIndex and MMWorktree, pattern P25. The walk runs in the worker of P4 through MMSharedWorker(),
// so a slow disk never holds up the app. worktreeAt: reads .git files with no spawn, from ReadGit in LH Ports.m:265.
//
// Git facts, P26, are event driven. One FSEvents stream per root marks the worktrees a change touched:
// a change among a worktree's files drops its status layer and marks its size stale, and a change in a git dir
// marks the worktrees that use it. An update pass on the git queue reads the fingerprints of the marked
// worktrees from git's files and runs git only where one moved. Nothing is read on a timer, and a graph rebuild
// reads the facts from memory. The caches persist with each stream's saved event id, so a restart replays the
// changes it missed and runs git only for the worktrees they touched.
#import "Core/Know/MMGit.h"
#import "Core/Act/MMNotice.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Know/MMRealPath.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Runtime/MMWorker.h"
#import "Core/Senses/MMFolders.h"
#import "Core/Senses/MMVolumes.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMStore.h"
#include <os/lock.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <time.h>

// MMGitFacts.m
NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path);
NSString *MMGitIdentityOf(NSString *path, NSDictionary<NSString *, NSString *> *dirs);
NSString *MMGitSavedIdentity(NSString *identity, NSString *path, NSDictionary<NSString *, NSString *> *dirs);
NSDictionary<NSString *, NSString *> *MMGitPinOf(NSString *path, NSDictionary<NSString *, NSString *> *dirs);
NSDictionary *MMGitReadFiles(NSString *gitDir, NSString *common);
NSString *MMGitStatusFingerprint(NSDictionary *files);
NSString *MMGitHistoryFingerprint(NSDictionary *files, BOOL isMain);
NSDictionary *MMGitStatusOf(NSString *dir, NSDictionary *pin, NSMutableDictionary *counts);
NSDictionary *MMGitHistoryOf(NSString *dir, NSDictionary *files, BOOL isMain, MMFactCache *patchIds, NSDictionary *pin,
                             NSMutableDictionary *counts);
@interface MMGitFacts (MMValue)
+ (instancetype)fromValue:(NSDictionary *)value;
+ (instancetype)fromValue:(NSDictionary *)value identity:(NSString *)identity;
@end

NSNotificationName const MMRepoIndexDidChangeNotification = @"MMRepoIndexDidChangeNotification";
NSNotificationName const MMRepoIndexFactsDidChangeNotification = @"MMRepoIndexFactsDidChangeNotification";

static const NSTimeInterval kWalkGap = 10;      // at most one walk this often while folders change
static const NSInteger kRootDepth = 4;          // as deep as the worker walks below a root
static const NSTimeInterval kSizeGap = 60;      // a stale size is walked again at most this often per worktree
static const NSTimeInterval kUnverifiedGap = 60;    // issue #318: at most one unknown row per path and why this often
static const NSUInteger kUnverifiedKept = 256;      // the paths and whys that gap is kept for, at most
static const NSUInteger kUnverifiedPathMax = 1024;  // the longest path an unknown row holds, in UTF-16 units

NSString *const MMLogUnverifiedTable = @"unverified";

/// Issue #318, section 4: the queue the rows of MMLogUnverifiedTable are written on, so a fresh read never waits on
/// SQLite and writes no row while it holds a lock. saveCaches waits for it.
static dispatch_queue_t UnverifiedLogQueue(void) { return MMQueue(@"core", @"git.unverified", QOS_CLASS_UTILITY); }

/// The folders a walk never enters, from WorkForest's caches list.
static NSArray<NSString *> *SkipNames(void) {
    return @[@"node_modules", @".next", @".nuxt", @".svelte-kit", @".turbo", @".parcel-cache", @".vite", @".cache", @"dist",
             @"build", @"out", @"coverage", @".output", @"target", @"_build", @"deps", @".venv", @"venv", @"__pycache__",
             @".pytest_cache", @".mypy_cache", @".gradle", @"Pods", @"DerivedData", @".expo", @".angular", @".elixir_ls",
             @".dart_tool"];
}

/// path is folder or inside it, as text. It allocates nothing: the holder lookups run it per checkout.
static BOOL PathIn(NSString *path, NSString *folder) {
    NSUInteger n = folder.length;
    if (!path.length || !n || ![path hasPrefix:folder]) return NO;
    return path.length == n || [folder characterAtIndex:n - 1] == '/' || [path characterAtIndex:n] == '/';
}

/// Match macOS's /private aliases as text. Foundation can keep /private when a folder below it is unreadable.
static NSString *ScanPath(NSString *path) {
    if (PathIn(path, @"/private/var") || PathIn(path, @"/private/tmp") || PathIn(path, @"/private/etc"))
        return [path substringFromIndex:@"/private".length];
    return path;
}

/// The deepest failed directory containing path. An alias can map a resolved directory back to the configured root.
static NSString *UnreadableScope(NSString *path, NSDictionary<NSString *, NSString *> *scopes) {
    if (!scopes.count || ![path isKindOfClass:NSString.class]) return nil;
    for (NSString *p = ScanPath(path); p.length; p = p.stringByDeletingLastPathComponent) {
        if (scopes[p]) return scopes[p];
        if ([p isEqualToString:@"/"]) break;
    }
    return nil;
}

/// With MINMACS_HOME set, as in a test or the bench, git and size walks run only inside MINMACS_HOME or one of
/// the index's roots. Issue #54 found the bench's real process table led the index to run git in the person's
/// repos. Its review found 3 more git cache entries outside the fixture roots and outside the home folder.
/// D3: and never on a removable or network volume, or in Desktop, Documents, Downloads or iCloud Drive, without
/// Full Disk Access: git's open() there would wait for a privacy prompt nobody answers. Senses/MMVolumes.h.
static BOOL ReadableAt(NSString *path, NSArray<NSString *> *roots) {
    if (MMBackgroundReadWhyNot(path)) return NO;
    NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
    if (!home.length) return YES;
    NSString *p = path.stringByStandardizingPath;
    if (PathIn(p, home.stringByStandardizingPath)) return YES;
    for (NSString *r in roots) if (PathIn(p, r.stringByStandardizingPath)) return YES;
    return NO;
}

#pragma mark - Worktrees

@interface MMWorktree ()
@property (readwrite, copy) NSString *path, *realPath, *repo, *branch, *lockReason, *makerSession, *key;
@property (readwrite) BOOL isMain, locked, missing;
@property (readwrite) MMWorktreeMaker maker;
@end

@implementation MMWorktree

/// Decision 6: who made a worktree, from where it lives.
static MMWorktreeMaker MakerOf(NSString *path) {
    NSString *home = NSHomeDirectory();
    if ([path containsString:@"/.claude/worktrees/"]) return MMMakerClaudeCode;
    if (PathIn(path, [home stringByAppendingPathComponent:@".cursor/worktrees"])) return MMMakerCursor;
    if (PathIn(path, [home stringByAppendingPathComponent:@"conductor/workspaces"])) return MMMakerConductor;
    return MMMakerPerson;
}

+ (instancetype)path:(NSString *)path real:(NSString *)real repo:(NSString *)repo branch:(NSString *)branch locked:(BOOL)locked {
    MMWorktree *w = [MMWorktree new];
    w.path = path; w.repo = repo; w.branch = branch; w.locked = locked;
    w.realPath = real ?: path;
    w.isMain = [path isEqualToString:repo];
    w.maker = MakerOf(path);
    return w;
}

+ (instancetype)path:(NSString *)path repo:(NSString *)repo branch:(NSString *)branch locked:(BOOL)locked {
    // On the queue that stores it: the walk's reply or a read of .git. Issue #121: read again only when the folder
    // or a link on the way changed, not for every checkout on every walk.
    return [self path:path real:MMRealPathKnown(path) ?: path repo:repo branch:branch locked:locked];
}

- (NSString *)description { return [NSString stringWithFormat:@"<MMWorktree %@ %@>", self.path, self.branch ?: @"detached"]; }

@end

/// Issue #318, step 4: w as it is, under another folder key. Reads no file.
static MMWorktree *WithKey(MMWorktree *w, NSString *key) {
    MMWorktree *c = [MMWorktree new];
    c.path = w.path; c.realPath = w.realPath; c.repo = w.repo; c.branch = w.branch; c.lockReason = w.lockReason;
    c.makerSession = w.makerSession; c.isMain = w.isMain; c.locked = w.locked; c.missing = w.missing; c.maker = w.maker;
    c.key = key;
    return c;
}

NSString *MMWorktreeFolderFor(MMWorktree *w, NSString *path) {
    if (PathIn(path, w.path)) return w.path;
    return PathIn(path, w.realPath) ? w.realPath : nil;
}

BOOL MMWorktreeIsAt(MMWorktree *w, NSString *path) {
    return path.length && ([path isEqualToString:w.path] || [path isEqualToString:w.realPath]);
}

NSString *MMWorktreeOtherForm(MMWorktree *w, NSString *path) {
    NSString *from = MMWorktreeFolderFor(w, path);
    NSString *to = from == w.path ? w.realPath : w.path;
    if (!from || !to.length || [from isEqualToString:to] || [from hasSuffix:@"/"]) return path;
    return [to stringByAppendingString:[path substringFromIndex:from.length]];
}

static NSString *Up(NSString *p);   // below: the folder above p

/// The checkouts of one array by name, so a holder lookup walks up path's folders, a few dictionary reads, rather
/// than every checkout. Made once per array: the index and the facts hand out the same array until the next walk.
@interface MMWorktreeNames : NSObject
@property (copy) NSDictionary<NSString *, MMWorktree *> *named;            // path or realPath: the first such entry
@property (copy) NSDictionary<NSString *, NSArray<MMWorktree *> *> *real;  // realPath: its entries, in order
@end
@implementation MMWorktreeNames
@end

static MMWorktreeNames *NamesOf(NSArray<MMWorktree *> *trees) {
    static NSMapTable<NSArray *, MMWorktreeNames *> *made;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    // Issue #122: only an array that cannot change is kept by its address. A mutable array, or an ordered set's
    // .array, which follows its set, copies to a new array; its table is made fresh on every call.
    BOOL keep = [trees copy] == trees;
    MMWorktreeNames *x = nil;
    if (keep) {
        os_unfair_lock_lock(&lock);
        // By the array's address, not -isEqual:, which would compare every checkout of two lists of one length.
        if (!made) made = [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                                   valueOptions:NSPointerFunctionsStrongMemory capacity:4];
        x = [made objectForKey:trees];
        os_unfair_lock_unlock(&lock);
    }
    if (x) return x;
    NSMutableDictionary *named = [NSMutableDictionary new], *real = [NSMutableDictionary new];
    for (MMWorktree *w in trees) {
        if (w.path.length && !named[w.path]) named[w.path] = w;
        if (w.realPath.length && !named[w.realPath]) named[w.realPath] = w;
        if (!w.realPath.length) continue;
        if (!real[w.realPath]) real[w.realPath] = [NSMutableArray new];
        [real[w.realPath] addObject:w];
    }
    x = [MMWorktreeNames new];
    x.named = named; x.real = real;
    if (!keep) return x;
    os_unfair_lock_lock(&lock);
    [made setObject:x forKey:trees];
    os_unfair_lock_unlock(&lock);
    return x;
}

MMWorktree *MMWorktreeHolding(NSArray<MMWorktree *> *trees, NSString *path) {
    // path in resolved form, through the deepest name of a checkout that holds it. Then the deepest checkout by its
    // resolved path, so a checkout that only .git/worktrees names, nested in one walked by a link, still wins. Of two
    // entries of one folder, the one named the way path is, as the graph picks. A mutable array may change under a
    // cache, so it is scanned, below.
    if (!path.length) return nil;
    if (![trees isKindOfClass:NSMutableArray.class]) {
        MMWorktreeNames *x = NamesOf(trees);
        NSString *real = nil;
        for (NSString *p = path; p.length && !real; p = Up(p)) {
            MMWorktree *w = x.named[p];
            if (w) real = [p isEqualToString:w.path] ? MMWorktreeOtherForm(w, path) : path;
        }
        for (NSString *p = real; p.length; p = Up(p)) {
            NSArray<MMWorktree *> *c = x.real[p];
            if (!c) continue;
            for (MMWorktree *w in c) if (PathIn(path, w.path)) return w;
            return c.firstObject;
        }
        return nil;
    }
    NSString *real = nil;
    for (MMWorktree *w in trees) {
        NSString *f = MMWorktreeFolderFor(w, path);
        if (f) { real = [f isEqualToString:w.path] ? MMWorktreeOtherForm(w, path) : path; break; }
    }
    if (!real) return nil;
    MMWorktree *best = nil;
    for (MMWorktree *w in trees) {
        if (!PathIn(real, w.realPath)) continue;
        if (!best || w.realPath.length > best.realPath.length) best = w;
        // Of two entries of one folder, the one named the way path is, as the graph picks.
        else if ([w.realPath isEqualToString:best.realPath] && PathIn(path, w.path) && !PathIn(path, best.path)) best = w;
    }
    return best;
}

/// The folder above p, nil at the top.
static NSString *Up(NSString *p) {
    NSRange r = [p rangeOfString:@"/" options:NSBackwardsSearch];
    return r.location == NSNotFound || r.location == 0 ? nil : [p substringToIndex:r.location];
}

/// The pairs [kept, real] of the roots and the checkouts as one table, kept to real; of two pairs with one kept folder
/// the first. Made once per walk, so a path resolves by walking up its folders, not by trying every pair.
static NSDictionary<NSString *, NSString *> *PairMap(NSArray<NSArray<NSString *> *> *pairs) {
    NSMutableDictionary *m = [NSMutableDictionary new];
    for (NSArray<NSString *> *p in pairs) if (p[0].length && ![p[0] hasSuffix:@"/"] && !m[p[0]]) m[p[0]] = p[1];
    return m;
}

/// The resolved form of path, as text: the deepest pair's kept folder that holds it swapped for its resolved one.
/// FSEvents names resolved paths.
static NSString *Resolved(NSString *path, NSDictionary<NSString *, NSString *> *pairs) {
    if (!pairs.count) return path;
    for (NSString *p = path; p.length; p = Up(p)) {
        NSString *real = pairs[p];
        if (real && [real isKindOfClass:NSString.class]) return [real stringByAppendingString:[path substringFromIndex:p.length]];
    }
    return path;
}

/// A changed folder as FSEvents or a caller names it, in its resolved form. A path as kept resolves through the pairs.
/// One no pair holds is resolved already, as FSEvents names it: standardized, with the /private that standardizing drops.
static NSString *ResolvedForm(NSString *raw, NSDictionary<NSString *, NSString *> *pairs) {
    NSString *s = raw.stringByStandardizingPath, *r = Resolved(s, pairs);
    if (![r isEqualToString:s] || !raw.isAbsolutePath) return r;
    return [raw hasPrefix:@"/private/"] && ![s hasPrefix:@"/private/"] ? [@"/private" stringByAppendingString:s] : s;
}

static NSString *ReadLine(NSString *path) { return MMReadLine(path, NULL); }

static NSString *BranchIn(NSString *gitDir) {
    NSString *head = ReadLine([gitDir stringByAppendingPathComponent:@"HEAD"]);
    return [head hasPrefix:@"ref: refs/heads/"] ? [head substringFromIndex:16] : nil;
}

/// The checkout at dir, read from its .git, or nil when dir holds no .git.
static MMWorktree *CheckoutAt(NSString *dir) {
    NSString *dotgit = [dir stringByAppendingPathComponent:@".git"];
    struct stat st;   // stat, not NSFileManager, issue #54: once per worktree on every update pass
    if (stat(dotgit.fileSystemRepresentation, &st) != 0) return nil;
    if (S_ISDIR(st.st_mode)) return [MMWorktree path:dir repo:dir branch:BranchIn(dotgit) locked:NO];
    NSString *line = ReadLine(dotgit);
    if (![line hasPrefix:@"gitdir: "]) return nil;
    NSString *gitDir = [line substringFromIndex:8];
    if (![gitDir hasPrefix:@"/"]) gitDir = [dir stringByAppendingPathComponent:gitDir];   // "~/x" is relative, as git reads it
    gitDir = gitDir.stringByStandardizingPath;
    NSString *common = ReadLine([gitDir stringByAppendingPathComponent:@"commondir"]);
    if (!common.length) return nil;   // a submodule, which is not a worktree
    if (![common hasPrefix:@"/"]) common = [gitDir stringByAppendingPathComponent:common];
    common = common.stringByStandardizingPath;
    NSString *repo = [common.lastPathComponent isEqualToString:@".git"] ? common.stringByDeletingLastPathComponent : common;
    BOOL locked = stat([gitDir stringByAppendingPathComponent:@"locked"].fileSystemRepresentation, &st) == 0;
    return [MMWorktree path:dir repo:repo branch:BranchIn(gitDir) locked:locked];
}


#pragma mark - The index

static dispatch_queue_t ReposQueue(void) { return MMQueue(@"core", @"repos", QOS_CLASS_UTILITY); }
static dispatch_queue_t GitQueue(void) { return MMQueue(@"core", @"git", QOS_CLASS_UTILITY); }
static const void *const kFreshKey = &kFreshKey;
/// core.git.fresh, with kFreshKey set on it, which MMGitOnFreshRead finds there.
static dispatch_queue_t FreshQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = MMQueue(@"core", @"git.fresh", QOS_CLASS_UTILITY);
        dispatch_queue_set_specific(q, kFreshKey, (void *)kFreshKey, NULL);
    });
    return q;
}
BOOL MMGitOnFreshRead(void) { return dispatch_get_specific(kFreshKey) == kFreshKey; }

/// The folders an FSEvents callback drops before it reaches the index. FSEvents takes at most 8 exclusion paths,
/// so MMFolderWatch filters these names in the callback, per research track B.
static NSArray<NSString *> *WatchSkip(void) {
    return @[@"node_modules", @".git/objects", @"DerivedData", @".next", @"target", @".turbo", @".cache"];
}

/// A short stable name for a root, for its stream's saved event id: FNV-1a over the path.
static NSString *RootHash(NSString *root) {
    uint64_t h = 1469598103934665603ULL;
    for (const char *c = root.fileSystemRepresentation; c && *c; c++) { h ^= (uint8_t)*c; h *= 1099511628211ULL; }
    return [NSString stringWithFormat:@"%016llx", h];
}

/// YES when the folder is a git dir or lies in one: the part up to and with "/.git" lands in gitRoot.
static BOOL InGitDir(NSString *dir, NSString **gitRoot, NSString **rest) {
    NSRange r = [dir rangeOfString:@"/.git"];
    while (r.location != NSNotFound) {
        NSUInteger end = NSMaxRange(r);
        if (end == dir.length || [dir characterAtIndex:end] == '/') {
            *gitRoot = [dir substringToIndex:end];
            *rest = [dir substringFromIndex:end];
            return YES;
        }
        r = [dir rangeOfString:@"/.git" options:0 range:NSMakeRange(end, dir.length - end)];
    }
    return NO;
}

#ifdef MM_TESTS
MMRepoIndexStep MMRepoIndexTestStep;
#endif

@implementation MMRepoIndex {
    NSArray<NSString *> *_roots;
    NSSet<NSString *> *_unverifiedRoots;  // built-in defaults in a guarded folder, not known to exist, issue #311
    NSArray<NSString *> *_realRoots;   // each root resolved by the last walk, in the same order
    NSArray<MMWorktree *> *_trees;     // deepest path first
    NSArray<NSDictionary *> *_unreadableRoots;
    NSDictionary<NSString *, NSString *> *_pairs;              // kept to resolved, of each root and checkout
    NSArray<NSString *> *_pairRoots;                           // the resolved roots of the walk that made _pairs
    NSDictionary<NSString *, NSDictionary *> *_realDirs;       // path: {gitDir, common}, resolved as text
    BOOL _walking, _again;              // a walk is in flight; another was asked for meanwhile
    NSDate *_lastWalk;
    BOOL _walked;                      // a walk ended with an answer
    // Git facts and sizes.
    MMFactCache *_git, *_patchIds, *_sizes;                     // persisted; nil until first used off main
    NSMutableDictionary<NSString *, NSDictionary *> *_dirs;    // path: {gitDir, common}
    NSDictionary<NSString *, id> *_identities;                 // path: MMGitIdentityOf as the last walk listed it, or NSNull
    NSMutableDictionary<NSString *, NSString *> *_keys;        // path: its folder key, as the last walk read it, issue #318
    NSDictionary<NSString *, NSString *> *_saved;              // path: its listed identity, as the git cache keeps it
    NSDictionary<NSString *, id> *_keyIdentities;              // folder key: the identity the last walk listed it with
    NSUInteger _walkGen;                                       // moves on every walk that ends, issue #318
    NSMutableDictionary<NSString *, id> *_facts;               // folder key: MMGitFacts, or NSNull when it holds none
    NSMutableDictionary<NSString *, MMWorktree *> *_marked;    // fingerprints to read in the next pass
    NSMutableSet<NSString *> *_dropped;                        // status layers a change dropped
    NSObject *_statusLock;                                     // a drop, and updateOne's read or write of the status, one at a time
    // A folder's names share its status, so a drop through one name must reach a read through another. Under the lock on
    // self, inside _statusLock where a status is read or written.
    NSUInteger _statusTick;                                    // moves on every status drop
    NSMutableDictionary<NSString *, NSNumber *> *_statusDrops; // folder key: _statusTick at its last drop
    NSMutableDictionary<NSString *, NSNumber *> *_statusKept;  // folder key: its last drop's tick when the status kept there was taken
    NSMutableDictionary<NSString *, NSDate *> *_sizeAsked;
    NSMutableArray *_dones;
    BOOL _updating, _updateAgain;
    NSMutableDictionary<NSString *, NSNumber *> *_counts;
    BOOL _applyingEarly;
    NSArray<MMFolderWatch *> *_watches;
    NSUInteger _watchGen;                                      // moves on every stop
    NSMutableArray<NSArray *> *_early;                         // changes that came before the first walk: [dirs, subtrees]
}

+ (instancetype)shared {
    static MMRepoIndex *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MMRepoIndex new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _dirs = [NSMutableDictionary new]; _facts = [NSMutableDictionary new]; _marked = [NSMutableDictionary new];
        _keys = [NSMutableDictionary new]; _statusDrops = [NSMutableDictionary new]; _statusKept = [NSMutableDictionary new];
        _dropped = [NSMutableSet new]; _sizeAsked = [NSMutableDictionary new]; _dones = [NSMutableArray new];
        _counts = [NSMutableDictionary new]; _early = [NSMutableArray new]; _statusLock = [NSObject new];
    }
    return self;
}

/// The caches read their files when made, so they are made on first use off main.
- (BOOL)loadCaches {
    @synchronized (self) {
        if (_git) return YES;
        if (NSThread.isMainThread) return NO;
        _git = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
        _patchIds = [[MMFactCache alloc] initWithName:@"git.patchids" maxAge:0 persist:YES];
        _sizes = [[MMFactCache alloc] initWithName:@"sizes" maxAge:0 persist:YES];
        return YES;
    }
}

- (void)saveCaches {
    MMFactCache *git, *patchIds, *sizes;
    @synchronized (self) { git = _git; patchIds = _patchIds; sizes = _sizes; }
    [git saveNow]; [patchIds saveNow]; [sizes saveNow];
    dispatch_sync(UnverifiedLogQueue(), ^{});   // section 4: the unknown rows queued so far are in the log
}

- (void)count:(NSString *)key by:(NSInteger)n {
    @synchronized (_counts) { _counts[key] = @([_counts[key] integerValue] + n); }
}

- (NSDictionary<NSString *, NSNumber *> *)stats {
    @synchronized (_counts) { return [_counts copy]; }
}

/// The default roots. MINMACS_ROOTS, colon separated, wins. With MINMACS_HOME set and no MINMACS_ROOTS there are
/// none, so a test never walks the person's folders. Otherwise the core rules' roots list, with WorkForest's
/// defaults, plus the folders where Cursor and Conductor keep their worktrees. unverified gets the built-in defaults
/// kept only because they lie in a guarded folder, so nothing showed they exist, issue #311.
static NSArray<NSString *> *DefaultRoots(NSSet<NSString *> **unverified) {
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    NSMutableArray *out = [NSMutableArray new];
    NSMutableSet *quiet = [NSMutableSet new];
    *unverified = quiet;
    if (env[@"MINMACS_ROOTS"].length) {
        for (NSString *r in [env[@"MINMACS_ROOTS"] componentsSeparatedByString:@":"]) if (r.length) [out addObject:r.stringByStandardizingPath];
        return out;
    }
    NSArray *defaults = @[@"~/Documents/GitHub", @"~/Developer", @"~/code", @"~/src", @"~/Projects", @"~/repos", @"~/dev",
                          @"~/.cursor/worktrees", @"~/conductor/workspaces"];
    if (env[@"MINMACS_HOME"].length) {
#ifdef MM_TESTS
        // A check's stand-in for the built-in defaults, so it never walks the person's folders.
        if (!env[@"MINMACS_TEST_DEFAULT_ROOTS"].length) return out;
        defaults = [env[@"MINMACS_TEST_DEFAULT_ROOTS"] componentsSeparatedByString:@":"];
#else
        return out;
#endif
    }
    NSArray *listed = [[MMRules rulesFor:@"core" defaults:@{@"roots": defaults}] entries:@"roots"];
    for (id r in listed) {
        if (![r isKindOfClass:NSString.class]) continue;
        NSString *p = [r stringByExpandingTildeInPath].stringByStandardizingPath;
        if ([out containsObject:p]) continue;
        // A guarded root stays in the list without opening it. A failed stat is evidence of absence only for ENOENT
        // or ENOTDIR. The worker records other errors, including those below an otherwise readable root.
        // A built-in default kept this way, such as ~/Documents/GitHub, may never have been made.
        if (MMPathGuardedWhy(p)) {
            [out addObject:p];
            if ([defaults containsObject:r]) [quiet addObject:p];
            continue;
        }
        struct stat st;
        if (stat(p.fileSystemRepresentation, &st) == 0 ? S_ISDIR(st.st_mode) : errno != ENOENT && errno != ENOTDIR)
            [out addObject:p];
    }
    return out;
}

- (NSArray<NSString *> *)roots {
    @synchronized (self) {
        if (!_roots) {
            NSSet *unverified;
            _roots = DefaultRoots(&unverified);
            _unverifiedRoots = unverified;
        }
        return _roots;
    }
}

- (void)setRoots:(NSArray<NSString *> *)roots {
    @synchronized (self) { _roots = [roots copy]; _unverifiedRoots = nil; }
}

- (NSArray<MMWorktree *> *)worktrees { @synchronized (self) { return _trees ?: @[]; } }
- (NSArray<NSDictionary *> *)unreadableRoots { @synchronized (self) { return _unreadableRoots ?: @[]; } }

/// The roots and each one resolved, for ReadableAt: a checkout found through .git/worktrees under a root that is a
/// link is named by the resolved path git wrote.
- (NSArray<NSString *> *)readRoots {
    NSArray *roots = self.roots;
    @synchronized (self) { return _realRoots.count ? [roots arrayByAddingObjectsFromArray:_realRoots] : roots; }
}

/// path as text in its resolved form, through the pairs of the last walk.
- (NSString *)resolved:(NSString *)path {
    NSDictionary *pairs;
    @synchronized (self) { pairs = _pairs; }
    return Resolved(path, pairs);
}
- (BOOL)walked { @synchronized (self) { return _walked; } }

#pragma mark Walks

/// YES when a change in dir can add or remove a checkout: a .git folder, or a folder near a root that is not inside
/// a known checkout. Edits inside a project change nothing here.
- (BOOL)matters:(NSString *)dir {
    // Issue #101: every path here is compared in its resolved form, which FSEvents gives for a root that is a link.
    // The pairs, the git dirs and the resolved roots come from one finished walk, read in one lock.
    NSArray *realRoots;
    NSDictionary *real, *pairs;
    @synchronized (self) { pairs = _pairs; real = _realDirs; realRoots = _pairRoots; }
    if (!realRoots) realRoots = self.roots;   // before the first walk ends
    dir = ResolvedForm(dir, pairs);
    if ([dir hasSuffix:@"/.git/worktrees"]) return YES;   // git worktree add, remove or prune
    if ([dir.lastPathComponent isEqualToString:@".git"]) {
        // A known repo's .git changes on every commit and index write, which adds no checkout.
        for (NSDictionary *d in real.allValues) if ([d[@"common"] isEqualToString:dir]) return NO;
        return YES;
    }
    if ([dir containsString:@"/.git/"]) return NO;
    for (MMWorktree *w in self.worktrees) if (PathIn(dir, w.realPath)) return NO;
    for (NSString *r in realRoots) {
        if (!PathIn(dir, r)) continue;
        NSInteger depth = (NSInteger)[dir substringFromIndex:r.length].pathComponents.count - 1;
        if (depth < kRootDepth) return YES;
    }
    return NO;
}

- (void)refresh:(NSSet<NSString *> *)changedDirs {
    [self refresh:changedDirs coldCLI:NO];
}

- (void)refreshForColdCLI {
    [self refresh:nil coldCLI:YES];
}

- (void)refresh:(NSSet<NSString *> *)changedDirs coldCLI:(BOOL)coldCLI {
    if (changedDirs) {
        BOOL any = NO;
        for (NSString *d in changedDirs) if ([self matters:d]) { any = YES; break; }
        if (!any) return;
    }
#ifdef MM_TESTS
    if (MMRepoIndexTestStep) MMRepoIndexTestStep(@"walk-request", @"");
#endif
    @synchronized (self) {
        if (_walking) { _again = YES; return; }
        NSTimeInterval since = _lastWalk ? -_lastWalk.timeIntervalSinceNow : INFINITY;
        if (changedDirs && since < kWalkGap) {
            // Folders still change. One walk runs when the gap has passed.
            _walking = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kWalkGap - since) * NSEC_PER_SEC)),
                           ReposQueue(), ^{ [self walkForColdCLI:coldCLI]; });
            return;
        }
        _walking = YES;
    }
    dispatch_async(ReposQueue(), ^{ [self walkForColdCLI:coldCLI]; });
}

/// One walk in the worker. _walking is YES while it runs.
- (void)walkForColdCLI:(BOOL)coldCLI {
    [self count:@"walks" by:1];
    NSArray *roots = self.roots;
    // Each root resolved once per walk, off main, so a change under a root that is a link maps to its checkouts.
    // A root on a removable or network volume, or in Documents and the like, is neither resolved nor walked without
    // Full Disk Access, D3: it keeps its own path, so the pairs by index still line up.
    NSMutableArray *realRoots = [NSMutableArray new], *walkRoots = [NSMutableArray new];
    NSMutableDictionary *unreadable = [NSMutableDictionary new];
    for (NSString *r in roots) {
        if (MMBackgroundReadWhyNot(r)) { unreadable[r] = @(EACCES); [realRoots addObject:r]; continue; }
        char real[PATH_MAX];
        [realRoots addObject:realpath(r.fileSystemRepresentation, real) ? @(real) : r];
        [walkRoots addObject:r];
    }
    @synchronized (self) { _realRoots = realRoots; }
    if (!walkRoots.count) {
        [self finish:@[] dirs:@{} identities:@{} roots:roots realRoots:realRoots unreadable:unreadable discoveryErrors:@{}
              coldCLI:coldCLI];
        return;
    }
    [MMSharedWorker() findWorktrees:walkRoots skip:SkipNames() reply:^(NSArray<NSDictionary *> *found, NSDictionary *failed,
                                                                    NSDictionary *discoveryErrors, NSError *error) {
        if (!found) {   // the worker failed: keep what was known
            @synchronized (self) { self->_walking = NO; self->_lastWalk = NSDate.date; }
            [self count:@"walksDone" by:1];
            return;
        }
        NSMutableArray *trees = [NSMutableArray new];
        NSMutableDictionary *dirs = [NSMutableDictionary new], *identities = [NSMutableDictionary new];
        for (NSDictionary *e in found) {
            if (![e isKindOfClass:NSDictionary.class] || ![e[@"path"] isKindOfClass:NSString.class]) continue;
            identities[e[@"path"]] = [e[@"identity"] isKindOfClass:NSString.class] ? e[@"identity"] : NSNull.null;
            [trees addObject:[MMWorktree path:e[@"path"] repo:e[@"repo"] ?: e[@"path"]
                                       branch:[e[@"branch"] isKindOfClass:NSString.class] ? e[@"branch"] : nil
                                       locked:[e[@"locked"] boolValue]]];
            if ([e[@"gitDir"] isKindOfClass:NSString.class] && [e[@"common"] isKindOfClass:NSString.class]) {
                NSMutableDictionary *d = [@{@"gitDir": e[@"gitDir"], @"common": e[@"common"]} mutableCopy];
                if ([e[@"discoveredBy"] isKindOfClass:NSString.class]) d[@"discoveredBy"] = e[@"discoveredBy"];
                dirs[e[@"path"]] = d;
            }
        }
        [unreadable addEntriesFromDictionary:failed];
        [self finish:trees dirs:dirs identities:identities roots:roots realRoots:realRoots unreadable:unreadable
     discoveryErrors:discoveryErrors coldCLI:coldCLI];
    }];
}

static NSString *ScanScope(NSString *path, NSDictionary *names, NSDictionary *scopes) {
    return UnreadableScope(path, scopes) ?: UnreadableScope(names[@"real"], scopes) ?: UnreadableScope(names[@"repo"], scopes);
}

/// The walk follows symlinks through configured roots, whose physical paths are already known.
static NSDictionary *InventoryWithResolvedDiscovery(NSDictionary *names, NSDictionary *aliases) {
    NSString *source = names[@"discoveredBy"];
    if (![source isKindOfClass:NSString.class] || [names[@"realDiscoveredBy"] isKindOfClass:NSString.class]) return names;
    NSString *resolved = Resolved(source, aliases);
    if ([ScanPath(resolved) isEqualToString:ScanPath(source)]) return names;
    NSMutableDictionary *entry = [names mutableCopy];
    entry[@"realDiscoveredBy"] = resolved;
    return entry;
}

/// A missing linked checkout can be hidden by its source checkout, its catalog or its own backpointer.
static NSString *DiscoveryScope(NSString *path, NSDictionary *names, NSDictionary *aliases, NSDictionary *scopes,
                                NSDictionary *discovery, NSDictionary *repos) {
    NSString *source = [names[@"discoveredBy"] isKindOfClass:NSString.class] ? names[@"discoveredBy"] : nil;
    NSString *scope = UnreadableScope(source, scopes) ?: UnreadableScope(names[@"realDiscoveredBy"], scopes)
                      ?: UnreadableScope(Resolved(source, aliases), scopes);
    if (scope || !discovery.count) return scope;
    NSString *gitDir = names[@"gitDir"], *repo = source ?: names[@"repo"];
    if ([gitDir isKindOfClass:NSString.class]) {
        NSString *admin = ScanPath(Resolved(gitDir, aliases));
        return discovery[[admin stringByAppendingPathComponent:@"gitdir"]] ?: discovery[admin.stringByDeletingLastPathComponent];
    }
    // Older inventories have the repository but no gitDir to identify the exact backpointer.
    return [repo isKindOfClass:NSString.class] && ![path isEqualToString:repo] ? repos[ScanPath(Resolved(repo, aliases))] : nil;
}

static NSString *ScanReason(NSNumber *error, NSString *guard) {
    if (error.intValue == EACCES || error.intValue == EPERM)
        return guard ? @"Check Full Disk Access for MinMacs and the folder's permissions."
                     : @"Permission to read this folder was denied.";
    return [NSString stringWithFormat:@"The scan stopped with %@.", @(strerror(error.intValue))];
}

NSString *MMUnreadableWorktreeRootWords(NSDictionary *row) {
    NSNumber *count = row[@"lastKnownCheckouts"];
    NSString *last = count == (id)NSNull.null ? @"" : [NSString stringWithFormat:@" %@ checkout%@ last seen.", count, count.intValue == 1 ? @"" : @"s"];
    return [NSString stringWithFormat:@"%@ is not readable. %@%@", [row[@"path"] stringByAbbreviatingWithTildeInPath], row[@"reason"], last];
}

/// Store the last observed checkout names for reporting, without taking their old git facts back into the graph.
/// The same file remembers which failures were already reported in each access context, including across restarts.
- (NSArray<NSDictionary *> *)recordScan:(NSMutableArray<MMWorktree *> *)trees dirs:(NSDictionary<NSString *, NSDictionary *> *)dirs
                                  roots:(NSArray<NSString *> *)roots
                              realRoots:(NSArray<NSString *> *)realRoots unreadable:(NSDictionary<NSString *, NSNumber *> *)unreadable
                        discoveryErrors:(NSDictionary<NSString *, NSNumber *> *)discoveryErrors
                               coldCLI:(BOOL)coldCLI keeping:(NSMutableSet<NSString *> *)kept canPrune:(BOOL *)canPrune {
    *canPrune = NO;
    if (!roots.count) return @[];
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray new], *newlyUnreadable = [NSMutableArray new];
    NSDictionary *real = [NSDictionary dictionaryWithObjects:realRoots forKeys:roots];
    MMStateFile *file = [MMStateFile fileNamed:@"repo-scan" expert:@"workforest"];
    // Keep the existing key for app notices so a cold scan also preserves pre-upgrade app denials.
    NSString *failureKey = coldCLI ? @"unreadableCLI" : @"unreadable";
    NSSet<NSString *> *unverified;
    @synchronized (self) { unverified = _unverifiedRoots; }
    id (^scan)(id) = ^id(id disk) {
        NSDictionary *previous = [disk isKindOfClass:NSDictionary.class] ? disk : @{};
        NSDictionary *oldTrees = [previous[@"trees"] isKindOfClass:NSDictionary.class] ? previous[@"trees"] : nil;
        NSDictionary *oldReal = [previous[@"resolvedRoots"] isKindOfClass:NSDictionary.class] ? previous[@"resolvedRoots"] : @{};
        NSArray *oldFailures = [previous[failureKey] isKindOfClass:NSArray.class] ? previous[failureKey] : @[];
        NSMutableDictionary *scopes = [NSMutableDictionary new], *aliases = [real mutableCopy];
        for (NSString *p in unreadable) scopes[ScanPath(p)] = p;
        for (NSString *root in roots) {
            if (!unreadable[root]) continue;
            NSString *resolved = real[root];
            if ([resolved isEqualToString:root] && [oldReal[root] isKindOfClass:NSString.class]) resolved = oldReal[root];
            aliases[root] = resolved;
            NSString *standard = ScanPath(resolved);
            if (!scopes[standard]) scopes[standard] = root;
        }
        NSMutableDictionary *reported = [unreadable mutableCopy];
        NSMutableDictionary *discovery = [NSMutableDictionary new], *deniedRepos = [NSMutableDictionary new];
        NSMutableDictionary *displayPaths = [NSMutableDictionary new], *reportKeys = [NSMutableDictionary new];
        for (NSString *path in [discoveryErrors.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *catalog = [path.lastPathComponent isEqualToString:@"gitdir"] ? Up(Up(path)) : path;
            NSString *resolved = [catalog.stringByResolvingSymlinksInPath stringByAppendingString:[path substringFromIndex:catalog.length]];
            NSString *key = ScanPath(resolved);
            NSString *display = displayPaths[key];
            if (!display) {
                displayPaths[key] = display = path;
                reported[display] = discoveryErrors[path];
                reportKeys[display] = key;
            }
            discovery[ScanPath(Resolved(path, aliases))] = display;
            discovery[key] = display;
            NSString *gitDir = catalog.stringByDeletingLastPathComponent;
            NSString *main = ScanPath(Resolved(gitDir.stringByDeletingLastPathComponent, aliases));
            NSString *common = gitDir.stringByResolvingSymlinksInPath;
            NSString *repo = ScanPath([common.lastPathComponent isEqualToString:@".git"] ? common.stringByDeletingLastPathComponent : common);
            if (!deniedRepos[main]) deniedRepos[main] = display;
            if (!deniedRepos[repo]) deniedRepos[repo] = display;
        }
        NSMutableSet *seen = [NSMutableSet new];
        if (reported.count) for (MMWorktree *w in trees) [seen addObject:ScanPath(w.realPath)];
        NSMutableDictionary *inventory = [NSMutableDictionary new];
        NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *counts = [NSMutableDictionary new];
        NSMutableSet<NSString *> *deniedPaths = [NSMutableSet new];
        // Before this file existed, only the caches held checkout paths. A partial scan cannot verify every path.
        NSMutableSet *oldPaths = [NSMutableSet setWithArray:oldTrees.allKeys ?: @[]];
        if (!oldTrees && reported.count) {
            [oldPaths addObjectsFromArray:_git.keys];
            [oldPaths addObjectsFromArray:_sizes.keys];
        }
        for (NSString *path in oldPaths) {
            NSDictionary *names = [oldTrees[path] isKindOfClass:NSDictionary.class] ? oldTrees[path] : @{};
            // An older inventory can still resolve its source through the roots it last scanned.
            names = InventoryWithResolvedDiscovery(names, oldReal);
            NSString *scope = ScanScope(path, names, scopes);
            NSString *resolved = [names[@"real"] isKindOfClass:NSString.class] ? names[@"real"] : path;
            if (!scope && reported.count && ![seen containsObject:ScanPath(resolved)])
                scope = DiscoveryScope(path, names, aliases, scopes, discovery, deniedRepos);
            // Keep unresolved cache-only paths across partial scans without assigning them to a denial count.
            if (!scope && !(reported.count && !names.count)) continue;
            inventory[path] = names;
            [kept addObject:path];
            if (!scope) continue;
            NSMutableSet *namesSeen = counts[scope];
            if (!namesSeen) counts[scope] = namesSeen = [NSMutableSet new];
            [namesSeen addObject:ScanPath(resolved)];
            [deniedPaths addObject:ScanPath(path)];
            [deniedPaths addObject:ScanPath(resolved)];
        }
        // A cache can still use an older path spelling for a checkout in the inventory.
        if (reported.count) {
            for (NSArray *keys in @[_git.keys ?: @[], _sizes.keys ?: @[]])
                for (NSString *path in keys)
                    if ([deniedPaths containsObject:ScanPath(path)] || UnreadableScope(path, scopes)) [kept addObject:path];
        }
        NSMutableIndexSet *blocked = [NSMutableIndexSet new];
        [trees enumerateObjectsUsingBlock:^(MMWorktree *w, NSUInteger i, BOOL *stop) {
            NSMutableDictionary *names = [@{@"real": w.realPath, @"repo": w.repo} mutableCopy];
            if (ScanScope(w.path, names, scopes)) [blocked addIndex:i];
            else {
                if (!w.isMain) {
                    names[@"gitDir"] = dirs[w.path][@"gitDir"];
                    names[@"discoveredBy"] = dirs[w.path][@"discoveredBy"];
                }
                inventory[w.path] = InventoryWithResolvedDiscovery(names, aliases);
            }
        }];
        [trees removeObjectsAtIndexes:blocked];
        NSMutableArray *failureIDs = [NSMutableArray new];
        for (NSString *path in [reported.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSSet *last = counts[path];
            NSString *guard = MMPathGuardedWhy(path);
            if (!last.count && !guard && ![roots containsObject:path] && !reportKeys[path]) continue;
            // Issue #311: a built-in default that a guard kept unread, such as ~/Documents/GitHub without Full Disk
            // Access, may not exist. With no checkout seen there before, its denial is no failure to report.
            if (!last.count && guard && [unverified containsObject:path] && MMBackgroundReadWhyNot(path)) continue;
            NSDictionary *row = @{@"path": path, @"state": @"not readable", @"reason": ScanReason(reported[path], guard),
                                  @"lastKnownCheckouts": last.count ? @(last.count) : NSNull.null};
            [rows addObject:row];
            NSString *identifier = reportKeys[path] ?: path;
            [failureIDs addObject:identifier];
            if (![oldFailures containsObject:identifier] && ![oldFailures containsObject:path]) [newlyUnreadable addObject:row];
        }
        NSMutableDictionary *next = [previous mutableCopy];
        next[@"trees"] = inventory;
        next[@"resolvedRoots"] = aliases;
        next[failureKey] = failureIDs;
        return [next isEqual:previous] ? nil : next;
    };
    __block BOOL locked = NO;
    BOOL saved = [file update:^id(id disk) {
        locked = YES;
        return scan(disk);
    }];
    // An unlocked read can supply counts and filter the live list. A saved inventory allows pruning and notices.
    if (!locked) scan([file read]);
    if (saved) {
        for (NSDictionary *row in newlyUnreadable)
            MMNotice(@"workforest", @"Worktree Root Is Not Readable", MMUnreadableWorktreeRootWords(row));
    }
    *canPrune = saved;
    return rows;
}

/// known holds the git dirs the worker read on its walk, and listed the identities it read with them, NSNull for one it
/// could not. The others are read here.
- (void)finish:(NSArray<MMWorktree *> *)trees dirs:(NSDictionary<NSString *, NSDictionary *> *)known
    identities:(NSDictionary<NSString *, id> *)listed roots:(NSArray<NSString *> *)roots
     realRoots:(NSArray<NSString *> *)realRoots unreadable:(NSDictionary<NSString *, NSNumber *> *)unreadable
discoveryErrors:(NSDictionary<NSString *, NSNumber *> *)discoveryErrors coldCLI:(BOOL)coldCLI {
    // Issue #101: a root that is a link gives a linked worktree twice, once from the walk and once from
    // .git/worktrees, where git wrote the resolved path, and a link listed beside its target gives every checkout
    // twice. Both entries stay, as before: the graph names an owner by the entry whose path the process, session or
    // finding names, so dropping either would move ids. The readers that count go by WorkForest's one finding per
    // folder, and a change marks every entry of its folder.
    NSMutableArray *sorted = [[trees sortedArrayUsingComparator:^NSComparisonResult(MMWorktree *a, MMWorktree *b) {
        if (a.path.length != b.path.length) return a.path.length > b.path.length ? NSOrderedAscending : NSOrderedDescending;
        return [a.path compare:b.path];
    }] mutableCopy];
    BOOL caches = roots.count && [self loadCaches];
    NSMutableSet *kept = [NSMutableSet new];
    BOOL canPrune;
    NSArray *unreadableRoots = [self recordScan:sorted dirs:known roots:roots realRoots:realRoots unreadable:unreadable
                               discoveryErrors:discoveryErrors coldCLI:coldCLI keeping:kept canPrune:&canPrune];
    NSMutableArray<NSArray<NSString *> *> *pairs = [NSMutableArray new];
    for (NSUInteger i = 0; i < roots.count && i < realRoots.count; i++)
        if (![roots[i] isEqualToString:realRoots[i]]) [pairs addObject:@[roots[i], realRoots[i]]];
    for (MMWorktree *w in sorted) if (![w.path isEqualToString:w.realPath]) [pairs addObject:@[w.path, w.realPath]];
    NSDictionary<NSString *, NSString *> *pairMap = PairMap(pairs);
    // The git dirs of every worktree, so a change in one maps to its worktrees with no disk read.
    NSMutableDictionary *dirs = [NSMutableDictionary new];
    NSMutableDictionary *realDirs = [NSMutableDictionary new];
    // Issue #318, step 3: the identity each name is listed with, so a fresh read can tell a checkout or git dir
    // replaced since the walk at the same path. Only a walk sets it.
    NSMutableDictionary *identities = [NSMutableDictionary new];
    // Step 4: and the folder key each name maps to, MMGitFolderKeyOf, with the identity in the form the git cache keeps.
    NSMutableDictionary *keys = [NSMutableDictionary new], *keyIdentity = [NSMutableDictionary new], *saved = [NSMutableDictionary new];
    for (MMWorktree *w in sorted) {
        NSDictionary *d = known[w.path] ?: MMGitDirsOf(w.path);
        if (!d) continue;
        dirs[w.path] = d;
        identities[w.path] = listed[w.path] ?: MMGitIdentityOf(w.path, d) ?: NSNull.null;
        realDirs[w.path] = @{@"gitDir": Resolved(d[@"gitDir"], pairMap), @"common": Resolved(d[@"common"], pairMap)};
        NSString *key = MMGitFolderKeyOf(w.path) ?: w.path;
        keys[w.path] = key;
        id was = keyIdentity[key];
        keyIdentity[key] = was && ![was isEqual:identities[w.path]] ? NSNull.null : identities[w.path];
        NSString *keep = [identities[w.path] isKindOfClass:NSString.class] ? MMGitSavedIdentity(identities[w.path], w.path, d) : nil;
        if (keep) saved[w.path] = keep;
    }
    // A folder's names share its key, so its facts and its cache entry, only when the walk listed each with one
    // identity it could read. Otherwise each name stands alone, and nothing is shared between them.
    for (NSString *p in keys.allKeys) if (keyIdentity[keys[p]] == NSNull.null) keys[p] = p;
    NSMutableSet *liveKeys = [NSMutableSet new];
    NSMutableDictionary *keyIdentities = [NSMutableDictionary new];
    for (MMWorktree *w in sorted) {
        w.key = keys[w.path];
        [liveKeys addObject:keys[w.path] ?: w.path];
        if (keys[w.path]) keyIdentities[keys[w.path]] = identities[w.path] ?: NSNull.null;
    }
    NSSet *live = [NSSet setWithArray:[sorted valueForKey:@"path"]];
    BOOL again, changed;
    NSArray<NSArray *> *early;
    @synchronized (self) {
        early = [_early copy]; [_early removeAllObjects]; _applyingEarly = early.count != 0;
        changed = ![[_trees valueForKey:@"path"] isEqual:[sorted valueForKey:@"path"]] ||
                  ![[_trees valueForKey:@"branch"] isEqual:[sorted valueForKey:@"branch"]] ||
                  ![[_trees valueForKey:@"locked"] isEqual:[sorted valueForKey:@"locked"]];
        _trees = [sorted copy];
        _unreadableRoots = [unreadableRoots copy];
        _walked = YES;
        _lastWalk = NSDate.date;
        _walking = NO;
        again = _again;
        _again = NO;
        _dirs = dirs;
        _identities = identities;
        _keys = keys;
        _saved = saved;
        _realDirs = realDirs;
        _pairs = pairMap;
        _pairRoots = realRoots;
        // A key this walk lists with another identity than the last walk, or lists for the first time, or no longer
        // lists with one, may hold another checkout than what memory keeps for it, such as facts a read published
        // before any walk listed it: they go now, before the update pass reads it again, so the walk's identity takes
        // over and no reader sees the other checkout's facts meanwhile. The cached value goes on its first use, by the
        // identity it carries.
        for (NSString *p in _facts.allKeys) {
            id was = _keyIdentities[p], now = keyIdentities[p];
            if (![liveKeys containsObject:p] || ((was || now) && !(was && [was isEqual:now]))) [_facts removeObjectForKey:p];
        }
        _keyIdentities = keyIdentities;
        // A key no checkout maps to any more keeps no drop or status tick. A read still in flight for it was taken before
        // this walk ended, so stillListed: refuses what it would keep.
        for (NSString *k in _statusDrops.allKeys) if (![liveKeys containsObject:k]) [_statusDrops removeObjectForKey:k];
        for (NSString *k in _statusKept.allKeys) if (![liveKeys containsObject:k]) [_statusKept removeObjectForKey:k];
        _walkGen++;
        for (NSString *p in _marked.allKeys) if (![live containsObject:p]) [_marked removeObjectForKey:p];
        // Every fingerprint is read again after a walk. git runs only where one moved.
        for (MMWorktree *w in sorted) _marked[w.path] = w;
    }
    // A linked worktree outside every root has no stream, so a change to its files is never seen.
    // Its status is read again on every walk instead.
    for (MMWorktree *w in sorted) {
        BOOL watched = NO;
        for (NSString *r in roots) if (PathIn(w.path, r.stringByStandardizingPath)) { watched = YES; break; }
        for (NSString *r in realRoots) if (!watched && PathIn(w.realPath, r)) watched = YES;   // the stream of a linked root
        if (!watched) [self dropStatus:w];
    }
    if (caches && canPrune) {
        [_git forget:[kept setByAddingObjectsFromSet:liveKeys]];
        [kept unionSet:live];
        [_sizes forget:kept];
    }
    // A restart's replayed changes may come before the first walk. They apply now that the worktrees are known.
    for (NSArray *e in early) [self invalidate:e[0] == NSNull.null ? nil : e[0] subtrees:[e[1] boolValue]];
    @synchronized (self) { _applyingEarly = NO; }
    [self count:@"walksDone" by:1];
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:MMRepoIndexDidChangeNotification object:self];
    if (sorted.count) [self updateFacts:nil];
    if (again) [self refresh:nil coldCLI:coldCLI];
}

- (MMWorktree *)worktreeAt:(NSString *)path {
    if (!path.length) return nil;
    NSString *p = path.stringByStandardizingPath;
    NSArray *trees = self.worktrees;
    for (MMWorktree *w in trees) if (PathIn(p, w.path)) return w;
    // Issue #101: a process's folder, or a WorkForest finding's path, names a checkout under a root that is a link by
    // its resolved path. A caller that cuts a subfolder from the answer cuts by MMWorktreeFolderFor.
    MMWorktree *held = MMWorktreeHolding(trees, p) ?: MMWorktreeHolding(trees, [self resolved:p]);
    if (held) return held;
    // Not walked: read the .git files above it.
    for (NSString *dir = p; dir.length > 1; dir = dir.stringByDeletingLastPathComponent) {
        MMWorktree *w = CheckoutAt(dir);
        if (w) return w;
    }
    return nil;
}

#pragma mark Changes

/// A change among the worktree's files: its status layer goes, on disk too, so a restart computes it again.
- (void)dropStatus:(MMWorktree *)w {
    BOOL caches = [self loadCaches];
    NSString *key;
    // Issue #84: the mark and the cached fingerprint go in one step. updateOne reads both under the same lock, so it
    // sees a drop whole or not at all, and one change costs one git status. The drop is ticked by the folder key, read
    // in the same lock: a read through another name of the folder, under way, must not keep the status from before it.
    @synchronized (_statusLock) {
        @synchronized (self) {
            key = _keys[w.path] ?: w.path;
            [_dropped addObject:w.path]; _marked[w.path] = w;
            _statusDrops[key] = @(++_statusTick);
        }
        // A second change before git status has answered the first finds the row with its status already dropped. The
        // row is dated again and keeps its history: a change among the files is no reason to read that again. The new
        // date still beats a clean status another writer with a different snapshot saved in between. Only with no row,
        // or a clock set back behind the row's date, does the whole row go, since such a date would not win.
        NSTimeInterval at = 0, now = _git.editTime;
        NSDictionary *v = caches ? [_git peek:key observedAt:&at] : nil;
        if (MMRepoIndexTestStep) MMRepoIndexTestStep(!v ? @"drop:no-row" : v[@"sfp"] ? @"drop:status-there" : @"drop:already-dropped", w.path);
#ifdef MM_REPLAY_OLD
        BOOL again = NO;   // the rule from 476caa3b
#else
        BOOL again = now > at;
#endif
        if ([v isKindOfClass:NSDictionary.class] && (v[@"sfp"] || again)) {
            NSMutableDictionary *m = [v mutableCopy];
            [m removeObjectForKey:@"sfp"];
            [_git setValue:m for:key fingerprint:@"" observedAt:now];
        } else if (caches) {
            [_git drop:key];
        }
    }
    if (!caches) return;
    NSDictionary *size = [_sizes peek:w.path];
    if (size && ![_sizes changed:w.path fingerprint:@"stale"]) return;
    if (size) [_sizes setValue:size for:w.path fingerprint:@"stale"];
}

/// What one changed folder d, resolved, marks: the checkouts whose git dir it is in, to check, else the deepest
/// checkout that holds it, and with subtrees every one below it, to drop.
static void MarkFor(NSString *d, NSArray<MMWorktree *> *trees, NSDictionary<NSString *, NSDictionary *> *dirsOf, BOOL subtrees,
                    NSMutableDictionary<NSString *, MMWorktree *> *check, NSMutableDictionary<NSString *, MMWorktree *> *drop) {
    NSString *gitRoot = nil, *rest = nil;
    if (InGitDir(d, &gitRoot, &rest)) {
        // A worktree's own git dir under .git/worktrees/<name>, or the repo's shared refs and config.
        NSArray *parts = [rest componentsSeparatedByString:@"/"];   // "", "worktrees", name, ...
        NSString *own = parts.count >= 3 && [parts[1] isEqualToString:@"worktrees"] ?
            [[gitRoot stringByAppendingPathComponent:@"worktrees"] stringByAppendingPathComponent:parts[2]] : nil;
        for (MMWorktree *w in trees) {
            NSDictionary *x = dirsOf[w.path];
            if (own ? [x[@"gitDir"] isEqualToString:own] : [x[@"common"] isEqualToString:gitRoot]) check[w.path] = w;
        }
        return;
    }
    // The deepest checkout that holds it, with every other entry of that folder: d's folders up, in the name table.
    MMWorktreeNames *x = NamesOf(trees);
    for (NSString *p = d; p.length; p = Up(p)) {
        NSArray<MMWorktree *> *c = x.real[p];
        if (!c) continue;
        for (MMWorktree *w in c) drop[w.path] = w;
        break;
    }
    if (subtrees) for (MMWorktree *w in trees) if (PathIn(w.realPath, d)) drop[w.path] = w;
}

- (void)invalidate:(NSSet<NSString *> *)dirs subtrees:(BOOL)subtrees {
    NSArray<MMWorktree *> *trees;
    NSDictionary<NSString *, NSDictionary *> *dirsOf;
    NSDictionary *pairs;
    @synchronized (self) {
        if (!_lastWalk) { [_early addObject:@[dirs ?: NSNull.null, @(subtrees)]]; return; }
        trees = _trees ?: @[];
        dirsOf = _realDirs;
        pairs = _pairs;
    }
    NSMutableDictionary<NSString *, MMWorktree *> *check = [NSMutableDictionary new], *drop = [NSMutableDictionary new];
    if (!dirs) for (MMWorktree *w in trees) drop[w.path] = w;
    for (NSString *raw in dirs) {
        // FSEvents names real paths, such as /private/var or the target of a root that is a link, and the walk keeps
        // the paths the roots gave. Issue #101: both sides are compared resolved, as text.
        NSString *d = ResolvedForm(raw, pairs);
        MarkFor(d, trees, dirsOf, subtrees, check, drop);
        // A /tmp or /var form no pair held names the /private folder a checkout resolves to.
        if ([d hasPrefix:@"/tmp/"] || [d hasPrefix:@"/var/"]) MarkFor([@"/private" stringByAppendingString:d], trees, dirsOf, subtrees, check, drop);
    }
    for (MMWorktree *w in drop.allValues) [self dropStatus:w];
    @synchronized (self) { [_marked addEntriesFromDictionary:check]; }
    if (check.count || drop.count) [self updateFacts:nil];
}

#pragma mark Git facts

/// The main checkout's path for the checkout at path with these git dirs: path itself when its git dir is the common
/// one, else the folder that holds the common .git.
static NSString *RepoOf(NSString *path, NSDictionary *dirs) {
    NSString *gitDir = dirs[@"gitDir"], *common = dirs[@"common"];
    if ([gitDir isEqualToString:common]) return path;
    return [common.lastPathComponent isEqualToString:@".git"] ? common.stringByDeletingLastPathComponent : common;
}

/// A change in a known git dir starts no walk, so a branch switch or `git worktree lock` lands here instead.
/// The checkout is read again from its .git files, with no spawn, and replaces the walked one when its branch,
/// its lock or its repo moved. Returns the checkout as the index now holds it, nil when it holds none at path.
- (MMWorktree *)recheckTree:(NSString *)path dirs:(NSDictionary *)dirs files:(NSDictionary *)files {
    // Issue #54: from what updateOne already read, the branch from HEAD in files and the lock with one stat,
    // where CheckoutAt read .git, commondir and HEAD again for every worktree on every pass.
    NSString *gitDir = dirs[@"gitDir"], *common = dirs[@"common"];
    BOOL isMain = [gitDir isEqualToString:common];
    struct stat st;
    BOOL locked = !isMain && stat([gitDir stringByAppendingPathComponent:@"locked"].fileSystemRepresentation, &st) == 0;
    NSString *branch = files[@"branch"];
    // Issue #122: the repo too, so a link pointed from a linked worktree to a main checkout on the same branch, with
    // the same lock, still makes the entry a main checkout.
    NSString *repo = RepoOf(path, dirs);
    MMWorktree *now = nil, *had = nil;
    @synchronized (self) {
        NSUInteger i = 0;
        for (MMWorktree *x in _trees) {
            if ([x.path isEqualToString:path]) {
                BOOL sameBranch = x.branch == branch || [x.branch isEqualToString:branch];
                if (sameBranch && x.locked == locked && [x.repo isEqualToString:repo]) { had = x; break; }
                now = [MMWorktree path:path real:x.realPath repo:repo branch:branch locked:locked];   // no realpath in the lock
                now.key = x.key;
                NSMutableArray *trees = [_trees mutableCopy];
                trees[i] = now;
                _trees = [trees copy];   // immutable, as the holder lookups' name table wants
                break;
            }
            i++;
        }
    }
    if (now) [NSNotificationCenter.defaultCenter postNotificationName:MMRepoIndexDidChangeNotification object:self];
    return now ?: had;
}

/// What followLink: did. Issue #318, step 4.
typedef NS_ENUM(NSInteger, MMFollow) {
    MMFollowNone,      // the link leads where it did
    MMFollowMoved,     // followed: the name keeps its key, or stands alone under its own name
    MMFollowDropped,   // followed, but the name has no key of its own to stand under: its key's facts were dropped
    MMFollowStale,     // a walk ended since gen: nothing changed here, the name is read again
};

/// Issue #122: a link on the way to a checkout was pointed elsewhere after the walk. Its resolved path, its pair and
/// its resolved git dirs follow the link now, not at the next walk, so a change the stream names by the new resolved
/// path reaches it. MMRealPathKnown reads realpath only when a stat on the way changed. gen is the walk generation the
/// caller read its key at; changed is YES when facts it dropped held a checkout.
- (MMFollow)followLink:(MMWorktree *)w since:(NSUInteger)gen changed:(BOOL *)changed {
    NSString *path = w.path, *real = MMRealPathKnown(path);
    if (!real.length || [real isEqualToString:w.realPath]) return MMFollowNone;
    NSDictionary *d = MMGitDirsOf(path);   // outside the lock: it reads .git
    // Issue #318, step 4: a name led to another folder stands alone under its own name until a walk lists it again, so
    // what this pass reads through it is kept under no other name's key. One still at its folder keeps its key. As in
    // updateOne's update pass, a name stands alone only where no listed key is: under a key other than the one it
    // has, which no other listed name uses, or under its own name when no walk listed it there. Otherwise its key's
    // facts are dropped, so nothing the walk listed there stays, and the caller asks for a walk.
    NSString *key = MMGitFolderKeyOf(path);
    MMWorktree *now = nil;
    MMFollow did = MMFollowNone;
    @synchronized (self) {
        if (_walkGen != gen) return MMFollowStale;   // the walk that ended put the name where it is now
        NSUInteger i = 0;
        for (MMWorktree *x in _trees) {
            if (![x.path isEqualToString:path]) { i++; continue; }
            if ([x.realPath isEqualToString:real]) break;   // another pass followed it first
            // Another folder may be another kind of checkout: its repo, so isMain, comes from its own git dirs.
            now = [MMWorktree path:path real:real repo:d ? RepoOf(path, d) : x.repo branch:x.branch locked:x.locked];
            did = MMFollowMoved;
            if (!key || ![key isEqualToString:_keys[path]]) {
                NSString *had = _keys[path] ?: path;
                BOOL alone = ![self keyShared:path besides:path] && (![had isEqualToString:path] || !_keyIdentities[path]);
                if (alone) _keys[path] = path;
                else {
                    did = MMFollowDropped;
                    *changed = _facts[had] && _facts[had] != NSNull.null;
                    [_facts removeObjectForKey:had];
                    [_git drop:had];
                }
            }
            now.key = _keys[path];
            NSMutableArray *trees = [_trees mutableCopy];
            trees[i] = now;
            _trees = [trees copy];   // immutable, as the holder lookups' name table wants
            NSMutableDictionary *pairs = _pairs ? [_pairs mutableCopy] : [NSMutableDictionary new];
            if ([path isEqualToString:real]) [pairs removeObjectForKey:path];
            else pairs[path] = real;
            _pairs = [pairs copy];
            NSMutableDictionary *realDirs = _realDirs ? [_realDirs mutableCopy] : [NSMutableDictionary new];
            if (d) {
                _dirs[path] = d;
                realDirs[path] = @{@"gitDir": Resolved(d[@"gitDir"], _pairs), @"common": Resolved(d[@"common"], _pairs)};
            } else {
                [_dirs removeObjectForKey:path];
                [realDirs removeObjectForKey:path];
            }
            _realDirs = [realDirs copy];
            break;
        }
    }
    if (now) [NSNotificationCenter.defaultCenter postNotificationName:MMRepoIndexDidChangeNotification object:self];
    return did;
}

/// Step 4: YES while what a read that began at walk generation gen took for key still holds. A key listed then must be
/// listed now with the same identity, was: a walk that ended since and lists another checkout there, or no longer lists
/// it, makes the read stale. A key no walk listed then holds only while no walk has ended since. Caller holds the lock
/// on self.
- (BOOL)stillListed:(NSString *)key as:(id)was since:(NSUInteger)gen {
    id now = _keyIdentities[key];
    if (was) return now && [now isEqual:was];
    return !now && _walkGen == gen;
}

/// Step 4: YES when another name the walk listed maps to key, so key holds what that name reads too. Caller holds the
/// lock on self.
- (BOOL)keyShared:(NSString *)key besides:(NSString *)path {
    for (NSString *p in _keys) if (![p isEqualToString:path] && [_keys[p] isEqualToString:key]) return YES;
    return NO;
}

/// Section 4: path as a row holds it, cut to kUnverifiedPathMax units at a character's start.
static NSString *UnverifiedLogPath(NSString *path) {
    if (path.length <= kUnverifiedPathMax) return path;
    return [path substringToIndex:[path rangeOfComposedCharacterSequenceAtIndex:kUnverifiedPathMax].location];
}

/// Section 4: the slots of UnverifiedLogDue, "why\npath" to the seconds of its last row, and the lock on them.
static os_unfair_lock gUnverifiedLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *gUnverifiedLast;

/// Section 4: the slot UnverifiedLogDue keeps for path and why.
static NSString *UnverifiedLogSlot(NSString *path, NSString *why) { return [NSString stringWithFormat:@"%@\n%@", why, path]; }

/// Section 4: the time a row for path and why may be written now, and notes it, else 0. One per path and why a
/// minute, so a caller that asks again and again cannot fill the log. At most kUnverifiedKept are kept; with all of
/// them newer than a minute a new one writes no row, so memory stays bounded too. A row the log does not take gives
/// its time back through UnverifiedLogMissed, so the next unknown read of that path and why tries again.
static double UnverifiedLogDue(NSString *path, NSString *why) {
    NSString *k = UnverifiedLogSlot(path, why);
    double now = (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / NSEC_PER_SEC;
    double due = 0;
    os_unfair_lock_lock(&gUnverifiedLock);
    if (!gUnverifiedLast) gUnverifiedLast = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSNumber *> *last = gUnverifiedLast;
    NSNumber *was = last[k];
    if (!was && last.count >= kUnverifiedKept)
        for (NSString *x in last.allKeys) if (now - last[x].doubleValue >= kUnverifiedGap) [last removeObjectForKey:x];
    if (was ? now - was.doubleValue >= kUnverifiedGap : last.count < kUnverifiedKept) { last[k] = @(now); due = now; }
    os_unfair_lock_unlock(&gUnverifiedLock);
    return due;
}

/// Section 4: the row UnverifiedLogDue let through at time `at` did not reach the log, so its slot goes, unless a
/// later row took it already.
static void UnverifiedLogMissed(NSString *path, NSString *why, double at) {
    NSString *k = UnverifiedLogSlot(path, why);
    os_unfair_lock_lock(&gUnverifiedLock);
    if (gUnverifiedLast[k].doubleValue == at) [gUnverifiedLast removeObjectForKey:k];
    os_unfair_lock_unlock(&gUnverifiedLock);
}

/// Issue #318: a fresh read that cannot confirm which checkout and git dir it read. It answers nil, keeps nothing and
/// changes no name, since only a walk adds or evicts one: it asks for a walk, which reads the git dirs again. Section
/// 4: the log gets a row, {path, why}, as MMLogUnverifiedTable says, and nothing else: no notice and no alert. Only a
/// fresh read comes here, and every caller holds no lock. The row is written on UnverifiedLogQueue, which holds no
/// lock either: unverifiedLogged counts it once SQLite commits it, and one the log does not take frees its slot.
- (MMGitFacts *)unverified:(NSString *)path why:(NSString *)why {
    [self count:@"freshUnverified" by:1];
    NSString *shown = UnverifiedLogPath(path ?: @"");
    double at = shown.length ? UnverifiedLogDue(shown, why) : 0;
    if (at) {
        NSDictionary *body = @{@"path": shown, @"why": why};
        dispatch_async(UnverifiedLogQueue(), ^{
            MMLogWhenOpen(^(MMLog *log) {
                if ([log append:MMLogUnverifiedTable rid:nil expert:@"workforest" subject:shown state:@"unknown" body:body])
                    [self count:@"unverifiedLogged" by:1];
                else UnverifiedLogMissed(shown, why, at);
            });
        });
    }
    [self refresh:nil];
    return nil;
}

/// Issue #318, step 4: an update pass whose git cannot be pinned, as for a checkout another user owns. It runs no git
/// and keeps nothing, so what is cached stays until a pin can be made. A status drop it took is put back.
- (MMGitFacts *)unpinned:(NSString *)path drop:(BOOL)drop {
    [self count:@"pinFailed" by:1];
    if (drop) @synchronized (self) { [_dropped addObject:path]; }
    return nil;
}

/// Issue #318, step 4: YES when identity, read now, is the one a walk listed, NSNull for one it could not read.
static BOOL IsListed(id listed, NSString *identity) {
    return identity ? [listed isEqual:identity] : listed == NSNull.null;
}

/// Reads one worktree's fingerprints and runs git where one moved. Returns the facts, or nil when the path holds
/// no checkout. ran is YES when git ran, changed when the facts differ from the cached ones.
- (MMGitFacts *)updateOne:(MMWorktree *)w force:(BOOL)force ran:(BOOL *)ran changed:(BOOL *)changed {
    NSString *path = w.path;
    *ran = NO; *changed = NO;
    BOOL fresh = force;   // only factsFor:wait:YES forces; a drop below forces the status alone
    NSDictionary *dirs = nil;
    id listed = nil;   // issue #318, step 3: the identity the walk listed path with, read in one lock with its git dirs
    // Step 4: and the folder key with the identity the walk listed it with, and the walk generation, all from one walk.
    // What this pass keeps goes in only while stillListed: holds, checked in one lock with each write: a walk that ended
    // meanwhile and lists another checkout at the key dropped its facts, and a pass that read the one before must not
    // put them back.
    NSString *key;
    id keyListed;
    NSUInteger gen;
    @synchronized (self) {
        dirs = _dirs[path]; listed = _identities[path];
        key = _keys[path] ?: path; keyListed = _keyIdentities[key]; gen = _walkGen;
    }
    NSDictionary *indexedDirs = dirs;
    BOOL readable = ReadableAt(path, [self readRoots]);
    // Issue #318, step 4: a fresh read of a listed name compares the checkout it leads to now with the listed one
    // before a link is followed below, so a name led elsewhere is unknown and stays where the walk put it: a fresh
    // read never moves a name. Step 3 below compares again with the identity this read keeps.
    // One whose git dirs or identity cannot be read now is unknown here too, before anything follows a link or
    // clears what its folder's other names share.
    if (fresh && listed && readable) {
        NSDictionary *now = MMGitDirsOf(path);
        NSString *was = now ? MMGitIdentityOf(path, now) : nil;
        if (!was) return [self unverified:path why:@"unreadable"];
        if (![listed isEqual:was]) {
            [self count:@"freshChangedSinceWalk" by:1];
            return [self unverified:path why:@"changed-since-walk"];
        }
    }
    // A checkout a retargeted link now names is another folder: its git dirs and every fact are read again. Step 4: the
    // name then stands alone under its own name, which no walk listed, so what is read holds only until a walk ends.
    // One with no key of its own to stand under dropped its key's facts there and asks for a walk; one a walk passed
    // meanwhile is read again in the next pass, or is unknown to a fresh read.
    MMFollow followed = readable ? [self followLink:w since:gen changed:changed] : MMFollowNone;
    if (followed == MMFollowStale || followed == MMFollowDropped) {
        if (fresh) return [self unverified:path why:@"moved"];
        if (followed == MMFollowDropped) [self refresh:nil];
        else @synchronized (self) { _marked[path] = w; }
        return nil;
    }
    if (followed == MMFollowMoved) {
        force = YES;
        @synchronized (self) { key = _keys[path] ?: path; }
        keyListed = nil;
    }
    if (readable && (force || !dirs)) dirs = MMGitDirsOf(path);
    // Step 4: an update pass, not only a fresh read, keeps nothing under a key the walk listed when the checkout this
    // name leads to now is not the one listed there: a link pointed elsewhere after followLink: checked it, or at a
    // folder that is gone. Such a key holds what the folder's other names read. As followLink: does, the name then
    // stands alone under its own name until the next walk, and what it leads to now is read there, or marked as none.
    // An update pass starts no walk; one that ends meanwhile makes what this pass reads stale, through gen.
    // A name can stand alone only under a key other than the one it has, and never under a key another listed name
    // uses: its text may be the kernel's name of a shared folder. A checkout replaced at its own path, key == path,
    // has nowhere to go: stillListed: would refuse both what it reads now and the clear, so the old facts would stay.
    // Its key's facts are dropped instead, while the walk that listed them is still the last, and a walk is asked for.
    if (!fresh && readable && keyListed) {
        NSDictionary *now = MMGitDirsOf(path);
        if (!IsListed(keyListed, now ? MMGitIdentityOf(path, now) : nil)) {
            BOOL alone = NO, moved = NO, dropped = NO, stale = NO;
            @synchronized (self) {
                // A walk that ended since gen may list another checkout here, or this name under another key: this
                // pass changes nothing, and the name is read again in the next.
                if (_walkGen != gen) { stale = YES; _marked[path] = w; }
                else if (![key isEqualToString:path] && ![self keyShared:path besides:path]) {
                    alone = YES;
                    if ([_keys[path] isEqualToString:key]) {
                        _keys[path] = path;
                        // The entry carries the key too, so recheckTree: keeps the new one and withFreshGit:of: hands
                        // this name no other name's facts.
                        NSUInteger i = 0;
                        for (MMWorktree *x in _trees) {
                            if ([x.path isEqualToString:path]) {
                                if (![x.key isEqualToString:path]) {
                                    NSMutableArray *trees = [_trees mutableCopy];
                                    trees[i] = WithKey(x, path);
                                    _trees = [trees copy];   // immutable, as the holder lookups' name table wants
                                    moved = YES;
                                }
                                break;
                            }
                            i++;
                        }
                    }
                } else if ([self stillListed:key as:keyListed since:gen]) {
                    dropped = YES;
                    *changed = _facts[key] && _facts[key] != NSNull.null;
                    [_facts removeObjectForKey:key];
                    [_git drop:key];
                }
            }
            // A walk that ended meanwhile listed the folder again and marked its names, so only a drop asks for one.
            if (stale || !alone) {
                if (dropped) [self refresh:nil];
                return nil;
            }
            if (moved) [NSNotificationCenter.defaultCenter postNotificationName:MMRepoIndexDidChangeNotification object:self];
            key = path; keyListed = nil; dirs = now; force = YES;
        }
    }
    if (!dirs || !readable) {
        // A fresh read of a listed name whose git dirs cannot be read again is unknown, and clears nothing. A name
        // that may not be read says nothing about its folder. Nor does one whose key another listed name shares: that
        // name's own pass reads the folder. Only a key this name alone holds is marked as holding no checkout.
        if (fresh && listed && readable) return [self unverified:path why:@"unreadable"];
        // The cache takes only its own lock and calls nothing here, so it is written in this lock, with the check.
        @synchronized (self) {
            if ([self keyShared:key besides:path] || ![self stillListed:key as:keyListed since:gen]) return nil;
            *changed = _facts[key] && _facts[key] != NSNull.null; _facts[key] = NSNull.null;
            [_dropped removeObject:path];
            if (readable) [_git drop:key];
        }
        return nil;
    }
    // Issue #318: the checkout and git dir this fresh read is about, read again before it publishes. git runs pinned
    // to them, so a .git swapped while it runs and swapped back before the check cannot lend it another repo. Every
    // pass reads it, step 4, for the identity the cached value carries.
    NSString *identity = MMGitIdentityOf(path, dirs);
    NSDictionary *pin = fresh ? MMGitPinOf(path, dirs) : nil;
    if (fresh && (!identity || !pin)) return [self unverified:path why:identity ? @"unpinned" : @"unreadable"];
    // Step 4: an update pass pins its git too, so a link flipped A to B and back while git runs cannot read B for A.
    // The pin is made only right before git runs, so a pass that runs none reads no realpath for it. One that cannot
    // be made runs no git and keeps nothing, as a fresh read does: unpinned git could read another folder.
    BOOL pinned = fresh, tookDrop = NO;
    // Step 3: a name the last walk listed must still be the checkout and git dir it was listed with. A .git replaced
    // since, an admin dir pruned and added again, or a root link pointed elsewhere is another checkout under the same
    // text: its git dir changed since it was listed, so it is unknown until the walk this asks for lists it again. A
    // name no walk listed, such as a cold CLI read outside the roots, has only the checks above. listed is taken at
    // the start, so a walk that ends meanwhile and no longer lists path cannot let this read skip the compare.
    if (fresh && listed && ![listed isEqual:identity]) {
        [self count:@"freshChangedSinceWalk" by:1];
        return [self unverified:path why:@"changed-since-walk"];
    }
    [self count:@"fingerprintReads" by:1];
    NSDictionary *files = MMGitReadFiles(dirs[@"gitDir"], dirs[@"common"]);
    // The checkout as it is now, so history reads whether it is a main checkout from the repo it holds today.
    MMWorktree *held = [self recheckTree:path dirs:dirs files:files];
    if (held) w = held;
#ifdef MM_TESTS
    if (MMRepoIndexTestStep) MMRepoIndexTestStep(@"read", path);
#endif
    // Issue #84: the drop is taken here, in one step with the cached status. Taken at the top of this method, a
    // change that came between the two cost two runs of git status: one for the fingerprint the drop had removed,
    // and one more in the next pass for the drop itself.
    // The key's last drop tick is taken with it: the status this read keeps is as new as every drop of the folder up to
    // it, through any name. Only this key's drops count, so a drop in another folder supersedes no read here.
    NSDictionary *old;
    NSUInteger tick;
    NSTimeInterval observedAt = 0;
    @synchronized (_statusLock) {
        old = [_git peek:key observedAt:&observedAt];
        @synchronized (self) {
            tick = _statusDrops[key].unsignedIntegerValue;
            if ([_dropped containsObject:path]) { force = YES; tookDrop = YES; [_dropped removeObject:path]; }
        }
    }
    if (![old isKindOfClass:NSDictionary.class]) old = nil;
    // Step 4: a cached value carries the identity it was read for, in its saved form. One read for another checkout or
    // git dir under this key, as a folder replaced while MinMacs was not running, is dropped, and every layer is read
    // again. A checkout whose identity cannot be read keeps a value with none, as before. One whose identity reads but
    // cannot be saved, on a volume with no UUID, reuses nothing cached and keeps no identity.
    NSString *savedId = identity ? MMGitSavedIdentity(identity, path, dirs) : nil;
    if (old && !(identity ? savedId && [old[@"id"] isEqual:savedId] : old[@"id"] == nil)) old = nil;
    NSString *sfp = MMGitStatusFingerprint(files), *hfp = MMGitHistoryFingerprint(files, w.isMain);
    NSMutableDictionary *counts = [NSMutableDictionary new];
    NSDictionary *status = [old[@"status"] isKindOfClass:NSDictionary.class] ? old[@"status"] : nil;
    NSDictionary *history = [old[@"history"] isKindOfClass:NSDictionary.class] ? old[@"history"] : nil;
    BOOL statusOK = !force && [sfp isEqual:old[@"sfp"]] && [status[@"dirty"] isKindOfClass:NSNumber.class] &&
                    [status[@"untracked"] isKindOfClass:NSNumber.class] && [status[@"dirty"] integerValue] >= 0 &&
                    [status[@"untracked"] integerValue] >= 0;
    if (!statusOK) {
#ifdef MM_TESTS
        if (MMRepoIndexTestStep) MMRepoIndexTestStep(@"status", path);
#endif
        if (!pinned) { pin = MMGitPinOf(path, dirs); pinned = YES; }
        if (!pin) return [self unpinned:path drop:tookDrop];
        // History can finish after another writer invalidates this status.
        observedAt = _git.editTime;
        status = MMGitStatusOf(path, pin, counts); [self count:@"statusRuns" by:1]; *ran = YES;
    }
    BOOL countsKnown = [history[@"unpushed"] isKindOfClass:NSNumber.class] && [history[@"unpushed"] integerValue] >= 0;
    if (countsKnown && files[@"head"] && files[@"defTip"])
        countsKnown = [history[@"notInDefault"] isKindOfClass:NSNumber.class] && [history[@"notInDefault"] integerValue] >= 0 &&
                      [history[@"behindDefault"] isKindOfClass:NSNumber.class] && [history[@"behindDefault"] integerValue] >= 0;
    if (!countsKnown || ![history[@"merged"] isKindOfClass:NSString.class] ||
        (indexedDirs && ![indexedDirs isEqual:dirs]) || ![hfp isEqual:old[@"hfp"]]) {
        if (!pinned) { pin = MMGitPinOf(path, dirs); pinned = YES; }
        if (!pin) return [self unpinned:path drop:tookDrop];
        if (MMRepoIndexTestStep) MMRepoIndexTestStep([NSString stringWithFormat:@"history:%@%@%@", !old ? @"no-row" : !history ? @"no-history" : @"has-history",
            (indexedDirs && ![indexedDirs isEqual:dirs]) ? @",dirs" : @"", [hfp isEqual:old[@"hfp"]] ? @"" : @",hfp"], path);
        history = MMGitHistoryOf(path, files, w.isMain, _patchIds, pin, counts);
        [self count:@"historyRuns" by:1];
        *ran = YES;
    }
    for (NSString *k in counts) [self count:k by:[counts[k] integerValue]];
    NSMutableDictionary *value = [@{@"files": files, @"status": status, @"history": history} mutableCopy];
    if (history[@"merged"]) value[@"hfp"] = hfp;   // retry an unfinished merge comparison
    if ([status[@"dirty"] integerValue] >= 0) value[@"sfp"] = sfp;   // a failed status is asked again next time
    if (savedId) value[@"id"] = savedId;
    *changed = !old || ![old[@"files"] isEqual:files] || ![old[@"status"] isEqual:status] || ![old[@"history"] isEqual:history];
#ifdef MM_TESTS
    if (MMRepoIndexTestStep) MMRepoIndexTestStep(@"write", path);
#endif
    // Issue #318: a .git replaced since the start, at the same path, would give another repo's status under this
    // HEAD, and a pin that names other folders now ran git on what is no longer this checkout. Unknown then, and
    // nothing kept.
    if (fresh) {
        NSDictionary *now = MMGitDirsOf(path);
        if (![now isEqual:dirs] || ![MMGitIdentityOf(path, now) isEqualToString:identity] || ![MMGitPinOf(path, now) isEqual:pin])
            return [self unverified:path why:@"changed-during-read"];
    } else if (keyListed || pinned) {
        // Step 4: and again after git ran, so a link pointed elsewhere while it ran cannot lend the key another
        // checkout's facts: the identity the walk listed, and the pin git ran with, must both still hold. What it read
        // is dropped; the next pass finds the change above and reads it alone.
        NSDictionary *now = MMGitDirsOf(path);
        BOOL moved = keyListed && !IsListed(keyListed, now ? MMGitIdentityOf(path, now) : nil);
        if (!moved && pinned) moved = !now || ![MMGitPinOf(path, now) isEqual:pin];
        if (moved) {
            @synchronized (self) { _marked[path] = w; }
            return nil;
        }
    }
    // Step 5: a fresh answer carries the identity it was verified for, so an action compares it with the live one right
    // before it runs. It is the one object every name of the folder reads, so it is made here, not copied after.
    MMGitFacts *g = fresh ? [MMGitFacts fromValue:value identity:identity] : [MMGitFacts fromValue:value];
    BOOL current, superseded = NO;
    @synchronized (_statusLock) {
        // A change that came while git ran left its drop for the next pass. Until then the status is kept with no
        // fingerprint, as the drop wrote it, so a restart in between computes it again. The drop may have come through
        // another name of the folder, so it is looked up by the key too.
        // A read through another name that took its tick after a drop this read missed kept a newer status already:
        // this one keeps nothing over it, and its name is read again in the next pass.
        // The cache takes only its own lock and calls nothing here, so it is written in this lock, with the check: a
        // walk that ends meanwhile sees either both writes or neither.
        @synchronized (self) {
            current = [self stillListed:key as:keyListed since:gen];
            superseded = current && _statusKept[key].unsignedIntegerValue > tick;
            if (superseded) _marked[path] = w;
            else if (current) {
                if ([_dropped containsObject:path] || _statusDrops[key].unsignedIntegerValue > tick) [value removeObjectForKey:@"sfp"];
                _statusKept[key] = @(tick);
                _facts[key] = g ?: NSNull.null;
                if (!statusOK || ![value isEqual:old])
                    [_git setValue:value for:key fingerprint:@"" observedAt:observedAt];
            }
        }
    }
    if (superseded) {
        *changed = NO;
        return fresh ? [self unverified:path why:@"changed-during-read"] : nil;
    }
    // Step 4: a walk listed another checkout at this key while the pass ran. What it read is dropped, and the walk
    // marked every name for the pass that reads it again; a fresh read is unknown.
    if (!current) return fresh ? [self unverified:path why:@"relisted"] : nil;
    return g;
}

- (void)updateFacts:(void (^)(NSUInteger ran))done {
    @synchronized (self) {
        if (done) [_dones addObject:[done copy]];
        if (_updating) { _updateAgain = YES; return; }
        _updating = YES;
    }
    dispatch_async(GitQueue(), ^{ [self runUpdates]; });
}

/// How many repos an update pass works on at once: half the cores, at most 4, so git children never crowd the Mac.
static size_t UpdateWidth(void) {
    NSUInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
    return (size_t)MAX(1, MIN(4, cores / 2));
}

/// Passes on the git queue until no worktree is marked. A done block runs after the pass that started after it.
- (void)runUpdates {
    [self loadCaches];
    for (;;) {
        NSDictionary<NSString *, MMWorktree *> *marked;
        NSArray *dones;
        @synchronized (self) {
            marked = [_marked copy]; [_marked removeAllObjects];
            dones = [_dones copy]; [_dones removeAllObjects];
            _updateAgain = NO;
        }
        NSDate *t0 = NSDate.date;
        __block _Atomic NSUInteger ran = 0;
        __block _Atomic BOOL anyChanged = NO;
        // Issue #54: the repos in parallel, a few at a time, and each repo's worktrees in turn, so one repo's
        // patch ids are computed once. A cold pass over 300 worktrees in 30 repos ran 2,181 git children one by one.
        NSMutableDictionary<NSString *, NSMutableArray<MMWorktree *> *> *byRepo = [NSMutableDictionary new];
        for (NSString *p in marked) {
            MMWorktree *w = marked[p];
            NSString *repo = w.repo.length ? w.repo : p;
            if (!byRepo[repo]) byRepo[repo] = [NSMutableArray new];
            [byRepo[repo] addObject:w];
        }
        NSArray<NSArray<MMWorktree *> *> *groups = [byRepo.allValues sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
            return a.count > b.count ? NSOrderedAscending : a.count < b.count ? NSOrderedDescending : NSOrderedSame;   // largest first
        }];
        // Each lane is a labeled serial queue of its own, core.git.1 to core.git.4. This queue waits for them.
        __block _Atomic NSUInteger next = 0;
        size_t width = MIN(groups.count, UpdateWidth());
        dispatch_group_t lanes = dispatch_group_create();
        for (size_t lane = 1; lane <= width; lane++)
            dispatch_group_async(lanes, MMQueue(@"core", [NSString stringWithFormat:@"git.%zu", lane], QOS_CLASS_UTILITY), ^{
                for (NSUInteger i; (i = atomic_fetch_add(&next, 1)) < groups.count;)
                    for (MMWorktree *w in groups[i]) @autoreleasepool {
                        BOOL r = NO, c = NO;
                        [self updateOne:w force:NO ran:&r changed:&c];
                        if (r) atomic_fetch_add(&ran, 1);
                        if (c) anyChanged = YES;
                    }
            });
        dispatch_group_wait(lanes, DISPATCH_TIME_FOREVER);
        @synchronized (_counts) {
            _counts[@"lastUpdateMs"] = @((NSInteger)llround(-t0.timeIntervalSinceNow * 1000));
            _counts[@"lastUpdateRan"] = @(ran);
            _counts[@"lastUpdateChecked"] = @(marked.count);
            _counts[@"updates"] = @([_counts[@"updates"] integerValue] + 1);
        }
        if (anyChanged) [NSNotificationCenter.defaultCenter postNotificationName:MMRepoIndexFactsDidChangeNotification object:self];
        for (void (^d)(NSUInteger) in dones) d(ran);
        @synchronized (self) {
            if (!_updateAgain && !_marked.count && !_dones.count) { _updating = NO; return; }
        }
    }
}

- (MMGitFacts *)factsFor:(MMWorktree *)w wait:(BOOL)wait {
    if (!w.path.length) return nil;
    if (wait) {
        if (NSThread.isMainThread) return nil;
        __block MMGitFacts *g = nil;
        dispatch_block_t work = ^{
            [self loadCaches];
            BOOL r = NO, c = NO;
            g = [self updateOne:w force:YES ran:&r changed:&c];
            if (c) [NSNotificationCenter.defaultCenter postNotificationName:MMRepoIndexFactsDidChangeNotification object:self];
        };
        if (MMGitOnFreshRead()) work(); else dispatch_sync(FreshQueue(), work);
        return g;
    }
    id g;
    BOOL marked;
    NSString *key, *saved;
    id keyListed;
    NSUInteger gen;
    @synchronized (self) {
        key = _keys[w.path] ?: w.path; g = _facts[key]; marked = _marked[w.path] != nil; saved = _saved[w.path];
        keyListed = _keyIdentities[key]; gen = _walkGen;
    }
    if (!g && [self loadCaches]) {
        // Facts from the last launch, until this launch has read the fingerprints. Issue #318, step 4: only a value
        // read for the identity the walk listed this name with, so a folder replaced while MinMacs was not running
        // shows nothing until it is read again.
        NSDictionary *v = [_git peek:key];
        g = saved && [v isKindOfClass:NSDictionary.class] && [v[@"id"] isEqual:saved] ? [MMGitFacts fromValue:v] : nil;
        @synchronized (self) {
            // Kept only while a walk that ended meanwhile still maps this name to key, listed as it was when read.
            BOOL current = [(_keys[w.path] ?: w.path) isEqualToString:key] && (_saved[w.path] == saved || [_saved[w.path] isEqual:saved]) &&
                           [self stillListed:key as:keyListed since:gen];
            if (!current) g = nil;
            if (g && !_facts[key]) _facts[key] = g;
            if (!g) _marked[w.path] = w;
        }
        if (!g) marked = YES;
    }
    if (marked) [self updateFacts:nil];
    return g == NSNull.null ? nil : g;
}

#pragma mark Sizes

- (NSDictionary *)sizeFor:(MMWorktree *)w wait:(BOOL)wait {
    NSString *path = w.path;
    if (!path.length || (wait && NSThread.isMainThread) || !ReadableAt(path, [self readRoots])) return nil;
    if (![self loadCaches]) return nil;   // on main before the caches were read
    id cached = [_sizes peek:path];
    NSDictionary *have = [cached isKindOfClass:NSDictionary.class] ? cached : nil;
    BOOL stale = !have || [_sizes changed:path fingerprint:@"ok"];
    if (!wait && !stale) return have;
    if (!wait) {
        @synchronized (self) {
            NSDate *asked = _sizeAsked[path];
            if (asked && -asked.timeIntervalSinceNow < kSizeGap) return have;
            _sizeAsked[path] = NSDate.date;
        }
    }
    dispatch_semaphore_t got = dispatch_semaphore_create(0);
    __block NSDictionary *size = nil;
    [self count:@"sizeWalks" by:1];
    MMFactCache *cache = _sizes;
    [MMSharedWorker() sizeTrees:@[path] reply:^(NSDictionary<NSString *, NSDictionary *> *sizes, NSError *error) {
        NSDictionary *s = [sizes[path] isKindOfClass:NSDictionary.class] ? sizes[path] : nil;
        if (s) [cache setValue:s for:path fingerprint:@"ok"];
        size = s;
        dispatch_semaphore_signal(got);
    }];
    if (!wait) return have;
    dispatch_semaphore_wait(got, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC));
    return size ?: have;
}

#pragma mark Watching

- (void)startWatching {
    if (NSThread.isMainThread) { dispatch_async(ReposQueue(), ^{ [self startWatching]; }); return; }
    NSUInteger gen;
    @synchronized (self) { if (_watches) return; _watches = @[]; gen = _watchGen; }
    NSMutableArray *watches = [NSMutableArray new];
    __weak MMRepoIndex *weak = self;
    for (NSString *root in self.roots) {
        if (MMBackgroundReadWhyNot(root)) continue;   // D3: FSEvents opens the root, and macOS would ask first
        if (![NSFileManager.defaultManager fileExistsAtPath:root]) continue;
        MMFolderWatch *fw = [MMFolderWatch watch:@[root] name:[@"repos." stringByAppendingString:RootHash(root)] skip:WatchSkip()
                                      beforeSave:^BOOL{
            MMRepoIndex *me = weak;
            if (!me) return NO;
            MMFactCache *git;
            @synchronized (me) {
                if (me->_early.count || me->_applyingEarly) return NO;
                git = me->_git;
            }
            // One flush per checkpoint, after the entire batch. Failed writes replay.
            return !git || [git saveNow];
        } changed:^(NSSet<NSString *> *dirs, BOOL rescan) {
            MMRepoIndex *me = weak;
#ifdef MM_TESTS
            if (MMRepoIndexTestStep) {
                MMRepoIndexTestStep(@"batch-begin", root);
                for (NSString *dir in dirs) MMRepoIndexTestStep(rescan ? @"rescan" : @"event", dir);
            }
#endif
            [me invalidate:dirs subtrees:rescan];
            [me refresh:rescan ? nil : dirs];
#ifdef MM_TESTS
            if (MMRepoIndexTestStep) MMRepoIndexTestStep(@"batch-end", root);
#endif
        }];
        if (fw) [watches addObject:fw];
    }
    BOOL stopped;
    @synchronized (self) { stopped = gen != _watchGen; if (!stopped) _watches = watches; }
    if (stopped) for (MMFolderWatch *fw in watches) [fw stop];   // stopWatching came while the streams started
}

#ifdef MM_TESTS
- (BOOL)changeNeedsWalkForTesting:(NSString *)dir {
    return [self matters:dir];
}

- (void)flushEventsForTesting {
    NSArray *watches;
    @synchronized (self) { watches = _watches; }
    for (MMFolderWatch *watch in watches) [watch flushEventsForTesting];
}
#endif

- (void)stopWatching {
    NSArray *watches;
    @synchronized (self) { watches = _watches; _watches = nil; _watchGen++; }
    for (MMFolderWatch *fw in watches) [fw stop];
}

@end
