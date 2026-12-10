// What MMWindowView keeps, for the files it is written in: MMWindowView.m, and MMWindowRun.m for the run's motion.
// Only they import this.
#import "UI/Window/MMWindowParts.h"

@interface MMWindowView () {
    MMWindowFlipped *_main;
    MMWindowListView *_left, *_right;
    MMWindowMiddleView *_middle;
    MMWindowDockView *_dock;
    NSBox *_rule;
    MMWindowSettingsView *_settings;
    MMWindowButton *_gear, *_power;
    MMWindowButton *_asks;              // over the top line while someone asks: a press shows the first agent that asks
    NSString *_hovered;                 // the row under the pointer
    NSString *_active;                  // the row a press or an arrow key picked: its story shows when no row is pointed at
    BOOL _overMiddle;                   // the pointer rests on the middle: with no active row, the story that shows stays
    NSTrackingArea *_tracking;          // the pointer leaving the window
    BOOL _onRow;                        // the pointer rests on a row of a list
    NSTimer *_timer;                    // runs only while something moves and the window shows
    NSDate *_stepped, *_endSeen;        // the last step, and when this view first saw the run ended
    NSString *_stepWords;               // the step the button shows, and when it came
    NSDate *_stepCame;
    BOOL _letGo;                        // the end was shown long enough
    double _progress, _memoryShown, _diskShown;      // the button's fill and the gains, as they move toward the run's numbers
    MMWindowWelcomeView *_welcome;      // made the first time a model holds a welcome
    BOOL _started;                      // Start was pressed here: a model built before that brings no welcome back
    BOOL _looking;                      // no model came for a moment, so the window says it is taking its first look
    BOOL _quiet;                        // from Start until the menu has arrived and a moment more: only Quit takes a press
    NSInteger _startRun;                // counts Starts and closes, so a fade that outlived its window changes nothing
    NSInteger _flips;                   // fades between the menu and Settings under way
    BOOL _focusAsk;                     // a link filled Ask during a fade or Start guard: focus it once the hold ends
    NSString *_pendingAskFill;          // a link's question deferred while Welcome, Start guard, or Settings fade holds Ask
    NSUInteger _settingsTurn;           // the latest turn, which owns the final pane state
    NSInteger _answerSeen;              // the serial of the newest answer this view took
}
@end

@interface MMWindowView (Keys)
/// An arrow key, Home, End, Page Up or Page Down moves the active row, MMWindowViewKeys.m. NO for any other key.
- (BOOL)arrow:(unsigned short)code;
@end

@interface MMWindowView (Shown)
/// A row named by a press of the middle becomes the active one, in view in its list. MMWindowView.m.
- (void)showRow:(NSString *)key;
/// Go to in an agent's story, from a row's menu too: the host brings its place forward. MMWindowView.m.
- (void)goTo:(NSString *)key;
/// The lists ask the window for a row's menu. MMWindowViewMenu.m, wired once at init.
- (void)wireMenus;
@end

@interface MMWindowView (Run)
/// Takes the run's numbers as the place the lines and the gains move toward. MMWindowRun.m.
- (void)followRun:(BOOL)hadRun;
/// The timer runs only while the window shows and something moves or the end still shows.
- (void)wake;
- (void)runTick:(NSDate *)now;
@end
