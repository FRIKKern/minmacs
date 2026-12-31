# ===== The last hour in memory, Graph/MMHistory.h =====
# Sourced by test.sh after core. test/history/history.m links all of Sources but main.m and checks the rings with
# fixture values and times: a reused pid, a gone process, the caps and a minute with no pass. Then the graph fills
# them from fake agents and a fake LocoHost expert, and a fake cmux hands over a SubagentStart event.
# The only process it starts is the fake cmux, which runs a sleeper built from test/insomnia/sleeper.c under a name
# of this run. MinMacs stops it when the events reader stops.

hs=$(cd "$MINMACS_HOME" && mkdir -p history && cd history && pwd -P); testpath "$hs"
mkdir -p "$hs/bin" "$hs/home" "$hs/cmux"
hs_tool="$hs/bin/history-$$"
hs_src=$(find Sources -name '*.m' ! -path 'Sources/main.m' | LC_ALL=C sort)
# shellcheck disable=SC2086
clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -ISources -DMM_TESTS -DMM_VERSION='"2.0.0"' \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  $hs_src test/history/history.m -o "$hs_tool" >"$hs/clang.log" 2>&1
hs_r=$?
check "history: the tool builds" 0 "$hs_r"
check "history: no warnings under -Wextra" 0 "$(grep -c 'warning:' "$hs/clang.log")"
[ "$hs_r" = 0 ] || tail -20 "$hs/clang.log"
hs_tab=$(printf '\t')
hs_run() { # mode, then env
  hs_mode=$1; shift
  env MINMACS_HOME="$hs/home" "$@" "$hs_tool" "$hs_mode" >"$hs/$hs_mode.out" 2>"$hs/$hs_mode.err"
  check "history: $hs_mode runs" 0 "$?"
  while IFS="$hs_tab" read -r hs_n hs_w hs_g; do
    if [ "$hs_n" = info ]; then echo "  info  $hs_w"; else check "$hs_n" "$hs_w" "$hs_g"; fi
  done <"$hs/$hs_mode.out"
}

echo "-- the rings, with fixture values and times"
hs_run rings

echo "-- each graph build fills them, and the snapshot carries a copy"
hs_run graph MINMACS_CMUX=/usr/bin/false

echo "-- subagent starts from the events reader"
hs_sleeper="mmhs-sleeper-$$"
clang -O1 test/insomnia/sleeper.c -o "$hs/cmux/$hs_sleeper" 2>>"$hs/clang.log"
printf '%s\n' "$hs_sleeper" >"$hs/cmux/sleeper.name"
cp test/history/fake-cmux.sh "$hs/cmux/cmux"; chmod +x "$hs/cmux/cmux"
hs_now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
printf '{"seq":1,"name":"agent.hook.SubagentStart","category":"agent","source":"claude","occurred_at":"%s","payload":{"session_id":"sub-sess","cwd":"%s","_ppid":1}}\n{"seq":2,"name":"agent.hook.PreToolUse","category":"agent","source":"claude","occurred_at":"%s","payload":{"session_id":"sub-sess","cwd":"%s","_ppid":1}}\n' \
  "$hs_now" "$hs" "$hs_now" "$hs" >"$hs/cmux/cmux.frames"
hs_run events MINMACS_CMUX="$hs/cmux/cmux" MINMACS_CMUX_EVENTS=1
# The reader's stop sends SIGTERM and does not wait, and the tool exits right after. On a loaded runner the sleeper
# can still be in the table a moment later, so this waits up to 10 s for it to go. The sleeper runs 30 s, so one
# that was never stopped is still there and fails.
hs_i=0
while hs_left=$(pgrep -x "$hs_sleeper" | tr '\n' ' '); [ -n "$hs_left" ] && [ "$hs_i" -lt 50 ]; do sleep 0.2; hs_i=$((hs_i + 1)); done
check "history: the fake cmux's sleeper stopped with the reader" "" "$hs_left"
for p in $hs_left; do kill "$p" 2>/dev/null; done   # pgrep matched the name this run gave it, nothing else

echo "-- the 7 days: one point an hour in the log, off main, pruned past 8 days"
hs_run week

echo "-- in memory only, and no timer of its own"
check "history: MMHistory.m writes no file and opens no log" 0 \
  "$(grep -cE 'writeToFile|writeToURL|MMStateFile|MMLog|fopen|open\(|NSFileManager|MMSupportDir|NSUserDefaults|MMSetPref' Sources/Core/Graph/MMHistory.m)"
check "history: MMHistory.m makes no timer and no queue" 0 "$(grep -cE 'MMTimer|dispatch_source|NSTimer|dispatch_after|MMQueue' Sources/Core/Graph/MMHistory.m)"
check "history: the graph build fills it, once per build" 1 "$(grep -c 'MMHistory.shared fillFrom:snap' Sources/Core/Graph/MMGraph.m)"
check "history: the header says which pass fills each ring" 5 \
  "$(grep -cE '^// - (The Mac ring|The disk ring|One ring per live agent tree|One ring per server tree|Subagent starts)[,:]' Sources/Core/Graph/MMHistory.h)"

echo "-- minmacs history"
hs_out=$(env MINMACS_HOME="$hs/home" "$BIN" history --json 2>/dev/null)
check "history: cold, minmacs history --json says no app and holds no ring" "False 0 200 60" \
  "$(printf '%s' "$hs_out" | json '"%s %d %d %d" % (j["app"], j["rings"], j["maxRings"], j["minutes"])')"
check "history: cold, the plain form says why there is none" yes \
  "$(env MINMACS_HOME="$hs/home" "$BIN" history 2>/dev/null | grep -q 'memory only' && echo yes || echo no)"
# The week mode above left three hours in this home's log, two hours apart from a gap, so the CLI reads them cold.
hs_out=$(env MINMACS_HOME="$hs/home" "$BIN" history --days 7 --json 2>/dev/null)
check "history: --days 7 --json gives 168 hours a side, the three kept, and null for the gap between them" "168 168 168 3 3 3 None 3600" \
  "$(printf '%s' "$hs_out" | json '"%d %d %d %d %d %d %s %d" % (j["hours"], len(j["memoryUsedMB"]), len(j["diskFreeMB"]), j["held"]["memory"], j["held"]["disk"], len(j["points"]), j["memoryUsedMB"][165], j["stepSeconds"])')"
check "history: --days 7 --json has its keys, the disk's pace and the gains split among them, and says no app runs" "app days diskFreeMB diskTrend from gains held hours keepDays memoryUsedMB pace points stepSeconds to False" \
  "$(printf '%s' "$hs_out" | json '" ".join(sorted(j)) + " " + str(j["app"])')"
check "history: --days 7 says how many hours it kept" yes \
  "$(env MINMACS_HOME="$hs/home" "$BIN" history --days 7 2>/dev/null | grep -q '^Memory used: 3 of 168 hours kept' && echo yes || echo no)"
echo "-- the disk's trend in words: 7 days of hours falling 3 GB a day, then 10 hours, each in a home of its own"
mkdir -p "$hs/trend" "$hs/trend10"
hs_run trend MINMACS_HOME="$hs/trend"
check "history: --days 7 says disk free falls 3 GB a day and the disk is full in about 6 days" yes \
  "$(env MINMACS_HOME="$hs/trend" "$BIN" history --days 7 2>/dev/null | grep -qx 'Disk free fell [0-9.]* GB in 7 days, about 3.0 GB a day. At that pace the disk is full in about 6 days.' && echo yes || echo no)"
check "history: --days 7 --json gives diskTrend, -3 GB a day and fullInDays 6" "-3000000000 6.0 fullInDays hours newestAt perDayBytes stale" \
  "$(env MINMACS_HOME="$hs/trend" "$BIN" history --days 7 --json 2>/dev/null | json '"%d %.1f %s" % (j["diskTrend"]["perDayBytes"], j["diskTrend"]["fullInDays"], " ".join(sorted(j["diskTrend"])))')"
hs_run trend MINMACS_HOME="$hs/trend10" MM_TREND_HOURS=10
check "history: 10 hours say a day is needed and claim no trend" yes \
  "$(env MINMACS_HOME="$hs/trend10" "$BIN" history --days 7 2>/dev/null | grep -qx 'Disk trend: not measured yet. It needs a day of kept hours and has 10 of 24.' && echo yes || echo no)"
check "history: 10 hours give diskTrend nulls in --json" "None None 10" \
  "$(env MINMACS_HOME="$hs/trend10" "$BIN" history --days 7 --json 2>/dev/null | json '"%s %s %d" % (j["diskTrend"]["perDayBytes"], j["diskTrend"]["fullInDays"], j["diskTrend"]["hours"])')"
echo "-- a series that stopped 36 hours ago: when the newest was measured, and no trend, rate or time to full"
mkdir -p "$hs/stopped"
hs_run trend MINMACS_HOME="$hs/stopped" MM_TREND_HOURS=100 MM_TREND_BACK=36
for hs_days in 7 1; do
  env MINMACS_HOME="$hs/stopped" "$BIN" history --days "$hs_days" >"$hs/stopped.txt" 2>/dev/null
  check "history: --days $hs_days of a stopped series exits 0" 0 "$?"
  check "history: --days $hs_days of a stopped series claims no trend, rate or time to full" "" \
    "$(grep -E 'disk is full|full in|At that pace|a day\.$|[GM]B an hour|held steady' "$hs/stopped.txt")"
  check "history: --days $hs_days of a stopped series says when the newest hour and point were measured" "1 1 1" \
    "$(grep -cE '^Disk free: .*(, from|The newest measurement is from) .*[0-9]' "$hs/stopped.txt") $(grep -cE '^Disk trend: none, since nothing newer than .*[0-9].* was measured\.$' "$hs/stopped.txt") $(grep -cE '^Disk pace: none, since nothing newer than .*[0-9].* was measured\.$' "$hs/stopped.txt")"
  check "history: --days $hs_days of a stopped series says first that nothing measures now, and since when" 1 \
    "$(sed -n 2p "$hs/stopped.txt" | grep -cE '^The disk is not being measured now\. The newest measurement is from .*[0-9]')"
done
sed 's/^/  info  /' "$hs/stopped.txt"
# A log that cannot be opened is not an empty history. The folder stands in its place.
mkdir -p "$hs/shut/minmacs.sqlite"
for hs_flag in "" --json; do
  # shellcheck disable=SC2086
  env MINMACS_HOME="$hs/shut" "$BIN" history --days 7 $hs_flag >"$hs/shut.out" 2>"$hs/shut.err"
  check "history: --days 7 $hs_flag with a log that does not open fails, says so and shows no numbers" "1 0 1" \
    "$? $(grep -c . "$hs/shut.out") $(grep -c 'cannot open its log' "$hs/shut.err")"
done
hs_out=$(env MINMACS_HOME="$hs/stopped" "$BIN" history --days 7 --json 2>/dev/null)
check "history: --json of a stopped series is stale, with no rate and no time to full" "True None None True False None None" \
  "$(printf '%s' "$hs_out" | json '"%s %s %s %s %s %s %s" % (j["diskTrend"]["stale"], j["diskTrend"]["perDayBytes"], j["diskTrend"]["fullInDays"], j["pace"]["stale"], j["pace"]["measured"], j["pace"]["fillBytesPerHour"], j["pace"]["hoursToLimit"] or None)')"
check "history: --json of a stopped series dates its newest hour and point 36 hours back" "yes yes" \
  "$(printf '%s' "$hs_out" | json '" ".join("yes" if 36 <= (__import__("time").time() - at) / 3600 < 37.2 else "no" for at in (j["diskTrend"]["newestAt"], j["pace"]["newestAt"]))')"
check "history: --json of a stopped series says that nothing measures now" False "$(printf '%s' "$hs_out" | json 'j["pace"]["measuring"]')"
check "history: a fresh series is not stale" "False False" \
  "$(env MINMACS_HOME="$hs/trend" "$BIN" history --days 7 --json 2>/dev/null | json '"%s %s" % (j["diskTrend"]["stale"], j["pace"]["stale"])')"
env MINMACS_HOME="$hs/home" "$BIN" history --days 9 >/dev/null 2>&1
check "history: --days takes 1 to 8 only" 2 "$?"
check "history: the week's writer is the one file that names its series, and it writes through the log's points" "1 1 1" \
  "$(find Sources -name '*.m' -exec grep -lF '@"core.memory.used"' {} + | grep -c .) $(grep -c 'addPoint:MMHistoryWeekMemory value:memoryUsed at:at bucket:3600' Sources/Core/Graph/MMHistoryWeek.m) $(grep -c 'MMQueue(@"core", @"history.week", QOS_CLASS_UTILITY)' Sources/Core/Graph/MMHistoryWeek.m)"
check "history: help --json lists it as a verb that reads only" "False" \
  "$(env MINMACS_HOME="$hs/home" "$BIN" help --json | json '[v["mutates"] for v in j["verbs"] if v["verb"] == "history"][0]')"

# ===== end of history =====
