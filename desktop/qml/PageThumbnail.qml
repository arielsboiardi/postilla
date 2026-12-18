// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Effects
import Postilla

// A page's thumbnail with a soft shadow and its number underneath; selected pages get
// an accent ring. Used by the sidebar and the page overview.
Item {
    id: thumbnail

    required property PdfDocument document
    required property int page
    /// The box the page fits in is this wide and 1.4 times as tall.
    property real thumbWidth: 120
    property bool selected: false

    readonly property size points: document.pageSize(page, document.layoutRevision)
    readonly property real scale: Math.min(thumbWidth / points.width, thumbWidth * 1.4 / points.height)

    implicitWidth: thumbWidth + 8
    implicitHeight: thumbWidth * 1.4 + 8 + 6 + 16

    Item {
        id: frame
        width: thumbnail.thumbWidth + 8
        height: thumbnail.thumbWidth * 1.4 + 8
        anchors.horizontalCenter: parent.horizontalCenter

        RectangularShadow {
            anchors.fill: paper
            offset.y: 1
            blur: 3
            color: Qt.rgba(0, 0, 0, 0.18)
        }
        Rectangle {
            id: paper
            width: thumbnail.points.width * thumbnail.scale
            height: thumbnail.points.height * thumbnail.scale
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 4
            color: Theme.paper
            Image {
                anchors.fill: parent
                asynchronous: true
                source: "image://pages/" + thumbnail.document.docId + "/" + thumbnail.page + "/"
                        + AppSettings.pageAppearance + "/"
                        + (thumbnail.document.revision, thumbnail.document.pageRevision(thumbnail.page)) + "?thumb"
                retainWhileLoading: true
                // One size for the sidebar and the overview, so they share the cache.
                sourceSize.width: 240
                smooth: true
            }
        }
        Rectangle {
            anchors.fill: paper
            anchors.margins: -3
            radius: 4
            color: "transparent"
            border.color: Theme.accent
            border.width: 2.5
            visible: thumbnail.selected
        }
    }
    Text {
        anchors.top: frame.bottom
        anchors.topMargin: 6
        anchors.horizontalCenter: parent.horizontalCenter
        // What the document calls the page: "iii", or its place counted from 1.
        text: thumbnail.document.pageLabel(thumbnail.page, thumbnail.document.layoutRevision)
        font.pixelSize: 12
        font.features: { "tnum": 1 }
        color: thumbnail.selected ? Theme.accent : Theme.secondaryText
    }
}
