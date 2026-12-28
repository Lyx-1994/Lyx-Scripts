-- Canvas: layout, zoom and scroll, ruler, keys, note ribbons, lanes
local R = reaper
local U, C, M, O, A, S = require("ui"), require("curve"), require("model"), require("ops"), require("app"), require("sound")
local I, sz = U.I, U.sz
local floor, ceil, max, min, abs = math.floor, math.ceil, math.max, math.min, math.abs
local K = { vis = {} }

-- ── view ───────────────────────────────────────────────
-- x: time at the left edge, sx: pixels per tick, p: pitch at the top, sy: pixels per semitone. The t… ones are targets the view eases to
local V = { x = 0, sx = .1, p = 84, sy = 18, tx = 0, tsx = .1, tp = 84, tsy = 18 }
K.V = V

function K.X(t) return K.rx + (t - V.x) * V.sx end
function K.T(x) return V.x + (x - K.rx) / V.sx end
function K.Y(p) return K.ry + (V.p - p) * V.sy end
function K.P(y) return V.p - (y - K.ry) / V.sy end

local function limit()
  local len = A.d and max(A.d.len, A.b or 0, 3840) or 3840
  V.tsx = max(K.rw / (len * 1.6), min(4, V.tsx))
  V.tsy = max(4, min(sz(72), V.tsy))
  V.tx = max(-K.rw * .06 / V.tsx, min(max(0, len + K.rw * .4 / V.tsx - K.rw / V.tsx), V.tx))
  local rows = K.rh / V.tsy
  V.tp = rows >= 128 and 127.5 + (rows - 128) / 2 or max(rows - .5, min(127.5, V.tp))
end
function K.ease(dt)
  limit()
  local k = 1 - math.exp(-dt * 18)
  local function near(a, b, e) return abs(a - b) < e and b or a + (b - a) * k end
  -- while zooming the spot under the mouse stays put
  if V.ax then
    V.sx = abs(V.tsx / V.sx - 1) < .002 and V.tsx or V.sx * (V.tsx / V.sx) ^ k
    V.x = V.ax.t - V.ax.px / V.sx
    if V.sx == V.tsx then V.ax, V.tx = nil, V.x end
  else V.sx, V.x = V.tsx, near(V.x, V.tx, .3 / V.sx) end
  if V.ay then
    V.sy = abs(V.tsy / V.sy - 1) < .002 and V.tsy or V.sy * (V.tsy / V.sy) ^ k
    V.p = V.ay.p + V.ay.py / V.sy
    if V.sy == V.tsy then V.ay, V.tp = nil, V.p end
  else V.sy, V.p = V.tsy, near(V.p, V.tp, .3 / V.sy) end
end
-- the target edge is kept right while a zoom is still running, so a scroll or a page turn in the middle goes on from there instead of jumping back
local function aim_x() V.tx = V.ax.t - V.ax.px / V.tsx end
local function aim_y() V.tp = V.ay.p + V.ay.py / V.tsy end
function K.zoom_x(f, x)
  x = x or K.rx + K.rw / 2
  V.ax = { t = K.T(x), px = x - K.rx }
  V.tsx = V.tsx * f
  limit()
  aim_x()
end
function K.zoom_y(f, y)
  y = y or K.ry + K.rh / 2
  V.ay = { p = K.P(y), py = y - K.ry }
  V.tsy = V.tsy * f
  limit()
  aim_y()
end
function K.scroll(dx, dy) -- pixels. During a zoom the pinned spot moves along
  if V.ax then V.ax.t = V.ax.t + dx / V.sx aim_x() else V.tx = V.tx + dx / V.sx end
  if V.ay then V.ay.p = V.ay.p - dy / V.sy aim_y() else V.tp = V.tp - dy / V.sy end
  limit()
end
function K.go(x, p) -- the left edge goes to x, the top to p
  if x then V.ax, V.tx = nil, x end
  if p then V.ay, V.tp = nil, p end
end
-- frame list, or everything
function K.fit(list, jump)
  if not A.d then return end
  local all = not list or #list == 0
  list = all and A.d.notes or list
  local a, b, lo, hi = math.huge, 0, 127, 0
  for _, n in ipairs(list) do
    a, b = min(a, n.on), max(b, n.off)
    local x, y = 0, 0
    if n.l[1].n > 1 then x, y = C.range(n.l[1], 0, n.off - n.on) end
    lo, hi = min(lo, n.pitch + x), max(hi, n.pitch + y)
  end
  if #list == 0 then a, b, lo, hi = 0, max(A.b, 3840), 55, 72 end
  if all then a = max(0, min(a, A.a or 0)) end
  V.ax, V.ay = nil, nil
  V.tsx = K.rw * .92 / max(240, b - a)
  V.tx = (a + b) / 2 - K.rw / 2 / V.tsx
  V.tsy = max(sz(9), min(sz(30), K.rh / (hi - lo + 5)))
  V.tp = (lo + hi) / 2 + K.rh / 2 / V.tsy
  limit()
  if jump then V.x, V.sx, V.p, V.sy = V.tx, V.tsx, V.tp, V.tsy end
  return table.concat({ a, b, lo, hi }, " ")
end
-- the selection (or everything) ↔ the zoom from before. Still at the same target: back again. Another selection is framed first, the way back stays the same
local aim, back
function K.toggle_fit()
  local now = { V.tx, V.tsx, V.tp, V.tsy }
  local there = aim and back and abs(V.tsx / aim.sx - 1) < .01 and abs(V.tsy / aim.sy - 1) < .01 and abs(V.tx - aim.x) * V.tsx < K.rw / 2
  local what = K.fit(A.sel)
  if there and what == aim.what then
    V.tx, V.tsx, V.tp, V.tsy = table.unpack(back)
    back = nil
    return limit()
  end
  if not there then back = now end
  aim = { what = what, x = V.tx, sx = V.tsx, sy = V.tsy }
end
-- just opened: the edit cursor sits at 30 % of the view, long takes show eight bars; from the start when it is outside the item
function K.first_look()
  aim, back = nil, nil
  K.fit(nil, true)
  local w, t = K.rw / V.tsx, A.cur_t
  local bars = A.span(t or A.a, 32)
  if #A.d.notes == 0 then return end
  if w > bars * 1.5 then w = bars end
  if t and t >= A.a and t <= A.b then
    if A.looped then t = t % A.d.len end
    t = t - w * .3
  elseif w == bars then t = max(0, A.d.notes[1].on - 240)
  else return end
  local list = {} -- up and down it frames the notes of this stretch
  for _, n in ipairs(A.d.notes) do if n.on < t + w and n.off > t then list[#list + 1] = n end end
  K.fit(list)
  V.tsx = K.rw / w
  V.tx = t
  limit()
  V.x, V.sx, V.p, V.sy = V.tx, V.tsx, V.tp, V.tsy
end
function K.reveal(list) -- scroll there only when none of them is in view
  local w, h, n = K.rw / V.tsx, K.rh / V.tsy, list[1]
  for _, q in ipairs(list) do if q.on < V.tx + w and q.off > V.tx and q.pitch < V.tp and q.pitch > V.tp - h then return end end
  if not n then return end
  if n.on < V.tx or n.on > V.tx + w * .9 then K.go(n.on - w * .3) end
  if n.pitch > V.tp - 1 or n.pitch < V.tp - h + 1 then K.go(nil, n.pitch + h / 2) end
end
function K.show(t) -- turn the page when the playhead leaves the view
  local w = K.rw / V.tsx
  if t > V.tx + w * .94 or t < V.tx then K.go(t - w * .06) end
end

-- ── layout ─────────────────────────────────────────────

function K.layout(x, y, w, h)
  local p = A.prefs
  K.x, K.y, K.w, K.h = x, y, w, h
  K.kw = sz(72)
  K.rx, K.rw = x + K.kw, max(10, w - K.kw)
  K.ruler_h = sz(26)
  local lanes, total, gap = {}, 0, sz(5)
  if not p["show" .. p.solo] then p.solo = 0 end
  for slot = 1, 4 do -- height and visibility belong to the place, not to what it shows
    if p["show" .. slot] then
      local lh = sz(max(28, p["lane" .. slot]))
      lanes[#lanes + 1] = { L = A.lane_in(slot), slot = slot, h = lh }
      total = total + lh + gap
    end
  end
  -- short window: lanes give way, the notes keep at least 90 px
  local room = h - K.ruler_h - sz(90)
  local f = total > room and max(0, room) / total or 1
  K.rh = max(10, h - K.ruler_h - total * f)
  K.ry = y + K.ruler_h
  local ly = K.ry + K.rh
  if p.solo > 0 then -- the expanded lane takes the space of all of them
    for _, q in ipairs(lanes) do if q.slot == p.solo then q.h, lanes = total - gap, { q } break end end
  end
  for _, q in ipairs(lanes) do
    q.top = ly
    q.y = ly + gap * f
    q.h = max(1, q.h * f)
    ly = q.y + q.h
  end
  K.lanes = lanes
end
function K.lane_at(y) for _, q in ipairs(K.lanes) do if y >= q.top and y < q.y + q.h then return q, y < q.y end end end
function K.lane(L) for _, q in ipairs(K.lanes) do if q.L == L then return q end end end
function K.lane_name(L) return L > 4 and "CC " .. A.d.cfg.x[L - 4] or U.C.lane_name[L] end
function K.title_h(q) return min(sz(22), q.h * .6) end -- the part of the name plate that opens the sources

-- value range of a lane
function K.span(L)
  if L ~= 1 then return 0, 127 end
  local v = A.prefs.bend_view
  if v == 0 then v = K.bend_span or 1 end
  return -v, v
end
function K.peak(l) -- the widest bend
  if not l.peak then local a = 0 for i = 1, l.n do a = max(a, abs(l.v[i])) end l.peak = a end
  return l.peak
end
-- the pitch lane fits the visible (or selected) bends, but never while a button is held: the value reads the scale and the scale reads the value,
-- they would chase each other up to the bend limit
local function fit_bend()
  if K.bend_span and I.IsAnyMouseDown(U.ctx) then return end
  local m = 1
  for _, n in ipairs(#A.sel > 0 and A.sel or K.vis) do m = max(m, K.peak(n.l[1]) * 1.15) end
  K.bend_span = K.bend_span and K.bend_span + (m - K.bend_span) * .25 or m
end
function K.lane_y(q, v)
  local lo, hi = K.span(q.L)
  return q.y + sz(4) + (hi - v) / (hi - lo) * (q.h - sz(8))
end
function K.limits(L) if L == 1 then local r = A.d.cfg.range return -r, r end return 0, 127 end -- how far values may go
function K.lane_dv(q, dy) local lo, hi = K.span(q.L) return -dy / max(1, q.h - sz(8)) * (hi - lo) end -- pixels to a change of value
function K.lane_v(q, y) -- goes on beyond the lane's edges
  local lo, hi = K.limits(q.L)
  return max(lo, min(hi, select(2, K.span(q.L)) + K.lane_dv(q, y - q.y - sz(4))))
end

-- brush radius in pixels: any size, or a note value (from 1 on: bars)
K.NOTE = { 1 / 64, 1 / 32, 1 / 16, 1 / 8, 1 / 4, 1 / 2, 1, 2, 4, 8 }
function K.reach(t)
  local p = A.prefs
  if not p.brush_grid then return sz(p.brush) end
  local qn = p.brush_note * 4
  if qn >= 4 then local a, b = A.bar_at(t) qn = p.brush_note * (b - a) end
  return max(sz(3), A.span(t, qn) * V.sx / 2)
end
function K.reach_name()
  local s = A.prefs.brush_note
  return s < 1 and string.format("1/%d", 1 / s) or string.format(s == 1 and "%d bar" or "%d bars", s)
end

-- ── background ───────────────────────────────────────────

local BLACK = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }
local bars = {}
local function bar(m)
  if A.map_dirty then bars, A.map_dirty = {}, nil end
  local b = bars[m]
  if not b then
    local _, a, e, num, den = R.TimeMap_GetMeasureInfo(0, m)
    b = { A.from_qn(a), A.from_qn(e), num, den, a, e }
    bars[m] = b
  end
  return b
end

-- visible grid lines; level 3 bar, 2 beat, 1 grid
local function grid_lines()
  local out = {}
  local q0 = A.qn(V.x)
  local _, qa = R.TimeMap_QNToMeasures(0, max(0, q0))
  local m = K.first_bar or 0
  -- walk from the last position
  while m > 0 and bar(m)[5] > qa + 1e-6 do m = m - 1 end
  while bar(m)[2] <= V.x and bar(m)[2] > bar(m)[1] do m = m + 1 end
  K.first_bar = m
  local right = V.x + K.rw / V.sx
  local step = A.grid_qn()
  while true do
    local b = bar(m)
    if b[1] > right or b[2] <= b[1] then break end
    local w = (b[2] - b[1]) * V.sx
    local skip = w < sz(9) and 8 or w < sz(18) and 4 or w < sz(36) and 2 or 1
    if m % skip == 0 then
      out[#out + 1] = { K.X(b[1]), 3, (w * skip >= sz(30)) and tostring(m + 1 + A.bar0) or nil }
      local beat, px = 4 / b[4], w / (b[6] - b[5]) -- length of a beat, pixels to a quarter note
      if beat * px >= sz(7) then
        local g = step * px >= sz(7) and step or nil
        for k = 1, b[3] - 1 do
          local x = K.X(A.from_qn(b[5] + k * beat))
          out[#out + 1] = { x, 2, beat * px >= sz(44) and (m + 1 + A.bar0) .. "." .. (k + 1) or nil }
        end
        if g then
          local n = floor((b[6] - b[5]) / g + 1e-6)
          for k = 1, n - 1 do
            local t = k * g
            if k % 2 == 1 then t = t + A.g.swing / 2 * g end
            if abs(t / beat - floor(t / beat + .5)) > 1e-3 then out[#out + 1] = { K.X(A.from_qn(b[5] + t)), 1 } end
          end
        end
      end
    end
    m = m + 1
  end
  return out
end

-- one shade and one line per octave: the black keys and C, or with a scale the notes outside it and its key note. The rest of the scale is told by the keys on the left
local function rows(dl)
  local Cc, x2, sc, h = U.C, K.rx + K.rw, A.scale, V.sy / 2
  I.DrawList_AddRectFilled(dl, K.rx, K.ry, x2, K.ry + K.rh, Cc.row)
  for p = max(0, floor(K.P(K.ry + K.rh))), min(127, ceil(K.P(K.ry))) do
    local y, dark = K.Y(p), BLACK[p % 12]
    if not sc.chromatic then dark = not O.in_scale(sc, p) end
    if dark then I.DrawList_AddRectFilled(dl, K.rx, y - h, x2, y + h, sc.chromatic and Cc.black_row or Cc.scale_off) end
    if p % 12 == (sc.chromatic and 0 or sc.key) then I.DrawList_AddLine(dl, K.rx, y + h, x2, y + h, Cc.octave, 1) end
  end
end
-- another tuning: where the selected notes, or the one under the mouse, should sit
local function tuned(dl, n)
  local y = K.Y(O.nearest(A.scale, O.centre(n, K.tps(n))))
  I.DrawList_AddLine(dl, K.X(n.on) - sz(6), y, K.X(n.off) + sz(6), y, U.alpha(U.C.gold, 190), 1)
end

-- ── notes ──────────────────────────────────────────────

local function tps(n) if not n.tps then n.tps = A.tps(n.on) end return n.tps end
K.tps = tps

-- velocity colours as in the MIDI editor: the colour map from the preferences, else the one of the current theme, else our own ramp
local map, map_key, map_t
local function read_png(path)
  local bmp = R.JS_LICE_LoadPNG and path and R.JS_LICE_LoadPNG(path)
  if not bmp then return nil end
  local t = nil
  if R.JS_LICE_GetWidth(bmp) >= 140 then -- 12 pitch classes, 128 velocities, channels; the note fill is the upper half
    t = {}
    local y = R.JS_LICE_GetHeight(bmp) // 4
    for v = 0, 127 do t[v] = (R.JS_LICE_GetPixel(bmp, 12 + v, y) & 0xFFFFFF) << 8 | 255 end
  end
  R.JS_LICE_DestroyBitmap(bmp)
  return t
end
local function theme_png()
  local file = R.GetLastColorThemeFile() or ""
  local f = file:match("%.ReaperTheme$") and io.open(file, "r")
  if not f then return nil end
  local dir = f:read("a"):match("ui_img=([^\r\n]+)") f:close()
  return dir and file:match("^(.*[/\\])") .. dir .. "/midi_note_colormap.png"
end
local function colour_map()
  if map_t and A.now - map_t < 1 then return map end
  map_t = A.now
  local _, own = R.get_config_var_string("mididefcolormap")
  local key = tostring(own) .. "|" .. tostring(R.GetLastColorThemeFile()) .. "|" .. tostring(U.C)
  if key == map_key then return map end
  map_key = key
  if own and own ~= "" and not own:match("^/") and not own:match("^%a:") then own = R.GetResourcePath() .. "/" .. own end
  local px = read_png(own ~= "" and own or nil) or read_png(theme_png())
  local Cc = U.C
  if not px then map = { n = Cc.tint.n, on = Cc.tint, sel = Cc.tint_sel } return map end
  map = { n = 63, on = {}, sel = {} }
  for i = 0, 63 do
    local c = px[floor(i / 63 * 127 + .5)]
    map.on[i], map.sel[i] = c, U.mix(c, Cc.white, .34)
  end
  return map
end
function K.vel_colour(v, sel) local q = colour_map() return q[sel and "sel" or "on"][floor(max(0, min(127, v)) / 127 * q.n + .5)] end

-- samples of a ribbon: position, bend, thickness, tint. Only what is visible, redone when the zoom or a curve changes
local function ribbon(n)
  local l1, l2, l3, len = n.l[1], n.l[2], n.l[3], n.off - n.on
  local step = max(2, sz(3)) / V.sx
  local a, b = max(0, V.x - n.on), min(len, V.x + K.rw / V.sx - n.on)
  local r, mode = n.rb, A.prefs.colour
  if r and r.mode == mode and r.l1 == l1 and r.l2 == l2 and r.l3 == l3 and r.len == len and r.sx == V.sx and r.vel == n.vel and a >= r.a and b <= r.b then return r end
  local pad = K.rw / V.sx * .5
  local i0, i1 = floor(max(0, a - pad) / step), ceil(min(len, b + pad) / step)
  local cnt = i1 - i0 + 1
  r = { mode = mode, l1 = l1, l2 = l2, l3 = l3, len = len, sx = V.sx, vel = n.vel, a = i0 == 0 and 0 or i0 * step, b = i1 * step >= len and len or i1 * step, n = cnt, x = {} }
  local at = i0 * step
  r.p = l1.n == 1 and l1.v[1] or C.sample(l1, at, step, cnt)
  local has = A.d.seen[2] or l2.n > 1 or not l2.virtual
  r.w = not has and n.vel or l2.n == 1 and l2.v[1] or C.sample(l2, at, step, cnt)
  if mode == "pressure" then r.c = r.w else r.c = l3.n == 1 and l3.v[1] or C.sample(l3, at, step, cnt) end
  for i = 1, cnt do r.x[i] = min(len, at + (i - 1) * step) * V.sx end
  if type(r.p) == "table" then r.p[cnt] = C.at(l1, min(len, i1 * step)) end
  r.flat = type(r.p) ~= "table" and type(r.w) ~= "table" and (type(r.c) ~= "table" or mode ~= "timbre")
  if not r.flat then
    if type(r.p) ~= "table" then local v = r.p r.p = {} for i = 1, cnt do r.p[i] = v end end
    if type(r.w) ~= "table" then local v = r.w r.w = {} for i = 1, cnt do r.w[i] = v end end
    if type(r.c) ~= "table" then local v = r.c r.c = {} for i = 1, cnt do r.c[i] = v end end
  end
  n.rb = r
  return r
end

local function thick(v) return sz(1.2) + min(V.sy * .43, sz(17)) * max(0, min(127, v)) / 127 end

local function colour_of(n) -- colour modes with one colour per note
  local Cc, m = U.C, A.prefs.colour
  if m == "channel" then return Cc.chan[n.ch % 16] or Cc.dim end
  if m == "velocity" then return K.vel_colour(n.vel) end
  local c = O.centre(n, tps(n))
  local off = abs(c - O.nearest(A.scale, c)) * 100
  return U.mix(U.mix(Cc.lane[1], Cc.gold, min(1, off / 18)), Cc.danger, max(0, min(1, (off - 18) / 25)))
end

-- three states, told apart at a glance: normal = solid colour; selected = brighter, white frame, a glow around it; muted = a hollow grey frame in every colour mode
local function draw_note(dl, n, hot)
  local Cc = U.C
  local x0, x1 = K.X(n.on), K.X(n.off)
  local y, h = K.Y(n.pitch), V.sy / 2
  local w = x1 - x0
  local mode = A.prefs.colour
  local q = mode == "pressure" and colour_map() or { n = 24, on = Cc.tint, sel = Cc.tint_sel }
  local tint, steps = q[n.sel and "sel" or "on"], q.n / 127
  local one = mode ~= "timbre" and mode ~= "pressure" and colour_of(n)
  if n.mute then one = w < sz(5) and Cc.mute or Cc.mute_fill elseif one and n.sel then one = U.mix(one, Cc.white, .34) end
  local frame, fw = n.sel and Cc.white or n.mute and (hot and Cc.dim or Cc.mute) or hot and U.alpha(Cc.white, 110) or nil, n.sel and sz(1.8) or n.mute and sz(1.3) or 1
  local glow = n.sel and U.alpha(Cc.white, 46)
  if w < sz(5) then -- too small for detail
    local v = C.at(n.l[1], 0)
    I.DrawList_AddRectFilled(dl, x0, K.Y(n.pitch + v) - h * .6, max(x0 + 2, x1), K.Y(n.pitch + v) + h * .6, n.sel and Cc.white or one or tint[floor(max(0, min(127, C.at(n.l[mode == "pressure" and 2 or 3], (n.off - n.on) / 2))) * steps + .5)])
    return
  end
  local r = ribbon(n)
  -- the nominal slot, so the deviation shows
  if V.sy >= sz(7) then
    I.DrawList_AddRectFilled(dl, x0, y - h + 1, x1, y + h - 1, n.sel and Cc.slot_sel or hot and U.alpha(Cc.white, 24) or Cc.slot, sz(3))
    if n.sel then I.DrawList_AddRect(dl, x0, y - h + 1, x1, y + h - 1, Cc.primary_hi, sz(3), 0, 1) end
  end
  local clip_l, clip_r = K.rx - sz(8), K.rx + K.rw + sz(8)
  if r.flat then
    local t, cy = thick(r.w), K.Y(n.pitch + r.p)
    local col = one or tint[floor(max(0, min(127, type(r.c) == "table" and r.c[1] or r.c)) * steps + .5)]
    local ra = min(t, sz(4), w / 2)
    if glow then I.DrawList_AddRect(dl, x0 - 1, cy - t - 1, x1 + 1, cy + t + 1, glow, ra, 0, sz(6)) end
    I.DrawList_AddRectFilled(dl, x0, cy - t, x1, cy + t, col, ra)
    if frame then local e = n.sel and 1 or 0 I.DrawList_AddRect(dl, x0 - e, cy - t - e, x1 + e, cy + t + e, frame, ra, 0, fw) end
    return
  end
  local X, P, W, T, base = r.x, r.p, r.w, r.c, K.Y(n.pitch)
  local sy, o0 = V.sy, sz(1.2)
  local k = min(sy * .43, sz(17)) / 127
  local first, last = 1, r.n
  while first < last - 1 and x0 + X[first + 1] < clip_l do first = first + 1 end
  while last > first + 1 and x0 + X[last - 1] > clip_r do last = last - 1 end
  -- centre line and outline, points are reused while nothing moves
  local key = x0 .. "," .. base .. "," .. sy .. "," .. first .. "," .. last
  if r.key ~= key then
    r.key = key
    local mid, edge, m = {}, {}, last - first + 1
    for i = first, last do
      local j, x, yy, hh = i - first + 1, x0 + X[i], base - P[i] * sy, o0 + W[i] * k
      mid[j * 2 - 1], mid[j * 2] = x, yy
      edge[j * 2 - 1], edge[j * 2] = x, yy - hh
      edge[(2 * m - j) * 2 + 1], edge[(2 * m - j) * 2 + 2] = x, yy + hh
    end
    r.mid, r.edge = R.new_array(mid), R.new_array(edge)
  end
  if glow then I.DrawList_AddPolyline(dl, r.edge, glow, I.DrawFlags_Closed, sz(6)) end
  local ax, ay, ah = x0 + X[first], base - P[first] * sy, o0 + W[first] * k
  for i = first + 1, last do
    local bx, by, bh = x0 + X[i], base - P[i] * sy, o0 + W[i] * k
    local c = T[i - 1]
    c = c < 0 and 0 or c > 127 and 127 or c
    -- 0.8 px overlap hides the seams
    I.DrawList_AddQuadFilled(dl, ax, ay - ah, bx + .8, by - bh, bx + .8, by + bh, ax, ay + ah, one or tint[floor(c * steps + .5)])
    ax, ay, ah = bx, by, bh
  end
  if frame then I.DrawList_AddPolyline(dl, r.edge, frame, I.DrawFlags_Closed, fw) end
  if sy >= sz(8) then I.DrawList_AddPolyline(dl, r.mid, n.mute and U.alpha(Cc.mute, 130) or n.sel and U.alpha(Cc.ink, 170) or U.alpha(Cc.ink, 120), 0, sz(1.2)) end
end

local function label(dl, n)
  local x0, x1 = K.X(n.on), K.X(n.off)
  if x1 - x0 < sz(30) or V.sy < sz(8) then return end
  local name, c = O.cents(O.centre(n, tps(n)))
  local t = abs(c) >= 3 and name .. (c > 0 and " +" or " −") .. abs(c) or name
  local x = max(x0, K.rx) + sz(5)
  local w = U.text_w(t, U.bold, sz(10))
  if x + w > x1 - sz(2) then t = name end
  -- it sits on the highest spot of the ribbon below it
  local r, top = n.rb, K.Y(n.pitch) - V.sy / 2 + sz(3)
  if r and r.flat then top = min(top, K.Y(n.pitch + r.p) - thick(r.w))
  elseif r then
    local i = max(1, floor((x - x0 - r.x[1]) / max(1e-6, (r.x[2] or 1) - r.x[1])))
    while i <= r.n and x0 + r.x[i] <= x + w do top = min(top, K.Y(n.pitch + r.p[i]) - thick(r.w[i])) i = i + 1 end
  end
  local y = top - sz(8)
  U.text(dl, x + 1, y + 1, U.alpha(U.C.bg, 200), t, 10, U.bold)
  U.text(dl, x, y, n.sel and U.C.white or n.mute and U.C.mute or U.C.dim, t, 10, U.bold)
end

-- ── lanes ────────────────────────────────────────────

-- a curve as a polyline; points sharing a pixel collapse to their extremes
local function trace(l, len, a, b)
  local q = l.tr
  if q and q.sx == V.sx and q.len == len and a >= q.a and b <= q.b then return q end
  local pad = K.rw / V.sx * .5
  a, b = max(0, a - pad), min(max(len, l.t[l.n]), b + pad)
  local x, v, m, sx = {}, {}, 0, V.sx
  local function add(px, val) if m > 0 and val == v[m] and px - x[m] < .05 then return end m = m + 1 x[m], v[m] = px, val end -- a doubled point makes the line taper
  local i = max(1, C.find(l, a))
  add(a * sx, C.at(l, a))
  local col, lo, hi, from, to = -1, nil, nil, nil, nil
  local function flush() -- in the direction it went: falling values draw the high one first
    if not lo then return end
    local a, b = lo, hi
    if to < from then a, b = hi, lo end
    if a ~= v[m] then add(col, a) end
    if b ~= a then add(col, b) end
    lo, hi = nil, nil
  end
  while i <= l.n and l.t[i] <= b do
    local t, val, s = l.t[i], l.v[i], l.s[i]
    local px = t * sx
    if t >= a then
      local c = floor(px)
      local prev = i > 1 and l.s[i - 1] or 0
      if c == floor(col) and lo then lo, hi, col, to = min(lo, val), max(hi, val), px, val
      else
        flush()
        if prev == 0 and i > 1 and px - x[m] > sz(5) then add(px - .01, l.v[i - 1]) end -- only a longer hold is drawn as a step
        if px - (x[m] or 0) > 2 or i == 1 then add(px, val) else col, lo, hi, from, to = px, val, val, val, val end
      end
    end
    if s > 1 and i < l.n then
      flush()
      local t1 = l.t[i + 1]
      local k = max(2, min(60, floor((t1 - t) * sx / 4)))
      for j = 1, k - 1 do local tt = t + (t1 - t) * j / k if tt >= a and tt <= b then add(tt * sx, C.at(l, tt)) end end
    end
    i = i + 1
  end
  flush()
  add(b * sx, C.at(l, b))
  q = { sx = V.sx, len = len, a = a <= 0 and 0 or a, b = b >= len and math.huge or b, x = x, v = v, n = m }
  l.tr = q
  return q
end

local function lane_curve(dl, q, n, col, th)
  local l, len = n.l[q.L], n.off - n.on
  local a, b = max(0, V.x - n.on), min(len, V.x + K.rw / V.sx - n.on)
  local tr = trace(l, len, a, b)
  local x0, lo, hi = K.X(n.on), K.span(q.L)
  local top, k = q.y + sz(4), (q.h - sz(8)) / (hi - lo)
  local key = x0 .. "," .. top .. "," .. k .. "," .. hi .. "," .. len
  if tr.key ~= key then
    tr.key = key
    local p, m, stop, j = {}, tr.n, len * V.sx, 0
    for i = 1, m do
      local x = tr.x[i]
      if x > stop then -- the tail is drawn on its own
        if j > 0 then p[j * 2 + 1], p[j * 2 + 2] = x0 + stop, top + (hi - C.at(l, len)) * k j = j + 1 end
        break
      end
      j = j + 1
      p[j * 2 - 1], p[j * 2] = x0 + x, top + (hi - max(lo, min(hi, tr.v[i]))) * k
    end
    if j == 1 then p[3], p[4] = x0 + stop, p[2] end
    tr.arr = R.new_array(p)
  end
  I.DrawList_AddPolyline(dl, tr.arr, col, 0, th)
end

-- the fill under selected notes, pixel-aligned columns leave no seams
local function lane_fill(dl, q, n, col)
  local l, len = n.l[q.L], n.off - n.on
  local xa, xb = floor(max(K.rx, K.X(n.on))), floor(min(K.rx + K.rw, K.X(n.off)))
  if xb <= xa then return end
  local lo, hi = K.span(q.L)
  local top, k = q.y + sz(4), (q.h - sz(8)) / (hi - lo)
  local base = q.L == 1 and top + hi * k or q.y + q.h
  if l.n == 1 then
    I.DrawList_AddRectFilled(dl, xa, top + (hi - l.v[1]) * k, xb, base, col)
    return
  end
  local w = max(2, sz(2))
  local cnt = ceil((xb - xa) / w)
  local v = C.sample(l, K.T(xa) - n.on, w / V.sx, cnt)
  for i = 1, cnt do
    local x = xa + (i - 1) * w
    I.DrawList_AddRectFilled(dl, x, top + (hi - max(lo, min(hi, v[i]))) * k, min(xb, x + w), base, col)
  end
end

-- points that show: enough room on both sides, or the end of a longer slope
function K.shown(l, i)
  local a = i > 1 and (l.t[i] - l.t[i - 1]) * V.sx or math.huge
  local b = i < l.n and (l.t[i + 1] - l.t[i]) * V.sx or math.huge
  if l.n == 1 then return false end
  return min(a, b) >= sz(8) or i > 1 and l.s[i - 1] ~= 0 and a >= sz(14) or i < l.n and l.s[i] ~= 0 and b >= sz(14)
end
-- do all points inside [a, b] show? then they move as points, else as a stretch
function K.loose(l, a, b)
  local i, j = C.find(l, a - 1e-6) + 1, C.find(l, b)
  for k = i, j do if not K.shown(l, k) then return false end end
  return j >= i
end
-- every point on screen that shows
function K.each_point(n, L, f)
  local l = n.l[L]
  for i = max(1, C.find(l, V.x - n.on)), l.n do
    local x = K.X(n.on + l.t[i])
    if x > K.rx + K.rw + 5 or l.t[i] > n.off - n.on then break end
    if x > K.rx - 5 and K.shown(l, i) then f(i, x) end
  end
end
function K.dot(dl, n, L, i, x, y, col, ring)
  local h, r = A.hot_pt, A.rng
  local hot = h and h.n == n and h.L == L and h.i == i
  local t = n.on + n.l[L].t[i]
  local picked = r and r.L == L and n.sel and t >= r.a and t <= r.b
  local s = sz((hot or picked) and 4.5 or 3)
  I.DrawList_AddCircleFilled(dl, x, y, s, picked and U.C.gold or hot and U.C.white or col)
  I.DrawList_AddCircle(dl, x, y, s, ring, 0, 1)
end

local function draw_lane(dl, q, lines)
  local Cc, L = U.C, q.L
  local x2, col = K.rx + K.rw, Cc.lane[L]
  I.DrawList_AddRectFilled(dl, K.x, q.top, x2, q.y, Cc.bg)
  I.DrawList_AddRectFilled(dl, K.rx, q.y, x2, q.y + q.h, Cc.field)
  I.DrawList_PushClipRect(dl, K.rx, q.y, x2, q.y + q.h, true)
  for _, g in ipairs(lines) do if g[2] > 1 then I.DrawList_AddLine(dl, g[1], q.y, g[1], q.y + q.h, g[2] == 3 and Cc.beat or Cc.grid, 1) end end
  if L == 1 then
    local lo, hi = K.span(1)
    local step = hi > 24 and 12 or hi > 8 and 4 or hi > 3 and 1 or .5
    for v = -floor(hi / step) * step, hi, step do
      local y = K.lane_y(q, v)
      I.DrawList_AddLine(dl, K.rx, y, x2, y, v == 0 and Cc.octave or Cc.grid, 1)
    end
  else
    local y = K.lane_y(q, 64)
    I.DrawList_AddLine(dl, K.rx, y, x2, y, Cc.grid, 1)
  end
  local wide = A.d.wide[L] -- one curve for the whole take: drawn as a single line with its points
  local vis, any = wide and { wide } or K.vis, wide or #A.sel > 0
  if L == 4 then
    local base = q.y + q.h
    for pass = 1, 2 do
      for _, n in ipairs(K.vis) do
        if (pass == 2) == n.sel then
          local c = n.mute and Cc.mute or K.vel_colour(n.vel, n.sel)
          if any and not n.sel then c = U.alpha(c, 120) end
          local x, y = K.X(n.on), K.lane_y(q, n.vel)
          I.DrawList_AddRectFilled(dl, x, y, x + sz(2), base, U.alpha(c, (c & 255) * .75))
          I.DrawList_AddCircleFilled(dl, x + sz(1), y, sz(n.sel and 4 or 3.4), n.mute and Cc.mute_fill or c)
          if n.sel or n.mute then I.DrawList_AddCircle(dl, x + sz(1), y, sz(n.sel and 4 or 3.4), n.sel and Cc.white or c, 0, sz(1.3)) end
          local rx, ry = K.X(n.off), K.lane_y(q, n.rvel)
          if rx - x > sz(12) then
            I.DrawList_AddLine(dl, rx, ry, rx, base, U.alpha(c, (c & 255) * .3), 1)
            I.DrawList_AddCircle(dl, rx, ry, sz(3), c, 0, sz(1.3))
          end
        end
      end
    end
  else
    for _, n in ipairs(vis) do if not n.sel then lane_curve(dl, q, n, n.mute and U.alpha(Cc.mute, any and 60 or 130) or U.alpha(col, any and 70 or n == A.hover and 255 or 190), sz(any and 1 or 1.4)) end end
    if any then
      local few = 0
      for _, n in ipairs(vis) do if n.sel then few = few + 1 end end
      if few <= 24 then for _, n in ipairs(vis) do if n.sel then lane_fill(dl, q, n, U.alpha(col, 38)) end end end
      for _, n in ipairs(vis) do if n.sel then lane_curve(dl, q, n, U.mix(col, Cc.white, .18), sz(1.8)) end end
      if few <= 24 then for _, n in ipairs(vis) do if n.sel then K.each_point(n, L, function(i, x) K.dot(dl, n, L, i, x, K.lane_y(q, n.l[L].v[i]), U.mix(col, Cc.white, .18), Cc.field) end) end end end
    end
  end
  I.DrawList_PopClipRect(dl)
  -- the name plate
  local on = A.lane == L
  I.DrawList_AddRectFilled(dl, K.x, q.y, K.rx - 1, q.y + q.h, on and Cc.card_hdr or Cc.panel)
  if A.hot_expand == q.slot then I.DrawList_AddRectFilled(dl, K.x, q.y, K.rx - 1, q.y + q.h, Cc.ghost_h) end
  if on then I.DrawList_AddRectFilled(dl, K.x, q.y, K.x + sz(3), q.y + q.h, col) end
  if q.h >= sz(16) then
    local hot, h = A.hot_title == q.slot, K.title_h(q)
    if hot then I.DrawList_AddRectFilled(dl, K.x + sz(4), q.y + sz(1), K.rx - sz(2), q.y + h - sz(1), Cc.ghost_a, sz(4)) end
    U.text(dl, K.x + sz(8), q.y + h / 2, (on or hot) and Cc.text or Cc.dim, K.lane_name(L):upper(), 9, U.bold)
    U.icon(dl, "down", K.rx - sz(8), q.y + h / 2, sz(8), hot and Cc.text or Cc.dim)
    if q.h >= sz(44) then U.text(dl, K.rx - sz(6), q.y + q.h - sz(9), Cc.faint, L == 1 and string.format("±%.3g", select(2, K.span(1))) or "0–127", 9, U.mono, 1) end
  end
end

-- ── ruler and keys ───────────────────────────────

local function draw_ruler(dl, lines)
  local Cc, y, h = U.C, K.y, K.ruler_h
  I.DrawList_AddRectFilled(dl, K.x, y, K.x + K.w, y + h, Cc.title_bg)
  I.DrawList_PushClipRect(dl, K.rx, y, K.rx + K.rw, y + h, true)
  -- the item's extent
  local a, b = K.X(A.a), K.X(A.b)
  I.DrawList_AddRectFilled(dl, a, y + h - sz(3), b, y + h, U.alpha(Cc.primary, 150))
  -- the loop range
  local la, lb = R.GetSet_LoopTimeRange(false, true, 0, 0, false)
  if lb > la then I.DrawList_AddRectFilled(dl, K.X(A.tick(la)), y, K.X(A.tick(lb)), y + sz(4), U.alpha(Cc.gold, R.GetSetRepeat(-1) == 1 and 230 or 110)) end
  for _, g in ipairs(lines) do
    if g[2] > 1 then I.DrawList_AddLine(dl, g[1], y + (g[2] == 3 and sz(4) or sz(16)), g[1], y + h, g[2] == 3 and Cc.bar or Cc.beat, 1) end
    if g[3] then U.text(dl, g[1] + sz(4), y + sz(11), g[2] == 3 and Cc.text or Cc.faint, g[3], g[2] == 3 and 11 or 9, U.mono) end
  end
  if A.cur_t then
    local x = K.X(A.cur_t)
    I.DrawList_AddTriangleFilled(dl, x - sz(4.5), y + h - sz(9), x + sz(4.5), y + h - sz(9), x, y + h - sz(2), Cc.gold)
  end
  I.DrawList_PopClipRect(dl)
end

local function draw_keys(dl)
  local Cc, x2 = U.C, K.rx - 1
  local held = {}
  for _, v in pairs(S.voices) do held[v.key] = v end
  I.DrawList_PushClipRect(dl, K.x, K.ry, x2, K.ry + K.rh, true)
  local white, black = U.mix(Cc.text, Cc.bg, .22), U.mix(Cc.bg, 0x000000FF, .45)
  I.DrawList_AddRectFilled(dl, K.x, K.ry, x2, K.ry + K.rh, white)
  local h, sc, bx = V.sy / 2, A.scale, K.x + (x2 - K.x) * .62
  local low, high = max(0, floor(K.P(K.ry + K.rh))), min(127, ceil(K.P(K.ry)))
  if not sc.chromatic then -- the white keys of the scale light up in their full shape, the key note more
    for p = low, high do
      if O.in_scale(sc, p) and not BLACK[p % 12] then
        local y, col = K.Y(p), U.mix(white, Cc.primary, p % 12 == sc.key and .8 or .4)
        I.DrawList_AddRectFilled(dl, K.x, y - h, x2, y + h, col)
        I.DrawList_AddRectFilled(dl, bx, BLACK[(p + 1) % 12] and y - V.sy or y - h, x2, BLACK[(p - 1) % 12] and y + V.sy or y + h, col)
      end
    end
  end
  for p = low, high do
    local y, pc = K.Y(p), p % 12
    local root = not sc.chromatic and pc == sc.key
    if pc == 0 or pc == 5 then I.DrawList_AddLine(dl, K.x, y + h, x2, y + h, U.alpha(black, 200), 1) end
    if BLACK[pc] then
      I.DrawList_AddRectFilled(dl, K.x, y - h, bx, y + h, sc.chromatic and black or U.mix(black, Cc.primary, root and .9 or O.in_scale(sc, p) and .5 or 0), sz(2), I.DrawFlags_RoundCornersRight)
      I.DrawList_AddLine(dl, bx, y, x2, y, U.alpha(black, 70), 1)
    end
    local v = held[p]
    if v then
      I.DrawList_AddRectFilled(dl, K.x, y - h, x2, y + h, U.alpha(Cc.primary_hi, 235), sz(2))
      -- pressure bar and bend marker
      local pr, by = max(v.c[2], v.poly) / 127, K.Y(p + v.c[1])
      I.DrawList_AddRectFilled(dl, K.x, y - h * .5, K.x + (x2 - K.x) * pr, y + h * .5, Cc.gold, sz(2))
      I.DrawList_AddLine(dl, K.x, by, x2, by, Cc.white, sz(1.5))
    elseif A.key_down == p or (A.hover_p == p and not BLACK[pc]) then
      I.DrawList_AddRectFilled(dl, BLACK[pc] and K.x or K.x + 0, y - h, x2, y + h, A.key_down == p and U.alpha(Cc.primary_hi, 220) or U.alpha(Cc.primary, 90))
    end
    if pc == 0 and V.sy >= sz(5) or root and V.sy >= sz(11) or V.sy >= sz(26) then U.text(dl, BLACK[pc] and bx - sz(5) or x2 - sz(sc.plain and 5 or 10), y, BLACK[pc] and white or Cc.ink, O.name(p), V.sy < sz(9) and 8 or 10, U.mono, 1) end
  end
  -- another tuning: a tick where every degree really sits
  if not sc.plain and V.sy >= sz(6) then
    for o = low // 12 * 12, high, 12 do
      for i = 1, #sc do local y = K.Y(o + sc[i]) I.DrawList_AddLine(dl, x2 - sz(7), y, x2, y, Cc.gold, sz(1.5)) end
    end
  end
  I.DrawList_PopClipRect(dl)
end

-- ── the whole picture ──────────────────────────────────

function K.draw(dl)
  local Cc = U.C
  local lines = grid_lines()
  I.DrawList_PushClipRect(dl, K.x, K.y, K.x + K.w, K.y + K.h, true)
  I.DrawList_PushClipRect(dl, K.rx, K.ry, K.rx + K.rw, K.ry + K.rh, true)
  rows(dl)
  for _, g in ipairs(lines) do I.DrawList_AddLine(dl, g[1], K.ry, g[1], K.ry + K.rh, g[2] == 3 and Cc.bar or g[2] == 2 and Cc.beat or Cc.grid, 1) end
  -- outside the item is darker
  local xa, xb = K.X(A.a), K.X(A.b)
  local shade = 0x00000050
  if xa > K.rx then I.DrawList_AddRectFilled(dl, K.rx, K.ry, xa, K.ry + K.rh, shade) end
  if xb < K.rx + K.rw then I.DrawList_AddRectFilled(dl, xb, K.ry, K.rx + K.rw, K.ry + K.rh, shade) end
  if A.looped then local x = K.X(A.d.len) I.DrawList_AddRectFilled(dl, x, K.ry, K.rx + K.rw, K.ry + K.rh, shade) I.DrawList_AddLine(dl, x, K.ry, x, K.ry + K.rh, Cc.gold, 1) end
  -- what is visible
  local vis, right = {}, V.x + K.rw / V.sx
  for _, n in ipairs(A.d.notes) do if n.on < right and n.off > V.x then vis[#vis + 1] = n end end
  K.vis = vis
  fit_bend()
  for _, n in ipairs(vis) do if not n.sel then draw_note(dl, n, n == A.hover) end end
  for _, n in ipairs(vis) do if n.sel then draw_note(dl, n, n == A.hover) end end
  if not A.scale.plain and V.sy >= sz(9) then for _, n in ipairs(vis) do if n.sel or n == A.hover then tuned(dl, n) end end end
  if A.prefs.names and #vis < 160 then for _, n in ipairs(vis) do label(dl, n) end end
  if K.over then K.over(dl) end
  I.DrawList_PopClipRect(dl)
  for _, q in ipairs(K.lanes) do draw_lane(dl, q, lines) end
  if K.over_lanes then K.over_lanes(dl) end
  draw_ruler(dl, lines)
  draw_keys(dl)
  I.DrawList_AddRectFilled(dl, K.x, K.y, K.rx - 1, K.ry, Cc.title_bg)
  -- edit cursor and playhead
  I.DrawList_PushClipRect(dl, K.rx, K.y, K.rx + K.rw, K.y + K.h, true)
  if A.cur_t then local x = K.X(A.cur_t) I.DrawList_AddLine(dl, x, K.ry, x, K.y + K.h, U.alpha(Cc.gold, 110), 1) end
  if A.playing and A.play_t then
    local x = K.X(A.play_t)
    I.DrawList_AddRectFilled(dl, x - sz(5), K.y, x + sz(5), K.y + K.h, U.alpha(Cc.white, 12))
    I.DrawList_AddLine(dl, x, K.y, x, K.y + K.h, S.perf and Cc.danger or Cc.playhead, sz(1.4))
  end
  I.DrawList_PopClipRect(dl)
  I.DrawList_PopClipRect(dl)
end

return K
