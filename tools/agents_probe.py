#!/usr/bin/env python3
"""Reference implementation of agent detection. Reads registry/agents/*.json and
classifies what is running on this Mac. The Objective-C detector must agree with it.

  tools/agents_probe.py            table
  tools/agents_probe.py --json     machine readable
  tools/agents_probe.py --row registry/agents/codex.json   evaluate one row only
  tools/agents_probe.py --rows tools/fixtures/host         evaluate every row in a directory
"""
import ctypes, ctypes.util, glob, json, os, re, stat, struct, subprocess, sys, time, unicodedata

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

def sh(*cmd):
    # A process or assertion name in pmset's or ps's output need not be UTF-8, so a stray byte reads as U+FFFD.
    return subprocess.run(cmd, capture_output=True, text=True, errors="replace").stdout

_libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)

def real_argv(pid):
    """The true argument vector from the kernel (KERN_PROCARGS2), the same source the
    Objective-C detector uses. Splitting `ps` output on spaces loses every path with a space."""
    mib = (ctypes.c_int * 3)(1, 49, pid)
    size = ctypes.c_size_t(0)
    if _libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0 or size.value < 8: return None
    buf = ctypes.create_string_buffer(size.value)
    if _libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0: return None
    raw = buf.raw[:size.value]
    argc = struct.unpack("i", raw[:4])[0]
    rest = raw[4:]
    rest = rest[rest.find(b"\0"):].lstrip(b"\0")        # skip the executable path and its padding
    return [a.decode("utf-8", "replace") for a in rest.split(b"\0")[:argc]] or None

def processes():
    procs = {}
    for line in sh("ps", "-axo", "pid=,ppid=,pcpu=,tty=,args=").splitlines():
        m = re.match(r"\s*(\d+)\s+(\d+)\s+([\d.,]+)\s+(\S+)\s+(.*)", line)
        if not m: continue
        pid, ppid, cpu, tty, args = m.groups()
        argv = real_argv(int(pid)) or args.split(" ")
        procs[int(pid)] = dict(pid=int(pid), ppid=int(ppid), cpu=float(cpu.replace(",", ".")), tty=tty,
                               args=args, exe=argv[0], name=os.path.basename(argv[0]).lstrip("-") or argv[0], argv=argv, kids=[])
    for p in procs.values():
        if p["ppid"] in procs: procs[p["ppid"]]["kids"].append(p["pid"])
    return procs

def tree(procs, pid):
    out, stack = [], [pid]
    while stack:
        p = procs.get(stack.pop())
        if p: out.append(p); stack.extend(p["kids"])
    return out

def contains(text, part):
    """part occurs in text, as NSString's containsString:, which finds an empty string nowhere. A row entry "" then
    claims no process, as in MMRegistry, not every process on the Mac."""
    return bool(part) and part in text

def matches(surface, p, absent=False):
    """0 when the surface does not match. Otherwise a score: how specific the match was.
    A process that matches two rows belongs to the more specific one, so the claude binary
    that Xcode ships is an Xcode agent, not a terminal session.
    absent: the row has a presence list and none of its paths exists. A match that rests on
    a bare name (no path_contains entry hit) then does not count: another program has that name."""
    spec = surface.get("process") or {}
    if not spec: return 0
    arg0 = p["argv"][0] if p["argv"] else ""
    paths = [s for s in spec.get("path_contains", []) if contains(arg0, s)]
    named = os.path.basename(arg0) in spec.get("names", [])
    if not (paths or named): return 0
    if named and not paths and absent: return 0
    if any(a in p["argv"] for a in spec.get("exclude_args", [])): return 0
    need = spec.get("args_contain", [])
    if not all(any(contains(a, n) for a in p["argv"]) for n in need): return 0
    return 1 + max([len(s) for s in paths] or [0]) + len(need)

def row_matches(row, absent, p):
    return any(matches(s, p, absent) for s in row["surfaces"])

def agent_glob(pattern):
    """The paths a row's glob matches. ~/.claude/ and ~/.codex/ name the agent's own home folder, which
    CLAUDE_CONFIG_DIR and CODEX_HOME move, as MMRegistry's AgentPath: a moved store is read where it is."""
    for prefix, var in (("~/.claude/", "CLAUDE_CONFIG_DIR"), ("~/.codex/", "CODEX_HOME")):
        to = os.environ.get(var, "")
        if to and pattern.startswith(prefix): pattern = to + "/" + pattern[len(prefix):]; break
    return glob.glob(os.path.expanduser(pattern))

def row_absent(row):
    """True when the row has a presence list and none of its paths exists (~ and globs allowed)."""
    paths = row.get("presence") or []
    return bool(paths) and not any(agent_glob(x) for x in paths)

def child_args_ok(need, child, owner):
    """A child_process signal's args_contain: every entry must be an argument of the child. For -w
    the argument after it must be the pid of the matched process (caffeinate -w <pid> ends when
    that process does, so it is that process's own inhibitor and nobody else's)."""
    argv = child["argv"]
    for n in need:
        if n not in argv[1:]: return False
        if n == "-w":
            at = argv.index("-w", 1)
            if at + 1 >= len(argv) or argv[at + 1] != str(owner): return False
    return True

def session_id(surface, p):
    for flag in surface.get("session_id_args", []):
        for i, a in enumerate(p["argv"]):
            if a == flag and i + 1 < len(p["argv"]): return p["argv"][i + 1]
            if a.startswith(flag + "="): return a[len(flag) + 1:]
    return None

SHELLS = {"bash", "zsh", "sh", "dash", "fish", "-bash", "-zsh", "-sh"}

def assertions():
    """pid -> names of the power assertions it holds, from pmset."""
    out = {}
    for line in sh("pmset", "-g", "assertions").splitlines():
        m = re.match(r'\s*pid (\d+)\(.*?\): .*? named: "(.*)"', line)
        if m: out.setdefault(int(m.group(1)), []).append(m.group(2))
    return out

def literal_session_id(sid):
    """A session id from argv is a name, never a pattern or a path, as MMRegistry's LiteralSessionID: `claude --resume`
    takes a search term, and * there would otherwise match every session's transcript."""
    return (bool(sid) and sid not in (".", "..") and
            not any(c in "/*?[\\{}" or unicodedata.category(c) in ("Cc", "Cf") for c in sid))

def transcript_age(row, sid):
    store = row.get("session_store") or {}
    if not literal_session_id(sid): return None, None
    pattern = store.get("per_session", "").replace("{session_id}", sid) if store.get("per_session") else None
    if not pattern: return None, None
    # Only regular files count, as MMRegistry's TranscriptAge: a folder the glob matches, a dangling link or a file
    # removed since the glob is skipped, never a crash of the whole probe.
    newest, path = None, None
    for f in agent_glob(pattern):
        try: st = os.stat(f)
        except OSError: continue
        if stat.S_ISREG(st.st_mode) and (newest is None or st.st_mtime > newest): newest, path = st.st_mtime, f
    if newest is None: return None, None
    # Whole seconds, as TranscriptAge's time(NULL) - st_mtime. A file dated after now (a clock set back, a copy that kept
    # a later time) has a negative age, which is no write: MMRegistry fires transcript_write only for 0 <= age <= within.
    return int(time.time()) - int(newest), path

def signals(row, surface, p, procs, held):
    """What a process shows right now: (reasons, tree cpu, session id, transcript age)."""
    t = tree(procs, p["pid"])
    cpu = sum(x["cpu"] for x in t)
    # Direct children only. Descendants include MCP servers, language servers and
    # relaunch children that live as long as the session does.
    kids = [procs[k] for k in p["kids"] if k in procs]
    names = [k["name"] for k in kids]
    sid = session_id(surface, p)
    age, path = transcript_age(row, sid)
    reasons = []
    for s in row["working_signals"]:
        kind = s["signal"]
        if kind == "child_process":
            if any(k["name"] == s.get("name") and child_args_ok(s.get("args_contain", []), k, p["pid"]) for k in kids):
                reasons.append(f"child {s['name']}")
        elif kind == "tree_cpu" and cpu >= s.get("floor_percent", 3): reasons.append(f"cpu {cpu:.0f}%")
        elif kind == "transcript_write" and age is not None and 0 <= age <= s.get("within_seconds", 30): reasons.append(f"transcript {age:.0f}s ago")
        elif kind == "tool_children" and [k for k in names if k in SHELLS]: reasons.append("tool shell running")
        elif kind == "power_assertion":
            # No name, any assertion; a name, as MMRegistry, case ignored, and "" matches none.
            want = s.get("name")
            held_names = [n for x in t for n in held.get(x["pid"], []) if x["name"] != "caffeinate"]
            if [n for n in held_names if want is None or contains(n.lower(), want.lower())]: reasons.append("holds a sleep assertion")
    return reasons, cpu, sid, age

def tilde(path):
    """path with the home folder as ~, as MMInvestigate's Tilde: only the home itself or a path inside it.
    A sibling such as /Users/bobby under the home /Users/bob stays whole, and a later copy of the home is kept."""
    home = os.path.expanduser("~")
    if len(home) <= 1 or not path: return path
    if path == home: return "~"
    return "~" + path[len(home):] if path.startswith(home + "/") else path

def classify(row, surface, p, procs, reasons, cpu, sid, age, hosted):
    cwd = sh("lsof", "-a", "-p", str(p["pid"]), "-d", "cwd", "-Fn")
    cwd = next((l[1:] for l in cwd.splitlines() if l.startswith("n")), "")
    # No signal fired: idle, unless the row says nothing outside the process can tell (unknown).
    state = "working" if reasons else ("unknown" if row.get("no_outside_signal") else "idle")
    out = dict(harness=row["name"], id=row["id"], surface=surface["kind"], pid=p["pid"], tty=p["tty"],
               state=state, why=", ".join(reasons), cpu=round(cpu, 1),
               children=len(p["kids"]), session=sid, transcript_age=None if age is None else round(age),
               project=tilde(cwd))
    if hosted: out["hosted"] = hosted
    return out

def main():
    args = sys.argv[1:]
    if "--row" in args: rows = [args[args.index("--row") + 1]]
    elif "--rows" in args: rows = sorted(glob.glob(os.path.join(args[args.index("--rows") + 1], "*.json")))
    else: rows = sorted(glob.glob(os.path.join(ROOT, "registry/agents/*.json")))
    procs, held = processes(), assertions()
    loaded = [json.load(open(path)) for path in rows]
    absent = [row_absent(r) for r in loaded]
    me = os.getpid()
    # 1. the most specific row and surface for every process
    best = {}                                          # pid -> (score, row index, surface)
    for p in procs.values():
        if p["pid"] == me: continue
        for i, row in enumerate(loaded):
            for surface in row["surfaces"]:
                score = matches(surface, p, absent[i])
                if score and (p["pid"] not in best or score > best[p["pid"]][0]): best[p["pid"]] = (score, i, surface)
    # 2. a harness that re-executes itself shows up twice; keep the outermost process
    cands = {}
    for pid, (_, i, surface) in best.items():
        parent = procs.get(procs[pid]["ppid"])
        if parent and row_matches(loaded[i], absent[i], parent): continue
        cands[pid] = (i, surface)
    # 3. what each one shows right now
    seen = {pid: signals(loaded[i], surface, procs[pid], procs, held) for pid, (i, surface) in cands.items()}
    # 4. a process with a host or orchestrator of another row above it belongs to that host: report
    # the host once. Its tree already holds the child's CPU and memory, so nothing is added twice.
    # The owner's own sessions under a multiplexer that is not a row (cmux) have no such ancestor.
    root = {}
    for pid in cands:
        cur = pid
        for _ in range(64):
            host, a = None, procs[cur]["ppid"]
            while a > 1 and a in procs:
                m = best.get(a)
                if m and loaded[m[1]]["id"] != loaded[cands[cur][0]]["id"] and m[2].get("hosts_agents"): host = a; break
                a = procs[a]["ppid"]
            if host is None: break
            hi = best[host][1]
            top = host
            while procs[top]["ppid"] in procs and row_matches(loaded[hi], absent[hi], procs[procs[top]["ppid"]]): top = procs[top]["ppid"]
            r = top if top in cands and cands[top][0] == hi else (host if host in cands else None)
            if r is None: break
            cur = r
        if cur != pid: root[pid] = cur
    hosted_by = {}
    for pid, r in root.items(): hosted_by.setdefault(r, []).append(pid)
    # 5. one agent per remaining process
    found = []
    for pid, (i, surface) in cands.items():
        if pid in root: continue
        row = loaded[i]
        reasons, cpu, sid, age = seen[pid]
        hosted, busy = [], []
        for h in sorted(hosted_by.get(pid, [])):
            hrow = loaded[cands[h][0]]
            if seen[h][0] and hrow["name"] not in busy: busy.append(hrow["name"])
            hosted.append(dict(harness=hrow["name"], id=hrow["id"], pid=h,
                               state="working" if seen[h][0] else ("unknown" if hrow.get("no_outside_signal") else "idle")))
        # a hosted agent that is working keeps its host working: what it started stays protected
        if busy: reasons = reasons + [f"hosted {', '.join(busy)} working"]
        found.append(classify(row, surface, procs[pid], procs, reasons, cpu, sid, age, hosted))
    found.sort(key=lambda a: (a["state"] != "working", a["harness"], a["pid"]))
    count = lambda st: sum(a["state"] == st for a in found)
    if "--json" in args:
        print(json.dumps(dict(agents=found, working=count("working"), idle=count("idle"), unknown=count("unknown")), indent=1)); return
    print(f"{'harness':<14}{'surface':<8}{'pid':<7}{'state':<10}{'cpu':>5}  {'kids':<5}{'why':<34}project")
    for a in found:
        state = ("\u25cc " + a["state"]).ljust(10) if a["state"] == "unknown" else a["state"].ljust(10)   # hollow marker: nothing outside the process says either way
        print(f"{a['harness']:<14}{a['surface']:<8}{a['pid']:<7}{state}{a['cpu']:>5}  {a['children']:<5}{a['why'][:33]:<34}{a['project'][-46:]}")
    print(f"\n{len(found)} agent sessions: {count('working')} working, {count('idle')} idle, {count('unknown')} unknown")

if __name__ == "__main__":
    main()
