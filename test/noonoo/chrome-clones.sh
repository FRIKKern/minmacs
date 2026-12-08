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
check "noonoo: counts include clone directories only, without following links or looking inside bundles" "1 1 False" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"

mv "$nn_ch_a" "$nn_ch/moved/"
mkdir "$nn_ch_b" "$nn_ch_c"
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
check "noonoo: a clone replaced under a different path still makes the inventory stale" "2 2 True" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"
check "noonoo: the scheduled check also reconciles a same-count replacement" "2 2 False" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"

if [ "$(id -u)" != 0 ]; then
  chmod 000 "$nn_ch_dir"
  nn_ch_env "$nn/tool" scan-due --json >"$nn_ch/due.json"
  check "noonoo: an unreadable Chrome directory makes the count unknown" "None" \
    "$(json "j['chromeClones']" <"$nn_ch/due.json")"
  check "noonoo: an unreadable Chrome directory leaves the prior scan on disk" 2 \
    "$(json "len(j['items'])" <"$nn_ch_cache")"
  chmod 755 "$nn_ch_dir"
fi

mv "$nn_ch_c" "$nn_ch_d" "$nn_ch/moved/"
check "noonoo: a known zero on disk differs from two cached clones" "0 2 True" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
nn_ch_bin clutter scan >"$nn_ch/scan.txt"
check "noonoo: Scan Now clears stale entries when all clones are gone" "0 0 False" \
  "$(nn_ch_bin clutter list --json | nn_ch_counts)"
