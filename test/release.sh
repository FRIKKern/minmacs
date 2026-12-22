# ===== Release pipeline, issue #39: install.sh, uninstall.sh, release.sh and the cask =====
# Sourced by test.sh. Every install goes to a prefix inside $MINMACS_HOME, and HOME points into it too,
# so nothing reaches the person's ~/Applications or ~/.local/bin. The scripts never launch or stop an app
# for a prefix other than $HOME. release.sh runs with fake git and gh in front of PATH, which log each call.
# release.sh builds the app once. The hook runs package the build core made, through --app, to save two builds.
# It starts no process that outlives its command, so it adds nothing to procs.

rl="$MINMACS_HOME/release-$$"
rl_home="$rl/home"; rl_p="$rl/prefix"; rl_fake="$rl/fakebin"
mkdir -p "$rl_home" "$rl_p" "$rl_fake"
rl_want=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
rl_git=$(command -v git)

# The person's own install, read before and after, to show the section never touched it.
rl_real() {
  for f in "$REAL_HOME/Applications/MinMacs.app" "$REAL_HOME/.local/bin/minmacs" "$REAL_HOME/.local/bin/locohost"; do
    if [ -L "$f" ]; then printf 'link %s %s\n' "$f" "$(readlink "$f")"
    elif [ -e "$f" ]; then printf 'file %s %s\n' "$f" "$(stat -f %m "$f")"
    else printf 'none %s\n' "$f"; fi
  done
}
rl_sum() { rl_real | shasum -a 256 | awk '{print $1}'; }
rl_before=$(rl_sum)

rl_inst() { HOME="$rl_home" MINMACS_PREFIX= MINMACS_REF= ./install.sh --no-launch "$@" >"$rl/out.txt" 2>&1; }
rl_uninst() { HOME="$rl_home" MINMACS_PREFIX= MINMACS_PURGE= ./uninstall.sh "$@" >"$rl/out.txt" 2>&1; }
rl_id() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }

echo "-- the scripts"
for s in install.sh uninstall.sh release.sh; do
  sh -n "$s" 2>/dev/null
  check "release: $s parses" 0 "$?"
  check "release: $s is executable" yes "$([ -x "$s" ] && echo yes || echo no)"
done
check "release: release.sh runs no push, tag, commit or gh" 0 \
  "$(grep -nE '^[^#]*(git (push|tag|commit)|(^|[^a-z])gh )' release.sh | grep -c .)"

echo "-- install.sh from a local build"
rl_inst --app "$APP" --prefix "$rl_p"
rl_r=$?
check "release: install --app exits 0" 0 "$rl_r"
[ "$rl_r" = 0 ] || tail -5 "$rl/out.txt"
rl_dest="$rl_p/Applications/MinMacs.app"
check "release: the app is in <prefix>/Applications" no.guerrilla.minmacs "$(rl_id "$rl_dest" CFBundleIdentifier)"
check "release: the installed app has the build's version" "$rl_want" "$(rl_id "$rl_dest" CFBundleShortVersionString)"
check "release: the installed app is still signed" 0 "$(codesign --verify "$rl_dest" 2>/dev/null; echo $?)"
check "release: minmacs links to the app's binary" "$rl_dest/Contents/MacOS/MinMacs" "$(readlink "$rl_p/.local/bin/minmacs")"
check "release: locohost links to the same binary" "$rl_dest/Contents/MacOS/MinMacs" "$(readlink "$rl_p/.local/bin/locohost")"
check "release: minmacs version runs through the link" "MinMacs $rl_want, phase 1" "$("$rl_p/.local/bin/minmacs" version 2>/dev/null)"
"$rl_p/.local/bin/locohost" help >"$rl/lh.txt" 2>&1
check "release: locohost help runs through its link" 0 "$?"
check "release: locohost help lists LocoHost 1.x commands" yes "$(grep -q '^ *locohost list' "$rl/lh.txt" && echo yes || echo no)"
check "release: the install says nothing was launched" yes "$(grep -q 'Nothing was launched' "$rl/out.txt" && echo yes || echo no)"

rl_old_id=$(stat -f '%d:%i' "$rl_dest")
rl_inst --app "$APP" --prefix "$rl_p"
check "release: a second install over the first exits 0" 0 "$?"
rl_old=$(sed -n 's/^==> Previous build retained at //p' "$rl/out.txt")
check "release: the reported backup is the original bundle" "$rl_old_id" "$(stat -f '%d:%i' "$rl_old" 2>/dev/null)"
check "release: the retained bundle still verifies" 0 "$(codesign --verify --deep --strict "$rl_old" 2>/dev/null; echo $?)"
check "release: the upgrade leaves one visible app" 1 "$(ls "$rl_p/Applications" | grep -c .)"

# Fail after the bundle swap and the first link change. The old app and both
# links (including a dangling link) must return, with no launch or real HOME.
rl_fail="$rl/prefix rollback"; rl_links="$rl_fail/.local/bin"
rl_restore="$rl_fail/Applications/MinMacs.app"
mkdir -p "$rl_links" "$rl_fail/Applications" "$rl/fail-link"
ditto "$APP" "$rl_restore"
rl_restore_id=$(stat -f '%d:%i' "$rl_restore")
ln -s ../missing "$rl_links/minmacs"
ln -s /usr/bin/true "$rl_links/locohost"
cat >"$rl/fail-link/ln" <<'EOF'
#!/bin/sh
case "$3" in */locohost.new|*/locohost) echo hit >"$FAIL_LOG"; exit 1 ;; esac
exec /bin/ln "$@"
EOF
chmod +x "$rl/fail-link/ln"
(export PATH="$rl/fail-link:$PATH" FAIL_LOG="$rl/link-hit"; rl_inst --app "$APP" --prefix "$rl_fail")
check "release: failed second link aborts the upgrade" 1 "$?"
check "release: the link failure was reached" hit "$(cat "$rl/link-hit" 2>/dev/null)"
check "release: rollback restores the original bundle" "$rl_restore_id" "$(stat -f '%d:%i' "$rl_restore" 2>/dev/null)"
check "release: rollback restores the dangling link" ../missing "$(readlink "$rl_links/minmacs")"
check "release: rollback restores locohost" /usr/bin/true "$(readlink "$rl_links/locohost")"
rl_inst --app "$APP" --prefix "$rl_fail"
check "release: a retry acquires the lock and succeeds" 0 "$?"

# A held lock is reported with its age and never removed. A lock past ten minutes is called stale.
rl_lk="$rl/prefix-locked"; rl_lock="$rl_lk/Applications/.MinMacs.install.lock"
mkdir -p "$rl_lock"
rl_inst --app "$APP" --prefix "$rl_lk"
check "release: a held lock refuses the install" 1 "$?"
check "release: a fresh lock is reported as another install" yes "$(grep -q 'Another install holds the lock at .*seconds ago' "$rl/out.txt" && echo yes || echo no)"
check "release: a fresh lock stays in place" yes "$([ -d "$rl_lock" ] && echo yes || echo no)"
check "release: a refused install leaves no app" no "$([ -e "$rl_lk/Applications/MinMacs.app" ] && echo yes || echo no)"
touch -t 200001010000 "$rl_lock"
rl_inst --app "$APP" --prefix "$rl_lk"
check "release: a stale lock refuses the install" 1 "$?"
check "release: a stale lock is reported with its age" yes "$(grep -q 'Stale install lock at .*minutes old' "$rl/out.txt" && echo yes || echo no)"
check "release: the stale report says how to clear it" yes "$(grep -q 'rmdir ".*\.MinMacs\.install\.lock"' "$rl/out.txt" && echo yes || echo no)"
check "release: a stale lock is not removed silently" yes "$([ -d "$rl_lock" ] && echo yes || echo no)"

# A failure before the swap leaves the staged copy. It is reported with its path and age, it stays, and the next install
# neither uses it nor writes over it. No message holds a command: what a path names can change before a person pastes it.
# The prefix has a space and a quote, as a person's folder may.
rl_st="$rl/prefix staged's"; rl_sh="$rl/staged-home"; rl_sa="$rl_st/Applications"
mkdir -p "$rl_sa" "$rl_sh/.Trash" "$rl/fail-verify" "$rl/fail-ditto"
ditto "$APP" "$rl_sa/MinMacs.app"
rl_st_app=$(stat -f '%d:%i' "$rl_sa/MinMacs.app")
cat >"$rl/fail-verify/codesign" <<'EOF'
#!/bin/sh
case "$*" in *--deep*) exit 1 ;; esac
exec /usr/bin/codesign "$@"
EOF
# Stages a link to the source app, or a file, in place of the copy.
cat >"$rl/fail-ditto/ditto" <<'EOF'
#!/bin/sh
case "$RL_STAGE_AS" in link) exec ln -s "$1" "$2" ;; file) echo file >"$2" ;; esac
EOF
chmod +x "$rl/fail-verify/codesign" "$rl/fail-ditto/ditto"
rl_staged() { HOME="$rl_sh" MINMACS_PREFIX= MINMACS_REF= ./install.sh --no-launch --app "$APP" --prefix "${1:-$rl_st}" >"$rl/out.txt" 2>&1; }
rl_notes() { grep -c 'What looks like a staged copy' "$rl/out.txt"; }
rl_commands() { grep -cE 'run:|(^|[^a-z])(mv|rm|rmdir) ' "$rl/out.txt"; }
rl_there() { for rl_x in "$@"; do if [ -e "$rl_x" ] || [ -L "$rl_x" ]; then echo yes; else echo "no: $rl_x"; fi; done | sort -u; }
(export PATH="$rl/fail-verify:$PATH"; rl_staged)
check "release: a staged copy that does not verify stops the install" 1 "$?"
rl_left=$(ls -d "$rl_sa"/.MinMacs.??????/new.app 2>/dev/null)
check "release: one staged copy is left" 1 "$(printf '%s\n' "$rl_left" | grep -c .)"
rl_left_dir=$(dirname "$rl_left"); rl_left_id=$(stat -f '%d:%i' "$rl_left" 2>/dev/null)
check "release: the failed install says where it is and how old" 1 \
  "$(grep -F "staged copy of this install is still at $rl_left, " "$rl/out.txt" | grep -c ', [0-9]* seconds old\.')"
check "release: and gives no command for it" 0 "$(rl_commands)"
check "release: the installed app was not swapped" "$rl_st_app" "$(stat -f '%d:%i' "$rl_sa/MinMacs.app")"
check "release: the lock is free again" no "$([ -e "$rl_sa/.MinMacs.install.lock" ] && echo yes || echo no)"

# What was staged is a link or a file: it is not called the staged copy, and it stays, as does what the link leads to.
for rl_as in link file; do
  rl_pa="$rl/prefix staged $rl_as"; mkdir -p "$rl_pa"
  (export PATH="$rl/fail-ditto:$PATH" RL_STAGE_AS="$rl_as"; rl_staged "$rl_pa")
  check "release: a $rl_as in place of the staged copy stops the install" 1 "$?"
  check "release: a $rl_as there is not called the staged copy, and gets no command" "1 0 0" \
    "$(grep -c 'it is not the app this install staged' "$rl/out.txt") $(grep -c 'staged copy of this install' "$rl/out.txt") $(rl_commands)"
  check "release: the $rl_as and the source app stay" yes "$(rl_there "$rl_pa"/Applications/.MinMacs.??????/new.app "$APP/Contents/Info.plist")"
done

# Old copies: one from an install that was killed, one that is no MinMacs, one with an earlier app beside it, a new one,
# one whose Info.plist is a link, one whose name in the Trash is taken, and one whose folder's name ends in a newline,
# with an empty neighbour that has the name without it.
rl_nl='
'
printf 'left\n' >"$rl_left/left-by-the-test"
mkdir -p "$rl_sa/.MinMacs.aaaaaa/new.app" "$rl_sa/.MinMacs.bbbbbb/previous.app" "$rl_sa/.MinMacs.cccccc" "$rl_sa/.MinMacs.dddddd" \
  "$rl_sa/.MinMacs.eeeeee" "$rl_sa/.MinMacs.fffff$rl_nl" "$rl_sa/.MinMacs.fffff" "$rl_sh/.Trash/MinMacs staged eeeeee.app"
for d in bbbbbb cccccc dddddd eeeeee "fffff$rl_nl"; do ditto "$APP" "$rl_sa/.MinMacs.$d/new.app"; done
mv "$rl_sa/.MinMacs.dddddd/new.app/Contents/Info.plist" "$rl_sa/.MinMacs.dddddd/new.app/Contents/Other.plist"
ln -s Other.plist "$rl_sa/.MinMacs.dddddd/new.app/Contents/Info.plist"
for d in "$rl_left_dir" "$rl_sa/.MinMacs.dddddd" "$rl_sa/.MinMacs.eeeeee" "$rl_sa/.MinMacs.fffff$rl_nl"; do touch -t 200001010000 "$d"; done
touch "$rl_sa/.MinMacs.cccccc"
rl_staged
check "release: the next install succeeds with old staged copies there" 0 "$?"
check "release: it reports each of the seven once" 7 "$(rl_notes)"
check "release: and gives no command for any of them" 0 "$(rl_commands)"
check "release: it says where the old copy is and its age in days" 1 \
  "$(grep -F "from an earlier install is at $rl_left, " "$rl/out.txt" | grep -c ', [0-9]* days old\.')"
check "release: an earlier app beside a copy is pointed out" 1 "$(grep -F '/.MinMacs.bbbbbb/new.app, ' "$rl/out.txt" | grep -c 'Check that one first')"
check "release: a name with a newline is shown on one line" 1 "$(grep -cF '/.MinMacs.fffff?/new.app, ' "$rl/out.txt")"
check "release: the old copy is the same one, as it was" "$rl_left_id left" "$(stat -f '%d:%i' "$rl_left" 2>/dev/null) $(cat "$rl_left/left-by-the-test" 2>/dev/null)"
check "release: every other copy, the neighbour and the Trash are still there" yes \
  "$(rl_there "$rl_sa/.MinMacs.aaaaaa/new.app" "$rl_sa/.MinMacs.bbbbbb/new.app" "$rl_sa/.MinMacs.bbbbbb/previous.app" "$rl_sa/.MinMacs.cccccc/new.app" \
    "$rl_sa/.MinMacs.dddddd/new.app" "$rl_sa/.MinMacs.eeeeee/new.app" "$rl_sa/.MinMacs.fffff$rl_nl/new.app" "$rl_sa/.MinMacs.fffff" "$rl_sh/.Trash/MinMacs staged eeeeee.app")"
check "release: the old copy is not what was installed" "no no" \
  "$([ -e "$rl_sa/MinMacs.app/left-by-the-test" ] && echo yes || echo no) $([ "$(stat -f '%d:%i' "$rl_sa/MinMacs.app")" = "$rl_left_id" ] && echo yes || echo no)"
rl_kept=$(sed -n 's/^==> Previous build retained at //p' "$rl/out.txt")
check "release: the new install staged in a folder of its own" "$rl_st_app yes" \
  "$(stat -f '%d:%i' "$rl_kept" 2>/dev/null) $([ "$(dirname "$rl_kept")" != "$rl_left_dir" ] && echo yes || echo no)"
rl_staged
check "release: a retained backup is not reported as a staged copy" "0 7" "$? $(rl_notes)"

rl_sy="$rl/prefix-linked"; mkdir -p "$rl_sy/Applications"
ln -s "$rl_dest" "$rl_sy/Applications/MinMacs.app"
rl_inst --app "$APP" --prefix "$rl_sy"
check "release: refuse a linked destination" 1 "$?"
check "release: the destination link remains intact" "$rl_dest" "$(readlink "$rl_sy/Applications/MinMacs.app")"
ln -s "$APP" "$rl/source.app"
rl_inst --app "$rl/source.app/" --prefix "$rl_p"
check "release: refuse a linked source even with a trailing slash" 1 "$?"

rl_dangling="$rl/prefix-dangling"; mkdir -p "$rl_dangling/Applications"
ln -s ../missing.app "$rl_dangling/Applications/MinMacs.app"
rl_inst --app "$APP" --prefix "$rl_dangling"
check "release: refuse a dangling destination" 1 "$?"
check "release: preserve a dangling destination" ../missing.app "$(readlink "$rl_dangling/Applications/MinMacs.app")"

echo "-- install.sh refuses what is not MinMacs"
rl_q="$rl/prefix-file"; mkdir -p "$rl_q/.local/bin"
printf 'standalone locohost\n' >"$rl_q/.local/bin/locohost"
rl_inst --app "$APP" --prefix "$rl_q"
check "release: install with a locohost file exits 0" 0 "$?"
check "release: a locohost file is left as it is" "standalone locohost" "$(cat "$rl_q/.local/bin/locohost")"
check "release: the install says it left the file" yes "$(grep -q 'is a file, not a link' "$rl/out.txt" && echo yes || echo no)"

rl_o="$rl/prefix-other"; mkdir -p "$rl_o/Applications/MinMacs.app/Contents"
cp Info.plist "$rl_o/Applications/MinMacs.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.example.other" "$rl_o/Applications/MinMacs.app/Contents/Info.plist"
rl_inst --app "$APP" --prefix "$rl_o"
check "release: install over another app's MinMacs.app fails" 1 "$?"
check "release: that app is left as it is" com.example.other "$(rl_id "$rl_o/Applications/MinMacs.app" CFBundleIdentifier)"
mkdir -p "$rl/notapp"
rl_inst --app "$rl/notapp" --prefix "$rl_p"
check "release: install of a folder that is not an app fails" 1 "$?"
rl_inst --app "$APP" --prefix "$rl/missing"
check "release: install to a prefix that does not exist fails" 1 "$?"

echo "-- install.sh with a 1.x app, which has no version verb"
# A 1.x app as install.sh sees one: version 1.2.0, a binary that answers no version verb, signed ad hoc again.
rl_one="$rl/one/MinMacs.app"; mkdir -p "$rl/one"; ditto "$APP" "$rl_one"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 1.2.0" "$rl_one/Contents/Info.plist"
printf '#!/bin/sh\n[ "$1" = version ] && { echo "usage: minmacs <command>" >&2; exit 2; }\nexit 0\n' >"$rl_one/Contents/MacOS/MinMacs"
chmod +x "$rl_one/Contents/MacOS/MinMacs"
codesign -s - --force "$rl_one" >/dev/null 2>&1
rl_p1="$rl/prefix-one"; mkdir -p "$rl_p1"
rl_inst --app "$rl_one" --prefix "$rl_p1"
check "release: a 1.x app installs, though it answers no version verb" "0 1.2.0" "$? $(rl_id "$rl_p1/Applications/MinMacs.app" CFBundleShortVersionString)"
check "release: and its minmacs link reaches its binary" yes "$([ -x "$rl_p1/.local/bin/minmacs" ] && echo yes || echo no)"

rl_inst --app "$APP" --prefix "$rl_p1"
check "release: a 2.x upgrade refuses an installed 1.x" 1 "$?"
check "release: the installed 1.x remains intact" 1.2.0 "$(rl_id "$rl_p1/Applications/MinMacs.app" CFBundleShortVersionString)"
rl_inst --app "$rl_one" --prefix "$rl_p1"
check "release: a 1.x install refuses an installed 1.x" 1 "$?"
check "release: and the refusal names 2.x" yes "$(grep -q 'Only an existing 2.x app can be replaced' "$rl/out.txt" && echo yes || echo no)"
rl_inst --app "$rl_one" --prefix "$rl_p"
check "release: refuse a downgrade over 2.x" 1 "$?"
check "release: the installed 2.x remains intact" "$rl_want" "$(rl_id "$rl_dest" CFBundleShortVersionString)"

echo "-- release.sh"
cat >"$rl_fake/git" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$rl/git.log"
exec "$rl_git" "\$@"
EOF
cat >"$rl_fake/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$rl/gh.log"
exit 1
EOF
chmod +x "$rl_fake/git" "$rl_fake/gh"
: >"$rl/git.log"
rl_rel() { PATH="$rl_fake:$PATH" HOME="$rl_home" MINMACS_SIGN_HOOK="${rl_hook:-}" ./release.sh --no-tests --allow-dirty "$@" >"$rl/rel.txt" 2>&1; }

rl_out="$rl/out"
rl_hook="" rl_rel --out "$rl_out"
rl_r=$?
check "release: release.sh exits 0" 0 "$rl_r"
[ "$rl_r" = 0 ] || tail -8 "$rl/rel.txt"
rl_zip="MinMacs-$rl_want.zip"
for f in "$rl_zip" "$rl_zip.sha256" peer-candidates.json RELEASE_NOTES.md minmacs.rb release.txt; do
  check "release: release.sh writes $f" yes "$([ -s "$rl_out/$f" ] && echo yes || echo no)"
done
check "release: the build folder is gone from the release" no "$([ -e "$rl_out/build" ] && echo yes || echo no)"
check "release: shasum -c accepts the checksum" 0 "$(cd "$rl_out" && shasum -a 256 -c "$rl_zip.sha256" >/dev/null 2>&1; echo $?)"
rl_sha=$(shasum -a 256 "$rl_out/$rl_zip" | awk '{print $1}')
mkdir -p "$rl/unzip" && ditto -x -k "$rl_out/$rl_zip" "$rl/unzip"
check "release: the zip holds MinMacs.app at its top" "$rl_want" "$(rl_id "$rl/unzip/MinMacs.app" CFBundleShortVersionString)"
check "release: the zip's app is universal" "x86_64 arm64" "$(lipo -archs "$rl/unzip/MinMacs.app/Contents/MacOS/MinMacs" 2>/dev/null)"
check "release: the zip's app is signed" 0 "$(codesign --verify "$rl/unzip/MinMacs.app" 2>/dev/null; echo $?)"
python3 -I packaging/verify-release.py "$rl/unzip/MinMacs.app" >"$rl/verified.json" &&
  cmp "$rl/verified.json" "$rl_out/peer-candidates.json"
check "release: archived hardened helpers and peer identities match" 0 "$?"
check "release: the notes start with the version" "# MinMacs $rl_want" "$(head -1 "$rl_out/RELEASE_NOTES.md")"
check "release: the notes hold the changelog's section" yes "$(grep -q '^### Changed from LocoHost' "$rl_out/RELEASE_NOTES.md" && echo yes || echo no)"
check "release: the notes stop at the next version" 0 "$(grep -c '^## \[' "$rl_out/RELEASE_NOTES.md")"
check "release: the notes give the checksum" yes "$(grep -q "$rl_sha" "$rl_out/RELEASE_NOTES.md" && echo yes || echo no)"
check "release: the notes say the build is not notarized" yes "$(grep -q 'not notarized' "$rl_out/RELEASE_NOTES.md" && echo yes || echo no)"
check "release: release.txt names the version" "version=$rl_want" "$(grep '^version=' "$rl_out/release.txt")"
check "release: release.txt names the commit" "commit=$(git rev-parse HEAD)" "$(grep '^commit=' "$rl_out/release.txt")"
check "release: release.txt says build.sh made the app" "source=build.sh" "$(grep '^source=' "$rl_out/release.txt")"
check "release: release.txt says ad-hoc" "signing=ad-hoc, not notarized" "$(grep '^signing=' "$rl_out/release.txt")"
check "release: release.txt says the tests were skipped" "tests=skipped" "$(grep '^tests=' "$rl_out/release.txt")"

echo "-- the cask"
rl_cask="$rl_out/minmacs.rb"
check "release: the cask has the version" "version \"$rl_want\"" "$(grep -o 'version "[^"]*"' "$rl_cask" | head -1)"
check "release: the cask has the zip's checksum" "sha256 \"$rl_sha\"" "$(grep -o 'sha256 "[^"]*"' "$rl_cask")"
check "release: the cask names the zip release.sh made" yes \
  "$(grep -q 'releases/download/v#{version}/MinMacs-#{version}.zip' "$rl_cask" && echo yes || echo no)"
check "release: the cask has no placeholder left" 0 "$(grep -c '@[A-Z0-9_]*@' "$rl_cask")"
check "release: the cask links minmacs and locohost" 2 "$(grep -c '^ *binary .*target: "\(minmacs\|locohost\)"' "$rl_cask")"
check "release: the cask needs macOS 14" yes "$(grep -q 'depends_on macos: ">= :sonoma"' "$rl_cask" && echo yes || echo no)"
if [ -x /usr/bin/ruby ]; then
  check "release: the cask is valid Ruby" "Syntax OK" "$(/usr/bin/ruby -c "$rl_cask" 2>&1)"
fi

echo "-- release.sh publishes nothing"
check "release: release.sh never ran gh" no "$([ -s "$rl/gh.log" ] && echo yes || echo no)"
check "release: release.sh never ran git push, tag or commit" 0 "$(grep -cE '^(push|tag|commit)( |$)' "$rl/git.log")"
check "release: release.sh only read git" yes \
  "$([ -s "$rl/git.log" ] && ! grep -vqE '^(rev-parse|status)( |$)' "$rl/git.log" && echo yes || echo no)"

echo "-- release.sh refuses"
printf '# Changelog\n\n## [0.0.1] - 2020-01-01\n\n- Old.\n' >"$rl/CHANGELOG.md"
rl_hook="" rl_rel --out "$rl/out-nolog" --changelog "$rl/CHANGELOG.md"
check "release: no section for the version fails" 1 "$?"
check "release: and makes no zip" no "$([ -e "$rl/out-nolog/$rl_zip" ] && echo yes || echo no)"
mkdir -p "$rl/busy" && printf 'keep\n' >"$rl/busy/notes.txt"
rl_hook="" rl_rel --out "$rl/busy"
check "release: an out folder with other files fails" 1 "$?"
check "release: and its files stay" keep "$(cat "$rl/busy/notes.txt" 2>/dev/null)"

echo "-- the signing hook, issue #40"
rl_hook="$rl/hook.sh"
cat >"$rl_hook" <<EOF
#!/bin/sh
printf '%s %s\n' "\$1" "\$(basename "\$2")" >>"$rl/hook.log"
exit 0
EOF
chmod +x "$rl_hook"
rl_rel --out "$rl/out-hook" --app "$APP"
rl_r=$?
check "release: release.sh with a hook exits 0" 0 "$rl_r"
[ "$rl_r" = 0 ] || tail -8 "$rl/rel.txt"
check "release: the hook signs the app, then notarizes the zip" "sign MinMacs.app,notarize $rl_zip" \
  "$(paste -sd, "$rl/hook.log" 2>/dev/null)"
check "release: release.txt names a given app" "source=given: $APP" "$(grep '^source=' "$rl/out-hook/release.txt")"
check "release: release.txt says the hook ran" "signing=signed and notarized through the hook" "$(grep '^signing=' "$rl/out-hook/release.txt")"
# A hook that signs without the entitlements file, or with a broader copy, stops the release.
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force --sign - "$2"\nexit 0\n' >"$rl_hook"
rl_rel --out "$rl/out-noent" --app "$APP"
check "release: a signature without the entitlements stops the release" 1 "$?"
check "release: and says why" 1 "$(grep -c 'entitlements are not packaging/MinMacs.entitlements' "$rl/rel.txt")"
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force --sign - --entitlements "%s" "$2"\nexit 0\n' "$ROOT/packaging/MinMacs.entitlements" >"$rl_hook"
rl_rel --out "$rl/out-no-runtime" --app "$APP"
check "release: correct app entitlements without hardened runtime fail" 1 "$?"
cp packaging/MinMacs.entitlements "$rl/broad.entitlements"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$rl/broad.entitlements" >/dev/null
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force -o runtime --sign - --entitlements "%s" "$2"\nexit 0\n' "$rl/broad.entitlements" >"$rl_hook"
rl_rel --out "$rl/out-broad" --app "$APP"
check "release: a signature with an extra entitlement stops the release" 1 "$?"
cat >"$rl/int.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.automation.apple-events</key>
	<integer>1</integer>
</dict>
</plist>
EOF
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force -o runtime --sign - --entitlements "%s" "$2"\nexit 0\n' "$rl/int.entitlements" >"$rl_hook"
rl_rel --out "$rl/out-intent" --app "$APP"
check "release: a signature with integer 1 instead of true stops the release" 1 "$?"
check "release: and leaves no wrong-type zip" no "$([ -e "$rl/out-intent/$rl_zip" ] && echo yes || echo no)"
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force -o runtime --sign - --entitlements "%s" "$2"\n[ "$1" = notarize ] && codesign --force --options runtime --sign - "$3"\nexit 0\n' "$ROOT/packaging/MinMacs.entitlements" >"$rl_hook"
rl_rel --out "$rl/out-notarize-strip" --app "$APP"
check "release: a notarize hook that drops entitlements stops the release" 1 "$?"
check "release: and leaves no stripped zip" no "$([ -e "$rl/out-notarize-strip/$rl_zip" ] && echo yes || echo no)"
cat >"$rl/mix-arch.sh" <<EOF
#!/bin/sh
set -eu
app="\$1"; work="\$2"
bin="\$app/Contents/MacOS/MinMacs"
rm -rf "\$work"; mkdir -p "\$work"
lipo "\$bin" -thin arm64 -output "\$work/arm64"
lipo "\$bin" -thin x86_64 -output "\$work/x86_64"
cp "\$work/arm64" "\$bin"
codesign --force -o runtime --sign - --entitlements "$ROOT/packaging/MinMacs.entitlements" "\$app" 2>/dev/null
cp "\$bin" "\$work/arm64.signed"
cp "\$work/x86_64" "\$bin"
codesign --force -o runtime --sign - --entitlements "$rl/int.entitlements" "\$app" 2>/dev/null
cp "\$bin" "\$work/x86_64.signed"
lipo -create "\$work/arm64.signed" "\$work/x86_64.signed" -output "\$bin"
EOF
chmod +x "$rl/mix-arch.sh"
printf '#!/bin/sh\n[ "$1" = sign ] && "%s" "$2" "%s"\nexit 0\n' "$rl/mix-arch.sh" "$rl/slice-sign" >"$rl_hook"
rl_rel --out "$rl/out-slice-sign" --app "$APP"
check "release: bad x86_64 slice entitlement at sign stops the release" 1 "$?"
check "release: and leaves no mixed-slice zip or checksum" "no no" \
  "$([ -e "$rl/out-slice-sign/$rl_zip" ] && echo yes || echo no) $([ -e "$rl/out-slice-sign/$rl_zip.sha256" ] && echo yes || echo no)"
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force -o runtime --sign - --entitlements "%s" "$2"\n[ "$1" = notarize ] && "%s" "$3" "%s"\nexit 0\n' \
  "$ROOT/packaging/MinMacs.entitlements" "$rl/mix-arch.sh" "$rl/slice-notarize" >"$rl_hook"
rl_rel --out "$rl/out-slice-notarize" --app "$APP"
check "release: bad x86_64 slice entitlement at notarize stops the release" 1 "$?"
check "release: and removes zip and checksum after bad notarize slice" "no no" \
  "$([ -e "$rl/out-slice-notarize/$rl_zip" ] && echo yes || echo no) $([ -e "$rl/out-slice-notarize/$rl_zip.sha256" ] && echo yes || echo no)"
mkdir -p "$rl/fake-ditto"
cat >"$rl/fake-ditto/ditto" <<EOF
#!/bin/sh
if [ "\$1" = "-x" ]; then
  /usr/bin/ditto "$rl/out-slice-sign/build/MinMacs.app" "\$4/MinMacs.app"
  exit \$?
fi
exec /usr/bin/ditto "\$@"
EOF
chmod +x "$rl/fake-ditto/ditto"
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force -o runtime --sign - --entitlements "%s" "$2"\nexit 0\n' "$ROOT/packaging/MinMacs.entitlements" >"$rl_hook"
PATH="$rl/fake-ditto:$rl_fake:$PATH" HOME="$rl_home" MINMACS_SIGN_HOOK="$rl_hook" \
  ./release.sh --no-tests --allow-dirty --out "$rl/out-slice-zip" --app "$APP" >"$rl/rel.txt" 2>&1
check "release: bad x86_64 slice entitlement in unpacked zip stops the release" 1 "$?"
check "release: and removes zip and checksum after bad zip slice" "no no" \
  "$([ -e "$rl/out-slice-zip/$rl_zip" ] && echo yes || echo no) $([ -e "$rl/out-slice-zip/$rl_zip.sha256" ] && echo yes || echo no)"
printf '#!/bin/sh\nif [ "$1" = sign ]; then printf "#!/bin/sh\\nexit 0\\n" >"$2/Contents/MacOS/MinMacs"; chmod +x "$2/Contents/MacOS/MinMacs"; codesign --force -o runtime --sign - --entitlements "%s" "$2"; fi\nexit 0\n' "$ROOT/packaging/MinMacs.entitlements" >"$rl_hook"
rl_rel --out "$rl/out-nonmacho" --app "$APP"
check "release: non-Mach-O executable fails entitlement arch check closed" 1 "$?"
check "release: and leaves no non-Mach-O zip or checksum" "no no" \
  "$([ -e "$rl/out-nonmacho/$rl_zip" ] && echo yes || echo no) $([ -e "$rl/out-nonmacho/$rl_zip.sha256" ] && echo yes || echo no)"
printf '#!/bin/sh\n[ "$1" = sign ] && codesign --force -o runtime --sign - --entitlements "%s" "$2"\nexit 0\n' "$ROOT/packaging/MinMacs.entitlements" >"$rl_hook"
rl_rel --out "$rl/out-ent" --app "$APP"
check "release: a signature with exactly the entitlements file goes on" 0 "$?"
printf '#!/bin/sh\nexit 3\n' >"$rl_hook"
rl_rel --out "$rl/out-badhook" --app "$APP"
check "release: a failing hook stops the release" 1 "$?"
check "release: and leaves no checksum" no "$([ -e "$rl/out-badhook/$rl_zip.sha256" ] && echo yes || echo no)"
rl_hook=""

mkdir -p "$rl/fake-mktemp"
cat >"$rl/fake-mktemp/mktemp" <<EOF
#!/bin/sh
if [ -e "$rl/out-mktemp/$rl_zip" ] && [ -e "$rl/out-mktemp/$rl_zip.sha256" ]; then
  printf 'both-existed\n' >"$rl/mktemp.seen"
fi
exit 1
EOF
chmod +x "$rl/fake-mktemp/mktemp"
PATH="$rl/fake-mktemp:$rl_fake:$PATH" HOME="$rl_home" MINMACS_SIGN_HOOK="" \
  ./release.sh --no-tests --allow-dirty --out "$rl/out-mktemp" --app "$APP" >"$rl/rel.txt" 2>&1
check "release: mktemp failure during zip check stops the release" 1 "$?"
check "release: zip and checksum existed when mktemp ran" both-existed "$(cat "$rl/mktemp.seen" 2>/dev/null)"
check "release: mktemp failure removes both zip and checksum" "no no" \
  "$([ -e "$rl/out-mktemp/$rl_zip" ] && echo yes || echo no) $([ -e "$rl/out-mktemp/$rl_zip.sha256" ] && echo yes || echo no)"

echo "-- install.sh from the release zip"
rl_z="$rl/prefix-zip"; mkdir -p "$rl_z"
rl_inst --zip "$rl_out/$rl_zip" --prefix "$rl_z"
check "release: install --zip with its .sha256 exits 0" 0 "$?"
check "release: the zip's app is installed" "$rl_want" "$(rl_id "$rl_z/Applications/MinMacs.app" CFBundleShortVersionString)"
check "release: the zip install links minmacs" "MinMacs $rl_want, phase 1" "$("$rl_z/.local/bin/minmacs" version 2>/dev/null)"
cp "$rl_out/$rl_zip" "$rl/$rl_zip"
rl_inst --zip "$rl/$rl_zip" --prefix "$rl_z"
check "release: a zip with no checksum is refused" 1 "$?"
rl_inst --zip "$rl/$rl_zip" --prefix "$rl_z" --sha256 0000000000000000000000000000000000000000000000000000000000000000
check "release: a zip with the wrong checksum is refused" 1 "$?"
check "release: the refusal names the mismatch" yes "$(grep -q 'checksum mismatch' "$rl/out.txt" && echo yes || echo no)"
rl_zip_id=$(stat -f '%d:%i' "$rl_z/Applications/MinMacs.app")
rl_inst --zip "$rl/$rl_zip" --prefix "$rl_z" --sha256 "$rl_sha"
check "release: a zip with --sha256 exits 0" 0 "$?"

rl_zip_old=$(sed -n 's/^==> Previous build retained at //p' "$rl/out.txt")
check "release: zip upgrades retain the previous app" "$rl_zip_id" "$(stat -f '%d:%i' "$rl_zip_old" 2>/dev/null)"

echo "-- uninstall.sh"
mkdir -p "$rl_p/Library/Application Support/MinMacs/locohost"
printf '{"kept":1}\n' >"$rl_p/Library/Application Support/MinMacs/locohost/rules.json"
ln -s /usr/bin/true "$rl_z/.local/bin/other"
rl_uninst --prefix "$rl_p"
check "release: uninstall exits 0" 0 "$?"
check "release: the app is gone" no "$([ -e "$rl_dest" ] && echo yes || echo no)"
check "release: the minmacs link is gone" no "$([ -L "$rl_p/.local/bin/minmacs" ] && echo yes || echo no)"
check "release: the locohost link is gone" no "$([ -L "$rl_p/.local/bin/locohost" ] && echo yes || echo no)"
check "release: the data stays without --purge" '{"kept":1}' "$(cat "$rl_p/Library/Application Support/MinMacs/locohost/rules.json" 2>/dev/null)"
check "release: uninstall says where the data stays" yes "$(grep -q 'Kept your data' "$rl/out.txt" && echo yes || echo no)"

rl_uninst --prefix "$rl_q"
check "release: uninstall leaves a locohost file" "standalone locohost" "$(cat "$rl_q/.local/bin/locohost" 2>/dev/null)"
ln -sf /usr/bin/true "$rl_z/.local/bin/locohost"
rl_uninst --prefix "$rl_z"
check "release: uninstall leaves a locohost link to something else" /usr/bin/true "$(readlink "$rl_z/.local/bin/locohost")"
check "release: uninstall leaves other links" /usr/bin/true "$(readlink "$rl_z/.local/bin/other")"
rl_uninst --prefix "$rl_o"
check "release: uninstall leaves another app's MinMacs.app" com.example.other "$(rl_id "$rl_o/Applications/MinMacs.app" CFBundleIdentifier)"

rl_uninst --prefix "$rl_p" --purge
check "release: uninstall --purge exits 0" 0 "$?"
check "release: --purge moves the data out" no "$([ -e "$rl_p/Library/Application Support/MinMacs" ] && echo yes || echo no)"
check "release: --purge puts the data in the prefix's Trash" '{"kept":1}' \
  "$(cat "$rl_p/.Trash/"MinMacs\ data*/locohost/rules.json 2>/dev/null)"

echo "-- a prefix with a space in it"
rl_s="$rl/prefix with space"; mkdir -p "$rl_s"
rl_inst --app "$APP" --prefix "$rl_s"
check "release: install to a prefix with a space exits 0" 0 "$?"
check "release: the app is under the spaced prefix" no.guerrilla.minmacs "$(rl_id "$rl_s/Applications/MinMacs.app" CFBundleIdentifier)"
rl_uninst --prefix "$rl_s"
check "release: uninstall from a prefix with a space exits 0" 0 "$?"
check "release: uninstall removes the app under the spaced prefix" no "$([ -e "$rl_s/Applications/MinMacs.app" ] && echo yes || echo no)"
check "release: uninstall removes the link under the spaced prefix" no "$([ -L "$rl_s/.local/bin/minmacs" ] && echo yes || echo no)"
check "release: each script's help ends before its code" 0 \
  "$(for s in install.sh uninstall.sh release.sh; do ./$s --help; done | grep -cE '^set -')"
# The help is the whole comment block after the shebang, with no line cut off at its end.
for s in install.sh uninstall.sh release.sh; do
  check "release: $s --help prints its header's last line" \
    "$(awk 'NR == 1 { next } !/^#/ { exit } { l = $0 } END { sub(/^# ?/, "", l); print l }' "$s")" "$(./$s --help | tail -1)"
  check "release: $s --help prints every header line" \
    "$(awk 'NR == 1 { next } !/^#/ { exit } { n++ } END { print n }' "$s")" "$(./$s --help | wc -l | tr -d ' ')"
done

echo "-- nothing outside the prefix"
# build.sh runs python3, which keeps its bytecode in ~/Library/Caches/com.apple.python. Nothing else may be there.
check "release: the fake home stays empty" 0 \
  "$(find "$rl_home" -mindepth 1 | grep -vE "^$rl_home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$" | grep -c .)"
check "release: the person's install is the same as before" "$rl_before" "$(rl_sum)"
