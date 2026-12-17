# Bench

Issues #23, #51, #52, #53, #54 and #55. docs/2.0/MEASUREMENTS.md has the method and the numbers of #23 and #51, and docs/2.0/BENCH.md those of the idle tick, the menus, startup and the watchdog.

| File | What it does |
|---|---|
| `bench.m` | `idle`, `menus`, `hangs`, `startup`, `scale`, `history`, `apps`, `seed` and `rest`. Each prints one JSON object. `_walk` is the worker child. `seed` writes an undo log of about 400 records into the home, and with `--scan` the clutter scan the app reads at launch. |
| `bench-rest.m` | `rest`: what the rest of the memory by category costs, `Core/MMRest.h`, on this Mac's real process table, cold and warm, and the details of the biggest category. `bench.m` includes it; it is not built on its own. |
| `build.sh` | Builds the fixture binary with `-DMM_TESTS` from every `.m` under `Sources` except `main.m`, at -O2, eight files at a time. |
| `run.sh` | A full run: idle with the old apps over the same window, menus, startup twice, the watchdog run, the history run, the gate over all of them and `report.md`. |
| `scale.sh` | Issue #54: 300 fixture checkouts, a 20 GB clutter tree, two `scale` launches, the gate and `report.md`. |
| `mount-guard.sh` | Issue #312. Compares 7,200 volume-guard calls over 300 fixture checkouts with and without mount-table caching. Reports table reads and CPU and wall time on a synthetic macOS mount table. |
| `field.sh` | Issue #52: the field's idle. `bench idle` in a fresh APFS clone of a home `fieldfix.py make` wrote, after `bench seed`, while `fieldfix.py run` plays agents at work, with every CLI a fake. `MM_FIELD_LOOKING=1` runs it as while the menu window is open. |
| `fieldfix.py` | Issue #52: `make` writes the field's home, repos with linked worktrees, Claude Code transcripts and scratch folders; `run` plays the agents for a while and stops only the processes it started. |
| `clutterfix.py` | The clutter tree of APFS clones and sparse files. It makes nothing when the volume has under 50 GB free. |
| `gate.py` | Checks a run against `budgets.json`: ok, over, FAIL or skip per budget. Each result is known by its kind. |
| `budgets.json` | The phase 6 budgets of PLAN.md section 9, and today's ceilings. |
| `report.py` | The Markdown tables of one run. |

The bench refuses to run unless `MINMACS_HOME`, `MINMACS_CLAUDE`, `MINMACS_CODEX`, `MINMACS_CMUX` and `MINMACS_TMUX` are set. `run.sh` and `test/bench.sh` set them to a fresh folder and `/usr/bin/false`. It sets every mode to Idle, reads the old apps with `proc_pid_rusage` and `ps`, and never signals a process.

- `menus` opens each expert's menu through `MMShellMenu`, the app's own path, from a fixture snapshot that the graph queue's prepare step already ran on. Then it hovers each card through its submenu's delegate and draws it.
- `hangs` starts Core and the main-thread watchdog, then opens every expert's menu and hovers every card, each in a pass of main of its own, on fixture snapshots and on Core's live one. It first makes a 120 ms stall on purpose and checks the watchdog names `MMBenchStallOnPurpose` in its stack. A stall is a pass where main held for over 50 ms, with the time it was ready to run and had no CPU taken off; the report lists each stall's CPU and ready time. Stalls in Core's start are listed apart and not gated.
- `startup` runs the app's launch with `MMShellStartHeadless`: no NSStatusItem and no NSApp run loop. Run it twice in one `MINMACS_HOME` for a first and a later launch.

Every expert has a menu fixture in `FixtureSource`. A new expert with none gets the shared fixture facts in `FixtureFacts`. Add a fixture there when that gives it no rows, since `test/bench.sh` wants rows and cards from every linked expert.

Issue #52 added to `bench idle`: the whole process's CPU from one sample to the next (`inWindow.tickCPUms`), what each pass read and carried and its CPU by part (`senses`), each build's CPU by part and by expert, the skipped builds and the reused findings (`graph`), and the pushed signals by kind (`signals`). `run.sh` and `test/bench.sh` set `MINMACS_NO_BACKOFF=1`, so the pass keeps 5 seconds on battery and while the person is away. `MM_BENCH_BACKOFF=1` lets `run.sh` back off as the app does.

Issue #54 added `bench scale`. It runs `MMCoreStart` with every built-in expert over `MINMACS_ROOTS`, which must lie inside `MINMACS_HOME`, and times:
- the launch, from `MMCoreStart` until every checkout has git facts and until a snapshot holds them. With no caches in the home it is the cold scan. A second launch in the same home reads the caches the first saved.
- `--warm N` full walks, as the 10-minute timer runs them, each with every fingerprint read again, and a rebuild after each.
- `--clutter`: two scans of every clutter row under `MINMACS_CLUTTER_ROOT`, sized through the worker.
- `--review N` sends WorkForest's manual review request for N worktrees through the fake CLI, once past the fingerprint cache and once with it. The copies carry no work keeps, since every fixture worktree is new and its rules would keep them all. The bench verifies that Idle disables scheduled reviews for every expert. The manual review uses the fixture's daily budget.
- the Performance tab's model, built 25 times over the snapshot after the warm walks, with the Wrap Up plans of the merged worktrees timed apart.
- `--idle S`: waits for the worker child to close, then a quiet window of S seconds. 0 skips it.

`./test.sh bench` uses 1 MiB of payload per APFS clone and keeps the scale fixture's checkout, file and
clone counts. It measures the full bench directory with `du -sk`, which counts shared clone blocks for
each file. The section checks usage after the build, after generating the scale fixture, and at the end
of the section. It fails above 2 GiB (2,048 MiB), so a fixture regression shows up in CI.
The harness removes the run data at the end of the section or on cancellation. The built binary and
objects are available to the soak section until the harness exits.

For the original 20 GB clutter tree, run locally with
`MM_BENCH_LARGE_CLUTTER=1 MM_BENCH_DISK_BUDGET_MIB=24576 ./test.sh bench`.
The same sizing checks run at either scale.

A thread reads this process's footprint and the worker child's footprint and lifetime peak every 20 ms, per phase. The worker child is a child of the bench that runs the bench's own binary as `_walk`.

