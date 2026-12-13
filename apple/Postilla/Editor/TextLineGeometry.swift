import PDFKit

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
enum TextLineGeometry {
    static func lineRects(for selection: PDFSelection, on page: PDFPage) -> [CGRect] {
        let pieces = selection.selectionsByLine()
            .filter { $0.pages.contains(page) }
            .map { (piece: $0, box: $0.bounds(for: page)) }
            .filter { $0.box.width > 0.5 && !$0.box.minX.isNaN && !$0.box.minY.isNaN }
        let typical = typicalHeight(of: pieces.map(\.box.height))

        var sized: [CGRect] = []
        var flat: [CGRect] = []
        for (piece, box) in pieces {
            let letters = Letters(of: piece, on: page, within: box)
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
        /// The bottom edge most letters share (a few super- or subscripts don't move it).
        var usualBottom: CGFloat?

        init(of piece: PDFSelection, on page: PDFPage, within box: CGRect) {
            var indices: [Int] = []
            for i in 0..<piece.numberOfTextRanges(on: page) {
                let range = piece.range(at: i, on: page)
                guard range.location != NSNotFound, range.length > 0 else { continue }
                indices.append(contentsOf: range.location..<(range.location + range.length))
            }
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
            let bottoms = stride(from: 0, to: indices.count, by: step)
                .compactMap { letter(indices[$0])?.minY }
                .sorted()
            if !bottoms.isEmpty { usualBottom = bottoms[bottoms.count / 2] }
        }
    }
}
