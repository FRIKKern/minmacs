# Noo-Noo

Developer clutter on the shared core, issues #28, #29 and #30. Noo-Noo lists caches, build output and leftovers from agents and tools, says who owns each and what deleting it frees, and cleans finished projects first. It reads `MMFacts.clutter`, the worktrees, their git facts and the sessions. It never samples, scans or asks the model on its own.

| File | What it holds | Ported from Noo-Noo 0.7 |
|---|---|---|
| `MMNNMenu.h/.m` | The menu, the cards and the growth line as specs, from a plain view. Pure, so `tools/render.m` draws it from fixture rows | `menubar/menu.go`, `heuristics/cache_velocity.go` |
| `MMNooNoo.h`, `MMNooNooExpert.m` | The `MMExpert`: findings, owner state, the policy, the rule, actions, the review request, the menu view, the mode after a review, and the verbs | `modules/dev`, `modules/caches`, `leaks/module.go`, `cli/*_cmd.go` |

## What Core holds for it

- **The catalog.** `registry/clutter/*.json`, one row per kind: the 52 rows of `docs/2.0/research/D-clutter.md`, plus `agent-trial`, `tmp-gocache`, `cocoapods-pods`, `python-pycache`, `minmacs-recovery`, `postgres-data` and `sparkle-downloads`. `registry/clutter-schema.json` describes a row, and `test/noonoo/validate_clutter.py` checks each one. build.sh ships them in `Resources/registry/clutter`.
- **Know, `Core/Know/MMClutter.{h,m}`.** It loads the rows, expands `~`, `${cache:<tool>}`, `${claude}`, `${codex}` and `${support}` from env vars and the documented defaults, never by running a tool, and finds the items:
  - Build rows look inside the repo index's checkouts for their folder names, pruned at the first match, with a manifest beside them.
  - Leak rows carry NN's signatures: `agent-scratch` (session alive by `--session-id`, its transcript in the last 30 minutes, or Know's session index), `aged`, `open`, and `family` (5 or more siblings whose names differ only in a random suffix or, after a separator, a port number of 4 or 5 digits, never `com.apple.`).
  - A family is judged member by member, `-[MMClutterCatalog judgeFamily:open:now:]`, since something that keeps making members, such as clang with two `-arch` flags, would keep the whole family "written 3 minutes ago" forever. A member is a leftover when it passes the walls, its tree reads and holds no socket or pipe, it is older than its quiet period and no process has it as cwd, executable or open file. The quiet period is the row's `family.emptyMinAge` for an empty folder, 1 hour for `tmpdir-families`, and the row's `minAge`, 12 hours, for anything else. The leftovers are `MMClutterItem.leftovers`, and only they are sized and acted on. The item is free when there is one, and its why gives the split, such as "412 old and empty, 1 in use".
  - A scan or an inspect is one pass, `WithScanMemoProjects`: the checkouts, the walls' folders, each folder's real path, each row's never patterns above a folder, each path's row and each string's file system form are read once for the pass, not once for each member. A scan of 45,000 members in a fixture TMPDIR, with 40 checkouts, took 26 to 32 seconds and 2.8 GB before, and 5 to 6 seconds and 125 MB after.
  - `sparkle-downloads` lists each update download under `~/Library/Caches/<bundle id>/org.sparkle-project.Sparkle/PersistentDownloads` as a leftover once its newest file is 3 days old. It works for any app, and inside a cache folder that another row names whole, where the outer row then counts only the rest.
  - Nothing held open: `MMOpenUnder` reads each process's cwd, executable and open files through libproc, the in-process form of NN's `lsof +D`.
  - Whether git tracks a `dist` or `build` folder comes from `git ls-files` through `MMGit`, so the git is `MMGitPath`'s and the child runs through `MMRun`. It runs on `no.guerrilla.minmacs.core.clutter.git`, and only actions and verbs ask.
  - Owners come from back-links: DerivedData `WorkspacePath`, Playwright `.links`, simulator `lastBootedAt`, the session id, or the checkout that holds a build folder.
  - Sizes come from `MMSizer quick`, through the worker in the app. The Trash keeps its measured bytes when a subfolder cannot be read. If access to the Trash root is denied, its size is unavailable and its details explain Full Disk Access.
  - For a running local PostgreSQL cluster with default tablespaces, a read-only socket query identifies `barkpark_test_*` and `bench` databases with zero connections. MinMacs lists each with its allocated size when its newest file modification is over a day old. The data folder's size excludes these separately reported bytes.
  - Scans run on `no.guerrilla.minmacs.core.clutter`. The catalog checks for due rows every 5 minutes. Rows follow their `every` setting, with a 10-minute retry interval when access to the Trash was denied. The last items persist in `core/clutter.json`, and `MMCore.m`'s fact source only reads them. With no app running, the CLI's cold facts in `Sources/CLI/MMCLI.m` read the same items and give the catalog the repo index's checkouts, so `clutter check`, `clutter scan`, `status` and `performance` see build folders and the last scan as the app does (issue #85). A cold `clutter scan` sizes every build folder in process, which takes minutes on a Mac with many checkouts.
- **The walls, `-[MMClutterCatalog whyNot:kind:]`.** Only a path a listed row names may be acted on. Always refused: `/System`, `/Library`, `/usr`, `/bin`, `/sbin`, `/private/etc`, `/Applications`, `/opt`, `/dev`, `/Volumes`, ignoring case; the home folder, its parents, its first level and the shared folders under `~/Library`; the support folder and the test home; a symlink; another user's path; anything a row's `never` protects or a folder that holds one; a report or data row; a `dist` or `build` folder git tracks.
- **Act, `Core/Act/MMClutterAct.{h,m}`.** `MMClutterAction` runs through `MMRunAction`. Recheck reads the item again from disk and puts every path through the walls.
  - Cache, build and leak rows go to the Trash through `MMRemovalApply`, where undo moves them back, `node_modules` too: `MMRemovalDecide` always keeps a way back. The record's `removal` holds the choice, `trash`, that nothing was deleted, and why.
  - A family's leftovers go through `MMRemovalApplyHeld` as one folder in the Trash, such as "MMUndo (412 old folders, MinMacs 2026-11-24 15.30)": a new empty folder beside them goes to the Trash through MinMacs's own Trash list like any item, and each member follows it there with one rename that replaces nothing. One record per family action. Its `held` names the folder and each member by name and inode before the first one moves. Undo checks the folder as it checks a `trashed` item, moves each member back to its old name, only the very file and never over something, and leaves the folder in the Trash empty. Its audit holds counts, not every member.
  - Tool rows first take an APFS clone of the row's folder into `<noonoo>/recovery/<rid>`, then run the tool's dry run and command through `MMToolCommand`. What the tool removed is listed as the record's recovery files, so undo copies it back. The copy is always taken. The `minmacs-recovery` row sends the copy to the Trash after 7 days.
  - Every record holds an audit of the paths before and after, and the statfs delta.
  - Designs 74 and 75: `MMClutterCommandAction` runs a tool row's own command for good, with no recovery copy, only when the person presses it. Its fresh check: `by` is `manual` or `cli`, the binary is still the executable file `MMClutterToolPath` named, no app in the row's `quitFirst` runs, the item is free and passes the walls. It runs the dry-run form first when the row has one and stops when that fails, then the command, each through `MMRunTask` with a time limit, 120 and 300 seconds. The record, kind `tool`, keeps both outputs and exit statuses, whether a run passed its limit, the size before and after read again with `MMSizer`, and `undo`, why it cannot be undone. `-[MMUndo restore:]` refuses it.
  - `MMClutterFreedFromOutput` reads what a tool's output says it frees, such as Docker's `Total reclaimed space`. `MMClutterLastDryRun` keeps each row's last dry run in `<noonoo>/commands.json`.
- **Trends.** Each scan adds one point a day per row to the log, `noonoo.disk.<row>`. `MMClutterTrendOf` is NN's day bucket and least-squares fit, plus the 7-day ratio of `cache_velocity.go`.

## Findings and order

One finding per item, `noonoo:clutter:<row>:<path>`. Finished projects come first: build output whose worktree is merged, squash-merged, lost its remote branch, is gone, or whose Claude Code session ended. Then leftovers, then caches and build output of active projects, then what stays. Within a section the order is what deleting frees.

Each finding's facts hold `collapse`, the words the menu window uses when three or more items of one row stand as one row there, DESIGN rule 16: the row's own `collapse` object, such as tmpdir-families' "Temp folders left by tools" with group and folder as its nouns, or else the row's title and a noun by how the row finds its items: project, session or folder. The findings, `clutter list` and `clean` keep every item apart.

A tool row's finding holds `command` in its facts: the command line, the button title `MMClutterCommandTitle` gives, such as "Run pnpm store prune, Cannot Be Undone", `undo` false, `askOnly` true, the dry-run form, `quitFirst`, and `lastDryRun` with what it would free. No menu or card shows it yet.

The rule `noonoo.owner-state` decides every finding, so the model is never asked about clutter. Proactive cleans finished projects and leftovers. Eager adds caches. After a new review the app's watch on main takes the mode from the view `prepareFor:` made on the graph queue, so main reads no pref. A tool's own cleanup runs only when the person asks. An agent working in the project keeps its build output in every mode. The agent works in the project when its session's folder is the checkout or inside it. A session started in a folder above the checkout, such as the folder that holds every repo, keeps a checkout only while a process of its tree runs in it, issue #91. A folder that is in no checkout is still kept by a session started above it.

`inputDigestFrom:` digests what the findings are built from, issue #52: the identity of each clutter item and its row, which Know replaces when a scan changed them; of each worktree, in order, what Noo-Noo reads of it, its path in both forms, whether it is the main checkout or missing and who made it, not the object, which the repo index makes anew when it walks the checkout after an edit; the git facts only of a checkout that holds a build folder or a gone owner's item, and of those only whether it is merged and whether its remote branch is gone, so an edit in a worktree with caches alone moves nothing; each session; the checkouts a working session started above them runs a process in; the timed keeps that hold now, with their dates; the mode, the day of watching, `noonoo.growthMinBytes`; and each tool row's last dry run. When it matches, the graph hands back the last findings. Ages such as "last used" move at the next heartbeat build, at most 30 seconds later.

## Menu

The header is what deleting frees, then finished projects, what the Trash holds and the mode. The summary starts with the growth line when a row grows fast: at least `noonoo.growthMinBytes`, 1 GB by default, over the window, and doubling in a week or growing that much a week. Actions: Clean Finished Projects and Clean Leftovers. More holds Undo Last Clean and Scan Now. A card says why the item stays or how it goes and comes back, with the owner as a link row that opens WorkForest's worktree card. The link names the worktree by the repo index's path.

## Verbs

- `clutter [list | show <id|path> | trends | check <path> | scan] [--json] [--dry-run]` reads.
- `clutter list` shows what the Trash holds on its own line. The cleanup total covers items MinMacs can act on.
- `clutter trends` ends with the whole disk, issue #89. Every scan writes the used bytes of the home folder's volume as one point a day, in the series `MMClutterSeries(MMClutterVolumeKind)`. The verb prints the disk's growth a day beside the rows, says how much of it the rows explain and how much grows in folders no row names, and names the swap in use when it is 1 GB or more. `--json` holds them as `volume` and `swapBytes`. It does not say which folder grew.
- `clean <id|path|row> ... | --finished | --leftovers | --undo [rid] [--json] [--dry-run]` changes things, so it runs in the app. A member of a temp family names the family.
- `clean <id|path|row> --command [--dry-run] [--json]` runs the row's own command for good. With `--dry-run` it runs only the dry-run form, in the CLI, and says what it would free. No mode, plan, Tidy or Wrap Up runs it, since `actionFor:step:` never returns it.

`legacyName` is `noo-noo`.

## Checks

`./test.sh noonoo` builds `test/noonoo/tool.m` with Core, the kit, MMArgs and the expert. Its fixtures sit in `$MINMACS_HOME/nn<pid>`: a stand-in for `/` with a home, `/private/tmp` and `$TMPDIR`, a repo with a squash-merged worktree, caches, a simulator Devices folder, agent scratch, temp families, a code-sign clone and transcripts. `test/noonoo/fake-xcrun.sh` stands in for `xcrun simctl delete unavailable`. The tool refuses to run without a clutter root inside `MINMACS_HOME`. The section renders the menu and cards to `build/render/noonoo`.

## Left open

- The test still hands squash-merged facts over by hand. In the app they come from Core's repo index through `MMFacts`.
- The Chrome clone signature checks open files and executables, not NN's launch causality for hard-linked launchers. A clone a live Chrome holds through a hard link stays.
- pnpm's `.modules.yaml` `storeDir` is not read yet, so an unused store layout is not marked.
- Docker, Colima, OrbStack and Homebrew rows only report, since their commands change data in place that a recovery copy cannot bring back. The command action could run their commands once their rows become tool rows, which is a registry change.
- `registry/clutter-schema.json` accepts `quitFirst` on a tool row, but no shipped row uses it yet, so only fixture rows carry it so far.
- The Trash frees nothing until the person empties it. The header says what it holds.
- When a scan is denied access to the Trash, `clutter list --json` reports `trashPermissionDenied: true` and `trashBytes: null`. A readable empty Trash reports zero bytes.
