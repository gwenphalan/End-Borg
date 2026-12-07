-- Offline controller tests: this fake compositor cannot access the live desktop.
local controller = "dots/.config/hypr/custom/steam.lua"
local passed = 0

local function equal(actual, expected, message)
    assert(actual == expected, (message or "unexpected value") .. ": expected "
        .. tostring(expected) .. ", got " .. tostring(actual))
end

local function session(windows, active_workspace, active_window)
    local state = {
        windows = windows or {}, events = {}, timers = {}, calls = {}, rules = {}, workspace_rules = {},
        workspaces = {}, active_workspace = active_workspace or { id = 1, name = "1" },
        active_window = active_window,
    }
    local function workspace(selector)
        if type(selector) == "table" then return selector end
        local name = tostring(selector):gsub("^name:", "")
        for _, existing in pairs(state.workspaces) do
            if existing.name == name or (tonumber(name) and existing.id == tonumber(name)) then
                return existing
            end
        end
        if not state.workspaces[name] then
            state.workspaces[name] = { name = name, id = tonumber(name) or -100,
                addressable_name = selector, special = name:match("^special:") ~= nil }
        end
        return state.workspaces[name]
    end
    state.workspaces[state.active_workspace.name] = state.active_workspace
    for _, window in ipairs(state.windows) do
        if window.workspace then state.workspaces[window.workspace.name] = window.workspace end
        window.active = window == state.active_window
    end
    local function descriptor(kind)
        return function(options) return { kind = kind, options = options } end
    end
    _G.hl = {
        on = function(name, callback)
            state.events[name] = callback
            return { remove = function() state.events[name] = nil end }
        end,
        window_rule = function(options)
            local rule = { options = options, enabled = true }
            function rule:set_enabled(value) self.enabled = value end
            table.insert(state.rules, rule)
            return rule
        end,
        workspace_rule = function(options)
            local rule = { options = options, enabled = true }
            function rule:set_enabled(value) self.enabled = value end
            table.insert(state.workspace_rules, rule)
            return rule
        end,
        get_windows = function()
            local mapped = {}
            for _, window in ipairs(state.windows) do
                if window.mapped then table.insert(mapped, window) end
            end
            return mapped
        end,
        get_workspaces = function()
            local result = {}
            for _, value in pairs(state.workspaces) do table.insert(result, value) end
            return result
        end,
        get_workspace = function(selector)
            if type(selector) == "table" then return selector end
            local name = tostring(selector):gsub("^name:", "")
            for _, existing in pairs(state.workspaces) do
                if existing.name == name or (tonumber(name) and existing.id == tonumber(name)) then
                    return existing
                end
            end
        end,
        get_active_workspace = function() return state.active_workspace end,
        get_active_window = function() return state.active_window end,
        timer = function(callback, options)
            local timer = { callback = callback, options = options, enabled = true }
            function timer:set_enabled(value) self.enabled = value end
            function timer:set_timeout(value) self.options.timeout = value; self.enabled = true end
            function timer:is_enabled() return self.enabled end
            table.insert(state.timers, timer)
            return timer
        end,
        dsp = {
            focus = descriptor("focus"),
            window = {
                move = descriptor("move"), fullscreen_state = descriptor("fullscreen_state"),
                fullscreen = descriptor("fullscreen"), tag = descriptor("tag"),
                set_prop = descriptor("set_prop"),
            },
            workspace = { rename = descriptor("rename") },
        },
        dispatch = function(command)
            table.insert(state.calls, command)
            local options = command.options
            local window = options.window
            if command.kind == "move" then
                assert(window, "all moves must target a window")
                window.workspace = workspace(options.workspace)
                if options.follow then
                    state.active_workspace = window.workspace
                    state.active_window = window
                end
            elseif command.kind == "fullscreen_state" then
                assert(window, "fullscreen must target a window")
                window.fullscreen = options.internal
                window.fullscreen_client = options.client
            elseif command.kind == "fullscreen" then
                assert(window, "fullscreen must target a window")
                window.fullscreen = options.action == "unset" and 0 or 2
            elseif command.kind == "focus" then
                if window then
                    state.active_window = window
                    state.active_workspace = window.workspace
                elseif options.workspace then
                    state.active_workspace = workspace(options.workspace)
                end
            elseif command.kind == "tag" then
                window.tags = window.tags or {}
                table.insert(window.tags, options.tag)
            elseif command.kind == "rename" then
                local target = workspace(options.workspace)
                target.name = options.name
            end
        end,
    }
    function state:flush()
        -- Timers run once per turn, even when a callback queues another timer.
        local pending = {}
        for _, timer in ipairs(self.timers) do
            if timer.enabled then table.insert(pending, timer) end
        end
        for _, timer in ipairs(pending) do
            if timer.options.type == "oneshot" then timer.enabled = false end
            timer.callback()
        end
    end
    function state:emit(name, window)
        if self.events[name] then self.events[name](window) end
        self:flush()
    end
    function state:open(window)
        for _, existing in ipairs(self.windows) do existing.active = false end
        table.insert(self.windows, window)
        window.active = true
        self.active_window = window
        self:emit("window.open", window)
    end
    function state:close(window)
        -- Match close animation timing: still mapped when window.close is emitted.
        self:emit("window.close", window)
        window.mapped = false
    end
    dofile(controller)
    return state
end

local serial = 0
local function window(class, title, workspace_id)
    serial = serial + 1
    return {
        stable_id = tostring(serial), address = "0x" .. serial, mapped = true,
        class = class, initial_class = class, title = title or "", initial_title = title or "",
        workspace = { id = workspace_id or 1, name = tostring(workspace_id or 1) },
        fullscreen = 0, fullscreen_client = 0, tags = {},
    }
end

local function test(name, callback)
    local ok, error = pcall(callback)
    if not ok then error = name .. ": " .. tostring(error); io.stderr:write(error .. "\n"); os.exit(1) end
    passed = passed + 1
end

-- Scenarios below intentionally assert observable window placement and focus.
test("Big Picture opens fullscreen on a new numeric workspace", function()
    local existing = window("editor", "Work", 7)
    local state = session({ existing })
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    equal(picture.workspace.id, 8)
    equal(picture.workspace.name, "Steam")
    equal(picture.fullscreen, 2)
    equal(state.active_window, picture)
    equal(existing.workspace.id, 7)
end)

test("game shares workspace and hides Big Picture until the last game closes", function()
    local state = session()
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    local target = picture.workspace.id
    local first = window("steam_app_123", "First")
    state:open(first)
    equal(first.workspace.id, target)
    equal(first.fullscreen, 2)
    equal(picture.workspace.name, "special:steam-big-picture-" .. target)
    local second = window("steam_app_456", "Second")
    state:open(second)
    state:close(first)
    equal(picture.workspace.name, "special:steam-big-picture-" .. target)
    state:close(second)
    equal(picture.workspace.id, target)
    equal(picture.fullscreen, 2)
    equal(state.active_window, picture)
end)

test("restore does not steal focus from another workspace", function()
    local state = session()
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    local target = picture.workspace.id
    local game = window("steam_app_42", "Game")
    state:open(game)
    local editor = window("editor", "Work", 15)
    table.insert(state.windows, editor)
    state.active_window = editor
    state.active_workspace = editor.workspace
    state:close(game)
    equal(picture.workspace.id, target)
    equal(state.active_window, editor)
    equal(state.active_workspace.id, 15)
end)

test("restore does not steal focus from an unrelated Steam-workspace window", function()
    local state = session()
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    local game = window("steam_app_42", "Game")
    state:open(game)
    local dialog = window("editor", "Note", game.workspace.id)
    table.insert(state.windows, dialog)
    state.active_window = dialog
    state:close(game)
    equal(state.active_window, dialog)
end)

test("ordinary Steam and unrelated executable windows remain unchanged", function()
    for _, class in ipairs({ "steam", "Steam", "steam_app_0", "steam_app_foo", "steam_app_42-helper", "wine", "game.exe" }) do
        local state = session()
        local other = window(class, "Library")
        state:open(other)
        equal(other.workspace.id, 1, class)
        equal(other.fullscreen, 0, class)
    end
end)

test("late title and class identification is handled", function()
    local state = session()
    local picture = window("Steam", "Steam")
    state:open(picture)
    equal(picture.workspace.id, 1)
    picture.title = "Steam Big Picture Mode"
    state:emit("window.title", picture)
    local target = picture.workspace.id
    assert(target > 1)
    local game = window("unknown", "Game")
    state:open(game)
    game.class = "steam_app_123"
    state:emit("window.class", game)
    equal(game.workspace.id, target)
    equal(picture.workspace.name, "special:steam-big-picture-" .. target)
end)

test("title updates do not repeatedly move or fullscreen a game", function()
    local state = session()
    local game = window("steam_app_123", "Game")
    state:open(game)
    local count = #state.calls
    game.title = "Game - Playing"
    state:emit("window.title", game)
    equal(#state.calls, count)
end)

test("reload recovers parked Big Picture after the normal workspace vanished", function()
    local picture = window("steam", "Steam Big Picture Mode")
    picture.workspace = { id = -99, name = "special:steam-big-picture-8" }
    local state = session({ picture })
    state:emit("config.reloaded")
    equal(picture.workspace.id, 8)
    equal(picture.workspace.name, "Steam")
    equal(picture.fullscreen, 2)
    equal(state.active_workspace.id, 1)
end)

test("reload preserves a running game and keeps Big Picture parked", function()
    local picture = window("steam", "Steam Big Picture Mode")
    picture.workspace = { id = -99, name = "special:steam-big-picture-8" }
    local game = window("steam_app_42", "Game", 8)
    game.workspace.name = "Steam"
    local state = session({ picture, game })
    state:emit("config.reloaded")
    equal(game.workspace.id, 8)
    equal(picture.workspace.name, "special:steam-big-picture-8")
    equal(state.active_workspace.id, 1)
end)

test("leaving Big Picture while hidden restores the ordinary Steam window", function()
    local state = session()
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    local target = picture.workspace.id
    state:open(window("steam_app_42", "Game"))
    picture.title = "Steam"
    state:emit("window.title", picture)
    equal(picture.workspace.id, target)
    equal(picture.fullscreen, 0)
end)

test("leaving Big Picture with no game releases forced fullscreen", function()
    local state = session()
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    picture.title = "Steam"
    state:emit("window.title", picture)
    equal(picture.fullscreen, 0)
end)

test("workspace persists for last-game restoration and is released after session closes", function()
    local state = session()
    local picture = window("steam", "Steam Big Picture Mode")
    state:open(picture)
    local rule = state.workspace_rules[1]
    assert(rule and rule.enabled and rule.options.persistent)
    local parking_rule = state.rules[1]
    equal(parking_rule.options.match.workspace, "special:steam-big-picture-" .. picture.workspace.id)
    local game = window("steam_app_42", "Game")
    state:open(game)
    state:close(game)
    equal(rule.enabled, true)
    state:close(picture)
    equal(rule.enabled, false)
    equal(parking_rule.enabled, false)
end)

print("STEAM WORKSPACE TOTAL {passed:" .. passed .. ",failed:0}")
