// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes
import Postilla

// Minimise, maximise and close, drawn by the app at the end of the tab bar on Windows
// and Linux, in the style of each: Windows 11's flat caption buttons, or GNOME's round
// ones. The WindowFrame tells the system where they are.
Row {
    id: buttons

    required property WindowFrame frame
    /// "windows" or "linux".
    property string style: Platform.windowButtons

    readonly property Window window: Window.window
    readonly property bool maximized: window && window.visibility === Window.Maximized
    readonly property bool windowActive: window ? window.active : true
    /// Where the glyphs are centred, from the top: the middle of the tab contents.
    property real centreY: height / 2

    spacing: style === "linux" ? 10 : 0
    rightPadding: style === "linux" ? 10 : 0

    WindowButton {
        objectName: "minimizeButton"
        kind: WindowFrame.Minimize
        tip: qsTr("Minimise")
        onClicked: buttons.window.showMinimized()
    }
    WindowButton {
        objectName: "maximizeButton"
        kind: WindowFrame.Maximize
        tip: buttons.maximized ? qsTr("Restore Down") : qsTr("Maximise")
        onClicked: buttons.maximized ? buttons.window.showNormal() : buttons.window.showMaximized()
    }
    WindowButton {
        objectName: "closeButton"
        kind: WindowFrame.Close
        tip: qsTr("Close")
        onClicked: buttons.window.close()
    }

    component WindowButton: AbstractButton {
        id: button

        required property int kind
        property string tip: ""
        readonly property bool windows: buttons.style !== "linux"
        readonly property bool closing: kind === WindowFrame.Close

        width: windows ? 46 : 24
        height: windows ? buttons.height : 24
        y: windows ? 0 : buttons.centreY - height / 2
        hoverEnabled: true
        focusPolicy: Qt.NoFocus

        // Windows shows its own tooltips over the caption buttons.
        ToolTip.visible: !windows && tip !== "" && hovered && !pressed
        ToolTip.delay: 800
        ToolTip.text: tip

        Component.onCompleted: buttons.frame.setButton(kind, button)

        readonly property color glyphColour: windows && closing && (hovered || pressed) ? "white"
            : buttons.windowActive || hovered ? Theme.text : Theme.secondaryText

        background: Rectangle {
            radius: button.windows ? 0 : width / 2
            color: {
                if (button.windows) {
                    if (button.closing)
                        return button.pressed ? Qt.rgba(0.77, 0.17, 0.11, 0.9)
                             : button.hovered ? "#c42b1c" : "transparent"
                    return button.pressed ? Qt.alpha(Theme.text, 0.04)
                         : button.hovered ? Qt.alpha(Theme.text, 0.07) : "transparent"
                }
                return Qt.alpha(Theme.text, button.pressed ? 0.24 : button.hovered ? 0.15 : 0.08)
            }
        }

        contentItem: Item {
            Shape {
                // A 10-point glyph centred on the tab contents, on whole pixels for
                // crisp 1-point strokes.
                x: Math.round((button.width - 10) / 2)
                y: Math.round((button.windows ? buttons.centreY : button.height / 2) - 5)
                width: 10
                height: 10
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                    strokeColor: button.glyphColour
                    strokeWidth: button.windows ? 1 : 1.5
                    fillColor: "transparent"
                    capStyle: ShapePath.FlatCap
                    joinStyle: ShapePath.MiterJoin
                    PathSvg {
                        path: {
                            switch (button.kind) {
                            case WindowFrame.Minimize:
                                return button.windows ? "M 0 5.5 L 10 5.5" : "M 1.5 7.5 L 8.5 7.5"
                            case WindowFrame.Maximize:
                                if (buttons.maximized)
                                    return button.windows
                                        ? "M 0.5 2.5 L 7.5 2.5 L 7.5 9.5 L 0.5 9.5 Z M 2.5 2.5 L 2.5 0.5 L 9.5 0.5 L 9.5 7.5 L 7.5 7.5"
                                        : "M 1.5 3.5 L 6.5 3.5 L 6.5 8.5 L 1.5 8.5 Z M 3.5 3.5 L 3.5 1.5 L 8.5 1.5 L 8.5 6.5 L 6.5 6.5"
                                return button.windows ? "M 0.5 0.5 L 9.5 0.5 L 9.5 9.5 L 0.5 9.5 Z"
                                                      : "M 1.5 1.5 L 8.5 1.5 L 8.5 8.5 L 1.5 8.5 Z"
                            default:
                                return button.windows ? "M 0 0 L 10 10 M 10 0 L 0 10"
                                                      : "M 1.5 1.5 L 8.5 8.5 M 8.5 1.5 L 1.5 8.5"
                            }
                        }
                    }
                }
            }
        }
    }
}
