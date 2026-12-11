// The main-thread watchdog, issue #55. Main never waits on disk, a process or the log, and a menu or card opens
// within one frame. The watchdog checks that: every pass of the main run loop that takes longer than the threshold
// is a stall, logged with main's stack as it was when the threshold passed.
//
// How it works. A run loop observer on main marks the start and end of each pass. The watchdog's own thread sleeps
// until a pass starts. While the pass runs it reads main's run state every millisecond. At start plus threshold, if
// the same pass still runs, it suspends main for a moment, reads its registers and walks its frame pointers, resumes
// it, and waits for the pass to end. Nothing is allocated while main is suspended. The symbols are looked up after
// main runs again.
//
// A pass can be long with nothing held on main: on a Mac with every core busy, main is ready to run and gets no CPU.
// A stall says how much of the pass that was, as readyMs, issue #84. No call gives that time for one thread, so it
// is the smaller of what the kernel counts for the whole process and what the reads of main's run state saw, and
// never the CPU main used. Main blocked, such as asleep or on a lock, is not ready, so that time stays in the stall.
// When the watchdog thread gets no CPU either, the time since its last read counts as ready, up to the process's
// number. A stall says how many reads it rests on and the longest gap between them, so that case shows: few reads
// or a long gap mean the watchdog thread was starved too, and readyMs is mostly the process's number. Under Rosetta
// that number comes out about 40 times too small, since the kernel counts it in the chip's own ticks and Rosetta's
// timebase says a tick is 1 ns. That only makes readyMs smaller and the stall longer: it never hides one.
//
// It is on in a debug build, DEBUG=1 ./build.sh, which defines MM_DEBUG, and wherever MINMACS_WATCHDOG=1 is set.
// Each stall goes to the unified log through NSLog, to <support folder>/stalls.log as one JSON line, and to
// MMWatchdogStalls for a test. When main is idle the watchdog thread sleeps, so it adds no wakeups at rest.
#import <Foundation/Foundation.h>

/// The threshold of issue #55: a pass over 50 ms is a stall.
extern const double MMWatchdogDefaultMs;

/// Starts the watchdog on main's run loop. Call on the main thread. A second call changes only the threshold.
void MMWatchdogStart(double thresholdMs);
/// Stops it on the main thread and waits for any admitted file append. Recorded stalls stay until MMWatchdogReset.
void MMWatchdogStop(void);
BOOL MMWatchdogRunning(void);
/// YES in a debug build or with MINMACS_WATCHDOG=1, so MMMain starts it.
BOOL MMWatchdogWanted(NSDictionary<NSString *, NSString *> *env);

/// The stalls so far, oldest first, as {ms, cpuMs, readyMs, looks, longestGapMs, state, at, stack, what}. ms is the
/// pass's wall time, cpuMs the CPU main used in it, and readyMs the part of it main was ready to run and had no CPU, so
/// ms less readyMs is how long main held the pass. looks is how many times the watchdog thread read main's run state
/// while the pass ran, and longestGapMs the longest time between two reads, counting from the pass's start and to its
/// end: a gap well over 1 ms means the watchdog thread had no CPU either. state is "waits" when main was blocked at the threshold, such as on disk or a
/// lock, and "runs" when it was on the CPU or ready for it. stack is main's frames at the threshold, innermost first, as
/// "image symbol + offset". what is the innermost frame in MinMacs's own code, or the innermost frame.
NSArray<NSDictionary *> *MMWatchdogStalls(void);
/// Clears the in-memory stalls, discards pending stalls, and waits for any admitted file append.
void MMWatchdogReset(void);
/// Passes the watchdog saw start, so a test can tell the observer runs.
NSUInteger MMWatchdogPasses(void);

#ifdef MM_TESTS
typedef NS_ENUM(NSUInteger, MMWatchdogTestPhase) {
    MMWatchdogTestSampled, MMWatchdogTestBeforePublish, MMWatchdogTestBeforeAppend, MMWatchdogTestAfterPublish,
};
/// Set on main before starting a run. The worker supplies the pass number outside the in-memory lock.
void MMWatchdogSetTestHook(void (^hook)(MMWatchdogTestPhase, uint64_t pass));
/// A stall on a fake clock: a pass from beginNs to endNs, with the watchdog's looks at lookNs[k] that saw main ready
/// when ready[k], cpuMs of main's CPU and processNoCPUMs as the kernel's number. Returns the record as stalls.log's
/// JSON line reads back, and the unified log's line in *logLine.
NSDictionary *MMWatchdogTestStall(uint64_t beginNs, const uint64_t *lookNs, const BOOL *ready, NSUInteger n, uint64_t endNs,
                                  double cpuMs, double processNoCPUMs, NSString **logLine);
#endif
