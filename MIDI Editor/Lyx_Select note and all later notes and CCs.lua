--[[
@changelog
  [New] Select the chosen note and every later note and CC, on all channels and in all takes of the MIDI editor, fast enough for MPE recordings
]]
local reaper = reaper

-- 秒。起點前這麼短的 CC／Bend／Pressure 一起選：MPE 起音資料會比音符早一點送出
local CC_LEAD = 0.01

local function takes_in(editor, editable_only)
  local takes, seen, i = {}, {}, 0
  while true do
    local take = reaper.MIDIEditor_EnumTakes(editor, i, editable_only)
    -- seen：清單尾端若不回 nil、重複給同一個 take，這裡也停得下來
    if not take or seen[take] then return takes end
    seen[take] = true
    takes[#takes + 1] = take
    i = i + 1
  end
end

local function first_selected_time(takes)
  local first
  for _, take in ipairs(takes) do
    local i = reaper.MIDI_EnumSelNotes(take, -1)
    if i >= 0 then
      local _, _, _, ppq = reaper.MIDI_GetNote(take, i)
      local time = reaper.MIDI_GetProjTimeFromPPQPos(take, ppq)
      if not first or time < first then first = time end
    end
  end
  return first
end

-- 整包讀、整包寫。MPE 的 CC 動輒上萬筆，逐筆 MIDI_SetCC 會卡死
local function select_from(take, time)
  local ok, buf = reaper.MIDI_GetAllEvts(take, "")
  if not ok then return end
  local note_ppq = reaper.MIDI_GetPPQPosFromProjTime(take, time) - 0.5
  local cc_ppq = reaper.MIDI_GetPPQPosFromProjTime(take, time - CC_LEAD) - 0.5

  local out, held, pos, ppq = {}, {}, 1, 0
  while pos <= #buf do
    local offset, flag, msg, nxt = string.unpack("i4Bs4", buf, pos)
    ppq = ppq + offset
    local status = msg:byte(1) or 0
    local kind, sel = status >> 4, nil

    if nxt > #buf then
      -- 最後一筆是 take 結尾標記，不能選（拖曳會改到長度）
    elseif kind == 8 or kind == 9 then
      local key = (status & 15) * 128 + msg:byte(2)
      local queue = held[key] or {}
      held[key] = queue
      if kind == 9 and msg:byte(3) > 0 then
        sel = ppq >= note_ppq
        queue[#queue + 1] = sel
      else
        sel = table.remove(queue, 1) -- note-off 跟著自己的 note-on
      end
    elseif kind >= 10 and kind <= 14 then
      sel = ppq >= cc_ppq
    end

    if sel ~= nil then flag = sel and (flag | 1) or (flag & ~1) end
    out[#out + 1] = string.pack("i4Bs4", offset, flag, msg)
    pos = nxt
  end
  reaper.MIDI_SetAllEvts(take, table.concat(out))
end

local function main()
  local editor = reaper.MIDIEditor_GetActive()
  if not editor then return end

  local takes = takes_in(editor, false)
  -- 起點以點得到（可編輯）的 take 為準，避免唯讀 take 殘留的舊選取把起點拉到前面
  local start = first_selected_time(takes_in(editor, true)) or first_selected_time(takes)
  if not start then return end

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  for _, take in ipairs(takes) do select_from(take, start) end
  reaper.PreventUIRefresh(-1)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock("Select note and later notes/CCs", 4)
end

main()
