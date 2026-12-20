// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// The page number as a narrow island in the bottom-right corner, as wide as the toolbar's
// islands are tall: up, the page as a fraction (this one over the count, typed in to go
// there), down. When the page runs under it, it steps aside, coming back for a moment on
// each page change, under the pointer, and while a number is being typed.
Island {
    id: island

    required property DocumentView view
    required property PdfDocument document
    /// Set by the pane: whether a page runs under this corner.
    property bool overPage: false

    property bool justTurned: false
    readonly property bool editing: input.activeFocus
    readonly property bool shows: !overPage || hover.hovered || justTurned || editing

    width: 44
    padding: 0
    opacity: shows ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: island.shows ? 200 : 600; easing.type: Easing.InOutQuad } }

    HoverHandler { id: hover }

    Connections {
        target: island.view
        function onCurrentPageChanged() {
            island.justTurned = true
            turnedTimer.restart()
        }
    }
    Timer {
        id: turnedTimer
        interval: 1500
        onTriggered: island.justTurned = false
    }

    Column {
        width: island.width
        topPadding: 6
        bottomPadding: 6
        spacing: 3

        Arrow {
            objectName: "previousPageButton"
            up: true
            enabled: island.view.currentPage > 0
            tip: qsTr("Previous Page")
            onClicked: island.view.goTo(island.view.currentPage - 1)
        }

        TextField {
            id: input
            objectName: "pageNumberField"
            anchors.horizontalCenter: parent.horizontalCenter
            width: island.width - 12
            height: 22
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: Theme.smallFontSize
            font.weight: Font.Medium
            font.features: { "tnum": 1 }
            color: Theme.text
            padding: 0
            // A label as printed ("iv"), or a place counted from 1.
            readonly property string shown: island.document.pageLabel(island.view.currentPage,
                                                                       island.document.layoutRevision)
            text: shown
            // No box of its own over the fraction bar: a light one under the pointer, or
            // while typing, says it can be typed in.
            background: Rectangle {
                radius: 4
                color: input.activeFocus || input.hovered ? Theme.hover : "transparent"
            }
            onAccepted: {
                const page = island.document.pageForLabel(text)
                if (page >= 0)
                    island.view.jumpTo(page)
                text = Qt.binding(() => input.shown)
                island.view.forceActiveFocus()
            }
            onActiveFocusChanged: if (!activeFocus) text = Qt.binding(() => input.shown)
            Keys.onEscapePressed: island.view.forceActiveFocus()
            ToolTip.visible: hovered && !activeFocus
            ToolTip.delay: 600
            ToolTip.text: island.document.pageDescription(island.view.currentPage, island.document.layoutRevision)
        }
        // The fraction bar.
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: island.width - 20
            height: 1
            color: Theme.secondaryText
            opacity: 0.6
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            width: island.width - 6
            horizontalAlignment: Text.AlignHCenter
            text: island.document.pageCount
            font.pixelSize: Theme.smallFontSize - 1
            font.features: { "tnum": 1 }
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 8
            color: Theme.secondaryText
        }

        Arrow {
            objectName: "nextPageButton"
            up: false
            enabled: island.view.currentPage < island.document.pageCount - 1
            tip: qsTr("Next Page")
            onClicked: island.view.goTo(island.view.currentPage + 1)
        }
    }

    component Arrow: ChromeButton {
        property bool up
        anchors.horizontalCenter: parent.horizontalCenter
        width: island.width - 8
        padding: 0
        topPadding: 2
        bottomPadding: 2
        contentItem: Item {
            implicitHeight: 20
            Icon {
                anchors.centerIn: parent
                name: "chevron-down"
                size: 16
                rotation: parent.parent.up ? 180 : 0
                color: Theme.text
                opacity: parent.parent.enabled ? 1 : 0.35
            }
        }
        background: Rectangle {
            radius: 6
            color: parent.pressed ? Theme.pressed : parent.hovered && parent.enabled ? Theme.hover : "transparent"
        }
    }
}
