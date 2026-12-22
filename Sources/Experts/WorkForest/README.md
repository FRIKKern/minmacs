# WorkForest

Git worktrees on the shared core, issue #24. WorkForest lists every worktree, says whether it is merged and what removing it frees, and removes what nobody needs, in a way that can be undone. It reads worktrees from Core's repo index in `MMFacts.worktrees`, git facts from `-[MMFacts gitFor:]`, disk facts from Know's `MMTreeDisk`, processes and their folders from the Senses sample, and sessions from Know. Reviews go through the Core broker, and removals through `MMRunAction` and `MMUndo`. It never samples, scans, runs git or asks the model on its own.

| File | What it holds | Ported from WorkForest 0.1 |
|---|---|---|
| `MMWFTree.h/.m` | The tree model, its words, the work keeps, and the menu, card, badge and accessibility state as specs. Pure, so `tools/render.m` draws it from fixture trees | `WFTree` in `Trees.h`, `WFWorkKeeps`, `WFCategory` and the words in `Forest.m`, the menu and card in `main.m` |
| `MMWorkForest.h/.m` | The `MMExpert`: trees and findings from the facts, the mode keeps, the remove action, the rules, the review request, WorkForest 0.1's records, the menu view and the app's watchers | `WFMustKeep`, `WFPlan`, `WFCandidates` and `WFRemove` in `Forest.m`, the prompts and facts in `Review.m`, `watchEvents` and `decide` in `main.m` |
| `MMWFCLI.m` | The verbs | `RunCLI` in `main.m` |
| `MMWFExplain.m` | `trees explain` and a worktree's JSON, with the pull request MMPulls kept, in words: never gh | `explain` in `RunCLI` |

## Findings

One finding per checkout, kind `worktree`, id `workforest:worktree:<path>`. The stable key is the path, as the kernel names it. The instance key is HEAD. A main checkout is a finding with no proposal, so a server in it can link to it. Every linked worktree proposes Remove Worktree. Its reversibility is `MMReversibleBundle` when HEAD is on no remote, so decision 7 holds: Proactive keeps it, and Eager removes it only after a git bundle. Otherwise it is `MMReversibleRestart`, since the undo record recreates it at its commit. `MMReversibility` has no value of its own for that.

The fingerprint holds HEAD, the merge state, the upstream, the dirty, untracked and unpushed counts, whether HEAD is on a remote, whether anything runs inside, the session's age bucket, the quiet bucket, protected and locked. The finding's facts are the whole tree as JSON, for `--json`, the menu and the review.

`inputDigestFrom:` digests what the trees are built from, issue #52: the identity of each worktree, its git facts and each session, which Know replaces when they change; a stat of each checkout folder, which says whether it is there and whether its disk walk is stale; `-[MMTreeDisk generation]`, which moves with every walk that found new facts, issue #352; the protected branches; and the name and folder of each process of this user whose folder lies in a checkout, each pair once. A session's last write counts only by the `MMAgoStep` of its age, which moves exactly when the words for it can, and a session's folder is resolved with realpath at most once a minute. When it matches, the graph hands back the last findings, and plans on that snapshot read them as built from its facts, so nothing walks again. The quiet time and the day of recent work move at the next heartbeat build, at most 30 seconds later.

## Keeps

- **Every mode, on fresh facts.** The main checkout, a missing folder, a worktree Cursor or Conductor made (decision 6), a protected branch, a lock, git facts not known yet, uncommitted or untracked files, commits on no remote that are not merged, a detached HEAD with commits no branch holds, a process inside, an agent session that works in it now or was active in the last day, a file change in the last day, files not walked yet, and a worktree made in the last day. HEAD that moved since the plan cannot be verified, so it stays.
- **Every mode and Clean Up, on fresh facts too.** Not merged, and its remote branch could not be read, as with a config line that a git later than MinMacs's own refuses (issue #126). A detached HEAD tracks no branch, but the same config decides whether that git can answer, so it stays as well. Clean Up from the menu, a link or `trees clean-up`, with `--merged` or not, checks this again right before each removal. Only Remove on that very worktree, or `trees remove <path>`, may take it.
- **Core's keeps.** No review, a failed or old review, a changed fingerprint, a timed keep and the `protect` list in `workforest/rules.json`.
- **The review.** Worked on after the review.
- **Proactive.** Not merged with the remote branch still there, or quiet for less than a week. A judged keep with evidence stays in every mode.
- **Manual.** Remove from the CLI or the menu runs the work keeps and Core's keeps, with no review needed. `trees clean-up --merged` is that remove for every merged worktree that passes those keeps, issue #88. With no review, plain `clean-up` says how many there are.

`WORKFOREST_RECENT_HOURS` and `WORKFOREST_PROACTIVE_HOURS` change the day and the week, and `WORKFOREST_BATCH` the review's batch size, for tests. The two hour switches are read only in a test build (`-DMM_TESTS`) with `MINMACS_HOME` set, so the shipped app's keeps never depend on its environment (issue #132); `WORKFOREST_BATCH` is read only when `MINMACS_HOME` is set.

## Removing and restoring

`MMRunAction` checks the action again, reads fresh facts, writes the undo record, then the action:

0. `MMRemovalDecide` answers for the worktree and for its ignored files, on git facts read now, and both answers go into the record's `removal`. git removes the folder and is the way back for what it holds. Both answers keep a way back, and the worktree's why says whether git alone can give it back.
1. `-[MMUndo bundle:]` counts the commits on no remote itself and takes a git bundle when there are any, in every choice. No bundle, no removal.
2. `MMWorktreeRemove` moves the checkout aside, guards its directories against new entries and checks the saved commit again. Recovery holds hard links to tracked regular files and to the ignored regular files, including a `.env` and any sensitive files found in caches, so a write through a descriptor opened before the removal is kept, issue #305. An ignored symlink is saved as a link. When the checkout and recovery folder are on different volumes, the kernel refuses the links, the ignored files are copied, and Git removes the checkout in place after the commit is checked again. If MinMacs stops while Git removes the checkout, the next start sets the surviving Git admin folder aside as `<git common dir>/.minmacs-interrupted-<rid>`, and `minmacs removal --waiting` lists it, read only, until the person deletes it.
3. `git worktree remove` runs without `--force`. The shared branch and its reflog stay. If Git refuses a staged removal, MinMacs puts the checkout back. Startup settles interrupted moves from the undo record.

`-[MMUndo restore:]` recreates the worktree detached at the recorded commit, using the bundle when the repo lost it. It restores the retained tracked files and copies back the saved ignored files without writing over anything. The retained links follow the same lifetime as the ignored-file recovery folders and bundles. WorkForest 0.1's `removed.json` is imported into the undo log once per record, with its saved files left where 0.1 put them, so `restore <0.1 id>` still works. The 0.1 files are never changed.

## Wrap Up

A merged worktree whose agent sessions ended gets Wrap Up… on its card, after Open in Terminal, when every part passes its keeps. The gray tail is the servers it stops and what it frees. WorkForest owns two of its parts: untracked config files such as `.env.local` go to the Trash, and the worktree goes the way Remove takes it. Its keeps are Remove's work keeps on the tree read again, with three changes: the processes the server and helper parts end do not count, the day of quiet after the last change and the last session is waived, and untracked files are the config part's, which refuses any file that is not a config file. Recently Removed restores a worktree that went in a Wrap Up together with the rest of it. `Sources/Core/README.md` describes the run and the record.

## What the review gets

The routine schema in WorkForest's words: `active`, `stale` and `unsure`. Per worktree: repo, folder, branch, locked, detached, protected, who made it, the default branch, dirty, untracked, stashes, unpushed, commits not in the default branch, merged, upstream, whether HEAD is on a remote, the last commit's age, created, newest file and quiet days, disk, freed and cache sizes, the file count, process names, LocoHost's servers inside, and the agent session's agent, title, ages and whether it works now. No file contents, no `.env`, no first prompt, no transcript path and no environment. Core's `MMCompactFacts` redacts and clips every string again.

Two rules decide before the model: `workforest.holds-work` keeps a worktree with uncommitted work, commits on no remote, a process inside or a working session, and `workforest.locked-or-protected` keeps a locked one or a protected branch. Eager's judge gets WorkForest's own judge prompt.

## Servers inside

A worktree's card lists the servers LocoHost finds inside it, such as ":3000 Vite, in use", up to three. Each is a link row that opens LocoHost's card of that server. Last work, then Disk, give way when the five facts are full. The links come from the snapshot's LocoHost findings, with no spawn.

## Verbs

`trees` and its other name `worktrees`, registered through `MMExpert`: `list [--all]`, `explain <path>`, `review [--model] [--mode] [--fresh] [--path]`, `plan [--mode] [--path]`, `auto [--mode] [--path] [--review]`, `clean-up [--merged] [--path] [--yes]`, `remove <path> --yes`, `restore <id|path>`, `removed`, `keep <path> [--days n] [--off]`, `protect <path> [--off]`, `prune <path>`, `rules` and `prs on|off`. Every command takes `--json` and `--dry-run`. A command that changes things needs the app, unless it is given `--dry-run`. That holds for `keep` and `protect` too, since a keep and the protect list change what the modes may remove. The verb is registered with `mutates:NO` because `list`, `explain` and the other reads run anywhere, so each changing command calls `needsApp` itself. `--fresh` sends every worktree to the model past the fingerprint cache.

WorkForest 0.1's syntax works under the `workforest` name through the shim in `Sources/CLI/MMCLI.m`: `list`, `explain`, `review`, `summary`, `auto`, `clean-up`, `remove`, `restore`, `removed`, `keep`, `prune`, `rules` and `fetch` become `trees` commands, and `mode` becomes Core's `mode workforest`. `openURL:` handles `workforest://review`, `clean-up` and `rescan`.

## In the app

`main.m` registers `MMWorkForestExpert.shared` through `MMBuiltInExpertClasses`. In the app the git facts come from Core's repo index through `MMFacts`. A cold `minmacs trees list` walks the roots and reads the facts through the same index, in `MMColdFacts` in `Sources/CLI`. `test/workforest.sh` uses that cold source on its fixture repos, with no git facts handed over by hand. After the first findings, WorkForest observes snapshots on main. The watch reads the mode and `workforest.reviewMinutes` from the view `prepareFor:` made, so main reads no pref, and a snapshot with nothing prepared wakes nothing. Wrap Up's plan is made on the act queue, and main only asks the person. A review wakes every two hours by default, `workforest.reviewMinutes`, and for a new worktree, a worktree whose quiet time passes a week, a month or three months, and low disk, at most every 30 minutes. After a new review the mode's plan runs through `MMRunAction` on `no.guerrilla.minmacs.workforest.act`, and one `MMNotify` says what went. A finished background disk walk asks the graph for a rebuild.

## Left open

- `MMGitFacts` reads the last commit's subject, in the same git run as its time, and the tree carries it as `subject` for the window's story and `--json`. It is not in the review's facts, so it is not sent. WorkForest 0.1's check that a secret in the subject is redacted is run on the session title instead.
- The disk walk of `MMTreeDisk` runs in process on `no.guerrilla.minmacs.core.disk`, with an autorelease pool per walk. It belongs in the worker of P4, next to `sizeTrees:`.
- Process folders come from `-[MMSample cwdOf:]` for every process of the person's uid on each rebuild. A rebuild with a thousand processes reads a thousand folders.
- On a snapshot made by hand, with nothing prepared, `viewFor:` on main reads the undo log, the keeps and the rules, as LocoHost's does. It leaves out the Wrap Up tails and the server links, which only `prepareFor:` on the graph queue makes.
- Sessions that only named a worktree in a parent folder's log, WorkForest 0.1's "a session named this folder", are not matched. Know's session index matches by working folder only.
- `fetch` is gone: MinMacs never fetches. The merged pull request check through `gh` is gone too. What `gh` is still asked is a worktree's pull request for the window's story, on demand only, by `MMPulls` in `Sources/Core/Know`, which the window's controller asks and nothing in WorkForest does. `trees prs on|off` sets whether it may, and `trees explain <path> --json` shows the last answer as `pullRequest`.

## Investigate, issue #35

The card of every worktree that is on disk offers "Investigate…" after its main actions, so it often sits under More. The view carries each finding's last run from `MMInvestigations`, read from memory, and the card's note shows its answer. The action goes to `-[MMInvestigations ask:snapshot:confirm:failed:]`, which shows the cost and the model before anything runs. `Sources/Core/README.md` says how the run is scoped.
