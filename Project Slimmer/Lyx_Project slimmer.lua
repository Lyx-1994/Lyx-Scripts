--[[
    Lyx_Project slimmer.lua  -  slim down finished REAPER project folders.

    Drop a folder in. Every file under it is listed, in one kind, as the projects (.rpp) use it:
      - Uncompressed: WAV / AIFF only used as audio -> FLAC (WavPack when FLAC can't hold it), projects
        re-pointed, original -> Trash
      - Unused: audio / video no project uses                -> Trash
      - Used: tickable too, after a warning                   -> Trash
      - Undo history (rpp-undo), Backup & auto-save (rpp-bak), Others -> Trash (not ticked by default)
    Projects in the same folder (versions, sub-projects) are scanned as one environment.
    Nothing is deleted before the converted audio is verified bit-for-bit and the projects are rewritten.

    Needs: ReaImGui 0.10+, ffmpeg (Homebrew). macOS only for now.

    @changelog
      [Improve] The whole folder is listed; a filter menu (eye) picks what is shown: used, unused, uncompressed, undo history, backup & auto-save, others
      [Improve] "Toggle all" kinds drop down as a column and act on the folder the cursor is in; click an empty spot to act on everything
      [New] Clean up can move the files to a folder instead of the Trash, keeping their folders
      [New] Clean up without compressing: untick Compress
      [Improve] Slower, finer mouse-wheel scrolling
      [Improve] Notes are written after the file they are about; a warning sign on a project folder sums them up. Borrowed and shared media are one note
      [New] Used files can be ticked, after a warning
      [New] Arrow keys move through the list: left / right close and open folders, Space ticks
      [New] Clicking a line in Notes jumps to its file
      [New] AIFF is converted too
      [Fix] Rescan no longer throws an error
]]

local R = reaper
local script_dir = ({ R.get_action_context() })[2]:match("^(.*)/[^/]*$") or "."
package.path = script_dir .. "/?.lua;" .. script_dir .. "/../?.lua;" .. package.path

local G = require("_lib._Lyx_GUI")
local T = require("_lib._Lyx_Theme")
local DT = require("_lib._Lyx_DragToggle")
local C = dofile(script_dir .. "/slimmer_core.lua")
C.clock = R.time_precise

local SECTION = "Lyx_ProjectSlimmer"
local WHEEL = 0.2          -- list scroll per wheel notch, relative to ImGui's default
local THEME_KEY = "ProjectSlimmer"

local ctx = G.new("Project slimmer", THEME_KEY)
if not ctx then return end

-- ------------------------------------------------------------------ state
local S = {
    mode = "idle",        -- idle | scan | review | run | done
    root = nil, scan = nil,
    rows = nil, dirty = true, stats_dirty = true,
    drag = nil, kind_drag = nil,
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

-- Clean up options: pack uncompressed audio, and where the files go (nil = Trash)
local OPT = { compress = R.GetExtState(SECTION, "compress") ~= "0", dest = nil }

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

-- tag = list column, label = filter / kind box. Every file is in one kind.
local KIND = {
    used    = { tag = "Used",         label = "Used",               col = function() return G.bad end },
    unused  = { tag = "Unused",       label = "Unused",             col = function() return G.warn end },
    convert = { tag = "Uncompressed", label = "Uncompressed",       col = function() return G.accent end },
    undo    = { tag = "Undo",         label = "Undo history",       col = function() return G.dim end },
    bak     = { tag = "Backup",       label = "Backup & auto-save", col = function() return G.dim end },
    other   = { tag = "Other",        label = "Others",             col = function() return G.dim end },
    project = { tag = "Project",                                    col = function() return G.dim end },
}
local KIND_ORDER = { "used", "unused", "convert", "undo", "bak", "other" }

-- What the list shows (filter menu). Ticks don't depend on it: hidden files stay as they are.
local SHOW = { used = false, unused = true, convert = true, undo = true, bak = true, other = false }
for k, v in R.GetExtState(SECTION, "show"):gmatch("(%w+)=(%d)") do
    if SHOW[k] ~= nil then SHOW[k] = v == "1" end
end
local function save_show()
    local t = {}
    for k, v in pairs(SHOW) do t[#t + 1] = k .. "=" .. (v and "1" or "0") end
    R.SetExtState(SECTION, "show", table.concat(t, ","), true)
end
local function visible(it) return it.kind == "project" or SHOW[it.kind] end
local function checkable(it) return it.kind ~= "project" and not it.env.locked end

-- Notes: per environment (e.concerns) and written after the file they are about (it.flags)
local NOTE_LABEL = {
    missing = { "Missing media", "A project points at a file that isn't in this folder" },
    unreadable = { "Unreadable project", "" },
    ambig = { "Ambiguous name", "Several files share the name a project points at" },
    fx = { "Loaded by FX", "Left as they are" },
    shared = { "Shared media", "Used by projects in different folders; all are updated together" },
    byname = { "Relinked by name", "Old location not found; the file with the same name is used" },
}
local NOTE_ORDER = { "missing", "unreadable", "ambig", "fx", "shared", "byname" }

local function flag_text(it)
    local t = {}
    for _, k in ipairs(NOTE_ORDER) do
        local v = it.flags[k]
        if v then t[#t + 1] = NOTE_LABEL[k][1] .. (k == "missing" and (" " .. v) or "") end
    end
    if it.flags.maybe then t[#t + 1] = "Same name as missing media" end
    return table.concat(t, "  ·  ")
end

local function env_notes(e)
    local t = {}
    for _, k in ipairs(NOTE_ORDER) do
        local n = #e.concerns[k]
        if n > 0 then t[#t + 1] = NOTE_LABEL[k][1] .. "  " .. n end
    end
    return t
end

local function reveal(p) os.execute("/usr/bin/open -R " .. C.q(p) .. " &") end

local function dir_of(p) return p:match("^(.*)/[^/]*$") or p end

-- ------------------------------------------------------------------ tree
-- The folder `up` levels above the file (1 = the one it is in)
local function folder_at(it, up)
    local p = it.path
    for _ = 1, up do p = dir_of(p) end
    return p
end

local function build_tree(scan)
    S.bypath = {}
    for _, e in ipairs(scan.envs) do
        -- files lying directly in the dropped folder have no folder of their own
        local first = e.items[1]
        local top = e.strip and first and first.rel:sub(1, #e.names[1] + 1) == e.names[1] .. "/"
        local root = { dirs = {}, order = {}, items = {}, path = scan.root .. (top and "/" .. e.names[1] or ""), name = e.name, sname = e.name:lower(), open = false, env = e }
        for _, it in ipairs(e.items) do
            S.bypath[it.path] = it
            it.default = it.checked
            it.sname = it.rel:match("[^/]*$"):lower()
            local node, comps = root, {}
            for c in it.rel:gmatch("[^/]+") do comps[#comps + 1] = c end
            -- the environment row already names its own folder
            if e.strip and #comps > 1 and comps[1] == e.names[1] then table.remove(comps, 1) end
            for k = 1, #comps - 1 do
                local d = node.dirs[comps[k]]
                if not d then
                    d = { dirs = {}, order = {}, items = {}, path = folder_at(it, #comps - k), name = comps[k], sname = comps[k]:lower(), open = false, parent = node }
                    node.dirs[comps[k]] = d
                    node.order[#node.order + 1] = d
                end
                node = d
            end
            node.items[#node.items + 1] = it
            it.node = node
        end
        e.tree = root
    end
end

-- n / sel: the boxes a folder box covers (shown and tickable); size / vis: what is shown
local function node_stats(node)
    local n, sel, size, ssize, vis, mt = 0, 0, 0, 0, 0, 0
    for _, it in ipairs(node.items) do
        if visible(it) then
            vis, size = vis + 1, size + it.size
            if it.mtime > mt then mt = it.mtime end
            if checkable(it) then
                n = n + 1
                if it.checked then sel, ssize = sel + 1, ssize + it.size end
            end
        end
    end
    for _, d in ipairs(node.order) do
        node_stats(d)
        n, sel, size, ssize, vis = n + d.n, sel + d.sel, size + d.size, ssize + d.ssize, vis + d.vis
        if d.mtime > mt then mt = d.mtime end
    end
    node.n, node.sel, node.size, node.ssize, node.vis, node.mtime = n, sel, size, ssize, vis, mt
end

-- Shown, tickable files under a node (only `kind`, when given)
local function collect(node, out, kind)
    for _, it in ipairs(node.items) do
        if visible(it) and checkable(it) and (not kind or it.kind == kind) then out[#out + 1] = it end
    end
    for _, d in ipairs(node.order) do collect(d, out, kind) end
    return out
end

local function flatten(node, depth, rows, locked)
    for _, d in ipairs(sorted_copy(node.order)) do
        if d.vis > 0 then
            local label, cur = d.name, d
            while #cur.items == 0 and #cur.order == 1 do cur = cur.order[1]; label = label .. "/" .. cur.name end
            rows[#rows + 1] = { t = "dir", node = cur, label = label, depth = depth, locked = locked }
            if cur.open then flatten(cur, depth + 1, rows, locked) end
        end
    end
    for _, it in ipairs(sorted_copy(node.items)) do
        if visible(it) then rows[#rows + 1] = { t = "item", it = it, depth = depth, locked = locked } end
    end
end

local function build_rows()
    local rows, envs = {}, {}
    for _, e in ipairs(S.scan.envs) do if #e.items > 0 then envs[#envs + 1] = e end end
    local cmp = sort_cmp()
    table.sort(envs, function(a, b) return cmp(a.tree, b.tree) end)
    for _, e in ipairs(envs) do
        rows[#rows + 1] = { t = "env", env = e, node = e.tree, depth = 0, locked = e.locked }
        if e.tree.open then flatten(e.tree, 1, rows, e.locked) end
    end
    S.rows, S.dirty = rows, false
end

local function row_key(r) return r.t == "item" and r.it or r.node end

-- The folder the kind boxes act on: where the cursor is (nil = everything)
local function scope_node()
    local k = S.cursor
    if not k then return nil end
    return k.kind and k.node or k
end

local function scope_items(kind)
    if S.scope then return collect(S.scope, {}, kind) end
    local out = {}
    for _, e in ipairs(S.scan.envs) do if #e.items > 0 then collect(e.tree, out, kind) end end
    return out
end

-- S.tot[kind] = what is ticked anywhere; S.kinds[kind] = shown, tickable files in the scope (box state)
local function all_stats()
    local tot, kinds = { n = 0 }, {}
    for _, k in ipairs(KIND_ORDER) do
        tot[k] = { n = 0, size = 0 }
        kinds[k] = { n = 0, sel = 0, size = 0 }
    end
    for _, e in ipairs(S.scan.envs) do
        if #e.items > 0 then node_stats(e.tree) end
        for _, it in ipairs(e.items) do
            if it.checked and tot[it.kind] then
                local x = tot[it.kind]
                x.n, x.size = x.n + 1, x.size + it.size
                tot.n = tot.n + 1
            end
        end
    end
    S.scope = scope_node()
    for _, it in ipairs(scope_items()) do
        local k = kinds[it.kind]
        k.n, k.size = k.n + 1, k.size + it.size
        if it.checked then k.sel = k.sel + 1 end
    end
    S.tot, S.kinds, S.stats_dirty = tot, kinds, false
end

local function notes_count()
    local n = 0
    for _, e in ipairs(S.scan.envs) do
        if not e.locked and #e.items > 0 then
            for _, k in ipairs(NOTE_ORDER) do n = n + #e.concerns[k] end
        end
    end
    return n
end

-- Something that kept files unticked, or leaves a project incomplete: worth showing right away.
local function has_warnings()
    for _, e in ipairs(S.scan.envs) do
        if not e.locked and #e.items > 0 and e.risky then return true end
    end
    return false
end

-- Every tick change goes through here. changes = { {file, value}, ... }, later ones win.
-- Ticking a used file asks first.
local function apply(list, final)
    for _, it in ipairs(list) do it.checked = final[it] end
    S.stats_dirty = true
end

local function commit(changes)
    local final, list, n = {}, {}, 0
    for _, c in ipairs(changes) do
        if final[c[1]] == nil then list[#list + 1] = c[1] end
        final[c[1]] = c[2]
    end
    for _, it in ipairs(list) do if final[it] and not it.checked and it.kind == "used" then n = n + 1 end end
    if n == 0 then return apply(list, final) end
    S.pending, S.modal, S.open_modal = { list = list, final = final, n = n }, "used", true
end

-- The files a box stands for: itself, or what its folder box covers
local function add_changes(out, k, v)
    if k.kind then out[#out + 1] = { k, v }
    else for _, it in ipairs(collect(k, {})) do out[#out + 1] = { it, v } end end
    return out
end

-- Jump to a file: show its kind, open its folders, put the cursor on it
local function go_to(path)
    local it = S.bypath and S.bypath[path]
    if not it then return end
    if not visible(it) then
        SHOW[it.kind] = true
        save_show()
    end
    local n = it.node
    while n do n.open = true; n = n.parent end
    S.cursor, S.reveal = it, true
    S.dirty, S.stats_dirty = true, true
end

-- ------------------------------------------------------------------ actions
local function start_scan(root)
    root = root:gsub("/+$", "")
    if root == "" then return end
    if S.scan and not S.scan.done then C.cancel_scan(S.scan) end
    R.SetExtState(SECTION, "last", root, true)
    S.anchor, S.cursor, S.scope, S.pending, S.modal = nil, nil, nil, nil, nil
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

-- The first open project for which test(path in lower case) is true
local function find_open(test)
    local i = 0
    while true do
        local proj, fn = R.EnumProjects(i)
        if not proj then break end
        if fn and fn ~= "" and test(fn:lower()) then return fn end
        i = i + 1
    end
end

local function open_projects_inside(root)
    root = root:lower() .. "/"
    return find_open(function(fn) return fn:sub(1, #root) == root end)
end

local function set_lock(e, on)
    local out = {}
    for _, p in ipairs(LOCKS) do
        local hit = false
        for _, n in ipairs(e.names) do if C.lock_match(p, n) then hit = true end end
        if not hit then out[#out + 1] = p end
    end
    if on then for _, n in ipairs(e.names) do out[#out + 1] = "=" .. n end end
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
                    if it.kind == "convert" and not OPT.compress then
                        -- left as it is
                    elseif it.kind == "convert" then
                        wav[#wav + 1] = it
                        jobs[#jobs + 1] = { src = it.path, base = it.path:gsub("%.[^./]*$", "") }
                    else other[#other + 1] = it end
                end
            end
        end
    end
    local run = { phase = "convert", wav = wav, other = other, jobs = jobs, conv = {}, fails = {}, ok = 0,
                  new_bytes = 0, trashed = 0, trashed_n = 0, t0 = os.time(), size = {}, bytes = 0, done_bytes = 0,
                  dest = OPT.dest }
    for _, it in ipairs(wav) do run.size[it.path] = it.size; run.bytes = run.bytes + it.size end
    if #jobs > 0 then
        local h, err = C.start_convert(jobs)
        if not h then S.msg, S.modal, S.open_modal = err, "confirm1", true; return end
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

-- Files this run made and no project uses yet: nothing of the user's, so no need for the Trash
local function discard_output(run)
    for _, r in pairs(run.conv) do os.remove(r.dst) end
    run.ok, run.conv = 0, {}
end

local function finish_run(msg)
    local run = S.run
    S.result = {
        trashed = run.trashed, trashed_n = run.trashed_n, new_bytes = run.new_bytes,
        fails = run.fails, converted = run.ok, cancelled = run.cancelled, msg = msg,
        secs = os.time() - run.t0, dest = run.dest,
    }
    for _, h in ipairs({ run.h or false, run.bh or false }) do
        -- still working (after an error): tell it to stop; it needs its folder until then
        if h then if C.finished(h) then C.cleanup(h) elseif h.stop then C.cancel_convert(h) end end
    end
    S.mode, S.run = "done", nil
end

local function key_of(p) return p:lower() end

local function run_step()
    local run = S.run
    if run.phase == "convert" then
        for _, r in ipairs(C.poll_convert(run.h)) do
            run.done_bytes = run.done_bytes + (run.size[r.src] or 0)
            if r.ok then
                run.conv[r.src] = r
                run.ok = run.ok + 1
            else
                run.fails[#run.fails + 1] = { path = r.src, why = r.why }
            end
        end
        run.done_n = run.ok + #run.fails
        if run.h.finished then
            if run.cancelled then
                discard_output(run)      -- originals and projects were never touched
                finish_run("Cancelled")
                return
            end
            run.phase = "check"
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
            if not src then run.phase = "backup"; break end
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
                os.remove(r.dst)
                run.conv[src] = nil
            end
        end
    elseif run.phase == "backup" then
        if not run.bh then
            local todo, paths = {}, {}
            for _, rec in ipairs(S.scan.rpps) do
                for _, ref in ipairs(rec.refs) do
                    local tg = ref.targets[1]
                    if ref.type == "WAVE" and tg and tg.key and (ref.kind == "exact" or ref.kind == "name")
                       and run.map[tg.key] then
                        todo[#todo + 1], paths[#paths + 1] = rec, rec.path
                        break
                    end
                end
            end
            run.todo, run.bh = todo, C.start_backup(paths)
        elseif C.finished(run.bh) then
            run.phase, run.ri = "rewrite", 0
        end
    elseif run.phase == "rewrite" then
        run.blocked, run.used_dst = run.blocked or {}, run.used_dst or {}
        run.ri = run.ri + 1
        local rec = run.todo[run.ri]
        if not rec then
            run.phase, run.ti = "trash", nil
            return
        end
        run.cur = rec.rel
        local n, err
        if find_open(function(fn) return fn == rec.path:lower() end) then err = "Open in REAPER"
        else n, err = C.rewrite_rpp(S.scan, rec, run.map, run.bh.bak[rec.path]) end
        if n then
            for _, ref in ipairs(rec.refs) do
                local tg = ref.targets[1]
                if ref.type == "WAVE" and tg and tg.key and run.map[tg.key] then run.used_dst[run.map[tg.key].new] = true end
            end
            for k in pairs(err) do run.blocked[k] = true end      -- still used under the old name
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
            local function add(p, size)
                list[#list + 1], sizes[p] = p, size
                -- its peak file, beside it or in peaks/
                for _, pk in ipairs({ p .. ".reapeaks", C.dir(p) .. "/peaks/" .. C.base(p) .. ".reapeaks" }) do
                    if C.fexists(pk) then list[#list + 1] = pk end
                end
            end
            for src, r in pairs(run.conv) do
                if not (run.blocked and run.blocked[key_of(src)]) then
                    add(src, r.ssize)
                    run.new_bytes = run.new_bytes + r.dsize
                else
                    run.fails[#run.fails + 1] = { path = src, why = "Project not updated, WAV kept" }
                    if run.used_dst[r.dst] then run.new_bytes = run.new_bytes + r.dsize
                    else os.remove(r.dst); run.ok = run.ok - 1 end
                end
            end
            for _, it in ipairs(run.other) do add(it.path, it.size) end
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
        for _, p in ipairs(run.dest and C.move(slice, S.root, run.dest) or C.trash(slice)) do left[p] = true end
        for _, p in ipairs(slice) do
            local size = run.sizes[p]      -- nil for peak files: not worth counting or reporting
            if size and left[p] then run.fails[#run.fails + 1] = { path = p, why = "Couldn't move" }
            elseif size then run.trashed = run.trashed + size; run.trashed_n = run.trashed_n + 1 end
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

-- Mouse in ImGui coordinates, from the system cursor: keeps tracking when the pointer leaves the
-- window or is flicked past the list (same as Lyx Tuner).
local function mouse_xy()
    if R.GetMousePosition and R.ImGui_PointConvertNative then
        local x, y = R.ImGui_PointConvertNative(ctx, R.GetMousePosition())
        if y then return x, y end
    end
    return R.ImGui_GetMousePos(ctx)
end

-- A box is a file (state = ticked) or a folder / environment node (state = everything it covers ticked).
local function key_state(k)
    if k.kind then return k.checked end
    return k.n > 0 and k.sel == k.n
end

-- Drag result as changes: files first, then folders (a folder box covers everything inside it).
local function preview_changes(pv, orig)
    local out, nodes = {}, {}
    for k, v in pairs(pv) do
        if v ~= orig[k] then
            if k.kind then out[#out + 1] = { k, v } else nodes[#nodes + 1] = { k, v } end
        end
    end
    for _, p in ipairs(nodes) do add_changes(out, p[1], p[2]) end
    return out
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
    C.step(s, 0.02)
    if s.err then
        R.ShowConsoleMsg("\n[Project slimmer] " .. tostring(s.err) .. "\n")
        S.msg, S.mode, S.scan = "Scan failed (see console)", "idle", nil
        return
    end
    if s.done then
        build_tree(s)
        S.mode, S.dirty, S.stats_dirty = "review", true, true
        S.modal = has_warnings() and "notes" or nil
        S.open_modal = S.modal ~= nil
        return
    end
    local label = ({ list = "Listing files", parse = "Reading projects", fx = "Reading FX", plan = "Analyzing" })[s.phase] or ""
    local counted = s.phase == "parse"
    R.ImGui_Dummy(ctx, 1, G.S(30))
    G.dim_text(ctx, label .. (counted and string.format("  %d / %d", s.prog, s.total) or ""))
    -- negative = moving bar without a value
    R.ImGui_ProgressBar(ctx, counted and s.prog / math.max(1, s.total) or -R.time_precise(), -1, G.S(8), "")
    if s.cur then G.dim_text(ctx, fit(s.cur:match("[^/]*$"), R.ImGui_GetContentRegionAvail(ctx))) end
    R.ImGui_Dummy(ctx, 1, G.S(10))
    if G.button(ctx, "Cancel", G.S(110), nil, "plain") then
        C.cancel_scan(s)
        S.mode, S.scan, S.root = "idle", nil, nil
    end
end

-- Eye button: a menu of boxes choosing what the list shows
local function filter_menu(ctx)
    local fh = R.ImGui_GetFrameHeight(ctx)
    local w = fh * 1.3
    R.ImGui_SameLine(ctx)
    G.align_right(ctx, w)
    local x0, y0 = R.ImGui_GetCursorScreenPos(ctx)
    if R.ImGui_InvisibleButton(ctx, "##eye", w, fh) then R.ImGui_OpenPopup(ctx, "##filter") end
    local hov = R.ImGui_IsItemHovered(ctx)
    local dl = R.ImGui_GetWindowDrawList(ctx)
    if hov then R.ImGui_DrawList_AddRectFilled(dl, x0, y0, x0 + w, y0 + fh, G.col(G.fg, 0x18), fh / 2) end
    local col = G.col(hov and G.fg or G.dim)
    local cx, cy, rx, ry = x0 + w / 2, y0 + fh / 2, G.S(7), G.S(4.2)
    for i = 0, 11 do
        local a1, a2 = math.pi * i / 12, math.pi * (i + 1) / 12
        for _, sy in ipairs({ -1, 1 }) do
            R.ImGui_DrawList_AddLine(dl, cx + math.cos(a1) * rx, cy + sy * math.sin(a1) * ry,
                cx + math.cos(a2) * rx, cy + sy * math.sin(a2) * ry, col, G.S(1.4))
        end
    end
    R.ImGui_DrawList_AddCircleFilled(dl, cx, cy, G.S(2.2), col)
    if R.ImGui_BeginPopup(ctx, "##filter") then
        local function box(k, label)
            local c, v = R.ImGui_Checkbox(ctx, label .. "##f" .. k, SHOW[k])
            if c then SHOW[k] = v; save_show(); S.dirty, S.stats_dirty = true, true end
        end
        for _, k in ipairs(KIND_ORDER) do box(k, KIND[k].label) end
        R.ImGui_EndPopup(ctx)
    end
end

-- "Toggle all [kinds] in [folder]": the kinds drop down as a column of boxes, each setting every
-- file of it in the cursor's folder. Drag down the column to set several (DragToggle rule).
local function draw_kinds(ctx)
    local shown, states = {}, {}
    local sc = S.scope
    for _, k in ipairs(KIND_ORDER) do
        local x = S.kinds[k]
        if SHOW[k] and x.n > 0 then shown[#shown + 1] = k; states[k] = x.sel == x.n end
    end
    R.ImGui_AlignTextToFramePadding(ctx)
    G.dim_text(ctx, "Toggle all")
    R.ImGui_SameLine(ctx)
    local on = {}
    for _, k in ipairs(shown) do if states[k] then on[#on + 1] = KIND[k].label end end
    R.ImGui_SetNextItemWidth(ctx, G.S(230))
    R.ImGui_BeginDisabled(ctx, #shown == 0)
    if R.ImGui_BeginCombo(ctx, "##kinds", #on > 0 and table.concat(on, ", ") or "—", R.ImGui_ComboFlags_HeightLargest()) then
        local items, pressed = {}, nil
        local sy = select(2, R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing()))
        for i, k in ipairs(shown) do
            local x = S.kinds[k]
            R.ImGui_PushID(ctx, k)
            local forced
            local pv = S.kind_drag and S.kind_drag.preview
            if pv and pv[k] ~= S.kind_drag.orig[k] then forced = pv[k] end
            tri_checkbox("##k", x, false, forced)
            if R.ImGui_IsItemActivated(ctx) then pressed = k end
            local _, y0 = R.ImGui_GetItemRectMin(ctx)
            local _, y1 = R.ImGui_GetItemRectMax(ctx)
            items[i] = { key = k, lo = y0, hi = y1 + sy }
            R.ImGui_SameLine(ctx, nil, G.S(6))
            G.color_text(ctx, KIND[k].col(), KIND[k].label)
            R.ImGui_SameLine(ctx, G.S(190))
            G.color_text(ctx, G.dim, fmt_size(x.size))
            if R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, string.format("%d / %d", x.sel, x.n)) end
            R.ImGui_PopID(ctx)
        end
        S.kind_items = items
        if pressed and not S.kind_drag then S.kind_drag = DT.begin(states, pressed) end
        R.ImGui_EndCombo(ctx)
    end
    R.ImGui_EndDisabled(ctx)
    R.ImGui_SameLine(ctx, nil, G.S(10))
    G.dim_text(ctx, "in")
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.fg, fit(sc and (sc.env and sc.env.name or sc.name) or (S.root:match("[^/]*$") or ""),
        math.max(G.S(40), R.ImGui_GetContentRegionAvail(ctx) - R.ImGui_GetFrameHeight(ctx) * 1.3 - G.S(12))))
    if R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, sc and sc.path or S.root) end
    filter_menu(ctx)
    local d = S.kind_drag
    if not d then return end
    d.preview = DT.preview(d, S.kind_items, select(2, mouse_xy()))
    if R.ImGui_IsMouseDown(ctx, R.ImGui_MouseButton_Left()) then return end
    local changes = {}
    for _, k in ipairs(shown) do
        local v = d.preview[k]
        if v ~= nil and v ~= d.orig[k] then
            for _, it in ipairs(scope_items(k)) do changes[#changes + 1] = { it, v } end
        end
    end
    S.kind_drag = nil
    commit(changes)
end

local function draw_summary(ctx)
    local t = S.tot
    local del = 0
    for _, k in ipairs(KIND_ORDER) do if k ~= "convert" then del = del + t[k].size end end
    R.ImGui_AlignTextToFramePadding(ctx)
    G.color_text(ctx, G.fg, "Trash")
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.bad, fmt_size(del))
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.dim, "  Convert")
    R.ImGui_SameLine(ctx)
    G.color_text(ctx, G.accent, fmt_size(t.convert.size))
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

-- Keyboard: up / down move the cursor, right opens (or steps in), left closes (or steps out),
-- space ticks the cursor's box.
local function nav_keys(ctx, rows)
    local K = function(k) return R.ImGui_IsKeyPressed(ctx, k) end
    local up, down, left, right = K(R.ImGui_Key_UpArrow()), K(R.ImGui_Key_DownArrow()), K(R.ImGui_Key_LeftArrow()), K(R.ImGui_Key_RightArrow())
    local space = R.ImGui_IsKeyPressed(ctx, R.ImGui_Key_Space(), false)
    if not (up or down or left or right or space) then return end
    local i
    for j, r in ipairs(rows) do if row_key(r) == S.cursor then i = j; break end end
    local row = i and rows[i]
    local to = i
    if not i then to = (up or down) and 1 or nil
    elseif up then to = math.max(1, i - 1)
    elseif down then to = math.min(#rows, i + 1)
    elseif right and row.t ~= "item" then
        if not row.node.open then row.node.open, S.dirty = true, true else to = math.min(#rows, i + 1) end
    elseif left then
        if row.t ~= "item" and row.node.open then row.node.open, S.dirty = false, true
        else for j = i - 1, 1, -1 do if rows[j].depth < row.depth then to = j; break end end end
    elseif space and not row.locked and not (row.t == "item" and row.it.kind == "project") then
        local k = row_key(row)
        commit(add_changes({}, k, not key_state(k)))
    end
    if to and to ~= i then S.cursor, S.reveal, S.stats_dirty = row_key(rows[to]), true, true end
end

-- Warning sign before an environment's name; returns its width
local function warn_sign(dl, x, y, s)
    local c = G.col(G.warn)
    R.ImGui_DrawList_AddTriangle(dl, x + s / 2, y + s * 0.06, x + s, y + s * 0.94, x, y + s * 0.94, c, G.S(1.3))
    R.ImGui_DrawList_AddLine(dl, x + s / 2, y + s * 0.38, x + s / 2, y + s * 0.66, c, G.S(1.4))
    R.ImGui_DrawList_AddCircleFilled(dl, x + s / 2, y + s * 0.8, G.S(1.1), c)
end

local function draw_list(ctx, list_h)
    local rows = S.rows
    local n = #rows
    local fh = R.ImGui_GetFrameHeight(ctx)
    local rowh = fh + select(2, R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemSpacing()))
    if not R.ImGui_BeginChild(ctx, "##list", -1, list_h, R.ImGui_ChildFlags_None and R.ImGui_ChildFlags_None() or 0,
        R.ImGui_WindowFlags_NoScrollWithMouse()) then return end
    local cw = R.ImGui_GetContentRegionAvail(ctx)
    local x0 = R.ImGui_GetCursorPosX(ctx)
    local sx0, top_y = R.ImGui_GetCursorScreenPos(ctx)
    local start_y = R.ImGui_GetCursorPosY(ctx)
    local _, ch = R.ImGui_GetWindowSize(ctx)
    -- keep the cursor row in view after a key or a jump from Notes
    if S.reveal then
        for i, r in ipairs(rows) do
            if row_key(r) == S.cursor then
                local y, sc = (i - 1) * rowh, R.ImGui_GetScrollY(ctx)
                if y < sc then R.ImGui_SetScrollY(ctx, y)
                elseif y + rowh > sc + ch then R.ImGui_SetScrollY(ctx, y + rowh * 2 - ch) end
                break
            end
        end
        S.reveal = nil
    end
    local scroll = R.ImGui_GetScrollY(ctx)
    -- wheel: WHEEL x ImGui's own step (5 lines)
    local wheel = R.ImGui_IsWindowHovered(ctx) and R.ImGui_GetMouseWheel(ctx) or 0
    if wheel ~= 0 then
        local step = math.min(5 * R.ImGui_GetFontSize(ctx), ch * 0.67) * WHEEL
        scroll = math.max(0, math.min(R.ImGui_GetScrollMaxY(ctx), scroll - wheel * step))
        R.ImGui_SetScrollY(ctx, scroll)
    end
    local first = math.max(1, math.floor(scroll / rowh))
    local last = math.min(n, first + math.ceil(ch / rowh) + 2)
    local size_w, tag_w = G.S(74), G.S(96)
    local size_x = x0 + cw - size_w - G.S(16)
    local tag_x = size_x - tag_w
    local indent = G.S(16)
    local lock_w = G.S(70)
    local isp = R.ImGui_GetStyleVar(ctx, R.ImGui_StyleVar_ItemInnerSpacing())
    local dl, th = R.ImGui_GetWindowDrawList(ctx), R.ImGui_GetTextLineHeight(ctx)

    -- Every box of every row (visible or not) with its position: the drag rule needs all of them.
    local function boxes()
        local order, items = {}, {}
        for i, r in ipairs(rows) do
            if not r.locked and not (r.t == "item" and r.it.kind == "project") then
                local k = row_key(r)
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
        local _, my = mouse_xy()
        preview = DT.preview(S.drag, items, my)
        if R.ImGui_IsMouseDown(ctx, R.ImGui_MouseButton_Left()) then
            -- pointer above / below the list: keep scrolling so far rows can be reached
            local _, wy = R.ImGui_GetWindowPos(ctx)
            local over = my < wy and my - wy or (my > wy + ch and my - (wy + ch) or 0)
            if over ~= 0 then R.ImGui_SetScrollY(ctx, scroll + math.max(-30, math.min(30, over * 0.4))) end
        else
            local changes = preview_changes(preview, S.drag.orig)
            S.drag, preview = nil, nil
            commit(changes)
        end
    end

    local mx, my = R.ImGui_GetMousePos(ctx)
    local win_hov = R.ImGui_IsWindowHovered(ctx)
    local hover_row, tip
    local pressed
    for i = first, last do
        local row = rows[i]
        local key = row_key(row)
        local ry = top_y + (i - 1) * rowh
        if key == S.cursor then R.ImGui_DrawList_AddRectFilled(dl, sx0, ry, sx0 + cw, ry + fh, G.col(G.accent, 0x30), G.S(3)) end
        if win_hov and my >= ry and my < ry + rowh then hover_row = row end
        R.ImGui_SetCursorPosY(ctx, start_y + (i - 1) * rowh)
        R.ImGui_PushID(ctx, tostring(i))
        R.ImGui_SetCursorPosX(ctx, x0 + row.depth * indent)
        if row.t == "item" then
            local it = row.it
            local name = it.rel:match("[^/]*$")
            local flags = flag_text(it)
            local fw = flags ~= "" and (R.ImGui_CalcTextSize(ctx, flags) + G.S(10)) or 0
            local nx = R.ImGui_GetCursorPosX(ctx) + fh + isp
            local name_w = math.max(G.S(40), tag_x - nx - G.S(8) - fw)
            if it.kind == "project" then
                R.ImGui_Dummy(ctx, fh, fh)
                R.ImGui_SameLine(ctx, nil, isp)
                R.ImGui_AlignTextToFramePadding(ctx)
                G.color_text(ctx, G.fg, fit(name, name_w))
            else
                local shown = preview and preview[it]
                if shown == nil then shown = it.checked end
                -- the name is the box's label: pressing the name counts as pressing the box
                if row.locked then R.ImGui_BeginDisabled(ctx, true) end
                R.ImGui_Checkbox(ctx, fit(name, name_w) .. "##c", shown)
                if not row.locked and R.ImGui_IsItemActivated(ctx) then pressed = it end
                if row.locked then R.ImGui_EndDisabled(ctx) end
            end
            if flags ~= "" then
                R.ImGui_SameLine(ctx, nil, G.S(10))
                G.color_text(ctx, G.warn, fit(flags, math.max(G.S(30), tag_x - R.ImGui_GetCursorPosX(ctx) - G.S(8))))
            end
            R.ImGui_SameLine(ctx, tag_x)
            local k = KIND[it.kind]
            G.color_text(ctx, k.col(), k.tag)
            local sz = fmt_size(it.size)
            R.ImGui_SameLine(ctx, size_x + size_w - R.ImGui_CalcTextSize(ctx, sz))
            G.color_text(ctx, G.dim, sz)
        else
            local node = row.node
            local is_env = row.t == "env"
            local forced
            if preview and preview[node] ~= nil and preview[node] ~= S.drag.orig[node] then forced = preview[node] end
            tri_checkbox("##c", node, row.locked or node.n == 0, forced)
            if not row.locked and node.n > 0 and R.ImGui_IsItemActivated(ctx) then pressed = node end
            R.ImGui_SameLine(ctx)
            local nx = R.ImGui_GetCursorPosX(ctx)
            local label = is_env and row.env.name or row.label
            local lw = is_env and lock_w or 0
            local ax, ay = R.ImGui_GetCursorScreenPos(ctx)
            ay = ay + (fh - th) / 2
            local arrow_w = G.S(18)
            if R.ImGui_Selectable(ctx, "##n", false, 0, tag_x - nx - G.S(4) - lw, 0) and not S.drag then
                node.open = not node.open
                S.dirty = true
            end
            local cx, cy, h = ax + G.S(6), ay + th / 2, th * 0.26
            if node.open then R.ImGui_DrawList_AddTriangleFilled(dl, cx - h, cy - h * 0.6, cx + h, cy - h * 0.6, cx, cy + h * 0.8, G.col(G.dim))
            else R.ImGui_DrawList_AddTriangleFilled(dl, cx - h * 0.6, cy - h, cx - h * 0.6, cy + h, cx + h * 0.8, cy, G.col(G.dim)) end
            local warn_w = 0
            if is_env then
                local notes = env_notes(row.env)
                if #notes > 0 then
                    warn_w = th + G.S(6)
                    warn_sign(dl, ax + arrow_w, ay, th)
                    if win_hov and mx >= ax + arrow_w and mx < ax + arrow_w + th and my >= ay and my < ay + th then
                        tip = table.concat(notes, "\n")
                    end
                end
            end
            R.ImGui_DrawList_AddText(dl, ax + arrow_w + warn_w, ay, G.col(G.fg), fit(label, tag_x - nx - arrow_w - warn_w - G.S(12) - lw))
            if is_env then
                R.ImGui_SameLine(ctx, tag_x - lw)
                if G.button(ctx, (row.env.locked and "Unlock" or "Lock") .. "##lk", lw - G.S(6), nil, row.env.locked and "good" or "plain") then
                    set_lock(row.env, not row.env.locked)
                end
            end
            local ticked = node.ssize > 0
            local sz = fmt_size(ticked and node.ssize or node.size)
            R.ImGui_SameLine(ctx, size_x + size_w - R.ImGui_CalcTextSize(ctx, sz))
            G.color_text(ctx, ticked and G.fg or G.dim, sz)
        end
        R.ImGui_PopID(ctx)
    end
    R.ImGui_SetCursorPosY(ctx, start_y + n * rowh)
    R.ImGui_Dummy(ctx, 1, 1)

    -- hover shows the path; a click puts the cursor on the row; right-click: Show in Finder
    if hover_row and not S.drag then
        local path = hover_row.t == "item" and hover_row.it.path or hover_row.node.path
        if not tip and mx < sx0 + (tag_x - x0) - lock_w then tip = path end
        if R.ImGui_IsMouseClicked(ctx, R.ImGui_MouseButton_Left()) and S.cursor ~= row_key(hover_row) then
            S.cursor, S.stats_dirty = row_key(hover_row), true
        end
        if R.ImGui_IsMouseClicked(ctx, R.ImGui_MouseButton_Right()) then
            S.menu_path = path
            R.ImGui_OpenPopup(ctx, "##rowmenu")
        end
    end
    if not hover_row and win_hov and S.cursor and R.ImGui_IsMouseClicked(ctx, R.ImGui_MouseButton_Left()) then
        S.cursor, S.stats_dirty = nil, true
    end
    if tip then R.ImGui_SetTooltip(ctx, tip) end
    if R.ImGui_BeginPopup(ctx, "##rowmenu") then
        if R.ImGui_MenuItem(ctx, "Show in Finder") and S.menu_path then reveal(S.menu_path) end
        R.ImGui_EndPopup(ctx)
    end

    -- press: modifiers decide first; with none, a drag begins (a plain click is a drag with no travel)
    if pressed and not S.drag then
        local mods = R.ImGui_GetKeyMods(ctx)
        local cmd = mods & (R.ImGui_Mod_Ctrl() | R.ImGui_Mod_Super()) ~= 0
        local shift = mods & R.ImGui_Mod_Shift() ~= 0
        local order = boxes()
        local changes = {}
        if cmd then
            for _, it in ipairs(unlocked_items()) do if it.checked then changes[#changes + 1] = { it, false } end end
            add_changes(changes, pressed, true)
            S.anchor = pressed
            commit(changes)
        elseif shift and S.anchor and C.range_select(order, S.anchor, pressed, key_state(S.anchor),
                function(k, v) add_changes(changes, k, v) end) then
            S.anchor = pressed
            commit(changes)
        else
            local states = {}
            for _, k in ipairs(order) do states[k] = key_state(k) end
            S.drag, S.anchor = DT.begin(states, pressed), pressed
        end
    end
    if not S.modal and not S.drag and R.ImGui_IsWindowFocused(ctx, R.ImGui_FocusedFlags_RootAndChildWindows()) then
        R.ImGui_SetNextFrameWantCaptureKeyboard(ctx, true)
        nav_keys(ctx, rows)
    end
    R.ImGui_EndChild(ctx)
end

local function draw_review(ctx)
    if S.stats_dirty then all_stats() end
    if S.dirty or not S.rows then build_rows() end

    drop_zone(R.ImGui_GetFrameHeight(ctx) * 1.3)
    if S.mode ~= "review" then return end      -- a folder was dropped: the new scan has nothing to show yet
    draw_summary(ctx)
    draw_kinds(ctx)

    local fh = R.ImGui_GetFrameHeightWithSpacing(ctx)
    local _, avail = R.ImGui_GetContentRegionAvail(ctx)
    draw_list(ctx, math.max(G.S(80), avail - fh))

    if G.button(ctx, "Rescan", G.S(80), nil, "plain") then start_scan(S.root); return end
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
        S.mode, S.scan, S.rows, S.root, S.drag, S.anchor, S.modal, S.msg, S.cursor = "idle", nil, nil, nil, nil, nil, nil, nil, nil
        return
    end
    R.ImGui_SameLine(ctx)
    G.align_right(ctx, G.S(106))
    R.ImGui_BeginDisabled(ctx, S.tot.n == 0)
    if G.button(ctx, "Clean up", G.S(106), nil, "bad") then S.modal, S.open_modal, S.msg = "confirm1", true, nil end
    R.ImGui_EndDisabled(ctx)
end

local function note_line(kind, x)
    if kind == "missing" then return (x.rpp:match("[^/]*$")) .. "   " .. x.ref:match("[^/\\]*$") end
    if kind == "ambig" then return (x.rpp:match("[^/]*$")) .. "   " .. x.ref:match("[^/\\]*$") .. "  (" .. x.n .. ")" end
    if kind == "byname" or kind == "fx" then return (x.rpp:match("[^/]*$")) .. "   " .. (x.file or x.ref):match("[^/]*$") end
    if kind == "shared" then return x.file:match("[^/]*$") .. (x.n > 1 and ("  (" .. x.n .. " folders)") or "") end
    return x.rpp:match("[^/]*$")
end

local function draw_modals(ctx)
    if S.modal and S.open_modal then
        R.ImGui_OpenPopup(ctx, "##" .. S.modal)
        S.open_modal = false
        S.confirm_t = R.time_precise()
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
                                        -- a line jumps to its row in the list
                                        for i = 1, math.min(#list, 200) do
                                            local x = list[i]
                                            if R.ImGui_Selectable(ctx, fit(note_line(k, x), R.ImGui_GetContentRegionAvail(ctx)) .. "##" .. i, false) then
                                                go_to(x.go)
                                                R.ImGui_CloseCurrentPopup(ctx)
                                                S.modal = nil
                                            end
                                        end
                                        if #list > 200 then G.dim_text(ctx, "+" .. (#list - 200)) end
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
    elseif S.modal == "used" then
        center_next_window(360, 190)
        local vis = R.ImGui_BeginPopupModal(ctx, "##used", nil, R.ImGui_WindowFlags_NoTitleBar())
        if vis then
            G.title(ctx, "Used files")
            G.color_text(ctx, G.bad, string.format("%d used by projects", S.pending.n))
            R.ImGui_SetCursorPosY(ctx, R.ImGui_GetWindowHeight(ctx) - R.ImGui_GetFrameHeightWithSpacing(ctx) * 1.6)
            if G.button(ctx, "Cancel", G.S(110), nil, "plain") then R.ImGui_CloseCurrentPopup(ctx); S.modal, S.pending = nil, nil end
            R.ImGui_SameLine(ctx)
            G.align_right(ctx, G.S(110))
            if G.button(ctx, "Select", G.S(110), nil, "bad") then
                apply(S.pending.list, S.pending.final)
                R.ImGui_CloseCurrentPopup(ctx)
                S.modal, S.pending = nil, nil
            end
            R.ImGui_EndPopup(ctx)
        else
            S.modal, S.pending = nil, nil
        end
    elseif S.modal == "confirm1" then
        center_next_window(440, 410)
        local vis = R.ImGui_BeginPopupModal(ctx, "##confirm1", nil, R.ImGui_WindowFlags_NoTitleBar())
        if vis then
            G.title(ctx, "Clean up")
            local t = S.tot
            local function line(label, n, size, col)
                if n == 0 then return end
                G.color_text(ctx, col, label)
                R.ImGui_SameLine(ctx, G.S(170))
                G.color_text(ctx, G.fg, tostring(n))
                R.ImGui_SameLine(ctx, G.S(250))
                G.dim_text(ctx, fmt_size(size))
            end
            line("Used", t.used.n, t.used.size, G.bad)
            line("Unused", t.unused.n, t.unused.size, G.warn)
            if OPT.compress then line("Uncompressed", t.convert.n, t.convert.size, G.accent) end
            line("Undo history", t.undo.n, t.undo.size, G.dim)
            line("Backup & auto-save", t.bak.n, t.bak.size, G.dim)
            line("Others", t.other.n, t.other.size, G.dim)
            R.ImGui_Dummy(ctx, 1, G.S(6))
            if t.convert.n > 0 then
                local c, v = R.ImGui_Checkbox(ctx, "Compress", OPT.compress)
                R.ImGui_SetItemTooltip(ctx, "Uncompressed audio -> FLAC / WavPack")
                if c then OPT.compress = v; R.SetExtState(SECTION, "compress", v and "1" or "0", true) end
            end
            -- where the files go: the Trash, or a folder (keeps their place under the scanned folder)
            if R.JS_Dialog_BrowseForFolder then
                R.ImGui_AlignTextToFramePadding(ctx)
                G.dim_text(ctx, "Move to")
                R.ImGui_SameLine(ctx)
                R.ImGui_SetNextItemWidth(ctx, G.S(120))
                if R.ImGui_BeginCombo(ctx, "##dest", OPT.dest and "Folder" or "Trash") then
                    if R.ImGui_Selectable(ctx, "Trash", not OPT.dest) then OPT.dest = nil end
                    if R.ImGui_Selectable(ctx, "Folder…", OPT.dest ~= nil) then
                        local start = OPT.dest or R.GetExtState(SECTION, "dest")
                        local ok, p = R.JS_Dialog_BrowseForFolder("Move to", start ~= "" and start or dir_of(S.root))
                        if ok == 1 and p ~= "" then
                            OPT.dest = p:gsub("/+$", "")
                            R.SetExtState(SECTION, "dest", OPT.dest, true)
                        end
                    end
                    R.ImGui_EndCombo(ctx)
                end
                if OPT.dest then
                    R.ImGui_SameLine(ctx)
                    G.color_text(ctx, G.fg, fit(OPT.dest:match("[^/]*$"), R.ImGui_GetContentRegionAvail(ctx)))
                    if R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, OPT.dest) end
                end
            end
            local bad_dest = OPT.dest and (OPT.dest .. "/"):sub(1, #S.root + 1):lower() == (S.root .. "/"):lower()
            if bad_dest then G.color_text(ctx, G.bad, "Inside the scanned folder") end
            local inside = open_projects_inside(S.root)
            if inside then
                G.color_text(ctx, G.bad, "Open in REAPER:")
                G.dim_text(ctx, fit(inside:match("[^/]*$"), R.ImGui_GetContentRegionAvail(ctx)))
            end
            local no_tool = OPT.compress and t.convert.n > 0 and not (C.find_tool("ffmpeg") and C.find_tool("ffprobe"))
            if no_tool then G.color_text(ctx, G.bad, "ffmpeg not found") end
            if S.msg then G.color_text(ctx, G.bad, S.msg) end
            local todo = t.n - (OPT.compress and 0 or t.convert.n)
            R.ImGui_SetCursorPosY(ctx, R.ImGui_GetWindowHeight(ctx) - R.ImGui_GetFrameHeightWithSpacing(ctx) * 1.6)
            if G.button(ctx, "Cancel", G.S(110), nil, "plain") then R.ImGui_CloseCurrentPopup(ctx); S.modal = nil end
            R.ImGui_SameLine(ctx)
            G.align_right(ctx, G.S(110))
            R.ImGui_BeginDisabled(ctx, inside ~= nil or no_tool or bad_dest or todo == 0)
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
            local del, n = 0, 0
            for _, k in ipairs(KIND_ORDER) do
                if k ~= "convert" or OPT.compress then del, n = del + t[k].size, n + t[k].n end
            end
            G.title(ctx, OPT.dest and "Move to folder" or "Move to Trash")
            if OPT.dest then G.dim_text(ctx, fit(OPT.dest, R.ImGui_GetContentRegionAvail(ctx))) end
            G.big_text(ctx, fmt_size(del), 28, G.bad)
            G.dim_text(ctx, string.format("%d files", n))
            local wait = 2 - (R.time_precise() - S.confirm_t)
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

local PHASE_LABEL = { convert = "Converting", check = "Verifying", backup = "Backing up projects", rewrite = "Updating projects", trash = "Moving to Trash" }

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
        frac = run.done_bytes / math.max(1, run.bytes)
        text = string.format("%d / %d", run.done_n or 0, #run.jobs)
    elseif run.phase == "rewrite" then
        frac = run.todo and run.ri / math.max(1, #run.todo) or 0
        text = run.cur and run.cur:match("[^/]*$") or ""
    elseif run.phase == "trash" then
        frac = run.list and run.ti / math.max(1, #run.list) or 0
        text = run.list and string.format("%d / %d", run.ti, #run.list) or ""
    elseif run.phase == "check" then
        frac = run.ki and run.ki / math.max(1, #run.keys) or 0
    elseif run.phase == "backup" then
        frac = -R.time_precise()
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
        if R.ImGui_IsItemHovered(ctx) then R.ImGui_SetTooltip(ctx, r.dest and ("Net. Moved to " .. r.dest) or "Net. Empty the Trash to reclaim it.") end
        R.ImGui_Dummy(ctx, 1, G.S(6))
        G.dim_text(ctx, string.format("%s  %s  (%d files)", r.dest and "Moved" or "Trash", fmt_size(r.trashed), r.trashed_n))
        G.dim_text(ctx, string.format("New  %s  (%d files)", fmt_size(r.new_bytes), r.converted))
    end
    if #r.fails > 0 then
        R.ImGui_Dummy(ctx, 1, G.S(6))
        G.color_text(ctx, G.warn, #r.fails .. " failed")
        if R.ImGui_BeginChild(ctx, "##fl", -1, G.S(110)) then
            for i = 1, math.min(#r.fails, 60) do
                G.dim_text(ctx, fit(r.fails[i].path:match("[^/]*$") .. "   " .. r.fails[i].why, R.ImGui_GetContentRegionAvail(ctx)))
            end
            if #r.fails > 60 then G.dim_text(ctx, "+" .. (#r.fails - 60)) end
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
    elseif S.mode == "scan" then draw_scan(ctx)
    elseif S.mode == "review" then draw_review(ctx)
    elseif S.mode == "run" then draw_run(ctx)
    elseif S.mode == "done" then draw_done(ctx) end
    if S.mode == "review" then draw_modals(ctx) end
end

-- Closed half-way: stop the background work. Projects already updated and the originals both stay valid.
local function on_exit()
    if S.scan and not S.scan.done then C.cancel_scan(S.scan) end
    local run = S.run
    if run and (run.phase == "convert" or run.phase == "check") then
        C.cancel_convert(run.h)
        for _, r in ipairs(C.poll_convert(run.h)) do if r.ok then run.conv[r.src] = r end end
        discard_output(run)
    end
end

local opts
opts = {
    w = 820, h = 640, min_w = 760, min_h = 420, on_exit = on_exit,
    flags = R.ImGui_WindowFlags_NoCollapse() | R.ImGui_WindowFlags_NoScrollbar() | R.ImGui_WindowFlags_NoScrollWithMouse(),
}
G.run(ctx, "Project slimmer", function(c)
    main(c)
    opts.esc = S.mode ~= "run"      -- Esc must not abandon a clean-up half-way
    return true
end, opts)
