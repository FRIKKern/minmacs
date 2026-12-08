# Sourced by test/noonoo.sh. The opt-ins, cached rows, and directories moved by these CLI fixtures are all under $nn.
nn_large="$nn/large-trash"
mkdir -p "$nn_large/core" "$nn_large/root/home/.Trash" "$nn_large/rows"
cp registry/clutter/trash.json "$nn_large/rows/"
nn_large_run() {
  MINMACS_HOME="$nn_large" MINMACS_CLUTTER_ROOT="$nn_large/root" MINMACS_ROOTS="$nn_large/root" \
    MINMACS_CLUTTER_ROWS="$nn_large/rows" MINMACS_COLD=1 NN_FULL_DISK="${nn_disk:-1}" "$@"
}
nn_large_run "$nn/tool" opt-in trash on
# Seed a fresh daily measurement so the fixture needs no multi-GB write.
python3 - "$nn_large" <<'PY'
import json, sys, time
from pathlib import Path

home = Path(sys.argv[1])
root = home / "root"
row = {"kind": "trash", "path": str(root / "home/.Trash"), "state": "kept",
       "allocated": 6 * 1024**3, "freed": 0, "files": 1}
(home / "core/clutter.json").write_text(json.dumps(
    {"root": str(root), "items": [row], "scanned": {"trash": time.time()}}))
PY
cp "$nn_large/core/clutter.json" "$nn_large/seed.json"
check "noonoo: cold CLI hides a daily Trash row without an app-verified grant" "0 0" \
  "$(nn_large_run "$BIN" clutter list --json 2>/dev/null | json 'j["trashBytes"], sum(i["kindID"] == "trash" for i in j["items"])')"
check "noonoo: cached Trash stays hidden until verified and then uses the daily measurement" "0 6442450944" \
  "$(nn_large_run "$nn/tool" trash-cache 2>/dev/null)"
check "noonoo: clutter lists a verified Trash holding more than 5 GB" 1 \
  "$(nn_large_run "$nn/tool" verb clutter 2>/dev/null | grep -Ec '^ +Trash +6[.]0 GB on disk$')"
check "noonoo: a new launch with access revoked hides Trash before and after scanDue" "0 0" \
  "$(nn_disk=0 nn_large_run "$nn/tool" trash-cache 2>/dev/null)"
check "noonoo: revocation clears the cached Trash row and its daily scan time" "0 False" \
  "$(json 'sum(i["kind"] == "trash" for i in j["items"]), "trash" in j["scanned"]' <"$nn_large/core/clutter.json")"
check "noonoo: a later verified launch cannot republish the invalidated Trash size" 0 \
  "$(nn_large_run "$nn/tool" verb clutter list --json 2>/dev/null | json 'j["trashBytes"]')"

cp "$nn_large/seed.json" "$nn_large/core/clutter.json"
nn_trash_settings=$(nn_large_run "$nn/tool" trash-settings)
check "noonoo: settings --json observes revocation while the old Trash snapshot is still published" "6442450944 notAdded False True" \
  "$(printf '%s\n' "$nn_trash_settings" | json 'j["before"]["trashBytes"], j["settings"]["elevated"]["fullDiskAccess"], j["settings"]["elevated"]["measureTrash"]["active"], bool(j["sameSnapshot"])')"
check "noonoo: clutter list --json hides stale Trash bytes and rows immediately after settings --json" "0 0" \
  "$(printf '%s\n' "$nn_trash_settings" | json 'j["after"]["trashBytes"], sum(i["kindID"] == "trash" for i in j["after"]["items"])')"
check "noonoo: the settings probe clears the persisted Trash row and daily scan time" "0 False" \
  "$(json 'sum(i["kind"] == "trash" for i in j["items"]), "trash" in j["scanned"]' <"$nn_large/core/clutter.json")"

nn_race=$(python3 test/noonoo/elevated-race.py "$nn/tool" "$nn" "$ROOT/registry/clutter")
check "noonoo: replacing an approved temp family member leaves the replacement in place" True \
  "$(printf '%s\n' "$nn_race" | json 'j["familyReplacementKept"]')"
check "noonoo: a temp family member populated after validation stays with its new file" True \
  "$(printf '%s\n' "$nn_race" | json 'j["familyMutationKept"]')"
check "noonoo: only unchanged family members are moved and recorded for Undo" True \
  "$(printf '%s\n' "$nn_race" | json 'j["familyRecordMatches"]')"
check "noonoo: replacing approved scratch after validation leaves the replacement in place" True \
  "$(printf '%s\n' "$nn_race" | json 'j["scratchReplacementKept"]')"
check "noonoo: changing a scratch descendant after validation keeps the whole directory" True \
  "$(printf '%s\n' "$nn_race" | json 'j["scratchMutationKept"]')"
check "noonoo: a scratch write after age and activity recheck keeps the whole directory" True \
  "$(printf '%s\n' "$nn_race" | json 'j["scratchWriteAfterRecheckKept"]')"
