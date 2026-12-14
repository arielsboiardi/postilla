import SwiftUI
import UniformTypeIdentifiers
import PDFKit

#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
typealias PlatformImage = NSImage
typealias PlatformBezierPath = NSBezierPath

extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}

extension PlatformBezierPath {
    func addLine(to point: CGPoint) { line(to: point) }
}

extension NSValue {
    convenience init(pdfPoint: CGPoint) { self.init(point: pdfPoint) }
    var pdfPoint: CGPoint { pointValue }
    var pdfRect: CGRect { rectValue }
}

func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

/// Puts a PDF (copied pages) on the pasteboard, as Preview does.
func copyPDFToPasteboard(_ data: Data) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setData(data, forType: .pdf)
}

/// The PDF on the pasteboard, if there is one.
func pdfFromPasteboard() -> Data? { NSPasteboard.general.data(forType: .pdf) }
#else
import UIKit
typealias PlatformColor = UIColor
typealias PlatformImage = UIImage
typealias PlatformBezierPath = UIBezierPath

extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}

extension NSValue {
    convenience init(pdfPoint: CGPoint) { self.init(cgPoint: pdfPoint) }
    var pdfPoint: CGPoint { cgPointValue }
    var pdfRect: CGRect { cgRectValue }
}

func copyToPasteboard(_ string: String) {
    UIPasteboard.general.string = string
}

/// Puts a PDF (copied pages) on the pasteboard.
func copyPDFToPasteboard(_ data: Data) {
    UIPasteboard.general.setData(data, forPasteboardType: UTType.pdf.identifier)
}

/// The PDF on the pasteboard, if there is one.
func pdfFromPasteboard() -> Data? { UIPasteboard.general.data(forPasteboardType: UTType.pdf.identifier) }
#endif

extension PlatformColor {
    var alphaValue: CGFloat { cgColor.alpha }

    /// Compares RGB only (ignores opacity).
    func isApproximately(_ other: PlatformColor) -> Bool {
        func rgb(_ c: PlatformColor) -> (CGFloat, CGFloat, CGFloat)? {
            guard let converted = c.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      intent: .defaultIntent, options: nil),
                  let comps = converted.components, comps.count >= 3 else { return nil }
            return (comps[0], comps[1], comps[2])
        }
        guard let a = rgb(self), let b = rgb(other) else { return false }
        return abs(a.0 - b.0) < 0.05 && abs(a.1 - b.1) < 0.05 && abs(a.2 - b.2) < 0.05
    }
}

extension Image {
    /// An SF Symbol, or one of the app's own (Assets.xcassets).
    init(symbol name: String) {
        if name == UnderlineStyle.squigglySymbol || name == AnnotationTool.stampSymbol {
            self.init(name)
        } else {
            self.init(systemName: name)
        }
    }
}

extension PDFAnnotation {
    /// The subtype without the leading slash, e.g. "Highlight", "Ink".
    var subtypeName: String {
        let raw = type ?? ""
        return raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
    }

    /// Annotation kinds the user creates and manages (as opposed to links and form fields).
    static let userEditableSubtypes: Set<String> = [
        "Highlight", "Underline", "StrikeOut", "Squiggly",
        "Text", "FreeText", "Ink", "Square", "Circle", "Line", "Caret", "Stamp",
    ]

    var isUserAnnotation: Bool { Self.userEditableSubtypes.contains(subtypeName) }

    var isTextMarkup: Bool { ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(subtypeName) }

    /// For text markup: one rect per marked line, in page coordinates.
    /// Falls back to the whole bounds when there are no quad points.
    var lineRects: [CGRect] {
        let points = (quadrilateralPoints ?? []).map(\.pdfPoint)
        guard isTextMarkup, points.count >= 4 else { return [bounds] }
        return stride(from: 0, to: points.count - 3, by: 4).map { i in
            let quad = points[i..<i + 4]
            let xs = quad.map(\.x), ys = quad.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .offsetBy(dx: bounds.minX, dy: bounds.minY)
        }
    }

    /// Whether a page-space point is on the annotation (on a marked line, for text markup).
    /// An unfilled rectangle is hit only near its outline, so text inside it stays selectable.
    func hitTest(_ point: CGPoint, tolerance: CGFloat = 3) -> Bool {
        if isArea {
            let reach = tolerance + lineWidth / 2
            let outer = bounds.insetBy(dx: -reach, dy: -reach)
            let inner = bounds.insetBy(dx: lineWidth + reach, dy: lineWidth + reach)
            return outer.contains(point) && !(inner.width > 0 && inner.height > 0 && inner.contains(point))
        }
        // A Line is hit near the curve, so text around it stays selectable.
        if let points = splinePoints {
            return Spline.distance(from: point, toPolyline: Spline.samples(through: points, closed: splineIsClosed)) <= tolerance + lineWidth / 2
        }
        return lineRects.contains { $0.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
    }

    /// A marked region (the Area tool, or any rectangle): outlined, filled, or both.
    var isArea: Bool { subtypeName == "Square" }

    /// For an area: the region inside its outline, in page coordinates.
    var areaContentRect: CGRect {
        let inset = min(lineWidth, bounds.width / 4, bounds.height / 4)
        return bounds.insetBy(dx: inset, dy: inset)
    }

    /// Free-standing annotations can be dragged; text markup and carets stay on their text.
    var isMovable: Bool { isUserAnnotation && !isTextMarkup && !isCaret }

    var supportsWidth: Bool { ["Ink", "Square", "Circle", "Line"].contains(subtypeName) }

    /// 0 for an area without an outline.
    var lineWidth: CGFloat { border?.lineWidth ?? 1 }

    /// Makes PDFKit redraw an area from its current bounds, colour and width.
    ///
    /// An area loaded from a file keeps the picture saved with it (its /AP appearance
    /// stream), and PDFKit squeezes that picture into new bounds instead of redrawing,
    /// so a resized area showed up small and off-centre. Without the saved picture,
    /// PDFKit draws it afresh (and saves a new one).
    func refreshAppearance() {
        // Text markup loaded from a file has a saved picture too, which would keep showing
        // the old range after its quads change. So do drawings: a Line whose points were
        // moved kept its old curve, stretched to the new bounds, and a straight one its old ends.
        // A text box's saved picture would keep its old text and font.
        guard isArea || isTextMarkup || isTextBox || isCaret || subtypeName == "Ink" || subtypeName == "Line"
        else { return }
        removeValue(forAnnotationKey: .appearanceDictionary)
        if isTextBox { TextBoxDrawing.take(self) }
    }

    /// `color`, or clear where it has none. PDFKit's `color` is nil once it's clear (a text
    /// box without a background), though Swift takes it as never nil: kept in a value, that
    /// nil made the whole value read as nil (a snapshot of the box, so typing in it again
    /// was taken for a new box).
    var colorOrClear: PlatformColor { value(forKey: "color") as? PlatformColor ?? .clear }

    // MARK: Opacity, fill and outline
    //
    // While a document is open, opacity is the alpha of `color` (an area's outline) and an
    // area's fill opacity the alpha of `interiorColor`: PDFKit draws and saves those. It can't keep them when the
    // file is read again (nor write /CA), so they're also stored in Postilla's keys, which
    // the Windows and Linux app reads and writes too, and put back when a document opens.

    /// The annotation's (an area's outline), 0–1.
    var opacity: CGFloat { storedNumber(.postillaOpacity) ?? 1 }
    var isFilled: Bool { isArea && interiorColor != nil }
    /// A filled area's fill colour, opaque (its opacity is `fillOpacity`).
    var fillColor: PlatformColor? { isFilled ? interiorColor?.withAlphaComponent(1) : nil }
    /// Whether the fill has the outline's colour, and so changes with it.
    var fillFollowsOutline: Bool {
        guard let fill = fillColor else { return true }
        return Self.sameColor(fill, color)
    }

    static func sameColor(_ a: PlatformColor, _ b: PlatformColor) -> Bool {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ca = a.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              let cb = b.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              ca.count >= 3, cb.count >= 3 else { return false }
        return (0..<3).allSatisfy { abs(ca[$0] - cb[$0]) < 0.004 }
    }
    /// An area fill's own, 0–1. A fill made elsewhere is opaque.
    var fillOpacity: CGFloat { storedNumber(.postillaFillOpacity) ?? 1 }
    /// An area without an outline is filled only, with a line width of 0.
    var hasOutline: Bool {
        guard isArea else { return true }
        let marked = (storedValue(.postillaNoOutline) as? NSNumber)?.boolValue ?? false
        return !(marked || (isFilled && lineWidth == 0))
    }

    private func storedNumber(_ key: PDFAnnotationKey) -> CGFloat? {
        (storedValue(key) as? NSNumber).map { min(max(CGFloat($0.doubleValue), 0), 1) }
    }

    /// The colours' alpha, the fill's colour and a missing outline, from the stored values:
    /// when a document opens, and after any change to them.
    func applyStoredStyle() {
        // A text box's colour is its background, which has no opacity of its own.
        guard !isTextBox else { return }
        let base = color.withAlphaComponent(1)
        if abs(color.alphaValue - opacity) > 0.001 { color = base.withAlphaComponent(opacity) }
        // The fill keeps its own colour (the file keeps that); only its opacity is put back.
        if let fill = fillColor, abs((interiorColor?.alphaValue ?? 1) - fillOpacity) > 0.001 {
            interiorColor = fill.withAlphaComponent(fillOpacity)
        }
        if !hasOutline, border?.style != .dashed || border?.lineWidth != 0 { border = Self.noOutline }
    }

    /// PDFKit draws a line even at width 0; dashes of no length draw none.
    private static var noOutline: PDFBorder {
        let border = PDFBorder()
        border.lineWidth = 0
        border.style = .dashed
        border.dashPattern = [0, 1000]
        return border
    }

    /// The colour (an area's outline), opaque; a fill that had the old colour takes the new
    /// one too, a fill of its own keeps it.
    func setColor(_ newColor: PlatformColor) {
        // Without an outline, the fill is all there is to colour.
        let follows = fillFollowsOutline || !hasOutline
        color = newColor.withAlphaComponent(color.alphaValue)
        if follows, isFilled { interiorColor = newColor.withAlphaComponent(fillOpacity) }
        applyStoredStyle()
    }

    /// An area's fill colour; nil: the outline's.
    func setFillColor(_ fill: PlatformColor?) {
        guard isFilled else { return }
        interiorColor = (fill ?? color).withAlphaComponent(1).withAlphaComponent(fillOpacity)
    }

    func setOpacity(_ value: CGFloat) {
        if value >= 0.999 {
            setStored(nil, .postillaOpacity)
        } else {
            setStored(NSNumber(value: Double(max(value, 0))), .postillaOpacity)
        }
        applyStoredStyle()
    }

    /// Fills an area at `fillOpacity` (in `fillColor`, or its own colour), or takes the
    /// fill away. An area keeps an outline or a fill: without an outline, it keeps its fill.
    func setFill(_ filled: Bool, opacity fillOpacity: CGFloat, color fillColor: PlatformColor? = nil) {
        guard isArea, filled || hasOutline else { return }
        if filled {
            interiorColor = (fillColor ?? self.fillColor ?? color).withAlphaComponent(1)
            setStored(NSNumber(value: Double(min(max(fillOpacity, 0), 1))), .postillaFillOpacity)
        } else {
            interiorColor = nil
            setStored(nil, .postillaFillOpacity)
        }
        applyStoredStyle()
    }

    /// Draws an area's outline at `width`, or none (it must have a fill then). The line
    /// stays centred on the same rectangle.
    func setOutline(_ outlined: Bool, width: CGFloat, dash: LineDash = .solid) {
        guard isArea, outlined || isFilled else { return }
        if outlined {
            setStored(nil, .postillaNoOutline)
            changeLineWidth(width, dash: dash)
        } else {
            let box = areaBox
            setStored(NSNumber(value: true), .postillaNoOutline)
            border = Self.noOutline
            bounds = box
        }
    }

    /// Puts back stored values as they were (for undo): applyStoredStyle() then draws them.
    func restoreStyle(opacity: CGFloat, filled: Bool, fillOpacity: CGFloat, outlined: Bool,
                      fillColor: PlatformColor? = nil) {
        if opacity >= 0.999 {
            setStored(nil, .postillaOpacity)
        } else {
            setStored(NSNumber(value: Double(opacity)), .postillaOpacity)
        }
        guard isArea else { return }
        if filled {
            interiorColor = (fillColor ?? interiorColor ?? color).withAlphaComponent(1)
            setStored(NSNumber(value: Double(fillOpacity)), .postillaFillOpacity)
        } else {
            interiorColor = nil
            setStored(nil, .postillaFillOpacity)
        }
        if outlined {
            setStored(nil, .postillaNoOutline)
        } else {
            setStored(NSNumber(value: true), .postillaNoOutline)
        }
    }

    /// Where an area's line is centred: its bounds less half the line width.
    var areaBox: CGRect { bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2) }

    /// Changes the line width (and dashes); an area's line stays centred on the same rectangle.
    func changeLineWidth(_ width: CGFloat, dash: LineDash? = nil) {
        guard isArea else { return setLineWidth(width, dash: dash) }
        let box = areaBox
        setLineWidth(width, dash: dash)
        bounds = box.insetBy(dx: -width / 2, dy: -width / 2)
    }

    /// Solid, dashed or dotted: a dash pattern in proportion to the line width (/BS /D),
    /// which the Windows and Linux app reads and writes too.
    var lineDash: LineDash {
        guard hasOutline, let border, border.style == .dashed, border.lineWidth > 0,
              let first = (border.dashPattern?.first as? NSNumber).map({ CGFloat($0.doubleValue) })
        else { return .solid }
        return LineDash(firstDash: first, width: border.lineWidth)
    }

    /// Only a solid Line has arrows: dashed or dotted, it loses them.
    func setLineDash(_ dash: LineDash) {
        guard supportsWidth, hasOutline else { return }
        setLineWidth(lineWidth, dash: dash)
        if dash != .solid, lineArrows != .none, let points = splinePoints {
            AnnotationFactory.setSpline(points, arrows: LineArrows.none, of: self)
        }
    }

    /// Sets the width, keeping the dashes (or setting new ones) in proportion to it.
    func setLineWidth(_ width: CGFloat, dash: LineDash? = nil) {
        let dash = dash ?? lineDash
        let newBorder = PDFBorder()
        newBorder.lineWidth = width
        if let pattern = dash.pattern(width: width) {
            newBorder.style = .dashed
            newBorder.dashPattern = pattern
        }
        border = newBorder
        paths?.forEach { $0.lineWidth = width }
        // Refit a Line's bounds to the new width.
        if let points = splinePoints { AnnotationFactory.setSpline(points, of: self) }
    }

    var displayName: String {
        switch subtypeName {
        case "Highlight": "Highlight"
        case "Underline": "Underline"
        case "StrikeOut": replacingCaret != nil ? TextEdit.replace.title : TextEdit.strikeOut.title
        case "Squiggly": "Squiggly"
        case "Caret": isReplaceCaret ? TextEdit.replace.title : TextEdit.insert.title
        case "Text": "Note"
        case "FreeText": "Text Box"
        case "Ink": isSpline ? "Line" : "Drawing"
        case "Square": "Area"
        case "Circle": "Oval"
        case "Line": "Line"
        case "Stamp": isSignature ? "Signature" : "Stamp"
        default: subtypeName
        }
    }

    var systemImage: String {
        switch subtypeName {
        case "Highlight": "highlighter"
        case "Underline": "underline"
        case "StrikeOut": replacingCaret != nil ? TextEdit.replace.systemImage : TextEdit.strikeOut.systemImage
        case "Squiggly": UnderlineStyle.squigglySymbol
        case "Caret": isReplaceCaret ? TextEdit.replace.systemImage : TextEdit.insert.systemImage
        case "Text": "note.text"
        case "FreeText": "textformat"
        case "Ink": isSpline ? PenStroke.line.systemImage : "scribble"
        case "Line": PenStroke.line.systemImage
        case "Square": "rectangle.dashed"
        case "Stamp": isSignature ? "signature" : AnnotationTool.stampSymbol
        default: "pencil"
        }
    }
}
