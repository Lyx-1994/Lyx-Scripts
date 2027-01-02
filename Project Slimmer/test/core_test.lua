-- Self-check for slimmer_core.lua. Run:  lua test/core_test.lua   (needs ffmpeg; builds a fixture in $TMPDIR)
local here = (arg and arg[0] or "test/core_test.lua"):match("^(.*)/test/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local C = require("slimmer_core")

local function sh(cmd) assert(os.execute(cmd), cmd) end
local R = io.popen("/usr/bin/mktemp -d"):read("l")
local function w(path, s) sh("/bin/mkdir -p '" .. path:match("^(.*)/[^/]*$") .. "'"); local f = assert(io.open(path, "wb")); f:write(s); f:close() end
local function wav(path, fmt, ch)
    sh("/bin/mkdir -p '" .. path:match("^(.*)/[^/]*$") .. "'")
    sh(string.format("ffmpeg -v error -y -f lavfi -i 'sine=f=330:d=1:sample_rate=48000' -ac %d -c:a %s '%s'", ch or 2, fmt, path))
end
local function rpp(refs, rp)
    local t = { '<REAPER_PROJECT 0.1 "7.0" 1\r\n  RECORD_PATH "' .. (rp or "Media/") .. '" ""\r\n  <TRACK\r\n' }
    for _, r in ipairs(refs) do
        t[#t + 1] = '    <ITEM\r\n      NAME "x"\r\n      <SOURCE ' .. (r[1] or "WAVE") .. '\r\n        FILE "' .. r[2] .. '"\r\n      >\r\n    >\r\n'
    end
    t[#t + 1] = "  >\r\n>\r\n"
    return table.concat(t)
end

-- fixture ------------------------------------------------------------------
wav(R .. "/songA/songA_v1/Media/a.wav", "pcm_s24le")
wav(R .. "/songA/songA_v1/Media/f32.wav", "pcm_f32le")
wav(R .. "/songA/songA_v1/Media/unused.wav", "pcm_s16le")
w(R .. "/songA/songA_v1/Media/a.wav.reapeaks", "peaks")
sh("/usr/bin/truncate -s 600m '" .. R .. "/songA/songA_v1/Media/clip.mp4'")
w(R .. "/songA/songA_v1/songA_v1.RPP", rpp({ { "WAVE", "Media/a.wav" }, { "WAVE", "Media/f32.wav" } }))
wav(R .. "/songA/songA_v2/Media/c.wav", "pcm_s16le")
w(R .. "/songA/songA_v2/songA_v2.RPP", rpp({ { "WAVE", "../songA_v1/Media/a.wav" }, { "WAVE", "Media/c.wav" },
    { "WAVE", "/Users/old/Desktop/songA/songA_v1/Media/f32.wav" }, { "MP3", "Media/none.mp3" } }))
w(R .. "/songA/songA_v2/songA_v2.RPP-undo", "undo")
wav(R .. "/songB/Media/b.wav", "pcm_s16le")
wav(R .. "/songB/Media/unused2.wav", "pcm_s16le")
w(R .. "/songB/songB.rpp", rpp({ { "WAVE", "Media/b.wav" }, { "WAVE", "Media/ghost.wav" } }))
wav(R .. "/冷歌/Media/z.wav", "pcm_s16le")
-- songC: things that must never be taken for unused or converted
wav(R .. "/songC/Media/used.wav", "pcm_s16le")
wav(R .. "/songC/Media/kick.wav", "pcm_s16le")
wav(R .. "/songC/Media/大鼓.wav", "pcm_s16le")
wav(R .. "/songC/Media/inboth.wav", "pcm_s16le")
wav(R .. "/songC/Media/asvideo.wav", "pcm_s16le")
wav(R .. "/songC/Media/cafe\u{301}.wav", "pcm_s16le")          -- e + combining accent on disk
wav(R .. "/songC/Media/spare.wav", "pcm_s16le")
wav(R .. "/songC/Mixes/final.wav", "pcm_s16le")
sh("/bin/ln -s '" .. R .. "/songC/Media' '" .. R .. "/songC/Link'")
wav(R .. "/songC/Media/linked.wav", "pcm_s16le")
local function b64(s)
    w(R .. "/b", s)
    local p = io.popen("/usr/bin/base64 -i '" .. R .. "/b'"); local t = p:read("a"):gsub("%s", ""); p:close(); os.remove(R .. "/b")
    return t
end
local wide = ("C:\\smp\\"):gsub(".", "%0\0") .. "\x27\x59\x13\x9f" .. (".wav\0"):gsub(".", "%0\0")       -- 大鼓.wav, UTF-16
local c = rpp({ { "WAVE", "Media/used.wav" }, { "WAVE", "Media/inboth.wav" }, { "WAVE", "Media/caf\u{e9}.wav" },
    { "WAVE", "Media/asvideo.wav" }, { "VIDEO", "Media/asvideo.wav" }, { "WAVE", "Link/linked.wav" } })
c = c:gsub('\r\n  <TRACK', '\r\n  RENDER_FILE "Mixes/final.wav"\r\n  <TRACK\r\n    <VST "Sampler"\r\n      '
    .. b64("xx/old/place/kick.wav\0yy/old/inboth.wav\0") .. "\r\n    >\r\n    <VST \"Wide\"\r\n      " .. b64(wide) .. "\r\n    >", 1)
w(R .. "/songC/songC.rpp", c)
w(R .. "/冷歌/冷歌.rpp", rpp({ { "WAVE", "Media/z.wav" } }))

local function scan()
    local s = C.new_scan(R, { locks = { "冷" } })
    local n = 0
    while not C.step(s, 0.01) do n = n + 1; assert(n < 10000); if s.waiting then os.execute("sleep 0.01") end end
    assert(not s.err, s.err)
    return s
end
local function env(s, part) for _, e in ipairs(s.envs) do if e.name:find(part, 1, true) then return e end end end
local function items(e) local t = {} for _, it in ipairs(e.items) do t[it.rel:match("[^/]*$")] = it end return t end

-- scan ---------------------------------------------------------------------
local s = scan()
local A, B, Z = env(s, "songA"), env(s, "songB"), env(s, "冷歌")
assert(A and B and Z, "envs")
local ia = items(A)
assert(ia["a.wav"].kind == "convert" and ia["a.wav"].refs == 2, "a.wav shared by v1+v2")
assert(ia["f32.wav"].kind == "convert" and ia["f32.wav"].refs == 2, "f32.wav found by name from the old absolute path")
assert(ia["c.wav"].kind == "convert")
assert(ia["unused.wav"].kind == "unused", "unused.wav")
assert(not ia["unused.wav"].checked, "env has a missing ref -> unused not pre-checked")
assert(ia["clip.mp4"].kind == "unused" and not ia["clip.mp4"].checked, "unused video is unused media")
assert(ia["songA_v2.RPP-undo"].kind == "undo" and not ia["songA_v2.RPP-undo"].checked)
assert(#A.concerns.byname == 1 and #A.concerns.shared >= 1, "concerns songA")
assert(#A.concerns.missing == 1, "none.mp3 missing")
assert(#B.concerns.missing == 1 and not items(B)["unused2.wav"].checked, "songB ghost")
assert(Z.locked and items(Z)["z.wav"].checked == false, "locked env")
local ic = items(env(s, "songC"))
assert(ic["used.wav"].kind == "convert" and ic["used.wav"].checked, "plain use is converted")
assert(ic["kick.wav"].kind == "used" and ic["kick.wav"].flags.fx and ic["大鼓.wav"].kind == "used", "audio only an FX loads is used")
assert(ic["inboth.wav"].kind == "used" and not ic["inboth.wav"].checked, "used on a track and by an FX: not converted")
assert(ic["asvideo.wav"].kind == "used", "also used as another source type: not converted")
assert(ic["songC.rpp"].kind == "project" and not ic["songC.rpp"].checked, "projects are listed, never ticked")
assert(ia["f32.wav"].flags.byname and ia["a.wav"].flags.shared, "flags on the file")
assert(items(A)["songA_v2.RPP"].flags.missing == 1, "missing count on the project")
assert(ic["cafe\u{301}.wav"].kind == "convert", "same name, composed differently: used, not unused")
assert(ic["linked.wav"].kind == "convert", "used through a link: used, not unused")
assert(ic["spare.wav"].kind == "unused" and ic["spare.wav"].checked)
assert(ic["final.wav"].kind == "unused" and not ic["final.wav"].checked, "render folder isn't ticked")
assert(#env(s, "songC").concerns.fx == 3)
assert(C.lock_match("冷", "冷歌") and C.lock_match("=冷歌", "冷歌") and not C.lock_match("=冷歌", "冷歌 2"), "locks")
print("scan ok")

-- convert ------------------------------------------------------------------
local jobs = {}
for _, it in ipairs(A.items) do
    if it.kind == "convert" then jobs[#jobs + 1] = { src = it.path, base = it.path:gsub("%.[^.]*$", "") } end
end
assert(#jobs == 3)
local h = assert(C.start_convert(jobs))
local res, t0 = {}, os.time()
repeat
    for _, r in ipairs(C.poll_convert(h)) do res[#res + 1] = r end
    if not h.finished then os.execute("sleep 0.2") end
until h.finished and #res >= 3 or os.time() - t0 > 90
for _, r in ipairs(C.poll_convert(h)) do res[#res + 1] = r end
assert(#res == 3, "3 results, got " .. #res)
local map, byext = {}, {}
for _, r in ipairs(res) do
    assert(r.ok, tostring(r.why))
    assert(r.dsize < r.ssize)
    byext[r.src:match("[^/]*$")] = r.dst:match("%.(%w+)$")
    map[r.src:lower()] = { new = r.dst, tag = r.dst:match("%.flac$") and "FLAC" or "WAVPACK" }
end
assert(byext["a.wav"] == "flac" and byext["c.wav"] == "flac" and byext["f32.wav"] == "wv", "format choice")
C.cleanup(h)
print("convert ok")

-- rewrite ------------------------------------------------------------------
local key = {}
for k, v in pairs(map) do key[k] = v end
assert(not C.rewrite_rpp(s, s.rpps[1], key), "no backup, no rewrite")
local paths = {}
for _, r in ipairs(s.rpps) do if r.envobj == A then paths[#paths + 1] = r.path; sh("/usr/bin/touch -t 202001020304 '" .. r.path .. "'") end end
local bh = C.start_backup(paths)
while not C.finished(bh) do os.execute("sleep 0.02") end
for _, r in ipairs(s.rpps) do
    if r.envobj == A then
        local n, kept = C.rewrite_rpp(s, r, key, bh.bak[r.path])
        assert(n and next(kept) == nil, kept)
        sh("[ $(/usr/bin/stat -f %Sm -t %Y%m%d '" .. r.path .. "') = 20200102 ]")      -- date kept
    end
end
C.cleanup(bh)
local function read(p) local f = io.open(p, "rb"); local t = f:read("a"); f:close(); return t end
local v1 = read(R .. "/songA/songA_v1/songA_v1.RPP")
local v2 = read(R .. "/songA/songA_v2/songA_v2.RPP")
assert(v1:find('<SOURCE FLAC\r\n        FILE "Media/a.flac"\r\n', 1, true), "v1 flac")
assert(v1:find('<SOURCE WAVPACK\r\n        FILE "Media/f32.wv"\r\n', 1, true), "v1 wavpack")
assert(v2:find('FILE "../songA_v1/Media/a.flac"', 1, true), "v2 relative to v1")
assert(v2:find('FILE "Media/c.flac"', 1, true))
assert(v2:find('FILE "../songA_v1/Media/f32.wv"', 1, true), "old absolute path becomes a working relative path")
assert(v2:find('<SOURCE MP3\r\n        FILE "Media/none.mp3"', 1, true), "untouched ref stays")
assert(not v2:find("\n", 1, true) or select(2, v2:gsub("\r\n", "")) == select(2, v2:gsub("\n", "")), "CRLF kept")
assert(C.fexists(R .. "/songA/songA_v1/songA_v1.RPP.slimbak.gz"))
print("rewrite ok")

local s2 = scan()
local A2 = env(s2, "songA")
local i2 = items(A2)
assert(i2["a.wav"].kind == "unused" and #A2.concerns.shared >= 1)
for _, e in ipairs(s2.envs) do
    if e == A2 then for _, m in ipairs(e.concerns.missing) do assert(m.ref:find("none.mp3", 1, true)) end end
end
print("rescan ok")

-- trash (mv fallback only; Finder is not touched in tests) ------------------
local victim = R .. "/songB/Media/unused2.wav"
local left = C.trash({ victim }, nil, { mv_only = true })
assert(#left == 0 and not C.fexists(victim))
print("trash ok")

-- selection helpers --------------------------------------------------------
local its = {}
for i = 1, 6 do its[i] = { checked = (i == 2) } end
assert(C.range_select(its, its[2], its[5], true))
assert(its[2].checked and its[3].checked and its[5].checked and not its[1].checked and not its[6].checked)
assert(C.range_select(its, its[5], its[3], false), "reversed range")
assert(its[2].checked and not its[3].checked and not its[5].checked)
assert(not C.range_select(its, its[1], {}, true), "unknown box")
local seen = {}
local tick = { { n = 1 }, { n = 2 }, { n = 3 }, { n = 4 } }
assert(C.range_select(tick, tick[3], tick[1], "on", function(k, v) seen[#seen + 1] = k.n .. v end))
assert(table.concat(seen, ",") == "1on,2on,3on", "custom setter")
print("selection ok")

os.execute("/bin/rm -rf '" .. R .. "'")
os.execute("/bin/rm -f \"$HOME\"/.Trash/unused2.wav_*")
-- move ---------------------------------------------------------------------
do
    local M = R .. "/mv"
    w(M .. "/src/v1/Media/a.wav", "1"); w(M .. "/src/v2/Media/a.wav", "2"); w(M .. "/dst/v2/Media/a.wav", "old")
    local left = C.move({ M .. "/src/v1/Media/a.wav", M .. "/src/v2/Media/a.wav" }, M .. "/src", M .. "/dst")
    local function rd(p) local f = io.open(p, "rb"); local t = f and f:read("a"); if f then f:close() end return t end
    assert(rd(M .. "/dst/v1/Media/a.wav") == "1" and not C.fexists(M .. "/src/v1/Media/a.wav"), "moved, place kept")
    assert(rd(M .. "/dst/v2/Media/a.wav") == "old" and #left == 1 and left[1] == M .. "/src/v2/Media/a.wav", "never overwrites")
    print("move ok")
end

print("ALL OK")
