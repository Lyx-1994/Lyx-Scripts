--[[
  @description Lyx MPElodyne
  @author Lyx (based on "MPElodyne v0.6" by ＦＥＲＲＯ - thank you!)
  @version 1.0.0
  @license Free for everyone, not for sale. The idea and the original script belong to ＦＥＲＲＯ; no licence came with it, so this version is never sold.
  @link The original MPElodyne by ＦＥＲＲＯ https://forum.cockos.com/showthread.php?p=2947323
  @changelog
    [New] First release: a complete rewrite of ＦＥＲＲＯ's MPElodyne
    [New] Follow the playback, the project grid, the selection of the MIDI editor and its mouse modifiers
    [New] Keyboard Test: see what the keyboard really sends, and hear whether the instrument reacts to it
  @about
    # Lyx MPElodyne

    Melodyne-style editing for MPE performances (Osmose, Seaboard,
    LinnStrument and friends). Every note is drawn as a ribbon: its path is
    the pitch, its thickness the pressure, its colour follows the colour map of the MIDI editor.

    ## Special Thanks
    The idea and the prototype are ＦＥＲＲＯ's MPElodyne v0.6: MPE notes as
    editable blobs, the curve tools, the tuning tables, segments and the
    modulator all come from there. Thank you, ＦＥＲＲＯ!

    The original on the REAPER forum:
    https://forum.cockos.com/showthread.php?p=2947323

    This version is free and will never be sold. If you feel like donating
    to me, you are just as welcome to donate to ＦＥＲＲＯ.

    ## What it does
    - Notes own their expression. Edit one and the others keep sounding
      exactly as before, even when they share a MIDI channel.
    - Vibrato, drift and pitch centre are separate controls. Slides stay.
    - Snap pitch to any scale and tuning, per held pitch.
    - Pen, curve and smoothing tools for pitch, pressure and timbre. Bend the
      line between two points, or move a whole group of them.
    - Click a note to hear it with its full expression through the track.
    - Perform: play along and replace the expression of recorded notes.
    - Keyboard Test: is it the keyboard, or does the instrument not listen?
    - Shares grid, selection, colours and mouse modifiers with the MIDI editor.
    - Undo is REAPER's own.

    ## Requirements
    - REAPER 7, ReaImGui 0.10 or newer
    - SWS extension 2.13 or newer (to hear notes without arming the track)
    - js_ReaScriptAPI (optional, for the colour map of the MIDI editor)
]]

local R = reaper
local HERE = debug.getinfo(1, "S").source:match("@?(.*[/\\])") or ""

if not R.ImGui_GetBuiltinPath then
  R.MB("Lyx MPElodyne needs ReaImGui 0.10 or newer.\n\nExtensions > ReaPack > Browse packages > ReaImGui", "Lyx MPElodyne", 0)
  return
end
package.path = HERE .. "src/?.lua;" .. R.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
do
  local ok, err = pcall(function() require("imgui")("0.10") end)
  if not ok then R.MB("Please update ReaImGui to 0.10 or newer.\n\n" .. tostring(err), "Lyx MPElodyne", 0) return end
end

local O, U, A, S, K, X = require("ops"), require("ui"), require("app"), require("sound"), require("canvas"), require("shape")
local T, N, P, Q = require("tools"), require("actions"), require("panels"), require("probe")
local I, sz = U.I, U.sz
local floor, max, min = math.floor, math.max, math.min
local p = A.prefs

A.load_prefs()

-- the switch: one shortcut for this and the Item Editor. Only MPE performances stay here, anything else goes there. Settings can turn it off, and without the Item Editor script it does nothing
local other = HERE:gsub("[^/\\]+[/\\]$", "") .. "Lyx_Open item editor.lua"
P.item_editor = R.file_exists(other)
local function hand_over()
  if not p.hand_over or not P.item_editor then return false end
  local count, mpe = R.CountSelectedMediaItems(0), 0
  for i = 0, count - 1 do if A.is_mpe(R.GetSelectedMediaItem(0, i)) then mpe = mpe + 1 end end
  if count > 0 and mpe == count then return false end
  R.Main_OnCommand(R.AddRemoveReaScript(true, 0, other, true), 0)
  return true
end

-- one press counts once: a held key repeats, and one press can arrive twice, through REAPER's global shortcut and through this window. Less than 0.3 s after the last one it is the same press
local EXT = "Lyx_MPElodyne"
local function stamp(k) R.SetExtState(EXT, k, tostring(R.time_precise()), false) end
local function since(k) return R.time_precise() - (tonumber(R.GetExtState(EXT, k)) or -9) end
do
  local was_open = since("replaced") < 1 -- the window was open a moment ago: this press closes it
  R.DeleteExtState(EXT, "replaced", false)
  if since("done") < .3 then stamp("done") return end
  if since("opened") >= .3 and (hand_over() or was_open) then stamp("done") return end
  stamp("opened")
end

N.load_keys()
N.own = select(4, R.get_action_context())
local ctx = U.new_context("Lyx MPElodyne")
U.s = p.scale
U.set_theme(p.theme)

-- running the action again ends this one and starts anew, the switch above decides between closing and handing over; the toolbar button lights up
if R.set_action_options then R.set_action_options(1 | 2 | 4) end

local start, last, running = R.time_precise(), R.time_precise(), true
function N.again() running = false hand_over() stamp("done") end
local PIN = { "Lyx_GUI", "pin:MPElodyne" }
A.pinned = function() return R.GetExtState(PIN[1], PIN[2]) == "1" end
A.pin = function(on) R.SetExtState(PIN[1], PIN[2], on and "1" or "0", true) end

local FLAGS = I.WindowFlags_NoScrollbar | I.WindowFlags_NoScrollWithMouse | I.WindowFlags_NoCollapse

local tuned
local function refresh() -- recomputed only when a preference changed
  local key = p.key .. ":" .. p.gamut .. ":" .. p.tuning
  if key ~= tuned then tuned, A.scale = key, O.tuning(p.key, p.gamut, p.tuning) end
  if U.s ~= p.scale then U.s = p.scale end
  if U.theme ~= p.theme or U.theme_changed() then U.set_theme(p.theme) end
  if A.unsaved and A.now > A.unsaved then A.unsaved = nil A.save_prefs() end
end

local function escape(popup)
  if N.listen or U.is_typing() or popup or not I.IsKeyPressed(ctx, I.Key_Escape, false) then return end
  if T.g then T.cancel()
  elseif S.perf then S.perform_end(true)
  elseif N.mod.on then N.mod.cancel()
  elseif A.edit then A.cancel()
  elseif Q.on then Q.toggle()
  elseif A.rng then A.rng = nil
  else running = false end
end

local seen_mod
local function body()
  local x, y = I.GetCursorScreenPos(ctx)
  local w, h = I.GetContentRegionAvail(ctx)
  P.wx, P.wy, P.ww, P.wh = x, y, w, h
  if w < 40 or h < 40 then return end
  local popup = I.IsPopupOpen(ctx, "", I.PopupFlags_AnyPopupId | I.PopupFlags_AnyPopupLevel)
  local focused = I.IsWindowFocused(ctx, I.FocusedFlags_AnyWindow)
  if focused then
    I.SetNextFrameWantCaptureKeyboard(ctx, true)
    if not popup or N.listen then N.keys() end
    escape(popup)
  end
  A.focused = focused

  local bar, foot = sz(44), sz(24)
  local side = p.insp and w > sz(700) and sz(272) or 0
  local cy, ch, cw = y + bar, max(10, h - bar - foot), w - side
  if Q.on then
    Q.draw(x, cy, w, ch)
  elseif A.d then
    K.layout(x, cy, cw, ch)
    if A.want_fit then A.want_fit, A.want_show = nil, nil K.first_look() end
    if A.want_show then A.want_show = nil K.reveal(A.sel) end
    -- lane or range changed while previewing: follow
    local sig = N.mod.on and A.lane .. ":" .. (A.rng and A.rng.a .. "-" .. A.rng.b or "") or nil
    if sig ~= seen_mod then seen_mod = sig N.mod.update() end
    I.SetCursorScreenPos(ctx, x, cy)
    I.InvisibleButton(ctx, "##canvas", max(1, cw), ch, I.ButtonFlags_MouseButtonLeft | I.ButtonFlags_MouseButtonRight | I.ButtonFlags_MouseButtonMiddle)
    T.frame(I.IsItemHovered(ctx) and not S.perf, I.IsItemActive(ctx))
    if A.playing and p.follow and not T.g and A.play_t then K.show(A.play_t) end
    if A.d then
      K.ease(A.dt)
      local dl = I.GetWindowDrawList(ctx)
      K.draw(dl)
      T.draw_hud(dl)
    end
  else P.empty(x, cy, w, ch) end
  if A.d and side > 0 and not Q.on then P.inspector(x + cw, cy, side, ch) end
  P.toolbar(x, y, w, bar)
  P.status(x, y + h - foot, w, foot)
  if A.d then P.menu() P.sources() end
  P.settings()
  P.shortcuts()
end

local function title()
  if not A.d or not A.valid() then return "MPElodyne###LyxMPElodyne" end
  local _, track = R.GetTrackName(A.track)
  return "MPElodyne   " .. track .. "  /  " .. R.GetTakeName(A.take) .. "###LyxMPElodyne"
end

-- the window needs the focus at once, or wheel and keys do nothing. REAPER hands it back to the main window after an action, so for half a second it is taken again whenever it is lost
local focus_until
local function keep_focus(name)
  focus_until = focus_until or R.JS_Window_Find and A.now + .5 or 0
  if A.now > focus_until then return end
  local h = R.JS_Window_Find(name:match("^(.-)###"), true)
  if h and R.JS_Window_GetForeground() ~= h then R.JS_Window_SetFocus(h) end
end

local function frame()
  if A.frame == 0 then stamp("opened") end
  A.now = R.time_precise()
  A.dt, last = min(.1, max(.001, A.now - last)), A.now
  A.frame = A.frame + 1
  refresh()
  A.follow_selection()
  A.watch()
  A.transport()
  A.read_grid()
  S.poll()
  U.push_style()
  I.SetNextWindowSize(ctx, sz(p.w), sz(p.h), I.Cond_FirstUseEver)
  I.SetNextWindowSizeConstraints(ctx, sz(420), sz(300), 1e5, 1e5)
  local name = title()
  local visible, open = I.Begin(ctx, name, true, FLAGS | (A.pinned() and I.WindowFlags_TopMost or 0))
  if visible then
    body()
    I.End(ctx)
  end
  U.pop_style()
  keep_focus(name)
  A.live()
  if not T.g then A.share_selection() end
  if not open then running = false end
end

-- on an error: log it, continue with a clean GUI context; three in five seconds end the script
local faults = {}
local function loop()
  local ok, err = xpcall(frame, debug.traceback)
  if not ok then
    faults[#faults + 1] = R.time_precise()
    R.ShowConsoleMsg("Lyx MPElodyne: " .. tostring(err) .. "\n\n")
    T.g, A.busy, S.perf, N.mod.on = nil, nil, nil, false
    pcall(function() if A.edit then A.cancel() end end)
    if #faults >= 3 and faults[#faults] - faults[#faults - 2] < 5 then return end
    ctx = U.new_context("Lyx MPElodyne")
  end
  -- the global Esc that closes every Lyx window
  R.SetExtState("Lyx_GUI", "alive", tostring(R.time_precise()), false)
  local t = tonumber(R.GetExtState("Lyx_GUI", "close"))
  if t and t > start then running = false end
  if running then R.defer(loop) end
end

R.atexit(function()
  if running then stamp("replaced") end
  if A.edit and A.valid() then pcall(A.cancel) end
  S.cleanup()
  A.save_prefs()
  if R.set_action_options then R.set_action_options(8) end
end)

R.defer(loop)
return { A = A, K = K, T = T, N = N, U = U, S = S, X = X, P = P, Q = Q } -- for the tests
