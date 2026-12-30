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
  fixture_run 90 env CFFIXED_USER_HOME="$rd_user" MINMACS_HOME="$rd_own" MINMACS_COLD=1 MINMACS_ROOTS="${rd_run_roots:-$rd_user/code}" TMPDIR="$rd/tmp/" "$rd/released-disk" "$1" "$rd_vol" >"$rd/$1.out" 2>"$rd/$1.err"
  rd_r=$?
  [ "$rd_r" = 0 ] || tail -20 "$rd/$1.err"
}
rd_run_roots=
rd_line() { sed -n "s/^$1 //p" "$rd/$2.out"; }
if [ "$rd_r" = 0 ] && assert_browser_allowed; then
  chmod 000 "$rd_vol/private/var/dirs_cleaner"
  rd_want="Ca. 140 GiB på denne disken kan ikke MinMacs se | MinMacs målte disken uten full disktilgang."
  rd_run measure
  check "released: the app measures the disk and quits, with no scan, graph, review or log row" 0 "$rd_r"
  check "released: left alone, it looks after 5 minutes, and a test home has no disk" "every=300 volume=none" "$(rd_line own measure)"
  check "released: before the first measuring Observatory says so" "Disken er ikke målt ennå | MinMacs måler den i bakgrunnen av seg selv." "$(rd_line first measure)"
  check "released: then Observatory says what MinMacs cannot see, and why" "$rd_want" "$(rd_line then measure)"
  check "released: 300 GiB later, with no new walk yet, Observatory says that first" yes \
    "$(rd_line grown measure | grep -Eq '^Ca\. 300 GiB er kommet til siden forrige måling \| Disken ble målt .*\. MinMacs måler snart igjen\. Ca\. 140 GiB til kunne den ikke se\.$' && echo yes || rd_line grown measure)"
  check "released: one walk, no Core and no child process" "walks=1 core=0 children=0" "$(tail -1 "$rd/measure.out")"
  rd_sum=$(shasum "$rd_own/core/disk-account.json" | cut -c1-40)
  rd_run quit
  check "released: a quit in the middle of a walk leaves the last account as it was" "0 $rd_sum" "$rd_r $(shasum "$rd_own/core/disk-account.json" | cut -c1-40)"
  rd_run again
  check "released: the next start shows it at once, with no walk" "0 $rd_want | walks=0 core=0 children=0" "$rd_r $(rd_line then again) | $(tail -1 "$rd/again.out")"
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
    "$(rd_line then list) | $(tail -1 "$rd/list.out") | $(rd_line then ahead) | $(tail -1 "$rd/ahead.out")"
  rd_run focus
  check "released: Full Disk Access is read again when the app comes to the front, given or taken away" "0 focus given=hidden taken=shown" "$rd_r $(grep '^focus ' "$rd/focus.out")"

  # The index. A checkout with build output in it, in a stand-in for the disk inside the app's own test home.
  rd_index="$rd_own/core/clutter.json" rd_app="$rd_user/code/app"
  mkdir -p "$rd_own/clutter-root" "$rd_app/node_modules/pkg"
  printf '{}\n' >"$rd_app/package.json"; printf 'x\n' >"$rd_app/node_modules/pkg/index.js"
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -c init.defaultBranch=main init -q "$rd_app"
  rd_irun() { MINMACS_CLUTTER_ROOT="$rd_own/clutter-root" MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter" rd_run "$1"; }
  rd_time() { rd_line "$1" "$2" | sed -E 's/[0-9]+\. [a-z]+( [0-9]{4})? kl\. [0-9][0-9]:[0-9][0-9]/TIME/'; }
  # rd_has: how many rows the index holds for the checkout's build output, and its age in days.
  rd_has() {
    python3 -I -c 'import json,sys,time; j=json.load(open(sys.argv[1])); print(sum(i["path"].endswith("/code/app/node_modules") for i in j["items"]), round((time.time() - max(j["scanned"].values())) / 86400))' "$rd_index" 2>/dev/null || echo none
  }
  rd_age() { python3 -I -c 'import json,sys; p=sys.argv[1]; j=json.load(open(p)); j["scanned"] = {k: t - 8 * 86400 for k, t in j["scanned"].items()}; json.dump(j, open(p, "w"))' "$rd_index"; }
  rm -f "$rd_index"
  RD_WORKER_FAILS=1 rd_irun broken
  unset RD_WORKER_FAILS                                  # /bin/sh keeps a variable set before a function call
  check "released: when the walk for checkouts fails, no index is made, and it is not called updated" \
    "0 | Indeksen er ikke laget ennå. Siste forsøk ble ikke ferdig. | none" "$rd_r | $(rd_time after broken) | $(rd_has)"
  rd_irun index
  check "released: with no index yet Observatory says so, and a press makes one" \
    "0 | Indeksen er ikke laget ennå. | enabled=0 Oppdaterer indeksen … Disken måles på nytt. | Indeksen ble sist oppdatert TIME. | 1 0" \
    "$rd_r | $(rd_line before index) | $(rd_line pressed index) | $(rd_time after index) | $(rd_has)"
  check "released: Kopier kommando copies the command for the locked folder, says what it does and starts nothing" \
    "same=1 started=0 Kopiert. Lim inn i Terminal og trykk Retur. Kommandoen leser bare, og prøver å måle 1 låst mappe. | sudo /usr/bin/du -xshc -- '$rd_vol/private/var/dirs_cleaner' | /usr/bin/sort -h" \
    "$(rd_line copied index) | $(rd_line command index)"
  mkdir -p "$rd_user/shut"; chmod 000 "$rd_user/shut"
  rd_run_roots=$rd_user/code:$rd_user/shut
  rd_irun shut
  rd_run_roots=
  chmod 700 "$rd_user/shut"
  check "released: with a project folder that cannot be read, the date never stands alone" \
    "0 | Indeksen ble sist oppdatert TIME. 1 prosjektmappe kunne ikke leses og er ikke med. | 1 0" "$rd_r | $(rd_time after shut) | $(rd_has)"
  rd_age
  check "released: the index is made 8 days old" "1 8" "$(rd_has)"
  rd_irun aged
  rd_part="1 prosjektmappe kunne ikke leses og er ikke med."
  check "released: an old index says it is old, and what was not read, waits without Full Disk Access, and is then updated on its own" \
    "0 | Indeksen er gammel, sist oppdatert TIME. $rd_part | Indeksen er gammel, sist oppdatert TIME. $rd_part | Indeksen ble sist oppdatert TIME. | 1 0" \
    "$rd_r | $(rd_time before aged) | $(rd_time refused aged) | $(rd_time after aged) | $(rd_has)"
  rd_age; mkdir -p "$rd_user/empty"
  rd_run_roots=$rd_user/empty
  rd_irun lost
  unset MINMACS_CLUTTER_ROOT MINMACS_CLUTTER_ROWS        # set by rd_irun, and kept by /bin/sh as above
  rd_run_roots=
  check "released: a press that cannot find the checkouts leaves the index as it was, and says so" \
    "0 | Indeksen er gammel, sist oppdatert TIME. Siste forsøk ble ikke ferdig. | 1 8" "$rd_r | $(rd_time after lost) | $(rd_has)"
  chmod 700 "$rd_vol/private/var/dirs_cleaner"
  check "released: the measured files are as they were" "keep yes" "$(cat "$rd_user/code/file") $([ -d "$rd_vol/private/var/dirs_cleaner" ] && echo yes || echo no)"
fi
