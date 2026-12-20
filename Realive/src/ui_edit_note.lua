-- ui_edit_note.lua — Edit panel: Notes tab
-- 顯示+外部編輯（osascript） -- display + native dialog edit

local NOTES_DLG = (debug.getinfo(1, "S").source:match("@(.+[/\\])") or "") .. "../tools/notes_dialog.js"

local TMP_IN, TMP_OUT = "/tmp/_realive_notes_in.txt", "/tmp/_realive_notes_out.txt"

-- 原生編輯框（tools/notes_dialog.js，中文輸入法正常）：蓋在 x1,y1–x2,y2（ImGui 座標）上。Edit 面板和表格共用
-- 回傳 false = 這台不是 macOS，呼叫端改用 ImGui 輸入框
-- native editor overlaid on the given ImGui rect (IME works), shared by the edit panel and the table.
-- returns false when not on macOS so the caller can fall back to an ImGui field
function FUNC.notes_open(ids, text, x1, y1, x2, y2)
  if not (reaper.GetOS() or ""):find("[Oo][Ss]") then return false end
  if popup.notes_pending then  -- 已經開著就不再開；程序當掉時解除卡住 -- already open; recover if the editor process died
    local ph = io.popen("pgrep -f notes_dialog.js")
    local alive = ph and ph:read("*a") or ""; if ph then ph:close() end
    if alive ~= "" then return true end
  end
  local fi = io.open(TMP_IN, "w"); if not fi then return false end
  fi:write(text); fi:close()
  os.remove(TMP_OUT)  -- 刪除舊的結果以免誤判 -- remove stale output
  popup.notes_pending = {cue_ids = ids}
  -- ImGui 座標（左上原點）→ macOS 原生座標（左下原點）-- ImGui coords (top-left) → native Cocoa (bottom-left)
  local nx, ny = ImGui.PointConvertNative(ctx, x1, y2, true)
  local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
  os.execute(string.format("osascript -l JavaScript %s %s %s %d %d %d %d %d &",
    shq(NOTES_DLG), shq(TMP_IN), shq(TMP_OUT),
    math.floor(nx), math.floor(ny), math.floor(x2 - x1), math.floor(y2 - y1), math.floor(FUNC.sz(13))))
  return true
end

-- 每幀檢查編輯框存檔了沒；Edit 面板關著也要收得到 -- per-frame check for the editor's result, also with the edit panel closed
function FUNC.notes_poll()
  if not popup.notes_pending then return end
  local f = io.open(TMP_OUT, "r"); if not f then return end
  local result = f:read("*a"); f:close()
  os.remove(TMP_OUT)
  if not result:find("__RLCXL__", 1, true) then
    local new_text = result:gsub("\n+$", "")
    for _, id in ipairs(popup.notes_pending.cue_ids) do
      local _, cue = FUNC.find_id(id)
      if cue then cue.notes = cue.type == "SPACER" and new_text:gsub("\n+", " ") or new_text end  -- SPACER 只有一行 -- a spacer is one line
    end
    FUNC.save_cues()
  end
  popup.notes_pending = nil
end

-- 表格裡雙擊 Notes（或 SPACER）：從那一列往下開；下面不夠就往上推 -- double-click in the table: open from that row down, pushed up if it would leave the table
function FUNC.notes_edit_row(ci, y, x)
  local c = cues[ci]
  local h = FUNC.sz(c.type == "SPACER" and 64 or 120)
  local x1 = math.max(tbl.x1, math.min(x, tbl.x2 - FUNC.sz(320)))
  local _, wy = ImGui.GetWindowPos(ctx)
  local y1 = math.max(wy, math.min(y, wy + ImGui.GetWindowHeight(ctx) - h))
  if not FUNC.notes_open({c.id}, c.notes or "", x1, y1, tbl.x2, y1 + h) then FUNC.start_ie(ci, "notes", c.notes or "") end
end

function FUNC.draw_edit_section_note(c, apply, multi, valid, ectx)
        -- SECTION: NOTES — 顯示+外部編輯（osascript）
        -- ═══════════════════════════════════════════════════════
        local note_text = not multi and (c.notes or "") or "—"
        local has_text  = note_text ~= "" and note_text ~= "—"
        -- 內距以卡片外緣為準（跟 Basic 同 EDGE_PAD），不靠外層 WindowPadding 猜 -- inset measured from the card edge (same EDGE_PAD as Basic)
        local E = FUNC.sz(ectx and ectx.EDGE_PAD or 12)
        local SIDE = FUNC.sz(6)  -- Notes 特例：左右只留 6px（試用中）-- Notes exception: 6px sides (trial)
        local wx, wy = ImGui.GetWindowPos(ctx)
        local ww, wh = ImGui.GetWindowSize(ctx)
        local left, right, bottom = wx + SIDE, wx + ww - SIDE, wy + wh - E
        local btn_sz  = ImGui.GetFrameHeight(ctx)
        local btn_gap = FUNC.sz(4)

        -- Helper: small icon button
        local function nt_btn(id, icon, tip, bg, bg_h, bg_a)
          local dl = ImGui.GetWindowDrawList(ctx)
          local bx, by = ImGui.GetCursorScreenPos(ctx)
          ImGui.InvisibleButton(ctx, id, btn_sz, btn_sz)
          local hov = ImGui.IsItemHovered(ctx)
          local act = ImGui.IsItemActive(ctx)
          local col = act and bg_a or hov and bg_h or bg
          ImGui.DrawList_AddRectFilled(dl, bx, by, bx+btn_sz, by+btn_sz, FUNC.dim_c(col), FUNC.rad("s"))
          ImGui.PushFont(ctx, FONT, FUNC.sz(12))
          local tw, th = ImGui.CalcTextSize(ctx, icon, 0, 0)
          ImGui.DrawList_AddText(dl, bx+(btn_sz-tw)/2, by+(btn_sz-th)/2, FUNC.dim_c(C.text), icon)
          ImGui.PopFont(ctx)
          if hov then ImGui.SetTooltip(ctx, tip) end
          return ImGui.IsItemClicked(ctx)
        end

        -- 工具列：右對齊兩個按鈕（編輯改成點文字區）-- toolbar: 2 buttons right-aligned (edit = click text area)
        local total_btn_w = btn_sz * 2 + btn_gap
        ImGui.Dummy(ctx, 0, FUNC.sz(4))  -- 標題列與第一行間距（同 Basic）-- header gap, same as Basic
        local _, tb_y = ImGui.GetCursorScreenPos(ctx)
        ImGui.SetCursorScreenPos(ctx, right - total_btn_w, tb_y)

        local is_pending = popup.notes_pending ~= nil

        -- ⎘ Copy button
        if nt_btn("##nt_copy", "\xE2\x8E\x98", "Copy to clipboard", C.btn, C.btn_h, C.btn_a) and has_text then
          ImGui.SetClipboardText(ctx, note_text)
        end

        ImGui.SameLine(ctx, 0, btn_gap)

        -- × Delete button
        if nt_btn("##nt_del", "\xC3\x97", "Clear notes", C.btn, C.danger_h, C.danger) and has_text then
          if multi then apply("notes", "") else c.notes = "" end
          FUNC.save_cues()
        end

        -- 顯示區（唯讀）
        local disp_y = tb_y + btn_sz + FUNC.sz(6)
        ImGui.SetCursorScreenPos(ctx, left, disp_y)
        local disp_h = math.max(bottom - disp_y, FUNC.sz(30))
        local nt_pad = FUNC.sz(8)
        ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding(), nt_pad, nt_pad)
        ImGui.PushStyleVar(ctx, ImGui.StyleVar_ChildRounding(), FUNC.rad("s"))
        ImGui.PushStyleColor(ctx, ImGui.Col_ChildBg(), FUNC.dim_c(C.field))
        ImGui.PushStyleColor(ctx, ImGui.Col_Border(), FUNC.dim_c(C.line2))
        if FUNC.begin_scroll("##notes_disp", right - left, disp_h, ImGui.ChildFlags_Borders()) then
          ImGui.PushFont(ctx, FONT, FUNC.sz(13))
          if not has_text then
            ImGui.PushStyleColor(ctx, ImGui.Col_Text(), C.muted)
            ImGui.TextWrapped(ctx, multi and "\xe2\x80\x94" or "")
            ImGui.PopStyleColor(ctx, 1)
          else
            -- 逐行渲染避免 TextWrapped 吃掉空行 -- render line by line to preserve blank lines
            for line in (note_text .. "\n"):gmatch("([^\n]*)\n") do
              ImGui.TextWrapped(ctx, line == "" and " " or line)
            end
          end
          ImGui.PopFont(ctx)
          ImGui.EndChild(ctx)
        end
        ImGui.PopStyleColor(ctx, 2)
        ImGui.PopStyleVar(ctx, 2)
        local dx1, dy1 = ImGui.GetItemRectMin(ctx)
        local dx2, dy2 = ImGui.GetItemRectMax(ctx)

        -- 點文字區 = 開始編輯 -- click the text area to edit
        local want_edit = false
        if ImGui.IsMouseHoveringRect(ctx, dx1, dy1, dx2, dy2) and ImGui.IsWindowHovered(ctx, ImGui.HoveredFlags_ChildWindows()) then
          if not is_pending then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_TextInput()) end
          want_edit = ImGui.IsMouseClicked(ctx, ImGui.MouseButton_Left())
        end
        -- 開啟原生編輯框（tools/notes_dialog.js），蓋在顯示區正上方、同大小
        -- launch native editor overlaid exactly on the display area: IME works, Return = newline, Cmd+Return = save
        if want_edit then
          -- 記住要套用的 cue ids -- capture cue ids for async apply
          local ids = {}
          for _, si in ipairs(valid) do ids[#ids+1] = cues[si].id end
          -- 四邊內縮，留出 Notes 原本的外框 -- inset to keep the Notes border visible
          local bw = FUNC.sz(2)
          dx1, dy1, dx2, dy2 = dx1 + bw, dy1 + bw, dx2 - bw, dy2 - bw
          -- 裁到 edit 面板可見範圍（水平捲動 / 視窗邊被切掉的部分不露出）-- clip to the visible edit area
          local cr = FUNC.ep_clip
          if cr then
            dx1, dy1 = math.max(dx1, cr[1]), math.max(dy1, cr[2])
            dx2, dy2 = math.min(dx2, cr[3]), math.min(dy2, cr[4])
          end
          if dx2 - dx1 < FUNC.sz(40) or dy2 - dy1 < FUNC.sz(20) then return end  -- 幾乎整塊被裁掉：不開 -- mostly hidden: don't open
          FUNC.notes_open(ids, not multi and (c.notes or "") or "", dx1, dy1, dx2, dy2)
        end
end
