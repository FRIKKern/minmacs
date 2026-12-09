# Sourced by test/noonoo.sh after the tool builds. The cache and all Playwright installs are fixtures.
echo "-- Playwright browser pins"
nnp="$nn/playwright"
nnp_root="$nnp/root"
nnp_cache="$nnp_root/home/Library/Caches/ms-playwright"
nnp_modules="$nnp/project/node_modules"
nnp_npm="$nnp/npm"
nnp_tool="$nnp/pinned tool/package"
nnp_old="$nnp_cache/chromium-1180"
nnp_pinned="$nnp_cache/chromium-1217"
nnp_run() {
  MINMACS_HOME="$nnp" MINMACS_CLUTTER_ROOT="$nnp_root" MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter" \
    MINMACS_TOOLS="$nn/tools" CLAUDE_CONFIG_DIR="$nnp/claude" CODEX_HOME="$nnp/codex" MINMACS_UNATTENDED=1 \
    PLAYWRIGHT_BROWSERS_PATH="$nnp_cache" npm_config_cache="$nnp_npm" NN_PROJECTS="$nnp/project" NN_MERGED= \
    perl -e 'alarm shift; exec @ARGV' 20 "$nn/tool" "$@"
}
nnp_items() {
  nnp_run verb clutter list --json 2>/dev/null | python3 -c '
import json, os, sys
items = {os.path.basename(i["path"]): i for i in json.load(sys.stdin)["items"] if i["kindID"] == "playwright-browsers"}
print(" ".join(items.get(name, {}).get(sys.argv[1], "absent") for name in sys.argv[2:]))' "$@"
}
nnp_scan() { nnp_run scan >/dev/null 2>&1; }

for nnp_name in chromium-1180 chromium-1194 chromium-1199 chromium-1217 chromium_headless_shell-1217 firefox-1180 \
  webkit_mac14_arm64_special-2251 webkit_mac10.15_special-1616 webkit_ubuntu20.04_x64_special-2092 webkit_mac10..15_special-1616; do
  mkdir -p "$nnp_cache/$nnp_name"
  printf 'browser fixture\n' >"$nnp_cache/$nnp_name/browser"
done
nn_old "$nnp_cache"

nnp_scan
check "noonoo: with no Playwright manifests, even old revisions are kept" "kept kept" \
  "$(nnp_items state chromium-1180 chromium-1217)"

nnp_pnpm="$nnp_modules/.pnpm/playwright-core@1.53.0/node_modules/playwright-core"
nnp_exec="$nnp_npm/_npx/abc/node_modules/playwright-core"
mkdir -p "$nnp_cache/.links" "$nnp_tool" "$nnp_modules/playwright" "$nnp_pnpm" "$nnp_exec" "${nnp_exec%/*}/playwright"
printf '%s\n' "$nnp_tool" >"$nnp_cache/.links/tool"
printf '%s' "$nnp/departed" >"$nnp_cache/.links/dead"
# Playwright 1.59 browser rows, with the mac10.15 override still present in 1.57.
cat >"$nnp_tool/browsers.json" <<'EOF'
{"browsers":[
  {"name":"chromium","revision":"1217","installByDefault":true},
  {"name":"chromium-headless-shell","revision":"1217","installByDefault":false},
  {"name":"webkit","revision":"2272","installByDefault":true,"revisionOverrides":{
    "mac10.15":"1616","mac14":"2251","mac14-arm64":"2251","debian11-x64":"2105","debian11-arm64":"2105",
    "ubuntu20.04-x64":"2092","ubuntu20.04-arm64":"2092"
  }}
]}
EOF
printf '{"browsers":[{"name":"firefox","revision":"1180"}]}\n' >"$nnp_modules/playwright/browsers.json"
printf '{"browsers":[{"name":"chromium","revision":"1194"}]}\n' >"$nnp_pnpm/browsers.json"
printf '{"browsers":[{"name":"chromium","revision":"1199"}]}\n' >"$nnp_exec/browsers.json"
nnp_scan
check "noonoo: a linked tool pins Chromium, the optional headless shell and the platform override" "kept kept kept" \
  "$(nnp_items state chromium-1217 chromium_headless_shell-1217 webkit_mac14_arm64_special-2251)"
check "noonoo: the Chromium 1217 pin names the linked package as its owner" "$nnp_tool" \
  "$(json "next(i['ownerPath'] for i in j['items'] if i['path'].endswith('/chromium-1217'))" <"$nnp/core/clutter.json")"
check "noonoo: dotted Playwright cache directories are kept because their revisions are pinned" \
  "a local Playwright install pins this browser revision a local Playwright install pins this browser revision" \
  "$(nnp_items why webkit_mac10.15_special-1616 webkit_ubuntu20.04_x64_special-2092)"
check "noonoo: a cache directory with consecutive dots is refused" "its Playwright browser revision is unknown" \
  "$(nnp_items why webkit_mac10..15_special-1616)"
check "noonoo: unlinked pnpm, npm exec and checkout installs all contribute pins" "kept kept kept" \
  "$(nnp_items state chromium-1194 chromium-1199 firefox-1180)"
check "noonoo: an old Chromium revision stays eligible even when Firefox pins the same number" free \
  "$(nnp_items state chromium-1180)"
check "noonoo: clean proposes to trash the unpinned Playwright revision" "0 yes" \
  "$(nnp_run verb clean "$nnp_old" --dry-run >"$nnp/clean.txt" 2>&1; echo $?) $(grep -q 'to the Trash' "$nnp/clean.txt" && echo yes || echo no)"
check "noonoo: clean refuses a pinned Playwright revision" "1 yes" \
  "$(nnp_run verb clean "$nnp_pinned" --dry-run >"$nnp/clean.txt" 2>&1; echo $?) $(grep -q 'pins this browser revision' "$nnp/clean.txt" && echo yes || echo no)"
check "noonoo: clutter check refuses a pinned Playwright revision and allows the unpinned one" "1 0" \
  "$(nnp_run verb clutter check "$nnp_pinned" >/dev/null 2>&1; echo $?) $(nnp_run verb clutter check "$nnp_old" >/dev/null 2>&1; echo $?)"

# A known install exists before its manifest arrives. A good manifest elsewhere cannot make an old revision safe.
nnp_core="$nnp_modules/playwright-core"
mkdir -p "$nnp_core"
nnp_scan
check "noonoo: a missing manifest in an installed package keeps unverified revisions" "kept kept" \
  "$(nnp_items state chromium-1180 chromium-1217)"
mkfifo "$nnp_core/browsers.json"
check "noonoo: a non-regular Playwright manifest keeps revisions without blocking the scan" "0 kept" \
  "$(nnp_scan; echo $?) $(nnp_items state chromium-1180)"
rm "$nnp_core/browsers.json"
printf '{"browsers": [\n' >"$nnp_core/browsers.json"
nnp_scan
check "noonoo: invalid Playwright JSON keeps unverified revisions" kept "$(nnp_items state chromium-1180)"
printf '{"browsers":[{"name":"chromium","revision":"1217"},{"name":"chromium","revision":1180}]}\n' >"$nnp_core/browsers.json"
nnp_scan
check "noonoo: a malformed entry makes a partly valid manifest unsafe to use for cleanup" kept \
  "$(nnp_items state chromium-1180)"
for nnp_platform in '..' '../mac10.15' '.mac10.15' 'mac10/15'; do
  printf '{"browsers":[{"name":"webkit","revision":"2272","revisionOverrides":{"%s":"1616"}}]}\n' \
    "$nnp_platform" >"$nnp_core/browsers.json"
  nnp_scan
  check "noonoo: invalid Playwright platform $nnp_platform leaves unpinned revisions unverified" \
    "local Playwright browser revisions could not be verified" "$(nnp_items why chromium-1180)"
done
printf '{"browsers":[{"name":"chromium","revision":"1217"}]}\n' >"$nnp_core/browsers.json"
nnp_scan
check "noonoo: a complete replacement manifest makes the unpinned revision eligible again" free \
  "$(nnp_items state chromium-1180)"

# A clean from a saved scan still has to use the current manifest, before writing an undo record or moving anything.
printf '{"browsers":[{"name":"chromium","revision":"1180"}]}\n' >"$nnp_core/browsers.json"
check "noonoo: the Playwright finding still reflects the scan made before a new pin" free "$(nnp_items state chromium-1180)"
check "noonoo: a pin added after the scan blocks real cleanup and creates no removal record" "1 yes yes 0" \
  "$(nnp_run verb clean "$nnp_old" --yes >"$nnp/clean.txt" 2>&1; echo $?) $(grep -q 'pins this browser revision' "$nnp/clean.txt" && echo yes || echo no) $([ -f "$nnp_old/browser" ] && echo yes || echo no) $(nnp_run undo 2>/dev/null | json 'len(j)')"

# A snapshot written before this guard could advertise a pinned browser as free at launch.
python3 - "$nnp/core/clutter.json" "$nnp_pinned" <<'PY'
import json, sys
path, browser = sys.argv[1:]
with open(path) as f:
    data = json.load(f)
data.pop("playwrightPins")
item = next(item for item in data["items"] if item["path"] == browser)
item.update(state="free", why="")
with open(path, "w") as f:
    json.dump(data, f)
PY
check "noonoo: a pre-guard snapshot keeps previously free revisions until rescanned" "kept kept" \
  "$(nnp_items state chromium-1180 chromium-1217)"
