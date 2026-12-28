-- Widgets: colours, fonts, buttons, sliders, number fields, icons. Follows the ReaLive look
local I = require("imgui")("0.10")
local U = { s = 1, I = I }
local floor, max, min, abs = math.floor, math.max, math.min, math.abs

function U.sz(v) return floor(v * U.s + .5) end
local sz = U.sz

-- ── colours 0xRRGGBBAA ───────────────────────────────

local function mix(a, b, t)
  local function m(s) local x, y = a >> s & 255, b >> s & 255 return floor(x + (y - x) * t + .5) << s end
  return m(24) | m(16) | m(8) | (a & 255)
end
local function alpha(c, a) return c & 0xFFFFFF00 | floor(max(0, min(255, a))) end
U.mix, U.alpha = mix, alpha

U.THEMES = {
  { name = "Native Dark", bg = 0x1E1E21, panel = 0x2A2A2E, row = 0x232327, field = 0x18181B, btn = 0x3A3A3F, card = 0x2B2B30, border = 0x434348,
    accent = 0x208A84, text = 0xEDEDEF, dim = 0x9A9AA0, gold = 0xF5A623, danger = 0xD9472F, wf = 0x52BFB4 },
  { name = "Deep Lagoon", bg = 0x13282C, panel = 0x1A353A, row = 0x162E32, field = 0x0E1F22, btn = 0x23484D, card = 0x1D3D42, border = 0x365459,
    accent = 0x178297, text = 0xEEF2F2, dim = 0x9DB2B4, gold = 0xF5A623, danger = 0xD9472F, wf = 0x52C4CE },
  { name = "Lyx Global" },
}

-- the shared Lyx theme, only when _Lyx_Theme is installed
local lyx
do
  local dir = debug.getinfo(1, "S").source:match("@?(.*[/\\])") or ""
  local f = io.open(dir .. "../../_lib/_Lyx_Theme.lua", "r")
  if f then
    f:close()
    local ok, t = pcall(dofile, dir .. "../../_lib/_Lyx_Theme.lua")
    lyx = ok and t or nil
  end
  if not lyx then U.THEMES[3] = nil end
end
function U.theme_changed() return lyx and U.theme == 3 and lyx.changed and lyx.changed() end

function U.set_theme(k)
  k = U.THEMES[k] and k or 1
  U.theme = k
  local p = U.THEMES[k]
  if k == 3 then
    local t = lyx.get()
    local c = t.colors
    local function m(a, b, x) return mix(a << 8, b << 8, x) >> 8 end
    -- light themes work too: "brighter" means towards the text colour
    p = { bg = c.bg, panel = m(c.bg, c.text, .06), row = m(c.bg, c.text, .03), field = m(c.bg, 0, .2), btn = m(c.bg, c.text, .14), card = m(c.bg, c.text, .07),
      border = m(c.bg, c.text, .2), accent = c.accent, text = c.text, dim = m(c.text, c.bg, .4), gold = 0xF5A623, danger = 0xD9472F, wf = c.subtitle }
  end
  local C = {}
  for n, v in pairs(p) do if n ~= "name" then C[n] = v << 8 | 255 end end
  local W, K = 0xFFFFFFFF, 0x000000FF
  C.white = W
  C.line, C.line2 = alpha(W, 22), alpha(W, 40)
  C.seg = mix(C.panel, K, .18)
  C.btn_h, C.btn_a = mix(C.btn, W, .08), mix(C.btn, W, .15)
  C.ghost_h, C.ghost_a = alpha(W, 18), alpha(W, 30)
  C.primary, C.primary_h, C.primary_hi = C.accent, mix(C.accent, W, .12), mix(C.accent, W, .28)
  C.primary_soft = alpha(mix(C.accent, W, .10), 110)
  C.card_hdr = mix(C.card, W, .07)
  C.title_bg = mix(C.bg, K, .35)
  C.status = mix(mix(C.panel, W, .05), C.accent, .10)
  C.gold_h, C.gold_soft = mix(C.gold, W, .18), alpha(C.gold, 56)
  C.danger_h = mix(C.danger, W, .12)
  C.knob = 0xF2F2F4FF
  C.ink = 0x141416FF
  C.playhead = alpha(W, 190)
  C.faint = mix(C.dim, C.bg, .45)
  -- one identity colour per lane
  C.lane = { 0x3FB5B0FF, 0xE0AE45FF, 0x9A80E0FF, 0x5B8FE6FF }
  for slot = 1, 4 do C.lane[slot + 4] = C.lane[slot] end -- a CC takes the colour of the lane it is in
  C.lane_name = { "Pitch", "Pressure", "Timbre", "Velocity" }
  -- ribbons: CC74 low to high = teal to violet
  C.tint, C.tint_sel = { n = 24 }, {}
  local a, b = 0x2E9C9AFF, 0xA07BF0FF
  for i = 0, 24 do
    local t = i / 24
    local v = t < .5 and mix(a, 0x5C86D8FF, t * 2) or mix(0x5C86D8FF, b, t * 2 - 1)
    C.tint[i], C.tint_sel[i] = v, mix(v, W, .34)
  end
  -- the other colour modes
  C.chan = {}
  for i = 0, 15 do
    local h = i * .381966 % 1 * 6
    local function f(n) local q = (n + h) % 6 return floor(255 * (.74 - .42 * max(0, min(1, min(q, 4 - q))) + .1)) end
    C.chan[i] = f(5) << 24 | f(3) << 16 | f(1) << 8 | 255
  end
  C.black_row, C.scale_off = alpha(K, 42), alpha(K, 60)
  C.grid, C.beat, C.bar, C.octave = alpha(W, 10), alpha(W, 20), alpha(W, 44), alpha(W, 26)
  C.slot, C.slot_sel = alpha(W, 13), alpha(C.primary_hi, 62)
  C.mute, C.mute_fill = mix(C.dim, C.bg, .16), mix(C.bg, C.dim, .12) -- a muted note: frame and inside
  U.C = C
  return C
end

-- ── fonts and window style ───────────────────

function U.new_context(name)
  local ctx = I.CreateContext(name)
  I.SetConfigVar(ctx, I.ConfigVar_Flags, I.GetConfigVar(ctx, I.ConfigVar_Flags) & ~I.ConfigFlags_NavEnableKeyboard)
  I.SetConfigVar(ctx, I.ConfigVar_WindowsMoveFromTitleBarOnly, 1)
  local mac = reaper.GetOS():match("OSX") or reaper.GetOS():match("macOS")
  U.mac = mac ~= nil
  U.font = I.CreateFont(mac and ".AppleSystemUIFont" or "sans-serif")
  U.bold = I.CreateFont(mac and "Helvetica Neue" or "sans-serif", I.FontFlags_Bold)
  U.mono = I.CreateFont(mac and "Helvetica Neue" or "sans-serif")
  for _, f in ipairs({ U.font, U.bold, U.mono }) do I.Attach(ctx, f) end
  U.ctx = ctx
  return ctx
end

local STYLE = {
  { "Col_WindowBg", "bg" }, { "Col_ChildBg", 0 }, { "Col_PopupBg", "panel" }, { "Col_FrameBg", "field" }, { "Col_FrameBgHovered", "btn" },
  { "Col_FrameBgActive", "btn_h" }, { "Col_Button", "btn" }, { "Col_ButtonHovered", "btn_h" }, { "Col_ButtonActive", "btn_a" },
  { "Col_Header", "primary_soft" }, { "Col_HeaderHovered", "ghost_a" }, { "Col_HeaderActive", "primary_soft" }, { "Col_CheckMark", "primary_hi" },
  { "Col_SliderGrab", "knob" }, { "Col_SliderGrabActive", "knob" }, { "Col_Separator", "line" }, { "Col_Border", "line2" }, { "Col_Text", "text" },
  { "Col_TextDisabled", "dim" }, { "Col_TitleBg", "title_bg" }, { "Col_TitleBgActive", "title_bg" }, { "Col_TitleBgCollapsed", "title_bg" },
  { "Col_ScrollbarBg", 0 }, { "Col_ScrollbarGrab", "line2" }, { "Col_ScrollbarGrabHovered", "ghost_a" }, { "Col_ScrollbarGrabActive", "ghost_a" },
  { "Col_TextSelectedBg", "primary_soft" }, { "Col_ResizeGrip", 0 }, { "Col_ResizeGripHovered", "ghost_a" }, { "Col_ResizeGripActive", "primary" },
}
function U.push_style()
  local ctx, C = U.ctx, U.C
  for _, e in ipairs(STYLE) do I.PushStyleColor(ctx, I[e[1]], C[e[2]] or 0) end
  local v = { WindowRounding = 10, FrameRounding = 4, GrabRounding = 4, PopupRounding = 6, ScrollbarRounding = 6, ScrollbarSize = 9, WindowBorderSize = 0, PopupBorderSize = 1, FrameBorderSize = 1, GrabMinSize = 8, ChildBorderSize = 0 }
  U.pushed = 3
  for k, x in pairs(v) do I.PushStyleVar(ctx, I["StyleVar_" .. k], k:find("Border") and x or sz(x)) U.pushed = U.pushed + 1 end
  I.PushStyleVar(ctx, I.StyleVar_WindowPadding, 0, 0)
  I.PushStyleVar(ctx, I.StyleVar_ItemSpacing, sz(6), sz(6))
  I.PushStyleVar(ctx, I.StyleVar_FramePadding, sz(7), sz(4))
  I.PushFont(ctx, U.font, sz(13))
end
function U.pop_style()
  I.PopFont(U.ctx)
  I.PopStyleVar(U.ctx, U.pushed)
  I.PopStyleColor(U.ctx, #STYLE)
end

-- a child is closed only if it really opened. Missing this is what crashed the original while resizing
function U.child(id, w, h, flags, f)
  if w < 1 or h < 1 then return end
  if I.BeginChild(U.ctx, id, w, h, 0, flags or 0) then
    local ok, err = xpcall(f, debug.traceback)
    I.EndChild(U.ctx)
    if not ok then error(err, 0) end
  end
end
local typing_now
function U.popup(id, f, pad)
  pad = pad or 8
  I.PushStyleVar(U.ctx, I.StyleVar_WindowPadding, sz(pad), sz(pad))
  local open = I.BeginPopup(U.ctx, id)
  I.PopStyleVar(U.ctx)
  if open then
    local busy = typing_now() -- Esc in a field only leaves the field
    local ok, err = xpcall(f, debug.traceback)
    if ok and not busy and not U.hold_popup and I.IsKeyPressed(U.ctx, I.Key_Escape, false) then I.CloseCurrentPopup(U.ctx) end
    I.EndPopup(U.ctx)
    if not ok then error(err, 0) end
  end
  return open
end

local widths, width_n = {}, 0
function U.text_w(t, font, size)
  font, size = font or U.font, size or sz(13)
  local by = widths[font] or {}
  widths[font] = by
  local key = size .. t
  local w = by[key]
  if not w then
    I.PushFont(U.ctx, font, size)
    w = I.CalcTextSize(U.ctx, t)
    I.PopFont(U.ctx)
    if width_n > 3000 then widths, width_n = {}, 0 else by[key], width_n = w, width_n + 1 end
  end
  return w
end
-- text centred on y
function U.text(dl, x, y, col, t, size, font, align)
  size = sz(size or 13)
  if align then x = x - U.text_w(t, font, size) * align end
  I.DrawList_AddTextEx(dl, font or U.font, size, floor(x + .5), floor(y - size * .58), col, t)
end

function U.tip(name, key, more, now) -- now: no widget, the caller decides when it shows
  local ctx, C = U.ctx, U.C
  if not now and not I.IsItemHovered(ctx, I.HoveredFlags_DelayShort | I.HoveredFlags_NoSharedDelay) then return end
  I.PushStyleVar(ctx, I.StyleVar_WindowPadding, sz(9), sz(6))
  if I.BeginTooltip(ctx) then
    I.Text(ctx, name)
    if key and key ~= "" then I.SameLine(ctx, 0, sz(10)) I.TextColored(ctx, C.dim, U.key_label(key)) end
    if more then
      I.PushTextWrapPos(ctx, sz(250))
      I.PushFont(ctx, U.font, sz(12))
      I.TextColored(ctx, C.dim, more)
      I.PopFont(ctx)
      I.PopTextWrapPos(ctx)
    end
    I.EndTooltip(ctx)
  end
  I.PopStyleVar(ctx)
end
-- "Cmd+Shift+Z" → ⌘⇧Z (Mac) or Ctrl+Shift+Z
local GLYPH = { LeftArrow = "←", RightArrow = "→", UpArrow = "↑", DownArrow = "↓", Equal = "=", Minus = "−", Comma = ",", Period = ".", Slash = "/", Semicolon = ";", Apostrophe = "'",
  LeftBracket = "[", RightBracket = "]", Backslash = "\\", GraveAccent = "`" }
function U.key_label(k)
  k = k:gsub("%a+$", GLYPH)
  if not U.mac then return (k:gsub("Cmd", "Ctrl"):gsub("Super", "Win")) end
  return (k:gsub("Super%+", "⌃"):gsub("Alt%+", "⌥"):gsub("Shift%+", "⇧"):gsub("Cmd%+", "⌘"))
end

-- ── icons ──────────────────────────────────────────────
-- strokes on a 16×16 grid
-- filled shapes go clockwise, the other way round their inner corners get filled in
local ICONS = {
  select = { { "f", 4, 2, 12.6, 9.6, 8.9, 9.6, 10.8, 13.2, 9, 14, 7, 10.3, 4, 13 } },
  note = { { "r", 1.5, 6, 11, 10.5, 2 }, { "l", 13, 2.5, 13, 6.5 }, { "l", 11, 4.5, 15, 4.5 } },
  pen = { { "l", 3, 13, 3.8, 9.8, 10.8, 2.8, 13.2, 5.2, 6.2, 12.2, 3, 13 }, { "l", 9.2, 4.4, 11.6, 6.8 } },
  curve = { { "l", 2.5, 12.5, 5, 12.2, 7, 10.5, 8, 8, 9, 5.5, 11, 3.8, 13.5, 3.5 }, { "d", 2.5, 12.5, 1.6 }, { "d", 13.5, 3.5, 1.6 } },
  smooth = { { "l", 1.5, 8, 2.8, 4, 4, 8, 5.2, 12, 6.5, 8, 7.6, 6, 8.8, 8, 10, 9.4, 11.2, 8, 14.5, 8 } },
  erase = { { "l", 6, 13, 2.5, 9.5, 8.8, 3.2, 13.2, 7.6, 7.8, 13, 6, 13 }, { "l", 5.6, 6.4, 10, 10.8 }, { "l", 6, 13, 13.5, 13 } },
  magnet = { { "l", 3.5, 3, 3.5, 8, 4.2, 10.4, 5.8, 12, 8, 12.6, 10.2, 12, 11.8, 10.4, 12.5, 8, 12.5, 3, 9.8, 3, 9.8, 8, 9, 9.6, 8, 10, 7, 9.6, 6.2, 8, 6.2, 3, 3.5, 3 }, { "l", 3.5, 5.6, 6.2, 5.6 }, { "l", 9.8, 5.6, 12.5, 5.6 } },
  speaker = { { "f", 2, 6, 4.8, 6, 8, 3, 8, 13, 4.8, 10, 2, 10 }, { "l", 10.3, 5.8, 11.3, 8, 10.3, 10.2 }, { "l", 12.3, 4, 14, 8, 12.3, 12 } },
  follow = { { "l", 5, 2, 5, 14 }, { "l", 7.5, 8, 14, 8 }, { "l", 11.2, 5.2, 14, 8, 11.2, 10.8 } },
  keys = { { "r", 1.5, 3.5, 14.5, 12.5, 1.5 }, { "l", 5.8, 8.5, 5.8, 12.5 }, { "l", 10.2, 8.5, 10.2, 12.5 }, { "f", 4.8, 3.5, 6.8, 3.5, 6.8, 8.5, 4.8, 8.5 }, { "f", 9.2, 3.5, 11.2, 3.5, 11.2, 8.5, 9.2, 8.5 } },
  perform = { { "c", 8, 8, 5.6 }, { "d", 8, 8, 3 } },
  panel = { { "r", 1.5, 3, 14.5, 13, 1.5 }, { "l", 10, 3, 10, 13 } },
  gear = { { "l", 2, 4.5, 14, 4.5 }, { "l", 2, 8, 14, 8 }, { "l", 2, 11.5, 14, 11.5 }, { "d", 10.5, 4.5, 1.9 }, { "d", 5, 8, 1.9 }, { "d", 9, 11.5, 1.9 } },
  close = { { "l", 4.5, 4.5, 11.5, 11.5 }, { "l", 11.5, 4.5, 4.5, 11.5 } },
  down = { { "l", 4.5, 6.5, 8, 10, 11.5, 6.5 } },
  right = { { "l", 6.5, 4.5, 10, 8, 6.5, 11.5 } },
  check = { { "l", 3.5, 8.3, 6.6, 11.4, 12.5, 5 } },
  eye = { { "l", 1.5, 8, 4, 5, 8, 3.6, 12, 5, 14.5, 8, 12, 11, 8, 12.4, 4, 11, 1.5, 8 }, { "d", 8, 8, 2 } },
  fit = { { "l", 2.5, 6, 2.5, 2.5, 6, 2.5 }, { "l", 10, 2.5, 13.5, 2.5, 13.5, 6 }, { "l", 13.5, 10, 13.5, 13.5, 10, 13.5 }, { "l", 6, 13.5, 2.5, 13.5, 2.5, 10 } },
  lock = { { "r", 3.5, 7, 12.5, 13.5, 1.5 }, { "l", 5.5, 7, 5.5, 4.6, 6.4, 3, 8, 2.4, 9.6, 3, 10.5, 4.6, 10.5, 7 } },
  later = { { "f", 6.5, 3.2, 14.5, 3.2, 14.5, 6, 6.5, 6 }, { "f", 6.5, 10, 11.5, 10, 11.5, 12.8, 6.5, 12.8 }, { "l", 3, 1.5, 3, 14.5 } },
  later_same = { { "f", 6, 6.6, 9.4, 6.6, 9.4, 9.4, 6, 9.4 }, { "f", 11, 6.6, 14.5, 6.6, 14.5, 9.4, 11, 9.4 }, { "l", 3, 1.5, 3, 14.5 } },
  target = { { "c", 8, 8, 5 }, { "l", 8, 1.5, 8, 5 }, { "l", 8, 11, 8, 14.5 }, { "l", 1.5, 8, 5, 8 }, { "l", 11, 8, 14.5, 8 } },
  drift = { { "l", 1.5, 10.5, 5, 6, 8, 6.4, 11, 9.8, 14.5, 5.5 } },
  wave = { { "l", 1.5, 8, 3, 4.6, 4.6, 4.6, 6.2, 8, 7.8, 11.4, 9.4, 11.4, 11, 8, 12.4, 4.8, 14.5, 4.6 } },
  press = { { "l", 8, 2.5, 8, 9 }, { "l", 5, 6.2, 8, 9.2, 11, 6.2 }, { "l", 3, 12.8, 13, 12.8 } },
  timbre = { { "l", 8, 2, 14, 8, 8, 14, 2, 8, 8, 2 }, { "l", 8, 5, 8, 11 } },
}
-- point lists are kept while an icon stays where it is
local kept, kept_n = {}, 0
function U.icon(dl, name, cx, cy, size, col, th)
  local k, x0, y0 = size / 16, cx - size / 2, cy - size / 2
  th = th or max(1.2, 1.35 * U.s)
  local key = name .. x0 .. "," .. y0 .. "," .. size
  local arr = kept[key]
  if not arr then
    arr = {}
    for j, q in ipairs(ICONS[name] or {}) do
      if q[1] == "l" or q[1] == "f" then
        local a = {}
        for i = 2, #q, 2 do a[i - 1], a[i] = x0 + q[i] * k, y0 + q[i + 1] * k end
        arr[j] = reaper.new_array(a)
      end
    end
    if kept_n > 600 then kept, kept_n = {}, 0 end
    kept[key], kept_n = arr, kept_n + 1
  end
  for j, q in ipairs(ICONS[name] or {}) do
    local t = q[1]
    if t == "l" then I.DrawList_AddPolyline(dl, arr[j], col, 0, th)
    elseif t == "f" then I.DrawList_AddConcavePolyFilled(dl, arr[j], col)
    elseif t == "c" then I.DrawList_AddCircle(dl, x0 + q[2] * k, y0 + q[3] * k, q[4] * k, col, 0, th)
    elseif t == "d" then I.DrawList_AddCircleFilled(dl, x0 + q[2] * k, y0 + q[3] * k, q[4] * k, col)
    else I.DrawList_AddRect(dl, x0 + q[2] * k, y0 + q[3] * k, x0 + q[4] * k, y0 + q[5] * k, col, q[6] * k, 0, th) end
  end
end
function U.has_icon(n) return ICONS[n] ~= nil end

-- ── buttons ────────────────────────────────────────────

-- o: icon, label, kind ("ghost" "primary" "danger" nil), active, w, h, tip, key, more, off, arrow, draw(dl,x,y,w,h,col)
function U.btn(id, o)
  local ctx, C = U.ctx, U.C
  local h = o.h or sz(28)
  local fs = o.fs or 13
  local isz, gap = o.icon and sz(o.is or 16) or 0, o.icon and o.label and sz(6) or 0
  local tw = o.label and U.text_w(o.label, U.font, sz(fs)) or 0
  local cw = isz + gap + tw + (o.arrow and sz(14) or 0)
  local w = o.w or cw + (o.label and sz(20) or h - isz)
  local x, y = I.GetCursorScreenPos(ctx)
  local hit = I.InvisibleButton(ctx, id, max(1, w), max(1, h))
  local hov, act = I.IsItemHovered(ctx), I.IsItemActive(ctx)
  local bg, fg = nil, o.fg or C.text
  if o.kind == "primary" then bg, fg = act and C.primary_hi or hov and C.primary_h or C.primary, C.white
  elseif o.kind == "danger" then bg, fg = (act or hov) and C.danger_h or C.danger, C.white
  elseif o.active then bg, fg = C.primary_soft, C.primary_hi
  elseif o.kind == "ghost" then bg = act and C.ghost_a or hov and C.ghost_h or 0
  else bg = act and C.btn_a or hov and C.btn_h or C.btn end
  if o.warm then bg, fg = hov and C.gold_h or C.gold, C.ink end
  if o.off then bg, fg = o.kind == "ghost" and 0 or alpha(C.btn, 110), alpha(fg, 80) end
  local dl, r = I.GetWindowDrawList(ctx), sz(o.r or 6)
  if bg ~= 0 then I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, bg, r) end
  if not o.kind and not o.active and not o.warm then I.DrawList_AddRect(dl, x, y, x + w, y + h, C.line, r, 0, 1) end
  if o.draw then o.draw(dl, x, y, w, h, fg)
  else
    local sx = x + floor((w - cw) / 2)
    if o.align == "left" then sx = x + sz(10) end
    if o.icon then U.icon(dl, o.icon, sx + isz / 2, y + h / 2, isz, fg) sx = sx + isz + gap end
    if o.label then U.text(dl, sx, y + h / 2, fg, o.label, fs) end
    if o.arrow then U.icon(dl, "down", x + w - sz(12), y + h / 2 + 1, sz(11), alpha(fg, 150)) end
  end
  if o.tip then U.tip(o.tip, o.key, o.more) end
  return hit and not o.off, hov
end

-- segmented control in a sunken well
function U.seg(id, items, o)
  o = o or {}
  local ctx, C = U.ctx, U.C
  local h, pad = o.h or sz(28), sz(2)
  local x, y = I.GetCursorScreenPos(ctx)
  local dl, ws, total = I.GetWindowDrawList(ctx), {}, pad * 2
  for i, it in ipairs(items) do
    ws[i] = o.w and floor((o.w - pad * 2 - (#items - 1) * sz(1)) / #items) or it.w or (it.label and U.text_w(it.label, U.font, sz(o.fs or 12)) + sz(16) or h - pad * 2 + sz(4))
    total = total + ws[i] + (i > 1 and sz(1) or 0)
  end
  I.DrawList_AddRectFilled(dl, x, y, x + total, y + h, C.seg, sz(8))
  I.DrawList_AddRect(dl, x, y, x + total, y + h, C.line, sz(8), 0, 1)
  local bx, hit = x + pad, nil
  for i, it in ipairs(items) do
    I.SetCursorScreenPos(ctx, bx, y + pad)
    if U.btn(id .. i, { kind = "ghost", icon = it.icon, label = it.label, draw = it.draw, active = it.active, tip = it.tip, key = it.key, more = it.more, off = it.off, w = ws[i], h = h - pad * 2, fs = o.fs or 12, is = it.is }) then hit = i end
    bx = bx + ws[i] + sz(1)
  end
  I.SetCursorScreenPos(ctx, x, y)
  I.Dummy(ctx, total, h)
  return hit, total
end

local function box(id, label, on, w) -- draws one box, returns whether it was pressed
  local ctx, C = U.ctx, U.C
  local s, h = sz(14), sz(24)
  local x, y = I.GetCursorScreenPos(ctx)
  I.InvisibleButton(ctx, id, w or s + sz(7) + U.text_w(label), h)
  local hov = I.IsItemHovered(ctx)
  local dl, cy = I.GetWindowDrawList(ctx), y + h / 2
  local a, b = y + floor((h - s) / 2), sz(3.5)
  if on then
    I.DrawList_AddRectFilled(dl, x, a, x + s, a + s, hov and C.gold_h or C.gold, b)
    U.icon(dl, "check", x + s / 2, a + s / 2, s, C.ink, max(1.5, s / 6.5))
  else
    I.DrawList_AddRectFilled(dl, x, a, x + s, a + s, C.field, b)
    I.DrawList_AddRect(dl, x, a, x + s, a + s, hov and C.line2 or alpha(C.white, 46), b, 0, 1)
  end
  U.text(dl, x + s + sz(7), cy, C.text, label)
  return I.IsItemActivated(ctx), y, y + h
end

-- a column of boxes with drag-to-toggle, rules from the shared _Lyx_DragToggle. Returns the changed states on release
local DT
do
  local dir = debug.getinfo(1, "S").source:match("@?(.*[/\\])") or ""
  local ok, t = pcall(dofile, dir .. "../../_lib/_Lyx_DragToggle.lua")
  DT = ok and type(t) == "table" and t.begin and t
    or { begin = function(st, k) return { k = k, v = not st[k], st = st } end, preview = function(d) local o = {} for k, v in pairs(d.st) do o[k] = v end o[d.k] = d.v return o end }
end
local sweep = {}
function U.checks(id, items, states)
  local ctx, out = U.ctx, nil
  local mine = sweep.id == id and sweep or nil
  local show, rows, pressed = mine and mine.preview or states, {}, nil
  for _, it in ipairs(items) do
    local hit, y0, y1 = box(id .. it.key, it.label, show[it.key] == true)
    if it.tip and not mine then U.tip(it.label, it.kb, it.tip) end
    if hit then pressed = it.key end
    rows[#rows + 1] = { key = it.key, lo = y0, hi = y1 }
  end
  if pressed and not mine then sweep = { id = id, drag = DT.begin(states, pressed), old = states } mine = sweep end
  if mine then
    mine.preview = DT.preview(mine.drag, rows, select(2, I.GetMousePos(ctx)))
    if not I.IsMouseDown(ctx, 0) then
      out = {}
      for k, v in pairs(mine.preview) do if v ~= mine.old[k] then out[k] = v end end
      sweep = {}
    end
  end
  return out
end

-- ── values ─────────────────────────────────────────────

local typing -- the field being typed into
typing_now = function() return typing ~= nil end
U.is_typing = typing_now

local function type_box(id, x, y, w, h)
  local ctx = U.ctx
  I.SetCursorScreenPos(ctx, x, y)
  I.SetNextItemWidth(ctx, w)
  if typing.first then I.SetKeyboardFocusHere(ctx) end
  I.PushStyleVar(ctx, I.StyleVar_FramePadding, sz(6), max(0, floor((h - sz(13)) / 2) - 1))
  local done, t = I.InputText(ctx, "##type" .. id, typing.text, I.InputTextFlags_EnterReturnsTrue | I.InputTextFlags_AutoSelectAll)
  I.PopStyleVar(ctx)
  typing.text = t
  if done then typing = nil return t end
  if not typing.first and (I.IsItemDeactivated(ctx) or I.IsKeyPressed(ctx, I.Key_Escape)) then typing = nil end
  if typing then typing.first = false end
end

-- slider: double-click resets, Shift is fine, wheel steps, right-click types. Returns value, state ("drag" while held, "done" when set)
local grab = {}
function U.slider(id, label, v, o)
  local ctx, C = U.ctx, U.C
  local x, y = I.GetCursorScreenPos(ctx)
  local w, h = o.w, o.h or sz(24)
  local lw, vw = o.lw or sz(64), o.vw or sz(50)
  local lo, hi, rest = o.lo, o.hi, o.rest or o.lo
  local tx, tw = x + lw, max(sz(20), w - lw - vw)
  if typing and typing.id == id then
    local t = type_box(id, tx + tw - sz(8), y, vw + sz(8), h)
    I.SetCursorScreenPos(ctx, x, y) I.Dummy(ctx, w, h)
    local n = t and tonumber((t:gsub("[^%d%.%-]", "")))
    if n then return max(o.type_lo or lo, min(o.type_hi or hi, o.parse and o.parse(n) or n)), "done" end
    return v
  end
  I.InvisibleButton(ctx, id, max(1, w), h, I.ButtonFlags_MouseButtonLeft | I.ButtonFlags_MouseButtonRight)
  local hov, act = I.IsItemHovered(ctx), I.IsItemActive(ctx)
  local state
  local pow = o.pow or 1
  local function to_x(q) return ((max(lo, min(hi, q)) - lo) / (hi - lo)) ^ (1 / pow) end
  local function to_v(q) return lo + (hi - lo) * max(0, min(1, q)) ^ pow end
  if not o.off then
    if hov and I.IsMouseDoubleClicked(ctx, 0) then
      grab.id = nil
      if v ~= rest then return rest, "done" end
    elseif I.IsItemActivated(ctx) and I.IsMouseDown(ctx, 0) then
      local mx = I.GetMousePos(ctx)
      grab.id, grab.x, grab.q, grab.moved = id, mx, to_x(v), false
      -- a click on the track jumps there
      if abs(mx - (tx + tw * grab.q)) > sz(9) and mx >= tx - sz(4) and mx <= tx + tw + sz(4) then grab.q, grab.moved = (mx - tx) / tw, true v, state = to_v(grab.q), "drag" end
    elseif act and grab.id == id then
      local mx = I.GetMousePos(ctx)
      if mx ~= grab.x then
        grab.q = grab.q + (mx - grab.x) / tw * (I.IsKeyDown(ctx, I.Mod_Shift) and .15 or 1)
        grab.x, grab.moved = mx, true
        local q = max(0, min(1, grab.q))
        if o.detent ~= false and abs(q - to_x(rest)) < sz(3) / tw and not I.IsKeyDown(ctx, I.Mod_Shift) then q = to_x(rest) end
        v = to_v(q)
        if o.step then v = floor(v / o.step + .5) * o.step end
      end
      state = "drag"
    elseif I.IsItemDeactivated(ctx) and grab.id == id then
      state = grab.moved and "done" or nil
      grab.id = nil
    end
    if hov and I.IsMouseReleased(ctx, 1) then typing = { id = id, text = o.edit and o.edit(v) or string.format("%g", floor(v * 100 + .5) / 100), first = true } end
    if hov then
      local wy = I.GetMouseWheel(ctx)
      if wy ~= 0 and o.wheel then U.wheel_used = true v, state = max(lo, min(hi, v + (wy > 0 and 1 or -1) * o.wheel * (I.IsKeyDown(ctx, I.Mod_Shift) and .2 or 1))), "done" end
    end
  end
  local dl, cy = I.GetWindowDrawList(ctx), y + h / 2
  local fade = o.off and 90 or 255
  U.text(dl, x, cy, alpha(C.dim, o.off and 90 or 255), label, 12)
  local q, q0 = to_x(v), to_x(o.from or rest)
  local col = o.col or C.primary
  I.DrawList_AddRectFilled(dl, tx, cy - sz(1.5), tx + tw, cy + sz(1.5), C.field, sz(2))
  if q ~= q0 then I.DrawList_AddRectFilled(dl, tx + tw * min(q, q0), cy - sz(1.5), tx + tw * max(q, q0), cy + sz(1.5), alpha(col, fade), sz(2)) end
  if not o.from and rest > lo and rest < hi then I.DrawList_AddRectFilled(dl, tx + tw * q0 - 1, cy - sz(4), tx + tw * q0 + 1, cy + sz(4), C.line2) end
  I.DrawList_AddCircleFilled(dl, tx + tw * q, cy, sz(act and 6 or 5.5), alpha(hov and C.white or C.knob, o.off and 60 or 255))
  U.text(dl, x + w, cy, alpha(v == rest and C.dim or C.text, fade), o.fmt and o.fmt(v) or string.format("%g", v), 12, U.mono, 1)
  if o.tip then U.tip(label, o.key, o.tip) end
  return v, state
end

-- number field: drag up/down, wheel, double-click to type; o.click = one click types, o.no_wheel = the wheel is left to the list around it. Returns the offset since the drag began or the typed text, plus a state
function U.num(id, label, text, o)
  local ctx, C = U.ctx, U.C
  local x, y = I.GetCursorScreenPos(ctx)
  local w, h = o.w, o.h or sz(26)
  if typing and typing.id == id then
    local t = type_box(id, x, y, w, h)
    I.SetCursorScreenPos(ctx, x, y) I.Dummy(ctx, w, h)
    if t then return t, "typed" end
    return nil
  end
  I.InvisibleButton(ctx, id, max(1, w), h)
  local hov, act = I.IsItemHovered(ctx), I.IsItemActive(ctx)
  local out, state
  if not o.off then
    if hov or act then I.SetMouseCursor(ctx, I.MouseCursor_ResizeNS) end
    if hov and I.IsMouseDoubleClicked(ctx, 0) and not o.no_type then
      typing, grab.id = { id = id, text = o.edit or text, first = true }, nil
      if grab.sent then grab.sent = nil return 0, "cancel" end
    elseif I.IsItemActivated(ctx) then
      local _, my = I.GetMousePos(ctx)
      grab.id, grab.y, grab.d, grab.sent = id, my, 0, nil
    elseif act and grab.id == id then
      local _, my = I.GetMousePos(ctx)
      grab.d = grab.d + (grab.y - my) * (I.IsKeyDown(ctx, I.Mod_Shift) and .1 or 1) / U.s
      grab.y = my
      local d = grab.d / (o.px or 4)
      if not o.float then d = d >= 0 and floor(d) or -floor(-d) end
      if d ~= 0 or grab.sent then out, state, grab.sent = d * (o.step or 1), "drag", true end
    elseif I.IsItemDeactivated(ctx) and grab.id == id then
      if grab.sent then local d = grab.d / (o.px or 4) if not o.float then d = d >= 0 and floor(d) or -floor(-d) end out, state = d * (o.step or 1), "done"
      elseif o.click and hov then typing = { id = id, text = o.edit or text, first = true } end
      grab.id, grab.sent = nil, nil
    end
    if hov and not o.no_wheel then
      local wy = I.GetMouseWheel(ctx)
      if wy ~= 0 then U.wheel_used = true out, state = (wy > 0 and 1 or -1) * (o.step or 1), "done" end
    end
  end
  local dl, cy = I.GetWindowDrawList(ctx), y + h / 2
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, (act or hov) and not o.off and mix(C.field, C.white, .06) or C.field, sz(4))
  I.DrawList_AddRect(dl, x, y, x + w, y + h, act and C.primary or C.line, sz(4), 0, 1)
  U.text(dl, x + sz(7), cy, C.dim, label, 11)
  U.text(dl, x + w - sz(7), cy, o.off and C.faint or C.text, text, 13, U.mono, 1)
  if o.tip then U.tip(o.tip, nil, o.more) end
  return out, state
end

-- drop-down button
function U.combo(id, label, items, cur, o)
  o = o or {}
  local pick
  if U.btn(id, { label = label, arrow = true, w = o.w, h = o.h, fs = o.fs or 12, tip = o.tip, key = o.key, more = o.more, align = "left", off = o.off }) then I.OpenPopup(U.ctx, id .. "pop") end
  local x, y = I.GetItemRectMin(U.ctx)
  local _, y2 = I.GetItemRectMax(U.ctx)
  I.SetNextWindowPos(U.ctx, x, y2 + sz(3), I.Cond_Appearing)
  U.popup(id .. "pop", function()
    for i, it in ipairs(items) do
      if it == "-" then I.Separator(U.ctx)
      elseif U.item(it.name or it, i == cur, it.key) then pick = i end
    end
  end, 5)
  return pick
end

-- one row of a menu
function U.item(label, on, key, off)
  local ctx, C = U.ctx, U.C
  local w = max(sz(150), U.text_w(label) + sz(46) + (key and key ~= "" and U.text_w(U.key_label(key), U.font, sz(12)) + sz(16) or 0))
  local avail = I.GetContentRegionAvail(ctx)
  w = max(w, avail)
  local x, y = I.GetCursorScreenPos(ctx)
  local h = sz(25)
  local hit = I.InvisibleButton(ctx, "##it" .. label, w, h)
  local hov = I.IsItemHovered(ctx) and not off
  local dl = I.GetWindowDrawList(ctx)
  if hov then I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, C.primary, sz(4)) end
  if on then U.icon(dl, "check", x + sz(11), y + h / 2, sz(13), hov and C.white or C.primary_hi) end
  U.text(dl, x + sz(24), y + h / 2, off and C.faint or hov and C.white or C.text, label)
  if key and key ~= "" then U.text(dl, x + w - sz(8), y + h / 2, hov and C.white or C.dim, U.key_label(key), 12, U.font, 1) end
  if hit and not off then I.CloseCurrentPopup(ctx) return true end
end

-- card header; returns whether the card is open
function U.card_head(id, title, x, y, w, open, col)
  local ctx, C = U.ctx, U.C
  local h = sz(28)
  I.SetCursorScreenPos(ctx, x, y)
  if I.InvisibleButton(ctx, id, max(1, w), h) then open = not open end
  local dl = I.GetWindowDrawList(ctx)
  I.DrawList_AddRectFilled(dl, x, y, x + w, y + h, I.IsItemHovered(ctx) and mix(C.card_hdr, C.white, .04) or C.card_hdr, sz(8), open and I.DrawFlags_RoundCornersTop or 0)
  if col then I.DrawList_AddRectFilled(dl, x + sz(10), y + h / 2 - sz(3), x + sz(16), y + h / 2 + sz(3), col, sz(2)) end
  U.text(dl, x + sz(col and 23 or 11), y + h / 2, C.text, title, 11, U.bold)
  U.icon(dl, open and "down" or "right", x + w - sz(14), y + h / 2, sz(12), C.dim)
  return open, h
end

return U
