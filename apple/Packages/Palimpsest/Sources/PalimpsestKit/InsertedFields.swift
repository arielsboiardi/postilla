// SPDX-License-Identifier: GPL-3.0-or-later
//
// Form fields on pages put into a PDFKit document. PDFKit takes the fields of one name
// for one field, so that a page inserted from another form shows, and gets, the values of
// this document's fields; and in some documents it forgets the names of the fields on a
// page as it's put in (macOS 27.2).

import ObjectiveC
import Palimpsest
import PDFKit

private let fieldNameKey = PDFAnnotationKey(rawValue: "/T")
private var renamesKey: UInt8 = 0

extension PDFDocument {
    /// Puts a page in, its form fields keeping their names and its buttons their states;
    /// and their values, but for a field the document shows elsewhere too. (PDFKit gives a
    /// field the value last shown under its name, on a page since taken out, say.)
    public func insertPage(_ page: PDFPage, at index: Int) {
        let widgets = page.annotations.filter { $0.type == "Widget" }.map { (widget: $0, name: $0.fieldName) }
        let buttons = widgets.map(\.widget).filter { $0.widgetFieldType == .button }.map { (widget: $0, state: $0.buttonWidgetState) }
        let texts = widgets.map(\.widget).filter { $0.widgetFieldType == .text || $0.widgetFieldType == .choice }
            .map { (widget: $0, text: $0.widgetStringValue) }
        insert(page, at: index)
        for case let (widget, name?) in widgets where widget.fieldName != name { widget.setFieldName(name) }

        if buttons.contains(where: { $0.widget.buttonWidgetState != $0.state }) || texts.contains(where: { $0.widget.widgetStringValue != $0.text }) {
            let elsewhere = Set((0..<pageCount).compactMap { self.page(at: $0) }.filter { $0 !== page }.flatMap(\.annotations)
                .filter { $0.type == "Widget" }.compactMap(\.fieldName))
            func isOwn(_ widget: PDFAnnotation) -> Bool { !elsewhere.contains(widget.fieldName ?? "") }
            for (widget, text) in texts where widget.widgetStringValue != text && isOwn(widget) { widget.widgetStringValue = text ?? "" }
            for (button, state) in buttons where state == .offState && button.buttonWidgetState != state && isOwn(button) {
                button.buttonWidgetState = state
            }
        }
        // Said again (after those off: radio buttons share one state), or PDFKit turns them
        // off, on screen too, when it writes the document.
        for (button, state) in buttons where state == .onState { button.buttonWidgetState = state }
    }

    /// Gives the fields of `pages`, copies of pages of one file about to be put into this
    /// document, names of their own where the document has a field of the name: as
    /// `Document.importPages` does in the file (a suffix on the first part of the name).
    public func separateFields(on pages: [PDFPage]) {
        func top(_ name: String) -> String { String(name.prefix { $0 != "." }) }
        let widgets = pages.flatMap(\.annotations).filter { $0.type == "Widget" && $0.fieldName != nil }
        guard !widgets.isEmpty else { return }
        var taken = Set<String>()
        for index in 0..<pageCount {
            for widget in page(at: index)?.annotations ?? [] where widget.type == "Widget" {
                if let name = widget.fieldName { taken.insert(top(name)) }
            }
        }
        var renames: [String: String] = [:]
        for name in widgets.compactMap(\.fieldName).map(top) where renames[name] == nil {
            var new = name, n = 2
            while taken.contains(new) { new = "\(name)_\(n)"; n += 1 }
            taken.insert(new)
            renames[name] = new
        }
        for widget in widgets {
            guard let name = widget.fieldName, let new = renames[top(name)], new != top(name) else { continue }
            widget.setFieldName(new + name.dropFirst(top(name).count))
        }
        for page in pages { page.fieldRenames = renames }
    }
}

extension PDFPage {
    /// What `separateFields` named the fields of this page and of those put in with it.
    var fieldRenames: [String: String] {
        get { objc_getAssociatedObject(self, &renamesKey) as? [String: String] ?? [:] }
        set { objc_setAssociatedObject(self, &renamesKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// The name in this document of the field its file calls `name` (see `separateFields`).
    public func fieldName(for name: String) -> String {
        let top = name.prefix { $0 != "." }
        return (fieldRenames[String(top)] ?? String(top)) + name.dropFirst(top.count)
    }
}

extension PDFAnnotation {
    /// (`fieldName` can't be set on a widget whose field is its parent.)
    func setFieldName(_ name: String) { setValue(name, forAnnotationKey: fieldNameKey) }
}

extension FileBridge {
    /// Makes PDFKit show the value of choice fields it reads wrong: where only some options
    /// have a value of their own, it takes one option for another (macOS 27.2).
    static func correctChoices(in pdf: PDFDocument, from document: Palimpsest.Document) {
        correctChoices(on: (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }, from: document)
    }

    /// The same for pages inserted from the file `document`, whose fields may have new names.
    static func correctChoices(on pages: [PDFPage], from document: Palimpsest.Document) {
        var texts: [String: String] = [:]
        for field in document.acroForm?.fields ?? [] where field.kind == .choice {
            let options = document.options(of: field)
            guard options.contains(where: { $0.export != $0.text }), options.contains(where: { $0.export == $0.text }),
                  let value = document.value(of: field)?.textValue else { continue }
            texts[field.fullName] = options.first { $0.export == value }?.text ?? value
        }
        guard !texts.isEmpty else { return }
        for page in pages {
            let shown = Dictionary(texts.map { (page.fieldName(for: $0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
            for widget in page.annotations where widget.type == "Widget" {
                if let text = widget.fieldName.flatMap({ shown[$0] }), widget.widgetStringValue != text { widget.widgetStringValue = text }
            }
        }
    }
}
