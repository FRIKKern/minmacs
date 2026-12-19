#!/usr/bin/env python3
"""Structural check of a registry row against registry/schema.json. No dependencies.
   tools/validate_row.py registry/agents/codex.json [...]   exit 0 when every row passes"""
import json, math, os, re, sys
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
S = json.load(open(os.path.join(ROOT, "registry/schema.json")))

def check(node, schema, path, errs):
    t = schema.get("type")
    if "enum" in schema and node not in schema["enum"]: errs.append(f"{path}: {node!r} not in {schema['enum']}")
    if t == "object":
        if not isinstance(node, dict): errs.append(f"{path}: expected object"); return
        for k in schema.get("required", []):
            if k not in node: errs.append(f"{path}: missing {k}")
        for k, v in node.items():
            if k in schema.get("properties", {}): check(v, schema["properties"][k], f"{path}.{k}", errs)
            elif schema.get("additionalProperties") is False: errs.append(f"{path}: unknown key {k}")
    elif t == "array":
        if not isinstance(node, list): errs.append(f"{path}: expected array"); return
        if len(node) < schema.get("minItems", 0): errs.append(f"{path}: needs at least {schema['minItems']} item(s)")
        for i, v in enumerate(node): check(v, schema.get("items", {}), f"{path}[{i}]", errs)
    elif t == "string":
        if not isinstance(node, str): errs.append(f"{path}: expected string")
        elif "pattern" in schema and not re.match(schema["pattern"], node): errs.append(f"{path}: {node!r} does not match {schema['pattern']}")
    elif t == "boolean" and not isinstance(node, bool): errs.append(f"{path}: expected boolean")
    elif t == "number" and (isinstance(node, bool) or not isinstance(node, (int, float))): errs.append(f"{path}: expected number")

def no_constant(name):
    # Python's json reads NaN, Infinity and -Infinity; NSJSONSerialization does not, so MinMacs skips such a row.
    raise ValueError(f"{name} is not allowed")

def finite_float(text):
    # Python's json reads 1e400 as infinity; NSJSONSerialization fails on a number out of range, so MinMacs skips such a row.
    value = float(text)
    if not math.isfinite(value): raise ValueError(f"{text} is out of range")
    return value

# NSJSONSerialization reads an integer, a number with no fraction or exponent, as an NSDecimalNumber: a mantissa under
# 2^128 and an exponent up to 127. It fails on an integer of 2^128 * 10^127 or more (about 3.4e165), which Python's
# json reads as an int, so MinMacs skips such a row.
DECIMAL_LIMIT = 2 ** 128 * 10 ** 127

def decimal_int(text):
    value = int(text)
    if abs(value) >= DECIMAL_LIMIT: raise ValueError(f"the integer {text[:12]}... of {len(text.lstrip('-'))} digits is out of range")
    return value

def no_duplicates(pairs):
    # Python's json keeps the last of two equal keys; NSJSONSerialization keeps the first, so MinMacs reads another row.
    seen = set()
    for k, _ in pairs:
        if k in seen: raise ValueError(f"duplicate key {k!r}")
        seen.add(k)
    return dict(pairs)

def no_lone_surrogate(node):
    # Python's json reads "\ud800" into a string; NSJSONSerialization fails on a surrogate without its pair, so MinMacs
    # skips such a row. A key or a string anywhere in the row, in a list too, which no object hook sees.
    items = node.items() if isinstance(node, dict) else enumerate(node) if isinstance(node, list) else ()
    for k, v in items:
        for s in (k, v):
            if isinstance(s, str) and any("\ud800" <= c <= "\udfff" for c in s): raise ValueError(f"lone surrogate in {s!r}")
        no_lone_surrogate(v)
    return node

bad = 0
for f in sys.argv[1:]:
    errs = []
    try: row = no_lone_surrogate(json.load(open(f), parse_constant=no_constant, parse_float=finite_float, parse_int=decimal_int, object_pairs_hook=no_duplicates))
    except Exception as e: print(f"FAIL {f}: not JSON: {e}"); bad += 1; continue
    check(row, S, "row", errs)
    if isinstance(row, dict):
        if row.get("id") != os.path.splitext(os.path.basename(f))[0]: errs.append("row.id must equal the file name")
        # check() already reports a sources list or entry of the wrong type; these lines skip it rather than stop the run.
        srcs = [s for s in row.get("sources", []) if isinstance(s, dict)] if isinstance(row.get("sources"), list) else []
        if row.get("confidence") == "verified-locally" and not any(s.get("kind") == "local-observation" for s in srcs):
            errs.append("confidence verified-locally needs at least one local-observation source")
        if any(not isinstance(s.get("evidence"), str) or not s["evidence"].strip() for s in srcs): errs.append("every source needs evidence")
    print(("FAIL " if errs else "ok   ") + f); [print("     " + e) for e in errs]; bad += bool(errs)
sys.exit(1 if bad else 0)
