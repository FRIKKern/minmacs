// The account of the whole disk: every byte the startup Data volume says is used is measured and named, not measured
// yet, or something MinMacs cannot see. The three always add up to used, so nothing goes missing between them.
//
//   used       ATTR_VOL_SPACEUSED of the Data volume alone. statfs counts the whole APFS container, so macOS itself,
//              swap and any other volume in it are told apart as "others" and never read as hidden.
//   measured   one metadata walk of that volume. A hard-linked file counts once, and so do the blocks a clone family
//              shares, so the sum compares with what the volume says it uses.
//   not yet    what an unfinished walk left, or what was written since the walk ended.
//   cannot see what a finished walk did not find: locked folders, folders behind Full Disk Access, local snapshots,
//              deleted files an app still holds open, and the file system's own bookkeeping.
//
// A walk that is unfinished, too old, or ran while the disk moved a lot never gives a "cannot see" size.
// Everything here only reads names and sizes. It opens no file, asks for no permission or password, and offers no
// removal: without Full Disk Access it leaves alone every folder macOS would ask the person about.
#import <Foundation/Foundation.h>

struct statfs;

NS_ASSUME_NONNULL_BEGIN

/// One reading of a volume, in bytes. others is what the rest of its container uses.
typedef struct { uint64_t used, others, free, total; } MMDiskReading;
/// Reads the volume path lies on. NO when the volume does not say.
BOOL MMReadDisk(NSString *path, MMDiskReading *out);

/// Walks the volume mounted at root, on root's own device only. home is the home folder relative to root.
/// {at, complete, usedBefore, usedAfter, measured, files, fullDisk, parts: [{path, bytes}], lockedCount,
///  locked: [{path, why, owner}], skipped: [{path, why}], volume, homes, lockedGroups, snapshots}, why being "permission"
/// or "fullDisk", and for skipped "mounts" for /Volumes or "deep". Paths start at "/", without root.
/// locked holds the first 500 paths and every locked home folder; lockedCount counts them all.
/// homes: [{path, owner, bytes, locked, why}], every folder in /Users but the person's own and Shared, listed before the
/// walk. bytes is what was measured in it, absent when the walk never came there, locked how many folders inside are shut, and why is set when it is shut itself.
/// lockedGroups: {system, homes, own: {count, permission, fullDisk, owners: {name: count}}}, own being the person's home.
/// snapshots: [{path, walked, names}], path being where the volume is mounted, and names null when they cannot be read. nil when root, its volume's own numbers or the list of
/// mounted volumes cannot be read: with no such list no walk starts. It never opens a folder another volume is mounted
/// on, one mounted during the walk included. Blocks up to budget seconds; stop may end it sooner.
NSDictionary *_Nullable MMDiskWalk(NSString *root, NSString *_Nullable home, BOOL fullDisk, NSTimeInterval budget,
                                   BOOL (^_Nullable stop)(void));

/// The names of the local snapshots of the volume mounted at mount, as `diskutil apfs listSnapshots` lists them. Reads names
/// only. APFS gives no size for one. nil when they cannot be read.
NSArray<NSString *> *_Nullable MMReadSnapshots(NSString *mount);

/// What a folder that is known by name is, in one sentence, or nil.
NSString *_Nullable MMDiskKnownFolder(NSString *path);

typedef NS_ENUM(NSInteger, MMDiskAccountState) {
    MMDiskUnmeasured,    // no walk ended yet
    MMDiskPartial,       // the last walk did not finish
    MMDiskMoved,         // the disk changed too much during the walk, or shrank too much since, for the sum to hold
    MMDiskOld,           // the last walk is too old
    MMDiskWhole,         // the three parts are known
};

/// One account, immutable: a walk set against a reading. Pure, so a check builds it from made-up numbers.
@interface MMDiskAccount : NSObject
+ (instancetype)accountOf:(nullable NSDictionary *)walk reading:(MMDiskReading)reading now:(NSDate *)now;
/// The same, following the account shown before it, so Observatory's line holds still: one that shows about a walk goes
/// first under 4 GiB. A new walk starts afresh.
+ (instancetype)accountOf:(nullable NSDictionary *)walk reading:(MMDiskReading)reading now:(NSDate *)now after:(nullable MMDiskAccount *)shown;
@property (readonly) MMDiskAccountState state;
@property (readonly) MMDiskReading reading;
/// used == measured + notYet + cannotSee, always.
@property (readonly) uint64_t measured, notYet, cannotSee;
/// How long after its walk the next is due: 6 hours while nearly full, else a day. Sooner when 5 GB or more came since
/// or the walk does not hold: 30 minutes, then 2 hours, then 6 hours while such walks follow each other, so a disk that
/// never rests is not measured all day. One that did not finish starts at the 2 hours. Always 30 minutes when 20 GB or
/// more came since, or the disk became nearly full.
@property (readonly) NSTimeInterval nextWalkAfter;
/// Where in that row a walk now would stand, kept with it: 0 for one at its ordinary time.
@property (readonly) uint64_t nextRow;
@property (readonly) BOOL nearlyFull;                       // under a tenth of the disk is free
/// "About 140 GB" when MinMacs cannot see about 10 GB or more, else nil. The menu's headline and `minmacs status`.
@property (readonly, copy, nullable) NSString *headline;
/// "MinMacs cannot see about 140 GB on this disk.", with headline.
@property (readonly, copy, nullable) NSString *headlineSentence;
/// The sum, why, and what the person can do, most important first. nil when the disk has room and adds up.
@property (readonly, copy, nullable) NSString *words;
/// "27 GB left", while nearly full or with a headline.
@property (readonly, copy, nullable) NSString *leftWords;
/// The same for Observatory, in its Norwegian and its GiB: one line and one explanation, or nil when the disk is
/// accounted for to within 5 GiB, what it cannot see and what came since the last walk taken together. What came since the last walk counts as not accounted for. A missing, unfinished or old walk is said as it is, with when it ran.
@property (readonly, copy, nullable) NSString *observatoryLine, *observatoryWhy;
/// What the space Observatory's line speaks of can be, each cause apart: [{title, lines}]. First a sum whose numbers add up
/// to what the volume uses, then snapshots by volume, other people's home folders, locked system folders with their
/// owners, what is still unknown, and every locked folder. A cause nobody measured has no size. Empty with no line.
@property (readonly, copy) NSArray<NSDictionary *> *observatorySections;
/// How many locked folders are counted but not in the list.
@property (readonly) uint64_t lockedMissing;
/// A command that measures the folders permissions shut, for the person to run in Terminal. It only reads, and MinMacs
/// never runs it. nil with no such folder. A path with a control or an invisible character, or a backslash, is left out.
@property (readonly, copy, nullable) NSString *diagnosticCommand;
/// What to say once it is copied, with how many of the locked folders it measures.
@property (readonly, copy, nullable) NSString *diagnosticNote;
/// The whole account in lines, for `clutter disk`.
@property (readonly) NSArray<NSString *> *lines;
@property (readonly) NSDictionary *json;

/// The newest account: the running app's, else the saved walk set against a reading taken now. nil when the disk
/// cannot be read, and in a test home. Any queue; it never walks.
+ (nullable MMDiskAccount *)current;
/// The running app's account from memory, nil before its first reading. It reads nothing, so main may ask every second.
+ (nullable MMDiskAccount *)published;
/// The volume that is read and walked: the startup Data volume. nil in a test home.
+ (nullable NSString *)volume;
/// MMReadDisk, as the timer and the walk ask it.
+ (BOOL)readVolume:(NSString *)path into:(MMDiskReading *)out;
/// getmntinfo_r_np, as the walk asks it: the count, and a buffer the caller frees.
+ (int)readMounts:(struct statfs *_Nullable *_Nonnull)out;
/// MMReadSnapshots, as the walk asks it.
+ (nullable NSArray<NSString *> *)readSnapshots:(NSString *)mount;
/// YES from the moment a walk is asked for until it ended. Any queue.
+ (BOOL)measuring;
/// Seconds from the start to the first look at whether a walk is due, and between two looks.
+ (NSTimeInterval)every;
@end

/// Posted when the words of the account changed.
extern NSNotificationName const MMDiskAccountDidChangeNotification;
/// Starts the timer on MMQueue(@"core", @"disk.account") at background priority: one reading at once, one every
/// 5 minutes, and a walk when one is due, once a day, every 6 hours while nearly full, sooner after an unfinished one.
/// The released app starts this beside MMPaceStart and nothing else of Core. The first walk waits 5 minutes. Walks never
/// overlap, since the queue is serial. A quit in the middle loses that walk only: the last one stays in core/disk-account.json,
/// which is replaced whole, and the next start walks again.
void MMDiskAccountStart(void);
void MMDiskAccountStop(void);
/// Walks at the next chance, for Scan Now. Does nothing unless started.
void MMDiskAccountMeasureNow(void);

NS_ASSUME_NONNULL_END
