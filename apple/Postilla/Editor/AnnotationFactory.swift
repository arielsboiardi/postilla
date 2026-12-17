import PDFKit

/// Builds standard PDF annotations, so they show up in Preview, Acrobat and other readers.
enum AnnotationFactory {

    /// One markup annotation per page, covering every selected line on that page.
    ///
    /// Each line becomes a quad inside the same annotation (as Acrobat and others do),
    /// so a multi-line highlight is selected, listed and deleted as a single item.
    static func markup(
        _ subtype: PDFAnnotationSubtype,
        for selection: PDFSelection,
        color: PlatformColor
    ) -> [(PDFPage, PDFAnnotation)] {
        var result: [(PDFPage, PDFAnnotation)] = []

        for page in selection.pages {
            let lines = TextLineGeometry.lines(for: selection, on: page)
            guard let first = lines.first else { continue }

            let annotation = PDFAnnotation(bounds: first.rect, forType: subtype, withProperties: nil)
            annotation.color = color
            setLines(lines, of: annotation)
            annotation.modificationDate = Date()
            result.append((page, annotation))
        }
        return result
    }

    /// Makes a text markup cover `lines` (page coordinates, in reading order): its bounds
    /// enclose them and its quad points trace them.
    static func setLines(_ lines: [TextLine], of annotation: PDFAnnotation) {
        guard let first = lines.first else { return }
        let bounds = lines.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        annotation.bounds = bounds
        // Quad points are relative to the annotation's origin, four per line:
        // upper-left, upper-right, lower-left, lower-right, as the text reads. The order
        // matters: a highlight's drawing (PDFKit's, saved for other readers, or Acrobat's own)
        // rounds the ends of the line, which on the long sides of text running up the page
        // made a bow tie, and underlines go along the lower edge.
        annotation.quadrilateralPoints = lines.flatMap { line -> [NSValue] in
            let r = line.upright
            return [
                CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
                CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
            ].map {
                let p = line.direction.onPage($0)
                return NSValue(pdfPoint: CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY))
            }
        }
    }

    /// Whether a new text markup should join `existing` rather than sit on top of it:
    /// the same kind (highlight, underline...) and colour, with a line that overlaps or
    /// touches one of the new mark's lines.
    static func canMerge(_ existing: PDFAnnotation, with new: PDFAnnotation) -> Bool {
        guard existing !== new, existing.isTextMarkup, existing.subtypeName == new.subtypeName,
              existing.replacingCaret == nil,
              sameColor(existing.color, new.color), abs(existing.opacity - new.opacity) < 0.01
        else { return false }
        let newLines = new.textLines
        return existing.lineRects.contains { rect in
            newLines.contains { newLine in
                // Both as the new text runs: older marks don't say which way theirs does.
                let line = newLine.direction.upright(rect), other = newLine.upright
                let overlap = min(line.maxY, other.maxY) - max(line.minY, other.minY)
                let sameLine = overlap > 0.5 * min(line.height, other.height)
                let gap = max(line.minX, other.minX) - min(line.maxX, other.maxX)
                return sameLine && gap <= 2
            }
        }
    }

    private static func sameColor(_ a: PlatformColor, _ b: PlatformColor) -> Bool {
        func rgba(_ color: PlatformColor) -> [CGFloat]? {
            #if os(macOS)
            guard let c = color.usingColorSpace(.sRGB) else { return nil }
            return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
            #else
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
            return [r, g, b, a]
            #endif
        }
        guard let x = rgba(a), let y = rgba(b) else { return false }
        return zip(x, y).allSatisfy { abs($0 - $1) < 0.02 }
    }

    /// Joins pieces of the same visual line.
    ///
    /// PDFKit can split one line into several pieces with gaps between them, when the PDF's
    /// text layer has missing or misplaced characters (e.g. a ligature like "fi" with no
    /// text behind it). Pieces that sit on the same line and are close together are merged;
    /// pieces far apart (such as text in another column) stay separate.
    static func mergeLineRects(_ rects: [CGRect]) -> [CGRect] {
        var merged: [CGRect] = []
        for rect in rects where rect.width > 0.5 && rect.height > 0.5 {
            if let index = merged.firstIndex(where: { sameLine($0, rect) }) {
                merged[index] = merged[index].union(rect)
            } else {
                merged.append(rect)
            }
        }
        return merged
    }

    /// Selection bands that look like one block, as in Preview: each line's band is
    /// stretched to meet the next line's halfway across the gap between them, and the
    /// first and last lines get the same amount of extra height. Lines in another column
    /// (no horizontal overlap) or far apart aren't joined.
    static func selectionBands(_ lines: [CGRect]) -> [CGRect] {
        // Top to bottom (page space: larger y is higher).
        var bands = lines.sorted { $0.midY > $1.midY }
        guard !bands.isEmpty else { return bands }
        var halfGaps: [CGFloat] = []
        for i in bands.indices.dropLast() {
            let upper = bands[i], lower = bands[i + 1]
            let gap = upper.minY - lower.maxY
            let overlapsHorizontally = min(upper.maxX, lower.maxX) > max(upper.minX, lower.minX)
            guard overlapsHorizontally, gap > 0, gap < max(upper.height, lower.height) else { continue }
            let middle = (upper.minY + lower.maxY) / 2
            bands[i] = CGRect(x: upper.minX, y: middle, width: upper.width, height: upper.maxY - middle)
            bands[i + 1] = CGRect(x: lower.minX, y: lower.minY, width: lower.width, height: middle - lower.minY)
            halfGaps.append(gap / 2)
        }
        // Outer edges: the typical half-gap, or a little padding for a single line.
        let pad = halfGaps.isEmpty ? (bands[0].height * 0.12) : halfGaps.sorted()[halfGaps.count / 2]
        let last = bands.count - 1
        bands[0] = CGRect(x: bands[0].minX, y: bands[0].minY, width: bands[0].width, height: bands[0].height + pad)
        bands[last] = CGRect(x: bands[last].minX, y: bands[last].minY - pad,
                             width: bands[last].width, height: bands[last].height + pad)
        return bands
    }

    private static func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        guard overlap > 0.5 * min(a.height, b.height) else { return false }
        let gap = max(a.minX, b.minX) - min(a.maxX, b.maxX)
        return gap < 1.2 * max(a.height, b.height)
    }

    /// A sticky note centred on `point` (page coordinates).
    static func note(at point: CGPoint, color: PlatformColor) -> PDFAnnotation {
        let size: CGFloat = 22
        let bounds = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
        let annotation = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
        annotation.iconType = .note
        annotation.color = color
        annotation.contents = ""
        annotation.modificationDate = Date()
        return annotation
    }

    /// A freehand stroke through `points` (page coordinates).
    static func ink(points: [CGPoint], color: PlatformColor, width: CGFloat) -> PDFAnnotation? {
        guard !points.isEmpty else { return nil }
        let annotation = PDFAnnotation(bounds: .zero, forType: .ink, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.color = color
        setStroke(points, of: annotation)
        annotation.modificationDate = Date()
        return annotation
    }

    /// A smooth line through `points` (page coordinates) whose points can be moved later.
    /// Two points make a straight line: a standard PDF Line annotation.
    static func line(through points: [CGPoint], closed: Bool = false, arrows: LineArrows = .none,
                     color: PlatformColor, width: CGFloat) -> PDFAnnotation? {
        guard let annotation = ink(points: points, color: color, width: width) else { return nil }
        setSpline(points, closed: closed, arrows: arrows, of: annotation)
        return annotation
    }

    /// Redraws a Line through new points (page coordinates), closed or open, with or
    /// without arrowheads (unless given, as it was; a closed Line needs three points and
    /// has no arrows).
    ///
    /// Two points make it straight, and then it's a standard PDF Line annotation (its ends
    /// in /L, its arrows in /LE), so other apps treat it as the line it is and can edit
    /// it. More make it a curve, an Ink annotation: other readers draw its stroke (and its
    /// arrowheads, drawn in), and Postilla keeps the points to edit it again. The same
    /// annotation changes kind in place, so it stays selected and undo restores it.
    static func setSpline(_ points: [CGPoint], closed: Bool? = nil, arrows: LineArrows? = nil,
                          of annotation: PDFAnnotation) {
        guard !points.isEmpty else { return }
        let isClosed = (closed ?? annotation.splineIsClosed) && points.count > 2
        let arrows = isClosed ? .none : (arrows ?? annotation.lineArrows)
        if points.count == 2 {
            setStraight(from: points[0], to: points[1], arrows: arrows, of: annotation)
            return
        }
        // A curve: an Ink annotation.
        if annotation.subtypeName != "Ink" {
            annotation.removeValue(forAnnotationKey: .linePoints)
            annotation.removeValue(forAnnotationKey: .lineEndings)
            annotation.type = "Ink"
        }
        setStrokes(Spline.strokes(through: points, closed: isClosed, arrows: arrows, width: annotation.lineWidth),
                   of: annotation)
        if isClosed {
            annotation.setStored(NSNumber(value: true), .splineClosed)
        } else {
            annotation.setStored(nil, .splineClosed)
        }
        if arrows == .none {
            annotation.setStored(nil, .postillaLineEndings)
        } else {
            let names = [arrows.atStart, arrows.atEnd].map { $0 ? "OpenArrow" : "None" }
            annotation.setStored(names as NSArray, .postillaLineEndings)
        }
        let origin = annotation.bounds.origin
        let values = points.flatMap { [$0.x - origin.x, $0.y - origin.y] }
        annotation.setStored(values.map { NSNumber(value: Double($0)) } as NSArray, .splinePoints)
    }

    /// Makes a Line straight from `start` to `end` (page coordinates): a PDF Line
    /// annotation, with an open arrow at each end that has one. A line ending another app
    /// gave it (a circle, say) stays as it was.
    private static func setStraight(from start: CGPoint, to end: CGPoint, arrows: LineArrows,
                                    of annotation: PDFAnnotation) {
        let wasLine = annotation.subtypeName == "Line"
        let keptStart = wasLine ? annotation.startLineStyle : .none
        let keptEnd = wasLine ? annotation.endLineStyle : .none
        if !wasLine {
            for old in annotation.paths ?? [] { annotation.remove(old) }
            annotation.removeValue(forAnnotationKey: .inkList)
            for key: PDFAnnotationKey in [.splinePoints, .splineClosed, .postillaLineEndings] {
                annotation.setStored(nil, key)
            }
            annotation.type = "Line"
        }
        let width = annotation.lineWidth
        // Room for the line's width and its arrowheads.
        let pad = width * 2 + (arrows == .none ? 0 : Spline.arrowLength(width: width))
        let bounds = CGRect(x: min(start.x, end.x) - pad, y: min(start.y, end.y) - pad,
                            width: abs(end.x - start.x) + pad * 2, height: abs(end.y - start.y) + pad * 2)
        // The ends are relative to the bounds' origin: set the bounds first.
        annotation.bounds = bounds
        annotation.startPoint = CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY)
        annotation.endPoint = CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
        annotation.startLineStyle = arrows.atStart ? (keptStart == .none ? .openArrow : keptStart) : .none
        annotation.endLineStyle = arrows.atEnd ? (keptEnd == .none ? .openArrow : keptEnd) : .none
    }

    /// Replaces an ink annotation's stroke with the polyline through `points` (page
    /// coordinates), fitting its bounds around it.
    private static func setStroke(_ points: [CGPoint], of annotation: PDFAnnotation) {
        setStrokes([points], of: annotation)
    }

    /// Replaces an ink annotation's strokes with polylines through `strokes` (page
    /// coordinates), fitting its bounds around them all.
    private static func setStrokes(_ strokes: [[CGPoint]], of annotation: PDFAnnotation) {
        let all = strokes.joined()
        guard let first = all.first else { return }
        let width = annotation.lineWidth
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for p in all {
            minX = min(minX, p.x); minY = min(minY, p.y)
            maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }
        let pad = width * 2
        let bounds = CGRect(x: minX - pad, y: minY - pad,
                            width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)

        for old in annotation.paths ?? [] { annotation.remove(old) }
        annotation.bounds = bounds
        // Ink paths are expressed relative to the annotation's origin.
        for stroke in strokes {
            guard let start = stroke.first else { continue }
            let path = PlatformBezierPath()
            path.move(to: CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY))
            for p in stroke.dropFirst() {
                path.addLine(to: CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY))
            }
            path.lineWidth = width
            annotation.add(path)
        }
    }

    /// An outlined rectangle around an area of the page (a figure, an equation),
    /// stored as a standard Square annotation with no fill. `rect` is in page coordinates.
    static func area(_ rect: CGRect, color: PlatformColor, width: CGFloat) -> PDFAnnotation {
        // Readers draw the border just inside the bounds; grow them by half the
        // line width so the line is centred on the dragged rectangle.
        let bounds = rect.insetBy(dx: -width / 2, dy: -width / 2)
        let annotation = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.color = color
        annotation.modificationDate = Date()
        return annotation
    }
}
