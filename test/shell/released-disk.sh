# The account of the disk in the released variant, sourced by test/shell.sh after released.sh. A made-up volume holds the
# user folder, so the app's walk never leaves the test home, and its reading is made up in released-disk.m.
rd="$MINMACS_HOME_P/released-disk"
rd_vol="$rd/volume"
rd_user="$rd_vol/Users/me"
rd_own="$rd_user/Library/Application Support/MinMacs"
mkdir -p "$rd_own" "$rd_user/code" "$rd_vol/private/var/dirs_cleaner" "$rd/tmp"
printf 'keep\n' >"$rd_user/code/file"
clang -fobjc-arc -O0 -Wall -Werror -mmacosx-version-min=14.0 -DMM_APP_PULSE_OBJECT=1 -ISources -DMM_VERSION='"2.0.0"' \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore \
  -framework Security -lsqlite3 $(find Sources -name '*.m' ! -path Sources/main.m ! -path 'Sources/Actor/*' | LC_ALL=C sort) \
  test/shell/released-disk.m "$rel/pulse.o" "$rel/fields.o" -o "$rd/released-disk" >"$rd/build.log" 2>&1
rd_r=$?
check "released: the disk check builds in the variant people run, with no warnings" 0 "$rd_r"
[ "$rd_r" = 0 ] || tail -20 "$rd/build.log"
rd_run() {
  fixture_run 90 env CFFIXED_USER_HOME="$rd_user" MINMACS_HOME="$rd_own" MINMACS_COLD=1 MINMACS_ROOTS="$rd_user/code" TMPDIR="$rd/tmp/" "$rd/released-disk" "$1" "$rd_vol" >"$rd/$1.out" 2>"$rd/$1.err"
  rd_r=$?
  [ "$rd_r" = 0 ] || tail -20 "$rd/$1.err"
}
rd_line() { sed -n "s/^$1 //p" "$rd/$2.out"; }
# The explanation names Full Disk Access first where the runner has none.
rd_shown() { rd_line then "$1" | sed 's/ | Gi MinMacs full disktilgang i Systeminnstillinger\. / | /'; }
if [ "$rd_r" = 0 ] && assert_browser_allowed; then
  chmod 000 "$rd_vol/private/var/dirs_cleaner"
  rd_want="Ca. 140 GiB på denne disken kan ikke MinMacs se | Mappen /private/var/dirs_cleaner er låst. Spør den som drifter Mac-en."
  rd_run measure
  check "released: the app measures the disk and quits, with no scan, graph, review or log row" 0 "$rd_r"
  check "released: left alone, it looks after 5 minutes, and a test home has no disk" "every=300 volume=none" "$(rd_line own measure)"
  check "released: before the first measuring Observatory says so" "Disken er ikke målt ennå | MinMacs måler den i bakgrunnen av seg selv." "$(rd_line first measure)"
  check "released: then Observatory says what MinMacs cannot see, and why" "$rd_want" "$(rd_shown measure)"
  check "released: 300 GiB later, with no new walk yet, Observatory says that first" yes \
    "$(rd_line grown measure | grep -Eq '^Ca\. 300 GiB er kommet til siden forrige måling \| Disken ble målt .*\. MinMacs måler snart igjen\. Ca\. 140 GiB til kunne den ikke se\.$' && echo yes || rd_line grown measure)"
  check "released: one walk, no Core and no child process" "walks=1 core=0 children=0" "$(tail -1 "$rd/measure.out")"
  rd_sum=$(shasum "$rd_own/core/disk-account.json" | cut -c1-40)
  rd_run quit
  check "released: a quit in the middle of a walk leaves the last account as it was" "0 $rd_sum" "$rd_r $(shasum "$rd_own/core/disk-account.json" | cut -c1-40)"
  rd_run ways
  check "released: no other link quits or opens anything" "0 links=19 quit=0 window=0" "$rd_r $(rd_line others ways)"
  check "released: minmacs://quit quits" "quit=1" "$(rd_line link ways)"
  check "released: a right-click offers Stay Quiet and, last, Quit MinMacs" "Stay Quiet|-|Quit MinMacs key=cmd-q enabled=1 quit=1" "$(rd_line menu ways)"
  check "released: Command-Q quits while the window is in front, and no other key does" "behind=0 others=0 took=1 quit=1" "$(rd_line keys ways)"
  rd_run leave
  check "released: with the window open, both measurings run and a walk is under way" "window=1 disk=1 pace=1 walking=1" "$(rd_line before leave)"
  check "released: a quit then stops both and ends the app at once, and never waits for the walk" "0 window=0 disk=0 pace=0 soon=1" "$rd_r $(rd_line after leave)"
  check "released: and the saved account and the log are whole" "$rd_sum ok" \
    "$(shasum "$rd_own/core/disk-account.json" | cut -c1-40) $(sqlite3 "$rd_own/minmacs.sqlite" 'PRAGMA integrity_check' 2>&1)"
  rd_run again
  check "released: the next start shows it at once, with no walk" "0 $rd_want | walks=0 core=0 children=0" "$rd_r $(rd_shown again) | $(tail -1 "$rd/again.out")"
  rd_run cli
  check "released: minmacs status and clutter disk read what the app measured" "0 1 1" \
    "$rd_r $(grep -c '^Disk  *About 140 GB MinMacs cannot see' "$rd/cli.out") $(grep -c '^MinMacs cannot see about 140 GB on this disk\.$' "$rd/cli.out")"
  # A saved file that is JSON but no walk, and one dated ahead of the clock. Any mode but the named ones starts the app and
  # waits for its line.
  rd_was=$(cat "$rd_own/core/disk-account.json")
  printf '[]' >"$rd_own/core/disk-account.json"
  rd_run list
  printf '%s' "$rd_was" | python3 -I -c 'import json,sys; w=json.load(sys.stdin); w["at"] += 1e6; print(json.dumps(w))' >"$rd_own/core/disk-account.json"
  rd_run ahead
  check "released: a broken saved file, or one from a clock that ran ahead, is measured anew" "$rd_want | walks=1 core=0 children=0 | $rd_want | walks=1 core=0 children=0" \
    "$(rd_shown list) | $(tail -1 "$rd/list.out") | $(rd_shown ahead) | $(tail -1 "$rd/ahead.out")"
  chmod 700 "$rd_vol/private/var/dirs_cleaner"
  check "released: the measured files are as they were" "keep yes" "$(cat "$rd_user/code/file") $([ -d "$rd_vol/private/var/dirs_cleaner" ] && echo yes || echo no)"
fi
