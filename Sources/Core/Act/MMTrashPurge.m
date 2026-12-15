// The Trash, emptied of what MinMacs may answer for, MMTrashPurge.h. This file decides; the one call in
// MMRemovalApply.m, MMRemovalPurgeTrashed, checks the file once more and does it.
#import "Core/MMStabilization.h"
#import "Core/Act/MMTrashPurge.h"
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMRemoval.h"
#import "Core/MMPace.h"
#import "Core/Senses/MMPermissions.h"
#import "Core/Store/MMLog.h"
#import <os/log.h>
#import <sys/stat.h>

static NSString *const kPurgeTable = @"purge";

@interface MMTrashPurgeResult ()
@property (readwrite) NSTimeInterval window, nextAt;
@property (readwrite) BOOL own;
@property (readwrite) NSInteger deleted, ownDeleted, waiting;
@property (readwrite) uint64_t freedBytes, ownFreedBytes;
@property NSMutableArray<NSDictionary *> *skippedList, *goneList;
@property BOOL dryRun;
@end

@implementation MMTrashPurgeResult
- (instancetype)init {
    if ((self = [super init])) { _skippedList = [NSMutableArray new]; _goneList = [NSMutableArray new]; }
    return self;
}
- (NSArray<NSDictionary *> *)skipped { return [self.skippedList copy]; }
- (NSArray<NSDictionary *> *)gone { return [self.goneList copy]; }
- (NSDictionary *)json {
    return @{@"windowHours": @(round(self.window / 360) / 10), @"own": @(self.own), @"dryRun": @(self.dryRun),
             @"deleted": @(self.deleted), @"freedBytes": @(self.freedBytes),
             @"ownDeleted": @(self.ownDeleted), @"ownFreedBytes": @(self.ownFreedBytes),
             @"waiting": @(self.waiting), @"nextAt": self.nextAt > 0 ? @(self.nextAt) : NSNull.null,
             @"gone": self.gone, @"skipped": self.skipped};
}
@end

static os_log_t PurgeLog(void) {
    static os_log_t l; static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("no.guerrilla.minmacs", "purge"); });
    return l;
}

BOOL MMTrashPurgeOwnOn(void) { return MMElevatedEnabled(MMElevatedPurgeOwnTrash); }

static MMTrashPurgeResult *gLast;
MMTrashPurgeResult *MMTrashPurgeLast(void) { @synchronized (MMTrashPurgeResult.class) { return gLast; } }

/// The same file by the identity both hold: the inode, and the volume's UUID, or no UUID in either.
static BOOL SameIdentity(NSDictionary *a, NSDictionary *b) {
    NSNumber *i = MMRecordNumber(a, @"ino"), *j = MMRecordNumber(b, @"ino");
    NSString *v = MMRecordString(a, @"vol"), *w = MMRecordString(b, @"vol");
    return i && j && [i isEqualToNumber:j] && (v || w ? [v isEqualToString:w] : YES);
}

/// The record's own entry for the list's entry: the same old path, the same place in the Trash and the same file.
static NSDictionary *NamedIn(MMUndoRecord *r, NSDictionary *e) {
    NSString *from = MMRecordString(e, @"from"), *to = MMRecordString(e, @"to");
    for (NSDictionary *x in MMRecordTrashed(r.payload))
        if ([MMRecordString(x, @"from") isEqualToString:from] && [MMRecordString(x, @"to") isEqualToString:to] && SameIdentity(x, e)) return x;
    return nil;
}

/// Whys that hold from then on: the file at that place is no longer the one MinMacs put there, so it is never tried again.
static BOOL ForGood(NSString *why) {
    return [why hasPrefix:@"another file"] || [why hasPrefix:@"it was put back"] || [why hasPrefix:@"it is no longer in the Trash"] ||
           [why hasPrefix:@"its undo record does not name it"] || [why hasPrefix:@"it does not lie directly in the Trash"] ||
           [why hasPrefix:@"it was put in the Trash again"];
}

/// A skip is said once per process for a why that may pass, such as a Trash that refused a look.
static BOOL FirstTime(NSString *key) {
    static NSMutableSet *told;
    @synchronized (MMTrashPurgeResult.class) {
        if (!told) told = [NSMutableSet new];
        if ([told containsObject:key]) return NO;
        [told addObject:key];
        return YES;
    }
}

static void Skip(MMTrashPurgeResult *res, NSString *rid, NSDictionary *e, NSString *why, BOOL mark) {
    NSString *from = MMRecordString(e, @"from"), *to = MMRecordString(e, @"to");
    BOOL forGood = ForGood(why);
    if (!forGood && !FirstTime([NSString stringWithFormat:@"%@|%@|%@", rid ?: @"own", to, why])) return;
    [res.skippedList addObject:@{@"rid": rid ?: NSNull.null, @"from": from ?: NSNull.null, @"to": to ?: NSNull.null, @"why": why}];
    if (mark && forGood && !res.dryRun && rid.length && from.length && to.length)
        (void)MMRemovalTrashListMark(rid, from, to, @{@"purgeSkipped": why, @"purgeSkippedAt": @(floor(NSDate.date.timeIntervalSince1970))});
}

/// MinMacs's own items: each entry of each list, with its record as the second witness.
static void Ours(MMTrashPurgeResult *res, NSTimeInterval now, NSMutableSet<NSString *> *listed) {
    for (NSString *rid in MMRemovalTrashListRids()) {
        BOOL unread = NO;
        NSArray<NSDictionary *> *items = MMRemovalTrashListItems(rid, &unread);
        if (unread || !items) { if (FirstTime([@"list|" stringByAppendingString:rid])) [res.skippedList addObject:@{@"rid": rid, @"why": @"its list is not one MinMacs wrote, so nothing in it is believed"}]; continue; }
        NSMutableArray<NSDictionary *> *open = [NSMutableArray new];
        for (NSDictionary *e in items) {
            NSString *to = MMRecordString(e, @"to");
            if (!to.length) continue;
            [listed addObject:to];
            NSString *real = MMRemovalRealPath(to);
            if (real) [listed addObject:real];
            if (!MMRecordHas(e, @"purged") && !MMRecordHas(e, @"purgeSkipped")) [open addObject:e];
        }
        if (!open.count) continue;
        MMUndoRecord *r = [MMUndo.shared record:rid];
        if (!r) { for (NSDictionary *e in open) Skip(res, rid, e, @"no undo record names it", NO); continue; }
        if (r.damage.length || r.moveDamage.length) { for (NSDictionary *e in open) Skip(res, rid, e, @"its undo record cannot be read", NO); continue; }
        // Restored: its items are back or on their way. Pending or failed: whether it ended cannot be told. Neither goes.
        if (r.state != MMUndoDone) continue;
        if (r.parentRid.length) {
            MMUndoRecord *p = [MMUndo.shared record:r.parentRid];
            if (!p || p.state != MMUndoDone || p.damage.length) continue;   // its Wrap Up may still put it back
        }
        for (NSDictionary *e in open) {
            NSNumber *at = MMRecordNumber(e, @"at");
            NSTimeInterval moved = at ? at.doubleValue : r.at.timeIntervalSince1970;
            if (!(moved > 0)) { Skip(res, rid, e, @"no time it moved is recorded", NO); continue; }
            if (now - moved < res.window) {
                res.waiting++;
                if (!res.nextAt || moved + res.window < res.nextAt) res.nextAt = moved + res.window;
                continue;
            }
            NSDictionary *named = NamedIn(r, e);
            if (!named || MMRemovalTrashListWhyNot(rid, named)) { Skip(res, rid, e, @"its undo record does not name it", YES); continue; }
            BOOL gone = NO;
            uint64_t bytes = 0;
            NSString *why = MMRemovalPurgeTrashed(MMRecordString(e, @"to"), e, rid, moved, res.dryRun, &bytes, &gone);
            if (gone) why = MMFileIsEntry(MMRecordString(e, @"from"), e) == 1 ? @"it was put back at its old path"
                                                                             : @"it is no longer in the Trash: moved, or the Trash was emptied";
            if (why) { Skip(res, rid, e, why, YES); continue; }
            res.deleted++;
            res.freedBytes += bytes;
            [res.goneList addObject:@{@"rid": rid, @"from": MMRecordString(e, @"from"), @"to": MMRecordString(e, @"to"), @"bytes": @(bytes), @"movedAt": @(moved)}];
            if (!res.dryRun) (void)MMRemovalTrashListMark(rid, MMRecordString(e, @"from"), MMRecordString(e, @"to"), @{@"purged": @(floor(now))});
        }
    }
}

/// The person's own items, only with the opt-in: the top level of the home Trash, or a check's own Trash, less what any
/// list of MinMacs names, each by the date added macOS keeps for it.
static void Theirs(MMTrashPurgeResult *res, NSTimeInterval now, NSSet<NSString *> *listed) {
    NSString *trash = MMTrashFolder() ?: [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    NSError *err = nil;
    NSArray<NSURL *> *kids = [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:trash]
                                                         includingPropertiesForKeys:@[NSURLAddedToDirectoryDateKey] options:0 error:&err];
    if (!kids) {
        if (FirstTime(@"own|look")) [res.skippedList addObject:@{@"rid": NSNull.null, @"to": trash, @"why": @"the Trash refused a look, which Full Disk Access allows"}];
        return;
    }
    for (NSURL *u in kids) {
        NSString *path = u.path, *name = path.lastPathComponent;
        if ([name hasPrefix:@"."]) continue;                       // .DS_Store, and what a purge set aside
        if ([listed containsObject:path] || [listed containsObject:MMRemovalRealPath(path) ?: path]) continue;
        NSDate *added = nil;
        [u getResourceValue:&added forKey:NSURLAddedToDirectoryDateKey error:nil];
        NSDictionary *e = @{@"to": path};
        if (!added) { Skip(res, nil, e, @"macOS keeps no date it was added to the Trash", NO); continue; }
        if (now - added.timeIntervalSince1970 < res.window) continue;
        NSDictionary *identity = MMFileIdentity(path);
        if (!identity) continue;
        BOOL gone = NO;
        uint64_t bytes = 0;
        NSString *why = MMRemovalPurgeTrashed(path, identity, @"own", 0, res.dryRun, &bytes, &gone);
        if (gone) continue;
        if (why) { Skip(res, nil, e, why, NO); continue; }
        res.ownDeleted++;
        res.ownFreedBytes += bytes;
        [res.goneList addObject:@{@"to": path, @"bytes": @(bytes), @"addedAt": @(added.timeIntervalSince1970), @"own": @YES}];
    }
}

MMTrashPurgeResult *MMTrashPurge(NSTimeInterval now, NSTimeInterval window, BOOL own, BOOL dryRun) {
    MMTrashPurgeResult *res = [MMTrashPurgeResult new];
    res.window = MAX(window, MMPaceTrashWindowFloor);
    res.own = own;
    res.dryRun = dryRun;
    if (!dryRun && !MMLegacyEffectsAllowed()) return res;
    NSMutableSet<NSString *> *listed = [NSMutableSet new];
    Ours(res, now, listed);
    if (own) Theirs(res, now, listed);
    if (dryRun) return res;
    if (res.deleted || res.ownDeleted || res.skippedList.count) {
        os_log(PurgeLog(), "emptied %ld of MinMacs's items and %ld of the person's from the Trash, %llu bytes; skipped %lu; window %.1f h",
               (long)res.deleted, (long)res.ownDeleted, res.freedBytes + res.ownFreedBytes, (unsigned long)res.skippedList.count, res.window / 3600);
        [MMLog.shared append:kPurgeTable rid:nil expert:@"core" subject:@"trash" state:@"done" body:[res json]];
    }
    @synchronized (MMTrashPurgeResult.class) { gLast = res; }
    return res;
}
