# LocoHost

Localhost servers on the shared core, issue #22. LocoHost lists every server, says where it runs and who uses it, and stops what nobody needs. It reads processes, sockets, args and cwd from the Senses sample in `MMFacts`, agents from the registry, sessions from Know and places from Know's Where. Reviews go through the Core broker, and stops through `MMRunAction` and `MMUndo`. It never samples, scans or asks the model on its own.

| File | What it holds | Ported from LocoHost 0.1 |
|---|---|---|
| `MMLHHost.h/.m` | The host model, its words, and the menu, card, badge and accessibility state as specs. Pure, so `tools/render.m` draws it from fixture hosts | `LHHost` in `Ports.h`, the menu and card code in `main.m` |
| `MMLHScan.h/.m` | Hosts from the facts: listeners, the process tree, launchers, clients, connections, activity, rules, the repo index's worktrees and git facts, and the allowlisted project files | `-[LHScanner sample]` in `Ports.m`, `Rules.m`, `Project` in `Intel.m` |
| `MMLocoHost.h/.m` | The `MMExpert`: findings, the mode and manual keep checks, the stop action, rules, the review request, the menu view, and what wakes a review in the app | `Candidates`, `MustKeep`, `Plan`, `AutoStop` and `watchEvents` in `main.m` |
| `MMLHCLI.m` | The verbs | `RunCLI` in `main.m` |
| `MMLHPorts.h/.m` | The port probes for `free`, `ready`, `who` and restore. `free` passes over every port a stop that can still be undone needs back | `RunCLI` in `main.m` |

## Findings

One finding per listening process, kind `server`, id `locohost:server:<stableKey>`. Decision 8 sets the stable key: the project folder and the package.json script, such as `~/code/app#dev`, else the folder and the port. A second server with the same key adds its port. The instance key is `pid:start`. The fingerprint holds the instance, the state, whether a client has it open, duplicates, the protect list, whether its agent session is fresh, and how long it has been quiet, in the graph's age buckets. The finding's facts are the whole host as JSON, for `--json` and the menu. The proposal is Stop Server, reversible by restart.

A listener that the registry knows as an agent, by its command line as `-[MMRegistry rowMatching:sample:]` reads it, or that is an agent's own process in `MMFacts.agents`, is that agent's own port, kind `agent`. Claude Code is one: its binary is named by its version, such as `2.1.331`, and it listens on a local port. Its framework and its `agent` are the registry's name, so it reads ":49210 Claude Code", `agentPid` is the agent's pid and `agentTitle` its session's title from Know. Its launcher is who started the agent, and never the agent itself. MinMacs's agent finding names the same ports in its `ports`, so each row names the other.

## The idle tick, issue #52

- `inputDigestFrom:` digests what the hosts are built from: the listeners and the connections to or from a listening port, each listener's tree with each process's start, a CPU band and its memory in 16 MB steps, the parents above it, each agent and its state, each session's id, pid, folder, harness, title, live status and start, and the worktree and git objects. Not a session's last write, which an agent at work moves every second, nor the count of processes on the Mac: an age moves at the heartbeat build, at most 30 seconds later. When it matches, the graph hands back the last findings. A server tree at 10 % CPU or more always builds, since two busy samples in a row mark a server busy, and so does a server that still waits for its first place. Issue #52: a listener the last build left out as macOS's or an app's counts by its pid, start and port alone, and so, while nobody looks, D11, does an agent's own port, such as Claude Code's: no mode stops it, and an agent at work keeps its tree above 10 % CPU, which built at every pass. Its numbers move at the heartbeat build, and at every pass while the window is open.
- Know's Where works out a new place in the background on every call. A rebuild asks it once a minute per server, and once more 10 seconds after the first ask, and reuses the last answer in between.
- The stopped records come from the undo log only after `MMLogStamp()` moved. `MMLHQuote` makes its character set once, and the env lookups use `getenv`.

## Keeps

- **Every mode.** An agent's own port, whatever the port: a stop would end the agent. The rule `locohost.not-a-dev-server` keeps it before the model too. Not a dev server, protected, used within the quiet threshold, younger than 30 minutes, or its agent session active in the last hour. A server that restarted since the plan cannot be verified, so it stays.
- **The review.** Used after the review. Core adds no review, a failed review, an old review, a changed fingerprint, a timed keep and the `protect` list.
- **Proactive.** A live agent above it, or quiet for less than six hours.
- **Judged evidence.** A judged keep with evidence stays in every mode, and the plan says what the evidence is.
- **Manual.** An action the person asks for only checks that it is still the same server.

SIGTERM goes first. `MMStopKill` reaches only what got SIGTERM on an earlier request, which Core records in `core/term-sent.json`. The stop record holds the command, the folder, the port and the framework, so `restore` and `restart` start it again through `MMUndo`.

## Git and the worktree card

`MMLHGitOf` in `MMLHScan.m` finds a server's checkout in `MMFacts.worktrees`, else through `-[MMRepoIndex worktreeAt:]`, and its git facts through `-[MMFacts gitFor:]`, else `-[MMRepoIndex factsFor:wait:NO]` for a checkout under the roots. A checkout outside the roots gets only its branch from its `.git` files: asking for its facts ran seven git commands for each such server, which the bench read as wakeups, and WorkForest has no card of it to link to. LocoHost reads no git file and runs no git. A folder no walk covered is looked up in the background, so a rebuild never waits on its `.git` read. The host keeps the repo, root, subdir, branch, worktree, the last commit's time and whether the worktree is merged.

A server's card names its worktree and whether it is merged, such as "checkout-flow, merged" or "acme-web, main checkout". When WorkForest has a finding for that checkout, the fact is a link row that opens WorkForest's card of it. The kit and the shell do the opening, as for every expert. Without WorkForest the card shows the same words as a plain Git fact.

## What the review gets

The routine schema in LocoHost's words: `in_use`, `idle` and `unsure`. Per server: ports, bind, kind, framework, the command line redacted and cut at 400 characters, the project, branch and worktree, the launcher, the agent, whether its parent exited, uptime, CPU now, memory, process count, connections and new connections, clients, busy, minutes since activity, minutes watched, minutes since the repo was touched, protected, duplicates, the quiet threshold, waste as CPU minutes, an energy rank and memory held, and for dev servers the project files and the agent session.

The project files are the package.json name, description and script, the README's first heading and paragraph, the mix.exs app, and the names of config files. The session is the agent, the title, when it started and was last active, and how it matched. The first prompt, the transcript path, `.env` files, other file contents and the environment are never read or sent. Core's `MMCompactFacts` redacts and clips every string again. docs/PRIVACY.md lists each field, and `./test.sh docs` checks that list against the code.

Two rules decide before the model: `locohost.not-a-dev-server` keeps services, high-port listeners and an agent's own port, and `locohost.in-use-now` keeps a server with a new request or real CPU work right now.

## Verbs

Registered through `MMExpert` as `MMVerbSpec`. The 2.0 verbs are `hosts [port]`, `where <port>`, `review` and `restore [record id|port]`. The 1.x verbs keep their names and options, so `locohost list` and the rest work when the binary runs as `locohost`: `list`, `who`, `explain`, `ready`, `free`, `waste`, `summary`, `auto`, `mode`, `idle`, `close-idle`, `close`, `open`, `stopped`, `restart`, `keep` and `rules`. A verb whose usage starts with `locohost ` is one of those. Every verb takes `--json` and `--dry-run`.

The verb block reads its words from `-[MMArgs all]` and prints through `MMArgs`, so a verb handed to the app over core.sock prints in the person's terminal. `test/locohost/lhcli.m` runs the verbs through the real registry, as the app does. `legacyName` is `locohost`, and `openURL:` handles `locohost://review` and `locohost://close-idle`.

A verb reads `MMArgs.snapshot`, or `MMArgs.settledSnapshot` when it reports CPU or new connections. In the app that is the current snapshot. In the CLI, Sources/CLI builds it from its cold fact source, `MMColdFacts`, which takes a sample a second after a first one that every expert saw, as 0.1 did. LocoHost has no fact source and never samples. Actions run on `no.guerrilla.minmacs.locohost.act`, never on main.

`minmacs help` lists only the 2.0 verbs that `minmacs` runs. `locohost help` lists the 1.x verbs too.

## In the app

`main.m` registers `MMLocoHost.shared` through `MMRegisterBuiltInExperts`. `MMRegisterExpert` ignores a second call with the same id. After the graph builds its first findings, LocoHost observes snapshots on main. The watch reads the mode and `locohost.reviewMinutes` from the view `prepareFor:` made on the graph queue, so main reads no pref, and a snapshot with nothing prepared wakes nothing. A review wakes on the `locohost.reviewMinutes` schedule, 60 by default, for a dev server new for two minutes, at one, three and seven days of uptime, and on memory pressure. After a new review the mode's plan runs through `MMRunAction` and one `MMNotify` says what it did. The newest review is read from the log at most once a minute and handed to the graph with `saveReview:`.

## Left open

- The project files are read by LocoHost through Core's fact cache, from an allowlist. They belong in Know.
- The HTTP title probe of 0.1 is gone, so page titles are not shown or sent. A probe would belong in Senses.
- Energy is a rank, as DESIGN.md asks. `idleEnergyWh` is gone from `--json`, and `energyRank` is there in its place.
- `viewFor:` on main reads no file and no log. Each finding carries its timed keep in its facts, and Recently Stopped is read from the undo log in `findingsFrom:` on the graph queue. Go To runs `MMGoTo` on `no.guerrilla.minmacs.locohost.go`. A verdict shows only for the server instance it judged, through `MMLHVerdictFor`.
- The shell builds the shim for the `locohost` name. LocoHost only registers verbs, so `minmacs list` and other generic 1.x names are the registry's to scope.

## Legacy fixes 43 to 48

| Issue | What 1.2.1 fixed | Here |
|---|---|---|
| 43 | A choice for one app removed shared patterns | Protect toggles only this port's own entry, through `-[MMRules set:value:inList:key:]` |
| 44 | ignoreServing did not match wildcards | Every protect and ignore list matches through `MMRules`: exact, a trailing `*`, or `*text*`. `ignore.devApps` uses `Docker*` and the like |
| 45 | New defaults reached only old files | `MMRules` merges new defaults on every load and keeps a removed default out |
| 46 | CI did not run the tests on fixtures | `test/locohost.sh` runs in `./test.sh`, with fake claude, codex, tmux and cmux, and skips no check |
| 47 | The README did not match the code | This file lists the verbs and facts from the code |
| 48 | Registry rows declared `socket_activity`, which no detector reads | The same change on main: the rows and the schema drop it. LocoHost decides socket activity from Senses' sockets |

## Investigate, issue #35

The card of a dev server with a folder offers "Investigate…" after its main actions, so it often sits under More. The view carries each finding's last run from `MMInvestigations`, read from memory, and the card's note shows its answer. The action goes to `-[MMInvestigations ask:snapshot:confirm:failed:]`, which shows the cost and the model before anything runs. `Sources/Core/README.md` says how the run is scoped.
