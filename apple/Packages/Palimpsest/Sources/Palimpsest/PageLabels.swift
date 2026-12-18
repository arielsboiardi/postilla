// SPDX-License-Identifier: GPL-3.0-or-later
//
// Page labels (ISO 32000-2, 12.4.2): the numbers a document gives its own pages.

import Foundation

extension Document {
    /// What the document calls each page, by its /PageLabels: "i", "ii", "A-1"..., or ""
    /// for a page the numbering says nothing of. nil when the document has no numbering.
    ///
    /// The numbering is a table by place (from page 3 on, count 1, 2, 3...), not something
    /// each page carries: so every change to the page tree's order drops it
    /// (`rebuildPageTree`), the pages then being numbered by place in every reader.
    public func pageLabels() throws -> [String]? {
        guard let tree = value("PageLabels", in: try catalog)?.dictionaryValue else { return nil }
        var ranges: [(start: Int, label: PDFDictionary)] = []
        var seen = Set<Int>()
        func collect(_ node: PDFDictionary, depth: Int) {
            guard depth < 32 else { return }
            if let nums = value("Nums", in: node)?.arrayValue {
                var i = 0
                while i + 1 < nums.count {
                    if case .integer(let start) = resolve(nums[i]), let label = resolve(nums[i + 1]).dictionaryValue {
                        ranges.append((start, label))
                    }
                    i += 2
                }
            }
            for kid in value("Kids", in: node)?.arrayValue ?? [] {
                if let id = kid.referenceValue, !seen.insert(id.number).inserted { continue }
                if let k = resolve(kid).dictionaryValue { collect(k, depth: depth + 1) }
            }
        }
        collect(tree, depth: 0)
        ranges.sort { $0.start < $1.start }
        let count = try pageCount
        var labels = [String](repeating: "", count: count)
        for (n, range) in ranges.enumerated() where range.start >= 0 && range.start < count {
            let end = n + 1 < ranges.count ? min(ranges[n + 1].start, count) : count
            guard end > range.start else { continue }
            let prefix = value("P", in: range.label)?.textValue ?? ""
            let style = value("S", in: range.label)?.nameValue?.string
            var first = 1
            if case .integer(let st)? = value("St", in: range.label), st >= 1 { first = st }
            for page in range.start..<end {
                labels[page] = prefix + Self.pageNumber(first + page - range.start, style: style)
            }
        }
        return labels
    }

    /// A page's number in a numbering style (12.4.2, table 161): none without one.
    static func pageNumber(_ number: Int, style: String?) -> String {
        switch style {
        case "D": return String(number)
        case "R": return roman(number)
        case "r": return roman(number).lowercased()
        case "A": return letters(number)
        case "a": return letters(number).lowercased()
        default: return ""
        }
    }

    private static func roman(_ number: Int) -> String {
        guard number > 0 else { return String(number) }
        let numerals: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                         (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var rest = number, text = ""
        for (value, numeral) in numerals {
            while rest >= value { text += numeral; rest -= value }
        }
        return text
    }

    /// A to Z, then AA to ZZ, AAA to ZZZ...
    private static func letters(_ number: Int) -> String {
        guard number > 0 else { return String(number) }
        let letter = Character(UnicodeScalar(UInt8(65 + (number - 1) % 26)))
        return String(repeating: letter, count: (number - 1) / 26 + 1)
    }

    /// Takes the numbering (/PageLabels) out of the catalog: done by every change to the
    /// pages' order (see `pageLabels`), and recorded with it, so undoing it brings the
    /// numbering back.
    func dropPageLabels() throws {
        guard let id = catalogID, var catalog = object(id).dictionaryValue, catalog["PageLabels"] != nil else { return }
        catalog["PageLabels"] = nil
        set(id, to: .dictionary(catalog))
    }
}
