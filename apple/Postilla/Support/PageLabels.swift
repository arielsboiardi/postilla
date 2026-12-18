import PDFKit

/// The numbers a document gives its own pages (its /PageLabels): "i, ii, iii" for a
/// preface, "A-1" for an appendix, or plain "1, 2, 3" when it says nothing.
///
/// The labels are a table of the whole document's (from place 3 on, count 1, 2, 3...), not
/// something each page carries: a page moved takes the number of the place it lands in.
/// So once pages are moved, inserted or deleted, they are numbered by their place, as the
/// file will be: PDFKit leaves the table out when it saves pages changed so, even if the
/// change was undone. Until the document is opened again.
extension PDFDocument {
    private final class PageOrder {
        var opened: [ObjectIdentifier] = []
        var changed = false
    }
    private static var pageOrderKey: UInt8 = 0

    private var pageOrder: PageOrder {
        if let order = objc_getAssociatedObject(self, &Self.pageOrderKey) as? PageOrder { return order }
        let order = PageOrder()
        objc_setAssociatedObject(self, &Self.pageOrderKey, order, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return order
    }

    private var currentPageOrder: [ObjectIdentifier] {
        (0..<pageCount).compactMap { page(at: $0).map(ObjectIdentifier.init) }
    }

    /// Notes the order the pages are in as the one they were opened in.
    func notePagesAsOpened() {
        pageOrder.opened = currentPageOrder
        pageOrder.changed = false
    }

    /// After a change to the pages: whether they were moved, inserted or deleted (not only
    /// turned). For good: undoing it doesn't bring the numbers back (see above).
    func notePagesChanged() {
        if !pageOrder.changed { pageOrder.changed = currentPageOrder != pageOrder.opened }
    }

    /// Whether the pages are numbered by their place, the document's own numbers no longer
    /// fitting them.
    var numbersPagesByPlace: Bool { pageOrder.changed }

    /// What the document calls the page at `index`: its label, or its place counted from 1.
    func pageLabel(at index: Int) -> String {
        if !numbersPagesByPlace, let label = page(at: index)?.label, !label.isEmpty { return label }
        return "\(index + 1)"
    }

    /// Whether the page is numbered otherwise than its place: "iii" for the third page.
    func hasOwnLabel(at index: Int) -> Bool { pageLabel(at: index) != "\(index + 1)" }

    /// "Page iii (3 of 40)", or "Page 3 of 40" where the label is the place.
    func pageDescription(at index: Int) -> String {
        hasOwnLabel(at: index) ? "Page \(pageLabel(at: index)) (\(index + 1) of \(pageCount))"
                               : "Page \(index + 1) of \(pageCount)"
    }

    /// The page someone typed: a label first, as printed on the page ("iv", "A-2", or "1"
    /// for the page numbered 1 after a roman preface), case aside; else a place from 1.
    func pageIndex(typed text: String) -> Int? {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return nil }
        for index in 0..<pageCount where pageLabel(at: index).caseInsensitiveCompare(typed) == .orderedSame {
            return index
        }
        if let number = Int(typed), (1...pageCount).contains(number) { return number - 1 }
        return nil
    }
}
