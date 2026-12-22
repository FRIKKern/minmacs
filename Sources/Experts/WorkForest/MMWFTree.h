// WorkForest's model: one worktree, and the words, keeps, menu and cards built from it.
// Everything here is pure. It reads a tree and a view of the review and the plan, and returns text and specs,
// so the render tool draws the same menu and cards from fixture trees that the app draws from the graph.
// Ported from WFTree in WorkForest's Trees.h, WFWorkKeeps and the words in Forest.m, and the menu and card in main.m.
#import <Foundation/Foundation.h>
#import "Core/MMExpert.h"

/// One checkout: a repo's main checkout or a linked worktree, with its git facts, its disk and what runs in it.
/// Built from MMFacts by the expert, and from fixtures by the render tool.
@interface MMWFTree : NSObject
@property (copy) NSString *path, *repo, *branch;          // branch nil when detached
@property (copy) NSString *findingID;                    // "workforest:worktree:<path>"
@property BOOL isMain, locked, missing;
@property (copy) NSString *maker;                        // person, claude-code, cursor or conductor
@property (copy) NSString *makerSession;
// Git, from Know's git facts. gitKnown is NO until the first git facts arrive.
@property BOOL gitKnown;
@property (copy) NSString *head, *defaultBranch;
@property (copy) NSString *merged;                       // ancestor, tree, patch, squash, pr, merge-tree; nil when not merged
@property (copy) NSString *upstream;                     // the remote branch, "gone" when it was deleted, "none" when never pushed
@property NSInteger dirty, untracked, stashes, unpushed, notInDefault;   // -1 when git could not tell
@property BOOL onRemote;                                 // HEAD is on some remote ref
@property (strong) NSDate *lastCommit;
@property (copy) NSString *subject;                      // the last commit's subject line, nil when not known
@property NSInteger behindDefault;                       // default-branch commits HEAD does not hold, -1 when not known
// Disk, from Know's walk. sized is NO until the first walk ends.
@property BOOL sized;
@property uint64_t diskBytes, freedBytes, cacheBytes;
@property NSInteger files;
@property (strong) NSDate *touched, *created;
// What runs in it now, from Senses and Know.
@property (copy) NSArray<NSString *> *processes;         // process names with a working directory inside
@property (copy) NSDictionary *session;                  // agent, title, id, lastActiveAt, startedAt, live
@property BOOL isProtected;                              // a protected branch, such as main

@property (readonly) NSString *name;                     // the folder name
@property (readonly) NSString *repoName;
@property (readonly) BOOL detached;
@property (readonly) BOOL done;                          // merged, or its remote branch was deleted
@property (readonly) BOOL remoteUnknown;                 // not merged, and its remote branch could not be read, issue #126
@property (readonly) NSDate *lastWork;                   // the latest of the last commit, the newest file and the agent session
@property (readonly) NSTimeInterval quiet;               // seconds since lastWork
- (NSDictionary *)json;                                  // every field, for the finding's facts and --json
+ (instancetype)fromJSON:(NSDictionary *)json;
@end

#pragma mark Words

/// "squash-merged · remote branch deleted · 2 commits only here", or "clean".
NSString *MMWFStateWords(MMWFTree *t);
/// The one thing a row says about its git state: "3 changes", "squash-merged", "clean".
NSString *MMWFShortState(MMWFTree *t);
/// "Claude Code" for the registry id claude-code, and so on.
NSString *MMWFAgentName(NSString *harnessID);
/// "Idle", "Proactive", "Eager".
NSString *MMWFModeLabel(NSString *mode);

#pragma mark Keeps

/// How long activity keeps a worktree, from WORKFOREST_RECENT_HOURS only in a test build (MM_TESTS) with MINMACS_HOME set;
/// otherwise a day.
NSTimeInterval MMWFRecent(void);
/// How long Proactive waits, from WORKFOREST_PROACTIVE_HOURS only in a test build (MM_TESTS) with MINMACS_HOME
/// set; otherwise a week.
NSTimeInterval MMWFProactiveQuiet(void);
/// Why a worktree stays whatever the mode, on these facts, or nil when the mode may decide.
/// Ported from WFWorkKeeps: main checkout, missing folder, another tool's worktree, locked, git facts not known,
/// uncommitted or untracked files, commits only here, a process inside, a recent agent session, file change or creation.
NSString *MMWFWorkKeeps(MMWFTree *t);
/// active, merged, stale, quiet or missing, for the menu sections. verdict is the review's word for it, or nil.
NSString *MMWFCategory(MMWFTree *t, NSString *verdict);

#pragma mark Sums

/// A sum of worktree sizes, issue #100. A tree not measured yet holds 0, which is no reading: it adds nothing, and
/// while one is counted the sum is of the measured ones only and is no total.
typedef struct { uint64_t bytes; NSUInteger measured, unmeasured; } MMWFSum;
/// The sum over trees of bytes(t), or of freedBytes when bytes is nil, by that rule.
MMWFSum MMWFSumOf(NSArray<MMWFTree *> *trees, uint64_t (^bytes)(MMWFTree *t));
/// The menu window's words for a sum, MMWindowBackText: "1.2 GB", "1.2 GB or more", or "not measured yet".
NSString *MMWFSumText(MMWFSum s);
/// A sum for --json, by Core's rule for sums: a number with a flag, {freedBytes, freedBytesPartial}.
NSDictionary *MMWFSumJSON(MMWFSum s);
/// A tree for --json: its json, with its sizes null while it is not measured, by Core's rule for single readings.
NSDictionary *MMWFTreeShownJSON(MMWFTree *t);
/// trees list's lines that sum what removing trees frees: a project's header over its own trees, and the total under
/// every tree shown.
NSString *MMWFProjectLine(NSArray<MMWFTree *> *trees);
NSString *MMWFTotalLine(NSArray<MMWFTree *> *trees);

#pragma mark The menu and cards

/// What the menu and cards need besides the trees: the review, the plan and what was removed.
/// The app fills it from the snapshot, and the render tool from fixtures.
@interface MMWFView : NSObject
@property (copy) NSArray<MMWFTree *> *trees;             // main checkouts included
@property (copy) NSString *mode;                         // idle, proactive or eager
@property (copy) NSString *model;                        // "Haiku"
@property (strong) NSDate *reviewAt;
@property (copy) NSString *reviewError, *summaryWords;
@property BOOL reviewing;
/// By findingID: {word, kind (keep, go, unsure), confidence, about, reason, keepEvidence, judged, decidedBy}.
@property (copy) NSDictionary<NSString *, NSDictionary *> *verdicts;
/// By findingID: {remove, why}.
@property (copy) NSDictionary<NSString *, NSDictionary *> *plan;
@property (copy) NSArray<NSString *> *candidates;        // findingIDs Clean Up removes
/// Recently removed, newest first: {rid, path, branch, at, by, saved, state}.
@property (copy) NSArray<NSDictionary *> *removed;
/// By findingID: facts that belong to another expert, each {label, value, expert, findingID}.
@property (copy) NSDictionary<NSString *, NSArray<NSDictionary *> *> *links;
@property (copy) NSDictionary<NSString *, NSDate *> *keptUntil;   // by findingID
/// By findingID: the last Investigate run as -[MMInvestigation json], read from memory. Issue #35.
@property (copy) NSDictionary<NSString *, NSDictionary *> *investigations;
@property (copy) NSSet<NSString *> *protectedPaths;                // findingIDs on the protect list of rules.json
@property NSTimeInterval watchingLeft;
/// The workforest.reviewMinutes pref, read on the graph queue, so the app's watch on main reads no pref.
@property NSInteger reviewMinutes;
/// By findingID, for a merged worktree whose agent finished and whose every Wrap Up part passes MustKeep:
/// {tail, parts}. The tail is the servers it stops and what it frees, such as "1 server, 1.2 GB".
@property (copy) NSDictionary<NSString *, NSDictionary *> *wrapUps;
/// What an action asks for: reveal, terminal, wrap-up, keep, remove, protect, copy-path, restore, clean-up, review.
/// key is a findingID or, for restore, a record id.
@property (copy) void (^act)(NSString *what, NSString *key, BOOL option);
@end

/// The main menu, to DESIGN.md: header, summary, Clean Up and Review Now, the sections, and More.
MMMenuSpec *MMWFMenu(MMWFView *v);
/// The hover card of one worktree.
MMCardSpec *MMWFCardWithWrapUp(MMWFTree *t, MMWFView *v, NSDictionary *wrap);
MMCardSpec *MMWFCard(MMWFTree *t, MMWFView *v);
/// The number beside the icon: the worktrees Clean Up would remove. nil when there are none.
NSString *MMWFBadge(MMWFView *v);
/// "2 worktrees to clean up", "13 worktrees", "no worktrees".
NSString *MMWFAccessibilityState(MMWFView *v);
