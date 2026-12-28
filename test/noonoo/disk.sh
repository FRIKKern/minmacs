# shellcheck shell=bash disable=SC2154,SC2086
# The account of the whole disk, Core/Know/MMDiskAccount.h: used is always measured, not measured yet, or not visible.
# Sourced by test/noonoo.sh. Made-up numbers and folders inside $nn, and one small APFS disk image of this run's own.
echo "-- the account of the whole disk"
nd="$nn/disk"; mkdir -p "$nd"
nd_g=1073741824
# nd_read <used> <free>: a reading in GB of a 494 GB disk whose other volumes use 14 GB.
nd_read() { echo "$(($1 * nd_g)),$((14 * nd_g)),$(($2 * nd_g)),$((494 * nd_g))"; }
# nd_walk <measured> <used before> <used after> <complete> <full disk> [locked] [readable dirs_cleaner]: a walk, in GB.
nd_walk() {
  python3 -c '
import json, sys
g = 1073741824
m, before, after = (int(float(x) * g) for x in sys.argv[1:4])
locked = [{"path": p, "why": "permission" if p.startswith("/private") else "fullDisk"} for p in sys.argv[6].split(",") if p]
cleaner = int(float(sys.argv[7]) * g)
parts = [{"path": "/Applications", "bytes": m - cleaner}] + ([{"path": "/private/var/dirs_cleaner", "bytes": cleaner}] if cleaner else [])
print(json.dumps({"measured": m, "usedBefore": before, "usedAfter": after, "complete": sys.argv[4] == "1", "fullDisk": sys.argv[5] == "1",
                  "locked": locked, "lockedCount": len(locked), "parts": parts, "nearlyFull": True}))' "$1" "$2" "$3" "$4" "$5" "${6:-}" "${7:-0}"
}
nd_cleaner=/private/var/dirs_cleaner
nd_full=$(nd_read 460 20)
nd_case() { nnt disk-account "$@" 2>/dev/null; }
# nd_say <name> <want header> <want line> <want words> <reading> <walk> [hours old]: prints the text of the case too.
nd_say() {
  nd_name=$1 nd_h=$2 nd_l=$3 nd_w=$4; shift 4
  nd_got=$(nd_case "$@")
  check "noonoo: disk, $nd_name" "$nd_h | $nd_l | $nd_w | adds True" \
    "$(printf '%s' "$nd_got" | python3 -c 'import json,sys; j=json.load(sys.stdin); print(j["header"], "|", j["line"], "|", j["words"], "| adds", j["adds"])')"
}

nd_say "nearly full, little to free and a locked folder" "About 140 GB MinMacs cannot see" "2.8 GB to free · 20 GB left · 1 item · Idle" \
  "About 460 GB used: 320 GB measured, 140 GB not visible. Locked: $nd_cleaner. Ask whoever runs this Mac." \
  "$nd_full" "$(nd_walk 320 460 460 1 1 $nd_cleaner)"
check "noonoo: disk, all of it fits the menu, and a screen reader hears it first" "True True" \
  "$(printf '%s' "$nd_got" | json 'str(j["words"] in j["fits"]) + " " + str(j["spoken"].startswith("MinMacs cannot see about 140 GB on this disk. "))')"
check "noonoo: disk, the locked folder's line says what it is" True \
  "$(printf '%s' "$nd_got" | json 'any(l == "  /private/var/dirs_cleaner, locked. It belongs to dirs_cleaner, the macOS tool that removes the contents of folders." for l in j["lines"])')"
check "noonoo: disk, no word asks for a password, a command or a removal" 0 \
  "$(printf '%s' "$nd_got" | json 'j["words"] + " ".join(j["lines"])' | grep -ciE 'sudo|password|rm |delete it|remove it')"
nd_say "under 10 GB apart keeps the usual header" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used: 451 GB measured, 9 GB not visible. Locked: $nd_cleaner. Ask whoever runs this Mac." \
  "$nd_full" "$(nd_walk 451 460 460 1 1 $nd_cleaner)"
nd_say "10 GB apart leads" "About 10 GB MinMacs cannot see" "2.8 GB to free · 20 GB left · 1 item · Idle" \
  "About 460 GB used: 450 GB measured, 10 GB not visible. Locked: $nd_cleaner. Ask whoever runs this Mac." \
  "$nd_full" "$(nd_walk 450 460 460 1 1 $nd_cleaner)"
nd_say "10 GB apart leads on a roomy disk too" "About 10 GB MinMacs cannot see" "2.8 GB to free · 280 GB left · 1 item · Idle" \
  "About 200 GB used: 190 GB measured, 10 GB not visible. No folder is locked. Local snapshots or deleted files still open may hold it. A restart closes such files." \
  "$(nd_read 200 280)" "$(nd_walk 190 200 200 1 1)"
nd_say "a roomy disk within 5 GB says nothing" "2.8 GB to free" "1 item · Idle" None "$(nd_read 200 280)" "$(nd_walk 196 200 200 1 1)"
nd_say "a folder behind Full Disk Access" "About 40 GB MinMacs cannot see" "2.8 GB to free · 20 GB left · 1 item · Idle" \
  "About 460 GB used: 420 GB measured, 40 GB not visible. Give MinMacs Full Disk Access in System Settings." \
  "$nd_full" "$(nd_walk 420 460 460 1 0 /Users/x/Documents)"
nd_say "a walk that did not finish gives no hidden size" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used: 120 GB measured so far, the rest not measured yet. MinMacs measures again on its own." \
  "$nd_full" "$(nd_walk 120 460 460 0 1)"
check "noonoo: disk, and its JSON says so too" "partial None" "$(printf '%s' "$nd_got" | json 'j["state"] + " " + str(j["cannotSeeBytes"])')"
nd_say "an old walk says its age and no hidden size" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used. MinMacs last measured the disk 3 days ago, too long ago to say what it holds now. MinMacs measures again on its own." \
  "$nd_full" "$(nd_walk 320 460 460 1 1)" 72
nd_say "no walk yet" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used. MinMacs has not measured the disk yet, and starts on its own." "$nd_full" -
nd_say "a disk that changed a lot during the walk" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used. The disk changed too much for the last measurement to add up. MinMacs measures again on its own." \
  "$nd_full" "$(nd_walk 320 440 460 1 1)"
nd_say "what was written since is not measured yet, never hidden" "About 140 GB MinMacs cannot see" "2.8 GB to free · 14 GB left · 1 item · Idle" \
  "About 466 GB used: 320 GB measured, 6 GB not measured yet, 140 GB not visible. Locked: $nd_cleaner. Ask whoever runs this Mac." \
  "$(nd_read 466 14)" "$(nd_walk 320 460 460 1 1 $nd_cleaner)"
nd_say "dirs_cleaner that can be read is measured and named" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used: 457 GB measured, 3 GB not visible. $nd_cleaner holds about 72 GB." \
  "$nd_full" "$(nd_walk 457 460 460 1 1 '' 72)"
nd_say "with no dirs_cleaner nothing names it" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used: 457 GB measured, 3 GB not visible." "$nd_full" "$(nd_walk 457 460 460 1 1)"
nd_say "clones counted past what is used never go below zero" "2.8 GB to free" "20 GB left · 1 item · Idle" \
  "About 460 GB used: 460 GB measured, under 1 GB not visible." "$nd_full" "$(nd_walk 470 460 460 1 1)"

echo "-- the same, as Observatory says it"
# nd_obs <name> <want, with a time written TIME> <reading> <walk> [hours old]
nd_obs() {
  nd_name=$1 nd_w=$2; shift 2
  check "noonoo: disk, Observatory, $nd_name" "$nd_w" \
    "$(nd_case "$@" | json 'j["observatory"]' | sed -E 's/[0-9]+\. [a-z]+ kl\. [0-9][0-9]:[0-9][0-9]/TIME/')"
}
nd_lock="1 mappe er låst. Størrelsen er ukjent."
nd_limited="MinMacs målte disken uten full disktilgang."
nd_obs "a locked system folder does not explain missing access or the size" "Ca. 140 GiB på denne disken kan ikke MinMacs se | $nd_limited" "$nd_full" "$(nd_walk 320 460 460 1 0 $nd_cleaner)"
nd_obs "a locked folder" "Ca. 140 GiB på denne disken kan ikke MinMacs se | $nd_lock" "$nd_full" "$(nd_walk 320 460 460 1 1 $nd_cleaner)"
nd_obs "a folder behind Full Disk Access" "Ca. 40 GiB på denne disken kan ikke MinMacs se | $nd_limited" "$nd_full" "$(nd_walk 420 460 460 1 0 /Documents)"
nd_obs "no locked folder" "Ca. 6 GiB på denne disken kan ikke MinMacs se | Ingen mappe er låst. Øyeblikksbilder eller slettede filer som fortsatt er åpne, kan ta plassen. En omstart lukker slike filer." "$nd_full" "$(nd_walk 454 460 460 1 1)"
nd_obs "quiet within 5 GB, also on a nearly full disk with a locked folder" quiet "$nd_full" "$(nd_walk 456 460 460 1 1 $nd_cleaner)"
nd_obs "half a walk" "Bare en del av disken er målt | Ca. 120 av 460 GiB ble målt TIME. MinMacs måler igjen av seg selv." "$nd_full" "$(nd_walk 120 460 460 0 1 $nd_cleaner)"
nd_obs "an old walk" "Målingen av disken er gammel | Den er fra TIME. MinMacs måler igjen av seg selv." "$nd_full" "$(nd_walk 320 460 460 1 1)" 72
nd_obs "a disk that changed" "Målingen av disken stemmer ikke lenger | Den er fra TIME, og mye har endret seg. MinMacs måler igjen av seg selv." "$nd_full" "$(nd_walk 320 440 460 1 1)"
nd_obs "no walk yet" "Disken er ikke målt ennå | MinMacs måler den i bakgrunnen av seg selv." "$nd_full" -

# What fills the disk after a walk: 350 GB then, 422 GB now, and little out of sight at the time.
nd_filled=$(nd_read 422 20)
nd_obs "72 GB came since the last walk" "Ca. 72 GiB er kommet til siden forrige måling | Disken ble målt TIME. MinMacs måler snart igjen." "$nd_filled" "$(nd_walk 348 350 350 1 1 $nd_cleaner)"
check "noonoo: disk, and the next walk is due after 30 minutes, not a day" "1800 21600 86400 7200" \
  "$(nd_case "$nd_filled" "$(nd_walk 348 350 350 1 1)" | json 'j["next"]') $(nd_case "$nd_full" "$(nd_walk 458 460 460 1 1)" | json 'j["next"]') $(nd_case "$(nd_read 200 280)" "$(nd_walk 198 200 200 1 1)" | json 'j["next"]') $(nd_case "$nd_full" "$(nd_walk 120 460 460 0 1)" | json 'j["next"]')"
nd_obs "more came than it could not see" "Ca. 72 GiB er kommet til siden forrige måling | Disken ble målt TIME. MinMacs måler snart igjen. Ca. 20 GiB til kunne den ikke se." "$nd_filled" "$(nd_walk 330 350 350 1 1)"
nd_obs "it could not see more than what came" "Ca. 100 GiB på denne disken kan ikke MinMacs se | $nd_lock Ca. 72 GiB er kommet til siden forrige måling." "$nd_filled" "$(nd_walk 250 350 350 1 1 $nd_cleaner)"
nd_obs "4 GB more is no news" quiet "$(nd_read 354 100)" "$(nd_walk 350 350 350 1 1)"
nd_obs "4 GB more and 2 GB out of sight are 6 GB not accounted for" "Ca. 4 GiB er kommet til siden forrige måling | Disken ble målt TIME. MinMacs måler igjen av seg selv. Ca. 2 GiB til kunne den ikke se." "$(nd_read 354 100)" "$(nd_walk 348 350 350 1 1)"
check "noonoo: disk, a roomy disk that took 72 GB since says so in the CLI too" "About 422 GB used: 348 GB measured, 72 GB not measured yet, 2 GB not visible." \
  "$(nd_case "$(nd_read 422 58)" "$(nd_walk 348 350 350 1 1)" | json 'j["words"]')"
nd_obs "a saved walk with no reading of the disk is no walk" "Disken er ikke målt ennå | MinMacs måler den i bakgrunnen av seg selv." "$nd_full" "$(nd_walk 0 0 0 1 1)"
check "noonoo: disk, Observatory's explanation changes what is published" True \
  "$([ "$(nd_case "$(nd_read 300 180)" "$(nd_walk 120 300 300 0 1)" | json 'j["said"].rsplit("|", 1)[0]')" != "$(nd_case "$(nd_read 310 170)" "$(nd_walk 120 300 300 0 1)" | json 'j["said"].rsplit("|", 1)[0]')" ] && echo True)"
# A line that holds still. nd_gb <GB, with a fraction>: bytes.
nd_gb() { python3 -c 'import sys; print(",".join(str(int(float(x) * 1073741824)) for x in sys.argv[1:]))' "$@"; }
nd_near() { echo "$(nd_gb "$1"),$((14 * nd_g)),$((100 * nd_g)),$((494 * nd_g))"; }
nd_flat=$(nd_walk 350 350 350 1 1); nd_ten=$(nd_walk 340 350 350 1 1)
nd_line() { nd_case "$@" | json 'j["observatory"].split(" | ")[0]'; }
nd_came() { echo "Ca. $1 GiB er kommet til siden forrige måling"; }
check "noonoo: disk, Observatory's line comes at 5 GiB, stays at 4.5 and goes under 4" "quiet | $(nd_came 5) | $(nd_came 5) | quiet" \
  "$(nd_line "$(nd_near 354.5)" "$nd_flat") | $(nd_line "$(nd_near 355)" "$nd_flat") | $(NN_DISK_SHOWN=$(nd_gb 355) nd_line "$(nd_near 354.6)" "$nd_flat") | $(NN_DISK_SHOWN=$(nd_gb 355) nd_line "$(nd_near 353.9)" "$nd_flat")"
check "noonoo: disk, a new walk starts afresh: what showed about the last one does not hold its line" quiet \
  "$(NN_DISK_OLDER=1 NN_DISK_SHOWN=$(nd_gb 355) nd_line "$(nd_near 354.6)" "$nd_flat")"
check "noonoo: disk, with nothing shown before, each state has its line and none ends the process" "$(nd_came 20) | Ca. 10 GiB på denne disken kan ikke MinMacs se | Målingen av disken stemmer ikke lenger | Disken er ikke målt ennå" \
  "$(nd_line "$(nd_near 370)" "$nd_flat") | $(nd_line "$(nd_near 350)" "$nd_ten") | $(nd_line "$(nd_near 340)" "$nd_flat") | $(nd_line "$(nd_near 350)" -)"
nd_obs "4.5 GiB of each is 9 GiB not accounted for" "Ca. 5 GiB på denne disken kan ikke MinMacs se | Ingen mappe er låst. Øyeblikksbilder eller slettede filer som fortsatt er åpne, kan ta plassen. En omstart lukker slike filer. Ca. 5 GiB er kommet til siden forrige måling." \
  "$(nd_near 354.5)" "$(nd_walk 345.5 350 350 1 1)"
nd_obs "a walk that nearly finished never says 100 of 100" "Bare en del av disken er målt | Målingen TIME ble ikke ferdig. MinMacs måler igjen av seg selv." "$(nd_read 100 380)" "$(nd_walk 99.8 100 100 0 1)"
check "noonoo: disk, and neither does the CLI" "About 460 GB used. The last measuring did not finish. MinMacs measures again on its own." \
  "$(nd_case "$nd_full" "$(nd_walk 459.8 460 460 0 1)" | json 'j["words"]')"
nd_same='{}'
# nd_row <row> <walk> <reading> [JSON to add]: a walk that was the row-th early one.
nd_row() { nd_case "$3" "$(printf '%s' "$2" | python3 -c 'import json,sys; w=json.load(sys.stdin); w["row"]=int(sys.argv[1]); w.update(json.loads(sys.argv[2])); print(json.dumps(w))' "$1" "${4:-"$nd_same"}")"; }
nd_next() { nd_row "$@" | json 'str(int(j["next"])) + ">" + str(j["row"])'; }
check "noonoo: disk, a disk that never rests is measured after 30 minutes, 2 hours and then every 6" "1800>1 7200>2 21600>2 21600>2" \
  "$(for n in 0 1 2 9; do nd_next $n "$nd_flat" "$(nd_near 360)"; done | paste -sd' ' -)"
check "noonoo: disk, walks that do not finish wait 2 hours, then 6, and a quiet disk a day whatever came before" "7200>1 21600>2 21600>2 86400>0" \
  "$(for n in 0 1 2; do nd_next $n "$(nd_walk 120 350 350 0 1)" "$(nd_near 350)"; done | paste -sd' ' -) $(nd_next 2 "$nd_flat" "$(nd_near 351)")"
nd_low="$(nd_gb 351),0,$((20 * nd_g)),$((494 * nd_g))"
check "noonoo: disk, after a long pause 20 GiB at once, or a disk that became nearly full, is measured after 30 minutes" "1800>1 1800>1 21600>0" \
  "$(nd_next 2 "$nd_flat" "$(nd_near 370)") $(nd_next 2 "$nd_flat" "$nd_low" '{"nearlyFull": false}') $(nd_next 2 "$nd_flat" "$nd_low")"
nd_soon() { json '"snart" in j["observatory"]'; }
check "noonoo: disk, soon is said only when it is" "True False False" \
  "$(nd_row 0 "$nd_flat" "$(nd_near 360)" | nd_soon) $(nd_row 2 "$nd_flat" "$(nd_near 360)" | nd_soon) $(NN_DISK_SHOWN=$(nd_gb 355) nd_case "$(nd_near 354.5)" "$nd_flat" | nd_soon)"
check "noonoo: disk, a walk dated ahead of the clock is no walk, so the disk is measured" "unmeasured" "$(nd_case "$nd_full" "$nd_flat" -48 | json 'j["state"]')"
check "noonoo: disk, nor is one whose lists hold something else" "unmeasured unmeasured" \
  "$(nd_row 0 "$nd_flat" "$nd_full" '{"parts": "x"}' | json 'j["state"]') $(nd_row 0 "$nd_flat" "$nd_full" '{"locked": ["x"]}' | json 'j["state"]')"
nd_over=$(nd_case "$nd_full" "$(nd_walk 470 460 460 1 1 '' 70)")
check "noonoo: disk, folders that count more than is used are still listed, and the difference is said" "True True True" \
  "$(printf '%s' "$nd_over" | json '" ".join(str(x in j["lines"]) for x in ["     400.0 GB  /Applications", "      70.0 GB  /private/var/dirs_cleaner", "     -10.0 GB  blocks that clones share and that counted twice, or space freed since"])')"

echo "-- the walk behind it"
nd_r="$nd/root"
mkdir -p "$nd_r/Applications/Game" "$nd_r/Users/me/Documents" "$nd_r/Users/me/code" "$nd_r$nd_cleaner"
dd if=/dev/zero of="$nd_r/Applications/Game/data" bs=1048576 count=3 2>/dev/null
cp -c "$nd_r/Applications/Game/data" "$nd_r/Users/me/code/clone"
ln "$nd_r/Applications/Game/data" "$nd_r/Users/me/code/link"
dd if=/dev/zero of="$nd_r/Users/me/Documents/report" bs=1048576 count=2 2>/dev/null
dd if=/dev/zero of="$nd_r$nd_cleaner/old" bs=1048576 count=4 2>/dev/null
nd_mb='round(sum(p["bytes"] for p in j["parts"]) / 1048576), round(j["measured"] / 1048576), j["complete"]'
nd_open=$(nnt disk-walk "$nd_r" /Users/me 1 60)
check "noonoo: disk, a clone and a hard link count once, and the parts add up to what is measured" "9 9 True" "$(printf '%s' "$nd_open" | json "$nd_mb")"
check "noonoo: disk, a readable dirs_cleaner is a part of its own" "4 0" \
  "$(printf '%s' "$nd_open" | json 'str([p["bytes"] >> 20 for p in j["parts"] if p["path"] == "/private/var/dirs_cleaner"][0]) + " " + str(j["lockedCount"])')"
check "noonoo: disk, without Full Disk Access a folder macOS asks about is left alone" "[('/Users/me/Documents', 'fullDisk')] 7" \
  "$(nnt disk-walk "$nd_r" /Users/me 0 60 | json 'str([(x["path"], x["why"]) for x in j["locked"]]) + " " + str(round(j["measured"] / 1048576))')"
chmod 000 "$nd_r$nd_cleaner"
check "noonoo: disk, a locked dirs_cleaner is named and not measured" "[('/private/var/dirs_cleaner', 'permission')] 5" \
  "$(nnt disk-walk "$nd_r" /Users/me 1 60 | json 'str([(x["path"], x["why"]) for x in j["locked"]]) + " " + str(round(j["measured"] / 1048576))')"
check "noonoo: disk, a walk with no time left says it is unfinished, and still names the locked folder" "False 1" \
  "$(nnt disk-walk "$nd_r" /Users/me 1 0 | json 'str(j["complete"]) + " " + str(j["lockedCount"])')"
chmod 700 "$nd_r$nd_cleaner"
check "noonoo: disk, the walk left every file in place" yes \
  "$([ -f "$nd_r$nd_cleaner/old" ] && [ -f "$nd_r/Users/me/code/clone" ] && [ -f "$nd_r/Users/me/Documents/report" ] && echo yes || echo no)"
rm -rf "$nd_r$nd_cleaner"
check "noonoo: disk, no dirs_cleaner, no word of it" 0 "$(nnt disk-walk "$nd_r" /Users/me 1 60 | grep -c dirs_cleaner)"

# One path longer than macOS takes, and one folder deeper than the walk goes. Neither stops the walk.
python3 -I - "$nd/deep" <<'PY'
import os, sys
os.makedirs(sys.argv[1]); home = os.getcwd()
os.chdir(sys.argv[1])
for n in range(7):
    os.mkdir(str(n) * 200); os.chdir(str(n) * 200)
open("data", "wb").write(b"x" * 2097152)
os.chdir(sys.argv[1])
for n in range(140):
    os.mkdir("d"); os.chdir("d")
PY
check "noonoo: disk, a path of 1400 characters is measured, and a folder 129 deep is left out and named" "True 2 ['deep']" \
  "$(nnt disk-walk "$nd/deep" "" 1 60 | json 'str(j["complete"]) + " " + str(round(j["measured"] / 1048576)) + " " + str([x["why"] for x in j["skipped"]])')"
mkdir -p "$nd/vols/Volumes/Other"; dd if=/dev/zero of="$nd/vols/Volumes/Other/file" bs=1048576 count=3 2>/dev/null
check "noonoo: disk, /Volumes is never opened, and that is said" "0 [{'path': '/Volumes', 'why': 'mounts'}]" \
  "$(nnt disk-walk "$nd/vols" "" 1 60 | json 'str(j["measured"] >> 20) + " " + str(j["skipped"])')"
check "noonoo: disk, with no list of mounted volumes no walk starts" "no walk" "$(NN_DISK_NO=mounts nnt disk-walk "$nd_r" /Users/me 1 60)"
check "noonoo: disk, with no reading of the volume there is no result" "no walk" "$(NN_DISK_NO=reading nnt disk-walk "$nd_r" /Users/me 1 60)"

# A real APFS container with two volumes, which takes 1 GB or more, in an image that grows only as it fills, so the sum is held against what a volume itself says it uses.
nd_img="$nd/disk.sparseimage"; nd_at="$nd/mount"; nd_two="$nd/mount2"; mkdir -p "$nd_at" "$nd_two"
fixture_run 120 /usr/bin/hdiutil create -type SPARSE -size 1200m -fs APFS -volname "mm-disk-$$" "$nd_img" >"$nd/hdiutil.txt" 2>&1
/usr/bin/hdiutil attach -nobrowse -owners on -mountpoint "$nd_at" "$nd_img" >"$nd/attach.txt" 2>&1
nd_dev=$(awk '/^\/dev\/disk/ {print $1; exit}' "$nd/attach.txt")
check "noonoo: disk, the APFS fixture attaches" yes "$([ -n "$nd_dev" ] && [ "$(stat -f %d "$nd_at")" != "$(stat -f %d "$nd")" ] && echo yes || echo no)"
if [ -n "$nd_dev" ]; then
  nd_vol=$(df "$nd_at" | awk 'NR == 2 {print $1}'); nd_container=${nd_vol%s*}
  fixture_run 60 /usr/sbin/diskutil apfs addVolume "$nd_container" APFS "mm-other-$$" -nomount >"$nd/addvolume.txt" 2>&1
  # Mounted in a step of its own: only root may add a volume at a mount point of its choice.
  /usr/sbin/diskutil mount nobrowse -mountPoint "$nd_two" "${nd_container}s2" >>"$nd/addvolume.txt" 2>&1
  nd_other=$([ "$(stat -f %d "$nd_two")" != "$(stat -f %d "$nd")" ] && echo yes || echo no)
  check "noonoo: disk, a second volume joins the container" yes "$nd_other"
  [ "$nd_other" = yes ] || cat "$nd/addvolume.txt" >&2
  [ "$nd_other" = yes ] && dd if=/dev/zero of="$nd_two/other" bs=1048576 count=60 2>/dev/null
  mkdir -p "$nd_at/Users/me/work" "$nd_at/private/var/dirs_cleaner"
  dd if=/dev/zero of="$nd_at/Users/me/work/file" bs=1048576 count=40 2>/dev/null
  cp -c "$nd_at/Users/me/work/file" "$nd_at/Users/me/work/clone"
  ln "$nd_at/Users/me/work/file" "$nd_at/Users/me/work/link"
  dd if=/dev/zero of="$nd_at/private/var/dirs_cleaner/old" bs=1048576 count=30 2>/dev/null
  fixture_run 60 /bin/sync
  nd_a=$(nnt disk-walk "$nd_at" /Users/me 1 60)
  printf '%s' "$nd_a" | json '"  note  read: used %.1f MB, measured %.1f, not visible %.1f, others %.1f" % tuple(j[k] / 1048576 for k in ("used", "measured", "cannotSee", "others"))'
  check "noonoo: disk, on a real volume what is measured is what it says is used, within 5 MB" "whole True True" \
    "$(printf '%s' "$nd_a" | json 'j["state"] + " " + str(j["adds"]) + " " + str(abs(j["used"] - j["measured"]) < 5 * 1048576)')"
  [ "$nd_other" = yes ] && check "noonoo: disk, the other volume's 60 MB is told apart, never hidden" True "$(printf '%s' "$nd_a" | json 'j["others"] >= 60 * 1048576')"
  chmod 000 "$nd_at/private/var/dirs_cleaner"
  nd_b=$(nnt disk-walk "$nd_at" /Users/me 1 60)
  chmod 700 "$nd_at/private/var/dirs_cleaner"
  check "noonoo: disk, a locked folder's 30 MB shows as not visible" "True True" \
    "$(printf '%s' "$nd_b" | json 'str(30 * 1048576 <= j["cannotSee"] < 35 * 1048576) + " " + str(j["adds"])')"
  : >"$nd_at/Users/me/work/growing"
  check "noonoo: disk, a file that grows during the walk still adds up" "whole True" \
    "$(nnt disk-walk "$nd_at" /Users/me 1 60 "$nd_at/Users/me/work/growing" | json 'j["state"] + " " + str(j["adds"])')"
  # The other volume inside the folder that is walked: mounted before the walk, once it has begun, and in the moment
  # between the look at the folder and its opening. It is never entered.
  if [ "$nd_other" = yes ]; then
    nd_in="$nd_at/Users/me/inner"; mkdir -p "$nd_in"
    nd_mount="/usr/sbin/diskutil mount nobrowse -mountPoint '$nd_in' ${nd_container}s2 >>'$nd/inner.txt' 2>&1"
    nd_off() { /usr/sbin/diskutil unmount "$1" >>"$nd/inner.txt" 2>&1; }
    nd_inner() { json 'str(j["crossed"]) + " " + str(j["hooked"]) + " " + str(round(j["measured"] / 1048576)) + " " + str(j["complete"])'; }
    nd_off "$nd_two"
    check "noonoo: disk, a volume mounted once the walk has begun is not entered" "0 1 71 True" "$(NN_DISK_HOOK="$nd_mount" nnt disk-walk "$nd_at" /Users/me 1 60 | nd_inner)"
    check "noonoo: disk, nor one that was mounted before" "0 0 71 True" "$(nnt disk-walk "$nd_at" /Users/me 1 60 | nd_inner)"
    nd_off "$nd_in"
    check "noonoo: disk, nor one mounted right before the folder is opened" "0 1 71 True" \
      "$(NN_DISK_LATE=inner NN_DISK_HOOK="$nd_mount" nnt disk-walk "$nd_at" /Users/me 1 60 | nd_inner)"
    check "noonoo: disk, and the volume was mounted there all along" yes "$([ -f "$nd_in/other" ] && echo yes || { cat "$nd/inner.txt" >&2; echo no; })"
  fi
  /usr/bin/hdiutil detach "$nd_dev" >/dev/null 2>&1 || /usr/bin/hdiutil detach -force "$nd_dev" >/dev/null 2>&1
else
  cat "$nd/hdiutil.txt" "$nd/attach.txt" >&2
fi

echo "-- one text for the menu, status and the window"
nnt disk-save "$(nd_walk 320 460 460 1 1 $nd_cleaner)"
nd_t() { MINMACS_TEST_DISK_ACCOUNT="$nd_full" nnt "$@" 2>/dev/null; }
nd_words="About 460 GB used: 320 GB measured, 140 GB not visible. Locked: $nd_cleaner. Ask whoever runs this Mac."
check "noonoo: disk, status leads with it and says why on the next line" "1 1" \
  "$(nd_t verb status | grep -c '^Disk  *About 140 GB MinMacs cannot see, .* to free · 20 GB left') $(nd_t verb status | grep -cxF "  $nd_words")"
check "noonoo: disk, status --json has the account" "140 whole" "$(nd_t verb status --json | json 'str(j["disk"]["cannotSeeBytes"] >> 30) + " " + j["disk"]["state"]')"
check "noonoo: disk, clutter list says the same" "1 1" "$(nd_t verb clutter list | grep -c '^Disk: About 140 GB MinMacs cannot see · ') $(nd_t verb clutter list | grep -cF "$nd_words")"
check "noonoo: disk, clutter disk opens with it" "MinMacs cannot see about 140 GB on this disk." "$(nd_t verb clutter disk | head -1)"
check "noonoo: disk, the window's disk side opens with it" 1 "$(nd_t verb window --json | grep -c 'MinMacs cannot see about 140 GB on this disk.')"
check "noonoo: disk, a test home reads no real disk" "1 0" "$(nnt verb clutter disk >/dev/null 2>&1; echo $?) $(nnt verb status 2>/dev/null | grep -c 'cannot see')"
if [ "${MINMACS_TEST_HEADLESS:-0}" != 1 ]; then
  nd_out="$ROOT/build/render/noonoo-disk"
  rm -rf "$nd_out"; mkdir -p "$nd_out"
  nd_t render "$nd_out" >/dev/null
  check "noonoo: disk, the menu renders with no layout fault" "0 1" \
    "$(grep -c '^FAIL' "$nd_out/checks.txt") $(grep -c '^TEXT header About 140 GB MinMacs cannot see' "$nd_out/checks.txt")"
  grep '^FAIL' "$nd_out/checks.txt" | head -5
fi
