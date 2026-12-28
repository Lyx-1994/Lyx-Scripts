-- Curves: time-ordered points, each one also knows how it travels to the next. Pure maths, no REAPER calls
--
-- lane = { n, t = {ticks from the note start}, v = {value}, s = {shape}, b = {bezier tension, sparse}, virtual }
-- REAPER's own numbers: 0 square 1 linear 2 slow start/end 3 fast start 4 fast end 5 bezier
-- the first point is an inherited value, no event exists for it
--
-- Rule: a lane is never changed once made, every operation returns a new one. Undo and caching rely on that
local M = {}

local floor, abs, min, max, huge = math.floor, math.abs, math.min, math.max, math.huge

M.SQUARE, M.LINEAR, M.SLOW, M.FAST_START, M.FAST_END, M.BEZIER = 0, 1, 2, 3, 4, 5

-- ── shapes ─────────────────────────────────────────────

-- fitted to REAPER's playback, within 1/127
local function bezier(x, b)
  if b < 0 then return 1 - bezier(1 - x, -b) end
  local x1, y1, x2, y2 = .25 + .75 * b, .1 * (1 - b), .75 + .25 * b, .9 * (1 - b)
  local lo, hi = 0, 1
  for _ = 1, 24 do
    local t = (lo + hi) * .5
    local u = 1 - t
    if 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t < x then lo = t else hi = t end
  end
  local t = (lo + hi) * .5
  local u = 1 - t
  return 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t
end

local function ease(s, x, b)
  if s == 1 then return x end
  if x <= 0 then return 0 elseif x >= 1 then return 1 end
  if s == 0 then return 0 end
  if s == 2 then return x * x * (3 - 2 * x) end
  if s == 3 then local u = 1 - x return 1 - u * u * u end
  if s == 4 then return x * x * x end
  return bezier(x, b or 0)
end
M.ease = ease

-- the Curve tool uses REAPER's own shapes: a curve is just two points and its bend stays adjustable
M.SHAPES = { { name = "Linear", s = 1 }, { name = "Slow Start / End", s = 2 }, { name = "Fast Start", s = 3 }, { name = "Fast End", s = 4 } }
-- the tension each shape is close to, bending goes on from there
M.TENSION = { [0] = 0, 0, 0, -.57, .57 }

-- ── basics ─────────────────────────────────────────

function M.new(v) return { n = 1, t = { 0 }, v = { v }, s = { 0 }, b = {}, virtual = true } end

function M.copy(L)
  local n, t, v, s, b = L.n, {}, {}, {}, {}
  table.move(L.t, 1, n, 1, t) table.move(L.v, 1, n, 1, v) table.move(L.s, 1, n, 1, s)
  for k, x in pairs(L.b) do b[k] = x end
  return { n = n, t = t, v = v, s = s, b = b, virtual = L.virtual }
end

-- last i with t[i] <= t, 0 when none
local function find(L, t)
  local T, lo, hi = L.t, 0, L.n
  while lo < hi do
    local m = (lo + hi + 1) // 2
    if T[m] <= t then lo = m else hi = m - 1 end
  end
  return lo
end
M.find = find

local function seg(L, i, t)
  local v0 = L.v[i]
  local s = L.s[i]
  if s == 0 or i >= L.n then return v0 end
  local t0, t1 = L.t[i], L.t[i + 1]
  if t1 <= t0 then return L.v[i + 1] end
  local x = (t - t0) / (t1 - t0)
  return v0 + (L.v[i + 1] - v0) * (s == 1 and x or ease(s, x, L.b[i]))
end

function M.at(L, t)
  local i = find(L, t)
  if i == 0 then return L.v[1] end
  return seg(L, i, t)
end

-- n values from a, every step
function M.sample(L, a, step, n)
  local out, T, N, i = {}, L.t, L.n, max(1, find(L, a))
  for k = 1, n do
    local t = a + (k - 1) * step
    while i < N and T[i + 1] <= t do i = i + 1 end
    out[k] = seg(L, i, t)
  end
  return out
end

-- does it move at all
function M.flat(L)
  local v = L.v[1]
  for i = 2, L.n do if L.v[i] ~= v then return false end end
  return true
end

function M.range(L, a, b)
  local lo = M.at(L, a)
  local hi = lo
  for i = max(1, find(L, a)), L.n do
    if L.t[i] > b then break end
    if L.t[i] >= a then lo, hi = min(lo, L.v[i]), max(hi, L.v[i]) end
  end
  local e = M.at(L, b)
  return min(lo, e), max(hi, e)
end

local function push(L, t, v, s, b)
  local n = L.n
  if n > 0 and t <= L.t[n] then L.b[n] = nil else n = n + 1 L.n = n end
  L.t[n], L.v[n], L.s[n] = t, v, s
  if b then L.b[n] = b end
end
local function empty() return { n = 0, t = {}, v = {}, s = {}, b = {} } end
local function take(D, L, i, j) -- copy a run of points
  for k = i, j do push(D, L.t[k], L.v[k], L.s[k], L.b[k]) end
end
M.empty, M.push = empty, push

-- ── points ─────────────────────────────────────────────

function M.put(L, t, v, s)
  local D, i = empty(), find(L, t)
  take(D, L, 1, i)
  push(D, t, v, s or (i > 0 and L.s[i]) or 1) -- takes the place of a point at the same time
  local at = D.n
  take(D, L, i + 1, L.n)
  D.virtual = L.virtual and t > 0 or nil
  return D, at
end

function M.remove(L, i)
  if L.n <= 1 then return L end
  local D = empty()
  take(D, L, 1, i - 1)
  if i == 1 then push(D, L.t[1], L.v[2], L.s[1], L.b[1]) take(D, L, 3, L.n) return D end
  take(D, L, i + 1, L.n)
  D.virtual = L.virtual
  return D
end

-- move one point, kept between its neighbours
function M.move(L, i, t, v)
  local D = M.copy(L)
  if i > 1 then t = max(t, L.t[i - 1] + 1) else t = L.t[1] D.virtual = nil end
  if i < L.n then t = min(t, L.t[i + 1] - 1) end
  D.t[i], D.v[i] = t, v
  return D
end

function M.reshape(L, i, s, b)
  local D = M.copy(L)
  D.s[i], D.b[i] = s, s == 5 and (b or 0) or nil
  return D
end

-- ── ranges ─────────────────────────────────────────────

-- pin the curve at t so that outside a range nothing moves
local function pin(L, t)
  local i = find(L, t)
  if i == 0 or L.t[i] == t or i == L.n then return L end
  local s = L.s[i]
  if s == 0 then return (M.put(L, t, L.v[i], 0)) end
  if s == 1 then return (M.put(L, t, seg(L, i, t), 1)) end
  -- a bent shape cannot be cut, trade it for short straight lines
  local D, t0, t1 = empty(), L.t[i], L.t[i + 1]
  take(D, L, 1, i - 1)
  local k = max(4, min(32, floor((t1 - t0) / 20)))
  for j = 0, k - 1 do local x = t0 + (t1 - t0) * j / k push(D, floor(x + .5), seg(L, i, x), 1) end
  take(D, L, i + 1, L.n)
  D.virtual = L.virtual
  return (M.put(D, t, M.at(L, t), 1))
end
M.pin = pin

-- replace [a, b] by new points, everything outside stays. join = length of the blend at both ends; with no later points the new value holds
function M.replace(L, a, b, pts, join)
  if pts.n == 0 then return L end
  join = join or 0
  local D, last = empty(), L.t[L.n]
  if a > 0 then
    local same = abs(M.at(L, a) - pts.v[1]) < 1e-6
    local a0 = same and a or max(0, a - max(join, 1))
    local A = pin(L, a0)
    local i = find(A, a0)
    take(D, A, 1, i)
    if A.t[i] < a0 then push(D, a0, A.v[i], 1) end
    D.s[D.n], D.b[D.n] = (join > 0 or same) and 1 or 0, nil
    D.virtual = L.virtual
  end
  take(D, pts, 1, pts.n)
  if last > b then
    local same = abs(M.at(L, b) - pts.v[pts.n]) < 1e-6
    local b1 = same and b or b + max(join, 1)
    D.s[D.n], D.b[D.n] = (join > 0 or same) and 1 or 0, nil
    if b1 < last then
      local B = pin(L, b1)
      local j = find(B, b1)
      push(D, b1, B.v[j], B.s[j], B.b[j])
      take(D, B, j + 1, B.n)
    else
      push(D, last, L.v[L.n], 0)
    end
  end
  D.s[D.n], D.b[D.n] = 0, nil
  return D
end

-- change values point by point: f(v, t) -> value. edge = soft borders inside the range, at least one tick so that nothing outside moves
function M.map(L, a, b, f, edge)
  local open_a, open_b = a <= 0, b >= L.t[L.n]
  if open_a and open_b then
    local D = M.copy(L)
    for i = 1, D.n do D.v[i] = f(L.v[i], L.t[i]) end
    D.virtual = nil
    return D
  end
  if open_b then b = max(a + 2, L.t[L.n]) end
  a = max(0, a)
  edge = floor(max(1, min(edge or 1, (b - a) / 2)))
  if not open_a then L = pin(pin(L, a), a + edge) end
  if not open_b then L = pin(pin(L, b - edge), b) end
  local D = M.copy(L)
  for i = 1, D.n do
    local t = L.t[i]
    if t >= a and t <= b then
      local w = 1
      if not open_a then w = min(w, (t - a) / edge) end
      if not open_b then w = min(w, (b - t) / edge) end
      if w > 0 then
        w = w < 1 and w * w * (3 - 2 * w) or 1
        D.v[i] = L.v[i] + w * (f(L.v[i], t) - L.v[i])
        if t == 0 then D.virtual = nil end
      end
      -- a held value needs a slope to fade
      if D.s[i] == 0 and i < D.n and ((not open_a and t < a + edge) or (not open_b and t >= b - edge and t < b)) then D.s[i] = 1 end
    end
  end
  return D
end

-- drop the points inside [a, b], a straight line bridges the hole
function M.clear(L, a, b)
  if a <= 0 and b >= L.t[L.n] then return nil end
  local va, vb = M.at(L, max(0, a)), M.at(L, b)
  if a <= 0 then va = vb end
  local P = empty()
  push(P, max(0, a), va, 1)
  if b >= L.t[L.n] then P.s[1] = 0 else push(P, b, vb, 1) end
  return M.replace(L, max(0, a), b, P, 0)
end

-- stretch with the note; what rings after the note only shifts
function M.stretch(L, len0, len1)
  if len0 == len1 or len0 <= 0 then return L end
  local D, k = empty(), len1 / len0
  for i = 1, L.n do
    local t = L.t[i]
    t = t <= len0 and floor(t * k + .5) or t + len1 - len0
    push(D, t, L.v[i], L.s[i], L.b[i])
  end
  D.virtual = L.virtual
  return D
end

-- move the end only: longer adds no points, shorter cuts; what rings after the note travels with its end
function M.trim(L, len0, len1)
  if len0 == len1 then return L end
  local D = empty()
  local keep = len1 < len0 and M.slice(L, 0, len1) or L
  for i = 1, keep.n do if keep.t[i] <= len0 then push(D, keep.t[i], keep.v[i], keep.s[i], keep.b[i]) end end
  D.s[D.n], D.b[D.n] = 0, nil
  take(D, M.shift(L, len1 - len0), find(L, len0) + 1, L.n)
  D.virtual = L.virtual
  return D
end

-- open a gap of add ticks at x that holds the value the curve has there; earlier points stay, later ones move back
function M.insert(L, x, add)
  local D, i = empty(), find(L, x)
  if L.s[i] ~= 0 then L = pin(L, x) i = find(L, x) end
  take(D, L, 1, i)
  if L.s[i] ~= 0 and i < L.n then
    D.s[D.n], D.b[D.n] = 0, nil
    push(D, x + add, L.v[i], L.s[i], L.b[i])
  end
  take(D, M.shift(L, add), i + 1, L.n)
  D.s[D.n], D.b[D.n] = 0, nil
  D.virtual = L.virtual
  return D
end

-- move the points inside [a, b] together by dt, values through f(v). Old points under their new place give way, all others stay
function M.carry(L, a, b, dt, f)
  local i, j = find(L, a - 1e-6) + 1, find(L, b)
  if j < i then return L end
  local D, lo, hi = empty(), L.t[i] + dt, L.t[j] + dt
  local function shape(k) return k == L.n and k > 1 and L.s[k - 1] or L.s[k] end -- the last point may not stay the last
  local function rest(before)
    for k = 1, L.n do
      if (k < i or k > j) and (before and L.t[k] < lo or not before and L.t[k] > hi) then push(D, L.t[k], L.v[k], shape(k), L.b[k]) end
    end
  end
  rest(true)
  if D.n == 0 and lo > 0 then push(D, 0, f(L.v[i]), 0) end
  for k = i, j do push(D, L.t[k] + dt, f(L.v[k]), shape(k), L.b[k]) end
  rest(false)
  D.s[D.n], D.b[D.n] = 0, nil
  D.virtual = i > 1 and lo > 0 and L.virtual or nil
  return D
end

-- a dense curve: the stretch is cut and pasted dt later, the hole gets a straight line, the seams blend over join
function M.transplant(L, a, b, dt, f, join)
  local X = M.map(L, a, b, f, join)
  if dt == 0 then return X end
  return M.replace(M.clear(L, a, b) or L, a + dt, b + dt, M.shift(M.slice(X, a, b), a + dt), join)
end

-- the part [a, b] as a lane of its own, both ends valued where the curve really was
function M.slice(L, a, b)
  local D, i, j = empty(), find(L, a), find(L, b)
  if i == 0 then push(D, 0, L.v[1], 0) end
  for k = max(1, i), j do
    local s, t0, t1 = L.s[k], L.t[k], L.t[k + 1]
    local x0, x1 = max(a, t0), t1 and min(b, t1) or b
    if s < 2 or not t1 or (x0 == t0 and x1 == t1) then push(D, x0 - a, seg(L, k, x0), s, L.b[k])
    else for q = 0, 11 do push(D, floor(x0 + (x1 - x0) * q / 12 + .5) - a, seg(L, k, floor(x0 + (x1 - x0) * q / 12 + .5)), 1) end end
  end
  if j > 0 and j < L.n and L.t[j] < b and L.s[j] ~= 0 then push(D, b - a, seg(L, j, b), 0) end
  if a <= 0 then D.virtual = L.virtual end
  return D
end

function M.shift(L, dt)
  local D = M.copy(L)
  for i = 1, D.n do D.t[i] = L.t[i] + dt end
  return D
end

-- ── cleaning ───────────────────────────────────────────

-- drop points a straight line already covers within tol
function M.thin_idx(t, v, n, tol)
  local keep, stack, sp = { [1] = true, [n] = true }, { 1, n }, 2
  while sp > 0 do
    local j, i = stack[sp], stack[sp - 1]
    sp = sp - 2
    if j - i > 1 then
      local t0, v0 = t[i], v[i]
      local k = (v[j] - v0) / (t[j] - t0)
      local far, at = tol, nil
      for m = i + 1, j - 1 do
        local e = v0 + k * (t[m] - t0) - v[m]
        if e < 0 then e = -e end
        if e > far then far, at = e, m end
      end
      if at then
        keep[at] = true
        stack[sp + 1], stack[sp + 2], stack[sp + 3], stack[sp + 4] = i, at, at, j
        sp = sp + 4
      end
    end
  end
  return keep
end

local function from_samples(x, step, n, tol, t_last)
  local t = {}
  for i = 1, n do t[i] = floor((i - 1) * step + .5) end
  if t_last then t[n] = t_last end
  local keep, D = M.thin_idx(t, x, n, tol), empty()
  for i = 1, n do if keep[i] then push(D, t[i], x[i], 1) end end
  D.s[D.n] = 0
  return D
end
M.from_samples = from_samples

function M.thin(L, tol)
  if L.n < 3 then return L end
  local keep, D = M.thin_idx(L.t, L.v, L.n, tol), empty()
  for i = 1, L.n do
    if keep[i] then push(D, L.t[i], L.v[i], 1) end
  end
  D.s[D.n] = 0
  D.virtual = L.virtual
  return D.n < L.n and D or L
end

-- ── smoothing, centre / drift / vibrato ──────────

-- three moving averages are close to a gaussian; both ends continue point-mirrored, so the edges keep their slope
function M.smooth(x, n, r)
  r = min(floor(r + .5), n - 2)
  if r < 1 then return x end
  for _ = 1, 3 do
    local function g(i)
      if i < 1 then return 2 * x[1] - x[2 - i] elseif i > n then return 2 * x[n] - x[2 * n - i] end
      return x[i]
    end
    local y, sum = {}, 0
    for i = 1 - r, 1 + r do sum = sum + g(i) end
    local w = 2 * r + 1
    for i = 1, n do
      y[i] = sum / w
      sum = sum + g(i + 1 + r) - g(i - r)
    end
    x = y
  end
  return x
end

-- pitch centre: from the median to the mean close to it, over whole vibrato cycles only (first to last crossing in the same direction),
-- so scoops and slides at either end stay out of it
function M.centre(x, n)
  local s = table.move(x, 1, n, 1, {})
  table.sort(s)
  local m = s[(n + 1) // 2]
  for _ = 1, 3 do
    local a, b, from, to = {}, {}, 1, n
    for i = 2, n do
      local p, q = x[i - 1] - m, x[i] - m
      if p * q <= 0 and p ~= q then local d = q > p and 1 or 2 a[d], b[d] = a[d] or i, i end
    end
    local best = n * .4
    for d = 1, 2 do if a[d] and b[d] - a[d] > best then best, from, to = b[d] - a[d], a[d], b[d] - 1 end end
    local sum, k = 0, 0
    for i = from, to do if abs(x[i] - m) <= .5 then sum, k = sum + x[i], k + 1 end end
    if k > 0 then m = sum / k end
  end
  return m
end

-- about 5 ms a step, wider for very long notes
function M.grid(len, tps)
  len = max(1, len)
  local step = max(tps * .005, len / 4000, 1)
  local n = max(2, floor(len / step + .5) + 1)
  return len / (n - 1), n
end

-- find where the pitch rests; whatever lies between is a slide
local function rests(x, n, step, tps)
  local y = M.smooth(x, n, .02 * tps / step)
  local hold = max(3, floor(.07 * tps / step)) -- a stop shorter than 70 ms does not count
  local segs, i = {}, 1
  while i <= n do
    local lo, hi, j = y[i], y[i], i
    while j < n do
      local l, h = min(lo, y[j + 1]), max(hi, y[j + 1])
      if h - l > .9 then break end
      lo, hi, j = l, h, j + 1
    end
    -- first and last third far apart: this is a slide passing by
    local sum, a, b, third = 0, 0, 0, max(1, (j - i + 1) // 3)
    for k = i, j do sum = sum + y[k] end
    for k = 0, third - 1 do a, b = a + y[i + k], b + y[j - k] end
    if j - i + 1 >= hold and abs(a - b) / third < .35 then
      local c, last = sum / (j - i + 1), segs[#segs]
      if last and abs(last.c - c) < .6 then last.j = j else segs[#segs + 1] = { i = i, j = j, c = c } end
      i = j + 1
    else
      i = i + max(1, (j - i) // 2)
    end
  end
  if #segs == 0 then return { { i = 1, j = n, c = M.centre(x, n) } } end
  -- trim both ends to where the pitch first meets the centre, the slide stays out
  for _, s in ipairs(segs) do
    s.c = M.centre(table.move(x, s.i, s.j, 1, {}), s.j - s.i + 1)
    while s.i < s.j and abs(y[s.i] - s.c) > .08 do s.i = s.i + 1 end
    while s.j > s.i and abs(y[s.j] - s.c) > .08 do s.j = s.j - 1 end
  end
  return segs
end

-- the split: x as played, lp without vibrato, drift = distance from the centre. Slides belong to neither. Remembered on the lane
function M.parts(L, len, tps)
  local q = L.parts
  if q and q.len == len and q.tps == tps then return q end
  local full = max(len, L.t[L.n])
  local step, n = M.grid(full, tps)
  local x = M.sample(L, 0, step, n)
  local segs = rests(x, n, step, tps)
  local lp, drift = table.move(x, 1, n, 1, {}), {}
  for i = 1, n do drift[i] = 0 end
  -- every rest is averaged on its own, its ends stay pinned so it still meets the slides
  for _, s in ipairs(segs) do
    local m = s.j - s.i + 1
    table.move(M.smooth(table.move(x, s.i, s.j, 1, {}), m, .11 * tps / step), 1, m, s.i, lp)
  end
  local function ramp(i, j, a, b) for k = i, j do drift[k] = a + (b - a) * (k - i + 1) / (j - i + 2) end end
  for k, s in ipairs(segs) do
    for i = s.i, s.j do drift[i] = lp[i] - s.c end
    if k == 1 then ramp(1, s.i - 1, 0, drift[s.i]) else ramp(segs[k - 1].j + 1, s.i - 1, drift[segs[k - 1].j], drift[s.i]) end
  end
  ramp(segs[#segs].j + 1, n, drift[segs[#segs].j], 0)
  q = { x = x, lp = lp, drift = drift, segs = segs, step = step, n = n, len = len, tps = tps, full = full }
  L.parts = q
  return q
end

M.BEND_TOL = .008  -- semitones
M.CC_TOL = .6

-- the pitch chain: centre, drift and vibrato on their own, smoothing last
function M.pitch_chain(L, len, tps, p)
  if p.drift == 1 and p.vib == 1 and p.smooth == 0 then
    if p.centre == 0 then return L end
    return M.map(L, 0, huge, function(v) return v + p.centre end)
  end
  local q, y = M.parts(L, len, tps), {}
  local x, lp, dr, kd, kv, c = q.x, q.lp, q.drift, p.drift - 1, p.vib - 1, p.centre
  for i = 1, q.n do y[i] = x[i] + dr[i] * kd + (x[i] - lp[i]) * kv + c end
  if p.smooth > 0 then y = M.smooth(y, q.n, p.smooth * .001 * tps / q.step) end
  return from_samples(y, q.step, q.n, M.BEND_TOL, q.full)
end

-- the middle of every slide between two rests
function M.plateaus(L, len, tps)
  local q, cuts = M.parts(L, len, tps), {}
  for k = 2, #q.segs do cuts[k - 1] = floor(((q.segs[k - 1].j + q.segs[k].i) / 2 - 1) * q.step + .5) end
  return cuts
end

-- pressure / CC74: smoothing → feel curve → level → offset
function M.level_chain(L, len, tps, p)
  local g = p.gamma
  local function f(v)
    v = max(0, min(127, v))
    if g ~= 1 then v = 127 * (v / 127) ^ g end
    return max(0, min(127, v * p.level + p.offset))
  end
  if p.smooth == 0 and g == 1 then
    if p.level == 1 and p.offset == 0 then return L end
    return M.map(L, 0, huge, f)
  end
  local full = max(len, L.t[L.n])
  local step, n = M.grid(full, tps)
  local x = M.sample(L, 0, step, n)
  if p.smooth > 0 then x = M.smooth(x, n, p.smooth * .001 * tps / step) end
  for i = 1, n do x[i] = f(x[i]) end
  return from_samples(x, step, n, M.CC_TOL, full)
end

-- smoothing brush: strongest in its middle
function M.brush_smooth(L, len, tps, t0, r, amount, tol)
  local full = max(len, L.t[L.n])
  local a, b = max(0, floor(t0 - r)), min(full, floor(t0 + r))
  if b - a < 4 then return L end
  local step, n = M.grid(b - a, tps)
  local x = M.sample(L, a, step, n)
  local y = M.smooth(x, n, max(1, r * .35 / step))
  local P = empty()
  for i = 1, n do
    local t = a + (i - 1) * step
    local k = 1 - abs(t - t0) / r
    k = max(0, k) k = k * k * (3 - 2 * k)
    x[i] = x[i] + (y[i] - x[i]) * k * amount
    push(P, floor(t + .5), x[i], 1)
  end
  P = M.thin(P, tol)
  local D = M.replace(L, a, b, P, 0)
  if a <= 0 then D.virtual = nil end
  return D
end

-- elastic pull: the points around follow smoothly, none are added
function M.pull(L, t0, r, dv, lo, hi)
  local D = M.copy(L)
  for k = 1, D.n do
    local d = abs(D.t[k] - t0) / r
    if d < 1 then
      local w = 1 - d * d * (3 - 2 * d)
      D.v[k] = max(lo, min(hi, D.v[k] + dv * w))
      if k == 1 then D.virtual = nil end
    end
  end
  return D
end

-- ── modulation ─────────────────────────────────────────

M.WAVES = {
  { id = "sine",   name = "Sine",     f = function(p) return math.sin(p * 2 * math.pi) end },
  { id = "tri",    name = "Triangle", f = function(p) p = (p + .25) % 1 return p < .5 and p * 4 - 1 or 3 - p * 4 end },
  { id = "saw",    name = "Saw",      f = function(p) return 2 * (p % 1) - 1 end },
  { id = "square", name = "Square",   f = function(p) return p % 1 < .5 and 1 or -1 end },
}

-- p: wave, rate (Hz), ramp (speed at the end, 1 = steady), depth, rise / fall (share of the range), human 0..1, seed
function M.lfo(L, len, tps, a, b, p, lo, hi, tol)
  a, b = max(0, a), min(b, max(len, L.t[L.n]))
  if b - a < 2 or p.depth == 0 then return L end
  local step, n = M.grid(b - a, tps)
  local x, dt = M.sample(L, a, step, n), step / tps
  local wave = M.WAVES[p.wave].f
  local ph, seed = 0, p.seed or 1
  -- own random numbers, nobody else's sequence is touched
  local function rnd() seed = (seed * 16807) % 2147483647 return seed / 2147483647 * 2 - 1 end
  local r0, r1, a0, a1, left = 0, rnd(), 0, rnd(), 0
  for i = 1, n do
    local u = (i - 1) / (n - 1)
    local env = 1
    if p.rise > 0 and u < p.rise then env = u / p.rise env = env * env * (3 - 2 * env) end
    if p.fall > 0 and u > 1 - p.fall then local e = (1 - u) / p.fall env = env * e * e * (3 - 2 * e) end
    local rate, amp = p.rate * (1 + (p.ramp - 1) * u), 1
    if p.human > 0 then
      if left <= 0 then r0, r1, a0, a1, left = r1, rnd(), a1, rnd(), 1 end
      local w = 1 - left w = w * w * (3 - 2 * w)
      rate = rate * (1 + .25 * p.human * (r0 + (r1 - r0) * w))
      amp = 1 + .45 * p.human * (a0 + (a1 - a0) * w)
      left = left - rate * dt * .7
    end
    x[i] = max(lo, min(hi, x[i] + p.depth * env * amp * wave(ph)))
    ph = ph + rate * dt
  end
  local P = from_samples(x, step, n, tol)
  P.t[P.n] = floor(b - a + .5)
  P = M.shift(P, floor(a + .5))
  if a <= 0 and b >= L.t[L.n] then return P end
  return M.replace(L, floor(a + .5), floor(b + .5), P, 0)
end

return M
