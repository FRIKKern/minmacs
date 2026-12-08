// Removing a git worktree the safe way. Part of P52, beside the undo engine in MMUndo.h.
// Starts from WFRemove and SaveIgnored in WF Forest.m:486-539. Git runs with no --force, so git itself refuses a
// worktree with changes, and a branch is deleted with -d only, which git refuses for a branch it cannot see merged.
#import <Foundation/Foundation.h>
@class MMUndoRecord;

/// P52. The ignored files in a worktree that are not caches, such as .env.local, as paths relative to it.
/// Git would delete them with the worktree, so the action saves them to the recovery folder first.
/// A folder git ignores whole and whose own name is in cacheNames, and .DS_Store, are left out, but every secret-like
/// file inside such a folder, MMWorktreeSecretLike, is kept in, and nil when such a folder cannot be walked whole. A file git lists alone is kept in, even inside a folder
/// named build. nil when git could not list them.
NSArray<NSString *> *MMWorktreeIgnoredFiles(NSString *worktree, NSArray<NSString *> *cacheNames);
/// The same, with why it is nil: git failed, a cache folder could not be walked whole or holds more than 2,000,000
/// entries, or holds a git repo, which may hold commits of its own. Any of those keeps the worktree.
NSArray<NSString *> *MMWorktreeIgnoredFilesWhy(NSString *worktree, NSArray<NSString *> *cacheNames, NSString **why);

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
///   2. MMWorktreeUntouchable says nothing, no live process names it or a path in it, it is no main checkout and it
///      holds no .gitmodules
///   3. HEAD is the head that was listed, on the same branch, and that branch is not the remote's default branch
///   4. A configured origin names a separate repository. `git ls-remote --symref origin HEAD` reads its default
///      branch and tip. The tip is fetched when the repo lacks it, objects only: no ref, no FETCH_HEAD, no gc
///   5. HEAD is an ancestor of that tip, with replace refs off. A squash merge, a patch-id match or a pull request's
///      word proves no such thing, so each of those keeps a way back
///   6. `git status` lists no change and no untracked file, whatever untracked-files config says, with no fsmonitor
///      and no untracked cache; `git diff --quiet HEAD` agrees; no file is assume-unchanged or skip-worktree
///   7. every ignored entry is a whole folder git ignores named node_modules, __pycache__, .pytest_cache or
///      .mypy_cache, and a walk of it finds no secret-like file, MMWorktreeSecretLike, and no git repo. Anything else
///      git ignores, build, dist, .venv or a .env, keeps a way back
///   8. no git operation is in progress in it, it has no ref of its own under refs/worktree, refs/bisect or
///      refs/rewritten, and every commit its HEAD reflog and its branch's reflog remember is on the remote's tip
///   9. no stash was made on its branch, or on its HEAD
/// git runs with no prompt, and the remote has 30 s to answer and 120 s for a fetch.
MMWorktreeProof *MMWorktreeProveMerged(NSString *repo, NSString *worktree, NSString *head, NSString *keptWhy,
                                       NSArray<NSString *> *cacheNames);
/// Looks again, with no network: everything but 1 and 4, on the tip read before. nil when the proof still holds.
NSString *MMWorktreeProofHolds(MMWorktreeProof *proof, NSArray<NSString *> *cacheNames);
/// Who may delete for good: only a press a person made in the app's menu, by "manual", after MMAskPerson named the
/// worktree and the person chose Delete for Good, confirmed, and never while the Mac runs unattended. The CLI, a
/// link, the window's row menu, Fix Everything, a mode and an agent all keep a way back, invariant 6. nil when it may.
NSString *MMWorktreeForGoodCallerWhyNot(BOOL confirmed, NSString *by);
/// Why no removal may take the worktree: a git repo lies anywhere inside it but its own .git, which git status skips
/// and git worktree remove would delete with its commits, or a part of it cannot be walked. nil when none. Off main.
NSString *MMWorktreeNestedRepo(NSString *worktree);
/// Why no removal may take the worktree: a file in it is marked assume-unchanged, or marked skip-worktree and on disk,
/// so git status, and git worktree remove with it, would not see a change to it. A sparse checkout's files outside its
/// cone are not on disk and hold nothing. nil when none is. Off main.
NSString *MMWorktreeHidesChanges(NSString *worktree);
/// YES for a name that may hold a secret or signing material: .env*, id_rsa and its kin, .netrc, and by extension
/// keystore, jks, pem, p12, pfx, p8, key, ppk, mobileprovision, keychain, kdbx and tfstate, and .git-credentials,
/// .npmrc, .pypirc, credentials.json and secrets.json.
BOOL MMWorktreeSecretLike(NSString *name);
/// Walks the folder rel of worktree with fts, links never followed: each secret-like file in it, relative to the
/// worktree. *repo YES when a git repo lies anywhere inside. nil with *error when any part of it could not be read or
/// it holds more than 2,000,000 entries: what was not walked is not proven free of secrets.
NSArray<NSString *> *MMWorktreeSecretsUnder(NSString *worktree, NSString *rel, BOOL *repo, NSString **error);
/// Deletes a proven worktree for good, never with --force: looks again, moves it aside with `git worktree move` to a
/// hidden folder beside it, reads origin's default branch and tip again and rechecks the moved folder. Both paths
/// must pass MMRemovalWallWhyNot and appear in the pending record on disk before Git may remove the worktree. Then
/// `git branch -d` of the branch the proof read while it still names the proven commit. On failure, tries to move the
/// worktree back without replacing an entry at its old path. Returns NO with *diagnostic for internal logging.
BOOL MMWorktreeDeleteProven(MMWorktreeProof *proof, NSArray<NSString *> *cacheNames, MMUndoRecord *record, BOOL *branchDeleted,
                            NSString **diagnostic);
/// Settles interrupted permanent deletes on startup. Restores the exact directories, ACLs and Git links from the
/// pending record where possible. Runs off main, waits for any Git move/remove still holding the lock, and runs no Git.
NSInteger MMWorktreeRecoverStagedDeletes(void);
