import ObjectiveC
import Palimpsest
import PalimpsestKit
import PDFKit

extension FileBridge.Options {
    /// How Postilla saves through `FileBridge`: PDFKit's copy with Postilla's repairs
    /// (`ReplaceLinks.standardData`), a file read back as Postilla reads one, and links'
    /// destinations never taken for edits. Postilla doesn't edit links; PDFKit changes them
    /// in memory when their action is read or pages move (a link to a named destination
    /// gets a page reference as /Dest and in /A, which a link may not have both of,
    /// 12.5.6.5), so a link stays as its file has it (see `LinkTargets`).
    static let postilla = FileBridge.Options(
        writeCopy: { ReplaceLinks.standardData(of: $0) },
        prepareReadBack: { EditorState.readAppState(of: $0) },
        ignoredChanges: { $0.type == "Link" ? ["/A", "/Dest"] : [] })
}

extension PDFDocument {
    private static var pageSourceKey = 0

    /// The file of a document opened to take pages from, as Palimpsest reads it: pages
    /// inserted from it are saved from there, not as PDFKit would write them. nil when
    /// Palimpsest can't read it.
    var pageSource: PageSource? { objc_getAssociatedObject(self, &Self.pageSourceKey) as? PageSource }

    func notePageSource(_ data: Data) {
        do {
            let source = try PageSource(data: data)
            guard source.pageCount == pageCount else { return }
            objc_setAssociatedObject(self, &Self.pageSourceKey, source, .OBJC_ASSOCIATION_RETAIN)
        } catch {
            FileBridge.log.notice("Pages of this file are inserted by PDFKit: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension FileBridge {
    /// Pages `indices` of `document` (PDFKit's, with this bridge's store if it has one) as
    /// a new file: what a save would write of them, taken by Palimpsest. Annotations keep
    /// their keys and drawings as the file has them (the store's too: PDFKit would write
    /// its stand-ins without their drawings), links as their file has them, made to go
    /// to the pages copied (PDFKit writes used links with both /A and /Dest), and nothing
    /// is written that nothing uses. Written whole, checked by reading it back.
    func pdfData(ofPages indices: [Int], of document: PDFDocument) throws -> Data {
        let current = try currentDocument(of: document)
        let file = Palimpsest.Document()
        try file.importPages(Array(Set(indices)).sorted(), of: current, at: 0)
        return try file.rewrittenData()
    }
}
