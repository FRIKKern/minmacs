# Sourced by test/noonoo.sh. Use only the Trash under this scan's own fixture home.
echo "-- Trash access, issue #272"
nn_trash_home="$nn/trash-access"
nn_trash_root="$nn_trash_home/root"
nn_trash="$nn_trash_root/home/.Trash"
mkdir -p "$nn_trash" "$nn_trash_home/rows" "$nn_trash_home/claude" "$nn_trash_home/codex" "$nn_trash_home/repos"
cp "$ROOT/registry/clutter/trash.json" "$nn_trash_home/rows/"
nn_trash_env() {
  MINMACS_HOME="$nn_trash_home" MINMACS_CLUTTER_ROOT="$nn_trash_root" MINMACS_CLUTTER_ROWS="$nn_trash_home/rows" \
    MINMACS_ROOTS="$nn_trash_home/repos" MINMACS_COLD=1 NN_FULL_DISK="${nn_trash_disk:-1}" \
    CLAUDE_CONFIG_DIR="$nn_trash_home/claude" CODEX_HOME="$nn_trash_home/codex" "$@"
}
nn_trash_tool() { nn_trash_env "$nn/tool" "$@"; }
nn_trash_list() { nn_trash_tool verb clutter list --json 2>/dev/null; }
# Verification can publish a cached row on launch. The timestamp says whether scanDue actually walked it.
nn_trash_scan_due() {
  nn_trash_before=$(json 'j["scanned"]["trash"]' <"$nn_trash_home/core/clutter.json") || return 1
  nn_trash_tool scan-due >/dev/null 2>&1 || return 1
  nn_trash_after=$(json 'j["scanned"]["trash"]' <"$nn_trash_home/core/clutter.json") || return 1
  if [ "$nn_trash_before" = "$nn_trash_after" ]; then echo 0; else echo 1; fi
}
nn_trash_tool opt-in trash on
check "noonoo: an unverified grant never reaches the Trash denial fallback" "0 False" \
  "$(nn_trash_disk=0 NN_TRASH_WORKER_EPERM=1 nn_trash_tool verb clutter scan --json 2>/dev/null | json 'j["items"], "trashPermissionDenied" in j')"

# Only the worker child injects EPERM. A fallback walk in the parent would succeed, so this also checks the reply.
check "noonoo: a worker Trash open refused with EPERM is reported by scan" True \
  "$(NN_TRASH_WORKER_EPERM=1 nn_trash_tool verb clutter scan --json 2>/dev/null | json 'j.get("trashPermissionDenied")')"
check "noonoo: list reads the cached denial and shows an unknown size" "True None True None kept False" \
  "$(nn_trash_list | json '" ".join(map(str, (j["trashPermissionDenied"], j["trashBytes"], j["items"][0].get("permissionDenied"), j["items"][0]["allocated"], j["items"][0]["state"], "action" in j["items"][0])))')"
check "noonoo: a refused Trash walk records no zero in its trend" 0 \
  "$(nn_trash_tool points trash 2>/dev/null)"
check "noonoo: the Trash card explains the denial and omits the size" "1 0" \
  "$(nn_trash_tool verb clutter show trash >"$nn_trash_home/show.txt" 2>/dev/null
     printf '%s %s' "$(grep -c 'Permission denied[.] Full Disk Access' "$nn_trash_home/show.txt")" "$(grep -c '^ *Size ' "$nn_trash_home/show.txt")")"
# MINMACS_TEST_HEADLESS=1 skips the image rendering, as in test/minmacs.sh.
if [ "${MINMACS_TEST_HEADLESS:-0}" != 1 ]; then
  nn_trash_tool render "$nn_trash_home/render" >/dev/null 2>&1
  check "noonoo: the menu says the Trash needs Full Disk Access" 1 \
    "$(grep -c '^TEXT summary Trash needs Full Disk Access[.]' "$nn_trash_home/render/checks.txt")"
fi
check "noonoo: the window leaves the denied Trash size unmeasured and explains why" "None permission denied True" \
  "$(nn_trash_tool verb window --json 2>/dev/null | python3 -c '
import json, sys
row = next(r for g in json.load(sys.stdin)["disk"] for r in g["rows"] if r["name"] == "Trash")
print(row["bytes"], row["state"], any("Full Disk Access" in f["value"] for f in row["facts"]))
')"
nn_trash_window=$(nn_trash_tool verb window 2>/dev/null)
check "noonoo: window text reports the denied Trash and its unavailable size" "1 1" \
  "$(printf '%s\n' "$nn_trash_window" | grep -cE '^Caches +1, size unavailable$') $(printf '%s\n' "$nn_trash_window" | grep -cE '^  Trash +unavailable, permission denied$')"
check "noonoo: performance text reports the unavailable clutter size" 1 \
  "$(nn_trash_tool verb performance 2>/dev/null | grep -cE '^Disk .*clutter size unavailable(,|$)')"

# Ordinary filesystem permissions exercise EACCES in the in-process walk and at discovery's lstat.
chmod 000 "$nn_trash"
check "noonoo: an EACCES Trash open is reported in the CLI" 1 \
  "$(nn_trash_tool verb clutter scan 2>/dev/null | grep -c '^Permission denied[.] Full Disk Access')"
chmod 700 "$nn_trash"
chmod 000 "$nn_trash_root/home"
nn_trash_tool scan >/dev/null 2>&1
chmod 700 "$nn_trash_root/home"
check "noonoo: discovery keeps the Trash item when even lstat is denied" "1 True" \
  "$(nn_trash_list | json '"%d %s" % (len(j["items"]), j["trashPermissionDenied"])')"
check "noonoo: a fresh cached denial waits for the retry interval" 0 "$(nn_trash_scan_due)"
# Move the cached scan back past the 10-minute retry without expiring the normal 24-hour scan interval.
nn_trash_age_scan() {
  python3 - "$nn_trash_home/core/clutter.json" <<'PY'
import json, pathlib, sys, time

path = pathlib.Path(sys.argv[1])
cache = json.loads(path.read_text())
cache["scanned"]["trash"] = time.time() - 15 * 60
path.write_text(json.dumps(cache))
PY
}
nn_trash_age_scan
check "noonoo: scanDue automatically retries the cached denial" 1 "$(nn_trash_scan_due)"
check "noonoo: scanDue measures the readable empty Trash as zero bytes" "0 False 0" \
  "$(nn_trash_list | json 'str(j["trashBytes"]) + " " + str(j["trashPermissionDenied"]) + " " + str(j["items"][0]["allocated"])')"

# The Trash keeps the readable file's measurement when a child folder refuses access.
mkdir "$nn_trash/unreadable"
dd if=/dev/zero of="$nn_trash/readable.bin" bs=4096 count=4 2>/dev/null
dd if=/dev/zero of="$nn_trash/unreadable/hidden.bin" bs=4096 count=4 2>/dev/null
chmod 000 "$nn_trash/unreadable"
nn_trash_file_bytes=$(($(stat -f '%b' "$nn_trash/readable.bin") * 512))
nn_trash_age_scan
check "noonoo: a recovered Trash returns to its usual scan interval" 0 "$(nn_trash_scan_due)"
nn_trash_tool scan >/dev/null 2>&1
chmod 700 "$nn_trash/unreadable"
check "noonoo: an unreadable Trash child leaves the readable bytes measured" "True $nn_trash_file_bytes False False" \
  "$(nn_trash_list | json 'str(j["trashBytes"] > 0) + " " + str(j["trashBytes"]) + " " + str(j["trashPermissionDenied"]) + " " + str("Full Disk Access" in j["items"][0]["why"])')"
