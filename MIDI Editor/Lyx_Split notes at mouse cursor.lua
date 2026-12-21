--[[
@changelog
  [Improve] Selected notes are split in every take open in the editor, also in takes that are not editable
]]
    local script_path = debug.getinfo(1).source:match("@?(.*[/\\])") or "./"
    script_path=script_path:gsub("[/\\]MIDI Editor[/\\]$","/")
    package.path = package.path..";"..script_path.."?.lua"
    local r=require("_lib._Lyx_HOME")
    if not r.Need("SWS") then return end

    -- 有選取音符：切開所有 Take 裡、跨過滑鼠位置的「選取音符」
    --             （不管 Take 有沒有設成 editable，選了就切）
    -- 沒有選取：只切目前 active Take 裡跨過滑鼠位置的所有音符（跟原本一樣）

    -- 切一個 Take
    local function SplitTake(take, mouse_time, only_sel)

        local mouse_cursor = reaper.MIDI_GetPPQPosFromProjTime(take, mouse_time)

        local _, note_cnt = reaper.MIDI_CountEvts(take)
        local notes = {}

        for abi = 1, note_cnt do
            local _, sel, muted, start, ending, chan, pitch, vel = reaper.MIDI_GetNote(take, abi-1)
            if  sel or not only_sel then
                if  start < mouse_cursor and mouse_cursor < ending then
                    reaper.MIDI_SetNote(take, abi-1, not only_sel and sel, muted, start, mouse_cursor, chan, pitch, vel, true)
                    notes[#notes+1] = {mute = muted, ending = ending, chan = chan, pitch = pitch, vel = vel}
                elseif only_sel then
                    reaper.MIDI_SetNote(take, abi-1, false, nil, nil, nil, nil, nil, nil, true)
                end
            end
        end

        -- right halves: selected when splitting a selection, so the next action keeps working on them
        for _, note in ipairs(notes) do
            reaper.MIDI_InsertNote(take, only_sel, note.mute, mouse_cursor, note.ending, note.chan, note.pitch, note.vel, true)
        end

        reaper.MIDI_Sort(take)

    end

    function SplitNotes()

        local midieditor = reaper.MIDIEditor_GetActive()
        if midieditor == nil then return end

        local active_take = reaper.MIDIEditor_GetTake(midieditor)
        if active_take == nil then return end

        api.mcw()
        local mouse_time = api.mcp()

        -- 列出 MIDI 編輯器裡所有 Take；第三個參數 false = 不可編輯的 Take 也算進來
        local takes = {}
        local any_sel = false
        local tk_idx = 0
        while true do
            local tk = reaper.MIDIEditor_EnumTakes(midieditor, tk_idx, false)
            if not tk then break end
            takes[#takes+1] = tk
            if reaper.MIDI_EnumSelNotes(tk, -1) ~= -1 then any_sel = true end
            tk_idx = tk_idx + 1
        end

        if any_sel then
            for _, tk in ipairs(takes) do
                if reaper.MIDI_EnumSelNotes(tk, -1) ~= -1 then
                    SplitTake(tk, mouse_time, true)
                end
            end
        else
            SplitTake(active_take, mouse_time, false)
        end

    end

    script_title = "Split notes at mouse cursor"

    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)
    SplitNotes()
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock(script_title, -1)
