echo "-- fresh reads check which checkout and git dir they read, issue #318"
# A linked worktree of one repo, and one of another repo with untracked files, so a status read through the other
# repo's git dir differs from the worktree's own. Changes land through MMRepoIndexTestStep, with no sleeps.
gi_fixture() { # root
  mkdir -p "$1"
  gq init -q "$1/repo"; gc "$1/repo" a.txt a a
  gq -C "$1/repo" worktree add -q -b wt "$1/wt" main
  gq init -q "$1/other"; gc "$1/other" b.txt b b
  gq -C "$1/other" worktree add -q -b far "$1/far" main
  for gi_n in 1 2 3; do printf 'x\n' >"$1/far/untracked-$gi_n.txt"; done
}
gi_field() { printf '%s' "$GO" | json "str(j['$1'])"; }

gi_root="$G/identity/gitfile-write"; gi_fixture "$gi_root"
GO=$("$GT" replaced "$gi_root" "$gi_root/wt" write gitfile "$gi_root/far")
check "git: a .git renamed over to another repo's worktree as the fresh read publishes is replaced" True "$(gi_field landed)"
check "  and the fresh read answers unknown, keeps the walk's facts and asks for a walk" "None|1|True|True" \
  "$(gi_field fresh)|$(gi_field unverified)|$(gi_field keptSame)|$(gi_field walked)"

gi_root="$G/identity/gitfile-read"; gi_fixture "$gi_root"
GO=$("$GT" replaced "$gi_root" "$gi_root/wt" read gitfile "$gi_root/far")
check "git: a .git renamed over to another repo's worktree before git status runs is replaced" True "$(gi_field landed)"
check "  and the other repo's status is neither answered nor kept under this HEAD" "None|1|True" \
  "$(gi_field fresh)|$(gi_field unverified)|$(gi_field keptSame)"

gi_root="$G/identity/admin-write"; gi_fixture "$gi_root"
GO=$("$GT" replaced "$gi_root" "$gi_root/wt" write admin "$gi_root/far")
check "git: the worktree's admin dir replaced at the same path as the fresh read publishes is replaced" True "$(gi_field landed)"
check "  and the same text with another inode answers unknown" "None|1|True" \
  "$(gi_field fresh)|$(gi_field unverified)|$(gi_field keptSame)"

gi_root="$G/identity/copy"; gi_fixture "$gi_root"
cp -R "$gi_root/wt" "$gi_root/wt-copy"
GO=$("$GT" fresh "$gi_root/wt-copy")
check "git: a copied checkout, whose admin dir points back at the original, reads unknown" "None|1" \
  "$(printf '%s' "$GO" | json "str(j['fresh'])+'|'+str(j['stats'].get('freshUnverified', 0))")"
GO=$("$GT" fresh "$gi_root/wt")
check "  and the original still reads its own facts" "wt|0" \
  "$(printf '%s' "$GO" | json "str((j['fresh'] or {}).get('branch'))+'|'+str(j['stats'].get('freshUnverified', 0))")"
GO=$("$GT" fresh "$gi_root/repo")
check "  and so does the main checkout, which has no back-pointer" "main|0" \
  "$(printf '%s' "$GO" | json "str((j['fresh'] or {}).get('branch'))+'|'+str(j['stats'].get('freshUnverified', 0))")"

gi_root="$G/identity/hardlink"; gi_fixture "$gi_root"
mkdir "$gi_root/wt-hard"; cp "$gi_root/wt/a.txt" "$gi_root/wt-hard/a.txt"
ln "$gi_root/wt/.git" "$gi_root/wt-hard/.git"
check "git: the second folder's .git is the original's file by inode" yes \
  "$([ "$gi_root/wt-hard/.git" -ef "$gi_root/wt/.git" ] && echo yes)"
GO=$("$GT" fresh "$gi_root/wt-hard")
check "  and a second folder with a hard-linked .git reads unknown" "None|1" \
  "$(printf '%s' "$GO" | json "str(j['fresh'])+'|'+str(j['stats'].get('freshUnverified', 0))")"
GO=$("$GT" fresh "$gi_root/wt")
check "  and the original still reads its own facts" "wt|0" \
  "$(printf '%s' "$GO" | json "str((j['fresh'] or {}).get('branch'))+'|'+str(j['stats'].get('freshUnverified', 0))")"

gi_root="$G/identity/relative"; mkdir -p "$gi_root"
gq init -q "$gi_root/repo"; gc "$gi_root/repo" a.txt a a
gq -C "$gi_root/repo" -c worktree.useRelativePaths=true worktree add -q -b rel "$gi_root/rel" main
GO=$("$GT" fresh "$gi_root/rel")
check "git: a worktree whose back-pointer git may write as a relative path reads its facts" "rel|0" \
  "$(printf '%s' "$GO" | json "str((j['fresh'] or {}).get('branch'))+'|'+str(j['stats'].get('freshUnverified', 0))")"

# Step 2: git on the fresh read runs pinned to the git dir it checked, GIT_DIR and GIT_WORK_TREE, F4 and F10.
gi_root="$G/identity/swapback"; gi_fixture "$gi_root"
GO=$("$GT" replaced "$gi_root" "$gi_root/wt" status swapback "$gi_root/far")
check "git: a .git swapped to another repo's as git status runs, and back before the fresh read publishes, is swapped both ways" \
  "True|True" "$(gi_field landed)|$(gi_field restored)"
check "  and git with no pin reads the other repo's index for this folder while it is swapped" True \
  "$(printf '%s' "$GO" | json "str(j['unpinned']['dirty'] + j['unpinned']['untracked'] > 0)")"
check "  and the pinned fresh read answers this checkout's own counts, verified, and keeps them" "0|0|0|True" \
  "$(printf '%s' "$GO" | json "str((j['fresh'] or {}).get('dirty'))+'|'+str((j['fresh'] or {}).get('untracked'))+'|'+str(j['unverified'])+'|'+str(j['keptSame'])")"

# An includeIf "gitdir:" in the repo's config that ignores the worktree's untracked files. The pin gives git the git dir
# in the form git finds it itself, so the include matches pinned exactly where it matches unpinned: the real path,
# and not another name of the same folder, such as the one without /private that NSString's standardizing gives.
gi_includeif() { # root form: real or alias
  mkdir -p "$1"
  gq init -q "$1/repo"; gc "$1/repo" a.txt a a
  gq -C "$1/repo" worktree add -q -b wt "$1/wt" main
  for gi_n in 1 2 3; do printf 'x\n' >"$1/wt/untracked-$gi_n.txt"; done
  printf 'untracked-*.txt\n' >"$1/ignore"
  printf '[core]\n\texcludesFile = %s\n' "$1/ignore" >"$1/excludes.inc"
  gi_admin=$(cd "$1/repo/.git/worktrees/wt" && pwd -P)
  if [ "$2" = alias ]; then
    case "$gi_admin" in
      /private/*) gi_admin=${gi_admin#/private} ;;
      *) ln -s "$1" "$1-link"; gi_admin="$1-link/repo/.git/worktrees/wt" ;;
    esac
  fi
  gq -C "$1/repo" config "includeIf.gitdir:$gi_admin.path" "$1/excludes.inc"
}
gi_root="$G/identity/includeif-real"; gi_includeif "$gi_root" real
GO=$("$GT" pinned "$gi_root" "$gi_root/wt")
check "git: an includeIf \"gitdir:\" on the git dir's real path counts the same unpinned and pinned" "0|0|0|0|0" \
  "$(gi_field walk)|$(gi_field fresh)|$(gi_field unverified)"
gi_root="$G/identity/includeif-alias"; gi_includeif "$gi_root" alias
GO=$("$GT" pinned "$gi_root" "$gi_root/wt")
check "  and one on another name of that git dir matches neither, as git finds it itself" "0|3|0|3|0" \
  "$(gi_field walk)|$(gi_field fresh)|$(gi_field unverified)"

# A .git file whose gitdir ends in a space names that git dir, as git reads it: only the \n and \r at the end are
# dropped. Beside it, at the same text with no space, sits another repo's admin dir that points back at this .git, so
# the identity holds for both: trimming the space would pin and publish the other repo's facts under this checkout.
gi_root="$G/identity/trailing-space"; gi_fixture "$gi_root"
gi_admin="$gi_root/repo/.git/worktrees/wt"
mv "$gi_admin" "$gi_admin "
printf 'gitdir: %s\n' "$gi_admin " >"$gi_root/wt/.git"
cp -R "$gi_root/other/.git/worktrees/far" "$gi_admin"
printf '%s\n' "$gi_root/other/.git" >"$gi_admin/commondir"
printf '%s\n' "$gi_root/wt/.git" >"$gi_admin/gitdir"
gi_head=$(git -C "$gi_root/wt" rev-parse HEAD 2>/dev/null)
case "$(git -C "$gi_root/wt" rev-parse --absolute-git-dir 2>/dev/null)" in
  *"/worktrees/wt ") gi_seen=yes ;;
  *) gi_seen=no ;;
esac
check "git: git itself reads a gitdir that ends in a space with the space, and the checkout is clean there" "yes|0" \
  "$gi_seen|$(git -C "$gi_root/wt" status --porcelain 2>/dev/null | grep -c .)"
check "  and the git dir without the space is another repo's, which reads this folder as changed" yes \
  "$([ "$(git --git-dir="$gi_admin" --work-tree="$gi_root/wt" status --porcelain 2>/dev/null | grep -c .)" -gt 0 ] && echo yes)"
GO=$("$GT" dirs "$gi_root/wt")
check "  and MMGitDirsOf keeps the space" True "$(printf '%s' "$GO" | json "str((j['dirs'] or {}).get('gitDir', '').endswith('/worktrees/wt '))")"
GO=$("$GT" fresh "$gi_root/wt")
check "  and the pinned fresh read answers this checkout's own repo, never the one without the space" "wt|0|0|0|$gi_head" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [(j['fresh'] or {}).get('branch'), (j['fresh'] or {}).get('dirty'), (j['fresh'] or {}).get('untracked'), j['stats'].get('freshUnverified', 0), (j['fresh'] or {}).get('head')])")"

# The walk reads that .git with the reader the fresh read uses, so it lists the checkout with the git dir that keeps
# the space, and the identity a fresh read then finds is the one listed: the fresh read after a walk answers, and so
# does one after the next walk, never changed since the walk. Trimmed, the walk listed the other repo's admin dir and
# every fresh read asked for a walk that listed it again.
GO=$("$GT" walked "$gi_root" "$gi_root/wt")
check "  and a walk lists it under its own repo and branch, with this checkout's HEAD" "True|wt|$gi_head" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [str(j['listedRepo']).endswith('/repo'), j['walk'].get('branch'), j['walk'].get('head')])")"
check "  and the fresh read after that walk answers it, not changed since the walk, and so does one after the next walk" \
  "wt|$gi_head|0|0|wt|0|0" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [(j['fresh'] or {}).get('branch'), (j['fresh'] or {}).get('head'), j['unverified'], j['changedSinceWalk'], (j['again'] or {}).get('branch'), j['unverifiedAfter'], j['changedAfter']])")"

# A gitdir that starts with ~ is relative to the checkout, as git reads it: only a leading / makes a path absolute,
# and git never expands $HOME there. The admin dir sits at wt/~/admin, its commondir absolute.
gi_root="$G/identity/tilde"; gi_fixture "$gi_root"
mkdir "$gi_root/wt/~"
mv "$gi_root/repo/.git/worktrees/wt" "$gi_root/wt/~/admin"
printf '%s\n' "$gi_root/repo/.git" >"$gi_root/wt/~/admin/commondir"
printf 'gitdir: ~/admin\n' >"$gi_root/wt/.git"
mkdir -p "$gi_root/repo/.git/info"; printf '/~/\n' >>"$gi_root/repo/.git/info/exclude"
gi_head=$(git -C "$gi_root/wt" rev-parse HEAD 2>/dev/null)
case "$(git -C "$gi_root/wt" rev-parse --absolute-git-dir 2>/dev/null)" in
  *"/wt/~/admin") gi_seen=yes ;;
  *) gi_seen=no ;;
esac
check "git: git itself reads gitdir: ~/admin relative to the checkout, which is clean there" "yes|0" \
  "$gi_seen|$(git -C "$gi_root/wt" status --porcelain 2>/dev/null | grep -c .)"
GO=$("$GT" dirs "$gi_root/wt")
check "  and MMGitDirsOf reads it relative to the checkout too, never under \$HOME" "True|True" \
  "$(printf '%s' "$GO" | json "str((j['dirs'] or {}).get('gitDir', '').endswith('/wt/~/admin'))+'|'+str((j['dirs'] or {}).get('common', '').endswith('/repo/.git'))")"
GO=$("$GT" fresh "$gi_root/wt")
check "  and the pinned fresh read answers that checkout's own facts" "wt|0|0|0|$gi_head" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [(j['fresh'] or {}).get('branch'), (j['fresh'] or {}).get('dirty'), (j['fresh'] or {}).get('untracked'), j['stats'].get('freshUnverified', 0), (j['fresh'] or {}).get('head')])")"

# Step 3: the walk lists each name with its identity, and a fresh read compares against it, F3, F6 and F8. Each change
# below leaves a checkout git itself reads whole, back-pointer and all, so only the walk's identity tells it is another.
gi_relisted() { printf '%s' "$GO" | json "'|'.join(str(x) for x in [j['landed'], j['fresh'], j['unverified'], j['changedSinceWalk'], j['keptSame'], j['othersSame'], j['walked']])"; }
gi_again() { printf '%s' "$GO" | json "'|'.join(str(x) for x in [(j['again'] or {}).get('branch'), j['unverifiedAfter'], j['changedAfter']])"; }

gi_root="$G/identity/readd"; gi_fixture "$gi_root"
GO=$("$GT" relisted "$gi_root" "$gi_root/wt" readd "$gi_root/other")
check "git: a worktree removed after the walk and another repo's added at the same path reads unknown, changed since it was listed" \
  "True|None|1|1|True|True|True" "$(gi_relisted)"
check "  and the walk it asks for lists the new checkout, whose fresh read answers that repo's branch" "relisted|1|1" "$(gi_again)"

gi_root="$G/identity/prune"; gi_fixture "$gi_root"
GO=$("$GT" relisted "$gi_root" "$gi_root/wt" prune "$gi_root/repo")
check "git: git worktree prune and add at the same path after the walk, a new admin dir with the same text, reads unknown" \
  "True|None|1|1|True|True|True" "$(gi_relisted)"
check "  and after the next walk it is known again, on its own branch and HEAD" "wt|1|1|True" \
  "$(gi_again)|$(printf '%s' "$GO" | json "str((j['again'] or {}).get('head') == j['beforeHead'])")"

gi_root="$G/identity/relink"; mkdir -p "$gi_root/one" "$gi_root/two"
gq init -q "$gi_root/one/repo"; gc "$gi_root/one/repo" a.txt a a
gq -C "$gi_root/one/repo" worktree add -q -b wt "$gi_root/one/wt" main
gq init -q "$gi_root/two/repo"; gc "$gi_root/two/repo" b.txt b b
gq -C "$gi_root/two/repo" worktree add -q -b far "$gi_root/two/wt" main
ln -s "$gi_root/one" "$gi_root/link"
GO=$("$GT" relisted "$gi_root/one:$gi_root/two:$gi_root/link" "$gi_root/link/wt" link "$gi_root/two")
check "git: a root link pointed at another folder after the walk reads its checkout name unknown, and every other name keeps its facts" \
  "True|None|1|1|True|True|True" "$(gi_relisted)"
check "  and the next walk lists the name with the checkout the link now leads to" "far|1|1" "$(gi_again)"

# Step 4: facts are kept per folder, under the folder key every name of it maps to, F7, and each cached value carries
# the identity it was read for, F9. One folder under a root, under a root that is a link to it, and, where this Mac
# has it, under the firmlink form /System/Volumes/Data of the first, whose real path text differs from the others.
gi_root="$G/identity/alias"; mkdir -p "$gi_root/one"
gq init -q "$gi_root/one/repo"; gc "$gi_root/one/repo" a.txt a a
gq -C "$gi_root/one/repo" worktree add -q -b wt "$gi_root/one/wt" main
ln -s "$gi_root/one" "$gi_root/link"
gi_roots="$gi_root/one:$gi_root/link"; gi_firm=False; gi_fresh="$gi_root/link/wt"
if [ -d "/System/Volumes/Data$gi_root/one" ] && [ "/System/Volumes/Data$gi_root/one" -ef "$gi_root/one" ]; then
  gi_roots="$gi_roots:/System/Volumes/Data$gi_root/one"; gi_firm=True; gi_fresh="/System/Volumes/Data$gi_root/one/wt"
fi
GO=$("$GT" aliased "$gi_roots" "$gi_root/one/wt" "$gi_fresh")
check "git: one folder under a root, a root that is a link and its firmlink form keeps one facts entry for every name" \
  "True|True|$gi_firm|1" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [len(j['names']) >= 2, any(n.endswith('/alias/link/wt') for n in j['names']), any(n.startswith('/System/Volumes/Data/') for n in j['names']), j['objects']])")"
check "  and a fresh read through one name runs git status once, and every name reads its answer from the index" \
  "True|1|1|True|0" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [j['namesUnique'], j['fresh'], j['statusRuns'], j['seen'] == len(j['names']), j['unverified']])")"
check "  and withFreshGit:of: hands it to exactly those names, each once, with every path kept as it was" "True|True|True" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [j['reached'] == j['names'], j['samePaths'], j['handedUnique']])")"
check "  and the git cache holds one entry for the folder" 1 \
  "$(json "sum(1 for k in j if '/identity/alias/' in k and k.endswith('/wt'))" <"$MINMACS_HOME/git.json")"
# The status is dropped by the folder key too: a drop through one name while a read through another has run git
# status, then a read through the first name that keeps the new count. The older read keeps nothing over it.
GO=$("$GT" keyed "$gi_roots" "$gi_root/one/wt" "$gi_fresh")
check "git: a status drop through one name of a folder is not undone by a read through another that ran git before it" \
  "True|1|None|1|1" \
  "$(printf '%s' "$GO" | json "'|'.join(str(x) for x in [j['landed'], j['first'], j['second'], j['path'], j['other']])")"

gi_root="$G/identity/saved"; gi_fixture "$gi_root"
for gi_n in 1 2 3; do printf 'x\n' >"$gi_root/wt/untracked-$gi_n.txt"; done
"$GT" facts "$gi_root" >/dev/null
gi_saved() { printf '%s' "$GO" | json "'|'.join(str(x) for x in [j['listed'], (j['shown'] or {}).get('untracked'), j['runsHeld'], (j['after'] or {}).get('branch'), (j['after'] or {}).get('untracked')])"; }
GO=$("$GT" saved "$gi_root" "$gi_root/wt")
check "git: the next launch shows the facts the last one cached for an unchanged folder, before git runs" \
  "True|3|0|wt|3" "$(gi_saved)"
rm -rf "$gi_root/wt"; gq -C "$gi_root/repo" worktree prune; gq -C "$gi_root/repo" worktree add -q "$gi_root/wt" wt
GO=$("$GT" saved "$gi_root" "$gi_root/wt")
check "git: a folder replaced while MinMacs was not running drops its saved facts, which are not shown" \
  "True|None|0|wt|0" "$(gi_saved)"

# Step 5: a removal compares the identity its fresh read answered for with the live one before git moves the checkout
# and again right before git worktree remove, F11. Each change leaves a clean checkout at the same HEAD and branch,
# back-pointer and all, which every check before step 5 lets go: only the identity tells it is another .git or admin dir.
gi_removed() { printf '%s' "$GO" | json "'|'.join(str(x) for x in [j['landed'], j['identity'], j['removed'], j['error'], j['gone'], j['keptHead'], j['listed']])"; }
gi_kept="cannot verify: it is not the checkout its git facts were read for"
gi_root="$G/identity/remove-none"; gi_fixture "$gi_root"
GO=$("$GT" removed "$gi_root" "$gi_root/wt" none)
check "git: a removal of the very checkout its fresh read answered for goes through" \
  "True|True|True|None|True|False|False" "$(gi_removed)"
gi_root="$G/identity/remove-gitfile"; gi_fixture "$gi_root"
GO=$("$GT" removed "$gi_root" "$gi_root/wt" gitfile)
check "git: a .git written again and renamed over after the fresh read, the same text, refuses the removal and keeps it" \
  "True|True|False|$gi_kept|False|True|True" "$(gi_removed)"
gi_root="$G/identity/remove-prune"; gi_fixture "$gi_root"
GO=$("$GT" removed "$gi_root" "$gi_root/wt" prune)
check "git: git worktree prune and add at the same path after the fresh read refuses the removal and keeps it" \
  "True|True|False|$gi_kept|False|True|True" "$(gi_removed)"

# Section 4: each fresh read that answers unknown writes a row to the log, MMLogUnverifiedTable, and nothing else. A
# new admin dir at the same text while the walk it asks for waits: three unknown reads in a row write one row between
# them, so a caller that asks again and again cannot fill the log, and a read that answers writes none.
gi_root="$G/identity/logged"; gi_fixture "$gi_root"
GO=$("$GT" logged "$gi_root" "$gi_root/wt")
check "git: a fresh read that answers writes no row to the log" "True|wt|0" \
  "$(gi_field landed)|$(gi_field known)|$(gi_field loggedKnown)"
check "  and three unknown reads in a row, each changed since the walk, write one row between them" "nil,nil,nil|3|3|1" \
  "$(gi_field unknown)|$(gi_field unverified)|$(gi_field changedSinceWalk)|$(gi_field logged)"
check "  and the row names the path asked for, unknown and why, and holds nothing else" \
  "['workforest|unknown|changed-since-walk|name|path,why']" "$(gi_field rows)"
check "  and once the walk lists the new admin dir, a fresh read answers and writes no row" "wt|1" \
  "$(gi_field again)|$(gi_field loggedAfter)"
