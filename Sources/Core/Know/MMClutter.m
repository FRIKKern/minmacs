// The clutter catalog of P28 to P30: rows as data, the paths they name on this Mac, their state, size, owner and trend.
// Ported from Noo-Noo 0.7:
//   the leak signatures and their liveness gates, internal/leaks/leaks.go, family.go and module.go
//   the safety walls, internal/core/safety.go, made stricter: only a path a listed row names may ever be touched
//   the build targets and their pruned walk, internal/modules/dev/dev.go
//   the trend math, internal/trend/trend.go and internal/heuristics/cache_velocity.go
// Nothing here runs a tool to find a path, deletes a file or runs on main. Scans run on MMQueue(@"core", @"clutter").
#import "Core/Know/MMClutter.h"
#import "Core/Act/MMNotice.h"
#import "Core/MMCore.h"
#import "Core/Know/MMGit.h"
#import "Core/Know/MMSessions.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Senses/MMPermissions.h"
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Runtime/MMWorker.h"
#include <errno.h>
#include <fnmatch.h>
#include <dirent.h>
#include <fcntl.h>
#include <fts.h>
#include <glob.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <membership.h>
#include <sys/acl.h>
#include <sys/ioccom.h>
#include <sys/mount.h>
#include <sys/proc.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

NSNotificationName const MMClutterDidChangeNotification = @"MMClutterDidChangeNotification";

static const NSTimeInterval kMinEvery = 600;          // no row is scanned more often than every 10 minutes
static const NSTimeInterval kTimerEvery = 300;        // the timer looks for due rows every 5 minutes
static const NSTimeInterval kTrendDays = 30;          // the trend window, as `noo-noo trends --days 30`
static const NSUInteger kWalkMax = 200000;            // a leak tree past this many entries cannot be proven quiet
static const NSInteger kProjectDepth = 6;             // how deep build rows look below a checkout
static NSString *const kChromeClones = @"chrome-code-sign-clone";
static NSString *const kChromeClonesUnverified = @"the Chrome clone inventory could not be verified";
static NSString *const kChromeClonesUnreadable = @"MinMacs can't read one of Chrome's temporary folders";
static const NSUInteger kChromeFailuresBeforeNotice = 3;
static const NSTimeInterval kChromeRetryMax = 3600;

static BOOL ChromeInventoryUnverified(NSString *why) {
    return [why isEqualToString:kChromeClonesUnverified] || [why isEqualToString:kChromeClonesUnreadable];
}
/// A scratch entry of a session that ended. The session folder is the item then, so the entry is left out of a scan.
static NSString *const kWholeSession = @"its session ended, so the whole session folder goes instead";
/// The most of another tool's small file that is read: pnpm's rc, Xcode's and the simulator's plists, Playwright's links.
static const NSUInteger kToolFileMax = 4 * 1024 * 1024;
static NSString *const kPlaywrightKind = @"playwright-browsers";
static NSString *const kUnverifiedCache = @"it contains a link, a mount, or an entry that cannot be verified as your cache";
// Issue #319. Why an installer or VM image payload stays when its use is found or cannot be ruled out.
static NSString *const kPayloadInUse = @"another process, a running VM or an attached disk image is using it";
static NSString *const kPayloadAttached = @"it is attached as a disk image";
static NSString *const kPayloadImagesUnknown = @"the attached disk images could not be listed, so whether it is in use is unknown";
static NSString *const kPayloadUseUnknown = @"whether another process or a VM is using it could not be checked";
static NSString *const kPayloadChanged = @"it changed while MinMacs checked whether it is in use";
static NSString *const kPayloadOtherAccount = @"another account can open its folder, and whether that account works in it cannot be checked";
static NSString *const kPlaywrightUnknown = @"local Playwright browser revisions could not be verified";

BOOL MMClutterElevatedTemp(NSString *kindID) {
    static NSSet<NSString *> *rows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rows = [NSSet setWithArray:@[@"private-tmp", @"tmpdir-families", @"claude-code-scratch", @"tmp-gocache", @"agent-trial"]];
    });
    return kindID && [rows containsObject:kindID];
}

BOOL MMClutterCheckedTrash(NSString *kindID) {
    return [kindID isEqualToString:kChromeClones] || MMClutterElevatedTemp(kindID);
}

static BOOL IsTrash(MMClutterKind *kind) { return [kind.kindID isEqualToString:@"trash"]; }

static NSArray<MMClutterItem *> *WithoutTrash(NSArray<MMClutterItem *> *items) {
    return [items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MMClutterItem *i, id _) {
        return !IsTrash(i.kind);
    }]];
}

static BOOL ScopeOn(MMClutterKind *kind, BOOL trash, BOOL temp) {
    if (IsTrash(kind)) return trash;
    if (MMClutterElevatedTemp(kind.kindID)) return temp;
    return YES;
}

/// Issue #96: another tool's file through MMReadPlain, so one that is a named pipe, a socket or a device is no file.
static NSString *ToolText(NSString *path) {
    NSData *d = MMReadPlain(path, kToolFileMax, MMPlainWhole);
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}
static NSDictionary *ToolPlist(NSString *path) {
    NSData *d = MMReadPlain(path, kToolFileMax, MMPlainWhole);
    id p = d ? [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListImmutable format:NULL error:nil] : nil;
    return [p isKindOfClass:NSDictionary.class] ? p : nil;
}

NSString *MMClutterClassName(MMClutterClass c) {
    switch (c) {
        case MMClutterCache: return @"cache";
        case MMClutterTool: return @"tool";
        case MMClutterBuild: return @"build";
        case MMClutterData: return @"data";
        case MMClutterLeak: return @"leak";
        case MMClutterReport: return @"report";
    }
    return @"report";
}
static MMClutterClass ClassFrom(NSString *s) {
    NSArray *names = @[@"cache", @"tool", @"build", @"data", @"leak", @"report"];
    NSUInteger i = [names indexOfObject:s ?: @""];
    return i == NSNotFound ? MMClutterReport : (MMClutterClass)i;
}

#pragma mark - Paths

static NSString *Env(NSString *k) {
    NSString *v = NSProcessInfo.processInfo.environment[k];
    return v.length ? v : nil;
}
/// The path with doubled and trailing slashes gone. Never stringByStandardizingPath, which turns /private/var into /var.
static NSString *Clean(NSString *p) {
    if (!p.length) return p;
    NSString *c = [NSString pathWithComponents:p.pathComponents];
    return c.length ? c : p;
}
static NSString *Real(NSString *p) {
    if (!p.length) return p;
    char buf[PATH_MAX];
    return realpath(p.fileSystemRepresentation, buf) ? @(buf) : Clean(p);
}
/// One span in words, for reasons: "3 hours", "2 days".
static NSString *Span(NSTimeInterval s) {
    if (s < 0) s = 0;
    NSInteger n; NSString *w;
    if (s < 90) { n = (NSInteger)s; w = @"second"; }
    else if (s < 90 * 60) { n = (NSInteger)(s / 60); w = @"minute"; }
    else if (s < 36 * 3600) { n = (NSInteger)(s / 3600); w = @"hour"; }
    else { n = (NSInteger)(s / 86400); w = @"day"; }
    return [NSString stringWithFormat:@"%ld %@%@", (long)n, w, n == 1 ? @"" : @"s"];
}
static BOOL Inside(NSString *path, NSString *folder) {
    if (!path.length || !folder.length) return NO;
    if ([folder isEqualToString:@"/"]) return [path hasPrefix:@"/"] && path.length > 1;
    return [path hasPrefix:[folder stringByAppendingString:@"/"]];
}
static BOOL InsideOrSame(NSString *path, NSString *folder) { return [path isEqualToString:folder] || Inside(path, folder); }

NSString *MMClutterRoot(void) {
    NSString *home = Env(@"MINMACS_HOME");
    if (!home) return @"";
    NSString *root = Env(@"MINMACS_CLUTTER_ROOT");
    if (!root) return nil;
    root = Real(root);
    return Inside(root, Real(home)) ? root : nil;   // a test root must sit inside the test's own home
}

NSString *MMClutterHome(void) {
    NSString *root = MMClutterRoot();
    if (!root) return nil;
    return root.length ? [root stringByAppendingPathComponent:@"home"] : Real(NSHomeDirectory());
}

static BOOL StartupDataDevice(NSString *root, dev_t *device) {
    if (!root) return NO;
    struct stat st;
    if (stat((root.length ? root : @"/System/Volumes/Data").fileSystemRepresentation, &st) != 0) return NO;
    *device = st.st_dev;
    return YES;
}

static BOOL ScopedPathIsReal(NSString *path) {
    char resolved[PATH_MAX];
    return realpath(path.fileSystemRepresentation, resolved) && [path isEqualToString:@(resolved)];
}

static BOOL PlainScopedDirectory(NSString *path, dev_t device, BOOL own) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode) && st.st_dev == device &&
           (!own || st.st_uid == getuid()) && ScopedPathIsReal(path);
}

/// Stay in the public temp folder and the current user's macOS temp directory.
static NSString *ScopedTempPattern(NSString *pattern, NSString *root) {
    if (!root) return nil;
    NSString *publicTemp = [root stringByAppendingString:@"/private/tmp"];
    NSString *userPattern = [root stringByAppendingString:@"/private/var/folders/*/*/T"];
    if (InsideOrSame(pattern, publicTemp)) return pattern;
    if (!InsideOrSame(pattern, userPattern)) return nil;
    if (root.length) return pattern;
    static NSString *temp;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char dir[PATH_MAX], canonical[PATH_MAX];
        size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof(dir));
        if (n && n <= sizeof(dir) && realpath(dir, canonical) && Inside(@(canonical), @"/private/var/folders")) temp = @(canonical);
    });
    return [temp stringByAppendingString:[pattern substringFromIndex:userPattern.length]];
}

/// Walk the glob a component at a time so an intermediate symlink or mount cannot redirect the enumeration.
static NSArray<NSString *> *ScopedDirectories(NSString *pattern, dev_t device, BOOL own) {
    if (!pattern) return @[];
    NSRange wildcard = [pattern rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?["]];
    if (wildcard.location == NSNotFound) return PlainScopedDirectory(pattern, device, own) ? @[pattern] : @[];
    NSRange slash = [pattern rangeOfString:@"/" options:NSBackwardsSearch range:NSMakeRange(0, wildcard.location)];
    if (slash.location == NSNotFound) return @[];
    NSString *base = [pattern substringToIndex:slash.location];
    if (!PlainScopedDirectory(base, device, NO)) return @[];
    NSArray<NSString *> *dirs = @[base];
    NSArray<NSString *> *parts = [[pattern substringFromIndex:slash.location + 1] pathComponents];
    for (NSString *part in parts) {
        NSMutableArray *next = [NSMutableArray new];
        for (NSString *dir in dirs) {
            BOOL wild = [part rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?["]].location != NSNotFound;
            NSArray *names = wild ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] : @[part];
            for (NSString *name in names) {
                if (wild && fnmatch(part.fileSystemRepresentation, [name fileSystemRepresentation], FNM_PERIOD) != 0) continue;
                NSString *path = [dir stringByAppendingPathComponent:name];
                if (PlainScopedDirectory(path, device, own)) [next addObject:path];
            }
        }
        dirs = next;
    }
    return dirs;
}

static BOOL SameTime(struct timespec a, struct timespec b) {
    return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
}

static BOOL SameTrashStat(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino && a->st_gen == b->st_gen &&
           a->st_mode == b->st_mode && a->st_uid == b->st_uid && a->st_gid == b->st_gid &&
           a->st_nlink == b->st_nlink && a->st_size == b->st_size && a->st_flags == b->st_flags &&
           SameTime(a->st_birthtimespec, b->st_birthtimespec) && SameTime(a->st_ctimespec, b->st_ctimespec) &&
           SameTime(a->st_mtimespec, b->st_mtimespec);
}

static DIR *OpenEmptyScopedDirectory(const char *path, const struct stat *expected) {
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd < 0) return NULL;
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); return NULL; }
    struct dirent *entry;
    errno = 0;
    while ((entry = readdir(dir)) && (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, ".."))) {}
    struct stat st;
    if (!entry && errno == 0 && fstat(fd, &st) == 0 && SameTrashStat(&st, expected)) return dir;
    closedir(dir);
    return NULL;
}

static BOOL EmptyScopedDirectory(NSString *path, const struct stat *expected) {
    DIR *dir = OpenEmptyScopedDirectory(path.fileSystemRepresentation, expected);
    if (!dir) return NO;
    closedir(dir);
    return YES;
}

/// An env var's folder. In a test only when it points inside MINMACS_HOME, so the person's own caches never count.
static NSString *EnvPath(NSString *k) {
    NSString *v = Env(k);
    if (!v || ![v hasPrefix:@"/"]) return nil;
    NSString *root = MMClutterRoot();
    if (root.length && !Inside(Real(v), Real(Env(@"MINMACS_HOME")))) return nil;
    return Clean(v);
}

/// pnpm's store-dir from its rc file, the only config pnpm reads it from besides the command line.
static NSString *PnpmStoreFromRC(NSString *home) {
    NSString *rc = ToolText([home stringByAppendingPathComponent:@"Library/Preferences/pnpm/rc"]);
    for (NSString *line in [rc componentsSeparatedByString:@"\n"]) {
        NSString *l = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (![l hasPrefix:@"store-dir"]) continue;
        NSRange eq = [l rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *v = [[l substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([v hasPrefix:@"~/"]) v = [home stringByAppendingPathComponent:[v substringFromIndex:2]];
        if ([v hasPrefix:@"/"]) return Clean(v);
    }
    return nil;
}

NSString *MMCachePathOf(NSString *tool) {
    NSString *home = MMClutterHome();
    if (!home || !tool.length) return nil;
    NSString *(^h)(NSString *) = ^NSString *(NSString *rel) { return [home stringByAppendingPathComponent:rel]; };
    NSString *xdg = EnvPath(@"XDG_CACHE_HOME");
    if ([tool isEqualToString:@"npm"]) return EnvPath(@"npm_config_cache") ?: EnvPath(@"NPM_CONFIG_CACHE") ?: h(@".npm");
    if ([tool isEqualToString:@"pnpm"]) return EnvPath(@"PNPM_STORE_DIR") ?: PnpmStoreFromRC(home) ?: h(@"Library/pnpm/store");
    if ([tool isEqualToString:@"yarn"]) return EnvPath(@"YARN_CACHE_FOLDER") ?: h(@"Library/Caches/Yarn");
    if ([tool isEqualToString:@"bun"]) return EnvPath(@"BUN_INSTALL_CACHE_DIR") ?: h(@".bun/install/cache");
    if ([tool isEqualToString:@"playwright"]) return EnvPath(@"PLAYWRIGHT_BROWSERS_PATH") ?: h(@"Library/Caches/ms-playwright");
    if ([tool isEqualToString:@"puppeteer"]) return EnvPath(@"PUPPETEER_CACHE_DIR") ?: h(@".cache/puppeteer");
    if ([tool isEqualToString:@"pip"]) return EnvPath(@"PIP_CACHE_DIR") ?: h(@"Library/Caches/pip");
    if ([tool isEqualToString:@"uv"]) return EnvPath(@"UV_CACHE_DIR") ?: (xdg ? [xdg stringByAppendingPathComponent:@"uv"] : h(@".cache/uv"));
    if ([tool isEqualToString:@"go"]) return EnvPath(@"GOCACHE") ?: h(@"Library/Caches/go-build");
    if ([tool isEqualToString:@"gomod"]) {
        NSString *gopath = [Env(@"GOPATH") componentsSeparatedByString:@":"].firstObject;
        NSString *fromPath = gopath.length && EnvPath(@"GOPATH") ? [gopath stringByAppendingPathComponent:@"pkg/mod"] : nil;
        return EnvPath(@"GOMODCACHE") ?: fromPath ?: h(@"go/pkg/mod");
    }
    if ([tool isEqualToString:@"gradle"]) return EnvPath(@"GRADLE_USER_HOME") ?: h(@".gradle");
    if ([tool isEqualToString:@"cargo"]) return EnvPath(@"CARGO_HOME") ?: h(@".cargo");
    if ([tool isEqualToString:@"brew"]) return EnvPath(@"HOMEBREW_CACHE") ?: h(@"Library/Caches/Homebrew");
    if ([tool isEqualToString:@"colima"]) return EnvPath(@"COLIMA_HOME") ?: h(@".colima");
    if ([tool isEqualToString:@"colima-downloads"])
        return EnvPath(@"COLIMA_CACHE_HOME") ?: (xdg ? [xdg stringByAppendingPathComponent:@"colima"] : h(@"Library/Caches/colima"));
    if ([tool isEqualToString:@"ollama"]) return EnvPath(@"OLLAMA_MODELS") ?: h(@".ollama/models");
    if ([tool isEqualToString:@"hf"]) return EnvPath(@"HF_HOME") ?: (xdg ? [xdg stringByAppendingPathComponent:@"huggingface"] : h(@".cache/huggingface"));
    return nil;
}

/// Quote the resolved path, leaving metacharacters in the registry suffix alone.
static NSString *QuoteGlob(NSString *path) {
    NSMutableString *quoted = [path mutableCopy];
    for (NSUInteger i = path.length; i > 0; i--) {
        unichar c = [path characterAtIndex:i - 1];
        if (c < 128 && c && strchr("\\*?[]{},", c)) [quoted insertString:@"\\" atIndex:i - 1];
    }
    return quoted;
}

static NSString *Expand(NSString *pattern, BOOL quotePaths) {
    NSString *root = MMClutterRoot(), *home = MMClutterHome();
    if (!root || !home || !pattern.length) return nil;
    NSMutableString *p = [pattern mutableCopy];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\$\\{([a-z][a-z0-9]*)(?::([a-z-]+))?\\}" options:0 error:nil];
    NSArray *matches = [re matchesInString:pattern options:0 range:NSMakeRange(0, pattern.length)];
    for (NSTextCheckingResult *m in matches.reverseObjectEnumerator) {
        NSString *name = [pattern substringWithRange:[m rangeAtIndex:1]];
        NSString *arg = [m rangeAtIndex:2].location != NSNotFound ? [pattern substringWithRange:[m rangeAtIndex:2]] : nil;
        NSString *v = nil;
        if ([name isEqualToString:@"cache"]) v = MMCachePathOf(arg);
        else if ([name isEqualToString:@"claude"]) v = EnvPath(@"CLAUDE_CONFIG_DIR") ?: [home stringByAppendingPathComponent:@".claude"];
        else if ([name isEqualToString:@"codex"]) v = EnvPath(@"CODEX_HOME") ?: [home stringByAppendingPathComponent:@".codex"];
        else if ([name isEqualToString:@"support"]) v = Real(MMSupportDir());
        else if ([name isEqualToString:@"sha256"]) {
            NSString *digit = @"[0-9a-fA-F]";
            v = [@"" stringByPaddingToLength:64 * digit.length withString:digit startingAtIndex:0];
        }
        if (!v.length) return nil;
        [p replaceCharactersInRange:m.range withString:quotePaths && ![name isEqualToString:@"sha256"] ? QuoteGlob(v) : v];
    }
    if ([pattern hasPrefix:@"/"]) [p insertString:quotePaths ? QuoteGlob(root) : root atIndex:0];
    else if ([pattern isEqualToString:@"~"] || [pattern hasPrefix:@"~/"])
        [p replaceCharactersInRange:NSMakeRange(0, 1) withString:quotePaths ? QuoteGlob(home) : home];
    return p;
}

NSString *MMClutterExpand(NSString *pattern) { return Expand(pattern, NO); }

static NSUInteger GlobChar(NSString *p, const char *chars, NSUInteger start) {
    for (NSUInteger i = start; i < p.length; i++) {
        unichar c = [p characterAtIndex:i];
        if (c == '\\') i++;
        else if (c < 128 && c && strchr(chars, c)) return i;
    }
    return NSNotFound;
}

/// "a/{b,c}/d" as "a/b/d" and "a/c/d". One level of braces, as the rows use them.
static NSArray<NSString *> *Braces(NSString *p) {
    NSUInteger start = GlobChar(p, "{", 0);
    if (start == NSNotFound) return @[p];
    NSUInteger end = GlobChar(p, "}", start + 1);
    if (end == NSNotFound) return @[p];
    NSString *head = [p substringToIndex:start], *tail = [p substringFromIndex:end + 1];
    NSString *mid = [p substringWithRange:NSMakeRange(start + 1, end - start - 1)];
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *alt in [mid componentsSeparatedByString:@","]) [out addObjectsFromArray:Braces([NSString stringWithFormat:@"%@%@%@", head, alt, tail])];
    return out;
}

static NSArray<NSString *> *Glob(NSString *pattern) {
    NSMutableArray *out = [NSMutableArray new];
    glob_t g = {0};
    if (glob(pattern.fileSystemRepresentation, GLOB_NOSORT, NULL, &g) == 0)
        for (size_t i = 0; i < g.gl_pathc; i++) [out addObject:@(g.gl_pathv[i])];
    globfree(&g);
    return [out sortedArrayUsingSelector:@selector(compare:)];
}

static NSTimeInterval SystemUptime(void) { return NSProcessInfo.processInfo.systemUptime; }

#ifdef MM_TESTS
static NSTimeInterval (*ChromeUptime)(void) = SystemUptime;
static struct dirent *(*ChromeReadDir)(DIR *) = readdir;
static int (*ChromeRefreshStat)(const char *, struct stat *) = lstat;

void MMUseChromeCloneScanIO(struct dirent *(*readDir)(DIR *), int (*refreshStat)(const char *, struct stat *),
                            NSTimeInterval (*uptime)(void)) {
    ChromeReadDir = readDir ?: readdir;
    ChromeRefreshStat = refreshStat ?: lstat;
    ChromeUptime = uptime ?: SystemUptime;
}
#else
#define ChromeUptime SystemUptime
#define ChromeReadDir readdir
#define ChromeRefreshStat lstat
#endif

static BOOL SameChromeDirectory(const struct stat *a, const struct stat *b) {
    return S_ISDIR(a->st_mode) && a->st_dev == b->st_dev && a->st_ino == b->st_ino &&
        a->st_uid == b->st_uid && a->st_gen == b->st_gen && SameTime(a->st_birthtimespec, b->st_birthtimespec);
}

static NSString *ChromeCloneIdentity(const struct stat *st) {
    return [NSString stringWithFormat:@"%d:%llu:%u:%ld:%ld", st->st_dev, (unsigned long long)st->st_ino,
            st->st_gen, st->st_birthtimespec.tv_sec, st->st_birthtimespec.tv_nsec];
}

/// Read only the levels named by the row. Owns fd. readdir distinguishes read errors from EOF,
/// and opening children relative to fd keeps the walk inside directories that were checked.
static BOOL CollectChromeClonePaths(int fd, const struct stat *expected, NSString *path,
                                    NSArray<NSString *> *parts, NSUInteger level, NSMutableSet<NSString *> *out) {
    struct stat opened;
    DIR *dir = fstat(fd, &opened) == 0 && SameChromeDirectory(&opened, expected) ? fdopendir(fd) : NULL;
    if (!dir) { close(fd); return NO; }
    BOOL ok = YES;
    NSString *pattern = parts[level];
    NSUInteger childLevel = level + 1;
    while (YES) @autoreleasepool {
        errno = 0;
        struct dirent *entry = ChromeReadDir(dir);
        if (!entry) { ok = errno == 0; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..") ||
            fnmatch(pattern.fileSystemRepresentation, entry->d_name, FNM_PERIOD) != 0) continue;
        struct stat st;
        if (fstatat(fd, entry->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
            if (errno == ENOENT) continue;
            ok = NO; break;
        }
        if (!S_ISDIR(st.st_mode) || st.st_dev != opened.st_dev ||
            ((childLevel == 2 || childLevel == parts.count) && st.st_uid != getuid())) continue;
        NSString *name = @(entry->d_name);
        if (!name) { ok = NO; break; }
        NSString *child = [path stringByAppendingPathComponent:name];
        if (childLevel == parts.count) { [out addObject:child]; continue; }
        int next = openat(fd, entry->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next < 0 && errno == ENOENT) continue;
        if (next < 0 || !CollectChromeClonePaths(next, &st, child, parts, childLevel, out)) { ok = NO; break; }
    }
    closedir(dir);
    return ok;
}

static NSData *PassFSR(NSString *s, size_t *literal);
static BOOL MatchWithCase(NSString *pattern, NSString *path, BOOL foldCase) {
    // Within a scan or an inspect pass, each string's file system form is made once: every member of a family is
    // matched against every row's patterns, and the form costs more than fnmatch itself.
    size_t lit = 0;
    // The data, not its bytes, is held here, so a cache cleared by the second call frees neither.
    NSData *da = PassFSR(pattern, &lit), *db = da ? PassFSR(path, NULL) : nil;
    const char *a = da.bytes, *b = db.bytes;
    int flags = FNM_PATHNAME | (foldCase ? FNM_CASEFOLD : 0);
    if (a && b) {
        // Most patterns fail the literal prefix before fnmatch's multibyte walk.
        if (!foldCase && strncmp(a, b, lit) != 0) return NO;
        return fnmatch(a, b, flags) == 0;
    }
    return fnmatch(pattern.fileSystemRepresentation, path.fileSystemRepresentation, flags) == 0;
}

static BOOL Match(NSString *pattern, NSString *path) {
    return MatchWithCase(pattern, path, NO);
}

/// A significant case difference is determined by the directory containing that component. Only query the
/// volume for a component that needs folding. Unknown volumes may keep a path, but cannot authorize cleanup.
static BOOL GuardedPathMatches(NSString *pattern, NSString *path, BOOL protect) {
    if (Match(pattern, path)) return YES;
    if (!MatchWithCase(pattern, path, YES)) return NO;
    NSArray<NSString *> *parts = path.pathComponents, *patterns = pattern.pathComponents;
    if (parts.count != patterns.count) return NO;
    for (NSUInteger i = 1; i < parts.count; i++) {
        if (Match(patterns[i], parts[i])) continue;
        NSString *parent = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, i)]];
        long sensitive = pathconf(parent.fileSystemRepresentation, _PC_CASE_SENSITIVE);
        if (sensitive > 0 || (sensitive < 0 && !protect)) return NO;
    }
    return YES;
}

/// The guarded rows' globs walk one component at a time, so even a wildcard parent cannot lead through a link.
/// A parent cleanup treats unreadable branches as possibly containing a guarded entry.
static NSArray<NSString *> *PhysicalMatches(NSString *root, NSArray<NSString *> *components, BOOL *uncertain) {
    NSArray<NSString *> *parents = @[root];
    for (NSUInteger i = 0; i < components.count && parents.count; i++) {
        NSString *part = components[i];
        BOOL wildcard = GlobChar(part, "*?[", 0) != NSNotFound;
        NSString *literal = part;
        if (!wildcard && [part containsString:@"\\"])
            literal = [part stringByReplacingOccurrencesOfString:@"\\\\(.)" withString:@"$1"
                                                         options:NSRegularExpressionSearch range:NSMakeRange(0, part.length)];
        BOOL last = i + 1 == components.count;
        NSMutableArray<NSString *> *next = [NSMutableArray new];
        for (NSString *parent in parents) {
            NSArray *names = wildcard ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:parent error:nil] : @[literal];
            long sensitive = wildcard ? pathconf(parent.fileSystemRepresentation, _PC_CASE_SENSITIVE) : 1;
            BOOL foldCase = sensitive == 0 || (sensitive < 0 && uncertain);
            if (!names && uncertain) *uncertain = YES;
            for (NSString *name in names) {
                if (wildcard && (([name hasPrefix:@"."] && ![part hasPrefix:@"."]) || !MatchWithCase(part, name, foldCase))) continue;
                NSString *path = [parent stringByAppendingPathComponent:name];
                struct stat st;
                if (lstat(path.fileSystemRepresentation, &st) != 0) {
                    if (uncertain && errno != ENOENT) *uncertain = YES;
                    continue;
                }
                if (S_ISLNK(st.st_mode)) {
                    if (uncertain) *uncertain = YES;
                    continue;
                }
                if (last || S_ISDIR(st.st_mode)) [next addObject:path];
            }
        }
        parents = next;
    }
    return parents;
}

NSString *MMClutterToolPath(NSString *name) {
    if (!name.length || [name containsString:@"/"]) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (Env(@"MINMACS_HOME")) {
        // A test runs only the fakes it put inside its own home, never a real tool.
        NSString *dir = Env(@"MINMACS_TOOLS");
        if (!dir || !Inside(Real(dir), Real(Env(@"MINMACS_HOME")))) return nil;
        NSString *p = [dir stringByAppendingPathComponent:name];
        return [fm isExecutableFileAtPath:p] ? p : nil;
    }
    NSString *home = NSHomeDirectory();
    NSArray *dirs = @[@"/usr/bin", @"/opt/homebrew/bin", @"/usr/local/bin", [home stringByAppendingPathComponent:@".local/bin"],
                      [home stringByAppendingPathComponent:@"Library/pnpm"], [home stringByAppendingPathComponent:@".cargo/bin"],
                      [home stringByAppendingPathComponent:@"go/bin"], @"/usr/local/go/bin",
                      [home stringByAppendingPathComponent:@"miniconda3/bin"], [home stringByAppendingPathComponent:@"anaconda3/bin"]];
    for (NSString *d in dirs) {
        NSString *p = [d stringByAppendingPathComponent:name];
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

#pragma mark - Kinds

@interface MMClutterKind ()
@property (readwrite, copy) NSString *kindID, *title, *group, *cleanup, *dryRun, *ownerSetting, *owner, *rebuild, *advice, *workaround, *signature;
@property (readwrite) MMClutterClass klass;
@property (readwrite) NSArray<NSString *> *paths, *names, *beside, *never, *quitFirst, *cleanupArgs, *dryRunArgs, *rebuiltFrom;
@property (readwrite) BOOL reportOnly, skipWhenTracked, walk, rebuilt;
@property (readwrite) NSTimeInterval minAge, every;
@property (readwrite) NSDictionary *json;
@property NSString *reportOnlyWhen;
@property NSDictionary *session, *family;
@property NSArray<NSString *> *leafCache, *neverCache;
@property NSArray<NSString *> *keepWhileRunning;
@property NSDictionary<NSString *, NSNumber *> *guardedPatterns;   // bare pattern -> requires a directory
- (BOOL)isAgedCache;
- (BOOL)isPayloadCache;
@end

static NSArray<NSString *> *Strings(id v) {
    if (![v isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *out = [NSMutableArray new];
    for (id x in v) if ([x isKindOfClass:NSString.class] && [x length]) [out addObject:x];
    return out;
}
static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }
/// A row's number, only from an NSNumber that is no JSON true or false; anything else, such as [1], gives the default.
static double Num(id v, double dflt) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID() ? [v doubleValue] : dflt;
}
/// A row's flag, only from an NSNumber; anything else, such as "no", gives the default.
static BOOL Flag(id v, BOOL dflt) { return [v isKindOfClass:NSNumber.class] ? [v boolValue] : dflt; }

@implementation MMClutterKind
+ (instancetype)fromJSON:(NSDictionary *)j {
    if (![j isKindOfClass:NSDictionary.class] || !Str(j[@"id"]) || !Str(j[@"class"])) return nil;
    MMClutterKind *k = [MMClutterKind new];
    k.json = j; k.kindID = j[@"id"]; k.title = Str(j[@"title"]) ?: j[@"id"]; k.group = Str(j[@"group"]) ?: @"";
    k.klass = ClassFrom(j[@"class"]);
    k.paths = Strings(j[@"paths"]); k.names = Strings(j[@"names"]); k.beside = Strings(j[@"beside"]);
    k.never = Strings(j[@"never"]); k.quitFirst = Strings(j[@"quitFirst"]);
    BOOL scoped = IsTrash(k) || MMClutterElevatedTemp(k.kindID);
    k.cleanupArgs = !scoped && Strings(j[@"cleanup"]).count ? Strings(j[@"cleanup"]) : nil;
    k.dryRunArgs = !scoped && Strings(j[@"dryRun"]).count ? Strings(j[@"dryRun"]) : nil;
    k.cleanup = k.cleanupArgs ? [k.cleanupArgs componentsJoinedByString:@" "] : nil;
    k.dryRun = k.dryRunArgs ? [k.dryRunArgs componentsJoinedByString:@" "] : nil;
    // A tool row with no command of its own is shown, never acted on.
    if (k.klass == MMClutterTool && !k.cleanupArgs) k.klass = MMClutterReport;
    k.ownerSetting = Str(j[@"ownerSetting"]); k.owner = Str(j[@"owner"]); k.rebuild = Str(j[@"rebuild"]);
    k.advice = Str(j[@"advice"]); k.workaround = Str(j[@"workaround"]); k.signature = Str(j[@"signature"]);
    k.reportOnlyWhen = Str(j[@"reportOnlyWhen"]);
    k.reportOnly = IsTrash(k) || k.klass == MMClutterReport || k.klass == MMClutterData || Flag(j[@"reportOnly"], NO);
    k.skipWhenTracked = Flag(j[@"skipWhenTracked"], NO);
    k.rebuiltFrom = Strings(j[@"rebuiltFrom"]).count ? Strings(j[@"rebuiltFrom"]) : k.beside;
    // Only a row that acts may say a tool rebuilds it, and only with YES written out. A leftover never does.
    k.rebuilt = j[@"rebuilt"] == (id)kCFBooleanTrue && (k.klass == MMClutterCache || k.klass == MMClutterBuild || k.klass == MMClutterTool);
    k.walk = Flag(j[@"walk"], YES);
    k.minAge = MAX(0, Num(j[@"minAge"], 0));
    if (k.isAgedCache) {
        k.keepWhileRunning = Strings(j[@"keepWhileRunning"]);
        if (k.klass != MMClutterLeak || k.minAge < 86400 ||
            (j[@"keepWhileRunning"] && !k.keepWhileRunning.count)) k.reportOnly = YES;
    }
    k.every = MAX(kMinEvery, Num(j[@"every"], 0));
    k.session = [j[@"session"] isKindOfClass:NSDictionary.class] ? j[@"session"] : nil;
    k.family = [j[@"family"] isKindOfClass:NSDictionary.class] ? j[@"family"] : nil;
    return k;
}
- (BOOL)isFamily { return [self.signature isEqualToString:@"family"]; }
- (BOOL)isScratch { return [self.signature isEqualToString:@"agent-scratch"]; }
- (BOOL)isAgedCache { return [self.signature isEqualToString:@"aged-cache"]; }
/// The aged-cache rows of installer and VM image downloads. Clang's module cache is the one compiler cache among them.
- (BOOL)isPayloadCache { return self.isAgedCache && ![self.kindID isEqualToString:@"clang-module-cache"]; }
/// The leaf patterns this row may act on, expanded for this Mac. A session row adds its scratch entries.
- (NSArray<NSString *> *)leafPatterns {
    @synchronized (self) { if (self.leafCache) return self.leafCache; }
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *p in self.paths) {
        NSString *e = Expand(p, self.isAgedCache);
        if (!e) continue;
        for (NSString *b in Braces(e)) {
            [out addObject:b];
            if (self.isScratch && !MMClutterElevatedTemp(self.kindID) && Str(self.session[@"scratchDir"]))
                [out addObject:[NSString stringWithFormat:@"%@/%@/*", b, self.session[@"scratchDir"]]];
        }
    }
    @synchronized (self) { self.leafCache = out; }
    return out;
}
- (NSArray<NSString *> *)neverPaths {
    @synchronized (self) { if (self.neverCache) return self.neverCache; }
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *p in self.never) { NSString *e = MMClutterExpand(p); if (e) [out addObjectsFromArray:Braces(e)]; }
    @synchronized (self) { self.neverCache = out; }
    return out;
}
@end

#pragma mark - Items

@interface MMClutterItem ()
@property (readwrite) MMClutterKind *kind;
@property (readwrite, copy) NSString *path, *ownerPath, *sessionID, *why, *unproven;
@property (readwrite, copy) NSString *databaseName, *chromeCloneIdentity;
@property (readwrite) NSArray<NSString *> *members;
@property (readwrite) NSArray<NSString *> *leftovers;
@property (readwrite, copy) NSDictionary<NSString *, MMClutterTrashCheck *> *trashChecks;
@property (readwrite) BOOL ownerGone;
@property (readwrite) MMSize size;
/// What the walk measured for the members, with everything in them. size is this less the items that lie inside,
/// which -countedOnce: takes off. Issue #87.
@property MMSize whole;
@property (readwrite) NSDate *lastUsed;
@property (readwrite) MMClutterState state;
@property (readwrite) MMClutterTrend trend;
@end

static NSString *StateName(MMClutterState s) { return s == MMClutterFree ? @"free" : s == MMClutterLive ? @"live" : @"kept"; }

@implementation MMClutterItem
- (NSString *)key { return [NSString stringWithFormat:@"%@:%@", self.kind.kindID, self.path]; }
- (NSArray<NSString *> *)actOn { return self.kind.isFamily ? (self.leftovers ?: @[]) : (self.members ?: @[]); }
- (NSString *)description { return [NSString stringWithFormat:@"<MMClutterItem %@ %@>", self.key, StateName(self.state)]; }
- (NSDictionary *)json {
    NSMutableDictionary *j = [@{@"kind": self.kind.kindID ?: @"", @"path": self.path ?: @"", @"members": self.members ?: @[],
                                @"allocated": @(self.size.allocated), @"freed": @(self.size.freedIfDeleted), @"files": @(self.size.files),
                                @"state": StateName(self.state), @"ownerGone": @(self.ownerGone)} mutableCopy];
    if (self.ownerPath) j[@"ownerPath"] = self.ownerPath;
    if (self.sessionID) j[@"sessionID"] = self.sessionID;
    if (self.databaseName) j[@"databaseName"] = self.databaseName;
    if (self.chromeCloneIdentity) j[@"chromeCloneIdentity"] = self.chromeCloneIdentity;
    if (self.why) j[@"why"] = self.why;
    if (self.unproven) j[@"unproven"] = self.unproven;
    // A family's leftovers by name, since they all sit in the family's folder.
    if (self.kind.isFamily) j[@"leftovers"] = [self.leftovers valueForKey:@"lastPathComponent"] ?: @[];
    if (self.lastUsed) j[@"lastUsed"] = @(self.lastUsed.timeIntervalSince1970);
    MMSize w = self.whole, s = self.size;
    if (s.permissionDenied) j[@"permissionDenied"] = @YES;
    if (w.allocated != s.allocated || w.freedIfDeleted != s.freedIfDeleted || w.files != s.files)
        j[@"whole"] = @{@"allocated": @(w.allocated), @"freed": @(w.freedIfDeleted), @"files": @(w.files)};
    MMClutterTrend t = self.trend;
    if (t.ok || t.points) j[@"trend"] = @{@"ok": @(t.ok), @"bytesPerDay": @(t.bytesPerDay), @"windowDays": @(t.windowDays), @"points": @(t.points),
                                          @"firstBytes": @(t.firstBytes), @"lastBytes": @(t.lastBytes), @"weekRatio": @(t.weekRatio)};
    return j;
}
+ (instancetype)fromJSON:(NSDictionary *)j kind:(MMClutterKind *)k {
    if (!k || !Str(j[@"path"])) return nil;
    MMClutterItem *i = [MMClutterItem new];
    i.kind = k; i.path = j[@"path"]; i.members = Strings(j[@"members"]).count ? Strings(j[@"members"]) : @[i.path];
    if (k.isFamily) {
        NSString *dir = i.path.stringByDeletingLastPathComponent;
        NSMutableArray *left = [NSMutableArray new];
        for (NSString *n in Strings(j[@"leftovers"])) if ([n rangeOfString:@"/"].location == NSNotFound) [left addObject:[dir stringByAppendingPathComponent:n]];
        i.leftovers = left;
    }
    i.ownerPath = Str(j[@"ownerPath"]); i.sessionID = Str(j[@"sessionID"]); i.why = Str(j[@"why"]);
    i.databaseName = Str(j[@"databaseName"]);
    i.ownerGone = [j[@"ownerGone"] boolValue];
    i.unproven = Str(j[@"unproven"]);
    i.size = (MMSize){ .allocated = [j[@"allocated"] unsignedLongLongValue], .freedIfDeleted = [j[@"freed"] unsignedLongLongValue],
                      .files = [j[@"files"] integerValue], .permissionDenied = Flag(j[@"permissionDenied"], NO) };
    NSDictionary *w = [j[@"whole"] isKindOfClass:NSDictionary.class] ? j[@"whole"] : nil;
    i.whole = w ? (MMSize){ .allocated = [w[@"allocated"] unsignedLongLongValue], .freedIfDeleted = [w[@"freed"] unsignedLongLongValue],
                           .files = [w[@"files"] integerValue], .permissionDenied = i.size.permissionDenied } : i.size;
    if ([j[@"lastUsed"] doubleValue] > 0) i.lastUsed = [NSDate dateWithTimeIntervalSince1970:[j[@"lastUsed"] doubleValue]];
    NSString *st = Str(j[@"state"]);
    i.state = [st isEqualToString:@"free"] ? MMClutterFree : [st isEqualToString:@"live"] ? MMClutterLive : MMClutterKept;
    if ([k.kindID isEqualToString:kChromeClones]) {
        i.chromeCloneIdentity = Str(j[@"chromeCloneIdentity"]);
        if (!i.chromeCloneIdentity.length) {
            i.state = MMClutterKept;
            if (!ChromeInventoryUnverified(i.why)) i.why = kChromeClonesUnverified;
        }
    }
    NSDictionary *t = [j[@"trend"] isKindOfClass:NSDictionary.class] ? j[@"trend"] : nil;
    if (t) i.trend = (MMClutterTrend){ [t[@"ok"] boolValue], [t[@"bytesPerDay"] doubleValue], [t[@"windowDays"] integerValue],
                                       [t[@"points"] integerValue], [t[@"firstBytes"] doubleValue], [t[@"lastBytes"] doubleValue], [t[@"weekRatio"] doubleValue] };
    return i;
}
@end

#pragma mark - Trends

NSString *MMClutterSeries(NSString *kindID) { return [@"noonoo.disk." stringByAppendingString:kindID ?: @""]; }

NSString *const MMClutterVolumeKind = @"-volume";
static NSString *const kHomeSeries = @"-home/";   // a slash cannot occur in a catalog row id

NSArray<NSString *> *MMClutterTestRowDirectories(void) {
    // MINMACS_CLUTTER_ROWS replaces both row folders only in a test home, as MINMACS_TEST_VOLUME_USED does:
    // outside one it is ignored, so a stray env var cannot change which clutter rows a person's MinMacs loads.
    if (Env(@"MINMACS_HOME") && Env(@"MINMACS_CLUTTER_ROWS")) return [Env(@"MINMACS_CLUTTER_ROWS") componentsSeparatedByString:@":"];
    return nil;
}

uint64_t MMClutterVolumeUsed(void) {
    // A test home never records the person's disk. Only a check's own build takes a reading from the environment,
    // so the shipped app's trend never shows a number that is not a reading, issue #132.
    if (Env(@"MINMACS_HOME")) {
#ifdef MM_TESTS
        return strtoull((Env(@"MINMACS_TEST_VOLUME_USED") ?: @"0").UTF8String, NULL, 10);
#else
        return 0;
#endif
    }
    struct statfs fs;
    if (statfs(NSHomeDirectory().fileSystemRepresentation, &fs) != 0 || fs.f_blocks < fs.f_bfree) return 0;
    return (uint64_t)(fs.f_blocks - fs.f_bfree) * (uint64_t)fs.f_bsize;
}

uint64_t MMClutterSwapUsed(void) {
    struct xsw_usage x = {0};
    size_t n = sizeof x;
    return sysctlbyname("vm.swapusage", &x, &n, NULL, 0) == 0 ? x.xsu_used : 0;
}

MMClutterTrend MMClutterTrendOf(NSData *data, NSDate *now) {
    MMClutterTrend t = {0};
    NSUInteger n = data.length / sizeof(MMTrendPoint);
    const MMTrendPoint *pts = data.bytes;
    // DayBucket: one point per UTC day, the last sample of the day wins.
    NSMutableDictionary<NSNumber *, NSNumber *> *byDay = [NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, NSNumber *> *atOfDay = [NSMutableDictionary new];
    for (NSUInteger i = 0; i < n; i++) {
        NSNumber *day = @((long long)floor(pts[i].at / 86400));
        if (atOfDay[day] && atOfDay[day].doubleValue > pts[i].at) continue;
        byDay[day] = @(pts[i].value); atOfDay[day] = @(pts[i].at);
    }
    NSArray<NSNumber *> *days = [byDay.allKeys sortedArrayUsingSelector:@selector(compare:)];
    t.points = (NSInteger)days.count;
    if (days.count) { t.firstBytes = byDay[days.firstObject].doubleValue; t.lastBytes = byDay[days.lastObject].doubleValue; }
    // The velocity of cache_velocity.go: the newest point over the oldest of the last 7 days.
    double weekStart = floor(((now ?: NSDate.date).timeIntervalSince1970 - 7 * 86400) / 86400);
    for (NSNumber *d in days) if (d.doubleValue >= weekStart) {
        double first = byDay[d].doubleValue;
        if (first > 0 && ![d isEqual:days.lastObject]) t.weekRatio = t.lastBytes / first;
        break;
    }
    if (days.count < 2) return t;
    // LinearFit: least squares with x in days since the first bucket.
    double x0 = days.firstObject.doubleValue, sx = 0, sy = 0, sxy = 0, sxx = 0, cnt = (double)days.count;
    for (NSNumber *d in days) {
        double x = d.doubleValue - x0, y = byDay[d].doubleValue;
        sx += x; sy += y; sxy += x * y; sxx += x * x;
    }
    double denom = cnt * sxx - sx * sx;
    if (denom == 0) return t;
    t.ok = YES;
    t.bytesPerDay = (cnt * sxy - sx * sy) / denom;
    t.windowDays = MAX(1, (NSInteger)llround(days.lastObject.doubleValue - x0));
    return t;
}

#pragma mark - Open files

/// One real root as bytes, for MMOpenUnder's search.
typedef struct { char *path; size_t len; NSUInteger index; } MMOpenRoot;
static int OpenRootCompare(const void *a, const void *b) { return strcmp(((const MMOpenRoot *)a)->path, ((const MMOpenRoot *)b)->path); }

/// Issue #52. The roots sorted as bytes, so each path a process holds is looked up once for each of its parent
/// folders, with no string made. Before, every path was compared with every root through -stringByAppendingString:,
/// which on a Mac with 10,000 entries in its TMPDIR made millions of strings and a footprint of 1 GB in one scan.
/// A root matches a path that is the root, or that goes on from it with a slash, as InsideOrSame says.
static void OpenRootsHit(const MMOpenRoot *rs, size_t n, BOOL slashRoot, const char *cpath, void (^hit)(NSUInteger)) {
    size_t plen = strlen(cpath);
    if (slashRoot && cpath[0] == '/' && plen > 1)
        for (size_t i = 0; i < n && rs[i].len == 1; i++) hit(rs[i].index);   // "/" sorts first and holds every path
    for (size_t end = 1; end <= plen; end++) {
        if (end < plen && cpath[end] != '/') continue;
        // The parent folder cpath[0..end), or cpath itself: an exact match of those bytes among the roots.
        size_t lo = 0, hi = n;
        while (lo < hi) {
            size_t mid = (lo + hi) / 2;
            int c = strncmp(rs[mid].path, cpath, end);
            if (c == 0 && rs[mid].len > end) c = 1;
            if (c < 0) lo = mid + 1; else hi = mid;
        }
        for (size_t i = lo; i < n && rs[i].len == end && !strncmp(rs[i].path, cpath, end); i++) hit(rs[i].index);
    }
}

/// Issue #319. The disk images attached now, by hdiutil info: their real paths and their files' device and inode.
@interface MMAttachedImages : NSObject
@property (strong) NSSet<NSString *> *paths;
@property (strong) NSSet<NSData *> *files;
@end
@implementation MMAttachedImages
@end

static NSData *FileKey(dev_t dev, ino_t ino) {
    uint64_t key[2] = {(uint64_t)(uint32_t)dev, (uint64_t)ino};
    return [NSData dataWithBytes:key length:sizeof key];
}

/// Nil when the list cannot be read, so a caller keeps what it cannot clear. In a test only a fake in $MINMACS_TOOLS runs.
static MMAttachedImages *AttachedImages(void) {
    NSString *hdiutil = MMClutterToolPath(@"hdiutil");
    if (!hdiutil) return nil;
    NSData *out = nil;
    MMRunResult run = MMRun(hdiutil, @[@"info", @"-plist"], nil, nil, nil, 15, &out, NULL);
    if (run.status != 0 || run.timedOut || !out.length) return nil;
    id info = [NSPropertyListSerialization propertyListWithData:out options:NSPropertyListImmutable format:NULL error:nil];
    NSArray *images = [info isKindOfClass:NSDictionary.class] ? info[@"images"] : nil;
    if (![images isKindOfClass:NSArray.class]) return nil;
    NSMutableSet *paths = [NSMutableSet new], *files = [NSMutableSet new];
    for (NSDictionary *image in images) {
        NSString *path = [image isKindOfClass:NSDictionary.class] ? Str(image[@"image-path"]) : nil;
        if (!path.isAbsolutePath) return nil;
        [paths addObject:Clean(path)];
        [paths addObject:Real(path)];
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) == 0) [files addObject:FileKey(st.st_dev, st.st_ino)];
    }
    MMAttachedImages *attached = [MMAttachedImages new];
    attached.paths = paths;
    attached.files = files;
    return attached;
}

@interface MMClutterUsage : NSObject
@property (strong) NSSet<NSString *> *held, *running;
@property BOOL complete;
/// Issue #319. The accounts other than this one and root with a process running: their folders, files and working
/// folders cannot be read here, so a payload folder one of them can open is not shown to be free.
@property (strong) NSSet<NSNumber *> *otherAccounts;
/// Read once for each census, on first use: nil when the list cannot be read.
@property (readonly) MMAttachedImages *attachedImages;
@end
@implementation MMClutterUsage {
    MMAttachedImages *_images;
    BOOL _imagesRead;
}
- (MMAttachedImages *)attachedImages {
    if (!_imagesRead) { _images = AttachedImages(); _imagesRead = YES; }
    return _images;
}
@end

/// A process may exit or close a descriptor between the two reads. Retry the whole descriptor list
/// once on a race, and never take a short/failed read for an empty list.
static BOOL ReadOpenFiles(pid_t pid, void (^see)(const char *)) {
    errno = 0;
    int need = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (need <= 0) return need == 0 && (errno == 0 || errno == ESRCH);
    if (need > INT_MAX - 16 * (int)sizeof(struct proc_fdinfo)) return NO;
    int cap = need + 16 * (int)sizeof(struct proc_fdinfo);
    struct proc_fdinfo *fds = malloc((size_t)cap);
    if (!fds) return NO;
    errno = 0;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, cap);
    BOOL complete = bytes >= 0 && bytes < cap && bytes % sizeof(*fds) == 0 &&
                    (bytes > 0 || errno == 0 || errno == ESRCH);
    for (int f = 0; bytes <= cap && f < bytes / (int)sizeof(*fds); f++) {
        if (fds[f].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath vi;
        int got = proc_pidfdinfo(pid, fds[f].proc_fd, PROC_PIDFDVNODEPATHINFO, &vi, sizeof vi);
        if (got != sizeof vi) complete = NO;
        else if (vi.pvip.vip_path[0]) see(vi.pvip.vip_path);
        else if (vi.pvip.vip_vi.vi_stat.vst_nlink != 0) complete = NO;
    }
    free(fds);
    return complete;
}

static MMClutterUsage *OpenUnder(NSArray<NSString *> *roots, BOOL names) {
    MMClutterUsage *use = [MMClutterUsage new];
    NSMutableSet *hit = [NSMutableSet new];
    use.held = hit;
    use.complete = YES;
    NSMutableSet<NSNumber *> *others = [NSMutableSet new];
    use.otherAccounts = others;
    if (!roots.count) return use;
    NSMutableSet *running = names ? [NSMutableSet new] : nil;
    use.running = running;
    NSMutableDictionary<NSString *, NSString *> *byReal = [NSMutableDictionary new];
    for (NSString *r in roots) byReal[Real(r)] = r;
    NSArray<NSString *> *reals = byReal.allKeys;
    size_t n = reals.count;
    MMOpenRoot *rs = calloc(n + 1, sizeof(MMOpenRoot));
    BOOL slashRoot = NO;
    for (size_t i = 0; i < n; i++) {
        const char *u = reals[i].UTF8String ?: "";
        rs[i] = (MMOpenRoot){ strdup(u), strlen(u), i };
        if (!strcmp(u, "/")) slashRoot = YES;
    }
    qsort(rs, n, sizeof(MMOpenRoot), OpenRootCompare);
    NSMutableIndexSet *held = [NSMutableIndexSet new];
    void (^mark)(NSUInteger) = ^(NSUInteger i) { [held addIndex:i]; };
    void (^see)(const char *) = ^(const char *cpath) {
        if (!cpath || !cpath[0]) return;
        OpenRootsHit(rs, n, slashRoot, cpath, mark);
    };
    int count = proc_listallpids(NULL, 0);
    int capacity = MAX(count, 0) + 64;
    pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
    count = pids && count > 0 ? proc_listallpids(pids, (int)(capacity * sizeof(pid_t))) : 0;
    use.complete = count > 0 && count < capacity;
    uid_t me = getuid();
#ifdef MM_TESTS
    NSString *fixture = names ? Real(Env(@"MINMACS_HOME")) : nil;
    // A fixture names an account it runs a process under, as another user's would, since a test cannot start one.
    NSString *otherAccount = MMClutterRoot().length ? Env(@"MINMACS_TEST_OTHER_ACCOUNT") : nil;
    if (otherAccount) [others addObject:@((uid_t)otherAccount.longLongValue)];
#endif
    for (int i = 0; i < count; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_bsdshortinfo bi;
        errno = 0;
        if (proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bi, sizeof bi) != sizeof bi) {
            if (errno != ESRCH) use.complete = NO;
            continue;
        }
        if (bi.pbsi_status == SZOMB) continue;
        if (bi.pbsi_uid != me) {
            // Another account's process: its working folder and files cannot be read without root. Root is not counted;
            // see AccountCanEnter.
            if (bi.pbsi_uid != 0) [others addObject:@(bi.pbsi_uid)];
            continue;
        }
        if (names) {
            NSString *comm = [[NSString alloc] initWithBytes:bi.pbsi_comm
                length:strnlen(bi.pbsi_comm, sizeof bi.pbsi_comm) encoding:NSUTF8StringEncoding];
            if (comm.length) [running addObject:comm];
        }
        char exe[PROC_PIDPATHINFO_MAXSIZE];
        errno = 0;
        BOOL gotPath = proc_pidpath(pid, exe, sizeof exe) > 0;
        BOOL required = names;
#ifdef MM_TESTS
        // Real processes can still supply positive hits. Only fixture processes require complete reads in a test.
        if (fixture) required = pid == getpid() || (gotPath && Inside(@(exe), fixture));
#endif
        if (gotPath) {
            see(exe);
            if (names) [running addObject:@(exe).lastPathComponent];
        } else if (required && errno != ESRCH) use.complete = NO;
        struct proc_vnodepathinfo vp;
        errno = 0;
        if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vp, sizeof vp) == sizeof vp) see(vp.pvi_cdir.vip_path);
        else if (required && errno != ESRCH) use.complete = NO;
        if (!ReadOpenFiles(pid, see) && required && !ReadOpenFiles(pid, see)) use.complete = NO;
    }
#ifdef MM_TESTS
    // Only fixture processes must read in full in a test, so no real gap can be made to order. From the moment the file
    // a fixture names exists, every census is incomplete, as one with a process it could not read would be. A check
    // makes the file while the move holds, so only the census at the move is incomplete.
    NSString *gap = MMClutterRoot().length ? Env(@"MINMACS_TEST_CENSUS_GAP") : nil;
    struct stat gapStat;
    if (gap && lstat(gap.fileSystemRepresentation, &gapStat) == 0) use.complete = NO;
#endif
    free(pids);
    for (size_t i = 0; i < n; i++) free(rs[i].path);
    free(rs);
    [held enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { [hit addObject:byReal[reals[i]]]; }];
    return use;
}

NSSet<NSString *> *MMOpenUnder(NSArray<NSString *> *roots) {
    return OpenUnder(roots, NO).held;
}

#pragma mark - Walks

typedef struct { NSTimeInterval newest; NSUInteger entries; BOOL special, unsafe, tooBig, failed; } MMTreeFacts;

/// NN treeFacts: the newest mtime in the tree and whether it holds a socket, FIFO or device. Never follows a symlink.
static MMTreeFacts ReadTreeFacts(NSString *path, const dev_t *scopeDevice, BOOL (^visit)(FTSENT *)) {
    MMTreeFacts t = {0};
    char *argv[] = { (char *)path.fileSystemRepresentation, NULL };
    FTS *fts = fts_open(argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) { t.failed = YES; return t; }
    FTSENT *e;
    for (;;) {
        errno = 0;
        e = fts_read(fts);
        if (!e) { if (errno) t.failed = YES; break; }
        if (e->fts_info == FTS_DP) continue;
        if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS || e->fts_info == FTS_DC) { t.failed = YES; continue; }
        if (++t.entries > kWalkMax) { t.tooBig = YES; break; }
        struct stat *st = e->fts_statp;
        if (scopeDevice && (!st || st->st_dev != *scopeDevice || st->st_uid != getuid() ||
            (!S_ISDIR(st->st_mode) && (!S_ISREG(st->st_mode) || st->st_nlink != 1)))) { t.failed = YES; break; }
        if (visit && !visit(e)) { t.failed = YES; break; }
        if (!st) continue;
        double m = st->st_mtimespec.tv_sec + st->st_mtimespec.tv_nsec / 1e9;
        if (m > t.newest) t.newest = m;
        if (S_ISSOCK(st->st_mode) || S_ISFIFO(st->st_mode) || S_ISCHR(st->st_mode) || S_ISBLK(st->st_mode)) t.special = YES;
    }
    fts_close(fts);
    return t;
}

static MMTreeFacts TreeFacts(NSString *path) { return ReadTreeFacts(path, NULL, nil); }

typedef NSDictionary<NSString *, NSData *> MMClutterTrashManifest;

static BOOL SameCacheStat(const struct stat *a, const struct stat *b) {
    return SameTrashStat(a, b) && (!S_ISREG(a->st_mode) || SameTime(a->st_atimespec, b->st_atimespec));
}

static BOOL SameCacheParent(const struct stat *a, const struct stat *b) {
    return S_ISDIR(b->st_mode) && a->st_dev == b->st_dev && a->st_ino == b->st_ino && a->st_gen == b->st_gen &&
           SameTime(a->st_birthtimespec, b->st_birthtimespec);
}

static struct dirent *CacheReadDir(DIR *dir, NSUInteger seen) {
    errno = 0;
#ifdef MM_TESTS
    NSString *fault = Env(@"MINMACS_TEST_CACHE_READDIR");
    if (fault.length && MMClutterRoot().length && seen == (NSUInteger)fault.integerValue) {
        errno = EIO;
        return NULL;
    }
#endif
    (void)seen;
    return readdir(dir);
}

/// Darwin FTS can swallow errors from a directory read. A descriptor walk distinguishes an error from EOF.
static void GuardedTree(int parent, const char *name, NSString *path, const struct stat *st, dev_t device,
                        MMTreeFacts *tree, NSMutableDictionary *capture, MMClutterTrashManifest *expected) {
    if (++tree->entries > kWalkMax) { tree->tooBig = YES; return; }
    BOOL file = S_ISREG(st->st_mode), folder = S_ISDIR(st->st_mode);
    if (st->st_dev != device || st->st_uid != getuid() || (!folder && (!file || st->st_nlink != 1))) {
        tree->unsafe = YES;
        return;
    }
    NSData *saved = expected[path];
    if (expected && (!saved || !SameCacheStat(st, saved.bytes))) { tree->failed = YES; return; }
    if (capture) capture[path] = [NSData dataWithBytes:st length:sizeof(*st)];
    tree->newest = MAX(tree->newest, st->st_mtimespec.tv_sec + st->st_mtimespec.tv_nsec / 1e9);
    if (file) {
        tree->newest = MAX(tree->newest, st->st_atimespec.tv_sec + st->st_atimespec.tv_nsec / 1e9);
        return;
    }

    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat opened, after;
    DIR *dir = fd >= 0 && fstat(fd, &opened) == 0 && SameCacheStat(st, &opened) ? fdopendir(fd) : NULL;
    if (!dir) { if (fd >= 0) close(fd); tree->failed = YES; return; }
    NSUInteger seen = 0;
    while (!tree->unsafe && !tree->tooBig && !tree->failed) {
        struct dirent *entry = CacheReadDir(dir, seen);
        if (!entry) { if (errno) tree->failed = YES; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        seen++;
        struct stat child;
        NSString *leaf = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:entry->d_name length:entry->d_namlen];
        if (!leaf || fstatat(fd, entry->d_name, &child, AT_SYMLINK_NOFOLLOW) != 0) { tree->failed = YES; break; }
        GuardedTree(fd, entry->d_name, [path stringByAppendingPathComponent:leaf], &child, device, tree, capture, expected);
    }
    if (fstat(fd, &after) != 0 || !SameCacheStat(&opened, &after)) tree->failed = YES;
    closedir(dir);
}

static MMTreeFacts GuardedTreeFacts(NSString *path, const struct stat *root, struct stat *parent,
                                    NSMutableDictionary *capture, MMClutterTrashManifest *expected) {
    MMTreeFacts tree = {0};
    NSString *folder = path.stringByDeletingLastPathComponent;
    const char *name = path.lastPathComponent.fileSystemRepresentation;
    int fd = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    struct stat st, before, after;
    if (fd < 0 || !name || fstat(fd, &before) != 0 || fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 ||
        (root && !SameCacheStat(root, &st))) {
        tree.failed = YES;
    } else {
        GuardedTree(fd, name, path, &st, before.st_dev, &tree, capture, expected);
        if (fstatat(AT_FDCWD, folder.fileSystemRepresentation, &after, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY) != 0 ||
            !SameCacheParent(&before, &after) || fstatat(fd, name, &after, AT_SYMLINK_NOFOLLOW) != 0 ||
            !SameCacheStat(&st, &after) || (expected && expected.count != tree.entries)) tree.failed = YES;
        if (parent) *parent = before;
    }
    if (fd >= 0) close(fd);
    return tree;
}

// Darwin's FSIOC_FD_ONLY_OPEN_ONCE is defined in XNU's sys/fsctl.h. The SDK exposes ffsctl but omits the selector.
// The kernel accounts for the caller's descriptor and returns EBUSY for any other vnode reference: an open file, a cwd
// or a mapping, of any process and any user. That covers a disk image's helper and a VM's backing file. A folder with
// entries always answers EBUSY, since its children's vnodes reference it, so only files and empty folders can ask.
static const unsigned long kOnlyOpenOnce = _IOWR('A', 21, uint32_t);

/// Issue #319. 0 when this check is the only user of the file it saw in the walk, EBUSY when something else uses it,
/// ESTALE when another entry now has the name or the file changed since the walk, or the errno that stopped the check.
/// EBUSY wins over ESTALE: on APFS, mapping a file whose atime is older than its ctime advances the atime, so a VM that
/// maps its image after the walk also changes the stat, and only the kernel's answer names the use.
/// O_NOFOLLOW_ANY refuses a link in any component, the last one too; with O_NOFOLLOW as well, open fails with EINVAL.
static int PayloadEntryUse(NSString *path, const struct stat *seen) {
    int flags = O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC;
    int fd = open(path.fileSystemRepresentation, flags);
    if (fd < 0) return errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? ESTALE : errno;
    uint32_t unused = 0;
    int error = ffsctl(fd, kOnlyOpenOnce, &unused, 0) == 0 ? 0 : errno;
    if (error != EBUSY) {
        struct stat st;
        // The whole stat, not only the inode: a file written and closed since the walk keeps its inode.
        if (fstat(fd, &st) != 0) error = errno;
        else if (!SameCacheStat(&st, seen)) error = ESTALE;
    }
#ifdef MM_TESTS
    if (Env(@"MINMACS_TEST_PAYLOAD_USE") && MMClutterRoot().length && !error) error = EIO;
#endif
    close(fd);
    return error;
}

/// An attached disk image whose path is the payload or inside it.
static BOOL ImageAtPath(MMAttachedImages *images, NSString *path) {
    NSString *real = Real(path);
    for (NSString *image in images.paths) if (InsideOrSame(image, path) || InsideOrSame(image, real)) return YES;
    return NO;
}

/// Whether uid may search a folder with this stat by its mode: the owner's bit, the group's when uid is in the group or
/// that cannot be told, else the others' bit. An ACL is ACLAllowsSearch's.
static BOOL ModeLetsSearch(uid_t uid, const struct stat *st) {
    if (st->st_uid == uid) return (st->st_mode & S_IXUSR) != 0;
    if (st->st_mode & S_IXOTH) return YES;
    if (!(st->st_mode & S_IXGRP)) return NO;
    uuid_t user, group;
    int member = 1;
    if (mbr_uid_to_uuid(uid, user) != 0 || mbr_gid_to_uuid(st->st_gid, group) != 0 ||
        mbr_check_membership(user, group, &member) != 0) return YES;
    return member != 0;
}

/// YES when the folder's ACL has an allow entry that grants search, or the ACL cannot be read. Deny entries are not
/// counted, so this may say yes where the kernel says no, never the other way.
static BOOL ACLAllowsSearch(const char *path) {
    errno = 0;
    acl_t acl = acl_get_link_np(path, ACL_TYPE_EXTENDED);
    if (!acl) return errno != ENOENT && errno != ENOATTR;
    BOOL allows = NO;
    acl_entry_t entry;
    for (int which = ACL_FIRST_ENTRY; !allows && acl_get_entry(acl, which, &entry) == 0; which = ACL_NEXT_ENTRY) {
        acl_tag_t tag;
        acl_permset_t perms;
        if (acl_get_tag_type(entry, &tag) != 0 || acl_get_permset(entry, &perms) != 0) allows = YES;
        else if (tag == ACL_EXTENDED_ALLOW && acl_get_perm_np(perms, ACL_SEARCH) != 0) allows = YES;
    }
    acl_free(acl);
    return allows;
}

/// Issue #319. YES when a process of account uid may have path, or a folder in it, as its working folder: no folder
/// from path up to / is closed to it by its mode and ACL. Neither the census nor the kernel check can see that: the
/// census reads only this account's processes, and a folder with entries always answers the kernel's check as busy.
/// ~/Library is closed to other accounts, so its caches pass. Root can open any folder and its processes cannot be read
/// here; a root process is not counted, as that would keep every payload folder for good.
static BOOL AccountCanEnter(uid_t uid, NSString *path) {
    NSString *stop = @"/";
#ifdef MM_TESTS
    // A fixture's root stands in for /: the folders above it are the test host's.
    NSString *fixtureRoot = MMClutterRoot();
    if (fixtureRoot.length && InsideOrSame(Real(path), fixtureRoot)) stop = fixtureRoot;
#endif
    for (NSString *p = Real(path);; p = p.stringByDeletingLastPathComponent) {
        struct stat st;
        if (lstat(p.fileSystemRepresentation, &st) != 0) return YES;
        if (S_ISDIR(st.st_mode) && !ModeLetsSearch(uid, &st) && !ACLAllowsSearch(p.fileSystemRepresentation)) return NO;
        if ([p isEqualToString:stop] || p.length <= 1) return YES;
    }
}

/// Issue #319. Nil when nothing uses an installer or VM image payload now. Else why it stays: *inUse is YES for a
/// use found and NO for one that cannot be ruled out. Every file the walk saw is checked, so a VM that mapped a file
/// and closed its descriptor, or a process of another user, still counts. A folder as this account's cwd is the
/// census's to find; a folder another account in others can open is kept, as its cwd cannot be read.
static NSString *PayloadUseWhy(NSString *path, MMClutterTrashManifest *manifest, MMAttachedImages *images,
                               NSSet<NSNumber *> *others, BOOL *inUse) {
    *inUse = NO;
    if (!manifest) {
        NSMutableDictionary *walked = [NSMutableDictionary new];
        MMTreeFacts tree = GuardedTreeFacts(path, NULL, NULL, walked, nil);
        if (tree.failed || tree.unsafe || tree.tooBig || !walked.count) return kPayloadUseUnknown;
        manifest = walked;
    }
    if (!images) return kPayloadImagesUnknown;
    if (ImageAtPath(images, path)) { *inUse = YES; return kPayloadAttached; }
    NSArray<NSString *> *entries = [manifest.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in entries) {
        const struct stat *st = manifest[entry].bytes;
        if ([images.files containsObject:FileKey(st->st_dev, st->st_ino)]) { *inUse = YES; return kPayloadAttached; }
    }
    const struct stat *top = manifest[path].bytes;
    if (!top || S_ISDIR(top->st_mode)) {
        if (!others) return kPayloadUseUnknown;
        for (NSNumber *uid in others) if (AccountCanEnter((uid_t)uid.unsignedIntValue, path)) return kPayloadOtherAccount;
    }
    for (NSString *entry in entries) {
        const struct stat *st = manifest[entry].bytes;
        if (!S_ISREG(st->st_mode)) continue;
        int error = PayloadEntryUse(entry, st);
        if (error == EBUSY) { *inUse = YES; return kPayloadInUse; }
        if (error == ESTALE) return kPayloadChanged;
        if (error) return kPayloadUseUnknown;
    }
    return nil;
}

/// Read the same scratch structure for scope validation and at the point of mutation. Include change times so
/// writes, link changes and replaced descendants are caught even when the top-level directory is unchanged.
static BOOL ScopedScratchTree(NSString *path, const struct stat *root, NSMutableDictionary *capture,
                              MMClutterTrashManifest *expected, NSTimeInterval *newest) {
    __block BOOL sawScratchpad = NO;
    MMTreeFacts tree = ReadTreeFacts(path, &root->st_dev, ^BOOL(FTSENT *e) {
        if (e->fts_level == 0 && !SameTrashStat(e->fts_statp, root)) return NO;
        if (e->fts_level == 1) {
            if (strcmp(e->fts_name, "scratchpad") != 0 || e->fts_info != FTS_D) return NO;
            sawScratchpad = YES;
        }
        if (!capture && !expected) return YES;
        NSString *name = @(e->fts_path);
        if (!name) return NO;
        if (capture) capture[name] = [NSData dataWithBytes:e->fts_statp length:sizeof(struct stat)];
        NSData *saved = expected[name];
        return !expected || (saved && SameTrashStat(e->fts_statp, saved.bytes));
    });
    if (newest) *newest = tree.newest;
    return sawScratchpad && !tree.failed && !tree.tooBig && (!expected || expected.count == tree.entries);
}

@interface MMClutterTrashCheck ()
@property (readonly) NSTimeInterval newest;
@property (readonly) MMClutterTrashManifest *manifest;
/// Set for an installer or VM image payload, whose use is checked again at the move. Issue #319.
@property BOOL payload;
- (instancetype)initWithChromeClone:(NSString *)path root:(const struct stat *)root;
- (instancetype)initWithPath:(NSString *)path root:(const struct stat *)root
                     manifest:(MMClutterTrashManifest *)manifest newest:(NSTimeInterval)newest;
- (instancetype)initWithCachePath:(NSString *)path root:(const struct stat *)root parent:(const struct stat *)parent
                          manifest:(MMClutterTrashManifest *)manifest newest:(NSTimeInterval)newest;
@end

@implementation MMClutterTrashCheck {
    NSString *_path;
    struct stat _root;
    MMClutterTrashManifest *_manifest;
    BOOL _chromeClone;
    struct stat _cacheParent;
    BOOL _guardedCache;
}

- (instancetype)initWithPath:(NSString *)path root:(const struct stat *)root
                     manifest:(MMClutterTrashManifest *)manifest newest:(NSTimeInterval)newest {
    if ((self = [super init])) {
        _path = [path copy];
        _root = *root;
        _manifest = [manifest copy];
        _newest = newest;
        _identity = @{@"ino": @(root->st_ino), @"dev": @(root->st_dev)};
    }
    return self;
}

- (instancetype)initWithChromeClone:(NSString *)path root:(const struct stat *)root {
    if ((self = [self initWithPath:path root:root manifest:nil newest:0])) _chromeClone = YES;
    return self;
}

- (BOOL)isChromeClone { return _chromeClone; }

- (instancetype)initWithCachePath:(NSString *)path root:(const struct stat *)root parent:(const struct stat *)parent
                          manifest:(MMClutterTrashManifest *)manifest newest:(NSTimeInterval)newest {
    if ((self = [self initWithPath:path root:root manifest:manifest newest:newest])) {
        _guardedCache = YES;
        _cacheParent = *parent;
    }
    return self;
}

- (BOOL)matchesPath:(NSString *)path {
    if (![_path isEqualToString:path]) return NO;
    if (_chromeClone) return [self matchesIdentityAtPath:path];
    if (_guardedCache) {
        MMTreeFacts tree = GuardedTreeFacts(path, &_root, NULL, nil, _manifest);
        return !tree.failed && !tree.unsafe && !tree.tooBig && [self matchesIdentityAtPath:path];
    }
    if (!MMElevatedEnabled(MMElevatedTempCleanup)) return NO;
    if (_manifest ? !ScopedScratchTree(path, &_root, nil, _manifest, NULL) : !EmptyScopedDirectory(path, &_root)) return NO;
    return [self matchesIdentityAtPath:path];
}

- (int)emptyDirectoryUseErrorAtPath:(NSString *)path {
    if (_manifest || ![_path isEqualToString:path] || !MMElevatedEnabled(MMElevatedTempCleanup)) return ESTALE;
    const char *name = path.fileSystemRepresentation;
    DIR *dir = OpenEmptyScopedDirectory(name, &_root);
    if (!dir) return ESTALE;
    // kOnlyOpenOnce: the kernel returns EBUSY for another vnode reference, including a cwd.
    uint32_t unused = 0;
    int error = ffsctl(dirfd(dir), kOnlyOpenOnce, &unused, 0) == 0 ? 0 : errno;
    closedir(dir);
    if (error) return error;
    struct stat st;
    if (!MMElevatedEnabled(MMElevatedTempCleanup) ||
        fstatat(AT_FDCWD, name, &st, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY) != 0 || !SameTrashStat(&st, &_root)) return ESTALE;
    return 0;
}

- (MMClutterTrashManifest *)manifest { return _manifest; }

- (NSString *)payloadUseProblemAtPath:(NSString *)path inUse:(BOOL *)inUse {
    BOOL found = NO;
    NSString *why = nil;
    if (_payload && ![_path isEqualToString:path]) why = kPayloadChanged;
    else if (_payload) {
        // The slow reads first: hdiutil's list can take 15 seconds. Then a census whose completeness counts, as the
        // scan's does, and the kernel's check of every file against the stat the walk saw.
        MMAttachedImages *images = AttachedImages();
        MMClutterUsage *use = OpenUnder(@[path], YES);
        if (use.held.count) { found = YES; why = kPayloadInUse; }
        else if (!use.complete) why = kPayloadUseUnknown;
        else why = PayloadUseWhy(path, _manifest, images, use.otherAccounts, &found);
        // Last, the whole tree again: a file written and closed during the checks keeps its inode but not its stat.
        BOOL rewalk = YES;
#ifdef MM_TESTS
        // Each change the stat comparison in PayloadEntryUse sees also leaves a ctime this walk sees. A fixture turns
        // the walk off, so a check shows the comparison on its own.
        if (Env(@"MINMACS_TEST_PAYLOAD_NO_REWALK") && MMClutterRoot().length) rewalk = NO;
#endif
        if (!why && rewalk) {
            MMTreeFacts tree = GuardedTreeFacts(path, &_root, NULL, nil, _manifest);
            if (tree.failed || tree.unsafe || tree.tooBig) why = kPayloadChanged;
        }
    }
    if (inUse) *inUse = found;
    return why;
}

- (BOOL)matchesIdentityAtPath:(NSString *)path {
    if (![_path isEqualToString:path]) return NO;
    struct stat st;
    if (_chromeClone) return
        fstatat(AT_FDCWD, path.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY) == 0 &&
        SameChromeDirectory(&st, &_root);
    if (_guardedCache) {
        NSString *parent = path.stringByDeletingLastPathComponent;
        int flags = AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY;
        return fstatat(AT_FDCWD, parent.fileSystemRepresentation, &st, flags) == 0 && SameCacheParent(&_cacheParent, &st) &&
               fstatat(AT_FDCWD, path.fileSystemRepresentation, &st, flags) == 0 && SameCacheStat(&_root, &st);
    }
    return MMElevatedEnabled(MMElevatedTempCleanup) && ScopedPathIsReal(path) &&
           lstat(path.fileSystemRepresentation, &st) == 0 && SameTrashStat(&st, &_root);
}
@end

static BOOL IsUUID(NSString *s);

static BOOL ScopedTempMatches(NSString *target, MMClutterKind *kind, NSString *root) {
    for (NSString *pat in kind.leafPatterns) {
        NSString *scoped = ScopedTempPattern(pat, root);
        if (scoped && Match(scoped, target)) return YES;
    }
    return NO;
}

static NSString *ElevatedTempWhyNot(NSString *path, MMClutterKind *kind, NSString *root, const struct stat *st,
                                    MMClutterTrashCheck **check) {
    NSString *target = kind.isFamily ? path.stringByDeletingLastPathComponent : path;
    if (!ScopedTempMatches(target, kind, root)) return @"it is outside MinMacs’s temp cleanup scope";
    dev_t device;
    if (!StartupDataDevice(root, &device) || st->st_dev != device || !S_ISDIR(st->st_mode) || !ScopedPathIsReal(path))
        return @"it is not a folder you own on the startup volume";
    NSMutableDictionary *manifest = nil;
    NSTimeInterval newest = st->st_mtimespec.tv_sec + st->st_mtimespec.tv_nsec / 1e9;
    if (kind.isScratch) {
        NSString *scratch = [path stringByAppendingPathComponent:@"scratchpad"];
        NSArray *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil];
        if (!IsUUID(path.lastPathComponent) || ![children isEqualToArray:@[@"scratchpad"]] || !PlainScopedDirectory(scratch, device, YES))
            return @"it is not a session folder containing only Claude Code scratch";
        if (check) manifest = [NSMutableDictionary new];
        if (!ScopedScratchTree(path, st, manifest, nil, &newest)) return @"its scratch contains linked, unreadable or unverified files";
    } else if (!EmptyScopedDirectory(path, st)) {
        return @"only empty temp folders can go";
    }
    if (check) *check = [[MMClutterTrashCheck alloc] initWithPath:path root:st manifest:manifest newest:newest];
    return nil;
}

static NSString *PostgresClient(NSString *cluster) {
    NSString *psql = MMClutterToolPath(@"psql");
    if (psql || Env(@"MINMACS_HOME")) return psql;
    // Versioned Homebrew installs can be keg-only. Postgres.app also ships its own client.
    NSString *version = cluster.lastPathComponent;
    if (![version hasPrefix:@"postgresql@"]) version = @"postgresql";
    for (NSString *dir in @[@"/opt/homebrew/opt", @"/usr/local/opt"]) {
        for (NSString *formula in @[version, @"libpq"]) {
            NSString *path = [[dir stringByAppendingPathComponent:formula] stringByAppendingPathComponent:@"bin/psql"];
            if ([NSFileManager.defaultManager isExecutableFileAtPath:path]) return path;
        }
    }
    psql = @"/Applications/Postgres.app/Contents/Versions/latest/bin/psql";
    return [NSFileManager.defaultManager isExecutableFileAtPath:psql] ? psql : nil;
}

/// Report databases from this cluster's local socket. The server identifies its data directory so a stale PID file
/// or a reused socket cannot map names to the wrong on-disk folders.
static NSArray *PostgresDatabases(NSString *cluster) {
    NSArray<NSString *> *pid = [ToolText([cluster stringByAppendingPathComponent:@"postmaster.pid"]) componentsSeparatedByString:@"\n"];
    if (pid.count < 5 || ![pid[1] isAbsolutePath] || ![Real(pid[1]) isEqual:Real(cluster)]) return nil;
    NSString *port = pid[3], *socket = pid[4];
    int n = port.intValue;
    if (n < 1 || n > 65535 || ![port isEqualToString:[NSString stringWithFormat:@"%d", n]]) return nil;
    if (!socket.isAbsolutePath || [socket containsString:@","]) return nil;

    NSString *psql = PostgresClient(cluster);
    if (!psql) return nil;
    NSString *sql = @"SELECT json_build_object('dataDirectory', current_setting('data_directory'), "
                     "'databases', json_agg(json_build_object('oid', d.oid::bigint, 'name', d.datname, 'connected', "
                     "EXISTS (SELECT FROM pg_stat_activity AS a WHERE a.datid = d.oid)))) "
                     "FROM pg_database AS d JOIN pg_tablespace AS t ON t.oid = d.dattablespace "
                     "WHERE NOT d.datistemplate AND t.spcname = 'pg_default' "
                     "AND d.datname ~ '^(barkpark_(cloud_)?test_[A-Za-z0-9_-]+|bench)$'";
    NSDictionary *env = @{@"PGPASSFILE": @"/dev/null", @"PGCONNECT_TIMEOUT": @"2",
                          @"PGOPTIONS": @"-c default_transaction_read_only=on -c statement_timeout=2000 -c search_path=pg_catalog"};
    NSData *out = nil;
    MMRunResult run = MMRun(psql, @[@"-X", @"-w", @"-At", @"-h", socket, @"-p", port, @"-d", @"postgres", @"-c", sql],
                           nil, env, nil, 5, &out, NULL);
    if (run.status != 0 || run.timedOut || !out.length) return nil;
    NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:out options:0 error:nil];
    if (![reply isKindOfClass:NSDictionary.class] || ![Real(Str(reply[@"dataDirectory"])) isEqual:Real(cluster)]) return nil;
    return [reply[@"databases"] isKindOfClass:NSArray.class] ? reply[@"databases"] : nil;
}

/// Whether a name the server sent is one this report may list: `bench`, or barkpark's `barkpark_test_<suffix>` and
/// `barkpark_cloud_test_<suffix>`, the same pattern the query asks for. Any other name stays in the data folder.
static BOOL PostgresTestName(NSString *name) {
    if ([name isEqualToString:@"bench"]) return YES;
    NSString *rest = nil;
    for (NSString *prefix in @[@"barkpark_test_", @"barkpark_cloud_test_"])
        if ([name hasPrefix:prefix]) rest = [name substringFromIndex:prefix.length];
    if (!rest.length) return NO;
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
                            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"] invertedSet];
    return [rest rangeOfCharacterFromSet:bad].location == NSNotFound;
}

/// The worktree slug in a per-checkout test database name, `barkpark_test_wt_<slug>_<hash>` or
/// `barkpark_cloud_test_wt_<slug>_<hash>`. "" for a name with no `_wt_` part, nil for one with no slug or no hash.
static NSString *PostgresWorktreeSlug(NSString *name) {
    for (NSString *prefix in @[@"barkpark_test_wt_", @"barkpark_cloud_test_wt_"]) {
        if (![name hasPrefix:prefix]) continue;
        NSString *rest = [name substringFromIndex:prefix.length];
        NSRange last = [rest rangeOfString:@"_" options:NSBackwardsSearch];
        if (last.location == NSNotFound || last.location == 0 || NSMaxRange(last) == rest.length) return nil;
        return [rest substringToIndex:last.location];
    }
    return @"";
}

/// The slug barkpark's config/test.exs gives a checkout: its folder name in lower case, each run of characters other
/// than a to z and 0 to 9 as one "_", the first 24 characters, with no "_" at either end.
static NSString *PostgresCheckoutSlug(NSString *checkout) {
    NSString *lower = checkout.lastPathComponent.lowercaseString;
    NSMutableString *slug = [NSMutableString new];
    BOOL gap = NO;
    for (NSUInteger n = 0; n < lower.length; n++) {
        unichar c = [lower characterAtIndex:n];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            if (gap) [slug appendString:@"_"];
            gap = NO;
            [slug appendFormat:@"%C", c];
        } else gap = YES;
    }
    if (gap) [slug appendString:@"_"];
    NSString *cut = slug.length > 24 ? [slug substringToIndex:24] : slug;
    return [cut stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"_"]];
}

static NSString *const kPostgresWorktreeGone = @"No checkout MinMacs knows has the folder name this database was made "
                                                "for, PostgreSQL reports no connections, and its files were last changed "
                                                "over two days ago";

/// A name and no sessions come from PostgreSQL. The newest mtime comes from that database's files. With custom
/// tablespaces the base folder may hold only part of a database, so those clusters stay as one data-folder report.
/// It follows barkpark's scripts/reap-test-databases.sh and only reports: a database is listed when it has no
/// connection and its files are more than 48 hours old, and a `_wt_` name also needs its worktree gone. A `_wt_` name
/// whose slug matches a checkout folder that exists stays in the data folder, and so does every `_wt_` name when
/// MinMacs knows no checkout or the name has no slug, since then nothing shows its worktree is gone.
static NSArray<MMClutterItem *> *StalePostgresDatabases(MMClutterItem *cluster, NSDate *now, NSArray<NSString *> *projects) {
    NSArray *tablespaces = [NSFileManager.defaultManager contentsOfDirectoryAtPath:
                            [cluster.path stringByAppendingPathComponent:@"pg_tblspc"] error:nil];
    if (!tablespaces || tablespaces.count) return @[];
    struct stat clusterStat;
    if (lstat(cluster.path.fileSystemRepresentation, &clusterStat) != 0) return @[];
    NSString *realCluster = Real(cluster.path);
    NSMutableSet<NSString *> *checkouts = [NSMutableSet new];
    for (NSString *p in projects) {
        BOOL dir = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&dir] && dir) [checkouts addObject:PostgresCheckoutSlug(p)];
    }
    NSMutableArray *out = [NSMutableArray new];
    for (NSDictionary *db in PostgresDatabases(cluster.path)) {
        if (![db isKindOfClass:NSDictionary.class] || ![db[@"connected"] isEqual:@NO]) continue;
        NSString *name = Str(db[@"name"]);
        NSNumber *oid = [db[@"oid"] isKindOfClass:NSNumber.class] ? db[@"oid"] : nil;
        unsigned long long number = oid.unsignedLongLongValue;
        if (!name || !PostgresTestName(name) || !number || number > UINT32_MAX) continue;
        NSString *slug = PostgresWorktreeSlug(name);
        BOOL worktree = slug.length > 0;
        if (!slug || (worktree && (!checkouts.count || [checkouts containsObject:slug]))) continue;
        NSString *relative = [NSString stringWithFormat:@"base/%llu", number];
        NSString *path = [cluster.path stringByAppendingPathComponent:relative];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_dev != clusterStat.st_dev ||
            ![Real(path) isEqual:[realCluster stringByAppendingPathComponent:relative]]) continue;
        MMTreeFacts t = TreeFacts(path);
        if (t.failed || t.tooBig || t.special || t.newest <= 0 || now.timeIntervalSince1970 - t.newest <= 48 * 3600) continue;
        MMClutterItem *item = [MMClutterItem new];
        item.kind = cluster.kind; item.path = path; item.members = @[path]; item.databaseName = name;
        item.lastUsed = [NSDate dateWithTimeIntervalSince1970:t.newest];
        item.state = MMClutterKept;
        item.why = worktree ? kPostgresWorktreeGone
                        : @"PostgreSQL reports no connections, and its files were last changed over two days ago";
        [out addObject:item];
    }
    return out;
}

/// The newest mtime of a folder and its first level, for rows that only show when they were last used.
static NSTimeInterval ShallowNewest(NSString *path) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return 0;
    double newest = st.st_mtimespec.tv_sec;
    if (S_ISDIR(st.st_mode))
        for (NSString *c in [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil]) {
            struct stat cs;
            if (lstat([path stringByAppendingPathComponent:c].fileSystemRepresentation, &cs) == 0 && cs.st_mtimespec.tv_sec > newest) newest = cs.st_mtimespec.tv_sec;
        }
    return newest;
}

#pragma mark - Git

/// `git ls-files -- name` in dir, read-only, through MMGit, so the git is MMGitPath's and the child runs through
/// MMRun. git runs on its own queue, no.guerrilla.minmacs.core.clutter.git, and the caller waits for it. In the app
/// only actions and verbs ask, off main. The cold CLI may ask from its main thread. Its output, or nil with *status
/// not 0, which keeps the folder.
static NSString *GitLsFiles(NSString *dir, NSString *name, int *status) {
    *status = -1;
    if (!MMGitPath()) return nil;
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = MMQueue(@"core", @"clutter.git", QOS_CLASS_UTILITY); });
    __block NSString *out = nil;
    __block int st = -1;
    // dispatch_sync would run the block on the caller's thread, which may be the CLI's main, where MMGit refuses.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(q, ^{ out = MMGit(dir, @[@"ls-files", @"--", name], 10, &st); dispatch_semaphore_signal(done); });
    // A pass that has not finished keeps the folder, and its block may still write out and st, so neither is read.
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC))) return nil;
    *status = out ? st : -1;
    return out;
}

#pragma mark - Families

/// NN familyKeyOf: the name with one random suffix stripped, as "prefix" plus the separator, or nil.
/// Issue #86: a port number after a separator is a suffix too, as in "dev-chrome-9391", so 4 or 5 digits count there.
static NSString *FamilyKey(NSString *name) {
    NSUInteger n = name.length, i = n;
    while (i > 0 && isdigit([name characterAtIndex:i - 1])) i--;
    if (n - i >= 6 && i > 0) return [name substringToIndex:i];   // MkdirTemp("prefix") or "prefix-123456"
    if (n - i >= 4 && i > 1 && [@"-_." rangeOfString:[name substringWithRange:NSMakeRange(i - 1, 1)]].location != NSNotFound)
        return [name substringToIndex:i];                        // "prefix-9391", a folder named after its port
    NSRange r = [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"-_."] options:NSBackwardsSearch];
    if (r.location == NSNotFound || r.location == 0) return nil;
    NSString *tail = [name substringFromIndex:r.location + 1];
    if (tail.length < 6) return nil;
    BOOL lower = YES, upper = YES;
    for (NSUInteger k = 0; k < tail.length; k++) {
        unichar c = [tail characterAtIndex:k];
        if (!isalnum(c)) return nil;
        if (!islower(c)) lower = NO;
        if (!isupper(c)) upper = NO;
    }
    if (lower || upper) return nil;   // a word, not a random suffix
    return [name substringToIndex:r.location + 1];
}

/// What a scan's walls read that cannot change while it runs: the home folders, the roots and MinMacs's own folders,
/// each resolved once, and each never pattern's glob, read once. A scan judges every member of every item, 560 in a
/// TMPDIR like the development Mac's, and each member's walls resolved five paths twice and ran every never glob
/// again. Only the thread that runs the scan sees it, so an action's whyNot: on another queue reads the disk now.
@class MMClutterWallPlan;
@class MMPlaywrightPins;
@interface MMClutterScanMemo : NSObject
@property (copy) NSString *home, *chome, *root, *support, *mmHome;
@property (strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *globs;
/// The checkouts, resolved once for the pass. The owner's profile of a TMPDIR with 45,000 entries put a fifth of a
/// scan in -currentProjects, a realpath of every checkout for every member whyNot: judged.
@property (strong) NSArray<NSString *> *projects;   // strong, so kindFor: knows the pass's own list by pointer
/// The real path of each folder that holds a judged path, so a member that is no symlink is its folder's real path
/// plus its name, one lstat instead of a realpath of every name above it.
@property (strong) NSMutableDictionary<NSString *, NSString *> *realDirs;
/// The file system form of the patterns and paths Match compares, each made once in the pass. Cleared when it grows
/// past kPassCacheMax.
/// Keyed by the string object itself, not its text: the patterns are the rows' own strings, and a path is asked of
/// every row as one object, so no long path is hashed again. Each value is the form and its literal start's length.
@property (strong) NSMapTable<NSString *, NSArray *> *fsr;
@property (strong) MMClutterWallPlan *wallPlan;
/// -kindFor:projects: of each real path asked in the pass, NSNull for none.
@property (strong) NSMutableDictionary<NSString *, id> *kinds;
/// Whether a never pattern of any row matches a folder or a folder above it, by folder.
@property (strong) NSMutableDictionary<NSString *, NSNumber *> *neverAbove;
@property (strong) NSMutableDictionary<NSString *, MMPlaywrightPins *> *playwright;
@end
@implementation MMClutterScanMemo
@end

static NSString *const kScanMemoKey = @"no.guerrilla.minmacs.core.clutter.scanMemo";
static MMClutterScanMemo *ScanMemo(void) { return NSThread.currentThread.threadDictionary[kScanMemoKey]; }

/// Runs block with the memo on this thread, or with the one a scan that called this already holds.
static void WithScanMemoProjects(NSArray<NSString *> *projects, void (^block)(void)) {
    NSMutableDictionary *td = NSThread.currentThread.threadDictionary;
    if (td[kScanMemoKey]) { block(); return; }
    MMClutterScanMemo *m = [MMClutterScanMemo new];
    m.projects = projects;
    m.home = Real(NSHomeDirectory()); m.chome = MMClutterHome(); m.root = MMClutterRoot();
    m.support = Real(MMSupportDir()); m.mmHome = Env(@"MINMACS_HOME") ? Real(Env(@"MINMACS_HOME")) : nil;
    m.globs = [NSMutableDictionary new];
    m.realDirs = [NSMutableDictionary new];
    m.fsr = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                  valueOptions:NSPointerFunctionsStrongMemory];
    m.kinds = [NSMutableDictionary new];
    m.neverAbove = [NSMutableDictionary new];
    td[kScanMemoKey] = m;
    @try { block(); } @finally { [td removeObjectForKey:kScanMemoKey]; }
}

static const NSUInteger kPassCacheMax = 4096;
static NSData *PassFSR(NSString *s, size_t *literal) {
    MMClutterScanMemo *m = ScanMemo();
    if (!m || !s) return nil;
    NSArray *got = [m.fsr objectForKey:s];
    if (!got) {
        const char *c = s.fileSystemRepresentation;
        if (!c) return nil;
        if (m.fsr.count >= kPassCacheMax) [m.fsr removeAllObjects];
        got = @[[NSData dataWithBytes:c length:strlen(c) + 1], @(strcspn(c, "*?[\\"))];
        [m.fsr setObject:got forKey:s];
    }
    if (literal) *literal = [got[1] unsignedLongValue];
    return got[0];
}
/// Real(p) within a pass. A path that lstat says is no symlink resolves as its folder's real path, read once per
/// folder in the pass, plus its own name: realpath would resolve the same folders again for each of 45,000 siblings.
/// A symlink, or a path that is not there, goes through Real as before, so no link is followed differently.
static NSString *RealInPass(NSString *p) {
    MMClutterScanMemo *memo = ScanMemo();
    if (!memo || !p.length || ![p hasPrefix:@"/"] || [p isEqualToString:@"/"]) return Real(p);
    NSString *c = Clean(p);
    struct stat st;
    if (lstat(c.fileSystemRepresentation, &st) != 0 || S_ISLNK(st.st_mode)) return Real(p);
    NSString *dir = c.stringByDeletingLastPathComponent, *name = c.lastPathComponent;
    if (!name.length || [name isEqualToString:@".."] || [name isEqualToString:@"."]) return Real(p);
    NSString *rd = memo.realDirs[dir];
    if (!rd) { rd = Real(dir); memo.realDirs[dir] = rd; }
    return [rd stringByAppendingPathComponent:name];
}

/// The folders nothing may ever touch, and nothing inside the first group either. Matching ignores case,
/// because APFS does by default, as NN's leakCategoricalCheck.
static NSArray<NSString *> *WalledTrees(void) {
    return @[@"/System", @"/Library", @"/usr", @"/bin", @"/sbin", @"/private/etc", @"/Applications", @"/opt", @"/dev",
             @"/Volumes", @"/cores"];
}
/// What the walls compare, lower-cased once: the walled trees under each root with the name each reason gives, the
/// homes, the shared folders in them and the system folders. A pass keeps one; without a pass it is made each time.
@interface MMClutterWallPlan : NSObject
@property NSArray<NSArray<NSString *> *> *walled;         // [lower-cased folder, its name for the reason]
@property NSArray<NSString *> *homes, *homesLower;
@property NSSet<NSString *> *shared, *system;           // lower-cased
@property NSArray<NSString *> *own;                     // MinMacs's own folders, as they are spelled
@end
@implementation MMClutterWallPlan
@end

static MMClutterWallPlan *WallPlan(void) {
    MMClutterScanMemo *memo = ScanMemo();
    if (memo.wallPlan) return memo.wallPlan;
    NSString *home = memo ? memo.home : Real(NSHomeDirectory()), *chome = memo ? memo.chome : MMClutterHome(), *root = memo ? memo.root : MMClutterRoot();
    MMClutterWallPlan *w = [MMClutterWallPlan new];
    NSMutableArray *roots = [NSMutableArray arrayWithObject:@""];
    if (root.length) [roots addObject:root];
    NSMutableArray *walled = [NSMutableArray new];
    for (NSString *r in roots) for (NSString *t in WalledTrees()) [walled addObject:@[[r stringByAppendingString:t].lowercaseString, t]];
    w.walled = walled;
    NSMutableArray *homes = [NSMutableArray arrayWithObject:home ?: @""];
    if (chome && ![chome isEqualToString:home]) [homes addObject:chome];
    w.homes = homes;
    w.homesLower = [homes valueForKey:@"lowercaseString"];
    NSMutableSet *shared = [NSMutableSet new];
    for (NSString *h in homes)
        for (NSString *top in @[@"Library", @"Library/Caches", @"Library/Application Support", @"Library/Developer", @"Library/Logs",
                                @"Library/Containers", @"Library/Group Containers", @"Library/Preferences", @".cache", @".config", @".local"])
            [shared addObject:[h stringByAppendingPathComponent:top].lowercaseString];
    w.shared = shared;
    NSMutableSet *system = [NSMutableSet new];
    for (NSString *top in @[@"/", @"/private", @"/private/tmp", @"/private/var", @"/private/var/folders", @"/Users"])
        for (NSString *r in roots) {
            NSString *x = [r stringByAppendingString:[top isEqualToString:@"/"] && r.length ? @"" : top];
            if (x.length) [system addObject:x.lowercaseString];
        }
    w.system = system;
    NSString *mmHome = memo ? memo.mmHome : Env(@"MINMACS_HOME") ? Real(Env(@"MINMACS_HOME")) : nil;
    w.own = @[(memo ? memo.support : Real(MMSupportDir())) ?: @"", mmHome ?: @"", root ?: @""];
    if (memo) memo.wallPlan = w;
    return w;
}

/// For a guarded row a trailing slash names a directory. A pattern without one names a flat file.
static BOOL CachePathMatches(MMClutterKind *kind, NSString *path, mode_t mode) {
    for (NSString *pattern in kind.guardedPatterns) {
        BOOL directory = kind.guardedPatterns[pattern].boolValue;
        if (mode && !(directory ? S_ISDIR(mode) : S_ISREG(mode))) continue;
        if (GuardedPathMatches(pattern, path, mode == 0)) return YES;
    }
    return NO;
}

#pragma mark - Playwright browser pins

@interface MMPlaywrightPins : NSObject
@property (strong) NSMutableDictionary<NSString *, NSString *> *owners;
@property BOOL incomplete;
@end
@implementation MMPlaywrightPins
@end

/// An absent path is normal during discovery. Permission errors and paths escaping a fixture leave pins unknown.
static NSString *PlaywrightPath(MMPlaywrightPins *pins, NSString *path) {
    char buf[PATH_MAX];
    const char *fs = path.isAbsolutePath ? path.fileSystemRepresentation : NULL;
    if (!fs || !realpath(fs, buf)) {
        if (!fs || errno != ENOENT) pins.incomplete = YES;
        return nil;
    }
    NSString *resolved = @(buf), *fixture = ScanMemo().mmHome;
    if (fixture && !Inside(resolved, fixture)) { pins.incomplete = YES; return nil; }
    return resolved;
}

static NSArray<NSString *> *PlaywrightEntries(MMPlaywrightPins *pins, NSString *path) {
    NSString *dir = PlaywrightPath(pins, path);
    if (!dir) return nil;
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
    if (!names) pins.incomplete = YES;
    return names;
}

static void PlaywrightManifest(MMPlaywrightPins *pins, NSMutableSet<NSString *> *manifests, NSString *path) {
    NSString *package = PlaywrightPath(pins, path);
    if (!package) return;
    NSString *file = PlaywrightPath(pins, [package stringByAppendingPathComponent:@"browsers.json"]);
    if (!file && [path.lastPathComponent isEqualToString:@"playwright"]) {
        // Recent npm packages put the manifest in playwright-core. The resolved package path also finds pnpm's sibling.
        file = PlaywrightPath(pins, [package stringByAppendingPathComponent:@"node_modules/playwright-core/browsers.json"]);
        if (!file) file = PlaywrightPath(pins, [package.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"playwright-core/browsers.json"]);
    }
    if (file) [manifests addObject:file];
    else pins.incomplete = YES;
}

static void PlaywrightNodeModules(MMPlaywrightPins *pins, NSMutableSet<NSString *> *manifests, NSString *modules) {
    for (NSString *name in @[@"playwright-core", @"playwright"])
        PlaywrightManifest(pins, manifests, [modules stringByAppendingPathComponent:name]);
}

static BOOL PlaywrightRevision(NSString *s) {
    return s.length && [s rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location == NSNotFound;
}

static BOOL PlaywrightName(NSString *name) {
    // Platforms can include dotted versions such as ubuntu20.04 and mac10.15.
    return name.length && ![name hasPrefix:@"."] && ![name containsString:@".."] &&
        [name rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789-_."] invertedSet]].location == NSNotFound;
}

static NSString *PlaywrightDirectoryName(NSString *name, NSString *revision) {
    if (!PlaywrightName(name) || !PlaywrightRevision(revision)) return nil;
    return [NSString stringWithFormat:@"%@-%@", [name stringByReplacingOccurrencesOfString:@"-" withString:@"_"], revision];
}

static NSArray<NSString *> *PlaywrightReadManifest(NSString *path) {
    NSData *data = MMReadPlain(path, kToolFileMax, MMPlainWhole);
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    id browsers = [json isKindOfClass:NSDictionary.class] ? json[@"browsers"] : nil;
    if (![browsers isKindOfClass:NSArray.class] || ![browsers count]) return nil;
    NSMutableArray *names = [NSMutableArray new];
    for (id browser in browsers) {
        if (![browser isKindOfClass:NSDictionary.class]) return nil;
        NSString *name = Str(browser[@"name"]);
        NSString *base = PlaywrightDirectoryName(name, Str(browser[@"revision"]));
        if (!base) return nil;
        [names addObject:base];
        id overrides = browser[@"revisionOverrides"];
        if (overrides && ![overrides isKindOfClass:NSDictionary.class]) return nil;
        for (NSString *platform in overrides) {
            if (!PlaywrightName(platform)) return nil;
            // Keep declared platform variants too. A cache may be shared by native and Rosetta clients.
            NSString *prefix = [NSString stringWithFormat:@"%@_%@_special", name, platform];
            NSString *variant = PlaywrightDirectoryName(prefix, Str(overrides[platform]));
            if (!variant) return nil;
            [names addObject:variant];
        }
    }
    return names;
}

static MMPlaywrightPins *PlaywrightPins(NSString *cache, NSArray<NSString *> *projects) {
    MMClutterScanMemo *memo = ScanMemo();
    MMPlaywrightPins *pins = memo.playwright[cache];
    if (pins) return pins;
    pins = [MMPlaywrightPins new];
    pins.owners = [NSMutableDictionary new];
    NSMutableSet<NSString *> *manifests = [NSMutableSet new];

    // Playwright registers its package directory here, including tool installs outside indexed projects.
    NSString *links = [cache stringByAppendingPathComponent:@".links"];
    for (NSString *entry in PlaywrightEntries(pins, links)) {
        if ([entry hasPrefix:@"."]) continue;
        NSString *file = PlaywrightPath(pins, [links stringByAppendingPathComponent:entry]);
        NSString *target = file ? [ToolText(file) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
        PlaywrightManifest(pins, manifests, target);
    }
    // An installed package can use an existing cache without registering a link. Probe known package layouts.
    for (NSString *project in projects) {
        NSString *modules = [project stringByAppendingPathComponent:@"node_modules"];
        PlaywrightNodeModules(pins, manifests, modules);
        NSString *store = [modules stringByAppendingPathComponent:@".pnpm"];
        for (NSString *entry in PlaywrightEntries(pins, store))
            if ([entry hasPrefix:@"playwright-core@"] || [entry hasPrefix:@"playwright@"])
                PlaywrightNodeModules(pins, manifests, [[store stringByAppendingPathComponent:entry] stringByAppendingPathComponent:@"node_modules"]);
    }
    NSString *npx = [MMCachePathOf(@"npm") stringByAppendingPathComponent:@"_npx"];
    for (NSString *entry in PlaywrightEntries(pins, npx)) {
        if ([entry hasPrefix:@"."]) continue;
        PlaywrightNodeModules(pins, manifests, [[npx stringByAppendingPathComponent:entry] stringByAppendingPathComponent:@"node_modules"]);
    }

    for (NSString *file in [manifests.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *names = PlaywrightReadManifest(file);
        if (!names) pins.incomplete = YES;
        for (NSString *name in names) if (!pins.owners[name]) pins.owners[name] = file.stringByDeletingLastPathComponent;
    }
    if (!memo.playwright) memo.playwright = [NSMutableDictionary new];
    memo.playwright[cache] = pins;
    return pins;
}

static NSString *PlaywrightKeep(NSString *path, NSArray<NSString *> *projects, NSString **owner) {
    NSString *name = path.lastPathComponent.lowercaseString;
    NSArray<NSString *> *parts = [name componentsSeparatedByString:@"-"];
    if (parts.count != 2 || !PlaywrightDirectoryName(parts.firstObject, parts.lastObject))
        return @"its Playwright browser revision is unknown";
    MMPlaywrightPins *pins = PlaywrightPins(path.stringByDeletingLastPathComponent, projects);
    NSString *install = pins.owners[name];
    if (owner) *owner = install;
    if (install) return @"a local Playwright install pins this browser revision";
    return pins.incomplete || !pins.owners.count ? kPlaywrightUnknown : nil;
}

#pragma mark - The catalog

@interface MMChromeCloneInventory ()
@property (readwrite) NSUInteger diskCount, cachedCount;
@property (readwrite, getter=isStale) BOOL stale;
@end

@implementation MMChromeCloneInventory
- (NSDictionary *)json { return @{@"diskCount": @(self.diskCount), @"cachedCount": @(self.cachedCount), @"stale": @(self.stale)}; }
- (NSString *)line {
    if (!self.stale) return nil;
    if (self.diskCount == self.cachedCount)
        return [NSString stringWithFormat:@"Chrome clones changed. %lu on disk.", (unsigned long)self.diskCount];
    return [NSString stringWithFormat:@"%lu Chrome %@ on disk. Cached count was %lu.",
            (unsigned long)self.diskCount, self.diskCount == 1 ? @"clone" : @"clones", (unsigned long)self.cachedCount];
}
@end

static MMChromeCloneInventory *CompareChromeClones(NSSet<NSString *> *paths, NSArray<MMClutterItem *> *items) {
    if (!paths) return nil;
    NSMutableSet *cached = [NSMutableSet new];
    for (MMClutterItem *i in items) {
        if (![i.kind.kindID isEqualToString:kChromeClones]) continue;
        if (ChromeInventoryUnverified(i.why)) return nil;
        [cached addObject:i.path];
    }
    MMChromeCloneInventory *inventory = [MMChromeCloneInventory new];
    inventory.diskCount = paths.count;
    inventory.cachedCount = cached.count;
    inventory.stale = ![paths isEqualToSet:cached];
    return inventory;
}

@implementation MMClutterCatalog {
    NSArray<MMClutterKind *> *_kinds;
    NSDictionary<NSString *, MMClutterKind *> *_byID;
    NSArray<MMClutterItem *> *_items;
    NSMutableDictionary<NSString *, NSNumber *> *_scanned;
    MMChromeCloneInventory *_chromeCloneInventory;
    NSUInteger _chromeFailures;
    NSTimeInterval _chromeRetryDelay, _chromeRetryAt;
    dispatch_source_t _timer;
    BOOL _loaded;
    BOOL _trashVerified;
    NSUInteger _trashRevocation;
    NSObject *_stateWriteLock;
    NSSet<NSString *> *_allNames;
    NSDictionary<NSNumber *, NSArray<NSArray *> *> *_agedCacheParents;
}

+ (NSArray<NSString *> *)defaultRowDirectories {
    NSArray<NSString *> *test = MMClutterTestRowDirectories();
    if (test) return test;
    NSMutableArray *dirs = [NSMutableArray new];
    char buf[PATH_MAX]; uint32_t size = sizeof buf; char real[PATH_MAX];
    if (_NSGetExecutablePath(buf, &size) == 0 && realpath(buf, real)) {
        NSString *contents = [@(real).stringByDeletingLastPathComponent stringByDeletingLastPathComponent];
        [dirs addObject:[contents stringByAppendingPathComponent:@"Resources/registry/clutter"]];
    }
    [dirs addObject:[MMSupportDir() stringByAppendingPathComponent:@"registry/clutter"]];   // the user's rows win
    return dirs;
}

+ (instancetype)shared {
    static MMClutterCatalog *c; static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [[MMClutterCatalog alloc] initWithRowDirectories:[self defaultRowDirectories]]; });
    return c;
}

- (instancetype)initWithRowDirectories:(NSArray<NSString *> *)dirs {
    if ((self = [super init])) {
        NSMutableDictionary *byID = [NSMutableDictionary new];
        for (NSString *dir in dirs)
            for (NSString *f in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
                if (![f.pathExtension isEqualToString:@"json"]) continue;
                NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
                MMClutterKind *k = d ? [MMClutterKind fromJSON:[NSJSONSerialization JSONObjectWithData:d options:0 error:nil]] : nil;
                if (k && [k.kindID isEqualToString:f.stringByDeletingPathExtension]) byID[k.kindID] = k;
            }
        // Guarded caches win over broader matches. A temp family only picks up what no ordinary row names.
        _kinds = [byID.allValues sortedArrayUsingComparator:^NSComparisonResult(MMClutterKind *a, MMClutterKind *b) {
            if (a.isAgedCache != b.isAgedCache) return a.isAgedCache ? NSOrderedAscending : NSOrderedDescending;
            if (a.isFamily != b.isFamily) return a.isFamily ? NSOrderedDescending : NSOrderedAscending;
            return [a.kindID compare:b.kindID];
        }];
        _byID = [byID copy];
        // A broader row must not pick up a guarded entry as part of a parent move. Index possible parents
        // by depth so a wall check only looks for descendants when the parent's path matches a prefix.
        NSMutableDictionary<NSNumber *, NSMutableArray<NSArray *> *> *parents = [NSMutableDictionary new];
        for (MMClutterKind *k in _kinds) {
            if (!k.isAgedCache) continue;
            NSMutableDictionary *guarded = [NSMutableDictionary new];
            for (NSString *pattern in k.leafPatterns) {
                BOOL directory = [pattern hasSuffix:@"/"];
                NSString *bare = directory ? [pattern substringToIndex:pattern.length - 1] : pattern;
                guarded[bare] = @(directory);
                NSArray *parts = bare.pathComponents;
                for (NSUInteger depth = 2; depth < parts.count; depth++) {
                    NSNumber *key = @(depth);
                    if (!parents[key]) parents[key] = [NSMutableArray new];
                    NSString *prefix = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, depth)]];
                    [parents[key] addObject:@[prefix, [parts subarrayWithRange:NSMakeRange(depth, parts.count - depth)]]];
                }
            }
            k.guardedPatterns = guarded;
        }
        _agedCacheParents = parents;
        _items = @[];
        _scanned = [NSMutableDictionary new];
        _stateWriteLock = [NSObject new];
    }
    return self;
}

- (NSArray<MMClutterKind *> *)kinds { return _kinds; }
- (MMClutterKind *)kind:(NSString *)kindID { return kindID ? _byID[kindID] : nil; }

#pragma mark State file

- (NSString *)statePath { return [MMExpertDir(@"core") stringByAppendingPathComponent:@"clutter.json"]; }

/// The last scan from disk, once, so a launch shows yesterday's items without walking again.
- (void)loadIfNeeded {
    @synchronized (self) {
        if (_loaded) return;
        _loaded = YES;
        NSData *d = [NSData dataWithContentsOfFile:self.statePath];
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (![j isKindOfClass:NSDictionary.class] || ![j[@"root"] isEqual:MMClutterRoot() ?: @"-"]) return;
        BOOL checkedPlaywright = [j[@"playwrightPins"] isEqual:@YES];
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        NSMutableArray *items = [NSMutableArray new];
        for (NSDictionary *x in j[@"items"]) {
            MMClutterItem *i = [x isKindOfClass:NSDictionary.class] ? [MMClutterItem fromJSON:x kind:_byID[x[@"kind"]]] : nil;
            // Old snapshots treated all browser revisions alike. Keep them until the first scan with pin evidence.
            if (!checkedPlaywright && [i.kind.kindID isEqualToString:kPlaywrightKind] && i.state == MMClutterFree) {
                i.state = MMClutterKept;
                i.why = kPlaywrightUnknown;
            }
            if (i.state == MMClutterFree && [i.kind.kindID isEqualToString:kChromeClones] &&
                [i.kind.signature isEqualToString:@"open"] && i.kind.minAge > 0) {
                NSTimeInterval age = i.lastUsed ? now - i.lastUsed.timeIntervalSince1970 : 0;
                if (age < i.kind.minAge) {
                    i.state = MMClutterLive;
                    i.why = [NSString stringWithFormat:@"it was written %@ ago", Span(age)];
                }
            }
            if (i) [items addObject:i];
        }
        _items = items;
        for (NSString *k in j[@"scanned"]) if (_byID[k]) _scanned[k] = j[@"scanned"][k];
        if (!checkedPlaywright) [_scanned removeObjectForKey:kPlaywrightKind];
    }
}

- (void)save {
    @synchronized (_stateWriteLock) {
        NSMutableArray *items = [NSMutableArray new];
        NSDictionary *scanned;
        @synchronized (self) {
            for (MMClutterItem *i in _items) [items addObject:i.json];
            scanned = [_scanned copy];
        }
        NSDictionary *j = @{@"root": MMClutterRoot() ?: @"-", @"items": items, @"scanned": scanned, @"playwrightPins": @YES};
        [[NSJSONSerialization dataWithJSONObject:j options:0 error:nil] writeToFile:self.statePath atomically:YES];
    }
}

- (NSArray<MMClutterItem *> *)items {
    [self loadIfNeeded];
    BOOL optedIn = MMElevatedEnabled(MMElevatedTrashMeasurement), temp = MMElevatedEnabled(MMElevatedTempCleanup);
    @synchronized (self) {
        BOOL trash = optedIn && _trashVerified;
        if (trash && temp) return _items;
        NSMutableArray *visible = [NSMutableArray new];
        for (MMClutterItem *i in _items) if (ScopeOn(i.kind, trash, temp)) [visible addObject:i];
        return visible;
    }
}

- (BOOL)applyTrashVerification:(BOOL)verified invalidate:(BOOL)invalidate since:(NSUInteger)revocation {
    if (!_byID[@"trash"]) return NO;
    [self loadIfNeeded];
    BOOL invalidated = NO, changed = NO;
    @synchronized (self) {
        // A positive probe already in flight cannot supersede a failed probe that invalidated its measurement.
        if (verified && revocation != _trashRevocation) return NO;
        NSArray *keep = WithoutTrash(_items);
        BOOL hadTrash = keep.count != _items.count;
        changed = hadTrash && _trashVerified != verified;
        _trashVerified = verified;
        if (invalidate) {
            _trashRevocation++;
            invalidated = hadTrash || _scanned[@"trash"] != nil;
            if (hadTrash) _items = keep;
            [_scanned removeObjectForKey:@"trash"];
        }
    }
    if (invalidated) [self save];
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:MMClutterDidChangeNotification object:self];
    return changed;
}

/// The app checks access even when the measurement is still within its daily interval. Readers only use the
/// verification made in this process. A cold CLI cannot verify the app's grant or revoke it on the app's behalf.
- (BOOL)verifyTrashMeasurement {
    if (!_byID[@"trash"]) return NO;
    BOOL canVerify = MMCoreRunning();
#ifdef MM_TESTS
    canVerify |= MMClutterRoot().length > 0;
#endif
    BOOL optedIn = MMElevatedEnabled(MMElevatedTrashMeasurement);
    NSUInteger revocation;
    @synchronized (self) { revocation = _trashRevocation; }
    BOOL verified = optedIn && canVerify &&
        MMElevatedMayMeasureTrash(MMPermFromFullDisk([MMPermProbeNow() fullDiskAccess], NO).state);
    return [self applyTrashVerification:verified invalidate:!verified && (canVerify || !optedIn) since:revocation];
}

- (void)invalidateTrashMeasurement {
    [self applyTrashVerification:NO invalidate:YES since:0];
}

- (BOOL)hasVerifiedTrashMeasurementIn:(NSArray<MMClutterItem *> *)items {
    if (!items.count || !MMElevatedEnabled(MMElevatedTrashMeasurement)) return NO;
    @synchronized (self) {
        if (!_trashVerified) return NO;
        BOOL found = NO;
        for (MMClutterItem *published in items) {
            if (!IsTrash(published.kind)) continue;
            NSUInteger match = [_items indexOfObjectPassingTest:^BOOL(MMClutterItem *item, NSUInteger index, BOOL *stop) {
                return item == published || (IsTrash(item.kind) && [item.json isEqual:published.json]);
            }];
            if (match == NSNotFound) return NO;
            found = YES;
        }
        return found;
    }
}

- (MMChromeCloneInventory *)chromeCloneInventory {
    @synchronized (self) { return _chromeCloneInventory; }
}

- (void)publishChromeCloneInventory:(MMChromeCloneInventory *)inventory {
    @synchronized (self) {
        if (_chromeCloneInventory == inventory || [_chromeCloneInventory.json isEqual:inventory.json]) return;
        _chromeCloneInventory = inventory;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:MMClutterDidChangeNotification object:self];
}

/// Never reads the state file, since menus ask on main. The fact source's read of items loads it first.
- (NSDate *)lastScan {
    double t = 0;
    @synchronized (self) { for (NSNumber *n in _scanned.allValues) t = MAX(t, n.doubleValue); }
    return t > 0 ? [NSDate dateWithTimeIntervalSince1970:t] : nil;
}

- (void)forgetScanTimes { [self loadIfNeeded]; @synchronized (self) { [_scanned removeAllObjects]; } }

#pragma mark Matching

- (NSArray<NSString *> *)currentProjects {
    NSArray *memo = ScanMemo().projects;
    if (memo) return memo;
    NSArray *p = self.projectsProvider ? self.projectsProvider() : self.projects;
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *x in p) if (x.length) [out addObject:Real(x)];
    return out;
}

/// The deepest checkout that holds path, strictly inside it.
static NSString *ProjectOf(NSString *path, NSArray<NSString *> *projects) {
    NSString *best = nil;
    for (NSString *p in projects) if (Inside(path, p) && p.length > best.length) best = p;
    return best;
}

- (NSSet<NSString *> *)allNames {
    @synchronized (self) {
        if (!_allNames) {
            NSMutableSet *s = [NSMutableSet new];
            for (MMClutterKind *k in _kinds) [s addObjectsFromArray:k.names];
            _allNames = s;
        }
        return _allNames;
    }
}

/// A named build folder: its name is the row's, it sits inside a checkout with nothing clutter-like or .git between,
/// and one of the row's manifests sits next to it.
- (BOOL)named:(NSString *)path kind:(MMClutterKind *)k projects:(NSArray<NSString *> *)projects {
    if (!k.names.count || ![k.names containsObject:path.lastPathComponent]) return NO;
    NSString *project = ProjectOf(path, projects);
    if (!project) return NO;
    NSSet *names = [self allNames];
    NSArray *between = [[path substringFromIndex:project.length + 1] pathComponents];
    for (NSUInteger i = 0; i + 1 < between.count; i++)
        if ([between[i] isEqualToString:@".git"] || [names containsObject:between[i]]) return NO;
    if (!k.beside.count) return YES;
    NSString *dir = path.stringByDeletingLastPathComponent;
    for (NSString *b in k.beside) if ([NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:b]]) return YES;
    return NO;
}

- (BOOL)familyMember:(NSString *)path kind:(MMClutterKind *)k {
    NSString *name = path.lastPathComponent, *parent = path.stringByDeletingLastPathComponent;
    for (NSString *ex in Strings(k.family[@"exclude"])) if ([name hasPrefix:ex]) return NO;
    if (!FamilyKey(name)) return NO;
    for (NSString *p in k.leafPatterns) if (Match(p, parent)) return YES;
    return NO;
}

- (BOOL)path:(NSString *)path matches:(MMClutterKind *)k projects:(NSArray<NSString *> *)projects {
    if (k.names.count) return [self named:path kind:k projects:projects];
    if (k.isFamily) return [self familyMember:path kind:k];
    if (k.isAgedCache) return CachePathMatches(k, path, 0);
    for (NSString *p in k.leafPatterns) if (Match(p, path)) return YES;
    return NO;
}

- (MMClutterKind *)kindFor:(NSString *)path projects:(NSArray<NSString *> *)projects {
    if (!path.length) return nil;
    NSString *p = RealInPass(path);
    // Within a pass the answer for a real path is kept: discovery asks it of each name, and whyNot: again.
    MMClutterScanMemo *memo = ScanMemo();
    id kept = memo && projects == memo.projects ? memo.kinds[p] : nil;
    if (kept) return kept == NSNull.null ? nil : kept;
    MMClutterKind *found = nil;
    for (MMClutterKind *k in _kinds) if ([self path:p matches:k projects:projects]) { found = k; break; }
    if (memo && projects == memo.projects) memo.kinds[p] = found ?: (id)NSNull.null;
    return found;
}
- (MMClutterKind *)kindFor:(NSString *)path { return [self kindFor:path projects:[self currentProjects]]; }

/// The built-in row names a fixed depth below Darwin's temp root. A replacement registry row outside
/// that shape keeps the regular catalog scan and has no separate count.
- (NSSet<NSString *> *)chromeClonePathsScoped:(BOOL *)scoped {
    *scoped = NO;
    MMClutterKind *kind = [self kind:kChromeClones];
    NSString *root = MMClutterRoot();
    if (!root || kind.names.count || kind.isFamily || !kind.leafPatterns.count) return nil;
    NSString *base = [root stringByAppendingString:@"/private/var/folders"];
    NSString *prefix = [base stringByAppendingString:@"/"];
    NSMutableArray<NSArray<NSString *> *> *patterns = [NSMutableArray new];
    for (NSString *pattern in kind.leafPatterns) {
        if (![pattern hasPrefix:prefix]) return nil;
        NSArray<NSString *> *parts = [[pattern substringFromIndex:prefix.length] componentsSeparatedByString:@"/"];
        if (parts.count != 5 || ![parts[2] isEqualToString:@"X"]) return nil;
        [patterns addObject:parts];
    }
    *scoped = YES;
    struct stat st;
    if (lstat(base.fileSystemRepresentation, &st) != 0) return errno == ENOENT ? [NSSet set] : nil;
    if (!S_ISDIR(st.st_mode) || ![Real(base) isEqualToString:base]) return nil;
    NSMutableSet<NSString *> *paths = [NSMutableSet new];
    for (NSArray<NSString *> *parts in patterns) {
        int fd = open(base.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
        if (fd < 0 || !CollectChromeClonePaths(fd, &st, base, parts, 0, paths)) return nil;
    }
    NSArray *projects = [self currentProjects];
    WithScanMemoProjects(projects, ^{
        [paths filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *path, id _) {
            return [self kindFor:path projects:projects] == kind;
        }]];
    });
    return [paths copy];
}

- (MMChromeCloneInventory *)readChromeCloneInventoryAgainst:(NSArray<MMClutterItem *> *)items {
    BOOL scoped;
    return CompareChromeClones([self chromeClonePathsScoped:&scoped], items);
}

#pragma mark The walls

- (NSString *)wallFor:(NSString *)p {
    MMClutterWallPlan *plan = WallPlan();
    NSString *pl = p.lowercaseString;
    for (NSArray<NSString *> *w in plan.walled)
        if ([pl isEqualToString:w[0]] || ([pl hasPrefix:w[0]] && pl.length > w[0].length && [pl characterAtIndex:w[0].length] == '/'))
            return [NSString stringWithFormat:@"it is under %@, which MinMacs never touches", w[1]];
    NSString *parent = p.stringByDeletingLastPathComponent;
    for (NSUInteger i = 0; i < plan.homes.count; i++) {
        NSString *h = plan.homes[i];
        if ([pl isEqualToString:plan.homesLower[i]] || Inside(h, p)) return @"it is the home folder or holds it";
        if ([parent isEqualToString:h]) return @"it sits right in the home folder";
    }
    if ([plan.shared containsObject:pl]) return @"it is a folder macOS or many apps share";
    if ([plan.system containsObject:pl]) return @"it is a system folder";
    for (NSString *x in plan.own)
        if (x.length && (InsideOrSame(x, p))) return @"it holds MinMacs's own folder";
    return nil;
}

/// A never path protects itself, everything inside it, and every folder that holds it. Here: p itself, or a folder
/// inside p. NeverHits adds the folders above p.
static BOOL NeverHitsAt(NSString *never, NSString *p) {
    if (Match(never, p)) return YES;
    NSData *cd = PassFSR(never, NULL);
    const char *c = cd.bytes;
    BOOL literal = c ? strpbrk(c, "*?") == NULL : [never rangeOfString:@"*"].location == NSNotFound && [never rangeOfString:@"?"].location == NSNotFound;
    if (literal) return Inside(never, p);
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *globs = ScanMemo().globs;
    NSArray<NSString *> *hits = globs[never];
    if (!hits) { hits = Glob(never); if (globs) globs[never] = hits; }
    for (NSString *g in hits) if (Inside(g, p)) return YES;
    return NO;
}
/// Whether never matches dir or a folder above it.
static BOOL NeverAbove(NSString *never, NSString *dir) {
    for (NSString *a = dir; a.length > 1; a = a.stringByDeletingLastPathComponent) if (Match(never, a)) return YES;
    return NO;
}
static BOOL NeverHits(NSString *never, NSString *p) {
    return NeverAbove(never, p) || NeverHitsAt(never, p);
}

/// Whether any row's never path protects p. Within a pass, what protects the folders above p is asked once for each
/// folder, since every member of a family shares them, and only p itself is matched for each member.
- (BOOL)neverProtects:(NSString *)p {
    MMClutterScanMemo *memo = ScanMemo();
    if (!memo || p.length <= 1) {
        for (MMClutterKind *any in _kinds) for (NSString *n in any.neverPaths) if (NeverHits(n, p)) return YES;
        return NO;
    }
    NSString *dir = p.stringByDeletingLastPathComponent;
    NSNumber *above = memo.neverAbove[dir];
    if (!above) {
        BOOL hit = NO;
        for (MMClutterKind *any in _kinds) for (NSString *n in any.neverPaths) if (dir.length > 1 && NeverAbove(n, dir)) hit = YES;
        if (memo.neverAbove.count >= kPassCacheMax) [memo.neverAbove removeAllObjects];
        memo.neverAbove[dir] = above = @(hit);
    }
    if (above.boolValue) return YES;
    for (MMClutterKind *any in _kinds) for (NSString *n in any.neverPaths) if (NeverHitsAt(n, p)) return YES;
    return NO;
}

- (NSString *)whyNot:(NSString *)path kind:(MMClutterKind *)kind {
    return [self whyNot:path kind:kind trashCheck:NULL];
}

- (NSString *)whyNot:(NSString *)path kind:(MMClutterKind *)kind trashCheck:(MMClutterTrashCheck **)check {
    return [self whyNot:path kind:kind playwrightOwner:NULL trashCheck:check];
}

- (NSString *)whyNot:(NSString *)path kind:(MMClutterKind *)kind playwrightOwner:(NSString **)owner
          trashCheck:(MMClutterTrashCheck **)check {
    if (check) *check = nil;
    if (!path.length || ![path hasPrefix:@"/"]) return @"it is not a full path";
    if ([path.pathComponents containsObject:@".."] || [path.pathComponents containsObject:@"."]) return @"the path holds . or ..";
    NSString *raw = Clean(path);
    NSString *w = [self wallFor:raw];
    if (w) return w;
    struct stat st;
    if (lstat(raw.fileSystemRepresentation, &st) != 0) return @"it is gone";
    if (S_ISLNK(st.st_mode)) return @"it is a symlink, and MinMacs never follows one";
    if (st.st_uid != getuid()) return @"it belongs to another user";
    NSString *p = RealInPass(raw);
    if ((w = [self wallFor:p])) return w;
    if ([self neverProtects:p]) return @"its owner keeps it, and the row says never";
    NSArray *projects = [self currentProjects];
    MMClutterKind *first = [self kindFor:p projects:projects];
    MMClutterKind *k = kind ?: first;
    if (!k) return @"no clutter row lists it";
    // The row kindFor: found matches by definition, so only another row is matched again.
    if (k != first && ![self path:p matches:k projects:projects]) return [NSString stringWithFormat:@"the %@ row does not list it", k.title];
    // The row that claims it first decides, so a path two rows match is judged once.
    if (first && first != k) return [NSString stringWithFormat:@"it belongs to the %@ row", first.title];
    if (k.reportOnly) return k.ownerSetting ?: @"its row only reports it";
    if ([k.kindID isEqualToString:kChromeClones] && !S_ISDIR(st.st_mode)) return @"it is no longer a Chrome clone folder";
    if (k.isAgedCache) {
        if (![p isEqualToString:raw]) return @"its path goes through a link or alias";
        if (!CachePathMatches(k, raw, st.st_mode)) return @"it is not the file or directory its cache row lists";
    }
    for (NSArray *pair in _agedCacheParents[@(p.pathComponents.count)]) {
        if (!S_ISDIR(st.st_mode) || !GuardedPathMatches(pair[0], p, YES)) continue;
        BOOL uncertain = NO;
        NSArray *entries = PhysicalMatches(p, pair[1], &uncertain);
        if (entries.count || uncertain) return @"it may contain guarded cache downloads or build caches";
    }
    if (k.isAgedCache && check) {
        NSMutableDictionary *manifest = [NSMutableDictionary new];
        struct stat parent;
        MMTreeFacts tree = GuardedTreeFacts(raw, &st, &parent, manifest, nil);
        if (tree.tooBig) return @"it is too large to prove quiet";
        if (tree.failed) return @"part of it cannot be read";
        if (tree.unsafe) return kUnverifiedCache;
        *check = [[MMClutterTrashCheck alloc] initWithCachePath:raw root:&st parent:&parent manifest:manifest newest:tree.newest];
        (*check).payload = k.isPayloadCache;
    }
    if (MMClutterElevatedTemp(k.kindID)) {
        if (!MMElevatedEnabled(MMElevatedTempCleanup)) return @"Temp cleanup is off in Elevated Settings";
        return ElevatedTempWhyNot(raw, k, ScanMemo() ? ScanMemo().root : MMClutterRoot(), &st, check);
    }
    if (k.skipWhenTracked) {
        // dist and build are part of a project when git tracks them, research track D recommendation 6.
        int status = -1;
        NSString *out = GitLsFiles(p.stringByDeletingLastPathComponent, p.lastPathComponent, &status);
        if (status != 0) return @"git could not say whether it tracks it";
        if (out.length) return @"git tracks it, so it is part of the project";
    }
    if ([k.kindID isEqualToString:kPlaywrightKind]) {
        __block NSString *why, *install;
        WithScanMemoProjects(projects, ^{
            NSString *found = nil;
            why = PlaywrightKeep(p, projects, &found);
            install = found;
        });
        if (owner) *owner = install;
        return why;
    }
    return nil;
}

- (NSDictionary<NSString *, NSString *> *)whyNotEach:(NSArray<NSString *> *)paths kind:(MMClutterKind *)kind {
    return [self whyNotEach:paths kind:kind trashChecks:nil];
}

- (NSDictionary<NSString *, NSString *> *)whyNotEach:(NSArray<NSString *> *)paths kind:(MMClutterKind *)kind
                                        trashChecks:(NSMutableDictionary<NSString *, MMClutterTrashCheck *> *)checks {
    NSMutableDictionary *out = [NSMutableDictionary new];
    WithScanMemoProjects([self currentProjects], ^{
        for (NSString *p in paths) @autoreleasepool {
            MMClutterTrashCheck *check = nil;
            NSString *w = [self whyNot:p kind:kind trashCheck:checks ? &check : NULL];
            if (w) out[p] = w;
            else if (check) checks[p] = check;
        }
    });
    return out;
}

#pragma mark Discovery

/// The named build folders under one checkout, pruned at the first match as NN's dev module does.
- (void)walkProject:(NSString *)project kinds:(NSArray<MMClutterKind *> *)kinds projects:(NSArray<NSString *> *)projects into:(NSMutableArray *)out {
    NSSet *names = [self allNames];
    NSMutableSet *mine = [NSMutableSet new];
    for (MMClutterKind *k in kinds) [mine addObjectsFromArray:k.names];
    char *argv[] = { (char *)project.fileSystemRepresentation, NULL };
    FTS *fts = fts_open(argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV | FTS_NOSTAT, NULL);
    if (!fts) return;
    FTSENT *e;
    while ((e = fts_read(fts))) @autoreleasepool {
        if (e->fts_info != FTS_D) continue;
        if (e->fts_level == 0) continue;
        NSString *name = @(e->fts_name), *p = @(e->fts_path);
        // MinMacs's own staging folder beside a worktree, Act/MMRemoval.h, is never clutter and is never walked.
        if (e->fts_level > kProjectDepth || [name isEqualToString:@".git"] || [name hasPrefix:@".minmacs-staged-"]) { fts_set(fts, e, FTS_SKIP); continue; }
        // Another checkout inside this one is walked on its own.
        if (![p isEqualToString:project] && [projects containsObject:p]) { fts_set(fts, e, FTS_SKIP); continue; }
        if ([names containsObject:name]) {
            if ([mine containsObject:name]) [out addObject:p];
            fts_set(fts, e, FTS_SKIP);
        }
    }
    fts_close(fts);
}

/// The candidate paths of these rows, each claimed by the first row in order that matches it.
- (NSArray<MMClutterItem *> *)discover:(NSArray<MMClutterKind *> *)kinds projects:(NSArray<NSString *> *)projects
                          chromePaths:(NSSet<NSString *> *)chromePaths chromeFailed:(BOOL *)chromeFailed {
    NSMutableArray<MMClutterItem *> *out = [NSMutableArray new];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<MMClutterKind *> *named = [NSMutableArray new];
    for (MMClutterKind *k in kinds) if (k.names.count) [named addObject:k];
    if (named.count) {
        NSMutableArray *found = [NSMutableArray new];
        for (NSString *proj in projects) [self walkProject:proj kinds:named projects:projects into:found];
        for (NSString *p in [NSOrderedSet orderedSetWithArray:found]) @autoreleasepool {
            MMClutterKind *k = [self kindFor:p projects:projects];
            if (![named containsObject:k]) continue;
            MMClutterItem *i = [MMClutterItem new];
            i.kind = k; i.path = p; i.members = @[p];
            [out addObject:i];
        }
    }
    for (MMClutterKind *k in kinds) {
        if (k.names.count) continue;
        BOOL trash = IsTrash(k), scoped = MMClutterElevatedTemp(k.kindID);
        dev_t device = 0;
        NSString *scopeRoot = ScanMemo().root;
        if ((trash || scoped) && !StartupDataDevice(scopeRoot, &device)) continue;
        NSArray<NSString *> *(^rootsFor)(NSString *) = ^NSArray<NSString *> *(NSString *pat) {
            if (trash) {
                NSString *homeTrash = [MMClutterHome() stringByAppendingPathComponent:@".Trash"];
                return [pat isEqualToString:homeTrash] ? ScopedDirectories(pat, device, YES) : @[];
            }
            BOOL own = !scopeRoot.length && ![pat isEqualToString:@"/private/tmp"];
            return scoped ? ScopedDirectories(ScopedTempPattern(pat, scopeRoot), device, own) : Glob(pat);
        };
        if (k.isFamily) {
            NSInteger minMembers = MAX(2, (NSInteger)Num(k.family[@"minMembers"], 0) ?: 5);
            for (NSString *pat in k.leafPatterns)
                for (NSString *root in rootsFor(pat)) {
                    NSMutableDictionary<NSString *, NSMutableArray *> *byKey = [NSMutableDictionary new];
                    for (NSString *name in [[fm contentsOfDirectoryAtPath:root error:nil] sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
                        // Issue #52: a name with no family key is no member of any family row, so kindFor: could
                        // never answer k for it. A TMPDIR holds thousands of such names, each a stat and every
                        // row's patterns before.
                        NSString *key = FamilyKey(name);
                        if (!key) continue;
                        NSString *p = [root stringByAppendingPathComponent:name];
                        struct stat st;
                        if (lstat(p.fileSystemRepresentation, &st) != 0 || S_ISLNK(st.st_mode) || st.st_uid != getuid()) continue;
                        if (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode)) continue;
                        if ([self kindFor:p projects:projects] != k) continue;
                        if (!byKey[key]) byKey[key] = [NSMutableArray new];
                        [byKey[key] addObject:p];
                    }
                    for (NSString *key in [byKey.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                        if ((NSInteger)byKey[key].count < minMembers) continue;
                        MMClutterItem *i = [MMClutterItem new];
                        i.kind = k; i.path = [[root stringByAppendingPathComponent:key] stringByAppendingString:@"*"]; i.members = byKey[key];
                        [out addObject:i];
                    }
                }
            continue;
        }
        BOOL guarded = k.isAgedCache;
        NSMutableSet<NSString *> *seen = guarded ? [NSMutableSet new] : nil;
        NSArray *patterns = guarded ? [k.guardedPatterns.allKeys sortedArrayUsingSelector:@selector(compare:)] : k.leafPatterns;
        NSString *trashPath = trash ? [ScanMemo().chome stringByAppendingPathComponent:@".Trash"] : nil;
        BOOL chrome = [k.kindID isEqualToString:kChromeClones];
        if (chrome && chromePaths) patterns = chromePaths.allObjects;
        NSUInteger first = out.count;
        for (NSString *pat in patterns) {
            NSArray *paths;
            BOOL directory = k.guardedPatterns[pat].boolValue;
            if (chrome && chromePaths) paths = @[pat];
            else if (guarded) {
                NSArray *parts = pat.pathComponents;
                if (![parts.firstObject isEqualToString:@"/"] || [parts containsObject:@".."] || [parts containsObject:@"."] ||
                    [self wallFor:pat]) continue;
                paths = PhysicalMatches(@"/", [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)], NULL);
            } else {
                // After the grant gate, the literal home Trash can report a denial even when its stat fails.
                paths = [pat isEqualToString:trashPath] ? @[pat] : rootsFor(pat);
            }
            for (NSString *path in paths) @autoreleasepool {
                NSString *p = path;
                struct stat st;
                BOOL denied = NO;
                int status = chrome ? ChromeRefreshStat(p.fileSystemRepresentation, &st) : lstat(p.fileSystemRepresentation, &st);
                if (status != 0) {
                    if (chrome && errno != ENOENT) {
                        *chromeFailed = YES;
                        [out removeObjectsInRange:NSMakeRange(first, out.count - first)];
                        break;
                    }
                    if (!trash || (errno != EPERM && errno != EACCES)) continue;
                    denied = YES;
                } else if (S_ISLNK(st.st_mode)) continue;
                else if (trash && (!S_ISDIR(st.st_mode) || st.st_dev != device || st.st_uid != getuid() || !ScopedPathIsReal(p))) continue;
                if (chrome && (!S_ISDIR(st.st_mode) || st.st_uid != getuid())) continue;
                if (guarded) {
                    if (!(directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode))) continue;
                    // A literal component can find a differently cased entry. Keep its on-disk spelling once.
                    char real[PATH_MAX];
                    if (!realpath(path.fileSystemRepresentation, real)) continue;
                    p = @(real);
                    if ([p caseInsensitiveCompare:path] != NSOrderedSame || [seen containsObject:p]) continue;
                }
                if ([self kindFor:p projects:projects] != k) continue;
                [seen addObject:p];
                MMClutterItem *i = [MMClutterItem new];
                i.kind = k; i.path = p; i.members = @[p];
                if (denied) i.size = (MMSize){.errors = 1, .permissionDenied = YES};
                if (chrome) i.chromeCloneIdentity = ChromeCloneIdentity(&st);
                [out addObject:i];
            }
            if (chrome && *chromeFailed) break;
        }
    }
    return out;
}

#pragma mark Inspecting

static BOOL IsUUID(NSString *s) {
    return s.length == 36 && [[NSUUID alloc] initWithUUIDString:s] != nil;
}

/// NN SessionRule: a session lives while a process carries its id, its transcript was written lately,
/// or Know's session index has it with a running pid.
- (NSString *)sessionAlive:(NSString *)uuid window:(NSTimeInterval)window sample:(MMSample *)sample {
    MMSession *s = [MMSessions.shared withID:uuid];
    if (s.pid > 0 && kill(s.pid, 0) == 0) return [NSString stringWithFormat:@"its session runs as pid %d", s.pid];
    // NN leaks.go:122-129: a process started with --session-id <uuid>, or --resume <uuid>. A path that merely holds
    // the id, such as an argument to `minmacs clean`, is not the session.
    for (NSNumber *pid in sample.procs) {
        MMProc *p = sample.procs[pid];
        if (p.uid != getuid() || p.pid == getpid()) continue;
        NSArray<NSString *> *args = [sample argsOf:p.pid];
        for (NSUInteger k = 0; k < args.count; k++) {
            NSString *a = args[k], *next = k + 1 < args.count ? args[k + 1] : nil;
            BOOL flag = [a isEqualToString:@"--session-id"] || [a isEqualToString:@"--resume"] || [a isEqualToString:@"-r"];
            if ((flag && [next isEqualToString:uuid]) || [a isEqualToString:[@"--session-id=" stringByAppendingString:uuid]] ||
                [a isEqualToString:[@"--resume=" stringByAppendingString:uuid]])
                return [NSString stringWithFormat:@"pid %d runs its session", p.pid];
        }
    }
    NSString *claude = MMClutterExpand(@"${claude}");
    if (claude) for (NSString *t in Glob([claude stringByAppendingFormat:@"/projects/*/%@.jsonl", uuid])) {
        struct stat st;
        if (stat(t.fileSystemRepresentation, &st) == 0 && NSDate.date.timeIntervalSince1970 - st.st_mtimespec.tv_sec < window)
            return @"its transcript was written in the last 30 minutes";
    }
    return nil;
}

/// Back-links the tool keeps, P29. Each is one file read.
- (void)linkOwner:(MMClutterItem *)i projects:(NSArray<NSString *> *)projects {
    NSString *how = i.kind.owner, *p = i.path;
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([how isEqualToString:@"project"]) i.ownerPath = ProjectOf(p, projects);
    else if ([how isEqualToString:@"derived-data"]) {
        NSDictionary *plist = ToolPlist([p stringByAppendingPathComponent:@"info.plist"]);
        NSString *ws = Str(plist[@"WorkspacePath"]);
        if (ws) { i.ownerPath = ws.stringByDeletingLastPathComponent; i.ownerGone = ![fm fileExistsAtPath:ws]; }
    } else if ([how isEqualToString:@"simulator-device"]) {
        NSDate *last = nil;
        for (NSString *d in [fm contentsOfDirectoryAtPath:p error:nil]) {
            NSDictionary *plist = ToolPlist([[p stringByAppendingPathComponent:d] stringByAppendingPathComponent:@"device.plist"]);
            NSDate *b = [plist[@"lastBootedAt"] isKindOfClass:NSDate.class] ? plist[@"lastBootedAt"] : nil;
            if (b && (!last || [b compare:last] == NSOrderedDescending)) last = b;
        }
        if (last) i.lastUsed = last;
    } else if ([how isEqualToString:@"session"]) {
        NSString *uuid = nil;
        for (NSString *c in p.pathComponents) if (IsUUID(c)) uuid = c;
        i.sessionID = uuid;
        NSString *cwd = uuid ? [MMSessions.shared withID:uuid].cwd : nil;
        if (cwd.length) { i.ownerPath = cwd; i.ownerGone = ![fm fileExistsAtPath:cwd]; }
    }
}

/// Why the tool cannot be shown to rebuild this item now, or nil. Only for a rebuilt row of folders inside projects:
/// git must say it tracks nothing in each folder, and one of the row's rebuiltFrom files must sit beside it.
- (NSString *)unprovenFor:(MMClutterItem *)i {
    MMClutterKind *k = i.kind;
    if (!k.rebuilt || !k.names.count) return nil;
    if (!k.rebuiltFrom.count) return @"its row names no file that its tool rebuilds it from";
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *m in i.members) {
        NSString *dir = m.stringByDeletingLastPathComponent;
        BOOL found = NO;
        for (NSString *f in k.rebuiltFrom) {
            BOOL isDir = NO;
            if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:f] isDirectory:&isDir] && !isDir) { found = YES; break; }
        }
        if (!found) return [NSString stringWithFormat:@"no %@ sits beside it, so its tool cannot rebuild the same thing", [k.rebuiltFrom componentsJoinedByString:@" or "]];
        int status = -1;
        NSString *out = GitLsFiles(dir, m.lastPathComponent, &status);
        if (status != 0) return @"git could not say whether it tracks it";
        if (out.length) return @"git tracks files in it, so it is part of the project";
    }
    return nil;
}

/// The state of one item on what the disk and the kernel say now. A scan shares one process census.
- (void)judge:(MMClutterItem *)i usage:(MMClutterUsage *)usage sample:(MMSample *)sample
  captureTrash:(BOOL)capture {
    MMClutterKind *k = i.kind;
    i.state = MMClutterFree; i.why = nil;
    i.unproven = [self unprovenFor:i];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    // Data and report rows are never acted on, whatever the walls say.
    if (k.reportOnly) { i.state = MMClutterKept; i.why = k.ownerSetting ?: k.advice ?: @"its row only reports it"; return; }
    if ([k.reportOnlyWhen isEqualToString:@"root-owned"]) {
        struct stat st;
        if (lstat(i.path.fileSystemRepresentation, &st) == 0 && st.st_uid != getuid()) { i.state = MMClutterKept; i.why = @"root owns it, so MinMacs only reports it"; return; }
    }
    if ([k.kindID isEqualToString:kChromeClones] && !i.chromeCloneIdentity.length) {
        i.state = MMClutterKept; i.why = kChromeClonesUnverified; return;
    }
    if (k.isFamily) { [self judgeFamily:i open:usage.held now:now captureTrash:capture]; return; }
    NSMutableDictionary<NSString *, MMClutterTrashCheck *> *checks = capture ? [NSMutableDictionary new] : nil;
    for (NSString *m in i.members) {
        NSString *install = nil;
        MMClutterTrashCheck *check = nil;
        NSString *w = [self whyNot:m kind:k playwrightOwner:&install trashCheck:capture ? &check : NULL];
        if (install) i.ownerPath = install;
        if (w) { i.state = MMClutterKept; i.why = w; return; }
        if (check) checks[m] = check;
    }
    NSString *sig = k.signature;
    MMTreeFacts tf = {0};
    BOOL leak = k.klass == MMClutterLeak;
    if (leak) {
        double newest = 0;
        for (NSString *m in i.members) {
            MMClutterTrashCheck *check = checks[m];
            MMTreeFacts t;
            if (check) t = (MMTreeFacts){.newest = check.newest};
            else if (k.isAgedCache) t = GuardedTreeFacts(m, NULL, NULL, nil, nil);
            else t = TreeFacts(m);
            if (t.failed || t.tooBig) { i.state = MMClutterLive; i.why = t.tooBig ? @"it is too large to prove quiet" : @"part of it cannot be read"; return; }
            if (t.unsafe) { i.state = MMClutterKept; i.why = kUnverifiedCache; return; }
            if (t.special) { i.state = MMClutterLive; i.why = @"it holds a socket or a pipe, so it is not plain scratch"; return; }
            newest = MAX(newest, t.newest);
        }
        tf.newest = newest;
        i.lastUsed = newest > 0 ? [NSDate dateWithTimeIntervalSince1970:newest] : nil;
    } else if (!i.lastUsed) {
        double newest = 0;
        for (NSString *m in i.members) newest = MAX(newest, ShallowNewest(m));
        if (newest > 0) i.lastUsed = [NSDate dateWithTimeIntervalSince1970:newest];
    }
    NSTimeInterval age = tf.newest > 0 ? now - tf.newest : 0;
    if ([sig isEqualToString:@"agent-scratch"]) {
        if (!sample) { i.state = MMClutterKept; i.why = @"its session activity could not be checked"; return; }
        NSDictionary *s = k.session;
        NSString *scratch = Str(s[@"scratchDir"]);
        NSString *last = i.path.lastPathComponent, *parent = i.path.stringByDeletingLastPathComponent;
        BOOL entry = scratch && [parent.lastPathComponent isEqualToString:scratch] && IsUUID(parent.stringByDeletingLastPathComponent.lastPathComponent);
        NSString *uuid = entry ? parent.stringByDeletingLastPathComponent.lastPathComponent : IsUUID(last) ? last : nil;
        if (uuid) {
            NSString *alive = [self sessionAlive:uuid window:MAX(60, Num(s[@"transcriptWindow"], 0)) sample:sample];
            if (entry) {
                if (!alive) { i.state = MMClutterLive; i.why = kWholeSession; return; }
                NSTimeInterval idle = MAX(3600, Num(s[@"entryIdle"], 0));
                if (age < idle) { i.state = MMClutterLive; i.why = [NSString stringWithFormat:@"its session is alive and it was written %@ ago", Span(age)]; return; }
            } else {
                if (alive) { i.state = MMClutterLive; i.why = alive; return; }
                NSTimeInterval dead = MAX(600, Num(s[@"deadAfter"], 0));
                if (age < dead) { i.state = MMClutterLive; i.why = [NSString stringWithFormat:@"it was written %@ ago", Span(age)]; return; }
            }
        } else if (age < k.minAge) { i.state = MMClutterLive; i.why = [NSString stringWithFormat:@"it was written %@ ago", Span(age)]; return; }
    } else if ([sig isEqualToString:@"aged"] || k.isAgedCache || ([sig isEqualToString:@"open"] && k.minAge > 0)) {
        if (k.isAgedCache && tf.newest <= 0) { i.state = MMClutterKept; i.why = @"its age cannot be verified"; return; }
        if (age < k.minAge) {
            NSString *verb = k.isAgedCache ? @"used" : @"written";
            i.state = MMClutterLive; i.why = [NSString stringWithFormat:@"it was %@ %@ ago", verb, Span(age)]; return;
        }
    }
    // Nothing held open: a process's cwd, executable or open file under it keeps it, in every class.
    MMClutterUsage *use = usage ?: OpenUnder(i.members, k.keepWhileRunning.count != 0);
    if (k.keepWhileRunning.count) {
        for (NSString *name in use.running) for (NSString *pattern in k.keepWhileRunning) {
            if (!Match(pattern, name)) continue;
            i.state = MMClutterLive; i.why = [NSString stringWithFormat:@"%@ is running and may use this cache", name]; return;
        }
    }
    // diskimages-helper holds an attached image open as this user, so the census would find it. Say what it is.
    if (k.isPayloadCache && use.held.count) for (NSString *m in i.members) {
        if ([use.held containsObject:m] && use.attachedImages && ImageAtPath(use.attachedImages, m)) {
            i.state = MMClutterLive; i.why = kPayloadAttached; return;
        }
    }
    for (NSString *m in i.members) if ([use.held containsObject:m]) { i.state = MMClutterLive; i.why = @"a running process has a file open in it"; return; }
    if (k.isAgedCache) {
        if (!use.complete) {
            i.state = MMClutterKept; i.why = @"running processes' open files could not be checked"; return;
        }
        // Issue #319. An installer or VM image moves only when nothing is shown to use it: no attached disk image, and
        // no open file, cwd or mapping of any process or user. A check that fails keeps it, and says why.
        if (k.isPayloadCache) for (NSString *m in i.members) {
            BOOL inUse = NO;
            NSString *w = PayloadUseWhy(m, checks[m].manifest, use.attachedImages, use.otherAccounts, &inUse);
            if (w) { i.state = inUse ? MMClutterLive : MMClutterKept; i.why = w; return; }
        }
    }
    i.trashChecks = checks;
    if (leak) i.why = [NSString stringWithFormat:@"nothing has used it for %@", Span(age)];
    if ([k.kindID isEqualToString:kPlaywrightKind]) i.why = @"no local Playwright install declares this browser revision";
}

/// The quiet period of a family's empty folder: the row's family.emptyMinAge, 1 hour when it names none, and never
/// longer than the row's minAge. An empty folder holds nothing to lose, and a tool that wants it again makes a new
/// one under a new name, as clang does for every compile with two -arch flags.
static NSTimeInterval EmptyQuiet(MMClutterKind *k) {
    NSNumber *n = [k.family[@"emptyMinAge"] isKindOfClass:NSNumber.class] ? k.family[@"emptyMinAge"] : nil;
    NSTimeInterval q = n ? MAX(600, n.doubleValue) : 3600;
    return k.minAge > 0 ? MIN(q, k.minAge) : q;
}

/// "412 old and empty, 3 written in the last hour, 1 in use": the counts that are not 0, in that order.
static NSString *Split(NSArray<NSArray *> *parts) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSArray *p in parts) if ([p[0] integerValue] > 0) [out addObject:[NSString stringWithFormat:@"%@ %@", p[0], p[1]]];
    return [out componentsJoinedByString:@", "];
}

/// A temp-folder family, member by member. The family is still found by its name, at least minMembers siblings, but
/// a family something keeps making is never quiet as a whole: the owner's TMPDIR held 413 MMUndo-* folders, nearly all
/// empty and days old, kept as "written 3 minutes ago" by the newest. So each member is its own question:
///   it passes the walls, as every path acted on must ............ else kept, and never touched
///   its tree reads, and holds no socket, pipe or device ........ else it stays
///   it is older than its quiet period: EmptyQuiet for an empty folder, the row's minAge, 12 hours, for the rest
///   no process has it as cwd, executable or open file ......... else it is in use
/// What passes all four is a leftover, in i.leftovers, and only those go. The item is free when there is one, and its
/// why says the split. lastUsed is the newest change of any member, as before.
- (void)judgeFamily:(MMClutterItem *)i open:(NSSet<NSString *> *)open now:(NSTimeInterval)now captureTrash:(BOOL)capture {
    MMClutterKind *k = i.kind;
    NSInteger minMembers = MAX(2, (NSInteger)Num(k.family[@"minMembers"], 0) ?: 5);
    NSTimeInterval emptyQuiet = EmptyQuiet(k);
    BOOL scoped = MMClutterElevatedTemp(k.kindID);
    NSMutableDictionary<NSString *, MMClutterTrashCheck *> *checks = scoped ? [NSMutableDictionary new] : nil;
    NSDictionary *walls = scoped ? [self whyNotEach:i.members kind:k trashChecks:checks] : nil;
    NSSet *held = open ?: MMOpenUnder(i.members);
    NSMutableArray<NSString *> *left = [NSMutableArray new];
    NSInteger empty = 0, old = 0, recentEmpty = 0, recentFull = 0, inUse = 0, walled = 0, unread = 0, special = 0;
    NSString *firstWall = nil;
    double newest = 0, youngest = 0;
    for (NSString *m in i.members) @autoreleasepool {
        NSString *w = scoped ? walls[m] : [self whyNot:m kind:k];
        if (w) { walled++; firstWall = firstWall ?: w; continue; }
        MMClutterTrashCheck *check = checks[m];
        MMTreeFacts t = check ? (MMTreeFacts){.newest = check.newest, .entries = 1} : TreeFacts(m);
        if (t.failed || t.tooBig) { unread++; continue; }
        if (t.special) { special++; continue; }
        newest = MAX(newest, t.newest);
        struct stat st;
        BOOL isEmpty = check || (t.entries == 1 && lstat(m.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode));
        NSTimeInterval age = t.newest > 0 ? now - t.newest : 0;
        if (age < (isEmpty ? emptyQuiet : k.minAge)) { if (isEmpty) recentEmpty++; else recentFull++; youngest = MAX(youngest, t.newest); continue; }
        if ([held containsObject:m]) { inUse++; continue; }
        [left addObject:m];
        if (isEmpty) empty++; else old++;
    }
    i.lastUsed = newest > 0 ? [NSDate dateWithTimeIntervalSince1970:newest] : nil;
    i.leftovers = left;
    if ((NSInteger)i.members.count < minMembers) { i.leftovers = @[]; i.state = MMClutterLive; i.why = @"it is no longer a family"; return; }
    NSInteger recent = recentEmpty + recentFull;
    NSString *split = Split(@[@[@(empty), @"old and empty"], @[@(old), [NSString stringWithFormat:@"quiet for over %@", Span(k.minAge)]],
                              @[@(recentEmpty), [NSString stringWithFormat:@"empty and written in the last %@", Span(emptyQuiet)]],
                              @[@(recentFull), [NSString stringWithFormat:@"written in the last %@", Span(k.minAge)]], @[@(inUse), @"in use"], @[@(walled), @"MinMacs never touches"],
                              @[@(unread), @"that cannot be read"], @[@(special), @"holding a socket or a pipe"]]);
    if (left.count) {
        if (capture) {
            NSMutableDictionary *approved = [NSMutableDictionary new];
            for (NSString *m in left) if (checks[m]) approved[m] = checks[m];
            i.trashChecks = approved;
        }
        i.state = MMClutterFree; i.why = split; return;
    }
    // Nothing may go. One reason alone reads as before.
    if (walled == (NSInteger)i.members.count) { i.state = MMClutterKept; i.why = firstWall; return; }
    i.state = MMClutterLive;
    if (recent == (NSInteger)i.members.count) i.why = [NSString stringWithFormat:@"it was written %@ ago", Span(now - youngest)];
    else if (inUse == (NSInteger)i.members.count) i.why = @"a running process has a file open in it";
    else i.why = split;
}

/// Sizes through the worker in the app, in process elsewhere. Rows that must not be walked get no size.
- (void)size:(NSArray<MMClutterItem *> *)items {
    NSMutableArray *roots = [NSMutableArray new];
    // A family counts what goes: its leftovers. Its other members stay, so deleting frees nothing of theirs.
    for (MMClutterItem *i in items)
        if (i.kind.walk && !i.size.permissionDenied &&
            (!MMClutterElevatedTemp(i.kind.kindID) || (i.state == MMClutterFree && !i.kind.isFamily)))
            [roots addObjectsFromArray:i.actOn];
    NSMutableDictionary<NSString *, NSDictionary *> *sizes = [NSMutableDictionary new];
    if (self.sizeWithWorker && roots.count) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSDictionary *got = nil;
        [MMSharedWorker() sizeTrees:roots reply:^(NSDictionary *s, NSError *e) { got = s; dispatch_semaphore_signal(done); }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_SEC)) == 0 && got) [sizes addEntriesFromDictionary:got];
    }
    for (NSString *r in roots) @autoreleasepool {
        if (sizes[r]) continue;
        MMSize s = [MMSizer quick:r];
        sizes[r] = @{@"allocated": @(s.allocated), @"freedIfDeleted": @(s.freedIfDeleted), @"files": @(s.files),
                     @"errors": @(s.errors), @"permissionDenied": @(s.permissionDenied)};
    }
    for (MMClutterItem *i in items) {
        // A failed discovery stat gave no identity to walk, but its denial is already known.
        MMSize total = i.size.permissionDenied ? i.size : (MMSize){0};
        BOOL trash = [i.kind.kindID isEqualToString:@"trash"];
        // An elevated family's eligible directories were already read and proved empty. The Sizer counts regular files.
        BOOL emptyFamily = i.kind.isFamily && MMClutterElevatedTemp(i.kind.kindID);
        if (i.kind.walk && !emptyFamily && !total.permissionDenied) for (NSString *m in i.actOn) {
            NSDictionary *s = sizes[m];
            total.allocated += [s[@"allocated"] unsignedLongLongValue];
            total.freedIfDeleted += [s[@"freedIfDeleted"] unsignedLongLongValue];
            total.files += [s[@"files"] integerValue];
            total.errors += [s[@"errors"] integerValue];
            // The Sizer flags denial at the root. Unreadable descendants leave the bytes already measured intact.
            if (trash && [s[@"permissionDenied"] boolValue]) total.permissionDenied = YES;
        }
        if (total.permissionDenied) {
            total.allocated = total.freedIfDeleted = 0;
            i.why = @"Full Disk Access is needed to measure the Trash.";
        }
        i.size = total; i.whole = total;
    }
}

/// The items, each counting its bytes once. An item whose folder holds another item's folder counts only the rest,
/// so a sum over the items counts no byte twice. Issue #87: the row for a cache's update downloads sits inside the
/// row for that whole cache folder. The nearest item above takes the inner one off, and whole keeps what the walk
/// measured. An item whose size changes is copied, since readers on other queues hold the old one.
- (NSArray<MMClutterItem *> *)countedOnce:(NSArray<MMClutterItem *> *)items {
    NSUInteger n = items.count;
    NSMutableDictionary<NSString *, NSNumber *> *holder = [NSMutableDictionary new];
    for (NSUInteger x = 0; x < n; x++) if (items[x].kind.walk) for (NSString *m in items[x].members) holder[m] = @(x);
    uint64_t *allocated = calloc(n + 1, sizeof(uint64_t)), *freed = calloc(n + 1, sizeof(uint64_t));
    NSInteger *files = calloc(n + 1, sizeof(NSInteger));
    for (NSUInteger x = 0; x < n; x++) {
        MMClutterItem *i = items[x];
        if (!i.kind.walk) continue;
        // A family's members are siblings, so the first one finds the item above them all.
        for (NSString *p = i.members.firstObject.stringByDeletingLastPathComponent; p.length > 1; p = p.stringByDeletingLastPathComponent) {
            NSNumber *above = holder[p];
            if (!above || above.unsignedIntegerValue == x) continue;
            NSUInteger a = above.unsignedIntegerValue;
            allocated[a] += i.whole.allocated; freed[a] += i.whole.freedIfDeleted; files[a] += i.whole.files;
            break;
        }
    }
    NSMutableArray<MMClutterItem *> *out = [NSMutableArray arrayWithCapacity:n];
    for (NSUInteger x = 0; x < n; x++) {
        MMClutterItem *i = items[x];
        MMSize w = i.whole, s = w;
        s.allocated = w.allocated > allocated[x] ? w.allocated - allocated[x] : 0;
        s.freedIfDeleted = w.freedIfDeleted > freed[x] ? w.freedIfDeleted - freed[x] : 0;
        s.files = MAX(0, w.files - files[x]);
        if (s.allocated == i.size.allocated && s.freedIfDeleted == i.size.freedIfDeleted && s.files == i.size.files) { [out addObject:i]; continue; }
        MMClutterItem *c = [MMClutterItem fromJSON:i.json kind:i.kind];
        c.whole = w; c.size = s;
        [out addObject:c];
    }
    free(allocated); free(freed); free(files);
    return out;
}

- (MMSample *)sampleForLiveness {
    MMSenses *s = MMSenses.shared;
    return s.latest ?: [s sampleNow];
}

- (MMClutterItem *)inspect:(MMClutterItem *)old {
    if (!old.kind) return nil;
    NSArray *projects = [self currentProjects];
    __block MMClutterItem *got = nil;
    // One memo for this read, made now: the walls' folders and the checkouts are read once for all of a family's
    // members, not once for each. Nothing is kept from the scan.
    WithScanMemoProjects(projects, ^{ got = [self inspectNow:old projects:projects]; });
    return got;
}

- (MMClutterItem *)inspectNow:(MMClutterItem *)old projects:(NSArray<NSString *> *)projects {
    MMClutterItem *i = [MMClutterItem new];
    i.kind = old.kind; i.path = old.path;
    BOOL scoped = MMClutterElevatedTemp(i.kind.kindID);
    if (scoped && !MMElevatedEnabled(MMElevatedTempCleanup)) {
        i.state = MMClutterKept; i.why = @"Temp cleanup is off in Elevated Settings";
        return i;
    }
    BOOL chrome = [i.kind.kindID isEqualToString:kChromeClones];
    if (chrome && (!old.chromeCloneIdentity.length || ChromeInventoryUnverified(old.why))) {
        i.state = MMClutterKept;
        i.why = ChromeInventoryUnverified(old.why) ? old.why : kChromeClonesUnverified;
        return i;
    }
    MMClutterTrashCheck *chromeCheck = nil;
    NSString *scopeRoot = ScanMemo().root;
    if (scoped && !ScopedTempMatches(i.kind.isFamily ? i.path.stringByDeletingLastPathComponent : i.path, i.kind, scopeRoot)) return nil;
    if (old.kind.isFamily) {
        // A family is found again from its root, so members that came or went since the scan count.
        NSString *root = old.path.stringByDeletingLastPathComponent, *key = [old.path.lastPathComponent stringByReplacingOccurrencesOfString:@"*" withString:@""];
        dev_t device;
        if (scoped && (!StartupDataDevice(scopeRoot, &device) || !PlainScopedDirectory(root, device, NO))) return nil;
        NSMutableArray *members = [NSMutableArray new];
        for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil] sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
            if (![FamilyKey(name) isEqualToString:key]) continue;
            NSString *p = [root stringByAppendingPathComponent:name];
            if ([FamilyKey(name) isEqualToString:key] && [self kindFor:p projects:projects] == old.kind) [members addObject:p];
        }
        i.members = members;
    } else {
        struct stat st;
        if (lstat(old.path.fileSystemRepresentation, &st) != 0) return nil;
        if (chrome) {
            if (!S_ISDIR(st.st_mode) || st.st_uid != getuid() || ![old.chromeCloneIdentity isEqualToString:ChromeCloneIdentity(&st)]) {
                i.state = MMClutterKept; i.why = @"it is no longer the same Chrome clone folder";
                return i;
            }
            i.chromeCloneIdentity = old.chromeCloneIdentity;
            chromeCheck = [[MMClutterTrashCheck alloc] initWithChromeClone:old.path root:&st];
        }
        i.members = @[old.path];
    }
    if (!i.members.count) return nil;
    [self linkOwner:i projects:projects];
    [self judge:i usage:nil sample:[self sampleForLiveness] captureTrash:scoped || i.kind.isAgedCache];
    if (chromeCheck && i.state == MMClutterFree) i.trashChecks = @{old.path: chromeCheck};
    [self size:@[i]];
    i.trend = old.trend;
    return i;
}

#pragma mark Scanning

/// One failed probe or refresh. Keep the last items and scan time, and defer the next scheduled attempt.
- (BOOL)recordChromeScanFailure {
    [self loadIfNeeded];
    BOOL changed = NO, notify = NO;
    @synchronized (self) {
        if (_chromeFailures < kChromeFailuresBeforeNotice) notify = ++_chromeFailures == kChromeFailuresBeforeNotice;
        _chromeRetryDelay = _chromeRetryDelay ? MIN(_chromeRetryDelay * 2, kChromeRetryMax) : kTimerEvery;
        _chromeRetryAt = ChromeUptime() + _chromeRetryDelay;
        NSMutableArray *keep = [_items mutableCopy];
        for (NSUInteger n = 0; n < _items.count; n++) {
            MMClutterItem *i = _items[n];
            if (![i.kind.kindID isEqualToString:kChromeClones] || [i.why isEqualToString:kChromeClonesUnreadable]) continue;
            NSString *why = _chromeFailures == kChromeFailuresBeforeNotice ? kChromeClonesUnreadable : kChromeClonesUnverified;
            if ([i.why isEqualToString:why]) continue;
            MMClutterItem *copy = [MMClutterItem fromJSON:i.json kind:i.kind];
            copy.state = MMClutterKept;
            copy.why = why;
            keep[n] = copy;
            changed = YES;
        }
        if (changed) _items = keep;
    }
    if (changed) {
        [self save];
        [NSNotificationCenter.defaultCenter postNotificationName:MMClutterDidChangeNotification object:self];
    }
    if (notify) MMNotice(@"noonoo", @"Chrome Clones Kept", [kChromeClonesUnreadable stringByAppendingString:@"."]);
    return changed;
}

- (void)clearChromeScanFailure {
    @synchronized (self) {
        _chromeFailures = 0;
        _chromeRetryDelay = _chromeRetryAt = 0;
    }
}

- (BOOL)scanKinds:(NSArray<MMClutterKind *> *)kinds chromePaths:(NSSet<NSString *> *)chromePaths {
    __block BOOL chromeFailed = NO;
    [self loadIfNeeded];
    if (!kinds.count || !MMClutterRoot()) return YES;
    NSArray *projects = [self currentProjects];
    BOOL temp = MMElevatedEnabled(MMElevatedTempCleanup), trash;
    NSUInteger revocation;
    @synchronized (self) { trash = _trashVerified; revocation = _trashRevocation; }
    NSMutableArray *eligible = [NSMutableArray new];
    NSMutableSet *scannedIDs = [NSMutableSet new];
    for (MMClutterKind *k in kinds) {
        if (ScopeOn(k, trash, temp)) [eligible addObject:k];
        if (!IsTrash(k) || trash) [scannedIDs addObject:k.kindID];
    }
    __block NSArray<MMClutterItem *> *found = nil;
    // One memo of the walls and the checkouts for the whole pass: discovery and judging. inspect:, right before an
    // action, makes its own.
    WithScanMemoProjects(projects, ^{
        found = [self discover:eligible projects:projects chromePaths:chromePaths chromeFailed:&chromeFailed];
        if (!found.count) return;
        MMSample *sample = [self sampleForLiveness];
        NSMutableArray *candidates = [NSMutableArray new];
        BOOL names = NO;
        for (MMClutterItem *i in found) @autoreleasepool {
            [self linkOwner:i projects:projects];
            [candidates addObjectsFromArray:i.members];
            if (i.kind.keepWhileRunning.count) names = YES;
        }
        MMClutterUsage *usage = OpenUnder(candidates, names);
        for (MMClutterItem *i in found) @autoreleasepool { [self judge:i usage:usage sample:sample captureTrash:NO]; }
    });
    if (chromeFailed) {
        [scannedIDs removeObject:kChromeClones];
        [self recordChromeScanFailure];
    }
    found = [found filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MMClutterItem *i, id _) { return i.why != kWholeSession; }]];
    NSDate *now = NSDate.date;
    NSMutableArray<MMClutterItem *> *databases = [NSMutableArray new];
    for (MMClutterItem *i in found) {
        if (![i.kind.kindID isEqualToString:@"postgres-data"] || !i.kind.reportOnly || !i.kind.walk) continue;
        NSArray<MMClutterItem *> *stale = StalePostgresDatabases(i, now, projects);
        NSUInteger gone = 0;
        for (MMClutterItem *d in stale) if ([d.why isEqualToString:kPostgresWorktreeGone]) gone++;
        // Issue #90: the data folder's own row counts the test databases whose worktree is gone.
        if (gone) i.why = [NSString stringWithFormat:@"%@. %lu test %@ named after a worktree that is gone %@ listed on %@ own",
                           i.why, (unsigned long)gone, gone == 1 ? @"database" : @"databases", gone == 1 ? @"is" : @"are",
                           gone == 1 ? @"its" : @"their"];
        [databases addObjectsFromArray:stale];
    }
    found = [found arrayByAddingObjectsFromArray:databases];
    [self size:found];
    NSMutableSet<NSString *> *guardedPaths = [NSMutableSet new];
    for (MMClutterItem *i in found) if (i.kind.isAgedCache) [guardedPaths addObject:i.path];
    if ([scannedIDs containsObject:@"trash"]) {
        [self verifyTrashMeasurement];
        @synchronized (self) { trash = _trashVerified && revocation == _trashRevocation; }
        if (!trash) {
            [scannedIDs removeObject:@"trash"];
            found = WithoutTrash(found);
        }
    }
    // Trends: one point a day per row, its total on disk, and the fit over the last 30 days.
    NSMutableDictionary<NSString *, NSNumber *> *totals = [NSMutableDictionary new];
    for (MMClutterItem *i in found)
        if (!i.databaseName) totals[i.kind.kindID] = @(totals[i.kind.kindID].doubleValue + (double)i.size.allocated);
    NSMutableDictionary<NSString *, NSValue *> *trends = [NSMutableDictionary new];
    // A denied walk leaves no trend point for its row, even when other paths in the row could be measured.
    for (MMClutterItem *i in found) if (i.size.permissionDenied) [totals removeObjectForKey:i.kind.kindID];
    for (NSString *kid in totals) {
        if (!_byID[kid].walk) continue;
        [MMLog.shared addPoint:MMClutterSeries(kid) value:totals[kid].doubleValue at:now bucket:86400];
        MMClutterTrend t = MMClutterTrendOf([MMLog.shared points:MMClutterSeries(kid) since:[now dateByAddingTimeInterval:-kTrendDays * 86400]], now);
        trends[kid] = [NSValue valueWithBytes:&t objCType:@encode(MMClutterTrend)];
    }
    // The whole volume too, one point a day, so the growth no row names can be told from the growth they explain.
    uint64_t used = MMClutterVolumeUsed();
    if (used) [MMLog.shared addPoint:MMClutterSeries(MMClutterVolumeKind) value:(double)used at:now bucket:86400];
    for (MMClutterItem *i in found) {
        if (i.databaseName) continue;
        NSValue *v = trends[i.kind.kindID];
        if (!v) continue;
        MMClutterTrend t; [v getValue:&t size:sizeof t];
        i.trend = t;
    }
    BOOL changed = NO;
    @synchronized (self) {
        if ([scannedIDs containsObject:@"trash"] && (!_trashVerified || revocation != _trashRevocation)) {
            [scannedIDs removeObject:@"trash"];
            found = WithoutTrash(found);
        }
        NSMutableArray *keep = [NSMutableArray new];
        for (MMClutterItem *i in _items)
            if (![scannedIDs containsObject:i.kind.kindID] && ![guardedPaths containsObject:i.path]) [keep addObject:i];
        NSArray *before = [[_items valueForKey:@"json"] copy];
        [keep addObjectsFromArray:found];
        keep = [[self countedOnce:keep] mutableCopy];
        [keep sortUsingComparator:^NSComparisonResult(MMClutterItem *a, MMClutterItem *b) {
            if (a.size.allocated != b.size.allocated) return a.size.allocated > b.size.allocated ? NSOrderedAscending : NSOrderedDescending;
            return [a.key compare:b.key];
        }];
        _items = keep;
        changed = ![before isEqualToArray:[keep valueForKey:@"json"]];
        for (NSString *kid in scannedIDs) _scanned[kid] = @(now.timeIntervalSince1970);
    }
    [self save];
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:MMClutterDidChangeNotification object:self];
    return !chromeFailed;
}

- (void)refreshTrashMeasurement {
    MMClutterKind *trash = [self kind:@"trash"];
    [self verifyTrashMeasurement];
    BOOL verified;
    @synchronized (self) { verified = _trashVerified; }
    if (trash && verified) [self scanKinds:@[trash] chromePaths:nil];
}

- (void)refreshTempCleanup {
    NSMutableArray *rows = [NSMutableArray new];
    for (MMClutterKind *k in _kinds) if (MMClutterElevatedTemp(k.kindID)) [rows addObject:k];
    if (rows.count) [self scanKinds:rows chromePaths:nil];
}

// Issue #89. The timer alone schedules this on a serial background queue. Claim the UTC day in the
// log before opening home, so a restart, an interrupted walk or a second app cannot repeat the work.
- (void)sampleHomeFoldersAt:(NSDate *)now {
    MMLog *log = MMLog.shared;
    NSString *prefix = MMClutterSeries(kHomeSeries);
    if (![log claimPoint:prefix at:now bucket:86400]) return;
    NSDate *since = [now dateByAddingTimeInterval:-kTrendDays * 86400];
    for (NSString *series in [log pointSeriesWithPrefix:prefix]) [log prunePoints:series before:since];

    if (!Env(@"MINMACS_HOME") && MMPathGuardedWhy(NSHomeDirectory())) return;
    NSString *home = MMClutterHome();
    if (!home.length || [home isEqualToString:@"/"] || MMBackgroundReadWhyNot(home)) return;
    int fd = open(home.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd < 0) return;
    struct stat root;
    if (fstat(fd, &root) != 0 || root.st_uid != getuid()) { close(fd); return; }
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); return; }
    // The background guard covers Desktop, Documents and Downloads. Library also contains guarded
    // descendants (iCloud Drive and cloud providers). Trash has its own opt-in and never belongs here.
    NSTimeInterval end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / (double)NSEC_PER_SEC + 120;
    struct dirent *entry;
    while ((entry = readdir(dir))) @autoreleasepool {
        NSTimeInterval start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / (double)NSEC_PER_SEC;
        if (start >= end) break;
        if (entry->d_type != DT_DIR && entry->d_type != DT_UNKNOWN) continue;
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (!name.length || [name isEqual:@"."] || [name isEqual:@".."] ||
            [name caseInsensitiveCompare:@".Trash"] == NSOrderedSame ||
            [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) continue;
        if ([name caseInsensitiveCompare:@"Library"] == NSOrderedSame && MMPermFullDiskQuick() <= 0) continue;
        if (MMBackgroundReadWhyNot([home stringByAppendingPathComponent:name])) continue;
        struct stat before, after;
        if (fstatat(fd, entry->d_name, &before, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISDIR(before.st_mode) ||
            before.st_dev != root.st_dev || before.st_uid != getuid()) continue;
        int child = openat(fd, entry->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (child < 0) continue;
        NSNumber *bytes = nil;
        if (fstat(child, &after) == 0 && after.st_dev == before.st_dev && after.st_ino == before.st_ino)
            bytes = [MMSizer allocatedInDirectory:child untilUptime:MIN(end, start + 30)];
        close(child);
        if (bytes && fstatat(fd, entry->d_name, &after, AT_SYMLINK_NOFOLLOW) == 0 &&
            after.st_dev == before.st_dev && after.st_ino == before.st_ino)
            [log addPoint:[prefix stringByAppendingString:name] value:bytes.doubleValue at:now bucket:86400];
    }
    closedir(dir);
}

- (NSArray<NSDictionary *> *)homeFolderTrends {
    MMLog *log = MMLog.shared;
    NSString *prefix = MMClutterSeries(kHomeSeries);
    NSDate *now = NSDate.date, *since = [now dateByAddingTimeInterval:-kTrendDays * 86400];
    NSData *passes = [log points:prefix since:since];
    if (!passes.length) return @[];
    const MMTrendPoint *dates = passes.bytes;
    double latest = dates[passes.length / sizeof(MMTrendPoint) - 1].at;
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *series in [log pointSeriesWithPrefix:prefix]) {
        if (series.length <= prefix.length) continue;
        NSData *data = [log points:series since:since];
        const MMTrendPoint *points = data.bytes;
        NSUInteger n = data.length / sizeof(MMTrendPoint);
        if (n < 2 || points[n - 1].at != latest) continue;    // no stale size after a skip, error or move
        MMClutterTrend t = MMClutterTrendOf(data, now);
        if (!t.ok) continue;
        NSString *path = [@"~/" stringByAppendingString:[series substringFromIndex:prefix.length]];
        [out addObject:@{@"path": path, @"bytesPerDay": @(t.bytesPerDay), @"windowDays": @(t.windowDays),
                         @"points": @(t.points), @"firstBytes": @(t.firstBytes), @"lastBytes": @(t.lastBytes)}];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult order = [b[@"bytesPerDay"] compare:a[@"bytesPerDay"]];
        return order == NSOrderedSame ? [a[@"path"] compare:b[@"path"]] : order;
    }];
    return out;
}

- (MMClutterTrend)volumeTrend {
    NSDate *now = NSDate.date;
    return MMClutterTrendOf([MMLog.shared points:MMClutterSeries(MMClutterVolumeKind) since:[now dateByAddingTimeInterval:-kTrendDays * 86400]], now);
}

- (NSArray<MMClutterItem *> *)scan {
    [self verifyTrashMeasurement];
    BOOL scoped;
    NSSet *paths = [self chromeClonePathsScoped:&scoped];
    BOOL incomplete = scoped && !paths;
    NSMutableArray *rows = [_kinds mutableCopy];
    if (incomplete) {
        [self recordChromeScanFailure];
        [rows removeObject:[self kind:kChromeClones]];
    }
    BOOL complete = [self scanKinds:rows chromePaths:paths] && !incomplete;
    if (complete) [self clearChromeScanFailure];
    NSArray *items = self.items;
    [self publishChromeCloneInventory:complete ? CompareChromeClones(paths, items) : nil];
    return items;
}

- (BOOL)scanDue { return [self scanDueWithin:INFINITY]; }

- (BOOL)scanDueWithin:(NSTimeInterval)most {
    BOOL changed = [self verifyTrashMeasurement];
    most = MAX(kMinEvery, most > 0 ? most : INFINITY);
    [self loadIfNeeded];
    NSArray *items = self.items;
    BOOL waiting, retryChrome;
    @synchronized (self) {
        waiting = ChromeUptime() < _chromeRetryAt;
        retryChrome = _chromeFailures > 0;
    }
    BOOL scoped = NO;
    NSSet *paths = waiting ? nil : [self chromeClonePathsScoped:&scoped];
    MMChromeCloneInventory *inventory = CompareChromeClones(paths, items);
    BOOL incomplete = scoped && !paths;
    if (incomplete) changed = [self recordChromeScanFailure] || changed;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSMutableArray *due = [NSMutableArray new];
    @synchronized (self) {
        // A permission may change while the app is down, so retry cached denials on the shortest scan interval.
        NSMutableSet<NSString *> *denied = [NSMutableSet new];
        for (MMClutterItem *i in _items) {
            if (i.size.permissionDenied) [denied addObject:i.kind.kindID];
            if ([i.kind.kindID isEqualToString:kChromeClones] && ChromeInventoryUnverified(i.why)) retryChrome = YES;
        }
        for (MMClutterKind *k in _kinds) {
            if (IsTrash(k) && !_trashVerified) continue;
            BOOL chrome = [k.kindID isEqualToString:kChromeClones];
            if (chrome && (waiting || incomplete)) continue;
            NSTimeInterval every = [denied containsObject:k.kindID] ? kMinEvery : MIN(k.every, most);
            if ((chrome && (inventory.stale || retryChrome)) || now - _scanned[k.kindID].doubleValue >= every) [due addObject:k];
        }
    }
    if (!due.count) {
        [self publishChromeCloneInventory:inventory];
        return changed;
    }
    NSArray *before = [items valueForKey:@"json"];
    BOOL complete = [self scanKinds:due chromePaths:paths] && !incomplete;
    MMClutterKind *chrome = [self kind:kChromeClones];
    if (complete && chrome && [due containsObject:chrome]) [self clearChromeScanFailure];
    NSArray *after = self.items;
    // Keep the comparison that prompted a successful early scan so the window can show what changed.
    [self publishChromeCloneInventory:complete ? (inventory ?: CompareChromeClones(paths, after)) : nil];
    return changed || ![before isEqualToArray:[after valueForKey:@"json"]];
}

- (void)start {
    @synchronized (self) {
        if (_timer) return;
        dispatch_queue_t q = MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY);
        __weak MMClutterCatalog *weak = self;
        dispatch_async(q, ^{
            MMClutterCatalog *catalog = weak;
            [catalog verifyTrashMeasurement];
            if (!catalog) return;
            BOOL scoped;
            NSSet *paths = [catalog chromeClonePathsScoped:&scoped];
            if (scoped && !paths) [catalog recordChromeScanFailure];
            [catalog publishChromeCloneInventory:CompareChromeClones(paths, catalog.items)];
        });
        dispatch_queue_t home = MMQueue(@"core", @"clutter.home", QOS_CLASS_BACKGROUND);
        _timer = MMTimer(q, kTimerEvery, 60, ^{
            dispatch_async(home, ^{ [weak sampleHomeFoldersAt:NSDate.date]; });
            [MMJob run:@"clutter.scan" expert:@"core" on:q budget:900 work:^(MMJob *job) { [weak scanDue]; }];
        });
    }
}

- (void)stop {
    @synchronized (self) {
        if (_timer) dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

@end
