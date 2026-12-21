// The clutter catalog. Patterns P28 to P30 of SYNTHESIS.md section 1.3.
// The catalog is data in registry/clutter/*.json beside registry/agents/, checked against registry/clutter-schema.json.
// Ported from Noo-Noo 0.7: the leak signatures of internal/leaks, the safety walls of internal/core/safety.go,
// the build targets of internal/modules/dev and the trend math of internal/trend.
// Scans run on MMQueue(@"core", @"clutter"), on each row's schedule or when the Chrome clone paths change.
// The five-second tick reads the catalog's last published items.
#import <Foundation/Foundation.h>
#import "Core/Know/MMSizer.h"

/// P28. The class of one clutter kind. Decision 1 decides how each class is removed:
/// a tool row through the tool's own command, build output and leftover temp folders to the Trash.
typedef NS_ENUM(NSInteger, MMClutterClass) {
    MMClutterCache,     // a cache an app rebuilds, such as ~/Library/Caches/<app>
    MMClutterTool,      // owned by a tool with its own cleanup command, such as the pnpm store
    MMClutterBuild,     // build output inside a project, such as .next or DerivedData
    MMClutterData,      // user data an owner keeps, such as Claude Code transcripts; report only
    MMClutterLeak,      // a leftover from an agent or tool that is gone, such as a temp folder
    MMClutterReport,    // shown with its size and the owner's own command, never acted on, such as the Trash
};
NSString *MMClutterClassName(MMClutterClass c);          // cache, tool, build, data, leak, report
BOOL MMClutterElevatedTemp(NSString *kindID);
BOOL MMClutterCheckedTrash(NSString *kindID);

/// The identity or contents accepted by a Chrome clone, elevated temp or guarded cache check, held through the Trash move.
@interface MMClutterTrashCheck : NSObject
@property (readonly) NSDictionary *identity;
@property (readonly, getter=isChromeClone) BOOL chromeClone;
- (BOOL)matchesPath:(NSString *)path;
/// Recheck the scope, contents, identity and live use for an approved empty family member. Returns 0 or an errno.
- (int)emptyDirectoryUseErrorAtPath:(NSString *)path;
/// Issue #319. For an installer or VM image payload, recheck right before the move that no attached disk image and no
/// process of any user uses it. Nil when nothing does or the check is not a payload's. Else why it stays, with
/// *inUse YES for a use found and NO for one that could not be ruled out.
- (NSString *)payloadUseProblemAtPath:(NSString *)path inUse:(BOOL *)inUse;
/// Recheck the root and the applicable parent or opt-in after the final process-use scan.
- (BOOL)matchesIdentityAtPath:(NSString *)path;
@end

/// P28. One row of registry/clutter/*.json.
/// Starts from NN's knowledge, seeded from the 52 rows of research track D, plus three leak rows of NN's signatures.
@interface MMClutterKind : NSObject
@property (readonly, copy) NSString *kindID, *title, *group;
@property (readonly) MMClutterClass klass;
@property (readonly) NSArray<NSString *> *paths;        // globs with ~ and ${...} expanded, see P30
@property (readonly) NSArray<NSString *> *names;        // folder names found inside the projects, such as node_modules
@property (readonly) NSArray<NSString *> *beside;       // one of these must sit next to a named folder, such as package.json
@property (readonly) NSArray<NSString *> *never;        // protected paths this row must never touch
@property (readonly) NSArray<NSString *> *quitFirst;    // bundle ids to quit before the cache is cleared
@property (readonly, copy) NSString *cleanup, *dryRun;  // the tool's command and its dry-run form, for MMClutterTool
@property (readonly) NSArray<NSString *> *cleanupArgs, *dryRunArgs;   // the same as argv; dryRunArgs nil when there is none
@property (readonly, copy) NSString *ownerSetting;      // for MMClutterData: "Claude Code keeps transcripts for 30 days"
@property (readonly, copy) NSString *owner;             // how the owner is found: project, session, derived-data, ...
@property (readonly, copy) NSString *rebuild, *advice, *workaround;
@property (readonly) BOOL reportOnly;                   // such as the root-owned simulator dyld cache
@property (readonly) BOOL skipWhenTracked;              // dist and build are skipped when git tracks them
/// YES only when the row says "rebuilt": a tool rebuilds or downloads all of it again, such as node_modules or the
/// pip cache. It no longer decides where an item goes: everything MinMacs removes keeps a way back, Act/MMRemoval.h.
/// A row with logs, hand-made content or a leftover never says it.
@property (readonly) BOOL rebuilt;
/// For a rebuilt row of folders inside projects: the files that prove its tool can rebuild this one, such as
/// package-lock.json beside node_modules. One must sit beside the folder now. The row's "rebuiltFrom", or its
/// "beside" when it has none. Empty for a row with neither, whose folders are then never proven.
@property (readonly) NSArray<NSString *> *rebuiltFrom;
@property (readonly) BOOL walk;                         // NO for a mount that must never be walked, such as simulator runtimes
/// A leak signature: "agent-scratch", "open", "aged", "family", or "aged-cache". Nil for a row with none.
@property (readonly, copy) NSString *signature;
@property (readonly) NSTimeInterval minAge;             // quiet time since the newest write or guarded cache access
@property (readonly) NSTimeInterval every;              // the shortest time between two scans of this row
@property (readonly) NSDictionary *json;
@end

/// What holds an item back right now. Read on the scan and again right before every action.
typedef NS_ENUM(NSInteger, MMClutterState) {
    MMClutterFree,      // its row lets it go and nothing holds it
    MMClutterLive,      // in use: a file open, a session alive, written too recently
    MMClutterKept,      // never acted on: data, report only, tracked by git, owned by root
};

/// The growth of one row's total size, from Noo-Noo's trend math: one point per day, a least-squares fit,
/// and the ratio of the newest point to the first point of the last week.
typedef struct {
    BOOL ok;                     // NO with fewer than two days
    double bytesPerDay;          // the slope; negative when it shrinks
    NSInteger windowDays, points;
    double firstBytes, lastBytes;
    double weekRatio;            // newest over the first point of the last 7 days, 0 when unknown
} MMClutterTrend;

/// P28 and P29. One thing found on disk that matches a kind.
@interface MMClutterItem : NSObject
@property (readonly) MMClutterKind *kind;
@property (readonly, copy) NSString *path;              // a family is named root/prefix-*, its members are in members
@property (readonly) NSArray<NSString *> *members;      // what a family holds, or the one path
/// A family's members judged one by one, -[MMClutterCatalog judge...]: the ones that may go now, each past the walls,
/// older than its quiet period (an empty folder 1 hour, family.emptyMinAge; anything else the row's minAge) and held
/// by no process. Empty for any other row. Read on the scan and again by inspect:, right before an action.
@property (readonly) NSArray<NSString *> *leftovers;
/// What an action on this item removes: a family's leftovers, or the members of any other row.
- (NSArray<NSString *> *)actOn;
/// Checks captured during inspection for the members approved by the age and activity checks.
@property (readonly, copy) NSDictionary<NSString *, MMClutterTrashCheck *> *trashChecks;
/// The scanned directory identity for a Chrome clone, also used as its finding's instance key.
@property (readonly, copy) NSString *chromeCloneIdentity;
/// P29. The project or install this item belongs to, from a back-link in the tool's own files:
/// DerivedData info.plist WorkspacePath, Playwright browsers.json, pnpm .modules.yaml storeDir, simulator device.plist.
/// For build output the checkout that holds it. nil when the tool keeps no back-link.
@property (readonly, copy) NSString *ownerPath;
@property (readonly) BOOL ownerGone;                    // the back-link points at a path that is gone
/// Why this item's rebuild is not proven now, or nil. Read on the scan and again by inspect:, right before an action.
/// A folder inside a project is proven only when git tracks nothing in it and one of the row's rebuiltFrom files sits
/// beside it. "Cannot say" is a reason. nil for a row that does not say rebuilt, which is never deleted as rebuildable,
/// and for a tool's own cache outside any project. Act/MMRemoval.h reads it.
@property (readonly, copy) NSString *unproven;
@property (readonly, copy) NSString *sessionID;         // an agent session the item belongs to, or nil
@property (readonly, copy) NSString *databaseName;      // the name of a reported PostgreSQL test database, or nil
/// What the item holds, less any other item that lies inside it, so a sum over the items counts no byte twice.
/// -inspect: reads the whole folder again, since removing the item takes all of it.
@property (readonly) MMSize size;
@property (readonly) NSDate *lastUsed;                  // newest modification or guarded cache file access
@property (readonly) MMClutterState state;
@property (readonly, copy) NSString *why;               // why it is live or kept, or why it may go
@property (readonly) MMClutterTrend trend;              // the growth of this item's row
/// "node-modules:/path/to/node_modules", stable across scans.
- (NSString *)key;
- (NSDictionary *)json;
@end

/// One comparison of Chrome clone paths on disk with the catalog's entries at the time of the check.
@interface MMChromeCloneInventory : NSObject
@property (readonly) NSUInteger diskCount, cachedCount;
@property (readonly, getter=isStale) BOOL stale;
/// A short line when the set of paths changed, including a replacement that kept the same count.
@property (readonly) NSString *line;
@property (readonly) NSDictionary *json;
@end

/// Posted on the catalog's queue after the items or the last clone comparison changed.
extern NSNotificationName const MMClutterDidChangeNotification;

/// P28 and P30. The loaded rows, and the paths they resolve to on this Mac.
@interface MMClutterCatalog : NSObject
+ (instancetype)shared;                                 // bundled rows, then the user's rows
/// Rows from these folders, later folders winning. Tests pass their own.
- (instancetype)initWithRowDirectories:(NSArray<NSString *> *)dirs;
@property (readonly) NSArray<MMClutterKind *> *kinds;
- (MMClutterKind *)kind:(NSString *)kindID;
/// The checkouts that build rows look in. MMCoreStart hands over the repo index's worktrees before every scan.
@property (copy) NSArray<NSString *> *projects;
@property (copy) NSArray<NSString *> *(^projectsProvider)(void);
/// YES in the app, where sizes come from MMSharedWorker. The CLI and tests size in process.
@property BOOL sizeWithWorker;
/// Scans every row now and returns the items. Blocks. Sizes come from MMSizer quick through the worker.
- (NSArray<MMClutterItem *> *)scan;
/// Scans rows past their "every" and the Chrome row when its paths changed. Blocks. Returns YES when items changed.
- (BOOL)scanDue;
/// The same, with no row's interval longer than most, never under 10 minutes. The pace, Core/MMPace.h, asks this
/// while the disk fills fast, so new leftovers are found before their row's own "every" comes round.
- (BOOL)scanDueWithin:(NSTimeInterval)most;
/// The items of the last scans, kept in Store/core/clutter.json across launches. Any queue, never blocks.
@property (readonly) NSArray<MMClutterItem *> *items;
/// The latest background comparison. Nil until the paths have been checked successfully. Any queue.
@property (readonly) MMChromeCloneInventory *chromeCloneInventory;
/// Compare with the exact items a CLI command displays. Reads only directory entries and never writes the catalog.
- (MMChromeCloneInventory *)readChromeCloneInventoryAgainst:(NSArray<MMClutterItem *> *)items;
/// When the newest row scan ended, or nil before the first.
@property (readonly) NSDate *lastScan;
/// The item at this path read again from disk, with its state and size, or nil when it is gone. Blocks.
- (MMClutterItem *)inspect:(MMClutterItem *)item;
/// The trend of the whole volume's used bytes over the trend window, from the points the scans wrote. Issue #89.
- (MMClutterTrend)volumeTrend;
/// Top-level home folders measured on the latest daily pass with at least two readings. Log only, no walk.
- (NSArray<NSDictionary *> *)homeFolderTrends;
/// The row that lists path, or nil when no row does.
- (MMClutterKind *)kindFor:(NSString *)path;
/// Why path must not be touched, or nil when it may. Only a path a listed row names may ever be acted on.
/// /System, /Library, /usr, /bin, /sbin, /private/etc, the home folder, its parents and its first level, the
/// support folder, a symlink, a path of another user and anything a row's "never" protects are always refused.
/// A Playwright revision also needs fresh evidence that no known install pins it.
/// kind nil looks the row up with kindFor:.
- (NSString *)whyNot:(NSString *)path kind:(MMClutterKind *)kind;
/// Also captures the checked identity of an allowed elevated temp item.
- (NSString *)whyNot:(NSString *)path kind:(MMClutterKind *)kind trashCheck:(MMClutterTrashCheck **)check;
/// whyNot:kind: of each path, read now in one pass, so a family's thousands of members resolve the walls' folders
/// and the checkouts once. Only the refused paths are keys, each with why.
- (NSDictionary<NSString *, NSString *> *)whyNotEach:(NSArray<NSString *> *)paths kind:(MMClutterKind *)kind;
- (NSDictionary<NSString *, NSString *> *)whyNotEach:(NSArray<NSString *> *)paths kind:(MMClutterKind *)kind
                                        trashChecks:(NSMutableDictionary<NSString *, MMClutterTrashCheck *> *)checks;
/// Starts the scan timer on MMQueue(@"core", @"clutter"): due rows a few minutes after launch, then every 5 minutes.
- (void)start;
- (void)stop;
/// Forgets the times of the last scans, so the next scanDue scans every row.
- (void)forgetScanTimes;
/// Refresh the selected scope after a setting or macOS permission changes, on the clutter queue.
- (void)refreshTrashMeasurement;
- (void)refreshTempCleanup;
/// Apply a failed Full Disk Access probe from the running app without waiting for a scan.
- (void)invalidateTrashMeasurement;
/// Whether the published Trash rows still match measurements in the verified catalog.
- (BOOL)hasVerifiedTrashMeasurementIn:(NSArray<MMClutterItem *> *)items;
@end

/// P30. A tool's cache folder, read from env vars and config files, never by running the tool.
/// New code. Running `yarn cache dir` started Corepack and downloaded Yarn during research track D.
/// tool is a row's id, such as "npm", "pnpm", "yarn", "uv" or "go". nil when nothing says where it is.
NSString *MMCachePathOf(NSString *tool);

/// The home folder the catalog reads. The person's own, or, in a test, $MINMACS_CLUTTER_ROOT/home.
/// With MINMACS_HOME set and no MINMACS_CLUTTER_ROOT inside it, nil, so a test never scans the person's files.
NSString *MMClutterHome(void);
/// "" for the person's Mac, or the folder inside MINMACS_HOME that stands in for / in a test.
NSString *MMClutterRoot(void);
/// A row's path pattern with ~, ${cache:<tool>}, ${claude}, ${codex} and ${support} expanded and, in a test, rebased.
NSString *MMClutterExpand(NSString *pattern);
/// The binary of a tool command, such as xcrun or pnpm, from the usual install folders. In a test only $MINMACS_TOOLS.
NSString *MMClutterToolPath(NSString *name);

/// Noo-Noo's trend math, internal/trend. points holds packed MMTrendPoint values from -[MMLog points:since:],
/// oldest first. One point per day is kept, the last of the day, before the fit.
MMClutterTrend MMClutterTrendOf(NSData *points, NSDate *now);
/// The trend series of one row in the log, such as "noonoo.disk.pnpm-store".
NSString *MMClutterSeries(NSString *kindID);

/// The row name of the series that holds the used bytes of the whole volume, one point a day, issue #89.
/// Every scan writes it, so `clutter trends` can say how much of the disk's growth the rows explain.
extern NSString *const MMClutterVolumeKind;
/// The used bytes of the volume the home folder is on, from statfs, 0 when it fails. With MINMACS_HOME set it is 0,
/// so a test never records the person's disk, or $MINMACS_TEST_VOLUME_USED in a build with MM_TESTS, issue #132.
uint64_t MMClutterVolumeUsed(void);
/// The row folders $MINMACS_CLUTTER_ROWS names, split at ":", only when MINMACS_HOME is set; else nil. What
/// MMClutterCatalog loads when it is not nil. It reads the environment alone, so a check can ask the gate without
/// making MinMacs's support folder, issue #132.
NSArray<NSString *> *MMClutterTestRowDirectories(void);
/// The bytes of swap in use now, from sysctl vm.swapusage. Swap files sit on the disk and go when memory comes back.
uint64_t MMClutterSwapUsed(void);

/// The paths among roots that a process of this user holds open, as its cwd, its executable or an open file.
/// libproc's own reads, the in-process form of NN's `lsof +D`. Blocks, so only scans and actions call it.
NSSet<NSString *> *MMOpenUnder(NSArray<NSString *> *roots);
