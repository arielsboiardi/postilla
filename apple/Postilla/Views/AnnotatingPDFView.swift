import PDFKit

#if os(macOS)
import AppKit
import CoreImage
#else
import UIKit
#endif

/// `PDFView` with the app's annotation tools wired into mouse, touch and Pencil input.
///
/// - Select: click an annotation to select it; drag notes and drawings to move them.
///   Selecting text shows the floating markup bar (Mac).
/// - Highlight / Underline / Strikethrough: select text and the markup is applied when
///   the drag ends (on iOS: drag one finger across the text; two fingers scroll).
/// - Pen: drag to draw; with the Line stroke, click to place the points of a smooth line.
///   Note: click to place a note. Area: drag to outline a region.
final class AnnotatingPDFView: PDFView {
    weak var editor: EditorState?

    private var lastTool: AnnotationTool = .select

    private var inkPage: PDFPage?
    private var inkPoints: [CGPoint] = []
    private var inkPreview: PDFAnnotation?

    private var areaStart: (page: PDFPage, point: CGPoint)?
    private var areaPreview: PDFAnnotation?

    private var move: (annotation: PDFAnnotation, page: PDFPage, start: CGPoint, origin: CGRect)?
    private var resize: (annotation: PDFAnnotation, page: PDFPage, handle: ResizeHandle, start: CGPoint, origin: CGRect)?
    /// A Line being drawn: its page, the points placed so far, and where the next would go.
    private var lineDraft: (page: PDFPage, points: [CGPoint], next: CGPoint?)?
    /// A drawing under the press that started the line being drawn: selected if it was a click.
    private var linePressTarget: PDFAnnotation?
    private var linePreview: PDFAnnotation?
    /// Dragging one point of the selected Line.
    /// A point of the selected Line being dragged. `inserting`: pulled out of a midpoint,
    /// and not added to the line until the pointer moves (a plain click changes nothing).
    private var linePointEdit: (annotation: PDFAnnotation, page: PDFPage, index: Int, inserting: Bool, countBefore: Int)?

    /// Dragging one end of selected text markup: the other end stays at `anchor` (page space).
    private var rangeEdit: (annotation: PDFAnnotation, page: PDFPage, end: MarkupEnd, anchor: CGPoint)?
    /// A Replace's caret, following the end of its strikeout while the range changes, and
    /// where it was before.
    private var rangeCaret: (caret: PDFAnnotation, bounds: CGRect)?

    var tool: AnnotationTool { editor?.tool ?? .select }

    /// Typing in a text box (TextBoxEditor.swift).
    var textEditorView: TextBoxTextView?
    /// Typing in a form field (FormFieldEditor.swift).
    var fieldEditorView: PlatformView?
    /// A Text tool press: on a text box (a click types in it, a drag moves it), or on
    /// the page (a click places a box that grows with its text, a drag one that wraps).
    private var textPress: (annotation: PDFAnnotation?, page: PDFPage, point: CGPoint)?
    private var textPreview: PDFAnnotation?
    #if os(macOS)
    /// Where a Text tool press started (window coordinates), to tell a click from a drag.
    private var textPressLocation: CGPoint?
    /// Where a Signature or Stamp tool press started (window coordinates).
    private var stampPressLocation: CGPoint?
    #endif
    /// A Signature or Stamp tool press: on a stamp (a drag moves it), or on the page (a
    /// click places one at its own size, a drag places it in the rectangle dragged out).
    private var stampPress: (annotation: PDFAnnotation?, page: PDFPage, point: CGPoint)?
    private var stampPreview: PDFAnnotation?

    #if os(macOS)
    // MARK: - Floating chrome

    /// The height of the floating toolbar over the top of this view. Pages start below it
    /// and scroll up underneath it.
    var topContentInset: CGFloat = 0 {
        didSet { if topContentInset != oldValue { applyContentInsets() } }
    }

    /// How much further down the toolbar reaches with a mode open, over the pages. They
    /// stay where they are when it opens, but can be scrolled down clear of it.
    var extraTopScroll: CGFloat = 0 {
        didSet { if extraTopScroll != oldValue { applyExtraTopScroll() } }
    }

    /// The width of the floating sidebar over the left of this view. Fit Width sizes pages
    /// to the space beside it; zoomed in, they scroll sideways underneath it.
    var leftContentInset: CGFloat = 0 {
        didSet { if leftContentInset != oldValue { applyContentInsets() } }
    }

    /// Space left between the bar and a page or target that is scrolled to.
    let gapBelowBar: CGFloat = 8

    override func layout() {
        super.layout()
        editor?.viewDidLayout()
        // PDFKit may reset its scroll view's insets when it lays out.
        applyContentInsets()
        // PDFKit's own scrolling (on load, after a zoom) ignores the insets and can
        // leave the first page under the bar. At the top, put it just below. PDFKit's
        // first scroll after opening can land after this layout pass, so check again
        // once it has run.
        clearFirstPageIfAtTop()
        DispatchQueue.main.async { [weak self] in self?.clearFirstPageIfAtTop() }
    }

    // Jumps (thumbnails, outline, search, links) put their target at the very top of the
    // view, under the bar. Move each one down to just below it.
    override func go(to page: PDFPage) {
        super.go(to: page)
        clearBar(targetTop: swiftUIRect(fromPage: page.bounds(for: displayBox), on: page).minY)
    }

    override func go(to destination: PDFDestination) {
        super.go(to: destination)
        guard let page = destination.page else { return }
        let point = destination.point
        // An unspecified coordinate is a huge sentinel value: then go by the page's top.
        let pageBox = page.bounds(for: displayBox)
        let y = abs(point.y) > 1e6 ? pageBox.maxY : point.y
        let x = abs(point.x) > 1e6 ? pageBox.minX : point.x
        clearBar(targetTop: swiftUIRect(fromPage: CGRect(x: x, y: y, width: 0, height: 0), on: page).minY)
    }

    override func go(to selection: PDFSelection) {
        super.go(to: selection)
        guard let page = selection.pages.first else { return }
        clearBar(targetTop: swiftUIRect(fromPage: selection.bounds(for: page), on: page).minY)
    }

    override func go(to rect: CGRect, on page: PDFPage) {
        super.go(to: rect, on: page)
        clearBar(targetTop: swiftUIRect(fromPage: rect, on: page).minY)
    }

    /// Scrolls up by however much the target (its top, in view coordinates) is hidden
    /// under the bar. Targets already below it stay put.
    private func clearBar(targetTop: CGFloat) {
        guard topContentInset > 0, let scrollView = internalScrollView else { return }
        let wanted = topContentInset + gapBelowBar
        guard targetTop < wanted else { return }
        let clip = scrollView.contentView
        // The clip view's bounds are in unzoomed units; the scroll view magnifies them.
        let distance = (wanted - targetTop) / max(scrollView.magnification, 0.01)
        var origin = clip.bounds.origin
        origin.y += clip.isFlipped ? -distance : distance
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    private func clearFirstPageIfAtTop() {
        guard topContentInset > 0, let page = document?.page(at: 0) else { return }
        let top = swiftUIRect(fromPage: page.bounds(for: displayBox), on: page).minY
        // "At the top" means the first page starts within the bar's height of the edge.
        guard top >= 0, top < topContentInset + gapBelowBar - 0.5 else { return }
        // Zoomed out, the page rests a little closer to the bar than the full gap. The room
        // for an open mode would let it move down that bit: leave it where it rests.
        if extraTopScroll > 0, top >= topContentInset { return }
        clearBar(targetTop: top)
    }

    /// PDFKit's own scroll view, which holds the pages. Found among this view's subviews:
    /// `documentView?.enclosingScrollView` doesn't lead to it on macOS 26, where the
    /// pages then kept PDFKit's grey background and ran under the sidebar.
    var internalScrollView: NSScrollView? {
        func find(in view: NSView) -> NSScrollView? {
            for sub in view.subviews {
                if let scroll = sub as? NSScrollView { return scroll }
                if let found = find(in: sub) { return found }
            }
            return nil
        }
        return find(in: self) ?? documentView?.enclosingScrollView
    }

    private var wantedContentInsets: NSEdgeInsets {
        NSEdgeInsets(top: topContentInset + extraTopScroll, left: leftContentInset, bottom: 0, right: 0)
    }

    /// Changes how far the pages scroll without moving them, unless they were scrolled
    /// into room that is now gone.
    private func applyExtraTopScroll() {
        guard let scrollView = internalScrollView else { return }
        let clip = scrollView.contentView
        let origin = clip.bounds.origin
        scrollView.contentInsets = wantedContentInsets
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    private func applyContentInsets() {
        guard let scrollView = internalScrollView else { return }
        if scrollView.automaticallyAdjustsContentInsets { scrollView.automaticallyAdjustsContentInsets = false }
        // Let the canvas behind show around the pages (see `applyPageAppearance`).
        if scrollView.drawsBackground { scrollView.drawsBackground = false }
        if scrollView.contentView.drawsBackground { scrollView.contentView.drawsBackground = false }
        let insets = scrollView.contentInsets, wanted = wantedContentInsets
        guard insets.top != wanted.top || insets.left != wanted.left else { return }
        scrollView.contentInsets = wanted
        // Fit Width doesn't refit on an inset change alone (showing, hiding or resizing
        // the sidebar): switch it off and on to fit the new space.
        if autoScales {
            autoScales = false
            autoScales = true
        }
        // The refit scrolls without regard to the toolbar: keep the first page below it.
        clearFirstPageIfAtTop()
        DispatchQueue.main.async { [weak self] in self?.clearFirstPageIfAtTop() }
    }
    #endif

    // MARK: - Geometry

    /// Converts a rect in page space to this view's top-left-origin coordinates (as SwiftUI uses).
    func swiftUIRect(fromPage rect: CGRect, on page: PDFPage) -> CGRect {
        let r = convert(rect, from: page)
        #if os(macOS)
        if isFlipped { return r }
        return CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        #else
        return r
        #endif
    }

    /// The topmost user annotation under a point (view coordinates).
    func userAnnotation(at viewPoint: CGPoint) -> PDFAnnotation? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let point = convert(viewPoint, to: page)
        return page.annotations.reversed().first { $0.isUserAnnotation && $0.hitTest(point) }
    }

    /// An annotation of the kind the current drawing tool makes, under a point (view
    /// coordinates): a click on one with that tool selects it instead of drawing, as text
    /// markup tools and the Note tool do. (A drag still draws, over it if need be.)
    func ownAnnotation(at viewPoint: CGPoint) -> PDFAnnotation? {
        guard let annotation = userAnnotation(at: viewPoint) else { return nil }
        switch tool {
        case .ink: return annotation.subtypeName == "Ink" || annotation.isSpline ? annotation : nil
        case .area: return annotation.isArea ? annotation : nil
        default: return nil
        }
    }

    private func select(_ annotation: PDFAnnotation) {
        editor?.noteEditingAnnotation = nil
        clearSelection()
        editor?.selectedAnnotation = annotation
    }

    /// Follows a link: web addresses open in the browser, destinations go to their page.
    ///
    /// PDFKit's own link handling only looks at the topmost annotation under the
    /// pointer, so a link under a highlight would never be followed; the app does it.
    ///
    /// The link's `action` is read last: PDFKit's getter gives a link with a /Dest an action
    /// that saving writes badly (see `LinkTargets`).
    func follow(_ link: PDFAnnotation) {
        if let url = link.url {
            open(url)
        } else if let document, let destination = LinkTargets.destination(of: link, in: document) {
            editor?.recordJump(to: destination.page)
            go(to: destination)
        } else if let action = link.action {
            if let url = (action as? PDFActionURL)?.url {
                open(url)
            } else {
                perform(action)
            }
        }
    }

    private func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    /// The link under a point (view coordinates), if any.
    func linkAnnotation(at viewPoint: CGPoint) -> PDFAnnotation? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let point = convert(viewPoint, to: page)
        return page.annotations.reversed().first { $0.subtypeName == "Link" && $0.bounds.contains(point) }
    }

    // MARK: - Shared input handling (view coordinates)

    /// Handles the start of a click/tap/drag. Returns true if it was consumed.
    @discardableResult
    func handlePress(at viewPoint: CGPoint) -> Bool {
        guard let editor else { return false }
        // Clicking anywhere on the page closes an open note card (it saves itself).
        editor.noteEditingAnnotation = nil
        switch tool {
        case .note:
            // Clicking an existing sticky note opens it instead of adding another.
            if let note = userAnnotation(at: viewPoint), note.subtypeName == "Text" {
                clearSelection()
                editor.selectedAnnotation = note
                editor.noteEditingAnnotation = note
                return true
            }
            guard let page = page(for: viewPoint, nearest: false) else { return false }
            editor.addNote(at: convert(viewPoint, to: page), on: page)
            return true
        case .strikeOut where editor.insertsText:
            clearSelection()
            // Clicking a caret opens its text instead of adding another.
            if let caret = userAnnotation(at: viewPoint), caret.isCaret {
                editor.selectedAnnotation = caret
                editor.noteEditingAnnotation = caret
                return true
            }
            editor.selectedAnnotation = nil
            guard let page = page(for: viewPoint, nearest: false) else { return false }
            return editor.insertText(at: convert(viewPoint, to: page), on: page)
        case .select:
            if beginResize(at: viewPoint) || beginLinePointEdit(at: viewPoint) { return true }
            // Links win over annotations drawn on top of them: let PDFView follow the link.
            if linkAnnotation(at: viewPoint) != nil {
                editor.selectedAnnotation = nil
                return false
            }
            guard let annotation = userAnnotation(at: viewPoint) else {
                editor.selectedAnnotation = nil
                return false
            }
            editor.selectedAnnotation = annotation
            clearSelection()
            // A sticky note opens straight away; so does a caret's text.
            if annotation.subtypeName == "Text" || annotation.isCaret { editor.noteEditingAnnotation = annotation }
            if annotation.isMovable, let page = annotation.page {
                move = (annotation, page, convert(viewPoint, to: page), annotation.bounds)
                editor.beginLiveEdit(annotation)
            }
            return true
        case .hand:
            // With "Select Annotations" on, a click selects an annotation; it returns
            // false all the same, so a drag from it still moves the page.
            if ReadingSettings.handSelectsAnnotations, linkAnnotation(at: viewPoint) == nil,
               let annotation = userAnnotation(at: viewPoint) {
                editor.selectedAnnotation = annotation
                clearSelection()
                if annotation.subtypeName == "Text" || annotation.isCaret { editor.noteEditingAnnotation = annotation }
            } else {
                editor.selectedAnnotation = nil
            }
            return false
        default:
            editor.selectedAnnotation = nil
            return false
        }
    }

    /// The Hand picks annotations (its "Select Annotations" setting), and one is here.
    private func handPicksAnnotation(at viewPoint: CGPoint) -> Bool {
        tool == .hand && ReadingSettings.handSelectsAnnotations
            && linkAnnotation(at: viewPoint) == nil && userAnnotation(at: viewPoint) != nil
    }

    @discardableResult
    func continueMove(to viewPoint: CGPoint) -> Bool {
        guard let move, let editor else { return false }
        let point = convert(viewPoint, to: move.page)
        let dx = point.x - move.start.x, dy = point.y - move.start.y
        editor.liveEdit(move.annotation) { $0.bounds = move.origin.offsetBy(dx: dx, dy: dy) }
        return true
    }

    @discardableResult
    func endMove() -> Bool {
        guard move != nil else { return false }
        move = nil
        editor?.endLiveEdit(actionName: "Move")
        return true
    }

    func beginInk(at viewPoint: CGPoint) {
        guard let page = page(for: viewPoint, nearest: true) else { return }
        inkPage = page
        inkPoints = [convert(viewPoint, to: page)]
    }

    func continueInk(to viewPoint: CGPoint) {
        guard let page = inkPage, let editor else { return }
        let point = convert(viewPoint, to: page)
        if let last = inkPoints.last, hypot(point.x - last.x, point.y - last.y) < 0.75 { return }
        inkPoints.append(point)

        // Live preview: a temporary annotation that isn't registered for undo.
        let style = editor.style(for: .ink)
        if let preview = inkPreview { page.removeAnnotation(preview) }
        inkPreview = AnnotationFactory.ink(points: inkPoints, color: style.platformColor, width: style.width)
        if let preview = inkPreview { page.addAnnotation(preview) }
    }

    func endInk(commit: Bool = true) {
        if let page = inkPage {
            if let preview = inkPreview { page.removeAnnotation(preview) }
            if commit { editor?.addInk(points: inkPoints, on: page) }
        }
        inkPage = nil
        inkPoints = []
        inkPreview = nil
    }

    // MARK: Lines

    /// Whether the Pen places the points of a Line instead of drawing freehand.
    var drawsLines: Bool { tool == .ink && editor?.penStroke == .line }

    private func clamped(_ point: CGPoint, to page: PDFPage) -> CGPoint {
        let box = page.bounds(for: displayBox)
        return CGPoint(x: min(max(point.x, box.minX), box.maxX), y: min(max(point.y, box.minY), box.maxY))
    }

    /// A press with the Line stroke: starts a line, or finishes the one being drawn on a
    /// double click or a click on its last point. On the selected Line's points, starts
    /// moving that point instead.
    func pressLine(at viewPoint: CGPoint, clickCount: Int) {
        linePressTarget = nil
        if let draft = lineDraft, let lastPoint = draft.points.last {
            if closesLine(draft, at: viewPoint) { return finishLine(closed: true) }
            let last = convert(lastPoint, from: draft.page)
            if clickCount >= 2 || hypot(last.x - viewPoint.x, last.y - viewPoint.y) <= 6 { finishLine() }
            return
        }
        if beginLinePointEdit(at: viewPoint) { return }
        guard let page = page(for: viewPoint, nearest: true) else { return }
        // On a drawing, a click selects it (see `releaseLine`); a drag starts a line there.
        linePressTarget = ownAnnotation(at: viewPoint)
        editor?.selectedAnnotation = nil
        editor?.noteEditingAnnotation = nil
        clearSelection()
        lineDraft = (page, [clamped(convert(viewPoint, to: page), to: page)], nil)
        updateLinePreview()
    }

    /// The pointer moved while drawing a line: preview the segment to it.
    func moveLine(to viewPoint: CGPoint) {
        guard var draft = lineDraft else { return }
        draft.next = clamped(convert(viewPoint, to: draft.page), to: draft.page)
        lineDraft = draft
        updateLinePreview()
    }

    /// The end of a click or drag while drawing a line: places a point there, unless it's
    /// on the last one (a plain click to start, or the end of a double click).
    func releaseLine(at viewPoint: CGPoint) {
        guard var draft = lineDraft, let lastPoint = draft.points.last else { return }
        let last = convert(lastPoint, from: draft.page)
        let target = linePressTarget
        linePressTarget = nil
        if closesLine(draft, at: viewPoint) { return finishLine(closed: true) }
        guard hypot(last.x - viewPoint.x, last.y - viewPoint.y) > 4 else {
            // A click on a drawing, before any point was placed: select it instead.
            if let target, draft.points.count == 1 {
                finishLine(commit: false)
                select(target)
            }
            return
        }
        draft.points.append(clamped(convert(viewPoint, to: draft.page), to: draft.page))
        draft.next = nil
        lineDraft = draft
        updateLinePreview()
    }

    /// Takes back the last point placed; with none left, stops drawing.
    func removeLastLinePoint() {
        guard var draft = lineDraft else { return }
        draft.points.removeLast()
        if draft.points.isEmpty { return finishLine(commit: false) }
        lineDraft = draft
        updateLinePreview()
    }

    /// Whether a point (view coordinates) is on the first point of a line with three points
    /// or more: placing a point there closes the line into a loop.
    private func closesLine(_ draft: (page: PDFPage, points: [CGPoint], next: CGPoint?), at viewPoint: CGPoint) -> Bool {
        guard draft.points.count > 2, let firstPoint = draft.points.first else { return false }
        let first = convert(firstPoint, from: draft.page)
        return hypot(first.x - viewPoint.x, first.y - viewPoint.y) <= 6
    }

    /// Adds the line drawn so far (two points or more), closed into a loop or not, and
    /// stops drawing.
    func finishLine(commit: Bool = true, closed: Bool = false) {
        guard let draft = lineDraft else { return }
        if let preview = linePreview { draft.page.removeAnnotation(preview) }
        lineDraft = nil
        linePreview = nil
        if commit, draft.points.count > 1 {
            editor?.addLine(through: draft.points, closed: closed, on: draft.page)
        } else {
            editor?.refreshOverlays()
        }
    }

    /// Live preview: a temporary annotation that isn't registered for undo.
    private func updateLinePreview() {
        guard let draft = lineDraft, let editor else { return }
        if let preview = linePreview { draft.page.removeAnnotation(preview) }
        linePreview = nil
        var points = draft.points
        // Over the first point, show the loop that a click there would close.
        let closing = draft.next.map { closesLine(draft, at: convert($0, from: draft.page)) } ?? false
        if !closing, let next = draft.next, let last = points.last, hypot(next.x - last.x, next.y - last.y) > 0.5 {
            points.append(next)
        }
        let style = editor.style(for: .ink)
        if points.count > 1,
           let preview = AnnotationFactory.line(through: points, closed: closing, arrows: style.lineArrows,
                                                color: style.platformColor, width: style.width) {
            draft.page.addAnnotation(preview)
            linePreview = preview
        }
        editor.refreshOverlays()
    }

    /// Where the overlay draws point handles: on the line being drawn, or the selected Line.
    func linePointHandles() -> LinePoints? {
        let page: PDFPage, points: [CGPoint], color: PlatformColor
        var midpoints: [CGPoint] = []
        if let draft = lineDraft, let editor {
            (page, points, color) = (draft.page, draft.points, editor.style(for: .ink).platformColor)
        } else if let annotation = editor?.selectedAnnotation, let annotationPage = annotation.page,
                  let splinePoints = annotation.splinePoints {
            (page, points, color) = (annotationPage, splinePoints, annotation.color)
            // Not while one is being pulled out: it would show beside the point it became.
            if linePointEdit?.inserting != true {
                midpoints = Spline.midpoints(of: points, closed: annotation.splineIsClosed)
            }
        } else {
            return nil
        }
        let overlayPoint = { (p: CGPoint) in self.swiftUIRect(fromPage: CGRect(origin: p, size: .zero), on: page).origin }
        return LinePoints(points: points.map(overlayPoint), midpoints: midpoints.map(overlayPoint), color: color)
    }

    /// The point of the selected Line under a point (view coordinates), if any.
    func linePoint(at viewPoint: CGPoint) -> Int? {
        guard lineDraft == nil, let points = editor?.selectedAnnotation?.splinePoints else { return nil }
        return nearestLineHandle(among: points, to: viewPoint)
    }

    /// The midpoint handle of the selected Line under a point (view coordinates), if any:
    /// the index of the span it's on.
    func lineMidpoint(at viewPoint: CGPoint) -> Int? {
        guard lineDraft == nil, let annotation = editor?.selectedAnnotation,
              let points = annotation.splinePoints else { return nil }
        return nearestLineHandle(among: Spline.midpoints(of: points, closed: annotation.splineIsClosed), to: viewPoint)
    }

    /// A point or midpoint of the selected Line under a point (view coordinates).
    func isOverLineHandle(_ viewPoint: CGPoint) -> Bool {
        linePoint(at: viewPoint) != nil || lineMidpoint(at: viewPoint) != nil
    }

    private func nearestLineHandle(among handles: [CGPoint], to viewPoint: CGPoint) -> Int? {
        guard let page = editor?.selectedAnnotation?.page else { return nil }
        let reach: CGFloat = 8 // view points
        let distances = handles.map { point -> CGFloat in
            let p = convert(point, from: page)
            return hypot(p.x - viewPoint.x, p.y - viewPoint.y)
        }
        guard let nearest = distances.indices.min(by: { distances[$0] < distances[$1] }),
              distances[nearest] <= reach else { return nil }
        return nearest
    }

    /// Starts moving a point of the selected Line if the press is on one, or pulling a new
    /// point out of the line if it's on a midpoint (so a straight line can be bent).
    func beginLinePointEdit(at viewPoint: CGPoint) -> Bool {
        let index: Int, inserting: Bool
        if let point = linePoint(at: viewPoint) {
            (index, inserting) = (point, false)
        } else if let span = lineMidpoint(at: viewPoint) {
            (index, inserting) = (span + 1, true)
        } else {
            return false
        }
        guard let editor, let annotation = editor.selectedAnnotation, let page = annotation.page,
              let count = annotation.splinePoints?.count else { return false }
        editor.noteEditingAnnotation = nil
        clearSelection()
        linePointEdit = (annotation, page, index, inserting, count)
        editor.beginLiveEdit(annotation)
        return true
    }

    @discardableResult
    func continueLinePointEdit(to viewPoint: CGPoint) -> Bool {
        guard var edit = linePointEdit, let editor else { return false }
        guard var points = edit.annotation.splinePoints else { return true }
        let point = clamped(convert(viewPoint, to: edit.page), to: edit.page)
        if edit.inserting {
            // Added on the first move, so the line doesn't change on a click.
            // On a closed Line, the last span's midpoint adds a point after the last one.
            let midpoints = Spline.midpoints(of: points, closed: edit.annotation.splineIsClosed)
            guard edit.index > 0, edit.index <= midpoints.count else { return true }
            let start = convert(midpoints[edit.index - 1], from: edit.page)
            guard hypot(start.x - viewPoint.x, start.y - viewPoint.y) > 2 else { return true }
            points.insert(point, at: edit.index)
            edit.inserting = false
            linePointEdit = edit
        } else {
            guard points.indices.contains(edit.index) else { return true }
            points[edit.index] = point
        }
        editor.liveEdit(edit.annotation) { AnnotationFactory.setSpline(points, of: $0) }
        return true
    }

    @discardableResult
    func endLinePointEdit() -> Bool {
        guard let edit = linePointEdit, let editor else { return false }
        linePointEdit = nil
        let added = (edit.annotation.splinePoints?.count ?? 0) > edit.countBefore
        editor.endLiveEdit(actionName: added ? "Add Point" : "Move Point")
        return true
    }

    /// Takes a point out of the selected Line (a double click on it), as long as two are
    /// left: the line straightens out there.
    func removeLinePoint(at viewPoint: CGPoint) -> Bool {
        guard let index = linePoint(at: viewPoint), let editor,
              let annotation = editor.selectedAnnotation, var points = annotation.splinePoints,
              points.count > (annotation.splineIsClosed ? 3 : 2) else { return false }
        points.remove(at: index)
        editor.edit(annotation, actionName: "Remove Point") { AnnotationFactory.setSpline(points, of: $0) }
        if let page = annotation.page { annotationsChanged(on: page) }
        editor.refreshOverlays()
        return true
    }

    // MARK: Resizing areas

    /// The resize handle of the selected area under a point (view coordinates), if any.
    func resizeHandle(at viewPoint: CGPoint) -> ResizeHandle? {
        guard let annotation = editor?.selectedAnnotation, let page = annotation.page else { return nil }
        let reach: CGFloat = 7 // view points
        return ResizeHandle.handles(for: annotation).first { handle in
            let p = convert(handle.point(in: annotation.bounds), from: page)
            return hypot(p.x - viewPoint.x, p.y - viewPoint.y) <= reach
        }
    }

    /// Starts resizing the selected area if the press is on one of its handles.
    func beginResize(at viewPoint: CGPoint) -> Bool {
        guard let handle = resizeHandle(at: viewPoint), let editor,
              let annotation = editor.selectedAnnotation, let page = annotation.page else { return false }
        editor.noteEditingAnnotation = nil
        // Resizing a text box ends typing in it (the box stays selected).
        if editor.textEditingAnnotation === annotation { editor.endTextEditing() }
        clearSelection()
        resize = (annotation, page, handle, convert(viewPoint, to: page), annotation.bounds)
        editor.beginLiveEdit(annotation)
        return true
    }

    @discardableResult
    func continueResize(to viewPoint: CGPoint) -> Bool {
        guard let resize, let editor else { return false }
        let point = convert(viewPoint, to: resize.page)
        let isTextBox = resize.annotation.isTextBox
        let minimum = isTextBox ? max(resize.annotation.textBoxFont.size * 1.5, 12)
            : 4 + resize.annotation.lineWidth * 2
        var rect = resize.handle.resize(resize.origin,
                                        by: CGSize(width: point.x - resize.start.x, height: point.y - resize.start.y),
                                        minimum: minimum,
                                        within: resize.page.bounds(for: displayBox))
        // A stamp keeps its proportions: the dragged corner sets the width, from the opposite one.
        if resize.annotation.isStamp {
            let ratio = resize.origin.width / max(resize.origin.height, 1)
            let width = max(rect.width, rect.height * ratio, 8)
            let height = width / ratio
            rect = CGRect(x: resize.handle.x < 0 ? resize.origin.maxX - width : resize.origin.minX,
                          y: resize.handle.y < 0 ? resize.origin.maxY - height : resize.origin.minY,
                          width: width, height: height)
        }
        editor.liveEdit(resize.annotation) {
            $0.bounds = rect
            // A text box takes the new width and wraps to it; its height follows the text.
            if isTextBox {
                $0.growsWithText = false
                $0.fitText()
            }
        }
        return true
    }

    @discardableResult
    func endResize() -> Bool {
        guard resize != nil else { return false }
        resize = nil
        editor?.endLiveEdit(actionName: "Resize")
        return true
    }

    // MARK: Changing the range of text markup

    /// The range handle of the selected text markup under a point (view coordinates):
    /// a bar at the start of its first line or the end of its last.
    func markupEnd(at viewPoint: CGPoint) -> MarkupEnd? {
        rangeEnd(at: viewPoint).map { $0.isStart ? .start : .end }
    }

    private func rangeEnd(at viewPoint: CGPoint) -> RangeEnd? {
        guard let annotation = editor?.selectedAnnotation, annotation.isTextMarkup,
              let page = annotation.page else { return nil }
        let lines = annotation.textLines
        guard let first = lines.first, let last = lines.last else { return nil }
        let place = { (p: CGPoint) in self.convert(p, from: page) }
        return [RangeEnd(of: first, isStart: true, place: place), RangeEnd(of: last, isStart: false, place: place)]
            .compactMap { end in end.distance(to: viewPoint).map { (end: end, distance: $0) } }
            .min { $0.distance < $1.distance }?.end
    }

    #if os(macOS)
    /// The cursor over a range handle, which moves the way the text runs.
    private func rangeCursor(at viewPoint: CGPoint) -> NSCursor? {
        rangeEnd(at: viewPoint).map { $0.movesVertically ? .resizeUpDown : .resizeLeftRight }
    }
    #endif

    /// Starts moving one end of the selected text markup if the press is on its handle.
    func beginRangeEdit(at viewPoint: CGPoint) -> Bool {
        guard let end = markupEnd(at: viewPoint), let editor,
              let annotation = editor.selectedAnnotation, let page = annotation.page,
              let first = annotation.textLines.first, let last = annotation.textLines.last else { return false }
        editor.noteEditingAnnotation = nil
        clearSelection()
        // Just inside the other end, so its first or last character stays marked.
        let anchor = end == .start ? last.end : first.start
        rangeEdit = (annotation, page, end, anchor)
        rangeCaret = annotation.replacingCaret.map { ($0, $0.bounds) }
        editor.beginLiveEdit(annotation)
        return true
    }

    /// Re-marks the text from the fixed end to the pointer, as a text selection would.
    @discardableResult
    func continueRangeEdit(to viewPoint: CGPoint) -> Bool {
        guard let edit = rangeEdit, let editor else { return false }
        let pageBounds = edit.page.bounds(for: displayBox)
        var point = convert(viewPoint, to: edit.page)
        point.x = min(max(point.x, pageBounds.minX), pageBounds.maxX)
        point.y = min(max(point.y, pageBounds.minY), pageBounds.maxY)
        let selection = edit.end == .start
            ? edit.page.selection(from: point, to: edit.anchor)
            : edit.page.selection(from: edit.anchor, to: point)
        guard let selection,
              !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        // Down to a letter or two, the text runs as it did.
        let lines = TextLineGeometry.lines(for: selection, on: edit.page,
                                           assuming: edit.annotation.textLines.first?.direction)
        guard !lines.isEmpty else { return true }
        editor.liveEdit(edit.annotation) { AnnotationFactory.setLines(lines, of: $0) }
        if let caret = rangeCaret?.caret,
           let bounds = AnnotationFactory.replaceCaretBounds(after: edit.annotation, on: edit.page) {
            caret.bounds = bounds
            caret.refreshAppearance()
            annotationsChanged(on: edit.page)
        }
        return true
    }

    @discardableResult
    func endRangeEdit() -> Bool {
        guard rangeEdit != nil else { return false }
        rangeEdit = nil
        editor?.endLiveEdit(actionName: "Change Range")
        // The caret's move, undone with the range: put it back, then move it as an edit.
        if let (caret, before) = rangeCaret {
            rangeCaret = nil
            let after = caret.bounds
            caret.bounds = before
            editor?.edit(caret, actionName: "Change Range") { $0.bounds = after }
        }
        return true
    }

    func beginArea(at viewPoint: CGPoint) {
        guard let page = page(for: viewPoint, nearest: true) else { return }
        areaStart = (page, convert(viewPoint, to: page))
    }

    /// The dragged rectangle in page coordinates, kept on the page.
    private func areaRect(to viewPoint: CGPoint) -> CGRect? {
        guard let start = areaStart else { return nil }
        let end = convert(viewPoint, to: start.page)
        let rect = CGRect(x: min(start.point.x, end.x), y: min(start.point.y, end.y),
                          width: abs(end.x - start.point.x), height: abs(end.y - start.point.y))
        return rect.intersection(start.page.bounds(for: displayBox))
    }

    func continueArea(to viewPoint: CGPoint) {
        guard let page = areaStart?.page, let rect = areaRect(to: viewPoint), let editor else { return }
        // Live preview: a temporary annotation that isn't registered for undo.
        let style = editor.style(for: .area)
        if let preview = areaPreview { page.removeAnnotation(preview) }
        let preview = AnnotationFactory.area(rect, color: style.platformColor, width: style.width)
        style.apply(to: preview) // its fill, dashes and opacity, as it will be drawn
        page.addAnnotation(preview)
        areaPreview = preview
    }

    func endArea(at viewPoint: CGPoint?, commit: Bool = true) {
        if let page = areaStart?.page {
            if let preview = areaPreview { page.removeAnnotation(preview) }
            // A click or a tiny drag isn't an area.
            if commit, let viewPoint, let rect = areaRect(to: viewPoint), rect.width >= 4, rect.height >= 4 {
                editor?.addArea(rect, on: page)
            }
        }
        areaStart = nil
        areaPreview = nil
    }

    // MARK: Text boxes

    /// The text box under a point (view coordinates), if any.
    func textBox(at viewPoint: CGPoint) -> PDFAnnotation? {
        guard let annotation = userAnnotation(at: viewPoint), annotation.isTextBox else { return nil }
        return annotation
    }

    /// A Text tool press: types in the text box under it (or moves it, if dragged), or
    /// starts a new box there.
    func beginTextPress(at viewPoint: CGPoint) {
        guard let editor else { return }
        editor.endTextEditing(select: false)
        clearSelection()
        if let box = textBox(at: viewPoint), let page = box.page {
            let point = convert(viewPoint, to: page)
            textPress = (box, page, point)
            editor.selectedAnnotation = box
            move = (box, page, point, box.bounds)
            editor.beginLiveEdit(box)
        } else if let page = page(for: viewPoint, nearest: true) {
            editor.selectedAnnotation = nil
            textPress = (nil, page, convert(viewPoint, to: page))
        }
    }

    /// The rectangle dragged out for a new text box (page coordinates), kept on the page.
    private func textRect(to viewPoint: CGPoint) -> CGRect? {
        guard let press = textPress, press.annotation == nil else { return nil }
        let end = convert(viewPoint, to: press.page)
        let rect = CGRect(x: min(press.point.x, end.x), y: min(press.point.y, end.y),
                          width: abs(end.x - press.point.x), height: abs(end.y - press.point.y))
        return rect.intersection(press.page.bounds(for: displayBox))
    }

    @discardableResult
    func continueTextPress(to viewPoint: CGPoint) -> Bool {
        guard let press = textPress else { return false }
        if press.annotation != nil { return continueMove(to: viewPoint) }
        // An outline of the box being dragged out, as a temporary annotation.
        if let preview = textPreview { press.page.removeAnnotation(preview) }
        textPreview = nil
        if let rect = textRect(to: viewPoint), rect.width >= 4 {
            let preview = AnnotationFactory.area(rect, color: PlatformColor.gray, width: 0.75)
            preview.setLineDash(.dashed)
            press.page.addAnnotation(preview)
            textPreview = preview
        }
        return true
    }

    /// Ends a Text tool press. `moved`: it was a drag, not a click.
    @discardableResult
    func endTextPress(at viewPoint: CGPoint?, moved: Bool) -> Bool {
        guard let press = textPress, let editor else { return false }
        textPress = nil
        if let preview = textPreview { press.page.removeAnnotation(preview) }
        textPreview = nil
        if let box = press.annotation {
            endMove()
            if !moved { editor.beginTextEditing(box) }
            return true
        }
        guard let viewPoint else { return true }
        if moved, let rect = textRect(to: viewPoint), rect.width >= 12 {
            // Dragged out: as wide as the drag, the text wrapping to it.
            editor.addTextBox(topLeft: CGPoint(x: rect.minX, y: rect.maxY), width: rect.width, text: placedText, on: press.page)
        } else {
            // A click: the first line's middle where it was clicked.
            let font = editor.style(for: .text).textFont.platformFont
            let topLeft = CGPoint(x: press.point.x - TextBoxLayout.sideInset,
                                  y: press.point.y + TextBoxLayout.topInset + TextBoxLayout.lineHeight(font) / 2)
            editor.addTextBox(topLeft: topLeft, width: nil, text: placedText, on: press.page)
        }
        return true
    }

    /// The blank to write in under a point (view coordinates), in Fill & Sign.
    func blank(at viewPoint: CGPoint) -> (blank: FormBlank, page: PDFPage)? {
        guard let editor, editor.fillsBlanks, let page = page(for: viewPoint, nearest: false) else { return nil }
        let point = convert(viewPoint, to: page)
        return editor.blanks(on: page).first { $0.rect.contains(point) }.map { ($0, page) }
    }

    /// A click or tap on a blank: types in a text box on it. Returns whether there was one.
    private func typeInBlank(at viewPoint: CGPoint) -> Bool {
        guard let (blank, page) = blank(at: viewPoint) else { return false }
        clearSelection()
        editor?.typeInBlank(blank, on: page)
        return true
    }

    /// What a new text box starts with: today's date for the Date tool.
    private var placedText: String? { tool == .date ? editor?.dateStyle.string() : nil }

    // MARK: Stamps and signatures

    /// A Signature or Stamp tool press: moves the stamp under it (if dragged), or starts
    /// placing one there.
    func beginStampPress(at viewPoint: CGPoint) {
        guard let editor else { return }
        editor.endTextEditing(select: false)
        editor.noteEditingAnnotation = nil
        clearSelection()
        if let stamp = userAnnotation(at: viewPoint), stamp.isStamp, let page = stamp.page {
            let point = convert(viewPoint, to: page)
            stampPress = (stamp, page, point)
            editor.selectedAnnotation = stamp
            move = (stamp, page, point, stamp.bounds)
            editor.beginLiveEdit(stamp)
        } else if let page = page(for: viewPoint, nearest: true) {
            editor.selectedAnnotation = nil
            stampPress = (nil, page, convert(viewPoint, to: page))
        }
    }

    private func stampRect(to viewPoint: CGPoint) -> CGRect? {
        guard let press = stampPress, press.annotation == nil else { return nil }
        let end = convert(viewPoint, to: press.page)
        let rect = CGRect(x: min(press.point.x, end.x), y: min(press.point.y, end.y),
                          width: abs(end.x - press.point.x), height: abs(end.y - press.point.y))
        return rect.intersection(press.page.bounds(for: displayBox))
    }

    @discardableResult
    func continueStampPress(to viewPoint: CGPoint) -> Bool {
        guard let press = stampPress else { return false }
        if press.annotation != nil { return continueMove(to: viewPoint) }
        if let preview = stampPreview { press.page.removeAnnotation(preview) }
        stampPreview = nil
        if let rect = stampRect(to: viewPoint), rect.width >= 4, rect.height >= 4 {
            let preview = AnnotationFactory.area(rect, color: PlatformColor.gray, width: 0.75)
            preview.setLineDash(.dashed)
            press.page.addAnnotation(preview)
            stampPreview = preview
        }
        return true
    }

    /// Ends a Signature or Stamp tool press. `moved`: it was a drag, not a click. With
    /// nothing to place yet (no signature saved), asks for one.
    @discardableResult
    func endStampPress(at viewPoint: CGPoint?, moved: Bool) -> Bool {
        guard let press = stampPress, let editor else { return false }
        stampPress = nil
        if let preview = stampPreview { press.page.removeAnnotation(preview) }
        stampPreview = nil
        if press.annotation != nil {
            endMove()
            return true
        }
        guard let viewPoint else { return true }
        guard let content = editor.pendingStampContent(for: tool) else {
            if tool == .signature { editor.showsSignatureCreator = true }
            if tool == .image { editor.showsImageStampPicker = true }
            return true
        }
        let rect = moved ? stampRect(to: viewPoint).flatMap { $0.width >= 12 && $0.height >= 6 ? $0 : nil } : nil
        editor.placeStamp(content, at: press.point, in: rect, on: press.page)
        return true
    }

    /// A markup from a context menu, for the selected text.
    private func markUpSelection(_ markup: SelectionMarkup) {
        switch markup.subtype {
        case let subtype?:
            editor?.markupSelection(markup.tool, subtype: subtype)
        case nil:
            guard let selection = currentSelection else { return }
            editor?.replaceText(selection)
            clearSelection()
            editor?.hideTextBar()
        }
    }

    func applyMarkupToSelection(_ markupTool: AnnotationTool) {
        guard let selection = currentSelection,
              let text = selection.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        editor?.applyMarkup(markupTool, to: selection)
        clearSelection()
    }

    // MARK: - macOS

    #if os(macOS)
    private var isInking = false
    private var isMarkingArea = false
    /// Last mouse location (window coordinates) while dragging the page with the hand.
    private var panLocation: NSPoint?
    /// A click that started on a link: followed on mouse up unless it turns into a drag.
    private var pendingLink: (link: PDFAnnotation, location: NSPoint)?
    /// With a text-markup tool, a press on an existing annotation: a click (not a drag)
    /// selects it instead of marking the text again.
    private var markupPress: (annotation: PDFAnnotation, location: NSPoint)?
    /// With the Pen or Area tool, an annotation of that kind under the press: selected if
    /// the press turns out to be a click.
    private var drawPress: (annotation: PDFAnnotation?, location: NSPoint)?

    // MARK: Hand tool
    //
    // With the Select tool the pointer is a hand everywhere except over text and links:
    // over text it selects, elsewhere (margins, images, blank space) dragging moves the page.

    private func isOverText(_ viewPoint: CGPoint) -> Bool {
        guard let page = page(for: viewPoint, nearest: false) else { return false }
        let point = convert(viewPoint, to: page)
        let index = page.characterIndex(at: point)
        guard index >= 0 else { return false }
        return page.characterBounds(at: index).insetBy(dx: -2, dy: -3).contains(point)
    }

    private func isOverLink(_ viewPoint: CGPoint) -> Bool {
        linkAnnotation(at: viewPoint) != nil
    }

    // MARK: Link previews

    private var hoveredLink: PDFAnnotation?
    private var previewWork: DispatchWorkItem?

    /// Shows a preview of the link's target after the pointer rests on it briefly.
    private func updateLinkHover(at viewPoint: CGPoint) {
        let link = linkAnnotation(at: viewPoint)
        guard link !== hoveredLink else { return }
        cancelLinkHover()
        editor?.hideLinkPreview()
        guard let link else { return }
        hoveredLink = link
        let work = DispatchWorkItem { [weak self] in self?.editor?.showLinkPreview(for: link) }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func cancelLinkHover() {
        previewWork?.cancel()
        previewWork = nil
        hoveredLink = nil
    }

    /// Reports the pointer leaving this view (for the loupe), whatever PDFKit tracks itself.
    private var exitTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = exitTrackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: ["loupe": true])
        addTrackingArea(area)
        exitTrackingArea = area
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        cancelLinkHover()
        editor?.hideLinkPreview()
        loupeLocation = nil
        editor?.overlay.updateLoupe(nil)
    }

    // MARK: Loupe

    /// Last pointer position (view coordinates), to keep the loupe current while scrolling.
    private var loupeLocation: CGPoint?

    private func updateLoupe(at viewPoint: CGPoint) {
        guard let editor else { return }
        guard editor.showsLoupe, let page = page(for: viewPoint, nearest: false) else {
            loupeLocation = nil
            editor.overlay.updateLoupe(nil)
            return
        }
        loupeLocation = viewPoint
        // The page area under the lens, shown `loupeMagnification` times larger than on screen.
        let shape = editor.loupeShape
        let lens = shape.size
        let magnification = scaleFactor * CGFloat(editor.loupeMagnification)
        let center = convert(viewPoint, to: page)
        let region = CGRect(x: center.x - lens.width / magnification / 2,
                            y: center.y - lens.height / magnification / 2,
                            width: lens.width / magnification, height: lens.height / magnification)
        let backing = window?.backingScaleFactor ?? 2
        guard let image = PageRenderer.image(
            of: page, region: region,
            pixelSize: CGSize(width: lens.width * backing, height: lens.height * backing)
        ) else { return editor.overlay.updateLoupe(nil) }
        let anchor = swiftUIRect(fromPage: CGRect(origin: center, size: .zero), on: page).origin
        editor.overlay.updateLoupe(LoupeState(
            image: image, center: anchor, size: lens, cornerRadius: shape.cornerRadius,
            appearance: editor.pageAppearance))
    }

    /// Re-renders the loupe after scrolling or zooming, at the last pointer position.
    func refreshLoupe() {
        guard let location = loupeLocation else { return }
        updateLoupe(at: location)
    }

    // MARK: PDFKit's own note bubbles

    /// PDFKit adds a small speech-bubble image beside every highlight that has a note
    /// when a page is laid out. The app shows notes with its own post-its, so these
    /// would duplicate them; hide them wherever they appear. (There's no public switch:
    /// they're image views placed directly in PDFKit's page views.)
    func hideBuiltInNoteBubbles() {
        guard let documentView else { return }
        for pageView in documentView.subviews {
            for view in pageView.subviews where !view.isHidden
                && String(describing: type(of: view)) == "PDFCursorManagingImageView" {
                view.isHidden = true
            }
        }
    }

    // MARK: Sharp annotations

    /// PDFKit draws the page itself in tiles at the current zoom, but each annotation in a
    /// layer of its own (`PDFPageLayerAnnotationEffect`) rendered at one pixel per point
    /// and then magnified, so ink, shapes and other marks look jagged once zoomed in.
    /// Render those layers at the on-screen resolution instead. Cheap when nothing has
    /// changed: only layers whose scale is off are redrawn. (No public switch either.)
    func sharpenAnnotationLayers() {
        guard let root = documentView?.layer else { return }
        let wanted = max(scaleFactor, 0.1) * (window?.backingScaleFactor ?? 2)
        func visit(_ layer: CALayer) {
            if String(describing: type(of: layer)) == "PDFPageLayerAnnotationEffect" {
                // Keep a large annotation's bitmap within bounds when zoomed far in.
                let side = max(layer.bounds.width, layer.bounds.height, 1)
                let scale = min(wanted, max(1, Self.maxAnnotationPixels / side))
                if abs(layer.contentsScale - scale) > 0.01 {
                    layer.contentsScale = scale
                    layer.setNeedsDisplay()
                }
            }
            layer.sublayers?.forEach(visit)
        }
        visit(root)
    }

    private static let maxAnnotationPixels: CGFloat = 4096

    override func annotationsChanged(on page: PDFPage) {
        super.annotationsChanged(on: page)
        // PDFKit makes new annotation layers for the page as it redraws it.
        DispatchQueue.main.async { [weak self] in self?.sharpenAnnotationLayers() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sharpenAnnotationLayers()
    }

    // MARK: Page colours

    /// Recolours pages with Core Image filters on the view (the PDF itself is unchanged).
    func applyPageAppearance(_ appearance: PageAppearance) {
        wantsLayer = true
        layerUsesCoreImageFilters = true
        contentFilters = PageAppearanceFilters.filters(for: appearance)
        pageShadowsEnabled = PageAppearanceFilters.showsPageShadows(for: appearance)
        // No background of its own: the canvas behind (`CanvasBackdrop`, already in the
        // page colours) shows around the pages, so it matches the canvas under the islands
        // exactly (PDFKit draws even the same colour a shade off).
        backgroundColor = .clear
        internalScrollView?.drawsBackground = false
        internalScrollView?.contentView.drawsBackground = false
    }

    private func scrollBy(dx: CGFloat, dy: CGFloat) {
        guard let scrollView = internalScrollView else { return }
        let clip = scrollView.contentView
        // PDFView zooms by magnifying the scroll view, so the clip view's bounds are in
        // unzoomed units: convert the on-screen distance first.
        let unitsPerPoint = clip.frame.width > 0 ? clip.bounds.width / clip.frame.width : 1
        var origin = clip.bounds.origin
        origin.x -= dx * unitsPerPoint
        origin.y += (clip.isFlipped ? dy : -dy) * unitsPerPoint
        let target = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: target.origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func toolDidChange() {
        guard tool != lastTool else { return }
        lastTool = tool
        finishLine()
        if tool != .select {
            clearSelection()
            editor?.hideTextBar()
        }
        window?.invalidateCursorRects(for: self)
    }

    /// A mouse's back and forward buttons step through the jumps, as in a browser.
    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 3: editor?.goBack()
        case 4: editor?.goForward()
        default: super.otherMouseDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        editor?.hideTextBar()
        cancelLinkHover()
        editor?.hideLinkPreview()
        let point = convert(event.locationInWindow, from: nil)
        // A click anywhere else finishes typing in a form field.
        if let editing = editor?.fieldEditingAnnotation, fillableField(at: point) !== editing {
            editor?.endFieldEditing()
        }
        if tool.fillsForms, !drawsLines, fillField(at: point) { return }
        if typeInBlank(at: point) { return }
        if event.clickCount == 2, drawsLines || tool == .select, removeLinePoint(at: point) { return }
        if drawsLines {
            pressLine(at: point, clickCount: event.clickCount)
            return
        }
        if tool == .ink {
            drawPress = (ownAnnotation(at: point), event.locationInWindow)
            isInking = true
            beginInk(at: point)
            return
        }
        if tool == .area || tool.placesText || tool.placesStamps, beginResize(at: point) { return }
        if tool.placesStamps {
            stampPressLocation = event.locationInWindow
            beginStampPress(at: point)
            return
        }
        if tool.placesText {
            textPressLocation = event.locationInWindow
            beginTextPress(at: point)
            return
        }
        // A double click on a text box types in it.
        if event.clickCount == 2, tool.isViewTool, let box = textBox(at: point) {
            endMove()
            editor?.beginTextEditing(box)
            return
        }
        if beginRangeEdit(at: point) { return }
        if tool == .area {
            drawPress = (ownAnnotation(at: point), event.locationInWindow)
            editor?.selectedAnnotation = nil
            editor?.noteEditingAnnotation = nil
            clearSelection()
            isMarkingArea = true
            beginArea(at: point)
            return
        }
        if event.clickCount == 1, tool.isViewTool, let link = linkAnnotation(at: point) {
            editor?.noteEditingAnnotation = nil
            editor?.selectedAnnotation = nil
            clearSelection()
            pendingLink = (link, event.locationInWindow)
            return
        }
        if event.clickCount == 1, handlePress(at: point) { return }
        markupPress = tool.isTextMarkup
            ? userAnnotation(at: point).map { ($0, event.locationInWindow) }
            : nil
        // Arrow only selects. Hand moves the page; over text it selects text if the
        // "Hand selects text" setting is on (the default).
        // On an annotation it picked, the hand moves the page rather than selecting text.
        let picked = handPicksAnnotation(at: point)
        let pans = tool == .hand && !isOverLink(point)
            && (picked || !(ReadingSettings.handSelectsText && isOverText(point)))
        if event.clickCount == 1, pans {
            if !picked { clearSelection() }
            panLocation = event.locationInWindow
            NSCursor.closedHand.set()
            return
        }
        // While form fields are off, PDFKit isn't given a click on one: it would fill
        // the field in itself.
        if editor?.formFieldsEnabled == false, widget(at: point) != nil { return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let pending = pendingLink {
            let moved = hypot(event.locationInWindow.x - pending.location.x, event.locationInWindow.y - pending.location.y)
            guard moved > 4 else { return }
            // Not a click after all: with the Hand, move the page.
            pendingLink = nil
            if tool == .hand {
                panLocation = pending.location
                NSCursor.closedHand.set()
            } else {
                return
            }
        }
        if let last = panLocation {
            let location = event.locationInWindow
            scrollBy(dx: location.x - last.x, dy: location.y - last.y)
            panLocation = location
            NSCursor.closedHand.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if isInking { return continueInk(to: point) }
        if continueLinePointEdit(to: point) { return }
        if lineDraft != nil { return moveLine(to: point) }
        if continueResize(to: point) { return }
        if continueRangeEdit(to: point) { return }
        if isMarkingArea { return continueArea(to: point) }
        if continueTextPress(to: point) { return }
        if continueStampPress(to: point) { return }
        if continueMove(to: point) { return }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if let pending = pendingLink {
            pendingLink = nil
            follow(pending.link)
            return
        }
        if panLocation != nil {
            panLocation = nil
            NSCursor.openHand.set()
            return
        }
        // A click (not a drag) with the Pen or Area tool on one of its own kind.
        let clicked: PDFAnnotation? = drawPress.flatMap { press in
            hypot(event.locationInWindow.x - press.location.x,
                  event.locationInWindow.y - press.location.y) <= 4 ? press.annotation : nil
        }
        drawPress = nil
        if isInking {
            isInking = false
            endInk(commit: clicked == nil)
            if let clicked { select(clicked) } else { editor?.selectedAnnotation = nil }
            return
        }
        if isMarkingArea {
            isMarkingArea = false
            endArea(at: convert(event.locationInWindow, from: nil))
            if let clicked { select(clicked) }
            return
        }
        if let start = textPressLocation {
            textPressLocation = nil
            let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4
            if endTextPress(at: convert(event.locationInWindow, from: nil), moved: moved) { return }
        }
        if let start = stampPressLocation {
            stampPressLocation = nil
            let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4
            if endStampPress(at: convert(event.locationInWindow, from: nil), moved: moved) { return }
        }
        if endLinePointEdit() || endMove() || endResize() || endRangeEdit() { return }
        if drawsLines {
            releaseLine(at: convert(event.locationInWindow, from: nil))
            return
        }
        super.mouseUp(with: event)
        if let press = markupPress {
            markupPress = nil
            let moved = hypot(event.locationInWindow.x - press.location.x,
                              event.locationInWindow.y - press.location.y)
            if moved <= 4 {
                // A click (or double click) on an annotation selects it.
                clearSelection()
                editor?.selectedAnnotation = press.annotation
                return
            }
        }
        if tool.isTextMarkup {
            applyMarkupToSelection(tool)
        } else if tool.isViewTool {
            editor?.textSelectionFinished()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        updateLinkHover(at: point)
        updateLoupe(at: point)
        if tool.fillsForms, let field = fillableField(at: point) {
            (field.isTextField ? NSCursor.iBeam : NSCursor.pointingHand).set()
            return
        }
        if blank(at: point) != nil {
            NSCursor.iBeam.set()
            return
        }
        switch tool {
        case .hand:
            if isOverLink(point) || handPicksAnnotation(at: point) {
                NSCursor.pointingHand.set()
            } else if ReadingSettings.handSelectsText && isOverText(point) {
                NSCursor.iBeam.set()
            } else {
                NSCursor.openHand.set()
            }
        case .area:
            (resizeHandle(at: point)?.cursor ?? NSCursor.crosshair).set()
        case .ink:
            if drawsLines { moveLine(to: point) }
            (drawsLines && isOverLineHandle(point) ? NSCursor.openHand : NSCursor.crosshair).set()
        case .note:
            let overNote = userAnnotation(at: point)?.subtypeName == "Text"
            (overNote ? NSCursor.pointingHand : NSCursor.crosshair).set()
        case .text, .formText, .date:
            (resizeHandle(at: point)?.cursor ?? NSCursor.iBeam).set()
        case .signature, .stamp, .check, .cross, .image:
            if let handle = resizeHandle(at: point) {
                handle.cursor.set()
            } else {
                (userAnnotation(at: point)?.isStamp == true ? NSCursor.openHand : NSCursor.crosshair).set()
            }
        case .highlight, .underline, .strikeOut, .insertText:
            (rangeCursor(at: point) ?? NSCursor.iBeam).set()
        case .select:
            if let handle = resizeHandle(at: point) {
                handle.cursor.set()
            } else if isOverLineHandle(point) {
                NSCursor.openHand.set()
            } else if let cursor = rangeCursor(at: point) {
                cursor.set()
            } else if isOverLink(point) {
                NSCursor.pointingHand.set()
            } else if let annotation = userAnnotation(at: point) {
                (annotation.isMovable ? NSCursor.openHand : NSCursor.pointingHand).set()
            } else if isOverText(point) {
                NSCursor.iBeam.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: Zoom with the scroll wheel

    /// Control- or Command-scroll zooms, keeping the point under the pointer in place.
    ///
    /// Scroll events go to PDFKit's inner scroll view, which consumes them, so overriding
    /// `scrollWheel` here never sees them. Instead a local event monitor looks at scroll
    /// events before they're dispatched and turns modifier-scroll over this view into zoom.
    private var scrollZoomMonitor: Any?
    /// Esc turns the loupe off, wherever keyboard focus is in the window.
    private var loupeEscapeMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Link previews show the target; PDFKit's own link tooltips would cover them.
        LinkTooltipFilter.install()
        for monitor in [scrollZoomMonitor, loupeEscapeMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        scrollZoomMonitor = nil
        loupeEscapeMonitor = nil
        guard window != nil else { return }
        loupeEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, event.window === self.window,
                  !self.isHiddenOrHasHiddenAncestor, let editor = self.editor, editor.showsLoupe else { return event }
            editor.showsLoupe = false
            return nil
        }
        scrollZoomMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, !self.isHiddenOrHasHiddenAncestor else { return event }
            // Events without a window carry screen coordinates.
            let windowPoint: CGPoint
            if event.window === window {
                windowPoint = event.locationInWindow
            } else if event.window == nil {
                windowPoint = window.convertPoint(fromScreen: event.locationInWindow)
            } else {
                return event
            }
            let point = self.convert(windowPoint, from: nil)
            guard self.bounds.contains(point) else { return event }
            return self.zoomIfModified(event, at: point) ? nil : event
        }
    }

    deinit {
        for monitor in [scrollZoomMonitor, loupeEscapeMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Zooms for a Control/⌘ scroll at `point` (view coordinates). Returns whether it did.
    func zoomIfModified(_ event: NSEvent, at point: CGPoint) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.contains(.control) || modifiers.contains(.command) else { return false }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return true }
        // Trackpads send many small, precise deltas; mouse wheels send a few line steps.
        let factor = exp(delta * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1))
        zoom(by: factor, keeping: point)
        return true
    }

    /// Changes the zoom so the page point under `viewPoint` stays under it.
    func zoom(by factor: CGFloat, keeping viewPoint: CGPoint) {
        let newScale = min(max(scaleFactor * factor, minScaleFactor), maxScaleFactor)
        guard newScale != scaleFactor else { return }
        let page = self.page(for: viewPoint, nearest: true)
        let pagePoint = page.map { convert(viewPoint, to: $0) }

        autoScales = false
        scaleFactor = newScale
        layoutDocumentView()

        guard let page, let pagePoint else { return }
        let moved = convert(pagePoint, from: page)
        // scrollBy works like dragging the content (in window orientation).
        let dx = viewPoint.x - moved.x
        let dy = isFlipped ? moved.y - viewPoint.y : viewPoint.y - moved.y
        scrollBy(dx: dx, dy: dy)
    }

    override func keyDown(with event: NSEvent) {
        guard let editor else { return super.keyDown(with: event) }
        if lineDraft != nil {
            switch event.keyCode {
            case 36, 76, 53: return finishLine() // return, enter, escape
            case 51, 117: return removeLastLinePoint() // delete, forward delete
            default: break
            }
        }
        switch event.keyCode {
        case 51, 117: // delete, forward delete
            if let annotation = editor.selectedAnnotation {
                editor.delete(annotation)
                return
            }
        case 53: // escape
            if editor.selectedAnnotation != nil {
                editor.selectedAnnotation = nil
                return
            }
            if editor.tool != .select {
                editor.tool = .select
                return
            }
        default:
            break
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        var extra: [NSMenuItem] = []

        let point = convert(event.locationInWindow, from: nil)
        if let annotation = userAnnotation(at: point) {
            extra.append(MenuAction.item("Delete \(annotation.displayName)") { [weak self] in
                self?.editor?.delete(annotation)
            })
        }

        if let text = currentSelection?.string, !text.isEmpty {
            for markup in SelectionMarkup.allCases {
                extra.append(MenuAction.item(markup.title) { [weak self] in
                    self?.markUpSelection(markup)
                })
            }
        }

        if !extra.isEmpty {
            extra.append(.separator())
            for (offset, item) in extra.enumerated() { menu.insertItem(item, at: offset) }
        }
        return menu
    }
    #endif

    // MARK: - iOS / iPadOS

    #if os(iOS)
    private lazy var drawPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDrawPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        return pan
    }()

    private lazy var tap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTapGesture(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = tapDelegate
        return tap
    }()

    private let tapDelegate = SimultaneousGestureDelegate()
    private var sweepStart: (page: PDFPage, point: CGPoint)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, drawPan.view == nil else { return }
        addGestureRecognizer(drawPan)
        addGestureRecognizer(tap)
        lastTool = .select
        configureGestures()
    }

    var internalScrollView: UIScrollView? {
        func find(in view: UIView) -> UIScrollView? {
            for sub in view.subviews {
                if let scroll = sub as? UIScrollView { return scroll }
                if let found = find(in: sub) { return found }
            }
            return nil
        }
        return find(in: self)
    }

    func toolDidChange() {
        // Also when only how the tool works changed (Insert Text doesn't sweep over text).
        configureGestures()
        guard tool != lastTool else { return }
        lastTool = tool
        finishLine()
        if tool != .select { clearSelection() }
    }

    /// Hover previews and the loupe are Mac-only for now.
    func cancelLinkHover() {}
    func refreshLoupe() {}
    func hideBuiltInNoteBubbles() {}
    func sharpenAnnotationLayers() {}

    /// Page colours are drawn by `PageAppearanceOverlay` (SwiftUI) on iOS.
    func applyPageAppearance(_ appearance: PageAppearance) {}

    /// Drawing tools take one-finger drags; two fingers keep scrolling and zooming.
    private func configureGestures() {
        let drawing = tool.drawsByDragging || (tool.isTextMarkup && editor?.insertsText != true) || tool.placesText || tool.placesStamps
        drawPan.isEnabled = drawing
        internalScrollView?.panGestureRecognizer.minimumNumberOfTouches = drawing ? 2 : 1
    }

    @objc private func handleTapGesture(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: self)
        if let editing = editor?.fieldEditingAnnotation, fillableField(at: location) !== editing {
            editor?.endFieldEditing()
        }
        if tool.fillsForms, !drawsLines, fillField(at: location) { return }
        if typeInBlank(at: location) { return }
        // PDFKit follows links itself, except when an annotation covers them.
        if tool.isViewTool, let link = linkAnnotation(at: location), userAnnotation(at: location) != nil {
            follow(link)
            return
        }
        // With the Signature or Stamp tool, a tap places one (or selects the one there).
        if tool.placesStamps {
            beginStampPress(at: location)
            endStampPress(at: location, moved: false)
            return
        }
        // With the Text tool, a tap types in the box there or places a new one.
        if tool.placesText {
            beginTextPress(at: location)
            endTextPress(at: location, moved: false)
            return
        }
        // With the Line stroke, each tap places a point; tapping the last one finishes.
        if drawsLines {
            pressLine(at: location, clickCount: 1)
            releaseLine(at: location)
            return
        }
        // With the Pen or Area tool, tapping one of its own kind selects it.
        if let annotation = ownAnnotation(at: location) {
            select(annotation)
            return
        }
        // Inserting text: a tap places a caret, or opens the one there.
        if editor?.insertsText == true {
            handlePress(at: location)
            return
        }
        // With a text-markup tool, tapping an existing annotation selects it.
        if tool.isTextMarkup, let annotation = userAnnotation(at: location) {
            editor?.noteEditingAnnotation = nil
            editor?.selectedAnnotation = annotation
            return
        }
        handlePress(at: location)
        endMove() // moving by touch isn't supported yet
    }

    @objc private func handleDrawPan(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        if drawsLines {
            // Dragging a point of the selected Line moves it; elsewhere a drag places the
            // next point where it ends (starting the line where it began).
            switch gesture.state {
            case .began:
                let translation = gesture.translation(in: self)
                let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                if beginLinePointEdit(at: start) {
                    continueLinePointEdit(to: location)
                    return
                }
                if lineDraft == nil { pressLine(at: start, clickCount: 1) }
                moveLine(to: location)
            case .changed:
                if !continueLinePointEdit(to: location) { moveLine(to: location) }
            case .ended:
                if !endLinePointEdit() { releaseLine(at: location) }
            default:
                endLinePointEdit()
            }
            return
        }
        if tool == .ink {
            switch gesture.state {
            case .began: beginInk(at: location)
            case .changed: continueInk(to: location)
            case .ended: endInk()
            default: endInk(commit: false)
            }
            return
        }
        if tool.placesText {
            // A side of the selected box widens it; a drag on a box moves it; elsewhere
            // it drags out a new box.
            if gesture.state == .began {
                if beginResize(at: location) { return }
                let translation = gesture.translation(in: self)
                beginTextPress(at: CGPoint(x: location.x - translation.x, y: location.y - translation.y))
            }
            if resize != nil {
                if gesture.state == .changed { continueResize(to: location) } else { endResize() }
                return
            }
            switch gesture.state {
            case .began, .changed: continueTextPress(to: location)
            case .ended: endTextPress(at: location, moved: true)
            default: endTextPress(at: nil, moved: true)
            }
            return
        }
        if tool.placesStamps {
            if gesture.state == .began {
                if beginResize(at: location) { return }
                let translation = gesture.translation(in: self)
                beginStampPress(at: CGPoint(x: location.x - translation.x, y: location.y - translation.y))
            }
            if resize != nil {
                if gesture.state == .changed { continueResize(to: location) } else { endResize() }
                return
            }
            switch gesture.state {
            case .began, .changed: continueStampPress(to: location)
            case .ended: endStampPress(at: location, moved: true)
            default: endStampPress(at: nil, moved: true)
            }
            return
        }
        if tool == .area {
            if gesture.state == .began, beginResize(at: location) { return }
            if resize != nil {
                if gesture.state == .changed { continueResize(to: location) } else { endResize() }
                return
            }
            switch gesture.state {
            case .began: beginArea(at: location)
            case .changed: continueArea(to: location)
            case .ended: endArea(at: location)
            default: endArea(at: nil, commit: false)
            }
            return
        }

        // Dragging a range handle of the selected markup changes its range.
        if gesture.state == .began, beginRangeEdit(at: location) { return }
        if rangeEdit != nil {
            if gesture.state == .changed { continueRangeEdit(to: location) } else { endRangeEdit() }
            return
        }

        // Text-markup sweep, like dragging a highlighter across the line.
        switch gesture.state {
        case .began:
            if let page = page(for: location, nearest: true) {
                sweepStart = (page, convert(location, to: page))
            }
        case .changed:
            guard let start = sweepStart, let page = page(for: location, nearest: true) else { return }
            let point = convert(location, to: page)
            currentSelection = document?.selection(from: start.page, at: start.point, to: page, at: point)
        case .ended:
            applyMarkupToSelection(tool)
            sweepStart = nil
        default:
            clearSelection()
            sweepStart = nil
        }
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard let text = currentSelection?.string, !text.isEmpty else { return }
        let actions = SelectionMarkup.allCases.map { markup in
            UIAction(title: markup.title, image: markup.image) { [weak self] _ in
                self?.markUpSelection(markup)
            }
        }
        builder.insertChild(UIMenu(options: .displayInline, children: actions), atStartOfMenu: .standardEdit)
    }
    #endif
}

#if os(iOS)
/// Lets our tap recognizer run alongside PDFKit's own gestures.
private final class SimultaneousGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif

#if os(macOS)
/// Closure-backed menu items for context menus.
final class MenuAction: NSObject {
    private let handler: () -> Void
    private init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc private func runHandler() { handler() }

    static func item(_ title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(handler)
        let item = NSMenuItem(title: title, action: #selector(runHandler), keyEquivalent: "")
        item.target = action
        item.representedObject = action // keeps the target alive
        return item
    }
}
#endif

/// The markups a context menu offers for selected text.
private enum SelectionMarkup: CaseIterable {
    case highlight, underline, squiggly, strikeOut, replace

    var tool: AnnotationTool {
        switch self {
        case .highlight: .highlight
        case .underline, .squiggly: .underline
        case .strikeOut, .replace: .strikeOut
        }
    }

    /// nil: Replace Text.
    var subtype: PDFAnnotationSubtype? {
        switch self {
        case .highlight: .highlight
        case .underline: .underline
        case .squiggly: .squiggly
        case .strikeOut: .strikeOut
        case .replace: nil
        }
    }

    var title: String {
        switch self {
        case .highlight: AnnotationTool.highlight.title
        case .underline: UnderlineStyle.straight.title
        case .squiggly: UnderlineStyle.squiggly.title
        case .strikeOut: TextEdit.strikeOut.title
        case .replace: TextEdit.replace.title + "…"
        }
    }

    #if os(iOS)
    var image: UIImage? {
        switch self {
        case .highlight: UIImage(systemName: AnnotationTool.highlight.systemImage)
        case .underline: UIImage(systemName: UnderlineStyle.straight.systemImage)
        case .squiggly: UIImage(named: UnderlineStyle.squigglySymbol)
        case .strikeOut: UIImage(systemName: TextEdit.strikeOut.systemImage)
        case .replace: UIImage(systemName: TextEdit.replace.systemImage)
        }
    }
    #endif
}

/// Which end of a text markup's range a handle moves.
enum MarkupEnd {
    case start, end
}

/// The eight grips of a selected area: corners and edge midpoints.
/// `x` and `y` say which sides it moves (-1 = left/bottom, 1 = right/top, 0 = neither), in page space.
enum ResizeHandle: CaseIterable {
    case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left

    /// The handles a selected annotation has: all round an area, the sides of a text box
    /// (its height follows its text).
    static func handles(for annotation: PDFAnnotation) -> [ResizeHandle] {
        if annotation.isArea { return allCases }
        if annotation.isTextBox { return [.left, .right] }
        if annotation.isStamp { return [.bottomLeft, .bottomRight, .topRight, .topLeft] }
        return []
    }

    var x: CGFloat {
        switch self {
        case .bottomLeft, .left, .topLeft: -1
        case .bottomRight, .right, .topRight: 1
        case .bottom, .top: 0
        }
    }

    var y: CGFloat {
        switch self {
        case .bottomLeft, .bottom, .bottomRight: -1
        case .topLeft, .top, .topRight: 1
        case .left, .right: 0
        }
    }

    /// Where the handle sits on `rect`.
    func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
    }

    /// `rect` with this handle's sides moved by `delta`. Sides stop `minimum` apart
    /// (they don't cross over) and stay inside `bounds`.
    func resize(_ rect: CGRect, by delta: CGSize, minimum: CGFloat, within bounds: CGRect) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if x < 0 { minX = min(max(minX + delta.width, bounds.minX), maxX - minimum) }
        if x > 0 { maxX = max(min(maxX + delta.width, bounds.maxX), minX + minimum) }
        if y < 0 { minY = min(max(minY + delta.height, bounds.minY), maxY - minimum) }
        if y > 0 { maxY = max(min(maxY + delta.height, bounds.maxY), minY + minimum) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    #if os(macOS)
    var cursor: NSCursor {
        switch self {
        case .left, .right: .resizeLeftRight
        case .top, .bottom: .resizeUpDown
        case .topLeft, .bottomRight: .frameResize(position: .topLeft, directions: .all)
        case .topRight, .bottomLeft: .frameResize(position: .topRight, directions: .all)
        }
    }
    #endif
}
