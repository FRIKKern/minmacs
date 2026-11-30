// What MMWindowMiddle.m and MMWindowMiddleSpoken.m share: the story's measures, which the drawing and VoiceOver's
// reading of it take from the same sums.
#import "UI/Window/MMWindowParts.h"

static const CGFloat kPullButton = 24;               // the Open pull request press, high

NSString *MMMiddleRingWords(MMWindowModel *model, MMWindowRow *row);
NSRect MMMiddleRingRect(CGFloat x, CGFloat w);
NSAttributedString *MMMiddleFateLine(MMWindowFate *fate, NSColor *ink, CGFloat width, CGFloat *height);
CGFloat MMMiddlePullBlock(MMWindowPull *pull, CGFloat x, CGFloat y, CGFloat w, BOOL draw, NSRect *press);
CGFloat MMMiddleFactColumn(NSArray<MMWindowFact *> *facts);
CGFloat MMMiddleValueRoom(MMWindowRow *row, MMWindowFact *f, CGFloat w, CGFloat column);
NSArray<NSArray *> *MMMiddleMemberLines(MMWindowRow *row, CGFloat y, CGFloat w, CGFloat bottom, BOOL disk, NSInteger *outer);

/// The story's sums, MMWindowMiddle.m.
@interface MMWindowMiddleView ()
- (CGFloat)headMore:(MMWindowRow *)row;
- (NSString *)subOf:(MMWindowRow *)row;
- (CGFloat)afterNumbers:(MMWindowRow *)row;
- (CGFloat)pullTop:(MMWindowRow *)row;
- (CGFloat)factsTop:(MMWindowRow *)row;
- (NSAttributedString *)value:(MMWindowFact *)f;
@end

/// VoiceOver's reading of the middle, MMWindowMiddleSpoken.m.
@interface MMWindowMiddleView (Spoken)
@end
