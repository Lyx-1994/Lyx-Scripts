-- Model: reads a take's MIDI into notes that own their expression, and writes back only what changed. No REAPER calls
--
-- note = { on, off, pitch, vel, rvel, ch (0..15), sel, mute,
-- 4 means velocity, no curve
-- overlaps another note on its channel, expression is common
-- where it came from in the stream
local C = require("curve")
local M = {}

local unpack, pack, sub, char = string.unpack, string.pack, string.sub, string.char
local floor, max, min = math.floor, math.max, math.min

M.BEND, M.PRESS, M.TIMBRE = 1, 2, 3
local REST = { 8192, 0, 64, 0, 0, 0, 0, 0 } -- what a synth assumes before any message arrives
local CC_REST = { [7] = 100, [8] = 64, [10] = 64, [11] = 127 }

-- MPE master channel, 0-based, nil = none
-- bend range in semitones
-- where pressure lives
-- CC of the third axis
-- the CC put into each of the four lanes, nil = its own source
-- the next three are decided by owners, from the data
-- curves every note has of its own
-- [lane] = channel, a CC with one curve for the whole take: mod wheel, pedals, expression
-- both kinds together
function M.config(t)
  t = t or {}
  local function x(v) return v and v >= 0 and v or nil end
  return { master = t.master, range = t.range or 48, press = t.press or "chan", tcc = t.tcc or 74, x = { x(t.x1), x(t.x2), x(t.x3), x(t.x4) }, lanes = { 1, 2, 3 }, wide = {}, shown = { 1, 2, 3 } }
end
-- the CC of a lane, nil for bend and aftertouch
function M.cc(cfg, L)
  if L == 2 then return tonumber(cfg.press) end
  return L == 3 and cfg.tcc or L > 4 and cfg.x[L - 4] or nil
end
function M.lane_of(cfg, cc) for _, L in ipairs(cfg.lanes) do if M.cc(cfg, L) == cc then return L end end end

function M.to_raw(cfg, L, v)
  if L == 1 then return max(0, min(16383, floor(v * 8192 / cfg.range + .5) + 8192)) end
  return max(0, min(127, floor(v + .5)))
end
local to_raw = M.to_raw

-- ── reading ──────────────────────────────────────────────

function M.parse(buf)
  local P, last = buf .. "\0\0\0", #buf
  local tick, flag, s1, s2, s3, pos, bez = {}, {}, {}, {}, {}, {}, {}
  local n, p, t = 0, 1, 0
  while p <= last do
    local d, f, l, a, b, c = unpack("<i4BI4BBB", P, p)
    n, t = n + 1, t + d
    tick[n], flag[n], s1[n], s2[n], s3[n], pos[n] = t, f, l > 0 and a or 0, b, c, p
    -- REAPER keeps bezier tension in a meta event right after
    if a == 0xFF and b == 0x0F and l >= 12 and sub(buf, p + 11, p + 15) == "CCBZ " then bez[n - 1] = unpack("<f", P, p + 17) end
    p = p + 9 + l
  end
  pos[n + 1] = last + 1
  return { n = n, tick = tick, flag = flag, s1 = s1, s2 = s2, s3 = s3, pos = pos, bez = bez, buf = buf }
end

-- who a CC put into a lane belongs to. MPE sends mod wheel, pedals and the like on the master channel, for all notes at once; only when most of it sits on the notes' own channels does every note have its curve
local function owners(cfg, ev)
  local S1, S2, at, any = ev.s1, ev.s2, {}, false
  cfg.lanes, cfg.wide, cfg.shown = { 1, 2, 3 }, {}, { 1, 2, 3 }
  for slot = 1, 4 do
    local cc = cfg.x[slot]
    if cc and (at[cc] or cc == cfg.tcc or cc == tonumber(cfg.press)) then cfg.x[slot] = nil -- has a lane already
    elseif cc then at[cc], any = { L = slot + 4 }, true end
  end
  if not any then return end
  local on, k, only = {}, 0, nil
  for i = 1, ev.n do
    local s = S1[i]
    if s >> 4 == 9 and ev.s3[i] > 0 then if not on[s & 15] then on[s & 15], k, only = true, k + 1, s & 15 end
    elseif s >> 4 == 11 and at[S2[i]] then local q = at[S2[i]] q[s & 15] = (q[s & 15] or 0) + 1 end
  end
  local home = cfg.master or k < 2 and (only or 0) or nil
  for slot = 1, 4 do
    local q = at[cfg.x[slot]]
    if q then
      local own = 0
      for c = 0, 15 do if c ~= home and on[c] then own = own + (q[c] or 0) end end
      if home and (q[home] or 0) >= own then cfg.wide[q.L] = home else cfg.lanes[#cfg.lanes + 1] = q.L end
      cfg.shown[#cfg.shown + 1] = q.L
    end
  end
end

-- one sweep decides which note owns which event
function M.build(ev, cfg, ppq)
  local T, F, S1, S2, S3, bez = ev.tick, ev.flag, ev.s1, ev.s2, ev.s3, ev.bez
  owners(cfg, ev)
  local K, of, all = cfg.range / 8192, {}, {}
  for _, L in ipairs(cfg.lanes) do local cc = M.cc(cfg, L) if cc then of[cc] = L end end
  -- a curve for the whole take poses as one note from start to end, so every tool works on it. Stray ones on other channels do not count and go away with the next edit, so what shows is what sounds
  local wide = {}
  for L, c in pairs(cfg.wide) do
    local cc = M.cc(cfg, L)
    local w = { wide = true, sel = true, on = 0, off = max(1, ev.tick[ev.n] or 1), pitch = -L, vel = 0, rvel = 0, ch = c, cc = cc, L = L, ev = {}, l = { [L] = { n = 1, t = { 0 }, v = { CC_REST[cc] or 0 }, s = { 0 }, b = {}, virtual = true } } }
    wide[L], all[cc] = w, w
  end
  local chan_press, poly = cfg.press == "chan", cfg.press == "poly"
  local win = (ppq or 960) // 24 -- messages this close before a note set it up
  local notes, nn, st, init, rpn = {}, 0, {}, {}, {}
  local loose = {} -- expression that belongs to no note, new notes keep clear of it
  local seen = { false, false, false }
  for c = 0, 15 do st[c] = { act = {}, n = 0, gap = {}, g = 0, raw = { table.unpack(REST) } } end

  local function add(l, L, t, raw, s, b)
    local n = l.n
    if t > l.t[n] then n = n + 1 l.n = n
    elseif n > 1 and l.s[n - 1] ~= 0 then t = l.t[n] + 1 n = n + 1 l.n = n -- a ramp lands here and then jumps, both points count
    else
      l.b[n] = nil
      if n == 1 then l.virtual = nil end
    end
    l.t[n], l.s[n] = t, s
    l.v[n] = L == 1 and (raw - 8192) * K or raw
    if b then l.b[n] = b end
  end
  local function which(i) -- lane and raw value of an event
    local ty, L, raw = S1[i] >> 4, nil, nil
    if ty == 0xE then L, raw = 1, S2[i] | S3[i] << 7
    elseif ty == 0xB then
      L = of[S2[i]] raw = L and S3[i]
    elseif ty == 0xD then if chan_press then L, raw = 2, S2[i] end
    elseif ty == 0xA then if poly then L, raw = 2, S3[i] end end
    return L, raw
  end
  -- messages while nothing sounds: close to the next note they set it up, the rest is the tail of the last one
  local function settle_gap(S, c, note)
    local last, from = S.last, note and note.on - win
    for k = 1, S.g do
      local i = S.gap[k]
      if note and T[i] >= from then
        local L, raw = which(i)
        add(note.l[L], L, 0, raw, F[i] >> 4, bez[i])
        if note.ev then note.ev[#note.ev + 1] = i end
        note.pre = min(note.pre, T[i])
        S.raw[L] = raw
      else
        local L, raw = which(i)
        S.raw[L] = raw
        if last then
          if last.ev then
            add(last.l[L], L, T[i] - last.on, raw, F[i] >> 4, bez[i])
            last.ev[#last.ev + 1] = i
          else loose[#loose + 1] = { on = T[i], off = T[i] + 1, pitch = -1, ch = c, shared = true, loose = true } end
        else
          init[c] = init[c] or { table.unpack(REST) }
          init[c][L] = raw
          loose[#loose + 1] = { on = T[i], off = T[i] + 1, pitch = -1, ch = c, shared = true, loose = true }
        end
        if note then local l = note.l[L] if l.virtual then l.v[1] = L == 1 and (raw - 8192) * K or raw end end
      end
    end
    S.g = 0
  end

  for i = 1, ev.n do
    local s = S1[i]
    if s >= 0x80 and s < 0xF0 then
      local ty, c = s >> 4, s & 15
      local S = st[c]
      if ty == 9 and S3[i] > 0 then
        local r = S.raw
        local note = {
          on = T[i], pitch = S2[i], vel = S3[i], rvel = 64, ch = c, ch0 = c, sel = F[i] & 1 == 1, mute = F[i] & 2 == 2,
          i_on = i, ev = {}, pre = T[i],
          l = { { n = 1, t = { 0 }, v = { (r[1] - 8192) * K }, s = { 0 }, b = {}, virtual = true },
                { n = 1, t = { 0 }, v = { poly and 0 or r[2] }, s = { 0 }, b = {}, virtual = true },
                { n = 1, t = { 0 }, v = { r[3] }, s = { 0 }, b = {}, virtual = true } },
        }
        for k = 4, #cfg.lanes do local L = cfg.lanes[k] note.l[L] = { n = 1, t = { 0 }, v = { r[L] }, s = { 0 }, b = {}, virtual = true } end
        note.sel0 = note.sel
        nn = nn + 1 notes[nn] = note
        if S.n > 0 or c == cfg.master then
          note.shared, note.ev = true, nil
          for k = 1, S.n do S.act[k].shared, S.act[k].ev = true, nil end
        end
        if S.g > 0 then settle_gap(S, c, note) end
        S.n = S.n + 1
        S.act[S.n] = note
      elseif ty == 8 or ty == 9 then
        for k = 1, S.n do
          local note = S.act[k]
          if note.pitch == S2[i] then
            note.off, note.i_off = T[i], i
            if ty == 8 then note.rvel = S3[i] end
            table.remove(S.act, k)
            S.n = S.n - 1
            S.last = note
            break
          end
        end
      else
        local L, raw = which(i)
        if L then
          seen[L] = true
          if ty == 0xA then
            -- poly aftertouch belongs to one key, whatever the channel does
            for k = 1, S.n do
              local note = S.act[k]
              if note.pitch == S2[i] then
                add(note.l[2], 2, T[i] - note.on, raw, F[i] >> 4, bez[i])
                note.evp = note.evp or {}
                note.evp[#note.evp + 1] = i
                break
              end
            end
          elseif S.n == 0 then
            S.g = S.g + 1
            S.gap[S.g] = i
          else
            S.raw[L] = raw
            for k = 1, S.n do
              local note = S.act[k]
              if note.ev then
                add(note.l[L], L, T[i] - note.on, raw, F[i] >> 4, bez[i])
                note.ev[#note.ev + 1] = i
              end
            end
          end
        elseif ty == 0xB and all[S2[i]] then
          local w = all[S2[i]]
          if c == w.ch then add(w.l[w.L], w.L, T[i], S3[i], F[i] >> 4, bez[i]) end
          w.ev[#w.ev + 1] = i
        elseif ty == 0xB then
          -- RPN 0 = bend range, some controllers announce it
          local r = rpn[c] or {}
          rpn[c] = r
          if S2[i] == 101 then r.m = S3[i] elseif S2[i] == 100 then r.l = S3[i]
          elseif S2[i] == 6 and r.m == 0 and r.l == 0 and c ~= cfg.master and S3[i] > 0 then rpn.range = S3[i] end
        end
      end
    end
  end
  local e = T[ev.n] or 0
  for c = 0, 15 do
    local S = st[c]
    for k = 1, S.n do S.act[k].off = max(e, S.act[k].on + 1) S.last = S.act[k] end
    settle_gap(S, c, nil)
  end
  -- notes that share a channel: their part cut out of the whole channel's curve
  local whole = {}
  for _, n in ipairs(notes) do if n.shared then whole[n.ch] = whole[n.ch] or {} end end
  if next(whole) then
    for i = 1, ev.n do
      local s = S1[i]
      local q = s >= 0xB0 and s < 0xF0 and whole[s & 15]
      if q then
        local L, raw = which(i)
        if L then
          q[L] = q[L] or { n = 1, t = { -1 }, v = { L == 1 and 0 or REST[L] }, s = { 0 }, b = {} }
          add(q[L], L, T[i], raw, F[i] >> 4, bez[i])
        end
      end
    end
    for _, n in ipairs(notes) do
      if n.shared then
        for _, L in ipairs(cfg.lanes) do
          local q = whole[n.ch][L]
          if q and not (poly and L == 2) then
            n.l[L] = C.slice(q, n.on, n.off)
            n.l[L].virtual = q.t[C.find(q, n.on)] ~= n.on or nil
          end
        end
      end
    end
  end
  -- plain MIDI: everything on one channel
  local plain = notes[1] and notes[1].ch
  for _, n in ipairs(notes) do if n.ch ~= plain then plain = nil break end end
  if plain ~= cfg.master and cfg.master then plain = nil end
  local d = { plain = plain, wide = wide, redo = {}, loose = loose, ev = ev, cfg = cfg, ppq = ppq or 960, notes = notes, dirty = {}, gone = {}, wipe = {}, init = init, seen = seen, rpn = rpn.range, len = e }
  return d
end

-- is it an MPE performance: a note outside the master channel has expression of its own
function M.is_mpe(d)
  for _, n in ipairs(d.notes) do
    if n.ch ~= (d.cfg.master or 0) and not n.shared then
      for _, l in pairs(n.l) do if l.n > 1 or not l.virtual then return true end end
    end
  end
  return false
end

-- does the note own this lane
local function owns(d, n, L) return not n.shared or (L == 2 and d.cfg.press == "poly") end
M.owns = owns

-- ── channel channels ───────────────────────────────────

local function by_time(a, b)
  if a.on ~= b.on then return a.on < b.on end
  if a.pitch ~= b.pitch then return a.pitch < b.pitch end
  return a.off < b.off
end
M.by_time = by_time

-- what is taken per channel; top = latest end so far
local function occupancy(d, except)
  local o = {}
  for c = 0, 15 do o[c] = { on = {}, top = {}, n = 0 } end
  local list = {}
  for _, n in ipairs(d.notes) do if not except[n] then list[#list + 1] = n end end
  for _, n in ipairs(d.loose) do if not d.wipe[n.ch] then list[#list + 1] = n end end
  table.sort(list, by_time)
  for _, n in ipairs(list) do
    local q = o[n.ch]
    local k = q.n + 1
    q.n, q.on[k], q.top[k] = k, n.on, max(n.off, q.top[k - 1] or 0)
  end
  return o
end
local function before(q, t) -- last entry starting before t
  local lo, hi = 0, q.n
  while lo < hi do local m = (lo + hi + 1) // 2 if q.on[m] < t then lo = m else hi = m - 1 end end
  return lo
end

-- a free channel for every note in list: the one whose last note ended longest ago, so releases ring undisturbed.
-- Returns the notes that found none, those are left as they were
function M.assign(d, list)
  local failed, except = {}, {}
  for _, n in ipairs(list) do
    except[n] = true
    -- the messages of a shared stretch stay behind, nobody else may move in
    if n.shared and n.i_on and not n.ev then d.loose[#d.loose + 1] = { on = n.on, off = n.off, pitch = -1, ch = n.ch0, shared = true, loose = true } end
  end
  table.sort(list, by_time)
  local o = occupancy(d, except)
  local prev = -1
  for _, n in ipairs(list) do
    local best, score = nil, -1
    for k = 1, 16 do
      local c = (prev + k) % 16
      if c ~= d.cfg.master then
        local q = o[c]
        local i = before(q, n.off) -- everything that starts before this one ends
        local top = i > 0 and q.top[i] or -1
        local gap = i > 0 and n.on - top or math.huge
        if top <= n.on and gap > score then best, score = c, gap end
      end
    end
    if best then
      n.ch, n.shared, prev = best, nil, best
      local q = o[best]
      local i = before(q, n.on + 1) + 1
      table.insert(q.on, i, n.on) table.insert(q.top, i, 0)
      q.n = q.n + 1
      for j = i, q.n do
        local m = max(j == i and n.off or q.top[j], q.top[j - 1] or 0)
        if j > i and m == q.top[j] then break end
        q.top[j] = m
      end
    else
      failed[#failed + 1] = n
    end
  end
  return failed
end

-- before an expression edit: notes that share a channel get their own. Notes on the master channel (plain MIDI) are converted together
function M.touch(d, list)
  local move, plain = {}, false
  for _, n in ipairs(list) do
    if n.shared then
      move[#move + 1] = n
      if n.ch == d.cfg.master then plain = true end
    end
    if n.wide then d.redo[n] = true else d.dirty[n] = true end
  end
  if #move == 0 then return true end
  if plain then M.convert(d) else M.assign(d, move) end
  for _, n in ipairs(move) do if n.shared then return false end end
  return true
end

-- one channel per note for the whole take. Common expression is copied to each note and removed, other messages stay
function M.convert(d)
  local move, stay = {}, {}
  for _, n in ipairs(d.notes) do if n.shared then move[#move + 1] = n end end
  local failed = M.assign(d, move)
  for _, n in ipairs(d.notes) do if n.i_on and n.ch == n.ch0 then stay[n.ch0] = true end end
  for _, n in ipairs(move) do
    if not n.shared then
      d.dirty[n] = true
      if n.i_on and not stay[n.ch0] then d.wipe[n.ch0] = true end
    end
  end
  return #failed
end

-- no expression of its own
local function bare(n) for _, l in pairs(n.l) do if not l.virtual or l.n > 1 then return false end end return true end
M.bare = bare

-- a moved note that now collides on its channel gets another one; where it runs into a neighbour's setup or tail, that neighbour is rewritten too
local function settle(d)
  local by = {}
  local function file(list)
    for _, n in ipairs(list) do
      if not (n.loose and d.wipe[n.ch]) then
        by[n.ch] = by[n.ch] or {}
        table.insert(by[n.ch], n)
      end
    end
  end
  file(d.notes) file(d.loose)
  local move = {}
  for _, q in pairs(by) do
    table.sort(q, by_time)
    local top, who = -1, nil
    for _, n in ipairs(q) do
      if n.on < top and not (n.shared and who.shared) then
        local m = d.dirty[n] and not n.shared and n or d.dirty[who] and not who.shared and who
        if m and m.ch == d.plain and bare(m) then
          m.shared = true -- plain MIDI chords live on one channel
        elseif m then
          move[#move + 1] = m
          if m == who then top, who = n.off, n end
          goto next
        end
      end
      if n.off > top then top, who = n.off, n end
      ::next::
    end
  end
  if #move > 0 then
    for _, n in ipairs(move) do d.dirty[n] = true end
    if #M.assign(d, move) > 0 then return nil end
    return settle(d)
  end
  for c, q in pairs(by) do
    local list = {}
    for _, n in ipairs(q) do if not n.loose then list[#list + 1] = n end end
    by[c] = list
    for k = 1, #list - 1 do
      local a, b = list[k], list[k + 1]
      if d.dirty[a] and not d.dirty[b] and not b.shared and b.pre < a.off then d.dirty[b] = true end
      if d.dirty[b] and not d.dirty[a] and not a.shared then
        for _, l in pairs(a.l) do if a.on + l.t[l.n] >= b.on then d.dirty[a] = true end end
      end
    end
  end
  return by
end

-- ── writing ──────────────────────────────────────────────

-- the lane a channel-wide message belongs to
local function common_lane(cfg, s, b)
  local ty = s >> 4
  if ty == 0xE then return 1 elseif ty == 0xD then return cfg.press == "chan" and 2 or nil
  elseif ty == 0xB then return M.lane_of(cfg, b) end
end

local OURS, INTACT = 10, 20 -- see in_force
-- builds the new stream. Untouched events are copied byte for byte; order within one tick: last values → note-off → setup → note-on → later values
-- returns nil when there is no free channel, nothing is written then
function M.compile(d)
  local ev, cfg = d.ev, d.cfg
  local T, F, S1, S2, S3, pos, buf, N = ev.tick, ev.flag, ev.s1, ev.s2, ev.s3, ev.pos, ev.buf, ev.n
  local by = settle(d)
  if not by then return nil end

  -- take the old events out
  local cut, breaks, hot = {}, {}, {}
  local function drop(i)
    if i and not cut[i] then
      cut[i] = true
      breaks[#breaks + 1] = i
      if ev.bez[i] then drop(i + 1) end
    end
  end
  local function lift(n)
    drop(n.i_on) drop(n.i_off)
    if n.ev then for k = 1, #n.ev do drop(n.ev[k]) end hot[n.ch0] = true end
    if n.evp then for k = 1, #n.evp do drop(n.evp[k]) end end
  end
  for n in pairs(d.gone) do lift(n) end
  for n in pairs(d.dirty) do
    if n.i_on then lift(n) end
    if not n.shared then hot[n.ch] = true end
  end
  for w in pairs(d.redo) do for _, i in ipairs(w.ev) do drop(i) end end
  if next(d.wipe) then
    for c in pairs(d.wipe) do hot[c] = true end
    for i = 1, N do if S1[i] < 0xF0 and d.wipe[S1[i] & 15] and common_lane(cfg, S1[i], S2[i]) then drop(i) end end
  end
  -- a channel with shared notes: the value in force has to be looked up in its events, collected here
  local kept = {}
  for _, n in ipairs(d.notes) do if n.i_on and not n.ev and hot[n.ch0] and not d.wipe[n.ch0] then kept[n.ch0] = kept[n.ch0] or { {}, {}, {}, {}, {}, {}, {}, {} } end end
  if next(kept) then
    for i = 1, N do
      local q = S1[i] < 0xF0 and kept[S1[i] & 15]
      local L = q and common_lane(cfg, S1[i], S2[i])
      if L then q[L][#q[L] + 1] = i end
    end
  end
  -- only the selection changed: patch the flag in place
  local patch = {}
  for _, n in ipairs(d.notes) do
    if n.i_on and n.sel ~= n.sel0 and not d.dirty[n] then
      for _, i in ipairs({ n.i_on, n.i_off }) do
        patch[i] = F[i] & ~1 | (n.sel and 1 or 0)
        breaks[#breaks + 1] = i
      end
    end
  end

  -- line up the new ones
  local keys, kt, kf, k1, k2, k3, kb, q = {}, {}, {}, {}, {}, {}, {}, 0
  -- side 0 = first in its tick, 1 = last
  local function put(tick, side, rank, flag, a, b, c, tension)
    q = q + 1
    keys[q] = tick << 26 | side << 25 | rank << 23 | q
    kt[q], kf[q], k1[q], k2[q], k3[q], kb[q] = tick, flag, a, b, c or false, tension or false
  end
  local function value(n, L, tick, side, rank, raw, s, b)
    local c = n.ch
    if s == 5 then b = b or 0 else b = nil end
    s = s << 4
    if L == 1 then put(tick, side, rank, s, 0xE0 | c, raw & 127, raw >> 7, b)
    elseif L == 2 and cfg.press == "chan" then put(tick, side, rank, s, 0xD0 | c, raw, nil, b)
    elseif L == 2 and cfg.press == "poly" then put(tick, side, rank, s, 0xA0 | c, n.pitch, raw, b)
    else put(tick, side, rank, s, 0xB0 | c, M.cc(cfg, L), raw, b) end
  end
  local function emit(n, state, stop)
    local len = n.off - n.on
    local fl = (n.sel and 1 or 0) | (n.mute and 2 or 0)
    for _, L in ipairs(cfg.lanes) do
      if owns(d, n, L) then
        local l = n.l[L]
        local t, v, s, last = l.t, l.v, l.s, l.n
        while last > 1 and t[last] > len and n.on + t[last] >= stop do last = last - 1 end
        local poly = L == 2 and cfg.press == "poly"
        local first = 1
        if l.virtual and (last == 1 or s[1] == 0) and to_raw(cfg, L, v[1]) == (poly and 0 or state[L]) then first = 2 end
        local hold = first == 2 and to_raw(cfg, L, v[1]) or nil -- value being held right now
        for i = first, last do
          local raw = to_raw(cfg, L, v[i])
          local sh = i == last and 0 or s[i]    -- the last point always holds, or it would glide into the next note
          if not (raw == hold and sh == 0) then
            local at = t[i]
            if at <= 0 then value(n, L, n.on, 1, poly and 3 or 1, raw, sh, l.b[i])
            elseif at < len then value(n, L, n.on + at, 1, 3, raw, sh, l.b[i])
            else value(n, L, n.on + at, 0, 0, raw, sh, l.b[i]) end
          end
          hold = sh == 0 and raw or nil
        end
        if not poly then state[L], state[L + OURS] = to_raw(cfg, L, v[last]), n.on + t[last] end
      end
    end
    put(n.on, 1, 2, fl, 0x90 | n.ch, n.pitch, max(1, min(127, floor(n.vel + .5))))
    put(n.off, 0, 1, fl, 0x80 | n.ch, n.pitch, max(0, min(127, floor(n.rvel + .5))))
  end
  for w in pairs(d.redo) do -- one curve for the whole take, ahead of the notes in its tick
    local l, was = w.l[w.L], nil
    for i = 1, l.n do
      local raw, sh = to_raw(cfg, w.L, l.v[i]), i == l.n and 0 or l.s[i]
      if i == 1 and l.virtual and sh == 0 then goto next end -- nobody ever sent this value
      if raw ~= was or sh ~= 0 then put(l.t[i], 0, 0, sh << 4, 0xB0 | w.ch, w.cc, raw, sh == 5 and (l.b[i] or 0) or nil) end
      was = sh == 0 and raw or nil
      ::next::
    end
  end
  -- what the file said last before t. state: L values (-1 = unsure), L + OURS the tick of our own last word, L + INTACT the file's own course is still intact
  local function in_force(q, state, t)
    for _, L in ipairs(cfg.lanes) do
      local w = q[L]
      local p = w.p or 0
      while w[p + 1] and T[w[p + 1]] < t do
        p = p + 1
        if cut[w[p]] then w.gone = true else w.last, w.gone = w[p], false end
      end
      w.p = p
      local i, ours = w.last, state[L + OURS] or 0
      local file = i and T[i] >= ours
      if file then state[L] = F[i] >> 4 ~= 0 and -1 or L == 1 and S2[i] | S3[i] << 7 or S1[i] >> 4 == 0xD and S2[i] or S3[i] end
      state[L + INTACT] = not w.gone and (file or ours == 0)
    end
  end
  for n in pairs(d.dirty) do if n.shared and not d.gone[n] then emit(n, REST, math.huge) end end
  for c in pairs(hot) do
    local state, off = { table.unpack(d.init[c] or REST) }, -1
    if d.wipe[c] then state = { table.unpack(REST) } end
    local list = by[c] or {}
    for k = 1, #list do
      local n, nx = list[k], list[k + 1]
      if kept[c] then in_force(kept[c], state, d.dirty[n] and n.on + 1 or n.on) end
      if d.dirty[n] and not n.shared then
        emit(n, state, nx and (d.dirty[nx] and nx.on or nx.pre) or math.huge)
      elseif n.on >= off and not d.dirty[n] then
        -- a neighbour relied on the old value: write it down so its sound stays
        for _, L in ipairs(cfg.lanes) do
          local l = n.l[L]
          local raw = to_raw(cfg, L, l.v[1])
          if l.virtual and raw ~= state[L] and not state[L + INTACT] and not (L == 2 and cfg.press == "poly") then
            value(n, L, n.on, 0, 2, raw, 0)
            state[L], state[L + OURS] = raw, n.on
          end
        end
      end
      if n.off >= off then
        off = n.off
        if not d.dirty[n] then for _, L in ipairs(cfg.lanes) do local l = n.l[L] state[L] = to_raw(cfg, L, l.v[l.n]) end end
      end
    end
  end

  -- merge
  table.sort(keys)
  table.sort(breaks)
  local out, o, cur, i, bi = {}, 0, 0, 1, 1
  local function run(j) -- copy i..j
    while i <= j do
      while breaks[bi] and breaks[bi] < i do bi = bi + 1 end
      local b = breaks[bi]
      local e = b and b <= j and b - 1 or j
      if e >= i then
        out[o + 1], out[o + 2] = pack("<i4", T[i] - cur), sub(buf, pos[i] + 4, pos[e + 1] - 1)
        o, cur, i = o + 2, T[e], e + 1
      end
      if b and b == i and i <= j then
        if not cut[i] then
          o = o + 1
          out[o] = pack("<i4B", T[i] - cur, patch[i]) .. sub(buf, pos[i] + 5, pos[i + 1] - 1)
          cur = T[i]
        end
        i = i + 1
      end
    end
  end
  local k0 = 1
  for x = 1, q do
    local key = keys[x]
    local id = key & 0x7FFFFF
    local tick, side = kt[id], key >> 25 & 1
    local lo, hi = k0, N -- the end marker always stays last
    while lo < hi do
      local m = (lo + hi) // 2
      if T[m] < tick + side then lo = m + 1 else hi = m end
    end
    k0 = lo
    run(lo - 1)
    o = o + 1
    if k3[id] then out[o] = pack("<i4BI4BBB", tick - cur, kf[id], 3, k1[id], k2[id], k3[id])
    else out[o] = pack("<i4BI4BB", tick - cur, kf[id], 2, k1[id], k2[id]) end
    cur = tick
    if kb[id] then o = o + 1 out[o] = pack("<i4Bs4", 0, 0, "\xFF\x0FCCBZ \0" .. pack("<f", kb[id])) end
  end
  run(N - 1)
  local len = max(T[N], cur)
  o = o + 1
  out[o] = pack("<i4", len - cur) .. sub(buf, pos[N] + 4)
  return table.concat(out), len
end

-- ── notes ──────────────────────────────────────────

-- notes whose last point still ramps: REAPER glides it into the next note, a rewrite fixes that
function M.gliding(d)
  local list = {}
  for _, n in ipairs(d.notes) do
    if not n.shared then
      for _, l in pairs(n.l) do if l.s[l.n] ~= 0 then list[#list + 1] = n break end end
    end
  end
  return list
end

function M.new_note(d, f)
  local n = {
    on = f.on, off = max(f.on + 1, f.off), pitch = f.pitch, vel = f.vel or 96, rvel = f.rvel or 64, ch = f.ch or -1,
    sel = f.sel ~= false, mute = f.mute or false, l = f.l,
  }
  n.sel0, n.pre = n.sel, n.on
  if not n.l then
    n.l = { C.new(0), C.new(0) }
    -- a take that uses pressure needs it on new notes too, many MPE sounds stay silent without
    if d.seen[2] then n.l[2] = C.new(n.vel) n.l[2].virtual = nil end
    M.fit(d, n)
  end
  return n
end
-- the lanes a note needs in this take: extra ones go, missing ones start where this performance usually does
function M.fit(d, n)
  local want = {}
  for _, L in ipairs(d.cfg.lanes) do
    want[L] = true
    if not n.l[L] then
      n.l[L] = C.new(d.start and d.start[L] or REST[L])
      if d.seen[L] then n.l[L].virtual = nil end
    end
  end
  for L in pairs(n.l) do if not want[L] then n.l[L] = nil end end
end
-- lanes taken to another take: extra CCs go by their number, not by the lane they were in
function M.recast(l, from, to)
  local o = { l[1], l[2], l[3] }
  for L = 5, 8 do
    local cc = M.cc(from, L)
    local at = cc and M.lane_of(to, cc)
    if at then o[at] = l[L] end
  end
  return o
end

-- notes ↔ text: what was copied lives outside the script and survives closing it
-- one thing per line: the settings first, N = a note, L = one of its curves
function M.pack(list, cfg)
  local s = { table.concat({ "cfg", cfg.press, cfg.tcc, cfg.x[1] or -1, cfg.x[2] or -1, cfg.x[3] or -1, cfg.x[4] or -1 }, " ") }
  for _, n in ipairs(list) do
    s[#s + 1] = table.concat({ "N", n.on, n.off, n.pitch, n.vel, n.rvel, n.mute and 1 or 0 }, " ")
    for L, l in pairs(n.l) do
      local b = {}
      for i, v in pairs(l.b) do b[#b + 1] = i .. "=" .. v end
      s[#s + 1] = table.concat({ "L", L, l.virtual and 1 or 0, table.concat(l.t, ","), table.concat(l.v, ","), table.concat(l.s, ","), table.concat(b, ",") }, " ")
    end
  end
  return table.concat(s, "\n")
end
function M.unpack(s)
  local list, cfg, n = {}, nil, nil
  local function nums(q) local o = {} for v in q:gmatch("[^,]+") do o[#o + 1] = tonumber(v) end return o end
  for line in s:gmatch("[^\n]+") do
    local w = {}
    for q in (line .. " "):gmatch("(.-) ") do w[#w + 1] = q end
    if w[1] == "cfg" then cfg = M.config({ press = tonumber(w[2]) or w[2], tcc = tonumber(w[3]), x1 = tonumber(w[4]), x2 = tonumber(w[5]), x3 = tonumber(w[6]), x4 = tonumber(w[7]) })
    elseif w[1] == "N" then
      n = { on = tonumber(w[2]), off = tonumber(w[3]), pitch = tonumber(w[4]), vel = tonumber(w[5]), rvel = tonumber(w[6]), mute = w[7] == "1", sel = true, sel0 = true, pre = tonumber(w[2]), ch = -1, l = {} }
      list[#list + 1] = n
    elseif w[1] == "L" then
      local l = { t = nums(w[4]), v = nums(w[5]), s = nums(w[6]), b = {}, virtual = w[3] == "1" or nil }
      l.n = #l.t
      for i, v in w[7]:gmatch("(%d+)=([^,]+)") do l.b[tonumber(i)] = tonumber(v) end
      n.l[tonumber(w[2])] = l
    end
  end
  return list, cfg
end

function M.add(d, list)
  for _, n in ipairs(list) do M.fit(d, n) end
  if d.plain then
    for _, n in ipairs(list) do n.ch, n.shared = d.plain, true end -- plain MIDI keeps its single channel
  elseif #M.assign(d, list) > 0 then
    return false
  end
  for _, n in ipairs(list) do d.notes[#d.notes + 1] = n d.dirty[n] = true end
  return true
end

function M.del(d, set)
  local keep = {}
  for _, n in ipairs(d.notes) do
    if set[n] then
      d.dirty[n] = nil
      if n.i_on then d.gone[n] = true end
    else keep[#keep + 1] = n end
  end
  d.notes = keep
end

return M
