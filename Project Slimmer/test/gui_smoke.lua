-- Headless walk-through of "Lyx_Project slimmer.lua" with a fake reaper / ReaImGui.
-- Builds a fixture folder, "drops" it, confirms, and checks the outcome. Run:  lua test/gui_smoke.lua
local here = (arg and arg[0] or "test/gui_smoke.lua"):match("^(.*)/test/[^/]*$") or "."
local parent = here .. "/.."

local function sh(cmd) assert(os.execute(cmd), cmd) end
local R0 = io.popen("/usr/bin/mktemp -d"):read("l")
local ROOT = R0 .. "/Projects"
local function w(path, s) sh("/bin/mkdir -p '" .. path:match("^(.*)/[^/]*$") .. "'"); local f = assert(io.open(path, "wb")); f:write(s); f:close() end
local function wav(path, fmt)
    sh("/bin/mkdir -p '" .. path:match("^(.*)/[^/]*$") .. "'")
    sh(string.format("ffmpeg -v error -y -f lavfi -i 'sine=f=330:d=1:sample_rate=48000' -ac 2 -c:a %s '%s'", fmt, path))
end
local function rpp(refs)
    local t = { '<REAPER_PROJECT 0.1 "7.0" 1\r\n  RECORD_PATH "Media/" ""\r\n  <TRACK\r\n' }
    for _, r in ipairs(refs) do
        t[#t + 1] = '    <ITEM\r\n      <SOURCE ' .. r[1] .. '\r\n        FILE "' .. r[2] .. '"\r\n      >\r\n    >\r\n'
    end
    t[#t + 1] = "  >\r\n>\r\n"
    return table.concat(t)
end
wav(ROOT .. "/songA/v1/Media/a.wav", "pcm_s24le")
wav(ROOT .. "/songA/v1/Media/f.wav", "pcm_f32le")
wav(ROOT .. "/songA/v1/Media/unused.wav", "pcm_s16le")
sh("/usr/bin/truncate -s 600m '" .. ROOT .. "/songA/v1/Media/clip.mp4'")
w(ROOT .. "/songA/v1/v1.RPP", rpp({ { "WAVE", "Media/a.wav" }, { "WAVE", "Media/f.wav" } }))
w(ROOT .. "/songA/v2/v2.RPP", rpp({ { "WAVE", "../v1/Media/a.wav" } }))
w(ROOT .. "/songA/v2/Media/x.txt", "x")
-- one date for all: the date sort below must not depend on which second ffmpeg finished in
sh("/usr/bin/find '" .. ROOT .. "' -type f -exec /usr/bin/touch -t 202601010000 {} +")

-- ---------------------------------------------------------------- fake reaper
local frame, popup, pressed = 0, nil, {}
local seen, last_title, store = {}, nil, {}
local sel_n, sel_frame, labels = 0, -1, {}
local act_n, act_frame = 0, -1
local kind_boxes, last_box, kind_hit, kind_state = 0, nil, nil, {}
-- Rows (sorted by size): 1 environment, 2 v1, 3 Media, 4 clip.mp4, 5 f.wav, 6 a.wav, 7 unused.wav, 8 v1.RPP, 9 v2, 10 v2.RPP
-- 40 click clip | 44 shift-click unused (range clip..unused off) | 46 Deselect all | 48 command-click a (only a)
-- 52 sort Newest (a, clip, f, unused) | 54 press clip, drag to unused (clip, f, unused on)
-- 60 press the environment box, drag to row 3 (all off) | 66 same again (all on)
local act = { [40] = 4, [44] = 7, [48] = 6, [54] = 5, [60] = 1, [66] = 1 }
local mods_at = { [44] = 1, [48] = 2 }
local down = {}
for _, f in ipairs({ 54, 55, 56, 57, 60, 61, 62, 66, 67, 68, 72, 75 }) do down[f] = true end
local function mouse_y_at(f)
    if f >= 54 and f <= 58 then return 179 end     -- centre of row 7
    if f >= 60 and f <= 69 then return 75 end      -- centre of row 3
    return 0
end
local R = {}
local numeric2 = { GetContentRegionAvail = { 700, 400 }, GetCursorScreenPos = { 10, 10 }, CalcTextSize = false,
    GetStyleVar = { 4, 4 }, GetWindowSize = { 800, 600 }, GetWindowPos = { 0, 0 }, GetMousePos = { 10, 10 },
    GetItemRectMin = { 0, 0 }, GetItemRectMax = { 10, 10 } }
local numeric1 = { GetFrameHeight = 22, GetFrameHeightWithSpacing = 26, GetCursorPosX = 8, GetCursorPosY = 8,
    GetScrollY = 0, GetWindowHeight = 600 }
setmetatable(R, { __index = function(_, name)
    local n = name:gsub("^ImGui_", "")
    return function(...)
        local a = { ... }
        if n == "CalcTextSize" then return 7 * #tostring(a[2] or ""), 14 end
        if numeric2[n] then return numeric2[n][1], numeric2[n][2] end
        if numeric1[n] then return numeric1[n] end
        if n == "BeginChild" or n == "TreeNode" then return true end
        if n == "DrawList_AddText" then
            labels[frame] = labels[frame] or {}
            labels[frame][#labels[frame] + 1] = a[5]
        end
        if n == "GetTextLineHeight" then return 14 end
        if n == "OpenPopup" then popup = a[2]; return end
        if n == "CloseCurrentPopup" then popup = nil; return end
        if n == "BeginPopupModal" then return popup == a[2] end
        if n == "BeginDragDropTarget" then return frame == 2 end
        if n == "AcceptDragDropPayloadFiles" then return true, 1 end
        if n == "GetDragDropPayloadFile" then return true, ROOT end
        if n == "IsMouseDown" then return down[frame] or false end
        if n == "PointConvertNative" then return a[2], a[3] end
        if n == "Checkbox" then
            last_box = a[2]
            if tostring(a[2]) == "##k" then kind_boxes = kind_boxes + 1; kind_state[frame] = a[3] end
            if not tostring(a[2]):find("^##") then
                labels[frame] = labels[frame] or {}
                labels[frame][#labels[frame] + 1] = a[2]
            end
            return false, a[3]
        end
        if n == "BeginCombo" then
            if a[2] == "##kinds" then return frame >= 70 and frame <= 78 end      -- the kind column, open
            return frame == 33 or frame == 52
        end
        if n == "GetKeyMods" then return mods_at[frame] or 0 end
        if n == "Mod_Shift" then return 1 end
        if n == "Mod_Ctrl" then return 2 end
        if n == "Mod_Super" then return 4 end
        if n == "IsItemActivated" then
            if last_box == "##k" then      -- kind row: 72 press (all off), 75 press again (all on)
                local hit = (frame == 72 or frame == 75) and kind_hit ~= frame
                if hit then kind_hit = frame end
                return hit
            end
            act_n = (act_frame == frame) and act_n + 1 or 1
            act_frame = frame
            return act[frame] == act_n
        end
        if n == "Selectable" then
            sel_n = (sel_frame == frame) and sel_n + 1 or 1
            sel_frame = frame
            labels[frame] = labels[frame] or {}
            labels[frame][#labels[frame] + 1] = a[2]
            if frame == 30 and sel_n == 1 then return true, false end   -- open the environment
            if frame == 31 and sel_n == 2 then return true, false end   -- open its first folder
            if frame == 32 and sel_n == 3 then return true, false end   -- and the Media folder in it
            if (frame == 33 and a[2] == "Largest") or (frame == 52 and a[2] == "Newest") then return true, false end
            return false, false
        end
        if n:match("^Cond_") or n:match("^WindowFlags_") or n:match("^Dir_") or n:match("^Col_") or n:match("^StyleVar_")
           or n:match("^MouseButton_") or n:match("^ChildFlags_") then return 0 end
        return nil
    end
end })
function R.get_action_context() return true, here .. "/Lyx_Project slimmer.lua" end
function R.GetExtState(s, k) return store[s .. k] or "" end
function R.SetExtState(s, k, v) store[s .. k] = v end
function R.HasExtState(s, k) return store[s .. k] ~= nil end
function R.EnumProjects() return nil end
function R.ShowConsoleMsg(s) io.stderr:write(s) end
function R.time_precise() return os.clock() * 4 end
function R.GetMousePosition() return 0, mouse_y_at(frame) end
function R.PCM_Source_CreateFromFile(p) local f = io.open(p, "rb"); if f then f:close(); return { p = p } end end
function R.GetMediaSourceLength() return 1 end
function R.GetMediaSourceType(src) return src.p:match("%.flac$") and "FLAC" or "WAVPACK" end
function R.PCM_Source_Destroy() end
function R.defer() end
function R.atexit() end
reaper = R

-- ---------------------------------------------------------------- fake Lyx GUI lib
local G = { scale = 1, accent = 1, dim = 1, fg = 1, bad = 1, warn = 1, good = 1, panel = 1, subtitle_col = 1 }
function G.S(v) return v end
function G.col(h) return h end
function G.new() return {} end
function G.button(_, label)
    seen[label] = frame
    if pressed[label] then pressed[label] = nil; return true end
    return false
end
function G.color_text() end
function G.dim_text() end
function G.big_text() end
function G.title(_, s) last_title = s end
function G.align_right() end
function G.pin() return false end
function G.theme_row() return false end
local main
function G.run(_, _, fn) main = fn end
function G.load_theme() end
package.loaded["_lib._Lyx_GUI"] = G
package.loaded["_lib._Lyx_Theme"] = { inherit = function() return true end, set_inherit = function() end }

-- real Finder trash is not touched in tests
local real_dofile = dofile
function dofile(p)
    local m = real_dofile(p)
    if p:find("slimmer_core", 1, true) then
        local t = m.trash
        m.trash = function(a, b) return t(a, b, { mv_only = true }) end
    end
    return m
end

local script = real_dofile and loadfile(here .. "/Lyx_Project slimmer.lua")
script()
assert(main, "script registered a main loop")

-- ---------------------------------------------------------------- drive it
local steps = {
    { when = "Continue", press = "Continue" },    -- notes modal
    { when = "Clean up", press = "Clean up", min = 80 },
    { when = "Next", press = "Next" },
}
local t0 = os.clock()
local confirmed = false
while frame < 20000 do
    frame = frame + 1
    main({})
    -- the scan runs in the background: hold the clock until the list is up
    while frame == 3 and not seen["Rescan"] do os.execute("sleep 0.02"); main({}) end
    -- Rescan from the list: the rest of that frame must not read the new, empty scan
    if frame == 3 then
        pressed["Rescan"] = true
        main({})
        seen["Rescan"] = nil
        while not seen["Rescan"] do os.execute("sleep 0.02"); main({}) end
    end
    if last_title == "Done" or last_title == "Cancelled" or last_title == "Error" then break end
    for _, st in ipairs(steps) do
        if seen[st.when] == frame and frame >= (st.min or 0) then pressed[st.press] = true; st.when = "__done__" end
    end
    if frame == 46 then pressed["Deselect all"] = true end
    if popup == "##confirm2" and seen["Confirm"] == frame then pressed["Confirm"] = true; confirmed = true end
    if not main then break end
    if frame % 50 == 0 then os.execute("sleep 0.05") end
end
assert(last_title == "Done", "ended with " .. tostring(last_title) .. " after " .. frame .. " frames")
assert(confirmed, "second confirmation was shown")

-- tree: the environment's own folder isn't repeated as the first directory
local function has(frame_no, pat)
    for _, l in ipairs(labels[frame_no] or {}) do if l:find(pat) then return true end end
end
assert(has(31, "^songA$") and has(31, "^v1$"), "dir row is relative to its environment")
assert(not has(31, "songA/") and not has(32, "songA/"), "environment folder not shown twice")
-- sort by size: the 600 MB video comes before the wav files
local order = labels[36] or {}
local pos = {}
for i, l in ipairs(order) do pos[l:match("^(.-)##") or l] = i end
assert(pos["clip.mp4"] and pos["a.wav"] and pos["clip.mp4"] < pos["a.wav"], "size sort puts the video first")

local function read(p) local f = io.open(p, "rb"); if not f then return nil end local t = f:read("a"); f:close(); return t end
local v1 = read(ROOT .. "/songA/v1/v1.RPP")
local v2 = read(ROOT .. "/songA/v2/v2.RPP")
assert(v1:find('<SOURCE FLAC\r\n        FILE "Media/a.flac"', 1, true), "v1 a")
assert(v1:find('<SOURCE WAVPACK\r\n        FILE "Media/f.wv"', 1, true), "v1 f")
assert(v2:find('FILE "../v1/Media/a.flac"', 1, true), "v2 a")
local function exists(p) local f = io.open(p, "rb"); if f then f:close() return true end end
assert(exists(ROOT .. "/songA/v1/Media/a.flac") and exists(ROOT .. "/songA/v1/Media/f.wv"))
assert(not exists(ROOT .. "/songA/v1/Media/a.wav") and not exists(ROOT .. "/songA/v1/Media/f.wav"), "originals trashed")
-- the click / shift / command / drag sequence above ends with every box ticked again, so video and unused audio go too
assert(not exists(ROOT .. "/songA/v1/Media/clip.mp4"), "video trashed")
assert(not exists(ROOT .. "/songA/v1/Media/unused.wav"), "unused audio trashed")
assert(exists(ROOT .. "/songA/v2/Media/x.txt") and exists(ROOT .. "/songA/v1/v1.RPP.slimbak.gz"), "other files kept, backup written")
assert(kind_state[71] == true and kind_state[74] == false and kind_state[77] == true, "kind row switches a whole kind")
print("GUI smoke ok in " .. frame .. " frames")

os.execute("/bin/rm -rf '" .. R0 .. "'")
os.execute("/bin/rm -f \"$HOME\"/.Trash/a.wav_* \"$HOME\"/.Trash/f.wav_* \"$HOME\"/.Trash/clip.mp4_* \"$HOME\"/.Trash/unused.wav_* \"$HOME\"/.Trash/a.wav.reapeaks_*")
