import SwiftUI
import PDFKit

/// Hosts the document's `AnnotatingPDFView` in SwiftUI on both platforms.
///
/// The view itself belongs to the `EditorState`; if SwiftUI rebuilds this wrapper,
/// the same view is moved into the new one.
struct PDFKitView {
    let editor: EditorState
    /// Height of floating chrome over the top of the pages (macOS).
    var topInset: CGFloat = 0
    /// How much further down the chrome reaches with a mode open (macOS): the pages don't
    /// move for it, but scroll clear of it.
    var extraTopScroll: CGFloat = 0
    /// Width of a floating panel over the left of the pages (macOS).
    var leftInset: CGFloat = 0

    private func hostedView() -> AnnotatingPDFView {
        let view = editor.hostedPDFView()
        view.removeFromSuperview()
        return view
    }
}

#if os(macOS)
extension PDFKitView: NSViewRepresentable {
    func makeNSView(context: Context) -> AnnotatingPDFView {
        let view = hostedView()
        applyInsets(to: view)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ view: AnnotatingPDFView, context: Context) {
        applyInsets(to: view)
    }

    /// New insets refit and scroll the pages, and the editor publishes what that changes
    /// (overlays, zoom, page): it must not happen while SwiftUI is updating views, as when
    /// the sidebar comes and goes with the page overview. Set them on the next turn.
    private func applyInsets(to view: AnnotatingPDFView) {
        let top = topInset, extra = extraTopScroll, left = leftInset
        DispatchQueue.main.async {
            view.topContentInset = top
            view.extraTopScroll = extra
            view.leftContentInset = left
        }
    }
}
#else
extension PDFKitView: UIViewRepresentable {
    func makeUIView(context: Context) -> AnnotatingPDFView {
        let view = hostedView()
        view.pageShadowsEnabled = true
        return view
    }
    func updateUIView(_ view: AnnotatingPDFView, context: Context) {}
}
#endif
