# Insomnia

Keeping the Mac awake while an agent works, and letting it sleep when nothing does. Issue #31. Ported from Insomnia's one `main.m`. The expert reads agents and sessions from the snapshot and power, lid, heat and network from `MMPower`. It holds the Mac awake through Core's `MMAwake` and writes the lid override through Core's `MMLidOverride` inside `MMRunAction`. It never samples, scans or runs a process itself.

| File | What it holds | Ported from |
|---|---|---|
| `MMInsomnia.h` | The prefs, guard clocks, input, state, view and the expert | |
| `MMINGuards.m` | Prefs, the guard clocks, the pause reason, the input from facts and `MMINDecide`. Pure | the pref getters, `-syncLid`, `-pauseReason`, `-evaluateAgents` |
| `MMINMenu.m` | The data classes, the menu, the cards and the accessibility state as specs. Pure, so `tools/render.m` links it | `-showMenu`, `-agentsLine`, `-refreshIcon` |
| `MMINServing.m` | Server Mode's and the remote hosts' sections, sentences, cards and words. Pure, so `tools/render.m` links it. `MMINDecideServer` and `MMINServerPause` sit in `MMINGuards.m` | new |
| `MMINActions.m` | The lid write, the hold and the setting, each an `MMAction` | `-enableLid:` |
| `MMInsomniaExpert.m` | Findings, the pass on `no.guerrilla.minmacs.insomnia.power`, the lid and setting actions, the menu glue and `openURL:` | `-apply:`, `-reconcile`, `-syncLid`, `-enableLid:`, the URL commands |
| `MMINCLI.m` | The verbs `awake` and `insomnia` | the URL scheme |

## What it decides

- **Decision 4.** Awake While Agents Work starts on and Keep Mac Awake starts off. The Mac stays awake only while an agent works, from the first launch.
- **One pair per pid.** Each working agent gets its own `PreventUserIdleSystemSleep` and `PreventSystemSleep` pair, through `+[MMAwake holdFor:reason:]`. The pair ends on that pid's exit, by kqueue, before the next pass.
- **The quiet period.** An agent that stops keeps its pair for `insomnia.agents.quietMinutes`, 10 by default, unless it exits first. Waiting on the person and Claude Code's `shell` status count as stopped. Turning the mode off forgets when each agent last worked.
- **Manual wins.** With Keep Mac Awake on, one pair for MinMacs itself holds the Mac awake, and no agent needs its own.
- **Low battery.** On battery at or below the battery guard, 20% by default, agent holds end. Keep Mac Awake stays, since the person asked for it.
- **Holds a script asks for.** `minmacs insomnia hold <pid>` and `-[MMGraph holdAwake:pid:]` hold the Mac awake until that process exits.
- **The lid override.** Live while something holds the Mac awake, lid mode is on, the Mac has a battery and no guard pauses it. The guards are Insomnia's, unchanged, and pause only the override, only on battery: the battery at or below 20%, unplugged past 2 hours, offline past 15 minutes, and hot with the lid closed. The heat pause holds until the lid opens or the charger returns. The unplugged and offline clocks and the heat hold live in the prefs, so they survive a relaunch.
- **Ownership.** The expert clears only an override it set or one its lid mode owns, never one another tool set. While the standalone Insomnia.app runs, it writes nothing and the lid card says so. A stale override MinMacs set is cleared on the first pass after launch, and at quit the clear is started without waiting.
- **Screen off.** When the lid closes with the override live, the display sleeps once, through `pmset displaysleepnow`. Opening the lid wakes it. While a quiet hold is active, `MMLidOverride sleepDisplay` refuses, so a screen task keeps its display.
- **Quiet holds.** `minmacs quiet hold <pid>` is Core's, `Store/MMQuiet.h`, not Insomnia's: it holds the Mac and the display awake with assertions of its own, so Insomnia's pass never releases them, and while it lasts no mode acts. Insomnia's lid override does not count a quiet hold as something that keeps the Mac awake.
- **Failures.** A refused write leaves the state as IOKit says, shows the reason on the lid row and waits five minutes before the same write again.

## Server Mode

"We want Server Mode to be a new setting in MinMacs, which is basically always awake, but it will break if we are losing internet for too long, battery is below 20% with lid closed, like our typical smart rules." Server Mode is the pref `insomnia.server`, off by default.

- **On.** One pair of MinMacs's own, named "Server Mode", keeps the Mac awake, and the lid override is live without lid mode. Keep Mac Awake and agent holds go on as before beside it.
- **It breaks** on the usual guards, with Insomnia's own prefs: offline past `insomnia.lid.offlineMinutes`, on any power, since a server that is offline serves nobody; the battery at or below `insomnia.lid.minBattery` with the lid closed; hot with the lid closed, on any power, when the heat guard is on; unplugged past `insomnia.lid.graceMinutes`. The hold and the override pause, the reason shows, "Server Mode paused: offline for 15 min", and it resumes on its own once the condition clears. The setting stays on. The words name the guard's number, so the state line holds still while it lasts and causes no rebuild a minute. `MMINServerPause` in `MMINGuards.m`.
- **The lid.** The override needs the lid rule. The pass reads only whether its file is there, one stat of `/etc/sudoers.d/insomnia`, never `sudo`. Turning Server Mode on, on a Mac with a lid and no rule, takes the same one-time setup as lid mode: one administrator prompt for an explicit turn on with a person present, and while unattended the notice "Lid Mode Needs a One-Time Setup" at once, never a prompt, D3. Server Mode turns on either way, keeps the Mac awake, and says the lid needs the setup.
- **Remote hosts are information and a nudge.** `MMRemoteHosts` in `Core/Know/MMRemote.h` reads rows in `registry/remote/`, which say how a server is found, when it is available and what an attached session looks like, from the Senses sample and launchd's override file, through `MMFacts.remoteHosts`. The expert reads them from its facts and never samples. The menu's Reachable through section has a row and a card per host, "available" or "3 sessions open". While a host is available and Server Mode is off, one quiet suggestion says "Rex Server is serving. Turn on Server Mode so it stays reachable with the lid closed.", in the summary, the cards and the window's switch. A host never turns Server Mode on and never keeps the Mac awake by itself.
- **Surfaces.** The menu's second action, Turn On Server Mode… or Turn Off Server Mode, and lid mode first under More, since DESIGN.md allows two actions; the Server Mode row and card; the window's Server Mode switch in Keep this Mac awake; Settings' Insomnia pane; `insomnia server on|off`; `insomnia://server-on`, `server-off` and `server-toggle`, and the same under `minmacs://insomnia/`. `awake --json` has `prefs.server`, `server: {on, live, pausedBy, lid, lidRule, nudge, hosts}`, Server Mode in `holders` with kind `server` and no countdown, and `state` reads "awake: Server Mode, 1 session over Rex Server" or "Server Mode paused: offline for 15 min". The session detail is read from the sample alone, so nothing waits for a look, D11.

## The idle tick, issue #52

`inputDigestFrom:` digests each worker the findings are made from: its kind, process, names, folder, why, key and whether it works, in order, and each remote host: its server process, how it is reached, whether it is available and how many sessions are attached. A host that stays put leaves the digest alone. A process that comes and goes elsewhere leaves it, so the graph hands back the last findings. The pass reads its own power, clocks and holds, and runs on each snapshot it is given.

## The lid commands

`MMLidOverride` in `Core/Act/MMLid.m` runs Insomnia's commands word for word: `sudo -n /usr/bin/pmset -a disablesleep 1` and `0`, `sudo -n -l` to see if the rule is in place, and `pmset displaysleepnow`. The rule is Insomnia's `/etc/sudoers.d/insomnia`, so a Mac that has it keeps it. The first time lid mode is turned on without the rule, one administrator prompt writes it, through `osascript` with Insomnia's script, and `visudo -cf` checks it. macOS asks for that password and MinMacs cannot answer it, D3: it comes only from an explicit turn of lid mode to on, by `insomnia lid on`, `insomnia://lid-on`, the window's switch or the menu, never on its own. A fleet Mac takes it once at setup. While the Mac runs unattended, or nobody is at it, lid on without the rule is refused at once, with the notice "Lid Mode Needs a One-Time Setup", and never waits on a prompt nobody answers. Nobody is at it when `MMPromptWhyNot` says so: no press in the window or a menu, and no key press or pointer move at this Mac in the last minute, as when an agent or a script over ssh turns it on. `minmacs device --json` reports `provision.lidRuleInstalled`. The menu's lid confirm shows only for a press a person made while plainly there, and a failure is a notice in the log. Every command runs off main with a time limit. The override itself is read from IOKit, `IOPMrootDomain` `SleepDisabled`, never from `pmset -g`.

With `MINMACS_HOME` set, the commands run only through `MINMACS_INSOMNIA_CMD`, a fake that gets the whole command line, and refuse without it. A real run ignores that variable. There are no debug prefs: tests use the fake power source of `MMPowerSource`, which exists only under `MM_TESTS`, and the expert's `inputFrom` and `clock` blocks.

## Every change has a record

Each lid write, including one Server Mode asks for, each change of a setting, Server Mode's among them, and each hold a script asks for runs through `MMRunAction`, so it is checked fresh and leaves an undo record of kind `lid`, `setting` or `hold`. A lid write is checked on fresh power facts: one that would turn the override on while a guard pauses it is kept, and no write runs, either way, once a fresh sample shows Insomnia.app. Automatic writes have `by` set to `guard`, which `MMAct.h` lists for an expert's own rule that follows the state. `insomnia hold <pid>` is checked on a fresh sample: the pid must still be the same process by its start time. Its record holds the pid, its start time and the reason. No kind is restored by Undo: a lid write follows the state, a setting is changed back by setting it again, and a hold ends on its own when that process exits.

## Prefs

| Key | Default | Menu or verb |
|---|---|---|
| `insomnia.awake` | off | Keep Mac Awake, `insomnia on` |
| `insomnia.awakeUntil` | none | `insomnia on --for 2h`: when Keep Mac Awake ends on its own. The next pass after it turns `insomnia.awake` off through `MMSetSetting` with `by` set to `timer`, one setting row. Any other change of Keep Mac Awake clears it |
| `insomnia.agents` | on | More, `insomnia agents on` |
| `insomnia.server` | off | Turn On Server Mode…, the window, the Settings pane, `insomnia server on`, `insomnia://server-toggle` |
| `insomnia.agents.quietMinutes` | 10 | the Settings pane, `insomnia set quiet 20` |
| `insomnia.lid` | off | Keep Awake With Lid Closed…, `insomnia lid on` |
| `insomnia.lid.screenOff` | on | the lid card, `insomnia screen off` |
| `insomnia.lid.thermalGuard` | on | the lid card, the Settings pane, `insomnia heat off` |
| `insomnia.lid.minBattery` | 20 | the Settings pane, `insomnia set battery 30` |
| `insomnia.lid.graceMinutes` | 120 | the Settings pane, `insomnia set unplugged never` |
| `insomnia.lid.offlineMinutes` | 15 | the Settings pane, `insomnia set offline 30` |

Settings has a pane for Insomnia, between Experts and General. It shows the battery, unplugged and offline guards, the heat guard and the quiet period, from the last pass's prefs, so main never reads them. `MMINPrefSpecs` in `MMINMenu.m` builds it as `MMPrefSpec` values, and a value the CLI set that the menu lacks is shown as it is. A change goes through `-setPref:value:` to `-set:value:by:` on the act queue with `by` set to `manual`, so it has a setting record like a change from the menu.

## Verbs

- `awake [--json]` reads the app's last pass, or decides on a cold snapshot when no app runs.
- `insomnia on|off|toggle`, `insomnia agents|server|lid|screen|heat on|off`, `insomnia set battery <percent>`, `insomnia set unplugged|offline <minutes|never>`, `insomnia set quiet <minutes>` and `insomnia hold <pid> [reason]` change things, so they run in the app. `--dry-run` says what they would do. Battery takes a percent from 5 to 95, quiet 1 to 240 minutes, and unplugged and offline 1 to 1440 minutes or never. `insomnia on --for 2h` or `90m` keeps the Mac awake for that time, 1m to 24h, then lets it sleep again on its own; `awake --json` gives the end in `manualUntil`, seconds since 1970, or null. `set` checks its words and its range before it asks for the app, so a guard name or a number out of range exits 2 even when no app runs, and the error names the guard's range.
- `minmacs://insomnia/on`, `off`, `toggle`, `agents-on`, `agents-off`, `server-on`, `server-off`, `server-toggle`, `lid-on` and `lid-off` reach `openURL:`. The binary run as `insomnia` runs these verbs.

## Checks

`./test.sh insomnia` builds `test/insomnia/tool.m` with Core, the kit, the CLI and the expert under `-DMM_TESTS` and runs `test/insomnia/matrix.txt`. That is Insomnia's guard matrix from its `test.sh`, line by line, plus the 2.0 checks above. Power facts come from a fake power source, the clock from the tool, the lid commands from `test/insomnia/fakecmd.sh`, and the workers from `test/insomnia/sleeper.c` under a name unique to the run. The assertions are real, held by the tool for its own fixture pids for seconds, as `caffeinate` holds them. The section also checks the verbs in the built app, that the release binary has no debug prefs and no fake power source, and the render of the menu and cards from `tools/render.m`.

## Left open

- A real lid close with Server Mode on while Rex is attached has not been tried by a person; the matrix checks the override against a fake.
- Rex's sessions from Rex.app on this Mac and from another Mac look the same: both are login children of Rex Server. The row counts them all as sessions open.

- `insomnia://` is in Info.plist since issue #37, and the router sends it to this expert.
- C8's offer to turn keep-awake off on battery is not in the menu.
- No notification says that agent holds ended on low battery.
- The administrator prompt comes from `osascript`, so macOS names osascript in it. Insomnia ran the same script in its own process. A lid-mode LaunchDaemon waits for a notarized build, B8.
