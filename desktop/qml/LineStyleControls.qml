// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes
import Postilla

// A line's thickness (presets or any value), dashes and opacity, and an open Line's
// arrows: for a drawing, a Line or an area's outline. The format bar shows one section
// at a time, each in its own button's panel. Shows the values given; reports choices
// through the signals (a slider when it's let go, so a drag is one change).
Column {
    id: controls

    property real lineWidth: 1
    /// "solid", "dashed" or "dotted".
    property string dash: "solid"
    property real annotationOpacity: 1
    /// "none", "end", "start" or "both"; empty: no arrows to choose (a drawing, an area, a
    /// closed Line). Only a solid line has them: the row shows while the style is solid.
    property string arrows: ""
    readonly property bool showsArrows: arrows !== "" && dash === "solid"
    /// Which of "width", "dash", "arrows" and "opacity" to show; with one, no captions.
    property var sections: ["width", "dash", "arrows", "opacity"]
    readonly property bool captioned: sections.length > 1
    function shows(section) { return sections.indexOf(section) >= 0 }

    signal widthChosen(real width)
    signal dashChosen(string dash)
    signal opacityChosen(real opacity)
    signal arrowsChosen(string arrows)

    readonly property var widthPresets: [1, 2, 4, 8]
    readonly property real minimumWidth: 0.25
    readonly property real maximumWidth: 50

    spacing: 8

    function formatWidth(width) {
        return Number(width.toFixed(2)).toString()
    }

    Caption { text: qsTr("THICKNESS"); visible: controls.captioned && controls.shows("width") }
    Row {
        visible: controls.shows("width")
        spacing: 4
        Repeater {
            model: controls.widthPresets
            ChromeButton {
                required property real modelData
                objectName: "width-" + modelData
                active: Math.abs(controls.lineWidth - modelData) < 0.01
                tip: qsTr("%1 pt").arg(modelData)
                contentItem: Item {
                    implicitWidth: 24
                    implicitHeight: 24
                    Rectangle {
                        anchors.centerIn: parent
                        width: 3 + modelData
                        height: width
                        radius: width / 2
                        color: Theme.text
                    }
                }
                onClicked: controls.widthChosen(modelData)
            }
        }
        Item { width: 4; height: 1 }
        // Any other width.
        TextField {
            id: widthField
            objectName: "customWidth"
            width: 46
            height: 24
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            rightPadding: 20
            leftPadding: 4
            topPadding: 0
            bottomPadding: 0
            font.pixelSize: Theme.smallFontSize
            font.features: { "tnum": 1 }
            color: Theme.text
            selectByMouse: true
            validator: DoubleValidator {
                bottom: controls.minimumWidth
                top: controls.maximumWidth
                decimals: 2
                notation: DoubleValidator.StandardNotation
                locale: "C"
            }
            text: controls.formatWidth(controls.lineWidth)
            ToolTip.visible: hovered && !activeFocus
            ToolTip.delay: 600
            ToolTip.text: qsTr("Any thickness from %1 to %2 pt").arg(controls.minimumWidth).arg(controls.maximumWidth)
            background: Rectangle {
                radius: 4
                color: Theme.field
                border.color: widthField.activeFocus ? Theme.accent : Theme.separator
            }
            Text {
                anchors.right: parent.right
                anchors.rightMargin: 5
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("pt")
                font.pixelSize: Theme.captionFontSize
                color: Theme.secondaryText
            }
            function commit() {
                const width = parseFloat(text.replace(",", "."))
                if (!isNaN(width) && width >= controls.minimumWidth && width <= controls.maximumWidth
                        && Math.abs(width - controls.lineWidth) >= 0.01)
                    controls.widthChosen(width)
                text = Qt.binding(() => controls.formatWidth(controls.lineWidth))
            }
            onAccepted: { commit(); focus = false }
            onEditingFinished: commit()
        }
    }

    Caption { text: qsTr("STYLE"); visible: controls.captioned && controls.shows("dash") }
    Row {
        visible: controls.shows("dash")
        spacing: 4
        Repeater {
            model: [{ name: "solid", title: qsTr("Solid") }, { name: "dashed", title: qsTr("Dashed") },
                    { name: "dotted", title: qsTr("Dotted") }]
            ChromeButton {
                required property var modelData
                objectName: "dash-" + modelData.name
                active: controls.dash === modelData.name
                tip: modelData.title
                // The pattern drawn at 2 pt, as the line gets it (in units of the width).
                contentItem: Shape {
                    implicitWidth: 34
                    implicitHeight: 20
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        strokeColor: Theme.text
                        strokeWidth: 2
                        fillColor: "transparent"
                        capStyle: ShapePath.FlatCap
                        strokeStyle: modelData.name === "solid" ? ShapePath.SolidLine : ShapePath.DashLine
                        dashPattern: modelData.name === "dashed" ? [3, 3] : [1, 2]
                        startX: 3
                        startY: 10
                        PathLine { x: 31; y: 10 }
                    }
                }
                onClicked: controls.dashChosen(modelData.name)
            }
        }
    }

    Caption { text: qsTr("ARROWS"); visible: controls.captioned && controls.shows("arrows") && controls.showsArrows }
    Row {
        visible: controls.shows("arrows") && controls.showsArrows
        spacing: 4
        Repeater {
            model: [{ name: "none", title: qsTr("No Arrows") }, { name: "end", title: qsTr("Arrow at the End") },
                    { name: "start", title: qsTr("Arrow at the Start") }, { name: "both", title: qsTr("Arrows at Both Ends") }]
            ChromeButton {
                required property var modelData
                readonly property bool atStart: modelData.name === "start" || modelData.name === "both"
                readonly property bool atEnd: modelData.name === "end" || modelData.name === "both"
                objectName: "arrows-" + modelData.name
                active: controls.arrows === modelData.name
                tip: modelData.title
                contentItem: Shape {
                    implicitWidth: 34
                    implicitHeight: 20
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        strokeColor: Theme.text
                        strokeWidth: 2
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathPolyline { path: [Qt.point(4, 10), Qt.point(30, 10)] }
                    }
                    ShapePath {
                        strokeColor: atStart ? Theme.text : "transparent"
                        strokeWidth: 2
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathPolyline { path: [Qt.point(9, 6), Qt.point(4, 10), Qt.point(9, 14)] }
                    }
                    ShapePath {
                        strokeColor: atEnd ? Theme.text : "transparent"
                        strokeWidth: 2
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathPolyline { path: [Qt.point(25, 6), Qt.point(30, 10), Qt.point(25, 14)] }
                    }
                }
                onClicked: controls.arrowsChosen(modelData.name)
            }
        }
    }

    Caption { text: qsTr("OPACITY"); visible: controls.captioned && controls.shows("opacity") }
    PercentSlider {
        visible: controls.shows("opacity")
        objectName: "opacity"
        value: controls.annotationOpacity
        onChosen: value => controls.opacityChosen(value)
    }
}
