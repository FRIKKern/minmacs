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
# As on a Mac, ~/Library is closed to other accounts, and so is the fixture, so their processes cannot work in a payload.
chmod 700 "$nac" "$nac_home/Library"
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
    MINMACS_TOOLS="$nac/tools" CLAUDE_CONFIG_DIR="$nac/claude" COLIMA_HOME= COLIMA_CACHE_HOME="${NAC_COLIMA_CACHE:-}" XDG_CACHE_HOME="${NAC_XDG_CACHE:-}" \
    HOMEBREW_CACHE= CODEX_HOME="$nac_home/.codex" NN_PROJECTS= NN_MERGED= "$@"
}
nac_tool() { nac_env "$nn/tool" "$@"; }
# A test runs hdiutil only from $MINMACS_TOOLS: the real one for its list of attached images, or one that cannot read it.
nac_hdiutil() {
  if [ "$1" = real ]; then printf '#!/bin/sh\nexec /usr/bin/hdiutil "$@"\n'; else printf '#!/bin/sh\nexit 1\n'; fi >"$nac/tools/hdiutil"
  chmod +x "$nac/tools/hdiutil"
}
nac_hdiutil real
nac_tool opt-in temp on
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
(MINMACS_TEST_CACHE_READDIR=1 nac_tool scan >/dev/null 2>&1)
nac_tool verb clutter list --json >"$nac/list.json" 2>/dev/null
nac_check_items "noonoo: discovery keeps a cache when enumeration ends partway through" "clang-module-cache live" "$nac_modules"
nac_tool scan >/dev/null 2>&1

# Issue #319: an installer or VM image moves only when MinMacs establishes that nothing uses it. Unknown use keeps it.
nac_hdiutil broken
nac_tool scan >/dev/null 2>&1
nac_tool verb clutter list --json >"$nac/list.json" 2>/dev/null
check "noonoo: the list keeps a payload and says why when the attached disk images cannot be listed" \
  "kept: the attached disk images could not be listed, so whether it is in use is unknown" \
  "$(python3 -c 'import json,sys
item=next((i for i in json.load(open(sys.argv[1]))["items"] if i["path"]==sys.argv[2]), {})
print("{}: {}".format(item.get("state"), item.get("why")))' "$nac/list.json" "$nac_pkg")"
for nac_download in "$nac_pkg" "$nac_old_image"; do
  check "noonoo: ${nac_download##*/} stays when the attached disk images cannot be listed" "1 yes yes" \
    "$(nac_tool verb clean "$nac_download" >"$nac/use.txt" 2>&1; echo $?) $(grep -Fq 'the attached disk images could not be listed' "$nac/use.txt" && echo yes || echo no) $([ -f "$nac_download" ] && echo yes || echo no)"
done
nac_hdiutil real
nac_tool scan >/dev/null 2>&1
check "noonoo: a Codex download stays when the kernel cannot say whether anything uses it" "1 yes yes" \
  "$(MINMACS_TEST_PAYLOAD_USE=1 nac_tool verb clean "$nac_dmg" >"$nac/use.txt" 2>&1; echo $?) $(grep -Fq 'whether another process or a VM is using it could not be checked' "$nac/use.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"

# A raw image attached with no mount: hdiutil lists it, and diskimages keeps its file open.
nac_attached="$nac_codex/Downloads/Codex-attached.dmg"
head -c 524288 /dev/zero >"$nac_attached"
nac_dev=$(/usr/bin/hdiutil attach -nomount -noverify -noautofsck -imagekey diskimage-class=CRawDiskImage "$nac_attached" 2>"$nac/attach.err" | awk '/^\/dev\//{print $1; exit}')
check "noonoo: the raw disk image fixture attaches without a mount" yes "$([ -n "$nac_dev" ] && echo yes || echo no)"
if [ -n "$nac_dev" ]; then
  nac_old "$nac_attached"
  nac_tool scan >/dev/null 2>&1
  check "noonoo: an installer attached as a disk image stays and says so" "1 yes yes" \
    "$(nac_tool verb clean "$nac_attached" >"$nac/attached.txt" 2>&1; echo $?) $(grep -Fq 'it is attached as a disk image' "$nac/attached.txt" && echo yes || echo no) $([ -f "$nac_attached" ] && echo yes || echo no)"
  grep -Fq 'it is attached as a disk image' "$nac/attached.txt" || cat "$nac/attached.txt" >&2
  /usr/bin/hdiutil detach "$nac_dev" >/dev/null 2>&1 || /usr/bin/hdiutil detach -force "$nac_dev" >/dev/null 2>&1
else
  cat "$nac/attach.err" >&2
fi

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

  # A running VM's backing file, mapped with no descriptor left: the process census cannot see it, the kernel can.
  nac_vm="$nac_colima/_cache/download/running.qcow2"
  printf 'fixture\n' >"$nac_vm"
  "$nac/$nac_compiler" "$nac/vm-ready" "$nac_vm" &
  nac_pid=$!; procs="$procs $nac_pid"
  check "noonoo: the VM image holder signaled readiness" 0 "$(nac_ready "$nac/vm-ready"; echo $?)"
  nac_old "$nac_vm"
  nac_tool scan >/dev/null 2>&1
  check "noonoo: a VM image mapped by a running process stays, though no open file shows it" "1 yes yes" \
    "$(nac_tool verb clean "$nac_vm" >"$nac/vm.txt" 2>&1; echo $?) $(grep -Fq 'a running VM or an attached disk image is using it' "$nac/vm.txt" && echo yes || echo no) $([ -f "$nac_vm" ] && echo yes || echo no)"
  kill "$nac_pid" 2>/dev/null; wait "$nac_pid" 2>/dev/null
  procs=$(printf '%s' "$procs" | sed "s/ $nac_pid//")
fi

for nac_swap in item parent descendant; do
  nac_race="$nac_xcode/Race-$nac_swap/ModuleCache.noindex"
  mkdir -p "$nac_race/SDK"
  printf 'old fixture\n' >"$nac_race/SDK/module.pcm"
  nac_old "$nac_race"
  nac_tool scan >/dev/null 2>&1
  check "noonoo: replacing the $nac_swap at the Trash boundary keeps the cache" "1 True True True" \
    "$(nac_env python3 test/noonoo/cache-move-race.py "$nn/tool" "$nac_swap" "$nac_race")"
done

touch -a "$nac_dmg"
check "noonoo: a read after the scan keeps a Codex download" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/recent.txt" 2>&1; echo $?) $(grep -Fq 'it was used' "$nac/recent.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
nac_old "$nac_dmg"
touch -m "$nac_dmg"
check "noonoo: a write after the scan keeps a Codex download" "1 yes yes" \
  "$(nac_tool verb clean "$nac_dmg" >"$nac/recent.txt" 2>&1; echo $?) $(grep -Fq 'it was used' "$nac/recent.txt" && echo yes || echo no) $([ -f "$nac_dmg" ] && echo yes || echo no)"
nac_tool scan >/dev/null 2>&1
for nac_download in "$nac_pkg" "$nac_old_image"; do
  nac_clean_status=0
  nac_tool verb clean "$nac_download" --json >"$nac/free.json" 2>"$nac/free.err" || nac_clean_status=$?
  check "noonoo: a stale ${nac_download##*/} that nothing uses moves to the fixture Trash with Undo" "0 True yes" \
    "$nac_clean_status $(json 'j[0]["ok"] and j[0]["canRestore"]' <"$nac/free.json") $([ ! -e "$nac_download" ] && [ -f "$nac/Trash/${nac_download##*/}" ] && echo yes || echo no)"
  if [ "$nac_clean_status" != 0 ]; then cat "$nac/free.err" >&2; fi
done

# Issue #319, a payload folder: another account's process may work in a folder it can open, and its working folder
# cannot be read. With ~/Library open to it, the folder stays. MINMACS_TEST_OTHER_ACCOUNT names that account's process.
nac_race="$nac_codex/org.sparkle-project.Sparkle/PersistentDownloads/race"
mkdir -p "$nac_race"
printf 'fixture\n' >"$nac_race/Codex.zip"
nac_old "$nac_race"
nac_tool scan >/dev/null 2>&1
chmod 755 "$nac_home/Library"
check "noonoo: a payload folder another account can open stays and says so" "1 yes yes" \
  "$(MINMACS_TEST_OTHER_ACCOUNT=1 nac_tool verb clean "$nac_race" >"$nac/other.txt" 2>&1; echo $?) $(grep -Fq 'another account can open its folder' "$nac/other.txt" && echo yes || echo no) $([ -f "$nac_race/Codex.zip" ] && echo yes || echo no)"
chmod 700 "$nac_home/Library"
# A file in a payload folder written and closed after the tree check, inode kept: the last check sees it and keeps it.
nac_old "$nac_race"
nac_tool scan >/dev/null 2>&1
check "noonoo: a payload file written after the tree check, same inode, keeps the folder" "1 True True True" \
  "$(nac_env python3 test/noonoo/payload-write-race.py "$nn/tool" "$nac_race" "$nac_race/Codex.zip" 2>"$nac/race.err")"
if [ -s "$nac/race.err" ]; then cat "$nac/race.err" >&2; fi
nac_clean_status=0
nac_tool verb clean "$nac_modules" --json >"$nac/clean.json" 2>"$nac/clean.err" || nac_clean_status=$?
check "noonoo: the checked Clang cache moves to the fixture Trash with Undo" "0 True yes" \
  "$nac_clean_status $(json 'j[0]["ok"] and j[0]["canRestore"]' <"$nac/clean.json") $([ ! -e "$nac_modules" ] && [ -f "$nac/Trash/${nac_modules##*/}/SDK/old.pcm" ] && echo yes || echo no)"
if [ "$nac_clean_status" != 0 ]; then cat "$nac/clean.err" >&2; fi
nac_rid=$(json 'j[0]["rid"]' <"$nac/clean.json")
if [ -n "$nac_rid" ]; then
  check "noonoo: Undo restores the checked Clang cache" "0 yes" \
    "$(nac_tool verb clean --undo "$nac_rid" >"$nac/undo.txt" 2>&1; echo $?) $([ -f "$nac_modules/SDK/old.pcm" ] && [ ! -e "$nac/Trash/${nac_modules##*/}" ] && echo yes || echo no)"
fi
