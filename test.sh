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
# A section starts its own fixtures inside $MINMACS_HOME and stops only what it started.
# Set section_tmp to a fixture directory to remove it when the section ends or the run is cancelled.
set -u
cd "$(dirname "$0")"
ROOT=$(pwd -P)
MINMACS_HOME=$(mktemp -d "${TMPDIR:-/tmp}/minmacs-test.XXXXXX") || exit 1
MINMACS_HOME_P=$(cd -P "$MINMACS_HOME" && pwd -P) || exit 1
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

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok    %-56s %s\n' "$1" "$3"; else fail=$((fail+1)); printf '  FAIL  %-56s got %s, want %s\n' "$1" "$3" "$2"; fi; }
json() { python3 -c "import json,sys; j=json.load(sys.stdin); print($1)"; }
# old_removal <home> <value>: writes core.removal into that test home's prefs as an older MinMacs did, smart, trash or
# delete, so a check can see that nothing reads it any more. Only ever a plist inside a test home.
old_removal() {
  case "$1" in "$MINMACS_HOME"|"$MINMACS_HOME"/*|"$(cd "$MINMACS_HOME" && pwd -P)"|"$(cd "$MINMACS_HOME" && pwd -P)"/*) ;; *) echo "old_removal: $1 is outside MINMACS_HOME" >&2; return 2 ;; esac
  python3 -I -c 'import os,plistlib,sys
p=sys.argv[1]; os.makedirs(os.path.dirname(p), exist_ok=True)
d=plistlib.load(open(p,"rb")) if os.path.exists(p) else {}
d["core.removal"]=sys.argv[2]; plistlib.dump(d, open(p,"wb"))' "$1/Preferences/no.guerrilla.minmacs.plist" "$2"
}
section_tmp=""
section_child=""
# Waiting on an asynchronous command lets the shell handle a cancel immediately.
run_section_child() {
  "$@" &
  section_child=$!
  wait "$section_child"
  section_status=$?
  section_child=""
  return "$section_status"
}
cleanup_section() {
  [ -n "$section_tmp" ] || return 0
  if ! (
    case "$section_tmp" in "$MINMACS_HOME"/*|"$MINMACS_HOME_P"/*) ;; *) exit 1 ;; esac
    leaf=${section_tmp##*/}
    case "$leaf" in ""|.|..) exit 1 ;; esac
    [ -e "$section_tmp" ] || [ -L "$section_tmp" ] || exit 0
    # Work from the resolved parent so rm never traverses a symlink in the supplied path.
    cd -P "${section_tmp%/*}" || exit 1
    case "$(pwd -P)" in "$MINMACS_HOME_P"|"$MINMACS_HOME_P"/*) ;; *) exit 1 ;; esac
    [ ! -L "./$leaf" ] || exit 1
    rm -rf "./$leaf"
  ); then
    printf 'test.sh: refused or failed to clean fixture %s inside %s\n' "$section_tmp" "$MINMACS_HOME_P" >&2
    section_tmp=""
    return 1
  fi
  section_tmp=""
}
cleanup() {
  trap '' HUP INT TERM
  if [ -n "$section_child" ]; then
    kill -TERM "$section_child" 2>/dev/null
    wait "$section_child" 2>/dev/null
  fi
  for p in $procs; do kill "$p" 2>/dev/null; done
  cleanup_section
  rm -rf "$MINMACS_HOME"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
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
