// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// A row of the colours stamps and signatures come in (as StampLibrary names them), then a
// well for any other ("#rrggbb").
Row {
    id: choice

    property var colors: ["black", "navy", "blue"]
    property string current: colors[0]

    spacing: 6

    Repeater {
        model: choice.colors
        AbstractButton {
            id: swatch
            required property string modelData
            width: 24
            height: 24
            hoverEnabled: true
            focusPolicy: Qt.NoFocus
            ToolTip.visible: hovered
            ToolTip.delay: 600
            ToolTip.text: ({ black: qsTr("Black"), navy: qsTr("Navy"), blue: qsTr("Blue"),
                             red: qsTr("Red"), green: qsTr("Green") })[modelData]
            contentItem: Item {
                Rectangle {
                    anchors.centerIn: parent
                    width: swatch.hovered ? 19 : 17
                    height: width
                    radius: width / 2
                    color: choice.colorOf(swatch.modelData)
                    border.color: choice.current === swatch.modelData ? Theme.text : Qt.rgba(0, 0, 0, 0.15)
                    border.width: choice.current === swatch.modelData ? 2 : 0.5
                }
            }
            background: null
            onClicked: choice.current = modelData
        }
    }
    ColorWell {
        objectName: "customStampColour"
        anchors.verticalCenter: parent.verticalCenter
        isSelected: choice.current.startsWith("#")
        selectedColor: choice.colorOf(choice.current)
        onChosen: color => choice.current = choice.hexOf(color)
    }

    /// "#rrggbb" for a colour.
    function hexOf(color) {
        const part = v => ("0" + Math.round(v * 255).toString(16)).slice(-2)
        return "#" + part(color.r) + part(color.g) + part(color.b)
    }

    /// As StampLibrary draws them.
    function colorOf(name) {
        if (name.startsWith("#"))
            return Qt.color(name)
        switch (name) {
        case "red": return Qt.rgba(0.80, 0.12, 0.12, 1)
        case "green": return Qt.rgba(0.10, 0.55, 0.22, 1)
        case "blue": return Qt.rgba(0.12, 0.30, 0.75, 1)
        case "navy": return Qt.rgba(0.07, 0.13, 0.42, 1)
        }
        return Qt.rgba(0.08, 0.08, 0.08, 1)
    }
}
