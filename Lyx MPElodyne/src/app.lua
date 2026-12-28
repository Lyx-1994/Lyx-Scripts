-- The hub: preferences, the current take, begin / apply / cancel of an edit, writing back to REAPER
local R = reaper
local C, M, O = require("curve"), require("model"), require("ops")
local A = { tool = "select", lane = 2, sel = {}, rng_at = {}, frame = 0, now = 0 }
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local EXT = "Lyx_MPElodyne"
A.BEND, A.PRESS, A.TIMBRE, A.VEL = 1, 2, 3, 4

-- ── preferences ────────────────────────────────────────

local DEFAULTS = {
  theme = 1, scale = 1, w = 1280, h = 800, hand_over = true,
  insp = true, snap = true, grid = 16, trip = 0, key = 0, gamut = 1, tuning = 1,
  hear = true, follow = true, live = true, colour = "pressure", names = true,
  follow_mouse = false, follow_grid = false, follow_sel = true, tail = "lengthen",
  range = 48, master = 1, press = "chan", tcc = 74, dev = "", x1 = -1, x2 = -1, x3 = -1, x4 = -1, wheel_speed = 1, bend_view = 0,
  lane1 = 96, lane2 = 88, lane3 = 88, lane4 = 66, show1 = false, show2 = true, show3 = true, show4 = true, solo = 0, -- solo = the expanded lane
  curve = 0, brush = 60, brush_grid = true, brush_note = .125, smooth = .5, hum = 0, vel = 96, quantize = 1, cents_up = 5, cents_down = -5, thin_bend = 1.5, thin_cc = 1,
  card_note = true, card_pitch = true, card_press = true, card_timbre = false, card_x1 = false, card_x2 = false, card_x3 = false, card_x4 = false, card_mod = false, card_points = false,
  lfo_wave = 1, lfo_rate = 5.5, lfo_sync = 0, lfo_depth = 25, lfo_rise = .35, lfo_fall = .1, lfo_ramp = 1.1, lfo_human = .25,
  keybed = 49, scope = 10, take_bend = true, take_press = true, take_timbre = true, mono_cc = 1, mono_range = 2,
}
A.prefs = setmetatable({}, { __index = DEFAULTS })
A.DEFAULTS = DEFAULTS
function A.load_prefs()
  for k, v in R.GetExtState(EXT, "prefs"):gmatch("([%w_]+)=([^|]*)") do
    local d = DEFAULTS[k]
    if type(d) == "number" then A.prefs[k] = tonumber(v) elseif type(d) == "boolean" then A.prefs[k] = v == "1" elseif d then A.prefs[k] = v end
  end
  if not C.SHAPES[A.prefs.curve] then A.prefs.curve = DEFAULTS.curve end -- 0 = freehand
end
function A.save_prefs()
  local t = {}
  for k, v in pairs(A.prefs) do t[#t + 1] = k .. "=" .. (type(v) == "boolean" and (v and "1" or "0") or tostring(v)) end
  table.sort(t)
  R.SetExtState(EXT, "prefs", table.concat(t, "|"), true)
end
function A.set(k, v) A.prefs[k] = v A.unsaved = R.time_precise() + 1 end

function A.say(text, warn) A.toast = { text = text, warn = warn, t = R.time_precise() } end

-- ── time ───────────────────────────────────────────────

function A.time(t) return R.MIDI_GetProjTimeFromPPQPos(A.take, t) end
function A.tick(time) return R.MIDI_GetPPQPosFromProjTime(A.take, time) end
-- ticks per second around t
function A.tps(t)
  local a = A.time(t)
  return 480 / max(1e-6, A.time(t + 480) - a)
end
-- ticks ↔ project quarter notes. Always asked from REAPER, point by point: when the item ignores the project tempo, the two run apart as soon as the project changes its tempo
function A.qn(t) return R.MIDI_GetProjQNFromPPQPos(A.take, t) end
function A.from_qn(q) return R.MIDI_GetPPQPosFromProjQN(A.take, q) end
function A.span(t, q) return max(1, A.from_qn(A.qn(t) + q) - t) end -- how many ticks q beats take from t on
function A.read_bar0() A.bar0 = tonumber(select(2, R.get_config_var_string("projmeasoffs"))) or 0 end -- the project's start measure

-- the grid: our own, or shared with the project and changed from either side
A.GRID = { .25, .5, 1, 2, 4, 8, 16, 32, 64, 128 } -- denominators, .5 is two whole notes
local TRIP = { [0] = 1, 2 / 3, 1.5 }
function A.read_grid()
  local p, g = A.prefs, { swing = 0 }
  if p.follow_grid then
    local _, div, mode, amt = R.GetSetProjectGrid(0, false)
    g.qn = div * 4
    if mode == 1 then g.swing = amt end
    if mode == 3 then
      local _, a, b = R.TimeMap_QNToMeasures(0, R.TimeMap2_timeToQN(0, R.GetCursorPosition()))
      g.bar, g.qn = true, b - a
    else for _, d in ipairs(A.GRID) do for k, f in pairs(TRIP) do if abs(div * d / f - 1) < 1e-4 then g.grid, g.trip = d, k end end end end
  else g.grid, g.trip, g.qn = p.grid, p.trip, 4 / p.grid * TRIP[p.trip] end
  A.g = g
end
function A.set_grid(grid, trip)
  grid, trip = grid or A.g.grid or 16, trip or A.g.trip or 0
  if A.prefs.follow_grid then
    local _, _, mode, amt = R.GetSetProjectGrid(0, false)
    R.GetSetProjectGrid(0, true, TRIP[trip] / grid, mode == 3 and 0 or mode, amt)
  else A.set("grid", grid) A.set("trip", trip) end
  A.read_grid()
end
function A.grid_name()
  local g = A.g
  if g.bar then return "Bar" elseif not g.grid then return string.format("%.3g", g.qn / 4) end
  return (g.grid >= 1 and "1/" .. g.grid or string.format("%d/1", 1 / g.grid)) .. ({ [0] = "", "T", "D" })[g.trip]
end
function A.grid_qn() return A.g.qn end -- grid length in quarter notes
function A.bar_at(t) return select(2, R.TimeMap_QNToMeasures(0, A.qn(t) + 1e-9)) end -- start and end of the bar
-- a grid of a bar or more follows REAPER's rule: whole bars (rounded down), counted from the bar of the last tempo or meter marker up to the next one.
-- With a marker inside a bar the start of that bar lies before it and is no line. Returns the line at or before the bar a and the one after it
local function long_lines(a, len, g)
  local function marker(i)
    local ok, time = R.GetTempoTimeSigMarker(0, i)
    if not ok then return math.huge, math.huge end
    local q = R.TimeMap2_timeToQN(0, time)
    return q, select(2, R.TimeMap_QNToMeasures(0, q + 1e-6))
  end
  local i, step = R.FindTempoTimeSigMarker(0, R.TimeMap2_QNToTime(0, a) + 1e-6), max(1, floor(g / len + 1e-6)) * len
  local at, from = 0, 0
  if i >= 0 then at, from = marker(i) end
  local x = from + floor((a - from) / step + 1e-6) * step
  local y, next_at, next_from = x + step, marker(i + 1)
  if next_at < y - 1e-6 then y = next_at - next_from < 1e-3 and next_from or next_from + step end
  if at - from > 1e-3 and x - from < 1e-3 and from > 0 then x = long_lines(from - len, len, g) end
  return x, y
end
-- to the grid, counted from the bar line, so it holds through changes of meter
function A.snap_to(t, down)
  local q, G = A.qn(t), A.g
  local a, b = A.bar_at(t)
  local g = G.bar and b - a or G.qn
  local x, y
  if g > b - a - 1e-6 then x, y = long_lines(a, b - a, g) b = y
  else
    local k = floor((q - a) / g + 1e-6) - 1
    local function line(i) return min(b, a + (i + (i % 2 == 1 and G.swing / 2 or 0)) * g) end
    while line(k + 1) <= q + 1e-6 and line(k + 1) < b do k = k + 1 end
    x, y = line(k), line(k + 1)
  end
  if not down and y - q <= q - x or b - q < 1e-6 then x = y end
  return floor(A.from_qn(x) + .5)
end

-- ── take ────────────────────────────────────────────────────

function A.valid() return A.take and R.ValidatePtr2(0, A.take, "MediaItem_Take*") and R.ValidatePtr2(0, A.item, "MediaItem*") end

local function midi_take(item)
  local t = item and R.GetActiveTake(item)
  return t and R.TakeIsMIDI(t) and t or nil
end

function A.is_mpe(item)
  local take, p = midi_take(item), A.prefs
  local ok, buf = false, nil
  if take then ok, buf = R.MIDI_GetAllEvts(take, "") end
  return ok and M.is_mpe(M.build(M.parse(buf), M.config({ master = 0, press = tonumber(p.press) or p.press, tcc = p.tcc })))
end

-- remembered per take: bend range, zone, pressure source, segments
local function read_ext(take)
  local _, s = R.GetSetMediaItemTakeInfo_String(take, "P_EXT:lyx_mpelodyne", "", false)
  local e = { raw = s, segs = {} }
  local head, segs = s:match("^([^#]*)#?(.*)$")
  for k, v in head:gmatch("(%w+)=([^;]*)") do e[k] = tonumber(v) or v end
  for on, p, list in segs:gmatch("(%d+),(%d+):([%d,]*);") do
    local c = {}
    for x in list:gmatch("%d+") do c[#c + 1] = tonumber(x) end
    e.segs[on .. "," .. p] = c
  end
  return e
end
local function pack_ext()
  local c, t = A.d.cfg, {}
  if A.own_cfg then
    t[1] = string.format("range=%g;master=%d;press=%s;tcc=%d", c.range, c.master and c.master + 1 or 0, c.press, c.tcc)
    for slot = 1, 4 do t[1] = t[1] .. ";x" .. slot .. "=" .. (c.x[slot] or -1) end
    if c.dev and c.dev ~= "" then t[1] = t[1] .. ";dev=" .. c.dev end
  end
  local s = {}
  for _, n in ipairs(A.d.notes) do
    if n.segs and #n.segs > 0 then s[#s + 1] = n.on .. "," .. n.pitch .. ":" .. table.concat(n.segs, ",") .. ";" end
  end
  if #s > 0 then t[2] = "#" .. table.concat(s) end
  return (t[1] or "") .. (t[2] or "")
end

local function hash(take) local _, h = R.MIDI_GetHash(take, false, "") return h end

-- read the take. keep = the same take again, the selection stays
function A.load(keep)
  local take = A.take
  local old, any = {}, #A.sel > 0
  if keep and A.d then for _, n in ipairs(A.d.notes) do if n.i_on then old[n.on .. ":" .. n.ch0 .. ":" .. n.pitch], old[n.on .. ":" .. n.pitch] = n, n end end end
  local ok, buf = R.MIDI_GetAllEvts(take, "")
  if not ok then return false end
  local e = read_ext(take)
  local ppq = floor(R.MIDI_GetPPQPosFromProjQN(take, R.MIDI_GetProjQNFromPPQPos(take, 0) + 1) + .5)
  if ppq < 24 then ppq = 960 end
  local p = A.prefs
  local master = e.master or p.master
  -- an earlier version stored a CC put into the second or third lane as the source of pressure or timbre
  if e.range and not e.x2 then
    if tonumber(e.press) and tostring(e.press) ~= p.press then e.x2, e.press = e.press, nil end
    if e.tcc and e.tcc ~= p.tcc then e.x3, e.tcc = e.tcc, nil end
  end
  local cfg = M.config({ range = e.range or p.range, master = master > 0 and master - 1 or nil, press = e.press or tonumber(p.press) or p.press, tcc = e.tcc or p.tcc, x1 = e.x1 or p.x1, x2 = e.x2 or p.x2, x3 = e.x3 or p.x3, x4 = e.x4 or p.x4 })
  cfg.dev = e.dev or not e.range and p.dev or ""
  local ev = M.parse(buf)
  local d = M.build(ev, cfg, ppq)
  -- nothing chosen yet: use the range the file announces, plain MIDI is usually ±2
  if not e.range then
    local r = d.rpn or (d.plain and d.seen[1] and 2) or nil
    if r and r ~= cfg.range then cfg.range = r d = M.build(ev, cfg, ppq) end
  end
  A.own_cfg = e.range ~= nil
  A.ext = e.raw
  for _, n in ipairs(d.notes) do
    n.segs = e.segs[n.on .. "," .. n.pitch]
    local o = old[n.on .. ":" .. n.ch .. ":" .. n.pitch] or old[n.on .. ":" .. n.pitch]
    if keep == "undo" then -- what an undo brings back stays selected
      if o then n.sel = o.sel elseif any then n.sel = true end
    elseif o and not (A.prefs.follow_sel and A.shared == A.sel_id) then n.sel = o.sel end -- not shared, or not handed over yet: ours stays
  end
  -- new notes start their CCs where this performance usually does
  d.start = {}
  for k = 3, #cfg.lanes do
    local L, count, best = cfg.lanes[k], {}, 0
    for _, n in ipairs(d.notes) do local v = n.l[L].v[1] count[v] = (count[v] or 0) + 1 if count[v] > best then best, d.start[L] = count[v], v end end
  end
  A.d, A.hash = d, hash(take)
  A.edit, A.live_dirty = nil, nil
  -- the CC being edited has left its lane
  if A.lane > 4 and not cfg.x[A.lane - 4] then A.lane = A.lane - 4 end
  if A.rng and A.rng.L > 4 and not cfg.x[A.rng.L - 4] then A.rng = nil end
  A.read_bar0()
  A.limits()
  A.resel()
  return true
end

-- the four places on screen ↔ what is shown there: its own source 1 to 4, or a CC, 5 to 8
function A.lane_in(slot) return A.d.cfg.x[slot] and slot + 4 or slot end
function A.slot(L) return L > 4 and L - 4 or L end
-- put a CC into a lane, nil = back to its own source. Another lane showing that CC gives it up
function A.show(slot, cc)
  local x = A.d.cfg.x
  for s = 1, 4 do if cc and x[s] == cc then x[s] = nil end end
  x[slot] = cc
  if A.rng and A.slot(A.rng.L) == slot then A.rng = nil end
  A.set_config({})
  A.lane = A.lane_in(slot)
end

function A.limits()
  local pos, len = R.GetMediaItemInfo_Value(A.item, "D_POSITION"), R.GetMediaItemInfo_Value(A.item, "D_LENGTH")
  A.a, A.b = A.tick(pos), A.tick(pos + len) -- what the item shows of the take
  A.looped = R.GetMediaItemInfo_Value(A.item, "B_LOOPSRC") == 1 and A.b - A.d.len > 2
  A.track = R.GetMediaItemTrack(A.item)
  A.map_dirty = true -- the bar lines kept by the canvas belong to this take
end

function A.open(take)
  local fresh = take ~= A.take
  if A.edit then A.cancel() end
  A.take, A.item = take, R.GetMediaItemTake_Item(take)
  A.rng, A.hover = nil, nil
  if A.load(not fresh) and fresh then A.want_fit = true end
end

-- edit whatever was picked last, in the arrange view or the MIDI editor
local last_sel, last_ed
function A.follow_selection()
  if A.take and not A.valid() then A.take, A.item, A.d, A.sel, A.rng, A.edit, A.busy = nil, nil, nil, {}, nil, nil, nil last_sel = nil end
  if A.edit or A.busy then return end
  local s = midi_take(R.GetSelectedMediaItem(0, 0))
  local ed = R.MIDIEditor_GetActive()
  local e = ed and R.MIDIEditor_GetTake(ed)
  if e and not R.ValidatePtr2(0, e, "MediaItem_Take*") then e = nil end
  if A.locked and A.take then last_sel, last_ed = s, e return end
  if s and s ~= last_sel then if s ~= A.take then A.open(s) end
  elseif e and e ~= last_ed then if e ~= A.take then A.open(e) end
  elseif not A.take and (s or e) then A.open(s or e) end
  last_sel, last_ed = s or last_sel, e
end

-- once per frame: re-read after a change made elsewhere
function A.watch()
  if not A.valid() then return end
  local n = R.GetProjectStateChangeCount(0)
  if n ~= A.state_n then A.state_n = n A.read_bar0() A.limits() end
  if A.edit or A.busy then return end
  if hash(A.take) ~= A.hash or select(2, R.GetSetMediaItemTakeInfo_String(A.take, "P_EXT:lyx_mpelodyne", "", false)) ~= A.ext then
    local theirs = A.prefs.follow_sel and A.shared == A.sel_id
    A.load(true)
    if theirs then A.shared, A.want_show = A.sel_id, #A.sel > 0 end
  end
end

function A.set_config(t) -- master = false: no master channel
  if not A.d then return end
  local c = A.d.cfg
  for k, v in pairs(t) do c[k] = v or nil end
  A.own_cfg = true
  -- the events stay, only their reading changes
  R.GetSetMediaItemTakeInfo_String(A.take, "P_EXT:lyx_mpelodyne", pack_ext(), true)
  R.Undo_OnStateChange_Item(0, "MPElodyne: MPE settings", A.item)
  A.load(true)
end

-- ── selection ──────────────────────────────────────────

function A.resel()
  local t = {}
  if A.d then for _, n in ipairs(A.d.notes) do if n.sel then t[#t + 1] = n end end end
  A.sel = t
  A.sel_id = (A.sel_id or 0) + 1
end
function A.select(list, add)
  if not add then for _, n in ipairs(A.sel) do n.sel = false end end
  for _, n in ipairs(list) do n.sel = true end
  A.rng = nil
  A.resel()
end
function A.clear_sel() if #A.sel > 0 then A.select({}) end A.rng = nil end

-- selection shared with the MIDI editor: ours goes into the take, theirs comes in through A.watch
function A.share_selection()
  if not A.prefs.follow_sel or A.edit or A.busy or not A.d or A.shared == A.sel_id or not A.valid() then return end
  local ed = R.MIDIEditor_GetActive()
  if not ed or R.MIDIEditor_GetTake(ed) ~= A.take then return end
  for _, n in ipairs(A.d.notes) do
    if n.sel ~= n.sel0 then
      local buf = M.compile(A.d)
      if buf then R.MIDI_SetAllEvts(A.take, buf) A.load(true) end
      break
    end
  end
  A.shared = A.sel_id
end

-- ── editing ────────────────────────────────────────────

local function store(n) return { n.on, n.off, n.pitch, n.vel, n.rvel, n.mute, n.segs, l = O.lanes(n.l) } end
local function back(n, o)
  n.on, n.off, n.pitch, n.vel, n.rvel, n.mute, n.segs = table.unpack(o, 1, 7)
  for L, l in pairs(o.l) do n.l[L] = l end
end

-- gives every note in list expression of its own; plain MIDI that turns into MPE by this needs the wider bend range too
function A.own(list)
  local d, plain = A.d, A.d.plain
  if not M.touch(d, list) then A.say("No free MIDI channel", true) A.load(true) return false end
  if plain and next(d.wipe) then
    if d.cfg.range < 12 and not A.own_cfg then d.cfg.range, A.own_cfg = A.prefs.range, true end
    A.say("Converted to MPE")
  end
  return true
end

-- start changing list. expr = expression is involved, shared channels get separated first. While dragging, A.reset() then recompute, so nothing accumulates
function A.begin(label, list, expr)
  if not A.valid() or #list == 0 then return nil end
  if A.edit then A.finish() end
  local d = A.d
  if expr then if not A.own(list) then return nil end
  else for _, n in ipairs(list) do d.dirty[n] = true end end
  A.rng_at[A.hash] = A.rng
  local e = { label = label, notes = list, orig = {} }
  for _, n in ipairs(list) do e.orig[n] = store(n) end
  A.edit = e
  return e
end
function A.reset() for n, o in pairs(A.edit.orig) do back(n, o) end end
function A.touched() if A.edit then A.edit.changed = true end end -- something moved in this frame

-- while playing the running edit is written ten times a second, one undo point at the end
function A.live()
  local e = A.edit
  if not e or not e.changed or not A.prefs.live or not A.playing or A.now - (e.t or 0) < .1 then return end
  local buf = M.compile(A.d)
  if buf then
    R.MIDI_SetAllEvts(A.take, buf)
    A.hash = hash(A.take)
    e.written = true
  end
  e.t, e.changed = A.now, false
end

function A.finish(label)
  local e = A.edit
  if e then return A.commit(label or e.label) end
end

function A.cancel()
  local e = A.edit
  A.edit = nil
  if e and e.written then R.MIDI_SetAllEvts(A.take, A.d.ev.buf) end
  -- the selection stays
  if e then for n, o in pairs(e.orig) do back(n, o) end end
  A.load(true)
end

function A.commit(label)
  local d, e = A.d, A.edit
  A.edit = nil
  local buf, ext = M.compile(d), pack_ext()
  if not buf then
    A.say("No free MIDI channel", true)
    if e and e.written then R.MIDI_SetAllEvts(A.take, d.ev.buf) end
    A.load(true)
    return false
  end
  local same = buf == d.ev.buf and ext == A.ext
  if not same or (e and e.written) then R.MIDI_SetAllEvts(A.take, buf) end
  if same then A.load(true) return false end
  if ext ~= A.ext then R.GetSetMediaItemTakeInfo_String(A.take, "P_EXT:lyx_mpelodyne", ext, true) end
  -- notes past the item's end make it longer, unless it really loops
  local last = 0
  for n in pairs(d.dirty) do if not d.gone[n] then last = max(last, n.off) end end
  if last > A.b + 1 and not A.looped then
    R.SetMediaItemInfo_Value(A.item, "D_LENGTH", A.time(last) - R.GetMediaItemInfo_Value(A.item, "D_POSITION"))
  end
  R.UpdateItemInProject(A.item)
  R.Undo_OnStateChange_Item(0, "MPElodyne: " .. label, A.item)
  A.load(true)
  A.done = (A.done or 0) + 1
  return true
end

-- an action done in one go
function A.run(label, list, expr, f)
  if #list == 0 or not A.begin(label, list, expr) then return end
  for _, n in ipairs(list) do f(n, A.tps(n.on)) end
  return A.finish()
end

function A.undo(redo)
  if A.edit then return A.cancel() end
  if redo then R.Undo_DoRedo2(0) else R.Undo_DoUndo2(0) end
  if not A.valid() then return A.follow_selection() end
  A.load("undo")
  A.chase()
  A.rng = A.rng_at[A.hash] -- the range returns to what it was then
end

-- undoing while playing, REAPER releases what sounds and leaves it silent. Seeking to the very same spot makes it send notes, bends and CCs again
function A.chase()
  if R.GetPlayState() & 1 == 0 then return end
  local at, cur = R.GetPlayPosition(), R.GetCursorPosition()
  local t = A.tick(at)
  if A.looped then t = t % A.d.len end
  for _, n in ipairs(A.d.notes) do
    if n.on <= t and n.off > t then
      R.SetEditCurPos(at, false, true)
      R.SetEditCurPos(cur, false, false)
      return
    end
  end
end

-- ── range ──────────────────────────────────────────────

-- the part of a note inside the range, or all of it
function A.part(n, L)
  local r = A.rng
  if not r or r.L ~= L then
    if n.wide and #A.sel > 0 then -- a curve for the whole take: the time the selected notes take up
      local a, b = math.huge, 0
      for _, q in ipairs(A.sel) do a, b = min(a, q.on), max(b, q.off) end
      return a, b
    end
    return 0, math.huge, true
  end
  local a, b = max(0, r.a - n.on), r.b - n.on
  if b <= 0 or a >= n.off - n.on then return nil end
  if a <= 0 and b >= n.off - n.on then return 0, math.huge, true end
  return floor(a), floor(b)
end
-- only the range takes the new curve, both ends blend over 20 ms
function A.within(n, L, old, new)
  if old == new then return old end
  local a, b, all = A.part(n, L)
  if not a then return old end
  if all then return new end
  local join = max(1, floor(A.tps(n.on) * .02))
  a, b = a + (a > 0 and join or 0), b - (b < old.t[old.n] and join or 0)
  if b - a < 2 then return old end
  return C.replace(old, a, b, C.shift(C.slice(new, a, b), a), join)
end
function A.in_range() -- the notes a range covers, only selected ones if there are any
  local r, t = A.rng, {}
  if not r then return A.sel end
  if A.d.wide[r.L] then return { A.d.wide[r.L] } end
  for _, n in ipairs(#A.sel > 0 and A.sel or A.d.notes) do if n.on < r.b and n.off > r.a then t[#t + 1] = n end end
  return t
end

function A.owners(L) return A.d.wide[L] and { A.d.wide[L] } or A.in_range() end -- who an edit of this lane goes to
function A.idle(L) return #A.sel == 0 and not A.d.wide[L] end -- nothing an edit could go to

-- ── transport ──────────────────────────────────────────

function A.transport()
  A.playing = R.GetPlayState() & 1 == 1
  if not A.take then A.play_t = nil return end
  local t = A.tick(A.playing and R.GetPlayPosition() or R.GetCursorPosition())
  if A.looped and t > A.d.len and A.d.len > 0 then t = t % A.d.len end
  A.play_t = t
  A.cur_t = A.tick(R.GetCursorPosition())
end
function A.set_cursor(t, seek)
  R.SetEditCurPos(A.time(max(A.a, t)), false, (seek and A.playing) == true)
end

return A
