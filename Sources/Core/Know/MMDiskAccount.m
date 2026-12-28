#import "Core/Know/MMDiskAccount.h"
#import "Core/Know/MMSizer.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Senses/MMPermissions.h"
#import "Core/Store/MMStore.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdatomic.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

NSNotificationName const MMDiskAccountDidChangeNotification = @"MMDiskAccountDidChangeNotification";

static NSString *const kDataVolume = @"/System/Volumes/Data";
static const uint64_t kGB = 1024ull * 1024 * 1024;           // as MMBytes counts
static const uint64_t kHeadline = 10 * kGB;                  // MinMacs says it first from here
static const uint64_t kTolerance = 5 * kGB;                  // the sum is named to within this
static const uint64_t kLetGo = 4 * kGB;                      // and a line that shows stays down to this
static const uint64_t kJump = 20 * kGB;                      // so much since the last walk is measured soon, always
static const NSTimeInterval kOld = 36 * 3600;
static const NSTimeInterval kWalkBudget = 60 * 60;           // at background priority, so it may take its time
static const NSUInteger kMaxLocked = 200;
static const int kMaxDepth = 128;                             // one open folder a level, and an app may hold 256 files

#pragma mark - The volume's own numbers

BOOL MMReadDisk(NSString *path, MMDiskReading *out) {
    *out = (MMDiskReading){0};
    struct statfs fs;
    if (!path.length || statfs(path.fileSystemRepresentation, &fs) != 0 || fs.f_blocks < fs.f_bfree) return NO;
    // statfs on APFS gives the container's total and free, so its used holds every volume in it. The volume's own use is
    // an attribute of its root.
    struct attrlist al = { .bitmapcount = ATTR_BIT_MAP_COUNT, .volattr = ATTR_VOL_INFO | ATTR_VOL_SPACEUSED };
    struct { uint32_t size; uint64_t used; } __attribute__((aligned(4), packed)) buf = {0};
    if (getattrlist(fs.f_mntonname, &al, &buf, sizeof buf, 0) != 0 || buf.size < sizeof buf) return NO;
    uint64_t container = (uint64_t)(fs.f_blocks - fs.f_bfree) * fs.f_bsize;
    out->used = buf.used;
    out->others = container > buf.used ? container - buf.used : 0;
    out->free = (uint64_t)fs.f_bavail * fs.f_bsize;
    out->total = (uint64_t)fs.f_blocks * fs.f_bsize;
    return YES;
}

/// The startup disk now, read through +volume. A test home never reads the person's disk: only a check's own build takes numbers, from
/// $MINMACS_TEST_DISK_ACCOUNT as used,others,free,total.
static BOOL ReadNow(MMDiskReading *out) {
#ifdef MM_TESTS
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    if ([env[@"MINMACS_HOME"] length]) {
        NSArray<NSString *> *n = [env[@"MINMACS_TEST_DISK_ACCOUNT"] componentsSeparatedByString:@","];
        if (n.count != 4) return NO;
        *out = (MMDiskReading){ strtoull(n[0].UTF8String, NULL, 10), strtoull(n[1].UTF8String, NULL, 10),
                                strtoull(n[2].UTF8String, NULL, 10), strtoull(n[3].UTF8String, NULL, 10) };
        return YES;
    }
#endif
    NSString *volume = MMDiskAccount.volume;
    return volume && [MMDiskAccount readVolume:volume into:out];
}

#pragma mark - Folders known by name

/// Relative to the volume. Said only as far as macOS's own manual or the folder's plain purpose goes: dirs_cleaner(8)
/// is "remove contents of directories".
static NSDictionary<NSString *, NSString *> *Known(void) {
    static NSDictionary *d; static dispatch_once_t once;
    dispatch_once(&once, ^{
        d = @{@"/private/var/dirs_cleaner": @"It belongs to dirs_cleaner, the macOS tool that removes the contents of folders.",
              @"/.Spotlight-V100": @"Spotlight keeps its search index there.",
              @"/.DocumentRevisions-V100": @"macOS keeps earlier versions of documents there.",
              @"/.fseventsd": @"macOS keeps its record of file changes there."};
    });
    return d;
}
static NSString *const kDirsCleaner = @"/private/var/dirs_cleaner";

NSString *MMDiskKnownFolder(NSString *path) { return Known()[path ?: @""]; }

#pragma mark - The walk

/// A map from a nonzero 64-bit id to a count, open addressing. A disk can hold millions of clones, and a dictionary
/// of objects would cost several times this.
typedef struct { uint64_t *key, *value; size_t size, used; } MMIDMap;

static uint64_t *MapAt(MMIDMap *m, uint64_t key, BOOL *added) {
    if ((m->used + 1) * 10 > m->size * 7) {
        MMIDMap n = { NULL, NULL, m->size ? m->size * 2 : 4096, m->used };
        n.key = calloc(n.size, 8); n.value = calloc(n.size, 8);
        if (!n.key || !n.value) { free(n.key); free(n.value); return NULL; }
        for (size_t i = 0; i < m->size; i++) if (m->key[i]) {
            size_t at = (m->key[i] * 0x9E3779B97F4A7C15ull >> 16) & (n.size - 1);
            while (n.key[at]) at = (at + 1) & (n.size - 1);
            n.key[at] = m->key[i]; n.value[at] = m->value[i];
        }
        free(m->key); free(m->value);
        *m = n;
    }
    size_t at = (key * 0x9E3779B97F4A7C15ull >> 16) & (m->size - 1);
    while (m->key[at] && m->key[at] != key) at = (at + 1) & (m->size - 1);
    *added = !m->key[at];
    if (*added) { m->key[at] = key; m->used++; }
    return &m->value[at];
}

@interface MMDiskPart : NSObject { @public uint64_t bytes; }
@property (copy) NSString *path;
@end
@implementation MMDiskPart
@end

@interface MMDiskWalker : NSObject {
@public
    dev_t dev;
    BOOL fullDisk, incomplete;
    uint64_t deadline, measured;
    long long files;
    char path[PATH_MAX];                         // the folder now, from "/", without the volume's own mount point
    MMIDMap families, inodes;
    NSMutableArray<MMDiskPart *> *parts;
    NSMutableDictionary<NSString *, NSString *> *locked;     // path: why
    NSMutableArray<NSString *> *lockedOrder;
    NSInteger lockedCount;
    NSMutableArray<NSDictionary *> *skipped;                 // {path, why}
    int beyond;                                              // levels below a path too long to keep
    NSSet<NSString *> *expanded;                 // folders whose children are parts of their own
    NSSet<NSString *> *asks;                     // folders of a home that macOS may ask about
    NSString *home;
    char **mounts; int mountCount;
    BOOL (^stop)(void);
}
@end

@implementation MMDiskWalker

- (instancetype)init {
    if ((self = [super init])) { parts = [NSMutableArray new]; locked = [NSMutableDictionary new]; lockedOrder = [NSMutableArray new]; skipped = [NSMutableArray new]; }
    return self;
}

- (void)dealloc {
    free(families.key); free(families.value); free(inodes.key); free(inodes.value);
    for (int i = 0; i < mountCount; i++) free(mounts[i]);
    free(mounts);
}

- (BOOL)over {
    if (!incomplete && ((stop && stop()) || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline)) incomplete = YES;
    return incomplete;
}

- (void)lock:(NSString *)p why:(NSString *)why {
    if (locked[p]) return;
    lockedCount++;
    if (lockedOrder.count >= kMaxLocked) return;
    locked[p] = why;
    [lockedOrder addObject:p];
}

/// A folder that could not be read. One that went away, or whose contents only iCloud holds, holds nothing here.
- (void)failed:(int)error at:(NSString *)p {
    if (error == ENOENT || error == ENOTDIR || error == EDEADLK || error == ELOOP || error == EXDEV) return;
    if (error == EMFILE || error == ENFILE || error == ENOMEM) { incomplete = YES; return; }
    [self lock:p why:error == EPERM && !fullDisk ? @"fullDisk" : @"permission"];
}

/// Folders macOS asks the person about before an app may read them, in any home on this disk.
- (BOOL)asksAbout:(NSString *)p {
    if (fullDisk) return NO;
    if (home && [p hasPrefix:[home stringByAppendingString:@"/"]]) return [asks containsObject:[p substringFromIndex:home.length + 1]];
    if (![p hasPrefix:@"/Users/"]) return NO;
    NSRange slash = [p rangeOfString:@"/" options:0 range:NSMakeRange(7, p.length - 7)];
    return slash.location != NSNotFound && [asks containsObject:[p substringFromIndex:slash.location + 1]];
}

- (BOOL)isMount {
    for (int i = 0; i < mountCount; i++) if (!strcmp(mounts[i], path)) return YES;
    return NO;
}

- (void)count:(const MMSizerEntry *)f in:(MMDiskPart *)part {
    files++;
    uint64_t bytes = f->allocated;
    BOOL added = YES;
    if (f->links > 1) {
        if (!MapAt(&inodes, f->fileID, &added)) { incomplete = YES; return; }
        if (!added) return;
    }
    if (f->sharesWithClones) {
        // What the family shares counts once, at the largest any member met so far shares.
        uint64_t mine = MIN(f->privateBytes, bytes), shared = bytes - mine, *seen = MapAt(&families, f->cloneID, &added);
        if (!seen) { incomplete = YES; return; }
        bytes = mine + (shared > *seen ? shared - *seen : 0);
        *seen = MAX(*seen, shared);
    }
    part->bytes += bytes; measured += bytes;
}

- (MMDiskPart *)partAt:(NSString *)p {
    MMDiskPart *x = [MMDiskPart new];
    x.path = p;
    [parts addObject:x];
    return x;
}

- (void)skip:(NSString *)p why:(NSString *)why {
    if (skipped.count < kMaxLocked) [skipped addObject:@{@"path": p ?: @"?", @"why": why}];
}

/// Opens the folder name in fd, and only when it lies on the walk's own volume. -1 with errno, EXDEV for another volume,
/// which can have been mounted after the entry was read.
- (int)open:(const char *)name in:(int)fd {
    int sub = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (sub < 0 || (fstat(sub, &st) == 0 && st.st_dev == dev)) return sub;
    close(sub);
    errno = EXDEV;
    return -1;
}

/// depth is how many folders deep path is. Only the first ones are compared with the lists of names. A path too long to
/// keep is walked all the same, under the last name that fit, and only a folder more than kMaxDepth deep is left out.
- (void)walk:(int)fd length:(size_t)len depth:(int)depth part:(MMDiskPart *)part split:(BOOL)split {
    if (self.over) return;
    int error = MMSizerEachEntry(fd, ^BOOL(const MMSizerEntry *f) {
        if (f->dev != self->dev) return YES;
        if (f->file) { [self count:f in:part]; return YES; }
        if (!f->folder || f->mounted) return YES;             // another volume is mounted here
        size_t n = strlen(f->name);
        BOOL fits = !self->beyond && len + n + 2 <= sizeof self->path;
        if (fits) {
            self->path[len] = '/';
            memcpy(self->path + len + 1, f->name, n + 1);
        }
        // Other volumes are mounted in /Volumes, so nothing there is opened at all.
        if (!depth && !strcmp(f->name, "Volumes")) [self skip:@"/Volumes" why:@"mounts"];
        else if (depth >= kMaxDepth) [self skip:@(self->path) why:@"deep"];
        else if (!fits || !self.isMount) @autoreleasepool {
            NSString *p = fits && (split || depth < 5) ? @(self->path) : nil;
            if (p && [self asksAbout:p]) [self lock:p why:@"fullDisk"];
            else {
                int sub = [self open:f->name in:fd];
                if (sub < 0) { int e = errno; [self failed:e at:p ?: (@(self->path) ?: @"?")]; }
                else {
                    BOOL more = split && p && [self->expanded containsObject:p];
                    self->beyond += !fits;
                    [self walk:sub length:fits ? len + 1 + n : len depth:depth + 1 part:split ? [self partAt:p] : part split:more];
                    self->beyond -= !fits;
                    close(sub);
                }
            }
        }
        if (fits) self->path[len] = 0;
        return !self->incomplete;
    });
    if (error) [self failed:error at:len ? (@(path) ?: @"?") : @"/"];
}

@end

/// Every mount point inside root, as a path from root, so the walk never touches another volume or an automount.
/// NO when they cannot be read, and then no walk starts.
static BOOL ReadMounts(MMDiskWalker *w, const char *root) {
    struct statfs *m = NULL;
    int n = [MMDiskAccount readMounts:&m];
    if (n <= 0 || !m) { free(m); return NO; }
    w->mounts = calloc((size_t)n, sizeof(char *));
    if (!w->mounts) { free(m); return NO; }
    size_t len = strlen(root);
    BOOL data = !strcmp(root, kDataVolume.UTF8String);
    for (int i = 0; i < n; i++) {
        const char *at = m[i].f_mntonname;
        // The Data volume's folders show at "/" too, and a mount may be named either way.
        if (!strncmp(at, root, len) && at[len] == '/') at += len;
        else if (!data) continue;
        if (at[0] == '/' && at[1]) w->mounts[w->mountCount++] = strdup(at);
    }
    free(m);
    return YES;
}

NSDictionary *MMDiskWalk(NSString *root, NSString *home, BOOL fullDisk, NSTimeInterval budget, BOOL (^stop)(void)) {
    // Never bring a cloud file down to measure it, and leave the disk to whoever works. Both hold for this thread
    // only and go back after.
    int cloud = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    int disk = getiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD);
    if (setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) != 0) return nil;
    setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_THROTTLE);
    NSDictionary *out = nil;
    int fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    struct stat st;
    MMDiskWalker *w = [MMDiskWalker new];
    MMDiskReading before = {0}, after = {0};
    if (fd >= 0 && fstat(fd, &st) == 0 && [MMDiskAccount readVolume:root into:&before] && before.used &&
        ReadMounts(w, root.fileSystemRepresentation)) {
        w->dev = st.st_dev;
        w->fullDisk = fullDisk;
        w->deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(MAX(0, budget) * NSEC_PER_SEC);
        w->stop = stop;
        w->home = home.length ? home : nil;
        w->asks = [NSSet setWithArray:@[@"Desktop", @"Documents", @"Downloads", @"Pictures", @"Movies", @"Music",
            @"Library/Mobile Documents", @"Library/CloudStorage", @"Library/Containers", @"Library/Group Containers",
            @"Library/Daemon Containers", @"Library/Calendars", @"Library/Reminders", @"Library/Application Support/AddressBook",
            @"Library/Application Support/FileProvider", @"Library/Mail", @"Library/Messages", @"Library/Safari"]];
        NSMutableSet *split = [NSMutableSet setWithArray:@[@"/Users", @"/private", @"/private/var"]];
        if (home.length) [split addObjectsFromArray:@[home, [home stringByAppendingString:@"/Library"]]];
        w->expanded = split;
        // The folders known by name first, so a locked one is named even when the walk does not reach it.
        for (NSString *p in [Known().allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            int k = [w open:[p substringFromIndex:1].fileSystemRepresentation in:fd];
            if (k >= 0) close(k); else { int e = errno; [w failed:e at:p]; }
        }
        [w walk:fd length:0 depth:0 part:[w partAt:@"/"] split:YES];
        // Without the volume's own number at the end there is nothing to hold the sum against, so there is no result.
        BOOL held = [MMDiskAccount readVolume:root into:&after] && after.used;
        NSMutableArray *parts = [NSMutableArray new], *locked = [NSMutableArray new];
        [w->parts sortUsingComparator:^NSComparisonResult(MMDiskPart *a, MMDiskPart *b) {
            return a->bytes == b->bytes ? [a.path compare:b.path] : a->bytes > b->bytes ? NSOrderedAscending : NSOrderedDescending;
        }];
        for (MMDiskPart *p in w->parts) if (p->bytes) [parts addObject:@{@"path": p.path ?: @"?", @"bytes": @(p->bytes)}];
        for (NSString *p in w->lockedOrder) [locked addObject:@{@"path": p, @"why": w->locked[p]}];
        if (held) out = @{@"at": @(NSDate.date.timeIntervalSince1970), @"complete": w->incomplete ? @NO : @YES, @"usedBefore": @(before.used),
                @"usedAfter": @(after.used), @"measured": @(w->measured), @"files": @(w->files), @"fullDisk": @(fullDisk),
                @"parts": parts, @"locked": locked, @"lockedCount": @(w->lockedCount), @"skipped": w->skipped};
    }
    if (fd >= 0) close(fd);
    if (cloud >= 0) setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, cloud);
    if (disk >= 0) setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, disk);
    return out;
}

#pragma mark - The account

static uint64_t Num(NSDictionary *d, NSString *k) { return [d[k] isKindOfClass:NSNumber.class] ? [d[k] unsignedLongLongValue] : 0; }
static uint64_t Whole(uint64_t bytes) { return (bytes + kGB / 2) / kGB; }
static NSString *GB(uint64_t whole) { return whole ? [NSString stringWithFormat:@"%llu GB", whole] : @"under 1 GB"; }
static uint64_t Apart(uint64_t a, uint64_t b) { return a > b ? a - b : b - a; }

static NSString *Ago(NSTimeInterval s) {
    long h = lround(s / 3600);
    if (h < 1) return @"less than an hour ago";
    if (h < 48) return h == 1 ? @"1 hour ago" : [NSString stringWithFormat:@"%ld hours ago", h];
    return [NSString stringWithFormat:@"%ld days ago", h / 24];
}

static BOOL Listed(id list) {
    if (!list) return YES;
    if (![list isKindOfClass:NSArray.class]) return NO;
    for (id x in list) if (![x isKindOfClass:NSDictionary.class] || ![x[@"path"] isKindOfClass:NSString.class]) return NO;
    return YES;
}

/// The saved walk when it can be used, else nil, which measures anew. The file may hold any JSON, and a walk dated ahead
/// of the clock, as after the clock was set back, would otherwise stay fresh until the clock caught up.
static NSDictionary *Usable(id walk, NSDate *now) {
    if (![walk isKindOfClass:NSDictionary.class] || ![walk[@"at"] isKindOfClass:NSNumber.class]) return nil;
    if ([walk[@"at"] doubleValue] > now.timeIntervalSince1970 + 300 || !Num(walk, @"usedBefore") || !Num(walk, @"usedAfter")) return nil;
    return Listed(walk[@"parts"]) && Listed(walk[@"locked"]) && Listed(walk[@"skipped"]) ? walk : nil;
}

@implementation MMDiskAccount {
    NSDictionary *_walk;
    NSTimeInterval _age;
    uint64_t _counted;           // what the walk's parts add up to, more than _measured when blocks counted twice
}

+ (instancetype)accountOf:(NSDictionary *)walk reading:(MMDiskReading)r now:(NSDate *)now {
    return [self accountOf:walk reading:r now:now after:nil];
}

+ (instancetype)accountOf:(NSDictionary *)walk reading:(MMDiskReading)r now:(NSDate *)now after:(MMDiskAccount *)shown {
    MMDiskAccount *a = [self new];
    a->_reading = r;
    a->_walk = Usable(walk, now);
    uint64_t before = Num(a->_walk, @"usedBefore"), after = Num(a->_walk, @"usedAfter"), found = Num(a->_walk, @"measured");
    a->_age = MAX(0, now.timeIntervalSince1970 - [a->_walk[@"at"] doubleValue]);
    if (!a->_walk) a->_state = MMDiskUnmeasured;
    else if (a->_age > kOld) a->_state = MMDiskOld;
    else if (![a->_walk[@"complete"] isEqual:@YES]) a->_state = MMDiskPartial;
    // Space freed since the walk could have been measured or not, so past the tolerance the split is not known.
    else if (Apart(before, after) > kTolerance || (after > r.used && after - r.used > ([shown stood:MMDiskMoved on:a->_walk] ? kLetGo : kTolerance)))
        a->_state = MMDiskMoved;
    else a->_state = MMDiskWhole;

    if (a->_state == MMDiskWhole) {
        a->_cannotSee = MIN(after > found ? after - found : 0, r.used);
        a->_notYet = MIN(r.used > after ? r.used - after : 0, r.used - a->_cannotSee);
        a->_measured = r.used - a->_cannotSee - a->_notYet;
    } else {
        a->_measured = a->_state == MMDiskPartial ? MIN(found, r.used) : 0;
        a->_notYet = r.used - a->_measured;
    }
    a->_counted = MAX(found, a->_measured);
    a->_nearlyFull = r.total && r.free < r.total / 10;
    if (a->_cannotSee >= kHeadline) {
        a->_headline = [NSString stringWithFormat:@"About %@", GB(Whole(a->_cannotSee))];
        a->_headlineSentence = [NSString stringWithFormat:@"MinMacs cannot see about %@ on this disk.", GB(Whole(a->_cannotSee))];
    }
    if (a->_headline || a->_nearlyFull) a->_leftWords = [GB(r.free / kGB) stringByAppendingString:@" left"];
    a->_words = [a makeWords];
    [a sayForObservatoryAfter:shown];
    return a;
}

/// "About 459 GB used: 319 GB measured, 140 GB not visible." The shown numbers add up too: measured takes the rounding.
- (NSString *)sum {
    uint64_t used = Whole(_reading.used), later = Whole(_notYet), unseen = Whole(_cannotSee);
    uint64_t rest = used > later + unseen ? used - later - unseen : 0;
    NSMutableArray *p = [NSMutableArray arrayWithObject:[GB(rest) stringByAppendingString:@" measured"]];
    if (later) [p addObject:[GB(later) stringByAppendingString:@" not measured yet"]];
    if (_state == MMDiskWhole) [p addObject:[GB(unseen) stringByAppendingString:@" not visible"]];
    return [NSString stringWithFormat:@"About %@ used: %@.", GB(used), [p componentsJoinedByString:@", "]];
}

- (NSArray<NSDictionary *> *)locked { return [_walk[@"locked"] isKindOfClass:NSArray.class] ? _walk[@"locked"] : @[]; }
- (NSArray<NSDictionary *> *)parts { return [_walk[@"parts"] isKindOfClass:NSArray.class] ? _walk[@"parts"] : @[]; }

- (BOOL)cleanerLocked {
    for (NSDictionary *x in self.locked) if ([x[@"path"] isEqual:kDirsCleaner]) return YES;
    return NO;
}

/// Where what MinMacs cannot see probably is, and what the person can do about it. Never a command.
- (NSArray<NSString *> *)why {
    NSMutableArray *out = [NSMutableArray new];
    BOOL full = [_walk[@"fullDisk"] isEqual:@YES];
    if (!full) [out addObject:@"Give MinMacs Full Disk Access in System Settings."];
    uint64_t n = Num(_walk, @"lockedCount");
    if (self.cleanerLocked) [out addObject:[NSString stringWithFormat:@"Locked: %@. Ask whoever runs this Mac.", kDirsCleaner]];
    else if (full && n) [out addObject:[NSString stringWithFormat:@"%llu %@ locked. Ask whoever runs this Mac.", n, n == 1 ? @"folder is" : @"folders are"]];
    else if (full) [out addObject:@"No folder is locked. Local snapshots or deleted files still open may hold it. A restart closes such files."];
    return out;
}

- (NSString *)makeWords {
    if (!_reading.used) return nil;
    NSMutableArray *out = [NSMutableArray new];
    if (_state == MMDiskWhole) {
        if (!_nearlyFull && _cannotSee + _notYet < kTolerance) return nil;
        [out addObject:self.sum];
        if (_cannotSee >= kTolerance) [out addObjectsFromArray:self.why];
    } else {
        // Without a finished, fresh walk there is no size to give, only that. It matters while the disk is nearly full.
        if (!_nearlyFull) return nil;
        NSString *used = GB(Whole(_reading.used));
        if (_state == MMDiskPartial)
            [out addObject:Whole(_measured) < Whole(_reading.used)
                ? [NSString stringWithFormat:@"About %@ used: %@ measured so far, the rest not measured yet.", used, GB(Whole(_measured))]
                : [NSString stringWithFormat:@"About %@ used. The last measuring did not finish.", used]];
        else if (_state == MMDiskOld)
            [out addObject:[NSString stringWithFormat:@"About %@ used. MinMacs last measured the disk %@, too long ago to say what it holds now.", used, Ago(_age)]];
        else if (_state == MMDiskMoved)
            [out addObject:[NSString stringWithFormat:@"About %@ used. The disk changed too much for the last measurement to add up.", used]];
        else [out addObject:[NSString stringWithFormat:@"About %@ used. MinMacs has not measured the disk yet, and starts on its own.", used]];
        if (self.cleanerLocked) [out addObject:[NSString stringWithFormat:@"Locked: %@. Ask whoever runs this Mac.", kDirsCleaner]];
        if (_walk) [out addObject:@"MinMacs measures again on its own."];
    }
    for (NSDictionary *p in self.parts) if ([p[@"path"] isEqual:kDirsCleaner] && Num(p, @"bytes") >= kHeadline && _state == MMDiskWhole)
        [out insertObject:[NSString stringWithFormat:@"%@ holds about %@.", kDirsCleaner, GB(Whole(Num(p, @"bytes")))] atIndex:1];
    return [out componentsJoinedByString:@" "];
}

/// What was written since the walk, also where the split is not known.
- (uint64_t)came { return Num(_walk, @"usedAfter") < _reading.used ? _reading.used - Num(_walk, @"usedAfter") : 0; }

/// The walk no longer says how the disk stands, so the next comes sooner.
- (BOOL)unsettled { return _state == MMDiskMoved || _state == MMDiskPartial || (_state == MMDiskWhole && _notYet >= kTolerance); }

/// Much came at once, or the disk became nearly full since the walk. Then the person needs the answer now, however
/// often the disk was measured before.
- (BOOL)urgent { return _walk && (self.came >= kJump || (_nearlyFull && ![_walk[@"nearlyFull"] isEqual:@YES])); }

- (NSTimeInterval)nextWalkAfter {
    if (self.urgent) return 1800;
    if (!self.unsettled) return _nearlyFull ? 6 * 3600 : 24 * 3600;
    uint64_t row = MIN(Num(_walk, @"row"), 2) + (_state == MMDiskPartial);
    return row == 0 ? 1800 : row == 1 ? 2 * 3600 : 6 * 3600;
}

- (uint64_t)nextRow { return self.urgent ? 1 : self.unsettled ? MIN(Num(_walk, @"row"), 1) + 1 : 0; }

/// YES when this was that state, and said so, about this very walk. NO for nil, as before the first one shows.
- (BOOL)stood:(MMDiskAccountState)state on:(NSDictionary *)walk {
    return _state == state && _observatoryLine && [_walk[@"at"] isEqual:walk[@"at"]];
}

/// Observatory speaks Norwegian and stays calm: nothing while the disk is accounted for to within 5 GiB.
- (void)sayForObservatoryAfter:(MMDiskAccount *)shown {
    if (!_reading.used) return;
    NSString *when = nil;
    if (_walk) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"nb_NO"];
        f.dateFormat = @"d. MMMM 'kl.' HH:mm";
        when = [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:[_walk[@"at"] doubleValue]]];
    }
    NSString *again = @"MinMacs måler igjen av seg selv.";
    switch (_state) {
        case MMDiskWhole: {
            if (_cannotSee + _notYet < ([shown stood:MMDiskWhole on:_walk] ? kLetGo : kTolerance)) return;
            // The larger of the two leads. What came since the last walk may be anything, so it is never called hidden.
            BOOL came = _notYet > _cannotSee;
            uint64_t lead = came ? _notYet : _cannotSee, other = came ? _cannotSee : _notYet;
            // The other is named when the first alone is no reason to say anything, or when it is one itself.
            BOOL both = other >= kGB && (lead < kTolerance || other >= kTolerance);
            if (came) {
                NSString *next = self.nextWalkAfter - _age <= 1800 ? @"MinMacs måler snart igjen." : again;
                _observatoryLine = [NSString stringWithFormat:@"Ca. %llu GiB er kommet til siden forrige måling", Whole(_notYet)];
                _observatoryWhy = [NSString stringWithFormat:@"Disken ble målt %@. %@%@", when, next, !both ? @"" :
                                   [NSString stringWithFormat:@" Ca. %llu GiB til kunne den ikke se.", Whole(_cannotSee)]];
                return;
            }
            _observatoryLine = [NSString stringWithFormat:@"Ca. %llu GiB på denne disken kan ikke MinMacs se", Whole(_cannotSee)];
            uint64_t n = Num(_walk, @"lockedCount");
            NSMutableArray *why = [NSMutableArray new];
            // A walk records access at measurement time, not the current setting. A locked
            // folder has no measured size and cannot explain the whole gap by itself.
            if (![_walk[@"fullDisk"] isEqual:@YES]) [why addObject:@"MinMacs målte disken uten full disktilgang."];
            else if (n) [why addObject:[NSString stringWithFormat:@"%llu %@ låst. Størrelsen er ukjent.", n, n == 1 ? @"mappe er" : @"mapper er"]];
            else [why addObject:@"Ingen mappe er låst. Øyeblikksbilder eller slettede filer som fortsatt er åpne, kan ta plassen. En omstart lukker slike filer."];
            if (both) [why addObject:[NSString stringWithFormat:@"Ca. %llu GiB er kommet til siden forrige måling.", Whole(_notYet)]];
            _observatoryWhy = [why componentsJoinedByString:@" "];
            return;
        }
        case MMDiskPartial:
            _observatoryLine = @"Bare en del av disken er målt";
            _observatoryWhy = Whole(_measured) < Whole(_reading.used)
                ? [NSString stringWithFormat:@"Ca. %llu av %llu GiB ble målt %@. %@", Whole(_measured), Whole(_reading.used), when, again]
                : [NSString stringWithFormat:@"Målingen %@ ble ikke ferdig. %@", when, again];
            break;
        case MMDiskMoved:
            _observatoryLine = @"Målingen av disken stemmer ikke lenger";
            _observatoryWhy = [NSString stringWithFormat:@"Den er fra %@, og mye har endret seg. %@", when, again];
            break;
        case MMDiskOld:
            _observatoryLine = @"Målingen av disken er gammel";
            _observatoryWhy = [NSString stringWithFormat:@"Den er fra %@. %@", when, again];
            break;
        case MMDiskUnmeasured:
            _observatoryLine = @"Disken er ikke målt ennå";
            _observatoryWhy = @"MinMacs måler den i bakgrunnen av seg selv.";
            return;
    }
}

- (NSString *)stateWord {
    return @[@"unmeasured", @"partial", @"moved", @"old", @"whole"][(NSUInteger)_state];
}

- (NSArray<NSString *> *)lines {
    NSMutableArray *out = [NSMutableArray new];
    if (_headlineSentence) [out addObject:_headlineSentence];
    if (_words) [out addObject:_words]; else [out addObject:self.sum];
    if (_walk) [out addObject:[NSString stringWithFormat:@"Measured %@%@.", Ago(_age), _state == MMDiskWhole ? @"" : @", not enough to say what MinMacs cannot see"]];
    void (^row)(NSString *, uint64_t) = ^(NSString *name, uint64_t bytes) {
        [out addObject:[NSString stringWithFormat:@"  %8.1f GB  %@", bytes / (double)kGB, name]];
    };
    if (_state == MMDiskWhole || _state == MMDiskPartial) {
        [out addObject:@"Measured"];
        uint64_t rest = _counted;                            // the parts as they were measured
        NSUInteger n = 0;
        for (NSDictionary *p in self.parts) {
            uint64_t b = Num(p, @"bytes");
            // Every part of 1 GB or more has its own line, so what stays in the last line is small folders only.
            if (b < kGB || b > rest || n++ >= 60) break;
            row(p[@"path"], b);
            rest -= b;
            NSString *what = MMDiskKnownFolder(p[@"path"]);
            if (what) [out addObject:[@"              " stringByAppendingString:what]];
        }
        row(@"smaller folders", rest);
        if (_counted > _measured)
            [out addObject:[NSString stringWithFormat:@"  %8.1f GB  blocks that clones share and that counted twice, or space freed since", -((_counted - _measured) / (double)kGB)]];
    }
    if (_notYet) { [out addObject:@"Not measured yet"]; row(_state == MMDiskWhole ? @"written since then" : @"the rest of the disk", _notYet); }
    if (_state == MMDiskWhole) {
        [out addObject:@"Not visible to MinMacs"];
        row(@"locked folders, local snapshots, deleted files still open, and the file system's own bookkeeping", _cannotSee);
    }
    uint64_t locked = Num(_walk, @"lockedCount");
    if (locked) [out addObject:[NSString stringWithFormat:@"Folders MinMacs may not read: %llu", locked]];
    NSUInteger shown = 0;
    for (NSDictionary *x in self.locked) {
        if (shown++ >= 20) { [out addObject:[NSString stringWithFormat:@"  and %llu more", locked - 20]]; break; }
        NSString *what = MMDiskKnownFolder(x[@"path"]);
        [out addObject:[NSString stringWithFormat:@"  %@%@%@", x[@"path"], [x[@"why"] isEqual:@"fullDisk"] ? @", needs Full Disk Access" : @", locked",
                        what ? [@". " stringByAppendingString:what] : @""]];
    }
    for (NSDictionary *x in [_walk[@"skipped"] isKindOfClass:NSArray.class] ? _walk[@"skipped"] : @[])
        [out addObject:[NSString stringWithFormat:@"  %@, not measured: %@", x[@"path"], [x[@"why"] isEqual:@"mounts"] ? @"other disks are mounted there" : @"it lies too deep"]];
    if (_reading.others) [out addObject:[NSString stringWithFormat:@"Beside this volume, macOS itself, swap and other volumes use %.1f GB of the same disk.", _reading.others / (double)kGB]];
    return out;
}

- (NSDictionary *)json {
    NSMutableDictionary *j = [@{@"state": self.stateWord, @"usedBytes": @(_reading.used), @"measuredBytes": @(_measured), @"notMeasuredYetBytes": @(_notYet),
        @"cannotSeeBytes": _state == MMDiskWhole ? @(_cannotSee) : NSNull.null, @"otherVolumesBytes": @(_reading.others), @"freeBytes": @(_reading.free),
        @"totalBytes": @(_reading.total), @"nearlyFull": @(_nearlyFull), @"headline": _headlineSentence ?: NSNull.null, @"words": _words ?: NSNull.null,
        @"parts": self.parts, @"locked": self.locked, @"lockedCount": @(Num(_walk, @"lockedCount")),
        @"skipped": [_walk[@"skipped"] isKindOfClass:NSArray.class] ? _walk[@"skipped"] : @[]} mutableCopy];
    if (_walk) { j[@"measuredAt"] = _walk[@"at"]; j[@"fullDiskAccess"] = _walk[@"fullDisk"] ?: @NO; }
    return j;
}

/// What a reader sees of it, so a rebuild follows only a change someone could notice.
- (NSString *)said {
    return [@[self.stateWord, _headline ?: @"", _words ?: @"", _leftWords ?: @"", _observatoryLine ?: @"", _observatoryWhy ?: @"", _walk[@"at"] ?: @0]
            componentsJoinedByString:@"|"];
}

#pragma mark The newest one

static MMDiskAccount *gCurrent;
static NSDictionary *gWalk;
static dispatch_source_t gTimer;
static uint64_t gTried;                                       // when the last walk of this run ended, on the queue only
static atomic_bool gStop, gAsked;

static MMStateFile *File(void) { return [MMStateFile fileNamed:@"disk-account" expert:@"core"]; }

+ (MMDiskAccount *)current {
    @synchronized (MMDiskAccount.class) { if (gTimer) return gCurrent; }
    MMDiskReading r;
    if (!ReadNow(&r)) return nil;
    return [self accountOf:[File() read] reading:r now:NSDate.date];
}

+ (MMDiskAccount *)published { @synchronized (MMDiskAccount.class) { return gCurrent; } }
+ (NSTimeInterval)every { return 300; }
+ (BOOL)readVolume:(NSString *)path into:(MMDiskReading *)out { return MMReadDisk(path, out); }
+ (int)readMounts:(struct statfs **)out { return getmntinfo_r_np(out, MNT_NOWAIT); }
+ (NSString *)volume {
    return [NSProcessInfo.processInfo.environment[@"MINMACS_HOME"] length] ? nil : kDataVolume;
}

static void Publish(MMDiskReading r) {
    BOOL changed;
    @synchronized (MMDiskAccount.class) {
        if (!gTimer) return;
        MMDiskAccount *next = [MMDiskAccount accountOf:gWalk reading:r now:NSDate.date after:gCurrent];
        changed = ![gCurrent.said isEqualToString:next.said];
        // Free space can change without changing the words. Keep the latest reading
        // for the open panel without waking other readers for every change in bytes.
        gCurrent = next;
    }
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:MMDiskAccountDidChangeNotification object:nil];
}

/// row: how many walks in a row, this one counted, came early because the one before no longer held.
static BOOL Due(MMDiskReading r, BOOL full, uint64_t *row) {
    *row = 0;
    if (atomic_exchange(&gAsked, false)) return YES;
    // A walk that gave no result is not tried again at once either.
    if (gTried && clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - gTried < 1800 * NSEC_PER_SEC) return NO;
    MMDiskAccount *a = [MMDiskAccount accountOf:gWalk reading:r now:NSDate.date];
    if (a.state == MMDiskUnmeasured) return YES;                      // none, or none that can be used, so gWalk is one below
    if (full && ![gWalk[@"fullDisk"] isEqual:@YES]) return YES;      // Full Disk Access came on since
    *row = a.nextRow;
    return a->_age >= a.nextWalkAfter;
}

static void Tick(void) {
    MMDiskReading r;
    if (!ReadNow(&r)) return;
    if (!gWalk) gWalk = [File() read];
    Publish(r);
    NSString *volume = MMDiskAccount.volume, *home = NSHomeDirectory();
    if (!volume) return;                                             // a test home with no disk of its own
    if ([home hasPrefix:[volume stringByAppendingString:@"/"]]) home = [home substringFromIndex:volume.length];
    BOOL full = MMPermFullDiskQuick() > 0;
    uint64_t row;
    if (!Due(r, full, &row)) return;
    NSDictionary *walk = MMDiskWalk(volume, home, full, kWalkBudget, ^BOOL { return atomic_load(&gStop); });
    gTried = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (!walk || atomic_load(&gStop)) return;
    NSMutableDictionary *kept = [walk mutableCopy];
    kept[@"row"] = @(row);
    kept[@"nearlyFull"] = r.total && r.free < r.total / 10 ? @YES : @NO;
    gWalk = walk = kept;
    [File() update:^id(id disk) { return walk; }];
    if (ReadNow(&r)) Publish(r);
}

void MMDiskAccountStart(void) {
    @synchronized (MMDiskAccount.class) {
        if (gTimer) return;
        atomic_store(&gStop, false);
        dispatch_queue_t q = MMQueue(@"core", @"disk.account", QOS_CLASS_BACKGROUND);
        // No MMJob: a quit in the middle of a long walk is ordinary, and its breadcrumb would call that a crash.
        NSTimeInterval every = MMDiskAccount.every;
        gTimer = MMTimer(q, every, every / 5, ^{ Tick(); });
        // The saved walk shows at once. The first walk waits for the timer, clear of the launch.
        dispatch_async(q, ^{
            MMDiskReading r;
            gWalk = [File() read];
            if (ReadNow(&r)) Publish(r);
        });
    }
}

void MMDiskAccountStop(void) {
    atomic_store(&gStop, true);
    @synchronized (MMDiskAccount.class) {
        if (gTimer) dispatch_source_cancel(gTimer);
        gTimer = nil; gCurrent = nil;
    }
}

void MMDiskAccountMeasureNow(void) {
    @synchronized (MMDiskAccount.class) { if (!gTimer) return; }
    atomic_store(&gAsked, true);
    dispatch_async(MMQueue(@"core", @"disk.account", QOS_CLASS_BACKGROUND), ^{ if (atomic_load(&gAsked)) Tick(); });
}

@end
