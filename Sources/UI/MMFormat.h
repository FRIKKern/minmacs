// Words and numbers for every expert: one set of formatters for bytes, durations, plurals and cuts (A16, P60).
// Menus, cards, notifications and the CLI all use these, so a size or a time reads the same everywhere.
#import <Foundation/Foundation.h>

/// "905 MB", "1.2 GB", "12 KB", "1.1 TB". Binary units, as du and LocoHost and WorkForest use.
/// Finder counts in thousands, so its figures read about 7 percent higher. Thread safe, like every formatter here.
NSString *MMBytes(uint64_t bytes);
/// "45s", "12m", "3h 4m", "5d 2h", "13d". The second part is left out when it is zero or the time is a week or more.
NSString *MMDuration(NSTimeInterval seconds);
/// The first part of a duration: "5d" from "5d 17h". For rows and gray tails.
NSString *MMShortDuration(NSTimeInterval seconds);
/// "9m ago" for a date in the past, "now" under a minute, empty for nil.
NSString *MMAgo(NSDate *date);
/// A number that moves exactly when MMAgo's words for date can: "now", then each minute, hour and day. A memo of words
/// made with MMAgo holds while it stays the same, issue #52. -1 for nil.
int64_t MMAgoStep(NSDate *date);
/// "1 server", "2 servers", "3 processes", "2 entries". One rule for every expert.
NSString *MMPlural(NSInteger n, NSString *word);
/// The text cut at the tail with an ellipsis, at most n characters. Never cuts in the middle.
NSString *MMCut(NSString *s, NSUInteger n);
/// One column of a CLI table: the text cut at the tail so a space is left, then padded to width characters.
/// It counts characters, not bytes, so "…" and a state mark such as "◐" never push the next column over.
NSString *MMColumn(NSString *s, NSUInteger width);
/// The same, right aligned, for numbers.
NSString *MMColumnRight(NSString *s, NSUInteger width);
/// An app's name as a row or a card shows it. DESIGN.md has no parentheses in shown words, so "T3 Code (Beta)"
/// reads "T3 Code Beta": the brackets go and the words stay, one space apart. Not " · ", which already joins a
/// launcher's parts. For display only: what is matched, stored or printed by the CLI keeps the app's own name.
NSString *MMAppName(NSString *name);
/// The text with a capital first letter and nothing else changed. For titles.
NSString *MMCapitalized(NSString *s);
/// The text with a capital first letter and a final period, unless it already ends in . ? or !.
NSString *MMSentence(NSString *s);
