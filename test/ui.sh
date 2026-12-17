# The independent HUD model has no AppKit or runtime dependencies.
ui_hud="$MINMACS_HOME/observatory-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMObservatory.m test/ui/observatory.m -framework Foundation -o "$ui_hud"; then
  "$ui_hud"
  check "ui: Quiet Observatory and Minnie presentation contracts" 0 "$?"
else
  check "ui: the observatory fixture builds without warnings" 0 1
fi

# Issue #12: the menu kit and the render check.
. ./test/ui/ui.sh
