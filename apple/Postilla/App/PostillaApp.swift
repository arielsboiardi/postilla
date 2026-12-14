import SwiftUI

@main
struct PostillaApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // One window with tabs: Home plus a tab per open PDF.
        Window("Postilla", id: AppDelegate.mainWindowID) {
            MainWindowView(workspace: .shared)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 800)
        .commands {
            WorkspaceCommands(workspace: .shared)
            AnnotationCommands()
        }

        Window("Document Info", id: AppDelegate.documentInfoWindowID) {
            DocumentInfoWindow(workspace: .shared)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
        }
    }
    #else
    var body: some Scene {
        DocumentGroup(newDocument: { PDFFileDocument() }) { file in
            DocumentScreen(document: file.document)
        }
        .commands {
            AnnotationCommands()
        }
    }
    #endif
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let mainWindowID = "main"
    static let documentInfoWindowID = "document-info"

    func applicationDidFinishLaunching(_ notification: Notification) {
        Workspace.shared.restoreSession()
        // Files opened from the Finder before launch finished are already in tabs.
    }

    /// Finder "Open", "Open With", and files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        let workspace = Workspace.shared
        urls.filter { $0.pathExtension.lowercased() == "pdf" }.forEach(workspace.open)
        workspace.showWindow()
    }



    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Workspace.shared.saveAllBeforeQuitting() else { return .terminateCancel }
        Workspace.shared.persistSession()
        for document in Workspace.shared.documents {
            document.mergeSessionSaves()
            document.editor.saveReadingPosition()
        }
        return .terminateNow
    }
}

/// File, Edit and Window menu items for the tabbed window.
struct WorkspaceCommands: Commands {
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Lets the app delegate bring the window back (e.g. opening a file from the
        // Finder after the window was closed).
        let _ = { workspace.showWindow = { [openWindow] in openWindow(id: AppDelegate.mainWindowID) } }()

        CommandGroup(replacing: .newItem) {
            Button("Open…") { workspace.showOpenPanel() }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                RecentMenuItems(workspace: workspace, recents: workspace.recents)
            }
        }

        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { workspace.closeCurrentTab() }
                .keyboardShortcut("w")
            Button("Save") { workspace.activeDocument?.save() }
                .keyboardShortcut("s")
            Button("Save As…") { workspace.showSavePanel(copy: false) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Save a Copy…") { workspace.showSavePanel(copy: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift, .option])
            Divider()
            Button("Document Info…") { openWindow(id: AppDelegate.documentInfoWindowID) }
                .keyboardShortcut("i")
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") {
                guard let document = workspace.activeDocument else { return }
                Printing.print(document.editor.document, title: document.title, in: NSApp.keyWindow)
            }
            .keyboardShortcut("p")
            Button("Export Annotations…") { workspace.showExportPanel() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
        }

        // Each tab has its own undo history. Text fields keep their own undo.
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { undoOrRedo(redo: false) }
                .keyboardShortcut("z")
            Button("Redo") { undoOrRedo(redo: true) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }

        CommandGroup(before: .windowArrangement) {
            Button("Home") {
                workspace.selection = .home
                openWindow(id: AppDelegate.mainWindowID)
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Show Next Tab") { workspace.selectTab(offset: 1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Show Previous Tab") { workspace.selectTab(offset: -1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
        }
    }

    private func undoOrRedo(redo: Bool) {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(Selector(redo ? "redo:" : "undo:"), to: nil, from: nil)
        } else if let undoManager = workspace.activeDocument?.undoManager {
            redo ? undoManager.redo() : undoManager.undo()
        }
    }
}

private struct RecentMenuItems: View {
    let workspace: Workspace
    @ObservedObject var recents: RecentStore

    var body: some View {
        ForEach(recents.entries.prefix(15)) { entry in
            Button(entry.name) { workspace.open(entry) }
        }
        if !recents.entries.isEmpty {
            Divider()
            Button("Clear Menu") { recents.clear() }
        }
    }
}
#endif
