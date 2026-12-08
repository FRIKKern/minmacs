// Worktree removal, part of P52. See MMWorktreeAct.h. Ported from WFRemove and SaveIgnored in WorkForest's Forest.m.
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Know/MMGit.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Store/MMStore.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMNotice.h"
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <ctype.h>
#include <fcntl.h>
#include <fts.h>
#include <grp.h>
#include <libproc.h>
#include <membership.h>
#include <sys/acl.h>
#include <unistd.h>
#include <errno.h>

/// git through MMGitPath and MMRun, with MMGit's environment, as the undo engine runs it, so $MINMACS_GIT and a
/// test's git config apply here too. Returns git's status, or -1 when no git is installed, it would not start or ran too long.
static int GitIn(NSString *dir, NSArray<NSString *> *args, NSDictionary *env, NSTimeInterval timeout, NSString **output) {
    NSString *git = MMGitPath();
    if (!git) { if (output) *output = @"no git is installed"; return -1; }
    NSData *o = nil, *x = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir, @"--no-pager"] arrayByAddingObjectsFromArray:args], nil, env, nil,
                          timeout, &o, &x);
    if (output) {
        NSMutableData *all = [o ?: NSData.data mutableCopy];
        if (!o.length) [all appendData:x ?: NSData.data];
        *output = [[[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding] ?: @""
                   stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    if (!r.didRun || r.timedOut) return -1;
    return r.status;
}

static int Git(NSString *dir, NSArray<NSString *> *args, NSTimeInterval timeout, NSString **output) {
    return GitIn(dir, args, MMGitEnvironment(), timeout, output);
}

static int GitRun(NSString *dir, NSArray<NSString *> *args, NSDictionary *env, NSData *input, NSTimeInterval timeout, NSString **out);

NSArray<NSString *> *MMWorktreeIgnoredFiles(NSString *worktree, NSArray<NSString *> *cacheNames) {
    return MMWorktreeIgnoredFilesWhy(worktree, cacheNames, NULL);
}

NSArray<NSString *> *MMWorktreeIgnoredFilesWhy(NSString *worktree, NSArray<NSString *> *cacheNames, NSString **why) {
    if (why) *why = nil;
    if (!worktree.length) return nil;
    NSString *out = nil;
    // NUL-separated stdout alone, so no name is quoted, no warning reads as a name, and output that is no text is no
    // answer.
    int st = GitRun(worktree, @[@"ls-files", @"-z", @"--others", @"--ignored", @"--exclude-standard", @"--directory", @"--no-empty-directory"],
                    MMGitEnvironment(), nil, 30, &out);
    if (st != 0) { if (why) *why = @"git could not list the files it ignores"; return nil; }
    NSSet *caches = [NSSet setWithArray:cacheNames ?: @[]];
    NSMutableArray *files = [NSMutableArray new];
    for (NSString *raw in [out componentsSeparatedByString:[NSString stringWithFormat:@"%C", (unichar)0]]) {
        BOOL folder = [raw hasSuffix:@"/"];
        NSString *rel = folder ? [raw substringToIndex:raw.length - 1] : raw;
        if (!rel.length) continue;
        // A cache is a whole folder git ignores, named as one. A file git lists alone is saved, even in a folder
        // named build: a keystore or a .env there is no cache.
        BOOL cache = [rel.lastPathComponent isEqualToString:@".DS_Store"] || (folder && [caches containsObject:rel.lastPathComponent]);
        if (!cache) { [files addObject:rel]; continue; }
        // A cache folder is not copied, but a secret in it is: a keystore under build/ is no build output.
        // A cache folder that cannot be walked whole may hold one, and a git repo in one may hold commits of its own:
        // either keeps the worktree.
        if (folder) {
            BOOL repo = NO;
            NSString *walk = nil;
            NSArray *secrets = MMWorktreeSecretsUnder(worktree, rel, &repo, &walk);
            if (!secrets) { if (why) *why = walk; return nil; }
            if (repo) { if (why) *why = [rel stringByAppendingString:@" holds a git repo, which may hold commits of its own"]; return nil; }
            [files addObjectsFromArray:secrets];
        }
    }
    return files;
}

BOOL MMWorktreeSecretLike(NSString *name) {
    NSString *l = name.lowercaseString;
    for (NSString *pre in @[@".env", @"id_rsa", @"id_ed25519", @"id_ecdsa", @"id_dsa", @".netrc", @".git-credentials", @".npmrc", @".pypirc"])
        if ([l hasPrefix:pre]) return YES;
    if ([l isEqualToString:@"credentials.json"] || [l isEqualToString:@"secrets.json"]) return YES;
    NSSet *exts = [NSSet setWithArray:@[@"keystore", @"jks", @"pem", @"p12", @"pfx", @"p8", @"key", @"ppk", @"mobileprovision", @"keychain",
                                       @"kdbx", @"tfstate"]];
    return [exts containsObject:l.pathExtension];
}

/// At most this many entries are walked. A folder bigger than that is not proven free of secrets.
static const NSUInteger kWalkLimit = 2000000;

static BOOL Exists(NSString *path);

/// A bare repository has no .git entry. Its HEAD sits beside the object and ref stores.
static BOOL BareRepoAtHead(FTSENT *entry) {
    if (entry->fts_info == FTS_D || strcasecmp(entry->fts_name, "HEAD") != 0) return NO;
    NSString *dir = [@(entry->fts_path) stringByDeletingLastPathComponent];
    return Exists([dir stringByAppendingPathComponent:@"objects"]) &&
           (Exists([dir stringByAppendingPathComponent:@"refs"]) || Exists([dir stringByAppendingPathComponent:@"reftable"]));
}

NSArray<NSString *> *MMWorktreeSecretsUnder(NSString *worktree, NSString *rel, BOOL *repo, NSString **error) {
    if (repo) *repo = NO;
    if (error) *error = nil;
    NSMutableArray *found = [NSMutableArray new];
    NSString *root = [worktree stringByAppendingPathComponent:rel];
    char *paths[] = {(char *)root.fileSystemRepresentation, NULL};
    // fts, links never followed, and every error it meets is the walk's failure: a folder it cannot read may hold one.
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT_TYPE, NULL);
    if (!fts) { if (error) *error = @"its cache folder could not be read"; return nil; }
    size_t rootLen = strlen(paths[0]);
    NSUInteger n = 0;
    FTSENT *e;
    NSString *problem = nil;
    errno = 0;
    while ((e = fts_read(fts))) {
        if (e->fts_info == FTS_DP) continue;
        if (e->fts_info == FTS_ERR || e->fts_info == FTS_DNR || e->fts_info == FTS_NS) {
            problem = [NSString stringWithFormat:@"a part of %@ could not be read", rel]; break;
        }
        if (++n > kWalkLimit) { problem = [NSString stringWithFormat:@"%@ holds more than %lu entries, too many to check", rel, (unsigned long)kWalkLimit]; break; }
        NSString *name = @(e->fts_name) ?: @"";
        // The path as fts built it from root, so its tail after root is the entry's own place, with no link resolved.
        NSString *inside = e->fts_pathlen > rootLen ? [rel stringByAppendingPathComponent:@(e->fts_path + rootLen + 1)] : rel;
        if ([name.lowercaseString isEqualToString:@".git"] || BareRepoAtHead(e)) { if (repo) *repo = YES; if (e->fts_info == FTS_D) fts_set(fts, e, FTS_SKIP); continue; }
        if (e->fts_level > 0 && MMWorktreeSecretLike(name)) [found addObject:inside];
    }
    // fts_read ends with NULL and errno 0 at the end of the walk, and with errno set when it failed.
    if (!problem && !e && errno) problem = [NSString stringWithFormat:@"the walk of %@ failed", rel];
    fts_close(fts);
    if (problem) { if (error) *error = problem; return nil; }
    return found;
}

BOOL MMWorktreeRemove(NSString *repo, NSString *worktree, NSString *branch, BOOL deleteBranch,
                      BOOL *branchDeleted, NSString **error) {
    if (branchDeleted) *branchDeleted = NO;
    if (!repo.length || !worktree.length || [repo isEqualToString:worktree]) {
        if (error) *error = @"a main checkout is never removed";
        return NO;
    }
    NSString *out = nil;
    if (Git(repo, @[@"worktree", @"remove", worktree], 120, &out) != 0) {
        if (error) *error = [NSString stringWithFormat:@"git worktree remove refused, and the worktree is unchanged: %@",
                             out.length > 300 ? [out substringToIndex:300] : out ?: @""];
        return NO;
    }
    if (deleteBranch && branch.length) {
        BOOL gone = Git(repo, @[@"branch", @"-d", branch], 30, nil) == 0;
        if (branchDeleted) *branchDeleted = gone;
    }
    return YES;
}

BOOL MMWorktreePrune(NSString *repo, NSString **output) {
    if (!repo.length) return NO;
    return Git(repo, @[@"worktree", @"prune", @"--verbose"], 30, output) == 0;
}

NSArray<NSString *> *MMWorktreeUntrackedFiles(NSString *worktree) {
    if (!worktree.length) return nil;
    NSString *out = nil;
    if (Git(worktree, @[@"ls-files", @"--others", @"--exclude-standard"], 30, &out) != 0) return nil;
    NSMutableArray *files = [NSMutableArray new];
    for (NSString *rel in [out componentsSeparatedByString:@"\n"]) if (rel.length) [files addObject:rel];
    return files;
}

BOOL MMWorktreeIsConfigFile(NSString *rel) {
    if (!rel.length || [rel hasPrefix:@"/"] || [rel.pathComponents containsObject:@".."]) return NO;
    NSString *name = rel.lastPathComponent;
    static NSSet *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[@".env", @".envrc", @".npmrc", @".yarnrc", @".yarnrc.yml", @".tool-versions", @".nvmrc",
                                      @".node-version", @".python-version", @".ruby-version", @".secrets", @".mise.toml"]];
    });
    if ([names containsObject:name] || [name hasPrefix:@".env."]) return YES;
    // A local override beside a shared file: settings.local.json, docker-compose.local.yml, config.local.ts.
    for (NSString *part in [name componentsSeparatedByString:@"."]) if ([part isEqualToString:@"local"]) return YES;
    return NO;
}

#pragma mark - Deleted for good

NSString *const MMWorktreeDeleteMergedKey = @"workforest.deleteMerged";

BOOL MMWorktreeDeleteMergedOn(void) { return MMPrefBool(MMWorktreeDeleteMergedKey, YES); }

/// The proof's git: MMGitEnvironment, which allows no prompt, with replace refs and grafts off, so nothing makes a
/// commit look like an ancestor that the remote does not hold.
static NSDictionary *ProofEnvironment(void) {
    NSMutableDictionary *e = [MMGitEnvironment() mutableCopy];
    e[@"GIT_NO_REPLACE_OBJECTS"] = @"1";
    e[@"GIT_GRAFT_FILE"] = @"/dev/null";
    return e;
}

/// For the remote: the proof's environment, and the person's ssh agent when there is one.
static NSDictionary *NetEnvironment(void) {
    NSMutableDictionary *e = [ProofEnvironment() mutableCopy];
    NSString *sock = NSProcessInfo.processInfo.environment[@"SSH_AUTH_SOCK"];
    if (sock.length) e[@"SSH_AUTH_SOCK"] = sock;
    e[@"GCM_INTERACTIVE"] = @"never";
    return e;
}

/// git's stdout alone, never its stderr, so a warning never reads as a change or a ref. -1 when git did not run.
/// No fsmonitor hook and no untracked cache answer for git status here: git looks at the files themselves.
static int GitRun(NSString *dir, NSArray<NSString *> *args, NSDictionary *env, NSData *input, NSTimeInterval timeout, NSString **out) {
    if (out) *out = nil;
    NSString *git = MMGitPath();
    if (!git || !dir.length) return -1;
    NSArray *all = [@[@"-C", dir, @"--no-pager", @"-c", @"core.fsmonitor=false", @"-c", @"core.untrackedCache=false", @"-c", @"core.quotePath=true",
                       @"-c", @"core.checkStat=default", @"-c", @"core.trustctime=true"]
                    arrayByAddingObjectsFromArray:args];
    NSData *o = nil;
    MMRunResult r = MMRun(git, all, input, env, nil, timeout, &o, NULL);
    if (!r.didRun || r.timedOut) return -1;
    NSString *text = [[NSString alloc] initWithData:o ?: NSData.data encoding:NSUTF8StringEncoding];
    // Output that does not read as UTF-8 is no answer: an empty string in its place would read as nothing found.
    if (!text && o.length) return -1;
    // Names and URLs may begin or end with whitespace. Keep path output byte for byte, and remove only Git's
    // terminating newline from the remote URL.
    if (out) {
        if ([args containsObject:@"-z"]) *out = text ?: @"";
        else if ([args.firstObject isEqualToString:@"remote"] && [args containsObject:@"get-url"])
            *out = [text hasSuffix:@"\n"] ? [text substringToIndex:text.length - 1] : text;
        else *out = [text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    return r.status;
}

static int GitOut(NSString *dir, NSArray<NSString *> *args, NSTimeInterval timeout, NSString **out) {
    return GitRun(dir, args, ProofEnvironment(), nil, timeout, out);
}

static NSArray<NSString *> *Lines(NSString *s) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *l in [s componentsSeparatedByString:@"\n"]) if (l.length) [out addObject:l];
    return out;
}

static BOOL IsSha(NSString *s) {
    if (s.length != 40 && s.length != 64) return NO;
    for (NSUInteger i = 0; i < s.length; i++) if (!isxdigit([s characterAtIndex:i])) return NO;
    return YES;
}

static NSString *RealOrSame(NSString *path) {
    if (!path.length) return path;
    char buf[PATH_MAX];
    return realpath(path.fileSystemRepresentation, buf) ? @(buf) : path.stringByStandardizingPath;
}

static BOOL Exists(NSString *path) {
    struct stat st;
    return path.length && lstat(path.fileSystemRepresentation, &st) == 0;
}

/// The first component of path a runner rule reads. In a test home, MINMACS_HOME set, only what lies below TMPDIR:
/// a test makes its fixtures there, and a CI job's TMPDIR may itself lie in a runner's work folder. Else all of it.
static NSUInteger RunnerScope(NSArray<NSString *> *c) {
    // Read once: the work keeps ask this of every worktree on every build.
    static NSArray<NSArray<NSString *> *> *tmps; static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *home = getenv("MINMACS_HOME"), *tmp = getenv("TMPDIR");
        NSMutableArray *forms = [NSMutableArray new];
        if (home && *home && tmp && strlen(tmp) > 1)
            for (NSString *t in @[@(tmp).stringByStandardizingPath, RealOrSame(@(tmp))]) if (t.pathComponents.count > 1) [forms addObject:t.pathComponents];
        tmps = forms;
    });
    for (NSArray<NSString *> *tc in tmps)
        if (tc.count <= c.count && [[c subarrayWithRange:NSMakeRange(0, tc.count)] isEqualToArray:tc]) return tc.count;
    return 1;
}

BOOL MMWorktreeInRunnerFolder(NSString *path) {
    if (!path.length) return NO;
    NSArray<NSString *> *c = path.stringByStandardizingPath.pathComponents;
    NSUInteger from = RunnerScope(c);
    for (NSUInteger i = MAX(from + 1, (NSUInteger)2); i < c.count; i++) {
        if (![c[i] isEqualToString:@"_work"]) continue;
        if ([c[i - 1] isEqualToString:@"actions-runner"] || (i >= from + 2 && [c[i - 2] isEqualToString:@"actions-runners"])) return YES;
    }
    return NO;
}

/// A runner's own folder holds its .runner file, whatever it and its work folder are called: any folder above path
/// that holds one.
static BOOL UnderRunnerFile(NSString *path) {
    NSArray<NSString *> *c = path.stringByStandardizingPath.pathComponents;
    for (NSUInteger i = MAX(RunnerScope(c) + 1, (NSUInteger)2); i < c.count; i++) {
        NSString *dir = [NSString pathWithComponents:[c subarrayWithRange:NSMakeRange(0, i)]];
        if (Exists([dir stringByAppendingPathComponent:@".runner"])) return YES;
    }
    return NO;
}

static NSString *FreshCwd(pid_t pid) {
    struct proc_vnodepathinfo v;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof v) != sizeof v) return nil;
    return v.pvi_cdir.vip_path[0] ? @(v.pvi_cdir.vip_path) : nil;
}

static NSString *OwnExecutable(void) {
    static NSString *own; static dispatch_once_t once;
    dispatch_once(&once, ^{
        char buf[PATH_MAX]; uint32_t n = sizeof buf;
        if (_NSGetExecutablePath(buf, &n) == 0) own = RealOrSame(@(buf));
    });
    return own;
}

/// A process of this user, alive now, whose arguments name the folder itself, path or real path, with or without a
/// trailing slash, and with under YES also a path inside it, or a working folder inside it. MinMacs itself, every copy of its binary such as the
/// minmacs CLI that asked, this process's own ancestors, which asked for this, and the git children MinMacs runs are
/// left out: so a dispatcher that itself runs minmacs to remove its own slot is not counted. Processes whose working
/// folder lies inside are the work keeps', on fresh facts. nil when none, or on main.
static NSString *ProcessNaming(NSString *worktree, BOOL under) {
    if (NSThread.isMainThread || !worktree.length) return nil;
    MMSample *s = [MMSenses.shared sampleNow];
    if (!s) return @"cannot verify: the processes could not be read";
    NSMutableSet<NSString *> *names = [NSMutableSet new];
    NSMutableArray<NSString *> *inside = [NSMutableArray new];
    for (NSString *p in @[worktree.stringByStandardizingPath, RealOrSame(worktree)]) {
        if (!p.length) continue;
        [names addObject:p]; [names addObject:[p stringByAppendingString:@"/"]];
        [inside addObject:[p stringByAppendingString:@"/"]];
    }
    pid_t me = getpid(); uid_t uid = getuid();
    NSMutableSet<NSNumber *> *skip = [NSMutableSet setWithObject:@(me)];
    [skip addObjectsFromArray:[s ancestorsOf:me limit:40]];
    NSString *own = OwnExecutable();
    for (NSNumber *n in s.procs) {
        MMProc *p = s.procs[n];
        if (p.uid != uid || p.pid <= 1 || [skip containsObject:@(p.pid)]) continue;
        if (p.ppid == me && [p.name isEqualToString:@"git"]) continue;
        if (under) {
            // Right before a delete for good, a process working inside counts too: it could still write there. Its
            // folder is read now, never the sample's memo, which may be older than a cd.
            NSString *cwd = FreshCwd(p.pid);
            if (!cwd && MMProcAlive(p.key)) {
                // A short-lived process can be between exec and exit during this read. Check the same identity again.
                usleep(10000);
                cwd = FreshCwd(p.pid);
                if (!cwd && MMProcAlive(p.key))
                    return [NSString stringWithFormat:@"cannot verify: where %@, pid %d, works could not be read", p.name ?: @"a process", p.pid];
            }
            for (NSString *pre in inside)
                if (cwd.length && ([cwd hasPrefix:pre] || [[cwd stringByAppendingString:@"/"] isEqualToString:pre]))
                    return [NSString stringWithFormat:@"%@, pid %d, works inside it", p.name ?: @"a process", p.pid];
        }
        NSArray<NSString *> *args = [s argsOf:p.pid];
        if (args.count < 2) continue;
        if (own && [RealOrSame(args.firstObject) isEqualToString:own]) continue;
        for (NSUInteger i = 1; i < args.count; i++) {
            BOOL hit = [names containsObject:args[i]];
            for (NSString *pre in inside) if (under && [args[i] hasPrefix:pre]) hit = YES;
            if (hit) return [NSString stringWithFormat:@"%@, pid %d, names %@", p.name ?: @"a process", p.pid, under ? @"it or a path in it" : @"it"];
        }
    }
    return nil;
}

NSString *MMWorktreeUntouchable(NSString *worktree) {
    if (!worktree.length) return nil;
    NSString *real = RealOrSame(worktree);
    if (MMWorktreeInRunnerFolder(worktree) || MMWorktreeInRunnerFolder(real) || UnderRunnerFile(real))
        return @"it lies in a CI runner's work folder";
    NSString *named = ProcessNaming(worktree, NO);
    return named ? [@"a running process uses it: " stringByAppendingString:named] : nil;
}

@interface MMWorktreeProof ()
@property (readwrite, copy) NSString *whyNot, *repo, *worktree, *head, *branch, *remote, *defaultBranch, *remoteTip;
@property (readwrite) BOOL fetched;
@property (copy) NSString *originURL;
@end

@implementation MMWorktreeProof
- (NSString *)words {
    NSString *h = self.head.length > 12 ? [self.head substringToIndex:12] : self.head ?: @"?";
    return [NSString stringWithFormat:@"deleted permanently; the code is on %@ at %@", self.defaultBranch ?: @"main", h];
}
- (NSString *)recreate {
    return [NSString stringWithFormat:@"git -C %@ worktree add %@ %@", self.repo ?: @"<repo>", self.worktree ?: @"<path>", self.head ?: @"<commit>"];
}
@end

static MMWorktreeProof *Refused(MMWorktreeProof *p, NSString *why) { p.whyNot = why; return p; }

/// The only folders a delete for good may take with it: caches their tools rebuild from the tracked files alone.
/// build, dist, out, target, .venv, deps and the like are not here: one may hold a signing key or a patched package.
static NSSet<NSString *> *ForGoodCaches(void) {
    static NSSet *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSSet setWithArray:@[@"node_modules", @"__pycache__", @".pytest_cache", @".mypy_cache"]]; });
    return s;
}

/// What git ignores in it that a delete for good would destroy, or nil when git failed. An entry passes only when
/// git ignores the whole folder, that folder's name is a ForGoodCaches name, and a walk of it finds no secret-like
/// file, MMWorktreeSecretLike, and no git repo. .DS_Store is Finder's. Everything else is named.
static NSArray<NSString *> *NotCaches(NSString *wt) {
    NSString *out = nil;
    if (GitOut(wt, @[@"ls-files", @"-z", @"--others", @"--ignored", @"--exclude-standard", @"--directory", @"--no-empty-directory"], 60, &out) != 0) return nil;
    NSMutableArray *bad = [NSMutableArray new];
    NSString *nul = [NSString stringWithFormat:@"%C", (unichar)0];
    for (NSString *line in [out componentsSeparatedByString:nul]) {
        if (!line.length) continue;
        BOOL folder = [line hasSuffix:@"/"];
        NSString *rel = folder ? [line substringToIndex:line.length - 1] : line;
        if (!folder && [rel.lastPathComponent isEqualToString:@".DS_Store"]) continue;
        if (!folder || ![ForGoodCaches() containsObject:rel.lastPathComponent]) { [bad addObject:rel]; continue; }
        BOOL repo = NO;
        NSString *walk = nil;
        NSArray *secrets = MMWorktreeSecretsUnder(wt, rel, &repo, &walk);
        if (!secrets) [bad addObject:walk ?: [rel stringByAppendingString:@", which could not be walked"]];
        else if (secrets.count) [bad addObject:secrets.firstObject];
        else if (repo) [bad addObject:[rel stringByAppendingString:@", which holds a git repo"]];
    }
    return bad;
}

static NSString *IgnoredWhyNot(NSString *wt) {
    NSArray<NSString *> *ignored = NotCaches(wt);
    if (!ignored) return @"cannot verify: git could not list the files it ignores";
    if (ignored.count) return [NSString stringWithFormat:@"it holds %lu ignored %@ that may not be deleted for good, such as %@", (unsigned long)ignored.count,
                               ignored.count == 1 ? @"entry" : @"entries", ignored.firstObject];
    return nil;
}

/// The worktree's own git state: nothing in progress, no ref of its own, and no commit its reflogs remember that
/// the remote's tip does not hold. nil when all of that holds.
static NSString *GitStateWhyNot(MMWorktreeProof *p) {
    NSString *wt = p.worktree, *gd = nil, *out = nil;
    if (GitOut(wt, @[@"rev-parse", @"--absolute-git-dir"], 30, &gd) != 0 || !gd.length) return @"cannot verify: its git folder could not be read";
    for (NSString *name in @[@"rebase-merge", @"rebase-apply", @"MERGE_HEAD", @"CHERRY_PICK_HEAD", @"REVERT_HEAD", @"BISECT_LOG", @"sequencer"])
        if (Exists([gd stringByAppendingPathComponent:name])) return [NSString stringWithFormat:@"a git operation is in progress in it, %@", name];
    if (GitOut(wt, @[@"for-each-ref", @"--format=%(refname)", @"refs/worktree", @"refs/bisect", @"refs/rewritten"], 30, &out) != 0)
        return @"cannot verify: git could not list its refs";
    if (out.length) return [@"it holds refs of its own, such as " stringByAppendingString:Lines(out).firstObject];
    NSMutableOrderedSet<NSString *> *seen = [NSMutableOrderedSet new];
    NSMutableArray *logs = [@[@"HEAD"] mutableCopy];
    if (p.branch.length) [logs addObject:[@"refs/heads/" stringByAppendingString:p.branch]];
    for (NSString *ref in logs) {
        if (GitOut(wt, @[@"log", @"-g", @"--format=%H", ref, @"--"], 60, &out) != 0) return @"cannot verify: git could not read its reflog";
        for (NSString *l in Lines(out)) if (IsSha(l)) [seen addObject:l];
    }
    NSMutableString *in = [NSMutableString new];
    for (NSString *sha in seen) [in appendFormat:@"%@\n", sha];
    [in appendFormat:@"^%@\n", p.remoteTip];
    if (GitRun(wt, @[@"rev-list", @"--count", @"--stdin"], ProofEnvironment(), [in dataUsingEncoding:NSUTF8StringEncoding], 60, &out) != 0)
        return @"cannot verify: git could not walk its reflog";
    if (out.integerValue != 0) return [NSString stringWithFormat:@"its reflog remembers %ld commit%@ not on %@ on the remote", (long)out.integerValue,
                                       out.integerValue == 1 ? @"" : @"s", p.defaultBranch];
    return nil;
}

/// Everything but the remote, read again: nil when all of it holds.
static NSString *LocalWhyNot(MMWorktreeProof *p, NSArray<NSString *> *cacheNames) {
    NSString *wt = p.worktree, *out = nil;
    NSString *untouchable = MMWorktreeUntouchable(wt);
    if (untouchable) return untouchable;
    NSString *named = ProcessNaming(wt, YES);
    if (named) return [@"a running process uses it: " stringByAppendingString:named];
    if (Exists([wt stringByAppendingPathComponent:@".gitmodules"])) return @"it holds submodules, whose own commits this check does not read";
    if (GitOut(wt, @[@"rev-parse", @"--verify", @"--quiet", @"HEAD^{commit}"], 30, &out) != 0 || !IsSha(out))
        return @"cannot verify: its HEAD could not be read";
    if (![out isEqualToString:p.head]) return @"its HEAD moved since it was checked";
    NSString *branch = GitOut(wt, @[@"symbolic-ref", @"--quiet", @"HEAD"], 30, &out) == 0 && [out hasPrefix:@"refs/heads/"] ? [out substringFromIndex:11] : nil;
    if (!(branch == p.branch || [branch isEqualToString:p.branch])) return @"its branch changed since it was checked";
    int anc = GitOut(wt, @[@"merge-base", @"--is-ancestor", p.head, p.remoteTip], 60, NULL);
    if (anc == 1) return [NSString stringWithFormat:@"its HEAD is not on %@ on the remote", p.defaultBranch];
    if (anc != 0) return @"cannot verify: git could not compare it with the remote";
    // Every untracked file, whatever status.showUntrackedFiles says, and the submodules' own changes. And the files
    // themselves against HEAD, as diff reads them.
    if (GitOut(wt, @[@"status", @"--porcelain=v1", @"--untracked-files=all", @"--ignore-submodules=none"], 60, &out) != 0)
        return @"cannot verify: git status failed";
    if (out.length) {
        NSUInteger n = Lines(out).count;
        return [NSString stringWithFormat:@"%lu %@ not committed", (unsigned long)n, n == 1 ? @"file is" : @"files are"];
    }
    int diff = GitOut(wt, @[@"diff", @"--quiet", @"--no-ext-diff", @"HEAD", @"--"], 60, NULL);
    if (diff == 1) return @"its files differ from its HEAD";
    if (diff != 0) return @"cannot verify: git diff failed";
    // A file marked assume-unchanged or skip-worktree hides its changes from git status, so its change is not proven
    // to be on main.
    NSString *hidden = MMWorktreeHidesChanges(wt);
    if (hidden) return hidden;
    NSString *ignored = IgnoredWhyNot(wt);
    if (ignored) return ignored;
    NSString *state = GitStateWhyNot(p);
    if (state) return state;
    NSString *nested = MMWorktreeNestedRepo(wt);
    if (nested) return nested;
    // A clean or smudge filter compares what it made of a file, not the file: a notebook's outputs or a value it blanks
    // live only on disk. Git LFS's filter keeps the file itself, so it alone may stand.
    if (GitOut(wt, @[@"ls-files", @"-z"], 60, &out) != 0) return @"cannot verify: git could not list its files";
    if (out.length) {
        NSString *attrs = nil;
        NSData *in = [out dataUsingEncoding:NSUTF8StringEncoding];   // ls-files -z ends each path with NUL, as check-attr reads them
        if (GitRun(wt, @[@"check-attr", @"-z", @"--stdin", @"filter"], ProofEnvironment(), in, 60, &attrs) != 0)
            return @"cannot verify: git could not read its attributes";
        NSArray *f = [attrs componentsSeparatedByString:[NSString stringWithFormat:@"%C", (unichar)0]];
        for (NSUInteger i = 0; i + 2 < f.count; i += 3) {
            NSString *v = f[i + 2];
            if (![v isEqualToString:@"unspecified"] && ![v isEqualToString:@"unset"] && ![v isEqualToString:@"lfs"])
                return [NSString stringWithFormat:@"%@ passes through the %@ filter, so git status does not see the file itself", f[i], v];
        }
    }
    // The stashes last. A stash lives in the repo, not the folder, and still a stash made here keeps a way back.
    if (GitOut(wt, @[@"stash", @"list", @"--format=%P%x09%gs"], 30, &out) != 0) return @"cannot verify: git could not list the stashes";
    NSString *on = p.branch.length ? p.branch : @"(no branch)";
    for (NSString *line in Lines(out)) {
        NSRange tab = [line rangeOfString:@"\t"];
        NSString *parents = tab.location == NSNotFound ? @"" : [line substringToIndex:tab.location];
        NSString *subject = tab.location == NSNotFound ? line : [line substringFromIndex:NSMaxRange(tab)];
        BOOL base = [[parents componentsSeparatedByString:@" "].firstObject isEqualToString:p.head];
        BOOL named = [subject hasPrefix:[NSString stringWithFormat:@"WIP on %@:", on]] || [subject hasPrefix:[NSString stringWithFormat:@"On %@:", on]];
        if (base || named) return @"it has a stash";
    }
    return nil;
}

static NSString *CommonGitDir(NSString *path) {
    NSString *dir = nil;
    if (GitOut(path, @[@"rev-parse", @"--path-format=absolute", @"--git-common-dir"], 30, &dir) != 0) return nil;
    return MMRemovalRealPath(dir);
}

/// An explicit origin is required. A local bare origin is valid, but a path back to this repo only proves local state.
static NSString *OriginWhyNot(MMWorktreeProof *p, NSString **url) {
    if (GitOut(p.repo, @[@"remote", @"get-url", @"origin"], 30, url) != 0 || !(*url).length)
        return @"cannot verify: there is no configured origin";
    if (p.originURL && ![p.originURL isEqualToString:*url]) return @"the remote origin changed since it was checked";
    NSString *local = nil;
    if ([*url hasPrefix:@"file://"]) {
        NSURL *u = [NSURL URLWithString:*url];
        if (u.host.length && ![u.host isEqualToString:@"localhost"]) return @"cannot verify: origin has a non-local file URL";
        if (!u.path.isAbsolutePath) return @"cannot verify: origin has an invalid file URL";
        local = u.path;
    } else {
        // An SCP-style URL has a colon before any slash. Everything else without a scheme is a local path.
        NSCharacterSet *delimiters = [NSCharacterSet characterSetWithCharactersInString:@"/:"];
        NSRange first = [*url rangeOfCharacterFromSet:delimiters];
        if (first.location == NSNotFound || [*url characterAtIndex:first.location] == '/')
            local = (*url).isAbsolutePath ? *url : [p.repo stringByAppendingPathComponent:*url];
    }
    if (!local) return nil;
    NSString *target = CommonGitDir(local);
    if (!target) return @"cannot verify: the remote origin did not answer";
    NSString *own = CommonGitDir(p.repo);
    if (!own || [own isEqualToString:target]) return @"cannot verify: origin does not name a separate repository";
    return nil;
}

/// Read origin's advertised default and tip together. Neither a local tracking ref nor a detached remote HEAD is proof.
static NSString *ReadOrigin(MMWorktreeProof *p, NSString **branch, NSString **tip) {
    NSString *url = nil, *out = nil;
    NSString *why = OriginWhyNot(p, &url);
    if (why) return why;
    if (GitRun(p.repo, @[@"ls-remote", @"--symref", @"origin", @"HEAD"], NetEnvironment(), nil, 30, &out) != 0)
        return @"cannot verify: the remote origin did not answer";
    for (NSString *line in Lines(out)) {
        NSArray *f = [line componentsSeparatedByString:@"\t"];
        if (f.count != 2 || ![f[1] isEqualToString:@"HEAD"]) continue;
        if ([f[0] hasPrefix:@"ref: refs/heads/"]) *branch = [f[0] substringFromIndex:16];
        else if (IsSha(f[0])) *tip = f[0];
    }
    if (!(*branch).length || !IsSha(*tip)) return @"cannot verify: the remote origin did not say its default branch";
    p.originURL = url;
    return nil;
}

MMWorktreeProof *MMWorktreeProveMerged(NSString *repo, NSString *worktree, NSString *head, NSString *keptWhy, NSArray<NSString *> *cacheNames) {
    MMWorktreeProof *p = [MMWorktreeProof new];
    p.repo = repo; p.worktree = worktree; p.remote = @"origin";
    if (keptWhy.length) return Refused(p, keptWhy);
    if (NSThread.isMainThread) return Refused(p, @"cannot verify on the main thread");
    if (!repo.length || !worktree.length || [RealOrSame(repo) isEqualToString:RealOrSame(worktree)]) return Refused(p, @"a main checkout is never deleted");
    NSString *out = nil;
    // The head that was listed, read again, and its branch.
    if (GitOut(worktree, @[@"rev-parse", @"--verify", @"--quiet", @"HEAD^{commit}"], 30, &out) != 0 || !IsSha(out))
        return Refused(p, @"cannot verify: its HEAD could not be read");
    if (!IsSha(head) || ![out isEqualToString:head]) return Refused(p, @"its HEAD moved since it was listed");
    p.head = out;
    if (GitOut(worktree, @[@"symbolic-ref", @"--quiet", @"HEAD"], 30, &out) == 0 && [out hasPrefix:@"refs/heads/"])
        p.branch = [out substringFromIndex:11];
    NSString *own = CommonGitDir(repo);
    if (!own || ![own isEqualToString:CommonGitDir(worktree)])
        return Refused(p, @"cannot verify: these folders do not belong to the same repository");
    NSString *def = nil, *tip = nil;
    NSString *remoteWhy = ReadOrigin(p, &def, &tip);
    if (remoteWhy) return Refused(p, remoteWhy);
    p.defaultBranch = def; p.remoteTip = tip;
    if ([p.branch isEqualToString:def]) return Refused(p, @"it holds the default branch itself");
    NSString *commit = [tip stringByAppendingString:@"^{commit}"];
    if (GitOut(repo, @[@"cat-file", @"-e", commit], 30, NULL) != 0) {
        // Only the objects: no ref, no FETCH_HEAD, no gc and no maintenance.
        GitRun(repo, @[@"-c", @"gc.auto=0", @"-c", @"maintenance.auto=false", @"fetch", @"--quiet", @"--no-tags", @"--no-recurse-submodules",
                       @"--refmap=", @"--no-write-fetch-head", @"origin", [@"refs/heads/" stringByAppendingString:def]], NetEnvironment(), nil, 120, NULL);
        p.fetched = YES;
        if (GitOut(repo, @[@"cat-file", @"-e", commit], 30, NULL) != 0)
            return Refused(p, [NSString stringWithFormat:@"cannot verify: %@ on the remote could not be fetched", def]);
    }
    NSString *local = LocalWhyNot(p, cacheNames);
    return local ? Refused(p, local) : p;
}

NSString *MMWorktreeProofHolds(MMWorktreeProof *p, NSArray<NSString *> *cacheNames) {
    if (!p || p.whyNot) return p.whyNot ?: @"it was never proven";
    if (NSThread.isMainThread) return @"cannot verify on the main thread";
    return LocalWhyNot(p, cacheNames);
}

/// The wall exactly as MMRemovalApply asks it: the item's own real path, MMRemovalRealPath, which is nil for one that
/// cannot be resolved, against the paths the record asked about. nil when it may be deleted.
static NSString *WallWhyNot(NSString *path, MMUndoRecord *record) {
    NSString *real = MMRemovalRealPath(path);
    if (!real) return @"its real path could not be read";
    NSArray *asked = MMRecordStrings(record.payload, @"asked");
    NSMutableArray *reals = [NSMutableArray new];
    for (NSString *a in asked) { NSString *r = MMRemovalRealPath(a); if (r) [reals addObject:r]; }
    return MMRemovalWallWhyNot(real, reals, [MMRemovalPlaces placesFor:real]);
}

static BOOL SameDirectory(NSString *path, const struct stat *saved) {
    struct stat now;
    return lstat(path.fileSystemRepresentation, &now) == 0 && S_ISDIR(now.st_mode) &&
           now.st_dev == saved->st_dev && now.st_ino == saved->st_ino;
}

@interface MMWorktreeGuardedDirectory : NSObject
@property (copy) NSString *path;
@property struct stat identity;
@end
@implementation MMWorktreeGuardedDirectory
@end

// A directory ACL can deny new entries, including renames into it and writes via an already open dirfd,
// while still letting Git unlink existing entries. Put the deny before any existing allow entries.
static BOOL WorktreeWriteGuard(MMWorktreeGuardedDirectory *directory, const uuid_t everyone, BOOL install) {
    int fd = open(directory.path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (fd < 0) return !install && errno == ENOENT;
    struct stat now, saved = directory.identity;
    BOOL ok = fstat(fd, &now) == 0 && now.st_dev == saved.st_dev && now.st_ino == saved.st_ino;
    acl_t acl = ok ? acl_get_fd_np(fd, ACL_TYPE_EXTENDED) : NULL;
    if (ok && !acl && errno == ENOENT && install) acl = acl_init(1);
    const acl_permset_mask_t add = ACL_ADD_FILE | ACL_ADD_SUBDIRECTORY;
    acl_entry_t entry;
    if (install) {
        ok = acl && acl_create_entry_np(&acl, &entry, 0) == 0 && acl_set_tag_type(entry, ACL_EXTENDED_DENY) == 0 &&
             acl_set_qualifier(entry, everyone) == 0 && acl_set_permset_mask_np(entry, add) == 0;
    } else {
        acl_tag_t tag;
        acl_permset_mask_t mask;
        ok = acl && acl_get_entry(acl, ACL_FIRST_ENTRY, &entry) == 0 && acl_get_tag_type(entry, &tag) == 0 &&
             tag == ACL_EXTENDED_DENY && acl_get_permset_mask_np(entry, &mask) == 0 && mask == add;
        void *group = ok ? acl_get_qualifier(entry) : NULL;
        ok = group && memcmp(group, everyone, sizeof(uuid_t)) == 0 && acl_delete_entry(acl, entry) == 0;
        if (group) acl_free(group);
    }
    if (ok) ok = acl_set_fd_np(fd, acl, ACL_TYPE_EXTENDED) == 0;
    if (acl) acl_free(acl);
    close(fd);
    return ok;
}

static BOOL WalkWorktree(NSString *path, const struct stat *original, BOOL (^check)(FTSENT *)) {
    char *paths[] = {(char *)path.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return NO;
    BOOL ok = NO;
    NSUInteger count = 0;
    for (;;) {
        errno = 0;
        FTSENT *entry = fts_read(fts);
        if (!entry) { ok = errno == 0 && count > 0; break; }
        if (entry->fts_info == FTS_DP) continue;
        if (++count > kWalkLimit || entry->fts_info == FTS_ERR || entry->fts_info == FTS_DNR ||
            entry->fts_info == FTS_NS || entry->fts_info == FTS_DC ||
            entry->fts_statp->st_dev != original->st_dev ||
            (entry->fts_level == 0 && (entry->fts_info != FTS_D || entry->fts_statp->st_ino != original->st_ino)) ||
            !check(entry)) break;
    }
    fts_close(fts);
    return ok;
}

// Guard each directory before reading its children. Once the whole tree is guarded, the ignored-file check
// covers every entry a writer could have added before its directory was guarded.
static BOOL GuardWorktree(NSString *path, const struct stat *original, const uuid_t everyone,
                         NSMutableArray<MMWorktreeGuardedDirectory *> *guarded) {
    return WalkWorktree(path, original, ^BOOL(FTSENT *entry) {
        if (entry->fts_info != FTS_D) return YES;
        MMWorktreeGuardedDirectory *dir = [MMWorktreeGuardedDirectory new];
        dir.path = @(entry->fts_path);
        dir.identity = *entry->fts_statp;
        if (!dir.path || !WorktreeWriteGuard(dir, everyone, YES)) return NO;
        [guarded addObject:dir];
        return YES;
    });
}

// Git can remove the administrative directory even after a partial checkout deletion. Ask the kernel whether
// each entry can be deleted under the installed guard, including parent permissions, ACLs and file flags.
static BOOL WorktreeEntriesRemovable(NSString *path, const struct stat *original) {
    return WalkWorktree(path, original, ^BOOL(FTSENT *entry) {
        return !(entry->fts_statp->st_flags & SF_NOUNLINK) &&
               faccessat(AT_FDCWD, entry->fts_path, _DELETE_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0;
    });
}

// Restore only a link from this move. Git's repair command can also rewrite other worktrees' links.
static BOOL WorktreeLinkHolds(NSString *path, NSData *saved, BOOL putBack) {
    int why = 0;
    NSData *current = MMReadOwnPlain(path, PATH_MAX + 16, &why);
    if ([current isEqualToData:saved]) return YES;
    if (!putBack || (!current && why != ENOENT)) return NO;
    return [saved writeToFile:path options:NSDataWritingAtomic error:nil] &&
           [MMReadOwnPlain(path, PATH_MAX + 16, NULL) isEqualToData:saved];
}

BOOL MMWorktreeDeleteProven(MMWorktreeProof *p, NSArray<NSString *> *cacheNames, MMUndoRecord *record, BOOL *branchDeleted, NSString **diagnostic) {
    if (branchDeleted) *branchDeleted = NO;
    NSString *why = MMWorktreeProofHolds(p, cacheNames);
    if (why) { if (diagnostic) *diagnostic = why; return NO; }
    NSString *wt = p.worktree, *out = nil;
    if (!record) { if (diagnostic) *diagnostic = @"there is no record to write first"; return NO; }
    // The removal wall, as for every delete: never a volume's root, the home folder or a folder at its top, nor
    // MinMacs's own folder, and inside MINMACS_HOME in a test. The record names both places first.
    NSString *aside = [wt.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                       [NSString stringWithFormat:@".%@.minmacs-deleting-%d", wt.lastPathComponent, getpid()]];
    MMRemovalAsk(record, @[wt, aside]);
    MMUndoRecord *written = [MMUndo.shared record:record.rid];
    if (!written || written.state != MMUndoPending || ![written.payload isEqualToDictionary:record.payload]) {
        if (diagnostic) *diagnostic = @"the undo record could not be written";
        return NO;
    }
    NSString *wall = WallWhyNot(wt, record);
    if (wall) { if (diagnostic) *diagnostic = [@"the removal wall refuses it: " stringByAppendingString:wall]; return NO; }
    if (Exists(aside)) { if (diagnostic) *diagnostic = [@"something is already at " stringByAppendingString:aside]; return NO; }
    struct stat original;
    if (lstat(wt.fileSystemRepresentation, &original) != 0 || !S_ISDIR(original.st_mode)) {
        if (diagnostic) *diagnostic = @"the worktree folder could not be identified";
        return NO;
    }

    // Git renames first, then writes the links. Keep both originals in case either write is interrupted.
    NSString *gitDir = nil;
    if (GitOut(wt, @[@"rev-parse", @"--absolute-git-dir"], 30, &gitDir) != 0 || !gitDir.isAbsolutePath) {
        if (diagnostic) *diagnostic = @"its git folder could not be read";
        return NO;
    }
    NSString *dotGit = [wt stringByAppendingPathComponent:@".git"];
    NSString *backlink = [gitDir stringByAppendingPathComponent:@"gitdir"];
    struct stat gitDirectory;
    NSData *savedGit = MMReadOwnPlain(dotGit, PATH_MAX + 16, NULL);
    NSData *savedBacklink = MMReadOwnPlain(backlink, PATH_MAX + 16, NULL);
    NSString *linkedPath = savedBacklink.length ? [[[NSString alloc] initWithData:savedBacklink encoding:NSUTF8StringEncoding]
                                                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    if (linkedPath.length && !linkedPath.isAbsolutePath) linkedPath = [gitDir stringByAppendingPathComponent:linkedPath];
    if (!savedGit.length || ![MMRemovalRealPath(linkedPath) isEqualToString:MMRemovalRealPath(dotGit)] ||
        lstat(gitDir.fileSystemRepresentation, &gitDirectory) != 0 || !S_ISDIR(gitDirectory.st_mode)) {
        if (diagnostic) *diagnostic = @"its git links could not be verified";
        return NO;
    }

    MMWorktreeProof *moved = [MMWorktreeProof new];
    moved.repo = p.repo; moved.worktree = aside; moved.head = p.head; moved.branch = p.branch;
    moved.remote = p.remote; moved.defaultBranch = p.defaultBranch; moved.remoteTip = p.remoteTip;
    NSMutableArray<MMWorktreeGuardedDirectory *> *guarded = [NSMutableArray new];
    uuid_t everyone;
    // Once set aside, it goes back unless git took it whole, even when the move itself reports failure.
    @try {
        if (GitOut(p.repo, @[@"worktree", @"move", wt, aside], 60, &out) != 0)
            why = [@"git worktree move refused: " stringByAppendingString:out ?: @""];
        NSString *branch = nil, *tip = nil;
        if (!why) why = ReadOrigin(p, &branch, &tip);
        if (!why && (![branch isEqualToString:p.defaultBranch] || ![tip isEqualToString:p.remoteTip]))
            why = @"the default branch on origin changed since it was checked";
        if (!why) why = LocalWhyNot(moved, cacheNames);
        if (!why) { NSString *w = WallWhyNot(aside, record); if (w) why = [@"the removal wall refuses it: " stringByAppendingString:w]; }
        NSString *real = nil;
        if (!why) {
            real = MMRemovalRealPath(aside);
            const struct group *group = getgrnam("everyone");
            if (geteuid() == 0 || !real || !group || mbr_gid_to_uuid(group->gr_gid, everyone) != 0 ||
                !GuardWorktree(real, &original, everyone, guarded))
                why = @"its folder permissions could not be verified";
        }
        if (!why) why = IgnoredWhyNot(aside);
        // Right before git deletes it: a process working in the folder set aside, or naming either place.
        NSString *named = why ? nil : (ProcessNaming(aside, YES) ?: ProcessNaming(wt, YES));
        if (named) why = [@"a running process uses it: " stringByAppendingString:named];
        if (!why && !SameDirectory(aside, &original))
            why = @"the folder set aside is no longer the worktree that was checked";
        if (!why && (!WorktreeEntriesRemovable(gitDir, &gitDirectory) || !WorktreeEntriesRemovable(real, &original)))
            why = @"its folder permissions could not be verified";
        NSString *gone = nil;
        if (!why && GitOut(p.repo, @[@"worktree", @"remove", aside], 120, &gone) != 0) why = [@"git worktree remove refused: " stringByAppendingString:gone ?: @""];
    } @catch (NSException *x) {
        why = [@"it could not be checked: " stringByAppendingString:x.reason ?: x.name];
    }
    if (why) {
        // Unseal children before parents, so a directory cannot be replaced while its guard is being restored.
        BOOL restoredPermissions = YES;
        for (MMWorktreeGuardedDirectory *dir in guarded.reverseObjectEnumerator)
            if (!WorktreeWriteGuard(dir, everyone, NO)) restoredPermissions = NO;
        if (!restoredPermissions) why = [why stringByAppendingString:@". Its folder permissions could not be verified"];
        // The old backlink may still name wt, so git cannot reliably move aside back. Never replace a new entry at wt.
        BOOL putBack = SameDirectory(aside, &original) &&
            renamex_np(aside.fileSystemRepresentation, wt.fileSystemRepresentation, RENAME_EXCL) == 0;
        if (SameDirectory(wt, &original)) {
            BOOL sameGitDir = SameDirectory(gitDir, &gitDirectory);
            BOOL forward = sameGitDir && WorktreeLinkHolds(dotGit, savedGit, putBack);
            BOOL reverse = sameGitDir && WorktreeLinkHolds(backlink, savedBacklink, putBack);
            if (diagnostic) *diagnostic = forward && reverse ? why : [why stringByAppendingString:@". Its folder is at the original path, but its git links could not be verified"];
        } else if (diagnostic) {
            *diagnostic = SameDirectory(aside, &original)
                ? [NSString stringWithFormat:@"%@. It waits at %@, since it could not go back", why, aside]
                : [why stringByAppendingString:@". The original worktree folder could not be located"];
        }
        return NO;
    }
    // Its branch, by the name the proof read and only while it still names the commit that was proven. -d alone.
    if (p.branch.length && GitOut(p.repo, @[@"rev-parse", @"--verify", @"--quiet", [@"refs/heads/" stringByAppendingString:p.branch]], 30, &out) == 0
        && [out isEqualToString:p.head])
        if (branchDeleted) *branchDeleted = GitOut(p.repo, @[@"branch", @"-d", p.branch], 30, NULL) == 0;
    return YES;
}

NSString *MMWorktreeForGoodCallerWhyNot(BOOL confirmed, NSString *by) {
    if (!confirmed) return @"only a person deletes it for good, after a confirm in the app that names it";
    if (![by isEqualToString:@"manual"]) return [NSString stringWithFormat:@"only a press in the app deletes it for good, and this came from %@", by.length ? by : @"no one"];
    if (MMUnattended()) return @"the Mac runs unattended, so nothing is deleted for good";
    return nil;
}

NSString *MMWorktreeNestedRepo(NSString *worktree) {
    if (!worktree.length) return nil;
    char *paths[] = {(char *)worktree.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT_TYPE, NULL);
    if (!fts) return @"its files could not all be checked: its folder could not be read";
    FTSENT *e; NSUInteger n = 0; NSString *why = nil;
    errno = 0;
    while ((e = fts_read(fts))) {
        if (e->fts_info == FTS_DP) continue;
        if (e->fts_info == FTS_ERR || e->fts_info == FTS_DNR || e->fts_info == FTS_NS) { why = @"its files could not all be checked: a part of it could not be read"; break; }
        if (++n > kWalkLimit) { why = @"its files could not all be checked: it holds too many"; break; }
        BOOL dotGit = strcasecmp(e->fts_name, ".git") == 0;   // .GIT is a repo on a disk that folds case
        if (!dotGit && !BareRepoAtHead(e)) continue;
        if (dotGit && e->fts_level == 1) { if (e->fts_info == FTS_D) fts_set(fts, e, FTS_SKIP); continue; }   // its own
        why = [NSString stringWithFormat:@"a git repo lies inside it, at %s, which may hold commits of its own", e->fts_path + MIN(strlen(paths[0]) + 1, e->fts_pathlen)];
        break;
    }
    if (!why && !e && errno) why = @"its files could not all be checked: the walk failed";
    fts_close(fts);
    return why;
}

NSString *MMWorktreeHidesChanges(NSString *worktree) {
    NSString *out = nil;
    if (!worktree.length) return nil;
    if (GitOut(worktree, @[@"ls-files", @"-v", @"-z"], 60, &out) != 0) return @"cannot verify: git could not list its files";
    NSString *nul = [NSString stringWithFormat:@"%C", (unichar)0];
    for (NSString *entry in [out componentsSeparatedByString:nul]) {
        if (entry.length < 3) continue;
        unichar tag = [entry characterAtIndex:0];
        if (tag >= 'a' && tag <= 'z') return @"a file in it is marked assume-unchanged, which hides its changes";
        // Skip-worktree: a sparse checkout marks every file outside its cone so, and those are not on disk. One
        // that is on disk may hold a change git status does not see.
        if (tag == 'S' && Exists([worktree stringByAppendingPathComponent:[entry substringFromIndex:2]]))
            return @"a file in it is marked skip-worktree and is on disk, which hides its changes";
    }
    return nil;
}
