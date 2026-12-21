-- ==========================================================================
-- ahead.lua — Early start: sounds that begin on schedule are sample-aligned
-- ==========================================================================
-- 問題：腳本每 33 ms 才動一次，音訊又是一個 buffer 一個 buffer 出，「時間到了才起播」一定晚、而且每次晚得不一樣。
-- 做法：接下來 LEAD 秒內會開始的聲音，先帶一段靜音起播，趁靜音時對準「音訊時鐘」；時間到時引擎直接接手這個聲音。
-- 前端完全看不到：cue 的狀態、計時、連鎖還是由原本的引擎決定。這裡每幀重新預測一次，預測不再成立的就取消。
-- Problem: the script only runs every ~33 ms and audio leaves in buffers, so starting a sound "when it is time" is always late, by a varying amount.
-- Fix: sounds due within LEAD seconds are started early with silence in front and aligned to an audio clock during that silence;
-- when the time comes the engine takes the sound over. Cue states, timing and chaining are still decided by the engine.
-- The prediction is redone every frame and anything it no longer contains is cancelled.
--
-- 對齊用的數字 off：理想時間 T 的聲音，要落在音訊時鐘的 T + off。量自實際在播的 cue，所以音效卡和電腦時鐘的快慢差也一起吸收。
-- off: a sound with ideal time T belongs at audio clock T + off. Measured from cues that are actually playing, so clock drift is absorbed.

local LEAD     = 0.3    -- 提前多久起播 -- how early to start
local MIN_LEAD = 0.07   -- 剩不到這麼久就來不及對準，交給一般播放 -- too late to align below this: normal start
local TOL      = 2.5e-5 -- 約一個取樣 -- about one sample
local clk, epoch = nil, 0   -- 音訊時鐘：一段一直在播的靜音 -- audio clock: silence that keeps playing
local last = nil            -- 最近一次量到的 off -- the most recent off measured
local arms = {}             -- 已提前起播的聲音，key = cue id + 第幾個 item -- sounds started early

local function pos(pv) local ok, v = reaper.CF_Preview_GetValue(pv, "D_POSITION"); return ok and v or nil end

function FUNC.clock_start(src)
  if clk then return end
  local sec = FUNC.src_section(src, -400000, 400000); if not sec then return end
  local pv = reaper.CF_CreatePreview(sec); if not pv then FUNC.pv_bury(sec); return end
  reaper.CF_Preview_SetValue(pv, "D_VOLUME", 0)
  reaper.CF_Preview_Play(pv)
  epoch = epoch + 1; last = nil; clk = {pv = pv, sec = sec}
end
local function clock_stop()
  if not clk then return end
  reaper.CF_Preview_Stop(clk.pv); FUNC.pv_bury(clk.sec); clk = nil
end
-- 同一瞬間讀時鐘和某個聲音的位置；讀到一半剛好換 buffer 就重讀 -- read the clock and a sound at the same instant; retry if a buffer went by in between
local function read_pair(pv)
  for _ = 1, 4 do
    local a, x, b = pos(clk.pv), pos(pv), pos(clk.pv)
    if not a or not x then return nil end
    if a == b then return a, x end
  end
end
local function off_of(ch) return ch and ch.e == epoch and ch.off or nil end
-- 這次觸發裡還沒有量得到的聲音（例如手動 GO 一個 FADE）：先借用正在播的 cue 的 off，之後量到自己的就換掉
-- nothing measurable in this trigger yet (e.g. a FADE fired by hand): borrow the off of what is playing until its own is known
local function borrow(ch) if ch and not off_of(ch) and last then ch.off = last; ch.e = epoch; ch.guess = true end end

-- 每幀一開始：量出每個播放中的 cue 實際落在音訊時鐘的哪裡
-- start of each frame: measure where every playing cue really sits on the audio clock
function FUNC.ahead_measure()
  if not clk then return end
  if not pos(clk.pv) or (not next(active_previews) and not next(arms) and #active_timers == 0) then clock_stop(); return end
  local now = reaper.time_precise()
  for _, c in ipairs(cues) do
    if c.type == "PLAY" and c.state == STATE.RUNNING and c.play_t0 > 0 and not paused_cues[c.id] then
      local rate = (c.rate and c.rate > 0) and c.rate or 1.0
      for i = #c.preview_ids, 1, -1 do
        local p = active_previews[c.preview_ids[i]]
        if p and p.cs and p.rate == rate then  -- 速度正被 FADE 改變時不量 -- not while a FADE is changing the rate
          local k, x = read_pair(p.pv)
          if k and k > 0 and x > p.x0 then
            local played = (x * rate + p.shift + p.cs - (c.play_offset or 0)) / rate  -- 這個 cue 已經播了幾秒 -- seconds of this cue already played
            -- 進度時間和聲音差太多（音效卡時鐘、卡頓）：以聲音為準 -- cue time and sound have drifted apart: follow the sound
            local lag = now - c.play_t0 - played
            if lag > 0.15 or lag < -0.03 then
              local d = lag - 0.02
              c.play_t0 = c.play_t0 + d; c._ao1 = nil
              for _, t in ipairs(active_timers) do if t.cue_id == c.id and t.tt == "item" then t.t0 = t.t0 + d end end
            end
            local off = k - c.play_t0 - played
            -- 連續兩幀一致才採用 -- accept only when two frames in a row agree
            if c._ao1 and math.abs(off - c._ao1) < 5e-5 then
              c._aoff = off; c._ae = epoch; last = off
              if c._ch and (c._ch.guess or not off_of(c._ch)) then c._ch.off = off; c._ch.e = epoch; c._ch.guess = nil end
            end
            c._ao1 = off
            break
          end
        end
      end
    end
  end
end

---------------------------------------------------------------------
-- 預測：照引擎的規則往後走一小段，列出會開始的聲音 -- prediction: walk the engine's own rules forward and list the sounds that will start
---------------------------------------------------------------------
local want, t_max, depth, done  -- done = 到那時已經播完的 cue id -- cue ids finished by then
local start, exec, after

local function add_part(c, k, part, T, ch, rate, ts)
  if T > t_max then return end
  local key = c.id .. ":" .. k
  if want[key] and want[key].T <= T then return end
  want[key] = {c = c, k = k, part = part, T = T, off = off_of(ch), rate = rate, ts = ts}
end
local function add_play(c, pl, T, ch)
  for k, part in ipairs(pl.parts) do add_part(c, k, part, T + part.delay, ch, pl.rate, pl.ts) end
end
-- 對應 FUNC.exec_cue -- mirrors FUNC.exec_cue
function exec(ci, T, ch, org, rts, rte)
  local c = cues[ci]
  if T > t_max or depth > 40 or not c or c._broken then return end
  depth = depth + 1
  if c.type == "PLAY" then
    rts = rts or c._rt_trim_start; rte = rte or c._rt_trim_end
    if not rts and not rte then
      FUNC.apply_parent_group_trim(c)
      rts, rte = c._rt_trim_start, c._rt_trim_end
      c._rt_trim_start = nil; c._rt_trim_end = nil
    end
    local pl = FUNC.play_plan(c, rts, rte)
    if pl and pl.te > pl.ts then
      add_play(c, pl, T, ch)
      -- 很短的 cue：還沒開始就先看它後面接誰。還沒開始的 group 裡誰先播完說不準，不猜
      -- very short cue: look past its end already. Not inside a group that hasn't started, its order of ending is unknown
      local gc; if c.group_id then _, gc = FUNC.find_id(c.group_id) end
      if not c.loop and (not gc or gc._grp_run) then done[c.id] = true; after(ci, T + (pl.te - pl.ts) / pl.rate, ch, org) end
    else after(ci, T, ch, org) end
  elseif c.type == "GROUP" then
    -- 有輸出微調的 group：微調是開始播那一刻才套上，提前會漏掉開頭，照一般方式播 -- output trims are applied when the group starts: start it the normal way
    if c.route_trims and next(c.route_trims) then depth = depth - 1; return end
    if (c.trim_start or 0) > 0.001 or (c.trim_end or 0) > 0.001 then
      for _, e in ipairs(FUNC.group_plan(c)) do start(e.idx, T + e.delay, ch, org, e.pre, e.rts, e.rte) end
    else
      for k, ch_i in ipairs(c.children or {}) do
        local cc = cues[ch_i]
        if cc and (k == 1 or not cc.auto_go) then start(ch_i, T, ch, org) end
      end
    end
  elseif c.type == "FADE" then after(ci, T + math.max(0, c.fade_time or 0), ch, org)
  elseif c.type == "SPACER" or c.type == "STOP" or c.type == "PAUSE" then after(ci, T, ch, org) end
  depth = depth - 1
end
-- 對應 preview -- mirrors preview
function start(ci, T, ch, org, pre, rts, rte)
  local c = cues[ci]; if not c then return end
  exec(ci, T + (pre or c._rt_pre_wait or c.pre_wait or 0), ch, org, rts, rte)
end
-- 對應 follow / check_post -- mirror follow / check_post
local function follow(ci, T, ch, org)
  if T > t_max or depth > 40 then return end
  depth = depth + 1
  local kind, j, o = FUNC.next_start(ci, org, done)
  if kind == "cue" then start(j, T, ch, o)
  elseif kind == "group" then after(j, T, ch, o) end
  depth = depth - 1
end
function after(ci, T, ch, org) follow(ci, T + (cues[ci].post_wait or 0), ch, org) end

local function predict(now)
  want = {}; t_max = now + LEAD + 0.3; depth = 0
  -- 快播完的 cue：loop 的下一輪，或連鎖的下一個 -- cues about to end: the next loop round, or what the chain brings
  local ends = {}; done = {}
  for ci, c in ipairs(cues) do
    if c.type == "PLAY" and c.state == STATE.RUNNING and c.play_t0 > 0 and not paused_cues[c.id] and not soft_kill[c.id] then
      local T = FUNC.play_end(c)
      if T <= t_max then ends[#ends + 1] = {ci = ci, c = c, T = T} end
    end
  end
  for _, e in ipairs(ends) do
    local c, again = e.c, false
    if c.loop then again = (c.loop_count or 0) == 0 or (c.loop_remaining or 0) - 1 > 0 end
    e.goes_on = not again or ((c.loop_count or 0) == 0 and not c.loop_go_fired)
    e.again = again
  end
  for _, e in ipairs(ends) do
    local c, ch = e.c, {off = e.c._aoff, e = e.c._ae}
    if e.again then local pl = FUNC.play_plan(c); if pl then add_play(c, pl, e.T, ch) end end
    if e.goes_on then
      -- 比它早、或同時播完而且後面沒接東西的，到時也算播完（整組播完的判斷用）
      -- cues that end no later and bring nothing else count as finished by then (decides whether the group is done)
      done = {[c.id] = true}
      if c.group_id then
        for _, o in ipairs(ends) do
          if o.T <= e.T and o.goes_on and (o.c.post_wait or 0) <= 0 and FUNC.next_start(o.ci, nil, {[o.c.id] = true}) ~= "cue" then done[o.c.id] = true end
        end
      end
      after(e.ci, e.T, ch)
    end
  end
  -- 計時器：等待、group 裡排好的 child、cue 後段的 item -- timers: waits, scheduled group children, later items of a cue
  for _, t in ipairs(active_timers) do
    local T = t.t0 + t.dur
    if T <= t_max and t.ch then
      done = {}
      if t.tt == TIMER.PRE or t.tt == TIMER.POST or t.tt == TIMER.FADE_SILENT then
        borrow(t.ch)
        local i, c = FUNC.find_id(t.owner)
        if i then done[c.id] = true; if t.tt == TIMER.PRE then exec(i, T, t.ch, c._fire_org) elseif t.tt == TIMER.POST then follow(i, T, t.ch) else after(i, T, t.ch) end end
      elseif t.tt == "group_child" then
        borrow(t.ch)
        local _, gc = FUNC.find_id(t.cue_id); local i = FUNC.find_id(t.child)
        if i then start(i, T, t.ch, gc and gc._fire_org) end
      elseif t.tt == "item" and t.part then
        local _, c = FUNC.find_id(t.cue_id)
        if c and not soft_kill[c.id] then
          add_part(c, t.k, t.part, T, c._ae == epoch and c._aoff and {off = c._aoff, e = epoch} or t.ch, (c.rate and c.rate > 0) and c.rate or 1.0, c.play_offset or 0)
        end
      end
    end
  end
  -- 正在跑的 FADE：跑完後接誰 -- running FADE cues: what comes after them
  for _, f in ipairs(active_fades) do
    local T = f.t0 + f.dur
    if f.owner and T <= t_max then
      local i, c = FUNC.find_id(f.owner)
      if i and c.state == STATE.RUNNING then borrow(f.ch); done = {[c.id] = true}; after(i, T, f.ch) end
    end
  end
end

---------------------------------------------------------------------
-- 提前起播的聲音 -- the sounds started early
---------------------------------------------------------------------
local function sig_of(c, part, rate)
  return table.concat({tostring(part.it.src), string.format("%.6f %.6f %.6f", part.off, part.len, rate),
    tostring(c.preserve_pitch), tostring(c.pitch), tostring(c.pan), tostring(c.track_guid), tostring(c.track_idx)}, "|")
end
local function release_track(a)
  if a.fx and a.c.state ~= STATE.RUNNING then FUNC.fx_env_disengage(a.c) end
  FUNC.env_restore_track(a.c, "ahead:" .. a.key)
end
local function drop(a)
  arms[a.key] = nil
  reaper.CF_Preview_Stop(a.p.pv); FUNC.pv_bury(a.p.sec)
  release_track(a)
end
local function arm(key, w, R)
  local c, part = w.c, w.part
  local lead = LEAD + 0.02
  local p = FUNC.pv_build(part.it.src, c.track_idx, FUNC.eff_vol(c), part.off, w.rate, c.preserve_pitch, c.pitch, nil, c.pan or 0,
    {len = part.len, lead = lead, cs = part.cs})
  if not p then return end
  local a = {key = key, c = c, p = p, T = w.T, lead = lead, sig = sig_of(c, part, w.rate), n = 0, bad = 0}
  arms[key] = a
  -- 軌道先準備好（輸出路由、automation 起始值），聲音一出來就是對的；別的 cue 還在用這條軌道就不動它的值
  -- get the track ready first (routing, automation start values) so the very first sample is right; leave the values alone while another cue uses the track
  local fresh = not FUNC.trk_held(c)
  FUNC.env_save_track(c, nil, "ahead:" .. key)
  if fresh then
    if c.fx_envs and #c.fx_envs > 0 then FUNC.fx_env_check_missing(c); FUNC.fx_env_engage(c); a.fx = true; FUNC.fx_env_apply_at(c, w.ts) end
    FUNC.env_apply_at(c, w.ts)
  end
  a.x0 = lead - R; p.x0 = 0
  reaper.CF_Preview_SetValue(p.pv, "D_POSITION", a.x0)
  reaper.CF_Preview_Play(p.pv)
end
-- 對準：聲音現在的位置應該剛好離起音還有 R 秒 -- align: the sound must be exactly R seconds before its onset
local function sync(a, off)
  for _ = 1, 3 do
    local k, x = read_pair(a.p.pv)
    if not k then return end
    local R = a.T + off - k
    if x <= a.x0 or R < 0.02 then return end
    local err = x - (a.lead - R)
    if math.abs(err) < TOL then a.n = a.n + 1; a.bad = 0; return end
    a.bad = a.bad + 1
    if a.n >= 2 and a.bad < 2 then return end  -- 已確認過兩次卻突然不準：多半是讀數剛好跨 buffer，下一幀再看 -- confirmed twice, now off: probably a read across a buffer edge; look again next frame
    reaper.CF_Preview_SetValue(a.p.pv, "D_POSITION", a.lead - R); a.x0 = -1; a.n = 0
  end
end

function FUNC.ahead_refresh()
  if not clk then return end
  local k = pos(clk.pv); if not k or k <= 0 then return end
  predict(reaper.time_precise())
  for key, a in pairs(arms) do
    local w = want[key]
    -- 不會發生了，或內容變了；已經快出聲卻要改時間的也取消 -- no longer going to happen, or changed; also when it is about to sound at a time that moved
    if not w or not w.off or w.c ~= a.c or sig_of(w.c, w.part, w.rate) ~= a.sig
        or (a.T + w.off - k < 0.03 and (a.n == 0 or math.abs(w.T - a.T) > 0.005)) then drop(a) end
  end
  for key, w in pairs(want) do
    if w.off then
      local a, R = arms[key], w.T + w.off - k
      if not a then
        if R > MIN_LEAD and R <= LEAD then arm(key, w, R) end
      else
        a.off = w.off
        if R > 0.03 then a.T = w.T; sync(a, w.off) end
        local vl = FUNC.db2lin(FUNC.eff_vol(w.c))
        if vl ~= a.p.vl then a.p.vl = vl; reaper.CF_Preview_SetValue(a.p.pv, "D_VOLUME", vl) end
      end
    end
  end
end

-- 引擎真的觸發到這個 item 了：把提前起播的聲音交出去（pid, 理想時間）；沒有就回 nil，照一般方式播
-- the engine has reached this item: hand over the sound started early (pid, ideal time); nil = start it the normal way
function FUNC.ahead_take(c, k, part)
  local a = arms[c.id .. ":" .. k]; if not a then return nil end
  local rate = (c.rate and c.rate > 0) and c.rate or 1.0
  if not FUNC.in_schedule() or a.n == 0 or a.T > reaper.time_precise() + 1e-6 or a.sig ~= sig_of(c, part, rate) then drop(a); return nil end
  arms[a.key] = nil
  a.p.cue_db = FUNC.eff_vol(c); a.p.t0 = a.T
  local pid = FUNC.pv_register(a.p)
  if part.delay < 0.001 then c._aoff = a.off; c._ae = epoch end
  a.fx = nil; release_track(a)  -- play_cue 已經用 cue 自己的名義保留軌道 -- play_cue already holds the track under the cue's own name
  return pid, a.T
end

function FUNC.ahead_stop()
  for _, a in pairs(arms) do drop(a) end
  clock_stop()
end
