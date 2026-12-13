import SwiftUI
import PDFKit

/// File and PDF properties of a document (File → Document Info on the Mac).
struct DocumentInfoView: View {
    @ObservedObject var editor: EditorState
    /// The file, when known (Mac tabs); iOS documents only have their contents.
    var fileURL: URL?

    var body: some View {
        let _ = editor.revision // pages and annotations change
        let document = editor.document
        let attributes = document.documentAttributes ?? [:]
        Form {
            if let fileURL {
                Section("File") {
                    row("Name", fileURL.lastPathComponent)
                    row("Folder", (fileURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    row("Size", fileSize(fileURL))
                    row("Modified", fileDate(fileURL))
                }
            }
            Section("Document") {
                row("Title", attributes[PDFDocumentAttribute.titleAttribute] as? String)
                row("Author", attributes[PDFDocumentAttribute.authorAttribute] as? String)
                row("Subject", attributes[PDFDocumentAttribute.subjectAttribute] as? String)
                row("Keywords", keywords(attributes[PDFDocumentAttribute.keywordsAttribute]))
                row("Created", (attributes[PDFDocumentAttribute.creationDateAttribute] as? Date)?.formatted(date: .abbreviated, time: .shortened))
                row("Created with", attributes[PDFDocumentAttribute.creatorAttribute] as? String)
                row("PDF producer", attributes[PDFDocumentAttribute.producerAttribute] as? String)
            }
            Section("Contents") {
                row("Pages", "\(document.pageCount)")
                row("Page size", pageSize(document.page(at: 0)))
                row("Annotations", "\(editor.annotationCount)")
                row("PDF version", "\(document.majorVersion).\(document.minorVersion)")
                row("Encrypted", document.isEncrypted ? "Yes" : "No")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label) {
                Text(value)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private func keywords(_ value: Any?) -> String? {
        if let list = value as? [String] { return list.joined(separator: ", ") }
        return value as? String
    }

    private func fileSize(_ url: URL) -> String? {
        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func fileDate(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
            .formatted(date: .abbreviated, time: .shortened)
    }

    /// e.g. "A4 · 210 × 297 mm"
    private func pageSize(_ page: PDFPage?) -> String? {
        guard let page else { return nil }
        var size = page.bounds(for: .mediaBox).size
        if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        let mm = { (points: CGFloat) in Int((points / 72 * 25.4).rounded()) }
        let (w, h) = (mm(size.width), mm(size.height))
        let named: [(String, Int, Int)] = [("A4", 210, 297), ("A5", 148, 210), ("A3", 297, 420), ("Letter", 216, 279), ("Legal", 216, 356)]
        let name = named.first { abs($0.1 - min(w, h)) <= 2 && abs($0.2 - max(w, h)) <= 2 }?.0
        return [name, "\(w) × \(h) mm"].compactMap { $0 }.joined(separator: " · ")
    }
}

#if os(macOS)
/// The Document Info window: shows the selected tab's document.
struct DocumentInfoWindow: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Group {
            if let document = workspace.activeDocument {
                DocumentInfoView(editor: document.editor, fileURL: document.url)
                    .id(document.id)
            } else {
                EmptyPanel(systemImage: "doc.text.magnifyingglass", title: "No Document",
                           message: "Select a document tab to see its information.")
            }
        }
        .frame(width: 400, height: 520)
    }
}
#endif
