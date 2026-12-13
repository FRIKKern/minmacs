// MinMacs, the menu window, in the terminal. Run: node minmacs.ts
// A demo on the app's own made-up render fixtures (see data.ts): no socket, no network, nothing measured.
import { runApp } from "tui"
import { keys, view } from "./app.ts"

// It draws frames and reads keys: without a terminal on both ends it would loop drawing nothing.
const missing = [
  !process.stdin.isTTY && "stdin",
  !process.stdout.isTTY && "stdout",
].filter(Boolean)
const dumb = (process.env.TERM ?? "").toLowerCase() === "dumb"
if (missing.length || dumb) {
  const why = missing.length ? `${missing.join(" and ")} ${missing.length === 1 ? "is" : "are"} not a terminal` : "TERM is dumb"
  process.stderr.write(`minmacs: this demo needs an interactive terminal, and ${why}. Run it as: node minmacs.ts\n`)
  process.exit(2)
}

runApp({ fps: 30, mouse: true, view, keys })
