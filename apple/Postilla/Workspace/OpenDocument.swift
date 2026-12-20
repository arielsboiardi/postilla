#if os(macOS)
import AppKit
import Palimpsest
import PalimpsestKit
import PDFKit
import UniformTypeIdentifiers

/// A PDF open in a tab.
///
/// Changes wait for Save (⌘S), and closing asks about them; with "Save changes
/// automatically" on, they're written shortly after instead. Digitally signed files are
/// never written without asking: saving one breaks its signatures. When another app
/// changes the file, it's read again on its own only with "Reload files changed by other
/// apps" on and nothing unsaved here; otherwise a bar asks.
///
/// An untitled document (pages taken from another one) has no file until it's saved:
/// ⌘S and closing ask where to put it, and nothing is saved on its own until then.
final class OpenDocument: ObservableObject, Identifiable {
    let id = UUID()
    /// The file; Save As moves the document to another one. nil while untitled.
    @Published private(set) var url: URL?
    /// An untitled document's name ("Untitled", "Untitled 2").
    private let untitledName: String
    var isUntitled: Bool { url == nil }
    let editor: EditorState
    let undoManager = UndoManager()

    /// Changes made here since the file was read or saved.
    @Published private(set) var isEdited = false
    /// The version shown was kept (Ignore / Keep Mine) after another app changed the file,
    /// so it isn't the one on disk even without changes made here.
    @Published private(set) var differsFromDisk = false
    /// There's something to save: changes made here, or a version kept over the file's.
    var hasUnsavedChanges: Bool { isEdited || differsFromDisk }
    @Published private(set) var saveError: String?

    /// The file has digital signatures that no save of ours has broken yet. While true,
    /// changes are only written when the user confirms it (⌘S, or when closing or quitting).
    @Published private(set) var protectsSignatures: Bool

    /// The file changed on disk and wasn't read again: the bar offers to.
    @Published private(set) var changedOnDisk = false

    /// Why the last save wrote the whole file anew rather than adding the changes at its
    /// end, shown in a bar the first time (nil: not shown).
    @Published private(set) var wholeSaveNotice: String?
    private var wholeSaveNoticeShown = false

    var title: String { url?.deletingPathExtension().lastPathComponent ?? untitledName }

    /// Saves the file as an incremental update (see `FileBridge`); nil for untitled
    /// documents, and files it can't match.
    private var bridge: FileBridge? {
        // The pages' numbers are the file's.
        didSet { editor.numberingFile = bridge }
    }
    /// Why there's no bridge for the file.
    private var bridgeProblem: String?
    /// The file was signed when read. Its signatures stay valid for the part they sign
    /// when changes are added at its end, so it's never written anew.
    private let isSignedFile: Bool

    /// The file as read when opened, while every save since added to it: the saves made
    /// while a document is open are working saves, merged into one update when it closes
    /// (`mergeSessionSaves()`). nil once a save wrote the file anew, another app changed
    /// it, or it's signed.
    private var sessionStart: Data?
    /// The bytes last written to the file here.
    private var lastWritten: Data?

    /// Whether we started security-scoped access (files reopened from bookmarks).
    private var scopedAccess: Bool
    private var pendingSave: DispatchWorkItem?
    private static let autosaveDelay: TimeInterval = 2
    private var watcher: FileWatcher?
    /// The file as last read or written here; a different one was written by someone else.
    private var stamp: FileStamp?
    /// Asks the workspace to read the file again (it replaces this document).
    var onReloadRequest: ((OpenDocument) -> Void)?
    /// The document now belongs to another file (Save As, or an untitled one saved).
    var onMoved: ((OpenDocument) -> Void)?

    /// Whether changes may be written without asking.
    private var mayAutosave: Bool {
        url != nil && ReadingSettings.autosave && !protectsSignatures && !changedOnDisk && !differsFromDisk
            && !fileChangedSinceRead
    }

    /// Whether the file on disk isn't the one last read, saved or kept here, checked now
    /// rather than waiting for the watcher: nothing is written over a version another app
    /// has just saved without asking.
    var fileChangedSinceRead: Bool {
        guard let url else { return false }
        return FileStamp(url) != stamp
    }

    /// Leaves security-scoped access to a replacement (reading the file again), which
    /// takes over closing it.
    func handOverAccess() -> Bool {
        editor.saveReadingPosition()
        pendingSave?.cancel()
        watcher = nil
        return scopedAccess
    }

    init(url: URL, scopedAccess: Bool) throws {
        // Read into memory rather than letting PDFKit map the file, so we can
        // safely write the file back while the document is open.
        let data = try Data(contentsOf: url)
        // Trial: areas kept by Palimpsest, when the file can be, with a bridge for the rest.
        var store: EditableFile?
        var storeBridge: FileBridge?
        if ReadingSettings.palimpsestAreas {
            do {
                let file = try EditableFile.postilla(data: data)
                storeBridge = try FileBridge(data: data, document: file.pdf, options: .postilla, store: file)
                store = file
            } catch {
                FileBridge.log.notice("Areas are PDFKit's in this file: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard let pdf = store?.pdf ?? PDFDocument(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        self.url = url
        untitledName = ""
        self.scopedAccess = scopedAccess
        isSignedFile = SignedPDF.isSigned(data)
        protectsSignatures = isSignedFile
        sessionStart = isSignedFile ? nil : data
        editor = EditorState(document: pdf)
        editor.store = store
        editor.readingURL = url
        editor.undoManager = undoManager
        stamp = FileStamp(url)
        editor.onChange = { [weak self] in self?.didEdit() }
        watcher = FileWatcher(url: url) { [weak self] in self?.fileChanged() }
        editor.writePages = { [weak self] indices in
            guard let self, let bridge = self.bridge else { throw CocoaError(.fileWriteUnknown) }
            return try bridge.pdfData(ofPages: indices, of: self.editor.document)
        }
        editor.noteInserted = { [weak self] page, source, index in self?.bridge?.noteInserted(page, from: source, index: index) }
        do {
            bridge = try storeBridge ?? FileBridge(data: data, document: pdf, options: .postilla)
        } catch {
            bridgeProblem = error.localizedDescription
            FileBridge.log.notice("\(url.lastPathComponent, privacy: .private) will be saved whole: \(error.localizedDescription, privacy: .public)")
        }
        editor.numberingFile = bridge
    }

    /// A new document with no file yet, showing `pdf`. It counts as unsaved.
    init(untitled pdf: PDFDocument, name: String) {
        url = nil
        untitledName = name
        scopedAccess = false
        protectsSignatures = false
        isSignedFile = false
        editor = EditorState(document: pdf)
        editor.undoManager = undoManager
        isEdited = true
        editor.onChange = { [weak self] in self?.didEdit() }
    }

    private func didEdit() {
        isEdited = true
        scheduleAutosave()
    }

    /// Saves shortly, if autosave may (also when the setting is turned on).
    func scheduleAutosave() {
        guard isEdited, mayAutosave else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mayAutosave else { return }
            self.writeChanges()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autosaveDelay, execute: work)
    }

    /// Someone wrote the file. Our own saves leave the stamp unchanged.
    private func fileChanged() {
        guard let url, let current = FileStamp(url), current != stamp, !changedOnDisk else { return }
        if ReadingSettings.autoReload && !hasUnsavedChanges {
            onReloadRequest?(self)
        } else {
            pendingSave?.cancel()
            changedOnDisk = true
        }
    }

    /// The bar's Reload / Use Theirs: reads the file again, dropping changes made here.
    func reload() {
        onReloadRequest?(self)
    }

    /// The bar's Ignore / Keep Mine: keeps the version here. It isn't the file's any more,
    /// edited or not, so it counts as unsaved until Save writes it over theirs (autosave
    /// doesn't: that's always asked for).
    func keepChanges() {
        guard let url else { return }
        stamp = FileStamp(url)
        changedOnDisk = false
        differsFromDisk = true
        sessionStart = nil
    }

    /// ⌘S: writes changes to the file now, if there are any. In a signed file, asks first.
    func save() {
        guard hasUnsavedChanges else { return }
        if isUntitled {
            _ = saveUntitled()
            return
        }
        if protectsSignatures {
            let alert = signatureAlert(
                message: "Save changes to “\(title)”?",
                buttons: ["Save Anyway", "Cancel"])
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        writeChanges()
        reportSaveError()
    }

    /// The dismissed notice of a whole save.
    func dismissWholeSaveNotice() { wholeSaveNotice = nil }

    /// After a save the user asked for: says why it failed, if it did.
    private func reportSaveError() {
        guard let saveError else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(title)” couldn't be saved."
        alert.informativeText = saveError
        alert.runModal()
    }

    /// Before the tab closes or the app quits: saves changes if autosave may, otherwise
    /// asks Save / Don't Save / Cancel. Returns false if the user cancelled.
    func saveBeforeClosing() -> Bool {
        guard hasUnsavedChanges else { return true }
        if isUntitled { return askToSaveUntitled() }
        if mayAutosave {
            writeChanges()
            return !hasUnsavedChanges
        }
        let theirs = changedOnDisk || differsFromDisk || fileChangedSinceRead
        // When another app changed the file too, a copy keeps both versions.
        let buttons = [protectsSignatures ? "Save Anyway" : "Save"]
            + (theirs ? ["Save a Copy…"] : []) + ["Don't Save", "Cancel"]
        let alert: NSAlert
        if protectsSignatures {
            alert = signatureAlert(
                message: "Do you want to save the changes you made to “\(title)”?",
                buttons: buttons)
        } else {
            alert = NSAlert()
            if theirs && !isEdited {
                alert.messageText = "“\(title)” was changed by another app. Do you want to save the version shown here?"
                alert.informativeText = "Saving replaces the file's version with the one shown here; "
                    + "a copy keeps both. Don't Save keeps the file as the other app saved it."
            } else {
                alert.messageText = "Do you want to save the changes you made to “\(title)”?"
                alert.informativeText = theirs
                    ? "Another app changed the file too. Saving replaces its version with yours; a copy keeps both."
                    : "Your changes will be lost if you don't save them."
            }
            buttons.forEach { alert.addButton(withTitle: $0) }
        }
        // ⌘D for Don't Save, as in other Mac apps.
        let dontSave = buttons.firstIndex(of: "Don't Save")!
        alert.buttons[dontSave].keyEquivalent = "d"
        alert.buttons[dontSave].keyEquivalentModifierMask = .command
        let chosen = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        switch buttons[chosen] {
        case "Save", "Save Anyway":
            writeChanges()
            reportSaveError()
            return !hasUnsavedChanges
        case "Save a Copy…":
            return saveCopyBeforeClosing()
        case "Don't Save":
            return true
        default:
            return false
        }
    }

    /// Closing an untitled document: Save… / Don't Save / Cancel.
    private func askToSaveUntitled() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Do you want to save “\(title)”?"
        alert.informativeText = "It hasn't been saved to a file yet. If you don't save it, it will be lost."
        let buttons = ["Save…", "Don't Save", "Cancel"]
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.buttons[1].keyEquivalent = "d"
        alert.buttons[1].keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveUntitled()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    /// Asks where to save an untitled document, and saves it there. Returns false if the
    /// user cancelled or saving failed.
    private func saveUntitled() -> Bool {
        let panel = NSSavePanel()
        panel.title = "Save"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = title + ".pdf"
        guard panel.runModal() == .OK, let newURL = panel.url else { return false }
        save(as: newURL)
        if let saveError {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "“\(title)” couldn't be saved."
            alert.informativeText = saveError
            alert.runModal()
        }
        return !hasUnsavedChanges
    }

    /// Asks where to put a copy of the version shown here, which leaves the file as the
    /// other app saved it. Returns false if the user cancelled or the copy failed.
    private func saveCopyBeforeClosing() -> Bool {
        let panel = NSSavePanel()
        panel.title = "Save a Copy"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = url?.deletingLastPathComponent()
        panel.nameFieldStringValue = title + " copy.pdf"
        guard panel.runModal() == .OK, let copyURL = panel.url else { return false }
        if let error = saveCopy(to: copyURL) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "The copy couldn't be saved."
            alert.informativeText = error
            alert.runModal()
            return false
        }
        return true
    }

    private func signatureAlert(message: String, buttons: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = "This document is digitally signed. Saving any change makes "
            + "its signatures invalid, so changes to it aren't saved automatically."
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert
    }

    /// Writes changes to the file; `force` writes even without any.
    private func writeChanges(force: Bool = false) {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedChanges || force, let url else { return }
        guard let saved = fileData() else {
            saveError = "The document couldn't be converted to PDF data."
            return
        }
        if let why = saved.whyWhole, isSignedFile {
            saveError = "The changes can't be added to the end of this signed file (\(why)), and writing it anew "
                + "would remove its signatures. Save a Copy keeps your changes in another file."
            return
        }
        if let why = saved.whyWhole, editor.store != nil {
            saveError = "The changes can't be added to the end of the file (\(why)). Save a Copy keeps them in "
                + "another file; turning off “Edit annotations without PDFKit” and opening the file again lets it be saved whole."
            return
        }
        let data = saved.data
        do {
            try Self.write(data, to: url)
            noteWritten(data)
            didWrite(data)
            noteWholeSave(saved)
            stamp = FileStamp(url)
            changedOnDisk = false
            isEdited = false
            differsFromDisk = false
            saveError = nil
            // The signatures are now broken, so later saves can't do further harm.
            protectsSignatures = false
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// The document as a file: the file it was read from with the changes added at its
    /// end (see `FileBridge`), or else PDFKit's copy of it, written anew (`whyWhole` says
    /// why, unless the setting asks for that). nil if PDFKit can't write it.
    private func fileData() -> FileBridge.Saved? {
        guard ReadingSettings.savesUpdates, url != nil, let bridge else {
            guard let copy = ReplaceLinks.standardData(of: editor.document) else { return nil }
            // A file Postilla couldn't add to says why.
            let why = ReadingSettings.savesUpdates && url != nil ? bridgeProblem ?? "the file couldn't be matched" : nil
            return FileBridge.Saved(data: copy, incremental: false, whyWhole: why)
        }
        return bridge.save(editor.document)
    }

    /// Shows, the first time, that a save wrote the whole file anew.
    private func noteWholeSave(_ saved: FileBridge.Saved) {
        guard let why = saved.whyWhole, !wholeSaveNoticeShown else { return }
        wholeSaveNoticeShown = true
        wholeSaveNotice = why
    }

    /// `data` was written as the document's file: later saves build on it (also when
    /// this one was PDFKit's, which lists annotations as PDFKit reads them).
    private func didWrite(_ data: Data) {
        do {
            if let bridge {
                try bridge.didSave(data, document: editor.document)
            } else {
                bridge = try FileBridge(data: data, document: editor.document, options: .postilla)
            }
            bridgeProblem = nil
        } catch {
            FileBridge.log.notice("Later saves will be whole: \(error.localizedDescription, privacy: .public)")
            self.bridge = nil
            bridgeProblem = error.localizedDescription
        }
        // As saved: without the numbering if the pages' order changed.
        editor.refreshPageLabels()
    }

    /// Safe save: write a temporary copy, then swap it in. If the sandbox doesn't allow
    /// that for this location, write the file in place.
    private static func write(_ data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        do {
            let directory = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: url, create: true)
            defer { try? fileManager.removeItem(at: directory) }
            let temporary = directory.appendingPathComponent(url.lastPathComponent)
            try data.write(to: temporary)
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } catch {
            try data.write(to: url)
        }
    }

    /// File ▸ Save As…: writes the document to `newURL`, which it then belongs to (later
    /// saves go there; the old file is left as it was).
    func save(as newURL: URL) {
        if let url, newURL.standardizedFileURL == url.standardizedFileURL { return writeChanges(force: true) }
        guard let saved = fileData() else {
            saveError = "The document couldn't be converted to PDF data."
            return
        }
        if let why = saved.whyWhole, editor.store != nil {
            saveError = "The changes can't be added to the end of the file (\(why)). Save a Copy keeps them in another file."
            return
        }
        do {
            try Self.write(saved.data, to: newURL)
        } catch {
            saveError = error.localizedDescription
            return
        }
        noteWritten(saved.data)
        didWrite(saved.data)
        noteWholeSave(saved)
        pendingSave?.cancel()
        // The save panel gave access to the new file; the old one isn't needed any more.
        if scopedAccess { url?.stopAccessingSecurityScopedResource() }
        scopedAccess = false
        url = newURL
        editor.readingURL = newURL
        stamp = FileStamp(newURL)
        watcher = FileWatcher(url: newURL) { [weak self] in self?.fileChanged() }
        changedOnDisk = false
        isEdited = false
        differsFromDisk = false
        saveError = nil
        protectsSignatures = false
        onMoved?(self)
    }

    /// File ▸ Save a Copy…: writes the document to `copyURL`. It stays with its own
    /// file, unsaved changes included. Returns an error message if that failed.
    func saveCopy(to copyURL: URL) -> String? {
        guard let saved = fileData() else {
            return "The document couldn't be converted to PDF data."
        }
        do {
            try Self.write(saved.data, to: copyURL)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// `data` was written as the file: the session's saves can still be merged if it's
    /// the file as opened with updates added.
    private func noteWritten(_ data: Data) {
        lastWritten = data
        if let start = sessionStart, data.count < start.count || data.prefix(start.count) != start {
            sessionStart = nil
        }
    }

    /// When the document closes (its tab, or the app quitting): writes the file as it was
    /// opened plus one update with what this session's saves changed, in place of those
    /// saves (`Document.mergingUpdates`). Only when the file on disk is exactly what was
    /// last written here; the bytes the file had when opened are kept as they were.
    /// Not while the document stays open: undo may need what the merge leaves out.
    func mergeSessionSaves() {
        guard let url, let start = sessionStart, let written = lastWritten, written.count > start.count,
              !changedOnDisk, !fileChangedSinceRead,
              let onDisk = try? Data(contentsOf: url), onDisk == written else { return }
        do {
            let merged = try Palimpsest.Document.mergingUpdates(of: written, since: start)
            guard merged.count < written.count else { return }
            try Self.write(merged, to: url)
            lastWritten = merged
            stamp = FileStamp(url)
            FileBridge.log.notice("Merged the session's saves: \(written.count - start.count) bytes of updates became \(merged.count - start.count)")
        } catch {
            FileBridge.log.notice("The session's saves weren't merged: \(String(describing: error), privacy: .public)")
        }
    }

    /// Gives up file access. Call when the tab closes, after `saveBeforeClosing()`.
    func close() {
        mergeSessionSaves()
        editor.saveReadingPosition()
        pendingSave?.cancel()
        watcher = nil
        if scopedAccess { url?.stopAccessingSecurityScopedResource() }
    }
}
#endif
