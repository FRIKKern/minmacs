#import "MMObservatoryFeed.h"
#import "MMFixRunner.h"
#import "Core/Senses/MMPermissions.h"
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
    NSString *_expected, *_returnRevision;
    NSArray<NSDictionary *> *_cachedReturns;
    // Main thread only.
    MMObservatoryReading *_reading;
    NSArray<NSString *> *_kept;
    NSArray<NSDictionary *> *_choices, *_returns;
    NSArray<NSString *> *_permanent;
    NSString *_notice, *_serviceNotice;
    BOOL _hasRead, _busy, _again, _saving, _working;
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

- (BOOL)fresh { return self.age <= 15; }
- (BOOL)canReview { return _open && !_working && !_serviceNotice && _reading.state && self.age <= 15; }
- (BOOL)canFix { return self.canReview && _permanent.count >= 2; }
- (NSArray *)choices { return self.canReview && _choices ? _choices : @[]; }
- (NSArray *)returns { return self.canReview && _returns ? _returns : @[]; }
- (NSString *)notice { return _serviceNotice ?: _notice ?: @""; }

- (BOOL)canToggle { return !_saving && self.age <= 15; }

- (MMObservatoryHUDCard *)card {
    if (!_hasRead) return [[MMObservatoryHUDCard alloc] initWaitingForPulse];
    uint64_t age = self.age;
    return [[MMObservatoryHUDCard alloc] initWithPulse:age == UINT64_MAX ? nil : _reading.pulse
                                                state:_reading.state age:age kept:_kept ?: @[] canFix:self.canFix];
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
    BOOL watch = !_watch, checkDisk = _open;
    dispatch_async(_queue, ^{
        int dir = MMOpenObservatory(self->_root);
        MMObservatoryReading *reading = dir >= 0 ? [self read:dir] : nil;
        if (!watch && dir >= 0) close(dir);
        BOOL denied = checkDisk && MMPermFullDiskQuick() == 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (watch && dir >= 0) [self watchDirectory:dir];
            if (checkDisk) self->_needsFullDiskAccess = denied;
            [self receive:reading];
        });
    });
}

- (void)refreshAccess {
    if (!_open) return;
    dispatch_async(_queue, ^{
        BOOL denied = MMPermFullDiskFresh() == 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_needsFullDiskAccess = denied;
            if (self->_open && self.onChange) self.onChange();
        });
    });
}

- (NSArray *)treesForState:(MMHUDState *)state {
    return MMObservatoryTrees(_root, state);
}

- (NSDictionary *)exchange:(NSString *)verb state:(MMHUDState *)state args:(NSDictionary *)args sent:(BOOL *)sent {
    return MMObservatoryCall(_root, state, verb, args, sent);
}

// Reader queue only. One page checks the actor and its revision on each
// refresh. Never page through closed jobs, or mix two versions of the index.
- (NSArray *)openReturns:(MMHUDState *)state problem:(NSString **)problem {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *revision = nil;
    NSUInteger offset = 0;
    uint64_t deadline = MMContinuousSeconds() + 15;
    for (;;) {
        NSDictionary *page = [self exchange:@"inspect" state:state
            args:@{@"domain": @"returns", @"limit": @100, @"cursor": @(offset)} sent:NULL];
        if (page[@"reason"]) {
            *problem = [page[@"reason"] isEqual:@"daemon_unverified"]
                ? @"Kun lesing · Registrer motoren og start den på nytt"
                : @"Kun lesing · Gjenoppretting er sperret";
            return nil;
        }
        NSArray *rows = page[@"rows"];
        NSString *version = page[@"revision"];
        if (![rows isKindOfClass:NSArray.class] || rows.count > 100 ||
            ![version isKindOfClass:NSString.class] || !version.length) return nil;
        if (!revision && [_returnRevision isEqual:version]) return _cachedReturns;
        if (revision && ![revision isEqual:version]) return nil;
        revision = version;
        for (NSDictionary *row in rows) {
            if (!MMFixCanUndo(row) || [seen containsObject:row[@"rid"]]) continue;
            [seen addObject:row[@"rid"]];
            [all addObject:row];
        }
        if (page[@"nextCursor"] == NSNull.null) break;
        offset += rows.count;
        if (!rows.count || ![page[@"nextCursor"] isEqual:@(offset)] ||
            MMContinuousSeconds() > deadline) return nil;
    }
    _returnRevision = revision;
    _cachedReturns = [all copy];
    return _cachedReturns;
}

- (void)receive:(MMObservatoryReading *)reading {
    BOOL same = _reading.state && reading.state && _reading.state.epoch == reading.state.epoch &&
                _reading.state.seq == reading.state.seq;
    BOOL newPulse = reading.pulse && ![reading.pulse isEqual:_reading.pulse];
    _hasRead = YES;
    _reading = reading;
    if (newPulse && self.fresh) {
        __weak MMObservatoryFeed *weak = self;
        uint64_t delay = 16 - MIN(self.age, (uint64_t)15);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            MMObservatoryFeed *feed = weak;
            if (feed && !feed.fresh && feed.onChange) feed.onChange();
        });
    }
    if (!same) {
        _kept = nil;
        _choices = nil;
        _returns = nil;
        _permanent = nil;
    }
    if (self.onChange) self.onChange();
    if (_open && reading.state && !_kept && self.age <= 15) {
        dispatch_async(_queue, ^{
            NSArray *rows = [self treesForState:reading.state];
            NSArray *kept = MMObservatoryKeptRows(rows ?: @[]);
            NSMutableArray *choices = [NSMutableArray array], *permanent = [NSMutableArray array];
            for (NSDictionary *row in rows) {
                NSString *key = row[@"id"];
                if (![key isKindOfClass:NSString.class] || key.length != 32 ||
                    strspn(key.UTF8String, "0123456789abcdef") != 32 ||
                    ![row[@"ageSec"] isKindOfClass:NSNumber.class] || [row[@"ageSec"] unsignedLongLongValue] >= 299 ||
                    ![row[@"bytes"] isKindOfClass:NSNumber.class] || ![row[@"rid"] isKindOfClass:NSString.class]) continue;
                BOOL verified = [row[@"class"] isEqual:@"P"] && [row[@"reason"] isEqual:@"verified"];
                if (!verified && !([row[@"class"] isEqual:@"R"] && [row[@"reason"] isEqual:@"local_config"])) continue;
                [choices addObject:row];
                // Never submit both a checkout and its output. Batch at the protocol limit.
                if (verified && ![row[@"rid"] length] && permanent.count < 64) [permanent addObject:key];
            }
            NSString *problem = nil;
            NSArray *returns = [self openReturns:reading.state problem:&problem];
            if (!returns && !problem) problem = @"Kun lesing · Kontroller registreringen av motoren og aktøren";
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.open && self.age <= 15) {
                    self->_serviceNotice = problem;
                    self->_kept = kept;
                    self->_choices = [choices copy];
                    self->_permanent = [permanent copy];
                    self->_returns = [returns copy];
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

// Reader queue only. Refresh both clocks and the host/run before a new effect.
- (MMHUDState *)freshState:(MMHUDState *)state {
    int dir = MMOpenObservatory(_root);
    if (dir < 0) return nil;
    MMObservatoryReading *reading = [self read:dir];
    close(dir);
    return reading.age <= 15 && reading.state.epoch == state.epoch && [reading.state.run isEqual:state.run] &&
        reading.state.seq >= state.seq ? reading.state : nil;
}

- (NSDictionary *)job:(NSString *)identifier state:(MMHUDState *)state request:(BOOL)request {
    NSDictionary *result = [self exchange:@"inspect" state:state
        args:@{@"domain": request ? @"jobs" : @"returns", @"id": identifier, @"limit": @100} sent:NULL];
    if (result[@"reason"] || ![result[@"rows"] isKindOfClass:NSArray.class]) return nil;
    for (NSDictionary *row in result[@"rows"]) {
        if (![row isKindOfClass:NSDictionary.class]) continue;
        if (request && [row[@"requestId"] isEqual:identifier]) return row;
        if (!request && [row[@"rid"] isEqual:identifier] && MMFixCanUndo(row)) return row;
    }
    return nil;
}

- (void)endReview:(NSString *)notice {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_working = NO;
        self->_notice = notice;
        self->_kept = nil;
        self->_choices = nil;
        self->_permanent = nil;
        self->_returns = nil;
        if (self.onChange) self.onChange();
        [self refresh];
    });
}

// One submission. Only inspect may repeat, even if the acknowledgement was lost.
- (void)follow:(NSString *)request job:(NSString *)job mode:(NSString *)mode
         state:(MMHUDState *)state deadline:(uint64_t)deadline {
    NSDictionary *row = [self job:request state:state request:YES];
    NSString *status = row[@"status"];
    BOOL summary = ![mode isEqual:@"permanent"] || [row[@"rid"] isEqual:row[@"jobId"]];
    if (summary && (!job || [job isEqual:row[@"jobId"]]) && [mode isEqual:row[@"mode"]] &&
        [@[@"done", @"restored", @"partial", @"failed", @"unknown"] containsObject:status ?: @""]) {
        [self endReview:[NSString stringWithFormat:@"%@\nKvittering · %@", MMFixReceipt(row), row[@"rid"]]];
        return;
    }
    if (MMContinuousSeconds() >= deadline) {
        [self endReview:[NSString stringWithFormat:@"Uavklart · Ingen ny innsending\nForespørsel %@", request]];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 750 * NSEC_PER_MSEC), _queue, ^{
        // A restart invalidates a proposal, but the journal may still hold
        // a receipt for this host. Only the read may cross a run boundary.
        int dir = MMOpenObservatory(self->_root);
        MMObservatoryReading *latest = dir >= 0 ? [self read:dir] : nil;
        if (dir >= 0) close(dir);
        MMHUDState *lookup = [latest.state.host isEqual:state.host] ? latest.state : state;
        [self follow:request job:job mode:mode state:lookup deadline:deadline];
    });
}

- (void)submit:(NSDictionary *)args mode:(NSString *)mode state:(MMHUDState *)state {
    BOOL sent = NO;
    NSDictionary *ack = [self exchange:[mode isEqual:@"undo"] ? @"undo" : @"act" state:state args:args sent:&sent];
    if (!sent) {
        [self endReview:@"Avvist eller utilgjengelig · Kontroller på nytt"];
        return;
    }
    NSString *job = [ack[@"jobId"] isKindOfClass:NSString.class] ? ack[@"jobId"] : nil;
    [self follow:args[@"requestId"] job:job mode:mode state:state deadline:MMContinuousSeconds()+310];
}

- (void)review:(NSString *)identifier undo:(BOOL)undo confirm:(BOOL (^)(NSString *, NSString *))confirm {
    if (!self.canReview || (!identifier && (undo || !self.canFix))) return;
    if (identifier) {
        BOOL found = NO;
        for (NSDictionary *row in (undo ? _returns : _choices))
            if ([row[undo ? @"rid" : @"id"] isEqual:identifier]) found = YES;
        if (!found) return;
    }
    MMHUDState *state = _reading.state;
    NSString *mode = undo ? @"undo" : identifier ? @"reversible" : @"permanent";
    NSArray *ids = identifier ? @[identifier] : _permanent;
    NSDictionary *query = @{@"mode": mode, @"findingIds": ids};
    _working = YES;
    _notice = @"Kontrollerer valget …";
    if (self.onChange) self.onChange();
    dispatch_async(_queue, ^{
        MMHUDState *current = [self freshState:state];
        NSDictionary *plan = nil;
        NSString *text = nil;
        if (current && undo) {
            plan = [self job:identifier state:current request:NO];
            if (plan) text = [NSString stringWithFormat:@"%@\nKvittering %@\nTilbake til opprinnelig plassering",
                              current.host, identifier];
        } else if (current) {
            plan = [self exchange:@"propose" state:current args:query sent:NULL];
            if (plan[@"truncated"] == (__bridge id)kCFBooleanTrue) {
                [self endReview:@"For stor liste · Ingen plan opprettet. Prøv et enkeltvalg."];
                return;
            }
            if (plan) text = MMFixPreview(plan, current, mode, ids, MMContinuousSeconds());
        }
        NSString *changed = @"Listen er endret eller ikke verifisert · Kontroller på nytt";
        if (!text) { [self endReview:changed]; return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *title = undo ? @"Angre" : identifier ? @"Enkeltvalg · Kan angres" :
                              @"Slettes permanent · kan ikke angres";
            if (!self.open || self.age > 15 || ![self->_reading.state.run isEqual:current.run] ||
                !confirm(title, text) || !self.open) {
                [self endReview:@"Avbrutt"];
                return;
            }
            self->_notice = @"Venter på lokal godkjenning og kvittering …";
            if (self.onChange) self.onChange();
            dispatch_async(self->_queue, ^{
                MMHUDState *fresh = [self freshState:current];
                if (!fresh) { [self endReview:changed]; return; }
                NSString *request = NSUUID.UUID.UUIDString.lowercaseString;
                NSDictionary *args;
                if (undo) {
                    if (![plan isEqual:[self job:identifier state:fresh request:NO]]) {
                        [self endReview:changed]; return;
                    }
                    args = @{@"rid": identifier, @"requestId": request};
                } else {
                    NSDictionary *check = [self exchange:@"propose" state:fresh args:query sent:NULL];
                    if (![plan isEqual:check] || !MMFixPreview(check, fresh, mode, ids, MMContinuousSeconds())) {
                        [self endReview:changed]; return;
                    }
                    args = @{@"planId": plan[@"planId"], @"planHash": plan[@"planHash"],
                             @"reclaim": mode, @"requestId": request};
                }
                [self submit:args mode:mode state:fresh];
            });
        });
    });
}
@end
