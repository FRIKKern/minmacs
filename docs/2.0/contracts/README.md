# MinMacs v1 contracts

The four schemas use JSON Schema 2020-12. Each has an accepted and a rejected document under
`valid/` and `invalid/`. Reject duplicate keys, extra properties and out-of-range integers.
The wire format uses UTF-8, literal ASCII tokens and decimal integers. Byte limits include whitespace.
Schema extensions beginning with `x-` describe checks the transport or receiving process makes.

## Snapshots

The user service owns `~/Library/Application Support/MinMacs/v2`. It keeps its stable opaque host ID
in `core.lock` and advances a durable unsigned 64-bit epoch at each start. Compare epoch first, then
sequence. Within one epoch the run ID cannot change. Two readings of one sequence must match byte
for byte. Wall time is Unix seconds. Reject future samples. Ages up to 15 seconds are fresh,
16 through 60 are stale, and older readings are expired. A clock correction never orders samples.
For an unchanged sequence, the cursor advances its previous age by elapsed monotonic
seconds including sleep, and uses wall age only when it is greater.

Read `system.pulse.v1.json` (at most 2048 bytes) with `mm_pulse_read_file` using an open directory
descriptor, expected host, current time and a zero-initialized cursor per host. Use
`hud.state.v1.json` to validate the file named `hud.state.json` (under 64 KiB).
The [Rev 3 example](valid/system.pulse.rev3.json) is an independent wire fixture.
Missing measurements and unknown ages are null. All ages and spans are in seconds.
Positive loss means free space fell. A change has at most six `[kind, MiB]` entries,
each with an optional third APFS tag. Retention uses `[source, MiB/day, status]`.
The ring keeps numeric owner classes internally. Only schema vocabulary tokens cross the wire.

Builds and active agents are count maps. `unknown` counts jobs whose activity could not be
measured. A missing inventory gives work a null age and blocks background work. Without
known pressure, the phase is then null. Two consecutive samples at 5 percent agent CPU
establish activity. Independently, a rise in an agent's logical writes or completed
child time counts as turn activity for 120 seconds, covering quiet waits for inference.
These are kernel counters for the same PID and start time. Background writes can also
advance them. The daemon opens no agent files.
The isolated inventory supplies reclaimable bytes and age, five daily owner series,
and retention for T3, Claude and Codex. The three agent data folders are measured
by metadata alone. Missing or misaligned endpoints give unknown retention. The HUD also
counts discovered and protected trees. TCP listener detail is available in
`inspect`. The pulse keeps its listener summary, T3 and relay health unknown
until their respective producers can supply those signals.

Each socket message starts with a four-byte big-endian byte length in 1 through 65536.
A request has exactly `v` (1), `id` (unsigned integer or 1 to 64 ASCII letters, digits, dots, dashes
or underscores), `verb`, `execution_host_id` (matching the local host), and `args`.
The `pulse` verb takes an empty object. See [Inventory and proposals](inventory.md)
for the arguments of `inspect` and `propose`.
A reply has `v`, `id`, `run`, `seq`, `ok`, `result` and `error`. A rejected envelope gets
`invalid`. A bad frame length closes the connection. The socket advances only after the
pulse file has been published. During a publication failure it returns `unavailable`
with a null result until the next success. A journal cleanup failure after rename logs a
warning and the socket serves the visible pulse. HUD and ring failures leave the pulse available.
The daemon reports each failing channel to stderr at most once every five minutes.

## Release and plan

A release expires at a Unix second. A plan belongs to one daemon run and uses integer
`CLOCK_MONOTONIC` seconds for expiry, including sleep on macOS. Keep at most 32 live plans. At creation require
`0 < expiresAt - now < 300`. Reject expired plans at use. Sort the 1 to 64 targets by unique
ASCII ID. Compute `planHash` as lower-case SHA-256 hex over the plan excluding `planHash`,
using compact UTF-8 JSON with recursively sorted keys, no whitespace and no trailing newline.
This binds `host` (the envelope's `execution_host_id`), `uid`, `run`, `mode`, `policyVersion`,
the sorted `targets` including fingerprints, and `expiresAt`.

The `act.sock` verb `act` takes `{planId, planHash, reclaim, requestId}`. Look up the stored
plan by `planId`, verify its hash and current bindings, and require `reclaim == mode`.
A single finding requires `reversible`. Only Fix Everything accepts `permanent` for
two or more verified P1 or P2 findings after fresh local device-owner approval. The [rejected request](invalid/act.mode.json)
keeps the [approved plan](valid/plan.v1.json) hash and changes only the requested mode.
The pulse service accepts no action verbs.
See [Reversible actions and returns](actor.md) for peer enrollment, approval, undo and migration.

## Building and sampling

The default build produces a universal app, `minmacsd`, `minmacs-input`,
`minmacs-events`, `minmacs-probe`, `minmacs-chain`, `minmacs-receipt` and the probe registry.
Use `MM_ARCH=arm64 ./build.sh --daemon-only` for a local build of these helpers and the daemon.
The daemon links only libSystem. The input helper links IOKit and CoreFoundation, which
load additional system frameworks on macOS. It receives one byte per tick, returns HID
idle time and the current power source, and stops at EOF. A missing reply leaves those
signals unknown. After a timeout the daemon closes the channel and sends SIGTERM.
If its child is still running at the next retry, it sends SIGKILL. It reaps the child
before spawning another, backing off from 5 to 60 seconds on repeated failures.
The helper never receives a state path or a client request.

The ordinary menu bar click opens Quiet Observatory from memory. Only a matching
HUD adds power and counts to the pulse. While open, the panel ages the sample
through sleep, reads on directory changes and polls every five seconds. The
first page of `inspect(trees)` adds reasons after opening. Without matching
details it shows the protected count. These rows never grant review or action.

Use **Stay Quiet** in the icon menu or **Hold ro** in the panel to pause notices and heavy
inventory jobs. The HUD atomically replaces its private `v2/stay-quiet` preference
with one ASCII byte (`1` or `0`, mode 0600). The daemon reads it on the next
sample without changing phase. Missing preferences use the `--stay-quiet` launch
default. Invalid preferences keep work paused. Only the separate test daemon built with
`MM_TEST_MODE=1` accepts `--root`, `--slow-probe`, `--fixture-idle` and `--clock`. The test executable requires a root.
The default build installs and launches nothing.

Under `core.lock`, the daemon persists restart ages in `starts`. A clean launch sets the
baseline. Three restarts inside a rolling ten minutes wait 10, 30 and 60 seconds.
A further attempt waits 15 minutes. Interrupting that
pause preserves the remaining delay. Each atomic replacement records the temporary name,
device, inode, run and epoch in `pending` before writing the payload. Startup removes only a
matching remnant and reports unverified files without removing them.

The first ring is allocated and synced with two checksummed headers in a private
sibling file, then renamed into place and the directory synced. Only an empty or
entirely zero-filled old allocation can be initialized again.
A minute point records the first observation in that minute. The hour and day series
take the first point in their respective buckets. Each slot has two copies, with the
active copy selected by a bit in the newest valid header. Each header and point has a
CRC32. Before publishing the alternate header the writer syncs the new blocks. It then
syncs the header, which binds the generation to the indices and CRCs of every new block.
Recovery skips a generation if any of those blocks fails validation. A backwards jump
into an earlier minute starts a new bucket with a gap. The `minute` checkpoint keeps
both monotonic and awake times of the last committed point across daemon runs on the
same boot. A difference of over half a second between those elapsed times marks a
sleep gap even in adjacent buckets. Two minutes without a point on the awake clock
trigger a rate-limited notice.

The 4 MiB file has 2880 minute, 840 hour, 365 day and 32 × 90 owner slots.
An owner series is written when the caller has an actual measurement. The daemon
leaves owner slots empty until attribution is available. Slots zero through four
hold worktrees, caches, T3 data, Claude and Codex respectively. Each series
starts with its first available measurement of the day.

For 24 hours use minute endpoints. For seven days use hour endpoints. The drift API
returns signed byte loss and decimal GB per day using the actual elapsed seconds.
Sleep leaves a gap. The pulse omits the estimate across a gap by setting the change
measurements to null. An owner contributes only when both of its recorded timestamps
match the endpoints of the rolling loss window. With no attribution all
measured loss goes into `restMiB`.
