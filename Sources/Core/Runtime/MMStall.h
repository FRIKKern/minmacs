// A watch on work that may sit in a call MinMacs cannot bound, such as an open() that macOS holds while its privacy
// prompt waits for an answer nobody gives, D3. The work marks where it is, and a check that already runs, the graph's
// build, finds what has sat too long. There is no timer and no thread: a stall costs nothing until it is one.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MMStall : NSObject
/// Marks the start of work, such as @"The agent session read". Any queue.
+ (instancetype)enter:(NSString *)what;
@property (readonly, copy) NSString *what;
@property (readonly) NSDate *since;
/// Where the work is now: the folder or file it opens next. Set as it goes, from the work's own queue.
@property (atomic, copy, nullable) NSString *path;
/// Marks its end. A stall that left is never named again.
- (void)leave;
@end

/// The work entered more than seconds ago that has not left, oldest first. Each is handed back once only by
/// MMStallsNewlyStuck, so its one notice is written once.
NSArray<MMStall *> *MMStallsStuck(NSTimeInterval seconds);
NSArray<MMStall *> *MMStallsNewlyStuck(NSTimeInterval seconds);

NS_ASSUME_NONNULL_END
