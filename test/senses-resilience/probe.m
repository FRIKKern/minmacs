#import "Core/Runtime/MMRuntime.h"
#import "Core/Senses/MMFolders.h"
#import "Core/Senses/MMNet.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Senses/MMVolumes.h"
#import "Core/Store/MMStore.h"
#import "../test-time.h"
#include <errno.h>
#include <sys/socket.h>
#include <net/if.h>
#include <net/if_mib.h>
#include <net/route.h>
#include <netinet/in.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>
#include "mount-fixture.h"

static void Check(const char *name, BOOL ok) {
    printf("%s|%s\n", ok ? "yes" : "no", name);
    fflush(stdout);
}

static void Net(void) {
    Check("net: unnamed Ethernet is classified as Ethernet", MMNetKindFrom(@"en9", @"Ethernet", nil) == MMNetKindEthernet);
    Check("net: Ethernet still recognizes a phone by name", MMNetKindFrom(@"en9", @"Ethernet", @"iPhone USB") == MMNetKindPhone);
    struct ifmibdata d = {.ifmd_name = "en9", .ifmd_data.ifi_ibytes = 1ull << 33};
    NSDictionary *counter = MMNetCounterFromInterfaceData(&d, sizeof d);
    Check("net: a complete MIB record keeps its 64-bit counter", [counter[@"in"] unsignedLongLongValue] == (1ull << 33));
    Check("net: a short MIB record is ignored", MMNetCounterFromInterfaceData(&d, sizeof d - 1) == nil);
    memset(d.ifmd_name, 'x', sizeof d.ifmd_name);
    Check("net: a MIB name must end within its field", MMNetCounterFromInterfaceData(&d, sizeof d) == nil);
    MMNet *first = MMNetNext(nil, @[@{@"name": @"en9", @"in": @100, @"out": @100, @"bits": @32}], @{}, 10);
    MMNet *second = MMNetNext(first, @[@{@"name": @"en9", @"in": @200, @"out": @200}],
                              @{@"interface": @"utun1", @"kind": NSNull.null}, 11);
    Check("net: malformed route kind falls back to the interface", second.online && second.kind == MMNetKindTunnel);
    Check("net: a changed counter width starts a new baseline", second.interfaces.firstObject.reset && second.inPerSecond == 0);
    Check("net: an invalid clock interval gives an unknown rate",
          MMNetNext(first, @[], @{}, INFINITY).inPerSecond == -1);
}

static void Routes(void) {
    struct rt_msghdr header = {.rtm_version = RTM_VERSION, .rtm_flags = RTF_UP | RTF_GATEWAY, .rtm_addrs = RTA_DST};
    struct sockaddr_in addr = {.sin_len = sizeof addr, .sin_family = AF_INET};
    header.rtm_msglen = sizeof header + sizeof addr;
    uint8_t record[sizeof header + sizeof(struct sockaddr_in6)];
    memcpy(record, &header, sizeof header);
    memcpy(record + sizeof header, &addr, sizeof addr);
    Check("senses: accepts a complete IPv4 default route", MMRouteTableHasDefault(record, header.rtm_msglen));
    Check("senses: rejects a truncated route message", !MMRouteTableHasDefault(record, header.rtm_msglen - 1));
    record[sizeof header] = 2;
    Check("senses: rejects a short destination in a complete route message", !MMRouteTableHasDefault(record, header.rtm_msglen));
    uint8_t batch[sizeof record * 2];
    size_t ipv4Length = header.rtm_msglen;
    memcpy(batch, record, ipv4Length);
    struct sockaddr_in6 addr6 = {.sin6_len = sizeof addr6, .sin6_family = AF_INET6};
    header.rtm_msglen = sizeof record;
    memcpy(batch + ipv4Length, &header, sizeof header);
    memcpy(batch + ipv4Length + sizeof header, &addr6, sizeof addr6);
    Check("senses: reads a valid IPv6 route after a malformed IPv4 entry", MMRouteTableHasDefault(batch, ipv4Length + sizeof record));
    header.rtm_flags |= RTF_IFSCOPE;
    memcpy(batch + ipv4Length, &header, sizeof header);
    Check("senses: ignores interface-scoped default routes", !MMRouteTableHasDefault(batch, ipv4Length + sizeof record));
}

static NSString *mountPath;
static uint32_t mountFlags;
static dev_t mountDevice = INT32_MAX;
static BOOL mountUnavailable;
static BOOL malformedMount;

static int Mounts(struct statfs **out, int flags) {
    if (mountUnavailable) return 0;
    int n = getmntinfo_r_np(out, flags);
    if (n <= 0 || !mountPath) return n;
    struct statfs *table = realloc(*out, (size_t)(n + 1) * sizeof *table);
    if (!table) return 0;
    *out = table;
    struct statfs *entry = &table[n];
    memset(entry, 0, sizeof *entry);
    entry->f_flags = mountFlags;
    entry->f_fsid.val[0] = mountDevice;
    strlcpy(entry->f_mntonname, mountPath.UTF8String, sizeof entry->f_mntonname);
    strlcpy(entry->f_mntfromname, "fixture", sizeof entry->f_mntfromname);
    strlcpy(entry->f_fstypename, "apfs", sizeof entry->f_fstypename);
    if (malformedMount) memset(entry->f_mntfromname, 'x', sizeof entry->f_mntfromname);
    return n + 1;
}

static void HomeGuards(NSString *root) {
    NSString *home = [root stringByAppendingPathComponent:@"home"];
    NSString *dataHome = [@"/System/Volumes/Data" stringByAppendingString:home];
    NSString *documents = [home stringByAppendingPathComponent:@"Documents/child"];
    NSString *lowercase = [home stringByAppendingPathComponent:@"documents/child"];
    NSString *dataDocuments = [dataHome stringByAppendingPathComponent:@"Documents/child"];
    NSString *dataLowercase = [dataHome stringByAppendingPathComponent:@"documents/child"];
    BOOL made = [NSFileManager.defaultManager createDirectoryAtPath:lowercase
                                     withIntermediateDirectories:YES attributes:nil error:nil];
    __block long caseSensitive = 1;
    __block BOOL sawHome = NO, sawDataHome = NO, sawOtherPath = NO, reachedChild = NO;
    MMVolumesUseCaseSensitivityReader(^long(const char *parent) {
        if (strcmp(parent, home.fileSystemRepresentation) == 0) sawHome = YES;
        else if (strcmp(parent, dataHome.fileSystemRepresentation) == 0) sawDataHome = YES;
        else sawOtherPath = YES;
        return caseSensitive;
    });
    MMVolumesUseClassifier(^NSString *(NSString *prefix) {
        if ([prefix isEqualToString:lowercase]) reachedChild = YES;
        return nil;
    });
    Check("volumes: a case-sensitive home lets lowercase documents be walked",
          made && MMPathGuardedWhy(lowercase) == nil && reachedChild);
    Check("volumes: a case-sensitive home still guards exact-case Documents",
          [MMPathGuardedWhy(documents) isEqualToString:@"in Documents"]);
    Check("volumes: the Data alias follows case-sensitive home guards",
          MMPathGuardedWhy(dataLowercase) == nil && [MMPathGuardedWhy(dataDocuments) isEqualToString:@"in Documents"]);
    caseSensitive = 0;
    reachedChild = NO;
    Check("volumes: a case-insensitive home guards lowercase documents before descending",
          [MMPathGuardedWhy(lowercase) isEqualToString:@"in Documents"] && !reachedChild);
    Check("volumes: the case-insensitive Data alias guards lowercase documents",
          [MMPathGuardedWhy(dataLowercase) isEqualToString:@"in Documents"]);
    caseSensitive = -1;
    Check("volumes: unknown home case sensitivity keeps lowercase documents guarded",
          [MMPathGuardedWhy(lowercase) isEqualToString:@"in Documents"]);
    Check("volumes: Documents spelling checks query only the enclosing home", sawHome && sawDataHome && !sawOtherPath);
    MMVolumesUseClassifier(nil);
    MMVolumesUseCaseSensitivityReader(nil);
}

static void Volumes(NSString *root) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *path = [root stringByAppendingPathComponent:@"path"];
    NSString *leaf = [path stringByAppendingPathComponent:@"child"];
    NSString *network = [root stringByAppendingPathComponent:@"Network"];
    MMVolumesUseMountReader(Mounts);
    BOOL made = [fm createDirectoryAtPath:leaf withIntermediateDirectories:YES attributes:nil error:nil];
    Check("volumes: internal path is readable before replacement", made && !MMPathGuardedWhy(leaf));
    mountPath = path;
    Check("volumes: a new network mount invalidates a previous allow", [MMPathGuardedWhy(leaf) hasPrefix:@"on a network volume"]);
    mountPath = nil;
    Check("volumes: the underlying path is usable after unmount", MMPathGuardedWhy(leaf) == nil);
    NSString *oldPath = [root stringByAppendingPathComponent:@"old-path"];
    BOOL moved = [fm moveItemAtPath:path toPath:oldPath error:nil];
    int linked = symlink("Network", path.fileSystemRepresentation);
    mountPath = network;
    Check("volumes: replacing a checked directory with a link is detected",
          moved && linked == 0 && [MMPathGuardedWhy(leaf) hasPrefix:@"on a network volume"]);
    NSString *mountAlias = [@"/System/Volumes/Data" stringByAppendingString:[network stringByAppendingPathComponent:@"child"]];
    Check("volumes: the Data alias also guards a network mount", [MMPathGuardedWhy(mountAlias) hasPrefix:@"on a network volume"]);

    NSString *localLeaf = [root stringByAppendingPathComponent:@"work/child"];
    made = [fm createDirectoryAtPath:localLeaf withIntermediateDirectories:YES attributes:nil error:nil];
    mountPath = [root stringByAppendingPathComponent:@"Work"];
    __block long caseSensitive = 1;
    __block BOOL sawParent = NO, sawOtherPath = NO, sawLocalLeaf = NO;
    MMVolumesUseCaseSensitivityReader(^long(const char *parent) {
        if (strcmp(parent, root.fileSystemRepresentation) == 0) sawParent = YES;
        else sawOtherPath = YES;
        return caseSensitive;
    });
    MMVolumesUseClassifier(^NSString *(NSString *prefix) {
        if ([prefix isEqualToString:localLeaf]) sawLocalLeaf = YES;
        return nil;
    });
    BOOL needsAccess = YES;
    NSString *why = MMBackgroundReadWhyNotWithHint(localLeaf, &needsAccess);
    Check("volumes: a case-sensitive parent lets the differently cased local directory be walked",
          made && !why && !needsAccess && sawLocalLeaf);
    Check("volumes: the exact network mount spelling is guarded on a case-sensitive parent",
          [MMPathGuardedWhy(mountPath) hasPrefix:@"on a network volume"]);
    caseSensitive = 0;
    sawLocalLeaf = NO;
    Check("volumes: a case-insensitive parent guards the alternate spelling before descending",
          [MMPathGuardedWhy(localLeaf) hasPrefix:@"on a network volume"] && !sawLocalLeaf);
    caseSensitive = -1;
    Check("volumes: unknown case sensitivity keeps the alternate spelling guarded",
          [MMPathGuardedWhy(localLeaf) hasPrefix:@"on a network volume"]);
    Check("volumes: the case sensitivity check only queries the enclosing directory", sawParent && !sawOtherPath);

    mountPath = [root stringByAppendingPathComponent:@"Øvré"];
    NSString *decomposed = [root stringByAppendingPathComponent:@"Øvre\u0301/child"];
    NSString *folded = [root stringByAppendingPathComponent:@"øvre\u0301/child"];
    caseSensitive = 1;
    sawParent = sawOtherPath = NO;
    Check("volumes: canonically equivalent Unicode names guard even on a case-sensitive parent",
          [MMPathGuardedWhy(decomposed) hasPrefix:@"on a network volume"] && !sawParent && !sawOtherPath);
    Check("volumes: a Unicode case variant can be distinct on a case-sensitive parent",
          MMPathGuardedWhy(folded) == nil && sawParent && !sawOtherPath);
    caseSensitive = 0;
    Check("volumes: a Unicode case variant is guarded on a case-insensitive parent",
          [MMPathGuardedWhy(folded) hasPrefix:@"on a network volume"] && !sawOtherPath);
    MMVolumesUseClassifier(nil);
    MMVolumesUseCaseSensitivityReader(nil);

    mountPath = network;
    mountFlags = MNT_LOCAL | MNT_REMOVABLE;
    Check("volumes: the kernel's removable flag guards the mount", [MMPathGuardedWhy(leaf) hasPrefix:@"on a removable volume"]);
    mountFlags = MNT_LOCAL;
    malformedMount = YES;
    why = MMBackgroundReadWhyNotWithHint(leaf, &needsAccess);
    Check("volumes: malformed mount metadata skips without asking for Full Disk Access", why.length && !needsAccess);
    malformedMount = NO;
    // The Data alias reports a local mount at this fixture directory, but lstat still sees the underlying device.
    NSString *oldLeaf = [oldPath stringByAppendingPathComponent:@"child"];
    mountPath = [@"/System/Volumes/Data" stringByAppendingString:oldPath];
    struct stat st;
    BOOL observed = lstat(oldPath.fileSystemRepresentation, &st) == 0;
    __block BOOL reachedChild = NO;
    MMVolumesUseClassifier(^NSString *(NSString *prefix) {
        if ([prefix isEqualToString:oldLeaf]) reachedChild = YES;
        return nil;
    });
    why = MMBackgroundReadWhyNotWithHint(oldLeaf, &needsAccess);
    Check("volumes: a mismatched mount device stops the walk before its descendants",
          observed && st.st_dev != mountDevice && why.length && !needsAccess && !reachedChild);
    if (observed) mountDevice = st.st_dev;
    Check("volumes: a matching mount device allows the walk to continue",
          observed && MMPathGuardedWhy(oldLeaf) == nil && reachedChild);
    mountPath = oldPath;
    mountDevice = INT32_MAX;
    reachedChild = NO;
    __block NSUInteger attributeReads = 0;
    __block BOOL readVerifiedPath = NO;
    MMVolumesUseAttributeReader(^NSDictionary *(NSString *path) {
        attributeReads++;
        readVerifiedPath = [path isEqualToString:oldPath];
        return @{NSURLVolumeIsLocalKey: @YES, NSURLVolumeIsInternalKey: @YES,
                 NSURLVolumeIsRemovableKey: @NO, NSURLVolumeIsEjectableKey: @NO};
    });
    why = MMBackgroundReadWhyNotWithHint(oldLeaf, &needsAccess);
    Check("volumes: a replaced local mount is refused before any attribute lookup",
          observed && st.st_dev != mountDevice && why.length && !needsAccess && attributeReads == 0 && !reachedChild);
    if (observed) mountDevice = st.st_dev;
    Check("volumes: an uncached local mount reads attributes at the verified path",
          observed && MMPathGuardedWhy(oldLeaf) == nil && attributeReads == 1 && readVerifiedPath && reachedChild);
    MMVolumesUseAttributeReader(nil);
    MMVolumesUseClassifier(nil);
    mountPath = nil;
    Check("volumes: a dangling link has no readable target", MMPathGuardedWhy(leaf) == nil);
    NSString *locked = [root stringByAppendingPathComponent:@"locked"];
    NSString *lockedChild = [locked stringByAppendingPathComponent:@"child"];
    made = [fm createDirectoryAtPath:lockedChild withIntermediateDirectories:YES attributes:nil error:nil];
    int blocked = chmod(locked.fileSystemRepresentation, 0000);
    why = MMBackgroundReadWhyNotWithHint(lockedChild, &needsAccess);
    BOOL refused = ([why isEqualToString:@(strerror(EACCES))] || [why isEqualToString:@(strerror(EPERM))]) && !needsAccess;
    int restored = chmod(locked.fileSystemRepresentation, 0700);
    Check("volumes: a permission denial skips without asking for Full Disk Access",
          made && blocked == 0 && restored == 0 && (getuid() == 0 || refused));
    HomeGuards(root);
    mountUnavailable = YES;
    why = MMBackgroundReadWhyNotWithHint(root, &needsAccess);
    Check("volumes: an unavailable mount table skips without asking for Full Disk Access", why.length && !needsAccess);
    MMVolumesUseMountReader(NULL);
}

static int cacheReads;
static struct statfs cacheMounts[kMMFixtureMountCount + 1];
static NSString *cacheNetworkPath;

static int CacheMounts(struct statfs **out, int flags) {
    cacheReads++;
    int count = kMMFixtureMountCount;
    if (cacheNetworkPath) {
        struct statfs *entry = &cacheMounts[count++];
        strlcpy(entry->f_mntonname, cacheNetworkPath.fileSystemRepresentation, sizeof entry->f_mntonname);
    }
    size_t size = (size_t)count * sizeof **out;
    *out = malloc(size);
    if (!*out) return 0;
    memcpy(*out, cacheMounts, size);
    return count;
}

static void MountCache(NSString *root) {
    struct stat startup = {0}, data = {0};
    BOOL observed = lstat("/", &startup) == 0 && lstat(root.fileSystemRepresentation, &data) == 0;
    MMFillFixtureMounts(cacheMounts, startup.st_dev, data.st_dev);
    NSString *before = [root stringByAppendingPathComponent:@"cache-mount/child"];
    NSString *after = [root stringByAppendingPathComponent:@"cache-renamed/child"];
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL made = [fm createDirectoryAtPath:before withIntermediateDirectories:YES attributes:nil error:nil] &&
                [fm createDirectoryAtPath:after withIntermediateDirectories:YES attributes:nil error:nil];
    __block int changes = 0;
    MMVolumesUseMountReader(CacheMounts);
    MMVolumesUseMountChangeReader(^int{
        int result = changes;
        if (changes > 0) changes = 0;
        return result;
    });
    Check("volumes: consecutive checks reuse a table with external volumes and the SFR mount",
          observed && made && !MMBackgroundReadWhyNot(before) && !MMBackgroundReadWhyNot(after) && cacheReads == 1);
    cacheNetworkPath = before.stringByDeletingLastPathComponent;
    changes = VQ_MOUNT;
    Check("volumes: a mount event invalidates the table before the next walk",
          [MMPathGuardedWhy(before) hasPrefix:@"on a network volume"] && cacheReads == 2);
    cacheNetworkPath = after.stringByDeletingLastPathComponent;
    changes = VQ_UPDATE;
    Check("volumes: a mount-point rename event guards the new path and clears the old one",
          [MMPathGuardedWhy(after) hasPrefix:@"on a network volume"] && !MMPathGuardedWhy(before) && cacheReads == 3);
    cacheNetworkPath = nil;
    changes = VQ_UNMOUNT;
    Check("volumes: an unmount event allows the underlying local path again",
          !MMPathGuardedWhy(after) && cacheReads == 4);
    [NSThread sleepForTimeInterval:3.1];
    Check("volumes: a quiet mount table still expires",
          !MMPathGuardedWhy(after) && cacheReads == 5);

    changes = -1;
    BOOL readable = !MMPathGuardedWhy(after);
    cacheNetworkPath = after.stringByDeletingLastPathComponent;
    Check("volumes: an unavailable notification source reads the table on every check",
          readable && [MMPathGuardedWhy(after) hasPrefix:@"on a network volume"] && cacheReads == 7);
    MMVolumesUseMountChangeReader(nil);
    MMVolumesUseMountReader(NULL);
}

static NSString *Cursor(NSString *name) {
    return [MMSupportDir() stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"eventid"]];
}

static NSString *ReadCursor(NSString *name) {
    return [NSString stringWithContentsOfFile:Cursor(name) encoding:NSUTF8StringEncoding error:nil];
}

static FSEventStreamEventId CursorId(NSString *name) {
    return strtoull(ReadCursor(name).UTF8String ?: "", NULL, 10);
}

static void Folders(NSString *root) {
    root = [root stringByAppendingPathComponent:@"watched"];
    [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = @"senses-resilience-cursor";
    BOOL wrote = [@"1garbage\n" writeToFile:Cursor(name) atomically:YES encoding:NSUTF8StringEncoding error:nil];
    dispatch_semaphore_t event = dispatch_semaphore_create(0);
    MMFolderWatch *live = [MMFolderWatch watch:@[root] name:name skip:@[] changed:^(NSSet<NSString *> *dirs, BOOL rescan) {
        if ([dirs containsObject:root]) dispatch_semaphore_signal(event);
    }];
    NSString *cursor = ReadCursor(name);
    Check("folders: malformed saved cursor starts and reseeds the watch", wrote && live && cursor.longLongValue > 1);
    BOOL touched = [@"fixture" writeToFile:[root stringByAppendingPathComponent:@"file"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Check("folders: the reseeded watch still delivers live changes",
          live && touched && dispatch_semaphore_wait(event, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MMTestTime(5) * NSEC_PER_SEC))) == 0);
    [live stop];
    [live stop];
    FSEventStreamEventId saved = CursorId(name);
    Check("folders: stopping preserves the processed cursor", saved >= (FSEventStreamEventId)cursor.longLongValue);
    dispatch_semaphore_t rescanOnReplay = dispatch_semaphore_create(0);
    live = [MMFolderWatch watch:@[root] name:name skip:@[] changed:^(NSSet<NSString *> *dirs, BOOL rescan) {
        if (rescan) dispatch_semaphore_signal(rescanOnReplay);
    }];
    BOOL replayedWithoutRescan = live &&
        dispatch_semaphore_wait(rescanOnReplay, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) != 0;
    FSEventStreamEventId replayCursor = CursorId(name);
    [live stop];
    Check("folders: a valid saved cursor restarts without rescanning a root",
          saved > 0 && saved <= FSEventsGetCurrentEventId() && replayedWithoutRescan);
    Check("folders: restarting does not backdate the saved cursor",
          live && saved > 0 && replayCursor >= saved && CursorId(name) >= saved);

    name = @"senses-resilience-future";
    FSEventStreamEventId future = kFSEventStreamEventIdSinceNow - 1;
    wrote = [[NSString stringWithFormat:@"%llu\n", future] writeToFile:Cursor(name) atomically:YES
                                                             encoding:NSUTF8StringEncoding error:nil];
    NSString *other = [root stringByAppendingPathComponent:@"other"];
    BOOL made = [NSFileManager.defaultManager createDirectoryAtPath:other
                                    withIntermediateDirectories:YES attributes:nil error:nil];
    NSSet *roots = [NSSet setWithArray:@[root, other]];
    dispatch_semaphore_t rescannedRoots = dispatch_semaphore_create(0);
    dispatch_semaphore_t liveChange = dispatch_semaphore_create(0);
    __block FSEventStreamEventId cursorAtRescan = 0;
    live = [MMFolderWatch watch:@[root, other] name:name skip:@[] changed:^(NSSet<NSString *> *dirs, BOOL rescan) {
        if (rescan && [dirs isEqualToSet:roots]) {
            cursorAtRescan = CursorId(name);
            dispatch_semaphore_signal(rescannedRoots);
        }
        if (!rescan && [dirs containsObject:root]) dispatch_semaphore_signal(liveChange);
    }];
    BOOL rescannedAll = live &&
        dispatch_semaphore_wait(rescannedRoots, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0;
    dispatch_sync(MMQueue(@"core", name, QOS_CLASS_UTILITY), ^{}); // wait for the cursor write after the callback
    FSEventStreamEventId reseeded = CursorId(name);
    Check("folders: a future cursor rescans every root before saving the new cursor",
          wrote && made && rescannedAll && cursorAtRescan == future && reseeded > 0 && reseeded <= FSEventsGetCurrentEventId());
    touched = [@"fixture" writeToFile:[root stringByAppendingPathComponent:@"after-reset"] atomically:YES
                             encoding:NSUTF8StringEncoding error:nil];
    BOOL delivered = live && touched &&
        dispatch_semaphore_wait(liveChange, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0;
    [live stop];
    saved = CursorId(name);
    Check("folders: live changes advance the cursor after a future reset", delivered && saved > reseeded && saved < future);

    __block NSSet<NSString *> *changed;
    __block BOOL rescanned;
    name = @"senses-resilience-events";
    MMFolderWatch *w = [MMFolderWatch replayingWatchNamed:name changed:^(NSSet<NSString *> *dirs, BOOL rescan) {
        changed = dirs;
        rescanned = rescan;
    }];
    [w setValue:@[root] forKey:@"roots"];
    char bad[] = {(char)0xff, 0};
    char *missingPaths[] = {bad, NULL};
    FSEventStreamEventFlags ordinary[] = {0, 0};
    FSEventStreamEventId before[] = {900, 901};
    [w handle:2 paths:missingPaths flags:ordinary ids:before];
    Check("folders: an unusable event path rescans the watched roots", rescanned && [changed isEqualToSet:[NSSet setWithObject:root]]);
    Check("folders: ordinary events advance the replay cursor", [ReadCursor(name) isEqualToString:@"901\n"]);
    changed = nil;
    rescanned = NO;
    FSEventStreamEventFlags wrapped[] = {kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagHistoryDone};
    FSEventStreamEventId after[] = {3};
    [w handle:1 paths:NULL flags:wrapped ids:after];
    Check("folders: a wrapped cursor requests a rescan", rescanned && [changed containsObject:root]);
    Check("folders: the cursor saves the new ID after wrap", [ReadCursor(name) isEqualToString:@"3\n"]);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        char path[PATH_MAX];
        if (!realpath(argv[1], path)) return 2;
        NSString *root = [NSString stringWithUTF8String:path];
        Net();
        Routes();
        Volumes(root);
        MountCache(root);
        Folders(root);
    }
    return 0;
}
