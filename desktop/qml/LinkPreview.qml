// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Effects
import Postilla

// The card shown while hovering a link: the part of the page it leads to, recoloured
// like the pages, with a caption ("Page 12", "Reference 4 · page 9"); for web links,
// just the address. Doesn't take the pointer.
Item {
    id: card

    property PdfDocument document
    /// From PdfDocument.linkPreview(); empty to hide.
    property var preview: ({})
    readonly property bool hasImage: preview.page !== undefined

    implicitWidth: hasImage ? preview.displayWidth + 2 * padding : Math.min(420, caption.implicitWidth + 2 * padding)
    implicitHeight: (hasImage ? preview.displayHeight + 6 : 0) + caption.implicitHeight + 2 * padding
    width: implicitWidth
    height: implicitHeight
    enabled: false
    readonly property real padding: 8

    RectangularShadow {
        anchors.fill: background
        radius: background.radius
        offset.y: 4
        blur: 18
        color: Theme.islandShadow
    }
    Rectangle {
        id: background
        anchors.fill: parent
        radius: 10
        color: Theme.island
        border.color: Theme.islandEdge
        border.width: 0.5
    }

    Rectangle {
        id: crop
        visible: card.hasImage
        x: card.padding
        y: card.padding
        width: card.hasImage ? card.preview.displayWidth : 0
        height: card.hasImage ? card.preview.displayHeight : 0
        radius: 4
        color: Theme.paper
        clip: true
        Image {
            anchors.fill: parent
            asynchronous: true
            smooth: true
            source: card.hasImage && card.document
                ? "image://pages/" + card.document.docId + "/" + card.preview.page + "/" + AppSettings.pageAppearance
                  + "/" + (card.document.revision, card.document.pageRevision(card.preview.page))
                  + "?clip=" + [card.preview.x, card.preview.y, card.preview.width, card.preview.height].join(",")
                : ""
            sourceSize.width: card.hasImage ? Math.ceil(card.preview.displayWidth * Math.max(2, Screen.devicePixelRatio)) : 0
        }
    }

    Text {
        id: caption
        x: card.padding
        y: card.hasImage ? crop.y + crop.height + 6 : card.padding
        width: card.width - 2 * card.padding
        text: card.preview.caption || ""
        elide: Text.ElideMiddle
        font.pixelSize: Theme.captionFontSize
        color: Theme.secondaryText
    }
}
