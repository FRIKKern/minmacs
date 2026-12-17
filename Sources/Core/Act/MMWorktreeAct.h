// Removing a git worktree the safe way. Part of P52, beside the undo engine in MMUndo.h.
// Git runs with no --force, so git itself refuses a worktree with changes. Shared branches and their reflogs stay.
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

/// Stages the checkout, verifies the recorded recovery commit, saves its files, and runs git worktree remove.
/// Issue #318, step 5: identity is -[MMGitFacts identity] of the fresh read the removal was decided on. The checkout
/// read now must be that one, by MMGitIdentityOf, before git moves it and again right before git worktree remove, or
/// it is kept: a .git replaced, an admin dir pruned and added again or a link pointed elsewhere since then. nil keeps.
BOOL MMWorktreeRemove(NSString *repo, NSString *worktree, NSString *identity, NSArray<NSString *> *cacheNames,
                      MMUndoRecord *record, NSString **error);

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

/// Why no removal may touch the worktree at all, or nil. On any thread, by its path: it lies in a CI runner's work
/// folder, a folder named _work in ~/actions-runner, in ~/actions-runners/<name>, or beside a runner's .runner file.
/// Off main also by the processes running now: one of this user's, other than MinMacs itself and the processes that
/// asked, whose arguments name the worktree's folder itself, such as the dispatcher that owns a slot worktree.
NSString *MMWorktreeUntouchable(NSString *worktree);
/// YES when path lies in a CI runner's work folder, by its name alone: what MMWorktreeUntouchable checks first. In a
/// test home, MINMACS_HOME set, only the part below TMPDIR is read, where a test makes its fixtures: a CI job's TMPDIR
/// may itself lie in a runner's work folder.
BOOL MMWorktreeInRunnerFolder(NSString *path);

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
/// Settles interrupted worktree removals on startup. Restores the exact directories, ACLs and Git links from the
/// pending record where possible. Runs off main, waits for any Git move/remove still holding the lock, and runs no Git.
NSInteger MMWorktreeRecoverStagedDeletes(void);
