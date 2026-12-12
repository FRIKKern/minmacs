// What one checkout holds on disk, and when its files last changed. Part of P16, the Sizer, for worktrees.
// WorkForest reads these facts to say what removing a worktree frees and whether someone still works in it.
// Starts from WalkDisk in WF Trees.m:296. One walk per worktree on Core's own queue, never on main.
#import <Foundation/Foundation.h>

/// P16. One walk of one checkout. The walk skips .git, nested repos and worktrees, and follows no symlink.
@interface MMTreeDiskFacts : NSObject
@property (readonly) uint64_t allocated;               // what du says
@property (readonly) uint64_t freed;                   // what deleting frees, from +[MMSizer quick:]
@property (readonly) uint64_t cacheBytes;              // the part in cache folders such as node_modules
@property (readonly) NSInteger files;
/// The newest file or folder change outside .git and the caches. A folder's time counts, so a deleted file shows.
@property (readonly) NSDate *touched;
@property (readonly) NSDate *created;                  // when the checkout's .git was made
@property (readonly) NSDate *at;                       // when the walk ran
- (NSDictionary *)json;
+ (instancetype)fromJSON:(NSDictionary *)json;
@end

/// How fresh an answer must be.
typedef NS_ENUM(NSInteger, MMTreeDiskRead) {
    MMTreeDiskCached,      // never blocks: the last walk, possibly stale, or nil; a stale one walks again in the background
    MMTreeDiskFresh,       // blocks when the last walk is stale: older than 15 minutes, or the folder itself changed since.
                           // A walk the watch vouches for stays fresh up to 6 hours, see startWatching.
    MMTreeDiskNow,         // always walks now, as right before an action
};
// Issue #320: a walk counts only when it read the whole checkout, the checkout's own stamp, its device, inode and
// change time, held still while it ran, and the watch saw no change inside it meanwhile. Any other walk returns nil,
// Now and Fresh included, and replaces no walk: the last walk that counted, of the same folder, stays for lastWalkOf:.
// After a walk that fell short factsFor:read: gives nil for the folder, as not sized, until a walk that counts; after
// one the folder changed during, a cached read gives the kept walk, and no read takes it as fresh. A cached read tries
// either again after 15 minutes on a clock the wall clock does not move, not at every read. All a walk decided of a
// folder is kept in its one entry in treedisk.json, so another process, such as the CLI, or the next launch knows it
// too. A walk that a walk begun later overtook leaves the folder's entry as that one decided it, also after forget:.

/// P16. The walks, kept in Store/treedisk.json across launches.
@interface MMTreeDisk : NSObject
+ (instancetype)shared;
/// Folder names whose files are rebuildable. Their size counts as cacheBytes and their changes are not work.
@property (copy) NSArray<NSString *> *cacheNames;
- (MMTreeDiskFacts *)factsFor:(NSString *)path read:(MMTreeDiskRead)read;
/// The last walk of a folder as it is kept, however old, or nil when none ended. It never walks and queues none,
/// so it is safe right before the folder is removed.
- (MMTreeDiskFacts *)lastWalkOf:(NSString *)path;
/// Drops the walks of checkouts that are gone. Each keeps the ticket of its last deciding walk until the next launch,
/// issue #320, so a walk begun before that one changes nothing when it ends.
- (void)forget:(NSSet<NSString *> *)livePaths;
/// Issue #52. Moves each time a walk stores its answer, so an expert's input digest knows the disk facts changed,
/// and when a walk that ended short leaves a sized folder not sized, issue #320.
/// forget: does not move it, since it drops only checkouts no finding names.
@property (readonly) uint64_t generation;
/// Issue #352. One FSEvents stream over every folder read, started again at most 2 seconds after a new one is read,
/// with its event id saved as treedisk.eventid. A walk is vouched for when the stream covered its folder before the
/// walk began, reported no change anywhere inside it since, node_modules and .git included, and no file in it shares
/// blocks or links with a file outside, by +[MMSizer quick:]'s sharedFiles. Such a walk stays fresh up to 6 hours, and
/// a file it left out as dated ahead of the clock ends that once the clock reaches it. A change of the folder's own
/// change time still makes any walk stale at once. Not in the CLI: with no watch, a walk is fresh for 15 minutes.
- (void)startWatching;
- (void)stopWatching;
/// Counters since launch, for the checks and the bench: walks, the walks that ran; entries, the files and folders
/// those walks read; skips, the reads past 15 minutes the watch vouched for; marks, the changes the watch reported
/// in a checkout; trusted and watched, folders now.
- (NSDictionary<NSString *, NSNumber *> *)stats;
@end

#ifdef MM_TESTS
#import "Core/Know/MMSizer.h"
/// Compiled only with -DMM_TESTS. Seconds added to every walk's age, so a check can let 15 minutes pass at once.
extern NSTimeInterval MMTreeDiskTestSkew;
/// Compiled only with -DMM_TESTS. When set, a walk's Sizer pass calls it in place of +[MMSizer quick:], so a check
/// can tell what the fts pass finds short from what the Sizer pass does.
extern MMSize (*MMTreeDiskTestQuick)(NSString *root);
@interface MMTreeDisk (Checks)
/// Returns once every background walk queued so far has ended.
- (void)waitForWalksForTesting;
/// Writes treedisk.json now, so another MMTreeDisk reads what this one decided, as the next launch or the CLI would.
- (void)saveForTesting;
/// Counts a change inside path, as the watch does when it reports one.
- (void)markForTesting:(NSString *)path;
/// Starts a watch that is due now, then drains the events FSEvents holds for it.
- (void)flushWatchForTesting;
@end
#endif
/// Posted on the disk queue when a background walk finished with new facts: any fact but the time of the walk moved.
extern NSNotificationName const MMTreeDiskDidChangeNotification;
