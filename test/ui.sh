# Decode the frozen HUD documents without a daemon, window or live clock.
ui_state="$MINMACS_HOME/hud-state-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMObservatory.m Sources/UI/MMHUDState.m test/ui/hud_state.m -framework Foundation -o "$ui_state"; then
  "$ui_state"
  check "ui: hud.state.v1 wire format and Observatory snapshots" 0 "$?"
else
  check "ui: the HUD state fixture builds without warnings" 0 1
fi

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

# Drive the HUD and a headless Minnie stand-in with explicit snapshots and clocks.
ui_observatory_hud="$MINMACS_HOME/observatory-hud-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMHUDState.m Sources/UI/MMMinnieView.m Sources/UI/MMObservatory.m Sources/UI/MMObservatoryHUD.m \
    test/ui/observatory_hud.m -framework Cocoa -o "$ui_observatory_hud"; then
  "$ui_observatory_hud"
  check "ui: Quiet Observatory cards, cursor and Minnie transitions" 0 "$?"
else
  check "ui: the Observatory HUD fixture builds without warnings" 0 1
fi

# Format the displayed card and exercise review without a window or application.
ui_observatory_view="$MINMACS_HOME/observatory-view-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMHUDState.m Sources/UI/MMMinnieView.m Sources/UI/MMObservatory.m Sources/UI/MMObservatoryHUD.m \
    Sources/UI/MMObservatoryView.m test/ui/observatory_view.m -framework Cocoa -o "$ui_observatory_view"; then
  "$ui_observatory_view"
  check "ui: Quiet Observatory view text, banners and review gate" 0 "$?"
else
  check "ui: the Observatory view fixture builds without warnings" 0 1
fi

# The real window stays off screen. Only the caller supplies updates.
ui_observatory_window="$MINMACS_HOME/observatory-window-$$"
if clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror \
    Sources/UI/MMHUDState.m Sources/UI/MMMinnieView.m Sources/UI/MMObservatory.m Sources/UI/MMObservatoryHUD.m \
    Sources/UI/MMObservatoryView.m Sources/UI/MMObservatoryWindow.m test/ui/observatory_window.m \
    -framework Cocoa -o "$ui_observatory_window"; then
  assert_browser_allowed && fixture_run 20 env MINMACS_HOME="$MINMACS_HOME_P" "$ui_observatory_window"
  check "ui: Quiet Observatory snapshot files, layout, motion and review presses" 0 "$?"
else
  check "ui: the Observatory window fixture builds without warnings" 0 1
fi
check "ui: the Observatory window schedules no idle work" 0 \
  "$(grep -cE 'NSTimer|dispatch_|MMTimer\(|afterDelay|scheduledTimer|CVDisplayLink|CADisplayLink' Sources/UI/MMObservatoryWindow.m)"

# Issue #12: the menu kit and the render check.
. ./test/ui/ui.sh
