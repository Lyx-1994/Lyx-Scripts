--[[
@changelog
  [Improve] Selected notes are split in every take open in the editor, also in takes that are not editable
  [Improve] After the split only the right halves stay selected, as one undo step
]]
    local script_path = debug.getinfo(1).source:match("@?(.*[/\\])") or "./"
    script_path=script_path:gsub("[/\\]MIDI Editor[/\\]$","/")
    package.path = package.path..";"..script_path.."?.lua"
    local r=require("_lib._Lyx_HOME")

    -- 在編輯游標切開所有 Take 裡的「選取音符」
    -- 不管 Take 有沒有設成 editable，選了就切
    -- 切完：只選取右半段，方便接著做下一個動作
    -- （原本靠 REAPER 內建動作 40046 切，它只會切 editable 的 Take，所以改成腳本自己切）

    local function SplitTake(tk, cursor_pos)

        local cursor_ppq = reaper.MIDI_GetPPQPosFromProjTime(tk, cursor_pos)
        local tol = 1
        local right = {}

        local _, note_count = reaper.MIDI_CountEvts(tk)
        for i = 0, note_count - 1 do
            local retval, sel, muted, startppq, endppq, chan, pitch, vel = reaper.MIDI_GetNote(tk, i)
            if retval and sel then
                if startppq < cursor_ppq - tol and cursor_ppq + tol < endppq then
                    -- 跨過游標：左半縮到游標、取消選取；右半等一下再加
                    reaper.MIDI_SetNote(tk, i, false, muted, startppq, cursor_ppq, chan, pitch, vel, true)
                    right[#right+1] = { muted=muted, endppq=endppq, chan=chan, pitch=pitch, vel=vel }
                elseif math.abs(startppq - cursor_ppq) > tol then
                    -- 沒跨過游標、也不是剛好從游標開始的：取消選取
                    reaper.MIDI_SetNote(tk, i, false, muted, startppq, endppq, chan, pitch, vel, true)
                end
                -- 剛好從游標開始的選取音符：保持選取
            end
        end

        -- 右半段：選取
        for _, n in ipairs(right) do
            reaper.MIDI_InsertNote(tk, true, n.muted, cursor_ppq, n.endppq, n.chan, n.pitch, n.vel, true)
        end

        reaper.MIDI_Sort(tk)

    end

    local function main()

        local editor = api.M()
        if not editor then return end

        local cursor_pos = api.gec()

        -- 第三個參數 false = 不可編輯的 Take 也算進來
        local tk_idx = 0
        while true do
            local tk = reaper.MIDIEditor_EnumTakes(editor, tk_idx, false)
            if not tk then break end
            if reaper.MIDI_EnumSelNotes(tk, -1) ~= -1 then
                SplitTake(tk, cursor_pos)
            end
            tk_idx = tk_idx + 1
        end

    end

    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)
    main()
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock("Split selected notes at edit cursor", -1)
