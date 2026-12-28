-- Keyboard test: the cards show what the keyboard sends, their Test button asks the instrument. Comparing both tells which one is at fault
local R = reaper
local U, O, A, S = require("ui"), require("ops"), require("app"), require("sound")
local I, sz = U.I, U.sz
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local char = string.char
local Q = { on = false }

local DIM = {
  { name = "STRIKE", lane = 4, tip = "Four notes, soft to hard." },
  { name = "PITCH", lane = 1, tip = "Two semitones up, then two down. A smaller move means the instrument's bend range is not set to the keyboard's." },
  { name = "PRESSURE", lane = 2, tip = "Two swells." },
  { name = "TIMBRE", lane = 3, tip = "CC 74 rises twice. On the Osmose this is the deep press past full pressure." },
  { name = "RELEASE", lane = 4, tip = "The same note twice, let go slowly, then fast." },
}
local WHY = {
  ["No signal"] = "Nothing has arrived from the keyboard yet.",
  ["Fixed value"] = "Always the same number: not measured, or a fixed setting on the keyboard.",
  ["Channel 1"] = "Sent once for all notes, not for each note.",
}
local AXIS = { 2, 3, 4 } -- lane to card

function Q.reset()
  Q.dim, Q.key, Q.seg, Q.down, Q.quiet = {}, {}, {}, {}, {}
  for i = 1, 5 do Q.dim[i] = { n = 0, seen = {}, kinds = 0 } end
  Q.oct = 0
end
Q.reset()

-- ── collecting ─────────────────────────────────────────

local function note(i, v, ch, at)
  local d = Q.dim[i]
  d.n, d.last, d.t, d.each = d.n + 1, v, at, d.each or ch > 0
  d.lo, d.hi = min(d.lo or v, v), max(d.hi or v, v)
  local k = floor(v * 100)
  if not d.seen[k] and d.kinds < 200 then d.seen[k], d.kinds = true, d.kinds + 1 end
end
local function key(p) local k = Q.key[p] or { hits = 0, press = 0, bend = 0, timbre = 0, drop = 0, double = 0, mute = 0 } Q.key[p] = k return k end

-- called by sound.lua for every incoming message
function S.tap(at, what, ch, a, b, voices)
  if not Q.on then return end
  Q.quiet[ch] = at
  if what == "on" then
    note(1, b, ch, at)
    local k = key(a)
    k.hits, k.lo, k.hi = k.hits + 1, min(k.lo or b, b), max(k.hi or b, b)
    if k.off and at - k.off < .025 then k.double = k.double + 1 end -- sounding again within 25 ms, no finger does that: bouncing
    Q.down[a] = { t = at, ch = ch, press = 0 }
    for L = 1, 3 do local id = ch * 4 + L Q.seg[id] = Q.seg[id] or {} table.insert(Q.seg[id], { t = {}, v = {}, n = 0, ch = ch, L = L }) end
    local first, last = 36 + Q.oct * 12, 36 + Q.oct * 12 + (A.prefs.keybed - 1)
    if a < first then Q.oct = Q.oct - math.ceil((first - a) / 12) elseif a > last then Q.oct = Q.oct + math.ceil((a - last) / 12) end
  elseif what == "off" then
    note(5, b, ch, at)
    local k, d = key(a), Q.down[a]
    k.off = at
    -- held long enough without any pressure while other keys send it
    if d and d.press == 0 and at - d.t > .25 and (Q.dim[3].hi or 0) > 20 then k.mute = k.mute + 1 end
    Q.down[a] = nil
    for L = 1, 3 do local s = Q.seg[ch * 4 + L] if s and #s > 0 then s[#s].done = true end end
  else
    local L, v = a, b
    note(AXIS[L], v, ch, at)
    for _, x in ipairs(voices) do
      local d = Q.down[x.key]
      if d and L ~= 2 then
        local k = key(x.key)
        if L == 1 then k.bend = max(k.bend, abs(v)) else k.timbre = max(k.timbre, v) end
      elseif d then
        local k = key(x.key)
        d.press, k.press = max(d.press, v), max(k.press, v)
        -- pressure drops to zero and returns while held: the typical bad contact
        if v == 0 and (d.was or 0) > 30 then d.gap = at elseif v > 20 and d.gap then if at - d.gap < .15 then k.drop = k.drop + 1 end d.gap = nil end
        d.was = v
      end
    end
    if #voices > 0 then
      local s = Q.seg[ch * 4 + L]
      s = s and s[#s]
      if s and not s.done then
        if s.n > 0 and at - s.t[s.n] < A.prefs.scope / 1000 then s.v[s.n] = v else s.n = s.n + 1 s.t[s.n], s.v[s.n] = at, v end
      end
    end
  end
end

-- ── asking the instrument ────────────────────────────
-- one dimension moves, everything else stays put
local function sweep(i)
  local cfg = A.d and A.d.cfg or { range = A.prefs.range, press = "chan", tcc = A.prefs.tcc }
  local ev, ch, p = {}, 1, 60
  local function put(t, rank, m) ev[#ev + 1] = { t, rank, #ev, m } end
  local function bend(t, v) local r = max(0, min(16383, floor(v * 8192 / cfg.range + 8192.5))) put(t, 1, char(0xE0 | ch, r & 127, r >> 7)) end
  local function press(t, v)
    v = floor(v)
    if cfg.press == "chan" then put(t, 3, char(0xD0 | ch, v)) elseif cfg.press == "poly" then put(t, 3, char(0xA0 | ch, p, v)) else put(t, 3, char(0xB0 | ch, tonumber(cfg.press) or 11, v)) end
  end
  local function timbre(t, v) put(t, 1, char(0xB0 | ch, cfg.tcc, floor(v))) end
  local function hold(t, len, vel, rel) bend(t - .004, 0) timbre(t - .004, 0) put(t, 2, char(0x90 | ch, p, vel)) press(t + .001, 90) put(t + len, 4, char(0x80 | ch, p, rel)) end
  if i == 1 then for k, v in ipairs({ 15, 50, 90, 127 }) do hold(.02 + (k - 1) * .55, .42, v, 64) end
  elseif i == 5 then for k, v in ipairs({ 2, 127 }) do hold(.02 + (k - 1) * 1.6, .5, 96, v) end
  else
    hold(.02, 3.2, 96, 64)
    for k = 0, 300 do
      local x = k / 300
      local t, w = .1 + x * 3, (1 - math.cos(x * 4 * math.pi)) / 2
      if i == 2 then bend(t, 2 * math.sin(x * 2 * math.pi)) elseif i == 3 then press(t, 127 * w) else timbre(t, 127 * w) end
    end
  end
  S.play(ev, A.d and A.track or R.GetSelectedTrack(0, 0))
  Q.testing = { i = i, t = A.now }
end
Q.sweep = sweep

-- ── the view ───────────────────────────────────────────

local function trouble(p, k)
  local d = Q.down[p]
  if d and A.now - d.t > 15 and A.now - (Q.quiet[d.ch] or 0) > 3 then return "stuck" end
  if not k then return nil end
  if k.drop > 0 then return k.drop .. (k.drop == 1 and " drop-out" or " drop-outs") end
  if k.double > 0 then return k.double .. (k.double == 1 and " bounce" or " bounces") end
  if k.mute > 0 then return "no pressure" end
end

local function cards(dl, x, y, w, h)
  local C = U.C
  local gap = sz(8)
  local cw = (w - gap * 4) / 5
  for i, d in ipairs(DIM) do
    local s, cx, col = Q.dim[i], x + (i - 1) * (cw + gap), C.lane[d.lane]
    local got = s.n > 0
    I.DrawList_AddRectFilled(dl, cx, y, cx + cw, y + h, C.card, sz(8))
    I.DrawList_AddRect(dl, cx, y, cx + cw, y + h, got and A.now - s.t < .25 and U.alpha(col, 200) or C.line, sz(8), 0, 1)
    I.DrawList_AddCircleFilled(dl, cx + sz(15), y + sz(17), sz(4), got and col or C.faint)
    U.text(dl, cx + sz(26), y + sz(17), C.text, d.name, 11, U.bold)
    local axis = i > 1 and i < 5
    -- one single value: sent, but not really measured
    local state = not got and "No signal" or not axis and s.kinds == 1 and s.n > 3 and "Fixed value" or axis and not s.each and "Channel 1" or "Received"
    U.text(dl, cx + cw - sz(12), y + sz(17), not got and C.dim or state == "Received" and C.wf or C.gold, state, 11, U.font, 1)
    I.SetCursorScreenPos(U.ctx, cx + sz(8), y + sz(6))
    I.Dummy(U.ctx, cw - sz(16), sz(22))
    U.tip(state, nil, WHY[state] or "Arrives from the keyboard.")
    local function show(v) return i == 2 and string.format("%+.2f", v) or tostring(floor(v + .5)) end
    U.text(dl, cx + sz(14), y + sz(46), got and C.text or C.faint, got and show(s.last) or "—", 26, U.bold)
    -- the range seen so far
    local lo, hi = 0, 127
    if i == 2 then local m = max(2, abs(s.lo or 0), abs(s.hi or 0)) lo, hi = -m, m end
    local bx, bw, by = cx + sz(14), cw - sz(28), y + sz(72)
    I.DrawList_AddRectFilled(dl, bx, by, bx + bw, by + sz(5), C.field, sz(3))
    if got then
      local a, b = bx + bw * (s.lo - lo) / (hi - lo), bx + bw * (s.hi - lo) / (hi - lo)
      I.DrawList_AddRectFilled(dl, a, by, max(b, a + sz(3)), by + sz(5), U.alpha(col, 120), sz(3))
      local q = bx + bw * (max(lo, min(hi, s.last)) - lo) / (hi - lo)
      I.DrawList_AddCircleFilled(dl, q, by + sz(2.5), sz(4.5), C.knob)
      U.text(dl, bx, by + sz(17), C.dim, show(s.lo) .. " … " .. show(s.hi), 11, U.mono)
    end
    I.SetCursorScreenPos(U.ctx, cx + cw - sz(74), y + sz(34))
    local busy = Q.testing and Q.testing.i == i and A.now - Q.testing.t < 3.4
    if U.btn("##probe" .. i, { label = "Test", icon = "speaker", is = 14, w = sz(62), h = sz(24), fs = 11, active = busy, tip = "Test the Instrument", more = d.tip .. " No change to hear: the instrument does not use it." }) then sweep(i) end
  end
end

local function scope(dl, x, y, w, h)
  local C = U.C
  local now = Q.frozen or A.now
  local span, lh, gap, pw = A.prefs.scope, (h - sz(8)) / 3, sz(4), sz(66)
  for L = 1, 3 do
    local ly = y + (L - 1) * (lh + gap)
    I.DrawList_AddRectFilled(dl, x, ly, x + w, ly + lh, C.field, sz(4))
    I.DrawList_AddRectFilled(dl, x, ly, x + pw, ly + lh, C.panel, sz(4))
    U.text(dl, x + sz(10), ly + sz(12), C.lane[L], C.lane_name[L]:upper(), 9, U.bold)
    local x0, x1 = x + pw + sz(4), x + w - sz(4)
    I.DrawList_PushClipRect(dl, x0, ly, x1, ly + lh, true)
    for t = 1, span - 1 do local gx = x1 - t / span * (x1 - x0) I.DrawList_AddLine(dl, gx, ly, gx, ly + lh, t % 5 == 0 and C.beat or C.grid, 1) end
    local m = L == 1 and max(1, abs(Q.dim[2].lo or 0), abs(Q.dim[2].hi or 0)) or 127
    local top, k = ly + sz(4), (lh - sz(8)) / (L == 1 and 2 * m or 127)
    if L == 1 then I.DrawList_AddLine(dl, x0, ly + lh / 2, x1, ly + lh / 2, C.beat, 1) end
    for ch = 0, 15 do
      for _, s in ipairs(Q.seg[ch * 4 + L] or {}) do
        if s.n > 1 and s.t[s.n] > now - span then
          local p, j, i0 = {}, 0, 1
          while i0 < s.n - 1 and s.t[i0 + 1] < now - span do i0 = i0 + 1 end
          for i = i0, s.n do if s.t[i] <= now then j = j + 1 p[j * 2 - 1], p[j * 2] = x1 - (now - s.t[i]) / span * (x1 - x0), top + ((L == 1 and m or 127) - s.v[i]) * k end end
          if j > 1 then I.DrawList_AddPolyline(dl, R.new_array(p), C.chan[ch], 0, sz(1.5)) end
        end
      end
    end
    I.DrawList_PopClipRect(dl)
  end
end

local BLACK = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }
local function keybed(dl, x, y, w, h)
  local C, ctx = U.C, U.ctx
  local a = 36 + Q.oct * 12
  local b, whites = a + A.prefs.keybed - 1, 0
  for p = a, b do if not BLACK[p % 12] then whites = whites + 1 end end
  local ww, mx, my = w / whites, I.GetMousePos(ctx)
  local held, hot = {}, nil
  for _, v in pairs(S.voices) do held[v.key] = v end
  local function draw(p, x0, x1, y1, base)
    local k, v = Q.key[p], held[p]
    local bad = trouble(p, k)
    local col = bad and C.danger or k and U.mix(base, C.primary, .75) or base
    I.DrawList_AddRectFilled(dl, x0 + 1, y, x1 - 1, y1, col, sz(3), I.DrawFlags_RoundCornersBottom)
    if v then
      I.DrawList_AddRectFilled(dl, x0 + 1, y, x1 - 1, y1, U.alpha(C.primary_hi, 200), sz(3), I.DrawFlags_RoundCornersBottom)
      local q = max(v.c[2], v.poly) / 127
      I.DrawList_AddRectFilled(dl, x0 + sz(3), y1 - (y1 - y - sz(4)) * q, x1 - sz(3), y1 - sz(2), C.gold, sz(2))
    end
    -- which dimensions this key has shown: pitch, pressure, timbre
    if k then
      local mw = (x1 - x0 - sz(8)) / 3
      for L, on in ipairs({ k.bend >= .2, k.press >= 20, k.timbre >= 20 }) do
        local qx = x0 + sz(4) + (L - 1) * mw
        I.DrawList_AddRectFilled(dl, qx, y1 - sz(24), qx + mw - 1, y1 - sz(19), on and C.lane[L] or U.alpha(C.ink, 60), sz(1))
      end
    end
    if mx >= x0 and mx < x1 and my >= y and my < y1 then hot = p end
  end
  local n = 0
  for p = a, b do
    if not BLACK[p % 12] then
      draw(p, x + n * ww, x + (n + 1) * ww, y + h, U.mix(C.text, C.bg, .22))
      if p % 12 == 0 then U.text(dl, x + (n + .5) * ww, y + h - sz(9), C.ink, O.name(p), 9, U.mono, .5) end
      n = n + 1
    end
  end
  n = 0
  for p = a, b do
    if BLACK[p % 12] then draw(p, x + n * ww - ww * .32, x + n * ww + ww * .32, y + h * .62, U.mix(C.bg, 0x000000FF, .45)) else n = n + 1 end
  end
  return hot
end

function Q.draw(x, y, w, h)
  local ctx, C, p = U.ctx, U.C, A.prefs
  local dl = I.GetWindowDrawList(ctx)
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, C.bg)
  if S.device ~= Q.device then -- the name says 49 or 61 keys
    Q.device = S.device
    local n = tonumber((S.device or ""):match("%f[%d](%d%d)%f[%D]"))
    if n == 49 or n == 61 then A.set("keybed", n) end
  end
  I.DrawList_PushClipRect(dl, x, y, x + w, y + h, true)
  -- old traces go
  if not Q.frozen then for _, list in pairs(Q.seg) do while list[1] and (list[1].n == 0 and list[1].done or list[1].n > 0 and list[1].t[list[1].n] < A.now - 21) do table.remove(list, 1) end end end
  local pad = sz(12)
  local ix, iw, cy = x + pad, w - pad * 2, y + pad
  -- device and controls
  U.text(dl, ix + sz(2), cy + sz(14), S.device and C.text or C.dim, S.device or "No Input", 15, U.bold)
  local bx = x + w - pad
  local function right(width) bx = bx - width I.SetCursorScreenPos(ctx, bx, cy) end
  right(sz(64)) if U.btn("##pclear", { label = "Reset", w = sz(64), fs = 12 }) then Q.reset() Q.frozen = nil end
  right(sz(76)) if U.btn("##pfreeze", { label = Q.frozen and "Resume" or "Freeze", active = Q.frozen ~= nil, w = sz(70), fs = 12 }) then Q.frozen = not Q.frozen and A.now or nil end
  right(sz(124))
  local k = U.seg("##pspan", { { label = "5 s", active = p.scope == 5 }, { label = "10 s", active = p.scope == 10 }, { label = "20 s", active = p.scope == 20 } }, { w = sz(118) })
  if k then A.set("scope", ({ 5, 10, 20 })[k]) end
  right(sz(124))
  k = U.seg("##pkeys", { { label = "49 keys", active = p.keybed == 49 }, { label = "61 keys", active = p.keybed == 61 } }, { w = sz(118) })
  if k then A.set("keybed", ({ 49, 61 })[k]) end
  -- sixteen channels, notes sounding on each
  local count = {}
  for _, v in pairs(S.voices) do count[v.ch] = (count[v.ch] or 0) + 1 end
  local s0 = ix + sz(190)
  local cell = min(sz(26), (bx - s0 - sz(12)) / 16)
  if cell > sz(13) then
    for ch = 0, 15 do
      local qx = s0 + ch * cell
      I.DrawList_AddRectFilled(dl, qx, cy + sz(3), qx + cell - 2, cy + sz(25), count[ch] and C.chan[ch] or C.field, sz(3))
      U.text(dl, qx + cell / 2 - 1, cy + sz(14), count[ch] and C.ink or C.faint, tostring(count[ch] and count[ch] > 1 and count[ch] or ch + 1), 10, U.mono, .5)
    end
  end
  cy = cy + sz(38)
  cards(dl, ix, cy, iw, sz(102))
  cy = cy + sz(110)
  local kh = max(sz(50), min(sz(120), (y + h - cy) * .3))
  scope(dl, ix, cy, iw, max(sz(40), y + h - cy - kh - sz(38)))
  local ky = y + h - kh - pad
  local hot = keybed(dl, ix, ky, iw, kh)
  -- coverage and suspicious keys
  local a, done, bad = 36 + Q.oct * 12, 0, {}
  for q = a, a + p.keybed - 1 do
    if Q.key[q] then done = done + 1 end
    local t = trouble(q, Q.key[q])
    if t then bad[#bad + 1] = O.name(q) .. " " .. t end
  end
  local ty = ky - sz(13)
  U.text(dl, ix + sz(2), ty, C.dim, done .. " / " .. p.keybed .. " keys", 12)
  local info = Q.key[hot]
  if hot and info then
    U.text(dl, ix + iw, ty, C.text, string.format("%s   %d×   velocity %d–%d   pitch ±%.2f   pressure %d   timbre %d", O.name(hot), info.hits, info.lo or 0, info.hi or 0, info.bend, info.press, info.timbre), 12, U.mono, 1)
  elseif #bad > 0 then U.text(dl, ix + iw, ty, C.danger_h, table.concat(bad, "   ", 1, min(4, #bad)) .. (#bad > 4 and "   +" .. #bad - 4 or ""), 12, U.font, 1) end
  I.DrawList_PopClipRect(dl)
end

function Q.toggle()
  Q.on = not Q.on
  Q.frozen = nil
  if Q.on then Q.reset() end
end

return Q
