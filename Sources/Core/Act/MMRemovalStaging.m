// Removal, MMRemoval.h: what a staging folder holds about itself, and what its own list says of an item
// no record names. Nothing here moves or deletes a person's file. MMRemovalApply.m does both, behind the one check
// MMRemovalStagedItemWhyNot. Every field of a record is read through the checked reader of MMUndo.h.
//
//   <staging folder>/
//     .minmacs          the rid of its Wrap Up, so a folder of that name MinMacs did not make is never taken for one
//     .gitignore        "*", so a repo that holds the folder never lists it
//     .minmacs-items    {<its name in the folder>: {from, part, ino, dev, vol}}, written before the item moves in, and
//                       again after, issue #79, when the file has another id at its new place
//     0.node_modules    an item
//
// The list is written before the rename, issue #75, so at every moment an item is either where it was, or in the
// folder and named in its list with its old path. A record in the log says where an item was, and a record can be
// written by anybody who can write the log. The folder's own list is what a put-back and a delete believe.
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>

static NSString *const kMarker = @".minmacs", *const kIgnore = @".gitignore", *const kIgnoreSays = @"*\n";
static NSString *const kItems = @".minmacs-items";
// Issue #113: keep the list readable after a rename, even when the new inode, device and UUID take more room.
static const NSUInteger kFileLimit = 16 << 20;
static const NSUInteger kIdentityReserve = 256;

BOOL MMRemovalStagingOwnName(NSString *name) {
    return [name isEqualToString:kMarker] || [name isEqualToString:kIgnore] || [name isEqualToString:kItems];
}

/// The text of the folder's own file name: a plain file of this user's, read in one read that never follows a link
/// and never opens a pipe, MMReadOwnPlain, issue #113. nil for anything else.
static NSData *OwnRead(NSString *folder, NSString *name) {
    return MMReadOwnPlain([folder stringByAppendingPathComponent:name], kFileLimit, NULL);
}

static NSDictionary *DecodeItems(NSData *data) {
    id j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [j isKindOfClass:NSDictionary.class] ? j : nil;
}
NSDictionary *MMRemovalStagingItems(NSString *folder) { return DecodeItems(OwnRead(folder, kItems)); }

static NSString *Text(NSData *data) {
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}
static NSString *OwnText(NSString *folder, NSString *name) { return Text(OwnRead(folder, name)); }

NSDictionary *MMRemovalStagingItemsAt(int dir, int *why) {
    return DecodeItems(MMReadOwnPlainAt(dir, kItems, kFileLimit, why));
}

static int OpenNewFile(int dir, NSString *name) {
    return openat(dir, name.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
}

static BOOL WriteAndClose(int fd, NSData *data) {
    const char *bytes = data.bytes;
    size_t written = 0;
    while (written < data.length) {
        ssize_t n = write(fd, bytes + written, data.length - written);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        written += (size_t)n;
    }
    return close(fd) == 0 && written == data.length;
}

/// Writes the whole list before publishing it. Both names are in the same open directory.
static BOOL WriteItems(int dir, NSDictionary *all, BOOL newList, NSUInteger reserve) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:all options:0 error:nil];
    if (!data || data.length > kFileLimit - reserve) return NO;
    NSString *temp = [kItems stringByAppendingFormat:@".%@", NSUUID.UUID.UUIDString];
    int fd = OpenNewFile(dir, temp);
    if (fd < 0) return NO;
    if (WriteAndClose(fd, data) &&
        renameatx_np(dir, temp.fileSystemRepresentation, dir, kItems.fileSystemRepresentation, newList ? RENAME_EXCL : 0) == 0) return YES;
    (void)unlinkat(dir, temp.fileSystemRepresentation, 0);
    return NO;
}

BOOL MMRemovalStagingNoteItem(int dir, NSString *name, NSString *from, NSString *rid, NSDictionary *identity) {
    int why = 0;
    NSMutableDictionary *all = [MMRemovalStagingItemsAt(dir, &why) mutableCopy];
    if (!all && why != ENOENT) return NO;
    BOOL newList = !all;
    if (newList) all = [NSMutableDictionary new];
    NSMutableDictionary *entry = [@{@"from": from, @"part": rid} mutableCopy];
    [entry addEntriesFromDictionary:identity ?: @{}];
    all[name] = entry;
    return WriteItems(dir, all, newList, kIdentityReserve);
}

BOOL MMRemovalStagingNoteIdentity(int dir, NSString *name, NSDictionary *identity) {
    NSMutableDictionary *all = [MMRemovalStagingItemsAt(dir, NULL) mutableCopy];
    NSMutableDictionary *entry = [MMRecordDict(all, name) mutableCopy];
    if (!entry || !MMRecordNumber(identity, @"ino")) return NO;
    // Where it was and which part staged it stay as they were written before the item moved.
    // A volume UUID the entry had stays when the new read gives none, so the entry never comes to match by inode alone.
    [entry removeObjectsForKeys:@[@"ino", @"dev"]];
    [entry addEntriesFromDictionary:identity];
    all[name] = entry;
    return WriteItems(dir, all, NO, 0);
}

NSString *MMRemovalStagingListsAnother(NSString *stagedAt) {
    NSString *t = MMRemovalRealPath(stagedAt ?: @"");
    NSDictionary *e = t ? MMRecordDict(MMRemovalStagingItems(t.stringByDeletingLastPathComponent), t.lastPathComponent) : nil;
    BOOL unread = NO;
    // Only when the list says which file it means and the one there is not it. A UUID that cannot be read says neither.
    if (!e || MMFileIsEntryCheck(t, e, &unread) != 0 || unread) return nil;
    return MMRecordString(e, @"from");
}

void MMRemovalStagingForgetItem(int dir, NSString *name) {
    NSMutableDictionary *all = [MMRemovalStagingItemsAt(dir, NULL) mutableCopy];
    if (!all[name]) return;
    [all removeObjectForKey:name];
    (void)WriteItems(dir, all, NO, 0);
}

BOOL MMRemovalStagingMarkerSays(NSString *folder, NSString *rid) {
    return rid.length && [OwnText(folder, kMarker) isEqualToString:rid];
}

BOOL MMRemovalStagingOwnFilesAreOurs(NSString *folder) {
    struct stat st;
    // No .gitignore, or the one MinMacs wrote: a plain file of ours that says exactly "*". A folder of that name, a
    // link, or a file that says anything else is not MinMacs's.
    NSString *g = [folder stringByAppendingPathComponent:kIgnore];
    if (lstat(g.fileSystemRepresentation, &st) != 0) { if (errno != ENOENT) return NO; }
    else if (![OwnText(folder, kIgnore) isEqualToString:kIgnoreSays]) return NO;
    // Its own list of items the same way: a readable list of ours, or none.
    NSString *items = [folder stringByAppendingPathComponent:kItems];
    return lstat(items.fileSystemRepresentation, &st) == 0 ? MMRemovalStagingItems(folder) != nil : errno == ENOENT;
}

static BOOL DirectoryIsAt(int fd, NSString *path) {
    char real[PATH_MAX];
    return fd >= 0 && fcntl(fd, F_GETPATH, real) == 0 && [path isEqualToString:@(real)];
}

/// Creates one of the small metadata files in a new staging folder without replacing anything at that name.
static BOOL WriteNewText(int dir, NSString *name, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    int fd = OpenNewFile(dir, name);
    return fd >= 0 && WriteAndClose(fd, data);
}

int MMRemovalStagingMake(NSString *folder, NSString *rid) {
    NSString *parent = folder.stringByDeletingLastPathComponent, *support = MMRemovalRealPath(MMSupportDir());
    if ([rid containsString:@"/"] || MMRemovalStagingWhyNot([folder stringByAppendingPathComponent:kMarker], folder, rid, support)) return -1;
    NSString *name = folder.lastPathComponent;
    BOOL inSupport = [parent isEqualToString:[support stringByAppendingPathComponent:@"staged"]];
    NSString *base = inSupport ? support : parent;
    const int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC;
    int baseFD = open(base.fileSystemRepresentation, flags);
    int root = -1, dir = -1;
    BOOL ok = NO;
    if (!DirectoryIsAt(baseFD, base)) goto done;
    if (inSupport) {
        if (mkdirat(baseFD, "staged", 0700) == 0) MMOwnerOpensMadeFolder(baseFD, "staged");   // issue #179
        else if (errno != EEXIST) goto done;
        root = openat(baseFD, "staged", flags);
        if (!DirectoryIsAt(root, parent)) goto done;
    }
    int holder = inSupport ? root : baseFD;
    BOOL made = mkdirat(holder, name.fileSystemRepresentation, 0700) == 0;
    if (!made && errno != EEXIST) goto done;
    if (made && !MMOwnerOpensMadeFolder(holder, name.fileSystemRepresentation)) goto done;
    dir = openat(holder, name.fileSystemRepresentation, flags);
    struct stat st;
    if (!DirectoryIsAt(dir, folder) || fstat(dir, &st) != 0 || st.st_uid != getuid()) goto done;
    // A repo that holds this folder never lists it as untracked. Write the marker last, after the ignore file.
    ok = made ? WriteNewText(dir, kIgnore, kIgnoreSays) && WriteNewText(dir, kMarker, rid)
              : [Text(MMReadOwnPlainAt(dir, kMarker, kFileLimit, NULL)) isEqualToString:rid];
done:
    if (!ok && dir >= 0) close(dir);
    if (root >= 0) close(root);
    if (baseFD >= 0) close(baseFD);
    return ok ? dir : -1;
}

NSString *MMRemovalStagingWhyNot(NSString *item, NSString *folder, NSString *rid, NSString *support) {
    if (!rid.length || !folder.length || !item.length) return @"cannot verify whose staging folder it is";
    BOOL own = support.length && [folder isEqualToString:[[support stringByAppendingPathComponent:@"staged"] stringByAppendingPathComponent:rid]];
    BOOL beside = [folder.lastPathComponent isEqualToString:[@".minmacs-staged-" stringByAppendingString:rid]];
    if (!own && !beside) return @"its folder is not the staging folder of this Wrap Up";
    if (![item.stringByDeletingLastPathComponent isEqualToString:folder]) return @"it does not lie directly in the staging folder";
    return nil;
}

/// The real path of folder when it is a staging folder of the Wrap Up rid with MinMacs's marker in it, else nil.
static NSString *Ours(NSString *folder, NSString *rid) {
    NSString *f = folder.length ? MMRemovalRealPath(folder) : nil;
    if (!f || MMRemovalStagingWhyNot([f stringByAppendingPathComponent:kMarker], f, rid, MMRemovalRealPath(MMSupportDir())) || !MMRemovalStagingMarkerSays(f, rid)) return nil;
    return f;
}

NSString *MMRemovalStagingFolderOf(MMUndoRecord *r) {
    NSString *f = MMRemovalRealPath(MMRecordString(r.payload, @"stagedIn") ?: @"");
    if (!f) return nil;
    // A record whose parent cannot be read: the folder's own name says which Wrap Up made it, and its marker must agree.
    NSString *rid = r.parentRid, *name = f.lastPathComponent, *beside = @".minmacs-staged-";
    if (!rid.length) rid = [name hasPrefix:beside] ? [name substringFromIndex:beside.length] : name;
    return Ours(f, rid);
}

#pragma mark - An item no record names, issue #75

/// The folders where part r's items may wait: its "stagedIn" first when the record has one, and the two MinMacs would
/// have made for its Wrap Up, <support>/staged/<rid> and .minmacs-staged-<rid> beside its worktree. A part that staged
/// on two volumes before one staging folder was the rule left items in both, issue #79: what waits in the other is
/// still found, though only what waits in "stagedIn" is ever adopted. None when "stagedIn" is there and is no folder of
/// MinMacs's. A "stagedIn" that is gone, as once a put-back or delete emptied it and took it away, leaves the other two.
static NSArray<NSString *> *FoldersOf(MMUndoRecord *r, MMUndoRecord *parent) {
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    if (MMRecordHas(r.payload, @"stagedIn")) {
        NSString *f = MMRemovalStagingFolderOf(r), *named = MMRecordString(r.payload, @"stagedIn");
        struct stat st;
        BOOL gone = named.length && lstat(named.fileSystemRepresentation, &st) != 0 && errno == ENOENT;
        if (f) [out addObject:f];
        else if (!gone) return @[];
    }
    NSString *rid = r.parentRid, *support = MMRemovalRealPath(MMSupportDir());
    NSString *own = support ? Ours([[support stringByAppendingPathComponent:@"staged"] stringByAppendingPathComponent:rid], rid) : nil;
    if (own && ![out containsObject:own]) [out addObject:own];
    NSString *tree = MMRecordString((parent ?: [MMUndo.shared record:rid]).payload, @"path");
    NSString *beside = tree.length > 1 ? Ours([tree.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".minmacs-staged-" stringByAppendingString:rid]], rid) : nil;
    if (beside && ![out containsObject:beside]) [out addObject:beside];
    return out;
}

NSArray<NSDictionary *> *MMRemovalStranded(MMUndoRecord *r, MMUndoRecord *parent) {
    // Only a part of a Wrap Up that was asked to remove something stages, and only one whose lists read is read here.
    if (!r.parentRid.length || r.moveDamage || !MMRecordHas(r.payload, @"asked")) return @[];
    NSMutableSet<NSString *> *named = [NSMutableSet new];
    for (NSDictionary *x in MMRecordList(r.payload, @"staged")) {
        NSString *to = MMRecordString(x, @"to");
        if (!to) continue;
        [named addObject:to];
        if (MMRemovalRealPath(to)) [named addObject:MMRemovalRealPath(to)];
    }
    NSMutableArray<NSDictionary *> *out = [NSMutableArray new];
    for (NSString *f in FoldersOf(r, parent)) {
        NSDictionary *items = MMRemovalStagingItems(f);
        for (NSString *name in [items.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSDictionary *e = MMRecordDict(items, name);
            NSString *from = MMRecordString(e, @"from"), *to = [f stringByAppendingPathComponent:name];
            struct stat st;
            // Only what this part staged, by the list's own word, that is a name directly in the folder and is there.
            if (![MMRecordString(e, @"part") isEqualToString:r.rid] || !from.length || !name.length || [name containsString:@"/"] ||
                [name isEqualToString:@"."] || [name isEqualToString:@".."] || MMRemovalStagingOwnName(name) || [named containsObject:to] ||
                lstat(to.fileSystemRepresentation, &st) != 0) continue;
            NSMutableDictionary *x = [@{@"from": from, @"to": to, @"stranded": @YES,
                                        @"why": @"its record did not name it, so its staging folder's own list says where it was"} mutableCopy];
            for (NSString *k in @[@"ino", @"dev"]) if (MMRecordNumber(e, k)) x[k] = MMRecordNumber(e, k);
            if (MMRecordString(e, @"vol")) x[@"vol"] = MMRecordString(e, @"vol");
            [out addObject:x];
        }
    }
    return out;
}

/// The lock lives beside the undo log so all adopters of its records use the same file.
static int LockStrandedAdoption(void) {
    NSString *path = [MMSupportDir() stringByAppendingPathComponent:@"staged-adoption.lock"];
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == getuid()) {
        int result;
        do { result = flock(fd, LOCK_EX); } while (result < 0 && errno == EINTR);
        if (result == 0) return fd;
    }
    close(fd);
    return -1;
}

NSUInteger MMRemovalAdoptStranded(MMUndoRecord *given, MMUndoRecord *parent) {
    if (!MMRemovalStranded(given, parent).count) return 0;
    @synchronized (MMUndo.shared) {
        // Another process may have adopted it since the first look. Hold the lock from the re-read through the note.
        int lock = LockStrandedAdoption();
        if (lock < 0) return 0;
        @try {
            MMUndoRecord *r = [MMUndo.shared record:given.rid];
            MMUndoRecord *p = [MMUndo.shared record:r.parentRid];
            // Never while the process that runs its Wrap Up lives: it may be about to write that very entry itself. Never
            // into a record that cannot be read, or one restored already, and never for a Wrap Up that has no record.
            if (!r || r.moveDamage || r.state == MMUndoRestored || !p) return 0;
            if (p.state == MMUndoPending && MMRemovalOwnerAlive(p) == 1) return 0;
            NSMutableArray<NSDictionary *> *add = [NSMutableArray new];
            NSString *in = MMRemovalRealPath(MMRecordString(r.payload, @"stagedIn") ?: @"");
            for (NSDictionary *x in MMRemovalStranded(r, p)) {
                NSString *to = x[@"to"], *folder = to.stringByDeletingLastPathComponent;
                if (in && ![folder isEqualToString:in]) continue;
                // The one check every staged item passes before MinMacs moves or deletes it: the folder MinMacs made for
                // this Wrap Up, whose own list says this part staged this very file, by inode and volume UUID.
                if (MMRemovalStagedItemWhyNot(r, to)) continue;
                in = in ?: folder;
                [add addObject:x];
            }
            if (!add.count) return 0;
            NSMutableArray *staged = [MMRecordList(r.payload, @"staged") mutableCopy] ?: [NSMutableArray new];
            [staged addObjectsFromArray:add];
            NSMutableDictionary *more = [@{@"staged": staged} mutableCopy];
            if (!MMRecordHas(r.payload, @"stagedIn")) more[@"stagedIn"] = in;
            [MMUndo.shared note:r payload:more];
            return add.count;
        } @finally {
            close(lock);
        }
    }
}
