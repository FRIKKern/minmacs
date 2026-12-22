# Store

The support folder, the prefs domain, rules files, state files, the SQLite log and the migration from the five old apps. Issues #19 and #37. The headers are `MMStore.h`, `MMLog.h`, `MMGains.h` and `MMMigrate.h`.

| File | What it holds | Ported from |
|---|---|---|
| `MMStore.m` | `MMSupportDir`, `MMExpertDir`, prefs on `no.guerrilla.minmacs`, `MMStateFile`, `MMRules` | LocoHost `LHSupportDir` and `SaveActivity`, WorkForest `WFRules`, MinMacs 1.2 `Match` |
| `MMLog.m` | The append-only log in `minmacs.sqlite`, and trend points | Noo-Noo `audit.go`, in SQLite per decision 5 |
| `MMGains.m` | The kept log of what came back, table `gains` in `minmacs.sqlite`, for designs 100 to 103 | New code |
| `MMMigrate.m` | `MMLegacyPlan`, `MMImportLegacy` and `MMMigrateFollowUp` | The file and pref shapes of LocoHost, WorkForest, Insomnia, Noo-Noo and MinMacs 1.2 |

## Where things live

- The support folder is `~/Library/Application Support/MinMacs`, or `$MINMACS_HOME`. Each expert has a folder in it, such as `locohost/`.
- Prefs go to `no.guerrilla.minmacs` through CFPreferences. With `MINMACS_HOME` set they go to `$MINMACS_HOME/Preferences/no.guerrilla.minmacs.plist`, read and written as a file under an flock and never through CFPreferences, so a test never writes the person's prefs. A test process, one built with `MM_TESTS` or one with `MINMACS_PREFS_TRIPWIRE` set, which test.sh exports, never writes the real domain even when it loses `MINMACS_HOME`: `MMSetPref` appends its pid, name and key to the tripwire file and exits 70 first, `MMRealPrefsRefused`. test.sh fails any section that leaves a line there.
- Keys carry the expert, such as `locohost.mode`. `review.model` and `core.oneIcon` belong to the Settings window. An icon's shown state is AppKit's own key, `NSStatusItem Visible minmacs.<expert>`.
- `rules.json` keeps each named list at the top level. `_defaults` lists every default it ever added, so a default the person removed is not added again.
- The log is one table of rows. Triggers refuse `UPDATE` and `DELETE`. A new state of a record is a new row with the same `rid`. Trend points sit in their own table, one per bucket.
- Its tables, the `tbl` of a row: `undo`, Act's records; `review` and `usage`, the review broker's; `investigate`; `legacy`, the migration's; `setting`, `keep`, `ask`, `quiet`, `run`, `notice`, `pace` and `purge`.
- `setting` holds one row per setting that changed, `{key, old, new, by}`, written only through `MMLogSetting`, and `MMSetSetting` and `MMSetMode` call it. `by` says who: `window`, `settings` for the Settings window of before, `cli`, `welcome`, `unattended` for the welcome skipped while unattended, `timer` for Keep Awake that ran for its set time, `migration`, or `outside` for a change MinMacs did not make, such as `defaults write`. At each start, before it writes a setting itself, Core compares each key's newest row with the pref as it stands, `MMLogSettingsChangedOutside`, and a difference is a row by `outside` (#153). `core.login` and `insomnia.*` are not compared, and a key the log never named has nothing to compare. A change to the value it already holds writes nothing. Keys: `<expert>.mode`, `review.model`, `core.login` for the login item, which no pref holds, `core.welcomed`, `core.unattended` from `minmacs unattended`, `ask.claude` and `workforest.pullRequests`. The keep-awake switches write undo records of kind `setting` and `lid` through `MMRunAction`, so they write no setting row, except the end of a Keep Awake for a set time, `insomnia.awake` by `timer`.
- `keep` holds one row per keep given or ended, `{key, name, until, by}`, written by `+[MMKeep keep:expert:until:by:name:]`. `by` is `manual`, from a menu, `window`, from the button of an answer of Ask MinMacs, or `cli`, the words `MMRunAction` takes.
- `ask` holds one row per ask of Ask MinMacs, `{question, kind, answer, answeredBy, by}`, with `tokens` and `model` when Claude was asked, written by `MMAskLog` in `Sources/Shell/MMAsk.h`. `answeredBy` is `rules` for tier 0, which asks no model, or `claude` for tier 1. docs/PRIVACY.md "Ask MinMacs" says what an ask that goes to Claude sends.
- `quiet` holds one row per quiet hold that ended, `{holdRid, pid, process, reason, since, until, how, by}`, written by `Store/MMQuiet.m`. `how` is `released`, `exited`, or `gone` for a hold whose process ended while no MinMacs kept it, with `until` null. The hold's start is its undo record of kind `quiet`, `holdRid`, which `MMRunAction` writes first. The rows have rids of their own, so `-[MMLog history:]` of the undo record holds only undo rows. The log shows one entry per hold, from its start to its end.
- `run` holds one row per Fix Everything run and per automatic mode pass that planned anything, `{what, by, planned, done, skipped, gains}`, written only through `MMLogRun`. `what` is `fix-everything` or the expert whose pass it was, `by` the words `MMRunAction` took: `manual` for Fix Everything, the mode's name for a pass. `planned` and `done` count things, a Wrap Up as one. Each skip is `{subject, why, as}`, where `as` is `asks` for an agent that asks the person, `press` for a fix that waits for its own press, `kept`, `blocked`, `failed` or `stopped`. `gains` is `{memory, disk}`, two numbers. `MMFixRunner` writes it as a run ends, and LocoHost, WorkForest and Noo-Noo after their mode's pass. The log shows each as one entry, and `minmacs log --json` gives the skips.
- `pace` holds one row per cleanup run the disk's pace started, `{why, level, fillBytesPerHour, hoursToLimit, freeBytes, intervalSeconds, deeper, trashWindowSeconds}`, written by `Core/MMPace.m`. `why` is the line "rate 4.2 GiB/h, time to full 3.5 h". The pace's points are the series `core.disk.free.recent`, one per 5 minutes for 12 hours. In the release app, which runs no graph, the pace measures the free space itself and also writes the hourly `core.disk.free`. It writes no row there. A log that did not open is opened again by the pace, `-[MMLog reopen]`, after 1, 2, 4 minutes and so on, at least once an hour.
- `purge` holds one row per pass of `Act/MMTrashPurge.m` that deleted or skipped anything: what went, `{rid, from, to, bytes, movedAt}`, and what was skipped with why.
- `notice` holds one row per failure that wants a person to know, `{expert, title, text}`, written only through `MMNotice` in `Sources/Core/Act/MMNotice.h`, with at most one notification beside it. `expert` is `core` when none was given.
- Neither row is written on main in the app: from main, `MMLogSetting` and the keep go through `MMLogWhenOpen` to the log's own queue. `MMLogMainThreadWrites` counts rows written on main while `MMLogOpenOffMain` holds, and `test/log.sh` holds the window to zero.
- `-[MMLog rows:before:limit:]` reads the newest rows of some tables before a row, one range read of the index `rows_tbl` per table. What it costs does not grow with the log, unlike `-latest:`, which groups a whole table. The menu window's log and `minmacs log` read through it, a page at a time.
- `-latest:expert:...` with an expert reads down the index `rows_expert`, (tbl, expert, row): a row of the expert that no later row of its rid in the table follows, newest first, so a bounded read stops at its bound instead of grouping the whole table, issue #52. Without an expert it groups the table as before. `MMLogTableStamp(table)` moves only when a row is added to that table: while `MMLogStamp()` stands it is two stats, else one read of `rows_tbl` for the table's newest row.
- Opening the log may wait up to 15 seconds for another process's lock: the 5-second busy timeout, then 10 seconds of retries. So `MMCoreStart` calls `MMLogOpenOffMain` first. From then on `+[MMLog shared]` on main never opens the log: it returns the log once the `core.log.open` queue has opened it, and nil before. `MMLogMainThreadOpens` counts opens on main, and `test/fixes.sh` holds the app to zero. A CLI run never calls `MMLogOpenOffMain`, so its main thread opens the log as before. The legacy import hands its rows to that queue through `MMLogWhenOpen` and marks a source done after its rows are in.
- `MMRemoveStaleFiles` removes what an older build wrote and nothing reads. Today that is `repos.eventid`, the one event id of the first repo watch. Each root's stream keeps `repos.<hash>.eventid` now. `MMCoreStart` runs it once, on `core.store`, and it removes only a plain file of that name.

## What came back

`MMGains` keeps one row per finished action in the table `gains` of `minmacs.sqlite`, for 30 days. Act writes it in `MMRunAction` through `MMGainsRecordAction` in `Act/MMGainsAct.m`, and `-[MMUndo restore:]` marks it undone. `minmacs gains [--days N] [--json]` reads it.

- Memory back is the footprint of the process trees a stop or a quit ended, read from the fresh sample right before it ran, with a pid counted once. Other actions end no process and give no memory back.
- Disk back is what MMSizer said deleting frees. A move to the Trash waits as "in the Trash" and counts only once every item it moved is gone from the Trash. An item at its old path again with the inode it had in the Trash was put back by hand and never counts. Each read settles the waiting rows.
- A thing whose size nobody measured has no number, issue #83: a worktree removed before its first size walk ended. Act reads the size before the action runs, `MMGainsDiskBefore`: the finding's own, or for a finding that is `unmeasured` the last walk `MMTreeDisk` keeps, which WorkForest's policy takes on fresh facts right before a removal. With none, the row is written with `MMGainDiskNotMeasured`, kept as -1 in the column `disk`, and reads `diskMeasured` NO. `--json` gives such a row `measured: false` and null for its disk number. A sum it would be in holds the measured rows alone and says `diskBackPartial` or `diskInTrashPartial`, and the text prints the menu window's words, "or more" and "not measured yet".
- Memory and disk are two numbers and are never summed.
- The kind is server, app, tab, helper, cache or worktree. A Wrap Up's parts are kind workstream, each with its own kind in `part`, and count as one action. Who did it is you for a menu or the CLI, auto for a mode or an expert's own rule, and run for a part of a Wrap Up.
- A failed action, the lid override, a keep-awake hold, a setting and the migration's own moves write nothing.
- The table is not append-only, unlike the log's rows. Rows older than 30 days are deleted on each write and read. Opening an older `minmacs.sqlite` adds the table and `gains_schema` with version 1, and leaves the log's tables as they are.

## The migration

`MMImportLegacy` reads, and never writes, what the old apps leave. Every read goes through the home folder it is given, so a test points it at a copy. For the person's own home a prefs domain is read through CFPreferences, and for any other home from its plist file. Noo-Noo's `store.db` is opened read-only and immutable, so SQLite writes no journal next to it.

| Old | New |
|---|---|
| `locohost.*` prefs | the same keys, and `locohost.model` becomes `review.model` |
| `workforest.*` prefs | the same keys, and `workforest.model` becomes `review.model`. `fetch`, `checkPRs` and the CLI paths are gone |
| `insomnia.*` prefs of `no.guerrilla.insomnia` | the same keys. The debug prefs, the guard clocks and the update check stay out |
| `minmacs.*` prefs of 1.2 | the same keys. 1.2 used the same domain, so on the person's own Mac they are already in place |
| `NSStatusItem Visible Item-0` of each app, Noo-Noo's in `io.noo-noo.app` | `NSStatusItem Visible minmacs.<expert>`, so a hidden icon stays hidden |
| LocoHost `rules.json` | `locohost/rules.json`, with `protect.names` and the other nested lists as flat names |
| LocoHost `activity.json` and `keep.json` | `locohost/activity.json` and `locohost/kept.json` |
| LocoHost `closed.json` | one `undo` row per stopped server in state `done`, with its restart command |
| LocoHost and WorkForest `review.json` | one `review` row each |
| WorkForest `rules.json` | `workforest/rules.json`. `protect.paths` becomes `protect`, `ignore.paths` becomes `ignore`, and the roots join `core/rules.json` |
| WorkForest `removed.json` | one `undo` row per removal, which restore takes back at its commit with the files 0.1 saved, left where 0.1 put them. `workforest/legacy-removed.json` maps 0.1's id to the rid, the map the expert's own import keeps, so each record comes in once |
| Noo-Noo `config.toml` | `noonoo/legacy-config.json`, the whole file. `auto_clean.enabled` off makes `noonoo.mode` idle, on with the risk acknowledged makes it proactive. The scan and worktree roots join `core/rules.json` |
| Noo-Noo `store.db` | the last 500 `actions` and `auto_clean_events` as `legacy` rows. Noo-Noo deleted for good, so they are history and never undo rows. The import reads it in its `MMLogWhenOpen` work, off main in the app |
| MinMacs 1.2 `rules.json` | `minmacs/rules.json`, wildcards kept |
| `minmacs.closedBundleIDs` and `minmacs.closedTabs` | one `undo` row per app to relaunch, with its tabs outside Safari |

An imported `undo` row's body has the shape `MMUndoRecord` in Act reads: `rid`, `state`, `kind`, `by`, `at` and `payload`. A stop keeps its command in `payload.restart.command`, an app keeps its bundle id and tabs in `payload.relaunch`, and a removed worktree keeps `payload.worktree` and `payload.recovery`. The old record stays in `payload.legacy`.

Each source is imported once, and the `core.migrated` pref records when. A source marked before is not read again. A 2.0 file that already exists is left as it is.

## The follow-up

`MMMigrateFollowUp` runs once after the import, off main. The shell starts it 20 seconds after launch on `no.guerrilla.minmacs.core.migrate`, only when `MMMigrateWanted` says so: never under `MINMACS_HOME` or `MM_TESTS`, and never headless. Each part is recorded in `core.migrated` when it is done, so a second launch runs nothing. The app runs it as `MMMigrateFollowUpUnasked`, D3: it asks nobody, and since every part keeps a way back each question is answered yes.

- **The lid.** When the old Insomnia had `insomnia.lid` on and the override is still live, it goes off once, through `MMRunAction` and `MMLidOverride`, with an undo record of kind `lid` by `guard`. An override another tool set stays. While Insomnia.app runs it owns the override, and a refused write tries again at the next launch. While the 2.0 pref `insomnia.lid` is on, which the import carries over, the Insomnia expert owns the override: it may want it on with the lid shut and an agent at work, and it clears it itself when nothing does. Then the part is done with no write. Insomnia's sudoers rule is never touched.
- **Noo-Noo's LaunchAgent.** `~/Library/LaunchAgents/io.noo-noo.d.plist`, with its state from `+[SMAppService statusForLegacyURL:]`. One question, answered yes by the app. Then `launchctl bootout` stops it, as Noo-Noo's own uninstall does, and the plist goes to the Trash with an undo record that puts it back.
- **The old apps.** LocoHost, WorkForest, Insomnia and Noo-Noo in `~/Applications` and `/Applications`, each checked by its bundle id. One question names them, answered yes by the app. Then each is quit when it runs and goes to the Trash, each with its own undo record by `migration`. `minmacs restore <rid>` puts one back. What failed is one notice in the log, `MMNotice`, with no alert.

With `MINMACS_HOME` set, launchctl runs only through `MINMACS_LAUNCHCTL_CMD` and the lid commands only through `MINMACS_INSOMNIA_CMD`. Under `MM_TESTS`, `MMUseNooNooAgentStatus` and `MMUseLegacyRunningApps` stand in for ServiceManagement and the running apps.

`test/store.sh` runs the import on the fixtures in `test/store/legacy`. `test/migrate.sh` runs the import, every restore and the follow-up on copies in `test/migrate/legacy` and fixtures it makes, inside a sandbox that refuses to read or write the real old apps' files.
