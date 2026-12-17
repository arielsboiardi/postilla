import PalimpsestKit
import PDFKit

/// Filling in a PDF's form: text fields, checkboxes, radio buttons, combo boxes and lists.
///
/// The app fills fields itself rather than leaving clicks to PDFKit, so every change is
/// an undo step and marks the document changed, on the Mac and on iPad alike. Fields
/// aren't created or removed here.
///
/// PDFKit saves a button's state in its own way: `/V` as a string and, unless `/AS` is
/// set too, the old appearance state, which other apps then show unticked. So a button
/// gets both (see `setButton`). It also saves a changed button's appearance as one
/// drawing, losing its states; saving puts them back and writes `/V` as a name
/// (`ButtonAppearances`), and `onStateName` copes with files saved before that.
extension PDFAnnotation {
    var isWidget: Bool { subtypeName == "Widget" }

    /// A field the user fills in: text, a checkbox or radio button, or a choice; not a
    /// push button, a signature field or a read-only field.
    var isFillableField: Bool {
        guard isWidget, !isReadOnly else { return false }
        switch widgetFieldType {
        case .text, .choice: return true
        case .button: return widgetControlType == .checkBoxControl || widgetControlType == .radioButtonControl
        default: return false
        }
    }

    var isTextField: Bool { isWidget && widgetFieldType == .text }
    var isChoiceField: Bool { isWidget && widgetFieldType == .choice }
    var isCheckbox: Bool { isWidget && widgetFieldType == .button && widgetControlType == .checkBoxControl }
    var isRadioButton: Bool { isWidget && widgetFieldType == .button && widgetControlType == .radioButtonControl }
    /// An empty signature field: a click on it places a signature there.
    var isSignatureField: Bool { isWidget && widgetFieldType == .signature && !isReadOnly }
    /// A signature field with a signature placed over it (Postilla signs a field by placing
    /// a visible signature centred on it).
    var isSignedField: Bool {
        guard isSignatureField, let page else { return false }
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        return page.annotations.contains { $0.isSignature && $0.bounds.contains(centre) }
    }

    /// The name of a button's "on" state. PDFKit reports "Yes" for buttons whose named
    /// states it lost when it last saved them; then the appearance state, if on, says it.
    var onStateName: String {
        let name = buttonWidgetStateString
        if name == "Yes", let state = appearanceStateName, state != "Off" { return state }
        return name.isEmpty ? "Yes" : name
    }

    /// `/AS`, without the slash.
    var appearanceStateName: String? {
        guard let raw = value(forAnnotationKey: .appearanceState) as? String else { return nil }
        return raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
    }

    var isButtonOn: Bool {
        if buttonWidgetState == .onState { return true }
        if let state = appearanceStateName { return state != "Off" }
        return false
    }

    /// Turns a checkbox or radio button on or off, in a way PDFKit and other apps read
    /// back the same: the state, and the appearance state as a name.
    func setButton(on: Bool, stateName: String) {
        if on {
            buttonWidgetState = .onState
            setValue("/" + stateName, forAnnotationKey: .appearanceState)
        } else {
            buttonWidgetState = .offState
            setValue("/Off", forAnnotationKey: .appearanceState)
        }
    }

    /// The text a field shows, for the annotation list and accessibility.
    var fieldDisplayValue: String {
        if isCheckbox || isRadioButton { return isButtonOn ? onStateName : "Off" }
        return widgetStringValue ?? ""
    }
}

/// The values of a set of widgets, for undo.
struct FieldValues {
    struct Entry {
        let annotation: PDFAnnotation
        let string: String?
        let on: Bool
        let stateName: String
        let stamp: EditStamp
    }

    let entries: [Entry]

    init(_ annotations: [PDFAnnotation]) {
        entries = annotations.map { annotation in
            let isButton = annotation.isCheckbox || annotation.isRadioButton
            return Entry(annotation: annotation,
                         string: isButton ? nil : annotation.widgetStringValue,
                         on: isButton && annotation.isButtonOn,
                         stateName: isButton ? annotation.onStateName : "",
                         stamp: EditStamp(annotation))
        }
    }

    func apply() {
        for entry in entries {
            if entry.annotation.isCheckbox || entry.annotation.isRadioButton {
                entry.annotation.setButton(on: entry.on, stateName: entry.stateName)
            } else {
                entry.annotation.widgetStringValue = entry.string ?? ""
            }
            entry.stamp.apply(to: entry.annotation)
        }
    }

    func sameValues(as other: FieldValues) -> Bool {
        guard entries.count == other.entries.count else { return false }
        return zip(entries, other.entries).allSatisfy { $0.string == $1.string && $0.on == $1.on }
    }
}

extension PDFDocument {
    /// Every widget of the field named `name`, on all pages.
    func widgets(named name: String) -> [PDFAnnotation] {
        var result: [PDFAnnotation] = []
        for index in 0..<pageCount {
            guard let page = page(at: index) else { continue }
            result += page.annotations.filter { $0.isWidget && $0.fieldName == name }
        }
        return result
    }

    /// The fields Tab moves through, in order: page by page, top to bottom, then left to right.
    func fillableTextFields() -> [PDFAnnotation] {
        var result: [PDFAnnotation] = []
        for index in 0..<pageCount {
            guard let page = page(at: index) else { continue }
            result += page.annotations
                .filter { $0.isFillableField && $0.isTextField }
                .sorted { a, b in
                    // On about the same line, left first.
                    if abs(a.bounds.maxY - b.bounds.maxY) > min(a.bounds.height, b.bounds.height) / 2 {
                        return a.bounds.maxY > b.bounds.maxY
                    }
                    return a.bounds.minX < b.bounds.minX
                }
        }
        return result
    }
}

extension EditorState {
    /// Changes field values as one undo step. Every widget of the touched fields is
    /// recorded, as PDFKit copies a value to all widgets of the same name.
    func changeFields(_ annotations: [PDFAnnotation], actionName: String, change: () -> Void) {
        let names = Set(annotations.compactMap(\.fieldName))
        var widgets = annotations
        for name in names {
            for widget in document.widgets(named: name) where !widgets.contains(where: { $0 === widget }) {
                widgets.append(widget)
            }
        }
        let before = FieldValues(widgets)
        change()
        guard !before.sameValues(as: FieldValues(widgets)) else { return }
        // A field's widgets show one value: all of them changed.
        for widget in widgets { widget.markEdited() }
        registerFieldRestore(before, current: FieldValues(widgets), actionName: actionName)
    }

    private func registerFieldRestore(_ snapshot: FieldValues, current: FieldValues, actionName: String) {
        undoManager?.registerUndo(withTarget: self) { target in
            snapshot.apply()
            target.registerFieldRestore(current, current: snapshot, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        fieldsDidChange(snapshot.entries.compactMap(\.annotation.page))
    }

    /// Ticks or unticks a checkbox (with every checkbox of its field that has the same
    /// "on" state), or turns a radio button on (and the others of its group off).
    func pressButton(_ widget: PDFAnnotation) {
        guard widget.isFillableField else { return }
        let siblings = widget.fieldName.map { document.widgets(named: $0) } ?? [widget]
        if widget.isRadioButton {
            // A radio button that's on stays on (as in other apps).
            guard !widget.isButtonOn else { return }
            if fillInStore(actionName: "Choose Option", { try $0.press(widget, on: true) }) { return }
            // Read the state names before any change: PDFKit may forget them on the way.
            let names = siblings.map(\.onStateName)
            let chosen = widget.onStateName
            // Buttons sharing a state name go on together, except under the stand-in name
            // "Yes", which says nothing about which is which.
            let states = zip(siblings, names).map { ($0, $1, $0 === widget || ($1 == chosen && $1 != "Yes")) }
            changeFields(siblings, actionName: "Choose Option") {
                // The others off first: PDFKit keeps one on/off state for the whole group
                // (the field's /V), so turning one off after the chosen one went on would
                // turn the group off again.
                for (sibling, name, on) in states where !on { sibling.setButton(on: false, stateName: name) }
                for (sibling, name, on) in states where on { sibling.setButton(on: true, stateName: name) }
            }
        } else {
            let name = widget.onStateName
            let turnOn = !widget.isButtonOn
            if fillInStore(actionName: turnOn ? "Tick Box" : "Untick Box", { try $0.press(widget, on: turnOn) }) { return }
            let together = siblings.filter { $0.onStateName == name }
            changeFields(together, actionName: turnOn ? "Tick Box" : "Untick Box") {
                for box in together { box.setButton(on: turnOn, stateName: name) }
            }
        }
    }

    /// Sets a text or choice field's value (all its widgets show it).
    func setFieldValue(_ value: String, of widget: PDFAnnotation) {
        guard widget.isFillableField, (widget.widgetStringValue ?? "") != value else { return }
        let actionName = widget.isChoiceField ? "Choose Option" : "Fill Field"
        if fillInStore(actionName: actionName, { try $0.fill(widget, with: value) }) { return }
        changeFields([widget], actionName: actionName) {
            widget.widgetStringValue = value
        }
    }

    private func fieldsDidChange(_ pages: [PDFPage]) {
        var seen: Set<ObjectIdentifier> = []
        for page in pages where seen.insert(ObjectIdentifier(page)).inserted {
            pdfView?.annotationsChanged(on: page)
        }
        fieldRevision += 1
        onChange?()
    }

    // MARK: Typing in a text field

    /// Starts typing in a text field.
    func beginFieldEditing(_ widget: PDFAnnotation) {
        guard widget.isFillableField, widget.isTextField, widget.page != nil else { return }
        endTextEditing()
        if let current = fieldEditingAnnotation, current !== widget { endFieldEditing() }
        noteEditingAnnotation = nil
        selectedAnnotation = nil
        fieldEditingAnnotation = widget
        pdfView?.showFieldEditor(for: widget)
    }

    /// Stops typing: `commit` keeps what was typed (one undo step), otherwise it's dropped.
    func endFieldEditing(commit: Bool = true) {
        guard let widget = fieldEditingAnnotation else { return }
        let text = pdfView?.fieldEditorText
        fieldEditingAnnotation = nil
        pdfView?.hideFieldEditor()
        if commit, let text { setFieldValue(text, of: widget) }
    }

    /// Tab and Shift-Tab: the next or previous text field, from the one being typed in.
    func moveFieldEditing(forward: Bool) {
        guard let current = fieldEditingAnnotation else { return }
        let fields = document.fillableTextFields()
        endFieldEditing()
        guard !fields.isEmpty else { return }
        let index = fields.firstIndex { $0 === current } ?? (forward ? -1 : 0)
        let next = fields[(index + (forward ? 1 : -1) + fields.count) % fields.count]
        if let page = next.page, let view = pdfView {
            let visible = view.convert(view.bounds, to: page)
            if !visible.contains(next.bounds) { view.go(to: next.bounds.insetBy(dx: -40, dy: -40), on: page) }
        }
        beginFieldEditing(next)
    }
}
