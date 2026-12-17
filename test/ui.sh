# The independent HUD model has no AppKit or runtime dependencies.
ui_hud="$MINMACS_HOME/observatory-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMObservatory.m test/ui/observatory.m -framework Foundation -o "$ui_hud"; then
  "$ui_hud"
  check "ui: Quiet Observatory and Minnie presentation contracts" 0 "$?"
else
  check "ui: the observatory fixture builds without warnings" 0 1
fi

# Use the same Cocoa-only link as the menu kit. No views or windows in this fixture.
ui_minnie="$MINMACS_HOME/minnie-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMObservatory.m Sources/UI/MMMinnieView.m test/ui/minnie.m -framework Cocoa -o "$ui_minnie"; then
  "$ui_minnie"
  check "ui: Minnie stitches, receipt and Reduce Motion" 0 "$?"
else
  check "ui: the Minnie fixture builds without warnings" 0 1
fi

# Issue #12: the menu kit and the render check.
. ./test/ui/ui.sh
