#!/usr/bin/env python3
"""Checks each clutter row against registry/clutter-schema.json and the catalog's own rules. No dependencies.
   test/noonoo/validate_clutter.py registry/clutter/*.json     exit 0 when every row passes"""
import json, os, re, sys
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
S = json.load(open(os.path.join(ROOT, "registry/clutter-schema.json")))
WALLS = ("/System", "/Library", "/usr", "/bin", "/sbin", "/private/etc", "/Applications")

def check(node, schema, path, errs):
    if "enum" in schema and node not in schema["enum"]: errs.append(f"{path}: {node!r} not in {schema['enum']}")
    t = schema.get("type")
    if t == "object":
        if not isinstance(node, dict): errs.append(f"{path}: expected object"); return
        for k in schema.get("required", []):
            if k not in node: errs.append(f"{path}: missing {k}")
        for k, v in node.items():
            if k not in schema.get("properties", {}) and path == "row": errs.append(f"{path}: unknown field {k}")
            elif k in schema.get("properties", {}): check(v, schema["properties"][k], f"{path}.{k}", errs)
            elif schema.get("additionalProperties") is False: errs.append(f"{path}: unknown key {k}")
    elif t == "array":
        if not isinstance(node, list): errs.append(f"{path}: expected array"); return
        for i, v in enumerate(node): check(v, schema.get("items", {}), f"{path}[{i}]", errs)
    elif t == "string":
        if not isinstance(node, str): errs.append(f"{path}: expected string")
        elif "pattern" in schema and not re.match(schema["pattern"], node): errs.append(f"{path}: {node!r} does not match {schema['pattern']}")
    elif t == "boolean" and not isinstance(node, bool): errs.append(f"{path}: expected boolean")
    elif t == "number" and (isinstance(node, bool) or not isinstance(node, (int, float))): errs.append(f"{path}: expected number")

bad = 0
titles = {}   # a title or collapse title -> the id of the row that used it first
for f in sys.argv[1:]:
    errs = []
    try: row = json.load(open(f))
    except Exception as e: print(f"FAIL {f}: not JSON: {e}"); bad += 1; continue
    check(row, S, "row", errs)
    if isinstance(row, dict):
        if row.get("id") != os.path.splitext(os.path.basename(f))[0]: errs.append("row.id must equal the file name")
        c = row.get("class")
        if not row.get("paths") and not row.get("names"): errs.append("a row needs paths or names")
        if c == "tool" and not row.get("cleanup"): errs.append("a tool row needs its own cleanup command")
        if c != "tool" and "cleanup" in row: errs.append("only a tool row runs a command")
        for k in ("quitFirst", "dryRun"):
            if c != "tool" and k in row: errs.append(f"{k} is for a tool row")
        d = row.get("dryRun")
        if d is not None and not (isinstance(d, list) and d and all(isinstance(a, str) and a for a in d)):
            errs.append("dryRun is the command's dry-run argv as a list of strings, or null when it has none")
        if c == "leak" and not row.get("signature"): errs.append("a leak row needs a signature")
        if row.get("signature") == "aged-cache":
            age = row.get("minAge")
            if c != "leak" or not isinstance(age, (float, int)) or age < 86400:
                errs.append("aged-cache needs a leak row and minAge of at least one day")
        if "keepWhileRunning" in row:
            guards = row["keepWhileRunning"]
            if row.get("signature") != "aged-cache" or not isinstance(guards, list) or not guards or any(not isinstance(g, str) or not g for g in guards):
                errs.append("keepWhileRunning needs an aged-cache row and at least one process name glob")
        if c in ("data", "report") and not row.get("ownerSetting") and c == "data": errs.append("a data row says who keeps it in ownerSetting")
        paths = [p for p in row["paths"] if isinstance(p, str)] if isinstance(row.get("paths"), list) else []   # check() reports a wrong type
        if row.get("rebuilt"):
            if c not in ("cache", "build", "tool"): errs.append("rebuilt is for cache, build and tool rows: a leftover or data is never deleted as rebuildable")
            if not row.get("rebuild") or (isinstance(row["rebuild"], str) and row["rebuild"].lower().startswith(("none", "lost", "cannot"))): errs.append("a rebuilt row says in rebuild what brings it back")
            if any("log" in p.lower() for p in paths): errs.append("a row that holds logs is not rebuilt: no tool writes old logs again")
            if row.get("names") and not row.get("rebuiltFrom"): errs.append("a rebuilt row with names says in rebuiltFrom which file beside the folder its tool rebuilds it from")
        if "rebuiltFrom" in row and not row.get("rebuilt"): errs.append("rebuiltFrom is for a rebuilt row")
        e = row.get("every", 0)
        if isinstance(e, (int, float)) and not isinstance(e, bool) and e < 600: errs.append("every must be at least 600 seconds")
        for p in paths:
            if p in ("~", "/", "~/") or (not p.startswith("${") and p.rstrip("/").count("/") < 1): errs.append(f"{p}: a row never names the home folder or /")
            acts = c in ("cache", "build", "leak", "tool")
            if acts and p.startswith(WALLS) and row.get("reportOnlyWhen") != "root-owned":
                errs.append(f"{p}: a path under a wall is never acted on")
        for p in row.get("never", []):
            if not isinstance(p, str) or not p.startswith(("~", "/", "${")): errs.append(f"{p!r}: a never entry is a path pattern that starts with ~, / or ${{")
        if row.get("names") and c != "build": errs.append("names are for build rows")
        co = row.get("collapse")
        for t in {row.get("title"), co.get("title") if isinstance(co, dict) else None} - {None}:
            if not isinstance(t, str): continue
            if t in titles and titles[t] != row.get("id"): errs.append(f"{t!r}: title already used by {titles[t]}")
            else: titles.setdefault(t, row.get("id"))
    print(("FAIL " if errs else "ok   ") + f); [print("     " + e) for e in errs]; bad += bool(errs)
sys.exit(1 if bad else 0)
