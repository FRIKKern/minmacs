#!/usr/bin/env python3
"""The regression gate: reads results from tools/bench/bench and checks them against budgets.json.

Usage: gate.py [--strict] [--daily-tick] budgets.json result.json ...
--daily-tick gates only the whole process's CPU a tick, from the idle run alone, and fails a run on a saturated Mac
with the reading named as missing: the nightly Soak runs it, so a day with no such reading fails.
Each result is known by its kind: idle, menus, startup, hangs, scale or history. A budget whose input is not given is skipped.
A budget with no input reads the idle and menus runs. tools/bench/run.sh gives idle, menus, two startups, hangs and history.
tools/bench/scale.sh gives two scale runs, a launch with no caches and a later one, issue #54.
Prints one line per budget, tab separated: a word, the budget's what, the value, the phase 6 budget, the ceiling.
  ok     within the phase 6 budget
  over   over the phase 6 budget and within today's ceiling, which phase 6 tuning is to close
  FAIL   over the ceiling, or over the budget with --strict. A ceiling under the budget fails a value between the two
  skip   not measured, with the reason
Exits 1 on any FAIL.
"""
import json
import sys


def tick_alone(idle):
    """The tick timed alone in the same run: the medians of the Senses pass, the facts, the snapshot and the prepare
    step, each read with the thread's own CPU on one thread, or None when the run timed none."""
    t = idle.get("tickCost") or {}
    parts = [t.get(k, {}).get("median") for k in ("passCPUms", "factsCPUms", "snapshotCPUms", "prepareCPUms")]
    if not t.get("passes") or any(p is None for p in parts):
        return None
    return round(sum(parts), 3)


def tick_cpu(idle, daily=False):
    """The mean of the whole process's CPU from one sample to the next, issue #52, on a Mac that is not saturated.
    When the 1-minute load average as the window ended was over the cores, as on a shared CI runner with other jobs
    building, the window's tick reads what else runs: the graph queue's utility work waits and lands on efficiency
    cores, and one 30-second window holds about 6 ticks. The
    window's mean is skipped, with the reason and its numbers. The tick timed alone has its own budget, tickAloneCPUms,
    gated on every run, and the idle CPU budget still gates the whole process over the window. With daily, the
    nightly Soak's gate, that run has no reading, which fails."""
    w = idle["inWindow"]
    t = w.get("tickCPUms", {})
    load, cores = idle.get("loadAverage"), idle.get("cores")
    if load is not None and cores and load > cores:
        return (None, "%sload average %s on %d cores, so the window reads what else runs; it read a mean of %s ms, median %s ms" % (
            "no unsaturated reading today: " if daily else "skip:", load, cores, t.get("mean", "-"), t.get("median", "-")))
    if t.get("n"):
        return (t["mean"], "mean")
    return (round(w["passCPUms"]["median"] + w["rebuildCPUms"]["median"], 3), "")


def scale_values(scales):
    """Issue #54. The cold scan is the launch with no caches, from MMCoreStart until a snapshot holds every
    checkout's git facts. The warm scan is the full walk with every fingerprint read again: the median of the
    later launch's runs. The worker's peak is the highest of any phase of any run."""
    v = {}
    cold = [s for s in scales if not s.get("cachesAtLaunch")]
    if cold:
        got = [s.get("launch", {}).get("snapshotSeconds") for s in cold]
        # bench scale writes -1 when no snapshot held every checkout's git facts within its wait. That scan never
        # ended, so it fails: as a number it would read as the fastest scan and pass.
        if any(not isinstance(g, (int, float)) or g < 0 for g in got):
            v["coldScan300Seconds"] = (None, "a launch with no caches, whose snapshot never held every checkout's git facts")
        else:
            v["coldScan300Seconds"] = (max(got), "a launch with no caches")
    # The later launch when one is given: the walk the 10-minute timer runs in an app whose launch work is done.
    # The first launch's warm walks share the Mac with its 300 disk walks, and are reported, not gated.
    later = [s for s in scales if s.get("cachesAtLaunch")] or scales
    warm = [(s["warm"]["seconds"]["median"], s) for s in later if s.get("warm", {}).get("seconds", {}).get("n")]
    # bench scale writes -1 seconds for a warm walk that never ended within its 90 s, as for the cold scan: when half
    # of a launch's runs or more never ended its median is -1, which as a number would read as the fastest walk and pass.
    if any(not isinstance(got, (int, float)) or got < 0 for got, _ in warm):
        v["warmScan300Seconds"] = (None, "a launch whose warm walks, half of them or more, never ended")
    elif warm:
        got, s = max(warm, key=lambda x: x[0])
        v["warmScan300Seconds"] = (got, "the %s, median of %d runs" % (
            "later launch" if s.get("cachesAtLaunch") else "first launch", s["warm"]["seconds"]["n"]))
    peaks = [(p["workerPeakMB"], "the %s phase" % k) for s in scales for k, p in s.get("memory", {}).items() if isinstance(p, dict) and "workerPeakMB" in p]
    if peaks:
        v["workerPeakMB"] = max(peaks)
    return v


def values(idle, menus, startups=(), hangs=None, scales=(), history=None):
    """The number each budget key reads. A per-expert budget gives its worst expert."""
    v = {} if idle is None else {
        "idleCPUPercent": (idle["cpuPercent"], ""),
        "idleFootprintMB": (idle["footprintMB"], ""),
        # The mean tick: the whole process's CPU from one sample signal to the next, issue #52. A tick whose rebuild
        # found nothing changed makes no snapshot, so a sum of pass and rebuild medians would miss it.
        "tickCPUms": tick_cpu(idle),
        "tickAloneCPUms": (tick_alone(idle), "pass, facts, snapshot and prepare, each a median of %s runs on one thread" % idle["tickCost"]["passes"])
        if tick_alone(idle) is not None else (None, "skip:the run timed no tick alone, --tick-runs 0"),
        # Every wakeup counts, the ones that woke the package from idle among them.
        "wakeupsPerSecond": (idle["interruptWakeupsPerSecond"], ""),
    }
    for key, field in (("menuOpenP95Ms", "menuOpenMs"), ("cardHoverP95Ms", "cardHoverMs")):
        if menus is None:
            break
        worst = None
        for eid, e in sorted(menus["experts"].items()):
            p = e[field].get("p95")
            if p is not None and (worst is None or p > worst[0]):
                worst = (p, eid)
        v[key] = worst if worst else (None, "")
    # The slowest of the startup runs given, a first launch and a later one.
    for key, field in (("iconsAfterLaunchMs", "items"), ("summariesAfterLaunchMs", "summaries")):
        got = [(r["times"].get(field), "first launch" if r.get("firstLaunch") else "later launch") for r in startups]
        got = [g for g in got if g[0] is not None]
        if startups:
            v[key] = max(got) if len(got) == len(startups) else (None, "")
    if hangs is not None:
        v["mainStalls"] = (len(hangs["stalls"]) if hangs.get("finished") else None, "")
    v.update(scale_values(scales))
    if history is not None:
        v["historyKB"] = (history["footprintGrowthKB"], "%d rings, store %s KB and %d copies of %s KB" % (history["rings"], history["storeKB"], history.get("copiesHeld", 1), history["copyKB"]))
    return v


def main():
    args = sys.argv[1:]
    strict = "--strict" in args
    daily = "--daily-tick" in args
    args = [a for a in args if a not in ("--strict", "--daily-tick")]
    budgets = json.load(open(args[0]))["budgets"]
    results = [json.load(open(a)) for a in args[1:]]
    idle = next((x for x in results if x.get("kind") == "idle"), None)
    menus = next((x for x in results if x.get("kind") == "menus"), None)
    startups = [x for x in results if x.get("kind") == "startup"]
    hangs = next((x for x in results if x.get("kind") == "hangs"), None)
    scales = [x for x in results if x.get("kind") == "scale"]
    history = next((x for x in results if x.get("kind") == "history"), None)
    given = {"startup": bool(startups), "hangs": hangs is not None, "scale": bool(scales), "history": history is not None,
             "": idle is not None and menus is not None}
    if daily:
        budgets = [b for b in budgets if b["key"] == "tickCPUms"]
        given = {"": True}
        v = {"tickCPUms": tick_cpu(idle, daily=True) if idle else (None, "no idle run given")}
    else:
        v = values(idle, menus, startups, hangs, scales, history)
    failed = 0
    for b in budgets:
        what = b["what"]
        if b.get("measured", True) is False:
            print("skip\t%s\tnot measured: %s\tbudget %s %s\t-" % (what, b["why"], b["max"], b["unit"]))
            continue
        if not given.get(b.get("input", "")):
            print("skip\t%s\tno %s run given\tbudget %s %s\t-" % (what, b.get("input", "idle and menus"), b["max"], b["unit"]))
            continue
        got, where = v.get(b["key"], (None, ""))
        if got is None and where.startswith("skip:"):
            print("skip\t%s\t%s\tbudget %s %s\t-" % (what, where[5:], b["max"], b["unit"]))
            continue
        if got is None:
            print("FAIL\t%s\t%s\tbudget %s %s\t-" % (what, where or "no value", b["max"], b["unit"]))
            failed += 1
            continue
        def within(limit):
            return got < limit if b.get("below") else got <= limit
        # Both lines bound the value from above. A ceiling under the budget, as issue #52 set for the idle footprint
        # and wakeups, fails the gate on its own: over it is FAIL even within the budget. --strict fails over either.
        ceiling = b.get("ceiling", b["max"])
        if strict:
            ceiling = min(ceiling, b["max"])
        word = "ok" if within(b["max"]) and within(ceiling) else ("over" if within(ceiling) else "FAIL")
        failed += word == "FAIL"
        at = " in %s" % where if where else ""
        print("%s\t%s\t%s %s%s\tbudget %s %s\tceiling %s %s" % (word, what, got, b["unit"], at, b["max"], b["unit"], ceiling, b["unit"]))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
