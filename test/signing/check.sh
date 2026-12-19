# Exercise build.sh with fixture tools and an install that stays inside MINMACS_HOME.
bs="$MINMACS_HOME/build-signing.$$"
# With producers.tsv present, the probe packages both agents and clutter.
mkdir -p "$bs/bin" "$bs/tools" "$bs/Sources/Actor" "$bs/packaging" "$bs/home" \
  "$bs/registry/agents" "$bs/registry/clutter" "$bs/registry/remote"
cp Info.plist "$bs/"
cp tools/actor-lib.sh "$bs/tools/"
sed 's|^LSREG=.*|LSREG="$PWD/bin/lsregister"|' build.sh >"$bs/build.sh"
for bs_file in registry/producers.tsv Sources/fake.m Sources/Actor/fake.c registry/clutter/fake.json registry/remote/fake.json packaging/MinMacs.entitlements; do
  : >"$bs/$bs_file"
done
cat >"$bs/bin/clang" <<'EOF'
#!/bin/sh
for arg in "$@"; do last=$arg; done
touch "$last"
EOF
cat >"$bs/bin/libtool" <<'EOF'
#!/bin/sh
[ "$1" = -static ] && [ "$2" = -o ] && touch "$3"
EOF
cat >"$bs/bin/security" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$BS_SECURITY_LOG"
[ "$*" = 'find-identity -v -p codesigning' ] || exit 2
echo '  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Development: Fixture (TEAM)"'
echo '     1 valid identities found'
EOF
cat >"$bs/bin/codesign" <<'EOF'
#!/bin/sh
[ "$1" != --verify ] || exit 0
[ "$2" = -o ] && [ "$3" = runtime ] || exit 2
set -- --force "$4" "$5"
[ "$1" = --force ] && [ "$2" = --sign ] || exit 2
printf '%s\n' "$3" >"$BS_SIGN_LOG"
EOF
cat >"$bs/bin/lipo" <<'EOF'
#!/bin/sh
if [ "$1" = -create ]; then
  for arg in "$@"; do last=$arg; done
  touch "$last"
else
  echo x86_64 arm64
fi
EOF
cat >"$bs/bin/mv" <<'EOF'
#!/bin/sh
for arg in "$@"; do last=$arg; done
# Fail once, so a rollback can still move previous.app home.
if [ "$last" = "${BS_FAIL_DEST:-}" ] && mkdir "$BS_HIT" 2>/dev/null; then exit 1; fi
exec /bin/mv "$@"
EOF
printf '#!/bin/sh\nexit 0\n' >"$bs/bin/lsregister"
chmod +x "$bs/bin/"*
bs_run() {
  : >"$bs/signed"
  : >"$bs/security.log"
  # Capture through a pipe as test/core.sh does. A file redirect makes the first fixture build's final echo fail.
  bs_status=0
  bs_output=$(PATH="$bs/bin:$PATH" HOME="$bs/home" BUILD_DIR="$bs/out" BS_SECURITY_LOG="$bs/security.log" BS_SIGN_LOG="$bs/signed" \
    "$@" </dev/null 2>&1) || bs_status=$?
  printf '%s\n' "$bs_output" >"$bs/build.out" || return
  return "$bs_status"
}
bs_build() (
  unset MINMACS_SIGN_IDENTITY MINMACS_UNATTENDED
  if [ "$#" -gt 1 ]; then export MINMACS_SIGN_IDENTITY="$2"; fi
  bs_run sh "$bs/build.sh" "$1"
)
bs_tty_build() {
  bs_run env -u MINMACS_SIGN_IDENTITY -u MINMACS_UNATTENDED "$@" \
    perl -e 'alarm shift; exec @ARGV' 20 /usr/bin/script -q /dev/null sh "$bs/build.sh" --no-install
}
bs_result=0
bs_build --no-install || bs_result=$?
[ "$bs_result" = 0 ] || tail -n 10 "$bs/build.out" >&2
check "build: a non-interactive build with no signing env succeeds" 0 "$bs_result"
check "build: a non-interactive build signs ad hoc by default" - "$(cat "$bs/signed")"
check "build: a non-interactive build never calls security" "" "$(cat "$bs/security.log")"
check "build: a build alone gives no restart instructions" 0 "$(grep -c 'Quit MinMacs' "$bs/build.out")"
bs_build --no-install -
check "build: an explicit ad hoc choice signs ad hoc" - "$(cat "$bs/signed")"
bs_build --install ''
check "build: an empty signing identity falls back to ad hoc" - "$(cat "$bs/signed")"
check "build: the fixture install links the new binary" yes "$([ -f "$bs/home/.local/bin/minmacs" ] && echo yes || echo no)"
check "build: an install explains how to replace the running copy" 1 "$(grep -c 'Quit MinMacs' "$bs/build.out")"
check "build: an ad hoc install explains how to grant access again" '1 1' \
  "$(grep -ci 'signed ad hoc' "$bs/build.out") $(grep -c 'Privacy & Security > Full Disk Access' "$bs/build.out")"
printf 'previous\n' >"$bs/home/Applications/MinMacs.app/previous-marker"
bs_build --install 'Developer ID Application: Fixture (TEAM)'
check "build: an explicit Developer ID is passed to codesign" 'Developer ID Application: Fixture (TEAM)' "$(cat "$bs/signed")"
check "build: a signed install explains how to verify access and restart" '1 1' \
  "$(grep -c 'Quit MinMacs' "$bs/build.out") $(grep -c 'Privacy & Security > Full Disk Access' "$bs/build.out")"

check "build: explicit replacement retains the previous app for rollback" previous \
  "$(cat "$bs/home/Applications"/.MinMacs.*/previous.app/previous-marker)"
bs_apps="$bs/home/Applications"
bs_dest="$bs_apps/MinMacs.app"
bs_link="$bs/home/.local/bin/minmacs"
printf 'original\n' >"$bs_dest/installed-marker"
for bs_failure in "$bs_dest" "$bs_link"; do
  bs_hit="$bs/hit-${bs_failure##*/}"
  bs_run env BS_FAIL_DEST="$bs_failure" BS_HIT="$bs_hit" sh "$bs/build.sh" --install
  check "build: failed rename to ${bs_failure##*/} rolls back the app and CLI" "1 hit original linked" \
    "$? $([ -d "$bs_hit" ] && echo hit) $(cat "$bs_dest/installed-marker") $([ -f "$bs_link" ] && echo linked)"
done
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.2.0' "$bs_dest/Contents/Info.plist"
bs_build --install -
check "build: refuses to replace 1.2" 1 "$?"
ln -s "$bs_apps" "$bs/apps-alias"
mkdir -p "$bs/other/MinMacs.app" "$bs/linked"
printf 'unrelated\n' >"$bs/other/MinMacs.app/marker"
ln -s "$bs_dest" "$bs/linked/MinMacs.app"
for bs_path in "$bs_apps" "$bs_dest" "$bs_dest/Contents/new" "$bs/home" "$bs/apps-alias" \
               "$bs/home/Other/../Applications" "$bs/linked"; do
  for bs_flag in --no-install --install; do
    bs_run env BUILD_DIR="$bs_path" sh "$bs/build.sh" "$bs_flag"
    check "build: $bs_flag rejects ${bs_path#"$bs"/} before writing" "1 original untouched" \
      "$? $(cat "$bs_dest/installed-marker") $([ ! -s "$bs/signed" ] && [ ! -e "$bs_path/clang.log" ] && echo untouched)"
  done
done
check "build: refusing nested output creates no directory" no "$([ -e "$bs_dest/Contents/new" ] && echo yes || echo no)"
bs_run env BUILD_DIR="$bs/other" sh "$bs/build.sh" --no-install
check "build: a foreign bundle in a separate output directory survives" "1 unrelated" \
  "$? $(cat "$bs/other/MinMacs.app/marker")"
bs_tty_build MINMACS_UNATTENDED=1
check "build: an unattended build with a terminal signs ad hoc" - "$(cat "$bs/signed")"
check "build: an unattended build with a terminal never calls security" "" "$(cat "$bs/security.log")"
bs_tty_build
check "build: a terminal build uses the available signing identity" \
  0123456789ABCDEF0123456789ABCDEF01234567 "$(cat "$bs/signed")"
check "build: a terminal build looks up signing identities once" 'find-identity -v -p codesigning' "$(cat "$bs/security.log")"
bs_tty_build MINMACS_SIGN_IDENTITY='Developer ID Application: Explicit (TEAM)'
check "build: an explicit identity takes precedence with a terminal" 'Developer ID Application: Explicit (TEAM)' "$(cat "$bs/signed")"
check "build: an explicit identity with a terminal skips security" "" "$(cat "$bs/security.log")"
