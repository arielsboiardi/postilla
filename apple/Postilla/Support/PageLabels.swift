import PDFKit

/// The numbers a document gives its own pages (its /PageLabels): "i, ii, iii" for a
/// preface, "A-1" for an appendix, or plain "1, 2, 3" when it says nothing.
///
/// The labels are a table of the whole document's (from place 3 on, count 1, 2, 3...), not
/// something each page carries: a page moved would take the number of the place it lands
/// in. So moving, inserting or deleting pages takes the table out of the file, in the same
/// undo step (`Document.pageLabels`), and the pages are numbered by place; the editor
/// reads what the file says (`EditorState.refreshPageLabels`).
extension PDFDocument {
    private final class Numbering {
        let labels: [String]
        init(_ labels: [String]) { self.labels = labels }
    }
    private static var numberingKey: UInt8 = 0

    /// Sets what the pages are called, as they are now ("" where nothing says): nil numbers
    /// them by place. Until set, they're called as PDFKit reads them.
    func setPageLabels(_ labels: [String]?) {
        objc_setAssociatedObject(self, &Self.numberingKey, Numbering(labels ?? []), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// What the document calls the page at `index`: its label, or its place counted from 1.
    func pageLabel(at index: Int) -> String {
        let label: String?
        if let numbering = objc_getAssociatedObject(self, &Self.numberingKey) as? Numbering {
            label = numbering.labels.indices.contains(index) ? numbering.labels[index] : nil
        } else {
            label = page(at: index)?.label
        }
        guard let label, !label.isEmpty else { return "\(index + 1)" }
        return label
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
