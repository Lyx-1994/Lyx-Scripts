-- engine self-check, no REAPER needed. Uses its own little player, so the model is not checked against itself
local here = arg[0]:match("^(.*)[/\\]test[/\\]") or "."
package.path = here .. "/src/?.lua;" .. package.path
local C, M, O = require("curve"), require("model"), require("ops")
local pack = string.pack
math.randomseed(tonumber(arg[1]) or 7)
local R, abs = math.random, math.abs

-- ── a made-up take ──
local function stream(list) -- { tick, order, flag, msg }
  table.sort(list, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] < b[2] end)
  local out, t = {}, 0
  for _, e in ipairs(list) do out[#out + 1] = pack("<i4Bs4", e[1] - t, e[3], e[4]) t = e[1] end
  return table.concat(out)
end
local function msg(...) return string.char(...) end
local function fake(kind)
  local ev, o, t = {}, 0, 480
  local taken = {}
  local function put(tick, flag, m)
    local k = tick .. m:sub(1, 1) .. (m:byte(1) >> 4 == 11 and m:sub(2, 2) or "")
    if m:byte(1) >= 0xA0 and taken[k] then taken[k][4] = nil end -- the last value per lane and tick counts
    o = o + 2
    taken[k] = { tick, o, flag, m }
    ev[#ev + 1] = taken[k]
  end
  local ch = 0
  for _ = 1, 40 do
    ch = kind == "plain" and 0 or ch % (kind == "few" and 3 or 15) + 1
    local len, on = R(60, 900), t
    local pitch = R(40, 80)
    local pre = R(0, 2) * 5
    local shape = ({ 0, 0, 1, 2, 5 })[R(5)]
    local function lane(status, make)
      if R() < .25 then return end                      -- sometimes no setup at all
      if R() < .8 then put(math.max(0, on - pre), 0, make()) end
      local m = R(0, 6)
      for k = 1, m do put(on + len * k // 7, k < m and shape << 4 or 0, make()) end -- the last one holds
      if R() < .3 then put(on + len + R(1, 60), 0, make()) end -- a tail after the release
    end
    lane(0xE0, function() local v = R(0, 16383) return msg(0xE0 | ch, v & 127, v >> 7) end)
    if kind ~= "poly" then lane(0xD0, function() return msg(0xD0 | ch, R(0, 127)) end) end
    for _, cc in ipairs({ 74, 2, 11 }) do lane(0xB0, function() return msg(0xB0 | ch, cc, R(0, 127)) end) end
    put(on, 0, msg(0x90 | ch, pitch, R(1, 127)))
    if kind == "poly" then for k = 1, 4 do put(on + len * k // 5, 0, msg(0xA0 | ch, pitch, R(0, 127))) end end
    if R() < .2 then put(on + 7, 0, msg(0xB0, 64, R(0, 127))) end -- pedal, none of our business
    put(on + len, 0, msg(0x80 | ch, pitch, R(0, 127)))
    t = t + R(0, kind == "few" and 700 or 400)
  end
  local e = 0
  local all = ev
  ev = {}
  for _, x in ipairs(all) do
    e = math.max(e, x[1])
    if x[4] then
      ev[#ev + 1] = x
      if x[3] >> 4 == 5 then ev[#ev + 1] = { x[1], x[2] + 1, 0, "\xFF\x0FCCBZ \0" .. pack("<f", .3) } end
    end
  end
  ev[#ev + 1] = { e + 480, 1e9, 0, msg(0xB0, 0x7B, 0) }
  return stream(ev)
end

-- ── REAPER channel an independent player, REAPER's rules ──
local function player(buf, cfg)
  local ev = M.parse(buf)
  local tr = {} -- [key] = { {tick, idx, value, shape, tension} }
  local ons = {}
  for i = 1, ev.n do
    local s, a, b = ev.s1[i], ev.s2[i], ev.s3[i]
    local ty, c, key, v = s >> 4, s & 15, nil, nil
    if s < 0xF0 then
      if ty == 14 then key, v = c .. ":1", ((a | b << 7) - 8192) * cfg.range / 8192
      elseif ty == 13 and cfg.press == "chan" then key, v = c .. ":2", a
      elseif ty == 11 then
        local L = a == 74 and 3
        for slot = 1, 4 do if a == cfg.x[slot] then L = slot + 4 end end
        if L and (not cfg.wide[L] or c == cfg.wide[L]) then key, v = (cfg.wide[L] and "all" or c) .. ":" .. L, b end
      elseif ty == 10 and cfg.press == "poly" then key, v = c .. ":2:" .. a, b
      elseif ty == 9 and b > 0 then ons[#ons + 1] = { on = ev.tick[i], i = i, ch = c, pitch = a, vel = b }
      elseif ty == 8 or ty == 9 then
        for _, n in ipairs(ons) do if n.ch == c and n.pitch == a and not n.off then n.off, n.rvel = ev.tick[i], ty == 8 and b or 64 break end end
      end
      if key then tr[key] = tr[key] or {} table.insert(tr[key], { ev.tick[i], i, v, ev.flag[i] >> 4, ev.bez[i] }) end
    end
  end
  local function value(key, tick, idx, rest, from) -- only events before this one, and after the key went down for poly pressure
    local q, p = tr[key], nil
    if not q then return rest end
    for k = 1, #q do if q[k][1] < tick or (q[k][1] == tick and q[k][2] < idx) then p = k else break end end
    if not p or (from and q[p][2] < from) then return rest end
    local a, b = q[p], q[p + 1]
    if a[4] == 0 or not b or b[1] <= a[1] then return a[3] end
    return a[3] + (b[3] - a[3]) * C.ease(a[4], (tick - a[1]) / (b[1] - a[1]), a[5])
  end
  return ons, value, ev
end

local function expect(d) -- what should be heard
  local list = {}
  for _, n in ipairs(d.notes) do
    list[#list + 1] = { on = n.on, off = n.off, pitch = n.pitch, vel = n.vel, rvel = n.rvel, l = n.l, shared = n.shared, dirty = d.dirty[n], ch = n.ch0, i = n.i_on }
  end
  list.wide, list.redo = d.wide, d.redo
  return list
end

local checks, wide_checks = 0, 0
-- edited notes must sound as the model says, all others exactly as before the edit
local function verify(want, buf, cfg, what, old)
  local ons, value, ev = player(buf, cfg)
  local _, before = player(old, cfg)
  local t = -1
  for i = 1, ev.n do assert(ev.tick[i] >= t, what .. ": time runs backwards") t = ev.tick[i] end
  assert(ev.s1[ev.n] == 0xB0 and ev.s2[ev.n] == 0x7B, what .. ": end marker is not last")
  assert(#ons == #want, what .. ": note count " .. #ons .. " / " .. #want)
  for L, w in pairs(want.wide) do -- the CCs with one curve for the whole take
    local l = w.l[L]
    for s = 0, 60 do
      local at = w.off * s // 60
      local a, b = value("all:" .. L, at, 1e9, l.v[1]), want.redo[w] and C.at(l, at) or before("all:" .. L, at, 1e9, l.v[1])
      wide_checks = wide_checks + 1
      assert(math.abs(a - b) <= (l.s[math.max(1, C.find(l, at))] ~= 0 and 2 or .75), string.format("%s: CC %d of the whole take at %d: heard %.2f, wanted %.2f", what, w.cc, at, a, b))
    end
    if want.redo[w] then for i = 1, ev.n do assert(ev.s1[i] >> 4 ~= 11 or ev.s2[i] ~= w.cc or ev.s1[i] & 15 == w.ch, what .. ": the whole take's CC " .. w.cc .. " is left on channel " .. (ev.s1[i] & 15) + 1) end end
  end
  local pool = {}
  for _, n in ipairs(ons) do pool[#pool + 1] = n end
  for _, w in ipairs(want) do
    local hit
    for k, n in ipairs(pool) do
      if n.on == w.on and n.off == w.off and n.pitch == w.pitch and n.vel == w.vel and n.rvel == w.rvel then
        -- identical notes: their expression decides which is which
        local ok, why = true, nil
        for _, L in ipairs(cfg.lanes) do
          local key = n.ch .. ":" .. L .. (L == 2 and cfg.press == "poly" and ":" .. n.pitch or "")
          local tol = L == 1 and cfg.range / 8192 * .75 or .75
          local rest = L == 3 and 64 or 0
          for s = 0, 8 do
            local at = (w.off - w.on) * s // 9
            local lane = w.l[L]
            local slope = C.ease and lane.s[math.max(1, C.find(lane, at))] ~= 0
            local a = value(key, w.on + at, s == 0 and w.dirty and n.i or 1e9, rest, key:find(":2:") and n.i)
            local b = w.dirty and C.at(lane, at)
              or before(w.ch .. ":" .. L .. (key:find(":2:") and ":" .. n.pitch or ""), w.on + at, 1e9, rest, key:find(":2:") and w.i)
            if s > 0 or L ~= 2 or cfg.press ~= "poly" then
              checks = checks + 1
              if math.abs(a - b) > (slope and (L == 1 and .7 or 2) or tol) then
                ok, why = false, string.format("lane %d at %d+%d: heard %.3f, wanted %.3f%s%s", L, w.on, at, a, b, w.shared and " (shared)" or "", w.dirty and " (edited)" or "")
              end
            end
          end
        end
        if ok then hit = k break end
        w.why = why
      end
    end
    assert(hit, what .. ": note " .. w.pitch .. " at " .. w.on .. " is wrong: " .. tostring(w.why))
    table.remove(pool, hit)
  end
end

-- ── random edits ──
local function lane_edit(n, L)
  local len, lo, hi = n.off - n.on, L == 1 and -12 or 0, L == 1 and 12 or 127
  local l = n.l[L]
  local a = R(0, len - 1)
  local b = R(a + 1, len)
  local k = R(8)
  if k == 1 then return C.map(l, a, b, function(v) return math.max(lo, math.min(hi, v + R(-3, 3))) end, R(0, 40)) end
  if k == 2 then return C.replace(l, a, b, C.from_samples({ R(lo, hi), R(lo, hi), R(lo, hi) }, (b - a) / 2, 3, .01) and C.shift(C.from_samples({ R(lo, hi), R(lo, hi), R(lo, hi) }, math.max(1, (b - a) / 2), 3, .01), a), R(0, 20)) end
  if k == 3 then return C.clear(l, a, b) or C.new(lo) end
  if k == 4 then return C.thin(l, .5) end
  if k == 5 then return C.brush_smooth(l, len, 1920, (a + b) // 2, 60, .7, .01) end
  if k == 6 then return C.lfo(l, len, 1920, a, b, { wave = R(4), rate = 5, ramp = 1, depth = 2, rise = .2, fall = .2, human = .5 }, lo, hi, .01) end
  if k == 7 then return C.pull(l, a, 50, R(-4, 4), lo, hi) end
  return (C.put(l, a, R(lo, hi)))
end

local rounds = tonumber(arg[2]) or 1500
for round = 1, rounds do
  local kind = ({ "mpe", "few", "plain", "poly" })[round % 4 + 1]
  local cfg = M.config({ master = 0, press = kind == "poly" and "poly" or "chan", x1 = round % 5 == 0 and 2 or nil, x2 = round % 2 == 0 and 64 or nil, x3 = round % 7 == 0 and 7 or nil, x4 = round % 3 > 0 and 11 or nil })
  local buf = fake(kind)
  local d = M.build(M.parse(buf), cfg)
  assert(M.compile(d) == buf, "untouched take must come back byte for byte")
  for step = 1, 3 do
    local op, what = R(10), nil
    local n = d.notes[R(#d.notes)]
    local ok = true
    if op == 1 then what = "move" local dt = R(-200, 200) if n.on + dt >= 0 then n.on, n.off = n.on + dt, n.off + dt end n.pitch = R(30, 90) d.dirty[n] = true
      if n.shared then what = nil end
    elseif op == 2 then what = "resize" local len = n.off - n.on local new = R(20, 1200)
      if not n.shared then for L, l in pairs(n.l) do n.l[L] = C.stretch(l, len, new) end n.off = n.on + new d.dirty[n] = true end
    elseif op == 3 then what = "delete" M.del(d, { [n] = true })
    elseif op == 4 or op == 5 then what = "expression" ok = M.touch(d, { n }) if ok then local L = cfg.lanes[R(#cfg.lanes)] n.l[L] = lane_edit(n, L) end
    elseif op == 6 then what = "add" ok = M.add(d, { M.new_note(d, { on = n.on + R(0, 300), off = n.on + R(400, 900), pitch = R(30, 90), vel = R(1, 127) }) })
      if d.plain then for _, x in ipairs(d.notes) do if x.i_on == nil then x.l = nil end end what = nil end
    elseif op == 7 then what = "convert" M.convert(d)
    elseif op == 10 then
      local L = cfg.shown[R(4, math.max(4, #cfg.shown))]
      local w = L and d.wide[L]
      if w then what = "CC of the whole take" ok = M.touch(d, { w }) w.l[L] = lane_edit(w, L) end
    elseif op == 8 then what = "select" for _, x in ipairs(d.notes) do x.sel = R() < .5 end
    else what = "velocity" n.vel, n.rvel = R(1, 127), R(0, 127) d.dirty[n] = true end
    if not ok then break end
    local new = M.compile(d)
    if not new then break end
    if what then verify(expect(d), new, cfg, "round " .. round .. " (" .. kind .. ") " .. what, d.ev.buf) end
    local sel = 0
    for _, x in ipairs(d.notes) do if x.sel then sel = sel + 1 end end
    d = M.build(M.parse(new), cfg)
    for _, x in ipairs(d.notes) do if x.sel then sel = sel - 1 end end
    assert(sel == 0, "selection must survive")
    assert(M.compile(d) == new, "second read must be stable")
  end
end

-- a brush that only grazes a note is wider than what it covers
for n = 1, 6 do for r = 1, 8 do local x = {} for i = 1, n do x[i] = i end assert(#C.smooth(x, n, r) == n) end end

-- ── musical operations ──
local function near(a, b, tol, what) assert(math.abs(a - b) <= tol, string.format("%s: %.3f, wanted %.3f", what, a, b)) end
local TPS = 1920
local function glide_note() -- C4 sliding to D4 and E4 with vibrato
  local x, n = {}, 601
  for i = 1, n do
    local t = (i - 1) / 600
    local base = t < .3 and 0 or t < .36 and (t - .3) / .06 * 2 or t < .65 and 2 or t < .71 and 2 + (t - .65) / .06 * 2 or 4
    x[i] = base + .12 + .15 * math.sin(t * 2 * math.pi * 16)
  end
  return x, n
end
do
  local cfg = M.config({ master = 0 })
  local e = pack("<i4Bs4", 480, 0, "\x91\x3C\x60") .. pack("<i4Bs4", 6000, 0, "\x81\x3C\x40") .. pack("<i4Bs4", 960, 0, "\xB0\x7B\0")
  local function fresh()
    local d = M.build(M.parse(e), cfg)
    local n = d.notes[1]
    assert(M.touch(d, { n }))
    local x, c = glide_note()
    n.l[1] = C.from_samples(x, 10, c, .008)
    return d, n
  end
  local function reread(d) return M.build(M.parse((assert(M.compile(d)))), cfg) end
  local plain = O.tuning(0, 1, 1)

  local d, n = fresh()
  local cuts = C.plateaus(n.l[1], 6000, TPS)
  assert(#cuts == 2, "two slides, found " .. #cuts)
  near(cuts[1], 1980, 150, "first slide") near(cuts[2], 4080, 150, "second slide")

  O.snap_segments(n, TPS, plain, cuts)
  for i, at in ipairs({ { 0, 1700, 60 }, { 2300, 3800, 62 }, { 4400, 6000, 64 } }) do near(O.centre(n, TPS, at[1], at[2]), at[3], .03, "segment " .. i) end

  d, n = fresh()
  local was = {}
  for t = 0, 5999, 97 do was[t] = 60 + C.at(n.l[1], t) end
  O.split(d, n, cuts)
  d = reread(d)
  assert(#d.notes == 3, "split makes three notes")
  for t, v in pairs(was) do
    for _, q in ipairs(d.notes) do
      if t + 480 >= q.on and t + 480 < q.off then near(q.pitch + C.at(q.l[1], t + 480 - q.on), v, .02, "split keeps the sound at " .. t) end
    end
  end
  for _, q in ipairs(d.notes) do assert(M.touch(d, { q })) O.recentre(d, q, TPS) end
  assert(d.notes[1].pitch == 60 and d.notes[2].pitch == 62 and d.notes[3].pitch == 64, "re-centre finds C D E")
  d = reread(d)
  local all = {}
  for i, q in ipairs(d.notes) do all[i] = q end
  assert(M.touch(d, all))
  local lines = O.lines(all)
  assert(#lines == 1, "one melody is one line")
  O.heal(d, lines[1], TPS)
  d = reread(d)
  assert(#d.notes == 1 and d.notes[1].off - d.notes[1].on == 6000, "heal makes one note again")
  for t, v in pairs(was) do
    if math.abs(t - cuts[1]) > 60 and math.abs(t - cuts[2]) > 60 then near(60 + C.at(d.notes[1].l[1], t), v, .03, "heal keeps the sound at " .. t) end
  end

  d, n = fresh()
  local flat = C.pitch_chain(n.l[1], 6000, TPS, { centre = 0, drift = 1, vib = 0, smooth = 0 })
  local lo, hi = C.range(flat, 2700, 3500)
  assert(hi - lo < .06, "vibrato 0% leaves " .. hi - lo)
  near(C.at(flat, 1980), C.at(n.l[1], 1980), .25, "the slide itself stays")
  local steps = C.pitch_chain(n.l[1], 6000, TPS, { centre = 0, drift = 0, vib = 0, smooth = 0 })
  for _, at in ipairs({ { 0, 1500, .12 }, { 2700, 3500, 2.12 }, { 4800, 6000, 4.12 } }) do
    lo, hi = C.range(steps, at[1], at[2])
    near(lo, at[3], .06, "flat step") near(hi, at[3], .06, "flat step")
  end
  local wide = C.pitch_chain(n.l[1], 6000, TPS, { centre = 0, drift = 1, vib = 2, smooth = 0 })
  lo, hi = C.range(wide, 2700, 3500)
  near(hi - lo, .6, .08, "vibrato 200%")

  -- single channel: same notes, one channel, pressure on CC1
  for _ = 1, 200 do
    d = M.build(M.parse(fake("mpe")), cfg)
    local out = O.single_channel(d, { ch = 0, cc = 1, range = 2, tps = TPS })
    local ev = M.parse(out)
    local ons, offs, cc, t = 0, 0, 0, -1
    for i = 1, ev.n do
      assert(ev.tick[i] >= t) t = ev.tick[i]
      local s = ev.s1[i]
      if s < 0xF0 then assert(s & 15 == 0) end
      if s == 0x90 then ons = ons + 1 elseif s == 0x80 then offs = offs + 1 elseif s == 0xB0 and ev.s2[i] == 1 then cc = cc + 1 end
    end
    assert(ons == #d.notes and offs == #d.notes and cc > 0 and ev.s2[ev.n] == 0x7B, "single channel export")
  end
end
-- copied notes come back from their text form unchanged; pasted into a plain take they keep their expression and leave the others alone
for _ = 1, 40 do
  local cfg = M.config({ master = 0, x2 = 11 })
  local d = M.build(M.parse(fake("mpe")), cfg)
  local list, c2 = M.unpack(M.pack(d.notes, cfg))
  assert(#list == #d.notes and c2.press == cfg.press and c2.tcc == cfg.tcc and c2.x[2] == 11 and not c2.x[1], "pack: settings")
  for i, n in ipairs(d.notes) do
    local q = list[i]
    for _, k in ipairs({ "on", "off", "pitch", "vel", "rvel", "mute" }) do assert(q[k] == n[k], "pack: " .. k) end
    for L, l in pairs(n.l) do
      assert(q.l[L].n == l.n and q.l[L].virtual == l.virtual, "pack: points")
      for k = 1, l.n do assert(q.l[L].t[k] == l.t[k] and q.l[L].s[k] == l.s[k], "pack: point") near(q.l[L].v[k], l.v[k], 1e-9, "pack: value") near(q.l[L].b[k] or 0, l.b[k] or 0, 1e-9, "pack: tension") end
    end
  end
  local p = M.build(M.parse(fake("plain")), M.config({ master = 0 }))
  if p.plain then
    local n0, new = #p.notes, {}
    for i = 1, 3 do new[i] = list[i] new[i].l = M.recast(new[i].l, c2, p.cfg) end
    local want = {}
    assert(M.add(p, new) and M.touch(p, new))
    for i, n in ipairs(new) do want[i] = { n.on, n.pitch, C.at(n.l[1], (n.off - n.on) // 2), C.at(n.l[2], (n.off - n.on) // 2) } end
    local back = M.build(M.parse((assert(M.compile(p)))), p.cfg)
    assert(#back.notes == n0 + 3, "paste into plain: notes")
    for _, w in ipairs(want) do
      local hit
      for _, n in ipairs(back.notes) do if n.on == w[1] and n.pitch == w[2] and abs(C.at(n.l[1], (n.off - n.on) // 2) - w[3]) < .05 and abs(C.at(n.l[2], (n.off - n.on) // 2) - w[4]) <= 1.01 then hit = true end end
      assert(hit, "paste into plain: expression")
    end
  end
end
print("OK", rounds .. " takes", checks .. " values compared", wide_checks .. " of whole takes")
