# Stale, fresh, recently read and held-open entries for each guarded cache row, issue #277.
# Sourced by test/noonoo.sh after aged-caches.sh. A home of its own, so the rows' other path patterns are reached:
# lowercase Google downloads, Codex's /private/tmp and Homebrew archives, ~/.lima and the native Colima cache, and
# ~/.cache/clang. Every file and process here belongs to this fixture. The stale download rows are expected as found,
# kept or free, so the checks hold both before and after #319 decides whether a payload's use is established.
echo "-- each guarded cache row: stale, fresh, read, held and outside its paths"
ncv="$nn/cache-coverage.noindex"; ncv_root="$ncv/root"; ncv_home="$ncv_root/home"
ncv_h1=$(printf '%064x' 11); ncv_h2=$(printf '%064x' 12); ncv_h3=$(printf '%064x' 13); ncv_h4=$(printf '%064x' 14)
ncv_gc="$ncv_home/Library/Caches/com.google.GoogleUpdater/Downloads"
ncv_gl="$ncv_home/Library/Caches/Google/GoogleUpdater/downloads"
ncv_crx="$ncv_home/Library/Application Support/Google/GoogleUpdater/crx_cache"
ncv_cx="$ncv_home/Library/Caches/Codex"
ncv_oc="$ncv_home/Library/Caches/com.openai.codex"
ncv_brew="$ncv_home/Library/Caches/Homebrew/downloads"
ncv_ptmp="$ncv_root/private/tmp/tmp.ABCDEFGHIJ"
ncv_lima="$ncv_home/.lima/_cache/download/by-url-sha256"
ncv_cdl="$ncv_home/.colima/_lima/_cache/download"
ncv_native="$ncv_home/Library/Caches/colima/caches"
ncv_dd="$ncv_home/Library/Developer/Xcode/DerivedData"
ncv_xdg_clang="$ncv_home/.cache/clang"
ncv_var_clang="$ncv_root/private/var/folders/xy/zw/C/clang/ModuleCache"

# Stale: 45 days, past both quiet periods. Fresh: written now. Read: old writes, read now. Edge: six days, inside the
# seven-day quiet period of the download rows.
ncv_stale_google="$ncv_gl/Chrome-old.zip";             ncv_fresh_google="$ncv_gc/Fresh.pkg"
ncv_read_google="$ncv_crx/$ncv_h1";                    ncv_held_google="$ncv_gc/Held.pkg"
ncv_edge_google="$ncv_gc/SixDays.dmg"
ncv_stale_codex="$ncv_ptmp/codex-npm-0.1.0.tgz";       ncv_stale_brew="$ncv_brew/0123abcd--Codex-1.0.dmg"
ncv_fresh_codex="$ncv_cx/updates/Codex-2.zip";         ncv_read_codex="$ncv_cx/Codex-1.dmg"
ncv_held_codex="$ncv_oc/pending/Codex-3.pkg";          ncv_edge_codex="$ncv_oc/downloads/Codex-4.zip"
ncv_stale_colima="$ncv_lima/$ncv_h2";                  ncv_fresh_colima="$ncv_cdl/new.img"
ncv_read_colima="$ncv_native/$ncv_h3";                 ncv_held_colima="$ncv_lima/$ncv_h4"
ncv_edge_colima="$ncv_cdl/six-days.qcow2"
ncv_stale_clang="$ncv_xdg_clang/ModuleCache";          ncv_fresh_clang="$ncv_dd/Fresh/ModuleCache.noindex"
ncv_read_clang="$ncv_dd/Read/ModuleCache.noindex";     ncv_held_clang="$ncv_dd/Held/ModuleCache.noindex"
# Outside the rows' paths: wrong suffix, wrong folder, a VM's own disk, a name that is not a digest, a sibling cache.
ncv_out_google="$ncv_gc/notes.txt";                    ncv_out_codex="$ncv_oc/Other/Codex-5.dmg"
ncv_out_vm="$ncv_home/.lima/default/diffdisk";         ncv_out_digest="$ncv_lima/not-a-digest"
ncv_out_clang="$ncv_xdg_clang/Other"
ncv_mib=1048576
ncv_stamp() { /bin/date -v-"$1" '+%Y%m%d%H%M.%S'; }
ncv_age() { ncv_age_stamp=$(ncv_stamp "$1"); shift; /usr/bin/find -d "$@" -exec /usr/bin/touch -h -a -m -t "$ncv_age_stamp" {} +; }
# A payload of a known size with real blocks, so the found bytes can be compared before and after.
ncv_fill() { mkdir -p "${1%/*}" && /bin/dd if=/dev/zero of="$1" bs=65536 count="$(( $2 / 65536 ))" 2>/dev/null; }

for p in "$ncv_stale_google" "$ncv_stale_codex" "$ncv_stale_brew" "$ncv_stale_colima/data" "$ncv_stale_clang/SDK/a.pcm" \
  "$ncv_var_clang/SDK/b.pcm"; do
  ncv_fill "$p" "$ncv_mib"
done
for p in "$ncv_fresh_google" "$ncv_read_google" "$ncv_held_google" "$ncv_edge_google" "$ncv_fresh_codex" "$ncv_read_codex" \
  "$ncv_held_codex" "$ncv_edge_codex" "$ncv_fresh_colima" "$ncv_read_colima" "$ncv_held_colima/data" "$ncv_edge_colima" \
  "$ncv_fresh_clang/SDK/c.pcm" "$ncv_read_clang/SDK/d.pcm" "$ncv_held_clang/SDK/e.pcm" \
  "$ncv_out_google" "$ncv_out_codex" "$ncv_out_vm" "$ncv_out_digest/data" "$ncv_out_clang/SDK/f.pcm"; do
  ncv_fill "$p" 262144
done
mkdir -p "$ncv/rows" "$ncv/tools" "$ncv_home/.codex"
ncv_age 45d "$ncv_root"
ncv_age 6d "$ncv_edge_google" "$ncv_edge_codex" "$ncv_edge_colima"
touch -m "$ncv_fresh_google" "$ncv_fresh_codex" "$ncv_fresh_colima" "$ncv_fresh_clang/SDK/c.pcm"
touch -a "$ncv_read_google" "$ncv_read_codex" "$ncv_read_colima" "$ncv_read_clang/SDK/d.pcm"

ncv_compiler="clang-coverage-fixture-$$"
python3 -c 'import json,sys; row=json.load(open(sys.argv[1])); row["keepWhileRunning"]=[sys.argv[2]]; json.dump(row,sys.stdout)' \
  registry/clutter/clang-module-cache.json "$ncv_compiler" >"$ncv/rows/clang-module-cache.json"
ncv_env() {
  MINMACS_HOME="$ncv" MINMACS_CLUTTER_ROOT="$ncv_root" MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter:$ncv/rows" \
    MINMACS_TOOLS="$ncv/tools" CLAUDE_CONFIG_DIR="$ncv/claude" COLIMA_HOME='' COLIMA_CACHE_HOME='' XDG_CACHE_HOME='' \
    HOMEBREW_CACHE='' CODEX_HOME="$ncv_home/.codex" NN_PROJECTS='' NN_MERGED='' "$@"
}
ncv_tool() { ncv_env "$nn/tool" "$@"; }
ncv_list() { ncv_tool scan >/dev/null 2>&1; ncv_tool verb clutter list --json >"$ncv/list.json" 2>/dev/null; }
# kindID and state per path, with kept and free both written as found for the download rows.
ncv_item() {
  python3 -c 'import json,sys
items={i["path"]:i for i in json.load(open(sys.argv[1]))["items"]}
out=[]
for path in sys.argv[2:]:
    i=items.get(path)
    if not i: out.append("absent"); continue
    state=i["state"]
    if i["kindID"]!="clang-module-cache" and state in ("kept","free"): state="found"
    out.append(i["kindID"]+" "+state)
print("|".join(out))' "$ncv/list.json" "$@"
}
# The allocated bytes of the found (not live) items of the four rows, per row.
ncv_bytes() {
  python3 -c 'import json,sys
rows=("google-updater-downloads","codex-installer-downloads","colima-image-downloads","clang-module-cache")
total={r:0 for r in rows}
for i in json.load(open(sys.argv[1]))["items"]:
    if i["kindID"] in total and i["state"]!="live": total[i["kindID"]]+=i["allocated"]
print(" ".join(str(total[r]) for r in rows))' "$ncv/list.json"
}
ncv_tool opt-in temp on
ncv_list
ncv_why() {
  python3 -c 'import json,sys
items={i["path"]:i for i in json.load(open(sys.argv[1]))["items"]}
for p in sys.argv[2:]: print(p, items.get(p, {}).get("state", "-"), items.get(p, {}).get("why", "-"), file=sys.stderr)' "$ncv/list.json" "$@"
}
ncv_check() {
  ncv_check_name=$1; ncv_check_want=$2; shift 2
  ncv_check_got=$(ncv_item "$@")
  check "$ncv_check_name" "$ncv_check_want" "$ncv_check_got"
  [ "$ncv_check_want" = "$ncv_check_got" ] || ncv_why "$@"
}
ncv_check "noonoo: Google Updater finds a stale lowercase download and keeps fresh, read and six-day ones" \
  "google-updater-downloads found|google-updater-downloads live|google-updater-downloads live|google-updater-downloads live" \
  "$ncv_stale_google" "$ncv_fresh_google" "$ncv_read_google" "$ncv_edge_google"
ncv_check "noonoo: Codex finds /private/tmp and Homebrew archives and keeps fresh, read and six-day ones" \
  "codex-installer-downloads found|codex-installer-downloads found|codex-installer-downloads live|codex-installer-downloads live|codex-installer-downloads live" \
  "$ncv_stale_codex" "$ncv_stale_brew" "$ncv_fresh_codex" "$ncv_read_codex" "$ncv_edge_codex"
ncv_check "noonoo: Colima and Lima find a stale ~/.lima image and keep fresh, read and six-day ones" \
  "colima-image-downloads found|colima-image-downloads live|colima-image-downloads live|colima-image-downloads live" \
  "$ncv_stale_colima" "$ncv_fresh_colima" "$ncv_read_colima" "$ncv_edge_colima"
ncv_check "noonoo: Clang frees ~/.cache and /var/folders caches and keeps fresh and read ones" \
  "clang-module-cache free|clang-module-cache free|clang-module-cache live|clang-module-cache live" \
  "$ncv_stale_clang" "$ncv_var_clang" "$ncv_fresh_clang" "$ncv_read_clang"
check "noonoo: no guarded row lists a path outside its patterns" "absent|absent|absent|absent|absent" \
  "$(ncv_item "$ncv_out_google" "$ncv_out_codex" "$ncv_out_vm" "$ncv_out_digest" "$ncv_out_clang")"
check "noonoo: the guarded rows find their stale entries' bytes, at least 1 MiB, 2 MiB, 1 MiB and 2 MiB" "yes yes yes yes" \
  "$(ncv_bytes | awk -v m="$ncv_mib" '{ print ($1>=m?"yes":"no"), ($2>=2*m?"yes":"no"), ($3>=m?"yes":"no"), ($4>=2*m?"yes":"no") }')"
echo "  bytes found before cleanup (google codex colima clang): $(ncv_bytes)"

# Held open: a process holds a file of each kind, with the payload past its quiet period. A fresh check refuses each.
clang -Wall -mmacosx-version-min=14.0 test/noonoo/cache-holder.c -o "$ncv/ncv-holder-$$"
ncv_built=$?
check "noonoo: the coverage holder builds" 0 "$ncv_built"
if [ "$ncv_built" = 0 ]; then
  ncv_pids=
  for ncv_held_file in "$ncv_held_google" "$ncv_held_codex" "$ncv_held_colima/data" "$ncv_held_clang/SDK/e.pcm"; do
    ncv_ready="$ncv/ready-$(printf '%s' "$ncv_held_file" | /sbin/md5 -q)"
    "$ncv/ncv-holder-$$" "$ncv_ready" 3<"$ncv_held_file" &
    ncv_pid=$!; procs="$procs $ncv_pid"; ncv_pids="$ncv_pids $ncv_pid"
    check "noonoo: the holder of ${ncv_held_file##*/} signaled readiness" 0 \
      "$(python3 -c 'import pathlib,sys,time
p=pathlib.Path(sys.argv[1]); deadline=time.monotonic()+10
while not p.exists() and time.monotonic()<deadline: time.sleep(.01)
sys.exit(0 if p.exists() else 1)' "$ncv_ready"; echo $?)"
  done
  ncv_age 45d "$ncv_held_google" "$ncv_held_codex" "$ncv_held_colima" "$ncv_held_clang"
  ncv_list
  check "noonoo: no held cache of the four rows is listed as free" "no no no no" \
    "$(python3 -c 'import json,sys
items={i["path"]:i for i in json.load(open(sys.argv[1]))["items"]}
print(*("yes" if items.get(p,{}).get("state")=="free" else "no" for p in sys.argv[2:]))' "$ncv/list.json" \
      "$ncv_held_google" "$ncv_held_codex" "$ncv_held_colima" "$ncv_held_clang")"
  for ncv_held in "$ncv_held_google" "$ncv_held_codex" "$ncv_held_colima" "$ncv_held_clang"; do
    check "noonoo: a fresh check refuses the held ${ncv_held##*/} and leaves it in place" "1 yes" \
      "$(ncv_tool verb clean "$ncv_held" >"$ncv/held.txt" 2>&1; echo $?) $([ -e "$ncv_held" ] && echo yes || echo no)"
  done
  for ncv_pid in $ncv_pids; do
    kill "$ncv_pid" 2>/dev/null; wait "$ncv_pid" 2>/dev/null
    procs=$(printf '%s' "$procs" | sed "s/ $ncv_pid//")
  done
fi

# Cleanup and Undo on the stale ones the fresh check allows: Clang now, the download rows once #319 lands.
for ncv_live in "$ncv_fresh_google" "$ncv_fresh_codex" "$ncv_fresh_colima" "$ncv_fresh_clang"; do
  check "noonoo: a fresh check keeps the recently written ${ncv_live##*/}" "1 yes" \
    "$(ncv_tool verb clean "$ncv_live" >"$ncv/fresh.txt" 2>&1; echo $?) $([ -e "$ncv_live" ] && echo yes || echo no)"
done
ncv_rids=
for ncv_free in "$ncv_stale_clang" "$ncv_var_clang"; do
  ncv_status=0
  ncv_tool verb clean "$ncv_free" --json >"$ncv/clean.json" 2>"$ncv/clean.err" || ncv_status=$?
  check "noonoo: the stale ${ncv_free#"$ncv_root"} moves to the fixture Trash with Undo" "0 True no" \
    "$ncv_status $(json 'j[0]["ok"] and j[0]["canRestore"]' <"$ncv/clean.json") $([ -e "$ncv_free" ] && echo yes || echo no)"
  [ "$ncv_status" = 0 ] || cat "$ncv/clean.err" >&2
  ncv_rids="$ncv_rids $(json 'j[0]["rid"]' <"$ncv/clean.json")"
done
ncv_list
ncv_after=$(ncv_bytes)
# The held Clang cache was let go above, so it is the only stale Clang cache left.
check "noonoo: after cleanup the Clang row finds only the cache that was held" "$ncv_held_clang" \
  "$(python3 -c 'import json,sys
print(" ".join(i["path"] for i in json.load(open(sys.argv[1]))["items"] if i["kindID"]=="clang-module-cache" and i["state"]!="live"))' "$ncv/list.json")"
echo "  bytes found after cleanup (google codex colima clang): $ncv_after"
for ncv_rid in $ncv_rids; do
  check "noonoo: Undo of $ncv_rid succeeds" 0 "$(ncv_tool verb clean --undo "$ncv_rid" >"$ncv/undo.txt" 2>&1; echo $?)"
done
check "noonoo: Undo puts both Clang caches back with their contents" "yes yes" \
  "$([ -f "$ncv_stale_clang/SDK/a.pcm" ] && echo yes || echo no) $([ -f "$ncv_var_clang/SDK/b.pcm" ] && echo yes || echo no)"
ncv_list
echo "  bytes found after Undo (google codex colima clang): $(ncv_bytes)"
