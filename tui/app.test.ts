import { spawnSync } from "node:child_process"
import { equal, match, ok } from "node:assert/strict"
import { test } from "node:test"
import { createTestApp } from "tui"
import { keys, stage, view } from "./app.ts"
import { ASK_BACK, ASK_CANNOT, answerFor } from "./data.ts"

function demo(rows: number, state: Parameters<typeof stage>[0] = {}) {
  stage(state)
  return createTestApp({ columns: 120, rows, mouse: true, view, keys })
}

test("the log's Undo button responds to a click", () => {
  const app = demo(40)
  const undo = app.find("Careful  Undo")
  ok(undo)
  app.click(undo.x + "Careful  ".length, undo.y)
  ok(app.find("played in the demo"))
})

test("the fixture answer can be read and scrolled at the minimum size", () => {
  const app = demo(28, { ask: "why did you stop :4321" })
  const reason = app.find("Its reason: idle for")
  ok(reason)
  app.wheel(reason.x, reason.y, "down")
  ok(app.find("Stopped :4321 Astro, started again"))
  app.press("pageup")
  ok(app.find("Its reason: idle for"))
  app.click(reason.x, reason.y)
  ok(app.find("Its last hour"))
  app.press("escape")
  ok(app.find("Its reason: idle for"))
})

test("the stop history requires the fixture's port as the direct stop target", () => {
  for (const question of [
    "Why did you stop :4321?",
    "Why was port 4321 stopped?",
    "Why did you stop :4321 Astro?",
    "Why was :4321 stopped when you stopped :3001?",
    "Why did you stop the server on port 4321?",
    " Why  would MinMacs stop the Astro server at :4321? ",
    "Why is the dev server on port 4321 Astro stopped?",
    "Why did you stop :4321 rather than stop :3001?",
    "Why did you stop :4321 as opposed to stopping :3001?",
    "Why did you stop :4321, and did you also stop :3001?",
  ]) {
    const stopped = answerFor(question)
    ok("entries" in stopped)
    equal(stopped.entries.length, 2, question)
    equal(stopped.entries[0]?.row, "server:4321", question)
  }

  for (const question of [
    "Why did you stop :3001?",
    "With :4321 still up, why did you stop :3001?",
    "With :4321 still up, why did you stop the server on :3001?",
    "Why was :3001 stopped when you stopped :4321?",
    "Why did you stop the server after you stopped :4321?",
    "Why did you stop the server after 4321 seconds?",
    "Why did you stop the dev server rather than stop :4321?",
    "Why did you stop the dev server instead of stopping :4321?",
    "Why did you stop the dev server in preference to stopping :4321?",
    "Why did you stop the dev server given that :4321 was still running?",
    "Why did you stop the dev server — the one on port 4321?",
    "Why did you stop the dev server not the one on port 4321?",
    "Why did you stop the dev server or stop :4321?",
    "Why did you stop the dev server—did you also stop :4321?",
    "Why did you stop the dev server: did you also stop :4321?",
    "Why did you stop 4321?",
    "Why did you stop :43210?",
    "Why did you stop :4321's proxy?",
    "Why did you stop port 4321 traffic?",
    "Why was port 4321 stopped from shutting down?",
    "Why did you stop :4321 from restarting?",
    "Why did you stop the server?",
    "Why did you stop :3001 given that :6006 was still running?",
  ]) {
    const result = answerFor(question)
    ok("answer" in result)
    equal(result.answer, ASK_CANNOT, question)
    equal(result.entries.length, 0, question)
  }
})

test("an unknown port answer replaces the open row story", () => {
  const app = demo(28, { active: "server:4321" })
  ok(app.find("Its last hour"))
  app.press("a")
  app.type("What is :9999?")
  app.press("enter")
  ok(app.find("You asked “What is"))
  ok(app.find(":9999?”"))
  ok(app.find("I can't answer that without the model"))
  equal(app.find("Its last hour"), null)
})

test("the Ask field clips whole glyphs and places the cursor by column", () => {
  const app = demo(28)
  const field = app.find("Ask MinMacs")
  ok(field)
  const { x, y } = field
  app.press("a")
  app.input("\x1b[200~" + "界" + "中".repeat(15) + "👩‍💻e\u0301x" + "\x1b[201~")

  equal(app.cell(x, y).text, "中")
  equal(app.cell(x + 1, y).text, "")
  equal(app.cell(x + 30, y).text, "👩‍💻")
  equal(app.cell(x + 31, y).text, "")
  equal(app.cell(x + 32, y).text, "e\u0301")
  equal(app.cell(x + 33, y).text, "x")
  equal(app.cell(x + 34, y).text, " ")
  equal(app.cell(x + 34, y).bg, "#ededed")
  equal(app.cell(x + 37, y).text, "▌")
})

test("Backspace removes whole graphemes from the Ask field", () => {
  const app = demo(28)
  const field = app.find("Ask MinMacs")
  ok(field)
  const { x, y } = field
  app.press("a")
  app.input("\x1b[200~x👩‍💻e\u0301\x1b[201~")
  equal(app.cell(x + 3, y).text, "e\u0301")
  equal(app.cell(x + 4, y).bg, "#ededed")

  app.press("backspace")
  equal(app.cell(x + 1, y).text, "👩‍💻")
  equal(app.cell(x + 3, y).text, " ")
  equal(app.cell(x + 3, y).bg, "#ededed")

  app.press("backspace")
  equal(app.cell(x, y).text, "x")
  equal(app.cell(x + 1, y).text, " ")
  equal(app.cell(x + 1, y).bg, "#ededed")
  app.press("enter")
  ok(app.find("You asked “x”"))
})

test("the question echo wraps and truncates by column", () => {
  const app = demo(28)
  app.press("a")
  app.input("\x1b[200~" + "中👩‍💻e\u0301 " + "界".repeat(50) + "\x1b[201~")
  app.press("enter")

  const echo = app.find("You asked “")
  ok(echo)
  const { x, y } = echo
  equal(app.cell(x + 11, y).text, "中")
  equal(app.cell(x + 12, y).text, "")
  equal(app.cell(x + 13, y).text, "👩‍💻")
  equal(app.cell(x + 14, y).text, "")
  equal(app.cell(x + 15, y).text, "e\u0301")
  const back = app.find(ASK_BACK)
  ok(back)
  equal(back.y, y)
  equal(app.cell(back.x - 1, y).text, " ")
  equal(app.cell(x + 16, y + 1).text, "界")
  equal(app.cell(x + 17, y + 1).text, "")
  equal(app.cell(x + 21, y + 1).text, "”")
  equal(app.cell(back.x - 1, y + 1).text, " ")
  equal(app.cell(81, y + 1).text, "│")
})

test("a long pasted question keeps its answer in the middle panel", () => {
  const app = demo(28)
  app.press("a")
  app.input("\x1b[200~" + "extra words ".repeat(90) + "\nwhat would you clean now\x1b[201~")
  app.press("enter")
  ok(app.find("Fix Everything would run 5 fixes"))
  ok(app.find("Ask MinMacs"))
  match(app.screen().at(-1)!, /q quit/)
})

test("a question typed with repeated spaces is normalized at the minimum size", () => {
  const app = demo(28)
  app.press("a")
  app.type("a" + " ".repeat(80) + "b")
  app.press("enter")
  ok(app.find("You asked “a b”"))
  ok(app.find("I can't answer that without"))
})

test("the wrapped fixture note leaves the middle border intact at the minimum size", () => {
  const app = demo(28, { ask: "is 6006 still needed" })
  const note = app.find("demo: the fixture's answer")
  ok(note)
  equal(app.cell(81, note.y).text, "│")
  equal(app.cell(81, note.y + 1).text, "│")
  equal(app.screen()[note.y + 1]?.slice(note.x, note.x + 4), "made")
})

test("Ask answers only for the port asked, as a whole number", () => {
  // :6006's answer needs :6006 itself, and no other port beside it
  for (const question of ["Is :3001 still needed?", "Is port 3001 still needed?", "Is :60061 still needed?", "Is :16006 still needed?", "Is it still needed?", "Is :6006 still needed, or :3001?"]) {
    const result = answerFor(question)
    ok("answer" in result, question)
    equal(result.answer, ASK_CANNOT, question)
    equal(result.entries.length, 0, question)
  }
  for (const question of ["Is :6006 still needed?", "is 6006 still needed", "Is port 6006 still needed?", "Do I still need :6006 Storybook?"]) {
    const result = answerFor(question)
    ok("answer" in result, question)
    equal(result.entries[0]?.row, "server:6006", question)
  }
  // a story opens for the whole port asked, never for its first five digits
  for (const [question, row] of [["What is :49210?", "server:49210"], ["What is :492100?", "server:492100"], ["What is 3001", "server:3001"], ["what is :30011?", "server:30011"]]) {
    const result = answerFor(question!)
    ok("row" in result, question)
    equal(result.row, row, question)
  }
})

test("Ask about another server shows neither the Storybook answer nor the wrong story", () => {
  const app = demo(28)
  app.press("a")
  app.type("Is :3001 still needed?")
  app.press("enter")
  ok(app.find("I can't answer that without the model"))
  equal(app.find("Keep for 4 hours"), null)
  equal(app.find("no requests for 6 hours"), null)

  app.press("a")
  app.type("What is :492100?")
  app.press("enter")
  ok(app.find("I can't answer that without the model"))
  equal(app.find("Its last hour"), null)
})

test("the wheel scrolls a group past its active row, and a key brings the row back", () => {
  const app = demo(28)
  const row = app.find(":6006 Storybook")
  ok(row)
  const inList = () => app.screen().some((line) => line.slice(row.x, row.x + 15) === ":6006 Storybook")
  match(app.screen()[row.y - 1]!, /Servers {2}20 {8}16 more below/)
  app.click(row.x, row.y)
  ok(app.find("Its last hour"))
  for (let i = 0; i < 3; i++) app.wheel(row.x, row.y, "down")
  // still the active row, its story open, but its group moved past it
  match(app.screen()[row.y - 1]!, /13 more below/)
  equal(inList(), false)
  ok(app.find("Its last hour"))
  app.wheel(row.x, row.y, "up")
  match(app.screen()[row.y - 1]!, /14 more below/)
  // a key move brings the active row back into view
  app.press("down")
  ok(app.find(":3001 Next.js"))
  match(app.screen()[row.y - 1]!, /Servers {2}20 {8}1[56] more below/)
  app.press("up")
  ok(inList())
})

test("without a terminal the demo says so and exits, drawing nothing", () => {
  // `node minmacs.ts </dev/null >demo.log`: no keys can come and no frame can show
  const run = spawnSync(process.execPath, ["minmacs.ts"], { cwd: import.meta.dirname, stdio: ["ignore", "pipe", "pipe"], encoding: "utf8", timeout: 10_000 })
  equal(run.signal, null, "it ended on its own, not by the timeout")
  equal(run.status, 2)
  equal(run.stdout, "")
  match(run.stderr, /^minmacs: this demo needs an interactive terminal, and stdin and stdout are not a terminal\./)
})
