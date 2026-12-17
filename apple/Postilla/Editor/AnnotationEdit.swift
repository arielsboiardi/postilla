import Palimpsest
import PalimpsestKit
import PDFKit

/// A change Postilla makes to an annotation: to one PDFKit keeps, through its properties
/// (`apply`), and to one Palimpsest keeps (the trial setting), by changing the keys of the
/// file it is about and no others (`write`). Positions are where the annotation ends up,
/// not how far it went, so one can be applied again and again (while dragging).
enum AnnotationEdit {
    /// Moved, or resized, to these bounds (page coordinates).
    case bounds(CGRect)
    case color(PlatformColor)
    case opacity(CGFloat)
    case width(CGFloat)
    case dash(LineDash)
    /// An area's outline, on (at this width) or off.
    case outline(Bool, width: CGFloat, dash: LineDash)
    /// An area's fill, on or off; nil colour: the one it has, or the outline's.
    case fill(Bool, opacity: CGFloat, color: PlatformColor?)
    /// An area's fill colour; nil: the outline's.
    case fillColor(PlatformColor?)
    /// A Line through these points; nil arrows: those it has.
    case line([CGPoint], arrows: LineArrows?)
    /// A text mark over these lines of text.
    case lines([CGRect])
    /// The note on an annotation; nil: none.
    case note(String?)
    /// A text box's text, the box fitted to it.
    case text(String)
    /// A text box dragged to this frame: its text wraps to the width.
    case textFrame(CGRect)
    case font(TextBoxFont)
    case textColor(PlatformColor)
    case alignment(TextBoxAlignment)
    case background(PlatformColor?)

    /// Makes the change to PDFKit's properties.
    func apply(to a: PDFAnnotation) {
        switch self {
        case .bounds(let rect): a.bounds = rect
        case .color(let color): a.setColor(color.withAlphaComponent(1))
        case .opacity(let opacity): a.setOpacity(opacity)
        case .width(let width): a.changeLineWidth(width)
        case .dash(let dash): a.setLineDash(dash)
        case .outline(let on, let width, let dash): a.setOutline(on, width: width, dash: dash)
        case .fill(let on, let opacity, let color): a.setFill(on, opacity: opacity, color: color)
        case .fillColor(let color): a.setFillColor(color)
        case .line(let points, let arrows): AnnotationFactory.setSpline(points, arrows: arrows, of: a)
        case .lines(let rects): AnnotationFactory.setLines(rects, of: a)
        case .note(let text): a.contents = text
        case .text(let text):
            a.contents = text
            a.fitText()
        case .textFrame(let rect):
            a.bounds = rect
            a.growsWithText = false
            a.fitText()
        case .font(let font): a.setTextBoxFont(font)
        case .textColor(let color): a.fontColor = color.withAlphaComponent(1)
        case .alignment(let alignment): a.setTextBoxAlignment(alignment)
        case .background(let color): a.setTextBoxBackground(color)
        }
    }

    /// Makes the change to an annotation's dictionary `d`, touching only the keys it is
    /// about. `now` is the annotation `d` describes, on no page: Postilla's geometry (a
    /// curve's strokes, a box's size) is worked out on it. Returns whether the drawing the
    /// annotation has still shows it (a reader fits it to the /Rect, 12.5.5).
    func write(into d: inout PDFDictionary, now: PDFAnnotation) -> Bool {
        let before = now.bounds
        switch self {
        case .bounds(let rect):
            let isSameSize = abs(rect.width - before.width) < 0.01 && abs(rect.height - before.height) < 0.01
            if isSameSize {
                Annotation.move(&d, dx: Double(rect.minX - before.minX), dy: Double(rect.minY - before.minY))
                return true
            }
            d["Rect"] = .rect(rect.standardized)
            if now.isCaret { d["RD"] = nil }
            return now.isStamp

        case .color(let color):
            let follows = now.isFilled && (now.fillFollowsOutline || !now.hasOutline)
            guard d["C"] == nil || !PDFAnnotation.sameColor(color, now.color) else { return true }
            d["C"] = StoreKeys.components(color)
            if follows { d["IC"] = StoreKeys.components(color) }
            return false

        case .opacity(let opacity):
            guard abs(min(max(opacity, 0), 1) - now.opacity) > 0.001 else { return true }
            // The file's opacity was the fill's too.
            if now.isFilled, now.storedValue(.postillaFillOpacity) == nil, let shared = d["CA"] { d["PostillaFillOpacity"] = shared }
            apply(to: now)
            d["CA"] = nil
            StoreKeys.copyAppKey(.postillaOpacity, of: now, into: &d)
            return false

        case .width, .dash:
            guard now.supportsWidth else { return true }
            let arrows = now.lineArrows
            let was = (now.lineWidth, now.lineDash)
            apply(to: now)
            guard was != (now.lineWidth, now.lineDash) else { return true }
            StoreKeys.writeBorder(of: now, into: &d)
            if now.isSpline { StoreKeys.writeLine(now, arrowsBefore: arrows, into: &d) }
            if now.bounds != before { d["Rect"] = .rect(now.bounds) }
            return false

        case .outline(let on, let width, let dash):
            guard now.isArea, on || now.isFilled, on != now.hasOutline || (on && (width, dash) != (now.lineWidth, now.lineDash)) else { return true }
            apply(to: now)
            if on {
                StoreKeys.writeBorder(of: now, into: &d)
            } else {
                d["BS"] = .dictionary(["Type": .name("Border"), "S": .name("S"), "W": .integer(0)])
                d["Border"] = nil
            }
            StoreKeys.copyAppKey(.postillaNoOutline, of: now, into: &d)
            d["Rect"] = .rect(now.bounds)
            return false

        case .fill(let on, _, let color):
            guard now.isArea, on || now.hasOutline, on || now.isFilled else { return true }
            let keepsColor = on && now.isFilled && color == nil
            apply(to: now)
            if !keepsColor { d["IC"] = now.fillColor.map(StoreKeys.components) }
            StoreKeys.copyAppKey(.postillaFillOpacity, of: now, into: &d)
            return false

        case .fillColor(let color):
            guard now.isFilled, let old = now.fillColor, !PDFAnnotation.sameColor(color ?? now.color, old) else { return true }
            d["IC"] = StoreKeys.components(color ?? now.color)
            return false

        case .line(let points, let arrows):
            let had = now.lineArrows
            guard points != now.splinePoints || (arrows ?? had) != had else { return true }
            apply(to: now)
            StoreKeys.writeLine(now, arrowsBefore: had, into: &d)
            return false

        case .lines:
            apply(to: now)
            d["Rect"] = .rect(now.bounds)
            d["QuadPoints"] = StoreKeys.quadPoints(of: now)
            return false

        case .note(let text):
            guard (text ?? "") != (now.contents ?? "") else { return true }
            StoreKeys.setContents(text, in: &d)
            return true

        case .text(let text):
            guard text != (now.contents ?? "") else { return true }
            apply(to: now)
            StoreKeys.setContents(text, in: &d)
            d["Rect"] = .rect(now.bounds)
            return false

        case .textFrame:
            apply(to: now)
            StoreKeys.copyAppKey(.postillaGrowsWithText, of: now, into: &d)
            if now.bounds != before { d["Rect"] = .rect(now.bounds) }
            return now.bounds == before

        case .font(let font):
            guard font != now.textBoxFont else { return true }
            apply(to: now)
            d["DA"] = FileBridge.defaultAppearance(of: now).map { .string(PDFString(bytes: Array($0.utf8))) }
            StoreKeys.dropRichText(in: &d)
            d["Rect"] = .rect(now.bounds)
            return false

        case .textColor(let color):
            guard !PDFAnnotation.sameColor(color, now.textColor) else { return true }
            apply(to: now)
            // Its font stays the file's, which may not be one this system has.
            let old = d["DA"]?.stringValue.map { String(decoding: $0.bytes, as: UTF8.self) }
            let da = old.map { StoreKeys.defaultAppearance($0, color: color) } ?? FileBridge.defaultAppearance(of: now)
            d["DA"] = da.map { .string(PDFString(bytes: Array($0.utf8))) }
            StoreKeys.dropRichText(in: &d)
            return false

        case .alignment(let alignment):
            guard alignment != now.textBoxAlignment else { return true }
            apply(to: now)
            d["Q"] = StoreKeys.quadding(of: now)
            return false

        case .background(let color):
            switch (color, now.textBoxBackground) {
            case (nil, nil): return true
            case let (new?, old?) where PDFAnnotation.sameColor(new, old): return true
            default: break
            }
            d["C"] = color.map(StoreKeys.components)
            return false
        }
    }
}
