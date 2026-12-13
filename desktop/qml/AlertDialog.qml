// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// An alert in the app's own style, for Windows and Linux (macOS shows the system's, see
// Platform.alert). show() takes { message, informative, buttons, cancelIndex, warning }
// and calls `done` with the index of the button clicked; buttons[0] is the default.
Popup {
    id: alert

    property string message
    property string informative
    property var buttons: []
    property int cancelIndex: -1
    property bool warning: false
    property var done: null

    function show(options, callback) {
        message = options.message || ""
        informative = options.informative || ""
        buttons = options.buttons || [qsTr("OK")]
        cancelIndex = options.cancelIndex !== undefined ? options.cancelIndex : -1
        warning = !!options.warning
        done = callback
        open()
        Qt.callLater(() => content.forceActiveFocus())
    }
    function choose(index) {
        const callback = done
        done = null
        close()
        if (callback)
            callback(index)
    }

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(440, (parent ? parent.width : 440) - 40)
    modal: true
    focus: true
    padding: 22
    closePolicy: Popup.NoAutoClose

    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, Theme.dark ? 0.45 : 0.22) }

    background: Island {
        radius: 14
    }

    contentItem: Column {
        id: content
        spacing: 16
        focus: true

        Keys.onReturnPressed: alert.choose(0)
        Keys.onEnterPressed: alert.choose(0)
        Keys.onEscapePressed: if (alert.cancelIndex >= 0) alert.choose(alert.cancelIndex)

        Row {
            width: parent.width
            spacing: 14

            Icon {
                name: alert.warning ? "triangle-alert" : "info"
                size: 28
                color: alert.warning ? Theme.warning : Theme.accent
            }
            Column {
                width: parent.width - 28 - parent.spacing
                spacing: 6
                Text {
                    width: parent.width
                    text: alert.message
                    wrapMode: Text.Wrap
                    font.pixelSize: Theme.fontSize
                    font.weight: Font.DemiBold
                    color: Theme.text
                }
                Text {
                    width: parent.width
                    visible: text !== ""
                    text: alert.informative
                    wrapMode: Text.Wrap
                    font.pixelSize: Theme.smallFontSize
                    color: Theme.secondaryText
                }
            }
        }

        Row {
            anchors.right: parent.right
            spacing: 8
            Repeater {
                model: alert.buttons
                AbstractButton {
                    id: button
                    required property string modelData
                    required property int index
                    readonly property bool isDefault: index === 0
                    objectName: "alertButton" + index
                    text: modelData
                    hoverEnabled: true
                    focusPolicy: Qt.NoFocus
                    leftPadding: 16
                    rightPadding: 16
                    topPadding: 6
                    bottomPadding: 6
                    onClicked: alert.choose(index)
                    contentItem: Text {
                        text: button.text
                        font.pixelSize: Theme.smallFontSize
                        font.weight: button.isDefault ? Font.Medium : Font.Normal
                        color: button.isDefault ? "white" : Theme.text
                        horizontalAlignment: Text.AlignHCenter
                    }
                    background: Rectangle {
                        implicitWidth: 84
                        radius: 7
                        color: button.isDefault
                            ? (button.pressed ? Qt.darker(Theme.accent, 1.15) : Theme.accent)
                            : (button.pressed ? Theme.pressed : button.hovered ? Theme.hover : Theme.field)
                        border.width: button.isDefault ? 0 : 0.5
                        border.color: Theme.islandEdge
                    }
                }
            }
        }
    }
}
