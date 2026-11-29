// Where a background pass may read, MMVolumes.h. The mount table and lstat() from the top down: nothing inside a
// guarded place is ever opened to find out that it is one.
#import "Core/Senses/MMVolumes.h"
#import "Core/Senses/MMPermissions.h"
#include <os/lock.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

static const NSTimeInterval kKeep = 60;      // how long an answer for a path holds
static const int kMaxLinks = 32;             // symlinks followed on one path, as the kernel's MAXSYMLINKS

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, id> *gPrefixes;     // a resolved prefix to its why, or NSNull when it is fine
static NSMutableDictionary<NSString *, id> *gVolumes;      // "fsid mount point" to why, or NSNull; kept for the run
static NSMutableDictionary<NSString *, NSString *> *gSkips;
static NSDate *gPrefixesAt;
static NSString *_Nullable (^gClassify)(NSString *);

/// The folders macOS asks about inside the home folder: Desktop, Documents, Downloads and iCloud Drive's, and the
/// File Provider folders of other cloud drives.
static NSString *HomeGuardWhy(NSString *p) {
    static NSDictionary<NSString *, NSString *> *guarded; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *h = NSHomeDirectory().stringByStandardizingPath;
        guarded = @{[h stringByAppendingPathComponent:@"Desktop"]: @"in Desktop",
                    [h stringByAppendingPathComponent:@"Documents"]: @"in Documents",
                    [h stringByAppendingPathComponent:@"Downloads"]: @"in Downloads",
                    [h stringByAppendingPathComponent:@"Library/Mobile Documents"]: @"in iCloud Drive",
                    [h stringByAppendingPathComponent:@"Library/CloudStorage"]: @"in a cloud drive's folder"};
    });
    return guarded[p];
}

/// The mount that holds dev, from the kernel's table: no file is opened. NO when none matches.
static BOOL MountOf(dev_t dev, struct statfs *out) {
    struct statfs *m = NULL;
    int n = getmntinfo_r_np(&m, MNT_NOWAIT);
    BOOL found = NO;
    for (int i = 0; i < n && !found; i++)
        if ((dev_t)m[i].f_fsid.val[0] == dev) { *out = m[i]; found = YES; }
    free(m);
    return found;
}

/// The boot volume and its system volumes, where the home folder lives: never guarded as a volume.
static BOOL HomeTurf(const char *mountPoint) {
    return !strcmp(mountPoint, "/") || !strncmp(mountPoint, "/System/Volumes/", 16);
}

/// Why the volume dev counts as guarded, or nil. NSURL's keys, not MNT_REMOVABLE alone, which an external SSD lacks.
static NSString *VolumeWhy(dev_t dev) {
    struct statfs m;
    if (!MountOf(dev, &m)) return @"on a volume MinMacs could not find in the mount table";
    if (HomeTurf(m.f_mntonname)) return nil;
    NSString *at = @(m.f_mntonname);
    NSString *key = [NSString stringWithFormat:@"%d:%d %@", m.f_fsid.val[0], m.f_fsid.val[1], at];
    os_unfair_lock_lock(&gLock);
    id kept = gVolumes[key];
    os_unfair_lock_unlock(&gLock);
    if (kept) return kept == NSNull.null ? nil : kept;
    NSString *why = nil;
    if (!(m.f_flags & MNT_LOCAL)) why = [@"on a network volume, " stringByAppendingString:at];
    else if (m.f_flags & MNT_REMOVABLE) why = [@"on a removable volume, " stringByAppendingString:at];
    else {
        NSDictionary *v = [[NSURL fileURLWithPath:at isDirectory:YES] resourceValuesForKeys:@[NSURLVolumeIsRemovableKey,
            NSURLVolumeIsEjectableKey, NSURLVolumeIsInternalKey, NSURLVolumeIsLocalKey] error:nil];
        if ([v[NSURLVolumeIsLocalKey] isEqual:@NO]) why = [@"on a network volume, " stringByAppendingString:at];
        else if ([v[NSURLVolumeIsRemovableKey] boolValue] || [v[NSURLVolumeIsEjectableKey] boolValue])
            why = [@"on a removable volume, " stringByAppendingString:at];
        else if ([v[NSURLVolumeIsInternalKey] isEqual:@NO]) why = [@"on an external volume, " stringByAppendingString:at];
    }
    os_unfair_lock_lock(&gLock);
    if (!gVolumes) gVolumes = [NSMutableDictionary new];
    gVolumes[key] = why ?: NSNull.null;
    os_unfair_lock_unlock(&gLock);
    return why;
}

static id KeptPrefix(NSString *p) {
    os_unfair_lock_lock(&gLock);
    if (gPrefixesAt && -gPrefixesAt.timeIntervalSinceNow >= kKeep) [gPrefixes removeAllObjects];
    id v = gPrefixes[p];
    os_unfair_lock_unlock(&gLock);
    return v;
}

static void KeepPrefix(NSString *p, NSString *why) {
    os_unfair_lock_lock(&gLock);
    if (!gPrefixes) gPrefixes = [NSMutableDictionary new];
    if (!gPrefixes.count) gPrefixesAt = NSDate.date;
    gPrefixes[p] = why ?: NSNull.null;
    os_unfair_lock_unlock(&gLock);
}

NSString *MMPathGuardedWhy(NSString *path) {
    if (!path.length) return nil;
    NSString *full = path.isAbsolutePath ? path : [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:path];
    id known = KeptPrefix(full);   // a path walked before, as the graph's per-build lookups are: one lookup
    if (known) return known == NSNull.null ? nil : known;
    NSMutableArray<NSString *> *todo = [full.pathComponents mutableCopy];
    NSString *at = @"/";
    int links = 0;
    NSString *(^classify)(NSString *);
    os_unfair_lock_lock(&gLock);
    classify = gClassify;
    os_unfair_lock_unlock(&gLock);
    while (todo.count) {
        NSString *c = todo.firstObject;
        [todo removeObjectAtIndex:0];
        if (!c.length || [c isEqualToString:@"/"] || [c isEqualToString:@"."]) continue;
        if ([c isEqualToString:@".."]) { at = at.stringByDeletingLastPathComponent; continue; }
        NSString *next = [at stringByAppendingPathComponent:c];
        id kept = KeptPrefix(next);
        if (kept == NSNull.null) { at = next; continue; }
        if (kept) return kept;
        NSString *why = classify ? classify(next) : nil;
        if (!why) why = HomeGuardWhy(next);
        if (why) { KeepPrefix(next, why); return why; }
        struct stat st;
        if (lstat(next.fileSystemRepresentation, &st) != 0) return nil;   // missing: there is nothing to open
        if (S_ISLNK(st.st_mode)) {
            char buf[PATH_MAX];
            ssize_t n = readlink(next.fileSystemRepresentation, buf, sizeof buf - 1);
            if (n <= 0 || ++links > kMaxLinks) return nil;   // the open fails at once in the kernel too
            buf[n] = 0;
            NSString *target = [NSFileManager.defaultManager stringWithFileSystemRepresentation:buf length:(NSUInteger)n];
            if (target.isAbsolutePath) at = @"/";
            [todo replaceObjectsInRange:NSMakeRange(0, 0) withObjectsFromArray:target.pathComponents];
            continue;
        }
        why = VolumeWhy(st.st_dev);
        KeepPrefix(next, why);
        if (why) return why;
        at = next;
    }
    return nil;
}

NSString *MMBackgroundReadWhyNot(NSString *path) {
    NSString *why = MMPathGuardedWhy(path);
    if (!why || MMPermFullDiskQuick() > 0) return nil;
    os_unfair_lock_lock(&gLock);
    if (!gSkips) gSkips = [NSMutableDictionary new];
    gSkips[path] = why;
    os_unfair_lock_unlock(&gLock);
    return why;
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

void MMVolumesForget(void) {
    os_unfair_lock_lock(&gLock);
    [gPrefixes removeAllObjects]; [gVolumes removeAllObjects]; [gSkips removeAllObjects];
    os_unfair_lock_unlock(&gLock);
}
#endif
