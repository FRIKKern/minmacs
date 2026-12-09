# Delete merged worktrees permanently: the one removal that keeps no way back. Sourced by test/workforest.sh once $MM
# and $WF are built, inside its fixtures: a repo of its own with a bare origin, under $MINMACS_ROOTS, and every removal
# names one fixture worktree by its path. Only the menu's Remove after a confirm that names the worktree may delete
# for good, so the cases run that path through `_forgood <path> manual confirmed`, test/workforest/forgoodtool.m, past
# the NSAlert a test never shows. MINMACS_HOME is $wf here, so the removal wall, which keeps a test inside its home,
# lets the fixtures in $wf/code go. Each case shows the delete for good happens only when every condition holds, and
# that anything less keeps a way back or keeps the worktree:
#   who       merged and clean, asked by every caller but the confirmed menu press: a way back each time
#   clean     merged by a fast-forward and pushed, with only node_modules ignored: deleted for good, and Undo makes it again
#   untr      merged, with an untracked file: kept
#   unp       merged, then a commit on no remote: kept
#   stale     merged into the local main and origin/main as this repo last heard it, but not on the remote: a way back
#   self      origin points back to the same repo through a file URL: a way back
#   rewind    the remote rewinds main after proof: put back, with no permanent delete
#   linkfail  git renames the worktree but cannot write its backlink: put back with its links intact
#   linkoccupied  the same backlink failure with a new entry at the original path: leave the worktree staged
#   readonly  a tracked file in a readable directory that denies removal: keep the whole checkout and its links
#   unwritten the log refuses to record the paths before a delete: the worktree stays
#   big       a refused permanent delete cannot save a too-large ignored file: the worktree stays
#   sq        squash-merged, its branch pushed: no ancestry, so a way back
#   nm        pushed and not merged: a way back
#   kp        merged, and kept by the person: kept
#   rn, rx    merged, in a CI runner's work folder, by its name and by the runner's .runner file: never touched
#   slot      merged, and a live process names its folder, as a pilot's dispatcher does: never touched while it runs
#   race      merged, and a commit lands between the proof and the delete: a way back, with a bundle of that commit
#   off       merged and clean, with the setting off: a way back
#   ks        merged, with an ignored keystore alone in a tracked build folder: no cache, so a way back that saves it
#   amend     merged, with a commit amended away that only the reflog remembers: kept with both reflogs
#   kb, nk    merged, with a keystore in an ignored build folder, or in node_modules: a way back that saves the keystore
#   st, gm, rw  merged, with a stash, .gitmodules, or a ref of its own: a way back
#   op, autostash  a bisect or rebase in progress keeps its checkout and Git state
#   dt, dy, au, sw  a detached commit, a changed tracked file, a change hidden by assume-unchanged or skip-worktree: kept
#   no        merged, and its remote out of reach: a way back
#   mv        merged, and a file lands in it once it is set aside: put back where it was, and the record says failed
#   mi, mg    late ignored files and late detached commits at the final Git command
#   crash     an interruption with both write guards installed, followed by startup recovery
#   ft        merged, with main's tip on the remote not yet in the repo: fetched, then deleted for good
#   mc, db    the main checkout, and a worktree on main itself: kept by its keeps
#   nw, cw    a part of node_modules that cannot be read, and a process working inside: kept whole
#   cx        a process that starts working inside only once it is set aside: put back, kept whole
#   nr, br    repos of their own, a checkout in a tracked folder and a bare repo in a cache: kept
#   fl, ident  Git's clean filter or ident hides tracked bytes, so the checkout is kept
#   recovery-race  a detached commit arrives after the recovery snapshot, so the checkout is kept
#   inplace   writes during and after unlink survive in the tracked recovery inode
#   crash-admin  the checkout is gone but the admin directory remains, so startup makes Undo available
#   trunk2    on the remote's default branch, which no protect rule names: the proof refuses it, a way back
#   dh        a clean detached HEAD on main's tip: deleted for good, as it holds nothing of its own
# The one process this file starts is a perl that sleeps and names the slot worktree, and only that pid is stopped.
echo "== deleted for good: a merged worktree, proven right before it goes"
fg_top="$MINMACS_HOME"; export MINMACS_HOME="$wf"
fg_o="$wf/fg-origin.git"; FB="$wf/code/fg"; FW="$wf/code/fg.worktrees"
mkdir -p "$FW"
fg_git=$(command -v git)
export GIT_AUTHOR_DATE="2025-01-01T12:00:00" GIT_COMMITTER_DATE="2025-01-01T12:00:00"
G init -q --bare "$fg_o"
G clone -q "$fg_o" "$FB" 2>/dev/null
# A permanent removal can prove symlinks have no file data writable through an already-open descriptor.
printf 'one\n' >"$wf/fg-content"
( cd "$FB" && printf 'node_modules/\n.env\n' >>.git/info/exclude && ln -s "$wf/fg-content" a.txt &&
  G add -A && G commit -qm first && G push -q origin main 2>/dev/null )
fg_wt() { G -C "$FB" worktree add -q -b "$1" "${2:-$FW/$1}" main 2>/dev/null; }
fg_commit() { ( cd "$FW/$1" && ln -s "$wf/fg-content" "$1-$2.txt" && G add -A && G commit -qm "$1 $2" ); }
fg_push() { G -C "$FW/$1" push -q -u origin "$1" 2>/dev/null; }
fg_merge() { G -C "$FB" merge -q --ff-only "$1" && G -C "$FB" push -q origin main 2>/dev/null; }
fg_age() { find "$1" -exec touch -h -t 202501011200 {} +; }
# One expression on the newest remove record r, from Core's restore list.
fg_last() { "$MM" restore --list --json --limit 6 | json "(lambda r: $1)([r for r in j['records'] if r['kind'] == 'remove'][0])"; }
# Legacy removals can be imported on this call, so select the fixture by path rather than position.
fg_removed() { "$WF" removed --json | json "(lambda r: $2)([r for r in j if r['path'] == '$FW/$1'][0])"; }
# The menu's Remove after the person chose Delete for Good, or another caller: <path> [by] [confirmed|unconfirmed].
fg_forgood() { "$WF" _forgood "$1" "${2:-manual}" "${3:-confirmed}" >/dev/null 2>&1; }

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
fg_wt ks; ( cd "$FW/ks" && mkdir -p build && ln -s "$wf/fg-content" build/keep.txt && G add -A && G commit -qm "ks build" ); fg_push ks; fg_merge ks
echo secret >"$FW/ks/build/release.keystore"
fg_wt amend
( cd "$FW/amend" && echo 1 >amend-1.txt && G add -A && G commit -qm "amend 1" )
fg_amended=$(G -C "$FW/amend" rev-parse HEAD)
( cd "$FW/amend" && rm amend-1.txt && ln -s "$wf/fg-content" amend-1.txt && G commit -qa --amend -m "amend 1, amended" )
fg_push amend; fg_merge amend
# One merged, clean worktree each, then what holds it. build/ is ignored whole from here on, as a build tool ignores it.
printf 'build/\n' >>"$FB/.git/info/exclude"
for n in who kb nk st op rw no mv mi mg ft dy au sw nw cw cx br big; do fg_wt "$n"; fg_commit "$n" 1; fg_push "$n"; fg_merge "$n"; done
python3 - "$FW/big/.env" <<'FILE'
import sys
with open(sys.argv[1], "wb") as ignored:
    ignored.truncate(21 * 1024 * 1024)
FILE
mkdir -p "$FW/nw/node_modules/pkg" "$FW/nw/node_modules/locked"; echo x >"$FW/nw/node_modules/pkg/index.js"
for n in mi mg; do mkdir -p "$FW/$n/node_modules/pkg"; echo x >"$FW/$n/node_modules/pkg/index.js"; done
# nr: a repo of its own inside a tracked folder, which git status skips. fl: a notebook whose filter is set just for its refusal test below.
fg_wt nr; ( cd "$FW/nr" && mkdir -p docs && echo r >docs/readme.txt && G add -A && G commit -qm "nr docs" ); fg_push nr
( cd "$FW/nr/docs" && G init -q . 2>/dev/null && echo i >i.txt && G add i.txt && G commit -qm "inner work" )
mkdir -p "$FW/br/node_modules/pkg"
G clone -q --bare "$fg_o" "$FW/br/node_modules/pkg/repo.git"
fg_br=$(G --git-dir="$FW/br/node_modules/pkg/repo.git" commit-tree "$FG_CLEAN^{tree}" -p "$FG_CLEAN" -m "bare repo only")
G --git-dir="$FW/br/node_modules/pkg/repo.git" update-ref refs/heads/only-here "$fg_br"
fg_wt fl; ( cd "$FW/fl" && printf '{"cells": [], "outputs": "EMPTY OUTPUT"}\n' >nb.ipynb && G add -A && G commit -qm "fl notebook" ); fg_push fl
mkdir -p "$FW/kb/build/outputs"; echo secret >"$FW/kb/build/outputs/release.keystore"; echo x >"$FW/kb/build/app.bin"
mkdir -p "$FW/nk/node_modules/pkg"; echo secret >"$FW/nk/node_modules/pkg/release.keystore"
( cd "$FW/st" && rm st-1.txt && ln -s stashed st-1.txt && G stash -q )
( cd "$FW/op" && G bisect start >/dev/null 2>&1 )
G -C "$FW/rw" update-ref refs/worktree/keep HEAD
G -C "$FB" worktree add -q --detach "$FW/dt" main 2>/dev/null
( cd "$FW/dt" && echo d >dt.txt && G add -A && G commit -qm "dt only here" )
rm "$FW/dy/a.txt"; echo changed >"$FW/dy/a.txt"
G -C "$FW/au" update-index --assume-unchanged a.txt; rm "$FW/au/a.txt"; echo hidden >"$FW/au/a.txt"
G -C "$FW/sw" update-index --skip-worktree a.txt; rm "$FW/sw/a.txt"; echo hidden >"$FW/sw/a.txt"
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
for d in "$FW"/* "$wf/code/actions-runners/fixture-runner/_work/rn" "$wf/code/runner-two/_work/rx"; do fg_age "$d"; done
L=$("$WF" list --json)
fg_get() { echo "$L" | json "[t$2 for t in j['trees'] if t['path'].endswith('/$1')][0]"; }
check "deleted for good: the fixtures: clean merged by ancestry, sq squash-merged, nm not merged" "ancestor 0 0|squash 0|None 0" \
  "$(fg_get clean "['merged']") $(fg_get clean "['unpushed']") $(fg_get clean "['stashes']")|$(fg_get sq "['merged']") $(fg_get sq "['unpushed']")|$(fg_get nm "['merged']") $(fg_get nm "['unpushed']")"

echo "-- merged and clean: deleted for good"
check "deleted for good: the setting is on by default" "True False" "$("$MM" trees delete-merged --json | json "'%s %s' % (j['deleteMerged'], j['dryRun'])")"
check "deleted for good: the dry run says only a confirmed menu press may, and asks no remote" yes \
  "$("$WF" remove "$FW/clean" --dry-run 2>/dev/null | grep -q 'Removed from the menu with Delete for Good confirmed, and still proven merged into main on the remote with nothing else in it, it is deleted permanently' && echo yes || echo no)"
# The branch moves away and back at the final command, after the proof's reflog check.
fg_intervening=$(G -C "$FB" commit-tree "$FG_CLEAN^{tree}" -p "$FG_CLEAN" -m 'only in the shared reflog')
cat >"$wf/bin/refloggit" <<REFLOG
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".clean.minmacs-deleting-*)
    "$fg_git" -C "$FB" update-ref refs/heads/clean "$fg_intervening" "$FG_CLEAN" &&
    "$fg_git" -C "$FB" update-ref refs/heads/clean "$FG_CLEAN" "$fg_intervening" || exit 2 ;;
esac
exec "$fg_git" "\$@"
REFLOG
chmod +x "$wf/bin/refloggit"
MINMACS_GIT="$wf/bin/refloggit" fg_forgood "$FW/clean";                                                     check "deleted for good: a merged, clean worktree, confirmed in the menu, is removed" "0 no no" "$? $(wf_has "$FW/clean") $(wf_has "$FW/clean/node_modules")"
check "deleted for good: the record says permanent and deleted, and its ignored caches too" "permanent True True True" \
  "$(fg_last "'%s %s %s %s' % (r['removal']['choice'], r['removal']['deleted'], r['removal']['ignored']['deleted'], r['deleted'])")"
check "deleted for good: it says plainly the code is on main at its commit" "deleted permanently; the code is on main at $(printf %.12s "$FG_CLEAN")" "$(fg_last "r['removal']['why']")"
check "deleted for good: it names the remote's tip and how to make it again" "True True" \
  "$(fg_last "'%s %s' % (r['removal']['head'] == '$FG_CLEAN' and len(r['removal']['remoteTip']) == 40, r['removal']['recreate'] == 'git -C $FB worktree add $FW/clean $FG_CLEAN')")"
check "deleted for good: no bundle and no recovery copy was taken" "False []" "$(fg_removed clean "'%s %s' % (r['bundle'], r['saved'])")"
check "deleted for good: the removed list says for good" True "$(fg_removed clean "r['forGood']")"
check "deleted for good: the shared branch and its intervening reflog entry survive" "$FG_CLEAN $fg_intervening" \
  "$(G -C "$FB" rev-parse refs/heads/clean refs/heads/clean@{1} | paste -sd ' ' -)"
fg_recreated=$(G -C "$FB" rev-parse main)
cat >"$wf/bin/undogit" <<UNDOGIT
#!/bin/sh
case " \$* " in
  *" worktree add "*)
    "$fg_git" -C "$FB" update-ref refs/heads/clean "$fg_recreated" "$FG_CLEAN" &&
    "$fg_git" -C "$FB" worktree add -q "$FW/clean-busy" clean || exit 2 ;;
esac
exec "$fg_git" "\$@"
UNDOGIT
chmod +x "$wf/bin/undogit"
MINMACS_GIT="$wf/bin/undogit" "$WF" restore "$FW/clean" >/dev/null 2>&1
check "Undo creates the recorded commit when the branch moves and is checked out elsewhere" "0 $FG_CLEAN $fg_recreated 1"   "$? $(G -C "$FW/clean" rev-parse HEAD 2>/dev/null) $(G -C "$FW/clean-busy" rev-parse HEAD 2>/dev/null) $(G -C "$FW/clean" symbolic-ref --quiet HEAD >/dev/null; echo $?)"
check "deleted for good: and node_modules, a cache, does not come back" no "$(wf_has "$FW/clean/node_modules")"

echo "-- who may: only the menu's press, confirmed, with a person at the Mac"
fg_who() { # what was done, then the record's choice and why not for good, and the worktree brought back
  fg_x=$?; echo "$fg_x $(fg_last "'%s %s' % (r['removal']['choice'], 'yes' if '$1' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood'))")"
  "$WF" restore "$FW/who" >/dev/null 2>&1; fg_age "$FW/who"
}
"$WF" remove "$FW/who" --yes >/dev/null 2>&1;                               check "who: the CLI's remove keeps a way back" "0 trash yes" "$(fg_who 'only a person deletes it for good')"
"$WF" clean-up --merged --path "$FW/who" --yes >/dev/null 2>&1;             check "who: the CLI's clean-up keeps a way back" "0 trash yes" "$(fg_who 'only a person deletes it for good')"
fg_forgood "$FW/who" manual unconfirmed;                                    check "who: the menu's remove without the confirm keeps a way back" "0 trash yes" "$(fg_who 'only a person deletes it for good')"
for fg_by in cli window url migration guard; do
  fg_forgood "$FW/who" "$fg_by" confirmed;                                  check "who: $fg_by, even claiming a confirm, keeps a way back" "0 trash yes" "$(fg_who "this came from $fg_by")"
done
MINMACS_UNATTENDED=1 "$WF" _forgood "$FW/who" manual confirmed >/dev/null 2>&1
check "who: a confirmed press while the Mac runs unattended keeps a way back" "0 trash yes" "$(fg_who 'runs unattended')"

echo "-- anything less keeps a way back"
fg_forgood "$FW/untr";                                                      check "merged with an untracked file: kept, and the file is there" "1 yes new" "$? $(wf_has "$FW/untr") $(cat "$FW/untr/new.txt" 2>/dev/null)"
fg_forgood "$FW/unp";                                                       check "merged, then a commit on no remote: kept, with the commit" "1 yes unp 2" "$? $(wf_has "$FW/unp") $(G -C "$FW/unp" log -1 --format=%s 2>/dev/null)"
fg_forgood "$FW/sq";                                                        check "squash-merged: removed, but keeping a way back" "0 no" "$? $(wf_has "$FW/sq")"
check "squash-merged: a squash is no proof, so the record says trash and not deleted" "trash False True" \
  "$(fg_last "'%s %s %s' % (r['removal']['choice'], r['removal']['deleted'], r['canRestore'])")"
check "squash-merged: and why it was not deleted for good" yes \
  "$(fg_last "'yes' if 'is not on main on the remote' in r['removal'].get('notForGood', '') else r")"
"$WF" restore "$FW/sq" >/dev/null 2>&1;                                     check "squash-merged: restore brings it back at its commit" "0 sq 2" "$? $(G -C "$FW/sq" log -1 --format=%s 2>/dev/null)"
fg_forgood "$FW/nm";                                                        check "not merged: removed, keeping a way back, and its branch kept" "0 no trash False" \
  "$? $(wf_has "$FW/nm") $(fg_last "'%s %s' % (r['removal']['choice'], r['removal']['deleted'])")"
G -C "$FB" rev-parse --verify -q nm >/dev/null;                             check "not merged: its branch is still there" 0 "$?"
"$WF" restore "$FW/nm" >/dev/null 2>&1
fg_forgood "$FW/ks";                                                        check "an ignored file alone in a build folder is no cache: a way back" "0 no trash" \
  "$? $(wf_has "$FW/ks") $(fg_last "r['removal']['choice']")"
check "and that file was saved first, and restore puts it back" "True 0 secret" \
  "$(fg_removed ks "'build/release.keystore' in r['saved']") $("$WF" restore "$FW/ks" >/dev/null 2>&1; echo $?) $(cat "$FW/ks/build/release.keystore" 2>/dev/null)"
fg_forgood "$FW/amend";                                                     check "a commit only the reflog remembers keeps the checkout" "1 yes" "$? $(wf_has "$FW/amend")"
check "the amended-away commit is recoverable from both reflogs with its original contents" "1 1 1" \
  "$(G -C "$FW/amend" reflog show --format=%H HEAD | grep -Fxc "$fg_amended") $(G -C "$FB" reflog show --format=%H refs/heads/amend | grep -Fxc "$fg_amended") $(G -C "$FW/amend" show "$fg_amended:amend-1.txt")"
"$WF" keep "$FW/kp" >/dev/null
"$WF" _forgood "$FW/kp" manual confirmed >"$wf/fg-kp.txt" 2>&1;                          check "kept: a worktree you keep is not removed at all" "1 yes 1" "$? $(wf_has "$FW/kp") $(grep -c 'kept by you' "$wf/fg-kp.txt")"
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
"$WF" _forgood "$FW/slot" manual confirmed >"$wf/fg-slot.txt" 2>&1
check "slot: a worktree a live process names is not removed" "1 yes 1" "$? $(wf_has "$FW/slot") $(grep -c 'a running process uses it: perl' "$wf/fg-slot.txt")"
kill "$fg_slot" 2>/dev/null; wait "$fg_slot" 2>/dev/null
fg_p=""; for p in $procs; do [ "$p" = "$fg_slot" ] || fg_p="$fg_p $p"; done; procs="$fg_p"
fg_forgood "$FW/slot";                                                      check "slot: once that process ended, it is deleted for good" "0 no permanent" "$? $(wf_has "$FW/slot") $(fg_last "r['removal']['choice']")"

echo "-- the race: a commit lands between the proof and the delete"
# A git in front of the real one lands a commit in the worktree right after the proof's first look at the stashes,
# the proof's last step, so only the look right before the delete can see it.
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
MINMACS_GIT="$wf/bin/racegit" "$WF" _forgood "$FW/race" manual confirmed >/dev/null 2>&1; fg_x=$?
check "race: the commit landed during the removal" "yes landed in the race" "$([ -f "$wf/race.landed" ] && echo yes || echo no) $(G -C "$FB" log -1 --format=%s race 2>/dev/null)"
check "race: it was not deleted for good, and says its HEAD moved" "0 trash False yes" \
  "$fg_x $(fg_last "'%s %s %s' % (r['removal']['choice'], r['removal']['deleted'], 'yes' if 'HEAD moved' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood'))")"
check "race: the new commit went into a git bundle, and the branch that holds it stays" "True 0" \
  "$(fg_removed race "r['bundle']") $(G -C "$FB" rev-parse --verify -q race >/dev/null; echo $?)"
"$WF" restore "$FW/race" >/dev/null 2>&1;                                   check "race: restore brings it back with that commit" "0 landed in the race" "$? $(G -C "$FW/race" log -1 --format=%s 2>/dev/null)"

echo "-- the setting off, and a main the remote never got"
"$MM" trees delete-merged off --dry-run >/dev/null;                           check "setting: a dry run changes nothing" True "$("$MM" trees delete-merged --json | json "j['deleteMerged']")"
"$MM" trees delete-merged off >/dev/null;                                     check "setting: delete-merged off turns it off" False "$("$MM" trees delete-merged --json | json "j['deleteMerged']")"
fg_forgood "$FW/off";                                                     check "setting off: a merged, clean worktree keeps a way back" "0 no trash False" \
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
fg_forgood "$FW/stale";                                                     check "stale: removed, but keeping a way back" "0 no trash False" \
  "$? $(wf_has "$FW/stale") $(fg_last "'%s %s' % (r['removal']['choice'], r['removal']['deleted'])")"
check "stale: since its HEAD is not on main on the remote" yes "$(fg_last "'yes' if 'is not on main on the remote' in r['removal'].get('notForGood', '') else r")"
"$WF" restore "$FW/stale" >/dev/null 2>&1;                                  check "stale: and restore brings it back" "0 stale work" "$? $(G -C "$FW/stale" log -1 --format=%s 2>/dev/null)"

# Advance a detached checkout after the recovery snapshot and the first recoverable check.
fg_wt recovery-race
G -C "$FW/recovery-race" checkout -q --detach
fg_age "$FW/recovery-race"
cat >"$wf/bin/recoveryracegit" <<RECOVERYRACE
#!/bin/sh
case " \$* " in
  *" worktree move $FW/recovery-race "*)
    "$fg_git" -C "$FW/recovery-race" -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false commit --allow-empty -qm 'detached after recovery snapshot' || exit 2 ;;
esac
exec "$fg_git" "\$@"
RECOVERYRACE
chmod +x "$wf/bin/recoveryracegit"
J=$(MINMACS_GIT="$wf/bin/recoveryracegit" "$WF" _forgood "$FW/recovery-race" manual unconfirmed); fg_x=$?
check "recoverable removal checks the recorded OID again after staging" "1 yes detached after recovery snapshot"   "$fg_x $(echo "$J" | json "'yes' if 'HEAD moved since recovery was saved' in j['error'] else j['error']") $(G -C "$FW/recovery-race" log -1 --format=%s)"

echo "-- origin must be a separate repository, and its proof must still hold after the move"
fg_wt self; fg_commit self 1
G -C "$FB" merge -q --ff-only self
G -C "$FB" update-ref refs/remotes/origin/main "$(G -C "$FB" rev-parse main)"
ln -s "$FB" "$wf/fg-self"
G -C "$FB" remote set-url origin "file://$wf/fg-self"
fg_age "$FW/self"
J=$("$WF" _forgood "$FW/self" manual confirmed); fg_x=$?
check "self: another name for the local repo cannot prove a remote merge" "0 trash yes" \
  "$fg_x $(if [ "$fg_x" = 0 ]; then fg_last "'%s %s' % (r['removal']['choice'], 'yes' if 'origin does not name a separate repository' in r['removal'].get('notForGood', '') else r)"; else echo "$J" | json "j['error']"; fi)"
"$WF" restore "$FW/self" >/dev/null 2>&1
check "self: Undo brings back the commit that never reached the remote" "0 self 1" "$? $(G -C "$FW/self" log -1 --format=%s)"
G -C "$FB" remote set-url origin "$fg_o"
# Reset the local main and its tracking ref to the true remote tip before the rewind test.
G -C "$FB" fetch -q origin 2>/dev/null
G -C "$FB" reset -q --hard origin/main
fg_wt rewind; fg_commit rewind 1; fg_push rewind; fg_merge rewind; fg_age "$FW/rewind"
fg_tip=$(G -C "$FW/rewind" rev-parse HEAD)
fg_parent=$(G -C "$FW/rewind" rev-parse HEAD^)
cat >"$wf/bin/rewindgit" <<REWIND
#!/bin/sh
case " \$* " in
  *" worktree move "*)
    "$fg_git" "\$@" || exit \$?
    if [ ! -e "$wf/rewind.landed" ]; then
      "$fg_git" --git-dir="$fg_o" update-ref refs/heads/main "$fg_parent" "$fg_tip" || exit \$?
      : >"$wf/rewind.landed"
    fi
    exit 0 ;;
esac
exec "$fg_git" "\$@"
REWIND
chmod +x "$wf/bin/rewindgit"
MINMACS_GIT="$wf/bin/rewindgit" "$WF" _forgood "$FW/rewind" manual confirmed > /dev/null 2>"$wf/rewind.err"; fg_x=$?
check "rewind: if origin/main rewinds after proof, the moved worktree goes back" "1 yes yes $fg_tip" \
  "$fg_x $([ -f "$wf/rewind.landed" ] && echo yes || echo no) $(grep -q 'default branch on origin changed' "$wf/rewind.err" && echo yes || echo no) $(G -C "$FW/rewind" rev-parse HEAD)"
check "rewind: the record says failed and never says deleted" "failed permanent False" \
  "$(fg_last "'%s %s %s' % (r['state'], r['removal']['choice'], r['removal']['deleted'])")"
[ ! -f "$wf/rewind.landed" ] || G --git-dir="$fg_o" update-ref refs/heads/main "$fg_tip" "$fg_parent"

# Refuse Git's actual backlink write after its rename. An empty directory at the old path tests the exclusive rename.
for fg_case in linkfail linkoccupied; do
  fg_wt "$fg_case"; fg_age "$FW/$fg_case"
  fg_original="$FW/$fg_case"
  fg_link_dir=$(G -C "$fg_original" rev-parse --absolute-git-dir)
  fg_link_head=$(G -C "$fg_original" rev-parse HEAD)
  cat >"$wf/bin/linkfailgit" <<LINKFAIL
#!/bin/sh
case " \$* " in
  *" worktree move $fg_original "*)
    for aside do :; done
    chmod a-w "$fg_link_dir/gitdir" || exit 2
    "$fg_git" "\$@"; st=\$?
    chmod u+w "$fg_link_dir/gitdir" || exit 2
    if [ "\$st" -ne 0 ] && [ ! -e "$fg_original" ] && [ -d "\$aside" ] &&
       [ "\$(cat "$fg_link_dir/gitdir")" = "$fg_original/.git" ]; then
      if [ "$fg_case" = linkoccupied ]; then
        mkdir "$fg_original" && stat -f %i "$fg_original" >"$wf/$fg_case.replacement" || exit 2
      fi
      printf '%s\n' "\$aside" >"$wf/$fg_case.landed"
    fi
    exit "\$st" ;;
esac
exec "$fg_git" "\$@"
LINKFAIL
  chmod +x "$wf/bin/linkfailgit"
  J=$(MINMACS_UNATTENDED=0 MINMACS_GIT="$wf/bin/linkfailgit" "$WF" _forgood "$fg_original" manual menu 2>"$wf/$fg_case.err"); fg_x=$?
  fg_aside=$(cat "$wf/$fg_case.landed" 2>/dev/null)
  check "$fg_case: Git failed after the rename and logged the reason internally" "1 yes 1" \
    "$fg_x $([ -n "$fg_aside" ] && echo yes || echo no) $(grep -c 'git worktree move refused' "$wf/$fg_case.err")"
  fg_aside=${fg_aside:-"$FW/.$fg_case-missing-staging-path"}
  check "$fg_case: the recorded action failed without deleting" "failed permanent False|it was not removed" \
    "$(fg_last "'%s %s %s' % (r['state'], r['removal']['choice'], r['removal']['deleted'])")|$(printf '%s' "$J" | json "j['error']")"
  check "$fg_case: the menu and window log reuse the existing failure wording" \
    "1 worktree Kept|fg/$fg_case: it was not removed|1 worktree kept. Fg/$fg_case: it was not removed.|Could not remove the worktree fg/$fg_case." \
    "$(printf '%s' "$J" | json "'|'.join(j[k] for k in ('noticeTitle', 'noticeText', 'noticeLine', 'failureLine'))")"
  if [ "$fg_case" = linkfail ]; then
    check "linkfail: the original worktree is back, both Git links resolve and the staging path is gone" \
      "$fg_link_head $fg_link_dir $fg_original/.git no" \
      "$(G -C "$fg_original" rev-parse HEAD 2>/dev/null) $(G -C "$fg_original" rev-parse --absolute-git-dir 2>/dev/null) $(cat "$fg_link_dir/gitdir") $(wf_has "$fg_aside")"
  else
    check "linkoccupied: the replacement directory is intact and the original worktree is still staged" \
      "$(cat "$wf/$fg_case.replacement") $fg_link_head $fg_link_dir" \
      "$(stat -f %i "$fg_original" 2>/dev/null) $(G -C "$fg_aside" rev-parse HEAD 2>/dev/null) $(G -C "$fg_aside" rev-parse --absolute-git-dir 2>/dev/null)"
    check "linkoccupied: the staging path is in the internal diagnostic" 1 \
      "$(grep -Fc "It waits at $fg_aside, since it could not go back" "$wf/$fg_case.err")"
    J=$("$WF" _recover-forgood --notice-json 2>"$wf/linkoccupied.recovery")
    check "startup reports the blocked rollback without the original or staged path" "0 True True"     \
  "$(echo "$J" | json "'%s %s %s' % (j['settled'], 'could not be put back automatically' in j['text'], 'could not be put back automatically' in j['line'] and '$FW' not in j['text'] and '$FW' not in j['line'])")"
    check "startup keeps the staging path in the diagnostic" 1 "$(grep -Fc "It waits at $fg_aside" "$wf/linkoccupied.recovery")"
  fi
done

fg_wt readonly
fg_readonly="$FW/readonly"
mkdir -p "$fg_readonly/project/readonly"
ln -s "$wf/fg-content" "$fg_readonly/project/readonly/inside.txt"
ln -s "$wf/fg-content" "$fg_readonly/project/outside.txt"
G -C "$fg_readonly" add project && G -C "$fg_readonly" commit -qm "readonly directory" && fg_merge readonly
fg_age "$fg_readonly"
chmod 0555 "$fg_readonly/project/readonly"
chmod +a 'everyone allow list,search' "$fg_readonly/project/readonly"
cp -R "$fg_readonly" "$wf/readonly-before"
fg_directory_permissions() { ls -lde "$fg_readonly" "$fg_readonly/project" "$fg_readonly/project/readonly"; }
fg_permissions=$(fg_directory_permissions)
cat >"$wf/bin/readonlygit" <<READONLY
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".readonly.minmacs-deleting-*) : >"$wf/readonly-at-remove" ;;
esac
exec "$fg_git" "\$@"
READONLY
chmod +x "$wf/bin/readonlygit"
MINMACS_GIT="$wf/bin/readonlygit" "$WF" _forgood "$fg_readonly" manual confirmed >/dev/null 2>"$wf/readonly.err"; fg_x=$?
check "readonly: removal refuses before Git can delete anything" "1 no 1" \
  "$fg_x $([ -e "$wf/readonly-at-remove" ] && echo yes || echo no) $(grep -c 'its folder permissions could not be verified' "$wf/readonly.err")"
diff -r "$wf/readonly-before" "$fg_readonly" >"$wf/readonly.diff" 2>&1
check "readonly: every checkout file has its original contents" 0 "$?"
check "readonly: mode 0555 and the directories' original modes and ACLs survive" "555 yes" \
  "$(stat -f %Lp "$fg_readonly/project/readonly" 2>/dev/null) $([ "$(fg_directory_permissions 2>/dev/null)" = "$fg_permissions" ] && echo yes || echo no)"
fg_status=$(G -C "$fg_readonly" status --porcelain 2>/dev/null); fg_x=$?
check "readonly: Git status is clean and worktree list shows the original path" "0|1" \
  "$fg_x$fg_status|$(G -C "$FB" worktree list --porcelain | grep -Fxc "worktree $fg_readonly")"
check "readonly: the record says failed and never says deleted" "failed permanent False" \
  "$(fg_last "'%s %s %s' % (r['state'], r['removal']['choice'], r['removal']['deleted'])")"
chmod u+w "$fg_readonly/project/readonly" "$wf/readonly-before/project/readonly"

fg_wt unwritten; fg_age "$FW/unwritten"
python3 - "$wf/minmacs.sqlite" <<'SQL'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as log:
    log.execute("""CREATE TRIGGER refuse_removal_paths BEFORE INSERT ON rows
                   WHEN NEW.tbl = 'undo' AND json_type(NEW.body, '$.payload.asked') = 'array'
                   BEGIN SELECT RAISE(IGNORE); END""")
SQL
"$WF" _forgood "$FW/unwritten" manual confirmed > /dev/null 2>"$wf/unwritten.err"; fg_x=$?
check "unwritten: worktree deletion requires the actual undo row on disk" "1 yes the undo record could not be written" \
  "$fg_x $(wf_has "$FW/unwritten") $(grep -o 'the undo record could not be written' "$wf/unwritten.err")"
python3 - "$wf/minmacs.sqlite" <<'SQL'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as log:
    log.execute("DROP TRIGGER refuse_removal_paths")
SQL

echo "-- every other refusal"
fg_forgood "$FW/kb";                                                        check "kb: a keystore in an ignored build folder: a way back" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'build' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
check "kb: the keystore was saved first, and restore puts it back" "True 0 secret" \
  "$(fg_removed kb "any(p in r['saved'] for p in ('build', 'build/outputs', 'build/outputs/release.keystore'))") $("$WF" restore "$FW/kb" >/dev/null 2>&1; echo $?) $(cat "$FW/kb/build/outputs/release.keystore" 2>/dev/null)"
fg_forgood "$FW/nk";                                                        check "nk: a keystore in node_modules: a way back" "0 trash yes" \
  "$? $(fg_last "r['removal']['choice']") $(fg_last "'yes' if 'node_modules/pkg/release.keystore' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood')")"
check "nk: the keystore was saved first" True "$(fg_removed nk "'node_modules/pkg/release.keystore' in r['saved']")"
fg_refused() { # name, words: removed with a way back, and the record says why not for good
  fg_forgood "$FW/$1"; fg_x=$?
  echo "$fg_x $(fg_last "'%s %s' % (r['removal']['choice'], 'yes' if '$2' in r['removal'].get('notForGood', '') else r['removal'].get('notForGood'))")"
}
J=$("$WF" _forgood "$FW/big" manual confirmed); fg_x=$?
check "big: an ignored file the recovery copy cannot save keeps the worktree" "1 yes 22020096" \
  "$fg_x $(echo "$J" | json "'yes' if 'an ignored file could not be saved' in j['error'] else j['error']") $(stat -f %z "$FW/big/.env")"
check "st: a stash on its branch: a way back" "0 trash yes" "$(fg_refused st 'it has a stash')"
check "st: and the stash is still in the repo" 1 "$(G -C "$FB" stash list | grep -c 'on st:')"
J=$("$WF" _forgood "$FW/op" manual confirmed); fg_x=$?
check "op: a bisect in progress keeps the operation and checkout" "1 yes yes"   "$fg_x $(wf_has "$FW/op") $(echo "$J" | json "'yes' if 'a git operation is in progress in it' in j['error'] else j['error']")"
check "rw: a ref of its own: a way back" "0 trash yes" "$(fg_refused rw 'it holds refs of its own')"
G -C "$FB" remote set-url origin "$wf/nowhere.git"
check "no: its remote out of reach: a way back" "0 trash yes" "$(fg_refused no 'the remote origin did not answer')"
G -C "$FB" remote set-url origin "$fg_o"
"$WF" _forgood "$FW/dt" manual confirmed >/dev/null 2>&1;                  check "dt: detached with a commit no branch holds: kept, with the commit" "1 dt only here" "$? $(G -C "$FW/dt" log -1 --format=%s 2>/dev/null)"
"$WF" _forgood "$FW/dy" manual confirmed >/dev/null 2>&1;                  check "dy: a changed tracked file: kept, with the change" "1 changed" "$? $(tail -1 "$FW/dy/a.txt" 2>/dev/null)"
"$WF" _forgood "$FW/au" manual confirmed >"$wf/fg-au.txt" 2>&1;            check "au: a change assume-unchanged hides: kept by any removal, with the change" "1 hidden 1" \
  "$? $(tail -1 "$FW/au/a.txt" 2>/dev/null) $(grep -c 'hides its changes' "$wf/fg-au.txt")"
"$WF" remove "$FW/sw" --yes >/dev/null 2>&1;                               check "sw: a change skip-worktree hides: kept by the CLI's remove too, with the change" "1 hidden" "$? $(tail -1 "$FW/sw/a.txt" 2>/dev/null)"
# nw: a part of node_modules that cannot be read may hold a secret, so the walk fails closed and nothing goes.
chmod 000 "$FW/nw/node_modules/locked"
"$WF" _forgood "$FW/nw" manual confirmed >"$wf/fg-nw.txt" 2>&1;            check "nw: a node_modules part that cannot be read: kept whole" "1 yes 1" \
  "$? $(wf_has "$FW/nw/node_modules/pkg") $(grep -c 'could not all be checked' "$wf/fg-nw.txt")"
chmod 755 "$FW/nw/node_modules/locked"
# cw: a process whose working folder is inside, started from there. Only this pid is ever signaled.
( ( cd "$FW/cw" && exec perl -e 'sleep 600' ) >/dev/null 2>&1 & echo $! >"$wf/fg-cw.pid" ); fg_cw=$(cat "$wf/fg-cw.pid"); procs="$procs $fg_cw"
sleep 1
"$WF" _forgood "$FW/cw" manual confirmed >/dev/null 2>&1;                  check "cw: a process working inside it: kept" "1 yes" "$? $(wf_has "$FW/cw")"
kill "$fg_cw" 2>/dev/null; wait "$fg_cw" 2>/dev/null
fg_p=""; for p in $procs; do [ "$p" = "$fg_cw" ] || fg_p="$fg_p $p"; done; procs="$fg_p"
# cx: a process that starts working inside it only once it is set aside, after every keep has looked: the look right
# before git deletes it reads where each process works now. Only that pid is ever signaled.
cat >"$wf/bin/cwdgit" <<CWD
#!/bin/sh
case " \$* " in
  *" worktree move "*)
    "$fg_git" "\$@"; st=\$?
    for a in "\$@"; do last=\$a; done
    if [ \$st = 0 ] && [ ! -e "$wf/cwd.started" ]; then
      : >"$wf/cwd.started"
      ( cd "\$last" && exec perl -e 'sleep 120' ) </dev/null >/dev/null 2>&1 & echo \$! >"$wf/cwd.pid"; sleep 1
    fi
    exit \$st ;;
esac
exec "$fg_git" "\$@"
CWD
chmod +x "$wf/bin/cwdgit"
MINMACS_GIT="$wf/bin/cwdgit" "$WF" _forgood "$FW/cx" manual confirmed >"$wf/fg-cx.txt" 2>&1; fg_x=$?
fg_cx=$(cat "$wf/cwd.pid" 2>/dev/null); [ -n "$fg_cx" ] && kill "$fg_cx" 2>/dev/null
check "cx: a process that works inside it once it is set aside stops the delete, and it goes back" "1 yes 1" \
  "$fg_x $([ -f "$FW/cx/cx-1.txt" ] && echo yes || echo no) $(grep -c 'works inside it' "$wf/fg-cx.txt")"
check "nr: a repo of its own inside a tracked folder: kept, with its commit" "1 inner work" \
  "$("$WF" _forgood "$FW/nr" manual confirmed >/dev/null 2>&1; echo $?) $(G -C "$FW/nr/docs" log -1 --format=%s 2>/dev/null)"
"$WF" _forgood "$FW/br" manual confirmed >"$wf/fg-br.txt" 2>&1
check "br: a bare repo in an ignored cache is kept, with its refs" "1 1 $fg_br" \
  "$? $(grep -c 'a git repo lies inside it' "$wf/fg-br.txt") $(G --git-dir="$FW/br/node_modules/pkg/repo.git" rev-parse only-here)"
printf '*.ipynb filter=strip\n' >"$FB/.git/info/attributes"
# Use equal-sized contents so Git's stat check also lets the clean filter decide.
G -C "$FB" config filter.strip.clean "sed 's/LOCAL OUTPUT/EMPTY OUTPUT/'"
printf '{"cells": [], "outputs": "LOCAL OUTPUT"}\n' >"$FW/fl/nb.ipynb"
fg_age "$FW/fl"
check "fl: the clean filter hides the local notebook bytes from git status" "" "$(G -C "$FW/fl" status --porcelain)"
"$WF" _forgood "$FW/fl" manual confirmed >"$wf/fg-fl.txt" 2>&1; fg_x=$?
check "fl: the permanent-delete fallback keeps the hidden notebook output" "1 1 LOCAL OUTPUT" \
  "$fg_x $(grep -c 'the strip filter' "$wf/fg-fl.txt") $(grep -o 'LOCAL OUTPUT' "$FW/fl/nb.ipynb")"
"$WF" remove "$FW/fl" --yes >/dev/null 2>&1
check "fl: ordinary removal also keeps the hidden notebook output" "1 LOCAL OUTPUT" "$? $(grep -o 'LOCAL OUTPUT' "$FW/fl/nb.ipynb")"
: >"$FB/.git/info/attributes"
G -C "$FB" config --unset filter.strip.clean
# Ident collapses the local expansion back to the same blob as the committed unexpanded keyword.
fg_wt ident
printf 'id.txt ident\n' >"$FW/ident/.gitattributes"
printf '$Id$\n' >"$FW/ident/id.txt"
G -C "$FW/ident" add .gitattributes id.txt && G -C "$FW/ident" commit -qm ident && fg_push ident
G -C "$FW/ident" checkout-index --index --force -- id.txt
printf '$Id: %040d $\n' 42 >"$FW/ident/id.txt"
fg_age "$FW/ident"
check "ident: Git reports no change even though the expanded bytes differ" "" "$(G -C "$FW/ident" status --porcelain)"
J=$("$WF" _forgood "$FW/ident" manual confirmed); fg_x=$?
check "ident: removal refuses and keeps the expanded bytes" '1 yes $Id: 0000000000000000000000000000000000000042 $'   "$fg_x $(echo "$J" | json "'yes' if 'uses ident' in j['error'] else j['error']") $(cat "$FW/ident/id.txt")"

fg_wt autostash; fg_commit autostash 1; fg_push autostash; fg_merge autostash
rm "$FW/autostash/a.txt"; printf 'my autostashed work\n' >"$FW/autostash/a.txt"
GIT_SEQUENCE_EDITOR="printf 'break\\n' >>" G -C "$FW/autostash" rebase -i --autostash HEAD^ >"$wf/rebase.out" 2>&1
fg_autostash_dir=$(G -C "$FW/autostash" rev-parse --absolute-git-dir)
fg_age "$FW/autostash"
check "autostash: rebase paused clean with an autostash in its admin directory" "yes|" \
  "$([ -f "$fg_autostash_dir/rebase-merge/autostash" ] && echo yes || echo no)|$(G -C "$FW/autostash" status --porcelain)"
J=$("$WF" _forgood "$FW/autostash" manual confirmed); fg_x=$?
check "autostash: permanent fallback leaves the rebase and its autostash intact" "1 yes yes"   "$fg_x $(echo "$J" | json "'yes' if 'a git operation is in progress' in j['error'] else j['error']") $([ -f "$fg_autostash_dir/rebase-merge/autostash" ] && echo yes || echo no)"
G -C "$FW/autostash" rebase --abort >"$wf/rebase-abort.out" 2>&1
check "autostash: Git can still recover the original edits" "0 my autostashed work" "$? $(cat "$FW/autostash/a.txt")"

"$WF" _forgood "$FB" manual confirmed >/dev/null 2>&1;                     check "mc: the main checkout is never removed" "1 yes" "$? $(wf_has "$FB/.git")"
# mv: a git in front of the real one writes a file into the worktree right after it is set aside.
cat >"$wf/bin/movegit" <<MOVE
#!/bin/sh
case " \$* " in
  *" worktree move "*)
    "$fg_git" "\$@"; st=\$?
    for a in "\$@"; do last=\$a; done
    if [ \$st = 0 ] && [ ! -e "$wf/move.landed" ]; then : >"$wf/move.landed"; echo late >"\$last/late.txt"; fi
    exit \$st ;;
esac
exec "$fg_git" "\$@"
MOVE
chmod +x "$wf/bin/movegit"
MINMACS_GIT="$wf/bin/movegit" "$WF" _forgood "$FW/mv" manual confirmed >/dev/null 2>&1; fg_x=$?
check "mv: a file that lands once it is set aside stops the delete" "1 yes late" "$fg_x $(wf_has "$FW/mv") $(cat "$FW/mv/late.txt" 2>/dev/null)"
check "mv: and the record, written first, says failed and not deleted" "failed permanent False" \
  "$(fg_last "'%s %s %s' % (r['state'], r['removal']['choice'], r['removal']['deleted'])")"
check "mv: nothing is left aside" 0 "$(ls -a "$FW" | grep -c '^\.mv\.minmacs-deleting-')"
# The staged proof reads stashes after it scans ignored files. Land a secret then, before Git can remove the folder.
chmod +a 'everyone allow list,search' "$FW/mi/node_modules/pkg"
fg_acl=$(ls -lde "$FW/mi/node_modules/pkg" | tail -n +2)
cat >"$wf/bin/ignoredgit" <<IGNORED
#!/bin/sh
case "\$2 | \$* " in
  "$FW/".mi.minmacs-deleting-*" | "*" stash list "*)
    printf 'late root secret\n' >"\$2/.env" && printf 'late cache secret\n' >"\$2/node_modules/pkg/.env" || exit 2 ;;
esac
exec "$fg_git" "\$@"
IGNORED
chmod +x "$wf/bin/ignoredgit"
MINMACS_GIT="$wf/bin/ignoredgit" "$WF" _forgood "$FW/mi" manual confirmed >/dev/null 2>&1; fg_x=$?
check "mi: ignored files written after the staged scan go back intact" "1|late root secret|late cache secret" \
  "$fg_x|$(cat "$FW/mi/.env" 2>/dev/null)|$(cat "$FW/mi/node_modules/pkg/.env" 2>/dev/null)"
check "mi: both Git links work, the original ACL is restored, and the record says failed" "mi 1 yes failed False" \
  "$(G -C "$FW/mi" symbolic-ref --short HEAD 2>/dev/null) $(G -C "$FB" worktree list --porcelain | grep -Fxc "worktree $FW/mi") $([ "$(ls -lde "$FW/mi/node_modules/pkg" 2>/dev/null | tail -n +2)" = "$fg_acl" ] && echo yes || echo no) $(fg_last "'%s %s' % (r['state'], r['removal']['deleted'])")"
# Writers at the actual Git boundary cannot move files into the checkout or advance its detached HEAD.
G -C "$FW/mg" checkout -q --detach
fg_mg_head=$(G -C "$FW/mg" rev-parse HEAD)
fg_late=$(G -C "$FB" commit-tree "$fg_mg_head^{tree}" -p "$fg_mg_head" -m "late detached commit")
printf 'late root secret\n' >"$wf/mg-root.env"
printf 'late cache secret\n' >"$wf/mg-cache.env"
cat >"$wf/bin/guardgit" <<GUARD
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".mg.minmacs-deleting-*)
    for aside do :; done
    : >"$wf/mg-at-remove"
    mv "$wf/mg-root.env" "\$aside/.env" 2>/dev/null
    mv "$wf/mg-cache.env" "\$aside/node_modules/pkg/.env" 2>/dev/null
    "$fg_git" -C "\$aside" -c user.name=fixture -c user.email=fixture@example.com commit --allow-empty -qm 'late detached commit' >"$wf/mg-commit" 2>&1
    printf '%s\n' "\$?" >"$wf/mg-commit.status"
    "$fg_git" -C "\$aside" update-ref --no-deref HEAD "$fg_late" >"$wf/mg-update-ref" 2>&1
    printf '%s\n' "\$?" >"$wf/mg-update-ref.status"
    "$fg_git" -C "\$aside" rev-parse HEAD >"$wf/mg-final-head" ;;
esac
exec "$fg_git" "\$@"
GUARD
chmod +x "$wf/bin/guardgit"
# A process from another test can exit during the live cwd check. Retry only that refusal, with a fresh fixture
# checkout if the recoverable removal already ran. The checks below still require reaching Git's remove command.
for fg_try in 1 2 3; do
  MINMACS_GIT="$wf/bin/guardgit" "$WF" _forgood "$FW/mg" manual confirmed >"$wf/mg.out" 2>&1; fg_x=$?
  [ ! -f "$wf/mg-at-remove" ] && [ "$fg_try" -lt 3 ] || break
  if [ "$fg_x" = 0 ]; then
    [ "$(fg_last "'cannot verify: where' in r['removal'].get('notForGood', '')")" = True ] || break
    "$WF" restore "$FW/mg" >/dev/null 2>&1 || break
    mkdir -p "$FW/mg/node_modules/pkg"
    printf 'x\n' >"$FW/mg/node_modules/pkg/index.js"
  else
    [ -d "$FW/mg" ] && grep -q 'cannot verify: where' "$wf/mg.out" || break
  fi
  fg_age "$FW/mg"
done
check "mg: Git removes the worktree and both files still hold their contents" "0 yes no|late root secret|late cache secret" \
  "$fg_x $([ -f "$wf/mg-at-remove" ] && echo yes || echo no) $(wf_has "$FW/mg")|$(cat "$wf/mg-root.env" 2>/dev/null)|$(cat "$wf/mg-cache.env" 2>/dev/null)"
check "mg: a late detached commit and direct HEAD update both fail at the guarded Git directory" "128 128 1 $fg_mg_head" \
  "$(cat "$wf/mg-commit.status") $(cat "$wf/mg-update-ref.status") $(grep -c 'HEAD.lock.*Permission denied' "$wf/mg-update-ref") $(cat "$wf/mg-final-head")"

fg_wt inplace
printf 'original\n' >"$FW/inplace/tracked.txt"
G -C "$FW/inplace" add tracked.txt && G -C "$FW/inplace" commit -qm tracked && fg_push inplace
# Prove merge against the fixture's default branch, then restore its old tip.
fg_old_main=$(G --git-dir="$fg_o" rev-parse main)
fg_inplace_head=$(G -C "$FW/inplace" rev-parse HEAD)
G --git-dir="$fg_o" update-ref refs/heads/main "$fg_inplace_head" "$fg_old_main"
fg_age "$FW/inplace"
fg_inplace_inode=$(stat -f %i "$FW/inplace/tracked.txt")
cat >"$wf/bin/inplacegit" <<INPLACE
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".inplace.minmacs-deleting-*)
    for aside do :; done
    python3 - "$fg_git" "\$aside" <<'PYTHON' || exit 2
import pathlib, shutil, subprocess, sys
git, aside = sys.argv[1:]
with (pathlib.Path(aside) / "tracked.txt").open("ab", buffering=0) as tracked:
    if subprocess.check_output([git, "-C", aside, "status", "--porcelain"]):
        raise SystemExit("the checkout must be clean before the test write")
    tracked.write(b"after Git checked\n")
    shutil.rmtree(aside)
    tracked.write(b"after Git unlinked\n")
PYTHON
    ;;
esac
exec "$fg_git" "\$@"
INPLACE
chmod +x "$wf/bin/inplacegit"
MINMACS_GIT="$wf/bin/inplacegit" fg_forgood "$FW/inplace"; fg_x=$?
fg_inplace_rid=$(fg_last "r['rid']")
check "recoverable removal keeps the original tracked inode through unlink" "0 no trash $fg_inplace_inode" \
  "$fg_x $(wf_has "$FW/inplace") $(fg_last "r['removal']['choice']") $(stat -f %i "$MINMACS_HOME/workforest/tracked-recovery/$fg_inplace_rid/tracked.txt")"
"$WF" restore "$FW/inplace" >/dev/null 2>&1
check "Undo preserves the same inode's late writes at the pinned commit" "0 $fg_inplace_head|original|after Git checked|after Git unlinked" \
  "$? $(G -C "$FW/inplace" rev-parse HEAD)|$(paste -sd '|' "$FW/inplace/tracked.txt")"
G --git-dir="$fg_o" update-ref refs/heads/main "$fg_old_main" "$fg_inplace_head"

# Stop after Git's move and both guards are installed, before the removal command can delete anything.
fg_interrupt() {
  MINMACS_GIT="$wf/bin/$1" "$WF" _forgood "$2" manual confirmed >"$wf/$1.out" 2>&1 &
  fg_pid=$!
  procs="$procs $fg_pid"
  printf '%s\n' "$fg_pid" >"$wf/$1.pid"
  wait "$fg_pid" 2>/dev/null
  fg_active=""
  for p in $procs; do [ "$p" = "$fg_pid" ] || fg_active="$fg_active $p"; done
  procs="$fg_active"
}
fg_wt crash
mkdir -p "$FW/crash/node_modules/pkg"
printf 'cache\n' >"$FW/crash/node_modules/pkg/index.js"
fg_age "$FW/crash"
fg_crash_dir=$(G -C "$FW/crash" rev-parse --absolute-git-dir)
chmod +a 'everyone allow list,search' "$FW/crash/node_modules/pkg"
chmod +a 'everyone allow list,search' "$fg_crash_dir"
fg_cache_acl=$(ls -lde "$FW/crash/node_modules/pkg" | tail -n +2)
fg_admin_acl=$(ls -lde "$fg_crash_dir" | tail -n +2)
cat >"$wf/bin/crashgit" <<CRASH
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".crash.minmacs-deleting-*)
    for aside do :; done
    printf '%s\n' "\$aside" >"$wf/crash-aside"
    [ "\$PPID" -gt 1 ] && [ "\$PPID" = "\$(cat "$wf/crashgit.pid")" ] && kill -TERM "\$PPID"
    exit 2 ;;
esac
exec "$fg_git" "\$@"
CRASH
chmod +x "$wf/bin/crashgit"
fg_interrupt crashgit "$FW/crash"
fg_crash_aside=$(cat "$wf/crash-aside" 2>/dev/null)
check "crash: MinMacs stopped with both directory guards installed and its pending record intact" "no yes yes pending" \
  "$(wf_has "$FW/crash") $([ -n "$fg_crash_aside" ] && ls -lde "$fg_crash_aside/node_modules/pkg" | grep -q 'deny add_file,add_subdirectory' && echo yes || echo no) $(ls -lde "$fg_crash_dir" | grep -q 'deny add_file,add_subdirectory' && echo yes || echo no) $(fg_last "r['state']")"
check "crash: startup recovery settles the interrupted delete" "1 no yes failed False" \
  "$("$WF" _recover-forgood) $(wf_has "$fg_crash_aside") $(wf_has "$FW/crash") $(fg_last "'%s %s' % (r['state'], r['removal']['deleted'])")"
check "crash: the Git links, cache bytes and original ACLs are back and a second recovery leaves the record settled" "crash 1 cache yes yes 0" \
  "$(G -C "$FW/crash" symbolic-ref --short HEAD) $(G -C "$FB" worktree list --porcelain | grep -Fxc "worktree $FW/crash") $(cat "$FW/crash/node_modules/pkg/index.js") $([ "$(ls -lde "$FW/crash/node_modules/pkg" | tail -n +2)" = "$fg_cache_acl" ] && echo yes || echo no) $([ "$(ls -lde "$fg_crash_dir" | tail -n +2)" = "$fg_admin_acl" ] && echo yes || echo no) $("$WF" _recover-forgood)"

# The Git child may finish after MinMacs itself stops. Recovery waits for Git and records a completed removal.
fg_after_repo="$wf/code/finished"
fg_after="$FW/crash-after"
G clone -q "$fg_o" "$fg_after_repo" 2>/dev/null
G -C "$fg_after_repo" worktree add -q --detach "$fg_after" main
fg_age "$fg_after"
fg_after_head=$(G -C "$fg_after" rev-parse HEAD)
cat >"$wf/bin/crashaftergit" <<CRASHAFTER
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".crash-after.minmacs-deleting-*)
    exec >"$wf/crash-after-git.log" 2>&1
    [ "\$PPID" -gt 1 ] && [ "\$PPID" = "\$(cat "$wf/crashaftergit.pid")" ] && kill -TERM "\$PPID" || exit 2
    /bin/sleep 1
    "$fg_git" "\$@"
    st=\$?
    printf '%s\n' "\$st" >"$wf/crash-after-git.status"
    exit "\$st" ;;
esac
exec "$fg_git" "\$@"
CRASHAFTER
chmod +x "$wf/bin/crashaftergit"
fg_interrupt crashaftergit "$fg_after"
check "crash-after: recovery waits for the Git child and records the finished removal" "1 0 no done True" \
  "$("$WF" _recover-forgood) $(cat "$wf/crash-after-git.status" 2>/dev/null) $(wf_has "$fg_after") $(fg_last "'%s %s' % (r['state'], r['removal']['deleted'])")"
"$WF" restore "$fg_after" >/dev/null 2>&1
check "crash-after: Undo restores the recorded commit" "0 $fg_after_head" "$? $(G -C "$fg_after" rev-parse HEAD 2>/dev/null)"

fg_admin_crash="$FW/crash-admin"
G -C "$fg_after_repo" worktree add -q --detach "$fg_admin_crash" main
fg_age "$fg_admin_crash"
fg_crash_admin_dir=$(G -C "$fg_admin_crash" rev-parse --absolute-git-dir)
cat >"$wf/bin/crashadmingit" <<CRASHADMIN
#!/bin/sh
case " \$* " in
  *" worktree remove $FW/".crash-admin.minmacs-deleting-*)
    for aside do :; done
    rm -rf -- "\$aside" || exit 2
    [ "\$PPID" -gt 1 ] && [ "\$PPID" = "\$(cat "$wf/crashadmingit.pid")" ] && kill -TERM "\$PPID"
    exit 2 ;;
esac
exec "$fg_git" "\$@"
CRASHADMIN
chmod +x "$wf/bin/crashadmingit"
fg_interrupt crashadmingit "$fg_admin_crash"
check "admin crash: the checkout is gone and the original admin directory survives" "no yes pending" \
  "$(wf_has "$fg_admin_crash") $(wf_has "$fg_crash_admin_dir") $(fg_last "r['state']")"
check "admin crash: recovery settles removal and makes Undo available" "1 no done True" \
  "$("$WF" _recover-forgood) $(wf_has "$fg_crash_admin_dir") $(fg_last "'%s %s' % (r['state'], r['canRestore'])")"
"$WF" restore "$fg_admin_crash" >/dev/null 2>&1
check "admin crash: Undo restores the recorded commit" "0 $fg_after_head" "$? $(G -C "$fg_admin_crash" rev-parse HEAD)"

# Git exits successfully but delivers malformed proof output. Neither removal path may treat it as complete.
for fg_bad in empty text partial ignored; do
  fg_wt "bad-$fg_bad"
  mkdir -p "$FW/bad-$fg_bad/node_modules/pkg"
  printf 'cache\n' >"$FW/bad-$fg_bad/node_modules/pkg/index.js"
  fg_age "$FW/bad-$fg_bad"
  cat >"$wf/bin/incompletegit" <<INCOMPLETE
#!/bin/sh
case "$fg_bad | \$* " in
  "empty | "*" rev-list --count --stdin "*) cat >/dev/null; exit 0 ;;
  "text | "*" rev-list --count --stdin "*) cat >/dev/null; printf 'nothing\n'; exit 0 ;;
  "partial | "*" rev-list --count --stdin "*) cat >/dev/null; printf '0'; exit 0 ;;
  "ignored | "*" ls-files -z --others --ignored "*) printf 'node_modules/'; exit 0 ;;
esac
exec "$fg_git" "\$@"
INCOMPLETE
  chmod +x "$wf/bin/incompletegit"
  MINMACS_GIT="$wf/bin/incompletegit" "$WF" _forgood "$FW/bad-$fg_bad" manual confirmed >"$wf/bad-$fg_bad.out" 2>&1
  check "bad-$fg_bad: incomplete Git output keeps the checkout and its cache" "1 cache" \
    "$? $(cat "$FW/bad-$fg_bad/node_modules/pkg/index.js" 2>/dev/null)"
done
# ft: main moves on the remote from another clone, so the repo lacks the tip until the proof fetches it.
G clone -q "$fg_o" "$wf/fg-other" 2>/dev/null; ( cd "$wf/fg-other" && ln -s "$wf/fg-content" other.txt && G add -A && G commit -qm "elsewhere" && G push -q origin main 2>/dev/null )
fg_forgood "$FW/ft";                                                        check "ft: the tip is fetched, then it is deleted for good" "0 no permanent True" \
  "$? $(wf_has "$FW/ft") $(fg_last "'%s %s' % (r['removal']['choice'], r['removal']['fetched'])")"
G -C "$FB" fetch -q origin 2>/dev/null; G -C "$FB" reset -q --hard origin/main
# trunk2: the remote's default branch is one no protect rule names, and this worktree holds it. The proof refuses.
fg_wt trunk2; fg_push trunk2; G --git-dir="$fg_o" symbolic-ref HEAD refs/heads/trunk2; fg_age "$FW/trunk2"
check "trunk2: a worktree on the remote's default branch itself: a way back" "0 trash yes" "$(fg_refused trunk2 'it holds the default branch itself')"
G --git-dir="$fg_o" symbolic-ref HEAD refs/heads/main
# dh: a detached HEAD on main's tip, clean, holds nothing of its own, so it may go.
G -C "$FB" worktree add -q --detach "$FW/dh" main 2>/dev/null; fg_age "$FW/dh"
fg_forgood "$FW/dh";                                                        check "dh: a clean detached HEAD on main's tip is deleted for good" "0 no permanent" \
  "$? $(wf_has "$FW/dh") $(fg_last "r['removal']['choice']")"
# gm: near the end, since its .gitmodules on main would reach every worktree made after it.
fg_wt gm; ( cd "$FW/gm" && printf '[submodule "x"]\n\tpath = x\n\turl = ./x\n' >.gitmodules && G add -A && G commit -qm gm ); fg_push gm; fg_merge gm; fg_age "$FW/gm"
check "gm: a .gitmodules: a way back" "0 trash yes" "$(fg_refused gm 'it holds submodules')"
# db: the main checkout on another branch, and a worktree on main itself.
G -C "$FB" checkout -q -b fg-side; G -C "$FB" worktree add -q "$FW/db" main 2>/dev/null; fg_age "$FW/db"
"$WF" _forgood "$FW/db" manual confirmed >/dev/null 2>&1;                  check "db: a worktree on the default branch itself is kept" "1 yes" "$? $(wf_has "$FW/db")"

check "deleted for good: the expert itself runs no git and lists no process for the proof" 0 \
  "$(grep -nE 'ls-remote|MMSenses|sampleNow|argsOf' Sources/Experts/WorkForest/*.m | grep -c .)"
for n in clean clean-busy recovery-race ident autostash inplace untr unp sq nm kp slot race off stale self rewind linkfail readonly unwritten ks amend who kb nk st op rw no mv mi mg crash bad-empty bad-text bad-partial bad-ignored ft dt dy au sw db gm trunk2 dh nw cw cx nr br big fl; do G -C "$FB" worktree remove --force "$FW/$n" 2>/dev/null; done
G -C "$FB" worktree remove --force "$wf/code/actions-runners/fixture-runner/_work/rn" 2>/dev/null
G -C "$FB" worktree remove --force "$wf/code/runner-two/_work/rx" 2>/dev/null
for n in "$fg_after" "$fg_admin_crash"; do G -C "$fg_after_repo" worktree remove --force "$n" 2>/dev/null; done
export MINMACS_HOME="$fg_top"
