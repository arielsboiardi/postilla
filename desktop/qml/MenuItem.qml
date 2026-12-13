// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Templates as T
import Postilla

// A menu row: a check mark column on the left, the title, and the shortcut (or a
// submenu arrow) on the right. The highlighted row is filled with the accent colour.
T.MenuItem {
    id: control

    readonly property string title: text.replace(/&(?!&)/g, "")
    readonly property string shortcutText: action && action.shortcut !== undefined
        ? Platform.shortcutText(action.shortcut) : ""
    readonly property color foreground: !enabled ? Theme.tertiaryText
        : highlighted ? "white" : Theme.text

    implicitWidth: leftPadding + titleLabel.implicitWidth
                   + (shortcutText !== "" ? 28 + shortcutLabel.implicitWidth : 0)
                   + (subMenu ? 22 : 0) + rightPadding
    implicitHeight: 26
    leftPadding: 24
    rightPadding: 10
    hoverEnabled: true

    contentItem: Item {
        Text {
            id: titleLabel
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, parent.width - (shortcutLabel.visible ? shortcutLabel.width + 16 : 0))
            text: control.title
            elide: Text.ElideRight
            font.pixelSize: Theme.smallFontSize
            color: control.foreground
        }
        Text {
            id: shortcutLabel
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: control.shortcutText !== "" && !control.subMenu
            text: control.shortcutText
            font.pixelSize: Theme.smallFontSize
            color: control.highlighted && control.enabled ? Qt.rgba(1, 1, 1, 0.8) : Theme.tertiaryText
        }
    }

    indicator: Icon {
        x: 7
        anchors.verticalCenter: parent.verticalCenter
        visible: control.checked
        name: "check"
        size: 12
        color: control.foreground
    }

    arrow: Icon {
        x: control.width - width - 8
        anchors.verticalCenter: parent.verticalCenter
        visible: control.subMenu
        name: "chevron-right"
        size: 12
        color: control.foreground
    }

    background: Rectangle {
        x: 0
        width: control.width
        height: control.height
        radius: 5
        color: control.highlighted && control.enabled ? Theme.accent : "transparent"
    }
}
