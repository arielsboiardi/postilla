import PDFKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// File ▸ Print: the pages as they are on screen, annotations included unless the user
/// leaves them out, in their own colours (not the reading page colours). The system's
/// print dialog also saves a flattened PDF: "Save as PDF" on the Mac, "Save to Files" on
/// iPhone and iPad.
enum Printing {
    #if os(macOS)
    /// The print panel has an "Annotations" checkbox, as Preview's "Show Markup".
    static func print(_ document: PDFDocument, title: String, in window: NSWindow?) {
        // A copy, so leaving annotations out never touches the document.
        // Saved as a file would be, so Replace marks stay paired ("Notes in margin").
        guard let data = ReplaceLinks.standardData(of: document), let copy = PDFDocument(data: data) else { return }
        ReplaceLinks.linkPairs(in: copy)
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        guard let operation = copy.printOperation(for: info, scalingMode: .pageScaleDownToFit,
                                                   autoRotate: true) else { return }
        operation.jobTitle = title
        let options = AnnotationsOption(document: copy)
        operation.printPanel.options.insert([.showsPreview, .showsPaperSize, .showsOrientation, .showsScaling])
        operation.printPanel.addAccessoryController(options)
        if let window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }
    #else
    /// `notesInMargin` prints the proof Export Annotations makes (`AnnotationExport`).
    static func print(_ document: PDFDocument, title: String, annotations: Bool = true, notesInMargin: Bool = false) {
        let data = notesInMargin ? AnnotationExport.marginPDF(for: document, title: title)
            : flattened(document, annotations: annotations)
        guard let data else { return }
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = title
        info.outputType = .general
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = data
        controller.present(animated: true)
    }
    #endif

    /// A copy of the document with its annotations drawn into the pages (or, with
    /// `annotations: false`, left out), which have none.
    static func flattened(_ document: PDFDocument, annotations: Bool = true) -> Data? {
        #if os(macOS)
        // Burnt in, form fields aren't drawn through `PDFAnnotation.draw(with:in:)`, where
        // `StickyNoteDrawing` draws them as paper: drawn as paper here, then.
        var data: Data?
        PageAppearanceFilters.paper.performAsCurrentDrawingAppearance {
            data = burntIn(document, annotations: annotations)
        }
        return data
        #else
        return burntIn(document, annotations: annotations)
        #endif
    }

    private static func burntIn(_ document: PDFDocument, annotations: Bool) -> Data? {
        if annotations {
            return document.dataRepresentation(options: [PDFDocumentWriteOption.burnInAnnotationsOption: true])
        }
        guard let data = document.dataRepresentation(), let copy = PDFDocument(data: data) else { return nil }
        _ = removeAnnotations(from: copy)
        return copy.dataRepresentation(options: [PDFDocumentWriteOption.burnInAnnotationsOption: true])
    }

    /// Takes the user's annotations (not links or form fields) off every page, and says
    /// what was taken from where. Burning in draws even an annotation set not to print.
    static func removeAnnotations(from document: PDFDocument) -> [(PDFPage, PDFAnnotation)] {
        var removed: [(PDFPage, PDFAnnotation)] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations
            where annotation.isUserAnnotation || annotation.subtypeName == "Popup" {
                removed.append((page, annotation))
                page.removeAnnotation(annotation)
            }
        }
        return removed
    }

    /// Turns a document's pages into the proof Export Annotations makes (each page on a
    /// wider one, its annotations written out in the margin) and back. For the print
    /// panel's "Notes in margin", which changes the copy being printed.
    final class MarginPages {
        let document: PDFDocument
        /// The document's own pages, while the proof's stand in for them.
        private var originals: [PDFPage]?
        /// The proof, kept while its pages are in `document`.
        private var proof: PDFDocument?

        init(document: PDFDocument) { self.document = document }

        /// Puts the proof's pages in (`on`) or the document's own back; says whether the
        /// proof's are in.
        @discardableResult
        func apply(_ on: Bool) -> Bool {
            if let originals {
                replacePages(with: originals)
                self.originals = nil
                proof = nil
            }
            guard on, let data = AnnotationExport.marginPDF(for: document), let proof = PDFDocument(data: data)
            else { return false }
            let own = (0..<document.pageCount).compactMap { document.page(at: $0) }
            replacePages(with: (0..<proof.pageCount).compactMap { proof.page(at: $0)?.copy() as? PDFPage })
            originals = own
            self.proof = proof
            return true
        }

        private func replacePages(with pages: [PDFPage]) {
            while document.pageCount > 0 { document.removePage(at: 0) }
            for (index, page) in pages.enumerated() { document.insert(page, at: index) }
        }
    }
}

#if os(macOS)
/// The "Annotations" checkboxes in the print panel. "Print annotations" unticked, the copy
/// being printed loses its annotations; ticked again, they're put back. "Notes in margin"
/// prints the proof Export Annotations makes instead of the pages.
private final class AnnotationsOption: NSViewController, NSPrintPanelAccessorizing {
    static let key = "printsAnnotations"
    static let marginKey = "printsNotesInMargin"

    private let document: PDFDocument
    private let margin: Printing.MarginPages
    /// What was removed, per page, to put back.
    private var removed: [(PDFPage, PDFAnnotation)] = []
    private var marginCheckbox: NSButton?

    @objc dynamic var printsAnnotations: Bool {
        didSet {
            UserDefaults.standard.set(printsAnnotations, forKey: Self.key)
            apply()
        }
    }

    @objc dynamic var printsNotesInMargin: Bool {
        didSet {
            UserDefaults.standard.set(printsNotesInMargin, forKey: Self.marginKey)
            apply()
        }
    }

    init(document: PDFDocument) {
        self.document = document
        margin = Printing.MarginPages(document: document)
        printsAnnotations = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
        printsNotesInMargin = UserDefaults.standard.bool(forKey: Self.marginKey)
        super.init(nibName: nil, bundle: nil)
        title = "Annotations"
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let checkbox = NSButton(checkboxWithTitle: "Print annotations", target: self, action: #selector(toggled(_:)))
        checkbox.state = printsAnnotations ? .on : .off
        let marginCheckbox = NSButton(checkboxWithTitle: "Notes in margin", target: self, action: #selector(toggledMargin(_:)))
        marginCheckbox.state = printsNotesInMargin ? .on : .off
        marginCheckbox.isEnabled = printsAnnotations
        marginCheckbox.toolTip = "Each page on a wider page, with its annotations and edits written out beside it"
        self.marginCheckbox = marginCheckbox
        let stack = NSStackView(views: [checkbox, marginCheckbox])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 20, bottom: 8, right: 20)
        stack.alignment = .leading
        view = stack
    }

    @objc private func toggled(_ sender: NSButton) {
        printsAnnotations = sender.state == .on
        marginCheckbox?.isEnabled = printsAnnotations
    }

    @objc private func toggledMargin(_ sender: NSButton) {
        printsNotesInMargin = sender.state == .on
    }

    private func apply() {
        // The document's own pages first: annotations come off and go back on those.
        margin.apply(false)
        if printsAnnotations {
            for (page, annotation) in removed { page.addAnnotation(annotation) }
            removed = []
        } else if removed.isEmpty {
            removed = Printing.removeAnnotations(from: document)
        }
        margin.apply(printsAnnotations && printsNotesInMargin)
    }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        let state = !printsAnnotations ? "Not printed" : printsNotesInMargin ? "Printed, notes in margin" : "Printed"
        return [[.itemName: "Annotations", .itemDescription: state]]
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> {
        [#keyPath(printsAnnotations), #keyPath(printsNotesInMargin)]
    }
}
#endif
