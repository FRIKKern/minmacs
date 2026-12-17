// What MMWindowController.m and MMWindowControllerPresses.m share: the snapshot and the rows the window shows, on the
// window queue only, the controller's own send and an answer's note, and the presses on a story.
#import "Shell/MMWindowController.h"
#import "Core/MMCore.h"

@interface MMWindowController () {
    // Only on the window queue:
    MMSnapshot *_s;
    MMPerformance *_p;
    NSString *_selectedTree;
}
/// The window queue's: builds the model and gives it to the window.
- (void)send;
- (void)noteAnswer:(NSString *)action target:(NSString *)target note:(NSString *)note;
@end

/// The presses on a story, MMWindowControllerPresses.m: an answer's Keep, a story that shows, Go to and a row's menu.
@interface MMWindowController (Presses)
- (void)windowKeep:(NSString *)rowKey;
- (void)windowShowsStory:(NSString *)key;
- (void)windowGoTo:(NSString *)rowKey;
- (void)windowRow:(NSString *)rowKey item:(NSString *)action;
@end
