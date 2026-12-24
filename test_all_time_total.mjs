// Runs the panel's own All Time functions, lifted out of Panel.qml.
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"

const panel = readFileSync(new URL("./Panel.qml", import.meta.url), "utf8")
const names = ["safeTokenNumber", "tokenParts", "validModelPeriod", "modelPeriodValues", "allTimeTokenTotal"]
const bodies = names.map((name) => {
  const start = panel.indexOf(`  function ${name}(`)
  assert.notEqual(start, -1, `${name} is missing from Panel.qml`)
  return panel.slice(start, panel.indexOf("\n  }\n", start) + 4)
})
const periods = [...panel.matchAll(/\{ id: "(today|7d|month|all)"/g)].map((match) => ({ id: match[1] }))
const allTime = new Function("root", `var modelPeriods = root.modelPeriods\n${bodies.join("\n")}
  Object.assign(root, { ${names.join(", ")} }); return allTimeTokenTotal`)({ modelPeriods: periods })

const opus = { inputTokens: 10, outputTokens: 5, cacheReadInputTokens: 80, cacheCreationInputTokens: 5 }

test("a record with only per-model totals is added up instead of showing 0", () => {
  assert.equal(allTime({ modelUsage: { opus, haiku: { inputTokens: 7, outputTokens: 3 } } }), 110)
  assert.equal(allTime({ totalTokens: 0, modelUsageByPeriod: { all: { opus, haiku: 25 } } }), 125)
})

test("a published total always wins", () => {
  assert.equal(allTime({ totalTokens: 900, modelUsage: { opus } }), 900)
  assert.equal(allTime({ tokens: 700, modelUsage: { opus } }), 700)
})

test("the daily window is never used to guess a total", () => {
  assert.equal(allTime({ recentDays: [{ date: "2026-12-24", messageCount: 500 }], modelUsageByPeriod: { "7d": { opus } } }), 0)
  assert.equal(allTime(null), 0)
})
