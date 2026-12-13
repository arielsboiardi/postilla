// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtCore
import Postilla

ApplicationWindow {
    id: window

    /// Set from the command line.
    property url initialFile

    readonly property DocumentPane currentPane: workspace.currentIndex >= 0
        ? panes.itemAt(workspace.currentIndex) : null

    width: 1200
    height: 800
    // As narrow as a document allows (the sidebar steps aside to get there): two windows
    // fit side by side.
    minimumWidth: 600
    minimumHeight: 520
    visible: true
    color: Theme.canvas
    title: workspace.currentDocument ? workspace.currentDocument.fileName : "Postilla"
    // On macOS the tabs share the title bar, beside the window buttons.
    // Elsewhere WindowFrame takes over the title bar, or, trying that on a Mac, the window
    // is frameless.
    flags: Platform.isMac ? (Qt.Window | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint)
         : Qt.platform.os === "osx" ? (Qt.Window | Qt.FramelessWindowHint) : Qt.Window

    // Windows and Linux: the tab bar replaces the system's title bar.
    WindowFrame { id: windowFrame }

    Workspace {
        id: workspace
        onOpenFailed: (title, message) => window.alert({ message: title, informative: message,
                                                          buttons: [qsTr("OK")], cancelIndex: 0, warning: true }, () => {})
    }

    function openFile() { openDialog.open() }

    Repeater {
        id: panes
        model: workspace
        DocumentPane {
            required property int index
            // The content area, not the window: on macOS it starts below the title bar.
            width: parent.width
            height: parent.height
            topInset: tabBar.height
            visible: index === workspace.currentIndex
        }
    }

    HomeView {
        id: home
        anchors.fill: parent
        anchors.topMargin: tabBar.height
        visible: workspace.currentIndex === -1
        workspace: workspace
        onOpenRequested: window.openFile()
        onVisibleChanged: if (visible) focusSearch()
    }

    TabBar {
        id: tabBar
        objectName: "tabBar"
        width: parent.width
        workspace: workspace
        leadingInset: Platform.isMac ? 84 : 8
        showsMenuButton: !Platform.isMac && !AppSettings.showsMenuBar
        showsMenuBar: !Platform.isMac && AppSettings.showsMenuBar
        frame: windowFrame
        // The page overview and a document still opening sit on the plain canvas.
        readonly property bool onPages: window.currentPane !== null && window.currentPane.ready
                                        && !window.currentPane.overviewVisible
        documentFill: onPages ? Theme.documentCanvas : Theme.canvas
        documentForeground: onPages ? Theme.documentText : Theme.text
        onOpenRequested: window.openFile()
        onMenuRequested: item => window.showAppMenu(item)
        onCloseRequested: index => window.closeTab(index)
    }

    DropArea {
        anchors.fill: parent
        // The page overview takes files dropped on it: their pages go into the document.
        enabled: !(window.currentPane && window.currentPane.overviewVisible)
        onDropped: drop => {
            if (!drop.hasUrls)
                return
            for (const url of drop.urls)
                workspace.open(url)
        }
    }

    FileDialog {
        id: openDialog
        title: qsTr("Open PDF")
        nameFilters: [qsTr("PDF documents (*.pdf)"), qsTr("All files (*)")]
        fileMode: FileDialog.OpenFiles
        onAccepted: {
            for (const file of selectedFiles)
                workspace.open(file)
        }
    }

    DocumentInfoWindow {
        id: documentInfo
        objectName: "documentInfo"
        transientParent: window
        document: workspace.currentDocument
    }
    function showDocumentInfo() {
        documentInfo.show()
        documentInfo.raise()
        documentInfo.requestActivate()
    }


    // ---- Alerts -------------------------------------------------------------------
    // The system's own alert on macOS (as the Apple app), the app's own elsewhere.
    // options: { message, informative, buttons, cancelIndex, warning, commandDIndex };
    // `done` gets the index of the button clicked.
    function alert(options, done) {
        if (Platform.nativeAlerts) {
            const index = Platform.alert(options.message, options.informative || "", options.buttons,
                                         !!options.warning, options.commandDIndex !== undefined ? options.commandDIndex : -1)
            Qt.callLater(() => done(index))
        } else {
            alertDialog.show(options, done)
        }
    }
    AlertDialog { id: alertDialog; objectName: "alertDialog" }

    // ---- Saving -------------------------------------------------------------------
    // Without autosave, changes wait for Save; closing a tab or quitting asks about them.
    // Signed files always ask: saving breaks the signatures.

    /// Whether closing `doc` must ask first (otherwise it saves on its own, or has nothing).
    /// The file on disk is looked at now: if another app has just saved it, nothing is
    /// written over it without asking, even with autosave.
    function needsAsking(doc) {
        return doc !== null && doc.modified
            && (doc.untitled || !doc.autosave || doc.protectsSignatures || doc.changedOnDisk
                || doc.differsFromDisk || doc.fileChangedSinceRead())
    }

    function closeTab(index) {
        const doc = workspace.documentAt(index)
        if (!needsAsking(doc))
            return workspace.close(index)
        workspace.currentIndex = index
        askToSave(doc, () => workspace.close(workspace.indexOfDocument(doc)), () => {})
    }

    /// Asks Save / Don't Save / Cancel about `doc`; `proceed` runs unless cancelled
    /// (or the save failed).
    function askToSave(doc, proceed, cancelled) {
        if (doc.untitled)
            return askToSaveUntitled(doc, proceed, cancelled)
        const theirs = doc.changedOnDisk || doc.differsFromDisk || doc.fileChangedSinceRead()
        const informative = doc.protectsSignatures
            ? qsTr("This document is digitally signed. Saving changes makes its signatures invalid.")
            : theirs && !doc.edited
            ? qsTr("Saving replaces the file's version with the one shown here; a copy keeps both. Don't Save keeps the file as the other app saved it.")
            : theirs
            ? qsTr("Another app changed the file too. Saving replaces its version with yours; a copy keeps both.")
            : qsTr("Your changes will be lost if you don't save them.")
        // When another app changed the file too, a copy keeps both versions.
        const save = doc.protectsSignatures ? qsTr("Save Anyway") : qsTr("Save")
        const copy = qsTr("Save a Copy…")
        const dontSave = qsTr("Don't Save")
        const buttons = theirs ? [save, copy, dontSave, qsTr("Cancel")] : [save, dontSave, qsTr("Cancel")]
        alert({
            message: theirs && !doc.edited
                ? qsTr("“%1” was changed by another app. Do you want to save the version shown here?").arg(doc.fileName)
                : qsTr("Do you want to save the changes you made to “%1”?").arg(doc.fileName),
            informative: informative,
            buttons: buttons,
            cancelIndex: buttons.length - 1,
            commandDIndex: buttons.indexOf(dontSave),
            warning: doc.protectsSignatures
        }, index => {
            const chosen = buttons[index]
            if (chosen === save && doc.save())
                proceed()
            else if (chosen === copy)
                saveDocumentAs(doc, true, saved => saved ? proceed() : cancelled())
            else if (chosen === dontSave)
                proceed()
            else
                cancelled()
        })
    }

    /// Closing an untitled document: Save… / Don't Save / Cancel.
    function askToSaveUntitled(doc, proceed, cancelled) {
        const buttons = [qsTr("Save…"), qsTr("Don't Save"), qsTr("Cancel")]
        alert({
            message: qsTr("Do you want to save “%1”?").arg(doc.fileName),
            informative: qsTr("It hasn't been saved to a file yet. If you don't save it, it will be lost."),
            buttons: buttons,
            cancelIndex: 2,
            commandDIndex: 1
        }, index => {
            if (index === 0)
                saveDocumentAs(doc, false, saved => saved ? proceed() : cancelled())
            else if (index === 1)
                proceed()
            else
                cancelled()
        })
    }

    /// Opens copies of `pages` of `doc` as a new, untitled document, in Page Overview.
    function newDocumentFromPages(doc, pages) {
        if (!workspace.openPages(doc, pages))
            return
        Qt.callLater(() => { if (window.currentPane) window.currentPane.overviewVisible = true })
    }

    /// File ▸ Save. A signed file asks first; an untitled one asks where to save it.
    function saveDocument(doc) {
        if (!doc || !doc.modified)
            return
        if (doc.untitled)
            return saveDocumentAs(doc, false)
        if (!doc.protectsSignatures)
            return doc.save()
        alert({
            message: qsTr("Save changes to “%1”?").arg(doc.fileName),
            informative: qsTr("This document is digitally signed. Saving changes makes its signatures invalid, so they aren't saved automatically."),
            buttons: [qsTr("Save Anyway"), qsTr("Cancel")],
            cancelIndex: 1,
            warning: true
        }, index => { if (index === 0) doc.save() })
    }

    /// File ▸ Save As… (the document moves to the new file) or Save a Copy… (it stays).
    /// `finished`, if given, learns whether the file was written.
    function saveDocumentAs(doc, copy, finished) {
        if (!doc)
            return
        saveDialog.document = doc
        saveDialog.copy = copy
        saveDialog.finished = finished || null
        const path = doc.filePath
        const folder = doc.untitled ? StandardPaths.writableLocation(StandardPaths.DocumentsLocation).toString()
                                      .replace(/^file:\/\//, "")
                                    : path.substring(0, Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\")))
        saveDialog.currentFolder = Platform.fileUrl(folder)
        saveDialog.selectedFile = Platform.fileUrl(folder + "/" + doc.fileName + (copy ? qsTr(" copy") : "") + ".pdf")
        saveDialog.open()
    }

    FileDialog {
        id: saveDialog
        property PdfDocument document
        property bool copy: false
        property var finished: null
        title: copy ? qsTr("Save a Copy") : qsTr("Save As")
        fileMode: FileDialog.SaveFile
        defaultSuffix: "pdf"
        nameFilters: [qsTr("PDF documents (*.pdf)")]
        onAccepted: {
            const saved = copy ? document.saveCopy(selectedFile) : document.saveAs(selectedFile)
            if (finished)
                finished(saved)
        }
        onRejected: if (finished) finished(false)
    }

    // File ▸ Export Annotations: a proof (PDF with notes in the margin) or Markdown, as
    // the format chosen (or the name's extension) says.
    function exportAnnotations(doc) {
        if (!doc)
            return
        exportDialog.document = doc
        const path = doc.filePath
        const folder = doc.untitled ? StandardPaths.writableLocation(StandardPaths.DocumentsLocation).toString()
                                      .replace(/^file:\/\//, "")
                                    : path.substring(0, Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\")))
        const markdown = AppSettings.exportFormat === "markdown"
        exportDialog.currentFolder = Platform.fileUrl(folder)
        exportDialog.selectedNameFilter.index = markdown ? 1 : 0
        exportDialog.selectedFile = Platform.fileUrl(folder + "/" + doc.fileName + qsTr(" annotations")
                                                     + (markdown ? ".md" : ".pdf"))
        exportDialog.open()
    }

    FileDialog {
        id: exportDialog
        property PdfDocument document
        title: qsTr("Export Annotations")
        fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("PDF with notes in margin (*.pdf)"), qsTr("Markdown (*.md)")]
        defaultSuffix: selectedNameFilter.index === 1 ? "md" : "pdf"
        onAccepted: {
            const name = selectedFile.toString().toLowerCase()
            const markdown = name.endsWith(".md") || name.endsWith(".markdown")
                || (!name.endsWith(".pdf") && selectedNameFilter.index === 1)
            AppSettings.exportFormat = markdown ? "markdown" : "pdf"
            document.exportAnnotations(selectedFile, markdown ? "markdown" : "pdf")
        }
    }

    // File ▸ Print: the app's print dialog; Save as PDF there then asks where.
    function printDocument(doc) {
        if (doc)
            printDialog.show(doc)
    }

    PrintDialog {
        id: printDialog
        objectName: "printDialog"
        onAccepted: (options, toPdf) => {
            if (!toPdf) {
                document.print(options)
                return
            }
            const path = document.filePath
            const folder = document.untitled ? StandardPaths.writableLocation(StandardPaths.DocumentsLocation).toString()
                                               .replace(/^file:\/\//, "")
                                             : path.substring(0, Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\")))
            printPdfDialog.document = document
            printPdfDialog.printOptions = options
            printPdfDialog.currentFolder = Platform.fileUrl(folder)
            printPdfDialog.selectedFile = Platform.fileUrl(folder + "/" + document.fileName
                + (options.notesInMargin ? qsTr(" annotations") : "") + ".pdf")
            printPdfDialog.open()
        }
    }

    FileDialog {
        id: printPdfDialog
        property PdfDocument document
        property var printOptions: ({})
        title: qsTr("Save as PDF")
        fileMode: FileDialog.SaveFile
        defaultSuffix: "pdf"
        nameFilters: [qsTr("PDF documents (*.pdf)")]
        onAccepted: document.print(Object.assign({ file: selectedFile }, printOptions))
    }

    PreferencesWindow {
        id: preferencesWindow
        objectName: "preferences"
        transientParent: window
    }
    function showPreferences() {
        preferencesWindow.show()
        preferencesWindow.raise()
        preferencesWindow.requestActivate()
    }

    // ---- Presentation -------------------------------------------------------------
    // View ▸ Start Presentation: the document full screen, from the current page, on this
    // window's screen. Afterwards the editor shows the page presented last (a jump Back
    // can undo).

    /// The pane being presented.
    property DocumentPane presentedPane: null

    function startPresentation() {
        const pane = currentPane
        if (presentation.active || !pane || !pane.ready || pane.document.pageCount === 0)
            return
        // What is being drawn or typed is finished first, so it shows in the presentation.
        pane.view.finishLine()
        pane.view.closeNote()
        pane.view.endTextEdit(false)
        pane.view.linkHovered(-1, -1)
        presentedPane = pane
        presentation.start(pane.document, pane.view.currentPage, window.screen)
    }

    Presentation {
        id: presentation
        objectName: "presentation"
        onEnded: page => {
            const pane = window.presentedPane
            window.presentedPane = null
            window.requestActivate()
            if (!pane || !pane.ready)
                return
            if (page !== pane.view.currentPage)
                pane.view.jumpTo(page)
            pane.view.forceActiveFocus()
        }
    }

    /// Set once every unsaved document has been asked about, so the window may close.
    property bool closeConfirmed: false

    // Quitting or closing the window: asks about each document with unsaved changes in
    // turn; Cancel on any of them keeps the window open.
    onClosing: close => {
        if (closeConfirmed)
            return
        const pending = []
        for (let i = 0; i < workspace.count; ++i) {
            const doc = workspace.documentAt(i)
            if (needsAsking(doc))
                pending.push(doc)
        }
        if (pending.length === 0)
            return
        close.accepted = false
        const askNext = () => {
            const doc = pending.shift()
            if (!doc) {
                closeConfirmed = true
                window.close()
                return
            }
            workspace.currentIndex = workspace.indexOfDocument(doc)
            askToSave(doc, askNext, () => {})
        }
        askNext()
    }

    // ---- Commands -----------------------------------------------------------------
    readonly property bool hasDocument: currentPane !== null && currentPane.ready

    AppActions {
        id: actions
        objectName: "actions"
        window: window
        workspace: workspace
    }
    AppMenus {
        id: appMenus
        actions: actions
        workspace: workspace
    }

    // macOS: the menu bar. Elsewhere: the ≡ menu at the end of the tab bar, or, with
    // Show Menu Bar, a menu bar above the tabs. That one has its own copy of the menus
    // (same actions): Qt's menus don't move cleanly from one to the other.
    menuBar: Platform.isMac ? macMenuBar : null
    MenuBar { id: macMenuBar; visible: Platform.isMac }
    Menu { id: appMenu }
    AppMenus {
        id: barMenus
        actions: actions
        workspace: workspace
    }
    ToolTipStyle {}

    Component.onCompleted: {
        windowFrame.setup(window, tabBar)
        for (const menu of appMenus.menus)
            (Platform.isMac ? macMenuBar : appMenu).addMenu(menu)
        if (!Platform.isMac)
            for (const menu of barMenus.menus)
                tabBar.menuBar.addMenu(menu)
        workspace.restoreSession()
        if (initialFile.toString() !== "")
            workspace.open(initialFile)
    }
    function showAppMenu(item) { appMenu.popup(item, 0, item.height + 4) }

    // Shortcuts that aren't menu commands.
    Shortcut {
        sequence: "Ctrl+="
        enabled: window.hasDocument
        onActivated: window.currentPane.view.zoomBy(1.25)
    }
    // Esc hides the loupe first (as in the Apple app), then clears the text selection.
    // The page overview handles its own Esc.
    Shortcut {
        sequence: "Esc"
        enabled: window.hasDocument && (window.currentPane.loupeVisible
                 || (window.currentPane.view.selection.hasSelection && !window.currentPane.overviewVisible))
        onActivated: {
            if (window.currentPane.loupeVisible)
                window.currentPane.loupeVisible = false
            else
                window.currentPane.view.selection.clear()
        }
    }
}
