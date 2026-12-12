// Where a background pass may read, D3. macOS asks the person before an app reads a removable volume, a network
// volume, Desktop, Documents, Downloads or iCloud Drive, and the open() that asked waits until someone answers.
// On a Mac nobody sits at, that is forever: in the field the session read and a repo watch each sat in such an open()
// on a removable volume after an update re-signed the app, and every CLI call behind them failed.
//
// So a pass that nobody started never opens such a place unless MinMacs has Full Disk Access, which covers all of
// them and makes macOS answer at once. The check uses the kernel's mount table and lstat()s and readlink()s the path
// from the top down, stopping at the first part that lies on another volume or in a guarded folder: nothing inside
// a guarded place is ever touched. With kernel notifications available, the mount table is cached for up to
// three seconds and dropped on mount, unmount or mount-point rename. Local volume kinds are kept after checking
// the device and querying its attributes.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Why path is in a place macOS guards with a prompt, or why its path or volume could not be inspected.
/// Symlinks and device identity on the way are checked on each call. Any queue.
NSString *_Nullable MMPathGuardedWhy(NSString *path);

/// Why a pass that nobody started leaves path alone. Full Disk Access clears guards for macOS prompts.
/// Inspection failures still leave the path alone. nil when it may read path. Any queue.
NSString *_Nullable MMBackgroundReadWhyNot(NSString *path);
/// Also reports whether a known prompt guard is the reason the path was skipped.
NSString *_Nullable MMBackgroundReadWhyNotWithHint(NSString *path, BOOL *_Nullable needsFullDiskAccess);

/// The guarded paths a pass left alone since launch, path to why, for `minmacs worktrees` and the checks.
NSDictionary<NSString *, NSString *> *MMGuardedSkips(void);

#ifdef MM_TESTS
/// Compiled only with -DMM_TESTS. classify sees each part of a path on the way down, already resolved, and returns
/// why it counts as a guarded volume, or nil, in place of the mount table. nil puts the real check back.
void MMVolumesUseClassifier(NSString *_Nullable (^_Nullable classify)(NSString *resolvedPrefix));
/// Supplies a fixture mount table. The reader returns its count and a buffer the caller frees, as getmntinfo_r_np does.
struct statfs;
typedef int (*MMMountTableReader)(struct statfs *_Nullable *_Nonnull mounts, int flags);
void MMVolumesUseMountReader(MMMountTableReader _Nullable reader);
/// Supplies mount change notifications for a fixture table. 0 for none, positive for a change, negative if unavailable.
void MMVolumesUseMountChangeReader(int (^_Nullable reader)(void));
/// Supplies NSURL volume attributes, queried with the verified path. nil restores the real attribute read.
void MMVolumesUseAttributeReader(NSDictionary *(^_Nullable reader)(NSString *path));
/// Supplies _PC_CASE_SENSITIVE for a parent directory. nil restores pathconf.
void MMVolumesUseCaseSensitivityReader(long (^_Nullable reader)(const char *parent));
/// Drops every kept answer.
void MMVolumesForget(void);
#endif

NS_ASSUME_NONNULL_END
