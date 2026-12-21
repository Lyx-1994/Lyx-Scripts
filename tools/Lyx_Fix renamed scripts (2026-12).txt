--[[
    Lyx Scripts: renamed-script fixer (2026-12 typo fixes).
    Run once inside REAPER, then quit and restart REAPER, then Synchronize ReaPack.
    Keeps every shortcut / toolbar / menu button that pointed at an old (misspelled) script name:
      - action still registered under the old path -> its path is switched to the new name, same command ID
      - already removed by a ReaPack sync -> shortcuts / toolbar buttons that still carry the old ID
        are re-pointed to the new script's ID
    Plain Lua self-check:  lua "Lyx_Fix renamed scripts (2026-12).lua"
    Fix a closed REAPER:   lua "Lyx_Fix renamed scripts (2026-12).lua" --offline <REAPER resource path>
]]

-- old file name -> new file name (folder is kept)
local RENAMES = {
    { "Lyx_Toggle throgh auto-punch mode.lua", "Lyx_Toggle through auto-punch mode.lua" },
    { "Lyx_Track versions alternatve-create new version.lua", "Lyx_Track versions alternative-create new version.lua" },
    { "Lyx_Insert tempo & time signatue change marker at edit cursor and reset 0：00.lua", "Lyx_Insert tempo & time signature change marker at edit cursor and reset 0：00.lua" },
    { "Lyx_Create new recieve track and send select track to it.lua", "Lyx_Create new receive track and send selected track to it.lua" },
    { "Lyx_Go to begining or loop point start.lua", "Lyx_Go to beginning or loop point start.lua" },
    { "Lyx_Inset cc events at the start and the end of selected notes.lua", "Lyx_Insert cc events at the start and the end of selected notes.lua" },
    { "Lyx_Move position of seleced items to edit cursor.lua", "Lyx_Move position of selected items to edit cursor.lua" },
    { "Lyx_Render tracks to new track or seperate a track to mono.lua", "Lyx_Render tracks to new track or separate a track to mono.lua" },
    { "Lyx_Switch fx window between tracks at relative slot potision.lua", "Lyx_Switch fx window between tracks at relative slot position.lua" },
    { "Lyx_Toggle item selectioin and move edit cursor.lua", "Lyx_Toggle item selection and move edit cursor.lua" },
    { "Lyx_Toggle selected envelope hight to standard-large.lua", "Lyx_Toggle selected envelope height to standard-large.lua" },
    { "Lyx_Toggle track automantion mode between latch-read.lua", "Lyx_Toggle track automation mode between latch-read.lua" },
    { "Lyx_Toogle track monitor on & off.lua", "Lyx_Toggle track monitor on & off.lua" },
    { "Lyx_Zoom  vertically a little (mousewheel).lua.lua", "Lyx_Zoom vertically a little (mousewheel).lua" },
    { "Lyx_Zoom  vertically (mousewheel).lua", "Lyx_Zoom vertically (mousewheel).lua" },
    { "Lyx_Rename track or item .lua", "Lyx_Rename track or item.lua" },
    { "Lyx_Loop item .lua", "Lyx_Loop item.lua" },
    { "Lyx_Insert free fall midi notes .lua", "Lyx_Insert free fall midi notes.lua" },
    { "Lyx_Set random color .lua", "Lyx_Set random color.lua" },
    { "Lyx_Toggle track icon .lua", "Lyx_Toggle track icon.lua" },
    { "Lyx_Move time selection left by one grid .lua", "Lyx_Move time selection left by one grid.lua" },
    { "Lyx_Move time selection right by one grid .lua", "Lyx_Move time selection right by one grid.lua" },
    { "Lyx_Colorized selected items by their source name.lua", "Lyx_Colorize selected items by their source name.lua" },
    { "Lyx_Create fade or crossfade to select items.lua", "Lyx_Create fade or crossfade to selected items.lua" },
    { "Lyx_Remove fade or crossfade to select items.lua", "Lyx_Remove fade or crossfade to selected items.lua" },
    { "Lyx_Move Cursor backward 1 bars.lua", "Lyx_Move Cursor backward 1 bar.lua" },
    { "Lyx_Move Cursor forward 1 bars.lua", "Lyx_Move Cursor forward 1 bar.lua" },
}

local function plain(s) return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")) end
local function ends(s, e) return #s >= #e and s:sub(-#e) == e end

-- kb.ini: actions still registered under an old path keep their ID, path / name switched;
-- shortcut comments renamed too. Line by line (Windows kb.ini may end lines in \r).
-- returns new text, number of switched actions
local function switch_paths(kb)
    local n = 0
    local out = kb:gsub("[^\n]+", function(raw)
        local cr = raw:sub(-1) == "\r" and "\r" or ""
        local line = cr ~= "" and raw:sub(1, -2) or raw
        for _, p in ipairs(RENAMES) do
            local old, new = p[1], p[2]
            if line:sub(1, 4) == "SCR " and (ends(line, '/' .. old .. '"') or ends(line, '\\' .. old .. '"')) then
                line = line:sub(1, -(#old + 2)) .. new .. '"'
                local d = line:find('"Custom: ' .. old .. '"', 1, true)
                if d then line = line:sub(1, d - 1) .. '"Custom: ' .. new .. '"' .. line:sub(d + #old + 10) end
                n = n + 1
                break
            elseif line:sub(1, 4) == "KEY " and ends(line, "Script: " .. old) then
                line = line:sub(1, -(#old + 1)) .. new
                break
            end
        end
        return line .. cr
    end)
    return out, n
end

-- ID of the action registered for a file name, from kb.ini text
local function id_for(kb, name)
    return kb:match('\nSCR [^\n]- (RS%x+) "[^"\n]*" "[^"\n]*[/\\]' .. plain(name) .. '"')
end

-- kb.ini / menu pass 2: old IDs left behind (action removed by ReaPack) -> new IDs.
-- old IDs are found on shortcut lines whose comment names the old script
local function remap_ids(kb, menu, new_id_of)
    local map, n = {}, 0
    for _, p in ipairs(RENAMES) do
        local old, new = p[1], p[2]
        local nid = new_id_of(new)
        if nid then
            for oid in kb:gmatch("\nKEY [^\n]-_(RS%x+)[^\n]-Script: " .. plain(old) .. "[^\n]*") do
                if oid ~= nid and not id_for(kb, old) then map[oid] = nid end
            end
        end
    end
    for oid, nid in pairs(map) do
        local c1, c2
        kb, c1 = kb:gsub("_" .. oid, "_" .. nid)
        menu, c2 = menu:gsub("_" .. oid, "_" .. nid)
        n = n + c1 + c2
    end
    return kb, menu, n
end

local function read(p) local f = io.open(p, "rb"); if not f then return end local s = f:read("a"); f:close(); return s end
local function write(p, s) local f = assert(io.open(p, "wb")); f:write(s); f:close() end
local function copy(a, b) local s = read(a); if s then write(b, s); return true end end

-- self-check
if not reaper and arg and arg[1] ~= "--offline" then
    local kb = '\nSCR 4 0 RSaaa "Custom: Lyx_Toogle track monitor on & off.lua" "Lyx Scripts/Lyx_Toogle track monitor on & off.lua"' ..
               '\nSCR 4 32060 RSbbb "Custom: Lyx_Inset cc events at the start and the end of selected notes.lua" "Lyx Scripts/MIDI Editor/Lyx_Inset cc events at the start and the end of selected notes.lua"' ..
               '\nKEY 1 80 _RSaaa 0\t\t # Main : P : Script: Lyx_Toogle track monitor on & off.lua' ..
               '\nKEY 1 81 _RSddd 0\t\t # Main : Q : Script: Lyx_Loop item .lua' ..
               '\nSCR 4 0 RSeee "Custom: Lyx_Loop item.lua" "Lyx Scripts/Lyx_Loop item.lua"\n'
    local menu = "item_3=_RSddd Loop\n"
    local kb2, menu2, m = remap_ids(kb, menu, function(name) return id_for(kb, name) end)
    assert(kb2:find("KEY 1 81 _RSeee", 1, true) and menu2 == "item_3=_RSeee Loop\n" and m == 2, m)
    assert(kb2:find("_RSaaa", 1, true)) -- still-registered old action untouched by the remap
    local out, n = switch_paths(kb2)
    assert(n == 2, n)
    assert(out:find('RSaaa "Custom: Lyx_Toggle track monitor on & off.lua" "Lyx Scripts/Lyx_Toggle track monitor on & off.lua"', 1, true))
    assert(out:find('"Lyx Scripts/MIDI Editor/Lyx_Insert cc events at the start and the end of selected notes.lua"', 1, true))
    assert(out:find("Script: Lyx_Toggle track monitor on & off.lua", 1, true))
    assert(out:find("Script: Lyx_Loop item.lua", 1, true))
    assert(switch_paths("SCR 4 0 RSz \"Custom: Lyx_Loop item .lua\" \"Lyx Scripts\\Lyx_Loop item .lua\"\r\n"):find('"Lyx Scripts\\Lyx_Loop item.lua"\r\n', 1, true))
    assert(select(2, switch_paths(out)) == 0) -- idempotent
    return print("rename fixer self-check OK")
end

local offline = not reaper
local res = offline and arg[2] or reaper.GetResourcePath()
local root = res .. "/Scripts/Lyx Scripts/"
local kb_path, menu_path = res .. "/reaper-kb.ini", res .. "/reaper-menu.ini"

-- files: put the new name next to the old one (ReaPack replaces it with the latest on its next sync)
local files = 0
for _, sub in ipairs({ "", "MIDI Editor/" }) do
    for _, p in ipairs(RENAMES) do
        local o, n = root .. sub .. p[1], root .. sub .. p[2]
        local fo = io.open(o, "rb")
        if fo then fo:close()
            if not io.open(n, "rb") and copy(o, n) then files = files + 1 end
        end
    end
end

-- register new names that have no action yet but whose old ID is still bound somewhere (after a ReaPack sync).
-- done before reading kb.ini: registering rewrites it
if not offline then
    local kb = read(kb_path) or ""
    for _, p in ipairs(RENAMES) do
        if not id_for(kb, p[1]) and not id_for(kb, p[2]) and kb:find("Script: " .. p[1], 1, true) then
            for _, sub in ipairs({ "", "MIDI Editor/" }) do
                local f = root .. sub .. p[2]
                if reaper.file_exists(f) then reaper.AddRemoveReaScript(true, sub == "" and 0 or 32060, f, true) end
            end
        end
    end
end

local kb, menu = read(kb_path), read(menu_path) or ""
if not kb then
    local msg = "reaper-kb.ini not found in " .. res
    if offline then error(msg) else return reaper.MB(msg, "Lyx Scripts", 0) end
end
local n1, n2
kb, menu, n2 = remap_ids(kb, menu, function(name) return id_for(kb, name) end)
kb, n1 = switch_paths(kb)
if n1 + n2 > 0 then
    write(kb_path .. ".before-rename", read(kb_path))
    write(kb_path, kb)
    if n2 > 0 and menu ~= "" then write(menu_path .. ".before-rename", read(menu_path)); write(menu_path, menu) end
end

local report = ("Actions kept: %d   Re-linked: %d   Files: %d"):format(n1, n2, files)
if offline then return print(report) end
reaper.MB(report .. "\n\nQuit and restart REAPER now, then Synchronize ReaPack.", "Lyx Scripts: renamed scripts", 0)
