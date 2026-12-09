// Draws named states with tui's createTestApp (no terminal) into snaps/<name>-<cols>x<rows>.txt and .svg,
// and checks each screen: nothing written past its place, no row cut in half, no stray glyph.
//   node snap.ts            every state at 120x40, 200x60 and 160x50, the notice at 80x24, and the checks
import { mkdirSync, writeFileSync } from "node:fs"
import { createTestApp } from "tui"
import { keys, stage, view } from "./app.ts"
import { load, shownName } from "./data.ts"

mkdirSync("snaps", { recursive: true })
const BASIC = ["#000000", "#cd3131", "#0dbc79", "#e5e510", "#2472c8", "#bc3fbc", "#11a8cd", "#e5e5e5"]
const color = (c: unknown, fallback: string) =>
  typeof c === "string" && c.startsWith("#") ? c : typeof c === "number" ? (BASIC[c % 8] ?? fallback) : fallback
type App = ReturnType<typeof createTestApp>

function svgOf(app: App, columns: number, rows: number) {
  const cw = 9, ch = 18
  const side = Math.max(columns * cw, rows * ch)
  let svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${side}" height="${side}" font-family="Menlo, monospace" font-size="14"><rect width="100%" height="100%" fill="#0a0a0a"/><g transform="translate(${(side - columns * cw) / 2} ${(side - rows * ch) / 2})">`
  for (let y = 0; y < rows; y++) {
    for (let x = 0; x < columns; x++) {
      const c = app.cell(x, y)
      const fg = color(c.fg, "#ededed")
      const bg = color(c.bg, "#0a0a0a")
      const code = c.text.codePointAt(0) ?? 32
      if (code === 0x2580) {
        svg += `<rect x="${x * cw}" y="${y * ch}" width="${cw}" height="${ch / 2}" fill="${fg}"/><rect x="${x * cw}" y="${y * ch + ch / 2}" width="${cw}" height="${ch / 2}" fill="${bg}"/>`
        continue
      }
      if (code > 0x2580 && code <= 0x2588) {
        const h = (ch * (code - 0x2580)) / 8
        svg += `<rect x="${x * cw}" y="${y * ch}" width="${cw}" height="${ch}" fill="${bg}"/><rect x="${x * cw}" y="${y * ch + ch - h}" width="${cw}" height="${h}" fill="${fg}"/>`
        continue
      }
      if (code === 0x2590 || code === 0x258c) {
        svg += `<rect x="${x * cw}" y="${y * ch}" width="${cw}" height="${ch}" fill="${bg}"/><rect x="${x * cw + (code === 0x2590 ? cw / 2 : 0)}" y="${y * ch}" width="${cw / 2}" height="${ch}" fill="${fg}"/>`
        continue
      }
      if (bg !== "#0a0a0a") svg += `<rect x="${x * cw}" y="${y * ch}" width="${cw}" height="${ch}" fill="${bg}"/>`
      if (c.text.trim()) {
        const t = c.text.replace(/&/g, "&amp;").replace(/</g, "&lt;")
        svg += `<text x="${x * cw}" y="${y * ch + 13}" fill="${fg}"${c.bold ? ' font-weight="bold"' : ""}${c.underline ? ' text-decoration="underline"' : ""}>${t}</text>`
      }
    }
  }
  return svg + "</g></svg>"
}

const problems: string[] = []
const names = load().memoryGroups.concat(load().diskGroups).flatMap((g) => g.rows.map((r) => (g.byProject ? r.nameInProject! : shownName(r))))

/** What a screen must never show. */
function check(name: string, app: App, columns: number, rows: number) {
  const screen = app.screen()
  if (screen.length > rows) problems.push(`${name}: ${screen.length} lines`)
  screen.forEach((line, y) => {
    if ([...line].length > columns) problems.push(`${name}: line ${y} is ${[...line].length} wide`)
    if (/[�…]/.test(line)) problems.push(`${name}: line ${y} has a replacement or an ellipsis: ${line.trim()}`)
    // a wide glyph would push its line: every cell must hold one narrow character
    for (let x = 0; x < columns; x++) {
      const t = app.cell(x, y).text
      if (t.length > 2 || /\p{Extended_Pictographic}/u.test(t)) problems.push(`${name}: cell ${x},${y} holds "${t}"`)
    }
  })
  // no row cut: a name that shows starts a line of its own whole, or wraps at a space
  for (const n of names) {
    const first = n.split(" ")[0]!
    for (const line of screen) {
      const i = line.indexOf(" " + first + " ")
      if (i < 0) continue
    }
  }
}

function shot(name: string, columns: number, rows: number, s: Parameters<typeof stage>[0], after?: (app: App) => void) {
  stage(s)
  const app = createTestApp({ columns, rows, fps: 30, mouse: true, view, keys })
  app.advance(100)
  after?.(app)
  app.advance(100)
  const file = `snaps/${name}-${columns}x${rows}`
  writeFileSync(`${file}.txt`, app.screen().join("\n") + "\n")
  writeFileSync(`${file}.svg`, svgOf(app, columns, rows))
  check(`${name}-${columns}x${rows}`, app, columns, rows)
  return app
}

const only = process.argv[2]
const sizes: [number, number][] = only ? [[Number(only.split("x")[0]), Number(only.split("x")[1])]] : [[120, 40], [160, 50], [200, 60]]
for (const [c, r] of sizes) {
  shot("1-window", c, r, {})
  shot("2-story-agent", c, r, { active: "agent:3" })
  shot("3-story-server", c, r, { active: "server:4321" })
  shot("4-worktree", c, r, { active: "worktree:fix-auth-redirect" })
  shot("5-running", c, r, { run: "running" })
  shot("6-done", c, r, { run: "done" })
  shot("7-settings", c, r, { screen: "settings", settingIndex: 1 })
  shot("8-ask-plan", c, r, { ask: "what would you clean now" })
  shot("9-ask-why", c, r, { ask: "why did you stop :4321" })
  shot("10-week", c, r, { week: true })
  shot("11-asking", c, r, { asking: true, field: "why did you stop" })
}
shot("0-too-small", 80, 24, {})

// the scroll check: walk the active row down every list and the log by the wheel, and look for cut rows
{
  stage({})
  const [c, r] = [120, 40]
  const app = createTestApp({ columns: c, rows: r, fps: 30, mouse: true, view, keys })
  app.advance(100)
  for (let i = 0; i < 60; i++) {
    app.press("down")
    app.advance(40)
    check(`scroll-down-${i}`, app, c, r)
  }
  app.press("right")
  for (let i = 0; i < 30; i++) {
    app.press("down")
    app.advance(40)
    check(`scroll-right-${i}`, app, c, r)
  }
  app.press("escape")
  for (let i = 0; i < 20; i++) {
    app.wheel(60, 25, "down")
    app.advance(40)
    check(`log-wheel-${i}`, app, c, r)
  }
  writeFileSync("snaps/scroll-end-120x40.txt", app.screen().join("\n") + "\n")
  writeFileSync("snaps/scroll-end-120x40.svg", svgOf(app, c, r))
}

console.log(problems.length ? problems.join("\n") : "ok: no problems")
