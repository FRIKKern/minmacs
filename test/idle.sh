# The idle cost of the 5-second tick, issue #52. Sourced by test.sh after core.
# test/idle/idletool.m links all of Sources/Core with -DMM_TESTS. Its fixtures are a Python listener on a port it
# picks, a shell that execs a copy of sleep with a name unique to this run, a sleep child of the tool itself, and
# session folders inside $MINMACS_HOME. Each pid the section starts goes into procs, so cleanup stops it.

id_dir="$MINMACS_HOME/idle"
mkdir -p "$id_dir"
id_tool="$id_dir/idletool"
clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -arch arm64 -arch x86_64 -ISources -DMM_TESTS \
  -Wall -Wextra -Wno-unused-parameter -Werror \
  $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/idle/idletool.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$id_tool" >"$id_dir/clang.log" 2>&1
id_r=$?
check "idle: the tool builds with MM_TESTS and no warnings" 0 "$id_r"
[ "$id_r" = 0 ] || tail -20 "$id_dir/clang.log"
it() { "$id_tool" "$@" 2>"$id_dir/err.txt"; }

# A process with the same pid, start time and name keeps its args, cwd and sockets. A connection makes it run,
# and its sockets are read again.
id_fx="$id_dir/fixture"; mkdir -p "$id_fx"
id_fx_real=$(cd "$id_fx" && pwd -P); testpath "$id_fx_real"
(cd "$id_fx" && exec python3 "$ROOT/test/idle/server.py" "$id_fx/port") &
id_srv=$!
procs="$procs $id_srv"
for i in $(seq 1 50); do [ -f "$id_fx/port" ] && break; sleep 0.1; done
read -r id_port <"$id_fx/port"
sleep 0.5
id_out=$(it carry "$id_srv" "$id_port")
ij() { printf '%s' "$id_out" | json "$1"; }
check "idle: the fixture listens in the first pass" True "$(ij 'j["listenA"]')"
check "idle: a second pass keeps the same args" True "$(ij 'j["argsSame"]')"
check "idle: and the same cwd" True "$(ij 'j["cwdSame"]')"
check "idle: the second pass carried the args the first one read" 1 "$(ij 'j["argsCarried"]')"
check "idle: a process that used no CPU is marked unchanged" True "$(ij 'j["idleSecondPass"]')"
check "idle: its sockets were carried, and it still listens" "yes True" "$(ij '("yes" if j["socketsCarried"] > 0 else j["socketsCarried"]) + " " + str(j["listenB"])')"
check "idle: a connection to it is seen in the next pass" "True 1 True" "$(ij '"%s %d %s" % (j["connected"], j["establishedAfter"], j["ranAfter"])')"
check "idle: the pass parts add up to no more than the pass" True "$(ij 'j["partsSum"]')"

# An exec keeps the pid and start time and changes the name, so the args are read again.
# A copy of a system binary is killed at launch, so the fixture is a sleeper built here, under a name unique to this run.
id_copy="$id_dir/w4idle-sleep-$$"
printf '#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(c > 1 ? (unsigned)atoi(v[1]) : 60); return 0; }\n' >"$id_dir/sleeper.c"
clang -O1 -o "$id_copy" "$id_dir/sleeper.c" 2>>"$id_dir/clang.log"
sh -c 'while [ ! -f "$1" ]; do sleep 0.1; done; exec "$2" 60 w4idle-after' w4idle-sh "$id_dir/go" "$id_copy" &
id_sh=$!
procs="$procs $id_sh"
sleep 0.3
id_out=$(it exec "$id_sh" "$id_dir/go")
check "idle: before the exec the args are the shell's" True "$(ij '"w4idle-sh" in j["before"] or any("while" in a for a in j["before"])')"
check "idle: after the exec the args are read again" "$id_copy 60 w4idle-after" "$(ij '" ".join(j["after"])')"
check "idle: and the name changed, as p_comm keeps it" "$(printf '%s' "w4idle-sleep-$$" | cut -c1-16)" "$(ij 'j["nameAfter"]')"
kill "$id_sh" 2>/dev/null; wait "$id_sh" 2>/dev/null

# An exit is dropped from the last sample with no new pass.
id_out=$(it without)
check "idle: the exited child was in the sample and below the tool" "True True" "$(ij '"%s %s" % (j["seen"], j["wasChild"])')"
check "idle: the sample without it lacks it and its child link" "True True True" "$(ij '"%s %s %s" % (j["gone"], j["childGone"], j["selfKept"])')"
check "idle: it is the latest, with a new generation and the old time" "True True True" "$(ij '"%s %s %s" % (j["latest"], j["newGeneration"], j["sameTime"])')"
check "idle: it took no pass and kept the args read" "True True" "$(ij '"%s %s" % (j["noPass"], j["argsKept"])')"

# The pass backs off on battery and while the person is away, and comes back at once.
id_out=$(MINMACS_TICK=5 it pace)
check "idle: on power and here, the base interval" "5 base" "$(ij 'j["ac 0"]')"
check "idle: on battery, twice the base" "10 battery" "$(ij 'j["battery 0"]')"
check "idle: away 5 minutes, three times the base" "15 away" "$(ij 'j["ac 400"]')"
check "idle: both, six times the base" "30 battery, away" "$(ij 'j["battery 400"]')"
id_out=$(MINMACS_TICK=5 MINMACS_NO_BACKOFF=1 it pace)
check "idle: MINMACS_NO_BACKOFF keeps the base interval" "5 base" "$(ij 'j["battery 400"]')"
id_out=$(MINMACS_TICK=0.5 it cadence)
# The checks read what the pass asked its timer for, the values it handed dispatch_source_set_timer (MMSenses
# timerEvery and timerLeeway, a fifth of the interval as leeway), and that the timer turned twice. A loaded runner
# cannot change those, and a pass scheduled at twice the base reads "1 0.2 yes" here. The tool waits for the two turns
# instead of counting them in a fixed window: load only makes the wait longer, and the 15 s cap is reached only when
# the timer stopped turning, about 1 s at the base and 2 s on battery when it works. Two turns, not one, show that the
# timer repeats: a timer armed as a one-shot turns once and then never again. dispatch_source_set_timer clears a fire
# of the old timer that was still pending, so the turns on battery are all the re-armed timer's.
check "idle: the timer fires at the base interval" "0.5 0.1 yes" \
  "$(ij '"%g %g %s" % (j["baseTimer"]["every"], j["baseTimer"]["leeway"], "yes" if j["baseTimer"]["turns"] >= 2 else j["baseTimer"])')"
check "idle: on battery the timer slows to twice the base" "battery 1 0.2 yes" \
  "$(ij '"%s %g %g %s" % (j["reason"], j["batteryTimer"]["every"], j["batteryTimer"]["leeway"], "yes" if j["batteryTimer"]["turns"] >= 2 else j["batteryTimer"])')"
# The gaps between the samples that reached main, by the wall clock, are only reported. They stretch with the load: a
# pass waits for CPU on the Senses queue, its signal waits for main, and a pass over its budget makes MMJob skip the
# next turn. The first gap on battery spans the switch.
echo "  info  idle: the timer by the wall clock, not gated: base gaps $(ij 'j["base"]') s, $(ij 'j["baseTimer"]["turns"]') turns in $(ij 'j["baseTimer"]["seconds"]') s, battery gaps $(ij 'j["battery"]') s, $(ij 'j["batteryTimer"]["turns"]') turns in $(ij 'j["batteryTimer"]["seconds"]') s; load average $(sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}') on $(sysctl -n hw.ncpu 2>/dev/null) cores"

# A build whose facts did not change is skipped, and an expert whose inputs did not change hands back its findings.
id_out=$(it graph)
check "idle: the first build asks every expert" True "$(ij 'j["firstBuilt"]')"
check "idle: the same facts again build nothing" True "$(ij 'j["sameSkipped"]')"
check "idle: CPU inside its band builds nothing" True "$(ij 'j["bandSkipped"]')"
check "idle: one more process builds" True "$(ij 'j["changeBuilt"]')"
check "idle: and the expert with the same inputs is not asked" True "$(ij 'j["reused"]')"
check "idle: its last findings are in the snapshot" 1 "$(ij 'j["reusedFindings"]')"
check "idle: a build for any other reason asks every expert" True "$(ij 'j["forcedBuilt"]')"
check "idle: CPU that leaves its band builds" True "$(ij 'j["bandBuilt"]')"
check "idle: an exit builds, and the expert with the same inputs is not asked" "True True" "$(ij '"%s %s" % (j["exitBuilt"], j["exitReused"])')"
check "idle: the graph counts reuse and cost per expert" "True True" "$(ij '"%s %s" % (j["reusedCounted"], j["costsByExpert"])')"

# The experts' input digests: each input they read moves the digest, and the graph builds nothing when only a process
# outside every checkout moved, issue #52. The tool links every .m but main.m. Its listener is test/idle/server.py in a
# session of its own, which it stops itself.
id_dg="$id_dir/digest"; mkdir -p "$id_dg"
clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -arch "$(uname -m)" -ISources -DMM_TESTS -DMM_VERSION='"2.0.0"' \
  -Wall -Werror $(find Sources -name '*.m' ! -path 'Sources/main.m' | LC_ALL=C sort) test/idle/digesttool.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  -o "$id_dg/digesttool" >"$id_dg/clang.log" 2>&1
id_r=$?
check "idle: the digest tool builds with MM_TESTS and no warnings" 0 "$id_r"
[ "$id_r" = 0 ] || tail -20 "$id_dg/clang.log"
id_dgsleep="$id_dg/dg-sleep-$$"
clang -O1 -o "$id_dgsleep" "$id_dir/sleeper.c" 2>>"$id_dg/clang.log"
cp "$ROOT/test/window/gh" "$id_dg/gh"
id_out=$(PATH="$id_dg:$PATH" GH_TOKEN=fixture MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter" \
  "$id_dg/digesttool" "$id_dg/fx" "$id_dgsleep" "$ROOT/test/idle/server.py" 2>"$id_dg/err.txt")
check "idle: the catalog has a cache row and a tool row for the digest checks" True "$(ij 'j["kinds"]')"
check "idle: WorkForest explain shows a cached pull request for its HEAD" 7 "$(ij 'j["wf.pullHead"]')"
check "idle: a pending refresh exposes the old pull request in the cache" True "$(ij 'j["wf.pullRefreshPending"]')"
check "idle: WorkForest explain omits the old pull request while a new HEAD refreshes" False "$(ij 'j["wf.pullMoved"]')"
check "idle: WorkForest explain omits the cached pull request if its HEAD is unknown" False "$(ij 'j["wf.pullUnknown"]')"
check "idle: the same inputs give the same digests" "True True True True" "$(ij '"%s %s %s %s" % (j["nnSame"], j["wfSame"], j["nnQuiet"], j["wfQuiet"])')"
for id_k in scan index scanBuild git upstreamGone sessions sessionBack keep keepAgain mode watched growth dryRun agentAbove agentRuns; do
  check "idle: Noo-Noo's digest moves with $id_k" True "$(ij "j['nn.$id_k']")"
done
for id_k in index git sessions sessionWrote disk folder protect procIn procGone missing; do
  check "idle: WorkForest's digest moves with $id_k" True "$(ij "j['wf.$id_k']")"
done
check "idle: a disk walk that finds what the last one found moves WorkForest's digest not, issue #352" False "$(ij 'j["wf.diskSame"]')"
check "idle: a second process of a name in a checkout, or one outside, moves nothing" "False False" "$(ij '"%s %s" % (j["wf.twin"], j["wf.away"])')"
check "idle: Noo-Noo's digest holds for the index's new object of the same checkout, git in a checkout with no build folder, and a new HEAD" "False False False" "$(ij '"%s %s %s" % (j["nn.indexSame"], j["nn.gitNoBuild"], j["nn.gitHead"])')"
check "idle: a transcript write moves Noo-Noo's digest not, nor a session outside the checkouts WorkForest's" "False False" "$(ij '"%s %s" % (j["nn.sessionWrote"], j["wf.sessionAway"])')"
check "idle: MinMacs's and Insomnia's digests hold for the same input" "True True" "$(ij '"%s %s" % (j["mmSame"], j["inSame"])')"
for id_k in ports spared agentState newApp rules; do
  check "idle: MinMacs's digest moves with $id_k" True "$(ij "j['mm.$id_k']")"
done
check "idle: an app's memory, CPU and process count move MinMacs's digest not" False "$(ij 'j["mm.numbers"]')"
check "idle: while someone looks they do, an agent's too, and not once nobody does" "True True False" "$(ij '"%s %s %s" % (j["mm.numbersLooking"], j["mm.agentLooking"], j["mm.numbersClosed"])')"
check "idle: a grown transcript is parsed every minute, and every 15 seconds while someone looks" "60 15" "$(ij 'j["parseEvery"]')"
check "idle: Insomnia's digest moves when a worker stops working" True "$(ij 'j["in.working"]')"
check "idle: a serving host is found, holds Insomnia's digest from sample to sample, moves it when it comes and when it exits" "True True True True" \
  "$(ij '"%s %s %s %s" % (j["in.hostFound"], j["in.hostSame"], j["in.hostMoves"], j["in.hostGone"])')"
check "idle: a pass where only an unrelated process came builds nothing, and the snapshot stands" "True True" "$(ij '"%s %s" % (j["graphFirst"], j["graphUnrelated"])')"
check "idle: closed, an app's numbers alone build nothing; open, they build and the row shows them" "1 1 1" "$(ij 'j["graphNumbers"]')"
check "idle: a process that came in a checkout builds, and WorkForest names it" True "$(ij 'j["graphProcIn"]')"
check "idle: a build for another reason asks both again" True "$(ij 'j["graphForcedAsks"]')"
check "idle: a new listening server builds within one pass, and the snapshot has its socket" "1 1 1" "$(ij 'j["graphServer"]')"
check "idle: closed, a busy agent's own port moves LocoHost's digest not; open, it builds at every pass" "1 1 1 1" "$(ij 'j["lhAgentPort"]')"
[ "$(ij 'j["lhAgentPort"]')" = "1 1 1 1" ] || echo "    LocoHost places still pending: $(ij 'j.get("lhPending")')"
rm -f "$id_dgsleep"

# The session index reads its folders only after FSEvents names a change in them.
id_cl="$id_dir/claude"; id_pi="$id_dir/pi"
mkdir -p "$id_cl" "$id_pi"
id_out=$(CLAUDE_CONFIG_DIR="$id_cl" PI_CODING_AGENT_SESSION_DIR="$id_pi" it sessions "$id_cl")
check "idle: without the watch every refresh reads" 2 "$(ij 'j["unwatchedReads"]')"
check "idle: with the watch the first refresh reads" True "$(ij 'j["firstRead"]')"
check "idle: refreshes with no change read nothing" True "$(ij 'j["quietSkips"]')"
check "idle: a new transcript is noticed and read" "True True True" "$(ij '"%s %s %s" % (j["noted"], j["newFound"], j["readAfterChange"])')"
check "idle: a line added to a transcript moves its last activity" "True True" "$(ij '"%s %s" % (j["noted2"], j["lastActiveMoved"])')"
check "idle: a file outside the session folders asks for nothing" "0 True" "$(ij '"%d %s" % (j["otherNotes"], j["noReadWithoutChange"])')"
check "idle: refreshAll always reads" True "$(ij 'j["refreshAllReads"]')"
check "idle: a new status file is read, a rewrite of the same size again, and a transcript's read keeps it" "/w4idle/a /w4idle/b /w4idle/b" "$(ij 'j["statusCwds"]')"
check "idle: closed, a transcript's change waits for its read; once someone looks it is read; a status file at once" "True True True" "$(ij '"%s %s %s" % (j["closedWaits"], j["lookReads"], j["statusAtOnce"])')"
# A missing folder right under the home folder is never watched from the home folder, which would wake the app for
# every change there. The folder named here is never made; the tool only stats it.
id_out=$(CLAUDE_CONFIG_DIR="$id_cl" CODEX_HOME="$id_dir/codex" PI_CODING_AGENT_SESSION_DIR="$REAL_HOME/.w4idle-missing-$$/sessions" it homewatch "$id_cl")
check "idle: a missing folder under home is not watched from home" "False 1" "$(ij '"%s %d" % (j["fromHome"], j["unwatched"])')"
check "idle: the other folders are watched and stay quiet" "yes True" "$(ij '("yes" if j["roots"] >= 1 else j["roots"]) + " " + str(j["quietSkips"])')"

# App lookups are kept, and the log's stamp moves only on a write.
id_out=$(it apps)
check "idle: the app list is kept between calls" True "$(ij 'j["sameList"]')"
check "idle: the owning app and responsible pid are kept in a sample" "True True" "$(ij '"%s %s" % (j["sameOwner"], j["sameResponsible"])')"
check "idle: and carried to the next sample" "True True" "$(ij '"%s %s" % (j["responsibleCarried"], j["ownerCarried"])')"
id_out=$(it rules)
check "idle: an outside rules edit waits out the cache, then an action reads it" "False True False True" "$(ij '"%s %s %s %s" % (j["before"], j["wrote"], j["cached"], j["after"])')"
id_out=$(it stamp)
check "idle: the log's stamp moves on a write and holds after" "True True" "$(ij '"%s %s" % (j["moved"], j["steady"])')"
check "idle: a table's stamp holds over another table's write, moves on its own and holds after" "True True True" "$(ij '"%s %s %s" % (j["tableKept"], j["tableMoved"], j["tableSteady"])')"
check "idle: an expert's newest records read down its index are the whole table's grouping" True "$(ij 'j["expertRead"]')"

# Invariant 2: the experts read the graph. The new digests read facts only.
check "idle: no expert digest samples, scans or runs anything" 0 "$(sed -n '/inputDigestFrom:(MMFacts/,/^}/p' Sources/Experts/*/*.m | grep -cE 'sampleNow|MMRun|NSTask|refresh|sysctl|proc_pid')"

kill "$id_srv" 2>/dev/null; wait "$id_srv" 2>/dev/null
rm -f "$id_copy"
