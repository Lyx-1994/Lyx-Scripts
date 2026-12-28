-- Panels: toolbar, inspector, status bar, menus, settings, shortcuts
local R = reaper
local U, C, M, O, A, S = require("ui"), require("curve"), require("model"), require("ops"), require("app"), require("sound")
local K, X, T, N, Q = require("canvas"), require("shape"), require("tools"), require("actions"), require("probe")
local I, sz = U.I, U.sz
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local P = {}

local function at(x, y) I.SetCursorScreenPos(U.ctx, x, y) end
local function key(id) return N.by[id].key end
local function act_btn(id, o) -- a button for a command: name, key and hint come from it
  local a = N.by[id]
  o.tip, o.key, o.more = a.name, a.key, a.more
  if U.btn("##" .. id, o) then A.act(id) end
end

local function pct(v) return floor(v * 100 + .5) .. "%" end
local function from_pct(n) return n / 100 end

-- ── toolbar ──────────────────────────────────────────

local function shape_icon(def) -- the button shows the curve itself
  return function(dl, x, y, w, h, col)
    local a, s = {}, sz(12)
    local x0, y0 = x + (w - s) / 2, y + (h + s) / 2
    for i = 0, 12 do a[i * 2 + 1], a[i * 2 + 2] = x0 + s * i / 12, y0 - s * C.ease(def.s, i / 12, 0) end
    I.DrawList_AddPolyline(dl, R.new_array(a), col, 0, sz(1.5))
  end
end
local SHAPE_DRAW = {}
for i, s in ipairs(C.SHAPES) do SHAPE_DRAW[i] = shape_icon(s) end

-- a note with its points: spread out = stretched along, staying put = only longer
local function tail_icon(dots, arrow)
  return function(dl, x, y, w, h, col)
    local x0, cy, s = x + w / 2 - sz(9), y + h / 2, sz(1)
    I.DrawList_AddRect(dl, x0, cy - 4.5 * s, x0 + (arrow and 11 or 18) * s, cy + 4.5 * s, col, 2 * s, 0, 1.3 * s)
    for _, d in ipairs(dots) do I.DrawList_AddCircleFilled(dl, x0 + d * s, cy, 1.4 * s, col) end
    if arrow then
      I.DrawList_AddLine(dl, x0 + 11 * s, cy, x0 + 18 * s, cy, col, 1.3 * s)
      I.DrawList_AddTriangleFilled(dl, x0 + 15.5 * s, cy - 3 * s, x0 + 15.5 * s, cy + 3 * s, x0 + 19 * s, cy, col)
    end
  end
end
local TAIL = { { id = "stretch", name = "Stretch", draw = tail_icon({ 4, 9, 14 }) }, { id = "lengthen", name = "Lengthen", draw = tail_icon({ 3, 5.6, 8.2 }, true) } }

function P.scale_label()
  local p = A.prefs
  local s = O.NAMES[p.key + 1] .. " " .. O.SCALES[p.gamut].name
  if p.tuning ~= 1 then s = s .. "  ·  " .. O.TUNINGS[p.tuning].name end
  return s
end

local function scale_popup()
  local p, C_ = A.prefs, U.C
  local ctx = U.ctx
  local items = {}
  for i = 0, 11 do items[i + 1] = { label = O.NAMES[i + 1], active = p.key == i, w = sz(28) } end
  local k = U.seg("##key", items)
  if k then A.set("key", k - 1) end
  I.Dummy(ctx, 1, sz(2))
  local x, y = I.GetCursorScreenPos(ctx)
  local w = sz(176)
  local function column(list, cur, dx, set, title)
    U.text(I.GetWindowDrawList(ctx), x + dx + sz(4), y + sz(8), C_.dim, title, 11, U.bold)
    for i, s in ipairs(list) do
      at(x + dx, y + sz(20) + (i - 1) * sz(24))
      if U.btn("##" .. title .. i, { label = s.name, kind = "ghost", active = i == cur, w = w - sz(4), h = sz(23), align = "left", fs = 12, r = 4 }) then set(i) end
    end
  end
  column(O.SCALES, p.gamut, 0, function(i) A.set("gamut", i) end, "SCALE")
  column(O.TUNINGS, p.tuning, w, function(i) A.set("tuning", i) end, "TUNING")
  at(x, y) I.Dummy(ctx, w * 2, sz(20) + #O.SCALES * sz(24))
end

local function grid_popup()
  local p, items = A.prefs, {}
  for i, g in ipairs(A.GRID) do items[i] = { label = g < 1 and string.format("%d/1", 1 / g) or "1/" .. g, active = A.g.grid == g } end
  local k = U.seg("##gridv", items)
  if k then A.set_grid(A.GRID[k]) end
  k = U.seg("##gridt", { { label = "Straight", active = A.g.trip == 0 }, { label = "Triplet", active = A.g.trip == 1, tip = "Triplet", key = key("triplet") }, { label = "Dotted", active = A.g.trip == 2 } })
  if k then A.set_grid(nil, k - 1) end
  local ch = U.checks("##gridf", { { key = "follow_grid", label = "Follow Project Grid" } }, { follow_grid = p.follow_grid })
  if ch then A.set("follow_grid", ch.follow_grid) end
end

local function follow_popup()
  local rows, st = {}, {}
  for i, id in ipairs({ "follow", "follow_grid", "follow_sel", "follow_mouse" }) do
    local a = N.by[id]
    rows[i], st[id] = { key = id, label = a.name, kb = a.key, tip = a.more }, A.prefs[id]
  end
  local ch = U.checks("##follow", rows, st)
  if ch then for id, v in pairs(ch) do A.set(id, v) end end
end

local function lanes_popup()
  local rows, st = {}, {}
  for slot = 1, 4 do rows[slot], st[slot] = { key = slot, label = A.d and K.lane_name(A.lane_in(slot)) or U.C.lane_name[slot] }, A.prefs["show" .. slot] end
  local ch = U.checks("##lanes", rows, st)
  if ch then for slot, v in pairs(ch) do A.set("show" .. slot, v) if v and A.d then A.lane = A.lane_in(slot) end end end
end

-- what a lane shows, chosen from the title on its left: its own source always comes first, then any CC
local CCS = { [1] = "Modulation", [2] = "Breath", [4] = "Foot", [5] = "Portamento Time", [7] = "Volume", [10] = "Pan", [11] = "Expression", [64] = "Sustain", [71] = "Resonance",
  [72] = "Release", [73] = "Attack", [74] = "Brightness", [91] = "Reverb", [93] = "Chorus" }
local function reserved(cc) return cc == 6 or cc == 38 or cc >= 98 and cc <= 101 or cc > 119 end -- taken by the bend range and channel mode messages
local function home_of(cc) local c = A.d.cfg return cc == c.tcc and 3 or cc == tonumber(c.press) and 2 or nil end -- the CC that already is the timbre or the pressure lane
function P.sources()
  local ctx = U.ctx
  if T.source then
    local slot, ev, found, list = T.source, A.d.ev, { [1] = false, [2] = false, [7] = false, [11] = false }, {}
    T.source = nil
    for i = 1, ev.n do if ev.s1[i] >> 4 == 0xB then found[ev.s2[i]] = true end end
    for cc in pairs(found) do if not reserved(cc) and not home_of(cc) then list[#list + 1] = cc end end
    table.sort(list)
    P.source = { slot = slot, list = list, found = found }
    for _, q in ipairs(K.lanes) do if q.slot == slot then P.source.y = q.y end end
    I.OpenPopup(ctx, "source")
  end
  local s = P.source
  if not s then return end
  I.SetNextWindowPos(ctx, K.rx, s.y, I.Cond_Appearing)
  U.popup("source", function()
    local cur = A.d.cfg.x[s.slot]
    if U.item(U.C.lane_name[s.slot], not cur) and cur then A.show(s.slot) return end
    I.Separator(ctx)
    for _, cc in ipairs(s.list) do
      if U.item("CC " .. cc .. (CCS[cc] and "   " .. CCS[cc] or ""), cur == cc, s.found[cc] and "•" or nil) and cur ~= cc then A.show(s.slot, cc) return end
    end
    I.Separator(ctx)
    local function at_most(v) return max(0, min(119, v)) end
    local v, st = U.num("##srccc", "CC", (cur or s.dv) and tostring(at_most((cur or 0) + (s.dv or 0))) or "—", { w = I.GetContentRegionAvail(ctx), px = 5 })
    if st == "drag" then s.dv = v return end
    if st then s.dv = nil end
    local cc = st == "typed" and tonumber(v) or st == "done" and (cur or 0) + v
    cc = cc and at_most(floor(cc))
    if not cc or cc == cur then return end
    if reserved(cc) then A.say("CC " .. cc .. " is reserved", true)
    elseif home_of(cc) then A.say("CC " .. cc .. " is the " .. U.C.lane_name[home_of(cc)] .. " lane", true)
    else A.show(s.slot, cc) end
  end, 5)
end

function P.toolbar(x, y, w, h)
  local ctx, Cc, p = U.ctx, U.C, A.prefs
  local dl = I.GetWindowDrawList(ctx)
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, Cc.panel)
  I.DrawList_AddLine(dl, x, y + h - 1, x + w, y + h - 1, Cc.line, 1)
  local by, cx = y + floor((h - sz(28)) / 2), x + sz(10)
  local right = x + w - sz(10)

  -- the right side first, the left gets what remains
  local function rbtn(id, icon, active, o)
    o = o or {}
    o.icon, o.active, o.kind = icon, active, o.kind or "ghost"
    right = right - (o.w or sz(30))
    at(right, by)
    o.w = o.w or sz(30)
    if N.by[id] then act_btn(id, o) elseif U.btn("##" .. id, o) then return true end
  end
  if rbtn("keys", nil, false, { label = "?", fs = 14 }) then end
  if rbtn("settings", "gear", false) then end
  rbtn("probe", "keys", Q.on)
  rbtn("inspector", "panel", p.insp)
  right = right - sz(8)
  rbtn("hear", "speaker", p.hear)
  right = right - sz(w > sz(900) and 84 or 46)
  at(right, by)
  if U.btn("##followb", { label = w > sz(900) and "Follow" or nil, icon = w <= sz(900) and "follow" or nil, arrow = true, w = sz(w > sz(900) and 78 or 42), align = "left", fs = 12, tip = "Follow" }) then I.OpenPopup(ctx, "follow") end
  I.SetNextWindowPos(ctx, right, by + sz(32), I.Cond_Appearing)
  U.popup("follow", follow_popup, 10)
  right = right - sz(8)
  if w > sz(620) then
    local on = S.perf ~= nil
    rbtn("perform", "perform", false, { label = w > sz(900) and (on and "Stop" or "Perform") or nil, w = w > sz(900) and sz(94) or sz(30), kind = on and "danger" or nil, off = not A.d })
    right = right - sz(12)
  end

  local items = {}
  for i, t in ipairs(T.TOOLS) do items[i] = { icon = t.icon, active = A.tool == t.id and not Q.on, tip = t.name, key = key("tool_" .. t.id), more = t.more, w = sz(32), is = 17 } end
  at(cx, by)
  local hit, tw = U.seg("##tools", items)
  if hit then A.act("tool_" .. T.TOOLS[hit].id) if not A.d then A.tool = T.TOOLS[hit].id end end
  cx = cx + tw + sz(10)

  if A.tool == "draw" and cx + sz(230) < right then
    local more = "Shift swaps freehand and line."
    items = { { icon = "drift", active = p.curve == 0, tip = "Freehand", more = more, w = sz(29) } }
    for i, s in ipairs(C.SHAPES) do items[i + 1] = { draw = SHAPE_DRAW[i], active = p.curve == i, tip = s.name, more = more, w = sz(29) } end
    at(cx, by)
    hit, tw = U.seg("##shape", items)
    if hit then A.set("curve", hit - 1) if hit > 1 then T.reshape(hit - 1) end end
    cx = cx + tw + sz(10)
  elseif A.tool == "smooth" and cx + sz(290) < right then
    at(cx, by + sz(2))
    local v, st = U.slider("##strength", "Strength", p.smooth, { w = sz(170), lw = sz(56), vw = sz(40), lo = .05, hi = 1, rest = .5, fmt = function(v) return floor(v * 100 + .5) .. "%" end, parse = function(n) return n / 100 end })
    if st then A.set("smooth", v) end
    cx = cx + sz(178)
    at(cx, by)
    local more = "Alt + wheel: any size, or one note value after the other."
    hit, tw = U.seg("##bsize", { { label = "Free", active = not p.brush_grid, tip = "Brush Size", more = more }, { label = p.brush_grid and K.reach_name() or "Grid", active = p.brush_grid, tip = "Brush Size", more = more, w = sz(54) } })
    if hit then A.set("brush_grid", hit == 2) end
    cx = cx + tw + sz(10)
  end

  if cx + sz(118) < right then
    at(cx, by)
    act_btn("snap", { icon = "magnet", active = p.snap, kind = "ghost", w = sz(30) })
    at(cx + sz(31), by)
    if U.btn("##grid", { label = A.grid_name(), arrow = true, w = sz(76), align = "left", fs = 12, tip = "Grid" }) then I.OpenPopup(ctx, "grid") end
    I.SetNextWindowPos(ctx, cx + sz(31), by + sz(32), I.Cond_Appearing)
    U.popup("grid", grid_popup)
    cx = cx + sz(115)
  end
  if cx + sz(172) < right then
    at(cx, by + sz(2))
    local a = N.by.quantize
    local v, st = U.slider("##quantize", "Quantize", p.quantize, { w = sz(164), lw = sz(58), vw = sz(46), lo = 0, hi = 1, rest = 1, from = 0, fmt = pct, parse = from_pct, edit = function(q) return tostring(floor(q * 100 + .5)) end, key = a.key, tip = a.more })
    if st then A.set("quantize", v) end
    cx = cx + sz(174)
  end
  if cx + sz(74) < right then
    items = {}
    for i, t in ipairs(TAIL) do items[i] = { draw = t.draw, active = p.tail == t.id, tip = t.name, more = N.by.tail.more, w = sz(32) } end
    at(cx, by)
    hit, tw = U.seg("##tail", items)
    if hit then A.set("tail", TAIL[hit].id) end
    cx = cx + tw + sz(8)
  end
  -- a group of buttons for commands
  local function group(id, list, w1, o)
    local set = {}
    for i, t in ipairs(list) do
      local a = N.by[t[1]]
      set[i] = { label = t.label, icon = t.icon, is = 17, tip = a.name, key = a.key, more = a.more, off = not A.d or t.off, w = sz(w1) }
    end
    local k, gw = U.seg(id, set, o)
    if k then A.act(list[k][1]) end
    return gw
  end
  if cx + sz(78) < right then
    at(cx, by)
    cx = cx + group("##later", { { "select_later", icon = "later" }, { "select_later_same", icon = "later_same", off = #A.sel == 0 } }, 32) + sz(8)
  end
  -- transposing sits in the middle of the window and only gives way when the left side is full; scale and lanes follow it, so nothing jumps when the tool changes
  if cx + sz(146) < right then
    local gw, none = sz(32) * 4 + sz(7), #A.sel == 0
    cx = max(cx, min(x + floor((w - gw) / 2), right - gw - sz(8)))
    at(cx, by)
    cx = cx + group("##transpose", { { "octave_down", label = "−12", off = none }, { "semi_down", label = "−1", off = none }, { "semi_up", label = "+1", off = none }, { "octave_up", label = "+12", off = none } }, 32, { fs = 11 }) + sz(8)
  end
  local label = P.scale_label()
  local lw = U.text_w(label, U.font, sz(12)) + sz(38)
  if cx + lw + sz(78) > right then label, lw = O.NAMES[p.key + 1], sz(52) end
  if cx + lw < right then
    at(cx, by)
    if U.btn("##scale", { label = label, arrow = true, w = lw, align = "left", fs = 12, tip = "Scale and Tuning", more = "Snap Pitch, note moves and new notes follow it." }) then I.OpenPopup(ctx, "scale") end
    I.SetNextWindowPos(ctx, cx, by + sz(32), I.Cond_Appearing)
    U.popup("scale", scale_popup)
    cx = cx + lw + sz(6)
  end
  if cx + sz(76) < right then
    at(cx, by)
    if U.btn("##lanesb", { label = "Lanes", arrow = true, w = sz(72), align = "left", fs = 12 }) then I.OpenPopup(ctx, "lanes") end
    I.SetNextWindowPos(ctx, cx, by + sz(32), I.Cond_Appearing)
    U.popup("lanes", lanes_popup, 10)
  end
end

-- ── inspector ──────────────────────────────────────

local heights = {}
-- one card; body asks row(h) for its next line
local function card(id, title, col, x, y, w, body)
  local ctx, Cc = U.ctx, U.C
  local open = A.prefs["card_" .. id]
  local h = open and heights[id] or 0
  local dl = I.GetWindowDrawList(ctx)
  if h > 0 then
    I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, Cc.card, sz(8))
    I.DrawList_AddRect(dl, x, y, x + w, y + h, Cc.line, sz(8), 0, 1)
  end
  local now, hh = U.card_head("##card" .. id, title, x, y, w, open, col)
  if now ~= open then A.set("card_" .. id, now) if id == "mod" and not now then N.mod.cancel() end end
  if not now then heights[id] = nil return y + hh + sz(8) end
  local cy, pad = y + hh + sz(9), sz(11)
  body(function(rh, gap) local ry = cy cy = cy + rh + (gap or sz(6)) at(x + pad, ry) return x + pad, ry, w - pad * 2 end)
  heights[id] = cy + sz(5) - y
  return y + heights[id] + sz(8)
end

-- several notes: one value when equal, else the span
local function spread(get, fmt)
  local lo, hi
  for _, n in ipairs(A.sel) do local v = get(n) lo, hi = min(lo or v, v), max(hi or v, v) end
  if not lo then return "—" end
  return lo == hi and fmt(lo) or fmt(lo) .. " – " .. fmt(hi)
end

local function pitch_of(s) -- note names or numbers
  local n = tonumber(s)
  if n then return n end
  local l, acc, oct = s:match("^%s*([A-Ga-g])([#b♯♭]*)(%-?%d+)%s*$")
  if not l then return nil end
  return ({ C = 0, D = 2, E = 4, F = 5, G = 7, A = 9, B = 11 })[l:upper()] + (acc:find("#") and 1 or 0) - (acc:find("b") and 1 or 0) + (tonumber(oct) + 1) * 12
end

-- shared field logic, always computed from the original values
local function field(id, label, text, o, f)
  o.off = #A.sel == 0
  local v, st = U.num("##" .. id, label, text, o)
  if not st then return end
  if st == "cancel" then if A.edit then A.cancel() end return end
  if st == "typed" then
    local t = o.parse and o.parse(v) or tonumber(v)
    if t then A.run(o.label, A.sel, o.expr, function(n) f(n, nil, t) end) end
    return
  end
  if not (A.edit and A.edit.field == id) then
    local e = A.begin(o.label, A.sel, o.expr)
    if not e then return end
    e.field = id
  end
  A.reset()
  for _, n in ipairs(A.edit.notes) do f(n, v) end
  A.touched()
  if st == "done" then A.finish() end
end

local function note_card(row)
  local gap = sz(6)
  local x, y, w = row(sz(26))
  local half = floor((w - gap) / 2)
  local function clamp(v, a, b) return max(a, min(b, floor(v + .5))) end
  local function pair(a, b) a(x, y, half) at(x + half + gap, y) b(x + half + gap, y, w - half - gap) end
  pair(function()
    field("pitch", "Pitch", spread(function(n) return n.pitch end, O.name), { w = half, label = "Transpose", parse = pitch_of, px = 6 }, function(n, d, v)
      if v then n.pitch = clamp(v, 0, 127) else n.pitch = clamp(n.pitch + d, 0, 127) end
    end)
  end, function()
    local function c(n) return floor((O.centre(n, K.tps(n)) - n.pitch) * 100 + .5) end
    field("cents", "Cents", spread(c, function(v) return (v > 0 and "+" or "") .. v end), { w = w - half - gap, label = "Fine tune", expr = true, px = 3, tip = "Centre", more = "Where the note sits, measured from its note number." }, function(n, d, v)
      local k = (v and v - c(n) or d) / 100
      n.l[1] = C.map(n.l[1], 0, math.huge, function(q) return q + k end)
    end)
  end)
  x, y = row(sz(26))
  pair(function()
    field("vel", "Velocity", spread(function(n) return n.vel end, tostring), { w = half, label = "Velocity", px = 2 }, function(n, d, v) n.vel = clamp(v or n.vel + d, 1, 127) end)
  end, function()
    field("rvel", "Release", spread(function(n) return n.rvel end, tostring), { w = w - half - gap, label = "Release velocity", px = 2 }, function(n, d, v) n.rvel = clamp(v or n.rvel + d, 0, 127) end)
  end)
  x, y = row(sz(26))
  local g = floor(A.span(#A.sel > 0 and A.sel[1].on or 0, A.prefs.snap and A.grid_qn() or .02) + .5)
  pair(function()
    field("start", "Start", #A.sel > 0 and T.where(A.sel[1].on) or "—", { w = half, label = "Move notes", px = 9, step = g, parse = function(s)
      local b, q, f = s:match("^%s*(%-?%d+)%.?(%d*)%.?(%d*)")
      if not b then return nil end
      local t = R.TimeMap2_beatsToTime(0, max(1, tonumber(q) or 1) - 1 + (tonumber("0." .. (f ~= "" and f or "0")) or 0), max(0, tonumber(b) - 1 - A.bar0))
      return A.tick(t) - A.sel[1].on
    end }, function(n, d, v)
      d = floor(max(-n.on, v or d) + .5)
      n.on, n.off = n.on + d, n.off + d
    end)
  end, function()
    field("len", "Length", #A.sel > 0 and string.format("%.2f", A.qn(A.sel[1].off) - A.qn(A.sel[1].on)) or "—", { w = w - half - gap, label = "Resize notes", px = 9, step = g, tip = "Length", more = "In quarter notes.", parse = function(s) local v = tonumber(s) return v and #A.sel > 0 and A.span(A.sel[1].on, v) end }, function(n, d, v)
      T.set_length(n, max(10, floor((v or n.off - n.on + d) + .5)))
    end)
  end)
end

local function ms(v) return floor(v + .5) .. " ms" end
-- a slider on the current selection's expression parameters
local function param(row, L, k, label, o)
  local x, y, w = row(sz(24), sz(1))
  o.w, o.col, o.off = w, U.C.lane[L], A.idle(L)
  o.rest = X.REST[L][k]
  local v, st = U.slider("##" .. L .. k, label, X.get(L)[k], o)
  if st then X.set(L, { [k] = v }, st) end
end
local function buttons(row, list)
  local x, y, w = row(sz(26))
  local gap = sz(5)
  local bw = floor((w - gap * (#list - 1)) / #list)
  for i, b in ipairs(list) do
    at(x + (i - 1) * (bw + gap), y)
    act_btn(b[1], { label = b[2], w = bw, h = sz(26), fs = 12, off = b.off ~= nil and b.off or #A.sel == 0 })
  end
end

local function pitch_card(row)
  param(row, 1, "centre", "Centre", { lo = -1, hi = 1, type_lo = -24, type_hi = 24, fmt = function(v) return string.format("%+d ct", floor(v * 100 + .5)) end, parse = from_pct, edit = function(v) return tostring(floor(v * 100 + .5)) end, tip = "Moves the whole curve." })
  param(row, 1, "drift", "Drift", { lo = 0, hi = 2, type_lo = -4, type_hi = 4, fmt = pct, parse = from_pct, edit = function(v) return tostring(floor(v * 100 + .5)) end, tip = "The slow part of the pitch bend, around each held pitch. 0% holds it still." })
  param(row, 1, "vib", "Vibrato", { lo = 0, hi = 2, type_lo = -4, type_hi = 8, fmt = pct, parse = from_pct, edit = function(v) return tostring(floor(v * 100 + .5)) end, tip = "The fast part of the pitch bend. Slides stay as played." })
  param(row, 1, "smooth", "Smooth", { lo = 0, hi = 200, pow = 1.6, fmt = ms, tip = "Averages the curve over this time." })
  row(sz(3), 0)
  buttons(row, { { "snap_pitch", "Snap" }, { "flatten", "Flatten" }, { "onset", "Onset" } })
end
local function level_card(L)
  return function(row)
    param(row, L, "level", "Level", { lo = 0, hi = 2, type_hi = 8, fmt = pct, parse = from_pct, edit = function(v) return tostring(floor(v * 100 + .5)) end })
    param(row, L, "offset", "Offset", { lo = -64, hi = 64, type_lo = -127, type_hi = 127, fmt = function(v) return string.format("%+d", floor(v + .5)) end })
    param(row, L, "gamma", "Curve", { lo = .3, hi = 3, pow = 1.95, fmt = function(v) return string.format("%.2f", v) end, tip = "Below 1 lifts soft playing, above 1 asks for more force." })
    param(row, L, "smooth", "Smooth", { lo = 0, hi = 200, pow = 1.6, fmt = ms, tip = "Averages the curve over this time." })
  end
end

local SYNC = { 0, 1, 2, 4, 8, 16, 3, 6, 12, 24 }
local SYNC_NAME = { [0] = "Hz", [1] = "1/1", [2] = "1/2", [4] = "1/4", [8] = "1/8", [16] = "1/16", [3] = "1/2 T", [6] = "1/4 T", [12] = "1/8 T", [24] = "1/16 T" }
local function mod_card(row)
  local p, changed = A.prefs, false
  local L, lanes = A.lane == 4 and 1 or A.lane, A.d.cfg.shown
  local col = U.C.lane[L]
  local x, y, w = row(sz(28))
  local items = {}
  for i, n in ipairs(lanes) do items[i] = { label = K.lane_name(n), active = L == n } end
  local k = U.seg("##modl", items, { w = w, fs = #lanes > 3 and 10 or nil })
  if k and lanes[k] ~= L then A.lane = lanes[k] changed = true end
  x, y, w = row(sz(28))
  items = {}
  for i, v in ipairs(C.WAVES) do
    items[i] = { active = p.lfo_wave == i, tip = v.name, draw = function(dl, bx, by, bw, bh, c)
      local a, s = {}, sz(20)
      for q = 0, 24 do a[q * 2 + 1], a[q * 2 + 2] = bx + (bw - s) / 2 + s * q / 24, by + bh / 2 - v.f(q / 24 * .999) * sz(5) end
      I.DrawList_AddPolyline(dl, R.new_array(a), c, 0, sz(1.4))
    end }
  end
  k = U.seg("##modw", items, { w = w })
  if k then A.set("lfo_wave", k) changed = true end
  local function s(id, label, o)
    local sx, sy, sw = row(sz(24), sz(1))
    o.w, o.col = o.w and o.w(sw) or sw, col
    o.rest = o.rest or A.DEFAULTS[id]
    local v, st = U.slider("##" .. id, label, p[id], o)
    if st then A.set(id, v) changed = true end
    return sx, sy, sw
  end
  local cw = sz(62)
  local function rate_mode(sx, sy, sw)
    local names, cur = {}, 1
    for i, q in ipairs(SYNC) do names[i] = SYNC_NAME[q] if p.lfo_sync == q then cur = i end end
    at(sx + sw - cw, sy)
    local pick = U.combo("##sync", SYNC_NAME[p.lfo_sync], names, cur, { w = cw, h = sz(23), tip = "Rate" })
    if pick then A.set("lfo_sync", SYNC[pick]) changed = true end
  end
  if p.lfo_sync == 0 then
    local sx, sy, sw = s("lfo_rate", "Rate", { lo = .2, hi = 14, pow = 1.5, w = function(q) return q - cw - sz(6) end, vw = sz(34), fmt = function(v) return string.format("%.1f", v) end })
    rate_mode(sx, sy, sw)
  else
    local sx, sy, sw = row(sz(24), sz(1))
    U.text(I.GetWindowDrawList(U.ctx), sx, sy + sz(12), U.C.dim, "Rate", 12)
    rate_mode(sx, sy, sw)
  end
  s("lfo_depth", "Depth", { lo = 0, hi = L == 1 and 200 or 100, pow = 1.6, fmt = function(v) return floor(v + .5) .. (L == 1 and " ct" or "%") end })
  s("lfo_rise", "Fade In", { lo = 0, hi = 1, fmt = pct, parse = from_pct })
  s("lfo_fall", "Fade Out", { lo = 0, hi = 1, fmt = pct, parse = from_pct })
  s("lfo_ramp", "End Speed", { lo = .5, hi = 2, rest = 1, fmt = function(v) return "×" .. string.format("%.2f", v) end, tip = "Speed at the end compared with the start." })
  s("lfo_human", "Humanize", { lo = 0, hi = 1, fmt = pct, parse = from_pct })
  row(sz(3), 0)
  x, y, w = row(sz(26))
  local half = floor((w - sz(5)) / 2)
  local mod = N.mod
  if changed and not A.idle(L) then if mod.on then mod.update() else mod.start() end end
  if mod.on then
    if U.btn("##modx", { label = "Cancel", w = half, h = sz(26), fs = 12 }) then mod.cancel() end
    at(x + half + sz(5), y)
    if U.btn("##moda", { label = "Apply", kind = "primary", w = w - half - sz(5), h = sz(26), fs = 12, tip = "Apply", key = key("modulate") }) then mod.apply() end
  elseif U.btn("##modp", { label = "Preview", w = w, h = sz(26), fs = 12, off = A.idle(L), tip = "Preview", key = key("modulate") }) then mod.start() end
end

local count = {}
local function points_card(row)
  local p = A.prefs
  local list = #A.sel > 0 and A.sel or A.d.notes
  local id = A.sel_id .. ":" .. p.thin_bend .. ":" .. p.thin_cc .. ":" .. (A.done or 0)
  if count.id ~= id and not A.edit then
    count = { id = id, a = 0, b = 0 }
    -- long takes: estimated from the first 400 notes
    for i = 1, min(#list, 400) do
      for L, l in pairs(list[i].l) do
        count.a = count.a + l.n
        count.b = count.b + C.thin(l, L == 1 and p.thin_bend / 100 or p.thin_cc).n
      end
    end
    if #list > 400 then count.a, count.b = floor(count.a * #list / 400), floor(count.b * #list / 400) end
  end
  local x, y, w = row(sz(20))
  local dl = I.GetWindowDrawList(U.ctx)
  U.text(dl, x, y + sz(10), U.C.dim, #A.sel > 0 and "Selection" or "Take", 12)
  U.text(dl, x + w, y + sz(10), U.C.text, string.format("%d → %d", count.a or 0, count.b or 0), 12, U.mono, 1)
  x, y, w = row(sz(24), sz(1))
  local v, st = U.slider("##tb", "Pitch", p.thin_bend, { w = w, lo = 0, hi = 10, rest = 1.5, col = U.C.lane[1], fmt = function(q) return string.format("%.1f ct", q) end, tip = "Largest allowed deviation." })
  if st then A.set("thin_bend", v) end
  x, y, w = row(sz(24), sz(1))
  v, st = U.slider("##tc", "Values", p.thin_cc, { w = w, lo = 0, hi = 8, rest = 1, col = U.C.lane[2], fmt = function(q) return string.format("%.1f", q) end, tip = "Largest allowed deviation of all other lanes." })
  if st then A.set("thin_cc", v) end
  row(sz(3), 0)
  buttons(row, { { "thin", "Thin", off = #A.d.notes == 0 }, { "smooth_all", "Smooth" } })
end

local LEVEL = { [2] = "press", [3] = "timbre", [5] = "x1", [6] = "x2", [7] = "x3", [8] = "x4" }
function P.inspector(x, y, w, h)
  local ctx, Cc = U.ctx, U.C
  I.DrawList_AddRectFilled(I.GetWindowDrawList(ctx), x, y, x + w, y + h, Cc.panel)
  at(x, y)
  U.child("##inspector", w, h, 0, function()
    local bx, by = I.GetCursorScreenPos(ctx)
    local cx, cy, cw = bx + sz(8), by + sz(8), w - sz(18)
    cy = card("note", #A.sel > 1 and #A.sel .. " NOTES" or "NOTE", nil, cx, cy, cw, note_card)
    cy = card("pitch", "PITCH", Cc.lane[1], cx, cy, cw, pitch_card)
    for k = 2, #A.d.cfg.shown do local L = A.d.cfg.shown[k] cy = card(LEVEL[L], K.lane_name(L):upper(), Cc.lane[L], cx, cy, cw, level_card(L)) end
    cy = card("mod", "MODULATOR", nil, cx, cy, cw, mod_card)
    cy = card("points", "POINTS", nil, cx, cy, cw, points_card)
    at(bx, by)
    I.Dummy(ctx, 1, cy - by)
    -- the wheel scrolls the panel unless a slider took it
    if U.wheel_used then I.SetScrollY(ctx, U.scroll or 0) end
    U.wheel_used = false
    U.scroll = I.GetScrollY(ctx)
  end)
end

-- ── status bar ───────────────────────────────────────

function P.status(x, y, w, h)
  local ctx, Cc = U.ctx, U.C
  local dl, cy = I.GetWindowDrawList(ctx), y + h / 2
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, Cc.status)
  if not A.d then return end
  local d, cx = A.d, x + sz(10)
  local function put(t, col, bold)
    U.text(dl, cx, cy, col, t, 11, bold and U.bold)
    cx = cx + U.text_w(t, bold and U.bold or U.font, sz(11)) + sz(12)
  end
  local used, shared = {}, 0
  for _, n in ipairs(d.notes) do used[n.ch] = true if n.shared then shared = shared + 1 end end
  local c = 0
  for _ in pairs(used) do c = c + 1 end
  at(cx - sz(4), y + sz(2))
  local label = d.plain and d.cfg.master and "Single Channel" or shared > 0 and shared .. " shared" or "MPE " .. c .. " ch"
  local warn = shared > 0
  if U.btn("##mpe", { label = label, kind = "ghost", fs = 11, h = h - sz(4), fg = warn and Cc.gold or Cc.wf, tip = warn and N.by.channels.name or "MPE Settings", key = warn and key("channels") or key("settings") }) then
    if warn then A.act("channels") else N.show_settings = true end
  end
  cx = cx + U.text_w(label, U.font, sz(11)) + sz(24)
  put("±" .. string.format("%g", d.cfg.range) .. " st", Cc.dim)
  put(#A.sel > 0 and #A.sel .. " / " .. #d.notes .. " notes" or #d.notes .. " notes", Cc.dim)
  -- right: what is under the mouse
  local t
  if T.over == "roll" or T.over == "point" then
    t = T.where(K.T(T.m.x)) .. "   " .. O.name(A.hover_p or 0)
    local n = A.hover
    if n then
      local q = max(0, min(n.off - n.on, K.T(T.m.x) - n.on))
      local nm, ct = O.cents(n.pitch + C.at(n.l[1], q))
      t = string.format("%s   %s %+d ct   P %d   T %d   V %d", T.where(K.T(T.m.x)), nm, ct, floor(C.at(n.l[2], q) + .5), floor(C.at(n.l[3], q) + .5), floor(n.vel))
    end
  elseif T.over == "lane" then
    local v = K.lane_v(T.lane, T.m.y)
    t = T.where(K.T(T.m.x)) .. "   " .. (T.lane.L == 1 and string.format("%+.2f st", v) or tostring(floor(v + .5)))
  end
  if t and w > sz(520) then U.text(dl, x + w - sz(12), cy, Cc.dim, t, 11, U.mono, 1) end
  local s = A.toast
  if s then
    local age = A.now - s.t
    if age > 3.2 then A.toast = nil
    else
      local a = age > 2.7 and (3.2 - age) * 2 or 1
      local tw = U.text_w(s.text, U.font, sz(12)) + sz(28)
      local tx, ty = K.rx + (K.rw - tw) / 2, y - sz(42)
      I.DrawList_AddRectFilled(dl, tx, ty, tx + tw, ty + sz(28), U.alpha(s.warn and Cc.danger or Cc.card_hdr, 245 * a), sz(8))
      I.DrawList_AddRect(dl, tx, ty, tx + tw, ty + sz(28), U.alpha(Cc.white, 40 * a), sz(8), 0, 1)
      U.text(dl, tx + tw / 2, ty + sz(14), U.alpha(Cc.text, 255 * a), s.text, 12, U.font, .5)
    end
  end
end

-- ── context menu ───────────────────────────────────

local MENU_NOTE = { "play_sel", "-", "snap_pitch", "flatten", "onset", "recentre", "reset_pitch", "-", "split", "glue", "auto_segment", "separate", "-", "copy_expr", "paste_expr", "smooth_all", "thin", "reset_expr", "-", "select_later", "select_later_same", "copy", "duplicate", "mute", "delete" }
local MENU_EMPTY = { "paste", "select_all", "-", "channels", "single", "-", "fit", "start" }
function P.menu()
  local ctx = U.ctx
  if T.menu then
    P.menu_for = T.menu
    T.menu = nil
    I.OpenPopup(ctx, "ctx")
  end
  U.popup("ctx", function()
    for i, id in ipairs(P.menu_for and P.menu_for.note and MENU_NOTE or MENU_EMPTY) do
      if id == "-" then I.Separator(ctx)
      else
        local a = N.by[id]
        local off = (id == "paste" and not N.has("clip")) or (id == "paste_expr" and not N.has("expr")) or (id == "glue" and #A.sel < 2)
        if U.item(a.name, false, a.key, off) then A.act(id) end
        if a.more and I.IsItemHovered(ctx, I.HoveredFlags_DelayNormal) then U.tip(a.name, nil, a.more) end
      end
    end
  end, 5)
end

-- ── settings ───────────────────────────────────────────

local function line(label, w) -- label left, control right
  local ctx = U.ctx
  local x, y = I.GetCursorScreenPos(ctx)
  U.text(I.GetWindowDrawList(ctx), x, y + sz(14), U.C.dim, label, 12)
  at(x + sz(104), y)
  return function() at(x, y + sz(34)) end, w - sz(104)
end
local function head(t)
  local ctx = U.ctx
  local x, y = I.GetCursorScreenPos(ctx)
  U.text(I.GetWindowDrawList(ctx), x, y + sz(9), U.C.text, t, 11, U.bold)
  at(x, y + sz(24))
end

-- out of the box they all send what the MPE standard says: channel 1 as master, channel pressure, CC 74 as the third axis, bends of ±48; only the Continuum in MPE+ goes to ±96
local DEVICES = {
  { id = "", name = "MPE Standard" }, { id = "osmose", name = "Osmose" }, { id = "seaboard", name = "Seaboard" }, { id = "linnstrument", name = "LinnStrument" },
  { id = "erae", name = "Erae" }, { id = "exquis", name = "Exquis" }, { id = "continuum", name = "Continuum MPE+", range = 96 },
}
local function device(c) -- the controller these settings belong to, none once they were changed by hand
  for i, d in ipairs(DEVICES) do
    if d.id == (c.dev or "") and c.range == (d.range or 48) and c.master == 0 and c.press == "chan" and c.tcc == 74 then return i end
  end
end
local VIEW_ROWS = { { key = "names", label = "Note names" }, { key = "hear", label = "Hear clicked notes" }, { key = "live", label = "Hear edits while playing" }, { key = "pin", label = "Keep on top" },
  { key = "hand_over", label = "Open other items in the Item Editor", tip = "Running the action on anything but an MPE performance opens the Item Editor instead." } }
local TAKE_ROWS = { { key = "take_bend", label = "Pitch" }, { key = "take_press", label = "Pressure" }, { key = "take_timbre", label = "Timbre" } }
function P.settings()
  local ctx, p = U.ctx, A.prefs
  if N.show_settings then N.show_settings = nil I.OpenPopup(ctx, "settings") end
  I.SetNextWindowPos(ctx, P.wx + P.ww / 2, P.wy + P.wh / 2, I.Cond_Appearing, .5, .5)
  U.popup("settings", function()
    local w = sz(380)
    local nl, cw
    if A.d then
      local c = A.d.cfg
      head("THIS TAKE")
      nl, cw = line("Controller", w)
      local now = device(c)
      local k = U.combo("##device", now and DEVICES[now].name or "Custom", DEVICES, now, { w = cw })
      if k and k ~= now then A.set_config({ dev = DEVICES[k].id, range = DEVICES[k].range or 48, master = 0, press = "chan", tcc = 74 }) c = A.d.cfg end
      nl() nl, cw = line("MPE Zone", w)
      local z = c.master == 0 and 1 or c.master == 15 and 2 or 3
      k = U.seg("##zone", { { label = "Lower", active = z == 1, tip = "Channel 1 is the master", more = "Osmose, Seaboard, LinnStrument" }, { label = "Upper", active = z == 2, tip = "Channel 16 is the master" }, { label = "None", active = z == 3, tip = "No master channel" } }, { w = cw })
      if k and k ~= z then A.set_config({ master = ({ 0, 15 })[k] or false }) end
      nl() nl, cw = line("Bend Range", w)
      local v, st = U.num("##range", "±", string.format("%g", c.range), { w = cw, px = 5 })
      if st == "typed" and tonumber(v) then A.set_config({ range = max(1, min(96, tonumber(v))) }) elseif st == "done" and v ~= 0 then A.set_config({ range = max(1, min(96, c.range + v)) }) end
      nl() nl, cw = line("Pressure", w)
      local cc = tonumber(c.press)
      k = U.seg("##press", { { label = "Channel", active = c.press == "chan" }, { label = "Poly", active = c.press == "poly" }, { label = cc and "CC " .. cc or "CC", active = cc ~= nil } }, { w = cw - (cc and sz(74) or 0) })
      if k == 1 then A.set_config({ press = "chan" }) elseif k == 2 then A.set_config({ press = "poly" }) elseif k == 3 and not cc then A.set_config({ press = 11 }) end
      if cc then
        I.SameLine(ctx, 0, sz(6))
        v, st = U.num("##pcc", "CC", tostring(cc), { w = sz(68), h = sz(28), px = 5 })
        if st == "typed" and tonumber(v) then A.set_config({ press = max(0, min(119, floor(tonumber(v)))) }) elseif st == "done" and v ~= 0 then A.set_config({ press = max(0, min(119, cc + v)) }) end
      end
      nl() nl, cw = line("Timbre", w)
      v, st = U.num("##tcc", "CC", tostring(c.tcc), { w = cw, px = 5 })
      if st == "typed" and tonumber(v) then A.set_config({ tcc = max(0, min(119, floor(tonumber(v)))) }) elseif st == "done" and v ~= 0 then A.set_config({ tcc = max(0, min(119, c.tcc + v)) }) end
      nl()
      nl, cw = line("", w)
      if U.btn("##default", { label = "Use as Default", w = cw, fs = 12, tip = "Use as Default", more = "For takes without settings of their own." }) then
        A.set("range", c.range) A.set("master", c.master and c.master + 1 or 0) A.set("press", tostring(c.press)) A.set("tcc", c.tcc) A.set("dev", c.dev or "")
        for slot = 1, 4 do A.set("x" .. slot, c.x[slot] or -1) end
        A.say("Saved as default")
      end
      nl()
      I.Dummy(ctx, 1, sz(2))
    end
    head("VIEW")
    nl, cw = line("Theme", w)
    local items = {}
    for i, t in ipairs(U.THEMES) do items[i] = { label = t.name, active = p.theme == i } end
    local k = U.seg("##theme", items, { w = cw })
    if k then A.set("theme", k) end
    nl() nl, cw = line("Note Colour", w)
    local modes = { "pressure", "velocity", "timbre", "tuning", "channel" }
    items = {}
    for i, n in ipairs({ "Pressure", "Velocity", "Timbre", "Tuning", "Channel" }) do
      items[i] = { label = n, active = p.colour == modes[i], tip = n, more = i < 3 and "In the colour map of the MIDI editor." or i == 4 and "How far the note is from the scale." or nil }
    end
    k = U.seg("##colour", items, { w = cw, fs = 11 })
    if k then A.set("colour", modes[k]) end
    nl() nl, cw = line("Size", w)
    local v, st = U.slider("##scale", "", P.new_scale or p.scale, { w = cw, lw = 0, vw = sz(44), lo = .7, hi = 2, rest = 1, step = .05, fmt = pct, parse = from_pct })
    if st == "drag" then P.new_scale = v elseif st == "done" then P.new_scale = nil A.set("scale", v) end
    nl() nl, cw = line("Wheel Speed", w)
    v, st = U.slider("##wheel", "", p.wheel_speed, { w = cw, lw = 0, vw = sz(44), lo = .25, hi = 3, rest = 1, step = .05, fmt = pct, parse = from_pct })
    if st then A.set("wheel_speed", v) end
    nl()
    local st1 = {}
    if not P.item_editor and VIEW_ROWS[#VIEW_ROWS].key == "hand_over" then VIEW_ROWS[#VIEW_ROWS] = nil end
    for _, r in ipairs(VIEW_ROWS) do st1[r.key] = p[r.key] end
    st1.pin = A.pinned()
    local ch = U.checks("##view", VIEW_ROWS, st1)
    if ch then for q, on in pairs(ch) do if q == "pin" then A.pin(on) else A.set(q, on) end end end
    I.Dummy(ctx, 1, sz(2))
    head("PERFORM REPLACES")
    local st2 = {}
    for _, r in ipairs(TAKE_ROWS) do st2[r.key] = p[r.key] end
    ch = U.checks("##take", TAKE_ROWS, st2)
    if ch then for q, on in pairs(ch) do A.set(q, on) end end
    I.Dummy(ctx, 1, sz(2))
    head("SINGLE CHANNEL EXPORT")
    nl, cw = line("Pressure to", w)
    v, st = U.num("##mcc", "CC", tostring(p.mono_cc), { w = floor((cw - sz(6)) / 2), px = 5 })
    if st == "typed" and tonumber(v) then A.set("mono_cc", max(0, min(119, floor(tonumber(v))))) elseif st == "done" then A.set("mono_cc", max(0, min(119, p.mono_cc + v))) end
    I.SameLine(ctx, 0, sz(6))
    v, st = U.num("##mrange", "Bend ±", string.format("%g", p.mono_range), { w = floor((cw - sz(6)) / 2), px = 5 })
    if st == "typed" and tonumber(v) then A.set("mono_range", max(1, min(96, tonumber(v)))) elseif st == "done" then A.set("mono_range", max(1, min(96, p.mono_range + v))) end
    nl()
    I.Dummy(ctx, w, 1)
  end, 16)
end

-- ── shortcuts ────────────────────────────────────────

local WHEEL = {
  { "Scroll", "Wheel" }, { "Scroll time", "Shift + Wheel" }, { "Zoom time", "Cmd + Wheel" }, { "Zoom pitch", "Alt + Wheel" }, { "Brush size", "Alt + Wheel" }, { "Reach / bend", "Wheel in drag" },
  { "Hand scroll", "Middle drag" }, { "Reset a value", "Double-click" }, { "Type a value", "Right-click" },
}
local MOUSE = {
  { "Hand scroll", "Right drag" }, { "Move freely", "Shift + drag" }, { "Ignore snap", "Hold Super" }, { "Copy notes", "Alt + drag" }, { "Draw", "Alt + drag in lane" }, { "Draw a line", "Shift while drawing" }, { "Scale pitch depth", "Cmd + Alt + drag" }, { "Bend a line", "Cmd + Alt + drag on it" }, { "Stretch / Lengthen once", "Cmd + Alt + edge" },
  { "Snap pitch / new note", "Double-click" }, { "Add / delete a point", "Double-click" }, { "Select points", "Drag around them" }, { "Expand a lane", "Click its empty space" }, { "Range on grid", "Cmd + drag in lane" }, { "Range over a curve", "Shift + drag in lane" }, { "Loop range", "Cmd + drag in ruler" },
}
-- how far a shortcut moves: click to type, or drag up and down
local function amount(id, w, h)
  local p = A.prefs
  local now = P.amount and P.amount.id == id and P.amount.v or p[id]
  local function fit(v) return max(-50, min(50, floor(v * 10 + .5) / 10)) end
  local v, st = U.num("##" .. id, "", (string.format("%+g ct", now):gsub("-", "−")), { w = w, h = h, px = 3, click = true, no_wheel = true, edit = string.format("%g", now), tip = "Amount", more = "From −50 to +50 cents." })
  if not st then return end
  N.listen = nil
  local t = st == "typed" and tonumber((v:gsub(",", "."):gsub("[^%d%.%-]", ""))) or st == "done" and p[id] + v
  P.amount = st == "drag" and { id = id, v = fit(p[id] + v) } or nil
  if t then A.set(id, fit(t)) end
end
local FOLLOWED = { { "Drag and click", "MIDI Editor" }, { "Ignore snap", "Hold Super" }, { "Draw", "Alt + drag in lane" }, { "Draw a line", "Shift while drawing" }, { "Expand a lane", "Click its empty space" } }
function P.shortcuts()
  local ctx, Cc = U.ctx, U.C
  if N.show_keys then N.show_keys = nil I.OpenPopup(ctx, "shortcuts") end
  I.SetNextWindowPos(ctx, P.wx + P.ww / 2, P.wy + P.wh / 2, I.Cond_Appearing, .5, .5)
  local open = U.popup("shortcuts", function()
    U.hold_popup = N.listen ~= nil
    local cols, cw, rh = 3, sz(264), sz(23)
    local w, h = cols * cw + sz(14), min(P.wh - sz(80), sz(610))
    U.child("##keys", w, h, 0, function()
      local x0, y0 = I.GetCursorScreenPos(ctx)
      local dl = I.GetWindowDrawList(ctx)
      -- each group goes into the shortest column
      local tall = { 0, 0, 0 }
      local function block(title, n)
        local c = 1
        for i = 2, cols do if tall[i] < tall[c] - 1 then c = i end end
        local x, y = x0 + (c - 1) * cw, y0 + tall[c]
        U.text(dl, x + sz(8), y + sz(10), Cc.dim, title:upper(), 10, U.bold)
        tall[c] = tall[c] + sz(24) + n * rh + sz(12)
        return x, y + sz(24)
      end
      for _, g in ipairs(N.groups) do
        local list = {}
        for _, a in ipairs(N.list) do if a.group == g then list[#list + 1] = a end end
        local x, y = block(g, #list)
        for i, a in ipairs(list) do
          local ry = y + (i - 1) * rh
          at(x, ry)
          if a.amount then I.SetNextItemAllowOverlap(ctx) end
          if I.InvisibleButton(ctx, "##k" .. a.id, cw - sz(12), rh) then N.listen = N.listen ~= a and a or nil end
          local hov = I.IsItemHovered(ctx)
          if hov and I.IsMouseClicked(ctx, 1) then N.bind(a, a.key == a.def and "" or a.def) N.listen = nil end
          if hov or N.listen == a then I.DrawList_AddRectFilled(dl, x, ry, x + cw - sz(12), ry + rh, N.listen == a and Cc.primary_soft or Cc.ghost_h, sz(4)) end
          if a.more then U.tip(a.name, nil, a.more) end
          U.text(dl, x + sz(8), ry + rh / 2, Cc.text, a.name, 12)
          local label = N.listen == a and "…" or a.key ~= "" and U.key_label(a.key) or "—"
          U.text(dl, x + cw - sz(20), ry + rh / 2, N.listen == a and Cc.gold or a.key ~= a.def and Cc.gold or a.key == "" and Cc.faint or Cc.primary_hi, label, 12, U.font, 1)
          if a.amount then at(x + sz(104), ry + sz(1)) amount(a.amount, sz(70), rh - sz(2)) end
        end
      end
      for _, q in ipairs({ { "Mouse", A.prefs.follow_mouse and FOLLOWED or MOUSE }, { "Wheel", WHEEL } }) do
        local x, y = block(q[1], #q[2])
        for i, r in ipairs(q[2]) do
          local ry = y + (i - 1) * rh + rh / 2
          U.text(dl, x + sz(8), ry, Cc.text, r[1], 12)
          U.text(dl, x + cw - sz(20), ry, Cc.dim, U.mac and r[2]:gsub("Cmd", "⌘"):gsub("Shift", "⇧"):gsub("Alt", "⌥"):gsub("Super", "⌃") or r[2]:gsub("Cmd", "Ctrl"):gsub("Super", "Win"), 12, U.font, 1)
        end
      end
      at(x0, y0)
      I.Dummy(ctx, 1, max(tall[1], tall[2], tall[3]))
    end)
  end, 14)
  if not open then N.listen, U.hold_popup = nil, nil end
end

-- ── nothing to edit ────────────────────────────

function P.empty(x, y, w, h)
  local dl, Cc = I.GetWindowDrawList(U.ctx), U.C
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, Cc.row)
  U.icon(dl, "keys", x + w / 2, y + h / 2 - sz(34), sz(34), Cc.faint, sz(1.6))
  U.text(dl, x + w / 2, y + h / 2 + sz(8), Cc.dim, "No MIDI Item", 26, U.bold, .5)
end

return P
