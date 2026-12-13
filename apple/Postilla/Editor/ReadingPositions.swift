import Foundation
import PDFKit

/// Where each file was last being read, so it reopens there: the page and how far down
/// it, in points from its top. Kept in the defaults ("readingPositions") for the most
/// recently read files.
enum ReadingPositions {
    struct Position: Equatable {
        var page: Int
        var fromTop: CGFloat
    }

    static let key = "readingPositions"
    static let limit = 200

    static func position(for url: URL) -> Position? {
        guard let entry = all()[path(url)],
              let page = entry["page"] as? Int else { return nil }
        return Position(page: page, fromTop: CGFloat(entry["y"] as? Double ?? 0))
    }

    static func set(_ position: Position, for url: URL) {
        var entries = all()
        let fromTop = max(0, position.fromTop.rounded())
        let key = path(url)
        if let old = entries[key], old["page"] as? Int == position.page, old["y"] as? Double == Double(fromTop) {
            return
        }
        entries[key] = ["page": position.page, "y": Double(fromTop), "at": Date().timeIntervalSince1970]
        // Only the most recently read files are kept.
        if entries.count > limit {
            let oldest = entries.sorted { ($0.value["at"] as? Double ?? 0) < ($1.value["at"] as? Double ?? 0) }
            for (path, _) in oldest.prefix(entries.count - limit) { entries[path] = nil }
        }
        UserDefaults.standard.set(entries, forKey: Self.key)
    }

    private static func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    private static func all() -> [String: [String: Any]] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
    }
}

extension AnnotatingPDFView {
    /// The point being read: the one just below the floating bar, in the middle.
    private var readingPoint: CGPoint {
        #if os(macOS)
        let top = topContentInset + gapBelowBar
        return CGPoint(x: bounds.midX, y: isFlipped ? top : bounds.height - top)
        #else
        return CGPoint(x: bounds.midX, y: safeAreaInsets.top + 8)
        #endif
    }

    /// The page at the top of the view and how far down it (points from its top).
    var readingPosition: ReadingPositions.Position? {
        guard let document, let page = page(for: readingPoint, nearest: true) else { return nil }
        let point = convert(readingPoint, to: page)
        let box = page.bounds(for: displayBox)
        return ReadingPositions.Position(page: document.index(for: page), fromTop: max(0, box.maxY - point.y))
    }

    /// Scrolls so that `position` is just below the bar.
    func show(_ position: ReadingPositions.Position) {
        guard let document, document.pageCount > 0,
              let page = document.page(at: min(max(0, position.page), document.pageCount - 1)) else { return }
        let box = page.bounds(for: displayBox)
        go(to: PDFDestination(page: page, at: CGPoint(x: box.minX, y: box.maxY - position.fromTop)))
    }
}
