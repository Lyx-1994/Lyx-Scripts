-- ui_edit_note.lua — Edit panel: Notes tab
-- 顯示+外部編輯（osascript） -- display + native dialog edit

local NOTES_DLG = (debug.getinfo(1, "S").source:match("@(.+[/\\])") or "") .. "../tools/notes_dialog.js"

local TMP_IN, TMP_OUT = "/tmp/_realive_notes_in.txt", "/tmp/_realive_notes_out.txt"

-- 這台能不能用原生輸入框（macOS）。不行的話呼叫端用 ImGui 輸入框 -- native text entry available (macOS)? If not, callers use an ImGui field
FUNC.native_text = (reaper.GetOS() or ""):find("[Oo][Ss]") ~= nil

-- 原生輸入框（tools/notes_dialog.js，中文輸入法正常）：蓋在 x1,y1–x2,y2（ImGui 座標）上。所有會打文字的欄位共用
-- on_save(text, how)：存檔時呼叫；how = "ret"（Return）／"tab"／nil（點到別處）。取消就不呼叫
-- opts.line = 單行框；opts.win = 所在彈窗的 popup 名稱（打字時彈窗不會因為失焦而關掉）
-- native text field over the given ImGui rect (IME works), shared by every text entry. on_save(text, how) runs on save only;
-- opts.line = one-line field; opts.win = the popup it sits in, kept open while typing
function FUNC.text_open(text, x1, y1, x2, y2, on_save, opts)
  if not FUNC.native_text then return false end
  opts = opts or {}
  local job = {text=text, x1=x1, y1=y1, x2=x2, y2=y2, on_save=on_save, win=opts.win}
  if popup.notes_pending then  -- 已經開著：等它存好再開這一個；程序當掉時解除卡住 -- one is open: open this one after it saves; recover if the editor process died
    local ph = io.popen("pgrep -f notes_dialog.js")
    local alive = ph and ph:read("*a") or ""; if ph then ph:close() end
    if alive ~= "" then popup.text_next = {job, opts}; return true end
  end
  local fi = io.open(TMP_IN, "w"); if not fi then return false end
  fi:write(text); fi:close()
  os.remove(TMP_OUT)  -- 刪除舊的結果以免誤判 -- remove stale output
  popup.notes_pending = job
  -- ImGui 座標（左上原點）→ macOS 原生座標（左下原點）-- ImGui coords (top-left) → native Cocoa (bottom-left)
  local nx, ny = ImGui.PointConvertNative(ctx, x1, y2, true)
  local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
  os.execute(string.format("osascript -l JavaScript %s %s %s %d %d %d %d %d %d %d%s &",
    shq(NOTES_DLG), shq(TMP_IN), shq(TMP_OUT),
    math.floor(nx), math.floor(ny), math.floor(x2 - x1), math.floor(y2 - y1), math.floor(FUNC.sz(13)),
    C.field, C.text, opts.line and " --line" or ""))
  return true
end

-- 每幀檢查輸入框結束了沒；面板關著也要收得到 -- per-frame check for the field's result, also with the panel closed
function FUNC.notes_poll()
  local job = popup.notes_pending; if not job then return end
  local f = io.open(TMP_OUT, "r"); if not f then return end
  local result = f:read("*a"); f:close()
  os.remove(TMP_OUT)
  local nxt, go = popup.text_next, popup.text_after
  popup.notes_pending = nil; popup.text_next = nil; popup.text_after = nil
  local how
  if result:find("__RLCXL__", 1, true) then how = "cancel"
  else
    local t, h = result:match("^(.*)\30(%a+)$")
    how = h; job.on_save(((t or result):gsub("\n+$", "")), h)
  end
  popup.text_back = {t = reaper.time_precise(), win = how and job.win or nil}  -- 用鍵盤結束才把焦點還給彈窗 -- give the focus back to the popup only when ended by a key
  if go then go() end
  if nxt then local j, o = nxt[1], nxt[2]; FUNC.text_open(j.text, j.x1, j.y1, j.x2, j.y2, j.on_save, o) end
end
-- 正在打字（或剛結束、焦點還沒回來）：彈窗不要因為失焦關掉 -- typing, or just finished and the focus is not back yet: popups must not close
function FUNC.text_busy()
  return popup.notes_pending ~= nil or (popup.text_back ~= nil and reaper.time_precise() - popup.text_back.t < 1)
end
-- 彈窗 Begin 之前呼叫：打完字把焦點拿回來 -- before a popup's Begin: take the focus back after typing
function FUNC.text_refocus(win)
  local b = popup.text_back
  if b and b.win == win and reaper.time_precise() - b.t < 1 then
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_AnyWindow()) then b.win = nil else ImGui.SetNextWindowFocus(ctx) end
  end
end
-- 按鈕要用到剛打的字：等輸入框存好再做 -- a button that needs the text just typed: wait until the field has saved
function FUNC.after_text(fn) if popup.notes_pending then popup.text_after = fn else fn() end end

-- 文字欄位：外觀同 ImGui 輸入框；macOS 點下去開原生輸入框，其他系統直接用 ImGui 的
-- w = 寬（負值＝離右邊多遠，同 SetNextItemWidth）；opts.h = 高（給了就是多行）；opts.win 同 text_open；回傳是否正在輸入
-- text field that looks like ImGui's; on macOS a click opens the native one. opts.h makes it multi-line. Returns whether it is being edited
function FUNC.text_field(id, text, w, on_save, opts)
  opts = opts or {}
  if not FUNC.native_text then
    local ch, nv
    if opts.h then ch, nv = ImGui.InputTextMultiline(ctx, id, text, w, opts.h)
    else ImGui.SetNextItemWidth(ctx, w); ch, nv = ImGui.InputText(ctx, id, text) end
    if ch then on_save(nv) end
    return ImGui.IsItemActive(ctx)
  end
  local px, py = ImGui.GetStyleVar(ctx, ImGui.StyleVar_FramePadding())
  local x1, y1 = ImGui.GetCursorScreenPos(ctx)
  if w <= 0 then w = math.max(1, ImGui.GetContentRegionAvail(ctx) + w) end
  local h = opts.h or ImGui.GetFrameHeight(ctx)
  local x2, y2 = x1 + w, y1 + h
  local clicked = ImGui.InvisibleButton(ctx, id, w, h)
  if ImGui.IsItemHovered(ctx) then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_TextInput()) end
  local dl, rad = ImGui.GetWindowDrawList(ctx), (ImGui.GetStyleVar(ctx, ImGui.StyleVar_FrameRounding()))
  ImGui.DrawList_AddRectFilled(dl, x1, y1, x2, y2, ImGui.GetColor(ctx, ImGui.Col_FrameBg()), rad)
  local bs = ImGui.GetStyleVar(ctx, ImGui.StyleVar_FrameBorderSize())
  if bs > 0 then ImGui.DrawList_AddRect(dl, x1, y1, x2, y2, ImGui.GetColor(ctx, ImGui.Col_Border()), rad, 0, bs) end
  ImGui.PushClipRect(ctx, x1 + px, y1 + 1, x2 - px, y2 - 1, true)
  ImGui.DrawList_AddTextEx(dl, nil, ImGui.GetFontSize(ctx), x1 + px, y1 + py, ImGui.GetColor(ctx, ImGui.Col_Text()), text, opts.h and w - px * 2 or 0)
  ImGui.PopClipRect(ctx)
  if clicked then FUNC.text_open(text, x1 + 1, y1 + 1, x2 - 1, y2 - 1, on_save, {line = not opts.h, win = opts.win}) end
  return false
end

-- 存回 cue 的 Notes -- write the result back into the cues' notes
local function notes_save(ids)
  return function(text)
    for _, id in ipairs(ids) do
      local _, cue = FUNC.find_id(id)
      if cue then cue.notes = cue.type == "SPACER" and text:gsub("\n+", " ") or text end  -- SPACER 只有一行 -- a spacer is one line
    end
    FUNC.save_cues()
  end
end

-- 表格裡雙擊 Name：Return 存、Tab 存完跳下一列 -- double-click a name in the table: Return saves, Tab saves and goes to the next row
function FUNC.name_edit_row(ci, x1, y1, x2, y2)
  local id = cues[ci].id
  local ok = FUNC.text_open(cues[ci].name, x1, y1, x2, y2, function(text, how)
    local i, c = FUNC.find_id(id); if not c then return end
    c.name = text; FUNC.save_cues()
    local n = how == "tab" and FUNC.next_edit_row(i)
    if n and cues[n] then popup.name_next = {id = cues[n].id, t = reaper.time_precise()}; FUNC.sel1(n) end  -- 那一列畫出來時就會打開 -- opens when that row is drawn
  end, {line = true})
  if not ok then FUNC.start_ie(ci, "name", cues[ci].name) end
end

-- 表格裡雙擊 Notes（或 SPACER）：單行框剛好蓋住那一格；已有多行內容才開大框 -- double-click in the table: a one-line field over the cell; multi-line notes get the full box
function FUNC.notes_edit_row(ci, x1, y1, x2, y2)
  local c = cues[ci]
  local text = c.notes or ""
  local ok
  if c.type ~= "SPACER" and text:find("\n") then
    local h = FUNC.sz(120)
    local bx1 = math.max(tbl.x1, math.min(x1, tbl.x2 - FUNC.sz(320)))
    local _, wy = ImGui.GetWindowPos(ctx)
    local by1 = math.max(wy, math.min(y1, wy + ImGui.GetWindowHeight(ctx) - h))
    ok = FUNC.text_open(text, bx1, by1, tbl.x2, by1 + h, notes_save({c.id}))
  else
    ok = FUNC.text_open(text, x1, y1, x2, y2, notes_save({c.id}), {line = true})
  end
  if not ok then FUNC.start_ie(ci, "notes", text) end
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
          FUNC.text_open(not multi and (c.notes or "") or "", dx1, dy1, dx2, dy2, notes_save(ids))
        end
end
