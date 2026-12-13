// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// Makes a text stamp to keep: words in a frame, optionally with the date and time it is
// placed. show() calls `done` with the new choice ("text:<id>").
Popup {
    id: dialog

    property var done: null

    function show(callback) {
        done = callback
        field.text = ""
        dated.checked = false
        open()
        Qt.callLater(() => field.forceActiveFocus())
    }
    function save() {
        if (field.text.trim() === "")
            return
        const choice = StampLibrary.addTextStamp(field.text, colours.current, dated.checked)
        const callback = done
        done = null
        close()
        if (callback && choice !== "")
            callback(choice)
    }

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(400, (parent ? parent.width : 400) - 40)
    modal: true
    focus: true
    padding: 22
    closePolicy: Popup.CloseOnEscape
    onClosed: done = null

    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, Theme.dark ? 0.45 : 0.22) }
    background: Island { radius: 14 }

    contentItem: Column {
        spacing: 12

        Text {
            text: qsTr("New Text Stamp")
            font.pixelSize: Theme.fontSize
            font.weight: Font.DemiBold
            color: Theme.text
        }
        TextField {
            id: field
            objectName: "stampText"
            width: parent.width
            font.pixelSize: Theme.fontSize
            color: Theme.text
            placeholderText: qsTr("e.g. RECEIVED")
            placeholderTextColor: Theme.secondaryText
            selectByMouse: true
            leftPadding: 8
            rightPadding: 8
            background: Rectangle {
                implicitHeight: 28
                radius: 6
                color: Theme.field
                border.width: field.activeFocus ? 2 : 0.5
                border.color: field.activeFocus ? Theme.accent : Theme.islandEdge
            }
            Keys.onReturnPressed: dialog.save()
            Keys.onEnterPressed: dialog.save()
        }
        // How it will look, on paper.
        Rectangle {
            width: parent.width
            height: 96
            radius: 8
            color: "white"
            border.width: 0.5
            border.color: Theme.islandEdge
            Image {
                objectName: "textStampPreview"
                anchors.fill: parent
                anchors.margins: 14
                visible: field.text.trim() !== ""
                fillMode: Image.PreserveAspectFit
                smooth: true
                sourceSize.height: 136
                source: visible ? "image://stamps/" + encodeURIComponent(
                                      StampLibrary.textStampPreview(field.text, colours.current, dated.checked))
                                : ""
            }
            Text {
                anchors.centerIn: parent
                visible: field.text.trim() === ""
                text: qsTr("Your stamp shows here")
                font.pixelSize: Theme.smallFontSize
                color: "#808080"
            }
        }
        ToggleSwitch {
            id: dated
            width: parent.width
            text: qsTr("Add the date and time it’s placed")
        }
        Item {
            width: parent.width
            height: buttons.height
            ColorChoice {
                id: colours
                anchors.verticalCenter: parent.verticalCenter
                colors: ["red", "green", "blue", "navy", "black"]
            }
            Row {
                id: buttons
                anchors.right: parent.right
                spacing: 8
                DialogButton {
                    text: qsTr("Cancel")
                    onClicked: dialog.close()
                }
                DialogButton {
                    objectName: "saveTextStamp"
                    isDefault: true
                    text: qsTr("Save")
                    enabled: field.text.trim() !== ""
                    onClicked: dialog.save()
                }
            }
        }
    }
}
