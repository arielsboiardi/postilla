#if os(macOS)
import SwiftUI

/// The window's title bar: window buttons, a small Home tab, document tabs, and "+".
struct TabBar: View {
    @ObservedObject var workspace: Workspace

    /// Matches the height of a `.unified` title bar (set by `WindowConfigurator`), so the
    /// window buttons sit centred in it. (macOS offers 40 pt with `.unifiedCompact`.)
    static let height: CGFloat = 52
    /// Tabs sit on the bottom edge of the bar, so the selected one joins the canvas below.
    static let tabHeight: CGFloat = height - 8
    /// Tab contents sit this far above the tab's bottom edge, so they line up with the
    /// window buttons in the middle of the bar.
    static let contentLift: CGFloat = height - tabHeight
    /// The height a tab's contents are centred in.
    static let contentHeight: CGFloat = tabHeight - contentLift
    /// Room for the close / minimise / zoom buttons. In a `.unified` title bar they span
    /// 19–79 pt from the window's left edge; this leaves a gap after them like the one
    /// before, plus room for the selected tab's flare.
    private let windowButtonsWidth: CGFloat = 104
    /// In full screen the window buttons are hidden (they slide in with the menu bar,
    /// over the bar), so the tabs start near the edge.
    private let fullScreenLeading: CGFloat = 12
    @State private var isFullScreen = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Color.clear.frame(width: isFullScreen ? fullScreenLeading : windowButtonsWidth, height: 1)

            HomeTab(isSelected: workspace.selection == .home) {
                workspace.selection = .home
            }

            ForEach(Array(workspace.documents.enumerated()), id: \.element.id) { index, document in
                // No divider next to the selected tab: it flares into the canvas there.
                Separator(vertical: true)
                    .frame(height: 16)
                    .padding(.bottom, Self.contentLift + (Self.contentHeight - 16) / 2)
                    .opacity(isSelected(at: index) || isSelected(at: index - 1) ? 0 : 1)
                DocumentTab(
                    document: document,
                    isSelected: workspace.selection == .document(document.id),
                    select: { workspace.select(document) },
                    close: { workspace.close(document) }
                )
            }

            Button {
                workspace.showOpenPanel()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.chrome)
            .help("Open… (⌘O)")
            .padding(.leading, 4)
            .frame(height: Self.contentHeight)
            .padding(.bottom, Self.contentLift)

            Spacer(minLength: 40)
        }
        .frame(height: Self.height, alignment: .bottom)
        .background {
            // Empty areas move the window and double-click to zoom, like a title bar.
            // A shade off the canvas, so the selected tab (in the canvas colour) stands
            // out and runs into the page area below. Slightly see-through, over a blur
            // of the pages scrolling up underneath, like the floating islands.
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Theme.tabStrip.opacity(Theme.tabStripOpacity)
            }
                .gesture(WindowDragGesture())
                .onTapGesture(count: 2) { NSApp.keyWindow?.zoom(nil) }
        }
        .background(FullScreenReader(isFullScreen: $isFullScreen))
    }

    /// Whether the tab at `index` among the documents (-1 is Home) is selected.
    private func isSelected(at index: Int) -> Bool {
        guard index >= 0 else { return workspace.selection == .home }
        return workspace.selection == .document(workspace.documents[index].id)
    }
}

private struct HomeTab: View {
    let isSelected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            Image(systemName: "books.vertical")
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .frame(width: 44, height: TabBar.contentHeight)
                .padding(.bottom, TabBar.contentLift)
                .background(TabShape(isSelected: isSelected, hovering: hovering))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Home (⇧⌘H)")
    }
}

private struct DocumentTab: View {
    @ObservedObject var document: OpenDocument
    let isSelected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(document.title)
                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 2)
            closeButton
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(minWidth: 100, maxWidth: 220, minHeight: TabBar.contentHeight, maxHeight: TabBar.contentHeight)
        .padding(.bottom, TabBar.contentLift)
        .background(TabShape(isSelected: isSelected, hovering: hovering))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .help(document.saveError.map { "Couldn't save: \($0)" } ?? helpText)
        .contextMenu {
            Button("Close Tab", action: close)
            Button("Show in Finder") {
                if let url = document.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .disabled(document.isUntitled)
        }
    }

    private var helpText: String {
        guard let url = document.url else { return "Not saved yet: Save (⌘S) asks where to put it." }
        guard document.protectsSignatures else { return url.path }
        return url.path + "\nDigitally signed: changes are saved only when you choose Save (⌘S)."
    }

    /// × on hover; a dot while there are unsaved changes; a warning if saving failed.
    @ViewBuilder
    private var closeButton: some View {
        ZStack {
            if hovering || isSelected && !document.hasUnsavedChanges && document.saveError == nil {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(TabCloseButtonStyle())
                .help("Close Tab (⌘W)")
            } else if document.saveError != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            } else if document.hasUnsavedChanges {
                Circle().fill(Color.secondary).frame(width: 6, height: 6)
            }
        }
        .frame(width: TabCloseButtonStyle.size, height: TabCloseButtonStyle.size)
    }
}

/// The tab's ×: its hover and press highlight is exactly the button's own square, so it
/// stays inside the tab (the toolbar's chrome style pads outwards and spilled over the edge).
private struct TabCloseButtonStyle: ButtonStyle {
    static let size: CGFloat = 18

    func makeBody(configuration: Configuration) -> some View {
        CloseButtonBody(configuration: configuration)
    }

    private struct CloseButtonBody: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(Color.primary)
                .frame(width: TabCloseButtonStyle.size, height: TabCloseButtonStyle.size)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(configuration.isPressed ? Theme.pressed : hovering ? Theme.hover : .clear)
                )
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// The selected tab is cut from the canvas: the canvas colour, rounded at the top and
/// flaring out at the bottom into the page area. Other tabs show the same shape, faintly,
/// on hover.
private struct TabShape: View {
    let isSelected: Bool
    let hovering: Bool

    var body: some View {
        SelectedTabShape(flare: SelectedTabShape.flare)
            .fill(isSelected ? Theme.canvas : hovering ? Theme.canvas.opacity(Self.hoverOpacity) : .clear)
            // The flares reach past the tab's own frame.
            .padding(.horizontal, -SelectedTabShape.flare)
    }

    /// How strongly a hovered tab shows the canvas colour (the selected tab is 1).
    static let hoverOpacity: Double = 0.45
}

/// A browser-style tab: rounded top corners and concave bottom corners that curve out
/// into the surface below, so the tab and the canvas read as one piece.
private struct SelectedTabShape: Shape {
    static let flare: CGFloat = 6
    var flare: CGFloat
    var radius: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        let f = flare, r = radius
        let left = rect.minX + f, right = rect.maxX - f
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - f), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: left, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: left + r, y: rect.minY), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: right - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.minY + r), control: CGPoint(x: right, y: rect.minY))
        path.addLine(to: CGPoint(x: right, y: rect.maxY - f))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: right, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Reports whether the bar's window is in full screen.
private struct FullScreenReader: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> ReaderView { ReaderView(isFullScreen: $isFullScreen) }
    func updateNSView(_ view: ReaderView, context: Context) { view.isFullScreen = $isFullScreen }

    final class ReaderView: NSView {
        var isFullScreen: Binding<Bool>
        private var observers: [NSObjectProtocol] = []

        init(isFullScreen: Binding<Bool>) {
            self.isFullScreen = isFullScreen
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            report(window.styleMask.contains(.fullScreen))
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    self?.report(true)
                },
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    self?.report(false)
                },
            ]
        }

        private func report(_ value: Bool) {
            guard isFullScreen.wrappedValue != value else { return }
            DispatchQueue.main.async { [isFullScreen] in isFullScreen.wrappedValue = value }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Makes the title bar transparent and the content run underneath it, so the tab bar
/// can sit in the title bar. An empty `.unified` toolbar sets its height (52 pt).
///
/// SwiftUI re-applies its own window styling after the window appears (and at other
/// times), which can turn the title bar opaque again and hide the tabs underneath it.
/// So the settings are re-applied whenever they change, not just once.
///
/// In full screen macOS draws the title bar and toolbar as an opaque strip of their own,
/// which would cover the tab bar: there the window has no toolbar, and the tab bar sits
/// at the top of the screen.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfiguratorView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ConfiguratorView)?.configure()
    }

    final class ConfiguratorView: NSView {
        private var observations: [NSKeyValueObservation] = []
        private var fullScreenObservers: [NSObjectProtocol] = []
        /// From the start of entering full screen until it has been left.
        private var inFullScreen = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observations = []
            fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
            fullScreenObservers = []
            guard let window else { return }
            inFullScreen = window.styleMask.contains(.fullScreen)
            configure()
            let center = NotificationCenter.default
            fullScreenObservers = [
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    self?.inFullScreen = true
                    self?.configure()
                },
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    self?.inFullScreen = false
                    self?.configure()
                },
            ]
            observations = [
                window.observe(\.titlebarAppearsTransparent) { [weak self] window, _ in
                    if !window.titlebarAppearsTransparent { DispatchQueue.main.async { self?.configure() } }
                },
                window.observe(\.styleMask) { [weak self] window, _ in
                    if !window.styleMask.contains(.fullSizeContentView) { DispatchQueue.main.async { self?.configure() } }
                },
                window.observe(\.toolbar) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.configure() }
                },
            ]
        }

        func configure() {
            guard let window else { return }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
            if inFullScreen {
                if window.toolbar != nil { window.toolbar = nil }
            } else if window.toolbar == nil {
                window.toolbar = NSToolbar(identifier: "PostillaMainWindow")
            }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
            if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
            window.tabbingMode = .disallowed
        }

        deinit { fullScreenObservers.forEach(NotificationCenter.default.removeObserver) }
    }
}
#endif
