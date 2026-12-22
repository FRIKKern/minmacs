// MMGitFacts, pattern P26: what MMRepoIndex knows about one worktree's git state.
// Ported from ReadFacts, ReadStatus and SquashMerged in WorkForest's Trees.m:134-290, with two changes.
//  1. Branch, HEAD, the default branch, the upstream and the stash count come from git's own files, with no spawn:
//     HEAD, refs, packed-refs, config, refs/remotes/origin/HEAD and logs/refs/stash. Those also give the fingerprints.
//  2. The squash check no longer reads `git log -p -n 400` of the default branch on every scan, which spiked
//     WorkForest's CPU and memory (Trees.m:104-129, TESTS.md question 7). A patch id is kept per commit forever,
//     computed only for commits it has not seen, only for the default branch's commits since the merge base, and
//     only for branches not already merged by ancestry or tree. git's output streams through a pipe to patch-id.
// Every function here reads disk or runs git, so it runs on a Know queue, never on main.
#import "Core/Know/MMGit.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMRuntime.h"
#import <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/param.h>
#include <uuid/uuid.h>
#include <unistd.h>

NSString *MMGitPinnedInput(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout,
                           NSDictionary<NSString *, NSString *> *pin, int *status);                    // MMGit.m
NSString *MMGitPinnedPatchIds(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout,
                              NSDictionary<NSString *, NSString *> *pin, int *status);
NSArray *MMGitConfigItems(NSData *bytes, NSString *file);                                    // MMGitConfig.m
NSDictionary *MMGitConfigUpstream(NSString *common, NSString *gitDir, NSString *branch, id (^load)(NSString *path));

static const NSTimeInterval kGitShort = 15;        // rev-list, merge-base, show
static const NSTimeInterval kGitStatus = 30;       // status in a large checkout
static const NSTimeInterval kGitPatch = 120;       // patch ids for many commits, once per commit
static const NSUInteger kDefaultCommits = 1000;    // default-branch commits since the merge base that a squash may be among
static const NSUInteger kBranchCommits = 200;      // branch commits compared one by one for the patch kind

#pragma mark - The facts object

@interface MMGitFacts ()
@property (readwrite, copy) NSString *branch, *head, *defaultBranch, *upstream;
@property (readwrite) MMMergeKind merged;
@property (readwrite) NSInteger dirty, untracked, stashes, notInDefault, behindDefault, unpushed, ahead, behind;
@property (readwrite) BOOL onRemote, upstreamGone, upstreamUnknown;
@property (readwrite) NSDate *lastCommit;
@property (readwrite, copy) NSString *subject;
@property (readwrite, copy) NSString *identity;
@end

static NSArray<NSString *> *MergeWords(void) {
    return @[@"none", @"ancestor", @"tree", @"patch", @"squash", @"pr", @"merge-tree"];
}

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }
static NSInteger Int(id v, NSInteger dflt) { return [v isKindOfClass:NSNumber.class] ? [v integerValue] : dflt; }

@implementation MMGitFacts

/// The facts from one cache value: {files, status, history}, as MMRepoIndex keeps them.
+ (instancetype)fromValue:(NSDictionary *)v {
    if (![v isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *f = [v[@"files"] isKindOfClass:NSDictionary.class] ? v[@"files"] : nil;
    if (!f) return nil;
    NSDictionary *s = [v[@"status"] isKindOfClass:NSDictionary.class] ? v[@"status"] : @{};
    NSDictionary *h = [v[@"history"] isKindOfClass:NSDictionary.class] ? v[@"history"] : @{};
    MMGitFacts *g = [MMGitFacts new];
    g.branch = Str(f[@"branch"]); g.head = Str(f[@"head"]); g.defaultBranch = Str(f[@"def"]); g.upstream = Str(f[@"up"]);
    g.upstreamUnknown = Int(f[@"upUnread"], 0) != 0 || (f[@"gone"] && ![f[@"gone"] isKindOfClass:NSNumber.class]) ||
                        (f[@"upUnread"] && ![f[@"upUnread"] isKindOfClass:NSNumber.class]);
    g.upstreamGone = !g.upstreamUnknown && Int(f[@"gone"], 0) != 0;
    g.stashes = Int(f[@"stashes"], -1);   // issue #116: not known keeps
    g.dirty = Int(s[@"dirty"], -1); g.untracked = Int(s[@"untracked"], -1);   // not known yet counts as dirty
    g.notInDefault = Int(h[@"notInDefault"], -1); g.unpushed = Int(h[@"unpushed"], -1);
    g.behindDefault = Int(h[@"behindDefault"], -1); g.subject = Str(h[@"subject"]);
    g.ahead = Int(h[@"ahead"], 0); g.behind = Int(h[@"behind"], 0);
    g.onRemote = Int(h[@"onRemote"], 0) != 0;
    NSUInteger m = [MergeWords() indexOfObject:Str(h[@"merged"]) ?: @"none"];
    g.merged = m == NSNotFound ? MMMergedNone : (MMMergeKind)m;
    if ([h[@"lastCommit"] isKindOfClass:NSNumber.class]) g.lastCommit = [NSDate dateWithTimeIntervalSince1970:[h[@"lastCommit"] doubleValue]];
    return g;
}

/// Issue #318, step 5: the same, for the checkout identity names, as a fresh read verified it. Never kept in the cache.
+ (instancetype)fromValue:(NSDictionary *)v identity:(NSString *)identity {
    MMGitFacts *g = [self fromValue:v];
    g.identity = identity;
    return g;
}

- (NSDictionary *)json {
    NSUInteger m = (NSUInteger)self.merged;
    return @{@"branch": self.branch ?: NSNull.null, @"head": self.head ?: NSNull.null,
             @"defaultBranch": self.defaultBranch ?: NSNull.null, @"upstream": self.upstream ?: NSNull.null,
             @"upstreamGone": @(self.upstreamGone), @"upstreamUnknown": @(self.upstreamUnknown), @"merged": m < MergeWords().count ? MergeWords()[m] : @"none",
             @"dirty": @(self.dirty), @"untracked": @(self.untracked), @"stashes": @(self.stashes),
             @"notInDefault": @(self.notInDefault), @"behindDefault": @(self.behindDefault), @"unpushed": @(self.unpushed), @"ahead": @(self.ahead),
             @"behind": @(self.behind), @"onRemote": @(self.onRemote),
             @"lastCommit": self.lastCommit ? @(self.lastCommit.timeIntervalSince1970) : NSNull.null, @"subject": self.subject ?: NSNull.null};
}

- (NSString *)description { return [NSString stringWithFormat:@"<MMGitFacts %@>", self.json]; }

@end

#pragma mark - git's own files

/// The most of git's own files that is read: far past any packed-refs or config git writes. A bigger one is not read.
static const NSUInteger kGitFileMax = 256u * 1024 * 1024;

// Issue #116: git's files are bytes, and a fact read from one that cannot be read is not known, never none.
//
//   the file is                                 what it gives
//   missing, or a link to nothing               none: no stash, no such ref, no config section
//   there and read                              its lines, split on the byte \n, a \r before it dropped. A byte that
//                                               starts no UTF-8 sequence, and a NUL, reads as U+FFFD, so the line
//                                               still counts and a name in it still shows
//   there and not read: a pipe, past the cap,   kUnread: the stash count is -1, HEAD and the commits on it are not
//   no permission, a read error                 known, no default branch, and the remote branch is not gone
//   a ref name with U+FFFD or a NUL             shown, and never made a path or a git argument: Resolve gives kUnread
//
// Counts and which refs exist come from the lines alone. A name is decoded only to be shown or compared.

/// What a file that is there and cannot be read gives, and the sha of a ref that cannot be known. Compared by pointer.
static NSString *const kUnread = @"(not read)";

/// YES when why, the errno of the stat or read that found no file, says nothing is there: the one case a file git did
/// not write is none. A link to nothing is none too, as git's own fopen finds it. dirToo, for a loose ref: a folder
/// there is no ref, as git reads it, since it holds refs below that name.
static BOOL Missing(int why, BOOL dirToo) { return why == ENOENT || why == ENOTDIR || (dirToo && why == EISDIR); }

/// The length of the UTF-8 sequence at s, or 0 when none starts there: the strict rules Foundation decodes by, with
/// no overlong form, no surrogate and nothing past U+10FFFF. A NUL counts as none.
static NSUInteger UTF8Run(const unsigned char *s, NSUInteger n) {
    unsigned char c = s[0], lo = 0x80, hi = 0xBF;
    NSUInteger len;
    if (c < 0x80) return c ? 1 : 0;
    if (c >= 0xC2 && c <= 0xDF) len = 2;
    else if (c >= 0xE0 && c <= 0xEF) { len = 3; if (c == 0xE0) lo = 0xA0; if (c == 0xED) hi = 0x9F; }
    else if (c >= 0xF0 && c <= 0xF4) { len = 4; if (c == 0xF0) lo = 0x90; if (c == 0xF4) hi = 0x8F; }
    else return 0;
    if (n < len || s[1] < lo || s[1] > hi) return 0;
    for (NSUInteger i = 2; i < len; i++) if (s[i] < 0x80 || s[i] > 0xBF) return 0;
    return len;
}

/// n bytes as text, never nil. *lossy, when given, turns YES when a byte is not UTF-8 or is a NUL: each such byte
/// reads as U+FFFD, and the rest as it is.
static NSString *Text(const unsigned char *b, NSUInteger n, BOOL *lossy) {
    if (!n) return @"";
    if (!memchr(b, 0, n)) {
        NSString *s = [[NSString alloc] initWithBytes:b length:n encoding:NSUTF8StringEncoding];
        if (s) return s;
    }
    if (lossy) *lossy = YES;
    static const unsigned char fffd[] = {0xEF, 0xBF, 0xBD};
    NSMutableData *d = [NSMutableData dataWithCapacity:n + 16];
    for (NSUInteger i = 0; i < n;) {
        NSUInteger k = UTF8Run(b + i, n - i);
        if (k) { [d appendBytes:b + i length:k]; i += k; } else { [d appendBytes:fffd length:3]; i++; }
    }
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (s) return s;
    d.length = 0;   // were Foundation stricter than UTF8Run: ASCII alone, and U+FFFD for every other byte
    for (NSUInteger i = 0; i < n; i++) { if (b[i] && b[i] < 0x80) [d appendBytes:b + i length:1]; else [d appendBytes:fffd length:3]; }
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
}

NSString *MMGitText(const unsigned char *b, NSUInteger n, BOOL *lossy) { return Text(b, n, lossy); }

/// A file's lines, split on the byte \n, each with a \r before the \n dropped, as git's config reader drops it.
static NSArray<NSString *> *FileLines(NSData *data) {
    const unsigned char *b = data.bytes;
    NSUInteger n = data.length;
    NSMutableArray *out = [NSMutableArray new];
    if (!n) return out;
    // The usual file, all UTF-8 with no NUL, decodes once as before.
    NSString *whole = memchr(b, 0, n) ? nil : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (whole) {
        for (NSString *l in [whole componentsSeparatedByString:@"\n"]) [out addObject:[l hasSuffix:@"\r"] ? [l substringToIndex:l.length - 1] : l];
        return out;
    }
    for (NSUInteger i = 0; i < n;) {
        const unsigned char *nl = memchr(b + i, '\n', n - i);
        NSUInteger end = nl ? (NSUInteger)(nl - b) : n, len = end - i;
        if (len && b[i + len - 1] == '\r') len--;
        [out addObject:Text(b + i, len, NULL)];
        i = end + 1;
    }
    return out;
}

/// NO for a name with U+FFFD or a NUL: it stands for bytes it does not hold, so it never builds a path or a git argument.
static BOOL NameUsable(NSString *s) {
    static NSCharacterSet *bad; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *c = [NSMutableCharacterSet new];
        [c addCharactersInRange:NSMakeRange(0, 1)]; [c addCharactersInRange:NSMakeRange(0xFFFD, 1)];
        bad = c;
    });
    return [s rangeOfCharacterFromSet:bad].location == NSNotFound;
}

/// A small file's text, trimmed, or nil: HEAD or a ref. A file that names a path reads through PathLine. Text that
/// is not UTF-8, or holds a NUL, would build a path, so it reads as nil, issue #116, except a symbolic ref,
/// "ref: <name>": its name is shown, so it
/// reads with U+FFFD for each such byte, and Resolve never makes a path of it. *unread, when given, turns YES when the
/// file is there and gives no text, and a ref's folder is no file, as Missing says. Issue #54: open and read, since
/// Foundation's file read cost most of a warm walk of 300 worktrees, which reads about 15 such files each. Issues #81
/// and #96: through MMReadPlain, so only a plain file is opened, and a named pipe under one of those names, as a .git
/// in a folder that is scanned can be, is not read.
static NSString *Line(NSString *path, BOOL *unread, BOOL ref, int *why) {
    int code = 0;
    NSData *d = MMReadPlainWhy(path, kGitFileMax, MMPlainWhole, &code);
    BOOL lossy = NO;
    NSString *s = d ? Text(d.bytes, d.length, &lossy) : nil;
    if (lossy && !(d.length >= 5 && !memcmp(d.bytes, "ref: ", 5))) s = nil;
    if (unread) *unread = d ? !s : !Missing(code, ref);
    if (why) *why = code;
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

NSString *MMReadLine(NSString *path, int *why) { return Line(path, NULL, NO, why); }

/// A file git reads as one path, a .git file, commondir or a worktree's gitdir, read as git reads it: the whole text,
/// with only the \n and \r at its end dropped (read_gitfile_gently, get_common_dir_noenv). Issue #318: a space at
/// either end stays part of the path, so "gitdir: /repos/admin " names the git dir git uses, never /repos/admin, and
/// the pin and the identity are about that one. nil, *unread and *why as Line gives them.
static NSString *PathLineWhy(NSString *path, BOOL *unread, int *why) {
    int code = 0;
    NSData *d = MMReadPlainWhy(path, kGitFileMax, MMPlainWhole, &code);
    BOOL lossy = NO;
    NSString *s = d ? Text(d.bytes, d.length, &lossy) : nil;
    if (lossy) s = nil;
    if (unread) *unread = d ? !s : !Missing(code, NO);
    if (why) *why = code;
    NSUInteger n = s.length;
    while (n && ([s characterAtIndex:n - 1] == '\n' || [s characterAtIndex:n - 1] == '\r')) n--;
    return [s substringToIndex:n];
}

static NSString *PathLine(NSString *path, BOOL *unread) { return PathLineWhy(path, unread, NULL); }

NSString *MMReadPathLine(NSString *path, int *why) { return PathLineWhy(path, NULL, why); }

/// Issue #318: text, a path git read from a file, taken as git takes it: absolute only when it starts with /, else
/// relative to base. "~/admin" is base/~/admin, never under $HOME, so isAbsolutePath, which says yes to a tilde, and
/// the tilde expansion that follows it are not used. nil for empty text: git refuses it, and appended to base it
/// would name base itself.
NSString *MMGitPathAt(NSString *base, NSString *text) {
    if (!text.length || !base.length) return nil;
    return ([text hasPrefix:@"/"] ? text : [base stringByAppendingPathComponent:text]).stringByStandardizingPath;
}

/// mtime, size and inode, or "-" when the file is missing. A rewrite of the file always moves it. *why, when given, is
/// the errno of a stat that failed.
static NSString *StampWhy(NSString *path, int *why) {
    struct stat st;
    const char *p = path.fileSystemRepresentation;
    if (!p || stat(p, &st) != 0) { if (why) *why = p ? errno : EINVAL; return @"-"; }
    return [NSString stringWithFormat:@"%ld.%09ld:%lld:%llu", (long)st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec,
            (long long)st.st_size, (unsigned long long)st.st_ino];
}

static NSString *Stamp(NSString *path) { return StampWhy(path, NULL); }

static BOOL IsSha(NSString *s) {
    if (s.length != 40 && s.length != 64) return NO;
    static NSCharacterSet *notHex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ notHex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet; });
    return [s rangeOfCharacterFromSet:notHex].location == NSNotFound;
}

/// A file git rewrites whole, parsed once per stamp and kept per path; a missing one parses as no bytes. #96, #116: one
/// there and not read, a pipe among them, gives kUnread, never waits and is read again. #120: a rewrite in place can
/// keep size, inode and mtime, so the fresh read before an action, on core.git.fresh, never takes the memo's answer.
static id Parsed(NSString *path, id (^parse)(NSData *bytes)) {
    static NSMutableDictionary<NSString *, NSArray *> *memo; static dispatch_once_t once;
    dispatch_once(&once, ^{ memo = [NSMutableDictionary new]; });
    int why = 0;
    NSString *stamp = StampWhy(path, &why);
    if ([stamp isEqualToString:@"-"]) return Missing(why, NO) ? parse(NSData.data) ?: NSNull.null : kUnread;
    if (!MMGitOnFreshRead()) @synchronized (memo) {
        NSArray *hit = memo[path];
        if ([hit[0] isEqualToString:stamp]) return hit[1];
    }
    NSData *bytes = MMReadPlainWhy(path, kGitFileMax, MMPlainWhole, &why);
    if (!bytes) return Missing(why, NO) ? parse(NSData.data) ?: NSNull.null : kUnread;
    id value = parse(bytes) ?: NSNull.null;
    @synchronized (memo) {
        if (memo.count > 512) [memo removeAllObjects];
        memo[path] = @[stamp, value];
    }
    return value;
}

/// packed-refs as ref name to sha, or kUnread. A name that is not UTF-8 is kept with U+FFFD, and no lookup asks for it.
static id PackedRefs(NSString *common) {
    return Parsed([common stringByAppendingPathComponent:@"packed-refs"], ^id(NSData *bytes) {
        const unsigned char *raw = bytes.bytes;
        if (bytes.length && raw[bytes.length - 1] != '\n') return kUnread;
        NSMutableDictionary *refs = [NSMutableDictionary new];
        for (NSString *line in FileLines(bytes)) {
            if (!line.length || [line hasPrefix:@"#"]) continue;
            if ([line hasPrefix:@"^"]) {
                if (!IsSha([line substringFromIndex:1])) return kUnread;
                continue;
            }
            NSRange sp = [line rangeOfString:@" "];
            if (sp.location == NSNotFound || NSMaxRange(sp) == line.length) return kUnread;
            NSString *sha = [line substringToIndex:sp.location];
            if (!IsSha(sha)) return kUnread;
            refs[[line substringFromIndex:NSMaxRange(sp)]] = sha;
        }
        return refs;
    });
}

/// The sha a ref names, from the loose file or packed-refs, following a symbolic ref twice at most. nil when no such
/// ref is there. kUnread when it cannot be known, issue #116: a name NameUsable refuses, a loose file or a packed-refs
/// that is there and not read, a loose file or a packed line that names no sha, or a loop.
static NSString *Resolve(NSString *common, NSString *ref, int depth) {
    if (!ref.length || depth > 3 || [ref containsString:@".."] || !NameUsable(ref)) return kUnread;
    BOOL unread = NO;
    NSString *line = Line([common stringByAppendingPathComponent:ref], &unread, YES, NULL);
    if (unread) return kUnread;
    if ([line hasPrefix:@"ref: "]) return Resolve(common, [line substringFromIndex:5], depth + 1);
    if (line) return IsSha(line) ? line : kUnread;
    id packed = PackedRefs(common);
    if (![packed isKindOfClass:NSDictionary.class]) return kUnread;
    NSString *sha = Str(packed[ref]);
    return !sha || IsSha(sha) ? sha : kUnread;
}

/// A config file's items, MMGitConfigItems, parsed once per stamp. NSNull for a file git refuses, kUnread for one
/// that is there and not read, no items for a missing one.
static id ConfigItems(NSString *path) {
    return Parsed(path, ^id(NSData *bytes) { return MMGitConfigItems(bytes, path); });
}

/// The stash entries made on branch (or on detached HEAD), from logs/refs/stash. -1 when the log is
/// there and cannot be read, issue #116. A line that is not UTF-8 still counts, its subject read with U+FFFD, so a
/// branch whose name is not UTF-8 matches its own entries, and at worst those of a name that reads the same: more,
/// never fewer.
static NSInteger StashesOn(NSString *common, NSString *branch) {
    id lines = Parsed([common stringByAppendingPathComponent:@"logs/refs/stash"], ^id(NSData *bytes) {
        NSMutableArray *subjects = [NSMutableArray new];
        for (NSString *line in FileLines(bytes)) {
            NSRange tab = [line rangeOfString:@"\t"];
            if (tab.location != NSNotFound) [subjects addObject:[line substringFromIndex:NSMaxRange(tab)]];
        }
        return subjects;
    });
    if (![lines isKindOfClass:NSArray.class]) return -1;
    NSString *wip = [NSString stringWithFormat:@"WIP on %@:", branch], *on = [NSString stringWithFormat:@"On %@:", branch];
    NSInteger n = 0;
    for (NSString *s in lines) if ([s hasPrefix:wip] || [s hasPrefix:on]) n++;
    return n;
}

/// The git dir and the common dir of the checkout at path, read from its .git, or nil.
NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path) {
    NSString *dotgit = [path stringByAppendingPathComponent:@".git"];
    struct stat st;   // stat, not NSFileManager, issue #54: once per worktree on every walk
    if (stat(dotgit.fileSystemRepresentation, &st) != 0) return nil;
    if (S_ISDIR(st.st_mode)) return @{@"gitDir": dotgit, @"common": dotgit};
    NSString *line = PathLine(dotgit, NULL);
    if (![line hasPrefix:@"gitdir: "]) return nil;
    NSString *gitDir = MMGitPathAt(path, [line substringFromIndex:8]);   // nil for an empty gitdir, as git refuses it
    if (!gitDir) return nil;
    if (stat(gitDir.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return nil;
    BOOL unread = NO;
    NSString *common = PathLine([gitDir stringByAppendingPathComponent:@"commondir"], &unread);
    if (unread) return nil;   // issue #116: a commondir there and not read is not a submodule's
    if (!common.length) return @{@"gitDir": gitDir, @"common": gitDir};   // a submodule keeps its own refs
    common = MMGitPathAt(gitDir, common);
    if (stat(common.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) return nil;
    return @{@"gitDir": gitDir, @"common": common};
}

/// Issue #318: which checkout and which git dir dirs are about, read with stat, never compared as text. The checkout
/// folder, its .git entry with its type, the git dir and the common dir, each by dev:ino. A linked worktree's git dir
/// must point back, through its gitdir file, at this folder's own .git, so a copied checkout is not the original.
/// nil when any of it cannot be read or does not hold. dev is valid for one launch, so the text is never saved.
NSString *MMGitIdentityOf(NSString *path, NSDictionary<NSString *, NSString *> *dirs) {
    NSString *gitDir = dirs[@"gitDir"], *common = dirs[@"common"];
    if (!path.length || !gitDir.length || !common.length) return nil;
    NSString *dotgit = [path stringByAppendingPathComponent:@".git"];
    struct stat folder, entry, git, shared;
    if (stat(path.fileSystemRepresentation, &folder) != 0 || !S_ISDIR(folder.st_mode)) return nil;
    if (lstat(dotgit.fileSystemRepresentation, &entry) != 0) return nil;
    if (stat(gitDir.fileSystemRepresentation, &git) != 0 || !S_ISDIR(git.st_mode)) return nil;
    if (stat(common.fileSystemRepresentation, &shared) != 0 || !S_ISDIR(shared.st_mode)) return nil;
    if (![gitDir isEqualToString:common]) {
        // The back-pointer: <gitdir>/gitdir names the .git file git wrote for this worktree, relative to the git dir
        // with worktree.useRelativePaths. It must be this folder's .git, by inode, in whatever form it is written, and
        // its folder must be this folder: a .git hard-linked into another folder is the same file in another checkout.
        NSString *back = PathLine([gitDir stringByAppendingPathComponent:@"gitdir"], NULL);
        back = MMGitPathAt(gitDir, back);
        if (!back) return nil;
        struct stat mine, named, namedFolder;
        if (stat(dotgit.fileSystemRepresentation, &mine) != 0 || stat(back.fileSystemRepresentation, &named) != 0 ||
            mine.st_dev != named.st_dev || mine.st_ino != named.st_ino) return nil;
        if (stat(back.stringByDeletingLastPathComponent.fileSystemRepresentation, &namedFolder) != 0 ||
            namedFolder.st_dev != folder.st_dev || namedFolder.st_ino != folder.st_ino) return nil;
    }
    return [NSString stringWithFormat:@"%lld:%llu %lld:%llu:%o %lld:%llu %lld:%llu",
            (long long)folder.st_dev, (unsigned long long)folder.st_ino,
            (long long)entry.st_dev, (unsigned long long)entry.st_ino, (unsigned)(entry.st_mode & S_IFMT),
            (long long)git.st_dev, (unsigned long long)git.st_ino, (long long)shared.st_dev, (unsigned long long)shared.st_ino];
}

/// Issue #318, step 4: the key of the folder at path, the one name the kernel gives the opened folder through F_GETPATH.
/// A root that is a link, /tmp against /private/tmp and a firmlink such as /System/Volumes/Data/Users all fold into it,
/// where realpath keeps the firmlink form as given. nil when the folder cannot be opened.
NSString *MMGitFolderKeyOf(NSString *path) {
    if (!path.length) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return nil;
    char buf[MAXPATHLEN];
    BOOL ok = fcntl(fd, F_GETPATH, buf) == 0;
    close(fd);
    return ok ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:buf length:strlen(buf)] : nil;
}

/// The UUID of the volume that holds path, read now from its mount, never cached: a device number a remount gives
/// again may name another volume. dev must be path's device, as the identity read it. nil when it is not, or when the
/// volume has no UUID or it cannot be read.
static NSString *VolumeUUIDAt(NSString *path, long long dev) {
    struct stat st;
    struct statfs fs;
    if (stat(path.fileSystemRepresentation, &st) != 0 || (long long)st.st_dev != dev ||
        statfs(path.fileSystemRepresentation, &fs) != 0) return nil;
    struct attrlist want = {.bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_UUID};
    struct { uint32_t length; uuid_t uuid; } __attribute__((aligned(4), packed)) got;
    if (getattrlist(fs.f_mntonname, &want, &got, sizeof(got), 0) != 0 || uuid_is_null(got.uuid)) return nil;
    uuid_string_t text;
    uuid_unparse_upper(got.uuid, text);
    return @(text);
}

/// Issue #318, step 4: identity, as MMGitIdentityOf read it for the folder at path with dirs, in the form the git cache
/// keeps on disk. dev holds for one launch only, so each part keeps its inode with the UUID of its own volume: the
/// folder, its .git, which must lie on the folder's volume, the git dir and the common dir. nil, so no value is kept
/// as this checkout's across launches, when any part's volume has no UUID or it cannot be read.
NSString *MMGitSavedIdentity(NSString *identity, NSString *path, NSDictionary<NSString *, NSString *> *dirs) {
    NSArray<NSString *> *parts = [identity componentsSeparatedByString:@" "];
    NSString *gitDir = dirs[@"gitDir"], *common = dirs[@"common"];
    if (!identity.length || !path.length || !gitDir.length || !common.length || parts.count != 4) return nil;
    NSArray<NSString *> *at = @[path, path, gitDir, common];
    NSMutableArray<NSString *> *saved = [NSMutableArray new];
    NSString *folderDev = nil, *folderVolume = nil;
    for (NSUInteger i = 0; i < 4; i++) {
        NSRange colon = [parts[i] rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0) return nil;
        NSString *dev = [parts[i] substringToIndex:colon.location];
        // The .git entry lies in the folder, so on its volume: the same dev, the same UUID.
        NSString *volume = i == 1 ? ([dev isEqualToString:folderDev] ? folderVolume : nil) : VolumeUUIDAt(at[i], dev.longLongValue);
        if (!volume) return nil;
        if (i == 0) { folderDev = dev; folderVolume = volume; }
        [saved addObject:[NSString stringWithFormat:@"%@:%@", volume, [parts[i] substringFromIndex:NSMaxRange(colon)]]];
    }
    return [saved componentsJoinedByString:@" "];
}

/// Issue #318, step 2: GIT_DIR and GIT_WORK_TREE for the git a fresh read runs, so it reads the git dir dirs name and
/// cannot find another .git while it runs. Each is the real path, as git gives a git dir it finds itself through a
/// .git file, and a work tree, so an includeIf "gitdir:" matches as it does unpinned. Each must still be the folder
/// and git dir its text names, by dev:ino. git checks who owns a checkout only when it finds the git dir itself, so a
/// checkout or git dir another user owns gets no pin, as unpinned git refuses it. nil when any of it does not hold.
NSDictionary<NSString *, NSString *> *MMGitPinOf(NSString *path, NSDictionary<NSString *, NSString *> *dirs) {
    NSString *gitDir = dirs[@"gitDir"];
    if (!path.length || !gitDir.length) return nil;
    char tree[PATH_MAX], git[PATH_MAX];
    if (!realpath(path.fileSystemRepresentation, tree) || !realpath(gitDir.fileSystemRepresentation, git)) return nil;
    struct stat named, real, entry;
    uid_t me = geteuid();
    if (stat(path.fileSystemRepresentation, &named) != 0 || stat(tree, &real) != 0 || !S_ISDIR(real.st_mode) ||
        named.st_dev != real.st_dev || named.st_ino != real.st_ino || real.st_uid != me) return nil;
    if (lstat([path stringByAppendingPathComponent:@".git"].fileSystemRepresentation, &entry) != 0 || entry.st_uid != me) return nil;
    if (stat(gitDir.fileSystemRepresentation, &named) != 0 || stat(git, &real) != 0 || !S_ISDIR(real.st_mode) ||
        named.st_dev != real.st_dev || named.st_ino != real.st_ino || real.st_uid != me) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    return @{@"GIT_DIR": [fm stringWithFileSystemRepresentation:git length:strlen(git)],
             @"GIT_WORK_TREE": [fm stringWithFileSystemRepresentation:tree length:strlen(tree)]};
}

/// Everything git's files tell with no spawn, plus the stamps the fingerprints are made of. Issue #116: what cannot be
/// known is said so, never left out as none. headUnread: HEAD, or the sha its branch names, cannot be known, so the
/// history layer counts nothing as 0. upUnread: the upstream cannot be known, so it is not gone. stashes -1.
NSDictionary *MMGitReadFiles(NSString *gitDir, NSString *common) {
    NSMutableDictionary *f = [NSMutableDictionary new];
    BOOL headUnread = NO;
    NSString *line = Line([gitDir stringByAppendingPathComponent:@"HEAD"], &headUnread, NO, NULL);
    if ([line hasPrefix:@"ref: "]) {
        NSString *ref = [line substringFromIndex:5];
        if ([ref hasPrefix:@"refs/heads/"]) f[@"branch"] = [ref substringFromIndex:11];   // shown, U+FFFD and all
        NSString *sha = Resolve(common, ref, 0);
        if (sha == kUnread) headUnread = YES;
        else if (sha) f[@"head"] = sha;   // nil: a branch with no commit yet
    } else if (IsSha(line)) f[@"head"] = line;
    else headUnread = YES;
    if (headUnread) f[@"headUnread"] = @YES;
    f[@"index"] = Stamp([gitDir stringByAppendingPathComponent:@"index"]);

    // The default branch: origin/HEAD when the clone set it, else the usual names. One that cannot be known ends the
    // search, so no other name stands in for it.
    BOOL originUnread = NO;
    NSString *originHead = Line([common stringByAppendingPathComponent:@"refs/remotes/origin/HEAD"], &originUnread, YES, NULL);
    NSMutableArray *candidates = [NSMutableArray new];
    if ([originHead hasPrefix:@"ref: refs/"]) [candidates addObject:[originHead substringFromIndex:5]];
    if (!originUnread) [candidates addObjectsFromArray:@[@"refs/remotes/origin/main", @"refs/remotes/origin/master", @"refs/heads/main", @"refs/heads/master"]];
    for (NSString *ref in candidates) {
        NSString *tip = Resolve(common, ref, 0);
        if (tip == kUnread) break;
        if (!tip) continue;
        f[@"defRef"] = ref; f[@"defTip"] = tip;
        f[@"def"] = [ref hasPrefix:@"refs/remotes/"] ? [ref substringFromIndex:13] : [ref substringFromIndex:11];
        break;
    }

    // The upstream, as git's own config reader and @{upstream} give it, issue #118: MMGitConfig.m. A branch whose name
    // NameUsable refuses could read the section of another name that reads the same, so its upstream is not known.
    BOOL named = f[@"branch"] && NameUsable(f[@"branch"]);
    if ((f[@"branch"] && !named) || (headUnread && !f[@"branch"])) f[@"upUnread"] = @YES;
    // Issue #126: a detached HEAD has no upstream, but the same config decides whether the person's git can answer there,
    // so it is read for no branch, "", and only its "not known" counts.
    NSDictionary *up = named || !f[@"branch"]
        ? MMGitConfigUpstream(common, gitDir, f[@"branch"] ?: @"", ^id(NSString *p) { return ConfigItems(p); }) : nil;
    if (up[@"unknown"]) f[@"upUnread"] = @YES;
    else if (named && up[@"ref"]) {
        NSString *ref = up[@"ref"];
        f[@"up"] = up[@"up"]; f[@"upRef"] = ref;
        NSString *tip = Resolve(common, ref, 0);
        if (tip == kUnread) f[@"upUnread"] = @YES;
        else if (tip) f[@"upTip"] = tip;
        else f[@"gone"] = @YES;
    }
    f[@"fetched"] = Stamp([common stringByAppendingPathComponent:@"FETCH_HEAD"]);
    f[@"packed"] = Stamp([common stringByAppendingPathComponent:@"packed-refs"]);
    f[@"stashes"] = @(headUnread && !f[@"branch"] ? -1 : StashesOn(common, f[@"branch"] ?: @"(no branch)"));
    return f;
}

/// The status layer's fingerprint: HEAD and the index file. A change to a tracked file moves neither, so
/// MMRepoIndex drops this layer whenever FSEvents reports a change inside the worktree.
NSString *MMGitStatusFingerprint(NSDictionary *files) {
    return [NSString stringWithFormat:@"%@|%@", files[@"head"] ?: @"-", files[@"index"] ?: @"-"];
}

/// The history layer's fingerprint: everything the counts and the merge kind depend on.
NSString *MMGitHistoryFingerprint(NSDictionary *files, BOOL isMain) {
    // h3 invalidates merge results computed before both sides of the patch pipeline had to succeed.
    return [NSString stringWithFormat:@"h3|%@|%@|%@|%@|%@|%@|%@|%d", files[@"head"] ?: (files[@"headUnread"] ? @"?" : @"-"), files[@"defRef"] ?: @"-",
            files[@"defTip"] ?: @"-", files[@"upRef"] ?: @"-", files[@"upTip"] ?: @"-", files[@"fetched"] ?: @"-",
            files[@"packed"] ?: @"-", isMain];
}

#pragma mark - What git computes

static void Count(NSMutableDictionary *counts, NSString *key, NSInteger n) {
    if (!counts || !n) return;
    @synchronized (counts) { counts[key] = @([counts[key] integerValue] + n); }
}

/// git in dir, pinned to pin's git dir and work tree when pin is given, issue #318.
static NSString *Git(NSString *dir, NSArray *args, NSTimeInterval timeout, int *st, NSDictionary *pin, NSMutableDictionary *counts) {
    Count(counts, @"gitRuns", 1);
    return MMGitPinnedInput(dir, args, nil, timeout, pin, st);
}

/// Uncommitted and untracked counts from `git status`. -1 for both when git could not tell. pin, from MMGitPinOf, or nil.
NSDictionary *MMGitStatusOf(NSString *dir, NSDictionary *pin, NSMutableDictionary *counts) {
    int st = -1;
    NSString *out = Git(dir, @[@"status", @"--porcelain=v1", @"--untracked-files=normal", @"--ignore-submodules=dirty"], kGitStatus, &st, pin, counts);
    if (st != 0 || !out) return @{@"dirty": @(-1), @"untracked": @(-1)};
    NSInteger dirty = 0, untracked = 0;
    for (NSString *l in [out componentsSeparatedByString:@"\n"]) {
        if (l.length < 3) continue;
        if ([l hasPrefix:@"??"]) untracked++; else dirty++;
    }
    return @{@"dirty": @(dirty), @"untracked": @(untracked)};
}

static NSArray<NSString *> *Lines(NSString *s) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *l in [s componentsSeparatedByString:@"\n"]) if (l.length) [out addObject:l];
    return out;
}

/// "a\tb" from rev-list --left-right --count, as two numbers. NO when git failed.
static BOOL LeftRight(NSString *dir, NSString *range, NSInteger *left, NSInteger *right, NSDictionary *pin, NSMutableDictionary *counts) {
    int st = -1;
    NSString *out = Git(dir, @[@"rev-list", @"--left-right", @"--count", range, @"--"], kGitShort, &st, pin, counts);
    NSArray *p = [out componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (st != 0 || p.count < 2) return NO;
    *left = [p.firstObject integerValue]; *right = [p.lastObject integerValue];
    return YES;
}

// An older pipeline could store a failed comparison as an empty patch id.
static NSString * const MMPatchCacheFingerprint = @"pipefail";

static NSString *MMPatchIdFromCache(MMFactCache *cache, NSString *key) {
    id value = [cache changed:key fingerprint:MMPatchCacheFingerprint] ? nil : [cache peek:key];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

/// The patch id of every commit in shas, from the cache or computed now for the ones it has not seen.
/// A commit with an empty diff is stored as "", so it is not asked for again.
static NSDictionary<NSString *, NSString *> *PatchIds(NSString *dir, NSArray<NSString *> *shas, MMFactCache *cache,
                                                      NSDictionary *pin, NSMutableDictionary *counts) {
    NSMutableDictionary *ids = [NSMutableDictionary new];
    NSMutableArray *missing = [NSMutableArray new];
    for (NSString *c in shas) {
        NSString *v = MMPatchIdFromCache(cache, c);
        if (v) ids[c] = v; else [missing addObject:c];
    }
    if (!missing.count) return ids;
    Count(counts, @"gitRuns", 2);
    int st = -1;
    NSData *input = [[[missing componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSString *out = MMGitPinnedPatchIds(dir, @[@"diff-tree", @"--stdin", @"-p", @"--root", @"--no-color", @"--no-ext-diff", @"--no-renames"],
                                        input, kGitPatch, pin, &st);
    if (st != 0 || !out) return nil;
    for (NSString *line in Lines(out)) {
        NSArray *p = [line componentsSeparatedByString:@" "];
        if (p.count == 2) ids[p[1]] = p[0];
    }
    for (NSString *c in missing) {
        if (!ids[c]) ids[c] = @"";
        [cache setValue:ids[c] for:c fingerprint:MMPatchCacheFingerprint];
    }
    Count(counts, @"patchIdsComputed", (NSInteger)missing.count);
    return ids;
}

/// Patch or squash: every branch commit, or the branch's whole change as one patch, equals a default-branch
/// commit made since the merge base. Returns NO if Git could not finish the comparison.
static BOOL PatchOrSquash(NSString *dir, NSString *def, NSString *head, MMFactCache *cache, NSDictionary *pin,
                          NSMutableDictionary *counts, MMMergeKind *kind) {
    Count(counts, @"squashChecks", 1);
    int st = -1;
    NSString *base = Git(dir, @[@"merge-base", def, head], kGitShort, &st, pin, counts);
    if (st == 1) return YES;   // unrelated histories have no merge base
    if (st != 0 || !IsSha(base)) return NO;
    NSArray *onDefault = Lines(Git(dir, @[@"rev-list", @"--no-merges", [NSString stringWithFormat:@"--max-count=%lu", (unsigned long)kDefaultCommits],
                                          [NSString stringWithFormat:@"%@..%@", base, def], @"--"], kGitShort, &st, pin, counts));
    if (st != 0) return NO;
    if (!onDefault.count) return YES;   // the default branch did not move since the fork
    NSArray *onBranch = Lines(Git(dir, @[@"rev-list", @"--no-merges", [NSString stringWithFormat:@"--max-count=%lu", (unsigned long)kBranchCommits + 1],
                                         [NSString stringWithFormat:@"%@..%@", base, head], @"--"], kGitShort, &st, pin, counts));
    if (st != 0) return NO;
    BOOL perCommit = onBranch.count > 0 && onBranch.count <= kBranchCommits;
    NSDictionary *ids = PatchIds(dir, perCommit ? [onDefault arrayByAddingObjectsFromArray:onBranch] : onDefault, cache, pin, counts);
    if (!ids) return NO;
    NSMutableSet *defaultIds = [NSMutableSet new];
    for (NSString *c in onDefault) if ([ids[c] length]) [defaultIds addObject:ids[c]];
    if (!defaultIds.count) return YES;
    if (perCommit) {
        BOOL all = YES;
        for (NSString *c in onBranch) if (![ids[c] length] || ![defaultIds containsObject:ids[c]]) { all = NO; break; }
        if (all) { *kind = MMMergedPatch; return YES; }
    }
    // The whole change from the merge base, keyed by both ends, which never change for a pair of commits.
    NSString *key = [NSString stringWithFormat:@"%@..%@", base, head];
    NSString *whole = MMPatchIdFromCache(cache, key);
    if (!whole) {
        Count(counts, @"gitRuns", 2);
        NSString *out = MMGitPinnedPatchIds(dir, @[@"diff", @"--no-color", @"--no-ext-diff", @"--no-renames", base, head, @"--"], nil,
                                            kGitPatch, pin, &st);
        if (st != 0 || !out) return NO;
        whole = [out componentsSeparatedByString:@" "].firstObject ?: @"";
        whole = [whole stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [cache setValue:whole for:key fingerprint:MMPatchCacheFingerprint];
        Count(counts, @"patchIdsComputed", 1);
    }
    if (whole.length && [defaultIds containsObject:whole]) *kind = MMMergedSquash;
    return YES;
}

/// The history layer: last commit time, counts against the default branch, the upstream and the remotes,
/// and how the branch reached the default branch. The main checkout is never called merged. pin, from MMGitPinOf, or nil.
NSDictionary *MMGitHistoryOf(NSString *dir, NSDictionary *files, BOOL isMain, MMFactCache *patchIds, NSDictionary *pin,
                             NSMutableDictionary *counts) {
    NSString *head = files[@"head"];
    // No commit yet, or issue #116, a HEAD that cannot be known: its commits are not counted, and so not 0.
    if (!head) return [files[@"headUnread"] boolValue] ? @{@"merged": @"none", @"notInDefault": @(-1), @"unpushed": @(-1)}
                                                       : @{@"merged": @"none", @"notInDefault": @0, @"unpushed": @0};
    NSMutableDictionary *h = [NSMutableDictionary new];
    int st = -1;
    // The time and the subject in one run: the subject is the rest of the line after the time.
    NSString *ct = Git(dir, @[@"show", @"-s", @"--format=%ct %s", head, @"--"], kGitShort, &st, pin, counts);
    if (st == 0 && ct.longLongValue > 0) h[@"lastCommit"] = @(ct.longLongValue);
    NSRange space = [ct rangeOfString:@" "];
    if (st == 0 && space.location != NSNotFound) {
        NSString *subject = [[ct substringFromIndex:NSMaxRange(space)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        // At most 200 UTF-16 units, cut before a character that would not fit whole: half an emoji is a lone
        // surrogate, which no UTF-8 or JSON holds.
        if (subject.length > 200) subject = [subject substringToIndex:[subject rangeOfComposedCharacterSequenceAtIndex:200].location];
        if (subject.length) h[@"subject"] = subject;
    }
    NSInteger left = 0, right = 0;
    NSString *def = files[@"defTip"];
    if (def) {
        BOOL ok = LeftRight(dir, [NSString stringWithFormat:@"%@...%@", def, head], &left, &right, pin, counts);
        h[@"notInDefault"] = ok ? @(right) : @(-1);
        h[@"behindDefault"] = ok ? @(left) : @(-1);
    }
    if (files[@"upTip"] && LeftRight(dir, [NSString stringWithFormat:@"%@...%@", files[@"upTip"], head], &left, &right, pin, counts)) {
        h[@"behind"] = @(left); h[@"ahead"] = @(right);
    }
    NSString *n = Git(dir, @[@"rev-list", @"--count", head, @"--not", @"--remotes"], kGitShort, &st, pin, counts);
    h[@"unpushed"] = st == 0 ? @(n.integerValue) : @(-1);
    h[@"onRemote"] = @(st == 0 && n.integerValue == 0);

    MMMergeKind kind = MMMergedNone;
    NSInteger notIn = Int(h[@"notInDefault"], -1);
    if (!isMain && def && notIn == 0) kind = MMMergedAncestor;
    else if (!isMain && def && notIn > 0) {
        Git(dir, @[@"diff", @"--quiet", @"--no-ext-diff", def, head, @"--"], kGitShort, &st, pin, counts);
        if (st == 0) kind = MMMergedTree;
        else if (st != 1 || !PatchOrSquash(dir, def, head, patchIds, pin, counts, &kind)) return h;
    }
    h[@"merged"] = MergeWords()[kind];
    return h;
}
