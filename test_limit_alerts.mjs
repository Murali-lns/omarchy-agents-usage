// Unit tests for the bar's limit warnings, run from the plugin folder:
//   node test_limit_alerts.mjs
import assert from "node:assert/strict"
import { createRequire } from "node:module"
import { test } from "node:test"

const require = createRequire(import.meta.url)
const Limits = require("./LimitAlerts.js")

const NOW = Date.parse("2026-12-24T16:00:00Z")
const later = "2026-12-24T19:00:00Z", earlier = "2026-12-24T15:00:00Z"
const session = (percent, resetAt = later) => ({ title: "Session", percent, resetAt })

test("every provider can warn, not only the tab that is open", () => {
  const entries = [{ name: "Hermes", windows: [] }, { name: "Claude", windows: [session(0.93)] }]
  assert.deepEqual(Limits.alerts(entries, NOW), ["Claude: Session 93% used"])
})

test("a window that has already reset never warns", () => {
  assert.deepEqual(Limits.alerts([{ name: "Claude", windows: [session(0.99, earlier)] }], NOW), [])
  assert.equal(Limits.expired(session(0.99, earlier), NOW), true)
  assert.equal(Limits.expired(session(0.99, ""), NOW), false)
})

test("the fullest window in force is the one named", () => {
  const windows = [session(0.99, earlier), { title: "Weekly", percent: 0.95, resetAt: later }, session(0.91)]
  assert.deepEqual(Limits.alerts([{ name: "Claude", windows }], NOW), ["Claude: Weekly 95% used"])
})

test("just under the threshold and unknown percentages stay quiet", () => {
  assert.deepEqual(Limits.alerts([{ name: "A", windows: [session(0.89)] }, { name: "B", windows: [session(-1)] }], NOW), [])
})

test("the last tenth of prepaid credit warns, an unfunded balance does not", () => {
  const low = { name: "Fireworks", windows: [], balance: { funded: 50, remaining: 5 }, credit: "$5.00" }
  assert.deepEqual(Limits.alerts([low], NOW), ["Fireworks: $5.00 credit left"])
  assert.deepEqual(Limits.alerts([{ ...low, balance: { funded: 0, remaining: 0 } }], NOW), [])
})
