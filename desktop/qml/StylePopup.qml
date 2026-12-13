// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// A tool's colour: a preset dot or any other colour. Marks and notes have no line style,
// so their opacity is part of the colour (the other tools set it with their line style).
Popup {
    id: popup

    property string tool
    property string title
    readonly property var style: AppSettings.toolStylesJson, AppSettings.toolStyle(tool)
    readonly property bool allowsOpacity: tool !== "ink" && tool !== "area" && tool !== "text"
    readonly property var presets: Theme.colorsFor(tool)
    readonly property bool isPreset: (!allowsOpacity || style.opacity >= 0.999)
        && presets.some(c => String(c.color).toLowerCase() === String(style.color).toLowerCase())

    padding: 14
    background: Rectangle {
        radius: 10
        color: Theme.island
        border.color: Theme.islandEdge
        border.width: 0.5
    }

    contentItem: Column {
        spacing: 12

        Text {
            text: qsTr("%1 COLOUR").arg(popup.title.toUpperCase())
            font.pixelSize: Theme.captionFontSize
            font.weight: Font.DemiBold
            color: Theme.secondaryText
        }
        Row {
            spacing: 10
            Repeater {
                model: popup.presets
                AbstractButton {
                    required property var modelData
                    width: 24
                    height: 24
                    hoverEnabled: true
                    ToolTip.visible: hovered
                    ToolTip.delay: 600
                    ToolTip.text: modelData.title
                    contentItem: Item {
                        Rectangle {
                            anchors.centerIn: parent
                            width: 18
                            height: 18
                            radius: 9
                            color: modelData.color
                            border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.15)
                            border.width: 0.5
                        }
                        Rectangle {
                            anchors.centerIn: parent
                            width: 24
                            height: 24
                            radius: 12
                            color: "transparent"
                            border.color: Theme.accent
                            border.width: 2
                            visible: popup.isPreset
                                     && String(popup.style.color).toLowerCase() === String(modelData.color).toLowerCase()
                        }
                    }
                    background: null
                    onClicked: AppSettings.setToolStyle(popup.tool, popup.allowsOpacity
                        ? { color: modelData.color, opacity: 1 } : popup.unlinkedFill({ color: modelData.color }))
                }
            }
            ColorWell {
                objectName: "customColour"
                size: 18
                allowsOpacity: popup.allowsOpacity
                isSelected: !popup.isPreset
                selectedColor: {
                    const c = Qt.color(popup.style.color)
                    return Qt.rgba(c.r, c.g, c.b, popup.allowsOpacity ? popup.style.opacity : 1)
                }
                onChosen: color => AppSettings.setToolStyle(popup.tool, popup.allowsOpacity
                    ? { color: Qt.rgba(color.r, color.g, color.b, 1).toString(), opacity: color.a }
                    : popup.unlinkedFill({ color: Qt.rgba(color.r, color.g, color.b, 1).toString() }))
            }
        }
    }

    /// An area without an outline: the colour is its fill's too.
    function unlinkedFill(changes) {
        if (tool === "area" && style.outline === false)
            changes.fillColor = ""
        return changes
    }
}
