--[[
    slimmer_core.lua  -  scan / plan / rewrite engine for Lyx_Project slimmer.
    No REAPER or ImGui calls in here, so it runs (and is tested) with plain `lua`.
    macOS only for now (find / stat / perl / gzip / osascript).

    Flow:
      s = C.new_scan(root, opts)        -- opts.locks = {"name part", ...}
      repeat until C.step(s, 0.03)      -- incremental, call once per frame
      s.envs[i].items                   -- what can be deleted / converted
      C.start_backup(paths)             -- gzip the projects about to change
      C.rewrite_rpp(...)                -- after conversion: point projects at the new files
      C.trash(paths)                    -- Finder trash
      C.move(paths, root, dest)         -- or into a folder, keeping each file's place
]]

local C = {}

-- Wall clock for the frame budget. REAPER sets time_precise: os.clock is CPU time, which runs many
-- times too fast while other threads are busy.
C.clock = os.clock
C.AUDIO = { wav = 1, wave = 1, aif = 1, aiff = 1, flac = 1, mp3 = 1, ogg = 1, wv = 1, m4a = 1, caf = 1 }
C.VIDEO = { mp4 = 1, mov = 1 }
-- uncompressed formats that can be packed losslessly (FLAC / WavPack)
C.PCM = { wav = 1, wave = 1, aif = 1, aiff = 1 }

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
    local n = f:seek("end")        -- a known size reads twice as fast as "a"
    f:seek("set")
    local s = n and n > 0 and f:read(n) or f:read("a")
    f:close()
    return s
end

C.normalize, C.join, C.relpath, C.q, C.fexists, C.ext, C.base, C.dir = normalize, join, relpath, q, fexists, ext, base, dir

-- ---------------------------------------------------------------- background jobs
local tmp_root = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "")
local seq = 0

-- Runs shell text in its own temp folder without blocking. files = { name = content } is written first.
local function spawn(cmd, files)
    seq = seq + 1
    local wd = string.format("%s/LyxSlimmer_%d_%d_%d", tmp_root, os.time(), seq, math.random(1000, 9999))
    os.execute("/bin/mkdir -p " .. q(wd))
    for name, content in pairs(files or {}) do
        local f = assert(io.open(wd .. "/" .. name, "wb"))
        f:write(content)
        f:close()
    end
    os.execute(string.format("cd %s && nohup /bin/sh -c %s >/dev/null 2>&1 &", q(wd), q(cmd .. "\n/usr/bin/touch DONE")))
    return { dir = wd, done = wd .. "/DONE" }
end

function C.cleanup(h) os.execute("/bin/rm -rf " .. q(h.dir)) end

local function ncpu()
    if not C.ncpu then
        local p = io.popen("/usr/sbin/sysctl -n hw.ncpu 2>/dev/null")
        C.ncpu = p and tonumber(p:read("l") or "") or 4
        if p then p:close() end
    end
    return C.ncpu
end
local function workers() return math.max(2, math.min(12, ncpu() // 2)) end

-- ---------------------------------------------------------------- listing
local STAT = "/usr/bin/stat -L -f '%z|%m|%d:%i|%N'"
-- The same lines from perl: about 50x faster than stat on tens of thousands of files.
local STAT_PL = [[/usr/bin/perl -0ne 'chomp; my @s=stat $_ or next; print "$s[7]|$s[9]|$s[0]:$s[1]|$_\n"']]
local has_perl = fexists("/usr/bin/perl")

local function parse_list(text)
    local out = {}
    for line in text:gmatch("[^\n]+") do
        local sz, mt, id, path = line:match("^(%d+)|(%-?%d+)|(%d+:%d+)|(.+)$")
        if sz and base(path) ~= ".DS_Store" then
            out[#out + 1] = { path = path, size = tonumber(sz), mtime = tonumber(mt), id = id }
        end
    end
    return out
end

-- ---------------------------------------------------------------- audio named inside FX
-- Samplers and reverbs keep file names inside their saved state (base64), where the project text
-- doesn't show them. Prints "project NUL name NUL" for every media file name found there.
local FX_PL = [[
use strict; use MIME::Base64;
my $ext=qr/wave?|aiff?|flac|mp3|ogg|wv|m4a|caf|mp4|mov/i;
sub scan { my ($b,$s)=@_;
  while ($$b =~ /\.(?:$ext)(?![A-Za-z0-9])/g) {
    my $e=pos $$b; my $n=substr $$b,($e>255 ? $e-255 : 0),($e>255 ? 255 : $e);
    $n =~ s/^.*[\0-\x1f\/\\:"<>|*?]//s; $s->{lc $n}=1 if length $n>4 }
  while ($$b =~ /\.\0(?:w\0a\0v|a\0i\0f|f\0l\0a\0c|m\0p\x003)\0/gi) {
    my $e=pos $$b; my $l=$e>510 ? 510 : $e; $l-- if $l%2; my $n=substr $$b,$e-$l,$l;
    $n=pack 'U*',unpack 'v*',$n; $n =~ s/^.*[\0-\x1f\/\\:"<>|*?]//s; utf8::encode($n); $s->{lc $n}=1 }
}
binmode STDOUT;
my $p=shift; my (%s,$buf); $buf='';
open my $f,'<:raw',$p or exit;
while (my $l=<$f>) {
  if ($l =~ m{^\s*[A-Za-z0-9+/]+={0,2}\r?$}) { $buf.=decode_base64($l); if (length $buf>8e6) { scan(\$buf,\%s); $buf=substr $buf,-600 } }
  elsif (length $buf) { scan(\$buf,\%s); $buf='' }
}
scan(\$buf,\%s);
exit unless %s;
open my $o,'>',"fx.$$" or exit; binmode $o;
print $o map {"$p\0$_\0"} sort keys %s;
]]

local fx_cache = {}      -- path|size|mtime -> { name = true }: a rescan only reads what changed
local function fx_key(r) return r.path .. "|" .. r.size .. "|" .. r.mtime end

local function start_fx_scan(rpps)
    local todo = {}
    for _, r in ipairs(rpps) do if not fx_cache[fx_key(r)] then todo[#todo + 1] = r.path .. "\0" end end
    if #todo == 0 then return nil end
    return spawn(string.format("/usr/bin/xargs -0 -n 1 -P %d /usr/bin/perl fx.pl < rpps.bin; /bin/cat fx.[0-9]* > out", workers()),
        { ["fx.pl"] = FX_PL, ["rpps.bin"] = table.concat(todo) })
end

local function finish_fx_scan(h, rpps)
    local found = {}
    if h then
        for path, name in (readfile(h.dir .. "/out") or ""):gmatch("([^%z]+)%z([^%z]+)%z") do
            found[path] = found[path] or {}
            found[path][name] = true
        end
        C.cleanup(h)
    end
    for _, r in ipairs(rpps) do
        local k = fx_key(r)
        fx_cache[k] = fx_cache[k] or found[r.path] or {}
    end
end

-- ---------------------------------------------------------------- rpp parsing
-- Every media reference is "<SOURCE TYPE" followed by a FILE line. Returns the
-- entries with byte offsets (so a rewrite never touches anything else, CRLF included).
function C.parse_rpp(text)
    local ents, pos = {}, 1
    while true do
        -- plain find first: projects can be hundreds of MB, a pattern search is ~80x slower
        local s = text:find("<SOURCE", pos, true)
        if not s then break end
        pos = s + 7
        local ts, typ, te = text:match("^[ \t]+()([%w_]+)()", pos)
        local nl = ts and text:match("^[^\r\n]*[\r\n]+[ \t]*()", te)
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
    -- both are in the project header
    local head = text:sub(1, 65536)
    local info = {
        rp = head:match('\n%s*RECORD_PATH%s+"([^"]*)"') or "",
        render = head:match('\n%s*RENDER_FILE%s+"([^"]*)"') or "",
    }
    return ents, info
end

-- ---------------------------------------------------------------- scan
local function tick(s) if C.clock() > s.deadline then coroutine.yield() end end
-- Waits for a background job, giving the frame back at once.
local function await(s, h)
    while not fexists(h.done) do s.waiting = true; coroutine.yield() end
end

-- A lock is "=folder name" (that folder only) or a plain part of a name.
function C.lock_match(lock, name)
    if lock:sub(1, 1) == "=" then return name == lock:sub(2) end
    return lock ~= "" and name:find(lock, 1, true) ~= nil
end

local function run_scan(s)
    local root = s.root:gsub("/+$", "")
    s.root = root

    s.phase = "list"
    s.job = spawn("/usr/bin/find " .. q(root) .. " -type f -print0 | " ..
        (has_perl and STAT_PL or "/usr/bin/xargs -0 " .. STAT) .. " > list")
    await(s, s.job)
    local files = parse_list(readfile(s.job.dir .. "/list") or "")
    C.cleanup(s.job)
    s.job = nil

    -- file tables
    local byname, fileset, byid, rpps = {}, {}, {}, {}
    for _, f in ipairs(files) do
        f.ext = ext(f.path)
        f.key = key(f.path)
        f.rel = f.path:sub(#root + 2)
        fileset[f.key] = f
        byid[f.id] = byid[f.id] or f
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

    -- A path that exists but isn't in the list is outside the folder - or the same file spelled
    -- another way (accents composed differently, a link). Ask the disk which one it is.
    local real = {}
    local function same_file(path)
        if real[path] == nil then
            local h = io.popen(STAT .. " " .. q(path) .. " 2>/dev/null")
            local hit = h and parse_list(h:read("a") or "")[1]
            if h then h:close() end
            real[path] = hit and byid[hit.id] or false
        end
        return real[path]
    end

    local function resolve(ref, rdir, rp, envname)
        if ref:find("\\", 1, true) and not ref:find("/", 1, true) then ref = ref:gsub("\\", "/") end
        local p = join(rdir, ref)
        local f = fileset[key(p)]
        if f then return "exact", { f } end
        if not isabs(ref) and not ref:find("/", 1, true) and rp and rp ~= "" then
            f = fileset[key(join(join(rdir, rp), ref))]
            if f then return "exact", { f } end
        end
        if fexists(p) then
            f = same_file(p)
            if f then return "exact", { f } end
            return "outside", { { path = p, outside = true } }
        end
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
    if has_perl then s.job = start_fx_scan(rpps) end
    for i, r in ipairs(rpps) do
        s.prog = i
        s.cur = r.rel
        tick(s)
        local text = readfile(r.path)
        local rec = { path = r.path, rel = r.rel, dir = dir(r.path), env = env_of(r.path), refs = {}, size = r.size,
                      rp = "", render = "", file = r }
        if text then
            local ents, info = C.parse_rpp(text)
            rec.rp, rec.render = info.rp, info.render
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
        tick(s)
    end
    s.rpps = prec
    s.cur = nil
    if has_perl then
        s.phase = "fx"
        if s.job then await(s, s.job) end
        finish_fx_scan(s.job, rpps)
        s.job = nil
    end

    -- files an FX names: the ones beside the project, else every file with that name
    local in_fx = {}
    for _, rec in ipairs(prec) do
        rec.fx = {}
        for n in pairs(has_perl and fx_cache[fx_key(rec.file)] or {}) do
            local list, mine = byname[n] or {}, {}
            for _, f in ipairs(list) do if env_of(f.path) == rec.env then mine[#mine + 1] = f end end
            for _, f in ipairs(#mine > 0 and mine or list) do
                in_fx[f.key] = true
                rec.fx[#rec.fx + 1] = f
            end
        end
    end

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
            for _, n in ipairs(e.names) do if C.lock_match(pat, n) then e.locked = true end end
        end
    end
    table.sort(envs, function(a, b) return a.name < b.name end)
    s.envs = envs

    -- per-environment analysis
    for _, e in ipairs(envs) do
        tick(s)
        local used, dirs_of, maybe, flags, cross = {}, {}, {}, {}, {}
        local function flag(k, name, v) flags[k] = flags[k] or {}; flags[k][name] = v or true end
        -- each note has `go`: the path of the row it is about
        local c = e.concerns
        c.missing, c.ambig, c.fx, c.shared, c.byname, c.unreadable = {}, {}, {}, {}, {}, {}
        local media_dirs, render_dirs = {}, {}
        for _, r in ipairs(e.rpps) do
            if r.unreadable then
                c.unreadable[#c.unreadable + 1] = { rpp = r.rel, go = r.path }
                flag(r.file.key, "unreadable")
            end
            for _, f in ipairs(r.fx) do c.fx[#c.fx + 1] = { rpp = r.rel, file = f.rel, go = f.path } end
            local rp = r.rp ~= "" and join(r.dir, r.rp) or r.dir
            media_dirs[rp:lower()] = true
            if r.render ~= "" then
                -- RENDER_FILE is a folder or a file name; finished mixes live there
                local d = join(r.dir, (r.render:gsub("\\", "/")))
                if ext(d) ~= "" then d = dir(d) end
                render_dirs[d:lower()] = true
            end
            for _, ref in ipairs(r.refs) do
                if ref.kind == "missing" then
                    c.missing[#c.missing + 1] = { rpp = r.rel, ref = ref.ref, go = r.path }
                    maybe[base(ref.ref):lower()] = true
                    flag(r.file.key, "missing", ((flags[r.file.key] or {}).missing or 0) + 1)
                elseif ref.kind == "ambig" then
                    c.ambig[#c.ambig + 1] = { rpp = r.rel, ref = ref.ref, n = #ref.targets, go = r.path }
                    maybe[base(ref.ref):lower()] = true
                    for _, t in ipairs(ref.targets) do
                        flag(t.key, "ambig")
                        used[t.key] = used[t.key] or { rpps = {}, n = 0, wave = false }
                        used[t.key].n = used[t.key].n + 1
                        used[t.key].keep = true
                    end
                elseif ref.kind == "exact" or ref.kind == "name" then
                    local t = ref.targets[1]
                    if not t.outside then
                        local u = used[t.key]
                        if not u then u = { rpps = {}, n = 0, wave = false }; used[t.key] = u end
                        if not u.rpps[r.path] then u.rpps[r.path] = true; u.n = u.n + 1 end
                        if ref.type == "WAVE" then u.wave = true else u.keep = true end
                        dirs_of[t.key] = dirs_of[t.key] or {}
                        dirs_of[t.key][r.dir] = true
                        if ref.kind == "name" then
                            c.byname[#c.byname + 1] = { rpp = r.rel, ref = ref.ref, file = t.rel, go = t.path }
                            flag(t.key, "byname")
                        end
                        -- stored beside another project: shared, like a file several folders use
                        if t.path:sub(1, #r.dir + 1) ~= r.dir .. "/" then cross[t.key] = true end
                    end
                end
            end
        end
        for k, d in pairs(dirs_of) do
            local n = 0
            for _ in pairs(d) do n = n + 1 end
            if n > 1 or cross[k] then
                c.shared[#c.shared + 1] = { file = fileset[k].rel, n = n, go = fileset[k].path }
                flag(k, "shared")
            end
        end
        table.sort(c.shared, function(a, b) return a.file < b.file end)

        local function under(set)
            local memo = {}
            return function(f)
                local d = dir(f.path):lower()
                if memo[d] == nil then
                    memo[d] = false
                    for md in pairs(set) do
                        if d == md or d:sub(1, #md + 1) == md .. "/" then memo[d] = true; break end
                    end
                end
                return memo[d]
            end
        end
        -- a render folder that holds the media folder says nothing about its files
        for rd in pairs(render_dirs) do
            for md in pairs(media_dirs) do
                if md == rd or md:sub(1, #rd + 1) == rd .. "/" then render_dirs[rd] = nil; break end
            end
        end
        local in_media, in_render = under(media_dirs), under(render_dirs)
        local risky = #c.missing > 0 or #c.ambig > 0 or #c.unreadable > 0 or not has_perl
        e.risky = risky

        -- every file is listed, in one kind: project | undo | bak | convert | used | unused | other
        for _, f in ipairs(e.files) do
            local u = used[f.key]
            local it = { kind = "other", checked = false, refs = u and u.n or 0, flags = flags[f.key] or {},
                         media = C.AUDIO[f.ext] and "audio" or (C.VIDEO[f.ext] and "video") or nil }
            if in_fx[f.key] then it.flags.fx = true end
            if f.ext == "rpp" then it.kind = "project"
            elseif f.ext == "rpp-undo" then it.kind = "undo"
            elseif f.ext == "rpp-bak" then it.kind = "bak"
            elseif u or in_fx[f.key] then
                -- an FX loads it, or it is used some other way: used, but not safe to rename
                if C.PCM[f.ext] and u and u.wave and not u.keep and not in_fx[f.key] then
                    it.kind, it.checked = "convert", #c.unreadable == 0
                else
                    it.kind = "used"
                end
            elseif it.media then
                it.kind = "unused"
                if maybe[base(f.path):lower()] then it.flags.maybe = true      -- might be what a project misses
                else it.checked = (not risky) and in_media(f) and not in_render(f) end
            end
            it.path, it.rel, it.size, it.env, it.mtime = f.path, f.rel, f.size, e, f.mtime or 0
            if e.locked then it.checked = false end
            e.items[#e.items + 1] = it
        end
        table.sort(e.items, function(a, b) return a.rel < b.rel end)
        coroutine.yield()
    end
    s.phase = "done"
end

function C.new_scan(root, opts)
    opts = opts or {}
    local s = { root = root, locks = opts.locks, phase = "list", prog = 0, total = 1, done = false }
    s.co = coroutine.create(run_scan)
    return s
end

-- Advances the scan for about `budget` seconds. Returns true when finished.
function C.step(s, budget)
    if s.done then return true end
    s.deadline = C.clock() + (budget or 0.03)
    s.waiting = false
    while not s.done and not s.waiting and C.clock() < s.deadline do
        local ok, err = coroutine.resume(s.co, s)
        if not ok then s.err = err; s.done = true
        elseif coroutine.status(s.co) == "dead" then s.done = true end
    end
    return s.done
end

function C.cancel_scan(s)
    s.done = true
    if s.job then C.cleanup(s.job) end
end

-- ---------------------------------------------------------------- conversion
local CONVERT_SH = [[#!/bin/bash
# $1 = source wav / aiff, $2 = destination without extension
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
  pcm_s16le|pcm_s24le|pcm_s16be|pcm_s24be) if [ "${ch:-0}" -le 8 ]; then fmt=flac; ext=flac; else fmt=wavpack; ext=wv; fi ;;
  pcm_s32le|pcm_f32le|pcm_s32be|pcm_f32be|pcm_u8) fmt=wavpack; ext=wv ;;
  *) fail "codec $codec" ;;
esac
dst="${base}.${ext}"; n=1
while [ -e "$dst" ]; do n=$((n+1)); dst="${base}_slim${n}.${ext}"; done
# one pass over the source: encode it and hash its samples at the same time
if [ "$fmt" = flac ]; then enc="-c:a flac -compression_level 8 -f flac"; else enc="-c:a wavpack -f wv"; fi
a=$("$FF" -v error -nostdin -y -i "$src" -map 0:a:0 -map_metadata 0 $enc "$tmp" -map 0:a:0 -c:a pcm_f64le -f md5 - 2>/dev/null) || fail "encode"
b=$("$FF" -v error -nostdin -i "$tmp" -map 0:a:0 -vn -c:a pcm_f64le -f md5 - 2>/dev/null)
[ -n "$a" ] && [ "$a" = "$b" ] || fail "verify"
[ -e "$SLIM_STOP" ] && { rm -f "$tmp"; exit 0; }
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
    local list = {}
    for _, j in ipairs(jobs) do list[#list + 1] = j.src .. "\0" .. j.base .. "\0" end
    local h = spawn(string.format(
        "SLIM_FFMPEG=%s SLIM_FFPROBE=%s SLIM_RESULT=\"$PWD/result.tsv\" SLIM_STOP=\"$PWD/STOP\" /usr/bin/xargs -0 -n 2 -P %d /bin/bash ./convert.sh < jobs.bin",
        q(ff), q(fp), opts.parallel or workers()),
        { ["convert.sh"] = CONVERT_SH, ["jobs.bin"] = table.concat(list), ["result.tsv"] = "" })
    h.result, h.stop, h.offset, h.total = h.dir .. "/result.tsv", h.dir .. "/STOP", 0, #jobs
    return h
end

-- New result lines since the last call: { {ok=true, src=, dst=, ssize=, dsize=} | {ok=false, src=, why=} }
function C.poll_convert(h)
    local out = {}
    h.finished = fexists(h.done)      -- before reading: nothing can be added after this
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
    return out
end

function C.cancel_convert(h) io.open(h.stop, "wb"):close() end

-- ---------------------------------------------------------------- project backup
-- Compresses every project about to change to <name>.slimbak.gz, in the background.
-- h.bak[path] = backup path; check it with C.finished(h) before rewriting.
function C.start_backup(paths)
    local list, bak = {}, {}
    for _, p in ipairs(paths) do
        local b = p .. ".slimbak.gz"
        if fexists(b) then b = p .. "." .. os.time() .. ".slimbak.gz" end
        bak[p] = b
        list[#list + 1] = p .. "\0" .. b .. "\0"
    end
    local h = spawn("/usr/bin/xargs -0 -n 2 -P " .. workers() .. " /bin/bash ./backup.sh < jobs.bin", {
        ["jobs.bin"] = table.concat(list),
        ["backup.sh"] = '/usr/bin/gzip -c "$1" > "$2.part" && /usr/bin/gzip -t "$2.part" && /bin/mv "$2.part" "$2" || /bin/rm -f "$2.part"\n',
    })
    h.bak = bak
    return h
end

function C.finished(h) return fexists(h.done) end

-- ---------------------------------------------------------------- rewrite
-- mapping[key(old path)] = { new = abs path, tag = "FLAC" | ... }
-- bak = the finished backup of this project. Returns the number of entries changed and the keys it
-- still uses under their old name, or nil + error.
function C.rewrite_rpp(s, rec, mapping, bak)
    if not bak or not fexists(bak) then return nil, "backup failed" end
    local text, err = readfile(rec.path)
    if not text then return nil, err end
    local ents = C.parse_rpp(text)
    local parts, last, n, news, kept = {}, 1, 0, {}, {}
    for _, e in ipairs(ents) do
        local kind, targets = s.resolve(e.path, rec.dir, rec.rp, rec.env)
        local hit = (kind == "exact" or kind == "name") and e.type == "WAVE"
        if not hit then for _, t in ipairs(targets) do if t.key then kept[t.key] = true end end end
        if hit then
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
                news[#news + 1] = isabs(newref) and newref or join(rec.dir, newref)
                if not e.quote and newref:find("[%s\"'`]") then newref = '"' .. newref .. '"' end
                parts[#parts + 1] = newref
                last = e.pe + 1
                n = n + 1
            end
        end
    end
    if n == 0 then return 0, kept end
    parts[#parts + 1] = text:sub(last)
    local out = table.concat(parts)
    local tmp = rec.path .. ".slimtmp"
    -- start from a copy: permissions and Finder tags carry over
    os.execute("/bin/cp -cp " .. q(rec.path) .. " " .. q(tmp) .. " 2>/dev/null")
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
    -- the project keeps its date, so sorting by date still means something
    os.execute("/usr/bin/touch -r " .. q(rec.path) .. " " .. q(tmp))
    local mv, e3 = os.rename(tmp, rec.path)
    if not mv then os.remove(tmp); return nil, e3 end
    return n, kept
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

-- ---------------------------------------------------------------- move
-- Moves files into dest, each keeping its place under root (v1/Media/a.wav -> dest/v1/Media/a.wav),
-- so files of the same name never meet. Never overwrites. Returns the paths that are still there.
function C.move(paths, root, dest)
    local cmds = {}
    for _, p in ipairs(paths) do
        local rel = p:sub(1, #root + 1) == root .. "/" and p:sub(#root + 2) or base(p)
        local to = dest .. "/" .. rel
        cmds[#cmds + 1] = "/bin/mkdir -p " .. q(dir(to)) .. " && /bin/mv -n " .. q(p) .. " " .. q(to)
    end
    if #cmds > 0 then os.execute("/bin/sh -c " .. q(table.concat(cmds, "\n")) .. " >/dev/null 2>&1") end
    local left = {}
    for _, p in ipairs(paths) do if fexists(p) then left[#left + 1] = p end end
    return left
end

-- ---------------------------------------------------------------- trash
local function as_str(p) return '"' .. p:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"' end

local function device(p)
    local h = io.popen("/usr/bin/stat -f %d " .. q(p) .. " 2>/dev/null")
    local d = h and h:read("l")
    if h then h:close() end
    return d
end

-- Moves files to the Finder trash (Finder keeps "Put Back"). What Finder refuses is moved into
-- ~/.Trash, but only on the same disk: across disks that would be a slow full copy. opts.mv_only
-- skips Finder. Returns the paths that are still there.
function C.trash(paths, on_progress, opts)
    opts = opts or {}
    local left = {}
    local home = os.getenv("HOME") or ""
    local i, n = 1, #paths
    while i <= n do
        local j = math.min(i + 99, n)
        if not opts.mv_only then
            local list = {}
            for k = i, j do list[#list + 1] = "POSIX file " .. as_str(paths[k]) end
            local sf = tmp_root .. "/LyxSlimmer_trash.applescript"
            local f = io.open(sf, "wb")
            -- all at once; if one file makes Finder refuse the lot, one by one
            f:write("set L to {" .. table.concat(list, ", ") .. [[}
tell application "Finder"
  try
    delete L
  on error
    repeat with f in L
      try
        delete (contents of f)
      end try
    end repeat
  end try
end tell
]])
            f:close()
            os.execute("/usr/bin/osascript " .. q(sf) .. " >/dev/null 2>&1")
            os.remove(sf)
        end
        for k = i, j do
            if fexists(paths[k]) and device(paths[k]) == device(home) then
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
