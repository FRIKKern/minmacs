# ===== provision: what a fleet Mac needs, and what still needs a person, D3 and D9 =====
# Sourced by test.sh after core. tools/provision.sh runs here only with --dry-run, against fixture Macs inside
# $MINMACS_HOME: a fake minmacs in test/provision that answers from a fixture device --json and writes each call it
# gets, fake fdesetup and socketfilterfw, a fake sudo that only writes that it was called, a SoftwareUpdate prefs file
# of its own, a fixture app folder and a fake canary release folder, so nothing reaches the network. One case runs the
# built binary, cold, in a home of its own. Nothing here changes this Mac or its prefs.
pv="$MINMACS_HOME_P/provision.$$"
mkdir -p "$pv"
PV_TOOLS="$ROOT/test/provision"
pv_limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }

# pv_mac <name> <key=value...>: a fixture Mac. The words go to device.py, and a few are the Mac's other facts:
# pref (the unattended pref), firewall (1 or 0), filevault (On or Off), auto (the automatic update pref), inApp.
pv_mac() {
  n="$1"; shift
  d="$pv/$n"; rm -rf "$d"; mkdir -p "$d/app/MinMacs.app" "$d/swu"
  python3 -I "$PV_TOOLS/device.py" "$d/device.json" "$@"
  pref=false; fw=1; fv=Off; auto=false; inapp=1
  for w in "$@"; do
    case "$w" in pref=*) pref=${w#pref=} ;; firewall=*) fw=${w#firewall=} ;; filevault=*) fv=${w#filevault=} ;;
                 auto=*) auto=${w#auto=} ;; inApp=false) inapp=0 ;; esac
  done
  printf '{"unattended": %s, "pref": %s, "env": null}\n' "$pref" "$pref" >"$d/unattended.json"
  echo "$fw" >"$d/firewall"; echo "$fv" >"$d/filevault"; echo "$inapp" >"$d/in-app"
  [ "$auto" = unset ] || defaults write "$d/swu/su" AutomaticallyInstallMacOSUpdates -bool "$auto"
  mkdir -p "$pv/canary"; printf '{"stamp": "2.0.0+abc1234", "commit": "abc1234", "contains": ["abc1234"]}\n' >"$pv/canary/build.json"
}
# pv_run <name> <out> <provision words...>: runs the checkout's tools/provision.sh on that Mac. PV_BIN, PV_SOURCE and
# PV_SCRIPT name another minmacs, canary source or script for one run.
pv_run() {
  n="$1"; o="$2"; shift 2; d="$pv/$n"
  pv_limit 60 env PATH="$PV_TOOLS:$PATH" PV_MAC="$d" MINMACS_BIN="${PV_BIN:-$PV_TOOLS/minmacs}" MINMACS_APP="$d/app/MinMacs.app" \
    MINMACS_CANARY_SOURCE="${PV_SOURCE:-$pv/canary}" MINMACS_PROVISION_FIREWALL="$PV_TOOLS/socketfilterfw" \
    MINMACS_PROVISION_SWU="$d/swu/su" MINMACS_CANARY_REPO=none/none sh "${PV_SCRIPT:-$ROOT/tools/provision.sh}" "$@" \
    </dev/null >"$d/$o" 2>"$d/$o.err"
}
pv_j() { json "$2" <"$pv/$1"; }
# The verbs the fake minmacs got that change something: anything but version, device --json, unattended --json.
pv_changes() { grep -vE '^(version|device --json|unattended --json)$' "$pv/$1/calls.log" 2>/dev/null | paste -sd'|' -; }

echo "-- the script: POSIX sh, and it never runs sudo"
check "provision: sh -n passes" 0 "$(sh -n tools/provision.sh; echo $?)"
check "provision: bash --posix -n passes" 0 "$(bash --posix -n tools/provision.sh; echo $?)"
# A sudo appears only inside a string a person reads, never as a command: not at a line's start, after ; & | ( or
# a keyword, in $( or after exec, env, nice or command.
pv_sudo='(^|[;&|(]|\$\(|\b(then|do|else|exec|env|command)|nice( -n [0-9]+)?)[[:space:]]*sudo\b'
check "provision: no line runs sudo" "" "$(grep -nE "$pv_sudo" tools/provision.sh | paste -sd' ' -)"
printf '  sudo a\nx=$(sudo b)\nif c; then sudo d; fi\nnice -n 10 sudo e\nwarn "a person runs: sudo f"\n' >"$pv/planted.sh"
check "provision: and that check finds a planted sudo, not a printed one" "1 2 3 4" "$(grep -nE "$pv_sudo" "$pv/planted.sh" | cut -d: -f1 | paste -sd' ' -)"
check "provision: it never builds" "" "$(grep -nE '(^|[;&|(]|then|do)[[:space:]]*(sh |\./)?(build\.sh|install\.sh)' tools/provision.sh | paste -sd' ' -)"
check "provision: it writes no prefs with defaults" "" "$(grep -nE 'defaults (write|delete)|PlistBuddy' tools/provision.sh | grep -v 'sudo defaults write' | paste -sd' ' -)"

echo "-- a fresh fleet Mac, --fleet --dry-run"
pv_mac fresh displaySleep=10 name="Ada’s MacBook Pro" build=2.0.0+0ld0000 firewall=0 filevault=On auto=true
pv_run fresh out.json --fleet --dry-run --json
check "provision: exits 0" 0 "$?"
check "provision: --json is one object of the documented shape" \
  "schema mode dryRun installed version canary unattended actions done needsPerson warnings checks" \
  "$(pv_j fresh/out.json "' '.join(j.keys())")"
check "provision: needsPerson entries are {what, command}" ok \
  "$(pv_j fresh/out.json "'ok' if j['needsPerson'] and all(sorted(x) == ['command', 'what'] for x in j['needsPerson']) else j['needsPerson']")"
check "provision: the checks have their keys" "automaticMacOSUpdates computerName diskFreeBytes diskTotalBytes displaySleepMinutes fileVault firewall" \
  "$(pv_j fresh/out.json "' '.join(sorted(j['checks']))")"
check "provision: mode, dry run, installed, the versions" "fleet True True 2.0.0+0ld0000 2.0.0+abc1234" \
  "$(pv_j fresh/out.json "' '.join(str(x) for x in (j['mode'], j['dryRun'], j['installed'], j['version'], j['canary']))")"
check "provision: it would install the canary through canary.sh update" 1 \
  "$(pv_j fresh/out.json "sum('install MinMacs 2.0.0+abc1234' in a and 'canary.sh runs update' in a for a in j['actions'])")"
check "provision: it would turn unattended on and keep the screen lit" "1 1" \
  "$(pv_j fresh/out.json "' '.join(str(sum(w in a for a in j['actions'])) for w in ('(minmacs unattended on)', '(minmacs insomnia screen off)'))")"
check "provision: every action says would" ok "$(pv_j fresh/out.json "'ok' if all(a.startswith('would ') for a in j['actions']) else j['actions']")"
check "provision: no lid mode without the rule, which needs a person" "0 1" \
  "$(pv_j fresh/out.json "'%d %d' % (sum('insomnia lid on)' in a for a in j['actions']), sum(x['command'] == 'minmacs unattended off && minmacs insomnia lid on && minmacs unattended on' for x in j['needsPerson']))")"
check "provision: it reports as unattended, as the run would leave it" True "$(pv_j fresh/out.json "j['unattended']")"
check "provision: the fleet notes: firewall, updates, display sleep, name, FileVault" "1 1 1 1 1" \
  "$(pv_j fresh/out.json "' '.join(str(sum(w in x for x in j['warnings'])) for w in ('firewall is off', 'automatic macOS updates are on', 'display sleeps after 10 min', 'computer name', 'fdesetup authrestart'))")"
check "provision: each admin step is printed with sudo for a person" 5 "$(pv_j fresh/out.json "sum('sudo ' in x for x in j['warnings'])")"
check "provision: the checks hold the fixture's facts" "off on on 10 Ada’s MacBook Pro" \
  "$(pv_j fresh/out.json "' '.join(str(j['checks'][k]) for k in ('firewall', 'automaticMacOSUpdates', 'fileVault', 'displaySleepMinutes', 'computerName'))")"
check "provision: --dry-run ran no verb that changes something" "" "$(pv_changes fresh)"
check "provision: sudo was never called" no "$([ -e "$pv/fresh/sudo.log" ] && echo yes || echo no)"
check "provision: --json keeps stdout to the object, progress on stderr" "0 3" \
  "$(grep -c '^==>' "$pv/fresh/out.json") $(grep -c '^==> Would' "$pv/fresh/out.json.err")"

pv_run fresh out.txt --fleet --dry-run
check "provision: the text says dry run, and names what needs a person" "1 1 1" \
  "$(grep -c 'dry run: nothing was changed' "$pv/fresh/out.txt") $(grep -c '^Needs a person, once:' "$pv/fresh/out.txt") $(grep -c '^      minmacs unattended off && minmacs insomnia lid on && minmacs unattended on$' "$pv/fresh/out.txt")"
check "provision: the text lists the checks" 6 "$(sed -n '/^Checks, reported/,$p' "$pv/fresh/out.txt" | grep -cE '^  (Firewall|Automatic macOS updates|FileVault|Display sleep|Free disk|Computer name) ')"

echo "-- the rule in place: lid mode is turned on"
pv_mac rule lidRule=true pref=true screenOff=false
pv_run rule out.json --fleet --dry-run --json
check "provision: with the rule it would turn lid mode on, and nothing else" "would turn Insomnia's lid mode on (minmacs insomnia lid on)" "$(pv_j rule/out.json "'|'.join(j['actions'])")"
check "provision: and the rule needs no person" "[]" "$(pv_j rule/out.json "j['needsPerson']")"

echo "-- a fleet Mac with everything in place: nothing to do, twice"
pv_mac ready lidRule=true lidMode=true pref=true unattended=true screenOff=false
pv_run ready a.json --fleet --dry-run --json; pv_run ready b.json --fleet --dry-run --json
check "provision: no action, no person, no note" "[] [] []" "$(pv_j ready/a.json "'%s %s %s' % (j['actions'], j['needsPerson'], j['warnings'])")"
check "provision: done names each part" 9 "$(pv_j ready/a.json "len(j['done'])")"
check "provision: a second run says the same" same "$(cmp -s "$pv/ready/a.json" "$pv/ready/b.json" && echo same || echo differs)"
pv_run ready a.txt --fleet --dry-run
check "provision: the text says nothing needs a person" 1 "$(grep -c '^Needs a person: nothing.$' "$pv/ready/a.txt")"

echo "-- what a person must allow: notifications, the login item, Gatekeeper"
pv_mac allow lidRule=true lidMode=true pref=true screenOff=false notifications=false login=requiresApproval
xattr -w com.apple.quarantine "0081;00000000;Safari;" "$pv/allow/app/MinMacs.app"
pv_run allow out.json --fleet --dry-run --json
check "provision: notifications, the login item and the quarantine flag need a person" \
  "open 'x-apple.systempreferences:com.apple.Notifications-Settings.extension'|open 'x-apple.systempreferences:com.apple.LoginItems-Settings.extension'|xattr -dr com.apple.quarantine '$pv/allow/app/MinMacs.app'" \
  "$(pv_j allow/out.json "'|'.join(x['command'] for x in j['needsPerson'])")"
check "provision: the login item is named by its place in System Settings" 1 "$(pv_j allow/out.json "sum('System Settings > General > Login Items' in x['what'] for x in j['needsPerson'])")"

pv_mac disk fullDisk=false
pv_run disk out.json --json
check "provision: fullDisk from device points to Full Disk Access settings" \
  "open 'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles'" \
  "$(pv_j disk/out.json "next((x['command'] for x in j['needsPerson'] if 'Full Disk Access' in x['what']), '')")"

echo "-- the app does not run, and the login item is not registered"
pv_mac cold inApp=false login=notRegistered notifications=null
pv_run cold out.json --fleet --dry-run --json
check "provision: it would start the app, then turn the login item on" "1 1" \
  "$(pv_j cold/out.json "'%d %d' % (sum(a.startswith('would start MinMacs') for a in j['actions']), sum('minmacs://login-on' in a for a in j['actions']))")"
check "provision: the notification permission is a note when no app answers" 1 "$(pv_j cold/out.json "sum('notification permission' in x for x in j['warnings'])")"
check "provision: still no verb that changes something" "" "$(pv_changes cold)"

echo "-- a person's own Mac, --dev"
pv_mac dev pref=true unattended=true displaySleep=10 name="Ada’s MacBook Pro" build=2.0.0+0ld0000 filevault=On auto=true firewall=0
pv_run dev out.json --dev --dry-run --json
check "provision: dev would turn unattended off, and only that" "would turn unattended off, as a person uses this Mac (minmacs unattended off)" "$(pv_j dev/out.json "'|'.join(j['actions'])")"
check "provision: dev leaves another commit of the same version as it is, and says so" 1 "$(pv_j dev/out.json "sum('not the newest canary' in x for x in j['warnings'])")"
check "provision: dev reports unattended off" False "$(pv_j dev/out.json "j['unattended']")"
check "provision: dev needs no person for lid mode it does not use" "[]" "$(pv_j dev/out.json "j['needsPerson']")"
check "provision: dev has no fleet notes: updates, display sleep, name, FileVault" "0 0 0 0" \
  "$(pv_j dev/out.json "' '.join(str(sum(w in x for x in j['warnings'])) for w in ('automatic macOS updates', 'display sleeps', 'computer name', 'FileVault'))")"
check "provision: dev still reports the firewall, and the checks" "1 on" "$(pv_j dev/out.json "'%d %s' % (sum('firewall is off' in x for x in j['warnings']), j['checks']['fileVault'])")"
pv_mac dev2 pref=false build=1.9.0+aaa version=1.9.0
pv_run dev2 out.json --dev --dry-run --json
check "provision: dev installs a canary of a newer version, and nothing else" "1 1" \
  "$(pv_j dev2/out.json "'%d %d' % (len(j['actions']), sum('install MinMacs 2.0.0+abc1234' in a for a in j['actions']))")"
pv_mac newer build=2.1.0+fff version=2.1.0
pv_run newer out.json --fleet --dry-run --json
check "provision: a build newer than the canary stays, with a note" "0 1" \
  "$(pv_j newer/out.json "'%d %d' % (sum('install' in a for a in j['actions']), sum('newer than the newest canary' in x for x in j['warnings']))")"
mkdir -p "$pv/canary-old"; printf '{"stamp": "2.0.0+abc1234", "commit": "abc1234"}\n' >"$pv/canary-old/build.json"
pv_mac unlisted build=2.0.0+fff0000
PV_SOURCE="$pv/canary-old" pv_run unlisted out.json --fleet --dry-run --json
unset PV_BIN PV_SOURCE PV_SCRIPT   # a prefix on a function call outlives the call in sh
check "provision: a canary that lists no commits does not replace another commit of its version" "0 1" \
  "$(pv_j unlisted/out.json "'%d %d' % (sum('install MinMacs' in a for a in j['actions']), sum('may be older' in x for x in j['warnings']))")"
# A MinMacs whose device --json gives no build: provision reads the version from "MinMacs 2.0.0, phase 1", comma and all.
pv_mac nobuild build=none version=none
pv_run nobuild out.json --dev --dry-run --json
check "provision: with no build it reads 2.0.0 from the version line, and leaves it as the same version" "2.0.0 0 0 1" \
  "$(pv_j nobuild/out.json "'%s %d %d %d' % (j['version'], sum('install' in a for a in j['actions']), sum('newer than the newest canary' in x for x in j['warnings']), sum('not the newest canary' in x for x in j['warnings']))")"

echo "-- no MinMacs, and no mode"
pv_mac none
PV_BIN="$pv/none/no-minmacs" pv_run none out.json --fleet --dry-run --json
unset PV_BIN PV_SOURCE PV_SCRIPT   # a prefix on a function call outlives the call in sh
check "provision: none installed: it would install the canary, and do nothing else yet" "False 1" \
  "$(pv_j none/out.json "'%s %d' % (j['installed'], len(j['actions']))")"
PV_BIN="$pv/none/no-minmacs" PV_SOURCE="$pv/none/no-release" pv_run none dark.json --fleet --dry-run --json
unset PV_BIN PV_SOURCE PV_SCRIPT   # a prefix on a function call outlives the call in sh
check "provision: no MinMacs and no canary to read: a person installs it, with the command" "0 curl -fsSL https://github.com/none/none/releases/download/canary/canary.sh | sh -s update" \
  "$(pv_j none/dark.json "'%d %s' % (len(j['actions']), j['needsPerson'][0]['command'])")"
pv_mac check build=1.9.0+aaa version=1.9.0
pv_run check out.json --json
check "provision: with no mode it changes nothing and installs nothing" "check []" "$(pv_j check/out.json "'%s %s' % (j['mode'], j['actions'])")"
# Outside a checkout, as when piped from the release, the canary.sh published with the canary does the update.
cp tools/provision.sh "$pv/provision.sh"
PV_SCRIPT="$pv/provision.sh" pv_run dev2 out2.json --dev --dry-run --json
unset PV_BIN PV_SOURCE PV_SCRIPT   # a prefix on a function call outlives the call in sh
check "provision: outside a checkout it uses the published canary.sh, and downloads nothing in a dry run" "1 no" \
  "$(pv_j dev2/out2.json "sum('the canary.sh published with it' in a for a in j['actions'])") $(ls "$pv/canary/canary.sh" >/dev/null 2>&1 && echo yes || echo no)"
# Run as "sh provision.sh" from tools/, $0 has no slash. It is still this checkout's script, so it uses tools/canary.sh.
(cd tools && PV_SCRIPT=provision.sh pv_run dev2 out3.json --dev --dry-run --json)
check "provision: run as sh provision.sh from tools/, it uses this checkout's canary.sh" 1 \
  "$(pv_j dev2/out3.json "sum(\"this checkout's tools/canary.sh\" in a for a in j['actions'])")"
check "provision: an unknown option is a usage error" 2 "$(sh tools/provision.sh --nope >/dev/null 2>&1; echo $?)"

echo "-- the built binary, cold, in a home of its own"
pv_mac real
mkdir -p "$pv/real/home" "$pv/real/bin"
printf '#!/bin/sh\nMINMACS_HOME="%s" MINMACS_COLD=1 exec "%s" "$@"\n' "$pv/real/home" "$BIN" >"$pv/real/bin/minmacs"; chmod +x "$pv/real/bin/minmacs"
PV_BIN="$pv/real/bin/minmacs" pv_run real fleet.json --fleet --dry-run --json
unset PV_BIN PV_SOURCE PV_SCRIPT   # a prefix on a function call outlives the call in sh
check "provision: with the built binary it reads device --json" "True $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)" \
  "$(pv_j real/fleet.json "'%s %s' % (j['installed'], j['version'])")"
check "provision: a fresh home would get unattended on, and the app started" "1 1" \
  "$(pv_j real/fleet.json "'%d %d' % (sum('(minmacs unattended on)' in a for a in j['actions']), sum(a.startswith('would start MinMacs') for a in j['actions']))")"
check "provision: the real disk and display-sleep facts arrive" ok \
  "$(pv_j real/fleet.json "'ok' if isinstance(j['checks']['diskFreeBytes'], int) and isinstance(j['checks']['displaySleepMinutes'], int) else j['checks']")"
check "provision: the dry run left the home's unattended pref off" false \
  "$("$pv/real/bin/minmacs" unattended --json </dev/null 2>/dev/null | json "str(j['pref']).lower()")"
PV_BIN="$pv/real/bin/minmacs" pv_run real dev.json --dev --dry-run --json
unset PV_BIN PV_SOURCE PV_SCRIPT   # a prefix on a function call outlives the call in sh
check "provision: dev on the built binary has nothing to turn off" "[]" "$(pv_j real/dev.json "[a for a in j['actions'] if 'unattended' in a]")"
check "provision: sudo was never called by the script, in any case" "" "$(ls "$pv"/*/sudo.log 2>/dev/null | paste -sd' ' -)"

echo "-- canary.sh auto: an hourly LaunchAgent, in folders of the run's own, launchctl never called"
au="$pv/auto"; mkdir -p "$au"
au_run() { MINMACS_CANARY_HOME="$au/home" MINMACS_LAUNCHAGENTS="$au/la" MINMACS_NO_LAUNCHCTL=1 sh tools/canary.sh auto "$@" 2>&1; }
au_run on >/dev/null
au_pl="$au/la/no.guerrilla.minmacs.canary-update.plist"
check "canary auto on: the agent runs this script's kept copy with update, every hour and at login" "update 3600 True $au/home/canary.sh" \
  "$(python3 -I -c 'import plistlib,sys; p=plistlib.load(open(sys.argv[1],"rb")); print(p["ProgramArguments"][2], p["StartInterval"], p["RunAtLoad"], p["ProgramArguments"][1])' "$au_pl" 2>&1)"
check "canary auto on: Login Items names it MinMacs, not sh" no.guerrilla.minmacs \
  "$(python3 -I -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb"))["AssociatedBundleIdentifiers"][0])' "$au_pl" 2>&1)"
check "canary auto on: the kept copy is this script" yes "$(cmp -s tools/canary.sh "$au/home/canary.sh" && echo yes || echo no)"
check "canary auto status: on" 1 "$(au_run status | grep -c 'Auto-update: on')"
au_run off >/dev/null
check "canary auto off: the agent is gone, and status says off" "no 1" "$([ -f "$au_pl" ] && echo yes || echo no) $(au_run status | grep -c 'Auto-update: off')"
check "canary auto: a wrong word is refused" 1 "$(au_run sometimes >/dev/null; echo $?)"

echo "-- canary.sh update: only a newer canary is installed, on made-up Macs, test/provision/canary-update.sh"
# Each case has a home of its own with a made-up app, and a folder that plays the published canary. Its install.sh only
# copies the app. The network, launchctl, open, ps and sleep are functions, so nothing is fetched, started or waited for.
cu="$pv/update"; mkdir -p "$cu"; CU_SCRIPT="${CU_SCRIPT:-$ROOT/tools/canary.sh}"
cu_git() { env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@invalid \
  GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@invalid git -C "$cu/repo" -c commit.gpgsign=false "$@"; }
# A history of its own: one, two, three, four in a row, and side, which starts at one.
mkdir "$cu/repo"; cu_git init -q -b main
for c in one two three four; do cu_git commit -q --allow-empty -m "$c"; cu_git tag "$c"; done
cu_git checkout -q -b other one; cu_git commit -q --allow-empty -m side; cu_git tag side
cu_c() { cu_git rev-parse --short=7 "$1"; }
sed -n '/^build_json() {/,/^}/p' tools/canary.sh >"$cu/build-json.sh"
# cu_app <folder> <version> <CFBundleVersion>
cu_app() {
  mkdir -p "$1/MinMacs.app/Contents"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>%s</string><key>CFBundleVersion</key><string>%s</string></dict></plist>\n' \
    "$2" "$3" >"$1/MinMacs.app/Contents/Info.plist"
}
# cu_mac <name> [<version> <CFBundleVersion>]: a Mac with that app installed and running, or with none.
cu_mac() { cd_="$cu/$1"; mkdir -p "$cd_/home/Applications" "$cd_/release"; [ $# -lt 3 ] || { cu_app "$cd_/home/Applications" "$2" "$3"; : >"$cd_/home/runs"; }; }
# cu_release <name> <version> <commit's tag>: publishes that build to the Mac, build.json written by canary.sh's own code.
cu_release() {
  r="$cu/$1/release"; st="$2+$(cu_c "$3")"; z="$cu/$1/zip.$3"; cu_app "$z" "$2" "$st"
  ditto -c -k --keepParent "$z/MinMacs.app" "$r/MinMacs-canary.zip"
  (cd "$r" && shasum -a 256 MinMacs-canary.zip >MinMacs-canary.zip.sha256)
  cat >"$r/install.sh" <<'SH'
mkdir -p "$HOME/Applications" "$HOME/replaced"
[ ! -d "$HOME/Applications/MinMacs.app" ] || mv "$HOME/Applications/MinMacs.app" "$HOME/replaced/$(ls "$HOME/replaced" | wc -l | tr -d ' ')"
ditto "$2" "$HOME/Applications/MinMacs.app"
: >"$HOME/runs"
v=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$2/Contents/Info.plist")
echo "$v" >>"$HOME/installs.log"
if [ -f "$HOME/dead" ] && [ "$(cat "$HOME/dead")" = "$v" ]; then mv "$HOME/runs" "$HOME/ran"; fi
SH
  cp "$CU_SCRIPT" "$r/canary.sh"
  cu_git checkout -q "$3"
  [ ! -s "$cu/build-json.sh" ] || (cd "$cu/repo" && . "$cu/build-json.sh" && build_json "$r/build.json" "$st" "made up")
  [ -f "$r/build.json" ] || printf '{"stamp": "%s", "commit": "%s"}\n' "$st" "$(cu_git rev-parse "$3")" >"$r/build.json"
}
cu_run() {   # <name> <canary.sh words...>; the output is out, the exit code goes to stdout
  n="$1"; shift
  (cd "$cu/$n/home" && pv_limit 60 env -u MINMACS_CANARY_HOME HOME="$cu/$n/home" CU_RELEASE="$cu/$n/release" CU_SCRIPT="$CU_SCRIPT" \
    MINMACS_LAUNCHAGENTS="$cu/$n/home/la" MINMACS_NO_LAUNCHCTL=1 MINMACS_CANARY_REPO=none/none \
    sh -c ". '$ROOT/test/provision/canary-update.sh'" sh "$@" </dev/null >"$cu/$n/out" 2>&1; echo $?)
}
cu_has() { [ -f "$cu/$1/home/Applications/MinMacs.app/Contents/Info.plist" ] || { echo none; return; }; /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$cu/$1/home/Applications/MinMacs.app/Contents/Info.plist"; }
cu_said() { grep -cF "$2" "$cu/$1/out"; }
cu_installs() { paste -sd' ' - <"$cu/$1/home/installs.log" 2>/dev/null; }
one=$(cu_c one); two=$(cu_c two); three=$(cu_c three); side=$(cu_c side)

# cu_case <what> <name> <want: exit, app, words in the output>
cu_case() { check "canary update: $1" "$3 1" "$(cu_run "$2" update) $(cu_has "$2") $(cu_said "$2" "$4")"; }
cu_mac behind 2.0.0 "2.0.0+$one"; cu_release behind 2.0.0 two
cu_case "an older commit gets the canary that contains it" behind "0 2.0.0+$two" "contains the installed 2.0.0+$one"
cu_mac ahead 2.0.0 "2.0.0+$three"; cu_release ahead 2.0.0 two
cu_case "a newer commit stays" ahead "0 2.0.0+$three" "does not contain the installed 2.0.0+$three"
check "canary update: and only build.json was fetched" build.json "$(paste -sd' ' - <"$cu/ahead/home/downloads.log")"
cu_mac same 2.0.0 "2.0.0+$two"; cu_release same 2.0.0 two
cu_case "the same build, running" same "0 2.0.0+$two" "Already running the newest canary"
mv "$cu/same/home/runs" "$cu/same/home/stopped"
cu_case "the same build, not running, is said so" same "0 2.0.0+$two" "is installed, but the app is not running"
check "canary update: and nothing was started or installed" "no none" "$([ -e "$cu/same/home/calls.log" ] && echo yes || echo no) $([ -e "$cu/same/home/installs.log" ] && echo some || echo none)"
cu_mac longer 2.0.0 "2.0.0+$(cu_git rev-parse --short=12 two)"; cu_release longer 2.0.0 two
cu_case "the same commit, written longer, is the same build" longer "0 2.0.0+$(cu_git rev-parse --short=12 two)" "Already running the newest canary"
cu_mac hand 2.0.0 20000; cu_release hand 2.0.0 two
cu_case "a build by hand, with no commit, stays" hand "0 20000" "does not say which commit"
cu_mac dirty 2.0.0 "2.0.0+$one-dirty"; cu_release dirty 2.0.0 two
cu_case "a build with changes not committed stays" dirty "0 2.0.0+$one-dirty" "changes that were not committed"
cu_mac side 2.0.0 "2.0.0+$side"; cu_release side 2.0.0 three
cu_case "the same version from another branch stays" side "0 2.0.0+$side" "newer or from another branch"
cu_mac major 2.1.0 "2.1.0+$one"; cu_release major 2.0.0 three
cu_case "2.1.0 stays when the canary is 2.0.0, though its commit is newer" major "0 2.1.0+$one" "by its version number"
cu_mac minor 2.0.0 20000; cu_release minor 2.1.0 two
cu_case "2.0.0 gets the canary 2.1.0, with no commit to compare" minor "0 2.1.0+$two" "has a higher version number"
cu_mac tenth 2.9.0 "2.9.0+$one"; cu_release tenth 2.10.0 two
cu_case "2.10.0 is newer than 2.9.0" tenth "0 2.10.0+$two" "has a higher version number"
cu_mac empty; cu_release empty 2.0.0 two
cu_case "no app installed gets the canary" empty "0 2.0.0+$two" "no MinMacs is installed"
cu_mac noplist; mkdir -p "$cu/noplist/home/Applications/MinMacs.app"; cu_release noplist 2.0.0 two
cu_case "an installed app with no version to read stays" noplist "0 none" "version cannot be read"
cu_mac offline 2.0.0 "2.0.0+$one"
cu_case "no network: nothing changes, and it fails" offline "1 2.0.0+$one" "no network, or none is published"
cu_mac broken 2.0.0 "2.0.0+$one"; cu_release broken 2.0.0 two; echo '{"stamp": "2.0' >"$cu/broken/release/build.json"
cu_case "a broken build.json: nothing changes" broken "0 2.0.0+$one" "build.json cannot be read"
cu_mac oldjson 2.0.0 "2.0.0+$one"; cu_release oldjson 2.0.0 two
printf '{"stamp": "2.0.0+%s", "commit": "%s"}\n' "$two" "$(cu_git rev-parse two)" >"$cu/oldjson/release/build.json"
cu_case "a build.json from before the list of commits: nothing changes" oldjson "0 2.0.0+$one" "does not list the commits"
cu_mac race 2.0.0 "2.0.0+$one"; cu_release race 2.0.0 two; cu_app "$cu/race/by-hand" 2.0.0 "2.0.0+$three"
echo "ditto '$cu/race/by-hand/MinMacs.app' \"\$HOME/Applications/MinMacs.app\"" >"$cu/race/home/meanwhile.sh"
cu_case "a newer build installed while the download ran stays" race "0 2.0.0+$three" "does not contain the installed 2.0.0+$three"

echo "-- canary.sh rollback by hand holds updates until a person lifts the hold"
cu_mac back 2.0.0 "2.0.0+$one"; cu_release back 2.0.0 two
cu_run back update >/dev/null
check "canary rollback: goes back to what stood there, though canary.sh had not installed it" "0 2.0.0+$one 1" \
  "$(cu_run back rollback) $(cu_has back) $(cu_said back "Updates are on hold")"
cu_case "after a rollback the newer canary does not come back" back "0 2.0.0+$one" "updates are on hold"
cu_release back 2.0.0 three
cu_case "nor does a later canary" back "0 2.0.0+$one" "updates are on hold"
cu_run back status >/dev/null
check "canary status: says that updates are on hold" 1 "$(cu_said back "on hold, since a rollback by hand from 2.0.0+$two")"
check "canary update --resume: lifts the hold and takes the canary" "0 2.0.0+$three 1" "$(cu_run back update --resume) $(cu_has back) $(cu_said back "hold on updates is lifted")"
cu_case "and the next update is not held" back "0 2.0.0+$three" "Already running the newest canary"
check "canary update: another word is refused" "1 1" "$(cu_run back update --force) $(cu_said back "update takes --resume")"

echo "-- a canary that does not come up: back to what stood there, not to an older kept build"
cu_mac fails 2.0.0 "2.0.0+$two"; cu_release fails 2.0.0 three; echo "2.0.0+$three" >"$cu/fails/home/dead"
k="$cu/fails/home/.local/share/minmacs-canary/builds/older"; mkdir -p "$k"; cu_app "$k" 2.0.0 "2.0.0+$one"; cp "$cu/fails/release/install.sh" "$k/"
check "canary update: a failed health check brings back the installed build" "1 2.0.0+$two 2.0.0+$three 2.0.0+$two" \
  "$(cu_run fails update) $(cu_has fails) $(cu_installs fails)"

check "canary update: the hourly job does not try that canary again" "0 2.0.0+$two 1 2.0.0+$three 2.0.0+$two" \
  "$(cu_run fails update) $(cu_has fails) $(cu_said fails "failed its health check here") $(cu_installs fails)"
check "canary update --resume: tries it again" "1 2.0.0+$three 2.0.0+$two 2.0.0+$three 2.0.0+$two" "$(cu_run fails update --resume) $(cu_installs fails)"
cu_release fails 2.0.0 four
check "canary update: another canary is tried by itself" "0 2.0.0+$(cu_c four)" "$(cu_run fails update) $(cu_has fails)"

cu_mac replaced 2.0.0 "2.0.0+$one"; cu_release replaced 2.0.0 two; cu_app "$cu/replaced/by-hand" 2.0.0 "2.0.0+$three"
echo "ditto '$cu/replaced/by-hand/MinMacs.app' \"\$HOME/Applications/MinMacs.app\"; echo 9999 >\"\$HOME/runs\"" >"$cu/replaced/home/in-health.sh"
check "canary update: a newer build installed during the health check is not rolled back" "1 2.0.0+$three 2.0.0+$two" \
  "$(cu_run replaced update) $(cu_has replaced) $(cu_installs replaced)"

cu_mac bare; cu_release bare 2.0.0 two; echo "2.0.0+$two" >"$cu/bare/home/dead"
k="$cu/bare/home/.local/share/minmacs-canary/builds/older"; mkdir -p "$k"; cu_app "$k" 2.0.0 "2.0.0+$one"; cp "$cu/bare/release/install.sh" "$k/"
check "canary update: with no app before, a failed canary does not start an old kept build" "1 2.0.0+$two 2.0.0+$two" \
  "$(cu_run bare update) $(cu_has bare) $(cu_installs bare)"

echo "-- one update at a time, and a run that was cut off does not stop the next"
cu_mac twice 2.0.0 "2.0.0+$one"; cu_release twice 2.0.0 two
cat >"$cu/twice/home/in-health.sh" <<SH
mv "\$HOME/in-health.sh" "\$HOME/in-health.ran"
sh -c ". '$ROOT/test/provision/canary-update.sh'" sh update >"\$HOME/second.out" 2>&1
sh -c ". '$ROOT/test/provision/canary-update.sh'" sh rollback >"\$HOME/third.out" 2>&1
SH
check "canary update: a second update, and a rollback, during one are refused" "0 2.0.0+$two 1 1 2.0.0+$two" \
  "$(cu_run twice update) $(cu_has twice) $(grep -c "another update or rollback is running" "$cu/twice/home/second.out") $(grep -c "another update or rollback is running" "$cu/twice/home/third.out") $(cu_installs twice)"
cu_mac cut 2.0.0 "2.0.0+$one"; cu_release cut 2.0.0 two
echo 'mv "$HOME/in-health.sh" "$HOME/in-health.ran"; kill -9 "$CU_PID"' >"$cu/cut/home/in-health.sh"
cu_run cut update >/dev/null 2>&1; cu_release cut 2.0.0 three
check "canary update: the one after a run killed in its health check goes on" "yes 0 2.0.0+$three" \
  "$([ -f "$cu/cut/home/in-health.ran" ] && echo yes || echo no) $(cu_run cut update) $(cu_has cut)"

echo "-- canary.log says why nothing was installed, once for each new reason"
cu_mac log 2.0.0 "2.0.0+$three"; cu_release log 2.0.0 two; k="$cu/log/home/.local/share/minmacs-canary/canary.log"
cu_run log update >/dev/null; cu_run log update >/dev/null
check "canary log: the same reason twice is one line, with its time" "1 1" \
  "$(grep -c . "$k") $(grep -cE "^20[0-9-]+T[0-9:]+[+-][0-9]+	nothing installed: the canary 2.0.0\+$two does not contain" "$k")"
mv "$cu/log/release/build.json" "$cu/log/release/away.json"; cu_run log update >/dev/null
check "canary log: another reason is another line" "2 1" "$(grep -c . "$k") $(tail -1 "$k" | grep -c 'nothing installed: could not read the newest canary')"

echo "-- the kept copy that auto runs is not replaced by a script with the old rule"
cu_mac kept 2.0.0 "2.0.0+$one"; cu_release kept 2.0.0 two
k="$cu/kept/home/.local/share/minmacs-canary"; mkdir -p "$k"; echo "# before" >"$k/canary.sh"
cu_run kept update >/dev/null
check "canary update: the kept copy becomes the canary's script" yes "$(cmp -s "$k/canary.sh" "$CU_SCRIPT" && echo yes || echo no)"
cu_release kept 2.0.0 three; echo 'echo an older script' >"$cu/kept/release/canary.sh"
check "canary update: a script without the rule comes with a newer canary, and is not kept" "0 2.0.0+$three yes" \
  "$(cu_run kept update) $(cu_has kept) $(cmp -s "$k/canary.sh" "$CU_SCRIPT" && echo yes || echo no)"
check "canary auto on, through a pipe: such a script is refused, and no agent is written" "1 no yes" \
  "$(cu_run kept auto on) $([ -d "$cu/kept/home/la" ] && echo yes || echo no) $(cmp -s "$k/canary.sh" "$CU_SCRIPT" && echo yes || echo no)"
check "canary update: no case called git, launchctl or open" "" "$(cat "$cu"/*/home/calls.log 2>/dev/null)"

echo "-- canary.sh's local gate: the sections the changed paths reach, and the retry's failed sections, test/lib/canary-gate-cases.py"
# Both awk programs, read from tools/canary.sh, on fixture paths and a fixture gate.out: m0 and the v2_* sections are
# gated, and a FAIL in one is retried there, not in the section before it. One check per case.
python3 -I test/lib/canary-gate-cases.py "$ROOT" >"$pv/canary-gate.out" 2>"$pv/canary-gate.err"; cg_rc=$?
check "canary gate: the cases ran" yes "$([ "$cg_rc" -le 1 ] && [ "$(grep -c . "$pv/canary-gate.out")" -ge 14 ] && echo yes || echo no)"
cg_tab=$(printf '\t')
while IFS="$cg_tab" read -r cg_case cg_want cg_got; do
  check "canary gate: $cg_case" "$cg_want" "$cg_got"
done <"$pv/canary-gate.out"
