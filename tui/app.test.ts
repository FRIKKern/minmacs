import { equal, match, ok } from "node:assert/strict"
import { test } from "node:test"
import { createTestApp } from "tui"
import { keys, stage, view } from "./app.ts"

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
  const app = demo(28, { ask: "why did you stop 4321" })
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
