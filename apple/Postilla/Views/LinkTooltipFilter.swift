#if os(macOS)
import AppKit
import PDFKit
import ObjectiveC

/// Stops PDFKit's own tooltips over links ("Go to page 17", a web address) in the app's
/// PDF views: the hover preview already shows the target, and the tooltip would cover it.
///
/// PDFKit's page views (a private `PDFPageView` class) are the owners of their tooltip
/// rects and give the text from `view(_:stringForToolTip:point:userData:)`. There's no
/// public switch, so that one method is wrapped: over a link in an `AnnotatingPDFView`
/// it returns no text; everywhere else, and in any other PDF view, PDFKit's own answer.
/// If PDFKit ever renames the class or method, this does nothing and tooltips come back.
enum LinkTooltipFilter {
    private typealias Original = @convention(c) (
        NSView, Selector, NSView, NSView.ToolTipTag, NSPoint, UnsafeMutableRawPointer?
    ) -> NSString?

    private static var isInstalled = false

    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        let selector = NSSelectorFromString("view:stringForToolTip:point:userData:")
        guard let pageViewClass = NSClassFromString("PDFPageView"),
              let method = class_getInstanceMethod(pageViewClass, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)

        let replacement: @convention(block) (NSView, NSView, NSView.ToolTipTag, NSPoint, UnsafeMutableRawPointer?) -> NSString? = {
            pageView, view, tag, point, userData in
            if isOverPreviewedLink(pageView, at: point) { return nil }
            return original(pageView, selector, view, tag, point, userData)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    /// Whether `point` (in the page view's coordinates) is over a link in one of the
    /// app's PDF views, which shows its own preview for it.
    private static func isOverPreviewedLink(_ pageView: NSView, at point: NSPoint) -> Bool {
        var ancestor = pageView.superview
        while let view = ancestor, !(view is AnnotatingPDFView) { ancestor = view.superview }
        guard let pdfView = ancestor as? AnnotatingPDFView else { return false }
        return pdfView.linkAnnotation(at: pdfView.convert(point, from: pageView)) != nil
    }
}
#endif
