# Delete merged worktrees permanently: the one removal that keeps no way back. Sourced by test/workforest.sh once $MM
# and $WF are built, inside its fixtures: a repo of its own with a bare origin, under $MINMACS_ROOTS, and every removal
# names one fixture worktree by its path. Each case shows the delete for good happens only when every condition holds,
# and that anything less keeps a way back or keeps the worktree:
#   clean     merged by a fast-forward and pushed, with only node_modules ignored: deleted for good, and Undo makes it again
#   untr      merged, with an untracked file: kept
#   unp       merged, then a commit on no remote: kept
#   stale     merged into the local main and origin/main as this repo last heard it, but not on the remote: a way back
#   sq        squash-merged, its branch pushed: no ancestry, so a way back
#   nm        pushed and not merged: a way back
#   kp        merged, and kept by the person: kept
#   rn, rx    merged, in a CI runner's work folder, by its name and by the runner's .runner file: never touched
#   slot      merged, and a live process names its folder, as a pilot's dispatcher does: never touched while it runs
#   race      merged, and a commit lands between the proof and the delete: a way back, with a bundle of that commit
#   off       merged and clean, with the setting off: a way back
#   ks        merged, with an ignored keystore alone in a tracked build folder: no cache, so a way back that saves it
#   amend     merged, with a commit amended away that only the reflog remembers: a way back
#   pq        squash-merged, and a fake gh says its pull request was merged at exactly this HEAD: deleted for good
#   pm, pc, pu squash-merged, and the pull request was merged at an older head, closed, or GitHub is out of reach: a way back
#   pl        never merged, and a fake gh says it was: git's own merge of it into main must change nothing, so a way back
# The one process this file starts is a perl that sleeps and names the slot worktree, and only that pid is stopped.
echo "== deleted for good: a merged worktree, proven right before it goes"
fg_o="$wf/fg-origin.git"; FB="$wf/code/fg"; FW="$wf/code/fg.worktrees"
mkdir -p "$FW"
export GIT_AUTHOR_DATE="2025-01-01T12:00:00" GIT_COMMITTER_DATE="2025-01-01T12:00:00"
G init -q --bare "$fg_o"
G clone -q "$fg_o" "$FB" 2>/dev/null
( cd "$FB" && printf 'node_modules/\n.env\n' >.gitignore && echo one >a.txt && G add -A && G commit -qm first && G push -q origin main 2>/dev/null )
fg_wt() { G -C "$FB" worktree add -q -b "$1" "${2:-$FW/$1}" main 2>/dev/null; }
fg_commit() { ( cd "$FW/$1" && echo "$2" >"$1-$2.txt" && G add -A && G commit -qm "$1 $2" ); }
fg_push() { G -C "$FW/$1" push -q -u origin "$1" 2>/dev/null; }
fg_merge() { G -C "$FB" merge -q --ff-only "$1" && G -C "$FB" push -q origin main 2>/dev/null; }
fg_age() { find "$1" -exec touch -h -t 202501011200 {} +; }
# One expression on the newest remove record r, from Core's restore list.
fg_last() { "$MM" restore --list --json --limit 6 | json "(lambda r: $1)([r for r in j['records'] if r['kind'] == 'remove'][0])"; }
fg_rid() { fg_last "r['rid']"; }

fg_wt clean; fg_commit clean 1; fg_push clean; fg_merge clean
mkdir -p "$FW/clean/node_modules/pkg"; echo x >"$FW/clean/node_modules/pkg/index.js"
FG_CLEAN=$(G -C "$FW/clean" rev-parse HEAD)
fg_wt untr; fg_commit untr 1; fg_push untr; fg_merge untr; echo new >"$FW/untr/new.txt"
fg_wt unp; fg_commit unp 1; fg_push unp; fg_merge unp; fg_commit unp 2
fg_wt sq; fg_commit sq 1; fg_commit sq 2; fg_push sq
( cd "$FB" && G merge -q --squash sq >/dev/null && G commit -qm "squashed sq" && G push -q origin main 2>/dev/null )
fg_wt nm; fg_commit nm 1; fg_push nm
fg_wt kp; fg_commit kp 1; fg_push kp; fg_merge kp
fg_wt rn "$wf/code/actions-runners/fixture-runner/_work/rn"
mkdir -p "$wf/code/runner-two"; echo '{}' >"$wf/code/runner-two/.runner"; fg_wt rx "$wf/code/runner-two/_work/rx"
fg_wt slot
fg_wt race; fg_commit race 1; fg_push race; fg_merge race
fg_wt off; fg_commit off 1; fg_push off; fg_merge off
# ks: a tracked build folder with an ignored keystore git lists alone. amend: a commit amended before it was pushed.
printf '*.keystore\n' >>"$FB/.git/info/exclude"
fg_wt ks; ( cd "$FW/ks" && mkdir -p build && echo keep >build/keep.txt && G add -A && G commit -qm "ks build" ); fg_push ks; fg_merge ks
echo secret >"$FW/ks/build/release.keystore"
fg_wt amend; fg_commit amend 1; ( cd "$FW/amend" && echo changed >amend-1.txt && G commit -qa --amend -m "amend 1, amended" ); fg_push amend; fg_merge amend
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
for d in "$FW"/* "$wf/code/actions-runners/fixture-runner/_work/rn" "$wf/code/runner-two/_work/rx"; do fg_age "$d"; done
L=$("$WF" list --json)
fg_get() { echo "$L" | json "[t$2 for t in j['trees'] if t['path'].endswith('/$1')][0]"; }
check "deleted for good: the fixtures: clean merged by ancestry, sq squash-merged, nm not merged" "ancestor 0 0|squash 0|None 0" \
  "$(fg_get clean "['merged']") $(fg_get clean "['unpushed']") $(fg_get clean "['stashes']")|$(fg_get sq "['merged']") $(fg_get sq "['unpushed']")|$(fg_get nm "['merged']") $(fg_get nm "['unpushed']")"

echo "-- merged and clean: deleted for good"
check "deleted for good: the setting is on by default" "True False" "$("$MM" trees delete-merged --json | json "'%s %s' % (j['deleteMerged'], j['dryRun'])")"
check "deleted for good: the dry run says it is proven when it runs, and asks no remote" yes \
  "$("$WF" remove "$FW/clean" --dry-run 2>/dev/null | grep -q 'proven merged into main on the remote and holds nothing else when it runs, it is deleted permanently' && echo yes || echo no)"
"$WF" remove "$FW/clean" --yes >"$wf/fg-clean.txt" 2>&1;                    check "deleted for good: a merged, clean worktree is removed" "0 no no" "$? $(wf_has "$FW/clean") $(wf_has "$FW/clean/node_modules")"
check "deleted for good: the record says permanent and deleted, and its ignored caches too" "permanent True True True" \
  "$(fg_last "'%s %s %s %s' % (r['removal']['choice'], r['removal']['deleted'], r['removal']['ignored']['deleted'], r['deleted'])")"
check "deleted for good: it says plainly the code is on main at its commit" "deleted permanently; the code is on main at $(printf %.12s "$FG_CLEAN")" "$(fg_last "r['removal']['why']")"
check "deleted for good: it names the remote's tip and how to make it again" "True True" \
  "$(fg_last "'%s %s' % (r['removal']['head'] == '$FG_CLEAN' and len(r['removal']['remoteTip']) == 40, r['removal']['recreate'] == 'git -C $FB worktree add $FW/clean $FG_CLEAN')")"
check "deleted for good: no bundle and no recovery copy was taken" "False []" "$("$WF" removed --json | json "'%s %s' % (j[0]['bundle'], j[0]['saved'])")"
check "deleted for good: the removed list says for good" True "$("$WF" removed --json | json "j[0]['forGood']")"
check "deleted for good: the CLI says so, and names the restore and the git command" "1 1 1" \
  "$(grep -c "^deleted $(tilde "$FW/clean") for good, id " "$wf/fg-clean.txt") $(grep -c 'minmacs trees restore ' "$wf/fg-clean.txt") $(grep -c "worktree add $FW/clean $FG_CLEAN" "$wf/fg-clean.txt")"
G -C "$FB" rev-parse --verify -q clean >/dev/null;                          check "deleted for good: its merged branch is deleted with -d" 1 "$?"
"$WF" restore "$FW/clean" >/dev/null 2>&1;                                  check "deleted for good: Undo makes it again at its commit, from main" "0 $FG_CLEAN" "$? $(G -C "$FW/clean" rev-parse HEAD 2>/dev/null)"
check "deleted for good: and node_modules, a cache, does not come back" no "$(wf_has "$FW/clean/node_modules")"

echo "-- anything less keeps a way back"
"$WF" remove "$FW/untr" --yes >/dev/null 2>&1;                              check "merged with an untracked file: kept, and the file is there" "1 yes new" "$? $(wf_has "$FW/untr") $(cat "$FW/untr/new.txt" 2>/dev/null)"
"$WF" remove "$FW/unp" --yes >/dev/null 2>&1;                               check "merged, then a commit on no remote: kept, with the commit" "1 yes unp 2" "$? $(wf_has "$FW/unp") $(G -C "$FW/unp" log -1 --format=%s 2>/dev/null)"
"$WF" remove "$FW/sq" --yes >/dev/null 2>&1;                                check "squash-merged: removed, but keeping a way back" "0 no" "$? $(wf_has "$FW/sq")"
check "squash-merged: a squash is no proof, so the record says trash and not deleted" "trash False True" \
  "$(fg_last "'%s %s %s' % (r['removal']['choice'], r['removal']['deleted'], r['canRestore'])")"
check "squash-merged: and why it was not deleted for good" yes \
  "$(fg_last "'yes' if 'is not on main on the remote' in r['removal'].get('notForGood', '') else r")"
"$WF" restore "$FW/sq" >/dev/null 2>&1;                                     check "squash-merged: restore brings it back at its commit" "0 sq 2" "$? $(G -C "$FW/sq" log -1 --format=%s 2>/dev/null)"
"$WF" remove "$FW/nm" --yes >/dev/null 2>&1;                                check "not merged: removed, keeping a way back, and its branch kept" "0 no trash False" \
  "$? $(wf_has "$FW/nm") $(fg_last "'%s %s' % (r['removal']['choice'], r['removal']['deleted'])")"
G -C "$FB" rev-parse --verify -q nm >/dev/null;                             check "not merged: its branch is still there" 0 "$?"
"$WF" restore "$FW/nm" >/dev/null 2>&1
"$WF" remove "$FW/ks" --yes >/dev/null 2>&1;                                check "an ignored file alone in a build folder is no cache: a way back" "0 no trash" \
  "$? $(wf_has "$FW/ks") $(fg_last "r['removal']['choice']")"
check "and that file was saved first, and restore puts it back" "True 0 secret" \
  "$("$WF" removed --json | json "'build/release.keystore' in j[0]['saved']") $("$WF" restore "$FW/ks" >/dev/null 2>&1; echo $?) $(cat "$FW/ks/build/release.keystore" 2>/dev/null)"
"$WF" remove "$FW/amend" --yes >/dev/null 2>&1;                             check "a commit only the reflog remembers: a way back" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'reflog remembers' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
"$WF" keep "$FW/kp" >/dev/null
"$WF" remove "$FW/kp" --yes >"$wf/fg-kp.txt" 2>&1;                          check "kept: a worktree you keep is not removed at all" "1 yes 1" "$? $(wf_has "$FW/kp") $(grep -c 'kept by you' "$wf/fg-kp.txt")"
"$WF" keep "$FW/kp" --off >/dev/null

echo "-- never touched: a CI runner's work folder and a worktree a live process names"
check "runner: the plan keeps a runner's work folder by its name" yes \
  "$("$WF" remove "$wf/code/actions-runners/fixture-runner/_work/rn" --dry-run 2>/dev/null | grep -q "CI runner's work folder" && echo yes || echo no)"
"$WF" remove "$wf/code/actions-runners/fixture-runner/_work/rn" --yes >/dev/null 2>&1
check "runner: and remove leaves it" "1 yes" "$? $(wf_has "$wf/code/actions-runners/fixture-runner/_work/rn")"
"$WF" remove "$wf/code/runner-two/_work/rx" --yes >"$wf/fg-rx.txt" 2>&1
check "runner: a folder beside a runner's .runner file is never removed either" "1 yes 1" "$? $(wf_has "$wf/code/runner-two/_work/rx") $(grep -c "CI runner's work folder" "$wf/fg-rx.txt")"
# A process outside the folder that names it, as a slot's dispatcher does. Only this pid is ever signaled.
( ( cd "$wf" && exec perl -e 'sleep 600' "$FW/slot" ) >/dev/null 2>&1 & echo $! >"$wf/fg-slot.pid" ); fg_slot=$(cat "$wf/fg-slot.pid"); procs="$procs $fg_slot"
sleep 1
"$WF" remove "$FW/slot" --yes >"$wf/fg-slot.txt" 2>&1
check "slot: a worktree a live process names is not removed" "1 yes 1" "$? $(wf_has "$FW/slot") $(grep -c 'a running process uses it: perl' "$wf/fg-slot.txt")"
kill "$fg_slot" 2>/dev/null; wait "$fg_slot" 2>/dev/null
fg_p=""; for p in $procs; do [ "$p" = "$fg_slot" ] || fg_p="$fg_p $p"; done; procs="$fg_p"
"$WF" remove "$FW/slot" --yes >/dev/null 2>&1;                              check "slot: once that process ended, it is deleted for good" "0 no permanent" "$? $(wf_has "$FW/slot") $(fg_last "r['removal']['choice']")"

echo "-- the race: a commit lands between the proof and the delete"
# A git in front of the real one lands a commit in the worktree right after the proof's first look at the stashes,
# the proof's last step, so only the look right before the delete can see it.
fg_git=$(command -v git)
cat >"$wf/bin/racegit" <<RACE
#!/bin/sh
case " \$* " in
  *" stash list "*)
    "$fg_git" "\$@"; st=\$?
    if [ ! -e "$wf/race.landed" ]; then
      : >"$wf/race.landed"
      "$fg_git" -C "$FW/race" -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false commit -q --allow-empty -m "landed in the race" >/dev/null 2>&1
    fi
    exit \$st ;;
esac
exec "$fg_git" "\$@"
RACE
chmod +x "$wf/bin/racegit"
MINMACS_GIT="$wf/bin/racegit" "$WF" remove "$FW/race" --yes >/dev/null 2>&1; fg_x=$?
check "race: the commit landed during the removal" "yes landed in the race" "$(wf_has "$wf/race.landed") $(G -C "$FB" log -1 --format=%s race 2>/dev/null)"
check "race: it was not deleted for good, and says its HEAD moved" "0 trash False yes" \
  "$fg_x $(fg_last "'%s %s %s' % (r['removal']['choice'], r['removal']['deleted'], 'yes' if 'HEAD moved' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood'))")"
check "race: the new commit went into a git bundle, and the branch that holds it stays" "True 0" \
  "$("$WF" removed --json | json "j[0]['bundle']") $(G -C "$FB" rev-parse --verify -q race >/dev/null; echo $?)"
"$WF" restore "$FW/race" >/dev/null 2>&1;                                   check "race: restore brings it back with that commit" "0 landed in the race" "$? $(G -C "$FW/race" log -1 --format=%s 2>/dev/null)"

echo "-- the setting off, and a main the remote never got"
"$MM" trees delete-merged off --dry-run >/dev/null;                           check "setting: a dry run changes nothing" True "$("$MM" trees delete-merged --json | json "j['deleteMerged']")"
"$MM" trees delete-merged off >/dev/null;                                     check "setting: delete-merged off turns it off" False "$("$MM" trees delete-merged --json | json "j['deleteMerged']")"
"$WF" remove "$FW/off" --yes >/dev/null 2>&1;                               check "setting off: a merged, clean worktree keeps a way back" "0 no trash False" \
  "$? $(wf_has "$FW/off") $(fg_last "'%s %s' % (r['removal']['choice'], r['removal']['deleted'])")"
"$MM" trees delete-merged on >/dev/null;                                      check "setting: and on again" True "$("$MM" trees delete-merged --json | json "j['deleteMerged']")"
"$WF" restore "$FW/off" >/dev/null 2>&1
# origin/main as this repo last heard it holds the commit, so the facts say merged and pushed. The remote itself never
# got it: only ls-remote, asked right before the delete, can tell.
fg_wt stale; ( cd "$FW/stale" && echo s >s.txt && G add -A && G commit -qm "stale work" )
G -C "$FB" merge -q --ff-only stale; G -C "$FB" update-ref refs/remotes/origin/main "$(G -C "$FB" rev-parse main)"
fg_age "$FW/stale"
L=$("$WF" list --json)
check "stale: the facts say merged by ancestry and on a remote" "ancestor 0" "$(fg_get stale "['merged']") $(fg_get stale "['unpushed']")"
"$WF" remove "$FW/stale" --yes >/dev/null 2>&1;                             check "stale: removed, but keeping a way back" "0 no trash False" \
  "$? $(wf_has "$FW/stale") $(fg_last "'%s %s' % (r['removal']['choice'], r['removal']['deleted'])")"
check "stale: since its HEAD is not on main on the remote" yes "$(fg_last "'yes' if 'is not on main on the remote' in r['removal'].get('notForGood', '') else r")"
"$WF" restore "$FW/stale" >/dev/null 2>&1;                                  check "stale: and restore brings it back" "0 stale work" "$? $(G -C "$FW/stale" log -1 --format=%s 2>/dev/null)"

echo "-- squash-merged: only a pull request the forge says was merged at exactly this HEAD proves it"
# A fake gh inside the test home, as MMPulls finds one there: pr list --head <branch> prints that branch's answer from
# $wf/fgh, or fails as an unreachable GitHub would. It writes each call it gets to a log.
fg_ghd="$MINMACS_HOME/bin"; mkdir -p "$fg_ghd" "$wf/fgh"
cat >"$fg_ghd/gh" <<GH
#!/bin/sh
echo "\$*" >>"$wf/fgh/calls"
[ "\$1 \$2" = "pr list" ] || exit 2
b=""; while [ \$# -gt 0 ]; do [ "\$1" = --head ] && b=\$2; shift; done
[ -n "\$b" ] && [ -f "$wf/fgh/\$b.json" ] || { echo "could not reach GitHub" >&2; exit 1; }
cat "$wf/fgh/\$b.json"
GH
chmod +x "$fg_ghd/gh"
fg_gh() { PATH="$fg_ghd:$PATH" GH_TOKEN=fixture "$@"; }
# A branch of one commit, pushed, squash-merged into main as a pull request does, and its remote branch deleted.
fg_squash() {
  fg_wt "$1"; fg_commit "$1" 1; fg_push "$1"
  ( cd "$FB" && G merge -q --squash "$1" >/dev/null && G commit -qm "squashed $1" && G push -q origin main 2>/dev/null )
  G -C "$FB" push -q origin --delete "$1" 2>/dev/null; G -C "$FB" fetch -q --prune origin 2>/dev/null
}
fg_answer() { # branch, state, head, number: the forge's answer for that branch
  printf '[{"state": "%s", "number": %s, "headRefOid": "%s", "mergeCommit": {"oid": "%s"}, "baseRefName": "main"}]\n' \
    "$2" "$4" "$3" "$(G -C "$FB" rev-parse main)" >"$wf/fgh/$1.json"
}
# origin as a forge names it, which git reads as the fixture's bare repo, so gh is asked about github.com/fixture/fg.
G -C "$FB" config url."$fg_o".insteadOf https://github.com/fixture/fg
G -C "$FB" remote set-url origin https://github.com/fixture/fg
export GIT_AUTHOR_DATE="2025-01-01T12:00:00" GIT_COMMITTER_DATE="2025-01-01T12:00:00"
fg_squash pq; FG_PQ=$(G -C "$FW/pq" rev-parse HEAD); FG_PQ_MERGE=$(G -C "$FB" rev-parse main); fg_answer pq MERGED "$FG_PQ" 41
# pm: the pull request was merged at its first head, and a commit came after it here.
fg_squash pm; fg_answer pm MERGED "$(G -C "$FW/pm" rev-parse HEAD)" 42; ( cd "$FW/pm" && G commit -q --allow-empty -m "after the merge" )
fg_squash pc; fg_answer pc CLOSED "$(G -C "$FW/pc" rev-parse HEAD)" 43
fg_squash pu
# pl: pushed and never merged, and the forge says it was merged at its HEAD anyway. git must disagree.
fg_wt pl; fg_commit pl 1; fg_push pl; fg_answer pl MERGED "$(G -C "$FW/pl" rev-parse HEAD)" 44
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
for n in pq pm pc pu pl; do fg_age "$FW/$n"; done
L=$("$WF" list --json)
check "squash: the fixtures are squash-merged, their remote branches gone" "squash squash squash squash" \
  "$(fg_get pq "['merged']") $(fg_get pm "['merged']") $(fg_get pc "['merged']") $(fg_get pu "['merged']")"
fg_gh "$WF" remove "$FW/pq" --yes >/dev/null 2>&1;                          check "squash: merged at exactly this HEAD, says the forge: deleted for good" "0 no permanent True pull request 41" \
  "$? $(wf_has "$FW/pq") $(fg_last "'%s %s %s %s' % (r['removal']['choice'], r['removal']['deleted'], r['removal']['via'], r['removal']['pullRequest'])")"
check "squash: the record names the merge commit on main and the pull request at its head" \
  "deleted permanently; the code is on main at $(printf %.12s "$FG_PQ_MERGE"), the merge of pull request #41 at its head $(printf %.12s "$FG_PQ")" \
  "$(fg_last "r['removal']['why']")"
check "squash: and how to make it again from the forge's head of that pull request" yes \
  "$(fg_last "'yes' if r['removal']['recreate'] == 'git -C $FB fetch origin refs/pull/41/head && git -C $FB worktree add $FW/pq $FG_PQ' else r['removal']['recreate']")"
check "squash: gh was asked about origin's own repo for that branch's merged pull requests" 1 \
  "$(grep -c '^pr list --repo github.com/fixture/fg --head pq --state merged ' "$wf/fgh/calls")"
# Undo when the repo lost the commit: the forge keeps it as the pull request's head, which origin serves here.
G -C "$FB" push -q origin "$FG_PQ:refs/pull/41/head" 2>/dev/null
G -C "$FB" branch -q -D pq; G -C "$FB" reflog expire --expire=now --all; G -C "$FB" gc -q --prune=now 2>/dev/null
G -C "$FB" cat-file -e "$FG_PQ^{commit}" 2>/dev/null;                       check "squash: the repo lost its head commit" 128 "$?"
"$WF" restore "$FW/pq" >/dev/null 2>&1;                                     check "squash: Undo fetches it from the pull request and makes it again" "0 $FG_PQ" "$? $(G -C "$FW/pq" rev-parse HEAD 2>/dev/null)"
fg_gh "$WF" remove "$FW/pm" --yes >/dev/null 2>&1;                          check "squash: a commit after the merge: a way back, and it says why" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'no pull request into main was merged at this HEAD' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
check "squash: that commit went into a git bundle" True "$("$WF" removed --json | json "j[0]['bundle']")"
fg_gh "$WF" remove "$FW/pc" --yes >/dev/null 2>&1;                          check "squash: a pull request closed, not merged: a way back" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'no pull request into main was merged at this HEAD' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
fg_gh "$WF" remove "$FW/pu" --yes >/dev/null 2>&1;                          check "squash: GitHub out of reach: a way back" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'no merged pull request could be read: gh could not ask GitHub' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
fg_gh "$WF" remove "$FW/pl" --yes >/dev/null 2>&1;                          check "squash: the forge says merged, but its changes are not on main: a way back" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'not in main on the remote' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
"$WF" restore "$FW/pu" >/dev/null 2>&1;                                     check "squash: and restore brings it back from its bundle" "0 pu 1" "$? $(G -C "$FW/pu" log -1 --format=%s 2>/dev/null)"

check "deleted for good: the expert itself runs no git and lists no process for the proof" 0 \
  "$(grep -nE 'ls-remote|MMSenses|sampleNow|argsOf' Sources/Experts/WorkForest/*.m | grep -c .)"
for n in clean untr unp sq nm kp slot race off stale ks amend pq pm pc pu pl; do G -C "$FB" worktree remove --force "$FW/$n" 2>/dev/null; done
G -C "$FB" worktree remove --force "$wf/code/actions-runners/fixture-runner/_work/rn" 2>/dev/null
G -C "$FB" worktree remove --force "$wf/code/runner-two/_work/rx" 2>/dev/null
