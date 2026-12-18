// SPDX-License-Identifier: GPL-3.0-or-later

import PDFKit

extension PDFDocument {
    /// Makes the document list exactly `pages`, in this order: its own pages rearranged or
    /// taken out, others put in.
    ///
    /// By removing and inserting: `exchangePage(at:withPageAt:)` raises an exception in a
    /// document a page was inserted into (macOS 27.2: "object cannot be nil").
    public func setPages(_ pages: [PDFPage]) {
        guard !pages.isEmpty else { return }
        let wanted = Set(pages.map(ObjectIdentifier.init))
        for index in (0..<pageCount).reversed() where pageCount > 1 {
            if let page = page(at: index), !wanted.contains(ObjectIdentifier(page)) { removePage(at: index) }
        }
        var present = Set((0..<pageCount).compactMap { page(at: $0) }.map(ObjectIdentifier.init))
        for (position, wanted) in pages.enumerated() where page(at: position) !== wanted {
            if present.insert(ObjectIdentifier(wanted)).inserted == false { removePage(at: index(for: wanted)) }
            insertPage(wanted, at: position)
        }
        while pageCount > pages.count { removePage(at: pageCount - 1) }
    }
}
