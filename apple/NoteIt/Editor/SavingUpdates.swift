import PalimpsestKit
import PDFKit

extension FileBridge.Options {
    /// How NoteIt saves through `FileBridge`: PDFKit's copy with NoteIt's repairs
    /// (`ReplaceLinks.standardData`), a file read back as NoteIt reads one, and what
    /// reading a link's action does to a link that came with a /Dest not taken for an edit
    /// (see `LinkTargets`).
    static let noteIt = FileBridge.Options(
        writeCopy: { ReplaceLinks.standardData(of: $0) },
        prepareReadBack: { EditorState.readNoteItState(of: $0) },
        ignoredChanges: { LinkTargets.cameWithDestination($0) ? ["/A", "/Dest"] : [] })
}
