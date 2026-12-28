-- Musical operations on the model: tuning, split, heal, re-centre, quantize, single-channel export. No REAPER calls
local C, M = require("curve"), require("model")
local O = {}

local floor, max, min, abs = math.floor, math.max, math.min, math.abs

-- ── scales and tunings ───────────────────────────

O.NAMES = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }

O.SCALES = {
  { name = "Chromatic", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 },
  { name = "Major", 0, 2, 4, 5, 7, 9, 11 },
  { name = "Minor", 0, 2, 3, 5, 7, 8, 10 },
  { name = "Harmonic Minor", 0, 2, 3, 5, 7, 8, 11 },
  { name = "Melodic Minor", 0, 2, 3, 5, 7, 9, 11 },
  { name = "Dorian", 0, 2, 3, 5, 7, 9, 10 },
  { name = "Phrygian", 0, 1, 3, 5, 7, 8, 10 },
  { name = "Lydian", 0, 2, 4, 6, 7, 9, 11 },
  { name = "Mixolydian", 0, 2, 4, 5, 7, 9, 10 },
  { name = "Major Pentatonic", 0, 2, 4, 7, 9 },
  { name = "Minor Pentatonic", 0, 3, 5, 7, 10 },
  { name = "Blues", 0, 3, 5, 6, 7, 10 },
  { name = "Whole Tone", 0, 2, 4, 6, 8, 10 },
}

-- cents away from equal temperament, from the key note. Values from the original MPElodyne
O.TUNINGS = {
  { name = "12-TET", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
  { name = "Pythagorean", 0, 13.685, 3.910, -5.865, 7.820, -1.955, 11.730, 1.955, 15.640, 5.865, -3.910, 9.775 },
  { name = "5-limit Just", 0, 11.731, 3.910, 15.641, -13.686, -1.955, -9.776, 1.955, 13.686, -15.641, 17.596, -11.731 },
  { name = "1/4-comma Meantone", 0, -24.0, -6.8, 10.3, -13.7, 3.4, -20.5, -3.4, -27.4, -10.3, 6.8, -17.1 },
  { name = "Maqam Rast (24-EDO)", 0, 0, 0, 0, -50, 0, 0, 0, 0, 0, 0, -50 },
  { name = "Maqam Bayati (24-EDO)", 0, 0, -50, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
}

-- the pitches of one octave one may land on
function O.tuning(key, scale, tuning)
  local s, off = O.SCALES[scale], O.TUNINGS[tuning]
  local t = { key = key, plain = tuning == 1, chromatic = scale == 1 }
  for _, deg in ipairs(s) do
    t[#t + 1] = (key + deg) % 12 + off[deg + 1] / 100
    t[(key + deg) % 12 .. ""] = true
  end
  table.sort(t)
  return t
end
function O.in_scale(t, pitch) return t[pitch % 12 .. ""] end

function O.nearest(t, p)
  local best, d = p, math.huge
  local oct = floor(p / 12) * 12
  for o = oct - 12, oct + 12, 12 do
    for i = 1, #t do
      local e = abs(o + t[i] - p)
      if e < d then best, d = o + t[i], e end
    end
  end
  return best
end

function O.name(p)
  p = floor(p + .5)
  return O.NAMES[p % 12 + 1] .. (p // 12 - 1)
end
-- note name and cents off
function O.cents(p)
  local n = floor(p + .5)
  return O.name(n), floor((p - n) * 100 + .5)
end

-- ── measuring ──────────────────────────────────────────

-- where a note (or a part of it) really sits; remembered on the lane
function O.centre(n, tps, a, b)
  local l, len = n.l[1], n.off - n.on
  a, b = a or 0, b or len
  local k = a .. ":" .. b
  l.mid = l.mid or {}
  if not l.mid[k] then
    if l.n == 1 then l.mid[k] = l.v[1]
    else
      local step, c = C.grid(b - a, tps)
      c = min(c, 400)
      step = (b - a) / (c - 1)
      l.mid[k] = C.centre(C.sample(l, a, step, c), c)
    end
  end
  return n.pitch + l.mid[k]
end

-- ── actions ────────────────────────────────────────────
-- all of these expect M.touch to have run

-- pull centres onto the scale
function O.snap_centre(n, tps, scale, strength)
  local c = O.centre(n, tps)
  local d = (O.nearest(scale, c) - c) * (strength or 1)
  n.l[1] = C.map(n.l[1], 0, math.huge, function(v) return v + d end)
end

-- every segment of a gliding note on its own
function O.snap_segments(n, tps, scale, cuts, strength)
  local len, edges = n.off - n.on, { 0 }
  for _, c in ipairs(cuts) do edges[#edges + 1] = c end
  edges[#edges + 1] = len
  local d = {}
  for i = 1, #edges - 1 do
    local c = O.centre(n, tps, edges[i], edges[i + 1])
    d[i] = (O.nearest(scale, c) - c) * (strength or 1)
  end
  -- cross-fade the correction around each cut
  local ramp = .04 * tps
  local l = n.l[1]
  for i = 2, #edges - 1 do l = C.pin(C.pin(l, max(0, floor(edges[i] - ramp))), min(len, floor(edges[i] + ramp))) end
  n.l[1] = C.map(l, 0, math.huge, function(v, t)
    local i = 1
    while i < #d and t >= edges[i + 1] do i = i + 1 end
    local x = d[i]
    if i < #d and t > edges[i + 1] - ramp then x = x + (d[i + 1] - x) * .5 * (1 - (edges[i + 1] - t) / ramp)
    elseif i > 1 and t < edges[i] + ramp then x = x + (d[i - 1] - x) * .5 * (1 - (t - edges[i]) / ramp) end
    return v + x
  end)
end

-- number the note after what is heard, the bend keeps only the rest
function O.recentre(d, n, tps)
  local k = floor(O.centre(n, tps) + .5) - n.pitch
  if k == 0 then return false end
  local p = max(0, min(127, n.pitch + k))
  k = p - n.pitch
  n.pitch = p
  n.l[1] = C.map(n.l[1], 0, math.huge, function(v) return v - k end)
  return k ~= 0
end

function O.lanes(l) local o = {} for L, q in pairs(l) do o[L] = q end return o end
local function clone(n)
  local o = {}
  for k, v in pairs(n) do o[k] = v end
  o.l = O.lanes(n.l)
  o.i_on, o.i_off, o.ev, o.evp, o.shared, o.segs = nil, nil, nil, nil, nil, nil
  o.pre, o.sel0 = o.on, o.sel
  return o
end
O.clone = clone

-- cut a note at the given times, segment marks stay with their part. Later parts get channels of their own, so no part cuts another one off
function O.split(d, n, cuts)
  local parts, edges, len = {}, { 0 }, n.off - n.on
  for _, c in ipairs(cuts) do if c > edges[#edges] and c < len then edges[#edges + 1] = floor(c) end end
  if #edges == 1 then return parts end
  edges[#edges + 1] = len
  local l, on, marks = O.lanes(n.l), n.on, n.segs or {}
  local function own(a, b)
    local s = {}
    for _, c in ipairs(marks) do if c > a + 4 and c < b - 4 then s[#s + 1] = c - a end end
    return #s > 0 and s or nil
  end
  for i = 2, #edges - 1 do
    local p = clone(n)
    p.on, p.off = on + edges[i], on + edges[i + 1]
    for L, q in pairs(l) do p.l[L] = C.slice(q, edges[i], i == #edges - 1 and math.huge or edges[i + 1]) p.l[L].virtual = nil end
    p.segs = own(edges[i], edges[i + 1])
    parts[#parts + 1] = p
  end
  n.off, n.segs = on + edges[2], own(0, edges[2])
  for L, q in pairs(l) do n.l[L] = C.slice(q, 0, edges[2]) end
  d.dirty[n] = true
  if n.shared then
    for _, p in ipairs(parts) do p.ch, p.shared = n.ch, true d.notes[#d.notes + 1] = p d.dirty[p] = true end
  else M.add(d, parts) end
  return parts
end

-- attack and release: where the pressure rushes up or lets go within 0.3 s of an edge (a real keyboard is at 0 before the note ends).
-- Returns the time where the steady part begins or ends, the edge itself when there is no such ramp
function O.steady(n, tps, front)
  local l, len, k = n.l[2], n.off - n.on, 30
  local edge, w = front and 0 or len, min(len / 2, tps * .3)
  if l.n < 2 then return edge end
  local x, top = C.sample(l, front and 0 or len - w, w / k, k + 1), 0
  local function at(i) return x[front and i + 1 or k + 1 - i] end -- i counts inwards from the edge
  for i = 0, k do top = max(top, at(i)) end
  if at(0) >= top * .75 then return edge end
  for i = 1, k do if at(i) >= top * .9 then return floor(edge + (front and i or -i) * w / k + .5) end end
  return edge
end

-- a vibrato is held on its middle, not on whatever peak x hits: the crossing closest to x within 0.4 s. Without a vibrato it is x itself
local function level(l, x, tps, front)
  local k, step = 40, tps * .01
  local a = max(0, front and x or x - k * step)
  local s, mid, hits = C.sample(l, a, step, k + 1), 0, {}
  for i = 1, k + 1 do mid = mid + s[i] / (k + 1) end
  for i = 1, k do if (s[i] - mid) * (s[i + 1] - mid) < 0 then hits[#hits + 1] = floor(a + (i - 1 + (mid - s[i]) / (s[i + 1] - s[i])) * step + .5) end end
  return #hits > 2 and hits[front and 1 or #hits] or x
end

-- longer by add ticks at one end: attack and release travel with the new edge, what lies between goes on with the value it had. The caller moves on / off
function O.lengthen(n, tps, add, front)
  local x = O.steady(n, tps, front)
  for L, l in pairs(n.l) do n.l[L] = C.insert(l, L == 1 and level(n.l[1], x, tps, front) or x, add) end
end

-- overlapping for more than 70 % of the shorter one = a chord
local function chord(a, b) return min(a.off, b.off) - max(a.on, b.on) > .7 * min(a.off - a.on, b.off - b.on) end

-- strings notes into lines. Notes of a chord never join each other; from chord to chord the voices keep their order and take the shortest way
function O.lines(list)
  table.sort(list, M.by_time)
  local lines, i, SKIP = {}, 1, 1e4
  local function low(a, b) return a.pitch < b.pitch end
  while i <= #list do
    local group = {}
    local function fits(n) for _, q in ipairs(group) do if not chord(q, n) then return false end end return true end
    while list[i] and fits(list[i]) do group[#group + 1] = list[i] i = i + 1 end
    table.sort(group, low)
    table.sort(lines, function(a, b) return low(a[#a], b[#b]) end)
    local c = {} -- the least movement for the first a lines and b notes
    for a = 0, #lines do
      c[a] = { [0] = 0 }
      for b = 1, #group do
        c[a][b] = c[a][b - 1] + SKIP
        if a > 0 then
          local p, q = lines[a][#lines[a]], group[b]
          c[a][b] = min(c[a][b], c[a - 1][b], chord(p, q) and math.huge or c[a - 1][b - 1] + abs(p.pitch - q.pitch))
        end
      end
    end
    local a, b, new = #lines, #group, {}
    while b > 0 do
      if a > 0 and c[a][b] == c[a - 1][b] then a = a - 1
      elseif c[a][b] == c[a][b - 1] + SKIP then new[#new + 1] = { group[b] } b = b - 1
      else table.insert(lines[a], group[b]) a, b = a - 1, b - 1 end
    end
    for _, q in ipairs(new) do lines[#lines + 1] = q end
  end
  return lines
end

-- one line becomes one note, each part keeps its data. Every border is a gradual change: across a gap it slides all the way, an overlap is the average of both,
-- handing over slowly. The release before and the attack after stay out, so the sound does not drop in between
function O.heal(d, line, tps)
  local a, gone, edge, least = line[1], {}, 0, floor(tps * .06)
  local l, stop = O.lanes(a.l), a.off
  for i = 2, #line do
    local p, b = line[i - 1], line[i]
    local up, down = p.on + O.steady(p, tps), b.on + O.steady(b, tps, true) -- the steady parts end and begin here
    local x0, x1 = min(b.on, up), max(p.off, down)
    if x1 - x0 < least then x0 = (x0 + x1 - least) // 2 x1 = x0 + least end
    x0 = max(x0, edge, p.on + 1)
    x1 = max(x0 + 1, min(x1, b.off - 1))
    up, down = max(up, x0), min(down, x1)
    local still = up == x0 and down == x1 -- both sides hold still: two points are enough
    local k = still and 1 or max(4, min(400, (x1 - x0) // max(1, tps * .01)))
    for L, A in pairs(l) do
      local B, dv, P = b.l[L], L == 1 and b.pitch - a.pitch or 0, C.empty()
      for q = 0, k do
        local w, t = q / k, floor(x0 + (x1 - x0) * q / k + .5)
        local u, v = C.at(A, min(t, up) - a.on), C.at(B, max(t, down) - b.on) + dv
        C.push(P, t - a.on, u + (v - u) * w * w * (3 - 2 * w), still and (u ~= v and C.SLOW or 0) or 1)
      end
      if not still then P = C.thin(P, L == 1 and C.BEND_TOL or C.CC_TOL) end
      local D, rest = C.slice(A, 0, x0 - a.on), C.slice(B, x1 - b.on, math.huge)
      for q = 1, P.n - 1 do C.push(D, P.t[q], P.v[q], P.s[q]) end
      for q = 1, rest.n do C.push(D, rest.t[q] + x1 - a.on, rest.v[q] + dv, rest.s[q], rest.b[q]) end
      l[L] = D
    end
    edge, stop, gone[b] = x1, max(stop, b.off), true
  end
  a.off, a.l, a.rvel = stop, l, line[#line].rvel
  d.dirty[a] = true
  M.del(d, gone)
  return a
end

function O.quantize(n, q, strength, ends)
  local len = n.off - n.on
  local on = floor(n.on + (q(n.on) - n.on) * strength + .5)
  local off = on + len
  if ends then
    off = max(on + 1, floor(n.off + (q(n.off) - n.off) * strength + .5))
    for L, l in pairs(n.l) do n.l[L] = C.stretch(l, len, off - on) end
  end
  n.on, n.off = max(0, on), off
end

-- flatten the pitch wobble of the first moments onto what follows
function O.clean_onset(n, tps, ms)
  local len = n.off - n.on
  local t = min(floor(ms * .001 * tps), len // 2)
  if t < 2 then return end
  local P = C.empty()
  C.push(P, 0, C.at(n.l[1], t), 0)
  n.l[1] = C.replace(n.l[1], 0, t, P, 0)
end

-- thin all lanes, returns the number of points before and after
function O.thin(n, bend_tol, cc_tol)
  local a, b = 0, 0
  for L, l in pairs(n.l) do
    a = a + l.n
    n.l[L] = C.thin(l, L == 1 and bend_tol or cc_tol)
    b = b + n.l[L].n
  end
  return a, b
end

-- for instruments that know no MPE: all notes on one channel, pressure as one CC, bends of a single line are kept
-- returns a new event stream
function O.single_channel(d, opt)
  local ev, out, cur = d.ev, {}, 0
  local T, S1, S2, pos, buf, N = ev.tick, ev.s1, ev.s2, ev.pos, ev.buf, ev.n
  local pack = string.pack
  local list = {}
  local function put(t, rank, flag, m) list[#list + 1] = { t, rank, #list, flag, m } end
  for i = 1, N - 1 do -- keep everything that is no note and no expression
    local s = S1[i]
    local ty, c = s >> 4, s & 15
    if s >= 0xF0 or not (ty <= 0xA or ty == 0xD or ty == 0xE or (ty == 0xB and S2[i] == d.cfg.tcc)) then
      local m = buf:sub(pos[i] + 9, pos[i + 1] - 1)
      local tension = s == 0xFF and S2[i] == 0x0F and m:sub(3, 7) == "CCBZ "
      if s < 0xF0 then m = string.char(ty << 4 | opt.ch) .. m:sub(2) end
      if not tension then put(T[i], 2, ev.flag[i], m) end
    end
  end
  table.sort(d.notes, M.by_time)
  local step, stop = max(1, floor(opt.tps * .01)), 0
  for _, n in ipairs(d.notes) do
    put(n.on, 3, n.mute and 2 or 0, string.char(0x90 | opt.ch, n.pitch, n.vel))
    put(n.off, 0, n.mute and 2 or 0, string.char(0x80 | opt.ch, n.pitch, n.rvel))
    stop = max(stop, n.off)
  end
  -- the strongest pressure wins while several notes sound
  local grid = {}
  for _, n in ipairs(d.notes) do
    local a = n.on // step
    local x = C.sample(n.l[2], a * step - n.on, step, (n.off - a * step) // step + 1)
    for k = 1, #x do grid[a + k] = max(grid[a + k] or 0, x[k]) end
  end
  local ks = {}
  for k in pairs(grid) do ks[#ks + 1] = k end
  table.sort(ks)
  local i = 1
  while i <= #ks do -- thin one phrase at a time
    local j = i
    while j < #ks and ks[j + 1] == ks[j] + 1 do j = j + 1 end
    local t, v, m = {}, {}, j - i + 1
    for k = 1, m do t[k], v[k] = (ks[i + k - 1] - 1) * step, grid[ks[i + k - 1]] end
    local keep = C.thin_idx(t, v, m, .8)
    for k = 1, m do
      if keep[k] then put(max(0, t[k]), 1, k < m and 16 or 0, string.char(0xB0 | opt.ch, opt.cc, max(0, min(127, floor(v[k] + .5))))) end
    end
    i = j + 1
  end
  -- one bend per channel, so only notes without overlap keep theirs
  for k, n in ipairs(d.notes) do
    local p, x = d.notes[k - 1], d.notes[k + 1]
    if not (p and p.off > n.on or x and x.on < n.off) and not (n.l[1].n == 1 and n.l[1].v[1] == 0) then
      local l = C.thin(n.l[1], .01)
      for q = 1, l.n do
        local at = n.on + l.t[q]
        if not x or at < x.on then
          local r = max(0, min(16383, floor(l.v[q] * 8192 / opt.range + .5) + 8192))
          put(at, 1, q < l.n and l.s[q] << 4 or 0, string.char(0xE0 | opt.ch, r & 127, r >> 7))
        end
      end
    elseif p and p.off <= n.on then put(n.on, 1, 0, string.char(0xE0 | opt.ch, 0, 64)) end
  end
  table.sort(list, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  for k, e in ipairs(list) do out[k] = pack("<i4Bs4", e[1] - cur, e[4], e[5]) cur = e[1] end
  out[#out + 1] = pack("<i4", max(T[N], cur) - cur) .. buf:sub(pos[N] + 4)
  return table.concat(out)
end

return O
