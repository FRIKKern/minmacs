#!/bin/sh
# Installs MinMacs.app into <prefix>/Applications and links its CLI in <prefix>/.local/bin.
#
#   ./install.sh                             in a checkout: builds it with build.sh, then installs that build
#   ./install.sh --app build/MinMacs.app     installs a build that already exists
#   ./install.sh --zip MinMacs-2.0.0.zip     installs a release zip from release.sh, checked against its .sha256 file
#   curl -fsSL https://raw.githubusercontent.com/FRIKKern/minmacs/main/install.sh | sh
#                                            fetches MINMACS_REF, builds it and installs it
#
# Options. Each env var also works through a pipe.
#   --prefix DIR      install into DIR/Applications and DIR/.local/bin. MINMACS_PREFIX. Default: $HOME.
#   --sha256 HEX      the zip's checksum, when no <zip>.sha256 file sits next to it.
#   --no-checksum     install a zip that has no checksum.
#   --no-launch       install only. MINMACS_NO_LAUNCH=1.
#   --login           also register Launch at Login. MINMACS_LOGIN=1.
#   MINMACS_REF=v2.0.0  the git ref a piped install fetches. Default: legacy, the 1.x line, until 2.0 ships.
#
# What it installs:
#   <prefix>/Applications/MinMacs.app
#   <prefix>/.local/bin/minmacs    a link to the app's binary
#   <prefix>/.local/bin/locohost   a link to the same binary, for a 2.x app. Run under that name it takes LocoHost 1.x commands.
# Replace only an unlinked 2.x app with 2.x. Keep the previous bundle and report its path.
# Leave a standalone locohost alone. Refuse a standalone minmacs.
# A lock older than ten minutes is reported as stale, with how to clear it. Nothing removes it for you.
# A staged copy left by an install that failed is reported with its path, its age and a command that moves it to the
# Trash. No install uses it, writes over it or removes it.
#
# With a prefix other than $HOME the script only copies and links. It never stops, launches or registers an app,
# so tests run it inside their own folder.
set -eu

say() { printf '==> %s\n' "$*"; }
warn() { printf 'note: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

PREFIX="${MINMACS_PREFIX:-$HOME}"
NO_LAUNCH="${MINMACS_NO_LAUNCH:-0}"
LOGIN="${MINMACS_LOGIN:-0}"
REF="${MINMACS_REF:-legacy}"
REPO="https://github.com/FRIKKern/minmacs"
SRC_APP=""; SRC_ZIP=""; SHA=""; NO_SUM=0
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) [ $# -ge 2 ] || die "--prefix needs a folder"; PREFIX="$2"; shift 2 ;;
    --app) [ $# -ge 2 ] || die "--app needs a path"; SRC_APP="$2"; shift 2 ;;
    --zip) [ $# -ge 2 ] || die "--zip needs a path"; SRC_ZIP="$2"; shift 2 ;;
    --sha256) [ $# -ge 2 ] || die "--sha256 needs a checksum"; SHA="$2"; shift 2 ;;
    --no-checksum) NO_SUM=1; shift ;;
    --no-launch) NO_LAUNCH=1; shift ;;
    --login) LOGIN=1; shift ;;
    -h|--help) awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0" 2>/dev/null; exit 0 ;;
    *) die "unknown option $1. Try --help." ;;
  esac
done
[ -n "$SRC_APP" ] && [ -n "$SRC_ZIP" ] && die "give --app or --zip, not both"

[ "$(uname -s)" = Darwin ] || die "MinMacs is a macOS app."
case "$PREFIX" in /*) ;; *) PREFIX="$(pwd -P)/$PREFIX" ;; esac
PREFIX="${PREFIX%/}"
[ -d "$PREFIX" ] || die "the prefix $PREFIX does not exist"
REAL=0; [ "$(cd "$PREFIX" && pwd -P)" = "$(cd "$HOME" && pwd -P)" ] && REAL=1
APPS="$PREFIX/Applications"; BINDIR="$PREFIX/.local/bin"; DEST="$APPS/MinMacs.app"
BUNDLE_ID=no.guerrilla.minmacs

BIN="$DEST/Contents/MacOS/MinMacs"
LOCK="$APPS/.MinMacs.install.lock"
LOCK_STALE=600
TMP=""; TMP_ID=""; STAGE=""; STAGE_ID=""; NEW=""; LINKS=""; LOCKED=0; SWAPPING=0
MM_LINK_ID=""; LH_LINK_ID=""
exists() { [ -e "$1" ] || [ -L "$1" ]; }
identity() { stat -f '%d:%i' "$1"; }
move_aside() {
  ! exists "$2" && mv -n "$1" "$2" && ! exists "$1"
}

# How long ago a path last changed, in words.
age_words() {
  changed=$(stat -f %m "$1" 2>/dev/null) || { echo "of unknown age"; return 0; }
  s=$(( $(date +%s) - changed ))
  if [ "$s" -lt 0 ]; then s=0; fi
  if [ "$s" -lt 120 ]; then echo "$s seconds old"
  elif [ "$s" -lt 7200 ]; then echo "$((s / 60)) minutes old"
  elif [ "$s" -lt 172800 ]; then echo "$((s / 3600)) hours old"
  else echo "$((s / 86400)) days old"; fi
}
# A path in single quotes, so the printed command names it and nothing in it runs.
quoted() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
# The command a person can run to put a staged copy away. It keeps a way back, and rmdir leaves a folder that holds
# anything else.
staged_command() {
  name=${1##*/.MinMacs.}
  printf 'mv -n %s %s && rmdir %s' "$(quoted "$1/new.app")" "$(quoted "$HOME/.Trash/MinMacs staged $name.app")" "$(quoted "$1")"
}
# Copies that earlier installs staged and never swapped in. They are only reported. The lock is held, so no other
# install.sh owns one, but build.sh --install stages here too and takes no lock. So a command is printed only for a copy
# older than an install can take, that is MinMacs, with no earlier app beside it.
report_left_copies() {
  for left in "$APPS"/.MinMacs.??????; do
    if [ -L "$left" ] || [ ! -d "$left" ] || ! exists "$left/new.app"; then continue; fi
    told="An earlier install left its staged copy at $left/new.app, $(age_words "$left"). This install does not use it, and nothing removes it for you."
    if exists "$left/previous.app"; then
      warn "$told An earlier app is beside it at $left/previous.app. Check that one first."
    elif [ -L "$left/new.app" ] || [ "$(plist "$left/new.app" CFBundleIdentifier)" != "$BUNDLE_ID" ]; then
      warn "$told It could not be read as a MinMacs.app, so check what it is first."
    elif [ $(( $(date +%s) - $(stat -f %m "$left" 2>/dev/null || date +%s) )) -lt "$LOCK_STALE" ]; then
      warn "$told It is so new that build.sh --install may still be using it, so leave it for now."
    else
      warn "$told To move it to the Trash, run: $(staged_command "$left")"
    fi
  done
}

# Restore only links we changed. Never overwrite a path somebody else filled.
restore_link() {
  target="$BINDIR/$1"
  saved="$LINKS/$1.previous"
  if [ -n "$2" ] && [ -L "$target" ] && [ "$(identity "$target")" = "$2" ]; then
    move_aside "$target" "$LINKS/$1.failed" || warn "Could not move $target aside"
  fi
  if [ -L "$saved" ]; then
    move_aside "$saved" "$target" || warn "Restore $target manually from $saved"
  fi
}

finish() {
  result=$?
  trap - EXIT
  trap '' HUP INT TERM
  set +e
  if [ "$SWAPPING" = 1 ]; then
    restore_link locohost "$LH_LINK_ID"
    restore_link minmacs "$MM_LINK_ID"
    if [ ! -L "$DEST" ] && [ -d "$DEST" ] && [ "$(identity "$DEST")" = "$NEW_ID" ]; then
      move_aside "$DEST" "$NEW" || warn "Could not move the failed install aside"
    fi
    if exists "$OLD"; then
      if move_aside "$OLD" "$DEST"; then
        warn "Restored the previous app at $DEST"
      else
        warn "Restore the previous app manually from $OLD"
      fi
    fi
    warn "Install failed. Check $STAGE and $LINKS for retained files"
    result=1
  fi
  if [ -n "$LINKS" ]; then rmdir "$LINKS" 2>/dev/null || :; fi
  if [ -n "$STAGE" ]; then rmdir "$STAGE" 2>/dev/null || :; fi
  # A failure before the swap leaves the staged copy where it is. Say where, how old it is and what the person can run.
  if [ "$SWAPPING" = 0 ] && [ "$result" != 0 ] && [ -n "$NEW" ] && exists "$NEW"; then
    told="The staged copy of this install is still at $NEW, $(age_words "$STAGE"). It was not installed, and nothing removes it for you."
    if [ ! -L "$STAGE" ] && [ "$(identity "$STAGE")" = "$STAGE_ID" ]; then
      warn "$told To move it to the Trash, run: $(staged_command "$STAGE")"
    else
      warn "$told Its folder changed during the install, so check what it is first."
    fi
  fi
  if [ "$LOCKED" = 1 ]; then rmdir "$LOCK" || warn "Check the install lock at $LOCK"; fi
  # Only our private build/unzip scratch. Never traverse the install or backup.
  if [ -n "$TMP_ID" ] && [ ! -L "$TMP" ] && [ "$(identity "$TMP")" = "$TMP_ID" ]; then
    find -x "$TMP" -depth -delete || warn "Temporary files remain at $TMP"
  fi
  exit "$result"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
if [ -z "$SRC_APP" ]; then
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/minmacs-install.XXXXXX")
  TMP_ID=$(identity "$TMP")
fi
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }

# 1. The app to install.
if [ -n "$SRC_ZIP" ]; then
  [ -f "$SRC_ZIP" ] || die "no zip at $SRC_ZIP"
  if [ -z "$SHA" ] && [ -f "$SRC_ZIP.sha256" ]; then SHA=$(awk '{print $1; exit}' "$SRC_ZIP.sha256"); fi
  if [ -n "$SHA" ]; then
    got=$(shasum -a 256 "$SRC_ZIP" | awk '{print $1}')
    [ "$got" = "$SHA" ] || die "checksum mismatch for $SRC_ZIP: got $got, want $SHA"
    say "Checksum matches"
  elif [ "$NO_SUM" = 1 ]; then
    warn "installing $SRC_ZIP with no checksum"
  else
    die "no checksum for $SRC_ZIP. Put $SRC_ZIP.sha256 next to it, pass --sha256, or pass --no-checksum."
  fi
  mkdir "$TMP/zip"
  ditto -x -k "$SRC_ZIP" "$TMP/zip" || die "could not unzip $SRC_ZIP"
  [ -d "$TMP/zip/MinMacs.app" ] || die "$SRC_ZIP holds no MinMacs.app at its top"
  SRC_APP="$TMP/zip/MinMacs.app"
elif [ -z "$SRC_APP" ]; then
  # Piped through sh, $0 names the shell and not this file, so the current folder is never taken for a checkout.
  HERE=""
  case "$0" in install.sh|*/install.sh) [ -f "$0" ] && HERE=$(cd "$(dirname "$0")" 2>/dev/null && pwd -P || echo "") ;; esac
  if [ -n "$HERE" ] && [ -f "$HERE/build.sh" ] && [ -d "$HERE/Sources" ]; then
    say "Building this checkout"
    BUILD_DIR="$TMP/build" sh "$HERE/build.sh" --no-install >/dev/null || die "build.sh failed"
    SRC_APP="$TMP/build/MinMacs.app"
  else
    if ! xcode-select -p >/dev/null 2>&1 || ! command -v clang >/dev/null 2>&1; then
      die "the Command Line Tools are missing. Run xcode-select --install, then this script again."
    fi
    say "Fetching $REPO@$REF"
    mkdir "$TMP/src"
    curl -fsSL "$REPO/archive/$REF.tar.gz" | tar -xz -C "$TMP/src" --strip-components=1 || die "could not fetch $REF"
    say "Building"
    (cd "$TMP/src" && sh build.sh --no-install >/dev/null) || die "build.sh failed"
    SRC_APP="$TMP/src/build/MinMacs.app"
  fi
fi

while [ "${SRC_APP%/}" != "$SRC_APP" ]; do SRC_APP=${SRC_APP%/}; done
[ -n "$SRC_APP" ] && [ ! -L "$SRC_APP" ] || die "Refusing a linked source app"
[ -x "$SRC_APP/Contents/MacOS/MinMacs" ] || die "$SRC_APP is not a MinMacs.app"
[ "$(plist "$SRC_APP" CFBundleIdentifier)" = "$BUNDLE_ID" ] || die "$SRC_APP is not MinMacs: its bundle id is not $BUNDLE_ID"
codesign --verify "$SRC_APP" 2>/dev/null || die "$SRC_APP fails codesign --verify"
VERSION=$(plist "$SRC_APP" CFBundleShortVersionString)
MAJOR=${VERSION%%.*}
FLOOR=$(plist "$SRC_APP" LSMinimumSystemVersion); FLOOR=${FLOOR%%.*}
OS=$(sw_vers -productVersion | cut -d. -f1)
[ -z "$FLOOR" ] || [ "$OS" -ge "$FLOOR" ] || die "MinMacs $VERSION needs macOS $FLOOR or newer. This Mac runs $(sw_vers -productVersion)."

# 2. Reject unsafe replacements and verify the staged copy before asking anyone to quit.
mkdir -p "$APPS" "$BINDIR"
# A crash can leave the lock behind. Report its age so the person can tell a stale lock from a running install.
take_lock() {
  mkdir "$LOCK" 2>/dev/null && return 0
  [ -d "$LOCK" ] && [ ! -L "$LOCK" ] || die "Cannot acquire install lock at $LOCK"
  since=$(stat -f %m "$LOCK" 2>/dev/null) || die "Cannot acquire install lock at $LOCK"
  age=$(( $(date +%s) - since ))
  if [ "$age" -ge "$LOCK_STALE" ]; then
    die "Stale install lock at $LOCK: it is $((age / 60)) minutes old, and an install takes less than $((LOCK_STALE / 60)) minutes. If no install.sh is running, remove it with: rmdir \"$LOCK\""
  fi
  die "Another install holds the lock at $LOCK, taken $age seconds ago. Run this again when it finishes."
}
take_lock
LOCKED=1
[ ! -L "$DEST" ] || die "Refusing to replace a linked app"
PREVIOUS_ID=""
if [ -e "$DEST" ]; then
  PREVIOUS_ID=$(identity "$DEST")
  [ "$(plist "$DEST" CFBundleIdentifier)" = "$BUNDLE_ID" ] || die "$DEST is not MinMacs"
  case "$(plist "$DEST" CFBundleShortVersionString)" in
    2.*) ;;
    *) die "Only an existing 2.x app can be replaced" ;;
  esac
  [ "$MAJOR" = 2 ] || die "Refusing to replace a 2.x app with $VERSION"
fi
[ ! -e "$BINDIR/minmacs" ] || [ -L "$BINDIR/minmacs" ] || die "Refusing to replace a standalone minmacs"
report_left_copies
STAGE=$(mktemp -d "$APPS/.MinMacs.XXXXXX")
STAGE_ID=$(identity "$STAGE")
LINKS=$(mktemp -d "$BINDIR/.MinMacs.XXXXXX")
NEW="$STAGE/new.app"; OLD="$STAGE/previous.app"
ditto "$SRC_APP" "$NEW"
if [ -L "$NEW" ] || [ "$(plist "$NEW" CFBundleIdentifier)" != "$BUNDLE_ID" ] ||
   [ "$(plist "$NEW" CFBundleShortVersionString)" != "$VERSION" ] ||
   ! codesign --verify --deep --strict "$NEW"; then
  die "Invalid staged app at $NEW"
fi
NEW_ID=$(identity "$NEW")

if [ "$REAL" = 1 ] && pgrep -x MinMacs >/dev/null 2>&1; then
  say "Asking the running MinMacs to quit"
  open -g "minmacs://quit" 2>/dev/null || true
  n=0; while pgrep -x MinMacs >/dev/null 2>&1 && [ $n -lt 10 ]; do sleep 1; n=$((n+1)); done
  pgrep -x MinMacs >/dev/null 2>&1 && die "MinMacs is still running. Quit it from its menu, then run this again."
fi

# 3. The EXIT handler covers the swap, link updates, version check and launch.
SWAPPING=1
if [ -n "$PREVIOUS_ID" ]; then
  [ ! -L "$DEST" ] && [ "$(identity "$DEST")" = "$PREVIOUS_ID" ] || die "Installed app changed"
  move_aside "$DEST" "$OLD" || die "Could not retain $DEST"
  [ ! -L "$OLD" ] && [ "$(identity "$OLD")" = "$PREVIOUS_ID" ] || die "Installed app changed during swap"
fi
move_aside "$NEW" "$DEST" || die "Could not install $DEST"

# 4. Stage links on their own volume. Preserve dangling links too.
link() {
  target="$BINDIR/$1"
  if [ -L "$target" ]; then
    if [ "$(readlink "$target")" = "$BIN" ]; then return 0; fi
    move_aside "$target" "$LINKS/$1.previous" || die "Could not save $target"
  elif [ -e "$target" ]; then
    [ "$1" != minmacs ] || die "Refusing to replace a standalone minmacs"
    warn "$target is a file, not a link, so it is left as it is."
    return 0
  fi
  pending="$LINKS/$1.new"
  ln -s "$BIN" "$pending" || die "Could not stage a link for $target"
  case "$1" in
    minmacs) MM_LINK_ID=$(identity "$pending") ;;
    locohost) LH_LINK_ID=$(identity "$pending") ;;
  esac
  move_aside "$pending" "$target" || die "Could not link $target"
  say "Linked $target"
}
link minmacs
if [ "$MAJOR" -ge 2 ] 2>/dev/null; then link locohost; fi
# 1.x has no version verb, so a 1.x install is checked by its link reaching the binary. 2.x answers version.
if [ "$MAJOR" -ge 2 ] 2>/dev/null; then
  "$BINDIR/minmacs" version >/dev/null 2>&1 || die "$BINDIR/minmacs version failed"
else
  [ -x "$BINDIR/minmacs" ] || die "$BINDIR/minmacs does not reach the app's binary"
fi
case ":$PATH:" in *":$BINDIR:"*) ;; *) [ "$REAL" = 1 ] && warn "$BINDIR is not on your PATH" ;; esac

# 5. A failed open rolls back. Login registration is optional after launch.
if [ "$REAL" = 1 ] && [ "$NO_LAUNCH" != 1 ]; then
  open "$DEST" || die "Could not launch $DEST"
fi
SWAPPING=0
say "Installed MinMacs $VERSION at $DEST"
if [ -d "$OLD" ]; then say "Previous build retained at $OLD"; fi
if [ -L "$LINKS/minmacs.previous" ] || [ -L "$LINKS/locohost.previous" ]; then
  say "Previous CLI links retained in $LINKS"
fi
[ "$REAL" = 1 ] || { say "Installed under $PREFIX. Nothing was launched."; exit 0; }
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREG" -f "$DEST" >/dev/null 2>&1 || true
[ "$NO_LAUNCH" = 1 ] && { say "Launch it with: open $DEST"; exit 0; }
if [ "$LOGIN" = 1 ]; then
  sleep 2
  open -g "minmacs://login-on" || warn "Could not request Launch at Login"
fi
say "Done. Try: minmacs status"
