// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Effects
import Postilla

// File ▸ Print: the app's own dialog, on every system, as the Apple app's print panel
// has its Annotations options. A preview of the pages as they'll print beside the
// printer, copies, pages, paper, two-sided and colour (each only as the printer's driver
// reports it can), with Printer Settings… for the rest of the driver's settings: its own
// window on Windows; on Linux, where CUPS printers have none, one drawn here from the
// driver's options. Then "Print annotations" and "Notes in margin". "Save as PDF" in the printer list writes a PDF instead (Main.qml asks where).
// show() opens it for a document; `accepted` hands over the options PdfDocument.print()
// takes (without the file, for a PDF).
Popup {
    id: dialog

    property PdfDocument document
    /// "" for Save as PDF.
    property string printer: ""
    property var printers: []
    property var details: noPrinter
    readonly property var noPrinter: ({ papers: [], paper: "", sides: [], side: "none", color: false, grayscale: false })
    property string paper: ""
    property int copies: 1
    /// Two-sided: "none", "long" or "short" (the edge the pages turn on).
    property string side: "none"
    property bool grayscale: false
    /// Windows: the settings chosen in the driver's own window, for this printer.
    property var devMode: undefined
    /// Linux: the printer's driver options (Printers.driverOptions), and those chosen
    /// in Printer Settings… other than the printer's defaults ({ option: choice }).
    property var driverOptions: ({})
    property var cupsChoices: ({})
    readonly property bool hasDriverSettings: !toPdf && (Printers.hasDriverWindow()
        || (driverOptions.groups !== undefined && driverOptions.groups.length > 0))
    /// The page shown in the preview: an index into `pages`.
    property int previewIndex: 0

    readonly property bool toPdf: printer === ""
    readonly property int pageCount: document ? document.pageCount : 0
    /// The pages the box names (all when it's empty), 0-based; empty when it doesn't make sense.
    readonly property var pages: {
        if (rangeField.text.trim() === "") {
            const all = []
            for (let p = 0; p < pageCount; ++p)
                all.push(p)
            return all
        }
        return document ? document.parsePageRange(rangeField.text, pageCount) : []
    }
    readonly property bool valid: pages.length > 0
    readonly property string previewMode: !AppSettings.printAnnotations ? "plain"
        : AppSettings.printNotesInMargin ? "margin" : "annotated"

    /// The options for PdfDocument.print(), and whether they're for a PDF.
    signal accepted(var options, bool toPdf)

    function show(doc) {
        document = doc
        rangeField.text = ""
        previewIndex = 0
        copies = 1
        printers = Printers.names()
        // The printer used last, else the system's default, else Save as PDF.
        const last = AppSettings.printer
        choosePrinter(last === "pdf" ? ""
            : printers.indexOf(last) >= 0 ? last
            : Printers.defaultName() !== "" ? Printers.defaultName()
            : printers.length > 0 ? printers[0] : "")
        open()
    }
    function choosePrinter(name) {
        printer = name
        details = name !== "" ? Printers.details(name) : noPrinter
        if (details.papers.indexOf(paper) < 0)
            paper = details.paper
        side = details.side
        grayscale = details.grayscale
        devMode = undefined
        driverOptions = name !== "" && !Printers.hasDriverWindow() ? Printers.driverOptions(name) : {}
        cupsChoices = {}
    }
    /// Printer Settings…: the driver's own window, starting from the choices here, which
    /// then show what was chosen there.
    function showDriverSettings() {
        if (!Printers.hasDriverWindow()) {
            settingsPanel.show()
            return
        }
        const chosen = Printers.driverSettings(printer, {
            copies: copies, side: side, grayscale: grayscale, paper: paper, devMode: devMode
        })
        if (!chosen.devMode)
            return
        devMode = chosen.devMode
        copies = chosen.copies
        side = chosen.side
        grayscale = chosen.grayscale
        paper = chosen.paper
    }
    /// The options for PdfDocument.print().
    function printOptions() {
        const all = pages.length === pageCount && rangeField.text.trim() === ""
        return {
            printer: printer,
            copies: copies,
            side: side,
            grayscale: grayscale,
            devMode: devMode,
            // Black & white: the driver's grey colour model too, where it has one.
            cupsOptions: Object.assign({}, cupsChoices,
                                       grayscale && driverOptions.grayModel ? { ColorModel: driverOptions.grayModel } : {}),
            paper: paper,
            pages: all ? [] : pages,
            annotations: AppSettings.printAnnotations,
            notesInMargin: AppSettings.printNotesInMargin
        }
    }
    function accept() {
        if (!valid)
            return
        AppSettings.printer = toPdf ? "pdf" : printer
        const options = printOptions()
        const pdf = toPdf
        close()
        accepted(options, pdf)
    }

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(760, (parent ? parent.width : 760) - 40)
    height: Math.min(620, (parent ? parent.height : 620) - 40)
    modal: true
    focus: true
    padding: 0
    closePolicy: Popup.CloseOnEscape
    onPagesChanged: previewIndex = Math.min(previewIndex, Math.max(0, pages.length - 1))

    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, Theme.dark ? 0.45 : 0.22) }

    // An island, but opaque: the page behind would show through the preview.
    background: Item {
        RectangularShadow {
            anchors.fill: parent
            radius: 14
            offset.y: 5
            blur: 24
            color: Theme.islandShadow
        }
        Rectangle {
            anchors.fill: parent
            radius: 14
            color: Theme.island
            border.color: Theme.islandEdge
            border.width: 0.5
        }
    }

    // A label above its control.
    component Field: Column {
        property alias label: caption.text
        width: parent ? parent.width : 0
        spacing: 5
        Text {
            id: caption
            font.pixelSize: Theme.smallFontSize
            color: Theme.secondaryText
        }
    }

    // A pop-up list: the current choice, a chevron; a click opens the choices.
    component Choice: AbstractButton {
        id: choice
        /// [{ id, title }]
        property var options: []
        property string current
        signal chosen(string id)
        readonly property var currentOption: options.find(o => o.id === current)

        width: parent ? parent.width : 0
        implicitHeight: 28
        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        leftPadding: 9
        rightPadding: 9
        onClicked: menu.popup(choice, 0, choice.height + 2)

        contentItem: Item {
            Text {
                anchors.left: parent.left
                anchors.right: chevron.left
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                text: choice.currentOption ? choice.currentOption.title : ""
                elide: Text.ElideRight
                font.pixelSize: Theme.smallFontSize
                color: Theme.text
            }
            Icon {
                id: chevron
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                name: "chevron-down"
                size: 11
                color: Theme.secondaryText
            }
        }
        background: Rectangle {
            radius: 6
            color: choice.pressed ? Theme.pressed : choice.hovered ? Qt.tint(Theme.field, Theme.hover) : Theme.field
            border.width: 0.5
            border.color: Theme.islandEdge
        }

        Menu {
            id: menu
            width: Math.max(implicitWidth, choice.width)
            Instantiator {
                model: choice.options
                delegate: MenuItem {
                    required property var modelData
                    text: modelData.title
                    checked: modelData.id === choice.current
                    onTriggered: choice.chosen(modelData.id)
                }
                onObjectAdded: (index, object) => menu.insertItem(index, object)
                onObjectRemoved: (index, object) => menu.removeItem(object)
            }
        }
    }

    // Linux: Printer Settings…, the driver's options as its PPD lists them, by group.
    Popup {
        id: settingsPanel
        objectName: "printerSettingsPanel"
        /// The choices being made, other than the printer's defaults.
        property var edits: ({})

        function show() {
            edits = Object.assign({}, dialog.cupsChoices)
            open()
        }
        function value(option) {
            return edits[option.key] !== undefined ? edits[option.key] : option["default"]
        }
        function choose(option, choice) {
            const changed = Object.assign({}, edits)
            if (choice === option["default"])
                delete changed[option.key]
            else
                changed[option.key] = choice
            edits = changed
        }

        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(440, (parent ? parent.width : 440) - 60)
        height: Math.min(Math.max(240, settingsColumn.height + 44 + 22 + settingsButtons.height + 14),
                         (parent ? parent.height : 560) - 60)
        modal: true
        focus: true
        padding: 22
        closePolicy: Popup.CloseOnEscape

        Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, Theme.dark ? 0.3 : 0.15) }
        background: Item {
            RectangularShadow {
                anchors.fill: parent
                radius: 14
                offset.y: 5
                blur: 24
                color: Theme.islandShadow
            }
            Rectangle {
                anchors.fill: parent
                radius: 14
                color: Theme.island
                border.color: Theme.islandEdge
                border.width: 0.5
            }
        }

        contentItem: Item {
            Flickable {
                anchors.fill: parent
                anchors.bottomMargin: settingsButtons.height + 14
                contentHeight: settingsColumn.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: settingsColumn
                    width: parent.width
                    spacing: 14

                    Text {
                        width: parent.width
                        text: qsTr("Printer Settings: %1").arg(dialog.printer)
                        elide: Text.ElideMiddle
                        font.pixelSize: Theme.fontSize
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }

                    Repeater {
                        model: settingsPanel.opened && dialog.driverOptions.groups ? dialog.driverOptions.groups : []
                        delegate: Column {
                            id: group
                            required property var modelData
                            width: settingsColumn.width
                            spacing: 10

                            Text {
                                text: group.modelData.title
                                font.pixelSize: Theme.captionFontSize
                                font.weight: Font.DemiBold
                                font.capitalization: Font.AllUppercase
                                color: Theme.secondaryText
                            }
                            Repeater {
                                model: group.modelData.options
                                delegate: Item {
                                    id: row
                                    required property var modelData
                                    readonly property string current: settingsPanel.value(modelData)
                                    width: group.width
                                    height: Math.max(label.implicitHeight, 28)

                                    Text {
                                        id: label
                                        anchors.left: parent.left
                                        anchors.right: control.left
                                        anchors.rightMargin: 10
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: row.modelData.title
                                        wrapMode: Text.Wrap
                                        font.pixelSize: Theme.smallFontSize
                                        color: Theme.text
                                    }
                                    Item {
                                        id: control
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: row.modelData.boolean ? toggle.implicitWidth : Math.min(200, row.width * 0.55)
                                        height: 28
                                        ToggleSwitch {
                                            id: toggle
                                            objectName: "driver:" + row.modelData.key
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: row.modelData.boolean
                                            checked: row.current === "True"
                                            onToggled: settingsPanel.choose(row.modelData, checked ? "True" : "False")
                                        }
                                        Choice {
                                            objectName: "driver:" + row.modelData.key
                                            width: parent.width
                                            visible: !row.modelData.boolean
                                            options: row.modelData.choices.map(c => ({ id: c.key, title: c.title }))
                                            current: row.current
                                            onChosen: id => settingsPanel.choose(row.modelData, id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Row {
                id: settingsButtons
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                spacing: 8
                DialogButton {
                    objectName: "printerDefaults"
                    text: qsTr("Defaults")
                    enabled: Object.keys(settingsPanel.edits).length > 0
                    onClicked: settingsPanel.edits = {}
                }
                DialogButton {
                    text: qsTr("Cancel")
                    onClicked: settingsPanel.close()
                }
                DialogButton {
                    objectName: "printerSettingsDone"
                    isDefault: true
                    text: qsTr("OK")
                    onClicked: {
                        dialog.cupsChoices = settingsPanel.edits
                        settingsPanel.close()
                    }
                }
            }
        }
    }

    contentItem: Item {
        focus: true
        Keys.onReturnPressed: dialog.accept()
        Keys.onEnterPressed: dialog.accept()

        // ---- The preview ----
        Rectangle {
            id: previewArea
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: controls.left
            anchors.margins: 8
            anchors.rightMargin: 0
            radius: 9
            color: Theme.canvas

            Image {
                id: preview
                objectName: "printPreview"
                readonly property int page: dialog.valid ? dialog.pages[dialog.previewIndex] : -1
                anchors.fill: parent
                anchors.margins: 24
                anchors.bottomMargin: 48
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                smooth: true
                mipmap: true
                sourceSize.width: Math.round(width * Screen.devicePixelRatio)
                // Black & white: as it'll print.
                layer.enabled: dialog.grayscale && !dialog.toPdf
                layer.effect: MultiEffect { saturation: -1 }
                source: dialog.opened && dialog.document && page >= 0
                    ? "image://pages/" + dialog.document.docId + "/" + page + "?print=" + dialog.previewMode
                      + "&r=" + dialog.document.revision
                    : ""

                // The sheet's edge and shadow, around the image as drawn.
                Rectangle {
                    z: -1
                    x: (parent.width - parent.paintedWidth) / 2 - 0.5
                    y: (parent.height - parent.paintedHeight) / 2 - 0.5
                    width: parent.paintedWidth + 1
                    height: parent.paintedHeight + 1
                    visible: parent.status === Image.Ready
                    color: "white"
                    border.width: 0.5
                    border.color: Theme.paperEdge
                }
            }
            BusyIndicator {
                anchors.centerIn: preview
                width: 28
                height: 28
                running: preview.status === Image.Loading
            }
            Text {
                anchors.centerIn: preview
                visible: !dialog.valid
                text: qsTr("No pages")
                font.pixelSize: Theme.smallFontSize
                color: Theme.secondaryText
            }

            // ‹ Page 3 (2 of 5) ›
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 12
                spacing: 6
                visible: dialog.valid
                Repeater {
                    model: [-1, 0, 1]
                    delegate: Item {
                        id: navItem
                        required property int modelData
                        width: modelData === 0 ? pageLabel.implicitWidth + 8 : 24
                        height: 24
                        Text {
                            id: pageLabel
                            anchors.centerIn: parent
                            visible: navItem.modelData === 0
                            text: dialog.pages.length === dialog.pageCount
                                ? qsTr("Page %1 of %2").arg(preview.page + 1).arg(dialog.pageCount)
                                : qsTr("Page %1 (%2 of %3)").arg(preview.page + 1).arg(dialog.previewIndex + 1)
                                      .arg(dialog.pages.length)
                            font.pixelSize: Theme.smallFontSize
                            color: Theme.secondaryText
                        }
                        AbstractButton {
                            id: navButton
                            anchors.fill: parent
                            visible: navItem.modelData !== 0
                            objectName: navItem.modelData < 0 ? "printPreviousPage" : navItem.modelData > 0 ? "printNextPage" : ""
                            enabled: navItem.modelData < 0 ? dialog.previewIndex > 0
                                                           : dialog.previewIndex < dialog.pages.length - 1
                            hoverEnabled: true
                            focusPolicy: Qt.NoFocus
                            onClicked: dialog.previewIndex += navItem.modelData
                            contentItem: Icon {
                                name: navItem.modelData < 0 ? "chevron-left" : "chevron-right"
                                size: 14
                                color: navButton.enabled ? Theme.text : Theme.tertiaryText
                            }
                            background: Rectangle {
                                radius: 6
                                color: navButton.pressed ? Theme.pressed : navButton.hovered ? Theme.hover : "transparent"
                            }
                        }
                    }
                }
            }
        }

        // ---- The choices ----
        Item {
            id: controls
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 290

            Flickable {
                anchors.fill: parent
                anchors.margins: 22
                anchors.bottomMargin: buttons.height + 22 + 14
                contentHeight: column.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: column
                    width: parent.width
                    spacing: 14

                    Text {
                        width: parent.width
                        text: dialog.document ? qsTr("Print “%1”").arg(dialog.document.title) : ""
                        elide: Text.ElideMiddle
                        font.pixelSize: Theme.fontSize
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }

                    Field {
                        label: qsTr("Printer")
                        Choice {
                            objectName: "printPrinter"
                            options: [{ id: "", title: qsTr("Save as PDF") }]
                                .concat(dialog.printers.map(name => ({ id: name, title: name })))
                            current: dialog.printer
                            onChosen: id => dialog.choosePrinter(id)
                        }
                        DialogButton {
                            objectName: "printerSettings"
                            anchors.right: parent.right
                            visible: dialog.hasDriverSettings
                            text: qsTr("Printer Settings…")
                            onClicked: dialog.showDriverSettings()
                        }
                    }

                    Field {
                        label: qsTr("Pages")
                        TextField {
                            id: rangeField
                            objectName: "printPages"
                            width: parent.width
                            font.pixelSize: Theme.smallFontSize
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
                                border.width: rangeField.activeFocus ? 2 : 0.5
                                border.color: rangeField.activeFocus ? Theme.accent : Theme.islandEdge
                            }
                            Keys.onReturnPressed: dialog.accept()
                            Keys.onEnterPressed: dialog.accept()
                        }
                        Text {
                            width: parent.width
                            visible: !dialog.valid
                            text: qsTr("Use page numbers from 1 to %1, like 1–3, 7.").arg(dialog.pageCount)
                            wrapMode: Text.Wrap
                            font.pixelSize: Theme.captionFontSize
                            color: Theme.warning
                        }
                    }

                    Row {
                        visible: !dialog.toPdf
                        width: parent.width
                        spacing: 10
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - stepper.width - parent.spacing
                            text: qsTr("Copies")
                            font.pixelSize: Theme.smallFontSize
                            color: Theme.text
                        }
                        Row {
                            id: stepper
                            spacing: 2
                            Repeater {
                                model: ["minus", "", "plus"]
                                delegate: Item {
                                    id: stepItem
                                    required property string modelData
                                    width: modelData === "" ? 34 : 26
                                    height: 26
                                    Text {
                                        anchors.centerIn: parent
                                        visible: stepItem.modelData === ""
                                        objectName: "printCopies"
                                        text: dialog.copies
                                        font.pixelSize: Theme.smallFontSize
                                        font.features: { "tnum": 1 }
                                        color: Theme.text
                                    }
                                    AbstractButton {
                                        id: stepButton
                                        anchors.fill: parent
                                        visible: stepItem.modelData !== ""
                                        enabled: stepItem.modelData === "minus" ? dialog.copies > 1 : dialog.copies < 999
                                        hoverEnabled: true
                                        focusPolicy: Qt.NoFocus
                                        autoRepeat: true
                                        onClicked: dialog.copies += stepItem.modelData === "minus" ? -1 : 1
                                        contentItem: Icon {
                                            name: stepItem.modelData
                                            size: 13
                                            color: stepButton.enabled ? Theme.text : Theme.tertiaryText
                                        }
                                        background: Rectangle {
                                            radius: 6
                                            color: stepButton.pressed ? Theme.pressed : stepButton.hovered ? Theme.hover : Theme.field
                                            border.width: 0.5
                                            border.color: Theme.islandEdge
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Field {
                        label: qsTr("Paper")
                        visible: !dialog.toPdf && dialog.details.papers.length > 0
                        Choice {
                            objectName: "printPaper"
                            options: dialog.details.papers.map(name => ({ id: name, title: name }))
                            current: dialog.paper
                            onChosen: id => dialog.paper = id
                        }
                    }

                    Field {
                        label: qsTr("Two-sided")
                        visible: !dialog.toPdf && dialog.details.sides.length > 0
                        Choice {
                            objectName: "printTwoSided"
                            readonly property var titles: ({
                                none: qsTr("Off"), long: qsTr("Long edge (like a book)"), short: qsTr("Short edge (flip up)")
                            })
                            options: {
                                const sides = ["none"].concat(dialog.details.sides)
                                if (sides.indexOf(dialog.side) < 0)
                                    sides.push(dialog.side)
                                return sides.map(id => ({ id: id, title: titles[id] }))
                            }
                            current: dialog.side
                            onChosen: id => dialog.side = id
                        }
                    }

                    ToggleSwitch {
                        objectName: "printGrayscale"
                        width: parent.width
                        visible: !dialog.toPdf && dialog.details.color
                        text: qsTr("Black & white")
                        checked: dialog.grayscale
                        onToggled: dialog.grayscale = checked
                    }

                    Rectangle {
                        width: parent.width
                        height: 1
                        color: Theme.separator
                    }

                    ToggleSwitch {
                        objectName: "printAnnotations"
                        width: parent.width
                        text: qsTr("Print annotations")
                        checked: AppSettings.printAnnotations
                        onToggled: AppSettings.printAnnotations = checked
                    }
                    Column {
                        width: parent.width
                        spacing: 3
                        ToggleSwitch {
                            objectName: "printNotesInMargin"
                            width: parent.width
                            enabled: AppSettings.printAnnotations
                            opacity: enabled ? 1 : 0.5
                            text: qsTr("Notes in margin")
                            checked: AppSettings.printNotesInMargin
                            onToggled: AppSettings.printNotesInMargin = checked
                        }
                        Text {
                            width: parent.width - 44
                            opacity: AppSettings.printAnnotations ? 1 : 0.5
                            text: qsTr("Each page on a wider page, with its annotations and edits written out beside it.")
                            wrapMode: Text.Wrap
                            font.pixelSize: Theme.captionFontSize
                            color: Theme.secondaryText
                        }
                    }
                }
            }

            Row {
                id: buttons
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 22
                spacing: 8
                DialogButton {
                    objectName: "cancelPrint"
                    text: qsTr("Cancel")
                    onClicked: dialog.close()
                }
                DialogButton {
                    objectName: "acceptPrint"
                    isDefault: true
                    text: dialog.toPdf ? qsTr("Save…") : qsTr("Print")
                    enabled: dialog.valid
                    onClicked: dialog.accept()
                }
            }
        }
    }
}
