# Some fixtures need the legacy commands. Keep BIN as the signed production
# binary so the M0 and release checks always exercise its actual defaults.
fixture_cli="$MINMACS_HOME_P/fixture-cli-$$"
if [ ! -x "$fixture_cli" ]; then
  fixture_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
  # shellcheck disable=SC2046
  clang -fobjc-arc -DMM_TESTS -Wall -Werror -mmacosx-version-min=14.0 -ISources -DMM_VERSION="\"$fixture_version\"" \
    $(find Sources -name '*.m' | LC_ALL=C sort) -framework Cocoa -framework IOKit -framework ServiceManagement \
    -framework UserNotifications -framework QuartzCore -lsqlite3 -o "$fixture_cli" >"$fixture_cli.log" 2>&1
  fixture_rc=$?
  check "the legacy fixture CLI builds without warnings" 0 "$fixture_rc"
  [ "$fixture_rc" = 0 ] || tail -20 "$fixture_cli.log"
fi
