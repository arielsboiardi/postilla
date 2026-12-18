import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// All pages in a grid: select (⌘-click adds, ⇧-click extends), rotate, delete, drag to
/// rearrange, copy and paste, and insert pages (blank, or from other PDFs: some pages of a
/// chosen file, or a whole file dropped where it should go); double-click to open one.
struct PageOverview: View {
    @ObservedObject var editor: EditorState
    /// Height of floating chrome over the top (the Mac toolbar); the grid scrolls under it.
    var topInset: CGFloat = 0
    @State private var selection: Set<Int> = []
    @State private var anchor: Int?
    /// The pages being dragged from this grid, while a drag is on.
    @State private var dragged: [Int] = []
    /// Where a drop would go: the index the pages would be inserted before.
    @State private var dropIndex: Int?
    @State private var cellWidth: CGFloat = 170
    /// Where "Pages from File…" inserts, while its file panel is open.
    @State private var importIndex: Int?
    @State private var insertError: String?
    /// A chosen file whose pages to pick before inserting them.
    @State private var pendingSource: PendingSource?
    /// iOS: pages being saved as a new PDF (the export sheet is open).
    @State private var exported: PDFFileDocument?

    struct PendingSource: Identifiable {
        let id = UUID()
        let document: PDFDocument
        let name: String
        let index: Int
    }

    var body: some View {
        // The header is an island too: the grid scrolls up underneath it and the toolbar.
        ZStack(alignment: .top) {
            ScrollView {
                // No spacing: each cell's padding makes the gaps, so a drop anywhere
                // between two pages lands on one of them.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 178, maximum: 228), spacing: 0)], spacing: 0) {
                    ForEach(0..<editor.pageCount, id: \.self) { index in
                        let page = editor.document.page(at: index)
                        ThumbnailCell(
                            page: page,
                            label: editor.document.pageLabel(at: index),
                            isSelected: selection.contains(index),
                            revision: editor.revision,
                            maxWidth: 170,
                            annotationCount: page?.annotations.filter(\.isUserAnnotation).count ?? 0
                        )
                        .padding(14)
                        .contentShape(Rectangle())
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cellWidth = $0 }
                        .overlay(alignment: .leading) { dropMarker.offset(x: -1.5).opacity(dropIndex == index ? 1 : 0) }
                        .overlay(alignment: .trailing) {
                            dropMarker.offset(x: 1.5)
                                .opacity(dropIndex == editor.pageCount && index == editor.pageCount - 1 ? 1 : 0)
                        }
                        .gesture(tapGesture(index))
                        .onDrag {
                            dragged = selection.contains(index) ? sorted : [index]
                            if !selection.contains(index) { selection = [index]; anchor = index }
                            return NSItemProvider(object: Self.dragMarker as NSString)
                        }
                        .onDrop(of: Self.dropTypes, delegate: PageDropDelegate(
                            overview: self, index: index, cellWidth: cellWidth))
                        .contextMenu {
                            Button("Open Page") { open(index) }
                            Divider()
                            Button("Insert Blank Page Before") { insertBlank(at: index) }
                            Button("Insert Blank Page After") { insertBlank(at: index + 1) }
                            Button("Insert Pages from File…") { importIndex = index + 1 }
                            Divider()
                            Button(targets(for: index).count > 1 ? "Copy Pages" : "Copy Page") {
                                copy(targets(for: index))
                            }
                            Button(Self.newDocumentTitle(pages: targets(for: index).count)) {
                                makeDocument(targets(for: index))
                            }
                            Button("Paste Before") { paste(at: index) }
                            Button("Paste After") { paste(at: index + 1) }
                            #if os(iOS)
                            if let anchor, anchor != index {
                                Button("Select Pages \(min(anchor, index) + 1)–\(max(anchor, index) + 1)") {
                                    selection = Set(min(anchor, index)...max(anchor, index))
                                }
                            }
                            #endif
                            Divider()
                            Button("Rotate Left") { editor.rotatePages(targets(for: index), by: -90) }
                            Button("Rotate Right") { editor.rotatePages(targets(for: index), by: 90) }
                            Divider()
                            Button("Delete", role: .destructive) { delete(targets(for: index)) }
                                .disabled(targets(for: index).count >= editor.pageCount)
                        }
                    }
                }
                .padding(14)
            }
            .contentMargins(.top, headerTop + Self.headerHeight, for: .scrollContent)
            .contentMargins(.top, headerTop + Self.headerHeight + 4, for: .scrollIndicators)
            // The window draws under its title bar, and a scroll view's content would
            // otherwise run up over the tab strip when scrolled.
            .clipped()
            .background(Theme.canvas)
            .onTapGesture { selection = [] }
            // Dropped past the last page (or anywhere else on the grid): at the end.
            .onDrop(of: Self.dropTypes, delegate: PageDropDelegate(overview: self, index: nil, cellWidth: cellWidth))

            header
                .padding(.horizontal, Theme.islandMargin)
                .padding(.top, headerTop)
        }
        .background(Theme.canvas)
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .onDeleteCommand { delete(Array(selection)) }
        .onCopyCommand {
            guard let data = editor.pdfData(ofPages: sorted) else { return [] }
            return [NSItemProvider(item: data as NSData, typeIdentifier: UTType.pdf.identifier)]
        }
        .onCommand(#selector(NSText.paste(_:))) { paste(at: insertionPoint) }
        .onCommand(#selector(NSText.selectAll(_:))) {
            selection = Set(0..<editor.pageCount)
        }
        .onExitCommand { editor.showsPageOverview = false }
        #endif
        .onChange(of: editor.pageCount) { _, count in selection = selection.filter { $0 < count } }
        .fileImporter(
            isPresented: Binding(get: { importIndex != nil }, set: { if !$0 { importIndex = nil } }),
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: true
        ) { result in
            let at = importIndex ?? editor.pageCount
            importIndex = nil
            switch result {
            case .success(let urls) where urls.count == 1:
                chooseRange(of: urls[0], at: at)
            case .success(let urls): insertFiles(urls, at: at)
            case .failure(let error): insertError = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } }),
            document: exported,
            contentType: .pdf,
            defaultFilename: "Untitled"
        ) { result in
            exported = nil
            if case .failure(let error) = result { insertError = error.localizedDescription }
        }
        .sheet(item: $pendingSource) { source in
            PageRangeSheet(name: source.name, pageCount: source.document.pageCount) { pages in
                pendingSource = nil
                guard let pages else { return }
                select(editor.insertPages(from: source.document, pages: pages, at: source.index))
            }
        }
        .alert("Couldn’t Insert Pages", isPresented: Binding(
            get: { insertError != nil }, set: { if !$0 { insertError = nil } })
        ) {
            Button("OK") { insertError = nil }
        } message: {
            Text(insertError ?? "")
        }
    }

    private var dropMarker: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(width: 3)
            .padding(.vertical, 6)
            .allowsHitTesting(false)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(selection.isEmpty ? "\(editor.pageCount) pages" : "\(selection.count) of \(editor.pageCount) selected")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button("Blank Page") { insertBlank(at: insertionPoint) }
                Button("Pages from File…") { importIndex = insertionPoint }
                Button("Copied Pages") { paste(at: insertionPoint) }
            } label: {
                Label("Insert", systemImage: "plus.rectangle.on.rectangle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .buttonStyle(.chrome)
            .help(selection.isEmpty ? "Insert pages at the end" : "Insert pages after the selection")

            Button { makeDocument(sorted) } label: {
                #if os(macOS)
                Label("New Document", systemImage: "doc.badge.plus")
                #else
                Label("Save as PDF", systemImage: "doc.badge.plus")
                #endif
            }
            .buttonStyle(.chrome)
            .disabled(selection.isEmpty)
            .help("A new document of the selected pages")

            Button { editor.rotatePages(sorted, by: -90) } label: {
                Label("Rotate Left", systemImage: "rotate.left")
            }
            .buttonStyle(.chrome)
            .disabled(selection.isEmpty)

            Button { editor.rotatePages(sorted, by: 90) } label: {
                Label("Rotate Right", systemImage: "rotate.right")
            }
            .buttonStyle(.chrome)
            .disabled(selection.isEmpty)

            Button { delete(sorted) } label: {
                Label("Delete", systemImage: "trash")
            }
            .buttonStyle(.chrome)
            .disabled(selection.isEmpty || selection.count >= editor.pageCount)

            Separator(vertical: true).frame(height: 16).padding(.horizontal, 6)

            Button("Done") { editor.showsPageOverview = false }
                .buttonStyle(.chrome(active: true))
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 10)
        .frame(height: Self.headerHeight)
        .island()
    }

    private static let headerHeight: CGFloat = 46
    private var headerTop: CGFloat { max(topInset, 8) }

    private var sorted: [Int] { selection.sorted() }

    /// The pages a context-menu action applies to: the selection if the page is in it.
    private func targets(for index: Int) -> [Int] {
        selection.contains(index) ? sorted : [index]
    }

    private func selectOnly(_ index: Int) {
        selection = [index]
        anchor = index
    }

    private func toggle(_ index: Int) {
        if selection.contains(index) { selection.remove(index) } else { selection.insert(index) }
        anchor = index
    }

    /// From the last page clicked to this one.
    private func extend(to index: Int) {
        guard let anchor else { return selectOnly(index) }
        selection = Set(min(anchor, index)...max(anchor, index))
    }

    private func open(_ index: Int) {
        editor.showsPageOverview = false
        editor.go(toPage: index)
    }

    /// Where the header's Insert menu puts pages: after the selection, or at the end.
    private var insertionPoint: Int { (selection.max() ?? editor.pageCount - 1) + 1 }

    private func tapGesture(_ index: Int) -> some Gesture {
        let double = TapGesture(count: 2).onEnded { open(index) }
        #if os(macOS)
        // Modifier taps as gestures of their own: reliable however the click arrives.
        return double
            .exclusively(before: TapGesture().modifiers(.shift).onEnded { extend(to: index) })
            .exclusively(before: TapGesture().modifiers(.command).onEnded { toggle(index) })
            .exclusively(before: TapGesture().onEnded { selectOnly(index) })
        #else
        return double.exclusively(before: TapGesture().onEnded { toggle(index) })
        #endif
    }

    private func select(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        selection = Set(range)
        anchor = range.lowerBound
    }

    /// Opens copies of these pages as a new, untitled document.
    private func makeDocument(_ indices: [Int]) {
        guard !indices.isEmpty, let pdf = editor.newDocument(fromPages: indices) else { return }
        #if os(macOS)
        Workspace.shared.openUntitled(pdf)
        #else
        // iOS: the system's sheet saves it as a new file, opened from the browser.
        exported = PDFFileDocument(pdf: pdf)
        #endif
    }

    private static func newDocumentTitle(pages: Int) -> String {
        #if os(macOS)
        pages > 1 ? "New Document from Pages" : "New Document from Page"
        #else
        pages > 1 ? "Save Pages as New PDF…" : "Save Page as New PDF…"
        #endif
    }

    private func copy(_ indices: [Int]) {
        if let data = editor.pdfData(ofPages: indices) { copyPDFToPasteboard(data) }
    }

    private func paste(at index: Int) {
        guard let data = pdfFromPasteboard() else {
            insertError = "There are no pages on the clipboard. Copy pages here or in another app first."
            return
        }
        do { select(try editor.insertPages(fromData: data, at: index)) }
        catch { insertError = error.localizedDescription }
    }

    /// One file chosen: asks which of its pages, if it has more than one.
    private func chooseRange(of url: URL, at index: Int) {
        do {
            let source = try EditorState.openSource(url)
            if source.pageCount > 1 {
                pendingSource = PendingSource(document: source, name: url.lastPathComponent, index: index)
            } else {
                select(editor.insertPages(from: source, pages: nil, at: index))
            }
        } catch {
            insertError = error.localizedDescription
        }
    }

    private func insertBlank(at index: Int) {
        if let inserted = editor.insertBlankPage(at: index) {
            selection = [inserted]
            anchor = inserted
        }
    }

    private func insertFiles(_ urls: [URL], at index: Int) {
        do {
            select(try editor.insertPages(fromFiles: urls, at: index))
        } catch {
            insertError = error.localizedDescription
        }
    }

    fileprivate func setDropIndex(_ index: Int?) {
        if dropIndex != index { dropIndex = index }
    }

    /// Moves the dragged pages before the page at `index`.
    fileprivate func dropDragged(at index: Int) -> Bool {
        defer { dragged = [] }
        guard !dragged.isEmpty else { return false }
        let moved = editor.movePages(dragged, to: index)
        selection = Set(moved)
        anchor = moved.first
        return true
    }

    /// Inserts the PDFs on the drag at `index`. Each is copied out first: a dropped
    /// file's representation is only there while the provider's callback runs.
    fileprivate func dropFiles(_ providers: [NSItemProvider], at index: Int) {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                if let url = await Self.copyPDF(from: provider) { urls.append(url) }
            }
            defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
            guard !urls.isEmpty else { return }
            insertFiles(urls, at: index)
        }
    }

    private static func copyPDF(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
                guard let url else { return continuation.resume(returning: nil) }
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                let copy = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// What a page dragged within the grid carries: only this grid acts on it.
    fileprivate static let dragMarker = "noteit.pages"
    fileprivate static let dropTypes: [UTType] = [.pdf, .plainText]
    fileprivate var isDraggingPages: Bool { !dragged.isEmpty }

    private func delete(_ indices: [Int]) {
        guard !indices.isEmpty, indices.count < editor.pageCount else { return }
        editor.deletePages(indices)
        selection = []
    }
}

/// Drops on a page (before or after it, by which half the pointer is over) or on the grid
/// outside the pages (`index` nil: at the end): pages dragged within the grid move there;
/// PDF files are inserted there.
private struct PageDropDelegate: DropDelegate {
    let overview: PageOverview
    let index: Int?
    let cellWidth: CGFloat

    private func target(_ info: DropInfo) -> Int {
        guard let index else { return overview.editor.pageCount }
        return info.location.x > cellWidth / 2 ? index + 1 : index
    }

    private func isFileDrop(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.pdf]) }

    func validateDrop(info: DropInfo) -> Bool {
        isFileDrop(info) || (overview.isDraggingPages && info.hasItemsConforming(to: [.plainText]))
    }

    func dropEntered(info: DropInfo) { overview.setDropIndex(target(info)) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        overview.setDropIndex(target(info))
        return DropProposal(operation: isFileDrop(info) ? .copy : .move)
    }

    func dropExited(info: DropInfo) { overview.setDropIndex(nil) }

    func performDrop(info: DropInfo) -> Bool {
        let at = target(info)
        overview.setDropIndex(nil)
        if isFileDrop(info) {
            overview.dropFiles(info.itemProviders(for: [.pdf]), at: at)
            return true
        }
        return overview.dropDragged(at: at)
    }
}

/// Which pages of a chosen PDF to insert: all, or ranges typed as in a print dialog.
private struct PageRangeSheet: View {
    let name: String
    let pageCount: Int
    /// The 0-based pages to insert, or nil when cancelled.
    let done: ([Int]?) -> Void
    @State private var text = ""

    private var pages: [Int]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? Array(0..<pageCount) : PageRange.parse(trimmed, pageCount: pageCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Insert Pages from “\(name)”")
                .font(.headline)
            Text("It has \(pageCount) pages. Leave the box empty to insert them all.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Pages", text: $text, prompt: Text("All, or e.g. 1–3, 7"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let pages { done(pages) } }
            Text(pages == nil ? "Use page numbers from 1 to \(pageCount), like 1–3, 7."
                              : "\(pages!.count) of \(pageCount) pages")
                .font(.caption)
                .foregroundStyle(pages == nil ? Color.red : .secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Insert") { done(pages) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pages == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 340)
    }
}
