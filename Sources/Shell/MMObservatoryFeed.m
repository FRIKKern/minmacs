#import "MMObservatoryFeed.h"
#include "Core/V2/MMPulse.h"
#include "Core/V2/MMState.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static uint64_t MMContinuousSeconds(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC) / NSEC_PER_SEC;
}

// Match MMStateOpen, without creating anything or taking the writer's lock.
static int MMOpenObservatory(NSString *root) {
    if (![root hasPrefix:@"/"] || [root containsString:@"\0"]) return -1;
    int parent = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (parent < 0) return -1;
    struct stat st;
    int dir = -1;
    if (!fstat(parent, &st) && st.st_uid == getuid() && !(st.st_mode & 0022))
        dir = openat(parent, "v2", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(parent);
    if (dir >= 0 && (fstat(dir, &st) || st.st_uid != getuid() || (st.st_mode & 07777) != 0700)) {
        close(dir);
        return -1;
    }
    return dir;
}

static NSData *MMReadPrivate(int dir, const char *name, off_t limit) {
    int fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY);
    if (fd < 0) return nil;
    struct stat st;
    NSMutableData *data = nil;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_uid == getuid() &&
        (st.st_mode & 07777) == 0600 && st.st_size > 0 && st.st_size <= limit) {
        data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
        NSUInteger used = 0;
        while (used < data.length) {
            ssize_t n = read(fd, (char *)data.mutableBytes + used, data.length - used);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            used += (NSUInteger)n;
        }
        if (used != data.length || fstat(fd, &st) || st.st_size != (off_t)used || st.st_nlink != 1) data = nil;
    }
    close(fd);
    return data;
}

static NSString *MMReadHost(int dir) {
    NSData *data = MMReadPrivate(dir, "core.lock", 32);
    if (data.length != 32) return nil;
    NSString *host = [[NSString alloc] initWithData:data encoding:NSASCIIStringEncoding];
    return host && strspn(host.UTF8String, "0123456789abcdef") == 32 ? host : nil;
}

// The preference belongs to the HUD. Never touch either daemon publication.
static BOOL MMWriteQuiet(int dir, BOOL quiet) {
    struct stat st;
    if (!fstatat(dir, MMStayQuietFile, &st, AT_SYMLINK_NOFOLLOW)) {
        if (!MMReadPrivate(dir, MMStayQuietFile, 1)) return NO;
    } else if (errno != ENOENT) return NO;
    NSString *temp = [@".quiet-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(dir, temp.UTF8String, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    BOOL written = write(fd, quiet ? "1" : "0", 1) == 1;
    if (!close(fd) && written && !renameat(dir, temp.UTF8String, dir, MMStayQuietFile)) return YES;
    unlinkat(dir, temp.UTF8String, 0);
    return NO;
}

@interface MMObservatoryReading : NSObject
@property (nonatomic, copy) NSString *host;
@property (nonatomic, strong) NSDictionary *pulse;
@property (nonatomic, strong) MMHUDState *state;
@property (nonatomic) uint64_t age, observed;
@property (nonatomic) BOOL quiet;
@end
@implementation MMObservatoryReading
@end

@implementation MMObservatoryFeed {
    NSString *_root;
    dispatch_queue_t _queue;
    dispatch_source_t _watch;
    // Reader queue only.
    MMPulse _cursor;
    MMHUDStateCursor *_hud;
    NSString *_expected;
    // Main thread only.
    MMObservatoryReading *_reading;
    NSArray<NSString *> *_kept;
    BOOL _busy, _again, _saving;
}

- (instancetype)initWithRoot:(NSString *)root {
    if ((self = [super init])) {
        _root = [root copy];
        _queue = dispatch_queue_create("no.guerrilla.minmacs.shell.observatory", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc {
    if (_watch) dispatch_source_cancel(_watch);
}

- (NSString *)host { return _reading.host; }
- (BOOL)quiet { return _reading.quiet; }

- (uint64_t)age {
    if (!_reading.pulse) return UINT64_MAX;
    uint64_t now = time(NULL), mono = MMContinuousSeconds(), ts = [_reading.pulse[@"ts"] unsignedLongLongValue];
    if (now < ts || mono < _reading.observed) return UINT64_MAX;
    uint64_t delta = mono - _reading.observed;
    return MAX(now - ts, delta > UINT64_MAX - _reading.age ? UINT64_MAX : _reading.age + delta);
}

- (BOOL)canToggle { return !_saving && self.age <= 15; }

- (MMObservatoryHUDCard *)card {
    uint64_t age = self.age;
    return [[MMObservatoryHUDCard alloc] initWithPulse:age == UINT64_MAX ? nil : _reading.pulse
                                                state:_reading.state age:age kept:_kept ?: @[]];
}

- (void)watchDirectory:(int)fd {
    if (_watch) { close(fd); return; }
    unsigned long lost = DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE;
    _watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, DISPATCH_VNODE_WRITE | lost,
                                    dispatch_get_main_queue());
    if (!_watch) { close(fd); return; }
    __weak MMObservatoryFeed *weak = self;
    dispatch_source_set_event_handler(_watch, ^{
        MMObservatoryFeed *feed = weak;
        if (!feed) return;
        if (dispatch_source_get_data(feed->_watch) & lost) {
            dispatch_source_cancel(feed->_watch);
            feed->_watch = nil;
        }
        [feed refresh];
    });
    dispatch_source_set_cancel_handler(_watch, ^{ close(fd); });
    dispatch_resume(_watch);
}

// Read the pulse first. An atomic rename between files can lose the optional
// rows for one frame, but cannot attach an older list to a newer measurement.
- (MMObservatoryReading *)read:(int)dir {
    NSString *host = MMReadHost(dir);
    if (!host || (_expected && ![_expected isEqual:host])) return nil;
    if (!_expected) {
        _expected = host;
        _hud = [[MMHUDStateCursor alloc] initWithHost:host];
    }
    uint64_t now = time(NULL);
    if (MMPulseReadFile(dir, host.UTF8String, now, &_cursor) == MMInvalidPulse) return nil;
    NSData *wire = [NSData dataWithBytes:_cursor.bytes length:_cursor.size];
    NSDictionary *pulse = [NSJSONSerialization JSONObjectWithData:wire options:0 error:NULL];
    if (!pulse) return nil;
    MMObservatoryReading *reading = [MMObservatoryReading new];
    reading.host = host;
    reading.pulse = pulse;
    reading.age = _cursor.ageSec;
    reading.observed = _cursor.observedMonoSec;
    NSData *data = MMReadPrivate(dir, MMHUDFile, MMHUDStateMaxBytes);
    MMHUDState *state = data ? [[MMHUDState alloc] initWithData:data error:NULL] : nil;
    if (state && state.epoch == _cursor.epoch && state.seq == _cursor.seq && state.ts == _cursor.ts &&
        [state.run isEqual:pulse[@"run"]] && state.phase == MMHUDPhaseFromToken(pulse[@"phase"]) &&
        [((id)state.cpuPct ?: NSNull.null) isEqual:pulse[@"cpuPct"]] &&
        [((id)state.freeMiB ?: NSNull.null) isEqual:pulse[@"disk"][@"freeMiB"]] &&
        [_hud acceptState:state now:now monotonicSec:reading.observed error:NULL]) reading.state = state;
    NSData *pref = MMReadPrivate(dir, MMStayQuietFile, 1);
    reading.quiet = pref ? *(const char *)pref.bytes != '0' : reading.state.quiet;
    return reading;
}

- (void)refresh {
    if (_busy) { _again = YES; return; }
    _busy = YES;
    BOOL watch = !_watch;
    dispatch_async(_queue, ^{
        int dir = MMOpenObservatory(self->_root);
        MMObservatoryReading *reading = dir >= 0 ? [self read:dir] : nil;
        if (!watch && dir >= 0) close(dir);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (watch && dir >= 0) [self watchDirectory:dir];
            [self receive:reading];
        });
    });
}

- (void)receive:(MMObservatoryReading *)reading {
    BOOL same = _reading.state && reading.state && _reading.state.epoch == reading.state.epoch &&
                _reading.state.seq == reading.state.seq;
    _reading = reading;
    if (!same) _kept = nil;
    if (self.onChange) self.onChange();
    BOOL inspect = NO;
    for (MMHUDRow *row in reading.state.rows)
        if ([row.kind isEqual:@"protected"] && row.count) inspect = YES;
    if (_open && inspect && !_kept && self.age <= 15) {
        dispatch_async(_queue, ^{
            NSArray *rows = MMObservatoryKept(self->_root, reading.state);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.open && self.age <= 15) {
                    self->_kept = rows;
                    if (self.onChange) self.onChange();
                }
                [self finish];
            });
        });
    } else [self finish];
}

- (void)finish {
    _busy = NO;
    if (_again) { _again = NO; [self refresh]; }
}

- (void)requestQuiet:(BOOL)quiet {
    if (!self.canToggle) return;
    _saving = YES;
    if (self.onChange) self.onChange();
    dispatch_async(_queue, ^{
        int dir = MMOpenObservatory(self->_root);
        MMObservatoryReading *current = dir >= 0 ? [self read:dir] : nil;
        BOOL saved = current && current.age <= 15 && MMWriteQuiet(dir, quiet);
        if (dir >= 0) close(dir);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_saving = NO;
            if (!saved) NSBeep();
            [self refresh];
        });
    });
}
@end
