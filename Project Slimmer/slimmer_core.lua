--[[
    slimmer_core.lua  -  scan / plan / rewrite engine for Lyx_Project slimmer.
    No REAPER or ImGui calls in here, so it runs (and is tested) with plain `lua`.
    macOS only for now (find / stat / gzip / osascript).

    Flow:
      s = C.new_scan(root, opts)        -- opts.locks = {"name part", ...}
      repeat until C.step(s, 0.03)      -- incremental, call once per frame
      s.envs[i].items                   -- what can be deleted / converted
      C.rewrite_rpp(...)                -- after conversion: point projects at the new files
      C.trash(paths)                    -- Finder trash
]]

local C = {}

C.MIN_VIDEO = 500 * 1024 * 1024
C.AUDIO = { wav = 1, wave = 1, aif = 1, aiff = 1, flac = 1, mp3 = 1, ogg = 1, wv = 1, m4a = 1, caf = 1 }
C.VIDEO = { mp4 = 1, mov = 1 }

-- ---------------------------------------------------------------- paths
local function ext(p) return (p:match("%.([^./\\]+)$") or ""):lower() end
local function base(p) return p:match("([^/\\]*)$") end
local function dir(p) return p:match("^(.*)/[^/]*$") or "" end
local function isabs(p) return p:sub(1, 1) == "/" end
local function key(p) return p:lower() end

local function normalize(p)
    local abs, out = isabs(p), {}
    for part in p:gmatch("[^/]+") do
        if part == "." then
        elseif part == ".." then
            if #out > 0 and out[#out] ~= ".." then out[#out] = nil elseif not abs then out[#out + 1] = ".." end
        else out[#out + 1] = part end
    end
    return (abs and "/" or "") .. table.concat(out, "/")
end

local function join(a, b)
    if isabs(b) then return normalize(b) end
    return normalize(a .. "/" .. b)
end

local function relpath(from, to)
    local f, t = {}, {}
    for x in from:gmatch("[^/]+") do f[#f + 1] = x end
    for x in to:gmatch("[^/]+") do t[#t + 1] = x end
    local i = 1
    while i <= #f and i <= #t - 1 and f[i]:lower() == t[i]:lower() do i = i + 1 end
    local out = {}
    for _ = i, #f do out[#out + 1] = ".." end
    for j = i, #t do out[#out + 1] = t[j] end
    return table.concat(out, "/")
end

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function fexists(p)
    local f = io.open(p, "rb")
    if not f then return false end
    local a, err = f:read(0)
    f:close()
    return a ~= nil or err == nil
end

local function readfile(p)
    local f, err = io.open(p, "rb")
    if not f then return nil, err end
    local s = f:read("a")
    f:close()
    return s
end

C.normalize, C.join, C.relpath, C.q, C.fexists, C.ext, C.base, C.dir = normalize, join, relpath, q, fexists, ext, base, dir

-- ---------------------------------------------------------------- listing
function C.list_files(root)
    local out = {}
    local p = io.popen("/usr/bin/find " .. q(root) ..
        " -type f -print0 2>/dev/null | /usr/bin/xargs -0 /usr/bin/stat -f '%z|%m|%N' 2>/dev/null")
    if not p then return out end
    for line in p:lines() do
        local sz, mt, path = line:match("^(%d+)|(%d+)|(.+)$")
        if sz and base(path) ~= ".DS_Store" then out[#out + 1] = { path = path, size = tonumber(sz), mtime = tonumber(mt) } end
    end
    p:close()
    return out
end

-- ---------------------------------------------------------------- rpp parsing
-- Every media reference is "<SOURCE TYPE" followed by a FILE line. Returns the
-- entries with byte offsets (so a rewrite never touches anything else, CRLF included).
function C.parse_rpp(text)
    local ents, pos = {}, 1
    while true do
        local s, _, _, ts, typ, te = text:find("<SOURCE([ \t]+)()([%w_]+)()", pos)
        if not s then break end
        pos = te
        local nl = text:match("^[^\r\n]*[\r\n]+[ \t]*()", te)
        if nl then
            local ps, pe, path, qc
            local fs, fe, quote = text:find("^FILE[ \t]+([\"'`])", nl)
            if fs then
                local close = text:find(quote, fe + 1, true)
                if close then ps, pe, path, qc = fe + 1, close - 1, text:sub(fe + 1, close - 1), quote end
            else
                local a, b, w, pth = text:find("^FILE([ \t]+)([^%s\"'`][^%s]*)", nl)
                if a then ps, pe, path = a + 4 + #w, b, pth end
            end
            if ps and path ~= "" then
                ents[#ents + 1] = { type = typ, ts = ts, te = te - 1, ps = ps, pe = pe, path = path, quote = qc }
            end
        end
    end
    local info = {
        fx = (text:find("ReaSamplOmatic", 1, true) or text:find("ReaVerb", 1, true)) and true or false,
        rp = text:match('\n%s*RECORD_PATH%s+"([^"]*)"') or "",
    }
    return ents, info
end

-- ---------------------------------------------------------------- scan
local function tick(s) if os.clock() > s.deadline then coroutine.yield() end end

local function run_scan(s)
    local root = s.root:gsub("/+$", "")
    s.root = root

    s.phase = "list"
    local files = s.list and s.list(root) or C.list_files(root)
    coroutine.yield()

    -- file tables
    local byname, fileset, rpps = {}, {}, {}
    for _, f in ipairs(files) do
        f.ext = ext(f.path)
        f.key = key(f.path)
        f.rel = f.path:sub(#root + 2)
        fileset[f.key] = f
        local n = base(f.path):lower()
        local l = byname[n]
        if not l then byname[n] = { f } else l[#l + 1] = f end
        if f.ext == "rpp" then rpps[#rpps + 1] = f end
    end
    s.files, s.byname, s.fileset = files, byname, fileset

    -- environments: first folder under root, or the root itself when it holds projects directly
    local root_mode = false
    for _, r in ipairs(rpps) do if dir(r.path) == root then root_mode = true end end
    local function env_of(path)
        if root_mode then return base(root) end
        return path:sub(#root + 2):match("^([^/]+)/") or base(root)
    end

    local parent = {}
    local function find(x)
        parent[x] = parent[x] or x
        while parent[x] ~= x do parent[x] = parent[parent[x]]; x = parent[x] end
        return x
    end
    local function union(a, b) a, b = find(a), find(b); if a ~= b then parent[b] = a end end
    for _, f in ipairs(files) do find(env_of(f.path)) end

    local function resolve(ref, rdir, rp, envname)
        if ref:find("\\", 1, true) and not ref:find("/", 1, true) then ref = ref:gsub("\\", "/") end
        local p = join(rdir, ref)
        local f = fileset[key(p)]
        if f then return "exact", { f } end
        if not isabs(ref) and not ref:find("/", 1, true) and rp and rp ~= "" then
            f = fileset[key(join(join(rdir, rp), ref))]
            if f then return "exact", { f } end
        end
        if fexists(p) then return "outside", { { path = p, outside = true } } end
        local list = byname[base(ref):lower()]
        if not list then return "missing", {} end
        local mine = {}
        for _, c in ipairs(list) do if env_of(c.path) == envname then mine[#mine + 1] = c end end
        if #mine > 0 then list = mine end
        if #list == 1 then return "name", list end
        local rc = {}
        for x in ref:gmatch("[^/\\]+") do rc[#rc + 1] = x:lower() end
        local best, bestn, tie = nil, -1, false
        for _, c in ipairs(list) do
            local cc, n = {}, 0
            for x in c.path:gmatch("[^/]+") do cc[#cc + 1] = x:lower() end
            while n < #rc and n < #cc and rc[#rc - n] == cc[#cc - n] do n = n + 1 end
            if n > bestn then best, bestn, tie = c, n, false elseif n == bestn then tie = true end
        end
        if not tie then return "name", { best } end
        return "ambig", list
    end
    s.resolve = resolve

    -- parse every project
    s.phase = "parse"
    s.total = #rpps
    local prec = {}
    for i, r in ipairs(rpps) do
        s.prog = i
        s.cur = r.rel
        tick(s)
        local text = readfile(r.path)
        local rec = { path = r.path, rel = r.rel, dir = dir(r.path), env = env_of(r.path), refs = {}, size = r.size,
                      rp = "", fx = false }
        if text then
            local ents, info = C.parse_rpp(text)
            rec.fx, rec.rp = info.fx, info.rp
            for _, e in ipairs(ents) do
                local kind, targets = resolve(e.path, rec.dir, rec.rp, rec.env)
                rec.refs[#rec.refs + 1] = { type = e.type, ref = e.path, kind = kind, targets = targets }
                if kind == "exact" or kind == "name" then
                    local te = env_of(targets[1].path)
                    if not targets[1].outside and te ~= rec.env then union(rec.env, te) end
                end
            end
        else
            rec.unreadable = true
        end
        prec[#prec + 1] = rec
        coroutine.yield()
    end
    s.rpps = prec

    -- merged environments
    s.phase = "plan"
    local envs, byroot = {}, {}
    local function env_for(name)
        local r = find(name)
        local e = byroot[r]
        if not e then
            e = { names = {}, files = {}, rpps = {}, items = {}, concerns = {}, root = r, strip = not root_mode }
            byroot[r] = e
            envs[#envs + 1] = e
        end
        return e
    end
    for _, f in ipairs(files) do
        local n = env_of(f.path)
        local e = env_for(n)
        e.files[#e.files + 1] = f
        f.env = e
        e.seen = e.seen or {}
        if not e.seen[n] then e.seen[n] = true; e.names[#e.names + 1] = n end
    end
    for _, r in ipairs(prec) do
        local e = env_for(r.env)
        e.rpps[#e.rpps + 1] = r
        r.envobj = e
    end
    for _, e in ipairs(envs) do
        table.sort(e.names)
        e.name = table.concat(e.names, " + ")
        e.locked = false
        for _, pat in ipairs(s.locks or {}) do
            for _, n in ipairs(e.names) do if n:find(pat, 1, true) then e.locked = true end end
        end
    end
    table.sort(envs, function(a, b) return a.name < b.name end)
    s.envs = envs

    -- per-environment analysis
    for _, e in ipairs(envs) do
        tick(s)
        local used, dirs_of, maybe = {}, {}, {}
        local c = e.concerns
        c.missing, c.ambig, c.cross, c.fx, c.shared, c.byname, c.unreadable = {}, {}, {}, {}, {}, {}, {}
        local media_dirs = {}
        for _, r in ipairs(e.rpps) do
            if r.unreadable then c.unreadable[#c.unreadable + 1] = { rpp = r.rel } end
            if r.fx then c.fx[#c.fx + 1] = { rpp = r.rel } end
            local rp = r.rp ~= "" and join(r.dir, r.rp) or r.dir
            media_dirs[rp:lower()] = true
            for _, ref in ipairs(r.refs) do
                if ref.kind == "missing" then
                    c.missing[#c.missing + 1] = { rpp = r.rel, ref = ref.ref }
                    maybe[base(ref.ref):lower()] = true
                elseif ref.kind == "ambig" then
                    c.ambig[#c.ambig + 1] = { rpp = r.rel, ref = ref.ref, n = #ref.targets }
                    maybe[base(ref.ref):lower()] = true
                    for _, t in ipairs(ref.targets) do
                        used[t.key] = used[t.key] or { rpps = {}, n = 0, wave = false }
                        used[t.key].n = used[t.key].n + 1
                    end
                elseif ref.kind == "exact" or ref.kind == "name" then
                    local t = ref.targets[1]
                    if not t.outside then
                        local u = used[t.key]
                        if not u then u = { rpps = {}, n = 0, wave = false }; used[t.key] = u end
                        if not u.rpps[r.path] then u.rpps[r.path] = true; u.n = u.n + 1 end
                        if ref.type == "WAVE" then u.wave = true end
                        dirs_of[t.key] = dirs_of[t.key] or {}
                        dirs_of[t.key][r.dir] = true
                        if ref.kind == "name" then
                            c.byname[#c.byname + 1] = { rpp = r.rel, ref = ref.ref, file = t.rel }
                        end
                        if t.path:sub(1, #r.dir + 1) ~= r.dir .. "/" then
                            c.cross[#c.cross + 1] = { rpp = r.rel, file = t.rel }
                        end
                    end
                end
            end
        end
        for k, d in pairs(dirs_of) do
            local n = 0
            for _ in pairs(d) do n = n + 1 end
            if n > 1 then c.shared[#c.shared + 1] = { file = fileset[k].rel, n = n } end
        end

        local function in_media(f)
            local d = dir(f.path):lower()
            for md in pairs(media_dirs) do
                if d == md or d:sub(1, #md + 1) == md .. "/" then return true end
            end
            return false
        end
        local risky = #c.missing > 0 or #c.ambig > 0 or #c.fx > 0 or #c.unreadable > 0
        e.risky = risky

        for _, f in ipairs(e.files) do
            local u = used[f.key]
            local it
            if C.VIDEO[f.ext] and f.size >= C.MIN_VIDEO then
                it = { kind = "video", refs = u and u.n or 0, checked = true }
            elseif f.ext == "wav" and u and u.wave then
                it = { kind = "wav", refs = u.n, checked = true }
            elseif C.AUDIO[f.ext] and not u and not maybe[base(f.path):lower()] then
                it = { kind = "unused", refs = 0, checked = (not risky) and in_media(f) }
            elseif f.ext == "rpp-undo" then
                it = { kind = "undo", refs = 0, checked = false }
            elseif f.ext == "rpp-bak" then
                it = { kind = "bak", refs = 0, checked = false }
            end
            if it then
                it.path, it.rel, it.size, it.env, it.mtime = f.path, f.rel, f.size, e, f.mtime or 0
                if e.locked then it.checked = false end
                e.items[#e.items + 1] = it
            end
        end
        table.sort(e.items, function(a, b) return a.rel < b.rel end)
        coroutine.yield()
    end
    s.phase = "done"
end

function C.new_scan(root, opts)
    opts = opts or {}
    local s = { root = root, locks = opts.locks, list = opts.list, phase = "list", prog = 0, total = 1, done = false }
    s.co = coroutine.create(run_scan)
    return s
end

-- Advances the scan for about `budget` seconds. Returns true when finished.
function C.step(s, budget)
    if s.done then return true end
    s.deadline = os.clock() + (budget or 0.03)
    while not s.done and os.clock() < s.deadline do
        local ok, err = coroutine.resume(s.co, s)
        if not ok then s.err = err; s.done = true
        elseif coroutine.status(s.co) == "dead" then s.done = true end
    end
    return s.done
end

-- ---------------------------------------------------------------- conversion
local CONVERT_SH = [[#!/bin/bash
# $1 = source wav, $2 = destination without extension
src="$1"; base="$2"
FF="${SLIM_FFMPEG:-ffmpeg}"; FP="${SLIM_FFPROBE:-ffprobe}"
OUT="$SLIM_RESULT"
tmp="${base}.slimtmp"
fail() { rm -f "$tmp"; printf 'FAIL\t%s\t%s\n' "$src" "$1" >> "$OUT"; exit 0; }
[ -e "$SLIM_STOP" ] && exit 0
info=$("$FP" -v error -select_streams a:0 -show_entries stream=codec_name,channels -of default=nw=1 "$src" 2>/dev/null) || fail "probe"
codec=$(printf '%s\n' "$info" | sed -n 's/^codec_name=//p')
ch=$(printf '%s\n' "$info" | sed -n 's/^channels=//p')
case "$codec" in
  pcm_s16le|pcm_s24le) if [ "${ch:-0}" -le 8 ]; then fmt=flac; ext=flac; else fmt=wavpack; ext=wv; fi ;;
  pcm_s32le|pcm_f32le|pcm_u8) fmt=wavpack; ext=wv ;;
  *) fail "codec $codec" ;;
esac
dst="${base}.${ext}"; n=1
while [ -e "$dst" ]; do n=$((n+1)); dst="${base}_slim${n}.${ext}"; done
if [ "$fmt" = flac ]; then
  "$FF" -v error -nostdin -y -i "$src" -map 0:a:0 -map_metadata 0 -c:a flac -compression_level 8 -f flac "$tmp" 2>/dev/null || fail "encode"
else
  "$FF" -v error -nostdin -y -i "$src" -map 0:a:0 -map_metadata 0 -c:a wavpack -f wv "$tmp" 2>/dev/null || fail "encode"
fi
a=$("$FF" -v error -nostdin -i "$src" -map 0:a:0 -vn -c:a pcm_f64le -f md5 - 2>/dev/null)
b=$("$FF" -v error -nostdin -i "$tmp" -map 0:a:0 -vn -c:a pcm_f64le -f md5 - 2>/dev/null)
[ -n "$a" ] && [ "$a" = "$b" ] || fail "verify"
mv "$tmp" "$dst" || fail "move"
touch -r "$src" "$dst" 2>/dev/null
printf 'OK\t%s\t%s\t%s\t%s\n' "$src" "$dst" "$(stat -f%z "$src")" "$(stat -f%z "$dst")" >> "$OUT"
]]

function C.find_tool(name)
    for _, d in ipairs({ "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin" }) do
        if fexists(d .. "/" .. name) then return d .. "/" .. name end
    end
end

-- jobs = { {src=, base=}, ... }. Starts a background run; returns the job handle.
function C.start_convert(jobs, opts)
    opts = opts or {}
    local ff, fp = C.find_tool("ffmpeg"), C.find_tool("ffprobe")
    if not ff or not fp then return nil, "ffmpeg not found" end
    local tmpd = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "")
    local wd = string.format("%s/LyxSlimmer_%d_%d", tmpd, os.time(), math.random(1000, 9999))
    os.execute("/bin/mkdir -p " .. q(wd))
    local f = assert(io.open(wd .. "/convert.sh", "wb")); f:write(CONVERT_SH); f:close()
    f = assert(io.open(wd .. "/jobs.bin", "wb"))
    for _, j in ipairs(jobs) do f:write(j.src, "\0", j.base, "\0") end
    f:close()
    local h = { dir = wd, result = wd .. "/result.tsv", stop = wd .. "/STOP", done = wd .. "/DONE", offset = 0, total = #jobs }
    io.open(h.result, "wb"):close()
    os.execute(string.format(
        "cd %s && SLIM_FFMPEG=%s SLIM_FFPROBE=%s SLIM_RESULT=%s SLIM_STOP=%s nohup /bin/sh -c '/usr/bin/xargs -0 -n 2 -P %d /bin/bash ./convert.sh < jobs.bin; /usr/bin/touch DONE' >/dev/null 2>&1 &",
        q(wd), q(ff), q(fp), q(h.result), q(h.stop), opts.parallel or 6))
    return h
end

-- New result lines since the last call: { {ok=true, src=, dst=, ssize=, dsize=} | {ok=false, src=, why=} }
function C.poll_convert(h)
    local out = {}
    local f = io.open(h.result, "rb")
    if f then
        f:seek("set", h.offset)
        local chunk = f:read("a") or ""
        f:close()
        local used = 0
        for line in chunk:gmatch("([^\n]*\n)") do
            used = used + #line
            local p = {}
            for x in (line:gsub("\n$", "") .. "\t"):gmatch("([^\t]*)\t") do p[#p + 1] = x end
            if p[1] == "OK" then
                out[#out + 1] = { ok = true, src = p[2], dst = p[3], ssize = tonumber(p[4]), dsize = tonumber(p[5]) }
            elseif p[1] == "FAIL" then
                out[#out + 1] = { ok = false, src = p[2], why = p[3] }
            end
        end
        h.offset = h.offset + used
    end
    h.finished = fexists(h.done)
    return out
end

function C.cancel_convert(h) io.open(h.stop, "wb"):close() end

function C.cleanup_convert(h) os.execute("/bin/rm -rf " .. q(h.dir)) end

-- ---------------------------------------------------------------- rewrite
-- mapping[key(old path)] = { new = abs path, tag = "FLAC" | ... }
-- Returns number of entries changed, or nil + error. Original is kept as <name>.slimbak.gz.
function C.rewrite_rpp(s, rec, mapping)
    local text, err = readfile(rec.path)
    if not text then return nil, err end
    local ents = C.parse_rpp(text)
    local parts, last, n, news = {}, 1, 0, {}
    for _, e in ipairs(ents) do
        local kind, targets = s.resolve(e.path, rec.dir, rec.rp, rec.env)
        if (kind == "exact" or kind == "name") and #targets == 1 and not targets[1].outside and e.type == "WAVE" then
            local m = mapping[targets[1].key]
            if m then
                local newref
                local literal = key(join(rec.dir, e.path)) == targets[1].key
                if isabs(e.path) and literal then newref = m.new
                elseif literal then newref = (e.path:gsub("[^/\\]*$", base(m.new)))
                else newref = relpath(rec.dir, m.new) end
                parts[#parts + 1] = text:sub(last, e.ts - 1)
                parts[#parts + 1] = m.tag
                parts[#parts + 1] = text:sub(e.te + 1, e.ps - 1)
                parts[#parts + 1] = newref
                last = e.pe + 1
                n = n + 1
                news[#news + 1] = isabs(newref) and newref or join(rec.dir, newref)
            end
        end
    end
    if n == 0 then return 0 end
    parts[#parts + 1] = text:sub(last)
    local out = table.concat(parts)
    local tmp = rec.path .. ".slimtmp"
    local f, e2 = io.open(tmp, "wb")
    if not f then return nil, e2 end
    f:write(out)
    f:close()
    -- re-read and check every new reference exists
    local back = readfile(tmp)
    if back ~= out then os.remove(tmp); return nil, "write check failed" end
    for _, p in ipairs(news) do
        if not fexists(p) then os.remove(tmp); return nil, "missing " .. p end
    end
    local bak = rec.path .. ".slimbak.gz"
    if fexists(bak) then bak = rec.path .. "." .. os.time() .. ".slimbak.gz" end
    local ok = os.execute("/usr/bin/gzip -c " .. q(rec.path) .. " > " .. q(bak))
    if not ok then os.remove(tmp); return nil, "backup failed" end
    local mv, e3 = os.rename(tmp, rec.path)
    if not mv then os.remove(tmp); return nil, e3 end
    return n
end

-- ---------------------------------------------------------------- selection
-- Shift-click: every box between `a` and `b` (in display order) takes `value`.
function C.range_select(order, a, b, value, set)
    local ia, ib
    for i, it in ipairs(order) do
        if it == a then ia = i end
        if it == b then ib = i end
    end
    if not ia or not ib then return false end
    if ia > ib then ia, ib = ib, ia end
    for i = ia, ib do
        if set then set(order[i], value) else order[i].checked = value end
    end
    return true
end

-- Command-click: only `keep` stays ticked.
function C.select_only(items, keep)
    for _, it in ipairs(items) do it.checked = (it == keep) end
end

-- ---------------------------------------------------------------- trash
local function as_str(p) return '"' .. p:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"' end

-- Moves files to the Finder trash (Finder keeps "Put Back"). opts.mv_only skips Finder and moves
-- into ~/.Trash instead (same volume only). Returns the paths that are still there.
function C.trash(paths, on_progress, opts)
    opts = opts or {}
    local left = {}
    local tmpd = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "")
    local i, n = 1, #paths
    while i <= n do
        local j = math.min(i + 99, n)
        if not opts.mv_only then
            local list = {}
            for k = i, j do list[#list + 1] = "POSIX file " .. as_str(paths[k]) end
            local sf = tmpd .. "/LyxSlimmer_trash.applescript"
            local f = io.open(sf, "wb")
            f:write('tell application "Finder" to delete {' .. table.concat(list, ", ") .. "}\n")
            f:close()
            os.execute("/usr/bin/osascript " .. q(sf) .. " >/dev/null 2>&1")
            os.remove(sf)
        end
        for k = i, j do
            if fexists(paths[k]) then
                local home = os.getenv("HOME") or ""
                os.execute(string.format("/bin/mv -n %s %s >/dev/null 2>&1", q(paths[k]),
                    q(string.format("%s/.Trash/%s_%d_%d", home, base(paths[k]), os.time(), k))))
            end
            if fexists(paths[k]) then left[#left + 1] = paths[k] end
        end
        if on_progress then on_progress(j, n) end
        i = j + 1
    end
    return left
end

return C
