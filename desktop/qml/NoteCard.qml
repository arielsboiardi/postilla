// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Effects
import Postilla

// A note as a paper card tinted with its colour: type straight into it, pick a colour,
// or delete it. Like NoteCard in the Apple app; paper-coloured in dark mode too.
Item {
    id: card

    property alias text: field.text
    property color tint: "yellow"

    signal colorPicked(color color)
    signal deleteRequested()
    signal closeRequested()

    function focusText() {
        field.forceActiveFocus()
        field.cursorPosition = field.length
    }

    width: 300
    height: 190
    // The pages are a focus scope that would hand focus back to the hidden field.
    onVisibleChanged: if (!visible) {
        field.focus = false
        scroller.focus = false
    }

    RectangularShadow {
        anchors.fill: paper
        radius: paper.radius
        offset.y: 3
        blur: 16
        color: Qt.rgba(0, 0, 0, 0.22)
    }
    Rectangle {
        id: paper
        anchors.fill: parent
        radius: 5
        color: Qt.tint("white", Qt.alpha(card.tint, 0.3))
        border.color: Qt.alpha(card.tint, 0.9)
        border.width: 1
    }

    ScrollView {
        id: scroller
        anchors.fill: parent
        anchors.margins: 6
        anchors.bottomMargin: footer.height + 4
        TextArea {
            id: field
            objectName: "noteText"
            wrapMode: TextEdit.Wrap
            font.pixelSize: 14
            color: "black"
            selectionColor: Qt.rgba(0.2, 0.52, 0.98, 0.35)
            selectedTextColor: "black"
            placeholderText: qsTr("Note")
            placeholderTextColor: Qt.rgba(0, 0, 0, 0.35)
            background: null
            Keys.onEscapePressed: card.closeRequested()
        }
    }

    Row {
        id: footer
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 8
        height: 26
        spacing: 8

        Repeater {
            model: Theme.markupColors
            AbstractButton {
                required property var modelData
                width: 18
                height: 26
                hoverEnabled: true
                focusPolicy: Qt.NoFocus
                ToolTip.visible: hovered
                ToolTip.delay: 600
                ToolTip.text: modelData.title
                contentItem: Item {
                    Rectangle {
                        anchors.centerIn: parent
                        width: parent.parent.hovered ? 16 : 14
                        height: width
                        radius: width / 2
                        color: modelData.color
                        border.color: Qt.rgba(0, 0, 0, 0.2)
                        border.width: Qt.colorEqual(modelData.color, card.tint) ? 2 : 0.5
                    }
                }
                background: null
                onClicked: card.colorPicked(modelData.color)
            }
        }
    }
    AbstractButton {
        objectName: "deleteNote"
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 6
        width: 30
        height: 30
        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        ToolTip.visible: hovered
        ToolTip.delay: 600
        ToolTip.text: qsTr("Delete Note")
        contentItem: Icon {
            name: "trash-2"
            size: 17
            color: parent.hovered ? "#c62f2f" : "#e05050"
        }
        background: null
        onClicked: card.deleteRequested()
    }
}
