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
        view.topContentInset = topInset
        view.leftContentInset = leftInset
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ view: AnnotatingPDFView, context: Context) {
        view.topContentInset = topInset
        view.leftContentInset = leftInset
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
