// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Templates as T
import Postilla

// A menu row showing a stamp's or signature's picture (a StampLibrary choice), with a
// button to delete the user's own ones.
T.MenuItem {
    id: control

    property string choice
    property bool removable: false

    signal removeRequested()

    implicitWidth: leftPadding + Math.min(preview.implicitWidth, 220) + (removable ? 30 : 0) + rightPadding
    implicitHeight: 40
    leftPadding: 24
    rightPadding: 8
    hoverEnabled: true

    contentItem: Item {
        Image {
            id: preview
            anchors.verticalCenter: parent.verticalCenter
            height: 28
            width: Math.min(implicitWidth * height / Math.max(implicitHeight, 1), 220)
            fillMode: Image.PreserveAspectFit
            horizontalAlignment: Image.AlignLeft
            source: control.choice ? "image://stamps/" + encodeURIComponent(control.choice) + "?" + StampLibrary.revision : ""
            sourceSize.height: 56
            smooth: true
        }
        ChromeButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: control.removable && control.hovered
            iconName: "x"
            iconSize: 12
            foreground: control.highlighted ? "white" : Theme.secondaryText
            tip: qsTr("Delete")
            onClicked: control.removeRequested()
        }
    }

    indicator: Icon {
        x: 7
        anchors.verticalCenter: parent.verticalCenter
        visible: control.checked
        name: "check"
        size: 12
        color: control.highlighted ? "white" : Theme.text
    }

    background: Rectangle {
        width: control.width
        height: control.height
        radius: 5
        // Light, so the picture keeps its colours.
        color: control.highlighted ? Theme.hover : "transparent"
        border.width: control.highlighted ? 1 : 0
        border.color: Theme.accent
    }
}
