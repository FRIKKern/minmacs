// Worktree removal, part of P52. See MMWorktreeAct.h. Ported from WFRemove and SaveIgnored in WorkForest's Forest.m.
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Know/MMGit.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Store/MMStore.h"
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <ctype.h>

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

NSArray<NSString *> *MMWorktreeIgnoredFiles(NSString *worktree, NSArray<NSString *> *cacheNames) {
    if (!worktree.length) return nil;
    NSString *out = nil;
    int st = Git(worktree, @[@"ls-files", @"--others", @"--ignored", @"--exclude-standard", @"--directory", @"--no-empty-directory"], 30, &out);
    if (st != 0) return nil;
    NSSet *caches = [NSSet setWithArray:cacheNames ?: @[]];
    NSMutableArray *files = [NSMutableArray new];
    for (NSString *raw in [out componentsSeparatedByString:@"\n"]) {
        NSString *rel = [raw hasSuffix:@"/"] ? [raw substringToIndex:raw.length - 1] : raw;
        if (!rel.length) continue;
        BOOL cache = NO;
        for (NSString *c in rel.pathComponents) if ([caches containsObject:c] || [c isEqualToString:@".DS_Store"]) { cache = YES; break; }
        if (!cache) [files addObject:rel];
    }
    return files;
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

/// git's stdout alone, never its stderr, so a warning never reads as a change or a ref. -1 when git did not run.
static int GitOut(NSString *dir, NSArray<NSString *> *args, NSDictionary *env, NSTimeInterval timeout, NSString **out) {
    if (out) *out = nil;
    NSString *git = MMGitPath();
    if (!git || !dir.length) return -1;
    NSData *o = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir, @"--no-pager"] arrayByAddingObjectsFromArray:args], nil, env, nil, timeout, &o, NULL);
    if (!r.didRun || r.timedOut) return -1;
    if (out) *out = [[[NSString alloc] initWithData:o ?: NSData.data encoding:NSUTF8StringEncoding] ?: @""
                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return r.status;
}

/// For the remote: MMGitEnvironment, which already allows no prompt, and the person's ssh agent when there is one.
static NSDictionary *NetEnvironment(void) {
    NSMutableDictionary *e = [MMGitEnvironment() mutableCopy];
    NSString *sock = NSProcessInfo.processInfo.environment[@"SSH_AUTH_SOCK"];
    if (sock.length) e[@"SSH_AUTH_SOCK"] = sock;
    e[@"GCM_INTERACTIVE"] = @"never";
    return e;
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

/// A runner's own folder holds .runner beside _work, whatever the runner's folder is called.
static BOOL BesideRunnerFile(NSString *path) {
    NSArray<NSString *> *c = path.stringByStandardizingPath.pathComponents;
    for (NSUInteger i = MAX(RunnerScope(c) + 1, (NSUInteger)2); i < c.count; i++) {
        if (![c[i] isEqualToString:@"_work"]) continue;
        NSString *runner = [[NSString pathWithComponents:[c subarrayWithRange:NSMakeRange(0, i)]] stringByAppendingPathComponent:@".runner"];
        struct stat st;
        if (lstat(runner.fileSystemRepresentation, &st) == 0) return YES;
    }
    return NO;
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
/// trailing slash. MinMacs itself, every copy of its binary such as the minmacs CLI that asked, this process's own
/// ancestors, which asked for this, and the git children MinMacs runs are left out. nil when none, or on main.
static NSString *ProcessNaming(NSString *worktree) {
    if (NSThread.isMainThread || !worktree.length) return nil;
    MMSample *s = [MMSenses.shared sampleNow];
    if (!s) return @"cannot verify: the processes could not be read";
    NSMutableSet<NSString *> *names = [NSMutableSet new];
    for (NSString *p in @[worktree.stringByStandardizingPath, RealOrSame(worktree)]) {
        if (!p.length) continue;
        [names addObject:p]; [names addObject:[p stringByAppendingString:@"/"]];
    }
    pid_t me = getpid(); uid_t uid = getuid();
    NSMutableSet<NSNumber *> *skip = [NSMutableSet setWithObject:@(me)];
    [skip addObjectsFromArray:[s ancestorsOf:me limit:40]];
    NSString *own = OwnExecutable();
    for (NSNumber *n in s.procs) {
        MMProc *p = s.procs[n];
        if (p.uid != uid || p.pid <= 1 || [skip containsObject:@(p.pid)]) continue;
        if (p.ppid == me && [p.name isEqualToString:@"git"]) continue;
        NSArray<NSString *> *args = [s argsOf:p.pid];
        if (args.count < 2) continue;
        if (own && [RealOrSame(args.firstObject) isEqualToString:own]) continue;
        for (NSUInteger i = 1; i < args.count; i++)
            if ([names containsObject:args[i]]) return [NSString stringWithFormat:@"%@, pid %d, names it", p.name ?: @"a process", p.pid];
    }
    return nil;
}

NSString *MMWorktreeUntouchable(NSString *worktree) {
    if (!worktree.length) return nil;
    NSString *real = RealOrSame(worktree);
    if (MMWorktreeInRunnerFolder(worktree) || MMWorktreeInRunnerFolder(real) || BesideRunnerFile(real))
        return @"it lies in a CI runner's work folder";
    NSString *named = ProcessNaming(worktree);
    return named ? [@"a running process uses it: " stringByAppendingString:named] : nil;
}

@interface MMWorktreeProof ()
@property (readwrite, copy) NSString *whyNot, *repo, *worktree, *head, *branch, *remote, *defaultBranch, *remoteTip;
@property (readwrite) BOOL fetched;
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

/// 2, 3 on the head read before, and 7, 8, 9: what holds without the remote. nil when all of it does.
static NSString *LocalWhyNot(MMWorktreeProof *p, NSArray<NSString *> *cacheNames) {
    NSString *wt = p.worktree, *out = nil;
    NSString *untouchable = MMWorktreeUntouchable(wt);
    if (untouchable) return untouchable;
    struct stat st;
    if (lstat([wt stringByAppendingPathComponent:@".gitmodules"].fileSystemRepresentation, &st) == 0)
        return @"it holds submodules, whose own commits this check does not read";
    if (GitOut(wt, @[@"rev-parse", @"--verify", @"--quiet", @"HEAD^{commit}"], MMGitEnvironment(), 30, &out) != 0 || !IsSha(out))
        return @"cannot verify: its HEAD could not be read";
    if (![out isEqualToString:p.head]) return @"its HEAD moved since it was checked";
    // Every untracked file, whatever status.showUntrackedFiles says, and the submodules' own changes.
    if (GitOut(wt, @[@"status", @"--porcelain=v1", @"--untracked-files=all", @"--ignore-submodules=none"], MMGitEnvironment(), 60, &out) != 0)
        return @"cannot verify: git status failed";
    if (out.length) {
        NSUInteger n = 0;
        for (NSString *l in [out componentsSeparatedByString:@"\n"]) if (l.length) n++;
        return [NSString stringWithFormat:@"%lu %@ not committed", (unsigned long)n, n == 1 ? @"file is" : @"files are"];
    }
    // A file marked assume-unchanged or skip-worktree hides its changes from git status, so its change is not proven
    // to be on main. ls-files -v tags such a file with a lowercase letter or S.
    if (GitOut(wt, @[@"ls-files", @"-v"], MMGitEnvironment(), 60, &out) != 0) return @"cannot verify: git could not list its files";
    for (NSString *l in [out componentsSeparatedByString:@"\n"]) {
        if (l.length < 2) continue;
        unichar tag = [l characterAtIndex:0];
        if ((tag >= 'a' && tag <= 'z') || tag == 'S') return @"a file in it is marked assume-unchanged or skip-worktree, which hides its changes";
    }
    NSArray<NSString *> *ignored = MMWorktreeIgnoredFiles(wt, cacheNames);
    if (!ignored) return @"cannot verify: git could not list the files it ignores";
    if (ignored.count) return [NSString stringWithFormat:@"it holds %lu ignored %@ that no tool rebuilds, such as %@", (unsigned long)ignored.count,
                               ignored.count == 1 ? @"file" : @"files", ignored.firstObject];
    // The stashes last. A stash lives in the repo, not the folder, and still a stash made here keeps a way back.
    if (GitOut(wt, @[@"stash", @"list", @"--format=%P%x09%gs"], MMGitEnvironment(), 30, &out) != 0)
        return @"cannot verify: git could not list the stashes";
    NSString *on = p.branch.length ? p.branch : @"(no branch)";
    for (NSString *line in [out componentsSeparatedByString:@"\n"]) {
        if (!line.length) continue;
        NSRange tab = [line rangeOfString:@"\t"];
        NSString *parents = tab.location == NSNotFound ? @"" : [line substringToIndex:tab.location];
        NSString *subject = tab.location == NSNotFound ? line : [line substringFromIndex:NSMaxRange(tab)];
        BOOL base = [[parents componentsSeparatedByString:@" "].firstObject isEqualToString:p.head];
        BOOL named = [subject hasPrefix:[NSString stringWithFormat:@"WIP on %@:", on]] || [subject hasPrefix:[NSString stringWithFormat:@"On %@:", on]];
        if (base || named) return @"it has a stash";
    }
    return nil;
}

MMWorktreeProof *MMWorktreeProveMerged(NSString *repo, NSString *worktree, NSString *head, NSString *keptWhy, NSArray<NSString *> *cacheNames) {
    MMWorktreeProof *p = [MMWorktreeProof new];
    p.repo = repo; p.worktree = worktree; p.remote = @"origin";
    if (keptWhy.length) return Refused(p, keptWhy);
    if (NSThread.isMainThread) return Refused(p, @"cannot verify on the main thread");
    if (!repo.length || !worktree.length || [RealOrSame(repo) isEqualToString:RealOrSame(worktree)]) return Refused(p, @"a main checkout is never deleted");
    NSString *out = nil;
    // 3. The head that was listed, read again.
    if (GitOut(worktree, @[@"rev-parse", @"--verify", @"--quiet", @"HEAD^{commit}"], MMGitEnvironment(), 30, &out) != 0 || !IsSha(out))
        return Refused(p, @"cannot verify: its HEAD could not be read");
    if (head.length && ![out isEqualToString:head]) return Refused(p, @"its HEAD moved since it was listed");
    p.head = out;
    if (GitOut(worktree, @[@"symbolic-ref", @"--quiet", @"HEAD"], MMGitEnvironment(), 30, &out) == 0 && [out hasPrefix:@"refs/heads/"])
        p.branch = [out substringFromIndex:11];
    // 4. The default branch on origin, as this repo last heard it.
    NSString *def = nil;
    if (GitOut(repo, @[@"symbolic-ref", @"--quiet", @"refs/remotes/origin/HEAD"], MMGitEnvironment(), 30, &out) == 0 && [out hasPrefix:@"refs/remotes/origin/"])
        def = [out substringFromIndex:20];
    for (NSString *name in @[@"main", @"master"]) {
        if (def.length) break;
        if (GitOut(repo, @[@"rev-parse", @"--verify", @"--quiet", [@"refs/remotes/origin/" stringByAppendingString:name]], MMGitEnvironment(), 30, &out) == 0) def = name;
    }
    if (!def.length) return Refused(p, @"its repo has no default branch on a remote named origin");
    p.defaultBranch = def;
    if ([p.branch isEqualToString:def]) return Refused(p, @"it holds the default branch itself");
    // 5. The tip of that branch on the remote, now.
    if (GitOut(repo, @[@"ls-remote", @"--exit-code", @"origin", [@"refs/heads/" stringByAppendingString:def]], NetEnvironment(), 30, &out) != 0)
        return Refused(p, [NSString stringWithFormat:@"cannot verify: the remote did not say where %@ is", def]);
    NSString *tip = nil;
    for (NSString *line in [out componentsSeparatedByString:@"\n"]) {
        NSArray *f = [line componentsSeparatedByString:@"\t"];
        if (f.count == 2 && [f[1] isEqualToString:[@"refs/heads/" stringByAppendingString:def]]) {
            if (tip) return Refused(p, @"cannot verify: the remote named its default branch twice");
            tip = f[0];
        }
    }
    if (!IsSha(tip)) return Refused(p, [NSString stringWithFormat:@"cannot verify: the remote did not say where %@ is", def]);
    p.remoteTip = tip;
    NSString *commit = [tip stringByAppendingString:@"^{commit}"];
    if (GitOut(repo, @[@"cat-file", @"-e", commit], MMGitEnvironment(), 30, NULL) != 0) {
        GitOut(repo, @[@"fetch", @"--quiet", @"--no-tags", @"--no-recurse-submodules", @"origin", def], NetEnvironment(), 120, NULL);
        p.fetched = YES;
        if (GitOut(repo, @[@"cat-file", @"-e", commit], MMGitEnvironment(), 30, NULL) != 0)
            return Refused(p, [NSString stringWithFormat:@"cannot verify: %@ on the remote could not be fetched", def]);
    }
    // 6. Every commit of it is on that branch: ancestry, and nothing weaker.
    int anc = GitOut(worktree, @[@"merge-base", @"--is-ancestor", p.head, tip], MMGitEnvironment(), 60, NULL);
    if (anc == 1) return Refused(p, [NSString stringWithFormat:@"its HEAD is not on %@ on the remote", def]);
    if (anc != 0) return Refused(p, @"cannot verify: git could not compare it with the remote");
    // 2, 7, 8 and 9.
    NSString *local = LocalWhyNot(p, cacheNames);
    return local ? Refused(p, local) : p;
}

NSString *MMWorktreeProofHolds(MMWorktreeProof *p, NSArray<NSString *> *cacheNames) {
    if (!p || p.whyNot) return p.whyNot ?: @"it was never proven";
    if (NSThread.isMainThread) return @"cannot verify on the main thread";
    int anc = GitOut(p.worktree, @[@"merge-base", @"--is-ancestor", p.head, p.remoteTip], MMGitEnvironment(), 60, NULL);
    if (anc != 0) return @"cannot verify: its HEAD is no longer on the remote's default branch";
    return LocalWhyNot(p, cacheNames);
}
