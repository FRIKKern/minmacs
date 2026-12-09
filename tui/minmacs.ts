// MinMacs, the menu window, in the terminal. Run: node minmacs.ts
// A demo on the app's own made-up render fixtures (see data.ts): no socket, no network, nothing measured.
import { runApp } from "tui"
import { keys, view } from "./app.ts"

runApp({ fps: 30, mouse: true, view, keys })
