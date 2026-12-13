// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// Which pages of a chosen PDF to insert: all, or ranges typed as in a print dialog
// ("1–3, 7"). show() takes the file's name and page count and calls `done` with the
// 0-based pages to insert; nothing is called when cancelled.
Popup {
    id: dialog

    /// Any document: it reads the ranges.
    property PdfDocument document
    property string fileName
    property int pageCount: 0
    property var done: null
    /// The pages the text names (all when it's empty); empty when it doesn't make sense.
    readonly property var pages: {
        if (field.text.trim() === "") {
            const all = []
            for (let p = 0; p < pageCount; ++p)
                all.push(p)
            return all
        }
        return document ? document.parsePageRange(field.text, pageCount) : []
    }
    readonly property bool valid: pages.length > 0

    function show(name, count, callback) {
        fileName = name
        pageCount = count
        done = callback
        field.text = ""
        open()
        Qt.callLater(() => field.forceActiveFocus())
    }
    function accept() {
        if (!valid)
            return
        const callback = done
        const chosen = pages
        done = null
        close()
        if (callback)
            callback(chosen)
    }
    function cancel() {
        done = null
        close()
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

    background: Island {
        radius: 14
    }

    contentItem: Column {
        spacing: 12

        Text {
            width: parent.width
            text: qsTr("Insert Pages from “%1”").arg(dialog.fileName)
            wrapMode: Text.Wrap
            font.pixelSize: Theme.fontSize
            font.weight: Font.DemiBold
            color: Theme.text
        }
        Text {
            width: parent.width
            text: qsTr("It has %n page(s). Leave the box empty to insert them all.", "", dialog.pageCount)
            wrapMode: Text.Wrap
            font.pixelSize: Theme.smallFontSize
            color: Theme.secondaryText
        }
        TextField {
            id: field
            objectName: "pageRange"
            width: parent.width
            font.pixelSize: Theme.fontSize
            color: Theme.text
            placeholderText: qsTr("All, or e.g. 1–3, 7")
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
            Keys.onReturnPressed: dialog.accept()
            Keys.onEnterPressed: dialog.accept()
        }
        Text {
            width: parent.width
            text: dialog.valid ? qsTr("%1 of %2 pages").arg(dialog.pages.length).arg(dialog.pageCount)
                               : qsTr("Use page numbers from 1 to %1, like 1–3, 7.").arg(dialog.pageCount)
            wrapMode: Text.Wrap
            font.pixelSize: Theme.smallFontSize
            color: dialog.valid ? Theme.secondaryText : Theme.warning
        }

        Row {
            anchors.right: parent.right
            spacing: 8
            Repeater {
                model: [qsTr("Insert"), qsTr("Cancel")]
                AbstractButton {
                    id: button
                    required property string modelData
                    required property int index
                    readonly property bool isDefault: index === 0
                    objectName: isDefault ? "insertRange" : "cancelRange"
                    text: modelData
                    enabled: !isDefault || dialog.valid
                    hoverEnabled: true
                    focusPolicy: Qt.NoFocus
                    leftPadding: 16
                    rightPadding: 16
                    topPadding: 6
                    bottomPadding: 6
                    onClicked: isDefault ? dialog.accept() : dialog.cancel()
                    contentItem: Text {
                        text: button.text
                        opacity: button.enabled ? 1 : 0.5
                        font.pixelSize: Theme.smallFontSize
                        font.weight: button.isDefault ? Font.Medium : Font.Normal
                        color: button.isDefault ? "white" : Theme.text
                        horizontalAlignment: Text.AlignHCenter
                    }
                    background: Rectangle {
                        implicitWidth: 84
                        radius: 7
                        opacity: button.enabled ? 1 : 0.5
                        color: button.isDefault
                            ? (button.pressed ? Qt.darker(Theme.accent, 1.15) : Theme.accent)
                            : (button.pressed ? Theme.pressed : button.hovered ? Theme.hover : Theme.field)
                        border.width: button.isDefault ? 0 : 0.5
                        border.color: Theme.islandEdge
                    }
                }
            }
        }
    }
}
