#!/bin/sh
# Builds MinMacs.app, minmacsd and its IOKit sampler. MM_ARCH=arm64 for local builds.
# Usage: ./build.sh [--install | --no-install | --daemon-only | --actor-only]
#   BUILD_DIR=dir    output folder, default build. Give each parallel build its own.
#   DEBUG=1          a debug build: -O0 -g and MM_DEBUG, which turns on the main-thread watchdog of Sources/Shell.
#   MINMACS_SIGN_IDENTITY=name or hash   override signing identity. Use - for ad hoc.
#   A terminal build picks a Keychain identity when available. No TTY or MINMACS_UNATTENDED=1 defaults to ad hoc.
#   --install        also installs ~/Applications/MinMacs.app and ~/.local/bin/minmacs.
#                    The default is no install, so a 2.0 build never replaces an installed 1.2.
# A compiler warning fails the build.
set -eu
cd "$(dirname "$0")"
INSTALL=0
DAEMON_ONLY=0
ACTOR_ONLY=0
ACTOR=minmacs-act
for a in "$@"; do
  case "$a" in
    --actor-only) ACTOR_ONLY=1; DAEMON_ONLY=1 ;;
    --daemon-only) DAEMON_ONLY=1 ;;
    --install) INSTALL=1 ;;
    --no-install) INSTALL=0 ;;
    *) echo "usage: ./build.sh [--install | --no-install | --daemon-only | --actor-only]" >&2; exit 2 ;;
  esac
done
# Check before mkdir, truncating a log, or installing a cleanup trap. Resolve
# symlinks through existing parents even when the output does not exist yet.
DEST="$HOME/Applications/MinMacs.app"
BUILD_DIR=$(/usr/bin/python3 -IB - "${BUILD_DIR:-build}" "$DEST" <<'PY'
import os
import sys
import unicodedata
from pathlib import Path

def paths(path):
    # Also protect the name itself when Applications or the app is a link.
    for name in (os.path.abspath(path), str(path.resolve())):
        yield Path(unicodedata.normalize("NFD", name).casefold())

build, dest = map(Path, sys.argv[1:])
for output in paths(build):
    for protected in (*paths(dest.parent), *paths(dest)):
        if output == protected or output in protected.parents or protected in output.parents:
            sys.exit("Refusing BUILD_DIR overlapping Applications or the installed app.")
output = build.resolve()
if "\n" in str(output) or (output / "MinMacs.app").is_symlink():
    sys.exit("Refusing unsafe BUILD_DIR or linked app output.")
print(output)
PY
)
OUTPUT="$BUILD_DIR/MinMacs.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)

mkdir -p "$BUILD_DIR"
case "${MM_ARCH:-universal}" in
  universal) ARCHS="-arch arm64 -arch x86_64" ;;
  arm64) ARCHS="-arch arm64" ;;
  *) echo "MM_ARCH must be universal or arm64" >&2; exit 2 ;;
esac
DAEMON=minmacsd
PROBE=minmacs-probe
TEST_FLAGS=""
if [ "${MM_TEST_MODE:-0}" = 1 ]; then
  [ "$DAEMON_ONLY" = 1 ] && [ "$INSTALL" = 0 ] &&
    { [ "${CI:-}" = true ] || [ -n "${MINMACS_PREFS_TRIPWIRE:-}" ]; } ||
    { echo "test mode requires --daemon-only under test.sh or CI" >&2; exit 2; }
  ACTOR=minmacs-act-test
  PROBE=minmacs-probe-test
  DAEMON=minmacsd-test
  TEST_FLAGS=-DMM_TEST_MODE=1
fi
# clang with two -arch flags leaves an empty folder per input in TMPDIR. Its TMPDIR is a private folder, removed at exit.
CC_TMP=$(mktemp -d "$BUILD_DIR/clang-tmp.XXXXXX")
identity() { /usr/bin/stat -f '%d:%i:%u:%B' "$1"; }
private_id=$(identity "$CC_TMP")
cleanup_build() {
  if [ -n "$private_id" ] && [ -d "$CC_TMP" ] && [ ! -L "$CC_TMP" ] &&
     [ "$(identity "$CC_TMP")" = "$private_id" ]; then
    rm -rf "$CC_TMP"
  fi
}
trap cleanup_build EXIT
trap 'exit 1' HUP INT TERM
clang() { TMPDIR="$CC_TMP" command clang "$@"; }
# Sorted, so the link order is the same on every machine. Source paths must not hold spaces.
SOURCES='
Sources/CLI/MMArgs.m
Sources/CLI/MMCLI.m
Sources/CLI/MMCoreVerbs.m
Sources/CLI/MMDeviceCLI.m
Sources/CLI/MMDeviceReady.m
Sources/CLI/MMGainsCLI.m
Sources/CLI/MMHistoryCLI.m
Sources/CLI/MMInvestigateCLI.m
Sources/CLI/MMPerformanceCLI.m
Sources/CLI/MMRouter.m
Sources/CLI/MMSelfCLI.m
Sources/Core/Act/MMAct.m
Sources/Core/Act/MMClutterAct.m
Sources/Core/Act/MMGainsAct.m
Sources/Core/Act/MMLid.m
Sources/Core/Act/MMNotice.m
Sources/Core/Act/MMRemoval.m
Sources/Core/Act/MMRemovalApply.m
Sources/Core/Act/MMRemovalPath.m
Sources/Core/Act/MMRemovalRecover.m
Sources/Core/Act/MMRemovalStaging.m
Sources/Core/Act/MMRemovalTrashList.m
Sources/Core/Act/MMRemovalTrashStranded.m
Sources/Core/Act/MMRemovalWaiting.m
Sources/Core/Act/MMRemovalWent.m
Sources/Core/Act/MMTrashPurge.m
Sources/Core/Act/MMUndo.m
Sources/Core/Act/MMWorktreeAct.m
Sources/Core/Act/MMWrapUp.m
Sources/Core/Graph/MMFinding.m
Sources/Core/Graph/MMGraph.m
Sources/Core/Graph/MMHistory.m
Sources/Core/Graph/MMHistoryWeek.m
Sources/Core/Know/MMAppInsides.m
Sources/Core/Know/MMClutter.m
Sources/Core/Know/MMClutterIndex.m
Sources/Core/Know/MMCmuxInsides.m
Sources/Core/Know/MMDiskAccount.m
Sources/Core/Know/MMFactCache.m
Sources/Core/Know/MMGit.m
Sources/Core/Know/MMGitConfig.m
Sources/Core/Know/MMGitConfigValues.m
Sources/Core/Know/MMGitFacts.m
Sources/Core/Know/MMGitOutside.m
Sources/Core/Know/MMPulls.m
Sources/Core/Know/MMRealPath.m
Sources/Core/Know/MMRegistry.m
Sources/Core/Know/MMRemote.m
Sources/Core/Know/MMRepoIndex.m
Sources/Core/Know/MMRun.m
Sources/Core/Know/MMSessions.m
Sources/Core/Know/MMSizer.m
Sources/Core/Know/MMTreeDisk.m
Sources/Core/Know/MMWhere.m
Sources/Core/MMCore.m
Sources/Core/MMPace.m
Sources/Core/MMPerformance.m
Sources/Core/MMRest.m
Sources/Core/MMRestTable.m
Sources/Core/MMSpecs.m
Sources/Core/Review/MMInvestigate.m
Sources/Core/Review/MMModel.m
Sources/Core/Review/MMModelStop.m
Sources/Core/Review/MMReview.m
Sources/Core/Review/MMReviewPrivacy.m
Sources/Core/Runtime/MMCoreSocket.m
Sources/Core/Runtime/MMPlainFile.m
Sources/Core/Runtime/MMRuntime.m
Sources/Core/Runtime/MMSelfCost.m
Sources/Core/Runtime/MMStall.m
Sources/Core/Runtime/MMTCPPort.m
Sources/Core/Runtime/MMWorker.m
Sources/Core/Senses/MMAwakeOthers.m
Sources/Core/Senses/MMDisplay.m
Sources/Core/Senses/MMFolders.m
Sources/Core/Senses/MMNet.m
Sources/Core/Senses/MMPermDock.m
Sources/Core/Senses/MMPermProbe.m
Sources/Core/Senses/MMPermissions.m
Sources/Core/Senses/MMSenses.m
Sources/Core/Senses/MMVolumes.m
Sources/Core/Store/MMGains.m
Sources/Core/Store/MMLog.m
Sources/Core/Store/MMMigrate.m
Sources/Core/Store/MMQuiet.m
Sources/Core/Store/MMStore.m
Sources/Experts/Insomnia/MMINActions.m
Sources/Experts/Insomnia/MMINCLI.m
Sources/Experts/Insomnia/MMINGuards.m
Sources/Experts/Insomnia/MMINMenu.m
Sources/Experts/Insomnia/MMINServing.m
Sources/Experts/Insomnia/MMInsomniaExpert.m
Sources/Experts/LocoHost/MMLHCLI.m
Sources/Experts/LocoHost/MMLHHost.m
Sources/Experts/LocoHost/MMLHPorts.m
Sources/Experts/LocoHost/MMLHScan.m
Sources/Experts/LocoHost/MMLocoHost.m
Sources/Experts/MinMacs/MMMinMacsBrowser.m
Sources/Experts/MinMacs/MMMinMacsExpert.m
Sources/Experts/MinMacs/MMMinMacsRules.m
Sources/Experts/MinMacs/MMMinMacsSpecs.m
Sources/Experts/MinMacs/MMMinMacsWrapUp.m
Sources/Experts/NooNoo/MMNNMenu.m
Sources/Experts/NooNoo/MMNooNooExpert.m
Sources/Experts/WorkForest/MMWFCLI.m
Sources/Experts/WorkForest/MMWFExplain.m
Sources/Experts/WorkForest/MMWFLegacy.m
Sources/Experts/WorkForest/MMWFTree.m
Sources/Experts/WorkForest/MMWorkForest.m
Sources/Shell/MMAsk.m
Sources/Shell/MMAskCLI.m
Sources/Shell/MMAskClaude.m
Sources/Shell/MMAskGains.m
Sources/Shell/MMFixRunner.m
Sources/Shell/MMKeepCLI.m
Sources/Shell/MMObservatoryFeed.m
Sources/Shell/MMObservatoryInspect.m
Sources/Shell/MMObservatoryPulse.m
Sources/Shell/MMPermsCLI.m
Sources/Shell/MMPermsController.m
Sources/Shell/MMShell.m
Sources/Shell/MMWatchdog.m
Sources/Shell/MMWindowActs.m
Sources/Shell/MMWindowAgent.m
Sources/Shell/MMWindowCLI.m
Sources/Shell/MMWindowController.m
Sources/Shell/MMWindowControllerInsides.m
Sources/Shell/MMWindowControllerPresses.m
Sources/Shell/MMWindowDesk.m
Sources/Shell/MMWindowFeed.m
Sources/Shell/MMWindowInsides.m
Sources/Shell/MMWindowJSON.m
Sources/Shell/MMWindowLog.m
Sources/Shell/MMWindowLogFold.m
Sources/Shell/MMWindowLogRun.m
Sources/Shell/MMWindowLogVerb.m
Sources/Shell/MMWindowMenu.m
Sources/Shell/MMWindowRestFeed.m
Sources/Shell/MMWindowRows.m
Sources/Shell/MMWindowRules.m
Sources/UI/MMCard.m
Sources/UI/MMCardFit.m
Sources/UI/MMConfirm.m
Sources/UI/MMFormat.m
Sources/UI/MMHUDState.m
Sources/UI/MMInvestigateUI.m
Sources/UI/MMMenuKit.m
Sources/UI/MMMinnieView.m
Sources/UI/MMObservatory.m
Sources/UI/MMObservatoryHUD.m
Sources/UI/MMObservatoryView.m
Sources/UI/MMObservatoryWindow.m
Sources/UI/MMRender.m
Sources/UI/MMSettings.m
Sources/UI/MMSpecMenu.m
Sources/UI/MMStatusItem.m
Sources/UI/Window/MMPermsControls.m
Sources/UI/Window/MMPermsFixture.m
Sources/UI/Window/MMPermsGhost.m
Sources/UI/Window/MMPermsModel.m
Sources/UI/Window/MMPermsView.m
Sources/UI/Window/MMWindowAnswer.m
Sources/UI/Window/MMWindowAsk.m
Sources/UI/Window/MMWindowButton.m
Sources/UI/Window/MMWindowCollapse.m
Sources/UI/Window/MMWindowCounts.m
Sources/UI/Window/MMWindowDock.m
Sources/UI/Window/MMWindowDockNumbers.m
Sources/UI/Window/MMWindowFixture.m
Sources/UI/Window/MMWindowFixtureAsk.m
Sources/UI/Window/MMWindowFixtureLog.m
Sources/UI/Window/MMWindowFixtureMore.m
Sources/UI/Window/MMWindowFixtureRest.m
Sources/UI/Window/MMWindowFixtureRows.m
Sources/UI/Window/MMWindowFixtureWeek.m
Sources/UI/Window/MMWindowHolder.m
Sources/UI/Window/MMWindowIcons.m
Sources/UI/Window/MMWindowList.m
Sources/UI/Window/MMWindowListInput.m
Sources/UI/Window/MMWindowListMenu.m
Sources/UI/Window/MMWindowListProjects.m
Sources/UI/Window/MMWindowLogView.m
Sources/UI/Window/MMWindowMiddle.m
Sources/UI/Window/MMWindowMiddleRest.m
Sources/UI/Window/MMWindowMiddleSpoken.m
Sources/UI/Window/MMWindowModel.m
Sources/UI/Window/MMWindowMotion.m
Sources/UI/Window/MMWindowPanel.m
Sources/UI/Window/MMWindowRest.m
Sources/UI/Window/MMWindowRestDraw.m
Sources/UI/Window/MMWindowRing.m
Sources/UI/Window/MMWindowRow.m
Sources/UI/Window/MMWindowRun.m
Sources/UI/Window/MMWindowSelf.m
Sources/UI/Window/MMWindowServing.m
Sources/UI/Window/MMWindowSettings.m
Sources/UI/Window/MMWindowStrip.m
Sources/UI/Window/MMWindowStyle.m
Sources/UI/Window/MMWindowTree.m
Sources/UI/Window/MMWindowView.m
Sources/UI/Window/MMWindowViewAsk.m
Sources/UI/Window/MMWindowViewKeys.m
Sources/UI/Window/MMWindowViewMenu.m
Sources/UI/Window/MMWindowWelcome.m
Sources/UI/Window/MMWindowWelcomeControl.m
Sources/UI/Window/MMWindowWords.m
Sources/main.m
'
ACTOR_SOURCES='
Sources/Actor/MMAuth.m
Sources/Actor/MMLegacy.m
Sources/Actor/MMTrash.m
Sources/Actor/minmacs_act_main.m
Sources/Core/Graph/MMHistoryWeek.m
'
PROBE_SOURCES='
Sources/Probe/main.c
Sources/Probe/MMRead.c
Sources/Probe/MMShared.c
Sources/Probe/MMFields.c
Sources/Probe/MMWalk.c
Sources/Probe/MMPorts.c
Sources/Probe/MMGit.c
Sources/Probe/MMActivity.c
Sources/Probe/MMStaged.c
'
DAEMON_SOURCES='
Sources/Core/V2/MMPhaseEngine.c
Sources/Core/V2/MMRing.c
Sources/Core/V2/MMPulse.c
Sources/Core/V2/MMState.c
Sources/Daemon/MMSample.c
Sources/Daemon/MMServer.c
Sources/Daemon/MMInventory.c
Sources/Daemon/MMWatch.c
Sources/Daemon/MMPlan.c
Sources/Daemon/MMBridge.c
Sources/Probe/MMRead.c
Sources/Probe/MMWalk.c
Sources/Probe/MMActivity.c
Sources/Probe/MMShared.c
Sources/Daemon/minmacsd_main.c
'
LOG="$BUILD_DIR/clang.log"
OPT="-O2"; [ "${DEBUG:-}" = 1 ] && OPT="-O0 -g -DMM_DEBUG"
CFLAGS="-std=c11 -D_DARWIN_C_SOURCE -ISources -Wall -Wextra -Werror -mmacosx-version-min=14.0 $OPT $ARCHS"
SIGN_IDENTITY=${MINMACS_SIGN_IDENTITY:-}
if [ -z "${MINMACS_SIGN_IDENTITY+x}" ] && [ -t 0 ] && [ "${MINMACS_UNATTENDED:-0}" != 1 ]; then
  # Choose by certificate type and then by hash, independent of the order of Keychain's results.
  identities=$(security find-identity -v -p codesigning 2>/dev/null) || identities=
  SIGN_IDENTITY=$(printf '%s\n' "$identities" | awk '
    length($2) == 40 && $2 ~ /^[0-9A-Fa-f]+$/ {
      if ($0 ~ /"Developer ID Application:/) print 1, $2
      else if ($0 ~ /"(Apple Development|Mac Developer):/) print 2, $2
      else if ($0 !~ /"(Developer ID Installer|Apple Distribution|3rd Party Mac Developer|Mac App Distribution|iPhone Developer|iPhone Distribution)/) print 3, $2
    }' | LC_ALL=C sort | awk 'NR == 1 {print $2}')
fi
SIGN_IDENTITY=${SIGN_IDENTITY:--}
# Keep the pure C archive and the Objective-C boundaries out of the app.
: >"$LOG"
ACTLIB="$BUILD_DIR/libminmacs-act.a"
[ -z "$TEST_FLAGS" ] || ACTLIB="$BUILD_DIR/libminmacs-act-test.a"
. tools/actor-lib.sh
build_actor_lib "$CC_TMP" "$ACTLIB" $CFLAGS $TEST_FLAGS >>"$LOG" 2>&1 ||
  { cat "$LOG" >&2; exit 1; }
# A separate map per slice also covers dead-stripped symbols.
for arch in arm64 x86_64; do
  [ "$arch" = arm64 ] || [ "${MM_ARCH:-universal}" = universal ] || continue
  if ! clang ${CFLAGS%"$ARCHS"} -arch "$arch" $TEST_FLAGS -DMM_ACTOR_BUILD=1 -fobjc-arc $ACTOR_SOURCES "$ACTLIB" \
    -Xlinker -map -Xlinker "$BUILD_DIR/$ACTOR-$arch.map" \
    -framework Foundation -framework CoreFoundation -framework Security -framework LocalAuthentication -o "$CC_TMP/$ACTOR-$arch" >>"$LOG" 2>&1 ||
    grep -q 'warning:' "$LOG"; then cat "$LOG" >&2; exit 1; fi
done
lipo -create "$CC_TMP/$ACTOR-"* -output "$BUILD_DIR/$ACTOR"
codesign --force -o runtime --sign "$SIGN_IDENTITY" -i no.guerrilla.minmacs.act "$BUILD_DIR/$ACTOR"
[ "$ACTOR_ONLY" = 0 ] || exit 0
# CoreFoundation and IOKit bring in storage and UI frameworks transitively. Keep them in the sensor process.
if ! clang $CFLAGS $TEST_FLAGS -DMM_ACT_BRIDGE=1 $DAEMON_SOURCES -o "$BUILD_DIR/$DAEMON" >>"$LOG" 2>&1 ||
   ! clang $CFLAGS $TEST_FLAGS $PROBE_SOURCES -o "$BUILD_DIR/$PROBE" >>"$LOG" 2>&1 ||
   ! clang $CFLAGS Sources/Probe/MMChain.c Sources/Probe/MMRead.c Sources/Probe/MMShared.c -lsqlite3 \
       -o "$BUILD_DIR/minmacs-chain" >>"$LOG" 2>&1 ||
   ! clang $CFLAGS Sources/Probe/MMReceipt.c Sources/Probe/MMFields.c -framework Security -framework CoreFoundation \
       -lcurl -o "$BUILD_DIR/minmacs-receipt" >>"$LOG" 2>&1 ||
   ! clang $CFLAGS $TEST_FLAGS Sources/Daemon/MMEvents.c Sources/Probe/MMWalk.c Sources/Probe/MMRead.c \
       Sources/Probe/MMShared.c -framework CoreServices -framework CoreFoundation \
       -o "$BUILD_DIR/minmacs-events" >>"$LOG" 2>&1 ||
   ! clang $CFLAGS Sources/Daemon/MMInput.c -framework IOKit -framework CoreFoundation \
       -o "$BUILD_DIR/minmacs-input" >>"$LOG" 2>&1 || grep -q "warning:" "$LOG"; then
  cat "$LOG" >&2; exit 1
fi
for binary in "$DAEMON" "$PROBE" minmacs-chain minmacs-events minmacs-input minmacs-receipt; do
  identifier=no.guerrilla.minmacs.${binary#minmacs-}
  [ "$binary" != "$PROBE" ] || identifier=no.guerrilla.minmacs.probe
  [ "$binary" != "$DAEMON" ] || identifier=no.guerrilla.minmacs.daemon
  codesign --force -o runtime --sign "$SIGN_IDENTITY" -i "$identifier" "$BUILD_DIR/$binary"
done
if [ -f registry/producers.tsv ]; then
  mkdir -p "$BUILD_DIR/probe-registry"
  cp registry/producers.tsv "$BUILD_DIR/probe-registry/"
  cp -R registry/agents registry/clutter "$BUILD_DIR/probe-registry/"
fi
echo "Built $BUILD_DIR/$DAEMON ($(lipo -archs "$BUILD_DIR/$DAEMON"))"
[ "$DAEMON_ONLY" = 0 ] || exit 0
APP="$CC_TMP/MinMacs.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# shellcheck disable=SC2086
if ! clang $CFLAGS -c Sources/Core/V2/MMPulse.c -o "$CC_TMP/hud-pulse.o" >>"$LOG" 2>&1 ||
   ! clang $CFLAGS -c Sources/Probe/MMFields.c -o "$CC_TMP/hud-fields.o" >>"$LOG" 2>&1 ||
   ! clang -fobjc-arc $OPT -Wall -mmacosx-version-min=14.0 $ARCHS -DMM_APP_PULSE_OBJECT=1 \
    -ISources -DMM_VERSION="\"$VERSION\"" \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications \
    -framework QuartzCore -framework Security -lsqlite3 \
    $SOURCES "$CC_TMP/hud-pulse.o" "$CC_TMP/hud-fields.o" -o "$APP/Contents/MacOS/MinMacs" >>"$LOG" 2>&1; then
  cat "$LOG" >&2; echo "build failed" >&2; exit 1
fi
if grep -q "warning:" "$LOG"; then
  cat "$LOG" >&2; echo "build has warnings; fix them" >&2; exit 1
fi

# Keep the runtime peers and their subprocesses together. Sign nested code
# before the outer bundle. Only the separate CI build has fixture flags.
mkdir -p "$APP/Contents/Helpers"
for binary in "$DAEMON" "$PROBE" "$ACTOR" minmacs-chain minmacs-events minmacs-input minmacs-receipt; do
  cp "$BUILD_DIR/$binary" "$APP/Contents/Helpers/"
done
cp Info.plist "$APP/Contents/"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/"
# Registry rows are data: every row that passes the validator ships with the app.
mkdir -p "$APP/Contents/Resources/registry/agents"
cp registry/producers.tsv "$APP/Contents/Resources/registry/"
for r in registry/agents/*.json; do
  python3 tools/validate_row.py "$r" >/dev/null 2>&1 && cp "$r" "$APP/Contents/Resources/registry/agents/"
done
# Clutter rows are data too. test/noonoo checks each one against registry/clutter-schema.json.
mkdir -p "$APP/Contents/Resources/registry/clutter"
cp registry/clutter/*.json "$APP/Contents/Resources/registry/clutter/"
# Remote host rows: the servers that make this Mac reachable. MMRemoteRow checks each one as it loads, and test/insomnia
# checks every row here loads.
mkdir -p "$APP/Contents/Resources/registry/remote"
cp registry/remote/*.json "$APP/Contents/Resources/registry/remote/"
# The entitlements file is the one the release signature uses, so a hardened-runtime signature and this one agree.
if ! codesign --force -o runtime --sign "$SIGN_IDENTITY" --entitlements packaging/MinMacs.entitlements "$APP"; then
  printf 'Could not sign MinMacs with %s.\n' "$SIGN_IDENTITY" >&2
  exit 1
fi
# Publish only a complete signed bundle. Never adopt an existing directory
# simply because its name is MinMacs.app. Only our last output may be retired.
marker="$BUILD_DIR/.minmacs-build"
identity "$APP" >"$CC_TMP/identity"
if [ -L "$marker" ] || { [ -e "$marker" ] && [ ! -f "$marker" ]; }; then
  echo "Refusing unsafe build marker." >&2
  exit 1
fi
if [ -e "$OUTPUT" ] || [ -L "$OUTPUT" ]; then
  previous_id=$(identity "$OUTPUT")
  if [ ! -d "$OUTPUT" ] || [ -L "$OUTPUT" ] || [ ! -f "$marker" ] ||
     [ -z "$previous_id" ] || [ "$previous_id" != "$(cat "$marker")" ]; then
    echo "Unrecognized MinMacs.app output. Choose a fresh BUILD_DIR." >&2
    exit 1
  fi
  mv "$OUTPUT" "$CC_TMP/previous.app"
fi
if ! mv "$APP" "$OUTPUT" || ! mv -fh "$CC_TMP/identity" "$marker"; then
  if [ ! -e "$APP" ]; then mv "$OUTPUT" "$APP"; fi
  if [ -d "$CC_TMP/previous.app" ]; then mv "$CC_TMP/previous.app" "$OUTPUT"; fi
  exit 1
fi
APP="$OUTPUT"
echo "Built $APP $VERSION ($(lipo -archs "$APP/Contents/MacOS/MinMacs"))"
[ "$INSTALL" = 1 ] || exit 0

# Explicit developer installs only. Never discard the rollback copy or
# replace 1.x. Release-candidate trials stay outside the installed app.
LINK="$HOME/.local/bin/minmacs"
if [ -L "$DEST" ] || { [ -e "$LINK" ] && [ ! -L "$LINK" ]; }; then
  echo "Refusing to replace a linked app or a standalone CLI." >&2
  exit 1
fi
if [ -e "$DEST" ]; then
  plist="$DEST/Contents/Info.plist"
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = no.guerrilla.minmacs ] || exit 1
  case "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" in
    2.*) ;;
    *) echo "Only an existing 2.x build can be replaced." >&2; exit 1 ;;
  esac
fi
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
stage=$(mktemp -d "$HOME/Applications/.MinMacs.XXXXXX")
cp -R "$APP" "$stage/new.app"
codesign --verify --deep --strict "$stage/new.app"
# Prepare the link on its own volume. A failed rename leaves the old link
# intact, even when the previous CLI pointed somewhere else.
link_stage=$(mktemp -d "$HOME/.local/bin/.MinMacs.XXXXXX")
ln -s "$DEST/Contents/MacOS/MinMacs" "$link_stage/minmacs"
new_id=$(identity "$stage/new.app")
rollback_install() {
  # The link rename commits the switch. Never move a replacement that
  # appeared at DEST after a failure or a trapped signal.
  if [ -L "$link_stage/minmacs" ]; then
    if [ ! -e "$stage/new.app" ] && [ -d "$DEST" ] && [ "$(identity "$DEST")" = "$new_id" ]; then
      mv "$DEST" "$stage/new.app"
    fi
    if [ -d "$stage/previous.app" ] && [ ! -e "$DEST" ] && [ ! -L "$DEST" ]; then
      mv "$stage/previous.app" "$DEST"
    fi
  fi
  cleanup_build
}
trap rollback_install EXIT
if [ -e "$DEST" ]; then
  mv "$DEST" "$stage/previous.app"
  echo "Previous build retained at $stage/previous.app"
fi
mv "$stage/new.app" "$DEST"
mv -fh "$link_stage/minmacs" "$LINK"
trap cleanup_build EXIT
rmdir "$link_stage"
[ -d "$stage/previous.app" ] || rmdir "$stage"
# URLs such as minmacs://quit must reach the installed app, not the copy in the build folder.
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
case "$APP" in /*) ABS="$APP" ;; *) ABS="$PWD/$APP" ;; esac
"$LSREG" -u "$ABS" >/dev/null 2>&1 || true
"$LSREG" -f ~/Applications/MinMacs.app >/dev/null 2>&1 || true
echo "Installed ~/Applications/MinMacs.app and ~/.local/bin/minmacs"
echo "Quit MinMacs if it is running. It keeps running the old build until you quit it."
if [ "$SIGN_IDENTITY" = - ]; then
  echo "This build was signed ad hoc. macOS may refuse grants from the previous build."
fi
echo "In System Settings > Privacy & Security > Full Disk Access, check that MinMacs is allowed."
echo "If macOS refuses folder access, remove the old entry and add ~/Applications/MinMacs.app again."
echo "Open ~/Applications/MinMacs.app to start the new build. Run minmacs permissions to check the grant."
