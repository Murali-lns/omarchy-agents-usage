import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "LimitAlerts.js" as LimitAlerts

Panel {
  id: root
  moduleName: "io.github.murali-lns.agents-usage"
  ipcTarget: "io.github.murali-lns.agents-usage"
  manageIpc: false

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  // Some themes map "urgent" to a cream or grey that reads as normal text, so
  // a nearly full limit would look like any other. Those get a plain red.
  readonly property color themeUrgent: bar ? bar.urgent : Color.urgent
  readonly property color urgent: themeUrgent.hslSaturation > 0.25
    && (themeUrgent.hslHue < 0.09 || themeUrgent.hslHue > 0.9) && themeUrgent.hslLightness < 0.85
    ? themeUrgent : "#e5645a"
  readonly property color dim: root.alpha(foreground, 0.70)
  readonly property color surface: Color.popups.background
  readonly property color track: Style.selectedFillFor(foreground, Color.accent)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var providers: usage.enabledProviders
  // The selection follows the provider, not the slot it happens to sit in: a
  // provider whose first scan lands while the panel is open would otherwise
  // shift the list underneath you and swap out what you were reading.
  property string selectedProviderId: ""
  readonly property int providerIndex: {
    for (var i = 0; i < providers.length; i++)
      if (providers[i].providerId === selectedProviderId) return i
    return 0
  }
  readonly property var provider: providers.length > 0 ? providers[providerIndex] : null

  // Hermes subscription-route selection and state
  property string selectedHermesRouteId: "all"
  // Folded, the filter is one line naming the current choice.
  property bool hermesRoutesOpen: false
  property bool localModelsOpen: false
  readonly property var hermesRoutes: (root.provider && root.provider.providerId === "hermes" && Array.isArray(root.provider.routes))
    ? root.provider.routes
    : []
  readonly property var availableHermesRoutes: {
    var out = []
    for (var i = 0; i < hermesRoutes.length; i++) {
      if (hermesRoutes[i] && hermesRoutes[i].id !== "all" && !hermesRoutes[i].isAll)
        out.push(hermesRoutes[i])
    }
    return out
  }
  readonly property bool showHermesRouteBar: !!root.provider
    && root.provider.providerId === "hermes"
    && availableHermesRoutes.length > 0
  readonly property var selectedHermesRoute: {
    if (!root.provider || root.provider.providerId !== "hermes" || hermesRoutes.length === 0)
      return null
    for (var i = 0; i < hermesRoutes.length; i++) {
      if (hermesRoutes[i] && hermesRoutes[i].id === root.selectedHermesRouteId)
        return hermesRoutes[i]
    }
    return hermesRoutes[0]
  }
  readonly property var activeHermesSource: (root.provider && root.provider.providerId === "hermes" && root.selectedHermesRoute)
    ? root.selectedHermesRoute
    : root.provider

  // Default to Today so the first view matches the existing today counters;
  // older records fall back to todayTokensByModel and All time to modelUsage.
  readonly property var modelPeriods: [
    { id: "today", label: "Today" },
    { id: "7d", label: "7 days" },
    { id: "month", label: "1 month" },
    { id: "all", label: "All time" }
  ]
  property string selectedModelPeriodId: "today"

  property bool cursorActive: false

  // ---------------------------------------------------------------- settings
  //
  // The settings view edits this widget's inline shell.json entry through the
  // shell's own settings API (bar.shell.updateEntryInline), so values persist
  // exactly like CLI-set ones and survive plugin updates. Writes are echoed
  // locally for the same tick the click happens; the echo drops away once the
  // injected settings catch up.

  property bool settingsView: false
  property var settingsOverride: ({})

  readonly property var effectiveSettings: {
    var base = {}
    var source = root.settings && typeof root.settings === "object" ? root.settings : ({})
    for (var key in source) base[key] = source[key]
    var overrides = root.settingsOverride
    for (var overrideKey in overrides) base[overrideKey] = overrides[overrideKey]
    return base
  }

  onSettingsChanged: root.reconcileSettingsOverride()

  function settingValue(name, fallback) {
    var value = root.effectiveSettings ? root.effectiveSettings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function reconcileSettingsOverride() {
    var overrides = root.settingsOverride
    if (!overrides) return
    var next = {}
    var changed = false
    for (var key in overrides) {
      var current = root.settings ? root.settings[key] : undefined
      if (JSON.stringify(current) === JSON.stringify(overrides[key])) { changed = true; continue }
      next[key] = overrides[key]
    }
    if (changed) root.settingsOverride = next
  }

  function persistSettings(changes) {
    var base = {}
    if (root.settings && typeof root.settings === "object") {
      for (var key in root.settings) base[key] = root.settings[key]
    }
    for (var changeKey in changes) base[changeKey] = changes[changeKey]
    var overrides = {}
    for (var overrideKey in root.settingsOverride) overrides[overrideKey] = root.settingsOverride[overrideKey]
    for (var echoedKey in changes) overrides[echoedKey] = changes[echoedKey]
    root.settingsOverride = overrides
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, base)
    } else {
      console.warn("agents/settings", "widget settings API unavailable; change is session-only")
    }
  }

  // The harness list mixes the built-in five with anything else that has a
  // record or an explicit setting, so a toggled-off harness can always be
  // found and switched back on.
  readonly property var harnessIds: {
    var rev = usage.dataRevision
    var builtInIds = ["claude", "claude-hermes", "codex", "fireworks", "hermes", "grok", "opencode-go"]
    var candidates = builtInIds.slice()
    var configured = root.settings && root.settings.providers ? root.settings.providers : ({})
    for (var configuredId in configured) candidates.push(configuredId)
    var records = usage.knownProviderIds || []
    for (var i = 0; i < records.length; i++) candidates.push(records[i])
    var out = []
    for (var c = 0; c < candidates.length; c++) {
      var key = String(candidates[c] || "").trim()
      if (key !== "" && out.indexOf(key) === -1 && !usage.isRetiredProviderId(key)) out.push(key)
    }
    // The plugin's own harnesses keep their place up top; the many stock ones
    // Omarchy can collect follow alphabetically so a name is easy to find.
    var builtIns = out.slice(0, builtInIds.length)
    var rest = out.slice(builtInIds.length).sort(function(a, b) {
      return usage.friendlyProviderDisplayName(a).localeCompare(usage.friendlyProviderDisplayName(b))
    })
    return builtIns.concat(rest)
  }

  property string harnessQuery: ""

  readonly property var visibleHarnessIds: {
    var query = root.harnessQuery.trim().toLowerCase()
    if (query === "") return root.harnessIds
    return root.harnessIds.filter(function(id) {
      return String(id).toLowerCase().indexOf(query) !== -1
        || usage.friendlyProviderDisplayName(id).toLowerCase().indexOf(query) !== -1
    })
  }

  function harnessEnabled(id) {
    var providers = root.effectiveSettings && root.effectiveSettings.providers ? root.effectiveSettings.providers : ({})
    var entry = providers[String(id)]
    if ((usage.optInProviderIds || []).indexOf(String(id)) !== -1) return !!entry && entry.enabled === true
    return !entry || entry.enabled !== false
  }

  function setHarnessEnabled(id, enabled) {
    var providers = root.effectiveSettings && root.effectiveSettings.providers ? root.effectiveSettings.providers : ({})
    var next = {}
    for (var key in providers) next[key] = providers[key]
    var entry = next[String(id)] && typeof next[String(id)] === "object" ? next[String(id)] : ({})
    var updated = {}
    for (var entryKey in entry) updated[entryKey] = entry[entryKey]
    updated.enabled = enabled === true
    next[String(id)] = updated
    root.persistSettings({ providers: next })
  }

  readonly property string defaultProviderId: String(root.settingValue("defaultProvider", ""))

  function setDefaultProvider(id) {
    root.persistSettings({ defaultProvider: String(id || "") })
  }

  // Every open lands on the configured default provider when it is present;
  // otherwise the previous selection (or the first tab) stays.
  function applyDefaultProvider() {
    var wanted = root.defaultProviderId
    if (wanted === "") return
    for (var i = 0; i < root.providers.length; i++) {
      if (root.providers[i].providerId === wanted) {
        root.selectedProviderId = wanted
        root.selectedHermesRouteId = "all"
        return
      }
    }
  }

  // Countdowns and "updated" read this instead of Date.now() so the
  // panel keeps telling the truth while it sits open.
  property double nowMs: Date.now()

  readonly property var limits: limitWindows(provider)
  readonly property var models: modelRows(provider)
  readonly property var balance: provider ? (provider.balance || null) : null
  // A prepaid account runs low the way a subscription window fills up: the
  // last 10% of the funded credits lights the same alarm.
  readonly property bool balanceAlarming: LimitAlerts.balanceLow(balance)
  // The bar speaks for every enabled provider, not only the tab last opened.
  readonly property var limitAlerts: LimitAlerts.alerts(providers.map(function(p) {
    return { name: p.providerName, windows: root.limitWindows(p), balance: p.balance || null,
             credit: p.balance ? root.formatMoney(p.balance.remaining, p.balance.currency) : "" }
  }), nowMs)
  readonly property bool alarming: limitAlerts.length > 0

  function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)) }
  function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  function selectProvider(index) {
    if (providers.length === 0) return
    var wrapped = ((index % providers.length) + providers.length) % providers.length
    selectedProviderId = providers[wrapped].providerId
    selectedHermesRouteId = "all"
    hermesRoutesOpen = false
  }

  function refreshNow() {
    usage.refreshAll(true)
  }

  function launchAgent() {
    if (root.bar) root.bar.run("omarchy-agent --pick")
    root.close()
  }

  // ---------------------------------------------------------------- limits
  //
  // Both providers report the same two shapes: a short rolling session window
  // and a long weekly one. Everything below normalizes them into one record so
  // the meters and the hero speak a single language.

  // Claude spells its windows out ("Session (5-hour)"), Codex abbreviates
  // them ("5h window", "30m window"). Both have to land on the same record.
  function windowIsLong(text) {
    return text.indexOf("week") >= 0 || text.indexOf("7-day") >= 0 || text.indexOf("seven") >= 0
      || text.indexOf("month") >= 0 || text.indexOf("30-day") >= 0
  }

  function windowSpanMs(label) {
    var text = String(label || "").toLowerCase()
    if (text.indexOf("month") >= 0 || text.indexOf("30-day") >= 0) return 30 * 24 * 3600 * 1000
    if (windowIsLong(text)) return 7 * 24 * 3600 * 1000
    var hours = text.match(/(\d+)\s*-?\s*h(?:our)?\b/)
    if (hours) return Number(hours[1]) * 3600 * 1000
    var minutes = text.match(/(\d+)\s*-?\s*m(?:in(?:ute)?s?)?\b/)
    if (minutes) return Number(minutes[1]) * 60 * 1000
    return 0
  }

  function windowTitle(label) {
    var text = String(label || "").toLowerCase()
    if (text.indexOf("month") >= 0 || text.indexOf("30-day") >= 0) return "Monthly"
    if (text.indexOf("week") >= 0 || text.indexOf("7-day") >= 0 || text.indexOf("seven") >= 0) return "Weekly"
    if (text.indexOf("session") >= 0 || text.indexOf("hour") >= 0 || text.indexOf("5h") >= 0 || windowSpanMs(label) > 0) return "Session"
    var plain = String(label || "").replace(/\s*\(.*\)\s*/, "").trim()
    return plain === "" ? "Limit" : plain
  }

  // A collector that already knows which window a limit belongs to says so,
  // and that beats reading it back out of the label: a model-scoped limit is
  // titled after its model, and a name like "Opus 5 (1M context)" would parse
  // as a one-minute window.
  function limitWindow(raw) {
    if (!raw || typeof raw !== "object") return null
    var label = String(raw.label || "")
    var title = String(raw.title || "")
    var percent = Number(raw.percent)
    var used = raw.used !== undefined && raw.used !== null ? Number(raw.used) : undefined
    var limit = raw.limit !== undefined && raw.limit !== null ? Number(raw.limit) : undefined
    var remaining = raw.remaining !== undefined && raw.remaining !== null ? Number(raw.remaining) : undefined
    if (used !== undefined && !isFinite(used)) used = undefined
    if (limit !== undefined && !isFinite(limit)) limit = undefined
    if (remaining !== undefined && !isFinite(remaining)) remaining = undefined
    if (!isFinite(percent) || percent < 0) {
      if (used !== undefined && limit !== undefined && limit > 0) {
        percent = clamp(used / limit, 0, 1)
      } else {
        percent = -1
      }
    } else {
      percent = clamp(percent, 0, 1)
    }
    return {
      title: title !== "" ? title : windowTitle(label),
      percent: percent,
      resetAt: String(raw.resetsAt || raw.resetAt || ""),
      used: used,
      limit: limit,
      remaining: remaining,
      source: String(raw.source || ""),
      status: String(raw.status || "")
    }
  }

  function limitWindows(p) {
    if (!p) return []
    var out = []
    var list = p.limits || []
    for (var i = 0; i < list.length; i++) {
      var entry = limitWindow(list[i])
      if (entry && (entry.percent >= 0 || entry.used !== undefined || entry.remaining !== undefined)) {
        out.push(entry)
      }
    }
    return out
  }

  function resetMsFor(w) {
    if (!w || w.resetAt === "") return -1
    var ms = new Date(w.resetAt).getTime()
    return isFinite(ms) ? ms - root.nowMs : -1
  }

  function formatDuration(ms) {
    if (!(ms > 0)) return "now"
    var minutes = Math.floor(ms / 60000)
    var hours = Math.floor(minutes / 60)
    var days = Math.floor(hours / 24)
    if (days > 0) return days + "d " + (hours % 24) + "h"
    if (hours > 0) return hours + "h " + (minutes % 60) + "m"
    return Math.max(1, minutes) + "m"
  }

  // ---------------------------------------------------------------- balance
  //
  // Prepaid agents report a credit ledger instead of rate-limit windows: the
  // record's balance object carries remaining, funded, and spent amounts.

  function currencyPrefix(currency) {
    var code = String(currency || "USD").toUpperCase()
    if (code === "USD") return "$"
    if (code === "EUR") return "€"
    if (code === "GBP") return "£"
    return code + " "
  }

  function formatMoney(value, currency) {
    var amount = Number(value)
    if (!isFinite(amount)) amount = 0
    return currencyPrefix(currency) + amount.toFixed(2)
  }

  function balanceDetailText(b) {
    if (!b || !(b.funded > 0)) return ""
    var text = formatMoney(b.spent, b.currency) + " spent of " + formatMoney(b.funded, b.currency) + " funded"
    if (b.estimated) text += " · estimated"
    return text
  }

  // ---------------------------------------------------------------- content

  // The plan you pay for, under the name of the tool it pays for. Limits live
  // in their own section; the hero just says what this is.
  function heroMeta(p) {
    if (!p) return ""
    if (String(p.usageStatusText || "") !== "") return p.usageStatusText
    if (p.providerId === "hermes" && root.selectedHermesRoute) {
      if (root.selectedHermesRoute.id !== "all" && root.selectedHermesRoute.label)
        return root.selectedHermesRoute.label
      return "Usage only"
    }
    var tier = String(p.tierLabel || "")
    if (tier !== "") return tier.charAt(0).toUpperCase() + tier.slice(1)
    if ((p.limits && p.limits.length > 0) || !!p.balance) return "Subscription"
    return "Usage only"
  }

  // Local calendar date, recomputed from nowMs so a panel left open across
  // midnight moves the "Today" row with the clock.
  function todayDate() {
    var now = new Date(root.nowMs)
    return now.getFullYear()
      + "-" + String(now.getMonth() + 1).padStart(2, "0")
      + "-" + String(now.getDate()).padStart(2, "0")
  }

  function dayName(date) {
    var parsed = new Date(String(date || "") + "T00:00:00")
    if (isNaN(parsed.getTime())) return String(date || "")
    return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][parsed.getDay()]
  }

  function dayLabel(date, today) {
    if (today) return "Today"
    return dayName(date)
  }

  function dayTooltip(day, today) {
    if (!day) return ""
    var parsed = new Date(String(day.date) + "T00:00:00")
    var label = isNaN(parsed.getTime())
      ? String(day.date)
      : dayName(day.date) + " " + (parsed.getMonth() + 1) + "/" + parsed.getDate()
    var text = label + " · " + usage.formatTokenCount(Number(day.messageCount || 0)) + " tokens"
    // Prompt and session counts only exist for today, so they ride along here
    // instead of taking a section of their own. Billing-API agents never
    // count prompts, and "0 prompts" would read as a quiet day, not a gap.
    var activeSource = (provider && provider.providerId === "hermes" && root.selectedHermesRoute)
      ? root.selectedHermesRoute
      : provider
    if (today && activeSource && provider && provider.hasPromptStats !== false)
      text += " · " + Number(activeSource.todayPrompts || 0) + " prompts · "
        + Number(activeSource.todaySessions || 0) + " sessions"
    return text
  }

  function weekPeak(p) {
    var days = []
    if (p && p.providerId === "hermes" && root.selectedHermesRoute) {
      days = root.selectedHermesRoute.recentDays || []
    } else if (p) {
      days = p.recentDays || []
    }
    var peak = 0
    for (var i = 0; i < days.length; i++) peak = Math.max(peak, Number(days[i].messageCount || 0))
    return peak
  }

  // The Today card reads the authoritative current-day bucket; records that
  // never published one fall back to the day's own observed bucket, never to
  // a prorated cumulative total.
  function todayTokenTotal(source) {
    if (!source) return 0
    var total = root.safeTokenNumber(source.todayTotalTokens)
    if (total > 0) return total
    var days = source.recentDays || []
    var today = root.todayDate()
    for (var i = 0; i < days.length; i++) {
      if (String(days[i].date || "") === today) return root.safeTokenNumber(days[i].messageCount)
    }
    return 0
  }

  // The Last 7 Days card sums the same observed daily buckets the chart
  // draws; it never prorates or rescales a cumulative total.
  function weekTokenTotal(days) {
    var total = 0
    var list = days || []
    for (var i = 0; i < list.length; i++) total += root.safeTokenNumber(list[i].messageCount)
    return total
  }

  // The All Time card reads the record's cumulative total as published. Claude
  // and Grok publish only per-model totals, so those are added up, the same
  // figures the All time model list shows. It never extrapolates one from the
  // daily window.
  function allTimeTokenTotal(source) {
    if (!source) return 0
    var total = root.safeTokenNumber(source.totalTokens)
    if (total > 0) return total
    total = root.safeTokenNumber(source.tokens)
    if (total > 0) return total
    var byModel = root.modelPeriodValues(source, "all") || {}
    for (var id in byModel) total += root.tokenParts(byModel[id]).total
    return total
  }

  function dayOfMonth(date) {
    var parsed = new Date(String(date || "") + "T00:00:00")
    if (isNaN(parsed.getTime())) return ""
    return String(parsed.getDate())
  }

  function validModelPeriod(id) {
    return id === "today" || id === "7d" || id === "month" || id === "all"
  }

  function modelPeriodLabel(id) {
    for (var i = 0; i < root.modelPeriods.length; i++) {
      if (root.modelPeriods[i].id === id) return root.modelPeriods[i].label
    }
    return "Today"
  }

  function modelUsageSourceFor(p) {
    if (!p) return null
    // Antigravity's fallback exposes quota/credit status only. Those fields are
    // never read here; a future native collector may supply the same standard
    // modelUsage/modelUsageByPeriod token fields as every other provider.
    if (p.providerId === "hermes" && root.selectedHermesRoute) return root.selectedHermesRoute
    return p
  }

  function modelPeriodValues(source, periodId) {
    if (!source || !validModelPeriod(periodId)) return null
    var byPeriod = source.modelUsageByPeriod
    if (byPeriod && typeof byPeriod === "object" && !Array.isArray(byPeriod)
        && byPeriod[periodId] !== undefined && byPeriod[periodId] !== null
        && typeof byPeriod[periodId] === "object" && !Array.isArray(byPeriod[periodId])) {
      return byPeriod[periodId]
    }
    // Legacy records did not have modelUsageByPeriod. Keep their Today and
    // All time views useful without manufacturing missing 7-day/month data.
    if (periodId === "today" && source.todayTokensByModel
        && typeof source.todayTokensByModel === "object" && !Array.isArray(source.todayTokensByModel))
      return source.todayTokensByModel
    if (periodId === "all" && source.modelUsage
        && typeof source.modelUsage === "object" && !Array.isArray(source.modelUsage))
      return source.modelUsage
    return null
  }

  function safeTokenNumber(value) {
    if (typeof value !== "number" && typeof value !== "string") return 0
    var n = Number(value)
    return isFinite(n) && n > 0 ? n : 0
  }

  function tokenParts(value) {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      return {
        total: safeTokenNumber(value),
        input: 0,
        output: 0,
        cacheRead: 0,
        cacheWrite: 0,
        hasBreakdown: false
      }
    }
    var input = safeTokenNumber(value.inputTokens)
    var output = safeTokenNumber(value.outputTokens)
    var cacheRead = safeTokenNumber(value.cacheReadInputTokens)
    var cacheWrite = safeTokenNumber(value.cacheCreationInputTokens)
    var total = input + output + cacheRead + cacheWrite
    if (total === 0 && value.totalTokens !== undefined) total = safeTokenNumber(value.totalTokens)
    return {
      total: total,
      input: input,
      output: output,
      cacheRead: cacheRead,
      cacheWrite: cacheWrite,
      hasBreakdown: value.inputTokens !== undefined || value.outputTokens !== undefined
        || value.cacheReadInputTokens !== undefined || value.cacheCreationInputTokens !== undefined
    }
  }

  function modelSourceAvailable(p) {
    return modelPeriodValues(modelUsageSourceFor(p), root.selectedModelPeriodId) !== null
  }

  function isModelUsagePeriod(id) {
    return validModelPeriod(id)
  }

  function isPlainObject(value) {
    return !!value && typeof value === "object" && !Array.isArray(value)
  }

  function modelMapHasTokens(values) {
    if (!isPlainObject(values)) return false
    for (var modelId in values) {
      if (tokenParts(values[modelId]).total > 0) return true
    }
    return false
  }

  function modelTokenSourceHasData(p) {
    var source = modelUsageSourceFor(p)
    if (!source) return false
    if (modelMapHasTokens(source.modelUsage) || modelMapHasTokens(source.todayTokensByModel)) return true
    var periods = source.modelUsageByPeriod
    if (!isPlainObject(periods)) return false
    for (var period in periods) {
      if (isModelUsagePeriod(period) && modelMapHasTokens(periods[period])) return true
    }
    return false
  }

  function modelUnavailableText(p) {
    if (!p) return ""
    if (p.providerId === "antigravity" && !modelTokenSourceHasData(p))
      return "Model token history unavailable: the documented Antigravity CLI provides quota/credit status, not historical model-token usage."
    if (!modelSourceAvailable(p))
      return "Per-model token source unavailable for " + modelPeriodLabel(root.selectedModelPeriodId) + "."
    if (root.models.length === 0)
      return "No model-token usage recorded for " + modelPeriodLabel(root.selectedModelPeriodId) + "."
    return ""
  }

  function modelRows(p) {
    var source = modelUsageSourceFor(p)
    var usageByModel = modelPeriodValues(source, root.selectedModelPeriodId)
    if (!usageByModel || typeof usageByModel !== "object" || Array.isArray(usageByModel)) return []
    var rows = []
    for (var id in usageByModel) {
      var modelId = String(id)
      if (modelId.trim() === "") continue
      var parts = tokenParts(usageByModel[id])
      if (!(parts.total > 0) || !isFinite(parts.total)) continue
      rows.push({
        id: modelId,
        name: usage.friendlyModelName(modelId),
        total: parts.total,
        input: parts.input,
        output: parts.output,
        cacheRead: parts.cacheRead,
        cacheWrite: parts.cacheWrite,
        hasBreakdown: parts.hasBreakdown
      })
    }
    rows.sort(function(a, b) { return b.total - a.total })
    return rows
  }

  function modelShare(row, rows) {
    var total = row ? Number(row.total) : 0
    var peak = rows && rows.length > 0 ? Number(rows[0].total) : 0
    if (!isFinite(total) || total <= 0 || !isFinite(peak) || peak <= 0) return 0
    return clamp(total / peak, 0, 1)
  }

  // The hover card's rows: the four buckets behind a model's total. A record
  // that predates per-bucket detail collapses to one Total row, and a bucket
  // the record leaves empty keeps its slot with an em dash instead of a 0.
  function modelBreakdownRows(row) {
    if (!row) return []
    if (row.hasBreakdown !== true)
      return [{ glyph: "", label: "Total", value: row.total }]
    return [
      { glyph: "\uf063", label: "In", value: row.input },
      { glyph: "\uf062", label: "Out", value: row.output },
      { glyph: "\uf0e7", label: "Cache read", value: row.cacheRead },
      { glyph: "\uf040", label: "Cache write", value: row.cacheWrite }
    ]
  }

  // Only speaks up when the numbers cover more than this machine.
  function footerText() {
    if (usage.syncStatusText !== "") return usage.syncStatusText
    if (provider && provider.syncEnabled && provider.syncDeviceCount > 0)
      return "Merged from " + provider.syncDeviceCount + " device" + (provider.syncDeviceCount === 1 ? "" : "s")
    return ""
  }

  // Agents that ship a white mark carry an `assets/<id>-light.*` twin for
  // light surfaces; marks that work on both (Claude's brand-orange) ship one
  // file. The luminance check decides which candidate to try first, and each
  // variant is looked up as .png before .svg so raster marks (Hermes) and
  // vector marks (everyone else) share one path.
  function colorChannelLuminance(value) {
    var channel = Number(value)
    if (!isFinite(channel)) return 0
    return channel <= 0.03928 ? channel / 12.92 : Math.pow((channel + 0.055) / 1.055, 2.4)
  }

  function colorLuminance(color) {
    return 0.2126 * colorChannelLuminance(color.r)
      + 0.7152 * colorChannelLuminance(color.g)
      + 0.0722 * colorChannelLuminance(color.b)
  }

  readonly property var localCatalog: usage.localModels || ({})

  function gibText(value) {
    var n = Number(value)
    if (!isFinite(n) || n <= 0) return ""
    return (n < 10 ? n.toFixed(1).replace(/\.0$/, "") : String(Math.round(n))) + " GB"
  }

  function localHardwareText() {
    var hw = root.localCatalog.hardware || {}
    var parts = []
    if (root.gibText(hw.vramGib) !== "") parts.push(root.gibText(hw.vramGib) + " VRAM")
    if (root.gibText(hw.ramGib) !== "") parts.push(root.gibText(hw.ramGib) + " RAM")
    return parts.join(" · ")
  }

  function localModelFacts(line) {
    var facts = []
    if (root.gibText(line.memoryGib) !== "") facts.push(root.gibText(line.memoryGib) + " memory")
    if (Number(line.decodeTokS) > 0) facts.push(Math.round(Number(line.decodeTokS)) + " tok/s")
    if (Number(line.context) > 0) facts.push(Math.round(Number(line.context) / 1024) + "K context")
    if (line.installed) facts.push("installed")
    else if (root.gibText(line.downloadGib) !== "") facts.push(root.gibText(line.downloadGib) + " download")
    return facts.join(" · ")
  }

  // The marks this plugin ships: assets/<id>.png for raster ones, .svg for the
  // rest, with a -light twin where a white mark needs one. Naming them (rather
  // than probing for files) keeps every failed guess out of the shell's log;
  // test_qml_settings_page.py holds the lists to what is in assets/. An id
  // without a mark falls back to a glyph or its initial.
  readonly property var rasterMarkIds: ["antigravity", "claude", "claude-hermes", "codex", "grok", "hermes"]
  readonly property var vectorMarkIds: ["alibaba", "copilot", "cursor", "deepseek", "devin", "fireworks", "grokbot",
    "kimchi", "kimi", "local", "minimax", "muse", "nvidia", "ollama", "opencode", "opencode-go", "openrouter", "qwen",
    "synthetic", "tencent", "thinkingmachines", "vibe", "zai"]
  readonly property var singleMarkIds: ["alibaba", "deepseek", "fireworks", "kimchi", "nvidia", "qwen", "tencent", "vibe"]

  function iconCandidatesForProvider(p, surfaceColor) {
    if (!p) return []
    var id = String(p.providerId)
    var raster = rasterMarkIds.indexOf(id) !== -1
    if (!raster && vectorMarkIds.indexOf(id) === -1) return []
    var extension = raster ? ".png" : ".svg"
    var candidates = []
    var base = "assets/" + id
    if (colorLuminance(surfaceColor || Color.background) >= 0.5 && singleMarkIds.indexOf(id) === -1)
      candidates.push(Qt.resolvedUrl(base + "-light" + extension))
    candidates.push(Qt.resolvedUrl(base + extension))
    return candidates
  }

  // Nothing to report, nothing in the bar: Bar.qml collapses a slot whose item
  // is invisible, so the icon appears the moment the first scan finds usage and
  // stays away entirely on a machine that has never produced a usage record.
  // It also stays alive whenever a harness is switched off, so an installation
  // with every harness disabled can still reach the settings view.
  visible: providers.length > 0 || root.hasDisabledHarnesses
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property bool hasDisabledHarnesses: {
    var rev = usage.dataRevision
    for (var i = 0; i < root.harnessIds.length; i++) {
      if (!root.harnessEnabled(root.harnessIds[i])) return true
    }
    return false
  }

  onProviderIndexChanged: if (panelFlick) panelFlick.contentY = 0
  onSettingsViewChanged: {
    if (!settingsView) harnessQuery = ""
    if (panelFlick) panelFlick.contentY = 0
  }
  onOpenedChanged: if (opened) {
    settingsView = false
    cursorActive = false
    hermesRoutesOpen = false
    localModelsOpen = false
    nowMs = Date.now()
    if (panelFlick) panelFlick.contentY = 0
    root.applyDefaultProvider()
    usage.refreshLimits()
    usage.refreshLocalModels()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  Main {
    id: usage
    settings: root.effectiveSettings
  }

  // Cheap enough to keep running: it only re-evaluates text bindings, and a
  // stale "resets in 2h" on a panel that is open is worse than a timer. Closed,
  // it ticks slowly so the bar drops a warning once that window has reset.
  Timer {
    interval: root.opened ? 30000 : 300000
    running: true
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refreshNow(); return "ok" }
    function next(): string { root.selectProvider(root.providerIndex + 1); return "ok" }
    function summary(): string {
      return JSON.stringify({ width: root.width, opened: root.opened, alerts: root.limitAlerts,
                              provider: root.provider ? root.provider.providerId : "" })
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󱚣"
    active: root.alarming
    // The dot is the signal; the glyph keeps the bar's own colour.
    useActiveColor: false
    tooltipText: root.limitAlerts.length > 0 ? root.limitAlerts.join("\n")
      : root.provider ? root.provider.providerName + ": "
        + usage.formatTokenCount(root.todayTokenTotal(root.provider)) + " tokens today"
      : "AI agent usage"
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.launchAgent()
      else if (buttonCode === Qt.MiddleButton) root.selectProvider(root.providerIndex + 1)
      else root.toggle()
    }

    Rectangle {
      visible: root.alarming
      width: Style.space(8)
      height: width
      radius: width / 2
      color: root.urgent
      border.width: 1
      border.color: Color.bar.background
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.rightMargin: Style.space(2)
      anchors.topMargin: Style.space(3)
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(470))
    // Taller than the control panels on purpose: this one is a dashboard, and
    // the whole point is reading limits and history without scrolling.
    contentHeight: panel.fittedContentHeight(root.settingsView ? settingsColumn.implicitHeight : column.implicitHeight, Style.space(740))

    // This data-dense panel needs a solid reading surface. Use the theme's
    // popup hue without changing the user's global popup opacity or borders.
    Rectangle {
      anchors.fill: parent
      color: Qt.rgba(root.surface.r, root.surface.g, root.surface.b, 1)
    }

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: harnessSearch.activeFocus

      onMoveRequested: function(dx, dy) {
        if (dx !== 0 && !root.settingsView) {
          root.cursorActive = true
          root.selectProvider(root.providerIndex + dx)
        }
        if (dy !== 0)
          panelFlick.contentY = root.clamp(panelFlick.contentY + dy * Style.space(56), 0,
                                           Math.max(0, panelFlick.contentHeight - panelFlick.height))
      }
      onActivateRequested: if (!root.settingsView) root.refreshNow()
      onCloseRequested: if (root.settingsView) root.settingsView = false
                        else root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refreshNow()
        else if (t === "s" || t === "S") root.settingsView = !root.settingsView
        else if (t === "/" && root.settingsView) harnessSearch.forceActiveFocus()
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: root.settingsView ? settingsColumn.implicitHeight : column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          visible: !root.settingsView
          width: panelFlick.width
          spacing: Style.space(16)

          // ---------- Hero: provider mark · name · plan · settings ----------
          Item {
            id: heroRow
            width: parent.width
            // The gear stays reachable even with nothing to show, so a
            // fully-disabled installation can always be switched back on.
            implicitHeight: Math.max(root.provider ? hero.implicitHeight : 0, headerActions.implicitHeight)

            PanelHero {
              id: hero
              visible: !!root.provider
              width: parent.width - headerActions.width - Style.spacing.lg
              title: root.provider ? root.provider.providerName : ""
              meta: root.heroMeta(root.provider)
              foreground: root.foreground
              fontFamily: root.fontFamily

            iconComponent: Component {
              Item {
                id: heroMark
                property var candidates: root.iconCandidatesForProvider(root.provider, root.surface)
                // Provider objects are rebuilt on every refresh, which churns the
                // array's identity without changing its content. Restart the fallback
                // walk only when the URLs change: re-pointing source at a URL whose
                // load already failed emits no statusChanged, so an identity-only
                // reset would strand the walker on a missing -light twin.
                property string candidatesKey: candidates.join("\n")
                property int candidateIndex: 0
                onCandidatesKeyChanged: candidateIndex = 0

                width: Style.space(44)
                height: Style.space(44)

                Rectangle {
                  anchors.fill: parent
                  color: root.alpha(root.foreground, 0.06)
                  border.color: root.alpha(root.foreground, 0.10)
                  radius: Style.cornerRadius
                }

                Image {
                  id: heroMarkImage
                  anchors.fill: parent
                  anchors.margins: Style.space(5)
                  source: heroMark.candidateIndex < heroMark.candidates.length ? heroMark.candidates[heroMark.candidateIndex] : ""
                  sourceSize.width: Style.font.display * 2
                  sourceSize.height: Style.font.display * 2
                  fillMode: Image.PreserveAspectFit
                  // Advancing inside the status change trips the binding-loop
                  // detector, so the step is deferred — and guarded: a pending
                  // step from the provider that was showing a tick ago must not
                  // chase the new provider's walk into the wrong candidate.
                  onStatusChanged: {
                    if (status !== Image.Error || heroMark.candidateIndex >= heroMark.candidates.length) return
                    var keyAtError = heroMark.candidatesKey
                    var indexAtError = heroMark.candidateIndex
                    Qt.callLater(function() {
                      if (heroMark.candidatesKey !== keyAtError) return
                      if (heroMark.candidateIndex !== indexAtError) return
                      heroMark.candidateIndex++
                    })
                  }
                }

                Text {
                  textFormat: Text.PlainText
                  anchors.centerIn: parent
                  visible: heroMarkImage.status !== Image.Ready
                  text: button.text
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.display
                }
              }
            }
          }

            Row {
              id: headerActions
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)

              DashboardButton {
                text: "\uf021"
                tooltipText: "Refresh usage (R)"
                onClicked: root.refreshNow()
              }

              DashboardButton {
                id: settingsButton
                text: "\uf013"
                tooltipText: "Settings (S)"
                selected: root.settingsView
                onClicked: root.settingsView = !root.settingsView
              }

              DashboardButton {
                text: "\uf00d"
                tooltipText: "Close (Esc)"
                onClicked: root.close()
              }
            }
          }

          Text {
            visible: root.providers.length === 0
            width: parent.width
            topPadding: Style.space(24)
            text: "No agent usage yet.\nUse an enabled agent, or check Settings."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }

          // ---------- Provider switch ----------
          Grid {
            id: providerSwitch
            visible: root.providers.length > 1
            width: parent.width
            columns: Math.max(1, Math.min(root.providers.length, 3))
            columnSpacing: Style.space(6)
            rowSpacing: Style.space(6)

            readonly property real cellWidth: columns > 0
              ? Math.floor((width - columnSpacing * (columns - 1)) / columns)
              : 0

            Repeater {
              model: root.providers

              DashboardButton {
                required property var modelData
                required property int index

                width: providerSwitch.cellWidth
                text: modelData.providerName
                selected: index === root.providerIndex
                hasCursor: root.cursorActive && index === root.providerIndex
                fontSize: Style.font.bodySmall
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(7)
                onClicked: {
                  root.cursorActive = true
                  root.selectProvider(index)
                }
                onHovered: function(isHovered) { if (isHovered) root.cursorActive = true }
              }
            }
          }

          // ---------- Hermes subscription route switch ----------
          Column {
            visible: root.showHermesRouteBar
            width: parent.width
            spacing: Style.space(6)

            DashboardButton {
              width: parent.width
              leftAlign: true
              iconText: root.hermesRoutesOpen ? "\uf077" : "\uf078"
              iconSize: Style.font.caption
              text: root.selectedHermesRoute ? String(root.selectedHermesRoute.label || "Route") : "All subscriptions"
              tooltipText: "Show one subscription's share of Hermes usage"
              onClicked: root.hermesRoutesOpen = !root.hermesRoutesOpen
            }

            Flow {
              id: hermesRouteBar
              visible: root.hermesRoutesOpen
              width: parent.width
              spacing: Style.space(4)

              Repeater {
                model: root.hermesRoutes

                DashboardButton {
                  required property var modelData
                  required property int index

                  text: modelData.label || "Route"
                  selected: root.selectedHermesRoute
                    ? root.selectedHermesRoute.id === modelData.id
                    : (index === 0)
                  fontSize: Style.font.caption
                  verticalPadding: Style.space(4)
                  horizontalPadding: Style.space(8)
                  onClicked: {
                    root.selectedHermesRouteId = String(modelData.id)
                    root.hermesRoutesOpen = false
                  }
                }
              }
            }
          }

          // ---------- Status ----------
          BorderSurface {
            // The banner flags a problem and shows how to fix it: it needs a
            // status worth flagging AND guidance text, so usage-only states
            // and stale help text no longer render an empty or false alert.
            visible: !!root.provider
              && String(root.provider.usageStatusText || "") !== ""
              && String(root.provider.authHelpText || "") !== ""
            width: parent.width
            implicitHeight: statusText.implicitHeight + Style.spacing.xl * 2
            color: root.alpha(root.urgent, 0.10)
            borderSpec: Border.flat(root.alpha(root.urgent, 0.35), 1)
            radius: Style.cornerRadius

            Text {
              id: statusText
              textFormat: Text.PlainText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(12)
              anchors.rightMargin: Style.space(12)
              text: root.provider ? String(root.provider.authHelpText || "") : ""
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          // ---------- Balance / limits ----------
          // Above the token counts: where a plan has a cap, how much of it is left
          // is the question that brings you here.
          Column {
            id: balanceSection
            visible: !!root.balance
            width: parent.width
            spacing: Style.space(10)

            // The meter shows what is left, not what is used: a prepaid
            // account drains toward empty rather than filling toward a cap.
            readonly property real ratio: root.balance && root.balance.funded > 0
              ? root.clamp(root.balance.remaining / root.balance.funded, 0, 1)
              : -1

            PanelSectionHeader {
              width: parent.width
              text: "BALANCE"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Item {
              width: parent.width
              implicitHeight: Math.max(balanceLabel.implicitHeight, balanceValue.implicitHeight)

              Text {
                id: balanceLabel
                text: "Prepaid credits"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                id: balanceValue
                textFormat: Text.PlainText
                text: root.balance ? root.formatMoney(root.balance.remaining, root.balance.currency) : ""
                color: root.balanceAlarming ? root.urgent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Meter {
              visible: balanceSection.ratio >= 0
              width: parent.width
              value: balanceSection.ratio
              alarming: root.balanceAlarming
            }

            Text {
              textFormat: Text.PlainText
              visible: text !== ""
              width: parent.width
              text: root.balanceDetailText(root.balance)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          Column {
            id: limitsSection
            visible: root.limits.length > 0
            width: parent.width
            spacing: Style.space(10)

            PanelSectionHeader {
              text: "LIMITS"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              model: root.limits

              LimitRow {
                required property var modelData
                width: limitsSection.width
                window: modelData
              }
            }
          }

          // ---------- Usage ----------
          PanelSeparator {
            visible: usageSection.visible && (balanceSection.visible || limitsSection.visible)
            foreground: root.foreground
          }

          Column {
            id: usageSection
            readonly property var source: root.activeHermesSource
            readonly property var days: source ? (source.recentDays || []) : []
            readonly property real peak: Math.max(1, root.weekPeak(root.provider))
            readonly property real todayTokens: root.todayTokenTotal(source)
            readonly property real weekTokens: root.weekTokenTotal(days)
            readonly property real allTimeTokens: root.allTimeTokenTotal(source)
            visible: !!root.provider && days.length > 0
            width: parent.width
            spacing: Style.spacing.md

            // Period cards: today carries the accent fill so the current day
            // reads first; the seven-day and all-time totals sit quieter beside it.
            Row {
              id: usageCards
              width: parent.width
              spacing: Style.space(8)

              readonly property real cardWidth: (width - spacing * 2) / 3
              // Equal heights even when one card's note wraps and another's does not.
              readonly property real cardHeight: Math.max(todayCard.implicitHeight,
                weekCard.implicitHeight, allTimeCard.implicitHeight)

              UsageCard {
                id: todayCard
                width: usageCards.cardWidth
                height: usageCards.cardHeight
                title: "Today"
                value: usageSection.todayTokens
                highlighted: true
              }

              UsageCard {
                id: weekCard
                width: usageCards.cardWidth
                height: usageCards.cardHeight
                title: "Last 7 Days"
                value: usageSection.weekTokens
                highlighted: false
              }

              UsageCard {
                id: allTimeCard
                width: usageCards.cardWidth
                height: usageCards.cardHeight
                title: "All Time"
                value: usageSection.allTimeTokens
                note: "Recorded total"
                highlighted: false
              }
            }

            // Daily activity: one column per day, scaled to the week's peak.
            Item {
              width: parent.width
              implicitHeight: Math.max(dailyActivityHeader.implicitHeight, dailyActivitySpan.implicitHeight)

              PanelSectionHeader {
                id: dailyActivityHeader
                text: "DAILY ACTIVITY"
                foreground: root.foreground
                fontFamily: root.fontFamily
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                id: dailyActivitySpan
                textFormat: Text.PlainText
                text: usageSection.days.length + " days"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Row {
              id: dailyActivityChart
              width: parent.width
              spacing: 0

              Repeater {
                model: usageSection.days

                DayColumn {
                  required property var modelData
                  required property int index

                  width: dailyActivityChart.width / Math.max(1, usageSection.days.length)
                  day: modelData
                  peak: usageSection.peak
                  // By date, not by position: the Claude stats-cache fallback
                  // can hand us a window that stops short of today.
                  today: String(modelData.date || "") === root.todayDate()
                }
              }
            }
          }

          // ---------- Hermes Activity (API calls, sessions, active days) ----------
          Row {
            id: hermesActivitySection
            visible: !!root.provider && root.provider.providerId === "hermes"
            width: parent.width

            readonly property var activeSource: root.activeHermesSource
            readonly property int apiCalls: activeSource ? Number(activeSource.apiCallCount || activeSource.totalPrompts || 0) : 0
            readonly property int totalSessions: activeSource ? Number(activeSource.sessions || activeSource.totalSessions || 0) : 0
            readonly property int activeDaysCount: activeSource ? Number(activeSource.activeDays || 0) : 0

            ActivityFigure { value: usage.formatTokenCount(hermesActivitySection.apiCalls); label: "API calls" }
            ActivityFigure { value: String(hermesActivitySection.totalSessions); label: "sessions"; horizontalAlignment: Text.AlignHCenter }
            ActivityFigure { value: String(hermesActivitySection.activeDaysCount); label: "active days"; horizontalAlignment: Text.AlignRight }
          }

          // A provider without an official quota source says so; it is never guessed.
          Text {
            id: limitsUnavailableText
            visible: !!root.provider && root.limits.length === 0 && !root.balance
            textFormat: Text.PlainText
            width: parent.width
            text: "Limit unavailable · Usage only"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          // ---------- Models ----------
          PanelSeparator {
            visible: modelSection.visible
            foreground: root.foreground
          }

          Column {
            id: modelSection
            visible: !!root.provider
            width: parent.width
            spacing: Style.spacing.md

            Item {
              width: parent.width
              // Side by side when they fit; a large font puts the filter below.
              readonly property bool wraps: modelHeader.implicitWidth + Style.space(12) + modelPeriodFilter.implicitWidth > width
              implicitHeight: wraps ? modelHeader.implicitHeight + Style.spacing.md + modelPeriodFilter.implicitHeight
                                    : Math.max(modelHeader.implicitHeight, modelPeriodFilter.implicitHeight)

              PanelSectionHeader {
                id: modelHeader
                text: "TOKENS BY MODEL"
                foreground: root.foreground
                fontFamily: root.fontFamily
                y: parent.wraps ? 0 : Math.round((parent.height - height) / 2)
              }

              Row {
                id: modelPeriodFilter
                spacing: Style.spacing.sm
                x: parent.wraps ? 0 : parent.width - width
                anchors.bottom: parent.bottom

                Repeater {
                  model: root.modelPeriods

                  DashboardButton {
                    required property var modelData

                    text: modelData.label
                    selected: root.selectedModelPeriodId === String(modelData.id)
                    hasCursor: root.cursorActive && selected
                    fontSize: Style.font.caption
                    verticalPadding: Style.space(4)
                    horizontalPadding: Style.space(8)
                    onClicked: {
                      root.cursorActive = true
                      root.selectedModelPeriodId = String(modelData.id)
                    }
                    onHovered: function(isHovered) { if (isHovered) root.cursorActive = true }
                  }
                }
              }
            }

            Repeater {
              model: root.models

              ModelRow {
                required property var modelData
                width: modelSection.width
                row: modelData
                // Scaled to the heaviest model, so the top row is always full —
                // the same scale-to-peak the weekly chart uses for its busiest day.
                share: root.modelShare(modelData, root.models)
              }
            }

            Text {
              id: modelUnavailableLabel
              visible: text !== ""
              textFormat: Text.PlainText
              width: parent.width
              text: root.modelUnavailableText(root.provider)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          // ---------- Local models this PC can run ----------
          PanelSeparator {
            visible: localModelSection.visible
            foreground: root.foreground
          }

          Column {
            id: localModelSection
            visible: root.localCatalog.ok === true
            width: parent.width
            spacing: Style.spacing.md

            Item {
              width: parent.width
              implicitHeight: localModelsHeader.implicitHeight

              PanelSectionHeader {
                id: localModelsHeader
                text: "LOCAL MODELS · THIS PC"
                foreground: root.foreground
                fontFamily: root.fontFamily
                anchors.left: parent.left
              }

              Text {
                textFormat: Text.PlainText
                text: {
                  var count = (root.localCatalog.fits || []).length
                  return (count === 0 ? "None fit" : count + (count === 1 ? " fits" : " fit"))
                    + "  " + (root.localModelsOpen ? "\uf077" : "\uf078")
                }
                color: localToggle.containsMouse ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                anchors.right: parent.right
                anchors.verticalCenter: localModelsHeader.verticalCenter
              }

              MouseArea {
                id: localToggle
                anchors.fill: parent
                anchors.margins: -Style.space(6)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.localModelsOpen = !root.localModelsOpen
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.localModelsOpen && text !== ""
              width: parent.width
              text: root.localHardwareText()
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Repeater {
              model: root.localModelsOpen ? (root.localCatalog.fits || []) : []

              LocalModelRow {
                required property var modelData
                width: localModelSection.width
                line: modelData
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.localModelsOpen && (root.localCatalog.fits || []).length === 0
              width: parent.width
              text: "None of the " + Number(root.localCatalog.codingCount || 0)
                + " coding models in Omarchy's catalog can run on this PC yet."
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Text {
              textFormat: Text.PlainText
              visible: root.localModelsOpen && text !== ""
              width: parent.width
              text: {
                var blocked = root.localCatalog.blocked || []
                if (blocked.length === 0) return ""
                var names = blocked.map(function(line) { return String(line.name) })
                return "Too big for this PC: " + names.join(", ")
              }
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: text !== ""
            width: parent.width
            topPadding: Style.space(2)
            text: root.footerText()
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
          }
        }

        // ---------- Settings view ----------
        Column {
          id: settingsColumn
          visible: root.settingsView
          width: panelFlick.width
          spacing: Style.space(12)

          Item {
            width: parent.width
            implicitHeight: Math.max(settingsBack.implicitHeight, settingsTitle.implicitHeight)

            Button {
              id: settingsBack
              text: "Back"
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              verticalPadding: Style.space(4)
              horizontalPadding: Style.space(8)
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              onClicked: root.settingsView = false
            }

            PanelSectionHeader {
              id: settingsTitle
              text: "SETTINGS"
              foreground: root.foreground
              fontFamily: root.fontFamily
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          PanelSeparator { foreground: root.foreground }

          Item {
            width: parent.width
            implicitHeight: harnessHeader.implicitHeight

            PanelSectionHeader {
              id: harnessHeader
              text: "HARNESSES"
              foreground: root.foreground
              fontFamily: root.fontFamily
              anchors.left: parent.left
            }

            Text {
              textFormat: Text.PlainText
              text: root.harnessQuery.trim() === ""
                ? root.harnessIds.length + " total"
                : root.visibleHarnessIds.length + " of " + root.harnessIds.length
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              anchors.right: parent.right
              anchors.verticalCenter: harnessHeader.verticalCenter
            }
          }

          TextField {
            id: harnessSearch
            width: parent.width
            text: root.harnessQuery
            placeholderText: "Search harnesses  ( / )"
            foreground: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            verticalPadding: Style.space(5)
            onTextEdited: root.harnessQuery = text
            // Esc clears a query first, then hands the keyboard back so the
            // next Esc leaves settings as before.
            Keys.onEscapePressed: function(event) {
              if (text !== "") root.harnessQuery = ""
              else keyCatcher.forceActiveFocus()
              event.accepted = true
            }
            Keys.onReturnPressed: function(event) {
              if (root.visibleHarnessIds.length === 1)
                root.setHarnessEnabled(root.visibleHarnessIds[0], !root.harnessEnabled(root.visibleHarnessIds[0]))
              event.accepted = true
            }
          }

          Column {
            id: harnessList
            width: parent.width
            spacing: Style.space(8)

            Repeater {
              model: root.visibleHarnessIds

              HarnessRow {
                required property var modelData
                width: harnessList.width
                providerId: modelData
                displayName: usage.friendlyProviderDisplayName(modelData)
                checked: root.harnessEnabled(modelData)
                onToggled: root.setHarnessEnabled(modelData, !checked)
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: root.visibleHarnessIds.length === 0
            width: parent.width
            text: "No harness matches \"" + root.harnessQuery.trim() + "\"."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: "A harness switched off disappears from the panel and bar and stops being collected; switch it back on here anytime."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          PanelSeparator { foreground: root.foreground }

          PanelSectionHeader {
            width: parent.width
            text: "DEFAULT TAB ON OPEN"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Flow {
            id: defaultPicker
            width: parent.width
            spacing: Style.spacing.sm

            Repeater {
              model: [""].concat(root.harnessIds)

              DashboardButton {
                required property var modelData

                readonly property string optionId: String(modelData)
                readonly property bool optionAvailable: optionId === "" || root.harnessEnabled(optionId)

                visible: optionAvailable
                text: optionId === "" ? "Auto" : usage.friendlyProviderDisplayName(optionId)
                selected: root.defaultProviderId === optionId
                fontSize: Style.font.caption
                verticalPadding: Style.space(4)
                horizontalPadding: Style.space(8)
                onClicked: root.setDefaultProvider(optionId)
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: root.defaultProviderId === ""
              ? "Auto keeps the natural tab order and the last tab you viewed."
              : "That harness is pinned to the front and opens every time; Auto restores the natural order."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }
      }
    }
  }

  // Quiet, theme-derived controls. Keep the shared Button's focus, hover,
  // keyboard and tooltip behaviour; only its visual treatment is local.
  component DashboardButton: Button {
    foreground: root.foreground
    fontFamily: root.fontFamily
    fontSize: Style.font.bodySmall
    horizontalPadding: Style.space(10)
    verticalPadding: Style.space(6)
    background: root.alpha(root.foreground, 0.025)
    borderSpec: Border.flat(root.alpha(root.foreground,
      selected ? 0.28 : hot || activeFocus ? 0.20 : 0.06), 1)
    color: root.alpha(root.foreground, selected ? 0.14 : hot || activeFocus ? 0.09 : 0.025)
  }

  // "3414 sessions": a third of the row, all-time like the All Time card.
  component ActivityFigure: Text {
    property string value: ""
    property string label: ""
    width: parent ? parent.width / 3 : 0
    textFormat: Text.PlainText
    text: value + " " + label
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
  }

  // A limit window: label and percentage, meter, and reset countdown.
  component LimitRow: Column {
    id: limitRow
    property var window: null

    readonly property bool expired: LimitAlerts.expired(window, root.nowMs)
    readonly property bool alarming: !!window && !expired && window.percent >= 0.9
    opacity: expired ? 0.55 : 1

    spacing: Style.space(6)

    Item {
      width: parent.width
      implicitHeight: Math.max(limitLabel.implicitHeight, limitValue.implicitHeight)

      Text {
        id: limitLabel
        textFormat: Text.PlainText
        // A model-scoped window is titled after its model, and those names run
        // long enough to reach the percentage, so the title gives way first.
        text: limitRow.window ? limitRow.window.title : ""
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
        anchors.left: parent.left
        anchors.right: limitValue.left
        anchors.rightMargin: Style.spacing.sm
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        id: limitValue
        textFormat: Text.PlainText
        text: {
          if (!limitRow.window) return "—"
          if (limitRow.window.percent >= 0) return Math.round(limitRow.window.percent * 100) + "%"
          if (limitRow.window.remaining !== undefined) return usage.formatTokenCount(limitRow.window.remaining) + " left"
          return "—"
        }
        color: limitRow.alarming ? root.urgent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    Meter {
      visible: limitRow.window && limitRow.window.percent >= 0
      width: parent.width
      value: limitRow.window ? limitRow.window.percent : -1
      alarming: limitRow.alarming
    }

    Text {
      id: resetText
      textFormat: Text.PlainText
      visible: text !== ""
      width: parent.width
      text: {
        var parts = []
        if (limitRow.window && limitRow.window.used !== undefined && limitRow.window.limit !== undefined) {
          parts.push(usage.formatTokenCount(limitRow.window.used) + " / " + usage.formatTokenCount(limitRow.window.limit) + " used")
        } else if (limitRow.window && limitRow.window.remaining !== undefined && limitRow.window.percent >= 0) {
          parts.push(usage.formatTokenCount(limitRow.window.remaining) + " remaining")
        }
        var remainingMs = root.resetMsFor(limitRow.window)
        if (remainingMs > 0) {
          parts.push("Resets in " + root.formatDuration(remainingMs))
        } else if (limitRow.expired) {
          parts.push("Has reset since this was measured")
        }
        if (limitRow.window && limitRow.window.status) {
          parts.push(limitRow.window.status)
        }
        return parts.join(" · ")
      }
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // One catalog model this PC can run: maker's mark, name, a Recommended chip
  // on the engine's best pick, and its memory, speed, context and download.
  // Hover names the command that downloads and starts it.
  component LocalModelRow: Item {
    id: localRow
    property var line: ({})

    implicitHeight: Math.max(localMark.height, localText.implicitHeight) + Style.spacing.sm

    Image {
      id: localMark
      property var candidates: root.iconCandidatesForProvider({ providerId: String(localRow.line.vendor || "local") }, root.surface)
        .concat(root.iconCandidatesForProvider({ providerId: "local" }, root.surface))
      property string candidatesKey: candidates.join("\n")
      property int candidateIndex: 0
      onCandidatesKeyChanged: candidateIndex = 0

      width: Style.font.body
      height: Style.font.body
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      source: candidateIndex < candidates.length ? candidates[candidateIndex] : ""
      sourceSize.width: Style.font.body * 2
      sourceSize.height: Style.font.body * 2
      fillMode: Image.PreserveAspectFit
      onStatusChanged: {
        if (status !== Image.Error || candidateIndex >= candidates.length) return
        var keyAtError = candidatesKey
        var indexAtError = candidateIndex
        Qt.callLater(function() {
          if (candidatesKey !== keyAtError) return
          if (candidateIndex !== indexAtError) return
          candidateIndex++
        })
      }
    }

    Column {
      id: localText
      anchors.left: localMark.right
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Row {
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: String(localRow.line.name || "")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        Rectangle {
          visible: localRow.line.best === true
          anchors.verticalCenter: parent.verticalCenter
          radius: height / 2
          color: root.alpha(root.foreground, 0.10)
          implicitWidth: bestLabel.implicitWidth + Style.space(12)
          implicitHeight: bestLabel.implicitHeight + Style.space(4)

          Text {
            id: bestLabel
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "Recommended"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: text !== ""
        width: parent.width
        text: root.localModelFacts(localRow.line)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    MouseArea {
      id: localHover
      anchors.fill: parent
      hoverEnabled: true
    }

    PanelToolTip {
      visible: localHover.containsMouse
      text: localRow.line.installed ? "omarchy models start " + localRow.line.id : "omarchy models use " + localRow.line.id
    }
  }

  // One harness in the settings list: mark and name on the left, the on/off
  // switch on the right. The row owns the click so the whole line is a hit
  // target, and the switch stays a pure indicator of the effective state.
  component HarnessRow: Item {
    id: harnessRow
    property string providerId: ""
    property string displayName: ""
    property bool checked: true
    signal toggled()

    implicitHeight: Math.max(rowMark.height, rowLabel.implicitHeight, rowSwitch.implicitHeight) + Style.spacing.md

    Rectangle {
      anchors.fill: parent
      radius: Style.cornerRadius
      color: root.alpha(root.foreground, rowHover.containsMouse ? 0.08 : 0.04)
    }

    Image {
      id: rowMark
      // Provider objects are rebuilt every refresh; a stub with just the id
      // is enough for the shared candidate walker.
      property var candidates: root.iconCandidatesForProvider({ providerId: harnessRow.providerId }, root.surface)
      property string candidatesKey: candidates.join("\n")
      property int candidateIndex: 0
      onCandidatesKeyChanged: candidateIndex = 0

      width: Style.font.body
      height: Style.font.body
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      source: candidateIndex < candidates.length ? candidates[candidateIndex] : ""
      sourceSize.width: Style.font.body * 2
      sourceSize.height: Style.font.body * 2
      fillMode: Image.PreserveAspectFit
      // Same deferred, epoch-guarded walk as the hero mark: a stale step from
      // a previous candidate list must not skip this walk's next candidate.
      onStatusChanged: {
        if (status !== Image.Error || candidateIndex >= candidates.length) return
        var keyAtError = candidatesKey
        var indexAtError = candidateIndex
        Qt.callLater(function() {
          if (candidatesKey !== keyAtError) return
          if (candidateIndex !== indexAtError) return
          candidateIndex++
        })
      }
    }

    Text {
      anchors.centerIn: rowMark
      visible: rowMark.status !== Image.Ready
      textFormat: Text.PlainText
      text: harnessRow.displayName.slice(0, 1)
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }

    Text {
      id: rowLabel
      textFormat: Text.PlainText
      text: harnessRow.displayName
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
      anchors.left: rowMark.right
      anchors.leftMargin: Style.space(8)
      anchors.right: rowSwitch.left
      anchors.rightMargin: Style.spacing.sm
      anchors.verticalCenter: parent.verticalCenter
    }

    ToggleSwitch {
      id: rowSwitch
      checked: harnessRow.checked
      interactive: false
      cursorRing: false
      foreground: root.foreground
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
    }

    MouseArea {
      id: rowHover
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: harnessRow.toggled()
    }
  }

  // Rounded track showing the percentage of the allowance used.
  component Meter: Item {
    id: meter
    property real value: -1
    property bool alarming: false
    property real thickness: Math.max(Style.space(4), Math.round(Style.spacing.controlHeight * 0.14))

    implicitHeight: thickness

    Rectangle {
      id: meterTrack
      anchors.fill: parent
      radius: height / 2
      color: root.track
    }

    Rectangle {
      anchors.left: meterTrack.left
      anchors.verticalCenter: meterTrack.verticalCenter
      height: meterTrack.height
      radius: meterTrack.radius
      width: meterTrack.width * root.clamp(meter.value, 0, 1)
      color: meter.alarming ? root.urgent : root.foreground

      Behavior on width {
        NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
      }
    }

  }

  // A period summary card: period title, token caption, the total, and the
  // observed-subtotal note. Today carries the accent fill so the current
  // period reads first; Last 7 Days stays quiet.
  component UsageCard: BorderSurface {
    id: usageCard
    property string title: ""
    property real value: 0
    // The mock's longer "observed subtotal" phrasing overflows the card at
    // large font bases; these two words carry the same provenance note.
    property string note: "Partial · observed"
    property bool highlighted: false

    implicitHeight: cardBody.implicitHeight + Style.space(14) * 2
    color: root.alpha(root.foreground, usageCard.highlighted ? 0.11 : 0.035)
    borderSpec: Border.flat(root.alpha(root.foreground, usageCard.highlighted ? 0.25 : 0.08), 1)
    radius: Style.cornerRadius

    Column {
      id: cardBody
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(6)

      Item {
        width: parent.width
        implicitHeight: Math.max(cardTitle.implicitHeight, cardCaption.implicitHeight)

        Text {
          id: cardTitle
          textFormat: Text.PlainText
          text: usageCard.title
          width: cardCaption.visible
            ? Math.max(0, parent.width - cardCaption.implicitWidth - Style.space(4))
            : parent.width
          elide: Text.ElideRight
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          id: cardCaption
          textFormat: Text.PlainText
          text: "TOKENS"
          // Three cards share the row; drop the caption before the title elides.
          visible: cardTitle.implicitWidth + implicitWidth + Style.space(4) <= parent.width
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      Text {
        textFormat: Text.PlainText
        text: usage.formatTokenCount(usageCard.value)
        width: parent.width
        elide: Text.ElideRight
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.display
        font.bold: true
      }

      Text {
        textFormat: Text.PlainText
        text: usageCard.note
        width: parent.width
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        elide: Text.ElideRight
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  // One column of the daily activity chart: the token count rides just above
  // its bar, the weekday and date sit below. Today is picked out in full
  // foreground so the week reads as a run-up to right now; a quiet day keeps
  // a baseline stub instead of a bar and label.
  component DayColumn: Item {
    id: dayColumn
    property var day: null
    property real peak: 1
    property bool today: false

    readonly property real value: dayColumn.day ? Number(dayColumn.day.messageCount || 0) : 0
    readonly property real ratio: dayColumn.peak > 0
      ? root.clamp(dayColumn.value / dayColumn.peak, 0, 1)
      : 0
    readonly property real barMax: Style.space(76)
    readonly property real barWidth: Math.max(Style.space(10),
      Math.min(Math.round(dayColumn.width * 0.5), Style.space(28)))
    readonly property real barHeight: dayColumn.value > 0
      ? Math.max(Style.space(4), Math.round(dayColumn.ratio * dayColumn.barMax))
      : Style.space(2)
    readonly property real valueRowHeight: Math.round(Style.font.caption * 1.6)
    readonly property real labelGap: Style.space(6)

    implicitHeight: valueRowHeight + labelGap + barMax + labelGap + labelBlock.implicitHeight

    Text {
      id: valueText
      textFormat: Text.PlainText
      text: dayColumn.value > 0 ? usage.formatTokenCount(dayColumn.value) : ""
      color: dayColumn.today ? root.foreground : root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      anchors.horizontalCenter: parent.horizontalCenter
      // Sits just above its bar's top, like the bar grew into its label.
      y: Math.max(0, bar.y - height - Style.space(3))
    }

    Rectangle {
      id: bar
      width: dayColumn.barWidth
      height: dayColumn.barHeight
      radius: Math.min(Style.space(3), Math.round(height / 2))
      color: dayColumn.today ? root.foreground
        : dayColumn.value > 0 ? root.alpha(root.foreground, 0.32)
        : root.alpha(root.foreground, 0.10)
      anchors.horizontalCenter: parent.horizontalCenter
      y: parent.height - labelBlock.implicitHeight - dayColumn.labelGap - height

      Behavior on height {
        NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
      }
    }

    Column {
      id: labelBlock
      width: parent.width
      anchors.bottom: parent.bottom
      spacing: 0

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.dayLabel(dayColumn.day ? dayColumn.day.date : "", dayColumn.today)
        color: dayColumn.today ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: dayColumn.today
        horizontalAlignment: Text.AlignHCenter
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.dayOfMonth(dayColumn.day ? dayColumn.day.date : "")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        horizontalAlignment: Text.AlignHCenter
      }
    }

    MouseArea {
      id: dayHover
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.NoButton
    }

    PanelToolTip {
      visible: dayHover.containsMouse
      text: root.dayTooltip(dayColumn.day, dayColumn.today)
      fontFamily: root.fontFamily
    }
  }

  // Model rows read as a table: the share bar fills the row behind the label
  // instead of stacking under it, which keeps the whole dashboard on one screen.
  component ModelRow: Item {
    id: modelRow
    property var row: null
    property real share: 0

    implicitHeight: modelName.implicitHeight + Style.space(18)

    Rectangle {
      anchors.fill: parent
      radius: Style.cornerRadius
      color: root.alpha(root.foreground, 0.05)
    }

    Rectangle {
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: parent.width * root.clamp(modelRow.share, 0, 1)
      radius: Style.cornerRadius
      color: root.alpha(root.foreground, 0.08)

      Behavior on width {
        NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
      }
    }

    Text {
      id: modelName
      textFormat: Text.PlainText
      text: modelRow.row ? modelRow.row.name : ""
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.right: modelTokens.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      id: modelTokens
      textFormat: Text.PlainText
      text: modelRow.row ? usage.formatTokenCount(modelRow.row.total) : ""
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
    }

    MouseArea {
      id: modelHover
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.NoButton
    }

    ModelBreakdownCard {
      visible: modelHover.containsMouse
      row: modelRow.row
    }
  }

  // The hover card for a model row: the model's token buckets as a small
  // labelled box on the shared tooltip surface. It lifts above the row so
  // rows near the bottom of the dashboard never push it past the panel edge.
  component ModelBreakdownCard: ToolTip {
    id: breakdown

    property var row: null

    readonly property var entries: root.modelBreakdownRows(row)
    readonly property color entryColor: Color.tooltip.text
    readonly property color entryDim: root.alpha(entryColor, 0.8)

    delay: 400
    padding: 0
    leftPadding: Style.spacing.controlPaddingX
    rightPadding: Style.spacing.controlPaddingX
    topPadding: Style.spacing.controlPaddingY + Style.space(2)
    bottomPadding: Style.spacing.controlPaddingY + Style.space(2)

    // Flush with the row's left edge, lifted just above it. The width is
    // fixed rather than content-implied, so the value column never shifts
    // between models; the card narrows only if the panel itself is narrower.
    x: 0
    y: -implicitHeight - Style.space(4)
    width: Math.min(parent ? parent.width : Style.space(190), Style.space(190))

    background: BorderSurface {
      color: Color.tooltip.background
      borderSpec: Border.localOrSurfaceSpec("tooltip", "border", Color.tooltip.border, Color.tooltip.border, Style.normalBorderWidth)
      radius: Style.cornerRadius
    }

    contentItem: Column {
      id: cardBody
      spacing: Style.space(4)

      Text {
        textFormat: Text.PlainText
        text: "TOKENS BY MODEL"
        width: cardBody.width
        color: breakdown.entryColor
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: Style.space(1)
        elide: Text.ElideRight
      }

      Repeater {
        model: breakdown.entries

        Item {
          required property var modelData

          width: cardBody.width
          implicitWidth: glyphText.width + Style.space(6) + labelText.implicitWidth
            + Style.space(12) + valueText.implicitWidth
          implicitHeight: Math.max(glyphText.implicitHeight, labelText.implicitHeight, valueText.implicitHeight)

          Text {
            id: glyphText
            textFormat: Text.PlainText
            text: modelData.glyph
            width: Style.space(14)
            color: breakdown.entryDim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            id: labelText
            textFormat: Text.PlainText
            text: modelData.label
            color: breakdown.entryDim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
            anchors.left: glyphText.right
            anchors.leftMargin: Style.space(6)
            anchors.right: valueText.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            id: valueText
            textFormat: Text.PlainText
            text: modelData.value > 0 ? usage.formatTokenCount(modelData.value) : "—"
            color: breakdown.entryColor
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: true
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
          }
        }
      }
    }
  }
}
