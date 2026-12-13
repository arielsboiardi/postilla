import PDFKit

/// A smooth line through a few points the user places (the Pen's Line stroke).
///
/// The curve is a Catmull-Rom spline: it passes through every point, so moving a point
/// bends the line there. A closed Line is periodic: the curve runs on from the last point
/// back to the first, smooth all the way round. It's saved as an ordinary Ink annotation sampled finely enough to
/// look smooth in any reader, with the points themselves kept in a private key so the
/// app can edit them again.
enum Spline {
    /// Points along the curve through `points`, close enough together to draw it with
    /// straight segments.
    static func samples(through points: [CGPoint], closed: Bool = false) -> [CGPoint] {
        sampled(points, closed: closed).samples
    }

    /// The samples, and the index among them of each of `points`.
    private static func sampled(_ points: [CGPoint], closed: Bool) -> (samples: [CGPoint], indices: [Int]) {
        guard points.count > 2 else { return (points, Array(points.indices)) }
        var result = [points[0]]
        var indices = [0]
        for i in 0..<spanCount(points, closed: closed) {
            let (p1, c1, c2, p2) = span(i, of: points, closed: closed)
            let length = hypot(c1.x - p1.x, c1.y - p1.y) + hypot(c2.x - c1.x, c2.y - c1.y)
                + hypot(p2.x - c2.x, p2.y - c2.y)
            let steps = min(max(Int(length / 2), 4), 200)
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps), u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                result.append(CGPoint(x: a * p1.x + b * c1.x + c * c2.x + d * p2.x,
                                      y: a * p1.y + b * c1.y + c * c2.y + d * p2.y))
            }
            // The span ends on the next point (on a closed curve, the last one ends on
            // the first, which is already counted).
            if i + 1 < points.count { indices.append(result.count - 1) }
        }
        return (result, indices)
    }

    /// The points of a Line, moved to follow its drawing after another app changed it
    /// (Acrobat, say, reshapes or resizes the stroke but knows nothing of the points).
    /// Nil when the drawing is still the curve through `points`.
    ///
    /// Each point sits on the curve at a known sample; it's moved to the matching place on
    /// the new drawing: the same sample if the app kept their number, else the same
    /// fraction of the length along it.
    static func points(_ points: [CGPoint], closed: Bool, following drawing: [CGPoint]) -> [CGPoint]? {
        let (samples, indices) = sampled(points, closed: closed)
        guard drawing.count > 1, samples.count > 1 else { return nil }
        if drawing.count == samples.count {
            let unchanged = zip(drawing, samples).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.05 }
            return unchanged ? nil : indices.map { drawing[$0] }
        }
        let ours = cumulativeLengths(samples), theirs = cumulativeLengths(drawing)
        guard let total = ours.last, total > 0, let theirTotal = theirs.last, theirTotal > 0 else { return nil }
        return indices.map { index in
            let target = ours[index] / total * theirTotal
            // The segment of the drawing that reaches that length.
            let next = min(max(theirs.firstIndex { $0 >= target } ?? drawing.count - 1, 1), drawing.count - 1)
            let start = theirs[next - 1], length = theirs[next] - start
            let t = length > 0 ? (target - start) / length : 0
            let a = drawing[next - 1], b = drawing[next]
            return CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))
        }
    }

    /// The length along a polyline up to each of its points.
    private static func cumulativeLengths(_ polyline: [CGPoint]) -> [CGFloat] {
        var lengths: [CGFloat] = [0]
        for (a, b) in zip(polyline, polyline.dropFirst()) {
            lengths.append(lengths[lengths.count - 1] + hypot(b.x - a.x, b.y - a.y))
        }
        return lengths
    }

    /// The middle of each span: halfway along the curve between consecutive points, where
    /// a new point can be pulled out to bend the line there.
    static func midpoints(of points: [CGPoint], closed: Bool = false) -> [CGPoint] {
        guard points.count > 1 else { return [] }
        return (0..<spanCount(points, closed: closed)).map { i in
            let (p1, c1, c2, p2) = span(i, of: points, closed: closed)
            // The cubic Bézier at t = 1/2.
            return CGPoint(x: (p1.x + 3 * c1.x + 3 * c2.x + p2.x) / 8,
                           y: (p1.y + 3 * c1.y + 3 * c2.y + p2.y) / 8)
        }
    }

    /// How many spans: one between each pair of consecutive points, and on a closed curve
    /// (three points or more) one more from the last point back to the first.
    static func spanCount(_ points: [CGPoint], closed: Bool) -> Int {
        guard points.count > 1 else { return 0 }
        return closed && points.count > 2 ? points.count : points.count - 1
    }

    /// The span from `points[i]` to the next point as a cubic Bézier: start, two control
    /// points, end. (With only two points, a straight segment.) On a closed curve the
    /// neighbours wrap round, so the curve is smooth where it closes as well.
    private static func span(_ i: Int, of points: [CGPoint], closed: Bool) -> (CGPoint, CGPoint, CGPoint, CGPoint) {
        let n = points.count
        let wraps = closed && n > 2
        let at = { (j: Int) in wraps ? points[(j % n + n) % n] : points[min(max(j, 0), n - 1)] }
        let p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2)
        let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
        let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        return (p1, c1, c2, p2)
    }

    /// An arrowhead at the end of the polyline through `samples` (its last point), pointing
    /// the way the line runs into it: a wing, the tip, the other wing, to stroke as an open
    /// arrow. Its size follows the line width, as PDF readers draw a Line's /OpenArrow.
    /// Empty when the line has no length.
    static func arrowhead(atEndOf samples: [CGPoint], width: CGFloat) -> [CGPoint] {
        guard let tip = samples.last, samples.count > 1 else { return [] }
        let length = arrowLength(width: width)
        // The direction from a point an arrow's length back along the line, so on a curve
        // the head follows the bend rather than the last tiny segment.
        var base = tip, travelled: CGFloat = 0
        for point in samples.reversed().dropFirst() {
            travelled += hypot(point.x - base.x, point.y - base.y)
            base = point
            if travelled >= length { break }
        }
        let dx = tip.x - base.x, dy = tip.y - base.y
        let distance = hypot(dx, dy)
        guard distance > 0.001 else { return [] }
        let ux = dx / distance, uy = dy / distance
        let back = length, side = length * arrowSpread
        return [CGPoint(x: tip.x - back * ux - side * uy, y: tip.y - back * uy + side * ux),
                tip,
                CGPoint(x: tip.x - back * ux + side * uy, y: tip.y - back * uy - side * ux)]
    }

    /// How far an arrowhead reaches back along a line `width` wide: three times the width,
    /// as PDFKit draws a Line's /OpenArrow. Each wing spreads `arrowSpread` of that to the side.
    static func arrowLength(width: CGFloat) -> CGFloat { max(3 * width, 3) }
    static let arrowSpread: CGFloat = 0.5

    /// The strokes that draw a Line: the curve, then an arrowhead at each end that has one
    /// (an open Line only).
    static func strokes(through points: [CGPoint], closed: Bool, arrows: LineArrows, width: CGFloat) -> [[CGPoint]] {
        let curve = samples(through: points, closed: closed)
        var strokes = [curve]
        guard !closed || points.count < 3 else { return strokes }
        if arrows.atStart {
            let head = arrowhead(atEndOf: curve.reversed(), width: width)
            if !head.isEmpty { strokes.append(head) }
        }
        if arrows.atEnd {
            let head = arrowhead(atEndOf: curve, width: width)
            if !head.isEmpty { strokes.append(head) }
        }
        return strokes
    }

    /// Distance from `point` to the polyline through `samples`.
    static func distance(from point: CGPoint, toPolyline samples: [CGPoint]) -> CGFloat {
        guard var previous = samples.first else { return .infinity }
        var best = hypot(point.x - previous.x, point.y - previous.y)
        for next in samples.dropFirst() {
            let dx = next.x - previous.x, dy = next.y - previous.y
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0
                ? min(max(((point.x - previous.x) * dx + (point.y - previous.y) * dy) / lengthSquared, 0), 1)
                : 0
            best = min(best, hypot(point.x - (previous.x + t * dx), point.y - (previous.y + t * dy)))
            previous = next
        }
        return best
    }
}

extension PDFAnnotationKey {
    /// The points a Line is drawn through: x y pairs relative to the bounds' origin
    /// (like the ink path), so moving the annotation moves them too.
    static let splinePoints = PDFAnnotationKey(rawValue: "/PostillaSpline")
    /// Present (true) on a closed Line: the curve runs back to its first point.
    static let splineClosed = PDFAnnotationKey(rawValue: "/PostillaSplineClosed")
    /// Opacity, which PDFKit can't keep: see `PDFAnnotation.opacity`.
    static let postillaOpacity = PDFAnnotationKey(rawValue: "/PostillaOpacity")
    static let postillaFillOpacity = PDFAnnotationKey(rawValue: "/PostillaFillOpacity")
    /// An area drawn without an outline (PDFKit can't save a line width of 0).
    static let postillaNoOutline = PDFAnnotationKey(rawValue: "/PostillaNoOutline")
    /// A curved Line's arrowheads, as a Line's /LE: [/OpenArrow /None] and so on. They're
    /// drawn into its ink; this key lets the app redraw them when the curve changes.
    static let postillaLineEndings = PDFAnnotationKey(rawValue: "/PostillaLineEndings")
    /// A straight Line's two ends and their line endings (PDFKit's startPoint and so on
    /// are /L and /LE).
    static let lineEndings = PDFAnnotationKey(rawValue: "/LE")
    static let linePoints = PDFAnnotationKey(rawValue: "/L")
    static let inkList = PDFAnnotationKey(rawValue: "/InkList")
}

extension PDFAnnotation {
    // The app was called NoteIt, and files saved before the rename have its keys
    // (/NoteItSpline and so on). Its keys are read under either name and written under the
    // new one, which takes the old one's place. Only for the first releases after the
    // rename: then these read and write the keys directly.

    /// The value of one of the app's keys.
    func storedValue(_ key: PDFAnnotationKey) -> Any? {
        value(forAnnotationKey: key) ?? value(forAnnotationKey: key.noteItName)
    }

    /// Sets one of the app's keys, or removes it (nil).
    func setStored(_ value: Any?, _ key: PDFAnnotationKey) {
        if let value { setValue(value, forAnnotationKey: key) } else { removeValue(forAnnotationKey: key) }
        if self.value(forAnnotationKey: key.noteItName) != nil { removeValue(forAnnotationKey: key.noteItName) }
    }
}

extension PDFAnnotationKey {
    /// The key as NoteIt wrote it.
    fileprivate var noteItName: PDFAnnotationKey {
        PDFAnnotationKey(rawValue: "/NoteIt" + rawValue.dropFirst("/Postilla".count))
    }
}

extension PDFAnnotation {
    /// For a Line drawn with the Pen: the points it passes through, in page coordinates.
    /// A straight Line (two points) is a standard PDF Line annotation, and so is any line
    /// another app drew: its two ends. A curve is an Ink annotation with Postilla's points;
    /// if another app has changed the drawing since, they follow it (see
    /// `Spline.points(_:closed:following:)`), so editing in Postilla carries on from the
    /// shape as it is in the file rather than snapping back.
    var splinePoints: [CGPoint]? {
        if subtypeName == "Line" {
            let origin = bounds.origin
            return [CGPoint(x: origin.x + startPoint.x, y: origin.y + startPoint.y),
                    CGPoint(x: origin.x + endPoint.x, y: origin.y + endPoint.y)]
        }
        guard subtypeName == "Ink",
              let values = storedValue(.splinePoints) as? [Any] else { return nil }
        let numbers = values.compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } }
        guard numbers.count >= 4, numbers.count.isMultiple(of: 2) else { return nil }
        let points = stride(from: 0, to: numbers.count, by: 2).map {
            CGPoint(x: bounds.minX + numbers[$0], y: bounds.minY + numbers[$0 + 1])
        }
        guard let drawing = drawingPoints else { return points }
        return Spline.points(points, closed: splineIsClosed, following: drawing) ?? points
    }

    /// The points of an ink annotation's first stroke, in page coordinates (strokes are
    /// stored relative to the bounds' origin).
    private var drawingPoints: [CGPoint]? {
        guard let path = paths?.first else { return nil }
        var points: [CGPoint] = []
        path.cgPath.applyWithBlock { element in
            let e = element.pointee
            let count: Int
            switch e.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            default: count = 0
            }
            // The end point of each segment (curves' control points aren't on the stroke).
            if count > 0 { points.append(e.points[count - 1]) }
        }
        return points.map { CGPoint(x: bounds.minX + $0.x, y: bounds.minY + $0.y) }
    }

    var isSpline: Bool { splinePoints != nil }

    /// Whether a Line closes back on its first point.
    var splineIsClosed: Bool {
        subtypeName == "Ink" && ((storedValue(.splineClosed) as? NSNumber)?.boolValue ?? false)
    }

    /// A Line's arrowheads: a straight Line's line endings (any of PDF's, from another app,
    /// counts as one), a curve's from Postilla's key.
    var lineArrows: LineArrows {
        if subtypeName == "Line" {
            return LineArrows(start: startLineStyle != .none, end: endLineStyle != .none)
        }
        guard isSpline, !splineIsClosed,
              let names = storedValue(.postillaLineEndings) as? [Any], names.count == 2 else { return .none }
        let isArrow = { (name: Any) in
            let text = "\(name)"
            return !text.isEmpty && text != "None" && text != "/None"
        }
        return LineArrows(start: isArrow(names[0]), end: isArrow(names[1]))
    }
}
