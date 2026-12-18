import SwiftUI
import PDFKit

/// Left panel: page thumbnails, outline, annotation list and search.
struct SidebarView: View {
    @ObservedObject var editor: EditorState
    /// Called after navigating, so compact layouts can close the panel.
    var didNavigate: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(SidebarTab.allCases) { tab in
                    Button {
                        editor.sidebarTab = tab
                    } label: {
                        Image(systemName: tab.systemImage)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.chrome(active: editor.sidebarTab == tab))
                    .help(tab.title)
                }
            }
            .padding(7)

            Separator()

            Group {
                switch editor.sidebarTab {
                case .thumbnails: ThumbnailList(editor: editor, didNavigate: didNavigate)
                case .outline: OutlineList(editor: editor, didNavigate: didNavigate)
                case .annotations: AnnotationList(editor: editor, didNavigate: didNavigate)
                case .search: SearchPanel(editor: editor, didNavigate: didNavigate)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // No background of its own on the Mac: the pane sits straight on the canvas.
        #if os(iOS)
        .background(Theme.panel)
        #endif
    }
}

// MARK: - Pages

private struct ThumbnailList: View {
    @ObservedObject var editor: EditorState
    let didNavigate: () -> Void
    @State private var width: CGFloat = 0

    private static let thumbnailWidth: CGFloat = 120
    /// Wide enough for two thumbnails side by side (with their padding and the gap).
    private static let twoColumnsFrom: CGFloat = 300

    private var columns: [GridItem] {
        let count = width >= Self.twoColumnsFrom ? 2 : 1
        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(0..<editor.pageCount, id: \.self) { index in
                        ThumbnailCell(
                            page: editor.document.page(at: index),
                            label: editor.document.pageLabel(at: index),
                            isSelected: index == editor.currentPageIndex,
                            revision: editor.revision,
                            maxWidth: Self.thumbnailWidth
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            editor.go(toPage: index)
                            didNavigate()
                        }
                        .id(index)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .onChange(of: editor.currentPageIndex) { _, index in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(index, anchor: .center) }
            }
            // The list is rebuilt whenever it is shown (tab switch, sidebar reopened):
            // start on the current page rather than the first. Deferred a tick so the
            // lazy grid has laid out before it is asked to scroll.
            .onAppear {
                let index = editor.currentPageIndex
                DispatchQueue.main.async { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }
}

// MARK: - Outline

private struct OutlineList: View {
    @ObservedObject var editor: EditorState
    let didNavigate: () -> Void

    var body: some View {
        if let root = editor.document.outlineRoot, root.numberOfChildren > 0 {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    OutlineChildren(node: root, depth: 0, editor: editor, didNavigate: didNavigate)
                }
                .padding(.vertical, 6)
            }
        } else {
            EmptyPanel(systemImage: "list.bullet.indent", title: "No Outline",
                       message: "This document has no table of contents.")
        }
    }
}

private struct OutlineChildren: View {
    let node: PDFOutline
    let depth: Int
    let editor: EditorState
    let didNavigate: () -> Void

    var body: some View {
        ForEach(0..<node.numberOfChildren, id: \.self) { index in
            if let child = node.child(at: index) {
                OutlineRow(node: child, depth: depth, editor: editor, didNavigate: didNavigate)
            }
        }
    }
}

private struct OutlineRow: View {
    let node: PDFOutline
    let depth: Int
    let editor: EditorState
    let didNavigate: () -> Void
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if node.numberOfChildren > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 12)
                        .contentShape(Rectangle())
                        .onTapGesture { expanded.toggle() }
                } else {
                    Spacer().frame(width: 12)
                }
                Text(node.label ?? "Untitled")
                    .font(.system(size: 13))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let page = node.destination?.page {
                    Text(editor.document.pageLabel(at: editor.document.index(for: page)))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, CGFloat(depth) * 14 + 8)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(hovering ? Theme.hover : .clear)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture {
                if let destination = node.destination {
                    editor.go(to: destination)
                    didNavigate()
                }
            }

            if expanded {
                OutlineChildren(node: node, depth: depth + 1, editor: editor, didNavigate: didNavigate)
            }
        }
    }
}

// MARK: - Annotations

private struct AnnotationList: View {
    @ObservedObject var editor: EditorState
    let didNavigate: () -> Void

    var body: some View {
        let _ = editor.revision // refresh after every change
        let groups = editor.annotationsByPage()
        if groups.isEmpty {
            EmptyPanel(systemImage: "highlighter", title: "No Annotations",
                       message: "Highlights, notes and drawings will appear here.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(groups, id: \.pageIndex) { group in
                        Section {
                            ForEach(group.items) { item in
                                AnnotationRow(editor: editor, item: item,
                                              isSelected: editor.selectedAnnotation === item.annotation)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        editor.reveal(item.annotation)
                                        didNavigate()
                                    }
                                    .contextMenu {
                                        Button("Delete", role: .destructive) { editor.delete(item.annotation) }
                                    }
                            }
                        } header: {
                            HStack {
                                SectionLabel("Page \(editor.document.pageLabel(at: group.pageIndex))")
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            #if os(macOS)
                            // Pinned headers need a backdrop for rows to scroll under: the
                            // panel's own surface.
                            .background(IslandSurface())
                            #else
                            .background(Theme.panel)
                            #endif
                        }
                    }
                }
            }
        }
    }
}

private struct AnnotationRow: View {
    @ObservedObject var editor: EditorState
    let item: EditorState.AnnotationItem
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(item.annotation.color.withAlphaComponent(1)))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                if item.annotation.isArea {
                    AreaPreview(annotation: item.annotation, revision: editor.revision)
                } else {
                    Label { Text(item.annotation.displayName) } icon: { Image(symbol: item.annotation.systemImage) }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if !item.text.isEmpty {
                    Text(item.text)
                        .font(.system(size: 13))
                        .lineLimit(4)
                }
                CommentField(editor: editor, annotation: item.annotation, isSelected: isSelected)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(isSelected ? Theme.selection : hovering ? Theme.hover : .clear)
        .onHover { hovering = $0 }
    }
}

/// An annotation's comment (a sticky note's text): shown under the row, and editable
/// in place while the row is selected. Saved when the field loses focus or on Return.
private struct CommentField: View {
    @ObservedObject var editor: EditorState
    let annotation: PDFAnnotation
    let isSelected: Bool
    @State private var draft = ""
    @FocusState private var focused: Bool

    /// A sticky note's text is the note itself, not a comment on something else.
    private var isStickyNote: Bool { annotation.subtypeName == "Text" || annotation.isTextBox }
    private var font: Font { isStickyNote ? .system(size: 12) : .system(size: 12).italic() }
    private var saved: String { annotation.contents ?? "" }

    var body: some View {
        let note = editor.note(of: annotation)
        if isSelected || focused {
            TextField(annotation.isTextBox ? "Text" : isStickyNote ? "Note" : "Add a comment…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(font)
                .foregroundStyle(isStickyNote ? .primary : .secondary)
                .lineLimit(1...10)
                .focused($focused)
                .onAppear { draft = saved }
                .onChange(of: editor.revision) { if !focused { draft = saved } }
                .onChange(of: focused) { _, isFocused in
                    if isFocused {
                        // Don't edit the same note in two places: close the card on the page.
                        if editor.noteEditingAnnotation === annotation { editor.noteEditingAnnotation = nil }
                        draft = saved
                    } else {
                        commit()
                    }
                }
                .onSubmit { focused = false }
                .onDisappear { if focused { commit() } }
                #if os(macOS)
                .onExitCommand { draft = saved; focused = false }
                #endif
        } else if !note.isEmpty {
            Text(note)
                .font(font)
                .foregroundStyle(isStickyNote ? .primary : .secondary)
                .lineLimit(isStickyNote ? 4 : 3)
        }
    }

    private func commit() {
        guard draft != saved, annotation.page != nil else { return }
        editor.setNote(draft, of: annotation)
    }
}

/// What an area annotation outlines, rendered from the page (without its outline).
private struct AreaPreview: View {
    let annotation: PDFAnnotation
    /// The document's revision: the annotation itself is the same object after a move or
    /// a style change, so this is what tells the preview to render again.
    let revision: Int
    @State private var image: CGImage?

    private static let maxSize = CGSize(width: 260, height: 180)

    var body: some View {
        let region = annotation.areaContentRect
        let size = Self.displaySize(for: region.size)
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
            } else {
                Color.white
            }
        }
        // Its natural size, shrunk to fit a narrow sidebar.
        .aspectRatio(size, contentMode: .fit)
        .frame(maxWidth: size.width, maxHeight: size.height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.separator))
        .accessibilityLabel(annotation.displayName)
        // Re-render after any change: the area moved or restyled, or the page under it.
        .task(id: "\(revision)-\(region)-\(annotation.page.map { ObjectIdentifier($0).hashValue } ?? 0)") {
            guard let page = annotation.page else { return }
            let scale: CGFloat = 3 // pixels per point: sharp on Retina, room to spare
            image = PageRenderer.image(of: page, region: region,
                                       pixelSize: CGSize(width: size.width * scale, height: size.height * scale))
        }
    }

    /// Fits the area's aspect ratio inside `maxSize`, never upscaling small areas past 2×.
    private static func displaySize(for area: CGSize) -> CGSize {
        guard area.width > 0, area.height > 0 else { return CGSize(width: 1, height: 1) }
        let scale = min(maxSize.width / area.width, maxSize.height / area.height, 2)
        return CGSize(width: (area.width * scale).rounded(), height: (area.height * scale).rounded())
    }
}

// MARK: - Search

private struct SearchPanel: View {
    @ObservedObject var editor: EditorState
    let didNavigate: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search document", text: $editor.searchText)
                    .textFieldStyle(.plain)
                    .focused($focused)
                if !editor.searchText.isEmpty {
                    Button {
                        editor.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.separator))
            .padding(10)

            if editor.searchText.count < 2 {
                EmptyPanel(systemImage: "magnifyingglass", title: "Search",
                           message: "Find words and phrases in this document.")
            } else if editor.searchResults.isEmpty {
                EmptyPanel(systemImage: "magnifyingglass", title: "No Results",
                           message: "Nothing matches “\(editor.searchText)”.")
            } else {
                HStack {
                    SectionLabel("\(editor.searchResults.count) results")
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(editor.searchResults.enumerated()), id: \.offset) { _, result in
                            SearchResultRow(editor: editor, result: result)
                                .onTapGesture {
                                    editor.show(result)
                                    didNavigate()
                                }
                        }
                    }
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: editor.focusSearchToken) { _, _ in focused = true }
        .onChange(of: editor.searchText) { _, _ in editor.runSearch() }
    }
}

private struct SearchResultRow: View {
    let editor: EditorState
    let result: PDFSelection
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Page \(pageLabel)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(context)
                .font(.system(size: 13))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(hovering ? Theme.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var pageLabel: String {
        guard let page = result.pages.first else { return "" }
        return editor.document.pageLabel(at: editor.document.index(for: page))
    }

    /// The match with the rest of its line.
    private var context: String {
        guard let extended = result.copy() as? PDFSelection else { return result.string ?? "" }
        extended.extendForLineBoundaries()
        return (extended.string ?? result.string ?? "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Shared

struct EmptyPanel: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 28.5, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
