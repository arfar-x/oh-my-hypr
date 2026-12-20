// Flat window overview (our own, next to ii): double-Super shows every real
// window as a live thumbnail on one centered plane.
// Keyboard: arrows/Tab move the highlight, Enter jumps, Delete closes,
// Esc closes. The highlight (focusIndex) follows hover too.
// Open/close/toggle: qs -c overview ipc call overview toggle
// While open, an empty file $XDG_RUNTIME_DIR/overview-open exists so the
// Hyprland key hook can tell "Super tap closes the overview" from "opens launcher".

import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root
    property bool open: false
    property bool shown: false // stays mapped while the fade-out plays
    property var clients: []
    property string clientsRaw: "" // last hyprctl JSON; equal input must not rebuild delegates
    property int activeWorkspaceId: -1
    property int focusIndex: -1 // keyboard/hover highlight; -1 until resolved on open
    property string preferredAddr: "" // window active before the overview opened
    property bool activeResolved: false // the activewindow lookup came back (empty counts)
    property int cellW: 320
    property int cellH: 200
    property int gap: 24
    // Motion tokens: every animation in this shell reads duration from here,
    // per role (ui-ux-pro-max: shared motion tokens, no copied-everywhere
    // value). Arrivals decelerate (Out*), departures accelerate (In*).
    property int moVeilIn: 160
    property int moVeilOut: 100
    property int moCardIn: 200
    property int moCardOut: 90
    property int moGlide: 160
    property int moMicro: 120
    property int moHover: 130
    property int moStagger: 22

    // Blur-in veil: Hyprland blurs the surface the moment it maps, and 0.57
    // removed every runtime knob for blur strength (keyword config gone, layer
    // animations without usable timing), so the ramp is faked: freeze a sharp
    // capture of the desktop before the surface maps, then fade the still away
    // over the already-blurred surface. Reads as blur growing from zero to
    // full; fades on moVeilIn, the same token the dim it reveals uses.
    property int veilGen: 0
    property bool grabbing: false
    property string veilPath: ""
    property url veilSource: ""

    // Strut insets of the focused monitor, measured from hyprctl (reserved =
    // [left, top, right, bottom]): Hyprland insets anchored layer surfaces by
    // them, so negative margins cancel the insets and the blur covers the
    // whole screen. Measured instead of hardcoded because the bar/dock resize;
    // one monitor's struts are used, as before.
    property int strutL: 0
    property int strutT: 0
    property int strutR: 0
    property int strutB: 0

    // Grid geometry: columns are fixed by width, cell size shrinks so every row
    // fits on screen even with dozens of windows.
    property int cols: Math.max(1, Math.floor((surface.width * 0.92) / (cellW + gap)))
    property int rowCount: Math.max(1, Math.ceil(rows.length / cols))
    onRowsChanged: {
        root.syncRows()
        if (!root.open) return
        if (root.rows.length === 0) root.focusIndex = -1
        else if (root.focusIndex < 0) {
            // Keyboard focus starts on the window that was active before the
            // overview opened. The activewindow collector sets preferredAddr a
            // moment after open; resolving to slot 0 before it lands would make
            // Enter/Delete act on the wrong card, so wait for it. In desktop
            // mode there is no active window: once the lookup has come back
            // empty, slot 0 is the best answer there is.
            if (!root.preferredAddr) {
                if (root.activeResolved) root.focusIndex = 0
                return
            }
            const i = root.rows.findIndex(r => r.client.address === root.preferredAddr)
            root.focusIndex = i >= 0 ? i : 0
        } else if (root.focusIndex > root.rows.length - 1) root.focusIndex = root.rows.length - 1
    }
    property real fitScale: Math.min(1, (surface.height * 0.94) / Math.max(1, rowCount * (cellH + gap) - gap))
    property int effW: Math.round(cellW * fitScale)
    property int effH: Math.round(cellH * fitScale)
    property int effGap: Math.round(gap * fitScale)
    property int blockW: cols * (effW + effGap) - effGap
    property int blockH: rowCount * (effH + effGap) - effGap

    function refresh() {
        getClients.running = true
        getActiveWorkspace.running = true
    }

    // Icon name for a WM_CLASS, mirroring ii's AppSearch.guessIcon chain
    // (desktop entry first, then case/name variants) without its fuzzy search.
    function iconFor(cls) {
        if (!cls || cls.length === 0) return Quickshell.iconPath("application-x-executable")
        const entry = DesktopEntries.byId(cls) || DesktopEntries.heuristicLookup(cls)
        if (entry && Quickshell.hasThemeIcon(entry.icon)) return Quickshell.iconPath(entry.icon)
        const rev = cls.split(".").slice(-1)[0]
        const candidates = [cls, cls.toLowerCase(), cls.toLowerCase().replace(/[\s_]+/g, "-"), rev, rev.toLowerCase()]
        for (const name of candidates)
            if (Quickshell.hasThemeIcon(name)) return Quickshell.iconPath(name)
        return Quickshell.iconPath("application-x-executable")
    }

    // Click-to-jump: close first, focus after the panel is gone. A focus
    // dispatch sent while the panel holds exclusive keyboard focus gets
    // undone when the panel unmaps and Hyprland restores the pre-overview
    // focus, so cross-workspace clicks never jumped.
    function activateClient(addr, parked) {
        if (parked !== "" && activeWorkspaceId >= 0)
            Hyprland.dispatch(`hl.dsp.window.move({ window = "address:${addr}", workspace = ${activeWorkspaceId}, follow = true })`)
        root.open = false
        jumpFocus.addr = addr
        jumpFocus.restart()
    }

    Timer {
        id: jumpFocus
        interval: 150 // just after closeTimer's 120 ms unmap
        property string addr
        onTriggered: Hyprland.dispatch(`hl.dsp.focus({ window = "address:${addr}" })`)
    }

    onOpenChanged: {
        // One writer per direction: re-arming one Process with a new command
        // while it is still running does not restart it (running=true on a
        // running process is a no-op), so a close landing inside the open's
        // spawn window would skip its rm. A stranded marker makes every Super
        // tap a no-op -- the tap's own close changes nothing, so nothing would
        // clear it -- until the shell restarts. Separate ids cannot collide.
        if (open) markerOn.running = true
        else markerOff.running = true
        if (open) {
            shown = true
            activeResolved = false
            // Veil appears at full opacity in the first mapped frame (no fade
            // of its own -- it is the desktop still), then lifts to reveal
            // the blur underneath.
            veil.opacity = 1
            liftVeil.restart()
            focusIndex = -1
            preferredAddr = ""
            refresh()
            getActiveWindow.running = true
            pollWs.start()
        } else {
            closeTimer.restart()
            pollWs.stop()
            getStruts.running = true
        }
    }

    Component.onCompleted: {
        // A previous instance that died while open leaves the marker behind, and
        // a fresh instance starts closed -- without this sweep the Super tap
        // state machine keeps "closing" an overview that is not there and every
        // double-Super silently does nothing. Veil stills go with it: a dead
        // grab would otherwise strand megabytes in the runtime dir.
        markerOff.running = true
        getStruts.running = true
    }

    Process { id: markerOn; command: ["sh", "-c", "echo 1 > \"$XDG_RUNTIME_DIR/overview-open\""] }
    Process { id: markerOff; command: ["sh", "-c", "rm -f \"$XDG_RUNTIME_DIR/overview-open\" \"$XDG_RUNTIME_DIR\"/overview-veil-*"] }

    // Grabbing the still delays open by one capture (~150 ms); that is the
    // price of a blur ramp the compositor cannot animate itself. While the
    // grab runs, further open requests are ignored (the desktop is untouched,
    // so a tap in that window simply does nothing).
    function tryOpen() {
        if (root.open || root.grabbing) return
        root.grabbing = true
        root.veilGen++
        // jpeg, not png: on this stack the 1080p png encode costs ~480 ms and
        // the readback itself is fast (jpeg q85 lands in ~50 ms), so png made
        // every open wait half a second. Artifacts are moot: the still is
        // dissolving into the blur while it is on screen.
        root.veilPath = `${Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"}/overview-veil-${root.veilGen}.jpg`
        veilGrab.command = ["sh", "-c",
            `rm -f "$XDG_RUNTIME_DIR"/overview-veil-* && grim -t jpeg -q 85 "$XDG_RUNTIME_DIR/overview-veil-${root.veilGen}.jpg"`]
        veilGrab.running = true
        veilTimeout.restart()
    }

    // Capture failed or hung: map without the veil (blur pops) rather than
    // never opening.
    function abandonVeil() {
        if (!root.grabbing) return
        root.grabbing = false
        veilTimeout.stop()
        root.veilSource = ""
        root.open = true
    }

    Process {
        id: veilGrab
        onExited: exitCode => {
            if (exitCode === 0) root.veilSource = root.veilPath
            else root.abandonVeil()
        }
    }

    Timer {
        id: veilTimeout
        interval: 900
        onTriggered: root.abandonVeil()
    }

    // While the overview is open, a 300 ms poll keeps activeWorkspaceId fresh so
    // a minimized-window jump after a workspace swipe lands on the right ws.
    Timer {
        id: pollWs
        interval: 300
        repeat: true
        onTriggered: getActiveWorkspace.running = true
    }

    Timer {
        id: closeTimer
        interval: 120
        onTriggered: if (!root.open) root.shown = false
    }

    // Refresh shortly after Hyprland events, debounced (same idiom as ii's HyprlandData).
    Timer {
        id: refreshTimer
        interval: 80
        onTriggered: root.refresh()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (!root.open || !root.shown) return
            // A window appearing while the overview is open means something got
            // launched from the dock/bar (clicks there never reach our surface):
            // get out of the way instead of trapping the new window.
            if (event?.name === "openwindow") root.open = false
            // A workspace switch under an open overview (Super+Tab) is the one
            // moment our live thumbnails churn while another shell stacks
            // preview captures on top; zero-size capture requests there were
            // part of the buffer-death chain. The overview is a snapshot of
            // where you were: close it instead of refreshing across the switch.
            else if (event?.name === "workspace" || event?.name === "workspacev2") root.open = false
            else refreshTimer.restart()
        }
    }

    Process {
        id: getClients
        command: ["hyprctl", "clients", "-j"]
        stdout: StdioCollector {
            id: clientsCollector
            onStreamFinished: {
                // Rebuilding the delegate list on every event was allocating a
                // fresh screencopy buffer per card per event until a Wayland
                // stride error killed the shell. Same JSON in, no work out.
                if (clientsCollector.text === root.clientsRaw) return
                // Only remember raw after a good parse: a truncated output
                // must be retried on the next event, not skipped forever as
                // "same as last time".
                try {
                    root.clients = JSON.parse(clientsCollector.text)
                    root.clientsRaw = clientsCollector.text
                    root.syncList()
                } catch (e) {}
            }
        }
    }
    Process {
        id: getActiveWindow
        command: ["hyprctl", "activewindow", "-j"]
        stdout: StdioCollector {
            id: activeWindowCollector
            onStreamFinished: {
                try { root.preferredAddr = JSON.parse(activeWindowCollector.text)?.address ?? "" } catch (e) {}
                root.activeResolved = true
                if (root.open && root.focusIndex < 0 && root.rows.length > 0) {
                    const i = root.rows.findIndex(r => r.client.address === root.preferredAddr)
                    root.focusIndex = i >= 0 ? i : 0
                }
            }
        }
    }

    // Measured at boot and on every close, never while visible: a margin
    // change under an open overview would resize the blurred surface mid-fade.
    Process {
        id: getStruts
        command: ["hyprctl", "monitors", "-j"]
        stdout: StdioCollector {
            id: strutsCollector
            onStreamFinished: {
                try {
                    const ms = JSON.parse(strutsCollector.text)
                    const m = ms.find(x => x.focused) ?? ms[0]
                    const r = m?.reserved ?? [0, 0, 0, 0]
                    root.strutL = r[0] ?? 0
                    root.strutT = r[1] ?? 0
                    root.strutR = r[2] ?? 0
                    root.strutB = r[3] ?? 0
                } catch (e) {}
            }
        }
    }

    Process {
        id: getActiveWorkspace
        command: ["hyprctl", "activeworkspace", "-j"]
        stdout: StdioCollector {
            id: activeWorkspaceCollector
            onStreamFinished: {
                let id
                try { id = JSON.parse(activeWorkspaceCollector.text).id } catch (e) { return }
                // A workspace switch emits no raw event in time, so this poll is
                // the change signal: a new id means the desktop under the
                // overview changed and the snapshot is stale.
                if (id !== root.activeWorkspaceId) root.activeWorkspaceId = id
            }
        }
    }

    // Cards = live toplevels joined with hyprctl client info by address.
    // special: workspaces stay hidden, except the two this shell parks on:
    // special:minimized (Super+Down) and special:desktop (Super+D). Both get a
    // tag; clicking one moves it back to the active workspace.
    // Card order freezes at first sight: addr -> sequence number, assigned in
    // syncRows. The sort key below is only a fallback for windows unseen this
    // session (a first open still groups by workspace); the old key alone
    // changed whenever a window was parked or restored, so Super+D or
    // Super+Down reshuffled the grid between opens.
    property var orderMemo: ({})
    property int orderSeq: 0

    // Single source of truth for the overview list: `rows` is a plain property
    // that only syncList() writes, never a binding. As a binding it recomputed
    // on every clients-JSON mutation, every toplevel change and every orderMemo
    // write (syncRows mutates orderMemo, invalidating the binding it lives
    // in): the list cascaded instead of updating once per real change.
    property var rows: []

    function computeRows() {
        const byAddr = {}
        for (const c of root.clients) byAddr[c.address] = c
        const out = []
        for (const t of ToplevelManager.toplevels.values) {
            const c = byAddr["0x" + t.HyprlandToplevel?.address]
            if (!c) continue
            const ws = c.workspace?.name ?? ""
            if (ws.startsWith("special:") && ws !== "special:minimized" && ws !== "special:desktop") continue
            out.push({ toplevel: t, client: c, parked: ws === "special:minimized" ? "minimized" : (ws === "special:desktop" ? "desktop" : "") })
        }
        out.sort((a, b) => {
            const sa = root.orderMemo[a.client.address]
            const sb = root.orderMemo[b.client.address]
            if (sa !== undefined && sb !== undefined) return sa - sb
            if (sa !== undefined) return -1
            if (sb !== undefined) return 1
            const ap = a.parked !== "", bp = b.parked !== ""
            if (ap !== bp) return ap ? 1 : -1
            return (a.client.workspace?.id ?? 99) - (b.client.workspace?.id ?? 99)
        })
        return out
    }

    // The one writer of rows. Called when fresh client JSON arrives (see
    // getClients); open and event refreshes funnel into that.
    function syncList() { root.rows = root.computeRows() }

    // The Repeater's model: one entry per window, roles addr/parked/slot.
    // slot is the grid position (index into rows) and drives every card's x/y
    // and the focus ring; syncRows updates it in place when the order shuffles,
    // so a reorder glides the survivors instead of re-creating them. Binding
    // the Repeater straight at rows (a fresh array per refresh), or rebuilding
    // the model whenever the order diverged, destroyed and re-created every
    // card: the whole grid replayed its enter animation and every live capture
    // was re-allocated. Structural model changes happen only when a window
    // truly appears or vanishes (one append/remove per window).
    // Only scalars live in the model -- live client data is pulled by the
    // delegates through clientFor/toplevelFor below. Storing the objects in
    // ListModel roles does not work on this Qt build: setProperty on a
    // QObject/variant-map role mis-types the value ("Can't assign to existing
    // role 'client' of different type") and corrupts the model.
    ListModel { id: rowModel }

    function clientFor(addr) {
        for (const c of root.clients) if (c.address === addr) return c
        return null
    }

    function toplevelFor(addr) {
        for (const t of ToplevelManager.toplevels.values)
            if ("0x" + t.HyprlandToplevel?.address === addr) return t
        return null
    }

    function syncRows() {
        const rows = root.rows
        // Freeze the order of windows not seen yet, in list order; seen
        // addresses keep their sequence forever (until the shell restarts).
        for (let i = 0; i < rows.length; i++) {
            const a = rows[i].client.address
            if (root.orderMemo[a] === undefined) root.orderMemo[a] = root.orderSeq++
        }
        const byAddr = {}
        for (let i = 0; i < rows.length; i++) byAddr[rows[i].client.address] = { row: rows[i], pos: i }
        // Structural changes ONLY when a window truly appears or vanishes: one
        // append/remove per window, never a clear-and-rebuild. A reorder is a
        // slot-role update in place -- the delegates keep living and glide.
        for (let i = rowModel.count - 1; i >= 0; i--)
            if (!byAddr[rowModel.get(i).addr]) {
                // Drop the frozen order slot on a true close: a reused address
                // (rare) would otherwise inherit a dead window's slot.
                delete root.orderMemo[rowModel.get(i).addr]
                rowModel.remove(i, 1)
            }
        for (const addr in byAddr)
            if (!modelHasAddr(addr))
                rowModel.append({ addr: addr, parked: byAddr[addr].row.parked, slot: byAddr[addr].pos })
        for (let i = 0; i < rowModel.count; i++) {
            const e = byAddr[rowModel.get(i).addr]
            if (!e) continue
            if (rowModel.get(i).parked !== e.row.parked) rowModel.setProperty(i, "parked", e.row.parked)
            if (rowModel.get(i).slot !== e.pos) rowModel.setProperty(i, "slot", e.pos)
        }
    }

    function modelHasAddr(addr) {
        for (let i = 0; i < rowModel.count; i++) if (rowModel.get(i).addr === addr) return true
        return false
    }

    IpcHandler {
        target: "overview"

        function toggle() { if (root.open) root.open = false; else root.tryOpen() }
        function open() { root.tryOpen() }
        function close() { root.open = false }
    }

    PanelWindow {
        id: surface
        visible: root.shown
        WlrLayershell.namespace: "quickshell:overview-flat"
        WlrLayershell.layer: WlrLayer.Top
        // Exclusive, not OnDemand: with OnDemand the compositor kept keyboard focus on the
        // window below, so Escape never reached us. Exclusive makes the overview modal.
        WlrLayershell.keyboardFocus: root.open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        color: "transparent"
        anchors { top: true; bottom: true; left: true; right: true }
        // Hyprland insets an anchored layer surface by the struts reserved by
        // the top bar and dock, leaving the desktop unblurred above and below.
        // Negative margins cancel that so the blur is full-screen; the values
        // come from getStruts, not constants.
        margins {
            left: -root.strutL
            top: -root.strutT
            right: -root.strutR
            bottom: -root.strutB
        }

        Item {
            id: backdrop
            anchors.fill: parent
            focus: true
            opacity: root.open ? 1 : 0
            Behavior on opacity {
                NumberAnimation {
                    duration: root.open ? root.moVeilIn : root.moVeilOut
                    easing.type: root.open ? Easing.OutQuad : Easing.InQuad
                }
            }

            // The blur itself is the compositor's (layer_rule blur for this
            // namespace, live and always correct); the dim only tints it and
            // lifts card contrast.
            Rectangle { anchors.fill: parent; color: "#700b0b10" }

            MouseArea { anchors.fill: parent; onClicked: root.open = false }

            Keys.onPressed: event => {
                const n = root.rows.length
                if (event.key === Qt.Key_Escape) { root.open = false; return }
                if (n === 0) return
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    const r = root.rows[root.focusIndex]
                    if (r) root.activateClient(r.client.address, r.parked)
                    event.accepted = true
                    return
                }
                if (event.key === Qt.Key_Delete) {
                    const r = root.rows[root.focusIndex]
                    if (r) Hyprland.dispatch(`hl.dsp.window.close({ window = "address:${r.client.address}" })`)
                    event.accepted = true
                    return
                }
                let i = root.focusIndex
                switch (event.key) {
                case Qt.Key_Tab: i += (event.modifiers & Qt.ShiftModifier) ? -1 : 1; break
                case Qt.Key_Right: i += 1; break
                case Qt.Key_Left: i -= 1; break
                case Qt.Key_Down: i += root.cols; break
                case Qt.Key_Up: i -= root.cols; break
                case Qt.Key_Home: i = 0; break
                case Qt.Key_End: i = n - 1; break
                default: return
                }
                i = Math.max(0, Math.min(n - 1, i))
                if (i !== root.focusIndex) { root.focusIndex = i; event.accepted = true }
            }

            Item {
                id: grid
                anchors.fill: parent

                Repeater {
                    model: rowModel
                    delegate: OverviewCard {
                        shell: root
                        required property var modelData
                        required property int index
                        toplevel: root.toplevelFor(modelData.addr)
                        client: root.clientFor(modelData.addr)
                        parked: modelData.parked
                        slot: modelData.slot
                        focused: modelData.slot === root.focusIndex
                        x: (surface.width - root.blockW) / 2 + (modelData.slot % root.cols) * (root.effW + root.effGap)
                        y: (surface.height - root.blockH) / 2 + Math.floor(modelData.slot / root.cols) * (root.effH + root.effGap)
                    }
                }
            }

            // Last sibling so it paints over dim and cards while it lifts.
            Image {
                id: veil
                anchors.fill: parent
                source: root.veilSource
                cache: false
                // The still must be fully loaded before the surface maps, or
                // the first mapped frame shows the blur with no veil over it.
                onStatusChanged: {
                    if (status === Image.Ready && root.grabbing) {
                        root.grabbing = false
                        veilTimeout.stop()
                        root.open = true
                    } else if (status === Image.Error && root.grabbing) root.abandonVeil()
                }
            }
            NumberAnimation {
                id: liftVeil
                target: veil
                property: "opacity"
                to: 0
                duration: root.moVeilIn
                easing.type: Easing.OutQuad
            }
        }
    }
}
