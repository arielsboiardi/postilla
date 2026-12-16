// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import Postilla

// One open document: the pages fill the pane and run up under the tab bar; the toolbar
// and the sidebar float over them. Holds the document's editing state (mode, tool,
// sidebar), the counterpart of EditorState in the Apple app.
Item {
    id: pane

    required property PdfDocument document
    /// Height of the tab bar above, which the pages scroll under.
    property real topInset: 52

    readonly property alias view: pages
    readonly property alias pageOverview: overview

    Binding {
        target: pane.document
        property: "autosave"
        value: AppSettings.autosave
    }
    Binding {
        target: pane.document
        property: "autoReload"
        value: AppSettings.autoReload
    }

    // ---- Editing state --------------------------------------------------------
    /// Which mode's tools are open: "view" (none: reading), "annotate" or "sign" (Fill &
    /// Sign). Select and Hand work in all three.
    property string mode: "view"
    property string tool: "select"
    property string lastViewTool: "select"
    property bool sidebarVisible: true
    property string sidebarTab: "pages"
    property bool overviewVisible: false
    property bool loupeVisible: false

    readonly property var annotateTools: [
        { id: "highlight", title: qsTr("Highlight"), icon: "highlighter" },
        { id: "underline", title: qsTr("Underline"), icon: "underline" },
        { id: "strikeOut", title: qsTr("Proofreading"), icon: "strikethrough" },
        { id: "ink", title: qsTr("Pen"), icon: "pencil" },
        { id: "note", title: qsTr("Note"), icon: "sticky-note" },
        { id: "area", title: qsTr("Area"), icon: "square-dashed" },
        { id: "text", title: qsTr("Text"), icon: "type" }
    ]
    /// Fill & Sign: with none picked, a click fills in form fields. Text and Date make text
    /// boxes (in the Text tool's style); Checkmark, Cross, Signature, Stamp and Image place
    /// stamps (see DocumentView).
    readonly property var signTools: [
        { id: "formText", title: qsTr("Text"), icon: "text-cursor-input" },
        { id: "signature", title: qsTr("Signature"), icon: "signature", shortcut: 8 },
        { id: "date", title: qsTr("Date"), icon: "calendar" },
        { id: "check", title: qsTr("Checkmark"), icon: "square-check" },
        { id: "cross", title: qsTr("Cross"), icon: "square-x" },
        { id: "stamp", title: qsTr("Stamp"), icon: "stamp", shortcut: 9 },
        { id: "image", title: qsTr("Image"), icon: "image" }
    ]

    function isAnnotateTool(id) { return annotateTools.some(t => t.id === id) }
    function isSignTool(id) { return signTools.some(t => t.id === id) }
    /// The mode a tool belongs to.
    function modeOf(id) { return isAnnotateTool(id) ? "annotate" : isSignTool(id) ? "sign" : "view" }
    function toolTitle(id) {
        if (id === "insertText")
            return qsTr("Insert Text")
        const found = annotateTools.concat(signTools).find(t => t.id === id)
        return found ? found.title : ""
    }

    /// Tools open their mode; picking the active annotation or signing tool again puts it
    /// down (Select, in the same mode). Select and Hand keep the mode open.
    function selectTool(id) {
        const toolMode = modeOf(id)
        if (toolMode === "view") {
            tool = id
            lastViewTool = id
        } else if (tool === id) {
            tool = "select"
        } else {
            tool = id
            mode = toolMode
        }
    }

    function setMode(newMode) {
        if (newMode === mode)
            return
        mode = newMode
        if (newMode === "view")
            tool = lastViewTool
        else if (modeOf(tool) !== newMode)
            tool = "select"
    }

    /// The sidebar button and its command: hides the sidebar, or shows it, widening the
    /// window when it's too narrow to hold it.
    function toggleSidebar() {
        if (sidebarVisible && sidebarFits)
            sidebarVisible = false
        else
            showSidebar()
    }

    function showSidebar() {
        sidebarVisible = true
        const window = pane.Window.window
        if (sidebarFits || !window || window.visibility === Window.Maximized
                || window.visibility === Window.FullScreen)
            return
        // Wider by what's missing, kept on the screen: moved left if it would run off the
        // right edge, as wide as the screen at most.
        const left = window.screen ? window.screen.virtualX : 0
        const right = left + (window.screen ? window.screen.desktopAvailableWidth : window.width)
        window.width = Math.min(window.width + Math.ceil(widthForSidebar - width), right - left)
        if (window.x + window.width > right)
            window.x = Math.max(left, right - window.width)
    }

    function showSearch() {
        overviewVisible = false
        showSidebar()
        sidebarTab = "search"
        Qt.callLater(sidebar.focusSearch)
    }

    // ---- Layout ---------------------------------------------------------------
    readonly property bool ready: document.status === PdfDocument.Ready
    /// The narrowest page column, and so the narrowest window: room for the tightest
    /// toolbar with a mode's tools open.
    readonly property real minimumPageColumn: 600
    /// The width the sidebar needs: its narrowest beside the narrowest page column.
    readonly property real widthForSidebar: 2 * Theme.islandMargin + AppSettings.sidebarMinWidth + minimumPageColumn
    /// Narrower, the sidebar steps aside without `sidebarVisible` changing, and comes back
    /// as the window widens.
    readonly property bool sidebarFits: width === 0 || width >= widthForSidebar
    readonly property real sidebarMaxWidth: Math.max(AppSettings.sidebarMinWidth,
        Math.min(AppSettings.sidebarMaxWidth, width - minimumPageColumn - 2 * Theme.islandMargin))
    readonly property real sidebarWidth: Math.max(AppSettings.sidebarMinWidth,
        Math.min(sidebarMaxWidth, resizer.dragging ? resizer.liveWidth : AppSettings.sidebarWidth))
    readonly property bool sidebarShown: sidebarVisible && sidebarFits && !overviewVisible && ready
    /// What the sidebar and its gap take from the left of the pane.
    readonly property real sidebarSpace: sidebarShown ? Theme.islandMargin + sidebarWidth + Theme.islandMargin : 0

    Rectangle {
        anchors.fill: parent
        color: pane.ready ? Theme.documentCanvas : Theme.canvas
    }

    DocumentView {
        id: pages
        objectName: "pages"
        anchors.fill: parent
        document: pane.document
        visible: pane.ready
        chromeInset: pane.topInset + topBar.height
        // With a mode open the format bar's room is always there, so that pages scrolled
        // into it don't jump as tools change.
        extraTopScroll: topBar.openModeReach
                        + (pane.mode !== "view" || formatBar.shown ? 6 + formatBar.height : 0)
        leftInset: pane.sidebarSpace
        tool: pane.tool
        signing: pane.mode === "sign"
        requestedLayout: AppSettings.pageLayout
        loupeEnabled: pane.loupeVisible
        handSelectsText: AppSettings.handSelectsText
        handSelectsAnnotations: AppSettings.handSelectsAnnotations
    }

    // Ctrl + wheel (⌘ + wheel on macOS) zooms. A layer above the pages, outside the list,
    // so it takes the wheel event before the list can scroll with it too. It only takes
    // wheel events with the modifier; everything else passes through.
    Item {
        anchors.fill: pages
        visible: pane.ready
        WheelHandler {
            acceptedModifiers: Qt.ControlModifier
            // Trackpads too: macOS reports trackpad and Magic Mouse scrolling as a touchpad.
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            target: null
            onWheel: event => pages.wheelZoom(event, point.position)
        }
        // Trying the Windows/Linux behaviour on a Mac (POSTILLA_PLATFORM=other): the Ctrl
        // key zooms too, as it would there. (Qt calls the Mac's Ctrl key "Meta".)
        WheelHandler {
            enabled: !Platform.isMac && Qt.platform.os === "osx"
            acceptedModifiers: Qt.MetaModifier
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            target: null
            onWheel: event => pages.wheelZoom(event, point.position)
        }
    }

    BarFade {
        base: Theme.documentCanvas
        y: pane.topInset
        width: parent.width
        height: topBar.height + 3
        visible: pane.ready
    }

    PageOverview {
        id: overview
        objectName: "overview"
        y: pane.topInset
        width: parent.width
        height: parent.height - y
        topInset: topBar.height
        visible: pane.overviewVisible && pane.ready
        document: pane.document
        view: pages
        onCloseRequested: {
            pane.overviewVisible = false
            pages.forceActiveFocus()
        }
    }

    TopBar {
        id: topBar
        y: pane.topInset
        x: pane.sidebarShown ? pane.sidebarSpace : Theme.islandMargin
        width: parent.width - x - Theme.islandMargin
        pane: pane
        visible: pane.ready
    }

    // The format bar: the settings of the selected line or area, or of the Pen or the
    // Area tool, under the toolbar, centred over the pages.
    FormatBar {
        id: formatBar
        objectName: "formatBar"
        pane: pane
        y: pane.topInset + topBar.middleBottom + 6
        x: topBar.x + Math.max(0, (topBar.width - width) / 2)
        visible: pane.ready && !pane.overviewVisible && shown
    }

    // The page number, in the bottom-right corner.
    PageIsland {
        id: pageIsland
        objectName: "pageIsland"
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Theme.islandMargin
        view: pages
        document: pane.document
        visible: pane.ready && !pane.overviewVisible
        overPage: {
            pages.contentX; pages.contentY; pages.zoom; pages.width; pages.height; pages.leftInset
            return pages.pageCovers(Qt.rect(x - 10, y - 10, width + 20, height + 20))
        }
    }

    // Back and Forward, in the bottom-left corner beside the sidebar: after a jump, until
    // reading goes on (the shortcuts work all the time). They fade in and out rather than pop.
    Island {
        id: historyIsland
        objectName: "historyIsland"
        x: pane.sidebarShown ? pane.sidebarSpace : Theme.islandMargin
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.islandMargin
        height: 44
        padding: 6
        visible: pane.ready && !pane.overviewVisible && opacity > 0
        opacity: pages.showsHistoryButtons ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: pages.showsHistoryButtons ? 250 : 800; easing.type: Easing.InOutQuad } }

        ChromeButton {
            objectName: "backButton"
            iconName: "chevron-left"
            enabled: pages.canGoBack
            tip: Shortcuts.tip(qsTr("Back"), Shortcuts.back)
            onClicked: pages.goBack()
        }
        ChromeButton {
            iconName: "chevron-right"
            enabled: pages.canGoForward
            tip: Shortcuts.tip(qsTr("Forward"), Shortcuts.forward)
            onClicked: pages.goForward()
        }
    }

    Sidebar {
        id: sidebar
        x: Theme.islandMargin
        y: pane.topInset + 12
        width: pane.sidebarWidth
        height: parent.height - y - Theme.islandMargin
        pane: pane
        visible: pane.sidebarShown
        opacity: resizer.dragging && resizer.liveWidth < AppSettings.sidebarCollapseBelow ? 0.45 : 1
    }

    // The gap right of the sidebar: drag to resize, narrow to close, double-click to reset.
    MouseArea {
        id: resizer
        property bool dragging: false
        property real liveWidth: AppSettings.sidebarWidth
        property real startX: 0
        property real startWidth: 0

        x: sidebar.x + sidebar.width
        y: sidebar.y
        width: Theme.islandMargin
        height: sidebar.height
        visible: pane.sidebarShown
        cursorShape: Qt.SplitHCursor
        hoverEnabled: true
        preventStealing: true

        onPressed: mouse => {
            startX = mapToItem(pane, mouse.x, 0).x
            startWidth = pane.sidebarWidth
            liveWidth = startWidth
            dragging = true
        }
        onPositionChanged: mouse => {
            if (dragging)
                liveWidth = startWidth + mapToItem(pane, mouse.x, 0).x - startX
        }
        onReleased: {
            dragging = false
            if (liveWidth < AppSettings.sidebarCollapseBelow) {
                pane.sidebarVisible = false
                AppSettings.sidebarWidth = AppSettings.sidebarStandardWidth
            } else {
                AppSettings.sidebarWidth = Math.max(AppSettings.sidebarMinWidth, Math.min(pane.sidebarMaxWidth, liveWidth))
            }
        }
        onDoubleClicked: AppSettings.sidebarWidth = AppSettings.sidebarStandardWidth
    }

    UnlockView {
        anchors.fill: parent
        anchors.topMargin: pane.topInset
        visible: pane.document.status === PdfDocument.NeedsPassword
        document: pane.document
        onVisibleChanged: if (visible) focusField()
    }

    /// The user closed the bar offering to turn form fields on (for this document, while
    /// it's open).
    property bool formFieldsBarDismissed: false

    // A document with form fields opens with them off, as a static page (see
    // PdfDocument.formFieldsEnabled): this offers to turn them on. Annotate ▸ Fill In Form
    // Fields does it too. Above the bar for a file changed on disk, when both show.
    Island {
        id: formFieldsBar
        objectName: "formFieldsBar"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 20 + (changedOnDisk.visible ? changedOnDisk.height + 8 : 0)
        padding: 10
        visible: pane.ready && pane.document.hasFormFields && !pane.document.formFieldsEnabled
                 && !pane.formFieldsBarDismissed
        z: 1
        Icon { name: "text-cursor-input"; color: Theme.accent; anchors.verticalCenter: parent.verticalCenter }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            rightPadding: 6
            text: qsTr("This document has form fields.")
            font.pixelSize: Theme.smallFontSize
            color: Theme.text
        }
        ChromeButton {
            objectName: "fillInFormFields"
            text: qsTr("Fill In")
            active: true
            tip: qsTr("Turn on the form fields, to type in them, tick boxes and sign")
            onClicked: pane.document.formFieldsEnabled = true
        }
        ChromeButton {
            objectName: "notNowFormFields"
            text: qsTr("Not Now")
            tip: qsTr("Keep the form as a static page (Annotate ▸ Fill In Form Fields turns the fields on)")
            onClicked: pane.formFieldsBarDismissed = true
        }
    }

    // The file changed on disk and wasn't read again on its own (automatic reloading is
    // off, or there are changes here not yet saved): read it again, or keep the version here.
    Island {
        id: changedOnDisk
        objectName: "changedOnDisk"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 20
        padding: 10
        visible: pane.document.changedOnDisk
        z: 1
        Icon { name: "triangle-alert"; color: Theme.danger; anchors.verticalCenter: parent.verticalCenter }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            rightPadding: 6
            text: pane.document.edited ? qsTr("This file was changed by another app.")
                                         : qsTr("“%1” was changed by another app.").arg(pane.document.fileName)
            font.pixelSize: Theme.smallFontSize
            color: Theme.text
        }
        ChromeButton {
            objectName: "useFileVersion"
            text: pane.document.edited ? qsTr("Use Theirs") : qsTr("Reload")
            active: !pane.document.edited
            tip: pane.document.edited ? qsTr("Read the file again, dropping your latest changes")
                                        : qsTr("Read the file again")
            onClicked: pane.document.reload()
        }
        ChromeButton {
            objectName: "keepMyVersion"
            text: pane.document.edited ? qsTr("Keep Mine") : qsTr("Ignore")
            active: pane.document.edited
            tip: pane.document.edited ? qsTr("Keep your version; saving writes it over theirs")
                                        : qsTr("Keep showing this version")
            onClicked: pane.document.keepChanges()
        }
    }

    // Shown for a while when the file can't be saved.
    Island {
        id: saveError
        objectName: "saveError"
        property string message
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 20
        padding: 10
        visible: message !== ""
        Icon { name: "triangle-alert"; color: Theme.danger; anchors.verticalCenter: parent.verticalCenter }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: qsTr("Your changes couldn't be saved: %1").arg(saveError.message)
            font.pixelSize: Theme.smallFontSize
            color: Theme.text
        }
        ChromeButton {
            iconName: "x"
            tip: qsTr("Dismiss")
            onClicked: saveError.message = ""
        }
        Timer {
            id: saveErrorTimer
            interval: 8000
            onTriggered: saveError.message = ""
        }
    }

    Connections {
        target: pane.document
        function onSaveFailed(error) {
            saveError.message = error
            saveErrorTimer.restart()
        }
        function onSourceChanged() { pane.formFieldsBarDismissed = false }
        function onStatusChanged() {
            if (pane.document.status === PdfDocument.Ready)
                Qt.callLater(pane.showFromLastPosition)
        }
    }
    Component.onCompleted: if (ready) Qt.callLater(pane.showFromLastPosition)

    // ---- Reading position -----------------------------------------------------
    // A file opens where it was last being read (see ReadingPositions).

    readonly property bool keepsPosition: ready && !document.untitled
    /// False until the document has been shown at its kept position, so the scrolling
    /// that does it isn't taken for reading.
    property bool positionShown: false

    function showFromLastPosition() {
        pages.showFromStart()
        const position = keepsPosition ? ReadingPositions.position(document.source) : null
        if (position && (position.page > 0 || position.y > 0))
            pages.goTo(Math.min(position.page, pages.pageCount - 1), position.y)
        positionShown = true
    }

    function keepPosition() {
        if (keepsPosition && positionShown && pages.pageCount > 0) {
            const position = pages.readingPosition()
            ReadingPositions.setPosition(document.source, position.page, position.y)
        }
    }

    Timer {
        id: keepPositionTimer
        interval: 800
        onTriggered: pane.keepPosition()
    }
    Connections {
        target: pages
        function onContentYChanged() { if (pane.positionShown) keepPositionTimer.restart() }
    }
    // Closing the tab: the last scroll may still be waiting on the timer.
    Component.onDestruction: if (keepPositionTimer.running) keepPosition()
}
