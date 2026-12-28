-- What the mouse is on plus the keys held → what happens. Two tables: our own, or the Mouse Modifiers of REAPER's MIDI editor
local R = reaper
local A = require("app")
local B = {}

-- modifiers in REAPER's numbers: 1 Shift, 2 Cmd (Ctrl), 4 Opt (Alt), 8 Ctrl (Win)
-- an action = { name, options }. snap: true, false, or absent = Shift turns it off for as long as it is held
-- holding Ctrl never snaps, also when pressed halfway, see free in tools.lua; without an entry of its own Ctrl changes nothing else
-- Opt over a lane is not in here: there it is the pen, see tools.lua
local OWN = {
  NOTE = { [0] = { "move" }, [2] = { "move", copy = true }, [4] = { "move", copy = true }, [6] = { "depth" } },
  NOTE_CLK = { [0] = { "select" }, [1] = { "toggle" }, [2] = { "toggle" } },
  NOTE_DBLCLK = { [0] = { "tune" } },
  NOTEEDGE = { [0] = { "edge" } },
  PIANOROLL = { [0] = { "marquee" }, [1] = { "marquee", mode = "add" }, [2] = { "marquee", mode = "add" } },
  PIANOROLL_CLK = { [0] = { "clear", cursor = true }, [1] = { "none" }, [2] = { "none" } },
  PIANOROLL_DBLCLK = { [0] = { "insert" } },
  CCLANE = { [0] = { "range" }, [2] = { "range", snap = true } },
  CCLANE_DBLCLK = { [0] = { "add" } },
  CCEVT = { [0] = { "point" } },
  CCEVT_DBLCLK = { [0] = { "remove" } },
  CCSEG = { [0] = { "segment" }, [1] = { "range" }, [2] = { "range", snap = true }, [6] = { "curvature" } },
  CCSEG_DBLCLK = { [0] = { "add" }, [6] = { "straight" } },
  RMOUSE = { [0] = { "pan" } },
  RULER = { [0] = { "cursor" }, [2] = { "loop" } },
  RULER_CLK = { [0] = { "cursor" } },
  RULER_DBLCLK = { [0] = { "fit" } },
}

-- REAPER's action numbers → ours, asked from REAPER 7.84 one by one. Whatever is missing falls back to our own table
local function on(name, o) o = o or {} o[1], o.snap = name, true return o end
local function off(name, o) o = o or {} o[1], o.snap = name, false return o end
local RPR = {
  NOTE = {
    [1] = on "move", [2] = off "move", [3] = { "erase" }, [4] = on "time", [5] = on("move", { axis = "lock" }), [6] = off("move", { axis = "lock" }),
    [7] = on("move", { copy = true }), [8] = off("move", { copy = true }), [9] = { "velocity" }, [10] = { "velocity", fine = true },
    [11] = on("move", { axis = "x" }), [12] = off("move", { axis = "x" }), [13] = on("move", { axis = "y" }), [14] = off "time",
    [15] = { "marquee" }, [16] = { "marquee", mode = "toggle" }, [17] = { "marquee", mode = "add" }, [18] = on("marquee", { time = true }), [19] = off("marquee", { time = true }),
    [25] = on("move", { copy = true, axis = "x" }), [26] = off("move", { copy = true, axis = "x" }), [27] = on("move", { copy = true, axis = "y" }),
    [28] = { "touch" }, [29] = { "touch", mode = "toggle" }, [30] = on("move", { alone = true }), [31] = off("move", { alone = true }), [33] = on("move", { axis = "y", chromatic = true }),
  },
  NOTE_CLK = {
    { "select" }, on("select", { cursor = true }), off("select", { cursor = true }), { "toggle" }, { "upto" }, { "erase" }, { "mute" }, [10] = { "length", k = 2 }, [11] = { "length", k = .5 },
    [12] = { "later" }, [13] = { "later", add = true }, [14] = { "later", same = true }, [15] = { "later", same = true, add = true }, [16] = { "bar" }, [17] = { "bar", add = true }, [18] = { "toggle" },
  },
  NOTE_DBLCLK = { { "erase" }, { "none" } },
  NOTEEDGE = {
    on("edge", { other = false }), off("edge", { other = false }), on("edge", { other = true }), off("edge", { other = true }),
    on("edge", { other = false, alone = true }), off("edge", { other = false, alone = true }),
  },
  PIANOROLL = {
    on "insert", off "insert", { "erase" }, on "time", on "paint", off "time", { "marquee" }, { "marquee", mode = "toggle" }, { "marquee", mode = "add" }, on("marquee", { time = true }), off("marquee", { time = true }),
    on("insert", { drag = "move" }), on("paint", { row = true }), on("insert", { fixed = true }), off("insert", { fixed = true }), [17] = off("insert", { drag = "move" }),
    [18] = off("insert", { drag = "vel" }), [19] = on("insert", { drag = "vel" }), [20] = on "paint", [21] = off "paint", [22] = on "paint", [23] = on "paint", [24] = off "paint",
    [25] = { "touch" }, [26] = { "touch", mode = "toggle" }, [27] = on("move", { copy = true }), [28] = off("move", { copy = true }), [29] = on "move", [30] = off "move",
    [31] = on("insert", { fixed = true }), [32] = off("insert", { fixed = true }), [33] = on("insert", { drag = "move", chromatic = true }), [34] = off("insert", { drag = "move", chromatic = true }),
    [35] = on("insert", { chromatic = true }),
  },
  PIANOROLL_CLK = {
    on("clear", { cursor = true }), off("clear", { cursor = true }), { "clear" }, on "insert", off "insert", [8] = on("insert", { add = true }), [9] = off("insert", { add = true }),
  },
  PIANOROLL_DBLCLK = { on "insert", off "insert" },
  CCLANE = {
    { "pen" }, { "pen" }, { "erase" }, { "ramp" }, { "ramp" }, { "pen" }, { "pen" }, { "pen" }, { "range" }, { "range", mode = "add" }, { "range", mode = "add" }, on("range", { time = true }), off("range", { time = true }),
    on "time", off "time", { "pen" }, on "add", off "add", { "erase" }, [21] = { "clear" },
  },
  CCLANE_DBLCLK = { on "add", off "add" },
  CCEVT = {
    on "point", off "point", { "erase" }, on("point", { axis = "lock" }), off("point", { axis = "lock" }), on "add", off "add", on("point", { axis = "x" }), off("point", { axis = "x" }), off("point", { axis = "y" }),
    { "range" }, { "range", mode = "add" }, { "range", mode = "add" }, on("range", { time = true }), off("range", { time = true }), on "time", off "time",
    { "pen" }, { "ramp" }, { "pen" }, { "pen" }, { "pen" }, { "pen" }, { "pen" }, { "ramp" }, { "erase" },
  },
  CCEVT_DBLCLK = { { "remove" }, { "none" } },
  CCSEG = { off "segment", on "add", off "add", { "pen" }, { "pen" }, off "segment", { "curvature" } },
  CCSEG_DBLCLK = { { "straight" }, on "add", off "add" },
  RMOUSE = {
    { "marquee" }, on("marquee", { time = true }), off("marquee", { time = true }), on "time", off "time", { "erase" }, { "marquee", mode = "toggle" }, { "marquee", mode = "add" },
    { "pan" }, { "erase" }, { "touch" }, { "touch", mode = "toggle" },
  },
  RULER = { on "loop", off "loop", on("loop", { shift = true }), off("loop", { shift = true }), on("loop", { both = true }), off("loop", { both = true }), on("loop", { both = true, shift = true }), off("loop", { both = true, shift = true }) },
  RULER_CLK = { on "cursor", off "cursor", { "intime" }, { "unloop" } },
  RULER_DBLCLK = { { "fit" } },
}
-- assigned to a MIDI editor command: Delete events, Unselect all events
local COMMAND = { [40667] = { "remove" }, [40671] = { "clear" } }

function B.get(ctx, f)
  local own = OWN[ctx]
  if A.prefs.follow_mouse then
    local id, kind = R.GetMouseModifier("MM_CTX_MIDI_" .. ctx, f):match("^(%-?%d+) ?([cm]?)$")
    id = tonumber(id)
    if id == 0 then return { "none" } end
    local a = id and (kind == "c" and COMMAND[id] or kind ~= "c" and RPR[ctx][id])
    if a then return a end
  end
  return own[f] or own[f & ~8] or own[f & ~9] or own[0]
end

return B
