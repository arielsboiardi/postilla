// SPDX-License-Identifier: GPL-3.0-or-later
pragma Singleton
import QtQuick
import QtCore

// Preferences that persist between launches.
QtObject {
    id: settings

    readonly property real sidebarMinWidth: 196
    readonly property real sidebarStandardWidth: 196
    readonly property real sidebarMaxWidth: 520
    /// Dragging the sidebar narrower than this closes it.
    readonly property real sidebarCollapseBelow: 130

    property real sidebarWidth: sidebarStandardWidth
    /// With the hand tool: over text the pointer selects it; elsewhere it moves the page.
    property bool handSelectsText: true
    /// With the hand tool: a click on an annotation selects it.
    property bool handSelectsAnnotations: false
    /// How pages are coloured for reading; see PageAppearance.cpp. Shared by all tabs.
    property string pageAppearance: "normal"
    /// The last style other than Normal, which the page colours button turns back on.
    property string lastPageAppearance: "dark"
    /// "single", "twoUp" or "twoUpCover".
    property string pageLayout: "single"
    /// The two-page layout the page layout button turns on.
    property string lastTwoPageLayout: "twoUp"
    onPageLayoutChanged: if (pageLayout !== "single") lastTwoPageLayout = pageLayout
    function toggleTwoPages() { pageLayout = pageLayout === "single" ? lastTwoPageLayout : "single" }
    /// Save changes shortly after they're made. Off: changes wait for Save, and closing
    /// asks about them. Signed PDFs are never saved automatically.
    property bool autosave: false
    /// Read a file again when another app changes it (if nothing here is unsaved).
    /// Off: a bar asks first.
    property bool autoReload: false
    /// Windows and Linux: File, Edit, View… in a row above the tabs, instead of the ≡ menu.
    property bool showsMenuBar: false
    /// How the Pen draws: "freehand", or "line" (a smooth line through points placed one
    /// by one, which can be bent and reshaped later).
    property string penStroke: "freehand"
    /// What the Signature and Stamp tools place: a StampLibrary choice, e.g.
    /// "signature:<id>" or "standard:Approved" ("" for the Signature tool: the first saved).
    property string activeSignature: ""
    property string activeStamp: "standard:Approved"
    /// What the Image tool places: "image:<id>" ("": the first saved).
    property string activeImage: ""
    /// How the Date tool writes today's date.
    property string dateStyle: "numeric"
    readonly property var dateStyles: [
        { id: "numeric" }, { id: "abbreviated" }, { id: "long" }, { id: "iso" }
    ]
    /// Today's date in `style` (one of dateStyles).
    function dateString(style, date) {
        const d = date || new Date()
        switch (style) {
        case "abbreviated": return d.toLocaleDateString(Qt.locale(), "d MMM yyyy")
        case "long": return d.toLocaleDateString(Qt.locale(), Locale.LongFormat)
        case "iso": return Qt.formatDate(d, "yyyy-MM-dd")
        }
        return d.toLocaleDateString(Qt.locale(), Locale.ShortFormat)
    }
    /// How the Underline tool marks text: "straight", or "squiggly" (a PDF Squiggly).
    property string underlineStyle: "straight"
    readonly property var underlineStyles: [
        { id: "straight", title: qsTr("Underline"), icon: "underline" },
        { id: "squiggly", title: qsTr("Squiggly"), icon: "underline-squiggly" }
    ]
    /// What the Proofreading tool does: proofreading marks, as Acrobat makes them.
    /// "strikeOut" marks text for deletion; "replace" strikes it out and adds a caret with
    /// the new text; "insert" puts a caret between two characters with the text to add.
    property string textEdit: "strikeOut"
    readonly property var textEdits: [
        { id: "strikeOut", title: qsTr("Strikethrough"), icon: "strikethrough",
          help: qsTr("select text to strike it out") },
        { id: "replace", title: qsTr("Replace Text"), icon: "replace",
          help: qsTr("select text, then type what replaces it") },
        { id: "insert", title: qsTr("Insert Text"), icon: "caret",
          help: qsTr("click between two characters, then type what to insert") }
    ]

    readonly property var pageAppearances: [
        { id: "normal", title: qsTr("Normal"), paper: "#ffffff", ink: "#000000", canvas: "" },
        { id: "dark", title: qsTr("Dark (Inverted)"), paper: "#1f1f1f", ink: "#e0e0e0", canvas: "#2b2b2e" },
        { id: "night", title: qsTr("Night (Warm)"), paper: "#1c1a17", ink: "#e6dcc8", canvas: "#27241f" },
        { id: "sepia", title: qsTr("Sepia"), paper: "#f5e8cc", ink: "#544029", canvas: "#dbccad" },
        { id: "solarizedLight", title: qsTr("Solarized Light"), paper: "#fdf6e3", ink: "#073642", canvas: "#eee8d5" },
        { id: "solarizedDark", title: qsTr("Solarized Dark"), paper: "#002b36", ink: "#eee8d5", canvas: "#073642" }
    ]

    /// The loupe: "circle", "square" or "strip", and how much it magnifies.
    property string loupeShape: "circle"
    property real loupeMagnification: 2
    readonly property var loupeShapes: [
        { id: "circle", title: qsTr("Circle"), width: 190, height: 190, radius: 95 },
        { id: "square", title: qsTr("Square"), width: 200, height: 200, radius: 14 },
        { id: "strip", title: qsTr("Reading Strip"), width: 460, height: 110, radius: 10 }
    ]
    readonly property var loupeMagnifications: [1.5, 2, 3, 4]
    readonly property var currentLoupeShape: loupeShapes.find(s => s.id === loupeShape) || loupeShapes[0]

    readonly property var pageLayouts: [
        { id: "single", title: qsTr("Single Page"), icon: "rectangle-vertical" },
        { id: "twoUp", title: qsTr("Two Pages"), icon: "columns-2" },
        { id: "twoUpCover", title: qsTr("Two Pages with Cover"), icon: "book-open" }
    ]
    readonly property var currentPageLayout: pageLayouts.find(l => l.id === pageLayout) || pageLayouts[0]

    function setPageAppearance(id) {
        pageAppearance = id
        if (id !== "normal")
            lastPageAppearance = id
    }
    function togglePageAppearance() {
        setPageAppearance(pageAppearance !== "normal" ? "normal" : lastPageAppearance)
    }

    /// Each annotation tool's style, as JSON: { tool: { color, width, opacity } }; the
    /// area tool's also has outline and fill (whether it draws them) and fillOpacity; the
    /// text tool's the text's family ("sans", "serif" or "mono"), size, bold, italic,
    /// align ("left", "center" or "right") and background ("" for none).
    property string toolStylesJson: "{}"

    /// File ▸ Export Annotations' last format: "pdf" (notes in the margin) or "markdown".
    property string exportFormat: "pdf"
    /// File ▸ Print's choices, kept for next time: its "Print annotations" and "Notes in
    /// margin", and the printer last printed to ("pdf" for Save as PDF).
    property bool printAnnotations: true
    property bool printNotesInMargin: false
    property string printer: ""

    readonly property var defaultStyles: ({
        highlight: { color: "#ffd11a", width: 1, opacity: 1 },
        underline: { color: "#3385fa", width: 1, opacity: 1 },
        strikeOut: { color: "#eb3833", width: 1, opacity: 1 },
        // The Proofreading tool's Insert Text has a colour of its own (Strikethrough and
        // Replace Text share strikeOut's), as in the Apple app.
        insertText: { color: "#3385fa", width: 1, opacity: 1 },
        ink: { color: "#3385fa", width: 2, opacity: 1, dash: "solid", arrows: "none" },
        note: { color: "#ffd11a", width: 1, opacity: 1 },
        area: { color: "#eb3833", width: 2, opacity: 1, dash: "solid", outline: true, fill: false, fillOpacity: 0.5,
                fillColor: "" },
        text: { color: "#000000", width: 1, opacity: 1, family: "sans", size: 14, bold: false, italic: false,
                align: "left", background: "", fontFamily: "" }
    })

    function toolStyle(tool) {
        let saved = {}
        try { saved = JSON.parse(toolStylesJson) } catch (e) {}
        const style = Object.assign({}, defaultStyles[tool] || defaultStyles.highlight, saved[tool] || {})
        return style
    }

    function setToolStyle(tool, changes) {
        let saved = {}
        try { saved = JSON.parse(toolStylesJson) } catch (e) {}
        saved[tool] = Object.assign({}, toolStyle(tool), changes)
        toolStylesJson = JSON.stringify(saved)
    }

    property Settings store: Settings {
        property alias sidebarWidth: settings.sidebarWidth
        property alias handSelectsText: settings.handSelectsText
        property alias handSelectsAnnotations: settings.handSelectsAnnotations
        property alias toolStyles: settings.toolStylesJson
        property alias pageAppearance: settings.pageAppearance
        property alias lastPageAppearance: settings.lastPageAppearance
        property alias pageLayout: settings.pageLayout
        property alias lastTwoPageLayout: settings.lastTwoPageLayout
        property alias showsMenuBar: settings.showsMenuBar
        property alias penStroke: settings.penStroke
        property alias activeSignature: settings.activeSignature
        property alias activeStamp: settings.activeStamp
        property alias activeImage: settings.activeImage
        property alias dateStyle: settings.dateStyle
        property alias underlineStyle: settings.underlineStyle
        property alias textEdit: settings.textEdit
        property alias autosave: settings.autosave
        property alias autoReload: settings.autoReload
        property alias loupeShape: settings.loupeShape
        property alias loupeMagnification: settings.loupeMagnification
        property alias exportFormat: settings.exportFormat
        property alias printAnnotations: settings.printAnnotations
        property alias printNotesInMargin: settings.printNotesInMargin
        property alias printer: settings.printer
    }
}
