# Sourced by test/minmacs.sh. The browser is the test tool's own pid and the tab bridge only edits fixture JSON.
mx_edge="$mx/edge"
mkdir -p "$mx_edge/home/minmacs" "$mx_edge/home/Preferences"
mx_edge_rules="$mx_edge/home/minmacs/rules.json"
mx_edge_tabs="$mx_edge/tabs.json"
mxe() {
  MINMACS_HOME="$mx_edge/home" MMM_ONLY="$mx_only" MMM_BROWSER="$mx_pid_browse" MMM_TABS="$mx_edge_tabs" \
    MMM_HEADLESS_FIXTURES=1 PI_CODING_AGENT_SESSION_DIR="$mx/pi" "$mx/tool" "$@"
}

cp "$mx_rules" "$mx_edge_rules"
python3 - "$mx_edge_rules" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
j = json.loads(p.read_text())
j["version"] = {"bad": True}
j["tabs"]["future"] = ["preserve"]
j["tabs"]["noise"].append("Slack.COM.")
j["tabs"]["work"].remove("slack.com")
j["keep"].append("com.example.cache.old")
p.write_text(json.dumps(j))
PY
check "minmacs: a malformed rules version keeps valid rules" keep "$(mxe verdict com.example.cache.old)"
check "minmacs: a read leaves the malformed version and unknown fields" "{'bad': True} ['preserve']" \
  "$(json "str(j['version']) + ' ' + str(j['tabs']['future'])" <"$mx_edge_rules")"
mxe verb apps keep com.example.persisted >/dev/null
check "minmacs: saving repairs the version and preserves unknown fields" "3 ['preserve']" \
  "$(json "str(j['version']) + ' ' + str(j['tabs']['future'])" <"$mx_edge_rules")"
check "minmacs: a rules rename with the same size and mtime reloads" "unsorted keep" \
  "$(mxe replace-rules com.example.cache.new com.example.cache.old com.example.cache.new)"
check "minmacs: a fully qualified work host is still work" work "$(mxe verb apps classify https://github.com./)"
check "minmacs: a canonical default respects a moved host" noise "$(mxe verb apps classify https://slack.com/)"
python3 - "$mx_edge_rules" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
j = json.loads(p.read_text())
j["version"] = {"bad": True}
j["close"].remove("com.apple.Photos")
p.write_text(json.dumps(j))
j["keep"].remove("com.example.cache.new")
j["close"].append("com.example.cache.new")
p.with_suffix(".json.replacement").write_text(json.dumps(j))
PY
mx_replacement_shasum=$(shasum <"$mx_edge_rules.replacement")
check "minmacs: reload retries an atomic edit after reading old rules" close \
  "$(mxe replace-rules-during-reload com.example.cache.new)"
check "minmacs: reload leaves the replacement bytes intact" "$mx_replacement_shasum" "$(shasum <"$mx_edge_rules")"
mx_reload_home="$mx_edge/reload-home"
mx_reload_rules="$mx_reload_home/minmacs/rules.json"
check "minmacs: reload recreates the rules parent and file" 3 \
  "$(MINMACS_HOME="$mx_reload_home" "$mx/tool" reload-rules-after-parent-removal &&
     [ -f "$mx_reload_home/minmacs.removed/rules.json" ] &&
     if [ -f "$mx_reload_rules" ]; then json "j['version']" <"$mx_reload_rules"; else echo missing; fi)"
mx_fault_home="$mx_edge/rules-read-error"
mkdir -p "$mx_fault_home/minmacs"
mx_fault_rules="$mx_fault_home/minmacs/rules.json"
printf '{"keep":["com.example.custom"],"close":[]}\n' >"$mx_fault_rules"
mx_fault_sum=$(shasum <"$mx_fault_rules")
mxf() { MINMACS_HOME="$mx_fault_home" "$mx/tool" "$@"; }
check "minmacs: a read error keeps the last lists, refuses edits, and is retried" 0 \
  "$(mxf retry-rules-after-read-error com.example.custom; echo $?)"
check "minmacs: the unreadable rules stayed the same" "$mx_fault_sum" "$(shasum <"$mx_fault_rules")"
check "minmacs: repeated failures log one path-free rules notice" "App Rules Unavailable|1|0" \
  "$(sqlite3 "$mx_fault_home/minmacs.sqlite" "SELECT subject, COUNT(*), MAX(instr(body, '/')) FROM rows WHERE tbl='notice';")"
chmod 000 "$mx_fault_rules"
mx_perm_error=$(mxf verb apps close com.example.custom 2>&1); mx_perm_status=$?
chmod 600 "$mx_fault_rules"
check "minmacs: permission errors refuse an edit" "1|Could not save app rules." "$mx_perm_status|$mx_perm_error"
check "minmacs: permission errors leave the file intact" "$mx_fault_sum" "$(shasum <"$mx_fault_rules")"
printf '{"keep": [\n' >"$mx_fault_rules"
mx_fault_sum=$(shasum <"$mx_fault_rules")
check "minmacs: corrupt JSON refuses an edit" 1 "$(mxf verb apps keep com.example.custom >/dev/null 2>&1; echo $?)"
check "minmacs: corrupt JSON is left in place" "$mx_fault_sum" "$(shasum <"$mx_fault_rules")"
check "minmacs: a cold read of corrupt rules avoids new quit decisions" unsorted "$(mxf verdict com.apple.Photos)"

check "minmacs: cold rules also leave known noise tabs alone" other "$(mxf verb apps classify https://youtube.com)"
check "minmacs: rules notices say what happened and how to fix it" "1|1" \
  "$(sqlite3 "$mx_fault_home/minmacs.sqlite" "SELECT SUM(instr(body, 'last rules it could read') > 0 AND instr(body, 'Edit Rules') > 0) > 0, SUM(instr(body, 'Quit and Trim are paused') > 0 AND instr(body, 'Edit Rules') > 0) > 0 FROM rows WHERE tbl='notice';")"

mx_menu_home="$mx_edge/menu-rules-error"
mkdir -p "$mx_menu_home/minmacs"
mx_menu_rules="$mx_menu_home/minmacs/rules.json"
printf '{"keep":["com.example.menu-keep"],"close":["com.example.menu-close"],"ignoreServing":["com.example.menu-keep"]}\n' >"$mx_menu_rules"
mx_menu_sum=$(shasum <"$mx_menu_rules")
check "minmacs: every refused card rule press posts feedback and keeps its rules" 0 \
  "$(MINMACS_HOME="$mx_menu_home" "$mx/tool" refuse-card-rule-edits; echo $?)"
check "minmacs: each refused card press logs a path-free repair hint" "12|12" \
  "$(sqlite3 "$mx_menu_home/minmacs.sqlite" "SELECT COUNT(*), SUM(instr(body, '/')=0 AND instr(body, 'Edit Rules') > 0) FROM rows WHERE tbl='notice' AND subject='App Rule Could Not Be Saved';")"
check "minmacs: card presses leave unreadable rules intact" "$mx_menu_sum" "$(shasum <"$mx_menu_rules")"

check "minmacs: row facts ignore malformed values and copy strings" "['first', 'second', 'third']" "$(mxe row-facts | json j)"
check "minmacs: helper keys reserve literal suffixed names" "['/fixture#watch', '/fixture#watch#3', '/fixture#watch#2']" \
  "$(mxe helper-keys | json j)"
python3 - "$mx_edge/home/Preferences/no.guerrilla.minmacs.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"minmacs.grace": float("inf")}, f)
PY
check "minmacs: a nonfinite quit grace falls back to eight seconds" 8 "$(mxe grace)"
python3 - "$mx_edge/home/Preferences/no.guerrilla.minmacs.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"minmacs.grace": "2 seconds"}, f)
PY
check "minmacs: a malformed quit grace falls back to eight seconds" 8 "$(mxe grace)"
check "minmacs: a port larger than 65535 is invalid" 'yes 0' "$(mxe localtab http://localhost:65536/)"
check "minmacs: port zero is invalid" 'yes 0' "$(mxe localtab http://localhost:0/)"
check "minmacs: an HTTP URL without a host has no port" 'no 0' "$(mxe localtab 'http:/localhost:3000/')"
check "minmacs: expanded IPv6 loopback is recognized" 'yes 3000' "$(mxe localtab 'http://[0:0:0:0:0:0:0:1]:3000/')"
check "minmacs: mapped IPv4 loopback is recognized" 'yes 3000' "$(mxe localtab 'http://[::ffff:127.1.2.3]:3000/')"

cat >"$mx_edge_tabs" <<'EOF'
{"tabs":[{"window":1,"id":1,"url":"https://youtube.com/safari-private-fixture"}]}
EOF
mx_safari_tabs=$(shasum <"$mx_edge_tabs")
mx_safari_result=$(MMM_SAFARI_FIXTURE=1 mxe verb apps trim com.apple.Safari --json)
check "minmacs: Trim refuses the Safari fixture" 1 "$?"
check "minmacs: Trim says Safari tabs stay" "False it is not a browser MinMacs can trim" \
  "$(printf '%s\n' "$mx_safari_result" | json "str(j['results'][0]['ok']) + ' ' + j['results'][0]['problem']")"
check "minmacs: Safari's unmarked tabs stay open" "$mx_safari_tabs" "$(shasum <"$mx_edge_tabs")"
check "minmacs: Safari Trim writes no undo record or URL to the log" 0 \
  "$(sqlite3 "$mx_edge/home/minmacs.sqlite" "SELECT COUNT(*) FROM rows WHERE tbl = 'undo' OR instr(body, 'safari-private-fixture') > 0;")"

mxe verb apps close "$mx_pid_browse" >/dev/null
cat >"$mx_edge_tabs" <<'EOF'
{"tabs":[
  {"window":1,"id":1,"url":"https://youtube.com/one"},
  {"window":1,"id":2,"url":"https://vimeo.com/two"},
  {"window":2,"id":3,"url":"https://youtube.com/private","private":true}
]}
EOF
check "minmacs: an empty equals-form host is refused" 2 \
  "$(mxe verb apps trim "$mx_pid_browse" --only-host= >/dev/null 2>&1; echo $?)"
check "minmacs: a missing host cannot swallow --dry-run" 2 \
  "$(mxe verb apps trim "$mx_pid_browse" --only-host --dry-run --only-host=youtube.com >/dev/null 2>&1; echo $?)"
check "minmacs: invalid host options change no tabs" "" "$(json "' '.join(j.get('closed', []))" <"$mx_edge_tabs")"
check "minmacs: an equals-form trim stays on the named host" 0 \
  "$(mxe verb apps trim "$mx_pid_browse" --only-host=youtube.com >/dev/null; echo $?)"
check "minmacs: other hosts and private tabs stay" "['https://youtube.com/one'] [2, 3]" \
  "$(json "str(j['closed']) + ' ' + str([t['id'] for t in j['tabs']])" <"$mx_edge_tabs")"
mx_trim_rid=$(mxe undo | json "j[0]['rid']")
check "minmacs: shared restore can reopen a trim record" 0 "$(mxe cli restore "$mx_trim_rid" >/dev/null; echo $?)"
check "minmacs: a restored trim cannot be repeated through the expert" 1 \
  "$(mxe verb restore "$mx_trim_rid" >/dev/null; echo $?)"
check "minmacs: the trimmed URL was reopened once" "['https://youtube.com/one']" "$(json "j['opened']" <"$mx_edge_tabs")"

mxe verb apps unsorted "$mx_pid_browse" >/dev/null
check "minmacs: fresh policy keeps an unsorted app" yes \
  "$(mxe verb apps quit "$mx_pid_browse" --dry-run | grep -q 'kept: on no list' && echo yes || echo no)"
check "minmacs: unattended Force Quit requires --yes" 2 \
  "$(MINMACS_UNATTENDED=1 mxe verb apps quit "$mx_pid_browse" --force 2>&1; echo $?)"
mxe verb apps close "$mx_pid_browse" >/dev/null

cat >"$mx_edge_tabs" <<'EOF'
{"tabs":[
  {"window":1,"id":1,"url":"http://localhost:3000/replaced"},
  {"window":1,"id":2,"url":"http://localhost:3000/unchanged"}
]}
EOF
check "minmacs: Wrap Up skips a stale browser instance" skipped "$(MMM_STALE=1 mxe wrap-tabs)"
check "minmacs: Wrap Up closes only a planned tab identity" "['http://localhost:3000/unchanged'] 1" \
  "$(mxe wrap-tabs | json "str(j['reopen']['urls']) + ' ' + str(j['kept'])")"
check "minmacs: Wrap Up leaves the replacement tab open" "[99]" "$(json "[t['id'] for t in j['tabs']]" <"$mx_edge_tabs")"

cat >"$mx_edge_tabs" <<'EOF'
{"tabs":[
  {"window":"window-1","id":"99","url":"http://localhost:3000/replaced"},
  {"window":"window-1","id":"tab-2","url":"http://localhost:3000/unchanged"}
]}
EOF
check "minmacs: Wrap Up matches text IDs and keeps a numeric replacement" "['http://localhost:3000/unchanged'] 1" \
  "$(mxe wrap-tabs | json "str(j['reopen']['urls']) + ' ' + str(j['kept'])")"

cat >"$mx_edge_tabs" <<'EOF'
{"tabs":[{"window":1,"id":1,"url":"http://localhost:3000/replaced","title":"Original tab"}]}
EOF
check "minmacs: Wrap Up skips index-only Safari tabs" skipped "$(mxe wrap-safari-tabs)"
check "minmacs: a Safari replacement at the same index and URL stays open" \
  "[(1, 1, 'http://localhost:3000/replaced', 'Replacement tab')] []" \
  "$(json "str([(t['window'], t['id'], t['url'], t['title']) for t in j['tabs']]) + ' ' + str(j['closed'])" <"$mx_edge_tabs")"

mx_restore_fixture() {
  mx_payload=$(printf '{"bundleID":"%s",%s}' "$mx_pid_browse" "$1")
  mxe restore-fixture "$mx_payload" | json "str(j['refused']) + ' ' + str(j['restorable'])"
}
mx_bad_urls='"urls":["http://localhost/",null]'
mx_bad_ports='"urls":["http://localhost/"],"ports":[65536]'
mx_bad_path='"urls":["http://localhost/"],"appPath":"Browser.app"'
check "minmacs: malformed restore URLs keep the record restorable" "True True" "$(mx_restore_fixture "$mx_bad_urls")"
check "minmacs: out-of-range restore ports keep the record restorable" "True True" "$(mx_restore_fixture "$mx_bad_ports")"
check "minmacs: a relative restore path keeps the record restorable" "True True" "$(mx_restore_fixture "$mx_bad_path")"
check "minmacs: malformed restore records never call the bridge" "[]" "$(json "j.get('opened', [])" <"$mx_edge_tabs")"

python3 - "$mx_edge/home/legacy-browser/Library/Preferences/no.guerrilla.minmacs.plist" <<'PY'
import pathlib, plistlib, sys
p = pathlib.Path(sys.argv[1])
p.parent.mkdir(parents=True, exist_ok=True)
p.write_bytes(plistlib.dumps({"minmacs.closedTabs": [
    {"bundleID": "com.apple.Safari", "url": "https://youtube.com/safari-import-fixture"},
    {"bundleID": "com.google.Chrome", "url": "https://youtube.com/chrome-import-fixture"},
]}))
PY
check "minmacs: the fixture browser history imports" 0 "$(mxe import-browser-fixture; echo $?)"
check "minmacs: legacy import keeps Chromium URLs and omits Safari URLs" "0|1" \
  "$(sqlite3 "$mx_edge/home/minmacs.sqlite" "SELECT SUM(instr(body, 'safari-import-fixture') > 0), SUM(instr(body, 'chrome-import-fixture') > 0) FROM rows;")"


# Saved before Safari was excluded. Use a stale fixture path so an accidental relaunch cannot start an app.
printf '{}\n' >"$mx_edge_tabs"
mx_old_path="$mx_edge/MissingBrowser.app"
mx_old_url="https://example.invalid/old-safari-trim"
mx_imported_url="https://example.invalid/old-safari-import"
mx_old_payload=$(printf '{"relaunch":{"bundleID":"com.apple.Safari","url":"%s"},"tabs":[{"url":"%s"}]}' "$mx_old_path" "$mx_old_url")
mxe save-browser-undo-fixture trim older-trim "$mx_old_payload"
check "minmacs: seed an older trim record" 0 "$?"
mx_old_payload=$(printf '{"relaunch":{"bundleID":"com.apple.Safari","url":"%s","tabs":["%s"]}}' "$mx_old_path" "$mx_imported_url")
mxe save-browser-undo-fixture quit older-import "$mx_old_payload"
check "minmacs: seed a previously imported 1.2 record" 0 "$?"
mx_old_failure=$(MMM_FAIL_OPEN=1 mxe cli restore older-trim --json 2>&1); mx_old_status=$?
check "minmacs: a Safari restore error hides the URL" "1|the Safari tabs would not open" \
  "$mx_old_status|$(printf '%s\n' "$mx_old_failure" | json "json.loads(j['out'])['restored'][0]['problem']")"
mx_old_success=$(mxe cli restore older-trim --json 2>&1); mx_old_status=$?
check "minmacs: Core reopens an old trim despite a stale app path" "0|True" \
  "$mx_old_status|$(printf '%s\n' "$mx_old_success" | json "json.loads(j['out'])['restored'][0]['restored']")"
mx_old_import=$(mxe cli restore older-import --json 2>&1); mx_old_status=$?
check "minmacs: Core also reopens tabs saved by the 1.2 import" "0|True" \
  "$mx_old_status|$(printf '%s\n' "$mx_old_import" | json "json.loads(j['out'])['restored'][0]['restored']")"
mx_old_expert=$(mxe verb restore older-trim --json 2>&1); mx_old_status=$?
check "minmacs: a restored legacy trim cannot be reopened again by the expert" 1 "$mx_old_status"
check "minmacs: both restore routes keep Safari URLs out of command output" 0 \
  "$(printf '%s\n' "$mx_old_failure" "$mx_old_success" "$mx_old_import" "$mx_old_expert" | grep -c 'old-safari-')"
check "minmacs: the fake bridge received each saved Safari URL once" "['$mx_old_url', '$mx_imported_url']" \
  "$(json "j['opened']" <"$mx_edge_tabs")"
check "minmacs: Safari URLs remain in the original undo rows only" "2|0" \
  "$(sqlite3 "$mx_edge/home/minmacs.sqlite" "SELECT SUM(instr(body, 'old-safari-') > 0), SUM(instr(body, 'old-safari-') > 0 AND state != 'done') FROM rows;")"

mx_wrap_url="https://private-wrap.invalid/safari-wrap-url"
mx_trim_url="https://private-trim.invalid/safari-trim-url"
mx_wrap_payload=$(printf '{"part":1,"restoreLast":true,"browser":"com.apple.Safari","reopen":{"bundleID":"com.apple.Safari","urls":["%s"]},"tabs":[{"url":"%s","title":"Private Wrap Title","host":"private-wrap.invalid"}]}' "$mx_wrap_url" "$mx_wrap_url")
mx_trim_payload=$(printf '{"reopen":{"bundleID":"com.apple.Safari","urls":["%s"]},"tabs":[{"url":"%s","title":"Private Trim Title","host":"private-trim.invalid"}],"closed":["private-closed-only.invalid"]}' "$mx_trim_url" "$mx_trim_url")
mxe save-browser-undo-fixture wrapup safari-wrap '{}'
check "minmacs: seed an older Wrap Up" 0 "$?"
mxe save-browser-undo-fixture tabs safari-wrap-tabs "$mx_wrap_payload" safari-wrap
check "minmacs: seed Wrap Up Safari tabs with titles and hosts" 0 "$?"
mxe save-browser-undo-fixture trim safari-with-hosts "$mx_trim_payload"
check "minmacs: seed a Safari trim that stores its closed hosts" 0 "$?"
mxe save-browser-undo-fixture tabs safari-wrap-failed "$mx_wrap_payload" safari-wrap failed
check "minmacs: seed a failed Safari part" 0 "$?"
mx_log="$mx_edge/home/minmacs.sqlite"
mx_before_restore=$(sqlite3 "$mx_log" 'SELECT MAX(row) FROM rows;')
mx_private_rows() {
  sqlite3 "$mx_log" "SELECT COUNT(*) FROM rows WHERE row > $mx_before_restore AND (body LIKE '%private-wrap.invalid%' OR body LIKE '%Private Wrap Title%' OR body LIKE '%safari-wrap-url%' OR body LIKE '%private-trim.invalid%' OR body LIKE '%Private Trim Title%' OR body LIKE '%safari-trim-url%' OR body LIKE '%private-closed-only.invalid%');"
}
check "minmacs: a failed Wrap Up reopen leaves a private undoAsked row" 1 \
  "$(MMM_FAIL_OPEN=1 mxe cli restore safari-wrap --json >/dev/null; echo $?)"
check "minmacs: the failed restore recorded its part’s undo request" "done|1" \
  "$(sqlite3 "$mx_log" "SELECT state, json_extract(body, '\$.payload.undoAsked') FROM rows WHERE rid='safari-wrap-tabs' ORDER BY row DESC LIMIT 1;")"
check "minmacs: failed restore rows omit Safari URLs, titles and hosts" 0 "$(mx_private_rows)"
mx_failed_part=$(mxe cli restore safari-wrap-failed --json 2>&1); mx_failed_status=$?
check "minmacs: a failed action also refuses restore" 1 "$mx_failed_status"
check "minmacs: a legacy Safari error omits private tab details from JSON output" 0 \
  "$(printf '%s\n' "$mx_failed_part" | grep -Ec 'private-wrap.invalid|Private Wrap Title|safari-wrap-url')"
check "minmacs: the already failed part also recorded its undo request" "failed|1" \
  "$(sqlite3 "$mx_log" "SELECT state, json_extract(body, '\$.payload.undoAsked') FROM rows WHERE rid='safari-wrap-failed' ORDER BY row DESC LIMIT 1;")"
check "minmacs: noting an undo request for a failed part omits Safari tab details" 0 "$(mx_private_rows)"
check "minmacs: a Wrap Up can retry reopening Safari from the original row" 0 "$(mxe cli restore safari-wrap >/dev/null; echo $?)"
check "minmacs: a Safari trim with saved hosts still reopens its tab" 0 "$(mxe cli restore safari-with-hosts >/dev/null; echo $?)"
check "minmacs: each saved Safari URL was reopened once" "['$mx_wrap_url', '$mx_trim_url']" "$(json "j['opened'][-2:]" <"$mx_edge_tabs")"
check "minmacs: all new undo rows omit Safari URLs, titles and hosts" 0 "$(mx_private_rows)"
