#if os(macOS)
import SwiftUI

/// The single main window: the tab bar in the title bar, then Home or a document.
struct MainWindowView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        // Documents run up under the tab bar, which is slightly see-through over them;
        // Home starts below it.
        ZStack(alignment: .top) {
            // Only the selected tab is built. Each document keeps its own PDF view
            // (with scroll position and zoom) and panel state in its EditorState.
            Group {
                if let document = workspace.activeDocument {
                    DocumentView(editor: document.editor)
                        .id(document.id)
                        .environment(\.windowTopInset, TabBar.height)
                        .overlay(alignment: .bottom) {
                            VStack(spacing: 0) {
                                WholeSaveBar(document: document)
                                FormFieldsBar(editor: document.editor)
                                ChangedOnDiskBar(document: document)
                            }
                        }
                } else {
                    HomeView(workspace: workspace, recents: workspace.recents)
                        .padding(.top, TabBar.height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            TabBar(workspace: workspace)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowConfigurator())
        .background(Theme.canvas)
        // As narrow as a document allows (the sidebar steps aside to get there).
        .frame(minWidth: 560, minHeight: 520)
        .alert("Couldn't open the document", isPresented: Binding(
            get: { workspace.alertMessage != nil },
            set: { if !$0 { workspace.alertMessage = nil } }
        )) {
            Button("OK") { workspace.alertMessage = nil }
        } message: {
            Text(workspace.alertMessage ?? "")
        }
    }
}

#endif
