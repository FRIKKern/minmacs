# Production paths, with a migrated mode, a pending Wrap Up and an old Trash item.
m0_home="$MINMACS_HOME_P/m0-$$"
mkdir -p "$m0_home/Preferences" "$m0_home/Trash" "$m0_home/staged/fixture"
for m0_item in fixture Trash/old staged/fixture/item; do printf 'keep' >"$m0_home/$m0_item"; done
python3 -I - "$m0_home" <<'PY'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1]) / 'Preferences/no.guerrilla.minmacs.plist'
p.write_bytes(plistlib.dumps({'locohost.mode': 'proactive', 'workforest.mode': 'eager', 'review.model': 'opus'}))
PY
# shellcheck disable=SC2046
clang -fobjc-arc -Wall -Werror -mmacosx-version-min=14.0 -ISources \
  $(find Sources -name '*.m' ! -path Sources/main.m | LC_ALL=C sort) test/m0/blocked.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore \
  -lsqlite3 -o "$m0_home/blocked" >"$m0_home/build.log" 2>&1
m0_rc=$?
check "M0: the fixture builds with production guards and no warnings" 0 "$m0_rc"
if [ "$m0_rc" = 0 ]; then
  fixture_run 30 env MINMACS_HOME="$m0_home" MINMACS_CLAUDE="$ROOT/test/review/fakeclaude.py" MINMACS_CODEX="$ROOT/test/review/fakecodex.py" \
    RV_TEST_SENT="$m0_home/sent" MINMACS_UNATTENDED=1 "$m0_home/blocked"
  check "M0: startup, pace, automation, CLI, URLs, migrated preferences, Ask and Investigate stay read-only" 0 "$?"
  check "M0: no model ran" no "$([ -e "$m0_home/sent.calls" ] && echo yes || echo no)"
  for m0_item in fixture Trash/old staged/fixture/item; do
    check "M0: $m0_item is still at its original path" keep "$(cat "$m0_home/$m0_item")"
  done
else
  tail -20 "$m0_home/build.log"
fi
