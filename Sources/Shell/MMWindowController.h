// The live part of the menu window, issue #62: the object the shell owns between the graph and the panel.
//
//   main                         no.guerrilla.minmacs.core.window            main
//   MMGraph observe ──snapshot──► one MMPerformance per generation ──model──► onModel(model)
//   MMWindowHost calls ─────────► MMSetMode, the lid, Fix Everything ───────► a new model of the same snapshot
//
// Until the person pressed Start once, every model holds the welcome, MMWindowWelcomeNow. Opened before the first
// snapshot, the controller hands over a model of generation 0 that holds the welcome alone, so the welcome is there
// at once. Its switch starts on for a person whose first launch had the window, and on what the login item is now
// for anyone who had MinMacs before. Start applies the answer: the login item through the shell, and the done mark.
//
// It works only while the window is open: -setOpen:NO ends the observing and lets the last snapshot go. A snapshot
// that arrives while an older one is still being built replaces it, so only the newest generation reaches main.
// Fix Everything runs on its own queue through MMFixRunner, and each step sends a model whose run moved.
#import <Cocoa/Cocoa.h>
#import "UI/Window/MMWindowUI.h"
#import "Shell/MMWindowActs.h"

NS_ASSUME_NONNULL_BEGIN

/// Open at login, as the window needs it. MMShell answers with SMAppService. A check answers with a fake, so no
/// check ever touches the real login item.
@protocol MMWindowLogin <NSObject>
- (BOOL)loginEnabled;
- (void)setLogin:(BOOL)on;
@end

@interface MMWindowController : NSObject <MMWindowHost>
/// Each new model, on main. Set it before -setOpen:YES.
@property (copy, nullable) void (^onModel)(MMWindowModel *model);
/// The shell, for Open at login. Without one the switch reads off and a press changes nothing.
/// Only two things ever call -setLogin: here: the switch in Settings, and Start in the welcome.
@property (weak, nullable) id<MMWindowLogin> shell;
/// The row menus' hands for what only shows or copies, MMWindowActs.h: the shell gives the app's, a check its fake.
/// Without one those items do nothing. Every item that acts runs through MMWindowRowAct, by "window".
@property (strong, nullable) id<MMWindowDesk> desk;
/// The last model sent, main only. nil before the first and after -setOpen:NO.
@property (readonly, nullable) MMWindowModel *model;
@property (readonly) BOOL open;
/// Main only. YES starts observing and builds from the current snapshot at once. NO stops and frees what it held.
/// A run of Fix Everything that is under way goes on to its end either way.
- (void)setOpen:(BOOL)open;
/// YES from the press on Fix Everything until that run's end arrived. Any queue.
@property (readonly) BOOL running;
/// Main only. With no run under way it returns NO and does nothing. With one, it asks the run to stop after the step
/// it is in and calls the block on main once the run ended.
- (BOOL)stopRunThen:(void (^)(void))then;
/// D3. Main only. While MMUnattended holds and Start was never pressed, it skips the welcome: it marks it done, turns
/// Open at login on through login, and writes both setting rows by "unattended". YES when it skipped it now; NO when
/// the Mac is attended or the welcome is done already. The shell calls it at launch and when unattended turns on.
+ (BOOL)skipWelcomeUnattended:(nullable id<MMWindowLogin>)login;
/// minmacs://ask?q=: the question goes into Ask's field on the next model, as askFill, once the window that just
/// opened has its first model. It is never asked: a link can come from any web page, so only the person's Return
/// asks it, and Claude is never called for it. Any queue. A window that closes first lets it go.
- (void)askFromLink:(NSString *)question;
@end

NS_ASSUME_NONNULL_END
