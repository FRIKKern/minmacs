// Removing a git worktree the safe way. Part of P52, beside the undo engine in MMUndo.h.
// Starts from WFRemove and SaveIgnored in WF Forest.m:486-539. Git runs with no --force, so git itself refuses a
// worktree with changes, and a branch is deleted with -d only, which git refuses for a branch it cannot see merged.
#import <Foundation/Foundation.h>

/// P52. The ignored files in a worktree that are not caches, such as .env.local, as paths relative to it.
/// Git would delete them with the worktree, so the action saves them to the recovery folder first.
/// A path with any component in cacheNames, or named .DS_Store, is left out. nil when git could not list them.
NSArray<NSString *> *MMWorktreeIgnoredFiles(NSString *worktree, NSArray<NSString *> *cacheNames);

/// P52. `git worktree remove <worktree>` in repo, never with --force. When deleteBranch is YES and branch is set,
/// `git branch -d <branch>` follows, and *branchDeleted says whether git deleted it.
/// Returns NO with *error when git refused, and the worktree is then unchanged. Blocks. Never on main.
BOOL MMWorktreeRemove(NSString *repo, NSString *worktree, NSString *branch, BOOL deleteBranch,
                      BOOL *branchDeleted, NSString **error);

/// P52. `git worktree prune` in repo, which tidies git's record of worktrees whose folder is gone. It removes no file.
/// Returns NO when git failed. *output holds what git said.
BOOL MMWorktreePrune(NSString *repo, NSString **output);

/// P52 for Wrap Up. The untracked files in a worktree that git does not ignore, as paths relative to it.
/// `git worktree remove` refuses while any exist, and Wrap Up never passes --force. nil when git could not list them.
NSArray<NSString *> *MMWorktreeUntrackedFiles(NSString *worktree);
/// YES for a file that holds local settings rather than work, such as .env.local, .envrc, .npmrc or
/// .claude/settings.local.json. Wrap Up moves such files to the Trash before it removes the worktree, and any other
/// untracked file keeps the worktree.
BOOL MMWorktreeIsConfigFile(NSString *relativePath);

#pragma mark Deleted for good

/// The pref behind WorkForest's "Delete merged worktrees permanently", on by default. With it on, a worktree that
/// MMWorktreeProveMerged proves merged into the default branch on its remote, right before it goes, and that holds
/// nothing else, is deleted with no recovery copy and no bundle: its commit is on that branch, and git recreates it
/// from there. Anything not proven keeps a way back, as with the pref off.
extern NSString *const MMWorktreeDeleteMergedKey;      // @"workforest.deleteMerged"
BOOL MMWorktreeDeleteMergedOn(void);

/// Why no removal may touch the worktree at all, or nil. On any thread, by its path: it lies in a CI runner's work
/// folder, a folder named _work in ~/actions-runner, in ~/actions-runners/<name>, or beside a runner's .runner file.
/// Off main also by the processes running now: one of this user's, other than MinMacs itself and the processes that
/// asked, whose arguments name the worktree's folder itself, such as the dispatcher that owns a slot worktree.
NSString *MMWorktreeUntouchable(NSString *worktree);
/// YES when path lies in a CI runner's work folder, by its name alone: what MMWorktreeUntouchable checks first. In a
/// test home, MINMACS_HOME set, only the part below TMPDIR is read, where a test makes its fixtures: a CI job's TMPDIR
/// may itself lie in a runner's work folder.
BOOL MMWorktreeInRunnerFolder(NSString *path);

/// What MMWorktreeProveMerged read. whyNot is nil only when every condition held.
@interface MMWorktreeProof : NSObject
@property (readonly, copy) NSString *whyNot;
@property (readonly, copy) NSString *repo, *worktree;
@property (readonly, copy) NSString *head;              // the worktree's HEAD, the commit on the remote's default branch
@property (readonly, copy) NSString *branch;            // its local branch, nil when detached
@property (readonly, copy) NSString *remote, *defaultBranch;   // "origin" and "main"
@property (readonly, copy) NSString *remoteTip;         // the default branch's tip on the remote, as ls-remote read it now
@property (readonly) BOOL fetched;                      // the tip was not here yet, so it was fetched first
/// "deleted permanently; the code is on main at <short head>", for the record.
- (NSString *)words;
/// "git -C <repo> worktree add <worktree> <head>": how to make it again by hand.
- (NSString *)recreate;
@end

/// Proves now, off main, that the worktree may be deleted for good. Every one of these must hold, or whyNot says the
/// first that does not:
///   1. keptWhy is nil: the caller found no keep and no protect rule for it
///   2. MMWorktreeUntouchable says nothing, and it is no main checkout and holds no submodule
///   3. HEAD is the head that was listed, and its branch is not the default branch itself
///   4. the default branch is origin's: refs/remotes/origin/HEAD, else origin/main or origin/master
///   5. `git ls-remote origin` gives that branch's tip now, which is fetched when this repo does not hold it yet
///   6. HEAD is an ancestor of that tip, so every commit of it is on the remote's default branch. A squash merge, a
///      patch-id match or a pull request's word proves no such thing, so each of those keeps a way back
///   7. `git status` lists no change and no untracked file, whatever untracked-files config says, and no file is
///      marked assume-unchanged or skip-worktree, which would hide its change from git status
///   8. every file git ignores lies in a cache folder that its tool rebuilds, cacheNames, such as node_modules: an
///      ignored .env or any other file keeps a way back
///   9. no stash was made on its branch, or on its HEAD
/// git runs with no prompt, and the remote has 30 s to answer and 120 s for a fetch.
MMWorktreeProof *MMWorktreeProveMerged(NSString *repo, NSString *worktree, NSString *head, NSString *keptWhy,
                                       NSArray<NSString *> *cacheNames);
/// The last look right before git deletes it, with no network: 2, 3, 6 on the tip read before, 7, 8 and 9 again.
/// nil when the proof still holds, else why not.
NSString *MMWorktreeProofHolds(MMWorktreeProof *proof, NSArray<NSString *> *cacheNames);
