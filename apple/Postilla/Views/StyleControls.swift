import PDFKit
import SwiftUI

/// A line's thickness (presets or any value), dashes and opacity: for a drawing, a Line or
/// an area's outline, in the toolbar and in a selected annotation's bar; and an open Line's
/// arrows. Shows the values given and reports choices (a slider when it's let go, so a
/// drag is one change).
struct LineStyleControls: View {
    var width: CGFloat
    var dash: LineDash
    var opacity: Double
    /// Nil: no arrows to choose (a drawing, an area, a closed Line). Only a solid line has
    /// them: the row shows while the style is Solid.
    var arrows: LineArrows? = nil
    var onWidth: (CGFloat) -> Void
    var onDash: (LineDash) -> Void
    var onOpacity: (Double) -> Void
    var onArrows: (LineArrows) -> Void = { _ in }

    static let widthPresets: [CGFloat] = [1, 2, 4, 8]
    static let widthRange: ClosedRange<CGFloat> = 0.25...50

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Thickness")
            HStack(spacing: 4) {
                ForEach(Self.widthPresets, id: \.self) { preset in
                    Button { onWidth(preset) } label: {
                        Circle().fill(Color.primary)
                            .frame(width: 3 + preset, height: 3 + preset)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.chrome(active: abs(width - preset) < 0.01))
                    .help("\(Int(preset)) pt")
                }
                WidthField(width: width, onCommit: onWidth)
                    .padding(.leading, 4)
            }

            SectionLabel("Style")
            HStack(spacing: 4) {
                ForEach(LineDash.allCases) { style in
                    Button { onDash(style) } label: {
                        Path { path in
                            path.move(to: CGPoint(x: 3, y: 10))
                            path.addLine(to: CGPoint(x: 31, y: 10))
                        }
                        .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, dash: style.pattern(width: 2) ?? []))
                        .frame(width: 34, height: 20)
                    }
                    .buttonStyle(.chrome(active: dash == style))
                    .help(style.title)
                }
            }

            if let arrows, dash == .solid {
                SectionLabel("Arrows")
                HStack(spacing: 4) {
                    ForEach(LineArrows.allCases) { choice in
                        Button { onArrows(choice) } label: { ArrowsIcon(arrows: choice).frame(width: 34, height: 20) }
                            .buttonStyle(.chrome(active: arrows == choice))
                            .help(choice.title)
                    }
                }
            }

            SectionLabel("Opacity")
            PercentSlider(value: opacity, onCommit: onOpacity)
        }
    }
}

/// A short line with the arrowheads `arrows` puts on it.
struct ArrowsIcon: View {
    let arrows: LineArrows

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 4, y: 10))
            path.addLine(to: CGPoint(x: 30, y: 10))
            if arrows.atStart {
                path.move(to: CGPoint(x: 9, y: 6))
                path.addLine(to: CGPoint(x: 4, y: 10))
                path.addLine(to: CGPoint(x: 9, y: 14))
            }
            if arrows.atEnd {
                path.move(to: CGPoint(x: 25, y: 6))
                path.addLine(to: CGPoint(x: 30, y: 10))
                path.addLine(to: CGPoint(x: 25, y: 14))
            }
        }
        .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}

/// A button for a line's style; its popover holds LineStyleControls.
struct LineStyleButton: View {
    var width: CGFloat
    var dash: LineDash
    var opacity: Double
    var arrows: LineArrows? = nil
    var onWidth: (CGFloat) -> Void
    var onDash: (LineDash) -> Void
    var onOpacity: (Double) -> Void
    var onArrows: (LineArrows) -> Void = { _ in }
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: { Image(systemName: "lineweight").frame(width: 20) }
            .buttonStyle(.chrome(active: shows))
            .help("Line style")
            .dropDown(isPresented: $shows) {
                LineStyleControls(width: width, dash: dash, opacity: opacity, arrows: arrows,
                                  onWidth: onWidth, onDash: onDash, onOpacity: onOpacity, onArrows: onArrows)
                    .padding(14)
            }
    }
}

/// An area's outline and fill: two icons that turn them on and off (an area keeps one of
/// them, so the last one on stays on), then the settings of those that are on: the
/// outline's line style, the fill's opacity. In the Area tool's menu and in a selected
/// area's bar.
struct AreaParts: View {
    var outlined: Bool
    var filled: Bool
    var width: CGFloat
    var dash: LineDash
    var opacity: Double
    var fillOpacity: Double
    /// The fill's own colour; nil: the outline's.
    var fillColor: PlatformColor?
    var outlineColor: PlatformColor
    var onOutline: (Bool) -> Void
    var onFill: (Bool) -> Void
    var onWidth: (CGFloat) -> Void
    var onDash: (LineDash) -> Void
    var onOpacity: (Double) -> Void
    var onFillOpacity: (Double) -> Void
    var onFillColor: (PlatformColor?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Button { if !outlined || filled { onOutline(!outlined) } } label: {
                    Image(systemName: "rectangle.dashed").frame(width: 20)
                }
                .buttonStyle(.chrome(active: outlined))
                .help(outlined ? "Outline: on" : "Outline: off")
                Button { if !filled || outlined { onFill(!filled) } } label: {
                    Image(systemName: "rectangle.fill").frame(width: 20)
                }
                .buttonStyle(.chrome(active: filled))
                .help(filled ? "Fill: on" : "Fill: off")
            }
            if outlined {
                Text("Outline").font(.system(size: 12, weight: .semibold))
                LineStyleControls(width: width, dash: dash, opacity: opacity,
                                  onWidth: onWidth, onDash: onDash, onOpacity: onOpacity)
            }
            if filled {
                Text("Fill").font(.system(size: 12, weight: .semibold))
                // Its own colour only beside an outline; alone, the main colour is its colour.
                if outlined {
                    SectionLabel("Colour")
                    HStack(spacing: 6) {
                        Button { onFillColor(nil) } label: { Image(systemName: "link").frame(width: 20) }
                            .buttonStyle(.chrome(active: fillColor == nil))
                            .help("Same as the outline")
                        ColorDots(selection: fillColor ?? outlineColor, size: 15) { picked in
                            let opaque = picked.withAlphaComponent(1)
                            onFillColor(PDFAnnotation.sameColor(opaque, outlineColor) ? nil : opaque)
                        }
                    }
                }
                SectionLabel("Opacity")
                PercentSlider(value: fillOpacity, onCommit: onFillOpacity)
            }
        }
    }
}

/// Any line width, typed in points.
struct WidthField: View {
    let width: CGFloat
    let onCommit: (CGFloat) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 12).monospacedDigit())
                .frame(width: 30)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            Text("pt").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(focused ? Color.accentColor : Theme.separator))
        .help("Any thickness from 0.25 to 50 pt")
        .onAppear { text = Self.format(width) }
        .onChange(of: width) { _, new in text = Self.format(new) }
    }

    private func commit() {
        let typed = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        if let typed, LineStyleControls.widthRange.contains(CGFloat(typed)), abs(CGFloat(typed) - width) >= 0.01 {
            onCommit(CGFloat(typed))
        } else {
            text = Self.format(width)
        }
    }

    static func format(_ width: CGFloat) -> String {
        let rounded = (Double(width) * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}

/// 5–100%, with the value beside it; reports the value when it's let go.
struct PercentSlider: View {
    let value: Double
    let onCommit: (Double) -> Void
    @State private var shown: Double = 1
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $shown, in: 0.05...1, step: 0.05) { editing in
                dragging = editing
                if !editing, abs(shown - value) > 0.001 { onCommit(shown) }
            }
            .frame(width: 150)
            Text("\(Int((shown * 100).rounded()))%")
                .font(.system(size: 12).monospacedDigit())
                .frame(width: 36, alignment: .trailing)
        }
        .onAppear { shown = value }
        .onChange(of: value) { _, new in if !dragging { shown = new } }
    }
}

/// A text box's font (family, size, bold, italic), alignment and background: for the
/// Text tool in the toolbar and for a selected text box in its bar.
struct TextStyleControls: View {
    var font: TextBoxFont
    var alignment: TextBoxAlignment
    var background: PlatformColor?
    var onFont: (TextBoxFont) -> Void
    var onAlignment: (TextBoxAlignment) -> Void
    var onBackground: (PlatformColor?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Font")
            HStack(spacing: 4) {
                ForEach(TextFamily.allCases) { family in
                    Button { change { $0.family = family; $0.customFamily = nil } } label: {
                        Text("Ag").font(family.sample).frame(width: 28, height: 20)
                    }
                    .buttonStyle(.chrome(active: font.customFamily == nil && font.family == family))
                    .help(family.title)
                }
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)
                Button { change { $0.bold.toggle() } } label: { Image(systemName: "bold").frame(width: 20) }
                    .buttonStyle(.chrome(active: font.bold))
                    .help("Bold")
                Button { change { $0.italic.toggle() } } label: { Image(systemName: "italic").frame(width: 20) }
                    .buttonStyle(.chrome(active: font.italic))
                    .help("Italic")
            }

            SectionLabel("Size")
            HStack(spacing: 4) {
                ForEach([10, 14, 18, 24] as [CGFloat], id: \.self) { size in
                    Button { change { $0.size = size } } label: {
                        Text("\(Int(size))").font(.system(size: 12).monospacedDigit()).frame(width: 24, height: 20)
                    }
                    .buttonStyle(.chrome(active: abs(font.size - size) < 0.01))
                    .help("\(Int(size)) pt")
                }
                FontSizeField(size: font.size) { size in change { $0.size = size } }
                    .padding(.leading, 4)
            }

            SectionLabel("Alignment")
            HStack(spacing: 4) {
                ForEach(TextBoxAlignment.allCases) { option in
                    Button { onAlignment(option) } label: { Image(systemName: option.systemImage).frame(width: 20) }
                        .buttonStyle(.chrome(active: alignment == option))
                        .help(option.title)
                }
            }

            SectionLabel("Background")
            HStack(spacing: 6) {
                Button { onBackground(nil) } label: { Image(systemName: "circle.slash").frame(width: 20) }
                    .buttonStyle(.chrome(active: background == nil))
                    .help("None")
                ColorDots(selection: background, size: 15, presets: ColorPreset.background) { picked in
                    onBackground(picked.withAlphaComponent(1))
                }
            }
        }
    }

    private func change(_ update: (inout TextBoxFont) -> Void) {
        var updated = font
        update(&updated)
        onFont(updated)
    }
}

/// A text box's font, size, bold and italic, alignment and background in one row, for
/// a selected text box's bar and the toolbar: nothing opens over the page but a short menu
/// or the background's colours, which go above the bar (see inlineDropDowns()).
struct TextStyleRow: View {
    var font: TextBoxFont
    var alignment: TextBoxAlignment
    var background: PlatformColor?
    var onFont: (TextBoxFont) -> Void
    var onAlignment: (TextBoxAlignment) -> Void
    var onBackground: (PlatformColor?) -> Void

    var body: some View {
        HStack(spacing: 2) {
            FontFamilyButton(font: font, onFont: onFont)

            Button { step(-1) } label: { Image(systemName: "minus").frame(width: 12) }
                .buttonStyle(ChromeButtonStyle(horizontalPadding: 4))
                .disabled(font.size <= TextBoxFont.sizeRange.lowerBound)
                .help("Smaller")
            FontSizeField(size: font.size, showsUnit: false) { size in change { $0.size = size } }
            DropMenuButton(help: "Font size", horizontalPadding: 2) {
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            } content: {
                ForEach(TextBoxFont.sizes, id: \.self) { size in
                    DropMenuRow("\(Int(size)) pt", checked: abs(font.size - size) < 0.01, closes: false) { change { $0.size = size } }
                }
            }
            Button { step(1) } label: { Image(systemName: "plus").frame(width: 12) }
                .buttonStyle(ChromeButtonStyle(horizontalPadding: 4))
                .disabled(font.size >= TextBoxFont.sizeRange.upperBound)
                .help("Bigger")

            Button { change { $0.bold.toggle() } } label: { Image(systemName: "bold").frame(width: 16) }
                .buttonStyle(ChromeButtonStyle(isActive: font.bold, horizontalPadding: 5))
                .help("Bold")
            Button { change { $0.italic.toggle() } } label: { Image(systemName: "italic").frame(width: 16) }
                .buttonStyle(ChromeButtonStyle(isActive: font.italic, horizontalPadding: 5))
                .help("Italic")

            DropMenuButton(help: "Alignment: \(alignment.title)", horizontalPadding: 6) {
                HStack(spacing: 3) {
                    Image(systemName: alignment.systemImage)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
            } content: {
                ForEach(TextBoxAlignment.allCases) { option in
                    DropMenuRow(option.title, systemImage: option.systemImage, checked: alignment == option,
                                closes: false) {
                        onAlignment(option)
                    }
                }
            }

            BackgroundButton(background: background, onBackground: onBackground)
        }
    }

    /// One point smaller or bigger, from a whole number of points.
    private func step(_ direction: CGFloat) {
        let size = direction > 0 ? floor(font.size + 1) : ceil(font.size - 1)
        change { $0.size = min(max(size, TextBoxFont.sizeRange.lowerBound), TextBoxFont.sizeRange.upperBound) }
    }

    private func change(_ update: (inout TextBoxFont) -> Void) {
        var updated = font
        update(&updated)
        onFont(updated)
    }
}

/// The font family: "Ag" in the current one, opening the three standard families and,
/// expanded, every installed font with a search field.
private struct FontFamilyButton: View {
    var font: TextBoxFont
    var onFont: (TextBoxFont) -> Void
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: {
            HStack(spacing: 3) {
                Text("Ag").font(font.sample)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 6))
        .fixedSize()
        .help("Font: \(font.title)")
        .dropDown(isPresented: $shows) {
            FontFamilyMenu(font: font, onFont: onFont)
        }
    }
}

/// The three standard families (the defaults: every PDF reader has them), the current
/// font if it's another, then "All Fonts", which opens into every installed family with
/// a search field. Stays open while fonts are tried.
private struct FontFamilyMenu: View {
    var font: TextBoxFont
    var onFont: (TextBoxFont) -> Void
    @State private var showsAll = false
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(TextFamily.allCases) { family in
                DropMenuRow(family.title, checked: font.customFamily == nil && font.family == family, closes: false,
                            titleFont: family.sample) {
                    change { $0.family = family; $0.customFamily = nil }
                }
            }
            if let custom = font.customFamily {
                DropMenuRow(custom, checked: true, closes: false, titleFont: .custom(custom, size: 13)) {}
            }
            DropMenuDivider()
            if showsAll {
                TextField("Search Fonts", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(searching ? Color.accentColor : Theme.separator))
                    .focused($searching)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches, id: \.self) { name in
                            DropMenuRow(name, checked: font.customFamily == name, closes: false,
                                        titleFont: .custom(name, size: 13)) {
                                change { $0.customFamily = name }
                            }
                        }
                    }
                }
                .frame(width: 230, height: 260)
                .overlay {
                    if matches.isEmpty {
                        Text("No Fonts").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            } else {
                DropMenuRow("All Fonts…", closes: false) {
                    showsAll = true
                    DispatchQueue.main.async { searching = true }
                }
            }
        }
        .padding(5)
        .fixedSize()
    }

    private var matches: [String] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return TextBoxFont.installedFamilies }
        return TextBoxFont.installedFamilies.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func change(_ update: (inout TextBoxFont) -> Void) {
        var updated = font
        update(&updated)
        onFont(updated)
    }
}

/// A text box's background: a swatch (struck through for none) that opens a row of
/// colours.
private struct BackgroundButton: View {
    var background: PlatformColor?
    var onBackground: (PlatformColor?) -> Void
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(background.map { Color($0) } ?? Color.clear)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.45), lineWidth: 1))
                .overlay {
                    if background == nil {
                        Path { path in
                            path.move(to: CGPoint(x: 1, y: 13))
                            path.addLine(to: CGPoint(x: 13, y: 1))
                        }
                        .stroke(Color.primary.opacity(0.6), lineWidth: 1)
                    }
                }
                .frame(width: 14, height: 14)
                .frame(width: 18)
        }
        .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: 5))
        .help("Background")
        .dropDown(isPresented: $shows) {
            HStack(spacing: 6) {
                Button { onBackground(nil) } label: { Image(systemName: "circle.slash").frame(width: 20) }
                    .buttonStyle(.chrome(active: background == nil))
                    .help("No Background")
                ColorDots(selection: background, size: 15, presets: ColorPreset.background) { picked in
                    onBackground(picked.withAlphaComponent(1))
                }
            }
            .padding(8)
        }
    }
}

/// A button for a text box's style; its panel holds TextStyleControls.
struct TextStyleButton: View {
    var font: TextBoxFont
    var alignment: TextBoxAlignment
    var background: PlatformColor?
    var onFont: (TextBoxFont) -> Void
    var onAlignment: (TextBoxAlignment) -> Void
    var onBackground: (PlatformColor?) -> Void
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: { Image(systemName: "textformat.size").frame(width: 20) }
            .buttonStyle(.chrome(active: shows))
            .help("Text style")
            .dropDown(isPresented: $shows) {
                TextStyleControls(font: font, alignment: alignment, background: background,
                                  onFont: onFont, onAlignment: onAlignment, onBackground: onBackground)
                    .padding(14)
            }
    }
}

/// Any font size, typed in points.
private struct FontSizeField: View {
    let size: CGFloat
    var showsUnit = true
    let onCommit: (CGFloat) -> Void
    @State private var text = ""
    /// Typed in since the last commit: only then is the field's number taken (otherwise a
    /// size picked elsewhere while it has focus would be put back when it loses it).
    @State private var typed = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 3) {
            TextField("", text: Binding(get: { text }, set: { text = $0; typed = true }))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 12).monospacedDigit())
                .frame(width: 34)
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            if showsUnit { Text("pt").font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .onAppear { text = Self.format(size) }
        .onChange(of: size) { _, newSize in
            typed = false
            text = Self.format(newSize)
        }
        .help("Font size in points")
    }

    private func commit() {
        defer {
            typed = false
            text = Self.format(size)
        }
        guard typed else { return }
        let value = Double(text.replacingOccurrences(of: ",", with: ".")).map { CGFloat($0) }
        if let value {
            let clamped = min(max(value, TextBoxFont.sizeRange.lowerBound), TextBoxFont.sizeRange.upperBound)
            if abs(clamped - size) > 0.01 { onCommit(clamped) }
        }
    }

    static func format(_ size: CGFloat) -> String {
        Double(size).formatted(.number.precision(.fractionLength(0...1)))
    }
}
