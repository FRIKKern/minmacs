// Main-thread cache. The reader serializes disk access and optional detail requests.
#import "UI/MMObservatoryView.h"

NS_ASSUME_NONNULL_BEGIN

@interface MMObservatoryFeed : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithRoot:(NSString *)root;
@property (nonatomic, copy, nullable) void (^onChange)(void);
@property (nonatomic, readonly, nullable) NSString *host;
@property (nonatomic, readonly) BOOL quiet, canToggle, fresh;
/// A confirmed refusal from the independent disk probe, even when no pulse can be read.
@property (nonatomic, readonly) BOOL needsFullDiskAccess;
@property (nonatomic, readonly) MMObservatoryHUDCard *card;
@property (nonatomic) BOOL open;
@property (nonatomic, readonly) NSArray<NSDictionary *> *choices, *returns;
@property (nonatomic, readonly) NSString *notice;
@property (nonatomic, readonly) BOOL canFix;
/// nil selects the entire checked list. Undo always takes a separate receipt.
- (void)review:(nullable NSString *)identifier undo:(BOOL)undo
       confirm:(BOOL (^)(NSString *title, NSString *text))confirm;
- (void)refresh;
/// Reads Full Disk Access again, past the minute a refresh may reuse it: the person comes back from System Settings.
- (void)refreshAccess;
- (void)requestQuiet:(BOOL)quiet;
@end

NSArray<NSString *> *MMObservatoryKeptRows(NSArray *rows);
NSArray<NSDictionary *> * _Nullable MMObservatoryTrees(NSString *root, MMHUDState *state);
NSDictionary * _Nullable MMObservatoryCall(NSString *root, MMHUDState *state, NSString *verb,
                                           NSDictionary *args, BOOL * _Nullable sent);

NS_ASSUME_NONNULL_END
