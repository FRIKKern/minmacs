# ===== The harness and CI's guards, issue #342 =====
# Sourced by test.sh. A cancelled CI shard's test.sh outlived its step: the runner had started it with SIGPIPE ignored,
# so each write to the closed log failed and /bin/sh kept the text in its stdout buffer, and the next $(...) captured
# it again. A path made that way began with test output, and mkdir -p made a chain of folders of it in the workspace,
# too long for actions/checkout to remove. This checks each guard against that: SIGPIPE back to default, check()
# stopping on a lost log, testpath, tools/ci-group.sh, and ci.yml's step that clears such a workspace. Then the guards
# against fixtures CI left in state U: fixture_run's time limit, test.sh's teardown order, ci-group's stop of a
# fixture's own group, and clutterfix.py's refusals, which make nothing. Last, CI's choice of shards and its merge
# guard: tools/ci-plan.py, and which runs get gate, merge-gate and a self-hosted runner (test/lib/ci-plan-cases.py).
# Every fixture lives in $MINMACS_HOME/harness.$$. Every process it starts is in a process group it made, stopped by
# that group's id or by its pid, and taken out of procs again.

hs_dir="$MINMACS_HOME_P/harness.$$"
mkdir -p "$hs_dir"
# hs_closed <out> <script> [arg ...]: runs a script with /bin/sh as a CI runner did after a cancel: SIGPIPE ignored and
# stdout a pipe whose reader is gone. Prints its exit status. The script writes what it found to fd 3, here <out>.
hs_closed() {
  hs_o=$1; shift
  perl -e '$SIG{PIPE} = "IGNORE"; pipe(my $r, my $w) or die; close $r; open STDOUT, ">&", $w or die; exec "/bin/sh", @ARGV' \
    "$@" 3>"$hs_o" 2>/dev/null
  echo $?
}

echo "-- a lost log: SIGPIPE ignored, stdout closed"
# The probe: one line nobody reads, then a path made from $(cd ... && pwd -P), as test/perms.sh made pm_dir.
cat >"$hs_dir/probe-body.sh" <<'EOF'
echo "  -- a line nobody reads"
hs_p="$(cd "$HS_DIR" && pwd -P)/perms.1"
printf '%s' "$hs_p" >&3
EOF
# Without the fix the captured path starts with the line that could not be written. This shows the hazard is real here.
hs_st=$(HS_DIR="$hs_dir" hs_closed "$hs_dir/before.out" "$hs_dir/probe-body.sh")
check "harness: unfixed, the shell runs on past the failed write" 0 "$hs_st"
check "harness: unfixed, \$(...) captures the lost line into a path" yes \
  "$(case "$(cat "$hs_dir/before.out")" in ("  -- a line nobody reads"*) echo yes ;; (*) echo no ;; esac)"
# With test.sh's own lines first, the run stops at the failed write and the path is never made.
sed -n '/^if \[ "${MINMACS_TEST_SIGPIPE:-}" != default \]; then$/,/^unset MINMACS_TEST_SIGPIPE$/p' test.sh >"$hs_dir/probe.sh"
check "harness: test.sh's SIGPIPE lines are found" 4 "$(grep -c . "$hs_dir/probe.sh")"
cat "$hs_dir/probe-body.sh" >>"$hs_dir/probe.sh"
hs_st=$(HS_DIR="$hs_dir" hs_closed "$hs_dir/after.out" "$hs_dir/probe.sh")
check "harness: with test.sh's lines, the run stops on SIGPIPE" 141 "$hs_st"
check "harness: and makes no path of the lost line" "" "$(cat "$hs_dir/after.out")"
# check() itself stops when its line cannot be written, whatever SIGPIPE does.
{ grep '^check() ' test.sh; printf 'pass=0; fail=0\ncheck a b b\necho reached >&3\n'; } >"$hs_dir/check.sh"
check "harness: check() is found" 1 "$(grep -c '^check() ' "$hs_dir/check.sh")"
check "harness: check() stops the run when it cannot write its line" 141 "$(hs_closed "$hs_dir/check.out" "$hs_dir/check.sh")"
check "harness: and nothing after it runs" "" "$(cat "$hs_dir/check.out")"

echo "-- testpath"
hs_tp() { (testpath "$1") 2>/dev/null; echo $?; }
check "harness: testpath takes the test home" 0 "$(hs_tp "$MINMACS_HOME")"
check "harness: testpath takes a path in it" 0 "$(hs_tp "$MINMACS_HOME/a/b")"
check "harness: testpath takes a path in its physical path" 0 "$(hs_tp "$MINMACS_HOME_P/a")"
check "harness: testpath refuses an empty path" 2 "$(hs_tp "")"
check "harness: testpath refuses a relative path" 2 "$(hs_tp "a/b")"
check "harness: testpath refuses a path outside the test home" 2 "$(hs_tp "${TMPDIR:-/tmp}/elsewhere")"
check "harness: testpath refuses a sibling that shares the name's start" 2 "$(hs_tp "${MINMACS_HOME}x/a")"
check "harness: testpath refuses .. out of the test home" 2 "$(hs_tp "$MINMACS_HOME/../x")"
check "harness: testpath refuses a newline" 2 "$(hs_tp "$MINMACS_HOME/a
b")"
check "harness: testpath refuses the path of #342, test output in front" 2 "$(hs_tp "  -- checks without a model
  FAIL  rv unit runs   got 127, want 0
$MINMACS_HOME_P/perms.1")"
# test.sh makes the home in the physical temp root, test_tmp_root, which is what TMPDIR names with its links resolved
# and no trailing slash: on a Mac /var/folders/... is /private/var/folders/....
check "harness: test.sh's home is in the temp root and real" yes \
  "$(case "$MINMACS_HOME_P" in ("${test_tmp_root%/}"/minmacs-test.*) [ -d "$MINMACS_HOME_P" ] && [ "$MINMACS_HOME_P" = "$(cd -P "$MINMACS_HOME_P" && pwd -P)" ] && echo yes ;; (*) echo no ;; esac)"
# test.sh's own lines that make the home, run alone with another TMPDIR. They print the home they made to fd 3.
sed -n '/^test_tmp_root=/,/^export MINMACS_HOME$/p' test.sh >"$hs_dir/home.sh"
check "harness: test.sh's lines that make the home are found" yes \
  "$(grep -q '^MINMACS_HOME=\$(mktemp' "$hs_dir/home.sh" && tail -1 "$hs_dir/home.sh" | grep -qx 'export MINMACS_HOME' && echo yes || echo no)"
printf 'printf %%s "$MINMACS_HOME_P" >&3\n' >>"$hs_dir/home.sh"
hs_root="$hs_dir/temp root"; mkdir -p "$hs_root"
hs_got=$(TMPDIR="$hs_root/" /bin/sh "$hs_dir/home.sh" 3>&1 2>/dev/null)
check "harness: with TMPDIR ending in a slash the home is made in it" yes \
  "$(case "$hs_got" in ("$hs_root"/minmacs-test.*) [ -d "$hs_got" ] && echo yes ;; (*) echo "no: $hs_got" ;; esac)"
hs_bad="$hs_dir/bad
root"
mkdir -p "$hs_bad"
check "harness: a temp root with a newline in it is refused, and nothing made there" "2 0" \
  "$(TMPDIR="$hs_bad" /bin/sh "$hs_dir/home.sh" 3>/dev/null 2>/dev/null; echo $?) $(ls -A "$hs_bad" | grep -c .)"

echo "-- tools/ci-group.sh: a cancel stops the whole shard"
# A fake shard: a background subshell with a child, and a foreground sh with a background sleep. Each writes its pid.
cat >"$hs_dir/shard.sh" <<'EOF'
echo $$ >>"$1"
( sleep 300 & echo $! >>"$1"; wait ) &
echo $! >>"$1"
sh -c 'echo $$ >>"$1"; sleep 300 & echo $! >>"$1"; wait' sh "$1"
EOF
# hs_group <pgid>: how many processes of that group run, zombies left out.
hs_group() { ps -A -o pgid=,stat= | awk -v g="$1" '$1 == g && $2 !~ /^Z/ { n++ } END { print n + 0 }'; }
# hs_wait_pids <file> <n>: waits up to 10 seconds until the shard wrote n pids.
hs_wait_pids() { hs_n=0; while [ "$(grep -c . "$1" 2>/dev/null)" -lt "$2" ] && [ $hs_n -lt 100 ]; do sleep 0.1; hs_n=$((hs_n+1)); done; }
hs_gid() { read -r hs_g _ <"$1" 2>/dev/null; echo "${hs_g:-}"; }
for hs_sig in TERM INT; do
  hs_f="$hs_dir/shard-$hs_sig.pgid"; hs_pids="$hs_dir/pids-$hs_sig"; : >"$hs_pids"
  # Started as a background job, so it begins with SIGINT ignored, as a shell's job does: INT must reach it anyway.
  tools/ci-group.sh run "$hs_f" /bin/sh "$hs_dir/shard.sh" "$hs_pids" >/dev/null 2>&1 &
  hs_w=$!; procs="$procs $hs_w"
  hs_wait_pids "$hs_pids" 5
  hs_g=$(hs_gid "$hs_f")
  check "harness: the shard runs as its own group, 5 processes ($hs_sig)" "5 yes" \
    "$(hs_group "$hs_g") $([ "$hs_g" = "$(head -1 "$hs_pids")" ] && echo yes || echo no)"
  kill -"$hs_sig" "$hs_w"
  wait "$hs_w"; hs_st=$?
  procs=$(echo "$procs" | tr ' ' '\n' | grep -vx "$hs_w" | tr '\n' ' ')
  check "harness: SIG$hs_sig to the step stops it" "$([ $hs_sig = TERM ] && echo 143 || echo 130)" "$hs_st"
  check "harness: and nothing of its group survives ($hs_sig)" 0 "$(hs_group "$hs_g")"
done
check "harness: the command's own exit status comes through" 7 \
  "$(tools/ci-group.sh run "$hs_dir/exit.pgid" /bin/sh -c 'exit 7' >/dev/null 2>&1; echo $?)"

echo "-- tools/ci-group.sh stop: what a killed step left"
hs_f="$hs_dir/shard-kill.pgid"; hs_pids="$hs_dir/pids-kill"; : >"$hs_pids"
tools/ci-group.sh run "$hs_f" /bin/sh "$hs_dir/shard.sh" "$hs_pids" >/dev/null 2>&1 &
hs_w=$!
hs_wait_pids "$hs_pids" 5
hs_g=$(hs_gid "$hs_f")
# The runner's last word is SIGKILL to the step: the wrapper cannot pass that on, so the group lives on.
kill -KILL "$hs_w"; wait "$hs_w" 2>/dev/null
check "harness: a SIGKILLed step leaves its group running" 5 "$(hs_group "$hs_g")"
tools/ci-group.sh stop "$hs_f" >"$hs_dir/stop.out" 2>&1
check "harness: stop ends it" "0 0" "$? $(hs_group "$hs_g")"
tools/ci-group.sh stop "$hs_f" >"$hs_dir/stop2.out" 2>&1
check "harness: stop again finds it ended" "0 1" "$? $(grep -c 'has ended' "$hs_dir/stop2.out")"
check "harness: stop with no file stops nothing" 0 "$(tools/ci-group.sh stop "$hs_dir/none.pgid" >/dev/null 2>&1; echo $?)"
printf 'not-a-pid\n' >"$hs_dir/bad.pgid"
check "harness: stop refuses a file without a group id" 2 "$(tools/ci-group.sh stop "$hs_dir/bad.pgid" >/dev/null 2>&1; echo $?)"
# A group whose leader started at another time than the file says is someone else's: nothing is signalled.
perl -MPOSIX=setsid -e 'setsid(); exec "sleep", "60"' &
hs_other=$!; procs="$procs $hs_other"
sleep 0.3
printf '%s Thu Jan  1 00:00:00 1970\n' "$hs_other" >"$hs_dir/other.pgid"
tools/ci-group.sh stop "$hs_dir/other.pgid" >"$hs_dir/other.out" 2>&1
check "harness: stop signals no group whose leader started at another time" "0 1" \
  "$? $(hs_group "$hs_other")"
kill "$hs_other" 2>/dev/null; wait "$hs_other" 2>/dev/null
procs=$(echo "$procs" | tr ' ' '\n' | grep -vx "$hs_other" | tr '\n' ' ')

echo "-- fixture_run: a fixture past its time limit is stopped, reaped and reported"
# The fixtures that CI left in state U, settling/clones and clutterfix.py, now run through fixture_run. These run it
# with records and a log of their own, so the section's own check of fixture_log sees none of them.
hs_fg="$hs_dir/fixture-groups"; hs_fl="$hs_dir/fixture-runs"; : >"$hs_fl"
cat >"$hs_dir/slow.sh" <<'SH'
[ "${2:-}" = deaf ] && trap '' TERM
echo $$ >>"$1"
sleep 300 & echo $! >>"$1"
wait
SH
for hs_kind in plain deaf; do
  hs_pids="$hs_dir/slow-$hs_kind.pids"; : >"$hs_pids"; : >"$hs_fl"
  hs_t0=$SECONDS
  (fixture_groups=$hs_fg fixture_log=$hs_fl; fixture_run 1 /bin/sh "$hs_dir/slow.sh" "$hs_pids" "$hs_kind") 2>"$hs_dir/slow-$hs_kind.err"
  hs_st=$?
  check "harness: a fixture past its limit exits 124 ($hs_kind)" 124 "$hs_st"
  check "harness: within its limit and 4 s to stop it ($hs_kind)" yes "$([ $((SECONDS - hs_t0)) -le 8 ] && echo yes || echo "no: $((SECONDS - hs_t0)) s")"
  check "harness: both its processes ran, and neither is left ($hs_kind)" "2 " "$(grep -c . "$hs_pids") $(alive_pids $(cat "$hs_pids"))"
  check "harness: it says so on stderr, and in the log ($hs_kind)" "1 timeout" \
    "$(grep -c 'ran past its 1 s limit; stopping process group' "$hs_dir/slow-$hs_kind.err") $(cut -f1 "$hs_fl")"
  check "harness: and its record is gone ($hs_kind)" 0 "$(ls -A "$hs_fg" | grep -c .)"
done
: >"$hs_fl"
(fixture_groups=$hs_fg fixture_log=$hs_fl; fixture_run 30 /bin/sh -c 'exit 7')
check "harness: a fixture's own exit status comes through fixture_run" "7 ok" "$? $(cut -f1 "$hs_fl")"
(fixture_groups=$hs_fg fixture_log=-; fixture_run 30 /bin/sh -c 'sleep 300 & echo $! >"$1"' sh "$hs_dir/left.pid") 2>/dev/null
check "harness: what a fixture leaves in its group when it ends is stopped" "0 " "$? $(alive_pids "$(cat "$hs_dir/left.pid")")"
# A cancel: TERM to fixture_run's wrapper, which is in the shard's group, stops the fixture's group too.
hs_pids="$hs_dir/slow-cancel.pids"; : >"$hs_pids"
perl tools/fixture-group.pl run 300 "$hs_fg" - /bin/sh "$hs_dir/slow.sh" "$hs_pids" 2>/dev/null &
hs_w=$!; procs="$procs $hs_w"
hs_wait_pids "$hs_pids" 2
kill -TERM "$hs_w"; wait "$hs_w"; hs_st=$?
procs=$(echo "$procs" | tr ' ' '\n' | grep -vx "$hs_w" | tr '\n' ' ')
check "harness: TERM to fixture_run stops its fixture's group" "143 2 " "$hs_st $(grep -c . "$hs_pids") $(alive_pids $(cat "$hs_pids"))"
# A fixture process that no signal ends, as one in state U, keeps its stdout open. Its caller reads that from a file:
# inside $(...) it would wait for the pipe to close, forever. The stand-in leaves the group with setsid, so
# fixture_run cannot stop it, and holds the fixture's stdout.
cat >"$hs_dir/holder.sh" <<'SH'
perl -MPOSIX=setsid -e 'setsid(); open my $f, ">", $ARGV[0] or die; print $f "$$\n"; close $f; sleep 300' "$1" &
echo out
sleep 300
SH
hs_t0=$SECONDS
(fixture_groups=$hs_fg fixture_log=-; fixture_run 1 /bin/sh "$hs_dir/holder.sh" "$hs_dir/holder.pid" >"$hs_dir/holder.out" 2>/dev/null)
hs_st=$?
hs_h=$(cat "$hs_dir/holder.pid" 2>/dev/null); procs="$procs $hs_h"
check "harness: a leftover that holds a fixture's stdout does not hold up its caller" "124 yes out $hs_h" \
  "$hs_st $([ $((SECONDS - hs_t0)) -le 8 ] && echo yes || echo "no: $((SECONDS - hs_t0)) s") $(cat "$hs_dir/holder.out") $(alive_pids $hs_h)"
[ -n "$hs_h" ] && kill "$hs_h" 2>/dev/null
procs=$(echo "$procs" | tr ' ' '\n' | grep -vx "$hs_h" | tr '\n' ' ')
# So no section reads a fixture's output through a pipe or $(...): each writes it to a file first.
check "harness: no section runs fixture_run inside \$(...) or into a pipe" "" \
  "$(ls test/*.sh test/*/*.sh | grep -vx test/harness.sh | xargs grep -nE '\$\(.*fixture_run|fixture_run.*[^|]\|[^|]' | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' | tr '\n' ';')"

echo "-- teardown: the fixtures are stopped and gone before the test home is removed"
# test.sh's teardown lines, run on a fake test home. A fixture in a recorded group, whose fixture_run was killed, and a
# process that only names the home. The fixture is told its home in the environment, so its command line does not
# name it: only its group's record leads cleanup to it. It writes, when its TERM comes, whether its folder is there.
sed -n '/^# ----- teardown: /,/^# ----- end of teardown -----$/p' test.sh >"$hs_dir/teardown.lines"
check "harness: test.sh's teardown lines are found" yes \
  "$(grep -q '^cleanup() {' "$hs_dir/teardown.lines" && grep -q '^stop_all() {' "$hs_dir/teardown.lines" && echo yes || echo no)"
cat >"$hs_dir/td-fixture.sh" <<'SH'
trap 'if [ -d "$TD_HOME/work" ]; then echo "there at TERM" >>"$1"; else echo "gone at TERM" >>"$1"; fi; exit 0' TERM
mkdir -p "$TD_HOME/work"; echo "started $$" >>"$1"
while :; do sleep 0.1; done
SH
{
  printf '%s\n' 'ROOT=$1; test_tmp_root=$2; MINMACS_HOME=$2/minmacs-test.fake; MINMACS_HOME_P=$MINMACS_HOME; out=$3'
  printf '%s\n' 'procs=""; section_tmp=""; section_pgid=""; fixture_groups="$MINMACS_HOME_P/fixture-groups"'
  printf '%s\n' 'mkdir -p "$MINMACS_HOME"'
  cat "$hs_dir/teardown.lines"
  printf '%s\n' '[ "${HS_STUCK:-}" = 1 ] && stop_fixture_groups() { echo "fake: a fixture group outlived SIGKILL" >&2; return 1; }'
  printf '%s\n' 'trap cleanup EXIT'
  printf '%s\n' 'TD_HOME=$MINMACS_HOME perl "$ROOT/tools/fixture-group.pl" run 300 "$fixture_groups" - /bin/sh "$4" "$out" &'
  printf '%s\n' 'hs_fw=$!'
  printf '%s\n' 'perl -e "sleep 300" "$MINMACS_HOME/names-the-home" & echo "user $!" >>"$out"'
  printf '%s\n' 'n=0; while ! grep -q started "$out" && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done'
  printf '%s\n' 'kill -KILL "$hs_fw"; wait "$hs_fw" 2>/dev/null'
  printf '%s\n' 'exit 0'
} >"$hs_dir/td.sh"
hs_td_pids() { awk '{ print $2 }' "$1" | grep -E '^[0-9]+$'; }
hs_root="$hs_dir/td-root"; mkdir -p "$hs_root"; : >"$hs_dir/td.out"
/bin/sh "$hs_dir/td.sh" "$ROOT" "$hs_root" "$hs_dir/td.out" "$hs_dir/td-fixture.sh" 2>"$hs_dir/td.err"
check "harness: teardown exits 0" 0 "$?"
check "harness: the fixture got TERM while its folder was still there" "there at TERM" "$(grep 'at TERM' "$hs_dir/td.out")"
check "harness: nothing of the fixture or the process naming the home is left" "2 " \
  "$(hs_td_pids "$hs_dir/td.out" | grep -c .) $(alive_pids $(hs_td_pids "$hs_dir/td.out"))"
check "harness: then the test home is removed" no "$([ -e "$hs_root/minmacs-test.fake" ] && echo yes || echo no)"
# When something outlives SIGKILL, as a process in state U does, the home stays and the run fails. A fake stands in
# for that stop: no test can make a process that SIGKILL does not end.
hs_root="$hs_dir/td-root-stuck"; mkdir -p "$hs_root"; : >"$hs_dir/td-stuck.out"
HS_STUCK=1 /bin/sh "$hs_dir/td.sh" "$ROOT" "$hs_root" "$hs_dir/td-stuck.out" "$hs_dir/td-fixture.sh" 2>"$hs_dir/td-stuck.err"
check "harness: a fixture that outlives SIGKILL fails the run and keeps the home" "1 yes 1" \
  "$? $([ -d "$hs_root/minmacs-test.fake/work" ] && echo yes || echo no) $(grep -c 'stays in place' "$hs_dir/td-stuck.err")"
perl tools/fixture-group.pl stop "$hs_root/minmacs-test.fake/fixture-groups" 2>/dev/null
check "harness: and its fixture group is stopped once it can be" "0 " "$? $(alive_pids $(hs_td_pids "$hs_dir/td-stuck.out"))"
for hs_p in $(alive_pids $(hs_td_pids "$hs_dir/td-stuck.out")); do kill "$hs_p" 2>/dev/null; done

echo "-- tools/ci-group.sh stop: a fixture group of a shard killed outright"
# The shard runs a fixture through fixture-group.pl, which records its group where ci-group run said. Then the step
# and the fixture's wrapper are killed with SIGKILL, as a runner's last word does: only the record leads to the group.
cat >"$hs_dir/fshard.sh" <<'SH'
perl "$2/tools/fixture-group.pl" run 300 "$MINMACS_FIXTURE_GROUPS" - /bin/sh -c 'echo $$ >>"$1"; exec sleep 300' sh "$1" &
echo $! >"$1.wrapper"
wait
SH
hs_f="$hs_dir/shard-fixture.pgid"; hs_pids="$hs_dir/pids-fixture"; : >"$hs_pids"
tools/ci-group.sh run "$hs_f" /bin/sh "$hs_dir/fshard.sh" "$hs_pids" "$ROOT" >/dev/null 2>&1 &
hs_w=$!; procs="$procs $hs_w"
hs_wait_pids "$hs_pids" 1
hs_fx=$(head -1 "$hs_pids")
check "harness: the shard's fixture has a group of its own, recorded beside the shard's" "1 $hs_fx" \
  "$(hs_group "$hs_fx") $(ls "$hs_f.fixtures" 2>/dev/null)"
kill -KILL "$(cat "$hs_pids.wrapper")" "$hs_w" 2>/dev/null; wait "$hs_w" 2>/dev/null
procs=$(echo "$procs" | tr ' ' '\n' | grep -vx "$hs_w" | tr '\n' ' ')
check "harness: with its step and wrapper killed, the fixture runs on" 1 "$(hs_group "$hs_fx")"
tools/ci-group.sh stop "$hs_f" >"$hs_dir/stop-fixture.out" 2>&1
check "harness: stop ends the fixture's group too, and its record" "0 0 0" \
  "$? $(hs_group "$hs_fx") $(ls -A "$hs_f.fixtures" | grep -c .)"

echo "-- ci.yml: the step that clears a workspace checkout cannot"
sed -n "/python3 -I - \"\$GITHUB_WORKSPACE\" <<'PY'/,/^ *PY\$/p" .github/workflows/ci.yml | sed '1d;$d' | sed 's/^          //' >"$hs_dir/wsguard.py"
check "harness: ci.yml's workspace step is found" yes "$(grep -qF 'removing %r from the workspace' "$hs_dir/wsguard.py" && echo yes || echo no)"
hs_ws="$hs_dir/ws"; mkdir -p "$hs_ws/src/a/b" "$hs_ws/.git/objects"
printf 'keep\n' >"$hs_ws/src/a/b/file.c"; printf 'keep\n' >"$hs_ws/README"; ln -s /usr/bin "$hs_ws/link"
# #342's chain: nested folders named after test output, over 1,000 bytes in all, made relative to each folder.
python3 -I - "$hs_ws" <<'EOF'
import os, sys
fd = os.open(sys.argv[1], os.O_RDONLY)
names = ["  -- checks without a model\n  FAIL  rv unit runs   got 127, want 0\n  FAIL  .",
         " " * 40 + "got st.sh: line 46: printf: write error: Broken pipe, want \n  FAIL  ."] * 6
for n in names:
    os.mkdir(n, dir_fd=fd); sub = os.open(n, os.O_RDONLY, dir_fd=fd); os.close(fd); fd = sub
os.close(os.open("Info.plist", os.O_WRONLY | os.O_CREAT, 0o644, dir_fd=fd)); os.close(fd)
os.mkdir(os.path.join(sys.argv[1], "line\nbreak"))
EOF
python3 -I "$hs_dir/wsguard.py" "$hs_ws" >"$hs_dir/wsguard.out" 2>&1
check "harness: the workspace step exits 0" 0 "$?"
check "harness: it removes the chain and the odd name" 0 "$(ls -A "$hs_ws" | grep -c -e FAIL -e line)"
check "harness: it leaves the rest" "keep keep /usr/bin .git" \
  "$(cat "$hs_ws/src/a/b/file.c") $(cat "$hs_ws/README") $(readlink "$hs_ws/link") $(ls -A "$hs_ws" | grep -x .git)"
python3 -I "$hs_dir/wsguard.py" "$hs_ws" >"$hs_dir/wsguard2.out" 2>&1
check "harness: a clean workspace is left as it is" "0 0" "$? $(grep -c . "$hs_dir/wsguard2.out")"
python3 -I "$hs_dir/wsguard.py" "$hs_dir/no-workspace" >/dev/null 2>&1
check "harness: a missing workspace is no error" 0 "$?"

echo "-- the no-browser marker: windows, renders and fixture apps refused on a marked Mac, test/lib/no-browser.sh"
hs_nb="$hs_dir/no-browser"; mkdir -p "$hs_nb/home/.config/fleet"
assert_browser_allowed "$hs_nb/marker" >"$hs_nb/absent.out" 2>&1
check "harness: no marker, the guard lets it run and says nothing" "0 0" "$? $(grep -c . "$hs_nb/absent.out")"
: >"$hs_nb/marker"
assert_browser_allowed "$hs_nb/marker" >"$hs_nb/present.out" 2>"$hs_nb/present.err"
check "harness: a marker, the guard refuses" "1 0" "$? $(grep -c . "$hs_nb/present.out")"
check "harness: and says so on stderr, verbatim, with the way to the Mac mini" yes \
  "$([ "$(cat "$hs_nb/present.err")" = "$NO_BROWSER_MESSAGE" ] && grep -q 'mac-run.sh mac-mini' "$hs_nb/present.err" && echo yes || echo no)"
check "harness: several markers, the guard refuses when any one exists" "0 1" \
  "$(assert_browser_allowed "$hs_nb/none1" "$hs_nb/none2" 2>/dev/null; echo $?) $(assert_browser_allowed "$hs_nb/none1" "$hs_nb/marker" 2>/dev/null; echo $?)"
check "harness: the defaults are the machine-wide marker first, then ~/.config/fleet/no-browser" 1 \
  "$(grep -c 'set -- /Users/Shared/fleet/no-browser "$HOME/.config/fleet/no-browser"' test/lib/no-browser.sh)"
# A machine that carries the machine-wide marker (the Studio) refuses whatever HOME says.
hs_nb_home0=0; [ -e /Users/Shared/fleet/no-browser ] && hs_nb_home0=1
check "harness: the default marker is ~/.config/fleet/no-browser" "$hs_nb_home0 1" \
  "$(HOME="$hs_nb/home" sh -c '. ./test/lib/no-browser.sh; assert_browser_allowed' 2>/dev/null; echo $?) $(: >"$hs_nb/home/.config/fleet/no-browser"; HOME="$hs_nb/home" sh -c '. ./test/lib/no-browser.sh; assert_browser_allowed' 2>/dev/null; echo $?)"
# tools/render.sh with that home's marker stops before it makes a folder, builds or draws anything.
HOME="$hs_nb/home" BUILD_DIR="$hs_nb/render-build" tools/render.sh "$hs_nb/render" >/dev/null 2>"$hs_nb/render.err"
check "harness: tools/render.sh is refused on a marked Mac, before it builds or draws" "1 yes no no" \
  "$? $([ "$(cat "$hs_nb/render.err")" = "$NO_BROWSER_MESSAGE" ] && echo yes || echo no) $([ -e "$hs_nb/render-build" ] && echo yes || echo no) $([ -e "$hs_nb/render" ] && echo yes || echo no)"
# The fence: each launcher of windows, renders and fixture apps asks the guard, and so does every script under test/
# and tools/ that opens an app with open(1), boots a simulator or captures the screen. tools/provision.sh is no test:
# it starts the installed MinMacs on a fleet Mac, and test/provision.sh runs it only with --dry-run.
check "harness: the window, render and fixture-app launchers ask the guard" "1 1 1" \
  "$(grep -c '^assert_browser_allowed || exit 1$' tools/render.sh) $(grep -c '! assert_browser_allowed; then$' test/window.sh) $(grep -c '! assert_browser_allowed; then$' test/minmacs.sh)"
check "harness: every test or tool script that opens an app or captures the screen asks the guard" "" \
  "$(git grep -lE '^[^#]*(^|[^a-zA-Z_.-])(open -[a-zA-Z]*[agn]|screencapture|simctl boot)' -- 'test/*.sh' 'tools/*.sh' ':!tools/provision.sh' | xargs grep -L assert_browser_allowed | tr '\n' ' ')"

echo "-- tools/bench/clutterfix.py: a clutter root it refuses is never made"
# It once made the root before it checked it, so a root outside MINMACS_HOME, or a run with no MINMACS_HOME, left a
# folder behind where the fixture had no business writing. Both refusals now come before its first write.
hs_cf="$hs_dir/clutterfix"; mkdir -p "$hs_cf/home"
MINMACS_HOME="$hs_cf/home" python3 -I tools/bench/clutterfix.py "$hs_cf/outside/clutter" "$hs_cf/roots" 0.01 \
  >/dev/null 2>"$hs_cf/outside.err"
check "harness: clutterfix.py refuses a root outside MINMACS_HOME and makes no folder for it" "1 1 no" \
  "$? $(grep -c 'must lie inside MINMACS_HOME' "$hs_cf/outside.err") $([ -e "$hs_cf/outside" ] && echo yes || echo no)"
MINMACS_HOME= python3 -I tools/bench/clutterfix.py "$hs_cf/home/clutter" "$hs_cf/roots" 0.01 >/dev/null 2>"$hs_cf/unset.err"
check "harness: clutterfix.py with no MINMACS_HOME refuses and makes no folder" "1 1 no" \
  "$? $(grep -c 'must lie inside MINMACS_HOME' "$hs_cf/unset.err") $([ -e "$hs_cf/home/clutter" ] && echo yes || echo no)"

echo "-- tools/build-tests.sh: a dotfile in test/ is no section"
# test.sh runs ls test/*.sh, which skips dotfiles. build-tests.sh listed test/ with os.listdir, so an editor's lock
# .#a.sh, a link to nowhere, stopped it with a traceback, and an AppleDouble ._a.sh (a copy over SMB or exFAT) was read
# as a section. A copy of the script runs in a tree whose one section has no compile, so nothing is built.
hs_bt="$hs_dir/build-tests"; mkdir -p "$hs_bt/tools" "$hs_bt/test"
cp tools/build-tests.sh "$hs_bt/tools/"
printf 'a_dir="$MINMACS_HOME/a"\n' >"$hs_bt/test/a.sh"
ln -s 'someone@host.1234:1766000000' "$hs_bt/test/.#a.sh"
printf '\000\005\026\007\000\002\000\000Mac OS X        \377\376\000' >"$hs_bt/test/._a.sh"
sh "$hs_bt/tools/build-tests.sh" >"$hs_bt/all.out" 2>&1
check "harness: build-tests.sh skips test/.#a.sh and test/._a.sh, as test.sh does" "2 1 0" \
  "$? $(grep -c '^build-tests: no compile found$' "$hs_bt/all.out") $(grep -c Traceback "$hs_bt/all.out")"
sh "$hs_bt/tools/build-tests.sh" ._a >"$hs_bt/one.out" 2>&1
check "harness: build-tests.sh takes no dotfile as a section asked for" "2 1" \
  "$? $(grep -c '^build-tests: no section ._a in test/$' "$hs_bt/one.out")"

echo "-- tools/ci-plan.py and ci.yml's plan, gate and merge-gate: fixture repositories and events, test/lib/ci-plan-cases.py"
# The real plan on small repositories with GitHub's merge commit (an ordinary pull request, a train, a fork, a push, a
# run by hand, a deletion, a rename, a base that moved, a train behind main, no parents fetched, a broken event, a
# section in no shard); the gate and merge-gate steps with each result a job can have; and, from ci.yml's own lines,
# which runs get a check named merge-gate and which may run on a self-hosted runner. One check per case.
python3 -I test/lib/ci-plan-cases.py "$PWD" "$hs_dir/ci-plan" >"$hs_dir/ci-plan.out" 2>"$hs_dir/ci-plan.err"
check "harness: the ci-plan cases ran" 0 "$?"
check "harness: and gave a result for each case" yes "$([ "$(grep -c . "$hs_dir/ci-plan.out")" -ge 100 ] && echo yes || echo no)"
hs_tab=$(printf '\t')
while IFS="$hs_tab" read -r hs_case hs_want hs_got; do
  check "harness: ci-plan, $hs_case" "$hs_want" "$hs_got"
done <"$hs_dir/ci-plan.out"
