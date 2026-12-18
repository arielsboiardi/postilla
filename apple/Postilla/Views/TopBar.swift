import SwiftUI

/// The main bar, as three islands floating on the canvas: the sidebar, page layout,
/// Overview and the Hand on the left; the Annotate and Fill & Sign tabs in the middle (the
/// open one's tools under them); page colours, the loupe and zoom on the right, the side
/// islands as wide as each other. The page
/// number floats in the bottom-right corner (`PagePill`), Back and Forward in the
/// bottom-left one after a jump (`HistoryBar`).
///
/// The islands never overlap. As the space narrows the middle one first slides off centre,
/// then the bar drops to tighter versions (tighter tool buttons, no Overview button).
struct TopBar: View {
    @ObservedObject var editor: EditorState

    static let islandHeight: CGFloat = 44
    /// The middle island with a mode open: the tabs over its tools. It hangs below the
    /// others, over the pages, like the format bar.
    static let openModeHeight: CGFloat = 72
    /// Room between an island's edge and its first and last controls.
    static let islandInset: CGFloat = 10
    static let topPadding: CGFloat = 12
    static let bottomPadding: CGFloat = 12
    /// The whole bar, islands and the space around them (the middle island closed).
    static let height = topPadding + islandHeight + bottomPadding

    /// How many buttons the side islands keep, for the width there is.
    @State private var density = BarDensity.regular

    var body: some View {
        // A hidden copy picks the density (`ViewThatFits` swaps whole views, with no
        // animation between them); the bar shown changes with the middle island, so
        // opening or closing a mode moves the side islands smoothly too.
        bar(density)
            .animation(.snappy(duration: 0.2), value: density)
            .background {
                ViewThatFits(in: .horizontal) {
                    bar(.regular).preference(key: BarDensityKey.self, value: .regular)
                    bar(.compact).preference(key: BarDensityKey.self, value: .compact)
                    bar(.tight).preference(key: BarDensityKey.self, value: .tight)
                }
                .hidden()
                .accessibilityHidden(true)
            }
            .onPreferenceChange(BarDensityKey.self) { density = $0 }
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.bottomPadding)
    }

    private func bar(_ density: BarDensity) -> some View {
        FloatingBarLayout(spacing: Theme.islandMargin) {
            HStack(spacing: 4) {
                Button {
                    editor.toggleSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.chrome(active: editor.showsSidebar && editor.sidebarFits && !editor.showsPageOverview))
                .disabled(editor.showsPageOverview)
                .help("Sidebar")

                if density.showsPageViews {
                    // The sidebar is the window's; what follows is how the pages are shown.
                    Separator(vertical: true)
                        .frame(height: 16)
                        .padding(.horizontal, 3)
                }

                if density == .regular {
                    PageLayoutButton(editor: editor)
                }

                if density.showsPageViews {
                    Button {
                        editor.showsPageOverview.toggle()
                    } label: {
                        Image(systemName: "square.grid.2x2")
                    }
                    .buttonStyle(.chrome(active: editor.showsPageOverview))
                    .help("Page Overview")
                }

                Separator(vertical: true)
                    .frame(height: 16)
                    .padding(.horizontal, 3)
                HandButton(editor: editor)
            }
            .padding(.horizontal, Self.islandInset)
            .frame(height: Self.islandHeight)
            .fixedSize()
            .frame(maxWidth: .infinity)
            .island()

            ModeTabs(editor: editor)
                .environment(\.chromeButtonPadding, density == .tight ? 5 : 7)
                .frame(height: editor.mode == .read ? Self.islandHeight : Self.openModeHeight)
                .fixedSize()
                .island()

            ReadingTools(editor: editor, density: density)
                .padding(.horizontal, Self.islandInset)
                .frame(height: Self.islandHeight)
                .fixedSize()
                .frame(maxWidth: .infinity)
                .island()
        }
        .environment(\.chromeButtonPadding, density == .tight ? 5 : 7)
    }
}

/// As the window narrows, the side islands give up a button each, in step so they stay
/// alike: first page layout and the loupe, then Overview and page colours. All of them
/// stay in the View menu, with their shortcuts.
enum BarDensity: Int, Comparable {
    case regular, compact, tight

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Overview on the left, page colours on the right.
    var showsPageViews: Bool { self != .tight }
}

/// The density the hidden measuring bar fitted. Views that say nothing count as the
/// default, regular, so the tightest one heard wins.
private struct BarDensityKey: PreferenceKey {
    static let defaultValue = BarDensity.regular
    static func reduce(value: inout BarDensity, nextValue: () -> BarDensity) { value = max(value, nextValue()) }
}

/// Left, middle and right islands: the middle one centred when there is room, otherwise
/// moved over just far enough not to touch its neighbours.
private struct FloatingBarLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        if sizes.count == 3 {
            let side = max(sizes[0].width, sizes[2].width)
            sizes[0].width = side
            sizes[2].width = side
        }
        let ideal = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(subviews.count - 1, 0))
        // With no width proposed (as `ViewThatFits` asks), report the width it needs.
        return CGSize(width: proposal.width ?? ideal, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        var sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        // The side islands as wide as each other, so the middle one sits evenly.
        let side = max(sizes[0].width, sizes[2].width)
        sizes[0].width = side
        sizes[2].width = side
        let (left, middle, right) = (sizes[0], sizes[1], sizes[2])
        // Lined up at the top: the middle island grows downwards when a mode is open.
        let y = bounds.minY
        subviews[0].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(left))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: y), anchor: .topTrailing, proposal: ProposedViewSize(right))
        let earliest = bounds.minX + left.width + spacing
        let latest = bounds.maxX - right.width - spacing - middle.width
        let centred = bounds.midX - middle.width / 2
        // Centred in the window while there's room; as the window narrows, it slides to
        // the middle of the space between the side islands, so the gaps stay even
        // instead of one island pressing against it.
        let between = (earliest + latest) / 2
        let room = min(centred - earliest, latest - centred)
        let t = min(max(room / 40, 0), 1)
        let x = max(earliest, between + t * (centred - between))
        subviews[1].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(middle))
    }
}

/// Annotate and Fill & Sign as tabs. Clicking one opens its tools in a row under the
/// tabs; clicking the open one closes it again, back to reading.
private struct ModeTabs: View {
    @ObservedObject var editor: EditorState
    @Namespace private var tab

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                ForEach([EditorMode.annotate, .sign]) { mode in
                    let selected = editor.mode == mode
                    Button {
                        editor.mode = selected ? .read : mode
                    } label: {
                        Label(mode.title, systemImage: mode.systemImage)
                    }
                    .buttonStyle(ModeButtonStyle(selected: selected))
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Theme.hover)
                                .matchedGeometryEffect(id: "tab", in: tab)
                        }
                    }
                    .help(mode == .annotate ? "Annotate: highlight, mark up and draw (⇧⌘A)"
                                            : "Fill & Sign: fill in forms, sign and stamp")
                }
            }

            if editor.mode != .read {
                Group {
                    switch editor.mode {
                    case .read: EmptyView()
                    case .annotate: AnnotateTools(editor: editor)
                    case .sign: SignTools(editor: editor)
                    }
                }
                .frame(height: 32)
                .id(editor.mode)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .animation(.snappy(duration: 0.2), value: editor.mode)
    }
}

private struct ModeButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .imageScale(.small)
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The Hand, on and off. Off, the pointer is Select (the default); in Annotate and
/// Fill & Sign, turning it on puts the tool down and leaves the mode open.
private struct HandButton: View {
    @ObservedObject var editor: EditorState
    @AppStorage(ReadingSettings.handSelectsTextKey) private var handSelectsText = true
    @AppStorage(ReadingSettings.handSelectsAnnotationsKey) private var handSelectsAnnotations = false

    var body: some View {
        SplitToolButton(systemImage: "hand.raised", isActive: editor.tool == .hand,
                        help: "Hand: drag to move the page; click again for Select") {
            editor.toggle(editor.tool == .hand ? .select : .hand)
        } menu: {
            DropMenuRow("Select Text Under the Pointer", checked: handSelectsText) { handSelectsText.toggle() }
            DropMenuRow("Select Annotations", checked: handSelectsAnnotations) { handSelectsAnnotations.toggle() }
        }
    }
}

/// Page colours and the loupe (click toggles, ▾ opens the options), then zoom. Always
/// there, whatever mode is open.
private struct ReadingTools: View {
    @ObservedObject var editor: EditorState
    var density: BarDensity = .regular

    var body: some View {
        HStack(spacing: 3) {
            #if os(macOS)
            if density.showsPageViews {
                PageColoursButton(editor: editor)
            }

            if density == .regular {
            SplitToolButton(systemImage: "plus.magnifyingglass", isActive: editor.showsLoupe,
                            help: "Loupe: magnify around the pointer (⌃⌘L)") {
                editor.showsLoupe.toggle()
            } menu: {
                DropMenuRow("Show Loupe", checked: editor.showsLoupe) { editor.showsLoupe.toggle() }
                DropMenuDivider()
                DropMenuHeader("Shape")
                ForEach(LoupeShape.allCases) { shape in
                    DropMenuRow(shape.title, systemImage: shape.systemImage, checked: editor.loupeShape == shape) {
                        editor.loupeShape = shape
                    }
                }
                DropMenuHeader("Magnification")
                ForEach(ReadingSettings.magnifications, id: \.self) { value in
                    DropMenuRow(value.formatted(.number.precision(.fractionLength(0...1))) + "×",
                                  checked: editor.loupeMagnification == value) {
                        editor.loupeMagnification = value
                    }
                }
            }
            }

            if density.showsPageViews {
                Separator(vertical: true)
                    .frame(height: 16)
                    .padding(.horizontal, 3)
            }
            #endif
            ZoomControl(editor: editor)
        }
    }
}

/// A tool button with a small ▾ that opens its options.
private struct SplitToolButton<MenuContent: View>: View {
    let systemImage: String
    let isActive: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuContent

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) { Image(symbol: systemImage).frame(width: 20) }
                .buttonStyle(.chrome(active: isActive))
                .help(help)
            DropMenuButton(help: "Options", horizontalPadding: 2) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 9, height: 20)
            } content: {
                menu()
            }
        }
    }
}

/// Annotate mode: the annotation tools and the colour, of the selected annotation or the
/// active tool. A line's, an area's or a text box's other settings are in the format bar
/// below.
private struct AnnotateTools: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        HStack(spacing: 3) {
            ForEach(AnnotationTool.annotateTools) { tool in
                if tool == .ink {
                    // The Pen draws freehand or places the points of a smooth line.
                    SplitToolButton(systemImage: editor.penStroke.systemImage, isActive: editor.tool == .ink,
                                    help: "\(help(for: tool)): \(editor.penStroke.help)") {
                        editor.toggle(.ink)
                    } menu: {
                        ForEach(PenStroke.allCases) { stroke in
                            DropMenuRow(stroke.title, systemImage: stroke.systemImage,
                                          checked: editor.penStroke == stroke) {
                                editor.penStroke = stroke
                            }
                        }
                    }
                } else if tool == .underline || tool == .strikeOut {
                    // Underline (straight or squiggly) and Proofreading (strike out,
                    // replace, insert): their kinds are in the format bar below.
                    let image = tool == .underline ? editor.underlineStyle.systemImage : editor.textEdit.systemImage
                    let title = tool == .underline ? editor.underlineStyle.title : editor.textEdit.title
                    Button { editor.toggle(tool) } label: { Image(symbol: image).frame(width: 20) }
                        .buttonStyle(.chrome(active: editor.tool == tool))
                        .help(help(for: tool, title: title))
                } else {
                    // The Area tool shows whether it draws an outline, a fill or both.
                    let image = tool == .area ? editor.style(for: .area).areaSystemImage : tool.systemImage
                    Button { editor.toggle(tool) } label: { Image(systemName: image).frame(width: 20) }
                        .buttonStyle(.chrome(active: editor.tool == tool))
                        .help(help(for: tool))
                }
            }

            // Stamps and signatures keep their own colours.
            if FormatTarget(editor: editor).annotation?.isStamp != true {
                ColourButton(editor: editor)
            }
        }
    }

    private func help(for tool: AnnotationTool, title: String? = nil) -> String {
        let title = title ?? tool.title
        return tool.shortcut.map { "\(title) (⌃⌘\($0.character))" } ?? title
    }
}

/// Fill & Sign mode: text, signature, date, tick, cross, stamp and image. The ▾ of the
/// Signature, Date, Stamp and Image tools picks what they place. With none picked, a click
/// fills in form fields (as with the other modes' Select).
private struct SignTools: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        HStack(spacing: 3) {
            ForEach(AnnotationTool.signTools) { tool in
                switch tool {
                case .signature:
                    SplitToolButton(systemImage: tool.systemImage, isActive: editor.tool == tool,
                                    help: "\(help(for: tool)): click to place your signature") {
                        editor.toggle(tool)
                    } menu: {
                        SignatureMenu(editor: editor)
                    }
                case .date:
                    SplitToolButton(systemImage: tool.systemImage, isActive: editor.tool == tool,
                                    help: "Date: click to write today's date") {
                        editor.toggle(tool)
                    } menu: {
                        DateMenu(editor: editor)
                    }
                case .stamp:
                    SplitToolButton(systemImage: tool.systemImage, isActive: editor.tool == tool,
                                    help: "\(help(for: tool)): click to place a stamp") {
                        editor.toggle(tool)
                    } menu: {
                        StampMenu(editor: editor)
                    }
                case .image:
                    SplitToolButton(systemImage: tool.systemImage, isActive: editor.tool == tool,
                                    help: "Image: click to place a picture") {
                        editor.toggle(tool)
                    } menu: {
                        ImageMenu(editor: editor)
                    }
                default:
                    Button { editor.toggle(tool) } label: { Image(symbol: tool.systemImage).frame(width: 20) }
                        .buttonStyle(.chrome(active: editor.tool == tool))
                        .help(tool == .formText ? "Text: click to type anywhere on the page"
                              : "\(tool.title): click to mark a box")
                }
            }

            // Text and the date have a colour; signatures, stamps, marks and images keep
            // their own.
            if FormatTarget(editor: editor).kind == .text {
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)
                ColourButton(editor: editor)
            }
        }
    }

    private func help(for tool: AnnotationTool) -> String {
        tool.shortcut.map { "\(tool.title) (⌃⌘\($0.character))" } ?? tool.title
    }
}

/// The colour swatch of the selected annotation or the active tool; a click opens the
/// colours.
private struct ColourButton: View {
    @ObservedObject var editor: EditorState
    @State private var showsColour = false

    var body: some View {
        let target = FormatTarget(editor: editor)
        Button { showsColour.toggle() } label: {
            Circle()
                .fill(Color(ColourPopover.colour(of: target, editor: editor).withAlphaComponent(1)))
                .overlay(Circle().stroke(Color.primary.opacity(0.2), lineWidth: 0.5))
                .frame(width: 14, height: 14)
                .frame(width: 20)
        }
        .buttonStyle(.chrome(active: showsColour))
        .help("Colour")
        .dropDown(isPresented: $showsColour) {
            ColourPopover(editor: editor)
        }
    }
}

/// The colour of the selected annotation or the active tool. Marks and notes have no line
/// style: their opacity is part of the colour. Text has none; its colours are dark ones.
private struct ColourPopover: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        let _ = editor.revision
        let target = FormatTarget(editor: editor)
        let allowsOpacity = target.kind == .markup || target.kind == .note
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(target.kind == .text ? "Text colour"
                         : "\(target.annotation?.displayName ?? editor.title(for: target.tool)) colour")
            ColorDots(selection: Self.colour(of: target, editor: editor), size: 18, allowsOpacity: allowsOpacity,
                      presets: target.kind == .text ? ColorPreset.text : ColorPreset.markup) { picked in
                let opaque = picked.withAlphaComponent(1)
                if target.kind == .text {
                    editor.applyStyle(to: target, actionName: "Change Text Colour",
                                      annotation: { $0.fontColor = opaque }, tool: { $0.color = opaque })
                    return
                }
                editor.applyStyle(to: target, actionName: "Change Colour", annotation: { annotation in
                    annotation.setColor(opaque)
                    if allowsOpacity { annotation.setOpacity(picked.alphaValue) }
                }, tool: { style in
                    style.color = opaque
                    if allowsOpacity { style.opacity = Double(picked.alphaValue) }
                    // Without an outline, the fill is all there is to colour.
                    if target.tool == .area && !style.outline { style.fillColor = nil }
                })
            }
        }
        .padding(14)
    }

    /// The colour shown: with its opacity for marks and notes.
    static func colour(of target: FormatTarget, editor: EditorState) -> PlatformColor {
        let allowsOpacity = target.kind == .markup || target.kind == .note
        if let annotation = target.annotation {
            if annotation.isTextBox { return annotation.textColor }
            return allowsOpacity ? annotation.color : annotation.color.withAlphaComponent(1)
        }
        let style = editor.style(for: target.styleTool)
        return allowsOpacity ? style.platformColor : style.color
    }
}

/// Back and Forward: to the pages left by jumps (links, outline, thumbnails, search).
/// Back and Forward, in the bottom-left corner: shown after a jump, until reading goes
/// on (⌘[ and ⌘] work all the time).
struct HistoryBar: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        HStack(spacing: 2) {
            Button { editor.goBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.chrome)
                .disabled(!editor.canGoBack)
                .help("Back (⌘[)")
            Button { editor.goForward() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.chrome)
                .disabled(!editor.canGoForward)
                .help("Forward (⌘])")
        }
        .environment(\.chromeButtonPadding, 6)
        .padding(.horizontal, 6)
        .frame(height: TopBar.islandHeight)
        .fixedSize()
        .island()
    }
}

/// The page number as a narrow island in the bottom-right corner (the same as the
/// others, standing up): previous page, the
/// editable number over the page count, next page. When the pages reach under it (zoomed
/// in), it fades away, coming back on a page change or under the pointer.
struct PagePill: View {
    @ObservedObject var editor: EditorState
    @State private var text = ""
    @State private var hovering = false
    @State private var hoveringNumber = false
    @State private var justTurned = false
    @State private var hideWork: DispatchWorkItem?
    @FocusState private var focused: Bool
    /// A page number being typed: the field holds another number than the page shown. Not
    /// the field's focus: macOS gives the window's first field the focus at launch without
    /// SwiftUI knowing, so the focus state can't be trusted, and the pill would never step
    /// aside anyway.
    private var typing: Bool { text != shownLabel }
    private var shownLabel: String { editor.document.pageLabel(at: editor.currentPageIndex) }
    /// Clicked into to type: the focus came with the pointer on the number. (The focus
    /// macOS hands the field at launch comes without it.)
    @State private var editing = false
    private var shows: Bool { !editor.pagesUnderPagePill || hovering || justTurned || typing || editing }
    /// As wide as the bars are tall.
    static let width = TopBar.islandHeight

    var body: some View {
        VStack(spacing: 3) {
            Button { step(-1) } label: { Image(systemName: "chevron.up").frame(maxWidth: .infinity) }
                .buttonStyle(.chrome(active: false))
                .disabled(editor.currentPageIndex == 0)
                .help("Previous Page")

            // The page as a fraction: this one over the count.
            VStack(spacing: 2) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .frame(width: Self.width - 12)
                    .padding(.vertical, 2)
                    // No box of its own over the fraction bar: a light one under the
                    // pointer says it can be typed in.
                    .background(RoundedRectangle(cornerRadius: 4).fill(hoveringNumber ? Theme.hover : .clear))
                    .onHover { hoveringNumber = $0 }
                    .focused($focused)
                    .onChange(of: focused) { _, now in
                        editing = now && hoveringNumber
                        // Left without Return: back to the page shown.
                        if !now { text = shownLabel }
                    }
                    #if os(macOS)
                    // Left without Return (the focus state may not see it): back to the
                    // page shown. Another field ending its editing means this one isn't
                    // being typed in either.
                    .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { _ in
                        text = shownLabel
                        editing = false
                    }
                    #endif
                    .onSubmit {
                        // A label as printed ("iv"), or a place counted from 1.
                        if let index = editor.document.pageIndex(typed: text) {
                            editor.go(toPage: index)
                        }
                        text = shownLabel
                        // Done: back to the page, so the island can step aside again.
                        editing = false
                        #if os(macOS)
                        if let view = editor.pdfView { view.window?.makeFirstResponder(view) }
                        #endif
                    }
                Rectangle()
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: Self.width - 20, height: 1)
                Text("\(editor.pageCount)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Button { step(1) } label: { Image(systemName: "chevron.down").frame(maxWidth: .infinity) }
                .buttonStyle(.chrome(active: false))
                .disabled(editor.currentPageIndex >= editor.pageCount - 1)
                .help("Next Page")
        }
        .environment(\.chromeButtonPadding, 0)
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .island()
        .opacity(shows ? 1 : 0)
        .animation(.easeInOut(duration: shows ? 0.2 : 0.6), value: shows)
        // Faded out, it still answers the pointer.
        .background(Color.clear.contentShape(Rectangle()).onHover { hovering = $0 })
        .onHover { hovering = $0 }
        .help(editor.document.pageDescription(at: editor.currentPageIndex))
        .onAppear { text = shownLabel }
        .onChange(of: editor.currentPageIndex) { _, index in
            text = editor.document.pageLabel(at: index)
            justTurned = true
            hideWork?.cancel()
            let work = DispatchWorkItem { justTurned = false }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }

    private func step(_ delta: Int) {
        let target = editor.currentPageIndex + delta
        guard (0..<editor.pageCount).contains(target) else { return }
        editor.go(toPage: target, recordsHistory: false)
    }
}

private struct ZoomControl: View {
    @ObservedObject var editor: EditorState
    var body: some View {
        HStack(spacing: 0) {
            Button { editor.zoom(by: 0.8) } label: { Image(systemName: "minus").imageScale(.small) }
                .buttonStyle(.chrome)
                .environment(\.chromeButtonPadding, 4)
                .help("Zoom Out")

            DropMenuButton(horizontalPadding: 2) {
                Text("\(editor.zoomPercent)%")
                    .font(.system(size: 12.5).monospacedDigit())
                    .frame(minWidth: 38)
            } content: {
                DropMenuRow("Fit Width") { editor.zoomToFit() }
                DropMenuRow("Actual Size") { editor.setZoom(1) }
                DropMenuDivider()
                ForEach([50, 75, 100, 125, 150, 200, 300], id: \.self) { percent in
                    DropMenuRow("\(percent)%", checked: editor.zoomPercent == percent) {
                        editor.setZoom(CGFloat(percent) / 100)
                    }
                }
            }

            Button { editor.zoom(by: 1.25) } label: { Image(systemName: "plus").imageScale(.small) }
                .buttonStyle(.chrome)
                .environment(\.chromeButtonPadding, 4)
                .help("Zoom In")
        }
    }
}

/// Page colours: a click turns the last one used on and off, the ▾ picks one.
private struct PageColoursButton: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        SplitToolButton(systemImage: "circle.lefthalf.filled", isActive: editor.pageAppearance != .normal,
                        help: "Page colours: dark, sepia, solarized (⌃⌘I)") {
            editor.togglePageAppearance()
        } menu: {
            ForEach(PageAppearance.allCases) { appearance in
                DropMenuRow(appearance.title, checked: editor.pageAppearance == appearance) {
                    editor.pageAppearance = appearance
                }
            }
        }
    }
}

/// Two pages side by side, on and off (single page is the default). The ▾ picks how:
/// two pages, or two pages with the cover on its own; a click turns on the last one used.
private struct PageLayoutButton: View {
    @ObservedObject var editor: EditorState
    @AppStorage(ReadingSettings.lastTwoPageLayoutKey) private var lastTwoPage = PageLayout.twoUp.rawValue

    private var twoPage: PageLayout {
        editor.pageLayout != .single ? editor.pageLayout : PageLayout(rawValue: lastTwoPage) ?? .twoUp
    }

    var body: some View {
        SplitToolButton(systemImage: "book", isActive: editor.pageLayout != .single,
                        help: editor.pageLayout == .single ? "Show \(twoPage.title) (⌥⌘\(twoPage.shortcut.character))"
                                                            : "Back to Single Page (⌥⌘1)") {
            editor.pageLayout = editor.pageLayout == .single ? twoPage : .single
        } menu: {
            ForEach([PageLayout.twoUp, .twoUpCover]) { layout in
                DropMenuRow(layout.title, systemImage: layout == .twoUp ? "book" : "book.closed",
                            checked: editor.pageLayout == layout) {
                    editor.pageLayout = editor.pageLayout == layout ? .single : layout
                }
            }
        }
        .onChange(of: editor.pageLayout) { _, layout in
            if layout != .single { lastTwoPage = layout.rawValue }
        }
    }
}

/// The three page layouts as a checkmarked list, for menus.
struct PageLayoutRows: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        ForEach(PageLayout.allCases) { layout in
            DropMenuRow(layout.title, systemImage: layout.systemImage, checked: editor.pageLayout == layout) {
                editor.pageLayout = layout
            }
        }
    }
}
