#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

/// iPad and iPhone chrome: the controls live in the system navigation bar and the
/// annotation tools in a floating palette at the bottom, sized for fingers and Pencil.
/// (The Mac uses `TopBar` instead.)
struct TouchToolbar: ToolbarContent {
    @ObservedObject var editor: EditorState

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                editor.showsSidebar.toggle()
            } label: {
                Label("Sidebar", systemImage: "sidebar.left")
            }
            .disabled(editor.showsPageOverview)

            Button {
                editor.showsPageOverview.toggle()
            } label: {
                Label("Page Overview", systemImage: editor.showsPageOverview ? "square.grid.2x2.fill" : "square.grid.2x2")
            }
        }

        ToolbarItem(placement: .topBarLeading) {
            Picker("Mode", selection: $editor.mode) {
                ForEach(EditorMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 300)
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            PageButton(editor: editor)
            PageColoursMenu(editor: editor)
            MoreMenu(editor: editor)
        }
    }
}

/// "3 of 40": tap to jump to a page or scrub through the document.
private struct PageButton: View {
    @ObservedObject var editor: EditorState
    @State private var showsJump = false

    var body: some View {
        Button {
            showsJump = true
        } label: {
            Text(pageText)
                .monospacedDigit()
                .fixedSize()
        }
        .accessibilityLabel(editor.document.pageDescription(at: editor.currentPageIndex))
        .popover(isPresented: $showsJump) {
            PageJumpView(editor: editor) { showsJump = false }
                .presentationCompactAdaptation(.popover)
        }
    }

    /// "3 of 40", or "iii (3 of 40)" where the document numbers its pages otherwise.
    private var pageText: String {
        let index = editor.currentPageIndex
        return editor.document.hasOwnLabel(at: index)
            ? "\(editor.document.pageLabel(at: index)) (\(index + 1) of \(editor.pageCount))"
            : "\(index + 1) of \(editor.pageCount)"
    }
}

private struct PageJumpView: View {
    @ObservedObject var editor: EditorState
    let onDone: () -> Void
    @State private var text = ""
    @State private var scrub: Double = 0
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Go to Page")
                .font(.headline)
            HStack(spacing: 10) {
                TextField("Page", text: $text)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3.monospacedDigit())
                    .frame(width: 90)
                    .focused($fieldFocused)
                    .onSubmit(go)
                Text("of \(editor.pageCount)")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Go", action: go)
                    .buttonStyle(.borderedProminent)
                    .disabled(editor.document.pageIndex(typed: text) == nil)
            }
            if editor.pageCount > 1 {
                Slider(value: $scrub, in: 0...Double(editor.pageCount - 1), step: 1) {
                    Text("Page")
                } minimumValueLabel: {
                    Text("1").font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("\(editor.pageCount)").font(.caption).foregroundStyle(.secondary)
                }
                .onChange(of: scrub) { _, value in
                    let index = Int(value)
                    guard index != editor.currentPageIndex else { return }
                    editor.go(toPage: index)
                    text = editor.document.pageLabel(at: index)
                }
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear {
            text = editor.document.pageLabel(at: editor.currentPageIndex)
            scrub = Double(editor.currentPageIndex)
        }
    }

    private func go() {
        guard let index = editor.document.pageIndex(typed: text) else { return }
        editor.go(toPage: index)
        onDone()
    }
}

/// Page colours for reading: normal, dark, sepia, solarized.
private struct PageColoursMenu: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        Menu {
            Picker("Page Colours", selection: $editor.pageAppearance) {
                ForEach(PageAppearance.allCases) { appearance in
                    Label {
                        Text(appearance.title)
                    } icon: {
                        Image(uiImage: Self.swatch(appearance))
                    }
                    .tag(appearance)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Page Colours",
                  systemImage: editor.pageAppearance == .normal ? "circle.lefthalf.filled" : "circle.lefthalf.filled.inverse")
        }
    }

    /// A small "Aa" chip in the appearance's paper and ink colours (menus only show images).
    private static func swatch(_ appearance: PageAppearance) -> UIImage {
        let size = CGSize(width: 26, height: 20)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 5)
            UIColor(appearance.swatch.paper).setFill()
            path.fill()
            UIColor.separator.setStroke()
            path.lineWidth = 0.5
            path.stroke()
            let text = "Aa" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: UIColor(appearance.swatch.ink),
            ]
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                      withAttributes: attributes)
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}

/// Zoom, printing, exporting annotations and document info.
private struct MoreMenu: View {
    @ObservedObject var editor: EditorState
    @State private var export: ExportedAnnotations?
    @State private var exportError: String?

    private var title: String { editor.document.documentURL?.deletingPathExtension().lastPathComponent ?? "Document" }

    var body: some View {
        menu
            .fileExporter(
                isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                document: export,
                contentType: export?.format.contentType ?? .pdf,
                defaultFilename: export.map { $0.format.fileName(for: title) }
            ) { result in
                export = nil
                if case .failure(let error) = result { exportError = error.localizedDescription }
            }
            .alert("Couldn’t Export Annotations", isPresented: Binding(
                get: { exportError != nil }, set: { if !$0 { exportError = nil } })
            ) {
                Button("OK") { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
    }

    private func exportAnnotations(_ format: AnnotationExport.Format) {
        guard let data = AnnotationExport.data(for: editor.document, format: format, title: title) else {
            exportError = "The annotations couldn't be exported."
            return
        }
        export = ExportedAnnotations(format: format, data: data)
    }

    private var menu: some View {
        Menu {
            Section("Zoom — \(editor.zoomPercent)%") {
                Button { editor.zoomToFit() } label: { Label("Fit Width", systemImage: "arrow.left.and.right") }
                Button { editor.setZoom(1) } label: { Label("Actual Size", systemImage: "1.magnifyingglass") }
                Button { editor.zoom(by: 1.25) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                Button { editor.zoom(by: 0.8) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
            }
            Section("Page Layout") {
                Picker("Page Layout", selection: $editor.pageLayout) {
                    ForEach(PageLayout.allCases) { layout in
                        Label(layout.title, systemImage: layout.systemImage).tag(layout)
                    }
                }
                .pickerStyle(.inline)
            }
            Section {
                Button { Printing.print(editor.document, title: title) } label: { Label("Print", systemImage: "printer") }
                Button { Printing.print(editor.document, title: title, annotations: false) } label: {
                    Label("Print Without Annotations", systemImage: "printer")
                }
                Button { Printing.print(editor.document, title: title, notesInMargin: true) } label: {
                    Label("Print With Notes in Margin", systemImage: "printer")
                }
                Menu {
                    ForEach(AnnotationExport.Format.allCases) { format in
                        Button(format.title) { exportAnnotations(format) }
                    }
                } label: {
                    Label("Export Annotations", systemImage: "square.and.arrow.up")
                }
                Button { editor.showsDocumentInfo = true } label: { Label("Document Info", systemImage: "info.circle") }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }
}

// MARK: - Annotate palette

/// Floating palette shown in Annotate mode: the tools, the active tool's colour and,
/// for the pen and area, its thickness.
struct AnnotatePalette: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content
            ScrollView(.horizontal, showsIndicators: false) { content }
        }
        .modifier(PaletteBackground())
        .padding(.horizontal, 12)
    }

    private var content: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(AnnotationTool.tools(for: editor.mode)) { tool in
                    ToolButton(tool: tool, systemImage: systemImage(for: tool), isActive: editor.tool == tool) {
                        editor.toggle(tool)
                    }
                }
            }

            PaletteDivider()

            if styledTool.placesStamps {
                // Which signature or stamp a tap places.
                DropMenuButton(help: styledTool == .signature ? "Signatures" : "Stamps") {
                    HStack(spacing: 4) {
                        Text(styledTool == .signature ? "Signatures" : "Stamps")
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 15))
                    .frame(height: 40)
                } content: {
                    if styledTool == .signature { SignatureMenu(editor: editor) } else { StampMenu(editor: editor) }
                }
            } else {
            HStack(spacing: 4) {
                ForEach(presets) { color in
                    Swatch(color: color.color, isSelected: selectedPreset?.id == color.id, title: color.title) {
                        updateStyle { $0.color = color.platformColor }
                    }
                }
                OtherColourWell(selection: style.color, isSelected: selectedPreset == nil) { color in
                    updateStyle { $0.color = color }
                }
            }
            }

            if styledTool.usesWidth {
                PaletteDivider()
                HStack(spacing: 2) {
                    ForEach([1.0, 2.0, 4.0, 8.0] as [CGFloat], id: \.self) { width in
                        WidthButton(width: width, color: Color(style.color), isSelected: style.width == width) {
                            updateStyle { $0.width = width }
                        }
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }

            if styledTool == .text {
                PaletteDivider()
                TextStyleButton(font: style.textFont, alignment: style.alignment, background: style.background,
                                onFont: { font in updateStyle { $0.textFont = font } },
                                onAlignment: { alignment in updateStyle { $0.alignment = alignment } },
                                onBackground: { background in updateStyle { $0.background = background } })
                    .font(.system(size: 17))
                    .frame(width: 40, height: 40)
            }

            if styledTool == .ink {
                PaletteDivider()
                ChoiceButtons(choices: PenStroke.allCases.map { ($0, $0.title, $0.systemImage) },
                              selection: $editor.penStroke)
            }

            if styledTool == .underline {
                PaletteDivider()
                ChoiceButtons(choices: UnderlineStyle.allCases.map { ($0, $0.title, $0.systemImage) },
                              selection: $editor.underlineStyle)
            }

            if styledTool == .strikeOut {
                PaletteDivider()
                ChoiceButtons(choices: TextEdit.allCases.map { ($0, $0.title, $0.systemImage) },
                              selection: $editor.textEdit)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .animation(.snappy(duration: 0.25), value: styledTool.usesWidth)
    }

    /// The Underline and Proofreading buttons show how the tool is set.
    private func systemImage(for tool: AnnotationTool) -> String {
        switch tool {
        case .underline: editor.underlineStyle.systemImage
        case .strikeOut: editor.textEdit.systemImage
        default: tool.systemImage
        }
    }

    /// With no tool picked, the colours show (and set) the highlighter's colour.
    /// The tool the palette's settings are for: with none picked, the highlighter's, or
    /// in Fill & Sign the signatures.
    private var styledTool: AnnotationTool {
        editor.tool.isViewTool ? (editor.mode == .sign ? .signature : .highlight) : editor.tool
    }
    private var style: ToolStyle { editor.style(for: styledTool) }
    /// Text has dark colours of its own.
    private var presets: [ColorPreset] { styledTool == .text ? ColorPreset.text : ColorPreset.markup }
    private var selectedPreset: ColorPreset? { presets.first { $0.platformColor.isApproximately(style.color) } }

    private func updateStyle(_ change: (inout ToolStyle) -> Void) {
        var updated = style
        change(&updated)
        editor.setStyle(updated, for: styledTool)
    }
}

private struct PaletteBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(Capsule().fill(Theme.bar))
                .overlay(Capsule().stroke(Theme.separator, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
    }
}

private struct PaletteDivider: View {
    var body: some View {
        Capsule()
            .fill(Theme.separator)
            .frame(width: 1.5, height: 26)
            .padding(.horizontal, 4)
    }
}

/// Ways a tool can work (the Pen's strokes, the underline's styles...), one picked.
private struct ChoiceButtons<Choice: Hashable>: View {
    let choices: [(Choice, String, String)]
    @Binding var selection: Choice

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.0) { choice, title, systemImage in
                Button { selection = choice } label: {
                    Image(symbol: systemImage)
                        .font(.system(size: 17))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(selection == choice ? Theme.pressed : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(title)
                .accessibilityAddTraits(selection == choice ? .isSelected : [])
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }
}

private struct ToolButton: View {
    let tool: AnnotationTool
    let systemImage: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(symbol: systemImage)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(isActive ? Color.white : Color.primary)
                .frame(width: 44, height: 44)
                .background(Circle().fill(isActive ? Color.accentColor : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .hoverEffect(.highlight)
    }
}

private struct Swatch: View {
    let color: Color
    let isSelected: Bool
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 28, height: 28)
                .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                .padding(3)
                .overlay(Circle().stroke(Color.primary, lineWidth: 2.5).opacity(isSelected ? 1 : 0))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The system colour picker for colours outside the presets. Applied once the picker
/// settles, so a change is one undo step rather than one per drag step.
private struct OtherColourWell: View {
    let selection: PlatformColor
    let isSelected: Bool
    let onSelect: (PlatformColor) -> Void

    @State private var picked: Color?
    @State private var pending: DispatchWorkItem?

    var body: some View {
        ColorPicker("Other Colour", selection: Binding(
            get: { picked ?? Color(selection) },
            set: { color in
                picked = color
                pending?.cancel()
                let work = DispatchWorkItem {
                    picked = nil
                    onSelect(UIColor(color))
                }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            }
        ), supportsOpacity: false)
        .labelsHidden()
        .scaleEffect(1.15)
        .padding(3)
        .overlay(Circle().stroke(Color.primary, lineWidth: 2.5).padding(-1).opacity(isSelected ? 1 : 0))
        .frame(width: 40, height: 44)
    }
}

private struct WidthButton: View {
    let width: CGFloat
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(color)
                .frame(width: 20, height: max(2, width * 1.2))
                .overlay(Capsule().stroke(Color.primary.opacity(0.2), lineWidth: 0.5))
                .frame(width: 40, height: 40)
                .background(Circle().fill(isSelected ? Theme.pressed : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(Int(width)) point line")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
#endif

#if os(iOS)
/// Recolours the pages beneath it for reading, with blend modes (UIKit has no Core Image
/// content filters). Like the Mac filters, black (text) becomes an ink colour and white
/// (paper) a paper colour; the dark styles first invert the page. Touches pass through.
struct PageAppearanceOverlay: View {
    let appearance: PageAppearance

    var body: some View {
        ZStack {
            ForEach(Array(layers.enumerated()), id: \.offset) { _, layer in
                Rectangle().fill(layer.color).blendMode(layer.blend)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var layers: [(color: Color, blend: BlendMode)] {
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
            Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255)
        }
        switch appearance {
        case .normal:
            return []
        case .dark:
            return [(.white, .difference), (Color(white: 0.11), .lighten), (Color(white: 0.88), .darken)]
        case .night:
            return [(.white, .difference), (rgb(0x1c, 0x1a, 0x17), .lighten), (rgb(0xe6, 0xdc, 0xc8), .darken)]
        case .sepia:
            return [(rgb(245, 232, 204), .multiply), (rgb(77, 56, 36), .lighten)]
        case .solarizedLight:
            return [(rgb(0xfd, 0xf6, 0xe3), .multiply), (rgb(0x07, 0x36, 0x42), .lighten)]
        case .solarizedDark:
            return [(.white, .difference), (rgb(0x00, 0x2b, 0x36), .lighten), (rgb(0xee, 0xe8, 0xd5), .darken)]
        }
    }
}
/// An Export Annotations file, for the save sheet.
private struct ExportedAnnotations: FileDocument {
    static var readableContentTypes: [UTType] { [] }
    static var writableContentTypes: [UTType] { AnnotationExport.Format.allCases.map(\.contentType) }

    let format: AnnotationExport.Format
    let data: Data

    init(format: AnnotationExport.Format, data: Data) {
        self.format = format
        self.data = data
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif
