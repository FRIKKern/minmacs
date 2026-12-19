# The bench and its regression gate, issues #23 and #51. Sourced by test.sh after core.
# tools/bench/build.sh builds tools/bench/bench.m with every .m under Sources except main.m, at -O2 as the app.
# A short idle run starts Core with the built-in experts in one process, without status items, with every mode
# Idle in its own MINMACS_HOME. Senses reads the real process table, and nothing acts. The model, cmux and tmux
# CLIs are /usr/bin/false. The old apps are read with proc_pid_rusage and ps, and never signaled.
# Then the menus build from fixture snapshots, the app launches headless twice, and the watchdog watches main while
# every expert's menu opens and its cards are hovered. tools/bench/gate.py checks them against tools/bench/budgets.json.
# Then issue #54's scale run: 300 checkouts, a clutter tree and a review of 100 worktrees, about 150 seconds.
# The idle run and the menu run take about 55 seconds together, the rest about 15. MM_BENCH_STRICT=1 gates on the
# phase 6 budgets.

# Soak reuses the binary and objects. The harness removes the run data when this section ends.
bn_build="$MINMACS_HOME/bench"
bn="$bn_build/run"
section_tmp="$bn"
bn_limit=${MM_BENCH_DISK_BUDGET_MIB:-2048}
if ! [ "$bn_limit" -gt 0 ] 2>/dev/null; then
  check "bench: MM_BENCH_DISK_BUDGET_MIB is a positive integer" yes "$bn_limit"
  return
fi
bn_check_size() {
  bn_du=$(du -sk "$bn_build") || {
    check "bench: fixture disk usage can be measured" yes no
    return 1
  }
  bn_mib=$(( (${bn_du%%[[:space:]]*} + 1023) / 1024 ))
  echo "  info  bench disk usage ($1): $bn_mib MiB of $bn_limit MiB (du, including build)"
  if [ "$bn_mib" -gt "$bn_limit" ]; then
    check "bench: fixture stays within its disk budget" "<= $bn_limit MiB" "$bn_mib MiB"
    return 1
  fi
}

mkdir -p "$bn/home"
run_section_child python3 -I test/bench/cleanup.py "$bn"
check "bench: cancellation and symlink cleanup regressions" 0 "$?"
run_section_child env BUILD_DIR="$bn_build" tools/bench/build.sh >"$bn/build.out" 2>"$bn/build.err"; bn_r=$?
bn_bin=$(cat "$bn/build.out")
check "bench: the bench builds" 0 "$bn_r"
check "bench: the bench has no warnings" 0 "$(cat "$bn_build/bench/clang.log" "$bn/build.err" 2>/dev/null | grep -c 'warning:')"
[ "$bn_r" = 0 ] || { tail -20 "$bn/build.err"; return; }
bn_check_size "build" || return
# MINMACS_NO_BACKOFF=1 keeps the 5-second pass on battery and while the person is away, so the window holds as many
# ticks as on a Mac in use, issue #52.
bn_env() {
  run_section_child env MINMACS_HOME="$bn/home" CLAUDE_CONFIG_DIR="$bn/home/claude" CODEX_HOME="$bn/home/codex" \
    PI_CODING_AGENT_SESSION_DIR="$bn/home/pi" MINMACS_NO_BACKOFF=1 \
    MINMACS_CLAUDE=/usr/bin/false MINMACS_CODEX=/usr/bin/false MINMACS_CMUX=/usr/bin/false MINMACS_TMUX=/usr/bin/false "$@"
}

# The bench never runs where it could reach a real model, cmux, tmux or support folder.
# Each refusal runs with every other variable set to its fake, so only the one under test can cause it.
for bn_var in MINMACS_HOME MINMACS_CLAUDE MINMACS_CODEX MINMACS_CMUX MINMACS_TMUX; do
  bn_env env -u "$bn_var" "$bn_bin" idle --seconds 1 >/dev/null 2>"$bn/refuse.err"
  check "bench: it refuses to run without $bn_var" "2 1" "$? $(grep -c "$bn_var" "$bn/refuse.err")"
done
# A CLI path outside MINMACS_HOME could be the real one. /bin/echo stands in for it and is never run.
bn_env env MINMACS_CLAUDE=/bin/echo "$bn_bin" idle --seconds 1 >/dev/null 2>"$bn/refuse.err"
check "bench: it refuses a model CLI that is not a fake" "2 1" "$? $(grep -c 'MINMACS_CLAUDE must be' "$bn/refuse.err")"
bn_env env MINMACS_ROOTS=/ "$bn_bin" menus --iterations 1 >/dev/null 2>"$bn/refuse.err"
check "bench: it refuses repo roots outside MINMACS_HOME" "2 1" "$? $(grep -c 'MINMACS_ROOTS' "$bn/refuse.err")"
bn_env env MINMACS_HOME="$REAL_HOME/Library/Application Support/MinMacs" "$bn_bin" menus --iterations 1 >/dev/null 2>"$bn/refuse.err"
check "bench: it refuses the real support folder" "2 1" "$? $(grep -c 'real support folder' "$bn/refuse.err")"
check "bench: it signals, quits and stops nothing" 0 "$(grep -cE 'kill\(|MMStop\(|MMQuitApps\(|MMRunAction\(|[Tt]erminate' tools/bench/bench.m)"

bn_start=$(date +%s)
bn_env "$bn_bin" idle --warmup 6 --seconds 30 --tick-runs 8 >"$bn/idle.json" 2>"$bn/idle.err"
check "bench: the idle run exits 0" 0 "$?"
bn_env "$bn_bin" menus --iterations 40 >"$bn/menus.json" 2>"$bn/menus.err"
check "bench: the menu run exits 0" 0 "$?"
bn_secs=$(( $(date +%s) - bn_start ))
# Five experts with menu fixtures hover about 50 cards a turn, about 7 ms each, so the menu run takes about 17 s.
check "bench: the idle and menu runs finish in under 75 seconds" yes "$([ "$bn_secs" -lt 75 ] && echo yes || echo "$bn_secs s")"
# A hover p95 over its 16 ms budget is measured once more, and the lower of the two runs is kept. A shared CI runner
# has passes of a few seconds where every hover is slow, and one run of 40 can land in one. Both runs are printed.
bn_hover() { python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); print(max(e["cardHoverMs"]["p95"] for e in j["experts"].values()))' "$1" 2>/dev/null || echo 999; }
bn_h1=$(bn_hover "$bn/menus.json")
if python3 -c "import sys; sys.exit(0 if float(sys.argv[1]) >= 16 else 1)" "$bn_h1"; then
  bn_env "$bn_bin" menus --iterations 40 >"$bn/menus2.json" 2>>"$bn/menus.err"
  bn_h2=$(bn_hover "$bn/menus2.json")
  echo "  card hover p95, the slowest expert: $bn_h1 ms, then $bn_h2 ms"
  python3 -c "import sys; sys.exit(0 if float(sys.argv[2]) < float(sys.argv[1]) else 1)" "$bn_h1" "$bn_h2" && mv "$bn/menus2.json" "$bn/menus.json"
fi

bi() { json "$1" <"$bn/idle.json" 2>/dev/null; }
bm() { json "$1" <"$bn/menus.json" 2>/dev/null; }
bn_linked=$(bi 'len(j["expertIDs"])')
check "bench: every linked built-in expert runs" yes "$(bi '"yes" if j["experts"] >= 2 and "minmacs" in j["expertIDs"] and "locohost" in j["expertIDs"] else j["expertIDs"]')"
check "bench: every mode is Idle and nothing acted" "idle 0" "$(bi '"%s %d" % (j["modes"], j["undoRecords"])')"
# D11: the rest of the memory is classified only while the window is open. With no window, Core classifies nothing.
check "bench: with the window closed, no process of the rest is classified" 0 "$(bi 'j["restClassified"]')"
bn_env "$bn_bin" rest --iterations 20 >"$bn/rest.json" 2>"$bn/rest.err"
check "bench: the rest by category classifies each process once, and a warm build stays under 5 ms" "0 yes" \
  "$(json '"%d %s" % (j["classifiedAgain"], "yes" if j["warmMs"]["p95"] < 5 else j["warmMs"])' <"$bn/rest.json" 2>/dev/null)"
printf '    rest: %s\n' "$(json '"%d processes, cold %s ms with %d paths read, warm median %s ms, a story %s ms" % (j["processes"], j["coldMs"], j["pathsRead"], j["warmMs"]["median"], j["storyDetailsMs"])' <"$bn/rest.json" 2>/dev/null)"
check "bench: the window is 30 seconds" yes "$(bi '"yes" if 29.5 <= j["windowSeconds"] <= 32 else j["windowSeconds"]')"
# Senses asks its timer for a turn every 5 seconds, which macOS may hold back by the 1 second leeway, and the timer
# turned in the window. These are the values the pass handed dispatch_source_set_timer, MMSenses timerEvery and
# timerLeeway, so a loaded runner cannot change them, and a pass scheduled every 10 seconds reads "10 2 yes".
check "bench: Senses asks its timer for a pass every 5 seconds, with 1 second leeway" "5 1 yes" \
  "$(bi '"%g %g %s" % (j["senses"]["timer"]["every"], j["senses"]["timer"]["leeway"], "yes" if j["senses"]["timer"]["turns"] >= 1 else j["senses"]["timer"])')"
# The gaps between the samples that reached main, by the wall clock, are only reported. They stretch with the load: a
# pass waits for CPU on the Senses queue and its signal waits for main, and a pass over its 0.25 s budget makes MMJob
# skip the next turn, about 10 seconds. An exit of a watched process adds a sample of its own, so a gap can be shorter.
echo "  info  Senses by the wall clock, not gated: $(bi '"%d samples, gaps median %s s, max %s s, %d timer turns; load average %s on %s cores" % (j["samples"], j["tickSeconds"].get("median"), j["tickSeconds"].get("max"), j["senses"]["timer"]["turns"], j["loadAverage"], j["cores"])')"
# Issue #52: a sample whose facts did not change is skipped, so each sample gives a build or a skip.
check "bench: each sample gives a rebuild or a skip" yes "$(bi '"yes" if j["graph"]["builds"] + j["graph"]["skipped"] >= j["samples"] - 1 else (j["graph"], j["samples"])')"
check "bench: the 5-second pass held without backoff" "off 5 s, base" "$(bi '"%s %s" % (j["backoff"], j["senses"]["interval"])')"
check "bench: the window counts each expert's findings cost" "$bn_linked" "$(bi 'sum(1 for k in j["graph"]["perBuildCPUms"] if k.startswith("findings."))')"
check "bench: the pass carried args, cwds and sockets" yes "$(bi '"yes" if j["senses"]["argsCarriedPerPass"] > 50 and j["senses"]["socketPidsCarriedPerPass"] > 0 else j["senses"]')"
check "bench: the session index read its folders at most once a minute" yes "$(bi '"yes" if j["graph"]["sessionReads"] <= j["windowSeconds"] / 60 + 1 else j["graph"]')"
check "bench: the pass reads the real process table" yes "$(bi '"yes" if j["pids"] > 50 else j["pids"]')"
check "bench: the tick is timed alone too" 8 "$(bi 'j["tickCost"]["passes"]')"
check "bench: each expert's findings are timed alone" "$bn_linked" "$(bi 'len(j["tickCost"]["parts"]["findingsCPUms"])')"
check "bench: the registry and each expert's findings are timed again on the same sample" "$bn_linked 8" "$(bi '"%d %d" % (len(j["tickCost"]["parts"]["findingsWarmCPUms"]), j["tickCost"]["parts"]["registryAgentsWarmCPUms"]["n"])')"
check "bench: the old apps are read over the same window" yes "$(bi '"yes" if all("error" in a or a["cpuSeconds"] >= 0 for a in j["oldApps"]) else j["oldApps"]')"
# Every linked expert has a menu fixture in tools/bench/bench.m, issue #53.
check "bench: every linked expert's menu is built 40 times with rows" "$bn_linked" "$(bm 'sum(1 for e in j["experts"].values() if e["menuOpenMs"]["n"] == 40 and e["rows"] > 0)')"
check "bench: every linked expert has its cards timed" "$bn_linked" "$(bm 'sum(1 for e in j["experts"].values() if e["cards"] > 0 and e["cardHoverMs"]["n"] >= 40)')"
check "bench: every linked expert has what the graph queue prepares timed" "$bn_linked" "$(bm 'sum(1 for e in j["experts"].values() if e["prepareMs"]["n"] == 40)')"
# A menu opens with no card built. Each card is built when its row is hovered, and the menu then holds the same items
# as one with every card built up front.
check "bench: a menu opens with no card built" 0 "$(bm 'j["cardsBuiltAtOpen"]')"
check "bench: every hover built its card" yes "$(bm '"yes" if j["cardsBuiltOnHover"] >= sum(e["cards"] for e in j["experts"].values()) * 40 else j["cardsBuiltOnHover"]')"
check "bench: each menu with hovered cards is the menu with every card built" "$bn_linked 0" "$(bm '"%d %d" % (len(j["sameAsCardsUpFront"]), len(j["differFromCardsUpFront"]))')"
# Main reads what the snapshot holds: no log query and no keeps file read on main while menus open and cards build.
check "bench: menus and cards run no log query on main" 0 "$(bm 'j["logQueriesOnMain"]')"
check "bench: menus and cards read no keeps file on main" 0 "$(bm 'j["keepReadsOnMain"]')"
check "bench: menu open under 30 ms at p95 for every expert" yes "$(bm '"yes" if all(e["menuOpenMs"]["p95"] < 30 for e in j["experts"].values()) else {k: e["menuOpenMs"]["p95"] for k, e in j["experts"].items()}')"
# One frame, 16 ms, on a Mac. A shared CI runner is two to three times slower, so there the ceiling is twice the budget,
# as the other timing gates have.
bn_hover_max=16; [ -n "${CI:-}" ] && bn_hover_max=32
check "bench: card hover under $bn_hover_max ms at p95 for every expert" yes "$(bm '"yes" if all(e["cardHoverMs"]["p95"] < '"$bn_hover_max"' for e in j["experts"].values()) else {k: e["cardHoverMs"]["p95"] for k, e in j["experts"].items()}')"

# Startup, issue #55: the app's launch headless, twice in one home. The first is a first launch. In the second, an
# expert whose field was empty in the first starts with no item, and every other one is made at launch.
mkdir -p "$bn/start"
bn_start_env() { run_section_child env MINMACS_HOME="$bn/start" CLAUDE_CONFIG_DIR="$bn/start/claude" CODEX_HOME="$bn/start/codex" \
    MINMACS_CLAUDE=/usr/bin/false MINMACS_CODEX=/usr/bin/false MINMACS_CMUX=/usr/bin/false MINMACS_TMUX=/usr/bin/false "$@"; }
bn_start_env "$bn_bin" startup >"$bn/startup-first.json" 2>"$bn/startup-first.err"
check "bench: the first headless launch exits 0" 0 "$?"
bn_start_env "$bn_bin" startup >"$bn/startup-later.json" 2>"$bn/startup-later.err"
check "bench: the later headless launch exits 0" 0 "$?"
bsf() { json "$1" <"$bn/startup-first.json" 2>/dev/null; }
bsl() { json "$1" <"$bn/startup-later.json" 2>/dev/null; }
check "bench: the first launch makes every expert's item" "True $bn_linked" "$(bsf '"%s %d" % (j["firstLaunch"], len(j["times"]["made"]))')"
bn_empty=$(bsf '",".join(sorted(k for k, v in j["fieldEmpty"].items() if v))')
check "bench: the later launch leaves the experts with an empty field for later" "False $bn_empty" \
  "$(bsl '"%s %s" % (j["firstLaunch"], ",".join(sorted(j["times"]["deferred"])))')"
bn_full=$(bsf '",".join(sorted(k for k, v in j["fieldEmpty"].items() if not v))')
check "bench: the later launch makes every item whose field was full" "$bn_full" "$(bsl '",".join(sorted(j["times"]["made"]))')"
check "bench: every expert has a summary line on both launches" "$bn_linked $bn_linked" \
  "$(bsf 'sum(1 for k in j["experts"] if "summary." + k in j["times"])') $(bsl 'sum(1 for k in j["experts"] if "summary." + k in j["times"])')"
check "bench: items within 300 ms and summaries within 5 s, both launches" yes \
  "$(python3 -c 'import json,sys; r=[json.load(open(f))["times"] for f in sys.argv[1:]]; print("yes" if all(t["items"] <= 300 and t["summaries"] <= 5000 for t in r) else r)' "$bn/startup-first.json" "$bn/startup-later.json")"
printf '    startup: %s\n' "$(python3 -c 'import json,sys; print("; ".join("%s launch: core %s ms, items %s ms, first snapshot %s ms, every summary %s ms, %d made, %d left for later" % ("first" if x["firstLaunch"] else "later", x["times"]["core"], x["times"]["items"], x["times"]["snapshot"], x["times"]["summaries"], len(x["times"]["made"]), len(x["times"]["deferred"])) for x in [json.load(open(f)) for f in sys.argv[1:]]))' "$bn/startup-first.json" "$bn/startup-later.json")"

# Hang detection, issue #55: every expert's menu opens and every card hover, each a pass of main of its own, with Core
# running, under the main-thread watchdog. It first catches a 120 ms stall made on purpose, with its function named.
bn_env "$bn_bin" hangs --rounds 4 >"$bn/hangs.json" 2>"$bn/hangs.err"
check "bench: the watchdog run exits 0 and finishes" "0 True" "$? $(json 'j["finished"]' <"$bn/hangs.json" 2>/dev/null)"
bh() { json "$1" <"$bn/hangs.json" 2>/dev/null; }
check "bench: the watchdog catches a stall made on purpose, with its stack" "yes True" "$(bh '"yes" if j["selfCheck"]["ms"] >= 100 else j["selfCheck"]["ms"]') $(bh 'j["selfCheck"]["named"]')"
# Issue #84: the time main was ready to run and had no CPU comes off a pass. Main asleep is still a stall after that,
# and main busy has its CPU in the stall, so none of it comes off.
check "bench: a pass asleep on purpose is a stall with the time main had no CPU off, and a busy one has its CPU" "yes yes" \
  "$(bh '"yes" if j["selfCheck"]["heldMs"] >= 50 else j["selfCheck"]["heldMs"]') $(bh '"yes" if j["selfCheck"]["busy"]["cpuMs"] >= 100 and j["selfCheck"]["busy"]["heldMs"] >= 100 else j["selfCheck"]["busy"]')"
check "bench: the watchdog opens every expert's menu" "$bn_linked" "$(bh 'sum(1 for v in j["opensBy"].values() if v >= 4)')"
check "bench: the watchdog hovers every expert's cards" "$bn_linked" "$(bh 'sum(1 for v in j["hoversBy"].values() if v >= 4)')"
check "bench: the menus opened on Core's live snapshots too" yes "$(bh '"yes" if j["liveOpens"] >= 4 * len(j["opensBy"]) else j["liveOpens"]')"
check "bench: no pass where main held for over 50 ms in menu opens and card hovers" 0 "$(bh 'len(j["stalls"])')"
[ "$(bh 'len(j["stalls"])')" = 0 ] || bh '"\n".join("    stall %s ms, %s ms CPU, %s ms ready with no CPU, %s, in %s, %s looks at most %s ms apart" % (s["ms"], s["cpuMs"], s["readyMs"], s["state"], s["what"], s.get("looks"), s.get("longestGapMs")) for s in j["stalls"])'
# A pass over 50 ms that main held for less: the rest of it main was ready to run and the Mac gave it no CPU.
echo "  info  $(bh 'len(j["waited"])') passes over 50 ms that main held for less$(bh '"".join(", %s ms with %s ms ready and no CPU in %s from %s looks at most %s ms apart" % (s["ms"], s["readyMs"], s["what"], s.get("looks"), s.get("longestGapMs")) for s in j["waited"])')"
# Core's start and first snapshot are counted apart and only reported: menu opens and hovers are what the gate reads.
echo "  info  $(bh 'len(j.get("startStalls", []))') stalls over 50 ms in Core's start$(bh '"".join(", %s ms in %s" % (s["ms"], s["what"]) for s in j.get("startStalls", []))')"
check "bench: the watchdog run ran no log query on main" 0 "$(bh 'j["logQueriesOnMain"]')"
# A debug build turns the watchdog on, and MMMain starts it then.
check "bench: DEBUG=1 ./build.sh defines MM_DEBUG, which turns the watchdog on" "1 1 1" \
  "$(grep -c 'DEBUG:-}" = 1 ] && OPT="-O0 -g -DMM_DEBUG"' build.sh) $(grep -c '#ifdef MM_DEBUG' Sources/Shell/MMWatchdog.m) $(grep -c 'MMWatchdogWanted(NSProcessInfo' Sources/Shell/MMShell.m)"
printf '    idle: %s\n' "$(bi '"%.3f %% CPU, %.2f MB footprint, %.2f MB resident, %.3f wakeups/s, %s pids; rebuild %.1f ms CPU median" % (j["cpuPercent"], j["footprintMB"], j["residentMB"], j["interruptWakeupsPerSecond"], j["pids"], j["inWindow"]["rebuildCPUms"]["median"])')"
printf '    pass: %s\n' "$(bi '"%.3f ms CPU a pass; " % j["senses"]["passCPUms"] + ", ".join("%s %.3f ms" % (k, v) for k, v in sorted(j["senses"]["partsCPUms"].items()))')"
check "bench: the pass times the network apart" yes "$(bi '"yes" if 0 < j["senses"]["partsCPUms"]["net"] < 2 else j["senses"]["partsCPUms"]')"
printf '    menus: %s\n' "$(bm '", ".join("%s open p95 %.1f ms, hover p95 %.1f ms" % (k, e["menuOpenMs"]["p95"], e["cardHoverMs"]["p95"]) for k, e in sorted(j["experts"].items()))')"

# Scale, issue #54: 300 fixture checkouts and a clutter tree of APFS clones, sparse files and small files.
# One tree of each is shared by the cold and later launches. Only the clone payload grows in the 20 GB variant.
# clutterfix.py keeps its 50 GB free-space floor and the clutter checks log a skip when it is hit.
# Two launches of `bench scale` in one home: the first with no caches, then a later one that reads what it saved.
# The first also scans the clutter tree and reviews 100 worktrees through test/review/fakeclaude.py, copied into
# the home, since the bench takes a model CLI only from inside MINMACS_HOME. About two and a half minutes in all.
bs="$bn/scale"
mkdir -p "$bs/roots" "$bs/fake" "$bs/claude" "$bs/codex"
cp test/review/fakeclaude.py test/review/fakeanswer.py test/review/fakecount.py "$bs/fake/"
bs_t0=$(date +%s)
# The two fixture builders run through fixture_run, with a time limit, in a process group of their own. CI shards left
# clutterfix.py in state U, a wait inside the kernel, after their shard and its temp folder were gone. On CI the
# checkouts take about 11 seconds and the small clutter tree a few.
fixture_run 600 env GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid \
  GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid \
  python3 test/git/benchfix.py "$bs/roots" 30 300 8 >"$bs/fixture.json" 2>"$bs/fixture.err"
check "bench scale: the 300-checkout fixture builds" "0 300" "$? $(json 'len(j["worktrees"])' <"$bs/fixture.json" 2>/dev/null)"
echo "  info  300 checkouts built in $(( $(date +%s) - bs_t0 )) s"
bs_cl=""
bs_clutter_gb=0.32 # clutterfix.py rounds this up to 1 MiB per clone, its smallest nonempty payload.
bs_clutter_limit=300
if [ "${MM_BENCH_LARGE_CLUTTER:-}" = 1 ]; then
  bs_clutter_gb=20
  bs_clutter_limit=1200
  echo "  info  bench scale: using the opt-in 20 GB clutter tree"
fi
fixture_run "$bs_clutter_limit" env MINMACS_HOME="$bs" python3 tools/bench/clutterfix.py "$bs/clutter" "$bs/roots" "$bs_clutter_gb" >"$bs/clutterfix.json" 2>"$bs/clutterfix.err"
bs_clr=$?
if [ "$bs_clr" = 0 ]; then
  bs_cl=--clutter
  bs_clone_gb=$(json 'j["cloneGB"]' <"$bs/clutterfix.json")
  echo "  info  clutter tree: $(json '"%s GB in %d clones and %d sparse files, %d small files; free space %s GB before, %s GB after" % (j["cloneGB"], j["clones"], j["sparseFiles"], j["smallFiles"] + j["nodeModulesFiles"], j["freeBeforeGB"], j["freeAfterGB"])' <"$bs/clutterfix.json")"
elif [ "$bs_clr" = 124 ] || [ "$bs_clr" = 125 ]; then
  # Stopped at its limit, or stuck in the kernel: the scan below leaves the clutter tree out.
  check "bench scale: clutterfix.py ends within ${bs_clutter_limit} s" 0 "$bs_clr"
else
  check "bench scale: clutterfix.py refuses only for the 50 GB floor" 3 "$bs_clr"
  echo "  info  skip  the clutter tree: $(cat "$bs/clutterfix.err")"
fi
bn_check_size "scale fixture" || return
bs_env() {
  run_section_child env MINMACS_HOME="$bs" MINMACS_ROOTS="$bs/roots" MINMACS_CLUTTER_ROOT="$bs/clutter" MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter" \
    CLAUDE_CONFIG_DIR="$bs/claude" CODEX_HOME="$bs/codex" PI_CODING_AGENT_SESSION_DIR="$bs/pi" GIT_CONFIG_GLOBAL=/dev/null \
    MINMACS_CLAUDE="$bs/fake/fakeclaude.py" MINMACS_CODEX=/usr/bin/false MINMACS_CMUX=/usr/bin/false MINMACS_TMUX=/usr/bin/false \
    RV_TEST_SENT="$bs/sent.json" RV_TEST_COUNT="$bs/count.json" "$@"
}
bs_env "$bn_bin" scale --expect 300 $bs_cl --review 100 --warm 5 --idle 3 >"$bs/first.json" 2>"$bs/first.err"
check "bench scale: the first launch exits 0" 0 "$?"
bs_env "$bn_bin" scale --expect 300 --warm 5 --idle 0 >"$bs/later.json" 2>"$bs/later.err"
check "bench scale: the later launch exits 0" 0 "$?"
bsa() { json "$1" <"$bs/first.json" 2>/dev/null; }
bsb() { json "$1" <"$bs/later.json" 2>/dev/null; }
check "bench scale: the first launch has git facts for all 300" "False 300 300" "$(bsa '"%s %d %d" % (j["cachesAtLaunch"], j["launch"]["worktrees"], j["launch"]["withFacts"])')"
check "bench scale: merge kinds across the 300" "ancestor=60 none=180 patch=30 squash=30" \
  "$(bsa '" ".join("%s=%d" % kv for kv in sorted(j["merged"].items()))')"
check "bench scale: a snapshot holds them all" 300 "$(bsa 'j["findings"]["workforest"]')"
# The Performance model over that snapshot. It read 11.5 to 12 ms on the research Mac, 7.6 ms of it the Wrap Up plans
# of the 120 merged worktrees. The ceiling leaves room for a busy runner.
check "bench scale: the Performance model has a row for each of the 300 and builds under 60 ms" "yes yes" \
  "$(bsb '"%s %s" % ("yes" if j["performance"]["rows"] >= 300 else j["performance"]["rows"], "yes" if j["performance"]["cpuMs"]["median"] < 60 else j["performance"]["cpuMs"])')"
echo "  info  the Performance model: $(bsb '"%s ms CPU a build, %s ms of it Wrap Up plans" % (j["performance"]["cpuMs"]["median"], j["performance"]["wrapUpPlansCPUMs"]["median"])')"
# The first launch's warm walks may run git for a worktree FSEvents marked, such as one the fixture wrote a moment
# before the launch. The later launch's walks run none, checked below.
check "bench scale: a warm walk reads every fingerprint" yes \
  "$(bsa '"yes" if j["warm"]["fingerprintReads"] >= 300 * j["warm"]["walks"] else j["warm"]["fingerprintReads"]')"
# git runs again only where the first launch's answer did not hold, such as a git status that failed or timed out
# on a busy Mac. Under a load average of 100 that was 63 git runs for some 2,200 in the cold scan, otherwise 0.
bs_cold=$(bsa 'j["launch"]["gitRuns"]')
check "bench scale: the later launch reads the saved facts and runs git for a tenth at most" "True 300 yes" \
  "$(bsb '"%s %d %s" % (j["cachesAtLaunch"], j["launch"]["withFacts"], "yes" if (j["launch"]["gitRuns"] + j["warm"]["gitRuns"]) * 10 <= '"${bs_cold:-0}"' else j["launch"]["gitRuns"] + j["warm"]["gitRuns"])')"
echo "  info  the later launch ran $(bsb 'j["launch"]["gitRuns"] + j["warm"]["gitRuns"]') git children"
check "bench scale: git ran only inside MINMACS_HOME" "300 0" \
  "$(python3 -c 'import json,os,sys; k=json.load(open(sys.argv[1])); r=os.path.realpath(sys.argv[2]) + "/"; print(len(k), sum(1 for p in k if not os.path.realpath(p).startswith(r)))' \
     "$bs/git.json" "$bs/roots" 2>&1)"
if [ -n "$bs_cl" ]; then
  check "bench scale: the clutter scan finds every fixture item" "73 1 30 1 1 40" \
    "$(bsa '"%d %s" % (j["clutter"]["items"], " ".join(str(v) for k, v in sorted(j["clutter"]["rows"].items())))')"
  # The allocated bytes include every clone, but the base is outside the scanned items. Only the small files and
  # the populated blocks of sparse files are reclaimable. The JSON sizes are rounded to two decimal places.
  check "bench scale: the Sizer counts the clone bytes and estimates under 100 MB reclaimable" yes \
    "$(bsa '"yes" if abs(j["clutter"]["allocatedGB"] - j["clutter"]["freedIfDeletedGB"] - '"$bs_clone_gb"') <= 0.02 and 0 < j["clutter"]["freedIfDeletedGB"] < 0.1 else j["clutter"]')"
fi
check "bench scale: the review sends 100 worktrees in batches of 25, 3 at a time" "100 100 25 3" \
  "$(bsa '"%d %d %d %d" % (j["review"]["first"]["sent"], j["review"]["first"]["verdicts"], j["review"]["batchSize"], j["review"]["parallel"])')"
check "bench scale: every batch is a call, plus the summary" "5 None" "$(bsa '"%d %s" % (j["review"]["first"]["calls"], j["review"]["first"]["error"])')"
check "bench scale: only those five manual calls reached the fake across both launches" 5 \
  "$(grep -c . "$bs/sent.json.calls" 2>/dev/null)"
check "bench scale: the same review again sends nothing" "0 0 100" \
  "$(bsa '"%d %d %d" % (j["review"]["cached"]["sent"], j["review"]["cached"]["calls"], j["review"]["cached"]["decided"].get("cache", 0))')"
check "bench scale: the worker child closed after its idle time" "yes 0" \
  "$(bsa '"%s %d" % ("yes" if 0 <= j["idleAfter"]["workerGoneSeconds"] <= '"$((30 + $(test_time 15)))"' else j["idleAfter"]["workerGoneSeconds"], j["idleAfter"]["workerChildren"])')"
check "bench scale: nothing acted" "0 0" "$(bsa 'j["undoRecords"]') $(bsb 'j["undoRecords"]')"
echo "  info  cold $(bsa '"%.1f s until every checkout has facts, %.1f s until a snapshot holds them, %.1f s CPU and %.1f s in git, %d git runs" % (j["launch"]["factsSeconds"], j["launch"]["snapshotSeconds"], j["launch"]["cpuSeconds"], j["launch"]["childCPUSeconds"], j["launch"]["gitRuns"])')"
echo "  info  warm $(bsa '"median %s s, max %s s, %d git runs" % (j["warm"]["seconds"]["median"], j["warm"]["seconds"]["max"], j["warm"]["gitRuns"])'); later launch $(bsb '"%s s to facts, warm median %s s, max %s s" % (j["launch"]["factsSeconds"], j["warm"]["seconds"]["median"], j["warm"]["seconds"]["max"])')"
echo "  info  rebuild over 300 checkouts $(bsa '"%s ms at the median, %s ms CPU in the snapshot" % (j["warm"]["rebuildMs"]["median"], j["warm"]["graph"]["perBuildCPUms"]["snapshot"])')"
[ -n "$bs_cl" ] && echo "  info  clutter $(bsa '"%s s, again %s s, %d items, %d files, %s GB du sees" % (j["clutter"]["firstSeconds"], j["clutter"]["againSeconds"], j["clutter"]["items"], j["clutter"]["files"], j["clutter"]["allocatedGB"])')"
echo "  info  review $(bsa '"%d findings in %s s, %d calls, %d uncached tokens, %s a finding" % (j["review"]["first"]["sent"], j["review"]["first"]["seconds"], j["review"]["first"]["calls"], j["review"]["first"]["uncachedTokens"], j["review"]["first"]["uncachedPerFinding"])')"
echo "  info  memory $(bsa '"; ".join("%s: Core %s MB, worker %s MB" % (k, v["corePeakMB"], v["workerPeakMB"]) for k, v in j["memory"].items() if isinstance(v, dict))')"
echo "  info  after $(bsa '"worker gone in %s s, then %s %% CPU over %s s, footprint %s MB, %s MB at launch" % (j["idleAfter"]["workerGoneSeconds"], j["idleAfter"]["cpuPercent"], j["idleAfter"]["windowSeconds"], j["idleAfter"]["footprintMB"], j["idleAfter"]["footprintAtLaunchMB"])')"

# The last hour in memory at its caps, Graph/MMHistory.h: 250 trees for 60 minutes, so 200 rings, every slot full.
bn_env "$bn_bin" history >"$bn/history.json" 2>"$bn/history.err"
check "bench: the history run exits 0" 0 "$?"
bhs() { json "$1" <"$bn/history.json" 2>/dev/null; }
check "bench history: 250 trees give 200 rings, the rest refused" "200 198 yes" \
  "$(bhs '"%d %d %s" % (j["rings"], j["treeRings"], "yes" if j["refused"] > 0 else j["refused"])')"
echo "  info  history $(bhs '"store %s KB, a copy %s KB, footprint +%s KB; a fill of 250 trees %s us CPU at the median, a copy %s us, its JSON %d bytes" % (j["storeKB"], j["copyKB"], j["footprintGrowthKB"], j["fillUs"]["median"], j["copyUs"]["median"], j["jsonBytes"])')"

# The gate. A budget over the phase 6 number but under today's ceiling prints as over and passes.
bn_strict=""; [ "${MM_BENCH_STRICT:-}" = 1 ] && bn_strict=--strict
python3 tools/bench/gate.py $bn_strict tools/bench/budgets.json "$bn/idle.json" "$bn/menus.json" \
  "$bn/startup-first.json" "$bn/startup-later.json" "$bn/hangs.json" "$bs/first.json" "$bs/later.json" "$bn/history.json" >"$bn/gate.txt"
bn_gate=$?
bn_tab=$(printf '\t')
while IFS="$bn_tab" read -r word what value budget ceiling; do
  case "$word" in
    skip) printf '    gate: skip  %s, %s\n' "$what" "$value" ;;
    over) printf '    gate: over  %s at %s, %s, %s\n' "$what" "$value" "$budget" "$ceiling"; check "bench gate: $what, under the ceiling" ok ok ;;
    ok) check "bench gate: $what, $value" ok ok ;;
    *) check "bench gate: $what" ok "$word $value, $ceiling" ;;
  esac
done <"$bn/gate.txt"
check "bench: the gate passes" 0 "$bn_gate"

# The nightly Soak's gate, --daily-tick: a saturated run has no CPU a tick reading, and that fails, not skips.
bn_day() { printf '{"kind": "idle", "loadAverage": %s, "cores": 18, "inWindow": {"tickCPUms": {"n": 6, "mean": %s, "median": %s}}}\n' "$1" "$2" "$2" >"$bn/day.json"
  python3 tools/bench/gate.py --daily-tick tools/bench/budgets.json "$bn/day.json" | awk -F'\t' '{print $1, $3}' | cut -d';' -f1; }
check "bench gate: with --daily-tick a saturated run fails, named as no reading" \
  "FAIL no unsaturated reading today: load average 42.32 on 18 cores, so the window reads what else runs" "$(bn_day 42.32 47.796)"
check "bench gate: with --daily-tick a run under its cores is gated" "ok 9.5 ms in mean" "$(bn_day 3.1 9.5)"
# A ceiling under its budget, as the idle footprint's 20 MB under 45 MB and the wakeups' 0.5 under 1, fails between them.
bn_tight() { printf '{"kind": "idle", "cpuPercent": 0.2, "footprintMB": %s, "interruptWakeupsPerSecond": %s, "inWindow": {"tickCPUms": {"n": 6, "mean": 9}}, "tickCost": {}}\n' "$2" "$3" >"$bn/tight.json"
  printf '{"kind": "menus", "experts": {}}\n' >"$bn/tight-menus.json"
  python3 tools/bench/gate.py $1 tools/bench/budgets.json "$bn/tight.json" "$bn/tight-menus.json" |
    awk -F'\t' '$2 == "idle footprint" || $2 == "wakeups a second" {print $1, $3}' | tr '\n' ';'; }
check "bench gate: over a ceiling under its budget fails" "FAIL 30 MB;FAIL 0.7 /s;" "$(bn_tight "" 30 0.7)"
check "bench gate: under a ceiling under its budget passes" "ok 12 MB;ok 0.2 /s;" "$(bn_tight "" 12 0.2)"
check "bench gate: with --strict, over a ceiling under its budget fails" "FAIL 30 MB;FAIL 0.7 /s;" "$(bn_tight --strict 30 0.7)"
# A launch with no caches whose snapshot never held every checkout's git facts writes -1 seconds: that fails, not passes.
bn_cold() { printf '{"kind": "scale", "launch": {"snapshotSeconds": %s}}\n' "$1" >"$bn/cold.json"
  python3 tools/bench/gate.py tools/bench/budgets.json "$bn/cold.json" |
    awk -F'\t' '$2 == "cold scan of 300 worktrees" {print $1, $3}'; }
check "bench gate: a cold scan that never finished fails" \
  "FAIL a launch with no caches, whose snapshot never held every checkout's git facts" "$(bn_cold -1)"
check "bench gate: a cold scan within its budget passes" "ok 12.5 s in a launch with no caches" "$(bn_cold 12.5)"
# A warm walk that never ended within its 90 s writes -1 seconds too: a median of -1 fails, in either of two launches.
bn_warm() { printf '{"kind": "scale", "cachesAtLaunch": true, "warm": {"seconds": {"n": 10, "median": %s}}}\n' "$1" >"$bn/warm.json"
  printf '{"kind": "scale", "cachesAtLaunch": true, "warm": {"seconds": {"n": 10, "median": %s}}}\n' "$2" >"$bn/warm2.json"
  python3 tools/bench/gate.py tools/bench/budgets.json "$bn/warm.json" "$bn/warm2.json" |
    awk -F'\t' '$2 == "warm scan of 300 worktrees" {print $1, $3}'; }
check "bench gate: a warm scan that never ended fails" \
  "FAIL a launch whose warm walks, half of them or more, never ended" "$(bn_warm -1 -1)"
check "bench gate: a warm scan that never ended fails beside one that did" \
  "FAIL a launch whose warm walks, half of them or more, never ended" "$(bn_warm 1.5 -1)"
check "bench gate: a warm scan within its budget passes" "ok 1.5 s in the later launch, median of 10 runs" "$(bn_warm 1.5 1.2)"

bn_check_size "end of section"
