import PDFKit
import SwiftUI

/// The format bar: under the toolbar, the settings of a line, an area or a text box
/// beyond its colour (which is the toolbar's dot), for the selected one or for the
/// active tool when nothing is selected. A change to a selected annotation also becomes
/// its tool's style, for the next one. The Underline and Proofreading tools show how they
/// mark text (Squiggly, Replace Text...). Simpler tools need none: their colour is all.
struct FormatBar: View {
    @ObservedObject var editor: EditorState

    static let height: CGFloat = 38
    /// Below the toolbar's islands.
    static let gap: CGFloat = 6

    var body: some View {
        let _ = editor.revision // refresh after changes
        let target = FormatTarget(editor: editor)
        HStack(spacing: 2) {
            Text(target.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.trailing, 4)
            if let kind = target.kind, target.hasFormatBar {
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)
                FormatControls(editor: editor, target: target, kind: kind)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .fixedSize()
        .island(cornerRadius: 11)
    }
}

/// What the format bar shows: a selected annotation, or a tool.
struct FormatTarget {
    let annotation: PDFAnnotation?
    let tool: AnnotationTool
    /// Whose style changes: the tool's, but Insert Text's own for an Insert caret or the
    /// Proofreading tool set to insert.
    let styleTool: AnnotationTool
    let kind: FormatKind?
    /// A tool's title follows how it's set: "Line" for the Pen drawing lines, "Squiggly"...
    private let toolTitle: String

    enum FormatKind { case markup, note, ink, area, text }

    init(editor: EditorState) {
        if let annotation = editor.styledTextBox ?? editor.selectedAnnotation {
            self.annotation = annotation
            tool = Self.tool(for: annotation) ?? .select
            kind = Self.tool(for: annotation).map(Self.kind(of:))
        } else {
            annotation = nil
            // With no tool picked: the highlighter's, as the colour it marks text with.
            tool = editor.tool.isViewTool ? .highlight : editor.tool
            kind = Self.kind(of: tool)
        }
        let inserts = annotation.map { $0.isCaret && !$0.isReplaceCaret } ?? (tool == .strikeOut && editor.textEdit == .insert)
        styleTool = tool == .strikeOut && inserts ? .insertText : tool
        // With its ways to work in the bar, the tool goes by its own name.
        toolTitle = annotation == nil && Self.hasModes(tool) ? tool.title : editor.title(for: tool)
    }

    /// Lines, areas and text boxes have settings beyond their colour.
    var hasFormatBar: Bool { kind == .ink || kind == .area || kind == .text || showsModes }

    /// The Underline or Proofreading tool, with nothing selected: the bar picks how it works.
    var showsModes: Bool { annotation == nil && Self.hasModes(tool) }

    private static func hasModes(_ tool: AnnotationTool) -> Bool { tool == .underline || tool == .strikeOut }

    var title: String {
        if let annotation { return kind == nil ? annotation.displayName : "Selected \(annotation.displayName)" }
        return toolTitle
    }

    private static func tool(for annotation: PDFAnnotation) -> AnnotationTool? {
        if annotation.isTextBox { return .text }
        if annotation.isArea { return .area }
        switch annotation.subtypeName {
        case "Highlight": return .highlight
        case "Underline", "Squiggly": return .underline
        case "StrikeOut", "Caret": return .strikeOut
        case "Ink", "Line": return .ink
        case "Text": return .note
        default: return nil
        }
    }

    private static func kind(of tool: AnnotationTool) -> FormatKind {
        switch tool.styleTool {
        case .ink: .ink
        case .note: .note
        case .area: .area
        case .text: .text
        default: .markup
        }
    }
}

/// The settings of one kind of annotation, in a row.
private struct FormatControls: View {
    @ObservedObject var editor: EditorState
    let target: FormatTarget
    let kind: FormatTarget.FormatKind

    private var style: ToolStyle { editor.style(for: target.styleTool) }
    private var annotation: PDFAnnotation? { target.annotation }

    var body: some View {
        switch kind {
        case .markup where target.tool == .underline && target.showsModes:
            ModeButtons(choices: UnderlineStyle.allCases.map { ($0, $0.title, $0.systemImage) },
                        selection: $editor.underlineStyle)
        case .markup where target.tool == .strikeOut && target.showsModes:
            ModeButtons(choices: TextEdit.allCases.map { ($0, $0.title, $0.systemImage, $0.help) },
                        selection: $editor.textEdit)
        case .markup, .note:
            EmptyView()
        case .ink:
            HStack(spacing: 2) {
                lineControls
                OpacityButton(value: annotation.map { Double($0.opacity) } ?? style.opacity) { opacity in
                    change("Change Opacity", annotation: { $0.setOpacity(opacity) }, tool: { $0.opacity = opacity })
                }
            }
        case .area:
            areaControls
        case .text:
            textControls
        }
    }

    // MARK: Line

    private var lineControls: some View {
        HStack(spacing: 2) {
            WidthButton(width: annotation?.lineWidth ?? style.width) { width in
                change("Change Thickness", annotation: { $0.changeLineWidth(width) }, tool: { $0.width = width })
            }
            DashButton(dash: annotation?.lineDash ?? style.dash) { dash in
                change("Change Line Style", annotation: { $0.setLineDash(dash) }, tool: { $0.dash = dash })
            }
            // An open Line can have arrows, while it's solid; a drawing or a closed Line can't.
            if let arrows = lineArrows {
                ArrowsButton(arrows: arrows) { arrows in
                    change("Change Arrows", annotation: { annotation in
                        guard let points = annotation.splinePoints else { return }
                        AnnotationFactory.setSpline(points, arrows: arrows, of: annotation)
                    }, tool: { $0.arrows = arrows })
                }
            }
        }
    }

    /// The arrows to show, or nil if the line can't have them.
    private var lineArrows: LineArrows? {
        if let annotation {
            guard annotation.isSpline, !annotation.splineIsClosed, annotation.lineDash == .solid else { return nil }
            return annotation.lineArrows
        }
        guard editor.penStroke == .line, style.dash == .solid else { return nil }
        return style.arrows
    }

    // MARK: Area

    private var areaControls: some View {
        let outlined = annotation?.hasOutline ?? style.outline
        let filled = annotation?.isFilled ?? style.fill
        let mainColor = annotation?.color.withAlphaComponent(1) ?? style.color
        let ownFill = annotation.map { $0.fillFollowsOutline ? nil : $0.fillColor } ?? style.fillColor
        return HStack(spacing: 2) {
            Button { if !outlined || filled { setOutline(!outlined) } } label: {
                Label("Outline", systemImage: "rectangle.dashed").labelStyle(.titleAndIcon)
            }
            .buttonStyle(ChromeButtonStyle(isActive: outlined, horizontalPadding: 6))
            .help(outlined ? "Outline: on" : "Outline: off")
            if outlined {
                lineControls
                OpacityButton(value: annotation.map { Double($0.opacity) } ?? style.opacity) { opacity in
                    change("Change Opacity", annotation: { $0.setOpacity(opacity) }, tool: { $0.opacity = opacity })
                }
            }

            Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)

            Button { if !filled || outlined { setFill(!filled) } } label: {
                Label("Fill", systemImage: "rectangle.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(ChromeButtonStyle(isActive: filled, horizontalPadding: 6))
            .help(filled ? "Fill: on" : "Fill: off")
            if filled {
                // Its own colour beside an outline; alone, the toolbar's colour is the fill's.
                if outlined {
                    // Its own colour, or the outline's (and changing with it).
                    ColorButton(color: ownFill ?? mainColor, presets: ColorPreset.markup, help: "Fill colour",
                                sameAs: ownFill == nil ? true : false) { picked in
                        let fill = picked.map { $0.withAlphaComponent(1) }
                            .flatMap { PDFAnnotation.sameColor($0, mainColor) ? nil : $0 }
                        change("Change Fill Colour", annotation: { $0.setFillColor(fill) }, tool: { $0.fillColor = fill })
                    }
                }
                OpacityButton(value: annotation.map { Double($0.fillOpacity) } ?? style.fillOpacity, help: "Fill opacity") { opacity in
                    change("Change Fill", annotation: { $0.setFill(true, opacity: opacity) }, tool: { $0.fillOpacity = opacity })
                }
            }
        }
    }

    private func setOutline(_ outlined: Bool) {
        let tool = editor.style(for: .area)
        change(outlined ? "Add Outline" : "Remove Outline",
               annotation: { $0.setOutline(outlined, width: tool.width, dash: tool.dash) },
               tool: { $0.outline = outlined })
    }

    private func setFill(_ filled: Bool) {
        let tool = editor.style(for: .area)
        change(filled ? "Add Fill" : "Remove Fill",
               annotation: { $0.setFill(filled, opacity: tool.fillOpacity, color: tool.fillColor) },
               tool: { $0.fill = filled })
    }

    // MARK: Text

    private var textControls: some View {
        HStack(spacing: 2) {
            TextStyleRow(
                font: annotation?.textBoxFont ?? style.textFont,
                alignment: annotation?.textBoxAlignment ?? style.alignment,
                background: annotation.map { $0.textBoxBackground } ?? style.background,
                onFont: { font in
                    change("Change Font", annotation: { $0.setTextBoxFont(font) }, tool: { $0.textFont = font })
                },
                onAlignment: { alignment in
                    change("Change Alignment", annotation: { $0.setTextBoxAlignment(alignment) },
                           tool: { $0.alignment = alignment })
                },
                onBackground: { background in
                    change("Change Background", annotation: { $0.setTextBoxBackground(background) },
                           tool: { $0.background = background })
                })
        }
    }

    // MARK: Applying

    private func change(_ actionName: String, annotation update: (PDFAnnotation) -> Void,
                        tool updateStyle: (inout ToolStyle) -> Void) {
        editor.applyStyle(to: target, actionName: actionName, annotation: update, tool: updateStyle)
    }
}

extension EditorState {
    /// Changes the tool's style and, if there is one, the selected annotation (one undo
    /// step): for the format bar and the toolbar's colour.
    func applyStyle(to target: FormatTarget, actionName: String, annotation update: (PDFAnnotation) -> Void,
                    tool updateStyle: (inout ToolStyle) -> Void) {
        var updated = style(for: target.styleTool)
        updateStyle(&updated)
        // An area keeps an outline or a fill.
        if target.tool != .area || updated.outline || updated.fill {
            setStyle(updated, for: target.styleTool)
        }
        guard let annotation = target.annotation else { return }
        if annotation.isTextBox {
            styleTextBox(annotation, actionName: actionName, change: update)
        } else {
            // Both halves of a Replace mark change together.
            for member in [annotation, annotation.textEditPartner].compactMap({ $0 }) {
                edit(member, actionName: actionName) {
                    update($0)
                    $0.applyStoredStyle()
                }
            }
        }
    }
}

// MARK: - Small controls

/// The ways a tool works, side by side, the one in use highlighted.
private struct ModeButtons<Choice: Hashable>: View {
    let choices: [(Choice, String, String, String?)]
    @Binding var selection: Choice

    init(choices: [(Choice, String, String, String?)], selection: Binding<Choice>) {
        self.choices = choices
        _selection = selection
    }

    init(choices: [(Choice, String, String)], selection: Binding<Choice>) {
        self.init(choices: choices.map { ($0.0, $0.1, $0.2, nil) }, selection: selection)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.0) { choice, title, systemImage, help in
                Button { selection = choice } label: {
                    Label { Text(title) } icon: { Image(symbol: systemImage) }
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(ChromeButtonStyle(isActive: selection == choice, horizontalPadding: 6))
                .help(help ?? title)
            }
        }
    }
}

/// A colour swatch that opens a row of colours. With `sameAs` (a fill), the row starts
/// with "same as the outline" (picked: nil).
private struct ColorButton: View {
    let color: PlatformColor
    let presets: [ColorPreset]
    let help: String
    var sameAs: Bool?
    let onPick: (PlatformColor?) -> Void
    @State private var shows = false

    init(color: PlatformColor, presets: [ColorPreset], help: String, sameAs: Bool? = nil,
         onPick: @escaping (PlatformColor?) -> Void) {
        self.color = color
        self.presets = presets
        self.help = help
        self.sameAs = sameAs
        self.onPick = onPick
    }

    var body: some View {
        Button { shows.toggle() } label: {
            HStack(spacing: 3) {
                Circle()
                    .fill(Color(color))
                    .overlay(Circle().stroke(Color.primary.opacity(0.2), lineWidth: 0.5))
                    .frame(width: 14, height: 14)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 6))
        .help(help)
        .dropDown(isPresented: $shows) {
            HStack(spacing: 6) {
                if let sameAs {
                    Button { onPick(nil) } label: { Image(systemName: "link").frame(width: 20) }
                        .buttonStyle(.chrome(active: sameAs))
                        .help("Same as the outline")
                }
                ColorDots(selection: sameAs == true ? nil : color, size: 15, presets: presets) { onPick($0) }
            }
            .padding(8)
        }
    }
}

/// "80%": opens a slider.
private struct OpacityButton: View {
    let value: Double
    var help = "Opacity"
    let onCommit: (Double) -> Void
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "circle.lefthalf.filled").font(.system(size: 12))
                Text("\(Int((value * 100).rounded()))%").font(.system(size: 12).monospacedDigit())
            }
        }
        .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 6))
        .help(help)
        .dropDown(isPresented: $shows) {
            PercentSlider(value: value, onCommit: onCommit).padding(10)
        }
    }
}

/// "2 pt": opens the thickness presets and a field for any other.
private struct WidthButton: View {
    let width: CGFloat
    let onWidth: (CGFloat) -> Void
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "lineweight").font(.system(size: 12))
                Text("\(WidthField.format(width)) pt").font(.system(size: 12).monospacedDigit())
            }
        }
        .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 6))
        .help("Thickness")
        .dropDown(isPresented: $shows) {
            HStack(spacing: 4) {
                ForEach(LineStyleControls.widthPresets, id: \.self) { preset in
                    Button { onWidth(preset) } label: {
                        Circle().fill(Color.primary)
                            .frame(width: 3 + preset, height: 3 + preset)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.chrome(active: abs(width - preset) < 0.01))
                    .help("\(Int(preset)) pt")
                }
                WidthField(width: width, onCommit: onWidth).padding(.leading, 4)
            }
            .padding(8)
        }
    }
}

/// The line's dashes, shown as they're drawn: opens the three styles.
private struct DashButton: View {
    let dash: LineDash
    let onDash: (LineDash) -> Void
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: { DashSample(dash: dash) }
            .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 6))
            .help("Line style: \(dash.title)")
            .dropDown(isPresented: $shows) {
                HStack(spacing: 4) {
                    ForEach(LineDash.allCases) { style in
                        Button { onDash(style) } label: { DashSample(dash: style) }
                            .buttonStyle(.chrome(active: dash == style))
                            .help(style.title)
                    }
                }
                .padding(8)
            }
    }
}

/// A Line's arrowheads, shown as they're drawn: opens the four choices.
private struct ArrowsButton: View {
    let arrows: LineArrows
    let onArrows: (LineArrows) -> Void
    @State private var shows = false

    var body: some View {
        // A symbol and the choice, like the width and opacity: a drawn line would look like
        // the dash button next to it.
        Button { shows.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: arrows.systemImage).font(.system(size: 12))
                Text(arrows.shortTitle).font(.system(size: 12))
            }
        }
            .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 6))
            .help("Arrows: \(arrows.title)")
            .dropDown(isPresented: $shows) {
                HStack(spacing: 4) {
                    ForEach(LineArrows.allCases) { choice in
                        Button { onArrows(choice) } label: { ArrowsIcon(arrows: choice).frame(width: 34, height: 20) }
                            .buttonStyle(.chrome(active: arrows == choice))
                            .help(choice.title)
                    }
                }
                .padding(8)
            }
    }
}

private struct DashSample: View {
    let dash: LineDash

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 3, y: 10))
            path.addLine(to: CGPoint(x: 27, y: 10))
        }
        .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, dash: dash.pattern(width: 2) ?? []))
        .frame(width: 30, height: 20)
    }
}
