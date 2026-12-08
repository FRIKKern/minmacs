# Four guarded cache rows through the catalog, the fresh action check and the test Trash.
# Sourced by test/noonoo.sh. Every file and process here belongs to this fixture.
echo "-- guarded installer, image and compiler caches"
# RUNNER_TEMP can be indexed. Keep Spotlight from reading the stale payloads and advancing their atime.
nac="$nn/aged-caches.noindex"; nac_root="$nac/root"; nac_home="$nac_root/home"
nac_google="$nac_home/Library/Application Support/Google/GoogleUpdater"
nac_crx="$nac_google/crx_cache"
nac_pkg="$nac_home/Library/Caches/com.google.GoogleUpdater/Downloads/Google.pkg"
nac_codex="$nac_home/Library/Caches/com.openai.codex"
nac_sparkle="$nac_codex/org.sparkle-project.Sparkle/PersistentDownloads/update"
nac_tmp="$nac_root/private/var/folders/ab/cdef/T"
nac_installer="$nac_tmp/tmp.0123456789/codex-package-aarch64-apple-darwin.tar.gz"
nac_colima="$nac_home/.colima/_lima"
nac_lima="$nac_home/Library/Caches/lima/download/by-url-sha256"
nac_xcode="$nac_home/Library/Developer/Xcode/DerivedData"
nac_modules="$nac_xcode/ModuleCache.noindex"
nac_lower_modules="$nac_xcode/modulecache.noindex"
nac_project_modules="$nac_xcode/Project-a/ModuleCache.noindex"
nac_clang="$nac_root/private/var/folders/ab/cdef/C/clang/ModuleCache"
nac_hash=$(printf '%064x' 1); nac_new_hash=$(printf '%064x' 2); nac_link_hash=$(printf '%064x' 3)
nac_image="$nac_lima/$nac_hash"
nac_old_image="$nac_colima/_cache/download/base.qcow2"
nac_native_image="$nac_home/Library/Caches/colima/caches/$nac_hash"
nac_dmg="$nac_codex/Downloads/Codex-old.dmg"
nac_held="$nac_codex/Downloads/Codex-held.dmg"
nac_compiler="clang-cache-fixture-$$"
nac_vm="qemu-system-fixture-$$"
nac_old_stamp=$(/bin/date -v-45d '+%Y%m%d%H%M.%S')
nac_old() { /usr/bin/find -d "$@" -exec /usr/bin/touch -h -a -m -t "$nac_old_stamp" {} +; }

mkdir -p "$nac_lower_modules"
nac_fold=no
if [ "$nac_modules" -ef "$nac_lower_modules" ]; then
  nac_fold=yes
  nac_modules="$nac_lower_modules"
  nac_project_modules="$nac_xcode/Project-a/modulecache.noindex"
fi
mkdir -p "$nac_crx" "${nac_pkg%/*}" "$nac_google/Current/GoogleUpdater.app/Contents" "$nac_codex/Downloads" "$nac_sparkle" \
  "$nac_home/.codex/packages/standalone" "$nac_colima/default" "$nac_colima/_cache/download" \
  "$nac_image" "$nac_lima/$nac_new_hash" "$nac_lima/foreign" "${nac_native_image%/*}" "${nac_installer%/*}" \
  "$nac_modules/SDK" "$nac_clang/SDK" "$nac_project_modules/SDK" "$nac_xcode/Project-b" "$nac/rows" "$nac/tools"
for suffix in 0123456781 0123456782 0123456783 0123456784 0123456785; do mkdir "$nac_tmp/tmp.$suffix"; done
for p in "$nac_crx/$nac_hash" "$nac_crx/$nac_new_hash" "$nac_crx/metadata.json" "$nac_pkg" \
  "$nac_google/Current/GoogleUpdater.app/Contents/GoogleUpdater" "$nac_dmg" "$nac_held" "$nac_sparkle/Codex.zip" \
  "$nac_home/.codex/packages/standalone/Codex.dmg" "$nac_installer" "$nac_native_image" \
  "$nac_image/data" "$nac_lima/$nac_new_hash/data" "$nac_lima/foreign/data" "$nac_old_image" "$nac_colima/default/diffdisk" \
  "$nac_modules/SDK/old.pcm" "$nac_clang/SDK/recently-read.pcm" "$nac_project_modules/SDK/new.pcm"; do
  printf 'fixture\n' >"$p"
done
ln -s "$nac_google/Current" "$nac_crx/$nac_link_hash"
ln -s "$nac_colima/default" "$nac_image/bad-link"
ln -s "$nac_colima/default" "$nac_xcode/Project-b/ModuleCache.noindex"
nac_old "$nac_root"
touch -m "$nac_crx/$nac_new_hash" "$nac_lima/$nac_new_hash/data" "$nac_project_modules/SDK/new.pcm"
touch -a "$nac_clang/SDK/recently-read.pcm"

# Give the fixture compiler a unique process name so other builds on the test host cannot hold the fixture.
python3 -c 'import json,sys; row=json.load(open(sys.argv[1])); row["keepWhileRunning"]=[sys.argv[2]]; json.dump(row,sys.stdout)' \
  registry/clutter/clang-module-cache.json "$nac_compiler" >"$nac/rows/clang-module-cache.json"
nac_env() {
  MINMACS_HOME="$nac" MINMACS_CLUTTER_ROOT="$nac_root" MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter:$nac/rows" \
    MINMACS_TOOLS="$nac/tools" COLIMA_HOME= COLIMA_CACHE_HOME="${NAC_COLIMA_CACHE:-}" XDG_CACHE_HOME="${NAC_XDG_CACHE:-}" \
    HOMEBREW_CACHE= CODEX_HOME="$nac_home/.codex" MINMACS_TEST_CACHE_VM="$nac_vm" NN_PROJECTS= NN_MERGED= "$@"
}
nac_tool() { nac_env "$nn/tool" "$@"; }
cat >"$nac/tools/hdiutil" <<'SH'
#!/bin/sh
[ "$*" = "info -plist" ] || exit 2
exec /bin/cat "${0%/*}/../disk-images.plist"
SH
chmod +x "$nac/tools/hdiutil"
nac_images() {
  python3 -c 'import plistlib,sys; plistlib.dump({"images":[{"image-path":p, "system-entities":[{"dev-entry":"/dev/disk99", "mount-point":sys.argv[1]+"/mounted"}]} for p in sys.argv[2:]]},sys.stdout.buffer)' "$nac" "$@" >"$nac/disk-images.plist"
}
nac_images
nac_tool scan >/dev/null 2>&1
nac_tool verb clutter list --json >"$nac/list.json" 2>/dev/null
nac_item() {
  python3 -c 'import json,sys
items={i["path"]:i for i in json.load(open(sys.argv[1]))["items"]}
for path in sys.argv[2:]:
    item=items.get(path)
    print(item["kindID"] + " " + item["state"] if item else "absent")' "$nac/list.json" "$@" | paste -sd '|' -
}
nac_check_items() {
  nac_check_name=$1; nac_check_want=$2; shift 2
  nac_check_got=$(nac_item "$@")
  check "$nac_check_name" "$nac_check_want" "$nac_check_got"
  if [ "$nac_check_want" != "$nac_check_got" ]; then
    python3 -c 'import pathlib,sys,json
items={i["path"]:i for i in json.load(open(sys.argv[1]))["items"]}
for target in sys.argv[2:]:
    path=pathlib.Path(target)
    state=items.get(target, {})
    print("{}: {}, {}".format(path, state.get("state", "-"), state.get("why", "-")))
    if path.exists() or path.is_symlink():
        stat=path.lstat()
        print(f"  atime={stat.st_atime} mtime={stat.st_mtime}")' "$nac/list.json" "$@" >&2
  fi
}
nac_check_items "noonoo: Google Updater finds its stale packages and keeps recent CRXs, config and installed apps" "google-updater-downloads free|google-updater-downloads free|google-updater-downloads live|absent|absent|absent" \
  "$nac_pkg" "$nac_crx/$nac_hash" "$nac_crx/$nac_new_hash" "$nac_crx/metadata.json" "$nac_crx/$nac_link_hash" "$nac_google/Current/GoogleUpdater.app"
nac_check_items "noonoo: the Codex DMG, Sparkle update and stranded CLI archive have a guarded row" "codex-installer-downloads free|codex-installer-downloads free|codex-installer-downloads free|absent" \
  "$nac_dmg" "$nac_sparkle" "$nac_installer" "$nac_home/.codex/packages/standalone/Codex.dmg"
check "noonoo: download globs list each payload once with its on-disk spelling" "1 1 1" \
  "$(python3 -c 'import json,sys
paths=[i["path"] for i in json.load(open(sys.argv[1]))["items"]]
matches=[]
for path in sys.argv[2:]:
    variants=[p for p in paths if p.lower() == path.lower()]
    matches.append(int(variants == [path]))
print(*matches)' "$nac/list.json" "$nac_pkg" "$nac_dmg" "$nac_held")"
check "noonoo: broader Codex and temp cleanup cannot pick up guarded installers" "codex-app-cache kept|5" \
  "$(nac_item "$nac_codex")|$(python3 -c 'import json,sys; print(next(i["leftovers"] for i in json.load(open(sys.argv[1]))["items"] if i["path"]==sys.argv[2]))' "$nac/list.json" "$nac_tmp/tmp.*")"
nac_check_items "noonoo: Colima and Lima guard download entries and leave live VM paths out" "colima-image-downloads free|colima-image-downloads free|colima-image-downloads kept|colima-image-downloads live|absent|absent" \
  "$nac_old_image" "$nac_native_image" "$nac_image" "$nac_lima/$nac_new_hash" "$nac_lima/foreign" "$nac_colima/default/diffdisk"
nac_check_items "noonoo: Clang keeps recently read or written modules and protects their broader Xcode row" "clang-module-cache free|clang-module-cache live|clang-module-cache live|xcode-derived-data kept|absent" \
  "$nac_modules" "$nac_clang" "$nac_project_modules" "$nac_xcode/Project-a" "$nac_xcode/Project-b/ModuleCache.noindex"
if [ "$nac_fold" = yes ]; then
  check "noonoo: lowercase modulecache.noindex belongs only to Clang on a case-insensitive volume" "clang-module-cache modulecache.noindex" \
    "$(python3 -c 'import json, os, sys
for i in json.load(open(sys.argv[1]))["items"]:
    if i["path"].casefold() == sys.argv[2].casefold():
        print(i["kindID"], os.path.basename(i["path"]))' "$nac/list.json" "$nac_modules")"
  touch -m -t "$(date -v-30d '+%Y%m%d%H%M.%S')" "$nac_modules/SDK/old.pcm"
  check "noonoo: the 31-day quiet period still keeps the lowercase cache after a fresh check" "1 yes yes" \
    "$(nac_tool verb clean "$nac_modules" --dry-run >"$nac/case-age.txt" 2>&1; echo $?) $(grep -Fq 'it was used' "$nac/case-age.txt" && echo yes || echo no) $([ -f "$nac_modules/SDK/old.pcm" ] && echo yes || echo no)"
  nac_old "$nac_modules"
else
  check "noonoo: on a case-sensitive volume the lowercase directory is a separate Xcode item" "xcode-derived-data" \
    "$(nac_tool verb clutter check "$nac_lower_modules" --json 2>/dev/null | json 'j["kind"]')"
fi

nac_payload='cache[a]/caches'
mkdir -p "$nac/$nac_payload" "$nac/cachea/caches" "$nac/xdg[b]/colima/caches" "$nac/xdgb/colima/caches"
for p in "$nac/$nac_payload" "$nac/cachea/caches" "$nac/xdg[b]/colima/caches" "$nac/xdgb/colima/caches"; do
  printf 'fixture\n' >"$p/$nac_hash"
  nac_old "$p/$nac_hash"
done
(
  NAC_COLIMA_CACHE="$nac/cache[a]" nac_tool scan >/dev/null 2>&1
  NAC_COLIMA_CACHE="$nac/cache[a]" nac_tool verb clutter list --json >"$nac/list.json" 2>/dev/null
)
nac_check_items "noonoo: COLIMA_CACHE_HOME brackets name only the literal cache root" "colima-image-downloads free|absent" \
  "$nac/$nac_payload/$nac_hash" "$nac/cachea/caches/$nac_hash"
(
  NAC_XDG_CACHE="$nac/xdg[b]" nac_tool scan >/dev/null 2>&1
  NAC_XDG_CACHE="$nac/xdg[b]" nac_tool verb clutter list --json >"$nac/list.json" 2>/dev/null
)
nac_check_items "noonoo: XDG_CACHE_HOME brackets resolve only the literal Colima cache root" "colima-image-downloads free|absent" \
  "$nac/xdg[b]/colima/caches/$nac_hash" "$nac/xdgb/colima/caches/$nac_hash"
nac_tool scan >/dev/null 2>&1

for nac_read in 0 1; do
  check "noonoo: an EIO after $nac_read directory entries keeps a guarded tree" "1 yes yes" \
    "$(MINMACS_TEST_CACHE_READDIR="$nac_read" nac_tool verb clean "$nac_modules" >"$nac/tree.txt" 2>&1; echo $?) $(grep -Fq 'part of it cannot be read' "$nac/tree.txt" && echo yes || echo no) $([ -f "$nac_modules/SDK/old.pcm" ] && echo yes || echo no)"
done
check "noonoo: a failed descriptor query keeps an old installer" "1 yes yes" \
  "$(MINMACS_TEST_CACHE_FDS_UNREADABLE=1 nac_tool verb clean "$nac_dmg" >"$nac/fds.txt" 2>&1; echo $?) $(grep -Fq "open files could not be checked" "$nac/fds.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
nac_images "$nac_dmg"
check "noonoo: an attached image is kept even without a user descriptor for it" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/mounted.txt" 2>&1; echo $?) $(grep -Fq 'backs an attached disk image' "$nac/mounted.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
printf 'unreadable inventory\n' >"$nac/disk-images.plist"
check "noonoo: an unreadable disk-image inventory keeps the download" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/mounted.txt" 2>&1; echo $?) $(grep -Fq 'attached disk images could not be checked' "$nac/mounted.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
mv "$nac/disk-images.plist" "$nac/unreadable-images.plist"
check "noonoo: a failed disk-image inventory command keeps the download" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/mounted.txt" 2>&1; echo $?) $(grep -Fq 'attached disk images could not be checked' "$nac/mounted.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
nac_images

nac_ready() {
  python3 -c 'import pathlib,sys,time
p=pathlib.Path(sys.argv[1])
deadline=time.monotonic()+10
while not p.exists() and time.monotonic()<deadline:
    time.sleep(.01)
sys.exit(0 if p.exists() else 1)' "$1"
}
clang -Wall -mmacosx-version-min=14.0 test/noonoo/cache-holder.c -o "$nac/$nac_compiler"
nac_compiled=$?
check "noonoo: the cache holder fixture builds" 0 "$nac_compiled"
if [ "$nac_compiled" = 0 ]; then
  "$nac/$nac_compiler" "$nac/compiler-ready" 3<"$nac_held" &
  nac_pid=$!; procs="$procs $nac_pid"
  check "noonoo: the compiler holder signaled readiness" 0 "$(nac_ready "$nac/compiler-ready"; echo $?)"
  nac_old "$nac_held"
  check "noonoo: fresh Clang cleanup recognizes the full executable name of a running compiler" "1 yes" \
    "$(nac_tool verb clean "$nac_modules" >"$nac/compiler.txt" 2>&1; echo $?) $(grep -Fq "$nac_compiler is running and may use this cache" "$nac/compiler.txt" && echo yes || echo no)"
  check "noonoo: fresh Codex cleanup refuses a held payload" "1 yes" \
    "$(nac_tool verb clean "$nac_held" >"$nac/held.txt" 2>&1; echo $?) $(grep -q 'has a file open in it' "$nac/held.txt" && echo yes || echo no)"
  kill "$nac_pid" 2>/dev/null; wait "$nac_pid" 2>/dev/null
  procs=$(printf '%s' "$procs" | sed "s/ $nac_pid//")
  cp "$nac/$nac_compiler" "$nac/$nac_vm"
  "$nac/$nac_vm" "$nac/vm-ready" &
  nac_pid=$!; procs="$procs $nac_pid"
  check "noonoo: the VM backend fixture signaled readiness" 0 "$(nac_ready "$nac/vm-ready"; echo $?)"
  check "noonoo: a VM backend with no visible backing descriptor keeps its possible cache image" "1 yes yes" \
    "$(nac_tool verb clean "$nac_old_image" >"$nac/vm.txt" 2>&1; echo $?) $(grep -Fq 'virtual machine may be using it as a backing image' "$nac/vm.txt" && echo yes || echo no) $([ -f "$nac_old_image" ] && echo yes || echo no)"
  kill "$nac_pid" 2>/dev/null; wait "$nac_pid" 2>/dev/null
  procs=$(printf '%s' "$procs" | sed "s/ $nac_pid//")
fi

for nac_swap in item parent; do
  nac_race="$nac_home/Library/Caches/Codex/Downloads/Race-$nac_swap.dmg"
  mkdir -p "${nac_race%/*}"
  printf 'old fixture\n' >"$nac_race"
  nac_old "$nac_race"
  nac_tool scan >/dev/null 2>&1
  check "noonoo: replacing the $nac_swap at the Trash boundary moves neither item" "1 True True True True" \
    "$(nac_env python3 test/noonoo/cache-move-race.py "$nn/tool" "$nac_swap" "$nac_race")"
done

touch -a "$nac_dmg"
check "noonoo: a read after the scan keeps a Codex download" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/recent.txt" 2>&1; echo $?) $(grep -Fq 'it was used' "$nac/recent.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
nac_old "$nac_dmg"
touch -m "$nac_dmg"
check "noonoo: a write after the scan keeps a Codex download" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/recent.txt" 2>&1; echo $?) $(grep -Fq 'it was used' "$nac/recent.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
nac_old "$nac_crx/$nac_new_hash"
nac_tool scan >/dev/null 2>&1
nac_clean_status=0
nac_tool verb clean google-updater-downloads --json >"$nac/clean.json" 2>"$nac/clean.err" || nac_clean_status=$?
check "noonoo: cleaning the Google downloads row moves its three payloads once" "0 3 True" \
  "$nac_clean_status $(python3 -c 'import json,sys
results=json.load(sys.stdin)
ready=all(r["ok"] and r["canRestore"] for r in results)
if not ready:
    print(json.dumps(results), file=sys.stderr)
print(len(results), ready)' <"$nac/clean.json")"
if [ "$nac_clean_status" != 0 ]; then cat "$nac/clean.err" >&2; fi
check "noonoo: row cleanup moves the fixture payloads to the Trash and keeps the metadata" "yes yes" \
  "$([ ! -e "$nac_pkg" ] && [ ! -e "$nac_crx/$nac_hash" ] && [ ! -e "$nac_crx/$nac_new_hash" ] && [ -f "$nac_crx/metadata.json" ] && echo yes || echo no) \
$([ -f "$nac/Trash/Google.pkg" ] && [ -f "$nac/Trash/$nac_hash" ] && [ -f "$nac/Trash/$nac_new_hash" ] && echo yes || echo no)"
nac_restored=0
nac_pkg_rid=$(nac_tool undo | python3 -c 'import json,sys
print(next((r["rid"] for r in json.load(sys.stdin) if r["state"]=="done" and r["payload"].get("paths")==[sys.argv[1]]), ""))' "$nac_pkg")
nac_pkg_dir="${nac_pkg%/*}"
mkdir "$nac/redirect"
for nac_parent in symlink directory; do
  nac_undo_result="no successful Trash record for $nac_pkg"
  if [ -n "$nac_pkg_rid" ]; then
    mv "$nac_pkg_dir" "$nac_pkg_dir.saved"
    if [ "$nac_parent" = symlink ]; then ln -s "$nac/redirect" "$nac_pkg_dir"; else mkdir "$nac_pkg_dir"; fi
    nac_undo_result="$(nac_tool verb clean --undo "$nac_pkg_rid" >"$nac/undo.txt" 2>&1; echo $?) $(grep -Fq 'original parent folder' "$nac/undo.txt" && echo yes || echo no) $([ ! -e "$nac_pkg" ] && [ -f "$nac/Trash/Google.pkg" ] && echo yes || echo no)"
    if [ "$nac_parent" = symlink ]; then rm "$nac_pkg_dir"; else rmdir "$nac_pkg_dir"; fi
    mv "$nac_pkg_dir.saved" "$nac_pkg_dir"
  fi
  check "noonoo: Undo refuses a replacement parent $nac_parent and keeps the installer in the Trash" "1 yes yes" "$nac_undo_result"
done
for nac_record in $(python3 -c 'import json,sys; print(*(r["rid"] for r in json.load(sys.stdin) if r["ok"]))' <"$nac/clean.json"); do
  if nac_tool verb clean --undo "$nac_record" >/dev/null 2>&1; then nac_restored=$((nac_restored + 1)); fi
done
check "noonoo: undo restores the three guarded payloads" "3 yes" \
  "$nac_restored $([ -f "$nac_pkg" ] && [ -f "$nac_crx/$nac_hash" ] && [ -f "$nac_crx/$nac_new_hash" ] && echo yes || echo no)"
