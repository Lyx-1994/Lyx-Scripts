--[[
    Lyx_Project slimmer.lua  -  slim down finished REAPER project folders.

    Drop a folder in. Every project (.rpp) under it is read to see which media it uses:
      - videos (mp4 / mov) of 500 MB or more               -> Trash
      - audio no project uses                              -> Trash
      - WAV used by projects -> FLAC (WavPack when FLAC can't hold it), projects re-pointed, WAV -> Trash
      - rpp-undo / rpp-bak                                 -> Trash (not ticked by default)
    Projects in the same folder (versions, sub-projects) are scanned as one environment.
    Nothing is deleted before the converted audio is verified bit-for-bit and the projects are rewritten.

    Needs: ReaImGui 0.10+, ffmpeg (Homebrew). macOS only for now.

    @changelog
      [New] Slim down finished project folders: unused audio and big videos go to the Trash, WAV becomes verified FLAC
]]

local R = reaper
local script_dir = ({ R.get_action_context() })[2]:match("^(.*)/[^/]*$") or "."
package.path = script_dir .. "/?.lua;" .. script_dir .. "/../?.lua;" .. package.path

local G = require("_lib._Lyx_GUI")
local T = require("_lib._Lyx_Theme")
local DT = require("_lib._Lyx_DragToggle")
local C = dofile(script_dir .. "/slimmer_core.lua")

local SECTION = "Lyx_ProjectSlimmer"
local THEME_KEY = "ProjectSlimmer"

local ctx = G.new("Project slimmer", THEME_KEY)
if not ctx then return end

-- ------------------------------------------------------------------ state
local S = {
    mode = "idle",        -- idle | scan | review | run | done
    root = nil, scan = nil,
    rows = nil, dirty = true, stats_dirty = true,
    drag = nil,
    modal = nil,          -- "notes" | "confirm1" | "confirm2"
    open_modal = false, confirm_t = 0,
    run = nil, result = nil, msg = nil,
}

local function load_locks()
    local v = R.GetExtState(SECTION, "locks")
    if v == "" and not R.HasExtState(SECTION, "locks") then v = "這個殺手非常冷" end
    local t = {}
    for line in v:gmatch("[^\n]+") do t[#t + 1] = line end
    return t
end
local function save_locks(t) R.SetExtState(SECTION, "locks", table.concat(t, "\n"), true) end
local LOCKS = load_locks()

local SORT = { key = R.GetExtState(SECTION, "sort_key"), desc = R.GetExtState(SECTION, "sort_desc") == "1" }
if SORT.key ~= "size" and SORT.key ~= "date" then SORT.key, SORT.desc = "name", false end
local SORTS = {
    { "name", false, "A-Z" }, { "name", true, "Z-A" },
    { "size", true, "Largest" }, { "size", false, "Smallest" },
    { "date", true, "Newest" }, { "date", false, "Oldest" },
}
local function sort_index()
    for i, o in ipairs(SORTS) do if o[1] == SORT.key and o[2] == SORT.desc then return i end end
    return 1
end

local function sort_cmp()
    local key, desc = SORT.key, SORT.desc
    return function(a, b)
        if key == "size" and a.size ~= b.size then
            if desc then return a.size > b.size end
            return a.size < b.size
        elseif key == "date" and a.mtime ~= b.mtime then
            if desc then return a.mtime > b.mtime end
            return a.mtime < b.mtime
        end
        if a.sname == b.sname then return false end
        if key == "name" and desc then return a.sname > b.sname end
        return a.sname < b.sname
    end
end

local function sorted_copy(list)
    local t = {}
    for i = 1, #list do t[i] = list[i] end
    table.sort(t, sort_cmp())
    return t
end

-- ------------------------------------------------------------------ helpers
local function fmt_size(b)
    if b >= 1024 ^ 3 then return string.format("%.1f GB", b / 1024 ^ 3) end
    if b >= 1024 ^ 2 then return string.format("%.0f MB", b / 1024 ^ 2) end
    return string.format("%.0f KB", b / 1024)
end

local function fit(s, w)
    if R.ImGui_CalcTextSize(ctx, s) <= w then return s end
    local n = utf8.len(s) or #s
    while n > 1 do
        n = n - 1
        local cut = s:sub(1, (utf8.offset(s, n + 1) or (#s + 1)) - 1) .. "…"
        if R.ImGui_CalcTextSize(ctx, cut) <= w then return cut end
    end
    return "…"
end

local KIND = {
    video  = { tag = "Video",   col = function() return G.bad end },
    unused = { tag = "Unused",  col = function() return G.warn end },
    wav    = { tag = "WAV",     col = function() return G.accent end },
    undo   = { tag = "Undo",    col = function() return G.dim end },
    bak    = { tag = "Backup",  col = function() return G.dim end },
}
local KIND_ORDER = { "video", "unused", "wav", "undo", "bak" }

local function item_tip(it)
    local t = it.path
    if it.kind == "wav" then t = t .. "\nUsed by " .. it.refs .. " project(s)  ->  FLAC / WavPack"
    elseif it.kind == "video" and it.refs > 0 then t = t .. "\nUsed by " .. it.refs .. " project(s)" end
    return t
end

local function dir_of(p) return p:match("^(.*)/[^/]*$") or p end

-- ------------------------------------------------------------------ tree
local function build_tree(scan)
    for _, e in ipairs(scan.envs) do
        local root = { dirs = {}, order = {}, items = {}, name = e.name, sname = e.name:lower(), open = false }
        for _, it in ipairs(e.items) do
            it.default = it.checked
            it.sname = it.rel:match("[^/]*$"):lower()
            local node, comps = root, {}
            for c in it.rel:gmatch("[^/]+") do comps[#comps + 1] = c end
            -- the environment row already names its own folder
            if e.strip and #comps > 1 and comps[1] == e.names[1] then table.remove(comps, 1) end
            for k = 1, #comps - 1 do
                local d = node.dirs[comps[k]]
                if not d then
                    d = { dirs = {}, order = {}, items = {}, name = comps[k], sname = comps[k]:lower(), open = false }
                    node.dirs[comps[k]] = d
                    node.order[#node.order + 1] = d
                end
                node = d
            end
            node.items[#node.items + 1] = it
        end
        e.tree = root
    end
end

local function node_stats(node)
    local n, sel, size, ssize, mt = 0, 0, 0, 0, 0
    for _, it in ipairs(node.items) do
        n, size = n + 1, size + it.size
        if it.mtime > mt then mt = it.mtime end
        if it.checked then sel, ssize = sel + 1, ssize + it.size end
    end
    for _, d in ipairs(node.order) do
        local a, b, c, e = node_stats(d)
        n, sel, size, ssize = n + a, sel + b, size + c, ssize + e
        if d.mtime > mt then mt = d.mtime end
    end
    node.n, node.sel, node.size, node.ssize, node.mtime = n, sel, size, ssize, mt
    return n, sel, size, ssize
end

local function node_set(node, v)
    for _, it in ipairs(node.items) do if not node.env_locked then it.checked = v end end
    for _, d in ipairs(node.order) do d.env_locked = node.env_locked; node_set(d, v) end
end

local function flatten(node, depth, rows, locked)
    for _, d in ipairs(sorted_copy(node.order)) do
        local label, cur = d.name, d
        while #cur.items == 0 and #cur.order == 1 do cur = cur.order[1]; label = label .. "/" .. cur.name end
        cur.env_locked = locked
        rows[#rows + 1] = { t = "dir", node = cur, label = label, depth = depth, locked = locked }
        if cur.open then flatten(cur, depth + 1, rows, locked) end
    end
    for _, it in ipairs(sorted_copy(node.items)) do rows[#rows + 1] = { t = "item", it = it, depth = depth, locked = locked } end
end

local function build_rows()
    local rows, envs = {}, {}
    for _, e in ipairs(S.scan.envs) do if #e.items > 0 then envs[#envs + 1] = e end end
    local cmp = sort_cmp()
    table.sort(envs, function(a, b) return cmp(a.tree, b.tree) end)
    for _, e in ipairs(envs) do
        e.tree.env_locked = e.locked
        rows[#rows + 1] = { t = "env", env = e, node = e.tree, depth = 0, locked = e.locked }
        if e.tree.open then flatten(e.tree, 1, rows, e.locked) end
    end
    S.rows, S.dirty = rows, false
end

local function all_stats()
    local tot = { n = 0 }
    for _, k in ipairs(KIND_ORDER) do tot[k] = { n = 0, size = 0 } end
    for _, e in ipairs(S.scan.envs) do
        if #e.items > 0 then node_stats(e.tree) end
        for _, it in ipairs(e.items) do
            if it.checked then
                local x = tot[it.kind]
                x.n, x.size = x.n + 1, x.size + it.size
                tot.n = tot.n + 1
            end
        end
    end
    S.tot, S.stats_dirty = tot, false
end

local function notes_count()
    local n = 0
    for _, e in ipairs(S.scan.envs) do
        if not e.locked and #e.items > 0 then
            local c = e.concerns
            n = n + #c.missing + #c.ambig + #c.fx + #c.unreadable + #c.cross
        end
    end
    return n
end

-- ------------------------------------------------------------------ actions
local function start_scan(root)
    root = root:gsub("/+$", "")
    if root == "" then return end
    R.SetExtState(SECTION, "last", root, true)
    S.anchor = nil
    S.root, S.scan, S.rows, S.drag, S.msg, S.result = root, C.new_scan(root, { locks = LOCKS }), nil, nil, nil, nil
    S.mode = "scan"
end

local function unlocked_items()
    local t = {}
    for _, e in ipairs(S.scan.envs) do
        if not e.locked then for _, it in ipairs(e.items) do t[#t + 1] = it end end
    end
    return t
end

local function open_projects_inside(root)
    local i = 0
    while true do
        local proj, fn = R.EnumProjects(i)
        if not proj then break end
        if fn and fn ~= "" and fn:sub(1, #root + 1) == root .. "/" then return fn end
        i = i + 1
    end
end

local function set_lock(e, on)
    local name = e.names[1]
    local out = {}
    for _, p in ipairs(LOCKS) do
        local hit = false
        for _, n in ipairs(e.names) do if n:find(p, 1, true) then hit = true end end
        if not hit then out[#out + 1] = p end
    end
    if on then out[#out + 1] = name end
    LOCKS = out
    save_locks(LOCKS)
    e.locked = on
    for _, it in ipairs(e.items) do it.checked = (not on) and it.default or false end
    S.dirty, S.stats_dirty = true, true
end

local function choose_folder()
    if not R.JS_Dialog_BrowseForFolder then return end
    local ok, p = R.JS_Dialog_BrowseForFolder("Folder", R.GetExtState(SECTION, "last"))
    if ok == 1 and p ~= "" then start_scan(p) end
end

-- run ----------------------------------------------------------------------
local function begin_run()
    local jobs, other, wav = {}, {}, {}
    for _, e in ipairs(S.scan.envs) do
        if not e.locked then
            for _, it in ipairs(e.items) do
                if it.checked then
                    if it.kind == "wav" then
                        wav[#wav + 1] = it
                        jobs[#jobs + 1] = { src = it.path, base = it.path:gsub("%.[^./]*$", "") }
                    else other[#other + 1] = it end
                end
            end
        end
    end
    local run = { phase = "convert", wav = wav, other = other, jobs = jobs, conv = {}, fails = {}, ok = 0,
                  new_bytes = 0, trashed = 0, trashed_n = 0, t0 = os.time() }
    if #jobs > 0 then
        local h, err = C.start_convert(jobs)
        if not h then S.msg = err; return end
        run.h = h
    else
        run.phase = "trash"
    end
    S.run, S.mode, S.modal = run, "run", nil
end

local function cancel_run()
    local run = S.run
    if run and run.phase == "convert" then
        C.cancel_convert(run.h)
        run.cancelled = true
    end
end

local function finish_run(msg)
    local run = S.run
    S.result = {
        trashed = run.trashed, trashed_n = run.trashed_n, new_bytes = run.new_bytes,
        fails = run.fails, converted = run.ok, cancelled = run.cancelled, msg = msg,
        secs = os.time() - run.t0,
    }
    if run.h then C.cleanup_convert(run.h) end
    S.mode, S.run = "done", nil
end

local function key_of(p) return p:lower() end

local function run_step()
    local run = S.run
    if run.phase == "convert" then
        for _, r in ipairs(C.poll_convert(run.h)) do
            if r.ok then
                run.conv[r.src] = r
                run.ok = run.ok + 1
            else
                run.fails[#run.fails + 1] = { path = r.src, why = r.why }
            end
        end
        run.done_n = run.ok + #run.fails
        if run.h.finished then
            for _, r in ipairs(C.poll_convert(run.h)) do
                if r.ok then run.conv[r.src] = r; run.ok = run.ok + 1
                else run.fails[#run.fails + 1] = { path = r.src, why = r.why } end
            end
            if run.cancelled then
                -- throw away what was produced; originals and projects were never touched
                local extra = {}
                for _, r in pairs(run.conv) do extra[#extra + 1] = r.dst end
                C.trash(extra)
                run.ok, run.conv = 0, {}
                finish_run("Cancelled")
                return
            end
            run.phase, run.qi = "check", nil
        end
    elseif run.phase == "check" then
        -- REAPER itself must be able to open every new file; its source type is the project tag
        run.map = run.map or {}
        run.keys = run.keys or {}
        if not run.keys[1] and not run.keys_done then
            for src in pairs(run.conv) do run.keys[#run.keys + 1] = src end
            table.sort(run.keys)
            run.keys_done, run.ki = true, 0
        end
        for _ = 1, 15 do
            run.ki = run.ki + 1
            local src = run.keys[run.ki]
            if not src then run.phase = "rewrite"; run.ri = 0; break end
            local r = run.conv[src]
            local pcm = R.PCM_Source_CreateFromFile(r.dst)
            local okfile, tag = false, nil
            if pcm then
                okfile = (R.GetMediaSourceLength(pcm) or 0) > 0
                tag = R.GetMediaSourceType(pcm, "")
                R.PCM_Source_Destroy(pcm)
            end
            if okfile then
                if not tag or tag == "" then tag = r.dst:match("%.flac$") and "FLAC" or "WAVPACK" end
                run.map[key_of(src)] = { new = r.dst, tag = tag:upper() }
            else
                run.fails[#run.fails + 1] = { path = src, why = "REAPER can't open the new file" }
                run.bad_dst = run.bad_dst or {}
                run.bad_dst[#run.bad_dst + 1] = r.dst
                run.conv[src] = nil
            end
        end
    elseif run.phase == "rewrite" then
        run.todo = run.todo or (function()
            local t = {}
            for _, rec in ipairs(S.scan.rpps) do
                for _, ref in ipairs(rec.refs) do
                    local tg = ref.targets[1]
                    if ref.type == "WAVE" and tg and tg.key and (ref.kind == "exact" or ref.kind == "name")
                       and run.map[tg.key] then t[#t + 1] = rec; break end
                end
            end
            return t
        end)()
        run.blocked, run.used_dst = run.blocked or {}, run.used_dst or {}
        run.ri = run.ri + 1
        local rec = run.todo[run.ri]
        if not rec then
            run.phase, run.ti = "trash", nil
            return
        end
        run.cur = rec.rel
        local n, err = C.rewrite_rpp(S.scan, rec, run.map)
        if n then
            for _, ref in ipairs(rec.refs) do
                local tg = ref.targets[1]
                if ref.type == "WAVE" and tg and tg.key and run.map[tg.key] then run.used_dst[run.map[tg.key].new] = true end
            end
        else
            run.fails[#run.fails + 1] = { path = rec.path, why = tostring(err) }
            for _, ref in ipairs(rec.refs) do
                local tg = ref.targets[1]
                if tg and tg.key then run.blocked[tg.key] = true end
            end
        end
    elseif run.phase == "trash" then
        if not run.list then
            local list, sizes = {}, {}
            for src, r in pairs(run.conv) do
                local blocked = run.blocked and run.blocked[key_of(src)]
                if blocked then
                    run.fails[#run.fails + 1] = { path = src, why = "Project not updated, WAV kept" }
                else
                    list[#list + 1] = src; sizes[src] = r.ssize
                    run.new_bytes = run.new_bytes + r.dsize
                    if C.fexists(src .. ".reapeaks") then list[#list + 1] = src .. ".reapeaks"; sizes[src .. ".reapeaks"] = 0 end
                end
                if blocked and not (run.used_dst and run.used_dst[r.dst]) then
                    list[#list + 1] = r.dst; sizes[r.dst] = 0
                elseif blocked then
                    run.new_bytes = run.new_bytes + r.dsize
                end
            end
            for _, d in ipairs(run.bad_dst or {}) do list[#list + 1] = d; sizes[d] = 0 end
            for _, it in ipairs(run.other) do list[#list + 1] = it.path; sizes[it.path] = it.size end
            run.list, run.sizes, run.ti = list, sizes, 0
        end
        local from = run.ti + 1
        local to = math.min(from + 49, #run.list)
        if from > #run.list then
            finish_run()
            return
        end
        local slice = {}
        for k = from, to do slice[#slice + 1] = run.list[k] end
        local left = {}
        for _, p in ipairs(C.trash(slice)) do left[p] = true end
        for _, p in ipairs(slice) do
            if left[p] then run.fails[#run.fails + 1] = { path = p, why = "Couldn't move to Trash" }
            else run.trashed = run.trashed + (run.sizes[p] or 0); run.trashed_n = run.trashed_n + 1 end
        end
        run.ti = to
    end
end

-- ------------------------------------------------------------------ widgets
-- Draws a folder / environment box: on = everything ticked, a square = some. `forced` (true/false)
-- overrides it while a drag preview covers the row.
local function tri_checkbox(id, node, disabled, forced)
    local all = node.n > 0 and node.sel == node.n
    local some = node.sel > 0 and not all
    if forced ~= nil then all, some = forced, false end
    if disabled then R.ImGui_BeginDisabled(ctx, true) end
    R.ImGui_Checkbox(ctx, id, all)
    if some then
        local x0, y0 = R.ImGui_GetItemRectMin(ctx)
        local x1, y1 = R.ImGui_GetItemRectMax(ctx)
        local dl = R.ImGui_GetWindowDrawList(ctx)
        local cx, cy, h = (x0 + x1) / 2, (y0 + y1) / 2, (y1 - y0) * 0.32
        R.ImGui_DrawList_AddRectFilled(dl, cx - h, cy - h, cx + h, cy + h, G.col(G.accent), 2)
    end
    if disabled then R.ImGui_EndDisabled(ctx) end
end

-- Mouse Y in ImGui coordinates, from the system cursor: keeps tracking when the pointer leaves the
-- window or is flicked past the list (same as Lyx Tuner).
local function mouse_y()
    if R.GetMousePosition and R.ImGui_PointConvertNative then
        local nx, ny = R.GetMousePosition()
        local _, y = R.ImGui_PointConvertNative(ctx, nx, ny, false)
        if y then return y end
    end
    return select(2, R.ImGui_GetMousePos(ctx))
end

-- A box is an item (state = checked) or a folder / environment node (state = everything ticked).
local function key_state(k)
    if k.kind then return k.checked end
    return k.n > 0 and k.sel == k.n
end

local function set_key(k, v)
    if k.kind then
        if not k.env.locked then k.checked = v end
    else
        node_set(k, v)
    end
end

-- Drag result: items first, then folders (a folder box covers everything inside it).
local function apply_preview(pv, orig)
    local nodes = {}
    for k, v in pairs(pv) do
        if v ~= orig[k] then
            if k.kind then set_key(k, v) else nodes[#nodes + 1] = { k, v } end
        end
    end
    for _, p in ipairs(nodes) do node_set(p[1], p[2]) end
end

local function drop_zone(h)
    local w = R.ImGui_GetContentRegionAvail(ctx)
    local x0, y0 = R.ImGui_GetCursorScreenPos(ctx)
    R.ImGui_InvisibleButton(ctx, "##drop", w, h)
    local hov = R.ImGui_IsItemHovered(ctx)
    local dl = R.ImGui_GetWindowDrawList(ctx)
    R.ImGui_DrawList_AddRectFilled(dl, x0, y0, x0 + w, y0 + h, G.col(G.panel), G.S(6))
    R.ImGui_DrawList_AddRect(dl, x0, y0, x0 + w, y0 + h, G.col(G.accent, hov and 0xC0 or 0x60), G.S(6), 0, 1.5)
    local label = "Drop a folder"
    local tw, th = R.ImGui_CalcTextSize(ctx, label)
    R.ImGui_DrawList_AddText(dl, x0 + (w - tw) / 2, y0 + (h - th) / 2, G.col(G.dim), label)
    if R.ImGui_BeginDragDropTarget(ctx) then
        local rv, n = R.ImGui_AcceptDragDropPayloadFiles(ctx)
        if rv and n and n > 0 then
            local ok, p = R.ImGui_GetDragDropPayloadFile(ctx, 0)
            if ok and p and p ~= "" then
                if C.fexists(p) then p = dir_of(p) end
                start_scan(p)
            end
        end
        R.ImGui_EndDragDropTarget(ctx)
    end
end

local function center_next_window(w, h)
    local wx, wy = R.ImGui_GetWindowPos(ctx)
    local ww, wh = R.ImGui_GetWindowSize(ctx)
    R.ImGui_SetNextWindowSize(ctx, G.S(w), G.S(h), R.ImGui_Cond_Appearing())
    R.ImGui_SetNextWindowPos(ctx, wx + ww / 2, wy + wh / 2, R.ImGui_Cond_Appearing(), 0.5, 0.5)
end

-- ------------------------------------------------------------------ screens
local function draw_top(ctx)
    local fh = R.ImGui_GetFrameHeight(ctx)
    local sp = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing())
    local isp = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemInnerSpacing())
    local label = "Inherit global theme"
    local right = fh + isp + R.ImGui_CalcTextSize(ctx, label) + sp + fh
    R.ImGui_AlignTextToFramePadding(ctx)
    if S.root then
        local root = S.root:match("[^/]*$") or ""
        G.color_text(ctx, G.subtitle_col, fit(root, R.ImGui_GetContentRegionAvail(ctx) - right - sp))
        if R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, S.root) end
    else
        G.color_text(ctx, G.subtitle_col, "Project slimmer")
    end
    R.ImGui_SameLine(ctx)
    G.align_right(ctx, right)
    local c, v = R.ImGui_Checkbox(ctx, label .. "##lyx_theme", T.inherit(THEME_KEY))
    R.ImGui_SetItemTooltip(ctx, "Use the Lyx global theme for this window")
    if c then T.set_inherit(THEME_KEY, v); G.load_theme() end
    R.ImGui_SameLine(ctx)
    G.pin(ctx, THEME_KEY)
end

local function draw_idle(ctx)
    local _, h = R.ImGui_GetContentRegionAvail(ctx)
    drop_zone(math.max(G.S(120), h - R.ImGui_GetFrameHeightWithSpacing(ctx) * 2.2))
    if R.JS_Dialog_BrowseForFolder and G.button(ctx, "Choose…", G.S(110), nil, "plain") then choose_folder() end
    if S.msg then R.ImGui_SameLine(ctx); G.color_text(ctx, G.bad, S.msg) end
end

local function draw_scan(ctx)
    local s = S.scan
    local t0 = os.clock()
    while not C.step(s, 0.02) and os.clock() - t0 < 0.03 do end
    if s.err then
        R.ShowConsoleMsg("\n[Project slimmer] " .. tostring(s.err) .. "\n")
        S.msg, S.mode, S.scan = "Scan failed (see console)", "idle", nil
        return
    end
    if s.done then
        build_tree(s)
        S.mode, S.dirty, S.stats_dirty = "review", true, true
        S.modal = notes_count() > 0 and "notes" or nil
        S.open_modal = S.modal ~= nil
        return
    end
    local label = ({ list = "Listing files", parse = "Reading projects", plan = "Analyzing" })[s.phase] or ""
    local frac = (s.phase == "parse" and s.total > 0) and (s.prog / s.total) or -1 * (os.clock() % 1)
    R.ImGui_Dummy(ctx, 1, G.S(30))
    G.dim_text(ctx, label .. (s.phase == "parse" and string.format("  %d / %d", s.prog, s.total) or ""))
    R.ImGui_ProgressBar(ctx, s.phase == "parse" and frac or (os.clock() % 1), -1, G.S(8), "")
    if s.cur then G.dim_text(ctx, fit(s.cur:match("[^/]*$"), R.ImGui_GetContentRegionAvail(ctx))) end
end

local function draw_summary(ctx)
    local t = S.tot
    local parts = {}
    local del = t.video.size + t.unused.size + t.undo.size + t.bak.size
    R.ImGui_AlignTextToFramePadding(ctx)
    G.color_text(ctx, G.fg, "Trash")
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.bad, fmt_size(del))
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.dim, "  Convert")
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.accent, fmt_size(t.wav.size))
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.dim, string.format("  %d files", t.n))

    local lw = R.ImGui_CalcTextSize(ctx, "Sort")
    local sp = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing())
    local cw = G.S(104)
    R.ImGui_SameLine(ctx)
    G.align_right(ctx, lw + sp + cw)
    G.dim_text(ctx, "Sort")
    R.ImGui_SameLine(ctx)
    R.ImGui_SetNextItemWidth(ctx, cw)
    local cur = sort_index()
    if R.ImGui_BeginCombo(ctx, "##sort", SORTS[cur][3]) then
        for i, o in ipairs(SORTS) do
            if R.ImGui_Selectable(ctx, o[3], i == cur) then
                SORT.key, SORT.desc = o[1], o[2]
                R.SetExtState(SECTION, "sort_key", SORT.key, true)
                R.SetExtState(SECTION, "sort_desc", SORT.desc and "1" or "0", true)
                S.dirty = true
            end
        end
        R.ImGui_EndCombo(ctx)
    end
end

local function draw_list(ctx, list_h)
    local rows = S.rows
    local n = #rows
    local rowh = R.ImGui_GetFrameHeight(ctx) + select(2, R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing()))
    if not R.ImGui_BeginChild(ctx, "##list", -1, list_h, R.ImGui_ChildFlags_None and R.ImGui_ChildFlags_None() or 0) then return end
    local cw = R.ImGui_GetContentRegionAvail(ctx)
    local x0 = R.ImGui_GetCursorPosX(ctx)
    local _, top_y = R.ImGui_GetCursorScreenPos(ctx)
    local start_y = R.ImGui_GetCursorPosY(ctx)
    local scroll = R.ImGui_GetScrollY(ctx)
    local _, ch = R.ImGui_GetWindowSize(ctx)
    local first = math.max(1, math.floor(scroll / rowh))
    local last = math.min(n, first + math.ceil(ch / rowh) + 2)
    local size_w, tag_w = G.S(74), G.S(64)
    local size_x = x0 + cw - size_w - G.S(16)
    local tag_x = size_x - tag_w
    local indent = G.S(16)

    -- Every box of every row (visible or not) with its position: the drag rule needs all of them.
    local function boxes()
        local order, items = {}, {}
        for i, r in ipairs(rows) do
            if not r.locked then
                local k = r.t == "item" and r.it or r.node
                local lo = top_y + (i - 1) * rowh
                order[#order + 1] = k
                items[#items + 1] = { key = k, lo = lo, hi = lo + rowh }
            end
        end
        return order, items
    end

    -- drag in progress: preview from the snapshot by the pointer's Y, commit on release
    local preview
    if S.drag then
        local _, items = boxes()
        local my = mouse_y()
        preview = DT.preview(S.drag, items, my)
        if R.ImGui_IsMouseDown(ctx, R.ImGui_MouseButton_Left()) then
            -- pointer above / below the list: keep scrolling so far rows can be reached
            local _, wy = R.ImGui_GetWindowPos(ctx)
            local over = my < wy and my - wy or (my > wy + ch and my - (wy + ch) or 0)
            if over ~= 0 then R.ImGui_SetScrollY(ctx, scroll + math.max(-30, math.min(30, over * 0.4))) end
        else
            apply_preview(preview, S.drag.orig)
            S.drag, preview = nil, nil
            S.stats_dirty = true
        end
    end

    local pressed
    for i = first, last do
        local row = rows[i]
        R.ImGui_SetCursorPosY(ctx, start_y + (i - 1) * rowh)
        R.ImGui_PushID(ctx, tostring(i))
        R.ImGui_SetCursorPosX(ctx, x0 + row.depth * indent)
        if row.t == "item" then
            local it = row.it
            local shown = preview and preview[it]
            if shown == nil then shown = it.checked end
            local nx = R.ImGui_GetCursorPosX(ctx) + R.ImGui_GetFrameHeight(ctx) + G.S(6)
            -- the name is the box's label: pressing the name counts as pressing the box
            if row.locked then R.ImGui_BeginDisabled(ctx, true) end
            R.ImGui_Checkbox(ctx, fit(it.rel:match("[^/]*$"), tag_x - nx - G.S(8)) .. "##c", shown)
            if not row.locked and R.ImGui_IsItemActivated(ctx) then pressed = it end
            if row.locked then R.ImGui_EndDisabled(ctx) end
            if R.ImGui_IsItemHovered(ctx) and not S.drag then R.ImGui_SetTooltip(ctx, item_tip(it)) end
            R.ImGui_SameLine(ctx, tag_x)
            local k = KIND[it.kind]
            G.color_text(ctx, k.col(), k.tag .. ((it.kind ~= "wav" and it.refs > 0) and ("  " .. it.refs) or ""))
            local sz = fmt_size(it.size)
            R.ImGui_SameLine(ctx, size_x + size_w - R.ImGui_CalcTextSize(ctx, sz))
            G.dim_text(ctx, sz)
        else
            local node = row.node
            local is_env = row.t == "env"
            local forced
            if preview and preview[node] ~= nil and preview[node] ~= S.drag.orig[node] then forced = preview[node] end
            tri_checkbox("##c", node, row.locked, forced)
            if not row.locked and R.ImGui_IsItemActivated(ctx) then pressed = node end
            R.ImGui_SameLine(ctx)
            local nx = R.ImGui_GetCursorPosX(ctx)
            local label = is_env and row.env.name or row.label
            local lock_w = is_env and G.S(70) or 0
            local arrow = node.open and "v  " or ">  "
            if R.ImGui_Selectable(ctx, arrow .. fit(label, tag_x - nx - G.S(40) - lock_w) .. "##n", false, 0, tag_x - nx - G.S(4) - lock_w, 0)
               and not S.drag then
                node.open = not node.open
                S.dirty = true
            end
            if R.ImGui_IsItemHovered(ctx) and is_env then R.ImGui_SetTooltip(ctx, row.env.name) end
            if is_env then
                R.ImGui_SameLine(ctx, tag_x - lock_w)
                if G.button(ctx, (row.env.locked and "Unlock" or "Lock") .. "##lk", lock_w - G.S(6), nil, row.env.locked and "good" or "plain") then
                    set_lock(row.env, not row.env.locked)
                end
            end
            R.ImGui_SameLine(ctx, size_x + size_w - R.ImGui_CalcTextSize(ctx, fmt_size(node.ssize)))
            if node.ssize > 0 then G.color_text(ctx, G.fg, fmt_size(node.ssize)) else G.dim_text(ctx, fmt_size(node.size)) end
        end
        R.ImGui_PopID(ctx)
    end
    R.ImGui_SetCursorPosY(ctx, start_y + n * rowh)
    R.ImGui_Dummy(ctx, 1, 1)

    -- press: modifiers decide first; with none, a drag begins (a plain click is a drag with no travel)
    if pressed and not S.drag then
        local mods = R.ImGui_GetKeyMods(ctx)
        local cmd = mods & (R.ImGui_Mod_Ctrl() | R.ImGui_Mod_Super()) ~= 0
        local shift = mods & R.ImGui_Mod_Shift() ~= 0
        local order = boxes()
        if cmd then
            for _, it in ipairs(unlocked_items()) do it.checked = false end
            set_key(pressed, true)
            S.anchor, S.stats_dirty = pressed, true
        elseif shift and S.anchor and C.range_select(order, S.anchor, pressed, key_state(S.anchor), set_key) then
            S.anchor, S.stats_dirty = pressed, true
        else
            local states = {}
            for _, k in ipairs(order) do states[k] = key_state(k) end
            S.drag, S.anchor = DT.begin(states, pressed), pressed
        end
    end
    R.ImGui_EndChild(ctx)
end

local function draw_review(ctx)
    if S.stats_dirty then all_stats() end
    if S.dirty or not S.rows then build_rows() end

    drop_zone(R.ImGui_GetFrameHeight(ctx) * 1.3)
    draw_summary(ctx)

    local fh = R.ImGui_GetFrameHeightWithSpacing(ctx)
    local _, avail = R.ImGui_GetContentRegionAvail(ctx)
    draw_list(ctx, math.max(G.S(80), avail - fh))

    if G.button(ctx, "Rescan", G.S(80), nil, "plain") then start_scan(S.root) end
    local nn = notes_count()
    if nn > 0 then
        R.ImGui_SameLine(ctx)
        if G.button(ctx, "Notes  " .. nn, G.S(90), nil, "plain") then S.modal, S.open_modal = "notes", true end
    end
    R.ImGui_SameLine(ctx)
    if G.button(ctx, "Deselect all", G.S(106), nil, "plain") then
        for _, e in ipairs(S.scan.envs) do for _, it in ipairs(e.items) do it.checked = false end end
        S.stats_dirty = true
    end
    R.ImGui_SameLine(ctx)
    if G.button(ctx, "Discard", G.S(80), nil, "plain") then
        S.mode, S.scan, S.rows, S.root, S.drag, S.anchor, S.modal, S.msg = "idle", nil, nil, nil, nil, nil, nil, nil
        return
    end
    R.ImGui_SameLine(ctx)
    G.align_right(ctx, G.S(106))
    R.ImGui_BeginDisabled(ctx, S.tot.n == 0)
    if G.button(ctx, "Clean up", G.S(106), nil, "bad") then S.modal, S.open_modal, S.msg = "confirm1", true, nil end
    R.ImGui_EndDisabled(ctx)
end

local NOTE_LABEL = {
    missing = { "Missing media", "A project points at a file that isn't in this folder" },
    ambig = { "Ambiguous name", "Several files share the name a project points at" },
    cross = { "Borrowed from another version", "A project uses media stored beside a different project" },
    shared = { "Shared media", "Used by projects in different folders; all are updated together" },
    byname = { "Relinked by name", "Old location not found; the file with the same name is used" },
    fx = { "FX may load audio", "ReaSamplOmatic / ReaVerb can reference files the scan can't see" },
    unreadable = { "Unreadable project", "" },
}
local NOTE_ORDER = { "missing", "ambig", "fx", "unreadable", "cross", "shared", "byname" }

local function note_line(kind, x)
    if kind == "missing" then return (x.rpp:match("[^/]*$")) .. "   " .. x.ref:match("[^/\\]*$") end
    if kind == "ambig" then return (x.rpp:match("[^/]*$")) .. "   " .. x.ref:match("[^/\\]*$") .. "  (" .. x.n .. ")" end
    if kind == "cross" or kind == "byname" then return (x.rpp:match("[^/]*$")) .. "   " .. (x.file or x.ref):match("[^/]*$") end
    if kind == "shared" then return x.file:match("[^/]*$") .. "  (" .. x.n .. " folders)" end
    return x.rpp:match("[^/]*$")
end

local function draw_modals(ctx)
    if S.modal and S.open_modal then
        R.ImGui_OpenPopup(ctx, "##" .. S.modal)
        S.open_modal = false
        S.confirm_t = os.clock()
    end
    if not S.modal then return end

    if S.modal == "notes" then
        center_next_window(560, 420)
        local vis = R.ImGui_BeginPopupModal(ctx, "##notes", nil, R.ImGui_WindowFlags_NoTitleBar())
        if vis then
            G.title(ctx, "Notes")
            if R.ImGui_BeginChild(ctx, "##nl", -1, -R.ImGui_GetFrameHeightWithSpacing(ctx) * 1.3) then
                for _, e in ipairs(S.scan.envs) do
                    if not e.locked and #e.items > 0 then
                        local counts, any = {}, false
                        for _, k in ipairs(NOTE_ORDER) do counts[k] = #e.concerns[k]; if counts[k] > 0 then any = true end end
                        if any then
                            R.ImGui_SeparatorText(ctx, e.name)
                            for _, k in ipairs(NOTE_ORDER) do
                                local list = e.concerns[k]
                                if #list > 0 then
                                    local info = NOTE_LABEL[k]
                                    local open = R.ImGui_TreeNode(ctx, string.format("%s  %d##%s%s", info[1], #list, e.name, k))
                                    if info[2] ~= "" and R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, info[2]) end
                                    if open then
                                        for i = 1, math.min(#list, 40) do G.dim_text(ctx, fit(note_line(k, list[i]), R.ImGui_GetContentRegionAvail(ctx))) end
                                        if #list > 40 then G.dim_text(ctx, "+" .. (#list - 40)) end
                                        R.ImGui_TreePop(ctx)
                                    end
                                end
                            end
                        end
                    end
                end
                R.ImGui_EndChild(ctx)
            end
            G.align_right(ctx, G.S(110))
            if G.button(ctx, "Continue", G.S(110), nil, "good") then R.ImGui_CloseCurrentPopup(ctx); S.modal = nil end
            R.ImGui_EndPopup(ctx)
        else
            S.modal = nil
        end
    elseif S.modal == "confirm1" then
        center_next_window(430, 330)
        local vis = R.ImGui_BeginPopupModal(ctx, "##confirm1", nil, R.ImGui_WindowFlags_NoTitleBar())
        if vis then
            G.title(ctx, "Clean up")
            local t = S.tot
            local function line(label, n, size, col)
                if n == 0 then return end
                G.color_text(ctx, col, label)
                R.ImGui_SameLine(ctx, G.S(150))
                G.color_text(ctx, G.fg, tostring(n))
                R.ImGui_SameLine(ctx, G.S(230))
                G.dim_text(ctx, fmt_size(size))
            end
            line("Video", t.video.n, t.video.size, G.bad)
            line("Unused audio", t.unused.n, t.unused.size, G.warn)
            line("Undo / backup", t.undo.n + t.bak.n, t.undo.size + t.bak.size, G.dim)
            line("WAV to FLAC", t.wav.n, t.wav.size, G.accent)
            R.ImGui_Dummy(ctx, 1, G.S(6))
            local inside = open_projects_inside(S.root)
            if inside then
                G.color_text(ctx, G.bad, "Open in REAPER:")
                G.dim_text(ctx, fit(inside:match("[^/]*$"), R.ImGui_GetContentRegionAvail(ctx)))
            end
            if S.msg then G.color_text(ctx, G.bad, S.msg) end
            R.ImGui_SetCursorPosY(ctx, R.ImGui_GetWindowHeight(ctx) - R.ImGui_GetFrameHeightWithSpacing(ctx) * 1.6)
            if G.button(ctx, "Cancel", G.S(110), nil, "plain") then R.ImGui_CloseCurrentPopup(ctx); S.modal = nil end
            R.ImGui_SameLine(ctx)
            G.align_right(ctx, G.S(110))
            R.ImGui_BeginDisabled(ctx, inside ~= nil)
            if G.button(ctx, "Next", G.S(110), nil, "bad") then
                R.ImGui_CloseCurrentPopup(ctx)
                S.modal, S.open_modal = "confirm2", true
            end
            R.ImGui_EndDisabled(ctx)
            R.ImGui_EndPopup(ctx)
        else
            S.modal = nil
        end
    elseif S.modal == "confirm2" then
        center_next_window(380, 230)
        local vis = R.ImGui_BeginPopupModal(ctx, "##confirm2", nil, R.ImGui_WindowFlags_NoTitleBar())
        if vis then
            local t = S.tot
            local del = t.video.size + t.unused.size + t.undo.size + t.bak.size + t.wav.size
            G.title(ctx, "Move to Trash")
            G.big_text(ctx, fmt_size(del), 28, G.bad)
            G.dim_text(ctx, string.format("%d files", t.n))
            local wait = 2 - (os.clock() - S.confirm_t)
            R.ImGui_SetCursorPosY(ctx, R.ImGui_GetWindowHeight(ctx) - R.ImGui_GetFrameHeightWithSpacing(ctx) * 1.6)
            if G.button(ctx, "Cancel", G.S(110), nil, "plain") then R.ImGui_CloseCurrentPopup(ctx); S.modal = nil end
            R.ImGui_SameLine(ctx)
            G.align_right(ctx, G.S(130))
            R.ImGui_BeginDisabled(ctx, wait > 0)
            if G.button(ctx, wait > 0 and string.format("%d", math.ceil(wait)) or "Confirm", G.S(130), nil, "bad") then
                R.ImGui_CloseCurrentPopup(ctx)
                begin_run()
            end
            R.ImGui_EndDisabled(ctx)
            R.ImGui_EndPopup(ctx)
        else
            S.modal = nil
        end
    end
end

local PHASE_LABEL = { convert = "Converting", check = "Verifying", rewrite = "Updating projects", trash = "Moving to Trash" }

local function draw_run(ctx)
    local run = S.run
    local ok, err = pcall(run_step)
    if not ok then
        R.ShowConsoleMsg("\n[Project slimmer] " .. tostring(err) .. "\n")
        S.msg = "Stopped (see console)"
        finish_run("Error")
        return
    end
    if S.mode ~= "run" then return end
    R.ImGui_Dummy(ctx, 1, G.S(24))
    G.title(ctx, PHASE_LABEL[run.phase] or "")
    local frac, text = 0, ""
    if run.phase == "convert" then
        frac = run.done_n and run.done_n / math.max(1, #run.jobs) or 0
        text = string.format("%d / %d", run.done_n or 0, #run.jobs)
    elseif run.phase == "rewrite" then
        frac = run.todo and run.ri / math.max(1, #run.todo) or 0
        text = run.cur and run.cur:match("[^/]*$") or ""
    elseif run.phase == "trash" then
        frac = run.list and run.ti / math.max(1, #run.list) or 0
        text = run.list and string.format("%d / %d", run.ti, #run.list) or ""
    elseif run.phase == "check" then
        frac = run.ki and run.ki / math.max(1, #run.keys) or 0
    end
    R.ImGui_ProgressBar(ctx, frac, -1, G.S(14), text)
    if #run.fails > 0 then G.color_text(ctx, G.warn, #run.fails .. " failed") end
    if run.phase == "convert" then
        R.ImGui_Dummy(ctx, 1, G.S(10))
        if G.button(ctx, run.cancelled and "Stopping…" or "Cancel", G.S(110), nil, "plain") and not run.cancelled then cancel_run() end
    end
end

local function draw_done(ctx)
    local r = S.result
    R.ImGui_Dummy(ctx, 1, G.S(20))
    G.title(ctx, r.msg or "Done")
    if not r.msg then
        local net = r.trashed - r.new_bytes
        G.big_text(ctx, fmt_size(math.max(0, net)), 32, G.good)
        if R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, "Net. Empty the Trash to reclaim it.") end
        R.ImGui_Dummy(ctx, 1, G.S(6))
        G.dim_text(ctx, string.format("Trash  %s  (%d files)", fmt_size(r.trashed), r.trashed_n))
        G.dim_text(ctx, string.format("New  %s  (%d files)", fmt_size(r.new_bytes), r.converted))
    end
    if #r.fails > 0 then
        R.ImGui_Dummy(ctx, 1, G.S(6))
        G.color_text(ctx, G.warn, #r.fails .. " failed")
        if R.ImGui_BeginChild(ctx, "##fl", -1, G.S(110)) then
            for i = 1, math.min(#r.fails, 60) do
                G.dim_text(ctx, fit(r.fails[i].path:match("[^/]*$") .. "   " .. r.fails[i].why, R.ImGui_GetContentRegionAvail(ctx)))
            end
            R.ImGui_EndChild(ctx)
        end
    end
    R.ImGui_Dummy(ctx, 1, G.S(10))
    if G.button(ctx, "Rescan", G.S(110), nil, "plain") then start_scan(S.root) end
    R.ImGui_SameLine(ctx)
    if G.button(ctx, "New folder", G.S(110), nil, "plain") then S.mode, S.scan, S.root = "idle", nil, nil end
end

-- ------------------------------------------------------------------ main
local function main(ctx)
    draw_top(ctx)
    if S.mode == "idle" then
        draw_idle(ctx)
        -- drop target for the idle screen is drawn inside draw_idle
    elseif S.mode == "scan" then draw_scan(ctx)
    elseif S.mode == "review" then draw_review(ctx)
    elseif S.mode == "run" then draw_run(ctx)
    elseif S.mode == "done" then draw_done(ctx) end
    if S.mode == "review" then draw_modals(ctx) end
    return true
end

local last = R.GetExtState(SECTION, "last")
if last ~= "" and R.GetExtState(SECTION, "autoload") == "1" then start_scan(last) end

G.run(ctx, "Project slimmer", main, {
    w = 820, h = 640, min_w = 600, min_h = 420,
    flags = R.ImGui_WindowFlags_NoCollapse() | R.ImGui_WindowFlags_NoScrollbar() | R.ImGui_WindowFlags_NoScrollWithMouse(),
})
