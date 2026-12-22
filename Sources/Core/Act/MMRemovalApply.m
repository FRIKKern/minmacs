// Removal, MMRemoval.h: the wall and the only place Act deletes a file. What a Wrap Up stages, and how
// it is finished, put back and recovered after a crash, is below, since it deletes through the same one call.
// The real path of an item and the wall's places are in MMRemovalPath.m.
#import "Core/MMStabilization.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#import "Core/Store/MMStore.h"
#import "Core/Know/MMSizer.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#pragma mark - The wall

static BOOL Holds(NSString *folder, NSString *path) {
    if (!folder.length || !path.length) return NO;
    return [path isEqualToString:folder] || [path hasPrefix:[folder isEqualToString:@"/"] ? @"/" : [folder stringByAppendingString:@"/"]];
}
/// The count of names in a real path: 0 for /, 2 for /Users/me.
static NSInteger Depth(NSString *path) { return [path isEqualToString:@"/"] ? 0 : (NSInteger)[path componentsSeparatedByString:@"/"].count - 1; }

NSString *MMRemovalWallWhyNot(NSString *path, NSArray<NSString *> *asked, MMRemovalPlaces *places) {
    if (![path hasPrefix:@"/"]) return @"it has no full path";
    for (NSString *c in [path componentsSeparatedByString:@"/"]) if ([c isEqualToString:@".."] || [c isEqualToString:@"."]) return @"its path is not a real path";
    if (path.length > 1 && [path hasSuffix:@"/"]) return @"its path is not a real path";
    if (!places) return @"cannot verify where it lies";
    NSString *(^as)(NSString *) = ^NSString *(NSString *s) { return places.foldCase ? s.lowercaseString : s; };
    NSString *p = as(path), *home = as(places.home ?: @""), *support = as(places.support ?: @""), *volume = as(places.volume ?: @"");
    // 1. Only what the fresh finding named.
    BOOL named = NO;
    for (NSString *a in asked) if ([as(a) isEqualToString:p]) named = YES;
    if (!named) return @"no fresh finding names it";
    // 2. Never a volume's root, the home folder, MinMacs's own folder, or anything that holds one of them.
    if (!volume.length || !home.length) return @"cannot verify where it lies";
    if ([p isEqualToString:@"/"] || [p isEqualToString:volume]) return @"it is the root of a volume";
    if (Holds(p, home)) return @"it holds the home folder";
    if (support.length && Holds(p, support)) return @"it holds MinMacs's own folder";
    if (Holds([home stringByAppendingPathComponent:as(@".Trash")], p) ||
        Holds([volume stringByAppendingPathComponent:as(@".Trashes")], p)) return @"it is in the Trash";
    // 5. A check deletes only its own fixtures.
    if (places.testHome) {
        NSString *test = as(places.testHome);
        if (!test.length || !Holds(test, p) || [p isEqualToString:test]) return @"it is outside MINMACS_HOME, and a check deletes only its own fixtures";
        if (Holds([test stringByAppendingPathComponent:as(@"Trash")], p)) return @"it is in the Trash";
    }
    // 3. Inside the home folder: at least 2 levels down.
    if (Holds(home, p)) return Depth(p) - Depth(home) >= 2 ? nil : @"it is a folder at the top of the home folder";
    // 4. Anywhere else: at least 3 levels below the root of its own volume.
    if (!Holds(volume, p)) return @"cannot verify which volume holds it";
    return Depth(p) - Depth(volume) >= 3 ? nil : @"it is too near the top of its volume";
}

#pragma mark - The one place that deletes

static NSError *Problem(NSString *words) {
    return [NSError errorWithDomain:@"no.guerrilla.minmacs.removal" code:1 userInfo:@{NSLocalizedDescriptionKey: words}];
}

/// Why a look at an item that failed with errno e refuses it. Only a look the disk answered with "no such entry",
/// ENOENT, or "a name above it is not a folder", ENOTDIR, says it is gone. A folder above it that cannot be searched,
/// EACCES or EPERM, or any other failure, says nothing about the item, so it is never called gone, issue #98.
static NSString *LookWhyNot(int e, NSString *gone, NSString *unknown) {
    if (e == ENOENT || e == ENOTDIR) return gone;
    if (e == EACCES || e == EPERM) return [unknown stringByAppendingString:@": its folder could not be read"];
    return [NSString stringWithFormat:@"%@: %s", unknown, strerror(e)];
}

/// Why an item with no real path is refused. MMRemovalRealPath gives nil when the item is gone, and also when its
/// folder cannot be listed or searched: lstat tells the two apart, and only its "no such entry" says gone.
static NSString *NoRealPathWhyNot(NSString *path, NSString *gone, NSString *unknown) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) return unknown;
    return LookWhyNot(errno, gone, unknown);
}

/// Why the item at path may not be deleted for this record, or nil. *real is its real path. allowed stands in for
/// the record's "asked" list when a Wrap Up deletes what it staged itself.
static NSString *WhyNot(NSString *path, MMUndoRecord *record, NSArray<NSString *> *allowed, NSString **real) {
    if (![path hasPrefix:@"/"]) return @"it has no full path";
    NSString *r = MMRemovalRealPath(path);
    // It is there, or may be, and nothing says where: its folder cannot be listed or searched, or lists no one name
    // for it. So it stays.
    if (!r) return NoRealPathWhyNot(path, @"it is gone", @"MinMacs never deletes it: cannot verify where it lies");
    *real = r;
    NSMutableArray *asked = [NSMutableArray new];
    for (NSString *a in allowed ?: MMRecordStrings(record.payload, @"asked") ?: @[]) {
        NSString *x = MMRemovalRealPath(a);
        if (x) [asked addObject:x];
    }
    NSString *wall = MMRemovalWallWhyNot(r, asked, [MMRemovalPlaces placesFor:r]);
    return wall ? [@"MinMacs never deletes it: " stringByAppendingString:wall] : nil;
}

/// What every act says of a name that another item has taken.
static NSString *const kAnotherItem = @"another item lies there than the one MinMacs was to remove, so it stays";

static BOOL DirectoryStillAt(int fd, NSString *path);

/// YES when the held item is on the disk still, though a delete that was to take it went through: was is how it stood
/// before. An item with more names than one loses one of them.
static BOOL StillThere(const MMRemovalHeld *held, const struct stat *was) {
    struct stat now;
    char at[PATH_MAX];
    if (held->item < 0 || fstat(held->item, &now) != 0) return NO;
    if (!S_ISDIR(was->st_mode) && was->st_nlink > 1) return now.st_nlink >= was->st_nlink;
    return fcntl(held->item, F_GETPATH, at) == 0 && lstat(at, &now) == 0 && now.st_dev == was->st_dev && now.st_ino == was->st_ino;
}

/// Removes the item is from the open folder dir, where it lies at name, and nothing else. 0 when it went, else an
/// errno, ESTALE when another item lies at name. A symlink goes as a link. A folder is emptied through its own open
/// descriptor, checked to be that very folder, so names swapped above it never lead the delete into another tree. It
/// stops at the first name that cannot go, and never enters another volume.
/// The system deletes by name alone, so one window is left: between the look at a name and the call after it.
static int RemoveAt(int dir, const char *name, const struct stat *is) {
    struct stat now;
    if (fstatat(dir, name, &now, AT_SYMLINK_NOFOLLOW) != 0) return errno;
    if (now.st_dev != is->st_dev || now.st_ino != is->st_ino || (now.st_mode & S_IFMT) != (is->st_mode & S_IFMT)) return ESTALE;
    if (!S_ISDIR(now.st_mode)) {
        MM_TEST_STOP_TRASH("delete-name");
        return unlinkat(dir, name, 0) == 0 ? 0 : errno;
    }
    int fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno;
    DIR *list = fstat(fd, &now) == 0 && now.st_dev == is->st_dev && now.st_ino == is->st_ino ? fdopendir(fd) : NULL;
    if (!list) { close(fd); return ESTALE; }
    MM_TEST_STOP_TRASH("delete-tree");
    int failed = 0;
    // Read again until a pass removes nothing: a volume may skip names while others go.
    for (BOOL went = YES; went && !failed;) {
        went = NO;
        rewinddir(list);
        for (;;) {
            errno = 0;
            struct dirent *e = readdir(list);
            if (!e) { failed = errno; break; }
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            struct stat child;
            if (fstatat(fd, e->d_name, &child, AT_SYMLINK_NOFOLLOW) != 0) {
                if (errno == ENOENT) continue;
                failed = errno;
                break;
            }
            failed = child.st_dev != is->st_dev ? EXDEV : RemoveAt(fd, e->d_name, &child);
            if (failed) break;
            went = YES;
        }
    }
    closedir(list);   // closes fd as well
    if (failed) return failed;
    if (fstatat(dir, name, &now, AT_SYMLINK_NOFOLLOW) != 0) return errno;
    if (now.st_dev != is->st_dev || now.st_ino != is->st_ino) return ESTALE;
    return unlinkat(dir, name, AT_REMOVEDIR) == 0 ? 0 : errno;
}

/// Deletes the held item, which lies at real, in the held folder. Every delete of a person's file in Act is this one
/// call. The look after it says so when the held item is still there: then another one went in the window RemoveAt has.
static BOOL Unlink(const MMRemovalHeld *held, NSString *real, NSError **error) {
    if (!MMLegacyEffectsAllowed()) { if (error) *error = Problem(MMM0ReadOnlyReason); return 0; }
    struct stat was = held->st;
    if ((held->item >= 0 && fstat(held->item, &was) != 0) || !DirectoryStillAt(held->folder, real.stringByDeletingLastPathComponent) ||
        !MMRemovalHeldAt(held, held->folder, real.lastPathComponent)) { if (error) *error = Problem(kAnotherItem); return NO; }
    MM_TEST_STOP_TRASH("delete-now");
    int e = RemoveAt(held->folder, real.lastPathComponent.fileSystemRepresentation, &was);
    if (e && error) *error = Problem(e == ESTALE ? kAnotherItem : e == ENOENT ? @"it is gone" : @(strerror(e)));
    if (!e && StillThere(held, &was)) {
        if (error) *error = Problem(@"it is still there after the delete, so another item that took its name in that moment may have been deleted");
        return NO;
    }
    return e == 0;
}

static BOOL Stage(const MMRemovalHeld *hold, NSString *real, MMUndoRecord *record, NSError **error);

/// Holds the item at real for an act, or says why not: it must be the very item, in the very folder, that lay at path
/// when the record asked for it, and the folder must be the one the wall was asked about.
static NSString *HoldAskedWhyNot(NSString *real, NSString *path, MMUndoRecord *record, MMRemovalHeld *held) {
    if (!MMRemovalHold(real, held)) return NoRealPathWhyNot(real, @"it is gone", @"MinMacs never deletes it: cannot verify where it lies");
    if (MMRemovalHeldIs(held, MMRemovalAskedIdentity(record, path)) && DirectoryStillAt(held->folder, real.stringByDeletingLastPathComponent)) return nil;
    MMRemovalLetGo(held);
    return kAnotherItem;
}

BOOL MMRemovalApply(NSString *path, MMRemovalDecision *d, MMUndoRecord *record, NSError **error) {
    if (!MMLegacyEffectsAllowed()) { if (error) *error = Problem(MMM0ReadOnlyReason); return 0; }
    if (!path.length || !d || !record) { if (error) *error = Problem(@"cannot verify what to remove"); return NO; }
    if (![path hasPrefix:@"/"]) { if (error) *error = Problem(@"it has no full path"); return NO; }
    // Issue #113: never to the Trash by a path with a "." or ".." name, since MinMacs would not bring it back there.
    if (!d.deleteNow && ([path.pathComponents containsObject:@".."] || [path.pathComponents containsObject:@"."])) { if (error) *error = Problem(@"its path is not a real path"); return NO; }
    if (!d.deleteNow) return [MMUndo.shared trash:[NSURL fileURLWithPath:path] asked:MMRemovalAskedIdentity(record, path) record:record error:error] != nil;
    NSString *real = nil;
    NSString *why = WhyNot(path, record, nil, &real);
    MMRemovalHeld held = {.folder = -1, .item = -1};
    why = why ?: HoldAskedWhyNot(real, path, record, &held);
    if (why) { if (error) *error = Problem(why); return NO; }
    // A part of a Wrap Up: a later part may still refuse, so the item waits in a folder of MinMacs's own.
    if (record.parentRid.length) {
        @try { return Stage(&held, real, record, error); } @finally { MMRemovalLetGo(&held); }
    }
    struct stat st;
    NSError *e = nil;
    BOOL ok = Unlink(&held, real, &e);
    MMRemovalLetGo(&held);
    BOOL left = lstat(real.fileSystemRepresentation, &st) == 0;
    @synchronized (MMUndo.shared) {
        NSMutableArray *gone = [MMRecordList(record.payload, @"deleted") mutableCopy] ?: [NSMutableArray new];
        // A delete that stopped partway took some files, and the record says so.
        if (ok && !left) [gone addObject:@{@"path": real}];
        else [gone addObject:@{@"path": real, @"partial": @YES, @"error": e.localizedDescription ?: @"it could not be deleted"}];
        [MMUndo.shared note:record payload:@{@"deleted": gone}];
    }
    if (!ok && error) *error = e ?: Problem(@"it could not be deleted");
    return ok;
}

BOOL MMRemovalApplyCheckedTrash(NSString *path, MMClutterTrashCheck *check, MMRemovalDecision *d,
                                MMUndoRecord *record, NSError **error) {
    if (!MMLegacyEffectsAllowed()) { if (error) *error = Problem(MMM0ReadOnlyReason); return 0; }
    if (!check || !d || d.deleteNow || !record || ![path hasPrefix:@"/"] ||
        [path.pathComponents containsObject:@".."] || [path.pathComponents containsObject:@"."]) {
        if (error) *error = Problem(@"cannot verify what to move to the Trash");
        return NO;
    }
    return [MMUndo.shared trash:[NSURL fileURLWithPath:path] checked:check record:record error:error] != nil;
}

NSInteger MMRemovalApplyHeld(NSArray<NSString *> *paths, NSDictionary<NSString *, MMClutterTrashCheck *> *checks,
                             NSString *name, MMRemovalDecision *d, MMUndoRecord *record,
                             NSMutableArray<NSString *> *refused, NSError **error) {
    if (!MMLegacyEffectsAllowed()) { if (error) *error = Problem(MMM0ReadOnlyReason); return 0; }
    if (!paths.count || !d || !record) { if (error) *error = Problem(@"cannot verify what to remove"); return 0; }
    // Only to the Trash. A decision that deletes, which only a check's seam makes, takes no family this way.
    if (d.deleteNow) { if (error) *error = Problem(@"a family goes to the Trash or nowhere"); return 0; }
    NSMutableArray<NSString *> *go = [NSMutableArray arrayWithCapacity:paths.count];
    for (NSString *p in paths) {
        if (![p hasPrefix:@"/"] || [p.pathComponents containsObject:@".."] || [p.pathComponents containsObject:@"."]) {
            [refused addObject:[p.lastPathComponent stringByAppendingString:@": its path is not a real path"]];
            continue;
        }
        [go addObject:p];
    }
    if (!go.count) { if (error) *error = Problem(@"no member has a real path"); return 0; }
    return [MMUndo.shared trashMembers:go checked:checks asFolder:name record:record refused:refused error:error];
}

#pragma mark - What MinMacs empties from the Trash, Act/MMTrashPurge.h
//
//   checked item in a Trash ──exclusive rename──▶ .minmacs-purge-<tag>-<inode> beside it ──same file?──▶ deleted
//                                                                                        └─ no ──▶ renamed back
//
// The wall here is its own: the item lies directly in the person's Trash, or a check's own Trash, never the Trash
// itself, and it is the very file the caller's identity names, by inode and volume UUID, held open across the rename.

static BOOL Spelled(NSString *path);

/// How far the date added may lie past the recorded move: the list's time is written a moment after the rename.
static const NSTimeInterval kAddedSlack = 120;

/// When the held item came into the folder it is in, the date added that APFS keeps, read from the descriptor, so no
/// name can be swapped between the check and the read. A move into another folder sets it; a rename within the same
/// folder, as the aside below, keeps it. -1 when it cannot be read.
static NSTimeInterval AddedTime(int held) {
#ifdef MM_TESTS
    if (getenv("MINMACS_TEST_NO_ADDED_TIME")) return -1;
#endif
    struct attrlist al = {0};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_ADDEDTIME;
    struct { uint32_t length; struct timespec added; } __attribute__((packed)) buf;
    if (fgetattrlist(held, &al, &buf, sizeof buf, 0) != 0 || buf.length < sizeof buf) return -1;
    return (NSTimeInterval)buf.added.tv_sec + buf.added.tv_nsec / 1e9;
}

/// Why the item MinMacs moved at movedAt is not the one that lies in the Trash now by its date added, or nil. An item
/// the person put back and trashed again has the same inode, but came into the Trash later: it is theirs now.
static NSString *AddedWhyNot(int held, NSTimeInterval movedAt) {
    if (movedAt <= 0) return nil;
    NSTimeInterval added = AddedTime(held);
    if (added < 0) return @"cannot read when it was added to the Trash";
    if (added > movedAt + kAddedSlack) return @"it was put in the Trash again after MinMacs moved it there";
    return nil;
}

/// The rest of MMRemovalPurgeTrashed, on the item it holds. Every rename is relative to the held Trash.
static NSString *PurgeHeld(const MMRemovalHeld *held, NSString *real, NSDictionary *identity, NSString *tag, NSTimeInterval movedAt, BOOL dryRun, uint64_t *freed) {
    mode_t kind = held->st.st_mode;
    if (held->item < 0) return S_ISREG(kind) || S_ISDIR(kind) || S_ISLNK(kind) ? @"cannot hold it to check it" : @"it is a pipe, a socket or a device";
    if ((unsigned long long)held->st.st_ino != MMRecordNumber(identity, @"ino").unsignedLongLongValue)
        return @"another file is at its place in the Trash: its inode changed";
    if (!DirectoryStillAt(held->folder, real.stringByDeletingLastPathComponent)) return @"cannot verify where it lies";
    if (dryRun) {
        NSString *later = AddedWhyNot(held->item, movedAt);
        if (!later && freed) *freed = [MMSizer quick:real].freedIfDeleted;
        return later;
    }
    NSString *safeTag = [[tag componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet] componentsJoinedByString:@""];
    NSString *name = real.lastPathComponent, *aside = [NSString stringWithFormat:@".minmacs-purge-%@-%llu", safeTag.length ? safeTag : @"item", (unsigned long long)held->st.st_ino];
    if (renameatx_np(held->folder, name.fileSystemRepresentation, held->folder, aside.fileSystemRepresentation, RENAME_EXCL) != 0)
        return [NSString stringWithFormat:@"it could not be set aside to delete: %s", strerror(errno)];
    void (^back)(void) = ^{ (void)renameatx_np(held->folder, aside.fileSystemRepresentation, held->folder, name.fileSystemRepresentation, RENAME_EXCL); };
    if (!MMRemovalHeldAt(held, held->folder, aside)) {
        // Something else took the name between the check and the rename. It goes back, and nothing is deleted.
        back();
        return @"another file took its place in the Trash";
    }
    // The very file, held across the rename: was it in the Trash since MinMacs moved it, or put there again later?
    NSString *later = AddedWhyNot(held->item, movedAt);
    if (later) { back(); return later; }
    NSString *asidePath = [real.stringByDeletingLastPathComponent stringByAppendingPathComponent:aside];
    uint64_t size = [MMSizer quick:asidePath].freedIfDeleted;
    NSError *e = nil;
    if (!Unlink(held, asidePath, &e)) {
        // What is left of it goes back to its name in the Trash, where the person sees it, never hidden. Another item
        // that somebody put at the aside name is not MinMacs's to move.
        if (MMRemovalHeldAt(held, held->folder, aside)) back();
        return [@"it could not be deleted: " stringByAppendingString:e.localizedDescription ?: @"no reason given"];
    }
    if (freed) *freed = size;
    return nil;
}

NSString *MMRemovalPurgeTrashed(NSString *to, NSDictionary *identity, NSString *tag, NSTimeInterval movedAt, BOOL dryRun, uint64_t *freed, BOOL *gone) {
    if (!dryRun && !MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    if (freed) *freed = 0;
    if (gone) *gone = NO;
    if (!to.length || ![to hasPrefix:@"/"] || !Spelled(to) || !MMRecordNumber(identity, @"ino")) return @"cannot verify which file it is";
    struct stat st;
    if (lstat(to.fileSystemRepresentation, &st) != 0) {
        if (errno == ENOENT) { if (gone) *gone = YES; return @"it is no longer in the Trash"; }
        return @"cannot verify it: the Trash refused a look";
    }
    NSString *real = MMRemovalRealPath(to);
    if (!real) return @"cannot verify where it lies";
    NSString *testTrash = MMRemovalTestHome() ? (MMRemovalRealPath(MMTrashFolder() ?: @"") ?: @"") : nil;
    if (!MMPathLiesInTrash(real, MMRemovalRealPath(NSHomeDirectory()), getuid(), testTrash)) return @"it does not lie directly in the Trash";
    BOOL uuidUnread = NO;
    if (MMFileIsEntryCheck(real, identity, &uuidUnread) != 1)
        return uuidUnread ? @"cannot read the id of the volume that holds it" : @"another file is at its place in the Trash: its inode changed";
    MMRemovalHeld held;
    if (!MMRemovalHold(real, &held)) return @"cannot hold it to check it";
    @try { return PurgeHeld(&held, real, identity, tag, movedAt, dryRun, freed); } @finally { MMRemovalLetGo(&held); }
}

#pragma mark - What a Wrap Up stages
//
//   a part wants a delete ──rename──▶ staging folder ──┬─ every part went through ──▶ deleted, folder removed
//   (MMRemovalApply)                  of MinMacs's own └─ a part refused, or MinMacs stopped ──rename──▶ back where it was
//
// The staging folder is on the item's own volume, so staging is one rename and never a copy:
//   <support>/staged/<wrap up rid>/                     for an item on the support folder's volume
//   <folder that holds the worktree>/.minmacs-staged-<wrap up rid>/     for an item on another volume
// It holds a file .minmacs with the rid, a .gitignore that hides the folder from a repo it may sit in, and its own
// list of items, .minmacs-items, written before an item moves in: MMRemovalStaging.m.
// Nothing waits in the person's Trash, and MinMacs deletes nothing there.
// An item is staged only when its staging folder would itself pass the wall. Otherwise it stays where it is.

static uint64_t FreeOn(NSString *path) {
    struct statfs s;
    return statfs(path.fileSystemRepresentation, &s) == 0 ? (uint64_t)s.f_bavail * s.f_bsize : 0;
}
BOOL MMRemovalTestHome(void) { return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length > 0; }

/// YES when path is spelled as a real path is: full, with no "." or ".." name in it and no slash at its end.
static BOOL Spelled(NSString *path) {
    if (![path hasPrefix:@"/"] || (path.length > 1 && [path hasSuffix:@"/"])) return NO;
    for (NSString *c in [path componentsSeparatedByString:@"/"]) if ([c isEqualToString:@".."] || [c isEqualToString:@"."]) return NO;
    return YES;
}

NSString *MMRemovalStagedItemWhyNot(MMUndoRecord *r, NSString *stagedAt) {
    // Only a part of a Wrap Up stages, and only a Wrap Up that has a record says where its worktree was.
    if (!r.parentRid.length) return @"its record names no Wrap Up";
    MMUndoRecord *parent = [MMUndo.shared record:r.parentRid];
    if (!parent) return @"its Wrap Up has no record";
    if (!stagedAt.length || !Spelled(stagedAt)) return @"its path is not a real path";
    NSString *t = MMRemovalRealPath(stagedAt), *in = MMRecordString(r.payload, @"stagedIn");
    // A nil real path may also mean its folder cannot be listed or searched: then it may be there, and nothing says where.
    if (!t) return NoRealPathWhyNot(stagedAt, @"it is gone from the staging folder", @"cannot verify where it lies");
    // A record whose "stagedIn" cannot be read: the folder that holds the item now is asked the same questions.
    NSString *f = in ? MMRemovalRealPath(in) : t.stringByDeletingLastPathComponent;
    if (!f) return @"the record does not say where it was staged";
    NSString *support = MMRemovalRealPath(MMSupportDir());
    NSString *why = MMRemovalStagingWhyNot(t, f, r.parentRid, support);
    if (why) return why;
    if (!support.length || ![f isEqualToString:[[support stringByAppendingPathComponent:@"staged"] stringByAppendingPathComponent:r.parentRid]]) {
        // The hidden folder is only ever made beside the Wrap Up's worktree, StagingFolder. One of that name anywhere
        // else was not made by MinMacs. The worktree may be gone by now, so the folder that held it is asked.
        NSString *tree = MMRecordString(parent.payload, @"path");
        NSString *holder = tree.length > 1 && Spelled(tree) ? MMRemovalRealPath([tree.stringByDeletingLastPathComponent stringByAppendingString:@"/."]) : nil;
        if (!holder || ![holder isEqualToString:f.stringByDeletingLastPathComponent]) return @"its folder is not beside the worktree of this Wrap Up";
    }
    if (!MMRemovalStagingMarkerSays(f, r.parentRid)) return @"its folder was not made by MinMacs for this Wrap Up";
    // The folder's own marker, .gitignore and list are no items, whoever names them.
    if (MMRemovalStagingOwnName(t.lastPathComponent)) return @"it is the staging folder's own file, not an item";
    // The folder's own list must say that this part staged this very file. A record alone never does.
    NSDictionary *bound = MMRecordDict(MMRemovalStagingItems(f), t.lastPathComponent);
    if (!bound) return @"its staging folder does not say that MinMacs staged it";
    if (![MMRecordString(bound, @"part") isEqualToString:r.rid]) return @"another part of the Wrap Up staged it";
    BOOL unread = NO;
    if (MMFileIsEntryCheck(t, bound, &unread) != 1)
        return unread ? @"its volume's UUID cannot be read now, so MinMacs cannot tell it is the file that was staged" : @"it is not the file that was staged";
    return nil;
}

NSString *MMRemovalStagedEntryWhyNot(MMUndoRecord *r, NSDictionary *x) {
    NSString *to = MMRecordString(x, @"to"), *from = MMRecordString(x, @"from");
    // An entry that does not say where its item was is named by -[MMUndo moveBack:from:], which moves nothing for it.
    if (!to.length || !from.length) return nil;
    if (!Spelled(from)) return @"its old path is not a real path";
    struct stat st;
    // Nothing waits there, so nothing would move: moveBack says whether it is back already or gone.
    if (lstat(to.fileSystemRepresentation, &st) != 0) return nil;
    NSString *why = MMRemovalStagedItemWhyNot(r, to);
    if (why) return why;
    // It goes back only to the old path the folder's own list holds for it, not to one a record names.
    NSString *t = MMRemovalRealPath(to);
    NSString *was = MMRecordString(MMRecordDict(MMRemovalStagingItems(t.stringByDeletingLastPathComponent), t.lastPathComponent), @"from");
    if (!was || ![was isEqualToString:from]) return @"the record names another old path than the one it was staged from";
    return nil;
}

/// Why the staged entry x of record r may not be deleted, or nil: the very file that was staged, MMFileIsEntry, in
/// the staging folder MinMacs made for this Wrap Up, MMRemovalStagedItemWhyNot. An entry that does not say which
/// file it is is never deleted. *real is its real path.
static NSString *StagedWhyNot(NSDictionary *x, MMUndoRecord *r, NSString **real) {
    NSString *to = MMRecordString(x, @"to"), *folder = MMRecordString(r.payload, @"stagedIn");
    if (!to || !folder) return @"the record does not say where it was staged";
    struct stat st;
    if (lstat(to.fileSystemRepresentation, &st) != 0) return LookWhyNot(errno, @"it is gone", @"MinMacs never deletes it: cannot verify where it lies");
    BOOL unread = NO;
    int same = MMFileIsEntryCheck(to, x, &unread);
    if (same < 0) return @"the record does not say which file was staged";
    if (same == 0) return unread ? @"its volume's UUID cannot be read now, so MinMacs cannot tell it is the file that was staged" : @"it is not the file that was staged";
    NSString *why = MMRemovalStagedItemWhyNot(r, to);
    if (why) return why;
    NSString *t = MMRemovalRealPath(to);
    if (!t) return NoRealPathWhyNot(to, @"it is gone", @"MinMacs never deletes it: cannot verify where it lies");
    return WhyNot(t, r, @[t], real);
}

static BOOL DirectoryStillAt(int fd, NSString *path) {
    char real[PATH_MAX];
    struct stat held, expected;
    return fd >= 0 && fstat(fd, &held) == 0 && lstat(path.fileSystemRepresentation, &expected) == 0 &&
        held.st_dev == expected.st_dev && held.st_ino == expected.st_ino &&
        fcntl(fd, F_GETPATH, real) == 0 && [path isEqualToString:@(real)];
}

static int OpenStagingDirectory(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (DirectoryStillAt(fd, path)) return fd;
    if (fd >= 0) close(fd);
    return -1;
}

/// Removes only the staging folder's own metadata and then the empty directory. A file that arrives after the
/// listing keeps the directory in place.
void MMRemovalDropEmptyStagingFolder(NSString *folder, NSString *rid) {
    if (!MMLegacyEffectsAllowed()) return;
    NSString *f = MMRemovalRealPath(folder);
    if (!f || MMRemovalStagingWhyNot([f stringByAppendingPathComponent:@".minmacs"], f, rid, MMRemovalRealPath(MMSupportDir())) ||
        MMRemovalStagingFolderWhyNot(f, [MMRemovalPlaces placesFor:f])) return;
    int fd = OpenStagingDirectory(f);
    if (fd < 0) return;
    @try {
        if (!MMRemovalStagingMarkerSays(f, rid) || !MMRemovalStagingOwnFilesAreOurs(f)) return;
        NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:f error:nil];
        if (!names || !DirectoryStillAt(fd, f)) return;
        for (NSString *name in names) if (!MMRemovalStagingOwnName(name)) return;
        const char *metadata[] = {".minmacs-items", ".gitignore", ".minmacs"};
        for (NSUInteger i = 0; i < sizeof metadata / sizeof *metadata; i++)
            if (unlinkat(fd, metadata[i], 0) != 0 && errno != ENOENT) return;
        if (DirectoryStillAt(fd, f)) rmdir(f.fileSystemRepresentation);
    } @finally {
        close(fd);
    }
}

NSString *MMRemovalStagingFolderWhyNot(NSString *folder, MMRemovalPlaces *places) {
    // What would be deleted later is a file directly in the folder, so that path is what the wall is asked about now.
    NSString *item = [folder stringByAppendingPathComponent:@"0.item"];
    return MMRemovalWallWhyNot(item, @[item], places);
}

/// The staging folder for an item of this part, on the item's own volume. nil with *why when there is none.
static NSString *StagingFolder(NSString *real, MMUndoRecord *record, NSString **why) {
    struct stat item, s;
    if (lstat(real.fileSystemRepresentation, &item) != 0) { *why = LookWhyNot(errno, @"it is gone", @"cannot verify where it lies"); return nil; }
    NSString *rid = record.parentRid, *folder = nil;
    NSString *support = MMRemovalRealPath(MMSupportDir());
    // A check may ask for the folder beside the worktree, which a Mac with one volume would never use.
    BOOL beside = NO;
#ifdef MM_TESTS
    beside = MMRemovalTestHome() && getenv("MINMACS_STAGE_BESIDE") != NULL;
#endif
    if (!beside && support && stat(support.fileSystemRepresentation, &s) == 0 && s.st_dev == item.st_dev)
        folder = [[support stringByAppendingPathComponent:@"staged"] stringByAppendingPathComponent:rid];
    else {
        NSString *path = MMRecordString([MMUndo.shared record:rid].payload, @"path");
        NSString *tree = path ? MMRemovalRealPath(path) : nil;
        NSString *holder = tree.stringByDeletingLastPathComponent;
        if (holder.length > 1 && stat(holder.fileSystemRepresentation, &s) == 0 && s.st_dev == item.st_dev)
            folder = [holder stringByAppendingPathComponent:[@".minmacs-staged-" stringByAppendingString:rid]];
    }
    if (!folder) { *why = @"no folder of MinMacs's own is on its volume"; return nil; }
    // The wall is asked now, before anything moves. A staging folder where MinMacs could never delete, such as one
    // beside a worktree at the top of a volume, would strand the item, so the item is not staged at all.
    NSString *wall = MMRemovalStagingFolderWhyNot(folder, [MMRemovalPlaces placesFor:real]);
    if (wall) { *why = [@"its staging folder would lie where MinMacs never deletes: " stringByAppendingString:wall]; return nil; }
    return folder;
}

/// The identity of the item at to when it is the very file held open since before the rename, else nil: the open
/// file says which id it has now, and the item at to must have that one.
static NSDictionary *HeldAt(int held, NSString *to) {
    struct stat h;
    NSDictionary *now = held >= 0 && fstat(held, &h) == 0 ? MMFileIdentity(to) : nil;
    if (!now || [now[@"ino"] unsignedLongLongValue] != (unsigned long long)h.st_ino || [now[@"dev"] longLongValue] != (long long)h.st_dev) return nil;
    return now;
}

/// Returns the item through the verified directory, without following links or replacing a new arrival.
static NSString *MMRemovalReturnDisplacedItem(int dir, NSString *name, int held, struct stat original, NSString *path) {
    struct stat staged;
    NSString *why;
    if ((held >= 0 && fstat(held, &original) != 0) ||
        fstatat(dir, name.fileSystemRepresentation, &staged, AT_SYMLINK_NOFOLLOW) != 0 ||
        staged.st_dev != original.st_dev || staged.st_ino != original.st_ino) {
        why = @"it is not the file that was staged";
    } else {
        if (renameatx_np(dir, name.fileSystemRepresentation, AT_FDCWD, path.fileSystemRepresentation,
                         RENAME_EXCL | RENAME_NOFOLLOW_ANY) == 0) return nil;
        why = @(strerror(errno));
    }
    char actual[PATH_MAX];
    NSString *place = fcntl(dir, F_GETPATH, actual) == 0 ? [@(actual) stringByAppendingPathComponent:name] : @"MinMacs's staging folder";
    return [NSString stringWithFormat:@"%@ could not leave %@: %@", path.lastPathComponent, place, why];
}

/// The held folder's list and each part's undo record must agree before an earlier item goes back.
static void MMRemovalReturnEarlierItems(int dir, NSString *folder, NSString *currentName,
                                        MMUndoRecord *current, NSMutableArray<NSString *> *problems) {
    NSDictionary *items = MMRemovalStagingItemsAt(dir, NULL);
    if (!items) { [problems addObject:@"its staging folder's list could not be read"]; return; }
    for (NSString *name in items) {
        if ([name isEqualToString:currentName] || !name.length || [name containsString:@"/"] ||
            [name isEqualToString:@"."] || [name isEqualToString:@".."] || MMRemovalStagingOwnName(name)) continue;
        NSDictionary *bound = MMRecordDict(items, name);
        NSString *rid = MMRecordString(bound, @"part");
        MMUndoRecord *part = [rid isEqualToString:current.rid] ? current : [MMUndo.shared record:rid];
        NSString *to = [folder stringByAppendingPathComponent:name];
        NSString *from = MMRecordString(bound, @"from");
        if (![part.parentRid isEqualToString:current.parentRid] || part.moveDamage || !Spelled(from) ||
            ![MMRecordString(part.payload, @"stagedIn") isEqualToString:folder]) continue;
        NSMutableArray *staged = [MMRecordList(part.payload, @"staged") mutableCopy];
        if (!staged.count) continue;
        NSUInteger index = [staged indexOfObjectPassingTest:^BOOL(NSDictionary *entry, NSUInteger idx, BOOL *stop) {
            return [MMRecordString(entry, @"to") isEqualToString:to] && [MMRecordString(entry, @"from") isEqualToString:from] &&
                [MMRecordNumber(entry, @"ino") isEqual:MMRecordNumber(bound, @"ino")] &&
                [MMRecordNumber(entry, @"dev") isEqual:MMRecordNumber(bound, @"dev")];
        }];
        if (index == NSNotFound) continue;
        // This is the same held directory that staged the item, so its device and inode must still agree.
        struct stat original = { .st_dev = MMRecordNumber(bound, @"dev").longLongValue,
                                 .st_ino = MMRecordNumber(bound, @"ino").unsignedLongLongValue };
        NSString *problem = MMRemovalReturnDisplacedItem(dir, name, -1, original, from);
        if (problem) { [problems addObject:problem]; continue; }
        [staged removeObjectAtIndex:index];
        NSMutableArray *back = [MMRecordList(part.payload, @"movedBack") mutableCopy] ?: [NSMutableArray new];
        [back addObject:@{@"from": from, @"to": from}];
        NSMutableDictionary *payload = [part.payload mutableCopy];
        [payload addEntriesFromDictionary:@{@"staged": staged, @"movedBack": back}];
        if (!staged.count) [payload removeObjectForKey:@"stagedIn"];
        [MMUndo.shared replacePayload:payload forRecord:part];
        MMRemovalStagingForgetItem(dir, name);
    }
}

#ifdef MM_TESTS
static void MMRemovalTestReplaceStageDirectory(NSString *folder) {
    NSString *moved = [folder stringByAppendingString:@".moved"];
    if (renameatx_np(AT_FDCWD, folder.fileSystemRepresentation, AT_FDCWD, moved.fileSystemRepresentation, RENAME_EXCL) == 0)
        (void)mkdir(folder.fileSystemRepresentation, 0700);
}
#endif

/// One rename into the staging folder. When that cannot be, the item stays where it is, listed as "unstaged": it is
/// never copied and never deleted here. A directory that moves during the undo note aborts the Wrap Up.
/// hold is the item as it was asked for, with its folder, held across the rename: another item at its name stays.
static BOOL Stage(const MMRemovalHeld *hold, NSString *real, MMUndoRecord *record, NSError **error) {
    NSString *failure = MMRecordString(record.payload, @"stagingFailure");
    if (failure) { if (error) *error = Problem(failure); return NO; }
    struct stat st = hold->st;
    NSString *why = nil, *own = real.lastPathComponent;
    NSString *folder = StagingFolder(real, record, &why);
    // A part has one staging folder, "stagedIn", and every check of its items asks that one, issue #79. An item that
    // would wait in another, on another volume, stays where it is, so what the part staged before can still go back.
    NSString *was = MMRecordString(record.payload, @"stagedIn");
    if (folder && was && ![was isEqualToString:folder]) { why = @"it lies on another volume than what this part staged before"; folder = nil; }
    int dir = folder ? MMRemovalStagingMake(folder, record.parentRid) : -1;
    if (folder && dir < 0) why = @"its staging folder could not be made";
    BOOL drop = NO;
    if (dir >= 0) {
        // The item is held open across the rename to verify its identity afterwards, including links. Pipes, sockets
        // and devices are identified by lstat, issue #81.
        int held = hold->item;
        @try {
#ifdef MM_TESTS
            // A fixture takes the staging folder's name after its descriptor has been verified.
            const char *replace = MMRemovalTestHome() ? getenv("MINMACS_TEST_REPLACE_STAGE_DIR") : NULL;
            BOOL replaceAtRename = replace && strcmp(replace, "before-rename") == 0;
            if (replace && !replaceAtRename) MMRemovalTestReplaceStageDirectory(folder);
#endif
            NSUInteger n = MMRecordList(record.payload, @"staged").count;
            NSString *name;
            do { name = [NSString stringWithFormat:@"%lu.%@", (unsigned long)n++, real.lastPathComponent]; }
            while (fstatat(dir, name.fileSystemRepresentation, &(struct stat){0}, AT_SYMLINK_NOFOLLOW) == 0);
            NSString *to = [folder stringByAppendingPathComponent:name];
            // The list names the item before it moves, issue #75.
            NSDictionary *before = MMFileIdentity(real) ?: @{@"ino": @(st.st_ino), @"dev": @(st.st_dev)};
#ifdef MM_TESTS
            // A check has the list hold another id before the rename, as a volume that gives a moved file a new id would.
            if (getenv("MINMACS_TEST_ID_MOVES_ON_RENAME") && MMRemovalTestHome()) {
                NSMutableDictionary *other = [before mutableCopy];
                other[@"ino"] = @(st.st_ino + 1);
                before = other;
            }
#endif
            BOOL noted = MMRemovalStagingNoteItem(dir, name, real, record.rid, before);
#ifdef MM_TESTS
            // A fixture arrives at the reserved name between listing it and moving the item.
            const char *collision = MMRemovalTestHome() ? getenv("MINMACS_TEST_STAGE_COLLISION") : NULL;
            if (noted && collision) (void)linkat(AT_FDCWD, collision, dir, name.fileSystemRepresentation, 0);
#endif
            BOOL moved = NO;
            if (!noted) why = @"its staging folder's list could not be written";
            else if (!DirectoryStillAt(dir, folder)) why = @"its staging folder moved";
            else if (!MMRemovalHeldStill(hold, real)) why = kAnotherItem;
            else {
                MM_TEST_STOP_TRASH("stage-move");
#ifdef MM_TESTS
                if (replaceAtRename) MMRemovalTestReplaceStageDirectory(folder);
#endif
                // The held directory anchors the move, and an item that appeared at the destination stays there.
                moved = renameatx_np(hold->folder, own.fileSystemRepresentation, dir, name.fileSystemRepresentation, RENAME_EXCL) == 0;
                if (!moved) why = [NSString stringWithFormat:@"it could not move to the staging folder: %s", strerror(errno)];
                else if (!MMRemovalHeldAt(hold, dir, name) || MMRemovalHeldAt(hold, hold->folder, own)) {
                    // Another item took the name after the look, and that one moved. It goes back where it was, never
                    // over something that lies there now.
                    MM_TEST_STOP_TRASH("put-back");
                    if (renameatx_np(dir, name.fileSystemRepresentation, hold->folder, own.fileSystemRepresentation, RENAME_EXCL) != 0) {
                        // The list keeps the id of the item that was asked for, so nothing ever takes this one for it.
                        if (error) *error = Problem([NSString stringWithFormat:@"another item took its place, and could not leave %@: %s", to, strerror(errno)]);
                        return NO;
                    }
                    moved = NO;
                    why = kAnotherItem;
                }
            }
            if (moved) {
                NSDictionary *identity = nil;
                if (DirectoryStillAt(dir, folder)) {
#ifdef MM_TESTS
                    // A check stops MinMacs here, as a crash would, between the rename and the record.
                    if (getenv("MINMACS_TEST_STOP_AFTER_RENAME") && MMRemovalTestHome()) _exit(0);
                    // Or puts a fixture of its own in the item's place, as another process could right after the rename.
                    const char *swap = MMRemovalTestHome() ? getenv("MINMACS_TEST_SWAP_AFTER_RENAME") : NULL;
                    if (swap) (void)renameat(AT_FDCWD, swap, dir, name.fileSystemRepresentation);
#endif
                    // A volume can give the held file a new id, issue #79. Update the list only for that file, and
                    // only when the inode or device changed. Recovery keeps an item whose list id no longer matches.
                    NSDictionary *after = HeldAt(held, to);
                    if (after && (![after[@"ino"] isEqual:before[@"ino"]] || ![after[@"dev"] isEqual:before[@"dev"]])) (void)MMRemovalStagingNoteIdentity(dir, name, after);
                    // The record names the held item, never one that came to its place since.
                    identity = after ?: (held < 0 && MMRemovalHeldAt(hold, dir, name) ? MMFileIdentity(to) : nil);
                    identity = identity ?: @{@"ino": @(st.st_ino), @"dev": @(st.st_dev)};
                }
                @synchronized (MMUndo.shared) {
                    if (identity && DirectoryStillAt(dir, folder)) {
                        NSDictionary *prior = record.payload;
                        NSMutableArray *staged = [MMRecordList(prior, @"staged") mutableCopy] ?: [NSMutableArray new];
                        NSMutableDictionary *entry = [@{@"from": real, @"to": to} mutableCopy];
                        [entry addEntriesFromDictionary:identity];
                        [staged addObject:entry];
                        [MMUndo.shared note:record payload:@{@"staged": staged, @"stagedIn": folder}];
                        if (DirectoryStillAt(dir, folder)) return YES;
                        // Supersede the note before rollback, even if the old path cannot take the item back.
                        [MMUndo.shared replacePayload:prior forRecord:record];
                        NSMutableArray *problems = [NSMutableArray arrayWithObject:@"its staging folder moved"];
                        NSString *problem = MMRemovalReturnDisplacedItem(dir, name, held, st, real);
                        if (problem) [problems addObject:problem];
                        else MMRemovalStagingForgetItem(dir, name);
                        MMRemovalReturnEarlierItems(dir, folder, name, record, problems);
                        NSString *rollback = [problems componentsJoinedByString:@"; "];
                        // A cache part may otherwise report success if any of its other items moved.
                        [MMUndo.shared note:record payload:@{@"stagingFailure": rollback}];
                        if (error) *error = Problem(rollback);
                        return NO;
                    }
                }
                why = @"its staging folder moved";
                NSString *problem = MMRemovalReturnDisplacedItem(dir, name, held, st, real);
                if (problem) {
                    // Leave the list with the item if the old path cannot take it back.
                    if (error) *error = Problem(problem);
                    return NO;
                }
            }
            if (noted) MMRemovalStagingForgetItem(dir, name);
            drop = !moved && DirectoryStillAt(dir, folder);
        } @finally {
            close(dir);
        }
    }
    @synchronized (MMUndo.shared) {
        NSMutableArray *kept = [MMRecordList(record.payload, @"unstaged") mutableCopy] ?: [NSMutableArray new];
        [kept addObject:@{@"path": real, @"why": why ?: @"it could not be staged"}];
        [MMUndo.shared note:record payload:@{@"unstaged": kept}];
    }
    if (drop) MMRemovalDropEmptyStagingFolder(folder, record.parentRid);
    return YES;
}

/// Why the held item, which StagedWhyNot passed by its path, may not go, or nil: the entry and the list in the held
/// folder itself must both name the very item that is held, and it must still lie there.
static NSString *HeldStagedWhyNot(const MMRemovalHeld *held, NSString *real, NSDictionary *x) {
    NSDictionary *bound = MMRecordDict(MMRemovalStagingItemsAt(held->folder, NULL), real.lastPathComponent);
    NSNumber *ino = @(held->st.st_ino);
    BOOL same = [ino isEqual:MMRecordNumber(x, @"ino")] && [ino isEqual:MMRecordNumber(bound, @"ino")];
    return same && DirectoryStillAt(held->folder, real.stringByDeletingLastPathComponent) && MMRemovalHeldStill(held, real) ? nil : @"it is not the file that was staged";
}

/// Deletes what part r staged, or with only the one item staged at that path, each checked by StagedWhyNot first.
/// What cannot go stays staged, its entry noting why. *why gets the last reason. Returns the bytes freed.
static int64_t FinishPart(MMUndoRecord *r, NSString *only, NSString **why) {
    int64_t freed = 0;
    BOOL found = NO;
    NSMutableArray *left = [NSMutableArray new], *gone = [MMRecordList(r.payload, @"deleted") mutableCopy] ?: [NSMutableArray new];
    for (NSDictionary *x in MMRecordList(r.payload, @"staged")) {
        if (only && ![MMRecordString(x, @"to") isEqualToString:only]) { [left addObject:x]; continue; }
        found = YES;
        // Only the very file this Wrap Up staged, in the folder MinMacs made for it.
        NSString *real = nil, *no = StagedWhyNot(x, r, &real);
        MMRemovalHeld held = {.folder = -1, .item = -1};
        if (!no && !MMRemovalHold(real, &held)) no = NoRealPathWhyNot(real, @"it is gone", @"MinMacs never deletes it: cannot verify where it lies");
        if (!no) no = HeldStagedWhyNot(&held, real, x);
        NSString *holder = real.stringByDeletingLastPathComponent;
        uint64_t before = no ? 0 : FreeOn(holder);
        NSError *e = nil;
        if (!no && !Unlink(&held, real, &e)) no = e.localizedDescription ?: @"it could not be deleted";
        MMRemovalLetGo(&held);
        if (no) {
            // A delete that stopped partway leaves the rest of the item staged, and the entry says why.
            NSMutableDictionary *y = [x mutableCopy];
            y[@"why"] = no;
            [left addObject:y];
            if (why) *why = no;
            continue;
        }
        uint64_t after = FreeOn(holder);
        if (after > before) freed += (int64_t)(after - before);
        [gone addObject:@{@"path": MMRecordString(x, @"from") ?: @""}];
    }
    if (only && !found) { if (why) *why = @"the record does not list it"; return 0; }
    NSMutableDictionary *removal = [MMRecordDict(r.payload, @"removal") mutableCopy] ?: [NSMutableDictionary new];
    // Deleted only when every staged item went. What is left stays staged, and the part can still restore.
    if (!left.count) { removal[@"deleted"] = @YES; [removal removeObjectForKey:@"staged"]; }
    [MMUndo.shared note:r payload:@{@"staged": left, @"deleted": gone, @"removal": removal}];
    if (MMRecordString(r.payload, @"stagedIn")) MMRemovalDropEmptyStagingFolder(MMRecordString(r.payload, @"stagedIn"), r.parentRid);
    return freed;
}

int64_t MMRemovalFinishStaged(NSArray<MMUndoRecord *> *parts) {
    if (!MMLegacyEffectsAllowed()) return 0;
    int64_t freed = 0;
    for (MMUndoRecord *given in parts) {
        MMUndoRecord *r = [MMUndo.shared record:given.rid];
        // A record that cannot be read is never acted on: an entry that does not say where its item came from, a
        // list that is no list. -[MMUndoRecord damage] says which.
        if (r.state != MMUndoDone || !MMRecordList(r.payload, @"staged").count || r.damage) continue;
        // Nor is the part of a Wrap Up whose own record cannot be read: nobody can tell that its deletes had begun.
        if ([MMUndo.shared record:r.parentRid].damage) continue;
        freed += FinishPart(r, nil, NULL);
    }
    return freed;
}

/// Why a person's act on what part r staged must wait, or nil: its Wrap Up has not ended, so that Wrap Up may still
/// act on the same files, or recovery settles it at the next start.
static NSString *StillRuns(MMUndoRecord *r) {
    MMUndoRecord *parent = r.parentRid.length ? [MMUndo.shared record:r.parentRid] : nil;
    if (parent && parent.state == MMUndoPending) return MMRemovalOwnerAlive(parent) == 1 ? @"its Wrap Up still runs" : @"its Wrap Up has not ended";
    return nil;
}

NSString *MMRemovalDeleteStagedItem(MMUndoRecord *part, NSString *stagedAt, int64_t *freed) {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    MMUndoRecord *r = [MMUndo.shared record:part.rid];
    if (!r || !stagedAt.length) return @"the record does not list it";
    NSString *runs = StillRuns(r);
    if (runs) return runs;
    // Never on behalf of a record that cannot be read, its own or its Wrap Up's, or of a Wrap Up that has no record.
    if (r.damage || [MMUndo.shared record:r.parentRid].damage) return @"its record is damaged, so MinMacs does not delete it";
    if (!r.parentRid.length || ![MMUndo.shared record:r.parentRid]) return @"its Wrap Up has no record, so MinMacs does not delete it";
    if (r.state != MMUndoDone && r.state != MMUndoFailed) return @"its part has not ended";
    // One its record never named, issue #75: the folder's own list names it, and the same one check takes it in.
    if (MMRemovalAdoptStranded(r, nil)) r = [MMUndo.shared record:r.rid];
    NSString *why = nil;
    int64_t got = FinishPart(r, stagedAt, &why);
    if (freed) *freed = got;
    return why;
}

NSString *MMRemovalPutBackStagedItem(MMUndoRecord *part, NSString *stagedAt, NSString *path) {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    MMUndoRecord *r = [MMUndo.shared record:part.rid];
    if (!r || !stagedAt.length || !path.length) return @"the record does not list it";
    NSString *runs = StillRuns(r);
    if (runs) return runs;
    if (r.state != MMUndoDone && r.state != MMUndoFailed) return @"its part has not ended";
    // The record is written again below, so its body and its lists must read.
    if (r.moveDamage) return @"its record is damaged, so MinMacs does not move it";
    if (MMRemovalAdoptStranded(r, nil)) r = [MMUndo.shared record:r.rid];
    NSDictionary *x = nil;
    NSMutableArray *left = [NSMutableArray new];
    for (NSDictionary *e in MMRecordList(r.payload, @"staged")) {
        if (!x && [MMRecordString(e, @"to") isEqualToString:stagedAt]) x = e; else [left addObject:e];
    }
    if (!x) return @"the record does not list it";
    // It must wait in the staging folder MinMacs made for this Wrap Up, so a record never moves a file from elsewhere.
    NSString *no = MMRemovalStagedItemWhyNot(r, stagedAt);
    if (no) return no;
    if (!Spelled(path)) return @"its path is not a real path";
    // The very file that was staged goes, and never over something at path: -[MMUndo moveBack:from:].
    NSMutableDictionary *y = [x mutableCopy];
    y[@"from"] = path;
    NSString *problem = [MMUndo.shared moveBack:@[y] from:@"MinMacs's staging folder"];
    if (problem) return problem;
    NSMutableArray *moved = [MMRecordList(r.payload, @"movedBack") mutableCopy] ?: [NSMutableArray new];
    [moved addObject:@{@"from": MMRecordString(x, @"from") ?: @"", @"to": path}];
    [MMUndo.shared note:r payload:@{@"staged": left, @"movedBack": moved}];
    MMRemovalDropEmptyStagingFolder(MMRecordString(r.payload, @"stagedIn"), r.parentRid);
    return nil;
}

NSString *MMRemovalPutBack(NSArray<MMUndoRecord *> *parts) {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    NSMutableArray *problems = [NSMutableArray new];
    for (MMUndoRecord *given in parts.reverseObjectEnumerator) {
        MMUndoRecord *r = [MMUndo.shared record:given.rid];
        NSDictionary *p = r.payload;
        // Only a removal part that holds something: what it staged for a delete, and what it moved to the Trash to
        // keep. A part that failed midway had moved some of its files too, and those go back with the rest.
        // Only its lists need to read: a part whose removal field is damaged still has its items moved back. Only a
        // removal part stages, and a part that says it is one, readable or not, has its Trash items moved back too.
        // No Wrap Up part trashes without a "removal" today: MMRemovalApply and MMClutterAct note it first. The key
        // stays as a rule, so a part that sent something to the Trash for another reason, as a migration does, never
        // has it pulled back here. No test reaches it.
        BOOL holds = MMRecordList(p, @"staged").count || (MMRecordHas(p, @"removal") && MMRecordTrashed(p).count);
        if ((r.state != MMUndoDone && r.state != MMUndoFailed) || !holds) continue;
        // Nobody asked for this put-back: a Wrap Up, recovery or the sweep runs it. So only what the part moved aside
        // is moved back, -[MMUndo moveBackOnly:], each staged item to its exact old path and never over something
        // there. A record's restart command, relaunch, restorer, bundle and recovery copy are never run from here,
        // whatever the record holds: those are for the person's own Undo, -[MMUndo restore:].
        NSString *problem = [MMUndo.shared moveBackOnly:r.rid];
        if (problem) [problems addObject:[NSString stringWithFormat:@"%@: %@", r.subject ?: r.rid, problem]];
        else if (MMRecordString(p, @"stagedIn")) MMRemovalDropEmptyStagingFolder(MMRecordString(p, @"stagedIn"), r.parentRid);
    }
    return problems.count ? [problems componentsJoinedByString:@"; "] : nil;
}

#pragma mark - A family clean's own leftovers

BOOL MMRemovalDropEmptyTrashHolder(NSString *to, NSDictionary *identity) {
    if (!to.length || !Spelled(to)) return NO;
    NSString *real = MMRemovalRealPath(to);
    if (!real) return NO;
    NSString *testTrash = MMRemovalTestHome() ? (MMRemovalRealPath(MMTrashFolder() ?: @"") ?: @"") : nil;
    if (!MMPathLiesInTrash(real, MMRemovalRealPath(NSHomeDirectory()), getuid(), testTrash)) return NO;
    struct stat st;
    if (lstat(real.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode) || MMFileIsEntry(real, identity) != 1) return NO;
    // rmdir removes only an empty folder: one that holds anything stays where it is.
    return rmdir(real.fileSystemRepresentation) == 0;
}

void MMRemovalDropUndoLock(NSString *lock, int fd) {
    NSString *own = [MMSupportDir() stringByAppendingPathComponent:@"family-undo"];
    if (!lock.length || ![lock.stringByDeletingLastPathComponent isEqualToString:own] ||
        ![lock.pathExtension isEqualToString:@"lock"]) return;
    // Only while fd still holds the very file at that path, so a lock file another process made since stays.
    if (MMStoreFileStillAt(lock, fd)) (void)unlinkat(AT_FDCWD, lock.fileSystemRepresentation, 0);
}
