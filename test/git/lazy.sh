# A partial clone, filter=blob:none with a promisor remote: no scan of MinMacs fetches a missing object, lazily or
# otherwise, and none runs gc. A read that needs a missing object fails, and that unread answer never counts as
# merged, so git never gives the worktree back on it. Sourced by test/git.sh, fixtures only, inside $G/lazy: a local
# bare origin served through an upload-pack that logs each contact, two partial clones of it and one full clone.

echo "-- a partial clone: a scan fetches nothing, runs no gc, and an answer it could not read is never merged"
L="$G/lazy"; mkdir -p "$L/bin" "$L/roots/p" "$L/full"
# The git MinMacs picks, in MMGitPath's order, so the control below shows what that very git does on its own.
lz_git=""; for g in /Library/Developer/CommandLineTools/usr/bin/git /opt/homebrew/bin/git /usr/local/bin/git \
  /Applications/Xcode.app/Contents/Developer/usr/bin/git; do [ -x "$g" ] && { lz_git=$g; break; }; done
echo "  info  git $("$lz_git" version 2>&1)"

# The origin: a.txt grows on feature in two commits, main takes both as one squash, then a commit of its own, so the
# tips differ and only the patch pipeline can tell the squash. Each clone checks out both tips, never the first
# two versions of a.txt, so a partial clone lacks those two blobs.
lz_src="$L/src"; lz_origin="$L/origin.git"
gq init -q "$lz_src"
gc "$lz_src" a.txt one base
gq -C "$lz_src" checkout -q -b feature
gc "$lz_src" a.txt two first
gc "$lz_src" a.txt three second
gq -C "$lz_src" checkout -q main
gq -C "$lz_src" merge -q --squash feature; gq -C "$lz_src" commit -q -m squash
gc "$lz_src" b.txt later later
gq init -q --bare "$lz_origin"
gq -C "$lz_origin" config uploadpack.allowFilter true
gq -C "$lz_origin" config uploadpack.allowAnySHA1InWant true
gq -C "$lz_src" push -q "$lz_origin" main feature
lz_base=$(git -C "$lz_src" rev-parse main~2)
lz_v1=$(git -C "$lz_src" rev-parse main~2:a.txt)

# upload-pack for one clone: each contact with the origin is a line in $L/<name>.contacts.
lz_wrap() {
  printf '#!/bin/sh\necho "$*" >>"%s"\nexec "%s" upload-pack "$@"\n' "$L/$1.contacts" "$lz_git" >"$L/bin/$1-upload-pack"
  chmod +x "$L/bin/$1-upload-pack"
}
lz_clone() { # dir name [filter]: a clone of the origin through name's upload-pack, with main and a feature worktree
  lz_wrap "$2"
  gq clone -q ${3:+--filter=$3} --config remote.origin.uploadpack="$L/bin/$2-upload-pack" -u "$L/bin/$2-upload-pack" \
    "file://$lz_origin" "$1/clone"
  gq -C "$1/clone" worktree add -q -b feature "$1/wt" origin/feature
  : >"$L/$2.contacts"
}
# Objects the clone lacks, counted without fetching any; and every file of its .git but the index, with its bytes.
lz_missing() { "$lz_git" -C "$1" rev-list --objects --all --missing=print 2>/dev/null | grep -c '^?'; }
lz_snap() { (cd "$1/.git" && find . -type f ! -name index | LC_ALL=C sort | xargs shasum) 2>/dev/null | shasum | cut -c1-16; }

# The control: the same partial clone and git, read with no option of MinMacs's, fetches the missing blob.
lz_clone "$L/ctl" ctl blob:none
lz_m=$(lz_missing "$L/ctl/clone")
GIT_NO_LAZY_FETCH=0 "$lz_git" -C "$L/ctl/clone" cat-file -p "$lz_v1" >/dev/null 2>&1
check "git lazy: the control is a partial clone, and a plain git read fetches the blob it lacks" "yes yes yes" \
  "$([ "$lz_m" -ge 2 ] && echo yes || echo "$lz_m") $([ -s "$L/ctl.contacts" ] && echo yes || echo no) \
$([ "$(lz_missing "$L/ctl/clone")" -lt "$lz_m" ] && echo yes || echo no)"

lz_p="$L/roots/p"; lz_clone "$lz_p" p blob:none
lz_m=$(lz_missing "$lz_p/clone"); lz_s=$(lz_snap "$lz_p/clone"); lz_c=$(shasum "$lz_p/clone/.git/config")
lz_same() { # what: the origin heard nothing, and the clone lacks as much as before, with the same files and config
  check "  $1: no contact with the origin, nothing fetched, no file of .git changed, its config the same" \
    "|$lz_m|$lz_s|$lz_c" "$(cat "$L/p.contacts")|$(lz_missing "$lz_p/clone")|$(lz_snap "$lz_p/clone")|$(shasum "$lz_p/clone/.git/config")"
}

# MMGit and MMGitPatchIds, through a git that logs its arguments and GIT_NO_LAZY_FETCH.
printf '#!/bin/sh\necho "$* NLF=$GIT_NO_LAZY_FETCH" >>"%s"\nexec "%s" "$@"\n' "$L/git.log" "$lz_git" >"$L/bin/git-logged"
chmod +x "$L/bin/git-logged"; : >"$L/git.log"
GO=$(MINMACS_GIT="$L/bin/git-logged" "$GT" lazy "$lz_p/wt" "$lz_v1" "$lz_base" origin/feature)
lz_pre=""; "$lz_git" --no-lazy-fetch version >/dev/null 2>&1 && lz_pre="--no-lazy-fetch "
lz_opts="${lz_pre}-c gc.auto=0 -c maintenance.auto=false -c protocol.allow=never -C "
check "git lazy: MMGitEnvironment sets GIT_NO_LAZY_FETCH=1, and the options are process-local -c" \
  "1|${lz_opts% -C }" "$(printf '%s' "$GO" | json "j['env'] + '|' + ' '.join(j['options'])")"
check "  MMGit reading the missing blob fails" yes "$(printf '%s' "$GO" | json "'yes' if j['cat'] > 0 else j")"
check "  and so does MMGitPatchIds, for a diff that needs it" yes "$(printf '%s' "$GO" | json "'yes' if j['ids'] > 0 else j")"
check "  MMGit's git and both gits of the patch-id pipe ran with every option and GIT_NO_LAZY_FETCH=1" "3|0" \
  "$(grep -cE ' --no-pager (cat-file -p|diff --no-color)| patch-id --stable' "$L/git.log")|$(grep -E ' --no-pager (cat-file -p|diff --no-color)| patch-id --stable' "$L/git.log" | grep -vc "^$lz_opts.* NLF=1\$")"
lz_same "MMGit and MMGitPatchIds"

# The app's path: the repo index walks the roots and reads the facts, and the removal rule judges them.
GO=$("$GT" keeps "$L/roots")
lz_keep() { printf '%s' "$GO" | python3 -c "
import json,sys; j=json.load(sys.stdin)['facts']
v=[v for k,v in j.items() if k.endswith(sys.argv[1])]
print('%s|%s' % (v[0].get('merged'), v[0].get('gitBack')) if v else 'no facts')" "$1"; }
check "git lazy: the index's facts of the partial clone's worktree: not merged, so kept" \
  "none|its branch is not merged and its remote branch still exists" "$(lz_keep /lazy/roots/p/wt)"
lz_same "the repo index"

# The CLI, cold, as a person runs it: the same answer, and every git of its scan with the options.
mkdir -p "$L/cli/claude" "$L/cli/codex" "$L/cli/clutter"; : >"$L/git.log"
lz_cli=$(MINMACS_HOME="$L/cli" MINMACS_ROOTS="$L/roots" MINMACS_CLUTTER_ROOT="$L/cli/clutter" MINMACS_COLD=1 \
  MINMACS_GIT="$L/bin/git-logged" CLAUDE_CONFIG_DIR="$L/cli/claude" CODEX_HOME="$L/cli/codex" "$BIN" trees list --all --json 2>/dev/null |
  python3 -c "
import json,sys; j=json.load(sys.stdin)
print(' '.join(str(t.get('merged')) for t in j['trees'] if t['path'].endswith('/lazy/roots/p/wt')) or 'no row')" 2>&1)
# The CLI's JSON gives a branch that is not merged as null, which Python prints as None.
check "git lazy: the cold CLI calls the partial clone's worktree not merged" None "$lz_cli"
# Every git of its scan, MMGit's or the patch-id pipe's, show and merge-base included; only the probe has no -C.
lz_scan() { grep -E ' --no-pager | patch-id --stable' "$L/git.log"; }
check "  its scan ran git status, show, merge-base and the patch-id pipe" "yes yes yes yes" \
  "$(for v in ' --no-pager status ' ' --no-pager show ' ' --no-pager merge-base ' ' patch-id --stable'; do
       lz_scan | grep -q -- "$v" && printf 'yes ' || printf 'no(%s) ' "$v"; done | sed 's/ $//')"
check "  and every git it ran had every option and GIT_NO_LAZY_FETCH=1" "0|0" \
  "$(lz_scan | grep -vc "^$lz_opts.* NLF=1\$")|$(grep -v -e '^--no-lazy-fetch version NLF=1$' -e '^version NLF=1$' "$L/git.log" | grep -vc "^$lz_opts")"
lz_same "the cold CLI"

# The same origin cloned whole: the same rule calls it a squash merge, so only the missing blobs kept it above.
lz_clone "$L/full" full
GO=$("$GT" keeps "$L/full")
check "git lazy: a full clone of the same origin is squash merged, and git gives its worktree back" \
  "squash|git gives back" "$(lz_keep /lazy/full/wt)"
