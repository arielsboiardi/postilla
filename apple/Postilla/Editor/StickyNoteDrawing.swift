import PalimpsestKit
import PDFKit
import CoreGraphics
import ObjectiveC

/// Draws sticky notes (PDF "Text" annotations) as the app's post-it, the same one the
/// margin markers use (`PostItIcon`), instead of PDFKit's own small pixelated icon.
///
/// PDFKit draws each annotation through `PDFAnnotation.draw(with:in:)` when it renders
/// a page, so that one method is wrapped: sticky notes get the post-it, every other
/// annotation is drawn by PDFKit as before. The post-it is only the app's drawing; nothing
/// is written to the file, so other apps still show their own icon.
///
/// Squiggly underlines and carets, which PDFKit doesn't draw at all, are drawn here too
/// (`MarkupDrawing`); PDFKit saves that drawing as their appearance, so other readers
/// show them as Postilla does.
///
/// Form fields are drawn as on paper (`PageAppearanceFilters.paper`), and a signature
/// field with a signature on it not at all: the signature takes its place.
enum StickyNoteDrawing {
    private typealias Original = @convention(c) (PDFAnnotation, Selector, PDFDisplayBox, CGContext) -> Void

    private static var isInstalled = false

    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        // The trial's stand-ins (`StoreAnnotation`) draw their file's drawing, unless Postilla
        // shows the type its own way: notes as post-its, and a text box being typed in not at all.
        StoreAnnotation.screenDrawing = { annotation, box, context in
            if annotation === TextBoxEditing.hidden { return true }
            guard annotation.subtypeName == "Text", annotation.shouldDisplay else { return false }
            context.saveGState()
            let turns = AnnotationSpace.showPage(of: annotation, box: box, in: context) ? annotation.page?.quarterTurns ?? 0 : 0
            drawPostIt(in: AnnotationSpace.turn(context, about: annotation.bounds, quarterTurns: turns),
                       color: annotation.color, context: context)
            context.restoreGState()
            return true
        }
        let selector = #selector(PDFAnnotation.draw(with:in:))
        guard let method = class_getInstanceMethod(PDFAnnotation.self, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: @convention(block) (PDFAnnotation, PDFDisplayBox, CGContext) -> Void = { annotation, box, context in
            // The text box being typed in: its editor shows it.
            if annotation === TextBoxEditing.hidden { return }
            if annotation.subtypeName == "Text", annotation.shouldDisplay {
                context.saveGState()
                // Upright, as PDFKit draws notes' icons.
                let turns = AnnotationSpace.showPage(of: annotation, box: box, in: context) ? annotation.page?.quarterTurns ?? 0 : 0
                drawPostIt(in: AnnotationSpace.turn(context, about: annotation.bounds, quarterTurns: turns),
                           color: annotation.color, context: context)
                context.restoreGState()
            } else if annotation.shouldDisplay, MarkupDrawing.draws(annotation) {
                // Squiggly underlines and carets (TextEdits.swift), which PDFKit doesn't draw.
                context.saveGState()
                AnnotationSpace.showPage(of: annotation, box: box, in: context)
                _ = MarkupDrawing.draw(annotation, in: context)
                context.restoreGState()
            } else if annotation.shouldDisplay, TextBoxDrawing.draws(annotation) {
                // Text boxes made or changed here, turned with their page (TextBox.swift).
                context.saveGState()
                AnnotationSpace.showPage(of: annotation, box: box, in: context)
                TextBoxDrawing.draw(annotation, in: context)
                context.restoreGState()
            } else if annotation.isSignedField {
                // A signature field with a signature on it: the signature shows, not the
                // field (on screen, PDFKit's tint of an empty field).
            } else if annotation.isWidget {
                // Form fields as on paper, whatever the system's appearance: PDFKit draws
                // them in its system colours (a list box's chosen row in the selection
                // grey, dark in Dark Mode), and saves that drawing into the file. The
                // viewer's page colours come from its filters.
                #if os(macOS)
                PageAppearanceFilters.paper.performAsCurrentDrawingAppearance {
                    original(annotation, selector, box, context)
                }
                #else
                original(annotation, selector, box, context)
                #endif
            } else {
                original(annotation, selector, box, context)
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    /// A post-it filling `rect` (page space, y up): the note's colour, a folded
    /// bottom-right corner, two lines of "writing", a hairline edge and a soft shadow.
    static func drawPostIt(in rect: CGRect, color: PlatformColor, context: CGContext) {
        let size = min(rect.width, rect.height)
        let r = CGRect(x: rect.minX, y: rect.maxY - size, width: size, height: size)
        let fold = size * 0.3
        let unit = size / 18 // the margin marker is 18 pt

        let body = CGMutablePath()
        body.move(to: CGPoint(x: r.minX, y: r.maxY))
        body.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        body.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        body.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        body.addLine(to: CGPoint(x: r.minX, y: r.minY))
        body.closeSubpath()

        context.saveGState()
        defer { context.restoreGState() }

        // Paper, with a soft shadow below it.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -unit), blur: 1.5 * unit,
                          color: CGColor(gray: 0, alpha: 0.25))
        context.addPath(body)
        context.setFillColor(color.withAlphaComponent(0.9).cgColor)
        context.fillPath()
        context.restoreGState()

        // Hairline edge.
        context.addPath(body)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.25))
        context.setLineWidth(0.5 * unit)
        context.strokePath()

        // The folded corner.
        context.move(to: CGPoint(x: r.maxX - fold, y: r.minY))
        context.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY + fold))
        context.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        context.closePath()
        context.setFillColor(CGColor(gray: 0, alpha: 0.18))
        context.fillPath()

        // Two lines of writing.
        context.setFillColor(CGColor(gray: 0, alpha: 0.35))
        let x = r.minX + size * 0.2, height = 1.2 * unit
        let firstY = r.maxY - size * 0.28 - height
        for (index, length) in [0.55, 0.4].enumerated() {
            let y = firstY - CGFloat(index) * (size * 0.14 + height)
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: size * length, height: height),
                                   cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
        }
        context.fillPath()
    }
}

/// The space PDFKit gives `PDFAnnotation.draw(with:in:)`. To show a page it gives the
/// page's own space, not turned or cropped as the page is shown (it turns its own
/// annotations' drawings itself); to save an annotation's drawing (its /AP), the page's
/// space clipped to the annotation, whose drawing turns with the page when shown.
enum AnnotationSpace {
    /// Whether PDFKit is drawing `annotation` to save its drawing.
    static func isSaving(_ annotation: PDFAnnotation, box: PDFDisplayBox, in context: CGContext) -> Bool {
        guard box == .mediaBox else { return false }
        let clip = context.boundingBoxOfClipPath, bounds = annotation.bounds
        return abs(clip.minX - bounds.minX) < 0.5 && abs(clip.minY - bounds.minY) < 0.5
            && abs(clip.width - bounds.width) < 0.5 && abs(clip.height - bounds.height) < 0.5
    }

    /// Turns and crops `context` as `annotation`'s page is shown, unless PDFKit is saving
    /// its drawing. Returns whether it's showing the page.
    @discardableResult
    static func showPage(of annotation: PDFAnnotation, box: PDFDisplayBox, in context: CGContext) -> Bool {
        guard !isSaving(annotation, box: box, in: context) else { return false }
        annotation.page?.transform(context, for: box)
        return true
    }

    /// Turns `context` back `quarterTurns` quarter turns (a page's turn) about `rect`'s
    /// centre, so that what's drawn reads upright on a page so turned. Returns the rect,
    /// as big, to draw in upright.
    static func turn(_ context: CGContext, about rect: CGRect, quarterTurns: Int) -> CGRect {
        guard quarterTurns % 4 != 0 else { return rect }
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: CGFloat(quarterTurns) * .pi / 2)
        context.translateBy(x: -rect.midX, y: -rect.midY)
        let size = TextBoxLayout.upright(rect.size, turns: quarterTurns)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
}
