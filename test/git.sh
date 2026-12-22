# Issue #25: git facts and FSEvents scanning in Know. Sourced by test.sh.
# Fixtures only: git repos, a bare origin and linked worktrees, all inside $MINMACS_HOME/git. The tool walks only
# those roots. The only processes it starts are its own worker child and git, which end with it.
# test/git/gittool.m links all of Sources/Core.

G="$MINMACS_HOME/git"
mkdir -p "$G"
G=$(cd "$G" && pwd -P); testpath "$G"
# HOME is this section's own while it runs, so neither git nor MinMacs finds a file in the real one. Back at the end.
gt_home=$HOME; export HOME="$G/home"; mkdir -p "$HOME"
GT="$G/gittool"
clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS -ISources \
  $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/git/gittool.m -framework Cocoa -framework IOKit \
  -framework UserNotifications -lsqlite3 -o "$GT" >"$G/clang.log" 2>&1
check "git: the tool builds" 0 "$?"
GTO="$G/gittool-old"
clang -fobjc-arc -O1 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS -DMM_REPLAY_OLD -ISources \
  $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/git/gittool.m -framework Cocoa -framework IOKit \
  -framework UserNotifications -lsqlite3 -o "$GTO" 2>&1 | tail -20
for v in old new; do
  f=; [ $v = old ] && f=-DMM_REPLAY_OLD
  clang -fobjc-arc -O1 -Wno-unused-parameter -mmacosx-version-min=14.0 -DMM_TESTS $f -ISources \
    $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/know/*.m -framework Cocoa -framework IOKit -framework UserNotifications \
    -lsqlite3 -o "$G/knowtool-$v" 2>&1 | tail -20
done
check "git: Know has no warnings under -Wextra" 0 "$(grep -c 'warning:' "$G/clang.log")"

export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
gq() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@" >/dev/null 2>&1; }
gc() { # dir file text message
  printf '%s\n' "$3" >>"$1/$2"; gq -C "$1" add "$2"; gq -C "$1" commit -q -m "$4"
}
# One field of one worktree's facts in the last facts output.
# The tool keeps paths standardized, so /private/var reads as /var.
gf() { printf '%s' "$GO" | python3 -c "
import json,sys; j=json.load(sys.stdin); k=sys.argv[1]
k=k if k in j['facts'] else k[len('/private'):]
v=j['facts'][k]; print(v if v is None else v[sys.argv[2]])" "$1" "$2"; }
gs() { printf '%s' "$GO" | json "j['stats'].get('$1', 0)"; }
gt_fast() { printf '%s' "$GO" | json "'yes' if 0 <= j['$1'] < $(test_time 1) else j['$1']"; }
gt_status_only() { printf '%s' "$GO" | json "'yes' if j['$1'] == [j['changedPath']] else j['$1']"; }
gt_no_unexplained_walks() {
  printf '%s' "$GO" | json "(lambda w: 'yes' if w['knownGitDirs'] and not w['discoveryGitDirs'] and w['unexplainedRequests'] == 0 and 0 <= w['walks'] <= w['walksSinceStart'] <= w['explainedRequests'] else w)(j['$1'])"
}
gt_up() { git -C "$1" rev-parse --abbrev-ref '@{u}' 2>/dev/null || echo None; }

# Give replay and metadata-only checks separate roots, so no prior watch can replay the fixture's Git writes.
gt_pair() {
  mkdir -p "$1"
  gq init -q "$1/main"
  gc "$1/main" a.txt a a
  gq -C "$1/main" worktree add -q --detach "$1/linked" HEAD
}


# Throwaway probe, never merged: the rule before and after, side by side on the same machine.
for v in old new; do
  n=0; while [ $n -lt 10 ]; do n=$((n + 1))
    MINMACS_HOME="$G/kt-$v-$n" "$G/knowtool-$v" repeated-status-drops; echo "PROBE unit $v $?"
  done
done
n=0
while [ $n -lt 90 ]; do
  n=$((n + 1))
  for v in old new; do
    t="$GT"; [ $v = old ] && t="$GTO"
    P="$G/p/$n/$v/roots"; gt_pair "$P"
    "$t" restart-a "$P"
    printf 'while no MinMacs ran\n' >"$P/linked/a.new"
    mv "$P/linked/a.new" "$P/linked/a.txt"
    "$t" restart-b "$P" "$P/linked" | python3 -c "
import json,sys
j=json.load(sys.stdin); p=j['probe']; h=j['stats'].get('historyRuns',0); v,n=sys.argv[1:]
drops=[x for x in p if ' drop:' in x and x.endswith('/linked')]
print('PROBE natural',v,n,'history=%d status=%d drops=%d already=%d unexpected=%d'%(h,j['stats'].get('statusRuns',0),len(drops),sum('already-dropped' in x for x in drops),len(j['unexpectedStatusPaths'])))
if h or len(drops)>1:
  for x in p: print('   TRACE',v,n,x)
" $v $n
    if [ $n -le 15 ]; then
      "$t" restart-twice "$P" "$P/linked" | python3 -c "
import json,sys
j=json.load(sys.stdin); print('PROBE twice',*sys.argv[1:],'%d|%d|%d|%s'%(j['runsHeld'],j['stats'].get('statusRuns',0),j['stats'].get('historyRuns',0),j['facts']['dirty']))" $v $n
      "$t" midpass "$P" "$P/linked" | python3 -c "
import json,sys
j=json.load(sys.stdin); print('PROBE midpass',*sys.argv[1:],'%d|%d|%d'%(j['beforeRead'],j['afterGit'],j['histories']))" $v $n
    fi
  done
done
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
export HOME="$gt_home"
