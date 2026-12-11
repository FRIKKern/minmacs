# MinMacs in the terminal (demo)

The MinMacs menu window, drawn cell for cell in the terminal with [tui](https://www.npmjs.com/package/tui):
memory on the left, disk on the right, the dock with Fix Everything at the foot, and Settings as cards. It is
a demo on made-up fixture data ported from the app's render fixtures. It calls nothing live: no socket, no
network, nothing on your Mac is measured or changed.

![The window](shots/1-window.png)

## Run it

Needs Node 24 or newer (it runs the `.ts` files directly), and a terminal of at least 120 x 28.

    cd tui
    npm ci
    node minmacs.ts

It needs an interactive terminal on both ends: with stdin or stdout redirected, or `TERM=dumb`, it says so and
exits with status 2 instead of drawing. `node --test app.test.ts` runs its tests.

## Keys

- Arrow keys move · Esc goes back · Space switches a setting
- Page Up, Page Down or the mouse wheel scrolls Ask MinMacs answer entries; the wheel over a list scrolls it,
  past the active row too, and an arrow key brings that row back
- `f` Fix Everything (played, nothing is touched) · `a` Ask MinMacs · `h` last hour or last 7 days
- `,` Settings · `q` or Ctrl+C quits

There are no `--look` flags: this demo has one look.

## Other files

- `app.ts` the screens and keys · `data.ts` the fixture data
- `snap.ts` writes text and SVG snapshots to `snaps/`: `node snap.ts`
- `demo.tape` the [VHS](https://github.com/charmbracelet/vhs) script that recorded `demo.gif`

This folder is not part of the app, its build, its tests or CI.
