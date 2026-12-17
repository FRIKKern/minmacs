# ===== Stuck: a read macOS holds for a prompt never holds the socket or the graph, D3 =====
# Sourced by test.sh. The field's hang of 2026-11-29: an update re-signed the app, macOS asked "MinMacs would like to
# access files on a removable volume", and the open() behind it waited for an answer nobody gave. The session read
# held its lock in that open(), the socket's line waited on the lock for a cold build, accepts stopped, and every
# CLI call got "No MinMacs app is running". test/stuck/tool.m holds a fixture folder's open() with a check's hook and
# makes a fixture folder read as a removable volume with a check's classifier: no real prompt, volume or app.
# Every fixture lives in $MINMACS_HOME, and the tool runs as one process that stops itself.

st_dir="$MINMACS_HOME/stuck.$$"
mkdir -p "$st_dir/bin"
st_bin="$st_dir/bin/stuck-$$"
st_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS -DMM_VERSION=\"2.0.0\""
# shellcheck disable=SC2086
$st_cc $(find Sources/Core Sources/UI Sources/CLI Sources/Experts -name '*.m' | LC_ALL=C sort) test/stuck/tool.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  -o "$st_bin" >"$st_dir/clang.log" 2>&1
st_r=$?
check "stuck: the test tool builds with no warnings" 0 "$st_r"
[ "$st_r" = 0 ] || tail -20 "$st_dir/clang.log"
st_tab=$(printf '\t')
st_run() { st_ended=no; while IFS="$st_tab" read -r st_tag st_n st_w st_g; do
  [ "$st_tag" = CHECK ] && check "$st_n" "$st_w" "$st_g"; [ "$st_tag" = END ] && st_ended=yes; done; }
st_jsonl() { mkdir -p "$(dirname "$1")"; printf '{"type":"user","cwd":"%s","timestamp":"2026-11-29T10:00:00.000Z"}\n' "$st_dir" >"$1"; }

echo "-- the session read sits in an open(): ping, awake --json and the graph go on"
st_h="$st_dir/hang"
st_jsonl "$st_h/claude/projects/held-proj/held-session.jsonl"
# Its own home, so the socket and the log are this run's alone. The tool stops Core and exits by itself.
# core.sock's path must fit in sun_path, 104 bytes with its NUL, and under a long TMPDIR "$st_h/home/core.sock" does
# not. So this home is a short folder of the run's own under /tmp, removed at the end of the section.
st_hh=$(test_fixture_root /tmp) || st_hh=""
# An empty MINMACS_HOME would be the real support folder, so with no folder the run points at one that is not there.
[ -n "$st_hh" ] || st_hh="$st_dir/no-short-home"
MINMACS_HOME="$st_hh" CLAUDE_CONFIG_DIR="$st_h/claude" CODEX_HOME="$st_h/codex" MINMACS_ROOTS="$st_h/none" \
  MINMACS_TEST_STALL_NOTICE=3 MINMACS_UNATTENDED=1 \
  perl -e 'alarm shift; exec @ARGV' 120 "$st_bin" hang "$st_h/claude/projects/held-proj" >"$st_dir/hang.out" 2>"$st_dir/hang.err"
check "stuck: the hang run ends by itself" 0 "$?"
st_run <"$st_dir/hang.out"
check "stuck: the hang run printed every check" yes "$st_ended"

echo "-- removable volumes: left alone without Full Disk Access"
st_v="$st_dir/vol"
mkdir -p "$st_v/home" "$st_v/usb/proj" "$st_v/local/x"
st_jsonl "$st_v/claude/projects/local-proj/local-session.jsonl"
st_jsonl "$st_v/usb/proj/usb-session.jsonl"
ln -s "$st_v/usb/proj" "$st_v/claude/projects/tousb"
ln -s "$st_v/usb" "$st_v/tousb"
ln -s "$st_v/local" "$st_v/tolocal"
ln -s loop "$st_v/loop"
for st_repo in "$st_v/usb/repos/r1" "$st_v/local/repos/r2"; do
  mkdir -p "$st_repo" && git -C "$st_repo" init -q && git -C "$st_repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
done
for st_mode in volumes fda; do
  MINMACS_HOME="$st_v/home" CLAUDE_CONFIG_DIR="$st_v/claude" CODEX_HOME="$st_v/codex" \
    MINMACS_ROOTS="$st_v/usb/repos:$st_v/local/repos" MINMACS_UNATTENDED=1 \
    perl -e 'alarm shift; exec @ARGV' 60 "$st_bin" "$st_mode" "$st_v" >"$st_dir/$st_mode.out" 2>"$st_dir/$st_mode.err"
  check "stuck: the $st_mode run ends by itself" 0 "$?"
  st_run <"$st_dir/$st_mode.out"
  check "stuck: the $st_mode run printed every check" yes "$st_ended"
done

echo "-- unreadable worktree roots keep their last count"
st_roots="$(cd "$st_dir" && pwd -P)/roots"; testpath "$st_roots"
mkdir -p "$st_roots/guarded/repo" "$st_roots/plain/repo" "$st_roots/open"
for st_repo in "$st_roots/guarded/repo" "$st_roots/plain/repo"; do
  git -C "$st_repo" -c init.defaultBranch=main init -q
  git -C "$st_repo" -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false commit -q --allow-empty -m init
done
git -C "$st_roots/guarded/repo" worktree add -qb fixture "$st_roots/open/extra"
st_status() {
  MINMACS_HOME="$st_roots/$1" MINMACS_ROOTS="${4:-$st_roots/guarded:$st_roots/plain}" MINMACS_COLD=1 MINMACS_UNATTENDED=1 \
    perl -e 'alarm shift; exec @ARGV' 45 "$st_bin" roots "$st_roots" "$2" "${3:-json}"
}
st_wf="next(e for e in j['experts'] if e['expert'] == 'workforest')"
st_status home granted >"$st_roots/read.json"
check "roots: the readable scan finds all three checkouts" 3 "$(json "$st_wf['findings']" <"$st_roots/read.json")"
st_status new denied >"$st_roots/new.json"
check "roots: a guarded root is reported even on the first scan" 'guarded not readable None' \
  "$(json "' '.join([r['path'].split('/')[-1], r['state'], str(r['lastKnownCheckouts'])]) if (r := (j.get('unreadableWorktreeRoots') or [{}])[0]).get('path') else 'absent'" <"$st_roots/new.json")"
st_status home denied >"$st_roots/denied.json"
check "roots: an unreadable guarded root retains its previous count" '2 1' \
  "$(json "str((j.get('unreadableWorktreeRoots') or [{}])[0].get('lastKnownCheckouts')) + ' ' + str($st_wf['findings'])" <"$st_roots/denied.json")"
st_status home denied text >"$st_roots/denied.txt"
check "roots: plain status names the root and the previous count" 1 \
  "$(grep -c '/guarded .*not readable.*2 checkouts last seen' "$st_roots/denied.txt")"
st_notices() {
  /usr/bin/sqlite3 -readonly "$st_roots/${2:-home}/minmacs.sqlite" "SELECT count(*) FROM rows WHERE tbl = 'notice' AND expert = 'workforest' AND instr(json_extract(body, '\$.text'), '/$1') > 0" 2>/dev/null
}
check "roots: repeated scans and restart log one notice per denied root" 1 "$(st_notices guarded)"
mkdir -p "$st_roots/legacy"
python3 -I -c 'import json, sys; print(json.dumps({sys.argv[1]: {"fp": "", "at": 1, "value": {}}}))' \
  "$st_roots/guarded/repo" >"$st_roots/legacy/git.json"
st_status legacy denied >"$st_roots/legacy.json"
check "roots: the previous build's git cache supplies a last known count" 1 \
  "$(json "(j.get('unreadableWorktreeRoots') or [{}])[0].get('lastKnownCheckouts')" <"$st_roots/legacy.json")"
check "roots: a denied scan does not discard the previous build's git cache" True \
  "$(json "'$st_roots/guarded/repo' in j" <"$st_roots/legacy/git.json")"
chmod 000 "$st_roots/guarded"
st_status guarded-posix granted >"$st_roots/guarded-posix.json"
chmod 700 "$st_roots/guarded"
check "roots: a guarded root refused by the worker is reported on its first scan" 'not readable' \
  "$(json "(j.get('unreadableWorktreeRoots') or [{}])[0].get('state')" <"$st_roots/guarded-posix.json")"
chmod 000 "$st_roots/plain/repo"
st_status home granted >"$st_roots/posix.json"
chmod 700 "$st_roots/plain/repo"
check "roots: the worker catches a previously readable repo inside a root" 'repo 1' \
  "$(json "r['path'].split('/')[-1] + ' ' + str(r['lastKnownCheckouts']) if (r := (j.get('unreadableWorktreeRoots') or [{}])[0]).get('path') else 'absent'" <"$st_roots/posix.json")"
check "roots: the denied repo also gets a notice" 1 "$(st_notices plain/repo)"
mv "$st_roots/plain/repo" "$st_roots/open/"
st_status home granted >"$st_roots/recovered.json"
check "roots: recovery clears the notice from status and counts real removals" '0 2' \
  "$(json "str(len(j.get('unreadableWorktreeRoots', []))) + ' ' + str($st_wf['findings'])" <"$st_roots/recovered.json")"
st_status home denied >"$st_roots/denied-again.json"
check "roots: a new loss after recovery writes a new notice" 2 "$(st_notices guarded)"

echo "-- an unverified built-in default root in a guarded folder, issue #311"
# ~/Documents/GitHub without Full Disk Access: the guard stops at Documents, so nothing shows GitHub was ever made.
st_default() {
  env -u MINMACS_ROOTS MINMACS_HOME="$st_roots/$1" MINMACS_TEST_DEFAULT_ROOTS="$3" MINMACS_COLD=1 MINMACS_UNATTENDED=1 \
    perl -e 'alarm shift; exec @ARGV' 45 "$st_bin" roots "$st_roots" "$2"
}
st_row="' '.join([r['path'].split('/')[-1], r['state'], str(r['lastKnownCheckouts'])]) if (r := (j.get('unreadableWorktreeRoots') or [{}])[0]).get('path') else 'absent'"
st_default default-missing denied "$st_roots/guarded/GitHub" >"$st_roots/default-missing.json"
check "roots: a built-in default never seen in a guarded folder gets no unreadable row" absent \
  "$(json "$st_row" <"$st_roots/default-missing.json")"
st_n=$(st_notices guarded/GitHub default-missing)
check "roots: and no notice" 0 "${st_n:-0}"
st_status configured-missing denied json "$st_roots/guarded/GitHub" >"$st_roots/configured-missing.json"
check "roots: the same path as a configured root is still reported on its first scan" 'GitHub not readable None' \
  "$(json "$st_row" <"$st_roots/configured-missing.json")"
st_default default-seen granted "$st_roots/guarded" >/dev/null
st_default default-seen denied "$st_roots/guarded" >"$st_roots/default-seen.json"
check "roots: a built-in default with checkouts seen before is reported with its count" 'guarded not readable 2' \
  "$(json "$st_row" <"$st_roots/default-seen.json")"
check "roots: and gets its notice" 1 "$(st_notices guarded default-seen)"

echo "-- linked worktree metadata can be denied even when stat succeeds"
st_extra="$st_roots/open/extra"
st_commondir="$st_roots/guarded/repo/.git/worktrees/extra/commondir"
st_seed_caches() {
  python3 -I -c 'import json, pathlib, sys
for name in ("git.json", "sizes.json"):
    (pathlib.Path(sys.argv[1]) / name).write_text(json.dumps({
        path: {"fp": "", "at": 1, "value": {}} for path in sys.argv[2:]}))' "$@"
}
st_cached() {
  # Git retains the prune time so a delayed writer cannot revive a stale status.
  # Only a dated marker with no payload counts as pruned. Sizes forget the key.
  python3 -I -c 'import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
git, sizes = (json.loads((root / name).read_text()) for name in ("git.json", "sizes.json"))
for path in sys.argv[2:]:
    row = git.get(path, {})
    if row.get("deleted") is True:
        assert set(row) == {"deleted", "at"} and row["at"] > 1, row
        del git[path]
print(*(sum(path in cache for path in sys.argv[2:]) for cache in (git, sizes)))' "$@"
}
st_status metadata granted >/dev/null
# Retain the cache even when its keys use the /private/var spelling and the inventory uses /var.
st_seed_caches "$st_roots/metadata" "$st_extra"
for st_file in "$st_extra/.git" "$st_commondir"; do
  chmod 000 "$st_file"
  st_status metadata granted >"$st_roots/metadata-denied.json"
  chmod 644 "$st_file"
  check "roots: denied ${st_file##*/} retains the linked worktree count outside the roots" \
    'extra not readable 1 1 Permission to read this folder was denied.' \
    "$(json "r['path'].split('/')[-1] + ' ' + r['state'] + ' ' + str(r['lastKnownCheckouts']) + ' ' + str($st_wf['findings']) + ' ' + r['reason'] if (r := (j.get('unreadableWorktreeRoots') or [{}])[0]) else 'absent'" <"$st_roots/metadata-denied.json")"
  check "roots: denied ${st_file##*/} retains the linked worktree in both caches" '1 1' \
    "$(st_cached "$st_roots/metadata" "$st_extra")"
done
mv "$st_extra/.git" "$st_extra/gitfile"
st_status metadata granted >"$st_roots/metadata-missing.json"
mv "$st_extra/gitfile" "$st_extra/.git"
check "roots: a missing .git file clears the denial" 0 "$(json "len(j['unreadableWorktreeRoots'])" <"$st_roots/metadata-missing.json")"
check "roots: a missing .git file lets the checkout leave both caches" '0 0' "$(st_cached "$st_roots/metadata" "$st_extra")"

echo "-- an external checkout with search permission alone is unreadable"
st_status external-access granted >/dev/null
st_seed_caches "$st_roots/external-access" "$st_extra"
chmod 100 "$st_extra"
check "roots: the external .git is readable but its folder cannot be listed" yes \
  "$([ -x "$st_extra" ] && [ ! -r "$st_extra" ] && [ -r "$st_extra/.git" ] && echo yes)"
st_status external-access granted >"$st_roots/external-denied.json"
chmod 755 "$st_extra"
check "roots: discovery excludes the unreadable external checkout and retains its count" 'extra 1 1' \
  "$(json "' '.join([r['path'].split('/')[-1], str(r['lastKnownCheckouts']), str($st_wf['findings'])]) if (r := (j['unreadableWorktreeRoots'] or [{}])[0]) else 'absent'" <"$st_roots/external-denied.json")"
check "roots: the unreadable external checkout stays in both caches" '1 1' \
  "$(st_cached "$st_roots/external-access" "$st_extra")"

echo "-- a denied gitdir backpointer hides a linked checkout outside the roots"
st_git="$st_roots/guarded/repo/.git"
st_backpointer="${st_commondir%/*}/gitdir"
st_status backpointer granted >"$st_roots/backpointer-read.json"
check "roots: the readable backpointer discovers the external checkout" 2 \
  "$(json "$st_wf['findings']" <"$st_roots/backpointer-read.json")"
st_seed_caches "$st_roots/backpointer" "$st_extra"
st_back_inventory="$st_roots/backpointer/workforest/repo-scan.json"
st_back_before=$(json "json.dumps(j['trees'], sort_keys=True)" <"$st_back_inventory")
chmod 000 "$st_backpointer"
check "roots: the backpointer alone is unreadable" yes \
  "$([ -r "$st_git" ] && [ -r "$st_git/worktrees" ] && [ -r "$st_commondir" ] && [ -r "$st_extra/.git" ] && [ ! -r "$st_backpointer" ] && echo yes)"
st_status backpointer granted >"$st_roots/backpointer-denied.json"
st_status backpointer granted >/dev/null
chmod 644 "$st_backpointer"
check "roots: the denied backpointer reports one prior checkout and leaves the readable checkouts live" \
  ".git/worktrees/extra/gitdir not readable 1 1 Check Full Disk Access for MinMacs and the folder's permissions." \
  "$(json "' '.join([r['path'].split('/repo/')[-1], r['state'], str(r['lastKnownCheckouts']), str($st_wf['findings']), r['reason']]) if (r := (j.get('unreadableWorktreeRoots') or [{}])[0]) else 'absent'" <"$st_roots/backpointer-denied.json")"
check "roots: the denied backpointer retains the prior inventory" "$st_back_before" \
  "$(json "json.dumps(j['trees'], sort_keys=True)" <"$st_back_inventory")"
check "roots: the denied backpointer retains the external checkout in both caches" '1 1' \
  "$(st_cached "$st_roots/backpointer" "$st_extra")"
check "roots: the denied backpointer is logged once across scans" 1 "$(st_notices '.git/worktrees/extra/gitdir' backpointer)"
python3 -I - "$st_back_inventory" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
inventory = json.loads(path.read_text())
for checkout in inventory['trees'].values():
    checkout.pop('gitDir', None)
    checkout.pop('discoveredBy', None)
path.write_text(json.dumps(inventory))
PY
chmod 000 "$st_backpointer"
st_status backpointer granted >"$st_roots/backpointer-upgrade.json"
chmod 644 "$st_backpointer"
check "roots: an older inventory still supplies the linked checkout count and keeps both cache keys" '1 1 1' \
  "$(json "(j.get('unreadableWorktreeRoots') or [{}])[0].get('lastKnownCheckouts')" <"$st_roots/backpointer-upgrade.json") $(st_cached "$st_roots/backpointer" "$st_extra")"
st_status backpointer granted >"$st_roots/backpointer-recovered.json"
check "roots: restoring the backpointer clears the denial and rediscovers the checkout" '0 2' \
  "$(json "str(len(j['unreadableWorktreeRoots'])) + ' ' + str($st_wf['findings'])" <"$st_roots/backpointer-recovered.json")"
st_seed_caches "$st_roots/backpointer" "$st_extra"
mv "$st_backpointer" "$st_backpointer.moved"
st_status backpointer granted >"$st_roots/backpointer-missing.json"
mv "$st_backpointer.moved" "$st_backpointer"
check "roots: a missing backpointer reports no denial and allows cache pruning" '0 0 0' \
  "$(json "len(j['unreadableWorktreeRoots'])" <"$st_roots/backpointer-missing.json") $(st_cached "$st_roots/backpointer" "$st_extra")"

echo "-- a pipe at .git is treated as absent metadata"
st_status metadata-pipe granted json "$st_roots/guarded" >"$st_roots/metadata-pipe-before.json"
check "roots: the pipe fixture starts with the main and linked checkouts" 2 \
  "$(json "$st_wf['findings']" <"$st_roots/metadata-pipe-before.json")"
st_seed_caches "$st_roots/metadata-pipe" "$st_extra"
mv "$st_extra/.git" "$st_extra/.git.saved"
mkfifo "$st_extra/.git"
check "roots: the linked checkout's .git was replaced with a pipe" 0 "$?"
st_status metadata-pipe granted json "$st_roots/guarded" >"$st_roots/metadata-pipe.json"
rm "$st_extra/.git"
mv "$st_extra/.git.saved" "$st_extra/.git"
check "roots: a .git pipe leaves only the main checkout and prunes both caches" '0 1 0 0' \
  "$(json "str(len(j['unreadableWorktreeRoots'])) + ' ' + str($st_wf['findings'])" <"$st_roots/metadata-pipe.json") $(st_cached "$st_roots/metadata-pipe" "$st_extra")"

echo "-- linked metadata read errors other than absence keep the last checkout"
st_status read-error granted >/dev/null
st_seed_caches "$st_roots/read-error" "$st_extra"
st_error_inventory="$st_roots/read-error/workforest/repo-scan.json"
st_error_before=$(json "json.dumps(j['trees'], sort_keys=True)" <"$st_error_inventory")
# A directory at a metadata path gives EISDIR without any injected errors or real disk failure.
for st_file in "$st_backpointer" "$st_commondir"; do
  mv "$st_file" "$st_file.saved"
  mkdir "$st_file"
  st_status read-error granted >"$st_roots/read-error.json"
  rmdir "$st_file"
  mv "$st_file.saved" "$st_file"
  case "$st_file" in "$st_backpointer") st_report=gitdir ;; *) st_report=extra ;; esac
  check "roots: the ${st_file##*/} read error keeps the count and hides the checkout" "$st_report 1 1 The scan stopped with Is a directory." \
    "$(json "' '.join([r['path'].split('/')[-1], str(r['lastKnownCheckouts']), str($st_wf['findings']), r['reason']]) if (r := (j['unreadableWorktreeRoots'] or [{}])[0]) else 'absent'" <"$st_roots/read-error.json")"
  check "roots: the ${st_file##*/} read error keeps the inventory and both cache keys" 'yes 1 1' \
    "$([ "$st_error_before" = "$(json "json.dumps(j['trees'], sort_keys=True)" <"$st_error_inventory")" ] && echo yes) $(st_cached "$st_roots/read-error" "$st_extra")"
done

echo "-- a failed inventory lock still filters and reports the scan"
st_status lock granted >/dev/null
st_unverified="$st_roots/unverified"
st_seed_caches "$st_roots/lock" "$st_extra" "$st_unverified"
st_inventory="$st_roots/lock/workforest/repo-scan.json"
st_inventory_before=$(cksum <"$st_inventory")
# The encompassing root can report a checkout in the guarded root. The index must still filter it.
st_status lock denied lock "$st_roots:$st_roots/guarded" >"$st_roots/lock-denied.json"
check "roots: lock failure still filters the guarded checkouts found through another root" 1 \
  "$(json "$st_wf['findings']" <"$st_roots/lock-denied.json")"
check "roots: lock failure still reports the unreadable root with its previous count" 'guarded 2' \
  "$(json "' '.join([r['path'].split('/')[-1], str(r['lastKnownCheckouts'])]) if (r := (j.get('unreadableWorktreeRoots') or [{}])[0]) else 'absent'" <"$st_roots/lock-denied.json")"
check "roots: lock failure preserves denied and unverified entries in both caches" '2 2' \
  "$(st_cached "$st_roots/lock" "$st_extra" "$st_unverified")"
check "roots: lock failure leaves the inventory intact" "$st_inventory_before" "$(cksum <"$st_inventory")"

echo "-- a failed inventory write keeps both caches and leaves notices pending"
st_status save granted >/dev/null
st_seed_caches "$st_roots/save" "$st_extra" "$st_unverified"
st_save_dir="$st_roots/save/workforest"
st_inventory_before=$(cksum <"$st_save_dir/repo-scan.json")
# The existing lock file stays writable. The atomic write needs to create a file in this folder.
chmod 500 "$st_save_dir"
st_status save denied >"$st_roots/save-denied.json"
st_status save denied >/dev/null
chmod 700 "$st_save_dir"
check "roots: a failed write still reports the previous count and filters the live list" '2 0' \
  "$(json "str((j['unreadableWorktreeRoots'] or [{}])[0].get('lastKnownCheckouts')) + ' ' + str($st_wf['findings'])" <"$st_roots/save-denied.json")"
check "roots: failed writes leave the inventory intact" "$st_inventory_before" "$(cksum <"$st_save_dir/repo-scan.json")"
check "roots: failed writes preserve denied and unverified entries in both caches" '2 2' \
  "$(st_cached "$st_roots/save" "$st_extra" "$st_unverified")"
check "roots: failed writes emit no notices" 0 "$(st_notices guarded save)"
st_status save denied >/dev/null
st_status save denied >/dev/null
check "roots: a successful retry logs the denial once" 1 "$(st_notices guarded save)"
check "roots: a successful retry keeps the denied cache keys and prunes unverified ones" '1 1 0 0' \
  "$(st_cached "$st_roots/save" "$st_extra") $(st_cached "$st_roots/save" "$st_unverified")"

echo "-- the app and cold CLI have separate notice histories"
st_status contexts denied app && st_status contexts granted >"$st_roots/cold-granted.json"
check "roots: cold status can read the guarded worktrees while the app is denied" '0 2' \
  "$(json "str(len(j['unreadableWorktreeRoots'])) + ' ' + str($st_wf['findings'])" <"$st_roots/cold-granted.json")"
st_status contexts denied app
check "roots: a successful cold scan leaves the app denial deduplicated" '0 1' "$? $(st_notices guarded contexts)"
st_status contexts granted app && st_status contexts denied app
check "roots: recovery in the app lets it report a subsequent denial" '0 2' "$? $(st_notices guarded contexts)"

echo "-- a cache-only upgrade cannot identify the checkout behind a denied backpointer"
st_stale="$st_roots/open/stale"
mkdir -p "$st_roots/cache-only"
st_seed_caches "$st_roots/cache-only" "$st_extra" "$st_stale"
chmod 000 "$st_backpointer"
st_status cache-only granted >"$st_roots/cache-only-denied.json"
check "roots: a cache-only scan reports the denial with an unknown count" '1 None' \
  "$(json "str(len(j['unreadableWorktreeRoots'])) + ' ' + str((j['unreadableWorktreeRoots'] or [{}])[0].get('lastKnownCheckouts'))" <"$st_roots/cache-only-denied.json")"
check "roots: the first partial scan keeps unresolved cache keys" '2 2' \
  "$(st_cached "$st_roots/cache-only" "$st_extra" "$st_stale")"
st_status cache-only granted >/dev/null
chmod 644 "$st_backpointer"
check "roots: another partial scan still keeps unresolved cache keys" '2 2' \
  "$(st_cached "$st_roots/cache-only" "$st_extra" "$st_stale")"
st_status cache-only granted >"$st_roots/cache-only-recovered.json"
check "roots: a readable scan verifies the external checkout and prunes stale cache keys" '0 2 0 0' \
  "$(json "str(len(j['unreadableWorktreeRoots'])) + ' ' + str($st_wf['findings'])" <"$st_roots/cache-only-recovered.json") $(st_cached "$st_roots/cache-only" "$st_stale")"

echo "-- two roots can reach the same denied backpointer"
st_alias="$st_roots/alias-root"
ln -s "$st_roots/guarded" "$st_alias"
st_status alias granted json "$st_roots/guarded:$st_alias" >/dev/null
st_seed_caches "$st_roots/alias" "$st_extra"
chmod 000 "$st_backpointer"
st_status alias granted json "$st_alias:$st_roots/guarded" >"$st_roots/alias-denied.json"
st_status alias granted json "$st_roots/guarded" >/dev/null
chmod 644 "$st_backpointer"
check "roots: aliased backpointer denials produce one row with the checkout count" '1 1' \
  "$(json "str(len(j['unreadableWorktreeRoots'])) + ' ' + str((j['unreadableWorktreeRoots'] or [{}])[0].get('lastKnownCheckouts'))" <"$st_roots/alias-denied.json")"
check "roots: an alias and its target log the same continuing denial once" 1 "$(st_notices '.git/worktrees/extra/gitdir' alias)"
check "roots: a denied backpointer reached by aliases retains both cache keys" '1 1' \
  "$(st_cached "$st_roots/alias" "$st_extra")"

echo "-- a denial listing worktrees leaves the readable main checkout live"
st_status catalog granted >/dev/null
st_seed_caches "$st_roots/catalog" "$st_extra"
chmod 000 "$st_git/worktrees"
st_status catalog granted >"$st_roots/catalog-denied.json"
chmod 755 "$st_git/worktrees"
check "roots: a denied catalog reports only the missing linked checkout" '.git/worktrees 1 1' \
  "$(json "' '.join([r['path'].split('/repo/')[-1], str(r['lastKnownCheckouts']), str($st_wf['findings'])]) if (r := (j['unreadableWorktreeRoots'] or [{}])[0]) else 'absent'" <"$st_roots/catalog-denied.json")"
check "roots: a denied catalog keeps the linked checkout in both caches" '1 1' \
  "$(st_cached "$st_roots/catalog" "$st_extra")"

echo "-- a root alias can disappear before a main checkout with a symlinked .git is denied"
st_link_root="$st_roots/link-root"
st_link_alias="$st_roots/link-root-alias"
st_admin="$st_roots/git-admin"
st_linked="$st_roots/open/linked-admin"
mkdir -p "$st_link_root/repo"
ln -s "$st_link_root" "$st_link_alias"
git -C "$st_link_root/repo" -c init.defaultBranch=main init -q
git -C "$st_link_root/repo" -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false commit -q --allow-empty -m init
mv "$st_link_root/repo/.git" "$st_admin"
ln -s "$st_admin" "$st_link_root/repo/.git"
git -C "$st_link_root/repo" worktree add -qb fixture "$st_linked"
check "roots: the linked checkout refers to the physical Git directory" 1 "$(grep -Fc "$st_admin/worktrees/" "$st_linked/.git")"
st_status symlink-git granted json "$st_link_alias" >"$st_roots/symlink-git-read.json"
check "roots: the readable main checkout leads to the external linked checkout" 2 "$(json "$st_wf['findings']" <"$st_roots/symlink-git-read.json")"
st_seed_caches "$st_roots/symlink-git" "$st_linked"
st_link_inventory="$st_roots/symlink-git/workforest/repo-scan.json"
st_link_before=$(json "json.dumps(j['trees'], sort_keys=True)" <"$st_link_inventory")
check "roots: alias discovery saves the physical main checkout path" "$st_link_root/repo" \
  "$(json "next(t.get('realDiscoveredBy') for p, t in j['trees'].items() if p.endswith('/linked-admin'))" <"$st_link_inventory")"
mkdir -p "$st_roots/symlink-upgrade/workforest"
json "json.dumps(dict(j, trees={p: {k: v for k, v in t.items() if k != 'realDiscoveredBy'} for p, t in j['trees'].items()}))" \
  <"$st_link_inventory" >"$st_roots/symlink-upgrade/workforest/repo-scan.json"
st_seed_caches "$st_roots/symlink-upgrade" "$st_linked"
chmod 000 "$st_link_root"
st_status symlink-git granted json "$st_link_root" >"$st_roots/symlink-git-denied.json"
st_status symlink-upgrade granted json "$st_link_root" >/dev/null
st_status symlink-upgrade granted json "$st_link_root" >"$st_roots/symlink-upgrade-denied.json"
chmod 755 "$st_link_root"
check "roots: replacing the root alias with its denied target retains the checkout count" 'link-root 2 0' \
  "$(json "' '.join([r['path'].split('/')[-1], str(r['lastKnownCheckouts']), str($st_wf['findings'])]) if (r := (j['unreadableWorktreeRoots'] or [{}])[0]) else 'absent'" <"$st_roots/symlink-git-denied.json")"
check "roots: a denied main root keeps the linked checkout inventory across a symlinked .git" "$st_link_before" \
  "$(json "json.dumps(j['trees'], sort_keys=True)" <"$st_link_inventory")"
check "roots: a denied main root keeps both linked checkout cache keys across a symlinked .git" '1 1' \
  "$(st_cached "$st_roots/symlink-git" "$st_linked")"
check "roots: an older alias-only inventory retains the count and both cache keys across repeated denials" '2 1 1' \
  "$(json "(j['unreadableWorktreeRoots'] or [{}])[0].get('lastKnownCheckouts')" <"$st_roots/symlink-upgrade-denied.json") $(st_cached "$st_roots/symlink-upgrade" "$st_linked")"

echo "-- the code holds it"
check "stuck: accepts run on a queue of their own" 1 "$(grep -c 'MMQueue(@"core", @"socket.accept"' Sources/Core/Runtime/MMCoreSocket.m)"
check "stuck: no handler waits on the socket line with no limit" 0 "$(grep -c 'dispatch_sync(socketQueue' Sources/Core/Runtime/MMCoreSocket.m)"
check "stuck: the session read takes no lock a caller waits on" 0 "$(grep -c '_readLock' Sources/Core/Know/MMSessions.m)"
check "stuck: the app's verbs never build a snapshot cold while Core runs" 1 "$(grep -c 'if (s || !MMCoreRunning()) return s;' Sources/CLI/MMCLI.m)"
check "stuck: PRIVACY.md says what is left alone" 1 "$(grep -c '^## What MinMacs reads without asking' docs/PRIVACY.md)"
test_fixture_cleanup "$st_hh"
