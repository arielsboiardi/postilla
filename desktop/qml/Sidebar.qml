// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Window
import Postilla

// The floating sidebar: page thumbnails, the outline, annotations and search.
Item {
    id: sidebar

    required property Item pane // a DocumentPane, which contains this: Qt 6.10 refuses the cycle
    readonly property PdfDocument document: pane.document
    readonly property DocumentView view: pane.view

    readonly property var tabs: [
        { id: "pages", icon: "rows-2", title: qsTr("Pages") },
        { id: "outline", icon: "list-tree", title: qsTr("Outline") },
        { id: "annotations", icon: "highlighter", title: qsTr("Annotations") },
        { id: "search", icon: "search", title: qsTr("Search") }
    ]

    function focusSearch() { searchPanel.focusField() }

    RectangularShadow {
        anchors.fill: card
        radius: card.radius
        offset.y: 5
        blur: 24
        color: Theme.islandShadow
    }

    Rectangle {
        id: card
        anchors.fill: parent
        radius: 14
        color: Qt.alpha(Theme.island, Theme.islandOpacity)
        border.color: Theme.islandEdge
        border.width: 0.5
        clip: true

        // The sidebar floats over the pages: a wheel event its lists don't use (at
        // their ends, a trackpad's momentum after reaching one, or over the tabs) would
        // fall through and scroll the document beneath. Below the panels, it takes
        // only what they leave.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.NoButton
            onWheel: wheel => wheel.accepted = true
        }

        RowLayout {
            id: tabStrip
            x: 7
            y: 7
            width: parent.width - 14
            spacing: 2

            Repeater {
                model: sidebar.tabs
                ChromeButton {
                    required property var modelData
                    Layout.fillWidth: true
                    iconName: modelData.icon
                    active: sidebar.pane.sidebarTab === modelData.id
                    tip: modelData.title
                    contentItem: Item {
                        implicitHeight: 18
                        Icon {
                            anchors.centerIn: parent
                            name: parent.parent.iconName
                            color: parent.parent.foreground
                        }
                    }
                    onClicked: sidebar.pane.sidebarTab = modelData.id
                }
            }
        }

        Rectangle {
            id: divider
            y: tabStrip.y + tabStrip.height + 7
            width: parent.width
            height: 1
            color: Theme.separator
        }

        StackLayout {
            anchors.top: divider.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            currentIndex: ["pages", "outline", "annotations", "search"].indexOf(sidebar.pane.sidebarTab)

            ThumbnailsPanel { document: sidebar.document; view: sidebar.view }
            OutlinePanel { document: sidebar.document; view: sidebar.view }
            AnnotationsPanel { document: sidebar.document; view: sidebar.view }
            SearchPanel { id: searchPanel; document: sidebar.document; view: sidebar.view }
        }
    }

    // ---- Panels ---------------------------------------------------------------

    component ThumbnailsPanel: GridView {
        id: thumbnails

        required property PdfDocument document
        required property DocumentView view
        readonly property int columns: width >= 300 ? 2 : 1
        readonly property real thumbWidth: Math.min(120, (width - 24 - (columns - 1) * 12) / columns)

        clip: true
        leftMargin: 12
        rightMargin: 12
        topMargin: 12
        bottomMargin: 12
        model: document.pageCount
        cellWidth: (width - 24) / columns
        cellHeight: thumbWidth * 1.4 + 8 + 6 + 16 + 12
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        readonly property int current: view.currentPage
        onCurrentChanged: if (!moving) positionViewAtIndex(current, GridView.Contain)
        // Shown again (tab switch, sidebar reopened) or laid out anew: bring the
        // current page into view instead of starting at the top.
        function centreOnCurrent() {
            if (visible && height > 0 && count > 0) positionViewAtIndex(current, GridView.Center)
        }
        onVisibleChanged: Qt.callLater(centreOnCurrent)
        onHeightChanged: Qt.callLater(centreOnCurrent)
        onColumnsChanged: Qt.callLater(centreOnCurrent)
        onCountChanged: Qt.callLater(centreOnCurrent)
        Component.onCompleted: Qt.callLater(centreOnCurrent)

        delegate: Item {
            id: cell
            required property int index
            width: thumbnails.cellWidth
            height: thumbnails.cellHeight

            PageThumbnail {
                anchors.horizontalCenter: parent.horizontalCenter
                document: thumbnails.document
                page: cell.index
                thumbWidth: thumbnails.thumbWidth
                selected: thumbnails.current === cell.index
            }
            TapHandler { onTapped: thumbnails.view.jumpTo(cell.index) }
        }
    }

    component OutlinePanel: Item {
        id: outlinePanel

        required property PdfDocument document
        required property DocumentView view

        EmptyPanel {
            anchors.centerIn: parent
            width: parent.width
            visible: outlinePanel.document.outline.isEmpty
            iconName: "list-tree"
            title: qsTr("No Outline")
            message: qsTr("This document has no table of contents.")
        }

        ListView {
            anchors.fill: parent
            topMargin: 6
            bottomMargin: 6
            clip: true
            model: outlinePanel.document.outline
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            delegate: Rectangle {
                id: row
                required property int index
                required property string title
                required property int page
                required property real targetY
                required property int depth
                required property bool hasChildren
                required property bool expanded

                width: ListView.view.width
                height: Math.max(26, label.implicitHeight + 10)
                color: rowHover.hovered ? Theme.hover : "transparent"

                Icon {
                    id: chevron
                    x: row.depth * 14 + 8
                    anchors.verticalCenter: parent.verticalCenter
                    visible: row.hasChildren
                    name: "chevron-right"
                    size: 12
                    color: Theme.secondaryText
                    rotation: row.expanded ? 90 : 0
                    Behavior on rotation { NumberAnimation { duration: 120 } }
                    TapHandler { onTapped: outlinePanel.document.outline.toggle(row.index) }
                }
                Text {
                    id: label
                    anchors.left: chevron.right
                    anchors.leftMargin: 4
                    anchors.right: pageLabel.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.title
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    font.pixelSize: Theme.smallFontSize
                    color: Theme.text
                }
                Text {
                    id: pageLabel
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.page >= 0 ? sidebar.document.pageLabel(row.page, sidebar.document.layoutRevision) : ""
                    font.pixelSize: 12
                    font.features: { "tnum": 1 }
                    color: Theme.secondaryText
                }
                HoverHandler { id: rowHover }
                TapHandler {
                    onTapped: {
                        if (row.page >= 0)
                            outlinePanel.view.jumpTo(row.page, row.targetY)
                        else if (row.hasChildren)
                            outlinePanel.document.outline.toggle(row.index)
                    }
                    onDoubleTapped: if (row.hasChildren) outlinePanel.document.outline.toggle(row.index)
                }
            }
        }
    }

    // Every annotation, by page, top to bottom: a click shows it on the page and selects
    // it; the selected one's note can be edited in place; right-click deletes.
    component AnnotationsPanel: Item {
        id: annotationsPanel

        required property PdfDocument document
        required property DocumentView view
        /// [{ page, items }], read again after every change while the panel is shown.
        readonly property var groups: visible && document.status === PdfDocument.Ready
                                      && document.revision >= 0 && document.layoutRevision >= 0
                                      ? document.annotationList() : []

        function iconFor(kind) {
            switch (kind) {
            case "highlight": return "highlighter"
            case "underline": return "underline"
            case "squiggly": return "underline-squiggly"
            case "strikeout": return "strikethrough"
            case "caret": return "caret"
            case "replace": return "replace"
            case "note": return "sticky-note"
            case "ink": return "pencil"
            case "line": return "spline"
            case "area": return "square-dashed"
            case "text": return "type"
            case "stamp": return "stamp"
            case "signature": return "signature"
            default: return "square"
            }
        }

        function reveal(page, item) {
            view.jumpTo(page, Math.max(0, item.y - 80))
            view.select(page, item.id)
        }

        EmptyPanel {
            anchors.centerIn: parent
            width: parent.width
            visible: annotationsPanel.groups.length === 0
            iconName: "highlighter"
            title: qsTr("No Annotations")
            message: qsTr("Highlights, notes and drawings will appear here.")
        }

        Flickable {
            id: annotationsList
            objectName: "annotationsList"
            anchors.fill: parent
            clip: true
            contentHeight: groupColumn.height
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            Column {
                id: groupColumn
                width: annotationsList.width
                bottomPadding: 6

                Repeater {
                    model: annotationsPanel.groups
                    Column {
                        id: group
                        required property var modelData
                        width: groupColumn.width

                        Text {
                            x: 12
                            topPadding: 10
                            bottomPadding: 4
                            text: qsTr("PAGE %1").arg(sidebar.document.pageLabel(group.modelData.page, sidebar.document.layoutRevision))
                            font.pixelSize: Theme.captionFontSize
                            font.weight: Font.DemiBold
                            color: Theme.secondaryText
                        }
                        Repeater {
                            model: group.modelData.items
                            AnnotationRow {
                                required property var modelData
                                width: group.width
                                page: group.modelData.page
                                item: modelData
                                panel: annotationsPanel
                            }
                        }
                    }
                }
            }
        }
    }

    component AnnotationRow: Rectangle {
        id: annotationRow
        objectName: "annotationRow"

        required property int page
        required property var item
        required property Item panel
        readonly property DocumentView view: sidebar.view
        readonly property bool selected: view.selectedAnnotation !== null
                                         && view.selectedAnnotation.page === page
                                         && view.selectedAnnotation.id === item.id
        /// A sticky note's or a text box's text is the annotation itself, not a comment on it.
        readonly property bool isNote: item.kind === "note" || item.kind === "text"
        readonly property bool isTextBox: item.kind === "text"
        readonly property string contents: (item.contents || "").trim()

        height: rowColumn.implicitHeight + 14
        color: selected ? Theme.selection : rowHover.hovered ? Theme.hover : "transparent"

        Rectangle {
            id: colorBar
            x: 12
            y: 7
            width: 3
            height: parent.height - 14
            radius: 1.5
            color: Qt.rgba(annotationRow.item.color.r, annotationRow.item.color.g, annotationRow.item.color.b, 1)
        }

        HoverHandler { id: rowHover }
        TapHandler {
            acceptedButtons: Qt.LeftButton
            onTapped: annotationRow.panel.reveal(annotationRow.page, annotationRow.item)
        }
        TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: rowMenu.popup()
        }
        Menu {
            id: rowMenu
            MenuItem {
                text: qsTr("Delete %1").arg(annotationRow.view.displayName(annotationRow.item))
                onTriggered: {
                    if (annotationRow.selected)
                        annotationRow.view.selectedAnnotation = null
                    annotationRow.panel.document.removeAnnotation(annotationRow.page, annotationRow.item.id)
                }
            }
        }

        Column {
            id: rowColumn
            x: colorBar.x + colorBar.width + 10
            y: 7
            width: parent.width - x - 12
            spacing: 3

            Row {
                visible: annotationRow.item.kind !== "area"
                spacing: 5
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    name: annotationRow.panel.iconFor(annotationRow.view.isLine(annotationRow.item) ? "line"
                                                      : annotationRow.item.stampKind === "Signature" ? "signature"
                                                      : annotationRow.item.kind === "caret" && annotationRow.item.replaces ? "replace"
                                                      : annotationRow.item.kind)
                    size: 13
                    color: Theme.secondaryText
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: annotationRow.view.displayName(annotationRow.item)
                    font.pixelSize: 12
                    color: Theme.secondaryText
                }
            }

            // What an area outlines, drawn from the page.
            Rectangle {
                id: areaPreview
                readonly property var a: annotationRow.item
                readonly property real inset: a.lineWidth || 0
                readonly property rect region: Qt.rect(a.x + inset, a.y + inset,
                                                       Math.max(1, a.width - 2 * inset), Math.max(1, a.height - 2 * inset))
                // Its own size, shrunk to fit; never more than twice as large.
                readonly property real scale: Math.min(rowColumn.width / region.width, 180 / region.height, 2)
                visible: a.kind === "area"
                width: visible ? Math.round(region.width * scale) : 0
                height: visible ? Math.round(region.height * scale) : 0
                radius: 3
                color: Theme.paper
                border.color: Theme.separator
                clip: true
                Image {
                    anchors.fill: parent
                    anchors.margins: 1
                    asynchronous: true
                    smooth: true
                    retainWhileLoading: true
                    sourceSize.width: Math.round(parent.width * 2 * Screen.devicePixelRatio)
                    source: areaPreview.visible
                            ? "image://pages/" + annotationRow.panel.document.docId + "/" + annotationRow.page + "/"
                              + AppSettings.pageAppearance + "/" + annotationRow.panel.document.pageRevision(annotationRow.page)
                              + "?clip=" + [areaPreview.region.x, areaPreview.region.y,
                                            areaPreview.region.width, areaPreview.region.height].join(",")
                            : ""
                }
            }

            Text {
                width: parent.width
                visible: text !== ""
                text: annotationRow.item.text || ""
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
                font.pixelSize: Theme.smallFontSize
                color: Theme.text
            }

            // The note: read here, and edited in place while the annotation is selected.
            Text {
                width: parent.width
                visible: !commentField.visible && annotationRow.contents !== ""
                text: annotationRow.contents
                wrapMode: Text.Wrap
                maximumLineCount: annotationRow.isNote ? 4 : 3
                elide: Text.ElideRight
                font.pixelSize: 12
                font.italic: !annotationRow.isNote
                color: annotationRow.isNote ? Theme.text : Theme.secondaryText
            }
            TextArea {
                id: commentField
                objectName: "annotationComment"
                width: parent.width
                visible: annotationRow.selected || activeFocus
                padding: 0
                topPadding: 2
                bottomPadding: 2
                wrapMode: TextEdit.Wrap
                placeholderText: annotationRow.isTextBox ? qsTr("Text") : annotationRow.isNote ? qsTr("Note") : qsTr("Add a comment…")
                placeholderTextColor: Theme.tertiaryText
                font.pixelSize: 12
                font.italic: !annotationRow.isNote
                color: annotationRow.isNote ? Theme.text : Theme.secondaryText
                background: null

                function commit() {
                    const text = commentField.text.trim() === "" ? "" : commentField.text
                    if (text === (annotationRow.item.contents || ""))
                        return
                    const doc = annotationRow.panel.document
                    if (!annotationRow.isTextBox)
                        doc.setAnnotationContents(annotationRow.page, annotationRow.item.id, text)
                    // A text box's text is the box itself: laid out again, or, emptied, gone.
                    else if (text === "")
                        doc.removeAnnotation(annotationRow.page, annotationRow.item.id)
                    else
                        doc.setTextBoxText(annotationRow.page, annotationRow.item.id, text)
                }
                onVisibleChanged: if (visible) text = annotationRow.item.contents || ""
                Component.onCompleted: text = annotationRow.item.contents || ""
                onActiveFocusChanged: {
                    if (activeFocus) {
                        // Not edited in two places: the card on the page closes.
                        annotationRow.view.closeNote()
                        annotationRow.view.endTextEdit(true)
                        text = annotationRow.item.contents || ""
                    } else {
                        commit()
                    }
                }
                // Return saves (Shift+Return starts a new line); Esc puts it back.
                Keys.onReturnPressed: event => {
                    if (event.modifiers & Qt.ShiftModifier) {
                        event.accepted = false
                        return
                    }
                    annotationRow.view.forceActiveFocus()
                }
                Keys.onEnterPressed: annotationRow.view.forceActiveFocus()
                Keys.onEscapePressed: {
                    text = annotationRow.item.contents || ""
                    annotationRow.view.forceActiveFocus()
                }
            }
        }
    }

    component SearchPanel: Item {
        id: searchPanel

        required property PdfDocument document
        required property DocumentView view
        readonly property SearchModel search: document.search

        function focusField() {
            field.forceActiveFocus()
            field.selectAll()
        }

        Rectangle {
            id: fieldBox
            x: 10
            y: 10
            width: parent.width - 20
            height: 30
            radius: 7
            color: Theme.field
            border.color: field.activeFocus ? Theme.accent : Theme.separator
            border.width: field.activeFocus ? 1.5 : 1

            Icon {
                id: fieldIcon
                x: 8
                anchors.verticalCenter: parent.verticalCenter
                name: "search"
                size: 14
                color: Theme.secondaryText
            }
            TextField {
                id: field
                anchors.left: fieldIcon.right
                anchors.right: clear.left
                anchors.verticalCenter: parent.verticalCenter
                leftPadding: 6
                placeholderText: qsTr("Search document")
                placeholderTextColor: Theme.secondaryText
                color: Theme.text
                font.pixelSize: Theme.smallFontSize
                background: null
                text: searchPanel.search.query
                onTextEdited: searchPanel.search.query = text
                onAccepted: searchPanel.step(1)
                Keys.onEscapePressed: {
                    searchPanel.search.query = ""
                    searchPanel.view.forceActiveFocus()
                }
            }
            ChromeButton {
                id: clear
                anchors.right: parent.right
                anchors.rightMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                visible: field.text !== ""
                padding: 2
                iconName: "circle-x"
                iconSize: 14
                foreground: Theme.secondaryText
                onClicked: searchPanel.search.query = ""
            }
        }

        function show(index) {
            search.currentIndex = index
            if (index < 0)
                return
            const where = search.location(index)
            view.jumpTo(where.page, Math.max(0, where.top - 60))
            results.positionViewAtIndex(index, ListView.Contain)
        }

        function step(delta) {
            if (search.count === 0)
                return
            show((search.currentIndex + delta + search.count) % search.count)
        }

        EmptyPanel {
            anchors.centerIn: results
            width: parent.width
            visible: searchPanel.search.query.trim().length < 2
            iconName: "search"
            title: qsTr("Search")
            message: qsTr("Find words and phrases in this document.")
        }
        EmptyPanel {
            anchors.centerIn: results
            width: parent.width
            visible: searchPanel.search.query.trim().length >= 2 && !searchPanel.search.searching
                     && searchPanel.search.count === 0
            iconName: "search"
            title: qsTr("No Results")
            message: qsTr("Nothing matches “%1”.").arg(searchPanel.search.query.trim())
        }

        ListView {
            id: results
            anchors.top: fieldBox.bottom
            anchors.topMargin: 6
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            clip: true
            model: searchPanel.search
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            header: Item {
                width: ListView.view ? ListView.view.width : 0
                height: searchPanel.search.count > 0 ? 30 : 0
                Text {
                    visible: searchPanel.search.count > 0
                    x: 12
                    y: 6
                    text: qsTr("%n RESULT(S)", "", searchPanel.search.count) + (searchPanel.search.searching ? "…" : "")
                    font.pixelSize: Theme.captionFontSize
                    font.weight: Font.DemiBold
                    color: Theme.secondaryText
                }
            }

            delegate: Rectangle {
                id: hit
                required property int index
                required property int page
                required property string context

                width: ListView.view.width
                height: hitColumn.implicitHeight + 12
                color: searchPanel.search.currentIndex === index ? Theme.selection
                     : hitHover.hovered ? Theme.hover : "transparent"

                Column {
                    id: hitColumn
                    x: 12
                    y: 6
                    width: parent.width - 24
                    spacing: 2
                    Text {
                        text: qsTr("Page %1").arg(sidebar.document.pageLabel(hit.page, sidebar.document.layoutRevision))
                        font.pixelSize: Theme.captionFontSize
                        color: Theme.secondaryText
                    }
                    Text {
                        width: parent.width
                        text: hit.context
                        textFormat: Text.StyledText
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        font.pixelSize: Theme.smallFontSize
                        color: Theme.text
                    }
                }
                HoverHandler { id: hitHover }
                TapHandler { onTapped: searchPanel.show(hit.index) }
            }
        }
    }
}
