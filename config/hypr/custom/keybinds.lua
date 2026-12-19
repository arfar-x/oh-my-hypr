hl.bind("CTRL+SUPER+ALT+Slash", hl.dsp.exec_cmd("xdg-open ~/.config/hypr/custom/keybinds.lua"), {description = "Edit user keybinds"} )

-- Recover a frozen desktop shell (quickshell): restart ONLY the shell and reload
-- the Hyprland config. Clients (terminals, opencode, browsers) are left running --
-- a full compositor restart would kill every Wayland client, so we never do that here.
-- $qsConfig is expanded by Hyprland before the script runs (it's not a process env var).
hl.bind("ALT + F2",
    hl.dsp.exec_cmd("~/.config/hypr/custom/scripts/restart-shell.sh $qsConfig"),
    { description = "Session: Restart shell (recover frozen shortcuts)" })

hl.bind("SUPER + Space", hl.dsp.exec_cmd("~/.config/hypr/custom/scripts/switch-layout.sh"), {description = "Input: Switch keyboard layout"})

hl.bind("ALT + Tab", hl.dsp.focus({ last = true }), { description = "Window: Focus last window" })
hl.bind("ALT + SHIFT + Tab", hl.dsp.focus({ last = true }), { description = "Window: Focus last window" })

hl.unbind("SUPER + Tab")

-- Cycle workspaces; the overview opens as a preview only if Super is still held
-- after tabPreviewDelay ms without another Tab press, and closes on Super release.
-- toggleReleaseInterrupt stops the Super release from also toggling search.
local qsIpcSearch = "qs -c $qsConfig ipc call search"
local tabPreviewDelay = 250
local tabPreview = false
local previewShown = false
local previewTimer = nil
local function cycleWorkspace(target)
    hl.dispatch(hl.dsp.focus({ workspace = target }))
    tabPreview = true
    hl.dispatch(hl.dsp.exec_cmd(qsIpcSearch .. " toggleReleaseInterrupt"))
    if previewShown then return end
    if previewTimer then previewTimer:set_enabled(false) end
    previewTimer = hl.timer(function()
        if not tabPreview then return end
        previewShown = true
        hl.dispatch(hl.dsp.exec_cmd(qsIpcSearch .. " previewOpen"))
    end, { timeout = tabPreviewDelay, type = "oneshot" })
end
hl.bind("SUPER + Tab", function() cycleWorkspace("+1") end, { description = "Workspace: Focus next (preview while Super held)" })
hl.bind("SUPER + SHIFT + Tab", function() cycleWorkspace("-1") end, { description = "Workspace: Focus previous (preview while Super held)" })
for _, key in ipairs({ "SUPER_L", "SUPER_R" }) do
    hl.bind(key, function()
        if not tabPreview then return end
        tabPreview = false
        if previewTimer then previewTimer:set_enabled(false) end
        if previewShown then
            previewShown = false
            hl.dispatch(hl.dsp.exec_cmd(qsIpcSearch .. " close"))
        end
    end, { release = true, ignore_mods = true, transparent = true })
end

hl.unbind("SUPER + A")
hl.bind("SUPER + A", hl.dsp.exec_cmd(qsIpcSearch .. " toggle || pkill fuzzel || fuzzel"), { description = "Launcher: Toggle app launcher (fuzzel if the shell is down)" })

-- Window state: Super+Up maximize, Super+Down minimize, Super+D show desktop
local windowState = HOME .. "/.config/hypr/custom/scripts/window-state.sh"
for _, k in ipairs({ "SUPER + Up", "SUPER + Down", "SUPER + D", "SUPER + ALT + Space" }) do hl.unbind(k) end
hl.bind("SUPER + Up", hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }), { description = "Window: Maximize/restore" })
hl.bind("SUPER + Down", hl.dsp.exec_cmd(windowState .. " minimize"), { description = "Window: Minimize" })
hl.bind("SUPER + SHIFT + Z", hl.dsp.exec_cmd(windowState .. " unminimize"), { description = "Window: Restore last minimized" })
hl.bind("SUPER + D", hl.dsp.exec_cmd(windowState .. " show-desktop"), { description = "Show desktop / restore windows" })
-- Floating windows must not stack: every window that becomes floating is placed at
-- centre + cascadeStep * (floating windows already on the workspace), wrapping at the
-- monitor edges, so several at once stay individually reachable.
local cascadeStep = 40
local cascadeSkip = {} -- addresses Super+Z placed itself; the update_state hook skips them

local function rectOf(w)
    local at, sz = w.at, w.size
    local x, y = at.x or at[1], at.y or at[2]
    local ww, hh = sz.x or sz[1], sz.y or sz[2]
    return x, y, ww, hh
end

local function cascadeFloating(w, ww, wh)
    if not w or w.pinned or not w.workspace or w.workspace.id < 0 then return end
    local mon = w.monitor or hl.get_active_monitor()
    if not mon then return end
    if not ww or not wh then
        _, _, ww, wh = rectOf(w)
    end
    if not ww or not wh or ww <= 0 or wh <= 0 then return end
    local others = 0
    for _, o in ipairs(hl.get_workspace_windows(w.workspace.id)) do
        if o.floating and o.mapped and not o.pinned and o.address ~= w.address then
            others = others + 1
        end
    end
    local off = others * cascadeStep
    local spanX = math.max(1, mon.width - ww)
    local spanY = math.max(1, mon.height - wh)
    local x = mon.x + (math.floor(spanX / 2) + off) % spanX
    local y = mon.y + (math.floor(spanY / 2) + off) % spanY
    hl.dispatch(hl.dsp.window.move({ x = x, y = y, window = "address:" .. w.address }))
end

-- Floating a tiled window keeps its geometry, so nothing would visibly happen. Resize it to
-- 70% of the monitor and cascade it into place so windowsMove animates the transition;
-- tiling again animates back into the layout.
hl.bind("SUPER + Z", function()
    local w = hl.get_active_window()
    if not w then return end
    if w.floating then
        hl.dispatch(hl.dsp.window.tag({ tag = "-zfloat", window = "address:" .. w.address }))
        hl.dispatch(hl.dsp.window.float({ action = "disable", window = "address:" .. w.address }))
        return
    end
    local mon = w.monitor or hl.get_active_monitor()
    hl.dispatch(hl.dsp.window.tag({ tag = "+zfloat", window = "address:" .. w.address }))
    cascadeSkip[w.address] = true
    hl.dispatch(hl.dsp.window.float({ action = "enable", window = "address:" .. w.address }))
    if mon then
        local tw, th = math.floor(mon.width * 0.7), math.floor(mon.height * 0.7)
        hl.dispatch(hl.dsp.window.resize({ x = tw, y = th, exact = true, window = "address:" .. w.address }))
        cascadeFloating(w, tw, th)
    end
end, { description = "Window: Float/Tile" })

-- tmux-style resize: Ctrl+B enters a submap, arrows resize (repeatable), Esc/Enter/Ctrl+B exits.
local resizeStep = 40
hl.bind("CTRL + B", hl.dsp.submap("tmux-resize"), { description = "Window: tmux-style resize mode" })
hl.define_submap("tmux-resize", function()
    local dirs = { Left = { -resizeStep, 0 }, Right = { resizeStep, 0 }, Up = { 0, -resizeStep }, Down = { 0, resizeStep } }
    for key, d in pairs(dirs) do
        hl.bind(key, hl.dsp.window.resize({ x = d[1], y = d[2], relative = true }), { repeating = true })
        hl.bind("CTRL + " .. key, hl.dsp.window.resize({ x = d[1] * 3, y = d[2] * 3, relative = true }), { repeating = true })
    end
    hl.bind("Escape", hl.dsp.submap("reset"))
    hl.bind("Return", hl.dsp.submap("reset"))
    hl.bind("CTRL + B", hl.dsp.submap("reset"))
end)

-- Cycle the active workspace's tiling model, tmux next-layout style:
-- dwindle -> master(left) -> master(top) -> master(right) -> master(bottom).
-- Only re-tiles tiled windows: floating windows keep their position, no window is
-- ever maximized/fullscreened/minimized, and the press is a no-op while any window
-- on the workspace is maximized/fullscreened or when fewer than 2 windows are tiled.
local masterOrientation = {} -- per-workspace master orientation, kept in sync by this bind
hl.bind("CTRL + SUPER + SPACE", function()
    local ws = hl.get_active_workspace()
    local tiled = 0
    for _, win in ipairs(hl.get_workspace_windows(ws.id)) do
        if win.fullscreen ~= 0 then
            return
        end
        if not win.floating then
            tiled = tiled + 1
        end
    end
    if tiled < 2 then
        return
    end
    local models = {
        { layout = "dwindle" },
        { layout = "master", orientation = "left" },
        { layout = "master", orientation = "top" },
        { layout = "master", orientation = "right" },
        { layout = "master", orientation = "bottom" },
    }
    local cur = 1
    if ws.tiled_layout == "master" then
        local o = masterOrientation[ws.id] or "left"
        for i, m in ipairs(models) do
            if m.orientation == o then
                cur = i
                break
            end
        end
    elseif ws.tiled_layout ~= "dwindle" then
        cur = 0 -- layout set externally (monocle/scrolling/custom): jump to the first model
    end
    local m = models[(cur % #models) + 1]
    local switching = m.layout ~= ws.tiled_layout
    if switching then
        hl.workspace_rule({ workspace = tostring(ws.id), layout = m.layout })
    end
    if m.orientation then
        masterOrientation[ws.id] = m.orientation
        -- Layout switches apply asynchronously, and master always enters with
        -- its default orientation (left) -- the model we cycle into -- so only
        -- send an orientation message when we are already on master.
        if not switching then
            hl.dispatch(hl.dsp.layout("orientation" .. m.orientation))
        end
    end
end, { description = "Layout: Cycle active workspace tiling model" })

-- Hold Super+X, then Super+left-drag resizes the window; releasing X exits.
hl.unbind("SUPER + X")
hl.bind("SUPER + X", hl.dsp.submap("x-resize"), { description = "Window: hold + left-drag to resize" })
hl.define_submap("x-resize", function()
    hl.bind("SUPER + mouse:272", hl.dsp.window.resize(), { mouse = true })
    hl.bind("Escape", hl.dsp.submap("reset"))
end)

-- Release binds must be universal so they fire inside the submap; only act while in x-resize.
local function leaveXResize()
    if hl.get_current_submap() == "x-resize" then hl.dispatch(hl.dsp.submap("reset")) end
end
for _, k in ipairs({ "X", "SUPER + X", "Super_L", "Super_R", "SUPER + Super_L", "SUPER + Super_R", "code:53", "SUPER + code:53", "code:133", "code:134" }) do
    hl.bind(k, leaveXResize, { release = true, submap_universal = true, non_consuming = true })
end

-- A minimized window that gets focus (dock click, Alt+Tab) returns to the current
-- workspace instead of opening special:minimized on screen. Runs inside Hyprland.
local restoredAt = {}  -- address -> true for 400ms; keeps the park hook from re-hiding a just-restored window
local restoring = false       -- a restore burst is in progress; see below
local followMouseSaved = nil
local lastRestoredAddr = nil

hl.on("window.active", function(win)
    if not win or not win.workspace or win.workspace.name ~= "special:minimized" then return end
    local addr = win.address
    -- Focusing a window inside special:minimized makes that workspace visible, which
    -- focuses one of its remaining windows and warps the pointer onto the overlap of
    -- the parked windows: without a guard, one Alt+Tab drags the whole pile onto the
    -- workspace. During a burst, any further special:minimized activation is that
    -- chain, not the user: do not move it, put focus back on the window that was
    -- actually being restored. Hover focus is also off for the burst (the pointer
    -- warp lands inside the parked windows' rects), and the special workspace is
    -- force-hidden once its asynchronous activation has landed -- the immediate
    -- toggle below races it and can hide it before it turns visible again.
    if restoring then
        if lastRestoredAddr then
            hl.dispatch(hl.dsp.focus({ window = "address:" .. lastRestoredAddr }))
        end
        return
    end
    restoring = true
    lastRestoredAddr = addr
    followMouseSaved = hl.get_config("input:follow_mouse")
    hl.config({ input = { follow_mouse = 0 } })
    hl.timer(function()
        local mon = hl.get_active_monitor()
        if mon and mon.active_special_workspace then
            hl.dispatch(hl.dsp.workspace.toggle_special("minimized"))
        end
        if followMouseSaved ~= nil then
            hl.config({ input = { follow_mouse = followMouseSaved } })
            followMouseSaved = nil
        end
        restoring = false
        lastRestoredAddr = nil
    end, { timeout = 200, type = "oneshot" })
    restoredAt[addr] = true
    hl.timer(function() restoredAt[addr] = nil end, { timeout = 400, type = "oneshot" })
    local mon = hl.get_active_monitor()
    local ws = mon and mon.active_workspace
    if not ws then return end
    hl.dispatch(hl.dsp.window.move({ workspace = ws.id, window = "address:" .. win.address }))
    if mon.active_special_workspace then
        hl.dispatch(hl.dsp.workspace.toggle_special("minimized"))
    end
    hl.dispatch(hl.dsp.focus({ window = "address:" .. win.address }))
    -- Focus does not raise floating windows; the restored window must end up above
    -- the other floaters instead of buried behind them.
    if win.floating then hl.dispatch(hl.dsp.window.bring_to_top()) end
end)

-- Clicking a tiled window sends overlapping floating windows to the back. Hyprland always
-- draws floating above tiled, so they are parked on special:minimized (restore via dock,
-- Alt+Tab or SUPER+SHIFT+Z). rectOf and the cascade helpers are defined above (Super+Z).

local function parkOverlappingFloating(win)
    if not win or win.floating or not win.workspace or not win.workspace.id or win.workspace.id < 0 then return end
    local ax, ay, aw, ah = rectOf(win)
    for _, w in ipairs(hl.get_workspace_windows(win.workspace.id)) do
        if w.floating and w.mapped and not w.pinned and w.address ~= win.address
            and not restoredAt[w.address] then
            local x, y, ww, hh = rectOf(w)
            if x < ax + aw and ax < x + ww and y < ay + ah and ay < y + hh then
                local f = io.open((os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-window-state/minimized", "a")
                if f then f:write(w.address, "\n"); f:close() end
                hl.dispatch(hl.dsp.window.move({ workspace = "special:minimized", window = "address:" .. w.address, follow = false }))
            end
        end
    end
end

-- Only an actual click triggers it. Hover focus (follow_mouse) must not park floating windows
-- such as Settings just because the pointer crossed a tiled window. The click passes through.
hl.bind("mouse:272", function() parkOverlappingFloating(hl.get_active_window()) end,
    { non_consuming = true, description = "Window: park floating windows behind a clicked tiled window" })

-- Same for focus changes from any other source (Alt+Tab picker, focus-last, dock):
-- when a tiled window becomes active, overlapping floating windows go behind it too.
-- Alt+Tab back restores them (the window.active hook above moves them to this workspace).
-- Hover focus must not park: with follow_mouse the pointer crossing a tiled window focuses
-- it, and that must not make a floating window disappear. Dispatcher-driven focus (Alt+Tab,
-- focus-last) warps the pointer to the exact centre of the window it focuses; hover leaves
-- it wherever the user put it, almost surely not the centre. The warp lands *after* this
-- hook runs, so the centre check is deferred past it; the window must still be active when
-- the timer fires, or a focus change that beat it to the punch skips the park.
-- Real clicks park via the mouse:272 bind below.
local function pointerWarpedToCentre(w)
    local pos = hl.get_cursor_pos()
    if not pos then return false end
    local x, y, ww, hh = rectOf(w)
    return math.abs(pos.x - (x + ww / 2)) < 0.6 and math.abs(pos.y - (y + hh / 2)) < 0.6
end

hl.on("window.active", function(win)
    if not win or win.floating then return end
    local addr = win.address
    hl.timer(function()
        local w = hl.get_window("address:" .. addr)
        if w and w.active and not w.floating and pointerWarpedToCentre(w) then
            parkOverlappingFloating(w)
        end
    end, { timeout = 120, type = "oneshot" })
end)

-- Cascade the other two ways a window becomes floating: opened already floating
-- (dialogs, rule-floated windows) and switched to floating at runtime (app request,
-- toggle from elsewhere). Super+Z places its own window and skips the second hook.
hl.on("window.open", function(win)
    local w = win
    if type(w) == "string" then
        w = hl.get_window(w) or hl.get_window("address:" .. w)
    end
    if w and w.floating then cascadeFloating(w) end
end)

hl.on("window.update_state", function(win, changes)
    if not (changes and changes.float) then return end
    if win and cascadeSkip[win.address] then
        cascadeSkip[win.address] = nil
        return
    end
    cascadeFloating(win)
end)

-- Alt+Tab window picker (quickshell altTab module). Hold Alt, Tab cycles, arrows move, release Alt focuses.
-- While the picker is open we sit in the "alt-tab" submap so Alt+Arrows only navigate the picker;
-- everywhere else Alt+Arrows keep working in apps. Binds are universal so they work in and out of it.
local qsIpcAlt = "qs -c $qsConfig ipc call altTab"
local altTabOpen = false
local function altTabCall(cmd)
    altTabOpen = true
    hl.dispatch(hl.dsp.submap("alt-tab"))
    hl.dispatch(hl.dsp.exec_cmd(qsIpcAlt .. " " .. cmd .. " || hyprctl dispatch 'hl.dsp.focus({ last = true })'"))
end
for _, k in ipairs({ "ALT + Tab", "ALT + SHIFT + Tab" }) do hl.unbind(k) end
hl.bind("ALT + Tab", function() altTabCall("next") end, { description = "Window: Alt+Tab picker (next)", submap_universal = true })
hl.bind("ALT + SHIFT + Tab", function() altTabCall("prev") end, { description = "Window: Alt+Tab picker (previous)", submap_universal = true })
hl.define_submap("alt-tab", function()
    for key, cmd in pairs({ Left = "left", Right = "right", Up = "up", Down = "down" }) do
        hl.bind("ALT + " .. key, hl.dsp.exec_cmd(qsIpcAlt .. " " .. cmd), { repeating = true })
    end
    -- ignore_mods: Escape must cancel while Alt is still held; a bind without the
    -- modifier never fires while a modifier is down.
    hl.bind("Escape", function()
        altTabOpen = false
        hl.dispatch(hl.dsp.submap("reset"))
        hl.dispatch(hl.dsp.exec_cmd(qsIpcAlt .. " cancel"))
    end, { ignore_mods = true })
end)
for _, k in ipairs({ "ALT_L", "ALT_R" }) do
    hl.bind(k, function()
        if not altTabOpen then return end
        altTabOpen = false
        hl.dispatch(hl.dsp.submap("reset"))
        hl.dispatch(hl.dsp.exec_cmd(qsIpcAlt .. " confirm"))
    end, { release = true, ignore_mods = true, transparent = true, submap_universal = true })
end

-- Super+P display mode picker (quickshell displayMode module), same flow as Alt+Tab:
-- hold Super, P cycles (Left/Right too), release Super applies, Escape cancels.
-- The first press opens it on the current mode, so a quick tap changes nothing.
-- Window pin moves to Super+Alt+P to make room.
local qsIpcDisp = "qs -c $qsConfig ipc call displayMode"
local displayOpen = false
local function displayCall(cmd)
    displayOpen = true
    hl.dispatch(hl.dsp.submap("display-mode"))
    hl.dispatch(hl.dsp.exec_cmd(qsIpcDisp .. " " .. cmd))
end
local function displayEnd(cmd)
    if not displayOpen then return end
    displayOpen = false
    hl.dispatch(hl.dsp.submap("reset"))
    hl.dispatch(hl.dsp.exec_cmd(qsIpcDisp .. " " .. cmd))
end
hl.unbind("SUPER + P")
hl.bind("SUPER + P", function() displayCall("open") end, { description = "Display: Mode picker (hold Super, P cycles)", submap_universal = true })
hl.bind("SUPER + ALT + P", hl.dsp.window.pin(), { description = "Window: Pin" })
hl.define_submap("display-mode", function()
    for key, cmd in pairs({ Left = "left", Right = "right" }) do
        hl.bind("SUPER + " .. key, hl.dsp.exec_cmd(qsIpcDisp .. " " .. cmd), { repeating = true })
    end
    hl.bind("Escape", function() displayEnd("cancel") end, { ignore_mods = true })
end)
for _, k in ipairs({ "SUPER_L", "SUPER_R" }) do
    hl.bind(k, function() displayEnd("confirm") end,
        { release = true, ignore_mods = true, transparent = true, submap_universal = true })
end

-- Any key pressed while Super is held cancels the "tap Super = open launcher" release action.
-- Without this, quickshell's searchToggleRelease fires on every Super release (Super+T, minimize...)
-- and opens the launcher. Upstream does this with a catchall bind, but Hyprland's Lua API only
-- allows catchall inside submaps, so we watch raw key events instead.
-- keycodes: 133 = Super_L, 134 = Super_R (evdev + 8).
local superHeld = {}
-- Super tap state machine: single tap opens the ii launcher (overviewWorkspacesToggle),
-- double tap opens the flat overview shell. A hold past 500 ms, or any other key while
-- Super is held, cancels the tap -- same rules the ii QML chain used.
local superTapTimer = nil
local superHoldTimer = nil
local superTapCancelled = false
-- The overview shell writes/removes this marker while it is open, so a Super tap
-- can close it instead of opening the launcher on top of it.
local overviewState = (os.getenv("XDG_RUNTIME_DIR") or "/run/user/1000") .. "/overview-open"
-- After a Super tap closed the overview, ignore the launcher for a short window so
-- the second half of a double-Super does not immediately re-open something.
local superMuted = false
local superMuteTimer = nil
hl.on("input.keyboard.key", function(keycode, _, state)
    -- Leave the Super+X resize mode when X or Super is released. The release binds above are
    -- not delivered reliably while a mouse button is held, so this raw event is the safety net.
    if state == 0 and (keycode == 53 or keycode == 133 or keycode == 134) then
        leaveXResize()
    end
    -- Safety net for the Alt+Tab picker: the Alt release bind is not delivered reliably while the
    -- pointer sits on the picker overlay, which left it stuck open. keycodes: 64 = Alt_L, 108 = Alt_R.
    if state == 0 and (keycode == 64 or keycode == 108) and altTabOpen then
        altTabOpen = false
        hl.dispatch(hl.dsp.submap("reset"))
        hl.dispatch(hl.dsp.exec_cmd(qsIpcAlt .. " confirm"))
    end
    -- Safety net for the display picker, same reason: Super release must always apply/close it.
    if state == 0 and (keycode == 133 or keycode == 134) then
        displayEnd("confirm")
    end
    if keycode == 133 or keycode == 134 then
        local wasHeld = superHeld[keycode]
        superHeld[keycode] = (state == 1) or nil
        if state == 1 then
            superTapCancelled = false
            if superHoldTimer then superHoldTimer:set_enabled(false) end
            superHoldTimer = hl.timer(function() superTapCancelled = true end, { timeout = 500, type = "oneshot" })
        elseif wasHeld then
            if superHoldTimer then superHoldTimer:set_enabled(false); superHoldTimer = nil end
            if is_file_exists(overviewState) then
                -- Super tap while the flat overview is open: close it (respawn-safe),
                -- never the launcher.
                if superTapTimer then superTapTimer:set_enabled(false); superTapTimer = nil end
                hl.dispatch(hl.dsp.exec_cmd("qs -c overview ipc call overview close || qs -c $qsConfig ipc call search previewOpen"))
                superMuted = true
                if superMuteTimer then superMuteTimer:set_enabled(false) end
                superMuteTimer = hl.timer(function() superMuted = false end, { timeout = 450, type = "oneshot" })
            elseif superTapCancelled then
                if superTapTimer then superTapTimer:set_enabled(false); superTapTimer = nil end
            elseif superTapTimer then
                -- Second release inside 300 ms: double tap -> flat overview. Respawn the
                -- shell if it is not running; ii grid stays the last-resort fallback.
                superTapTimer:set_enabled(false); superTapTimer = nil
                hl.dispatch(hl.dsp.exec_cmd("qs -c overview ipc call overview toggle || (setsid qs -c overview >/dev/null 2>&1 & sleep 0.6; qs -c overview ipc call overview open) || qs -c $qsConfig ipc call search previewOpen"))
            else
                superTapTimer = hl.timer(function()
                    superTapTimer = nil
                    if superMuted then return end
                    hl.dispatch(hl.dsp.global("quickshell:overviewWorkspacesToggle"))
                end, { timeout = 300, type = "oneshot" })
            end
        end
    elseif state == 1 and (superHeld[133] or superHeld[134]) then
        superTapCancelled = true
    end
end)

-- Mouse buttons/scroll with Super held (drag-move/resize, workspace scroll) also count as a
-- Super combo; the raw keyboard hook above can't see them, so cancel the tap here.
for _, k in ipairs({ "mouse:272", "mouse:273", "mouse:274", "mouse_down", "mouse_up" }) do
    hl.bind("SUPER + " .. k, function() superTapCancelled = true end, { non_consuming = true })
end


hl.bind("CTRL + SUPER + Z", hl.dsp.exec_cmd("~/.config/quickshell/ii/scripts/idle/screensaver.sh toggle"), { description = "Utilities: Toggle screensaver" })

-- Screensaver dismissal: while the screensaver runs this submap is active, and any key or mouse
-- button leaves it and stops the screensaver, whatever animation is running in the terminal.
local screensaverStop = "~/.config/quickshell/ii/scripts/idle/screensaver.sh stop"
hl.define_submap("screensaver", function()
    hl.bind("catchall", hl.dsp.exec_cmd(screensaverStop))
    for _, b in ipairs({ "mouse:272", "mouse:273", "mouse:274", "mouse_down", "mouse_up" }) do
        hl.bind(b, hl.dsp.exec_cmd(screensaverStop))
    end
end)
