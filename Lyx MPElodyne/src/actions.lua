-- Every command with its name and key. Menus, tooltips and the shortcut window all read this list
local R = reaper
local U, C, M, O, A, S, K, T, X = require("ui"), require("curve"), require("model"), require("ops"), require("app"), require("sound"), require("canvas"), require("tools"), require("shape")
local I, Q = U.I, require("probe")
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local N = { list = {}, by = {}, groups = {} }

local group
local function section(name) group = name N.groups[#N.groups + 1] = name end
local function add(id, name, key, f, o)
  o = o or {}
  local a = { id = id, name = name, key = key, def = key, f = f, group = group, more = o.more, rep = o.rep, alt = o.alt, amount = o.amount }
  N.list[#N.list + 1], N.by[id] = a, a
end

local function cursor() return A.cur_t and max(0, floor(A.cur_t + .5)) or 0 end

-- whatever is used often sits under the left hand: letters are tools and actions, digits the grid and switches. alt = the former key on the right, it still works

-- ── tools ──
section("Tools")
for i, k in ipairs({ { "S", "V" }, { "D", "P" }, { "F", "Y" }, { "X" } }) do
  local t = T.TOOLS[i]
  add("tool_" .. t.id, t.name, k[1], function() A.tool = t.id end, { more = t.more, alt = k[2] })
end

-- ── edit ──
section("Edit")
add("undo", "Undo", "Cmd+Z", function() A.undo() end)
add("redo", "Redo", "Cmd+Shift+Z", function() A.undo(true) end)
add("select_all", "Select All", "Cmd+A", function() A.select(A.d.notes) end)
-- this note and all after it; same = only those of its pitch. Counted from the selection, else from the note under the mouse, else from the edit cursor
local function later(same)
  local list, first, at = #A.sel > 0 and A.sel or { A.hover }, math.huge, {}
  for _, n in ipairs(list) do first, at[n.pitch] = min(first, n.on), min(at[n.pitch] or n.on, n.on) end
  if #list == 0 then if same then return end first = cursor() end
  local t = {}
  for _, n in ipairs(A.d.notes) do if n.on >= (same and (at[n.pitch] or math.huge) or first) then t[#t + 1] = n end end
  A.select(t)
end
add("select_later", "Select All After", "", function() later() end, { more = "From the selected notes on, or from the edit cursor." })
add("select_later_same", "Select All After, Same Pitch", "", function() later(true) end, { more = "From the selected notes on, each at its own pitch." })
-- what was copied is kept by REAPER for as long as it runs, so it outlives this window. Lengths count in beats and land on the grid of a take with another tempo as well
local EXT = "Lyx_MPElodyne"
local function beat(t) return A.span(max(0, t), 1) end
local function take_id() return select(2, R.GetSetMediaItemTakeInfo_String(A.take, "GUID", "", false)) end
local function keep(what, list, at)
  R.SetExtState(EXT, what, string.format("%s %.14g %.14g %d\n", take_id(), at, beat(at), A.d.plain and 1 or 0) .. M.pack(list, A.d.cfg), false)
end
local function kept(what)
  local id, at, len, plain, s = R.GetExtState(EXT, what):match("^(%S+) (%S+) (%S+) (%d)\n(.*)$")
  if not id then return end
  local list, cfg = M.unpack(s)
  if plain == "1" then cfg.plain = true end
  return list, cfg, tonumber(at), tonumber(len), id == take_id()
end
function N.has(what) return R.HasExtState(EXT, what) end
add("copy", "Copy", "Cmd+C", function()
  if #A.sel == 0 then return end
  local list = table.move(A.sel, 1, #A.sel, 1, {})
  table.sort(list, M.by_time)
  keep("clip", list, A.prefs.snap and A.snap_to(list[1].on, true) or list[1].on)
  A.say(#list .. (#list == 1 and " note copied" or " notes copied"))
end)
add("cut", "Cut", "Cmd+X", function() A.act("copy") A.act("delete") end)
local function insert(list, dt, label, from)
  local new = {}
  for i, n in ipairs(list) do
    local c = O.clone(n)
    c.on, c.off, c.sel = c.on + dt, c.off + dt, true
    if from then c.l = M.recast(c.l, from, A.d.cfg) end
    new[i] = c
  end
  if #new == 0 then return end
  for _, n in ipairs(A.sel) do n.sel = false end
  if not M.add(A.d, new) then A.say("No free MIDI channel", true) A.load(true) return end
  local own = {}
  -- MPE notes pasted into a plain MIDI take: those with expression need channels of their own, or it would be lost
  if from and not from.plain then for _, n in ipairs(new) do if n.shared and not M.bare(n) then own[#own + 1] = n end end end
  if #own > 0 and not A.own(own) then return end
  A.resel()
  if A.commit(label) then K.reveal(A.sel) end
end
add("paste", "Paste at Cursor", "Cmd+V", function()
  local list, cfg, at, len, same = kept("clip")
  if not list then return end
  local t = max(cursor(), floor(A.a + .5)) -- with the cursor ahead of the item it starts at the item
  if A.prefs.snap then t = A.snap_to(t) end
  local k = same and 1 or beat(t) / len
  for _, n in ipairs(list) do
    local a, b = floor(t + (n.on - at) * k + .5), max(1, floor((n.off - n.on) * k + .5))
    if abs(k - 1) > 1e-3 then for L, l in pairs(n.l) do n.l[L] = C.stretch(l, n.off - n.on, b) end else b = n.off - n.on end
    n.on, n.off = max(0, a), max(0, a) + b
  end
  insert(list, 0, "Paste notes", cfg)
end)
add("duplicate", "Duplicate", "Cmd+D", function()
  if #A.sel == 0 then return end
  local a, b = math.huge, 0
  for _, n in ipairs(A.sel) do a, b = min(a, n.on), max(b, n.off) end
  local len = b - a
  if A.prefs.snap then -- on by whole grid steps
    local g, from = A.grid_qn(), A.snap_to(a, true)
    len = A.span(a, max(1, math.ceil((A.qn(b) - A.qn(from)) / g - .02)) * g)
  end
  insert(A.sel, floor(len + .5), "Duplicate notes")
end)
add("delete", "Delete", "Delete", function()
  if A.rng and A.rng.L ~= 4 then
    local r = A.rng
    A.run("Erase expression", A.in_range(), true, function(n) T.wipe(n, r.L, floor(r.a - n.on), floor(r.b - n.on)) end)
    return
  end
  if #A.sel == 0 then return end
  local set = {}
  for _, n in ipairs(A.sel) do set[n] = true end
  M.del(A.d, set)
  A.commit("Delete notes")
end, { alt = "Backspace" })
add("mute", "Mute / Unmute", "M", function() -- the note under the mouse when nothing is selected
  local list = #A.sel > 0 and A.sel or { A.hover }
  local on = list[1] and not list[1].mute
  A.run(on and "Mute notes" or "Unmute notes", list, false, function(n) n.mute = on end)
end)

-- ── notes ──
section("Notes")
add("split", "Split Notes", "C", function()
  -- the note under the mouse at the mouse, together with the selection it belongs to; else the selection at the edit cursor. A grid line within 8 px attracts the cut
  local list, t = A.sel, cursor()
  if A.hover then
    t = K.T(T.m.x)
    local g = A.prefs.snap and A.snap_to(t) or t
    if abs(g - t) * K.V.sx < U.sz(8) then t = g end
    if not A.hover.sel then list = { A.hover } end
  end
  local hit, own = {}, not A.d.plain
  for _, n in ipairs(list) do if t > n.on + 4 and t < n.off - 4 then hit[#hit + 1] = n end end
  if #hit == 0 or not A.begin("Split notes", hit, own) then return end
  A.edit = nil
  for _, n in ipairs(hit) do
    local parts = O.split(A.d, n, { floor(t - n.on) })
    if own then -- each part is named after the pitch it really has
      parts[#parts + 1] = n
      for _, p in ipairs(parts) do O.recentre(A.d, p, A.tps(p.on)) end
    end
  end
  A.commit("Split notes")
end, { more = "Cuts at the mouse, or the selection at the edit cursor. Each part is named after the pitch it holds, the sound stays." })
add("glue", "Heal Notes", "G", function()
  if #A.sel < 2 then return end
  local lines, list = {}, {}
  for _, q in ipairs(O.lines(table.move(A.sel, 1, #A.sel, 1, {}))) do
    if #q > 1 then lines[#lines + 1] = q table.move(q, 1, #q, #list + 1, list) end
  end
  if #list == 0 then A.say("Nothing to connect") return end
  if not A.begin("Heal notes", list, true) then return end
  A.edit = nil
  for _, q in ipairs(lines) do O.heal(A.d, q, A.tps(q[1].on)) end
  A.commit("Heal notes")
end, { more = "Connects notes into one with a pitch slide. Notes of a chord stay apart.", alt = "J" })
add("quantize", "Quantize", "Q", function()
  A.run("Quantize", A.sel, false, function(n) O.quantize(n, A.snap_to, A.prefs.quantize) end)
end, { more = "Moves the start of the selected notes towards the grid, as far as the slider in the toolbar says.", alt = "Cmd+U" })
local function nudge(dt, dp)
  local r = A.rng
  if r and r.L ~= 4 then -- with a range, the arrow keys move what is inside it
    local list = A.in_range()
    if #list == 0 or not A.begin("Nudge expression", list, true) then return end
    local went = T.shift_part(list, r, dt, r.L == 1 and dp * .05 or dp)
    A.finish()
    A.rng = { L = r.L, a = r.a + went, b = r.b + went, seg = r.seg }
    return
  end
  if #A.sel == 0 then return end
  local lo, hi, left, right = 127, 0, math.huge, 0
  for _, n in ipairs(A.sel) do lo, hi, left, right = min(lo, n.pitch), max(hi, n.pitch), min(left, n.on), max(right, n.off) end
  dt = max(dt, -left)
  if A.looped then dt = min(dt, A.d.len - right) end
  if lo + dp < 0 or hi + dp > 127 or (dt == 0 and dp == 0) then return end
  A.run(dp ~= 0 and "Transpose" or "Nudge notes", A.sel, false, function(n) n.on, n.off, n.pitch = n.on + dt, n.off + dt, n.pitch + dp end)
  if dp ~= 0 and #A.sel <= 6 then S.click(A.sel) end
end
local function grid() return floor(A.span(#A.sel > 0 and A.sel[1].on or cursor(), A.prefs.snap and A.grid_qn() or .125) + .5) end
local function step(d) -- one scale step when a scale is set
  if A.scale.chromatic or #A.sel == 0 then return d end
  local p = A.sel[1].pitch
  for k = 1, 12 do if O.in_scale(A.scale, p + d * k) then return d * k end end
  return d
end
add("left", "Nudge Left", "LeftArrow", function() nudge(-grid(), 0) end, { rep = true })
add("right", "Nudge Right", "RightArrow", function() nudge(grid(), 0) end, { rep = true })
add("left_fine", "Nudge Left Fine", "Shift+LeftArrow", function() nudge(-max(1, floor(A.d.ppq / 96)), 0) end, { rep = true })
add("right_fine", "Nudge Right Fine", "Shift+RightArrow", function() nudge(max(1, floor(A.d.ppq / 96)), 0) end, { rep = true })
add("up", "Up a Step", "UpArrow", function() nudge(0, step(1)) end, { rep = true })
add("down", "Down a Step", "DownArrow", function() nudge(0, step(-1)) end, { rep = true })
-- points (or a stretch) of the pitch are picked: only they move. false when there are none
local function move_picked(label, d)
  local r = A.rng
  if not r or r.L ~= 1 then return false end
  local list = A.in_range()
  if #list > 0 and A.begin(label, list, true) then
    T.shift_part(list, r, 0, d)
    A.finish()
    A.rng = r
  end
  return true
end
-- a fixed number of semitones whatever the scale
local function transpose(d) if not move_picked("Transpose", d) then A.rng = nil nudge(0, d) end end
add("semi_up", "Semitone Up", "", function() transpose(1) end)
add("semi_down", "Semitone Down", "", function() transpose(-1) end)
add("octave_up", "Octave Up", "Shift+UpArrow", function() transpose(12) end, { rep = true })
add("octave_down", "Octave Down", "Shift+DownArrow", function() transpose(-12) end, { rep = true })
-- each of the two has an amount of its own, set in the shortcut window
local function tune(id)
  local d = A.prefs[id] / 100
  if d == 0 or move_picked("Fine tune", d) then return end
  A.run("Fine tune", A.sel, true, function(n) n.l[1] = C.map(n.l[1], 0, math.huge, function(v) return v + d end) end)
end
local TUNE = "Moves the pitch of the selected notes. With points of the pitch selected only those move."
add("cents_up", "Fine Tune", "Alt+UpArrow", function() tune("cents_up") end, { rep = true, amount = "cents_up", more = TUNE })
add("cents_down", "Fine Tune", "Alt+DownArrow", function() tune("cents_down") end, { rep = true, amount = "cents_down", more = TUNE })
local function louder(d) A.run("Velocity", A.sel, false, function(n) n.vel = max(1, min(127, n.vel + d)) end) end
add("vel_up", "Velocity Up", "Cmd+UpArrow", function() louder(4) end, { rep = true })
add("vel_down", "Velocity Down", "Cmd+DownArrow", function() louder(-4) end, { rep = true })
local function hop(d)
  local list = A.d.notes
  if #list == 0 then return end
  local at
  for i, n in ipairs(list) do if n == (d > 0 and A.sel[#A.sel] or A.sel[1]) then at = i end end
  local n = list[at and max(1, min(#list, at + d)) or 1]
  A.select({ n })
  A.focus = n
  local V, w = K.V, K.rw / K.V.tsx
  if n.on < V.tx + w * .05 or n.on > V.tx + w * .85 then K.go(n.on - w * .3) end
  if n.pitch > V.tp - 1 or n.pitch < V.tp - K.rh / V.tsy + 1 then K.go(nil, n.pitch + K.rh / V.tsy / 2) end
  S.click({ n })
end
add("next", "Next Note", "Tab", function() hop(1) end, { rep = true })
add("prev", "Previous Note", "Shift+Tab", function() hop(-1) end, { rep = true })

-- ── pitch ──
section("Pitch")
local function cuts(n, tps) return n.segs and #n.segs > 0 and n.segs or C.plateaus(n.l[1], n.off - n.on, tps) end
add("snap_pitch", "Snap Pitch to Scale", "R", function()
  A.run("Snap pitch", A.sel, true, function(n, tps)
    local r = A.rng
    if r and r.L == 1 then
      local a, b = max(0, r.a - n.on), min(n.off - n.on, r.b - n.on)
      if b - a > 2 then
        local c = O.centre(n, tps, a, b)
        local d = O.nearest(A.scale, c) - c
        n.l[1] = A.within(n, 1, n.l[1], C.map(n.l[1], 0, math.huge, function(v) return v + d end))
      end
    else O.snap_segments(n, tps, A.scale, cuts(n, tps)) end
  end)
end, { more = "Moves the centre of each held pitch onto the scale. Vibrato and slides stay.", alt = "U" })
add("flatten", "Flatten Pitch", "Shift+R", function()
  A.run("Flatten pitch", A.sel, true, function(n, tps)
    n.l[1] = A.within(n, 1, n.l[1], C.pitch_chain(n.l[1], n.off - n.on, tps, { centre = 0, drift = 0, vib = 0, smooth = 0 }))
  end)
end, { more = "Removes drift and vibrato. Slides between pitches stay.", alt = "Shift+U" })
add("onset", "Clean Onset", "Shift+C", function()
  A.run("Clean onset", A.sel, true, function(n, tps) O.clean_onset(n, tps, 70) end)
end, { more = "Steadies the pitch wobble in the first 70 ms.", alt = "O" })
add("reset_pitch", "Reset Pitch", "", function()
  A.run("Reset pitch", A.sel, true, function(n) T.wipe(n, 1, 0, math.huge) end)
end)
add("recentre", "Match Note Number", "", function()
  local k = 0
  A.run("Match note number", A.sel, true, function(n, tps) if O.recentre(A.d, n, tps) then k = k + 1 end end)
  A.say(k .. (k == 1 and " note" or " notes") .. " renumbered")
end, { more = "Renames a note after the pitch it really sounds at. The sound stays." })
add("auto_segment", "Find Segments", "Shift+S", function()
  local k = 0
  A.run("Find segments", A.sel, false, function(n, tps)
    local c = C.plateaus(n.l[1], n.off - n.on, tps)
    n.segs = #c > 0 and c or nil
    k = k + #c
  end)
  A.rng = nil
  if #A.sel > 0 then A.say(k == 0 and "No slides found" or k .. (k == 1 and " slide" or " slides") .. " found") end
end, { more = "Finds the held pitches of a gliding note." })
add("separate", "Segments to Notes", "Shift+G", function()
  if #A.sel == 0 or not A.begin("Segments to notes", A.sel, true) then return end
  local list = A.edit.notes
  A.edit = nil
  for _, n in ipairs(list) do
    local tps = A.tps(n.on)
    local parts = O.split(A.d, n, cuts(n, tps))
    O.recentre(A.d, n, tps)
    for _, p in ipairs(parts) do O.recentre(A.d, p, tps) end
  end
  A.commit("Segments to notes")
end, { more = "One note per held pitch, each with its own number." })

-- ── expression ──
section("Expression")
add("copy_expr", "Copy Expression", "Cmd+Shift+C", function()
  local n = A.focus and A.focus.sel and A.focus or A.sel[1]
  if n then keep("expr", { n }, n.on) A.say("Expression copied") end
end)
add("paste_expr", "Paste Expression", "Cmd+Shift+V", function()
  local list, cfg = kept("expr")
  if not list then return end
  local e = list[1]
  local from = M.recast(e.l, cfg, A.d.cfg)
  A.run("Paste expression", A.sel, true, function(n)
    for L, l in pairs(from) do n.l[L] = C.copy(C.stretch(l, e.off - e.on, n.off - n.on)) n.l[L].virtual = nil end
  end)
end)
add("modulate", "Modulator", "B", function() N.mod.toggle() end)
add("smooth_all", "Smooth Expression", "", function()
  A.run("Smooth expression", A.sel, true, function(n, tps)
    local len = n.off - n.on
    n.l[1] = C.pitch_chain(n.l[1], len, tps, { centre = 0, drift = 1, vib = 1, smooth = 25 })
    for L, l in pairs(n.l) do if L > 1 and l.n > 2 then n.l[L] = C.level_chain(l, len, tps, { level = 1, offset = 0, gamma = 1, smooth = 35 }) end end
  end)
end)
add("thin", "Thin Points", "", function()
  local a, b = 0, 0
  A.run("Thin points", #A.sel > 0 and A.sel or A.d.notes, true, function(n)
    local x, y = O.thin(n, A.prefs.thin_bend / 100, A.prefs.thin_cc)
    a, b = a + x, b + y
  end)
  A.say(a .. " → " .. b .. " points")
end, { more = "Drops points a straight line already covers." })
add("reset_expr", "Reset Expression", "", function()
  A.run("Reset expression", A.sel, true, function(n) for L in pairs(n.l) do T.wipe(n, L, 0, math.huge) end end)
end)

-- ── MPE ──
section("MPE")
add("channels", "Assign MPE Channels", "Shift+M", function()
  local shared = 0
  for _, n in ipairs(A.d.notes) do if n.shared then shared = shared + 1 end end
  local glide = M.gliding(A.d)
  if shared == 0 and #glide == 0 then A.say("MPE channels are fine") return end
  local plain, failed = A.d.plain, M.convert(A.d)
  if plain and A.d.cfg.range < 12 and not A.own_cfg then A.d.cfg.range, A.own_cfg = A.prefs.range, true end
  for _, n in ipairs(glide) do A.d.dirty[n] = true end
  A.commit("Assign MPE channels")
  A.say(failed > 0 and failed .. " notes found no channel" or shared > 0 and shared .. " notes separated" or #glide .. " release glides repaired", failed > 0)
end, { more = "Gives overlapping notes a channel each and repairs values that glide on after a note." })
add("single", "Convert to Single Channel", "", function()
  local p = A.prefs
  if #A.d.notes == 0 then return end
  local buf = O.single_channel(A.d, { ch = 0, cc = p.mono_cc, range = p.mono_range, tps = A.tps(A.d.notes[1].on) })
  R.MIDI_SetAllEvts(A.take, buf)
  A.d.cfg.range, A.own_cfg = p.mono_range, false
  R.GetSetMediaItemTakeInfo_String(A.take, "P_EXT:lyx_mpelodyne", "", true)
  R.Undo_OnStateChange_Item(0, "MPElodyne: Convert to single channel", A.item)
  A.load()
  A.say("Pressure is now CC " .. p.mono_cc)
end, { more = "For instruments without MPE: all notes on channel 1, pressure as one CC, bends of a single line stay." })

-- ── view ──
section("View")
add("fit", "Zoom to Fit", "Z", K.toggle_fit, { more = "The selected notes, or everything. Once more returns to the zoom from before." })
add("zoom_in", "Zoom In", "Equal", function() K.zoom_x(1.4) end, { rep = true })
add("zoom_out", "Zoom Out", "Minus", function() K.zoom_x(1 / 1.4) end, { rep = true })
add("lane", "Next Lane", "A", function() -- with a lane expanded the next one takes over
  local p, at = A.prefs, A.slot(A.lane)
  for k = 1, 4 do
    local slot = (at + k - 1) % 4 + 1
    if p["show" .. slot] then
      A.lane = A.lane_in(slot)
      if p.solo > 0 then A.set("solo", slot) end
      return
    end
  end
end)
add("expand", "Expand Lane", "", function(slot) -- one lane takes the space of all four, once more gives it back
  slot = slot or A.slot(A.lane)
  if not A.prefs["show" .. slot] then return end
  A.set("solo", A.prefs.solo == slot and 0 or slot)
  A.lane = A.lane_in(slot)
end, { more = "Gives it the space of all lanes, once more brings them back. A click on an empty spot of the lane does the same." })
add("pitch_lane", "Pitch Lane", "Shift+A", function() A.set("show1", not A.prefs.show1) if A.prefs.show1 then A.lane = A.lane_in(1) end end)
add("snap", "Snap to Grid", "3", function() A.set("snap", not A.prefs.snap) end, { alt = "N" })
local function grid_step(d)
  local g, at = A.g.grid or 4 / A.g.qn, 1
  for i, v in ipairs(A.GRID) do if v <= g * 1.25 then at = i end end
  A.set_grid(A.GRID[max(1, min(#A.GRID, at + d))])
end
add("grid_coarse", "Coarser Grid", "1", function() grid_step(-1) end)
add("grid_fine", "Finer Grid", "2", function() grid_step(1) end)
add("triplet", "Triplet Grid", "T", function() A.set_grid(nil, A.g.trip == 1 and 0 or 1) end)
add("tail", "Stretch / Lengthen", "W", function() A.set("tail", A.prefs.tail == "stretch" and "lengthen" or "stretch") end, { more = "Stretch takes the expression along with the edge of a note. Lengthen goes on with the value at that end. Cmd + Alt + drag uses the other one once." })
add("hear", "Hear Notes", "4", function() A.set("hear", not A.prefs.hear) if not A.prefs.hear then S.stop() end end, { more = "Clicked and moved notes play through the track with their full expression.", alt = "H" })
add("inspector", "Inspector", "5", function() A.set("insp", not A.prefs.insp) end, { alt = "I" })

-- ── follow ──
section("Follow")
add("follow", "Playback", "Shift+F", function() A.set("follow", not A.prefs.follow) end, { more = "Turns the page with the playhead." })
add("follow_grid", "Project Grid", "", function() A.set("follow_grid", not A.prefs.follow_grid) end, { more = "One grid for both, changed from either side." })
add("follow_sel", "MIDI Editor Selection", "", function() A.set("follow_sel", not A.prefs.follow_sel) end, { more = "Notes selected in the MIDI editor are selected here, and the other way round." })
add("follow_mouse", "MIDI Editor Mouse Modifiers", "", function() A.set("follow_mouse", not A.prefs.follow_mouse) end, { more = "Drags and clicks do what Preferences > Mouse Modifiers sets for the MIDI editor." })

-- ── transport ──
section("Transport")
add("play", "Play / Stop", "Space", function() S.stop() R.Main_OnCommand(40044, 0) end)
add("play_sel", "Hear Selection", "Shift+Space", function() if #A.sel > 0 then S.hear(A.sel) end end)
add("start", "Cursor to Start", "Home", function()
  local t = #A.sel > 0 and A.sel[1].on or A.a
  A.set_cursor(t, true)
  K.go(min(K.V.tx, t - K.rw * .04 / K.V.tsx))
end)
add("loop", "Loop Selection", "L", function()
  if #A.sel == 0 or R.GetSetRepeat(-1) == 1 and A.loop_id == A.sel_id then R.GetSetRepeat(0) A.loop_id = nil return end
  local a, b = math.huge, 0
  for _, n in ipairs(A.sel) do a, b = min(a, n.on), max(b, n.off) end
  if A.prefs.snap then a, b = A.snap_to(a, true), max(A.snap_to(b), A.snap_to(a, true) + grid()) end
  R.GetSet_LoopTimeRange(true, true, A.time(a), A.time(b), false)
  R.GetSetRepeat(1)
  A.loop_id = A.sel_id
end)
add("perform", "Perform Expression", "K", function() S.perform() end, { more = "Play along on the keyboard: your bends, pressure and aftertouch replace those of the notes. Pitch and timing stay." })

section("Window")
add("probe", "Keyboard Test", "Shift+K", function() Q.toggle() end, { more = "Shows which dimensions the keyboard sends, key by key, and plays each one alone on the instrument." })
add("save", "Save Project", "Cmd+S", function() R.Main_OnCommand(40026, 0) end)
add("keys", "Shortcuts", "Shift+Slash", function() N.show_keys = true end)
add("settings", "Settings", "Cmd+Comma", function() N.show_settings = true end)

-- ── running ────────────────────────────────────────────

local ANY = { probe = true, undo = true, redo = true, play = true, save = true, keys = true, settings = true, inspector = true, hear = true, tail = true,
  follow = true, follow_grid = true, follow_sel = true, follow_mouse = true }
-- can it run now: without a take, or in the test view, which hides the notes, so nothing may touch them; a tool or Perform goes back to them
local function usable(id)
  if ANY[id] then return true end
  return A.d ~= nil and (not Q.on or id == "perform" or id:find("^tool_") ~= nil)
end
function A.act(id, ...)
  local a = N.by[id]
  if not a or not usable(id) or S.perf and id ~= "perform" and id ~= "play" then return end
  if Q.on and not ANY[id] then Q.toggle() end
  -- another command applies a pending preview first
  if A.edit and not T.g and id ~= "modulate" and id ~= "undo" and id ~= "play" and id ~= "play_sel" and id ~= "loop" then A.finish() end
  a.f(...)
end

-- ── keys ─────────────────────────────────────────────

local KEYS = {}
local function parse(k)
  if not k or k == "" then return nil end
  local q, mods = k, 0
  local function strip(name, flag) if q:find(name .. "+", 1, true) then q, mods = q:gsub(name .. "%+", ""), mods | flag end end
  strip("Cmd", I.Mod_Ctrl) strip("Shift", I.Mod_Shift) strip("Alt", I.Mod_Alt) strip("Super", I.Mod_Super)
  local ok, code = pcall(function() return I["Key_" .. q] end)
  return ok and code and { code, mods } or nil
end
function N.rebuild()
  KEYS = {}
  for _, k in ipairs({ "key", "alt" }) do -- the main keys come first, a spare one gives way
    for _, a in ipairs(N.list) do local p = parse(a[k]) if p then KEYS[#KEYS + 1] = { p[1], p[2], a } end end
  end
end
-- the defaults of these have changed: what was stored before does not count, only what is set afterwards. The leading 6| marks the difference
local MOVED = { tool_select = true, tool_erase = true, split = true, segment = true, quantize = true, tail = true, start = true, loop = true }
function N.load_keys()
  local taken, s = {}, R.GetExtState(EXT, "keys")
  for id, k in s:gsub("^6|", ""):gmatch("([%w_]+)=([^|]*)") do
    local a = N.by[id]
    if a and (s:find("^6|") or not MOVED[id]) then a.key, taken[k] = k, a end
  end
  -- keys set by hand win over another command's default
  for _, a in ipairs(N.list) do if a.key ~= "" and (taken[a.key] or a) ~= a then a.key = "" end end
  N.rebuild()
end
function N.save_keys()
  local t = {}
  for _, a in ipairs(N.list) do if a.key ~= a.def then t[#t + 1] = a.id .. "=" .. a.key end end
  R.SetExtState(EXT, "keys", "6|" .. table.concat(t, "|"), true)
  N.rebuild()
end
-- bind a key; another command using it gives it up
function N.bind(a, k)
  for _, b in ipairs(N.list) do if b ~= a and k ~= "" and b.key == k then b.key = "" end end
  a.key = k
  N.save_keys()
end

local LISTEN = {}
for c in ("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"):gmatch(".") do LISTEN[#LISTEN + 1] = c end
for _, k in ipairs({ "Space", "Tab", "Delete", "Backspace", "Enter", "LeftArrow", "RightArrow", "UpArrow", "DownArrow", "Home", "End", "PageUp", "PageDown", "Comma", "Period", "Slash", "Semicolon",
  "Apostrophe", "LeftBracket", "RightBracket", "Backslash", "GraveAccent", "Minus", "Equal", "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12" }) do LISTEN[#LISTEN + 1] = k end

-- a key nothing here uses goes back to REAPER: its own shortcut names lead to the action in the main section. Going through all of them takes a few ms, so it always is up to date
local PLAIN = { LeftArrow = "Left", RightArrow = "Right", UpArrow = "Up", DownArrow = "Down", PageUp = "Page Up", PageDown = "Page Down", Enter = "Return", KeypadEnter = "NumPad Enter",
  KeypadAdd = "NumPad +", KeypadSubtract = "NumPad -", KeypadMultiply = "NumPad *", KeypadDivide = "NumPad /", KeypadDecimal = "NumPad ." }
local SIGN = { Comma = ",<", Period = ".>", Slash = "/?", Semicolon = ";:", Apostrophe = "'\"", LeftBracket = "[{", RightBracket = "]}", Backslash = "\\|", GraveAccent = "`~", Minus = "-_", Equal = "=+" }
for i = 0, 9 do PLAIN["Keypad" .. i], SIGN[tostring(i)] = "NumPad " .. i, i .. (")!@#$%^&*("):sub(i + 1, i + 1) end
local BACK = { "Insert" }
for k in pairs(PLAIN) do if k:find("^Keypad") then BACK[#BACK + 1] = k end end
for _, k in ipairs(LISTEN) do BACK[#BACK + 1] = k end
local function reaper_names(k, mods)
  local function has(f, mac, win) return mods & f ~= 0 and (U.mac and mac or win) .. "+" or "" end
  local pre, shift, post = has(I.Mod_Ctrl, "Cmd", "Ctrl") .. has(I.Mod_Alt, "Opt", "Alt"), mods & I.Mod_Shift ~= 0, has(I.Mod_Super, "Control", "Win")
  local want = { [pre .. (shift and "Shift+" or "") .. post .. (PLAIN[k] or k)] = true }
  if SIGN[k] then want[pre .. post .. SIGN[k]:sub(shift and 2 or 1, shift and 2 or 1)] = true end
  return want
end
local function bound(sec, cmd, want)
  for j = 0, R.CountActionShortcuts(sec, cmd) - 1 do
    local ok, d = R.GetActionShortcutDesc(sec, cmd, j)
    if ok and want[d] then return true end
  end
end
local function to_reaper(k, mods)
  local want, sec, i = reaper_names(k, mods), R.SectionFromUniqueID(0), 0
  while true do
    local cmd = R.kbd_enumerateActions(sec, i)
    if not cmd or cmd == 0 then return end
    if bound(sec, cmd, want) then R.Main_OnCommand(cmd, 0) return end
    i = i + 1
  end
end

-- the key that opens this window runs its action again from in here, ahead of any command of ours. The main script supplies N.own (the action's number) and N.again (what to do)
-- a key held down repeats: it counts as pressed again only when it was up for 0.3 s; the finger may still be on it right after opening, so the same goes from then on
local held
local function own_key(ctx, mods)
  held = held or A.now
  if not N.own or N.own == 0 then return end
  for _, k in ipairs(BACK) do
    if I.IsKeyDown(ctx, I["Key_" .. k]) and bound(R.SectionFromUniqueID(0), N.own, reaper_names(k, mods)) then
      local fresh = A.now - held > .3
      held = A.now
      if fresh and not T.g then N.again() end
      return true
    end
  end
end

function N.keys()
  local ctx = U.ctx
  if U.is_typing() then N.listen = nil return end
  if N.listen then -- the shortcut window waits for a key
    if I.IsKeyPressed(ctx, I.Key_Escape, false) then N.listen = nil return end
    for _, k in ipairs(LISTEN) do
      if I.IsKeyPressed(ctx, I["Key_" .. k], false) then
        local m = I.GetKeyMods(ctx)
        N.bind(N.listen, (m & I.Mod_Super ~= 0 and "Super+" or "") .. (m & I.Mod_Alt ~= 0 and "Alt+" or "") .. (m & I.Mod_Ctrl ~= 0 and "Cmd+" or "") .. (m & I.Mod_Shift ~= 0 and "Shift+" or "") .. k)
        N.listen = nil
        return
      end
    end
    return
  end
  local mods = I.GetKeyMods(ctx)
  if own_key(ctx, mods) then return end
  for _, k in ipairs(KEYS) do
    if k[2] == mods and usable(k[3].id) and I.IsKeyPressed(ctx, k[1], true) then
      if T.g and not (k[3].id == "play") then return end -- no other command in the middle of a drag
      if k[3].rep or I.IsKeyPressed(ctx, k[1], false) then A.act(k[3].id) end
      return
    end
  end
  if T.g then return end
  for _, k in ipairs(BACK) do
    if I.IsKeyPressed(ctx, I["Key_" .. k], true) then to_reaper(k, mods) return end
  end
end

-- ── modulator ────────────────────────────────────────
-- while on, the notes show (and play) the result; Apply makes it real

local mod = { on = false }
N.mod = mod
function mod.params()
  local p, L = A.prefs, A.lane == 4 and 1 or A.lane
  local rate = p.lfo_rate
  return L, p, rate
end
local function rate_at(n, tps)
  local p = A.prefs
  if p.lfo_sync == 0 then return p.lfo_rate end
  return tps / A.span(n.on, 4 / p.lfo_sync) -- one cycle per note value
end
function mod.update()
  if not mod.on then return end
  local L, p = mod.params()
  local w = A.d.wide[L]
  if A.edit and A.edit.mod and A.edit.wide ~= w then A.cancel() w = A.d.wide[L] end -- to or from a curve of the whole take
  if not A.edit or not A.edit.mod then
    if A.idle(L) then mod.on = false return end
    local e = A.begin("Modulation", A.owners(L), true)
    if not e then mod.on = false return end
    e.mod, e.wide = true, w
  end
  A.reset()
  local lo, hi = 0, 127
  if L == 1 then hi = A.d.cfg.range lo = -hi end
  for i, n in ipairs(A.edit.notes) do
    local tps, a, b = A.tps(n.on), A.part(n, L)
    if a then
      n.l[L] = C.lfo(n.l[L], n.off - n.on, tps, a, b == math.huge and n.off - n.on or b, {
        wave = p.lfo_wave, rate = rate_at(n, tps), ramp = p.lfo_ramp, depth = L == 1 and p.lfo_depth / 100 or p.lfo_depth / 100 * 64,
        rise = p.lfo_rise, fall = p.lfo_fall, human = p.lfo_human, seed = 17 + i * 31 + n.pitch,
      }, lo, hi, L == 1 and C.BEND_TOL or C.CC_TOL)
    end
  end
  A.touched()
end
function mod.start() if not A.idle((mod.params())) then mod.on = true A.set("insp", true) A.set("card_mod", true) mod.update() end end
function mod.apply() mod.on = false if A.edit and A.edit.mod then A.finish() end end
function mod.cancel() mod.on = false if A.edit and A.edit.mod then A.cancel() end end
function mod.toggle() if mod.on then mod.apply() else mod.start() end end

return N
