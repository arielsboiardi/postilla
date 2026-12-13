import SwiftUI
import PDFKit

/// Which mode's tools are open: none (reading), Annotate, or Fill & Sign (signatures and
/// stamps, as in Acrobat). Select and Hand work in all three.
enum EditorMode: String, CaseIterable, Identifiable {
    case read, annotate, sign

    var id: String { rawValue }

    var title: String {
        switch self {
        case .read: "View"
        case .annotate: "Annotate"
        case .sign: "Fill & Sign"
        }
    }

    var systemImage: String {
        switch self {
        case .read: "book"
        case .annotate: "highlighter"
        case .sign: "signature"
        }
    }
}

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select, hand, highlight, underline, strikeOut, ink, note, area, text, signature, stamp
    /// Fill & Sign: text and the date typed anywhere on a form, ticks and crosses for its
    /// boxes, and images.
    case formText, date, check, cross, image
    /// Not a tool of its own: the Proofreading tool's style for Insert Text, which has its
    /// own colour (insertions in blue, deletions in red).
    case insertText

    var id: String { rawValue }

    /// The tools shown in the Annotate pill, in order.
    static let annotateTools: [AnnotationTool] = [.highlight, .underline, .strikeOut, .ink, .note, .area, .text]
    /// The tools shown in the Fill & Sign pill. With none of them picked, a click fills
    /// in form fields.
    static let signTools: [AnnotationTool] = [.formText, .signature, .date, .check, .cross, .stamp, .image]
    static func tools(for mode: EditorMode) -> [AnnotationTool] {
        switch mode {
        case .read: viewTools
        case .annotate: annotateTools
        case .sign: signTools
        }
    }
    /// The pointer tools shown in the View pill.
    static let viewTools: [AnnotationTool] = [.select, .hand]

    /// Pointer tools for reading (as opposed to tools that create annotations).
    var isViewTool: Bool { self == .select || self == .hand }
    /// The mode the tool belongs to.
    var mode: EditorMode { isViewTool ? .read : Self.signTools.contains(self) ? .sign : .annotate }

    var title: String {
        switch self {
        case .select: "Select"
        case .hand: "Hand"
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strikeOut: "Proofreading"
        case .ink: "Pen"
        case .note: "Note"
        case .area: "Area"
        case .text: "Text"
        case .signature: "Signature"
        case .stamp: "Stamp"
        case .formText: "Text"
        case .date: "Date"
        case .check: "Checkmark"
        case .cross: "Cross"
        case .image: "Image"
        case .insertText: TextEdit.insert.title
        }
    }

    var systemImage: String {
        switch self {
        case .select: "cursorarrow"
        case .hand: "hand.raised"
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strikeOut: "strikethrough"
        case .ink: "pencil.tip"
        case .note: "note.text"
        case .area: "rectangle.dashed"
        case .text: "character.textbox"
        case .signature: "signature"
        case .stamp: Self.stampSymbol
        case .formText: "character.textbox"
        case .date: "calendar"
        case .check: "checkmark.square"
        case .cross: "xmark.square"
        case .image: "photo"
        case .insertText: TextEdit.insert.systemImage
        }
    }

    /// The PDF annotation subtype for text-markup tools.
    var markupSubtype: PDFAnnotationSubtype? {
        switch self {
        case .highlight: .highlight
        case .underline: .underline
        case .strikeOut: .strikeOut
        default: nil
        }
    }

    var isTextMarkup: Bool { markupSubtype != nil }
    /// Tools with which a click on a form field fills it in (the others draw over it).
    var fillsForms: Bool { self != .ink && self != .area && self != .note && self != .date && !placesStamps }
    /// Tools that place a stamp or signature where clicked (ticks, crosses and images are
    /// stamps too).
    var placesStamps: Bool { [.signature, .stamp, .check, .cross, .image].contains(self) }
    /// Tools that place a text box: Annotate's Text, Fill & Sign's Text and Date. They share
    /// the Text tool's style.
    var placesText: Bool { self == .text || self == .formText || self == .date }
    /// The tool whose style this one uses.
    var styleTool: AnnotationTool { placesText ? .text : self }

    /// The app's own rubber stamp (Assets.xcassets).
    static let stampSymbol = "stamp.rubber"
    var usesWidth: Bool { self == .ink || self == .area }
    /// Tools that draw by dragging on the page (rather than selecting text).
    var drawsByDragging: Bool { self == .ink || self == .area }

    var shortcut: KeyEquivalent? {
        switch self {
        case .select, .hand, .insertText, .formText, .date, .check, .cross, .image: nil
        case .highlight: "1"
        case .underline: "2"
        case .strikeOut: "3"
        case .ink: "4"
        case .note: "5"
        case .area: "6"
        case .text: "7"
        case .signature: "8"
        case .stamp: "9"
        }
    }

    var defaultStyle: ToolStyle {
        switch self {
        case .highlight: ToolStyle(.yellow, width: 1)
        case .underline: ToolStyle(.blue, width: 1)
        case .strikeOut: ToolStyle(.red, width: 1)
        case .insertText: ToolStyle(.blue, width: 1)
        case .ink: ToolStyle(.blue, width: 2)
        case .area: ToolStyle(.red, width: 2)
        case .text: ToolStyle(color: .black, width: 1)
        case .formText, .date: ToolStyle(color: .black, width: 1)
        case .note, .select, .hand, .signature, .stamp, .check, .cross, .image: ToolStyle(.yellow, width: 1)
        }
    }
}

/// How the Underline tool marks text: a straight line or a wavy one (a PDF Squiggly).
enum UnderlineStyle: String, CaseIterable, Identifiable {
    case straight, squiggly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .straight: "Underline"
        case .squiggly: "Squiggly"
        }
    }

    var systemImage: String {
        switch self {
        case .straight: "underline"
        case .squiggly: Self.squigglySymbol
        }
    }

    /// The app's own symbol (Assets.xcassets): a U over a wavy line.
    static let squigglySymbol = "underline.squiggly"

    var subtype: PDFAnnotationSubtype {
        switch self {
        case .straight: .underline
        case .squiggly: .squiggly
        }
    }
}

/// What the Proofreading tool does: proofreading marks, as Acrobat makes them. Strikethrough
/// marks text for deletion; Replace strikes it out and adds a caret with the new text;
/// Insert puts a caret between two characters with the text to add.
enum TextEdit: String, CaseIterable, Identifiable {
    case strikeOut, replace, insert

    var id: String { rawValue }

    var title: String {
        switch self {
        case .strikeOut: "Strikethrough"
        case .replace: "Replace Text"
        case .insert: "Insert Text"
        }
    }

    var systemImage: String {
        switch self {
        case .strikeOut: "strikethrough"
        case .replace: "character.cursor.ibeam"
        case .insert: "control"
        }
    }

    var help: String {
        switch self {
        case .strikeOut: "Select text to strike it out"
        case .replace: "Select text, then type what replaces it"
        case .insert: "Click between two characters, then type what to insert"
        }
    }
}

extension PDFAnnotationSubtype {
    /// PDFKit has no names for these (nor draws them: StickyNoteDrawing does).
    static let squiggly = PDFAnnotationSubtype(rawValue: "Squiggly")
    static let caret = PDFAnnotationSubtype(rawValue: "Caret")
}

/// How the Pen draws: following the pointer, or a smooth line through points placed one by one.
enum PenStroke: String, CaseIterable, Identifiable {
    case freehand, line

    var id: String { rawValue }

    var title: String {
        switch self {
        case .freehand: "Freehand"
        case .line: "Line"
        }
    }

    var systemImage: String {
        switch self {
        case .freehand: "pencil.tip"
        case .line: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    var help: String {
        switch self {
        case .freehand: "Drag to draw"
        case .line: "Click to place points, double-click or press Return to finish; drag a point to move it"
        }
    }
}

/// Colour, opacity and line width for a tool. Each tool remembers its own. The area
/// tool also has its outline and fill (one of them, at least) and the fill's opacity.
struct ToolStyle: Equatable {
    /// A palette colour or any colour picked with the colour picker.
    var color: PlatformColor
    var opacity: Double = 1
    var width: CGFloat
    var outline = true
    var fill = false
    var fillOpacity: Double = 0.5
    /// The fill's own colour; nil: the same as `color`, and changing with it.
    var fillColor: PlatformColor?
    var dash = LineDash.solid
    /// A text box's font, alignment and background (nil: none).
    var textFont = TextBoxFont()
    var alignment = TextBoxAlignment.left
    var background: PlatformColor?
    /// The Pen's Lines: arrowheads at their ends (an open Line only, and a solid one: see
    /// `lineArrows`).
    var arrows = LineArrows.none

    /// The arrows a new Line gets: none on a dashed or dotted line (the choice is kept for
    /// when it's solid again).
    var lineArrows: LineArrows { dash == .solid ? arrows : .none }

    init(_ preset: MarkupColor, width: CGFloat) {
        self.init(color: preset.platformColor, width: width)
    }

    init(color: PlatformColor, width: CGFloat) {
        self.color = color
        self.width = width
    }

    var platformColor: PlatformColor { color.withAlphaComponent(opacity) }

    /// The area tool's icon: outlined, filled, or both.
    var areaSystemImage: String {
        !fill ? "rectangle.dashed" : outline ? "rectangle.inset.filled" : "rectangle.fill"
    }

    /// Gives a new annotation this style's opacity, dashes and, for an area, its fill and outline.
    func apply(to annotation: PDFAnnotation) {
        annotation.setOpacity(opacity)
        if dash != .solid { annotation.setLineDash(dash) }
        guard annotation.isArea else { return }
        if fill { annotation.setFill(true, opacity: fillOpacity, color: fillColor) }
        if fill && !outline { annotation.setOutline(false, width: width) }
    }
}

/// How a line is drawn. Dashes and gaps are in proportion to the width (at least 1 pt).
enum LineDash: String, CaseIterable, Identifiable {
    case solid, dashed, dotted

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// The dash pattern for a line `width` wide; nil for a solid line.
    func pattern(width: CGFloat) -> [CGFloat]? {
        let unit = max(width, 1)
        switch self {
        case .solid: return nil
        case .dashed: return [3 * unit, 3 * unit]
        case .dotted: return [unit, 2 * unit]
        }
    }

    /// Reads a pattern back: short dashes are dots.
    init(firstDash: CGFloat, width: CGFloat) {
        self = firstDash <= 1.5 * max(width, 1) ? .dotted : .dashed
    }
}

/// Arrowheads at the ends of an open Line. A straight Line keeps them as a standard PDF
/// Line's line endings (/LE); a curve has them drawn into its ink, so any reader shows them.
enum LineArrows: String, CaseIterable, Identifiable {
    case none, end, start, both

    var id: String { rawValue }

    init(start: Bool, end: Bool) {
        self = start ? (end ? .both : .start) : (end ? .end : .none)
    }

    var atStart: Bool { self == .start || self == .both }
    var atEnd: Bool { self == .end || self == .both }

    var title: String {
        switch self {
        case .none: "No Arrows"
        case .end: "Arrow at the End"
        case .start: "Arrow at the Start"
        case .both: "Arrows at Both Ends"
        }
    }

    var shortTitle: String {
        switch self {
        case .none: "None"
        case .end: "End"
        case .start: "Start"
        case .both: "Both"
        }
    }

    var systemImage: String {
        switch self {
        case .start: "arrow.left"
        case .both: "arrow.left.and.right"
        case .none, .end: "arrow.right"
        }
    }
}

/// Preset colours offered as dots; any other colour comes from the colour picker.
enum MarkupColor: String, CaseIterable, Identifiable {
    case yellow, green, blue, pink, red

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var platformColor: PlatformColor {
        switch self {
        case .yellow: PlatformColor(red: 1.00, green: 0.82, blue: 0.10, alpha: 1)
        case .green: PlatformColor(red: 0.30, green: 0.80, blue: 0.35, alpha: 1)
        case .blue: PlatformColor(red: 0.20, green: 0.52, blue: 0.98, alpha: 1)
        case .pink: PlatformColor(red: 0.98, green: 0.40, blue: 0.72, alpha: 1)
        case .red: PlatformColor(red: 0.92, green: 0.22, blue: 0.20, alpha: 1)
        }
    }

    var color: Color { Color(platformColor) }

    /// The palette colour matching `color`, ignoring opacity.
    static func nearest(to color: PlatformColor) -> MarkupColor? {
        allCases.first { $0.platformColor.isApproximately(color) }
    }
}
