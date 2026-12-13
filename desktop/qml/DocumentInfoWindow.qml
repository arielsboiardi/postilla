// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// File and PDF properties of the selected tab's document, in a window of its own
// (File → Document Info, Ctrl+I / ⌘I).
Window {
    id: infoWindow

    property PdfDocument document

    readonly property var sections: visible && document && document.status === PdfDocument.Ready
        ? document.info() : []

    title: qsTr("Document Info")
    width: 400
    height: 520
    minimumWidth: 320
    minimumHeight: 240
    color: Theme.canvas

    Shortcut { sequences: [StandardKey.Close, "Esc"]; onActivated: infoWindow.close() }

    EmptyPanel {
        anchors.centerIn: parent
        width: parent.width - 40
        visible: infoWindow.sections.length === 0
        iconName: "info"
        title: qsTr("No Document")
        message: qsTr("Select a document tab to see its information.")
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: column.implicitHeight + 40
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {}

        Column {
            id: column
            x: 20
            y: 20
            width: flick.width - 40
            spacing: 18

            Repeater {
                model: infoWindow.sections

                Column {
                    id: sectionColumn
                    required property var modelData
                    width: column.width
                    spacing: 6
                    visible: modelData.rows.length > 0

                    Text {
                        leftPadding: 10
                        text: sectionColumn.modelData.title
                        font.pixelSize: Theme.captionFontSize
                        font.weight: Font.DemiBold
                        color: Theme.secondaryText
                    }

                    Rectangle {
                        width: parent.width
                        height: rows.implicitHeight
                        radius: 10
                        color: Theme.island
                        border.color: Theme.islandEdge
                        border.width: 0.5

                        Column {
                            id: rows
                            width: parent.width

                            Repeater {
                                model: sectionColumn.modelData.rows

                                Item {
                                    id: row
                                    required property var modelData
                                    required property int index
                                    width: rows.width
                                    height: Math.max(label.implicitHeight, value.implicitHeight) + 18

                                    Rectangle {
                                        visible: row.index > 0
                                        x: 12
                                        width: parent.width - 24
                                        height: 0.5
                                        color: Theme.separator
                                    }
                                    Text {
                                        id: label
                                        x: 12
                                        y: 9
                                        width: 110
                                        text: row.modelData.label
                                        font.pixelSize: Theme.smallFontSize
                                        color: Theme.text
                                    }
                                    TextEdit {
                                        id: value
                                        x: label.x + label.width + 8
                                        y: 9
                                        width: row.width - x - 12
                                        text: row.modelData.value
                                        readOnly: true
                                        selectByMouse: true
                                        wrapMode: TextEdit.Wrap
                                        horizontalAlignment: TextEdit.AlignRight
                                        font.pixelSize: Theme.smallFontSize
                                        color: Theme.secondaryText
                                        selectionColor: Theme.selection
                                        selectedTextColor: Theme.text
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
