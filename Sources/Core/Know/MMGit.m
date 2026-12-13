// MMGit and MMGitPath, pattern P24. Ported from WFGit and WFGitPath in WorkForest's Common.m:71-105,
// on top of MMRun, so a git that hangs is stopped at its time limit and its pipes are drained on one thread.
#import "Core/Know/MMGit.h"
#include <errno.h>
#include <sys/stat.h>

NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path);   // MMGitFacts.m

/// The setter the index's class extension makes, MMRepoIndex.m.
@interface MMWorktree (MMFreshLock)
- (void)setLockReason:(NSString *)reason;
@end

NSString *MMGitPath(void) {
    // $MINMACS_GIT names another git only in a test home, as MINMACS_CLUTTER_ROWS does: outside one it is ignored,
    // so a stray env var cannot swap or disable the git that removes and restores a person's worktrees.
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *forced = [env[@"MINMACS_HOME"] length] ? env[@"MINMACS_GIT"] : nil;
    if (forced.length) return [NSFileManager.defaultManager isExecutableFileAtPath:forced] ? forced : nil;
    static NSString *found; static dispatch_once_t once;
    dispatch_once(&once, ^{
        // /usr/bin/git without the command line tools asks the person to install them, so it is never used.
        for (NSString *p in @[@"/Library/Developer/CommandLineTools/usr/bin/git", @"/opt/homebrew/bin/git", @"/usr/local/bin/git",
                              @"/Applications/Xcode.app/Contents/Developer/usr/bin/git"])
            if ([NSFileManager.defaultManager isExecutableFileAtPath:p]) { found = p; break; }
    });
    return found;
}

NSDictionary<NSString *, NSString *> *MMGitEnvironment(void) {
    static NSDictionary *env; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *e = [@{ @"GIT_OPTIONAL_LOCKS": @"0", @"GIT_TERMINAL_PROMPT": @"0", @"GIT_PAGER": @"cat",
                                     @"LC_ALL": @"C", @"GIT_ASKPASS": @"/usr/bin/false", @"SSH_ASKPASS": @"/usr/bin/false" } mutableCopy];
        NSDictionary *ours = NSProcessInfo.processInfo.environment;
        for (NSString *k in @[@"XDG_CONFIG_HOME", @"GIT_CONFIG_GLOBAL", @"GIT_CONFIG_SYSTEM", @"GIT_CONFIG_NOSYSTEM"]) if (ours[k]) e[k] = ours[k];
        env = e;
    });
    return env;
}

/// Runs git with input on stdin. The CLI and the checks may call it from any thread but main.
NSString *MMGitInput(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout, int *status) {
    if (status) *status = -1;
    if (NSThread.isMainThread) return nil;   // main never waits on a process
    NSString *git = MMGitPath();
    if (!git || !dir.length) return nil;
    NSData *out = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir, @"--no-pager"] arrayByAddingObjectsFromArray:args ?: @[]], input,
                          MMGitEnvironment(), nil, timeout, &out, NULL);
    if (r.status < 0 || !r.inputComplete) return nil;
    if (status) *status = r.status;
    NSString *s = [[NSString alloc] initWithData:out ?: [NSData data] encoding:NSUTF8StringEncoding];
    if (!s) s = [[NSString alloc] initWithData:out encoding:NSISOLatin1StringEncoding];
    while ([s hasSuffix:@"\n"]) s = [s substringToIndex:s.length - 1];
    return s;
}

NSString *MMGit(NSString *dir, NSArray<NSString *> *args, NSTimeInterval timeout, int *status) {
    return MMGitInput(dir, args, nil, timeout, status);
}

NSNumber *MMGitParseCount(NSString *output) {
    if (output.length < 2 || ![output hasSuffix:@"\n"]) return nil;
    for (NSUInteger i = 0; i < output.length - 1; i++) {
        unichar c = [output characterAtIndex:i];
        if (c < '0' || c > '9') return nil;
    }
    const char *digits = output.UTF8String;
    if (!digits) return nil;
    errno = 0;
    unsigned long long count = strtoull(digits, NULL, 10);
    return errno == ERANGE ? nil : @(count);
}

/// git one | git patch-id --stable, piped through /bin/sh so a long diff streams and is never held in memory.
/// That pipe took WorkForest's peak from 1,192 MB to 3 MB in TESTS.md question 7. Returns patch-id's output.
NSString *MMGitPatchIds(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout, int *status) {
    if (status) *status = -1;
    if (NSThread.isMainThread) return nil;
    NSString *git = MMGitPath();
    if (!git || !dir.length) return nil;
    // $0 is git and $1 the folder. The rest are the first git's arguments, passed through untouched.
    NSString *script = @"g=\"$0\"; d=\"$1\"; shift; \"$g\" -C \"$d\" --no-pager \"$@\" | \"$g\" -C \"$d\" patch-id --stable";
    NSData *out = nil;
    MMRunResult r = MMRun(@"/bin/sh", [@[@"-c", script, git, dir] arrayByAddingObjectsFromArray:args ?: @[]], input,
                          MMGitEnvironment(), nil, timeout, &out, NULL);
    if (r.status < 0 || !r.inputComplete) return nil;
    if (status) *status = r.status;
    return [[NSString alloc] initWithData:out ?: [NSData data] encoding:NSUTF8StringEncoding];
}

MMWorktree *MMWorktreeFresh(MMWorktree *w) {
    if (!w.path.length || w.isMain) return w;
    NSDictionary *dirs = MMGitDirsOf(w.path);
    NSString *gitDir = dirs[@"gitDir"];
    if (!gitDir.length || [gitDir isEqualToString:dirs[@"common"]]) return w;
    NSString *file = [gitDir stringByAppendingPathComponent:@"locked"];
    struct stat st;
    BOOL locked = stat(file.fileSystemRepresentation, &st) == 0 || errno != ENOENT;
    NSString *reason = locked ? [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL]
                                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    if (!reason.length) reason = nil;
    if (locked == w.locked && (reason == w.lockReason || [reason isEqualToString:w.lockReason])) return w;
    MMWorktree *now = [MMWorktree path:w.path real:w.realPath repo:w.repo branch:w.branch locked:locked];
    [now setLockReason:reason];
    return now;
}
