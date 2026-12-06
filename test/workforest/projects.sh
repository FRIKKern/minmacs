# DESIGN.md rule 15 in the CLI: with worktrees in two repos, trees list puts a header per project, its name, how many
# and what removing them frees, over its own worktrees, newest work first, and the projects by their most active
# worktree. --json names each tree's project and lists the projects. Sourced by test/workforest.sh once $MM is built.
# Fixtures only, all inside $wf/projects: two repos with linked worktrees, a home and a root of their own. A read only.
echo "-- trees list groups worktrees by project, the most active first"
pj=$(mkdir -p "$wf/projects" && cd "$wf/projects" && pwd -P)
mkdir -p "$pj/code" "$pj/home"
for pj_r in alpha beta; do G init -q "$pj/code/$pj_r"; ( cd "$pj/code/$pj_r" && echo one >a.txt && G add -A &&
  GIT_AUTHOR_DATE=2024-01-01T12:00:00 GIT_COMMITTER_DATE=2024-01-01T12:00:00 G commit -qm first ); done
G -C "$pj/code/alpha" worktree add -q -b a1 "$pj/code/alpha.wt/a1" main 2>/dev/null
G -C "$pj/code/alpha" worktree add -q -b a2 "$pj/code/alpha.wt/a2" main 2>/dev/null
G -C "$pj/code/beta" worktree add -q -b b1 "$pj/code/beta.wt/b1" main 2>/dev/null
# Last work, by the newest file, since every commit is older: a1 oldest, then a2, then b1. So beta comes first, and in alpha a2 before a1.
find "$pj/code/alpha.wt/a1" -exec touch -h -t 202501011200 {} +
find "$pj/code/alpha.wt/a2" -exec touch -h -t 202501021200 {} +
find "$pj/code/beta.wt/b1" -exec touch -h -t 202501031200 {} +
pj_run() { MINMACS_HOME="$pj/home" MINMACS_ROOTS="$pj/code" "$MM" trees list "$@"; }
check "trees list prints each project's header before its own worktrees, the most active first" \
  "H beta 1|beta/b1|H alpha 2|alpha/a2|alpha/a1" \
  "$(pj_run | awk '/^(alpha|beta) · /{print "H " $1 " " $3; next} {for (i = 1; i <= NF; i++) if ($i ~ /^(alpha|beta)\//) print $i}' | paste -sd'|' -)"
check "trees list --json lists the projects with their counts and last work" "beta 1 True|alpha 2 True" \
  "$(pj_run --json | json "'|'.join('%s %s %s' % (p['name'], p['count'], (p['lastWork'] or 0) > 0) for p in j['projects'])")"
check "trees list --json names each tree's project" "alpha alpha beta" \
  "$(pj_run --json | json "' '.join(sorted(t['project'] for t in j['trees']))")"
