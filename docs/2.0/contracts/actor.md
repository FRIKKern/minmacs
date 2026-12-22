# Actor approval, removal and recovery

M3a adds a separate actor to the [local service](README.md). The default build installs
nothing. `./build.sh --actor-only` builds the C11 archive and the Foundation
host. The host owns code-signing checks, LocalAuthentication and the Trash
adapter. The daemon and probe have no UI dependencies.

## Release boundary

The ordinary app starts Observatory directly. It ignores old icon preferences
and never starts the legacy graph, expert clocks or socket. It opens the legacy
log, `minmacs.sqlite`, for one purpose. Once a minute it reads the home
volume's free space and keeps it as one point per 5 minutes and one per hour,
pruning older points of those series. This writes only trend points. The app
starts no cleanup, undo, recovery, import, model call or process, and
`MMLegacyEffectsAllowed` stays off. It also accounts for the whole disk: from five
minutes after launch it measures once a day, every 6 hours while nearly full, and
while the disk keeps changing after 30 minutes, then 2 hours, then every 6 hours,
and always after 30 minutes when much came at once or the disk became nearly full.
At background priority it reads names and sizes on the startup volume, opens no file, and replaces
`core/disk-account.json` with the result. Compatibility
CLI verbs still register experts under the M0 read-only guards. Legacy test
executables keep the old graph and isolated fixtures.

## Proposal and approval

After its first pulse, minmacsd starts the actor and requests reconciliation
before serving any client. The bridge can restart a disconnected actor.
Only the inherited socketpair delivers executable targets and Git registrations to the actor.
A local proposal exposes resolved paths for review. The actor reconstructs
the canonical bytes before accepting a plan. Public callers cannot supply a
path. The public socket is `v2/act.sock`, with the same framing, envelope and
host requirements as the pulse socket.

The root-owned file
`/Library/Application Support/no.guerrilla.minmacs/allowed-cdhashes.json`
is a JSON array. Each record has exactly three strings, for example

```json
[{"identifier":"no.guerrilla.minmacs","arch":"arm64","cdhash":"0000000000000000000000000000000000000000"}]
```

The example hash is a placeholder. Enrollment is one administrative step
before startup. Review the exact archive and all six records in
`peer-candidates.json`. Publish the complete list atomically for both
architectures. Use the final signed CDHashes, each with 40 lowercase hex
digits. The array order has no significance.

1. Start `no.guerrilla.minmacs.daemon` from that release. After its first
   pulse the actor validates its daemon parent before opening the journal
   for reconciliation. An unverified parent leaves that actor read-only.
   The actor logs `daemon_unverified` and reports that reason through
   `inspect` with `domain: "jobs", id: "actor"`. Other recovery failures
   report `reconcile_blocked`. Correct enrollment and restart the daemon
   and actor together. Editing the list cannot unblock a skipped recovery.
2. Open the HUD. It verifies the daemon before proposal and job inspection,
   and `no.guerrilla.minmacs.act` before writing to the action socket.
3. The actor verifies the daemon again and checks the connecting HUD as
   `no.guerrilla.minmacs`. Roles are distinct. It rechecks its parent after
   local approval. A restart discards every plan and challenge.

The actor opens the file without following links. A regular file with one
link, owner root, group wheel and mode 0644 is required. An absent or invalid
list denies requests. The actor checks the connected process by audit token,
signing identifier, active architecture, CDHash, hardened runtime and
entitlements. Test approvals and alternative lists exist only in the separate
fixture executable.

The public `targets` keep the plan.v1 shape. For each ordered `preview` row,
compute the fingerprint as SHA-256 over the 64 lowercase ASCII hex digits of
SHA-256 of the `exclusions` array followed by the row JSON. Both JSON values
use compact UTF-8, sorted keys and literal slashes. A row binds its original
probe fingerprint, class, path, bytes and nested output. Parent bytes already
include nested output. Exclusions bind IDs, paths, sizes and reasons. An empty
excluded path means the root is no longer visible. Never truncate to fit a frame.
Observatory checks these fingerprints and the host, run, UID, mode, expiry and
policy in the canonical plan hash. It repeats the proposal after confirmation.
A change requires a new review. Within one inventory generation the daemon
reuses only the path lookup. It samples occupation, reopens the selected
trees, reads Git registrations and checks the generation again.

If the combined lists exceed 63,000 bytes the result has `truncated:true`,
`reason:"preview_too_large"`, `limitBytes`, `targetCount` and `exclusionCount`.
All arrays are empty. The plan ID, hash, expiry and estimate are null. No
plan is reserved or delivered. Request a smaller selection or a reversible
single item and review that proposal afresh.

Pass `planId`, `planHash`, `reclaim` and `requestId` to `act`. The reclaim mode must match the proposal.
A single finding always requires reversible mode and keeps Undo. Only Fix
Everything may request permanent reclaim of two or more verified findings.
A pending, rejected, config-bearing or class R target prevents a permanent plan.
Without a valid M5a [release.v1](release.v1.json) the probe cannot classify a
checkout as P1. The actor verifies the release again before removal.

Before local owner authentication, the actor verifies the complete plan and
shows each P1 checkout and P2 output path, including nested output, in
bounded pages marked "permanent · cannot be undone". Each page identifies
the plan and defaults to Cancel. Ambiguous or oversized entries, dismissal
or expiry refuse the request. Only after the last page does the production
actor create a fresh `LAContext` for that exact plan. It clears both copies
of the one-time challenge after each attempt. Studio DELETE STOP still applies.
A daemon disconnect or restart cannot authorize the next target.

Pass `rid` and a new `requestId`
to `undo`. A successful acknowledgement gives a job ID and
`pending_approval`. Inspect `jobs` with that ID on the daemon for the
outcome. When an acknowledgement is lost, inspect jobs with `id` set to the
original `requestId` and match that field on the returned receipt. Observatory
never resubmits an action automatically. A retry with the same request and arguments returns the original
job ID. A second request cannot spend the same plan again.

For a multi-target plan, the first row is the job summary. Its rid is the
job ID and it owns no return. Each target has a separate rid. If a later
target is refused, the summary reports `partial` and each completed
reversible target keeps its own undo receipt across restarts.

The serial worker uses a new device-owner approval for each job. A cancelled
or unavailable approval never moves a target. The approval binds the request,
peer, challenge and plan hash, or the return ID and manifest hash. The worker
checks monotonic expiry again after approval and checks the release, Git
state, occupation and inventory before removal.

## Permanent removal

A permanent receipt stores the full plan hash in the request digest slot.
The consent byte and operation kind use the previous record's padding.
The actor checks the entire plan again after approval, then each target
at execution. A permanent job reports `outcome: "deleted"` and
`canRestore: false` only after confirming absence. Its byte counts are
available space on the target filesystem immediately before and after.
New reversible jobs also measure available space, including a zero change
when moving to the Trash. An unavailable follow-up measurement is represented
by UINT64_MAX and never affects return eligibility. Other writers and APFS
snapshots may affect the difference.

The actor owns the host lock on the private v2 directory. It also locks
the checkout's common Git directory for each permanent operation, including
standalone producer output. Nested output borrows the checkout's lock.
The journal binds each manifest by SHA-256. Both kinds of manifest record
the common Git path, device and inode. Recovery requires that same lock and
identity before touching a payload or reconciling a checkout. Contention
refuses a live action and blocks recovery.

For a producer directory (P2), the actor writes a synced, read-back manifest
inside a private per-rid directory on the source volume. It binds the
original parent, volume UUID, plan hash and ordered inventory. An exclusive
rename isolates the payload. Before committing, recovery can only move the
intact payload back to a free original path.

After full sync and read-back of the committing receipt, the actor writes
that receipt to a new private file, full-syncs and verifies it, renames it
exclusively to `Q/<rid>/commit` and full-syncs its directory. A committing
record without this matching seal blocks recovery. Live and restarted
deletion both require the exact receipt, including permanent consent,
serial and manifest digest. The actor removes entries in reverse order.
A restart accepts only a verified prefix of the inventory. A checkpoint
records verified absence before the seal and manifest are retired. Recovery
never starts the next target.

For a linked checkout (P1), the fingerprint covers shared Git metadata
and every worktree registration. One walk also computes the digest expected
after removing just that checkout's registration. The serial worker keeps
the before and after digests for completed checkouts in this plan. Each
later target must match every step for its repository, with those exact
registrations absent. A change to any other registration vetoes the action.

The actor records the parent as prepared before starting an approved output
directory. The child gets a separate rid in the same job. If the actor stops
after deleting the output, recovery shows the interrupted parent and the
completed child and leaves the checkout in place.
The actor watches the checkout root, HEAD and index through one kqueue.
It rechecks the remaining inventory, release, merge evidence and process
activity before plain Git worktree removal.

Before committing, the actor full-syncs and verifies
`v2/journal/<rid>.p1.manifest`. This records the checkout path and identity,
inventory hash, registration name, branch, HEAD, repository evidence and
consent. If Git runs past the monotonic deadline, the actor journals and
publishes `unknown` with reason `git_overtime`. It keeps both locks and
waits for Git to exit without sending a signal. The removal process inherits
both lock descriptors so they remain held through Git exit even if the actor
dies. Startup scans the journal directory for every P1 manifest. Missing
segments or a receipt that cannot authenticate a surviving manifest block
recovery. Reconciliation checks
the checkout, registration directory, Git's NUL-delimited worktree list
and branch commit. Verified absence with the branch and commit intact
means deleted. An intact, unchanged, registered checkout means failed
with reason `interrupted`. Conflicting evidence or Studio DELETE STOP
blocks recovery. Startup never runs the removal command.

## M3b scope and pending M6 trials

Discovery and live actions currently cover the home volume only. Startup
also scans quarantine on all enrolled additional internal APFS volumes.
An unverifiable repository or remnant blocks recovery. Wiring and verifying
live targets on enrolled secondary volumes awaits the authorized Air/Studio
M6 trial. That trial still needs a physical isolated 2 GiB APFS volume for
space accounting, interactive Touch ID on Air and the Studio screen-sharing
password dialog. The software fixtures use disposable repositories, local
bare remotes, simulated GitHub replies and test-only authentication decisions.
They check the review text and simulate owner responses. They display neither
the real review alert nor the system device-owner dialog. Real dialog layout,
Touch ID and password entry require separate interactive verification.

## Reversible recovery

A linked checkout has a verified APFS copy of the tree and its Git
administration directory plus a Git bundle. The actor retains the original
branch. Undo requires a free checkout and registration path and the saved
branch at the saved commit. A verified producer directory or individual
config file goes to the Trash after its own list has been synced. Its exact
resulting name, volume, inode and digest must still match before undo.
Neither path overwrites an occupied destination.

The six journal segments are bounded to 1,000,000 bytes each. The sixth
reserves space for in-flight completions and undo. When all ordinary slots
are pinned, the actor refuses new actions and accepts undo. Rotation keeps
a terminal receipt while an older receipt for that return survives elsewhere.
Refused undo attempts appear in the job cache and use no journal space.
Under pressure, the worker compacts each segment into a fully synced
temporary file, renames it over the old segment and syncs the directory.
It preserves the highest serial and removes closed prefixes before their
terminal records. Each fixed-size record has a CRC and sequence. Each open return pins
its latest complete receipt. If an interrupted undo moved nothing, the
new restorable receipt supersedes earlier attempts during compaction.
On restart, the actor compares verified originals and
returns to determine whether an interrupted move finished. Ambiguous
outcomes, unreadable evidence and unknown quarantine entries block further
work with `reconcile_blocked`. No other target in that plan is resumed.

The home quarantine is `~/.minmacs-quarantine`. Optional additional internal APFS
volumes are enrolled in `allowed-volumes.json` beside the peer list, with
the same ownership and mode. Each array entry has a `name` below `/Volumes`
and an uppercase `uuid`. The mount, internal flag and UUID must all match.
The actor checks `<mountpoint>/.minmacs-quarantine/<uid>` on each enrolled volume. A
`DELETE_STOP` marker in the support root or its v2 directory blocks moves
and put-back. Studio hosts are also stopped independently of the marker.

## One-time import

Run `minmacs-act migrate` with both writers stopped. The app is one of them,
since it keeps the disk's free space in the legacy database. Quit it first and
leave it closed until the import has finished. The mover locks the
service and legacy database, clones the database and any WAL and shared
memory files, checkpoints the copy, and reads its immutable URI with
`/usr/bin/sqlite3`. No SQLite API is linked into the actor.
The single checkpointed snapshot at
`v2/archive/legacy-staging/` is reused on retry and accounted as archive
storage with zero bytes reclaimed.

The ring keeps hourly memory and disk independently. Missing fields have
explicit flags. Daily volume has a separate slot. Sorted Noo-Noo kind IDs
map to slots 1 through 32 in `v2/owner-map.json` in a region separate from
live inventory. Unmapped series are reported and saved with all readings
in `v2/archive/unknown-series.json`.

Before the first move, the mover writes each history row once to
`v2/migrate-plan.ndjson`, followed by root mappings, chain manifests and
a SHA-256 footer. It syncs and publishes the file, then reads it through
the same streaming verifier used on restart. One journal checkpoint binds
the import to that digest. The CRC-protected records of `v2/legacy-undo.idx`
hold the open returns outside journal rotation.

The mover verifies staging markers and part lists, Trash witnesses in
`core/trashed`, expert recovery copies and Git bundles. A completed purge
on the independent list accounts for a missing Trash item. A held member
still at its original path must match its recorded identity. The other
members remain available for undo. The inventory and each sealed manifest
retain the device, inode and mode of each surviving Trash item, held
directory and member. Both retry and undo recheck those bindings.
A recoverable done or failed chain
stays open regardless of age. Staged folders move to `v2/returns` or, for
closed returns older than 30 days, `v2/archive`. Trash items stay in place
until an approved restore. Ignored file copies normally do too.

Tracked recovery folders move under `v2/returns/<root-id>/`. For a tracked
file with multiple hard links, the actor counts distinct names in recorded
recovery folders, including those of restored records, and the registered
checkout. Every link must be accounted for on import, retry and undo.
When a failed removal leaves a tracked inode linked to the registered
checkout, the mover also saves the ignored copies as `<rid>.ignored` beside
`<rid>.tracked`. The originals may still occupy their paths if they pass
the removal wall. Undo still requires the checkout path to be free.
Ordinary v2 targets still require a single link per regular file.
Undo recreates
the checkout index at the saved commit, returns the original tracked
inodes, then checks out the remaining paths. It verifies content and
metadata before marking the chain restored. A completed Wrap Up may have
no checkout left. The mover checks its planned root and existing ancestors
before accepting paths below it, then checks each destination again during
restore. The actor never runs a restart, relaunch or expert
command from legacy JSON. Those records remain available as data.

A retry checks the original database and WAL fingerprints and accepts
exactly one matching location for each move. Both locations, neither
location or a different digest stop the import. The mover publishes the
index and completion marker separately by full-syncing a temporary file,
renaming it exclusively and syncing its parent. The actor verifies the
index at startup and looks up return IDs in memory. After acknowledgement,
the serial worker checks the manifest and source files before restoring.
A restored marker prevents a second restore after journal rotation.
