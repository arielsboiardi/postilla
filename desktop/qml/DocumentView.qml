// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import QtQuick.Effects
import QtQuick.Shapes
import Postilla

// Continuous vertical scrolling through the pages, with zoom.
//
// Each page shows a small, cached preview at once and a sharp render on top when it's
// ready. The sharp render follows the zoom after a short pause, so a pinch doesn't start
// a new render on every step.
//
// Pointer, with the hand tool: over text, dragging selects (double-click a word,
// triple-click a line, Shift-click extends) when `handSelectsText` is on; anywhere else
// dragging moves the pages; with `handSelectsAnnotations` a click on an annotation
// selects it too (a drag from it still moves the pages). With the select tool, dragging over text selects it and
// elsewhere does nothing; finished, a selection shows the markup bar above it.
//
// Annotation tools: highlight, underline and strikethrough mark the text selected by a
// drag when it ends; the pen draws, the area tool drags out a box, the note tool places
// a note and opens it for typing, and the text tool places a text box to type in.
//
// Annotations: the select tool picks one with a click (see "Selected annotation").
ListView {
    id: view

    required property PdfDocument document
    readonly property TextSelection selection: TextSelection { document: view.document }
    property real zoom: 1.0
    /// The zoom the sharp renders are drawn at; trails `zoom` while it is changing.
    property real renderZoom: zoom
    readonly property real minZoom: 0.25
    readonly property real maxZoom: 6.0
    /// Space kept clear above the first page for the tab bar and floating toolbar.
    property real chromeInset: 0
    /// How much further down the toolbar reaches with a mode open, over the pages. They
    /// stay where they are when it opens, but can be scrolled down clear of it.
    property real extraTopScroll: 0
    /// Space kept clear on the left for the sidebar; pages centre in the rest.
    property real leftInset: 0
    /// "hand", "select" or an annotation tool.
    property string tool: "hand"
    property bool handSelectsText: true
    property bool handSelectsAnnotations: false
    readonly property bool handTool: tool === "hand"
    readonly property bool markupTool: tool === "highlight" || tool === "underline" || tool === "strikeOut"
    /// Tools that draw on the page rather than select text.
    readonly property bool drawTool: tool === "ink" || tool === "area" || tool === "note"
    /// Text boxes: the Text tool's, and Fill & Sign's Text and Date (prefilled with today).
    readonly property bool textTool: tool === "text" || tool === "formText" || tool === "date"
    /// The tools that place stamps (Signature, Stamp, Checkmark, Cross, Image): a click
    /// places one, a drag sizes it.
    readonly property bool stampTool: tool === "signature" || tool === "stamp" || tool === "check"
                                      || tool === "cross" || tool === "image"
    /// Fill & Sign is the mode: unsigned signature fields are flagged "Sign here" (while
    /// form fields are on).
    property bool signing: false
    readonly property bool annotating: markupTool || drawTool || textTool || stampTool
    /// Form fields are on (PdfDocument.formFieldsEnabled). A document with fields opens
    /// with them off, as a static page: they show what they hold, but take no clicks,
    /// aren't tinted and aren't flagged, and a click on one is a click on the page.
    readonly property bool formFieldsOn: document.formFieldsEnabled
    /// Clicks on form fields fill them in, except with the tools that draw or place, and
    /// while fields are off.
    readonly property bool fillsForms: formFieldsOn && !drawTool && !stampTool
    onFormFieldsOnChanged: if (!formFieldsOn) endFieldEdit(true)
    /// In Fill & Sign, with the pointer or the Text or Date tool, the blanks drawn as rows
    /// of underscores (PdfDocument.blanks) are tinted as fields are, and a click on one
    /// types in a text box fitted to it.
    readonly property bool fillsBlanks: signing && (tool === "select" || tool === "hand" || tool === "formText"
                                                    || tool === "date")
    /// True while a drag is selecting text.
    property bool selectingText: false

    /// The PDF kind of a text-markup tool, as it is set (Underline: straight or squiggly).
    function markupKind(tool) {
        if (tool === "underline")
            return AppSettings.underlineStyle === "squiggly" ? "squiggly" : "underline"
        return tool === "strikeOut" ? "strikeout" : tool
    }
    /// The Proofreading tool placing carets: a click between two characters inserts text.
    readonly property bool insertsText: tool === "strikeOut" && AppSettings.textEdit === "insert"
    /// The Proofreading tool replacing text: selected text is struck out and a caret asks
    /// for the new text.
    readonly property bool replacesText: tool === "strikeOut" && AppSettings.textEdit === "replace"

    /// Replace Text on the selected text: strikes it out and opens the note of the caret
    /// at its end, for the new text.
    function replaceSelection(color, opacity) {
        const caret = selection.replaceText(color, opacity)
        if (caret) {
            select(caret.page, caret.id)
            editNote(caret.page, caret.id, true)
        }
    }

    onToolChanged: {
        finishLine()
        closeNote()
        endTextEdit(false)
        if (tool !== "select")
            selectedAnnotation = null
    }

    // ---- Lines ----------------------------------------------------------------------
    // The Pen's Line stroke places points one by one; the line is a smooth curve through
    // them (see Spline.h), as in the Apple app. A click on the last point, a double click,
    // Return or Escape finishes it; a click on the first point closes it into a loop.
    // A selected Line shows its points (drag one to move it, double-click to remove it)
    // and, between them, smaller handles: drag one to bend the line there.

    /// Whether the Pen places the points of a Line instead of drawing freehand.
    readonly property bool drawsLines: tool === "ink" && AppSettings.penStroke === "line"
    /// The page pointer with a line being drawn, if any.
    property var linePointer: null

    /// Adds the line being drawn (two points or more) and stops drawing.
    function finishLine() {
        if (linePointer)
            linePointer.finishLine(true, false)
    }

    Connections {
        target: AppSettings
        function onPenStrokeChanged() { view.finishLine() }
    }

    /// The topmost annotation of the kind the current drawing tool makes, at page point
    /// (x, y): with that tool a click on one selects it instead of drawing, as markup
    /// tools do. (A drag still draws, over it if need be.)
    function ownAnnotationAt(annotations, x, y) {
        const kind = tool === "ink" || tool === "area" || tool === "note" ? tool
                   : textTool ? "text" : stampTool ? "stamp" : ""
        return kind ? annotationAt(annotations.filter(a => a.kind === kind), x, y) : null
    }
    function isLine(a) { return !!a && a.kind === "ink" && !!a.linePoints && a.linePoints.length >= 2 }
    /// The arrows a new Line gets with the Pen's `style`: none on a dashed or dotted line
    /// (the choice is kept for when it's solid again).
    function lineArrows(style) { return (style.dash || "solid") === "solid" ? (style.arrows || "none") : "none" }

    // ---- Layout ---------------------------------------------------------------
    // The list's rows hold one page, or two side by side. With the cover layout the first
    // page sits alone on the right, so spreads pair up like a printed book.

    /// "single", "twoUp" or "twoUpCover". Set this; `layout` follows, keeping the page
    /// being read in view.
    property string requestedLayout: "single"
    property string layout: "single"
    onRequestedLayoutChanged: {
        const page = currentPageFallback
        layout = requestedLayout
        Qt.callLater(goTo, page)
    }
    Component.onCompleted: layout = requestedLayout
    readonly property int columns: layout === "single" ? 1 : 2
    readonly property int coverOffset: layout === "twoUpCover" ? 1 : 0
    readonly property int pageCount: document.status === PdfDocument.Ready ? document.pageCount : 0
    /// Between the two pages of a spread.
    readonly property real gutter: Theme.pageSpacing

    function rowOf(page) { return Math.floor((page + coverOffset) / columns) }

    /// The pages of a row, each with its column (0 left, 1 right).
    function pagesInRow(row) {
        const pages = []
        for (let column = 0; column < columns; ++column) {
            const page = row * columns + column - coverOffset
            if (page >= 0 && page < pageCount)
                pages.push({ page: page, column: column })
        }
        return pages
    }

    /// Left edge of a page in its row.
    function pageX(page, column) {
        const width = document.pageSize(page, document.layoutRevision).width * zoom
        const available = contentWidth - leftInset
        if (columns === 1)
            return leftInset + Math.max(Theme.islandMargin, (available - width) / 2)
        const columnWidth = document.maxPageWidth * zoom
        const spread = 2 * columnWidth + gutter
        const centre = leftInset + Math.max(Theme.islandMargin, (available - spread) / 2) + columnWidth + gutter / 2
        return column === 0 ? centre - gutter / 2 - width : centre + gutter / 2
    }

    /// The page at the middle of the view (the left one of a spread).
    readonly property int currentPage: {
        const row = indexAt(contentX + width / 2, contentY + height / 2)
        const pages = row >= 0 ? pagesInRow(row) : []
        return pages.length > 0 ? pages[0].page : (count > 0 ? currentPageFallback : 0)
    }
    property int currentPageFallback: 0

    model: pageCount > 0 ? Math.ceil((pageCount + coverOffset) / columns) : 0
    spacing: Theme.pageSpacing
    topMargin: chromeInset + extraTopScroll + Theme.pageSpacing
    bottomMargin: Theme.pageSpacing * 2
    contentWidth: Math.max(width, leftInset + columns * document.maxPageWidth * zoom
                                  + (columns - 1) * gutter + 2 * Theme.islandMargin)
    flickableDirection: Flickable.AutoFlickIfNeeded
    boundsBehavior: Flickable.StopAtBounds
    cacheBuffer: Math.max(0, height)
    reuseItems: true
    clip: true
    focus: true

    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }

    onCurrentPageChanged: if (currentPage >= 0) currentPageFallback = currentPage
    onZoomChanged: renderTimer.restart()

    Timer {
        id: renderTimer
        interval: 180
        onTriggered: view.renderZoom = view.zoom
    }

    delegate: Item {
        id: row
        required property int index
        readonly property var pages: view.pagesInRow(index)

        /// The page's item in this row, or null.
        function pageItem(page) {
            for (let i = 0; i < pageRepeater.count; ++i) {
                const item = pageRepeater.itemAt(i)
                if (item && item.page === page)
                    return item
            }
            return null
        }

        width: view.contentWidth
        height: {
            let tallest = 0
            for (const entry of pages)
                tallest = Math.max(tallest, view.document.pageSize(entry.page, view.document.layoutRevision).height)
            return tallest * view.zoom
        }

        Repeater {
            id: pageRepeater
            model: row.pages
            PageView {
                required property var modelData
                page: modelData.page
                x: view.pageX(modelData.page, modelData.column)
            }
        }
    }

    // One page: a cached preview, the sharp render, search hits, the text selection and
    // the pointer handling.
    component PageView: Rectangle {
        id: pageView

        property int page: 0
        readonly property size points: view.document.pageSize(page, view.document.layoutRevision)
        // The last part changes when the page is edited, so it is drawn again.
        readonly property string url: "image://pages/" + view.document.docId + "/" + page + "/" + AppSettings.pageAppearance
                                      + "/" + (view.document.revision, view.document.pageRevision(page))
        readonly property var links: view.document.status === PdfDocument.Ready && view.document.layoutRevision >= 0
                                     ? view.document.links(page) : []
        readonly property var annotations: view.document.status === PdfDocument.Ready && view.document.revision >= 0
                                           ? view.document.annotations(page) : []
        /// The selected annotation, when it is on this page.
        /// The page's form fields (see PdfDocument.fields), while they're on.
        readonly property var fields: view.formFieldsOn && view.document.status === PdfDocument.Ready
            && view.document.revision >= 0 ? view.document.fields(page) : []
        /// The page's blanks to write in (see PdfDocument.blanks), in Fill & Sign.
        readonly property var blanks: view.fillsBlanks && view.document.status === PdfDocument.Ready
            && view.document.revision >= 0 ? view.document.blanks(page) : []
        readonly property var selected: view.selectedAnnotation && view.selectedAnnotation.page === page
                                        ? view.selectedItem : null
        /// `selected` as it is drawn: while its range is dragged, with the new lines.
        readonly property var shown: selected && pointer.rangeLines ? withLines(selected, pointer.rangeLines) : selected

        /// The Line whose points are shown: the one being drawn, or the selected one.
        readonly property var lineShape: pointer.lineDraft
            ? { points: pointer.lineDraft.points, closed: false, color: pointer.drawStyle.color, drawing: true }
            : view.isLine(selected) ? { points: selected.linePoints, closed: selected.lineClosed, color: selected.color, drawing: false }
            : null
        /// Halfway between its points, on a selected Line (not while one is pulled out).
        readonly property var lineMidpoints: lineShape && !lineShape.drawing
            && !(pointer.drag && pointer.drag.mode === "point" && pointer.drag.inserting && pointer.drag.began)
            ? view.document.splineMidpoints(lineShape.points, lineShape.closed) : []

        function withLines(a, lines) {
            let left = Infinity, top = Infinity, right = -Infinity, bottom = -Infinity
            for (const l of lines) {
                left = Math.min(left, l.x); top = Math.min(top, l.y)
                right = Math.max(right, l.x + l.width); bottom = Math.max(bottom, l.y + l.height)
            }
            return Object.assign({}, a, { lines: lines, x: left, y: top, width: right - left, height: bottom - top })
        }

        /// The index of the link at (x, y) in page points, or -1.
        function linkAt(x, y) {
            for (let i = 0; i < links.length; ++i) {
                const l = links[i]
                if (x >= l.x && x <= l.x + l.width && y >= l.y && y <= l.y + l.height)
                    return i
            }
            return -1
        }

        width: points.width * view.zoom
        height: points.height * view.zoom
        color: Theme.paper

        Image {
            // Cheap and cached: shown at once, and under the sharp render while it loads.
            anchors.fill: parent
            asynchronous: true
            source: pageView.url + "?preview"
            sourceSize.width: 180
            smooth: true
            retainWhileLoading: true
        }

        Image {
            id: sharp
            anchors.fill: parent
            asynchronous: true
            cache: false
            source: pageView.url
            sourceSize.width: Math.round(pageView.points.width * view.renderZoom * Screen.devicePixelRatio)
            smooth: true
            // The last drawing stays up while the page is drawn again after a change.
            retainWhileLoading: true
            visible: status === Image.Ready || status === Image.Loading
            onStatusChanged: {
                if (status !== Image.Loading && pointer.drag && pointer.drag.waiting)
                    pointer.applyDrag()
            }
        }

        Rectangle {
            anchors.fill: parent
            color: "transparent"
            border.color: Theme.paperEdge
            border.width: Theme.darkPages ? 0 : 1
        }

        Repeater {
            model: view.document.search.revision >= 0 ? view.document.search.rectsOnPage(pageView.page) : []
            delegate: Rectangle {
                required property var modelData
                x: modelData.x * view.zoom - 1
                y: modelData.y * view.zoom - 1
                width: modelData.width * view.zoom + 2
                height: modelData.height * view.zoom + 2
                radius: 2
                color: modelData.current ? Theme.searchCurrent : Theme.searchHit
            }
        }

        Repeater {
            model: view.selection.revision >= 0 ? view.selection.rectsOnPage(pageView.page) : []
            delegate: Rectangle {
                required property rect modelData
                x: modelData.x * view.zoom
                y: modelData.y * view.zoom
                width: modelData.width * view.zoom
                height: modelData.height * view.zoom
                color: Theme.textSelection
            }
        }

        // The selected annotation: a dashed outline, grips on an area to resize it, and
        // handles at the ends of a mark to change the text it covers.
        Shape {
            anchors.fill: parent
            // While typing, the editor has its own.
            visible: pageView.shown !== null && view.textEdit === null
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: Theme.accent
                strokeWidth: 1.5
                fillColor: "transparent"
                strokeStyle: ShapePath.DashLine
                dashPattern: [4 / 1.5, 3 / 1.5]
                PathRectangle {
                    readonly property var a: pageView.shown
                    x: a ? a.x * view.zoom - 4 : 0
                    y: a ? a.y * view.zoom - 4 : 0
                    width: a ? a.width * view.zoom + 8 : 0
                    height: a ? a.height * view.zoom + 8 : 0
                    radius: 3
                }
            }
        }
        Repeater {
            model: pageView.selected && view.textEdit === null ? view.handlesOf(pageView.selected) : []
            Rectangle {
                required property var modelData
                readonly property var a: pageView.selected
                x: (a.x + a.width * (modelData.x + 1) / 2) * view.zoom - width / 2
                y: (a.y + a.height * (modelData.y + 1) / 2) * view.zoom - height / 2
                width: 8
                height: 8
                radius: 1.5
                color: "white"
                border.color: Theme.accent
                border.width: 1.5
            }
        }
        // While a mark's range is dragged, the mark itself is hidden from the page and
        // drawn here, so it follows the pointer without waiting for the page to be drawn.
        Repeater {
            model: pointer.rangeLines || []
            Item {
                required property var modelData
                readonly property var a: pageView.selected
                readonly property bool upright: modelData.direction === "right"
                readonly property bool underlined: a && (a.kind === "underline" || a.kind === "squiggly")
                readonly property real thickness: Math.max(1, (upright ? modelData.height : modelData.width) / 14 * view.zoom)
                /// How far across the line of text it goes, from the top of the letters.
                readonly property real across: underlined ? (upright ? height : width) - 1.5 * thickness
                                                          : ((upright ? height : width) - thickness) / 2
                x: modelData.x * view.zoom
                y: modelData.y * view.zoom
                width: modelData.width * view.zoom
                height: modelData.height * view.zoom
                Rectangle {
                    visible: a && a.kind === "highlight"
                    anchors.fill: parent
                    color: a ? a.color : "transparent"
                    opacity: 0.45 * (a ? a.opacity : 1)
                }
                Rectangle {
                    visible: a && a.kind !== "highlight"
                    width: parent.upright ? parent.width : parent.thickness
                    height: parent.upright ? parent.thickness : parent.height
                    x: parent.upright ? 0 : modelData.direction === "up" ? parent.across : parent.width - parent.across - width
                    y: parent.upright ? parent.across : 0
                    color: a ? a.color : "transparent"
                    opacity: a ? a.opacity : 1
                }
            }
        }
        RangeHandle {
            readonly property var ends: pageView.shown && view.isMarkup(pageView.shown)
                                        ? view.markupEnds(pageView.shown) : null
            visible: ends !== null
            isStart: true
            end: ends ? view.rangeEnd(ends.start, true) : null
            color: pageView.selected ? pageView.selected.color : "black"
        }
        RangeHandle {
            readonly property var ends: pageView.shown && view.isMarkup(pageView.shown)
                                        ? view.markupEnds(pageView.shown) : null
            visible: ends !== null
            isStart: false
            end: ends ? view.rangeEnd(ends.end, false) : null
            color: pageView.selected ? pageView.selected.color : "black"
        }

        // The line being drawn, until it's added to the page.
        Shape {
            anchors.fill: parent
            visible: pointer.linePreview.length > 0
            opacity: pointer.drawStyle.opacity
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: pointer.drawStyle.color
                strokeWidth: pointer.drawStyle.width * view.zoom
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                // The curve, then its arrowheads.
                PathMultiline {
                    paths: pointer.linePreview.map(stroke => stroke.map(p => Qt.point(p.x * view.zoom, p.y * view.zoom)))
                }
            }
        }
        // A Line's points, and the smaller, fainter handles between them.
        Repeater {
            model: pageView.lineMidpoints
            Rectangle {
                required property point modelData
                objectName: "lineMidpoint"
                x: modelData.x * view.zoom - width / 2
                y: modelData.y * view.zoom - height / 2
                width: 7
                height: 7
                radius: 3.5
                color: Qt.rgba(1, 1, 1, 0.9)
                border.color: pageView.lineShape ? Qt.alpha(pageView.lineShape.color, 0.6) : "transparent"
                border.width: 1.5
            }
        }
        Repeater {
            model: pageView.lineShape ? pageView.lineShape.points : []
            Rectangle {
                required property point modelData
                objectName: "linePoint"
                x: modelData.x * view.zoom - width / 2
                y: modelData.y * view.zoom - height / 2
                width: 9
                height: 9
                radius: 4.5
                color: "white"
                border.color: pageView.lineShape ? Qt.alpha(pageView.lineShape.color, 1) : "transparent"
                border.width: 2
            }
        }

        // What the pen or the area tool is drawing, until it's added to the page.
        Shape {
            anchors.fill: parent
            visible: pointer.inkPoints.length > 1
            opacity: pointer.drawStyle.opacity
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: pointer.drawStyle.color
                strokeWidth: pointer.drawStyle.width * view.zoom
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                // Dashes in units of the width, as LineDash makes them.
                strokeStyle: (pointer.drawStyle.dash || "solid") === "solid" ? ShapePath.SolidLine : ShapePath.DashLine
                dashPattern: pointer.drawStyle.dash === "dotted" ? [1, 2] : [3, 3]
                PathPolyline { path: pointer.inkPoints.map(p => Qt.point(p.x * view.zoom, p.y * view.zoom)) }
            }
        }
        Rectangle {
            visible: pointer.areaRect.width > 0
            x: pointer.areaRect.x * view.zoom - border.width / 2
            y: pointer.areaRect.y * view.zoom - border.width / 2
            width: pointer.areaRect.width * view.zoom + border.width
            height: pointer.areaRect.height * view.zoom + border.width
            // The fill at its own opacity, the outline at the opacity.
            color: pointer.drawStyle.fill
                   ? Qt.alpha(pointer.drawStyle.outline !== false && pointer.drawStyle.fillColor
                              ? pointer.drawStyle.fillColor : pointer.drawStyle.color, pointer.drawStyle.fillOpacity)
                   : "transparent"
            border.color: Qt.alpha(pointer.drawStyle.color, pointer.drawStyle.opacity)
            border.width: pointer.drawStyle.outline === false && pointer.drawStyle.fill ? 0
                          : Math.max(1, pointer.drawStyle.width * view.zoom)
        }

        // The stamp or signature being placed, in the box it will fill.
        Image {
            objectName: "stampPreview"
            visible: pointer.stampPress !== null && pointer.stampRect.width > 0
            x: pointer.stampRect.x * view.zoom
            y: pointer.stampRect.y * view.zoom
            width: pointer.stampRect.width * view.zoom
            height: pointer.stampRect.height * view.zoom
            opacity: 0.75
            fillMode: Image.PreserveAspectFit
            source: pointer.stampPress ? "image://stamps/" + encodeURIComponent(pointer.stampPress.choice) + "?" + StampLibrary.revision : ""
            sourceSize.height: Math.min(512, Math.max(16, Math.round(height * 1.5)))
            Rectangle {
                anchors.fill: parent
                anchors.margins: -2
                color: "transparent"
                border.color: Theme.accent
                border.width: 1
                radius: 2
            }
        }

        // The box being dragged out with the text tool: its width.
        Shape {
            anchors.fill: parent
            visible: pointer.textRect.width > 0
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: Theme.secondaryText
                strokeWidth: 1
                fillColor: "transparent"
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 3]
                PathRectangle {
                    x: pointer.textRect.x * view.zoom
                    y: pointer.textRect.y * view.zoom
                    width: pointer.textRect.width * view.zoom
                    height: pointer.textRect.height * view.zoom
                }
            }
        }

        MouseArea {
            id: pointer
            objectName: "pagePointer"
            anchors.fill: parent
            hoverEnabled: true
            preventStealing: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: dragCursor >= 0 ? dragCursor
                       : hoverCursor >= 0 ? hoverCursor
                       : view.drawTool || view.stampTool ? Qt.CrossCursor
                       : view.textTool ? Qt.IBeamCursor
                       : (overLink >= 0 || overAnnotation) && !selecting ? Qt.PointingHandCursor
                       : selecting || (overText && (!view.handTool || view.handSelectsText)) ? Qt.IBeamCursor
                       : view.handTool ? (view.dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor)
                       : Qt.ArrowCursor

            property bool overText: false
            /// With the hand, over an annotation it can select.
            property bool overAnnotation: false
            property bool selecting: false
            property int overLink: -1
            /// The link a press started on: released over it, it's followed.
            property int pressedLink: -1
            /// The stroke being drawn with the pen, in page points.
            property var inkPoints: []
            property bool drawingArea: false
            property point areaStart
            /// The box being dragged out with the area tool, in page points.
            property rect areaRect
            readonly property var drawStyle: AppSettings.toolStylesJson, AppSettings.toolStyle(view.tool)
            /// Moving, resizing or re-ranging an annotation: { mode ("move", "resize" or
            /// "range"), item (as it was), start (page point), began, target, applied… }.
            property var drag: null
            property int dragCursor: -1
            /// Over a grip, a handle or an annotation: the cursor for it, else -1.
            property int hoverCursor: -1
            /// With a markup tool, a press on a mark: released without moving, it selects it.
            property var markupPress: null
            /// While a mark's range is dragged: its new lines, drawn in its place.
            property var rangeLines: null
            /// With the Pen or Area tool, a press on one of its kind ({ item, x, y }):
            /// released without moving, it selects it instead of drawing.
            property var drawPress: null
            /// The line being drawn with the Line stroke: { points, next } in page points
            /// (`next`: where the pointer is, previewed as the next point).
            property var lineDraft: null
            /// A drawing under the press that started the line being drawn: selected if
            /// that press was a click.
            property var linePress: null
            /// The last press on a Line's point, to notice a double click: { id, index, time }.
            property var lastPointPress: null
            /// With the text tool, where a press off any text box was (page points), until
            /// it's released: a click places a box growing with its text, a drag one as
            /// wide as the drag (`textRect`).
            property var textPress: null
            /// With the Signature or Stamp tool, a press off any stamp: { x, y, choice, size }
            /// (page points; the size it has by default), and the box it would fill.
            property var stampPress: null
            property rect stampRect
            property rect textRect
            /// The line being drawn as it would be added now, as polylines to draw: the curve,
            /// then its arrowheads.
            readonly property var linePreview: {
                const d = lineDraft
                if (!d)
                    return []
                let points = d.points
                // Over the first point, the loop that a click there would close.
                const closing = d.next !== null && closesLine(d.next.x, d.next.y)
                const last = points[points.length - 1]
                if (!closing && d.next && Math.hypot(d.next.x - last.x, d.next.y - last.y) > 0.5)
                    points = points.concat([d.next])
                return points.length > 1
                    ? view.document.lineStrokes(points, closing, view.lineArrows(drawStyle), drawStyle.width) : []
            }

            /// Whether page point (x, y) is on the first point of the line being drawn,
            /// with three points or more: a point placed there closes the line.
            function closesLine(x, y) {
                const d = lineDraft
                if (!d || d.points.length < 3)
                    return false
                return Math.hypot(d.points[0].x - x, d.points[0].y - y) * view.zoom <= 6
            }

            /// A press with the Line stroke: starts a line, or finishes the one being
            /// drawn (a double click, a click on its last point, or on its first to close
            /// it). On the selected Line's points and handles, moves or adds a point.
            function pressLine(x, y, clicks) {
                if (view.linePointer && view.linePointer !== pointer)
                    view.finishLine()
                const d = lineDraft
                if (d) {
                    if (closesLine(x, y))
                        return finishLine(true, true)
                    const last = d.points[d.points.length - 1]
                    if (clicks >= 2 || Math.hypot(last.x - x, last.y - y) * view.zoom <= 6)
                        finishLine(true, false)
                    return
                }
                if (pressLinePoint(x, y))
                    return
                // On a drawing, a click selects it (see releaseLine); a drag starts a line.
                linePress = view.ownAnnotationAt(pageView.annotations, x, y)
                view.selectedAnnotation = null
                view.selection.clear()
                lineDraft = { points: [clamped(x, y)], next: null }
                view.linePointer = pointer
            }

            /// The end of a click or drag while drawing a line: places a point there,
            /// unless it's on the last one (a plain click to start, or a double click).
            function releaseLine(x, y) {
                const d = lineDraft
                const target = linePress
                linePress = null
                if (!d)
                    return
                if (closesLine(x, y))
                    return finishLine(true, true)
                const last = d.points[d.points.length - 1]
                if (Math.hypot(last.x - x, last.y - y) * view.zoom <= 4) {
                    // A click on a drawing, before any point was placed: select it instead.
                    if (target && d.points.length === 1) {
                        finishLine(false, false)
                        view.select(pageView.page, target.id)
                    }
                    return
                }
                lineDraft = { points: d.points.concat([clamped(x, y)]), next: null }
            }

            /// Takes back the last point placed; with none left, stops drawing.
            function removeLastLinePoint() {
                const d = lineDraft
                if (!d)
                    return
                if (d.points.length <= 1)
                    return finishLine(false, false)
                lineDraft = { points: d.points.slice(0, -1), next: d.next }
            }

            /// Adds the line drawn so far (two points or more), closed or not, selected so
            /// its points can be moved straight away; and stops drawing.
            function finishLine(commit, closed) {
                const d = lineDraft
                lineDraft = null
                linePress = null
                if (view.linePointer === pointer)
                    view.linePointer = null
                if (commit && d && d.points.length > 1)
                    view.select(pageView.page, view.document.addLine(pageView.page, d.points, closed,
                                                                     drawStyle.color, drawStyle.width,
                                                                     drawStyle.opacity, drawStyle.dash || "solid",
                                                                     view.lineArrows(drawStyle)))
            }

            /// The index of the handle among `handles` (page points) within reach of (x, y).
            function handleNear(handles, x, y) {
                let best = -1, bestDistance = 8 / view.zoom // 8 pixels
                for (let i = 0; i < handles.length; ++i) {
                    const distance = Math.hypot(handles[i].x - x, handles[i].y - y)
                    if (distance <= bestDistance) {
                        best = i
                        bestDistance = distance
                    }
                }
                return best
            }

            /// Whether page point (x, y) is on a point or handle of the selected Line.
            function isOverLineHandle(x, y) {
                const s = pageView.selected
                return view.isLine(s) && !lineDraft
                    && (handleNear(s.linePoints, x, y) >= 0 || handleNear(pageView.lineMidpoints, x, y) >= 0)
            }

            /// A press on the selected Line: on a point, moves it (a double click removes
            /// it, as long as two are left, three on a loop); on a handle between points,
            /// pulls a new one out to bend the line there. Whether the press was on one.
            function pressLinePoint(x, y) {
                const s = pageView.selected
                if (!view.isLine(s) || lineDraft)
                    return false
                const index = handleNear(s.linePoints, x, y)
                if (index >= 0) {
                    const now = Date.now()
                    const last = lastPointPress
                    lastPointPress = { id: s.id, index: index, time: now }
                    if (last && last.id === s.id && last.index === index
                            && now - last.time < Qt.styleHints.mouseDoubleClickInterval
                            && s.linePoints.length > (s.lineClosed ? 3 : 2)) {
                        lastPointPress = null
                        const points = s.linePoints.slice()
                        points.splice(index, 1)
                        view.document.setLinePoints(pageView.page, s.id, points, s.lineClosed, "Remove Point")
                        return true
                    }
                    view.selection.clear()
                    startDrag("point", s, x, y, { index: index, inserting: false })
                    return true
                }
                const span = handleNear(pageView.lineMidpoints, x, y)
                if (span >= 0) {
                    view.selection.clear()
                    // The new point goes after the span's first point (on a loop's last
                    // span, after the last point). It's added once the pointer moves.
                    startDrag("point", s, x, y, { index: span + 1, inserting: true })
                    return true
                }
                return false
            }

            /// The cursor for what's under page point (x, y), or -1 for the usual one.
            function cursorAt(x, y) {
                if ((view.tool === "select" || view.drawsLines) && isOverLineHandle(x, y))
                    return Qt.OpenHandCursor
                const selected = pageView.selected
                if (selected && (view.tool === "select" || view.tool === "area" || view.tool === "text" || view.stampTool)) {
                    const handle = view.resizeHandleAt(selected, x, y)
                    if (handle)
                        return handle.cursor
                }
                const end = selected && view.isMarkup(selected) ? view.markupEndAt(selected, x, y) : ""
                if (end)
                    return view.rangeCursor(selected, end)
                if (view.tool === "select" && overLink < 0) {
                    const hit = view.annotationAt(pageView.annotations, x, y)
                    if (hit)
                        return view.isMovable(hit) ? Qt.OpenHandCursor : Qt.PointingHandCursor
                }
                return -1
            }

            function startDrag(mode, item, x, y, extra) {
                drag = Object.assign({ mode: mode, item: item, start: Qt.point(x, y), began: false,
                                       target: null, applied: Qt.point(0, 0) }, extra || {})
                dragCursor = mode === "move" || mode === "point" ? Qt.ClosedHandCursor
                           : mode === "range" ? view.rangeCursor(item, extra.end) : extra.handle.cursor
            }

            function updateDrag(x, y) {
                const d = drag
                if (!d.began) {
                    // A click on a note opens it; it only moves once the pointer does.
                    if (Math.hypot(x - d.start.x, y - d.start.y) * view.zoom < 3)
                        return
                    d.began = true
                    view.editingAnnotation = true
                    view.document.beginChanges(d.mode === "move" ? "Move" : d.mode === "resize" ? "Resize"
                                               : d.mode === "point" ? (d.inserting ? "Add Point" : "Move Point")
                                               : "Change Range")
                    if (d.mode === "range") {
                        rangeLines = d.item.lines
                        view.document.setAnnotationHidden(pageView.page, d.item.id, true)
                    }
                }
                d.target = Qt.point(x, y)
                // At most one change a frame: each one draws the page again.
                if (!dragTimer.running)
                    dragTimer.start()
            }

            /// With `now`, also while the page is being drawn (the last change, on release).
            function applyDrag(now) {
                const d = drag
                if (!d || !d.began || !d.target)
                    return
                // A change while the page is being drawn would cancel that drawing: while the
                // pointer keeps moving, none would finish. The next change waits for it.
                d.waiting = !now && d.mode !== "range" && sharp.status === Image.Loading
                if (d.waiting)
                    return
                const a = d.item
                const doc = view.document
                if (d.mode === "move") {
                    // Kept on the page.
                    const dx = Math.max(-a.x, Math.min(pageView.points.width - a.x - a.width, d.target.x - d.start.x))
                    const dy = Math.max(-a.y, Math.min(pageView.points.height - a.y - a.height, d.target.y - d.start.y))
                    if ((dx !== d.applied.x || dy !== d.applied.y)
                            && doc.moveAnnotation(pageView.page, a.id, dx - d.applied.x, dy - d.applied.y))
                        d.applied = Qt.point(dx, dy)
                } else if (d.mode === "point") {
                    // From the line as it was when the drag began.
                    const points = a.linePoints.slice()
                    const p = clamped(d.target.x, d.target.y)
                    if (d.inserting)
                        points.splice(d.index, 0, p)
                    else
                        points[d.index] = p
                    doc.setLinePoints(pageView.page, a.id, points, a.lineClosed, d.inserting ? "Add Point" : "Move Point")
                } else if (d.mode === "resize") {
                    const r = view.resized(a, d.handle, d.target.x - d.start.x, d.target.y - d.start.y, pageView.points)
                    // The line is centred on the box inside the outline's outer edge.
                    if (a.kind === "text") {
                        // A width: the text wraps to it, the height follows.
                        doc.setTextBoxWidth(pageView.page, a.id, r.x, r.width)
                    } else if (a.kind === "stamp") {
                        doc.setStampRect(pageView.page, a.id, r)
                    } else {
                        const w = a.lineWidth
                        doc.setAreaRect(pageView.page, a.id, Qt.rect(r.x + w / 2, r.y + w / 2, r.width - w, r.height - w))
                    }
                } else {
                    const p = clamped(d.target.x, d.target.y)
                    const lines = d.end === "start" ? doc.markupLines(pageView.page, p, d.anchor)
                                                    : doc.markupLines(pageView.page, d.anchor, p)
                    if (lines.length > 0)
                        rangeLines = lines
                }
            }

            function finishDrag() {
                const d = drag
                dragTimer.stop()
                if (d.began) {
                    applyDrag(true)
                    if (d.mode === "range") {
                        view.document.setMarkupLines(pageView.page, d.item.id, rangeLines)
                        view.document.setAnnotationHidden(pageView.page, d.item.id, false)
                        rangeLines = null
                    }
                    view.document.endChanges()
                    view.editingAnnotation = false
                } else if (d.item.kind === "note") {
                    view.editNote(pageView.page, d.item.id, false)
                } else if (d.item.kind === "text" && view.textTool) {
                    // With the text tool, a click on a text box types in it.
                    view.beginTextEdit(pageView.page, d.item.id)
                }
                drag = null
                dragCursor = -1
            }

            Timer {
                id: dragTimer
                interval: 16
                onTriggered: pointer.applyDrag()
            }

            /// A page point kept on the page.
            function clamped(x, y) {
                return Qt.point(Math.max(0, Math.min(pageView.points.width, x)),
                                Math.max(0, Math.min(pageView.points.height, y)))
            }

            onExited: {
                view.loupeAt = null
                overText = false
                overAnnotation = false
                overLink = -1
                view.linkHovered(-1, -1)
            }

            onPositionChanged: mouse => {
                const x = mouse.x / view.zoom
                const y = mouse.y / view.zoom
                if (view.loupeEnabled)
                    view.loupeAt = { page: pageView.page, x: x, y: y }
                if (drag) {
                    updateDrag(x, y)
                    return
                }
                if (lineDraft) {
                    lineDraft = { points: lineDraft.points, next: clamped(x, y) }
                    return
                }
                if (inkPoints.length > 0) {
                    const p = clamped(x, y)
                    const last = inkPoints[inkPoints.length - 1]
                    // Skip points closer than half a screen pixel.
                    if (Math.hypot(p.x - last.x, p.y - last.y) * view.zoom >= 0.5)
                        inkPoints = inkPoints.concat([p])
                    return
                }
                if (textPress) {
                    const p = clamped(x, y)
                    textRect = Qt.rect(Math.min(p.x, textPress.x), Math.min(p.y, textPress.y),
                                       Math.abs(p.x - textPress.x), Math.abs(p.y - textPress.y))
                    return
                }
                if (stampPress) {
                    stampRect = view.stampBox(stampPress, clamped(x, y), pageView.points)
                    return
                }
                if (drawingArea) {
                    const p = clamped(x, y)
                    areaRect = Qt.rect(Math.min(p.x, areaStart.x), Math.min(p.y, areaStart.y),
                                       Math.abs(p.x - areaStart.x), Math.abs(p.y - areaStart.y))
                    return
                }
                if (selecting) {
                    view.dragSelection(mapToItem(view, mouse.x, mouse.y))
                    return
                }
                overLink = pageView.linkAt(x, y)
                if (pressedLink >= 0 && overLink !== pressedLink)
                    pressedLink = -1
                view.linkHovered(pressed ? -1 : pageView.page, overLink)
                overAnnotation = overLink < 0 && view.handTool && view.handSelectsAnnotations
                                 && view.annotationAt(pageView.annotations, x, y) !== null
                overText = overLink < 0 && !overAnnotation && view.selection.hasTextAt(pageView.page, x, y)
                hoverCursor = pressed ? -1 : cursorAt(x, y)
            }

            onPressed: mouse => {
                const x = mouse.x / view.zoom
                const y = mouse.y / view.zoom
                view.forceActiveFocus()

                if (mouse.button === Qt.RightButton) {
                    const hit = view.annotationAt(pageView.annotations, x, y)
                    view.contextAnnotation = hit ? { page: pageView.page, id: hit.id, name: view.displayName(hit) } : null
                    contextMenu.popup()
                    return
                }

                view.linkHovered(-1, -1)
                hoverCursor = -1
                // A click on the page closes an open note (it saves itself) and ends typing
                // in a text box.
                view.closeNote()
                view.endTextEdit(false)
                view.endFieldEdit(true)

                // With the Line stroke: points of a line, and of the selected Line.
                if (view.drawsLines) {
                    pressLine(x, y, view.countClick(mapToItem(view, mouse.x, mouse.y)))
                    return
                }
                if (view.tool === "select" && pressLinePoint(x, y))
                    return

                // The selected annotation's grips and handles, with the tools that show them.
                const selected = pageView.selected
                if (selected && (view.tool === "select" || view.tool === "area" || view.tool === "text" || view.stampTool)) {
                    const handle = view.resizeHandleAt(selected, x, y)
                    if (handle) {
                        startDrag("resize", selected, x, y, { handle: handle })
                        return
                    }
                }
                if (selected && view.isMarkup(selected) && view.tool !== "ink") {
                    const end = view.markupEndAt(selected, x, y)
                    if (end) {
                        // Re-marked from just inside the other end to the pointer.
                        const ends = view.markupEnds(selected)
                        const other = end === "start" ? view.rangeEnd(ends.end, false) : view.rangeEnd(ends.start, true)
                        const anchor = Qt.point((other.top.x + other.bottom.x + other.inward.x) / 2,
                                                (other.top.y + other.bottom.y + other.inward.y) / 2)
                        view.selection.clear()
                        startDrag("range", selected, x, y, { end: end, anchor: anchor })
                        return
                    }
                }

                if (view.tool === "ink") {
                    drawPress = { item: view.ownAnnotationAt(pageView.annotations, x, y), x: mouse.x, y: mouse.y }
                    view.selectedAnnotation = null
                    view.selection.clear()
                    inkPoints = [clamped(x, y)]
                    return
                }
                if (view.tool === "area") {
                    drawPress = { item: view.ownAnnotationAt(pageView.annotations, x, y), x: mouse.x, y: mouse.y }
                    view.selectedAnnotation = null
                    view.selection.clear()
                    areaStart = clamped(x, y)
                    areaRect = Qt.rect(areaStart.x, areaStart.y, 0, 0)
                    drawingArea = true
                    return
                }
                if (view.tool === "note") {
                    view.selection.clear()
                    // Clicking an existing note opens it instead of adding another.
                    const note = view.ownAnnotationAt(pageView.annotations, x, y)
                    if (note) {
                        view.select(pageView.page, note.id)
                        view.editNote(pageView.page, note.id, false)
                        return
                    }
                    const id = view.document.addNote(pageView.page, Qt.point(x, y), drawStyle.color, "", drawStyle.opacity)
                    view.select(pageView.page, id)
                    if (id > 0)
                        view.editNote(pageView.page, id, true)
                    return
                }

                if (view.stampTool) {
                    // On a stamp: selects it, and moves it with a drag. Elsewhere: places
                    // one, as big as dragged (see finishStampPress).
                    view.selection.clear()
                    const stamp = view.ownAnnotationAt(pageView.annotations, x, y)
                    if (stamp) {
                        view.select(pageView.page, stamp.id)
                        startDrag("move", stamp, x, y)
                        return
                    }
                    view.selectedAnnotation = null
                    const choice = view.stampChoice
                    if (choice === "" && view.tool === "image") {
                        // No picture yet: pick one, then place it with another click.
                        view.createStamp("image")
                        return
                    }
                    if (choice === "") {
                        // No signature yet: make one, then place it here.
                        const page = pageView.page, at = clamped(x, y), points = pageView.points
                        view.createStamp("signature", made => {
                            const size = StampLibrary.naturalSize(made)
                            view.placeStamp(page, view.stampBox({ x: at.x, y: at.y, size: size }, at, points), made)
                        })
                        return
                    }
                    stampPress = { x: clamped(x, y).x, y: clamped(x, y).y, choice: choice,
                                   size: StampLibrary.naturalSize(choice) }
                    stampRect = view.stampBox(stampPress, clamped(x, y), pageView.points)
                    return
                }

                if (view.insertsText) {
                    // Clicking a caret opens its text instead of adding another; elsewhere
                    // on text, a new caret between the characters nearest the click.
                    view.selection.clear()
                    const caret = view.annotationAt(pageView.annotations.filter(a => a.kind === "caret"), x, y)
                    if (caret) {
                        view.select(pageView.page, caret.id)
                        view.editNote(pageView.page, caret.id, false)
                        return
                    }
                    view.selectedAnnotation = null
                    const insertStyle = AppSettings.toolStyle("insertText")
                    const id = view.document.insertText(pageView.page, x, y, insertStyle.color, insertStyle.opacity)
                    if (id > 0) {
                        view.select(pageView.page, id)
                        view.editNote(pageView.page, id, true)
                    }
                    return
                }

                if (view.textTool) {
                    // On a text box: selects it, and moves it with a drag or types in it
                    // with a click (see finishDrag). Elsewhere: a new box (see finishTextPress).
                    view.selection.clear()
                    const box = view.ownAnnotationAt(pageView.annotations, x, y)
                    if (box) {
                        view.select(pageView.page, box.id)
                        startDrag("move", box, x, y)
                        return
                    }
                    view.selectedAnnotation = null
                    textPress = clamped(x, y)
                    textRect = Qt.rect(textPress.x, textPress.y, 0, 0)
                    return
                }

                // Links are followed with the reading tools only, and win over annotations
                // drawn on top of them.
                pressedLink = mouse.modifiers === Qt.NoModifier && !view.annotating ? pageView.linkAt(x, y) : -1
                if (pressedLink >= 0) {
                    view.selectedAnnotation = null
                    return
                }

                const handPicks = view.handTool && view.handSelectsAnnotations
                const hit = view.tool === "select" || view.markupTool || handPicks
                    ? view.annotationAt(pageView.annotations, x, y) : null
                if (hit && handPicks) {
                    // Selected, and a drag from it still moves the pages.
                    view.selection.clear()
                    view.select(pageView.page, hit.id)
                    mouse.accepted = false
                    return
                }
                if (hit && view.tool === "select" && mouse.modifiers === Qt.NoModifier) {
                    view.selection.clear()
                    // A double click on a text box types in it.
                    if (view.countClick(mapToItem(view, mouse.x, mouse.y)) >= 2 && hit.kind === "text") {
                        view.beginTextEdit(pageView.page, hit.id)
                        return
                    }
                    view.select(pageView.page, hit.id)
                    // A caret's text opens straight away.
                    if (hit.kind === "caret")
                        view.editNote(pageView.page, hit.id, false)
                    // Notes, drawings and areas move with a drag; a note opens with a click.
                    if (view.isMovable(hit))
                        startDrag("move", hit, x, y)
                    return
                }
                view.selectedAnnotation = null
                markupPress = hit && view.markupTool ? { item: hit, x: mouse.x, y: mouse.y } : null

                if ((mouse.modifiers & Qt.ShiftModifier) && view.selection.hasSelection) {
                    view.selection.extend(pageView.page, x, y)
                } else {
                    const clicks = view.countClick(mapToItem(view, mouse.x, mouse.y))
                    const onText = view.selection.hasTextAt(pageView.page, x, y)
                    if (!onText || (view.handTool && !view.handSelectsText)) {
                        view.selection.clear()
                        // The hand moves the pages: let the view take the drag.
                        if (view.handTool)
                            mouse.accepted = false
                        return
                    }
                    view.selection.start(pageView.page, x, y,
                                         clicks >= 3 ? TextSelection.Lines
                                         : clicks === 2 ? TextSelection.Words
                                         : TextSelection.Characters)
                }
                selecting = true
                view.selectingText = true
                view.dragPoint = mapToItem(view, mouse.x, mouse.y)
                view.focusPage = pageView.page
                autoScroll.start()
            }

            onReleased: mouse => {
                if (drag) {
                    finishDrag()
                    return
                }
                if (lineDraft) {
                    releaseLine(mouse.x / view.zoom, mouse.y / view.zoom)
                    return
                }
                if (textPress) {
                    finishTextPress(true)
                    return
                }
                if (stampPress) {
                    finishStampPress(true)
                    return
                }
                // A click (not a drag) with the Pen or Area tool on one of its own kind
                // selects it instead of drawing.
                const own = drawPress && drawPress.item
                            && Math.hypot(mouse.x - drawPress.x, mouse.y - drawPress.y) <= 4 ? drawPress.item : null
                drawPress = null
                if (own) {
                    finishDrawing(false)
                    finish()
                    view.selection.clear()
                    view.select(pageView.page, own.id)
                    return
                }
                const link = pressedLink
                const markup = selecting && view.markupTool
                const press = markupPress
                finishDrawing(true)
                finish()
                // A click (not a drag) on a mark with a markup tool selects the mark.
                if (press && Math.hypot(mouse.x - press.x, mouse.y - press.y) <= 4) {
                    view.selection.clear()
                    view.select(pageView.page, press.item.id)
                    return
                }
                if (link >= 0)
                    view.followLink(pageView.page, link)
                else if (markup && view.selection.hasSelection && view.replacesText)
                    view.replaceSelection(drawStyle.color, drawStyle.opacity)
                else if (markup && view.selection.hasSelection)
                    view.selection.markup(view.markupKind(view.tool), drawStyle.color, drawStyle.opacity)
            }
            onCanceled: {
                drawPress = null
                finishTextPress(false)
                finishStampPress(false)
                if (drag)
                    finishDrag()
                finishDrawing(false)
                finish()
            }

            function finish() {
                markupPress = null
                selecting = false
                view.selectingText = false
                pressedLink = -1
                autoScroll.stop()
            }

            /// Ends a text tool press off any text box: with `place`, starts typing in a new
            /// box there. Dragged out (12 points wide or more), it's as wide as the drag,
            /// the text wrapping to it; a click places one growing with its text, its first
            /// line's middle where it was clicked.
            function finishTextPress(place) {
                const start = textPress
                // A copy: a rect property read is a reference to it, reset below.
                const rect = Qt.rect(textRect.x, textRect.y, textRect.width, textRect.height)
                textPress = null
                textRect = Qt.rect(0, 0, 0, 0)
                if (!place || !start)
                    return
                const text = view.tool === "date" ? AppSettings.dateString(AppSettings.dateStyle) : ""
                if (rect.width >= 12) {
                    view.newTextBox(pageView.page, Qt.point(rect.x, rect.y), rect.width, text)
                } else {
                    const m = view.document.textMetrics(view.toolTextStyle())
                    view.newTextBox(pageView.page, Qt.point(start.x - m.side, start.y - m.top - m.lineHeight / 2), 0, text)
                }
            }

            /// Ends a Signature or Stamp tool press: with `place`, puts it in the box shown.
            function finishStampPress(place) {
                const press = stampPress
                const rect = Qt.rect(stampRect.x, stampRect.y, stampRect.width, stampRect.height)
                stampPress = null
                stampRect = Qt.rect(0, 0, 0, 0)
                if (place && press)
                    view.placeStamp(pageView.page, rect, press.choice)
            }

            /// Adds what the pen or the area tool drew to the page (or drops it).
            function finishDrawing(keep) {
                if (keep && inkPoints.length > 1)
                    view.document.addInk(pageView.page, [inkPoints], drawStyle.color, drawStyle.width, drawStyle.opacity,
                                         drawStyle.dash || "solid")
                // Too small to be meant: a click, not a box.
                if (keep && drawingArea && areaRect.width * view.zoom > 4 && areaRect.height * view.zoom > 4)
                    view.select(pageView.page, view.document.addArea(pageView.page, areaRect, drawStyle.color,
                                                                  drawStyle.outline !== false || !drawStyle.fill ? drawStyle.width : 0,
                                                                  drawStyle.opacity, !!drawStyle.fill, drawStyle.fillOpacity,
                                                                  drawStyle.dash || "solid",
                                                                  drawStyle.fillColor || ""))
                inkPoints = []
                drawingArea = false
                areaRect = Qt.rect(0, 0, 0, 0)
            }
        }

        // Blanks drawn as underscores, tinted as fields are: a click types on the line.
        // The one being typed in is left to its box.
        Repeater {
            model: pageView.blanks
            MouseArea {
                id: blankArea
                required property var modelData
                readonly property var blank: modelData
                objectName: "blank"
                visible: !(view.textEdit && view.textEdit.blank && view.textEdit.page === pageView.page
                           && view.textEdit.blank.x === blank.x && view.textEdit.blank.baseline === blank.baseline)
                x: blank.x * view.zoom
                y: blank.y * view.zoom
                width: blank.width * view.zoom
                height: blank.height * view.zoom
                hoverEnabled: true
                cursorShape: Qt.IBeamCursor
                Rectangle {
                    anchors.fill: parent
                    color: Theme.accent
                    opacity: blankArea.containsMouse ? 0.16 : 0.06
                    radius: 1
                }
                onClicked: view.typeInBlank(pageView.page, blankArea.blank)
            }
        }

        // Form fields, over the page: a click fills one in (see pressField). A faint tint
        // shows where they are, stronger under the pointer.
        Repeater {
            model: view.fillsForms ? pageView.fields : []
            MouseArea {
                id: fieldArea
                required property var modelData
                readonly property var field: modelData
                objectName: "field-" + field.name
                visible: !field.readOnly && field.type !== "button" && !(field.type === "signature" && field.signed)
                x: field.x * view.zoom
                y: field.y * view.zoom
                width: field.width * view.zoom
                height: field.height * view.zoom
                hoverEnabled: true
                cursorShape: field.type === "text" ? Qt.IBeamCursor : Qt.PointingHandCursor
                Rectangle {
                    anchors.fill: parent
                    color: Theme.accent
                    opacity: fieldArea.containsMouse ? 0.16 : 0.06
                    radius: fieldArea.field.type === "radio" ? Math.min(width, height) / 2 : 1
                }
                onClicked: mouse => {
                    // Later: what it does redraws the page, and this with it.
                    const page = pageView.page, field = fieldArea.field
                    const under = fieldArea.mapToItem(view, 0, fieldArea.height)
                    const fromTop = mouse.y / view.zoom
                    Qt.callLater(() => view.pressField(page, field, under, fromTop))
                }
            }
        }

        // "Sign here" by each unsigned signature field, in Fill & Sign (while form fields
        // are on, as `fields` is empty otherwise): a click signs it,
        // with the saved signatures to choose from (or a new one), as a click on the field.
        Repeater {
            model: view.signing ? pageView.fields.filter(f => f.type === "signature" && !f.signed && !f.readOnly) : []
            AbstractButton {
                id: signHere
                required property var modelData
                objectName: "signHere-" + modelData.name
                readonly property real fieldX: modelData.x * view.zoom
                width: 74
                height: 20
                // Left of the field, pointing at it; inside it if there's no room.
                x: fieldX >= width + 4 ? fieldX - width - 2 : fieldX + 2
                y: (modelData.y + modelData.height / 2) * view.zoom - height / 2
                z: 2
                hoverEnabled: true
                focusPolicy: Qt.NoFocus
                ToolTip.visible: hovered
                ToolTip.delay: 600
                ToolTip.text: qsTr("Sign this field")
                contentItem: Text {
                    text: qsTr("Sign here")
                    color: "white"
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    leftPadding: 7
                    verticalAlignment: Text.AlignVCenter
                }
                background: Shape {
                    preferredRendererType: Shape.CurveRenderer
                    opacity: signHere.pressed ? 0.75 : 1
                    ShapePath {
                        strokeWidth: 0
                        strokeColor: "transparent"
                        fillColor: signHere.hovered ? "#d9480f" : "#f05a1a"
                        startX: 3; startY: 0
                        PathLine { x: signHere.width - 8; y: 0 }
                        PathLine { x: signHere.width; y: signHere.height / 2 }
                        PathLine { x: signHere.width - 8; y: signHere.height }
                        PathLine { x: 3; y: signHere.height }
                        PathArc { x: 0; y: signHere.height - 3; radiusX: 3; radiusY: 3 }
                        PathLine { x: 0; y: 3 }
                        PathArc { x: 3; y: 0; radiusX: 3; radiusY: 3 }
                    }
                }
                onClicked: {
                    const page = pageView.page, field = modelData
                    const under = signHere.mapToItem(view, 0, signHere.height)
                    Qt.callLater(() => view.pressField(page, field, under))
                }
            }
        }

        // Post-its in the margin for marks that carry a note; a click opens the note. A
        // caret's is a tile in its colour with the edit's symbol (^ to insert, a text cursor
        // to replace), as in the Apple app.
        Repeater {
            model: view.noteMarkers(pageView.page, pageView.annotations)
            PostItIcon {
                required property var modelData
                readonly property bool caret: modelData.kind === "caret"
                objectName: "noteMarker"
                x: modelData.x * view.zoom - width / 2
                y: modelData.y * view.zoom - height / 2
                size: view.markerSize
                color: Qt.alpha(modelData.color, 1)
                symbol: !caret ? "" : modelData.replaces ? "text-cursor" : "caret"
                ToolTip.visible: markerArea.containsMouse && !view.openNote
                ToolTip.delay: 400
                ToolTip.text: !caret ? modelData.contents
                    : modelData.replaces ? qsTr("%1 → %2").arg(modelData.replacedText).arg(modelData.contents)
                    : qsTr("Insert: %1").arg(modelData.contents)
                MouseArea {
                    id: markerArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        view.forceActiveFocus()
                        view.select(pageView.page, modelData.id)
                        view.editNote(pageView.page, modelData.id, false)
                    }
                }
            }
        }
    }

    // One end of a mark's text: a line the height of the line of text, with a small
    // triangle outside it pointing into the mark: above at the start, below at the end.
    // It turns with the text. In a darker shade of the mark's colour.
    component RangeHandle: Shape {
        id: handle
        /// Where it goes, as rangeEnd() gives it, or null.
        property var end: null
        property bool isStart
        property color color
        readonly property color shade: Qt.rgba(color.r * 0.7, color.g * 0.7, color.b * 0.7, 1)
        /// The end of the bar the triangle is at, and how far it rises from there.
        readonly property string corner: isStart ? "top" : "bottom"
        readonly property real beyond: isStart ? 7 : -7

        /// In the page item's pixels: from the top or bottom of the letters, `along` the
        /// text into the mark and `rise` towards the top of the letters.
        function at(corner, along, rise) {
            if (!end)
                return Qt.point(0, 0)
            const p = end[corner]
            return Qt.point(p.x * view.zoom + end.inward.x * along + end.up.x * rise,
                            p.y * view.zoom + end.inward.y * along + end.up.y * rise)
        }

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            fillColor: handle.shade
            strokeColor: "transparent"
            PathPolyline {
                path: [handle.at("top", -1, 0), handle.at("top", 1, 0), handle.at("bottom", 1, 0),
                       handle.at("bottom", -1, 0), handle.at("top", -1, 0)]
            }
        }
        ShapePath {
            fillColor: handle.shade
            strokeColor: "transparent"
            PathPolyline {
                path: [handle.at(handle.corner, -1, 0), handle.at(handle.corner, 5, handle.beyond / 2),
                       handle.at(handle.corner, -1, handle.beyond), handle.at(handle.corner, -1, 0)]
            }
        }
    }

    // ---- Links --------------------------------------------------------------------

    /// Follows link `index` of `page`: within the document it goes to the target, other
    /// links open in the browser or mail app.
    function followLink(page, index) {
        const link = document.links(page)[index]
        if (!link)
            return
        linkHovered(-1, -1)
        if (link.uri !== "")
            Qt.openUrlExternally(link.uri)
        else
            jumpTo(link.page, link.targetY)
    }

    /// The link being hovered ({ page, index }), shown in a preview after a short pause.
    property var hoveredLink: null

    function linkHovered(page, index) {
        if (page < 0 || index < 0) {
            hoveredLink = null
            linkPreviewTimer.stop()
            linkPreview.preview = ({})
            return
        }
        if (hoveredLink && hoveredLink.page === page && hoveredLink.index === index)
            return
        hoveredLink = { page: page, index: index }
        linkPreview.preview = ({})
        linkPreviewTimer.restart()
    }

    Timer {
        id: linkPreviewTimer
        interval: 350
        onTriggered: {
            const link = view.hoveredLink
            if (!link)
                return
            const preview = view.document.linkPreview(link.page, link.index)
            const rect = view.document.links(link.page)[link.index]
            const topLeft = view.viewPoint(link.page, rect.x, rect.y)
            if (!preview.caption || !topLeft)
                return
            view.linkAnchor = Qt.rect(topLeft.x, topLeft.y, rect.width * view.zoom, rect.height * view.zoom)
            linkPreview.preview = preview
        }
    }

    /// The hovered link's rectangle in view coordinates.
    property rect linkAnchor

    LinkPreview {
        id: linkPreview
        objectName: "linkPreview"
        parent: view
        z: 10
        document: view.document
        visible: preview.caption !== undefined
        // Below the link, or above it when there's no room; kept inside the view.
        x: Math.max(8, Math.min(view.linkAnchor.x, view.width - width - 8))
        y: view.linkAnchor.y + view.linkAnchor.height + 6 + height <= view.height - 8
            ? view.linkAnchor.y + view.linkAnchor.height + 6
            : Math.max(view.chromeInset, view.linkAnchor.y - height - 6)
    }
    onContentYChanged: {
        if (hoveredLink)
            linkHovered(-1, -1)
        historyNoteScroll()
    }

    // ---- Loupe --------------------------------------------------------------------
    // A magnified view of the page centred on the pointer. The page is drawn once at the
    // loupe's zoom and moved under the lens, so following the pointer costs nothing.

    property bool loupeEnabled: false
    /// Where the pointer is: { page, x, y } in page points, or null off the pages.
    property var loupeAt: null
    onLoupeEnabledChanged: if (!loupeEnabled) loupeAt = null

    Item {
        id: loupe
        objectName: "loupe"
        parent: view
        z: 9
        readonly property var shape: AppSettings.currentLoupeShape
        readonly property real magnification: AppSettings.loupeMagnification
        readonly property var at: view.loupeAt
        readonly property point centre: at ? (view.viewPoint(at.page, at.x, at.y) || Qt.point(-1000, -1000))
                                           : Qt.point(-1000, -1000)
        readonly property size points: at ? view.document.pageSize(at.page, view.document.layoutRevision) : Qt.size(1, 1)
        readonly property real scale: view.zoom * magnification

        visible: view.loupeEnabled && at !== null
        enabled: false
        width: shape.width
        height: shape.height
        x: centre.x - width / 2
        y: centre.y - height / 2

        Rectangle {
            anchors.fill: parent
            anchors.margins: -1
            radius: loupe.shape.radius + 1
            color: "transparent"
            border.color: Qt.rgba(0, 0, 0, 0.3)
            border.width: 10
            opacity: 0.25
        }

        Item {
            id: lensContent
            anchors.fill: parent
            // The software renderer has no shader effects: a plain rectangular clip there.
            clip: GraphicsInfo.api === GraphicsInfo.Software
            layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
            layer.effect: MultiEffect {
                maskEnabled: true
                maskSource: lensMask
                maskThresholdMin: 0.5
                maskSpreadAtMin: 1
            }

            Rectangle {
                anchors.fill: parent
                color: Theme.paper
            }
            Image {
                asynchronous: true
                smooth: true
                source: loupe.at ? "image://pages/" + view.document.docId + "/" + loupe.at.page + "/"
                                   + AppSettings.pageAppearance + "/"
                                   + (view.document.revision, view.document.pageRevision(loupe.at.page)) : ""
                sourceSize.width: Math.min(8192, Math.round(loupe.points.width * loupe.scale * Screen.devicePixelRatio))
                width: loupe.points.width * loupe.scale
                height: loupe.points.height * loupe.scale
                x: loupe.at ? loupe.width / 2 - loupe.at.x * loupe.scale : 0
                y: loupe.at ? loupe.height / 2 - loupe.at.y * loupe.scale : 0
            }
        }
        Item {
            id: lensMask
            anchors.fill: parent
            layer.enabled: true
            visible: false
            Rectangle {
                anchors.fill: parent
                radius: loupe.shape.radius
            }
        }

        // A dark hairline outside a light ring, readable on any page colour.
        Rectangle {
            anchors.fill: parent
            radius: loupe.shape.radius
            color: "transparent"
            border.color: Qt.rgba(1, 1, 1, 0.6)
            border.width: 3
        }
        Rectangle {
            anchors.fill: parent
            radius: loupe.shape.radius
            color: "transparent"
            border.color: Qt.rgba(0, 0, 0, 0.35)
            border.width: 1
        }
    }

    // ---- Selected annotation -------------------------------------------------------
    // With the select tool a click picks an annotation: it's outlined, with a bar above it
    // for its colour, line width, note and delete. Notes, drawings and areas move with a
    // drag; an area has grips to resize it, and a mark handles at its ends to change the
    // text it covers. With a markup tool, a click (not a drag) on a mark selects it.

    /// The selected annotation: { page, id }, or null.
    property var selectedAnnotation: null
    /// The selected annotation as the document has it now (see PdfDocument.annotations).
    readonly property var selectedItem: {
        const s = selectedAnnotation
        if (!s || document.status !== PdfDocument.Ready || document.revision < 0)
            return null
        return document.annotations(s.page).find(a => a.id === s.id) || null
    }
    // Deleted, or its adding undone: nothing is selected.
    onSelectedItemChanged: if (selectedAnnotation && !selectedItem) Qt.callLater(dropMissingSelection)
    function dropMissingSelection() {
        if (selectedAnnotation && !selectedItem)
            selectedAnnotation = null
    }
    /// True while the selected annotation is being dragged.
    property bool editingAnnotation: false

    // Pages added, removed or turned, or the file read again: what was picked by page
    // number may now be elsewhere.
    Connections {
        target: view.document
        function onLayoutChanged() {
            view.closeNote()
            view.dropTextEdit()
            view.selectedAnnotation = null
            view.selection.clear()
        }
    }

    function select(page, id) {
        selectedAnnotation = id > 0 ? { page: page, id: id } : null
    }

    function deleteSelected() {
        // The box being typed in: emptied, it goes.
        if (textEdit) {
            textEditor.clear()
            endTextEdit(false)
            return true
        }
        const s = selectedAnnotation
        if (!s)
            return false
        selectedAnnotation = null
        return document.removeAnnotation(s.page, s.id)
    }

    function isMarkup(a) {
        return a.kind === "highlight" || a.kind === "underline" || a.kind === "squiggly" || a.kind === "strikeout"
    }
    /// Notes, drawings, areas and text boxes move; marks stay on their text.
    function isMovable(a) {
        return a.kind === "note" || a.kind === "ink" || a.kind === "area" || a.kind === "text" || a.kind === "stamp"
    }
    function displayName(a) {
        switch (a.kind) {
        case "highlight": return qsTr("Highlight")
        case "underline": return qsTr("Underline")
        case "squiggly": return qsTr("Squiggly")
        case "strikeout": return a.partner > 0 ? qsTr("Replace Text") : qsTr("Strikethrough")
        case "caret": return a.replaces ? qsTr("Replace Text") : qsTr("Insert Text")
        case "note": return qsTr("Note")
        case "ink": return isLine(a) ? qsTr("Line") : qsTr("Drawing")
        case "area": return qsTr("Area")
        case "text": return qsTr("Text Box")
        case "stamp": return a.stampKind === "Signature" ? qsTr("Signature") : qsTr("Stamp")
        }
        return qsTr("Annotation")
    }

    function sameColor(a, b) {
        a = Qt.lighter(a, 1)
        b = Qt.lighter(b, 1)
        return Math.abs(a.r - b.r) < 0.01 && Math.abs(a.g - b.g) < 0.01 && Math.abs(a.b - b.b) < 0.01
    }

    function inside(r, x, y, reach) {
        return x >= r.x - reach && x <= r.x + r.width + reach && y >= r.y - reach && y <= r.y + r.height + reach
    }

    /// Whether page point (x, y) is on annotation `a`: on a marked line, near a drawing's
    /// strokes, near an area's outline (so the text inside it stays selectable).
    function hits(a, x, y) {
        const reach = 3
        if (a.kind === "area") {
            if (!inside(a, x, y, reach))
                return false
            const inset = a.lineWidth + reach
            return a.width <= 2 * inset || a.height <= 2 * inset
                || !inside(Qt.rect(a.x + inset, a.y + inset, a.width - 2 * inset, a.height - 2 * inset), x, y, 0)
        }
        if (a.lines.length > 0)
            return a.lines.some(line => inside(line, x, y, reach))
        if (a.kind === "ink") {
            if (!inside(a, x, y, reach))
                return false
            const near = a.lineWidth / 2 + reach
            for (const stroke of a.strokes) {
                for (let k = 0; k < stroke.length; ++k) {
                    const p = stroke[k]
                    const q = stroke[Math.max(0, k - 1)]
                    // Distance from (x, y) to the segment q–p.
                    const dx = p.x - q.x, dy = p.y - q.y
                    const length = dx * dx + dy * dy
                    const t = length > 0 ? Math.max(0, Math.min(1, ((x - q.x) * dx + (y - q.y) * dy) / length)) : 0
                    if (Math.hypot(x - q.x - t * dx, y - q.y - t * dy) <= near)
                        return true
                }
            }
            return false
        }
        return inside(a, x, y, reach)
    }

    /// The topmost annotation of `annotations` at page point (x, y), or null.
    function annotationAt(annotations, x, y) {
        for (let i = annotations.length - 1; i >= 0; --i) {
            if (hits(annotations[i], x, y))
                return annotations[i]
        }
        return null
    }

    /// The eight grips of a selected area: x and y say which sides they move (-1 left or
    /// top, 1 right or bottom, 0 neither).
    readonly property var resizeHandles: [
        { x: -1, y: -1, cursor: Qt.SizeFDiagCursor }, { x: 0, y: -1, cursor: Qt.SizeVerCursor },
        { x: 1, y: -1, cursor: Qt.SizeBDiagCursor }, { x: 1, y: 0, cursor: Qt.SizeHorCursor },
        { x: 1, y: 1, cursor: Qt.SizeFDiagCursor }, { x: 0, y: 1, cursor: Qt.SizeVerCursor },
        { x: -1, y: 1, cursor: Qt.SizeBDiagCursor }, { x: -1, y: 0, cursor: Qt.SizeHorCursor }
    ]

    /// The grips annotation `a` has: an area's eight; a text box's left and right ones,
    /// which set its width (its height follows its text).
    function handlesOf(a) {
        return a.kind === "area" ? resizeHandles : a.kind === "text" ? resizeHandles.filter(h => h.y === 0)
             : a.kind === "stamp" ? resizeHandles.filter(h => h.x !== 0 && h.y !== 0) : []
    }

    /// The grip of area or text box `a` at page point (x, y), or null.
    function resizeHandleAt(a, x, y) {
        const reach = 7 / zoom
        return handlesOf(a).find(h => Math.hypot(a.x + a.width * (h.x + 1) / 2 - x,
                                                  a.y + a.height * (h.y + 1) / 2 - y) <= reach) || null
    }

    /// Area `a`'s outer rectangle with grip `h`'s sides moved by (dx, dy). Sides stop a
    /// little apart (they don't cross over) and stay on the page.
    function resized(a, h, dx, dy, page) {
        if (a.kind === "stamp") {
            // From a corner, keeping its proportions; the opposite corner stays.
            const ax = h.x < 0 ? a.x + a.width : a.x, ay = h.y < 0 ? a.y + a.height : a.y
            let scale = Math.max((a.width + h.x * dx) / a.width, (a.height + h.y * dy) / a.height)
            scale = Math.max(scale, 8 / Math.min(a.width, a.height))
            scale = Math.min(scale, (h.x < 0 ? ax : page.width - ax) / a.width,
                             (h.y < 0 ? ay : page.height - ay) / a.height)
            const w = a.width * scale, hh = a.height * scale
            return Qt.rect(h.x < 0 ? ax - w : ax, h.y < 0 ? ay - hh : ay, w, hh)
        }
        const minimum = a.kind === "text" ? Math.max(a.textStyle.size * 1.5, 12) : 4 + a.lineWidth * 2
        let left = a.x, right = a.x + a.width, top = a.y, bottom = a.y + a.height
        if (h.x < 0) left = Math.min(Math.max(left + dx, 0), right - minimum)
        if (h.x > 0) right = Math.max(Math.min(right + dx, page.width), left + minimum)
        if (h.y < 0) top = Math.min(Math.max(top + dy, 0), bottom - minimum)
        if (h.y > 0) bottom = Math.max(Math.min(bottom + dy, page.height), top + minimum)
        return Qt.rect(left, top, right - left, bottom - top)
    }

    /// Where the handle at one end of `line` goes, in page points: { top, bottom } of the
    /// letters there, { inward } one point into the mark and { up } one to their top.
    function rangeEnd(line, atStart) {
        const left = line.x, right = line.x + line.width, top = line.y, bottom = line.y + line.height
        const s = atStart ? 1 : -1
        if (line.direction === "up") {
            const y = atStart ? bottom : top
            return { top: Qt.point(left, y), bottom: Qt.point(right, y), inward: Qt.point(0, -s), up: Qt.point(-1, 0) }
        }
        if (line.direction === "down") {
            const y = atStart ? top : bottom
            return { top: Qt.point(right, y), bottom: Qt.point(left, y), inward: Qt.point(0, s), up: Qt.point(1, 0) }
        }
        const x = atStart ? left : right
        return { top: Qt.point(x, top), bottom: Qt.point(x, bottom), inward: Qt.point(s, 0), up: Qt.point(0, -1) }
    }

    /// The cursor over a handle of mark `a`, which moves the way the text runs.
    function rangeCursor(a, end) {
        const ends = markupEnds(a)
        const direction = (end === "start" ? ends.start : ends.end).direction
        return direction === "up" || direction === "down" ? Qt.SizeVerCursor : Qt.SizeHorCursor
    }

    /// A mark's first and last lines: { start, end }.
    function markupEnds(a) {
        const lines = a.lines.length > 0 ? a.lines.slice() : [Qt.rect(a.x, a.y, a.width, a.height)]
        // Down the page, then along the line; turned with the text.
        const direction = lines[0].direction
        const down = l => direction === "up" ? l.x : direction === "down" ? -(l.x + l.width) : l.y
        const along = l => direction === "up" ? -(l.y + l.height) : direction === "down" ? l.y : l.x
        lines.sort((p, q) => Math.abs(down(p) - down(q)) > 2 ? down(p) - down(q) : along(p) - along(q))
        return { start: lines[0], end: lines[lines.length - 1] }
    }

    /// "start" or "end" when page point (x, y) is on that end's handle of mark `a`: the
    /// line at the start of its first line or the end of its last, with its triangle.
    function markupEndAt(a, x, y) {
        const ends = markupEnds(a)
        const reach = 7 / zoom
        const triangle = 9 / zoom
        const slack = 3 / zoom
        const near = (line, atStart) => {
            const end = rangeEnd(line, atStart)
            const dx = x - end.bottom.x, dy = y - end.bottom.y
            const rise = dx * end.up.x + dy * end.up.y
            const height = Math.abs(end.top.x - end.bottom.x) + Math.abs(end.top.y - end.bottom.y)
            if (rise < -(atStart ? slack : triangle) || rise > height + (atStart ? triangle : slack))
                return -1
            const d = Math.abs(dx * end.inward.x + dy * end.inward.y)
            return d <= reach ? d : -1
        }
        const start = near(ends.start, true)
        const end = near(ends.end, false)
        if (start >= 0 && (end < 0 || start <= end))
            return "start"
        return end >= 0 ? "end" : ""
    }

    /// Whether annotation `a` has a line width to change: a drawing or an area. Others
    /// (marks and notes) take their opacity from their colour.
    function usesLineWidth(a) { return a.kind === "ink" || a.kind === "area" }

    /// Gives the selected annotation `color`; a mark or a note takes its alpha as opacity.
    function colourSelected(color) {
        const opaque = Qt.rgba(color.r, color.g, color.b, 1)
        // The text being typed: its colour.
        if (textEdit)
            return setTextEditStyle({ color: opaque.toString() })
        const s = selectedAnnotation
        const a = selectedItem
        if (!s || !a)
            return
        if (a.kind === "stamp") {
            // The next of its kind takes it too.
            const inks = Object.assign({}, stampInks)
            inks[inkKey(a.stampKind)] = opaque
            stampInks = inks
            return document.setStampColor(s.page, s.id, opaque)
        }
        if (usesLineWidth(a) || a.kind === "text" || Math.abs(a.opacity - color.a) < 0.001)
            return document.setAnnotationColor(s.page, s.id, opaque)
        document.beginChanges(qsTr("Change Colour"))
        document.setAnnotationColor(s.page, s.id, opaque)
        document.setAnnotationOpacity(s.page, s.id, color.a)
        document.endChanges()
    }

    /// Applies `change` to the selected annotation ({ page, id }), if there is one.
    function styleSelected(change) {
        const s = selectedAnnotation
        if (s)
            change(s)
    }

    /// The selected annotation's bar: its quick actions, colour (with opacity, for marks and
    /// notes), note and delete. A line's or an area's other settings are in the format bar.
    Island {
        id: annotationBar
        objectName: "annotationBar"
        parent: view
        z: 10
        /// The selected annotation, or the text box being typed in.
        readonly property var item: view.textEdit ? textEditor.item
                                    : view.selectedAnnotation ? view.selectedItem : null
        readonly property int page: view.textEdit ? view.textEdit.page
                                    : view.selectedAnnotation ? view.selectedAnnotation.page : -1
        readonly property point at: item
            ? (view.viewPoint(page, item.x, item.y) || Qt.point(-1000, -1000))
            : Qt.point(-1000, -1000)
        readonly property bool hasNote: item !== null && item.contents.trim() !== ""
        readonly property bool isStamp: item !== null && item.kind === "stamp"
        /// Ours can be redrawn in another ink; pictures, vector signatures and other apps'
        /// stamps keep their own colours.
        readonly property bool recolourable: isStamp && !!item.recolourable
        readonly property var colours: recolourable ? view.stampColours : isStamp ? []
                                     : Theme.colorsFor(item ? item.kind : "")
        /// Marks and notes: their opacity is part of their colour.
        readonly property bool colourHasOpacity: item !== null && !view.usesLineWidth(item) && item.kind !== "text"
                                                 && item.kind !== "stamp"
        readonly property bool presetColour: item !== null && (!colourHasOpacity || item.opacity >= 0.999)
            && colours.some(c => view.sameColor(item.color, c.color))
        visible: item !== null && view.openNote === null && !view.editingAnnotation && at.x > -1000
        // Centred above it, always: it scrolls with the page, under the toolbar and out of
        // the window, rather than jumping below.
        x: item ? Math.max(8, Math.min(at.x + item.width * view.zoom / 2 - width / 2, view.width - width - 8)) : 0
        y: item ? at.y - 4 - height - 8 : 0

        Repeater {
            model: annotationBar.colours
            AbstractButton {
                required property var modelData
                objectName: "annotationColor-" + modelData.name
                readonly property bool current: annotationBar.item !== null && annotationBar.presetColour
                                                && view.sameColor(annotationBar.item.color, modelData.color)
                width: 24
                height: 28
                hoverEnabled: true
                focusPolicy: Qt.NoFocus
                ToolTip.visible: hovered
                ToolTip.delay: 600
                ToolTip.text: modelData.title
                contentItem: Item {
                    Rectangle {
                        anchors.centerIn: parent
                        width: parent.parent.hovered ? 17 : 15
                        height: width
                        radius: width / 2
                        color: modelData.color
                        border.color: parent.parent.current ? Theme.text : Qt.rgba(0, 0, 0, 0.15)
                        border.width: parent.parent.current ? 2 : 0.5
                    }
                }
                background: null
                onClicked: view.colourSelected(Qt.color(modelData.color))
            }
        }
        ColorWell {
            objectName: "annotationCustomColour"
            visible: !annotationBar.isStamp || annotationBar.recolourable
            anchors.verticalCenter: parent.verticalCenter
            size: 15
            allowsOpacity: annotationBar.colourHasOpacity
            isSelected: annotationBar.item !== null && !annotationBar.presetColour
            selectedColor: annotationBar.item
                ? Qt.rgba(annotationBar.item.color.r, annotationBar.item.color.g, annotationBar.item.color.b,
                          annotationBar.colourHasOpacity ? annotationBar.item.opacity : 1)
                : "transparent"
            onChosen: color => view.colourSelected(color)
        }
        Rectangle {
            visible: !annotationBar.isStamp || annotationBar.recolourable
            width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: Theme.separator
        }
        ChromeButton {
            objectName: "annotationNote"
            // A sticky note is its note: it opens with a click; a text box's text is its own.
            // Fill & Sign's stamps, marks and signatures take none.
            visible: annotationBar.item !== null && annotationBar.item.kind !== "note" && annotationBar.item.kind !== "text"
                     && annotationBar.item.kind !== "stamp"
            iconName: "sticky-note"
            // A caret's note is the text it inserts.
            tip: annotationBar.item && annotationBar.item.kind === "caret" ? qsTr("Edit Text")
               : annotationBar.hasNote ? qsTr("Edit Note") : qsTr("Add Note")
            onClicked: {
                const s = view.selectedAnnotation
                if (s)
                    view.editNote(s.page, s.id, false)
            }
        }
        ChromeButton {
            objectName: "annotationEditText"
            visible: annotationBar.item !== null && annotationBar.item.kind === "text" && view.textEdit === null
            iconName: "text-cursor"
            tip: qsTr("Edit Text")
            onClicked: {
                const s = view.selectedAnnotation
                if (s)
                    view.beginTextEdit(s.page, s.id)
            }
        }
        ChromeButton {
            objectName: "annotationDelete"
            iconName: "trash-2"
            tip: annotationBar.item ? qsTr("Delete %1").arg(view.displayName(annotationBar.item)) : ""
            onClicked: view.deleteSelected()
        }
    }

    // ---- Text boxes -----------------------------------------------------------------
    // The text tool places a box: a click one that grows with its text, a drag one with
    // a width, its text wrapping. Typing happens in an editor over the box, laid out as the
    // box is drawn (see TextLayout.h), at the page's zoom; meanwhile the box itself, if it
    // is in the document already, is left out of the page's drawing. A new box is added
    // once typing ends with text in it; an existing one changes in one step then, or goes
    // if it was emptied. As in the Apple app (EditorState's text editing).

    /// The text box being typed in: { page, id (0: new), x, y (its top-left corner, page
    /// points), width (0: it grows with its text), style (see PdfDocument.textStyleMap),
    /// text (as it was), styled (its style changed) }, or null.
    property var textEdit: null
    /// The box being typed in as an annotation (see PdfDocument.annotations), for the bars.
    readonly property var textEditItem: textEditor.item

    /// Puts the cursor back in the box being typed in (after a change in the format bar).
    function focusTextEdit() {
        if (textEdit)
            textEditor.focusInput()
    }

    /// The text tool's style, as a text box's.
    function toolTextStyle() {
        const t = AppSettings.toolStyle("text")
        return { family: t.family, size: t.size, bold: !!t.bold, italic: !!t.italic, color: t.color,
                 align: t.align, background: t.background ? t.background : null, fontFamily: t.fontFamily || "" }
    }

    /// Starts typing in a new box in the text tool's style, its top-left corner at
    /// `topLeft` (kept on the page), `width` wide or growing with its text (0).
    function newTextBox(page, topLeft, width, text, textStyle) {
        endTextEdit(false)
        closeNote()
        const style = textStyle || toolTextStyle()
        const size = document.textBoxSize(text || "", style, width)
        const pageSize = document.pageSize(page, document.layoutRevision)
        selectedAnnotation = null
        textEdit = { page: page, id: 0, width: width, style: style, text: text || "", styled: false,
                     x: Math.max(0, Math.min(topLeft.x, pageSize.width - size.width)),
                     y: Math.max(0, Math.min(topLeft.y, pageSize.height - size.height)) }
        textEditor.start(text || "")
    }

    /// Starts typing in a new box on `blank` (see PdfDocument.blanks): as wide as it, the
    /// text on its line, in the Text tool's style at the size of the form's text there.
    /// The Date tool writes today's date there.
    function typeInBlank(page, blank) {
        const style = blankTextStyle(blank)
        const m = document.textMetrics(style)
        const text = tool === "date" ? AppSettings.dateString(AppSettings.dateStyle) : ""
        newTextBox(page, Qt.point(blank.x - m.side, blank.baseline - m.baseline - m.top), blank.width + 2 * m.side, text,
                   style)
        textEdit = Object.assign({}, textEdit, { blank: blank })
    }

    /// The Text tool's style at the size of the form's text by `blank` (to the half point,
    /// within reason), or as it is where there is none to go by.
    function blankTextStyle(blank) {
        const style = toolTextStyle()
        if (blank.fontSize > 0)
            style.size = Math.min(Math.max(Math.round(blank.fontSize * 2) / 2, 6), 36)
        return style
    }

    /// Starts typing in text box `id`.
    function beginTextEdit(page, id) {
        endTextEdit(false)
        closeNote()
        const a = document.annotations(page).find(a => a.id === id)
        if (!a || a.kind !== "text")
            return
        select(page, id)
        textEdit = { page: page, id: id, x: a.x, y: a.y, width: a.growsWithText ? 0 : a.width,
                     style: a.textStyle, text: a.contents, styled: false }
        document.setHiddenFromDrawing(page, id)
        textEditor.start(a.contents)
    }

    /// Changes the style of the box being typed in (applied when typing ends).
    function setTextEditStyle(changes) {
        if (textEdit)
            textEdit = Object.assign({}, textEdit, { style: Object.assign({}, textEdit.style, changes), styled: true })
    }

    /// Stops typing: a new box is added with its text, an existing one changed; either
    /// goes if it's left empty. `keepSelected`: the box stays selected, for its bar.
    function endTextEdit(keepSelected) {
        const t = textEdit
        if (!t)
            return
        const text = textEditor.text()
        textEdit = null
        textEditor.stop()
        const empty = text.trim() === ""
        if (t.id === 0) {
            if (!empty) {
                const id = document.addTextBox(t.page, Qt.point(t.x, t.y), t.width, t.style, text)
                if (keepSelected)
                    select(t.page, id)
            }
        } else {
            document.setHiddenFromDrawing(-1, 0)
            if (empty) {
                document.removeAnnotation(t.page, t.id)
            } else if (t.styled || text !== t.text) {
                document.beginChanges("Edit Text")
                if (t.styled)
                    document.setTextBoxStyle(t.page, t.id, t.style)
                if (text !== t.text)
                    document.setTextBoxText(t.page, t.id, text)
                document.endChanges()
            }
            if (!keepSelected && selectedAnnotation && selectedAnnotation.id === t.id)
                selectedAnnotation = null
        }
        forceActiveFocus()
    }

    /// Stops typing and drops what was typed (the pages changed under it).
    function dropTextEdit() {
        if (!textEdit)
            return
        textEdit = null
        textEditor.stop()
        document.setHiddenFromDrawing(-1, 0)
    }

    Item {
        id: textEditor
        objectName: "textEditor"
        parent: view
        z: 8
        readonly property var edit: view.textEdit
        readonly property var metrics: edit ? view.document.textMetrics(edit.style)
                                            : { lineHeight: 15, baseline: 11, side: 2, top: 3, family: "" }
        /// The box, page points: as the text would make it now.
        readonly property size boxSize: edit ? view.document.textBoxSize(input.text, edit.style, edit.width) : Qt.size(0, 0)
        readonly property point at: edit ? (view.viewPoint(edit.page, edit.x, edit.y) || Qt.point(-10000, -10000))
                                         : Qt.point(-10000, -10000)
        /// The box as an annotation, for its bar and the format bar.
        readonly property var item: edit ? { kind: "text", id: edit.id, x: edit.x, y: edit.y, width: boxSize.width,
                                             height: boxSize.height, color: edit.style.color, opacity: 1,
                                             contents: input.text, lineWidth: 0, textStyle: edit.style,
                                             growsWithText: edit.width === 0 }
                                         : null
        readonly property real zoom: view.zoom
        readonly property string appearance: AppSettings.pageAppearance

        visible: edit !== null
        x: at.x
        y: at.y
        width: boxSize.width * zoom
        height: boxSize.height * zoom

        function start(text) {
            input.text = text
            lines.apply()
            input.cursorPosition = input.length
            input.forceActiveFocus()
        }
        function stop() {
            input.text = ""
            lines.apply()
        }
        function clear() { input.text = "" }
        function focusInput() { input.forceActiveFocus() }
        function text() { return input.text }

        Rectangle {
            anchors.fill: parent
            color: textEditor.edit && textEditor.edit.style.background
                   ? view.document.shownColor(textEditor.edit.style.background, textEditor.appearance) : "transparent"
        }
        Shape {
            anchors.fill: parent
            anchors.margins: -4
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: Theme.accent
                strokeWidth: 1.5
                fillColor: "transparent"
                strokeStyle: ShapePath.DashLine
                dashPattern: [4 / 1.5, 3 / 1.5]
                PathRectangle {
                    width: textEditor.width + 8
                    height: textEditor.height + 8
                    radius: 3
                }
            }
        }
        // Around the text, inside the box: a click puts the cursor in the text.
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.IBeamCursor
            onPressed: input.forceActiveFocus()
        }
        TextEdit {
            id: input
            objectName: "textEditorInput"
            readonly property var style: textEditor.edit ? textEditor.edit.style : null
            // The first baseline where the box draws it.
            x: textEditor.metrics.side * textEditor.zoom
            y: (textEditor.metrics.top + textEditor.metrics.baseline) * textEditor.zoom - lines.baseline
            width: Math.max(1, textEditor.width - 2 * textEditor.metrics.side * textEditor.zoom)
            textFormat: TextEdit.PlainText
            wrapMode: textEditor.edit && textEditor.edit.width > 0 ? TextEdit.Wrap : TextEdit.NoWrap
            horizontalAlignment: !style || style.align === "left" ? TextEdit.AlignLeft
                                 : style.align === "center" ? TextEdit.AlignHCenter : TextEdit.AlignRight
            font.family: textEditor.metrics.family
            // An installed font's own style ("Demi Bold"), where it has one.
            font.styleName: textEditor.metrics.styleName || ""
            font.pixelSize: Math.max(1, (style ? style.size : 14) * textEditor.zoom)
            font.bold: !!style && style.bold
            font.italic: !!style && style.italic
            // Drawn without kerning or hinting, as the box is: hinting rounds each letter's
            // width to whole pixels (Windows), so lines would wrap elsewhere.
            font.kerning: false
            font.hintingPreference: Font.PreferNoHinting
            color: style ? view.document.shownColor(style.color, textEditor.appearance) : "black"
            selectByMouse: true
            selectionColor: Theme.textSelection
            selectedTextColor: color
            Keys.onEscapePressed: view.endTextEdit(true)
            Keys.onPressed: event => {
                // Ctrl+Return (⌘Return) stops typing; Return starts a new line.
                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                        && (event.modifiers & Qt.ControlModifier)) {
                    view.endTextEdit(true)
                    event.accepted = true
                }
            }
        }
        FixedLineHeight {
            id: lines
            document: input.textDocument
            lineHeight: textEditor.metrics.lineHeight * textEditor.zoom
        }
    }

    // ---- Signatures and stamps --------------------------------------------------------
    // The Signature and Stamp tools place what their ▾ picked (StampLibrary choices): a
    // click places it at its usual size, centred there; a drag sizes it, keeping its
    // proportions. A click on an empty signature field signs it. As in the Apple app.

    /// What the Signature tool places: the one picked, else the first saved; "" if none.
    readonly property string signatureChoice: {
        const signatures = StampLibrary.signatures
        if (signatures.some(s => s.id === AppSettings.activeSignature))
            return AppSettings.activeSignature
        return signatures.length > 0 ? signatures[0].id : ""
    }
    /// What the Image tool places: the one picked, else the first saved; "" if none.
    readonly property string imageChoice: {
        const images = StampLibrary.images
        if (images.some(s => s.id === AppSettings.activeImage))
            return AppSettings.activeImage
        return images.length > 0 ? images[0].id : ""
    }
    readonly property string stampChoice: tool === "signature" ? signatureChoice
        : tool === "image" ? imageChoice
        : tool === "check" ? "mark:Check"
        : tool === "cross" ? "mark:Cross"
        : (StampLibrary.revision >= 0 && StampLibrary.exists(AppSettings.activeStamp)) ? AppSettings.activeStamp
        : "standard:Approved"

    /// The colours stamps were last changed to, which the next ones of their kind take
    /// (by inkKey): signatures, stamps and marks each remember their own. As in the Apple app.
    property var stampInks: ({})
    /// Which remembered colour a choice, or a placed stamp's kind, goes by.
    function inkKey(choiceOrKind) {
        const k = String(choiceOrKind)
        if (k.startsWith("signature:") || k === "Signature")
            return "signature"
        if (k.startsWith("mark:") || k === "Check" || k === "Cross")
            return "mark"
        if (k.startsWith("image:") || k === "Image")
            return "image"
        return "stamp"
    }
    /// The colours stamps and signatures come in, for the selected one's bar.
    readonly property var stampColours: ["black", "navy", "blue", "red", "green"].map(name => ({
        name: name, title: ({ black: qsTr("Black"), navy: qsTr("Navy"), blue: qsTr("Blue"),
                              red: qsTr("Red"), green: qsTr("Green") })[name],
        color: ({ black: Qt.rgba(0.08, 0.08, 0.08, 1), navy: Qt.rgba(0.07, 0.13, 0.42, 1),
                  blue: Qt.rgba(0.12, 0.30, 0.75, 1), red: Qt.rgba(0.80, 0.12, 0.12, 1),
                  green: Qt.rgba(0.10, 0.55, 0.22, 1) })[name] }))

    /// Makes a new signature ("signature"), text stamp ("text") or image stamp ("image"),
    /// which the tool then places; `then` gets a new signature's choice.
    function createStamp(what, then) {
        if (what === "signature") {
            signatureDialog.show(choice => {
                AppSettings.activeSignature = choice
                if (then)
                    then(choice)
            })
        } else if (what === "text") {
            textStampDialog.show(choice => AppSettings.activeStamp = choice)
        } else {
            imageStampDialog.open()
        }
    }

    /// Places `choice` in its kind's remembered colour (see stampInks), if any.
    function addStamp(page, rect, choice) {
        const ink = stampInks[inkKey(choice)]
        return ink ? document.addStamp(page, rect, choice, ink) : document.addStamp(page, rect, choice)
    }

    /// The box a stamp press at `press` ({ x, y, size }) fills with the pointer at `p`:
    /// a click (pointer still near) its usual size centred there; a drag from the press
    /// to the pointer, keeping its proportions. Kept on the page.
    function stampBox(press, p, page) {
        const size = press.size
        if (!size || size.width <= 0 || size.height <= 0)
            return Qt.rect(press.x, press.y, 0, 0)
        const dx = p.x - press.x, dy = p.y - press.y
        let w, h, x, y
        if (Math.hypot(dx, dy) * zoom < 6) {
            const fit = Math.min(1, page.width / size.width, page.height / size.height)
            w = size.width * fit
            h = size.height * fit
            x = press.x - w / 2
            y = press.y - h / 2
        } else {
            let scale = Math.max(Math.abs(dx) / size.width, Math.abs(dy) / size.height)
            scale = Math.min(scale, (dx < 0 ? press.x : page.width - press.x) / size.width,
                             (dy < 0 ? press.y : page.height - press.y) / size.height)
            w = size.width * scale
            h = size.height * scale
            x = dx < 0 ? press.x - w : press.x
            y = dy < 0 ? press.y - h : press.y
        }
        return Qt.rect(Math.max(0, Math.min(page.width - w, x)), Math.max(0, Math.min(page.height - h, y)), w, h)
    }

    /// Puts `choice` on page `page` in `rect` and selects it.
    function placeStamp(page, rect, choice) {
        if (rect.width < 2 || rect.height < 2)
            return 0
        const id = addStamp(page, rect, choice)
        if (id > 0)
            select(page, id)
        return id
    }

    /// Signs signature field `field` with `choice`: as big as fits in it, centred.
    function signField(page, field, choice) {
        const size = StampLibrary.naturalSize(choice)
        if (size.width <= 0 || size.height <= 0)
            return
        const scale = Math.min(field.width / size.width, field.height / size.height)
        const w = size.width * scale, h = size.height * scale
        placeStamp(page, Qt.rect(field.x + (field.width - w) / 2, field.y + (field.height - h) / 2, w, h), choice)
    }

    SignatureDialog { id: signatureDialog; objectName: "signatureDialog" }
    TextStampDialog { id: textStampDialog; objectName: "textStampDialog" }
    FileDialog {
        id: imageStampDialog
        title: qsTr("Choose an Image")
        nameFilters: [qsTr("Images (*.png *.jpg *.jpeg *.gif *.bmp *.webp *.tif *.tiff)")]
        fileMode: FileDialog.OpenFile
        onAccepted: {
            const choice = StampLibrary.addImageStamp(selectedFile)
            if (choice !== "")
                AppSettings.activeImage = choice
        }
    }

    // ---- Form fields ----------------------------------------------------------------
    // A click on a field fills it in: a text field is typed in (an editor over it; Tab
    // and Shift+Tab go to the next and previous ones, Return or a click elsewhere keeps
    // what was typed, Esc drops it), a checkbox or radio button turns on or off, a combo
    // box or list shows its options, an empty signature field offers the saved signatures.
    // Each change is one undo step. Fields aren't added or removed.

    /// The option of list box `field` drawn `fromTop` down it (page units), or -1: rows
    /// 1.116 times its font size tall (12 if it fits the box), from twice its border down,
    /// from its first shown option, as MuPDF draws them (MuDocument's fixListAppearance).
    function listRow(field, fromTop) {
        if (fromTop === undefined || field.options.length === 0)
            return -1
        const size = field.fontSize > 0 ? field.fontSize : 12
        const row = field.firstRow + Math.floor((fromTop - field.border * 2 - size * 0.25) / (size * 1.116))
        return row < field.options.length ? Math.max(field.firstRow, row) : -1
    }

    /// The text field being typed in: { page, field (as PdfDocument.fields has it) }, or null.
    property var fieldEdit: null

    /// What a click on `field` of page `page` does; `under` is the view point under it,
    /// `fromTop` how far down the field it was (page units), if on the field.
    function pressField(page, field, under, fromTop) {
        endFieldEdit(true)
        forceActiveFocus()
        closeNote()
        endTextEdit(false)
        selectedAnnotation = null
        selection.clear()
        switch (field.type) {
        case "text":
            beginFieldEdit(page, field)
            break
        case "checkbox":
        case "radio":
            document.toggleField(page, field.id)
            break
        case "list": {
            // The row clicked is chosen, in the field (its options are drawn in it).
            const row = listRow(field, fromTop)
            if (row >= 0 && field.options[row] !== field.value)
                document.setFieldValue(page, field.id, field.options[row])
            break
        }
        case "combo":
            fieldMenu.field = { page: page, field: field }
            fieldMenu.popup(view, under.x, under.y + 2)
            break
        case "signature":
            if (StampLibrary.signatures.length === 0) {
                createStamp("signature", choice => signField(page, field, choice))
            } else {
                fieldSignatureMenu.field = { page: page, field: field }
                fieldSignatureMenu.popup(view, under.x, under.y + 2)
            }
            break
        }
    }

    function beginFieldEdit(page, field) {
        endFieldEdit(true)
        fieldEdit = { page: page, field: field }
        fieldEditor.start(field.value)
    }

    /// Stops typing in a field: `commit` keeps the text (one undo step).
    function endFieldEdit(commit) {
        const edit = fieldEdit
        if (!edit)
            return
        const text = fieldEditor.text()
        fieldEdit = null
        fieldEditor.stop()
        if (commit && text !== edit.field.value)
            document.setFieldValue(edit.page, edit.field.id, text)
        forceActiveFocus()
    }

    /// Tab and Shift+Tab: the next or previous text field, on any page.
    function moveFieldEdit(forward) {
        const edit = fieldEdit
        if (!edit)
            return
        endFieldEdit(true)
        const order = document.textFieldOrder()
        if (order.length === 0)
            return
        let index = order.findIndex(f => f.page === edit.page && f.id === edit.field.id)
        if (index < 0)
            index = forward ? -1 : 0
        const next = order[(index + (forward ? 1 : -1) + order.length) % order.length]
        const field = document.fields(next.page).find(f => f.id === next.id)
        if (!field)
            return
        const at = viewPoint(next.page, field.x, field.y)
        if (!at || at.y < chromeInset || at.y + field.height * zoom > height)
            goTo(next.page, Math.max(0, field.y - 60))
        Qt.callLater(() => beginFieldEdit(next.page, field))
    }

    Menu {
        id: fieldMenu
        objectName: "fieldMenu"
        property var field: null
        Repeater {
            model: fieldMenu.field ? fieldMenu.field.field.options : []
            MenuItem {
                required property string modelData
                text: modelData
                checkable: true
                checked: fieldMenu.field !== null && fieldMenu.field.field.value === modelData
                onTriggered: {
                    const f = fieldMenu.field
                    view.document.setFieldValue(f.page, f.field.id, modelData)
                }
            }
        }
    }

    StampMenu {
        id: fieldSignatureMenu
        objectName: "fieldSignatureMenu"
        property var field: null
        kind: "signature"
        onChosen: choice => {
            const f = field
            AppSettings.activeSignature = choice
            view.signField(f.page, f.field, choice)
        }
        onCreate: {
            const f = field
            view.createStamp("signature", choice => view.signField(f.page, f.field, choice))
        }
    }

    Item {
        id: fieldEditor
        objectName: "fieldEditor"
        parent: view
        z: 8
        readonly property var edit: view.fieldEdit
        readonly property var field: edit ? edit.field : null
        readonly property bool multiline: field !== null && field.multiline
        readonly property point at: edit ? (view.viewPoint(edit.page, field.x, field.y) || Qt.point(-10000, -10000))
                                         : Qt.point(-10000, -10000)
        /// The text size: the field's, or one that fits its height (as auto-sized fields draw).
        readonly property real fontSize: !field ? 12 : field.fontSize > 0 ? field.fontSize
            : multiline ? 12 : Math.max(6, Math.min(field.height * 0.7, 24))

        visible: edit !== null
        x: at.x
        y: at.y
        width: field ? field.width * view.zoom : 0
        height: field ? field.height * view.zoom : 0

        function start(text) {
            const input = multiline ? area : line
            input.text = text
            input.cursorPosition = input.length
            input.forceActiveFocus()
        }
        function text() { return multiline ? area.text : line.text }
        function stop() {
            line.focus = false
            area.focus = false
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            color: "white"
            border.color: Theme.accent
            border.width: 2
            radius: 2
        }
        TextInput {
            id: line
            objectName: "fieldEditorLine"
            visible: !fieldEditor.multiline
            anchors.fill: parent
            leftPadding: 2 * view.zoom
            rightPadding: 2 * view.zoom
            verticalAlignment: TextInput.AlignVCenter
            horizontalAlignment: !fieldEditor.field || fieldEditor.field.align === 0 ? TextInput.AlignLeft
                                 : fieldEditor.field.align === 1 ? TextInput.AlignHCenter : TextInput.AlignRight
            font.family: "Helvetica"
            font.pixelSize: Math.max(1, fieldEditor.fontSize * view.zoom)
            maximumLength: fieldEditor.field && fieldEditor.field.maxLength > 0 ? fieldEditor.field.maxLength : 32767
            color: "black"
            clip: true
            selectByMouse: true
            selectionColor: Theme.textSelection
            selectedTextColor: "black"
            onAccepted: view.endFieldEdit(true)
            Keys.onEscapePressed: view.endFieldEdit(false)
            Keys.onTabPressed: view.moveFieldEdit(true)
            Keys.onBacktabPressed: view.moveFieldEdit(false)
        }
        Flickable {
            visible: fieldEditor.multiline
            anchors.fill: parent
            contentWidth: width
            contentHeight: area.implicitHeight
            clip: true
            interactive: false
            TextEdit {
                id: area
                objectName: "fieldEditorArea"
                width: parent.width
                padding: 2 * view.zoom
                wrapMode: TextEdit.Wrap
                font.family: "Helvetica"
                font.pixelSize: Math.max(1, fieldEditor.fontSize * view.zoom)
                color: "black"
                selectByMouse: true
                selectionColor: Theme.textSelection
                selectedTextColor: "black"
                onCursorRectangleChanged: {
                    const f = parent.parent
                    if (cursorRectangle.y < f.contentY)
                        f.contentY = cursorRectangle.y
                    else if (cursorRectangle.y + cursorRectangle.height > f.contentY + f.height)
                        f.contentY = cursorRectangle.y + cursorRectangle.height - f.height
                }
                Keys.onEscapePressed: view.endFieldEdit(false)
                Keys.onTabPressed: view.moveFieldEdit(true)
                Keys.onBacktabPressed: view.moveFieldEdit(false)
                Keys.onPressed: event => {
                    // Ctrl+Return (⌘Return) stops typing; Return starts a new line.
                    if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                            && (event.modifiers & Qt.ControlModifier)) {
                        view.endFieldEdit(true)
                        event.accepted = true
                    }
                }
            }
        }
    }

    // ---- Notes ----------------------------------------------------------------------
    // A note opens as a card beside its marker: type into it, change its colour or
    // delete it. It saves when it closes (a click on the page, Esc, another tool). Marks,
    // drawings and areas carry a note too, shown as a post-it in the page margin.

    /// The post-its' size, in pixels.
    readonly property real markerSize: 18

    /// Where the post-it of annotation `a` goes (its centre, in page points): in the
    /// margin beside the text on the side nearer the annotation, level with its first
    /// line, and never off the page.
    function markerCentre(page, a) {
        const size = markerSize / zoom
        const lines = a.lines.length > 0 ? a.lines : [Qt.rect(a.x, a.y, a.width, a.height)]
        let first = lines[0]
        for (const line of lines)
            if (line.y < first.y)
                first = line
        const pageSize = document.pageSize(page, document.layoutRevision)
        const edges = document.textEdges(page)
        const onLeft = a.x + a.width / 2 < pageSize.width / 2
        const x = onLeft ? Math.max(edges.left - 10 / zoom - size / 2, size / 2 + 4 / zoom)
                         : Math.min(edges.right + 10 / zoom + size / 2, pageSize.width - size / 2 - 4 / zoom)
        return Qt.point(x, first.y + first.height / 2)
    }

    /// The post-its of a page's annotations that carry a note (sticky notes are already
    /// one, and a text box's text is its own): { id, x, y (centre, page points), color,
    /// contents }. Post-its that would overlap on one side stack downwards.
    function noteMarkers(page, annotations) {
        const markers = []
        for (const a of annotations) {
            // A Replace mark's note is its caret's: its strikeout's own (another app may
            // write one) isn't shown, as the standard has a group show only its caret's.
            const replaceStrike = a.partner && a.kind !== "caret"
            if (a.kind !== "note" && a.kind !== "text" && !replaceStrike && a.contents.trim() !== "") {
                const centre = markerCentre(page, a)
                markers.push({ id: a.id, x: centre.x, y: centre.y, color: a.color, contents: a.contents,
                               kind: a.kind, replaces: !!a.replaces, replacedText: a.replacedText || "" })
            }
        }
        markers.sort((p, q) => p.y - q.y)
        const nextFree = {}
        for (const m of markers) {
            const side = m.x.toFixed(2)
            m.y = Math.max(m.y, nextFree[side] !== undefined ? nextFree[side] : -Infinity)
            nextFree[side] = m.y + (markerSize + 4) / zoom
        }
        return markers
    }

    /// What an open note's card sits beside (page points): a sticky note itself, or the
    /// post-it of another annotation (where it will be, for a note not written yet).
    function noteAnchor(page, a) {
        if (a.kind === "note")
            return Qt.rect(a.x, a.y, a.width, a.height)
        const marker = noteMarkers(page, document.annotations(page)).find(m => m.id === a.id)
        const centre = marker ? Qt.point(marker.x, marker.y) : markerCentre(page, a)
        const size = markerSize / zoom
        return Qt.rect(centre.x - size / 2, centre.y - size / 2, size, size)
    }

    /// The open note: { page, id, kind, fresh (just placed), rect (its anchor), text,
    /// color, placedAs (the undo step that placed it) }, or null.
    property var openNote: null

    function editNote(page, id, fresh) {
        closeNote()
        const note = document.annotations(page).find(a => a.id === id)
        if (!note)
            return
        // A just-placed note or caret, emptied, is taken back by undoing this step.
        const placedAs = note.kind === "note" ? "Add Note" : note.replaces ? "Replace Text" : "Insert Text"
        openNote = { page: page, id: id, kind: note.kind, fresh: fresh === true, rect: noteAnchor(page, note),
                     text: note.contents, color: note.color, placedAs: placedAs }
        noteCard.text = note.contents
        Qt.callLater(noteCard.focusText)
    }

    function closeNote() {
        const note = openNote
        if (!note)
            return
        openNote = null
        const text = noteCard.text.trim() === "" ? "" : noteCard.text
        if (text === "" && note.kind !== "note" && note.kind !== "caret") {
            // A mark's note emptied: the mark stays.
            if (note.text.trim() !== "")
                document.setAnnotationContents(note.page, note.id, "")
        } else if (text === "") {
            // An empty note or caret goes (with a Replace's strikeout). Just placed and
            // untouched: take back placing it.
            if (note.fresh && document.undoName === note.placedAs && document.canUndo)
                document.undo()
            else
                document.removeAnnotation(note.page, note.id)
        } else if (text !== note.text) {
            document.setAnnotationContents(note.page, note.id, text)
        }
        forceActiveFocus()
    }

    NoteCard {
        id: noteCard
        objectName: "noteCard"
        parent: view
        z: 11
        visible: view.openNote !== null
        // Right of the note, or left of it when there's no room; kept inside the view.
        readonly property point marker: view.openNote
            ? (view.viewPoint(view.openNote.page, view.openNote.rect.x, view.openNote.rect.y) || Qt.point(-1000, -1000))
            : Qt.point(-1000, -1000)
        readonly property real markerWidth: view.openNote ? view.openNote.rect.width * view.zoom : 0
        x: marker.x + markerWidth + 8 + width <= view.width - 8
           ? marker.x + markerWidth + 8 : Math.max(8, marker.x - width - 8)
        y: Math.max(view.chromeInset + 8, Math.min(marker.y, view.height - height - 8))
        tint: view.openNote ? view.openNote.color : "yellow"
        onColorPicked: color => {
            const note = view.openNote
            if (note && view.document.setAnnotationColor(note.page, note.id, color))
                view.openNote = Object.assign({}, note, { color: color, fresh: false })
        }
        onDeleteRequested: {
            noteCard.text = ""
            view.closeNote()
        }
        onCloseRequested: view.closeNote()
    }

    // ---- Markup bar ---------------------------------------------------------------
    // Above finished text selected with the reading tools: highlight in a colour,
    // underline, strike through, copy.

    readonly property var selectionAnchor: {
        if (selectingText || annotating || !selection.hasSelection || selection.revision < 0)
            return null
        const rects = selection.rectsOnPage(focusPage)
        if (rects.length === 0)
            return null
        let top = rects[0]
        for (const r of rects)
            if (r.y < top.y)
                top = r
        return { page: focusPage, x: top.x, y: top.y, height: top.height }
    }

    Island {
        id: markupBar
        objectName: "markupBar"
        parent: view
        z: 10
        readonly property point at: view.selectionAnchor
            ? (view.viewPoint(view.selectionAnchor.page, view.selectionAnchor.x, view.selectionAnchor.y) || Qt.point(-1000, -1000))
            : Qt.point(-1000, -1000)
        visible: view.selectionAnchor !== null && at.x > -1000
        x: Math.max(8, Math.min(at.x, view.width - width - 8))
        // Above the selection, always, scrolling with the page.
        y: at.y - height - 8

        Repeater {
            model: Theme.markupColors
            AbstractButton {
                required property var modelData
                objectName: "markup-" + modelData.name
                width: 26
                height: 28
                hoverEnabled: true
                focusPolicy: Qt.NoFocus
                ToolTip.visible: hovered
                ToolTip.delay: 600
                ToolTip.text: qsTr("Highlight %1").arg(modelData.title)
                contentItem: Item {
                    Rectangle {
                        anchors.centerIn: parent
                        width: parent.parent.hovered ? 18 : 16
                        height: width
                        radius: width / 2
                        color: modelData.color
                        border.color: Qt.rgba(0, 0, 0, 0.15)
                        border.width: 0.5
                    }
                }
                background: null
                onClicked: view.selection.markup("highlight", modelData.color, AppSettings.toolStyle("highlight").opacity)
            }
        }
        Rectangle { width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: Theme.separator }
        ChromeButton {
            objectName: "markup-underline"
            // As the Underline tool is set: straight or squiggly.
            readonly property bool squiggly: AppSettings.underlineStyle === "squiggly"
            iconName: squiggly ? "underline-squiggly" : "underline"
            tip: squiggly ? qsTr("Squiggly") : qsTr("Underline")
            onClicked: view.selection.markup(view.markupKind("underline"), AppSettings.toolStyle("underline").color,
                                             AppSettings.toolStyle("underline").opacity)
        }
        ChromeButton {
            objectName: "markup-strikeout"
            iconName: "strikethrough"
            tip: qsTr("Strikethrough")
            onClicked: view.selection.markup("strikeout", AppSettings.toolStyle("strikeOut").color, AppSettings.toolStyle("strikeOut").opacity)
        }
        Rectangle { width: 1; height: 18; anchors.verticalCenter: parent.verticalCenter; color: Theme.separator }
        ChromeButton {
            iconName: "copy"
            tip: qsTr("Copy")
            onClicked: view.selection.copy()
        }
    }

    // ---- Selection helpers ---------------------------------------------------

    /// Last pointer position during a selection drag, in view coordinates.
    property point dragPoint
    /// The page the selection's moving end is on.
    property int focusPage: 0

    property real lastClickTime: 0
    property point lastClickPoint
    property int clickCount: 0

    /// 1 for a single click, 2 for a double click, 3 for a triple click.
    function countClick(point) {
        const now = Date.now()
        const near = Math.abs(point.x - lastClickPoint.x) < 5 && Math.abs(point.y - lastClickPoint.y) < 5
        clickCount = near && now - lastClickTime < Qt.styleHints.mouseDoubleClickInterval
                ? Math.min(clickCount + 1, 3) : 1
        lastClickTime = now
        lastClickPoint = point
        return clickCount
    }

    /// Whether any page shows in a rectangle of the view (sampled on a grid: enough for
    /// the page island to know whether a page runs under it).
    function pageCovers(rect) {
        for (let i = 0; i <= 4; i++) {
            for (let j = 0; j <= 2; j++) {
                const cx = contentX + rect.x + rect.width * j / 2
                const cy = contentY + rect.y + rect.height * i / 4
                const row = itemAt(cx, cy)
                if (!row || !row.pages)
                    continue
                for (const entry of row.pages) {
                    const item = row.pageItem(entry.page)
                    if (item && cx >= row.x + item.x && cx <= row.x + item.x + item.width
                            && cy >= row.y + item.y && cy <= row.y + item.y + item.height)
                        return true
                }
            }
        }
        return false
    }

    /// The page under a view point, and the point in that page's coordinates. Between
    /// pages, or past the first or last one, it uses the nearest page.
    function pagePoint(point) {
        const cx = contentX + point.x
        const cy = contentY + point.y
        let row = itemAt(cx, cy) || itemAt(cx, cy - spacing) || itemAt(cx, cy + spacing)
        if (!row)
            row = itemAtIndex(rowOf(focusPage))
        if (!row || row.pages.length === 0)
            return null
        // In a spread, the page on the pointer's side of the gutter.
        let entry = row.pages[0]
        if (row.pages.length > 1) {
            const right = row.pageItem(row.pages[1].page)
            if (right && cx - row.x >= right.x - gutter / 2)
                entry = row.pages[1]
        }
        const item = row.pageItem(entry.page)
        if (!item)
            return null
        return { page: entry.page, x: (cx - row.x - item.x) / zoom, y: (cy - row.y - item.y) / zoom }
    }

    /// The view coordinates of a point on a page, or null if the page isn't laid out.
    function viewPoint(page, x, y) {
        const row = itemAtIndex(rowOf(page))
        const item = row ? row.pageItem(page) : null
        if (!item)
            return null
        return Qt.point(row.x + item.x + x * zoom - contentX, row.y + item.y + y * zoom - contentY)
    }

    function dragSelection(point) {
        dragPoint = point
        const target = pagePoint(point)
        if (!target)
            return
        focusPage = target.page
        selection.extend(target.page, target.x, target.y)
    }

    // Scrolls while a selection drag is held near the top or bottom edge.
    Timer {
        id: autoScroll
        interval: 16
        repeat: true
        onTriggered: {
            const edge = 40
            const top = view.chromeInset
            let step = 0
            if (view.dragPoint.y < top + edge)
                step = -Math.min(30, (top + edge - view.dragPoint.y) / 2)
            else if (view.dragPoint.y > view.height - edge)
                step = Math.min(30, (view.dragPoint.y - view.height + edge) / 2)
            if (step === 0)
                return
            const minY = view.originY - view.topMargin
            const maxY = Math.max(minY, view.originY + view.contentHeight + view.bottomMargin - view.height)
            view.contentY = Math.max(minY, Math.min(maxY, view.contentY + step))
            view.dragSelection(view.dragPoint)
        }
    }

    Keys.onEscapePressed: event => {
        if (textEdit)
            endTextEdit(true)
        else if (linePointer)
            finishLine()
        else if (openNote)
            closeNote()
        else if (selectedAnnotation)
            selectedAnnotation = null
        else if (selection.hasSelection)
            selection.clear()
        else
            event.accepted = false
    }
    Keys.onPressed: event => {
        if (linePointer) {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                finishLine()
                event.accepted = true
                return
            }
            if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
                linePointer.removeLastLinePoint()
                event.accepted = true
                return
            }
        }
        if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && selectedAnnotation) {
            deleteSelected()
            event.accepted = true
        }
    }

    /// The annotation a context menu was opened on: { page, id, name }, or null.
    property var contextAnnotation: null

    Menu {
        id: contextMenu
        MenuItem {
            text: view.contextAnnotation ? qsTr("Delete %1").arg(view.contextAnnotation.name) : ""
            visible: view.contextAnnotation !== null
            height: visible ? implicitHeight : 0
            onTriggered: {
                const a = view.contextAnnotation
                if (view.selectedAnnotation && view.selectedAnnotation.id === a.id && view.selectedAnnotation.page === a.page)
                    view.selectedAnnotation = null
                view.document.removeAnnotation(a.page, a.id)
            }
        }
        MenuSeparator {
            visible: view.contextAnnotation !== null
            height: visible ? implicitHeight : 0
        }
        MenuItem {
            text: qsTr("Copy")
            enabled: view.selection.hasSelection
            onTriggered: view.selection.copy()
        }
        MenuItem {
            text: qsTr("Highlight")
            visible: view.selection.hasSelection
            height: visible ? implicitHeight : 0
            onTriggered: view.selection.markup("highlight", AppSettings.toolStyle("highlight").color, AppSettings.toolStyle("highlight").opacity)
        }
        MenuItem {
            text: qsTr("Underline")
            visible: view.selection.hasSelection
            height: visible ? implicitHeight : 0
            onTriggered: view.selection.markup("underline", AppSettings.toolStyle("underline").color, AppSettings.toolStyle("underline").opacity)
        }
        MenuItem {
            text: qsTr("Squiggly")
            visible: view.selection.hasSelection
            height: visible ? implicitHeight : 0
            onTriggered: view.selection.markup("squiggly", AppSettings.toolStyle("underline").color, AppSettings.toolStyle("underline").opacity)
        }
        MenuItem {
            text: qsTr("Strikethrough")
            visible: view.selection.hasSelection
            height: visible ? implicitHeight : 0
            onTriggered: view.selection.markup("strikeout", AppSettings.toolStyle("strikeOut").color, AppSettings.toolStyle("strikeOut").opacity)
        }
        MenuItem {
            text: qsTr("Replace Text…")
            visible: view.selection.hasSelection
            height: visible ? implicitHeight : 0
            onTriggered: view.replaceSelection(AppSettings.toolStyle("strikeOut").color, AppSettings.toolStyle("strikeOut").opacity)
        }
        MenuItem {
            text: qsTr("Select All")
            onTriggered: view.selection.selectAll()
        }
    }

    /// Zooms to `newZoom`, keeping the page point under (x, y) in view coordinates
    /// where it is.
    function zoomAt(newZoom, x, y) {
        newZoom = Math.max(minZoom, Math.min(maxZoom, newZoom))
        if (Math.abs(newZoom - zoom) < 0.0001 || count === 0)
            return

        // The page point under (x, y); off the pages, the nearest page's.
        const anchor = pagePoint(Qt.point(x, y)) || { page: currentPage, x: 0, y: 0 }

        zoom = newZoom
        forceLayout()
        positionViewAtIndex(rowOf(anchor.page), ListView.Contain)
        // Now move the view so that the point is under (x, y) again.
        const moved = viewPoint(anchor.page, anchor.x, anchor.y)
        if (moved) {
            contentX += moved.x - x
            contentY += moved.y - y
        }
        const maxX = Math.max(0, contentWidth - width)
        contentX = Math.max(0, Math.min(maxX, contentX))
        const minY = originY - topMargin
        const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
        contentY = Math.max(minY, Math.min(maxY, contentY))
    }

    function zoomBy(factor) { zoomAt(zoom * factor, width / 2, height / 2) }

    /// Shows `page`, with the point `y` points from its top (or the top of the page)
    /// just below the toolbar.
    function goTo(page, y) {
        if (page < 0 || page >= pageCount)
            return
        positionViewAtIndex(rowOf(page), ListView.Beginning)
        const item = itemAtIndex(rowOf(page))
        if (!item)
            return
        const pageItem = item.pageItem(page)
        const offset = (pageItem ? pageItem.y : 0) + (y !== undefined && y > 0 ? y * zoom : 0)
        const minY = originY - topMargin
        const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
        contentY = Math.max(minY, Math.min(maxY, item.y + offset - chromeInset - 8))
        currentPageFallback = page
    }

    // ---- Back and Forward ---------------------------------------------------------
    // Jumps (links, outline, thumbnails, search, the page number, the annotation list,
    // the page overview) are kept as pages to go back to; scrolling and zooming aren't.
    // The bar's Back and Forward buttons show after a jump and hide once reading goes on
    // (a scroll a little later, or a while without one); the shortcuts work all the same.

    property var backPages: []
    property var forwardPages: []
    readonly property bool canGoBack: backPages.length > 0
    readonly property bool canGoForward: forwardPages.length > 0
    property bool showsHistoryButtons: false
    property real lastHistoryStep: 0
    readonly property int historyLimit: 100
    /// Scrolling within this long of a jump (ms) is the jump's own, or settling after it.
    readonly property int historyScrollGrace: 5000

    /// A jump the user asked for: the page left becomes a step back.
    function jumpTo(page, y) {
        if (page < 0 || page >= pageCount)
            return
        const from = currentPage
        if (page !== from) {
            const back = backPages.slice()
            if (back[back.length - 1] !== from)
                back.push(from)
            backPages = back.slice(-historyLimit)
            forwardPages = []
        }
        goTo(page, y)
        historyDidStep()
    }

    function goBack() { stepHistory(true) }
    function goForward() { stepHistory(false) }

    function stepHistory(back) {
        const from = (back ? backPages : forwardPages).slice()
        const to = (back ? forwardPages : backPages).slice()
        let page = -1
        while (from.length > 0 && (page < 0 || page >= pageCount))
            page = from.pop()
        if (page < 0 || page >= pageCount) {
            if (back) backPages = from; else forwardPages = from
            return
        }
        if (currentPage !== page)
            to.push(currentPage)
        if (back) { backPages = from; forwardPages = to } else { forwardPages = from; backPages = to }
        goTo(page)
        historyDidStep()
    }

    function historyDidStep() {
        lastHistoryStep = Date.now()
        showsHistoryButtons = canGoBack || canGoForward
        historyButtonsTimer.restart()
    }

    Timer {
        id: historyButtonsTimer
        interval: 45000
        onTriggered: view.showsHistoryButtons = false
    }
    /// Reading goes on after a jump: the buttons step aside.
    function historyNoteScroll() {
        if (showsHistoryButtons && Date.now() - lastHistoryStep > historyScrollGrace)
            showsHistoryButtons = false
    }

    // Pages moved, added or removed: the numbers kept no longer name the same pages.
    Connections {
        target: view.document
        function onLayoutChanged() { view.clearHistory() }
    }
    function clearHistory() {
        backPages = []
        forwardPages = []
        showsHistoryButtons = false
    }

    // A mouse's back and forward buttons, as in a browser.
    TapHandler {
        acceptedButtons: Qt.BackButton | Qt.ForwardButton
        onTapped: (eventPoint, button) => button === Qt.BackButton ? view.goBack() : view.goForward()
    }

    /// Where the reading is: the page and the point on it just below the toolbar, as
    /// goTo takes them.
    function readingPosition() {
        const point = pagePoint(Qt.point(width / 2, chromeInset + 8))
        return point ? { page: point.page, y: Math.max(0, point.y) } : { page: currentPage, y: 0 }
    }

    function fitWidthZoom() {
        const room = width - leftInset - 2 * Theme.islandMargin - (columns - 1) * gutter
        return Math.max(minZoom, Math.min(maxZoom, room / (columns * document.maxPageWidth)))
    }

    function fitWidth() {
        if (document.maxPageWidth > 0)
            zoomAt(fitWidthZoom(), width / 2, height / 2)
    }

    /// For a newly opened document: fit the width and start at the top of the first page.
    function showFromStart() {
        if (document.maxPageWidth > 0)
            zoom = renderZoom = fitWidthZoom()
        forceLayout()
        // positionViewAtBeginning() ignores topMargin here; set it directly.
        contentY = originY - topMargin + extraTopScroll
        contentX = 0
    }

    /// Ctrl + wheel (⌘ + wheel on macOS) zooms around the pointer. Called by the pane's
    /// wheel layer above the list: handled here the list would scroll as well.
    function wheelZoom(event, position) {
        // Taken: the list mustn't scroll as well.
        event.accepted = true
        const steps = event.angleDelta.y / 120
        zoomAt(zoom * Math.pow(1.1, steps), position.x, position.y)
    }

    // Trackpad and touchscreen pinch.
    PinchHandler {
        id: pinch
        target: null
        property real startZoom: 1
        onActiveChanged: if (active) startZoom = view.zoom
        onActiveScaleChanged: view.zoomAt(startZoom * activeScale, centroid.position.x, centroid.position.y)
    }
}
