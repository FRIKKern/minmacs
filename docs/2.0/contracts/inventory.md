# Inventory and proposals

The M2 service is read-only. A proposal records an intent in memory for the
current daemon run. It grants no authority to act. No daemon or probe installs
hooks, updates an index, fetches objects, runs a cleanup or writes an owner record.

## Queries

Use the [framed local socket](README.md) and the execution host ID from the pulse.
Each example below is the value of `args`.

```json
{"domain":"trees","cursor":0,"limit":25}
```

`inspect` accepts `disk`, `trees`, `ports`, `agents`, `history`, `jobs`, `returns` and
`staged`. The optional `id` selects one finding or staging record. The cursor
is a zero-based offset into matching rows. A page has at most 100 rows.
`nextCursor` is null at the end. The index may change between reads.
`ageSec` on the page dates discovery. Individual observations have their own
ages. A page reports `incomplete` during a rescan, on lost event coverage
or when a slice failed. A missing root is empty. An inaccessible root
leaves previous sizes and ages in place. Jobs report the worker's busy state, cumulative failures and pause time.
The actor's `returns` index lists only open reversible and imported root receipts.
Its optional `id` selects an exact return ID. Pages carry `rows`, `nextCursor`
and an opaque `revision` that changes with the index or actor restart. Discard
mixed revisions. A blocked actor replies with empty rows and a `reason`.
The HUD checks the chosen receipt again by ID before and after confirmation.
Only the actor can authorize and restore it.

History keeps up to 60 free-space observations. Ports come from the local
user's listening sockets. Agent counts come from the daemon's kernel sampler.

```json
{"findingIds":["62f4c9df98d00efb4e79ccbc59daf9ee","902abcd1340123456789abcdef012345"],"mode":"permanent"}
```

`propose` accepts 1 through 64 distinct finding IDs. The default
mode is `reversible`. A stale pulse, an unknown ID or overlapping targets
fails the request. A protected tree has class `V`. An otherwise verified tree
holding an ignored `.env` or `.env.local` stays protected. Each such file has
its own class `R` row with the parent tree ID in `rid` and the file's logical
size in `bytes`. Its ID is the first 32 hexadecimal digits of SHA-256 over
the tree ID, a slash and the basename. Select a config file by itself.
Every single finding requires reversible mode. Only Fix
Everything may request a permanent plan for two or more verified P1 or P2
findings. A single, rejected or pending finding prevents a permanent plan
ID, hash or expiry from being issued. Diagnostics remain available. Only complete class
`P` trees count towards `reclaimMiB`. Missing proof goes
into `pending`, with a reason. A foreground receipt check runs asynchronously
when requested. Repeat the query to see its result. An empty target set gives
null plan ID, hash and expiry.

Before issuing a plan, the daemon takes one fresh snapshot of working
directories and open vnode paths for the local user. A process in the
checkout vetoes its tree and any config target as `occupied`. An incomplete
snapshot rejects candidates as `unverified_activity`. A change to event
coverage or a replacement of inventory rows during this check makes the
request stale. The daemon checks the inventory generation, target identity,
class, fingerprint and expiry under the same lock it holds to store the plan.

The [canonical plan](plan.v1.json) uses whole monotonic seconds. Divide
`expiresAtMonoMs` by 1000 to recover `expiresAt`. The host, run, uid and policy
version 1 bind the result. A target fingerprint hashes the filesystem ID,
device, inode, ancestor identities, size, modification time, modes, types,
inventory and Git metadata digests, HEAD, branch, index, owner class and
evidence expiry. It also binds the owner and release records and any
producer or receipt used. A config target adds its own ID and file facts.
Expiry is bounded by the remaining evidence lifetime and 299 seconds from
observation. The daemon keeps 32 live plans and returns `busy` when all slots
are occupied. A retry with exactly the same canonical bytes reuses the plan.
No action verb is exposed.

## Owner evidence

The support root is the user's `Library/Application Support/MinMacs`.
The following conventions cover fields that live outside the seven-field
[release contract](release.v1.json). They are inputs from the owner. M2
provides only the reader.

* The tree ID is the first 32 lowercase hexadecimal digits of SHA-256 over
  the absolute checkout path. The common ID is the full lowercase SHA-256
  of the absolute shared `.git` directory path. Neither input has a trailing slash
  or newline. The repository ID in a GitHub receipt is the decimal
  `repository.databaseId` as a string.
* `v2/releases/<treeId>.json` is the release. A sibling `<treeId>.lock` vetoes it.
  Generation must be positive. Host, tree, repository, HEAD, current generation
  and session must match. The expiry is an exclusive Unix second.
* `v2/owners/<treeId>.json` has exactly the fields below. The PID start time is
  Unix microseconds. The PID must have exited or belong to a different process.
  The owner publishes a new generation on reopen. Confirmation time is in
  Unix seconds. An empty target OID or zero confirmation disables local proof.
  A PR number of zero disables the receipt check.

```json
{
  "repoId":"1234",
  "commonId":"d20a8dc136fcba94144a8f56472f143a40645ff801969bb2f6c302b97a8034c3",
  "repository":"fixture/repo",
  "session":"session-1",
  "generation":1,
  "pid":12345,
  "startTime":1797281900000000,
  "targetBranch":"main",
  "targetOid":"",
  "confirmedAt":0,
  "pr":42
}
```

The GitHub path requires an exact HTTPS or SSH GitHub origin ending in `.git`.
The receipt helper reads a dedicated read-only generic password from Keychain
with service `no.guerrilla.minmacs.github.readonly` and account `github.com`.
The owner provisions the credential with read access to pull requests.
The helper refuses interactive authentication. Its fixed TLS GraphQL query
sends the owner, repository name and PR number to GitHub. The token stays
inside the helper. The returned repository ID, base branch, merged state and
original head OID must match. The worker queues up to 64 distinct requests,
spaces attempts by ten seconds and
backs off for fifteen minutes when ten or fewer requests remain. Network,
credential or quota failures leave the finding protected.

## Generated files

The data in [the producer registry](../../../registry/producers.tsv) names
the directory, producer, recipe and required manifest. An ignored directory
also requires a matching producer record at `v2/producers/<treeId>.json`.
The record contains `producer`, `recipe`, `directory`, `outputs`, `pid` and
`startTime`. The producer must have stopped. Start with an empty digest.
For each ignored output in Git's NUL-separated order, hash the previous
digest, a colon, the relative path, a colon and the lowercase SHA-256 of
the file. Each digest is lowercase SHA-256 hex. The final digest must equal
`outputs`. One record can attest at most 2,048 regular files under one registered
directory. The verifier streams each file through SHA-256. A verified output
directory with no tracked files may also appear as a child target on the
daemon, with its tree ID in `rid`. Unknown, linked or changed files
prevent eligibility.

## Boundaries

The daemon serializes local slices and foreground checks in one worker.
A local slice has two seconds and a foreground check has five. The worker
samples the owned process group every 100 ms and cancels above 32 MiB
aggregate RSS or one second of CPU, including reaped children.
The supervisor keeps the group ID established at spawn even if the
leader exits first. It allows 500 ms for group cleanup before reporting
a failed slice. The next probe can start only after the leader has been
reaped and the old group has disappeared. Once the leader is reaped,
the supervisor only checks for group existence because the ID may have
been reused. The supervisor limits each reply
to 256 KiB and the derived index to 640 rows. Three failures within ten minutes pause
the worker for fifteen minutes. Failed checks retain old sizes and ages.
A partial listener or staged scan leaves the last complete batch intact.
Owner bytes keep their measurement time in the ring. Attribution requires
both measurements to coincide with the free-space endpoints. Mixed-time
worktree totals have no single endpoint.
The daemon drops the derived index at its 12 MB threshold.

Pressure, unknown activity, Stay Quiet and a sprint with a build cancel
background probes. A sprint without a build permits a single throttled
APFS and changed-root check every ten minutes with a 50 ms CPU limit.
The next ordinary scan verifies any pending checkouts.

The separate `minmacs-events` helper watches the home folder and the
common Git directories discovered from checkout registrations with
FSEvents. It checks their ancestors for moves and records the event ID in
the private `inventory.cursor` file. A lost stream, root change or unmount
retires the helper. The supervisor sends SIGTERM to the helper's group.
If the helper is still running after 100 ms, the supervisor sends SIGKILL
to the group and polls for exit for up to another 500 ms.
The watch thread keeps up to four late children and checks for exit
without blocking during normal operation and once more at shutdown.
If all four slots are occupied, a replacement waits for a free slot.
Only a replacement stream that started successfully
can trigger a fresh scan. Heartbeats report liveness alone.
Checkout, Git administration and evidence changes invalidate tree verdicts
as a group. A lost stream, a dropped event or an
interrupted probe cannot renew evidence. The worker checks the event
generation before accepting a reply. Every daemon restart begins with an
empty index and requires discovery and fresh verification.

Discovery covers direct and repository-grouped checkouts below
`~/pilot-worktrees` and `~/.t3/worktrees`. Directory traversal stays on the
startup filesystem, refuses symlinks and stops at 48 levels or 262,144
entries per measurement. Each probe enumerates the local, non-removable
APFS startup pair and checks each path component's device before opening it.
A startup probe checks the Apple Git signature
and pins the path, device and inode for the run. Each invocation rechecks
the identity without following symlinks. The probe compares the registered
branch and HEAD, exact on-disk path spelling, blob hashes and executable bits
with the index. A case-only rename vetoes the checkout as `path_case_drift`.
It indexes working directories and open vnode paths across both roots for
the current user and rechecks session records and locks after the snapshot.
An incomplete process snapshot vetoes eligibility.
The checks deliberately protect unsupported Git
configuration, nonstandard registrations, unknown index formats, gitlinks,
skip-worktree paths and assume-unchanged files. Disk estimates deduplicate
hard links within each walk. They do not predict APFS clone savings.
Preboot and snapshot private sizes remain null.

The separate chain reader can access only the two read-only database and
WAL descriptors through its SQLite VFS. Its WAL index is private memory.
An invalid marker produces an unverified staged row. A changed input,
missing reader, failed read, malformed reply or 500 ms reader timeout
leaves the last complete staged batch and its observation times intact.
The worker never recovers or modifies a staged entry.
