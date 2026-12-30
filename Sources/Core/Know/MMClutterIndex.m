#import "Core/Know/MMClutterIndex.h"
#import "Core/Know/MMClutter.h"
#import "Core/Know/MMDiskAccount.h"
#import "Core/Know/MMGit.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Senses/MMPermissions.h"
#import "Core/Store/MMStore.h"
#include <unistd.h>

static const NSTimeInterval kDaily = 24 * 3600;
static const NSTimeInterval kOld = 36 * 3600;            // as the disk's own account, MMDiskAccount.m
static const NSTimeInterval kRetry = 3600;
static const NSTimeInterval kFindCheckouts = 120;

static dispatch_source_t gTimer;
static NSDate *gUpdated;
static BOOL gUpdating, gFailed;
static NSUInteger gUnread;
static NSTimeInterval gTried;                            // system uptime, when the last scan of this run ended

static dispatch_queue_t Queue(void) { return MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY); }

@implementation MMClutterIndex

+ (NSDate *)updatedAt { @synchronized (self) { return gUpdated; } }
+ (BOOL)updating { @synchronized (self) { return gUpdating; } }
+ (BOOL)failed { @synchronized (self) { return gFailed; } }

+ (NSUInteger)unread { @synchronized (self) { return gUnread; } }

/// From the walk's own file, so it holds after a restart too. A cold `clutter scan` keeps it in the same place.
static NSUInteger SavedUnread(void) {
    // By its path, not MMStateFile, which would make the workforest folder. A start of the app only looks.
    NSData *d = [NSData dataWithContentsOfFile:[MMSupportDir() stringByAppendingPathComponent:@"workforest/repo-scan.json"]];
    id disk = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    id roots = [disk isKindOfClass:NSDictionary.class] ? disk[@"unreadableCLI"] : nil;
    return [roots isKindOfClass:NSArray.class] ? [roots count] : 0;
}

+ (NSDate *)saved {
    if (!MMClutterRoot()) return nil;                    // a test home with no stand-in for the disk
    (void)MMClutterCatalog.shared.items;                 // lastScan never reads the file itself
    return MMClutterCatalog.shared.lastScan;
}

/// Walks the roots for checkouts, as a cold `clutter scan` does. NO when they could not be found.
static BOOL FindCheckouts(MMClutterCatalog *c) {
    MMRepoIndex *index = MMRepoIndex.shared;
    if (!index.roots.count) return YES;
    NSInteger before = [index.stats[@"walksDone"] integerValue], failed = [index.stats[@"walksFailed"] integerValue];
    [index refreshForColdCLI];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:kFindCheckouts];
    while ([index.stats[@"walksDone"] integerValue] <= before) {
        if (until.timeIntervalSinceNow <= 0) return NO;
        usleep(20000);
    }
    if ([index.stats[@"walksFailed"] integerValue] > failed) return NO;   // no answer is not "no checkouts"
    if (index.worktrees.count) return YES;
    // Roots that could not be read and a Mac with no checkouts look alike. Build output that is still there tells them apart.
    for (MMClutterItem *i in c.items) if (i.kind.names.count && access(i.path.fileSystemRepresentation, F_OK) == 0) return NO;
    return YES;
}

+ (BOOL)scan {
    if (!MMClutterRoot()) return NO;
    MMClutterCatalog *c = MMClutterCatalog.shared;
    static BOOL ours;                                    // on the clutter queue only
    if (!ours && !c.projectsProvider && !c.projects.count) {
        ours = YES;
        c.projectsProvider = ^NSArray<NSString *> *{
            NSMutableArray *out = [NSMutableArray new];
            for (MMWorktree *w in MMRepoIndex.shared.worktrees) if (w.path.length && !w.missing) [out addObject:w.path];
            return out;
        };
    }
    if (ours && !FindCheckouts(c)) return NO;
    NSDate *before = [self saved];
    [c scan];
    return c.lastScan && ![c.lastScan isEqual:before];
}

+ (BOOL)dueAfter:(NSDate *)updated now:(NSDate *)now {
    NSTimeInterval age = updated ? [now timeIntervalSinceDate:updated] : INFINITY;
    return age >= kDaily || age < -300;
}

+ (NSString *)wordsFor:(NSDate *)updated updating:(BOOL)updating failed:(BOOL)failed unread:(NSUInteger)unread now:(NSDate *)now {
    if (updating) return @"Oppdaterer indeksen …";
    NSString *last = !unread ? @"" : unread == 1 ? @" 1 prosjektmappe kunne ikke leses og er ikke med." :
        [NSString stringWithFormat:@" %lu prosjektmapper kunne ikke leses og er ikke med.", (unsigned long)unread];
    if (failed) last = [last stringByAppendingString:@" Siste forsøk ble ikke ferdig."];
    if (!updated) return [@"Indeksen er ikke laget ennå." stringByAppendingString:last];
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    BOOL thisYear = [calendar component:NSCalendarUnitYear fromDate:updated] == [calendar component:NSCalendarUnitYear fromDate:now];
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"nb_NO"];
    f.calendar = calendar;
    f.dateFormat = thisYear ? @"d. MMMM 'kl.' HH:mm" : @"d. MMMM yyyy 'kl.' HH:mm";
    BOOL old = [now timeIntervalSinceDate:updated] > kOld;
    return [NSString stringWithFormat:@"%@ sist oppdatert %@.%@", old ? @"Indeksen er gammel,": @"Indeksen ble", [f stringFromDate:updated], last];
}

/// On the clutter queue, with gUpdating set by whoever asked.
static void Run(void) {
    BOOL done = [MMClutterIndex scan];
    NSDate *saved = [MMClutterIndex saved];
    NSUInteger unread = SavedUnread();
    @synchronized (MMClutterIndex.class) {
        gUpdating = NO;
        gUnread = unread;
        gFailed = !done;
        gUpdated = saved;
        gTried = NSProcessInfo.processInfo.systemUptime;
    }
}

static BOOL Begin(void) {
    @synchronized (MMClutterIndex.class) {
        if (!gTimer || gUpdating) return NO;
        return gUpdating = YES;
    }
}

static void Tick(void) {
    @synchronized (MMClutterIndex.class) {
        if (gUpdating || ![MMClutterIndex dueAfter:gUpdated now:NSDate.date]) return;
        if (gTried && NSProcessInfo.processInfo.systemUptime - gTried < kRetry) return;
    }
    if (MMPermFullDiskQuick() == 1 && Begin()) Run();
}

@end

void MMClutterIndexStart(void) {
    @synchronized (MMClutterIndex.class) {
        if (gTimer) return;
        NSTimeInterval every = MMDiskAccount.every;
        gTimer = MMTimer(Queue(), every, every / 5, ^{ Tick(); });
    }
    dispatch_async(Queue(), ^{
        NSDate *saved = [MMClutterIndex saved];
        NSUInteger unread = SavedUnread();
        @synchronized (MMClutterIndex.class) { if (!gUpdated) { gUpdated = saved; gUnread = unread; } }
    });
}

void MMClutterIndexStop(void) {
    @synchronized (MMClutterIndex.class) {
        if (gTimer) dispatch_source_cancel(gTimer);
        gTimer = nil;
    }
}

void MMClutterIndexRefresh(void) {
    if (Begin()) dispatch_async(Queue(), ^{ Run(); });
}
