// Worktree removal, part of P52. See MMWorktreeAct.h. Ported from WFRemove and SaveIgnored in WorkForest's Forest.m.
#import "Core/MMStabilization.h"
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Know/MMGit.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMNotice.h"
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <ctype.h>
#include <fcntl.h>
#include <fts.h>
#include <grp.h>
#include <membership.h>
#include <sys/acl.h>
#include <unistd.h>
#include <errno.h>

/// git through MMGitPath and MMRun, with MMGit's environment, as the undo engine runs it, so $MINMACS_GIT and a
/// test's git config apply here too. Returns git's status, or -1 when no git is installed, it would not start or ran too long.
static int Git(NSString *dir, NSArray<NSString *> *args, NSTimeInterval timeout, NSString **output) {
    NSString *git = MMGitPath();
    if (!git) { if (output) *output = @"no git is installed"; return -1; }
    NSData *o = nil, *x = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir, @"--no-pager"] arrayByAddingObjectsFromArray:args], nil, MMGitEnvironment(), nil,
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

BOOL MMWorktreePrune(NSString *repo, NSString **output) {
    if (!MMLegacyEffectsAllowed()) { if (output) *output = MMM0ReadOnlyReason; return NO; }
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

static NSDictionary *RecoveryEnvironment(void) {
    NSMutableDictionary *e = [MMGitEnvironment() mutableCopy];
    e[@"GIT_OPTIONAL_LOCKS"] = @"0";
    e[@"GIT_NO_REPLACE_OBJECTS"] = @"1";
    e[@"GIT_GRAFT_FILE"] = @"/dev/null";
    return e;
}

/// git's stdout alone, never its stderr, so a warning never reads as a change or a ref. -1 when git did not run.
/// No fsmonitor hook and no untracked cache answer for git status here: git looks at the files themselves.
static int GitRunWithStdin(NSString *dir, NSArray<NSString *> *args, NSDictionary *env, NSData *input, NSFileHandle *stdinFile,
                           NSTimeInterval timeout, NSString **out) {
    if (out) *out = nil;
    NSString *git = MMGitPath();
    if (!git || !dir.length) return -1;
    NSArray *all = [@[@"-C", dir, @"--no-pager", @"-c", @"core.fsmonitor=false", @"-c", @"core.untrackedCache=false", @"-c", @"core.quotePath=true",
                       @"-c", @"core.checkStat=default", @"-c", @"core.trustctime=true"]
                    arrayByAddingObjectsFromArray:args];
    NSData *o = nil, *errors = nil;
    MMRunResult r = stdinFile ? MMRunWithStdin(git, all, stdinFile, env, timeout, &o, &errors)
                             : MMRun(git, all, input, env, nil, timeout, &o, NULL);
    if (r.status < 0 || !r.inputComplete) return -1;
    if (stdinFile && r.status != 0) {
        // Mutating commands' errors are for local diagnostics only.
        if (out) *out = [[NSString alloc] initWithData:errors ?: NSData.data encoding:NSUTF8StringEncoding];
        return r.status;
    }
    NSString *text = [[NSString alloc] initWithData:o ?: NSData.data encoding:NSUTF8StringEncoding];
    // Output that does not read as UTF-8 is no answer: an empty string in its place would read as nothing found.
    if (!text && o.length) return -1;
    BOOL nulOutput = [args containsObject:@"-z"];
    if (nulOutput && o.length && ((const char *)o.bytes)[o.length - 1] != '\0') return -1;
    // Keep NUL-delimited paths and rev-list counts byte for byte.
    if (out) {
        if (nulOutput || ([args.firstObject isEqualToString:@"rev-list"] && [args containsObject:@"--count"])) *out = text ?: @"";
        else *out = [text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    return r.status;
}

static int GitRun(NSString *dir, NSArray<NSString *> *args, NSDictionary *env, NSData *input, NSTimeInterval timeout, NSString **out) {
    return GitRunWithStdin(dir, args, env, input, nil, timeout, out);
}

static int GitOut(NSString *dir, NSArray<NSString *> *args, NSTimeInterval timeout, NSString **out) {
    return GitRun(dir, args, RecoveryEnvironment(), nil, timeout, out);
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

/// A live process of this user that names the checkout itself. Exclude MinMacs and the process chain that asked.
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
            if ([names containsObject:args[i]])
                return [NSString stringWithFormat:@"%@, pid %d, names it", p.name ?: @"a process", p.pid];
    }
    return nil;
}

NSString *MMWorktreeUntouchable(NSString *worktree) {
    if (!worktree.length) return nil;
    NSString *real = RealOrSame(worktree);
    if (MMWorktreeInRunnerFolder(worktree) || MMWorktreeInRunnerFolder(real) || UnderRunnerFile(real))
        return @"it lies in a CI runner's work folder";
    NSString *named = ProcessNaming(worktree);
    return named ? [@"a running process uses it: " stringByAppendingString:named] : nil;
}

static NSString *ReflogTips(NSString *wt, NSString *branchRef, NSMutableOrderedSet<NSString *> *tips) {
    for (NSString *ref in branchRef ? @[@"HEAD", branchRef] : @[@"HEAD"]) {
        NSString *out = nil;
        if (GitOut(wt, @[@"log", @"-g", @"--format=%H", ref, @"--"], 60, &out) != 0)
            return @"cannot verify: git could not read its reflog";
        for (NSString *l in Lines(out)) {
            if (!IsSha(l)) return @"cannot verify: git returned an invalid reflog entry";
            [tips addObject:l];
        }
    }
    return nil;
}

static NSNumber *CountOutside(NSString *wt, NSOrderedSet<NSString *> *tips, NSString *base) {
    NSMutableString *in = [NSMutableString new];
    for (NSString *sha in tips) [in appendFormat:@"%@\n", sha];
    [in appendFormat:@"^%@\n", base];
    NSArray *args = @[@"rev-list", @"--count", @"--stdin", @"--not", @"--branches", @"--remotes", @"--tags"];
    NSString *out = nil;
    if (GitRun(wt, args, RecoveryEnvironment(), [in dataUsingEncoding:NSUTF8StringEncoding], 60, &out) != 0) return nil;
    return MMGitParseCount(out);
}

static NSString *Nul(void) { return [NSString stringWithFormat:@"%C", (unichar)0]; }

/// Git's comparisons may lose raw bytes with a clean filter or ident expansion.
static NSString *ConversionWhyNot(NSString *wt) {
    NSString *out = nil, *attrs = nil;
    if (GitOut(wt, @[@"ls-files", @"-z"], 60, &out) != 0) return @"cannot verify: git could not list its files";
    if (!out.length) return nil;
    NSArray *names = @[@"filter", @"ident"];
    if (GitRun(wt, [@[@"check-attr", @"-z", @"--stdin"] arrayByAddingObjectsFromArray:names], RecoveryEnvironment(),
               [out dataUsingEncoding:NSUTF8StringEncoding], 60, &attrs) != 0)
        return @"cannot verify: git could not read its attributes";
    NSArray *paths = [out componentsSeparatedByString:Nul()], *fields = [attrs componentsSeparatedByString:Nul()];
    if (fields.count != 3 * names.count * (paths.count - 1) + 1) return @"cannot verify: git returned incomplete attributes";
    for (NSUInteger i = 0; i < paths.count - 1; i++) {
        for (NSUInteger j = 0; j < names.count; j++) {
            NSUInteger k = 3 * (i * names.count + j);
            NSString *path = fields[k], *attr = fields[k + 1], *value = fields[k + 2];
            if (!path.length || ![path isEqualToString:paths[i]] || ![attr isEqualToString:names[j]] || !value.length)
                return @"cannot verify: git returned invalid attributes";
            if ([value isEqualToString:@"unspecified"] || [value isEqualToString:@"unset"]) continue;
            return j == 0 ? [NSString stringWithFormat:@"%@ passes through the %@ filter, so git status does not see the file itself", path, value]
                          : [NSString stringWithFormat:@"%@ uses ident, so git status does not see the file itself", path];
        }
    }
    return nil;
}

static NSString *OperationWhyNot(NSString *wt) {
    NSString *gd = nil;
    if (GitOut(wt, @[@"rev-parse", @"--absolute-git-dir"], 30, &gd) != 0 || !gd.isAbsolutePath)
        return @"cannot verify: its git folder could not be read";
    for (NSString *name in @[@"rebase-merge", @"rebase-apply", @"MERGE_HEAD", @"MERGE_AUTOSTASH", @"CHERRY_PICK_HEAD",
                              @"REVERT_HEAD", @"BISECT_LOG", @"sequencer"]) {
        struct stat st;
        if (lstat([gd stringByAppendingPathComponent:name].fileSystemRepresentation, &st) == 0)
            return [NSString stringWithFormat:@"a git operation is in progress in it, %@", name];
        if (errno != ENOENT) return @"cannot verify: its git operation state could not be read";
    }
    return nil;
}

static NSString *FilesWhyNot(NSString *wt) {
    NSString *out = nil;
    if (GitOut(wt, @[@"status", @"--porcelain=v1", @"--untracked-files=all", @"--ignore-submodules=none"], 60, &out) != 0)
        return @"cannot verify: git status failed";
    if (out.length) {
        NSUInteger n = Lines(out).count;
        return [NSString stringWithFormat:@"%lu %@ not committed", (unsigned long)n, n == 1 ? @"file is" : @"files are"];
    }
    int diff = GitOut(wt, @[@"diff", @"--quiet", @"--no-ext-diff", @"HEAD", @"--"], 60, NULL);
    if (diff == 1) return @"its files differ from its HEAD";
    if (diff != 0) return @"cannot verify: git diff failed";
    return MMWorktreeHidesChanges(wt) ?: MMWorktreeNestedRepo(wt) ?: ConversionWhyNot(wt);
}

static NSArray<NSString *> *WorktreeRefPrefixes(void) { return @[@"refs/worktree", @"refs/bisect", @"refs/rewritten"]; }

static NSString *RecoverableWhyNot(NSString *wt, NSDictionary *snapshot) {
    NSString *why = OperationWhyNot(wt) ?: FilesWhyNot(wt);
    if (why) return why;
    NSString *head = nil, *branchRef = nil, *refs = nil;
    if (GitOut(wt, @[@"rev-parse", @"--verify", @"HEAD^{commit}"], 30, &head) != 0 || !IsSha(head))
        return @"cannot verify: its HEAD could not be read";
    if (![head isEqualToString:MMRecordString(snapshot, @"head")]) return @"its HEAD moved since recovery was saved";
    int branchStatus = GitOut(wt, @[@"symbolic-ref", @"--quiet", @"HEAD"], 30, &branchRef);
    if (branchStatus != 1 && (branchStatus != 0 || ![branchRef hasPrefix:@"refs/heads/"] || branchRef.length <= 11))
        return @"cannot verify: its branch could not be read";
    NSMutableOrderedSet<NSString *> *tips = [NSMutableOrderedSet new];
    NSString *branch = branchStatus == 0 ? [branchRef substringFromIndex:11] : @"";
    if (![branch isEqualToString:MMRecordString(snapshot, @"branch") ?: @""])
        return @"its branch changed since recovery was saved";
    // The shared branch and its reflog stay. Only the linked checkout's private Git state disappears.
    why = ReflogTips(wt, nil, tips);
    if (why) return why;
    if (GitOut(wt, [@[@"for-each-ref", @"--format=%(objectname)"] arrayByAddingObjectsFromArray:WorktreeRefPrefixes()], 30, &refs) != 0)
        return @"cannot verify: git could not list its refs";
    for (NSString *sha in Lines(refs)) {
        if (!IsSha(sha)) return @"cannot verify: git returned an invalid ref";
        [tips addObject:sha];
    }
    NSNumber *count = CountOutside(wt, tips, head);
    if (!count) return @"cannot verify: git could not walk its reflog and refs";
    return count.unsignedLongLongValue ? @"its reflog or worktree refs hold commits the recovery bundle would miss" : nil;
}

/// The tracked files whose on-disk inodes can still receive a write after the last Git status.
static NSArray<NSString *> *TrackedRegularFiles(NSString *wt) {
    NSString *out = nil;
    if (GitOut(wt, @[@"ls-files", @"-z"], 60, &out) != 0) return nil;
    NSMutableArray *paths = [NSMutableArray new];
    for (NSString *rel in [out componentsSeparatedByString:Nul()]) {
        if (!rel.length) continue;
        if (rel.isAbsolutePath || [rel.pathComponents containsObject:@".."]) return nil;
        struct stat st;
        if (lstat([wt stringByAppendingPathComponent:rel].fileSystemRepresentation, &st) != 0) {
            if (errno == ENOENT) continue;  // sparse checkout
            return nil;
        }
        if (S_ISREG(st.st_mode)) [paths addObject:rel];
    }
    return paths;
}

static NSString *CommonGitDir(NSString *path) {
    NSString *dir = nil;
    if (GitOut(path, @[@"rev-parse", @"--path-format=absolute", @"--git-common-dir"], 30, &dir) != 0) return nil;
    return MMRemovalRealPath(dir);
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

NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path);                       // MMGitFacts.m
NSString *MMGitIdentityOf(NSString *path, NSDictionary<NSString *, NSString *> *dirs);   // MMGitFacts.m

/// Issue #318, step 5: why the checkout at wt is not the one the fresh read answered for, identity, or nil. Read now
/// with stat, as MMGitIdentityOf reads it: the folder, its .git, its git dir and its common dir by dev:ino, and the
/// back-pointer. A .git replaced, an admin dir pruned and added again, or a root link pointed elsewhere since that read
/// is another checkout under the same text, and is kept. moved: wt is the folder git worktree move set aside, whose
/// .git git wrote again, so the .git entry is not compared; the rest must hold. folder and admin, when given, are the
/// folder and git dir the caller holds by inode, so what git runs on next is the checkout compared here.
static NSString *IdentityWhyNot(NSString *wt, NSString *identity, BOOL moved, const struct stat *folder, const struct stat *admin) {
    NSArray<NSString *> *want = [identity componentsSeparatedByString:@" "];
    if (!identity.length || want.count != 4) return @"cannot verify: which checkout its git facts were read for is not known";
    NSString *read = MMGitIdentityOf(wt, MMGitDirsOf(wt));
    NSArray<NSString *> *now = [read componentsSeparatedByString:@" "];
    if (!read || now.count != 4) return @"cannot verify: which checkout and git dir it is could not be read now";
    BOOL same = moved ? [now[0] isEqualToString:want[0]] && [now[2] isEqualToString:want[2]] && [now[3] isEqualToString:want[3]]
                      : [read isEqualToString:identity];
    if (same && folder) same = [want[0] isEqualToString:[NSString stringWithFormat:@"%lld:%llu", (long long)folder->st_dev, (unsigned long long)folder->st_ino]];
    if (same && admin) same = [want[2] isEqualToString:[NSString stringWithFormat:@"%lld:%llu", (long long)admin->st_dev, (unsigned long long)admin->st_ino]];
    return same ? nil : @"cannot verify: it is not the checkout its git facts were read for";
}

static const acl_permset_mask_t kGuardPermissions = ACL_ADD_FILE | ACL_ADD_SUBDIRECTORY;

static BOOL IsGuardEntry(acl_entry_t entry, const uuid_t id) {
    acl_tag_t tag;
    acl_permset_mask_t mask;
    if (acl_get_tag_type(entry, &tag) != 0 || tag != ACL_EXTENDED_DENY ||
        acl_get_permset_mask_np(entry, &mask) != 0 || mask != kGuardPermissions) return NO;
    void *qualifier = acl_get_qualifier(entry);
    BOOL match = qualifier && memcmp(qualifier, id, sizeof(uuid_t)) == 0;
    if (qualifier) acl_free(qualifier);
    return match;
}

static BOOL PrependGuardEntry(acl_t *acl, const uuid_t id) {
    acl_entry_t entry;
    return acl_create_entry_np(acl, &entry, 0) == 0 && acl_set_tag_type(entry, ACL_EXTENDED_DENY) == 0 &&
           acl_set_qualifier(entry, id) == 0 && acl_set_permset_mask_np(entry, kGuardPermissions) == 0;
}

// A directory ACL can deny new entries, including renames into it and writes via an already open dirfd,
// while still letting Git unlink existing entries. An adjacent deny for an unassigned UUID tags this operation's
// entry. Both are installed in one write, so restart can identify and remove just its own ACL entries.
static BOOL WorktreeWriteGuard(FTSENT *dir, const uuid_t everyone, const uuid_t marker, BOOL install) {
    int fd = open(dir->fts_accpath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return NO;
    struct stat now;
    BOOL ok = fstat(fd, &now) == 0 && now.st_dev == dir->fts_statp->st_dev && now.st_ino == dir->fts_statp->st_ino;
    acl_t acl = ok ? acl_get_fd_np(fd, ACL_TYPE_EXTENDED) : NULL;
    if (ok && !acl && errno == ENOENT && install) acl = acl_init(2);
    if (ok && install) {
        ok = acl && PrependGuardEntry(&acl, marker) && PrependGuardEntry(&acl, everyone) &&
             acl_set_fd_np(fd, acl, ACL_TYPE_EXTENDED) == 0;
    } else if (ok && acl) {
        acl_entry_t entry, previous = NULL;
        for (int which = ACL_FIRST_ENTRY; acl_get_entry(acl, which, &entry) == 0; which = ACL_NEXT_ENTRY) {
            if (IsGuardEntry(entry, marker)) {
                ok = previous && IsGuardEntry(previous, everyone) && acl_delete_entry(acl, entry) == 0 &&
                     acl_delete_entry(acl, previous) == 0 && acl_set_fd_np(fd, acl, ACL_TYPE_EXTENDED) == 0;
                break;
            }
            previous = entry;
        }
    } else if (ok) ok = errno == ENOENT;
    if (acl) acl_free(acl);
    close(fd);
    return ok;
}

static BOOL WalkWorktree(NSString *path, const struct stat *original, BOOL postorder, BOOL (^check)(FTSENT *)) {
    char *paths[] = {(char *)path.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return NO;
    BOOL ok = NO;
    NSUInteger count = 0;
    for (;;) {
        errno = 0;
        FTSENT *entry = fts_read(fts);
        if (!entry) { ok = errno == 0 && count > 0; break; }
        if (entry->fts_info == FTS_DP && !postorder) continue;
        if ((entry->fts_info != FTS_DP && ++count > kWalkLimit) || entry->fts_info == FTS_ERR || entry->fts_info == FTS_DNR ||
            entry->fts_info == FTS_NS || entry->fts_info == FTS_DC ||
            entry->fts_statp->st_dev != original->st_dev ||
            (entry->fts_level == 0 && (!S_ISDIR(entry->fts_statp->st_mode) || entry->fts_statp->st_ino != original->st_ino)) ||
            (!(postorder && entry->fts_info == FTS_D) && !check(entry))) break;
    }
    fts_close(fts);
    return ok;
}

// Guard each directory before reading its children. Once the whole tree is guarded, the ignored-file check
// covers every entry a writer could have added before its directory was guarded.
static BOOL GuardWorktree(NSString *path, const struct stat *original, const uuid_t everyone, const uuid_t marker, BOOL gitDir) {
    const unsigned char *group = everyone, *tag = marker;
    return WalkWorktree(path, original, NO, ^BOOL(FTSENT *entry) {
        // After the parent is sealed, a Git transaction that already opened a lock must finish or leave that lock.
        // Git cannot create a new lock in the sealed tree. Never traverse a Git state link to an unguarded location.
        if (gitDir && (entry->fts_info == FTS_SL || entry->fts_info == FTS_SLNONE || (entry->fts_statp->st_nlink > 1 && entry->fts_info == FTS_F) ||
                       [@(entry->fts_name) hasSuffix:@".lock"])) return NO;
        return entry->fts_info != FTS_D || WorktreeWriteGuard(entry, group, tag, YES);
    });
}

static BOOL ClearWorktreeGuard(NSString *path, const struct stat *original, const uuid_t everyone, const uuid_t marker) {
    const unsigned char *group = everyone, *tag = marker;
    __block BOOL ok = YES;
    // Unseal children first while their parents still deny new entries.
    BOOL walked = WalkWorktree(path, original, YES, ^BOOL(FTSENT *entry) {
        if (entry->fts_info == FTS_DP && !WorktreeWriteGuard(entry, group, tag, NO)) ok = NO;
        return YES;
    });
    return walked && ok;
}

// Git can remove the administrative directory even after a partial checkout deletion. Ask the kernel whether
// each entry can be deleted under the installed guard, including parent permissions, ACLs and file flags.
static BOOL WorktreeEntriesRemovable(NSString *path, const struct stat *original) {
    return WalkWorktree(path, original, NO, ^BOOL(FTSENT *entry) {
        return !(entry->fts_statp->st_flags & SF_NOUNLINK) &&
               faccessat(AT_FDCWD, entry->fts_path, _DELETE_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0;
    });
}

static NSString *ExistingPrefixPath(NSString *path) {
    NSString *real = MMRemovalRealPath(path);
    if (real || [path isEqualToString:@"/"]) return real ?: path;
    return [ExistingPrefixPath(path.stringByDeletingLastPathComponent) stringByAppendingPathComponent:path.lastPathComponent];
}

static NSString *LinkTarget(NSData *data, NSString *link, NSString *prefix) {
    NSString *target = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    target = [target stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    if (prefix.length) {
        if (![target hasPrefix:prefix]) return nil;
        target = [target substringFromIndex:prefix.length];
    }
    if (!target.length) return nil;
    if (!target.isAbsolutePath) target = [link.stringByDeletingLastPathComponent stringByAppendingPathComponent:target];
    target = target.stringByStandardizingPath;
    // The leaf may be absent by now. Resolve its parent to compare both spellings of a path such as /var and /private/var.
    return [ExistingPrefixPath(target.stringByDeletingLastPathComponent) stringByAppendingPathComponent:target.lastPathComponent];
}

// Restore only links from this move. A restart between the rename and either link write can repeat this safely.
static BOOL RestoreWorktreeLink(NSString *path, NSData *saved, NSString *prefix, NSString *movedTarget) {
    int why = 0;
    NSData *current = MMReadOwnPlain(path, PATH_MAX + 16, &why);
    if ([current isEqualToData:saved]) return YES;
    if (current ? ![LinkTarget(current, path, prefix) isEqualToString:movedTarget] : why != ENOENT) return NO;
    return [saved writeToFile:path options:NSDataWritingAtomic error:nil] &&
           [MMReadOwnPlain(path, PATH_MAX + 16, NULL) isEqualToData:saved];
}

static NSString *WorktreeStagingPath(NSString *wt, NSString *rid) {
    return [wt.stringByDeletingLastPathComponent stringByAppendingPathComponent:
            [NSString stringWithFormat:@".%@.minmacs-deleting-%@", wt.lastPathComponent, rid]];
}

static NSFileHandle *WorktreeStagingLock(void) {
    NSString *path = [MMExpertDir(@"core") stringByAppendingPathComponent:@"worktree-delete.lock"];
    int fd = MMLockStoreFile(path, YES);
    return fd < 0 ? nil : [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
}

static BOOL EveryoneUUID(uuid_t everyone) {
    const struct group *group = getgrnam("everyone");
    return group && mbr_gid_to_uuid(group->gr_gid, everyone) == 0;
}

static BOOL RecordedDirectory(NSString *path, NSDictionary *identity, struct stat *st) {
    return path.length && lstat(path.fileSystemRepresentation, st) == 0 && S_ISDIR(st->st_mode) &&
           MMFileIsEntry(path, identity) == 1;
}

static BOOL PathAbsent(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) != 0 && errno == ENOENT;
}

static NSString *const kWorktreeStaging = @"worktreeDeleteInFlight";
static NSString *const kInterruptedAdmin = @"interruptedAdmin";   // MMRemovalWaiting.m reads it by this name

static BOOL WriteStaging(MMUndoRecord *record, NSDictionary *staging) {
    [MMUndo.shared note:record payload:@{kWorktreeStaging: staging ?: NSNull.null}];
    MMUndoRecord *written = [MMUndo.shared record:record.rid];
    return written && written.state == record.state && [written.payload isEqualToDictionary:record.payload];
}

// Only the recorded directories and links are touched. Returns nil once everything has been put back.
// The one other settled outcome is a Git removal that finished before the action could record it.
static NSString *SettleWorktree(MMUndoRecord *record, BOOL *deleted) {
    if (deleted) *deleted = NO;
    NSDictionary *stage = MMRecordDict(record.payload, kWorktreeStaging);
    NSDictionary *tree = MMRecordDict(record.payload, @"bundle") ?: MMRecordDict(record.payload, @"worktree");
    NSString *wt = MMRecordString(tree, @"worktree"), *aside = MMRecordString(stage, @"aside");
    NSString *gitDir = MMRecordString(stage, @"gitDir");
    NSArray *paths = MMRecordStrings(record.payload, @"asked");
    NSString *dotGit = [wt stringByAppendingPathComponent:@".git"], *backlink = [gitDir stringByAppendingPathComponent:@"gitdir"];
    NSData *savedGit = [[NSData alloc] initWithBase64EncodedString:MMRecordString(stage, @"dotGit") ?: @"" options:0];
    NSData *savedBacklink = [[NSData alloc] initWithBase64EncodedString:MMRecordString(stage, @"backlink") ?: @"" options:0];
    NSUUID *tag = [[NSUUID alloc] initWithUUIDString:MMRecordString(stage, @"guard") ?: @""];
    if (!wt.isAbsolutePath || !gitDir.isAbsolutePath || ![aside isEqualToString:WorktreeStagingPath(wt, record.rid)] ||
        ![paths containsObject:wt] || ![paths containsObject:aside] || !tag ||
        ![gitDir.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"worktrees"] ||
        ![LinkTarget(savedGit, dotGit, @"gitdir: ") isEqualToString:gitDir] ||
        ![LinkTarget(savedBacklink, backlink, nil) isEqualToString:ExistingPrefixPath(dotGit)]) {
        return @"the interrupted worktree move could not be verified";
    }
    struct stat parent, common, original, admin;
    if (!RecordedDirectory(MMRemovalRealPath(wt.stringByDeletingLastPathComponent), MMRecordDict(stage, @"parent"), &parent) ||
        !RecordedDirectory(gitDir.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent, MMRecordDict(stage, @"common"), &common))
        return @"the folders holding the interrupted worktree move could not be verified";

    NSDictionary *identity = MMRecordDict(stage, @"checkout");
    BOOL atHome = RecordedDirectory(wt, identity, &original);
    BOOL moved = !atHome && RecordedDirectory(aside, identity, &original);
    BOOL sameGitDir = RecordedDirectory(gitDir, MMRecordDict(stage, @"admin"), &admin);
    if (!atHome && !moved && PathAbsent(wt) && PathAbsent(aside) && MMRecordFlag(stage, @"removing")) {
        // Git removes the checkout before its admin directory. Preserve a surviving admin directory outside
        // Git's worktrees list so it cannot hold the name of a restored checkout. A different inode is left alone.
        if (sameGitDir) {
            uuid_t everyone, marker;
            [tag getUUIDBytes:marker];
            NSString *savedAdmin = [gitDir.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent
                                    stringByAppendingPathComponent:[@".minmacs-interrupted-" stringByAppendingString:record.rid]];
            if (!EveryoneUUID(everyone) || !ClearWorktreeGuard(gitDir, &admin, everyone, marker) ||
                !SameDirectory(gitDir, &admin) ||
                renamex_np(gitDir.fileSystemRepresentation, savedAdmin.fileSystemRepresentation, RENAME_EXCL) != 0)
                NSLog(@"MinMacs: the interrupted worktree removal left Git metadata at %@", gitDir);
            // The record names where it went, so `minmacs removal --waiting` lists it, issue #305. MinMacs never
            // deletes it: it lies in the person's repository.
            else [MMUndo.shared note:record payload:@{kInterruptedAdmin: @{@"at": savedAdmin, @"from": gitDir}}];
        }
        if (deleted) *deleted = YES;
        return nil;
    }
    NSString *location = atHome ? wt : moved ? aside : nil;
    uuid_t everyone, marker;
    [tag getUUIDBytes:marker];
    if (!EveryoneUUID(everyone)) return @"its folder permissions could not be verified";
    BOOL gitClear = !sameGitDir || ClearWorktreeGuard(gitDir, &admin, everyone, marker);
    BOOL worktreeClear = !location || ClearWorktreeGuard(RealOrSame(location), &original, everyone, marker);
    if (!gitClear || !worktreeClear) return @"its folder permissions could not be verified";
    if (!location) return @"the original worktree folder could not be located";
    if (moved && renamex_np(aside.fileSystemRepresentation, wt.fileSystemRepresentation, RENAME_EXCL) != 0)
        return [NSString stringWithFormat:@"It waits at %@, since it could not go back", aside];
    NSString *movedDotGit = ExistingPrefixPath([aside stringByAppendingPathComponent:@".git"]);
    if (!sameGitDir || !RestoreWorktreeLink(dotGit, savedGit, @"gitdir: ", gitDir) ||
        !RestoreWorktreeLink(backlink, savedBacklink, nil, movedDotGit))
        return @"its folder is at the original path, but its git links could not be verified";
    return nil;
}

NSInteger MMWorktreeRecoverStagedDeletes(void) {
    if (!MMLegacyEffectsAllowed()) return 0;
    __attribute__((objc_precise_lifetime)) NSFileHandle *lock = WorktreeStagingLock();
    if (!lock) return 0;
    NSInteger settled = 0;
    for (MMLogEntry *entry in [MMLog.shared latest:@"undo" holding:kWorktreeStaging]) @autoreleasepool {
        MMUndoRecord *record = [MMUndoRecord fromBody:entry.body hasParts:NO];
        if (!MMRecordDict(record.payload, kWorktreeStaging) || record.damage ||
            ![record.expert isEqualToString:@"workforest"] || ![record.kind isEqualToString:@"remove"] ||
            (record.state != MMUndoPending && record.state != MMUndoFailed)) continue;
        BOOL deleted = NO;
        NSString *why = SettleWorktree(record, &deleted);
        if (why) {
            NSString *public = @"The worktree could not be put back automatically. Its original location should be checked.";
            if (![record.error isEqualToString:public]) {
                NSLog(@"MinMacs: interrupted worktree removal %@: %@", record.rid, why);
                [MMUndo.shared finish:record ok:NO freed:0 error:public];
                MMNotice(@"workforest", @"An interrupted worktree removal needs attention", public);
            }
            continue;
        }
        if (deleted) {
            MMRemovalDone(record, nil);
            MMRemovalDone(record, @"ignored");
        }
        [MMUndo.shared finish:record ok:deleted freed:0 error:deleted ? nil : @"MinMacs stopped during removal and put the worktree back"];
        WriteStaging(record, nil);
        settled++;
    }
    return settled;
}

static NSString *SaveIgnoredFiles(NSString *staged, NSString *original, NSArray<NSString *> *cacheNames, MMUndoRecord *record) {
    NSString *why = nil;
    NSArray<NSString *> *files = MMWorktreeIgnoredFilesWhy(staged, cacheNames, &why);
    if (!files) return [@"its ignored files could not all be checked: " stringByAppendingString:why ?: @"git failed"];
    if (!files.count) return nil;
    if (![MMUndo.shared recover:files from:staged restoreTo:original record:record error:&why])
        return [@"its ignored files could not be saved: " stringByAppendingString:why ?: @""];
    return MMRecordStrings(MMRecordDict(record.payload, @"recovery"), @"skipped").count
        ? @"an ignored file could not be saved, so the worktree stays" : nil;
}

static NSString *SaveRecoverableFiles(NSString *staged, NSString *original, NSArray<NSString *> *cacheNames, MMUndoRecord *record) {
    NSArray<NSString *> *tracked = TrackedRegularFiles(staged);
    if (!tracked || ![MMUndo.shared linkTracked:tracked from:staged record:record])
        return @"its tracked files could not be held for recovery, so the worktree stays";
    return SaveIgnoredFiles(staged, original, cacheNames, record);
}

/// When checkout and recovery are on different volumes, Git and the ignored-file copy are the way back.
static BOOL RemoveAcrossVolumes(NSString *repo, NSString *wt, NSString *identity, NSArray<NSString *> *cacheNames,
                                MMUndoRecord *record, NSDictionary *snapshot, NSFileHandle *lock, NSString **error) {
    MMRemovalAsk(record, @[wt]);
    NSString *why = WallWhyNot(wt, record);
    // The depth limit is for MinMacs staging. A linked checkout near the top of an external volume still
    // uses Git's registered-worktree removal, as before, with the other path protections intact.
    if ([why isEqualToString:@"it is too near the top of its volume"]) why = nil;
    if (why) why = [@"the removal wall refuses it: " stringByAppendingString:why];
    if (!why) why = SaveIgnoredFiles(wt, wt, cacheNames, record);
    if (!why) why = RecoverableWhyNot(wt, snapshot) ?: MMWorktreeUntouchable(wt);
    if (!why && !WriteStaging(record, nil)) why = @"the undo record could not be written";
    // Issue #318, step 5: right before git runs, the checkout is still the one the fresh read answered for.
    if (!why) why = IdentityWhyNot(wt, identity, NO, NULL, NULL);
    if (!why) {
        NSString *out = nil;
        if (GitRunWithStdin(repo, @[@"worktree", @"remove", wt], RecoveryEnvironment(), nil, lock, 120, &out) != 0) {
            NSLog(@"MinMacs: external worktree removal at %@: %@", wt, out);
            why = @"git worktree remove refused";
        } else if (!PathAbsent(wt)) why = @"git did not remove the whole worktree";
    }
    if (error) *error = why;
    return !why;
}

static BOOL RemoveStaged(NSString *repo, NSString *wt, NSString *identity, NSArray<NSString *> *cacheNames, MMUndoRecord *record,
                         NSString **diagnostic) {
    NSDictionary *snapshot = MMRecordDict(record.payload, @"bundle") ?: MMRecordDict(record.payload, @"worktree");
    NSString *why = RecoverableWhyNot(wt, snapshot);
    if (why) { if (diagnostic) *diagnostic = why; return NO; }
    NSString *out = nil;
    if (!record || record.state != MMUndoPending) {
        if (diagnostic) *diagnostic = @"there is no pending record to write first";
        return NO;
    }
    // The lock goes to each mutating Git child as stdin. If MinMacs stops, startup waits for that child to exit
    // before touching the move. The child inherits the locked file description, with no unlock on the parent's exit.
    __attribute__((objc_precise_lifetime)) NSFileHandle *lock = WorktreeStagingLock();
    if (!lock) { if (diagnostic) *diagnostic = @"the staging lock could not be opened"; return NO; }
    struct stat original, recoveryVolume, gitDirectory;
    if (lstat(wt.fileSystemRepresentation, &original) != 0 || !S_ISDIR(original.st_mode) ||
        stat(MMExpertDir(@"workforest").fileSystemRepresentation, &recoveryVolume) != 0) {
        if (diagnostic) *diagnostic = @"the worktree or recovery folder could not be identified";
        return NO;
    }
    if (original.st_dev != recoveryVolume.st_dev)
        return RemoveAcrossVolumes(repo, wt, identity, cacheNames, record, snapshot, lock, diagnostic);
    NSString *aside = WorktreeStagingPath(wt, record.rid);
    MMRemovalAsk(record, @[wt, aside]);
    NSString *wall = WallWhyNot(wt, record);
    if (wall) { if (diagnostic) *diagnostic = [@"the removal wall refuses it: " stringByAppendingString:wall]; return NO; }
    if (!PathAbsent(aside)) { if (diagnostic) *diagnostic = @"the temporary worktree path is unavailable"; return NO; }

    // Git renames first, then writes the links. Record their previous contents and the directory identities
    // before Git runs, so either a refusal or a restart can use the same rollback.
    NSString *gitDir = nil;
    if (GitOut(wt, @[@"rev-parse", @"--absolute-git-dir"], 30, &gitDir) != 0 || !gitDir.isAbsolutePath) {
        if (diagnostic) *diagnostic = @"its git folder could not be read";
        return NO;
    }
    gitDir = MMRemovalRealPath(gitDir);
    NSString *common = CommonGitDir(repo);
    NSString *gitParent = gitDir.stringByDeletingLastPathComponent;
    NSString *parent = MMRemovalRealPath(wt.stringByDeletingLastPathComponent);
    NSString *dotGit = [wt stringByAppendingPathComponent:@".git"];
    NSString *backlink = [gitDir stringByAppendingPathComponent:@"gitdir"];
    NSData *savedGit = MMReadOwnPlain(dotGit, PATH_MAX + 16, NULL);
    NSData *savedBacklink = MMReadOwnPlain(backlink, PATH_MAX + 16, NULL);
    if (!common || ![gitParent isEqualToString:[common stringByAppendingPathComponent:@"worktrees"]] ||
        ![LinkTarget(savedGit, dotGit, @"gitdir: ") isEqualToString:gitDir] ||
        ![LinkTarget(savedBacklink, backlink, nil) isEqualToString:ExistingPrefixPath(dotGit)] ||
        lstat(gitDir.fileSystemRepresentation, &gitDirectory) != 0 || !S_ISDIR(gitDirectory.st_mode)) {
        if (diagnostic) *diagnostic = @"its git links could not be verified";
        return NO;
    }
    // Issue #318, step 5: the checkout is the one the fresh read answered for, and the folder and git dir held here by
    // inode are its own. Checked here before anything is written, again right before git worktree move, and once more
    // right before git worktree remove.
    NSString *changed = IdentityWhyNot(wt, identity, NO, &original, &gitDirectory);
    if (changed) { if (diagnostic) *diagnostic = changed; return NO; }
    NSDictionary *worktreeID = MMFileIdentity(wt), *adminID = MMFileIdentity(gitDir);
    NSDictionary *parentID = MMFileIdentity(parent), *commonID = MMFileIdentity(common);
    uuid_t everyone, marker;
    NSUUID *tag = NSUUID.UUID;
    [tag getUUIDBytes:marker];
    if (geteuid() == 0 || !worktreeID || !adminID || !parentID || !commonID || !EveryoneUUID(everyone)) {
        if (diagnostic) *diagnostic = @"its folder permissions could not be verified";
        return NO;
    }
    NSMutableDictionary *stage = [@{@"aside": aside, @"gitDir": gitDir, @"checkout": worktreeID, @"admin": adminID,
                                    @"parent": parentID, @"common": commonID, @"guard": tag.UUIDString,
                                    @"dotGit": [savedGit base64EncodedStringWithOptions:0],
                                    @"backlink": [savedBacklink base64EncodedStringWithOptions:0]} mutableCopy];
    if (!WriteStaging(record, [stage copy])) {
        if (diagnostic) *diagnostic = @"the undo record could not be written";
        return NO;
    }
    // Step 5: the whole identity, .git entry too, right before git moves it: a .git written again while the record was
    // made is caught here, since the checks after the move cannot compare the .git git writes again. Nothing has moved
    // yet, so the record's staging is only cleared: a settle would put the saved .git bytes over the new ones.
    changed = IdentityWhyNot(wt, identity, NO, &original, &gitDirectory);
    if (changed) {
        if (!WriteStaging(record, nil)) NSLog(@"MinMacs: worktree removal at %@: its staging record could not be cleared", wt);
        if (diagnostic) *diagnostic = changed;
        return NO;
    }

    @try {
        if (GitRunWithStdin(repo, @[@"worktree", @"move", wt, aside], RecoveryEnvironment(), nil, lock, 60, &out) != 0) {
            NSLog(@"MinMacs: worktree move at %@: %@", wt, out);
            why = @"git worktree move refused";
        }
        if (!why) {
            NSString *w = WallWhyNot(aside, record);
            if (w) why = [@"the removal wall refuses it: " stringByAppendingString:w];
        }
        NSString *real = why ? nil : MMRemovalRealPath(aside);
        if (!why && (!real || !GuardWorktree(real, &original, everyone, marker, NO) ||
                     !GuardWorktree(gitDir, &gitDirectory, everyone, marker, YES)))
            why = @"its folder permissions could not be verified or its git state is locked";
        // Read HEAD, reflogs and files again once both trees deny new entries. A detached commit or index update
        // must create a lock in the Git directory, and a lock already present caused the guard to refuse.
        if (!why) why = RecoverableWhyNot(aside, snapshot);
        if (!why) why = SaveRecoverableFiles(aside, wt, cacheNames, record);
        NSString *named = why ? nil : ProcessNaming(wt);
        if (named) why = [@"a running process uses it: " stringByAppendingString:named];
        if (!why && (!SameDirectory(aside, &original) || !SameDirectory(gitDir, &gitDirectory)))
            why = @"the folder set aside is no longer the worktree that was checked";
        if (!why && (!WorktreeEntriesRemovable(gitDir, &gitDirectory) || !WorktreeEntriesRemovable(real, &original)))
            why = @"its folder permissions could not be verified";
        // Step 5: after the walks, it is still the checkout the fresh read answered for, back-pointer and all, git dirs
        // read now. It runs before the record says removing, so a refusal never reads as git's removal: with the folder
        // set aside gone meanwhile, the settle finds no removal under way and asks for attention, never success.
        if (!why) why = IdentityWhyNot(aside, identity, YES, &original, &gitDirectory);
        if (!why) {
            stage[@"removing"] = @YES;
            if (!WriteStaging(record, [stage copy])) why = @"the undo record could not be written";
            if (!why) {
                if (GitRunWithStdin(repo, @[@"worktree", @"remove", aside], RecoveryEnvironment(), nil, lock, 120, &out) != 0) {
                    NSLog(@"MinMacs: worktree removal at %@: %@", wt, out);
                    why = @"git worktree remove refused";
                }
                else if (!PathAbsent(aside) || !PathAbsent(gitDir)) why = @"git did not remove the whole worktree";
            }
        }
    } @catch (NSException *x) {
        NSLog(@"MinMacs: worktree removal at %@: %@", wt, x.reason ?: x.name);
        why = @"the worktree could not be checked";
    }
    if (why) {
        BOOL removed = NO;
        NSString *problem = SettleWorktree(record, &removed);
        if (!removed) {
            if (!problem) WriteStaging(record, nil);
            if (problem) {
                NSLog(@"MinMacs: worktree removal at %@: %@. %@", wt, why, problem);
                if (diagnostic) *diagnostic = @"the interrupted worktree move needs attention";
            } else if (diagnostic) *diagnostic = why;
            return NO;
        }
    }
    // Shared branches stay, including reflog entries added while the checkout is being removed.
    return YES;
}

BOOL MMWorktreeRemove(NSString *repo, NSString *worktree, NSString *identity, NSArray<NSString *> *cacheNames,
                      MMUndoRecord *record, NSString **error) {
    if (!MMLegacyEffectsAllowed()) { if (error) *error = MMM0ReadOnlyReason; return NO; }
    if (!repo.length || !worktree.length || [RealOrSame(repo) isEqualToString:RealOrSame(worktree)]) {
        if (error) *error = @"a main checkout is never removed";
        return NO;
    }
    return RemoveStaged(repo, worktree, identity, cacheNames, record, error);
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
