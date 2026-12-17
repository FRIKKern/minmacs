// MMGit and MMGitPath, pattern P24. Ported from WFGit and WFGitPath in WorkForest's Common.m:71-105,
// on top of MMRun, so a git that hangs is stopped at its time limit and its pipes are drained on one thread.
#import "Core/Know/MMGit.h"
#include <errno.h>
#include <sys/stat.h>

NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path);   // MMGitFacts.m

/// The setter the index's class extension makes, MMRepoIndex.m.
@interface MMWorktree (MMFreshLock)
- (void)setLockReason:(NSString *)reason;
- (void)setKey:(NSString *)key;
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

/// Issue #318: MMGitEnvironment with GIT_DIR and GIT_WORK_TREE from pin, which MMGitPinOf makes for a fresh read, so
/// git cannot find another .git while it runs. nil or an empty pin gives MMGitEnvironment as it is.
static NSDictionary<NSString *, NSString *> *PinnedEnvironment(NSDictionary<NSString *, NSString *> *pin) {
    if (!pin.count) return MMGitEnvironment();
    NSMutableDictionary *e = [MMGitEnvironment() mutableCopy];
    for (NSString *k in @[@"GIT_DIR", @"GIT_WORK_TREE"]) if (pin[k].length) e[k] = pin[k];
    return e;
}

/// Runs git with input on stdin, pinned to pin's git dir and work tree when pin is given. The CLI and the checks may
/// call it from any thread but main.
NSString *MMGitPinnedInput(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout,
                           NSDictionary<NSString *, NSString *> *pin, int *status) {
    if (status) *status = -1;
    if (NSThread.isMainThread) return nil;   // main never waits on a process
    NSString *git = MMGitPath();
    if (!git || !dir.length) return nil;
    NSData *out = nil;
    MMRunResult r = MMRun(git, [@[@"-C", dir, @"--no-pager"] arrayByAddingObjectsFromArray:args ?: @[]], input,
                          PinnedEnvironment(pin), nil, timeout, &out, NULL);
    if (r.status < 0 || !r.inputComplete) return nil;
    if (status) *status = r.status;
    NSString *s = [[NSString alloc] initWithData:out ?: [NSData data] encoding:NSUTF8StringEncoding];
    if (!s) s = [[NSString alloc] initWithData:out encoding:NSISOLatin1StringEncoding];
    while ([s hasSuffix:@"\n"]) s = [s substringToIndex:s.length - 1];
    return s;
}

NSString *MMGitInput(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout, int *status) {
    return MMGitPinnedInput(dir, args, input, timeout, nil, status);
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

/// git one | git patch-id --stable, piped through Bash so a long diff streams and either failure is reported.
/// That pipe took WorkForest's peak from 1,192 MB to 3 MB in TESTS.md question 7. Returns patch-id's output.
/// Both gits are pinned to pin's git dir and work tree when pin is given, issue #318.
NSString *MMGitPinnedPatchIds(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout,
                              NSDictionary<NSString *, NSString *> *pin, int *status) {
    if (status) *status = -1;
    if (NSThread.isMainThread) return nil;
    NSString *git = MMGitPath();
    if (!git || !dir.length) return nil;
    // $0 is git and $1 the folder. The rest are the first git's arguments, passed through untouched.
    NSString *script = @"g=\"$0\"; d=\"$1\"; shift; \"$g\" -C \"$d\" --no-pager \"$@\" | \"$g\" -C \"$d\" patch-id --stable";
    NSData *out = nil;
    MMRunResult r = MMRun(@"/bin/bash", [@[@"-o", @"pipefail", @"-c", script, git, dir] arrayByAddingObjectsFromArray:args ?: @[]], input,
                          PinnedEnvironment(pin), nil, timeout, &out, NULL);
    if (r.status < 0 || !r.inputComplete) return nil;
    if (status) *status = r.status;
    return [[NSString alloc] initWithData:out ?: [NSData data] encoding:NSUTF8StringEncoding];
}

NSString *MMGitPatchIds(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout, int *status) {
    return MMGitPinnedPatchIds(dir, args, input, timeout, nil, status);
}

MMWorktree *MMWorktreeFresh(MMWorktree *w) {
    if (!w.path.length || w.isMain) return w;
    NSDictionary *dirs = MMGitDirsOf(w.path);
    NSString *gitDir = dirs[@"gitDir"];
    if (!gitDir.length || [gitDir isEqualToString:dirs[@"common"]]) return w;
    NSString *file = [gitDir stringByAppendingPathComponent:@"locked"];
    struct stat st;
    BOOL locked = stat(file.fileSystemRepresentation, &st) == 0 || errno != ENOENT;
    NSString *reason = locked ? MMReadLine(file, NULL) : nil;
    if (!reason.length) reason = nil;
    if (locked == w.locked && (reason == w.lockReason || [reason isEqualToString:w.lockReason])) return w;
    MMWorktree *now = [MMWorktree path:w.path real:w.realPath repo:w.repo branch:w.branch locked:locked];
    [now setLockReason:reason];
    [now setKey:w.key];   // issue #318, step 4: the same folder, so the same key
    return now;
}
