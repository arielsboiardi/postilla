// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Effects
import Postilla

// Styles the tooltip that buttons share (`ToolTip.text` and friends) like a small
// island: a rounded card with a hairline edge and a soft shadow, instead of the Basic
// style's plain box. Qt makes one such tooltip for the whole app; this restyles it.
Item {
    id: styler

    Component {
        id: background
        Item {
            RectangularShadow {
                anchors.fill: card
                radius: card.radius
                offset.y: 2
                blur: 8
                color: Theme.islandShadow
            }
            Rectangle {
                id: card
                anchors.fill: parent
                radius: 6
                color: Theme.island
                border.color: Theme.islandEdge
                border.width: 0.5
            }
        }
    }

    Component {
        id: label
        Text {
            required property ToolTip tip
            text: tip.text
            font.pixelSize: Theme.captionFontSize + 1
            color: Theme.text
            wrapMode: Text.Wrap
        }
    }

    Component.onCompleted: {
        const tip = styler.ToolTip.toolTip
        tip.background = background.createObject(tip)
        tip.contentItem = label.createObject(tip, { tip: tip })
        tip.leftPadding = tip.rightPadding = 8
        tip.topPadding = tip.bottomPadding = 4
        tip.margins = 8
    }
}
