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
       "allocated": 6 * 1024**3, "freed": 6 * 1024**3, "files": 1}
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

for nn_probe in settings permissions toggle; do
  cp "$nn_large/seed.json" "$nn_large/core/clutter.json"
  nn_trash_views=$(NN_TEST_DISK_TOTAL=68719476736 nn_large_run "$nn/tool" trash-revocation "$nn_probe")
  if [ "$nn_probe" = toggle ]; then
    check "noonoo: Trash measurement is back on while the old snapshot is still published" "True True" \
      "$(printf '%s\n' "$nn_trash_views" | json 'j["optedIn"], j["sameSnapshot"]')"
    check "noonoo: the queued refresh keeps Trash hidden when it finds access revoked" 0 \
      "$(printf '%s\n' "$nn_trash_views" | json 'j["afterProbeBytes"]')"
  else
    check "noonoo: $nn_probe --json reports revocation while the old Trash snapshot is still published" "notAdded False True" \
      "$(printf '%s\n' "$nn_trash_views" | json 'j["permission"]["elevated"]["fullDiskAccess"], j["permission"]["elevated"]["measureTrash"]["active"], bool(j["sameSnapshot"])')"
  fi
  check "noonoo: clutter list --json hides stale Trash bytes and rows after $nn_probe" "6442450944 0 0" \
    "$(printf '%s\n' "$nn_trash_views" | json 'j["before"]["clutter"]["trashBytes"], j["after"]["clutter"]["trashBytes"], sum(i["kindID"] == "trash" for i in j["after"]["clutter"]["items"])')"
  check "noonoo: window --json omits the stale Trash row and disk slice bytes after $nn_probe" "6442450944 6442450944 0 0" \
    "$(printf '%s\n' "$nn_trash_views" | json 'next(r["bytes"] for g in j["before"]["window"]["disk"] for r in g["rows"] if r["name"] == "Trash"), sum(s["bytes"] for s in j["before"]["window"]["ring"]["disk"]["slices"] if s["group"] == "caches"), sum(r["name"] == "Trash" for g in j["after"]["window"]["disk"] for r in g["rows"]), sum(s["bytes"] for s in j["after"]["window"]["ring"]["disk"]["slices"] if s["group"] == "caches")')"
  check "noonoo: performance --json omits the stale Trash row and disk ring bytes after $nn_probe" "6442450944 6442450944 0 0" \
    "$(printf '%s\n' "$nn_trash_views" | json 'next(r["number"] for g in j["before"]["performance"]["disk"] for r in g["rows"] if r["name"] == "Trash"), next(s["bytes"] for s in j["before"]["performance"]["ring"]["disk"]["parts"] if s["group"] == "clutter"), sum(r["name"] == "Trash" for g in j["after"]["performance"]["disk"] for r in g["rows"]), next(s["bytes"] for s in j["after"]["performance"]["ring"]["disk"]["parts"] if s["group"] == "clutter")')"
  check "noonoo: $nn_probe clears the persisted Trash row and daily scan time" "0 False" \
    "$(json 'sum(i["kind"] == "trash" for i in j["items"]), "trash" in j["scanned"]' <"$nn_large/core/clutter.json")"
done

nn_new_trash="$nn_large/root/home/.Trash/new.bin"
dd if=/dev/zero of="$nn_new_trash" bs=4096 count=4 2>/dev/null
nn_new_trash_bytes=$(($(stat -f '%b' "$nn_new_trash") * 512))
nn_large_run "$nn/tool" scan-due >/dev/null
check "noonoo: a fresh grant publishes a newly measured Trash row" "$nn_new_trash_bytes 1" \
  "$(nn_large_run "$nn/tool" verb clutter list --json 2>/dev/null | json 'j["trashBytes"], sum(i["kindID"] == "trash" for i in j["items"])')"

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
check "noonoo: a read-only scratch file opened after recheck keeps the whole directory" True \
  "$(printf '%s\n' "$nn_race" | json 'j["scratchReadAfterRecheckKept"]')"
check "noonoo: a read-only scratch file opened after manifest matching keeps the directory" True \
  "$(printf '%s\n' "$nn_race" | json 'j["scratchReadAfterMatchKept"]')"
check "noonoo: a temp family member opened after the first move stays in place" True \
  "$(printf '%s\n' "$nn_race" | json 'j["familyReadAfterFirstMoveKept"]')"
check "noonoo: a temp family member entered after the first move stays in place" True \
  "$(printf '%s\n' "$nn_race" | json 'j["familyCwdAfterFirstMoveKept"]')"
