# Reversible actions and returns

M3a adds a separate actor to the [local service](README.md). The HUD and
CLI still use their existing execution paths. The default build installs
nothing. `./build.sh --actor-only` builds the C11 archive and the Foundation
host. The host owns code-signing checks, LocalAuthentication and the Trash
adapter. The daemon and probe have no UI dependencies.

## Proposal and approval

A proposal with verified targets starts the actor on demand. An inspection
of jobs or staged items also starts it. Only the inherited socketpair carries
paths, registrations and complete proposal bindings. The actor reconstructs
the canonical bytes before accepting a plan. Public callers cannot supply a
path. The public socket is `v2/act.sock`, with the same framing, envelope and
host requirements as the pulse socket.

The root-owned file
`/Library/Application Support/no.guerrilla.minmacs/allowed-cdhashes.json`
is a JSON array. Each record has exactly three strings, for example

```json
[{"identifier":"no.guerrilla.minmacs","arch":"arm64","cdhash":"0000000000000000000000000000000000000000"}]
```

The example hash is a placeholder. Enroll the signed client separately for
each architecture using the actual 40 lowercase hex digits of its CDHash.
The actor opens the file without following links. A regular file with one
link, owner root, group wheel and mode 0644 is required. An absent or invalid
list denies requests. The actor checks the connected process by audit token,
signing identifier, active architecture, CDHash, hardened runtime and
entitlements. Test approvals and alternative lists exist only in the separate
fixture executable.

Pass `planId`, `planHash`, `reclaim` and `requestId` to `act`. M3a accepts
only reversible execution. A matching permanent plan is denied and the
jobs page reports `permanent_not_enabled`. Pass `rid` and a new `requestId`
to `undo`. A successful acknowledgement gives a job ID and
`pending_approval`. Inspect `jobs` with that ID on the daemon for the
outcome. A retry with the same request and arguments returns the original
job ID. A second request cannot spend the same plan again.

The serial worker uses a new device-owner approval for each job. A cancelled
or unavailable approval never moves a target. The approval binds the request,
peer, challenge and plan hash, or the return ID and manifest hash. The worker
checks monotonic expiry again after approval and checks the release, Git
state, occupation and inventory before removal.

## Recovery

A linked checkout has a verified APFS copy of the tree and its Git
administration directory plus a Git bundle. The actor retains the original
branch. Undo requires a free checkout and registration path and the saved
branch at the saved commit. A verified producer directory or individual
config file goes to the Trash after its own list has been synced. Its exact
resulting name, volume, inode and digest must still match before undo.
Neither path overwrites an occupied destination.

The six journal segments are bounded to 1,000,000 bytes each. The sixth
is for closing records. Each fixed-size record has a CRC and sequence.
Unrestored returns pin their records. On restart, an interrupted commitment,
unreadable evidence or unknown quarantine entry blocks further work with
`reconcile_blocked`. No other target in that plan is resumed.

The home quarantine is `v2/quarantine`. Optional additional internal APFS
volumes are enrolled in `allowed-volumes.json` beside the peer list, with
the same ownership and mode. Each array entry has a `name` below `/Volumes`
and an uppercase `uuid`. The mount, internal flag and UUID must all match.
The actor checks `.minmacs-quarantine-<uid>` on each enrolled volume. A
`DELETE_STOP` marker in the support root or its v2 directory blocks moves
and put-back. Studio hosts are also stopped independently of the marker.

## One-time import

Run `minmacs-act migrate` with both writers stopped. The mover locks the
service and legacy database, clones the database and any WAL and shared
memory files, checkpoints the copy, and reads its immutable URI with
`/usr/bin/sqlite3`. No SQLite API is linked into the actor. Hourly memory
and disk readings use the existing ring format. Sorted daily owner series
use slots 5 through 27, reserving 0 through 4 for live inventory.

The mover matches the folders in `staged` and `returns` to the latest
undo records and verifies their own `.minmacs` markers and
`.minmacs-items` lists. Open folders and recent returns go under
`v2/returns`. Older closed folders go to `v2/archive` and count as zero
bytes reclaimed. The checksummed `legacy-undo.idx` and a separate restored
marker protect the one-time undo. The completion marker binds the whole
index. A repeat import verifies it without appending duplicate points.
