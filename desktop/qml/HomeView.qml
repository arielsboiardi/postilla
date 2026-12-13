// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Effects
import Postilla

// Recent files as a grid of cards, with a search field.
Rectangle {
    id: home

    required property Workspace workspace
    readonly property RecentFiles recents: workspace.recents

    signal openRequested()

    color: Theme.canvas

    function focusSearch() { searchField.forceActiveFocus() }

    // ---- Header -----------------------------------------------------------------
    Item {
        id: header
        width: parent.width
        height: 54

        Text {
            anchors.left: parent.left
            anchors.leftMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            text: qsTr("Recent")
            font.pixelSize: Theme.fontSize + 1
            font.weight: Font.DemiBold
            color: Theme.text
        }

        Row {
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            spacing: 12

            Rectangle {
                width: 286
                height: 30
                radius: 8
                color: Theme.island
                border.color: searchField.activeFocus ? Theme.accent : Theme.islandEdge
                border.width: searchField.activeFocus ? 1.5 : 0.5

                Icon {
                    id: searchIcon
                    x: 9
                    anchors.verticalCenter: parent.verticalCenter
                    name: "search"
                    size: 14
                    color: Theme.secondaryText
                }
                TextField {
                    id: searchField
                    anchors.left: searchIcon.right
                    anchors.right: clearButton.left
                    anchors.verticalCenter: parent.verticalCenter
                    placeholderText: qsTr("Search recent files")
                    font.pixelSize: Theme.smallFontSize
                    color: Theme.text
                    placeholderTextColor: Theme.secondaryText
                    background: null
                    leftPadding: 6
                    text: home.recents.filter
                    onTextEdited: home.recents.filter = text
                    onAccepted: if (grid.count > 0) home.workspace.open(grid.itemAtIndex(0).url)
                    Keys.onEscapePressed: home.recents.filter = ""
                }
                ChromeButton {
                    id: clearButton
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    visible: searchField.text !== ""
                    padding: 2
                    iconName: "circle-x"
                    iconSize: 14
                    foreground: Theme.secondaryText
                    onClicked: home.recents.filter = ""
                }
            }

            ChromeButton {
                text: qsTr("Open…")
                iconName: "folder"
                active: true
                tip: Shortcuts.tip(qsTr("Open a PDF"), "Ctrl+O")
                onClicked: home.openRequested()
            }
        }
    }

    // ---- Empty states -----------------------------------------------------------
    EmptyPanel {
        anchors.centerIn: grid
        visible: home.recents.totalCount === 0
        iconName: "file-text"
        title: qsTr("No Recent Documents")
        message: qsTr("Open a PDF with %1, or drop one here.").arg(Platform.shortcutText("Ctrl+O"))
    }
    EmptyPanel {
        anchors.centerIn: grid
        visible: home.recents.totalCount > 0 && home.recents.count === 0
        iconName: "search"
        title: qsTr("No Matches")
        message: qsTr("No recent file matches “%1”.").arg(home.recents.filter)
    }

    // ---- Grid -------------------------------------------------------------------
    GridView {
        id: grid

        readonly property real gutter: 24
        readonly property int columns: Math.max(1, Math.floor((width - 2 * gutter + gutter) / (150 + gutter)))
        readonly property real cardWidth: Math.min(180, (width - 2 * gutter - (columns - 1) * gutter) / columns)

        anchors.top: header.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        leftMargin: gutter
        rightMargin: gutter
        topMargin: 8
        bottomMargin: gutter
        clip: true
        model: home.recents
        cellWidth: (width - 2 * gutter) / columns
        cellHeight: 190 + 8 + 36 + 16 + 16 + 26
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        delegate: Item {
            id: card
            required property string path
            required property url url
            required property string name
            required property string subtitle
            required property bool missing

            width: grid.cellWidth
            height: grid.cellHeight

            Rectangle {
                id: cardBackground
                x: (parent.width - width) / 2
                width: grid.cardWidth + 16
                height: column.implicitHeight + 16
                radius: 8
                color: hover.hovered ? Theme.hover : "transparent"

                Column {
                    id: column
                    x: 8
                    y: 8
                    width: grid.cardWidth
                    spacing: 8

                    Item {
                        width: parent.width
                        height: 190
                        opacity: card.missing ? 0.5 : 1

                        // The page, aspect-fit inside the area and resting on its bottom.
                        readonly property real pageWidth: thumb.status === Image.Ready
                            ? Math.min(width, height * thumb.implicitWidth / thumb.implicitHeight) : height * 0.75
                        readonly property real pageHeight: thumb.status === Image.Ready
                            ? pageWidth * thumb.implicitHeight / thumb.implicitWidth : height

                        RectangularShadow {
                            anchors.fill: paper
                            offset.y: hover.hovered ? 2 : 1
                            blur: hover.hovered ? 10 : 4
                            color: Qt.rgba(0, 0, 0, hover.hovered ? 0.28 : 0.16)
                        }
                        Rectangle {
                            id: paper
                            width: parent.pageWidth
                            height: parent.pageHeight
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            color: "white"

                            Image {
                                id: thumb
                                anchors.fill: parent
                                asynchronous: true
                                source: card.missing ? "" : "image://filethumb/" + Platform.encodePath(card.path)
                                sourceSize: Qt.size(320, 420)
                                smooth: true
                            }
                            Icon {
                                anchors.centerIn: parent
                                visible: thumb.status !== Image.Ready
                                name: card.missing ? "folder-x" : "file-text"
                                size: 31
                                color: Qt.rgba(0, 0, 0, 0.26)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: card.name
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        horizontalAlignment: Text.AlignHCenter
                        font.pixelSize: Theme.smallFontSize
                        font.weight: Font.Medium
                        color: Theme.text
                    }
                    Text {
                        width: parent.width
                        text: card.subtitle
                        elide: Text.ElideRight
                        horizontalAlignment: Text.AlignHCenter
                        font.pixelSize: Theme.captionFontSize
                        color: Theme.secondaryText
                    }
                }

                HoverHandler { id: hover }
                TapHandler {
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onTapped: (point, button) => {
                        if (button === Qt.RightButton)
                            cardMenu.popup()
                        else
                            home.workspace.open(card.url)
                    }
                }
                ToolTip.visible: hover.hovered
                ToolTip.delay: 800
                ToolTip.text: card.path

                Menu {
                    id: cardMenu
                    MenuItem { text: qsTr("Open"); onTriggered: home.workspace.open(card.url) }
                    MenuItem {
                        text: qsTr("Show in %1").arg(Platform.fileManagerName)
                        enabled: !card.missing
                        onTriggered: Platform.revealInFileManager(card.path)
                    }
                    MenuSeparator {}
                    MenuItem { text: qsTr("Remove from Recents"); onTriggered: home.recents.remove(card.path) }
                }
            }
        }
    }
}
