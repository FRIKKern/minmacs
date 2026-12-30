// The age of the clutter index, core/clutter.json, and what keeps it up to date in the released app.
//
// MMCoreStart starts the catalog's own timer, and the released app never calls MMCoreStart. MMPaceTick scans only with
// legacy effects on. So nothing in the released app wrote the index, and `clutter list` kept reading the last one an older
// build or `clutter scan` left. This scans every row once a day instead, and when the person asks.
//
// A scan starts the walk's own child process, git, hdiutil for an old disk image and, when PostgreSQL runs, psql. All of
// them only read. It writes MinMacs's own files: the index, the trend points and what it knows of the checkouts. It removes
// nothing, and nothing that removes reads the index without checking the item again.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MMClutterIndex : NSObject
/// When the index was last written by a scan. From memory, so main may ask every second. nil before the first.
+ (nullable NSDate *)updatedAt;
+ (BOOL)updating;
/// YES when the last scan of this run did not finish. The index is then as it was.
+ (BOOL)failed;
/// How many project folders the last walk for checkouts could not read. What lies in them is not in the index.
+ (NSUInteger)unread;
/// The saved index's own date, read from the catalog. Blocks.
+ (nullable NSDate *)saved;
/// Finds the checkouts, then scans every row. Blocks. NO when the index was left as it was: in a test home with no
/// clutter root, or when the walk for checkouts failed or found none of those whose build output is still there, since
/// that would then drop out of the index.
+ (BOOL)scan;
/// Whether a scan is due: none yet, one from over a day ago, or one dated ahead of the clock.
+ (BOOL)dueAfter:(nullable NSDate *)updated now:(NSDate *)now;
/// Observatory's words, in its Norwegian: when the index was updated, that it is old after 36 hours, what was not read, or
/// that it is updated now.
+ (NSString *)wordsFor:(nullable NSDate *)updated updating:(BOOL)updating failed:(BOOL)failed unread:(NSUInteger)unread now:(NSDate *)now;
@end

/// Reads the saved date at once, looks every 5 minutes whether a scan is due, and scans on MMQueue(@"core", @"clutter").
/// Only the released app starts this. On its own it scans only with Full Disk Access, so macOS never asks the person about
/// a folder because of it. After a scan that did not finish it waits an hour.
void MMClutterIndexStart(void);
void MMClutterIndexStop(void);
/// Scans now, for the person's press. Does nothing unless started, or while a scan runs.
void MMClutterIndexRefresh(void);

NS_ASSUME_NONNULL_END
