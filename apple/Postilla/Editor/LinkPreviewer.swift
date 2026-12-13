import PDFKit
import CoreGraphics

/// What to show when hovering a link.
struct LinkPreviewContent {
    let id = UUID()
    /// A rendered crop of the target, or nil for web links.
    let image: CGImage?
    /// Display size of `image`, in points.
    let size: CGSize
    let caption: String
    /// Scale `image` was rendered at, relative to `size`.
    let renderScale: CGFloat
}

/// Works out where a link points and renders a preview of it.
///
/// The preview always shows the link's own target: a point on a page, or a page.
///
/// One refinement: many publishers' PDFs (Nature, Elsevier, …) link citations to the page
/// that holds the reference, with no position on it. When the target page is a numbered
/// list and the link text is a number ("12"), the preview zooms to that entry *on the
/// target page*. It never looks at other pages, so e.g. "Fig. 5" (targeting the figure's
/// page) is never mistaken for reference 5.
final class LinkPreviewer {
    private let document: PDFDocument
    // Per-page caches: extracting text and line boxes is slow.
    private var pieceCache: [ObjectIdentifier: [(text: String, bounds: CGRect)]] = [:]
    private var textAreaCache: [ObjectIdentifier: CGRect] = [:]

    /// Display zoom of previews relative to the page.
    private let displayScale: CGFloat = 1.4
    private let maxSize = CGSize(width: 640, height: 380)

    init(document: PDFDocument) {
        self.document = document
    }

    func content(for link: PDFAnnotation) -> LinkPreviewContent? {
        // Not the link's `action`: reading it is enough for a save to break the link (see
        // `LinkTargets`), and hovering over links isn't an edit.
        if let url = link.url {
            return LinkPreviewContent(image: nil, size: .zero, caption: url.absoluteString, renderScale: 1)
        }
        guard let destination = LinkTargets.destination(of: link, in: document),
              let page = destination.page, document.index(for: page) != NSNotFound else { return nil }

        let pageNumber = document.index(for: page) + 1
        let point = destination.point
        // Destinations may leave x and/or y unspecified (NaN or a huge sentinel); y is what matters.
        let hasPoint = point.y.isFinite && abs(point.y) < 1e6

        // Page-only target that is a numbered list: zoom to the entry the link's number names.
        if !hasPoint, let number = citationNumber(of: link),
           let rect = listEntry(number, on: page) {
            return render(page, region: rect, caption: "Reference \(number) · page \(pageNumber)")
        }

        if hasPoint {
            return render(page, region: region(around: point, on: page), caption: "Page \(pageNumber)")
        }

        // Nothing more specific: a small view of the whole page.
        let box = page.bounds(for: .cropBox)
        return render(page, region: box, caption: "Page \(pageNumber)", maxWidth: 300)
    }

    // MARK: - Regions

    /// A strip across the page's text area, starting just above the destination point.
    ///
    /// The width is the page's text area (its content between the left and right margins),
    /// not a guess at a column: the target may be an equation or figure spanning columns.
    private func region(around point: CGPoint, on page: PDFPage) -> CGRect {
        let box = page.bounds(for: .cropBox)
        let text = textArea(of: page)
        let height: CGFloat = 150
        let top = min(box.maxY, point.y + 8)
        return CGRect(x: text.minX, y: max(box.minY, top - height),
                      width: text.width, height: min(height, top - box.minY))
    }

    /// Horizontal extent of the page's text, with a little padding; the crop box if it has none.
    private func textArea(of page: PDFPage) -> CGRect {
        let box = page.bounds(for: .cropBox)
        let key = ObjectIdentifier(page)
        if let cached = textAreaCache[key] { return cached }
        let bounds = pieces(on: page).map(\.bounds)
        var area = box
        if let first = bounds.first {
            let union = bounds.dropFirst().reduce(first) { $0.union($1) }
            area = CGRect(x: union.minX - 8, y: box.minY, width: union.width + 16, height: box.height)
                .intersection(box)
        }
        textAreaCache[key] = area
        return area
    }

    /// The text of the link, if it's a plain citation number like "12" or "[12]".
    private func citationNumber(of link: PDFAnnotation) -> Int? {
        guard let page = link.page,
              let text = page.selection(for: link.bounds)?.string else { return nil }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "[](), \n\t"))
        guard (1...3).contains(trimmed.count), trimmed.allSatisfy(\.isNumber) else { return nil }
        return Int(trimmed)
    }

    /// The entry numbered `number` on `page`, if the page is a numbered list (such as references).
    ///
    /// Found from the entry itself, assuming neither a column count nor the PDF's text order
    /// (some PDFs store all the numbers of a list before all the entries' text):
    /// 1. the number ("12.") and the text right of it on the same line;
    /// 2. then line by line downwards, the text lying horizontally under the entry
    ///    (text in other columns doesn't line up with it, whatever the layout);
    /// 3. stopping at the next numbered entry or at a gap larger than a line (e.g. a footer).
    private func listEntry(_ number: Int, on page: PDFPage) -> CGRect? {
        let pieces = self.pieces(on: page)
        let numbered = pieces.compactMap { piece in entryNumber(piece.text).map { (number: $0, piece: piece) } }
        // A page with a few stray lines starting "2. " isn't a list.
        guard numbered.count >= 3,
              let start = numbered.first(where: { $0.number == number }) else { return nil }
        let numberBox = start.piece.bounds

        func overlapY(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxY, b.maxY) - max(a.minY, b.minY) }
        func overlapX(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxX, b.maxX) - max(a.minX, b.minX) }
        func sameRow(_ a: CGRect, _ b: CGRect) -> Bool { overlapY(a, b) > 0.5 * min(a.height, b.height) }
        func isEntryStart(_ piece: (text: String, bounds: CGRect)) -> Bool {
            abs(piece.bounds.minX - numberBox.minX) < 3 && Self.entryPattern.firstMatch(
                in: piece.text, range: NSRange(location: 0, length: (piece.text as NSString).length)) != nil
        }

        // 1. The first line: the number's piece, plus the nearest text to its right when
        //    the number stands alone (as when the PDF positions numbers separately).
        var entry = numberBox
        if isNumberOnly(start.piece.text) {
            guard let firstText = pieces
                .filter({ sameRow($0.bounds, numberBox) && $0.bounds.minX >= numberBox.maxX - 1 })
                .min(by: { $0.bounds.minX < $1.bounds.minX }) else { return nil }
            entry = entry.union(firstText.bounds)
        }
        var lastRow = entry
        let lineHeight = entry.height

        // 2–3. Following lines that sit under the entry.
        for _ in 0..<20 {
            let below = pieces.filter {
                $0.bounds.midY < lastRow.minY && overlapX($0.bounds, entry) > 0.5 * min($0.bounds.width, entry.width)
            }
            guard let top = below.max(by: { $0.bounds.maxY < $1.bounds.maxY }),
                  lastRow.minY - top.bounds.maxY < lineHeight else { break }
            let row = below.filter { sameRow($0.bounds, top.bounds) }
            if row.contains(where: isEntryStart) { break }
            let rowRect = row.dropFirst().reduce(row[0].bounds) { $0.union($1.bounds) }
            entry = entry.union(rowRect)
            lastRow = rowRect
        }
        return entry.insetBy(dx: -6, dy: -2.5).intersection(page.bounds(for: .cropBox))
    }

    /// Text pieces (lines, or parts of lines) with their boxes.
    private func pieces(on page: PDFPage) -> [(text: String, bounds: CGRect)] {
        let key = ObjectIdentifier(page)
        if let cached = pieceCache[key] { return cached }
        let pieces = (page.selection(for: page.bounds(for: .cropBox))?.selectionsByLine() ?? [])
            .map { (text: $0.string ?? "", bounds: $0.bounds(for: page)) }
            .filter { $0.bounds.width > 0.5 && $0.bounds.height > 0.5 }
        pieceCache[key] = pieces
        return pieces
    }

    /// A piece of text starting with "12." or "[12]" (not "12.5").
    private static let entryPattern = try! NSRegularExpression(pattern: #"^\s*\[?(\d{1,3})(?:\.|\])(?!\d)"#)

    private func isNumberOnly(_ text: String) -> Bool {
        let ns = text as NSString
        guard let match = Self.entryPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
        else { return false }
        return ns.substring(from: match.range.upperBound).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func entryNumber(_ text: String) -> Int? {
        let ns = text as NSString
        guard let match = Self.entryPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        return Int(ns.substring(with: match.range(at: 1)))
    }

    // MARK: - Rendering

    private func render(_ page: PDFPage, region: CGRect, caption: String, maxWidth: CGFloat? = nil) -> LinkPreviewContent? {
        guard region.width > 1, region.height > 1 else { return nil }

        var size = CGSize(width: region.width * displayScale, height: region.height * displayScale)
        let limit = CGSize(width: maxWidth ?? maxSize.width, height: maxSize.height)
        let fit = min(1, limit.width / size.width, limit.height / size.height)
        size = CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())

        let renderScale: CGFloat = 2 // retina
        guard let image = PageRenderer.image(
            of: page, region: region,
            pixelSize: CGSize(width: size.width * renderScale, height: size.height * renderScale)
        ) else { return nil }
        return LinkPreviewContent(image: image, size: size, caption: caption, renderScale: renderScale)
    }
}
