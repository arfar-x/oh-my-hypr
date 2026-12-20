// One window card in the flat overview: rounded live thumbnail, icon+title,
// close button on hover. Data arrives as plain assigned properties from the
// Repeater delegate in shell.qml (which reads modelData) -- the same split
// ii's OverviewWidget/OverviewWindow use, because a delegate component only
// receives the Repeater's modelData when the delegate USAGE declares it.
pragma ComponentBehavior: Bound

import Qt5Compat.GraphicalEffects
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland

Item {
    id: card
    property var shell
    property var toplevel
    property var client
    property string parked // "", "minimized" or "desktop": special-workspace parking
    property bool focused
    property int slot: -1 // grid position (rows order); drives x/y and the ring
    property bool hovered: hover.hovered
    property bool pressed: press.pressed
    // Enter progress, animated explicitly per open. NOT a Behavior: on this
    // quickshell build (Qt 6.12.0 against 6.12.1 libs) a Behavior on a reused
    // delegate stopped replaying after its first cycle, so same-workspace
    // reopens popped in without the stagger.
    property real enter: 0
    property string iconSrc: shell.iconFor(card.client?.class ?? "")
    // Zero-size windows have nothing sane to capture. Parked ones (minimized
    // or desktop) do: the compositor serves the parked surface's buffer, so
    // their cards show live content (soak-tested 20 s open, zero screencopy
    // warnings). An earlier storm of failed captures killed the shell; do not
    // re-add a parked-guard without re-running that soak.
    property bool needsThumb: (card.client?.size?.[0] ?? 0) > 0
        && (card.client?.size?.[1] ?? 0) > 0
    // A surface move or retile (park, restore, minimize, resize) ends the
    // live screencopy recording mid-open: "Ending recording due to screencopy
    // failure" in the shell log, then a frozen, blank, or freed-buffer
    // thumbnail. Nulling the source the moment the change is detected keeps
    // the failure from ever happening (measured: zero failures); re-setting
    // it after a settle gap starts a fresh session, so the preview comes
    // back live. The view's `stopped` signal is never emitted on this build,
    // so the geometry/workspace change -- the exact moment the log shows the
    // recording dying -- is the only trigger available.
    property bool capOn: true
    property var lastSize: null
    property string lastWs: ""
    onClientChanged: {
        if (!card.shell.open || !card.client) return
        const s = card.client.size ?? [0, 0]
        const ws = card.client.workspace?.name ?? ""
        if (card.lastSize
                && card.lastSize[0] === s[0] && card.lastSize[1] === s[1]
                && card.lastWs === ws) return
        const first = !card.lastSize
        card.lastSize = s
        card.lastWs = ws
        if (first) return // first assignment: nothing died, let capture start
        card.capOn = false
        capBounce.restart()
    }
    Timer {
        id: capBounce
        // Settle gap: the retile must finish before the fresh session
        // attaches, or the attach lands mid-animation and freezes half-grey.
        // 400 measured best on the restore leg; 150 recovered the park leg
        // faster but left the restore leg half-grey in testing, and the
        // half-grey is intermittent at both, so the settle stays at 400.
        interval: 400
        onTriggered: card.capOn = true
    }
    property real fit: card.needsThumb
        ? Math.min((card.shell.effW - 28) / card.client.size[0], (card.shell.effH - 96) / card.client.size[1])
        : 0

    width: card.shell.effW
    height: card.shell.effH

    function activate() {
        card.shell.activateClient(card.client.address, card.parked)
    }

    opacity: card.enter
    scale: 0.94 + 0.06 * card.enter
    // Stagger on enter (pause then grow), uniform fast fade on exit.
    SequentialAnimation {
        id: enterAnim
        PauseAnimation { duration: card.shell.open ? Math.max(0, Math.min(card.index, 10)) * card.shell.moStagger : 0 }
        NumberAnimation { target: card; property: "enter"; to: 1; duration: card.shell.moCardIn; easing.type: Easing.OutCubic }
    }
    SequentialAnimation {
        id: exitAnim
        NumberAnimation { target: card; property: "enter"; to: 0; duration: card.shell.moCardOut; easing.type: Easing.InQuad }
    }

    Connections {
        target: card.shell
        function onOpenChanged() {
            if (card.shell.open) {
                card.capOn = true
                card.lastSize = card.client?.size ?? null
                card.lastWs = card.client?.workspace?.name ?? ""
                enterAnim.restart()
            } else exitAnim.restart()
        }
    }
    Component.onCompleted: {
        if (card.shell.open) enterAnim.restart()
        card.glide = true
    }

    // Position is index-driven: when a card is removed the survivors' index
    // shifts and this glides them into the new slots instead of teleporting.
    // Gated off until after creation so a freshly built delegate never flies
    // in from (0, 0) -- duration 0 is an instant set.
    property bool glide: false
    Behavior on x { NumberAnimation { duration: card.glide ? card.shell.moGlide : 0; easing.type: Easing.OutQuad } }
    Behavior on y { NumberAnimation { duration: card.glide ? card.shell.moGlide : 0; easing.type: Easing.OutQuad } }

    // Hover and keyboard share one highlight: moving the mouse over a card
    // makes it the Enter/Delete target.
    HoverHandler { id: hover; onHoveredChanged: if (hovered && card.shell.open) card.shell.focusIndex = card.slot }
    MouseArea {
        id: press
        anchors.fill: parent
        onClicked: card.activate()
        cursorShape: Qt.PointingHandCursor
    }

    Item { // thumbnail area: live capture, or a plain icon when nothing is capturable
        id: thumb
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -18
        width: card.needsThumb ? card.client.size[0] * card.fit : 64
        height: card.needsThumb ? card.client.size[1] * card.fit : 64
        scale: card.pressed ? 0.97 : (card.hovered ? 1.03 : 1)
        Behavior on scale { NumberAnimation { duration: card.shell.moHover; easing.type: Easing.OutQuad } }

        layer.enabled: card.needsThumb
        layer.effect: OpacityMask {
            maskSource: Rectangle { width: thumb.width; height: thumb.height; radius: 14 }
        }

        ScreencopyView {
            visible: card.needsThumb && card.capOn
            anchors.fill: parent
            captureSource: (card.shell.open && card.needsThumb && card.capOn) ? card.toplevel : null
            live: true
        }
        Image { // placeholder where a capture would be; also covers the
            // bounce gap -- a nulled source renders blank (measured), so the
            // icon is the graceful look while the fresh session starts.
            // Fades in over the bounce gap instead of popping.
            visible: !card.needsThumb || !card.capOn
            opacity: visible ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: card.shell.moMicro } }
            anchors.centerIn: parent
            width: 48
            height: 48
            source: card.iconSrc
            mipmap: true
        }
        Rectangle {
            anchors.fill: parent
            radius: 14
            color: (card.hovered || card.focused) ? "#22ffffff" : "#10000000"
            // Keyboard focus reads as a brighter, thicker ring than hover.
            border.color: card.focused ? "#eeffffff" : (card.hovered ? "#99ffffff" : "#33ffffff")
            border.width: card.focused ? 2 : 1
            Behavior on border.color { ColorAnimation { duration: card.shell.moMicro } }
            Behavior on border.width { NumberAnimation { duration: card.shell.moMicro } }
        }
    }

    Column { // icon above title, centered: the folder-grid arrangement
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottomMargin: 4
        spacing: 3
        Image {
            visible: card.iconSrc !== ""
            source: card.iconSrc
            width: card.iconSrc !== "" ? 36 : 0
            height: card.iconSrc !== "" ? 36 : 0
            anchors.horizontalCenter: parent.horizontalCenter
            mipmap: true
        }
        Text {
            text: card.client?.title || ""
            color: "#eeeeee"
            font.pixelSize: 13
            elide: Text.ElideRight
            width: Math.min(implicitWidth, card.shell.effW - 60)
            anchors.horizontalCenter: parent.horizontalCenter
        }
    }

    Text { // parked-window tag
        visible: card.parked !== ""
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.margins: 6
        text: card.parked === "minimized" ? "minimized" : "desktop"
        font.pixelSize: 10
        color: "#cccccc"
    }

    Rectangle { // close button (above the card's MouseArea)
        visible: card.hovered || card.focused
        opacity: (card.hovered || card.focused) ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: card.shell.moMicro; easing.type: Easing.OutQuad } }
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 6
        width: 22
        height: 22
        radius: 11
        scale: closeArea.containsMouse ? 1.12 : 1
        Behavior on scale { NumberAnimation { duration: card.shell.moMicro; easing.type: Easing.OutQuad } }
        color: closeArea.containsMouse ? "#b3000000" : "#66000000"
        Behavior on color { ColorAnimation { duration: card.shell.moMicro } }
        border.color: closeArea.containsMouse ? "#99ffffff" : "#44ffffff"
        border.width: 1
        Text {
            anchors.centerIn: parent
            text: "✕"
            color: closeArea.containsMouse ? "#ffffff" : "#eeeeee"
            font.pixelSize: 12
            Behavior on color { ColorAnimation { duration: card.shell.moMicro } }
        }
        MouseArea {
            id: closeArea
            anchors.fill: parent
            // hoverEnabled defaults to false: without it the area gets no hover
            // events, so containsMouse only flips on press and the hover state
            // (and the pointing-hand cursor) never shows.
            hoverEnabled: true
            onClicked: Hyprland.dispatch(`hl.dsp.window.close({ window = "address:${card.client.address}" })`)
            cursorShape: Qt.PointingHandCursor
        }
    }
}
