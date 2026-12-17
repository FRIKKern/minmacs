# Git fresh reads: which checkout the answer is about

Issue #318, split out of #297 by its [R5-cap verdict](https://github.com/FRIKKern/minmacs/pull/297#issuecomment-7547612404). Design first, then small PRs. It builds on #323, which is still open.

**The rule.** A fresh Git read never returns or keeps another repository's HEAD and status. When MinMacs cannot confirm which checkout and which git dir it read, the answer is unknown, and nothing is removed.

## 1. The problem

The fresh read is `factsFor:wait:YES` on `core.git.fresh`. WorkForest's removal check (`RemovalFactsNow` in `MMWorkForest.m`), `freshFactsFor:` in `MMCore.m` and the CLI call it right before an action. Today it knows a checkout only by its path, as text:

- `updateOne:` takes the git dirs from the last walk (`_dirs[path]`) and reads HEAD and refs from there. Then `git status` runs in `path`, and git finds `.git` again on its own. Facts are kept under `path` in `_facts` and in the `git` fact cache.
- `MMWorktree.realPath` is `realpath(3)` once at walk time. `withFreshGit:of:` hands the answer to the other names of a folder only when their `realPath` text is equal.

This goes wrong in these cases:

1. **`.git` replaced at the same path.** A linked worktree's `.git` file is rewritten or renamed over (`mv`, a tool that re-creates the worktree, `git worktree repair`) so that it points at another repo's admin dir. The walk's `_dirs` still name the old admin dir, so HEAD comes from the old repo while `git status` reads the new one. The mixed answer is published and cached as current. #323 re-reads the dirs at the start of a fresh read, which closes the case where the change came before the read. A change after that start and before publishing is still open: #297's review P2 #1, the `write` hook window.
2. **The admin dir replaced.** `git worktree prune` and then `git worktree add` at the same path makes a new `.git/worktrees/<name>` with the same path. Text compares say nothing changed.
3. **Swapped and swapped back.** The `.git` points elsewhere only while `git status` runs. A check before and after git sees the same file, but git read another repo.
4. **A copied checkout.** `cp -R wt wt-copy` gives two folders whose `.git` files name one admin dir. `git status` in the copy uses the original's index, so it reports wrong counts for both.
5. **One folder, two names.** A root that is a symlink, `/tmp` and `/private/tmp`, or a firmlink. On this Mac `realpath("/System/Volumes/Data/Users/x")` stays `/System/Volumes/Data/Users/x` while `realpath("/Users/x")` stays `/Users/x`. Both have one dev and inode, and `F_GETPATH` gives `/Users/x` for both. So with the firmlink form as a root, the index holds two entries whose `realPath` text differs. The fresh read updates one entry, and the other keeps the plan's facts. When the finding names the other form, WorkForest's `Real(w.path) == Real(path)` test fails and the removal check reads nothing. That case fails closed, but only by luck.
6. **A root symlink retargeted** between the walk and the fresh read. The same name now leads to another checkout.

#297 tried to fix 5 and 6 by letting the fresh read re-index the checkout and reconcile both names against a delayed walk reply. That added about 270 lines, ten commits chasing new races, a flaky "both names hand over the fresh read, each once", and a block-variable hook that failed the prefix check. That PR shows the cause: **a fresh read that changes the index races every walk.**

## 2. Identity

A checkout's **identity** is read with `stat` and `open`, never as text:

| part | how | catches |
|---|---|---|
| folder | `dev:ino` of the checkout folder | retargeted roots (6), and aliases (5) |
| `.git` entry | `dev:ino` and type of `<folder>/.git` | a renamed-over `.git` file (1) |
| git dir | `dev:ino` of the admin dir the `.git` file names | an admin dir replaced at the same path (2) |
| common dir | `dev:ino` of `commondir`'s target | a commondir rewritten to another repo |
| back-pointer | `<gitdir>/gitdir` names a `.git` with the same `dev:ino` as the folder's `.git` | a copied checkout (4) |

For a main checkout the git dir and the common dir are the same `.git` folder, and there is no back-pointer. The **key** is `F_GETPATH` of the opened folder. That is the kernel's one name for it: firmlinks, `/tmp` and symlinked roots all fold into it. `dev` is valid for one launch only. What is saved to disk holds the volume UUID and the inodes, as `MMTrashPurge.h` already does.

**When it is read.** A fresh read reads the identity three times. Normal update passes keep doing what they do now, plus one check:

1. **At start.** The identity comes from the same `stat` calls #323 added to `MMGitDirsOf`. It must equal the identity the walk recorded for that name. If it does not, the answer is *cannot verify: its git dir changed since it was listed*, and the name is marked for the next walk.
2. **git is pinned to it.** On the fresh read only, git runs with `GIT_DIR` set to the git dir as read and `GIT_WORK_TREE` set to the folder, so it cannot find another `.git` mid-run (case 3). The path is given exactly as git would find it itself, so `includeIf "gitdir:"` matches as before. A fixture holds this.
3. **Before publishing,** at the `write` hook point, the identity is read again. It must equal step 1, or the answer is unknown and nothing is cached.

An update pass, which is not fresh, reads the identity with the fingerprints (a few `stat` calls) and drops a cached value whose identity differs.

## 3. Aliases

- **Names stay as the walk gives them.** #101 needs one entry per name, because the graph names owners by the path a process or session gives. That is unchanged.
- **Facts are kept per folder, not per name.** `_facts` and the `git` fact cache are keyed by the folder key. Every name maps to its key. One folder has one cached answer, so one fresh read updates every name at once. "Both names hand over the fresh read, each once" then follows from the data layout, with no extra code.
- **Each saved value carries the identity it was read for.** A value whose identity no longer matches is dropped on load or on first use. That covers a folder replaced while MinMacs was not running.
- **Only a walk adds or evicts a name.** A name goes when a walk no longer finds it, or finds its key now belongs to another identity. A facts entry goes when a walk leaves no live name for its key (`forget`). A fresh read never adds, moves or evicts a name. It only answers, or says unknown and marks the name for a walk. This removes #297's race class.
- **Comparisons use identity, not text.** `withFreshGit:of:`, `MMWorktreeHolding` callers that pick the facts, and WorkForest's `Real(...)` equality test use the key. Text forms stay for display and for lookups that read no file.
- **Actions take the identity along.** The removal path compares the identity in the fresh facts with the live one right before `git worktree remove`, the same "checked fresh right before it runs" rule as everything else.

## 4. Failure behaviour: fail closed

Each case below gives **unknown**: `factsFor:wait:YES` returns nil, `withFreshGit:` drops the git facts for every name of the folder (it does that today for nil), the removal check says *cannot verify*, and the card shows unknown. Nothing is retried in a loop. The name is marked for the next walk, and the log gets a row. A notification or an alert never comes from this.

- Any `stat` or `open` above fails (gone, `EACCES`, not a folder), or `F_GETPATH` fails.
- The back-pointer is missing, unreadable or names another `.git`.
- The identity differs from the walk's, or changes between start and publish.
- Two names thought to be one folder have different identities. Each name then stands alone, and nothing is shared between them.

Unknown already keeps: with no facts `RemovalFactsNow` gives a worktree that is not known, so `MMRemovalDecide` keeps it. No new keep rule is needed.

## 5. Test plan

The fixtures sit in `test/git/` and `test/workforest/fresh.sh`. They are made with real `git worktree add` in `$TMPDIR`, as `test/git/resilience.sh` does. Changes land through the existing `MMRepoIndexTestStep` steps (`read`, `status`, `write`). No sleeps or timing, so each fixture is deterministic.

| # | fixture | wants |
|---|---|---|
| F1 | `.git` file renamed over to another repo's worktree at `write` | fresh read nil, nothing cached under any name, removal *cannot verify* |
| F2 | the same at `read` | the same |
| F3 | `.git` replaced after the walk, before the fresh read | *changed since it was listed*. The next walk lists the new identity, and an update then caches the new repo's HEAD |
| F4 | `.git` swapped at `status` and swapped back at `write` | facts are the original repo's (pinning works) |
| F5 | `cp -R wt wt-copy` | `wt-copy` unknown, `wt` unchanged |
| F6 | `git worktree prune` and `add` at the same path between walk and fresh read | unknown at start, known after the next walk |
| F7 | one folder as a root symlink, as `/tmp` against `/private/tmp`, and as `/System/Volumes/Data` + its real path | one facts entry. The fresh read is seen under every name, each once |
| F8 | a root symlink retargeted between walk and fresh read | that name unknown, the other checkout's facts untouched in memory and on disk |
| F9 | saved cache with an inode that no longer matches (folder replaced while the app was off) | value dropped, not shown |
| F10 | `includeIf "gitdir:"` that sets a status-relevant key | the same counts pinned and unpinned |
| F11 | `.git` replaced between the fresh read and `git worktree remove` | the remove refuses and keeps |

The existing `fresh.sh` checks stay as they are. `./test.sh headers git know workforest` is green, and F7 passes 20 runs in a row locally before merge. No new test hook: the `MMRepoIndexTestStep` steps are enough. If one is ever needed, it is an `MM`-prefixed function or a typedef'd block with an `MM` name, never a bare `extern void (^...)`, which `test/headers/prefix.py` reads as a function named `void`.

## 6. Implementation outline

Each step is one PR of roughly 100 to 200 lines, with its fixtures.

| step | what | needs |
|---|---|---|
| 1 | `MMGitIdentity`: read from the stats #323 adds to `MMGitDirsOf`, plus the back-pointer. The fresh read compares it at start and at `write`. On a mismatch it returns nil and marks for a walk. F1, F2, F5, F6 | **#323 merged**: it changes `MMGitDirsOf` and the `force` path of `updateOne:` |
| 2 | Pin git on the fresh read (`GIT_DIR`, `GIT_WORK_TREE`) in `MMGitStatusOf` and `MMGitHistoryOf`. F4, F10 | step 1. Touches `MMGitFacts.m` after #323 |
| 3 | The walk records each name's identity. The worker reply gains the inodes (`MMWorker.m`, no hook). The fresh read compares against it. F3, F8 | step 1 |
| 4 | Facts and the `git` cache keyed by folder key. Saved values carry identity. `withFreshGit:` and WorkForest compare by key. F7, F9, plus the existing `fresh.sh` | step 3. **#323 merged**: it changes `MMFactCache` `drop`, `forget` and pending writes |
| 5 | The removal compares identity right before `git worktree remove`. F11 | step 4 |

**Step 1 as built.** `MMGitIdentityOf` in `MMGitFacts.m` reads the folder, the `.git` entry, the git dir and the common dir by `dev:ino`, and checks the back-pointer. The fresh read compares it at its start (it must be readable and the back-pointer must hold) and again after the `write` hook, with the git dirs read again as text too. A mismatch returns nil, keeps nothing, counts `freshUnverified` and asks for a walk. Fixtures in `test/git/identity.sh`: F1, F2, the admin dir replaced at `write` (case 2), F5, and a back-pointer git writes as a relative path. F6 needs the walk's identity, so it moves to step 3. The log row of section 4 came last, below.

**Step 2 as built.** `MMGitPinOf` in `MMGitFacts.m` gives the fresh read `GIT_DIR` and `GIT_WORK_TREE`: the real paths of the git dir it checked and of the folder, the form git gives a git dir it finds itself through a `.git` file, so an `includeIf "gitdir:"` matches pinned exactly where it matches unpinned. The text form the walk keeps is not used, since `stringByStandardizingPath` drops `/private`, and git would then match an include written for `/tmp` or `/var` that it skips unpinned. Each real path must still be the folder and git dir its text names, by `dev:ino`, at the start and again after the `write` hook. `MMGitStatusOf`, `MMGitHistoryOf` and the patch-id pipe run git with the pin through `MMGitPinnedInput` and `MMGitPinnedPatchIds`; an update pass, which is not fresh, runs git unpinned as before. git checks who owns a checkout (`safe.directory`) only when it finds the git dir itself, so a folder, `.git` or git dir another user owns gets no pin, and the fresh read is unknown, as unpinned git refuses it. Fixtures in `test/git/identity.sh`: F4, a `.git` swapped to another repo's as `git status` runs and back at `write`, where git with no pin reads the other repo's index; and F10, an `includeIf "gitdir:"` on the real path and on another name of the same git dir, with the same counts from a walk and from a fresh read. `MMGitDirsOf` and the back-pointer read a `.git` file, `commondir` and `gitdir` as git reads them, dropping only the `\n` and `\r` at the end, so a git dir whose name ends in a space is pinned as that git dir and never as the one without the space; a fixture puts another repo's admin dir, pointing back at the same `.git`, at the trimmed name. A path is absolute only when it starts with `/`, as git takes it, so `gitdir: ~/admin` is relative to the checkout and never `$HOME`'s; the walk's readers (`CheckoutAt`, the worker's `Linked`) take it the same way.

**Step 3 as built.** The worker's walk reads `MMGitIdentityOf` for each checkout it finds and sends it back as `identity` beside `gitDir` and `common`; one it cannot read, or whose back-pointer does not hold, comes back without it. `finish:` keeps it per name, reading it for a name the worker gave no git dirs for, with `NSNull` for one that cannot be read. Only a walk sets it. A fresh read of a name the last walk listed then needs the identity it reads at its start to equal the listed one. If it does not, the answer is unknown, nothing is kept under any name, `freshChangedSinceWalk` and `freshUnverified` count it, and the walk it asks for lists the new identity, so the next fresh read answers. A name no walk listed, such as a cold CLI read outside the roots, has only the checks of steps 1 and 2. Fixtures in `test/git/identity.sh`: F3, a worktree removed after the walk and another repo's added at the same path; F6, `git worktree prune` and `add` at the same path, a new admin dir with the same text; and F8, a root link pointed at another folder that holds another repo's checkout of the same name, where every other name keeps its facts. Each leaves a checkout git reads whole, back-pointer and all, so steps 1 and 2 alone would answer it.

**Step 4 as built.** The walk reads each name's folder key, `MMGitFolderKeyOf` in `MMGitFacts.m`: `F_GETPATH` of the folder opened, so a root that is a link, `/tmp` against `/private/tmp` and the firmlink form `/System/Volumes/Data` all fold into one. Names share a key only when the walk listed each with one identity it could read; otherwise each stands alone under its own name. `_facts` and the `git` fact cache are kept by key, so one fresh read updates every name at once, and `forget` keeps the keys of live names. `MMWorktree.key` carries it, through `MMWorktreeFresh` too, and `withFreshGit:of:` and WorkForest's removal check compare by it, by text only for a checkout no walk listed. Each cached value carries its identity as `MMGitSavedIdentity` writes it, each part's inode with the UUID of its own volume, read from the mount each time, since `dev` holds for one launch; a part on a volume with no UUID saves no identity, and that checkout reuses nothing cached. An update pass drops a value whose identity differs and reads every layer again, and the cache's facts from the last launch show only when their identity is the one the walk listed. A walk that lists a key with another identity than the last walk, or for the first time, or no longer with one, drops what memory holds for it at once; an update pass, not only a fresh read, keeps nothing under a listed key when the checkout its name leads to, before or after git runs, is not the one listed there: as `followLink:` does, the name then stands alone under its own name until the next walk, where what it leads to now is read or marked as none, and an update pass starts no walk; and a pass, or a load from the cache, keeps what it read, in memory and in the cache, only while the walks still list its key with the identity it took at its start in one lock with its name's listing, or, for a key no walk listed, while no walk has ended since, checked in one lock with both writes. A fresh read compares the listed identity before it follows a retargeted link or clears a shared key, and one whose git dirs it cannot read, there or after, is unknown and clears nothing, so it never moves a name; a name that may not be read, or whose key another listed name shares, leaves that key alone; an update pass that follows one keeps that name under its own name until the next walk. Fixtures in `test/git/identity.sh`: F7, one folder under a root, a root that is a link to it and, where the Mac has it, its firmlink form, with one facts object and one cache entry, and a fresh read through one name that runs `git status` once and reaches every name, from the index and through `withFreshGit:of:`, which keeps exactly the same paths, each once; and F9, a folder replaced while MinMacs was not running, whose saved facts are not shown, beside an unchanged one whose are.

**Step 5 as built.** A fresh read's answer carries the identity it was verified for, `-[MMGitFacts identity]`, the `MMGitIdentityOf` text that held at its start and again after the `write` hook. Only `factsFor:wait:YES` sets it, on the one object the index keeps for the folder, so every name still reads one answer; it is never saved, since `dev` holds for one launch. WorkForest's Remove takes it from the fresh read it decides on, `RemovalFactsNow`, and hands it to `MMWorktreeRemove`. There the checkout is read again with `MMGitIdentityOf` before anything is written, and again right after the staging record, immediately before `git worktree move`: it must equal that identity, `.git` entry and all, and the folder and git dir the removal holds by inode must be its own. A refusal there clears the staging record, since nothing moved. After the move and the permission walks, right before the record says the removal is under way and `git worktree remove` runs, the identity is read once more with the git dirs read now, all but the `.git` entry, which `git worktree move` writes again. A refusal there settles as any other and puts the folder back; since the record does not yet say removing, a folder gone meanwhile is never taken for git's removal. The removal across volumes, which runs `git worktree remove` in place, compares the whole identity right before it. A mismatch, an identity that cannot be read, or none from the fresh read refuses with *cannot verify: it is not the checkout its git facts were read for*, and the staging puts the checkout back where it was. Fixtures in `test/git/identity.sh`, F11: a removal of the very checkout its fresh read answered for goes through; a `.git` written again and renamed over after the fresh read, the same text naming the same admin dir, and `git worktree prune` and `add` at the same path, a new admin dir at the same text, each refuse and keep. Each leaves a clean checkout at the same HEAD and branch, back-pointer and all, which every check before step 5 lets go.

**Section 4's log row as built.** Every fresh read that answers unknown goes through one place, `unverified:why:` in `MMRepoIndex.m`, and that writes a row to the log's `unverified` table, `MMLogUnverifiedTable`: subject the path the read was asked for, state `unknown`, expert `workforest`, and a body of only `{path, why}`. `why` says which check failed: `unreadable` (its git dirs, identity or back-pointer cannot be read), `unpinned` (git cannot be pinned to it), `changed-since-walk`, `moved` (the name leads to another folder now), `changed-during-read` (between the start and the `write` hook) and `relisted` (a walk listed another checkout at its folder while it was read). An update pass, which is not fresh, writes none. The row is bounded: a path of at most 1024 units, and one row per path and `why` a minute, kept for 256 of them at most, so a caller that asks again and again cannot fill the log. It is written on its own queue, so a fresh read never waits on SQLite or writes while it holds a lock; `unverifiedLogged` counts a row there once SQLite commits it, and a row the log does not take is not counted and gives its minute back, so the next unknown read of that path and `why` tries again. The queue holds no lock while it writes, and `saveCaches`, which a cold CLI run calls before it ends, waits for it. It is not one of the window's log tables, and no notice or alert comes from it. Fixture in `test/git/identity.sh`: a fresh read that answers writes no row; after `git worktree prune` and `add` at the same path, three unknown reads in a row, each changed since the walk, write one row with nothing else in it; once the walk lists the new admin dir, a fresh read answers and writes none.

Only this doc PR can land before #323. Steps 1, 2 and 4 edit code #323 changes, so they start from `main` after it merges. Nothing here changes what #323 does. Its `indexedDirs != dirs` history re-run becomes an identity compare in step 1.
