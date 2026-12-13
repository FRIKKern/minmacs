// MMCardFit.h. One serial queue, a table of kept results and a table of the requests that wait for one.
#import "MMCardFit.h"
#import "MMMenuKit.h"   // MMMarkGlyph, a plain switch over strings
#import <AppKit/AppKit.h>   // NSFont and NSStringDrawing only, which are safe off main; never a view
#import <os/lock.h>
#import <stdatomic.h>

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSString *> *gKept;                                   // key -> fitted status
static NSMutableDictionary<NSString *, NSMutableArray<void (^)(NSString *)> *> *gWaiting;    // key -> done blocks
static BOOL gOffMain;

#ifdef MM_TESTS
static atomic_uint gMeasured;
static void (^gGate)(NSString *key);
NSUInteger MMCardFitMeasured(void) { return atomic_load(&gMeasured); }
void MMCardFitReset(void) {
    os_unfair_lock_lock(&gLock);
    [gKept removeAllObjects]; [gWaiting removeAllObjects];
    os_unfair_lock_unlock(&gLock);
    atomic_store(&gMeasured, 0);
}
void MMCardFitSetGate(void (^gate)(NSString *key)) { os_unfair_lock_lock(&gLock); gGate = [gate copy]; os_unfair_lock_unlock(&gLock); }
#endif

/// The one queue, named as each knower's is: no.guerrilla.minmacs.<who>.<job>.
static dispatch_queue_t Queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t a = dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
        q = dispatch_queue_create("no.guerrilla.minmacs.ui.card-fit", dispatch_queue_attr_make_with_qos_class(a, QOS_CLASS_USER_INITIATED, 0));
    });
    return q;
}

static void Tables(void) { if (!gKept) { gKept = [NSMutableDictionary new]; gWaiting = [NSMutableDictionary new]; } }

NSString *MMCardFitKey(NSInteger mark, NSString *word, NSString *text) {
    // A unit separator cannot come from a status a person reads, so two contents never share a key.
    return [NSString stringWithFormat:@"%ld\x1f%@\x1f%@", (long)mark, word ?: @"", text ?: @""];
}

NSString *MMCardFitKept(NSString *key) {
    if (!key) return nil;
    os_unfair_lock_lock(&gLock);
    NSString *s = gKept[key];
    os_unfair_lock_unlock(&gLock);
    return s;
}

/// Under gLock. Each content is kept once, and cards' statuses are few: a long day keeps a few hundred short strings.
static void Keep(NSString *key, NSString *fitted) {
    Tables();
    if (gKept.count > 2000) [gKept removeAllObjects];
    gKept[key] = fitted;
}

void MMCardFitKeep(NSString *key, NSString *fitted) {
    if (!key || !fitted) return;
    os_unfair_lock_lock(&gLock);
    Keep(key, fitted);
    os_unfair_lock_unlock(&gLock);
}

void MMCardFitRequest(NSString *key, NSString *(^measure)(void), void (^done)(NSString *fitted)) {
    if (!key || !measure || !done) return;
    done = [done copy];
    os_unfair_lock_lock(&gLock);
    Tables();
    NSString *kept = gKept[key];
    NSMutableArray *waiting = gWaiting[key];
    BOOL first = !kept && !waiting;
    if (!kept) {
        if (!waiting) gWaiting[key] = waiting = [NSMutableArray new];
        [waiting addObject:done];
    }
    os_unfair_lock_unlock(&gLock);
    if (kept) { dispatch_async(dispatch_get_main_queue(), ^{ done(kept); }); return; }
    if (!first) return;   // the measurement that runs answers this request too
    measure = [measure copy];
    dispatch_async(Queue(), ^{
#ifdef MM_TESTS
        os_unfair_lock_lock(&gLock);
        void (^gate)(NSString *) = gGate;
        os_unfair_lock_unlock(&gLock);
        if (gate) gate(key);
        atomic_fetch_add(&gMeasured, 1);
#endif
        NSString *fitted = measure() ?: @"";
        // Kept and answered in one pass of main: a request that comes before it joins the answer, one after it reads
        // what was kept, and nothing is measured twice.
        dispatch_async(dispatch_get_main_queue(), ^{
            os_unfair_lock_lock(&gLock);
            Keep(key, fitted);
            NSArray *answer = gWaiting[key] ?: @[];
            [gWaiting removeObjectForKey:key];
            os_unfair_lock_unlock(&gLock);
            for (void (^d)(NSString *) in answer) d(fitted);
        });
    });
}

void MMCardFitWarm(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(Queue(), ^{
            // The card's sizes and weights, MMCard.m and MMMenuKit.m: the title, the status, the facts and labels. Each
            // with every mark: shapes such as ◇ and ◌ come from a fallback font, which a fresh Mac reads from disk.
            NSMutableString *marks = [NSMutableString new];
            for (MMMark m = MMMarkWorking; m <= MMMarkUnknown; m++) [marks appendFormat:@"%@ ", MMMarkGlyph(m)];
            NSMutableAttributedString *a = [NSMutableAttributedString new];
            for (NSFont *f in @[[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold],
                                [NSFont systemFontOfSize:12.5], [NSFont systemFontOfSize:12], [NSFont systemFontOfSize:11.5]])
                [a appendAttributedString:[[NSAttributedString alloc] initWithString:[marks stringByAppendingString:@"Stays. It is in use, and 905 MB… "] attributes:@{NSFontAttributeName: f}]];
            (void)[a boundingRectWithSize:NSMakeSize(MMMenuWidth - 32, 4000) options:NSStringDrawingUsesLineFragmentOrigin];
        });
    });
}

void MMCardMeasureOffMain(BOOL on) { gOffMain = on; if (on) MMCardFitWarm(); }
BOOL MMCardMeasuresOffMain(void) { return gOffMain; }
