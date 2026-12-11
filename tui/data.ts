// The MinMacs menu window's model, made the way the app's own render fixtures make it.
//
// Every row, fact, fix, log entry and answer here is ported from this repo, read-only:
//   Sources/UI/Window/MMWindowFixture.m        the busy day: counts, ring, fixes, the run
//   Sources/UI/Window/MMWindowFixtureRows.m    servers, agents, apps, worktrees, caches, their facts
//   Sources/UI/Window/MMWindowFixtureLog.m     the log of a plain day
//   Sources/UI/Window/MMWindowFixtureAsk.m     the answers of Ask MinMacs
//   Sources/UI/Window/MMWindowFixtureWeek.m    the strip's 7 days
//   Sources/UI/Window/MMWindowModel.m, MMWindowCounts.m, Shell/MMFixRunner.m   the words
// Those fixtures are themselves made up ("Nothing here is measured. Every name is invented."), so
// this demo measures nothing either. Where the demo adds something of its own it says "demo".

export type Side = "memory" | "disk"
export type Kind = "server" | "agent" | "app" | "helper" | "tabs" | "worktree" | "cache"

export interface Fact {
  label: string
  value: string
  link?: string // the key of another row this fact names
}

export interface Row {
  key: string
  kind: Kind
  name: string
  state?: string // the quiet word
  bytes: number
  cpu: number // percent of a core, -1 when not known
  hour?: number[] // the row's own last hour, a value a minute
  facts: Fact[]
  inFix: boolean
  needsYou: boolean
  quiet: boolean
  project?: string
  nameInProject?: string
  workedAt?: number
  goTo?: string
}

export interface Group {
  key: string
  title: string
  side: Side
  rows: Row[]
  byProject: boolean
}

export interface Fix {
  key: string
  title: string
  memory: number
  disk: number
  needsYou: boolean
  step: string // the runner's words while it runs, MMFixStepText
}

export interface LogEntry {
  day: string
  time: string
  sentence: string
  who: string
  tokens: number
  canUndo: boolean
  more?: string
}

export interface AnswerEntry {
  sentence: string
  why?: string
  detail?: string
  row?: string
}

export interface Answer {
  question: string
  answer: string
  entries: AnswerEntry[]
  suggest?: string
  byline?: string
  examples?: string[]
  demoNote?: string
}

export interface Switch {
  id: string
  title: string
  card: string
  on: boolean
  note?: string
  help: string
}

export interface Model {
  asks: string | null
  memoryGroups: Group[]
  diskGroups: Group[]
  memoryUsed: number
  memoryTotal: number
  diskFree: number
  diskTotal: number
  memoryHour: number[]
  diskHour: number[]
  memoryWeek: (number | null)[]
  diskWeek: (number | null)[]
  fixes: Fix[]
  log: LogEntry[]
  switches: Switch[]
}

// Memory counts in 1024s, the disk in thousands, as the Finder does: DESIGN rule 10.
export const MB = 1024 * 1024
export const GB = MB * 1024
export const DMB = 1e6
export const DGB = 1e9

// ---------------------------------------------------------------- the words, MMWindowModel.m

export function sizeParts(bytes: number, disk: boolean): [string, string] {
  const K = disk ? 1000 : 1024
  const M = K * K
  const G = M * K
  if (bytes === 0) return ["0", "MB"]
  if (bytes < M - K / 2) return [String(Math.ceil(bytes / K)), "KB"]
  if (bytes < G - M / 2) return [(bytes / M).toFixed(0), "MB"]
  const x = bytes / G
  if (x >= 999.5) return [(x / K).toFixed(1), "TB"]
  if (x >= 99.95) return [x.toFixed(0), "GB"]
  if (x >= 9.995) return [x.toFixed(1), "GB"]
  const two = Math.abs(x * 10 - Math.round(x * 10)) > 0.3
  return [two ? x.toFixed(2) : x.toFixed(1), "GB"]
}

export const sizeText = (bytes: number, disk: boolean) => sizeParts(bytes, disk).join(" ")
export const wholeText = (bytes: number, disk: boolean) => sizeText(bytes, disk).replace(".0 ", " ")

export function cpuText(p: number) {
  if (p < 0.05) return null
  return p < 9.95 ? p.toFixed(1) : p.toFixed(0)
}

export function span(seconds: number) {
  const t = Math.max(0, Math.floor(seconds))
  if (t < 10) return null
  if (t < 60) return `${t} s`
  if (t < 3600) return `${Math.floor(t / 60)} min`
  if (t < 86400) return t % 3600 >= 60 ? `${Math.floor(t / 3600)} h ${Math.floor((t % 3600) / 60)} min` : `${Math.floor(t / 3600)} h`
  return t % 86400 >= 3600 && t < 7 * 86400 ? `${Math.floor(t / 86400)} d ${Math.floor((t % 86400) / 3600)} h` : `${Math.floor(t / 86400)} d`
}

export const count = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`
export const fixesText = (n: number) => count(n, "fix", "fixes")

function grouped(n: number) {
  return Math.round(n).toLocaleString("en-US")
}

function fact(label: string, value: string | null | undefined, link?: string): Fact | null {
  if (!value) return null
  return link ? { label, value, link } : { label, value }
}
const ports = (p: number[]) => (p.length ? `${p.length === 1 ? "port" : "ports"} ${p.join(", ")}` : null)
const F = {
  port: (p: number) => fact("Port", `:${p}`),
  project: (p: string) => (p === "/" || p === "~" ? null : fact("Project", p)),
  owner: (p: string) => fact("Project", p),
  runsIn: (w: string) => fact("Runs in", w),
  startedBy(who: string) {
    const chain = who.split("·").map((s) => s.trim()).filter(Boolean)
    const quit = chain[chain.length - 1] === "parent exited"
    if (quit) chain.pop()
    if (chain.length > 1 && chain[chain.length - 1] === "launchd") chain.pop()
    if (!chain.length) return quit ? fact("Started by", "a program that has quit") : null
    const w = chain.join(" in ")
    if (!quit) return fact("Started by", w)
    if (chain.length === 1) return fact("Started by", `a program in ${w} that has quit`)
    return fact("Started by", `${w}, its starter has quit`)
  },
  idle: (s: number) => fact("Idle", span(s) ?? "since just now"),
  lastUsed: (s: number) => fact("Last used", span(s) ? `${span(s)} ago` : "just now"),
  up: (s: number) => fact("Running", span(s) ?? "since just now"),
  kept: (s: number) => (span(s) ? fact("Kept", `${span(s)} more`) : null),
  agent: (h: string) => fact("Agent", h),
  session: (t: string) => fact("Session", t),
  state: (s: string) => fact("State", s),
  usedBy: (a: string) => fact("Used by", a),
  serves: (p: number[]) => fact("Serves", ports(p)),
  stays: (r: string) => fact("Stays", r),
  leftBy: (w: string) => fact("Left by", w),
  folder: (f: string) => fact("Folder", f),
  openTabs: (n: number) => fact("Open", count(n, "tab", "tabs")),
  onPorts: (p: number[]) => fact("On", ports(p)),
  branch: (b: string) => fact("Branch", b),
  files(changed: number, added: number) {
    const v: string[] = []
    if (changed > 0) v.push(`${changed} changed`)
    if (added > 0) v.push(`${added} new`)
    return fact("Files", v.join(", "))
  },
  notPushed: (n: number) => fact("Not pushed", count(n, "commit", "commits")),
  untouched: (s: number) => (span(s) ? fact("Untouched", span(s)) : fact("Changed", "just now")),
  kind: (k: string) => fact("Kind", k),
  lastActive: (s: number) => fact("Last active", span(s) ? `${span(s)} ago` : "just now"),
  recently: (tools: number, files: number) => fact("Recently", `${count(tools, "tool use", "tool uses")}, ${count(files, "file", "files")} edited in the last hour`),
  worktree: (n: string, link: string) => fact("Worktree", n, link),
  pull: (n: number, state: string, milestone: string) => fact("Pull request", [`#${n}`, state, milestone ? `milestone: ${milestone}` : ""].filter(Boolean).join(" · ")),
  server: (n: string, link: string) => fact("Server", n, link),
  cache: (n: string, bytes: number) => fact("Cache", `${n} · ${sizeText(bytes, true)}`),
  processes: (n: number, bytes: number) => fact("Processes", `${count(n, "process", "processes")} under it · ${sizeText(bytes, false)}`),
}
const facts = (list: (Fact | null)[]) => list.filter((f): f is Fact => !!f)

/** A fact's words as a sentence of their own: a capital first, and a period when no mark ends it. */
export function sentence(w: string | undefined | null) {
  const s = (w ?? "").trim()
  if (!s) return null
  const up = s[0]!.toUpperCase() + s.slice(1)
  return /[\p{L}\p{N}]$/u.test(up) ? up + "." : up
}

export interface Fate {
  kind: "asks" | "goes" | "stays"
  lead: string
  note: string | null
  from: Fact | null
  saysState: boolean
}

/** The story's one line, MMWindowRow fateFrom:. */
export function fateOf(r: Row): Fate | null {
  const stays = r.facts.find((f) => f.label === "Stays") ?? null
  const state = r.facts.find((f) => f.label === "State") ?? null
  let f: Fate
  if (r.needsYou) f = { kind: "asks", lead: "Asks you.", note: null, from: null, saysState: true }
  else if (r.inFix) f = { kind: "goes", lead: "Goes with Fix Everything.", note: null, from: null, saysState: false }
  else if (stays) f = { kind: "stays", lead: "Stays.", note: null, from: stays, saysState: false }
  else if (r.kind === "agent" && state) {
    const from = r.facts.find((x) => x.label === "Last active") ?? null
    f = { kind: "stays", lead: sentence(state.value)!, note: null, from, saysState: true }
  } else return null
  if (f.from) f.note = f.from.label === "Last active" ? sentence(`last active ${f.from.value}`) : sentence(f.from.value)
  return f
}

export function storyFacts(r: Row) {
  const f = fateOf(r)
  if (!f) return r.facts
  return r.facts.filter((x) => x !== f.from && !(f.saysState && x.label === "State"))
}

export const groupTitleOf: Record<Kind, string> = {
  server: "Servers",
  agent: "Agents",
  app: "Apps and helpers",
  helper: "Apps and helpers",
  tabs: "Apps and helpers",
  worktree: "Worktrees",
  cache: "Caches",
}

export function shownName(r: Row) {
  return r.kind === "tabs" ? `${count(14, "localhost tab", "localhost tabs")} in ${r.name}` : r.name
}

// ---------------------------------------------------------------- the made-up noise, MMWindowFixtureRows.m

function seedOf(s: string) {
  let h = 2166136261
  for (let i = 0; i < s.length; i++) h = Math.imul(h ^ s.charCodeAt(i), 16777619) >>> 0
  return h
}

function noise(st: { seed: number }) {
  st.seed = (Math.imul(st.seed, 1664525) + 1013904223) >>> 0
  return ((st.seed >>> 8) & 0xffff) / 65535 - 0.5
}

export function fixtureHour(now: number, key: string, shape: number) {
  const st = { seed: seedOf(key) }
  const v: number[] = []
  for (let i = 0; i < 60; i++) {
    const t = i / 59
    let f = 1
    if (shape === 1) f = i < 22 ? 0.72 : 1
    else if (shape === 2) f = 0.7 + 0.3 * t
    else if (shape === 3) f = 0.8 + 0.2 * Math.sin(t * Math.PI * 0.8 + 0.5)
    v.push(Math.max(0, now * (f + noise(st) * 0.012)))
  }
  v[59] = now
  return v
}

function row(kind: Kind, key: string, name: string, state: string | undefined, bytes: number, cpu: number): Row {
  return { key, kind, name, state: state || undefined, bytes, cpu, facts: [], inFix: false, needsYou: false, quiet: false }
}

// ---------------------------------------------------------------- the rows of the busy day

function servers(n: number) {
  // port, framework, megabytes, CPU in tenths or -1, state, project
  const t: [number, string, number, number, string, string][] = [
    [3001, "Next.js", 412, 6, "", "atlas"], [6006, "Storybook", 520, 3, "", "icons"],
    [3000, "Next.js", 412, -1, "", "studio"], [4000, "Phoenix", 260, -1, "kept", "lexicon"],
    [49210, "Claude Code", 306, -1, "", "scoring"], [1313, "Hugo", 60, -1, "idle", "handbook"],
    [4100, "Phoenix", 260, 5, "", "lexicon"], [3334, "Astro", 240, -1, "idle", "parity"],
    [4321, "Astro", 240, 4, "idle", "parity"], [4322, "Astro", 240, 2, "idle", "parity"],
    [9000, "Django", 210, -1, "", "uploader"], [5180, "Vite", 188, 4, "", "speed"],
    [5173, "Vite", 188, 4, "", "media"], [5174, "Vite", 188, 3, "", "search"],
    [5175, "Vite", 188, -1, "", "lane-c"], [8000, "FastAPI", 180, 2, "", "scoring"],
    [8080, "Go", 160, 1, "", "gateway"], [7007, "Rails", 140, -1, "", "billing"],
    [4200, "Angular", 136, -1, "", "console"], [5500, "Flask", 36, -1, "idle", "notes"],
  ]
  return t.slice(0, n).map(([port, fw, mb, cpu, state, project], i) => {
    const idle = state === "idle"
    const kept = state === "kept"
    const r = row("server", `server:${port}`, `:${port} ${fw}`, state, mb * MB, cpu < 0 ? -1 : cpu / 10)
    r.hour = fixtureHour(r.bytes, r.key, i % 4)
    r.inFix = idle
    r.quiet = idle
    if (fw === "Claude Code") {
      r.facts = facts([F.port(port), F.agent(fw), F.session("Score answers"), F.project(project), F.startedBy("Terminal"), F.lastUsed(180), F.up(2640)])
      return r
    }
    r.facts = facts([
      F.port(port),
      F.project(i % 5 === 4 ? `~/code/${project}-worktrees/review/apps/web` : project),
      F.runsIn(i % 3 ? "Ghostty, tab 2" : "Terminal"),
      F.startedBy(i % 4 === 3 ? "cmux · parent exited" : i % 2 ? "Claude Code" : "launchd"),
      idle ? F.idle(7800) : F.lastUsed(i % 6 ? 180 : 4),
      F.up(i % 2 ? 108000 : 9360),
      kept ? F.kept(4800) : null,
      kept ? F.stays("you asked to keep it") : null,
    ])
    return r
  })
}

function agents(n: number, asking: number) {
  const t: [string, number, number, string][] = [
    ["Import the glossary", 695, -1, "glossary"], ["Score answers", 306, -1, "scoring"], ["Match studio views", 431, -1, "studio"],
    ["Sort lane C by due", 763, 13, "lane-c"], ["Write lane C fixtures now", 760, 140, "lane-c"], ["Tune the ranking", 628, 3, "ranking"],
    ["Rebuild the search", 625, 22, "search"], ["Check bundle sizes", 622, -1, "budget"], ["Speed up the base", 622, 10, "speed"],
    ["Fix the auth redirect", 580, -1, "atlas"], ["Split the upload form", 540, 8, "uploader"], ["Review the schema diff", 512, -1, "schema"],
    ["Trim the icon set", 470, 2, "icons"], ["Port the date helpers", 455, -1, "lexicon"], ["Draft the release notes", 390, -1, "handbook"],
    ["Audit the perf budget", 372, 4, "budget"],
  ]
  const rows = t.slice(0, n).map(([name, mb, cpu, project], i) => {
    const asks = i < asking
    const idle = !asks && cpu < 0
    const harness = i % 3 === 2 ? "Codex" : "Claude Code"
    const r = row("agent", `agent:${i}`, name, asks ? "asks" : idle ? "idle" : "working", mb * MB, cpu < 0 ? -1 : cpu / 10)
    r.needsYou = asks
    r.quiet = idle
    r.hour = fixtureHour(r.bytes, r.key, (i + 1) % 4)
    r.facts = facts([F.agent(harness), F.project(project), i === 1 ? F.serves([49210]) : null, F.state(asks ? "waits on you" : idle ? "idle" : "working")])
    return r
  })
  // From the fixture's "agents" day, MMWindowFixtureAgentStories: one agent whose story holds every fact,
  // and one, Codex, whose holds almost none.
  const lane = rows[3]
  if (lane) {
    lane.goTo = "cmux"
    lane.facts = facts([
      F.agent("Claude Code"), F.project("~/code/barkbot-worktrees/lane-c"), F.branch("lane-c"), F.up(2 * 3600 + 36 * 60), F.lastActive(5),
      F.recently(42, 6), F.runsIn("cmux, barkbot, lane C"), F.worktree("barkbot · lane-c", "worktree:lane-c"), F.pull(142, "open", "Phase 6"),
      F.serves([49211]), F.server(":5175 Vite", "server:5175"), F.cache("Claude Code scratch", 112 * DMB), F.processes(14, 820 * MB), F.state("working"),
    ])
  }
  if (rows[2]) rows[2].facts = facts([F.agent("Codex"), F.state("idle")])
  return rows
}

function apps(n: number) {
  // name, bundle id or "" for a helper, megabytes, CPU in tenths or -1, state, why it stays or ""
  const t: [string, string, number, number, string, string][] = [
    ["Safari", "com.apple.Safari", 4915, 19, "kept", "it is on the keep list"],
    ["Terminal", "com.apple.Terminal", 4300, 21, "kept", "in use"],
    ["Xcode", "com.apple.dt.Xcode", 2765, 9, "kept", "it is on the keep list"],
    ["Chrome", "tabs", 1434, -1, "will close", ""],
    ["Simulator", "com.apple.iphonesimulator", 1126, 6, "", ""],
    ["language-server", "", 905, 11, "left behind", ""],
    ["chrome-headless", "", 640, 4, "left behind", ""],
    ["Music", "com.apple.Music", 578, 1, "will close", ""],
    ["Mail", "com.apple.mail", 420, -1, "kept", "it is on the keep list"],
    ["esbuild", "", 380, 4, "left behind", ""],
    ["Notes", "com.apple.Notes", 310, -1, "", ""],
    ["Preview", "com.apple.Preview", 280, -1, "", ""],
    ["tsserver", "", 210, 2, "left behind", ""],
    ["Calendar", "com.apple.iCal", 190, -1, "", ""],
    ["fsevents-watcher", "", 120, -1, "left behind", ""],
  ]
  return t.slice(0, n).map(([name, id, mb, cpu, state, why], i) => {
    const tabs = id === "tabs"
    const helper = id === ""
    const r = row(tabs ? "tabs" : helper ? "helper" : "app", `app:${i}`, name, state, mb * MB, cpu < 0 ? -1 : cpu / 10)
    r.inFix = state === "will close"
    r.quiet = helper || tabs || (r.cpu >= 0 && r.cpu < 0.5)
    if (helper) r.facts = facts([F.leftBy("fix-auth-redirect"), F.folder("~/code/atlas-worktrees/fix-auth-redirect")])
    else if (tabs) r.facts = facts([F.openTabs(14), F.onPorts([3001, 4321]), F.leftBy("fix-auth-redirect")])
    else r.facts = facts([i < 2 ? F.usedBy("Claude Code") : null, i < 2 ? F.serves([3000, 3001, 6006]) : null, F.stays(why)])
    return r
  })
}

// The made-up now that every last work is counted back from, so the demo is the same on every run.
const NOW = 1800000000

function worktrees(n: number) {
  // branch, state, megabytes of disk, in Fix Everything, project, main checkout, seconds since the last work
  const t: [string, string, number, boolean, string, boolean, number][] = [
    ["dogfood", "changed", 3144, false, "minmacs", false, 40], ["fix-auth-redirect", "merged", 1905, true, "atlas", false, 6 * 86400],
    ["main", "kept", 1884, false, "atlas", true, 50 * 60], ["media-scope", "changed", 1393, false, "minmacs", false, 12 * 60],
    ["speed-3-base", "changed", 1331, false, "barkbot", false, 2 * 3600], ["bundle-split", "merged", 1126, true, "studio", false, 11 * 86400],
    ["sweep-403", "", 1085, false, "gateway", false, 3 * 86400], ["judge-scoring", "changed", 990, false, "barkbot", false, 25 * 60],
    ["fieldsets", "merged", 900, true, "studio", false, 14 * 86400], ["search-index", "changed", 850, false, "atlas", false, 3 * 3600],
    ["perf-budget", "changed", 710, false, "minmacs", false, 5 * 3600], ["uploader-v2", "", 690, false, "gateway", false, 4 * 86400],
    ["lane-c", "changed", 650, false, "barkbot", false, 86400], ["icons-v1", "merged", 590, true, "studio", false, 20 * 86400],
    ["glossary-import", "changed", 490, false, "atlas", false, 7 * 3600], ["schema-diff", "changed", 410, false, "gateway", false, 9 * 3600],
  ]
  const rows = t.slice(0, n).map(([branch, state, mb, inFix, project, main, ago], i) => {
    const changed = state === "changed"
    const r = row("worktree", main ? `worktree:${project}` : `worktree:${branch}`, main ? project : `${project} · ${branch}`, state, mb * DMB, -1)
    r.project = project
    r.nameInProject = main ? "main checkout" : branch
    r.workedAt = NOW - ago
    r.inFix = inFix
    r.quiet = !changed
    const folder = main ? `~/code/${project}` : `~/code/${project}-worktrees/${branch}`
    r.facts = facts([
      F.branch(branch), changed ? F.files(i % 2 ? 3 : 2, i % 2 ? 1 : 0) : null, changed ? F.notPushed(2) : null,
      F.untouched(ago), F.folder(folder),
      state === "kept" ? F.stays(main ? "it is the repo's main checkout" : "you asked to keep it") : null,
    ])
    return r
  })
  // As the feed orders them, MMWindowByProject: by project, the most active first.
  const all = rows.slice().sort((a, b) => (b.workedAt ?? 0) - (a.workedAt ?? 0) || b.bytes - a.bytes)
  const order: string[] = []
  for (const r of all) if (!order.includes(r.project!)) order.push(r.project!)
  return order.flatMap((p) => all.filter((r) => r.project === p))
}

function caches(n: number) {
  const t: [string, string, number, string, string, string][] = [
    ["DerivedData", "", 14541, "Xcode build output", "atlas", ""],
    ["npm cache", "kept", 6246, "Package cache", "", "its own tool cleans it, on your press"],
    ["Docker build cache", "in use", 4300, "Build cache", "gateway", "a running process has a file open in it"],
    ["Playwright browsers", "in use", 3380, "Test browsers", "studio", "the newest set is in use"],
    ["Simulators", "kept", 800, "Simulator data", "", "root owns it, so MinMacs only reports it"],
  ]
  return t.slice(0, n).map(([name, state, mb, kind, project, why], i) => {
    const r = row("cache", `cache:${i}`, name, state, mb * DMB, -1)
    r.inFix = i === 0
    r.quiet = state !== "in use"
    r.facts = facts([
      F.kind(kind), project ? F.owner(project) : null, F.lastUsed(86400 * (2 + i * 5)),
      F.folder(i === 0 ? "~/Library/Developer/Xcode/DerivedData" : `~/Library/Caches/${name.toLowerCase()}`), F.stays(why),
    ])
    return r
  })
}

function bySize(rows: Row[]) {
  return rows.slice().sort((a, b) => b.bytes - a.bytes)
}

// ---------------------------------------------------------------- the strip, MMWindowFixture.m Hour() and MMWindowFixtureWeek.m

function stripHour(side: Side, from: number, to: number, title: string) {
  const st = { seed: seedOf(title) }
  const v: number[] = []
  for (let i = 0; i < 60; i++) {
    const t = i / 59
    const eased = side === "memory" ? t ** 0.55 : 1 - (1 - t) ** 2.4
    v.push(from + (to - from) * eased + noise(st) * Math.abs(to - from) * 0.07)
  }
  v[59] = to
  v[0] = from
  return v
}

const WEEK_HOURS = 168

function weekValues(disk: boolean, now: number) {
  let seed = disk ? 7 : 3
  const v: (number | null)[] = []
  for (let i = 0; i < WEEK_HOURS; i++) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0
    const n = ((seed >>> 8) & 0xffff) / 65535 - 0.5
    const left = (WEEK_HOURS - 1 - i) / 24
    const x = disk ? now + left * 4.0e9 + n * 0.3e9 : now * (0.82 + 0.22 * Math.sin((((i % 24) - 8) / 24) * 2 * Math.PI)) + n * 0.6 * GB
    v.push(Math.max(x, 0))
  }
  v[WEEK_HOURS - 1] = now
  return v
}

// ---------------------------------------------------------------- the log of a plain day, MMWindowFixtureLog.m

const FIX_SKIPS = "Skipped Claude Code in atlas: it asks you. Skipped Codex in notes-export: it asks you. It gave back 2.4 GB memory and 1.86 GB disk."

function hhmm(minute: number) {
  return `${String(Math.floor(minute / 60) % 24).padStart(2, "0")}:${String(minute % 60).padStart(2, "0")}`
}

function busyEntry(i: number, back: number, minute: number): LogEntry {
  const serversNamed = [":3000 Next.js atlas", ":5173 Vite site", ":4321 Astro docs", ":6006 Storybook design-system-components-and-the-tokens-they-read"]
  const trees = ["fix-auth-redirect", "notes-export", "menu-window-polish-after-the-first-look", "speed-3-base"]
  const server = serversNamed[Math.floor(i / 13) % serversNamed.length]!
  const tree = trees[Math.floor(i / 7) % trees.length]!
  const day = back === 0 ? "Today" : "Yesterday"
  const E = (sentence: string, who: string, tokens = 0, canUndo = false): LogEntry => ({ day, time: hhmm(minute), sentence, who, tokens, canUndo })
  switch (i % 15) {
    case 13: return { ...E("Fix Everything: 5 done, 2 skipped. 2 agents ask you.", "by you"), more: FIX_SKIPS }
    case 14: return { ...E(`Stopped ${server}.`, "on its own, Careful"), time: `${hhmm(minute)}, started again ${hhmm(minute + 5)}` }
    case 0: return E(`Stopped ${server}. Undo starts it again.`, "on its own, Careful", 0, true)
    case 1: return E("5 reviews acted on nothing.", "on its hourly round", 18240 + i * 3)
    case 2: return E("Review of servers: looked at 7, kept 6, 1 can go.", "on its hourly round", 4120 + i)
    case 3: return E(`Wrapped up ${tree} in 4 steps. Undo brings it all back.`, "by you, in Fix Everything", 0, true)
    case 4: return E("Stop idle servers changed from Careful to Eager.", "by you in the window")
    case 5: return E("Moved 3 leftovers in atlas to the Trash. Undo moves it back.", "by you", 0, true)
    case 6: return E(`Kept ${tree} for 7 d. No rule acts on it until then.`, "by you in a menu")
    case 7: return E("Quit Chat. Undo opens it again.", "on its own, Eager", 0, true)
    case 8: return E("Could not quit Preview. It did not quit. It may be asking to save.", "by you, in Fix Everything")
    case 9: return E(`Started again: ${server}.`, "from the command line")
    case 10: return E(`Looked into ${tree}.`, "with opus", 34180)
    case 11: return E("The model reviews ask changed from auto to opus.", "from the command line")
    default: return E(`Removed the worktree ${tree}. Undo brings it back.`, "on its own, Careful", 0, true)
  }
}

export function detailOf(e: LogEntry) {
  return [e.time, e.who, e.tokens > 0 ? `${grouped(e.tokens)} ${e.tokens === 1 ? "token" : "tokens"}` : ""].filter(Boolean).join(" · ")
}

// ---------------------------------------------------------------- Ask MinMacs, MMWindowFixtureAsk.m

export const ASK_TITLE = "Ask MinMacs"
export const ASK_BACK = "Back to the log"
export const ASK_CANNOT = "I can't answer that without the model yet."
const EXAMPLES = ["Why did you stop :4321 Astro?", "What would you clean now?", "What is :3001 Next.js?"]
const STOP_TARGET = "(?:(?:the )?(?:(?:astro|dev) )?server (?:on|at) )?(?::|port )4321(?: astro)?"
const STOP_CONTRAST = ",? (?:rather than|instead of) .+"
const OTHER_STOP_PORT = "(?::|port )[0-9]{1,5}"
const ACTIVE_STOP = new RegExp(
  `^why (?:did|would) (?:you|minmacs) stop ${STOP_TARGET}(?:${STOP_CONTRAST}| as opposed to stopping ${OTHER_STOP_PORT}|, and did you also stop ${OTHER_STOP_PORT})?[?!.]*$`,
)
const PASSIVE_STOP = new RegExp(
  `^why (?:was|is|got) ${STOP_TARGET} stopped(?:${STOP_CONTRAST}| when you stopped ${OTHER_STOP_PORT})?[?!.]*$`,
)

/** Tier 0 as the demo can play it: the fixture's answers, picked by the words asked. */
export function answerFor(q: string): Answer | { row: string } {
  const s = q.toLowerCase().trim().replace(/\s+/g, " ")
  if (ACTIVE_STOP.test(s) || PASSIVE_STOP.test(s)) {
    return {
      question: q,
      answer: "The log holds 2 actions on “4321”, newest first, each with its own reason.",
      entries: [
        { sentence: "Stopped :4321 Astro. Undo starts it again.", why: "Its reason: idle for 2 h 10 min, no agent above it. The review said: No requests in 2 hours and nothing in its project changed.", detail: "14:02 · on its own, Careful", row: "server:4321" },
        { sentence: "Stopped :4321 Astro, started again 09:12.", why: "The review said: Idle since last night; its port answered no requests.", detail: "Yesterday 08:40 · by you, in Fix Everything" },
      ],
    }
  }
  // Tier 0 falls back to ASK_CANNOT for indirect stop questions and cross-clause port mentions.
  const fallback = { question: q, answer: ASK_CANNOT, entries: [], examples: EXAMPLES }
  if (/\bwhy\b.*\bstop(?:ped|ping)?\b/.test(s)) return fallback
  // a port is the whole number asked: ":492100" is not ":49210"
  const what = s.match(/what is\s+:?(\d+)/)
  if (what) return { row: `server:${what[1]}` }
  if (/keep/.test(s)) {
    return {
      question: q,
      answer: "A keep means no rule acts on fix-auth-redirect for 7 days. Nothing changes until you press Keep for 7 days.",
      entries: [{ sentence: "fix-auth-redirect", row: "worktree:fix-auth-redirect" }],
      suggest: "Keep for 7 days",
    }
  }
  if (/undo/.test(s)) {
    return {
      question: q,
      answer: "The newest thing can still be taken back. Nothing changes until you press Undo.",
      entries: [{ sentence: "Stopped :3001 Next.js. Undo starts it again.", detail: "14:02 · on its own, Careful" }],
      suggest: "Undo",
    }
  }
  if (/clean|fix|plan/.test(s)) {
    return {
      question: q,
      answer: "Fix Everything would run 5 fixes and give back 3.16 GB memory and 19.1 GB disk. Nothing runs until you press it.",
      entries: [
        { sentence: "Wrap Up fix-auth-redirect.", detail: "+1.80 GB memory · +1.91 GB disk" },
        { sentence: "Move 1 leftover to the Trash.", detail: "+14.5 GB disk" },
        { sentence: "Stop 5 idle servers.", detail: "+816 MB memory" },
        { sentence: "Quit 1 app.", detail: "+578 MB memory" },
        { sentence: "Remove 3 merged worktrees.", detail: "+2.62 GB disk" },
        { sentence: "Clean npm cache.", why: "Skipped, since it waits for your own press." },
        { sentence: "Tune the ranking", why: "Skipped, since it asks you.", row: "agent:0" },
      ],
    }
  }
  // the Storybook answer needs :6006 asked as a whole number, and no other port beside it
  const ports = [...s.matchAll(/(?::|\bport )(\d+)/g)].map((m) => m[1])
  if (/(?<!\d)6006(?!\d)/.test(s) && ports.every((p) => p === "6006")) {
    return {
      question: q,
      answer: ":6006 Storybook has had no requests for 6 hours and no agent above it, so Fix Everything would stop it. If you still use it, keep it.",
      byline: "Answered by Claude · 1,240 tokens",
      demoNote: "demo: the fixture's answer, no call was made",
      entries: [{ sentence: ":6006 Storybook", row: "server:6006" }],
      suggest: "Keep for 4 hours",
    }
  }
  return fallback
}

// ---------------------------------------------------------------- Settings, MMWindowModel.m and MMWindowFixture.m Settings()

export const CARD_AWAKE = "Keep this Mac awake"
export const CARD_CLEANUP = "Clean up on its own"
export const CARD_MAC = "This Mac"
export const TRASH_LINE = "Removed things go to the Trash."

function switches(): Switch[] {
  // The busy day: servers and worktrees on Careful, caches on Eager, apps Off with one app ready for a press.
  return [
    { id: "awake", title: "Keep awake now", card: CARD_AWAKE, on: false, help: "Keeps the Mac from sleeping, as caffeinate does, until you turn it off." },
    { id: "agents", title: "While agents work", card: CARD_AWAKE, on: true, note: "Awake now for 2 agents", help: "Keeps the Mac awake while an agent works, and 10 min after." },
    { id: "lid", title: "Lid closed", card: CARD_AWAKE, on: true, note: "Working with the lid shut now.", help: "Keeps the Mac working with the lid shut, while something keeps it awake." },
    { id: "rule:servers", title: "Idle dev servers", card: CARD_CLEANUP, on: true, help: "After a review, stops a dev server quiet for 6 hours that no agent uses." },
    { id: "rule:apps", title: "Apps when memory is low", card: CARD_CLEANUP, on: false, note: "1 ready. It waits for your press.", help: "Quits only apps on your close list, and only while memory pressure or heat is high." },
    { id: "rule:worktrees", title: "Finished worktrees", card: CARD_CLEANUP, on: true, help: "After a review, removes a worktree that is merged or whose remote is gone, and quiet for 7 days." },
    { id: "rule:caches", title: "Build output and leftovers", card: CARD_CLEANUP, on: true, help: "After a review, cleans up caches too. A tool's own cleanup waits for your press." },
    { id: "login", title: "Open at login", card: CARD_MAC, on: true, help: "MinMacs starts when you sign in." },
    { id: "prs", title: "Pull requests", card: CARD_MAC, on: true, help: "When you point at a worktree, asks GitHub about its pull request through your own gh login." },
    { id: "askclaude", title: "Ask uses Claude", card: CARD_MAC, on: true, help: "When the rules can't answer a question in Ask MinMacs, asks Claude through your own claude login." },
  ]
}

// ---------------------------------------------------------------- the busy day

export function load(): Model {
  const memoryGroups: Group[] = [
    { key: "servers", title: "Servers", side: "memory", rows: bySize(servers(20)), byProject: false },
    { key: "agents", title: "Agents", side: "memory", rows: bySize(agents(16, 2)), byProject: false },
    { key: "apps", title: "Apps and helpers", side: "memory", rows: bySize(apps(15)), byProject: false },
  ]
  const diskGroups: Group[] = [
    { key: "worktrees", title: "Worktrees", side: "disk", rows: worktrees(16), byProject: true },
    { key: "caches", title: "Caches", side: "disk", rows: bySize(caches(5)), byProject: false },
  ]
  const memoryUsed = 42.4 * GB
  const diskFree = 182 * DGB
  // The fixes, titled as the feed titles them; the last one waits for its own press. Step words from MMFixStepText.
  const fixes: Fix[] = [
    { key: "wrapup:fix-auth-redirect", title: "Wrap Up fix-auth-redirect", memory: (412 + 1434) * MB, disk: 1905 * DMB, needsYou: false, step: "Wrapping up fix-auth-redirect" },
    { key: "trash:leftovers", title: "Move 1 leftover to the Trash", memory: 0, disk: 14541 * DMB, needsYou: false, step: "Moving DerivedData to the Trash" },
    { key: "stop:idle", title: "Stop 5 idle servers", memory: 816 * MB, disk: 0, needsYou: false, step: "Stopping :4321 Astro" },
    { key: "quit:apps", title: "Quit 1 app", memory: 578 * MB, disk: 0, needsYou: false, step: "Quitting Music" },
    { key: "remove:merged", title: "Remove 3 merged worktrees", memory: 0, disk: 2616 * DMB, needsYou: false, step: "Removing studio · bundle-split" },
    { key: "clean:npm", title: "Clean npm cache", memory: 0, disk: 6246 * DMB, needsYou: true, step: "" },
  ]
  const log: LogEntry[] = []
  for (let i = 0; i < 16; i++) log.push(busyEntry(i, Math.floor(i / 8), 18 * 60 - (i % 8) * 71))
  return {
    asks: "2 agents ask you",
    memoryGroups,
    diskGroups,
    memoryUsed,
    memoryTotal: 64 * GB,
    diskFree,
    diskTotal: 994 * DGB,
    memoryHour: stripHour("memory", 34.8 * GB, memoryUsed, "Memory in use"),
    diskHour: stripHour("disk", 188 * DGB, diskFree, "Disk free"),
    memoryWeek: weekValues(false, memoryUsed),
    diskWeek: weekValues(true, diskFree),
    fixes,
    log,
    switches: switches(),
  }
}

/** The end of a run, as the fixture's "done" day has it. */
export const END_NOTE = "Skipped 2 agents that ask you and 1 fix that needs your own press. Deleted 3, moved 2 to the Trash."
