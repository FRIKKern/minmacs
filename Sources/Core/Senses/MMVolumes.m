// Where a background pass may read, MMVolumes.h. The mount table and lstat() from the top down: nothing inside a
// guarded place is opened to find out that it is one.
#import "Core/Senses/MMVolumes.h"
#import "Core/Senses/MMPermissions.h"
#include <errno.h>
#include <os/lock.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

static const int kMaxLinks = 32;             // symlinks followed on one path, as the kernel's MAXSYMLINKS
static NSString *const kMissingMount = @"on a volume MinMacs could not find in the mount table";
static const char kDataPrefix[] = "/System/Volumes/Data";

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, id> *gVolumes;      // mount identity to why, or NSNull for verified internal volumes
static NSMutableDictionary<NSString *, NSString *> *gSkips;
#ifdef MM_TESTS
static NSString *_Nullable (^gClassify)(NSString *);
static MMMountTableReader gMountReader;
static long (^gReadCaseSensitivity)(const char *);
#endif

static const char *DataRelative(const char *path) {
    size_t length = sizeof kDataPrefix - 1;
    return strncasecmp(path, kDataPrefix, length) == 0 && path[length] == '/' ? path + length : path;
}

static BOOL ParentIsCaseSensitive(const char *parent) {
#ifdef MM_TESTS
    os_unfair_lock_lock(&gLock);
    long (^read)(const char *) = gReadCaseSensitivity;
    os_unfair_lock_unlock(&gLock);
    if (read) return read(parent) > 0;
#endif
    // If the filesystem cannot answer, keep guarding alternate spellings.
    return pathconf(parent, _PC_CASE_SENSITIVE) > 0;
}

/// The folders macOS asks about inside the home folder, including when reached through the startup Data volume.
static NSString *HomeGuardWhy(NSString *path) {
    static NSDictionary<NSString *, NSString *> *guarded;
    static NSDictionary<NSString *, NSString *> *spellings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *home = NSHomeDirectory().stringByStandardizingPath;
        const char *homePath = home.fileSystemRepresentation;
        if (DataRelative(homePath) != homePath) home = [home substringFromIndex:sizeof kDataPrefix - 1];
        guarded = @{[home stringByAppendingPathComponent:@"Desktop"]: @"in Desktop",
                    [home stringByAppendingPathComponent:@"Documents"]: @"in Documents",
                    [home stringByAppendingPathComponent:@"Downloads"]: @"in Downloads",
                    [home stringByAppendingPathComponent:@"Library/Mobile Documents"]: @"in iCloud Drive",
                    [home stringByAppendingPathComponent:@"Library/CloudStorage"]: @"in a cloud drive's folder"};
        NSMutableDictionary *paths = [NSMutableDictionary dictionaryWithCapacity:guarded.count];
        for (NSString *folder in guarded) paths[folder.lowercaseString] = folder;
        spellings = [paths copy];
    });
    NSString *folded = path.lowercaseString;
    BOOL dataAlias = [folded hasPrefix:@"/system/volumes/data/"];
    if (dataAlias) folded = [folded substringFromIndex:sizeof kDataPrefix - 1];
    NSString *folder = spellings[folded];
    if (!folder) return nil;
    NSString *expected = dataAlias ? [@(kDataPrefix) stringByAppendingString:folder] : folder;
    NSString *actual = path;
    // Check only parents the walk already cleared, since a component can cross onto a different volume.
    while (![actual isEqualToString:expected]) {
        NSString *parent = actual.stringByDeletingLastPathComponent;
        if (![actual.lastPathComponent isEqualToString:expected.lastPathComponent] &&
            ParentIsCaseSensitive(parent.fileSystemRepresentation)) return nil;
        actual = parent;
        expected = expected.stringByDeletingLastPathComponent;
    }
    return guarded[folder];
}

static BOOL MountSpellingMatches(const char *mountName, const char *path, const char *suffix) {
    if (strcasecmp(mountName, suffix) != 0) return NO;
    if (strcmp(mountName, suffix) == 0) return YES;
    // Only query parents already cleared by the walk. Each differing component can be on a different volume.
    for (const char *part = suffix + 1; *part; ) {
        size_t length = strcspn(part, "/");
        if (memcmp(mountName + (part - suffix), part, length) != 0) {
            size_t parentLength = MAX(1, part - path - 1);
            char parent[PATH_MAX];
            if (parentLength >= sizeof parent) return YES;
            memcpy(parent, path, parentLength);
            parent[parentLength] = 0;
            if (ParentIsCaseSensitive(parent)) return NO;
        }
        part += length;
        if (*part == '/') part++;
    }
    return YES;
}

static const struct statfs *MountAt(const struct statfs *mounts, int count, const char *path) {
    const char *relative = DataRelative(path);
    const struct statfs *folded = NULL;
    const struct statfs *alias = NULL;
    for (int i = 0; i < count; i++) {
        const char *at = mounts[i].f_mntonname;
        if (at[0] != '/' || strnlen(at, sizeof mounts[i].f_mntonname) == sizeof mounts[i].f_mntonname) continue;
        if (strcmp(at, path) == 0) return &mounts[i];
        if (MountSpellingMatches(at, path, path)) folded = &mounts[i];
        const char *relativeAt = DataRelative(at);
        if ((relativeAt != at) != (relative != path) && MountSpellingMatches(relativeAt, path, relative)) alias = &mounts[i];
    }
    return folded ?: alias;
}

static const struct statfs *MountOf(const struct statfs *mounts, int count, dev_t dev) {
    for (int i = 0; i < count; i++)
        if ((dev_t)mounts[i].f_fsid.val[0] == dev) return &mounts[i];
    return NULL;
}

static NSString *MountString(const char *bytes, size_t size) {
    size_t length = strnlen(bytes, size);
    if (!length || length == size) return nil;
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
}

static NSString *InspectionWhy(int error) {
    if (error) return @(strerror(error));
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError userInfo:nil].localizedDescription;
}

static void KeepVolume(NSString *key, NSString *why) {
    os_unfair_lock_lock(&gLock);
    if (!gVolumes) gVolumes = [NSMutableDictionary new];
    gVolumes[key] = why ?: NSNull.null;
    os_unfair_lock_unlock(&gLock);
}

static NSString *VolumeWhy(const struct statfs *m, NSString **failure, NSString **allowKey) {
    if (!m || m->f_mntonname[0] != '/') { *failure = kMissingMount; return nil; }
    if ((m->f_flags & MNT_LOCAL) && !(m->f_flags & MNT_REMOVABLE) &&
        (!strcmp(m->f_mntonname, "/") || (!strncmp(m->f_mntonname, "/System/Volumes/", 16) &&
                                         !strncmp(m->f_fstypename, "apfs", sizeof m->f_fstypename)))) return nil;
    NSString *at = MountString(m->f_mntonname, sizeof m->f_mntonname);
    if (!at) { *failure = InspectionWhy(0); return nil; }
    if (!(m->f_flags & MNT_LOCAL)) return [@"on a network volume, " stringByAppendingString:at];
    if (m->f_flags & MNT_REMOVABLE) return [@"on a removable volume, " stringByAppendingString:at];

    NSString *from = MountString(m->f_mntfromname, sizeof m->f_mntfromname);
    if (!from) { *failure = InspectionWhy(0); return nil; }
    NSString *key = [NSString stringWithFormat:@"%d:%d %u %@ %@", m->f_fsid.val[0], m->f_fsid.val[1], m->f_flags, at, from];
    os_unfair_lock_lock(&gLock);
    id kept = gVolumes[key];
    os_unfair_lock_unlock(&gLock);
    if (kept) return kept == NSNull.null ? nil : kept;

    NSDictionary *v = [[NSURL fileURLWithPath:at isDirectory:YES] resourceValuesForKeys:@[NSURLVolumeIsRemovableKey,
        NSURLVolumeIsEjectableKey, NSURLVolumeIsInternalKey, NSURLVolumeIsLocalKey] error:nil];
    NSString *why = nil;
    if ([v[NSURLVolumeIsLocalKey] isEqual:@NO]) why = [@"on a network volume, " stringByAppendingString:at];
    else if ([v[NSURLVolumeIsRemovableKey] isEqual:@YES] || [v[NSURLVolumeIsEjectableKey] isEqual:@YES])
        why = [@"on a removable volume, " stringByAppendingString:at];
    else if ([v[NSURLVolumeIsInternalKey] isEqual:@NO]) why = [@"on an external volume, " stringByAppendingString:at];
    else if (![v[NSURLVolumeIsInternalKey] isEqual:@YES] || ![v[NSURLVolumeIsLocalKey] isEqual:@YES] ||
             ![v[NSURLVolumeIsRemovableKey] isEqual:@NO] || ![v[NSURLVolumeIsEjectableKey] isEqual:@NO]) {
        *failure = InspectionWhy(0);
        return nil;
    }

    if (why) KeepVolume(key, why);
    else *allowKey = key;
    return why;
}

static NSString *PathWhy(NSString *full, const struct statfs *mounts, int count, NSString *(^classify)(NSString *),
                         NSString **failure) {
    NSMutableArray<NSString *> *todo = [full.pathComponents mutableCopy];
    NSString *at = @"/";
    int links = 0;
    dev_t lastDev = 0;
    BOOL haveDev = NO;
    while (todo.count) {
        NSString *c = todo.firstObject;
        [todo removeObjectAtIndex:0];
        if (!c.length || [c isEqualToString:@"/"] || [c isEqualToString:@"."]) continue;
        if ([c isEqualToString:@".."]) { at = at.stringByDeletingLastPathComponent; continue; }
        NSString *next = [at stringByAppendingPathComponent:c];
        NSString *why = (classify ? classify(next) : nil) ?: HomeGuardWhy(next);
        if (why) return why;
        const char *name = next.fileSystemRepresentation;
        const struct statfs *mount = MountAt(mounts, count, name);
        NSString *allowKey = nil;
        if (mount) {   // check a known mount before even lstat() can reach it
            why = VolumeWhy(mount, failure, &allowKey);
            if (why || *failure) return why;
        }
        struct stat st;
        if (lstat(name, &st) != 0) {
            int error = errno;
            if (error != ENOENT && error != ENOTDIR) *failure = InspectionWhy(error);
            return nil;
        }
        if (S_ISLNK(st.st_mode)) {
            if (++links > kMaxLinks) return nil;   // the kernel refuses the loop too
            char buf[PATH_MAX];
            ssize_t n = readlink(name, buf, sizeof buf);
            if (n <= 0 || n == sizeof buf) { *failure = InspectionWhy(n < 0 ? errno : 0); return nil; }
            NSString *target = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
            if (!target) { *failure = InspectionWhy(0); return nil; }
            if ([target hasPrefix:@"/"]) at = @"/";
            [todo replaceObjectsInRange:NSMakeRange(0, 0) withObjectsFromArray:target.pathComponents];
            continue;
        }
        if (mount && (dev_t)mount->f_fsid.val[0] != st.st_dev) {
            *failure = InspectionWhy(0);   // a different mount is visible at this path
            return nil;
        }
        if (!haveDev || st.st_dev != lastDev) {
            if (!mount) {
                why = VolumeWhy(MountOf(mounts, count, st.st_dev), failure, &allowKey);
                if (why || *failure) return why;
            }
            lastDev = st.st_dev;
            haveDev = YES;
        }
        if (allowKey) KeepVolume(allowKey, nil);
        if (todo.count && !S_ISDIR(st.st_mode)) return nil;
        at = next;
    }
    return nil;
}

static NSString *PathGuardedWhy(NSString *path, NSString **failure) {
    if (!path.length) return nil;
    NSString *full = path.stringByExpandingTildeInPath;
    if (![full hasPrefix:@"/"]) full = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:full];
    struct statfs *mounts = NULL;
#ifdef MM_TESTS
    os_unfair_lock_lock(&gLock);
    MMMountTableReader read = gMountReader ?: getmntinfo_r_np;
    NSString *(^classify)(NSString *) = gClassify;
    os_unfair_lock_unlock(&gLock);
    int count = read(&mounts, MNT_NOWAIT);
#else
    int count = getmntinfo_r_np(&mounts, MNT_NOWAIT);
    NSString *(^classify)(NSString *) = nil;
#endif
    NSString *why = nil;
    if (count > 0 && mounts) why = PathWhy(full, mounts, count, classify, failure);
    else *failure = kMissingMount;
    free(mounts);
    return why;
}

NSString *MMPathGuardedWhy(NSString *path) {
    NSString *failure = nil;
    NSString *why = PathGuardedWhy(path, &failure);
    return why ?: failure;
}

NSString *MMBackgroundReadWhyNotWithHint(NSString *path, BOOL *needsFullDiskAccess) {
    NSString *failure = nil;
    NSString *guard = PathGuardedWhy(path, &failure);
    BOOL needsAccess = guard && MMPermFullDiskQuick() <= 0;
    if (needsFullDiskAccess) *needsFullDiskAccess = needsAccess;
    NSString *why = needsAccess ? guard : failure;
    if (!why) return nil;
    os_unfair_lock_lock(&gLock);
    if (!gSkips) gSkips = [NSMutableDictionary new];
    gSkips[path] = why;
    os_unfair_lock_unlock(&gLock);
    return why;
}

NSString *MMBackgroundReadWhyNot(NSString *path) {
    return MMBackgroundReadWhyNotWithHint(path, NULL);
}

NSDictionary<NSString *, NSString *> *MMGuardedSkips(void) {
    os_unfair_lock_lock(&gLock);
    NSDictionary *d = [gSkips copy] ?: @{};
    os_unfair_lock_unlock(&gLock);
    return d;
}

#ifdef MM_TESTS
void MMVolumesUseClassifier(NSString *_Nullable (^classify)(NSString *)) {
    os_unfair_lock_lock(&gLock);
    gClassify = [classify copy];
    os_unfair_lock_unlock(&gLock);
    MMVolumesForget();
}

void MMVolumesUseMountReader(MMMountTableReader reader) {
    os_unfair_lock_lock(&gLock);
    gMountReader = reader;
    os_unfair_lock_unlock(&gLock);
    MMVolumesForget();
}

void MMVolumesUseCaseSensitivityReader(long (^reader)(const char *)) {
    os_unfair_lock_lock(&gLock);
    gReadCaseSensitivity = reader;
    os_unfair_lock_unlock(&gLock);
    MMVolumesForget();
}

void MMVolumesForget(void) {
    os_unfair_lock_lock(&gLock);
    [gVolumes removeAllObjects]; [gSkips removeAllObjects];
    os_unfair_lock_unlock(&gLock);
}
#endif
