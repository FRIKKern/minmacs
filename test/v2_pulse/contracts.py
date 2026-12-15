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
        assert not schema["additionalProperties"] and set(value) == set(schema["required"])
        for name, child in value.items():
            validate(schema["properties"][name], child)
    elif isinstance(value, list):
        assert schema["minItems"] <= len(value) <= schema["maxItems"]
        for item in value:
            validate(schema["items"], item)
    elif isinstance(value, str):
        assert re.fullmatch(schema["pattern"], value)
    elif type(value) is int:
        assert schema["minimum"] <= value <= schema["maximum"]


def bind(plan, now, count=1):
    assert count <= 32 and 0 < plan["expiresAt"] - now < 300
    ids = [target["id"] for target in plan["targets"]]
    assert ids == sorted(set(ids))
    bound = {k: v for k, v in plan.items() if k != "hash"}
    canonical = json.dumps(bound, sort_keys=True, separators=(",", ":")).encode()
    assert plan["hash"] == hashlib.sha256(canonical).hexdigest()


def reject(fn, *args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError("accepted invalid contract")


def contract(name, raw):
    schema = json.loads((base / name).read_bytes())
    assert len(raw) <= schema.get("x-maxBytes", len(raw))
    validate(schema, json.loads(raw))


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
    for field, changed in dict(host="mini", run="other", uid=502, mode="eager", policyVersion=2,
                               expiresAt=1298, targets=plan["targets"][::-1]).items():
        reject(bind, dict(plan, **{field: changed}), 1000)
    changed = copy.deepcopy(plan)
    changed["targets"][0]["fingerprint"] = "cc" * 32
    reject(bind, changed, 1000)
    reject(validate, json.loads((base / "plan.v1.json").read_bytes()), dict(plan, targets=plan["targets"] * 33))
