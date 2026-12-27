# ===== Shell: the app shell, the CLI verbs, core.sock and the old names, issue #20 =====
# Sourced by test.sh after core. It links test/shell/fixture.m with the real CLI, router and shell,
# using two fixture experts and facts made by hand.
# The restart checks also register the real WorkForest restore forms and LocoHost restart verbs.
# Every verb runs against those experts, cold and through core.sock. The fixture binary and the listener carry
# this run's pid in their names, so no other run can match them. Nothing here opens the app or a status item.

# Run just the standalone CLI fixture with sh test/shell.sh.
sh_headless_cli() (
  set -eu
  sh_cli_dir=$(mktemp -d "$1/mm-cli.XXXXXX")
  sh_cli_old=
  trap 'if [ -n "$sh_cli_old" ]; then kill "$sh_cli_old" 2>/dev/null || :; wait "$sh_cli_old" 2>/dev/null || :; fi; rm -rf "$sh_cli_dir"' EXIT
  trap 'exit 1' HUP INT TERM
  export MINMACS_HOME="$sh_cli_dir" MINMACS_PREFS_TRIPWIRE="$sh_cli_dir/prefs-tripwire"
  export CLAUDE_CONFIG_DIR="$sh_cli_dir/claude" CODEX_HOME="$sh_cli_dir/codex"
  export GIT_CONFIG_GLOBAL="$sh_cli_dir/gitconfig" GIT_CONFIG_NOSYSTEM=1
  export MINMACS_COLD=0 TMPDIR="$sh_cli_dir/clang-tmp"
  unset GIT_CONFIG_SYSTEM XDG_CONFIG_HOME GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
  mkdir -p "$TMPDIR"
  sh_cli_bin="$sh_cli_dir/cli-shell"
  # shellcheck disable=SC2046
  clang -fobjc-arc -O0 -Wall -Werror -mmacosx-version-min=14.0 -ISources -DMM_TESTS -DMM_VERSION='"2.0.0"' \
    -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
    $(find Sources -name '*.m' ! -path Sources/main.m | LC_ALL=C sort) test/headless/cli-shell.m -o "$sh_cli_bin"
  "$sh_cli_bin"

  python3 -I test/shell/oldapp.py "$MINMACS_HOME/core.sock" "$sh_cli_dir/oldapp.log" --permissions-open &
  sh_cli_old=$!
  sh_cli_i=0
  while [ ! -S "$MINMACS_HOME/core.sock" ] && [ "$sh_cli_i" -lt 50 ]; do sleep 0.1; sh_cli_i=$((sh_cli_i+1)); done
  [ -S "$MINMACS_HOME/core.sock" ] || { echo 'The older-app fixture did not create core.sock' >&2; exit 1; }
  perl -e 'alarm 10; exec @ARGV' "$sh_cli_bin" permissions open --dry-run --json >"$sh_cli_dir/preview.json" 2>"$sh_cli_dir/preview.err" || {
    cat "$sh_cli_dir/preview.err" >&2
    exit 1
  }
  python3 -I -c 'import json, sys; j = json.load(sys.stdin); assert j["app"] is False and j["opened"] is False, j' <"$sh_cli_dir/preview.json"
  [ ! -s "$sh_cli_dir/oldapp.log" ] || { echo 'The permissions preview reached the older app socket' >&2; exit 1; }
  printf '%s\n' 'permissions open --dry-run --json against older app: exit 0, app=false, opened=false'

  sh_cli_status=0
  perl -e 'alarm 10; exec @ARGV' "$sh_cli_bin" permissions open --dry-rnu --json >"$sh_cli_dir/typo.out" 2>"$sh_cli_dir/typo.err" || sh_cli_status=$?
  [ ! -s "$sh_cli_dir/oldapp.log" ] || { echo 'The invalid permissions command reached the older app socket' >&2; exit 1; }
  [ "$sh_cli_status" -eq 2 ] && [ ! -s "$sh_cli_dir/typo.out" ] && grep -q '^usage: minmacs permissions ' "$sh_cli_dir/typo.err" || {
    printf 'Expected a permissions usage error, got exit %s\n' "$sh_cli_status" >&2
    cat "$sh_cli_dir/typo.out" "$sh_cli_dir/typo.err" >&2
    exit 1
  }
  printf '%s\n' 'permissions open --dry-rnu --json against older app: exit 2, no socket requests'

  perl -e 'alarm 10; exec @ARGV' "$sh_cli_bin" permissions open --json >"$sh_cli_dir/open.json" 2>"$sh_cli_dir/open.err" || {
    cat "$sh_cli_dir/open.err" >&2
    exit 1
  }
  python3 -I -c 'import json, sys; j = json.load(sys.stdin); assert j["app"] is True and j["opened"] is True, j' <"$sh_cli_dir/open.json"
  grep -Fq '"cli": ["permissions", "open", "--json"]' "$sh_cli_dir/oldapp.log"
  printf '%s\n' 'permissions open --json against older app: exit 0, app=true, opened=true'

  # Issue #326: every verb with a closed flag list checks its words before it pings. A bad form exits 2 with a usage
  # line and leaves the older app's log empty: not even a ping. A good one of each still reaches the app.
  sh_cli_bad() {
    : >"$sh_cli_dir/oldapp.log"
    sh_cli_status=0
    perl -e 'alarm 30; exec @ARGV' "$sh_cli_bin" "$@" >"$sh_cli_dir/bad.out" 2>"$sh_cli_dir/bad.err" || sh_cli_status=$?
    if [ "$sh_cli_status" -ne 2 ] || [ -s "$sh_cli_dir/bad.out" ] || [ -s "$sh_cli_dir/oldapp.log" ] ||
       ! grep -q "^usage: minmacs $1 " "$sh_cli_dir/bad.err"; then
      printf 'Expected "%s" to exit 2 before core.sock, got exit %s\n' "$*" "$sh_cli_status" >&2
      cat "$sh_cli_dir/bad.out" "$sh_cli_dir/bad.err" "$sh_cli_dir/oldapp.log" >&2
      exit 1
    fi
    printf '%s\n' "$* against older app: exit 2, no socket requests"
  }
  # $1 is the line the older app's log must hold, the rest the command. The older app says it lacks the verb, so the
  # CLI reads cold after it, with its one line on stderr.
  sh_cli_good() {
    sh_cli_want=$1; shift
    : >"$sh_cli_dir/oldapp.log"
    sh_cli_status=0
    perl -e 'alarm 60; exec @ARGV' "$sh_cli_bin" "$@" >"$sh_cli_dir/good.out" 2>"$sh_cli_dir/good.err" || sh_cli_status=$?
    if [ "$sh_cli_status" -ne 0 ] || ! grep -Fq "$sh_cli_want" "$sh_cli_dir/oldapp.log"; then
      printf 'Expected "%s" to reach the app and exit 0, got exit %s\n' "$*" "$sh_cli_status" >&2
      cat "$sh_cli_dir/good.err" "$sh_cli_dir/oldapp.log" >&2
      exit 1
    fi
    printf '%s\n' "$* against older app: exit 0, reached core.sock"
  }
  sh_cli_bad ask --no-modle what would you fix
  sh_cli_bad ask --no-model=false what would you fix
  sh_cli_bad ask --json --no-model ' '
  sh_cli_good '"cli": ["ask", "--no-model", "--json", "what would you fix"]' ask --no-model --json 'what would you fix'
  sh_cli_bad gains --dayz=2
  sh_cli_bad gains --days=0
  sh_cli_bad gains --days
  sh_cli_bad gains --days --json
  sh_cli_good '"cli": ["gains", "--days=2", "--json"]' gains --days=2 --json
  sh_cli_bad history --days=9
  sh_cli_bad history --days 2x
  sh_cli_bad history week
  sh_cli_good '"cli": ["history", "--days", "2", "--json"]' history --days 2 --json
  sh_cli_bad performance --json=no
  sh_cli_bad performance extra
  sh_cli_good '"cli": ["performance", "--json"]' performance --json
  sh_cli_bad window --open
  sh_cli_bad window -- --json
  sh_cli_good '"cli": ["window", "--json"]' window --json
  sh_cli_bad permissions close
  sh_cli_bad permissions open --dry-rnu
  sh_cli_good '"cli": ["permissions", "--json"]' permissions --json
  # self runs in the CLI and asks the app only for its pid, after its own check.
  sh_cli_bad self --windw=1
  sh_cli_bad self --window=0.1
  sh_cli_good '"verb": "ping"' self --window=0.5 --json
  # A value flag given last is refused before the socket for a verb without a validate of its own too.
  sh_cli_bad restore --limit
  grep -q '^--limit takes a value$' "$sh_cli_dir/bad.err"
  [ ! -s "$MINMACS_PREFS_TRIPWIRE" ]
)

if ! command -v check >/dev/null 2>&1; then
  cd "$(dirname "$0")/.." || exit 1
  sh_headless_cli "${TMPDIR:-/tmp}"
  exit "$?"
fi
sh_headless_cli "$MINMACS_HOME"
check "shell: the headless CLI fixture passes" 0 "$?"
. ./test/shell/released.sh
. ./test/shell/released-disk.sh

# A support folder of its own, so undo rows other sections wrote never reach these counts.
sh_top="$MINMACS_HOME"
sh_dir="$MINMACS_HOME/shell"
mkdir -p "$sh_dir/bin" "$sh_dir/home"
export MINMACS_HOME="$sh_dir/home"
sh_tag="mmshell$$"
sh_fx="$sh_dir/bin/$sh_tag"
sh_tab=$(printf '\t')
sh_cc="clang -fobjc-arc -O0 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -ISources -DMM_VERSION=\"2.0.0\""
sh_fw="-framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3"
# Give only the launcher and this fixture the crash seam. The shell's login-item check still uses production code.
sh_sources=$(find Sources -name '*.m' ! -path Sources/main.m ! -path 'Sources/Experts/*' ! -path 'Sources/Core/Act/MMUndo.m' ! -path 'Sources/Shell/MMShell.m' | LC_ALL=C sort)
# shellcheck disable=SC2086
{
  $sh_cc -c Sources/Shell/MMShell.m -o "$sh_dir/shell.o" &&
  $sh_cc -DMM_TESTS -DMM_RESTART_TESTS -c Sources/Core/Act/MMUndo.m -o "$sh_dir/undo.o" &&
  $sh_cc -DMM_RESTART_TESTS -c test/shell/fixture.m -o "$sh_dir/fixture.o" &&
  $sh_cc -Werror -c test/shell/observatory.m -o "$sh_dir/observatory.o" &&
  $sh_cc -DMM_TESTS $sh_fw "$sh_dir/shell.o" $sh_sources Sources/Experts/LocoHost/*.m Sources/Experts/WorkForest/*.m \
    "$sh_dir/undo.o" "$sh_dir/fixture.o" "$sh_dir/observatory.o" -o "$sh_fx"
} >"$sh_dir/build.log" 2>&1
check "shell: the fixture binary builds" 0 "$?"
check "shell: Sources and the fixture have no warnings under -Wextra" 0 "$(grep -c 'warning:' "$sh_dir/build.log")"
clang -O1 -Wall -Werror test/shell/listener.c -o "$sh_dir/bin/${sh_tag}-listen" >>"$sh_dir/build.log" 2>&1
check "shell: the fixture listener builds" 0 "$?"

# Every fixture run starts cold, so no running MinMacs on this Mac can answer. MINMACS_HOME keeps core.sock here.
fx() { "$sh_fx" "$@"; }
mkdir -p "$MINMACS_HOME/fx/app/web" "$MINMACS_HOME/fx/old"
jq_() { python3 -c "import json,sys; j=json.load(sys.stdin); print($1)" 2>/dev/null; }

# The checks the fixture binary runs on the router, the legacy names and the login item guard.
assert_browser_allowed && fixture_run 20 env MINMACS_HOME="$MINMACS_HOME_P/o$$" "$sh_fx" _observatory
check "shell: ordinary icon, v2 snapshots, protected rows, quiet, expiry and teardown" 0 "$?"

fx _selftest >"$sh_dir/self.txt" 2>&1
check "shell: _selftest runs" 0 "$?"
while IFS="$sh_tab" read -r sh_n sh_w sh_g; do check "shell: $sh_n" "$sh_w" "$sh_g"; done <"$sh_dir/self.txt"

echo "  -- cold, no app"
check "status --json reads cold" "False 2" "$(fx status --json | jq_ 'j["app"], len(j["experts"])' | tr '\n' ' ' | sed 's/ $//')"
check "status --json has each expert's header" "1 apps|2 servers" "$(fx status --json | jq_ '"|".join(e["header"] for e in j["experts"])')"
check "status --json has the badge and the label state" "1 1 idle server" "$(fx status --json | jq_ 'j["experts"][1]["badge"] + " " + j["experts"][1]["state"]')"
check "status prints one line per expert" 3 "$(fx status | wc -l | tr -d ' ')"
check "hosts --json lists the fixture servers" "Vite :3000,Vite :3001" "$(fx hosts --json | jq_ '",".join(h["title"] for h in j["hosts"])')"
check "hosts 3001 explains one port" "Vite :3001" "$(fx hosts 3001)"
fx hosts 9 >/dev/null 2>&1
check "hosts on a free port exits 1" 1 "$?"
check "apps --json lists the fixture app" "Notes" "$(fx apps --json | jq_ 'j["apps"][0]["title"]')"
check "work --json finds the one workstream" "1 working" "$(fx work --json | jq_ 'len(j["workstreams"]), j["workstreams"][0]["agentState"]' | tr '\n' ' ' | sed 's/ $//')"
check "work --here inside the worktree answers for that server" "Vite :3000" \
  "$(cd "$MINMACS_HOME/fx/app" && "$sh_fx" work --here --json | jq_ '",".join(f["title"] for f in j["workstream"]["findings"])')"
check "work <path> names a finding's expert by its plain name, not its id" "Servers    Vite :3000" \
  "$(fx work "$MINMACS_HOME/fx/app" | tail -1 | sed 's/^ *//')"
check "work --here outside every workstream says null" "None" "$(cd "$MINMACS_HOME/fx" && "$sh_fx" work --here --json | jq_ 'j["workstream"]')"
check "review before any review says so" "Servers     no review yet" "$(fx review locohost)"
check "_review saves a fixture review" saved "$(fx _review)"
check "review --json counts the verdicts in LocoHost's words" "1 1 proactive" \
  "$(fx review locohost --json | jq_ 'j["reviews"][0]["verdicts"]["idle"], j["reviews"][0]["verdicts"]["in_use"], j["reviews"][0]["mode"]' | tr '\n' ' ' | sed 's/ $//')"
check "review --model sets the model reviews ask, with no app" "Reviews ask sonnet. sonnet" "$(fx review --model sonnet) $(fx review --model sonnet --json | jq_ 'j["model"]')"
check "review --model --dry-run changes nothing" "Reviews would ask opus. Dry run. Nothing was changed. sonnet" "$(fx review --model opus --dry-run) $(python3 -c "import plistlib,sys; print(plistlib.load(open(sys.argv[1],'rb')).get('review.model'))" "$MINMACS_HOME/Preferences/no.guerrilla.minmacs.plist" 2>/dev/null)"
fx review --model gpt >/dev/null 2>&1
check "review --model with an unknown model exits 2" 2 "$?"
fx review --model auto >/dev/null 2>&1
fx review nosuch >/dev/null 2>&1
check "review of an unknown expert exits 2" 2 "$?"
fx review locohost --now >/dev/null 2>&1
check "review --now needs the app" 3 "$?"
sh_out=$(fx review locohost --now --dry-run 2>&1)
check "review --now --dry-run names the review it would start, with no app" "Would start a review for Servers. Dry run. Nothing was changed. 0" "$sh_out $?"
check "review --now --dry-run --json lists wouldStart" "locohost True" \
  "$(fx review locohost --now --dry-run --json | jq_ '" ".join(j["wouldStart"]), j["dryRun"]' | tr '\n' ' ' | sed 's/ $//')"

# A day of watching has passed, so Proactive may act on what the review lets go.
echo $(( $(date +%s) - 200000 )) >"$MINMACS_HOME/watching-since"
check "tidy --dry-run --json acts on the idle server only" "Vite :3001 would stop :3001" \
  "$(fx tidy locohost --dry-run --json | jq_ '" ".join(e["title"] + " " + e["dryRun"] for e in j["experts"][0]["entries"] if e["act"])')"
check "tidy --dry-run keeps the server an agent uses" "an agent works here" \
  "$(fx tidy locohost --dry-run --json | jq_ '[e["why"] for e in j["experts"][0]["entries"] if not e["act"]][0]')"
fx tidy locohost >"$sh_dir/tidy.out" 2>"$sh_dir/tidy.err"
check "tidy without the app refuses with 3" 3 "$?"
check "the refusal says what to do" 1 "$(grep -c 'add --dry-run' "$sh_dir/tidy.err")"
fx tidy nosuch >/dev/null 2>"$sh_dir/tidy-nosuch.err"
check "tidy nosuch exits 2 with no app" "2 1" "$? $(grep -c 'the experts are' "$sh_dir/tidy-nosuch.err")"
check "the refusal stopped nothing" no "$([ -e "$MINMACS_HOME/fx/stopped-3001" ] && echo yes || echo no)"
fx close 3001 >/dev/null 2>&1
check "an expert verb that mutates refuses cold" 3 "$?"
check "an expert verb that mutates runs with --dry-run" "closed 3001" "$(fx close 3001 --dry-run)"
check "restore --list is empty at first" "0" "$(fx restore --list --json | jq_ 'len(j["records"])')"
fx restore --list --expert foo >"$sh_dir/restore-foo.out" 2>"$sh_dir/restore-foo.err"
check "restore --list of an unknown expert exits 2 and names the experts" "2 1 0" "$? $(grep -c 'the experts are .*locohost' "$sh_dir/restore-foo.err") $(grep -c 'Nothing to restore' "$sh_dir/restore-foo.out")"
check "restore --list takes a display name" 0 "$(fx restore --list --expert LocoHost >/dev/null 2>&1; echo $?)"
fx gains --days >/dev/null 2>"$sh_dir/gains-days.err"
check "gains --days with no value exits 2 with the gains usage" "2 1" "$? $(grep -c 'usage: minmacs gains \[--days <n>\]' "$sh_dir/gains-days.err")"
fx restore --list --expert >/dev/null 2>&1
check "restore --list --expert with no value exits 2" 2 "$?"
fx restore nope >/dev/null 2>"$sh_dir/restore-nope.err"
check "restore of an unknown record exits 1 and names restore --list" "1 1" "$? $(grep -c 'minmacs restore --list' "$sh_dir/restore-nope.err")"
check "mode locohost shows the mode" proactive "$(fx mode locohost)"
check "mode locohost eager --dry-run changes nothing" "Servers would be set to eager. Dry run. Nothing was changed. proactive" "$(fx mode locohost eager --dry-run) $(fx mode locohost)"
check "mode locohost eager sets it" "eager" "$(fx mode locohost eager >/dev/null; fx mode locohost)"
fx mode locohost proactive >/dev/null
fx mode locohost loud >/dev/null 2>&1
check "mode with a bad name exits 2" 2 "$?"
fx mode nosuch >/dev/null 2>"$sh_dir/mode-nosuch.err"
check "mode of an unknown expert exits 2 and names the experts" "2 1" "$? $(grep -c 'the experts are' "$sh_dir/mode-nosuch.err")"
check "mode takes a display name" "$(fx mode locohost)" "$(fx mode LocoHost)"
check "help lists Core and expert verbs, none hidden" "yes no" \
  "$(fx help >"$sh_dir/help.txt"; grep -q '  hosts \[port\]' "$sh_dir/help.txt" && grep -q '  tidy ' "$sh_dir/help.txt" && echo yes || echo no) $(grep -c '_serve\|_walk\|_review' "$sh_dir/help.txt" | sed 's/^0$/no/')"
check "help --json lists every verb" "yes" "$(fx help --json | jq_ '"yes" if {"status","work","hosts","apps","review","tidy","where","restore"} <= {v["verb"] for v in j["verbs"]} else "no"')"
check "version --json" "2.0.0" "$(fx version --json | jq_ 'j["version"]')"
# With a time limit, so a regression that starts the app instead stops after 5 seconds.
check "-h is help, as in 1.x" 1 "$(perl -e 'alarm 5; exec @ARGV' "$sh_fx" -h | grep -c '^usage: ')"

echo "  -- old names"
ln -sf "$sh_fx" "$sh_dir/bin/locohost"
check "locohost list runs LocoHost's hosts" "hosts locohost" "$("$sh_dir/bin/locohost" list --json | jq_ '"hosts", j["program"]' | tr '\n' ' ' | sed 's/ $//')"
check "locohost list --json is minmacs hosts --json" "$(fx hosts --json | jq_ 'j["hosts"]')" "$("$sh_dir/bin/locohost" list --json | jq_ 'j["hosts"]')"
check "locohost explain 3000 explains one port" "Vite :3000" "$("$sh_dir/bin/locohost" explain 3000)"
check "locohost hosts is the 2.0 verb too" "Vite :3001" "$("$sh_dir/bin/locohost" hosts 3001)"
check "locohost idle is tidy locohost --dry-run" "Vite :3001" \
  "$("$sh_dir/bin/locohost" idle --json | jq_ '" ".join(e["title"] for e in j["experts"][0]["entries"] if e["act"])')"
fx mode locohost idle >/dev/null
check "locohost idle lists the confirmed idle server in Idle mode too, as 1.x did" "Vite :3001" \
  "$("$sh_dir/bin/locohost" idle --json | jq_ '" ".join(e["title"] for e in j["experts"][0]["entries"] if e["act"])')"
fx mode locohost proactive >/dev/null
"$sh_dir/bin/locohost" close-idle >/dev/null 2>&1
check "locohost close-idle needs the app, as tidy does" 3 "$?"
check "locohost mode is LocoHost's mode" proactive "$("$sh_dir/bin/locohost" mode)"
check "locohost stopped lists LocoHost's undo records" 0 "$("$sh_dir/bin/locohost" stopped --json | jq_ 'len(j["records"])')"
check "locohost help names the program" 1 "$("$sh_dir/bin/locohost" help | grep -c '^usage: locohost')"
check "MinMacs 1.x plan is tidy minmacs --dry-run" "minmacs" "$(fx plan --json | jq_ 'j["experts"][0]["expert"]')"
check "MinMacs 1.x agents is work" "1" "$(fx agents --json | jq_ 'j["workingAgents"]')"
fx run >/dev/null 2>&1
check "MinMacs 1.x run needs the app, as tidy does" 3 "$?"

echo "  -- through core.sock"
"$sh_fx" _serve >"$sh_dir/serve.out" 2>"$sh_dir/serve.err" &
sh_srv=$!; procs="$procs $sh_srv"
sh_i=0; while [ ! -S "$MINMACS_HOME/core.sock" ] && [ $sh_i -lt 50 ]; do sleep 0.1; sh_i=$((sh_i+1)); done
check "_serve makes core.sock" yes "$([ -S "$MINMACS_HOME/core.sock" ] && echo yes || echo no)"
check "core.sock has mode 600" 600 "$(stat -f %Lp "$MINMACS_HOME/core.sock" 2>/dev/null)"
"$sh_fx" _serve >/dev/null 2>"$sh_dir/serve2.err"
check "a second server is refused by the instance lock" "1 1" "$? $(grep -c 'instance lock' "$sh_dir/serve2.err")"
check "status --json now comes from the app" True "$(fx status --json | jq_ 'j["app"]')"
check "hosts --json from the app is the cold answer" "$(MINMACS_COLD=1 fx hosts --json | jq_ 'j["hosts"]')" "$(fx hosts --json | jq_ 'j["hosts"]')"
check "hosts --json ran in the app" True "$(fx hosts --json | jq_ 'j["inApp"]')"
check "MINMACS_COLD=1 skips the app" False "$(MINMACS_COLD=1 fx status --json | jq_ 'j["app"]')"
check "the app sees the CLI's folder" "Vite :3000" \
  "$(cd "$MINMACS_HOME/fx/app" && "$sh_fx" work --here --json | jq_ '",".join(f["title"] for f in j["workstream"]["findings"])')"
fx hosts 9 >/dev/null 2>"$sh_dir/hosts9.err"
check "an exit status and stderr come back from the app" "1 1" "$? $(grep -c 'nothing listens on :9' "$sh_dir/hosts9.err")"
fx nosuch >/dev/null 2>&1
check "an unknown verb still exits 2" 2 "$?"
# A hidden verb such as the worker never runs in the app, whoever asks. The CLI never sends one, so ask directly.
check "the app refuses a hidden verb over core.sock" "2 False" "$(python3 test/shell/ask.py "$MINMACS_HOME/core.sock" _walk)"
check "locohost list through the app" "Vite :3000,Vite :3001" "$("$sh_dir/bin/locohost" list --json | jq_ '",".join(h["title"] for h in j["hosts"])')"
check "review --now runs in the app" "locohost" "$(fx review locohost --now --json | jq_ '",".join(j["started"])')"
fx tidy locohost --json >"$sh_dir/tidy.json" 2>"$sh_dir/tidy.err"
check "tidy in the app exits 0" 0 "$?"
check "tidy stopped the idle server only" "yes no" \
  "$([ -e "$MINMACS_HOME/fx/stopped-3001" ] && echo yes || echo no) $([ -e "$MINMACS_HOME/fx/stopped-3000" ] && echo yes || echo no)"
sh_rid=$(jq_ '[e["rid"] for e in j["experts"][0]["entries"] if e.get("rid")][0]' <"$sh_dir/tidy.json")
check "tidy wrote an undo record by the CLI" "cli stop done" "$(fx restore --list --json | jq_ 'j["records"][0]["by"], j["records"][0]["kind"], j["records"][0]["state"]' | tr '\n' ' ' | sed 's/ $//')"
fx restore --list >"$sh_dir/restore-list.out" 2>&1
check "restore --list text names the expert Servers, not locohost" "1 0" \
  "$(grep -c ' Servers ' "$sh_dir/restore-list.out") $(grep -c 'locohost' "$sh_dir/restore-list.out")"
check "restore --dry-run names what it would restore" "Vite :3001 False" \
  "$(fx restore --dry-run --json | jq_ 'j["restored"][0]["subject"], "restored" in j["restored"][0]' | tr '\n' ' ' | sed 's/ $//')"
check "restore --dry-run restarted nothing" no "$([ -e "$MINMACS_HOME/fx/restarted-3001" ] && echo yes || echo no)"
check "restore undoes the last run" "True" "$(fx restore --json | jq_ 'j["restored"][0]["restored"]')"
sh_i=0; while [ ! -e "$MINMACS_HOME/fx/restarted-3001" ] && [ $sh_i -lt 50 ]; do sleep 0.1; sh_i=$((sh_i+1)); done
check "restore ran the record's restart command" restarted "$(cat "$MINMACS_HOME/fx/restarted-3001" 2>/dev/null)"
check "the record is restored" restored "$(fx restore --list --json | jq_ 'j["records"][0]["state"]')"
fx restore "$sh_rid" >/dev/null 2>&1
check "restoring it again fails" 1 "$?"
check "restore with nothing left says so" "Nothing to restore." "$(fx restore)"
sh_askj() { python3 -I -c 'import json,socket,sys
s=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM); s.settimeout(5); s.connect(sys.argv[1])
# Like the CLI, end the request with a newline. A fast reply can close the socket before shutdown.
s.sendall((sys.argv[2]+"\n").encode())
d=b""
while True:
    b=s.recv(65536)
    if not b: break
    d+=b
print(json.dumps(json.loads(d)))' "$MINMACS_HOME/core.sock" "$1"; }
check "the app marks a verb it does not know apart from a usage error" "2 True" \
  "$(sh_askj '{"verb":"cli","cli":["nosuch"]}' | jq_ 'j["status"], j["unknownVerb"]' | tr '\n' ' ' | sed 's/ $//')"
check "a usage error carries no unknown verb mark" "2 False" \
  "$(sh_askj '{"verb":"cli","cli":["mode","locohost","loud"]}' | jq_ 'j["status"], j.get("unknownVerb", False)' | tr '\n' ' ' | sed 's/ $//')"
# A peer that hangs up before its answer: the app's write finds nobody, and must not end the app on SIGPIPE.
python3 -I - "$MINMACS_HOME/core.sock" <<'PY'
import socket, sys
for words in (b'{"verb":"cli","cli":["status","--json"]}\n', b'{"verb":"ping"}\n') * 20:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(5)
    s.connect(sys.argv[1])
    s.sendall(words)
    s.close()
PY
check "40 peers sent a request and hung up before the answer" 0 "$?"
check "the app still runs and answers after them" "running True" \
  "$(kill -0 "$sh_srv" 2>/dev/null && echo running || echo gone) $(fx status --json | jq_ 'j["app"]')"
kill "$sh_srv" 2>/dev/null; wait "$sh_srv" 2>/dev/null
procs=$(printf ' %s ' "$procs" | sed "s/ $sh_srv / /")
check "with the app gone the CLI runs cold again" False "$(fx status --json | jq_ 'j["app"]')"

python3 -I test/shell/undo_restart.py "$sh_fx" "$sh_top" >"$sh_dir/undo-restart.out"
check "undo restart: the handshakes ran to completion" 0 "$?"
while IFS="$sh_tab" read -r sh_name sh_want sh_got; do
    check "$sh_name" "$sh_want" "$sh_got"
done <"$sh_dir/undo-restart.out"


echo "  -- a newer CLI against an older app"
# A fake app of an older build answers ping and says every verb is unknown, as an app from before unknownVerb did.
# The app before left its socket file behind, so wait for the fake's own.
rm -f "$MINMACS_HOME/core.sock"
python3 -I test/shell/oldapp.py "$MINMACS_HOME/core.sock" "$sh_dir/oldapp.log" >/dev/null 2>"$sh_dir/oldapp.err" &
sh_old=$!; procs="$procs $sh_old"
sh_i=0; while [ ! -S "$MINMACS_HOME/core.sock" ] && [ $sh_i -lt 50 ]; do sleep 0.1; sh_i=$((sh_i+1)); done
check "the fake older app serves core.sock" yes "$([ -S "$MINMACS_HOME/core.sock" ] && echo yes || echo no)"
. "$ROOT/test/lib/legacy-cli.sh"
perl -e 'alarm 10; exec @ARGV' "$fixture_cli" permissions open --json >"$sh_dir/old-perms.json" 2>"$sh_dir/old-perms.err"
check "permissions open needs an app that knows the verb" "3 1 empty" \
  "$? $(grep -c 'does not know permissions; update it' "$sh_dir/old-perms.err") $([ -s "$sh_dir/old-perms.json" ] || echo empty)"
fx hosts --json >"$sh_dir/old-hosts.json" 2>"$sh_dir/old-hosts.err"
check "a verb that reads runs cold when the app does not know it" "0 False" "$? $(jq_ 'j["inApp"]' <"$sh_dir/old-hosts.json")"
check "it reads what a cold run reads" "$(MINMACS_COLD=1 fx hosts --json | jq_ 'j["hosts"]')" "$(jq_ 'j["hosts"]' <"$sh_dir/old-hosts.json")"
check "it says so in one line on stderr" "1 1" \
  "$(wc -l <"$sh_dir/old-hosts.err" | tr -d ' ') $(grep -c '^minmacs: the running app is an older build; read without it$' "$sh_dir/old-hosts.err")"
check "it asked the app first" 1 "$(grep -c '"cli": \["hosts", "--json"\]' "$sh_dir/oldapp.log")"
check "the read form of a verb with mutating forms runs cold too" 0 "$(fx quiet --json >/dev/null 2>&1; echo $?)"
fx quiet hold "$sh_old" >"$sh_dir/old-hold.out" 2>"$sh_dir/old-hold.err"
check "a mutating form never runs cold, and needs an app that knows it" 3 "$?"
check "it names the app's build and the verb" 1 \
  "$(grep -c '^minmacs: the running MinMacs is 1.9.0, build 41, and does not know quiet; update it\. This minmacs is 2\.0\.0\.$' "$sh_dir/old-hold.err")"
check "it held nothing" no "$([ -s "$MINMACS_HOME/quiet/holds.json" ] && grep -q '"pid"' "$MINMACS_HOME/quiet/holds.json" && echo yes || echo no)"
fx tidy locohost >/dev/null 2>"$sh_dir/old-tidy.err"
check "a verb that mutates is refused the same way" "3 1" "$? $(grep -c 'does not know tidy; update it' "$sh_dir/old-tidy.err")"
fx tidy locohost --dry-run >/dev/null 2>&1
check "tidy --dry-run only reads (since 892954e6), so it runs cold against an older app" 0 "$?"
check "the refusals stopped nothing" no "$([ -e "$MINMACS_HOME/fx/stopped-3000" ] && echo yes || echo no)"
fx nosuch >/dev/null 2>&1
check "a verb this CLI does not know is still unknown here" 2 "$?"
kill "$sh_old" 2>/dev/null; wait "$sh_old" 2>/dev/null
procs=$(printf ' %s ' "$procs" | sed "s/ $sh_old / /")
rm -f "$MINMACS_HOME/core.sock"

echo "  -- the real binary, cold"
# Where asks cmux and tmux through their CLIs. Fakes that answer nothing keep this Mac's own sessions out.
export MINMACS_CMUX=/usr/bin/false MINMACS_TMUX=/usr/bin/false
check "minmacs version through the bundle" "MinMacs 2.0.0, phase 1" "$("$BIN" version)"
# One expert per folder under Sources/Experts that holds code, so a new expert needs no change here.
sh_experts=$(ls Sources/Experts/*/*.m 2>/dev/null | xargs -n1 dirname | sort -u | wc -l | tr -d ' ')
check "minmacs status lists the linked experts" "$sh_experts" "$("$BIN" status --json | jq_ 'len(j["experts"])')"
check "minmacs status --json is JSON" False "$("$BIN" status --json | jq_ 'j["app"]')"
check "minmacs work --json is JSON" yes "$("$BIN" work --json | jq_ '"yes" if "workstreams" in j else "no"')"
check "minmacs restore --list reads the undo log the fixture wrote" "restored" "$("$BIN" restore --list --json | jq_ 'j["records"][0]["state"]')"
# A dry run of a record already restored would not restore it: it says why and exits 1, as locohost restore does.
sh_rid=$("$BIN" restore --list --json | jq_ 'j["records"][0]["rid"]')
sh_name=$("$BIN" restore --list --json | jq_ 'j["records"][0]["rid"] if j["records"][0]["subject"] is None else j["records"][0]["subject"]')
sh_out=$("$BIN" restore "$sh_rid" --dry-run 2>/dev/null); sh_rc=$?
check "restore --dry-run of a restored record exits 1 and says why" "1 would not restore $sh_name: its record is restored" "$sh_rc $sh_out"
check "minmacs tidy --dry-run changes nothing" "Dry run. Nothing was changed." "$("$BIN" tidy --dry-run | tail -1)"
"$BIN" hosts >/dev/null 2>&1
check "hosts runs with the LocoHost expert linked" 0 "$?"
ln -sf "$BIN" "$sh_dir/bin/locohost-real"; ln -sf "$BIN" "$sh_dir/bin/locohost"
check "a locohost symlink to the bundle runs as locohost" 1 "$("$sh_dir/bin/locohost" help | grep -c '^usage: locohost')"
# minmacs help lists what minmacs runs: no LocoHost 1.x verb, and no LocoHost verb a Core verb of the same name hides.
check "minmacs help lists no locohost 1.x verb" 0 "$("$BIN" help | grep -c '^  locohost ')"
check "minmacs help lists hosts once and where once" "1 1" "$("$BIN" help | grep -c '^  hosts ') $("$BIN" help | grep -c '^  where ')"
check "minmacs help heads sections with plain names, not LocoHost, WorkForest, Noo-Noo or Insomnia" "0 yes" \
  "$("$BIN" help | grep -cxE 'LocoHost|WorkForest|Noo-Noo|Insomnia') $("$BIN" help | grep -qx 'Servers' && echo yes || echo no)"
check "locohost help lists the 1.x verbs" 1 "$("$sh_dir/bin/locohost" help | grep -c '^  locohost list ')"
rm -f "$sh_dir/bin/locohost" "$sh_dir/bin/locohost-real"
# A fixture listener on a high port this run picks. where finds its pid by the socket table of one cold sample.
sh_port=""; sh_l=""
for sh_try in 0 1 2 3 4 5 6 7; do
  sh_p=$(( 40000 + ($$ * 7 + sh_try * 131) % 20000 ))
  rm -f "$sh_dir/listen.ready"
  "$sh_dir/bin/${sh_tag}-listen" "$sh_p" "$sh_dir/listen.ready" & sh_l=$!
  # A live pid is not yet a listener: wait, 5 s at most, until it says it listens or it exits on a taken port.
  for sh_w in $(seq 50); do [ -e "$sh_dir/listen.ready" ] || ! kill -0 "$sh_l" 2>/dev/null && break; sleep 0.1; done
  if [ -e "$sh_dir/listen.ready" ] && kill -0 "$sh_l" 2>/dev/null; then sh_port=$sh_p; procs="$procs $sh_l"; break; fi
  kill "$sh_l" 2>/dev/null; wait "$sh_l" 2>/dev/null
done
check "the fixture listener holds a high port" yes "$([ -n "$sh_port" ] && echo yes || echo no)"
check "where --port finds the listener's pid" "$sh_l" "$("$BIN" where --port "$sh_port" --json | jq_ 'j["pid"]')"
check "where :port is the same" "$sh_l" "$("$BIN" where ":$sh_port" --json | jq_ 'j["pid"]')"
check "where <pid> names the process" "$(printf %s "${sh_tag}-listen" | cut -c1-15)" "$("$BIN" where "$sh_l" --json | jq_ 'j["name"]' | cut -c1-15)"
"$BIN" where --port 9 >/dev/null 2>&1
check "where on a port nobody holds exits 1" 1 "$?"
"$BIN" where >/dev/null 2>&1
check "where with no pid exits 2" 2 "$?"
"$BIN" where "${sh_l}x" >/dev/null 2>&1
check "where with letters after the pid exits 2" 2 "$?"
"$BIN" where --port "${sh_port}x" >/dev/null 2>&1
check "where --port with letters after the port exits 2" 2 "$?"
kill "$sh_l" 2>/dev/null; wait "$sh_l" 2>/dev/null
unset MINMACS_CMUX MINMACS_TMUX

check "Info.plist keeps the minmacs scheme" minmacs "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes:0:CFBundleURLSchemes:0' "$APP/Contents/Info.plist" 2>/dev/null)"
check "Info.plist adds the locohost scheme" locohost "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes:0:CFBundleURLSchemes:1' "$APP/Contents/Info.plist" 2>/dev/null)"
check "no status item is made outside Sources/Shell and Sources/UI" 0 \
  "$(grep -rln 'statusItemWithLength' Sources | grep -v '^Sources/UI/' | grep -v '^Sources/Shell/' | grep -c .)"
check "SMAppService registers only behind MMMayRegisterLoginItem" 2 \
  "$(grep -c 'MMMayRegisterLoginItem(NSProcessInfo' Sources/Shell/MMShell.m)"

echo "  -- legacy fix #48: registry rows"
check "registry rows pass the validator" 0 "$(python3 tools/validate_row.py registry/agents/*.json >/dev/null 2>&1; echo $?)"
# Every working signal a row declares must be one that both detectors evaluate, as test.sh on legacy checks.
sh_unread=$(python3 - <<'PY'
import glob, json, re
cli = set(re.findall(r'isEqualToString:@"(\w+)"', open("Sources/Core/Know/MMRegistry.m").read()))
ref = set(re.findall(r'kind == "(\w+)"', open("tools/agents_probe.py").read()))
used = {s["signal"] for f in glob.glob("registry/agents/*.json") + glob.glob("tools/fixtures/**/*.json", recursive=True)
        for s in json.load(open(f)).get("working_signals", [])}
print(" ".join(sorted(used - (cli & ref))) or "none")
PY
)
check "no row declares a signal the detectors ignore" none "$sh_unread"

echo "  -- menus drawn from specs"
BUILD_DIR="$sh_dir/render-build" tools/render.sh "$sh_dir/render" >"$sh_dir/render.log" 2>&1
check "the render tool draws the shell's subjects" 0 "$?"
# Eleven PNGs in each appearance, with the menu whose cards build on hover and the card whose finding went away, issue #53.
check "every shell PNG is there, in four appearances" 44 "$(ls "$sh_dir/render/shell/"*.png 2>/dev/null | wc -l | tr -d ' ')"
check "the shell's DESIGN.md checks all pass" 0 "$(grep '^FAIL' "$sh_dir/render/checks.txt" 2>/dev/null | grep -c 'shell')"
check "the shell's checks ran" yes "$([ "$(grep -c 'shell' "$sh_dir/render/checks.txt" 2>/dev/null)" -ge 15 ] && echo yes || echo no)"
export MINMACS_HOME="$sh_top"
# ===== end of Shell =====
