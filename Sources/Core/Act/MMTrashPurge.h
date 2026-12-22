// The Trash, emptied for real, and only of what MinMacs may answer for.
//
// What MinMacs moves to the Trash frees nothing until it is gone from there. Once an item's undo window has passed,
// this deletes it, so the space comes back. The window is 24 hours, shorter while the disk fills fast, never under
// 1 hour: MMPaceTrashWindowFor in Core/MMPace.h.
//
// Two witnesses name each item MinMacs deletes, and the very file must still be the one they name:
//   1. MinMacs's own list of what it sent to the Trash, <support>/core/trashed/<rid>.json, written as it moved the
//      item: its old path, its path in the Trash, its inode and volume UUID, and since this build the time it moved.
//   2. The finished undo record rid, whose "trashed" or "held" entry names the same old path, Trash path and file.
// Before the delete the item is checked again: it lies directly in a Trash, its inode and volume are the ones both
// witnesses hold, and its record ended done and was not restored, nor is its Wrap Up still open. It is then renamed
// with one exclusive rename to a name of MinMacs's own in the same Trash, checked once more by the descriptor held
// across the rename, and deleted by the one call that deletes in Act, MMRemovalPurgeTrashed in MMRemovalApply.m.
// Its date added, which APFS sets when an item moves into a folder and keeps on a rename within it, must not lie more
// than 2 minutes past the recorded move: Finder's Put Back and a second move to the Trash keep the inode, so only that
// date tells a folder the person trashed again from the one MinMacs moved. Later: skipped, and never tried again. Unreadable: kept
// this pass, tried again on the next.
// What the list marks as it is moved is never purged: an item that was not looked at in the Trash, and one that is there
// in another's place, whose folder or old name could not take it back. Undo still brings back what the record names.
// An item that was moved, replaced or put back is skipped, and its entry is marked so it is never tried again. The
// pass writes one row of the log's purge table with what it deleted and what it skipped, and why.
//
// The items the person put in the Trash are touched only while the opt-in core.elevated.purgeOwnTrash is on, off by
// default: then a top-level item of the home Trash that no list of MinMacs names, whose date added macOS keeps, goes
// once that date is older than the same window, by the same checked rename and delete.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// What one pass did. Sizes are what MMSizer's quick walk said deleting frees, read right before each delete.
@interface MMTrashPurgeResult : NSObject
@property (readonly) NSTimeInterval window;
@property (readonly) BOOL own;                          // the person's own items were looked at too
@property (readonly) NSInteger deleted, ownDeleted;
@property (readonly) uint64_t freedBytes, ownFreedBytes;
@property (readonly) NSInteger waiting;                 // MinMacs's items still inside their window
@property (readonly) NSTimeInterval nextAt;             // when the next of them leaves its window, 0 for none
/// [{rid, from, to, why}] for each item skipped this pass, and why: "its inode changed", "it was put back", ...
@property (readonly) NSArray<NSDictionary *> *skipped;
/// [{rid, from, to, bytes}] for each item deleted. Own items have no rid and no from.
@property (readonly) NSArray<NSDictionary *> *gone;
- (NSDictionary *)json;
@end

/// One pass, at now (seconds since 1970), with this window. own says whether the person's own items may go, which
/// the caller reads from the opt-in, MMTrashPurgeOwnOn. Blocks. Never on main. dryRun deletes nothing and says what
/// it would.
MMTrashPurgeResult *MMTrashPurge(NSTimeInterval now, NSTimeInterval window, BOOL own, BOOL dryRun);
/// The opt-in, core.elevated.purgeOwnTrash: only a stored Boolean true turns it on.
BOOL MMTrashPurgeOwnOn(void);
/// The last pass of this process, or nil.
MMTrashPurgeResult *_Nullable MMTrashPurgeLast(void);

NS_ASSUME_NONNULL_END
