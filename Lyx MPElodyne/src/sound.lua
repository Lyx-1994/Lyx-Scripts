-- Sound: hear a note with its full expression, live keyboard monitor, re-perform expression
local R = reaper
local C, M, A = require("curve"), require("model"), require("app")
local S = { voices = {}, chan = {} }
local floor, max, min = math.floor, math.max, math.min
local char, pack = string.char, string.pack

-- ── hearing notes ──────────────────────────────────────
-- a small MIDI file goes through the SWS preview into this track's FX chain: no record arm, transport untouched

local can = R.CF_CreatePreview ~= nil
local tmp = (os.getenv("TMPDIR") or os.getenv("TEMP") or R.GetResourcePath()):gsub("[/\\]$", "") .. "/lyx_mpelodyne_"
local turn, held = 0, nil

local function var(n)
  local s = char(n & 127)
  while n > 127 do n = n >> 7 s = char(n & 127 | 128) .. s end
  return s
end

-- notes to events in seconds. LEAD keeps clear of the all-notes-off REAPER sends when a preview starts
local LEAD = .016
local function events(list, cfg)
  local ev, t0 = {}, math.huge
  for _, n in ipairs(list) do t0 = min(t0, n.on) end
  local base = A.time(t0)
  local function put(t, rank, m) ev[#ev + 1] = { t, rank, #ev, m } end
  for _, n in ipairs(list) do
    local at, tps = A.time(n.on) - base + LEAD, A.tps(n.on)
    local len = min(n.off - n.on, floor(tps * 12))
    local ch = max(0, n.ch)
    for _, L in ipairs(cfg.lanes) do if A.d.seen[L] or n.l[L].n > 1 or not n.l[L].virtual then
      local step = max(1, tps * .005)
      local k = floor(len / step) + 1
      local x, was = C.sample(n.l[L], 0, step, k), nil
      if n.l[L].n == 1 then k = 1 end
      for i = 1, k do
        local r = M.to_raw(cfg, L, x[i])
        if r ~= was then
          local m
          if L == 1 then m = char(0xE0 | ch, r & 127, r >> 7)
          elseif L == 2 and cfg.press == "chan" then m = char(0xD0 | ch, r)
          elseif L == 2 and cfg.press == "poly" then m = char(0xA0 | ch, n.pitch, r)
          else m = char(0xB0 | ch, M.cc(cfg, L), r) end
          put(i == 1 and at - .003 or at + (i - 1) * step / tps, i == 1 and 0 or 2, m)
          was = r
        end
      end
    end end
    put(at, 1, char(0x90 | ch, n.pitch, max(1, floor(n.vel))))
    put(at + len / tps, 3, char(0x80 | ch, n.pitch, floor(n.rvel)))
  end
  return ev
end

function S.stop()
  if not held then return end
  if held.p then
    R.CF_Preview_Stop(held.p)
    R.PCM_Source_Destroy(held.src)
  else for _, m in ipairs(held.off) do R.StuffMIDIMessage(0, m[1], m[2], m[3]) end end
  held = nil
end

function S.hear(list)
  if not A.d or #list == 0 or not A.valid() then return end
  S.stop()
  if not can then -- no recent SWS: virtual keyboard, needs an armed track
    held = { off = {}, stop = R.time_precise() + .6 }
    for i = 1, min(8, #list) do
      local n = list[i]
      R.StuffMIDIMessage(0, 0x90 | max(0, n.ch), n.pitch, max(1, floor(n.vel)))
      held.off[#held.off + 1] = { 0x80 | max(0, n.ch), n.pitch, 64 }
    end
    return
  end
  S.play(events(list, A.d.cfg), A.track)
end

-- events in seconds, played through the track's instrument
function S.play(ev, track)
  S.stop()
  if not can or not track then A.say(track and "Needs a current SWS extension" or "No track selected", true) return end
  table.sort(ev, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end if a[2] ~= b[2] then return a[2] < b[2] end return a[3] < b[3] end)
  local bpm = R.Master_GetTempo()
  local k, out, cur = bpm / 60 * 960, {}, 0
  for i, e in ipairs(ev) do
    local t = max(cur, floor(e[1] * k + .5))
    out[i] = var(t - cur) .. e[4]
    cur = t
  end
  local body = table.concat(out) .. var(480) .. "\xFF\x2F\0"
  turn = turn % 4 + 1
  local path = tmp .. turn .. ".mid"
  local f = io.open(path, "wb")
  if not f then return end
  f:write("MThd", pack(">I4I2I2I2", 6, 0, 1, 960), "MTrk", pack(">I4", #body), body)
  f:close()
  local src = R.PCM_Source_CreateFromFile(path)
  if not src then return end
  local p = R.CF_CreatePreview(src)
  if not p then R.PCM_Source_Destroy(src) return end
  R.CF_Preview_SetOutputTrack(p, 0, track)
  R.CF_Preview_Play(p)
  held = { p = p, src = src, stop = R.time_precise() + ev[#ev][1] + .6 }
end
-- just a short bit while dragging to another pitch
function S.blip(n)
  if not A.prefs.hear or A.playing then return end
  local len = min(n.off - n.on, floor(A.tps(n.on) * .35))
  S.hear({ { on = n.on, off = n.on + len, pitch = n.pitch, vel = n.vel, rvel = n.rvel, ch = n.ch, l = n.l } })
end
function S.click(list) if A.prefs.hear and not A.playing then S.hear(list) end end

function S.cleanup() S.stop() for i = 1, 4 do os.remove(tmp .. i .. ".mid") end end

-- ── live monitor ───────────────────────────────────

local seq
-- events since the last frame, oldest first
local function fresh()
  local list, k, newest = {}, 0, nil
  while k < 1000 do
    local id, buf, ago, dev, pos = R.MIDI_GetRecentInputEvent(k)
    if id == 0 or id == seq then break end
    newest = newest or id
    if not seq then break end -- nothing from before the window opened
    list[#list + 1] = { buf, pos, dev, ago }
    k = k + 1
  end
  seq = newest or seq or -1
  for i = 1, #list // 2 do list[i], list[#list + 1 - i] = list[#list + 1 - i], list[i] end
  return list
end

local function state(ch)
  local c = S.chan[ch]
  if not c then c = { 0, 0, 0 } S.chan[ch] = c end
  return c
end

-- held keys, low to high
function S.held()
  local t = {}
  for _, v in pairs(S.voices) do t[#t + 1] = v end
  table.sort(t, function(a, b) return a.key < b.key end)
  return t
end

function S.poll()
  if held and R.time_precise() > held.stop then S.stop() end
  local cfg = A.d and A.d.cfg or M.config(A.prefs)
  local P = S.perf
  local list = fresh()
  local _, rate = R.GetAudioDeviceInfo("SRATE", "")
  rate = tonumber(rate) or 48000
  for _, e in ipairs(list) do
    local b, pos, dev, at = e[1], e[2], e[3] & 0xFFFF, A.now + min(0, e[4]) / rate -- when it arrived, not when the window looked
    if dev ~= S.dev then
      local ok, name = R.GetMIDIInputName(dev, "")
      S.dev, name = dev, ok and name ~= "" and name or "Virtual Keyboard"
      -- the Osmose's third port remote-controls the DAW, it carries no playing
      S.remote = name:lower():find("daw control", 1, true) or name:find("MIDIIN3 (Osmose", 1, true)
      if not S.remote then S.device = name end
    end
    local s, x, y = b:byte(1, 3)
    if s and s >= 0x80 and s < 0xF0 and not S.remote then
      local ty, ch, L, v = s >> 4, s & 15, nil, nil
      if ty == 9 and (y or 0) > 0 then
        local c = state(ch)
        S.voices[ch << 7 | x] = { key = x, ch = ch, vel = y, poly = 0, t = at, c = c }
        S.last = A.now
        S.tap(at, "on", ch, x, y)
        if P then P.join(pos, S.voices[ch << 7 | x]) end
      elseif ty == 8 or ty == 9 then
        if S.voices[ch << 7 | x] then S.tap(at, "off", ch, x, ty == 8 and y or 64) end
        S.voices[ch << 7 | x] = nil
      elseif ty == 14 then L, v = 1, ((x | y << 7) - 8192) * cfg.range / 8192
      elseif ty == 13 then L, v = 2, x
      elseif ty == 10 then local k = S.voices[ch << 7 | x] if k then k.poly = y S.tap(at, "lane", ch, 2, y, { k }) if P then P.take(pos, ch, 2, y, k) end end
      elseif ty == 11 then
        if x == cfg.tcc then L, v = 3, y elseif x == tonumber(cfg.press) then L, v = 2, y
        elseif x == 123 or x == 120 then S.voices = {} end
      end
      if L then
        state(ch)[L] = v
        S.last = A.now
        local on = {}
        for _, q in pairs(S.voices) do if q.ch == ch then on[#on + 1] = q end end
        S.tap(at, "lane", ch, L, v, on)
        if P then P.take(pos, ch, L, v) end
      end
    end
  end
  if P then P.frame() end
end

-- ── re-performing expression ───────────────────────
-- play along on the keyboard: your bends, pressure and aftertouch go onto the existing notes, their pitch and timing stay.
-- Held keys map low to high onto the sounding notes; with fewer keys than notes the top key drives the rest

function S.perform()
  if S.perf then return S.perform_end() end
  if not A.d or #A.d.notes == 0 then return end
  local list = {}
  for _, n in ipairs(#A.sel > 0 and A.sel or A.d.notes) do list[#list + 1] = n end
  table.sort(list, M.by_time)
  local P = { notes = list, cap = {}, from = 1, was = nil }
  local lanes = { A.prefs.take_bend, A.prefs.take_press, A.prefs.take_timbre }

  local function sounding(t)
    local out = {}
    for _, n in ipairs(list) do
      if n.on > t then break end
      if n.off > t then out[#out + 1] = n end
    end
    table.sort(out, function(a, b) return a.pitch < b.pitch end)
    return out
  end
  -- the notes a held key drives
  local function driven(t, voice)
    local v, s, out = S.held(), sounding(t), {}
    for i, n in ipairs(s) do if v[min(i, #v)] == voice then out[#out + 1] = n end end
    return out
  end
  local function put(n, t, L, v)
    if not lanes[L] then return end
    P.cap[n] = P.cap[n] or {}
    local q = P.cap[n][L] or { n = 0, t = {}, v = {}, s = {}, b = {} }
    P.cap[n][L] = q
    C.push(q, max(0, floor(t - n.on + .5)), v, 1)
  end
  local function start(n, t, voice)
    local c = voice.c
    put(n, t, 1, c[1]) put(n, t, 2, max(c[2], voice.poly)) put(n, t, 3, c[3])
  end
  function P.take(pos, ch, L, v, voice)
    if pos < 0 then return end
    local t = A.tick(pos)
    for _, k in pairs(S.voices) do
      if (voice and k == voice) or (not voice and k.ch == ch) then for _, n in ipairs(driven(t, k)) do put(n, t, L, v) end end
    end
  end
  function P.join(pos, voice) if pos >= 0 then local t = A.tick(pos) for _, n in ipairs(driven(t, voice)) do start(n, t, voice) end end end
  function P.frame()
    if not A.playing then if P.was then S.perform_end() end return end
    -- a key already held when a note begins writes from its very start
    local t = A.play_t or 0
    if P.was and t > P.was then
      for _, n in ipairs(list) do
        if n.on > P.was and n.on <= t then for _, k in pairs(S.voices) do for _, m in ipairs(driven(n.on, k)) do if m == n then start(n, n.on, k) end end end end
      end
    end
    P.was = t
  end
  S.perf = P
  A.busy = true
  if not A.playing then
    -- playback starts at the top of the bar before
    local function bar(qn) local _, a = R.TimeMap_QNToMeasures(0, qn) return a end
    R.SetEditCurPos(max(0, R.TimeMap2_QNToTime(0, bar(bar(R.TimeMap2_timeToQN(0, A.time(list[1].on))) - .01))), false, false)
    R.Main_OnCommand(1007, 0)
  end
end

function S.perform_end(drop) -- drop = throw this take away
  local P = S.perf
  S.perf, A.busy = nil, nil
  if not P then return end
  if R.GetPlayState() & 1 == 1 then R.Main_OnCommand(1016, 0) end
  if drop then return end
  local list = {}
  for n in pairs(P.cap) do list[#list + 1] = n end
  if #list == 0 or not A.valid() then return end
  if not A.begin("Perform expression", list, true) then return end
  for n, lanes in pairs(P.cap) do
    local len, join = n.off - n.on, max(1, floor(A.tps(n.on) * .015))
    for L, q in pairs(lanes) do
      local p = C.thin(q, L == 1 and .01 or .6)
      -- held (almost) to the end: the last value stays, the old curve does not come back
      local to = p.t[p.n] >= len - join * 6 and math.huge or max(p.t[p.n], p.t[1] + 1)
      n.l[L] = C.replace(n.l[L], p.t[1], to, p, join)
    end
  end
  A.finish()
  A.say(#list .. (#list == 1 and " note" or " notes") .. " re-performed")
end

return S
