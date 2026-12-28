-- Mouse tools. Every gesture follows one shape: chosen on mouse-down, it starts after 4 px of movement, a release before that is a click, Esc takes it all back
-- opens an edit, restores before every move, applies on release
-- every frame, distance from the press including any scrolling
-- starts at once
local R = reaper
local U, C, M, O, A, S, K, X = require("ui"), require("curve"), require("model"), require("ops"), require("app"), require("sound"), require("canvas"), require("shape")
local B = require("mouse")
local I, sz, V = U.I, U.sz, K.V
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local T = { g = nil, hud = nil }

T.TOOLS = {
  { id = "select", name = "Select", icon = "select" },
  { id = "draw", name = "Draw", icon = "pen", more = "On empty space a note, on a note its pitch, in a lane its values. Shift swaps freehand and line, the wheel bends the line, Cmd keeps pitch on the scale. In a lane, Alt with the Select tool does the same." },
  { id = "smooth", name = "Smooth", icon = "smooth", more = "Paint over a curve to calm it. Alt + wheel sets the size of the brush." },
  { id = "erase", name = "Erase", icon = "erase", more = "Notes in the roll, expression in the lanes." },
}

local m = { x = 0, y = 0 }
T.m = m
local function mods()
  local ctx = U.ctx
  m.shift, m.cmd, m.alt, m.ctrl = I.IsKeyDown(ctx, I.Mod_Shift), I.IsKeyDown(ctx, I.Mod_Ctrl), I.IsKeyDown(ctx, I.Mod_Alt), I.IsKeyDown(ctx, I.Mod_Super)
  m.f = (m.shift and 1 or 0) | (m.cmd and 2 or 0) | (m.alt and 4 or 0) | (m.ctrl and 8 or 0)
end

-- the tool in hand: over a lane, holding Opt turns Select into Draw (also together with Shift). On a note Opt copies
local function in_hand() return A.tool == "select" and T.over == "lane" and m.f & 6 == 4 and "draw" or A.tool end

-- ── finding things ───────────────────────────────────

local function in_roll(y) return y >= K.ry and y < K.ry + K.rh end

local function hit_note(x, y)
  local t, best, bd, slop = K.T(x), nil, math.huge, sz(5)
  for _, n in ipairs(K.vis) do
    local x0, x1 = K.X(n.on), K.X(n.off)
    if x >= x0 - slop and x <= x1 + slop then
      local at = max(0, min(n.off - n.on, t - n.on))
      local d = abs(y - K.Y(n.pitch + C.at(n.l[1], at)))
      if d <= sz(7) or abs(y - K.Y(n.pitch)) <= V.sy / 2 then
        d = d - (n.sel and sz(3) or 0) + max(0, x0 - x, x - x1)
        if d < bd then best, bd = n, d end
      end
    end
  end
  if not best then return nil end
  local x0, x1 = K.X(best.on), K.X(best.off)
  local grip = min(sz(6), (x1 - x0) * .25)
  local edge = x >= x1 - grip and "r" or x <= x0 + grip and "l" or nil
  return best, edge
end

-- the points that show
local function hit_point(x, y, L, list)
  local q, best, bd = K.lane(L), nil, sz(7)
  for _, n in ipairs(list) do
    if n.on < K.T(x + sz(8)) and n.off > K.T(x - sz(8)) then
      local l = n.l[L]
      local i = C.find(l, K.T(x) - n.on)
      for j = max(1, i), min(l.n, i + 1) do
        if l.t[j] <= n.off - n.on and K.shown(l, j) then
          local d = max(abs(K.X(n.on + l.t[j]) - x), abs((q and not in_roll(y) and K.lane_y(q, l.v[j]) or K.Y(n.pitch + l.v[j])) - y))
          if d < bd then best, bd = { n = n, L = L, i = j }, d end
        end
      end
    end
  end
  return best
end
-- the line between two points that show
local function seg_at(n, L, t)
  local l = n.l[L]
  local i = C.find(l, t - n.on)
  if i < 1 or i >= l.n or l.t[i + 1] > n.off - n.on + 1 or (l.t[i + 1] - l.t[i]) * V.sx < sz(14) or not (K.shown(l, i) and K.shown(l, i + 1)) then return nil end
  return { n = n, L = L, i = i }
end

-- the curve closest to the mouse
local function hit_curve(q, x, y, list, reach)
  local t, best, bd = K.T(x), nil, reach or math.huge
  for _, n in ipairs(list) do
    if t >= n.on and t <= n.off then
      local d = abs(y - K.lane_y(q, C.at(n.l[q.L], t - n.on)))
      if d < bd then best, bd = n, d end
    end
  end
  return best
end
local function hit_vel(q, x, y)
  local best, bd, rel = nil, sz(9), false
  for _, n in ipairs(K.vis) do
    local dx = abs(x - K.X(n.on) - 1)
    if dx < sz(7) then
      local d = max(dx, min(abs(y - K.lane_y(q, n.vel)), sz(8))) - (n.sel and 2 or 0)
      if d < bd then best, bd, rel = n, d, false end
    end
    local d = max(abs(x - K.X(n.off)), abs(y - K.lane_y(q, n.rvel)))
    if d < min(bd, sz(6)) and (K.X(n.off) - K.X(n.on)) > sz(12) then best, bd, rel = n, d, true end
  end
  return best, rel
end

local function sel_or(n) -- the whole selection if n is part of it, else n alone
  if n.sel then return A.sel end
  A.select({ n })
  return A.sel
end

local function hint(t) T.hud = t end
local function cents(v) return (v >= 0 and "+" or "−") .. floor(abs(v) * 100 + .5) .. " ct" end
local function where(t) -- bar.beat.hundredths
  local b, bar = R.TimeMap2_timeToBeats(0, A.time(t) + 1e-7)
  local h = floor(b * 100 + 1e-3)
  return string.format("%d.%d.%02d", bar + 1 + A.bar0, h // 100 + 1, h % 100)
end
T.where, T.cents = where, cents

-- ── shared rules ─────────────────────────────────

-- snapping off: always while Ctrl is held, else as the action says, else while Shift is held
local function free(o) if m.ctrl then return true end if o.snap ~= nil then return not o.snap end return m.shift end
local function snapped(t, o, down) return A.prefs.snap and not free(o) and A.snap_to(t, down) or floor(t + .5) end

-- which direction counts. The axis that moves first starts at once, the other joins after 9 px, so a sideways drag keeps its height. axis: x, y = that one only, lock = whichever moves first
-- soft: counted from the moment an axis joins, no jump (points); else all of it, right under the mouse (notes)
local function axes(o, soft)
  local x0, y0
  return function(dx, dy)
    if not x0 and not y0 then if o.axis == "x" or o.axis ~= "y" and abs(dx) >= abs(dy) then x0 = soft and dx or 0 else y0 = soft and dy or 0 end end
    if not o.axis then
      if not x0 and abs(dx) >= sz(9) then x0 = soft and dx or 0 elseif not y0 and abs(dy) >= sz(9) then y0 = soft and dy or 0 end
    end
    return x0 and dx - x0 or 0, y0 and dy - y0 or 0
  end
end

local function lane_text(L, v, n)
  if L ~= 1 then return tostring(floor(v + .5)) end
  if n then local a, c = O.cents(n.pitch + v) return a .. (c ~= 0 and " " .. cents(c / 100) or "") end
  return string.format("%+.2f st", v)
end
local function clamp(L, v) local lo, hi = K.limits(L) return max(lo, min(hi, v)) end

-- one wheel notch, one step, however hard it was turned; at most one every 0.12 s
local last_notch = 0
local function notch(v)
  if v == 0 or A.now - last_notch < .12 then return 0 end
  last_notch = A.now
  return v > 0 and 1 or -1
end
-- brush size: any, or the next note value
local function brush_size(v, raw)
  local p = A.prefs
  if not p.brush_grid then A.set("brush", max(8, min(400, p.brush * 1.15 ^ v))) return end
  local d, at = notch(raw), 1
  if d == 0 then return end
  for i, s in ipairs(K.NOTE) do if s <= p.brush_note then at = i end end
  A.set("brush_note", K.NOTE[max(1, min(#K.NOTE, at + d))])
  T.size_t = A.now
end

-- ── gestures ───────────────────────────────────────────

local function pan()
  local flat, x, y = not in_roll(m.y), m.x, m.y
  return { cursor = I.MouseCursor_ResizeAll, still = true, move = function()
    K.scroll(x - m.x, flat and 0 or y - m.y) V.x, V.p = V.tx, V.tp
    x, y = m.x, m.y
  end }
end

-- marquee. Touching nothing but selected notes, and only part of them, picks the pitch points inside
local function marquee(o)
  local t0, y0, p0, lane = K.T(m.x), m.y, K.P(m.y), not in_roll(m.y) and K.lane_at(m.y)
  local had, x1, y1 = {}, nil, nil
  for _, n in ipairs(A.sel) do had[n] = true end
  local function touches(n, a, b, lo, hi)
    if n.on >= b or n.off <= a then return false end
    if lane then return n.on >= a end
    if n.pitch + .5 > lo and n.pitch - .5 < hi then return true end
    if n.pitch + K.peak(n.l[1]) < lo or n.pitch - K.peak(n.l[1]) > hi then return false end
    local u, w = C.range(n.l[1], max(0, a - n.on), min(n.off, b) - n.on)
    return n.pitch + w > lo and n.pitch + u < hi
  end
  return {
    move = function()
      x1, y1 = K.X(t0), lane and y0 or K.Y(p0)
      local a, b = min(K.T(m.x), t0), max(K.T(m.x), t0)
      local lo, hi = min(K.P(m.y), p0), max(K.P(m.y), p0)
      local list, part, only = {}, not lane and not o.mode, {}
      for _, n in ipairs(A.d.notes) do
        local hit = touches(n, a, b, lo, hi)
        if hit then only[#only + 1] = n if not had[n] or a <= n.on and b >= n.off then part = false end end
        if o.mode == "toggle" then if (had[n] or false) ~= hit then list[#list + 1] = n end
        elseif hit or o.mode and had[n] then list[#list + 1] = n end
      end
      if part and #only > 0 then
        A.select(only)
        A.rng = { L = 1, a = floor(max(a, only[1].on)), b = floor(b) }
      else A.select(list) end
      if o.time then R.GetSet_LoopTimeRange(true, false, A.time(snapped(a, o)), A.time(snapped(b, o)), false) end
    end,
    draw = function(_, dl)
      if not x1 then return end
      I.DrawList_AddRectFilled(dl, x1, y1, m.x, m.y, U.alpha(U.C.primary, 50))
      I.DrawList_AddRect(dl, x1, y1, m.x, m.y, U.alpha(U.C.primary_hi, 200), 0, 0, 1)
    end,
    over_lanes = lane ~= false and lane ~= nil,
  }
end

-- select whatever the mouse passes
local function touch(o)
  local seen = {}
  return {
    start = function() if not o.mode then A.clear_sel() end end,
    move = function()
      local n = hit_note(m.x, m.y)
      if not n or seen[n] then return end
      seen[n], n.sel, A.rng = true, not (o.mode and n.sel), nil
      A.resel()
    end,
  }
end

-- move: grid and semitones (or the scale); Shift is free in time and cents
local function move(n, o)
  local t0, p0, step, list, last, expr = n.on, n.pitch, axes(o), nil, 0, false
  return {
    start = function(g)
      list = o.alone and { n } or sel_or(n)
      if o.copy then
        local new = {}
        for _, q in ipairs(list) do local c = O.clone(q) new[#new + 1] = c if q == n then n = c end end
        for _, q in ipairs(list) do q.sel = false end
        if not M.add(A.d, new) then A.say("No free MIDI channel", true) A.load(true) return false end
        list = new
        A.resel()
      end
      g.edit = { o.copy and "Copy notes" or "Move notes", list }
    end,
    move = function(dx, dy)
      dx, dy = step(dx, dy)
      local dt = dx ~= 0 and snapped(t0 + dx / V.sx, o) - t0 or 0
      local lo, hi = 127, 0
      for _, q in ipairs(list) do lo, hi = min(lo, q.pitch), max(hi, q.pitch) dt = max(dt, -q.on) if A.looped then dt = min(dt, A.d.len - q.off) end end
      dt = floor(dt + .5)
      local up, cents_too = -dy / V.sy, o.snap == nil and m.shift
      local dp = cents_too and up or not o.chromatic and O.in_scale(A.scale, p0) and not A.scale.chromatic and floor(O.nearest(A.scale, p0 + up) + .5) - p0 or floor(up + .5)
      dp = max(-lo, min(127 - hi, dp))
      local whole = floor(dp + .5)
      local rest = cents_too and dp - whole or 0
      if rest ~= 0 and not expr then
        if not M.touch(A.d, list) then T.cancel() return end
        expr = true
      end
      for _, q in ipairs(list) do
        q.on, q.off, q.pitch = q.on + dt, q.off + dt, q.pitch + whole
        if rest ~= 0 then q.l[1] = C.map(q.l[1], 0, math.huge, function(v) return v + rest end) end
      end
      if whole ~= last then last = whole S.blip(n) end
      hint(O.name(n.pitch) .. (rest ~= 0 and " " .. cents(rest) or "") .. (dt ~= 0 and "   " .. where(n.on) or ""))
    end,
  }
end

-- a note with segments: clicking picks the one under the mouse
function T.pick_segment(n)
  A.rng = nil
  if not n.segs or #n.segs == 0 then return end
  local t, a, b = K.T(m.x) - n.on, 0, n.off - n.on
  for _, c in ipairs(n.segs) do if c <= t then a = c elseif c < b then b = c end end
  A.rng = { L = 1, a = n.on + a, b = n.on + b, seg = true }
end

function T.set_length(n, new)
  local len, keep = n.off - n.on, A.prefs.tail == "lengthen"
  if keep and new > len then O.lengthen(n, A.tps(n.on), new - len)
  else for L, l in pairs(n.l) do n.l[L] = (keep and C.trim or C.stretch)(l, len, new) end end
  n.off = n.on + new
end
-- drag an edge, two modes: Stretch takes the expression along, Lengthen leaves the points alone and goes on with the value at that end. Cmd + Alt = the other one, this time
local function resize(n, edge, o)
  local list = o.alone and { n } or sel_or(n)
  local t0 = edge == "l" and n.on or n.off
  return {
    cursor = I.MouseCursor_ResizeEW, edit = { "Resize notes", list },
    move = function(dx)
      local other = o.other
      if other == nil then other = m.alt end
      local keep = (A.prefs.tail == "lengthen") ~= other
      local dt = snapped(t0 + dx / V.sx, o) - t0
      for _, q in ipairs(list) do
        local len, d = q.off - q.on, dt
        if edge == "r" then
          d = max(10 - len, d)
          if A.looped then d = min(d, A.d.len - q.off) end
        else d = max(-q.on, min(len - 10, d)) end
        local new = edge == "r" and len + d or len - d
        if keep and new > len then O.lengthen(q, A.tps(q.on), new - len, edge == "l")
        else
          for L, l in pairs(q.l) do
            if not keep then q.l[L] = C.stretch(l, len, new)
            elseif edge == "r" then q.l[L] = C.trim(l, len, new)
            elseif d > 0 then q.l[L] = C.slice(l, d, math.huge) q.l[L].virtual = nil end
          end
        end
        if q.segs then
          local s = {}
          for _, c in ipairs(q.segs) do
            c = keep and (edge == "l" and c - d or c) or floor(c * new / len + .5)
            if c > 4 and c < new - 4 then s[#s + 1] = c end
          end
          q.segs = #s > 0 and s or nil
        end
        if edge == "r" then q.off = q.off + d else q.on = q.on + d end
      end
      hint(string.format("%s   %.2f s   %s", where(edge == "l" and n.on or n.off), (n.off - n.on) / A.tps(n.on), keep and "Lengthen" or "Stretch"))
    end,
  }
end

-- dragging up and down changes expression parameters (handles and Alt-drag)
local HANDLES = {
  { icon = "wave", name = "Vibrato", L = 1, k = { "vib" }, lo = -1, more = "Pitch bend: the fast movement around each held pitch." },
  { icon = "drift", name = "Drift", L = 1, k = { "drift" }, lo = -1, more = "Pitch bend: the slow wandering around each held pitch. 0% holds it still." },
  { icon = "press", name = "Pressure", L = 2, k = { "level" }, lo = 0 },
  { icon = "timbre", name = "Timbre", L = 3, k = { "level" }, lo = 0 },
}
T.HANDLES = HANDLES
local function shape(h, label)
  local p0 = X.get(h.L)[h.k[1]]
  return {
    cursor = I.MouseCursor_ResizeNS, handle = h, still = true,
    move = function(_, dy)
      local v = p0 - dy / sz(m.shift and 600 or 120)
      if not m.shift and abs(v - 1) < .03 then v = 1 end
      if not m.shift and abs(v) < .03 then v = 0 end
      v = max(h.lo, min(4, v))
      local t = {}
      for _, k in ipairs(h.k) do t[k] = v end
      X.set(h.L, t, "drag", label or h.name)
      if not A.edit then T.g = nil return end
      hint((label or h.name) .. "  " .. floor(v * 100 + .5) .. "%")
    end,
    up = X.apply,
  }
end

-- velocity: by the lane's scale, or one step per pixel on a note
local function velocity(n, o)
  local q, list, roll = K.lane(4), sel_or(n), in_roll(m.y)
  if not roll then A.lane = 4 end
  return {
    cursor = I.MouseCursor_ResizeNS, still = true, edit = { o.release and "Release velocity" or "Velocity", list },
    move = function(_, dy)
      local dv = roll and -dy / sz(1) or K.lane_dv(q, dy)
      if o.fine then dv = dv / 4 end
      for _, s in ipairs(list) do
        if o.release then s.rvel = max(0, min(127, floor(s.rvel + dv + .5))) else s.vel = max(1, min(127, floor(s.vel + dv + .5))) end
      end
      hint((o.release and "Release " or "Velocity ") .. (o.release and n.rvel or n.vel))
    end,
  }
end

-- ── expression curves ──────────────────────────────

-- drag one point, kept between its neighbours
local function drag_point(h, o)
  local n, L, roll, step = h.n, h.L, in_roll(m.y), axes(o, true)
  local q, t0, v0 = K.lane(L), n.l[L].t[h.i], n.l[L].v[h.i]
  if not roll then A.lane = L end
  return {
    cursor = I.MouseCursor_Hand, edit = { "Edit point", { n }, true },
    start = function() if not n.sel then A.select({ n }) end end,
    move = function(dx, dy)
      dx, dy = step(dx, dy)
      local l = n.l[L]
      local i, v = C.find(l, t0), clamp(L, v0 + (roll and -dy / V.sy or dy ~= 0 and K.lane_dv(q, dy) or 0))
      if roll and o.snap == nil and m.shift then v = O.nearest(A.scale, n.pitch + v) - n.pitch end
      local t = n.on + t0 + dx / V.sx
      n.l[L] = C.move(l, i, (dx ~= 0 and o.snap and snapped(t, o) or floor(t + .5)) - n.on, v)
      A.hot_pt = { n = n, L = L, i = i }
      hint(lane_text(L, v, L == 1 and n))
    end,
  }
end

-- shift a stretch of expression: points where they show, else the whole piece; r.line = just the ends of this line. Returns how far it really went
function T.shift_part(list, r, dt, dv)
  local L, lo, hi = r.L, K.limits(r.L)
  local part = {}
  for _, n in ipairs(list) do
    local l, len = n.l[L], n.off - n.on
    local a, b = max(0, r.a - n.on), min(len, r.b - n.on)
    if b >= a then
      local loose, all = r.line or K.loose(l, a, b), a <= 0 and b >= len
      local first, last = a, b
      if loose then first, last = l.t[C.find(l, a - 1e-6) + 1], l.t[C.find(l, b)] end
      if all and not loose or r.line and first <= 0 then dt = 0 end
      dt = max(-first, min(len - last, dt))
      part[#part + 1] = { n, a, b, loose, all }
    end
  end
  dt = floor(dt + .5)
  for _, q in ipairs(part) do
    local n, a, b, loose, all = table.unpack(q)
    local function f(v) return max(lo, min(hi, v + dv)) end
    if loose then n.l[L] = C.carry(n.l[L], a, b, dt, f)
    else n.l[L] = C.transplant(n.l[L], floor(a), all and math.huge or floor(b), dt, f, max(1, floor(A.tps(n.on) * .02))) end
  end
  return dt
end
local function carry(list, r, o)
  local roll, step, own = in_roll(m.y), axes(o, true), A.rng == r
  local q, L = K.lane(r.L), r.L
  local c = r.seg and O.centre(list[1], A.tps(list[1].on), max(0, r.a - list[1].on), min(list[1].off, r.b) - list[1].on)
  if not roll then A.lane = L end
  return {
    cursor = I.MouseCursor_ResizeAll, edit = { "Move expression", list, true },
    move = function(dx, dy)
      dx, dy = step(dx, dy)
      local dv = roll and -dy / V.sy or dy ~= 0 and K.lane_dv(q, dy) or 0
      if r.seg then -- a pitch segment moves in semitones or along the scale, Shift is free
        dx = 0
        if not free(o) then dv = A.scale.chromatic and floor(dv + .5) or O.nearest(A.scale, c + dv) - O.nearest(A.scale, c) end
      end
      local t = r.a + dx / V.sx
      local dt = T.shift_part(list, r, dx ~= 0 and (o.snap and snapped(t, o) or t) - r.a or 0, dv)
      if own then A.rng = { L = L, a = r.a + dt, b = r.b + dt, seg = r.seg } end
      hint((L == 1 and cents(dv) or string.format("%+d", floor(dv + .5))) .. (dt ~= 0 and string.format("   %+.0f ms", dt / A.tps(r.a) * 1000) or ""))
    end,
    click = function() A.rng = nil end,
    cancel = function() if own then A.rng = r end end,
  }
end

-- bend the line between two points: up bulges up, near the middle it is straight
local function curvature(h)
  local n, L, t0 = h.n, h.L, h.n.l[h.L].t[h.i]
  if not in_roll(m.y) then A.lane = L end
  return {
    cursor = I.MouseCursor_ResizeNS, still = true, edit = { "Curve shape", { n }, true },
    start = function() if not n.sel then A.select({ n }) end end,
    move = function(_, dy)
      local l = n.l[L]
      local i = C.find(l, t0)
      local s = l.s[i]
      local b = (s == 5 and l.b[i] or C.TENSION[s] or 0) + (l.v[i + 1] >= l.v[i] and dy or -dy) / sz(110)
      b = max(-1, min(1, b))
      local flat = abs(b) < .05
      n.l[L] = C.reshape(l, i, flat and 1 or 5, b)
      T.seg = { n = n, L = L, i = i }
      hint(flat and "Linear" or string.format("Curve %+d", floor(b * 100 + (b > 0 and .5 or -.5))))
    end,
  }
end

-- pull a dense curve, the neighbourhood follows; the wheel changes the reach meanwhile
local function pull(q, n)
  local L, t0, list = q.L, K.T(m.x), {}
  if not n.sel and #A.sel == 0 then A.select({ n }) end
  A.lane = L
  for _, s in ipairs(n.sel and not n.wide and A.sel or { n }) do if t0 >= s.on and t0 <= s.off then list[#list + 1] = s end end
  return {
    cursor = I.MouseCursor_ResizeNS, still = true, edit = { "Shape curve", list, true }, wheel = brush_size,
    move = function(_, dy)
      local dv, lo, hi = K.lane_dv(q, dy), K.limits(L)
      for _, s in ipairs(list) do s.l[L] = C.pull(s.l[L], floor(t0 - s.on), max(sz(24), K.reach(t0)) / V.sx, dv, lo, hi) end
      hint(lane_text(L, C.at(n.l[L], t0 - n.on), L == 1 and n))
    end,
    draw = function(_, dl) local x, r = K.X(t0), K.reach(t0) I.DrawList_AddRectFilled(dl, x - r, q.y, x + r, q.y + q.h, U.alpha(U.C.lane[L], 22)) end,
    over_lanes = true,
  }
end

-- a line: moves its ends, both of a slope, the first of a flat one, and never adds a point. Where points are too dense to hold a line, they are pulled
local function segment(q, n, o)
  local l, len = n.l[q.L], n.off - n.on
  local i = max(1, C.find(l, K.T(m.x) - n.on))
  local stop = l.t[i + 1] or math.huge
  if (min(stop, len) - l.t[i]) * V.sx < sz(14) and l.n > 1 then return pull(q, n) end
  local g = carry({ n }, { L = q.L, a = n.on + l.t[i], b = n.on + ((l.s[i] == 0 or stop > len) and l.t[i] or stop), line = true }, o)
  g.start = function() if not n.sel then A.select({ n }) end end
  return g
end

-- a point at t, straight lines to both neighbours
local function put_point(l, t, v)
  local D, i = C.put(C.pin(l, t), t, v, 1)
  if i > 1 and D.s[i - 1] == 0 then D.s[i - 1] = 1 end
  return D
end
-- add a point, it stays on the mouse until released
local function add_point(q, n, o)
  local L, roll = q and q.L or 1, in_roll(m.y)
  if not roll then A.lane = L end
  return {
    now = true, cursor = I.MouseCursor_Hand, edit = { "Add point", { n }, true },
    start = function() if not n.sel then A.select({ n }) end end,
    move = function()
      local t = max(1, min(n.off - n.on - 1, (o.snap and snapped(K.T(m.x), o) or floor(K.T(m.x) + .5)) - n.on))
      local v = clamp(L, roll and K.P(m.y) - n.pitch or K.lane_v(q, m.y))
      n.l[L] = put_point(n.l[L], t, v)
      hint(lane_text(L, v, L == 1 and n))
    end,
  }
end

local function select_range(q, o)
  local t0, r = K.T(m.x), o.mode and A.rng and A.rng.L == q.L and A.rng or nil
  A.lane = q.L
  return {
    cursor = I.MouseCursor_ResizeEW,
    move = function()
      local a, b = min(t0, K.T(m.x)), max(t0, K.T(m.x))
      if o.snap then a, b = snapped(a, o), snapped(b, o) end
      if r then a, b = min(a, r.a), max(b, r.b) end
      A.rng = { L = q.L, a = floor(max(0, a)), b = floor(b) }
      if o.time then R.GetSet_LoopTimeRange(true, false, A.time(a), A.time(b), false) end
    end,
  }
end

-- range box: the middle moves it, top / bottom edge scales, the two upper corners tilt, left / right edge moves the border
function T.box()
  local r = A.rng
  local q = r and K.lane(r.L)
  if not q or r.L == 4 then return nil end
  local lo, hi
  for _, n in ipairs(A.in_range()) do
    local a, b = C.range(n.l[r.L], max(0, r.a - n.on), min(n.off - n.on, r.b - n.on))
    lo, hi = min(lo or a, a), max(hi or b, b)
  end
  if not lo then return nil end
  local y0, y1 = K.lane_y(q, hi) - sz(7), K.lane_y(q, lo) + sz(7)
  y0, y1 = max(q.y + 1, y0), min(q.y + q.h - 1, y1)
  return { q = q, L = r.L, x0 = K.X(r.a), x1 = K.X(r.b), y0 = y0, y1 = y1, lo = lo, hi = hi }
end
local function box_part(b, x, y)
  if not b or y < b.q.y or y > b.q.y + b.q.h or x < b.x0 - sz(6) or x > b.x1 + sz(6) then return nil end
  local mid = (b.x0 + b.x1) / 2
  local wide = b.x1 - b.x0 > sz(44)
  if abs(y - b.y0) < sz(7) then
    if wide and abs(x - b.x0) < sz(8) then return "tl" elseif wide and abs(x - b.x1) < sz(8) then return "tr" end
    if abs(x - mid) < max(sz(14), (b.x1 - b.x0) * .25) then return "top" end
  end
  if abs(y - b.y1) < sz(7) and abs(x - mid) < max(sz(14), (b.x1 - b.x0) * .25) then return "bottom" end
  if abs(x - b.x0) < sz(5) then return "a" elseif abs(x - b.x1) < sz(5) then return "b" end
  if y > b.y0 and y < b.y1 then return "body" end
end
local function drag_box(b, part)
  local L, r, list = b.L, A.rng, A.in_range()
  if part == "body" then return carry(list, r, {}) end
  if part == "a" or part == "b" then
    return { cursor = I.MouseCursor_ResizeEW, move = function()
      local t = floor(max(0, K.T(m.x)))
      A.rng = part == "a" and { L = L, a = min(t, r.b - 4), b = r.b } or { L = L, a = r.a, b = max(t, r.a + 4) }
    end, cancel = function() A.rng = r end }
  end
  return {
    cursor = I.MouseCursor_ResizeNS, still = true, edit = { (part == "top" or part == "bottom") and "Scale range" or "Tilt range", list, true },
    move = function(_, dy)
      local dv = K.lane_dv(b.q, dy)
      local size = max(L == 1 and .05 or 4, b.hi - b.lo)
      local k = part == "top" and (size + dv) / size or part == "bottom" and (size - dv) / size
      for _, n in ipairs(list) do
        local from, to = max(0, r.a - n.on), min(n.off - n.on, r.b - n.on)
        local all = from <= 0 and to >= n.off - n.on
        n.l[L] = C.map(n.l[L], from, all and math.huge or to, function(v, t)
          local x = max(0, min(1, (n.on + t - r.a) / (r.b - r.a)))
          if part == "top" then v = b.lo + (v - b.lo) * k
          elseif part == "bottom" then v = b.hi + (v - b.hi) * k
          elseif part == "tl" then v = v + dv * (1 - x)
          else v = v + dv * x end
          return clamp(L, v)
        end, A.tps(n.on) * .02)
      end
      hint(k and floor(k * 100 + .5) .. "%" or L == 1 and cents(dv) or string.format("%+d", floor(dv + .5)))
    end,
  }
end

-- who a drawn curve belongs to: the one of the whole take, else the selection, else the closest note
local function targets(roll, q)
  local t = K.T(m.x)
  if roll then
    local best, bd = nil, math.huge
    for pass = 1, 2 do
      for _, n in ipairs(pass == 1 and A.sel or K.vis) do
        if t >= n.on - sz(10) / V.sx and t <= n.off + sz(4) / V.sx then
          local d = abs(m.y - K.Y(n.pitch + C.at(n.l[1], max(0, t - n.on))))
          if d < bd then best, bd = n, d end
        end
      end
      if best then break end
    end
    return best and { best } or {}
  end
  if A.d.wide[q.L] then return { A.d.wide[q.L] } end
  if #A.sel > 0 then return A.sel end
  local n = hit_curve(q, m.x, m.y, K.vis)
  return n and { n } or {}
end
local function value_at(roll, q, n, snap)
  if roll then
    local p = K.P(m.y)
    if snap then p = O.nearest(A.scale, p) end
    return clamp(1, p - n.pitch)
  end
  return K.lane_v(q, m.y)
end
local function put_curve(list, L, from, pts, a, b)
  for _, n in ipairs(list) do
    local len = n.off - n.on
    local x0, x1 = max(a, n.on), min(b, n.off)
    if x1 - x0 >= 1 then
      local P = C.shift(C.slice(pts, floor(x0 + .5), floor(x1 + .5)), floor(x0 + .5) - n.on)
      local to = x1 >= n.off - 1 and math.huge or P.t[P.n]
      n.l[L] = C.replace(from[n] or n.l[L], P.t[1], to, P, max(1, floor(A.tps(n.on) * .012)))
    end
  end
end

-- draw: by hand, or one line from start to end (its shape is picked in the toolbar). Shift swaps the two, also halfway; the wheel bends the line. kind = only this one
local function by_line(kind) if kind then return kind == "line" end return (A.prefs.curve > 0) ~= m.shift end
local function draw(roll, q, kind)
  local list, L = roll and { A.hot_pt and A.hot_pt.n or A.hover } or targets(false, q), roll and 1 or q.L
  if #list == 0 then return nil end
  if not roll then A.lane = L end
  local n0, step, val, lo, hi, last = list[1], 2 / V.sx, {}, nil, nil, nil
  local function put() -- one value for every 2 px the mouse passes
    local i, v = floor(K.T(m.x) / step + .5), value_at(roll, q, n0, m.cmd)
    if last then
      local d = i > last[1] and 1 or -1
      for k = last[1], i, d do val[k] = i == last[1] and v or last[2] + (v - last[2]) * (k - last[1]) / (i - last[1]) end
    else val[i] = v end
    last, lo, hi = { i, v }, min(lo or i, i), max(hi or i, i)
    return v
  end
  local function grab() -- an end of the line: close to the curve it joins it
    local t, v = K.T(m.x), value_at(roll, q, n0, m.cmd)
    if t >= n0.on and t <= n0.off and not m.cmd and not m.ctrl then
      local w = C.at(n0.l[L], t - n0.on)
      if abs((roll and K.Y(n0.pitch + w) or K.lane_y(q, w)) - m.y) < sz(6) then return t, w end
    end
    return t, v
  end
  local v0, t0 = put(), K.T(m.x)
  local bend, from, c, line = 0, {}, { L = L }, false
  c.t0, c.v0 = grab()
  return {
    click = function() -- no drag: a single point
      A.run("Add point", list, true, function(n)
        local t = floor(t0 - n.on + .5)
        if t >= 0 and t < n.off - n.on then n.l[L] = put_point(n.l[L], t, v0) end
      end)
    end,
    edit = { "Draw " .. K.lane_name(L), list, true },
    wheel = function(v) if line then bend = max(-1, min(1, bend + v * .2)) end end,
    move = function()
      local v = put()
      line = by_line(kind)
      if line then
        for _, n in ipairs(list) do from[n] = n.l[L] end
        c.t1, c.v1 = grab()
        c.bend = bend
        T.put_curve(list, c, from, not kind and A.prefs.curve > 0 and A.prefs.curve or 1)
        hint(lane_text(L, c.v1, L == 1 and n0) .. (bend ~= 0 and string.format("   Curve %+d", floor(bend * 100 + .5)) or ""))
        return
      end
      if hi - lo < 1 then return end
      local P = C.empty()
      for k = lo, hi do C.push(P, floor(k * step + .5), val[k], 1) end
      P = C.thin(P, L == 1 and .01 or .5)
      put_curve(list, L, {}, P, P.t[1], P.t[P.n])
      hint(lane_text(L, v, L == 1 and n0))
    end,
    up = function()
      if not line then return end
      c.keys = {}
      for _, n in ipairs(list) do c.keys[n.on .. ":" .. n.pitch] = from[n] end
      A.finish()
      c.done = A.done
      T.last_curve = c
    end,
  }
end
function T.put_curve(list, c, from, shape_i)
  local a, b, va, vb = floor(c.t0 + .5), floor(c.t1 + .5), c.v0, c.v1
  if a > b then a, b, va, vb = b, a, vb, va end
  if b - a < 2 then return end
  local s, k, P = C.SHAPES[shape_i].s, c.bend, C.empty()
  if k ~= 0 then s, k = 5, max(-1, min(1, C.TENSION[s] or 0) + (vb >= va and -k or k)) end
  C.push(P, a, va, s, s == 5 and max(-1, min(1, k)) or nil)
  C.push(P, b, vb, 0)
  put_curve(list, c.L, from, P, a, b)
end
-- change the shape of the curve just drawn
function T.reshape(shape_i)
  local c = T.last_curve
  if not c or c.done ~= A.done then return end
  local list, from = {}, {}
  for _, n in ipairs(A.d.wide[c.L] and { A.d.wide[c.L] } or A.d.notes) do local l = c.keys[n.on .. ":" .. n.pitch] if l then list[#list + 1] = n from[n] = l end end
  if #list == 0 or not A.begin("Change curve shape", list, true) then return end
  T.put_curve(list, c, from, shape_i)
  A.finish()
  c.done = A.done
end

local function smooth(roll, q)
  local L, list = roll and 1 or q.L, nil
  if not roll then A.lane = L end
  return {
    now = true, brush = true,
    move = function() -- keeps adding up, so it opens its own edit and never restores
      if not list then
        list = targets(roll, q)
        if #list == 0 then list = nil return end
        if not A.begin("Smooth", list, true) then T.g = nil return end
      end
      local t = K.T(m.x)
      local r = K.reach(t) / V.sx
      for _, n in ipairs(list) do
        if t > n.on - r and t < n.off + r then
          n.l[L] = C.brush_smooth(n.l[L], n.off - n.on, A.tps(n.on), floor(t - n.on), r, min(1, A.prefs.smooth * A.dt * 22), L == 1 and .004 or .25)
        end
      end
      A.touched()
    end,
    up = function() A.finish() end,
  }
end

local function erase(roll, q)
  if roll then
    local gone, any = {}, false
    return {
      now = true,
      move = function()
        local n = hit_note(m.x, m.y)
        if n and not gone[n] then gone[n] = true M.del(A.d, { [n] = true }) any = true A.busy = true A.resel() end
      end,
      up = function() A.busy = nil if any then A.commit("Erase notes") end end,
      cancel = function() A.busy = nil if any then A.load(true) end end,
    }
  end
  if q.L == 4 then return nil end
  local list, L, a, b = targets(false, q), q.L, K.T(m.x), K.T(m.x)
  if #list == 0 then return nil end
  A.lane = L
  return {
    edit = { "Erase expression", list, true },
    move = function()
      a, b = min(a, K.T(m.x)), max(b, K.T(m.x))
      for _, n in ipairs(list) do T.wipe(n, L, floor(a - n.on), floor(b - n.on)) end
    end,
    draw = function(_, dl) I.DrawList_AddRectFilled(dl, K.X(a), q.y, K.X(b), q.y + q.h, U.alpha(U.C.danger, 36)) end,
    over_lanes = true,
  }
end
-- wipe a stretch; a whole lane goes flat, bends go to zero
function T.wipe(n, L, a, b)
  local len = n.off - n.on
  if b <= 0 or a >= len then return end
  if b >= len then b = math.huge end
  local l = n.l[L]
  local new = C.clear(l, max(0, a), b)
  if not new then
    local s, c = C.sample(l, 0, len / 32, 33), 0
    for _, v in ipairs(s) do c = c + v / 33 end
    new = C.new(L == 1 and 0 or L == 2 and floor(c + .5) or l.v[1])
    new.virtual = nil
  end
  n.l[L] = new
end

-- draw a note: right sets the length, up / down the pitch
local function insert(o)
  local t0 = max(0, snapped(K.T(m.x), o, true))
  if A.looped and t0 >= A.d.len then return nil end
  local grid, n, long = max(10, floor(A.span(t0, A.grid_qn()) + .5)), nil, false
  local function pitch() return max(0, min(127, floor(((o.chromatic or A.scale.chromatic) and K.P(m.y) or O.nearest(A.scale, K.P(m.y))) + .5))) end
  local p0 = pitch()
  return {
    now = o.now, cursor = I.MouseCursor_ResizeEW,
    start = function()
      n = M.new_note(A.d, { on = t0, off = t0 + grid, pitch = p0, vel = A.prefs.vel })
      if not o.add then A.clear_sel() end
      if not M.add(A.d, { n }) then A.say("No free MIDI channel", true) return false end
      A.resel()
      if not A.begin("Draw note", { n }) then return false end
      S.blip(n)
    end,
    move = function(dx, dy)
      local k = pitch()
      if o.drag == "vel" then n.vel = max(1, min(127, floor(A.prefs.vel - dy / sz(1) + .5))) hint("Velocity " .. n.vel)
      else
        if not o.fixed and k ~= n.pitch then n.pitch = k S.blip(n) end
        if o.drag == "move" then
          n.on = max(0, snapped(K.T(m.x), o, true)) n.off, n.pre = n.on + grid, n.on
        else
          long = long or abs(dx) >= sz(5)
          n.off = long and max(t0 + (A.prefs.snap and not free(o) and grid or 10), snapped(K.T(m.x), o)) or t0 + grid
        end
        if A.looped then n.off = min(n.off, A.d.len) end
        hint(O.name(n.pitch))
      end
      A.touched()
    end,
    up = function() A.finish() end,
  }
end
-- paint: one note in every grid cell the mouse passes
local function paint(o)
  local grid, made, any, at, p0 = max(10, floor(A.span(max(0, K.T(m.x)), A.grid_qn()) + .5)), {}, false, nil, nil
  return {
    start = function() A.clear_sel() A.busy = true end,
    move = function()
      local t = max(0, A.snap_to(K.T(m.x), true))
      p0 = p0 or K.P(m.y)
      local p = max(0, min(127, floor((A.scale.chromatic and (o.row and p0 or K.P(m.y)) or O.nearest(A.scale, o.row and p0 or K.P(m.y))) + .5)))
      for x = at or t, t, (at or t) <= t and grid or -grid do
        if not made[x] and not (A.looped and x >= A.d.len) then
          local n = M.new_note(A.d, { on = x, off = x + grid, pitch = p, vel = A.prefs.vel })
          if not M.add(A.d, { n }) then A.say("No free MIDI channel", true) break end
          made[x], any = true, true
          S.blip(n)
        end
      end
      at = t
      A.resel()
      hint(O.name(p))
    end,
    up = function() A.busy = nil if any then A.commit("Paint notes") end end,
    cancel = function() A.busy = nil A.load(true) end,
  }
end

local function scrub(o)
  local function go(seek) A.set_cursor(snapped(K.T(m.x), o), seek) end
  return { now = true, move = function() go(false) end, up = function() go(true) end }
end
-- drag out the loop (or time) range; near a border only that border moves
local function loop(o)
  local is_loop, a0, b0 = o[1] == "loop", nil, nil
  do local x, y = R.GetSet_LoopTimeRange(false, is_loop, 0, 0, false) if y > x then a0, b0 = A.tick(x), A.tick(y) end end
  local t0 = snapped(K.T(m.x), o)
  if a0 and not o.shift then if abs(K.X(a0) - m.x) < sz(6) then t0 = b0 elseif abs(K.X(b0) - m.x) < sz(6) then t0 = a0 end end
  local function set(a, b)
    if a > b then a, b = b, a end
    for _, l in ipairs(o.both and { true, false } or { is_loop }) do R.GetSet_LoopTimeRange(true, l, A.time(a), A.time(b), false) end
  end
  return { cursor = I.MouseCursor_ResizeEW, move = function(dx)
    if o.shift and a0 then local d = snapped(a0 + dx / V.sx, o) - a0 set(a0 + d, b0 + d) else set(t0, snapped(K.T(m.x), o)) end
  end }
end

local function play_key()
  local function hear(p)
    A.key_down = p
    local n = M.new_note(A.d, { on = floor(max(0, A.cur_t or 0)), off = floor(max(0, A.cur_t or 0)) + 1440, pitch = p, vel = A.prefs.vel, ch = 1 })
    S.hear({ n })
  end
  local was
  return {
    now = true,
    move = function()
      local p = max(0, min(127, floor(K.P(m.y) + .5)))
      if p ~= was then was = p hear(p) end
    end,
    up = function() A.key_down = nil S.stop() end,
    cancel = function() A.key_down = nil S.stop() end,
  }
end

local function split_lane(q) -- while one is expanded all of them scale together, so the total stays the same when they come back
  local p, h0, sum = A.prefs, {}, 0
  for slot = 1, 4 do if p["show" .. slot] and (p.solo == 0 and slot == q.slot or p.solo > 0) then h0[slot] = p["lane" .. slot] sum = sum + h0[slot] end end
  return { cursor = I.MouseCursor_ResizeNS, now = true, still = true, move = function(_, dy)
    for slot, h in pairs(h0) do A.set("lane" .. slot, max(28, min(600, floor(h * (1 - dy / U.s / sum) + .5)))) end
  end }
end

-- ── handles under the selected note ────────────────────

function T.handles()
  if A.tool ~= "select" or #A.sel == 0 or T.g and not T.g.handle then return nil end
  local n = A.focus and A.focus.sel and A.focus or A.sel[1]
  local x0, x1 = max(K.rx, K.X(n.on)), min(K.rx + K.rw, K.X(n.off))
  if x1 - x0 < sz(40) or V.sy < sz(9) then return nil end
  local lo = C.range(n.l[1], 0, n.off - n.on)
  local y = max(K.Y(n.pitch) + V.sy / 2, K.Y(n.pitch + lo) + min(V.sy * .43, sz(17))) + sz(15)
  if y > K.ry + K.rh - sz(12) then y = K.Y(n.pitch) - V.sy / 2 - sz(26) end
  local w = sz(23)
  local x = max(K.rx + w, min(K.rx + K.rw - w * #HANDLES, (x0 + x1) / 2 - w * (#HANDLES - 1) / 2))
  local out = {}
  for i, h in ipairs(HANDLES) do out[i] = { h = h, x = x + (i - 1) * w, y = y } end
  return out
end

-- ── each frame ───────────────────────────────────────

local function hover_at(x, y)
  A.hover, A.hot_pt, A.hover_p, A.hot_title, A.hot_expand, T.own = nil, nil, nil, nil, nil, nil
  T.over, T.seg, T.part, T.edge = nil, nil, nil, nil
  if x < K.rx then
    if in_roll(y) then T.over = "keys" A.hover_p = floor(K.P(y) + .5) return end
    local q, gap = K.lane_at(y)
    T.over = q and (gap and "split" or "plate") or nil
    T.lane = q
    if q and not gap and y < q.y + K.title_h(q) then A.hot_title = q.slot return I.MouseCursor_Hand end
    if q and not gap then A.hot_expand = q.slot return I.MouseCursor_Hand end
    return gap and I.MouseCursor_ResizeNS or nil
  end
  if y < K.ry then T.over = "ruler" return end
  if in_roll(y) then
    T.over = "roll"
    A.hover_p = floor(K.P(y) + .5)
    for _, h in ipairs(T.handles() or {}) do
      if abs(x - h.x) < sz(11) and abs(y - h.y) < sz(11) then T.over, T.hot = "handle", h return I.MouseCursor_ResizeNS end
    end
    local n, edge = hit_note(x, y)
    A.hover, T.edge = n, edge
    if in_hand() ~= "select" then return end
    local p = m.f & 6 ~= 4 and hit_point(x, y, 1, A.sel) -- with Opt held it is about the whole note
    if p then A.hot_pt = p T.over = "point" return I.MouseCursor_Hand end
    if edge then return I.MouseCursor_ResizeEW end
    if n and n.sel and abs(y - K.Y(n.pitch + C.at(n.l[1], K.T(x) - n.on))) < sz(5) then T.seg = seg_at(n, 1, K.T(x)) end
    return T.bending() and I.MouseCursor_ResizeNS or nil
  end
  local q, gap = K.lane_at(y)
  if not q then return end
  T.lane = q
  if gap then T.over = "split" return I.MouseCursor_ResizeNS end
  T.over = "lane"
  if q.L == 4 then
    A.hover, T.rel = hit_vel(q, x, y)
    return A.hover and in_hand() == "select" and I.MouseCursor_ResizeNS or nil
  end
  -- T.own = whose curve is under the mouse; the one of the whole take is no note, A.hover stays empty
  local wide = A.d.wide[q.L]
  local list = wide and { wide } or #A.sel > 0 and A.sel or K.vis
  if in_hand() ~= "select" then A.hover = not wide and #A.sel == 0 and hit_curve(q, x, y, K.vis) or nil return end
  A.hot_pt = hit_point(x, y, q.L, list)
  T.own = A.hot_pt and A.hot_pt.n or hit_curve(q, x, y, list, sz(8))
  A.hover = not wide and T.own or nil
  T.seg = not A.hot_pt and T.own and seg_at(T.own, q.L, K.T(x)) or nil
  local b = T.box()
  T.part = b and b.L == q.L and box_part(b, x, y) or nil
  T.the_box = b
  if T.bending() then return I.MouseCursor_ResizeNS end
  if T.part then return (T.part == "a" or T.part == "b") and I.MouseCursor_ResizeEW or T.part == "body" and I.MouseCursor_ResizeAll or I.MouseCursor_ResizeNS end
  return A.hot_pt and I.MouseCursor_Hand or T.own and I.MouseCursor_ResizeNS or nil
end
-- the line a drag would bend right now
function T.bending() return T.seg and B.get("CCSEG", m.f)[1] == "curvature" and T.seg or nil end

-- ── → names → what they do ───────────────
-- n = the note, q = the lane under the mouse, nil in the roll

local DRAG, CLICK = {}, {}
function DRAG.none() return { move = function() end } end
function DRAG.clear() A.rng = nil return DRAG.none() end
function DRAG.move(o, n) n = n or A.sel[1] return n and move(n, o) or marquee({}) end
function DRAG.edge(o, n) return resize(n, T.edge, o) end
function DRAG.velocity(o, n) return velocity(n, o) end
function DRAG.depth(_, n)
  local g
  return {
    cursor = I.MouseCursor_ResizeNS, still = true,
    start = function() if not n.sel then A.select({ n }) end g = shape({ L = 1, k = { "vib", "drift" }, lo = -2 }, "Pitch depth") end,
    move = function(dx, dy) g.move(dx, dy) end, up = function() g.up() end,
  }
end
function DRAG.erase(_, _, q) local g = erase(not q, q) if g then g.now = nil end return g end
function DRAG.pen(_, _, q) return draw(not q, q, "free") end
function DRAG.ramp(_, _, q) return draw(not q, q, "line") end
function DRAG.range(o, _, q) return q and select_range(q, o) or marquee(o) end
function DRAG.add(o, n, q) return n and add_point(q, n, o) end
function DRAG.point(o) return drag_point(A.hot_pt, o) end
function DRAG.segment(o, n, q) return segment(q, n, o) end
function DRAG.curvature(_, n, q) return T.seg and curvature(T.seg) or q and n and pull(q, n) end
DRAG.pan, DRAG.marquee, DRAG.touch, DRAG.insert, DRAG.paint, DRAG.cursor, DRAG.loop, DRAG.time = pan, marquee, touch, insert, paint, scrub, loop, loop

function CLICK.none() end
function CLICK.select(o, n)
  if n.sel and #A.sel == 1 then T.pick_segment(n) else A.select({ n }) end
  T.anchor = { n.on, n.pitch }
  if o.cursor then A.set_cursor(snapped(K.T(m.x), o)) end
  S.click({ n })
end
function CLICK.toggle(_, n)
  n.sel, A.rng = not n.sel, nil
  A.resel()
  if n.sel then T.anchor = { n.on, n.pitch } S.click({ n }) end
end
local function pick(o, f) local t = {} for _, q in ipairs(A.d.notes) do if f(q) then t[#t + 1] = q end end A.select(t, o.add) end
function CLICK.upto(_, n) -- everything between the note clicked last and this one
  local t, p = table.unpack(T.anchor or { n.on, n.pitch })
  pick({ add = true }, function(q) return q.on >= min(t, n.on) and q.on <= max(t, n.on) and q.pitch >= min(p, n.pitch) and q.pitch <= max(p, n.pitch) end)
end
function CLICK.later(o, n) pick(o, function(q) return q.on >= n.on and (not o.same or q.pitch == n.pitch) end) end
function CLICK.bar(o, n) local a, b = A.bar_at(n.on) a, b = A.from_qn(a) - 1, A.from_qn(b) - 1 pick(o, function(q) return q.on >= a and q.on < b end) end
function CLICK.erase(_, n) M.del(A.d, { [n] = true }) A.commit("Erase notes") end
function CLICK.mute(_, n) A.run("Mute notes", sel_or(n), false, function(q) q.mute = not q.mute end) end
function CLICK.length(o, n)
  A.run("Resize notes", sel_or(n), false, function(q)
    T.set_length(q, max(10, floor((q.off - q.on) * o.k + .5)))
  end)
end
function CLICK.tune(_, n) sel_or(n) A.act("snap_pitch") end
function CLICK.clear(o, _, q)
  if q then A.rng = nil else A.clear_sel() end
  if o.cursor then A.set_cursor(snapped(K.T(m.x), o)) end
end
function CLICK.insert(o) local g = insert(o) if g and g.start() ~= false then A.finish() end end
function CLICK.remove() local h = A.hot_pt if h then A.run("Delete point", { h.n }, true, function(q) q.l[h.L] = C.remove(q.l[h.L], h.i) end) end end
function CLICK.straight() local h = T.seg if h then A.run("Straight line", { h.n }, true, function(q) q.l[h.L] = C.reshape(q.l[h.L], h.i, 1) end) end end
function CLICK.cursor(o) A.set_cursor(snapped(K.T(m.x), o), true) end
function CLICK.fit() K.toggle_fit() end
function CLICK.unloop() for _, l in ipairs({ true, false }) do R.GetSet_LoopTimeRange(true, l, 0, 0, false) end end
function CLICK.intime()
  local a, b = R.GetSet_LoopTimeRange(false, false, 0, 0, false)
  a, b = A.tick(a), A.tick(b)
  pick({}, function(q) return q.on < b and q.off > a end)
end

local function drag(ctx, n, q) local o = B.get(ctx, m.f) return DRAG[o[1]](o, n, q) end
local function click(ctx, n, q) local o = B.get(ctx, m.f) return function() CLICK[o[1]](o, n, q) end end
local function twice(ctx, n, q) -- double-click; a new note or point stays on the mouse
  local o = B.get(ctx, m.f)
  if o[1] ~= "insert" and o[1] ~= "add" then CLICK[o[1]](o, n, q) return nil end
  local g = DRAG[o[1]](o, n, q)
  if g then g.now = true end
  return g
end

-- a click on an empty spot of a lane expands it, or brings the others back; a range picked in this lane is let go of first.
-- Where a double-click adds a point it waits until no second click can follow
local function empty_click(q, f, double)
  if A.rng and A.rng.L == q.L then A.rng = nil
  elseif f == 0 and not double then
    local wait = q.L ~= 4 and B.get("CCLANE_DBLCLK", 0)[1] == "add"
    T.soon = { slot = q.slot, t = wait and T.pressed + I.GetConfigVar(U.ctx, I.ConfigVar_MouseDoubleClickTime) + .02 or 0 }
  end
end

local function press(b, double)
  if b == 2 then return pan() end
  -- a click on the canvas applies a pending modulation
  if A.edit then if A.edit.shape then X.apply() else A.finish() end hover_at(m.x, m.y) end
  local o, tool, q, f = T.over, in_hand(), T.over == "lane" and T.lane or nil, m.f
  local n = q and T.own or A.hover
  -- macOS turns Ctrl + click into a right click, here it is a left click that does not snap
  if b == 1 and not m.ctrl then
    local at = { note = A.hover, over = o }
    local g = (o == "roll" or o == "point" or q) and drag("RMOUSE", n, q and q.L ~= 4 and q or nil) or pan()
    g.now = nil
    g.click = function() if at.note and not at.note.sel then A.select({ at.note }) end T.menu = at end
    return g
  end
  if o == "split" then return split_lane(T.lane)
  elseif o == "plate" then
    A.lane = T.lane.L
    if A.hot_title then T.source = T.lane.slot elseif not double then A.act("expand", T.lane.slot) end
    return nil
  elseif o == "keys" then return play_key()
  elseif o == "handle" then return shape(T.hot.h)
  elseif o == "ruler" then
    if double then return twice("RULER_DBLCLK") end
    local g = drag("RULER")
    g.click = click("RULER_CLK")
    return g
  end
  local g
  if o == "roll" or o == "point" then
    if tool == "draw" then
      if n and double then return nil end
      g = n and draw(true) or insert({})
      if g and not n then g.now = true end
      return g
    elseif tool == "smooth" then return smooth(true) elseif tool == "erase" then return erase(true) end
    local r, t = A.rng, K.T(m.x)
    local inside = r and r.L == 1 and n and n.sel and t >= r.a - 4 / V.sx and t <= r.b + 4 / V.sx -- on the stretch that is picked
    if o == "point" then
      if double then return twice("CCEVT_DBLCLK", n) end
      local a = B.get("CCEVT", f)
      g = inside and a[1] == "point" and carry(A.in_range(), r, a) or DRAG[a[1]](a, A.hot_pt.n)
      if g then g.click = nil end
      return g
    end
    if T.seg then
      if T.bending() then if double then CLICK.straight() return nil end return curvature(T.seg) end
      if double and B.get("CCSEG_DBLCLK", f)[1] == "straight" then CLICK.straight() return nil end
    end
    if n then
      A.focus = n
      if double then return twice("NOTE_DBLCLK", n) end
      local a = B.get("NOTE", f)
      if T.edge then g = drag("NOTEEDGE", n)
      elseif inside and a[1] == "move" and not a.copy then g = carry(A.in_range(), r, a)
      else g = DRAG[a[1]](a, n) end
      if g then g.click = click("NOTE_CLK", n) end
      return g
    end
    if double then
      g = twice("PIANOROLL_DBLCLK")
      if g then g.now = true end
      return g
    end
    g = drag("PIANOROLL")
    if g then g.click = click("PIANOROLL_CLK") end
    return g
  end
  if not q then return nil end
  if q.L == 4 then
    if tool == "draw" then return T.paint_velocity() end
    if n then
      A.focus = n
      g = velocity(n, { release = T.rel })
      g.click = function() if not n.sel then A.select({ n }) end S.click({ n }) end
      return g
    end
    A.lane = 4
    local a = B.get("PIANOROLL", f)
    g = marquee(a[1] == "marquee" and a or {})
    g.click = function() empty_click(q, f, double) end
    return g
  end
  if tool == "draw" then return draw(false, q)
  elseif tool == "smooth" then return smooth(false, q) elseif tool == "erase" then return erase(false, q) end
  local h = A.hot_pt
  if double then
    if h then return twice("CCEVT_DBLCLK", h.n, q) end
    return twice(T.seg and "CCSEG_DBLCLK" or "CCLANE_DBLCLK", n or targets(false, q)[1], q)
  end
  if T.bending() then g = curvature(T.seg)
  elseif T.part and (T.part ~= "body" or f == 0) then g = drag_box(T.the_box, T.part)
  else g = drag(h and "CCEVT" or n and "CCSEG" or "CCLANE", h and h.n or n, q) or DRAG.none() end
  g.click = function() -- a click on a curve selects its note
    local k = not A.d.wide[q.L] and (h and h.n or hit_curve(q, m.x, m.y, K.vis, sz(9)))
    if k then A.select({ k }, m.shift) S.click({ k }) elseif n then A.rng = nil else empty_click(q, f) end
  end
  return g
end

function T.paint_velocity()
  local q, x0, last = K.lane(4), m.x, nil
  local list, v0 = #A.sel > 0 and A.sel or A.d.notes, K.lane_v(q, m.y)
  A.lane = 4
  local done = {} -- what the pen has passed stays
  return {
    now = true, edit = { "Draw velocity", list },
    move = function()
      local v, ramp = K.lane_v(q, m.y), by_line()
      local a, va = ramp and x0 or last and last[1] or m.x, ramp and v0 or last and last[2] or v
      local xa, xb = min(a, m.x) - sz(3), max(a, m.x) + sz(3)
      if ramp then done = {} end
      for _, n in ipairs(list) do
        local x = K.X(n.on)
        if x >= xa and x <= xb then
          local k = m.x == a and 1 or max(0, min(1, (x - a) / (m.x - a)))
          done[n] = max(1, min(127, floor(va + (v - va) * k + .5)))
        end
        n.vel = done[n] or n.vel
      end
      last = { m.x, v }
      hint("Velocity " .. floor(v + .5))
    end,
  }
end

function T.cancel()
  local g = T.g
  T.g, T.hud = nil, nil
  if g and g.cancel then g.cancel() end
  if A.edit then A.cancel() end
end

-- 100 % feels like 25 % of the first version
local WHEEL = .25
local V_REVERSE = true
local H_REVERSE = true
-- a smooth wheel goes on after the finger has left: letting go of the modifier in the middle does not change what this turn does, a pause of 0.2 s ends it. Pressing another one does change it
local turn, turned = 0, -1
local function wheel(x, y)
  local ctx = U.ctx
  local raw, h = I.GetMouseWheel(ctx)
  if raw == 0 and h == 0 then return end
  if m.f ~= 0 or A.now - turned > .2 then turn = m.f end
  turned = A.now
  local shift, cmd, alt = turn & 1 ~= 0, turn & 2 ~= 0, turn & 4 ~= 0
  local k = WHEEL * A.prefs.wheel_speed
  local v = max(-3, min(3, raw)) * k
  local g = T.g
  if g and g.wheel then g.wheel(v, raw) return end
  if alt and A.tool == "smooth" then brush_size(v, raw) return end
  if cmd then K.zoom_x((1 + ((H_REVERSE and -0.15) or 0.15)) ^ v, x) return end
  local q = not in_roll(y) and K.lane_at(y)
  if alt then
    if q and q.L == 1 then local s = select(2, K.span(1)) A.set("bend_view", max(.25, min(A.d.cfg.range, s * 1.22 ^ -v)))
    else K.zoom_y((1 + ((V_REVERSE and -0.15) or 0.15)) ^ v, y) end
    return
  end
  if h ~= 0 then K.scroll(-h * k * sz(50), 0) end
  if v ~= 0 then
    if shift or q or y < K.ry then K.scroll(-v * sz(80), 0) else K.scroll(0, -v * sz(44)) end
  end
end

-- dragging towards an edge scrolls
local function edge_scroll(g)
  if g.still or not (T.over == "roll" or T.over == "lane" or T.over == "point") then return end
  local function out(v, from, a, b, w)
    local d = v > b - w and v > from and v - b + w or v < a + w and v < from and v - a - w or 0
    return max(-sz(30), min(sz(30), d)) * .4
  end
  local dx, dy = out(m.x, g.x, K.rx, K.rx + K.rw, sz(26)), g.roll and out(m.y, g.y, K.ry, K.ry + K.rh, sz(12)) or 0
  if dx < 0 and V.tx <= 0 then dx = 0 end
  if dx ~= 0 or dy ~= 0 then K.scroll(dx, dy) V.x, V.p = V.tx, V.tp end
end

-- one frame of the running gesture
local function run(g)
  local over = not I.IsMouseDown(U.ctx, T.button)
  if not g.on and (g.now or abs(m.x - g.x) + abs(m.y - g.y) >= sz(4)) then
    g.on = true
    if g.start and g.start(g) == false or g.edit and not A.begin(table.unpack(g.edit)) then T.g = nil return end
  end
  if g.on then
    edge_scroll(g)
    if g.edit then A.reset() end
    g.move((K.T(m.x) - g.t0) * V.sx, g.roll and (g.p0 - K.P(m.y)) * V.sy or m.y - g.y)
    if g.edit then A.touched() end
  end
  if T.g ~= g or not over then return end
  T.g = nil
  if not g.on then if g.click then g.click() end return end
  if g.up then g.up() end
  if g.edit and A.edit then A.finish() end
end
local function take_up(g) -- a gesture begins
  if not g then return end
  g.x, g.y, g.t0, g.p0, g.roll = m.x, m.y, K.T(m.x), K.P(m.y), in_roll(m.y)
  T.g = g
  run(g)
end

-- hot: the mouse is over the canvas and nothing covers it
function T.frame(hot)
  local ctx = U.ctx
  mods()
  local x, y = I.GetMousePos(ctx)
  if abs(x) < 1e6 and abs(y) < 1e6 then m.x, m.y = x, y end -- stays put while the position is unknown
  T.hud = nil
  local soon = T.soon
  if soon and A.now > soon.t then T.soon = nil A.act("expand", soon.slot) end
  local g = T.g
  if g then
    if g.cursor and g.on then I.SetMouseCursor(ctx, g.cursor) end
    run(g)
    if T.g == g and g.wheel then wheel(m.x, m.y) end
    return
  end
  if not hot then
    A.hover, A.hot_pt, A.hover_p, A.hot_title, A.hot_expand, T.over, T.seg, T.own = nil, nil, nil, nil, nil, nil, nil, nil
    return
  end
  local cur = hover_at(m.x, m.y)
  if cur then I.SetMouseCursor(ctx, cur) end
  wheel(m.x, m.y)
  if A.tool == "smooth" and A.prefs.brush_grid and A.now - (T.size_t or 0) < 1 then hint(K.reach_name()) end
  for b = 0, 2 do
    if I.IsMouseClicked(ctx, b) then
      T.button, T.pressed, T.soon = b, A.now, nil
      take_up(press(b, I.IsMouseDoubleClicked(ctx, b)))
      return
    end
  end
end

-- ── overlays ─────────────────────────────────────

local function dashed(dl, x, y0, y1, col)
  local s = sz(3)
  for y = y0, y1, s * 2 do I.DrawList_AddLine(dl, x, y, x, min(y1, y + s), col, sz(1.2)) end
end

-- the line about to be bent lights up
function T.draw_seg(dl, L, y)
  local h = T.g and T.g.on and T.seg or T.bending()
  if not h or h.L ~= L then return end
  local l, p = h.n.l[L], {}
  local a, b = l.t[h.i], l.t[h.i + 1]
  if not b then return end
  for k = 0, 24 do local t = a + (b - a) * k / 24 p[k * 2 + 1], p[k * 2 + 2] = K.X(h.n.on + t), y(h.n, C.at(l, k == 24 and b or t)) end
  I.DrawList_AddPolyline(dl, R.new_array(p), U.C.gold, 0, sz(2.2))
end
-- how wide the brush is
function T.draw_brush(dl)
  local r, W = K.reach(K.T(m.x)), U.C.white
  I.DrawList_AddCircleFilled(dl, m.x, m.y, r, U.alpha(W, 18))
  I.DrawList_AddCircle(dl, m.x, m.y, r, U.alpha(W, 150), 0, sz(1.3))
end

function K.over(dl)
  local Cc = U.C
  -- segments
  for _, n in ipairs(K.vis) do
    if n.segs then
      for _, c in ipairs(n.segs) do
        local x, y = K.X(n.on + c), K.Y(n.pitch + C.at(n.l[1], c))
        dashed(dl, x, y - max(V.sy, sz(16)), y + max(V.sy, sz(16)), n.sel and Cc.gold or U.alpha(Cc.gold, 120))
      end
    end
  end
  local r = A.rng
  if r and r.L == 1 then
    for _, n in ipairs(A.in_range()) do
      local a, b = max(r.a, n.on), min(r.b, n.off)
      local lo, hi = C.range(n.l[1], a - n.on, b - n.on)
      I.DrawList_AddRect(dl, K.X(a), K.Y(n.pitch + hi) - V.sy * .7, K.X(b), K.Y(n.pitch + lo) + V.sy * .7, U.alpha(Cc.gold, 170), sz(4), 0, sz(1.2))
    end
  end
  -- the pitch points that show
  if A.tool == "select" or A.tool == "draw" then
    if V.sy >= sz(9) and #A.sel <= 24 then
      for _, n in ipairs(A.sel) do
        if n.on < K.T(K.rx + K.rw) and n.off > V.x then K.each_point(n, 1, function(i, x) K.dot(dl, n, 1, i, x, K.Y(n.pitch + n.l[1].v[i]), Cc.white, Cc.ink) end) end
      end
    end
    T.draw_seg(dl, 1, function(n, v) return K.Y(n.pitch + v) end)
  end
  -- the live trail while re-performing
  if S.perf then
    for n, q in pairs(S.perf.cap) do
      local p, w = q[1], q[2]
      if w and w.n > 1 then
        for i = max(2, w.n - 400), w.n do
          local x, y = K.X(n.on + w.t[i]), K.Y(n.pitch + (p and C.at(p, w.t[i]) or 0))
          local h = sz(1.5) + min(V.sy * .43, sz(17)) * w.v[i] / 127
          I.DrawList_AddRectFilled(dl, K.X(n.on + w.t[i - 1]), y - h, x + 1, y + h, Cc.gold)
        end
      end
    end
  end
  for _, h in ipairs(T.handles() or {}) do
    local on = T.over == "handle" and T.hot.h == h.h or T.g and T.g.handle == h.h
    I.DrawList_AddCircleFilled(dl, h.x, h.y, sz(10), on and Cc.primary or U.alpha(Cc.card_hdr, 235))
    I.DrawList_AddCircle(dl, h.x, h.y, sz(10), on and Cc.primary_hi or Cc.line2, 0, 1)
    U.icon(dl, h.h.icon, h.x, h.y, sz(12), on and Cc.white or Cc.lane[h.h.L])
  end
  local g = T.g
  if g and g.draw and not g.over_lanes then g:draw(dl) end
  if A.tool == "smooth" and (T.over == "roll" or T.g and T.g.brush and T.g.roll) then T.draw_brush(dl) end
end

function K.over_lanes(dl)
  local Cc, g = U.C, T.g
  I.DrawList_PushClipRect(dl, K.rx, K.ry + K.rh, K.rx + K.rw, K.y + K.h, true)
  local b = T.box()
  if b then
    local col = U.mix(Cc.lane[b.L], Cc.white, .3)
    I.DrawList_AddRectFilled(dl, b.x0, b.q.y, b.x1, b.q.y + b.q.h, U.alpha(Cc.lane[b.L], 20))
    I.DrawList_AddRect(dl, b.x0, b.y0, b.x1, b.y1, U.alpha(col, 200), sz(3), 0, sz(1.2))
    local part, mid = g and nil or T.over == "lane" and T.part, (b.x0 + b.x1) / 2
    local function knob(x, y, id, round)
      local hot = part == id
      if round then
        I.DrawList_AddCircleFilled(dl, x, y, sz(hot and 5.5 or 4), hot and Cc.white or col)
      else
        I.DrawList_AddRectFilled(dl, x - sz(hot and 10 or 8), y - sz(2.5), x + sz(hot and 10 or 8), y + sz(2.5), hot and Cc.white or col, sz(3))
      end
    end
    knob(mid, b.y0, "top") knob(mid, b.y1, "bottom")
    if b.x1 - b.x0 > sz(44) then knob(b.x0, b.y0, "tl", true) knob(b.x1, b.y0, "tr", true) end
  elseif A.rng and K.lane(A.rng.L) then
    local q = K.lane(A.rng.L)
    I.DrawList_AddRectFilled(dl, K.X(A.rng.a), q.y, K.X(A.rng.b), q.y + q.h, U.alpha(Cc.lane[A.rng.L], 26))
  end
  if S.perf then
    for n, cap in pairs(S.perf.cap) do
      for L, w in pairs(cap) do
        local q = K.lane(L)
        if q and w.n > 1 then
          local p, j = {}, 0
          for i = max(1, w.n - 600), w.n do j = j + 1 p[j * 2 - 1], p[j * 2] = K.X(n.on + w.t[i]), K.lane_y(q, w.v[i]) end
          I.DrawList_AddPolyline(dl, R.new_array(p), Cc.gold, 0, sz(2))
        end
      end
    end
  end
  if g and g.draw and g.over_lanes then g:draw(dl) end
  if A.tool == "smooth" and T.over == "lane" and T.lane.L ~= 4 then T.draw_brush(dl) end
  if T.over == "lane" and T.seg then local q = T.lane T.draw_seg(dl, q.L, function(_, v) return K.lane_y(q, v) end) end
  I.DrawList_PopClipRect(dl)
end

-- the read-out next to the cursor
local tip_t, tip_id
-- the name plates and the knobs under a note are no widgets, their tooltips are timed here
local function canvas_tip()
  local id = not T.g and (T.over == "handle" and T.hot.h or A.hot_expand) or nil
  if id ~= tip_id then tip_id, tip_t = id, A.now end
  if not id or A.now - tip_t < .35 then return end
  if id == A.hot_expand then local a = require("actions").by.expand return U.tip(a.name, a.key, a.more, true) end
  local c = A.d.cfg
  U.tip(id.name, nil, id.more or id.L == 3 and "CC " .. c.tcc or c.press == "chan" and "Channel pressure" or c.press == "poly" and "Poly aftertouch" or "CC " .. c.press, true)
end
function T.draw_hud(dl)
  canvas_tip()
  if not T.hud then return end
  local Cc, w = U.C, U.text_w(T.hud, U.font, sz(12)) + sz(16)
  local x, y = m.x + sz(16), m.y - sz(30)
  if x + w > K.x + K.w then x = m.x - w - sz(12) end
  y = max(K.y + sz(2), y)
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + sz(22), U.alpha(Cc.title_bg, 240), sz(5))
  I.DrawList_AddRect(dl, x, y, x + w, y + sz(22), Cc.line2, sz(5), 0, 1)
  U.text(dl, x + sz(8), y + sz(11), Cc.text, T.hud, 12)
end

return T
