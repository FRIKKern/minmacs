<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/brand/wordmark-light.svg">
    <img src="docs/brand/wordmark-light.svg" width="660" alt="MinMacs, a Barkpark project">
  </picture>
</p>

**MinMacs is a free macOS menu bar app for developers who run coding agents.** Part of the [Barkpark](https://github.com/FRIKKern/barkpark) family, it shows where your CPU time and memory go and helps you close idle apps while your agent keeps working.

<p align="center">
  <a href="https://github.com/FRIKKern/minmacs/milestones">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/brand/milestones-dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="docs/brand/milestones-light.svg">
      <img src="docs/brand/milestones-light.svg" width="830" alt="MinMacs 1.2 is available. All five experts run together in the 2.0 preview. Release work and performance testing are underway.">
    </picture>
  </a>
</p>

**Three things matter most**

1. [See which apps would quit and which ones your agent still needs.](#inside-the-menu)
2. [Preview a cleanup from the terminal.](#try-the-20-preview)
3. [Bring back a server, a closed tab or a Git worktree.](docs/HOW-IT-WORKS.md#acting)

<p align="center">
  <a href="docs/images/hero.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/images/brand/hero-dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="docs/images/brand/hero-light.svg">
      <img src="docs/images/brand/hero-light.svg" width="830" alt="Minnie the pug wakes as memory use reaches 14.2 GB. Fix Everything frees 6.8 GB from idle processes and protects Xcode and the active worktree. At 7.4 GB, Restore is ready and Minnie falls asleep.">
    </picture>
  </a>
</p>

## Run it

### Install MinMacs 1.2

On macOS 13 or later with Apple’s Command Line Tools, the [installer](install.sh) builds the [1.2 release](https://github.com/FRIKKern/minmacs/tree/legacy), puts the app in `~/Applications` and links `~/.local/bin/minmacs`.

```sh
curl -fsSL https://raw.githubusercontent.com/FRIKKern/minmacs/main/install.sh | sh
```

Click the gauge in the menu bar to review the list before you quit apps or trim browser tabs. **Restore** relaunches apps and reopens closed tabs.

### Try the 2.0 preview

Use macOS 14 or later and Apple’s Command Line Tools. Build from `main` and try the CLI without replacing your installed app.

```sh
git clone https://github.com/FRIKKern/minmacs.git
cd minmacs
./build.sh
mm=build/MinMacs.app/Contents/MacOS/MinMacs
"$mm" status
"$mm" tidy --dry-run
"$mm" restore --list
```

Open `build/MinMacs.app` for the window. Commands that make changes need the app running. [CLI reference](docs/CLI.md) · [Old command names](docs/CLI.md#the-old-names) · [Fleet setup](docs/PROVISION.md)

## Where we are

| Version | What you can use |
| --- | --- |
| [1.2](https://github.com/FRIKKern/minmacs/tree/legacy) | The default install. Choose which apps to quit and which browser tabs to close. |
| [2.0 preview](docs/2.0/PLAN.md) | One window for apps, servers, worktrees, caches and sleep. The release still needs [signing and notarization](https://github.com/FRIKKern/minmacs/issues/40) and [upgrade testing](https://github.com/FRIKKern/minmacs/issues/42). |

### Inside the menu

In 2.0, point to a row to see why it stays or goes. A quiet server might still have a client. A worktree might have uncommitted changes. MinMacs checks again before acting and keeps anything it can’t verify.

| Expert | What it does |
| --- | --- |
| MinMacs | Quits apps on your close list and spares apps an agent uses. |
| LocoHost | Shows who owns a port and can stop an unused development server. |
| WorkForest | Removes merged worktrees and can restore them at the same commit. |
| Noo-Noo | Moves build files to the Trash or makes a recovery copy before a tool cleans its cache. |
| Insomnia | Keeps the Mac awake while an agent works and lets it sleep afterwards. |

<details>
<summary>See the five menus and a worktree card, drawn by MinMacs from sample data</summary>

Turn off `core.window` to use these individual menus. [Menu and window design](docs/DESIGN.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/status-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/status-light.png">
  <img src="docs/img/status-light.png" width="360" alt="The five status items with the accessibility label of each: LocoHost, 2 idle servers. WorkForest, 2 worktrees to remove. MinMacs, 3 apps to quit. Noo-Noo, 2 finished projects, 17.7 GB to free. Insomnia, awake for 2 agents.">
</picture>

<table>
<tr>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/minmacs-menu-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/minmacs-menu-light.png"><img src="docs/img/minmacs-menu-light.png" width="300" alt="The MinMacs menu: 9.0 GB in apps, with the apps that will quit, a browser to trim, the apps spared because an agent uses them, and the agents."></picture></td>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/locohost-menu-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/locohost-menu-light.png"><img src="docs/img/locohost-menu-light.png" width="300" alt="The LocoHost menu: 3.5 GB in servers, with the servers in use, the quiet ones and the shared services."></picture></td>
</tr>
<tr>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/workforest-menu-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/workforest-menu-light.png"><img src="docs/img/workforest-menu-light.png" width="300" alt="The WorkForest menu: 10.2 GB in worktrees, with the merged, stale, in use and quiet worktrees."></picture></td>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/noonoo-menu-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/noonoo-menu-light.png"><img src="docs/img/noonoo-menu-light.png" width="300" alt="The Noo-Noo menu: 17.7 GB to free, with finished projects, leftovers, caches and what it keeps."></picture></td>
</tr>
<tr>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/insomnia-menu-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/insomnia-menu-light.png"><img src="docs/img/insomnia-menu-light.png" width="300" alt="The Insomnia menu: awake for 2 agents, on charger with the lid override live."></picture></td>
<td valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/img/workforest-card-search-dark.png"><source media="(prefers-color-scheme: light)" srcset="docs/img/workforest-card-search-light.png"><img src="docs/img/workforest-card-search-light.png" width="300" alt="The hover card of one worktree: it stays because 3 changes are not committed, with its branch, last work, disk, git facts and the answer of an investigation."></picture></td>
</tr>
</table>

</details>

The preview observes for a day before automatic cleanup starts. Choose **Idle** to keep watching without automatic cleanup. Single-item removals keep Undo. Only Fix Everything can request permanent removal of multiple verified targets after showing the list and obtaining fresh local device-owner approval. Items it moves to the Trash usually stay there for 24 hours. If the disk fills quickly, that window can shrink to one hour. [How recovery works](docs/HOW-IT-WORKS.md#acting)

## How we build it

One sampler checks the Mac every five seconds while it’s active and plugged in. All five experts read the same snapshot. They use rules and past answers first. When a question remains, a shared service can ask a model. [Review process](docs/REVIEW.md) · [What leaves your Mac](docs/PRIVACY.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/architecture-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="docs/brand/architecture-light.svg">
  <img src="docs/brand/architecture-light.svg" width="830" alt="One Core sampler feeds all five experts. They share review, action checks and recovery through Git, the Trash or a saved copy.">
</picture>

In a [30-minute benchmark](docs/2.0/BENCH.md) on a MacBook Pro, all five experts together averaged **0.291% CPU** in Idle mode. The test ran without a window or menu bar icon.

[Design decisions](docs/2.0/PLAN.md#11-decisions) · [Source guide](Sources/README.md) · [Build and test](AGENTS.md) · [README checks](scripts/check-readme.mjs)

## The Barkpark family

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/park-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/brand/park-light.svg">
    <img src="docs/brand/park-light.svg" width="830" alt="The MinMacs garden in Jaipur, with a rose lotus by the reflecting pool.">
  </picture>
</p>

Made by Frikk Jarl under the [MIT license](LICENSE). The knitted letters, garden and rose stitch come from the Barkpark brand kit. The animation uses [Geist and Geist Mono](scripts/hero/Geist-OFL.txt).

[Barkpark](https://github.com/FRIKKern/barkpark) · [Agility Editor](https://github.com/FRIKKern/agility-editor) · [PortableDoc](https://github.com/FRIKKern/portable-doc) · [Barkpark Studio](https://github.com/FRIKKern/barkpark-studio) · [Fluid Editor](https://github.com/FRIKKern/fluid-editor) · [Barkever](https://github.com/FRIKKern/barkever) · [Barkdown](https://github.com/FRIKKern/barkdown) · [BarkBot](https://github.com/FRIKKern/barkbot) · [MinMacs](https://github.com/FRIKKern/minmacs) · [Barkpark Supervision](https://github.com/FRIKKern/barkpark-supervision) (private)
