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

Read `system.pulse.v1.json` (at most 2048 bytes) with `mm_pulse_read_file` using an open directory
descriptor, expected host, current time and a zero-initialized cursor per host. Use
`hud.state.v1.json` to validate the file named `hud.state.json` (under 64 KiB).
Missing measurements are null. An unknown collection has null age and an empty list. Owner classes
are integers 0 through 31. Positive loss means free space fell. All ages and spans are in seconds.
M1 reports builds and active agents from process activity. Reclaim, attribution, listener inventory,
retention, T3 and relay need later producers. No paths, arguments or prose travel in a pulse.

Each socket message starts with a four-byte big-endian byte length in 1 through 65536.
A request has exactly `v` (1), `id` (unsigned integer or 1 to 64 ASCII letters, digits, dots, dashes
or underscores), `verb` (`pulse`), `execution_host_id` (matching the local host), and empty `args`.
A reply has `v`, `id`, `run`, `seq`, `ok`, `result` and `error`. A rejected envelope gets
`invalid_request`. A bad frame length closes the connection.

## Release and plan

A release expires at a Unix second. A plan belongs to one daemon run and uses integer
`CLOCK_MONOTONIC` seconds for expiry. Keep at most 32 live plans. At creation require
`0 < expiresAt - now < 300`. Reject expired plans at use. Sort the 1 to 64 targets by unique
ASCII ID. Hash the entire object excluding `hash` with SHA-256, lower-case hex, over compact
UTF-8 JSON with recursively sorted keys, no whitespace and no trailing newline. Verify the
binding to the current host, UID, run, mode, policy version and each target fingerprint before use.
These are contracts only. The pulse service accepts no action verbs.

## Building and sampling

The default build produces a universal app, `minmacsd` and a sibling `minmacs-input`.
Use `MM_ARCH=arm64 ./build.sh --daemon-only` for a local build of the two executables.
The daemon links only libSystem. The input helper links IOKit and CoreFoundation, which
load additional system frameworks on macOS. It receives one byte per tick, returns HID
idle time and the current power source, and stops at EOF. A missing reply leaves those
signals unknown. The helper never receives a state path or a client request.

The daemon accepts `--stay-quiet`. Only the separate test executable built with
`MM_TEST_MODE=1` accepts `--root` and `--clock`. The test executable requires a root.
The default build installs and launches nothing.

A minute point records the first observation in that minute. The hour and day series
take the first point in their respective buckets. Each slot has two copies, with the
active copy selected by a bit in the newest valid header. Each header and point has a
CRC32. The 4 MiB file has 2880 minute, 840 hour, 365 day and 32 × 90 owner slots.
An owner series is written when the caller has an actual measurement. The daemon
leaves owner slots empty until attribution is available.

For 24 hours use minute endpoints. For seven days use hour endpoints. The drift API
returns signed byte loss and decimal GB per day using the actual elapsed seconds.
Sleep leaves a gap. The pulse omits the estimate across a gap by setting the change
measurements to null. With no attribution all measured loss goes into `restMiB`.
