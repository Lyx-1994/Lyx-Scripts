-- Expression parameters of the current selection. Inspector sliders, canvas handles and Alt-drag all end up here.
-- As long as the selection stays, every value is applied to the original curves, so it can go back and forth or be reset
local C, O, A = require("curve"), require("ops"), require("app")
local X = {}

local REST = {
  { centre = 0, drift = 1, vib = 1, smooth = 0 },
  { level = 1, offset = 0, gamma = 1, smooth = 0 },
  { level = 1, offset = 0, gamma = 1, smooth = 0 },
}
for L = 5, 8 do REST[L] = REST[3] end -- the CCs put into a lane
X.REST = REST
local NAME = { centre = "Pitch centre", drift = "Drift", vib = "Vibrato", smooth = "Smooth", level = "Level", offset = "Offset", gamma = "Curve", depth = "Pitch depth" }

local function key(n) return n.on .. ":" .. n.pitch end
local function same_range()
  local r, q = A.rng, X.rng
  if not r or not q then return r == q end
  return r.L == q.L and r.a == q.a and r.b == q.b
end
local function fresh()
  X.p = {}
  for L, rest in pairs(REST) do X.p[L] = {} for k, v in pairs(rest) do X.p[L][k] = v end end
  X.base, X.sel_id, X.rng = {}, A.sel_id, A.rng and { L = A.rng.L, a = A.rng.a, b = A.rng.b }
  for _, n in ipairs(A.sel) do X.base[key(n)] = O.lanes(n.l) end
  for _, w in pairs(A.d.wide) do X.base[key(w)] = O.lanes(w.l) end
end
-- current values, back to neutral after a new selection or any other edit
function X.get(L)
  if not X.p or X.sel_id ~= A.sel_id or not same_range() then if not (A.edit and A.edit.shape) then fresh() end end
  return X.p[L]
end
function X.neutral(L) for k, v in pairs(REST[L]) do if X.p[L][k] ~= v then return false end end return true end

local function compute(n, L)
  local b = X.base[key(n)]
  if not b then return end
  local len, tps, p = n.off - n.on, A.tps(n.on), X.p[L]
  n.l[L] = A.within(n, L, b[L], L == 1 and C.pitch_chain(b[1], len, tps, p) or C.level_chain(b[L], len, tps, p))
end

-- change one or more values
function X.set(L, values, state, label)
  local list = A.d.wide[L] and { A.d.wide[L] } or A.sel
  if A.edit and A.edit.shape and A.edit.notes[1] ~= list[1] then X.apply() return X.set(L, values, state, label) end
  X.get(L)
  if #list == 0 then return end
  if not (A.edit and A.edit.shape) then
    local e = A.begin(label or NAME[next(values)], list, true)
    if not e then return end
    e.shape = true
  end
  for k, v in pairs(values) do X.p[L][k] = v end
  for _, n in ipairs(A.edit.notes) do compute(n, L) end
  A.touched()
  if state == "done" then X.apply() end
end
function X.apply()
  if not (A.edit and A.edit.shape) then return end
  local p, base, rng = X.p, X.base, X.rng
  A.finish()
  -- the notes were read again, hand the original curves over
  X.p, X.base, X.sel_id, X.rng = p, base, A.sel_id, rng
end

return X
