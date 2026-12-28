
    local script_path = debug.getinfo(1).source:match("@?(.*[/\\])") or "./"
    package.path = package.path .. ";" .. script_path .. "?.lua"
    local r=require("_lib._Lyx_HOME")

    ---setting---
    NAMES={
           }
           
    --type part of your MIDI device names above (as shown in Preferences > MIDI Inputs), separate with ","

    -- no hard-coded names: pick devices from a menu (first run, or Shift held), remembered in ExtState
    local EXT = "Lyx_MIDIReset"
    local function Setup(current)
        local devs, sel = {}, {}
        for dev = 0, reaper.GetNumMIDIInputs() - 1 do
            local ok, name = reaper.GetMIDIInputName(dev, "")
            if ok and name ~= "" then devs[#devs + 1] = name end
        end
        for _, n in ipairs(current) do
            sel[n] = true
            local found = false
            for _, d in ipairs(devs) do if d == n then found = true end end
            if not found then devs[#devs + 1] = n end -- saved but unplugged right now
        end
        if #devs == 0 then
            reaper.MB("No MIDI inputs found.", "Reset MIDI devices on reconnect", 0)
            return
        end
        while true do
            local items = { "#Reset on reconnect:" }
            for _, n in ipairs(devs) do items[#items + 1] = (sel[n] and "!" or "") .. n end
            items[#items + 1] = "" -- separator
            items[#items + 1] = "Start"
            local c = gfx.showmenu(table.concat(items, "|"))
            if c == 0 then return end
            if c == #devs + 2 then break end
            local n = devs[c - 1]
            if n then sel[n] = not sel[n] or nil end
        end
        local list = {}
        for _, n in ipairs(devs) do if sel[n] then list[#list + 1] = n end end
        reaper.SetExtState(EXT, "names", table.concat(list, "\n"), true)
        return list
    end

    if #NAMES == 0 then
        local saved = reaper.GetExtState(EXT, "names")
        for n in saved:gmatch("[^\n]+") do NAMES[#NAMES + 1] = n end
        local shift = reaper.JS_Mouse_GetState and reaper.JS_Mouse_GetState(8) & 8 == 8
        if #NAMES == 0 or shift then NAMES = Setup(NAMES) or {} end
        if #NAMES == 0 then return end
    end


    --------------
    local function Present(keyword)
        for dev=0, reaper.GetNumMIDIInputs()-1 do
            local ok,name = reaper.GetMIDIInputName(dev,"")
            if  ok and name:find(keyword,1,true) then return true, name end
        end
        return false
    end

    local function main()

     time=reaper.time_precise()

     if  Time-time<=-0.01 then

      local reset = false
      for abi=1,#NAMES do
       local bool,name = Present(NAMES[abi])

       if  not Bool[abi] and bool then
        reset = true
        BBB(NAMES[abi].."  [Enable]")
       elseif Bool[abi] and not bool then
        BBB(NAMES[abi].."  [Disable]")
       end
       Bool[abi]=bool
      end
      if  reset then reaper.Main_OnCommand(41175,0) end -- reset all MIDI devices, once per check

      Time=time

     end

     reaper.defer(main)

    end

    Time=reaper.time_precise()
    Bool={}

    for abi=1,#NAMES do
     Bool[abi] = Present(NAMES[abi])
    end

    reaper.defer(main)
