# ===== Act: modes, MustKeep, plans, MMRunAction, undo, stop, keep-awake and the notifier, issue #18 =====
# Sourced by test.sh. It builds test/act/act.m with all of Sources/Core, the real Graph, Review and Store included,
# makes a fixture repo with a worktree inside $MINMACS_HOME, and runs the checks.
# The test binary starts its own fixture processes, which exit on their own when it ends, and stops only those.
# With MINMACS_HOME set, MMUndo trashes into $MINMACS_HOME/Trash, so the person's Trash is never touched, and each
# file is restored.

act_dir="$MINMACS_HOME/act"
mkdir -p "$act_dir/fixtures"
act_headless=$(TMPDIR="$CC_TMP" bash test/headless/core-act.sh 2>&1)
act_headless_r=$?
printf '%s\n' "$act_headless"
check "act: the standalone Core Act checks pass" 0 "$act_headless_r"
[ "${1:-}" = --headless ] && return

act_cc="clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
$act_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/act/act.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$act_dir/acttest" >"$act_dir/build.log" 2>&1
act_r=$?
check "act: the test binary builds with no warnings" 0 "$act_r"
[ "$act_r" = 0 ] || tail -20 "$act_dir/build.log"
clang -Wall -Werror -o "$act_dir/fixture" test/act/fixture.c >>"$act_dir/build.log" 2>&1
check "act: the fixture process builds" 0 "$?"

# Nothing in Act empties the whole Trash, and nothing deletes a file but MMRemovalApply.m: MMRemovalApply, and the
# purge's one checked delete of what MinMacs itself put in the Trash, MMRemovalPurgeTrashed, test/pace.sh. It deletes
# nothing MMRemovalDecide answers for, since that answer always keeps a way back, and acts only behind the wall.
# test/removal.sh checks that one place.
check "act: no permanent delete in Sources/Core/Act outside MMRemovalApply.m" 0 \
  "$(grep -nE 'removeItemAt|unlink\(|rmdir\(|emptyTrash|rm -rf' Sources/Core/Act/*.m | grep -vc '^Sources/Core/Act/MMRemovalApply.m:')"

# A fixture repo with a bare remote, and a worktree whose one commit is on no remote and whose .env.local is ignored.
act_git() { GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.com GIT_COMMITTER_NAME=fixture \
  GIT_COMMITTER_EMAIL=fixture@example.com git "$@" >/dev/null 2>&1; }
act_fx="$act_dir/fixtures"
act_git init -q --bare "$act_fx/remote.git"
act_git -c init.defaultBranch=main init -q "$act_fx/repo"
printf '.env.local\n' >"$act_fx/repo/.gitignore"
act_git -C "$act_fx/repo" add .gitignore
act_git -C "$act_fx/repo" commit -qm first
act_git -C "$act_fx/repo" remote add origin "$act_fx/remote.git"
act_git -C "$act_fx/repo" push -q origin main
act_git -C "$act_fx/repo" worktree add -q -b feature "$act_fx/wt"
printf 'work\n' >"$act_fx/wt/work.txt"
act_git -C "$act_fx/wt" add work.txt
act_git -C "$act_fx/wt" commit -qm "work on no remote"
printf 'secret=1\n' >"$act_fx/wt/.env.local"
check "act: the fixture worktree has one commit on no remote" 1 \
  "$(git -C "$act_fx/wt" rev-list --count HEAD --not --remotes 2>/dev/null)"

if [ "$act_r" = 0 ]; then
  ACT_REPO="$act_fx/repo" ACT_WORKTREE="$act_fx/wt" "$act_dir/acttest" "$act_dir/fixture" "$act_fx" \
    >"$act_dir/out.txt" 2>"$act_dir/err.txt"
  act_r=$?
  check "act: the checks ran to the end" "0 END" "$act_r $(tail -1 "$act_dir/out.txt")"
  [ "$act_r" = 0 ] || tail -10 "$act_dir/err.txt"
  act_tab=$(printf '\t')
  while IFS="$act_tab" read -r act_tag act_name act_want act_got; do
    [ "$act_tag" = CHECK ] && check "$act_name" "$act_want" "$act_got"
  done <"$act_dir/out.txt"
fi

# A mode's run of many actions holds one action's reads at a time, 2026-11-25. In the field one Careful run of 32
# actions over a log of 376 undo records peaked at 659 MB: each action read every record twice through
# -[MMUndo record:], and the queue block that ran them all drained once at its end. The same run in a process of its
# own read a 571 MB peak before the fix and 10.6 MB after; MMRunAction's own pool alone read 26.8 MB.
if [ -x "$act_dir/acttest" ]; then
  mkdir -p "$act_dir/peak/fx"
  act_peak=$(MINMACS_HOME="$act_dir/peak" "$act_dir/acttest" peak "$act_dir/peak/fx" 376 32 2>"$act_dir/peak.err")
  echo "  $act_peak"
  check "act: a run of 32 actions over 376 records does all 32" 32 "$(echo "$act_peak" | awk '{print $6}')"
  check "act: that run's peak stays under 16 MB over its start" yes \
    "$(echo "$act_peak" | awk '{print ($14 + 0 < 16) ? "yes" : $14 " MB"}')"
fi
