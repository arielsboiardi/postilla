// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// A dialog's button; `isDefault` fills it with the accent colour.
AbstractButton {
    id: button

    property bool isDefault: false

    hoverEnabled: true
    focusPolicy: Qt.NoFocus
    leftPadding: 16
    rightPadding: 16
    topPadding: 6
    bottomPadding: 6
    contentItem: Text {
        text: button.text
        opacity: button.enabled ? 1 : 0.5
        font.pixelSize: Theme.smallFontSize
        font.weight: button.isDefault ? Font.Medium : Font.Normal
        color: button.isDefault ? "white" : Theme.text
        horizontalAlignment: Text.AlignHCenter
    }
    background: Rectangle {
        implicitWidth: 84
        radius: 7
        opacity: button.enabled ? 1 : 0.5
        color: button.isDefault
            ? (button.pressed ? Qt.darker(Theme.accent, 1.15) : Theme.accent)
            : (button.pressed ? Theme.pressed : button.hovered ? Theme.hover : Theme.field)
        border.width: button.isDefault ? 0 : 0.5
        border.color: Theme.islandEdge
    }
}
