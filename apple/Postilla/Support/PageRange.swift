import Foundation

/// Page ranges as people type them: "1–3, 7, 10-12". Numbers are 1-based; the result
/// is 0-based indices in the order written, without repeats.
enum PageRange {
    /// nil when the text isn't a list of ranges within 1…`count`.
    static func parse(_ text: String, pageCount count: Int) -> [Int]? {
        var result: [Int] = []
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        for part in parts {
            let ends = part.split(whereSeparator: { "-–—".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(ends.count), let first = Int(ends[0]),
                  let last = ends.count == 2 ? Int(ends[1]) : first,
                  (1...count).contains(first), (1...count).contains(last) else { return nil }
            // A range ending with "-" alone ("5-") is not accepted: ends.count would be 1
            // only for a plain number, so require the dash to have something after it.
            if ends.count == 1, part.contains(where: { "-–—".contains($0) }) { return nil }
            let pages = first <= last ? Array(first...last) : Array((last...first).reversed())
            for page in pages where !result.contains(page - 1) { result.append(page - 1) }
        }
        return result
    }
}
