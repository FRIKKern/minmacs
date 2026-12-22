// Removal, MMRemoval.h: an item MinMacs sent to the Trash, or was sending there, that no record names,
// issue #113. -[MMUndo trash:record:error:] writes MinMacs's own list of what a record sent to the Trash,
// MMRemovalTrashList.m, before the move, moves, writes the list again with the Trash path, and only then the record's
// entry. A stop in between leaves an entry only that list names:
//
//   it stopped                    the list holds          so MinMacs knows                 it looks for the file
//   before the move               from, its id at from    only that it was sending it      at from, then in the Trash
//   after the move                from, its id at from    the same: the list cannot tell   at from, then in the Trash
//   after the list's second write from, to, its id there  that it had sent it to the Trash at from, at to, then the Trash
//
// Each look ends one of three ways: the very file is there, by inode and volume UUID, never by a name alone; MinMacs
// looked and it is not; or MinMacs could not look, as when the Trash refuses a look without Full Disk Access. Only
// the second says "not there". The words say each of these as it is. What the record itself names, by its old path
// and id, is its own at any Trash name, as when the person renamed it in the Trash. Two names of one file, hard links,
// share an id and not an old path, so the first being named never hides the second. An item found where another record names it, at
// that Trash path with that id, or where the Trash list of a record that still acts names it, is that record's. Each
// is left out here. A record whose Undo ran names nothing any more.
// Read only: nothing here moves, deletes or writes a file or a record. --waiting lists what is found in the Trash, and
// recovery's words say all of it, so the person puts it back from the Trash. Recovery never moves it, since the list
// would then be the only witness for a move out of the Trash, and anyone who can write the support folder can write it.
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static const int kThere = 1, kNotThere = 0, kUnlooked = -1, kNoVolumeId = -2;
static NSString *const kRefused = @"the Trash could not be read, so MinMacs cannot say whether it is there. macOS may refuse a look in the Trash without Full Disk Access";
static NSString *const kNoId = @"its volume's id cannot be read now, so MinMacs cannot say whether it is there";

/// The paths a fresh finding asked of r, spelled as -[MMUndo trash:record:error:] spells the item it moves.
static NSSet<NSString *> *Asked(MMUndoRecord *r) {
    NSMutableSet<NSString *> *out = [NSMutableSet new];
    for (NSString *a in MMRecordStrings(r.payload, @"asked") ?: @[]) if ([a hasPrefix:@"/"]) [out addObject:[NSURL fileURLWithPath:a].path];
    return out;
}

/// The id of the file an entry names, as text: its inode and its volume's UUID, or its device when it has no UUID.
static NSString *IdKey(NSDictionary *e) {
    NSNumber *ino = MMRecordNumber(e, @"ino"), *dev = MMRecordNumber(e, @"dev");
    NSString *vol = MMRecordString(e, @"vol");
    if (!ino || (!vol && !dev)) return nil;
    return vol ? [NSString stringWithFormat:@"%@ %@", ino, vol] : [NSString stringWithFormat:@"%@ dev %@", ino, dev];
}

/// A Trash path and an id together, as MMRemovalTrashNamed holds them.
static NSString *Named(NSString *to, NSString *key) { return [NSString stringWithFormat:@"%@ at %@", key, to]; }

NSSet<NSString *> *MMRemovalTrashNamed(NSArray<MMUndoRecord *> *records) {
    NSMutableSet<NSString *> *out = [NSMutableSet new];
    NSMutableDictionary<NSString *, MMUndoRecord *> *all = [NSMutableDictionary new];
    for (MMUndoRecord *r in records) if (r.rid.length) all[r.rid] = r;
    for (MMUndoRecord *r in records) {
        if (r.state == MMUndoRestored || r.moveDamage) continue;
        NSMutableArray<NSDictionary *> *named = [MMRecordTrashed(r.payload) mutableCopy] ?: [NSMutableArray new];
        // A record that still acts may have moved a file and listed it, and not yet named it: issue #113's third review.
        MMUndoRecord *parent = r.parentRid.length ? (all[r.parentRid] ?: [MMUndo.shared record:r.parentRid]) : nil;
        if (MMRemovalStillActs(r, parent)) [named addObjectsFromArray:MMRemovalTrashListItems(r.rid, NULL) ?: @[]];
        for (NSDictionary *x in named) {
            NSString *to = MMRecordString(x, @"to"), *key = IdKey(x);
            if (to.length && key) [out addObject:Named(to, key)];
        }
    }
    return out;
}

/// Whether the very file e names is at path: kThere, kNotThere once MinMacs looked and it is not, kUnlooked when the
/// look was refused or the entry gives no id, or kNoVolumeId when its volume's UUID cannot be read now.
static int At(NSString *path, NSDictionary *e) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return errno == ENOENT || errno == ENOTDIR ? kNotThere : kUnlooked;
    BOOL unread = NO;
    int same = MMFileIsEntryCheck(path, e, &unread);
    return same == 1 ? kThere : unread ? kNoVolumeId : same < 0 ? kUnlooked : kNotThere;
}

NSArray<NSString *> *MMRemovalTrashesOf(NSString *from, NSString *volumes) {
    NSMutableArray<NSString *> *out = [@[[NSHomeDirectory() stringByAppendingPathComponent:@".Trash"]] mutableCopy];
    if (![from hasPrefix:@"/"] || ![volumes hasPrefix:@"/"]) return out;
    // Issue #113: by the real path of the nearest folder of from that is still there, never by how from is spelled.
    // A link into a volume finds that volume's Trash, and a volume that is a link to the start disk adds none.
    NSString *real = nil;
    for (NSString *dir = from.stringByDeletingLastPathComponent; !real; dir = dir.stringByDeletingLastPathComponent) {
        real = MMRemovalRealPath([dir isEqualToString:@"/"] ? dir : [dir stringByAppendingString:@"/."]);
        if ([dir isEqualToString:@"/"]) break;
    }
    NSString *root = MMRemovalRealPath([volumes isEqualToString:@"/"] ? volumes : [volumes stringByAppendingString:@"/."]);
    if (!real || !root || ![real hasPrefix:[root stringByAppendingString:@"/"]]) return out;
    NSString *name = [real substringFromIndex:root.length + 1].pathComponents.firstObject;
    if (name.length && ![name isEqualToString:@"/"])
        [out addObject:[NSString stringWithFormat:@"%@/%@/.Trashes/%u", root, name, (unsigned)getuid()]];
    return out;
}

/// The Trash folders an item that was at from can lie in now: in a check the test home's own alone, else the
/// person's Trash, and the Trash of from's volume when its real path lies under /Volumes, MMRemovalTrashesOf.
static NSArray<NSString *> *TrashesFor(NSString *from) {
    NSString *test = MMTrashFolder();
    return test ? @[test] : MMRemovalTrashesOf(from, @"/Volumes");
}

/// The UUID of the volume that holds the folder open at dir, or nil. Read at the folder's own real path, and only
/// while that path is still this very folder, by device and inode, as MMFileIdentity reads it at an item's folder.
static NSString *VolumeOfFolder(int dir) {
#ifdef MM_TESTS
    // As MMFileIdentity's: a check can make the UUID unreadable. Only with MINMACS_HOME set.
    if (getenv("MINMACS_TEST_NO_VOLUME_UUID") && NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) return nil;
#endif
    char buf[PATH_MAX];
    struct stat st, now;
    if (fcntl(dir, F_GETPATH, buf) != 0 || fstat(dir, &st) != 0 || stat(buf, &now) != 0 || now.st_dev != st.st_dev || now.st_ino != st.st_ino) return nil;
    NSString *uuid = nil;
    [[NSURL fileURLWithPath:@(buf) isDirectory:YES] getResourceValue:&uuid forKey:NSURLVolumeUUIDStringKey error:nil];
    return [uuid isKindOfClass:NSString.class] && uuid.length ? uuid : nil;
}

/// Whether the very file e names is name, directly in the folder open at dir: looked up from dir, never through a
/// path, and never through a link. The same answers as At.
static int AtIn(int dir, NSString *name, NSDictionary *e) {
    NSNumber *ino = MMRecordNumber(e, @"ino");
    NSString *vol = MMRecordString(e, @"vol");
    if (!ino || (!vol && !MMRecordNumber(e, @"dev"))) return kUnlooked;
    if (!name.length || [name containsString:@"/"] || [name isEqualToString:@"."] || [name isEqualToString:@".."]) return kNotThere;
    struct stat st, here;
    if (fstatat(dir, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT || errno == ENOTDIR ? kNotThere : kUnlooked;
    if ((unsigned long long)st.st_ino != ino.unsignedLongLongValue) return kNotThere;
    if (!vol) return kThere;
    // It lies on the folder's volume, unless it is a mount of its own.
    if (fstat(dir, &here) != 0 || here.st_dev != st.st_dev) return kNotThere;
    NSString *now = VolumeOfFolder(dir);
    return !now ? kNoVolumeId : [now isEqualToString:vol] ? kThere : kNotThere;
}

/// Whether the very file e names is at rel, a path under the Trash open at trash: each folder on the way opened for
/// search from the one above it, never through a link, then AtIn. A look a folder refuses is kUnlooked, and a volume
/// id that cannot be read kNoVolumeId, as At says them. Only directly in the Trash is it where MinMacs left it, so a
/// match deeper down is kNotThere.
static int AtUnder(int trash, NSString *rel, NSDictionary *e) {
    NSArray<NSString *> *names = [rel componentsSeparatedByString:@"/"];
    for (NSString *n in names) if (!n.length || [n isEqualToString:@"."] || [n isEqualToString:@".."]) return kNotThere;
    int fd = trash;
    for (NSUInteger i = 0; i + 1 < names.count; i++) {
        int next = openat(fd, names[i].fileSystemRepresentation, O_SEARCH | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        int err = errno;
        if (fd != trash) close(fd);
        if (next < 0) return err == ENOENT || err == ENOTDIR || err == ELOOP ? kNotThere : kUnlooked;
        fd = next;
    }
    int at = AtIn(fd, names.lastObject, e);
    if (fd != trash) close(fd);
    return names.count > 1 && at == kThere ? kNotThere : at;
}

int MMRemovalTrashOpen(NSString *trash, NSString **why) {
    if (why) *why = nil;
    NSArray<NSString *> *names = trash.pathComponents;   // "/", ..., [<volume>, .Trashes,] <Trash>
    BOOL volume = names.count >= 5 && [names[names.count - 2] isEqualToString:@".Trashes"];
    NSUInteger steps = volume ? 3 : 1;
    if (![trash hasPrefix:@"/"] || names.count < steps + 2) { if (why) *why = kRefused; return -1; }
    NSString *at = trash;
    for (NSUInteger i = 0; i < steps; i++) at = at.stringByDeletingLastPathComponent;
    // Every folder above the Trash is opened for search only: a volume's .Trashes is 01333, which lets its owner
    // search it and never list it. Only the Trash itself, which is listed, is opened for reading.
    int fd = open(at.fileSystemRepresentation, O_SEARCH | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) { if (why && errno != ENOENT) *why = kRefused; return -1; }
    // Issue #113: each name from there down is opened as the folder it is, never through a link, so nothing can turn
    // the Trash, or a volume's .Trashes above it, into a link between a check and the look.
    for (NSUInteger i = names.count - steps; i < names.count; i++) {
        at = [at stringByAppendingPathComponent:names[i]];
        int next = openat(fd, names[i].fileSystemRepresentation, (i + 1 < names.count ? O_SEARCH : O_RDONLY) | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        int err = errno;
        if (next >= 0) { close(fd); fd = next; continue; }
        struct stat st;
        BOOL seen = fstatat(fd, names[i].fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0;
        close(fd);
        // No such folder: a volume with no Trash of this user's has nothing in it.
        if (!why || err == ENOENT) return -1;
        NSString *what = [at isEqualToString:trash] ? [NSString stringWithFormat:@"the Trash, %@,", trash] : [NSString stringWithFormat:@"the folder %@ that holds the Trash", at];
        if (err == ELOOP || (seen && S_ISLNK(st.st_mode)))
            *why = [NSString stringWithFormat:@"%@ is a link, so MinMacs does not look in it and cannot say whether it is there", what];
        else if (err == ENOTDIR || (seen && !S_ISDIR(st.st_mode)))
            *why = [NSString stringWithFormat:@"%@ is not a folder, so MinMacs cannot say whether it is there", what];
        else *why = kRefused;
        return -1;
    }
    return fd;
}

/// Where the very file e names lies in a Trash. Each Trash folder of its old path is opened first, MMRemovalTrashOpen,
/// and then its "to", when it lies under that folder, AtUnder, and each name in it are looked up from the open folder.
/// Sets x's "to" when exactly one name has its id, "several" when more than one has, as two names of one hard-linked
/// file do, and "unlooked" with why when a look was refused or its id cannot be matched in a folder.
static void LookInTrash(NSDictionary *e, NSMutableDictionary *x) {
    NSString *to = MMRecordString(e, @"to"), *vol = MMRecordString(e, @"vol"), *test = MMTrashFolder();
    NSNumber *ino = MMRecordNumber(e, @"ino");
    // The test home's Trash by its folder's real path and its own name: the Trash itself may refuse a look.
    NSString *testHolder = test ? MMRemovalRealPath([test.stringByDeletingLastPathComponent stringByAppendingString:@"/."]) : nil;
    NSString *home = MMRemovalRealPath(NSHomeDirectory()), *testReal = test ? (testHolder ? [testHolder stringByAppendingPathComponent:test.lastPathComponent] : @"") : nil;
    NSString *refused = nil;
    NSMutableArray<NSString *> *found = [NSMutableArray new];
    for (NSString *trash in TrashesFor(MMRecordString(e, @"from"))) {
        NSString *why = nil;
        int dir = MMRemovalTrashOpen(trash, &why);
        if (dir < 0) { refused = refused ?: why; continue; }
        // By the open folder's real path: only a folder where a Trash lies holds what MinMacs sent there.
        char buf[PATH_MAX];
        NSString *real = fcntl(dir, F_GETPATH, buf) == 0 ? @(buf) : nil;
        if (!real || !MMPathLiesInTrash([real stringByAppendingPathComponent:@"item"], home, getuid(), testReal)) {
            refused = refused ?: [NSString stringWithFormat:@"the Trash, %@, is not where a Trash lies, so MinMacs does not look in it and cannot say whether it is there", trash];
            close(dir);
            continue;
        }
        if (to.length && [to hasPrefix:[trash stringByAppendingString:@"/"]]) {
            int at = AtUnder(dir, [to substringFromIndex:trash.length + 1], e);
            if (at == kThere) { close(dir); x[@"to"] = to; return; }
            if (at == kUnlooked) refused = refused ?: kRefused;
            if (at == kNoVolumeId) refused = refused ?: kNoId;
        }
        // With no volume UUID an inode alone says nothing across a whole folder.
        if (!vol || !ino) { close(dir); continue; }
        int copy = dup(dir);
        DIR *list = copy >= 0 ? fdopendir(copy) : NULL;
        if (!list) { if (copy >= 0) close(copy); close(dir); refused = refused ?: kRefused; continue; }
        // A listing that fails partway is a refused look: what it found in this Trash is not believed, and nothing is
        // said gone. readdir answers NULL at the end and on an error alike, so errno tells them apart.
        NSUInteger before = found.count;
        BOOL broken = NO;
        for (;;) {
            errno = 0;
            struct dirent *d = readdir(list);
            if (!d) { broken = errno != 0; break; }
            if (!strcmp(d->d_name, ".") || !strcmp(d->d_name, "..")) continue;
            struct stat st;
            // A folder that lists its names and refuses a look at each, as one with no search right does.
            if (fstatat(dir, d->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) { if (errno != ENOENT) refused = refused ?: kRefused; continue; }
            if ((unsigned long long)st.st_ino != ino.unsignedLongLongValue) continue;
            NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:d->d_name length:strlen(d->d_name)];
            int a = AtIn(dir, name, e);
            if (a == kNoVolumeId) refused = refused ?: kNoId;
            if (a == kUnlooked) refused = refused ?: kRefused;
            NSString *p = [trash stringByAppendingPathComponent:name];
            if (a == kThere && ![found containsObject:p]) [found addObject:p];
        }
        closedir(list);
        close(dir);
        if (broken) {
            [found removeObjectsInRange:NSMakeRange(before, found.count - before)];
            refused = refused ?: kRefused;
        }
    }
    if (found.count == 1) x[@"to"] = found.firstObject;
    else if (found.count > 1) x[@"several"] = @YES;
    else if (!vol) x[@"unlooked"] = refused ?: @"its volume gives no id MinMacs can match in the Trash, so MinMacs cannot say whether it is there";
    else if (refused) x[@"unlooked"] = refused;
}

NSArray<NSDictionary *> *MMRemovalTrashStranded(MMUndoRecord *r, NSSet<NSString *> *named, BOOL *unread) {
    if (unread) *unread = NO;
    // Only a removal, which lists what a fresh finding asked for first, and only one whose lists read.
    if (!r.rid.length || r.moveDamage || !MMRecordDict(r.payload, @"removal")) return @[];
    NSSet<NSString *> *asked = Asked(r);
    if (!asked.count) return @[];
    BOOL bad = NO;
    NSArray<NSDictionary *> *items = MMRemovalTrashListItems(r.rid, &bad);
    if (!items.count) { if (unread) *unread = bad; return @[]; }
    // A list that names an old path this record never asked about was not written for it: nothing in it is believed.
    for (NSDictionary *e in items) if (![asked containsObject:MMRecordString(e, @"from")]) { if (unread) *unread = YES; return @[]; }
    NSSet<NSString *> *names = named ?: MMRemovalTrashNamed(@[r]);
    // What r names itself is its own at any Trash name: the person may have renamed it in the Trash, or put it back
    // and trashed it again by hand, issue #113's third review. Its list is never removed, so it still names it. By
    // old path and id together, so a hard link's second name is not hidden by the first, the fourth review.
    NSMutableSet<NSString *> *own = [NSMutableSet new];
    for (NSDictionary *t in MMRecordTrashed(r.payload)) {
        NSString *key = IdKey(t), *from = MMRecordString(t, @"from");
        if (key && from) [own addObject:Named(from, key)];
    }
    NSMutableArray<NSDictionary *> *out = [NSMutableArray new];
    for (NSDictionary *e in items) {
        NSString *from = MMRecordString(e, @"from"), *key = IdKey(e);
        if (key && from && [own containsObject:Named(from, key)]) continue;
        NSMutableDictionary *x = [@{@"from": from, @"stranded": @YES} mutableCopy];
        // Only once the list names a Trash path did the move happen. Before that, MinMacs was only sending it.
        if (!MMRecordHas(e, @"to")) x[@"sending"] = @YES;
        int home = At(from, e);
        // The very file at its old path: the move never ran, or it is back.
        if (home == kThere) continue;
        LookInTrash(e, x);
        // A record names that very file where it lies: issue #113's second review, as when the person put it back
        // and a later record sent it to the Trash again.
        if (x[@"to"] && key && [names containsObject:Named(x[@"to"], key)]) continue;
        if (home < 0 && !x[@"to"] && !x[@"several"] && !x[@"unlooked"])
            x[@"unlooked"] = home == kNoVolumeId ? @"its volume's id cannot be read now, so MinMacs cannot say where it is" : @"its old path could not be read, so MinMacs cannot say where it is";
        for (NSString *k in @[@"ino", @"dev"]) if (MMRecordNumber(e, k)) x[k] = MMRecordNumber(e, k);
        if (MMRecordString(e, @"vol")) x[@"vol"] = MMRecordString(e, @"vol");
        [out addObject:x];
    }
    return out;
}

NSString *MMRemovalTrashStrandedWords(NSArray<MMUndoRecord *> *parts) {
    NSSet<NSString *> *named = MMRemovalTrashNamed([MMUndo.shared recent:nil limit:5000]);
    NSMutableArray<NSString *> *said = [NSMutableArray new];
    BOOL unread = NO;
    for (MMUndoRecord *given in parts) {
        BOOL bad = NO;
        for (NSDictionary *x in MMRemovalTrashStranded([MMUndo.shared record:given.rid] ?: given, named, &bad)) {
            NSString *from = x[@"from"], *to = x[@"to"];
            NSString *what = MMRecordFlag(x, @"sending") ? [NSString stringWithFormat:@"MinMacs was sending %@ to the Trash when it stopped", from]
                                                        : [NSString stringWithFormat:@"MinMacs had sent %@ to the Trash", from];
            // Only where it lies is it known that no record MinMacs can undo names it, issue #113's third review.
            NSString *where = to ? [NSString stringWithFormat:@"it is in the Trash at %@, where no record MinMacs can undo names it", to]
                            : MMRecordFlag(x, @"several") ? @"more than one name in the Trash has its id, so MinMacs names none"
                            : MMRecordString(x, @"unlooked") ?: @"MinMacs finds it neither at its old path nor in the Trash";
            [said addObject:[NSString stringWithFormat:@"%@: %@", what, where]];
        }
        unread = unread || bad;
    }
    if (unread) [said addObject:@"MinMacs's own list of what it sent to the Trash cannot be read, or names a path its record never asked about, so MinMacs cannot say whether something it sent there is still in the Trash"];
    return said.count ? [said componentsJoinedByString:@"; "] : nil;
}

#ifdef MM_TESTS
void (^MMRemovalTestAtPoint)(const char *point);
void MMRemovalTestStopTrash(const char *point) {
    if (point && MMRemovalTestAtPoint) MMRemovalTestAtPoint(point);
    const char *at = getenv("MINMACS_TEST_STOP_TRASH"), *hold = getenv("MINMACS_TEST_HOLD_TRASH");
    if (!point || (!at && !hold) || !MMRemovalTestHome()) return;
    if (at && !strcmp(at, point)) _exit(0);
    // Held once, until the check closes this process's input: it still acts, as a Wrap Up between two steps does.
    static BOOL held;
    if (hold && !held && !strcmp(hold, point)) {
        held = YES;
        printf("held\n");
        fflush(stdout);
        char c;
        while (read(0, &c, 1) > 0) {}
    }
}
#endif
