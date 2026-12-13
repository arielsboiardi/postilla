import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// A PDF file opened by the app.
///
/// `PDFDocument` is a reference type that we mutate in place (adding annotations),
/// so this is a `ReferenceFileDocument`. SwiftUI marks the document as edited
/// whenever an undo action is registered, and calls `snapshot` when saving.
final class PDFFileDocument: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    static var writableContentTypes: [UTType] { [.pdf] }

    let pdf: PDFDocument

    /// A new, blank single-page (A4) document.
    init() {
        let pdf = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 595, height: 842), for: .mediaBox)
        pdf.insert(page, at: 0)
        self.pdf = pdf
    }

    /// A new document showing `pdf` (pages taken from another one).
    init(pdf: PDFDocument) {
        self.pdf = pdf
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let pdf = PDFDocument(data: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.pdf = pdf
    }

    func snapshot(contentType: UTType) throws -> Data {
        guard let data = ReplaceLinks.standardData(of: pdf) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }
}
