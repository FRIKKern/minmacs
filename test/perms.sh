# ===== Permissions: the onboarding panel beside System Settings =====
# Sourced by test.sh after core. It builds test/perms/perms.m with all of Core, Sources/UI and the panel's controller
# under -DMM_TESTS, and runs it with a fake probe and a fake actor: nothing asks macOS a question, reads a real
# permission, opens System Settings or puts a window on screen. Then it renders the panel's states, in light and dark
# and both with Increase Contrast, with tools/render.sh into the test home, and reads the render's own checks.

pm_dir="$(cd "$MINMACS_HOME" && pwd -P)/perms.$$"
mkdir -p "$pm_dir/home"
pm_files="Sources/Core/Senses/MMPermissions.h Sources/Core/Senses/MMPermissions.m Sources/Core/Senses/MMPermProbe.m Sources/Core/Senses/MMPermDock.m \
  Sources/UI/Window/MMPermsModel.h Sources/UI/Window/MMPermsModel.m Sources/UI/Window/MMPermsUI.h Sources/UI/Window/MMPermsParts.h \
  Sources/UI/Window/MMPermsControls.m Sources/UI/Window/MMPermsView.m Sources/UI/Window/MMPermsGhost.m Sources/UI/Window/MMPermsFixture.m \
  Sources/Shell/MMPermsController.h Sources/Shell/MMPermsController.m Sources/Shell/MMPermsCLI.m tools/render-window-perms.m"

echo "-- the sources"
# shellcheck disable=SC2086
check "perms: each file stays under 500 lines" 0 "$(wc -l $pm_files | awk '$2 != "total" && $1 >= 500' | grep -c .)"
# The probes only read: no prompt, no write, nothing opened. Asking and opening live in the controller's actor alone.
check "perms: the probes never ask, open or write" 0 "$(grep -cE 'requestAuthorization|openURL|askUserIfNeeded *= *true|, true\)|O_WRONLY|O_RDWR|O_CREAT' Sources/Core/Senses/MMPermProbe.m)"
check "perms: the panel asks for notifications in its actor only, behind Grant" "1 1" \
  "$(grep -c 'requestAuthorization' Sources/Shell/MMPermsController.m) $(grep -c '\[self.actor askNotifications:' Sources/Shell/MMPermsController.m)"
check "perms: the probe opens the TCC database read only" 1 "$(grep -c 'open(p.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)' Sources/Core/Senses/MMPermProbe.m)"
check "perms: the real actor opens and asks nothing under a test home" "1 1 1" \
  "$(grep -c 'if (!u || TestHome()) return;' Sources/Shell/MMPermsController.m) $(grep -c 'if (TestHome() || !NSBundle.mainBundle.bundleIdentifier.length' Sources/Shell/MMPermsController.m) $(grep -c 'if (TestHome()) { done(); return; }' Sources/Shell/MMPermsController.m)"
check "perms: the panel's one timer is the controller's, on its labeled queue" "1 0" \
  "$(grep -c 'MMQueue(@"core", @"permissions", QOS_CLASS_UTILITY)' Sources/Shell/MMPermsController.m) $(grep -cE 'NSTimer|MMTimer\(' Sources/UI/Window/MMPermsView.m Sources/UI/Window/MMPermsControls.m Sources/UI/Window/MMPermsGhost.m | awk -F: '{s+=$2} END {print s+0}')"

echo "-- the checks"
pm_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
# shellcheck disable=SC2086
$pm_cc $(find Sources/Core Sources/UI -name '*.m' | LC_ALL=C sort) Sources/Experts/LocoHost/MMLHHost.m Sources/Experts/WorkForest/MMWFTree.m \
  Sources/Experts/NooNoo/MMNNMenu.m Sources/Experts/Insomnia/MMINMenu.m Sources/Experts/Insomnia/MMINServing.m Sources/Shell/MMPermsController.m test/perms/perms.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -framework QuartzCore -lsqlite3 -o "$pm_dir/permstest-$$" >"$pm_dir/build.log" 2>&1
pm_r=$?
check "perms: the test binary builds with no warnings" 0 "$pm_r"
[ "$pm_r" = 0 ] || tail -20 "$pm_dir/build.log"

pm_tab=$(printf '\t')
pm_run() { # mode
  perl -e 'alarm shift; exec @ARGV' 60 env MINMACS_HOME="$pm_dir/home" "$pm_dir/permstest-$$" "$1" </dev/null >"$pm_dir/$1.out" 2>"$pm_dir/$1.err"
  pm_x=$?
  check "perms: $1 ran to the end" "0 END" "$pm_x $(tail -1 "$pm_dir/$1.out")"
  [ "$pm_x" = 0 ] || tail -10 "$pm_dir/$1.err"
  while IFS="$pm_tab" read -r pm_tag pm_name pm_want pm_got; do
    [ "$pm_tag" = CHECK ] && check "perms: $pm_name" "$pm_want" "$pm_got"
  done <"$pm_dir/$1.out"
}
if [ "$pm_r" = 0 ]; then
  echo "-- each state, and Notifications' spots"
  pm_run state
  echo "-- the words of each state"
  pm_run words
  echo "-- docking beside System Settings: right, left, over, centered, several screens"
  pm_run dock
  echo "-- the icon's drag carries the app bundle"
  pm_run drag
  echo "-- the controller: reads only while open, opens the exact pane, flips, closes itself"
  pm_run controller
  echo "-- Reduce Motion"
  pm_run motion
fi

echo "-- the render of every state, light and dark"
pm_out="$pm_dir/render"
BUILD_DIR="$pm_dir/rb" "$ROOT/tools/render.sh" "$pm_out" >"$pm_dir/render.log" 2>&1
pm_rr=$?
pm_failed=$(grep '^FAIL' "$pm_out/checks.txt" 2>/dev/null | grep -c 'perms')
check "perms: the render's checks of the panel pass" "0" "$pm_failed"
[ "$pm_failed" = 0 ] || grep '^FAIL' "$pm_out/checks.txt" | grep perms | head -5
[ "$pm_rr" = 0 ] || echo "  note  the render exits $pm_rr; ./test.sh ui reads its other checks"
pm_missing=""
for pm_state in start fulldisk-off notifications lockscreen spots optional done unknown start-still; do
  for pm_mode in light dark contrast-light contrast-dark; do [ -s "$pm_out/perms/perms-$pm_state-$pm_mode.png" ] || pm_missing="$pm_missing $pm_state-$pm_mode"; done
done
check "perms: every state is drawn in light, dark and Increase Contrast" "" "$pm_missing"
