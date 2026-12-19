// Main-thread cache. The reader serializes disk access and optional detail requests.
#import "UI/MMObservatoryView.h"

NS_ASSUME_NONNULL_BEGIN

@interface MMObservatoryFeed : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithRoot:(NSString *)root;
@property (nonatomic, copy, nullable) void (^onChange)(void);
@property (nonatomic, readonly, nullable) NSString *host;
@property (nonatomic, readonly) BOOL quiet, canToggle;
@property (nonatomic, readonly) MMObservatoryHUDCard *card;
@property (nonatomic) BOOL open;
- (void)refresh;
- (void)requestQuiet:(BOOL)quiet;
@end

/// Only local, same-generation inspect(trees) rows. Never a list of action targets.
NSArray<NSString *> *MMObservatoryKept(NSString *root, MMHUDState *state);

NS_ASSUME_NONNULL_END
