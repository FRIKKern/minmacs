// The clone-aware Sizer. Pattern P16 of SYNTHESIS.md section 1.2. PLAN.md section 3 lists it under Know.
// A size shown is what deleting frees. A pnpm node_modules that du calls 1.5 GB frees 2.8 MB.
#import <Foundation/Foundation.h>

/// P16. What one walk found.
typedef struct {
    uint64_t allocated;          // what du reports
    uint64_t freedIfDeleted;     // private bytes, with a clone id counted once when all its holders are in the set
    NSInteger files, errors;
    BOOL permissionDenied;      // access to the walk's root failed with EPERM or EACCES
    /// quick only: the files whose freed share a file outside the walk can change, a hard link or a clone that may
    /// share blocks. With none, what deleting frees moves only with a change inside the walk, issue #352.
    NSInteger sharedFiles;
} MMSize;

/// P16. Three tiers. Starts from NN internal/sizer, with getattrlistbulk as the periodic tier.
/// Walks run in the worker of P4 when the app calls them. The CLI may call them directly.
@interface MMSizer : NSObject
/// Tier 1, every periodic walk: getattrlistbulk with ATTR_CMNEXT_PRIVATESIZE and clone ids.
+ (MMSize)quick:(NSString *)root;
/// Tier 2, right before an action: NN's extent union through F_LOG2PHYS_EXT, over all roots together.
+ (uint64_t)exact:(NSArray<NSString *> *)roots;
/// Tier 3, for the undo record: free space on path's volume from statfs before and after action.
/// Returns the bytes freed, negative when the volume filled. action returns NO when it failed.
+ (int64_t)freedOnVolume:(NSString *)path by:(BOOL (^)(void))action;
@end

/// One entry of a folder as getattrlistbulk gives it, for the walk of the whole volume in MMDiskAccount.m.
typedef struct {
    const char *name;
    int32_t dev;                 // the volume the entry is on
    BOOL file, folder;           // a regular file, a folder, or neither
    BOOL mounted;                // a folder another volume is mounted on now, or an automount: opening it leaves this volume
    uint32_t links;
    uint64_t fileID, allocated, privateBytes;
    BOOL sharesWithClones;       // a full clone with another holder; privateBytes and cloneID say what it shares
    uint64_t cloneID;
} MMSizerEntry;
typedef BOOL (^MMSizerVisit)(const MMSizerEntry *entry);
/// Calls visit for every entry of the open folder until it returns NO. 0, or the errno that ended the read.
int MMSizerEachEntry(int dirfd, MMSizerVisit visit);

#ifdef MM_TESTS
typedef int (*MMSizerOpenFn)(const char *path, int flags);
/// Lets a fixture return a macOS permission error from the root directory open.
void MMUseSizerOpen(MMSizerOpenFn openRoot);
/// quick as it was before issue #352, with every inode kept until the walk ends, so a check can hold the two equal.
MMSize MMSizerQuickAllInodes(NSString *root);
#endif
