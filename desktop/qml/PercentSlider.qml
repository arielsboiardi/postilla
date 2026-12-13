// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// 5–100%, with the value beside it. `chosen` when let go, or on each key press.
Row {
    id: row
    property real value: 1
    signal chosen(real value)
    spacing: 8

    Slider {
        id: slider
        // What the drag reached, reported when it's let go.
        property real reached: row.value
        width: 150
        height: 22
        from: 0.05
        to: 1
        stepSize: 0.05
        snapMode: Slider.SnapAlways
        focusPolicy: Qt.NoFocus
        onMoved: {
            reached = value
            if (!pressed)
                row.chosen(value)
        }
        onPressedChanged: {
            if (pressed)
                reached = value
            else if (Math.abs(reached - row.value) > 0.001)
                row.chosen(reached)
        }
        // Follows the value given, except during a drag.
        Binding on value {
            when: !slider.pressed
            value: row.value
        }
        background: Rectangle {
            x: slider.leftPadding
            y: slider.topPadding + slider.availableHeight / 2 - height / 2
            width: slider.availableWidth
            height: 4
            radius: 2
            color: Theme.pressed
            Rectangle {
                width: slider.visualPosition * parent.width
                height: parent.height
                radius: 2
                color: Theme.accent
            }
        }
        handle: Rectangle {
            x: slider.leftPadding + slider.visualPosition * (slider.availableWidth - width)
            y: slider.topPadding + slider.availableHeight / 2 - height / 2
            width: 16
            height: 16
            radius: 8
            color: "white"
            border.width: 0.5
            border.color: Qt.rgba(0, 0, 0, 0.25)
        }
    }
    Text {
        anchors.verticalCenter: parent.verticalCenter
        width: 34
        horizontalAlignment: Text.AlignRight
        text: qsTr("%1%").arg(Math.round(slider.value * 100))
        font.pixelSize: Theme.smallFontSize
        font.features: { "tnum": 1 }
        color: Theme.text
    }
}
