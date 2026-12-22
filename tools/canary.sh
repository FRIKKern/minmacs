#!/bin/sh
# The canary loop for MinMacs: build, gate fast, install, check it lives, roll back if not, and share the build.
# For rapid iteration on development and fleet Macs. The gate tests the blast radius: the sections the changed files
# reach. Every MINMACS_FULL_EVERY seconds (default 7200, two hours) the next gate runs every section but soak instead.
#
# On any Mac, no checkout needed:
#   canary.sh update            install the newest published canary, only when it is newer than the installed app;
#                               roll back if it does not come up. The same, older or not known: it says so and stops.
#                               A canary that failed its health check here is not tried again
#   canary.sh update --resume   the same, after lifting the hold a rollback left, and trying a failed canary once more
#   canary.sh status            what runs here, and what the newest published canary is
#   canary.sh rollback          install the build that ran before this one, and hold update until update --resume
#   canary.sh list              the builds kept here, newest first
#   canary.sh auto on|off|status
#                               a LaunchAgent runs update every hour (MINMACS_CANARY_EVERY seconds) and at login,
#                               from a copy of this script it keeps fresh with each canary; log in auto.out
# In a checkout:
#   canary.sh                   build this checkout, gate, install here, health check (roll back on failure)
#   canary.sh publish           the same, then upload the healthy build as the canary everyone's update gets
#   options: --no-gate, --full (every section but soak now), --quick (the blast radius even when a full run is due),
#            --base <ref> (what the gate diffs against; default the commit that runs here, else origin/main; a publish
#            diffs against the newest published canary, so what it shares was tested since the last one),
#            --gate local|ci (default local: the gate runs ./test.sh here. ci: the gate is the workflow CI, finished
#            green on this exact commit on GitHub, so nothing heavy runs on this Mac; needs a pushed clean commit, gh)
#
# Newer means: a higher version number, or the same number and the installed commit is in the canary's own history,
# which publish writes into build.json as "contains". No clock, git or gh decides it on the Mac that updates. A build
# with changes that were not committed, with no commit in its stamp, or from another branch cannot be placed in that
# history, so update leaves it until its version number is passed or a person installs over it.
#
# A build is stamped CFBundleVersion <version>+<commit>[-dirty] and signed ad hoc again, so the commit that runs is
# always known. The newest 5 builds are kept in $MINMACS_CANARY_HOME (default ~/.local/share/minmacs-canary), with a
# log line per run in canary.log. Heavy steps run under nice. Published canaries are the GitHub prerelease "canary"
# of $MINMACS_CANARY_REPO (default FRIKKern/minmacs): MinMacs-canary.zip, its .sha256, build.json, install.sh and this
# script, so a Mac with nothing on it starts with:
#   curl -fsSL https://github.com/FRIKKern/minmacs/releases/download/canary/canary.sh | sh -s update
set -eu

REPO="${MINMACS_CANARY_REPO:-FRIKKern/minmacs}"
TAG=canary
HOME_DIR="${MINMACS_CANARY_HOME:-$HOME/.local/share/minmacs-canary}"
LOG="$HOME_DIR/canary.log"
KEEP=5
HOLD="$HOME_DIR/hold"   # written by rollback: update installs nothing while it is there
FAILED="$HOME_DIR/failed"   # the stamp of the last canary that failed its health check here
# The rule update follows, as a number of its own. The kept copy that auto runs is only replaced by a script with the
# same number or a higher one, so a canary from a branch without the rule cannot bring the old behaviour back.
UPDATE_RULE=2
BIN="$HOME/.local/bin/minmacs"
APPS="$HOME/Applications/MinMacs.app"
say() { printf '==> %s\n' "$*"; }
die() { printf 'canary: %s\n' "$*" >&2; exit 1; }
mkdir -p "$HOME_DIR/builds"

# PlistBuddy says that a file is missing on stdout, so that is asked first.
plist() { [ -f "$1/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }
logline() { printf '%s\t%s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >>"$LOG"; }
# Logs why update installed nothing, unless the log's last line says the same: the hourly job would fill it.
log_skip() { [ "$(tail -1 "$LOG" 2>/dev/null | cut -f2-)" = "nothing installed: $1" ] || logline "nothing installed: $1"; }
no_update() { log_skip "$1"; die "$1. Nothing was installed."; }
# One update or rollback at a time. The kernel holds the lock on fd 9 for as long as this script runs, and drops it
# however the script ends, so a run that was cut off leaves nothing to clear. What an install starts does not get fd 9.
take_lock() {
  exec 9>>"$HOME_DIR/lock"
  python3 -I -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null
}
# The app's own process: started by launchd from ~/Applications, not a CLI run or its _walk helper.
running_pid() { ps -axo pid=,ppid=,comm= | awk -v app="$APPS/Contents/MacOS/MinMacs" '$2 == 1 && $3 == app { print $1; exit }'; }
installed_stamp() { plist "$APPS" CFBundleVersion || true; }
cost_line() {
  "$BIN" self --window 10 --json 2>/dev/null 9>&- | python3 -I -c 'import sys,json; j=json.load(sys.stdin); print("cpu now %.2f %%, footprint %.0f MB, over: %s" % (j["now"]["cpuPercent"], j["memory"]["footprintBytes"]/1048576, ",".join(j["over"]) or "none"))' 2>/dev/null \
    || echo "no self verb in this build"
}

# Installs a kept build with the install.sh that came with it: it quits the running app, swaps the new one in
# atomically, links the CLI and launches it.
install_kept() {   # $1: the build's folder, holding MinMacs.app and install.sh
  sh "$1/install.sh" --app "$1/MinMacs.app" >"$HOME_DIR/install.out" 2>&1 9>&- || { cat "$HOME_DIR/install.out" >&2; return 1; }
}

# Up within 30 s, then 60 s with the same pid, so a crash or a crash loop shows. Prints "ok <pid>" or why not.
health() {
  want="$1"; pid=""; n=0
  while [ -z "$pid" ] && [ $n -lt 30 ]; do pid=$(running_pid); [ -n "$pid" ] || { sleep 1; n=$((n + 1)); }; done
  [ -n "$pid" ] || { echo "no app came up in 30 s"; return 1; }
  have=$(installed_stamp)
  [ "$have" = "$want" ] || { echo "the installed app is $have, not $want"; return 1; }
  sleep 60
  now=$(running_pid)
  [ "$now" = "$pid" ] || { echo "the app did not stay up: pid $pid, then ${now:-none}"; return 1; }
  echo "ok $pid"
}

# Whether the published canary is newer than the installed app. Prints one word, a tab and the reason:
#   newer   install it        same   it is installed        older, unclear   leave the installed app
newer_canary() {   # $1: the canary's build.json
  if [ -e "$APPS" ] || [ -L "$APPS" ]; then is_app=1; else is_app=0; fi
  python3 -I - "$1" "$is_app" "$(installed_stamp)" "$(plist "$APPS" CFBundleShortVersionString || true)" <<'PY'
import json, re, sys

path, is_app, have, have_v = sys.argv[1:]

def out(word, why):
    print(word + "\t" + re.sub(r"\s+", " ", why))
    sys.exit(0)

def number(v):
    if not re.fullmatch(r"[0-9]+(\.[0-9]+)*", v):
        return None
    n = [int(x) for x in v.split(".")]
    while n and n[-1] == 0:
        n.pop()
    return n

try:
    with open(path, encoding="utf-8") as f:
        j = json.load(f)
    stamp, commit = j["stamp"], j["commit"]
    m = re.fullmatch(r"([0-9.]+)\+([0-9a-f]{7,40})", stamp)
    new = number(m.group(1))
    if new is None or not re.fullmatch(r"[0-9a-f]{7,40}", commit) or not commit.startswith(m.group(2)):
        raise ValueError
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    out("unclear", "the canary's build.json cannot be read, or names no version and commit")

if is_app == "0":
    out("newer", "no MinMacs is installed")
if have == stamp:
    out("same", stamp)
old = number(have_v)
if old is None:
    out("unclear", "the installed app's version cannot be read")
name = have if have.startswith(have_v + "+") else have_v + (", build " + have if have else "")
if new < old:
    out("older", f"the installed {name} is newer than the canary {stamp}, by its version number")
if new > old:
    out("newer", f"{stamp} has a higher version number than the installed {name}")

m = re.fullmatch(r"[0-9.]+\+([0-9a-f]{7,40})(-dirty)?", have)
if not m:
    out("unclear", f"the installed {name} does not say which commit it was built from")
if m.group(2):
    out("unclear", f"the installed {name} holds changes that were not committed")
mine = m.group(1)
if commit.startswith(mine):
    out("same", have)
contains = j.get("contains")
if not isinstance(contains, list) or not contains or not all(isinstance(c, str) for c in contains):
    out("unclear", f"the canary {stamp} does not list the commits it contains, so its age against the installed {name} is not known")
if any(c.startswith(mine) for c in contains):
    out("newer", f"{stamp} contains the installed {name}")
out("unclear", f"the canary {stamp} does not contain the installed {name}, which is newer or from another branch")
PY
}

# Ends the run, installing nothing, unless the published canary is newer and no rollback holds it.
only_newer() {   # $1: the canary's build.json
  held
  verdict=$(newer_canary "$1") || no_update "could not compare the canary with the installed app"
  why=${verdict#*"$(printf '\t')"}
  case "$verdict" in
    newer*)
      stamp=$(python3 -I -c 'import sys,json; print(json.load(open(sys.argv[1]))["stamp"])' "$1")
      [ "$(cat "$FAILED" 2>/dev/null)" = "$stamp" ] || return 0
      log_skip "$stamp failed its health check here"
      say "Nothing was installed: $stamp failed its health check here. The next canary is tried. To try this one again: canary.sh update --resume" ;;
    same*)
      if [ -n "$(running_pid)" ]; then log_skip "already running the newest canary, $why"; say "Already running the newest canary, $why."
      else
        log_skip "the newest canary, $why, is installed, but the app is not running"
        say "The newest canary, $why, is installed, but the app is not running. Nothing was started."
      fi ;;
    *) log_skip "$why"; say "Nothing was installed: $why." ;;
  esac
  exit 0
}
held() {
  [ -e "$HOLD" ] || return 0
  log_skip "updates are on hold, $(cat "$HOLD" 2>/dev/null)"
  say "Nothing was installed: updates are on hold, $(cat "$HOLD" 2>/dev/null). To lift the hold: canary.sh update --resume"
  exit 0
}

# Replaces the kept copy of this script with $1, unless that one follows an older rule for update.
keep_script() {
  sh -n "$1" 2>/dev/null || return 1
  rule=$(sed -n 's/^UPDATE_RULE=\([0-9][0-9]*\)$/\1/p' "$1" | head -1)
  if [ "${rule:-0}" -lt "$UPDATE_RULE" ]; then say "The canary.sh offered here may install an older version, so it was not kept."; return 1; fi
  cp "$1" "$HOME_DIR/canary.sh.new" && chmod 755 "$HOME_DIR/canary.sh.new" && mv -f "$HOME_DIR/canary.sh.new" "$HOME_DIR/canary.sh"
}

# The folder name of a kept build of the app installed now, for a rollback to what stood there and not to an older
# build. A stamp with a clean commit names one build; any other app is copied first, with the install.sh in $1.
keep_installed() {
  have=$(installed_stamp)
  if printf '%s\n' "$have" | grep -qE '^[0-9.]+\+[0-9a-f]{7,40}$'; then
    for b in $(ls -1t "$HOME_DIR/builds"); do
      [ "$HOME_DIR/builds/$b" = "$1" ] && continue
      [ "$(plist "$HOME_DIR/builds/$b/MinMacs.app" CFBundleVersion)" = "$have" ] && { echo "$b"; return 0; }
    done
  fi
  k=$(mktemp -d) && ditto "$APPS" "$k/MinMacs.app" && cp "$1/install.sh" "$k/install.sh" || return 1
  b="installed-$(printf '%s' "${have:-unknown}" | tr -c 'A-Za-z0-9.' '-')-$(date +%Y%m%d%H%M%S)"
  mv -n "$k" "$HOME_DIR/builds/$b" && echo "$b"
}

keep_newest() { ls -1t "$HOME_DIR/builds" | sed -n "$((KEEP + 1)),\$p" | while read -r old; do rm -rf "${HOME_DIR:?}/builds/$old"; done; }

# Sets prev, the kept build install_checked goes back to: the app installed now, or nothing when there is none.
keep_prev() {   # $1: the folder of the build to install
  prev=""; [ ! -d "$APPS" ] || prev=$(keep_installed "$1") || no_update "could not keep a copy of the installed app to roll back to"
}

# Installs the build in $1, checks it, and rolls back to prev when the check fails and the failed build still stands
# there. Another build came from somebody else meanwhile, and stays.
install_checked() {   # $1: the build's folder, $2: its stamp, $3: what the log says it came from
  say "Installing $2"
  install_kept "$1" || { logline "$2	$3	install failed"; die "the install failed"; }
  say "Health check: up within 30 s, then 60 s without a restart"
  if h=$(health "$2"); then
    touch "$1"; keep_newest
    c=$(cost_line)
    logline "$2	$3	health: $h	$c"
    say "Running $2 ($h). $c."
    return 0
  fi
  logline "$2	$3	health failed: $h"
  say "Health check failed: $h."
  rm -rf "$1"
  stands=$(installed_stamp)
  if [ "$stands" != "$2" ]; then
    logline "no rollback: ${stands:-no app} was installed meanwhile"
    say "Another build was installed meanwhile, ${stands:-none that can be read}, so nothing is rolled back."
    return 1
  fi
  [ "$3" != update ] || echo "$2" >"$FAILED"
  if [ -z "$prev" ]; then say "No MinMacs was installed before, so there is nothing to go back to. $2 stays installed."
  else
    say "Rolling back to $prev"
    install_kept "$HOME_DIR/builds/$prev" && touch "$HOME_DIR/builds/$prev" && logline "rollback to $prev"
  fi
  return 1
}

download() {   # $1: asset name, $2: where to
  if command -v gh >/dev/null 2>&1; then gh release download "$TAG" -R "$REPO" -p "$1" -O "$2" --clobber >/dev/null 2>&1 && return 0; fi
  curl -fsSL "https://github.com/$REPO/releases/download/$TAG/$1" -o "$2" 2>/dev/null
}

case "${1:-}" in
  status)
    echo "Running here:      $(installed_stamp || echo none) (pid $(running_pid || true))"
    [ -e "$HOLD" ] && echo "Updates:           on hold, $(cat "$HOLD"). To lift the hold: canary.sh update --resume"
    t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
    if download build.json "$t/build.json"; then
      python3 -I -c 'import sys,json; j=json.load(open(sys.argv[1])); print("Newest canary:     %s, %s, from %s, published %s" % (j["stamp"], j["subject"], j["branch"], j["published"]))' "$t/build.json"
    else echo "Newest canary:     none published"; fi
    exit 0 ;;
  list)
    cur=$(installed_stamp)
    for b in $(ls -1t "$HOME_DIR/builds" 2>/dev/null); do
      v=$(plist "$HOME_DIR/builds/$b/MinMacs.app" CFBundleVersion)
      if [ "$v" = "$cur" ]; then echo "* $v"; else echo "  $v"; fi
    done
    exit 0 ;;
  rollback)
    prev=$(ls -1t "$HOME_DIR/builds" 2>/dev/null | sed -n 2p)
    [ -n "$prev" ] || die "no earlier build is kept"
    take_lock || die "another update or rollback is running. Try again in two minutes."
    # Before the install, so an hourly update that runs meanwhile sees it.
    echo "since a rollback by hand from $(installed_stamp) at $(date '+%Y-%m-%d %H:%M')" >"$HOLD" || die "could not hold updates. Nothing was installed."
    say "Rolling back to $prev"
    install_kept "$HOME_DIR/builds/$prev" || die "the install failed. Updates are on hold until canary.sh update --resume."
    touch "$HOME_DIR/builds/$prev"
    h=$(health "$(plist "$HOME_DIR/builds/$prev/MinMacs.app" CFBundleVersion)") || true
    logline "rollback	$prev	health: $h"
    say "Now running $prev ($h)"
    say "Updates are on hold, so the newer canary does not come back by itself. To lift the hold: canary.sh update --resume"
    exit 0 ;;
  auto)
    LA="${MINMACS_LAUNCHAGENTS:-$HOME/Library/LaunchAgents}"; LABEL=no.guerrilla.minmacs.canary-update
    PL="$LA/$LABEL.plist"; me="$HOME_DIR/canary.sh"; dom="gui/$(id -u)"
    lc() { [ "${MINMACS_NO_LAUNCHCTL:-0}" = 1 ] || launchctl "$@" >/dev/null 2>&1 || true; }
    case "${2:-status}" in
      on)
        if [ -f "$0" ]; then [ "$0" -ef "$me" ] || cp "$0" "$me"   # run through curl | sh, $0 is no file
        else download canary.sh "$me.fetched" && keep_script "$me.fetched" || die "could not fetch a canary.sh to keep"; fi
        chmod 755 "$me"; mkdir -p "$LA"
        cat >"$PL" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>AssociatedBundleIdentifiers</key><array><string>no.guerrilla.minmacs</string></array>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>$me</string><string>update</string></array>
  <key>StartInterval</key><integer>${MINMACS_CANARY_EVERY:-3600}</integer>
  <key>RunAtLoad</key><true/>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>StandardOutPath</key><string>$HOME_DIR/auto.out</string>
  <key>StandardErrorPath</key><string>$HOME_DIR/auto.out</string>
</dict></plist>
PLIST
        lc bootout "$dom/$LABEL"; lc bootstrap "$dom" "$PL"
        logline "auto on, every ${MINMACS_CANARY_EVERY:-3600} s"
        say "Auto-update is on: every ${MINMACS_CANARY_EVERY:-3600} s and at login, log in $HOME_DIR/auto.out" ;;
      off)
        lc bootout "$dom/$LABEL"; rm -f "$PL"; logline "auto off"; say "Auto-update is off" ;;
      status)
        if [ -f "$PL" ]; then echo "Auto-update: on ($PL)"; else echo "Auto-update: off"; fi ;;
      *) die "auto takes on, off or status" ;;
    esac
    exit 0 ;;
  update)
    case "${2:-}" in ""|--resume) ;; *) die "update takes --resume or nothing, not $2" ;; esac
    take_lock || no_update "another update or rollback is running"
    if [ "${2:-}" = --resume ]; then
      [ ! -e "$HOLD" ] || { rm -f "$HOLD"; logline "hold lifted"; say "The hold on updates is lifted."; }
      rm -f "$FAILED"
    fi
    held
    t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
    say "Looking for the newest canary of $REPO"
    download build.json "$t/build.json" || no_update "could not read the newest canary: no network, or none is published"
    only_newer "$t/build.json"
    say "Taking the canary: $why."
    for f in MinMacs-canary.zip MinMacs-canary.zip.sha256 install.sh; do download "$f" "$t/$f" || no_update "could not download $f"; done
    want=$(awk '{print $1; exit}' "$t/MinMacs-canary.zip.sha256"); got=$(shasum -a 256 "$t/MinMacs-canary.zip" | awk '{print $1}')
    [ "$want" = "$got" ] || no_update "checksum mismatch: got $got, want $want"
    # Checked before it joins the kept builds, so rollback never finds a build that is not what its name says.
    mkdir "$t/build"
    ditto -x -k "$t/MinMacs-canary.zip" "$t/build" && cp "$t/install.sh" "$t/build/install.sh"
    [ "$(plist "$t/build/MinMacs.app" CFBundleVersion)" = "$stamp" ] || no_update "the zip does not hold $stamp"
    keep_prev "$t/build"
    # Once more, right before the install: a person may have installed another build meanwhile.
    only_newer "$t/build.json"
    out="$HOME_DIR/builds/$(echo "$stamp" | tr '+' '-')-$(date +%H%M%S)"
    mv "$t/build" "$out"
    install_checked "$out" "$stamp" "update" || exit 1
    # The hourly copy updates itself with each canary, so a fix to this script reaches every Mac.
    if [ -f "$HOME_DIR/canary.sh" ] && download canary.sh "$t/canary.sh"; then keep_script "$t/canary.sh" || true; fi
    exit 0 ;;
esac

# ---- Build from a checkout ----
cd "$(git rev-parse --show-toplevel 2>/dev/null)" || die "run it inside a MinMacs checkout, or use update"
[ -f build.sh ] && [ -d Sources ] || die "$(pwd) is not a MinMacs checkout"
PUBLISH=0; [ "${1:-}" = publish ] && { PUBLISH=1; shift; }
GATE=1; BASE=""; FULL=auto; GATE_BY=local
while [ $# -gt 0 ]; do
  case "$1" in
    --no-gate) GATE=0; shift ;;
    --full) FULL=yes; shift ;;
    --quick) FULL=no; shift ;;
    --gate) [ $# -ge 2 ] || die "--gate needs local or ci"
            case "$2" in local|ci) GATE_BY="$2" ;; *) die "--gate is local or ci, not $2" ;; esac; shift 2 ;;
    --base) [ $# -ge 2 ] || die "--base needs a ref"; BASE="$2"; shift 2 ;;
    -h|--help) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1. Try --help." ;;
  esac
done
[ "$PUBLISH" = 1 ] && [ "$GATE" = 0 ] && die "publish always runs the gate"
[ "$PUBLISH" = 1 ] && [ -n "$(git status --porcelain --untracked-files=no)" ] && die "publish needs a clean checkout, so the stamp names a real commit"

# The gate diffs against the commit that runs here, when this checkout holds it, so a canary after a canary tests only
# what changed since. Else against origin/main.
if [ -z "$BASE" ] && [ "$PUBLISH" = 1 ]; then
  t=$(mktemp -d "$HOME_DIR/pub.XXXXXX")
  if download build.json "$t/build.json" 2>/dev/null; then
    pub=$(python3 -I -c 'import sys,json; print(json.load(open(sys.argv[1]))["commit"])' "$t/build.json" 2>/dev/null)
    [ -n "$pub" ] && git merge-base --is-ancestor "$pub" HEAD 2>/dev/null && BASE="$pub"
  fi
  rm -rf "$t"
fi
if [ -z "$BASE" ]; then
  ran=$(installed_stamp | sed -n 's/.*+\([0-9a-f]\{7,\}\).*/\1/p')
  if [ -n "$ran" ] && git merge-base --is-ancestor "$ran" HEAD 2>/dev/null; then BASE="$ran"; else BASE=origin/main; fi
fi

# The test sections the changed files reach. core.sh always runs first inside test.sh.
# A section's name is lowercase letters, digits and _, as m0 and v2_act: the rule below and the retry read it so.
# test/<k>.sh, or a file in test/<k>/, reaches section k only when test/<k>.sh exists: ./test.sh fails a section it has
# no file for, so a change in test/lib/ or test/cli/ failed the gate with "no section". Those folders reach the sections
# that read them. core runs first anyway, and soak never runs in a gate (see below).
# --no-renames: git diff finds renames by default and then names only the new path, so a file moved out of
# Sources/Core/Act/ reached only where it went, not the sections its old path reaches. Both sides, as tools/ci-plan.py.
changed() { { git diff --name-only --no-renames "$BASE" HEAD 2>/dev/null; git diff --name-only --no-renames HEAD 2>/dev/null; git ls-files --others --exclude-standard 2>/dev/null; } | sort -u; }
gate_sections() {
  changed | awk '
    /^Sources\/UI\/Window\/|^Sources\/Shell\/MMWindow|^tools\/render/ { s["window"]; s["ui"]; render=1 }
    /^Sources\/UI\// { s["ui"] }
    /^Sources\/Core\/Act\/MMRemoval|^Sources\/Core\/Act\/MMUndo/ { s["removal"]; s["wrapup"] }
    /^Sources\/Core\/Act\// { s["act"] }
    /^Sources\/Core\/Know\/MMRegistry|^registry\// { s["know"]; s["minmacs"] }
    /^Sources\/Core\/Know\// { s["know"] }
    /^Sources\/Core\/Know\/MMRemote|^registry\/remote|^Sources\/Core\/Act\/MMLid/ { s["insomnia"] }
    /^Sources\/Core\/Senses\// { s["senses"] }
    /MMPerm|^tools\/render-window-perms/ { s["perms"] }
    /^Sources\/Core\/Graph\// { s["graph"]; s["history"] }
    /^Sources\/Core\/Store\// { s["store"] }
    /^Sources\/Core\/.*\.h$|^test\/headers\// { s["headers"] }
    /^Sources\/Experts\/|^Sources\/Core\/Graph\// { s["idle"] }
    /^Sources\/Shell\/|^Sources\/UI\/Window\// { s["unattended"]; s["log"]; s["ask"] }
    /^Sources\/Core\/Review\// { s["review"] }
    /^Sources\/Core\/Runtime\/MMCoreSocket|^Sources\/Core\/Runtime\/MMStall|^Sources\/Core\/Senses\/MMVolumes|^Sources\/Core\/Know\/MMSessions|^Sources\/Core\/Know\/MMRepoIndex|^Sources\/Core\/MMCore\.m|^Sources\/CLI\/MMCLI\.m/ { s["stuck"] }
    /^Sources\/CLI\/|^docs\/CLI.md/ { s["docs"] }
    /^Sources\/Experts\/MinMacs\// { s["minmacs"] }
    /^Sources\/Experts\/LocoHost\// { s["locohost"] }
    /^Sources\/Experts\/WorkForest\// { s["workforest"] }
    /^Sources\/Experts\/NooNoo\// { s["noonoo"] }
    /^Sources\/Experts\/Insomnia\// { s["insomnia"]; s["perms"] }
    /^install.sh|^uninstall.sh|^release.sh/ { s["release"] }
    /^tools\/canary.sh|^tools\/provision.sh/ { s["provision"] }
    /^test\/cli\/|^test\/privacy\// { s["review"] }
    /^test\/headless\// { s["act"]; s["migrate"]; s["shell"] }
    /^test\/senses-resilience\// { s["senses"] }
    /^test\/lib\/canary-gate-cases/ { s["provision"] }
    /^test\/lib\/ci-plan-cases/ { s["harness"] }
    /^test\/[a-z0-9_]+(\.sh|\/)/ { split($0, p, "/"); k = p[2]; sub(/\.sh$/, "", k); f = "test/" k ".sh"
      if (k != "core" && k != "soak" && (getline line < f) >= 0) { close(f); s[k] } }
    END { for (k in s) printf "%s ", k; if (render) printf "+render" }'
}

# build.json, what update reads. contains is every commit in this build's history, itself included: a Mac whose commit
# is in it runs an older build. From a shallow checkout the list is short, and update then leaves what it cannot place.
build_json() {   # $1: where to, $2: the stamp, $3: the gate's words
  git rev-list HEAD >"$1.contains" || return 1
  python3 -I -c 'import json,sys; j = dict(zip(["stamp","commit","subject","branch","gate","published"], sys.argv[3:])); j["contains"] = open(sys.argv[2]).read().split(); json.dump(j, open(sys.argv[1], "w"), indent=2)' \
    "$1" "$1.contains" "$2" "$(git rev-parse HEAD)" "$(git log -1 --format=%s)" "$(git rev-parse --abbrev-ref HEAD)" "$3" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
ID="$(git rev-parse --short HEAD)"; [ -n "$(git status --porcelain --untracked-files=no)" ] && ID="$ID-dirty"
STAMP="$VERSION+$ID"
OUT="$HOME_DIR/builds/$VERSION-$ID-$(date +%H%M%S)"
T0=$(date +%s)
mkdir -p "$OUT"

say "Building $STAMP"
BUILD_DIR="$OUT/build" nice -n 10 ./build.sh >"$HOME_DIR/build.out" 2>&1 || { cat "$HOME_DIR/build.out" >&2; rm -rf "$OUT"; logline "$STAMP	build failed"; die "the build failed"; }
ditto "$OUT/build/MinMacs.app" "$OUT/MinMacs.app" && rm -rf "$OUT/build"
cp install.sh "$OUT/install.sh"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $STAMP" "$OUT/MinMacs.app/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $STAMP" "$OUT/MinMacs.app/Contents/Info.plist"
codesign -s - --force --deep "$OUT/MinMacs.app" >/dev/null 2>&1 || die "could not sign the stamped copy"

[ "$GATE" = 0 ] && [ "$GATE_BY" = ci ] && die "--no-gate and --gate ci say different things"

# The CI gate: the newest finished run of the workflow CI on this exact commit passed.
ci_gate() {
  [ -z "$(git status --porcelain --untracked-files=no)" ] || die "the CI gate needs a clean checkout: CI never ran these changes"
  command -v gh >/dev/null 2>&1 || die "the CI gate needs gh, logged in"
  sha=$(git rev-parse HEAD)
  runs=$(gh run list -R "$REPO" --commit "$sha" --workflow CI --json databaseId,status,conclusion \
    --jq '.[] | "\(.databaseId) \(.status) \(.conclusion)"' 2>/dev/null) || die "could not read the CI runs of $sha from $REPO"
  done_run=$(printf '%s\n' "$runs" | awk '$2 == "completed" { print; exit }')
  [ -n "$done_run" ] || { [ -n "$runs" ] && die "CI has not finished on $sha yet"; die "CI never ran on $sha: push it, or use --gate local"; }
  set -- $done_run
  [ "$3" = success ] || die "CI on $sha ended $3, run $1. Nothing was built."
  GATED="CI green on $(git rev-parse --short HEAD), run $1"
  say "Gate: $GATED"
}
GATED="skipped"
[ "$GATE" = 1 ] && [ "$GATE_BY" = ci ] && ci_gate
if [ "$GATE" = 1 ] && [ "$GATE_BY" = local ]; then
  secs=$(gate_sections)
  render=0; case "$secs" in *+render*) render=1; secs=$(echo "$secs" | sed 's/+render//') ;; esac
  # A canary with nothing changed runs core alone.
  # soak is left out: it is a stability run of 40 minutes or more with its own milestone, and Apple's leaks tool
  # hangs on its fixture on some Macs. It runs on its own, never as part of a gate.
  # Every other hour the gate runs every section once, so what the blast radius misses is found within two hours.
  last=$(cat "$HOME_DIR/last-full" 2>/dev/null || echo 0)
  [ "$FULL" = auto ] && { [ $(( $(date +%s) - last )) -ge "${MINMACS_FULL_EVERY:-7200}" ] && FULL=yes || FULL=no; }
  # The time is kept when a full run starts, pass or fail, so one failing full run doesn't make every canary after it
  # a full run too: the failure is reported, fixed forward, and the next full run comes two hours later.
  [ "$FULL" = yes ] && date +%s >"$HOME_DIR/last-full"
  if [ "$FULL" = yes ]; then secs=$(ls test/*.sh | sed 's|test/||; s|\.sh$||' | grep -v -x -e core -e soak | tr '\n' ' '); render=1; BASE="everything but soak"
  elif [ -z "$(echo "$secs" | tr -d ' ')" ]; then secs="core"; fi
  say "Gate since $BASE: ${secs:-every section}$( [ $render = 1 ] && echo ' + render checks')"
  # The render and window checks draw in a real window, and AppKit animations do not end while the display is off.
  # A display that slept (2 min idle here, always on a lid-closed or unattended Mac) would fail them, so the display is
  # kept awake for as long as the gate runs.
  caffeinate -d -u -w $$ >/dev/null 2>&1 &
  # shellcheck disable=SC2086
  FLAKY=""
  if ! BUILD_DIR="$OUT/test-build" nice -n 10 ./test.sh $secs >"$HOME_DIR/gate.out" 2>&1; then
    # A check that fails only under load is still worth knowing about, but not worth blocking every build for.
    # The sections that failed run once more on their own. If they pass, the run goes on and the failures are named
    # as flaky in the log and the release notes. If they fail again, the gate fails.
    failed=$(LC_ALL=C awk '/^== [a-z0-9_]+$/ { sec = $2 } /^[[:space:]]*FAIL/ { if (sec != "") print sec }' "$HOME_DIR/gate.out" | sort -u | tr '\n' ' ')
    first=$(grep -aE 'passed' "$HOME_DIR/gate.out" | tail -1)
    if [ -n "$failed" ] && BUILD_DIR="$OUT/test-build" nice -n 10 ./test.sh $failed >"$HOME_DIR/gate-again.out" 2>&1; then
      FLAKY="$(grep -aE '^[[:space:]]*FAIL' "$HOME_DIR/gate.out" | sed 's/^[[:space:]]*FAIL[[:space:]]*//' | cut -c1-90 | paste -sd ';' -)"
      say "Failed once, passed alone (flaky under load): $failed"
      first="$first, then $(grep -aE 'passed' "$HOME_DIR/gate-again.out" | tail -1) alone ($failed)"
    else
      grep -aE '^\s*FAIL|passed' "$HOME_DIR/gate.out" | tail -15 >&2
      logline "$STAMP	gate failed: $first"
      rm -rf "$OUT"; die "the gate failed, nothing was installed. Full output: $HOME_DIR/gate.out"
    fi
    GATED="$first"
  else
    GATED=$(grep -aE 'passed' "$HOME_DIR/gate.out" | tail -1)
  fi
  [ "$FULL" = yes ] && GATED="full: $GATED" || GATED="blast radius ($(echo $secs)): $GATED"
  if [ $render = 1 ]; then
    BUILD_DIR="$OUT/render-build" nice -n 10 tools/render.sh "$OUT/render" >"$HOME_DIR/render.out" 2>&1 \
      || { grep -E '^FAIL' "$OUT/render/checks.txt" 2>/dev/null | head -5 >&2; tail -1 "$HOME_DIR/render.out" >&2
           logline "$STAMP	render checks failed"; rm -rf "$OUT"; die "the render checks failed, nothing was installed"; }
    GATED="$GATED; $(tail -1 "$HOME_DIR/render.out" | sed 's/.*, \([0-9]* checks\)/\1/')"
  fi
  rm -rf "$OUT/test-build" "$OUT/render-build" "$OUT/render"
fi

keep_prev "$OUT"
install_checked "$OUT" "$STAMP" "built, gate: $GATED${FLAKY:+, flaky: $FLAKY}, $(( $(date +%s) - T0 )) s" || exit 1
[ "$PUBLISH" = 1 ] || exit 0

say "Publishing $STAMP as the $TAG prerelease of $REPO"
command -v gh >/dev/null 2>&1 || die "publish needs gh, logged in"
p="$HOME_DIR/publish"; rm -rf "$p"; mkdir -p "$p"
ditto -c -k --keepParent "$OUT/MinMacs.app" "$p/MinMacs-canary.zip"
(cd "$p" && shasum -a 256 MinMacs-canary.zip >MinMacs-canary.zip.sha256)
cp install.sh "$p/install.sh"
cp tools/canary.sh "$p/canary.sh"
build_json "$p/build.json" "$STAMP" "$GATED" || die "could not write build.json. Nothing was published."
notes="Canary $STAMP: $(git log -1 --format=%s), from branch $(git rev-parse --abbrev-ref HEAD), commit $(git rev-parse HEAD). Gate: $GATED.${FLAKY:+ Flaky under load, passed alone: $FLAKY.} Health-checked on the publishing Mac. Not a release: install with tools/canary.sh update."
if ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
  gh release create "$TAG" -R "$REPO" --prerelease --title "Canary" --notes "$notes" --target main >/dev/null
fi
gh release upload "$TAG" -R "$REPO" --clobber "$p/MinMacs-canary.zip" "$p/MinMacs-canary.zip.sha256" "$p/build.json" "$p/install.sh" "$p/canary.sh" >/dev/null
gh release edit "$TAG" -R "$REPO" --prerelease --notes "$notes" >/dev/null
logline "$STAMP	published"
say "Published. Every Mac gets it with: tools/canary.sh update"
