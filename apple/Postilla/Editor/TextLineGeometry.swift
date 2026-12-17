import PDFKit

/// Which way a line of text runs across the page (page space: y up).
///
/// Text turned a quarter runs up or down: an axis label in a chart, or every line of a page
/// shown rotated. Text at another angle counts as the nearest of these, and upside-down or
/// right-to-left text as `right` (a mark covers the same box).
enum TextDirection {
    case right, up, down

    /// `rect` turned so that its text runs right, with the top of the letters up.
    func upright(_ r: CGRect) -> CGRect {
        switch self {
        case .right: r
        case .up: CGRect(x: r.minY, y: -r.maxX, width: r.height, height: r.width)
        case .down: CGRect(x: -r.maxY, y: r.minX, width: r.height, height: r.width)
        }
    }

    /// Undoes `upright`.
    func onPage(_ p: CGPoint) -> CGPoint {
        switch self {
        case .right: p
        case .up: CGPoint(x: -p.y, y: p.x)
        case .down: CGPoint(x: p.y, y: -p.x)
        }
    }

    func onPage(_ r: CGRect) -> CGRect {
        let a = onPage(CGPoint(x: r.minX, y: r.minY)), b = onPage(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// `onPage` as a transform, to draw a line of text's mark as if it were horizontal.
    var transform: CGAffineTransform {
        switch self {
        case .right: .identity
        case .up: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case .down: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        }
    }
}

/// A line of text to mark: its box on the page and which way it runs.
struct TextLine: Equatable {
    var rect: CGRect
    var direction: TextDirection = .right

    /// The box turned so that the text runs right.
    var upright: CGRect { direction.upright(rect) }

    /// The middles of the line's first and last edges, just inside them.
    var start: CGPoint { direction.onPage(CGPoint(x: upright.minX + 0.5, y: upright.midY)) }
    var end: CGPoint { direction.onPage(CGPoint(x: upright.maxX - 0.5, y: upright.midY)) }

    /// The part of the line sure to hit only its own text: its box can reach into the
    /// lines beside it.
    var core: CGRect { direction.onPage(upright.insetBy(dx: 0.5, dy: upright.height * 0.3)) }

    /// `change` made to the upright boxes of the lines running each way.
    static func mapUpright(_ lines: [TextLine], _ change: ([CGRect]) -> [CGRect]) -> [TextLine] {
        var directions: [TextDirection] = []
        for line in lines where !directions.contains(line.direction) { directions.append(line.direction) }
        return directions.flatMap { direction in
            change(lines.filter { $0.direction == direction }.map(\.upright))
                .map { TextLine(rect: direction.onPage($0), direction: direction) }
        }
    }
}

/// Where the lines of a text selection are, for highlights, underlines and selection bands.
///
/// Positions come from PDFKit's line pieces (`selectionsByLine`): they're where PDFKit
/// draws and hit-tests the selection, and they're reliable even in PDFs whose
/// character-level data is off (indices shifted, glyphs reported on the wrong line). So
/// character data is only ever a hint, used when it agrees with the piece it belongs to.
///
/// The pieces' *sizes* need work:
/// - Heights vary line to line (a superscript raises the top, a subscript lowers the
///   bottom, some fonts report taller boxes). Every piece gets the selection's typical
///   line height, anchored at its bottom edge, or at its top when a subscript has pushed
///   the bottom down. Lines clearly set in another size (a heading) keep their own.
/// - Widths include an indent or trailing spaces, so marks ran where there's no text.
///   Each piece is trimmed to its first and last letters.
/// - Some fonts report pieces with no height: they still count for the width of the line
///   they sit on, so marks don't stop a few letters short.
/// - Pieces of the same line are joined, as in `AnnotationFactory.mergeLineRects`.
///
/// All of it is worked out with the text turned to run right (see `TextDirection`).
enum TextLineGeometry {
    private typealias Piece = (box: CGRect, letters: Letters)

    /// `assumed` is the way the text runs when there are too few letters to tell.
    static func lines(for selection: PDFSelection, on page: PDFPage,
                      assuming assumed: TextDirection? = nil) -> [TextLine] {
        let pieces: [Piece] = selection.selectionsByLine()
            .filter { $0.pages.contains(page) }
            .map { (piece: $0, box: $0.bounds(for: page)) }
            .filter { max($0.box.width, $0.box.height) > 0.5 && !$0.box.minX.isNaN && !$0.box.minY.isNaN }
            .map { ($0.box, Letters(of: $0.piece, on: page, within: $0.box)) }

        // A piece of a letter or two doesn't tell which way it runs: it goes with the
        // piece before it, or else the first that tells.
        let sure = pieces.map { $0.letters.count >= 3 ? direction(of: $0) : nil }
        var current = sure.lazy.compactMap { $0 }.first ?? assumed
        var groups: [(direction: TextDirection, pieces: [Piece])] = []
        for (piece, known) in zip(pieces, sure) {
            current = known ?? current
            let direction = current ?? direction(of: piece)
            let upright = (direction.upright(piece.box), piece.letters.upright(direction))
            if let index = groups.firstIndex(where: { $0.direction == direction }) {
                groups[index].pieces.append(upright)
            } else {
                groups.append((direction, [upright]))
            }
        }
        return groups.flatMap { group in
            uprightLines(of: group.pieces).map {
                TextLine(rect: group.direction.onPage($0), direction: group.direction)
            }
        }
    }

    /// Up or down when the piece is taller than wide and its letters follow each other that way.
    private static func direction(of piece: Piece) -> TextDirection {
        guard piece.box.height > piece.box.width, let first = piece.letters.first, let last = piece.letters.last
        else { return .right }
        let dx = last.midX - first.midX, dy = last.midY - first.midY
        guard abs(dy) > abs(dx) else { return .right }
        return dy > 0 ? .up : .down
    }

    private static func uprightLines(of all: [Piece]) -> [CGRect] {
        let pieces = all.filter { $0.box.width > 0.5 }
        let typical = typicalHeight(of: pieces.map(\.box.height))

        var sized: [CGRect] = []
        var flat: [CGRect] = []
        for (box, letters) in pieces {
            let trimmed = trim(box, to: letters)
            if box.height <= 0.5 {
                flat.append(trimmed)
            } else {
                sized.append(evenHeight(trimmed, letters: letters, typical: typical))
            }
        }

        var lines = AnnotationFactory.mergeLineRects(sized)

        // Pieces without height widen the line they sit on (or become one of their own).
        for piece in flat {
            if let index = lines.firstIndex(where: { piece.minY >= $0.minY - 2 && piece.minY <= $0.maxY + 2 }) {
                lines[index] = lines[index].union(CGRect(x: piece.minX, y: lines[index].minY,
                                                         width: piece.width, height: lines[index].height))
            } else if let typical {
                lines.append(CGRect(x: piece.minX, y: piece.minY - 0.2 * typical, width: piece.width, height: typical))
            }
        }
        return lines
    }

    /// The selection's usual line height: the median of its pieces' heights.
    private static func typicalHeight(of heights: [CGFloat]) -> CGFloat? {
        let sorted = heights.filter { $0 > 0.5 }.sorted()
        guard !sorted.isEmpty else { return nil }
        return sorted[sorted.count / 2]
    }

    /// `box` with the typical height, unless it's clearly another size of text.
    private static func evenHeight(_ box: CGRect, letters: Letters, typical: CGFloat?) -> CGRect {
        guard let typical else { return box }
        // Much taller than usual: one odd glyph (a symbol, a decorative font) swelled it.
        // Shrink it to where most of its letters sit, if known; else keep it.
        if box.height > 1.6 * typical {
            guard let bottom = letters.usualBottom else { return box }
            return CGRect(x: box.minX, y: bottom, width: box.width, height: typical)
        }
        // Clearly another size (a heading or a footnote in the selection): its own height.
        if box.height < 0.75 * typical || box.height > 1.25 * typical { return box }
        // Most letters sitting well above the box's bottom means a subscript pushed the
        // bottom down: keep the top. Otherwise (normal, or a superscript raised the top)
        // keep the bottom.
        if let bottom = letters.usualBottom, bottom - box.minY > 0.12 * box.height {
            return CGRect(x: box.minX, y: box.maxY - typical, width: box.width, height: typical)
        }
        return CGRect(x: box.minX, y: box.minY, width: box.width, height: typical)
    }

    /// `box` narrowed to its first and last letters (no indent or trailing spaces).
    private static func trim(_ box: CGRect, to letters: Letters) -> CGRect {
        guard let first = letters.first, let last = letters.last else { return box }
        let minX = max(box.minX, first.minX), maxX = min(box.maxX, last.maxX)
        guard maxX - minX > 0.5 else { return box }
        return CGRect(x: minX, y: box.minY, width: maxX - minX, height: box.height)
    }

    /// Where a piece's letters are, measured with one-letter PDFKit selections (the same
    /// numbering and positions as the piece itself; `PDFPage.characterBounds` can be
    /// letters off). Only the ends are measured, plus a sample for the usual bottom edge,
    /// as this runs on every mouse move while selecting.
    private struct Letters {
        /// The first and last non-space letters' boxes.
        var first: CGRect?
        var last: CGRect?
        /// A sample of the letters' boxes.
        var sample: [CGRect] = []
        /// How many characters the piece has (spaces too).
        var count = 0
        /// The bottom edge most letters share (a few super- or subscripts don't move it).
        var usualBottom: CGFloat? {
            let bottoms = sample.map(\.minY).sorted()
            return bottoms.isEmpty ? nil : bottoms[bottoms.count / 2]
        }

        /// The same letters turned to run right.
        func upright(_ direction: TextDirection) -> Letters {
            var turned = self
            turned.first = first.map(direction.upright)
            turned.last = last.map(direction.upright)
            turned.sample = sample.map(direction.upright)
            return turned
        }

        init(of piece: PDFSelection, on page: PDFPage, within box: CGRect) {
            var indices: [Int] = []
            for i in 0..<piece.numberOfTextRanges(on: page) {
                let range = piece.range(at: i, on: page)
                guard range.location != NSNotFound, range.length > 0 else { continue }
                indices.append(contentsOf: range.location..<(range.location + range.length))
            }
            count = indices.count
            guard !indices.isEmpty else { return }
            let area = box.insetBy(dx: -1, dy: -1)

            /// A letter's box, if it's a visible character inside the piece.
            func letter(_ index: Int) -> CGRect? {
                guard let one = page.selection(for: NSRange(location: index, length: 1)),
                      let text = one.string,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let b = one.bounds(for: page)
                guard b.width > 0, b.height > 0, area.contains(CGPoint(x: b.midX, y: b.midY)) else { return nil }
                return b
            }

            let ends = 12 // indents and trailing spaces are a few characters at most
            first = indices.prefix(ends).lazy.compactMap(letter).first
            last = indices.suffix(ends).reversed().lazy.compactMap(letter).first

            let step = max(1, indices.count / 16)
            sample = stride(from: 0, to: indices.count, by: step).compactMap { letter(indices[$0]) }
        }
    }
}
