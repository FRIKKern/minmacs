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
[ "$*" = 'find-identity -v -p codesigning' ] || exit 2
if [ "$BS_IDENTITIES" = unavailable ]; then exit 1; fi
cat "$BS_IDENTITIES"
EOF
cat >"$bs/bin/codesign" <<'EOF'
#!/bin/sh
[ "$1" = --force ] && [ "$2" = --sign ] || exit 2
printf '%s\n' "$3" >>"$BS_SIGN_LOG"
EOF
printf '#!/bin/sh\necho x86_64 arm64\n' >"$bs/bin/lipo"
printf '#!/bin/sh\nexit 0\n' >"$bs/bin/lsregister"
chmod +x "$bs/bin/"*
cat >"$bs/identities" <<'EOF'
  1) 9999999999999999999999999999999999999999 "Apple Development: Fixture (TEAM)"
  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Developer ID Application: Second Fixture (TEAM)"
  3) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Fixture (TEAM)"
     3 valid identities found
EOF
printf '     0 valid identities found\n' >"$bs/empty"
cat >"$bs/local-identity" <<'EOF'
  1) CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC "MinMacs Local Signing"
  2) 1111111111111111111111111111111111111111 "Developer ID Installer: Fixture (TEAM)"
     2 valid identities found
EOF
bs_build() {
  PATH="$bs/bin:$PATH" HOME="$bs/home" BUILD_DIR="$bs/out" MINMACS_SIGN_IDENTITY="$1" \
    BS_IDENTITIES="$2" BS_SIGN_LOG="$bs/signed" sh "$bs/build.sh" "$3" >"$bs/build.out" 2>&1
}
bs_build 'Fixture Local Signing' "$bs/identities" --no-install
check "build: a configured signing identity wins" 'Fixture Local Signing' "$(tail -1 "$bs/signed")"
bs_build '' "$bs/identities" --no-install
check "build: automatically picks a stable signing identity" AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "$(tail -1 "$bs/signed")"
bs_build '' "$bs/local-identity" --no-install
check "build: a trusted local signing certificate can sign the app" CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC "$(tail -1 "$bs/signed")"
bs_build - "$bs/identities" --no-install
check "build: an explicit ad hoc choice overrides Keychain" - "$(tail -1 "$bs/signed")"
check "build: a build alone gives no restart instructions" 0 "$(grep -c 'Quit MinMacs' "$bs/build.out")"
bs_build '' unavailable --no-install
check "build: unavailable Keychain lookup falls back to ad hoc" - "$(tail -1 "$bs/signed")"
bs_build '' "$bs/empty" --install
check "build: no signing identity falls back to ad hoc" - "$(tail -1 "$bs/signed")"
check "build: the fixture install links the new binary" yes "$([ -f "$bs/home/.local/bin/minmacs" ] && echo yes || echo no)"
check "build: an install explains how to replace the running copy" 1 "$(grep -c 'Quit MinMacs' "$bs/build.out")"
check "build: an ad hoc install explains how to grant access again" '1 1' \
  "$(grep -ci 'signed ad hoc' "$bs/build.out") $(grep -c 'Privacy & Security > Full Disk Access' "$bs/build.out")"
bs_build '' "$bs/identities" --install
check "build: a signed install explains how to verify access and restart" '1 1' \
  "$(grep -c 'Quit MinMacs' "$bs/build.out") $(grep -c 'Privacy & Security > Full Disk Access' "$bs/build.out")"
