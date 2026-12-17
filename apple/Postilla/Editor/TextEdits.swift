import PDFKit

// Marks made by the Proofreading tool, stored as the PDF standard (ISO 32000) and
// Acrobat store them:
//
// - Insert Text: a Caret annotation between two characters, with an /NM; its note
//   (/Contents) is the text to insert.
// - Replace Text: a StrikeOut over the old text and a Caret at its end whose note is the
//   new text. The strikeout has /IRT (its caret), /RT /Group and /IT /StrikeOutTextEdit;
//   the caret /IT /Replace. The two are one mark: listed, deleted and recoloured
//   together. PDFKit can't read or write /IRT: `ReplaceLinks` does, keeping the link in
//   memory meanwhile (the caret's /NM, in the strikeout's `/PostillaReplacedBy`).
//
// PDFKit draws neither carets nor squiggly underlines; `StickyNoteDrawing` calls
// `MarkupDrawing` for them, and PDFKit saves that drawing as their appearance.

extension PDFAnnotationKey {
    /// On a Replace strikeout, in memory only: the /NM of its caret (see `ReplaceLinks`).
    static let postillaReplacedBy = PDFAnnotationKey(rawValue: ReplaceLinks.strikeMarker)
    /// The intent: /Replace on a caret, /StrikeOutTextEdit on its strikeout. (PDFKit
    /// writes a value starting with "/" as a name, and reads it back so.)
    static let intent = PDFAnnotationKey(rawValue: "/IT")
    /// The reply type: /Group on a Replace strikeout.
    static let replyType = PDFAnnotationKey(rawValue: "/RT")
    static let annotationName = PDFAnnotationKey(rawValue: "/NM")
}

extension PDFAnnotation {
    var isCaret: Bool { subtypeName == "Caret" }

    /// The annotation's unique name (/NM), if it has one.
    var annotationName: String? { value(forAnnotationKey: .annotationName) as? String }

    /// A Replace caret (as opposed to an Insert one).
    var isReplaceCaret: Bool {
        isCaret && (["/Replace", "Replace"].contains(value(forAnnotationKey: .intent) as? String) || replacedText != nil)
    }

    /// For a Replace strikeout: its caret, on the same page.
    var replacingCaret: PDFAnnotation? {
        guard subtypeName == "StrikeOut",
              let name = value(forAnnotationKey: .postillaReplacedBy) as? String else { return nil }
        return page?.annotations.first { $0.isCaret && $0.annotationName == name }
    }

    /// For a Replace caret: the strikeout over the text it replaces.
    var replacedText: PDFAnnotation? {
        guard isCaret, let name = annotationName else { return nil }
        return page?.annotations.first {
            $0.subtypeName == "StrikeOut" && ($0.value(forAnnotationKey: .postillaReplacedBy) as? String) == name
        }
    }

    /// The other half of a Replace mark, if this is one.
    var textEditPartner: PDFAnnotation? { replacingCaret ?? replacedText }

    /// The colour a caret is drawn in: a Replace caret takes its strikeout's, so the mark
    /// is one colour (another app may have given the two different ones).
    var caretColor: PlatformColor { replacedText?.color ?? color }

    /// Shown in the annotation list: a Replace mark is listed once, as its caret.
    var isListed: Bool { isUserAnnotation && replacingCaret == nil }
}

enum MarkupDrawing {
    /// Draws the annotations PDFKit can't: squiggly underlines and carets. Returns false
    /// for the others.
    static func draw(_ annotation: PDFAnnotation, in context: CGContext) -> Bool {
        switch annotation.subtypeName {
        case "Squiggly":
            drawSquiggly(annotation.textLines, color: annotation.color, context: context)
        case "Caret":
            let bounds = annotation.page.map { AnnotationFactory.displayBounds(of: annotation, on: $0) }
            drawCaret(in: bounds ?? annotation.bounds, color: annotation.caretColor, context: context)
        default:
            return false
        }
        return true
    }

    /// A wavy line along the bottom of each marked line (page space).
    static func drawSquiggly(_ lines: [TextLine], color: PlatformColor, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for textLine in lines where textLine.rect.width > 0 && textLine.rect.height > 0 {
            context.saveGState()
            defer { context.restoreGState() }
            context.concatenate(textLine.direction.transform)
            let line = textLine.upright
            let width = max(0.5, line.height * 0.07)
            let amplitude = max(0.7, line.height * 0.07)
            // A whole number of waves, about a third of the line's height each.
            let waves = max(1, (line.width / max(2, line.height * 0.33)).rounded())
            let half = line.width / waves / 2
            let y = line.minY + amplitude + width / 2
            context.setLineWidth(width)
            context.move(to: CGPoint(x: line.minX, y: y))
            var x = line.minX
            var up = true
            for _ in 0..<Int(waves * 2) {
                context.addQuadCurve(to: CGPoint(x: x + half, y: y),
                                     control: CGPoint(x: x + half / 2, y: y + (up ? 2 : -2) * amplitude))
                x += half
                up.toggle()
            }
            context.strokePath()
        }
    }

    /// A proofreader's caret filling `rect` (page space): a filled ^ with a notch below
    /// its point.
    static func drawCaret(in bounds: CGRect, color: PlatformColor, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        // Always the same shape, at the top of its bounds: a caret from another app (or
        // stretched) still looks like ours.
        let height = min(bounds.height, bounds.width / AnnotationFactory.caretAspect)
        let width = height * AnnotationFactory.caretAspect
        let rect = CGRect(x: bounds.midX - width / 2, y: bounds.maxY - height, width: width, height: height)
        context.move(to: CGPoint(x: rect.minX, y: rect.minY))
        context.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        context.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        context.addLine(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.45))
        context.closePath()
        context.setFillColor(color.cgColor)
        context.fillPath()
    }
}

extension AnnotationFactory {
    /// A caret's width to its height.
    static let caretAspect: CGFloat = 1.1

    /// Where a caret goes for an insertion at `x` on a line of text (page space): its
    /// point at about the baseline, the caret below it.
    static func caretBounds(at x: CGFloat, line: CGRect) -> CGRect {
        let height = max(4, line.height * 0.5)
        let width = height * caretAspect
        let top = line.minY + line.height * 0.22
        return CGRect(x: x - width / 2, y: top - height, width: width, height: height)
    }

    /// Where a Replace caret goes: after the last struck character, sized as an Insert
    /// caret there would be (the struck line's band can be taller than the line).
    static func replaceCaretBounds(after strikeOut: PDFAnnotation, on page: PDFPage) -> CGRect? {
        guard let lastLine = strikeOut.lineRects.last else { return nil }
        let spot = insertionPoint(near: CGPoint(x: lastLine.maxX - 1, y: lastLine.midY), on: page)
            ?? (lastLine.maxX, lastLine)
        return caretBounds(at: spot.x, line: spot.line)
    }

    /// Where a caret is drawn: Postilla's caret for the line of text it points into, its
    /// point where the caret's own is (the middle of its top). Other apps' carets come in
    /// all sizes and shapes; drawn this way they all look alike. A caret already that size
    /// (Postilla's) keeps its own bounds exactly, so its saved drawing is what is shown; one
    /// with no text near it keeps them too. Editing a caret moves it here (`EditorState.edit`).
    static func displayBounds(of caret: PDFAnnotation, on page: PDFPage) -> CGRect {
        let bounds = caret.bounds
        let key = ObjectIdentifier(caret)
        displayLock.lock()
        let cached = displayCache[key]
        displayLock.unlock()
        if let cached, cached.bounds == bounds { return cached.display }

        var display = bounds
        // The point sits at about the baseline: just below it is still the line.
        for dy: CGFloat in [-1, 2, -3] {
            guard let spot = insertionPoint(near: CGPoint(x: bounds.midX, y: bounds.maxY + dy), on: page) else { continue }
            let ideal = caretBounds(at: bounds.midX, line: spot.line)
            let fits = bounds.height > 0
                && abs(bounds.width / bounds.height - caretAspect) < 0.05
                && abs(bounds.height - ideal.height) <= ideal.height * 0.25
                && abs(bounds.maxY - ideal.maxY) <= ideal.height * 0.5
            display = fits ? bounds : ideal
            break
        }
        displayLock.lock()
        displayCache[key] = (bounds, display)
        displayLock.unlock()
        return display
    }

    // PDFKit draws pages on several threads.
    private static let displayLock = NSLock()
    private static var displayCache: [ObjectIdentifier: (bounds: CGRect, display: CGRect)] = [:]

    /// A caret for inserting text; `replace` makes it the caret of a Replace mark.
    static func caret(bounds: CGRect, replace: Bool, color: PlatformColor) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .caret, withProperties: nil)
        annotation.color = color
        annotation.contents = ""
        let name = UUID().uuidString
        annotation.setValue(name, forAnnotationKey: .annotationName)
        // PDFKit drops /NM in some documents: saving puts it back from this.
        annotation.setValue(name, forAnnotationKey: .postillaCaret)
        if replace { annotation.setValue("/Replace", forAnnotationKey: .intent) }
        annotation.modificationDate = Date()
        return annotation
    }

    /// Makes `strikeOut` the struck-out half of `caret`'s Replace mark.
    static func link(_ strikeOut: PDFAnnotation, to caret: PDFAnnotation) {
        guard let name = caret.annotationName else { return }
        strikeOut.setValue(name, forAnnotationKey: .postillaReplacedBy)
        strikeOut.setValue("/Group", forAnnotationKey: .replyType)
        strikeOut.setValue("/StrikeOutTextEdit", forAnnotationKey: .intent)
    }

    /// Where text would be inserted for a click at `point` (page space): the nearer edge
    /// of the character under it (or nearest to it on its line, within 40 pt), and the box
    /// of that character's line.
    static func insertionPoint(near point: CGPoint, on page: PDFPage) -> (x: CGFloat, line: CGRect)? {
        // Beside the text: step outwards along the line to the nearest character.
        var index = page.characterIndex(at: point)
        var step: CGFloat = 1
        while index < 0, step <= 40 {
            index = page.characterIndex(at: CGPoint(x: point.x - step, y: point.y))
            if index < 0 { index = page.characterIndex(at: CGPoint(x: point.x + step, y: point.y)) }
            step += 1
        }
        guard index >= 0 else { return nil }
        // The edges come from the glyph itself: a selection by index can be a character or
        // more off (PDFKit counts line breaks differently there), which put the caret
        // beside the wrong letter on later lines.
        let glyph = page.characterBounds(at: index)
        guard glyph.width > 0 || glyph.height > 0 else { return nil }
        let x = point.x < glyph.midX ? glyph.minX : glyph.maxX
        // The height of its line, not the glyph's ink, so the caret is the same size beside
        // an "x" as beside an "h". (A space has no height: look a little above its baseline.)
        let y = glyph.height > 1 ? glyph.midY : glyph.minY + 3
        let line = page.selection(from: CGPoint(x: glyph.minX + 0.5, y: y), to: CGPoint(x: glyph.maxX - 0.5, y: y))?
            .bounds(for: page)
        let box = line.flatMap { $0.height > 0.5 && $0.height.isFinite ? $0 : nil }
            .map { CGRect(x: glyph.minX, y: $0.minY, width: glyph.width, height: $0.height) } ?? glyph
        guard box.height > 0.5 else { return nil }
        return (x, box)
    }
}
