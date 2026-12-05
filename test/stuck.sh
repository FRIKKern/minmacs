# ===== Stuck: a read macOS holds for a prompt never holds the socket or the graph, D3 =====
# Sourced by test.sh. The field's hang of 2026-11-29: an update re-signed the app, macOS asked "MinMacs would like to
# access files on a removable volume", and the open() behind it waited for an answer nobody gave. The session read
# held its lock in that open(), the socket's line waited on the lock for a cold build, accepts stopped, and every
# CLI call got "No MinMacs app is running". test/stuck/tool.m holds a fixture folder's open() with a check's hook and
# makes a fixture folder read as a removable volume with a check's classifier: no real prompt, volume or app.
# Every fixture lives in $MINMACS_HOME, and the tool runs as one process that stops itself.

st_dir="$MINMACS_HOME/stuck.$$"
mkdir -p "$st_dir/bin"
st_bin="$st_dir/bin/stuck-$$"
st_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS -DMM_VERSION=\"2.0.0\""
# shellcheck disable=SC2086
$st_cc $(find Sources/Core Sources/UI Sources/CLI Sources/Experts -name '*.m' | LC_ALL=C sort) test/stuck/tool.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  -o "$st_bin" >"$st_dir/clang.log" 2>&1
st_r=$?
check "stuck: the test tool builds with no warnings" 0 "$st_r"
[ "$st_r" = 0 ] || tail -20 "$st_dir/clang.log"
st_tab=$(printf '\t')
st_run() { st_ended=no; while IFS="$st_tab" read -r st_tag st_n st_w st_g; do
  [ "$st_tag" = CHECK ] && check "$st_n" "$st_w" "$st_g"; [ "$st_tag" = END ] && st_ended=yes; done; }
st_jsonl() { mkdir -p "$(dirname "$1")"; printf '{"type":"user","cwd":"%s","timestamp":"2026-11-29T10:00:00.000Z"}\n' "$st_dir" >"$1"; }

echo "-- the session read sits in an open(): ping, awake --json and the graph go on"
st_h="$st_dir/hang"
st_jsonl "$st_h/claude/projects/held-proj/held-session.jsonl"
# Its own home, so the socket and the log are this run's alone. The tool stops Core and exits by itself.
# core.sock's path must fit in sun_path, 104 bytes with its NUL, and under a long TMPDIR "$st_h/home/core.sock" does
# not. So this home is a short folder of the run's own under /tmp, removed at the end of the section.
st_hh=$(mktemp -d /tmp/mmst.XXXXXX) || st_hh=""
# An empty MINMACS_HOME would be the real support folder, so with no folder the run points at one that is not there.
[ -n "$st_hh" ] || st_hh="$st_dir/no-short-home"
MINMACS_HOME="$st_hh" CLAUDE_CONFIG_DIR="$st_h/claude" CODEX_HOME="$st_h/codex" MINMACS_ROOTS="$st_h/none" \
  MINMACS_TEST_STALL_NOTICE=3 MINMACS_UNATTENDED=1 \
  perl -e 'alarm shift; exec @ARGV' 120 "$st_bin" hang "$st_h/claude/projects/held-proj" >"$st_dir/hang.out" 2>"$st_dir/hang.err"
check "stuck: the hang run ends by itself" 0 "$?"
st_run <"$st_dir/hang.out"
check "stuck: the hang run printed every check" yes "$st_ended"

echo "-- removable volumes: left alone without Full Disk Access"
st_v="$st_dir/vol"
mkdir -p "$st_v/home" "$st_v/usb/proj" "$st_v/local/x"
st_jsonl "$st_v/claude/projects/local-proj/local-session.jsonl"
st_jsonl "$st_v/usb/proj/usb-session.jsonl"
ln -s "$st_v/usb/proj" "$st_v/claude/projects/tousb"
ln -s "$st_v/usb" "$st_v/tousb"
ln -s "$st_v/local" "$st_v/tolocal"
ln -s loop "$st_v/loop"
for st_repo in "$st_v/usb/repos/r1" "$st_v/local/repos/r2"; do
  mkdir -p "$st_repo" && git -C "$st_repo" init -q && git -C "$st_repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
done
for st_mode in volumes fda; do
  MINMACS_HOME="$st_v/home" CLAUDE_CONFIG_DIR="$st_v/claude" CODEX_HOME="$st_v/codex" \
    MINMACS_ROOTS="$st_v/usb/repos:$st_v/local/repos" MINMACS_UNATTENDED=1 \
    perl -e 'alarm shift; exec @ARGV' 60 "$st_bin" "$st_mode" "$st_v" >"$st_dir/$st_mode.out" 2>"$st_dir/$st_mode.err"
  check "stuck: the $st_mode run ends by itself" 0 "$?"
  st_run <"$st_dir/$st_mode.out"
  check "stuck: the $st_mode run printed every check" yes "$st_ended"
done

echo "-- the code holds it"
check "stuck: accepts run on a queue of their own" 1 "$(grep -c 'MMQueue(@"core", @"socket.accept"' Sources/Core/Runtime/MMCoreSocket.m)"
check "stuck: no handler waits on the socket line with no limit" 0 "$(grep -c 'dispatch_sync(socketQueue' Sources/Core/Runtime/MMCoreSocket.m)"
check "stuck: the session read takes no lock a caller waits on" 0 "$(grep -c '_readLock' Sources/Core/Know/MMSessions.m)"
check "stuck: the app's verbs never build a snapshot cold while Core runs" 1 "$(grep -c 'if (s || !MMCoreRunning()) return s;' Sources/CLI/MMCLI.m)"
check "stuck: PRIVACY.md says what is left alone" 1 "$(grep -c '^## What MinMacs reads without asking' docs/PRIVACY.md)"
case "$st_hh" in /tmp/mmst.??????) rm -rf "$st_hh" ;; esac
