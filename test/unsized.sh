# ===== A worktree whose size is not measured yet, in the verbs, issue #83 =====
# Sourced by test.sh after core. Fixtures only, all inside $MINMACS_HOME/unsized.<pid>: a repo with a bare origin, one
# worktree whose branch is merged with a Claude Code session that ran in it and ended two hours ago, and a session
# status file that names this shell's own pid in the main checkout, so that checkout is a workstream. No process
# starts. The built binary reads them cold, each time in a home of its own, so no walk of a worktree has ended and
# neither has a size. That 0 is no reading: `work wrap-up --dry-run` printed it as what the Wrap Up would free, and
# `work --json` gave it as a finding's diskFreed. Every run here is a dry run or a read, and nothing is removed.

un_dir="$MINMACS_HOME_P/unsized.$$"
un_code="$un_dir/code"; un_tree="$un_code/shop.worktrees/feat"
mkdir -p "$un_code/shop.worktrees" "$un_dir/claude/projects" "$un_dir/codex" "$un_dir/root"
un_git() { git -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }
un_git init -q --bare "$un_dir/origin.git"
un_git clone -q "$un_dir/origin.git" "$un_code/shop" 2>/dev/null
( cd "$un_code/shop" && echo one >a.txt && un_git add -A && un_git commit -qm first && un_git push -q origin main 2>/dev/null )
un_git -C "$un_code/shop" worktree add -q -b feat "$un_tree" main 2>/dev/null
( cd "$un_tree" && echo two >b.txt && un_git add -A && un_git commit -qm "feat work" )
un_git -C "$un_code/shop" merge -q --ff-only feat && un_git -C "$un_code/shop" push -q origin main 2>/dev/null
un_s="$un_dir/claude/projects/$(printf %s "$un_tree" | tr '/.' '--')"; mkdir -p "$un_s"
python3 - "$un_s/unsized-$$.jsonl" "$un_tree" <<'PY'
import datetime, json, sys
t = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=2)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type": "user", "timestamp": t, "cwd": sys.argv[2], "sessionId": "unsized-feat",
                        "message": {"role": "user", "content": "Finish the fixture work"}}) + "\n")
PY
# MinMacs takes a transcript's last activity from its file time, so the file is dated two hours back too: written
# just now, it read as a session active seconds ago, which keeps the worktree from the removal below.
touch -t "$(date -v-2H +%Y%m%d%H%M.%S)" "$un_s/unsized-$$.jsonl"
mkdir -p "$un_dir/claude/sessions"
printf '{"pid":%s,"sessionId":"unsized-live-%s","cwd":"%s","startedAt":%s000,"kind":"interactive","status":"idle","statusUpdatedAt":%s000}\n' \
  "$$" "$$" "$un_code/shop" "$(date +%s)" "$(date +%s)" >"$un_dir/claude/sessions/$$.json"
# A new home for each read, named by the caller, so each one comes before the first walk of the worktree has ended.
un_cold() { # home words...
  un_home="$un_dir/home-$1"; shift; mkdir -p "$un_home"
  MINMACS_HOME="$un_home" MINMACS_ROOTS="$un_code" MINMACS_CLUTTER_ROOT="$un_dir/root" MINMACS_COLD=1 GIT_CONFIG_NOSYSTEM=1 \
    CLAUDE_CONFIG_DIR="$un_dir/claude" CODEX_HOME="$un_dir/codex" "$BIN" "$@" 2>/dev/null
}

echo "-- work wrap-up --dry-run"
un_json=$(un_cold json work wrap-up "$un_tree" --dry-run --json)
check "unsized: the dry run of a merged worktree whose session ended is ready" "True worktree" \
  "$(printf '%s' "$un_json" | json "'%s %s' % (j['ready'], ' '.join(p['step'] for p in j['parts']))")"
# Issue #100: a sum in --json is a number with a partial flag, so nothing measured is 0 marked as no total.
check "unsized: --json gives what it frees as a sum of the measured parts, marked as no total" "0 True" \
  "$(printf '%s' "$un_json" | json "'%s %s' % (j['freedBytes'], j.get('freedBytesPartial'))")"
un_text=$(un_cold text work wrap-up "$un_tree" --dry-run)
check "unsized: the dry run prints no size of 0 for a worktree not measured" "0 1" \
  "$(printf '%s\n' "$un_text" | grep -ciE 'free (zero|0)|[^0-9.](zero|0) ?(bytes|kb|mb|gb)') $(printf '%s\n' "$un_text" | grep -c '^Wrap Up feat would run 1 part, disk back not measured yet:$')"
check "unsized: it still says what each part would do, and that nothing changed" "1 1 yes" \
  "$(printf '%s\n' "$un_text" | grep -c '^  worktree  Remove the worktree feat: would remove ') $(printf '%s\n' "$un_text" | grep -c '^Dry run. Nothing was changed.$') $([ -e "$un_tree/b.txt" ] && echo yes || echo no)"

echo "-- the findings of work --json"
un_f="' '.join('%s:%s:%s' % (f['title'], f['diskFreed'], f.get('measured')) for f in"
check "unsized: a finding's --json holds null and measured false for a worktree not measured, never 0" "shop:None:False" \
  "$(un_cold one work "$un_code/shop" --json | json "$un_f j['workstream']['findings'] if f['kind'] == 'worktree')")"
un_found=$(un_cold all work --json)
check "unsized: work --json gives the same among every workstream" "shop:None:False" \
  "$(printf '%s' "$un_found" | json "$un_f [f for w in j['workstreams'] for f in w['findings']] if f['kind'] == 'worktree')")"
check "unsized: every other finding keeps its number and says measured" 0 \
  "$(printf '%s' "$un_found" | json "sum(1 for w in j['workstreams'] for f in w['findings'] if f['kind'] != 'worktree' and (f['diskFreed'] is None or f.get('measured') is not True))")"
# trees verbs build their own snapshot with a fresh disk walk (MMWFReadNow in MMWFCLI.m), so the plan has the size.
check "unsized: trees plan --json walks the worktree itself, so its sizes are numbers, never null" "True True" \
  "$(un_cold plan trees plan --json | json "' '.join('%s %s' % (isinstance(p['diskBytes'], int) and p['diskBytes'] > 0, isinstance(p['freedBytes'], int)) for p in j['plan'] if p['path'].endswith('/feat'))")"

echo "-- the menu's Wrap Up and the removal record, issue #100"
# test/unsized/tool.m reads the fixture cold, prints the menu's Wrap Up tail, removes the worktree as Remove does
# (git keeps the way back) and prints the sizes its record holds. It runs last here, since it removes the worktree.
un_src=$(find Sources -name '*.m' ! -path 'Sources/main.m' | LC_ALL=C sort)
# shellcheck disable=SC2086
clang -DMM_TESTS -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -ISources -DMM_VERSION='"2.0.0"' \
  -framework Cocoa -framework IOKit -framework ServiceManagement -framework UserNotifications -framework QuartzCore -lsqlite3 \
  $un_src test/unsized/tool.m -o "$un_dir/unsized-tool-$$" >"$un_dir/clang.log" 2>&1
check "unsized: test/unsized/tool.m builds" 0 "$?"
un_home="$un_dir/home-tool"; mkdir -p "$un_home"
un_out=$(MINMACS_HOME="$un_home" MINMACS_ROOTS="$un_code" MINMACS_CLUTTER_ROOT="$un_dir/root" MINMACS_COLD=1 GIT_CONFIG_NOSYSTEM=1 \
  CLAUDE_CONFIG_DIR="$un_dir/claude" CODEX_HOME="$un_dir/codex" perl -e 'alarm shift; exec @ARGV' 120 "$un_dir/unsized-tool-$$" "$un_tree" 2>/dev/null)
un_get() { printf '%s\n' "$un_out" | awk -F'\t' -v k="$1" '$1 == k {print $2}'; }
# A worktree not measured is kept from Wrap Up and from a removal (MMWFWorkKeeps: its files are not read yet, or
# files changed moments ago), so the menu shows no Wrap Up tail for it and no removal record is written. What this
# holds is the no-0 rule wherever one shows: a tail says not measured yet or "or more", and a record holds null sizes.
un_tail=$(un_get tail); un_rec=$(un_get record)
check "unsized: a worktree not measured shows no 0, in the menu's Wrap Up or in a removal record" "no yes yes" \
  "$(un_get sized) $(case "$un_tail" in (missing|"not measured yet"|*"or more"*) echo yes ;; (*) echo "no: $un_tail" ;; esac) $(case "$un_rec" in ("missing missing"|"null null") echo yes ;; (*) echo "no: $un_rec" ;; esac)"

echo "-- the sums of trees measured and not measured yet, issue #100"
# The same tool with _sums makes trees by hand, one measured and two not, in two repos, and prints the old menu's
# header and Clean Up tail, trees list's project lines and total, and their --json, for all three, only the measured
# one and only those not measured. A size is S here, so the check holds in any locale's number format.
un_sums=$(perl -e 'alarm shift; exec @ARGV' 60 "$un_dir/unsized-tool-$$" _sums 2>/dev/null | sed -E 's/[0-9][0-9.,]* [KMG]B/S/g')
un_sum() { printf '%s\n' "$un_sums" | awk -F'\t' -v k="$1" '$1 == k {print $2}'; }
check "unsized: the menu's header says or more while a worktree is not measured, and no number while none is" \
  "S|or more in worktrees;S|in worktrees;Sizing|worktrees, not measured yet" \
  "$(un_sum header.mixed);$(un_sum header.measured);$(un_sum header.none)"
check "unsized: the menu's Clean Up tail sums by the same rule" \
  "3 worktrees, S or more;1 worktree, S;2 worktrees, not measured yet" \
  "$(un_sum cleanup.mixed);$(un_sum cleanup.measured);$(un_sum cleanup.none)"
check "unsized: trees list's total adds no 0 for a worktree not measured" \
  "3 worktrees in 2 repos, S or more freed if all were removed.;1 worktree in 1 repo, S freed if all were removed.;2 worktrees in 2 repos, what removing all frees is not measured yet." \
  "$(un_sum total.mixed);$(un_sum total.measured);$(un_sum total.none)"
check "unsized: trees list's project lines sum by the same rule" \
  "shop · 2 worktrees, frees S or more;blog · 1 worktree, what removing them frees is not measured yet;shop · 1 worktree, frees S" \
  "$(un_sum project.shop);$(un_sum project.blog);$(un_sum project.measured)"
check "unsized: trees list --json gives its sum as a number with freedBytesPartial" "3145728 True;3145728 False;0 True" \
  "$(un_sum json.mixed);$(un_sum json.measured);$(un_sum json.none)"
check "unsized: a tree's --json holds null sizes while it is not measured, and its finding's facts keep numbers" \
  "1 3145728 3145728 0;0 null null null;0 unsized" "$(un_sum tree.a);$(un_sum tree.b);$(un_sum facts.b)"

echo "-- the sources"
# The words for a size not measured are the menu window's own, MMWindowBackText, and no verb spells them again.
check "unsized: the words for a size not measured are the menu window's own" "0" \
  "$(grep -cE '@"[^"]*(measuring|so far|or more)' Sources/CLI/MMCoreVerbs.m Sources/CLI/MMGainsCLI.m Sources/Core/Act/MMWrapUp.m Sources/Core/Act/MMGainsAct.m Sources/Core/Store/MMGains.m Sources/Shell/MMFixRunner.m | awk -F: '{s+=$2} END {print s+0}')"

# Issue #100: WorkForest's menu and trees list sum sizes only through MMWFSumOf, so no sum adds a tree not measured.
check "unsized: WorkForest's menu and trees list sum sizes only through MMWFSumOf" "0 0" \
  "$(grep -cE '(total|freed|pFreed) \+= ' Sources/Experts/WorkForest/MMWFTree.m) $(grep -cE '(freed|pFreed) \+= ' Sources/Experts/WorkForest/MMWFCLI.m)"

# ===== end of unsized =====
