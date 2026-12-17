// Removal, MMRemoval.h: what still waits in a staging folder that MinMacs cannot settle by itself, and the
// person's two ways out, delete it now or put it back. Nothing here deletes or moves a file itself: the one delete is
// MMRemovalDeleteStagedItem and the one move is MMRemovalPutBackStagedItem, both in MMRemovalApply.m. Every field of a
// record is read through the checked reader of MMUndo.h.
#import "Core/MMStabilization.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#include <fts.h>
#include <sys/stat.h>

@interface MMRemovalWaitingItem ()
@property (readwrite, copy) NSString *itemID, *name, *oldPath, *listedOldPath, *stagedAt, *detail, *wrapUpRid, *partRid;
@property (readwrite) int64_t bytes;
@property (readwrite) MMRemovalWaitWhy why;
@property (readwrite) BOOL canDelete, canPutBack;
/// Why MinMacs would refuse to act on it where it waits, MMRemovalStagedItemWhyNot, or nil.
@property (copy) NSString *refusal;
@end

@implementation MMRemovalWaitingItem
- (NSString *)whyWords {
    switch (self.why) {
        case MMRemovalWaitDeleteFailed: return @"could not be deleted";
        case MMRemovalWaitOldPathTaken: return @"its old place is taken";
        case MMRemovalWaitPutBackFailed: return @"could not go back";
        case MMRemovalWaitDamaged: return @"its record is damaged";
        case MMRemovalWaitNoWrapUp: return @"its Wrap Up has no record";
        case MMRemovalWaitInTrash: return @"is in the Trash where no record MinMacs can undo names it";
        case MMRemovalWaitGitAdmin: return @"is Git metadata an interrupted worktree removal set aside";
    }
    return @"its record is damaged";
}
- (NSString *)wasWords {
    if (self.listedOldPath) return [NSString stringWithFormat:@"The list of its staging folder holds this name for a file with another id, which was at %@. MinMacs cannot tell that this is that file.", self.listedOldPath];
    return [NSString stringWithFormat:@"was at %@.", self.oldPath ?: @"a place its record does not say"];
}
- (NSString *)whyWord {
    NSArray *words = @[@"delete-failed", @"old-path-taken", @"put-back-failed", @"damaged", @"no-wrap-up", @"in-trash", @"git-admin"];
    return (NSUInteger)self.why < words.count ? words[self.why] : words[MMRemovalWaitDamaged];
}
- (NSDictionary *)json {
    id (^or)(id) = ^id(id v) { return v ?: NSNull.null; };
    return @{@"id": self.itemID, @"name": self.name ?: @"", @"oldPath": or(self.oldPath), @"listedOldPath": or(self.listedOldPath), @"stagedAt": self.stagedAt, @"bytes": @(self.bytes),
             @"why": self.whyWord, @"whyWords": self.whyWords, @"detail": or(self.detail), @"wrapUp": or(self.wrapUpRid), @"part": self.partRid,
             @"canDelete": @(self.canDelete), @"canPutBack": @(self.canPutBack)};
}
@end

/// What the item at path takes on its disk, every name inside counted, never following a link or leaving the volume.
static int64_t BytesIn(NSString *path) {
    char *argv[] = { (char *)path.fileSystemRepresentation, NULL };
    FTS *fts = fts_open(argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return 0;
    int64_t sum = 0;
    for (FTSENT *e; (e = fts_read(fts));) {
        if (e->fts_info == FTS_DP || e->fts_info == FTS_NS || e->fts_info == FTS_ERR || !e->fts_statp) continue;
        int64_t blocks = e->fts_statp->st_blocks;
        if (blocks > (INT64_MAX - sum) / 512) { sum = INT64_MAX; break; }
        if (blocks > 0) sum += blocks * 512;
    }
    fts_close(fts);
    return sum;
}
static BOOL There(NSString *path) { struct stat st; return path.length && lstat(path.fileSystemRepresentation, &st) == 0; }
/// YES when t, already a real path, lies directly in an accepted staging folder.
static BOOL In(NSString *folder, NSString *t) {
    return folder && t && [t.stringByDeletingLastPathComponent isEqualToString:folder];
}

/// MMRemoval.h. A pending record of its own names no process to ask, so its age decides.
BOOL MMRemovalStillActs(MMUndoRecord *r, MMUndoRecord *parent) {
    MMUndoRecord *w = r.parentRid.length ? parent : r;
    if (!w || w.state != MMUndoPending) return NO;
    int alive = r.parentRid.length ? MMRemovalOwnerAlive(w) : -1;
    return alive == 1 || (alive < 0 && -w.at.timeIntervalSinceNow < 15 * 60);
}

static MMRemovalWaitingItem *Item(MMUndoRecord *part, NSString *to, NSString *from) {
    MMRemovalWaitingItem *i = [MMRemovalWaitingItem new];
    NSString *staged = to.lastPathComponent;
    NSRange dot = [staged rangeOfString:@"."];
    i.itemID = [NSString stringWithFormat:@"%@:%@", part.rid, staged];
    i.name = from.lastPathComponent ?: (dot.location != NSNotFound ? [staged substringFromIndex:dot.location + 1] : staged);
    i.oldPath = from; i.stagedAt = to; i.partRid = part.rid; i.wrapUpRid = part.parentRid;
    i.bytes = BytesIn(to);
    return i;
}

NSArray<MMRemovalWaitingItem *> *MMRemovalWaiting(void) {
    NSMutableArray<MMUndoRecord *> *records = [[MMUndo.shared recent:nil limit:5000] mutableCopy];
    NSMutableDictionary<NSString *, MMUndoRecord *> *all = [NSMutableDictionary new];
    for (MMUndoRecord *r in records) all[r.rid] = r;
    // A damaged record older than the window is still named in core/damaged-records.json.
    for (NSString *rid in MMRemovalDamagedRecords()) {
        MMUndoRecord *r = all[rid] ? nil : [MMUndo.shared record:rid];
        if (r) { all[rid] = r; [records addObject:r]; }
    }
    NSMutableArray<MMRemovalWaitingItem *> *out = [NSMutableArray new];
    NSMutableSet<NSString *> *claimed = [NSMutableSet new];
    NSMutableArray<MMUndoRecord *> *unread = [NSMutableArray new];
    for (MMUndoRecord *r in records) {
        NSArray<NSDictionary *> *staged = MMRecordList(r.payload, @"staged");
        if (r.moveDamage) {
            // Its body or its lists cannot be read: MinMacs does not act on it. What it names is listed, and what else
            // waits in its folder is found there.
            NSString *folder = MMRemovalStagingFolderOf(r);
            for (NSDictionary *x in staged) {
                NSString *to = MMRecordString(x, @"to");
                NSString *real = MMRemovalRealPath(to);
                if (!In(folder, real) || MMRemovalStagingOwnName(real.lastPathComponent) || [claimed containsObject:real]) continue;
                [claimed addObject:real];
                MMRemovalWaitingItem *i = Item(r, to, MMRecordString(x, @"from"));
                i.why = MMRemovalWaitDamaged; i.detail = r.moveDamage;
                [out addObject:i];
            }
            if (MMRecordString(r.payload, @"stagedIn")) [unread addObject:r];
            continue;
        }
        if (!r.parentRid.length) continue;
        MMUndoRecord *parent = all[r.parentRid];
        // What its record never named, issue #75, found from the staging folder's own list alone. Nothing is written.
        NSArray<NSDictionary *> *stranded = MMRemovalStranded(r, parent);
        if (!staged.count && !stranded.count) continue;
        parent = parent ?: [MMUndo.shared record:r.parentRid];
        BOOL damaged = r.damage || parent.damage, running = parent.state == MMUndoPending && parent != nil;
        BOOL began = MMRemovalDeletesBegan(parent, r), ended = r.state == MMUndoDone || r.state == MMUndoFailed;
        NSString *folder = MMRemovalStagingFolderOf(r);
        NSArray<NSDictionary *> *both = [staged ?: @[] arrayByAddingObjectsFromArray:stranded];
        for (NSUInteger k = 0; k < both.count; k++) {
            NSDictionary *x = both[k];
            NSString *to = MMRecordString(x, @"to"), *from = MMRecordString(x, @"from");
            NSString *real = MMRemovalRealPath(to);
            if (!real || MMRemovalStagingOwnName(real.lastPathComponent)) continue;
            // A Wrap Up that still runs, or that recovery settles at the next start, is not listed. Nor is what does
            // not lie in this Wrap Up's own staging folder: a record names it, but MinMacs never put it there. One
            // its record never named lies in a folder MMRemovalStranded found with MinMacs's marker for this Wrap Up,
            // also one other than its "stagedIn", issue #79: it is listed, and the one check refuses every act on it.
            NSString *in = k >= staged.count ? real.stringByDeletingLastPathComponent : folder;
            if (!In(in, real)) continue;
            [claimed addObject:real];
            if (running && !damaged) continue;
            // Another file than the one the folder's list names under this name, issue #79: the list's old path is
            // that other file's, so it is not given as this one's own, and nothing is said to sit at "its old place".
            NSString *listed = MMRemovalStagingListsAnother(to);
            MMRemovalWaitingItem *i = Item(r, to, listed ? nil : from);
            i.listedOldPath = listed;
            // A part whose Wrap Up has no record: nobody can tell that MinMacs staged it. It is listed, so the person
            // sees it, and MinMacs takes no act on it.
            i.why = damaged ? MMRemovalWaitDamaged : !parent ? MMRemovalWaitNoWrapUp : began ? MMRemovalWaitDeleteFailed : !listed && There(from) ? MMRemovalWaitOldPathTaken : MMRemovalWaitPutBackFailed;
            // What the act itself would refuse is not offered: the list says so, and why.
            // That is also an old path other than the one the staging folder holds for the item: a put-back with no
            // path of the person's own would go there.
            i.refusal = !parent ? nil : from ? MMRemovalStagedEntryWhyNot(r, x) : MMRemovalStagedItemWhyNot(r, to);
            i.detail = damaged ? (r.damage ?: parent.damage) : i.refusal ?: MMRecordString(x, @"why");
            i.canDelete = parent && !i.refusal && !damaged && !running && ended;
            i.canPutBack = parent && !i.refusal && !running && ended && from != nil;
            [out addObject:i];
        }
    }
    // What waits in the folder of a record that cannot be read and that no readable entry names.
    NSMutableSet<NSString *> *seen = [NSMutableSet new];
    for (MMUndoRecord *r in unread) {
        // Only a folder MinMacs made for a Wrap Up, its marker inside. A record that names a folder of the person's
        // own, such as Documents, lists nothing from it.
        NSString *folder = MMRemovalStagingFolderOf(r);
        if (!folder || [seen containsObject:folder]) continue;
        [seen addObject:folder];
        for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *to = [folder stringByAppendingPathComponent:name];
            if (MMRemovalStagingOwnName(name) || [claimed containsObject:to]) continue;
            MMRemovalWaitingItem *i = Item(r, to, nil);
            i.why = MMRemovalWaitDamaged; i.detail = r.moveDamage;
            [out addObject:i];
        }
    }
    // Issue #113: what a record sent to the Trash and does not name, since MinMacs stopped between the move and the
    // record. MinMacs's own list of what it sent there names it, and its id finds it there. What any record names,
    // by its Trash path or its id, is that record's, so it is left out. Read only.
    NSSet<NSString *> *named = MMRemovalTrashNamed(records);
    for (MMUndoRecord *r in records) {
        if (MMRemovalStillActs(r, r.parentRid.length ? (all[r.parentRid] ?: [MMUndo.shared record:r.parentRid]) : nil)) continue;
        for (NSDictionary *x in MMRemovalTrashStranded(r, named, NULL)) {
            NSString *to = MMRecordString(x, @"to");
            if (!to || [claimed containsObject:to]) continue;
            [claimed addObject:to];
            MMRemovalWaitingItem *i = Item(r, to, MMRecordString(x, @"from"));
            i.itemID = [NSString stringWithFormat:@"%@:trash:%@", r.rid, to.lastPathComponent];
            i.why = MMRemovalWaitInTrash;
            i.detail = @"MinMacs stopped before its record named it, and its own list of what it sent to the Trash says where it was";
            [out addObject:i];
        }
    }
    // Issue #305: Git metadata an interrupted worktree removal set aside, MMWorktreeAct.m. Only a folder named for its own
    // record, directly in the folder that holds Git's worktrees folder, is listed. Read only: nothing is deleted or moved.
    for (MMUndoRecord *r in records) {
        NSDictionary *admin = MMRecordDict(r.payload, @"interruptedAdmin");
        NSString *at = MMRecordString(admin, @"at"), *from = MMRecordString(admin, @"from");
        struct stat st;
        if (!at.isAbsolutePath || !from.isAbsolutePath || !r.rid.length ||
            ![at.lastPathComponent isEqualToString:[@".minmacs-interrupted-" stringByAppendingString:r.rid]] ||
            ![from.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"worktrees"] ||
            ![at.stringByDeletingLastPathComponent isEqualToString:from.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent] ||
            [claimed containsObject:at] || lstat(at.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) continue;
        [claimed addObject:at];
        MMRemovalWaitingItem *i = Item(r, at, from);
        i.itemID = [NSString stringWithFormat:@"%@:git:%@", r.rid, at.lastPathComponent];
        i.why = MMRemovalWaitGitAdmin;
        i.detail = @"MinMacs stopped while Git removed the worktree, and Git no longer lists this folder. Undo of the removal does not read it";
        [out addObject:i];
    }
    return out;
}

MMRemovalWaitingItem *MMRemovalWaitingFind(NSString *itemID) {
    if (!itemID.length) return nil;
    for (MMRemovalWaitingItem *i in MMRemovalWaiting()) if ([i.itemID isEqualToString:itemID]) return i;
    return nil;
}

/// "its Wrap Up still runs" when the process that runs item's Wrap Up lives, else nil.
static NSString *Runs(MMRemovalWaitingItem *i) {
    MMUndoRecord *parent = i.wrapUpRid.length ? [MMUndo.shared record:i.wrapUpRid] : nil;
    return parent && parent.state == MMUndoPending && MMRemovalOwnerAlive(parent) == 1 ? @"its Wrap Up still runs" : nil;
}

NSString *MMRemovalDeleteWaitingWhyNot(MMRemovalWaitingItem *i) {
    if (!i) return @"nothing waits under that id";
    if (i.why == MMRemovalWaitInTrash) return [NSString stringWithFormat:@"MinMacs never deletes from the Trash. It lies at %@", i.stagedAt];
    if (i.why == MMRemovalWaitGitAdmin) return [NSString stringWithFormat:@"MinMacs never deletes from a repository's Git folder. It lies at %@", i.stagedAt];
    // What the delete itself would ask of the item's staging folder, so a dry run refuses as the real run does.
    if (i.canDelete) return MMRemovalStagedItemWhyNot([MMUndo.shared record:i.partRid], i.stagedAt);
    NSString *runs = Runs(i);
    if (runs) return runs;
    if (i.why == MMRemovalWaitNoWrapUp) return [NSString stringWithFormat:@"its Wrap Up has no record, so MinMacs does not delete it. Move it by hand from %@", i.stagedAt];
    if (i.refusal && i.why != MMRemovalWaitDamaged) return [NSString stringWithFormat:@"%@, so MinMacs does not delete it. Move it by hand from %@", i.refusal, i.stagedAt];
    if (i.why != MMRemovalWaitDamaged) return @"its Wrap Up has not ended";
    return i.oldPath ? [NSString stringWithFormat:@"its record is damaged, so MinMacs does not delete it. %@ it by hand from %@", i.canPutBack ? @"Put it back, or move" : @"Move", i.stagedAt]
                     : [NSString stringWithFormat:@"its record is damaged and does not say what it is, so MinMacs does not delete it. Move it by hand from %@", i.stagedAt];
}

NSString *MMRemovalPutBackWaitingWhyNot(MMRemovalWaitingItem *i, NSString *path) {
    if (!i) return @"nothing waits under that id";
    if (i.why == MMRemovalWaitInTrash)
        return [NSString stringWithFormat:@"no record MinMacs can undo names it where it lies, so MinMacs does not move it. To keep it, put it back from the Trash, where it lies at %@", i.stagedAt];
    if (i.why == MMRemovalWaitGitAdmin)
        return [NSString stringWithFormat:@"its worktree is gone, so Git would not use it again, and MinMacs does not move it. It lies at %@", i.stagedAt];
    if (!i.canPutBack) {
        NSString *runs = Runs(i);
        if (runs) return runs;
        if (i.why == MMRemovalWaitDamaged) return [NSString stringWithFormat:@"its record is damaged, so MinMacs does not move it. Move it by hand from %@", i.stagedAt];
        if (i.why == MMRemovalWaitNoWrapUp) return [NSString stringWithFormat:@"its Wrap Up has no record, so MinMacs does not move it. Move it by hand from %@", i.stagedAt];
        if (i.refusal) return [NSString stringWithFormat:@"%@, so MinMacs does not move it. Move it by hand from %@", i.refusal, i.stagedAt];
        return i.oldPath ? @"its Wrap Up has not ended" : @"the record does not say where it was";
    }
    NSString *to = path.length ? path : i.oldPath;
    if (![to hasPrefix:@"/"]) return @"give a full path";
    for (NSString *c in [to componentsSeparatedByString:@"/"]) if ([c isEqualToString:@".."] || [c isEqualToString:@"."]) return @"its path is not a real path";
    if (to.length > 1 && [to hasSuffix:@"/"]) return @"its path is not a real path";
    if (path.length) {
        // A place of the person's own: the folder must be there already. MinMacs makes no folders for it.
        BOOL dir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:to.stringByDeletingLastPathComponent isDirectory:&dir] || !dir)
            return [NSString stringWithFormat:@"the folder %@ does not exist", to.stringByDeletingLastPathComponent];
    }
    if (There(to)) return [NSString stringWithFormat:@"something already exists at %@", to];
    return MMRemovalStagedItemWhyNot([MMUndo.shared record:i.partRid], i.stagedAt);
}

NSString *MMRemovalDeleteWaiting(NSString *itemID, int64_t *freed) {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    if (freed) *freed = 0;
    MMRemovalWaitingItem *i = MMRemovalWaitingFind(itemID);
    NSString *no = MMRemovalDeleteWaitingWhyNot(i);
    return no ?: MMRemovalDeleteStagedItem([MMUndo.shared record:i.partRid], i.stagedAt, freed);
}

NSString *MMRemovalPutBackWaiting(NSString *itemID, NSString *path) {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    MMRemovalWaitingItem *i = MMRemovalWaitingFind(itemID);
    NSString *no = MMRemovalPutBackWaitingWhyNot(i, path);
    return no ?: MMRemovalPutBackStagedItem([MMUndo.shared record:i.partRid], i.stagedAt, path.length ? path : i.oldPath);
}
