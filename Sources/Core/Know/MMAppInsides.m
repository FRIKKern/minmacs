// What an app knows of its insides, asked only on demand, MMAppInsides.h.
#import "Core/Know/MMAppInsides.h"
#import "Core/Runtime/MMRuntime.h"
#include <float.h>

NSNotificationName const MMAppInsidesDidChangeNotification = @"MMAppInsidesDidChange";

static id Or(id v) { return v ?: NSNull.null; }

static void StampField(NSMutableString *stamp, NSString *field) {
    if (field) [stamp appendFormat:@"%lu:%@", (unsigned long)field.length, field];
    else [stamp appendString:@"-"];
}

@implementation MMInsidesNode
- (NSDictionary *)json {
    NSMutableArray *kids = [NSMutableArray new];
    for (MMInsidesNode *c in self.children) [kids addObject:c.json];
    double cpu = self.cpuPercent;
    if (!isfinite(cpu)) cpu = 0;
    if (fabs(cpu) < DBL_MAX / 10) cpu = round(cpu * 10) / 10;
    return @{@"kind": self.kind ?: @"", @"ref": self.ref ?: @"", @"uid": Or(self.uid), @"title": self.title ?: @"", @"pid": @(self.pid),
             @"tty": Or(self.tty), @"type": Or(self.type), @"url": Or(self.url), @"cpuPercent": @(cpu),
             @"bytes": @(self.bytes), @"selected": @(self.selected), @"status": Or(self.status), @"children": kids};
}
/// The parts that say what it is, not what it uses now.
- (void)stampInto:(NSMutableString *)s {
    StampField(s, self.kind); StampField(s, self.ref); StampField(s, self.uid); StampField(s, self.title);
    StampField(s, self.status); StampField(s, self.tty); StampField(s, self.url); StampField(s, self.type);
    [s appendFormat:@"%d|%d(", self.pid, self.selected];
    for (MMInsidesNode *c in self.children) [c stampInto:s];
    [s appendString:@")"];
}
@end

@implementation MMInsidesAnswer
- (NSString *)stamp {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%ld|", (long)self.known];
    StampField(s, self.app); StampField(s, self.why);
    [self.root stampInto:s];
    return s;
}
- (NSDictionary *)json {
    NSString *known = @[@"nothing", @"found", @"unreachable", @"older"][(NSUInteger)MAX(0, MIN(self.known, MMInsidesOlder))];
    return @{@"app": self.app ?: @"", @"known": known, @"looking": @(self.looking), @"why": Or(self.why),
             @"at": self.at ? @(self.at.timeIntervalSince1970) : NSNull.null, @"root": Or(self.root.json)};
}
@end

@implementation MMAppInsides {
    // All under @synchronized (self). A read runs on the queue, outside the lock.
    NSMutableDictionary<NSString *, MMInsidesAnswer *> *_answers;   // by bundle id
    NSMutableDictionary<NSString *, NSDate *> *_asked;              // when each app's last read began
    NSMutableSet<NSString *> *_running;
    NSMutableDictionary<NSString *, NSNumber *> *_stats;
    NSUInteger _generation;
}

+ (instancetype)shared {
    static MMAppInsides *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MMAppInsides new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _limit = 1; _every = 5;
        _answers = [NSMutableDictionary new]; _asked = [NSMutableDictionary new]; _running = [NSMutableSet new]; _stats = [NSMutableDictionary new];
    }
    return self;
}

+ (id<MMAppInsidesReader>)readerFor:(NSString *)bundleID {
    if ([bundleID isEqualToString:MMAppInsidesCmux]) return [MMCmuxInsides new];
    return nil;
}

static char kInsidesQueue;
static dispatch_queue_t Queue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = MMQueue(@"core", @"insides", QOS_CLASS_UTILITY);
        dispatch_queue_set_specific(q, &kInsidesQueue, &kInsidesQueue, NULL);
    });
    return q;
}

- (void)count:(NSString *)what { @synchronized (self) { _stats[what] = @([_stats[what] integerValue] + 1); } }
- (NSDictionary *)stats { @synchronized (self) { return [_stats copy]; } }

- (MMInsidesAnswer *)knownFor:(NSString *)bundleID {
    if (!bundleID) return nil;
    @synchronized (self) {
        MMInsidesAnswer *a = _answers[bundleID];
        BOOL looking = [_running containsObject:bundleID];
        if (!looking || !a) return a ?: (looking ? [self lookingFor:bundleID] : nil);
        MMInsidesAnswer *x = [MMInsidesAnswer new];
        x.known = a.known; x.root = a.root; x.at = a.at; x.why = a.why; x.app = a.app; x.looking = YES;
        return x;
    }
}

- (MMInsidesAnswer *)lookingFor:(NSString *)bundleID {
    MMInsidesAnswer *x = [MMInsidesAnswer new];
    x.app = [MMAppInsides readerFor:bundleID].appName ?: @""; x.looking = YES;
    return x;
}

/// Called under the lock. Reuse the tree without changing an answer that another queue already holds.
- (void)take:(MMInsidesAnswer *)a for:(NSString *)bundleID {
    if (!a) return;
    MMInsidesAnswer *old = _answers[bundleID];
    if (old && [old.stamp isEqualToString:a.stamp]) {
        a.root = old.root;
        a.at = a.at ?: old.at;
        [self count:@"reused"];
    }
    _answers[bundleID] = a;
}

- (MMInsidesAnswer *)read:(id<MMAppInsidesReader>)reader {
    [self count:@"reads"];
    MMInsidesAnswer *a = [reader readWithin:self.limit];
    [self count:a.known == MMInsidesFound ? @"answers" : a.known == MMInsidesOlder ? @"older" : @"unreachable"];
    return a;
}

- (BOOL)want:(NSString *)bundleID {
    bundleID = [bundleID copy];
    id<MMAppInsidesReader> reader = [MMAppInsides readerFor:bundleID];
    if (!reader) return NO;
    NSDate *now = NSDate.date;
    NSUInteger generation;
    @synchronized (self) {
        NSDate *at = _asked[bundleID];
        if ([_running containsObject:bundleID] || (at && [now timeIntervalSinceDate:at] < self.every)) { [self count:@"skips"]; return NO; }
        _asked[bundleID] = now;
        [_running addObject:bundleID];
        generation = _generation;
    }
    dispatch_async(Queue(), ^{
        @synchronized (self) { if (generation != self->_generation) return; }
        MMInsidesAnswer *a = [self read:reader];
        @synchronized (self) {
            if (generation != self->_generation) return;
            [self take:a for:bundleID];
            [self->_running removeObject:bundleID];
        }
        // The look ended either way: the story no longer says it is looking.
        [NSNotificationCenter.defaultCenter postNotificationName:MMAppInsidesDidChangeNotification object:bundleID];
    });
    return YES;
}

- (MMInsidesAnswer *)readNow:(NSString *)bundleID {
    bundleID = [bundleID copy];
    id<MMAppInsidesReader> reader = [MMAppInsides readerFor:bundleID];
    if (!reader || NSThread.isMainThread) return nil;
    NSUInteger generation;
    @synchronized (self) { generation = _generation; }
    __block MMInsidesAnswer *a;
    dispatch_block_t read = ^{
        a = [self read:reader];
        @synchronized (self) { if (generation == self->_generation) [self take:a for:bundleID]; }
    };
    dispatch_queue_t q = Queue();
    if (dispatch_get_specific(&kInsidesQueue)) read();
    else dispatch_sync(q, read);
    return a;
}

- (void)forget {
    @synchronized (self) {
        _generation++;
        [_answers removeAllObjects];
        [_asked removeAllObjects];
        [_running removeAllObjects];
    }
}

@end
