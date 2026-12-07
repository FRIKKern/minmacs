#!/bin/sh
# Builds a release on this Mac: the app, its zip, the checksum, the release notes and the Homebrew cask.
# It publishes nothing. It never tags, pushes or calls gh. packaging/README.md has the steps a person takes after it.
#
#   ./release.sh                   the version in Info.plist, into build/release/<version>
#
# Options:
#   --out DIR          the release folder. Default: build/release/<version>.
#   --changelog FILE   the changelog to take the notes from. Default: CHANGELOG.md.
#   --app PATH         package this MinMacs.app instead of building one. release.txt says so. For tests and retries.
#   --no-tests         skip ./test.sh. By default the whole suite runs first and a failure stops the release.
#   --allow-dirty      build from a working tree with changes not committed. release.txt says so.
#   MINMACS_SIGN_HOOK  an executable that signs and notarizes, issue #40. Without it the build stays ad-hoc signed.
#                      It is called as `<hook> sign <app>`, then `<hook> notarize <zip> <app>`.
#
# The release folder holds:
#   MinMacs-<version>.zip          MinMacs.app, made with ditto --keepParent
#   MinMacs-<version>.zip.sha256   shasum -a 256 of the zip, in shasum's format
#   RELEASE_NOTES.md               the version's section of the changelog, with install lines and the checksum
#   minmacs.rb                     packaging/minmacs.rb.in with the version and checksum filled in
#   release.txt                    the version, commit, signing state and architectures, one key=value a line
set -eu
cd "$(dirname "$0")"
ROOT=$(pwd -P)

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

RELEASE_DONE=0; ZIP=""; CHECK=""
cleanup_incomplete() {
  if [ -n "$CHECK" ]; then rm -rf "$CHECK"; fi
  if [ "$RELEASE_DONE" != 1 ] && [ -n "$OUT" ] && [ -n "$ZIP" ]; then
    rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"
  fi
}
trap cleanup_incomplete EXIT
trap 'exit 1' HUP INT TERM

OUT=""; CHANGELOG="$ROOT/CHANGELOG.md"; TESTS=1; DIRTY_OK=0; GIVEN=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || die "--out needs a folder"; OUT="$2"; shift 2 ;;
    --changelog) [ $# -ge 2 ] || die "--changelog needs a file"; CHANGELOG="$2"; shift 2 ;;
    --app) [ $# -ge 2 ] || die "--app needs a path"; GIVEN="$2"; shift 2 ;;
    --no-tests) TESTS=0; shift ;;
    --allow-dirty) DIRTY_OK=1; shift ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1. Try --help." ;;
  esac
done

# 1. The version lives in Info.plist only.
V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
case "$V" in [0-9]*.[0-9]*.[0-9]*) ;; *) die "Info.plist has version '$V', which is not X.Y.Z" ;; esac
case "$V" in *[!0-9.]*) die "Info.plist has version '$V', which is not X.Y.Z" ;; esac
[ -n "$OUT" ] || OUT="$ROOT/build/release/$V"
case "$OUT" in /*) ;; *) OUT="$ROOT/$OUT" ;; esac

# 2. The notes come from the changelog's section for this version.
[ -f "$CHANGELOG" ] || die "no changelog at $CHANGELOG"
SECTION=$(awk -v h="## [$V]" 'index($0, h) == 1 {f = 1; next} f && /^## \[/ {exit} f {print}' "$CHANGELOG")
[ -n "$(printf '%s' "$SECTION" | tr -d '[:space:]')" ] || die "$CHANGELOG has no '## [$V]' section, or it is empty"
DATE=$(grep -m1 -F "## [$V]" "$CHANGELOG" | sed -n 's/.*\] - \([0-9-]*\).*/\1/p')

# 3. The tree the release is built from.
COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)
DIRTY=no
[ -z "$(git status --porcelain 2>/dev/null)" ] || DIRTY=yes
if [ "$DIRTY" = yes ] && [ "$DIRTY_OK" = 0 ]; then
  die "the working tree has changes not committed. Commit them, or pass --allow-dirty for a build to try out."
fi

# 4. The tests, unless skipped.
if [ "$TESTS" = 1 ]; then
  say "Running ./test.sh"
  ./test.sh || die "./test.sh failed, so there is no release. --no-tests skips it."
fi

# 5. The build, into the release folder.
# A folder that holds anything but an earlier release is never cleared.
if [ -d "$OUT" ] && [ -n "$(ls -A "$OUT")" ] && [ ! -f "$OUT/release.txt" ]; then
  die "$OUT holds files that are not a release. Give --out an empty or new folder."
fi
rm -rf "$OUT"; mkdir -p "$OUT"
APP="$OUT/build/MinMacs.app"
if [ -n "$GIVEN" ]; then
  [ -x "$GIVEN/Contents/MacOS/MinMacs" ] || die "$GIVEN is not a MinMacs.app"
  say "Packaging $GIVEN"
  mkdir -p "$OUT/build" && ditto "$GIVEN" "$APP"
  SOURCE="given: $GIVEN"
else
  say "Building MinMacs $V"
  BUILD_DIR="$OUT/build" ./build.sh --no-install >/dev/null || die "build.sh failed"
  SOURCE=build.sh
fi
[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")" = "$V" ] \
  || die "the built app does not say version $V"
ARCHS=$(lipo -archs "$APP/Contents/MacOS/MinMacs")

# 6. Signing and notarizing, issue #40. Only through the hook.
HOOK="${MINMACS_SIGN_HOOK:-}"
SIGNING="ad-hoc, not notarized"
check_entitlements() (
  # The signature holds exactly packaging/MinMacs.entitlements on every architecture slice:
  # not a stale copy, not a broader one, and exact types.
  set -f
  exec_name=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$1/Contents/Info.plist" 2>/dev/null) || exit 1
  [ -n "$exec_name" ] || exit 1
  case "$exec_name" in */*) exit 1 ;; esac
  exec_bin="$1/Contents/MacOS/$exec_name"
  [ -f "$exec_bin" ] || exit 1
  archs=$(lipo -archs "$exec_bin" 2>/dev/null) || exit 1
  arch_count=0
  for arch in $archs; do
    case "$arch" in ""|-*) exit 1 ;; esac
    arch_count=$((arch_count + 1))
    ent_xml=$(codesign -d --architecture "$arch" --entitlements - --xml "$1" 2>/dev/null) || exit 1
    printf '%s' "$ent_xml" | python3 -I -c 'import plistlib, sys
def same(a, b):
  if type(a) is not type(b): return False
  if isinstance(a, dict): return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
  if isinstance(a, list): return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
  return a == b
got = plistlib.loads(sys.stdin.buffer.read() or b"<plist><dict/></plist>")
with open(sys.argv[1], "rb") as f:
  want = plistlib.load(f)
sys.exit(0 if same(got, want) else 1)' "$ROOT/packaging/MinMacs.entitlements" 2>/dev/null || exit 1
  done
  [ "$arch_count" -gt 0 ] || exit 1
)
if [ -n "$HOOK" ]; then
  [ -x "$HOOK" ] || die "MINMACS_SIGN_HOOK=$HOOK is not an executable"
  say "Signing through $HOOK"
  "$HOOK" sign "$APP" || die "the signing hook failed"
  codesign --verify --deep --strict "$APP" 2>/dev/null || die "the signed app fails codesign --verify --strict"
  check_entitlements "$APP" \
    || die "the signed app's entitlements are not packaging/MinMacs.entitlements; sign with --entitlements packaging/MinMacs.entitlements"
fi

ZIP="MinMacs-$V.zip"
zipit() { rm -f "$OUT/$ZIP"; ditto -c -k --keepParent "$APP" "$OUT/$ZIP" || { rm -f "$OUT/$ZIP"; die "ditto could not zip the app"; }; }
zipit

if [ -n "$HOOK" ]; then
  say "Notarizing through $HOOK"
  "$HOOK" notarize "$OUT/$ZIP" "$APP" || { rm -f "$OUT/$ZIP"; die "the notarizing hook failed"; }
  codesign --verify --deep --strict "$APP" 2>/dev/null || { rm -f "$OUT/$ZIP"; die "the notarized app fails codesign --verify --strict"; }
  check_entitlements "$APP" \
    || { rm -f "$OUT/$ZIP"; die "the notarized app's entitlements are not packaging/MinMacs.entitlements; sign with --entitlements packaging/MinMacs.entitlements"; }
  zipit   # again, so the zip holds the stapled app
  SIGNING="signed and notarized through the hook"
fi

# 7. The checksum, in shasum's own format, so shasum -c checks it.
(cd "$OUT" && shasum -a 256 "$ZIP" > "$ZIP.sha256") || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "shasum could not hash the zip"; }
SHA=$(awk '{print $1}' "$OUT/$ZIP.sha256") || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "could not read the zip checksum"; }
[ -n "$SHA" ] || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "could not read the zip checksum"; }

# 8. A check of the zip itself: it unpacks to the same app.
CHECK=$(mktemp -d "${TMPDIR:-/tmp}/minmacs-release-check.XXXXXX") \
  || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "could not make a temporary folder to check the zip"; }
ditto -x -k "$OUT/$ZIP" "$CHECK" || { rm -rf "$CHECK" "$OUT/$ZIP" "$OUT/$ZIP.sha256"; CHECK=""; die "the zip does not unpack"; }
got=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$CHECK/MinMacs.app/Contents/Info.plist" 2>/dev/null) || got=""
signed=0
ent_ok=0
if [ -n "$HOOK" ]; then
  codesign --verify --deep --strict "$CHECK/MinMacs.app" 2>/dev/null || signed=$?
  check_entitlements "$CHECK/MinMacs.app" || ent_ok=$?
else
  codesign --verify "$CHECK/MinMacs.app" 2>/dev/null || signed=$?
fi
rm -rf "$CHECK"
CHECK=""
[ "$got" = "$V" ] || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "the zip holds version '$got', not $V"; }
[ "$signed" = 0 ] || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "the app in the zip fails codesign --verify${HOOK:+ --deep --strict}"; }
[ "$ent_ok" = 0 ] || { rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"; die "the app in the zip's entitlements are not packaging/MinMacs.entitlements; sign with --entitlements packaging/MinMacs.entitlements"; }

# 9. The release notes.
if [ "$SIGNING" = "ad-hoc, not notarized" ]; then
  CAVEAT="MinMacs is ad-hoc signed and not notarized yet, so macOS blocks the first open. Open it once, then choose Open Anyway in System Settings, Privacy and Security."
else
  CAVEAT="MinMacs is signed with a Developer ID and notarized."
fi
{
  printf '# MinMacs %s\n\n' "$V"
  [ -n "$DATE" ] && printf 'Released %s.\n\n' "$DATE"
  printf '%s\n' "$SECTION" | sed -e '/./,$!d'
  printf '\n## Install\n\n'
  printf 'With Homebrew: `brew install --cask frikkern/tap/minmacs`.\n\n'
  printf 'From the zip: download `%s` and `%s.sha256` into one folder, then run `./install.sh --zip %s` from a checkout of this tag.\n\n' "$ZIP" "$ZIP" "$ZIP"
  printf 'From source: `curl -fsSL https://raw.githubusercontent.com/FRIKKern/minmacs/v%s/install.sh | MINMACS_REF=v%s sh`.\n\n' "$V" "$V"
  printf '%s\n\n' "$CAVEAT"
  printf 'SHA-256 of `%s`: `%s`\n' "$ZIP" "$SHA"
} > "$OUT/RELEASE_NOTES.md"

# 10. The cask for the tap.
sed -e "s|@VERSION@|$V|g" -e "s|@SHA256@|$SHA|g" -e "s|@SIGNING_CAVEAT@|$CAVEAT|g" \
  packaging/minmacs.rb.in > "$OUT/minmacs.rb"
grep -q '@[A-Z0-9_]*@' "$OUT/minmacs.rb" && die "packaging/minmacs.rb.in has a placeholder release.sh does not fill"

# 11. What was built, for the person who publishes it.
{
  printf 'version=%s\n' "$V"
  printf 'commit=%s\n' "$COMMIT"
  printf 'uncommitted_changes=%s\n' "$DIRTY"
  printf 'source=%s\n' "$SOURCE"
  printf 'archs=%s\n' "$ARCHS"
  printf 'signing=%s\n' "$SIGNING"
  printf 'tests=%s\n' "$([ "$TESTS" = 1 ] && echo passed || echo skipped)"
  printf 'zip=%s\n' "$ZIP"
  printf 'sha256=%s\n' "$SHA"
  printf 'built=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$OUT/release.txt"
rm -rf "$OUT/build"
RELEASE_DONE=1

say "Release $V is in $OUT"
say "Nothing was published. packaging/README.md lists the steps: tag v$V, make the GitHub release, copy minmacs.rb into the tap."
