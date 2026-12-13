# Chrome clone inventory can change between scans, issue #279. Everything here belongs to this fixture.
echo "-- Chrome code-sign clone inventory"
nn_ch="$nn/chrome"
nn_ch_root="$nn_ch/root"
nn_ch_folders="$nn_ch_root/private/var/folders"
nn_ch_dir="$nn_ch_folders/ab/cdef/X/com.google.Chrome.code_sign_clone"
nn_ch_a="$nn_ch_dir/code_sign_clone.Ab12Cd"
nn_ch_b="$nn_ch_dir/code_sign_clone.Ef34Gh"
nn_ch_c="$nn_ch_dir/code_sign_clone.Ij56Kl"
nn_ch_d="$nn_ch_dir/code_sign_clone.Mn78Op"
nn_ch_cache="$nn_ch/core/clutter.json"
mkdir -p "$nn_ch_a/Contents/code_sign_clone.Nested" "$nn_ch_dir/code_sign_clone.short" \
         "$nn_ch/rows" "$nn_ch/claude" "$nn_ch/codex" "$nn_ch/repos" "$nn_ch/moved"
cp registry/clutter/chrome-code-sign-clone.json "$nn_ch/rows/"
touch "$nn_ch_dir/code_sign_clone.isfile"
ln -s "$nn_ch_a" "$nn_ch_dir/code_sign_clone.Link00"
mkdir "$nn_ch_folders/cd"
ln -s "$nn_ch_folders/ab/cdef" "$nn_ch_folders/cd/linked"

nn_ch_env() {
  MINMACS_HOME="$nn_ch" MINMACS_COLD=1 MINMACS_ROOTS="$nn_ch/repos" MINMACS_CLUTTER_ROOT="$nn_ch_root" \
  MINMACS_CLUTTER_ROWS="$nn_ch/rows" CLAUDE_CONFIG_DIR="$nn_ch/claude" CODEX_HOME="$nn_ch/codex" \
  NN_PROJECTS="" "$@"
}
nn_ch_bin() { nn_ch_env "$BIN" "$@"; }
nn_ch_counts() { json "' '.join(str(j['chromeClones'][k]) for k in ('diskCount', 'cachedCount', 'stale'))"; }

check "noonoo: the directory check finds a clone before the first full scan" "1 0 True" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
check "noonoo: Chrome fixtures seed the cache using the normal scan" 0 \
  "$(nn_ch_bin clutter scan --json >"$nn_ch/scan.json"; echo $?)"
check "noonoo: a fresh Chrome clone is kept by its modification time" "live True" \
  "$(json "j['items'][0]['state'], j['items'][0]['why'].startswith('it was written ')" <"$nn_ch_cache")"
check "noonoo: counts include clone directories only, without following links or looking inside bundles" "1 1 False" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"

mv "$nn_ch_a" "$nn_ch/moved/"
mkdir "$nn_ch_b" "$nn_ch_c"
touch -t 202601010000 "$nn_ch_b" "$nn_ch_c"
nn_ch_before=$(md5 -q "$nn_ch_cache")
check "noonoo: clutter list reports new clones alongside the stale count" "2 1 True" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
check "noonoo: a directory-only count leaves the saved scan alone" "$nn_ch_before" "$(md5 -q "$nn_ch_cache")"
check "noonoo: clutter text names the on-disk and cached counts" 1 \
  "$(nn_ch_bin clutter | grep -Fc '2 Chrome clones on disk. Cached count was 1.')"
nn_ch_bin window --json >"$nn_ch/window.json"
check "noonoo: the window reports the same counts" "2 1 True" "$(nn_ch_counts <"$nn_ch/window.json")"
check "noonoo: the Caches group carries the discrepancy note" "2 Chrome clones on disk. Cached count was 1." \
  "$(json "next(g['note'] for g in j['disk'] if g['key']=='caches')" <"$nn_ch/window.json")"

nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"
check "noonoo: a scheduled check detects drift inside the Chrome row's one-hour interval" "2 1 True" \
  "$(nn_ch_counts <"$nn_ch/due.json")"
check "noonoo: the check refreshes the cached paths" "2 2 False" "$(nn_ch_bin clutter list --json | nn_ch_counts)"
check "noonoo: the fresh list contains the two new paths" "code_sign_clone.Ef34Gh code_sign_clone.Ij56Kl" \
  "$(nn_ch_bin clutter list --json | json "' '.join(sorted(i['path'].rsplit('/', 1)[-1] for i in j['items']))")"

mv "$nn_ch_b" "$nn_ch/moved/"
mkdir "$nn_ch_d"
touch -t 202601010000 "$nn_ch_d"
check "noonoo: a clone replaced under a different path still makes the inventory stale" "2 2 True" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"
check "noonoo: the scheduled check also reconciles a same-count replacement" "2 2 False" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"

nn_ch_stamp() { json "j['scanned']['chrome-code-sign-clone']" <"$nn_ch_cache"; }
nn_ch_states() { json "' '.join(sorted(i['path'].rsplit('/', 1)[-1] + ':' + i['state'] for i in j['items']))" <"$nn_ch_cache"; }
check "noonoo: a verified Chrome row starts removable" "code_sign_clone.Ij56Kl:free code_sign_clone.Mn78Op:free" "$(nn_ch_states)"
nn_ch_time=$(nn_ch_stamp)
nn_ch_kept="code_sign_clone.Ij56Kl:kept code_sign_clone.Mn78Op:kept"
nn_ch_env env NN_CHROME_READ_ERROR="$nn_ch_dir" "$nn/tool" scan-due --json >"$nn_ch/due.json"
check "noonoo: EIO after the first clone makes the whole count unknown" None "$(json "j['chromeClones']" <"$nn_ch/due.json")"
check "noonoo: interrupted enumeration protects both cached clones at their old scan time" \
  "$nn_ch_time $nn_ch_kept" "$(nn_ch_stamp) $(nn_ch_states)"
nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"
check "noonoo: the next complete walk verifies the retained row" "2 2 False" "$(nn_ch_counts <"$nn_ch/due.json")"

nn_ch_time=$(nn_ch_stamp)
mkdir "$nn_ch_a"
nn_ch_env env NN_CHROME_STAT_ERROR="$nn_ch_c" "$nn/tool" scan-due --json >"$nn_ch/due.json"
check "noonoo: EACCES during refresh after a good probe makes the count unknown" None "$(json "j['chromeClones']" <"$nn_ch/due.json")"
check "noonoo: late EACCES keeps the prior paths and scan time and refuses removal" \
  "$nn_ch_time $nn_ch_kept" "$(nn_ch_stamp) $(nn_ch_states)"
rmdir "$nn_ch_a"
check "noonoo: an unverified cached Chrome row has no complete CLI count" "None" \
  "$(nn_ch_bin clutter list --json | json "j.get('chromeClones')")"
nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"

if [ "$(id -u)" != 0 ]; then
  chmod 000 "$nn_ch_dir"
  nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"
  check "noonoo: an unreadable Chrome directory makes the count unknown" "None" \
    "$(json "j['chromeClones']" <"$nn_ch/due.json")"
  check "noonoo: an unreadable Chrome directory leaves the prior scan on disk" 2 \
    "$(json "len(j['items'])" <"$nn_ch_cache")"
  chmod 755 "$nn_ch_dir"
fi

# The permission fixture restored access. Reconcile before exercising cleanup against the saved identities.
nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"

nn_ch_env env NN_CHROME_READ_ERROR="$nn_ch_dir" "$nn/tool" chrome-retries \
  0 299 300 899 900 2099 2100 4499 4500 8099 8100 11699 recover 11700 fail 11701 12000 recover 12001 >"$nn_ch/retry.json"
check "noonoo: failed Chrome walks back off exponentially, capped at an hour" \
  "1 1 2 2 3 3 4 4 5 5 6 6 6 7 7 7" \
  "$(json "' '.join(str(s['failures']) for s in j['steps'])" <"$nn_ch/retry.json")"
check "noonoo: incomplete Chrome walks run no empty project pass" "True" \
  "$(json "all(s['projectReads'] == 0 for s in j['steps'][:12])" <"$nn_ch/retry.json")"
nn_ch_unreadable="MinMacs can't read one of Chrome's temporary folders"
check "noonoo: the third failure gives the kept row a path-free reason" "$nn_ch_unreadable" \
  "$(json "' '.join(sorted({i['why'] for i in j['steps'][4]['items'] if i['state'] == 'kept'}))" <"$nn_ch/retry.json")"
check "noonoo: a failed walk gives one path-free notice through repeated retries" "$nn_ch_unreadable." \
  "$(json "' '.join(n['text'] for n in j['notices'] if n['title'] == 'Chrome Clones Kept')" <"$nn_ch/retry.json")"
check "noonoo: a complete Chrome walk clears the failure and resets the retry interval" "True" \
  "$(json "all(j['steps'][n]['inventory']['diskCount'] == 2 and all(i['state'] == 'free' for i in j['steps'][n]['items']) for n in (12, 15))" <"$nn_ch/retry.json")"

touch "$nn_ch_c/written-after-scan"
touch -t 202601010000 "$nn_ch_c"
nn_ch_env "$nn/tool" verb clean "$nn_ch_c" --json --yes >"$nn_ch/clean.json"
check "noonoo: cleanup rechecks a fresh write inside a previously quiet clone" "1 False True" \
  "$? $(json "j[0]['ok'], not j[0]['rid'] and 'it was written ' in j[0]['problem']" <"$nn_ch/clean.json")"
touch -t 202601010000 "$nn_ch_c/written-after-scan"
mv "$nn_ch_c" "$nn_ch/moved/"
printf 'replacement file' >"$nn_ch_c"
nn_ch_env "$nn/tool" verb clean "$nn_ch_c" --json --yes >"$nn_ch/clean.json"
check "noonoo: clean refuses a same-name file before recording a move" "1 False True" \
  "$? $(json "j[0]['ok'], not j[0]['rid'] and 'same Chrome clone folder' in j[0]['problem']" <"$nn_ch/clean.json")"
check "noonoo: the replacement file stays at its path" "replacement file" "$(cat "$nn_ch_c")"
mv "$nn_ch_c" "$nn_ch/replacement-file"
mv "$nn_ch/moved/${nn_ch_c##*/}" "$nn_ch_c"

nn_ch_race() {
  nn_ch_env python3 - "$nn/tool" "$nn_ch_d" "$nn_ch/moved/${nn_ch_d##*/}" "$1" >"$nn_ch/race.txt" <<'PYTEST'
import json
import os
from pathlib import Path
import select
import subprocess
import sys

tool, path, moved, hold_at = sys.argv[1:]
clone, original = Path(path), Path(moved)
env = dict(os.environ, MINMACS_TEST_HOLD_TRASH=hold_at)
with subprocess.Popen([tool, "verb", "clean", path, "--json", "--yes"], env=env,
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as child:
    try:
        ready, _, _ = select.select([child.stdout], [], [], 15)
        if not ready or child.stdout.readline().strip() != "held":
            raise RuntimeError("clean did not reach the checked Trash move")
        clone.rename(original)
        clone.mkdir()
        (clone / "new-data").write_text("replacement directory")
        output, _ = child.communicate(timeout=15)
        problem = json.loads(output)[0]
        print(child.returncode, bool(problem["rid"]), problem["ok"],
              "it changed since MinMacs looked" in problem["problem"],
              (clone / "new-data").read_text(), list((Path(os.environ["MINMACS_HOME"]) / "Trash").iterdir()))
    finally:
        if child.poll() is None:
            child.kill()
PYTEST
  mv "$nn_ch_d" "$nn_ch/replacement-directory-$1"
  mv "$nn_ch/moved/${nn_ch_d##*/}" "$nn_ch_d"
}
nn_ch_race after-match
check "noonoo: the checked Trash move refuses a replacement directory after approval" \
  "1 True False True replacement directory []" "$(cat "$nn_ch/race.txt")"
nn_ch_race after-final-check
check "noonoo: the Trash move puts back a replacement that slipped through the final check" \
  "1 True False True replacement directory []" "$(cat "$nn_ch/race.txt")"

nn_ch_env "$nn/tool" verb clean "$nn_ch_d" --json --yes >"$nn_ch/clean.json"
check "noonoo: the same directory can still go to the Trash with Undo" "0 True True" \
  "$? $(json "j[0]['ok'], j[0]['canRestore']" <"$nn_ch/clean.json")"
nn_ch_rid=$(json "j[0]['rid']" <"$nn_ch/clean.json")
check "noonoo: Undo puts the checked directory back" "0 yes" \
  "$(nn_ch_env "$nn/tool" verb clean --undo "$nn_ch_rid" --json >/dev/null; echo $?) $([ -d "$nn_ch_d" ] && echo yes || echo no)"

mv "$nn_ch_c" "$nn_ch_d" "$nn_ch/moved/"
check "noonoo: a known zero on disk differs from two cached clones" "0 2 True" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
nn_ch_bin clutter scan >"$nn_ch/scan.txt"
check "noonoo: Scan Now clears stale entries when all clones are gone" "0 0 False" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
