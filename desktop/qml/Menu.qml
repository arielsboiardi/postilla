// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Effects
import QtQuick.Templates as T
import Postilla

// Menus in the app's style: a rounded card like the islands, with compact rows. Files
// that import Postilla after QtQuick.Controls get this instead of the Basic style's menu.
// (Native menus, such as the macOS menu bar, keep the system's look.)
T.Menu {
    id: control

    readonly property real widestItem: {
        // Through count and itemAt: contentChildren doesn't always notify when items
        // are added (it stayed empty for the menus in the menu bar).
        let widest = 0
        for (let i = 0; i < count; ++i) {
            const item = itemAt(i)
            if (item)
                widest = Math.max(widest, item.implicitWidth || 0)
        }
        return widest
    }

    implicitWidth: Math.max(180, widestItem + leftPadding + rightPadding)
    implicitHeight: contentItem.implicitHeight + topPadding + bottomPadding

    padding: 5
    margins: 6
    overlap: 4

    delegate: MenuItem {}

    contentItem: ListView {
        implicitHeight: contentHeight
        model: control.contentModel
        interactive: Window.window ? contentHeight + control.topPadding + control.bottomPadding > control.height : false
        clip: true
        currentIndex: control.currentIndex
        boundsBehavior: Flickable.StopAtBounds
    }

    background: Item {
        RectangularShadow {
            anchors.fill: card
            radius: card.radius
            offset.y: 4
            blur: 16
            color: Theme.islandShadow
        }
        Rectangle {
            id: card
            anchors.fill: parent
            radius: 9
            color: Theme.island
            border.color: Theme.islandEdge
            border.width: 0.5
        }
    }

    enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 90 } }
    exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 120 } }
}
