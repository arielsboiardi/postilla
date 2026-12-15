#if os(macOS)
import AppKit
import PDFKit
import UniformTypeIdentifiers

/// The main window's tabs: Home plus one tab per open PDF.
final class Workspace: ObservableObject {
    static let shared = Workspace()

    enum Tab: Hashable {
        case home
        case document(UUID)
    }

    @Published private(set) var documents: [OpenDocument] = []
    @Published var selection: Tab = .home
    @Published var alertMessage: String?

    let recents = RecentStore()

    /// Reopens the main window if it was closed (set by the app's commands).
    var showWindow: () -> Void = {}

    private let sessionKey = "openTabs"
    private let activeKey = "activeTab"
    /// False until the last session's tabs are back. A file opened from the Finder at
    /// launch arrives before that, and saving the session then would replace the saved
    /// tabs with that one file.
    private var sessionRestored = false

    var activeDocument: OpenDocument? {
        guard case .document(let id) = selection else { return nil }
        return documents.first { $0.id == id }
    }

    // MARK: - Opening

    /// Opens a file the user picked (Open panel, Finder, drag and drop): access is already granted.
    func open(_ url: URL) {
        open(url, scopedAccess: false)
    }

    /// Reopens a recent file through its bookmark.
    func open(_ entry: RecentStore.Entry) {
        if let existing = document(at: entry.url) { return select(existing) }
        guard let url = recents.resolve(entry) else {
            alertMessage = "“\(entry.name)” can't be found. It may have been moved or deleted."
            return
        }
        open(url, scopedAccess: url.startAccessingSecurityScopedResource())
    }

    private func open(_ url: URL, scopedAccess: Bool) {
        if let existing = document(at: url) {
            if scopedAccess { url.stopAccessingSecurityScopedResource() }
            return select(existing)
        }
        do {
            let document = try OpenDocument(url: url, scopedAccess: scopedAccess)
            document.onReloadRequest = { [weak self] in self?.reload($0) }
            document.onMoved = { [weak self] in self?.documentMoved($0) }
            documents.append(document)
            select(document)
            recents.noteOpened(url)
            persistSession()
        } catch {
            if scopedAccess { url.stopAccessingSecurityScopedResource() }
            alertMessage = "“\(url.lastPathComponent)” couldn't be opened. \(error.localizedDescription)"
        }
    }

    /// Opens `pdf` (pages taken from another document) in a new untitled tab, which asks
    /// where to save it on ⌘S or when it's closed.
    func openUntitled(_ pdf: PDFDocument) {
        let names = Set(documents.filter(\.isUntitled).map(\.title))
        var name = "Untitled"
        var number = 2
        while names.contains(name) {
            name = "Untitled \(number)"
            number += 1
        }
        let document = OpenDocument(untitled: pdf, name: name)
        document.onMoved = { [weak self] in self?.documentMoved($0) }
        documents.append(document)
        select(document)
        document.editor.showsPageOverview = true
    }

    /// Save As, or an untitled document saved: its new file is a recent one and a tab
    /// that comes back next time.
    private func documentMoved(_ document: OpenDocument) {
        if let url = document.url { recents.noteOpened(url) }
        persistSession()
    }

    /// Reads a document's file again into a fresh tab in its place, on the same page.
    /// Changes not saved are dropped, with the undo history.
    func reload(_ old: OpenDocument) {
        guard let index = documents.firstIndex(where: { $0.id == old.id }), let url = old.url else { return }
        let page = old.editor.currentPageIndex
        let wasSelected = selection == .document(old.id)
        let scopedAccess = old.handOverAccess()
        do {
            let document = try OpenDocument(url: url, scopedAccess: scopedAccess)
            document.onReloadRequest = { [weak self] in self?.reload($0) }
            document.onMoved = { [weak self] in self?.documentMoved($0) }
            // Its view is created when shown: go to the page once it is.
            DispatchQueue.main.async { document.editor.go(toPage: page, recordsHistory: false) }
            documents[index] = document
            if wasSelected { selection = .document(document.id) }
        } catch {
            // Half written, perhaps: keep what's shown; the next change tries again.
            NSLog("Couldn't read “%@” again: %@", url.lastPathComponent, error.localizedDescription)
        }
    }

    /// Turning Save and Reload Automatically on saves what's waiting.
    private var settingsObserver: NSObjectProtocol?
    private var autosaveWasOn = ReadingSettings.autosave

    private init() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, ReadingSettings.autosave != self.autosaveWasOn else { return }
            self.autosaveWasOn = ReadingSettings.autosave
            self.documents.forEach { $0.scheduleAutosave() }
        }
    }

    /// File ▸ Save As… (`copy: false`: the document moves to the new file) or Save a
    /// Copy… (it stays with its own), through the system's save panel.
    func showSavePanel(copy: Bool) {
        guard let document = activeDocument else { return }
        let panel = NSSavePanel()
        panel.title = copy ? "Save a Copy" : "Save As"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = document.url?.deletingLastPathComponent()
        panel.nameFieldStringValue = document.title + (copy ? " copy" : "") + ".pdf"
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak document] response in
            guard response == .OK, let url = panel.url, let document, let self else { return }
            if copy {
                if case .failed(let error) = document.saveCopy(to: url) {
                    self.alertMessage = "The copy couldn't be saved. \(error)"
                }
            } else {
                // Notes it as recent and remembers the tab (documentMoved).
                document.save(as: url)
                if let error = document.saveError {
                    self.alertMessage = "The document couldn't be saved. \(error)"
                }
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    /// File ▸ Export Annotations…: the annotations as a PDF with notes in the margin or as
    /// Markdown, in a new file. The document isn't changed.
    func showExportPanel() {
        guard let document = activeDocument else { return }
        let panel = NSSavePanel()
        panel.title = "Export Annotations"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.directoryURL = document.url?.deletingLastPathComponent()
        let chooser = ExportFormatChooser(panel: panel, title: document.title)
        panel.accessoryView = chooser.view
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak document] response in
            guard response == .OK, let url = panel.url, let document, let self else { return }
            let format = chooser.format
            guard let data = AnnotationExport.data(for: document.editor.document, format: format, title: document.title) else {
                self.alertMessage = "The annotations couldn't be exported."
                return
            }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                self.alertMessage = "The annotations couldn't be exported. \(error.localizedDescription)"
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            panel.urls.forEach { self?.open($0) }
        }
    }

    private func document(at url: URL) -> OpenDocument? {
        let path = url.standardizedFileURL.path
        return documents.first { $0.url?.standardizedFileURL.path == path }
    }

    // MARK: - Tabs

    func select(_ document: OpenDocument) {
        selection = .document(document.id)
        persistSession()
    }

    func close(_ document: OpenDocument) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }),
              document.saveBeforeClosing() else { return }
        document.close()
        let wasSelected = selection == .document(document.id)
        documents.remove(at: index)
        if wasSelected {
            if documents.isEmpty {
                selection = .home
            } else {
                selection = .document(documents[min(index, documents.count - 1)].id)
            }
        }
        persistSession()
    }

    /// ⌘W: closes the current document tab; on Home, closes the window.
    func closeCurrentTab() {
        if let document = activeDocument {
            close(document)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    /// Moves through Home and the document tabs, wrapping around.
    func selectTab(offset: Int) {
        let tabs: [Tab] = [.home] + documents.map { .document($0.id) }
        guard let current = tabs.firstIndex(of: selection) else { return }
        selection = tabs[(current + offset + tabs.count) % tabs.count]
    }

    /// Saves every tab before quitting. Returns false if the user cancelled
    /// (only signed documents ask).
    func saveAllBeforeQuitting() -> Bool {
        documents.allSatisfy { $0.saveBeforeClosing() }
    }

    // MARK: - Session

    /// Remembers the open tabs so they come back at the next launch.
    func persistSession() {
        guard sessionRestored else { return }
        // Untitled tabs have no file to come back to.
        let bookmarks = documents.compactMap { $0.url.flatMap { RecentStore.bookmark(for: $0) } }
        UserDefaults.standard.set(bookmarks, forKey: sessionKey)
        UserDefaults.standard.set(activeDocument?.url?.path, forKey: activeKey)
    }

    func restoreSession() {
        guard !sessionRestored else { return }
        let bookmarks = UserDefaults.standard.array(forKey: sessionKey) as? [Data] ?? []
        let activePath = UserDefaults.standard.string(forKey: activeKey)
        let earlierAlert = alertMessage
        // Files opened from the Finder at launch: they go after the restored tabs, and
        // the last one stays in front.
        let openedAtLaunch = documents
        let selectedAtLaunch = selection
        for bookmark in bookmarks {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            open(url, scopedAccess: url.startAccessingSecurityScopedResource())
        }
        // Files that vanished since last time aren't worth an alert at launch.
        alertMessage = earlierAlert
        documents = documents.filter { document in !openedAtLaunch.contains { $0 === document } } + openedAtLaunch
        if !openedAtLaunch.isEmpty {
            selection = selectedAtLaunch
        } else if let activePath, let active = documents.first(where: { $0.url?.path == activePath }) {
            selection = .document(active.id)
        } else {
            selection = .home
        }
        sessionRestored = true
        persistSession()
    }
}
/// The save panel's "Format" menu for Export Annotations: PDF with notes in the margin, or
/// Markdown. Remembers the last choice.
private final class ExportFormatChooser: NSObject {
    static let key = "annotationExportFormat"

    let view: NSView
    private weak var panel: NSSavePanel?
    private let popUp: NSPopUpButton
    private let title: String

    private(set) var format: AnnotationExport.Format {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: Self.key) }
    }

    init(panel: NSSavePanel, title: String) {
        self.panel = panel
        self.title = title
        format = UserDefaults.standard.string(forKey: Self.key).flatMap(AnnotationExport.Format.init(rawValue:)) ?? .marginPDF
        popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: AnnotationExport.Format.allCases.map(\.title))
        let label = NSTextField(labelWithString: "Format:")
        let stack = NSStackView(views: [label, popUp])
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        view = stack
        super.init()
        popUp.selectItem(at: AnnotationExport.Format.allCases.firstIndex(of: format) ?? 0)
        popUp.target = self
        popUp.action = #selector(changed(_:))
        apply(rename: false)
        panel.nameFieldStringValue = format.fileName(for: title)
    }

    @objc private func changed(_ sender: NSPopUpButton) {
        format = AnnotationExport.Format.allCases[max(0, sender.indexOfSelectedItem)]
        apply(rename: true)
    }

    /// Sets the panel's file type, and the name's extension to match.
    private func apply(rename: Bool) {
        guard let panel else { return }
        panel.allowedContentTypes = [format.contentType]
        guard rename else { return }
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + format.fileExtension
    }
}
#endif
