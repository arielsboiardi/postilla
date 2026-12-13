// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// A button that opens a panel of settings: under it in the toolbar, over it in the
// selected annotation's bar (away from the annotation).
//
// In the toolbar the panel is a popup over everything. In the selected annotation's bar
// (`inlineIn` set to the page view) it's drawn in the page view instead, so it moves with
// the bar as the page scrolls and goes under the toolbar and out of the window with it.
ChromeButton {
    id: button

    /// The panel's contents.
    property Item content
    readonly property var panel: inlineIn ? inlinePanel : popup
    property string panelName: ""
    /// The item to draw the panel in, instead of a popup.
    property Item inlineIn: null
    /// Read when placing the inline panel: bind it to whatever moves the button.
    property var follows

    active: panel.visible
    ToolTip.visible: tip !== "" && hovered && !pressed && !panel.visible
    onClicked: panel.visible ? panel.close() : panel.open()

    Popup {
        id: popup
        objectName: button.inlineIn ? "" : button.panelName
        contentItem: button.inlineIn ? null : button.content
        x: (button.width - width) / 2
        y: button.height + 8
        padding: 14
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
        background: PanelSurface {}
    }

    PanelSurface {
        id: inlinePanel
        objectName: button.inlineIn ? button.panelName : ""
        parent: button.inlineIn
        visible: false
        z: 20
        readonly property Item contentItem: button.inlineIn ? button.content : null
        readonly property bool opened: visible
        function open() { visible = true }
        function close() { visible = false }

        width: contentItem ? contentItem.implicitWidth + 28 : 0
        height: contentItem ? contentItem.implicitHeight + 28 : 0
        readonly property point origin: {
            // Worked out again when it opens and whenever the bar moves.
            visible; button.follows; button.x; button.y
            return parent && visible ? button.mapToItem(parent, 0, 0) : Qt.point(0, 0)
        }
        // Centred on the button, kept inside the page view.
        x: parent ? Math.max(8, Math.min(origin.x + (button.width - width) / 2, parent.width - width - 8)) : 0
        // Above the bar, which sits above its annotation: the annotation stays in sight.
        y: origin.y - height - 8

        onContentItemChanged: if (contentItem) {
            contentItem.parent = inlinePanel
            contentItem.x = 14
            contentItem.y = 14
        }
        // Closes with the bar.
        Connections {
            target: button
            function onVisibleChanged() { if (!button.visible) inlinePanel.close() }
        }

        // A press outside it and its button closes it, and still goes through.
        MouseArea {
            parent: inlinePanel.visible ? button.Window.contentItem : null
            anchors.fill: parent
            z: 1000
            acceptedButtons: Qt.AllButtons
            onPressed: mouse => {
                mouse.accepted = false
                const inPanel = inlinePanel.contains(mapToItem(inlinePanel, mouse.x, mouse.y))
                const inButton = button.contains(mapToItem(button, mouse.x, mouse.y))
                if (!inPanel && !inButton)
                    inlinePanel.close()
            }
        }
        Shortcut {
            enabled: inlinePanel.visible
            sequence: "Escape"
            onActivated: inlinePanel.close()
        }
    }

    component PanelSurface: Rectangle {
        radius: 10
        color: Theme.island
        border.color: Theme.islandEdge
        border.width: 0.5
    }
}
