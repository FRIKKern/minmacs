// The pace: how fast the disk fills now, and how often and how deep cleanup runs because of it.
//
// MMHistory holds the disk's free space minute by minute for the last hour, in memory. Each minute the pace keeps the
// newest of those values in the log as one point per 5 minutes, MMPaceSeries, for 12 hours, so the fit survives a
// restart and a cold CLI reads it too. Nothing new is sampled: the value is the one the graph build already read.
// The release app runs no graph, so there the pace reads the volume's free space itself, one statfs a minute, and also
// keeps each ended hour as one point of MMHistoryWeekDisk. In a read-only build that is all it does: MMPaceTick returns
// at MMLegacyEffectsAllowed, before any cleanup run and before the Trash.
//
//   free space ──► MMPaceFitOf ──► MMPaceDecide ──► interval, depth, Trash window ──► a cleanup run when due
//   (5-min points,  (robust slope)  (time to the limit)
//    last 3 hours)
//
// The fit is a Theil-Sen slope over the pairs of points at most 30 minutes apart: the median of their slopes. A pair
// across a longer gap, such as a sleep, is never used, and one jump, such as a cleanup that freed 30 GB, moves only the
// few pairs that span it, so the median holds. Fewer than 4 points, under 20 minutes of span, or fewer than 3 pairs
// is not measured, and then the pace asks for nothing: the schedule MinMacs always had runs as the backstop. The same
// holds when the newest point is MMPaceStaleAfter old: a rate from before MinMacs stopped says nothing about now.
//
// The limit is the one MinMacs already calls nearly full, MMPaceLimit: under 10 GiB or under 5 percent free.
// Time to full is how long the free space above that limit lasts at the rate measured.
//
// A cleanup run started by the pace rescans the clutter rows that are older than the interval, then asks for a review
// of Noo-Noo, whose mode then acts as it always does. Under urgent pressure that pass runs one tier deeper, Proactive
// as Eager, never from Off. Runs are never closer than MMPaceMinInterval, and the hourly review and each row's own
// "every" stay as they were. Each run writes a row to the log's pace table with why it started.
#import <Foundation/Foundation.h>
#import "Core/Store/MMLog.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const MMPaceSeries;                    // @"core.disk.free.recent", bytes free, one point per 5 minutes
extern NSString *const MMPaceTable;                     // @"pace", one row per run the pace started

/// The bounds. A run is never closer than the minimum, and the slowest pace-driven run is the maximum. Calm asks for
/// none: the backstop schedule runs alone.
extern const NSTimeInterval MMPaceMinInterval;          // 10 minutes, the review broker's own gap
extern const NSTimeInterval MMPaceMaxInterval;          // 6 hours
extern const NSTimeInterval MMPaceWindow;               // 3 hours of points are fitted
extern const NSTimeInterval MMPaceMaxPairGap;           // 30 minutes: a pair further apart spans a gap
extern const NSTimeInterval MMPaceStaleAfter;           // 2 hours: with no newer point there is no rate
extern const NSTimeInterval MMPaceSilentAfter;          // 15 minutes, three points missed: nothing measures now
extern const NSInteger MMPaceMinPoints;                 // 4
extern const NSTimeInterval MMPaceMinSpan;              // 20 minutes
/// The undo window of what MinMacs sent to the Trash: 24 hours when calm, never under 1 hour.
extern const NSTimeInterval MMPaceTrashWindowDefault, MMPaceTrashWindowFloor;

/// One robust fit of the free space. fillBytesPerHour is above zero while the disk fills, below while it frees.
typedef struct {
    BOOL measured;
    NSInteger points, pairs;                            // the points in the window, and the pairs that were fitted
    NSTimeInterval span;                                // seconds from the first point in the window to the last
    double fillBytesPerHour;
    double newestFree;                                  // the newest point, bytes
    NSTimeInterval newestAt;
} MMPaceFit;

/// The fit of points, packed MMTrendPoint values oldest first, as -[MMLog points:since:] gives them. Only the points
/// in the MMPaceWindow before now count, and none after now.
MMPaceFit MMPaceFitOf(NSData *points, NSTimeInterval now);

typedef NS_ENUM(NSInteger, MMPaceLevel) {
    MMPaceCalm = 0,         // not filling, or full in more than 48 hours: the backstop schedule alone
    MMPaceBusy,             // full within 48 hours: cleanup runs more often
    MMPaceUrgent,           // full within 6 hours: more often, one tier deeper, and the Trash window shrinks
    MMPaceFull,             // at or under the limit now
};
NSString *MMPaceLevelName(MMPaceLevel level);           // calm, busy, urgent, full

/// What the pace asks for now.
typedef struct {
    MMPaceLevel level;
    uint64_t limitBytes;                                // MMPaceLimit of the total
    double hoursToLimit;                                // -1 when the disk does not fill at this pace; 0 when at the limit
    NSTimeInterval interval;                            // 0: no run of its own. Else between the two bounds
    BOOL deeper;                                        // the mode pass runs one tier deeper
    NSTimeInterval trashWindow;                         // how long MinMacs's own items wait in the Trash
} MMPaceDecision;

/// Nearly full, as MinMacs has always said it: under 10 GiB, or under 5 percent of total.
uint64_t MMPaceLimit(uint64_t totalBytes);
/// The decision for this fit and the disk as it is now. free and total are bytes on the home volume.
MMPaceDecision MMPaceDecide(MMPaceFit fit, uint64_t freeBytes, uint64_t totalBytes);
/// The interval alone, for a time to the limit in hours: a twelfth of it, within the bounds. -1 or calm gives 0.
NSTimeInterval MMPaceIntervalFor(double hoursToLimit);
/// The Trash window alone: 24 hours, or a quarter of the time to the limit when that is shorter, never under 1 hour.
NSTimeInterval MMPaceTrashWindowFor(double hoursToLimit);
/// "rate 4.2 GiB/h, time to full 3.5 h", the words each run's log row and os_log line give.
NSString *MMPaceWords(MMPaceFit fit, MMPaceDecision d);
/// {measured, level, fillBytesPerHour, hoursToLimit, limitBytes, freeBytes, totalBytes, points, spanMinutes,
///  intervalSeconds, deeper, trashWindowHours, lastRun, lastRunWhy, newestAt, measuring, stale}. newestAt is when the newest
///  point was measured, null for none. measuring is NO once it is MMPaceSilentAfter old or there is none, and stale says
///  it is MMPaceStaleAfter old. fillBytesPerHour and hoursToLimit are null when
/// not measured; hoursToLimit null too when the disk does not fill. Sizes in bytes, as every --json.
NSDictionary *MMPaceJSON(MMPaceFit fit, MMPaceDecision d, uint64_t freeBytes, uint64_t totalBytes);

#pragma mark The running pace

/// The pace as of now, read from the log: the fit, the decision and the disk. Any queue but main in the app.
/// log nil uses MMLog.shared. now 0 uses the clock.
NSDictionary *MMPaceNowJSON(MMLog *_Nullable log, NSTimeInterval now);
/// The last decision the running pace made, for a reader on any queue, main included. measured NO before the first.
MMPaceDecision MMPaceCurrent(MMPaceFit *_Nullable fit);
/// The running pace's decision once it ticked, else one read now from the log, as a cold CLI has it. Off main in the
/// app; a CLI may call it on main.
MMPaceDecision MMPaceNow(MMPaceFit *_Nullable fit);
/// YES while the pace asks the next mode pass to run one tier deeper. Any queue.
BOOL MMPaceDeeper(void);
/// The mode a pass runs in under the pace: Proactive as Eager while MMPaceDeeper, never from Idle.
NSInteger MMPaceModeFor(NSInteger mode);
/// When the newest row of the log's pace table was written, seconds since 1970, or 0 for none. The running pace seeds its
/// last run from it at its first tick, so the bounds hold across a restart.
NSTimeInterval MMPaceLastRunAt(MMLog *_Nullable log);
/// YES when a run is due: the decision asks for one, and the interval, never under MMPaceMinInterval, has passed since
/// lastRun. A lastRun after now is not due: as far as this clock can tell it ran just now.
BOOL MMPaceRunDue(MMPaceDecision d, NSTimeInterval lastRun, NSTimeInterval now);
/// Notes one free-space value in the log's series, one point per 5 minutes, and prunes points past 12 hours.
void MMPaceNote(MMLog *log, double freeBytes, NSTimeInterval at);
/// Starts the minute timer on no.guerrilla.minmacs.core.pace: it keeps the newest free space MMHistory holds, fits,
/// decides, starts a run when one is due, and empties what MinMacs itself sent to the Trash once its window passed.
/// A read-only build only measures, and measures once at the start too.
void MMPaceStart(void);
/// How long to wait before the log is tried again after it failed to open this many times: 1 minute, twice as long each
/// time, and never over an hour.
NSTimeInterval MMPaceRetryAfter(NSInteger failures);
/// One sampling pass on the pace queue. While the log is not open it only tries to open it, MMPaceRetryAfter.
void MMPaceTick(void);
/// Stops the timer and waits for nothing. A tick under way writes its point whole or not at all.
void MMPaceStop(void);
/// Whether the timer runs. Main thread, as MMPaceStart and MMPaceStop.
BOOL MMPaceRunning(void);

NS_ASSUME_NONNULL_END
