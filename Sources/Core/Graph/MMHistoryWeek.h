// The last 7 days of the whole Mac, one point an hour, for the window's strip and `minmacs history --days 7`.
// Nothing samples here. MMHistory hands over each hour that ended, onHour, as the mean of the minutes the graph builds
// filled in it, and this file writes it to the log's points table, off main, on its own queue: one INSERT OR REPLACE
// per series an hour, bucketed by the hour, so a second hand-over of one hour replaces the first. Each write prunes the
// points older than MMHistoryWeekKeepDays, so each series holds at most 8 x 24 points. The points outlive a restart.
// An hour the Mac was off or asleep for, or MinMacs was not running, has no point, and a reader shows a gap there.
#import <Foundation/Foundation.h>
#ifndef MM_ACTOR_BUILD
#import "Core/Graph/MMHistory.h"
#import "Core/Store/MMLog.h"
#endif

NS_ASSUME_NONNULL_BEGIN

extern NSString *const MMHistoryWeekMemory;             // @"core.memory.used", bytes
extern NSString *const MMHistoryWeekDisk;               // @"core.disk.free", bytes

#ifndef MM_ACTOR_BUILD
enum { MMHistoryWeekDays = 7, MMHistoryWeekKeepDays = 8 };

/// MMCoreStart calls this: the shared store's onHour writes to the shared log. MMCoreStop calls the stop.
void MMHistoryWeekStart(void);
void MMHistoryWeekStop(void);
/// The hand-over that writes to `log`, or to MMLog.shared when nil, on the queue no.guerrilla.minmacs.core.history.week.
MMHistoryHourDone MMHistoryWeekKeeper(MMLog *_Nullable log);
/// One hour's write as the keeper runs it: a point for each side that has a value, then the prune of both series.
void MMHistoryWeekWrite(MMLog *log, NSTimeInterval hourStart, double memoryUsed, double diskFree, NSTimeInterval now);
/// One series over the last `days` days, limited to 1 through MMHistoryWeekKeepDays. Each UTC hour is NSNumber bytes
/// or NSNull, oldest first. The last is the hour before the one `now` is in. firstAt gets the start of the first hour.
NSArray *MMHistoryWeekHours(MMLog *log, NSString *series, NSTimeInterval now, NSInteger days, NSTimeInterval *_Nullable firstAt);
/// How fast one series moves, measured from its kept hours. hours is how many hours held a value, spanHours the hours
/// from the first of them to the last. Under MMHistoryWeekTrendHours kept hours, measured is NO and nothing else is set.
/// Otherwise perDayBytes is the slope of a least-squares line through the kept hours, a day's worth, below zero when it
/// falls; newestBytes is the last kept value; fullInDays is how many days the newest lasts at that pace, -1 unless it falls.
/// When the last MMHistoryWeekStaleHours hours hold none, stale is YES and measured NO: old hours say nothing about now.
enum { MMHistoryWeekTrendHours = 24, MMHistoryWeekStaleHours = 2 };
typedef struct { BOOL measured; NSInteger hours, spanHours; double perDayBytes, newestBytes, fullInDays; BOOL stale; } MMHistoryWeekTrend;
MMHistoryWeekTrend MMHistoryWeekTrendOf(NSArray *values);
/// When the newest kept hour of a series ended, however old it is, or 0 for none.
NSTimeInterval MMHistoryWeekNewestEnd(MMLog *log, NSString *series, NSTimeInterval now);
/// YES when a series whose newest hour ended then is too old for a trend. NO for 0, a series with no hour.
BOOL MMHistoryWeekStale(NSTimeInterval newestEnd, NSTimeInterval now);
/// What `minmacs history --days <n> --json` prints: {days, hours, stepSeconds, keepDays, from, to, memoryUsedMB,
/// diskFreeMB, held: {memory, disk}, points: [{at, memoryUsedMB, diskFreeMB}], diskTrend: {perDayBytes, fullInDays,
/// hours, newestAt, stale}}. The two arrays hold one value an hour, null where none was kept. points lists only the hours that hold one.
/// diskTrend is MMHistoryWeekTrendOf the disk side: perDayBytes whole, fullInDays with one decimal, both null when it
/// is not measured, and fullInDays null too when the disk does not fill. newestAt is MMHistoryWeekNewestEnd, null for none.
NSDictionary *MMHistoryWeekJSON(MMLog *log, NSTimeInterval now, NSInteger days);
/// For the checks and for a reader's cache: the hours this process wrote, and how many of them on main, which stays
/// zero; and how many times this process read the points.
NSUInteger MMHistoryWeekWrites(void);
NSUInteger MMHistoryWeekMainWrites(void);
NSUInteger MMHistoryWeekReads(void);

#endif
NS_ASSUME_NONNULL_END
