// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
// After Controls: the app's Menu, not the Basic style's.
import Postilla

// A tool button with a small ▾ that opens its options.
Row {
    id: split

    property alias iconName: main.iconName
    property alias active: main.active
    property alias tip: main.tip
    /// The options, shown under the ▾.
    default property alias menuContent: menu.contentData
    readonly property alias menu: menu
    /// A menu of its own to open instead (e.g. a StampMenu).
    property Menu externalMenu: null
    readonly property Menu shownMenu: externalMenu ? externalMenu : menu

    signal clicked()

    spacing: 0

    ChromeButton {
        id: main
        leftPadding: 6
        rightPadding: 4
        onClicked: split.clicked()
    }

    ChromeButton {
        id: chevron
        leftPadding: 2
        rightPadding: 2
        iconName: "chevron-down"
        iconSize: 10
        foreground: Theme.secondaryText
        // Not over its own open menu.
        tip: split.shownMenu.visible ? "" : qsTr("Options")
        background: Rectangle {
            implicitWidth: 13
            implicitHeight: 28
            radius: 5
            color: chevron.pressed || split.shownMenu.visible ? Theme.pressed : chevron.hovered ? Theme.hover : "transparent"
        }
        onClicked: split.shownMenu.popup(chevron, 0, chevron.height + 4)
    }

    Menu {
        id: menu
    }
}
