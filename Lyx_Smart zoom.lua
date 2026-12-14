
  local script_path = debug.getinfo(1).source:match("@?(.*[/\\])") or "./"
  package.path = package.path..";"..script_path.."?.lua"
  local r=require("_lib._Lyx_HOME")
  
  -----CUSTOM---
  view_gap = 1.1


  -----------------------------------SAVE SCREEN POSITION-------------------------------------------------
  local function SaveScreenPosition(Start,End)
      
      if  not Start or not End then
          Start,End = reaper.BR_GetArrangeView(0)
      end

      api.save("Screen Start",pro_name,Start,false)
      api.save("Screen End",pro_name,End, false)
  end
  
  -----------------------------------LOAD SCREEN POSITION-------------------------------------------------
  local function LoadScreenPosition()
      
      local  OldStart,OldEnd
      
      OldStart = tonumber(api.load("Screen Start",pro_name))
      OldEnd = tonumber(api.load("Screen End",pro_name))
      if not OldStart or not OldEnd then return end
      reaper.BR_SetArrangeView(0,OldStart,OldEnd)
  end
  
  -------------------------------------------MAIN-------------------------------------------------
  local function main()
      
      local it_n,razor,razorMap,Start,End,S,E,s,e,s_point,e_point,S_s,E_e,length
      
      razor,razorMap=r.GetRazorEdits(clear)

      Start, End = reaper.GetSet_LoopTimeRange2(0, false, false, 0, 0, false)
      
      view_S, view_E=reaper.BR_GetArrangeView(0)
      
      it_n=reaper.CountSelectedMediaItems(0) 
      
      if  razor then
          s,e=razorMap.min,razorMap.max
      elseif  it_n>0 then 
          s,e=r.GetProjectLength(it_n>0)
      elseif Start~=End then 
          s=Start
          e=End 
      else
          api.cmd(r.ScriptID("Lyx Scripts/Lyx_Toggle track zoom to project length.lua"),0)--F2
          --LoadScreenPosition()
          --SaveScreenPosition(S,E)
          return
      end
      
      length = (e-s)
      s_point = math.max( 0, s - length * (view_gap-1))
      e_point = e + length * (view_gap-1)
      
      S_s = math.abs(view_S - s_point) < 0.5
      E_e = math.abs(view_E - e_point) < 0.5
      
      if  S_s  and E_e then
          LoadScreenPosition()
          SaveScreenPosition(S,E)
        else
          SaveScreenPosition()
          reaper.BR_SetArrangeView(0, s_point, e_point)
      end
  
  end
  
  main()
  r.AdjustGrid()
  reaper.defer(function() end)
