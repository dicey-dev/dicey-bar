// Pure helpers for the notification island. Works both with the temporary
// built-in NotificationDaemon (when omarchy.notifications is disabled) and
// with the read-only host snapshot (~/.local/state/omarchy/notifications/live.json).
.pragma library

var MAX_FILE_CHARS = 4 * 1024 * 1024
var MAX_CONFIG_CHARS = 512 * 1024
var MAX_ROWS = 100
var MAX_APP = 64
var MAX_SOURCE = 128
var MAX_SUMMARY = 160
var MAX_BODY = 320
var KEY = /^[A-Za-z0-9_-]{1,120}$/
var ICON_NAME = /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$/
// A row this much older than its arrival is a restore or replay, not news.
var MAX_AGE_SECONDS = 15
var CRITICAL = 2
// Active notifications the island keeps while open (newest first) without
// silently dropping older cards after a tiny cap.
var MAX_STACK = MAX_ROWS
// Physical cards shown peeking behind the lead card in compact stack mode.
var MAX_PEEK = 2
// Popup widths (scaled by Style and clamped to screen width).
var SINGLE_WIDTH = 620
var STACK_WIDTH = 640
var EXPANDED_WIDTH = 680
var EMPTY_WIDTH = 420
var SCREEN_MARGIN = 40
var MAX_STAGGER_CARDS = 6
var STAGGER_IN_MS = 75
var STAGGER_OUT_MS = 55
var GROUP_STAGGER_IN_MS = 60
var GROUP_THRESHOLD = 2
var MAX_GROUP_KEY = 128
var MAX_CODE = 64

// Plain, single-line text: control and bidi-override characters go, runs of
// whitespace collapse, and the result is bounded. Markup stays literal because
// every sink is Text.PlainText.
function clean(value, limit) {
  var text = typeof value === "string" ? value : ""
  if (text.length > limit * 8) text = text.slice(0, limit * 8)
  text = text.replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]+/g, " ")
  text = text.replace(/\s+/g, " ").trim()
  if (text.length > limit) text = text.slice(0, limit - 1).replace(/\s+$/, "") + "…"
  return text
}

// Notification bodies may carry simple markup (the summary may not). The
// island shows it as plain text: tags go, the basic entities decode, and the
// result is still only ever drawn with Text.PlainText.
function plainBody(value) {
  var text = typeof value === "string" ? value.slice(0, MAX_BODY * 8) : ""
  return text.replace(/<[^>]*>/g, "")
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, "\"")
    .replace(/&#39;|&apos;/g, "'").replace(/&amp;/g, "&")
}

function number(value, fallback) {
  return typeof value === "number" && isFinite(value) ? value : fallback
}

// One notification row, or null when it has no usable identity or text.
function row(entry) {
  if (!entry || typeof entry !== "object" || Array.isArray(entry)) return null
  var key = typeof entry.key === "string" ? entry.key : ""
  if (!KEY.test(key)) return null
  var out = {
    key: key,
    app: clean(entry.app, MAX_APP),
    source: clean(entry.source, MAX_SOURCE),
    groupKey: clean(entry.groupKey, MAX_GROUP_KEY),
    appIcon: typeof entry.appIcon === "string" && ICON_NAME.test(entry.appIcon) ? entry.appIcon : "",
    summary: clean(entry.summary, MAX_SUMMARY),
    body: clean(plainBody(entry.body), MAX_BODY),
    code: clean(entry.code, MAX_CODE),
    sticky: entry.sticky === true,
    transient: entry.transient === true,
    urgency: Math.max(0, Math.min(CRITICAL, Math.round(number(entry.urgency, 1)))),
    ts: Math.max(0, number(entry.ts, 0))
  }
  if (!out.summary && !out.body) return null
  return out
}

// The snapshot's rows, oldest first. Anything but a bounded array is nothing.
function parseLive(text) {
  var raw = typeof text === "string" ? text : ""
  if (!raw.trim() || raw.length > MAX_FILE_CHARS) return []
  var value
  try { value = JSON.parse(raw) } catch (e) { return [] }
  if (!Array.isArray(value)) return []
  var out = []
  var start = Math.max(0, value.length - MAX_ROWS)
  for (var i = start; i < value.length; i++) {
    var parsed = row(value[i])
    if (parsed) out.push(parsed)
  }
  return out
}

// True only when shell.json explicitly lists omarchy.notifications under
// disabledPlugins. Failing closed prevents a second NotificationServer from
// colliding with the host daemon when shell.json is absent or malformed.
function hostNotificationsDisabled(shellJsonText) {
  var config = parseShellConfig(shellJsonText)
  if (!config) return false
  var disabled = config.disabledPlugins
  if (!Array.isArray(disabled)) return false
  for (var i = 0; i < disabled.length; i++) {
    if (String(disabled[i] || "") === "omarchy.notifications") return true
  }
  return false
}

function parseShellConfig(shellJsonText) {
  var raw = typeof shellJsonText === "string" ? shellJsonText : ""
  if (!raw.trim() || raw.length > MAX_CONFIG_CHARS) return null
  var config
  try { config = JSON.parse(raw) } catch (e) { return null }
  if (!config || typeof config !== "object" || Array.isArray(config)) return null
  return config
}

// True when shell.json selects `pluginId` as the active bar (bar.id).
function barSelected(shellJsonText, pluginId) {
  var id = String(pluginId || "")
  if (!id) return false
  var config = parseShellConfig(shellJsonText)
  if (!config || !config.bar || typeof config.bar !== "object" || Array.isArray(config.bar))
    return false
  return String(config.bar.id || "") === id
}

function revisionOf(item) {
  return String(item.ts) + "\n" + item.summary + "\n" + item.body + "\n" + String(item.urgency)
}

function keysOf(rows) {
  var keys = {}
  for (var i = 0; i < rows.length; i++) keys[rows[i].key] = revisionOf(rows[i])
  return keys
}

// What a fresh snapshot means for the island. `seen` is null before the first
// read: whatever is already on screen when the bar starts is not news.
// Returns { seen, fresh, show }: fresh is every unseen or replaced recent row,
// oldest first, and show is the newest of them or null.
function arrivals(seen, rows, nowSeconds) {
  var next = keysOf(rows)
  if (!seen) return { seen: next, fresh: [], show: null }
  var fresh = []
  for (var i = 0; i < rows.length; i++) {
    var candidate = rows[i]
    if (seen[candidate.key] === next[candidate.key]) continue
    if (nowSeconds - candidate.ts > MAX_AGE_SECONDS) continue
    fresh.push(candidate)
  }
  return { seen: next, fresh: fresh, show: fresh.length ? fresh[fresh.length - 1] : null }
}

// The open island's stack, newest first: fresh rows (oldest first) go on top
// of what it already holds, each key once, up to MAX_STACK active rows.
function stacked(stack, fresh) {
  var out = []
  var keys = Object.create(null)
  var incoming = (fresh || []).slice().reverse().concat(stack || [])
  for (var i = 0; i < incoming.length && out.length < MAX_STACK; i++) {
    var item = incoming[i]
    if (!item || !item.key || keys[item.key]) continue
    keys[item.key] = true
    out.push(item)
  }
  return out
}

// Drop a closed/dismissed notification by key, preserving newest-first order.
function removeKey(stack, key) {
  return stack.filter(function(item) { return item.key !== key })
}

// Keep the open stack in display order, using the host's latest live rows.
function reconcileStack(stack, rows) {
  var byKey = Object.create(null)
  for (var i = 0; i < rows.length; i++) byKey[rows[i].key] = rows[i]
  return stack.map(function(item) { return byKey[item.key] }).filter(Boolean)
}

function activeCount(stack) {
  return Array.isArray(stack) ? stack.length : 0
}

function moreCount(stack) {
  return Math.max(0, activeCount(stack) - 1)
}

function hasKey(stack, key) {
  if (!Array.isArray(stack) || !key) return false
  for (var i = 0; i < stack.length; i++) {
    if (stack[i] && stack[i].key === key) return true
  }
  return false
}

// Logical display mode for the island.
function modeFor(open, count, expanded, panelMode) {
  if (!open) return "closed"
  if (panelMode) return count <= 0 ? "empty" : "open"
  if (count <= 0) return "closed"
  if (count === 1) return "single"
  return expanded ? "open" : "stack"
}

// Stable grouping key for collapsing repeated messages from the same sender.
function groupIdFor(item) {
  if (!item) return ""
  var explicit = clean(item.groupKey, MAX_GROUP_KEY).toLowerCase()
  if (explicit) return explicit
  return senderLabel(item).toLowerCase()
}

// Build flat, equi-width waterfall entries. Groups with >= GROUP_THRESHOLD
// items render as a single stacked card when collapsed and unfold into
// individual full-width cards when expanded. The lead slot retains its stable
// `"group:" + id` identity across expand/collapse so ListView never recreates
// card #0 during group transitions.
function displayEntries(stack, expandedGroups, bottom) {
  if (!Array.isArray(stack) || stack.length === 0) return []
  var expanded = expandedGroups && typeof expandedGroups === "object" ? expandedGroups : {}
  var buckets = Object.create(null)
  var order = []
  for (var i = 0; i < stack.length; i++) {
    var item = stack[i]
    if (!item || !item.key) continue
    var gid = groupIdFor(item) || item.key
    if (!buckets[gid]) {
      buckets[gid] = []
      order.push(gid)
    }
    buckets[gid].push(item)
  }

  var out = []
  for (var o = 0; o < order.length; o++) {
    var id = order[o]
    var members = buckets[id]
    if (members.length >= GROUP_THRESHOLD && !expanded[id]) {
      out.push({
        kind: "group",
        id: "group:" + id,
        itemKey: members[0].key,
        groupId: id,
        item: members[0],
        items: members,
        groupCount: members.length,
        groupExpanded: false,
        isGroupLead: true,
        groupMemberIndex: 0
      })
    } else if (members.length >= GROUP_THRESHOLD) {
      for (var m = 0; m < members.length; m++) {
        out.push({
          kind: "card",
          id: m === 0 ? ("group:" + id) : ("card:" + members[m].key),
          itemKey: members[m].key,
          groupId: id,
          item: members[m],
          items: members,
          groupCount: members.length,
          groupExpanded: true,
          isGroupLead: m === 0,
          groupMemberIndex: m
        })
      }
    } else {
      out.push({
        kind: "card",
        id: "card:" + members[0].key,
        itemKey: members[0].key,
        groupId: id,
        item: members[0],
        items: members,
        groupCount: 1,
        groupExpanded: false,
        isGroupLead: false,
        groupMemberIndex: 0
      })
    }
  }
  return bottom ? out.reverse() : out
}

// Intra-group spacing is tighter than inter-group spacing so expanded members
// visually belong together without needing a heavy nested box.
function gapAfter(entry, nextEntry, intraGap, interGap) {
  if (!entry || !nextEntry) return 0
  if (entry.groupExpanded && nextEntry.groupExpanded && entry.groupId && entry.groupId === nextEntry.groupId)
    return intraGap
  return interGap
}

// Master reversible timeline helpers (linear p in [0, 1] -> per-track eased progress).
function clamp01(v) {
  var n = number(v, 0)
  return n < 0 ? 0 : (n > 1 ? 1 : n)
}

function segment(p, start, end) {
  if (end <= start) return p >= end ? 1 : 0
  return clamp01((p - start) / (end - start))
}

function easeOutCubic(t) {
  var c = clamp01(t)
  return 1 - Math.pow(1 - c, 3)
}

function anchorProgress(p) {
  return easeOutCubic(segment(p, 0.0, 0.65))
}

function backdropProgress(p) {
  return easeOutCubic(segment(p, 0.0, 0.55))
}

function dockProgress(p) {
  return easeOutCubic(segment(p, 0.68, 1.0))
}

function cardProgress(p, visibleRank) {
  var rank = Math.max(0, Math.min(Math.round(number(visibleRank, 0)), 5))
  var delay = rank * 0.065
  return easeOutCubic(segment(p, 0.12 + delay, 0.64 + delay))
}

function clockContentOpacity(p) {
  return 1 - easeOutCubic(segment(p, 0.0, 0.32))
}

function meniscusOpacity(p) {
  return 1 - easeOutCubic(segment(p, 0.0, 0.25))
}

// Resolve stable keyboard focus identity across group collapse or card removal.
function resolveFocusId(entries, currentId, fallbackIndex, collapsedGroupId) {
  if (!Array.isArray(entries) || entries.length === 0) return ""
  if (currentId) {
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].id === currentId) return currentId
    }
  }
  if (collapsedGroupId) {
    var leadId = "group:" + collapsedGroupId
    for (var g = 0; g < entries.length; g++) {
      if (entries[g].id === leadId) return leadId
    }
  }
  var idx = Math.max(0, Math.min(entries.length - 1, Math.round(number(fallbackIndex, 0))))
  return entries[idx].id
}

function unseenCount(stack, seenKeys) {
  if (!Array.isArray(stack) || stack.length === 0) return 0
  var seen = seenKeys && typeof seenKeys === "object" ? seenKeys : {}
  var count = 0
  for (var i = 0; i < stack.length; i++) {
    var item = stack[i]
    if (item && item.key && !seen[item.key]) count++
  }
  return count
}

function hasCriticalUnseen(stack, seenKeys) {
  if (!Array.isArray(stack) || stack.length === 0) return false
  var seen = seenKeys && typeof seenKeys === "object" ? seenKeys : {}
  for (var i = 0; i < stack.length; i++) {
    var item = stack[i]
    if (item && item.key && !seen[item.key] && item.urgency === CRITICAL) return true
  }
  return false
}

// Width fraction (0..1) for the center island's 2px meniscus highlight bar.
function meniscusFraction(count) {
  var n = Math.max(0, Math.round(number(count, 0)))
  if (n <= 0) return 0
  return Math.min(n, 6) / 6
}

function isEphemeral(entry) {
  if (!entry) return false
  if (entry.transient === true) return true
  var app = String(entry.app || "")
  return app === "notify-send" || app === "omarchy-action"
}

function removeKeys(stack, keys) {
  if (!Array.isArray(stack) || !Array.isArray(keys) || keys.length === 0) return stack || []
  var drop = Object.create(null)
  for (var i = 0; i < keys.length; i++) drop[String(keys[i] || "")] = true
  return stack.filter(function(item) { return item && !drop[item.key] })
}

// Responsive target width for single (620), compact stack (640), and expanded
// waterfall (680), scaled by Style and clamped inside the monitor width.
function targetWidth(mode, collapsedWidth, availableWidth, scale) {
  var minW = Math.max(1, number(collapsedWidth, 1))
  if (mode === "closed") return Math.round(minW)
  var s = number(scale, 1)
  if (s <= 0) s = 1
  var base = SINGLE_WIDTH
  if (mode === "open") base = EXPANDED_WIDTH
  else if (mode === "stack") base = STACK_WIDTH
  else if (mode === "empty") base = EMPTY_WIDTH
  var desired = base * s
  var avail = number(availableWidth, desired + SCREEN_MARGIN * s)
  var maxW = Math.max(minW, avail - SCREEN_MARGIN * s)
  return Math.round(Math.max(minW, Math.min(desired, maxW)))
}

// Tail cards behind the anchored newest card. On top bars they flow downward
// newest-first (index 1..n-1). On bottom bars the newest card is anchored at
// the bottom edge, so older cards stack upward above it (index n-1..1 top to
// bottom, keeping index 1 directly above the anchored newest card).
function tailForDisplay(stack, bottom) {
  if (!Array.isArray(stack) || stack.length <= 1) return []
  var tail = stack.slice(1)
  return bottom ? tail.reverse() : tail
}

// Unique queued sender names for the compact stack affordance rail.
function moreSendersLabel(stack, maxNames) {
  if (!Array.isArray(stack) || stack.length <= 1) return ""
  var limit = Math.max(1, Math.round(number(maxNames, 3)))
  var seen = Object.create(null)
  var names = []
  for (var i = 1; i < stack.length && names.length < limit; i++) {
    var label = senderLabel(stack[i])
    if (!label || seen[label]) continue
    seen[label] = true
    names.push(label)
  }
  return names.join(" · ")
}

// Compact relative timestamp ("now", "2m", "1h", "1d").
function ageLabel(ts, nowSeconds) {
  var stamp = number(ts, 0)
  var now = number(nowSeconds, 0)
  if (stamp <= 0 || now <= 0) return ""
  var diff = Math.max(0, Math.floor(now - stamp))
  if (diff < 60) return "now"
  if (diff < 3600) return Math.floor(diff / 60) + "m"
  if (diff < 86400) return Math.floor(diff / 3600) + "h"
  return Math.floor(diff / 86400) + "d"
}

// Stagger delay (ms) for cascading tail cards: outward in order from the
// anchored card on expand, and reverse order (furthest first) on collapse.
function staggerDelay(distFromAnchor, count, expanding) {
  var total = Math.max(0, Math.round(number(count, 0)))
  if (total <= 1) return 0
  var cappedCount = Math.min(total, MAX_STAGGER_CARDS)
  var idx = Math.max(0, Math.min(Math.round(number(distFromAnchor, 0)), cappedCount - 1))
  if (expanding) return idx * STAGGER_IN_MS
  return Math.max(0, cappedCount - 1 - idx) * STAGGER_OUT_MS
}

// The row the host's "latest toast" IPC would target, as far as the snapshot
// knows: its newest row.
function newestKey(rows) {
  return rows.length ? rows[rows.length - 1].key : ""
}

// Whether "invoke the newest toast" would reach the island's row: it is the
// snapshot's newest, and the host shows exactly the rows the snapshot holds.
function mayActivate(rows, key, hostCount) {
  return !!key && newestKey(rows) === key && hostCount === rows.length
}

// How long the island stays open.
function holdMs(urgency) {
  if (urgency === CRITICAL) return 8000
  if (urgency === 0) return 4000
  return 5500
}

// Icon-theme names worth looking up for a row, best first.
function iconNames(item) {
  if (!item) return []
  var names = []
  var source = String(item.source || "")
  var app = String(item.app || "")
  var sourceSlug = source.toLowerCase().replace(/[^a-z0-9._-]+/g, "-").replace(/^[-.]+|[-.]+$/g, "")
  var slug = app.toLowerCase().replace(/[^a-z0-9._-]+/g, "-").replace(/^[-.]+|[-.]+$/g, "")
  var candidates = [item.appIcon, source, sourceSlug, app, slug]
  for (var i = 0; i < candidates.length; i++) {
    var name = String(candidates[i] || "")
    if (ICON_NAME.test(name) && names.indexOf(name) < 0) names.push(name)
  }
  return names
}

// Display label for the sender line: lifted web/app source when present, else app name.
function senderLabel(item) {
  if (!item) return ""
  return item.source || item.app || "Notification"
}

// The headline: summary, or the body when the sender sent no summary.
function headline(item) {
  if (!item) return ""
  return item.summary || item.body
}

// The second line, never a repeat of the headline.
function detail(item) {
  if (!item || !item.summary) return ""
  return item.body
}
