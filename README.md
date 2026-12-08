<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/wordmark-dark.svg">
    <img src="docs/brand/wordmark-light.svg" width="540" alt="MinMacs, a Barkpark project">
  </picture>
</p>

**MinMacs is a macOS menu bar app for Macs that run coding agents. It shows what uses memory and disk, helps clean up finished work, and keeps the Mac awake while agents work.**

MinMacs 2.0 is in development on `main`. The installer defaults to MinMacs 1.2 from the [`legacy`](https://github.com/FRIKKern/minmacs/tree/legacy) branch. [Install](#install)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/milestones-dark.svg">
  <img src="docs/brand/milestones-light.svg" width="760" alt="MinMacs 2.0 release milestones, from the shared Core through release and polish">
</picture>

[See the current release milestones.](https://github.com/FRIKKern/minmacs/milestones)

1. [See what all five experts find in one window.](#the-five-experts)
2. [Keep a way back when you clean up.](#how-it-works)
3. [Ask a model only when rules and past answers leave a question open.](#the-review)

## How it works

All five experts read the same snapshot of the Mac. Core samples every five seconds while the Mac is active and plugged in, and less often when it is idle or on battery.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/architecture-dark.svg">
  <img src="docs/brand/architecture-light.svg" width="760" alt="One 5-second Core sampler feeds MinMacs, LocoHost, WorkForest, Noo-Noo and Insomnia. Their findings feed one review broker and a shared action layer with undo, Trash and recovery copies.">
</picture>

Core checks each action again and writes an undo record before acting. Git can restore removed worktrees, and MinMacs saves ignored files such as local configuration before removal. Clutter goes to the Trash. A tool's own cleanup runs after a recovery copy. [How MinMacs works](docs/HOW-IT-WORKS.md)

The exception is a worktree that is merged anyway. When you choose Delete for Good in the menu's confirm, which names it, and its commit is proven, right before it goes, to be on main on its remote, with nothing in it but node_modules or Python caches, it is deleted for good and its disk comes back at once. The CLI, agents, modes and an unattended Mac only ever remove with a way back. Its record says the commit, and Undo makes it again from there. `minmacs trees delete-merged off` turns that off.

## Install

MinMacs needs macOS 14 or newer and Apple's Command Line Tools. This command installs MinMacs 1.2, the current release.

```sh
curl -fsSL https://raw.githubusercontent.com/FRIKKern/minmacs/main/install.sh | sh
```

Set `MINMACS_REF` to tell the installer to fetch a different Git ref.

To build the 2.0 preview from source, clone `main` and run the build script. The app is written in Objective-C and builds with Clang.

```sh
git clone https://github.com/FRIKKern/minmacs.git
cd minmacs
./build.sh
```

Open `build/MinMacs.app` to try the preview. To replace the installed app in `~/Applications` and link `minmacs` in `~/.local/bin`, run `./build.sh --install`.

On a fleet Mac, `tools/provision.sh --fleet` installs the latest canary, turns on unattended operation and Insomnia's lid and agent modes, and lists what still needs a person to set up. [Fleet provisioning](docs/PROVISION.md)

## The five experts

The MinMacs icon opens one window with memory on the left, disk on the right, and a Fix Everything button. Each expert contributes its own findings, rules and commands.

The status items, menus and hover card shown here come from test fixtures drawn with the app's own menu code.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/status-dark.png">
  <img src="docs/img/status-light.png" width="360" alt="The five status items with the accessibility label of each: LocoHost, 2 idle servers. WorkForest, 2 worktrees to remove. MinMacs, 3 apps to quit. Noo-Noo, 2 finished projects, 17.7 GB to free. Insomnia, awake for 2 agents.">
</picture>

| Expert | What it watches | What it can do | Old app |
|---|---|---|---|
| MinMacs | Running apps, memory and CPU use, and the agents using them | Quit apps on your close list, trim browser tabs and restore both | MinMacs 1.2 |
| LocoHost | Local dev servers, their folders and branches, and who uses them | Stop an unused server and start it again | LocoHost 0.1 |
| WorkForest | Git worktrees, merge status and space each worktree holds | Remove a merged worktree and restore it at the same commit | WorkForest 0.1 |
| Noo-Noo | Caches, build output and leftovers from agents and tools | Move clutter to the Trash or run the tool's own cleanup after a recovery copy | Noo-Noo 0.7 |
| Insomnia | Active agents, battery, charger, lid and temperature | Keep the Mac awake while an agent works and let it sleep when work finishes | Insomnia 1.3 |

Each expert can run in Idle, Proactive or Eager mode. Idle observes. Proactive, the default, acts when the rules say it is safe. Eager can also act when a second model call clears a finding. Automatic cleanup waits a day after first launch.

<table>
<tr>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/minmacs-menu-dark.png"><img src="docs/img/minmacs-menu-light.png" width="300" alt="The MinMacs menu: 9.0 GB in apps, with the apps that will quit, a browser to trim, the apps spared because an agent uses them, and the agents."></picture></td>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/locohost-menu-dark.png"><img src="docs/img/locohost-menu-light.png" width="300" alt="The LocoHost menu: 3.5 GB in servers, with the servers in use, the quiet ones and the shared services."></picture></td>
</tr>
<tr>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/workforest-menu-dark.png"><img src="docs/img/workforest-menu-light.png" width="300" alt="The WorkForest menu: 10.2 GB in worktrees, with the merged, stale, in use and quiet worktrees."></picture></td>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/noonoo-menu-dark.png"><img src="docs/img/noonoo-menu-light.png" width="300" alt="The Noo-Noo menu: 17.7 GB to free, with finished projects, leftovers, caches and what it keeps."></picture></td>
</tr>
<tr>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/insomnia-menu-dark.png"><img src="docs/img/insomnia-menu-light.png" width="300" alt="The Insomnia menu: awake for 2 agents, on charger with the lid override live."></picture></td>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/workforest-card-search-dark.png"><img src="docs/img/workforest-card-search-light.png" width="300" alt="The hover card of one worktree: it stays because 3 changes are not committed, with its branch, last work, disk, git facts and the answer of an investigation."></picture></td>
</tr>
</table>

Hover over a row to see why the item stays or goes. Related findings link to each other's cards. Turn off `core.window` to use the original menus shown here. Their Settings can put all five under One Icon. [Menu and window design](docs/DESIGN.md)

## The CLI

The same binary runs the app and the command line. The CLI uses the running app's snapshot or builds its own when the app is closed. Commands that make changes need the app running. Use `--dry-run` to preview changes and `--json` for structured output.

```sh
minmacs status                  # see what each expert found
minmacs hosts 3000              # see what runs on port 3000
minmacs trees list              # list worktrees and their merge status
minmacs tidy --dry-run          # preview eligible cleanup
minmacs restore --list          # list undo records
minmacs investigate <path>      # preview the scope and cost, then add --yes to run
```

The command reference comes from `minmacs help --json`. [All commands and flags](docs/CLI.md)

## The old names

- **Commands.** Symlinks named `locohost`, `workforest`, `noo-noo` or `insomnia` give that expert's commands priority. MinMacs also translates old commands such as `minmacs plan` and `workforest list`. [Command aliases](docs/CLI.md#the-old-names)
- **URLs.** The app answers `minmacs://` and `locohost://`. Use `minmacs://<expert>/<command>` to reach any expert. `minmacs://ask?q=<question>` opens the window with a question.
- **State.** On first launch, Core imports rules, preferences and records from MinMacs 1.2 and LocoHost. The import reads their files and preferences in place.

## What it costs at rest

A 30-minute benchmark ran Core and all five experts in Idle mode on a MacBook Pro (MacBookPro18,1) while other builds ran on the same Mac.

| | Measured | Budget |
|---|---|---|
| Idle CPU | 0.291% | 0.3% |
| CPU per sample interval | 14.545 ms | 15 ms |
| Footprint | 10.70 MB, peak 12.47 MB | 45 MB |
| Wakeups per second | 0.223 | under 1 |

The benchmark runs without a menu bar icon or window. An installed preview with the window closed used 0.37% CPU over one minute on a Mac with active agents. [Benchmark methods and results](docs/2.0/BENCH.md)

## The review

A quiet dev server might still be in use. Core applies rules and reuses past answers before asking a model about cases like this. One broker handles requests through `claude` or `codex` using your existing login. [Fields sent to the model](docs/PRIVACY.md)

In a replay of one simulated day for all five experts, the broker sent an estimated 56,846 uncached tokens, 3.1% of the old apps' total for the same day. The test counted four bytes as one token. [How review works](docs/REVIEW.md)

## More

- [How it works](docs/HOW-IT-WORKS.md)
- [Model review and token measurements](docs/REVIEW.md)
- [Model inputs and redaction](docs/PRIVACY.md)
- [Command reference](docs/CLI.md)
- [Menu and window design](docs/DESIGN.md)
- [The 2.0 plan and decisions](docs/2.0/PLAN.md)
- [Repository layout and rules for coding agents](AGENTS.md)

## License

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/park-dark.svg"><img alt="MinMacs Cultural World Park in Jaipur, India, with a Mughal garden and Jali lotus arch." src="docs/brand/park-light.svg"></picture></p>

Made by Frikk Jarl and released under the [MIT license](LICENSE). The knitted lettering and rose stitch are from the Barkpark brand kit.

### Barkpark ecosystem

[barkpark](https://github.com/FRIKKern/barkpark) · [agility-editor](https://github.com/FRIKKern/agility-editor) · [portable-doc](https://github.com/FRIKKern/portable-doc) · [barkpark-studio](https://github.com/FRIKKern/barkpark-studio) · [fluid-editor](https://github.com/FRIKKern/fluid-editor) · [barkever](https://github.com/FRIKKern/barkever) · [barkbot](https://github.com/FRIKKern/barkbot) · [barkdown](https://github.com/FRIKKern/barkdown) · [minmacs](https://github.com/FRIKKern/minmacs) · barkpark-supervision
