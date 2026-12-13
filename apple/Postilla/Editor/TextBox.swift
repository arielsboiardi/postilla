import PDFKit
import SwiftUI

#if os(macOS)
typealias PlatformFont = NSFont
#else
typealias PlatformFont = UIFont
#endif

// MARK: - Fonts

/// A text box's typeface: the three standard PDF families, which every reader has.
enum TextFamily: String, CaseIterable, Identifiable {
    case sans, serif, mono

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sans: "Sans-Serif"
        case .serif: "Serif"
        case .mono: "Monospaced"
        }
    }

    /// For the family's button: its letters in its own typeface.
    var sample: Font {
        switch self {
        case .sans: .system(size: 13)
        case .serif: .system(size: 13, design: .serif)
        case .mono: .system(size: 12, design: .monospaced)
        }
    }

    /// PostScript names: regular, bold, italic, bold italic. Written to the file (/DA),
    /// where the Windows and Linux app reads them too.
    fileprivate var names: [String] {
        switch self {
        case .sans: ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique"]
        case .serif: ["Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic"]
        case .mono: ["Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique"]
        }
    }

    /// iPhone and iPad have Times New Roman rather than Times.
    fileprivate var fallbackNames: [String] {
        switch self {
        case .serif: ["TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT", "TimesNewRomanPS-ItalicMT",
                      "TimesNewRomanPS-BoldItalicMT"]
        default: names
        }
    }
}

/// A text box's font: family, size, bold and italic, for the whole box. The family is
/// one of the three standard PDF ones, which every reader has, or any font installed
/// here (`customFamily`): that one is written to the file by name and not embedded, so
/// a reader without it shows the text in a font of its own.
struct TextBoxFont: Equatable {
    var family = TextFamily.sans
    /// Another installed font family ("Avenir Next"); nil: `family`.
    var customFamily: String?
    var size: CGFloat = 14
    var bold = false
    var italic = false

    static let sizes: [CGFloat] = [8, 10, 12, 14, 18, 24, 36, 48, 72]
    static let sizeRange: ClosedRange<CGFloat> = 4...144

    init(family: TextFamily = .sans, size: CGFloat = 14, bold: Bool = false, italic: Bool = false) {
        self.family = family
        self.size = size
        self.bold = bold
        self.italic = italic
    }

    /// The family's name, for menus.
    var title: String { customFamily ?? family.title }

    /// "Ag" for the font button, in the family's own typeface.
    var sample: Font { customFamily.map { Font.custom($0, size: 13) } ?? family.sample }

    /// A font read from a file: the standard families by their names, any other font
    /// installed here by its family.
    init(_ font: PlatformFont?) {
        guard let font else { return }
        let name = font.fontName.lowercased()
        let familyName = font.familyName ?? ""
        if name.contains("courier") || name.contains("mono") {
            family = .mono
        } else if name.contains("times") || name.contains("georgia") || name.contains("garamond")
                    || (name.contains("serif") && !name.contains("sans")) {
            family = .serif
        } else {
            family = .sans
        }
        // Helvetica, Times and Courier (or Times New Roman on iOS) are the standard families;
        // the system's own font (".AppleSystemUIFont", PDFKit's default) counts as sans-serif.
        #if os(macOS)
        let standard = ["Helvetica", "Times", "Courier"]
        #else
        let standard = ["Helvetica", "Times", "Times New Roman", "Courier"]
        #endif
        if !familyName.isEmpty, !familyName.hasPrefix("."), !standard.contains(familyName) {
            customFamily = familyName
        }
        #if os(macOS)
        let traits = NSFontManager.shared.traits(of: font)
        bold = traits.contains(.boldFontMask)
        italic = traits.contains(.italicFontMask)
        #else
        let traits = font.fontDescriptor.symbolicTraits
        bold = traits.contains(.traitBold)
        italic = traits.contains(.traitItalic)
        #endif
        bold = bold || ["bold", "black", "heavy", "semibold"].contains { name.contains($0) }
        italic = italic || name.contains("italic") || name.contains("oblique")
        size = font.pointSize
    }

    private var styleIndex: Int { (bold ? 1 : 0) + (italic ? 2 : 0) }

    var platformFont: PlatformFont {
        if let customFamily, let font = Self.installed(customFamily, bold: bold, italic: italic, size: size) {
            return font
        }
        let candidates = [family.names[styleIndex], family.fallbackNames[styleIndex], family.names[0]]
        for name in candidates {
            if let font = PlatformFont(name: name, size: size) { return font }
        }
        return PlatformFont.systemFont(ofSize: size)
    }

    /// An installed family's font, bold and italic where it has them.
    private static func installed(_ family: String, bold: Bool, italic: Bool, size: CGFloat) -> PlatformFont? {
        #if os(macOS)
        let manager = NSFontManager.shared
        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        if let font = manager.font(withFamily: family, traits: traits, weight: 5, size: size) { return font }
        // The family lacks that style: the nearest it has.
        guard var font = manager.font(withFamily: family, traits: [], weight: 5, size: size) else { return nil }
        if bold { font = manager.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = manager.convert(font, toHaveTrait: .italicFontMask) }
        return font
        #else
        var descriptor = UIFontDescriptor(fontAttributes: [.family: family])
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let styled = descriptor.withSymbolicTraits(traits) { descriptor = styled }
        let font = UIFont(descriptor: descriptor, size: size)
        return font.familyName == family ? font : nil
        #endif
    }

    /// The font families installed here, for the font menu (hidden system ones left out).
    static let installedFamilies: [String] = {
        #if os(macOS)
        let names = NSFontManager.shared.availableFontFamilies
        #else
        let names = UIFont.familyNames
        #endif
        return names.filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()
}

enum TextBoxAlignment: String, CaseIterable, Identifiable {
    case left, center, right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: "Left"
        case .center: "Centre"
        case .right: "Right"
        }
    }

    var systemImage: String {
        switch self {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        }
    }

    var nsAlignment: NSTextAlignment {
        switch self {
        case .left: .left
        case .center: .center
        case .right: .right
        }
    }

    init(_ alignment: NSTextAlignment) {
        switch alignment {
        case .center: self = .center
        case .right: self = .right
        default: self = .left
        }
    }
}

// MARK: - Layout

/// How PDFKit lays out a text box, measured from what it draws: the text 2 pt in from the
/// sides and 3 pt down from the top; each line as tall as the font's ascent and descent,
/// each rounded up, with the baseline one rounded-up ascent below the line's top. The
/// editor uses the same, so text doesn't move when editing ends.
enum TextBoxLayout {
    static let sideInset: CGFloat = 2
    static let topInset: CGFloat = 3
    static let bottomInset: CGFloat = 3
    /// Room left beside the longest line of a box that grows with its text, so PDFKit
    /// doesn't wrap it.
    static let slack: CGFloat = 2

    static func lineHeight(_ font: PlatformFont) -> CGFloat { ceil(font.ascender) + ceil(-font.descender) }
    static func baseline(_ font: PlatformFont) -> CGFloat { ceil(font.ascender) }

    /// The size a box needs for `text`: `width` given, the text wraps to it; nil, the box
    /// is as wide as its longest line.
    static func size(of text: String, font: PlatformFont, alignment: NSTextAlignment, width: CGFloat?) -> CGSize {
        // Growing with its text, the box is as wide as its longest line wherever it's aligned.
        let storage = NSTextStorage(string: text.isEmpty ? " " : text,
                                    attributes: attributes(font: font, alignment: width == nil ? .left : alignment,
                                                           scale: 1))
        let layout = NSLayoutManager()
        let metrics = TextBoxLineMetrics(font: font, scale: 1)
        layout.delegate = metrics
        let container = NSTextContainer(size: CGSize(width: width.map { max($0 - 2 * sideInset, 1) } ?? .greatestFiniteMagnitude,
                                                     height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var used = layout.usedRect(for: container)
        if text.isEmpty { used.size.width = 0 }
        // A final empty line (after a Return) has room too.
        if text.hasSuffix("\n") { used.size.height += lineHeight(font) }
        let boxWidth = width ?? (ceil(used.width) + 2 * sideInset + slack + (text.isEmpty ? font.pointSize : 0))
        return CGSize(width: boxWidth, height: topInset + max(ceil(used.height), lineHeight(font)) + bottomInset)
    }

    static func attributes(font: PlatformFont, alignment: NSTextAlignment, scale: CGFloat,
                           color: PlatformColor? = nil) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        // Also sets the height of an empty last line, which the delegate isn't asked about.
        paragraph.minimumLineHeight = lineHeight(font) * scale
        paragraph.maximumLineHeight = lineHeight(font) * scale
        var attributes: [NSAttributedString.Key: Any] = [
            .font: scale == 1 ? font : font.withSize(font.pointSize * scale),
            .paragraphStyle: paragraph,
        ]
        if let color { attributes[.foregroundColor] = color }
        return attributes
    }
}

/// Gives every line PDFKit's height and baseline (see TextBoxLayout), at `scale` view
/// points per page point. A line with characters from a fallback font (Japanese in Times,
/// say) is as tall as the tallest font on it, as PDFKit draws it.
final class TextBoxLineMetrics: NSObject, NSLayoutManagerDelegate {
    private let scale: CGFloat
    private let ascent: CGFloat
    private let descent: CGFloat

    init(font: PlatformFont, scale: CGFloat) {
        self.scale = scale
        ascent = ceil(font.ascender)
        descent = ceil(-font.descender)
    }

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<CGRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        var lineAscent = ascent, lineDescent = descent
        if let storage = layoutManager.textStorage {
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            storage.enumerateAttribute(.font, in: characters) { value, _, _ in
                guard let font = value as? PlatformFont else { return }
                lineAscent = max(lineAscent, ceil(font.ascender / scale - 0.001))
                lineDescent = max(lineDescent, ceil(-font.descender / scale - 0.001))
            }
        }
        let height = (lineAscent + lineDescent) * scale
        lineFragmentRect.pointee.size.height = height
        lineFragmentUsedRect.pointee.size.height = height
        baselineOffset.pointee = lineAscent * scale
        return true
    }
}

// MARK: - The annotation

extension PDFAnnotationKey {
    /// A text box that grows with its text (placed with a click) rather than wrapping
    /// to a width (dragged out, or resized).
    static let noteItGrowsWithText = PDFAnnotationKey(rawValue: "/NoteItGrowsWithText")
}

extension PDFAnnotation {
    /// A text box (typewriter text): a FreeText annotation. Its colour is its background
    /// (clear: none); its text colour is `fontColor`.
    var isTextBox: Bool { subtypeName == "FreeText" }

    var textBoxFont: TextBoxFont { TextBoxFont(font) }

    var textBoxAlignment: TextBoxAlignment { TextBoxAlignment(alignment) }

    var textColor: PlatformColor { fontColor ?? .black }

    /// The background, or nil for none.
    var textBoxBackground: PlatformColor? { color.alphaValue > 0.001 ? color.withAlphaComponent(1) : nil }

    var growsWithText: Bool {
        get { (value(forAnnotationKey: .noteItGrowsWithText) as? NSNumber)?.boolValue ?? false }
        set {
            if newValue {
                setValue(NSNumber(value: true), forAnnotationKey: .noteItGrowsWithText)
            } else {
                removeValue(forAnnotationKey: .noteItGrowsWithText)
            }
        }
    }

    func setTextBoxFont(_ newFont: TextBoxFont) {
        font = newFont.platformFont
        fitText()
    }

    func setTextBoxAlignment(_ newAlignment: TextBoxAlignment) {
        alignment = newAlignment.nsAlignment
    }

    func setTextBoxBackground(_ background: PlatformColor?) {
        color = background?.withAlphaComponent(1) ?? PlatformColor(white: 1, alpha: 0)
    }

    /// Fits the box to its text, keeping its top-left corner: as tall as its lines and,
    /// if it grows with its text, as wide as its longest line.
    func fitText() {
        let size = TextBoxLayout.size(of: contents ?? "", font: textBoxFont.platformFont,
                                      alignment: alignment, width: growsWithText ? nil : bounds.width)
        bounds = CGRect(x: bounds.minX, y: bounds.maxY - size.height, width: size.width, height: size.height)
    }

    /// No border: text boxes have none (PDFKit could only draw it black).
    static var noTextBoxBorder: PDFBorder {
        let border = PDFBorder()
        border.lineWidth = 0
        return border
    }
}

extension AnnotationFactory {
    /// An empty text box whose top-left corner is at `topLeft` (page coordinates): as
    /// wide as `width` (its text wraps), or growing with its text.
    static func textBox(topLeft: CGPoint, width: CGFloat?, font: TextBoxFont, color: PlatformColor,
                        alignment: TextBoxAlignment, background: PlatformColor?) -> PDFAnnotation {
        let platformFont = font.platformFont
        let size = TextBoxLayout.size(of: "", font: platformFont, alignment: alignment.nsAlignment, width: width)
        let bounds = CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.font = platformFont
        annotation.fontColor = color.withAlphaComponent(1)
        annotation.alignment = alignment.nsAlignment
        annotation.setTextBoxBackground(background)
        annotation.border = PDFAnnotation.noTextBoxBorder
        annotation.contents = ""
        annotation.growsWithText = width == nil
        annotation.modificationDate = Date()
        return annotation
    }
}
