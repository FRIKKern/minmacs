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
check "perms: the probe opens the TCC database read only" 1 "$(grep -c 'openPath(p.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)' Sources/Core/Senses/MMPermProbe.m)"
check "perms: the real actor opens and asks nothing under a test home" "1 1 1" \
  "$(grep -c 'if (!u || TestHome()) return;' Sources/Shell/MMPermsController.m) $(grep -c 'if (TestHome() || !NSBundle.mainBundle.bundleIdentifier.length' Sources/Shell/MMPermsController.m) $(grep -c 'if (TestHome()) { done(); return; }' Sources/Shell/MMPermsController.m)"
check "perms: the panel's one timer is the controller's, on its labeled queue" "1 0" \
  "$(grep -c 'MMQueue(@"core", @"permissions", QOS_CLASS_UTILITY)' Sources/Shell/MMPermsController.m) $(grep -cE 'NSTimer|MMTimer\(' Sources/UI/Window/MMPermsView.m Sources/UI/Window/MMPermsControls.m Sources/UI/Window/MMPermsGhost.m | awk -F: '{s+=$2} END {print s+0}')"

echo "-- usage descriptions and entitlements"
# Each row: what in the code asks macOS for a permission | the Info.plist key that permission needs | the entitlement the
# hardened runtime needs for it, or - for none. Notifications and Full Disk Access need neither: no row.
pm_tcc_rows='AEDeterminePermissionToAutomateTarget|AESendMessage|SBApplication|NSAppleScript|tell application@NSAppleEventsUsageDescription@com.apple.security.automation.apple-events
AVMediaTypeVideo@NSCameraUsageDescription@com.apple.security.device.camera
AVMediaTypeAudio|requestRecordPermission@NSMicrophoneUsageDescription@com.apple.security.device.audio-input
CLLocationManager@NSLocationUsageDescription@com.apple.security.personal-information.location
CNContactStore@NSContactsUsageDescription@com.apple.security.personal-information.addressbook
EKEventStore@NSCalendarsUsageDescription@com.apple.security.personal-information.calendars
PHPhotoLibrary@NSPhotoLibraryUsageDescription@com.apple.security.personal-information.photos-library
CBCentralManager|CBPeripheralManager@NSBluetoothAlwaysUsageDescription@-
SFSpeechRecognizer@NSSpeechRecognitionUsageDescription@-'
# pm_tcc <sources> <Info.plist> <entitlements>: one line per gap, nothing when every permission the code asks for has
# its usage description and its entitlement, and the entitlements file holds nothing else.
pm_tcc() {
  pm_t_want=" "
  while IFS='@' read -r pm_t_api pm_t_key pm_t_ent; do
    [ -n "$pm_t_api" ] || continue
    grep -rqE --include='*.m' --include='*.h' --include='*.c' "$pm_t_api" "$1" || continue
    [ -n "$(/usr/libexec/PlistBuddy -c "Print :$pm_t_key" "$2" 2>/dev/null)" ] || echo "no $pm_t_key in $2"
    [ "$pm_t_ent" = - ] && continue
    pm_t_want="$pm_t_want$pm_t_ent "
    [ "$(/usr/libexec/PlistBuddy -c "Print :$pm_t_ent" "$3" 2>/dev/null)" = true ] || echo "no $pm_t_ent in $3"
  done <<PM_EOF
$pm_tcc_rows
PM_EOF
  plutil -lint -s "$3" >/dev/null 2>&1 || { echo "$3 is not a plist"; return; }
  for pm_t_k in $(plutil -convert xml1 -o - "$3" | sed -n 's/^[[:space:]]*<key>\(.*\)<\/key>.*/\1/p'); do
    case "$pm_t_want" in *" $pm_t_k "*) ;; *) echo "extra $pm_t_k in $3" ;; esac
  done
}
check "perms: each permission asked for has its description and entitlement, no more" "" \
  "$(pm_tcc Sources Info.plist packaging/MinMacs.entitlements | paste -sd, -)"
check "perms: the built app has the Apple events description" yes \
  "$([ -n "$(/usr/libexec/PlistBuddy -c 'Print :NSAppleEventsUsageDescription' "$APP/Contents/Info.plist" 2>/dev/null)" ] && echo yes || echo no)"
check "perms: the built app is signed with the Apple events entitlement" 1 \
  "$(codesign -d --entitlements - "$APP" 2>/dev/null | grep -c com.apple.security.automation.apple-events)"
check "perms: build.sh and sign.sh.example sign with the entitlements file" "1 1" \
  "$(grep -cF 'codesign --force --sign "$SIGN_IDENTITY" --entitlements packaging/MinMacs.entitlements "$APP"' build.sh) $(grep -cF 'codesign --force --options runtime --timestamp --entitlements "$(dirname "$0")/MinMacs.entitlements" --sign' packaging/sign.sh.example)"
# Planted: the same check on a copy that lacks each piece, so a check that passes on anything fails here.
pm_pl="$pm_dir/planted"
mkdir -p "$pm_pl/src"
printf 'void f(void) { (void)AEDeterminePermissionToAutomateTarget(0, 0, 0, true); }\n' >"$pm_pl/src/ask.m"
cp Info.plist "$pm_pl/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :NSAppleEventsUsageDescription' "$pm_pl/Info.plist" >/dev/null 2>&1
cp packaging/MinMacs.entitlements "$pm_pl/ok.entitlements"
check "perms: planted, a missing Apple events description fails" "no NSAppleEventsUsageDescription in $pm_pl/Info.plist" \
  "$(pm_tcc "$pm_pl/src" "$pm_pl/Info.plist" "$pm_pl/ok.entitlements" | paste -sd, -)"
/usr/libexec/PlistBuddy -c 'Add :NSAppleEventsUsageDescription string ""' "$pm_pl/Info.plist" >/dev/null 2>&1
check "perms: planted, an empty description fails" "no NSAppleEventsUsageDescription in $pm_pl/Info.plist" \
  "$(pm_tcc "$pm_pl/src" "$pm_pl/Info.plist" "$pm_pl/ok.entitlements" | paste -sd, -)"
cp Info.plist "$pm_pl/Info.plist"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict/>\n</plist>\n' >"$pm_pl/none.entitlements"
check "perms: planted, a missing Apple events entitlement fails" "no com.apple.security.automation.apple-events in $pm_pl/none.entitlements" \
  "$(pm_tcc "$pm_pl/src" "$pm_pl/Info.plist" "$pm_pl/none.entitlements" | paste -sd, -)"
cp packaging/MinMacs.entitlements "$pm_pl/broad.entitlements"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$pm_pl/broad.entitlements" >/dev/null 2>&1
check "perms: planted, an entitlement nothing needs fails" "extra com.apple.security.cs.disable-library-validation in $pm_pl/broad.entitlements" \
  "$(pm_tcc "$pm_pl/src" "$pm_pl/Info.plist" "$pm_pl/broad.entitlements" | paste -sd, -)"
printf 'id c = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];\n' >"$pm_pl/src/cam.m"
check "perms: planted, a camera with no description or entitlement fails" \
  "no NSCameraUsageDescription in $pm_pl/Info.plist,no com.apple.security.device.camera in $pm_pl/ok.entitlements" \
  "$(pm_tcc "$pm_pl/src" "$pm_pl/Info.plist" "$pm_pl/ok.entitlements" | paste -sd, -)"

echo "-- the checks"
pm_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
# shellcheck disable=SC2086
$pm_cc $(find Sources/Core Sources/UI Sources/CLI -name '*.m' | LC_ALL=C sort) Sources/Experts/LocoHost/MMLHHost.m Sources/Experts/WorkForest/MMWFTree.m \
  Sources/Experts/NooNoo/MMNNMenu.m Sources/Experts/Insomnia/MMINMenu.m Sources/Experts/Insomnia/MMINServing.m \
  Sources/Shell/MMPermsController.m Sources/Shell/MMPermsCLI.m test/perms/perms.m \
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
  echo "-- the Full Disk probe and cache"
  pm_run full-disk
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
  echo "-- Elevated Settings and the CLI"
  pm_run elevated
  for pm_verb in settings permissions; do
    check "perms: $pm_verb reports the persisted opt-ins without claiming the terminal's access" "False unknown True False True" \
      "$(MINMACS_HOME="$pm_dir/home" MINMACS_COLD=1 "$BIN" "$pm_verb" --json | json '"{} {} {} {} {}".format(j["app"], j["elevated"]["fullDiskAccess"], j["elevated"]["measureTrash"]["optedIn"], j["elevated"]["measureTrash"]["active"], j["elevated"]["tempCleanup"]["optedIn"])')"
  done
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
