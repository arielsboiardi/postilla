import SwiftUI
import PDFKit

/// One document's editing UI: bars, sidebar, the PDF, page overview and properties panel.
extension EnvironmentValues {
    /// How much of the top of the view is covered by window chrome (the Mac tab bar):
    /// pages scroll up under it, but the toolbar and sidebar start below it.
    @Entry var windowTopInset: CGFloat = 0
}

struct DocumentView: View {
    @ObservedObject var editor: EditorState
    @Environment(\.windowTopInset) private var windowTopInset
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var isLocked = false
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = SidebarSize.standard
    /// The width while the edge is being dragged (nil when not dragging).
    @State private var dragWidth: CGFloat?
    @State private var dragStartWidth: CGFloat = SidebarSize.standard
    /// The editor's full width, to keep the sidebar from crowding the page column.
    @State private var editorWidth: CGFloat = 0

    var body: some View {
        Group {
            if isLocked {
                UnlockView(document: editor.document) { isLocked = false }
            } else {
                editorBody
            }
        }
        .onAppear {
            isLocked = editor.document.isLocked
            #if DEBUG && os(macOS)
            ScreenshotSetup.apply(to: editor)
            #endif
        }
        .focusedSceneObject(editor)
    }

    /// On iPhone the side panels open as sheets instead of columns.
    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private var editorBody: some View {
        HStack(spacing: 0) {
            // The page overview is already a view of all pages, so it takes the full width.
            if showsSidebarColumn {
                // On the Mac the sidebar floats over the pages instead (`floatingSidebar`).
                #if os(iOS)
                SidebarView(editor: editor)
                    .frame(width: shownSidebarWidth)
                    .opacity(willCollapse ? 0.45 : 1)
                Separator(vertical: true)
                    .overlay { sidebarResizeHandle.frame(width: 9) }
                    .zIndex(1) // the handle reaches over the page area
                #endif
            }

            // On the Mac the toolbar floats over the pages, which scroll up underneath it.
            ZStack(alignment: .top) {
                ZStack {
                    PDFKitView(editor: editor, topInset: floatingBarHeight, extraTopScroll: extraTopScroll,
                               leftInset: Self.pagesRunUnderSidebar ? floatingSidebarWidth : 0)
                        #if os(iOS)
                        .overlay(PageAppearanceOverlay(appearance: editor.pageAppearance))
                        .overlay(CanvasOverlay(overlay: editor.overlay, editor: editor))
                        #else
                        // Selection, annotation outlines and the loupe stay with the page,
                        // under the floating sidebar and toolbar.
                        .overlay(CanvasOverlay(overlay: editor.overlay, editor: editor, parts: .pageMarks))
                        .padding(.leading, Self.pagesRunUnderSidebar ? 0 : floatingSidebarWidth)
                        #endif
                    if editor.showsPageOverview {
                        PageOverview(editor: editor, topInset: floatingBarHeight)
                    }
                }
                #if os(iOS)
                .overlay(alignment: .bottom) {
                    if editor.mode != .read && !editor.showsPageOverview {
                        AnnotatePalette(editor: editor)
                            .padding(.bottom, 20)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                #endif
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                #if os(macOS)
                Group {
                    switch BarFadeSettings.style {
                    case .none: EmptyView()
                    case .tabEdge: TabEdgeFade(appearance: editor.pageAppearance)
                    case .full: BarFade(appearance: editor.pageAppearance)
                    }
                }
                .padding(.top, windowTopInset)
                #endif
            }
            #if os(macOS)
            .overlay(alignment: .leading) {
                if showsSidebarColumn { floatingSidebar }
            }
            // Link previews, bars and the note card go above the floating sidebar, so one
            // near the page's left edge isn't hidden under it, but under the toolbar, which
            // they scroll beneath with the page. The PDF view fills this same area, so they
            // stay lined up with the page.
            .overlay {
                if !editor.showsPageOverview {
                    CanvasOverlay(overlay: editor.overlay, editor: editor, parts: .popups,
                                  topInset: floatingBarHeight)
                }
            }
            .overlay(alignment: .top) {
                TopBar(editor: editor)
                    .padding(.leading, showsSidebarColumn ? floatingSidebarWidth : Theme.islandMargin)
                    .padding(.trailing, Theme.islandMargin)
                    .padding(.top, windowTopInset)
            }
            // The format bar: the settings of the selected annotation or the active tool,
            // under the toolbar, centred over the pages.
            .overlay(alignment: .top) {
                if showsFormatBar {
                    FormatBar(editor: editor)
                        .frame(maxWidth: .infinity)
                        .padding(.leading, showsSidebarColumn ? floatingSidebarWidth : Theme.islandMargin)
                        .padding(.trailing, Theme.islandMargin)
                        .padding(.top, windowTopInset + TopBar.topPadding + FormatBar.gap
                                 + (editor.mode == .read ? TopBar.islandHeight : TopBar.openModeHeight))
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsFormatBar)
            // The page number in the bottom-right corner; Back and Forward in the
            // bottom-left one (over the pages, beside the sidebar) after a jump.
            .overlay(alignment: .bottomTrailing) {
                if !editor.showsPageOverview {
                    PagePill(editor: editor)
                        .padding(Theme.islandMargin)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !editor.showsPageOverview && editor.showsHistoryButtons {
                    HistoryBar(editor: editor)
                        .padding(.leading, showsSidebarColumn ? floatingSidebarWidth : Theme.islandMargin)
                        .padding(.bottom, Theme.islandMargin)
                        .transition(.opacity)
                }
            }
            #endif
        }
        #if os(macOS)
        // The same colour as the PDF view's own background in every page-colour mode,
        // so the canvas runs seamlessly from the pages out under the islands.
        .background(CanvasBackdrop(appearance: editor.pageAppearance))
        #else
        .background(Theme.canvas)
        #endif
        .animation(.easeOut(duration: 0.15), value: editor.mode)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            editorWidth = width
            #if os(macOS)
            editor.widthMissingForSidebar = max(0, Self.widthForSidebar - width)
            let fits = width >= Self.widthForSidebar
            if fits != editor.sidebarFits {
                withAnimation(.easeOut(duration: 0.15)) { editor.sidebarFits = fits }
            }
            #endif
        }
        // New signatures, text stamps and images, on every platform.
        .modifier(StampSheets(editor: editor))

        #if os(macOS)
        .frame(minWidth: SidebarSize.minimumPageColumn, minHeight: 520)
        #else
        .toolbar { TouchToolbar(editor: editor) }
        .animation(.snappy(duration: 0.3), value: editor.mode)
        .sheet(isPresented: compactBinding(\.showsSidebar)) {
            SidebarView(editor: editor) { editor.showsSidebar = false }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $editor.showsDocumentInfo) {
            NavigationStack {
                DocumentInfoView(editor: editor)
                    .navigationTitle("Document Info")
                    .toolbar { Button("Done") { editor.showsDocumentInfo = false } }
            }
        }
        #endif
    }

    // MARK: Sidebar resizing

    /// Dragged narrower than this, the sidebar closes when let go.
    private var willCollapse: Bool { (dragWidth ?? sidebarWidth) < SidebarSize.collapseBelow }

    /// As wide as the user likes, short of squeezing the page column (and the toolbar
    /// floating over it) below `SidebarSize.minimumPageColumn`.
    private var maximumSidebarWidth: CGFloat {
        guard editorWidth > 0 else { return SidebarSize.maximum }
        let room = editorWidth - SidebarSize.minimumPageColumn - 2 * Theme.islandMargin
        return max(SidebarSize.minimum, min(SidebarSize.maximum, room))
    }

    private var shownSidebarWidth: CGFloat {
        let width = dragWidth ?? sidebarWidth
        return min(max(width, SidebarSize.minimum), maximumSidebarWidth)
    }

    #if os(macOS)
    /// The sidebar as a full-height pane floating over the left of the pages, beside the
    /// toolbar: an island like the toolbar's, in the same colour. The gap to its right is
    /// the resize handle.
    private var floatingSidebar: some View {
        HStack(spacing: 0) {
            SidebarView(editor: editor)
                .frame(width: shownSidebarWidth)
                .island(cornerRadius: 14)
                .opacity(willCollapse ? 0.45 : 1)
                .padding(.leading, Theme.islandMargin)
                .padding(.top, windowTopInset + TopBar.topPadding)
                .padding(.bottom, Theme.islandMargin)
            sidebarResizeHandle
                .frame(width: Theme.islandMargin)
        }
    }
    #endif

    /// Whether the pages sit beside the sidebar by an inset of the PDF view, and scroll
    /// sideways under it when zoomed in. Before macOS 27, PDFKit fits pages to a left
    /// inset but doesn't move them by it, so they'd start under the sidebar: there the
    /// PDF view itself starts beside the sidebar instead.
    private static var pagesRunUnderSidebar: Bool {
        #if os(macOS)
        if #available(macOS 27, *) { return true }
        return false
        #else
        return true
        #endif
    }

    /// How much of the pages' left side the floating sidebar covers (none when hidden,
    /// and none on iOS, where the sidebar is a column of its own).
    private var floatingSidebarWidth: CGFloat {
        #if os(macOS)
        showsSidebarColumn ? Theme.islandMargin + shownSidebarWidth + Theme.islandMargin : 0
        #else
        0
        #endif
    }

    /// The height of the toolbar that floats over the top of the pages (none on iOS). The
    /// format bar floats over them like an annotation's bar: the pages don't move when it
    /// comes and goes with the tool.
    private var floatingBarHeight: CGFloat {
        #if os(macOS)
        windowTopInset + TopBar.height
        #else
        0
        #endif
    }

    /// How far below `floatingBarHeight` the toolbar's open mode and the format bar hang.
    /// With a mode open the format bar's room is always there, so that pages scrolled into
    /// it don't jump as tools change.
    private var extraTopScroll: CGFloat {
        #if os(macOS)
        var extra: CGFloat = editor.mode == .read ? 0 : TopBar.openModeHeight - TopBar.islandHeight
        if editor.mode != .read || showsFormatBar { extra += FormatBar.gap + FormatBar.height }
        return extra
        #else
        return 0
        #endif
    }

    /// For a line, an area or a text box: the active tool in Annotate mode, or the
    /// selected one (in View mode too: the Hand can select them).
    private var showsFormatBar: Bool {
        guard !editor.showsPageOverview, editor.mode != .read || editor.selectedAnnotation != nil else {
            return false
        }
        return FormatTarget(editor: editor).hasFormatBar
    }

    private var showsSidebarColumn: Bool {
        editor.showsSidebar && editor.sidebarFits && !isCompact && !editor.showsPageOverview
    }

    /// The window width the sidebar needs: its narrowest beside the narrowest page column.
    private static let widthForSidebar = Theme.islandMargin + SidebarSize.minimum + Theme.islandMargin
        + SidebarSize.minimumPageColumn

    /// An invisible strip at the sidebar's edge: drag to resize, or narrow it right down to close it.
    private var sidebarResizeHandle: some View {
        Color.clear
            .contentShape(Rectangle())
            #if os(macOS)
            .pointerStyle(.columnResize)
            #endif
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragWidth == nil { dragStartWidth = shownSidebarWidth }
                        dragWidth = dragStartWidth + value.translation.width
                    }
                    .onEnded { _ in
                        if willCollapse {
                            // Closed, and back to the standard width for next time.
                            editor.showsSidebar = false
                            sidebarWidth = SidebarSize.standard
                        } else {
                            sidebarWidth = shownSidebarWidth
                        }
                        dragWidth = nil
                    }
            )
            .onTapGesture(count: 2) { sidebarWidth = SidebarSize.standard }
            .help("Drag to resize the sidebar; drag it narrow to close it")
    }

    #if os(iOS)
    private func compactBinding(_ keyPath: ReferenceWritableKeyPath<EditorState, Bool>) -> Binding<Bool> {
        Binding(
            get: { isCompact && editor[keyPath: keyPath] },
            set: { editor[keyPath: keyPath] = $0 }
        )
    }
    #endif
}

private enum SidebarSize {
    static let minimum: CGFloat = 196
    /// Opens at its narrowest.
    static let standard: CGFloat = minimum
    static let maximum: CGFloat = 520
    static let collapseBelow: CGFloat = 130
    /// The narrowest page column, and so the narrowest window: room for the tightest
    /// toolbar with a mode's tools open.
    static let minimumPageColumn: CGFloat = 560
}

/// Shown for password-protected PDFs until they are unlocked.
private struct UnlockView: View {
    let document: PDFDocument
    let onUnlock: () -> Void
    @State private var password = ""
    @State private var failed = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.doc")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("This document is password protected")
                .font(.headline)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .onSubmit(unlock)
            if failed {
                Text("Incorrect password").foregroundStyle(.red).font(.callout)
            }
            Button("Unlock", action: unlock)
                .keyboardShortcut(.defaultAction)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
    }

    private func unlock() {
        if document.unlock(withPassword: password) {
            onUnlock()
        } else {
            failed = true
        }
    }
}

#if os(iOS)
/// iOS: a document opened from the system document browser.
struct DocumentScreen: View {
    @StateObject private var editor: EditorState
    @Environment(\.undoManager) private var undoManager

    init(document: PDFFileDocument) {
        _editor = StateObject(wrappedValue: EditorState(document: document.pdf))
    }

    var body: some View {
        DocumentView(editor: editor)
            .onAppear { editor.undoManager = undoManager }
            .onChange(of: undoManager) { _, newValue in editor.undoManager = newValue }
    }
}
#endif

#if os(macOS)
/// The canvas behind the pages and the islands, in the current page colours
/// (`PageAppearanceFilters.canvasColor`). The PDF view draws no background of its own,
/// so this is also what shows around and between pages.
struct CanvasBackdrop: NSViewRepresentable {
    let appearance: PageAppearance

    func makeNSView(context: Context) -> BackdropView {
        let view = BackdropView()
        view.pageAppearance = appearance
        return view
    }

    func updateNSView(_ view: BackdropView, context: Context) {
        view.pageAppearance = appearance
    }

    final class BackdropView: NSView {
        private let fill = CALayer()

        var pageAppearance: PageAppearance = .normal {
            didSet {
                guard pageAppearance != oldValue else { return }
                applyAppearance()
            }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(fill)
            applyAppearance()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fill.frame = bounds
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateFillColor()
        }

        /// Clicks go through to the views on top.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func applyAppearance() {
            updateFillColor()
        }

        private func updateFillColor() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                fill.backgroundColor = PageAppearanceFilters.canvasColor(for: pageAppearance).cgColor
            }
            CATransaction.commit()
        }
    }
}
#endif

#if DEBUG && os(macOS)
/// For screenshots in CI (`.github/scripts/screenshots.sh`): launch arguments that open
/// the document in a given state, as `-ScreenshotMode annotate -ScreenshotWidth 800`.
/// Arguments live in UserDefaults' argument domain, so nothing is saved. Debug builds only.
private enum ScreenshotSetup {
    static func apply(to editor: EditorState) {
        let defaults = UserDefaults.standard
        let mode = defaults.string(forKey: "ScreenshotMode")
        let width = defaults.double(forKey: "ScreenshotWidth")
        guard mode != nil || width > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if width > 0, let window = editor.pdfView?.window {
                var frame = window.frame
                frame.size.width = width
                window.setFrame(frame, display: true)
            }
            switch mode {
            case "annotate": editor.mode = .annotate
            case "sign": editor.mode = .sign
            default: break
            }
        }
    }
}
#endif
