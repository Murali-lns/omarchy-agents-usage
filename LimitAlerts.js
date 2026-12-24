// Which limits deserve the bar's attention. Pure, with `now` in epoch
// milliseconds passed in, so node can test it (test_limit_alerts.mjs).

var THRESHOLD = 0.9

// A window whose reset time has passed describes an allowance that no longer
// exists: its percentage must neither warn nor be read as current.
function expired(window, now) {
  if (!window || !window.resetAt) return false
  var ms = new Date(window.resetAt).getTime()
  return isFinite(ms) && ms <= now
}

// The fullest window still in force, since that is what stops the next prompt.
function binding(windows, now) {
  var best = null
  ;(windows || []).forEach(function(w) {
    if (!w || !(w.percent >= 0) || expired(w, now)) return
    if (!best || w.percent > best.percent) best = w
  })
  return best
}

function balanceLow(balance) {
  return !!balance && balance.funded > 0 && balance.remaining / balance.funded <= 1 - THRESHOLD + 1e-9
}

// entries: [{ name, windows, balance, credit }], one per enabled provider.
// Returns one line per provider in trouble, in tab order.
function alerts(entries, now) {
  var out = []
  ;(entries || []).forEach(function(entry) {
    var w = binding(entry.windows, now)
    if (w && w.percent >= THRESHOLD) out.push(entry.name + ": " + w.title + " " + Math.round(w.percent * 100) + "% used")
    else if (balanceLow(entry.balance)) out.push(entry.name + ": " + entry.credit + " credit left")
  })
  return out
}

if (typeof module !== "undefined")
  module.exports = { expired: expired, binding: binding, balanceLow: balanceLow, alerts: alerts }
