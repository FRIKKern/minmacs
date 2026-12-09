# Exercise build.sh with fixture tools and an install that stays inside MINMACS_HOME.
bs="$MINMACS_HOME/build-signing.$$"
mkdir -p "$bs/bin" "$bs/Sources" "$bs/registry/clutter" "$bs/registry/remote" "$bs/packaging" "$bs/home"
cp Info.plist "$bs/"
sed 's|^LSREG=.*|LSREG="$PWD/bin/lsregister"|' build.sh >"$bs/build.sh"
for bs_file in Sources/fake.m registry/clutter/fake.json registry/remote/fake.json packaging/MinMacs.entitlements; do
  : >"$bs/$bs_file"
done
cat >"$bs/bin/clang" <<'EOF'
#!/bin/sh
for arg in "$@"; do last=$arg; done
touch "$last"
EOF
cat >"$bs/bin/security" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$BS_SECURITY_LOG"
exit 1
EOF
cat >"$bs/bin/codesign" <<'EOF'
#!/bin/sh
[ "$1" = --force ] && [ "$2" = --sign ] || exit 2
printf '%s\n' "$3" >"$BS_SIGN_LOG"
EOF
printf '#!/bin/sh\necho x86_64 arm64\n' >"$bs/bin/lipo"
printf '#!/bin/sh\nexit 0\n' >"$bs/bin/lsregister"
chmod +x "$bs/bin/"*
bs_build() (
  unset MINMACS_SIGN_IDENTITY
  if [ "$#" -gt 1 ]; then export MINMACS_SIGN_IDENTITY="$2"; fi
  : >"$bs/signed"
  PATH="$bs/bin:$PATH" HOME="$bs/home" BUILD_DIR="$bs/out" BS_SECURITY_LOG="$bs/security.log" BS_SIGN_LOG="$bs/signed" \
    sh "$bs/build.sh" "$1" </dev/null >"$bs/build.out" 2>&1
)
: >"$bs/security.log"
bs_build --no-install
check "build: a non-interactive build with no signing env succeeds" 0 "$?"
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
bs_build --install 'Developer ID Application: Fixture (TEAM)'
check "build: an explicit Developer ID is passed to codesign" 'Developer ID Application: Fixture (TEAM)' "$(cat "$bs/signed")"
check "build: a signed install explains how to verify access and restart" '1 1' \
  "$(grep -c 'Quit MinMacs' "$bs/build.out") $(grep -c 'Privacy & Security > Full Disk Access' "$bs/build.out")"
