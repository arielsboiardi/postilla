// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Effects

// A floating rounded card with a hairline edge and a soft shadow. By default its
// children are laid out in a row; set `layoutChildren: false` to place them yourself.
Item {
    id: island

    default property alias content: row.data
    property real padding: 6
    /// Where the row starts: the padding, unless the island is given a width of its own
    /// and centres its row in it.
    property real leading: padding
    /// Cut the content off at the island's edges (the shadow isn't), for islands that
    /// change size around their content.
    property bool clipsContent: false
    property real radius: Theme.islandRadius
    property bool elevated: true

    implicitWidth: row.implicitWidth + 2 * padding
    implicitHeight: row.implicitHeight + 2 * padding

    RectangularShadow {
        anchors.fill: card
        radius: card.radius
        offset.y: island.elevated ? 5 : 0.5
        blur: island.elevated ? 24 : 2
        color: Theme.islandShadow
    }

    Rectangle {
        id: card
        anchors.fill: parent
        radius: island.radius
        color: Qt.alpha(Theme.island, Theme.islandOpacity)
        border.color: Theme.islandEdge
        border.width: 0.5
    }

    Item {
        anchors.fill: parent
        clip: island.clipsContent

        Row {
            id: row
            anchors.verticalCenter: parent.verticalCenter
            x: island.leading
            spacing: 4
        }
    }
}
