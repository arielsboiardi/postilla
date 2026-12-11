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

