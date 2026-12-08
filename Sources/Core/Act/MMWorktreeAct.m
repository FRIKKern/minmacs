// Worktree removal, part of P52. See MMWorktreeAct.h. Ported from WFRemove and SaveIgnored in WorkForest's Forest.m.
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Know/MMGit.h"
#include <sys/stat.h>

/// git through MMGitPath and MMRun, with MMGit's environment, as the undo engine runs it, so $MINMACS_GIT and a
/// test's git config apply here too. Returns git's status, or -1 when no git is installed, it would not start or ran too long.
static int Git(NSString *dir, NSArray<NSString *> *args, NSTimeInterval timeout, NSString **output) {
    NSString *git = MMGitPath();
    if (!git) { if (output) *output = @"no git is installed"; return -1; }
    NSData *o = nil, *x = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir, @"--no-pager"] arrayByAddingObjectsFromArray:args], nil, MMGitEnvironment(), nil,
                          timeout, &o, &x);
    if (output) {
        NSData *said = r.status != 0 && x.length ? x : (o.length ? o : x);
        NSString *message = !r.didRun ? @"git would not start" : r.timedOut ? @"git did not answer in time"
                          : [[NSString alloc] initWithData:said ?: NSData.data encoding:NSUTF8StringEncoding];
        *output = [message
                   stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    if (!r.didRun || r.timedOut) return -1;
    return r.status;
}

static NSArray<NSString *> *ListFiles(NSString *worktree, NSArray<NSString *> *args) {
    NSString *git = MMGitPath();
    if (!git || !worktree.length) return nil;
    NSData *out = nil;
    NSArray *argv = [@[@"-C", worktree, @"--no-pager", @"ls-files", @"-z"] arrayByAddingObjectsFromArray:args];
    MMRunResult r = MMRun(git, argv, nil, MMGitEnvironment(), nil, 30, &out, NULL);
    if (!r.didRun || r.timedOut || r.status != 0) return nil;
    NSMutableArray<NSString *> *files = [NSMutableArray new];
    const char *p = out.bytes;
    for (NSUInteger left = out.length; left;) {
        const char *end = memchr(p, 0, left);
        if (!end || end == p) return nil;
        NSUInteger len = (NSUInteger)(end - p);
        NSString *path = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
        if (!path) return nil;
        [files addObject:path];
        p = end + 1;
        left -= len + 1;
    }
    return files;
}

NSArray<NSString *> *MMWorktreeIgnoredFiles(NSString *worktree, NSArray<NSString *> *cacheNames) {
    NSArray<NSString *> *listed = ListFiles(worktree, @[@"--others", @"--ignored", @"--exclude-standard", @"--directory", @"--no-empty-directory"]);
    if (!listed) return nil;
    NSSet *caches = [NSSet setWithArray:cacheNames ?: @[]];
    NSMutableArray *files = [NSMutableArray new];
    for (NSString *raw in listed) {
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
    // The repo may be reached by an alias. The checkout being removed must itself be a directory.
    NSString *main = [repo hasPrefix:@"/"] ? MMRemovalRealPath([repo stringByAppendingString:@"/."]) : nil;
    NSString *tree = MMRemovalRealPath(worktree);
    struct stat st;
    if (!main || !tree || [main isEqualToString:tree] || lstat(tree.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) {
        if (error) *error = @"a main checkout is never removed";
        return NO;
    }
    NSString *out = nil;
    if (Git(main, @[@"worktree", @"remove", @"--", tree], 120, &out) != 0) {
        if (error) *error = [NSString stringWithFormat:@"git worktree remove refused, and the worktree is unchanged: %@",
                             out.length > 300 ? [out substringToIndex:300] : out ?: @""];
        return NO;
    }
    if (deleteBranch && branch.length) {
        BOOL gone = Git(main, @[@"branch", @"-d", @"--", branch], 30, nil) == 0;
        if (branchDeleted) *branchDeleted = gone;
    }
    return YES;
}

BOOL MMWorktreePrune(NSString *repo, NSString **output) {
    if (!repo.length) return NO;
    return Git(repo, @[@"worktree", @"prune", @"--verbose"], 30, output) == 0;
}

NSArray<NSString *> *MMWorktreeUntrackedFiles(NSString *worktree) {
    return ListFiles(worktree, @[@"--others", @"--exclude-standard"]);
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
