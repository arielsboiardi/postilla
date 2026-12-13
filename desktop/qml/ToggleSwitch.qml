// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// An on/off switch with its label, like a SwiftUI Toggle in the Apple app's Settings.
Switch {
    id: toggle

    spacing: 10
    padding: 0
    hoverEnabled: true

    indicator: Rectangle {
        x: toggle.width - width
        anchors.verticalCenter: parent.verticalCenter
        implicitWidth: 34
        implicitHeight: 20
        radius: height / 2
        color: toggle.checked ? Theme.accent : Theme.pressed
        Behavior on color { ColorAnimation { duration: 120 } }

        Rectangle {
            width: 16
            height: 16
            radius: 8
            y: 2
            x: toggle.checked ? parent.width - width - 2 : 2
            color: "white"
            border.width: 0.5
            border.color: Qt.rgba(0, 0, 0, 0.15)
            Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
        }
    }

    contentItem: Text {
        rightPadding: toggle.indicator.width + toggle.spacing
        text: toggle.text
        font.pixelSize: Theme.fontSize
        color: Theme.text
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.Wrap
    }
}
