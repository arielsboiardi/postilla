// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes
import Postilla

// The format bar: under the toolbar, the settings of a line, an area or a text box beyond
// its colour (which is the toolbar's dot, or the colours in a selected annotation's bar),
// for the selected one (or the text box being typed in) or for the active tool when
// nothing is selected. A change to a selected
// annotation also becomes its tool's style, for the next one. The Underline and
// Proofreading tools show how they mark text (Squiggly, Replace Text...). Simpler tools
// need none: their colour is all. As FormatBar in the Apple app.
Island {
    id: bar

    required property Item pane // a DocumentPane, which contains this: Qt 6.10 refuses the cycle
    readonly property DocumentView view: pane.view

    /// The text box being typed in, or the selected annotation, if any.
    readonly property var item: view.textEdit ? view.textEditItem : view.selectedAnnotation ? view.selectedItem : null
    /// "ink", "area" or "text": what the bar shows settings for; "underline" or
    /// "strikeOut" for those tools' ways of working (with nothing selected); "" for none.
    readonly property string kind: item ? (item.kind === "ink" || item.kind === "area" || item.kind === "text" ? item.kind : "")
                                        : pane.mode === "annotate" && ["ink", "area", "text", "underline", "strikeOut"].includes(pane.tool)
                                          ? pane.tool : ""
    /// The ways the tool works, for the Underline and Proofreading tools; null otherwise.
    readonly property var modes: kind === "underline" ? AppSettings.underlineStyles
                                 : kind === "strikeOut" ? AppSettings.textEdits : null
    readonly property string mode: kind === "underline" ? AppSettings.underlineStyle
                                   : kind === "strikeOut" ? AppSettings.textEdit : ""
    readonly property bool shown: kind !== ""
    /// The tool's style (re-read when the stored styles change).
    readonly property var style: AppSettings.toolStylesJson, AppSettings.toolStyle(kind || "ink")

    readonly property string title: view.textEdit ? qsTr("Text Box")
        : item ? qsTr("Selected %1").arg(view.displayName(item))
        : kind === "ink" && AppSettings.penStroke === "line" ? qsTr("Line")
        : pane.toolTitle(kind)

    // What's shown: the selected annotation's, or the tool's.
    readonly property real lineWidth: item ? (item.lineWidth > 0 ? item.lineWidth : style.width) : style.width
    readonly property string dash: (item && item.lineWidth > 0 ? item.dash : style.dash) || "solid"
    readonly property real lineOpacity: item ? item.opacity : style.opacity
    /// An open Line's arrows, while it's solid; "" when it can't have them.
    readonly property string arrows: {
        if (kind !== "ink" || dash !== "solid")
            return ""
        if (item)
            return view.isLine(item) && !item.lineClosed ? (item.arrows || "none") : ""
        return AppSettings.penStroke === "line" ? (style.arrows || "none") : ""
    }
    readonly property bool outlined: item ? item.lineWidth > 0 : style.outline !== false
    readonly property bool filled: item ? !!item.filled : !!style.fill
    readonly property real fillOpacity: item && item.filled ? item.fillOpacity
                                       : (style.fillOpacity !== undefined ? style.fillOpacity : 0.5)
    readonly property color mainColour: item ? Qt.rgba(item.color.r, item.color.g, item.color.b, 1) : style.color
    /// The fill's own colour; "": the outline's, changing with it.
    readonly property string fillColour: item ? (item.fillColor ? String(item.fillColor) : "") : (style.fillColor || "")

    height: 38
    padding: 10
    radius: 11

    /// Changes the tool's style and the selected annotation, if there is one: `toolChanges`
    /// for the tool, `annotationChange(s)` ({ page, id }) for the annotation.
    function apply(toolChanges, annotationChange) {
        const tool = kind
        const next = Object.assign({}, AppSettings.toolStyle(tool), toolChanges)
        // An area keeps an outline or a fill.
        if (tool !== "area" || next.outline !== false || next.fill)
            AppSettings.setToolStyle(tool, toolChanges)
        const s = view.selectedAnnotation
        if (s && item)
            annotationChange(s)
    }

    function setOutline(outlined) {
        const tool = AppSettings.toolStyle("area")
        apply({ outline: outlined }, s => {
            if (!outlined)
                return view.document.setAnnotationLineWidth(s.page, s.id, 0)
            view.document.beginChanges(qsTr("Add Outline"))
            view.document.setAnnotationLineWidth(s.page, s.id, tool.width)
            view.document.setAnnotationDash(s.page, s.id, tool.dash || "solid")
            view.document.endChanges()
        })
    }

    // ---- Text ------------------------------------------------------------------------
    /// The text's style: the box's (see PdfDocument.textStyleMap), or the text tool's.
    readonly property var textStyle: item && item.kind === "text" ? item.textStyle
                                     : (AppSettings.toolStylesJson, view.toolTextStyle())
    readonly property var textSizes: [8, 10, 12, 14, 18, 24, 36, 48, 72]

    /// Changes the text's style: the text tool's, and the box's (being typed in, or
    /// selected). Changing the family, bold or italic of a box in a font of its own puts
    /// it in the standard font (see TextLayout::fileFontName).
    function applyText(changes) {
        const tool = Object.assign({}, changes)
        if ("background" in tool)
            tool.background = tool.background ? String(tool.background) : ""
        if ("color" in tool)
            tool.color = String(tool.color)
        AppSettings.setToolStyle("text", tool)
        if (view.textEdit) {
            view.setTextEditStyle(changes)
            view.focusTextEdit()
        } else if (item && item.kind === "text" && view.selectedAnnotation) {
            const s = view.selectedAnnotation
            view.document.setTextBoxStyle(s.page, s.id, Object.assign({}, item.textStyle, changes))
        }
    }
    /// One point smaller or bigger, from a whole number of points.
    function stepSize(direction) {
        const size = direction > 0 ? Math.floor(textStyle.size + 1) : Math.ceil(textStyle.size - 1)
        applyText({ size: Math.max(4, Math.min(144, size)) })
    }
    function familyFont(family) {
        return view.document.textMetrics({ family: family }).family
    }

    function setFill(filled) {
        const tool = AppSettings.toolStyle("area")
        apply({ fill: filled }, s => view.document.setAreaFill(s.page, s.id, filled, tool.fillOpacity, tool.fillColor || ""))
    }

    Text {
        anchors.verticalCenter: parent.verticalCenter
        text: bar.title
        font.pixelSize: Theme.smallFontSize
        font.weight: Font.Medium
        color: Theme.secondaryText
        rightPadding: 4
    }
    Divider {}

    // ---- How the Underline or Proofreading tool works -----------------------------
    Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        visible: bar.modes !== null

        Repeater {
            model: bar.modes || []
            ChromeButton {
                required property var modelData
                objectName: "formatMode-" + modelData.id
                iconName: modelData.icon
                text: modelData.title
                fontSize: Theme.smallFontSize
                padding: 6
                active: bar.mode === modelData.id
                tip: modelData.help ? modelData.title + ": " + modelData.help : modelData.title
                onClicked: {
                    if (bar.kind === "underline")
                        AppSettings.underlineStyle = modelData.id
                    else
                        AppSettings.textEdit = modelData.id
                }
            }
        }
    }

    // ---- Line (a drawing, a Line, an area's outline) -------------------------------
    Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        visible: bar.kind === "area"

        ChromeButton {
            objectName: "formatOutline"
            iconName: "square-dashed"
            text: qsTr("Outline")
            fontSize: Theme.smallFontSize
            padding: 6
            active: bar.outlined
            tip: bar.outlined ? qsTr("Outline: on") : qsTr("Outline: off")
            onClicked: if (!bar.outlined || bar.filled) bar.setOutline(!bar.outlined)
        }
    }
    Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        visible: bar.kind === "ink" || (bar.kind === "area" && bar.outlined)

        PanelButton {
            objectName: "formatWidth"
            panelName: "formatWidthPanel"
            iconName: "line-weight"
            iconSize: 14
            text: qsTr("%1 pt").arg(Number(bar.lineWidth.toFixed(2)))
            fontSize: Theme.smallFontSize
            padding: 6
            tip: qsTr("Thickness")
            content: LineStyleControls {
                sections: ["width"]
                lineWidth: bar.lineWidth
                onWidthChosen: width => bar.apply({ width: width },
                    s => bar.view.document.setAnnotationLineWidth(s.page, s.id, width))
            }
        }
        PanelButton {
            id: dashButton
            objectName: "formatDash"
            panelName: "formatDashPanel"
            padding: 6
            tip: qsTr("Line style")
            // The line as it's drawn.
            contentItem: DashSample { dash: bar.dash }
            content: LineStyleControls {
                sections: ["dash"]
                dash: bar.dash
                onDashChosen: dash => bar.apply({ dash: dash },
                    s => bar.view.document.setAnnotationDash(s.page, s.id, dash))
            }
        }
        // An open Line's arrowheads: an arrow and the choice, like the thickness; a drawn
        // line would look like the style button next to it.
        PanelButton {
            objectName: "formatArrows"
            panelName: "formatArrowsPanel"
            visible: bar.arrows !== ""
            iconName: bar.arrows === "start" ? "arrow-left" : bar.arrows === "both" ? "move-horizontal" : "arrow-right"
            iconSize: 14
            text: bar.arrows === "end" ? qsTr("End") : bar.arrows === "start" ? qsTr("Start")
                : bar.arrows === "both" ? qsTr("Both") : qsTr("None")
            fontSize: Theme.smallFontSize
            padding: 6
            tip: qsTr("Arrows")
            content: LineStyleControls {
                sections: ["arrows"]
                arrows: bar.arrows
                onArrowsChosen: arrows => bar.apply({ arrows: arrows },
                    s => bar.view.document.setLineArrows(s.page, s.id, arrows))
            }
        }
        OpacityButton {
            objectName: "formatOpacity"
            panelName: "formatOpacityPanel"
            value: bar.lineOpacity
            tip: bar.kind === "area" ? qsTr("Outline opacity") : qsTr("Opacity")
            onChosen: opacity => bar.apply({ opacity: opacity },
                s => bar.view.document.setAnnotationOpacity(s.page, s.id, opacity))
        }
    }

    // ---- Fill (an area) -------------------------------------------------------------
    Divider { visible: bar.kind === "area" }
    Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        visible: bar.kind === "area"

        ChromeButton {
            objectName: "formatFill"
            iconName: "square-filled"
            text: qsTr("Fill")
            fontSize: Theme.smallFontSize
            padding: 6
            active: bar.filled
            tip: bar.filled ? qsTr("Fill: on") : qsTr("Fill: off")
            onClicked: if (!bar.filled || bar.outlined) bar.setFill(!bar.filled)
        }
        // Its own colour only beside an outline; alone, the main colour is its colour.
        PanelButton {
            id: fillButton
            objectName: "formatFillColour"
            panelName: "formatFillColourPanel"
            readonly property color shown: bar.fillColour !== "" ? bar.fillColour : bar.mainColour
            visible: bar.filled && bar.outlined
            padding: 6
            tip: qsTr("Fill colour")
            contentItem: Row {
                spacing: 4
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 14
                    height: 14
                    radius: 7
                    color: fillButton.shown
                    border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.2)
                    border.width: 0.5
                }
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    name: "chevron-down"
                    size: 10
                    color: Theme.secondaryText
                }
            }
            content: FillColours {
                fillColour: bar.fillColour
                outlineColour: bar.mainColour
                onChosen: fill => bar.apply({ fillColor: fill },
                    s => bar.view.document.setAreaFillColor(s.page, s.id, fill))
            }
        }
        OpacityButton {
            objectName: "formatFillOpacity"
            panelName: "formatFillOpacityPanel"
            visible: bar.filled
            value: bar.fillOpacity
            tip: qsTr("Fill opacity")
            onChosen: opacity => bar.apply({ fillOpacity: opacity },
                s => bar.view.document.setAreaFill(s.page, s.id, true, opacity))
        }
    }

    // ---- Text (a text box) ----------------------------------------------------------
    Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        visible: bar.kind === "text"

        // The family: "Ag" in it, opening the three standard families (and the box's own
        // font, if it has one from another app).
        PanelButton {
            objectName: "formatFamily"
            panelName: "formatFamilyPanel"
            padding: 6
            tip: qsTr("Font: %1").arg(bar.textStyle.fontFamily ? bar.textStyle.fontFamily
                                      : bar.textStyle.fontName ? bar.textStyle.fontName
                                      : bar.textStyle.family === "serif" ? qsTr("Serif")
                                      : bar.textStyle.family === "mono" ? qsTr("Monospaced") : qsTr("Sans Serif"))
            contentItem: Row {
                spacing: 4
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Ag"
                    font.family: bar.textStyle.fontFamily || bar.familyFont(bar.textStyle.family)
                    font.pixelSize: 14
                    color: Theme.text
                }
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    name: "chevron-down"
                    size: 10
                    color: Theme.secondaryText
                }
            }
            content: Column {
                spacing: 2
                Repeater {
                    model: [{ id: "sans", title: qsTr("Sans Serif") }, { id: "serif", title: qsTr("Serif") },
                            { id: "mono", title: qsTr("Monospaced") }]
                    ListRow {
                        required property var modelData
                        objectName: "family-" + modelData.id
                        text: modelData.title
                        fontFamily: bar.familyFont(modelData.id)
                        current: !bar.textStyle.fontName && !bar.textStyle.fontFamily
                                 && bar.textStyle.family === modelData.id
                        onClicked: bar.applyText({ family: modelData.id, fontFamily: "", fontName: "" })
                    }
                }
                // The box's own font: an installed one, or one from another app.
                ListRow {
                    objectName: "family-own"
                    visible: !!(bar.textStyle.fontFamily || bar.textStyle.fontName)
                    text: bar.textStyle.fontFamily || bar.textStyle.fontName || ""
                    fontFamily: bar.textStyle.fontFamily || ""
                    current: true
                }
                Rectangle {
                    width: parent.width
                    height: 1
                    color: Theme.separator
                }
                ListRow {
                    objectName: "allFonts"
                    text: qsTr("All Fonts…")
                    onClicked: {
                        allFonts.shown = !allFonts.shown
                        if (allFonts.shown) {
                            if (allFonts.families.length === 0)
                                allFonts.families = bar.view.document.fontFamilies()
                            fontSearch.forceActiveFocus()
                        }
                    }
                }
                // Every installed family, each in itself, found by name.
                Column {
                    id: allFonts
                    property bool shown: false
                    property var families: []
                    visible: shown
                    spacing: 6
                    TextField {
                        id: fontSearch
                        objectName: "fontSearch"
                        width: 230
                        height: 26
                        leftPadding: 8
                        placeholderText: qsTr("Search fonts")
                        placeholderTextColor: Theme.secondaryText
                        font.pixelSize: Theme.smallFontSize
                        color: Theme.text
                        selectByMouse: true
                        background: Rectangle {
                            radius: 5
                            color: Theme.field
                            border.color: fontSearch.activeFocus ? Theme.accent : Theme.separator
                            border.width: 1
                        }
                        // Return takes the first family found.
                        onAccepted: if (fontList.count > 0) bar.applyText({ fontFamily: fontList.model[0], fontName: "" })
                        Keys.onEscapePressed: {
                            text = ""
                            bar.view.textEdit ? bar.view.focusTextEdit() : bar.view.forceActiveFocus()
                        }
                    }
                    ListView {
                        id: fontList
                        objectName: "fontList"
                        width: 230
                        height: 260
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        model: {
                            const wanted = fontSearch.text.trim().toLowerCase()
                            return allFonts.families.filter(f => f.toLowerCase().includes(wanted))
                        }
                        delegate: ListRow {
                            required property string modelData
                            objectName: "font-" + modelData
                            width: ListView.view.width
                            text: modelData
                            fontFamily: modelData
                            current: bar.textStyle.fontFamily === modelData
                            onClicked: bar.applyText({ fontFamily: modelData, fontName: "" })
                        }
                        ScrollBar.vertical: ScrollBar {}
                    }
                }
            }
        }

        ChromeButton {
            objectName: "formatSmaller"
            iconName: "minus"
            iconSize: 12
            padding: 4
            enabled: bar.textStyle.size > 4
            tip: qsTr("Smaller")
            onClicked: bar.stepSize(-1)
        }
        TextField {
            id: sizeField
            objectName: "formatSize"
            anchors.verticalCenter: parent.verticalCenter
            width: 34
            height: 24
            padding: 2
            horizontalAlignment: TextInput.AlignHCenter
            font.pixelSize: Theme.smallFontSize
            color: Theme.text
            selectByMouse: true
            validator: DoubleValidator { bottom: 1; top: 999; decimals: 1 }
            readonly property string shown: Number(bar.textStyle.size.toFixed(1)).toString()
            text: shown
            onShownChanged: if (!activeFocus) text = shown
            background: Rectangle {
                radius: 5
                color: Theme.field
                border.color: sizeField.activeFocus ? Theme.accent : Theme.separator
                border.width: 1
            }
            onAccepted: {
                const size = Number(text.replace(",", "."))
                if (size > 0)
                    bar.applyText({ size: Math.max(4, Math.min(144, size)) })
                text = shown
                if (!bar.view.textEdit)
                    bar.view.forceActiveFocus()
            }
            onActiveFocusChanged: if (!activeFocus) text = shown
            Keys.onEscapePressed: {
                text = shown
                bar.view.textEdit ? bar.view.focusTextEdit() : bar.view.forceActiveFocus()
            }
        }
        PanelButton {
            objectName: "formatSizes"
            panelName: "formatSizesPanel"
            iconName: "chevron-down"
            iconSize: 10
            padding: 3
            tip: qsTr("Font size")
            content: Column {
                spacing: 2
                Repeater {
                    model: bar.textSizes
                    ListRow {
                        required property real modelData
                        objectName: "size-" + modelData
                        text: qsTr("%1 pt").arg(modelData)
                        current: Math.abs(bar.textStyle.size - modelData) < 0.01
                        onClicked: bar.applyText({ size: modelData })
                    }
                }
            }
        }
        ChromeButton {
            objectName: "formatBigger"
            iconName: "plus"
            iconSize: 12
            padding: 4
            enabled: bar.textStyle.size < 144
            tip: qsTr("Bigger")
            onClicked: bar.stepSize(1)
        }

        ChromeButton {
            objectName: "formatBold"
            iconName: "bold"
            iconSize: 14
            padding: 6
            active: !!bar.textStyle.bold
            tip: qsTr("Bold")
            onClicked: bar.applyText({ bold: !bar.textStyle.bold })
        }
        ChromeButton {
            objectName: "formatItalic"
            iconName: "italic"
            iconSize: 14
            padding: 6
            active: !!bar.textStyle.italic
            tip: qsTr("Italic")
            onClicked: bar.applyText({ italic: !bar.textStyle.italic })
        }

        PanelButton {
            objectName: "formatAlignment"
            panelName: "formatAlignmentPanel"
            readonly property string align: bar.textStyle.align || "left"
            iconName: "align-" + align
            iconSize: 14
            padding: 6
            tip: align === "center" ? qsTr("Alignment: Centre") : align === "right" ? qsTr("Alignment: Right")
                                    : qsTr("Alignment: Left")
            content: Row {
                spacing: 4
                Repeater {
                    model: [{ id: "left", title: qsTr("Left") }, { id: "center", title: qsTr("Centre") },
                            { id: "right", title: qsTr("Right") }]
                    ChromeButton {
                        required property var modelData
                        objectName: "align-" + modelData.id
                        iconName: "align-" + modelData.id
                        active: (bar.textStyle.align || "left") === modelData.id
                        tip: modelData.title
                        onClicked: bar.applyText({ align: modelData.id })
                    }
                }
            }
        }

        // The box's background: none, or a light colour.
        PanelButton {
            objectName: "formatBackground"
            panelName: "formatBackgroundPanel"
            readonly property bool none: !bar.textStyle.background
            padding: 6
            tip: qsTr("Background")
            contentItem: Item {
                implicitWidth: 18
                implicitHeight: 18
                Rectangle {
                    anchors.centerIn: parent
                    width: 14
                    height: 14
                    radius: 3
                    color: bar.textStyle.background ? bar.textStyle.background : "transparent"
                    border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.45)
                    border.width: 1
                    clip: true
                    Rectangle {
                        visible: !bar.textStyle.background
                        anchors.centerIn: parent
                        width: 18
                        height: 1
                        rotation: -45
                        color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.6)
                    }
                }
            }
            content: Row {
                spacing: 6
                ChromeButton {
                    objectName: "backgroundNone"
                    iconName: "ban"
                    active: !bar.textStyle.background
                    tip: qsTr("No Background")
                    onClicked: bar.applyText({ background: null })
                }
                Repeater {
                    model: Theme.textBackgrounds
                    AbstractButton {
                        required property var modelData
                        objectName: "background-" + modelData.name
                        anchors.verticalCenter: parent.verticalCenter
                        width: 22
                        height: 22
                        hoverEnabled: true
                        ToolTip.visible: hovered
                        ToolTip.delay: 600
                        ToolTip.text: modelData.title
                        background: null
                        contentItem: Item {
                            Rectangle {
                                anchors.centerIn: parent
                                width: 15
                                height: 15
                                radius: 7.5
                                color: modelData.color
                                border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.25)
                                border.width: 0.5
                            }
                            Rectangle {
                                anchors.centerIn: parent
                                width: 22
                                height: 22
                                radius: 11
                                color: "transparent"
                                border.color: Theme.accent
                                border.width: 2
                                visible: !!bar.textStyle.background
                                         && Qt.colorEqual(Qt.color(String(bar.textStyle.background)), Qt.color(modelData.color))
                            }
                        }
                        onClicked: bar.applyText({ background: modelData.color })
                    }
                }
                ColorWell {
                    objectName: "backgroundCustom"
                    anchors.verticalCenter: parent.verticalCenter
                    size: 15
                    isSelected: !!bar.textStyle.background
                                && !Theme.textBackgrounds.some(c => Qt.colorEqual(Qt.color(String(bar.textStyle.background)), Qt.color(c.color)))
                    selectedColor: bar.textStyle.background ? bar.textStyle.background : "white"
                    onChosen: color => bar.applyText({ background: Qt.rgba(color.r, color.g, color.b, 1).toString() })
                }
            }
        }
    }

    /// A row in a panel's list: a check where it's the `current` choice, then its title.
    component ListRow: AbstractButton {
        id: row
        property bool current: false
        property string fontFamily: ""
        width: Math.max(implicitWidth, 150)
        height: 26
        leftPadding: 6
        rightPadding: 10
        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        background: Rectangle {
            radius: 5
            color: row.pressed ? Theme.pressed : row.hovered ? Theme.hover : "transparent"
        }
        contentItem: Row {
            spacing: 6
            Item {
                anchors.verticalCenter: parent.verticalCenter
                width: 14
                height: 14
                Icon {
                    anchors.centerIn: parent
                    visible: row.current
                    name: "check"
                    size: 12
                    color: Theme.text
                }
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: row.text
                font.family: row.fontFamily !== "" ? row.fontFamily : Qt.application.font.family
                font.pixelSize: Theme.fontSize
                color: Theme.text
            }
        }
    }

    component Divider: Rectangle {
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        width: 7
        height: 16
        color: "transparent"
        Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: Theme.separator }
    }

    /// An opacity, as a percentage: opens a slider.
    component OpacityButton: PanelButton {
        id: opacityButton
        property real value: 1
        signal chosen(real opacity)
        iconName: "contrast"
        iconSize: 14
        text: Math.round(value * 100) + "%"
        fontSize: Theme.smallFontSize
        padding: 6
        content: PercentSlider {
            value: opacityButton.value
            onChosen: value => opacityButton.chosen(value)
        }
    }

    component DashSample: Shape {
        property string dash: "solid"
        implicitWidth: 30
        implicitHeight: 18
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            strokeColor: Theme.text
            strokeWidth: 2
            fillColor: "transparent"
            capStyle: ShapePath.FlatCap
            strokeStyle: dash === "solid" ? ShapePath.SolidLine : ShapePath.DashLine
            dashPattern: dash === "dashed" ? [3, 3] : [1, 2]
            startX: 3
            startY: 9
            PathLine { x: 27; y: 9 }
        }
    }

    /// The fill's colour: the outline's ("same as the outline", changing with it), a
    /// preset or any colour.
    component FillColours: Row {
        id: colours
        property string fillColour: ""
        property color outlineColour: "black"
        readonly property color shownFill: fillColour !== "" ? fillColour : outlineColour
        /// "" links the fill to the outline's colour again.
        signal chosen(string fillColour)
        spacing: 6

        function sameColour(a, b) {
            const x = Qt.color(a), y = Qt.color(b)
            return Math.abs(x.r - y.r) < 0.004 && Math.abs(x.g - y.g) < 0.004 && Math.abs(x.b - y.b) < 0.004
        }
        /// The outline's colour links the fill again.
        function pick(colour) {
            chosen(sameColour(colour, outlineColour) ? "" : Qt.color(colour).toString())
        }

        ChromeButton {
            objectName: "fillSameAsOutline"
            iconName: "link"
            active: colours.fillColour === ""
            tip: qsTr("Same as the outline")
            onClicked: colours.chosen("")
        }
        Repeater {
            model: Theme.markupColors
            AbstractButton {
                required property var modelData
                objectName: "fill-" + modelData.name
                anchors.verticalCenter: parent.verticalCenter
                width: 22
                height: 22
                hoverEnabled: true
                ToolTip.visible: hovered
                ToolTip.delay: 600
                ToolTip.text: modelData.title
                background: null
                contentItem: Item {
                    Rectangle {
                        anchors.centerIn: parent
                        width: 15
                        height: 15
                        radius: 7.5
                        color: modelData.color
                        border.color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.15)
                        border.width: 0.5
                    }
                    Rectangle {
                        anchors.centerIn: parent
                        width: 22
                        height: 22
                        radius: 11
                        color: "transparent"
                        border.color: Theme.accent
                        border.width: 2
                        visible: colours.sameColour(colours.shownFill, modelData.color)
                    }
                }
                onClicked: colours.pick(modelData.color)
            }
        }
        ColorWell {
            objectName: "fillCustomColour"
            anchors.verticalCenter: parent.verticalCenter
            size: 15
            isSelected: !Theme.markupColors.some(c => colours.sameColour(colours.shownFill, c.color))
            selectedColor: colours.shownFill
            onChosen: color => colours.pick(Qt.rgba(color.r, color.g, color.b, 1))
        }
    }
}
