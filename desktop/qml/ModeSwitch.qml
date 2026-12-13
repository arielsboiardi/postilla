// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
// After Controls: the app's Menu, not the Basic style's.
import Postilla

// Annotate and Fill & Sign as tabs. Clicking one opens its tools in a row under the tabs;
// clicking the open one closes it again, back to reading. A pill slides between the tabs.
Item {
    id: modeSwitch

    required property Item pane // a DocumentPane, which contains this: Qt 6.10 refuses the cycle
    readonly property bool open: pane.mode !== "view"
    readonly property Item tools: pane.mode === "sign" ? signTools : annotateTools

    implicitWidth: Math.max(tabs.implicitWidth, open ? tools.implicitWidth : 0)
    implicitHeight: tabs.height + (open ? 2 + 32 : 0)
    // The tools are cut off while the island grows or shrinks around them.
    clip: true

    Item {
        id: tabs
        anchors.horizontalCenter: parent.horizontalCenter
        implicitWidth: tabRow.implicitWidth
        width: implicitWidth
        height: 32

        Rectangle {
            id: pill
            readonly property Item target: modeSwitch.pane.mode === "sign" ? signTab
                                         : modeSwitch.pane.mode === "annotate" ? annotateTab : null
            visible: target !== null
            x: target ? target.x : 0
            width: target ? target.width : 0
            height: parent.height
            radius: 8
            color: Theme.hover
            Behavior on x { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        }

        Row {
            id: tabRow
            height: parent.height
            spacing: 2
            Tab { id: annotateTab; mode: "annotate"; title: qsTr("Annotate"); iconName: "highlighter"
                  tip: Shortcuts.tip(qsTr("Annotate: highlight, mark up and draw"), Shortcuts.annotate) }
            Tab { id: signTab; mode: "sign"; title: qsTr("Fill & Sign"); iconName: "signature"
                  tip: qsTr("Fill & Sign: fill in forms, sign and stamp") }
        }
    }

    Row {
        id: annotateTools
        y: tabs.height + 2
        anchors.horizontalCenter: parent.horizontalCenter
        height: 32
        topPadding: 2
        spacing: 3
        visible: modeSwitch.pane.mode === "annotate"

                Repeater {
                    model: modeSwitch.pane.annotateTools
                    Loader {
                        id: toolLoader
                        required property var modelData
                        required property int index
                        // The Pen has a choice of stroke: freehand, or a Line through points; the
                        // Area tool, of an outline or a filled area; Underline, of a straight or
                        // squiggly line; Proofreading, of striking out, replacing or inserting text.
                        sourceComponent: modelData.id === "ink" ? penButton
                                       : modelData.id === "area" ? areaButton
                                       : modelData.id === "underline" ? underlineButton
                                       : modelData.id === "strikeOut" ? textEditButton : toolButton

                        Component {
                            id: toolButton
                            ChromeButton {
                                iconName: toolLoader.modelData.icon
                                active: modeSwitch.pane.tool === toolLoader.modelData.id
                                tip: Shortcuts.tip(toolLoader.modelData.title, Shortcuts.tool(toolLoader.index + 1))
                                onClicked: modeSwitch.pane.selectTool(toolLoader.modelData.id)
                            }
                        }
                        Component {
                            id: areaButton
                            // The Area tool, showing whether it draws an outline, a fill or both
                            // (set in the format bar).
                            ChromeButton {
                                id: areaTool
                                objectName: "areaButton"
                                readonly property var style: AppSettings.toolStylesJson, AppSettings.toolStyle("area")
                                readonly property bool fills: !!style.fill
                                readonly property bool outlines: style.outline !== false || !fills
                                iconName: !fills ? toolLoader.modelData.icon
                                        : outlines ? "square-dashed-filled" : "square-filled"
                                active: modeSwitch.pane.tool === "area"
                                tip: Shortcuts.tip(fills ? qsTr("Area: drag to mark and fill an area")
                                                         : qsTr("Area: drag to outline an area"),
                                                   Shortcuts.tool(toolLoader.index + 1))
                                onClicked: modeSwitch.pane.selectTool("area")
                            }
                        }
                        Component {
                            id: underlineButton
                            // Straight or squiggly: picked in the format bar below.
                            ChromeButton {
                                objectName: "underlineButton"
                                readonly property var current: AppSettings.underlineStyles.find(
                                    s => s.id === AppSettings.underlineStyle) || AppSettings.underlineStyles[0]
                                iconName: current.icon
                                active: modeSwitch.pane.tool === "underline"
                                tip: Shortcuts.tip(current.title, Shortcuts.tool(toolLoader.index + 1))
                                onClicked: modeSwitch.pane.selectTool("underline")
                            }
                        }
                        Component {
                            id: textEditButton
                            // Strike out, replace or insert: picked in the format bar below.
                            ChromeButton {
                                objectName: "textEditButton"
                                readonly property var current: AppSettings.textEdits.find(
                                    e => e.id === AppSettings.textEdit) || AppSettings.textEdits[0]
                                iconName: current.icon
                                active: modeSwitch.pane.tool === "strikeOut"
                                tip: Shortcuts.tip(current.title + ": " + current.help, Shortcuts.tool(toolLoader.index + 1))
                                onClicked: modeSwitch.pane.selectTool("strikeOut")
                            }
                        }
                        Component {
                            id: penButton
                            SplitButton {
                                objectName: "penButton"
                                readonly property bool lines: AppSettings.penStroke === "line"
                                iconName: lines ? "spline" : toolLoader.modelData.icon
                                active: modeSwitch.pane.tool === "ink"
                                tip: Shortcuts.tip(lines ? qsTr("Pen: click to place points; double-click or press Return to finish. Drag a point to move it")
                                                         : qsTr("Pen: drag to draw"),
                                                   Shortcuts.tool(toolLoader.index + 1))
                                onClicked: modeSwitch.pane.selectTool("ink")

                                MenuItem {
                                    text: qsTr("Freehand")
                                    checkable: true
                                    checked: AppSettings.penStroke === "freehand"
                                    onTriggered: {
                                        AppSettings.penStroke = "freehand"
                                        if (modeSwitch.pane.tool !== "ink")
                                            modeSwitch.pane.selectTool("ink")
                                    }
                                }
                                MenuItem {
                                    text: qsTr("Line")
                                    checkable: true
                                    checked: AppSettings.penStroke === "line"
                                    onTriggered: {
                                        AppSettings.penStroke = "line"
                                        if (modeSwitch.pane.tool !== "ink")
                                            modeSwitch.pane.selectTool("ink")
                                    }
                                }
                            }
                        }
                    }
                }

                ChromeButton {
                    id: colourButton
                    // Insert Text has its own style; with no tool, the highlighter's.
                    readonly property string styleTool: modeSwitch.pane.tool === "strikeOut" && AppSettings.textEdit === "insert"
                        ? "insertText"
                        : modeSwitch.pane.isAnnotateTool(modeSwitch.pane.tool) ? modeSwitch.pane.tool : "highlight"
                    // Re-read when the stored styles change.
                    readonly property var style: AppSettings.toolStylesJson, AppSettings.toolStyle(styleTool)
                    tip: qsTr("Colour")
                    contentItem: Item {
                        implicitWidth: 16
                        implicitHeight: 16
                        Rectangle {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            radius: 7
                            // With its opacity, for marks and notes (part of their colour).
                            color: {
                                const c = Qt.color(colourButton.style.color)
                                return colourButton.styleTool === "ink" || colourButton.styleTool === "area"
                                       || colourButton.styleTool === "text"
                                    ? c : Qt.rgba(c.r, c.g, c.b, colourButton.style.opacity)
                            }
                            border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.2)
                            border.width: 0.5
                        }
                    }
                    onClicked: stylePopup.open()

                    StylePopup {
                        id: stylePopup
                        y: colourButton.height + 10
                        x: (colourButton.width - width) / 2
                        tool: colourButton.styleTool
                        title: modeSwitch.pane.toolTitle(colourButton.styleTool)
                    }
                }
    }

    Row {
        id: signTools
        y: tabs.height + 2
        anchors.horizontalCenter: parent.horizontalCenter
        height: 32
        topPadding: 2
        spacing: 3
        visible: modeSwitch.pane.mode === "sign"

                Repeater {
                    model: modeSwitch.pane.signTools
                    Loader {
                        id: signLoader
                        required property var modelData
                        required property int index
                        readonly property string kind: modelData.id
                        readonly property string help: ({
                            formText: qsTr("Text: click to type, or drag to set the width"),
                            signature: qsTr("Signature: click or drag to sign"),
                            date: qsTr("Date: click to write today's date"),
                            check: qsTr("Checkmark: click to tick a box"),
                            cross: qsTr("Cross: click to cross a box"),
                            stamp: qsTr("Stamp: click or drag to stamp"),
                            image: qsTr("Image: click or drag to place a picture")
                        })[kind]
                        readonly property var shortcut: modelData.shortcut ? Shortcuts.tool(modelData.shortcut) : undefined
                        // Signature, Stamp and Image: the ▾ picks what they place, or makes a new
                        // one. Date: the ▾ picks how it's written.
                        sourceComponent: kind === "signature" || kind === "stamp" || kind === "image" ? stampButton
                                       : kind === "date" ? dateButton : plainButton

                        Component {
                            id: plainButton
                            ChromeButton {
                                objectName: signLoader.kind + "Button"
                                iconName: signLoader.modelData.icon
                                active: modeSwitch.pane.tool === signLoader.kind
                                tip: Shortcuts.tip(signLoader.help, signLoader.shortcut)
                                onClicked: modeSwitch.pane.selectTool(signLoader.kind)
                            }
                        }
                        Component {
                            id: dateButton
                            SplitButton {
                                objectName: "dateButton"
                                iconName: signLoader.modelData.icon
                                active: modeSwitch.pane.tool === "date"
                                tip: signLoader.help
                                onClicked: modeSwitch.pane.selectTool("date")

                                Repeater {
                                    model: AppSettings.dateStyles
                                    MenuItem {
                                        required property var modelData
                                        text: AppSettings.dateString(modelData.id)
                                        checkable: true
                                        checked: AppSettings.dateStyle === modelData.id
                                        onTriggered: {
                                            AppSettings.dateStyle = modelData.id
                                            if (modeSwitch.pane.tool !== "date")
                                                modeSwitch.pane.selectTool("date")
                                        }
                                    }
                                }
                            }
                        }
                        Component {
                            id: stampButton
                            SplitButton {
                                id: stampTool
                                readonly property string kind: signLoader.kind
                                objectName: kind + "Button"
                                iconName: signLoader.modelData.icon
                                active: modeSwitch.pane.tool === kind
                                tip: Shortcuts.tip(signLoader.help, signLoader.shortcut)
                                externalMenu: stampMenu
                                onClicked: modeSwitch.pane.selectTool(kind)

                                StampMenu {
                                    id: stampMenu
                                    kind: stampTool.kind
                                    current: stampTool.kind === "signature" ? modeSwitch.pane.view.signatureChoice
                                           : stampTool.kind === "image" ? modeSwitch.pane.view.imageChoice
                                           : AppSettings.activeStamp
                                    onChosen: choice => {
                                        if (stampTool.kind === "signature")
                                            AppSettings.activeSignature = choice
                                        else if (stampTool.kind === "image")
                                            AppSettings.activeImage = choice
                                        else
                                            AppSettings.activeStamp = choice
                                        if (modeSwitch.pane.tool !== stampTool.kind)
                                            modeSwitch.pane.selectTool(stampTool.kind)
                                    }
                                    onCreate: what => {
                                        if (modeSwitch.pane.tool !== stampTool.kind)
                                            modeSwitch.pane.selectTool(stampTool.kind)
                                        modeSwitch.pane.view.createStamp(what)
                                    }
                                }
                            }
                        }
                    }
                }

                // Text and Date: their text's colour and font (the Text tool's style).
                ChromeButton {
                    id: signColourButton
                    objectName: "signColourButton"
                    visible: modeSwitch.pane.tool === "formText" || modeSwitch.pane.tool === "date"
                    readonly property var style: AppSettings.toolStylesJson, AppSettings.toolStyle("text")
                    tip: qsTr("Colour")
                    contentItem: Item {
                        implicitWidth: 16
                        implicitHeight: 16
                        Rectangle {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            radius: 7
                            color: signColourButton.style.color
                            border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.2)
                            border.width: 0.5
                        }
                    }
                    onClicked: signStylePopup.open()

                    StylePopup {
                        id: signStylePopup
                        y: signColourButton.height + 10
                        x: (signColourButton.width - width) / 2
                        tool: "text"
                        title: qsTr("Text")
                    }
                }
    }

    component Tab: AbstractButton {
        id: tab

        property string mode
        property string title
        property string iconName
        property string tip
        readonly property bool selected: modeSwitch.pane.mode === mode

        height: parent.height
        leftPadding: 12
        rightPadding: 12
        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        ToolTip.visible: tip !== "" && hovered && !pressed
        ToolTip.delay: 600
        ToolTip.text: tip
        contentItem: Row {
            spacing: 7
            opacity: tab.pressed ? 0.6 : 1
            readonly property color colour: tab.selected || tab.hovered ? Theme.text : Theme.secondaryText
            Icon {
                anchors.verticalCenter: parent.verticalCenter
                name: tab.iconName
                size: 15
                color: parent.colour
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: tab.title
                font.pixelSize: Theme.smallFontSize
                font.weight: tab.selected ? Font.DemiBold : Font.Normal
                color: parent.colour
            }
        }
        background: null
        onClicked: modeSwitch.pane.setMode(selected ? "view" : mode)
    }
}
