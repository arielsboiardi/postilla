import PDFKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where the text box being typed in is hidden from PDFKit's drawing (the editor shows
/// its text instead). See StickyNoteDrawing, which wraps PDFKit's annotation drawing.
enum TextBoxEditing {
    static weak var hidden: PDFAnnotation?
}

/// Typing in a text box: a text view over the box, laid out as PDFKit draws the box (see
/// TextBoxLayout), at the page's zoom. It lives in the PDF view's document view, so it
/// scrolls and zooms with the page and takes the page colours (dark, sepia…) with it.
#if os(macOS)
final class TextBoxTextView: NSTextView, NSTextViewDelegate {
    var onChange: ((String) -> Void)?
    var onEnd: (() -> Void)?
    private var metrics: TextBoxLineMetrics?
    /// The style last applied: restyling the text while typing would break input methods
    /// (Japanese, Chinese…) mid-word, so it's only done when the style changes.
    private var appliedStyle: String?

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        focusRingType = .none
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        delegate = self
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows `annotation` at `scale` view points per page point, in `frame`.
    func show(_ annotation: PDFAnnotation, in frame: CGRect, scale: CGFloat) {
        let font = annotation.textBoxFont.platformFont
        let metrics = TextBoxLineMetrics(font: font, scale: scale)
        self.metrics = metrics
        layoutManager?.delegate = metrics
        let attributes = TextBoxLayout.attributes(font: font, alignment: annotation.alignment, scale: scale,
                                                  color: annotation.textColor)
        typingAttributes = attributes
        let text = annotation.contents ?? ""
        if string != text { string = text; appliedStyle = nil }
        let style = "\(font.fontName) \(font.pointSize) \(scale) \(annotation.alignment.rawValue) \(annotation.textColor)"
        if style != appliedStyle {
            appliedStyle = style
            textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: textStorage?.length ?? 0))
        }
        insertionPointColor = annotation.textColor
        if let background = annotation.textBoxBackground {
            drawsBackground = true
            backgroundColor = background
        } else {
            drawsBackground = false
        }
        textContainerInset = NSSize(width: TextBoxLayout.sideInset * scale, height: TextBoxLayout.topInset * scale)
        // A box that grows with its text never wraps it.
        textContainer?.widthTracksTextView = false
        textContainer?.size = CGSize(
            width: annotation.growsWithText ? .greatestFiniteMagnitude
                : max(frame.width - 2 * TextBoxLayout.sideInset * scale, 1),
            height: .greatestFiniteMagnitude)
        self.frame = frame
    }

    func textDidChange(_ notification: Notification) { onChange?(string) }

    /// Esc stops typing.
    override func cancelOperation(_ sender: Any?) { onEnd?() }

    /// ⌘Return stops typing too (Return starts a new line).
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command) {
            onEnd?()
            return
        }
        super.keyDown(with: event)
    }
}
#else
final class TextBoxTextView: UITextView, UITextViewDelegate {
    var onChange: ((String) -> Void)?
    var onEnd: (() -> Void)?
    private var metrics: TextBoxLineMetrics?
    /// The style last applied: restyling the text while typing would break input methods
    /// (Japanese, Chinese…) mid-word, so it's only done when the style changes.
    private var appliedStyle: String?

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        backgroundColor = .clear
        isScrollEnabled = false
        autocorrectionType = .no
        smartQuotesType = .no
        smartDashesType = .no
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ annotation: PDFAnnotation, in frame: CGRect, scale: CGFloat) {
        let font = annotation.textBoxFont.platformFont
        let metrics = TextBoxLineMetrics(font: font, scale: scale)
        self.metrics = metrics
        layoutManager.delegate = metrics
        let attributes = TextBoxLayout.attributes(font: font, alignment: annotation.alignment, scale: scale,
                                                  color: annotation.textColor)
        typingAttributes = attributes
        let text = annotation.contents ?? ""
        if self.text != text { self.text = text; appliedStyle = nil }
        let style = "\(font.fontName) \(font.pointSize) \(scale) \(annotation.alignment.rawValue) \(annotation.textColor)"
        if style != appliedStyle {
            appliedStyle = style
            textStorage.setAttributes(attributes, range: NSRange(location: 0, length: textStorage.length))
        }
        tintColor = annotation.textColor
        backgroundColor = annotation.textBoxBackground ?? .clear
        textContainerInset = UIEdgeInsets(top: TextBoxLayout.topInset * scale, left: TextBoxLayout.sideInset * scale,
                                          bottom: 0, right: TextBoxLayout.sideInset * scale)
        textContainer.widthTracksTextView = false
        textContainer.size = CGSize(
            width: annotation.growsWithText ? .greatestFiniteMagnitude
                : max(frame.width - 2 * TextBoxLayout.sideInset * scale, 1),
            height: .greatestFiniteMagnitude)
        self.frame = frame
    }

    func textViewDidChange(_ textView: UITextView) { onChange?(text) }

    func textViewDidEndEditing(_ textView: UITextView) { onEnd?() }
}
#endif

extension AnnotatingPDFView {
    /// Shows the text editor over a text box and puts the cursor at the end of its text.
    func showTextEditor(for annotation: PDFAnnotation) {
        let editorView = textEditorView ?? TextBoxTextView()
        textEditorView = editorView
        editorView.onChange = { [weak self] text in self?.editor?.textEditorChanged(text) }
        editorView.onEnd = { [weak self] in self?.editor?.endTextEditing() }
        if editorView.superview !== documentView { documentView?.addSubview(editorView) }
        TextBoxEditing.hidden = annotation
        if let page = annotation.page { annotationsChanged(on: page) }
        layoutTextEditor()
        #if os(macOS)
        window?.makeFirstResponder(editorView)
        editorView.setSelectedRange(NSRange(location: (editorView.string as NSString).length, length: 0))
        #else
        editorView.becomeFirstResponder()
        editorView.selectedRange = NSRange(location: (editorView.text as NSString).length, length: 0)
        #endif
    }

    func hideTextEditor() {
        guard let editorView = textEditorView else { return }
        editorView.onEnd = nil
        editorView.onChange = nil
        #if os(macOS)
        if window?.firstResponder === editorView { window?.makeFirstResponder(self) }
        #else
        editorView.resignFirstResponder()
        #endif
        editorView.removeFromSuperview()
        let page = TextBoxEditing.hidden?.page
        TextBoxEditing.hidden = nil
        if let page { annotationsChanged(on: page) }
    }

    /// Puts the editor over its box again (after scrolling, zooming or typing).
    func layoutTextEditor() {
        guard let editorView = textEditorView, editorView.superview != nil,
              let annotation = editor?.textEditingAnnotation, let page = annotation.page,
              let documentView, annotation.bounds.width > 0 else { return }
        let rect = documentView.convert(convert(annotation.bounds, from: page), from: self)
        // A box whose page turned since it was made is shown turned the same (clockwise):
        // the editor is laid out as its text runs, then turned over it.
        let turns = ((page.quarterTurns - annotation.textBoxTurns) % 4 + 4) % 4
        let across = turns % 2 == 0 ? rect.width : rect.height
        let scale = across / max(annotation.uprightSize.width, 1)
        let size = CGSize(width: annotation.uprightSize.width * scale, height: annotation.uprightSize.height * scale)
        let frame = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        #if os(macOS)
        editorView.frameCenterRotation = 0
        editorView.show(annotation, in: frame, scale: scale)
        // Counterclockwise in its superview's space: clockwise on screen when that's flipped.
        editorView.frameCenterRotation = CGFloat(turns) * 90 * (documentView.isFlipped ? 1 : -1)
        #else
        editorView.transform = .identity
        editorView.show(annotation, in: frame, scale: scale)
        editorView.transform = CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2)
        #endif
    }
}
