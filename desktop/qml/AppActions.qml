// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// The app's commands, with their shortcuts: shown in the menus (the menu bar on macOS,
// the ≡ menu elsewhere), and their shortcuts work whether or not a menu is open.
QtObject {
    id: actions

    required property ApplicationWindow window
    required property Workspace workspace
    readonly property DocumentPane pane: window.currentPane
    readonly property bool hasDocument: pane !== null && pane.ready
    readonly property DocumentView view: hasDocument ? pane.view : null

    // ---- File -------------------------------------------------------------------
    property Action open: Action {
        text: qsTr("Open…")
        shortcut: StandardKey.Open
        onTriggered: actions.window.openFile()
    }
    property Action closeTab: Action {
        text: actions.workspace.currentIndex >= 0 ? qsTr("Close Tab") : qsTr("Close Window")
        shortcut: "Ctrl+W"
        onTriggered: actions.workspace.currentIndex >= 0
                     ? actions.window.closeTab(actions.workspace.currentIndex) : actions.window.close()
    }
    property Action save: Action {
        text: qsTr("Save")
        shortcut: StandardKey.Save
        enabled: actions.hasDocument && actions.pane.document.modified
        onTriggered: actions.window.saveDocument(actions.pane.document)
    }
    property Action saveAs: Action {
        text: qsTr("Save As…")
        shortcut: Shortcuts.saveAs
        enabled: actions.hasDocument
        onTriggered: actions.window.saveDocumentAs(actions.pane.document, false)
    }
    property Action saveCopy: Action {
        text: qsTr("Save a Copy…")
        shortcut: Shortcuts.optionCommand("Shift+S")
        enabled: actions.hasDocument
        onTriggered: actions.window.saveDocumentAs(actions.pane.document, true)
    }
    property Action printDocument: Action {
        text: qsTr("Print…")
        shortcut: StandardKey.Print
        enabled: actions.hasDocument
        onTriggered: actions.window.printDocument(actions.pane.document)
    }
    property Action exportAnnotations: Action {
        text: qsTr("Export Annotations…")
        shortcut: "Ctrl+Shift+E"
        enabled: actions.hasDocument
        onTriggered: actions.window.exportAnnotations(actions.pane.document)
    }
    property Action preferences: Action {
        // "Settings…" goes to the app menu on macOS.
        text: Platform.isMac ? qsTr("Settings…") : qsTr("Preferences…")
        shortcut: "Ctrl+,"
        onTriggered: actions.window.showPreferences()
    }
    property Action documentInfo: Action {
        text: qsTr("Document Info…")
        shortcut: Shortcuts.documentInfo
        onTriggered: actions.window.showDocumentInfo()
    }
    property Action quit: Action {
        text: qsTr("Quit Postilla")
        shortcut: StandardKey.Quit
        // Through the window, which asks about unsaved changes first.
        onTriggered: actions.window.close()
    }

    // ---- Edit -------------------------------------------------------------------
    readonly property PdfDocument document: hasDocument ? pane.document : null
    /// Text fields keep their own Undo, Redo and Select All.
    readonly property bool typing: actions.window.activeFocusItem !== null
                                   && actions.window.activeFocusItem.hasOwnProperty("cursorPosition")

    property Action undo: Action {
        text: actions.document && actions.document.canUndo && actions.document.undoName !== ""
              ? qsTr("Undo %1").arg(actions.document.undoName) : qsTr("Undo")
        shortcut: StandardKey.Undo
        enabled: actions.document !== null && actions.document.canUndo && !actions.typing
        onTriggered: {
            actions.view.closeNote()
            actions.view.endTextEdit(false)
            actions.document.undo()
        }
    }
    property Action redo: Action {
        text: actions.document && actions.document.canRedo && actions.document.redoName !== ""
              ? qsTr("Redo %1").arg(actions.document.redoName) : qsTr("Redo")
        shortcut: Shortcuts.redo
        enabled: actions.document !== null && actions.document.canRedo && !actions.typing
        onTriggered: {
            actions.view.closeNote()
            actions.view.endTextEdit(false)
            actions.document.redo()
        }
    }
    /// Windows and Linux: Ctrl+Shift+Z redoes too, besides Ctrl+Y.
    property Shortcut redoAlternative: Shortcut {
        sequences: ["Ctrl+Shift+Z"]
        enabled: actions.redo.enabled && !Shortcuts.mac
        onActivated: actions.redo.trigger()
    }
    /// The page overview, while it's showing: Copy, Paste and Select All act on pages.
    readonly property PageOverview shownOverview: hasDocument && pane.overviewVisible ? pane.pageOverview : null
    /// Text fields keep their own Copy, Paste and Select All.
    readonly property bool inTextField: window.activeFocusItem instanceof TextInput
                                        || window.activeFocusItem instanceof TextEdit
    property Action copy: Action {
        text: actions.shownOverview !== null && actions.shownOverview.selection.length > 0
              ? (actions.shownOverview.selection.length > 1 ? qsTr("Copy Pages") : qsTr("Copy Page")) : qsTr("Copy")
        shortcut: StandardKey.Copy
        enabled: !actions.inTextField && (actions.shownOverview !== null ? actions.shownOverview.selection.length > 0
                 : actions.view !== null && actions.view.selection.hasSelection)
        onTriggered: {
            if (actions.shownOverview !== null)
                actions.shownOverview.copyPages(actions.shownOverview.selection)
            else
                actions.view.selection.copy()
        }
    }
    property Action paste: Action {
        text: actions.shownOverview !== null ? qsTr("Paste Pages") : qsTr("Paste")
        shortcut: StandardKey.Paste
        enabled: !actions.inTextField && actions.shownOverview !== null && actions.shownOverview.canEdit
        onTriggered: actions.shownOverview.paste(actions.shownOverview.insertionPoint)
    }
    property Action selectAll: Action {
        text: qsTr("Select All")
        shortcut: StandardKey.SelectAll
        enabled: !actions.inTextField && (actions.shownOverview !== null
                 || (actions.view !== null && actions.window.activeFocusItem === actions.view))
        onTriggered: {
            if (actions.shownOverview !== null)
                actions.shownOverview.selectAll()
            else
                actions.view.selection.selectAll()
        }
    }
    property Action find: Action {
        text: qsTr("Find in Document")
        shortcut: StandardKey.Find
        enabled: actions.hasDocument
        onTriggered: actions.pane.showSearch()
    }

    // ---- View -------------------------------------------------------------------
    property Action sidebar: Action {
        text: qsTr("Toggle Sidebar")
        shortcut: Shortcuts.sidebar
        enabled: actions.hasDocument
        onTriggered: actions.pane.toggleSidebar()
    }
    /// Windows and Linux: the menus in a bar above the tabs, or in the ≡ menu.
    property Action menuBar: Action {
        text: qsTr("Show Menu Bar")
        checkable: true
        checked: AppSettings.showsMenuBar
        onTriggered: AppSettings.showsMenuBar = !AppSettings.showsMenuBar
    }
    property Action overview: Action {
        text: qsTr("Page Overview")
        shortcut: Shortcuts.pageOverview
        checkable: true
        checked: actions.pane !== null && actions.pane.overviewVisible
        enabled: actions.hasDocument
        onTriggered: actions.pane.overviewVisible = !actions.pane.overviewVisible
    }
    property Action back: Action {
        text: qsTr("Back")
        shortcut: Shortcuts.back
        enabled: actions.hasDocument && actions.view.canGoBack
        onTriggered: actions.view.goBack()
    }
    property Action forward: Action {
        text: qsTr("Forward")
        shortcut: Shortcuts.forward
        enabled: actions.hasDocument && actions.view.canGoForward
        onTriggered: actions.view.goForward()
    }
    property Action hand: Action {
        text: qsTr("Hand Tool")
        checkable: true
        checked: actions.pane !== null && actions.pane.tool === "hand"
        enabled: actions.hasDocument
        onTriggered: actions.pane.selectTool("hand")
    }
    property Action loupe: Action {
        text: qsTr("Loupe")
        shortcut: Shortcuts.loupe
        checkable: true
        checked: actions.pane !== null && actions.pane.loupeVisible
        enabled: actions.hasDocument
        onTriggered: actions.pane.loupeVisible = !actions.pane.loupeVisible
    }
    property Action pageColours: Action {
        text: qsTr("Page Colours")
        shortcut: Shortcuts.pageColours
        checkable: true
        checked: AppSettings.pageAppearance !== "normal"
        enabled: actions.hasDocument
        onTriggered: AppSettings.togglePageAppearance()
    }
    property Action presentation: Action {
        text: qsTr("Start Presentation")
        shortcut: Shortcuts.presentation
        enabled: actions.hasDocument && actions.document.pageCount > 0
        onTriggered: actions.window.startPresentation()
    }
    property Action zoomIn: Action {
        text: qsTr("Zoom In")
        shortcut: StandardKey.ZoomIn
        enabled: actions.hasDocument
        onTriggered: actions.view.zoomBy(1.25)
    }
    property Action zoomOut: Action {
        text: qsTr("Zoom Out")
        shortcut: StandardKey.ZoomOut
        enabled: actions.hasDocument
        onTriggered: actions.view.zoomBy(0.8)
    }
    property Action fitWidth: Action {
        text: qsTr("Zoom to Fit")
        shortcut: Shortcuts.fitWidth
        enabled: actions.hasDocument
        onTriggered: actions.view.fitWidth()
    }
    property list<Action> layouts: [
        Action {
            text: qsTr("Single Page")
            shortcut: Shortcuts.layout(1)
            checkable: true
            checked: AppSettings.pageLayout === "single"
            enabled: actions.hasDocument
            onTriggered: AppSettings.pageLayout = "single"
        },
        Action {
            text: qsTr("Two Pages")
            shortcut: Shortcuts.layout(2)
            checkable: true
            checked: AppSettings.pageLayout === "twoUp"
            enabled: actions.hasDocument
            onTriggered: AppSettings.pageLayout = "twoUp"
        },
        Action {
            text: qsTr("Two Pages with Cover")
            shortcut: Shortcuts.layout(3)
            checkable: true
            checked: AppSettings.pageLayout === "twoUpCover"
            enabled: actions.hasDocument
            onTriggered: AppSettings.pageLayout = "twoUpCover"
        }
    ]

    // ---- Annotate ---------------------------------------------------------------
    property Action annotate: Action {
        text: actions.pane !== null && actions.pane.mode === "annotate" ? qsTr("Stop Annotating") : qsTr("Start Annotating")
        shortcut: Shortcuts.annotate
        enabled: actions.hasDocument
        onTriggered: actions.pane.setMode(actions.pane.mode === "annotate" ? "view" : "annotate")
    }
    /// Turns the document's form fields on or off (it opens with them off: see
    /// PdfDocument.formFieldsEnabled).
    property Action fillInFormFields: Action {
        text: qsTr("Fill In Form Fields")
        checkable: true
        checked: actions.hasDocument && actions.pane.document.formFieldsEnabled
        enabled: actions.hasDocument && actions.pane.document.hasFormFields
        onTriggered: actions.pane.document.formFieldsEnabled = !actions.pane.document.formFieldsEnabled
    }
    /// The tools: Annotate's (0–6), Signature (7) and Stamp (8), then Fill & Sign's others:
    /// Text (9), Date (10), Checkmark (11), Cross (12) and Image (13).
    property list<Action> tools: [
        Action {
            text: qsTr("Highlight")
            shortcut: Shortcuts.tool(1)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "highlight"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("highlight")
        },
        Action {
            text: qsTr("Underline")
            shortcut: Shortcuts.tool(2)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "underline"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("underline")
        },
        Action {
            text: qsTr("Proofreading")
            shortcut: Shortcuts.tool(3)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "strikeOut"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("strikeOut")
        },
        Action {
            text: qsTr("Pen")
            shortcut: Shortcuts.tool(4)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "ink"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("ink")
        },
        Action {
            text: qsTr("Note")
            shortcut: Shortcuts.tool(5)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "note"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("note")
        },
        Action {
            text: qsTr("Area")
            shortcut: Shortcuts.tool(6)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "area"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("area")
        },
        Action {
            text: qsTr("Text")
            shortcut: Shortcuts.tool(7)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "text"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("text")
        },
        Action {
            text: qsTr("Signature")
            shortcut: Shortcuts.tool(8)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "signature"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("signature")
        },
        Action {
            text: qsTr("Stamp")
            shortcut: Shortcuts.tool(9)
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "stamp"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("stamp")
        },
        Action {
            text: qsTr("Text")
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "formText"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("formText")
        },
        Action {
            text: qsTr("Date")
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "date"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("date")
        },
        Action {
            text: qsTr("Checkmark")
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "check"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("check")
        },
        Action {
            text: qsTr("Cross")
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "cross"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("cross")
        },
        Action {
            text: qsTr("Image")
            checkable: true
            checked: actions.pane !== null && actions.pane.tool === "image"
            enabled: actions.hasDocument
            onTriggered: actions.pane.selectTool("image")
        }
    ]

    // ---- Window -----------------------------------------------------------------
    property Action home: Action {
        text: qsTr("Home")
        shortcut: Shortcuts.home
        onTriggered: actions.workspace.showHome()
    }
    property Action nextTab: Action {
        text: qsTr("Show Next Tab")
        shortcut: Shortcuts.nextTab
        onTriggered: actions.workspace.selectNext()
    }
    property Action previousTab: Action {
        text: qsTr("Show Previous Tab")
        shortcut: Shortcuts.previousTab
        onTriggered: actions.workspace.selectPrevious()
    }
}
