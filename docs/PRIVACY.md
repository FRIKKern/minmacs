# What MinMacs sends to the model

MinMacs asks a model only through the review broker and Investigate, both in `Sources/Core/Review`, and through Ask MinMacs when its rules have no answer, which uses the broker's own `claude` call, [below](#ask-minmacs). It runs the `claude` CLI or the `codex` CLI on the person's own login, so the data goes where that CLI sends it, under that account. [REVIEW.md](REVIEW.md) says when a call happens and how the broker keeps calls few.

This page lists every field a review sends, per expert, from the code that builds it. `./test.sh docs` runs `test/docs/privacy.py`, which reads that code. It fails when an expert sends a key that is not in a table here, or when a table here names a key the code no longer sends. It also fails when a facts function writes a key it cannot name, such as one from a variable or a merged dictionary.

## What is redacted

Every value goes through the same steps in `MMCompactFacts` in `Sources/Core/Review/MMModel.m` before it leaves:

- **The home folder** becomes `~` wherever it appears, in every string and in every finding id.
- **Secrets.** `MMRedact` replaces with `<redacted>`:
  - the value of a `key=value` or `key: value` pair whose key holds token, secret, password, passwd, pwd, api key, auth, credential, private key, session, cookie or bearer
  - the value after a flag such as `--token` or `--api-key`
  - a password in a URL, such as `https://user:<redacted>@host`
  - any run of 40 or more letters, digits, `+`, `_` or `-`, which is how most keys and tokens look
- **Length.** A string longer than 400 characters is cut there. Several fields are cut shorter by the expert, as the tables say.
- **Empty values.** Null and empty values are dropped. False and zero are sent, since "no open connections" is a fact and a left-out key means not known.

The finding `id` is the one string that is not redacted, so the answer can be matched back to it. It does have the home folder as `~`.

**What is never sent.** No file contents beyond the few project fields of LocoHost below, no `.env` file, no environment variables, no transcript or log, no page body and no first prompt. A review never sends the log. Only an ask that goes to Claude sends some of the log's sentences, as "Ask MinMacs" below says. LocoHost's and WorkForest's code say so in a comment above their facts functions. The tables below are everything those functions write.

## Every review call

The broker wraps each expert's facts in the same frame, from `BatchInput`, the judge and the summary in `Sources/Core/Review/MMReview.m`. The system prompt is the expert's own, fixed text, and the schema is the shape of the answer.

| Key | What it holds |
|---|---|
| `blocks` | One block per top owner of the findings in the call |
| `w` | The block's top owner: its folder, with the home folder as `~`, else its name or key |
| `f` | The findings of the block, each with its expert's facts below |
| `id` | The finding's id, such as `locohost:server:~/code/app#dev` or `workforest:worktree:~/code/app-search` |
| `ws` | The expert's shared keys that every finding of the block has in common, sent once |
| `all` | The values every finding of the call has in common, sent once |
| `now` | The time of the call, in ISO 8601 with the local time zone |
| `first` | Judge calls only: the first review's verdict for the finding |
| `verdict` | In `first`: the first review's verdict word. In a summary line: the verdict word |
| `confidence` | In `first`: the first review's confidence, from 0 to 1 |
| `reason` | In `first`: the first review's reason, one sentence |
| `keep_evidence` | In `first`: the fact the first review named for keeping it, if any |
| `lines` | Summary calls only: one line per finding of the review |
| `title` | In a summary line: the finding's title, such as a server or worktree name |
| `about` | In a summary line: what the verdict is about, in a few words |

A summary call runs only when a review needed more than one batch. A judge call runs only in Eager mode.

## MinMacs

`-[MMMinMacsExpert reviewFactsFor:]` in `Sources/Experts/MinMacs/MMMinMacsExpert.m`. MinMacs asks only about findings with a proposed action, and its rule `minmacs.lists` decides every one of those. So in the current code no MinMacs finding reaches the model. If one ever passes the rule, these are its fields:

| Key | What it holds |
|---|---|
| `group` | Where the app sits in the menu: quit, trim, spared, kept or unsorted |
| `verdict` | Which list in the person's rules names it: keep, close or unsorted |
| `processes` | How many processes roll up into the app |
| `browser` | Whether it is a browser |
| `state` | An agent's state word, when the finding has one |
| `pressure` | The Mac's memory pressure level |
| `memoryMB` | The app's memory footprint in MB |
| `cpu` | The app's CPU percent, rounded |
| `reason` | Why it is spared or kept, cut at 120 characters |

## LocoHost

`ReviewFacts` in `Sources/Experts/LocoHost/MMLocoHost.m`, one entry per listening server.

| Key | What it holds |
|---|---|
| `ports` | The ports it listens on |
| `bind` | The address of its main port: `127.0.0.1`, `::1` or `*` |
| `kind` | dev, service or other |
| `framework` | The framework or server it looks like, such as Vite or Postgres |
| `command` | Its command line, and the package manager command that started it, cut at 400 characters |
| `project` | The repo or worktree and subfolder, else the folder name, cut at 120 characters |
| `branch` | The git branch of its folder |
| `worktree` | The worktree name of its folder |
| `launcher` | What started it, such as `pnpm dev · Claude Code · cmux`, cut at 200 characters |
| `agent` | The name of a live coding agent above it in the process tree |
| `parent_exited` | Whether the shell, terminal or agent that started it is gone |
| `uptime_minutes` | Minutes since it started |
| `cpu_percent_now` | Its process tree's CPU percent now |
| `memory_mb` | Its process tree's memory in MB |
| `processes` | How many processes its tree holds |
| `connections_now` | Open connections now |
| `new_connections_now` | Connections that are new in this sample |
| `clients_now` | The names of the apps connected to it now |
| `cpu_busy_now` | Whether it was busy in the last two samples |
| `minutes_since_activity` | Minutes since its last activity |
| `watched_minutes` | Minutes since MinMacs first saw it |
| `repo_touched_minutes_ago` | Minutes since the last commit of its checkout |
| `protected` | Whether the person's protect list names it |
| `duplicates` | Ports of other dev servers on the same folder and branch |
| `quiet_after_minutes` | The person's quiet threshold in minutes |
| `waste` | What it held while quiet, the four keys below |
| `since`, in `waste` | "last activity", or "MinMacs first saw it" when no activity was seen |
| `cpu_minutes_since`, in `waste` | CPU minutes since then |
| `energy_rank_now`, in `waste` | Its energy rank in this sample |
| `memory_mb_held`, in `waste` | Memory in MB it holds |
| `project_files` | Dev servers only: the project fields below, read from a fixed list of files |
| `name`, in `project_files` | The name in `package.json` or `pyproject.toml`, cut at 80 characters |
| `description`, in `project_files` | The description in `package.json`, `mix.exs` or `pyproject.toml`, cut at 300 characters |
| `script`, in `project_files` | The `package.json` script it runs and its command, such as `dev: vite`, cut at 200 characters |
| `readme`, in `project_files` | The first paragraph of its README, cut at 300 characters |
| `app`, in `project_files` | The app name in `mix.exs` |
| `configs`, in `project_files` | The names, never the contents, of up to 12 known config files in its folder, such as `vite.config.ts` |
| `agent_session` | Dev servers only: the newest agent session in its folder, the five keys below |
| `agent`, in `agent_session` | The agent's name, such as Claude Code |
| `title`, in `agent_session` | The session's title, cut at 200 characters |
| `started_minutes_ago`, in `agent_session` | Minutes since the session started |
| `last_active_minutes_ago`, in `agent_session` | Minutes since the session was last active |
| `match`, in `agent_session` | How the session was matched to the server |

The `.env` file and every other file content are never read for this. For an Erlang `beam.smp` server, the arguments before `-extra` are replaced by `…`.

## WorkForest

`ReviewFacts` in `Sources/Experts/WorkForest/MMWorkForest.m`, one entry per linked worktree. The main checkout of a repo is never sent.

| Key | What it holds |
|---|---|
| `repo` | The repo's name |
| `folder` | The worktree's folder name |
| `branch` | Its branch, absent when detached |
| `locked` | Whether git has it locked |
| `detached` | Whether HEAD is detached |
| `protected` | Whether the branch is a protected one, such as main |
| `made_by` | The tool that made it, such as claude-code, cursor or conductor. Absent when the person made it |
| `default_branch` | The repo's default branch |
| `dirty_files` | How many tracked files have changes |
| `untracked_files` | How many files are untracked |
| `stashes` | How many stashes are on the branch |
| `unpushed_commits` | Commits on no remote and not in the default branch |
| `commits_not_in_default` | Commits not in the default branch |
| `merged` | How the branch reached the default branch: ancestor, tree, patch, squash, pr or merge-tree |
| `upstream` | The remote branch, `gone` when it was deleted, `none` when it was never pushed, `unknown` when git's files that say it cannot be read |
| `on_remote` | Whether HEAD is on some remote |
| `last_commit_days_ago` | Days since the last commit |
| `git_facts` | "not read yet", when git facts are not known yet |
| `created_days_ago` | Days since the worktree was made |
| `newest_file_days_ago` | Days since the newest file change outside `.git` and caches |
| `quiet_days` | Days since the last commit, file change or agent activity |
| `disk_mb` | Its size on disk in MB |
| `freed_mb` | What removing it frees in MB |
| `cache_mb` | How much of that is caches |
| `files` | How many files it holds |
| `processes` | The names of processes whose folder is inside it |
| `servers` | LocoHost's servers inside it, such as `:3000 Vite, in use` |
| `agent_session` | The newest agent session that ran in it, the five keys below |
| `agent`, in `agent_session` | The agent's name |
| `title`, in `agent_session` | The session's title, cut at 200 characters |
| `working_now`, in `agent_session` | Whether the session works now |
| `last_active_minutes_ago`, in `agent_session` | Minutes since the session was last active |
| `started_minutes_ago`, in `agent_session` | Minutes since the session started |

No file contents, no `.env`, no first prompt, no transcript path and no environment.

## Noo-Noo

`-[MMNooNooExpert reviewFactsFor:]` in `Sources/Experts/NooNoo/MMNooNooExpert.m`. Noo-Noo asks only about items with a proposed action, and its rule `noonoo.owner-state` decides every one of those. So in the current code no Noo-Noo item reaches the model. If one ever passes the rule, these are its fields:

| Key | What it holds |
|---|---|
| `kindID` | The id of its row in the clutter catalog, such as `pnpm-store` |
| `class` | The row's class: cache, tool, build, data or leak |
| `section` | Its menu section: finished, leftovers, caches or kept |
| `state` | free, live or kept |
| `ownerState` | Its owner's state, such as squash-merged |
| `members` | How many paths the item holds |
| `freedMB` | What deleting it frees in MB |
| `idleDays` | Days since it was last used |
| `why` | Why it is a leftover, cut at 120 characters |

The item's path is part of its `id`, with the home folder as `~`.

## Insomnia

Insomnia sends nothing. Its `reviewRequest` returns nil, so the broker never asks the model about it.

## Investigate

Investigate runs only when the person asks and confirms the cost. It sends:

- a fixed system prompt of 426 characters
- the schemas of MinMacs's own three tools, Read, Grep and Glob
- one message with three lines: `Subject:`, the finding's title cut at 200 characters, `Folders:`, the folders it may read with the home folder as `~`, and `Question:`, the person's question cut at 1,000 characters

Then the model asks for tool calls, and their results are sent too:

- **Read** sends the lines of one file inside the folders, each line redacted as above, at most 512 KB of the file.
- **Grep** sends the matching lines with their file, with the home folder as `~`, and line number. Each line is cut at 300 characters and redacted.
- **Glob** sends the paths that match.
- One call's output stops at 100 KB, and a run stops after 12 turns.
- Files named like `.env`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.keychain`, `id_rsa` and its kin, `.netrc`, `.npmrc`, `.pypirc`, `credentials`, `credentials.json` and `.git-credentials` are never read. `.env.example`, `.env.sample` and `.env.template` may be. A path outside the folders, through `..` or a symlink, is refused.

So unlike a review, Investigate sends the contents of files in the folders it may read. Each tool call writes one line to an audit file in the support folder. When the run ends, MinMacs keeps the count of calls and refusals and the bytes handed to the model, and deletes that file.

## Pull requests

This ask and the one right before a squash-merged worktree is deleted for good, in the next section, are the asks that go to GitHub and not to a model. MinMacs asks about a worktree's pull request only while that worktree's story shows in the window: while the pointer rests on its row, or the row is the active one. It asks through the `gh` CLI on the person's own login, so the ask goes where gh sends it, under that account, as the same command typed in a terminal would. Nothing asks on a timer, for a snapshot, from a verb or while the window is closed. A main checkout and a protected branch are never asked about. With gh missing or not logged in, nothing is asked and the story says nothing about pull requests.

`MMPullArguments` in `Sources/Core/Know/MMPulls.m` builds the call, which runs in the worktree's folder:

```
gh pr list --head <branch> --state all --limit 1 --json number,title,state,isDraft,url,reviewDecision,statusCheckRollup,mergedAt,updatedAt,milestone
```

| What GitHub gets | Where it comes from |
|---|---|
| The repo | gh reads it from the git remote of the worktree's folder, such as github.com/acme/atlas |
| The branch name | The worktree's branch |
| Who asks | The person's own gh login |
| The fields asked for | Those after `--json` above: the pull request's number, title, state, draft, address, review decision, checks, times and the title of its milestone |

No file contents, no folder path, no commit, no diff and nothing about other worktrees is sent. gh adds its own version and the usual web headers. One call runs at a time, with a limit of 5 seconds. An answer is kept for five minutes per repo and branch and asked again sooner only when the branch's head moved. After a failure the repo waits a minute, then longer each time, up to 30 minutes, before it is asked again, and gh that is not logged in is left alone for 10 minutes. The answers stay on this Mac, in `workforest/pulls.json` in the support folder, so `minmacs trees explain <path> --json` can show the last one as `pullRequest`. No review or Investigate call sends them.

`minmacs trees prs off`, or the Pull requests switch in Settings under This Mac, turns it off. It is the pref `workforest.pullRequests`, on by default.

## The remote, before a worktree is deleted for good

With Delete merged worktrees permanently on, as it is by default, MinMacs asks a worktree's remote one thing right before it deletes that worktree for good: where its default branch is now. It runs `git ls-remote --symref origin HEAD` in the repo, and only when the repo does not hold the tip it hears of, `git fetch --quiet --no-tags --no-recurse-submodules --refmap= --no-write-fetch-head origin refs/heads/<default branch>`, which writes no ref. When the worktree's HEAD is not on that branch, as after a squash merge, and Pull requests is on, MinMacs asks the forge through the person's own `gh`, in the worktree's folder: `gh pr list --repo <host/owner/name> --head <branch> --state merged --limit 5 --json state,number,headRefOid,mergeCommit,baseRefName`, where the repo is read from `origin`'s own URL, never the one gh would pick. GitHub gets the repo and the branch name, and nothing else. Its answer alone deletes nothing: git must also find every change of the worktree in the default branch's tip. Undo of such a worktree, when the repo lost its commit since, fetches that one commit from `origin` the same way, or the pull request's head, `refs/pull/<n>/head`. Both go where `origin` points, over git's own transport and the person's own credentials, as the same commands typed in a terminal would, with no prompt. The remote gets what any `ls-remote` or `fetch` sends: the ref asked for, and for a fetch the commits the repo already holds, as git negotiates. No file contents, no folder path and nothing about other worktrees is sent. Nothing is asked on a timer, for a dry run or for a worktree that keeps a way back anyway. `minmacs trees delete-merged off` turns it off, and with it every permanent delete. It is the pref `workforest.deleteMerged`.

## An app's insides

This ask goes to an app on this Mac and nowhere else. When the window shows the cmux row's story, or the cmux row is opened in the list, MinMacs asks cmux what is inside it: its windows, workspaces, panes and tabs, and the processes in each. It asks through cmux's own CLI, which talks to cmux over its local socket. Nothing asks while the window is closed, while the row is closed and its story does not show, on a timer, for a snapshot, for a review or for the digest. Decision D11 holds it to that, and `./test.sh window` counts the calls.

`+[MMCmuxInsides arguments]` in `Sources/Core/Know/MMCmuxInsides.m` builds the one call. It only reads: nothing is typed into a tab, and nothing opens or closes.

```
cmux --json top --all --processes
```

| What MinMacs reads | What it is for |
|---|---|
| The titles of workspaces and tabs | The rows' names, as cmux shows them, so the person knows their layout |
| Each tab's processes, with their pids, names, CPU and memory | Which agent or server runs where, and the tab's numbers |
| A tab's terminal, its kind, and a browser tab's address on this Mac | The story, and the server a tab shows. An address that is not on this Mac is dropped as it is read |
| cmux's own word for an agent, such as Working | The tab's state, where MinMacs knows none of its own |

Where each tab runs, its folder, MinMacs reads itself from the tab's foreground process, as it does for every agent. One call runs at a time, with a limit of 1 second, at most once in 5 seconds while the row stays open. An answer that holds the same insides as the one before is kept as it was. The one answer is kept in memory only, and let go when the window closes. `minmacs window` reads once when it is run, and prints the tree as the cmux row's `insides` in `--json`. Nothing of it is written to disk, sent to a model or sent anywhere else.

## Ask MinMacs

Ask MinMacs is the field at the foot of the window's middle and `minmacs ask`. Its rules answer first, from what MinMacs already holds on this Mac: the log, the window's rows and the plan of Fix Everything. They ask no model, run no command and open no connection.

**When something is sent.** Only when a person or a verb asks a question the rules cannot answer, and the switch "Ask uses Claude" in Settings under This Mac, the pref `ask.claude`, is on. It is on by default. `minmacs ask --no-model` never sends. Nothing is sent for a question the rules answer, on a timer, for a snapshot, while nobody asks, or with the switch off. `test/ask.sh` holds the code to that.

**Where it goes.** To Claude, through the same `claude -p` call the reviews make, on the person's own claude login, with every tool off, no session saved, in a fresh folder, at low effort, on the reviews' model when that is a Claude model and Opus otherwise. It never goes to Sol. `MMAskTier1` in `Sources/Shell/MMAskClaude.m` builds it, and `+[MMModel askClaude:system:timeout:stop:]` sends it. A call that takes more than 30 seconds is ended, and Stop in the window ends it at once.

**What is sent.** Plain text, at most 8 KB, `MMAskContext`:

| What | Where it comes from |
|---|---|
| The question | As typed, on one line, at most 1000 characters |
| The questions and answers before it | The last 3 of this open window, each cut short. The window lets them go when it closes, and the command line keeps none |
| The Mac's memory and disk | Memory in use of the total, and disk free of the total, as the dock shows them |
| The rules' near matches | The rows a word of the question names, and the questions the rules can answer |
| The window's rows by group | Each row's name, kind, size and state word, and the line that says whether it stays, goes or asks, as the window shows them. Rows past the room left are counted, not sent |
| The log | The newest 20 entries as their plain sentences, with their day and time, without the asks |

Every line goes through `MMRedact` as a review's facts do, the home folder becomes `~`, and anything that looks like a path is sent as "a path". No file contents, no transcript text, no fact of a row's story, no folder path, no environment and no `.env` are sent. Claude Code adds its own system prompt, as for a review.

**What comes back.** Words, shown in the middle with "Answered by Claude" and the tokens the call took. A last line in the form `ACTION: keep <what>` or `ACTION: undo <what|last>` becomes the rules' own Keep or Undo button, only when a rule finds what it names; any other line of that kind is dropped. Nothing acts until a person presses the button, or runs the verb it names. When Claude is not reachable, the answer says so and why, "Claude isn't reachable: ...", with the rules' examples.

Each ask is stored locally, as a row of the log's `ask` table, `{question, kind, answer, answeredBy, by}`, with `tokens` and `model` when Claude was asked, so what was asked and answered can be followed. `answeredBy` is `rules` or `claude`. The row stays in `minmacs.sqlite` on this Mac.

## What MinMacs reads without asking

MinMacs never makes macOS ask you anything on its own, decision D3: these Macs run with nobody at them, and a question nobody answers holds the read that caused it for good. macOS asks before an app opens a file on a removable or external drive, on a network volume, or in Desktop, Documents, Downloads, iCloud Drive or another cloud drive's folder. So the passes MinMacs runs by itself, the agent session read, the repo walk, each repo watch and git's reads, leave such a place alone unless MinMacs has Full Disk Access, which covers all of them and lets macOS answer at once. That holds for a default root such as `~/Documents/GitHub`, a root you listed, a Claude Code, Codex or pi folder, and a project folder or root that is a link to such a place.

To find out, MinMacs reads the kernel's mount table and follows the path from the top with `lstat` and `readlink`, stopping at the first part on another volume or in a guarded folder: nothing inside is opened. A volume is guarded when it is not local, or when macOS says it is removable, ejectable or not internal; the boot volume and its system volumes never are. Each answer is kept a minute. `minmacs worktrees rules` names each root left alone and why. Grant Full Disk Access in the permissions panel, `minmacs permissions open`, and the next pass reads them.

Should a read still sit in a call to macOS, the agent session read waits at most 2 seconds before the graph builds without it, a request on `core.sock` that waits 5 seconds for its turn is told busy, and `ping` always answers. After 30 seconds one notice names what waits and where, and `status` on `core.sock` lists it.

To tell a running Hermes Agent turn, MinMacs opens each Hermes `state.db` read-only and reads only the `holder` and `expires_at` columns of `session_turn_leases`. No conversation column is read: nothing in its `sessions` or `messages` tables.

## Where it goes

The log, `minmacs.sqlite` in the support folder, stays on this Mac. It holds each action and its undo record, each review with its verdicts and tokens, each look of Investigate, each setting that changed with who changed it, each keep with the name of what it keeps, each ask with its question and answer, and each quiet hold with the pid, its start time, the reason it was given and when it began and ended, and for the strip's 7 days the whole Mac's memory used and free disk once an hour, the last 8 days. The window's middle and `minmacs log` read it. No review or Investigate call sends it or its sentences. An ask Claude answers sends the newest 20 of its sentences, as "Ask MinMacs" above says.

The quiet holds that are active now sit in `quiet/holds.json` in the support folder, so every MinMacs process obeys them: each held pid with its start time, the reason, who asked, when, and which MinMacs process keeps the Mac awake for it. An entry leaves the file when its hold ends. `minmacs device` writes nothing. It prints the Mac's name, model, power, displays, load, the agents that run and the names other processes give their sleep assertions to whoever runs it, and sends nothing anywhere.

A search of `Sources` for `http://` and `https://` strings finds only localhost URLs, which LocoHost uses to open or check a local server, and the check in `MMPulls.m` that a pull request's address is a web page before the window opens it. `NSURLSession` appears only in LocoHost's port check. The code holds no telemetry. The model calls, the reviews', Investigate's and an ask's, go out through the `claude` or `codex` CLI, and the pull request asks through `gh`. The one ask of a git remote is the one before a worktree is deleted for good, above.

There is no switch yet that turns the review off for one expert. [PLAN.md](2.0/PLAN.md) section 10 asks for one.
