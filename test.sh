#!/bin/sh
# The shared test harness for MinMacs 2.0. Fixtures only.
# Usage: ./test.sh [section ...]    a section is a file in test/, such as test/locohost.sh. Default is all of them.
#        ./test.sh --headless act  runs the Act fixtures without building the app.
#
# The harness builds its own copy of the app into a temporary MINMACS_HOME and tests that copy.
# It never uses ~/Applications/MinMacs.app or ~/.local/bin/minmacs, and never launches the app.
# Every section runs with the same shell, so it can use the helpers and variables below:
#   check <name> <want> <got>   one result line; a mismatch counts as a failure
#   json <expr>                 evaluates a Python expression on JSON from stdin, with the parsed value as j
#   APP, BIN, MINMACS_HOME, ROOT, PORT    PORT is the port probe of test/port.c, which sections use in place of nc
#   fixture_run <seconds> <command> [arg ...]   runs a fixture that works the file system hard with a time limit
#   test_time <seconds>        multiplies a wall-clock test budget by MINMACS_TEST_TIME_SCALE
# MINMACS_TEST_TIME_SCALE accepts an integer from 1 to 99. Default: 1 locally and 8 when CI=true, to cover
# the observed 6-second FSEvents deliveries. Product timers and CPU budgets use their original values.
# A section starts its own fixtures inside $MINMACS_HOME and stops only what it started.
# Set section_tmp to a fixture directory to remove it when the section ends or the run is cancelled.
set -u
# Issue #342: a CI runner starts its steps with SIGPIPE ignored. A cancelled shard's test.sh then outlived its step,
# and each write to the log nobody read any more failed with EPIPE instead of stopping it. /bin/sh keeps what a failed
# echo or printf could not write in its stdout buffer, and the next $(...) writes it again into what it captures: a
# path made from $(cd ... && pwd -P) began with lines of test output, and mkdir -p made folders of them in the
# workspace. With SIGPIPE back to default, a run whose reader is gone stops at its next write, as at a terminal, and
# cleanup runs. A shell cannot undo an ignore it started with, so test.sh starts again once through perl.
if [ "${MINMACS_TEST_SIGPIPE:-}" != default ]; then
  MINMACS_TEST_SIGPIPE=default exec perl -e '$SIG{PIPE} = "DEFAULT"; exec { $ARGV[0] } @ARGV or die "test.sh: $!\n"' /bin/sh "$0" "$@"
fi
unset MINMACS_TEST_SIGPIPE
cd "$(dirname "$0")"
ROOT=$(pwd -P)
case " $* " in *" git "*|*" linked "*|*" act "*) set -- git ;; *) echo "probe: nothing here"; exit 0 ;; esac
if [ "${CI:-}" = true ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
  touch "$ROOT/.metadata_never_index"
fi
. ./test/lib/fixtures.sh
# assert_browser_allowed: the window and render parts of a section run only on a Mac without the no-browser marker.
. ./test/lib/no-browser.sh
MINMACS_TEST_TIME_SCALE=${MINMACS_TEST_TIME_SCALE:-$([ "${CI:-}" = true ] && echo 8 || echo 1)}
case "$MINMACS_TEST_TIME_SCALE" in
  [1-9]|[1-9][0-9]) ;;
  *) echo "MINMACS_TEST_TIME_SCALE must be an integer from 1 to 99" >&2; exit 2 ;;
esac
export MINMACS_TEST_TIME_SCALE
test_time() { printf '%s\n' "$(($1 * MINMACS_TEST_TIME_SCALE))"; }
# The temp root is found once, physically, and the test home is made in it. Every fixture path a section makes starts
# with MINMACS_HOME, and MINMACS_HOME_P is its physical path, found once here: a section uses it rather than another
# $(cd ... && pwd -P), and cleanup removes only what lies below test_tmp_root. A path with a control character in it is
# not a test home, issue #342: it is what a $(...) that captured lost test output looks like.
test_tmp_root=$(cd -P "${TMPDIR:-/tmp}" && pwd -P) || exit 1
case "$test_tmp_root" in *[[:cntrl:]]*) test_tmp_root="" ;; /*) ;; *) test_tmp_root="" ;; esac
if [ -z "$test_tmp_root" ]; then
  printf 'test.sh: no temp root: %s\n' "$(printf '%s' "${TMPDIR:-/tmp}" | tr -c '[:print:]' '?')" >&2
  exit 2
fi
MINMACS_HOME=$(mktemp -d "${test_tmp_root%/}/minmacs-test.XXXXXX") || exit 1
# Issue #60 and #334: the home is that name with .noindex, made before any fixture, so Spotlight never indexes
# or holds a fixture open. mkdir fails if the name exists, so the .noindex folder is as much ours as mktemp's.
# Only a clean name straight from mktemp gets one; any other is left to the refusals below, and nothing is made.
case "$MINMACS_HOME" in
  *[[:cntrl:]]*) ;;
  "${test_tmp_root%/}"/minmacs-test.*)
    if mkdir "$MINMACS_HOME.noindex" 2>/dev/null; then
      rmdir "$MINMACS_HOME"; MINMACS_HOME="$MINMACS_HOME.noindex"
    else
      rmdir "$MINMACS_HOME"; exit 1
    fi ;;
esac
MINMACS_HOME_P=$(cd -P "$MINMACS_HOME" 2>/dev/null && pwd -P) || MINMACS_HOME_P=""
case "$MINMACS_HOME$MINMACS_HOME_P" in *[[:cntrl:]]*) MINMACS_HOME_P="" ;; esac
if [ -z "$MINMACS_HOME_P" ] || [ "${MINMACS_HOME_P##*/}" != "${MINMACS_HOME##*/}" ]; then
  printf 'test.sh: no test home: mktemp gave %s\n' "$(printf '%s' "$MINMACS_HOME" | tr -c '[:print:]' '?')" >&2
  exit 2
fi
case "$MINMACS_HOME_P" in
  "${test_tmp_root%/}"/minmacs-test.*.noindex) ;;
  *) printf 'test.sh: test home %s escaped %s\n' "$MINMACS_HOME_P" "$test_tmp_root" >&2; exit 1 ;;
esac
export MINMACS_HOME
# Agent session logs move into the temp folder, so the agent running the tests never feeds a fixture.
export CLAUDE_CONFIG_DIR="$MINMACS_HOME/claude" CODEX_HOME="$MINMACS_HOME/codex"
# git and MinMacs's reader of the files git reads outside the repo see none of this Mac's: no global or XDG file, no
# system file, no config in the environment. A section about those files names its own, test/git/outside.sh.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# The person's own prefs, no.guerrilla.minmacs, are never written by a test. With MINMACS_HOME set MMSetPref writes
# a plist inside it. A process that lost MINMACS_HOME but still has this variable never reaches CFPreferences:
# MMSetPref appends "pid name key" here and exits 70. After each section the file must be empty. The real plist's
# mtime and size are no test: the installed app writes that file whenever the person presses something.
export MINMACS_PREFS_TRIPWIRE="$MINMACS_HOME/prefs-tripwire"
: >"$MINMACS_PREFS_TRIPWIRE"
# The backstop for a write that skips MMSetPref: test/realprefs.py reads the real plist around each section and fails
# it only on a change the installed app cannot have made. Any other change is a note line.
# REAL_HOME is the home folder the app sees. MinMacs asks the account for it (NSHomeDirectory, CFPreferences), never
# $HOME, so a check that names the home folder, the person's own files or a path as MinMacs prints it uses REAL_HOME.
# The two differ where a CI runner on a Mac of the person's gives its jobs a $HOME of their own.
REAL_HOME=$(python3 -I -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')
export REAL_HOME
# tilde <path>: the path as MinMacs prints it, with the home folder it sees written as ~.
tilde() { case "$1" in "$REAL_HOME"/*) printf '~%s' "${1#"$REAL_HOME"}" ;; *) printf '%s' "$1" ;; esac; }
REAL_PREFS="$REAL_HOME/Library/Preferences/no.guerrilla.minmacs.plist"
realprefs() { python3 -I "$ROOT/test/realprefs.py" "$@"; }
unset GIT_CONFIG_SYSTEM XDG_CONFIG_HOME GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
APP="$MINMACS_HOME/build/MinMacs.app"
BIN="$APP/Contents/MacOS/MinMacs"
procs=""                      # pids a section started; cleanup stops these and nothing else
# Fixtures that work the file system hard, such as clonefile, F_FULLFSYNC and sync, or thousands of files, run through
# fixture_run, with a time limit. CI shards left settling/clones and tools/bench/clutterfix.py in state U, a wait
# inside the kernel that no signal ends, after their shard and its temp folder were gone. fixture_run runs the
# command in a process group of its own and writes that group's id to fixture_groups before it starts. Past the limit
# the group gets TERM, then KILL, and fixture_run waits until none of it is left, then exits 124. A process of it that
# outlives SIGKILL makes it exit 125 and keeps its record, and then no cleanup removes a folder with the record there.
# Each run leaves a line in fixture_log, and the harness fails a section in which a fixture did not end in time.
# Under tools/ci-group.sh the records go where its stop finds them too, for a shard that was killed outright.
fixture_groups="$MINMACS_HOME_P/fixture-groups"
case "${MINMACS_FIXTURE_GROUPS:-}" in
  *[[:cntrl:]]*) ;;
  /?*) fixture_groups=$MINMACS_FIXTURE_GROUPS ;;
esac
# Only this run reads it. A test.sh that a section runs, as test/bench/cleanup.py does, keeps its records in its own
# home: its cleanup stops every group recorded where it looks, and this run's groups are not its to stop.
unset MINMACS_FIXTURE_GROUPS
fixture_log="$MINMACS_HOME_P/fixture-runs"
: >"$fixture_log"
# fixture_run <seconds> <command> [arg ...]: the command's status, 124 past its limit, 125 when it could not be stopped.
fixture_run() {
  fr_limit=$1; shift
  perl "$ROOT/tools/fixture-group.pl" run "$fr_limit" "$fixture_groups" "$fixture_log" "$@"
}

pass=0; fail=0
# A result line that cannot be written means nobody reads this run: it stops, whatever SIGPIPE does.
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok    %-56s %s\n' "$1" "$3"; else fail=$((fail+1)); printf '  FAIL  %-56s got %s, want %s\n' "$1" "$3" "$2"; fi || exit 141; }
# testpath <path>: stops the run unless the path is the test home or inside it, written out in full, with no control
# character and no .. in it. For a path a section built from command output, before anything is made or removed there.
testpath() {
  case "$1" in
    *[[:cntrl:]]*|*/../*|*/..) ;;
    "$MINMACS_HOME"|"$MINMACS_HOME"/*|"$MINMACS_HOME_P"|"$MINMACS_HOME_P"/*) return 0 ;;
  esac
  printf 'test.sh: %s is not a path in the test home %s; stopping\n' "$(printf '%s' "$1" | tr -c '[:print:]' '?')" "$MINMACS_HOME" >&2
  exit 2
}
json() { python3 -c "import json,sys; j=json.load(sys.stdin); print($1)"; }
# old_removal <home> <value>: writes core.removal into that test home's prefs as an older MinMacs did, smart, trash or
# delete, so a check can see that nothing reads it any more. Only ever a plist inside a test home.
old_removal() {
  case "$1" in "$MINMACS_HOME"|"$MINMACS_HOME"/*|"$MINMACS_HOME_P"|"$MINMACS_HOME_P"/*) ;; *) echo "old_removal: $1 is outside MINMACS_HOME" >&2; return 2 ;; esac
  python3 -I -c 'import os,plistlib,sys
p=sys.argv[1]; os.makedirs(os.path.dirname(p), exist_ok=True)
d=plistlib.load(open(p,"rb")) if os.path.exists(p) else {}
d["core.removal"]=sys.argv[2]; plistlib.dump(d, open(p,"wb"))' "$1/Preferences/no.guerrilla.minmacs.plist" "$2"
}
section_tmp=""
section_pgid=""
section_launching=0
section_pending=""
cancel_test() {
  if [ "$section_launching" = 1 ]; then
    [ -n "$section_pending" ] || section_pending=$1
  else
    exit "$1"
  fi
}
# With job control on, the shell puts the command in its own process group before
# returning from the launch. Record its id before acting on signals from this window.
run_section_child() {
  section_launching=1
  case $- in *m*) section_monitor=1 ;; *) section_monitor=0; set -m ;; esac
  "$@" &
  section_pgid=$!
  [ "$section_monitor" = 1 ] || set +m
  # The group's record, as fixture_run writes one, so tools/ci-group.sh stop finds it after a SIGKILL to the shard.
  mkdir -p "$fixture_groups" &&
    printf '%s %s\n' "$section_pgid" "$(ps -o lstart= -p "$section_pgid" | sed 's/^ *//; s/ *$//')" >"$fixture_groups/$section_pgid"
  section_launching=0
  [ -z "$section_pending" ] || exit "$section_pending"
  wait "$section_pgid"
  section_status=$?
  # Its record stays while anything of the group runs on, so cleanup stops that before it removes a folder.
  section_group_alive || rm -f "$fixture_groups/$section_pgid"
  section_pgid=""
  return "$section_status"
}
# ----- teardown: what a run started is stopped and gone before any of its folders is removed -----
# The harness section reads the lines from here to the end marker and runs them on a fake test home.
section_group_alive() {
  ps -A -o pgid=,stat= | awk -v group="$section_pgid" '$1 == group && $2 !~ /^Z/ { found = 1 } END { exit !found }'
}
stop_section_group() {
  [ -n "$section_pgid" ] || return 0
  kill -TERM -- "-$section_pgid" 2>/dev/null
  # Leave time for cleanup before the outer CI supervisor escalates at five seconds.
  section_deadline=$((SECONDS + 3))
  while [ "$SECONDS" -lt "$section_deadline" ] && section_group_alive; do sleep 0.1; done
  if section_group_alive; then
    kill -KILL -- "-$section_pgid" 2>/dev/null
    for attempt in 1 2 3 4 5; do
      section_group_alive || break
      sleep 0.1
    done
  fi
  if section_group_alive; then
    printf 'test.sh: process group %s is still active after SIGKILL; leaving its test data\n' "$section_pgid" >&2
    return 1
  fi
  wait "$section_pgid" 2>/dev/null || :
}

# Remove a tree strictly below a physical root saved before any fixtures ran.
# If the immediate parent is missing, check its closest existing ancestor too.
remove_test_tree() (
  expected=$1
  target=$2
  refuse() {
    printf 'test.sh: refused or failed to clean fixture %s inside %s\n' "$target" "$expected" >&2
    exit 1
  }
  case "$target" in
    */../*|*/..|*/.|*/) refuse ;;
    "${expected%/}"/*) ;;
    *) refuse ;;
  esac
  parent=${target%/*}
  parent=${parent:-/}
  existing=$parent
  while [ ! -d "$existing" ]; do
    [ ! -L "$existing" ] && [ ! -e "$existing" ] || refuse
    existing=${existing%/*}
    existing=${existing:-/}
  done
  cd -P "$existing" || refuse
  case "$(pwd -P)" in "$expected"|"${expected%/}"/*) ;; *) refuse ;; esac
  [ "$existing" = "$parent" ] || exit 0
  # The working directory is the verified parent. rm never follows a symlink
  # as its last operand or while traversing the tree.
  [ ! -L "./${target##*/}" ] || refuse
  rm -rf "./${target##*/}" || refuse
)
# stop_fixture_groups: stops every group fixture_run or run_section_child left a record of. 1 when one outlived SIGKILL.
stop_fixture_groups() { perl "$ROOT/tools/fixture-group.pl" stop "$fixture_groups"; }
# alive_pids <pid> ...: those of them that still run, zombies left out.
alive_pids() { ps -o pid=,stat= -p "$(echo "$@" | tr ' ' ',')" 2>/dev/null | awk '$2 !~ /^Z/ { print $1 }'; }
# stop_procs: TERM to each pid in procs, as before, then up to 3 seconds until they are gone, and their exit reaped.
# A pid that still runs then and does not name the test home is left alone: it may be one the system gave out again.
stop_procs() {
  sp_sent=""
  for p in $procs; do kill "$p" 2>/dev/null && sp_sent="$sp_sent $p"; done
  [ -n "$sp_sent" ] || return 0
  sp_deadline=$((SECONDS + 3))
  while [ "$SECONDS" -lt "$sp_deadline" ] && [ -n "$(alive_pids $sp_sent)" ]; do sleep 0.1; done
  sp_left=" $(alive_pids $sp_sent | tr '\n' ' ')"
  for p in $sp_sent; do case "$sp_left" in *" $p "*) ;; *) wait "$p" 2>/dev/null ;; esac; done
  return 0
}
# home_users: "pid stat command" of each process whose command line names the test home, zombies left out. The home's
# name is made by mktemp for this run alone, so whatever names it was started by this run.
home_users() {
  # index($0, "") is 1, so an empty name would match every process: then nothing matches.
  [ -n "$MINMACS_HOME" ] && [ -n "$MINMACS_HOME_P" ] || return 0
  ps -A -o pid=,stat=,command= | HU_A="$MINMACS_HOME" HU_B="$MINMACS_HOME_P" HU_SELF=$$ \
    awk '$1 != ENVIRON["HU_SELF"] && $2 !~ /^Z/ && (index($0, ENVIRON["HU_A"]) || index($0, ENVIRON["HU_B"]))'
}
# stop_home_users: TERM, up to 3 seconds, KILL, up to 2 seconds. 1 when a process still names the home after that.
stop_home_users() {
  hu=$(home_users)
  [ -n "$hu" ] || return 0
  printf 'test.sh: stopping what still runs from the test home:\n%s\n' "$hu" >&2
  for hu_sig in TERM KILL; do
    hu=$(home_users)
    [ -n "$hu" ] || return 0
    # shellcheck disable=SC2046
    kill -"$hu_sig" $(printf '%s\n' "$hu" | awk '{ print $1 }') 2>/dev/null
    hu_deadline=$((SECONDS + 3))
    while [ "$SECONDS" -lt "$hu_deadline" ] && [ -n "$(home_users)" ]; do sleep 0.1; done
  done
  hu=$(home_users)
  [ -n "$hu" ] || return 0
  printf 'test.sh: these still run from the test home after SIGKILL. State U is a wait inside the kernel that no\n' >&2
  printf 'test.sh: signal ends until the call returns:\n%s\n' "$hu" >&2
  return 1
}
# stop_all: everything above, in order. 1 when something outlived SIGKILL: then no folder of this run is removed.
stop_all() {
  sa_ok=0
  stop_procs
  stop_fixture_groups || sa_ok=1
  stop_home_users || sa_ok=1
  return "$sa_ok"
}
cleanup_section() {
  [ -n "$section_tmp" ] || return 0
  if ! stop_fixture_groups; then
    printf 'test.sh: a fixture of this section outlived SIGKILL; leaving %s\n' "$section_tmp" >&2
    section_tmp=""
    return 1
  fi
  remove_test_tree "$MINMACS_HOME_P" "$section_tmp"
  section_cleanup_status=$?
  section_tmp=""
  return "$section_cleanup_status"
}
cleanup() {
  test_status=$?
  trap '' HUP INT TERM
  stop_section_group || exit 1
  if ! stop_all; then
    printf 'test.sh: something this run started outlived SIGKILL, so %s stays in place\n' "$MINMACS_HOME" >&2
    exit 1
  fi
  cleanup_section || test_status=1
  remove_test_tree "$test_tmp_root" "$MINMACS_HOME" || test_status=1
  exit "$test_status"
}
# ----- end of teardown -----
trap cleanup EXIT
trap 'cancel_test 129' HUP
trap 'cancel_test 130' INT
trap 'cancel_test 143' TERM
# clang with two -arch flags leaves an empty folder per input in TMPDIR. Every clang a section runs, through this
# function, uses a private folder inside MINMACS_HOME, which cleanup removes. Scripts the sections run do the same.
CC_TMP="$MINMACS_HOME/clang-tmp"; mkdir -p "$CC_TMP"
clang() { TMPDIR="$CC_TMP" command clang "$@"; }
# Issue #58: nc run from the shell against local ports reads as a reverse shell to an endpoint security agent.
PORT="$MINMACS_HOME/port"
clang -O1 -Wall -mmacosx-version-min=14.0 test/port.c -o "$PORT" || { echo "test/port.c does not build"; exit 1; }

# core builds the copy the app tests use, so it runs first in any app test run.
if [ "${1:-}" = --headless ]; then
  if [ "$#" -ne 2 ] || [ "$2" != act ]; then
    echo "usage: ./test.sh --headless act" >&2
    exit 2
  fi
  sections="test/act.sh"
else
  sections="test/core.sh"
  if [ $# -gt 0 ]; then
    for s in "$@"; do [ "$s" = core ] || sections="$sections test/$s.sh"; done
  else
    for f in $(ls test/*.sh | LC_ALL=C sort); do [ "$f" = test/core.sh ] || sections="$sections $f"; done
  fi
fi
for f in $sections; do
  [ -f "$f" ] || { echo "no section $f"; fail=$((fail+1)); continue; }
  echo "== $(basename "$f" .sh)"
  sec_name=$(basename "$f" .sh)   # a section may use $f itself
  realprefs snap "$REAL_PREFS" "$MINMACS_HOME/realprefs-before.json"
  . "./$f"
  if [ -n "$section_tmp" ]; then
    cleanup_section
    check "$sec_name: fixture cleanup" 0 "$?"
  fi
  check "$sec_name: no process wrote the person's own prefs" "" "$(tr '\n' ';' <"$MINMACS_PREFS_TRIPWIRE" 2>/dev/null)"
  if [ -s "$fixture_log" ]; then
    check "$sec_name: every timed fixture ended within its limit" "" "$(grep -v '^ok' "$fixture_log" | tr '\t\n' ' ;')"
    : >"$fixture_log"
  fi
  : >"$MINMACS_PREFS_TRIPWIRE"
  realprefs snap "$REAL_PREFS" "$MINMACS_HOME/realprefs-after.json"
  rp=$(realprefs diff "$MINMACS_HOME/realprefs-before.json" "$MINMACS_HOME/realprefs-after.json")
  case "$rp" in
    fail*) check "$sec_name: the person's own prefs file changed only as the app changes it" "" "${rp#fail }" ;;
    note*) echo "  note  the person's own prefs file changed during $sec_name; ${rp#note }" ;;
  esac
done

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
