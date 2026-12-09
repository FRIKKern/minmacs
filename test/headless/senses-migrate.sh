#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mm_headless=$(mktemp -d "${MINMACS_HOME:-/tmp}/minmacs-senses-migrate.XXXXXXXX")
trap 'rm -rf "$mm_headless"' EXIT
trap 'exit 1' HUP INT TERM
mm_headless=$(cd "$mm_headless" && pwd -P)
export MINMACS_PREFS_TRIPWIRE="${MINMACS_PREFS_TRIPWIRE:-$mm_headless/prefs-tripwire}"

mm_compile() {
    clang -fobjc-arc -Wall -Wextra -Werror -Wno-unused-parameter -Wno-incompatible-pointer-types \
        -mmacosx-version-min=14.0 -DMM_TESTS -ISources "$@"
}
if [ "${1:-}" != --migrate-only ]; then
    mkdir "$mm_headless/senses"
    mm_compile Sources/Core/Senses/MMDisplay.m Sources/Core/Senses/MMPermissions.m \
        Sources/Core/Senses/MMPermDock.m Sources/Core/Senses/MMPermProbe.m test/headless/senses.m \
        -framework AppKit -framework UserNotifications -framework CoreGraphics -framework CoreServices \
        -o "$mm_headless/senses-test"
    perl -e 'alarm shift; exec @ARGV' 10 "$mm_headless/senses-test" "$mm_headless/senses"
fi

mkdir "$mm_headless/migrate"
mm_compile Sources/Core/Store/MMMigrate.m Sources/Core/Store/MMStore.m Sources/Core/Store/MMLog.m \
    Sources/Core/Runtime/MMRuntime.m Sources/Core/Graph/MMFinding.m Sources/Experts/WorkForest/MMWFLegacy.m \
    test/headless/migrate.m \
    -framework Foundation -lsqlite3 -o "$mm_headless/migrate-test"

perl -e 'alarm shift; exec @ARGV' 10 "$mm_headless/migrate-test" "$mm_headless/migrate" '~/db/../custom-store.db'
