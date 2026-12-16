import PDFKit
#if os(macOS)
import AppKit
typealias PlatformView = NSView
#else
import UIKit
typealias PlatformView = UIView
#endif

/// What the field editor reports back to the PDF view.
struct FieldEditorActions {
    var commit: () -> Void
    var cancel: () -> Void
    var tab: (_ forward: Bool) -> Void
}

/// Typing in a form's text field: a text field (one line) or text view (several) over
/// the widget, in its font at the page's zoom. Like the text box editor, it lives in the
/// PDF view's document view, so it scrolls and zooms with the page.
private protocol FieldEditor: PlatformView {
    var fieldText: String { get }
    var actions: FieldEditorActions? { get set }
    func show(_ widget: PDFAnnotation, in frame: CGRect, scale: CGFloat)
    func focus()
}

/// The font a widget's text is drawn in, at `scale`. A size of 0 means "fit", which
/// for one line is about the field's height.
private func fieldFont(_ widget: PDFAnnotation, scale: CGFloat) -> PlatformFont {
    let base = widget.font ?? PlatformFont.systemFont(ofSize: 12)
    var size = base.pointSize
    if size <= 0 { size = widget.isMultiline ? 12 : max(min(widget.bounds.height * 0.7, 24), 6) }
    return PlatformFont(descriptor: base.fontDescriptor, size: size * scale) ?? PlatformFont.systemFont(ofSize: size * scale)
}

#if os(macOS)

private final class SingleLineFieldEditor: NSTextField, NSTextFieldDelegate, FieldEditor {
    var actions: FieldEditorActions?
    private var maximumLength = 0
    var fieldText: String { stringValue }

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = true
        backgroundColor = .white
        textColor = .black
        focusRingType = .exterior
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ widget: PDFAnnotation, in frame: CGRect, scale: CGFloat) {
        if self.frame.isEmpty { stringValue = widget.widgetStringValue ?? "" }
        maximumLength = widget.maximumLength
        // Opaque, so the page's drawing of the field (PDFKit's highlight, its edges) doesn't
        // show through as stray lines; in the field's own background colour, if it has one.
        backgroundColor = widget.backgroundColor?.withAlphaComponent(1) ?? .white
        font = fieldFont(widget, scale: scale)
        alignment = widget.alignment
        self.frame = frame
    }

    func focus() {
        window?.makeFirstResponder(self)
        currentEditor()?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
    }

    func controlTextDidChange(_ obj: Notification) {
        if maximumLength > 0, stringValue.count > maximumLength { stringValue = String(stringValue.prefix(maximumLength)) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): actions?.commit()
        case #selector(insertTab(_:)): actions?.tab(true)
        case #selector(insertBacktab(_:)): actions?.tab(false)
        case #selector(cancelOperation(_:)): actions?.cancel()
        default: return false
        }
        return true
    }
}

private final class MultiLineFieldEditor: NSTextView, NSTextViewDelegate, FieldEditor {
    var actions: FieldEditorActions?
    private var maximumLength = 0
    var fieldText: String { string }

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = true
        backgroundColor = .white
        textColor = .black
        insertionPointColor = .black
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        delegate = self
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ widget: PDFAnnotation, in frame: CGRect, scale: CGFloat) {
        if self.frame.isEmpty { string = widget.widgetStringValue ?? "" }
        maximumLength = widget.maximumLength
        // Opaque, so the page's drawing of the field (PDFKit's highlight, its edges) doesn't
        // show through as stray lines; in the field's own background colour, if it has one.
        backgroundColor = widget.backgroundColor?.withAlphaComponent(1) ?? .white
        font = fieldFont(widget, scale: scale)
        alignment = widget.alignment
        textContainerInset = NSSize(width: 0, height: 1.5 * scale)
        textContainer?.lineFragmentPadding = 2 * scale
        textContainer?.widthTracksTextView = true
        self.frame = frame
    }

    func focus() {
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }

    func textDidChange(_ notification: Notification) {
        if maximumLength > 0, string.count > maximumLength { string = String(string.prefix(maximumLength)) }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertTab(_:)): actions?.tab(true)
        case #selector(insertBacktab(_:)): actions?.tab(false)
        case #selector(cancelOperation(_:)): actions?.cancel()
        default: return false
        }
        return true
    }

    /// ⌘Return finishes (Return starts a new line).
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command) {
            actions?.commit()
            return
        }
        super.keyDown(with: event)
    }
}
#else

private final class SingleLineFieldEditor: UITextField, UITextFieldDelegate, FieldEditor {
    var actions: FieldEditorActions?
    private var maximumLength = 0
    var fieldText: String { text ?? "" }

    init() {
        super.init(frame: .zero)
        backgroundColor = .white
        textColor = .black
        autocorrectionType = .no
        returnKeyType = .next
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ widget: PDFAnnotation, in frame: CGRect, scale: CGFloat) {
        if self.frame.isEmpty { text = widget.widgetStringValue ?? "" }
        maximumLength = widget.maximumLength
        // Opaque, so the page's drawing of the field (PDFKit's highlight, its edges) doesn't
        // show through as stray lines; in the field's own background colour, if it has one.
        backgroundColor = widget.backgroundColor?.withAlphaComponent(1) ?? .white
        font = fieldFont(widget, scale: scale)
        textAlignment = widget.alignment
        self.frame = frame
    }

    func focus() { becomeFirstResponder() }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                   replacementString string: String) -> Bool {
        guard maximumLength > 0 else { return true }
        let current = (text ?? "") as NSString
        return current.replacingCharacters(in: range, with: string).count <= maximumLength
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        actions?.tab(true)
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) { actions?.commit() }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(nextField)),
         UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previousField)),
         UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelEditing))]
    }

    @objc private func nextField() { actions?.tab(true) }
    @objc private func previousField() { actions?.tab(false) }
    @objc private func cancelEditing() { actions?.cancel() }
}

private final class MultiLineFieldEditor: UITextView, UITextViewDelegate, FieldEditor {
    var actions: FieldEditorActions?
    private var maximumLength = 0
    var fieldText: String { text }

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .white
        textColor = .black
        autocorrectionType = .no
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ widget: PDFAnnotation, in frame: CGRect, scale: CGFloat) {
        if self.frame.isEmpty { text = widget.widgetStringValue ?? "" }
        maximumLength = widget.maximumLength
        // Opaque, so the page's drawing of the field (PDFKit's highlight, its edges) doesn't
        // show through as stray lines; in the field's own background colour, if it has one.
        backgroundColor = widget.backgroundColor?.withAlphaComponent(1) ?? .white
        font = fieldFont(widget, scale: scale)
        textAlignment = widget.alignment
        textContainerInset = UIEdgeInsets(top: 1.5 * scale, left: 0, bottom: 0, right: 0)
        self.frame = frame
    }

    func focus() { becomeFirstResponder() }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText string: String) -> Bool {
        guard maximumLength > 0 else { return true }
        return (text as NSString).replacingCharacters(in: range, with: string).count <= maximumLength
    }

    func textViewDidEndEditing(_ textView: UITextView) { actions?.commit() }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(nextField)),
         UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previousField)),
         UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelEditing))]
    }

    @objc private func nextField() { actions?.tab(true) }
    @objc private func previousField() { actions?.tab(false) }
    @objc private func cancelEditing() { actions?.cancel() }
}
#endif

extension AnnotatingPDFView {
    private var fieldEditor: FieldEditor? { fieldEditorView as? FieldEditor }

    /// What has been typed in the field being edited.
    var fieldEditorText: String? { fieldEditor?.fieldText }

    /// Shows the editor over a text field, with the cursor at the end of its text.
    func showFieldEditor(for widget: PDFAnnotation) {
        hideFieldEditor()
        let editorView: FieldEditor = widget.isMultiline ? MultiLineFieldEditor() : SingleLineFieldEditor()
        editorView.actions = FieldEditorActions(
            commit: { [weak self] in self?.editor?.endFieldEditing() },
            cancel: { [weak self] in self?.editor?.endFieldEditing(commit: false) },
            tab: { [weak self] forward in self?.editor?.moveFieldEditing(forward: forward) })
        fieldEditorView = editorView
        documentView?.addSubview(editorView)
        layoutFieldEditor()
        editorView.focus()
    }

    func hideFieldEditor() {
        guard let editorView = fieldEditorView else { return }
        (editorView as? FieldEditor)?.actions = nil
        fieldEditorView = nil
        #if os(macOS)
        if let responder = window?.firstResponder as? NSView, responder === editorView || responder.isDescendant(of: editorView) {
            window?.makeFirstResponder(self)
        }
        #else
        editorView.resignFirstResponder()
        #endif
        editorView.removeFromSuperview()
    }

    /// Puts the editor over its field again (after scrolling or zooming).
    func layoutFieldEditor() {
        guard let editorView = fieldEditor, let widget = editor?.fieldEditingAnnotation,
              let page = widget.page, let documentView, widget.bounds.width > 0 else { return }
        // Just inside the field's border, which stays visible around it.
        let inset = min(1, widget.bounds.height / 4)
        let pageRect = widget.bounds.insetBy(dx: inset, dy: inset)
        let rect = documentView.convert(convert(pageRect, from: page), from: self)
        editorView.show(widget, in: rect, scale: rect.width / pageRect.width)
    }

    // MARK: Choices

    /// A list box shows its options as rows: a click picks the row under it, in place.
    func pickListRow(of widget: PDFAnnotation, at viewPoint: CGPoint) {
        guard let page = widget.page, let editor, let index = listRow(of: widget, at: convert(viewPoint, to: page)) else { return }
        editor.setFieldValue((widget.choices ?? [])[index], of: widget)
    }

    /// The option of a list box drawn at a point (page space): rows a line of its font
    /// tall, from the top of the box (inside its border), starting at its first shown
    /// option (/TI, ISO 32000 12.7.4.4).
    func listRow(of widget: PDFAnnotation, at point: CGPoint) -> Int? {
        let options = widget.choices ?? []
        guard !options.isEmpty else { return nil }
        let size = (widget.font?.pointSize).flatMap { $0 > 0 ? $0 : nil } ?? 12
        #if os(macOS)
        let font = NSFont(name: widget.font?.fontName ?? "Helvetica", size: size) ?? .systemFont(ofSize: size)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        #else
        let lineHeight = (UIFont(name: widget.font?.fontName ?? "Helvetica", size: size) ?? .systemFont(ofSize: size)).lineHeight
        #endif
        let border = widget.border?.lineWidth ?? 1
        let fromTop = widget.bounds.maxY - border - point.y
        guard fromTop >= 0 else { return nil }
        let first = (widget.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/TI")) as? NSNumber)?.intValue ?? 0
        let index = first + Int(fromTop / max(lineHeight, 1))
        return options.indices.contains(index) ? index : nil
    }

    /// Opens the list of a combo box's options under it; the one picked becomes its value.
    func showChoices(for widget: PDFAnnotation) {
        guard let page = widget.page, let editor else { return }
        let options = widget.choices ?? []
        guard !options.isEmpty else { return }
        let current = widget.widgetStringValue ?? ""
        let rect = convert(widget.bounds, from: page)
        #if os(macOS)
        let menu = NSMenu()
        for option in options {
            let item = MenuAction.item(option) { editor.setFieldValue(option, of: widget) }
            item.state = option == current ? .on : .off
            menu.addItem(item)
        }
        if let font = widget.font { menu.font = NSFont(descriptor: font.fontDescriptor, size: max(font.pointSize, 12) * min(scaleFactor, 1.5)) }
        menu.minimumWidth = rect.width
        let selected = menu.items.first { $0.state == .on }
        menu.popUp(positioning: selected, at: CGPoint(x: rect.minX, y: isFlipped ? rect.maxY : rect.minY), in: self)
        #else
        let alert = UIAlertController(title: widget.fieldName, message: nil, preferredStyle: .actionSheet)
        for option in options {
            alert.addAction(UIAlertAction(title: option == current ? "✓ \(option)" : option, style: .default) { _ in
                editor.setFieldValue(option, of: widget)
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.sourceView = self
        alert.popoverPresentationController?.sourceRect = rect
        window?.rootViewController?.topmostPresented.present(alert, animated: true)
        #endif
    }

    /// A form field (of any kind) under a point (view coordinates), if any.
    func widget(at viewPoint: CGPoint) -> PDFAnnotation? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let point = convert(viewPoint, to: page)
        return page.annotations.reversed().first { $0.isWidget && $0.shouldDisplay && $0.bounds.contains(point) }
    }

    /// The fillable field under a point (view coordinates), if any; none while form
    /// fields are off.
    func fillableField(at viewPoint: CGPoint) -> PDFAnnotation? {
        guard editor?.formFieldsEnabled == true, let page = page(for: viewPoint, nearest: false) else { return nil }
        let point = convert(viewPoint, to: page)
        return page.annotations.reversed().first {
            // A signed field's signature is clicked like any other annotation.
            ($0.isFillableField || ($0.isSignatureField && !$0.isSignedField)) && $0.shouldDisplay
                && $0.bounds.contains(point)
        }
    }

    /// A click or tap on a field: types in a text field, ticks a box, picks an option.
    /// Returns whether there was a field to fill. While form fields are off, fields
    /// aren't filled: the click does what it would anywhere on the page.
    @discardableResult
    func fillField(at viewPoint: CGPoint) -> Bool {
        guard let editor, editor.formFieldsEnabled else { return false }
        guard let widget = fillableField(at: viewPoint) else {
            // A read-only field takes the click and does nothing; a push button is left
            // to PDFKit, which runs its action.
            guard let page = page(for: viewPoint, nearest: false) else { return false }
            let point = convert(viewPoint, to: page)
            let other = page.annotations.reversed().first { $0.isWidget && $0.shouldDisplay && $0.bounds.contains(point) }
            guard let other else { return false }
            return !(other.widgetFieldType == .button && other.widgetControlType == .pushButtonControl && !other.isReadOnly)
        }
        if editor.fieldEditingAnnotation === widget { return true }
        editor.endFieldEditing()
        editor.endTextEditing(select: false)
        editor.noteEditingAnnotation = nil
        editor.selectedAnnotation = nil
        clearSelection()
        if widget.isSignatureField {
            signField(widget)
        } else if widget.isTextField {
            editor.beginFieldEditing(widget)
        } else if widget.isChoiceField && widget.isListChoice {
            pickListRow(of: widget, at: viewPoint)
        } else if widget.isChoiceField {
            showChoices(for: widget)
        } else {
            editor.pressButton(widget)
        }
        return true
    }

    /// An empty signature field: signs it with a saved signature picked from a menu (or,
    /// with none saved yet, one made now).
    func signField(_ widget: PDFAnnotation) {
        guard let editor, let page = widget.page else { return }
        let signatures = StampLibrary.shared.signatures
        let newSignature = { [weak editor] in
            editor?.fieldAwaitingSignature = widget
            editor?.showsSignatureCreator = true
        }
        guard !signatures.isEmpty else { return newSignature() }
        let rect = convert(widget.bounds, from: page)
        #if os(macOS)
        let menu = NSMenu()
        for signature in signatures {
            let item = MenuAction.item(signature.text ?? "Signature") { editor.sign(widget, with: signature) }
            // The picture is the title: macOS 27 doesn't draw a menu item's image.
            let picture = NSTextAttachment()
            picture.image = StampDrawing.bitmapImage(of: .signature(signature), height: 28,
                                                     scale: window?.backingScaleFactor ?? 2)
            item.attributedTitle = NSAttributedString(attachment: picture)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction.item("New Signature…", handler: newSignature))
        menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: isFlipped ? rect.maxY : rect.minY), in: self)
        #else
        let alert = UIAlertController(title: "Sign", message: nil, preferredStyle: .actionSheet)
        for (index, signature) in signatures.enumerated() {
            let action = UIAlertAction(title: signature.text ?? "Signature \(index + 1)", style: .default) { _ in
                editor.sign(widget, with: signature)
            }
            action.setValue(StampDrawing.image(of: .signature(signature), height: 28).withRenderingMode(.alwaysOriginal),
                            forKey: "image")
            alert.addAction(action)
        }
        alert.addAction(UIAlertAction(title: "New Signature…", style: .default) { _ in newSignature() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.sourceView = self
        alert.popoverPresentationController?.sourceRect = rect
        window?.rootViewController?.topmostPresented.present(alert, animated: true)
        #endif
    }
}

#if os(iOS)
extension UIViewController {
    var topmostPresented: UIViewController {
        var controller = self
        while let next = controller.presentedViewController { controller = next }
        return controller
    }
}
#endif
