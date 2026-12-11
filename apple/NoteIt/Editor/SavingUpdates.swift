import Palimpsest
import PalimpsestKit
import PDFKit

extension FileBridge.Options {
    /// How NoteIt saves through `FileBridge`: PDFKit's copy with NoteIt's repairs
    /// (`ReplaceLinks.standardData`), a file read back as NoteIt reads one, and links'
    /// destinations never taken for edits. NoteIt doesn't edit links; PDFKit changes them
    /// in memory when their action is read or pages move (a link to a named destination
    /// gets a page reference as /Dest and in /A, which a link may not have both of,
    /// 12.5.6.5), so a link stays as its file has it (see `LinkTargets`).
    static let noteIt = FileBridge.Options(
        writeCopy: { ReplaceLinks.standardData(of: $0) },
        prepareReadBack: { EditorState.readNoteItState(of: $0) },
        ignoredChanges: { $0.type == "Link" ? ["/A", "/Dest"] : [] })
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
