-- Steam session management. No helper process or polling of the desktop.
-- See docs/STEAM-WORKSPACE.md for detection and recovery.
local extra_game_classes = {
    -- Native games without steam_app_<appid>: ["exact.app.id"] = true,
}
local parking_prefix = "special:steam-big-picture-"
local target, timer, workspace_rule, parking_rule
local handled, closing = {}, {}

local function role(w)
    if w.class:lower() == "steam" and w.title == "Steam Big Picture Mode" then
        return "big_picture"
    end
    local appid = w.class:match("^steam_app_(%d+)$")
    if (appid and tonumber(appid) > 0) or extra_game_classes[w.class] then
        return "game"
    end
end

local function parked_id(w)
    local name = w.workspace and w.workspace.name or ""
    return tonumber(name:match("^special:steam%-big%-picture%-(%d+)$"))
end

local function move(w, workspace, follow)
    hl.dispatch(hl.dsp.window.move({ window = w, workspace = workspace, follow = follow }))
end

local function fullscreen(w, enabled)
    hl.dispatch(hl.dsp.window.fullscreen({
        window = w, mode = "fullscreen", action = enabled and "set" or "unset"
    }))
end

local function ensure_target(windows)
    if target then return end
    local highest = 0
    for _, ws in ipairs(hl.get_workspaces()) do
        if ws.id > 0 then
            highest = math.max(highest, ws.id)
            if ws.name == "Steam" then target = ws.id end
        end
    end
    for _, w in ipairs(windows) do
        target = target or parked_id(w)
    end
    target = target or (highest + 1)
    -- Keep the empty workspace alive across the last game's close animation,
    -- until Big Picture has been restored by the debounced callback.
    workspace_rule = hl.workspace_rule({ workspace = tostring(target), persistent = true })
    -- Workspace matches use selectors, not regular expressions.
    parking_rule = hl.window_rule({
        match = { class = "^[Ss]team$", title = "^Steam Big Picture Mode$",
            workspace = parking_prefix .. target },
        suppress_event = "activatefocus"
    })
end

local function route(w, follow)
    if not w.workspace or w.workspace.id ~= target then
        move(w, tostring(target), follow)
    end
    -- Keep a positive ID for the shell's numbered workspace model. The name
    -- survives config reloads without writing runtime state to disk.
    hl.dispatch(hl.dsp.workspace.rename({ workspace = tostring(target), name = "Steam" }))
end

local function reconcile()
    local windows, games, pictures = {}, {}, {}
    local present = {}
    for _, w in ipairs(hl.get_windows({ mapped = true })) do
        present[w.stable_id] = true
        if not closing[w.stable_id] then
            table.insert(windows, w)
            local kind = role(w)
            if kind == "game" then table.insert(games, w) end
            if kind == "big_picture" then table.insert(pictures, w) end
        end
    end
    for id in pairs(handled) do
        if not present[id] then handled[id] = nil end
    end
    for id in pairs(closing) do
        if not present[id] then closing[id] = nil end
    end
    if #games == 0 and #pictures == 0 then
        -- Also rescue a parked window that has exited Big Picture mode.
        local parked = false
        for _, w in ipairs(windows) do parked = parked or parked_id(w) ~= nil end
        if not parked then
            for _, w in ipairs(windows) do
                if handled[w.stable_id] == "big_picture" then fullscreen(w, false) end
                handled[w.stable_id] = nil
            end
            if workspace_rule then workspace_rule:set_enabled(false) end
            if parking_rule then parking_rule:set_enabled(false) end
            parking_rule = nil
            workspace_rule, target = nil, nil
            return
        end
    end
    ensure_target(windows)
    local active = hl.get_active_window()
    local workspace = hl.get_active_workspace()
    local may_restore_focus = workspace and workspace.id == target
        and (not active or closing[active.stable_id] or role(active) == "big_picture")

    -- Move games first so parking the last visible Big Picture window cannot
    -- remove the gaming workspace underneath a newly opened game.
    for _, w in ipairs(games) do
        if handled[w.stable_id] ~= "game" then
            local follow = w.active
            route(w, follow)
            fullscreen(w, true)
            handled[w.stable_id] = "game"
        end
    end
    for _, w in ipairs(pictures) do
        if #games > 0 then
            if not parked_id(w) then
                fullscreen(w, false)
                move(w, parking_prefix .. target, false)
            end
        elseif parked_id(w) then
            route(w, false)
            fullscreen(w, true)
            if may_restore_focus then hl.dispatch(hl.dsp.focus({ window = w })) end
        elseif handled[w.stable_id] ~= "big_picture" then
            route(w, w.active)
            fullscreen(w, true)
        end
        handled[w.stable_id] = "big_picture"
    end
    for _, w in ipairs(windows) do
        if not role(w) then
            local was_parked = parked_id(w)
            if was_parked then route(w, false) end
            if was_parked or handled[w.stable_id] == "big_picture" then fullscreen(w, false) end
            handled[w.stable_id] = nil
        end
    end
end

-- A reusable disabled repeating timer acts as a debounce, never a poller.
-- Close events can precede unmapping: ignore their stable IDs immediately.
local function schedule(w)
    if not w or role(w) or handled[w.stable_id] or parked_id(w) then
        -- Create only in an event callback: --verify-config has no event loop
        -- and Hyprland 0.57.2 crashes when constructing a timer at load time.
        if not timer then
            timer = hl.timer(function()
                timer:set_enabled(false)
                reconcile()
            end, { timeout = 250, type = "repeat" })
        else
            timer:set_timeout(250)
        end
    end
end
for _, event in ipairs({ "window.open", "window.title", "window.class" }) do
    hl.on(event, schedule)
end
hl.on("window.close", function(w)
    if role(w) or handled[w.stable_id] or parked_id(w) then
        closing[w.stable_id] = true
        schedule()
    end
end)
hl.on("config.reloaded", function()
    for _, w in ipairs(hl.get_windows({ mapped = true })) do
        schedule(w)
    end
end)
