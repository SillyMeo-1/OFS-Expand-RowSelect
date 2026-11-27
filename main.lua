--[[
RowSelect - row-limited drag selection for OpenFunscripter 3.x

OFS selects everything inside the dragged time range, both the upper and the
lower row of points. This extension keeps only the row the playhead sits on.

How it works
------------
The OFS Lua API exposes no mouse position and no timeline canvas, so the
extension cannot see where a drag started. The row is taken from the playhead
instead: while paused, if the playhead sits exactly on an action, that action's
position is the row to keep.

  * playhead exactly on a point  -> a new selection keeps only that row
  * playhead not on a point      -> the selection is left untouched (old
                                    select-all behaviour)
  * fewer than 3 selected points -> nothing happens

Same-height matching keeps points within +-tolerance position units of the row
(default 5). The peak/trough rule keeps the local maxima or minima of the
selection instead, which helps scripts whose rows are not a constant height.

Selection position
------------------
The stock numpad actions call Funscript::AddEditAction, which only writes the
action sitting on the playhead; a selection is ignored. The extension registers
Dynamic key actions "set_pos_0" .. "set_pos_100" that write the whole selection
instead, and it can also recognise a numpad write after the fact and turn it
into a selection write (see the numpad section below). With no selection the
bound actions fall back to the stock behaviour, so a rebound key loses nothing.

All player/script data comes from the documented extension API:
  player.CurrentTime(), player.IsPlaying(), player.FPS()
  ofs.ActiveIdx(), ofs.Script(idx)
  script.actions[], script:selectedIndices(), script:closestAction(t),
  script:markForRemoval(), script:removeMarked(), script:commit(),
  action.at / action.pos / action.selected

Writing the selection back always goes through script:commit() - the only write
path the API has - which also creates one undo step (Ctrl+Z brings the old
selection or positions back).
--]]

local EXT_VERSION = "0.1.1"

-- selection shorter than this is never touched (matches OFS's own top/bottom
-- selection threshold, Funscript::SelectTopActions)
local MIN_SELECTION = 3
-- how often the live selection is polled, in seconds
local POLL_INTERVAL = 0.12
-- very long scripts get polled less often to keep the copies cheap
local HEAVY_SCRIPT_ACTIONS = 20000
local POLL_INTERVAL_SLOW = 0.3
-- an action has to sit this close to the playhead to count as "under it" (s)
local PLAYHEAD_EPS = 0.0006
-- after the extension writes to the script, ignore the resulting selection
-- change for a moment so the row filter does not eat its own edit
local SUPPRESS_AFTER_WRITE = 0.35

local cfg = {
    enabled = true,       -- filter new selections at all
    mode = 1,             -- 1 = same height (+- tolerance), 2 = peaks / troughs
    tolerance = 5,        -- pos tolerance of mode 1
    lang = 2,             -- 1 = Chinese, 2 = English (default)
    detectNumpad = true,  -- turn a numpad write under the playhead into a selection write
}

local MODE_MIN, MODE_MAX = 1, 2
local TOL_MIN, TOL_MAX = 1, 50
local LANG_MIN, LANG_MAX = 1, 2

local wallClock = 0
local pollAccum = 0
local pollInterval = POLL_INTERVAL
local lastSig = nil
local lastActiveIdx = nil
local lastRow = nil         -- row under the playhead, for the window status line
local lastReport = ""
local suppressUntil = -1
local lastErrorAt = -1000
local errorCount = 0

local STR = {
    [1] = {
        lang = "语言",
        enable = "启用按排筛选",
        detectNumpad = "侦测小键盘",
        mode = "判定方式",
        modeSame = "同高容差",
        modePeak = "波峰波谷",
        tolerance = "位置容差",
        apply = "应用到选区",
        rowOn = "播放头下的点: 位置 %d",
        rowOff = "播放头不在点上: 不按排筛选",
        usage1 = "把播放头停到那一排的一个点上 (点一下那个点就行)",
        usage2 = "播放头不在点上时, 拖选就是原来的全选",
        setPosHint = "选好点后暂停, 直接按小键盘 0-9 或 /",
        report = "上次: %s",
        reportNumpad = "小键盘 %d -> %d 个点",
        reportSetPos = "选区 %d 个点 -> %d",
        reportEditPos = "当前点 -> %d",
        reportAddPos = "新增点 %d",
        kept = "保留 %d / %d 个点",
        shortSel = "选区太短 (至少 %d 个点)",
        noScript = "没有可用的脚本",
        noKept = "这一排没有点, 选区不变",
        logFilter = "按排筛选: %d 个点 -> 保留 %d 个",
        logSetPos = "选区改位置: %d 个点 -> %d",
        logNumpad = "小键盘 %d: 选区 %d 个点",
        logEditPos = "当前时间点改成 %d",
        logAddPos = "在播放头新增点 %d",
        logLoaded = "已加载 v" .. EXT_VERSION,
    },
    [2] = {
        lang = "Language",
        enable = "Filter by row",
        detectNumpad = "Detect numpad",
        mode = "Match rule",
        modeSame = "Same height",
        modePeak = "Peak / trough",
        tolerance = "Pos tolerance",
        apply = "Apply to selection",
        rowOn = "Point under playhead: pos %d",
        rowOff = "Playhead not on a point: no row filter",
        usage1 = "Park the playhead on a point of the row (click that point)",
        usage2 = "Playhead not on a point = the old select-all drag",
        setPosHint = "Pause, select points, press numpad 0-9 or /",
        report = "Last: %s",
        reportNumpad = "numpad %d -> %d points",
        reportSetPos = "selection %d points -> %d",
        reportEditPos = "current point -> %d",
        reportAddPos = "added point %d",
        kept = "kept %d / %d points",
        shortSel = "selection too short (min %d points)",
        noScript = "no script available",
        noKept = "no point on that row, selection untouched",
        logFilter = "row filter: %d points -> kept %d",
        logSetPos = "selection positions: %d points -> %d",
        logNumpad = "numpad %d: %d selected points",
        logEditPos = "edited current point to %d",
        logAddPos = "added point at playhead %d",
        logLoaded = "loaded v" .. EXT_VERSION,
    },
}

local function t()
    return STR[cfg.lang] or STR[2]
end

local function num(v, fallback)
    if type(v) == "number" then
        return v
    end
    return fallback
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function log(msg)
    print("[RowSelect] " .. tostring(msg))
end

local function setReport(msg)
    lastReport = msg
end

-- every write this extension does arms the suppress window, so the resulting
-- selection change is not mistaken for user input
local function markWrite()
    suppressUntil = wallClock + SUPPRESS_AFTER_WRITE
end

local function sanitizeConfig()
    cfg.mode = math.floor(clamp(num(cfg.mode, 1), MODE_MIN, MODE_MAX))
    cfg.tolerance = math.floor(clamp(num(cfg.tolerance, 5), TOL_MIN, TOL_MAX))
    cfg.lang = math.floor(clamp(num(cfg.lang, 2), LANG_MIN, LANG_MAX))
    cfg.detectNumpad = not not cfg.detectNumpad
    cfg.enabled = not not cfg.enabled
end

-- selection indices of the live script; selectedIndices() is the fast path,
-- iterating the actions is the fallback if that method ever goes away
local function selectionIndices(script)
    local ok, sel = pcall(function()
        return script:selectedIndices()
    end)
    if ok and sel ~= nil then
        return sel
    end
    local out = {}
    for idx, action in ipairs(script.actions) do
        if action.selected then
            out[#out + 1] = idx
        end
    end
    return out
end

local function selectionSignature(sel)
    local n = #sel
    if n == 0 then
        return "0"
    end
    local mid = sel[math.floor(n / 2) + 1] or sel[1]
    return n .. ":" .. tostring(sel[1]) .. ":" .. tostring(mid) .. ":" .. tostring(sel[n])
end

local function snapshotScript(idx)
    local ok, script = pcall(ofs.Script, idx)
    if not ok or script == nil then
        return nil
    end
    return script
end

local function frameTimeOf()
    local ok, fps = pcall(player.FPS)
    if ok and type(fps) == "number" and fps > 0 then
        return 1.0 / fps
    end
    return 1.0 / 60.0
end

-- position kind of an action inside the whole script (used by the peak mode)
local function actionKind(pos, prevPos, nextPos)
    if pos >= prevPos and pos >= nextPos then
        return "top"
    end
    if pos <= prevPos and pos <= nextPos then
        return "bottom"
    end
    return "mid"
end

-- one cheap read of what sits next to the playhead; also feeds numpad detection
local function makeProbe(script, t, sel)
    local probe = {
        t = t, count = #script.actions,
        nearAt = nil, nearPos = nil, nearIdx = nil, nearSelected = false,
        selCount = (sel ~= nil) and #sel or 0,
    }
    local ok, action, idx = pcall(function()
        return script:closestAction(t)
    end)
    if ok and action ~= nil and idx ~= nil then
        probe.nearAt = action.at
        probe.nearPos = action.pos
        probe.nearIdx = idx
        if sel ~= nil then
            for k = 1, #sel do
                if sel[k] == idx then
                    probe.nearSelected = true
                    break
                end
            end
        end
    end
    return probe
end

-- the action exactly under the playhead, nil when there is none
local function rowFromProbe(script, probe, t)
    if probe == nil or probe.nearIdx == nil or probe.nearAt == nil then
        return nil
    end
    -- action times are float32 seconds, the playhead is a double: the rounding
    -- gap grows with the timestamp, so the tolerance scales with it
    local eps = math.max(PLAYHEAD_EPS, math.abs(t) * 2.4e-7)
    if math.abs(probe.nearAt - t) > eps then
        return nil
    end
    local actions = script.actions
    local idx = probe.nearIdx
    local pos = probe.nearPos
    local prevPos = pos
    local nextPos = pos
    if idx > 1 then
        prevPos = actions[idx - 1].pos
    end
    if idx < #actions then
        nextPos = actions[idx + 1].pos
    end
    return { pos = pos, at = probe.nearAt, idx = idx, kind = actionKind(pos, prevPos, nextPos) }
end

local function keepsPoint(mode, pos, rowPos, tolerance, side, prevPos, nextPos)
    if mode == 2 then
        if side == "bottom" then
            return pos <= prevPos and pos <= nextPos
        end
        return pos >= prevPos and pos >= nextPos
    end
    return math.abs(pos - rowPos) <= tolerance
end

-- rewrites the current selection so only the row under the playhead survives
local function applyRowFilter(script, sel, row)
    if #sel < MIN_SELECTION then
        setReport(string.format(t().shortSel, MIN_SELECTION))
        return false
    end

    local actions = script.actions
    local actionCount = #actions
    local posMin, posMax = 101, -1
    for k = 1, #sel do
        local pos = actions[sel[k]].pos
        if pos < posMin then posMin = pos end
        if pos > posMax then posMax = pos end
    end
    -- peak mode keeps local maxima or minima; the point under the playhead
    -- decides which, a mid point falls back to the half it sits in
    local side = row.kind
    if side ~= "top" and side ~= "bottom" then
        side = "top"
        if row.pos < (posMin + posMax) / 2.0 then
            side = "bottom"
        end
    end

    local keep = {}
    local kept, dropped = 0, 0
    for k = 1, #sel do
        local actionIdx = sel[k]
        local action = actions[actionIdx]
        local prevPos = action.pos
        local nextPos = action.pos
        if actionIdx > 1 then
            prevPos = actions[actionIdx - 1].pos
        end
        if actionIdx < actionCount then
            nextPos = actions[actionIdx + 1].pos
        end
        if keepsPoint(cfg.mode, action.pos, row.pos, cfg.tolerance, side, prevPos, nextPos) then
            keep[k] = true
            kept = kept + 1
        else
            keep[k] = false
            dropped = dropped + 1
        end
    end

    if kept == 0 then
        setReport(t().noKept)
        return false
    end
    if dropped == 0 then
        setReport(string.format(t().kept, kept, #sel))
        return false
    end

    for k = 1, #sel do
        if not keep[k] then
            actions[sel[k]].selected = false
        end
    end
    script:commit()

    local keptIndices = {}
    for k = 1, #sel do
        if keep[k] then
            keptIndices[#keptIndices + 1] = sel[k]
        end
    end
    lastSig = selectionSignature(keptIndices)
    setReport(string.format(t().kept, kept, #sel))
    log(string.format(t().logFilter, #sel, kept))
    return true
end

-- ===== numpad detection =====
-- OFS binds numpad 0-9 and "/" to addEditAction(pos): the action under the
-- playhead is replaced by (CurrentTime, pos), or a new action is created there.
-- Those keys cannot be intercepted from Lua, so the write is recognised after
-- the fact and turned into a selection write: the playhead edit is reverted and
-- every selected point gets that position.

local prevProbe = nil

-- true when a numpad write was recognised and expanded to the selection
local function expandNumpadWrite(script, sel, t, frameTime)
    local prev = prevProbe
    if prev == nil or sel == nil or #sel == 0 then
        return false
    end
    if (prev.selCount or 0) < 2 then
        -- a single selected point is indistinguishable from a dragged point
        return false
    end
    if math.abs(prev.t - t) > 0.0005 then
        -- the playhead moved, so this is not a numpad press
        return false
    end

    local probe = makeProbe(script, t, sel)
    if probe.nearIdx == nil or probe.nearAt == nil or probe.nearPos == nil then
        return false
    end
    -- addEditAction stores CurrentTime() itself, so only that exact time matches
    local eps = math.max(0.0005, math.abs(t) * 2.4e-7)
    if math.abs(probe.nearAt - t) > eps then
        return false
    end
    local pos = probe.nearPos
    if pos < 0 or pos > 100 or (pos % 10) ~= 0 then
        return false
    end

    local added = probe.count == prev.count + 1
    local edited = false
    if (not added) and probe.count == prev.count and prev.nearIdx ~= nil and prev.nearAt ~= nil
        and math.abs(prev.nearAt - t) <= frameTime then
        edited = (prev.nearAt ~= probe.nearAt) or (prev.nearPos ~= probe.nearPos)
    end
    if not added and not edited then
        return false
    end

    if added then
        script:markForRemoval(probe.nearIdx)
        script:removeMarked()
    else
        local action = script.actions[probe.nearIdx]
        action.at = prev.nearAt
        action.pos = prev.nearPos
        if prev.nearSelected then
            -- OFS drops the edited action from the selection; put it back so the
            -- row write below covers it as well
            action.selected = true
        end
    end

    local remaining = selectionIndices(script)
    local actions = script.actions
    local touched = 0
    for k = 1, #remaining do
        local action = actions[remaining[k]]
        if action.pos ~= pos then
            action.pos = pos
            touched = touched + 1
        end
    end
    script:commit()
    markWrite()
    log(string.format(t().logNumpad, pos, #remaining))
    setReport(string.format(t().reportNumpad, pos, #remaining))
    return touched > 0 or added or edited
end

local function pollSelection(force)
    local idx = ofs.ActiveIdx()
    if idx == nil then
        return
    end
    if idx ~= lastActiveIdx then
        lastActiveIdx = idx
        lastSig = nil
        prevProbe = nil
        lastRow = nil
    end

    local script = snapshotScript(idx)
    if script == nil then
        lastRow = nil
        return
    end

    if #script.actions >= HEAVY_SCRIPT_ACTIONS then
        pollInterval = POLL_INTERVAL_SLOW
    else
        pollInterval = POLL_INTERVAL
    end

    local sel = selectionIndices(script)

    local okTime, now = pcall(player.CurrentTime)
    if not okTime or type(now) ~= "number" then
        return
    end
    local okPlaying, playing = pcall(player.IsPlaying)
    playing = okPlaying and playing
    local frameTime = frameTimeOf()

    if (not force) and cfg.detectNumpad and (not playing) and wallClock >= suppressUntil then
        if expandNumpadWrite(script, sel, now, frameTime) then
            prevProbe = nil
            lastSig = nil
            return
        end
    end

    local probe = makeProbe(script, now, sel)
    prevProbe = probe
    local row = rowFromProbe(script, probe, now)
    lastRow = row

    if not cfg.enabled then
        return
    end

    if sel == nil or #sel == 0 then
        lastSig = "0"
        return
    end
    local sig = selectionSignature(sel)
    if not force then
        if sig == lastSig then
            return
        end
        lastSig = sig
    end
    if row == nil then
        -- no point under the playhead: leave the selection as OFS made it
        return
    end
    if playing and not force then
        -- while the video runs the playhead is not a stable reference
        return
    end
    if (not force) and wallClock < suppressUntil then
        -- the selection changed because this extension just wrote to the script
        return
    end
    applyRowFilter(script, sel, row)
end

local function tick(delta)
    local dt = num(delta, 0)
    wallClock = wallClock + dt

    if not cfg.enabled and not cfg.detectNumpad then
        return
    end

    pollAccum = pollAccum + dt
    if pollAccum < pollInterval then
        return
    end
    pollAccum = 0
    pollSelection(false)
end

local function reportError(err)
    errorCount = errorCount + 1
    if (wallClock - lastErrorAt) > 5.0 or errorCount <= 3 then
        lastErrorAt = wallClock
        log("error: " .. tostring(err))
    end
end

local function guarded(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        reportError(err)
    end
end

-- ===== selection position =====
-- OFS numpad actions call Funscript::AddEditAction: they write the action that
-- sits on the playhead and never touch the selection. These helpers write the
-- whole selection instead, and fall back to the numpad behaviour when there is
-- no selection so a rebound key loses nothing.

local function addEditActionAt(script, pos)
    local okTime, time = pcall(player.CurrentTime)
    if not okTime or type(time) ~= "number" then
        return false
    end
    local frameTime = frameTimeOf()

    local action, actionIdx = script:closestAction(time)
    if action ~= nil and actionIdx ~= nil and math.abs(action.at - time) <= frameTime then
        script.actions[actionIdx].pos = pos
        script:commit()
        markWrite()
        log(string.format(t().logEditPos, pos))
        setReport(string.format(t().reportEditPos, pos))
        return true
    end

    script.actions:add(Action.new(time, pos))
    script:commit()
    markWrite()
    log(string.format(t().logAddPos, pos))
    setReport(string.format(t().reportAddPos, pos))
    return true
end

local function setSelectionPosition(pos)
    pos = math.floor(clamp(num(pos, 30), 0, 100))
    local script = snapshotScript(ofs.ActiveIdx())
    if script == nil then
        setReport(t().noScript)
        return false
    end

    local sel = selectionIndices(script)
    if sel == nil or #sel == 0 then
        return addEditActionAt(script, pos)
    end

    local actions = script.actions
    local changed = 0
    for k = 1, #sel do
        local action = actions[sel[k]]
        if action.pos ~= pos then
            action.pos = pos
            changed = changed + 1
        end
    end
    if changed > 0 then
        script:commit()
        markWrite()
        log(string.format(t().logSetPos, changed, pos))
    end
    setReport(string.format(t().reportSetPos, changed, pos))
    return changed > 0
end

local function runSetPosition(pos)
    guarded(function()
        setSelectionPosition(pos)
    end)
end

binding = binding or {}
for _, posValue in ipairs({ 0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100 }) do
    binding["set_pos_" .. posValue] = function()
        runSetPosition(posValue)
    end
end

function init()
    sanitizeConfig()
    wallClock = 0
    pollAccum = 0
    pollInterval = POLL_INTERVAL
    lastSig = nil
    lastActiveIdx = nil
    lastRow = nil
    lastReport = ""
    suppressUntil = -1
    prevProbe = nil
    log(t().logLoaded)
    log("ui: " .. (cfg.lang == 1 and "中文" or "English"))
    -- one read-only api check so a broken binding shows up in the log at once
    local ok, info = pcall(function()
        local script = ofs.Script(ofs.ActiveIdx())
        if script == nil then
            return "no script"
        end
        return string.format("%d actions", #script.actions)
    end)
    if ok then
        log("api: " .. tostring(info))
    else
        log("api error: " .. tostring(info))
    end
end

function update(delta)
    guarded(tick, delta)
end

function gui()
    guarded(buildGui)
end

function buildGui()
    local tt = t()

    -- the selector itself stays in plain ASCII/中文 so its label never repeats
    -- or hides the current choice
    local lang, langChanged = ofs.Combo("Language##RS_LANG", cfg.lang, { "中文", "English" })
    if langChanged and lang ~= cfg.lang then
        cfg.lang = math.floor(clamp(num(lang, cfg.lang), LANG_MIN, LANG_MAX))
        tt = t()
        log("ui: " .. (cfg.lang == 1 and "中文" or "English"))
    end

    ofs.Separator()

    local enabled, enabledChanged = ofs.Checkbox(tt.enable .. "##RS_EN", cfg.enabled)
    if enabledChanged then
        cfg.enabled = not not enabled
    end

    local numpad, numpadChanged = ofs.Checkbox(tt.detectNumpad .. "##RS_NUMPAD", cfg.detectNumpad)
    if numpadChanged then
        cfg.detectNumpad = not not numpad
    end

    local mode, modeChanged = ofs.Combo(tt.mode .. "##RS_MODE", cfg.mode, { tt.modeSame, tt.modePeak })
    if modeChanged then
        cfg.mode = math.floor(clamp(num(mode, 1), MODE_MIN, MODE_MAX))
    end

    local tolerance, toleranceChanged = ofs.DragInt(tt.tolerance .. "##RS_TOL", cfg.tolerance, 1)
    if toleranceChanged then
        cfg.tolerance = math.floor(clamp(num(tolerance, 5), TOL_MIN, TOL_MAX))
    end

    sanitizeConfig()

    ofs.Separator()

    if lastRow ~= nil then
        ofs.Text(string.format(tt.rowOn, lastRow.pos))
    else
        ofs.Text(tt.rowOff)
    end

    if ofs.Button(tt.apply .. "##RS_APPLY") then
        guarded(pollSelection, true)
    end

    if lastReport ~= "" then
        ofs.Text(string.format(tt.report, lastReport))
    end

    ofs.Separator()
    ofs.Text(tt.usage1)
    ofs.Text(tt.usage2)
    ofs.Text(tt.setPosHint)
end
