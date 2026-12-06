// Worktree removal, part of P52. See MMWorktreeAct.h. Ported from WFRemove and SaveIgnored in WorkForest's Forest.m.
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Know/MMGit.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Store/MMStore.h"
#import "Core/Know/MMPulls.h"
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
        BOOL folder = [raw hasSuffix:@"/"];
        NSString *rel = folder ? [raw substringToIndex:raw.length - 1] : raw;
        if (!rel.length) continue;
        // A cache is a whole folder git ignores, named as one. A file git lists alone is saved, even in a folder
        // named build: a keystore or a .env there is no cache.
        BOOL cache = [rel.lastPathComponent isEqualToString:@".DS_Store"] || (folder && [caches containsObject:rel.lastPathComponent]);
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

/// The proof's git: MMGitEnvironment, which allows no prompt, with replace refs and grafts off, so nothing makes a
/// commit look like an ancestor that the remote does not hold.
static NSDictionary *ProofEnvironment(void) {
    NSMutableDictionary *e = [MMGitEnvironment() mutableCopy];
    e[@"GIT_NO_REPLACE_OBJECTS"] = @"1";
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
    NSArray *all = [@[@"-C", dir, @"--no-pager", @"-c", @"core.fsmonitor=false", @"-c", @"core.untrackedCache=false"]
                    arrayByAddingObjectsFromArray:args];
    NSData *o = nil;
    MMRunResult r = MMRun(git, all, input, env, nil, timeout, &o, NULL);
    if (!r.didRun || r.timedOut) return -1;
    if (out) *out = [[[NSString alloc] initWithData:o ?: NSData.data encoding:NSUTF8StringEncoding] ?: @""
                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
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

static NSString *OwnExecutable(void) {
    static NSString *own; static dispatch_once_t once;
    dispatch_once(&once, ^{
        char buf[PATH_MAX]; uint32_t n = sizeof buf;
        if (_NSGetExecutablePath(buf, &n) == 0) own = RealOrSame(@(buf));
    });
    return own;
}

/// A process of this user, alive now, whose arguments name the folder itself, path or real path, with or without a
/// trailing slash, and with under YES also a path inside it. MinMacs itself, every copy of its binary such as the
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
@property (readwrite, copy) NSString *via, *mergeCommit, *forgeRepo;
@property (readwrite) NSInteger pullRequest;
@property (readwrite) BOOL fetched;
@end

@implementation MMWorktreeProof
static NSString *Short(NSString *sha) { return sha.length > 12 ? [sha substringToIndex:12] : sha ?: @"?"; }
- (BOOL)squashed { return [self.via isEqualToString:@"pull request"]; }
- (NSString *)words {
    if (self.squashed)
        return [NSString stringWithFormat:@"deleted permanently; the code is on %@ at %@, the merge of pull request #%ld at its head %@",
                self.defaultBranch ?: @"main", Short(self.mergeCommit), (long)self.pullRequest, Short(self.head)];
    return [NSString stringWithFormat:@"deleted permanently; the code is on %@ at %@", self.defaultBranch ?: @"main", Short(self.head)];
}
- (NSString *)fetchRef { return self.squashed ? [NSString stringWithFormat:@"refs/pull/%ld/head", (long)self.pullRequest] : nil; }
- (NSString *)recreate {
    NSString *add = [NSString stringWithFormat:@"git -C %@ worktree add %@ %@", self.repo ?: @"<repo>", self.worktree ?: @"<path>", self.head ?: @"<commit>"];
    // A squash merge leaves the head commit off main: the forge keeps it as the pull request's head.
    return self.squashed ? [NSString stringWithFormat:@"git -C %@ fetch origin %@ && %@", self.repo ?: @"<repo>", self.fetchRef, add] : add;
}
@end

static MMWorktreeProof *Refused(MMWorktreeProof *p, NSString *why) { p.whyNot = why; return p; }

/// The ignored files that are not caches: an entry is a cache only when git ignores the whole folder and that
/// folder's own name is a cache name, and no git repo sits in it or one level down, which could hold commits of its
/// own. A file listed alone, even inside a folder named build, is no cache. .DS_Store is Finder's. nil when git failed.
static NSArray<NSString *> *NotCaches(NSString *wt, NSArray<NSString *> *cacheNames) {
    NSString *out = nil;
    if (GitOut(wt, @[@"ls-files", @"--others", @"--ignored", @"--exclude-standard", @"--directory", @"--no-empty-directory"], 60, &out) != 0) return nil;
    NSSet *caches = [NSSet setWithArray:cacheNames ?: @[]];
    NSMutableArray *bad = [NSMutableArray new];
    for (NSString *line in Lines(out)) {
        BOOL folder = [line hasSuffix:@"/"];
        NSString *rel = folder ? [line substringToIndex:line.length - 1] : line;
        if (!folder && [rel.lastPathComponent isEqualToString:@".DS_Store"]) continue;
        BOOL cache = folder && [caches containsObject:rel.lastPathComponent];
        if (cache) {
            NSString *dir = [wt stringByAppendingPathComponent:rel];
            if (Exists([dir stringByAppendingPathComponent:@".git"])) cache = NO;
            for (NSString *kid in cache ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] : @[])
                if (Exists([[dir stringByAppendingPathComponent:kid] stringByAppendingPathComponent:@".git"])) { cache = NO; break; }
        }
        if (!cache) [bad addObject:rel];
    }
    return bad;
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
    // Squash-merged: the commits of the merged pull request are its head's, which the forge keeps.
    if ([p.via isEqualToString:@"pull request"]) [in appendFormat:@"^%@\n", p.head];
    if (GitRun(wt, @[@"rev-list", @"--count", @"--stdin"], ProofEnvironment(), [in dataUsingEncoding:NSUTF8StringEncoding], 60, &out) != 0)
        return @"cannot verify: git could not walk its reflog";
    if (out.integerValue != 0) return [NSString stringWithFormat:@"its reflog remembers %ld commit%@ not on %@ on the remote%@", (long)out.integerValue,
                                       out.integerValue == 1 ? @"" : @"s", p.defaultBranch, [p.via isEqualToString:@"pull request"] ? @" nor in its pull request" : @""];
    return nil;
}

/// git merge-tree of the tip and HEAD gives the tip's own tree: nothing of HEAD is missing from the tip.
static NSString *ContentWhyNot(MMWorktreeProof *p) {
    NSString *merged = nil, *tree = nil;
    int st = GitRun(p.worktree, @[@"-c", @"gc.auto=0", @"merge-tree", @"--write-tree", @"--no-messages", p.remoteTip, p.head], ProofEnvironment(), nil, 120, &merged);
    if (st == 1) return [NSString stringWithFormat:@"its changes conflict with %@ on the remote, so they are not all there", p.defaultBranch];
    if (st != 0 || !merged.length) return @"cannot verify: git could not merge it with the remote's tip";
    merged = [merged componentsSeparatedByString:@"\n"].firstObject;
    if (GitOut(p.worktree, @[@"rev-parse", [p.remoteTip stringByAppendingString:@"^{tree}"]], 30, &tree) != 0 || !IsSha(tree))
        return @"cannot verify: the tip's tree could not be read";
    return [merged isEqualToString:tree] ? nil : [NSString stringWithFormat:@"some of its changes are not in %@ on the remote", p.defaultBranch];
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
    // Its HEAD, or for a squash merge the merge commit of the pull request merged at exactly that HEAD, on the tip.
    BOOL squashed = [p.via isEqualToString:@"pull request"];
    int anc = GitOut(wt, @[@"merge-base", @"--is-ancestor", squashed ? p.mergeCommit : p.head, p.remoteTip], 60, NULL);
    if (anc == 1) return squashed ? [NSString stringWithFormat:@"the merge of pull request #%ld is not on %@ on the remote", (long)p.pullRequest, p.defaultBranch]
                                  : [NSString stringWithFormat:@"its HEAD is not on %@ on the remote", p.defaultBranch];
    if (anc != 0) return @"cannot verify: git could not compare it with the remote";
    if (squashed) { NSString *content = ContentWhyNot(p); if (content) return content; }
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
    // to be on main. ls-files -v tags such a file with a lowercase letter or S.
    if (GitOut(wt, @[@"ls-files", @"-v"], 60, &out) != 0) return @"cannot verify: git could not list its files";
    for (NSString *l in Lines(out)) {
        unichar tag = [l characterAtIndex:0];
        if ((tag >= 'a' && tag <= 'z') || tag == 'S') return @"a file in it is marked assume-unchanged or skip-worktree, which hides its changes";
    }
    NSArray<NSString *> *ignored = NotCaches(wt, cacheNames);
    if (!ignored) return @"cannot verify: git could not list the files it ignores";
    if (ignored.count) return [NSString stringWithFormat:@"it holds %lu ignored %@ that no tool rebuilds, such as %@", (unsigned long)ignored.count,
                               ignored.count == 1 ? @"file" : @"files", ignored.firstObject];
    NSString *state = GitStateWhyNot(p);
    if (state) return state;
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

/// origin's URL as the repo config writes it, before any insteadOf, as HOST/OWNER/NAME: what the forge is asked about,
/// so gh never answers for another remote, such as upstream of a fork. nil when it names no such repo.
static NSString *OriginRepo(NSString *repo) {
    NSString *url = nil;
    if (GitOut(repo, @[@"config", @"--get", @"remote.origin.url"], 30, &url) != 0 || !url.length) return nil;
    NSString *rest = nil;
    for (NSString *scheme in @[@"https://", @"http://", @"ssh://", @"git://"])
        if ([url hasPrefix:scheme]) rest = [url substringFromIndex:scheme.length];
    if (!rest) {
        // scp form: [user@]host:owner/name
        NSRange colon = [url rangeOfString:@":"];
        if (colon.location == NSNotFound || [url hasPrefix:@"/"] || [url hasPrefix:@"."]) return nil;
        rest = [[url substringToIndex:colon.location] stringByAppendingFormat:@"/%@", [url substringFromIndex:NSMaxRange(colon)]];
    }
    NSRange at = [rest rangeOfString:@"@"], slash = [rest rangeOfString:@"/"];
    if (at.location != NSNotFound && slash.location != NSNotFound && at.location < slash.location) rest = [rest substringFromIndex:NSMaxRange(at)];
    if ([rest hasSuffix:@"/"]) rest = [rest substringToIndex:rest.length - 1];
    if ([rest hasSuffix:@".git"]) rest = [rest substringToIndex:rest.length - 4];
    NSArray<NSString *> *parts = [rest componentsSeparatedByString:@"/"];
    if (parts.count != 3) return nil;
    NSString *host = [parts[0] componentsSeparatedByString:@":"].firstObject;   // a port is no part of the name
    for (NSString *x in @[host, parts[1], parts[2]]) if (!x.length || [x hasPrefix:@"-"] || [x hasPrefix:@"."]) return nil;
    return [NSString stringWithFormat:@"%@/%@/%@", host, parts[1], parts[2]];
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
    if (head.length && ![out isEqualToString:head]) return Refused(p, @"its HEAD moved since it was listed");
    p.head = out;
    if (GitOut(worktree, @[@"symbolic-ref", @"--quiet", @"HEAD"], 30, &out) == 0 && [out hasPrefix:@"refs/heads/"])
        p.branch = [out substringFromIndex:11];
    // A graft or a shallow history can make a commit look like an ancestor of one that does not hold it.
    NSString *common = nil;
    if (GitOut(worktree, @[@"rev-parse", @"--is-shallow-repository"], 30, &out) != 0 || ![out isEqualToString:@"false"])
        return Refused(p, @"its repo is shallow, or could not say whether it is");
    if (GitOut(worktree, @[@"rev-parse", @"--path-format=absolute", @"--git-common-dir"], 30, &common) != 0 || !common.length
        || Exists([common stringByAppendingPathComponent:@"info/grafts"]))
        return Refused(p, @"its repo has grafts, or its git folder could not be read");
    // The remote's default branch and its tip, both as the remote says them now.
    if (GitRun(repo, @[@"ls-remote", @"--symref", @"origin", @"HEAD"], NetEnvironment(), nil, 30, &out) != 0)
        return Refused(p, @"cannot verify: the remote origin did not answer");
    NSString *def = nil, *tip = nil;
    for (NSString *line in Lines(out)) {
        NSArray *f = [line componentsSeparatedByString:@"\t"];
        if (f.count != 2 || ![f[1] isEqualToString:@"HEAD"]) continue;
        if ([f[0] hasPrefix:@"ref: refs/heads/"]) def = [f[0] substringFromIndex:16];
        else if (IsSha(f[0])) tip = f[0];
    }
    if (!def.length || !IsSha(tip)) return Refused(p, @"cannot verify: the remote origin did not say its default branch");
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
    // Merged by ancestry, or squash-merged: then the forge must say a pull request into that branch was merged at
    // exactly this HEAD, and its merge commit must be on the tip. Anything less, or no answer, keeps a way back.
    int anc = GitOut(worktree, @[@"merge-base", @"--is-ancestor", p.head, tip], 60, NULL);
    if (anc != 0 && anc != 1) return Refused(p, @"cannot verify: git could not compare it with the remote");
    if (anc == 0) p.via = @"ancestry";
    else {
        NSString *notOn = [NSString stringWithFormat:@"its HEAD is not on %@ on the remote", def];
        if (!p.branch.length) return Refused(p, [notOn stringByAppendingString:@", and a detached HEAD has no pull request"]);
        NSString *forge = nil;
        p.forgeRepo = OriginRepo(repo);
        NSArray<NSDictionary *> *pulls = MMPullsMergedNow(worktree, p.branch, p.forgeRepo, &forge);
        if (!pulls) return Refused(p, [NSString stringWithFormat:@"%@, and no merged pull request could be read: %@", notOn, forge ?: @"no answer"]);
        NSDictionary *hit = nil;
        for (NSDictionary *x in pulls) {
            NSDictionary *mc = [x[@"mergeCommit"] isKindOfClass:NSDictionary.class] ? x[@"mergeCommit"] : nil;
            if ([x[@"state"] isEqual:@"MERGED"] && [x[@"headRefOid"] isEqual:p.head] && [x[@"baseRefName"] isEqual:def]
                && [x[@"number"] isKindOfClass:NSNumber.class] && [mc[@"oid"] isKindOfClass:NSString.class] && IsSha(mc[@"oid"])) { hit = x; break; }
        }
        if (!hit) return Refused(p, [notOn stringByAppendingFormat:@", and no pull request into %@ was merged at this HEAD", def]);
        p.via = @"pull request"; p.pullRequest = [hit[@"number"] integerValue]; p.mergeCommit = hit[@"mergeCommit"][@"oid"];
        if (GitOut(repo, @[@"cat-file", @"-e", [p.mergeCommit stringByAppendingString:@"^{commit}"]], 30, NULL) != 0)
            return Refused(p, [NSString stringWithFormat:@"the merge of pull request #%ld is not in the repo", (long)p.pullRequest]);
    }
    // The content itself, whatever the forge said: merging this HEAD into the tip must change nothing, so every
    // change of it is in the tip's tree now. A squash merge reverted since, or a forge's wrong word, fails here.
    if ([p.via isEqualToString:@"pull request"]) {
        NSString *why = ContentWhyNot(p);
        if (why) return Refused(p, why);
    }
    NSString *local = LocalWhyNot(p, cacheNames);
    return local ? Refused(p, local) : p;
}

NSString *MMWorktreeProofHolds(MMWorktreeProof *p, NSArray<NSString *> *cacheNames) {
    if (!p || p.whyNot) return p.whyNot ?: @"it was never proven";
    if (NSThread.isMainThread) return @"cannot verify on the main thread";
    return LocalWhyNot(p, cacheNames);
}

BOOL MMWorktreeDeleteProven(MMWorktreeProof *p, NSArray<NSString *> *cacheNames, BOOL *branchDeleted, NSString **error) {
    if (branchDeleted) *branchDeleted = NO;
    NSString *why = MMWorktreeProofHolds(p, cacheNames);
    if (why) { if (error) *error = why; return NO; }
    NSString *wt = p.worktree, *out = nil;
    NSString *aside = [wt.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                       [NSString stringWithFormat:@".%@.minmacs-deleting-%d", wt.lastPathComponent, getpid()]];
    if (Exists(aside)) { if (error) *error = [@"something is already at " stringByAppendingString:aside]; return NO; }
    // Set aside first, in one rename: nothing written to its path from here on lands in what git deletes.
    if (GitOut(p.repo, @[@"worktree", @"move", wt, aside], 60, &out) != 0) {
        if (error) *error = [@"git worktree move refused, and it is unchanged: " stringByAppendingString:out ?: @""];
        return NO;
    }
    MMWorktreeProof *moved = [MMWorktreeProof new];
    moved.repo = p.repo; moved.worktree = aside; moved.head = p.head; moved.branch = p.branch;
    moved.remote = p.remote; moved.defaultBranch = p.defaultBranch; moved.remoteTip = p.remoteTip;
    moved.via = p.via; moved.mergeCommit = p.mergeCommit; moved.pullRequest = p.pullRequest; moved.forgeRepo = p.forgeRepo;
    why = LocalWhyNot(moved, cacheNames);
    NSString *named = why ? nil : ProcessNaming(wt, YES);
    if (named) why = [@"a running process uses it: " stringByAppendingString:named];
    NSString *gone = nil;
    if (!why && GitOut(p.repo, @[@"worktree", @"remove", aside], 120, &gone) != 0) why = [@"git worktree remove refused: " stringByAppendingString:gone ?: @""];
    if (why) {
        BOOL back = !Exists(wt) && GitOut(p.repo, @[@"worktree", @"move", aside, wt], 60, NULL) == 0;
        if (error) *error = back ? why : [NSString stringWithFormat:@"%@. It waits at %@, since it could not go back", why, aside];
        return NO;
    }
    // Its branch, by the name the proof read and only while it still names the commit that was proven. -d alone.
    if (p.branch.length && GitOut(p.repo, @[@"rev-parse", @"--verify", @"--quiet", [@"refs/heads/" stringByAppendingString:p.branch]], 30, &out) == 0
        && [out isEqualToString:p.head])
        if (branchDeleted) *branchDeleted = GitOut(p.repo, @[@"branch", @"-d", p.branch], 30, NULL) == 0;
    return YES;
}
