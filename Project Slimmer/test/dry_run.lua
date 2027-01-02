-- Read-only scan of a real folder:  lua test/dry_run.lua "<folder>"
local here = (arg[0] or ""):match("^(.*)/test/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local C = require("slimmer_core")
local t0 = os.clock()
local s = C.new_scan(arg[1], { locks = { "這個殺手非常冷" } })
while not C.step(s, 0.5) do end
assert(not s.err, s.err)
local G = 1024 ^ 3
print(string.format("files %d  projects %d  envs %d  scan %.1fs", #s.files, #s.rpps, #s.envs, os.clock() - t0))
for _, e in ipairs(s.envs) do
    local k = {}
    for _, it in ipairs(e.items) do
        local x = k[it.kind] or { n = 0, b = 0, c = 0 }
        k[it.kind] = x; x.n = x.n + 1; x.b = x.b + it.size; if it.checked then x.c = x.c + 1 end
    end
    local parts = {}
    for _, kind in ipairs({ "used", "unused", "convert", "undo", "bak", "other", "project" }) do
        local x = k[kind]
        if x then parts[#parts + 1] = string.format("%s %d(%d✓) %.1fG", kind, x.n, x.c, x.b / G) end
    end
    local c = e.concerns
    print(string.format("\n[%s]%s  rpp %d  %s", e.name, e.locked and " 🔒" or "", #e.rpps, table.concat(parts, " | ")))
    print(string.format("   concerns: missing %d  ambig %d  byname %d  shared %d  fx %d  unreadable %d",
        #c.missing, #c.ambig, #c.byname, #c.shared, #c.fx, #c.unreadable))
    for i = 1, math.min(2, #c.missing) do print("     missing: " .. c.missing[i].rpp:match("[^/]*$") .. " -> " .. c.missing[i].ref) end
    for i = 1, math.min(2, #c.ambig) do print("     ambig:   " .. c.ambig[i].ref .. " (" .. c.ambig[i].n .. ")") end
end
