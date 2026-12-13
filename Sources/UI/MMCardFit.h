// Fitting a hover card's status to two lines, off the main thread. The nightly Soak saw main held 64 to 73 ms in
// -[MMCard statusString] on a fresh VM: one text measurement a sentence, most of it blocked rather than on the CPU.
// Here that measurement runs on one labeled serial queue, once for each content, and its result is kept. Main reads
// the kept result, or shows the card with a cheap stand-in and gets the result when it is there. Nothing in this
// file touches a view: a measurement uses only NSFont and NSAttributedString, which are safe off main.
#import <Foundation/Foundation.h>

/// The key of what a card's status measures: the same mark, status word and text fit the same way.
NSString *MMCardFitKey(NSInteger mark, NSString *word, NSString *text);

/// The kept result for a key, or nil while it was never measured. Any thread.
NSString *MMCardFitKept(NSString *key);
/// Keeps a result measured on the caller's thread, as the inline path does. Any thread.
void MMCardFitKeep(NSString *key, NSString *fitted);

/// Measures key off main, once: a second request while the first runs waits for the same result, and a key that
/// was measured before is answered from what was kept. measure runs on the queue and must touch no view. done runs
/// on main with the result, for each request, in the order they came.
void MMCardFitRequest(NSString *key, NSString *(^measure)(void), void (^done)(NSString *fitted));

/// Loads the card's fonts, the marks' fallback font among them, and text layout once on the queue, so the first hover
/// does not load them on main. Turning MMCardMeasureOffMain on calls it, at launch, and so does a menu whose cards
/// wait for a hover.
void MMCardFitWarm(void);

/// The app and the soak measure off main. Off by default, so the render tool and the checks that read a card at once
/// keep measuring inline and draw the same pictures. Main thread.
void MMCardMeasureOffMain(BOOL on);
BOOL MMCardMeasuresOffMain(void);

#ifdef MM_TESTS
/// How many measurements ran on the queue since the last reset.
NSUInteger MMCardFitMeasured(void);
/// Forgets what was kept and counted. No request may be running.
void MMCardFitReset(void);
/// Runs on the queue before each measurement, with its key, so a check can hold one back. nil removes it.
void MMCardFitSetGate(void (^gate)(NSString *key));
#endif
