// MinMacs in the terminal: the menu window of MinMacs 2.0 (docs/DESIGN.md, prototype 195-a, Dock Below),
// cell for cell. Memory on the left, disk on the right, the middle between them, the slim dock at the foot
// with Fix Everything in the middle of the window. Settings turns the area under the top line into cards.
//
// Built on tui (npm "tui", Apache-2.0, Vercel Labs). The way pixels are drawn two to a cell and text set on
// them is learned from our panel TUI; the code here is our own.
//
// The house's hand, as style and never as structure: ink first, the knit's stepped corners on the window,
// the dock, the pill, the cards and the field, MinMacs's own dog peeking over the window as it peeks over the
// menu bar (overhaul D2), its one rose stitch the tongue. Colour is the app's own and only for state or data:
// memory blue, disk amber, the fix orange, the active row blue, each group's ink on its marks.
import {
  clusterAt,
  clusterEnd,
  clusterWidth,
  type Frame,
  type Key,
  matchesShortcut,
  setCell,
  truncate,
  widthOf,
  wrap as wrapCells,
  write,
} from "tui"
import {
  ASK_BACK,
  ASK_CANNOT,
  ASK_TITLE,
  type Answer,
  answerFor,
  CARD_AWAKE,
  CARD_CLEANUP,
  CARD_MAC,
  cpuText,
  count,
  detailOf,
  END_NOTE,
  type Fact,
  fateOf,
  fixesText,
  type Group,
  load,
  type LogEntry,
  type Model,
  type Row,
  type Side,
  shownName,
  sizeParts,
  sizeText,
  storyFacts,
  TRASH_LINE,
  wholeText,
} from "./data.ts"

// ---------------------------------------------------------------- inks
const BG = 0x0a0a0a // the terminal's ground
const PANEL = 0x141414 // the window's glass
const RAISED = 0x1e1e1e // the dock, the cards, the field
const WASH = 0x232323 // a row under the pointer: a quiet wash
const LINE = 0x2c2c2c
const INK = 0xededed
const WHITE = 0xffffff
const CALM = 0xa6a6a6 // a quiet row's name, a step dimmer
const MUTED = 0x9a9a9a // labels, units, state words
const FAINT = 0x6a6a6a
// the app's own, MMWindowStyle.m
const HOT = 0x0b63d8 // the active row
const MEMORY = 0x9ec2ff
const DISK = 0xf2c46b
const FIX = 0xff9f45
const SWITCH_ON = 0x34c759
const GROUP: Record<string, number> = {
  server: 0x3fd0b8,
  agent: 0xee85b5,
  app: 0x5b9bff,
  helper: 0x5b9bff,
  tabs: 0x5b9bff,
  worktree: 0x4cc96b,
  cache: 0xf2b544,
  other: 0x6e7080,
}
const CARD_INK: Record<string, number> = { [CARD_AWAKE]: 0xf2b544, [CARD_CLEANUP]: 0x4cc96b, [CARD_MAC]: 0xaaacbe }
const TONGUE = 0xe5577a // the dog's tongue: the one rose stitch

// ---------------------------------------------------------------- pixels, two to a cell
let W = 0
let H = 0
let px = new Uint32Array(0)

function mix(a: number, b: number, t: number) {
  const s = t <= 0 ? 0 : t >= 1 ? 1 : t
  const ch = (sh: number) => Math.round(((a >> sh) & 255) + (((b >> sh) & 255) - ((a >> sh) & 255)) * s)
  return (ch(16) << 16) | (ch(8) << 8) | ch(0)
}

function fill(x0: number, y0: number, x1: number, y1: number, c: number) {
  for (let y = Math.max(0, y0); y < Math.min(H * 2, y1); y++) for (let x = Math.max(0, x0); x < Math.min(W, x1); x++) px[y * W + x] = c
}

function dot(x: number, y: number, c: number) {
  if (x >= 0 && y >= 0 && x < W && y < H * 2) px[y * W + x] = c
}

const at = (x: number, y: number) => px[y * W + x] ?? BG

/** A ground with the knit's stepped corners: each corner pixel is cut away. Rows and columns in cells, `half` in pixels. */
function knit(x: number, py0: number, columns: number, py1: number, c: number, under = BG) {
  fill(x, py0, x + columns, py1, c)
  for (const [cx, cy] of [[x, py0], [x + columns - 1, py0], [x, py1 - 1], [x + columns - 1, py1 - 1]] as const) dot(cx, cy, under)
}

/** A one-line pill: its ground in the pixels, its ends a half cell each, so its sides step in. Draws now. */
function pill(frame: Frame, x: number, y: number, w: number, c: number) {
  for (let i = 1; i < w - 1; i++) {
    dot(x + i, y * 2, c)
    dot(x + i, y * 2 + 1, c)
  }
  flushRect(frame, x + 1, y, w - 2, 1)
  put(frame, x, y, "▐", c)
  put(frame, x + w - 1, y, "▌", c)
}

function flush(frame: Frame) {
  for (let row = 0; row < H; row++) {
    for (let col = 0; col < W; col++) {
      const up = px[row * 2 * W + col] ?? BG
      const lo = px[(row * 2 + 1) * W + col] ?? BG
      if (up === lo) setCell(frame.cells, col, row, 0x20, style(frame, INK, up))
      else setCell(frame.cells, col, row, 0x2580, style(frame, up, lo))
    }
  }
}

// ---------------------------------------------------------------- text on the pixels
let styles: Frame["styles"] | null = null
const styleIds = new Map<string, number>()
const hex = (c: number) => `#${c.toString(16).padStart(6, "0")}` as `#${string}`

function style(frame: Frame, fg: number, bg: number, bold = false, underline = false) {
  if (frame.styles !== styles) {
    styles = frame.styles
    styleIds.clear()
  }
  const k = `${fg}|${bg}|${bold ? 1 : 0}|${underline ? 1 : 0}`
  let id = styleIds.get(k)
  if (id === undefined) {
    id = frame.styles.style({ fg: hex(fg), bg: hex(bg), bold, underline })
    styleIds.set(k, id)
  }
  return id
}

interface Ink {
  bold?: boolean
  underline?: boolean
  bg?: number
  max?: number // the last column it may write, inclusive
}

/** Writes text on whatever ground the pixels hold under it; returns the column after it. */
function put(frame: Frame, x: number, y: number, s: string, fg: number, o: Ink = {}) {
  if (y < 0 || y >= H) return x
  let cx = x
  const last = Math.min(W - 1, o.max ?? W - 1)
  for (const ch of s) {
    if (cx > last) break
    if (cx >= 0) setCell(frame.cells, cx, y, ch.codePointAt(0)!, style(frame, fg, o.bg ?? at(cx, y * 2), o.bold, o.underline))
    cx++
  }
  return cx
}

const len = (s: string) => [...s].length

/** Wraps at spaces; a word longer than the line breaks between two characters. Never an ellipsis. */
function wrap(s: string, width: number) {
  const out: string[] = []
  let line = ""
  for (const word of s.split(" ")) {
    let w = word
    while (len(w) > width) {
      if (line) {
        out.push(line)
        line = ""
      }
      out.push([...w].slice(0, width).join(""))
      w = [...w].slice(width).join("")
    }
    if (!line) line = w
    else if (len(line) + 1 + len(w) <= width) line += " " + w
    else {
      out.push(line)
      line = w
    }
  }
  if (line || !out.length) out.push(line)
  return out
}

// ---------------------------------------------------------------- pixel digits and the dog
// Digits three pixels across and five down, a row of each in three bits.
const DIGITS: Record<string, number[]> = {
  "0": [7, 5, 5, 5, 7], "1": [2, 6, 2, 2, 7], "2": [7, 1, 7, 4, 7], "3": [7, 1, 7, 1, 7], "4": [5, 5, 7, 1, 1],
  "5": [7, 4, 7, 1, 7], "6": [7, 4, 7, 5, 7], "7": [7, 1, 1, 2, 2], "8": [7, 5, 7, 5, 7], "9": [7, 5, 7, 1, 7],
}

/** A big pixel number at a pixel row; returns its width in columns. */
function bigNumber(x: number, py: number, value: string, c: number) {
  let cx = x
  for (const ch of value) {
    if (ch === ".") {
      dot(cx, py + 4, c)
      cx += 2
      continue
    }
    const g = DIGITS[ch]
    if (!g) continue
    for (let r = 0; r < 5; r++) for (let k = 0; k < 3; k++) if ((g[r] ?? 0) & (4 >> k)) dot(cx + k, py + r, c)
    cx += 4
  }
  return cx - x - 1
}

const bigWidth = (v: string) => Math.max(0, [...v].reduce((n, ch) => n + (ch === "." ? 2 : 4), 0) - 1)

// mark-minmacs (look6 overhaul-samples/decide.html, D2 "minmacs peeks over the menu bar"): the mascot's head
// stitch for stitch, paws over one full row, one rose stitch (T). Drawn here from six of its rows: the ears,
// the head with its eye, the jaw with the tongue, the paws, and the full row, which is the window's own edge.
const DOG = [
  "......#.#.......",
  ".....#####......",
  ".....##.###.....",
  "....#####.T.....",
  "...#########....",
  "================", // the full row it peeks over: the window's top edge
]

function drawDog(x: number, py: number) {
  DOG.forEach((line, r) => {
    for (let c = 0; c < line.length; c++) {
      const ch = line[c]
      if (ch === "#") dot(x + c, py + r, INK)
      else if (ch === "T") dot(x + c, py + r, TONGUE)
    }
  })
}

// ---------------------------------------------------------------- state
let model: Model = load()
type Screen = "window" | "settings"
let screen: Screen = "window"
let week = false // the strip: hour or 7 days
let active: string | null = null // the active row's key
let hover: string | null = null // the row under the pointer
let pointerMoved = false
const offsets = new Map<string, number>() // each group's first item shown
let scrolledPast: string | null = null // the active row its group was scrolled away from by the wheel
let logOffset = 0
const demoUndos = new Set<number>() // log entries whose Undo was played
let asking = false // the keyboard is in Ask MinMacs
let field = ""
const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" })
let answer: Answer | null = null
let answerOffset = 0
let pressed: string | null = null
let goNote = false // Go to was pressed in the demo // a suggested button, once pressed
let settingIndex = 0
const switchOn = new Map<string, boolean>()

interface Run {
  startedAt: number | null // set by the first frame that draws it, less `skew`
  skew: number
  done: number // fixes landed
  stopAfter: number // stop after this many, or total
  ended: boolean
  endedAt: number
}
let run: Run | null = null
const STEP_MS = 1500

const fixes = () => model.fixes.filter((f) => !f.needsYou)
const memoryBack = () => fixes().reduce((n, f) => n + f.memory, 0)
const diskBack = () => fixes().reduce((n, f) => n + f.disk, 0)

const allRows = () => [...model.memoryGroups, ...model.diskGroups].flatMap((g) => g.rows)
const rowByKey = (k: string | null) => (k ? allRows().find((r) => r.key === k) ?? null : null)
const groupOf = (r: Row) => [...model.memoryGroups, ...model.diskGroups].find((g) => g.rows.includes(r))!

// ---------------------------------------------------------------- hits, rebuilt each frame
interface Hit {
  x0: number
  x1: number
  y: number
  rows?: number
  act?: () => void
  row?: string
  scroll?: (by: number) => void
}
let hits: Hit[] = []
const hit = (x0: number, x1: number, y: number, act: Hit["act"], extra: Partial<Hit> = {}) => hits.push({ x0, x1, y, act, ...extra })

// ---------------------------------------------------------------- the lists
interface Item {
  kind: "row" | "sub"
  row?: Row
  project?: string
  n?: number
  lines: string[] // the name, wrapped where it must
  cols?: Cols
}

interface Cols {
  hour: number // the column each stands in, or -1
  cpu: number
  state: number
  size: number
  nameRoom: number
}

const SIZE_W = 7
const HOUR_W = 4

/** Where each part of a row stands, from the right, and how its name fits: DESIGN rule 8. */
function placeRow(r: Row, g: Group, x: number, width: number, hasHour: boolean): { lines: string[]; cols: Cols } {
  const disk = g.side === "disk"
  const nameLeft = x + 4
  const right = x + width - 1
  const sizeAt = right - SIZE_W + 1
  const start = sizeAt - 2
  const name = g.byProject ? r.nameInProject ?? r.name : shownName(r)
  const need = len(name)
  const cpu = cpuText(r.cpu)
  const widths = [hasHour ? HOUR_W + 1 : 0, disk ? 0 : 6, r.state ? len(r.state) + 2 : 0] // hour, CPU, state
  const shows = [!!r.hour, !!cpu, !!r.state]
  const held = widths.map((w) => w > 0)
  const edge = () => start - widths.reduce((n, w, i) => n + (held[i] ? w : 0), 0)
  if (edge() - nameLeft < need) for (let i = 0; i < 3; i++) if (!shows[i]) held[i] = false
  for (const i of [2, 0, 1]) if (edge() - nameLeft < need) held[i] = false
  let cx = start
  const cols: Cols = { hour: -1, cpu: -1, state: -1, size: sizeAt, nameRoom: 0 }
  if (held[0]) {
    cols.hour = cx - HOUR_W + 1
    cx -= widths[0]!
  }
  if (held[1]) {
    cols.cpu = cx - 5 + 1
    cx -= widths[1]!
  }
  if (held[2]) {
    cols.state = cx - len(r.state!) + 1
    cx -= widths[2]!
  }
  cols.nameRoom = cx - nameLeft
  const lines = need <= cols.nameRoom ? [name] : wrap(name, Math.max(4, cols.nameRoom))
  return { lines, cols }
}

/** Whether a group shows its rows' hours: where it has them, and where most of its names leave room for them. */
function groupHasHour(g: Group, x: number, width: number) {
  if (!g.rows.some((r) => !!r.hour)) return false
  const fits = g.rows.filter((r) => placeRow(r, g, x, width, true).cols.hour >= 0).length
  return fits * 3 >= g.rows.length * 2
}

function itemsOf(g: Group, x: number, width: number): Item[] {
  const hasHour = groupHasHour(g, x, width)
  const items: Item[] = []
  let project = ""
  for (const r of g.rows) {
    if (g.byProject && r.project !== project) {
      project = r.project!
      items.push({ kind: "sub", project, n: g.rows.filter((q) => q.project === project).length, lines: [project] })
    }
    const { lines, cols } = placeRow(r, g, x, width, hasHour)
    items.push({ kind: "row", row: r, lines, cols })
  }
  return items
}

/** Every group of a side gets its share of the lines, one at a time in turn, so none takes all. */
function allot(groups: Item[][], lines: number) {
  const need = groups.map((items) => items.reduce((n, it) => n + it.lines.length, 0))
  const got = groups.map(() => 0)
  let left = lines
  let moved = true
  while (left > 0 && moved) {
    moved = false
    for (let i = 0; i < groups.length && left > 0; i++) {
      if (got[i]! < need[i]!) {
        got[i]!++
        left--
        moved = true
      }
    }
  }
  return got
}

/** How many items show from `from` within `room` lines: whole items only. */
function shownFrom(items: Item[], from: number, room: number) {
  let used = 0
  let n = 0
  for (let i = from; i < items.length; i++) {
    const h = items[i]!.lines.length
    if (used + h > room) break
    used += h
    n++
  }
  return n
}

interface Placed {
  key: string
  y: number
  side: Side
}
let placed: Placed[] = [] // the rows on screen, for left and right

/** The row's own hour as a thin line: twelve points in six braille cells, four dots high, joined. */
function sparkline(frame: Frame, x: number, y: number, values: number[], c: number) {
  const n = HOUR_W * 2
  const pts: number[] = []
  for (let i = 0; i < n; i++) {
    const part = values.slice(Math.floor((i * values.length) / n), Math.floor(((i + 1) * values.length) / n))
    pts.push(part.reduce((a, b) => a + b, 0) / Math.max(1, part.length))
  }
  const hi = Math.max(...pts)
  const lo = Math.min(...pts)
  // a calm hour reads as a calm line: the scale is never finer than a quarter of the row's size
  const range = Math.max(hi - lo, hi * 0.25, 1)
  const floor = (hi + lo) / 2 - range / 2
  const level = (v: number) => Math.max(0, Math.min(3, Math.round(((v - floor) / range) * 3)))
  const BITS = [[0x40, 0x04, 0x02, 0x01], [0x80, 0x20, 0x10, 0x08]] // [column][level from the bottom]
  for (let cell = 0; cell < HOUR_W; cell++) {
    let bits = 0
    for (let k = 0; k < 2; k++) {
      const i = cell * 2 + k
      const a = level(pts[i]!)
      const b = i > 0 ? level(pts[i - 1]!) : a
      // join it to the point before, so the line has no gaps
      for (let l = Math.min(a, b); l <= Math.max(a, b); l++) bits |= BITS[k]![l]!
    }
    put(frame, x + cell, y, String.fromCodePoint(0x2800 + bits), c)
  }
}

function drawSide(frame: Frame, groups: Group[], side: Side, x: number, y0: number, width: number, rows: number) {
  const lists = groups.map((g) => itemsOf(g, x, width))
  const lines = rows - groups.length - (groups.length - 1)
  const got = allot(lists, lines)
  let y = y0
  groups.forEach((g, gi) => {
    const items = lists[gi]!
    const room = got[gi]!
    // keep the active row in view: a group keeps its place, and moves only as far as it must,
    // unless the wheel scrolled it away from the row since the row was chosen
    let from = Math.min(offsets.get(g.key) ?? 0, items.length - 1)
    const ai = items.findIndex((it) => it.row?.key === active)
    if (ai >= 0 && active !== scrolledPast) {
      if (ai < from) from = items[ai - 1]?.kind === "sub" ? ai - 1 : ai
      while (from < ai && shownFrom(items, from, room) <= ai - from) from++
    }
    from = Math.max(0, from)
    if (from > 0 && shownFrom(items, from, room) + from >= items.length) {
      // at its end, the group shows as many as fit
      while (from > 0 && shownFrom(items, from - 1, room) >= items.length - from + 1) from--
    }
    offsets.set(g.key, from)
    const n = shownFrom(items, from, room)
    const countRows = (list: Item[]) => list.filter((it) => it.kind === "row").length
    const below = countRows(items.slice(from + n))
    const above = countRows(items.slice(0, from))
    // the header: the title, how many, and what waits under the fold, or what they are sorted by
    const end = put(frame, x + 1, y, g.title, MUTED, { bold: true })
    const more = below > 0 ? `${below} more below` : above > 0 ? `${above} more above` : g.byProject ? "by activity" : side === "disk" ? "by disk" : "by memory"
    const moreX = x + width - 1 - len(more)
    // how many, where there is room for it beside what waits below
    if (end + 2 + len(String(g.rows.length)) + 2 <= moreX) put(frame, end + 2, y, String(g.rows.length), FAINT)
    put(frame, moreX, y, more, below > 0 || above > 0 ? MUTED : FAINT)
    hit(x, x + width - 1, y, () => (active = null), { scroll: (by) => scrollGroup(g.key, by, items.length) })
    y++
    if (!g.rows.length) {
      put(frame, x + 1, y, "Nothing found", FAINT)
    }
    const hasHour = groupHasHour(g, x, width)
    let iy = y
    for (let i = from; i < from + n; i++) {
      const it = items[i]!
      const last = i === from + n - 1 && below > 0
      if (it.kind === "sub") {
        const e = put(frame, x + 1, iy, it.project!, 0x8a8a8a, { bold: true })
        put(frame, e + 2, iy, String(it.n), FAINT)
        iy++
        continue
      }
      drawRow(frame, it, g, side, x, iy, width, hasHour, last)
      iy += it.lines.length
    }
    y += room
    if (gi < groups.length - 1) y++
  })
}

function scrollGroup(key: string, by: number, total: number) {
  offsets.set(key, Math.max(0, Math.min(total - 1, (offsets.get(key) ?? 0) + by)))
  // an explicit scroll may move past the active row: it stays chosen, out of view, until a key moves it
  const r = rowByKey(active)
  if (r && groupOf(r).key === key) scrolledPast = active
}

function drawRow(frame: Frame, it: Item, g: Group, side: Side, x: number, y: number, width: number, hasHour: boolean, fade: boolean) {
  const r = it.row!
  const cols = it.cols!
  const hot = active === r.key
  const under = !hot && hover === r.key
  const h = it.lines.length
  const ground = hot ? HOT : under ? WASH : PANEL
  if (hot || under) for (let i = 0; i < h; i++) pill(frame, x, y + i, width, ground)
  const calm = r.quiet && !r.inFix && !r.needsYou && !hot
  // the last row shown fades as a whole when rows wait below it
  const f = (c: number) => (fade && !hot ? mix(c, PANEL, 0.55) : c)
  const text = hot ? WHITE : f(INK)
  const quiet = hot ? mix(WHITE, HOT, 0.2) : f(MUTED)
  const nameInk = calm ? f(CALM) : text
  // the mark: the group's ink, and the badge beside it: the fix's orange triangle, or the white diamond of one that asks
  put(frame, x + 1, y, "●", hot ? WHITE : f(GROUP[r.kind] ?? MUTED))
  if (r.needsYou) put(frame, x + 2, y, "◇", hot ? WHITE : f(WHITE), { bold: true })
  else if (r.inFix) put(frame, x + 2, y, "▾", hot ? WHITE : f(FIX), { bold: true })
  it.lines.forEach((line, i) => put(frame, x + 4, y + i, line, nameInk))
  const [num, unit] = sizeParts(r.bytes, side === "disk")
  const sz = `${num} ${unit}`
  const sx = cols.size + SIZE_W - len(sz)
  put(frame, sx, y, num, text)
  put(frame, sx + len(num) + 1, y, unit, quiet)
  if (cols.hour >= 0 && r.hour) sparkline(frame, cols.hour, y, r.hour, hot ? WHITE : f(calm ? mix(side === "disk" ? DISK : MEMORY, PANEL, 0.4) : side === "disk" ? DISK : MEMORY))
  const cpu = cpuText(r.cpu)
  if (cols.cpu >= 0 && cpu) {
    const s = `${cpu}%`
    put(frame, cols.cpu + 5 - len(s), y, cpu, r.cpu >= 3 ? text : quiet)
    put(frame, cols.cpu + 4, y, "%", quiet)
  }
  if (cols.state >= 0 && r.state) put(frame, cols.state, y, r.state, quiet)
  placed.push({ key: r.key, y, side })
  for (let i = 0; i < h; i++) hit(x, x + width - 1, y + i, () => press(r.key), { row: r.key, scroll: (by) => scrollGroup(g.key, by, 999) })
}

/** Makes a row the active one from a press or a link: its group shows it again. */
function choose(key: string | null) {
  scrolledPast = null
  active = key
}

function press(key: string) {
  choose(active === key ? null : key)
  goNote = false
}

// ---------------------------------------------------------------- the middle: the strip and the log
function hourWords(values: (number | null)[], week: boolean) {
  const n = values.filter((v) => v !== null).length
  if (week) {
    if (n <= 1) return "the last hour"
    if (n < 24) return `the last ${n} h`
    const days = Math.min(Math.floor((n + 12) / 24), 7)
    return days <= 1 ? "the last day" : `the last ${days} days`
  }
  return n >= 59 ? "the last hour" : `the last ${n} min`
}

/** A filled line in cells: each column's top an eighth of a cell fine, in the line's ink, the fill under it fading. */
function areaCells(frame: Frame, x: number, y: number, columns: number, rows: number, values: (number | null)[], c: number, ground: number, least = 0.02) {
  const vals = values.filter((v): v is number => v !== null)
  if (vals.length < 2) return
  // the scale is never finer than `least` of the value, and a calm line stands mid-height, not at the top
  const top = Math.max(...vals)
  const bottom = Math.min(...vals)
  const range = Math.max(top - bottom, top * least)
  const lo = (top + bottom) / 2 - range / 2
  const steps = rows * 8
  for (let i = 0; i < columns; i++) {
    // each column the mean of the values it covers, a gap where none was kept
    const a = Math.floor((i * values.length) / columns)
    const b = Math.max(a + 1, Math.floor(((i + 1) * values.length) / columns))
    const part = values.slice(a, b).filter((v): v is number => v !== null)
    if (!part.length) continue
    const v = part.reduce((n, q) => n + q, 0) / part.length
    const h = Math.max(1, Math.round(((v - lo) / range) * (steps - 2)) + 2)
    for (let r = 0; r < rows; r++) {
      const fromBottom = rows - 1 - r
      const inCell = h - fromBottom * 8
      if (inCell <= 0) continue
      if (inCell >= 8 && h - (fromBottom + 1) * 8 > 0) {
        // a full cell under the edge: the fill, fading toward the floor
        put(frame, x + i, y + r, " ", c, { bg: mix(ground, c, 0.18 + 0.22 * (fromBottom / Math.max(1, rows))) })
      } else {
        // the edge: the line's own ink, as high as its value, an eighth of a cell fine
        put(frame, x + i, y + r, String.fromCodePoint(0x2580 + Math.min(8, inCell)), c, { bg: ground })
      }
    }
  }
}

function drawStrip(frame: Frame, x: number, y: number, width: number) {
  const half = Math.floor((width - 3) / 2)
  const sides: [string, Side, (number | null)[], number][] = [
    ["Memory in use", "memory", week ? model.memoryWeek : model.memoryHour, MEMORY],
    ["Disk free", "disk", week ? model.diskWeek : model.diskHour, DISK],
  ]
  sides.forEach(([title, side, values, ink], i) => {
    const sx = x + i * (half + 3)
    const words = hourWords(values, week)
    put(frame, sx, y, title, WHITE, { bold: true })
    // the period it covers: beside the title where there is room, else under the line
    if (len("Memory in use") + 2 + len(words) <= half) put(frame, sx + half - len(words), y, words, FAINT)
    else put(frame, sx, y + 4, words, FAINT)
    const vals = values.filter((v): v is number => v !== null)
    const first = vals[0] ?? 0
    const last = vals[vals.length - 1] ?? 0
    const by = Math.abs(last - first)
    const disk = side === "disk"
    const move = by < 1 << 20 || by < Math.max(first, last) * 0.002 ? "about the same" : `${last > first ? "up" : "down"} ${sizeText(by, disk)}`
    const [num, unit] = sizeParts(last, disk)
    const e = put(frame, sx, y + 1, num, INK, { bold: true })
    put(frame, e + 1, y + 1, unit, MUTED)
    put(frame, sx + half - len(move), y + 1, move, MUTED)
    areaCells(frame, sx, y + 2, half, 2, values, ink, PANEL)
  })
  // hour · 7 days: a segmented control, the chosen one bright on a quiet pill
  const stacked = len("Memory in use") + 2 + len("the last hour") > half
  if (stacked) y++
  const words = ["hour", "7 days"]
  const total = words.reduce((n, w) => n + len(w) + 2, 0) + 1
  let cx = x + Math.floor((width - total) / 2)
  words.forEach((w, i) => {
    const on = (i === 1) === week
    if (on) pill(frame, cx, y + 4, len(w) + 2, RAISED)
    const at0 = cx
    put(frame, cx + 1, y + 4, w, on ? WHITE : FAINT, { bold: on })
    hit(at0, at0 + len(w) + 1, y + 4, () => {
      week = i === 1
    })
    cx += len(w) + 2
    if (i === 0) {
      put(frame, cx, y + 4, "·", FAINT)
      cx += 1
    }
  })
  return y + 6
}

interface Block {
  lines: { text: string; ink: number; bold?: boolean; undo?: boolean; entry?: number }[]
}

function logBlocks(width: number): { day: string; block: Block }[] {
  return model.log.map((e: LogEntry, n) => {
    const lines: Block["lines"] = wrap(e.sentence, width).map((t) => ({ text: t, ink: INK }))
    const undone = demoUndos.has(n)
    const d = undone ? `${detailOf(e)} · Undo played in the demo` : detailOf(e)
    const can = e.canUndo && !undone
    const dl = wrap(d, can ? width - 6 : width)
    dl.forEach((t, i) => lines.push({ text: t, ink: FAINT, undo: can && i === dl.length - 1, entry: n }))
    return { day: e.day, block: { lines } }
  })
}

function drawLog(frame: Frame, x: number, y: number, width: number, bottom: number) {
  const blocks = logBlocks(width)
  logOffset = Math.max(0, Math.min(blocks.length - 1, logOffset))
  let cy = y
  let shown = 0
  let lastDay = ""
  for (let i = logOffset; i < blocks.length; i++) {
    const { day, block } = blocks[i]!
    const head = day !== lastDay ? (lastDay ? 2 : 1) : 0
    // whole entries only, with the foot line kept free
    if (cy + head + block.lines.length + 1 > bottom - 1 && shown > 0) break
    if (cy + head + block.lines.length > bottom) break
    if (head) {
      if (lastDay) cy++
      put(frame, x, cy, day, MUTED, { bold: true })
      cy++
      lastDay = day
    }
    for (const l of block.lines) {
      const e = put(frame, x, cy, l.text, l.ink)
      if (l.undo) {
        put(frame, e + 2, cy, "Undo", MUTED, { underline: true })
        const n = l.entry!
        hit(e + 2, e + 5, cy, () => demoUndos.add(n))
      }
      cy++
    }
    shown++
  }
  const below = blocks.length - logOffset - shown
  const foot = below > 0 ? `${below} more below` : logOffset > 0 ? `${logOffset} more above` : ""
  if (foot) put(frame, x + width - len(foot), bottom, foot, MUTED)
  for (let yy = y; yy <= bottom; yy++) hit(x, x + width - 1, yy, undefined, { scroll: (by) => (logOffset = Math.max(0, Math.min(blocks.length - 1, logOffset + by))) })
}

// ---------------------------------------------------------------- the middle: a row's story
function drawStory(frame: Frame, r: Row, x: number, y: number, width: number, bottom: number) {
  const g = groupOf(r)
  const disk = g.side === "disk"
  const name = shownName(r)
  const nameLines = wrap(name, width - 3)
  put(frame, x, y, "●", GROUP[r.kind] ?? MUTED)
  nameLines.forEach((l, i) => put(frame, x + 2, y + i, l, WHITE, { bold: true }))
  let cy = y + nameLines.length
  put(frame, x + 2, cy, [g.title, r.state].filter(Boolean).join(" · "), MUTED)
  cy += 2
  // the numbers: memory or disk, CPU when known, and the row's own hour to the right
  let cx = x
  const [num, unit] = sizeParts(r.bytes, disk)
  put(frame, cx, cy, disk ? "Disk" : "Memory", MUTED)
  const nw = bigNumber(cx, (cy + 1) * 2 + 1, num, WHITE)
  const unitX = cx + nw + 1
  cx = Math.max(unitX + len(unit), cx + 8) + 3
  put(frame, unitX, cy + 3, unit, MUTED)
  if (r.cpu >= 0) {
    put(frame, cx, cy, "CPU", MUTED)
    const c = cpuText(r.cpu) ?? "0"
    const cw = bigNumber(cx, (cy + 1) * 2 + 1, c, WHITE)
    put(frame, cx + cw + 1, cy + 3, "%", MUTED)
    cx += Math.max(cw + 2, 5) + 3
  }
  const beside = x + width - cx >= 14
  if (r.hour && beside) {
    put(frame, cx, cy, "Its last hour", MUTED)
    areaCells(frame, cx, cy + 1, x + width - cx, 3, r.hour, disk ? DISK : MEMORY, PANEL, 0.25)
    const began = `an hour ago, ${sizeText(r.hour[0]!, disk)}`
    if (len(began) <= x + width - cx) put(frame, cx, cy + 4, began, FAINT)
  }
  cy += 6
  if (r.hour && !beside) {
    // no room beside the numbers: the hour stands under them, the width of the middle
    const began = `an hour ago, ${sizeText(r.hour[0]!, disk)}`
    put(frame, x, cy, "Its last hour", MUTED)
    put(frame, x + width - len(began), cy, began, FAINT)
    areaCells(frame, x, cy + 1, width, 2, r.hour, disk ? DISK : MEMORY, PANEL, 0.25)
    cy += 4
  }
  // the one line: a mark, the lead in bold and the sentence after it, in the colour of what it says
  const fate = fateOf(r)
  if (fate) {
    const ink = fate.kind === "asks" ? WHITE : fate.kind === "goes" ? FIX : GROUP[r.kind] ?? MUTED
    const mark = fate.kind === "asks" ? "◇" : fate.kind === "goes" ? "▾" : "●"
    put(frame, x, cy, mark, ink, { bold: true })
    const words = fate.note ? `${fate.lead} ${fate.note}` : fate.lead
    wrap(words, width - 2).forEach((l, i) => {
      if (i === 0) {
        const e = put(frame, x + 2, cy, l.slice(0, fate.lead.length), ink, { bold: true })
        put(frame, e, cy, l.slice(fate.lead.length), ink)
      } else put(frame, x + 2, cy, l, ink)
      cy++
    })
    cy++
  }
  // the facts: labels in one column; a long value wraps and is never cut; only whole facts
  const list = storyFacts(r)
  const column = Math.min(16, Math.max(...list.map((f) => len(f.label)), 4) + 3)
  for (const f of list) {
    const go = f.label === "Runs in" && r.goTo
    const room = width - column - (go ? 7 : 0)
    const lines = wrap(f.value, room)
    if (cy + lines.length - 1 > bottom) break
    put(frame, x, cy, f.label, MUTED)
    lines.forEach((l, i) => {
      const link = f.link && rowByKey(f.link)
      const e = put(frame, x + column, cy + i, l, link ? GROUP[link.kind] ?? INK : INK, { underline: !!link })
      if (link) hit(x + column, e - 1, cy + i, () => choose(link.key))
    })
    if (go) {
      put(frame, x + width - 5, cy, "Go to", MUTED, { underline: true })
      hit(x + width - 5, x + width - 1, cy, () => (goNote = true))
      if (goNote && cy + lines.length <= bottom) {
        put(frame, x + column, cy + lines.length, "demo: there is no cmux tab to bring forward", FAINT, { max: x + width - 1 })
        cy++
      }
    }
    cy += lines.length
  }
}

// ---------------------------------------------------------------- the middle: Ask MinMacs
function ask(q: string) {
  const question = q.replace(/\s+/gu, " ").trim()
  const got = answerFor(question)
  pressed = null
  answerOffset = 0
  // A new answer lets go of the active row unless it opens another story.
  active = null
  if ("row" in got) {
    // "what is :3001" makes that row the active one, so its story shows
    if (rowByKey(got.row)) {
      choose(got.row)
      answer = null
      return
    }
    answer = { question, answer: ASK_CANNOT, entries: [] }
    return
  }
  answer = got
}

function scrollAnswer(by: number) {
  if (answer) answerOffset = Math.max(0, Math.min(answer.entries.length - 1, answerOffset + by))
}

function drawAnswer(frame: Frame, a: Answer, x: number, y: number, width: number, bottom: number, compact: boolean) {
  const asked = `You asked “${a.question}”`
  const back = ASK_BACK
  const room = width - len(back) - 2
  const { ambiguousWidth } = frame.cells
  const preview = truncate(asked, room * 3, "", ambiguousWidth)
  const askedLines = wrapCells(preview, room, ambiguousWidth)
  const visibleLines = askedLines.slice(0, 2)
  if (visibleLines.length < askedLines.length || preview !== asked) {
    const lastLine = visibleLines.pop() ?? ""
    const ending = "...”"
    const line = truncate(lastLine, room - widthOf(ending, ambiguousWidth), "", ambiguousWidth)
    visibleLines.push(line.trimEnd() + ending)
  }
  const ink = style(frame, FAINT, PANEL)
  visibleLines.forEach((l, i) => write(frame.cells, x, y + i, l, ink, x + room))
  put(frame, x + width - len(back), y, back, MUTED, { underline: true })
  hit(x + width - len(back), x + width - 1, y, () => (answer = null))
  let cy = y + visibleLines.length + (compact ? 0 : 1)
  const intro: [string | undefined, number][] = [[a.answer, INK], [a.byline, FAINT], [a.demoNote, FAINT]]
  for (const [text, ink] of intro) {
    if (!text) continue
    for (const line of wrap(text, width)) {
      if (cy >= bottom) break
      put(frame, x, cy++, line, ink)
    }
  }
  if (!compact) cy++
  if (a.suggest && cy + (pressed ? 2 : 1) <= bottom) {
    if (pressed) {
      put(frame, x, cy, a.suggest === "Undo" ? "Taking it back." : "Kept. No rule acts on it until then.", MUTED)
      put(frame, x, cy + 1, "demo: nothing changed on this Mac", FAINT)
      cy += 3
    } else {
      const w = len(a.suggest) + 4
      pill(frame, x, cy, w, RAISED)
      put(frame, x + 2, cy, a.suggest, WHITE, { bold: true })
      hit(x, x + w - 1, cy, () => (pressed = a.suggest!))
      cy += 2
    }
  }
  if (a.examples) {
    if (cy < bottom) put(frame, x, cy++, "It can answer questions like these:", MUTED)
    for (const q of a.examples) {
      if (cy >= bottom) break
      const e = put(frame, x + 2, cy, q, INK, { underline: true })
      hit(x + 2, e - 1, cy, () => ask(q))
      cy++
    }
    return
  }
  // its entries, each a press that makes its row the active one; whole entries only
  const entries = a.entries
  let shown = 0
  for (let i = answerOffset; i < entries.length; i++) {
    const e = entries[i]!
    const lines: [string, number][] = [
      ...wrap(e.sentence, width - 2).map((t): [string, number] => [t, INK]),
      ...(e.why ? wrap(e.why, width - 2).map((t): [string, number] => [t, MUTED]) : []),
      ...(e.detail ? wrap(e.detail, width - 2).map((t): [string, number] => [t, FAINT]) : []),
    ]
    if (cy + lines.length > bottom) break
    const row = e.row && rowByKey(e.row)
    put(frame, x, cy, "▸", row ? GROUP[row.kind] ?? MUTED : FAINT)
    lines.forEach(([t, ink], k) => {
      put(frame, x + 2, cy + k, t, ink)
      if (row) hit(x, x + width - 1, cy + k, () => choose(row.key))
    })
    cy += lines.length
    shown++
  }
  const below = entries.length - answerOffset - shown
  const foot = below > 0 ? `${below} more below` : answerOffset > 0 ? `${answerOffset} more above` : ""
  if (foot) put(frame, x + width - len(foot), bottom, foot, MUTED)
  for (let yy = y; yy <= bottom; yy++) hit(x, x + width - 1, yy, undefined, { scroll: scrollAnswer })
}

/** Keep the last columns of the field without cutting a grapheme in two. */
function tailByWidth(s: string, columns: number, ambiguousWidth: number) {
  let width = widthOf(s, ambiguousWidth)
  let start = 0
  while (width > columns) {
    const cluster = clusterAt(s, start, ambiguousWidth)
    width -= clusterWidth(cluster)
    start = clusterEnd(cluster)
  }
  return s.slice(start)
}

function drawField(frame: Frame, x: number, y: number, width: number) {
  pill(frame, x, y, width, RAISED)
  if (asking || field) {
    const start = x + 2
    const room = width - 5 // two cells of padding at each end and one for the cursor
    const shown = tailByWidth(field, room, frame.cells.ambiguousWidth)
    const e = write(frame.cells, start, y, shown, style(frame, WHITE, RAISED), start + room)
    if (asking) put(frame, e, y, " ", RAISED, { bg: INK })
    const hint = "return asks · esc clears"
    if (asking && x + width - 2 - len(hint) > e + 2) put(frame, x + width - 2 - len(hint), y, hint, FAINT)
  } else put(frame, x + 2, y, ASK_TITLE, FAINT)
  hit(x, x + width - 1, y, () => {
    asking = true
  })
}

// ---------------------------------------------------------------- the dock
const PILL_W = 26

function runState(frame: Frame) {
  if (!run) return null
  const list = fixes()
  const t = frame.time - (run.startedAt ?? frame.time)
  if (!run.ended) {
    run.done = Math.min(run.stopAfter, Math.floor(t / STEP_MS))
    if (run.done >= run.stopAfter) {
      run.ended = true
      run.endedAt = frame.time
    }
  }
  const landed = list.slice(0, run.done)
  return {
    list,
    landed,
    memory: landed.reduce((n, f) => n + f.memory, 0) - (run.ended && run.done === list.length ? 96 * 1024 * 1024 : 0),
    disk: landed.reduce((n, f) => n + f.disk, 0),
    fraction: Math.min(1, (t % STEP_MS) / STEP_MS),
  }
}

function gains(frame: Frame, x: number, y: number, memory: number, disk: number, max: number, suffix = "") {
  let cx = x
  if (memory > 0) cx = put(frame, cx, y, `+${sizeText(memory, false)} memory`, MEMORY, { max })
  if (memory > 0 && disk > 0) cx = put(frame, cx, y, " · ", FAINT, { max })
  if (disk > 0) cx = put(frame, cx, y, `+${sizeText(disk, true)} disk`, DISK, { max })
  if (suffix) cx = put(frame, cx + 1, y, suffix, MUTED, { max })
  return cx
}

const gainsLen = (memory: number, disk: number, suffix = "") =>
  (memory > 0 ? len(`+${sizeText(memory, false)} memory`) : 0) + (memory > 0 && disk > 0 ? 3 : 0) + (disk > 0 ? len(`+${sizeText(disk, true)} disk`) : 0) + (suffix ? len(suffix) + 1 : 0)

/** The end note: whole sentences only, where removed things went first, a Skipped list shortened before it goes. */
function endNote(note: string, width: number, rows: number) {
  const parts = note.split(/(?<=\.) /)
  const skipped = parts.find((p) => p.startsWith("Skipped ")) ?? null
  const rest = parts.filter((p) => p !== skipped)
  const fits = (s: string) => wrap(s, width).length <= rows
  const tries: string[] = []
  if (skipped) tries.push([...rest, skipped].join(" "))
  const items = skipped ? skipped.replace(/^Skipped /, "").replace(/\.$/, "").split(/, | and /) : []
  for (let k = items.length - 1; k >= 1; k--) tries.push([...rest, `Skipped ${items.slice(0, k).join(", ")} and more.`].join(" "))
  tries.push(rest.join(" "))
  for (const t of tries) if (t && fits(t)) return wrap(t, width)
  return []
}

function drawRing(cx: number, cy: number, lit: Row | null) {
  // Memory by group, the rest in calm grey, the disk as the thin outer track: DESIGN rule 4.
  const slices = (groups: Group[], used: number, total: number) => {
    const out: [number, number][] = []
    let left = used
    for (const g of groups) {
      const sum = Math.min(left, g.rows.reduce((n, r) => n + r.bytes, 0))
      out.push([sum / total, GROUP[g.rows[0]?.kind ?? "other"] ?? MUTED])
      left -= sum
    }
    out.push([left / total, GROUP.other!])
    return out
  }
  let mem = slices(model.memoryGroups, model.memoryUsed, model.memoryTotal)
  let disk = slices(model.diskGroups, model.diskTotal - model.diskFree, model.diskTotal)
  if (lit) {
    // the row's own arc, where it stands in its group's slice; everything else steps back
    const side = groupOf(lit).side
    const groups = side === "disk" ? model.diskGroups : model.memoryGroups
    const total = side === "disk" ? model.diskTotal : model.memoryTotal
    let before = 0
    for (const g of groups) {
      if (g.rows.includes(lit)) {
        for (const r of g.rows) {
          if (r === lit) break
          before += r.bytes
        }
        break
      }
      before += g.rows.reduce((n, r) => n + r.bytes, 0)
    }
    const dim = (list: [number, number][]) => list.map(([s, c]): [number, number] => [s, mix(RAISED, c, 0.35)])
    const cut = (list: [number, number][]) => {
      const out: [number, number][] = []
      let at0 = 0
      const a = before / total
      const b = (before + lit.bytes) / total
      for (const [share, c] of list) {
        const lo = at0
        const hi = at0 + share
        if (hi <= a || lo >= b) out.push([share, c])
        else {
          if (a > lo) out.push([a - lo, c])
          out.push([Math.min(hi, b) - Math.max(lo, a), WHITE])
          if (hi > b) out.push([hi - b, c])
        }
        at0 = hi
      }
      return out
    }
    if (side === "disk") {
      disk = cut(dim(disk))
      mem = dim(mem)
    } else {
      mem = cut(dim(mem))
      disk = dim(disk)
    }
  }
  const pick = (list: [number, number][], a: number) => {
    let s = 0
    for (const [share, c] of list) {
      s += share
      if (a < s) return c
    }
    return LINE
  }
  for (let y = -5; y < 5; y++) {
    for (let x = -5; x < 5; x++) {
      // each pixel takes the colour most of it falls in, so the ring stays crisp and round
      const votes = new Map<number, number>()
      for (let sy = 0; sy < 4; sy++) {
        for (let sx = 0; sx < 4; sx++) {
          const dx = x + (sx + 0.5) / 4
          const dy = y + (sy + 0.5) / 4
          const r = Math.hypot(dx, dy)
          const a = (Math.atan2(dx, -dy) / (2 * Math.PI) + 1) % 1
          const c = r >= 2.0 && r < 3.6 ? pick(mem, a) : r >= 4.0 && r < 4.9 ? mix(RAISED, pick(disk, a), 0.7) : RAISED
          votes.set(c, (votes.get(c) ?? 0) + 1)
        }
      }
      let best = RAISED
      let most = 0
      for (const [c, v] of votes) if (v > most || (v === most && c !== RAISED)) [best, most] = [c, v]
      dot(cx + x, cy + y, best)
    }
  }
}

let pillHover = false

function drawDock(frame: Frame, top: number) {
  const x0 = 2
  const width = W - 4
  // the slim band: a raised ground, its corners stepped, from the lower half of `top` to the upper half of top + 4
  knit(x0, top * 2 + 1, width, (top + 4) * 2 + 1, RAISED, PANEL)
  const rs = runState(frame)
  const total = fixes().length
  const act = rowByKey(active)
  // the ring and the numbers beside it: the Mac, a row's, or the Mac after the fixes
  drawRing(x0 + 7, top * 2 + 5, act)
  const nx = x0 + 14
  const pillX = Math.floor((W - PILL_W) / 2)
  const nmax = pillX - 3
  if (act && !rs) {
    const d = groupOf(act).side === "disk"
    const [num, unit] = sizeParts(act.bytes, d)
    const e = put(frame, nx, top + 1, num, WHITE, { bold: true, max: nmax })
    put(frame, e + 1, top + 1, unit, MUTED, { max: nmax })
    const used = d ? `of ${sizeText(model.diskTotal - model.diskFree, true)} disk in use` : `of ${sizeText(model.memoryUsed, false)} memory in use`
    put(frame, nx, top + 2, used, MUTED, { max: nmax })
    const cpu = cpuText(act.cpu)
    if (cpu) put(frame, nx, top + 3, `CPU ${cpu} %`, FAINT, { max: nmax })
  } else if (pillHover && !rs && total) {
    put(frame, nx, top + 1, `After all ${fixesText(total)}`, MUTED, { max: nmax })
    const after = sizeParts(model.memoryUsed - memoryBack(), false)
    const e = put(frame, nx, top + 2, after[0], WHITE, { bold: true, max: nmax })
    put(frame, e + 1, top + 2, `${after[1]} memory in use`, MUTED, { max: nmax })
    const e2 = put(frame, nx, top + 3, wholeText(model.diskFree + diskBack(), true), WHITE, { max: nmax })
    put(frame, e2 + 1, top + 3, "disk free", MUTED, { max: nmax })
  } else {
    const used = sizeParts(model.memoryUsed, false)
    const totalMem = wholeText(model.memoryTotal, false)
    const e = put(frame, nx, top + 1, `${used[0]} / ${totalMem}`, WHITE, { bold: true, max: nmax })
    put(frame, e + 1, top + 1, "memory in use", MUTED, { max: nmax })
    const e2 = put(frame, nx, top + 3, wholeText(model.diskFree, true), WHITE, { bold: true, max: nmax })
    put(frame, e2 + 1, top + 3, "disk free", MUTED, { max: nmax })
  }

  // Fix Everything: the one vivid thing in the window
  const py0 = (top + 1) * 2
  const py1 = (top + 4) * 2
  const right = pillX + PILL_W + 2
  const rmax = W - 14
  const rw = rmax - right + 1
  if (rs && !run!.ended) {
    // dark, filling with orange from the left as fixes land, holding the step
    knit(pillX, py0, PILL_W, py1, 0x2a2a2a, RAISED)
    const filled = Math.round(((run!.done + rs.fraction * 0.9) / total) * PILL_W)
    for (let i = 0; i < filled; i++) for (let yy = py0; yy < py1; yy++) if (at(pillX + i, yy) !== RAISED) dot(pillX + i, yy, mix(0x2a2a2a, FIX, 0.85))
    const fix = rs.list[run!.done]
    const step = fix ? stepWords(fix) : "Fixing"
    put(frame, pillX + Math.floor((PILL_W - len(step)) / 2), top + 2, step, WHITE, { bold: true })
    const e = put(frame, right, top + 1, `Fix ${Math.min(run!.done + 1, total)} of ${total}`, WHITE, { bold: true })
    put(frame, e + 2, top + 1, "Stop", MUTED, { underline: true })
    hit(e + 2, e + 5, top + 1, () => stopRun())
    // Bark Code's knitted row, a stitch at a time, beside the count
    const n = 1 + (Math.floor(frame.time / 160) % 8)
    const knitRow = "▀▄".repeat(4).slice(0, n)
    put(frame, e + 8, top + 1, knitRow.slice(0, -1), FAINT, { max: rmax })
    put(frame, e + 8 + n - 1, top + 1, knitRow.slice(-1), INK, { max: rmax })
    if (gainsLen(rs.memory, rs.disk, "so far") <= rw) gains(frame, right, top + 2, rs.memory, rs.disk, rmax, "so far")
    else {
      gains(frame, right, top + 2, rs.memory, 0, rmax)
      gains(frame, right, top + 3, 0, rs.disk, rmax, "so far")
    }
  } else if (rs && run!.ended) {
    knit(pillX, py0, PILL_W, py1, FIX, RAISED)
    const all = run!.done === total
    const title = all ? `${fixesText(run!.done)} done` : `${run!.done} of ${fixesText(total)} done`
    const face = all ? `✓ ${title}` : title
    put(frame, pillX + Math.floor((PILL_W - len(face)) / 2), top + 2, face, 0x1a0e00, { bold: true })
    let ly = top + 1
    if (gainsLen(rs.memory, rs.disk) <= rw) gains(frame, right, ly++, rs.memory, rs.disk, rmax)
    const stopped = total - run!.done
    const note = all ? END_NOTE : `Skipped 2 agents that ask you, 1 fix that needs your own press and ${fixesText(stopped)} you stopped.`
    for (const l of endNote(note, rw, top + 4 - ly)) put(frame, right, ly++, l, MUTED)
  } else if (total) {
    knit(pillX, py0, PILL_W, py1, pillHover ? mix(FIX, WHITE, 0.15) : FIX, RAISED)
    const label = "Fix Everything"
    const cap = ` ${total} `
    const lx = pillX + Math.floor((PILL_W - len(label) - len(cap) - 2) / 2)
    const e = put(frame, lx, top + 2, label, 0x1a0e00, { bold: true })
    put(frame, e + 2, top + 2, cap, 0x1a0e00, { bold: true, bg: mix(FIX, 0x000000, 0.22) })
    // the gains on one line, then what a press runs first
    const gl = gainsLen(memoryBack(), diskBack())
    let ly = top + 1
    if (gl <= rw) gains(frame, right, ly++, memoryBack(), diskBack(), rmax)
    else {
      gains(frame, right, ly++, memoryBack(), 0, rmax)
      gains(frame, right, ly++, 0, diskBack(), rmax)
    }
    const first = fixes()[0]!
    const plan = `${fixesText(total)}, ${first.title} first`
    for (const l of wrap(plan, rw)) {
      if (ly > top + 3) break
      const at0 = l.indexOf(first.title)
      if (at0 >= 0) {
        const e1 = put(frame, right, ly, l.slice(0, at0), MUTED)
        const e2 = put(frame, e1, ly, first.title, INK, { bold: true })
        put(frame, e2, ly, l.slice(at0 + first.title.length), MUTED)
      } else put(frame, right, ly, l, MUTED)
      ly++
    }
  } else {
    knit(pillX, py0, PILL_W, py1, 0x2a2a2a, RAISED)
    const label = "✓ No fixes to run"
    put(frame, pillX + Math.floor((PILL_W - len(label)) / 2), top + 2, label, MUTED)
  }
  for (let yy = top + 1; yy <= top + 3; yy++) hit(pillX, pillX + PILL_W - 1, yy, fixPress)
  // two buttons only, at the right end: Settings and Quit
  const bx = W - 12
  put(frame, bx, top + 1, "Settings", screen === "settings" ? WHITE : MUTED, { underline: screen === "settings" })
  hit(bx, bx + 7, top + 1, () => toggleSettings())
  put(frame, bx, top + 3, "Quit", MUTED)
  hit(bx, bx + 3, top + 3, () => process.exit(0))
}

/** The step on the button; one too long shows its action alone, as MMFixStepAction words it. */
function stepWords(f: { key: string; step: string }) {
  if (len(f.step) <= PILL_W - 4) return f.step
  const kind = f.key.split(":")[0]
  return ({ wrapup: "Wrapping up", trash: "Moving to the Trash", stop: "Stopping", quit: "Quitting", remove: "Removing" } as Record<string, string>)[kind!] ?? "Fixing"
}

function fixPress() {
  if (run && !run.ended) {
    stopRun()
    return
  }
  run = { startedAt: null, skew: 0, done: 0, stopAfter: fixes().length, ended: false, endedAt: 0 }
}

function stopRun() {
  if (!run || run.ended) return
  // a press stops the run after the step it is on
  run.stopAfter = Math.min(run.stopAfter, run.done + 1)
}

// ---------------------------------------------------------------- Settings in place
function toggleSettings() {
  screen = screen === "settings" ? "window" : "settings"
  asking = false
}

function isOn(id: string) {
  return switchOn.get(id) ?? model.switches.find((s) => s.id === id)?.on ?? false
}

function drawSettings(frame: Frame, x: number, y: number, width: number, bottom: number) {
  const colW = Math.floor((width - 2) / 2)
  const cards = [
    { title: CARD_AWAKE, x, y },
    { title: CARD_CLEANUP, x: x + colW + 2, y },
  ]
  const order = [CARD_AWAKE, CARD_CLEANUP, CARD_MAC]
  const list = order.flatMap((c) => model.switches.filter((s) => s.card === c))
  settingIndex = Math.max(0, Math.min(list.length - 1, settingIndex))
  const focused = list[settingIndex]
  // A card is as tall as its rows. Where the window has room each row has air under it; where not, none.
  const heightOf = (title: string, gap: number) => {
    const sw = model.switches.filter((s) => s.card === title)
    return 2 + gap + sw.reduce((n, s) => n + (s.note ? 2 : 1) + gap, 0) + (title === CARD_MAC ? 1 + gap : 0)
  }
  const gap = heightOf(CARD_AWAKE, 1) + 1 + heightOf(CARD_MAC, 1) <= bottom - y + 1 ? 1 : 0
  const drawCard = (title: string, cx: number, cy: number) => {
    const sw = model.switches.filter((s) => s.card === title)
    const h = heightOf(title, gap)
    // its own colour as a tinted wash, and as the mark beside its title
    const ground = mix(RAISED, CARD_INK[title]!, 0.07)
    knit(cx, cy * 2, colW, (cy + h) * 2, ground, PANEL)
    put(frame, cx + 2, cy + 1, "■", CARD_INK[title]!)
    put(frame, cx + 4, cy + 1, title, WHITE, { bold: true })
    let ry = cy + 2 + gap
    for (const s of sw) {
      const on = isOn(s.id)
      const sel = s === focused
      if (sel) put(frame, cx + 1, ry, "▸", WHITE, { bold: true })
      put(frame, cx + 3, ry, "■", mix(ground, CARD_INK[title]!, on ? 0.9 : 0.45))
      put(frame, cx + 5, ry, s.title, sel ? WHITE : INK, { bold: sel })
      // the switch: a track in green when on, its knob at the end it is set to
      const kx = cx + colW - 7
      for (let i = 0; i < 4; i++) put(frame, kx + i, ry, " ", INK, { bg: on ? SWITCH_ON : 0x3a3a3a })
      put(frame, on ? kx + 3 : kx, ry, "●", WHITE, { bg: on ? SWITCH_ON : 0x3a3a3a })
      const idx = list.indexOf(s)
      hit(cx, cx + colW - 1, ry, () => {
        settingIndex = idx
        switchOn.set(s.id, !isOn(s.id))
      })
      if (s.note) put(frame, cx + 5, ry + 1, s.id === "agents" && !on ? "" : s.note, MUTED)
      ry += (s.note ? 2 : 1) + gap
    }
    if (title === CARD_MAC) put(frame, cx + 5, ry, TRASH_LINE, MUTED)
    return cy + h
  }
  const leftEnd = drawCard(CARD_AWAKE, cards[0]!.x, y)
  drawCard(CARD_MAC, x, leftEnd + 1)
  const rightEnd = drawCard(CARD_CLEANUP, cards[1]!.x, y)
  // what the focused switch does, as its tooltip says it, under the shorter column; and that the demo sets nothing
  if (focused) {
    const hx = cards[1]!.x + 2
    let hy = rightEnd + 1
    put(frame, hx, hy++, focused.title, MUTED, { bold: true })
    for (const l of wrap(focused.help, colW - 4)) put(frame, hx, hy++, l, MUTED)
    put(frame, hx, hy + 1, "demo: a press changes nothing on this Mac", FAINT)
  }
}

// ---------------------------------------------------------------- the view
export const MIN_W = 120
export const MIN_H = 28
const FOOTER: [string, string, (s: Screen) => boolean][] = [
  ["↑↓←→", "move", () => true],
  ["space", "switch", (s) => s === "settings"],
  ["esc", "back", () => true],
  ["f", "Fix Everything", () => !asking],
  ["a", "Ask MinMacs", (s) => s === "window" && !asking],
  ["h", "hour or 7 days", (s) => s === "window" && !asking],
  [",", "Settings", () => !asking],
  ["q", "quit", () => !asking],
]

function footer(frame: Frame) {
  let x = 2
  const full = FOOTER.reduce((n, [k, w]) => n + len(k) + 1 + len(w), 0)
  const sep = full + 5 * (FOOTER.length - 1) <= W - 4 ? "  ·  " : full + 3 * (FOOTER.length - 1) <= W - 4 ? "   " : "  "
  FOOTER.forEach(([k, what, live], i) => {
    const on = live(screen)
    if (i) x = put(frame, x, H - 1, sep, 0x3a3a3a)
    x = put(frame, x, H - 1, k, on ? INK : 0x3f3f3f, { bold: on })
    x = put(frame, x + 1, H - 1, what, on ? FAINT : 0x3f3f3f)
  })
}

export function view(frame: Frame) {
  const { columns, rows } = frame.rect
  if (columns !== W || rows !== H) {
    W = columns
    H = rows
    px = new Uint32Array(W * H * 2)
  }
  px.fill(BG)
  hits = []
  placed = []
  if (run && run.startedAt === null) run.startedAt = frame.time - run.skew
  if (W < MIN_W || H < MIN_H) {
    flush(frame)
    const say = `MinMacs needs a window of at least ${MIN_W} × ${MIN_H}. This one is ${W} × ${H}.`
    const lines = wrap(say, Math.max(10, W - 4))
    lines.forEach((l, i) => put(frame, Math.max(0, Math.floor((W - len(l)) / 2)), Math.floor(H / 2) - 1 + i, l, WHITE, { bold: true }))
    put(frame, 2, H - 1, "q quit", FAINT)
    return
  }

  // the window: its glass from the lower half of row 2 to the upper half of row H - 2, its corners stepped
  knit(1, 5, W - 2, (H - 2) * 2 + 1, PANEL)
  drawDog(3, 0)
  // the dock and the columns, in pixels first
  const dockTop = H - 7
  const colTop = 5
  const colBottom = dockTop - 2
  const U = W - 6
  const LW = Math.max(30, Math.min(64, Math.floor(U * 0.3)))
  const MW = U - 6 - 2 * LW
  const xL = 3
  const xM = xL + LW + 3
  const xR = xM + MW + 3
  // the dock draws its pixels first; its words go on after the flush
  drawDock(frame, dockTop)
  flush(frame)
  hits = []

  // the band above the window: the dog's name beside it, and what this is
  put(frame, 21, 1, "MinMacs", WHITE, { bold: true })
  const what = "demo · the app's made-up busy day, from its render fixtures · nothing here is measured"
  if (31 + len(what) < W - 2) put(frame, 31, 1, what, FAINT)
  else put(frame, 31, 1, "demo · the app's made-up busy day, nothing measured", FAINT)

  // the top line: who asks you; it says so in words, with the diamond of a row that asks
  if (model.asks) {
    put(frame, 3, 3, "◇", WHITE, { bold: true })
    put(frame, 5, 3, model.asks, WHITE, { bold: true })
  }
  if (screen === "settings") {
    const done = "Done  esc"
    pill(frame, W - 4 - len(done) - 3, 3, len(done) + 4, RAISED)
    put(frame, W - 4 - len(done) - 1, 3, "Done", WHITE, { bold: true })
    put(frame, W - 4 - len(done) - 1 + 6, 3, "esc", FAINT)
    hit(W - 4 - len(done) - 3, W - 4, 3, () => toggleSettings())
    // the cards stand where the lists and the middle were
    drawSettingsPixels(frame, xL, colTop, U, colBottom)
  } else {
    // hairlines between the three
    for (let yy = colTop; yy <= colBottom; yy++) {
      put(frame, xM - 2, yy, "│", LINE)
      put(frame, xR - 2, yy, "│", LINE)
    }
    drawSide(frame, model.memoryGroups, "memory", xL, colTop, LW, colBottom - colTop + 1)
    drawSide(frame, model.diskGroups, "disk", xR, colTop, LW, colBottom - colTop + 1)
    drawMiddle(frame, xM, colTop, MW, colBottom)
  }
  // the dock's words, on its flushed ground
  drawDock(frame, dockTop)
  footer(frame)
}

/** Draws pixels added after the flush into their cells. */
function flushRect(frame: Frame, x: number, y: number, columns: number, rows: number) {
  for (let row = y; row < y + rows; row++) {
    for (let col = x; col < x + columns; col++) {
      const up = px[row * 2 * W + col] ?? BG
      const lo = px[(row * 2 + 1) * W + col] ?? BG
      if (up === lo) setCell(frame.cells, col, row, 0x20, style(frame, INK, up))
      else setCell(frame.cells, col, row, 0x2580, style(frame, up, lo))
    }
  }
}

function drawSettingsPixels(frame: Frame, x: number, top: number, width: number, bottom: number) {
  // cards draw their own grounds as pixels; flush the area after, then their words
  const before = hits.length
  drawSettings(frame, x, top, width, bottom)
  hits.length = before
  flushRect(frame, x - 1, top, width + 2, bottom - top + 1)
  drawSettings(frame, x, top, width, bottom)
}

function drawMiddle(frame: Frame, x: number, top: number, width: number, bottom: number) {
  const fieldY = bottom
  const story = rowByKey(active)
  const before = hits.length
  const paint = () => {
    if (story) drawStory(frame, story, x, top, width, fieldY - 2)
    else if (answer) {
      // At the smallest terminal sizes the answer uses the space normally taken by the charts.
      const compact = fieldY - top < 26
      const y = compact ? top : drawStrip(frame, x, top, width)
      drawAnswer(frame, answer, x, y, width, fieldY - 2, compact)
    } else {
      const y = drawStrip(frame, x, top, width)
      drawLog(frame, x, y, width, fieldY - 2)
    }
    drawField(frame, x, fieldY, width)
  }
  // pixels first (charts, digits, pills), then the words over them
  paint()
  hits.length = before
  flushRect(frame, x, top, width, bottom - top + 1)
  paint()
}

// ---------------------------------------------------------------- keys
function sideRows(side: Side) {
  return (side === "memory" ? model.memoryGroups : model.diskGroups).flatMap((g) => g.rows)
}

function move(dir: "up" | "down" | "left" | "right") {
  scrolledPast = null
  const r = rowByKey(active)
  if (!r) {
    // with none active, to a side's first row
    active = sideRows(dir === "right" ? "disk" : "memory")[0]?.key ?? null
    return
  }
  const side = groupOf(r).side
  if (dir === "up" || dir === "down") {
    const list = sideRows(side)
    const i = list.indexOf(r)
    active = list[Math.max(0, Math.min(list.length - 1, i + (dir === "down" ? 1 : -1)))]!.key
    return
  }
  const to: Side = dir === "left" ? "memory" : "disk"
  if (to === side) return
  // to the row of the other side at its height
  const here = placed.find((p) => p.key === r.key)
  const there = placed.filter((p) => p.side === to)
  if (here && there.length) {
    there.sort((a, b) => Math.abs(a.y - here.y) - Math.abs(b.y - here.y))
    active = there[0]!.key
  } else active = sideRows(to)[0]?.key ?? null
}

export function keys(key: Key) {
  if (key.mouse) {
    const m = key.mouse
    pointerMoved = true
    const under = hits.filter((h) => m.y === h.y && m.x >= h.x0 && m.x <= h.x1)
    hover = under.find((h) => h.row)?.row ?? null
    pillHover = !!under.find((h) => h.act === fixPress)
    if (m.action === "press" && m.button === "left") {
      const act = under.findLast((h) => h.act)?.act
      if (act) act()
      else if (screen === "window") active = null
    }
    if (m.action === "scroll-up" || m.action === "scroll-down") {
      const h = under.find((q) => q.scroll)
      h?.scroll?.(m.action === "scroll-down" ? 1 : -1)
    }
    return true
  }
  if (matchesShortcut(key, "ctrl+c")) process.exit(0)
  if (asking) {
    if (key.name === "escape") {
      if (field) field = ""
      else asking = false
      return true
    }
    if (key.name === "enter") {
      const q = field.trim()
      if (q) {
        ask(q)
        field = ""
      }
      asking = false
      return true
    }
    if (key.name === "backspace") {
      const last = graphemes.segment(field).containing(field.length - 1)
      field = field.slice(0, last?.index ?? 0)
      return true
    }
    if ((key.name === "char" || key.name === "paste") && !key.ctrl) {
      field += key.base === "space" ? " " : key.text.replace(/\s+/gu, " ")
      return true
    }
    return false
  }
  if (key.name === "escape") {
    if (screen === "settings") screen = "window"
    else if (active) active = null
    else if (answer) answer = null
    return true
  }
  if (screen === "window" && answer && !active && (key.name === "pageup" || key.name === "pagedown")) {
    scrollAnswer(key.name === "pagedown" ? 1 : -1)
    return true
  }
  if (key.name === "up" || key.name === "down" || key.name === "left" || key.name === "right") {
    if (screen === "settings") {
      const n = model.switches.length
      if (key.name === "up") settingIndex = Math.max(0, settingIndex - 1)
      if (key.name === "down") settingIndex = Math.min(n - 1, settingIndex + 1)
      if (key.name === "right" && settingIndex < 3) settingIndex = 3
      if (key.name === "left" && settingIndex >= 3 && settingIndex < 7) settingIndex = 0
      return true
    }
    pointerMoved = false
    hover = null
    move(key.name)
    return true
  }
  if (key.name === "char" && key.base === "space") {
    if (screen === "settings") {
      const order = [CARD_AWAKE, CARD_CLEANUP, CARD_MAC]
      const list = order.flatMap((c) => model.switches.filter((s) => s.card === c))
      const s = list[settingIndex]
      if (s) switchOn.set(s.id, !isOn(s.id))
    }
    return true
  }
  if (key.name !== "char") return false
  const t = key.text
  if (t === "q") process.exit(0)
  if (t === "f") {
    fixPress()
    return true
  }
  if (t === ",") {
    toggleSettings()
    return true
  }
  if (screen !== "window") return false
  if (t === "a") {
    asking = true
    return true
  }
  if (t === "h") {
    week = !week
    return true
  }
  return false
}

/** For the snapshots and the gif: a named state. */
export function stage(s: { screen?: Screen; active?: string | null; hover?: string | null; week?: boolean; ask?: string; asking?: boolean; field?: string; run?: "running" | "done" | null; settingIndex?: number }) {
  model = load()
  screen = s.screen ?? "window"
  active = s.active ?? null
  hover = s.hover ?? null
  pointerMoved = !!s.hover
  week = !!s.week
  answer = null
  pressed = null
  asking = !!s.asking
  field = s.field ?? ""
  offsets.clear()
  scrolledPast = null
  demoUndos.clear()
  logOffset = 0
  settingIndex = s.settingIndex ?? 0
  switchOn.clear()
  run = null
  if (s.ask) ask(s.ask)
  if (s.run === "running") run = { startedAt: null, skew: 2 * STEP_MS + 600, done: 2, stopAfter: fixes().length, ended: false, endedAt: 0 }
  if (s.run === "done") run = { startedAt: null, skew: fixes().length * STEP_MS + 10, done: fixes().length, stopAfter: fixes().length, ended: false, endedAt: 0 }
}
