#if os(macOS)
import SwiftUI

/// The Home tab: a grid of recent PDFs, with search and Open in the header.
struct HomeView: View {
    let workspace: Workspace
    @ObservedObject var recents: RecentStore
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var results: [RecentStore.Entry] { recents.matching(query) }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Theme.canvas)
        .onAppear { searchFocused = true }
        .dropDestination(for: URL.self) { urls, _ in
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            pdfs.forEach(workspace.open)
            return !pdfs.isEmpty
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("Recent")
                .font(.system(size: 14.5, weight: .semibold))
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search recent files", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { if let first = results.first { workspace.open(first) } }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(width: 286)
            .island(cornerRadius: 8)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.accentColor, lineWidth: 1.5)
                .opacity(searchFocused ? 1 : 0))

            Button {
                workspace.showOpenPanel()
            } label: {
                Label("Open…", systemImage: "folder")
            }
            .buttonStyle(.chrome(active: true))
            .help("Open a PDF (⌘O)")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if recents.entries.isEmpty {
            VStack(spacing: 0) {
                EmptyPanel(systemImage: "doc.richtext", title: "No Recent Documents",
                           message: "Open a PDF with ⌘O, or drop one here.")
                    .fixedSize()
                Button("Open…") { workspace.showOpenPanel() }
                    .buttonStyle(.chrome(active: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.isEmpty {
            EmptyPanel(systemImage: "magnifyingglass", title: "No Matches",
                       message: "No recent file matches “\(query)”.")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 24)],
                          alignment: .leading, spacing: 26) {
                    ForEach(results) { entry in
                        RecentFileCell(entry: entry,
                                       thumbnail: recents.thumbnails[entry.path],
                                       isMissing: recents.missing.contains(entry.path))
                            .onAppear { recents.loadThumbnail(for: entry) }
                            .onTapGesture { workspace.open(entry) }
                            .contextMenu {
                                Button("Open") { workspace.open(entry) }
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                                }
                                Divider()
                                Button("Remove from Recents") { recents.remove(entry) }
                            }
                    }
                }
                .padding(24)
            }
            // Keep scrolled cards out of the tab strip above (the window draws under its title bar).
            .clipped()
        }
    }
}

private struct RecentFileCell: View {
    let entry: RecentStore.Entry
    let thumbnail: NSImage?
    let isMissing: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Rectangle()
                        .fill(Color.white)
                        .aspectRatio(0.75, contentMode: .fit)
                        .overlay {
                            Image(systemName: isMissing ? "questionmark.folder" : "doc.richtext")
                                .font(.system(size: 31, weight: .light))
                                .foregroundStyle(.tertiary)
                        }
                }
            }
            .frame(height: 190)
            .frame(maxWidth: .infinity)
            .shadow(color: .black.opacity(hovering ? 0.28 : 0.16), radius: hovering ? 5 : 2, y: 1)
            .opacity(isMissing ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                Text(isMissing ? "Not found · \(entry.folder)"
                     : "\(entry.folder) · opened \(entry.lastOpened.formatted(.relative(presentation: .named)))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(entry.path)
    }
}
#endif
