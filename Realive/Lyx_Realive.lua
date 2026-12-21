-- ==========================================================================
-- Realive v0.96 - QLab-style Show Controller for REAPER
-- CF_Preview Engine + ReaImGui + Lyx + Claude(<< YOU ARE AWESOME)
-- ==========================================================================
--[[
@changelog
  [New] Sample-accurate Auto-Go: chained cues, groups, loops, fades, pre-/post-waits and changed rates start exactly on time, independent of the buffer size
  [New] Automation curves work again: Opt + drag a segment to bend it
  [Fix] Trimmed cues end exactly at the trim point; no gap or overlap between chained cues and loop rounds
  [Fix] A cue with a changed rate and a trimmed start played from the wrong position
  [Fix] Changing the rate during playback no longer makes the sound jump
  [Fix] Switching a wait or fade from Time to BPM now moves it onto the beat shown
  [Fix] A FADE cue always takes its full time, also when its target ends earlier
  [Fix] Safe mode after a quick Opt + click on an automation segment, or when the cue changed during a drag
  [Fix] Errors when the window is resized or scaled very small
  [Improve] Much lighter with long cue lists: only visible rows are drawn
  [Improve] macOS: Chinese / Japanese input works in every text field (cue names, spacers, notes, show and theme names, output aliases, MIDI item names)
  [Improve] The mouse wheel speed setting now applies to every drop-down list, menu and window
  [Improve] Shift + wheel over a fully zoomed-out waveform scrolls the edit panel sideways
  [Improve] Plug-in automation stays inside the plug-in's own range and is sent only when it changes
  [Improve] After a window error, panels close first so the cue list and GO stay available
]]

version = 0.96

---------------------------------------------------------------------
-- DE-BUG
---------------------------------------------------------------------
function msg(message,detail,solo,symbol)

    if solo then reaper.ClearConsole() solo=nil end

    symbol=symbol or "\n"

    detail=(type(detail)=="number" and detail<=3 and detail) or 1

    if  detail<=0 then return end

    if  type(message)=="table" then

        function printTable(tbl, indent)
            if  not indent then indent = 0 end
            for k, v in pairs(tbl) do
                local Type=(detail>1 and type(v).." - ") or ""
                formatting = string.rep("     ", indent)
                if  type(v) == "table" then
                    reaper.ShowConsoleMsg(formatting.."{"..k.."}: ".."\n")
                    printTable(v, indent+1)
                else
                    reaper.ShowConsoleMsg(formatting.."["..k.."]: "..Type..tostring(v).."\n")
                end
            end
        end

        printTable(message)
        return
    else
        local fun={function(x) return ((type(x)=="number" and x%1~=0) and string.format("%.3f",x)) or tostring(x) end,
        type,
        function(x) return string.len(tostring(x)) end
    }
        for i=1,detail do
            if i>1 then
                reaper.ShowConsoleMsg("|")
            end
            reaper.ShowConsoleMsg(fun[i](message))
        end
        reaper.ShowConsoleMsg(symbol)
    end
end

---------------------------------------------------------------------
-- EXT STATE KEYS
---------------------------------------------------------------------
EXT = {
    PREFS   = "Realive_Prefs",
    SECTION = "Realive_Controller",
    KEY     = "CueListData",
    SHOWS   = "Realive_Shows"
}

---------------------------------------------------------------------
-- 0. DEPS
---------------------------------------------------------------------
if not reaper.ImGui_CreateContext then
  reaper.MB("NEED ReaImGui !","ReaImGui is not install in reaper ",0); return end
if not reaper.CF_CreatePreview then
  reaper.MB("NEED SWS Extension !","SWS Extension is not install in reaper",0); return end

FUNC = {}

---------------------------------------------------------------------
-- 1. IMGUI
---------------------------------------------------------------------
ImGui = {}
setmetatable(ImGui,{__index=function(_,k) return reaper["ImGui_"..k] end})
-- 寬或高剛好是 0 時 ReaImGui 會直接報錯（視窗縮很小、欄位被擠到沒寬度）：統一補成 1px
-- ReaImGui raises an error for a zero-sized InvisibleButton (tiny window, squeezed column): use 1 px instead
function ImGui.InvisibleButton(c, id, w, h, flags)
  return reaper.ImGui_InvisibleButton(c, id, w == 0 and 1 or w, h == 0 and 1 or h, flags)
end
-- 建立（或重建）ImGui 視窗環境。畫面繪製出錯時會重建一份乾淨的，見 main_loop
-- create (or re-create) the ImGui context. After a drawing error a clean one is built again, see main_loop
local function make_ctx()
  ctx = ImGui.CreateContext("Realive")
  local flags = ImGui.GetConfigVar(ctx, ImGui.ConfigVar_Flags())
  flags = flags  &~ ImGui.ConfigFlags_NavEnableKeyboard()
  ImGui.SetConfigVar(ctx, ImGui.ConfigVar_Flags(), flags)
  -- 只允許從標題列拖曳視窗 -- only allow window dragging from title bar
  ImGui.SetConfigVar(ctx, ImGui.ConfigVar_WindowsMoveFromTitleBarOnly(), 1)
  if FONT then ImGui.Attach(ctx,FONT); ImGui.Attach(ctx,FONT_B); ImGui.Attach(ctx,FONT_MONO); ImGui.Attach(ctx,FONT_NOTE) end
end
make_ctx()

-- 介面字型：macOS 系統字型（SF Pro）；中文由系統自動補蘋方。看起來不對就把這行改回 "sans-serif"
-- UI font: macOS system font (SF Pro), CJK falls back to PingFang. If it renders wrong, set back to "sans-serif"
local UI_FONT = ".AppleSystemUIFont"
FONT = ImGui.CreateFont(UI_FONT)
-- 粗體不用系統字型：ReaImGui 載入它的粗體時，0 3 5 6 8 9 會變小 -- not the system font: ReaImGui draws its bold 0 3 5 6 8 9 too small
FONT_B = ImGui.CreateFont("Helvetica Neue",ImGui.FontFlags_Bold())
-- 數字欄：Helvetica Neue 的數字本身等寬，對齊不跳動又不像工程字型 -- tabular digits without the terminal look
FONT_MONO = ImGui.CreateFont("Helvetica Neue")
-- SMuFL音符字體：檢查檔案存在再載入，fallback到sans-serif -- music notation font with fallback
local leland_path = "/Library/Fonts/Leland.otf"
local leland_f = io.open(leland_path, "r")
if leland_f then leland_f:close(); FONT_NOTE = ImGui.CreateFontFromFile(leland_path)
else FONT_NOTE = ImGui.CreateFont("sans-serif") end
ImGui.Attach(ctx,FONT); ImGui.Attach(ctx,FONT_B); ImGui.Attach(ctx,FONT_MONO); ImGui.Attach(ctx,FONT_NOTE)

---------------------------------------------------------------------
-- LOAD SRC FILES
---------------------------------------------------------------------
local info = debug.getinfo(1, "S")
local SCRIPT_DIR = info.source:match("@(.+[/\\])") or ""

dofile(SCRIPT_DIR .. "src/config.lua")
dofile(SCRIPT_DIR .. "src/state.lua")
dofile(SCRIPT_DIR .. "src/engine.lua")
dofile(SCRIPT_DIR .. "src/cue.lua")
dofile(SCRIPT_DIR .. "src/ahead.lua")
dofile(SCRIPT_DIR .. "src/midi.lua")
dofile(SCRIPT_DIR .. "src/midi_editor.lua")
dofile(SCRIPT_DIR .. "src/io.lua")
dofile(SCRIPT_DIR .. "src/ui_interact.lua")
dofile(SCRIPT_DIR .. "src/ui_table.lua")
dofile(SCRIPT_DIR .. "src/ui_bars.lua")
dofile(SCRIPT_DIR .. "src/ui_popups.lua")
dofile(SCRIPT_DIR .. "src/ui_edit.lua")
dofile(SCRIPT_DIR .. "src/ui_edit_basic.lua")
dofile(SCRIPT_DIR .. "src/ui_edit_note.lua")
dofile(SCRIPT_DIR .. "src/ui_edit_waveform.lua")
dofile(SCRIPT_DIR .. "src/ui_edit_route.lua")
dofile(SCRIPT_DIR .. "src/ui_edit_meter.lua")
dofile(SCRIPT_DIR .. "src/waveform.lua")
dofile(SCRIPT_DIR .. "src/envelope.lua")
FUNC.update_env_bounds()  -- sync ENV_MIN/MAX_DB with prefs after envelope.lua loaded
dofile(SCRIPT_DIR .. "src/keys.lua")
dofile(SCRIPT_DIR .. "src/cleanup.lua")

---------------------------------------------------------------------
-- 22. MAIN LOOP
---------------------------------------------------------------------
-- 引擎部分（不畫任何東西）：專案切換偵測 + 計時器/淡出/播完偵測/envelope
-- engine part (draws nothing): project-switch detection + timers / fades / end detection / envelopes
local function engine_frame()
  -- 偵測 REAPER project 切換：自動儲存(含timestamp備份)+重新載入 -- detect project switch: auto-save with timestamp + reload
  local cur_proj = reaper.EnumProjects(-1)
  if _last_proj and cur_proj ~= _last_proj then
    FUNC.hard_stop_all()       -- 停止所有播放 + 還原軌道/MIDI（還到原本的專案）-- stop everything + restore tracks/MIDI (into the project they belong to)
    -- 舊專案的偏好存回舊專案；舊專案已關閉就只存全域的 -- old project's prefs go back into the old project; if it was closed, only global prefs are saved
    local old_ok = reaper.ValidatePtr2 and reaper.ValidatePtr2(0, _last_proj, "ReaProject*")
    FUNC.save_prefs(old_ok and _last_proj or false)
    -- 比對快照決定是否備份：序列化不同才存 -- only auto-backup if data actually changed
    local cur_serial = {}; for _,c in ipairs(cues) do cur_serial[#cur_serial+1] = FUNC.c2s(c) end
    local cur_str = table.concat(cur_serial, "\n")
    if cur_str ~= _proj_snapshot then
      FUNC.auto_save_timestamp()
    end
    -- 清除所有runtime狀態 -- clear ALL runtime state for clean switch
    track_warns = {}
    collapsed_groups = {}
    active_fades = {}; active_timers = {}; active_previews = {}
    paused_cues = {}; cancelled_fades = {}; soft_kill = {}
    selected = {}; last_click = 0; next_go = 0; next_go_hidden = false
    ie = {active=false,row=0,col="",buf="",t=0}
    popup.alerts = false; alert_ignored = {}; popup.trim = false; popup.fade_edit = false
    popup.settings = false; popup.save = false; popup.load = false; popup.shortcuts = false
    dur_cache = {}; id_map = {}
    -- _realive_tracks 是 project-specific GUID 集合，切 project 必須清 -- per-project, must reset
    _realive_tracks = {}
    -- 拖曳/marquee/envelope 等暫態：切 project 卡在中途會操作不存在的 ci -- transient drags
    drag = {src_ci=nil,cue_id=nil,backup=nil,multi=false,block_n=1,click_off=0,pending_desel_ci=nil,vol_ci=nil}
    marquee_state = {}
    fx_env_drag = {}; fx_env_pending = nil;
    if wf_handle then wf_handle.dragging = nil end
    if FUNC.wf_sel_clear then FUNC.wf_sel_clear() end
    if env_drag then
      env_drag.active=false; env_drag.pt_idx=nil; env_drag.edit_idx=nil
      env_drag.lock=nil; env_drag.marquee=false; env_drag.sel={}
    end
    -- 載入新project的cues和per-project設定 -- load new project's cues + per-project prefs
    FUNC.load_prefs()  -- 重新載入per-project prefs -- reload per-project prefs
    FUNC.update_env_bounds()  -- sync ENV_MIN/MAX_DB
    FUNC.load_cues()
    _scroll_to_next_go = true  -- project 切換後重新對齊
    dirty = false
    selected = {}
    if next_go < 1 and #cues > 0 then next_go = 1 end
    if next_go >= 1 then FUNC.sel1(next_go) end
    -- 記錄新project的快照 -- snapshot new project's data for next switch comparison
    local new_serial = {}; for _,c in ipairs(cues) do new_serial[#new_serial+1] = FUNC.c2s(c) end
    _proj_snapshot = table.concat(new_serial, "\n")
  end
  _last_proj = cur_proj
  FUNC.engine_tick()
end

-- 出錯橫幅：最近 15 秒內有錯誤就顯示一行紅字（程式仍在運作）-- fault banner: one red line while an error happened in the last 15 s (the script keeps running)
local function draw_fault_banner()
  if not fault.msg or reaper.time_precise() - fault.t > 15 then return end
  ImGui.TextColored(ctx, FUNC.rgba(255, 90, 90, 255),
    string.format("Internal error #%d in %s - ReaLive keeps running. Details: REAPER console (View > Show console).", fault.n, fault.where or "?"))
  ImGui.SameLine(ctx)
  if ImGui.SmallButton(ctx, "Dismiss##fault") then fault.msg = nil end
end

-- 畫面部分：回傳視窗是否仍開著 -- UI part: returns whether the window is still open
local function ui_frame()
  -- ═══ v2 全域樣式（顏色來自 config.lua 的 C token）═══ -- v2 global style (colors from C tokens)
  local STYLE_COLS = {
    {ImGui.Col_WindowBg(), C.bg},
    {ImGui.Col_ChildBg(), 0},
    {ImGui.Col_PopupBg(), C.chrome},
    {ImGui.Col_FrameBg(), C.field},
    {ImGui.Col_FrameBgHovered(), C.btn},
    {ImGui.Col_FrameBgActive(), C.btn_h},
    {ImGui.Col_Button(), C.btn},
    {ImGui.Col_ButtonHovered(), C.btn_h},
    {ImGui.Col_ButtonActive(), C.btn_a},
    {ImGui.Col_Header(), C.primary_soft},
    {ImGui.Col_HeaderHovered(), C.ghost_h},
    {ImGui.Col_HeaderActive(), C.primary_soft},
    {ImGui.Col_CheckMark(), C.primary_hi},
    {ImGui.Col_SliderGrab(), C.knob},
    {ImGui.Col_SliderGrabActive(), C.knob},
    {ImGui.Col_TableHeaderBg(), C.header},
    {ImGui.Col_TableRowBg(), C.row},
    {ImGui.Col_TableRowBgAlt(), C.row_a},
    {ImGui.Col_Separator(), C.line},
    {ImGui.Col_TableBorderStrong(), C.line},
    {ImGui.Col_TableBorderLight(), C.line},
    {ImGui.Col_Border(), C.line2},
    {ImGui.Col_Text(), C.text},
    {ImGui.Col_TextDisabled(), C.dim},
    {ImGui.Col_TitleBg(), C.title_bg},        -- 標題列最深，跟工具列、底部狀態列分層 -- darkest; distinct from toolbar & status bar
    {ImGui.Col_TitleBgActive(), C.title_bg},
    {ImGui.Col_TitleBgCollapsed(), C.gold},  -- 摺疊時金色標題列 -- gold collapsed title
    {ImGui.Col_ScrollbarBg(), 0},
    {ImGui.Col_ScrollbarGrab(), FUNC.rgba(255,255,255,40)},
    {ImGui.Col_ScrollbarGrabHovered(), FUNC.rgba(255,255,255,70)},
    {ImGui.Col_ScrollbarGrabActive(), FUNC.rgba(255,255,255,90)},
    {ImGui.Col_TextSelectedBg(), C.primary_soft},
  }
  for _, sc in ipairs(STYLE_COLS) do ImGui.PushStyleColor(ctx, sc[1], sc[2]) end
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowRounding(), FUNC.rad("l"))
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameRounding(), FUNC.rad("s"))   -- 輸入框/按鈕 4px -- fields & buttons
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_GrabRounding(), FUNC.rad("s"))
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_PopupRounding(), FUNC.rad("m"))
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ScrollbarRounding(), FUNC.rad("m"))
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ScrollbarSize(), FUNC.sz(9))       -- 細捲軸（macOS 感）-- slim scrollbar
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowBorderSize(), 0)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_PopupBorderSize(), 1)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameBorderSize(), 1)  -- 輸入框/勾選框細外框 -- hairline on fields & checkboxes
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding(), 6, 6)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_GrabMinSize(), FUNC.sz(FADER_KNOB_H))  -- 橫向滑桿把手跟 fader / trim 同寬 -- slider grab as slim as fader / trim

  local modal_open = popup.settings or popup.save or popup.load or popup.reset_mode
  ImGui.PushFont(ctx, FONT, FUNC.sz(15))
  ImGui.SetNextWindowSize(ctx, FUNC.sz(1200), FUNC.sz(660), ImGui.Cond_FirstUseEver())
  local window_flags = ImGui.WindowFlags_NoScrollbar() | ImGui.WindowFlags_NoScrollWithMouse()
  -- reset mode或滑鼠仍按住時完全鎖定（含標題列） -- lock window completely during reset mode
  if popup.reset_mode or popup.reset_mouse_hold then
    window_flags = window_flags | ImGui.WindowFlags_NoMove()
  end
  -- 標題列：project name放進window title確保收合也顯示 -- include project name in window title for collapsed visibility
  local proj_name = reaper.GetProjectName(0)
  if proj_name ~= "" then proj_name = proj_name:gsub("%.[^%.]+$", "") else proj_name = "Untitled" end
  local sname = (show_name ~= "") and show_name or "Unsaved"
  local modified = dirty and " [modified]" or ""
  local win_title = "Realive v" .. version .. "###Realive"
  -- title bar文字固定色，不跟C.text變動；收合時標題列亮橘色更醒目 -- fixed title text color; orange title bar when collapsed
  ImGui.PushStyleColor(ctx, ImGui.Col_Text(), FUNC.rgba(180,180,190,255))
  local vis, op = ImGui.Begin(ctx, win_title, true, window_flags)
  ImGui.PopStyleColor(ctx, 1)
  -- 視窗有焦點時攔截REAPER全域快捷鍵，避免衝突（含所有popup視窗）-- capture keyboard when any Realive window focused
  if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_AnyWindow()) then
    ImGui.SetNextFrameWantCaptureKeyboard(ctx, true)
  end
  if not vis then
    -- 收合時用ForegroundDrawList畫亮橘色標題列背景 -- bright orange title bar when collapsed
    local wx, wy = ImGui.GetWindowPos(ctx)
    local ww, wh = ImGui.GetWindowSize(ctx)
    local col_dl = ImGui.GetForegroundDrawList(ctx)
    ImGui.PushFont(ctx, FONT_B, FUNC.sz(15))
    local ct_txt = "Realive  |  " .. proj_name .. "  -  " .. sname .. modified
    local ct_tw, ct_th = ImGui.CalcTextSize(ctx, ct_txt, 0, 0)
    local pad = FUNC.sz(20)
    local draw_w = math.max(ww, ct_tw + pad * 2)  -- 確保橘色bar至少跟文字一樣寬 -- ensure bar is wide enough for text
    ImGui.DrawList_AddRectFilled(col_dl, wx, wy, wx + draw_w, wy + wh, FUNC.rgba(220, 140, 40, 200), 6)
    local ct_x = wx + (draw_w - ct_tw) * 0.5
    local ct_y = wy + (wh - ct_th) * 0.5
    ImGui.DrawList_AddTextEx(col_dl, FONT_B, FUNC.sz(15), ct_x, ct_y, FUNC.rgba(255, 255, 255, 255), ct_txt)
    ImGui.PopFont(ctx)
  end
  -- 標題列project name居中（展開時用ForegroundDrawList覆蓋，收合時靠原生title顯示）-- centered title overlay (expanded only)
  local title_center_text = proj_name .. "  -  " .. sname .. modified
  if vis then
    -- 展開時標題列居中覆蓋 -- centered title overlay when expanded
    local wx, wy = ImGui.GetWindowPos(ctx)
    local ww, _ = ImGui.GetWindowSize(ctx)
    local title_dl = ImGui.GetForegroundDrawList(ctx)
    local tc_tw, tc_th = ImGui.CalcTextSize(ctx, title_center_text, 0, 0)
    local tc_x = wx + (ww - tc_tw) * 0.5
    local _, cs_y = ImGui.GetCursorStartPos(ctx)
    local tb_h = cs_y - 6
    local tc_y = wy + (tb_h - tc_th) * 0.5
    local title_col = modal_open and FUNC.rgba(200,200,210,60) or FUNC.rgba(200,200,210,255)  -- modal時標題也dim -- dim title when modal
    ImGui.DrawList_AddTextEx(title_dl, FONT, FUNC.sz(15), tc_x, tc_y, title_col, title_center_text)
    FUNC.notes_poll(); FUNC.handle_keys(); FUNC.draw_toolbar(); draw_fault_banner(); ImGui.Spacing(ctx)
    -- column寬度共用：table永遠在同一個child裡 -- shared column widths via same child window
    local _, avail_h = ImGui.GetContentRegionAvail(ctx)
    local btm_h = FUNC.sz(56)
    local _, sp_y = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing())
    if popup.edit then
      local gap = FUNC.sz(4)
      local drag_h = FUNC.sz(6)  -- 拖曳區高度 -- drag handle height
      -- 扣掉 bottom bar + item spacings + gap + drag handle
      local content_h = avail_h - btm_h - sp_y * 4 - gap - drag_h
      -- edit 面板固定像素高：拖視窗大小時只有表格伸縮（舊存檔用比例換算一次）
      -- fixed-pixel edit height: resizing the window only grows/shrinks the table (legacy ratio converted once)
      local min_tbl = FUNC.sz(80)
      if (prefs.edit_px or 0) <= 0 then prefs.edit_px = math.floor(content_h * edit_ratio) end
      local edit_h = math.max(FUNC.sz(120), math.min(prefs.edit_px, content_h - min_tbl))
      local table_h = content_h - edit_h
      -- 上方：cue table -- top: cue table (always same child ID)
      if ImGui.BeginChild(ctx, "##cue_child", -1, table_h) then
        FUNC.draw_cue_table()
        ImGui.EndChild(ctx)
      end
      FUNC.handle_file_drop()
      -- 拖曳分隔條：滑鼠變雙箭頭可上下拖 -- drag separator for resizing edit panel
      ImGui.Dummy(ctx, 0, gap)
      local dx, dy = ImGui.GetCursorScreenPos(ctx)
      local dw = ImGui.GetContentRegionAvail(ctx)
      ImGui.InvisibleButton(ctx, "##edit_drag", dw, drag_h)
      local drag_hov = ImGui.IsItemHovered(ctx)
      local drag_act = ImGui.IsItemActive(ctx)
      if drag_hov or drag_act then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS()) end
      if drag_act then
        local _, mouse_dy = ImGui.GetMouseDelta(ctx)
        if mouse_dy ~= 0 then
          prefs.edit_px = math.floor(FUNC.clamp(edit_h - mouse_dy, FUNC.sz(120), content_h - min_tbl))
        end
        edit_drag = true
      elseif edit_drag then
        -- 拖曳結束，儲存高度比例 -- drag ended, persist height ratio
        edit_drag = false
        FUNC.save_prefs()
      end
      -- 分隔條視覺：hover/drag時亮色 -- separator visual feedback
      local sep_dl = ImGui.GetWindowDrawList(ctx)
      -- v2：平常只有一條細線；hover/拖曳時中間出現主色短把手 -- hairline; primary grip on hover/drag
      local my = dy + math.floor(drag_h / 2)
      ImGui.DrawList_AddLine(sep_dl, dx, my, dx + dw, my, C.line, 1)
      if drag_hov or drag_act then
        local gw = FUNC.sz(36)
        ImGui.DrawList_AddRectFilled(sep_dl, dx + dw/2 - gw/2, my - FUNC.sz(1.5), dx + dw/2 + gw/2, my + FUNC.sz(1.5), drag_act and C.primary_hi or C.line2, FUNC.sz(2))
      end
      -- 下方：edit panel -- bottom: edit panel
      -- C 稿做法：edit 底用最深底色，卡片明顯較亮。底色畫完立刻 Pop：
      -- 不然裡面每個區塊子視窗都會繼承這個不透明底色，把卡片整個蓋掉（之前卡片一直看不到的根因）
      -- mockup C: darkest base, lighter cards. Pop right after Begin, otherwise every nested section child
      -- inherits this opaque bg and paints over the cards (root cause of the invisible cards)
      ImGui.PushStyleColor(ctx, ImGui.Col_ChildBg(), C.edit_bg)
      local edit_open = ImGui.BeginChild(ctx, "##edit_child", -1, edit_h, ImGui.ChildFlags_None(), ImGui.WindowFlags_NoScrollbar() | ImGui.WindowFlags_NoScrollWithMouse())
      ImGui.PopStyleColor(ctx, 1)
      if edit_open then
        FUNC.draw_edit_panel_inline()
        ImGui.EndChild(ctx)
      end
    else
      -- 收合時也用同一個child ID，讓column寬度共用
      local table_h = avail_h - btm_h - sp_y
      if ImGui.BeginChild(ctx, "##cue_child", -1, table_h) then
        FUNC.draw_cue_table()
        ImGui.EndChild(ctx)
      end
      FUNC.handle_file_drop()
    end
    FUNC.draw_bottom()
    ImGui.End(ctx)
  end
  FUNC.draw_settings(); FUNC.draw_output_maps(); FUNC.draw_save_popup(); FUNC.draw_load_popup(); FUNC.draw_trim(); FUNC.draw_fade_edit(); FUNC.draw_alerts(); FUNC.draw_sel_paste_popup()

  ImGui.PopFont(ctx); ImGui.PopStyleVar(ctx, 11); ImGui.PopStyleColor(ctx, #STYLE_COLS)
  return op
end

-- 安全模式：正常畫面連續出錯 3 次時改畫這個極簡視窗。聲音、計時器照常；仍可 GO / PANIC。
-- safe mode: after 3 drawing errors in a row this minimal window replaces the normal one. Sound and timers carry on; GO / PANIC still work.
local ui_fail_streak = 0
local function fallback_frame()
  ImGui.SetNextWindowSize(ctx, 560, 0, ImGui.Cond_Always())
  local vis, op = ImGui.Begin(ctx, "ReaLive - safe mode###RealiveSafe", true)
  if vis then
    ImGui.TextWrapped(ctx, "The ReaLive window hit an error 3 times in a row and switched to safe mode. Sound and timers keep running.")
    ImGui.TextWrapped(ctx, (tostring(fault.msg or ""):match("^[^\n]*") or ""))
    ImGui.Spacing(ctx)
    if ImGui.Button(ctx, "GO (Space)") or ImGui.IsKeyPressed(ctx, ImGui.Key_Space(), false) then FUNC.go_next() end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "PANIC (Esc)") or ImGui.IsKeyPressed(ctx, ImGui.Key_Escape(), false) then FUNC.panic() end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "Try the normal window again") then ui_fail_streak = 0 end
    ImGui.End(ctx)
  end
  return op
end

local function quit()
  FUNC.shutdown_safe()   -- 停聲 + MIDI 收尾 + 還原軌道 + 還原 Anticipative FX -- stop sound, finish MIDI, restore tracks and Anticipative FX
  pcall(FUNC.save_cues)
end

-- 主迴圈：引擎與畫面分開保護。任何一邊出錯都不會讓腳本停掉：
--   引擎出錯 → 這一幀剩下的引擎工作略過，下一幀照常
--   畫面出錯 → 放掉進行中的操作、重建視窗環境再畫；連續 2 次關掉面板只留主畫面；連續 3 次進安全模式
-- main loop: engine and UI are guarded separately, so an error in either one cannot kill the script:
--   engine error → the rest of this frame's engine work is skipped, next frame runs as usual
--   UI error     → drop the current drag/edit and rebuild the ImGui context; 2 in a row closes the panels; 3 in a row is safe mode
function main_loop()
  local want_quit = false
  pcall(function()
    want_quit = ImGui.IsKeyPressed(ctx, ImGui.Key_Q()) and ImGui.IsKeyDown(ctx, ImGui.Mod_Shift()) and ImGui.IsKeyDown(ctx, ImGui.Mod_Super())
  end)
  if want_quit then quit(); return end

  FUNC.safe_frame(engine_frame, "engine")

  local keep = true
  if ui_fail_streak < 3 then
    if FUNC.safe_frame(function() keep = ui_frame() end, "window") then ui_fail_streak = 0
    else ui_fail_streak = ui_fail_streak + 1; pcall(FUNC.ui_recover, ui_fail_streak); pcall(make_ctx) end
  elseif not FUNC.safe_frame(function() keep = fallback_frame() end, "safe-mode window") then
    quit(); return  -- 連安全模式都畫不出來：乾淨收尾後結束 -- even safe mode cannot draw: clean up and end
  end
  FUNC.safe_frame(FUNC.ahead_refresh, "engine")  -- 剛才在畫面上按了 Kill / 改了 cue：不再成立的提前起播立刻取消 -- drop early starts the user just made obsolete
  if keep then reaper.defer(main_loop) else quit() end
end

---------------------------------------------------------------------
-- Anticipative FX 暫存/還原：Realive 開啟時關閉（避免播放延遲），關閉時還原
-- workrender bit &1 = Anticipative FX on/off (Reaper-ConfigVariables-Documentation.txt:6818)
---------------------------------------------------------------------
local _afx_orig = nil
function FUNC.afx_stash_and_disable()
  if _afx_orig ~= nil then return end  -- 已 stash 過 -- already stashed
  if not reaper.SNM_GetIntConfigVar then return end  -- SWS 未安裝就跳過 -- SWS missing: skip
  _afx_orig = reaper.SNM_GetIntConfigVar("workrender", -1)
  if _afx_orig < 0 then _afx_orig = nil; return end
  if (_afx_orig & 1) ~= 0 then  -- 目前是開的才需關 -- only clear if currently on
    reaper.SNM_SetIntConfigVar("workrender", _afx_orig & (~1))
  end
end
function FUNC.afx_restore()
  if _afx_orig == nil then return end
  if reaper.SNM_SetIntConfigVar then reaper.SNM_SetIntConfigVar("workrender", _afx_orig) end
  _afx_orig = nil
end

---------------------------------------------------------------------
-- 23. INIT
---------------------------------------------------------------------
reaper.ClearConsole()

FUNC.load_cues()
_scroll_to_next_go = true  -- 啟動後 scroll 到 next_go
do -- Restore group color index from existing GROUP cues
  local grp_cc_idx = FUNC.get_grp_cc_idx()
  for _,c in ipairs(cues) do
    if c.type=="GROUP" and c.cue_color and c.cue_color~=0 then
      for idx,cc in ipairs(CUE_COLORS) do
        if cc.val==c.cue_color and idx>grp_cc_idx then grp_cc_idx=idx end
      end
    end
  end
  FUNC.set_grp_cc_idx(grp_cc_idx)
end
if next_go < 1 and #cues > 0 then next_go = 1 end
if next_go >= 1 then FUNC.sel1(next_go) end
_last_proj = reaper.EnumProjects(-1)  -- 記錄初始 project pointer
do local s={}; for _,c in ipairs(cues) do s[#s+1]=FUNC.c2s(c) end; _proj_snapshot=table.concat(s,"\n") end  -- 初始快照

FUNC.afx_stash_and_disable()
reaper.atexit(function() FUNC.shutdown_safe() end)  -- 保險：腳本以任何方式結束都會停聲並還原（可重複執行）-- safety net: however the script ends, stop sound and restore (safe to run twice)
reaper.defer(main_loop)
