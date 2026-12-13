// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Shapes
import Postilla

// A dot-sized button for colours outside the presets: it opens the system colour dialog.
// With `allowsOpacity`, the colour can be see-through (marks and notes have no other
// opacity setting). As CustomColorWell in the Apple app.
AbstractButton {
    id: well

    property color selectedColor: "transparent"
    /// Whether the selected colour is this one (not a preset): ringed, shown inside.
    property bool isSelected: false
    property bool allowsOpacity: false
    property real size: 18

    signal chosen(color color)

    implicitWidth: size + 6
    implicitHeight: size + 6
    hoverEnabled: true
    focusPolicy: Qt.NoFocus
    ToolTip.visible: hovered && !dialog.visible
    ToolTip.delay: 600
    ToolTip.text: qsTr("Other colour…")

    contentItem: Item {
        // A rainbow, with the picked colour inside it.
        Shape {
            anchors.centerIn: parent
            width: well.size
            height: well.size
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: Qt.rgba(0, 0, 0, 0.15)
                strokeWidth: 0.5
                fillGradient: ConicalGradient {
                    centerX: well.size / 2
                    centerY: well.size / 2
                    GradientStop { position: 0; color: "red" }
                    GradientStop { position: 0.17; color: "magenta" }
                    GradientStop { position: 0.33; color: "blue" }
                    GradientStop { position: 0.5; color: "cyan" }
                    GradientStop { position: 0.67; color: "lime" }
                    GradientStop { position: 0.83; color: "yellow" }
                    GradientStop { position: 1; color: "red" }
                }
                PathAngleArc {
                    centerX: well.size / 2
                    centerY: well.size / 2
                    radiusX: well.size / 2
                    radiusY: well.size / 2
                    startAngle: 0
                    sweepAngle: 360
                }
            }
        }
        Rectangle {
            visible: well.isSelected
            anchors.centerIn: parent
            width: well.size * 0.56
            height: width
            radius: width / 2
            color: "white"
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                color: well.selectedColor
            }
        }
        Rectangle {
            visible: well.isSelected
            anchors.centerIn: parent
            width: well.size + 6
            height: width
            radius: width / 2
            color: "transparent"
            border.color: Theme.accent
            border.width: 2
        }
    }
    background: null

    onClicked: {
        dialog.selectedColor = well.isSelected ? well.selectedColor : "white"
        dialog.open()
    }

    ColorDialog {
        id: dialog
        title: qsTr("Colour")
        options: well.allowsOpacity ? ColorDialog.ShowAlphaChannel : 0
        onAccepted: well.chosen(selectedColor)
    }
}
