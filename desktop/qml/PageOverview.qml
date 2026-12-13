// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import Postilla

// All pages in a grid: click to select (Ctrl/⌘-click adds, Shift-click extends),
// double-click or Enter to open one; rotate or delete the selected pages from the header,
// a page's context menu, or Delete. Drag pages to move them; copy and paste them (here,
// between documents, or with other apps); drop PDF files to insert their pages there;
// insert a blank page or some pages of another PDF from the header or a page's context
// menu. The header is an island the grid scrolls under.
FocusScope {
    id: overview

    required property PdfDocument document
    required property DocumentView view
    /// Floating chrome above (tab bar and toolbar); the grid scrolls up underneath it.
    property real topInset: 0

    /// Selected page indices, kept sorted.
    property var selection: []
    property int anchorPage: -1

    signal closeRequested()

    function isSelected(page) { return selection.indexOf(page) >= 0 }

    function click(page, modifiers) {
        if (modifiers & Qt.ControlModifier) {
            selection = isSelected(page) ? selection.filter(p => p !== page)
                                         : selection.concat([page]).sort((a, b) => a - b)
            anchorPage = page
        } else if ((modifiers & Qt.ShiftModifier) && anchorPage >= 0) {
            const pages = []
            for (let p = Math.min(anchorPage, page); p <= Math.max(anchorPage, page); ++p)
                pages.push(p)
            selection = pages
        } else {
            selection = [page]
            anchorPage = page
        }
        grid.currentIndex = page
    }

    /// Whether pages can be changed (PDFs, not other formats).
    readonly property bool canEdit: document.canAnnotate

    /// The pages a context-menu action applies to: the selection, if `page` is in it.
    function targets(page) { return isSelected(page) ? selection : [page] }

    function rotate(pages, degrees) {
        if (canEdit && pages.length > 0)
            document.rotatePages(pages, degrees)
    }

    function remove(pages) {
        if (!canEdit || pages.length === 0 || pages.length >= document.pageCount)
            return
        const first = Math.min.apply(null, pages)
        if (document.deletePages(pages)) {
            // The page that took the first one's place, or the new last one.
            const page = Math.min(first, document.pageCount - 1)
            selection = [page]
            anchorPage = page
            grid.currentIndex = page
        }
    }

    // ---- Moving and inserting ----

    /// The pages being dragged within the grid.
    property var draggedPages: []
    /// Where a drop would go: the index the pages would be inserted before; -1 for none.
    property int dropIndex: -1
    /// Where "Pages from File…" inserts, while its dialog is open.
    property int importIndex: -1

    /// The insertion index under a point in scene coordinates: before or after the page
    /// there, by which half of it the point is over; past the last page, the end.
    function dropIndexAt(scenePoint) {
        const p = grid.contentItem.mapFromItem(null, scenePoint.x, scenePoint.y)
        const count = document.pageCount
        if (p.y < 0)
            return 0
        const column = Math.max(0, Math.min(grid.columns - 1, Math.floor(p.x / grid.cellWidth)))
        const row = Math.floor(p.y / grid.cellHeight)
        const after = p.x - column * grid.cellWidth > grid.cellWidth / 2 ? 1 : 0
        return Math.min(count, row * grid.columns + column + after)
    }

    function beginDrag(page) {
        if (!isSelected(page)) {
            selection = [page]
            anchorPage = page
        }
        draggedPages = selection.slice()
    }

    function endDrag() {
        const pages = draggedPages
        const at = dropIndex
        draggedPages = []
        dropIndex = -1
        if (!canEdit || pages.length === 0 || at < 0)
            return
        const moved = document.movePages(pages, at)
        if (moved.length > 0)
            selectRange(moved[0], moved.length)
    }

    function selectRange(first, count) {
        const pages = []
        for (let p = first; p < first + count; ++p)
            pages.push(p)
        selection = pages
        anchorPage = first
        grid.currentIndex = first
        grid.positionViewAtIndex(first, GridView.Contain)
        grid.forceActiveFocus()
    }

    /// Where the header's Insert menu puts pages: after the selection, or at the end.
    readonly property int insertionPoint: selection.length > 0 ? selection[selection.length - 1] + 1
                                                               : document.pageCount

    function insertBlank(at) {
        if (canEdit && document.insertBlankPage(at))
            selectRange(at, 1)
    }

    function chooseFiles(at) {
        importIndex = at
        importDialog.open()
    }

    function insertFiles(urls, at, pages) {
        const pdfs = urls.filter(url => url.toString().toLowerCase().endsWith(".pdf"))
        if (!canEdit || pdfs.length === 0)
            return
        const count = document.insertPages(pdfs, at, pages || [])
        if (count > 0)
            selectRange(at, count)
        else
            showError(document.lastError())
    }

    function showError(text) {
        const window = ApplicationWindow.window
        if (window && window.alert)
            window.alert({ message: qsTr("Couldn’t Insert Pages"), informative: text,
                           buttons: [qsTr("OK")], cancelIndex: 0 }, () => {})
    }

    /// One file chosen: asks which of its pages, if it has more than one.
    function chooseRange(url, at) {
        const count = document.pageCountOfFile(url)
        if (count === 1) {
            insertFiles([url], at)
        } else if (count > 1) {
            const name = decodeURIComponent(url.toString().split("/").pop())
            rangeDialog.show(name, count, pages => overview.insertFiles([url], at, pages))
        } else {
            // Unreadable or locked: insertPages says which.
            insertFiles([url], at)
        }
    }

    // ---- Copy and paste ----

    function copyPages(pages) {
        if (pages.length > 0)
            document.copyPages(pages)
    }

    function paste(at) {
        if (!canEdit)
            return
        const count = document.pastePages(at)
        if (count > 0)
            selectRange(at, count)
        else
            showError(document.lastError())
    }

    /// Opens copies of these pages as a new, untitled document.
    function newDocument(pages) {
        const window = ApplicationWindow.window
        if (pages.length > 0 && window && window.newDocumentFromPages)
            window.newDocumentFromPages(document, pages)
    }

    function selectAll() {
        selectRange(0, document.pageCount)
    }

    PageRangeDialog { id: rangeDialog; objectName: "pageRangeDialog"; document: overview.document }

    FileDialog {
        id: importDialog
        title: qsTr("Insert Pages from PDF")
        nameFilters: [qsTr("PDF documents (*.pdf)")]
        fileMode: FileDialog.OpenFiles
        onAccepted: {
            const at = overview.importIndex
            overview.importIndex = -1
            const files = Array.from(selectedFiles)
            if (files.length === 1)
                overview.chooseRange(files[0], at)
            else
                overview.insertFiles(files, at)
        }
        onRejected: overview.importIndex = -1
    }

    function open(page) {
        closeRequested()
        Qt.callLater(view.jumpTo, page)
    }

    onVisibleChanged: {
        if (!visible)
            return
        // Start with the page being read selected and in view.
        selection = [view.currentPage]
        anchorPage = view.currentPage
        grid.currentIndex = view.currentPage
        grid.positionViewAtIndex(view.currentPage, GridView.Contain)
        grid.forceActiveFocus()
    }
    onDocumentChanged: selection = []
    Connections {
        target: overview.document
        function onLayoutChanged() {
            overview.selection = overview.selection.filter(p => p < overview.document.pageCount)
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.canvas
    }

    GridView {
        id: grid

        readonly property real padding: 28
        readonly property int columns: Math.max(1, Math.floor((width - 2 * padding + 28) / (150 + 28)))

        anchors.fill: parent
        anchors.topMargin: overview.topInset
        topMargin: header.height + 12 + padding / 2
        leftMargin: padding
        rightMargin: padding
        bottomMargin: padding
        clip: true
        focus: true
        model: overview.document.status === PdfDocument.Ready ? overview.document.pageCount : 0
        cellWidth: Math.floor((width - 2 * padding) / columns)
        cellHeight: Math.min(170, cellWidth - 28) * 1.4 + 8 + 6 + 16 + 28
        boundsBehavior: Flickable.StopAtBounds
        keyNavigationEnabled: true
        highlightFollowsCurrentItem: false
        ScrollBar.vertical: ScrollBar {}

        // Clicking between pages clears the selection.
        TapHandler { onTapped: overview.selection = [] }

        // Scrolls while a drag is held near the top or bottom edge.
        Timer {
            id: autoScroll
            property real speed: 0
            interval: 16
            repeat: true
            running: speed !== 0
            onTriggered: {
                const top = -grid.topMargin
                const bottom = Math.max(top, grid.contentHeight + grid.bottomMargin - grid.height)
                grid.contentY = Math.max(top, Math.min(bottom, grid.contentY + speed))
            }
        }
        function pageDragMoved(scenePoint) {
            overview.dropIndex = overview.dropIndexAt(scenePoint)
            const y = grid.mapFromItem(null, scenePoint.x, scenePoint.y).y
            const edge = 48
            const topEdge = grid.topMargin - 12
            autoScroll.speed = y < topEdge + edge ? -Math.min(20, (topEdge + edge - y) / 3)
                             : y > grid.height - edge ? Math.min(20, (y - grid.height + edge) / 3) : 0
        }
        function pageDragEnded() { autoScroll.speed = 0 }

        // Where dropped pages would go: a bar between two pages.
        Rectangle {
            id: dropMarker
            parent: grid.contentItem
            readonly property int count: overview.document.pageCount
            readonly property bool atEnd: overview.dropIndex >= count && count > 0
            readonly property int slot: atEnd ? count - 1 : overview.dropIndex
            visible: overview.dropIndex >= 0 && count > 0
            z: 10
            width: 3
            radius: 1.5
            color: Theme.accent
            x: ((slot % grid.columns) + (atEnd ? 1 : 0)) * grid.cellWidth - width / 2
            y: Math.floor(slot / grid.columns) * grid.cellHeight + 4
            height: Math.min(170, grid.cellWidth - 28) * 1.4 + 8
        }


        delegate: Item {
            id: cell
            required property int index
            objectName: "overviewPage" + index
            width: grid.cellWidth
            height: grid.cellHeight

            PageThumbnail {
                anchors.horizontalCenter: parent.horizontalCenter
                document: overview.document
                page: cell.index
                thumbWidth: Math.min(170, grid.cellWidth - 28)
                selected: overview.isSelected(cell.index)
                opacity: overview.draggedPages.indexOf(cell.index) >= 0 ? 0.4 : 1

                // Drag to move the page, or the selection it's in.
                DragHandler {
                    enabled: overview.canEdit
                    target: null
                    acceptedButtons: Qt.LeftButton
                    cursorShape: active ? Qt.ClosedHandCursor : Qt.ArrowCursor
                    onActiveChanged: {
                        if (active) {
                            overview.beginDrag(cell.index)
                        } else {
                            grid.pageDragEnded()
                            overview.endDrag()
                        }
                    }
                    onCentroidChanged: if (active) grid.pageDragMoved(centroid.scenePosition)
                }

                TapHandler {
                    id: pageTap
                    acceptedButtons: Qt.LeftButton
                    // Takes the click, so the grid's own handler (which clears the
                    // selection) doesn't see it; a drag still goes to the DragHandler.
                    gesturePolicy: TapHandler.ReleaseWithinBounds
                    // The handler's point carries the keyboard modifiers; the event point
                    // passed to onTapped doesn't.
                    onTapped: overview.click(cell.index, pageTap.point.modifiers)
                    onDoubleTapped: overview.open(cell.index)
                }
                TapHandler {
                    acceptedButtons: Qt.RightButton
                    onTapped: {
                        if (!overview.isSelected(cell.index))
                            overview.click(cell.index, Qt.NoModifier)
                        cellMenu.popup()
                    }
                }
                Menu {
                    id: cellMenu
                    MenuItem { text: qsTr("Open Page"); onTriggered: overview.open(cell.index) }
                    MenuSeparator { visible: overview.canEdit }
                    MenuItem {
                        text: qsTr("Insert Blank Page Before")
                        visible: overview.canEdit
                        onTriggered: overview.insertBlank(cell.index)
                    }
                    MenuItem {
                        text: qsTr("Insert Blank Page After")
                        visible: overview.canEdit
                        onTriggered: overview.insertBlank(cell.index + 1)
                    }
                    MenuItem {
                        text: qsTr("Insert Pages from File…")
                        visible: overview.canEdit
                        onTriggered: overview.chooseFiles(cell.index + 1)
                    }
                    MenuSeparator {}
                    MenuItem {
                        text: overview.targets(cell.index).length > 1 ? qsTr("Copy Pages") : qsTr("Copy Page")
                        onTriggered: overview.copyPages(overview.targets(cell.index))
                    }
                    MenuItem {
                        text: overview.targets(cell.index).length > 1 ? qsTr("New Document from Pages")
                                                                       : qsTr("New Document from Page")
                        onTriggered: overview.newDocument(overview.targets(cell.index))
                    }
                    MenuItem {
                        text: qsTr("Paste Before")
                        visible: overview.canEdit
                        onTriggered: overview.paste(cell.index)
                    }
                    MenuItem {
                        text: qsTr("Paste After")
                        visible: overview.canEdit
                        onTriggered: overview.paste(cell.index + 1)
                    }
                    MenuSeparator { visible: overview.canEdit }
                    MenuItem {
                        text: qsTr("Rotate Left")
                        visible: overview.canEdit
                        onTriggered: overview.rotate(overview.targets(cell.index), -90)
                    }
                    MenuItem {
                        text: qsTr("Rotate Right")
                        visible: overview.canEdit
                        onTriggered: overview.rotate(overview.targets(cell.index), 90)
                    }
                    MenuSeparator { visible: overview.canEdit }
                    MenuItem {
                        text: overview.targets(cell.index).length > 1 ? qsTr("Delete Pages") : qsTr("Delete Page")
                        visible: overview.canEdit
                        enabled: overview.targets(cell.index).length < overview.document.pageCount
                        onTriggered: overview.remove(overview.targets(cell.index))
                    }
                }
            }
        }

        // Arrow keys move the selection; Enter opens it; Esc closes the overview.
        onCurrentIndexChanged: {
            if (activeFocus && currentIndex >= 0 && !overview.isSelected(currentIndex)) {
                overview.selection = [currentIndex]
                overview.anchorPage = currentIndex
            }
        }
        Keys.onReturnPressed: if (overview.selection.length > 0) overview.open(overview.selection[0])
        Keys.onEnterPressed: if (overview.selection.length > 0) overview.open(overview.selection[0])
        Keys.onEscapePressed: overview.closeRequested()
        Keys.onDeletePressed: overview.remove(overview.selection)
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Backspace) {
                overview.remove(overview.selection)
                event.accepted = true
            }
        }
    }

    // PDF files dropped on the grid: their pages are inserted there.
    DropArea {
        anchors.fill: grid
        enabled: overview.canEdit
        onEntered: drag => {
            drag.accepted = drag.hasUrls && Array.from(drag.urls).some(url => url.toString().toLowerCase().endsWith(".pdf"))
            if (drag.accepted)
                grid.pageDragMoved(mapToItem(null, drag.x, drag.y))
        }
        onPositionChanged: drag => grid.pageDragMoved(mapToItem(null, drag.x, drag.y))
        onExited: {
            overview.dropIndex = -1
            grid.pageDragEnded()
        }
        onDropped: drop => {
            const at = overview.dropIndex
            overview.dropIndex = -1
            grid.pageDragEnded()
            if (at >= 0 && drop.hasUrls) {
                drop.acceptProposedAction()
                overview.insertFiles(Array.from(drop.urls), at)
            }
        }
    }

    Island {
        id: header
        x: Theme.islandMargin
        y: overview.topInset
        width: parent.width - 2 * Theme.islandMargin
        height: 46
        padding: 10

        Text {
            anchors.verticalCenter: parent.verticalCenter
            width: header.width - 2 * header.padding - pageActions.width - doneButton.width - 4
            leftPadding: 4
            text: overview.selection.length === 0
                ? qsTr("%n page(s)", "", overview.document.pageCount)
                : qsTr("%1 of %2 selected").arg(overview.selection.length).arg(overview.document.pageCount)
            font.pixelSize: Theme.smallFontSize
            color: Theme.secondaryText
        }
        Row {
            id: pageActions
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4
            visible: overview.canEdit
            width: visible ? implicitWidth : 0

            ChromeButton {
                id: insertButton
                objectName: "insertPages"
                iconName: "plus"
                text: qsTr("Insert")
                tip: overview.selection.length > 0 ? qsTr("Insert pages after the selection")
                                                   : qsTr("Insert pages at the end")
                onClicked: insertMenu.popup(insertButton, 0, insertButton.height + 6)

                Menu {
                    id: insertMenu
                    MenuItem {
                        objectName: "insertBlankPage"
                        text: qsTr("Blank Page")
                        onTriggered: overview.insertBlank(overview.insertionPoint)
                    }
                    MenuItem {
                        text: qsTr("Pages from File…")
                        onTriggered: overview.chooseFiles(overview.insertionPoint)
                    }
                    MenuItem {
                        text: qsTr("Copied Pages")
                        onTriggered: overview.paste(overview.insertionPoint)
                    }
                }
            }
            ChromeButton {
                objectName: "newDocument"
                iconName: "file-plus"
                text: qsTr("New Document")
                tip: qsTr("A new document of the selected pages")
                enabled: overview.selection.length > 0
                onClicked: overview.newDocument(overview.selection)
            }
            ChromeButton {
                objectName: "rotateLeft"
                iconName: "rotate-ccw"
                text: qsTr("Rotate Left")
                enabled: overview.selection.length > 0
                onClicked: overview.rotate(overview.selection, -90)
            }
            ChromeButton {
                objectName: "rotateRight"
                iconName: "rotate-cw"
                text: qsTr("Rotate Right")
                enabled: overview.selection.length > 0
                onClicked: overview.rotate(overview.selection, 90)
            }
            ChromeButton {
                objectName: "deletePages"
                iconName: "trash-2"
                text: qsTr("Delete")
                tip: qsTr("Delete the selected pages")
                enabled: overview.selection.length > 0 && overview.selection.length < overview.document.pageCount
                onClicked: overview.remove(overview.selection)
            }
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 13
                height: 16
                color: "transparent"
                Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: Theme.separator }
            }
        }
        ChromeButton {
            id: doneButton
            text: qsTr("Done")
            active: true
            tip: qsTr("Back to the pages (Esc)")
            onClicked: overview.closeRequested()
        }
    }
}
