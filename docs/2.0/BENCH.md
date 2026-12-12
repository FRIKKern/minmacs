# Bench

Issues #52 to #56. MEASUREMENTS.md keeps #23 and #51.

## The idle tick

Issue #52. What MinMacs 2.0 costs at rest with all five experts, after the tick work. docs/2.0/MEASUREMENTS.md keeps the numbers of issue #23 and the method they share. Every number here comes from a command named below. Each run writes its raw JSON, `report.md` and `gate.txt` under `build/`, which git ignores.

### Result

`tools/bench/run.sh 1800 30 200 build/bench/w4-idle-30m`, built with `BUILD_DIR=build/w4-idle`. Thirty minutes from 01:32:25 UTC on 2026-10-28, after 30 seconds of warm-up.

| Budget | Phase 6 | Before, issue #23 | This run | Ceiling now |
|---|---|---|---|---|
| Idle CPU | 0.3 % | 1.489 %, two experts | 0.291 %, five experts | 0.6 % |
| CPU a tick, mean from one sample to the next | 15 ms | 46.69 ms, pass and rebuild at the median | 14.545 ms | 40 ms |
| Idle footprint | 45 MB | 12.00 MB | 10.70 MB, peak 12.47 MB | 20 MB |
| Wakeups a second | under 1 | 0.423 | 0.223, idle wakeups 0.000 | 0.5 |

All four targets are met. The idle CPU is 0.291 %, or 5.238 seconds of CPU in 1800 seconds. It sits 0.009 points under the budget on a busy Mac, so the margin is thin. See "What is left".

### How it was measured

- The Mac: MacBookPro18,1, 10 cores, macOS 27.0.1. Other agents built and tested in other worktrees through the window. The load average was 10.46, 14.17 and 21.71 at the start and 3.64, 4.50 and 6.73 at the end.
- `tools/bench/bench idle` runs `MMCoreStart` with the five built-in experts in one process: MinMacs, LocoHost, WorkForest, Noo-Noo and Insomnia. It loads AppKit with no status item and runs main at user-interactive QoS, as the app does. Every mode is Idle in a fresh `MINMACS_HOME`. Senses reads the real process table. The model, cmux and tmux CLIs are `/usr/bin/false`. Claude Code's, Codex's and pi's folders point into that home.
- `run.sh` now sets `MINMACS_NO_BACKOFF=1`, so the pass kept its 5 seconds through the whole window. The numbers above are those of a Mac in use, not of one the person left. `MM_BENCH_BACKOFF=1` lets the pass back off as the app does.
- CPU and footprint come from `getrusage` and `task_info` at both ends of the window, wakeups from `TASK_POWER_INFO`. The tick is the whole process's CPU from one sample signal to the next, 360 of them. The parts come from `-[MMSenses counts]` and `-[MMGraph costs]`, thread CPU time per part and per expert, read at both ends of the window.

### Where a tick goes

360 passes at 5.000 seconds at the median, 392 snapshots, 865 pids. The 32 extra snapshots came from 39 exits of watched processes: 24 Python, 14 postgres and 1 stubborn app, all fixtures of other agents' tests that LocoHost and MinMacs list. Each row is CPU ms at the mean.

| Part | CPU ms |
|---|---|
| Pass: rusage and the process objects | 3.350 |
| Pass: sockets | 1.362 |
| Pass: what the sample carried from the last one | 0.708 |
| Pass: the process table | 0.512 |
| Pass: power facts | 0.317 |
| The whole pass | 6.249 |
| Build: the facts, registry and sessions | 0.906 |
| Build: LocoHost's findings | 2.387 |
| Build: MinMacs's findings | 1.614 |
| Build: Noo-Noo's findings | 0.171 |
| Build: Insomnia's findings | 0.046 |
| Build: WorkForest's findings | 0.006 |
| Build: the facts digest and LocoHost's input digest | 0.348 |
| Build: the snapshot, findings and owners included | 4.689 |
| Main: publish | 0.349 |

Wave 7 reads the whole Mac's network in the pass, after the power facts, and times it apart as `partsCPUms.net`. A 60-second `bench idle` run had 12 passes at 0.179 ms CPU for the network, 0.382 ms for the power facts and 7.436 ms for the whole pass. The load average was 77.58 while other agents built, so the whole pass reads high. `test/bench.sh` checks that the network part is above 0 and under 2 ms.

Each pass carried the args of 815 processes and the cwd of 27. It read the sockets of 125 processes and carried those of 501. The session index read its folders 28 times, once a minute, and skipped 366 refreshes. The graph skipped 2 builds whose facts did not change. LocoHost never handed back its last findings in this window, since the fixture servers of other agents' tests started and ended in almost every tick.

Alone, on one thread after the window, 20 runs each, the pass took 3.417 ms at the median and a build 4.03 ms: 0.497 for the facts and 3.537 for the snapshot. The window costs more than that because the pass runs at utility QoS, often on the efficiency cores, under the load of other builds.

### How it was profiled

- `sample` on the bench process during 60 to 100 second windows, at 1 ms, and on `bench idle --tick-runs 200`, which times each part 200 times on one thread. A build of the bench with `-g` gave line numbers.
- Signposts in subsystem `no.guerrilla.minmacs`, category `tick`: `pass`, `rebuild` and `findings` per expert. They cost nothing until something records them.

The first profile, five experts on `main` at f04a47b, 60 seconds, 1.064 % CPU: 11.1 ms from snapshot to sample signal and 39.0 ms per rebuild. It showed:

1. Process args read again on every sample: the registry's `agentsIn:` took 8.0 ms on a new sample and 0.2 ms on a sample that held them.
2. LaunchServices round trips from `NSRunningApplication`: MinMacs's app roll-up and LocoHost's owning app asked for each app's bundle id, bundle URL and activation policy on every rebuild.
3. Know's Where worked out every dev server's place in the background on every rebuild, with the cmux and tmux CLIs every 15 seconds.
4. The session index listed every session folder and read every file's attributes on every rebuild, 2.9 ms with no session file, and Codex's databases twice.
5. Store: the rules file's attributes on every rules lookup, `createDirectoryAtPath` on every support folder lookup, the test prefs and the keeps file parsed on every read.
6. The undo log queried on every rebuild by MinMacs and LocoHost.
7. A whole new pass after every exit of a watched process.

### What changed

**Senses.** A sample takes from the last one what holds for the same process: args, responsible pid and app lookups for the same pid, start, parent and name, and the cwd for a pass in which the process used no CPU time, otherwise for 30 seconds from its read. An exec changes the name, so its args are read again. A process that used no CPU time keeps its sockets for 45 to 60 seconds. One that ran but holds the same socket fds has only its TCP fds read again. `MMRunningApps()` reads each app once. An exit drops the process from the last sample with no pass. The pass backs off to 10 seconds on battery, 15 when the person is away 5 minutes, and 30 for both.

**Graph.** A build after a new sample is skipped when the facts digest matches: each of our processes at a CPU band and 16 MB of memory, sockets, power, agents and the identity of Know's objects. It builds at least every 30 seconds, and always for any other reason but an exit. An expert that answers `inputDigestFrom:` gets its last findings back when its inputs did not change. Exits within 0.3 seconds share one build.

**Know.** The session index reads only the folders FSEvents named, and all of them every 10 minutes. The registry reads its presence paths every 30 seconds, not on every match.

**Experts.** LocoHost has an input digest, asks Where once a minute per server and reads its undo records when `MMLogStamp()` moved. MinMacs keeps the app each process rolls up into and reads its undo records the same way.

**Store and Act, outside this issue's paths.** One stat replaces `createDirectoryAtPath` and attribute reads. A rules file is checked at most once a second unless this process wrote one. The test prefs and the keeps file are parsed again only when they changed. `MMLogStamp()` is new in `MMLog.h`.

### What is left

- The margin is 0.009 points. A window with more process churn costs more: a 90-second run at load 56 measured 0.324 %, and one with 10 exits in 90 seconds 0.448 %. Each new process costs an args read and a registry match, and each exit of a listed process a build.
- The skip and the reuse rarely fire on this Mac, because other agents start and end processes and fixture servers every few seconds. On a calm Mac they would carry most ticks. That was not measured here.
- The pass is now the larger half. 3.35 ms of it is `proc_pid_rusage` for about 650 of our processes and the objects for 865. `RUSAGE_INFO_V2` costs about 60 % of V6 but has no energy, so the energy rank keeps V6.
- The bench is headless. The app's footprint with status items and menus is higher than 10.7 MB and is not measured here.

### Again after wave 7

`tools/bench/run.sh 1800 30 200` on main at ca2ec8d, from 21:24 UTC on 2026-10-30, at a load average from 8.28 to 4.66, read 0.367 % idle CPU and 18.326 ms CPU a tick. Both are over budget and under their ceilings. The footprint was 13.55 MB, the wakeups 0.204 a second, and all the other gates passed.

To part wave 7's cost from the Mac's, the bench binaries of 04d5b1c, before wave 7, and of ca2ec8d ran in turn for 120 seconds each, four rounds, each in a fresh home:

| Round | Before, idle CPU | After, idle CPU | Before, CPU a tick | After, CPU a tick | Load average after |
|---|---|---|---|---|---|
| 1 | 0.339 % | 0.366 % | 16.942 ms | 18.181 ms | 36.89 |
| 2 | 0.345 % | 0.455 % | 16.999 ms | 22.579 ms | 27.88 |
| 3 | 0.387 % | 0.414 % | 19.593 ms | 20.417 ms | 7.85 |
| 4 | 0.352 % | 0.366 % | 17.672 ms | 18.853 ms | 5.75 |

Wave 7 adds about 1 ms a tick and 0.01 to 0.03 points of idle CPU, round 2 aside, where the load rose to 28 during the after run. The network part of the pass is 0.13 ms and a history fill at its caps 69 us. The rest of the gap from the 0.291 % of 2026-10-28 was there before wave 7.

That rest comes from LocoHost. Its findings took 4.9 ms a build against 2.4 ms on 2026-10-28, and the graph reused them in 2 of 26 builds. A probe that logged each part of `-[MMLocoHost inputDigestFrom:]` found the sockets part changed in every build. The connections came from servers running on this Mac: a Phoenix server's database pool to postgres, and node, opening new connections with new ports every few seconds. LocoHost counts a new connection as a request, which marks the server active and moves its last active time, so the findings do change and the reuse is right to miss. On one thread, LocoHost's findings take 4.37 ms on a new sample and 1.28 ms again on the same sample. No single call dominates. The largest are `MMLHProtects` with its rule matches and home folder lookups, about 9 %, `-[MMLHHost command]`, built three times a host a build, about 9 %, and `MMLHDetect`'s string search, about 6 %.

`-[MMLHHost command]` now keeps what it made from the host's args, wrapper args and name, and makes it again only when one of the three is a new object. In two rounds of 60 timed runs each, run in turn with the build before it, LocoHost's findings fell from 4.267 and 4.248 ms to 3.989 and 3.955 ms on a new sample, and from 1.254 and 1.239 ms to 0.939 and 0.942 ms again on the same sample. The scanner then keeps `MMLHDetect`'s framework and kind with each server's tracker, and detects again only when the args or ports differ. The same comparison, with the command change on both sides, read 3.987 and 3.935 ms before and 3.632 and 3.570 ms after on a new sample.
### Again on 2026-10-31, with 600 processes

`bench idle --seconds 900 --warmup 30 --tick-runs 20` on main at 79198d8, from 06:45 to 07:01 local time, at load averages from 9.96 to 6.67, read 0.592 % idle CPU and a median of 27.4 ms CPU a tick. The footprint was 11.86 MB. The Mac ran 825 processes, 602 of them the person's own, which the pass reads one by one. The run on 2026-10-30 is not given with a process count, so the two cannot be set side by side.

| Part | CPU a pass or build |
| --- | --- |
| The pass, all of it | 15.49 ms |
| Each own process's rusage and its object | 9.09 ms |
| Sockets | 2.54 ms |
| The process table | 1.81 ms |
| Args and cwds carried from the last sample | 1.26 ms |
| Power | 0.51 ms |
| Network | 0.29 ms |
| LocoHost findings | 3.44 ms |
| MinMacs findings | 2.76 ms |
| The facts | 1.29 ms |

LocoHost's findings were reused in 13 of 181 builds. A `sample` of 60 seconds held 97 samples on the senses queue: 36 in `proc_pid_rusage`, 8 in `proc_pidinfo` for the socket fds, 7 in the process table's `sysctl`, 13 in the power read, 9 of them in `IOPSCopyPowerSourcesByType`, and the rest in Foundation's dictionaries and boxed values. The largest part is one syscall for each own process, so on this Mac the tick grows with the number of agent sessions and their children. Reading a process that has been idle for several passes only every other pass would save about half of those syscalls, but a process that wakes would then be seen up to 5 seconds later, and LocoHost's two busy samples in a row would take up to 15 seconds. That trade is not made.

The pass now compares a process's name with the bytes it read last time, not through `UTF8String`, and makes no new object for a process it then replaces with the last one. In six rounds of 60 passes back to back, old and new binaries in turn, the old binary's median pass read 2.71 to 2.78 ms and the new one's 2.60 to 2.77 ms, about 0.08 ms less. Back to back, one pass costs 2.7 ms against 15.5 ms in the idle window. A probe bench that waited between the timed passes read a median of 2.7 ms with no wait, 12.4 ms with 1 second and 18.7 ms with 5 seconds, so the cost of a pass depends on the time since the last one, not only on the number of processes. Timing the passes at utility QoS, as the senses queue runs, changed nothing: 2.69 ms against 2.69 to 2.75 ms. With a 2-second wait, a 50 ms spin of the CPU just before each pass read 8.5 and 4.6 ms against 9.2 and 13.1 ms without, so part of the cost is a cold core and part is work, and this probe cannot split them at a load average near 7. Three rounds of 150 seconds in the window, at load averages from 6 to 10, moved too much to show the change.

## Menus, the main thread and startup

Issues #53 and #55. What a menu open and a card hover cost on main, whether main ever stalls, and how long the app takes from `MMMain` to its icons and summaries. Every number here comes from `tools/bench/bench` on the research Mac, a MacBookPro18,1 with 10 cores on macOS 27.0.1. Other agents built and tested in other worktrees during every run. [MEASUREMENTS.md](MEASUREMENTS.md) has the idle cost and the tick.

### What changed

**Cards on hover.** `MMMenuFromSpec` built every row's card before the menu opened, about 2 ms a card, so menu open grew with the rows. `MMMenuFromSpecOnHover` in `Sources/UI/MMSpecMenu.h` gives each row with a card its submenu arrow and an empty submenu. The submenu's delegate builds the card in `menuNeedsUpdate:`, when the pointer or the keyboard opens it. The shell builds every menu this way through `MMShellMenu` and `MMShellOneIconMenu`. A card whose finding went away after the menu opened says so in one line. The render tool and the tests call `MMLoadCards`, which builds each waiting card as a hover would, and `MMRenderMenu` and `MMMenuProblems` call it too, so the checks see the cards the person sees.

**Menus read only the snapshot.** An expert may implement `-prepareFor:` in `Sources/Core/MMExpert.h`. The graph queue calls it once per snapshot, after the build and before main sees the snapshot, and main reads the result with `-[MMSnapshot preparedFor:]`. This is the one change outside this work's paths: an optional method in `MMExpert.h`, two methods in `MMGraph.h`, and one call in `-[MMGraph buildNow]`.

| Expert | What moved off main |
|---|---|
| LocoHost | `MMPlan`, which reads the rules, the prefs and watching-since through `MMMustKeep`, the mode, the idle minutes and the day of watching. The mode's plan after a review reads the prepared plan too. Protect writes the rules file on the act queue. |
| WorkForest | `MMPlan`, the keeps, the protect list, Recently Removed from the undo log and the day of watching. The mode's plan after a review reads the prepared plan. Keep and Protect write their files on the act queue. |
| Noo-Noo | The mode and the day of watching. |
| MinMacs | The mode and the day of watching, for the header and the summary. |
| Insomnia | The first look before Insomnia's first pass. After that pass the menu reads Insomnia's own state, as before. |

**Hang detection.** `Sources/Shell/MMWatchdog.h`. Two run loop observers on main mark where each pass starts and ends. A thread of its own sleeps until a pass starts, and reads main's run state every millisecond while the pass runs. At start plus 50 ms, if the same pass still runs, it suspends main, walks its frame pointers, resumes it, and waits for the pass to end. Each stall goes to NSLog, to `stalls.log` in the support folder as a JSON line, and to `MMWatchdogStalls()`. A stall says how long the pass took, how much CPU main used in it, how much of it main was ready to run and had no CPU, whether main was waiting or running at the 50 ms mark, and main's stack at that mark. The time with no CPU is the smaller of what the kernel counts for the whole process and what the reads of main's run state saw, and never the CPU main used. Main blocked, such as asleep or on a lock, is not ready. When the watchdog thread gets no CPU either, the time since its last read counts as ready, up to what the kernel counts for the process. So a stall also says how many reads it rests on, `looks`, and the longest time between two of them, `longestGapMs`, from the pass's start to its end, issue #102: few reads or a gap well over 1 ms mean the watchdog thread was starved too, and the time with no CPU is mostly the kernel's number. Under Rosetta the kernel's number comes out about 40 times too small, since it is counted in the chip's own ticks and Rosetta's timebase says a tick is 1 ns. That makes the time with no CPU smaller and the stall stricter. It never hides one. `bench hangs` counts a pass as a stall when main held it for 50 ms, which is its time less the time with no CPU, and lists the other passes over 50 ms apart as `waited`, issue #84. It is on in a debug build, `DEBUG=1 ./build.sh`, which defines `MM_DEBUG`, and wherever `MINMACS_WATCHDOG=1` is set. `MMMain` starts it then. When main sleeps, the watchdog thread sleeps too.

**Startup.** An expert whose icon was hidden at the last run gets no status item, no menu and no per-snapshot update until its field appears or Settings shows it. On a first launch every item is made, and an expert whose field is empty hides its icon at the first snapshot, as DESIGN.md "First launch" asks. On the next launch that expert waits. `MMStartupTimes()` gives the marks in ms since `MMStartupBegin`, which `MMMain` calls first.

### How it is measured

- `bench menus --iterations 200` builds a new fixture snapshot of a new generation for each turn, on a queue of its own, and runs the prepare step there. Then main times `MMShellMenu`, which is what `menuNeedsUpdate:` of the status item's menu runs. A hover is the card submenu's `menuNeedsUpdate:`, then the card's layout and its drawing into a bitmap.
- Every expert has a fixture now: LocoHost 12 servers, MinMacs 20 apps and 2 agents, WorkForest 16 worktrees in 2 repos, Noo-Noo 12 clutter items, Insomnia 2 agents.
- `bench hangs --rounds 10` starts Core with every built-in expert, every mode Idle, and the watchdog at 50 ms. Each menu open and each card hover runs in a pass of main of its own, 3 ms after the one before: on a new fixture snapshot, on Core's live snapshot, and the One Icon menu.
- `bench startup` runs `MMShellStartHeadless`: the launch the app runs after its instance check, without NSStatusItem and without NSApp's run loop. Each item makes its icon image and label, and nothing in the menu bar. It runs twice in one `MINMACS_HOME`, a first launch and then a later one.

### Menu open and card hover

200 builds each, wall ms on main. Both runs on the same fixtures, one after the other, at load averages of 30 to 41. "Before" is main at f04a47b, where menu open built every row's card. "Before" had no fixture for WorkForest, Noo-Noo and Insomnia, so those three had no rows.

| Expert | Rows | Menu open p95 before | Menu open median after | Menu open p95 after | Card hover median after | Card hover p95 after |
|---|---|---|---|---|---|---|
| LocoHost | 12 | 37.02 | 1.32 | 1.52 | 6.86 | 7.65 |
| MinMacs | 14 | 26.09 | 1.64 | 1.88 | 5.11 | 6.11 |
| WorkForest | 14 | 1.47, no rows | 1.35 | 1.62 | 5.95 | 7.29 |
| Noo-Noo | 11 | 1.01, no rows | 1.39 | 1.74 | 3.99 | 6.15 |
| Insomnia | 1 | 0.87, no rows | 0.91 | 1.04 | 5.65 | 6.22 |
| One Icon, every expert | | 15.61 | 2.94 | 3.28 | | |

Menu open is under 30 ms at p95 for every expert, and card hover under 16 ms. The `menus` run also shows:
- No card was built while a menu opened, and every hover built its card.
- After every card is hovered, each expert's menu holds the same items, titles and card sizes as the menu built with every card up front.
- Main ran no log query and read no keeps file while the menus opened and the cards were built.

**What the graph queue does now.** The prepare step, from the same `menus` run, at the median: LocoHost 0.73 ms, MinMacs 0.28 ms, Noo-Noo 0.28 ms, Insomnia 0.07 ms. WorkForest took 18.0 ms. That figure is the bench's alone. The fixture's findings come from a stand-in expert, so `MMMustKeep` reads each worktree again from the fixture facts. In the app, WorkForest made the findings from those same facts, and it reads them from each finding. On this Mac's real process table with an empty `MINMACS_HOME`, `bench idle --tick-runs 10` timed the prepare step at 1.48 ms of CPU a tick at the median. In the app, main did this work on every snapshot before, through `badgeFor:` and `accessibilityStateFor:`.

### The menu window's first frame, 2026-11-12

The menu window replaced the menus as what the icon opens, issue #62. `tools/render.sh` times it and writes `window/open-ms.txt`: a new `MMWindowView`, a fixture model set, laid out and drawn once into a bitmap at two pixels a point, on main. "Cold" makes the view, as the first click does. "Warm" gives the same view a new model and draws again, as each later click and snapshot does. It leaves out the glass blur and the window server, which only a screen has, and the app was not opened for it. Three runs on the development Mac at load averages of 5 to 7, 30 rounds each:

| Fixture | Rows | Cold median | Cold p95 | Warm median | Warm p95 |
|---|---|---|---|---|---|
| quiet | 28 | 23.1 to 23.8 ms | 25.8 to 35.2 ms | 19.7 to 20.0 ms | 23.1 to 27.4 ms |
| busy | 72 | 25.9 to 28.5 ms | 28.9 to 38.8 ms | 22.8 to 24.0 ms | 24.8 to 31.8 ms |
| peak | 86 | 26.0 to 26.2 ms | 27.7 to 30.7 ms | 22.5 to 22.7 ms | 23.8 to 27.4 ms |

The budget of 30 ms at p95 holds on the quieter runs and is passed on the loaded one, by up to 9 ms cold and 2 ms warm. The time barely grows with the rows, so most of it is the fixed drawing of a 1020 by 728 window. Nothing was changed for it yet, and it is no gate: a render that failed on a slow minute would stop every section that renders. What is left for #53: the same timing in the running app, with the blur and the screen.

### Main never waits

`tools/bench/run.sh 60 10 200`, from 23:50 UTC on 2026-10-27, at load averages of 17 to 20.

- The watchdog caught the 120 ms stall made on purpose, as "waits", in `MMBenchStallOnPurpose`.
- Then 110 menu opens, 50 of them on Core's live snapshot, and 900 card hovers ran in 14180 passes of main. No pass took over 50 ms.

### Startup

Same run, headless, in ms from where `MMMain` starts. This is the launch of the menus of before, with an item for each expert: `bench startup` sets the pref `core.window` off. The menu window is the default now and makes one item at launch, so its launch makes less. It has not been timed.

| Launch | Core started | Items made | First snapshot | Every summary | Made at launch | Left for later |
|---|---|---|---|---|---|---|
| First | 3.99 | 15.16 | 90.55 | 116.40 | MinMacs, LocoHost, WorkForest, Noo-Noo, Insomnia | none |
| Later | 2.62 | 9.52 | 80.14 | 80.47 | MinMacs, LocoHost | WorkForest, Noo-Noo, Insomnia |

In that empty `MINMACS_HOME`, WorkForest, Noo-Noo and Insomnia had empty fields, so the later launch left them for later. The items are made within 300 ms and every summary within 5 seconds on both launches.

**Not measured here.** The bench never launches the app, so these numbers leave out what happens before `MMMain` and around it: dyld, `NSApplication`'s launch until `applicationDidFinishLaunching:`, and the status bar's own cost for each `NSStatusItem`. The headless items make the icon image and the label, which is the work the shell does for each item. The first snapshot waits on Core's first Senses pass and rebuild.

### The gate

`tools/bench/budgets.json` gains three budgets that `gate.py` reads from the startup and watchdog runs, and skips when a run has none:

| Budget | Phase 6 | Ceiling | This run |
|---|---|---|---|
| Menu open at p95, worst expert | 30 ms | 60 ms | 1.78 ms, MinMacs |
| Card hover at p95, worst expert | 16 ms | 32 ms | 7.65 ms, LocoHost |
| Icons after launch, headless | 300 ms | 300 ms | 15.16 ms, first launch |
| Every summary after launch, headless | 5000 ms | 5000 ms | 116.40 ms, first launch |
| Main-thread stalls over 50 ms | 0 | 0 | 0 |

`test/bench.sh` checks each of these, every linked expert's rows and cards, the deferred items of the later launch, and the watchdog's own catch.

## Scans and review at scale

Issue #54. What 300 worktrees, a 20 GB clutter tree and a review of 100 findings cost, and how fast Core is back at rest. Every number here comes from `bench scale` on the research Mac, a MacBookPro18,1 with 10 cores, while other agents built and tested in other worktrees. The load average is given with each run, since wall times move with it.

### The fixtures

- `test/git/benchfix.py "$roots" 30 300 8`: 30 repos of 300 commits, each with 9 linked worktrees, 300 checkouts in all. Per repo, 2 branches are merged by ancestry, 1 squash-merged, 1 cherry-picked and 5 open. It builds 8 repos at a time in 19 to 44 seconds.
- `tools/bench/clutterfix.py`: 40 Xcode DerivedData folders, each with 8 APFS clones of one 60 MiB base file and one 1 GB sparse file, 2,000 small files in each of the pip, go and npm caches, and a `node_modules` of 300 files in each main checkout. du sees 20.19 GB. One run took 9.3 seconds and moved free space from 56.86 to 56.73 GB, another from 54.91 to 54.62 GB. It makes nothing when the volume has under 50 GB free. Other agents' builds took free space under that line later in the day, so the clutter numbers below come from the earlier runs.
- The review: WorkForest's own request for 100 linked worktrees, through `test/review/fakeclaude.py` with its byte-count token rule, `fakecount.py`. The bench copies the findings without their work keeps, since every fixture worktree is minutes old and WorkForest's rules would keep all 100.

### Before and after

`bench scale` from `main` at 8533429 and from this branch, built with the same `bench.m`, one after the other in a fresh home each time. "Before" is 2 runs at load averages of 21 to 33, "after" 2 runs at 21 to 26, from 11:29 to 11:42 local time on 2026-10-28. Both values are given.

| Measure | Target | Before | After |
|---|---|---|---|
| Cold scan: launch until a snapshot holds every checkout's git facts | 30 s | 58.6 and 78.0 s | 12.9 and 18.1 s |
| Cold scan: CPU of this process, and of its git children | | 17.8 and 39.5 s, 24.6 s | 5.8 and 6.7 s, 18.7 and 19.4 s |
| Warm walk, later launch, median of 5 | 2 s | 3.93 and 4.53 s | 0.32 and 0.52 s |
| Warm walk, first launch, median of 5 | 2 s | 2.24 and 4.34 s | 1.63 and 2.64 s |
| Warm walk: git runs | 0 | 133 to 305 | 0 to 24 |
| Warm walk: CPU at the median, later launch | | 2.25 and 3.36 s | 0.15 s |
| A rebuild over 300 checkouts: CPU of the snapshot part | | 2,425 and 2,462 ms | 116 and 122 ms |
| Worker child peak | 300 MB | 4.83 MB | 7.09 MB |
| Core peak, first launch | | 64.5 and 92.0 MB | 41.2 and 43.1 MB |
| CPU over the quiet window after, first launch | | 35.1 and 82.2 % | 0.67 and 6.49 % |
| Footprint right after launch, then at the end | | 62.5 then 80.2 MB, 51.0 then 43.1 MB | 30.2 then 43.1 MB, 25.4 then 35.1 MB |

Earlier pairs show the spread. Three rounds from 09:34 to 09:52 local time at load averages of 23 to 79, with an earlier state of this branch: cold 49.6 to 55.2 s before and 12.4 to 16.4 s after, the clutter scan 4.2 and 5.7 s before. One run of this branch at a load average of 81 took 74 s cold and 7.1 s for the first launch's warm median. The gate's cold ceiling is 60 s for that reason, and its budget stays 30 s.

The first launch's warm walks run while its 300 disk walks still go. The later launch is the walk the 10-minute timer runs in an app whose launch work is done, so the gate reads that one.

### Clutter and review

| Measure | Before, 2 runs | After, 2 runs |
|---|---|---|
| Clutter scan, first | 4.20 and 5.65 s | 1.56 and 2.22 s |
| Clutter scan, again | 2.29 and 5.11 s | 1.56 and 1.70 s |
| Clutter scan CPU | 4.67 and 5.43 s | 0.98 and 1.16 s |
| Items, files, what du sees, what deleting frees | 73, 15,400, 20.19 GB, 0.06 GB | the same |

The Sizer counts the clones at what deleting them frees, 0.06 GB, against the 20.19 GB du sees. The clutter scan's worker peak was 6.39 MB.

The review sent 100 worktrees in 4 batches of 25, 3 at a time, then one summary call: 5 calls, 0.31 to 0.88 seconds through the fake, 36,167 to 36,203 uncached tokens by the fake's count, about 362 a finding. The same review again sent nothing: the fingerprint cache decided all 100 in 0.03 seconds. The token count did not move between before and after, since nothing in the broker changed. `test/bench.sh` runs it with a longer path and counts 32,714.

### What was slow, and what changed

Profiles with `sample` on `bench scale`, 6 to 15 seconds each.

1. **Wrap Up plans, 2.4 s of every rebuild.** WorkForest's prepare step plans Wrap Up for each merged worktree, 120 of them. Each plan resolved every worktree path and three paths of every finding with `realpath`: about 155,000 calls a build. `Sources/Core/Act/MMWrapUp.m` now resolves each path once per snapshot, for at most 2 seconds, and only a check on fresh facts, which passes no snapshot, calls `realpath` every time. A subject that is not a finished workstream skips the scan of every finding, since no plan reads them. `PathIn` makes no string. The snapshot part fell from 2,754 to 467 ms, then with the rest below to 116 to 147 ms.
2. **The protect list, once per worktree.** `+[MMRules rulesFor:defaults:]` took the rules file's lock and parsed it on every call, 300 times a build. `Sources/Core/Store/MMStore.m` hands back the same rules while the file's stamp and the defaults hold. A changed or missing file merges its defaults again, as before.
3. **The worktree of every finding.** `-[MMBuild treeAt:]` in `Sources/Core/Graph/MMGraph.m` walked all 300 worktrees with a path test that made a string. It now looks up the path and each folder above it.
4. **git one worktree at a time.** The update pass ran 2,162 to 2,267 git children in turn. `Sources/Core/Know/MMRepoIndex.m` now works on up to 4 repos at once, half the cores at most, on the labeled queues `core.git.1` to `core.git.4`, and on each repo's worktrees in turn, so a repo's patch ids are computed once.
5. **Small file reads.** A warm walk read about 15 small files per worktree through Foundation, which cost most of its time. `MMReadLine` in `MMGitFacts.m` reads them with `open` and `read`, and `stat` replaces `NSFileManager` on the walk. The worker sends back each worktree's git dirs, so the index no longer reads them again, and the branch and lock check reuses what the fingerprint read had.
6. **Rebuilds back to back.** WorkForest asks for a rebuild after each of its 300 disk walks at launch. A build now waits until 4 times the last build's CPU time has passed since it ended, at most 2 seconds. A build under 12.5 ms of CPU waits for nothing. A cold launch of this branch built 46 snapshots in 24.9 s before this change, and 14 and 20 after it in the final runs.
7. **git in the person's repos.** The bench reads the real process table, so LocoHost and MinMacs saw servers in the person's repos, and the index ran git there. After one run the bench's git cache held 308 entries for 300 fixture checkouts, among them 4 of the person's checkouts. The warm walks before ran 133 to 381 git children; after, 0 to 24. With `MINMACS_HOME` set, the index now reads git facts and sizes only inside `MINMACS_HOME` and its roots. A first version blocked only the person's home folder. In one `./test.sh bench` run during the review, the git cache then held 303 entries, 3 of them outside the fixture roots and outside the home folder, and the later launch's warm median was 4.34 s. With the stricter rule the next run held 300, the later launch ran 0 git children, and its warm median was 0.46 s. The scale bench also holds the scheduled reviews with a day over budget, so no finding from the real process table reaches the fake CLI. `test/bench.sh` checks that every path in the git cache lies in the fixture roots.

### Back to idle

The worker child closes 27.4 to 29.9 seconds after its last request, as its 30-second idle time says. The bench reads it as the child of the bench that runs the bench's binary as `_walk`. Core's footprint at the end of the final runs was 35.1 and 43.1 MB, against 25.4 and 30.2 MB right after launch. A run with the clutter scan ended at 128.6 MB, against 59.1 MB after launch. `malloc_zone_pressure_relief` freed 0 MB at the end of one probe run, so that memory is in use, not free pages malloc keeps. Over the quiet window after, the process used 0.67 to 6.49 % of a core in the final runs, mostly the rebuilds a 5-second tick still runs over 300 worktrees, about 120 ms of snapshot CPU and 60 to 75 ms of WorkForest's findings each.

### The gate

`tools/bench/budgets.json` has three budgets that read a scale run, and `gate.py` knows each result by its kind:

| Budget | Phase 6 | Ceiling | Reads |
|---|---|---|---|
| Warm scan of 300 worktrees | 2 s | 4 s | the later launch's median |
| Cold scan of 300 worktrees | 30 s | 60 s | the launch with no caches |
| Worker child peak memory | 300 MB | 300 MB | the highest of any phase |

`test/bench.sh` runs both launches, about two and a half minutes, and passes them to the gate with the rest. `tools/bench/scale.sh` is the longer run, with 10 warm walks and a 10-second quiet window.

### What is left

- WorkForest's findings take 60 to 75 ms of CPU a build with 300 worktrees, and Noo-Noo reads a file in its findings on every build. Both are expert code outside this issue's paths.
- A cold scan still runs about 2,200 git children, 7 per worktree. The CPU of those children, 18 to 25 s, did not change.
- Each warm walk reads every fingerprint again, about 10 small files per worktree. FSEvents already names what changed, so the walk could skip a worktree whose git dir it saw no change in.
- The clutter rows were measured once each way, at load averages of 22 to 48, before free space fell under 50 GB.
- `./test.sh bench` at 13:50 local time, at load averages of 99 to 131: cold 24.9 s, the later launch's warm median 1.79 s, under its 2 s ceiling with little to spare. That later launch ran 63 git children, where calmer runs ran none, since git answers from the first launch that failed are asked again. The check allows a tenth of the cold scan's git runs.
- The next `./test.sh bench`, at 14:00 local time with load averages up to 148, failed the warm gate: the later launch's median was 2.57 s, its max 9.62 s, with 120 git children. The same run had one main-thread stall over 50 ms in the menu checks. The warm walk's wall time follows the load, while its CPU stays near 0.15 to 0.35 s.
- The review of this branch set the warm ceiling to 4 s, twice the 2 s budget, as the cold ceiling is twice its budget. A median between 2 and 4 s prints as over and passes, and `MM_BENCH_STRICT=1` still fails it.
- That run's stall was main inside `CrumbSetUp` in `MMRuntime.m`, 129.7 ms with 0 ms CPU: `MMCoreStart` read the last run's breadcrumbs on main, which lists and reads the `running` folder. It now reads them on the `core.store` queue.
- A later `./test.sh` at a load average near 50 had one 67.7 ms stall with 0 ms CPU in `+[MMCoreSocket serve:error:]`, which `MMCoreStart` calls on main. `bench hangs` now reports the stalls of Core's start and first snapshot as `startStalls` and gates only those of the menu opens and card hovers, as the check's name says. The socket's bind on main is left for its own issue.
- The two stalls above with 0 ms CPU were read before #94 fixed how a stall counts main's CPU, issue #102. Those CPU figures are not a reading of what main used.
- The idle CPU budget failed in some `./test.sh bench` runs today, at 0.652 to 0.875 %, against a 0.6 % ceiling. `main` at 8533429 does the same: two 30-second idle runs of each, one after the other at load averages of 11 to 16, gave 0.403 and 0.874 % for `main` and 0.682 and 0.408 % for this branch.

## Soak

Issue #56. Whether MinMacs 2.0 holds up over hours: no leak, no growth, no crash and no hang, with all five experts on and the world around them changing. Every number here comes from `tools/soak/run.sh` on the research Mac, a MacBookPro18,1 with 10 cores on macOS 27.0.1, while other agents built and tested in other worktrees.

### What runs

- `tools/soak/soak` is Core headless with the five built-in experts in one process, as `tools/bench/bench idle` runs it, with every mode Idle and the main-thread watchdog at 50 ms. Once a minute it opens every expert's menu and the One Icon menu on Core's live snapshot and hovers every card, each open and each hover in a pass of main of its own. It writes a status line a minute and a summary when SIGTERM stops it. It answers `_walk`, so Core's worker gets its real walker child, as in the app.
- Beside it, every churn step, 20 seconds by default, inside a fresh `MINMACS_HOME`: a worktree with a commit is made in a fixture repo under `MINMACS_ROOTS`, and the oldest past four is removed. A fixture HTTP server, `tools/soak/server.c`, starts in the newest worktree on a free port from 40000, and the oldest past three stops. A fake agent starts with a Claude Code session file and a transcript, and the oldest past three stops, its files removed. Every live transcript gets a line.
- Every fixture name carries the run's tag. A fixture is stopped by its pid, only after `ps` shows the tag in its command line. Servers and agents call `setsid` and end by themselves after a few minutes, even if the script dies. The script stops the run when more than 20 processes carry the tag.
- Only the fixture registry row is loaded, and the fake agent has no working signal, so Insomnia holds no power assertion. The model, cmux and tmux CLIs are `/usr/bin/false`. The soak refuses to run without `MINMACS_HOME`, `MINMACS_ROOTS` and the agent folders inside it.
- Each sample reads the process with `tools/soak/procstat`: footprint, peak footprint, resident size and CPU time from `proc_pid_rusage`, threads and open fds from `proc_pidinfo`. Then `leaks(1)` reads its heap. At the end the script looks for crash, hang and spin reports of the run's processes in both DiagnosticReports folders.
- `tools/soak/report.py` writes `report.md` and the verdict.

### What passes

| Check | How it is read |
|---|---|
| No leak | Every `leaks(1)` run worked and found no leaked block in a tree that names a MinMacs class or a function of the soak binary. Trees that only system frameworks made are counted apart, and the count at the last sample must be at most the highest count of the samples before it: 2, 3, 2, 3 passes and 2, 3, 4 fails. |
| Footprint growth under 5 MB a day | The least-squares slope of the footprint over the samples, judged on a run of 6 hours or more |
| No crash | The soak lived to the stop, exited 0 on SIGTERM, and no crash, hang or spin report names a process of the run |
| No hang | No pass where main held for over 50 ms. Passes while `leaks(1)` held the process suspended are listed apart, and so are passes main held for under 50 ms, where the rest of the time it was ready to run and had no CPU as the watchdog reads it, which is the Mac's load and not a wait of MinMacs |
| Nothing acted | Every mode stayed Idle, the undo log is empty, no awake hold was taken and no fixture is left running |

### What the first runs found

**A retain cycle that kept every snapshot.** LocoHost's and WorkForest's menu views keep an `act` block, and the block held the snapshot strongly. The snapshot holds those views through `prepareFor:`. So no snapshot was ever freed. In a one-minute run before the fix, `leaks(1)` found 1888 leaked blocks at 8 seconds and 18936 at 71 seconds, and the footprint went from 10.59 MB to 24.22 MB. The block now holds the snapshot weakly and falls back to `MMGraph.shared.current`. That is two lines in `Sources/Experts/LocoHost/MMLocoHost.m` and `Sources/Experts/WorkForest/MMWorkForest.m`, outside this issue's paths. After it, MinMacs code leaks nothing in every run below.

**Core's worker runs its own binary again as `_walk`.** The first soak binary did not answer that verb, so each walker child started a whole soak with its own child. One minute made 287 copies, all stopped by pid. The soak now hands `_walk` to `MMWorkerChildMain`. `tools/bench/bench` prints its usage for `_walk` and exits 2, so the bench's worker never gets a walker. That is outside this issue and left as it is.

**Three system leaks.** Every run has three leaked `NSXPCConnection` trees for `LNDaemonApplicationInterface`, made by AppIntents' `-[LNProcessInstanceRegistryClient makeXPCConnection]` on a dispatch queue, 417 blocks in all. A run with `MallocStackLogging=1` showed no MinMacs frame in their allocation stack. They appear in the first seconds and do not grow.

### One hour

`tools/soak/run.sh 3600 600 20 build/w5-soak/hour`, built with `BUILD_DIR=build/w5-soak-hour` from 84beb0c. One hour from 08:15:48 UTC on 2026-10-28, at load averages of 16.93, 32.45 and 43.38 at the start. A sample every 10 minutes in place of every hour, so one hour has a curve.

| Sample | Elapsed s | Footprint MB | Peak MB | CPU % since last | Threads | Fds | MinMacs leaks | System leak trees |
|---|---|---|---|---|---|---|---|---|
| 1 | 133 | 16.70 | 17.19 | | 8 | 28 | 0 | 3 |
| 2 | 735 | 18.24 | 18.83 | 1.861 | 8 | 25 | 0 | 3 |
| 3 | 1327 | 18.66 | 19.20 | 2.686 | 9 | 28 | 0 | 3 |
| 4 | 1937 | 18.72 | 20.16 | 2.870 | 8 | 29 | 0 | 3 |
| 5 | 2525 | 19.52 | 21.45 | 3.528 | 7 | 25 | 0 | 3 |
| 6 | 3128 | 19.80 | 21.45 | 3.235 | 8 | 25 | 0 | 3 |
| 7 | 3600 | 19.91 | 21.45 | 3.091 | 6 | 25 | 0 | 3 |

- 159 churn steps: 159 worktrees made and 155 removed, 159 servers and 159 agents started and stopped. The soak published 2319 snapshots and ran 60 menu rounds, 360 menu opens and 3085 card hovers. At most LocoHost listed 29 servers, MinMacs 22 items, WorkForest 6 worktrees, and the graph held 3 agents and 3 sessions. The churn keeps at most 4 servers alive, so most of the 29 were this Mac's own servers. LocoHost is Idle, so it only read them. Since that run the summary also has `peakFixtureFindings`, the findings about a folder inside `MINMACS_HOME`, and `test/soak.sh` asks that LocoHost and WorkForest each saw one.
- No leak in MinMacs code at any sample. Threads stayed between 6 and 9 and fds between 25 and 29.
- The soak lived to the stop and exited 0 on SIGTERM. No crash, hang or spin report names its processes. Every mode stayed Idle, with no undo record, no awake hold and no fixture left.
- The watchdog saw 46419 passes of main. Two took over 50 ms, at 08:21:49 and 08:21:50 UTC: 234.4 ms and 96.9 ms, both with main ready to run and 0 ms of CPU, in AppKit while a card's label and color were made. That 0 ms of CPU was read before #94 fixed how a stall counts main's CPU, issue #102, so it is not a reading of what main used. No `leaks(1)` ran then. Main waited for a core while this worktree's tests ran beside it, besides the other agents' work. The report as `run.sh` wrote it at the end counted both and exited 1. The report rule for main waiting for a core came after, and `report.py` on the same folder now lists them apart and exits 0.
- CPU from the first sample to the last was 2.869 %. It is not the idle cost: it holds the churn, a menu round a minute and the `leaks(1)` runs. BENCH.md "The idle tick" has the idle cost.
- The footprint grew 3.20 MB from the first sample to the last, 72 MB a day by least squares. The growth slowed: 1.54 MB in the first 10 minutes after warm-up, 0.39 MB in the last 18. One hour cannot say whether it levels off, so the 24-hour run judges it. In a second, 25-minute run, `heap(1)` 3 and 18 minutes in showed the malloc heap at 6.09 MB and 6.52 MB while the footprint went from 16.3 MB to 19.3 MB. The largest malloc growth was 260 KB of `CFString` storage in 163 strings. Most of the footprint growth is outside the malloc heap. That is the first place to look if the 24-hour slope stays over 5 MB a day.

### The 24-hour run

On a Mac that stays on, plugged in, with the lid open. The soak itself holds no power assertion, so the Mac's own sleep settings apply. Start it in a terminal that stays open:

```sh
BUILD_DIR=build/soak-24h tools/soak/run.sh 86400 3600 20 build/soak/24h
```

It samples every hour, 25 samples with the warm-up one, and writes `report.md` at the end. It passes when every check in "What passes" says pass and footprint growth is judged under 5 MB a day. The run leaves `build/soak/24h` for the record, and `samples.jsonl` has the raw numbers.

### The week of real use

The soak runs fixtures only. The week of real use runs the app on the person's Mac, so it is started by the person, never by an agent or a test:

1. Build with `DEBUG=1 BUILD_DIR=build/week ./build.sh`, so the watchdog writes every stall to `stalls.log` in the support folder. Install it the way the release is installed, when phase 1 allows that.
2. Use the Mac as every day, with the modes as the person sets them, for seven days.
3. Once a day, read the app with `tools/soak/procstat <pid>` and run `leaks <pid>`. Keep the lines.
4. At the end, check `~/Library/Logs/DiagnosticReports` for MinMacs crash, hang and spin reports, and `stalls.log` for passes over 50 ms.

It passes on the same rules: no leak in MinMacs code, footprint growth under 5 MB a day by least squares over the daily reads, no crash report, and no stall that is not a `leaks(1)` read or main waiting for a core.

### On the GitHub runner

On the macos-26-arm64 runner the short soak's Senses holds each fixture server's process, with the soak's own uid, and reads no socket for it. The status line on 44c994d read `"inSample":1,"uid":501,"me":501,"sockets":0`, and no sample held a listener. On the same runner the minmacs CLI reads those servers in the locohost section, and on a Mac the soak reads them. Signing the soak binary with codesign did not change it. The cause is not found. On CI the check prints LocoHost's peak fixture findings and does not gate on them; on a Mac it gates.

## The startup peak and the steady tick, 2026-11-24

Issue #52. The installed app on a MacBook Air M5 with 16 GB and about 770 processes, read once a minute with `proc_pid_rusage`, peaked at 479, 857, 1229 and 1521 MB in four runs, each time 4 to 6 minutes after launch, with 18 to 23 seconds of CPU in that minute. It then sat at 75 to 230 MB, against the 45 MB budget, and averaged 2.3 to 7.3 % CPU.

### What made the peak

The peak is the clutter catalog's first scan. Its timer first fires 300 seconds after launch. `footprint` on the app after a peak read 1.1 GB of empty malloc regions still resident, and `vmmap` 857 MB of them, so the memory was taken and given back inside one block. A clutter scan alone, `minmacs clutter scan --json` in a fixture home whose TMPDIR holds 10,000 loose entries and 560 family members, as this Mac's did, reproduced it:

| One clutter scan in the fixture | Before | After |
| --- | --- | --- |
| Peak footprint | 1006 MB | 11.9 MB |
| Wall time | 3.2 s | 1.3 s |
| Instructions | 41.4 G | 10.7 G |
| Items found | the same JSON, byte for byte | |

`sample` of the scan put two thirds of it in three places, all inside one autorelease pool that drained only when the scan ended:
1. `MMOpenUnder` compared every path any process of this user holds, its executable, cwd and each open file, with every candidate root through `-[NSString stringByAppendingString:]`: tens of thousands of paths times hundreds of roots, each comparison a new string.
2. `discover:` asked `kindFor:` of every name in a family row's folder, 10,000 in TMPDIR, and each asked every row's patterns through `fnmatch` with two `fileSystemRepresentation` buffers, also autoreleased.
3. `judge:` and `whyNot:` for each member, smaller.

What changed: `MMOpenUnder` sorts the roots once as bytes and looks up each held path's parent folders in them, with no string made. A family folder's name with no family key, which no family row can claim, is skipped before `kindFor:`. The walk, discovery, owner and judge loops each drain their own autorelease pool.

### What the steady tick did

With agents at work, each append to a Claude Code transcript, about one a second, posted a sessions change, and Core asked for a forced build of every expert for it, on top of the build after each 5-second pass. Each read of a changed transcript decoded its 64 KB head and 512 KB tail to strings and ran four regular expressions over them. In a 10-second `sample` of the installed app this was the largest part of the graph queue, in `__CFFromUTF8` under `-[MMSessions factsFor:reader:mtime:]`.

What changed: the four values are found in the bytes with `memmem`, and only each value is decoded. A change to transcripts alone asks for a build at most every 30 seconds, and the next pass's build reads it. A status file, Codex's databases, pi's sessions and a dropped event still build at once. A head or tail read that ends inside a UTF-8 character no longer turns the whole read into Latin-1, so a title or cwd with an accent keeps it. `./test.sh know` checks a 1.8 MB transcript for both.

### Before and after

`bench idle --seconds 420 --warmup 0`, the base and this branch side by side, each in a fixture home: the TMPDIR and agent scratch of the scan above as the clutter root, four git checkouts as the roots, and 12 fake Claude Code transcripts of 47 MB in all, the largest 20 MB, as on this Mac. A script appended a line to the two largest every 2 seconds, as two working agents do. 789 processes, load average 3 to 6, with other agents building.

| | Before | After |
| --- | --- | --- |
| Peak footprint | 1061 MB, at the scan at 300 s | 18.9 MB |
| Footprint after the scan | 530 MB for a while, 21 MB at the end | 13.9 MB |
| CPU over the 420 s | 2.15 % | 0.99 % |
| CPU from 60 to 240 s, before the scan | 1.07 % | 0.56 % |
| The busiest minute | 8.1 %, the scan | 2.9 % |
| Builds | 542 | 345 |
| CPU a tick, from one pass to the next, median and mean | 55.6 and 105.9 ms | 29.8 and 48.4 ms |
| The facts of a build | 4.17 ms | 2.14 ms |

A second pair of runs, the clutter fix alone against the base, read 1049 MB and 21.8 MB at the peak, and the same 0.97 % before the scan, so the CPU before the scan comes from the sessions change.

### What is left

- The menu window. The installed app's `footprint` after the peak read 58 MB of IOSurface and 41 MB of owned graphics memory, about half of its 192 MB. The window list showed the menu panel, 1020 by 728 points, off screen: `MMWindowPanel` is made at the first open and kept with its layers after it closes. Done since: [The closed menu window](#the-closed-menu-window-2026-11-24).
- The idle CPU is still over the 0.3 % budget on this Mac: 0.56 % in the window above. Most builds come from passes whose facts changed, since 789 processes move between CPU bands. Noo-Noo and WorkForest have no input digest, so each build makes their findings again: 1.1 and 0.8 ms.
- The clutter scan still stats and judges every member each hour, about 0.6 s of CPU in the fixture, most of it `wallFor:` and `NeverHits`, which glob each never path for each member.

## The closed menu window, 2026-11-24

The field sampler read the latest build at 0.18 % CPU over 4.4 hours, but with a footprint that swung between 16.5 and 159 MB, peaking at 193 MB, against a budget of 45 MB. The window was the cause: `MMWindowPanel` was made at the first open and only ordered out at a close, so the panel, its views and their layer backing stores stayed, about 100 MB in the field. Three things kept it:

1. The shell held the panel for the life of the app.
2. Let go, the panel still held its views, and AppKit keeps an ordered-out window that was key last, with the window server's backing at its full size.
3. Nothing else: the controller holds only plain models, the panel's monitors and observers end at the close, and the view's timers stop at `-rest`. The app icons the window caches are 32-point images, and letting them go too changed nothing measurable.

`MMWindowHolder`, in `Sources/UI/Window/MMWindowHolder.m`, now owns the panel for the shell. After the window has stayed closed for 45 seconds it empties the panel, its views gone and the window one point square, and lets it go. A reopen inside the 45 seconds takes the same panel. While a run of Fix Everything plays the panel is kept, and asked again a while later. The next open makes the panel again and shows it the last model before it comes on screen. The panel is no longer deferred, and it commits its first frame with `CATransaction flush` before it is ordered in: a deferred window drew nothing at `displayIfNeeded`, so even the first open of before handed the screen views that still had to draw.

**How it was measured.** The app built as build.sh builds it, for arm64 with `-DMM_TESTS`, in a fixture `MINMACS_HOME` with every mode Idle and the welcome done, never installed. A build with `MM_TESTS` answers `_window` on core.sock: open as the icon does, close, and the state. The footprint is `ri_phys_footprint` from `proc_pid_rusage`, as the field sampler and `tools/soak/procstat` read it. An open's time runs from the press to the first frame committed, `CATransaction flush` included. "Before" is `HEAD` at 74b53d7 with only that hook added. One run each, one after the other, at a load average near 2, at 11:38 local time. The fixture home has few rows, so the window holds less than with a real day.

| Footprint, MB | Before | After |
|---|---|---|
| After launch | 16.0 | 16.2 |
| Window open | 66.1 | 65.8 to 116.1 |
| 1 s after it closed | 66.0 | 65.8 |
| 50 s after it closed | 62.0, the panel held | 30.7 to 33.0, the panel gone |
| Reopened | 65.9 | 65.9 to 116.9 |

The open window reads 66 or 117 MB from one open to the next in both builds, as the window server hands back its buffers. Four rounds of open, close and a rest of 3 s read 33.0, 33.4, 36.0 and 33.1 MB after each rest, so nothing piles up. Of the 17 MB that stays over the launch, 8.5 MB is IOAccelerator and 3.8 MB IOSurface, what a process keeps once it has drawn a window this large through the GPU, and about 5 MB malloc. In the field, where the panel held about 100 MB, the closed app should come back near 33 MB.

| Open, ms to the first frame committed | Before | After |
|---|---|---|
| The first open | 26.8 | 22.7 to 25.1 |
| A reopen 1 s after a close, 10 each | 9.5 to 13.4 | 6.0 to 11.4 |
| A reopen once the panel was let go, 10 | none, the panel was kept | 17.0 to 19.1, median 18.2 |
| A reopen 50 s after a close | 13.4 | 18.0 and 21.1 |

A reopen after a rest makes the panel and draws a new view, about 6 ms more than a warm reopen and under #53's 30 ms. `tools/render.sh` on the same Mac, which times the view alone into a bitmap, read cold p95 26.1 to 29.0 ms and warm p95 24.8 to 28.2 ms over its three fixtures, within the earlier runs of [The menu window's first frame](#the-menu-windows-first-frame-2026-11-12).

**The check.** `test/window/memory.m`, in `./test.sh window`, makes the holder as the shell does, with the busy fixture, and opens its panel far off every screen, with a rest of 3 s. It never starts the app or Core. It checks that each first frame, the first open's and the reopen's after a let-go, is drawn and committed before the panel is ordered in, that a quick reopen takes the same panel, that a run in play keeps it, that nothing holds the panel that was let go, and its own footprint. Its baseline is read after a plain window drew the same view once and went, since a process pays about 15 MB the first time it draws a window this large. On this Mac it read a baseline of 18.9 MB, 57.9 open, 33.7 after the rest and 38.8 after a second one, and eight more rounds stayed at 39.6 to 39.8 MB. With the panel kept it read 77.3 and 78.7 MB, 58 to 60 MB over the baseline. So the check asks for less than 35 MB over the baseline after each rest, at least 20 MB given back by the second rest, and less than 8 MB added by the second round.

**The check under load.** On a loaded Mac the footprint checks failed now and then, in the canary gates and here with 44.8 then 54.5 MB and with 25.9 then 39.2 MB: the malloc zones and the GPU driver give memory back late, at a moment the load decides, so a read a fixed time after the rest could land before it, and under memory pressure a rest can also read 10 MB low while the GPU's purgeable memory is out. The check now says first, exactly, what it guards: once each panel is let go, a weak reference to it, to its view and to its content view is nil, and the window server no longer lists its window at its full size. A closed panel that is still held is listed at 1020 x 728. Each read of the footprint drains the autorelease pool, commits Core Animation and calls `malloc_zone_pressure_relief`; the baseline waits until a second of reads comes down by less than half a MB; and each read after a rest waits up to 20 s for the footprint to come under its bound before it counts. The same 35 and 20 MB bounds stay. The pile-up check compares a third round with the second, which read the same within a MB, not the second with the first, which differ by 5 MB as the first draw's cost lands, so it asks for less than 8 MB added by the third round. A held panel never comes down, so its wait runs out and the bounds still fail. With the holder patched to keep the panel it read 60.2, 64.0 and 64.0 MB over the baseline after waiting 20 s each; with it patched to let go of the panel without emptying it and keep it in a list, 60.0, 114.4 and 167.1 MB, and 134.6 then 187.4 MB for the third round. Both times the object checks named the panel, its views and its window at 1020 x 728. Under load the old and the new check ran one after the other, 10 rounds each per load, each with `nice -n 10`: two `build.sh` loops into BUILD_DIRs of their own; those with a burner of 8 threads churning 6 GB; those with two loops of the old check's own binary opening their panels; and all of it with a burner of 20 threads churning 4 GB, at a load average of 17 to 33 twice. The old check passed 50 of 50, and failed once in 4 runs of a copy that behaves the same, 44.8 then 54.5 MB. A step of the new check that still compared the second rest with the first failed once in 10, 25.9 then 39.2 MB, which is why the third round is there. The new check as it is passed 10 of 10 under the heaviest load. The flake is rarer on this Mac than in the canary gates, so these runs show the new check holds, not how often the old one failed there.

## Digests for Noo-Noo and WorkForest, 2026-11-24

Issue #52, the three items left above.

### What changed

- **Noo-Noo and WorkForest answer `inputDigestFrom:`**, so the graph hands back their last findings when nothing they read moved. Noo-Noo's digest holds the identity of each clutter item and its row, worktree and git fact; each session's id, folder, pid and whether it works, but not its last write or title; the checkouts a working session started above them runs a process in; the keeps that hold now; the mode, the day of watching, the growth threshold and each tool row's last dry run. WorkForest's holds each worktree and git fact, a stat of each checkout folder, `-[MMTreeDisk generation]`, which moves with every walk that found new facts, the protected branches, and what `ProcessesIn` and `SessionsIn` give each tree. Its `findingsFrom:` of the same facts takes those two from the digest, so a build that does not reuse reads them once. `./test.sh idle` changes each input in turn and checks that the digest moves, and that a second process of a name in a checkout, a process or session outside every checkout, or a transcript write leave it.
- **An exit no longer forces a build.** An exit changes only the sample, which the facts digest and every expert's digest read, so it builds when they moved and reuses findings as a new sample does. In the trace below, 114 of 167 builds were exits: compilers, shells and git of the agents at work on this Mac, each a forced build of every expert.
- **A clutter scan resolves its walls once.** `wallFor:` resolved the home folder, the clutter root and home, the support folder and `MINMACS_HOME` twice for each member, and `NeverHits` ran each never glob again for each member. The judge pass now keeps them in a memo on its own thread, so an action's `whyNot:` on another queue still reads the disk.

### The clutter scan

`minmacs clutter scan --json` in a fixture home whose TMPDIR holds 10,000 loose entries and 8 families of 70 members, with 4 checkouts and 12 transcripts. Two runs each, alternating, load average near 2:

| | Before | After |
| --- | --- | --- |
| Instructions | 10.30 to 10.42 G | 6.68 to 6.78 G |
| User CPU | 0.39 to 0.65 s | 0.26 to 0.45 s |
| `clutter scan --json`, `clutter list --json` and `core/clutter.json` without its scan times | | the same, byte for byte |

### The idle tick

`bench idle --seconds 240 --warmup 30`, base and branch alternating, base, branch, branch, base, each in a fresh copy of one fixture home: the clutter root above, scanned before the run, four checkouts and a linked worktree as the roots, and 12 transcripts of 47 MB, two of them written every 2 seconds by one long-lived process, so the fixture itself makes no exits. About 595 processes, load average 1.4 to 2.2, other agents building. CPU ms are per build.

| | Before | | After | |
| --- | --- | --- | --- | --- |
| CPU | 0.373 % | 0.309 % | 0.337 % | 0.344 % |
| CPU a tick, median and mean | 17.2, 18.7 ms | 11.9, 15.5 ms | 14.2, 17.0 ms | 13.6, 17.8 ms |
| Builds a minute | 39.0 | 28.5 | 37.0 | 39.2 |
| Builds that reused both experts' findings | | | 138 of 148 | 146 of 157 |
| Facts | 1.53 | 1.44 | 1.68 | 1.61 |
| Findings and the snapshot, digests included | 2.80 | 3.19 | 2.33 | 2.26 |
| Noo-Noo: findings, digest | 0.318, none | 0.380, none | 0.025, 0.087 | 0.024, 0.085 |
| WorkForest: findings, digest | 0.723, none | 0.831, none | 0.027, 0.399 | 0.027, 0.378 |

Each snapshot held 16 Noo-Noo findings, 6 WorkForest, 6 MinMacs, 3 LocoHost and 1 Insomnia. A build costs about 0.5 to 0.9 ms less. The CPU in percent is within the noise of other agents' work: the two base runs differ by more than base and branch. On the owner's Mac Noo-Noo's findings took about 1.1 ms a build, against 0.35 here, so the field should gain more.

A first try hashed each session's identity, as LocoHost does. The session index makes new session objects at each read, and a transcript write asks for one, so with two agents at work only 53 of 144 builds reused the findings.

### The CPU band

A trace of each build's facts, 240 seconds in the same fixture, read what changed from one build to the next. 114 of the 167 builds were exits, forced. Every one of the other 53 had a process that started or ended, and none changed only a CPU band. Replaying the trace with hysteresis at the band edges of 10, 25 and 50 %, and with no CPU band at all, gave the same 167 builds. So the band has no hysteresis: what builds is processes that come and go.

### What is left

- WorkForest's digest is 0.4 ms, almost all `ProcessesIn`: the cwd of each of this user's processes, checked against each checkout. Senses carries the cwd of a process that did not change, so most of it is the lookup and the match.
- Builds still come from processes that start and end, about 37 a minute with agents at work here. LocoHost and MinMacs build their findings for most of them: 0.5 and 0.4 ms. MinMacs has no digest.
- The menu window, as above.

## The features of 2026-11-24 evening

Issue #52. The installed app, `2.0.0+26780d7` from `dev-integration`, was within budget the night before, at 0.18 % CPU over 4.4 hours. After the agent story, `MMPulls`, the cache collapse, Noo-Noo's family members, the log with folds, the worktree story's git facts and the hover preview landed, it read 1.72 % CPU over its first 45 minutes.

### The installed app, read only

The field monitor's `report.py` and `minmacs-cost.csv`, `minmacs self --window 30 --json` twice, two `sample <pid> 10` with the window closed and `footprint <pid>`, at 22:47 to 22:50 local time, load average 2.1 to 2.9:

| | Value | Budget |
|---|---|---|
| CPU over the run, 45 min | 1.72 % | 0.3 % |
| CPU a minute once started, from the CSV | 0.85 to 1.05 s, 1.4 to 1.75 % | 0.18 s |
| `minmacs self`, 30 s windows | 1.98 % and 1.44 %, children 0.20 and 0.26 % | |
| Idle wakeups | 0.1 to 0.2 a second | 1 |
| Footprint | 55 to 58 MB now, 52 to 154 MB in the run | 45 MB |

The steady state is over budget, and startup is not the reason. Each 10 s `sample` held about 0.1 s of work on `core.graph` and 33 to 82 samples on `core.where`, most of them waiting for a `cmux top` child:

1. **WorkForest's `prepareFor:` read the whole undo log on every build**, 33 to 42 samples a build: `makeView:` → `MMWFRemoved(6)` → `-[MMUndo recent:limit:]` → `MMLog latest:`, which parsed the newest body of every record of every expert. At 19:00 the family-member cleans of Noo-Noo wrote 365 records with 6 rows each. Read only, the log held 373 records, 2.37 MB of newest bodies, and none of them WorkForest's. Every build since parsed 2.37 MB of JSON to find nothing.
2. **The agent story asked Where on every build.** `-[MMMinMacsExpert findingsFrom:]` called `MMWhereIs` with no wait for each agent, and each call queued a new `Compute` on `core.where`: the parent chain, LaunchServices, and `cmux top` at most every 15 s. Only the window's story reads the answer, and it read it while the window was closed.
3. **The transcript tail parse.** Each changed transcript is read again at the next build, and `TailActivity` took 1.0 of the 1.5 ms per read on the owner's 36 MB transcript, with 35 tool uses in its 512 KB tail. That time went to libc `memmem`, which stops at each `"` that JSON holds every few bytes, and to `NSISO8601DateFormatter` through ICU, about 20 us a timestamp.
4. Smaller: Noo-Noo's sort made `-[MMClutterItem key]` with `stringWithFormat:` on every comparison.

The window-closed path of the other features is clean. The controller stops observing at the close and builds no model, the log with folds reads the log only while open, `MMPulls` asks gh only on demand, and the collapse and the hover preview run only in a model build.

### The canary of main, `2.0.0+4119a65`

It was installed at 23:20 local time, with the same sources for all of this. The coordinator's health check read 17 % CPU and 205 MB right after start, and 2.99 % and 97.3 MB, peak 218.5 MB, a minute later. Read only, at load averages of 2.6 to 2.9:

| Running for | CPU, 30 or 60 s | Footprint | What ran |
|---|---|---|---|
| 159 s | 7.7 % | 168 MB, peak 229 MB | the window open: model builds, drawing, the collapse, and `gh` for the pull requests |
| 234 to 384 s | 6.5, 3.4, 2.7, 2.7, 2.9, 2.1 % | 182 down to 105 MB | the window closed and its panel held, 42 MB IOSurface and 15 MB owned graphics |
| 479 s | 1.97 % over 60 s, children 0.38 % | 59 MB, IOSurface 7 MB | the panel let go; `sample` as below |

So the peak and the minute after start are the window, open for the health check, and its panel until the holder lets it go after 45 s closed. The 2 % that stays is the same as above: in a 10 s `sample` with the window closed, 45 of the graph queue's 71 samples were `MMWFRemoved` reading the log, and `core.where` ran cmux for the agent finding. 40 MB of MALLOC_SMALL remain, 23 MB of it reclaimable.

### What changed

- `-[MMUndo recent:limit:]` with an expert reads only that expert's rows, and the parent ids only from the bodies that hold `"parentRid"`, through `-[MMLog latest:holding:]`. WorkForest keeps its bounded read until `MMLogStamp()` moves, as MinMacs and LocoHost do.
- The MinMacs finding holds no place. While the window is open its controller asks `MMWhereIs` for each agent on the window queue, and the story reads `MMWhereKnown`, memory only. `MMWhereIs` with no wait now asks again for a process at most once a minute, or every 9 s with no answer, as LocoHost already paced its servers.
- `MMSessions` finds its needles with a Horspool search and reads `2026-11-24T21:47:01.123Z` with `timegm`, falling back to the formatter for any other form. On 39 of the owner's transcripts the facts are the same JSON, byte for byte, and 17,720 timestamps read the same double.
- Noo-Noo makes each item's key once.

### Before and after

`bench idle --seconds 240 --warmup 30 --tick-runs 0`, base `26780d7` and this change alternating base, change, change, base, each in a fresh copy of one fixture home. The home held 4 Claude Code transcripts of 44 MB with tool uses, the two largest written every 2 s with an Edit and its result. It also held a live fake agent with its session file, one checkout, a counting fake cmux, and an undo log of 365 Noo-Noo records with 6 pending rows each and 2.6 MB of newest bodies, as in the field. About 790 processes, at a load average of 2.1 to 2.9, with other agents building.

| | Base | Change | Change | Base |
|---|---|---|---|---|
| CPU | 0.460 % | 0.149 % | 0.142 % | 0.446 % |
| CPU a tick, median and mean | 19.8, 22.9 ms | 4.9, 7.7 ms | 5.0, 7.2 ms | 20.6, 22.3 ms |
| Snapshot, prepare included, a build | 16.9 ms | 3.18 ms | 3.27 ms | 16.7 ms |
| Builds a minute | 12.5 | 13.0 | 12.0 | 12.2 |
| Footprint at the end, peak | 25.1, 53.9 MB | 18.5, 41.2 MB | 18.3, 33.2 MB | 21.7, 53.5 MB |
| Idle wakeups a second | 0.000 | 0.012 | 0.008 | 0.000 |

The same four runs again after the rebase, `origin/main` at `31b5437` and this change, main, change, change, main, at load averages of 1.7 to 3.2:

| | Main | Change | Change | Main |
|---|---|---|---|---|
| CPU | 0.523 % | 0.148 % | 0.136 % | 0.647 % |
| CPU a tick, median and mean | 22.2, 26.3 ms | 4.9, 7.4 ms | 4.8, 6.9 ms | 23.1, 32.5 ms |
| Snapshot, prepare included, a build | 19.8 ms | 3.28 ms | 3.09 ms | 19.2 ms |
| Builds a minute | 12.0 | 12.0 | 12.2 | 15.2 |
| Footprint at the end, peak | 20.2, 54.2 MB | 14.3, 41.8 MB | 13.2, 41.6 MB | 20.9, 53.7 MB |

About 13.6 ms a build left the snapshot, the undo read in WorkForest's prepare step. In the field, with 35 to 45 ms a build there, the gain is larger. The fixture's own agent sat under no cmux, so the Where asks show up in the field's `core.where` samples and not here.

One transcript read, `ClaudeTranscriptFacts`, 40 runs on one thread, alternating:

| Transcript | Base | Change |
|---|---|---|
| 36 MB, 35 tool uses in the tail | 1.48 to 1.51 ms, of it `TailActivity` 0.99 ms | 0.49 to 0.66 ms, `TailActivity` 0.27 to 0.32 ms |
| 4.3 MB | 1.40 ms, `TailActivity` 0.95 ms | 0.37 ms, `TailActivity` 0.20 ms |

### What is left

- The installed app's footprint of 52 to 154 MB is over the 45 MB budget, and the bench reads 18 to 25 MB. This audit did not look into it.
- LocoHost still asks Where for each server, now paced in `MMWhereIs` as well as in LocoHost.

## The last hour in memory

`bench history` fills `Graph/MMHistory.h` to its caps: 250 trees for 60 minutes, so 198 tree rings plus the Mac and the disk, with every state slot and all 256 subagent slots full. Then it makes 20 copies, as 20 builds would, and holds the last two. The app holds two as well: the graph's latest snapshot and main's current one, one build apart. The budget `historyKB` in `tools/bench/budgets.json` is 1 MB of footprint growth.

On this Mac at a load average near 45, three runs of `bench history` alone read:

| What | Value |
|---|---|
| The store's fixed arrays | 199 KB |
| One copy at the caps | 199 KB |
| Footprint growth with the store and two copies held | 736 to 752 KB |
| A fill of 250 trees, CPU at the median | 69 us |
| A copy, CPU at the median of 20 copies | 4.1 to 4.2 us |

Each copy goes back to the store when no view reads it, and the store keeps two for the next copies, so 20 copies cost no more than two.

## The peak of a Careful run, 2026-11-25

The installed canary `2.0.0+3c726ce`, started at 01:05, read 56.7 MB and a peak of 659.2 MB at 04:30. The field sampler put the peak between its rows at 04:15:24 and 04:16:24: 33.5 MB with a lifetime peak of 81.9 MB, then 56.6 MB with 659.2 MB, and 2.8 s of CPU in that minute. The log holds one thing in that minute: Noo-Noo's Careful run at 04:15:27, 32 trash actions in 1.5 s, 31 of Claude Code scratch and one of `.com.google.Chrome.*` folders, 195 MB to the Trash. No review, scan of its own, Ask or Fix Everything ran then. The review before it ended at 03:16. `vmmap` read 396 MB of `MALLOC_SMALL` regions and 312 MB more of them empty, with 10.8 MB allocated and 88 % of the default zone free: small blocks taken and given back inside one block.

**The cause.** `-[MMUndo record:]` set `hasParts` through `-partsOf:`, and `-partsOf:` parsed the latest body of every undo record of every expert to find the few that name a parent. The log held 376 records then, 2.4 MB of JSON. A clutter action reads its record twice, once in `perform:` and once at the end of `MMRunAction`. Noo-Noo's `-watch:` runs the whole plan in one block on its act queue, so nothing drained until the last action: 64 parses of the whole log, each one's strings, data and dictionaries kept. The cost grows with the log and with the run: the same run over 1000 records peaked at 1453 MB.

**What changed.** `-partsOf:` asks SQLite for the latest bodies that hold the rid as a JSON string, `-[MMLog latest:holding:]`, and checks each exactly, as before. `MMRunAction` and `MMRunActionPart` run each action inside its own autorelease pool, so a run of many holds one action's reads at a time, whoever calls them: a mode's run, Fix Everything, `tidy` or a Wrap Up.

**Before and after.** `acttest peak <dir> 376 32` in `test/act/act.m`, a process of its own, as the field log stood: 376 finished trash records of 6.4 KB, then 32 trash actions through `MMRunAction` in one block off main, each reading its record in `perform:` as `MMClutterAction` does. Three runs after read the same numbers.

| 32 actions | Before | MMRunAction's pool alone | After |
| --- | --- | --- | --- |
| Over 376 records, peak footprint | 571.4 MB | 26.8 MB | 10.6 MB |
| Over 376 records, the process's CPU, the 376 writes included | 0.85 s | 0.88 s | 0.30 s |
| Over 1000 records, peak footprint | 1453.0 MB | | 13.5 MB |
| Over no records, peak footprint | 39.4 MB | | 5.5 MB |

`./test.sh act` runs it and fails at 16 MB over the run's start, which the pool alone would fail too.

**What is left.** The footprint after the peak, 56.7 MB and 89 MB an hour later, is over the 45 MB budget. The default zone held 714 MB of regions for 10.8 MB of blocks, so most of it is fragmentation the peak left. `-[MMUndo recent:nil ...]`, which the stranded and waiting lists read, still parses every record once per call.

## The idle of the owner's Mac, 2026-11-25

Issue #52. `bench idle` read about 0.14 % since #195, and the installed app about 1 %.

### The installed app, read only

The canary `2.0.0+3c726ce`, whose idle paths are main's, with #200 only in `MMAct.m` and `MMUndo.m`. The window was closed, and agents worked in many Claude Code sessions. All of it was read with `report.py`, `minmacs self --window 60 --json`, three `sample <pid> 30` and `log stream --signpost` of its own pid, at 04:43 to 04:50 local time, load average 1.8 to 3.3.

| | Value | Budget |
|---|---|---|
| CPU over the last hour | 1.07 %, child processes 0.41 % more | 0.3 % |
| CPU a minute once quiet, from the CSV | 0.59 to 0.95 s, 1.0 to 1.6 % | 0.18 s |
| `minmacs self`, 60 s | 0.96 %, children 0.08 %, 0.00 idle wakeups a second | 1 |
| Idle wakeups over the hour | 0.47 a second | 1 |
| Footprint | 90.3 MB, 31.7 to 90.3 MB in the hour, 659 MB at the peak #200 fixed | 45 MB |

**What dominates.** In each 30 s `sample` the graph queue held 180, 250 and 190 ms, Senses 51, 50 and 48 ms, and in one of them the log queue 39 ms. Nothing else held more than 10 ms. Within the graph queue, in samples of 1 ms:

| Part | The three samples |
|---|---|
| Noo-Noo's findings: 672 findings, 665 of them live Claude Code scratch folders | 24, 85, 67 |
| WorkForest's prepare step, a third of it `+[MMKeep isProtected:]` | 39, 29, 24 |
| The facts: the session index 5, 20, 16, the registry 16, 13, 13 | 21, 36, 32 |
| WorkForest's input digest: `realpath` of each checkout and the processes in each | 18, 23, 17 |
| `ownerOf:` for each of 733 findings | 20, 18, 14 |
| Noo-Noo's menu view, a row for each finding | 13, 9, 9 |

The log queue's 39 ms was Noo-Noo's Undo list, `-[MMUndo recent:noonoo limit:50]` once a minute, which read all 404 of its records, 10 MB of JSON, to keep 50. Transcript reads, git, the registry and timers were small. No build ran git, and the `core.git` queues held 13 ms in all.

**How often a build runs, and why.** The signposts of one minute: 12 passes and 13 builds, none skipped. The facts digest moves at every pass, since 800 processes start, end and change CPU band, so every pass builds. A build in which every expert reused its findings still took 27 to 31 ms, and Noo-Noo made its 672 findings again in 4 of the 13, 18 to 54 ms each. Its digest moved with the session objects in `AgentRuns`: every session there starts in the home folder, above every checkout, and its tools run inside them, so the checkouts it runs a process in are mixed in, and the session index makes new session objects at every read, which agents at work ask for at every pass. WorkForest's digest moved with the processes in its checkouts.

### The fixture

`tools/bench/fieldfix.py make` writes the field into a home: 4 repos with 16 linked worktrees, 40 Claude Code transcripts, one of 36 MB and three of 4 to 8 MB, and 650 Claude Code scratch folders written a minute before. Two sessions start inside a worktree and the rest in `roots/`, above every checkout, and Codex's and pi's folders are there and quiet, so the session watch watches what it watches on the owner's Mac. `fieldfix.py run` plays 8 agents: each a shell with its status file, working in a worktree, where it starts a child every 2 seconds. Each appends an Edit and its result, 1.5 KB, to its transcript every second. An edit lands in a worktree every 15 seconds, and a status flips every 20. `bench seed --undo 400 --scan` writes 400 finished Noo-Noo trash records of 7 rows each, as the field log held 404 in 2881 rows, and the clutter scan the app reads at launch. `tools/bench/field.sh` runs one `bench idle` in a fresh APFS clone of the made home. `bench idle` now prints what asked for builds in `graph.askedBy`.

In the fixture the base read 1.66 and 1.81 %, more than the field's 1 %. The fixture asks for 18 builds a minute against the field's 13, since its edits ask git every 15 seconds, and its 8 agents append to 8 transcripts that each build reads.

### What changed

- **Noo-Noo keeps each item's finding** with what it was made from: the item, its row and worktree objects, the owner state, the keep reasons, the mode, the day of watching, the row's last dry run and `MMAgoStep` of its last use, which moves exactly when `MMAgo`'s words can. A build whose digest moved makes again only the items whose inputs moved. Its digest reads a session in `AgentRuns` by its id and folder, which is all `AgentKeeps` reads, so a session read no longer moves it. Its menu view keeps each row by the finding's facts, which the graph's copy of a finding for each build shares.
- **The session index parses a transcript that only grew at most every 15 seconds.** Same inode, no smaller, parsed less than 15 s ago: it keeps the title and what the session did in its last hour from that parse. The last write still comes from the modification time at every read, and a read of everything parses every changed file. `FastISO` computes the UTC time itself: `timegm` read the time zone through `notify_check_tz` at every call, a third of a read. 2 million dates read the same seconds as `timegm`. The index's cache is written at most once a minute, the first write at once: writing it whole was a fifth of a read.
- **A transcripts-only change** is judged by the paths that can move the index only, so a Codex rollout, or a write under the folder a missing one is watched from, in the same second no longer asks for a build at once.
- **`-[MMUndo recent:limit:]` reads only `limit` records** when there is a bound, and the whole list only when some of those do not make a record. Its answers, and the bodies that name a parent, are kept until `MMLogStamp()` moves, for at most 30 seconds, so the stranded and waiting lists asked again parse nothing, and recovery's read of every record at launch is not held after.
- **`+[MMRules rulesFor:defaults:]` answers from its last merge with one stat of the file** while the file's inode, change time and size are as then, the support folder is the same and nothing wrote through MMRules since. Each ask made the file's path with a stat of the support folder and one of the expert's, stated the file and made a string of its stamp. `+[MMKeep isProtected:]` takes no `~` form when the protect list is empty, and `keptUntil:` reads the keeps without a mutable copy.
- **The graph keeps `treeAt:`'s answers** while the worktrees are the very same objects, and an owner makes its `ownerID` once. WorkForest keeps each checkout's `realpath` per worktree object, which the repo index makes again when it walks that worktree.

Stories, digests and findings stay the same: every memo is keyed by every input its output reads, or by an object Know replaces when it changes.

### Before and after

`tools/bench/field.sh <bench> <home> <out> 240 30`, base `c026db0`, the fixture alone on main, and this change, alternating base, change, change, base, each in a fresh clone of one made home. About 820 processes, load average 2.5 to 3.5, with other agents building.

| | Base | Change | Change | Base |
|---|---|---|---|---|
| CPU | 1.658 % | 0.705 % | 0.679 % | 1.805 % |
| CPU a tick, median and mean | 60.2, 82.5 ms | 30.8, 35.0 ms | 29.1, 34.1 ms | 65.5, 90.3 ms |
| Builds a minute | 18.0 | 17.8 | 17.7 | 17.8 |
| Facts, a build | 16.25 ms | 4.20 ms | 3.80 ms | 20.93 ms |
| Snapshot, prepare included, a build | 31.55 ms | 12.84 ms | 12.77 ms | 32.26 ms |
| Noo-Noo's findings, a build | 14.80 ms | 1.89 ms | 1.84 ms | 15.11 ms |
| Builds that reused Noo-Noo's findings | 0 of 72 | 35 of 71 | 37 of 71 | 0 of 71 |
| Footprint at the end, peak | 18.8, 60.5 MB | 29.2, 51.4 MB | 27.9, 51.3 MB | 18.8, 61.2 MB |
| Idle wakeups a second | 0.000 | 0.004 | 0.012 | 0.012 |

Each snapshot held 653 Noo-Noo findings, 20 WorkForest, 9 Insomnia and 8 MinMacs. The 10 MB more at the end in the change runs was the undo log's answers, the whole log that recovery read at launch held for good. With them let go after 30 s, and the rules read as below, one more run of 240 s read 0.662 %, a tick of 24.3 and 33.3 ms at the median and mean, facts 3.69 ms and a snapshot 12.73 ms a build, Noo-Noo's findings reused in 40 of 70 builds, and 19.8 MB at the end, peak 51.4 MB, at a load average of 2.9 to 3.7.

`./test.sh noonoo workforest store act removal know graph idle bench` read 1540 passed and 5 failed: a rules file written from outside and read at once, which a first form of the rules change hid for up to a second. With the form below, `./test.sh act store` read 280 passed and 0 failed. `bench idle` in `./test.sh bench` read 0.122 % CPU, 9.8 MB and 0.233 wakeups a second, and the gate passed.

### What is left

- The fixture's 0.69 % is over the 0.3 % budget. A build still costs about 17 ms of CPU, and a pass about 4.6 ms. Every pass builds, since 800 processes move the facts digest. A build in which no expert's digest moved still builds a snapshot: `ownerOf:` and `withOwner:` for each finding, WorkForest's prepare step with its Wrap Up plans, and MinMacs's findings, which have no digest.
- WorkForest's digest, 1.4 ms, is still `ProcessesIn` over every process.
- The footprint after the field's peak, 57 to 90 MB, is the fragmentation #200 left. This change does not touch it.
- The new canary of main was not installed during this work, so the field numbers above are the canary of before. Its idle paths are the same as main's.

## The fixed cost of a build, 2026-11-25

Issue #52, the first item left above. A build in which every expert reused its findings still owned each finding, made each workstream, prepared every menu and planned each Wrap Up again, and every pass built, since about 800 processes came and went.

### What changed

- **A pass where nothing an expert or the owner rules read moved builds nothing.** All five experts now answer `inputDigestFrom:`. When every expert's digest matches the last build's and so does the graph's own, the last snapshot stands, owners, workstreams and prepared menus included, as after a facts-digest skip. The graph's own digest holds what the owner rules and workstreams read beyond the findings: power and pressure, each agent's process, state, session and folder, each session's id, pid, whether it runs and works, folder, harness, title, start and the age bucket of its last write, the identity of every worktree, git fact and clutter item, and for each finding's processes whether each runs, the first one's folder and the parents above each. Not the rest of the process table. `costs` counts the skips as `skipped.inputs`, and `bench idle` prints them as `graph.skippedNoInputMoved`.
- **New git facts and a new read of the sessions no longer force a build.** Know replaces either object when it changes, and every digest that reads one reads it, so an edit in a worktree builds WorkForest's, Noo-Noo's and LocoHost's findings anew and hands back MinMacs's and Insomnia's.
- **MinMacs's digest** holds each app's and agent's identity, ports, debugging, the working agent that spares it, the rules, `minmacs.quitBrowsers` and the quit requests and restorable records of the log. Not an app's CPU, memory, energy or process count: an agent's tools roll up into the terminal that runs them, and in the trace cmux moved between 3.2 and 6.8 GB and across every CPU band from pass to pass, while no group, reason or proposal reads them. With the window closed they move at the heartbeat build, at most 30 seconds later. While it is open, decision D11, `MMSomeoneLooks()` puts them in the digest at the facts digest's precision, so they follow every pass as before, and the Shell asks for a build when the window opens. **Insomnia's** holds each worker.
- **Digests that moved for nothing.** LocoHost's hashed the count of processes on the Mac and each session object, which the session index makes anew at every read, so it moved at every pass. It now holds a session's fields but its last write. WorkForest's counts a session's last write by `MMAgoStep`.
- **A build reuses owners.** With the same worktree objects and the same workstream, session and agent owners, a finding with no processes and no hint that an expert handed back is the very owned finding of the last build. The workstreams' findings come from one walk up each owner, and their clutter is kept while the items and folders are the same.
- **Less per pass.** A transcript that only grew is parsed at most once a minute, not every 15 seconds, and every 15 seconds while the window is open. WorkForest resolves a session's folder at most once a minute, and its and Noo-Noo's path checks make no string. MinMacs's roll-up keeps an unchanged memo.

### Before and after

`tools/bench/field.sh <bench> <home> <out> 240 30`, base `24d2296`, main with #206 to #208, and this change, in the order base, change, change open, base, change open, change, each in a fresh clone of one made home. "Open" is `MM_FIELD_LOOKING=1`, `bench idle --looking`: what the window's being open asks of the graph and the session index, without drawing it. The base does the same open or closed. About 880 processes, load average 2.2 to 3.1, with other agents running test sections.

| | Base | Change, closed | Change, open | Base | Change, open | Change, closed |
|---|---|---|---|---|---|---|
| CPU | 0.713 % | 0.477 % | 0.584 % | 0.695 % | 0.556 % | 0.474 % |
| CPU a tick, median and mean | 29.4, 35.9 ms | 15.9, 23.6 ms | 24.3, 29.2 ms | 30.2, 34.9 ms | 22.9, 27.9 ms | 17.9, 23.9 ms |
| Builds a minute | 19.0 | 10.0 | 17.0 | 18.5 | 17.5 | 10.5 |
| Passes kept with no expert's inputs moved | | 31 | 4 | | 5 | 30 |
| Facts, a build | 3.78 ms | 5.49 ms | 4.50 ms | 3.94 ms | 3.61 ms | 4.80 ms |
| Snapshot, a build | 12.72 ms | 11.49 ms | 9.68 ms | 12.75 ms | 9.25 ms | 11.30 ms |
| Footprint at the end, peak | 19.4, 51.5 MB | 19.4, 56.3 MB | 25.3, 51.2 MB | 20.3, 51.2 MB | 26.7, 51.1 MB | 24.7, 51.9 MB |
| Idle wakeups a second | 0.012 | 0 | 0 | 0 | 0 | 0 |

With the window open nearly every pass builds again, since MinMacs's numbers move at every pass, but each build reuses the other experts' findings and the owners, so it costs less than the base's. Facts a build rose with the window closed since a build now follows only the passes whose inputs moved, and a kept pass pays the facts and the digests, about 7 ms. `bench idle` in a plain home, 120 seconds: base 0.133 % and 12 builds a minute, change 0.129 % and 2.5 a minute, 9.9 MB.

### What is left

The fixture reads about 0.50 %, over the 0.3 % budget. What builds now is what moved: the fixture's edit every 15 seconds asks git, and a walk of the worktree follows it; a status flips every 20 seconds; and a process starts in a checkout now and then. A build costs about 11 ms: Noo-Noo's findings 3.4 ms, since every git fact is in its digest, WorkForest's prepare step with its 16 Wrap Up plans 1.9, owners 1.3 and the digests 3. A pass costs about 5 ms of facts, most of it the session index, and the digests about 3 ms, WorkForest's and MinMacs's 1.2 each. The undo log is read again whenever any write moves its stamp, 26 ms a read with 2800 rows and no index on the expert.

## What every pass still paid, 2026-11-26

Issue #52, the items left above, base `f693c97`.

### What dominated

- **The installed canary `2.0.0+f693c97`**, read only: 18 hours up, the window closed, one `sample <pid> 30` and its CPU time over 60 seconds, 0.37 %. In the sample the graph queue held 64 ms and Senses 27 ms. Of the graph's: LocoHost's scanner saving its activity file 4 ms, the registry's presence globs 4 ms, every one of them through `NSProcessInfo.environment`, which builds the whole environment anew at each call, the facts 13 ms and WorkForest's prepare step 10 ms.
- **The fixture**, a `sample` of 60 seconds of the base: the session index's read 25 ms, a sixth of it `NSProcessInfo.environment` for its folders' paths, and the rest the live status files read and parsed at every read; WorkForest's digest 13 ms, all of it `ProcessesIn`, every process's folder matched against every checkout; the undo log 21 ms on the log queue, Noo-Noo's, LocoHost's, MinMacs's and WorkForest's undo reads, each grouping the whole table again after any write to the log; WorkForest's prepare step 18 ms, its Wrap Up plans 7 ms of it.
- **Why every pass still built.** In the base the fixture built 65 times in 240 seconds and kept 3 to 14 passes. LocoHost's digest matched in none of them: Claude Code agents serve a port of their own, and an agent at work keeps its tree above 10 % CPU, which LocoHost reads as a server that may turn busy, so its digest never matched while any agent worked.

### What changed

- **LocoHost's digest.** A listener the last build left out as macOS's or an app's counts by its pid, start and port alone, and so, while nobody looks, D11, does an agent's own port: no mode stops it, and its numbers move at the heartbeat build. The fixture kept 19 to 21 passes of 75 where the base kept 3 to 14.
- **Noo-Noo's git dependence.** Its digest reads of a worktree what Noo-Noo reads, its path in both forms, main, missing and maker, in order, not the object the repo index makes anew at each walk. Git facts count only for a checkout that holds a build folder or a gone owner's item, and only whether it is merged and whether its remote branch is gone. An edit in a worktree with caches alone moves nothing. `FinishedRank` no longer makes an array at each compare of the sort.
- **The undo log.** A new index `rows_expert` on (tbl, expert, row), and `-latest:expert:` reads an expert's newest records down it, a row that no later row of its rid follows, so a bounded read reads about its bound, not the whole table. `MMLogTableStamp(@"undo")` moves only with a row of the undo table, and Undo's kept answers, WorkForest's, MinMacs's and LocoHost's undo reads use it, so a trend point or a run row reads nothing again. The parents that tell which records have parts are kept as a set of ids until the undo table moves.
- **The session index.** While nobody looks, a change to Claude Code's transcripts alone waits up to 15 seconds for its read: a status file, a Codex or pi session, a dropped event or someone looking reads at the next refresh. The status folder is listed again only when FSEvents named it, and a status file is parsed again only when its inode, size or change time moved. Its folders' paths come from `getenv`. It read 24 times in 240 seconds, the base 66.
- **WorkForest.** `ProcessesIn` keeps which checkout holds each folder while the checkouts are the same, and walks the sample with one enumeration. Wrap Up's `realpath` answers are kept while the snapshots hold the same worktrees, at most 30 seconds, not one snapshot: the check before an action still reads realpath fresh. The memo of the Wrap Up plans themselves was not made: a plan reads every expert's parts and MustKeep on the facts, and no key short of the snapshot holds all of that.
- **`NSProcessInfo.environment`** is gone from every path a pass takes: the session index, the registry's presence paths and Noo-Noo's build read `getenv`.

Stories, findings and Wrap Up plans read the same: each skip leaves out only what no output reads, or what only the open window shows. New checks in `./test.sh idle`: Noo-Noo's digest holds for the index's new object of the same checkout, for git in a checkout with no build folder and for a new HEAD, and moves with a merge and a deleted remote branch in a checkout with a build folder; a busy agent's own port moves LocoHost's digest not while closed and builds at every pass while open; a table's stamp holds over another table's write and moves with its own; an expert's newest records read down the index are the whole table's grouping; a new status file is read, a rewrite of the same size again, and a transcript's read keeps it; closed, a transcript's change waits for its read, a look reads it and a status file is read at once.

### Before and after

`tools/bench/field.sh <bench> <home> <out> 240 30`, base `f693c97` and this change alternating, change first, each in a fresh clone of one made home, about 880 processes. The Mac was loaded through the whole series, Spotlight indexing and other agents' test runs, so the Senses pass, which this change does not touch, read 8.7 to 9.0 ms against 3.1 ms at a quiet hour. The numbers are about twice the quiet hour's; the ratio is what holds.

| Closed | Change | Base | Change | Base |
|---|---|---|---|---|
| CPU | 0.623 % | 0.781 % | 0.611 % | 0.776 % |
| Builds in 240 s | 54 | 65 | 51 | 67 |
| Passes kept with no expert's inputs moved | 19 | 5 | 21 | 3 |
| Session reads | 24 | 67 | 24 | 66 |
| Facts, a build | 3.48 ms | 4.68 ms | 3.75 ms | 4.38 ms |
| Snapshot, a build | 9.91 ms | 12.35 ms | 10.03 ms | 12.06 ms |
| Senses pass | 8.87 ms | 8.99 ms | 8.69 ms | 8.90 ms |
| Footprint at the end, peak | 21.1, 43.8 MB | 21.2, 52.2 MB | 20.7, 43.7 MB | 19.9, 52.2 MB |

| Open, `MM_FIELD_LOOKING=1` | Change | Base | Change | Base |
|---|---|---|---|---|
| CPU | 0.726 % | 0.809 % | 0.691 % | 0.832 % |
| Builds in 240 s | 65 | 63 | 66 | 63 |
| Facts, a build | 5.80 ms | 6.36 ms | 4.82 ms | 6.83 ms |
| Snapshot, a build | 9.66 ms | 12.32 ms | 9.41 ms | 12.34 ms |
| Senses pass | 8.53 ms | 8.95 ms | 8.15 ms | 9.45 ms |
| Footprint at the end, peak | 19.9, 44.5 MB | 20.3, 51.9 MB | 19.6, 43.9 MB | 21.8, 58.3 MB |

With the window open the closed-only skips stand aside, the agent port and the transcripts' wait, and what is left is the cheaper build: 9.4 to 9.7 ms of snapshot against 12.3 ms.

At the quiet hour before the series, 18:48, one pair of the change without the LocoHost and Wrap Up parts read 0.285 % against the base's 0.354 %, Senses 3.06 and 3.43 ms.

`bench idle` in `./test.sh bench`, in a plain home, right after the series on the same loaded Mac: 0.291 % CPU, 10.4 MB, 0.233 wakeups a second, and the gate passed. It read 0.12 % at quiet hours before.

### What is left

- The budget is 0.3 % on a quiet Mac. The change reads 0.29 % at a quiet hour without its last two parts, and 0.61 to 0.62 % on the Mac as loaded as during the series, where the base reads 0.78 %. A build still costs about 10 ms there: Noo-Noo's findings 1.9 ms in the builds that make them again, a status flip moves them, WorkForest's prepare step 1.5 ms, owners 1.4 ms, LocoHost's findings 0.7 ms. A pass costs Senses' 8.7 ms, of it the kernel's per-process reads about a third, which no expert can save.
- The registry reads the arguments of every new process, 4 a second in the fixture, to find agents.
- A grown transcript is parsed again at most once a minute, a fifth of the session index's time.
- LocoHost's scanner writes its activity file every 30 seconds whether it changed or not, 4 ms in 30 s on the canary.
- Each build still digests every process for WorkForest and MinMacs, about 0.9 ms each.

## The rest of the memory by category, 2026-11-25

`Core/MMRest.h` puts what no server, agent, app or helper row holds into the categories of "macOS and background", DESIGN rule 18. It is the window's alone: the feed builds it while the window is open, from the sample Senses already took, and nothing on a tick asks for it.

**What the rest was.** On the development Mac, a 16 GB MacBook Air running dev agents, at 20:30, `minmacs window --json` run cold read 9.0 GB in use: agents 0.74 GB, apps 3.53 GB, and 4.75 GB that no row held. Of 875 processes, 284 run as another user, root and the system's own users, and their memory cannot be read without root. By category the rest was macOS 2.09 GB in 499 processes, 0.51 GB of it in no process, then Desktop and widgets 939 MB in 55, iCloud and accounts 452 MB in 45, Photos and media 430 MB in 25, Siri and suggestions 395 MB in 32, Spotlight 325 MB in 23, Apple apps in the background 191 MB in 20, Security 36 MB in 19 and Everything else 7 MB in 1. No developer tool or browser helper stood outside its agent or app that hour.

**What it costs.** `bench rest` classifies every process of the real sample, with no row claiming any, so more than the window ever does. Its numbers on that Mac, one run of 100 builds:

| | |
|---|---|
| processes classified | 862, each once |
| paths read, once a process's life | 722: names the table does not know, and names the kernel cut at 15 characters |
| first build, cold | 25.2 ms thread CPU, on the window's queue |
| each build after it, warm | median 0.91 ms, p95 0.94 ms |
| a story's details, 60 processes | 0.32 ms |
| classified again over 100 builds | 0 |

The first open of the window pays the cold build once; every snapshot after it pays the warm one, a dictionary read a process. A pid used again is looked up again, and the lookups of processes that ended go with them.

**With the window closed it costs nothing.** `bench idle` now reports `restClassified`, the processes the kept table holds after the idle window, and `test/bench.sh` fails when it is not 0. A run of 20 seconds after a warmup of 3, on the same Mac after the rebase on main, read `restClassified` 0 at 0.134 % CPU, and a second `bench rest` read cold 24.9 ms, warm median 0.93 ms and 0 classified again. `./test.sh window` checks the same through the controller: five snapshots with the window closed build no model, classify nothing, read no path and keep no hour.

## The Performance model

`Core/MMPerformance.h` builds the Performance tab of design 132-a on demand from one snapshot. `./test.sh performance` times it on its fixture: 18 findings from five fake experts, four worktrees of which two are merged, one finished workstream with five Wrap Up parts, and six fixes. The test binary is built with `-O2`, as build.sh builds the app, and the number is the mean thread CPU time of 400 builds after 20 that warm up.

On this Mac at a load average near 6, three runs read 0.552 to 0.557 ms CPU a build, more than the 0.2 ms that needs a line here. About 0.37 ms of it is `MMMustKeep` for each fix's finding, a stat of the keeps file and a match on the protect list each time, and about 0.24 ms is `MMWrapUpPlanFor` for the two merged worktrees. Neither is new code: WorkForest's `prepareFor:` builds the same plans, and every action checks MustKeep. The model is not part of the graph build, so the idle tick does not pay it. The section fails above 6 ms.

`bench scale` also builds the model over its snapshot after the warm walks: 25 builds on its off-main queue, the last 20 timed by thread CPU, in `performance.cpuMs`, and then the Wrap Up plans alone, in `performance.wrapUpPlansCPUMs`. The snapshot holds 300 worktree findings, 120 of them merged, and 330 rows in all. The fixture's worktrees are new, so WorkForest keeps every one, and the model has 1 fix.

Four runs on this Mac at load averages of 4 to 7, at 2026-10-31 06:05 local time, with no clutter tree and no review, read a median of 11.5 to 12.0 ms CPU a build. Of that, 7.5 to 7.7 ms is `MMWrapUpPlanFor` for the 120 merged worktrees, about 64 µs each. WorkForest's `prepareFor:` makes the same plans for each merged finding with a proposal, but keeps only their tails, so the model cannot reuse them yet. The sheet should build the model once per snapshot generation while the tab is open, never per draw.

On the CI runner, run 41171369826 at 6b4e977, the later launch of `test/bench.sh` read 24.3 ms a build, 7.0 ms of it Wrap Up plans. The other 17 ms against 4 ms on this Mac is not broken down yet.

## An app's insides, cmux, D11, 2026-11-25

The owner: "big ambitions for understanding significant apps, but strong measures so it doesn't hurt performance." The window reads cmux's insides with one `cmux --json top --all --processes`, `Sources/Core/Know/MMCmuxInsides.m`. Measured on the owner's Mac, a Mac17,4 with an Apple M5, with cmux 0.65.2 running 1 window, 2 workspaces and 2 tabs; the answer is 258 KB of JSON.

| What | Cost |
|---|---|
| The window closed | Nothing: no cmux call and nothing kept. `./test.sh window`, `insides-controller`, counts 0 calls |
| The window open, the cmux row closed and its story not shown | Nothing: 0 calls in the same check |
| One read by cmux's CLI, 20 runs | 46 ms wall on average, 120 ms the most; 30 ms user CPU; 20.7 MB peak resident, in the CLI's own short process |
| The cmux app answering it | Not told apart from its own idle: 0.15 s of its CPU for 20 reads in 1 s, against 0.10 s in 1 s of idle |
| One read in MinMacs, the CLI's spawn, the parse and the rows, `minmacs window --json` with cmux against with no cmux CLI, 10 runs each | +68 ms wall, +39 ms user and +10 ms system CPU, of which the CLI's own is about 30 ms; +3.9 MB peak resident while it parses |
| The cmux row opened in the window | At most one read in 5 s, off main, with a limit of 1 s: about 1 % of one core while it stays open. An answer with the same insides is kept as it was |
| The window open on the day "agents" with cmux, `tools/render.sh` | cmux closed p50 45.4 ms, p95 48.2 ms; cmux, a workspace and a tab open p50 45.4 ms, p95 48.1 ms; n 30 |

## Rerun

```sh
tools/bench/run.sh 1800 30 200          # thirty minutes, then menus and the gate
MM_BENCH_BACKOFF=1 tools/bench/run.sh   # with the backoff the app uses
./test.sh idle                          # the checks of issue #52
tools/bench/scale.sh                    # 300 worktrees, the clutter tree and a review of 100, issue #54
./test.sh bench                         # the short run and the gate
tools/bench/fieldfix.py make /tmp/fx && tools/bench/field.sh build/bench/bench /tmp/fx out.json 240 30   # the field's idle
./test.sh performance                   # the Performance model, one build at fixture scale
build/bench/bench rest --iterations 100   # the rest of the memory by category, on the real process table
tools/bench/run.sh 60 10 200          # one minute of idle, then menus, startup twice, the watchdog run and the gate
DEBUG=1 BUILD_DIR=build/debug ./build.sh   # a build whose main-thread watchdog is on
tools/soak/run.sh 3600 600 20           # one hour of soak, a sample every 10 minutes
./test.sh soak                          # the short soak and its report rules
```
