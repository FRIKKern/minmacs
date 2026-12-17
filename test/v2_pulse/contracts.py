"""Verify the frozen schema subset with the system Python, without third-party packages."""
import copy
import hashlib
import json
from pathlib import Path
import re

base = Path("docs/2.0/contracts")
types = {"integer": int, "string": str, "object": dict, "array": list, "null": type(None), "boolean": bool}


def validate(schema, value):
    if "const" in schema:
        assert value == schema["const"]
    if "enum" in schema:
        assert value in schema["enum"]
    if "type" not in schema:
        return
    kind = schema["type"]
    assert type(value) in [types[k] for k in (kind if isinstance(kind, list) else [kind])]
    if isinstance(value, dict):
        assert not schema["additionalProperties"]
        assert set(schema.get("required", ())) <= set(value) <= set(schema["properties"])
        for name, child in value.items():
            validate(schema["properties"][name], child)
    elif isinstance(value, list):
        assert schema["minItems"] <= len(value) <= schema.get("maxItems", len(value))
        for i, item in enumerate(value):
            validate(schema["prefixItems"][i] if "prefixItems" in schema else schema["items"], item)
    elif isinstance(value, str):
        assert re.fullmatch(schema["pattern"], value)
    elif type(value) is int:
        assert schema["minimum"] <= value <= schema["maximum"]


def bind(plan, now, count=1):
    assert count <= 32 and 0 < plan["expiresAt"] - now < 300
    ids = [target["id"] for target in plan["targets"]]
    assert ids == sorted(set(ids))
    assert plan["mode"] != "permanent" or len(ids) >= 2
    bound = {k: v for k, v in plan.items() if k != "planHash"}
    canonical = json.dumps(bound, sort_keys=True, separators=(",", ":")).encode()
    assert plan["planHash"] == hashlib.sha256(canonical).hexdigest()


def act(plan, request):
    bind(plan, 1000)
    assert set(request) == {"planId", "planHash", "reclaim", "requestId"}
    assert request["planId"] == "p1" and request["planHash"] == plan["planHash"]
    assert request["reclaim"] == plan["mode"]


def reject(fn, *args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError("accepted invalid contract")


def contract(name, raw):
    schema = json.loads((base / name).read_bytes())
    assert len(raw) <= schema.get("x-maxBytes", len(raw))

    def unique(pairs):
        assert len(dict(pairs)) == len(pairs)
        return dict(pairs)

    validate(schema, json.loads(raw, object_pairs_hook=unique))


if __name__ == "__main__":
    for name in ("system.pulse.v1", "hud.state.v1", "plan.v1", "release.v1"):
        file = name + ".json"
        contract(file, (base / "valid" / file).read_bytes())
        reject(contract, file, (base / "invalid" / file).read_bytes())
    plan = json.loads((base / "valid/plan.v1.json").read_bytes())
    bind(plan, 1000, 32)
    reject(bind, plan, 1000, 33)
    reject(bind, plan, 999)
    reject(bind, plan, 1299)
    for field, changed in dict(host="mini", run="other", uid=502, mode="permanent", policyVersion=2,
                               expiresAt=1298, targets=plan["targets"][::-1]).items():
        reject(bind, dict(plan, **{field: changed}), 1000)
    changed = copy.deepcopy(plan)
    changed["targets"][0]["fingerprint"] = "cc" * 32
    reject(bind, changed, 1000)
    reject(validate, json.loads((base / "plan.v1.json").read_bytes()), dict(plan, targets=plan["targets"] * 33))

    permanent = json.loads((base / "valid/plan.permanent.json").read_bytes())
    plan_schema = json.loads((base / "plan.v1.json").read_bytes())
    validate(plan_schema, permanent)
    bind(permanent, 1000)
    single = dict(permanent, targets=permanent["targets"][:1])
    del single["planHash"]
    single["planHash"] = hashlib.sha256(json.dumps(single, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    reject(bind, single, 1000)
    for mode in ("idle", "proactive", "eager"):
        reject(validate, plan_schema, dict(plan, mode=mode))
    act(plan, json.loads((base / "valid/act.mode.json").read_bytes()))
    reject(act, plan, json.loads((base / "invalid/act.mode.json").read_bytes()))
    raw = (base / "valid/system.pulse.rev3.json").read_bytes()
    contract("system.pulse.v1.json", raw)
    for path, wrong in [
        ("work.builds", 1), ("work.agents", {"other": 1}), ("work.unknown", False),
        ("work.builds", {"swift": -1}), ("disk.retention", None),
        ("disk.retention", [["codex", 1, "limited"]]), ("tcp.listen", [3170]),
        ("tcp.listen", [[0, "vite"]]), ("tcp.listen", [[65536, "vite"]]),
        ("tcp.listen", [[3170, "vite"]] * 5), ("disk.change.by", [["cache", 0]] * 7),
        ("disk.change.by", [["snapshot", None, "/tmp/file"]]), ("disk.reclaimDirty", 1),
        ("disk.reclaimMiB", -1), ("t3", "up"), ("relay", ["unknown", -1]),
    ]:
        pulse = obj = json.loads(raw)
        *fields, key = path.split(".")
        for field in fields:
            obj = obj[field]
        obj[key] = wrong
        reject(contract, "system.pulse.v1.json", json.dumps(pulse).encode())
