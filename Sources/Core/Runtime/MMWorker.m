// The out-of-process worker for disk walks. Pattern P4.
// The settling test proved the XPC service on macOS 14.8.9 and on macOS 27, TESTS.md question 3, but
// the XPC kind is its own change and not built yet. Until it is, this is the other kind PLAN.md names:
// a child of the same binary, started as `minmacs _walk`, as track H recommends first.
// Requests and replies are one JSON object per line. The child exits when its stdin closes,
// and the client closes it after kIdle seconds with nothing in flight, so the child's memory goes back to the OS.
#import "Core/Runtime/MMWorker.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Know/MMGit.h"
#import "Core/Know/MMSizer.h"
#include <libproc.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <sys/stat.h>

static const NSTimeInterval kIdle = 30;

/// kIdle, or MM_WORKER_IDLE in a test build, so a test can reach the moment the child closes.
static NSTimeInterval IdleSeconds(void) {
#ifdef MM_TESTS
    double t = [NSProcessInfo.processInfo.environment[@"MM_WORKER_IDLE"] doubleValue];
    if (t > 0) return t;
#endif
    return kIdle;
}
static const NSInteger kWalkDepth = 4;
static NSString *const kErrorDomain = @"no.guerrilla.minmacs.worker";

static NSError *WorkerError(NSInteger code, NSString *why) {
    return [NSError errorWithDomain:kErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: why}];
}

#pragma mark - The client

@interface MMChildWorker : NSObject <MMWorker>
@end

@implementation MMChildWorker {
    dispatch_queue_t _q;                // every field below is touched on _q only
    NSTask *_task;
    int _in, _out;
    dispatch_source_t _reader;
    NSMutableData *_buffer;
    NSMutableDictionary<NSNumber *, void (^)(id, NSError *)> *_pending;
    int64_t _nextId;
    uint64_t _idleGeneration;
}

- (instancetype)init {
    if ((self = [super init])) {
        _q = MMQueue(@"core", @"worker", QOS_CLASS_UTILITY);
        _pending = [NSMutableDictionary new];
        _in = _out = -1;
    }
    return self;
}

static NSString *SelfPath(void) {
    char buf[PROC_PIDPATHINFO_MAXSIZE];
    return proc_pidpath(getpid(), buf, sizeof buf) > 0 ? @(buf) : NSProcessInfo.processInfo.arguments.firstObject;
}

- (BOOL)ensureChild {
    if (_task.isRunning && _in >= 0) return YES;
    // The old child is dead or closing, but its exit may not have reached _q yet. Drop it now, so its
    // reader cannot touch the new child's state and its requests in flight fail instead of waiting forever.
    if (_task) [self childEnded:_task];
    NSPipe *toChild = [NSPipe pipe], *fromChild = [NSPipe pipe];
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:SelfPath()];
    t.arguments = @[@"_walk"];
    t.standardInput = toChild;
    t.standardOutput = fromChild;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    __weak MMChildWorker *weak = self;
    t.terminationHandler = ^(NSTask *done) {
        MMChildWorker *me = weak;
        if (me) dispatch_async(me->_q, ^{ [me childEnded:done]; });
    };
    if (![t launchAndReturnError:nil]) return NO;
    _task = t;
    _in = dup(toChild.fileHandleForWriting.fileDescriptor);
    _out = dup(fromChild.fileHandleForReading.fileDescriptor);
    [toChild.fileHandleForWriting closeFile];
    [fromChild.fileHandleForReading closeFile];
    fcntl(_in, F_SETNOSIGPIPE, 1);       // a dead child must never send SIGPIPE to the app
    fcntl(_out, F_SETFL, fcntl(_out, F_GETFL) | O_NONBLOCK);
    _buffer = [NSMutableData new];
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_out, 0, _q);
    int fd = _out;
    dispatch_source_t reader = _reader;
    dispatch_source_set_event_handler(_reader, ^{
        MMChildWorker *me = weak;
        // A reader of a child that was dropped only drains and closes its own pipe.
        if (me && me->_reader == reader) [me readFrom:fd]; else dispatch_source_cancel(reader);
    });
    dispatch_source_set_cancel_handler(_reader, ^{ close(fd); });
    dispatch_resume(_reader);
    return YES;
}

- (void)readFrom:(int)fd {
    char buf[65536];
    ssize_t got;
    while ((got = read(fd, buf, sizeof buf)) > 0) [_buffer appendBytes:buf length:(NSUInteger)got];
    if (got == 0 && _reader) { dispatch_source_cancel(_reader); _reader = nil; }
    for (;;) {
        NSRange nl = [_buffer rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, _buffer.length)];
        if (nl.location == NSNotFound) break;
        NSData *line = [_buffer subdataWithRange:NSMakeRange(0, nl.location)];
        [_buffer replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
        NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
        if (![reply isKindOfClass:NSDictionary.class]) continue;
        NSNumber *rid = reply[@"id"];
        void (^done)(id, NSError *) = rid ? _pending[rid] : nil;
        if (!done) continue;
        [_pending removeObjectForKey:rid];
        NSString *err = reply[@"error"];
        done(reply[@"result"], [err isKindOfClass:NSString.class] ? WorkerError(2, err) : nil);
    }
    [self scheduleIdle];
}

- (void)childEnded:(NSTask *)t {
    if (t != _task) return;
    if (_reader) [self readFrom:_out];   // a reply written just before the exit is still in the pipe
    _task = nil;
    if (_in >= 0) { close(_in); _in = -1; }
    if (_reader) { dispatch_source_cancel(_reader); _reader = nil; }
    NSArray<void (^)(id, NSError *)> *failed = _pending.allValues;
    [_pending removeAllObjects];
    for (void (^done)(id, NSError *) in failed) done(nil, WorkerError(1, @"the worker exited before it replied"));
}

/// Closes the child's stdin after kIdle seconds with nothing in flight. The child then exits.
- (void)scheduleIdle {
    if (_pending.count) return;
    uint64_t gen = ++_idleGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(IdleSeconds() * NSEC_PER_SEC)), _q, ^{
        if (gen != self->_idleGeneration || self->_pending.count || self->_in < 0) return;
        close(self->_in); self->_in = -1;
    });
}

- (void)call:(NSString *)method args:(NSDictionary *)args done:(void (^)(id result, NSError *error))done {
    dispatch_async(_q, ^{
        self->_idleGeneration++;
        if (![self ensureChild]) { done(nil, WorkerError(3, @"the worker did not start")); return; }
        NSNumber *rid = @(++self->_nextId);
        NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"id": rid, @"method": method, @"args": args} options:0 error:nil];
        NSMutableData *line = [body mutableCopy];
        [line appendBytes:"\n" length:1];
        self->_pending[rid] = done;
        const char *p = line.bytes; size_t left = line.length;
        while (left > 0) {
            ssize_t w = write(self->_in, p, left);
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) {
                [self->_pending removeObjectForKey:rid];
                done(nil, WorkerError(1, @"the worker exited before it replied"));
                return;
            }
            p += w; left -= (size_t)w;
        }
    });
}

- (void)sizeTrees:(NSArray<NSString *> *)roots
            reply:(void (^)(NSDictionary<NSString *, NSDictionary *> *sizes, NSError *error))reply {
    [self call:@"sizeTrees" args:@{@"roots": roots ?: @[]} done:^(id r, NSError *e) {
        reply([r isKindOfClass:NSDictionary.class] ? r : nil, e);
    }];
}

- (void)exactSize:(NSArray<NSString *> *)roots reply:(void (^)(uint64_t freed, NSError *error))reply {
    [self call:@"exactSize" args:@{@"roots": roots ?: @[]} done:^(id r, NSError *e) {
        reply([r isKindOfClass:NSDictionary.class] ? [r[@"freed"] unsignedLongLongValue] : 0, e);
    }];
}

- (void)findWorktrees:(NSArray<NSString *> *)roots skip:(NSArray<NSString *> *)names
                reply:(void (^)(NSArray<NSDictionary *> *worktrees, NSDictionary<NSString *, NSNumber *> *unreadable,
                                NSDictionary<NSString *, NSNumber *> *discoveryErrors, NSError *error))reply {
    [self call:@"findWorktrees" args:@{@"roots": roots ?: @[], @"skip": names ?: @[]} done:^(id r, NSError *e) {
        if (![r isKindOfClass:NSDictionary.class]) { reply(nil, nil, nil, e); return; }
        reply(r[@"trees"], r[@"unreadable"], r[@"discoveryErrors"], e);
    }];
}

@end

id<MMWorker> MMSharedWorker(void) {
    static MMChildWorker *w; static dispatch_once_t once;
    dispatch_once(&once, ^{ w = [MMChildWorker new]; });
    return w;
}

#pragma mark - The child: sizes

// The Sizer lives in Know. +[MMSizer quick:] and +exact: walk in this process, so the child is a thin host for them.
static id SizeTrees(NSDictionary *args, NSString **error) {
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (NSString *root in [args[@"roots"] isKindOfClass:NSArray.class] ? args[@"roots"] : @[]) {
        if (![root isKindOfClass:NSString.class]) continue;
#ifdef MM_TESTS
        // A test names this folder to keep a request in flight while it ends the child.
        if ([root.lastPathComponent isEqualToString:@"mm-test-slow"]) sleep(3);
#endif
        @autoreleasepool {
            MMSize s = [MMSizer quick:root];
            out[root] = @{@"allocated": @(s.allocated), @"freedIfDeleted": @(s.freedIfDeleted), @"files": @(s.files),
                          @"errors": @(s.errors), @"permissionDenied": @(s.permissionDenied)};
        }
    }
    return out;
}

static id ExactSize(NSDictionary *args, NSString **error) {
    NSMutableArray *roots = [NSMutableArray new];
    for (id r in [args[@"roots"] isKindOfClass:NSArray.class] ? args[@"roots"] : @[]) if ([r isKindOfClass:NSString.class]) [roots addObject:r];
    return @{@"freed": @([MMSizer exact:roots])};
}

#pragma mark - The child: worktrees

static void WalkFailure(NSMutableDictionary *unreadable, NSString *path, int code) {
    if (code != ENOENT && code != ENOTDIR) unreadable[path] = @(code);
}

static BOOL CheckoutReadable(NSString *dir, NSMutableDictionary *unreadable) {
    if (access(dir.fileSystemRepresentation, R_OK | X_OK) == 0) return YES;
    WalkFailure(unreadable, dir, errno);
    return NO;
}

static NSArray<NSString *> *WalkNames(NSString *folder, NSString *root, NSMutableDictionary *unreadable) {
    NSError *error = nil;
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:&error];
    if (names) return names;
    NSError *posix = [error.domain isEqualToString:NSPOSIXErrorDomain] ? error : error.userInfo[NSUnderlyingErrorKey];
    int code = EIO;
    if ([posix.domain isEqualToString:NSPOSIXErrorDomain]) code = (int)posix.code;
    else if (error.code == NSFileReadNoPermissionError) code = EACCES;
    else if (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) code = ENOENT;
    WalkFailure(unreadable, root, code);
    return nil;
}

/// Folders under the roots that hold a .git: a folder for a main checkout, a file for a linked worktree.
/// From Walk in WorkForest Trees.m:57. Hidden folders, skipped names and the inside of repos are not searched.
static void Walk(NSString *dir, NSInteger depth, BOOL root, NSSet *skip, NSMutableSet *mains, NSMutableSet *linked,
                 NSMutableDictionary *unreadable) {
    struct stat st;
    // stat follows a symlinked .git as fileExistsAtPath did. lstat below never follows a symlinked folder.
    if (stat([dir stringByAppendingPathComponent:@".git"].fileSystemRepresentation, &st) == 0) {
        if (!CheckoutReadable(dir, unreadable)) return;
        [(S_ISDIR(st.st_mode) ? mains : linked) addObject:dir];
        if (!root) return;   // a scan root that is itself a repo is still searched
    } else if (errno != ENOENT && errno != ENOTDIR) {
        WalkFailure(unreadable, dir, errno);
        return;
    }
    if (depth <= 0) return;
    for (NSString *n in WalkNames(dir, dir, unreadable)) {
        if ([n hasPrefix:@"."] || [skip containsObject:n]) continue;
        NSString *p = [dir stringByAppendingPathComponent:n];
        if (lstat(p.fileSystemRepresentation, &st) != 0) { WalkFailure(unreadable, p, errno); continue; }
        if (!S_ISDIR(st.st_mode)) continue;   // no symlinks
        @autoreleasepool { Walk(p, depth - 1, NO, skip, mains, linked, unreadable); }
    }
}

/// "main" from "ref: refs/heads/main". nil when HEAD is detached.
static NSString *BranchIn(NSString *gitDir) {
    NSString *head = MMReadLine([gitDir stringByAppendingPathComponent:@"HEAD"], NULL);
    return [head hasPrefix:@"ref: refs/heads/"] ? [head substringFromIndex:16] : nil;
}

// MMGitFacts.m
NSString *MMGitIdentityOf(NSString *path, NSDictionary<NSString *, NSString *> *dirs);

/// gitDir and common go back too, so the index needs no read of its own to map a change to the worktree, issue #54.
/// Issue #318, step 3: and the identity the walk listed the checkout with, MMGitIdentityOf's dev:ino of its folder,
/// .git, git dir and common dir, left out when it cannot be read or the back-pointer does not hold. This child and the
/// app run in one launch, so dev means the same on both sides of the pipe.
static NSMutableDictionary *Entry(NSString *path, NSString *repo, NSString *gitDir, NSString *common, BOOL locked) {
    NSMutableDictionary *e = [@{@"path": path, @"repo": repo, @"locked": @(locked), @"gitDir": gitDir, @"common": common} mutableCopy];
    NSString *b = BranchIn(gitDir);
    if (b) e[@"branch"] = b;
    NSString *identity = MMGitIdentityOf(path, @{@"gitDir": gitDir, @"common": common});
    if (identity) e[@"identity"] = identity;
    return e;
}

/// A git metadata file read by read for the walk. A failure is noted under scope.
static NSString *WalkLine(NSString *(*read)(NSString *, int *), NSString *path, NSString *scope, NSMutableDictionary *unreadable) {
    int why = 0;
    NSString *line = read(path, &why);
    // A pipe, socket or device cannot hold Git metadata.
    if (why && why != EFTYPE) WalkFailure(unreadable, scope, why);
    return line;
}

/// A linked worktree read from its .git file, with no git spawn: gitdir, then commondir. Issue #318: both read and
/// joined as MMGitDirsOf reads them, through MMReadPathLine and MMGitPathAt, so a space at the end of either stays in
/// the path and "~/x" is relative to the checkout. The identity the walk lists is then the one a fresh read checks.
static NSMutableDictionary *Linked(NSString *dir, NSMutableDictionary *unreadable) {
    NSString *line = WalkLine(MMReadPathLine, [dir stringByAppendingPathComponent:@".git"], dir, unreadable);
    if (![line hasPrefix:@"gitdir: "]) return nil;
    NSString *gitDir = MMGitPathAt(dir, [line substringFromIndex:8]);
    if (!gitDir) return nil;
    NSString *common = MMGitPathAt(gitDir, WalkLine(MMReadPathLine, [gitDir stringByAppendingPathComponent:@"commondir"], dir, unreadable));
    if (!common) return nil;
    NSString *repo = [common.lastPathComponent isEqualToString:@".git"] ? common.stringByDeletingLastPathComponent : common;
    struct stat st;
    BOOL locked = stat([gitDir stringByAppendingPathComponent:@"locked"].fileSystemRepresentation, &st) == 0;
    return Entry(dir, repo, gitDir, common, locked);
}

static id FindWorktrees(NSDictionary *args, NSString **error) {
    NSSet *skip = [NSSet setWithArray:[args[@"skip"] isKindOfClass:NSArray.class] ? args[@"skip"] : @[]];
    NSMutableSet *mains = [NSMutableSet new], *linked = [NSMutableSet new];
    NSMutableDictionary *unreadable = [NSMutableDictionary new], *discoveryErrors = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSString *> *discoveredBy = [NSMutableDictionary new];
    for (NSString *root in args[@"roots"])
        if ([root isKindOfClass:NSString.class]) Walk(root.stringByStandardizingPath, kWalkDepth, YES, skip, mains, linked, unreadable);
    // A main checkout names its linked worktrees in .git/worktrees/*/gitdir, also those outside the roots.
    NSArray *mainPaths = [mains.allObjects sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *repo in mainPaths) {
        NSString *wts = [repo stringByAppendingPathComponent:@".git/worktrees"];
        for (NSString *n in WalkNames(wts, wts, discoveryErrors)) {
            NSString *backpointer = [[wts stringByAppendingPathComponent:n] stringByAppendingPathComponent:@"gitdir"];
            NSString *gitFile = WalkLine(MMReadLine, backpointer, backpointer, discoveryErrors);
            NSString *dir = gitFile.stringByStandardizingPath.stringByDeletingLastPathComponent;
            struct stat st;
            if (!dir.length) continue;
            if (stat([dir stringByAppendingPathComponent:@".git"].fileSystemRepresentation, &st) == 0) {
                if (!CheckoutReadable(dir, unreadable)) continue;
                [linked addObject:dir];
                if (!discoveredBy[dir]) discoveredBy[dir] = repo;
            } else WalkFailure(unreadable, dir, errno);
        }
    }
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *repo in mainPaths)
        [out addObject:Entry(repo, repo, [repo stringByAppendingPathComponent:@".git"], [repo stringByAppendingPathComponent:@".git"], NO)];
    for (NSString *dir in [linked.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        NSMutableDictionary *e = Linked(dir, unreadable);
        if (e) {
            e[@"discoveredBy"] = discoveredBy[dir];
            [out addObject:e];
        }
    }
    return @{@"trees": out, @"unreadable": unreadable, @"discoveryErrors": discoveryErrors};
}

#pragma mark - The child: the loop

int MMWorkerChildMain(void) {
    signal(SIGPIPE, SIG_IGN);
    char *line = NULL; size_t cap = 0; ssize_t len;
    while ((len = getline(&line, &cap, stdin)) > 0) {
        @autoreleasepool {
            NSDictionary *req = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:(NSUInteger)len]
                                                                options:0 error:nil];
            if (![req isKindOfClass:NSDictionary.class] || !req[@"id"]) continue;
            NSString *method = req[@"method"], *error = nil;
            NSDictionary *args = [req[@"args"] isKindOfClass:NSDictionary.class] ? req[@"args"] : @{};
            id result = nil;
            if ([method isEqual:@"sizeTrees"]) result = SizeTrees(args, &error);
            else if ([method isEqual:@"exactSize"]) result = ExactSize(args, &error);
            else if ([method isEqual:@"findWorktrees"]) result = FindWorktrees(args, &error);
            else error = [NSString stringWithFormat:@"unknown method %@", method];
            NSMutableDictionary *reply = [@{@"id": req[@"id"]} mutableCopy];
            if (result) reply[@"result"] = result;
            if (error || !result) reply[@"error"] = error ?: @"no result";
            NSData *out = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
            if (!out) out = [NSJSONSerialization dataWithJSONObject:@{@"id": req[@"id"], @"error": @"reply not JSON"} options:0 error:nil];
            fwrite(out.bytes, 1, out.length, stdout);
            fputc('\n', stdout);
            fflush(stdout);
        }
    }
    free(line);
    return 0;
}
