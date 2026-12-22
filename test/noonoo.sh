# ===== Noo-Noo: the clutter catalog, its walls, removal with undo, and disk trends, issues #28, #29 and #30 =====
# Sourced by test.sh after core. Builds the Noo-Noo fixture tool with the permissions and window CLI under -DMM_TESTS.
# Fixtures only, all inside $MINMACS_HOME/nn<pid>.noindex. These include a stand-in for / under root/, a git repo
# with a worktree, caches, simulator Devices, agent scratch, temp families and transcripts.
# The tool runs with its own MINMACS_HOME, the nn folder, and MINMACS_CLUTTER_ROOT inside it, so it never reads the
# person's files. Tool commands run only the fake xcrun in $MINMACS_TOOLS. With MINMACS_HOME set, MMUndo moves items
# into $nn/Trash, never the person's Trash, and every check that moves one restores it. Cleanup stops only the pid
# this section started.

# RUNNER_TEMP can be indexed. A Spotlight worker opening a fixture cache makes Noo-Noo keep it as in use.
nn=$MINMACS_HOME_P/nn$$.noindex
nnr="$nn/root"; nnh="$nnr/home"
mkdir -p "$nn/tools" "$nnh" "$nn/claude/projects" "$nn/codex"
nn_tab=$(printf '\t')

nn_cc="clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS -ISources"
# shellcheck disable=SC2046
$nn_cc $(find Sources/Core Sources/UI Sources/CLI Sources/Experts/NooNoo -name '*.m' | LC_ALL=C sort) \
  Sources/Shell/MMPermsCLI.m Sources/Shell/MMPermsController.m Sources/Shell/MMWindowCLI.m \
  Sources/Shell/MMWindowFeed.m Sources/Shell/MMWindowRows.m Sources/Shell/MMWindowRestFeed.m Sources/Shell/MMWindowRules.m \
  Sources/Shell/MMWindowJSON.m Sources/Shell/MMWindowInsides.m Sources/Shell/MMWindowAgent.m Sources/Shell/MMWindowMenu.m test/noonoo/tool.m \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  -o "$nn/tool" >"$nn/build.log" 2>&1
nn_r=$?
check "noonoo: the test tool builds" 0 "$nn_r"
check "noonoo: Core and the expert have no warnings under -Wextra" 0 "$(grep -c 'warning:' "$nn/build.log")"
[ "$nn_r" = 0 ] || tail -20 "$nn/build.log"
cp test/noonoo/fake-xcrun.sh "$nn/tools/xcrun" && chmod +x "$nn/tools/xcrun"

echo "-- the catalog as data"
nn_rows=$(ls registry/clutter/*.json | wc -l | tr -d ' ')
check "noonoo: the catalog ships the 52 research rows and NN's extra signatures" yes "$([ "$nn_rows" -ge 52 ] && echo yes || echo no)"
python3 test/noonoo/validate_clutter.py registry/clutter/*.json >"$nn/validate.log" 2>&1
check "noonoo: every clutter row passes the schema and the catalog rules" 0 "$?"
mkdir -p "$nn/prose"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["never"]=["tracked by git"]; json.dump(r,open(sys.argv[2],"w"))' registry/clutter/dist-build.json "$nn/prose/dist-build.json"
python3 test/noonoo/validate_clutter.py "$nn/prose/dist-build.json" >"$nn/prose.log" 2>&1
check "noonoo: the validator refuses a never entry that is prose, not a path" 1 "$?"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["id"]="dup-title"; r["title"]=json.load(open(sys.argv[2]))["title"]; r.pop("collapse",None); json.dump(r,open(sys.argv[3],"w"))' registry/clutter/dist-build.json registry/clutter/private-tmp.json "$nn/prose/dup-title.json"
python3 test/noonoo/validate_clutter.py registry/clutter/private-tmp.json "$nn/prose/dup-title.json" >"$nn/dup-title.log" 2>&1
check "noonoo: the validator refuses two rows with one title" 1 "$?"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["minAge"]=True; json.dump(r,open(sys.argv[2],"w"))' registry/clutter/dist-build.json "$nn/prose/dist-build.json"
python3 test/noonoo/validate_clutter.py "$nn/prose/dist-build.json" >"$nn/bool-number.log" 2>&1
check "noonoo: the validator refuses true for minAge" "1 1" "$? $(grep -c 'row.minAge: expected number' "$nn/bool-number.log")"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["family"]={"minMember":3}; json.dump(r,open(sys.argv[2],"w"))' registry/clutter/dist-build.json "$nn/prose/dist-build.json"
python3 test/noonoo/validate_clutter.py "$nn/prose/dist-build.json" >"$nn/family-typo.log" 2>&1
check "noonoo: the validator refuses a family key it does not know, such as minMember" "1 1" "$? $(grep -c '^FAIL' "$nn/family-typo.log")"
mkdir -p "$nn/prose/list"
printf '[]\n' >"$nn/prose/list/empty-list.json"
cp registry/clutter/dist-build.json "$nn/prose/list/dist-build.json"
python3 test/noonoo/validate_clutter.py "$nn/prose/list/empty-list.json" "$nn/prose/list/dist-build.json" >"$nn/list-row.log" 2>&1
check "noonoo: the validator refuses a row that is a list, with no traceback, and goes on to the next row" "1 1 0 1" \
  "$? $(grep -c '^FAIL .*empty-list.json' "$nn/list-row.log") $(grep -c 'Traceback' "$nn/list-row.log") $(grep -c '^ok .*dist-build.json' "$nn/list-row.log")"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["dryRun"]="--dry-run"; json.dump(r,open(sys.argv[2],"w"))' registry/clutter/go-mod-cache.json "$nn/prose/go-mod-cache.json"
python3 test/noonoo/validate_clutter.py "$nn/prose/go-mod-cache.json" >"$nn/dryrun-string.log" 2>&1
check "noonoo: the validator refuses a tool row whose dryRun is a string, not a list" "1 1" "$? $(grep -c '^FAIL' "$nn/dryrun-string.log")"
mkdir -p "$nn/prose/type"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["every"]="3600"; json.dump(r,open(sys.argv[2],"w"))' registry/clutter/go-mod-cache.json "$nn/prose/type/go-mod-cache.json"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["paths"]=[5]; json.dump(r,open(sys.argv[2],"w"))' registry/clutter/dist-build.json "$nn/prose/type/dist-build.json"
cp registry/clutter/private-tmp.json "$nn/prose/type/private-tmp.json"
python3 test/noonoo/validate_clutter.py "$nn/prose/type/go-mod-cache.json" "$nn/prose/type/dist-build.json" "$nn/prose/type/private-tmp.json" >"$nn/wrong-type.log" 2>&1
check "noonoo: the validator refuses every as a string and paths [5], with no traceback, and goes on to the next row" "1 2 0 1" \
  "$? $(grep -c '^FAIL' "$nn/wrong-type.log") $(grep -c 'Traceback' "$nn/wrong-type.log") $(grep -c '^ok .*private-tmp.json' "$nn/wrong-type.log")"
check "noonoo: the app bundle ships every clutter row" "$nn_rows" "$(ls "$APP/Contents/Resources/registry/clutter" 2>/dev/null | wc -l | tr -d ' ')"
check "noonoo: the research rows are all in the catalog" 0 "$(python3 - <<'PY'
import json, os
t = open('docs/2.0/research/D-clutter.md').read()
rows = json.loads(t.split('## Catalog as JSON')[1].split('```json')[1].split('```')[0])
print(sum(not os.path.exists('registry/clutter/%s.json' % r['id']) for r in rows))
PY
)"

echo "-- nothing deletes for good, nothing scans on the tick"
check "noonoo: no permanent delete in the catalog, the actions or the expert" 0 \
  "$(grep -nE 'removeItemAt|unlink\(|rmdir\(|emptyTrash|rm -rf|RemoveAll' Sources/Core/Know/MMClutter.m Sources/Core/Act/MMClutterAct.m Sources/Experts/NooNoo/*.m | grep -c .)"
check "noonoo: the expert never walks, sizes or reads folders itself" 0 \
  "$(grep -nE 'MMSizer|fts_open|getattrlistbulk|contentsOfDirectory|enumeratorAtPath|MMOpenUnder|scanKinds' Sources/Experts/NooNoo/*.m | grep -c .)"
check "noonoo: the fact source only reads the last scan's items" 1 \
  "$(grep -cE 'MMClutterCatalog.shared.items' Sources/Core/MMCore.m)"
check "noonoo: the fact source and the Senses tick never scan clutter" 0 \
  "$(grep -nE 'scanDue|\] scan\]|scanKinds' Sources/Core/MMCore.m Sources/Core/Senses/*.m Sources/Core/Graph/*.m | grep -c .)"
check "noonoo: the scan timer runs on Core's labeled clutter queue" "1 1" \
  "$(grep -c '_timer = MMTimer(q' Sources/Core/Know/MMClutter.m) $(grep -c 'dispatch_queue_t q = MMQueue(@"core", @"clutter"' Sources/Core/Know/MMClutter.m)"
check "noonoo: Scan Now in the menu hands the scan to that queue" 2 \
  "$(grep -c 'dispatch_async(MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY)' Sources/Experts/NooNoo/MMNooNooExpert.m)"

check "noonoo: the mode's Cleaned Up notification never says a thing was deleted" "0 1" \
  "$(sed -n '/Cleaned Up %@/,/MMNotify(kExpert, title, body/p' Sources/Experts/NooNoo/MMNooNooExpert.m | grep -v '^ *//' | grep -ci 'deleted') $(sed -n '/Cleaned Up %@/,/MMNotify(kExpert, title, body/p' Sources/Experts/NooNoo/MMNooNooExpert.m | grep -c 'restore --list')"

echo "-- fixtures"
nn_git() { GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.com GIT_COMMITTER_NAME=fixture \
  GIT_COMMITTER_EMAIL=fixture@example.com git "$@" >/dev/null 2>&1; }
nn_old() { find "$@" -exec touch -h -t 202601010000 {} + 2>/dev/null; }
nn_main="$nn/code/acme"; nn_wt="$nn/code/acme.wt/feat"
mkdir -p "$nn_main/dist"
printf '{"name":"acme"}\n' >"$nn_main/package.json"
printf '{"lockfileVersion": 3}\n' >"$nn_main/package-lock.json"   # what proves npm can rebuild node_modules
printf 'built\n' >"$nn_main/dist/app.js"
nn_git -c init.defaultBranch=main init -q "$nn_main"
nn_git -C "$nn_main" add package.json package-lock.json dist/app.js
nn_git -C "$nn_main" commit -qm first
nn_git -C "$nn_main" worktree add -q -b feat "$nn_wt"
mkdir -p "$nn_main/node_modules/left-pad" "$nn_wt/node_modules/left-pad/lib" "$nn_wt/.next/cache" "$nn_wt/node_modules/inner/dist"
printf 'module.exports = 1\n' >"$nn_main/node_modules/left-pad/index.js"
dd if=/dev/urandom of="$nn_wt/node_modules/left-pad/lib/big.bin" bs=1024 count=512 2>/dev/null
printf 'x\n' >"$nn_wt/node_modules/inner/dist/i.js"
printf 'module.exports = {}\n' >"$nn_wt/next.config.js"
printf 'page\n' >"$nn_wt/.next/cache/page.html"
nn_sum=$(cd "$nn_wt/node_modules" && find . -type f -exec md5 -q {} + | sort | md5 -q)

mkdir -p "$nnh/Library/Caches/pip/http" "$nnh/.npm/_cacache" "$nnh/.Trash" "$nnh/Documents" "$nnh/Library/Caches/random-app"
dd if=/dev/zero of="$nnh/Library/Caches/pip/http/wheel.bin" bs=1048576 count=8 2>/dev/null
printf 'idx\n' >"$nnh/.npm/_cacache/index"
printf 'trashed\n' >"$nnh/.Trash/old.txt"
printf 'notes\n' >"$nnh/Documents/notes.txt"
printf 'cache\n' >"$nnh/Library/Caches/random-app/c"
ln -s "$nnh/Documents" "$nnh/Library/Caches/pip/docs-link"
mkdir -p "$nnh/Library/Application Support/Cursor/User/globalStorage" "$nnh/Library/Application Support/Cursor/Cache"
printf 'state\n' >"$nnh/Library/Application Support/Cursor/User/globalStorage/state.vscdb"
printf 'c\n' >"$nnh/Library/Application Support/Cursor/Cache/c"

# Update downloads Sparkle left, issue #87: an old and a new one for an app with no row of its own, and an old one
# inside the cache folder that the cmux row names whole.
nn_sp="$nnh/Library/Caches/com.example.app/org.sparkle-project.Sparkle/PersistentDownloads"
mkdir -p "$nn_sp/aB3xK9old" "$nn_sp/Zq81mNnew"
dd if=/dev/zero of="$nn_sp/aB3xK9old/App.zip" bs=1024 count=256 2>/dev/null
printf 'zip\n' >"$nn_sp/Zq81mNnew/App.zip"
nn_cm="$nnh/Library/Caches/com.cmuxterm.app"
nn_cmd="$nn_cm/org.sparkle-project.Sparkle/PersistentDownloads/Old11111"
mkdir -p "$nn_cmd" "$nn_cm/data"
dd if=/dev/zero of="$nn_cmd/cmux.zip" bs=1048576 count=2 2>/dev/null
dd if=/dev/zero of="$nn_cm/data/blob" bs=1048576 count=1 2>/dev/null
nn_old "$nn_sp/aB3xK9old" "$nn_cm"

nn_pg="$nnr/opt/homebrew/var/postgresql@16"
mkdir -p "$nn_pg/base/16384"
printf '16\n' >"$nn_pg/PG_VERSION"
dd if=/dev/zero of="$nn_pg/base/16384/1259" bs=1024 count=64 2>/dev/null
mkdir -p "$nn_pg/pg_tblspc" "$nn/pg-socket"
# Issue #90, as barkpark's scripts/reap-test-databases.sh judges: 16388 is named after the worktree feat, which exists;
# 16389 after a worktree that is gone; 16390 too, but it is connected; 16391 was written 30 hours ago; 16392 is no
# test database; 16393 has a _wt_ name with no slug; 16394 has a character the query's pattern refuses.
for nn_oid in 16385 16386 16387 16388 16389 16390 16391 16392 16393 16394; do
  mkdir -p "$nn_pg/base/$nn_oid"; dd if=/dev/zero of="$nn_pg/base/$nn_oid/1259" bs=1024 count=64 2>/dev/null
done
nn_old "$nn_pg/base/16384" "$nn_pg/base/16385" "$nn_pg/base/16386" "$nn_pg/base/16388" "$nn_pg/base/16389" \
  "$nn_pg/base/16390" "$nn_pg/base/16392" "$nn_pg/base/16393" "$nn_pg/base/16394"
find "$nn_pg/base/16391" -exec touch -h -t "$(date -v-30H +%Y%m%d%H%M)" {} + 2>/dev/null
printf '1\n%s\n1\n5432\n%s\n' "$nn_pg" "$nn/pg-socket" >"$nn_pg/postmaster.pid"
cat >"$nn/tools/psql" <<'SH'
#!/bin/sh
# A fixture response with an idle old database, a connected old one, a recent one and the issue #90 cases. A file
# beside the socket folder makes it fail (pg-fail), answer what is not JSON (pg-garbage) or name another data folder
# (pg-otherdir).
[ "$1 $2 $3 $4" = "-X -w -At -h" ] || exit 2
case "$5" in */pg-socket) ;; *) exit 2 ;; esac
[ "$PGPASSFILE" = /dev/null ] || exit 2
case "${11}" in *pg_stat_activity*pg_database*barkpark_*cloud_*test_*) ;; *) exit 2 ;; esac
d="${5%/pg-socket}"
[ -e "$d/pg-fail" ] && { echo 'psql: error: connection to server failed' >&2; exit 2; }
[ -e "$d/pg-garbage" ] && { printf 'barkpark_cloud_test_wt_gone_tree_9z8y|16389|f\n'; exit 0; }
[ -e "$d/pg-otherdir" ] && d="$d/elsewhere"
printf '{"dataDirectory":"%s/root/opt/homebrew/var/postgresql@16","databases":[' "$d"
printf '%s' '{"oid":16384,"name":"barkpark_test_old","connected":false},'
printf '%s' '{"oid":16385,"name":"barkpark_test_connected","connected":true},'
printf '%s' '{"oid":16386,"name":"bench","connected":false},'
printf '%s' '{"oid":16387,"name":"barkpark_test_recent","connected":false},'
printf '%s' '{"oid":16388,"name":"barkpark_test_wt_feat_1a2b3c","connected":false},'
printf '%s' '{"oid":16389,"name":"barkpark_cloud_test_wt_gone_tree_9z8y","connected":false},'
printf '%s' '{"oid":16390,"name":"barkpark_test_wt_gone_tree_9z8y","connected":true},'
printf '%s' '{"oid":16391,"name":"barkpark_test_lane_30h","connected":false},'
printf '%s' '{"oid":16392,"name":"myapp_dev","connected":false},'
printf '%s' '{"oid":16393,"name":"barkpark_test_wt_nohash","connected":false},'
printf '%s\n' '{"oid":16394,"name":"barkpark_test_bad name","connected":false}]}'
SH
chmod +x "$nn/tools/psql"

nn_dev="$nnh/Library/Developer/CoreSimulator/Devices"
nn_gone=11111111-2222-3333-4444-555555555555; nn_keep=66666666-7777-8888-9999-AAAAAAAAAAAA
mkdir -p "$nn_dev/$nn_gone/data" "$nn_dev/$nn_keep/data"
printf 'old phone\n' >"$nn_dev/$nn_gone/data/app.db"; : >"$nn_dev/$nn_gone/unavailable"
printf 'phone\n' >"$nn_dev/$nn_keep/data/app.db"

nn_dead=0b1d2c3e-0000-4000-8000-00000000dead; nn_live=5e55a0b1-0000-4000-8000-00000000beef
nn_scr="$nnr/private/tmp/claude-501/-code-acme"
mkdir -p "$nn_scr/$nn_dead/scratchpad/run" "$nn_scr/$nn_live/scratchpad/new" "$nn/claude/projects/-code-acme"
printf 'scratch\n' >"$nn_scr/$nn_dead/scratchpad/run/out.txt"
printf 'scratch\n' >"$nn_scr/$nn_live/scratchpad/new/out.txt"
printf '{}\n' >"$nn/claude/projects/-code-acme/$nn_live.jsonl"
printf '{}\n' >"$nn/claude/projects/-code-acme/$nn_dead.jsonl"
nn_old "$nn_scr/$nn_dead" "$nn/claude/projects/-code-acme/$nn_dead.jsonl"

nn_T="$nnr/private/var/folders/ab/cdef/T"
for s in a1B2c3 d4E5f6 g7H8i9 j1K2l3 m4N5o6 p7Q8r9; do mkdir -p "$nn_T/mv-test-$s"; done
for s in a1B2c3 d4E5f6 g7H8i9 j1K2l3 m4N5o6 p7Q8r9; do mkdir -p "$nn_T/com.apple.launchd.$s"; done
for s in a1B2c3 d4E5f6 g7H8i9 j1K2l3 m4N5o6; do mkdir -p "$nn_T/fresh-run-$s"; done
# Issue #86: five folders named after a port are a family, and five with a 3-digit tail are not.
for s in 9391 9392 9393 9394 9395; do mkdir -p "$nn_T/dev-chrome-$s"; printf 'x\n' >"$nn_T/dev-chrome-$s/f"; done
for s in 101 102 103 104 105; do mkdir -p "$nn_T/build-out-$s"; printf 'x\n' >"$nn_T/build-out-$s/f"; done
nn_old "$nn_T"/mv-test-* "$nn_T"/com.apple.launchd.* "$nn_T"/dev-chrome-* "$nn_T"/build-out-*
nn_clone="$nnr/private/var/folders/ab/cdef/X/com.google.Chrome.code_sign_clone/code_sign_clone.Ab12Cd"
mkdir -p "$nn_clone/Contents"; printf 'bin\n' >"$nn_clone/Contents/Chrome"
nn_old "$nn_clone"
mkdir -p "$nnr/System/Library/Caches"; printf 'sys\n' >"$nnr/System/Library/Caches/x"
mkdir -p "$nnr/Library/Caches/shared"; printf 'lib\n' >"$nnr/Library/Caches/shared/x"

nn_env() { MINMACS_HOME="$nn" MINMACS_CLUTTER_ROOT="$nnr" MINMACS_CLUTTER_ROWS="${nn_rowdirs:-$ROOT/registry/clutter}" MINMACS_TOOLS="$nn/tools" NN_FULL_DISK="${nn_disk:-1}" \
           CLAUDE_CONFIG_DIR="$nn/claude" CODEX_HOME="$nn/codex" NN_PROJECTS="${nn_projects:-$nn_main:$nn_wt}" NN_MERGED="${nn_merged:-$nn_wt}" "$@"; }
nnt() { nn_env "$nn/tool" "$@"; }
# One field of the item at a path in `clutter list --json`, or absent.
nn_item() { nnt verb clutter list --json 2>/dev/null | python3 -c "
import json,sys; j=json.load(sys.stdin)
m=[i for i in j['items'] if i['path']==sys.argv[1]]
print(m[0].get(sys.argv[2],'') if m else 'absent')" "$1" "$2"; }
nn_undo() { nnt undo | python3 -c "import json,sys; j=json.load(sys.stdin); print($1)" "${2:-}"; }

if [ "$nn_r" = 0 ]; then
  echo "-- no root, no scan"
  check "noonoo: with MINMACS_HOME and no clutter root the tool refuses to run" 9 \
    "$(MINMACS_HOME="$nn" MINMACS_CLUTTER_ROOT= "$nn/tool" scan >/dev/null 2>&1; echo $?)"
  check "noonoo: a clutter root outside MINMACS_HOME is refused" 9 \
    "$(MINMACS_HOME="$nn" MINMACS_CLUTTER_ROOT=/private/tmp "$nn/tool" scan >/dev/null 2>&1; echo $?)"

  echo "-- elevated scopes"
  nnt scan >/dev/null 2>&1
  check "noonoo: opted-out scans leave the Trash and temp files unmeasured" "absent absent" \
    "$(nn_item "$nnh/.Trash" section) $(nn_item "$nn_scr/$nn_dead" section)"
  nnt opt-in trash on
  (nn_disk=0; nnt scan >/dev/null 2>&1)
  check "noonoo: opt-in without Full Disk Access leaves the Trash unmeasured" absent "$(nn_item "$nnh/.Trash" section)"
  nnt opt-in temp on

  echo "-- the scan"
  nn_count=$(nnt scan 2>/dev/null)
  check "noonoo: the scan finds the fixture items" yes "$([ "${nn_count:-0}" -ge 12 ] && echo yes || echo no)"
  nn_list=$(nnt verb clutter list --json 2>/dev/null)
  printf '%s' "$nn_list" >"$nn/list.json"
  check "noonoo: node_modules of a squash-merged worktree is a finished project" "finished squash-merged" \
    "$(nn_item "$nn_wt/node_modules" section) $(nn_item "$nn_wt/node_modules" ownerState)"
  check "noonoo: the worktree's .next is a finished project too" finished "$(nn_item "$nn_wt/.next" section)"
  check "noonoo: dist inside node_modules is never its own item" absent "$(nn_item "$nn_wt/node_modules/inner/dist" section)"
  check "noonoo: node_modules of the active main checkout sits with caches" caches "$(nn_item "$nn_main/node_modules" section)"
  check "noonoo: a dist folder git tracks is kept" "kept git tracks it, so it is part of the project" \
    "$(nn_item "$nn_main/dist" section) $(nn_item "$nn_main/dist" why)"
  check "noonoo: the pip cache is a cache" "caches cache" "$(nn_item "$nnh/Library/Caches/pip" section) $(nn_item "$nnh/Library/Caches/pip" class)"
  check "noonoo: the simulator Devices folder is a tool row" "caches tool" "$(nn_item "$nn_dev" section) $(nn_item "$nn_dev" class)"
  check "noonoo: a dead session's scratch is a leftover" leftovers "$(nn_item "$nn_scr/$nn_dead" section)"
  check "noonoo: a live session's scratch stays, by its transcript" "kept its transcript was written in the last 30 minutes" \
    "$(nn_item "$nn_scr/$nn_live" section) $(nn_item "$nn_scr/$nn_live" why)"
  check "noonoo: six old mktemp siblings are one family leftover" "leftovers 6" \
    "$(nn_item "$nn_T/mv-test-*" section) $(nn_item "$nn_T/mv-test-*" members)"
  check "noonoo: com.apple. siblings never form a family" absent "$(nn_item "$nn_T/com.apple.launchd.*" section)"
  check "noonoo: five old folders named after a port form a family, and their files keep them" "kept 5" \
    "$(nn_item "$nn_T/dev-chrome-*" section) $(nn_item "$nn_T/dev-chrome-*" members)"
  check "noonoo: a 3-digit tail is no suffix, so those five form no family" absent "$(nn_item "$nn_T/build-out-*" section)"
  check "noonoo: a family written just now stays" "kept" "$(nn_item "$nn_T/fresh-run-*" section)"
  # DESIGN rule 16: only the window shows a row's items as one. The CLI keeps each family and each item apart.
  check "noonoo: clutter list keeps every family its own item, and says nothing of a collapsed row" "3 0" \
    "$(printf '%s' "$nn_list" | python3 -c "
import json,sys; j=json.load(sys.stdin); t=sys.argv[1]
print(len([i for i in j['items'] if i['path'] in (t+'/mv-test-*', t+'/dev-chrome-*', t+'/fresh-run-*')]), len([i for i in j['items'] if 'collapsed' in i]))" "$nn_T")"
  check "noonoo: a Chrome code-sign clone nothing holds open is a leftover" leftovers "$(nn_item "$nn_clone" section)"
  check "noonoo: Claude Code transcripts are data, kept with their owner's setting" "kept data" \
    "$(nn_item "$nn/claude/projects/-code-acme" section) $(nn_item "$nn/claude/projects/-code-acme" class)"
  check "noonoo: an old update download Sparkle left is a leftover on its own row, issue #87" "leftovers sparkle-downloads" \
    "$(nn_item "$nn_sp/aB3xK9old" section) $(nn_item "$nn_sp/aB3xK9old" kindID)"
  check "noonoo: a download written just now stays" "kept" "$(nn_item "$nn_sp/Zq81mNnew" section)"
  check "noonoo: a download inside a cache folder another row names whole is its own item too" "leftovers sparkle-downloads" \
    "$(nn_item "$nn_cmd" section) $(nn_item "$nn_cmd" kindID)"
  check "noonoo: and the row of the whole folder counts only the rest, so no byte is counted twice" "yes yes" \
    "$(printf '%s' "$nn_list" | python3 -c "
import json,sys; j=json.load(sys.stdin); M=1048576
by={i['path']:i for i in j['items']}
o=by.get(sys.argv[1],{}); d=by.get(sys.argv[2],{})
print('yes' if M <= o.get('freed',0) < 2*M else 'no', 'yes' if 2*M <= d.get('freed',0) < 3*M else 'no')" "$nn_cm" "$nn_cmd")"
  check "noonoo: a local Postgres data folder is data, kept with its owner's setting, issue #90" "kept data yes" \
    "$(nn_item "$nn_pg" section) $(nn_item "$nn_pg" class) $(nn_item "$nn_pg" why | grep -q dropdb && echo yes || echo no)"
  check "noonoo: old disconnected test and bench databases have their own sizes" \
    "barkpark_cloud_test_wt_gone_tree_9z8y:65536 barkpark_test_old:65536 bench:65536" \
    "$(printf '%s' "$nn_list" | json '" ".join(sorted(i["databaseName"] + ":" + str(i["allocated"]) for i in j["items"] if "databaseName" in i and "action" not in i))')"
  check "noonoo: a test database whose worktree is gone says so, issue #90" "kept yes" \
    "$(nn_item "$nn_pg/base/16389" section) $(nn_item "$nn_pg/base/16389" why | grep -q '^No checkout MinMacs knows has the folder name' && echo yes || echo no)"
  check "noonoo: a lane database says nothing of a worktree, and waits two days" "yes no" \
    "$(nn_item "$nn_pg/base/16384" why | grep -q 'over two days ago$' && echo yes || echo no) $(nn_item "$nn_pg/base/16384" why | grep -q worktree && echo yes || echo no)"
  check "noonoo: kept in the data folder: live worktree, connected, 30 hours old, unknown name, no slug, odd name" \
    "absent absent absent absent absent absent" \
    "$(for o in 16388 16390 16391 16392 16393 16394; do printf '%s ' "$(nn_item "$nn_pg/base/$o" section)"; done | sed 's/ $//')"
  check "noonoo: the data folder's row counts the databases whose worktree is gone" yes \
    "$(nn_item "$nn_pg" why | grep -q '1 test database named after a worktree that is gone is listed on its own$' && echo yes || echo no)"
  check "noonoo: clutter names a disconnected database and shows its allocation" 1 \
    "$(nnt verb clutter list 2>/dev/null | grep -Ec '^ +barkpark_test_old +64 KB on disk · no connections$')"
  check "noonoo: clean with no target is a usage error" "2 yes" \
    "$(nnt verb clean --dry-run 2>"$nn/u.txt" >/dev/null; echo $?) $(grep -q '^usage: minmacs clean' "$nn/u.txt" && echo yes || echo no)"
  mkdir -p "$nn/cold"
  check "noonoo: clean with no target and no --dry-run exits 2 with the usage" "2 yes" \
    "$(MINMACS_HOME="$nn/cold" MINMACS_COLD=1 MINMACS_ROOTS="$nn/cold" "$BIN" clean 2>"$nn/u2.txt" >/dev/null; echo $?) $(grep -q '^usage: minmacs clean' "$nn/u2.txt" && echo yes || echo no)"
  check "noonoo: clean --command with no target is a usage error" 2 "$(nnt verb clean --command --dry-run >/dev/null 2>&1; echo $?)"
  check "noonoo: clean refuses it and leaves every file" "1 16" "$(nnt verb clean "$nn_pg" >/dev/null 2>&1; echo $?) $(cat "$nn_pg/PG_VERSION" 2>/dev/null)"
  check "noonoo: the Trash is reported and never acted on" "kept  yes" \
    "$(nn_item "$nnh/.Trash" section) $(nn_item "$nnh/.Trash" action) $(printf '%s' "$nn_list" | json '"yes" if j["trashBytes"] > 0 else "no"')"
  (nn_disk=-1; nnt scan >/dev/null 2>&1)
  check "noonoo: losing verified Full Disk Access removes the old measurement" absent "$(nn_item "$nnh/.Trash" section)"
  nnt scan >/dev/null 2>&1
  . ./test/noonoo/elevated.sh
  check "noonoo: status warns below 10 GB, including a full data volume" "1 1 0" \
    "$(NN_DATA_VOLUME_FREE=0 nnt verb status 2>/dev/null | grep -c 'Warning:.*free on the data volume') $(NN_DATA_VOLUME_FREE=9999999999 nnt verb status 2>/dev/null | grep -c 'Warning:.*free on the data volume') $(NN_DATA_VOLUME_FREE=10000000000 nnt verb status 2>/dev/null | grep -c 'Warning:.*free on the data volume')"
  check "noonoo: status JSON exposes the disk space warning" 1 \
    "$(NN_DATA_VOLUME_FREE=0 nnt verb status --json 2>/dev/null | json 'sum("free on the data volume" in warning for warning in j.get("warnings", []))')"
  check "noonoo: sizes are what deleting frees, from the Sizer" yes \
    "$(printf '%s' "$nn_list" | json '"yes" if [i for i in j["items"] if i["path"].endswith("Caches/pip")][0]["freed"] >= 8*1048576 else "no"')"

  echo "-- which checkouts a working agent keeps, issue #91"
  # One field of the item at a path, with a working agent session in a folder, and as a process when a pid is given.
  nn_agent() { ( export NN_AGENT_CWD="$1" NN_AGENT_PID="$2"; nn_item "$3" "$4" ); }
  check "noonoo: an agent that works in a checkout keeps its node_modules" "kept an agent works in acme" \
    "$(nn_agent "$nn_main" "" "$nn_main/node_modules" section) $(nn_agent "$nn_main" "" "$nn_main/node_modules" keep)"
  mkdir -p "$nn_main/src"
  check "noonoo: so does one that works in a folder of the checkout" "kept an agent works in acme" \
    "$(nn_agent "$nn_main/src" "" "$nn_main/node_modules" section) $(nn_agent "$nn_main/src" "" "$nn_main/node_modules" keep)"
  check "noonoo: an agent started in the folder that holds the checkouts keeps none of them by that alone" "caches  finished " \
    "$(nn_agent "$nn/code" "" "$nn_main/node_modules" section) $(nn_agent "$nn/code" "" "$nn_main/node_modules" keep) $(nn_agent "$nn/code" "" "$nn_wt/node_modules" section) $(nn_agent "$nn/code" "" "$nn_wt/node_modules" keep)"
  check "noonoo: an agent in another checkout keeps nothing here" "caches" "$(nn_agent "$nn_wt" "" "$nn_main/node_modules" section)"
  (cd "$nn/code" && exec sh -c "cd '$nn_main' && sleep 60; :" 2>/dev/null) &
  nn_runner=$!; procs="$procs $nn_runner"
  sleep 0.3
  check "noonoo: started above, it keeps the checkout one of its processes runs in" "kept an agent started in code runs a process in acme" \
    "$(nn_agent "$nn/code" "$nn_runner" "$nn_main/node_modules" section) $(nn_agent "$nn/code" "$nn_runner" "$nn_main/node_modules" keep)"
  check "noonoo: and no other checkout" "finished" "$(nn_agent "$nn/code" "$nn_runner" "$nn_wt/node_modules" section)"
  # Issue #101: under a root that is a link the index keeps each checkout by the link's path, while the session and the
  # kernel name the agent's folder and the scan names the cache by the resolved one. Before, Noo-Noo found no checkout
  # for the cache: an agent started in the folder above kept every checkout, and the merged worktree's cache lost its
  # finished. Keeps went the safe way, but not the plain root's way.
  ln -s "$nn/code" "$nn/linkroot"
  nn_lk() { ( nn_projects="$nn/linkroot/acme:$nn/linkroot/acme.wt/feat"; nn_merged="$nn/linkroot/acme.wt/feat"; nn_agent "$@" ); }
  check "noonoo: under a root that is a link, an agent in a checkout keeps its node_modules" "kept an agent works in acme" \
    "$(nn_lk "$nn_main/src" "" "$nn_main/node_modules" section) $(nn_lk "$nn_main/src" "" "$nn_main/node_modules" keep)"
  check "noonoo: and so does one that runs a process in it" "kept an agent started in code runs a process in acme" \
    "$(nn_lk "$nn/code" "$nn_runner" "$nn_main/node_modules" section) $(nn_lk "$nn/code" "$nn_runner" "$nn_main/node_modules" keep)"
  check "noonoo: and neither keeps the other checkout" "finished finished" \
    "$(nn_lk "$nn_main/src" "" "$nn_wt/node_modules" section) $(nn_lk "$nn/code" "$nn_runner" "$nn_wt/node_modules" section)"
  pkill -P "$nn_runner" 2>/dev/null; kill "$nn_runner" 2>/dev/null

  echo "-- a file held open keeps its folder"
  (exec 3<"$nn_clone/Contents/Chrome"; exec sleep 60) &
  nn_holder=$!; procs="$procs $nn_holder"
  sleep 0.3
  nnt scan >/dev/null 2>&1
  check "noonoo: a clone a running process holds open stays" "kept a running process has a file open in it" \
    "$(nn_item "$nn_clone" section) $(nn_item "$nn_clone" why)"
  check "noonoo: clean refuses it while the file is open" 1 "$(nnt verb clean "$nn_clone" >/dev/null 2>&1; echo $?)"
  check "noonoo: a dry run of it says keeps and exits 1, as the real run would" "1 yes" \
    "$(nnt verb clean "$nn_clone" --dry-run >"$nn/k.txt" 2>/dev/null; echo $?) $(grep -q '^keeps ' "$nn/k.txt" && echo yes || echo no)"
  kill "$nn_holder" 2>/dev/null; wait "$nn_holder" 2>/dev/null
  nnt scan >/dev/null 2>&1
  check "noonoo: once the process ends the clone is a leftover again" leftovers "$(nn_item "$nn_clone" section)"

  echo "-- the walls: nothing outside a listed row can be touched"
  nn_walls() { nnt verb clutter check "$1" >/dev/null 2>&1; echo $?; }
  nn_refused=0; nn_tried=0
  for p in /System/Library /system/library /Library/Caches /usr/local "$REAL_HOME" "$REAL_HOME/Documents" "$REAL_HOME/Library/Caches" /private/tmp /private/etc \
           "$nnr" "$nnh" "$nnh/Documents" "$nnh/Documents/notes.txt" "$nnh/Library" "$nnh/Library/Caches" "$nnh/Library/Caches/random-app" \
           "$nnh/Library/Caches/pip/docs-link" "$nnh/Library/Caches/pip/../pip" "$nnr/System/Library/Caches/x" "$nnr/Library/Caches/shared" \
           "$nnh/Library/Application Support/Cursor/User/globalStorage/state.vscdb" "$nnh/Library/Application Support/Cursor/User" \
           "$nnh/.Trash" "$nn/claude/projects/-code-acme" "$nn_main" "$nn_wt" "$nn_main/package.json" "$nn" "$nn_T" "$nnr/private/tmp"; do
    nn_tried=$((nn_tried+1))
    [ "$(nn_walls "$p")" = 1 ] && nn_refused=$((nn_refused+1))
  done
  check "noonoo: every protected or unlisted path is refused" "$nn_tried" "$nn_refused"
  check "noonoo: the wall names /System" "never: it is under /System, which MinMacs never touches" "$(nnt verb clutter check /System/Library 2>/dev/null)"
  check "noonoo: the wall ignores case" "never: it is under /System, which MinMacs never touches" "$(nnt verb clutter check /system/library 2>/dev/null)"
  check "noonoo: the home folder itself is refused" "never: it is the home folder or holds it" "$(nnt verb clutter check "$nnh" 2>/dev/null)"
  check "noonoo: an unlisted cache is refused" "never: no clutter row lists it" "$(nnt verb clutter check "$nnh/Library/Caches/random-app" 2>/dev/null)"
  check "noonoo: a symlink is refused" "never: it is a symlink, and MinMacs never follows one" "$(nnt verb clutter check "$nnh/Library/Caches/pip/docs-link" 2>/dev/null)"
  check "noonoo: a folder holding a never path is refused" "never: its owner keeps it, and the row says never" \
    "$(nnt verb clutter check "$nnh/Library/Application Support/Cursor/User" 2>/dev/null)"
  check "noonoo: a listed cache may go" "may go: the pip cache row lists it" "$(nnt verb clutter check "$nnh/Library/Caches/pip" 2>/dev/null)"
  check "noonoo: clutter show with no id prints the usage" 2 "$(nnt verb clutter show >/dev/null 2>&1; echo $?)"
  check "noonoo: clean and clutter show errors do not name the old app" "1 0 1 0" \
    "$(nnt verb clean /nope --dry-run >/dev/null 2>"$nn/e1.txt"; echo $?) $(grep -c 'noonoo:\|Noo-Noo' "$nn/e1.txt") $(nnt verb clutter show nope >/dev/null 2>"$nn/e2.txt"; echo $?) $(grep -c 'noonoo:\|Noo-Noo' "$nn/e2.txt")"
  # Every path in the fixture tree that the walls let through is one of the listed leaves, and nothing else.
  nnt walls "$nnr" | LC_ALL=C sort >"$nn/allowed.txt"
  nnt walls "$nn/code" | LC_ALL=C sort >>"$nn/allowed.txt"
  printf '%s\n' "$nn_main/node_modules" "$nn_wt/.next" "$nn_wt/node_modules" "$nnh/.npm/_cacache" \
    "$nnh/Library/Application Support/Cursor/Cache" "$nnh/Library/Caches/pip" "$nn_dev" "$nn_scr/$nn_dead" "$nn_scr/$nn_live" \
    "$nn_clone" \
    "$nn_cm" "$nn_cmd" "$nn_sp/aB3xK9old" "$nn_sp/Zq81mNnew" \
    $(cd "$nn_T" && ls -d fresh-run-* mv-test-* | sed "s|^|$nn_T/|") | LC_ALL=C sort >"$nn/expected.txt"
  check "noonoo: the walls let through exactly the listed leaves" "" "$(LC_ALL=C sort "$nn/allowed.txt" | diff - "$nn/expected.txt" | tr '\n' ' ')"
  nn_before=$(find "$nnr" "$nn/code" | LC_ALL=C sort | md5 -q)
  for p in "$nnh" "$nnh/Documents" "$nnr/System/Library/Caches/x" "$nnh/Library/Caches/random-app" "$nnh/Library/Caches/pip/docs-link" \
           "$nn_main/dist" "$nn_scr/$nn_live" "$nnh/Library/Application Support/Cursor/User/globalStorage/state.vscdb" "$nnr/System/Library" "$nnr"; do
    nnt verb clean "$p" >/dev/null 2>&1
  done
  check "noonoo: clean on protected, kept or unlisted paths changes nothing" "$nn_before" "$(find "$nnr" "$nn/code" | LC_ALL=C sort | md5 -q)"
  check "noonoo: no refused clean wrote an undo record" 0 "$(nn_undo 'len(j)')"

  echo "-- removal and undo"
  # Everything MinMacs removes keeps a way back, D2: the checks from here on are about the Trash and its undo. The
  # last block of this section checks that an old smart or delete in the pref changes nothing, on the same fixtures.
  nn_removal() { MINMACS_HOME="$nn" "$BIN" removal "$@" 2>/dev/null; }
  check "noonoo: the verb says trash" trash "$(nn_removal --json | json "j['removal']")"
  check "noonoo: a dry run sends node_modules to the Trash too, though its tool rebuilds it" yes \
    "$(nnt verb clean "$nn_wt/node_modules" --dry-run 2>/dev/null | grep -q 'node_modules to the Trash. Undo moves it back' && echo yes || echo no)"
  check "noonoo: a dry run sends a leftover to the Trash" yes \
    "$(nnt verb clean "$nn_scr/$nn_dead" --dry-run 2>/dev/null | grep -q 'to the Trash. Undo moves it back' && echo yes || echo no)"
  check "noonoo: a picked action rechecks the scope after it is switched off" "Temp cleanup is off in Elevated Settings" \
    "$(nnt recheck-with-scope-off "$nn_scr/$nn_dead" 2>/dev/null)"
  check "noonoo: a previously scanned temp item disappears with the scope off" absent "$(nn_item "$nn_scr/$nn_dead" section)"
  nnt opt-in temp on
  ln -s "$nnh/Documents" "$nn_scr/$nn_dead/scratchpad/personal"
  check "noonoo: a picked scratch folder with a link to personal files is refused" "1 notes" \
    "$(nnt verb clean "$nn_scr/$nn_dead" >/dev/null 2>&1; echo $?) $(cat "$nnh/Documents/notes.txt")"
  unlink "$nn_scr/$nn_dead/scratchpad/personal"
  nn_old "$nn_scr/$nn_dead"
  check "noonoo: a dry run of a Trash item of two folders says Undo moves them back" yes \
    "$(nnt dryrun pip-cache "$nnh/Library/Caches/pip" "$nnh/Library/Caches/random-app" 2>/dev/null | grep -q '2 folders of .* to the Trash. Undo moves them back.$' && echo yes || echo no)"
  # A dry run says what would happen and changes nothing.
  check "noonoo: a dry run says the item goes to the Trash" yes \
    "$(nnt verb clean "$nn_wt/node_modules" --dry-run 2>/dev/null | grep -q 'to the Trash. Undo moves it back' && echo yes || echo no)"
  check "noonoo: a dry run leaves it in place" yes "$([ -d "$nn_wt/node_modules" ] && echo yes || echo no)"
  nn_undo_one() {   # path: clean it, check it left, undo it, check it is back. Prints "gone back".
    nnt verb clean "$1" >/dev/null 2>&1
    g=$([ -e "$1" ] && echo kept || echo gone)
    rid=$(nn_undo 'j[0]["rid"] if j else ""')
    nnt verb clean --undo "$rid" >/dev/null 2>&1
    echo "$g $([ -e "$1" ] && echo back || echo missing)"
  }
  check "noonoo: finished node_modules goes to the Trash and comes back" "gone back" "$(nn_undo_one "$nn_wt/node_modules")"
  check "noonoo: what came back is the same files" "$nn_sum" "$(cd "$nn_wt/node_modules" && find . -type f -exec md5 -q {} + | sort | md5 -q)"
  check "noonoo: the record is a trash record with an audit before and after" "trash True False" \
    "$(nn_undo '"%s %s %s" % (j[0]["kind"], j[0]["payload"]["audit"]["before"][0]["exists"], j[0]["payload"]["audit"]["after"][0]["exists"])')"
  check "noonoo: the item went to the test home's Trash, not the person's" "$nn/Trash" \
    "$(nn_undo '__import__("os").path.dirname(j[0]["payload"]["trashed"][0]["to"])')"
  check "noonoo: the record notes where the Trash put it, and it left the Trash" "restored no" \
    "$(nn_undo 'j[0]["state"]') $([ -e "$(nn_undo 'j[0]["payload"]["trashed"][0]["to"]')" ] && echo yes || echo no)"
  nn_rr=$(nn_undo 'j[0]["rid"]'); r=$(nnt verb clean --undo "$nn_rr" --dry-run 2>/dev/null); rc=$?
  check "noonoo: clean --undo --dry-run of a restored record exits 1 and says why" "1 yes" \
    "$rc $(printf '%s\n' "$r" | grep -q '^would not undo .*: its record is restored$' && echo yes || echo no)"
  r=$(nnt verb clean --undo nosuch 2>&1 >/dev/null); rc=$?
  check "noonoo: clean --undo of an unknown record exits 1 and names it and restore --list" "1 yes" \
    "$rc $(printf '%s\n' "$r" | grep -q 'no clean record nosuch\. See minmacs restore --list --expert noonoo\.' && echo yes || echo no)"
  r=$(nnt verb clean --undo "$nn_rr" --dry-run --json 2>/dev/null); rc=$?
  check "noonoo: clean --undo --dry-run --json answers in JSON with the rid and dryRun" "1 True True False" \
    "$rc $(printf '%s\n' "$r" | python3 -c "import json,sys; j=json.load(sys.stdin); print(j['rid'] == sys.argv[1], j['dryRun'], j['canUndo'])" "$nn_rr" 2>/dev/null)"
  check "noonoo: the record holds the statfs delta as a number" int "$(nn_undo 'type(j[0]["freedBytes"]).__name__')"
  check "noonoo: the pip cache goes to the Trash and comes back" "gone back" "$(nn_undo_one "$nnh/Library/Caches/pip")"
  check "noonoo: a dead session's scratch goes and comes back" "gone back" "$(nn_undo_one "$nn_scr/$nn_dead")"
  check "noonoo: a family's members go and come back" "gone back" "$(nn_undo_one "$nn_T/mv-test-a1B2c3")"
  check "noonoo: every member of the family was in the one record, as one folder in the Trash" "6 0" \
    "$(nn_undo '"%d %d" % (len(j[0]["payload"]["held"]["members"]), len(j[0]["payload"].get("trashed", [])))')"
  nnt scan >/dev/null 2>&1
  check "noonoo: a finished project's .next goes and comes back" "gone back" "$(nn_undo_one "$nn_wt/.next")"

  echo "-- a tool row: the fake simctl, a recovery copy first, and undo"
  check "noonoo: the tool's dry run names the command and the recovery copy" yes \
    "$(nnt verb clean "$nn_dev" --dry-run 2>/dev/null | grep -q 'recovery folder, then run xcrun simctl delete unavailable' && echo yes || echo no)"
  nnt verb clean "$nn_dev" >"$nn/clean-tool.txt" 2>&1
  check "noonoo: clean runs the tool's own command" 0 "$?"
  check "noonoo: the tool removed the unavailable device only" "gone kept" \
    "$([ -e "$nn_dev/$nn_gone" ] && echo kept || echo gone) $([ -e "$nn_dev/$nn_keep" ] && echo kept || echo gone)"
  check "noonoo: the record keeps the tool's output and its saved paths" "clean Deleted $nn_gone 1" \
    "$(nn_undo '"%s %s %d" % (j[0]["kind"], j[0]["payload"]["output"].strip(), len(j[0]["payload"]["recovery"]["saved"]))')"
  check "noonoo: the recovery copy holds the removed device" yes \
    "$([ -f "$(nn_undo 'j[0]["payload"]["recovery"]["dir"]')$nn_dev/$nn_gone/data/app.db" ] && echo yes || echo no)"
  check "noonoo: the tool record can be undone" True "$(nn_undo 'j[0]["canRestore"]')"
  nnt verb clean --undo "$(nn_undo 'j[0]["rid"]')" >/dev/null 2>&1
  check "noonoo: undo puts the removed device back" "old phone" "$(cat "$nn_dev/$nn_gone/data/app.db" 2>/dev/null)"
  check "noonoo: undo leaves the kept device as it was" phone "$(cat "$nn_dev/$nn_keep/data/app.db" 2>/dev/null)"
  mv "$nn/tools/xcrun" "$nn/tools/xcrun.off"
  check "noonoo: with no fake installed the tool row is refused" 1 "$(nnt verb clean "$nn_dev" >/dev/null 2>&1; echo $?)"
  mv "$nn/tools/xcrun.off" "$nn/tools/xcrun"
  check "noonoo: every clean in this section ended restored" yes \
    "$(nn_undo '"yes" if j and all(r["state"] == "restored" for r in j) else [r["state"] for r in j]')"
  check "noonoo: every item of this section went to the test home's Trash" 0 \
    "$(nn_undo 'sum(not t["to"].startswith(sys.argv[1] + "/") for r in j for t in r["payload"].get("trashed", []))' "$nn/Trash")"
  check "noonoo: the Trash holds none of this run's fixtures" 0 \
    "$(nn_undo 'sum(__import__("os").path.exists(t["to"]) for r in j for t in r["payload"].get("trashed", []))')"

  echo "-- plans: Proactive takes finished projects and leftovers, never caches or tools"
  nn_plan=$(nnt verb clutter list --json 2>/dev/null)
  check "noonoo: the rule lets finished build output go" yes \
    "$(printf '%s' "$nn_plan" | json '"yes" if [i for i in j["items"] if i["path"].endswith("feat/node_modules")][0]["section"]=="finished" else "no"')"
  nnt modes >"$nn/modes.txt" 2>/dev/null
  nn_mode() { awk -v k="$1" -v s="$2" '$1==k && $2==s {print $3" "$4; exit}' "$nn/modes.txt"; }
  check "noonoo: Proactive and Eager take finished build output" "go go" "$(nn_mode node-modules finished)"
  check "noonoo: Proactive and Eager leave elevated temp cleanup to an explicit request" "keep keep" "$(nn_mode claude-code-scratch leftovers)"
  check "noonoo: only Eager takes a cache" "keep go" "$(nn_mode pip-cache caches)"
  check "noonoo: no mode runs a tool's own cleanup" "keep keep" "$(nn_mode simulator-devices caches)"

  echo "-- disk trends"
  check "noonoo: one point per row per day, so the log stays small" 1 "$(nnt points pip-cache)"
  check "noonoo: no growth line before there is a history" "" "$(nnt verb clutter list --json 2>/dev/null | json 'j["growthLine"]')"
  python3 - "$nn/Preferences/no.guerrilla.minmacs.plist" <<'PY'
import os, plistlib, sys
p = sys.argv[1]; os.makedirs(os.path.dirname(p), exist_ok=True)
d = plistlib.load(open(p, "rb")) if os.path.exists(p) else {}
d["noonoo.growthMinBytes"] = 2.0 * 1048576
plistlib.dump(d, open(p, "wb"))
PY
  nnt record pip-cache 14 1048576 7340032
  nnt record npm-cache 14 4096 4096
  nnt scan >/dev/null 2>&1
  check "noonoo: the recorded history and today make one point a day" 15 "$(nnt points pip-cache)"
  check "noonoo: a recorded fast-growing cache gives the right growth line" "The pip cache grew 7 MB in 14 days." \
    "$(nnt verb clutter list --json 2>/dev/null | json 'j["growthLine"]')"
  check "noonoo: a flat cache gives no line" "False" \
    "$(nnt verb clutter trends --json 2>/dev/null | json 'any("npm" in t["title"] and t["trend"]["bytesPerDay"] > 0 for t in j["trends"])')"

  echo "-- the whole disk beside the rows, issue #89"
  check "noonoo: with no reading of the disk, trends names no volume" "False" "$(nnt verb clutter trends --json 2>/dev/null | json '"volume" in j')"
  nnt record -volume 6 100000000000 148000000000
  MINMACS_TEST_VOLUME_USED=156000000000 nnt scan >/dev/null 2>&1
  check "noonoo: a scan writes one point a day for the whole volume" 7 "$(nnt points -volume)"
  nn_tr=$(nnt verb clutter trends --json 2>/dev/null)
  check "noonoo: trends gives the disk's growth a day, and what the rows explain of it" "yes yes" \
    "$(printf '%s' "$nn_tr" | json '("yes" if 8e9 < j["volume"]["bytesPerDay"] < 11e9 else "no") + " " + ("yes" if 0 < j["volume"]["rowsBytesPerDay"] < 1e7 else "no")')"
  check "noonoo: and the swap in use as a number" yes "$(printf '%s' "$nn_tr" | json '"yes" if j["swapBytes"] >= 0 else "no"')"
  nn_tt=$(nnt verb clutter trends 2>/dev/null)
  check "noonoo: in words, the whole disk has its own line" 1 "$(printf '%s\n' "$nn_tt" | grep -c '^  The whole disk  *+[0-9.]* GB a day over 6 days, now 145.3 GB used$')"
  check "noonoo: and the growth no row names is said" 1 "$(printf '%s\n' "$nn_tt" | grep -c '^The rows explain .* a day of that. [0-9.]* GB a day grows in folders no row names.$')"

  echo "-- growth outside the catalog, issue #89"
  # Use a small home beside the catalog fixtures, sharing the same trends log.
  nn_daily="$nn/daily/home"
  nn_sample() { (nnr="$nn/daily"; nnt home-sample "$1"); }
  mkdir -p "$nn_daily/Side projects/nested" "$nn_daily/.hidden" "$nn_daily/Unreadable/denied" \
    "$nn_daily/Documents" "$nn_daily/Library" "$nn_daily/.Trash"
  ln -s "$nn_daily/Side projects" "$nn_daily/Folder link"
  ln -s "$nn_daily/Side projects" "$nn_daily/.hidden/link"
  printf 'plain file\n' >"$nn_daily/Loose file"
  nn_sample 32
  nn_sample 1
  check "noonoo: the expired reading is pruned and one day gives no trend" "1 []" \
    "$(nnt points -home/Documents) $(nnt verb clutter trends --json 2>/dev/null | json 'j["homeFolders"]')"
  dd if=/dev/zero of="$nn_daily/Side projects/nested/data" bs=1048576 count=2 2>/dev/null
  ln "$nn_daily/Side projects/nested/data" "$nn_daily/Side projects/second link"
  mkdir -p "$nn_daily/First reading"
  nnt record '-home/Unreadable' 2 1000 2000
  chmod 000 "$nn_daily/Unreadable/denied"
  (nn_disk=0; nn_sample 0)
  chmod 700 "$nn_daily/Unreadable/denied"
  check "noonoo: links, loose files, Trash, guarded and incomplete folders get no new reading" "0 0 0 1 1 2" \
    "$(nnt points '-home/Folder link') $(nnt points '-home/Loose file') $(nnt points -home/.Trash) $(nnt points -home/Documents) $(nnt points -home/Library) $(nnt points -home/Unreadable)"
  nn_home=$(nnt verb clutter trends --json 2>/dev/null)
  check "noonoo: home trends sort by growth, count hard links once and omit stale and single readings" True \
    "$(printf '%s' "$nn_home" | json '[f["path"] for f in j["homeFolders"]] == ["~/Side projects", "~/.hidden"] and j["homeFolders"][0]["bytesPerDay"] == j["homeFolders"][0]["lastBytes"] == 2097152 and j["homeFolders"][1]["lastBytes"] == 0')"
  check "noonoo: home readings never add to what the catalog explains" "$(printf '%s' "$nn_tr" | json 'j["volume"]["rowsBytesPerDay"]')" \
    "$(printf '%s' "$nn_home" | json 'j["volume"]["rowsBytesPerDay"]')"
  check "noonoo: in words, trends names the growing home folder" 1 \
    "$(nnt verb clutter trends 2>/dev/null | grep -c '^  ~/Side projects  *+.* a day over 1 day, now ')"
  mkdir -p "$nn_daily/Later today"
  nn_sample 0
  check "noonoo: even after a restart the daily pass does not walk again" "0 1 2" \
    "$(nnt points '-home/Later today') $(nnt points -home/Documents) $(nnt points '-home/Side projects')"

  # MINMACS_TEST_HEADLESS=1 skips the image rendering, which runs only on a machine that may draw, as in test/minmacs.sh.
  if [ "${MINMACS_TEST_HEADLESS:-0}" != 1 ]; then
    echo "-- the menu and cards"
    nn_out="$ROOT/build/render/noonoo"
    rm -rf "$nn_out"; mkdir -p "$nn_out"
    nnt render "$nn_out" >/dev/null 2>&1
    check "noonoo: the render runs" 0 "$?"
    check "noonoo: the render's DESIGN.md checks pass" 0 "$([ -f "$nn_out/checks.txt" ] && { grep -c '^FAIL' "$nn_out/checks.txt"; true; } || echo missing)"
    grep '^FAIL' "$nn_out/checks.txt" 2>/dev/null | head -5
    check "noonoo: the summary leads with the growth line" yes \
      "$(grep -q '^TEXT summary The pip cache grew 7 MB in 14 days.' "$nn_out/checks.txt" && echo yes || echo no)"
    check "noonoo: finished projects come first" "Finished projects" "$(grep -m1 '^TEXT section' "$nn_out/checks.txt" | sed 's/^TEXT section //')"
    check "noonoo: the first action cleans finished projects" yes "$(grep -q '^TEXT action Clean Finished Projects' "$nn_out/checks.txt" && echo yes || echo no)"
    check "noonoo: the header counts the finished project and the Trash" yes \
      "$(grep '^TEXT header' "$nn_out/checks.txt" | grep -q '1 finished project · .*Trash holds' && echo yes || echo no)"
    check "noonoo: a finished card links its owner to WorkForest" yes \
      "$(grep -q '^TEXT fact finished | Owner | feat$' "$nn_out/checks.txt" && echo yes || echo no)"
    check "noonoo: four appearances of the menu and of a card per section" yes \
      "$([ "$(ls "$nn_out"/noonoo-menu-*.png 2>/dev/null | wc -l | tr -d ' ')" = 4 ] && [ "$(ls "$nn_out"/noonoo-card-*.png 2>/dev/null | wc -l | tr -d ' ')" -ge 12 ] && echo yes || echo no)"
  fi

  echo "-- Postgres growth with a larger stale database"
  dd if=/dev/zero of="$nn_pg/base/16384/1259" bs=1048576 count=12 2>/dev/null
  nn_old "$nn_pg/base/16384"
  dd if=/dev/zero of="$nn_pg/pg_wal_fixture" bs=1048576 count=8 2>/dev/null
  nnt record postgres-data 6 1048576 7340032
  nnt scan >/dev/null 2>&1
  nn_pg_list=$(nnt verb clutter list --json 2>/dev/null)
  check "noonoo: the larger stale database sorts before the Postgres cluster with its trend" "barkpark_test_old True False True" \
    "$(printf '%s' "$nn_pg_list" | python3 -c '
import json, sys
rows = [i for i in json.load(sys.stdin)["items"] if i["kindID"] == "postgres-data"]
db = rows[0]
cluster = next(i for i in rows if "databaseName" not in i)
print(db.get("databaseName"), db["allocated"] > cluster["allocated"], db["trend"]["ok"], cluster["trend"]["ok"])
')"
  check "noonoo: clutter list reports Postgres growth after the larger stale database" True \
    "$(printf '%s' "$nn_pg_list" | json 'j["growthLine"].startswith("The Postgres data folder grew ")')"
  check "noonoo: clutter trends reports Postgres growth after the larger stale database" True \
    "$(nnt verb clutter trends --json 2>/dev/null | json 'j["growthLine"].startswith("The Postgres data folder grew ")')"

  echo "-- Postgres test databases fail closed, issue #90"
  # With no checkout known, no _wt_ name can be shown gone, so only the lane database is listed.
  (nn_projects=":"; nnt scan >/dev/null 2>&1)
  nn_pg_list=$(nnt verb clutter list --json 2>/dev/null)
  check "noonoo: with no checkout known, a _wt_ database stays in the data folder" "barkpark_test_old bench" \
    "$(printf '%s' "$nn_pg_list" | json '" ".join(sorted(i["databaseName"] for i in j["items"] if "databaseName" in i))')"
  check "noonoo: and the data folder's row counts no gone worktree" no \
    "$(printf '%s' "$nn_pg_list" | python3 -c 'import json, sys; print(next(i for i in json.load(sys.stdin)["items"] if i["path"] == sys.argv[1])["why"])' "$nn_pg" | grep -q 'worktree that is gone' && echo yes || echo no)"
  for nn_pg_mode in pg-fail pg-garbage pg-otherdir; do
    : >"$nn/$nn_pg_mode"
    nnt scan >/dev/null 2>&1
    nn_pg_list=$(nnt verb clutter list --json 2>/dev/null)
    rm -f "$nn/$nn_pg_mode"
    check "noonoo: when psql gives $nn_pg_mode, no database is listed and the data folder stays one kept report" "0 kept data no" \
      "$(printf '%s' "$nn_pg_list" | json 'len([i for i in j["items"] if "databaseName" in i])') $(printf '%s' "$nn_pg_list" | python3 -c '
import json, sys
c = next(i for i in json.load(sys.stdin)["items"] if i["path"] == sys.argv[1])
print(c["section"], c["class"], "yes" if "worktree" in c["why"] else "no")' "$nn_pg")"
  done
  nnt scan >/dev/null 2>&1
  check "noonoo: after psql answers again, the gone worktree's database is listed again" kept "$(nn_item "$nn_pg/base/16389" section)"
  check "noonoo: clean refuses a reported database and leaves its files" "refused yes" \
    "$(nnt verb clean "$nn_pg/base/16389" >/dev/null 2>&1 && echo ran || echo refused) $([ -f "$nn_pg/base/16389/1259" ] && echo yes || echo no)"

  echo "-- a row's own cleanup command, for good, only when pressed: designs 74 and 75"
  # Fixture rows in $nn/rows name a fake tool unique to this run. The section runs last, since its rows add items.
  nnx_tool="nnfake$$"; nnx_app="no.example.nnfake$$"; nnx_dir="$nnh/.nnfake"
  mkdir -p "$nn/rows" "$nnx_dir/cache/blobs" "$nnx_dir/nodry"
  cp test/noonoo/fake-cache-tool.sh "$nn/tools/$nnx_tool" && chmod +x "$nn/tools/$nnx_tool"
  cat >"$nn/rows/nn-fake-cache.json" <<NNROW
{"id": "nn-fake-cache", "title": "Fake cache", "group": "js", "class": "tool", "paths": ["~/.nnfake/cache"],
 "cleanup": ["$nnx_tool", "cache", "clean"], "dryRun": ["$nnx_tool", "cache", "clean", "--dry-run"],
 "quitFirst": ["$nnx_app"], "rebuild": "The fake tool downloads it again", "every": 600}
NNROW
  cat >"$nn/rows/nn-fake-nodry.json" <<NNROW
{"id": "nn-fake-nodry", "title": "Fake store", "group": "js", "class": "tool", "paths": ["~/.nnfake/nodry"],
 "cleanup": ["$nnx_tool", "prune"], "dryRun": null, "every": 600}
NNROW
  cat >"$nn/rows/nn-fake-otherdry.json" <<NNROW
{"id": "nn-fake-otherdry", "title": "Fake other", "group": "js", "class": "tool", "paths": ["~/.nnfake/otherdry"],
 "cleanup": ["$nnx_tool", "prune"], "dryRun": ["nnother$$", "--dry-run"], "every": 600}
NNROW
  mkdir -p "$nnx_dir/otherdry"; printf 'o\n' >"$nnx_dir/otherdry/o.bin"
  nnx_fill() {
    dd if=/dev/urandom of="$nnx_dir/cache/blobs/a.bin" bs=1024 count=2048 2>/dev/null
    printf 'idx\n' >"$nnx_dir/cache/index"
    dd if=/dev/urandom of="$nnx_dir/nodry/b.bin" bs=1024 count=256 2>/dev/null
  }
  nnx_fill
  nnx_files() { find "$nnx_dir/$1" -type f | wc -l | tr -d ' '; }
  nn_rowdirs="$ROOT/registry/clutter:$nn/rows"
  nnx_sleeper="$nn/nnsleep$$"
  clang -O1 test/insomnia/sleeper.c -o "$nnx_sleeper" 2>"$nn/sleeper.log"
  nnx() { NN_FAKE_DIR="$nnx_dir" NN_FAKE_SLEEPER="$nnx_sleeper" nn_env "$nn/tool" "$@"; }
  nnx_show() { nnx verb clutter show "$1" --json 2>/dev/null | python3 -c "import json,sys; j=json.load(sys.stdin)[0]; print($2)"; }
  nnx_last() { nnx undo | python3 -c "import json,sys; j=[r for r in json.load(sys.stdin) if r['kind']=='tool']; print($1)"; }
  nnx scan >/dev/null 2>&1
  nnx_c="$nnx_dir/cache"; nnx_n="$nnx_dir/nodry"
  check "noonoo: the fixture tool row is a tool item" "tool caches" "$(nnx_show "$nnx_c" 'j["class"], j["section"]' | tr -d "(),'")"
  check "noonoo: the item's facts name the command and that it cannot be undone" \
    "Run $nnx_tool cache clean, Cannot Be Undone|False|True|True|$nnx_app" \
    "$(nnx_show "$nnx_c" '"|".join(str(x) for x in (j["command"]["title"], j["command"]["undo"], j["command"]["askOnly"], j["command"]["hasDryRun"], ",".join(j["command"]["quitFirst"])))')"
  check "noonoo: the menu's action stays the recovery-copy clean" "Clean with $nnx_tool" "$(nnx_show "$nnx_c" 'j["action"]')"
  check "noonoo: no mode runs the row's command" "keep keep" "$(nnx modes 2>/dev/null | awk '$1=="nn-fake-cache" {print $3" "$4; exit}')"
  check "noonoo: the keep reason of a tool's own cleanup names no old app" "yes 0" \
    "$(nnx keeps 2>/dev/null | grep -q "^nn-fake-cache A tool's own cleanup runs only when you ask$" && echo yes || echo no) $(nnx keeps 2>/dev/null | grep -c 'Noo-Noo')"
  check "noonoo: only commandFor builds the command action, and actionFor never does" "1 0" \
    "$(grep -c 'MMClutterCommandAction actionFor' Sources/Experts/NooNoo/MMNooNooExpert.m) $(sed -n '/^- (id<MMAction>)actionFor:/,/^}/p' Sources/Experts/NooNoo/MMNooNooExpert.m | grep -c 'Command')"

  echo "-- its fresh check"
  check "noonoo: a running quitFirst app refuses the dry run" "1 yes" \
    "$(NN_RUNNING_APPS="com.apple.finder,$nnx_app" nnx verb clean "$nnx_c" --command --dry-run >"$nn/q.txt" 2>&1; echo $?) $(grep -q "quit $nnx_app first" "$nn/q.txt" && echo yes || echo no)"
  check "noonoo: a running quitFirst app refuses the command, which leaves every file" "1 yes 2" \
    "$(NN_RUNNING_APPS="$nnx_app" nnx verb clean "$nnx_c" --command >"$nn/q.txt" 2>&1; echo $?) $(grep -q "quit $nnx_app first" "$nn/q.txt" && echo yes || echo no) $(nnx_files cache)"
  check "noonoo: an app of another bundle id does not hold it" 0 \
    "$(NN_RUNNING_APPS="com.apple.finder" nnx verb clean "$nnx_c" --command --dry-run >/dev/null 2>&1; echo $?)"
  check "noonoo: a dry run that names another program refuses the command, which leaves its file" "1 yes 1" \
    "$(nnx verb clean "$nnx_dir/otherdry" --command >"$nn/q.txt" 2>&1; echo $?) $(grep -q "its dry run runs nnother$$, not $nnx_tool" "$nn/q.txt" && echo yes || echo no) $(nnx_files otherdry)"
  mv "$nn/tools/$nnx_tool" "$nn/tools/$nnx_tool.off"
  check "noonoo: with the tool gone from its path the command is refused" "1 yes 2" \
    "$(nnx verb clean "$nnx_c" --command >"$nn/q.txt" 2>&1; echo $?) $(grep -q "$nnx_tool is not installed" "$nn/q.txt" && echo yes || echo no) $(nnx_files cache)"
  mv "$nn/tools/$nnx_tool.off" "$nn/tools/$nnx_tool"
  check "noonoo: Proactive asking for the command is refused" "1 yes" \
    "$(nnx ask "$nnx_c" proactive >"$nn/q.txt" 2>&1; echo $?) $(grep -q '^refused: ' "$nn/q.txt" && echo yes || echo no)"
  check "noonoo: an expert's own guard asking for it is refused by the action itself" "1 yes" \
    "$(nnx ask "$nnx_c" guard >"$nn/q.txt" 2>&1; echo $?) $(grep -q 'runs only when you press it' "$nn/q.txt" && echo yes || echo no)"
  check "noonoo: no refused command wrote a record" 0 "$(nnx_last 'len(j)')"

  echo "-- the dry run first"
  nnx_kb=$(du -sk "$nnx_c" | awk '{print $1}')
  nnx verb clean "$nnx_c" --command --dry-run --json >"$nn/dry.json" 2>&1
  check "noonoo: the dry run runs the row's dry-run form" 0 "$?"
  check "noonoo: the dry run reads what it would free from the tool's output" "$((nnx_kb * 1000))" \
    "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["wouldFree"])' "$nn/dry.json")"
  check "noonoo: the dry run says it cannot be undone" yes \
    "$(python3 -c 'import json,sys; w=json.load(open(sys.argv[1]))[0]["would"]; print("yes" if "would run" in w and "It cannot be undone." in w else w)' "$nn/dry.json")"
  check "noonoo: the dry run leaves every file" 2 "$(nnx_files cache)"
  check "noonoo: the last dry run is a fact of the item" "$((nnx_kb * 1000)) 0" "$(nnx_show "$nnx_c" 'j["command"]["lastDryRun"]["wouldFree"], j["command"]["lastDryRun"]["exit"]' | tr -d '(),')"
  check "noonoo: what the tool output says is read in bytes" "1500000000 356515840 12000 -1" \
    "$(nnx freed 'Total reclaimed space: 1.5GB') $(nnx freed 'This operation would free approximately 340MiB of disk space.') $(nnx freed 'Deleted 12 kB') $(nnx freed 'Removed 3 packages')"
  # A comma groups thousands in one locale and marks the decimal in another: never read as its last digits, 234 MB or
  # 5 GB, and never as an earlier line's size either.
  check "noonoo: a size with a comma or two points in it is read as none" "-1 -1 -1 -1" \
    "$(nnx freed 'Total reclaimed space: 1,234 MB') $(nnx freed 'would free 1,5 GB') $(nnx freed 'would free 1.2.3 GB') $(nnx freed "$(printf 'Would remove: a (12MB)\nThis operation would free approximately 1,234MB of disk space.')")"
  # A tool's output is kept as its tail, in the record, the error and commands.json. A cut inside an emoji starts after
  # it: half an emoji has no UTF-8 and no JSON, so commands.json would stop being written.
  check "noonoo: an output tail cut inside an emoji or a flag starts after it and writes as JSON" "cd 4 1 ok 0 json" "$(nnx tail)"
  check "noonoo: a row with no dry-run form says the last scan's size and runs nothing" "yes 1" \
    "$(nnx verb clean "$nnx_n" --command --dry-run 2>/dev/null | grep -q "would run $nnx_tool prune on .*by the last scan. It cannot be undone." && echo yes || echo no) $(nnx_files nodry)"

  echo "-- the command, for good"
  nnx verb clean "$nnx_c" --command --json >"$nn/run.json" 2>&1
  check "noonoo: the command runs when pressed" 0 "$?"
  check "noonoo: the tool removed the cache's files" 0 "$(nnx_files cache)"
  check "noonoo: the record is a tool record that cannot be restored" "tool done False" \
    "$(nnx_last '"%s %s %s" % (j[0]["kind"], j[0]["state"], j[0]["canRestore"])')"
  check "noonoo: the record keeps the dry run, its exit status and what it would free" "0 $((nnx_kb * 1000)) yes" \
    "$(nnx_last '"%s %s %s" % (j[0]["payload"]["dryRunExit"], j[0]["payload"]["wouldFree"], "yes" if "Total reclaimed" in j[0]["payload"]["dryRun"] else "no")')"
  check "noonoo: the record keeps the command's output and exit status" "0 Total reclaimed space: ${nnx_kb}kB" \
    "$(nnx_last '"%s %s" % (j[0]["payload"]["exit"], j[0]["payload"]["output"].strip())')"
  check "noonoo: the size is read again after the run" yes \
    "$(nnx_last '"yes" if j[0]["payload"]["sizeBefore"] >= 2048*1024 and j[0]["payload"]["sizeAfter"] < 64*1024 and j[0]["payload"]["sizeFreed"] > 0 else j[0]["payload"]')"
  check "noonoo: the record says why it cannot be undone" yes \
    "$(nnx_last '"yes" if "cannot be undone" in j[0]["payload"]["undo"] else j[0]["payload"]["undo"]')"
  check "noonoo: the CLI says it cannot be undone and gives the sizes" "True False" \
    "$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1]))[0]; print(r["ok"], r["undo"])' "$nn/run.json")"
  check "noonoo: undo of the command is refused with its reason" "1 yes tool done" \
    "$(nnx verb clean --undo "$(nnx_last 'j[0]["rid"]')" >"$nn/q.txt" 2>&1; echo $?) $(grep -q 'cannot be undone' "$nn/q.txt" && echo yes || echo no) $(nnx_last '"%s %s" % (j[0]["kind"], j[0]["state"])')"
  nnx verb clean "$nnx_n" --command >/dev/null 2>&1
  check "noonoo: a row with no dry-run form runs its command and says so" "0 yes" \
    "$(nnx_files nodry) $(nnx_last '"yes" if j[0]["payload"]["dryRun"].startswith("no dry-run form") else j[0]["payload"]["dryRun"]')"

  echo "-- a failed dry run and the time limit"
  nnx_fill; nnx scan >/dev/null 2>&1
  check "noonoo: a failed dry run stops before the command" "1 2 failed 4" \
    "$(NN_FAKE_MODE=dryfail nnx verb clean "$nnx_c" --command >/dev/null 2>&1; echo $?) $(nnx_files cache) $(nnx_last '"%s %s" % (j[0]["state"], j[0]["payload"]["dryRunExit"])')"
  check "noonoo: its error says the command did not run" yes \
    "$(nnx_last '"yes" if "did not run the command" in j[0]["error"] else j[0]["error"]')"
  nnx_t0=$(date +%s)
  NN_FAKE_MODE=slow NN_CMD_TIMEOUT=2 nnx ask "$nnx_c" cli >"$nn/slow.json" 2>&1
  nnx_rc=$?; nnx_t=$(( $(date +%s) - nnx_t0 ))
  check "noonoo: a command past its time limit fails and is stopped in time" "1 yes" "$nnx_rc $([ "$nnx_t" -lt 12 ] && echo yes || echo no)"
  check "noonoo: the record says it ran past its limit" "failed True -1 yes" \
    "$(nnx_last '"%s %s %s %s" % (j[0]["state"], j[0]["payload"]["timedOut"], j[0]["payload"]["exit"], "yes" if "ran past its limit" in j[0]["error"] else "no")')"
  nnx_slow=$(cat "$nnx_dir/slow.pid" 2>/dev/null)
  # The pid the fake wrote is checked to be a number above 1 before kill -0, and is stopped only if it still runs.
  nnx_alive() { case "$1" in ''|*[!0-9]*) echo nopid; return ;; esac; [ "$1" -gt 1 ] && kill -0 "$1" 2>/dev/null && echo alive || echo gone; }
  check "noonoo: the stopped tool is gone" gone "$(nnx_alive "$nnx_slow")"
  [ "$(nnx_alive "$nnx_slow")" = alive ] && kill "$nnx_slow" 2>/dev/null
  check "noonoo: no fixture sleeper of this run is left" 0 "$(pgrep -f "$nnx_sleeper" | grep -c .)"
  nn_rowdirs=""
  check "noonoo: the files the slow tool never reached stay" 2 "$(nnx_files cache)"
  echo "-- with no app, the CLI reads the checkouts the app does, issue #85"
  # The real binary, cold, with a home of its own inside this section's folder: a fixture repo under MINMACS_ROOTS that
  # holds node_modules and .next, and a clutter root with nothing in it. It scans and reads only, and removes nothing.
  nnc="$nn/cold"; nnc_repo="$nnc/code/acme"
  mkdir -p "$nnc/root/home" "$nnc/claude" "$nnc/codex" "$nnc_repo/node_modules/left-pad" "$nnc_repo/.next/cache"
  printf '{"name":"acme"}\n' >"$nnc_repo/package.json"; printf '{"lockfileVersion": 3}\n' >"$nnc_repo/package-lock.json"
  printf 'module.exports = {}\n' >"$nnc_repo/next.config.js"; printf 'node_modules\n.next\n' >"$nnc_repo/.gitignore"
  printf 'x\n' >"$nnc_repo/node_modules/left-pad/index.js"; printf 'p\n' >"$nnc_repo/.next/cache/page.html"
  (cd "$nnc_repo" && nn_git init -q . && nn_git add -A && nn_git commit -qm init)
  nnc_bin() { MINMACS_HOME="$nnc" MINMACS_COLD=1 MINMACS_ROOTS="$nnc/code" MINMACS_CLUTTER_ROOT="$nnc/root" \
              MINMACS_CLUTTER_ROWS="$ROOT/registry/clutter" MINMACS_TOOLS="$nn/tools" CLAUDE_CONFIG_DIR="$nnc/claude" \
              CODEX_HOME="$nnc/codex" GIT_CONFIG_NOSYSTEM=1 "$BIN" "$@"; }
  nnc_kinds() { nnc_bin clutter list --json 2>/dev/null | python3 -c "
import json,sys; j=json.load(sys.stdin)
print(' '.join(sorted(i['kindID'] for i in j['items'] if i['path'].startswith(sys.argv[1]))) or 'none')" "$nnc_repo"; }
  check "noonoo: cold, node_modules in a checkout is on its row" "0 yes" \
    "$(nnc_bin clutter check "$nnc_repo/node_modules" >"$nnc/check.txt" 2>&1; echo $?) $(grep -q 'the node_modules row lists it' "$nnc/check.txt" && echo yes || echo no)"
  check "noonoo: cold, a folder outside every checkout is on no row" "1 yes" \
    "$(mkdir -p "$nnc/loose/node_modules"; nnc_bin clutter check "$nnc/loose/node_modules" >"$nnc/loose.txt" 2>&1; echo $?) $(grep -q 'no clutter row lists it' "$nnc/loose.txt" && echo yes || echo no)"
  check "noonoo: cold, clutter scan --dry-run --json prints JSON with dryRun true" "0 True" \
    "$(nnc_bin clutter scan --dry-run --json >"$nnc/scandry.json" 2>/dev/null; echo $?) $(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['dryRun'])" "$nnc/scandry.json" 2>/dev/null)"
  nnc_bin clutter scan >/dev/null 2>&1
  check "noonoo: cold, the scan finds the checkout's build folders" "next-build node-modules" "$(nnc_kinds)"
  check "noonoo: cold, status counts the items of the last scan" yes \
    "$(nnc_bin status 2>/dev/null | grep '^Disk ' | grep -q ' 2 items' && echo yes || echo no)"
  check "noonoo: cold, the scan left both folders in place" yes "$([ -f "$nnc_repo/node_modules/left-pad/index.js" ] && [ -f "$nnc_repo/.next/cache/page.html" ] && echo yes || echo no)"
  # A support-folder row whose numbers and flags are the wrong type is read with the defaults, never a crash.
  mkdir -p "$nnc/badrows"
  printf '{"id":"nn-bad-types","class":"leak","paths":["%s/none-*"],"signature":"aged","minAge":[1],"every":true,"walk":"no","reportOnly":{},"skipWhenTracked":[0],"family":{"minMembers":"x"},"session":{"deadAfter":[2]}}\n' "$nnc/root" >"$nnc/badrows/nn-bad-types.json"
  check "noonoo: cold, a scan with a row holding minAge [1] and walk \"no\" exits 0" 0 \
    "$(MINMACS_HOME="$nnc" MINMACS_COLD=1 MINMACS_ROOTS="$nnc/code" MINMACS_CLUTTER_ROOT="$nnc/root" MINMACS_CLUTTER_ROWS="$nnc/badrows" \
       MINMACS_TOOLS="$nn/tools" CLAUDE_CONFIG_DIR="$nnc/claude" CODEX_HOME="$nnc/codex" GIT_CONFIG_NOSYSTEM=1 \
       "$BIN" clutter scan >"$nnc/badrows.txt" 2>&1; echo $?)"

  . ./test/noonoo/aged-caches.sh
  . ./test/noonoo/aged-cache-coverage.sh

  . ./test/noonoo/trash.sh

  # A temp-folder family judged member by member, in a home of its own: test/noonoo/families.sh.
  . ./test/noonoo/families.sh

  . ./test/noonoo/chrome-clones.sh
  . ./test/noonoo/playwright.sh

  # An old removal choice in the pref, issue #62 and D2, on this section's fixtures. It runs last.
  . ./test/noonoo/removal.sh
fi
