// SPDX-License-Identifier: GPL-3.0-or-later
//
// A file kept and changed by Palimpsest, shown by PDFKit.

import CoreGraphics
import Foundation
import Palimpsest
import PDFKit

/// A PDF file whose objects Palimpsest keeps for as long as it is open, shown by PDFKit.
///
/// Annotations of the types it owns (`ownedTypes`) are Palimpsest's: every change to them is
/// a change to the file's objects (`edit`), undone by putting the objects back (`undo`),
/// and PDFKit shows them through stand-ins (`StoreAnnotation`) that draw the file's own
/// appearance streams with Core Graphics. Saving writes the changed objects after the
/// file's bytes; PDFKit's writer isn't used. So are changes to the pages (turned, removed,
/// put in order, inserted from other files: `insertPages`) and to the values of form
/// fields (`fill`): the file changes first, and PDFKit's document is made to show it.
/// Other annotations (links, widgets) are shown by PDFKit's own.
public final class EditableFile {
    /// The file and the changes made since it was opened or saved.
    public private(set) var document: Document
    /// What PDFKit shows. Don't save it: its annotations of the owned types are stand-ins.
    public let pdf: PDFDocument
    public let ownedTypes: Set<PDFName>
    /// Called with each page whose stand-ins changed, to redraw it.
    public var pageChanged: ((PDFPage) -> Void)?
    /// Gives a stand-in the properties an app reads from PDFKit annotations, beyond those
    /// `StoreAnnotation.showProperties` gives it; called after every change to it, with
    /// the annotation's dictionary and the document (to follow its references).
    private let mirror: ((StoreAnnotation, PDFDictionary, Document) -> Void)?
    /// Draws an annotation of a type PDFKit doesn't draw (in page coordinates); false for
    /// the types PDFKit draws. Used for annotations without an appearance of their own.
    private let drawsItself: ((PDFAnnotation, CGContext) -> Bool)?

    /// By object number: one for each time a page lists the annotation (a file may list one
    /// annotation on several pages).
    private var standIns: [Int: [StoreAnnotation]] = [:]
    /// Annotations of the owned types that PDFKit holds (made through PDFKit on a page the
    /// file didn't have yet, then saved): PDFKit's, as other types are.
    private var foreign: Set<Int> = []
    /// PDFKit's pages and the file's: by identity, so the pairs hold when the app moves,
    /// removes or inserts PDFKit's pages (an inserted page is no page of the file's until
    /// a save).
    private var pageIDs: [ObjectIdentifier: (page: PDFPage, id: ObjectID)] = [:]
    /// PDFKit's page for each page of the file there has been, by object number: one taken
    /// out is kept, to be shown again when that's undone.
    private var pdfPages: [Int: PDFPage] = [:]
    /// The file's pages now, in order.
    private var order: [Int] = []
    private var listedPages: Set<Int> = []
    /// PDFKit's own annotations (links, widgets) and the file's.
    private var paired: [ObjectIdentifier: (annotation: PDFAnnotation, id: ObjectID)] = [:]
    private var widgets: [Int: [PDFAnnotation]] = [:]
    /// How many of those each page has.
    private var pairedCounts: [ObjectIdentifier: Int] = [:]
    /// PDFKit's annotations as the store made them show the file (the fields it filled, those of
    /// pages it inserted), since the last save: what they hold then is no edit of the app's.
    private var shownAs: [ObjectIdentifier: (version: Int, fingerprint: [String: String])] = [:]

    public init(data: Data, ownedTypes: Set<PDFName> = ["Square", "Circle"],
                drawsItself: ((PDFAnnotation, CGContext) -> Bool)? = nil,
                mirror: ((StoreAnnotation, PDFDictionary, Document) -> Void)? = nil) throws {
        self.mirror = mirror
        self.drawsItself = drawsItself
        document = try Document(data: data)
        if document.isEncrypted { throw PalimpsestError.encrypted }
        if let file = document.file, file.wasRepaired { throw PalimpsestError.damaged(file.warnings.first ?? "its cross-reference is damaged") }
        guard let pdf = PDFDocument(data: data) else { throw PalimpsestError.badObject(ObjectID(0), "PDFKit can't read the file") }
        guard pdf.pageCount == (try document.pageCount) else { throw PalimpsestError.refused("PDFKit reads another number of pages") }
        self.pdf = pdf
        self.ownedTypes = ownedTypes
        try pairPages()
        for (index, number) in order.enumerated() {
            guard let pdfPage = pdfPages[number] else { continue }
            try adopt(pdfPage, as: document.page(at: index), number: index + 1)
        }
        FileBridge.correctChoices(in: pdf, from: document)
    }

    /// Puts stand-ins in place of the page's annotations of the owned types, and pairs
    /// PDFKit's other ones with the file's. `number`: for messages.
    private func adopt(_ pdfPage: PDFPage, as page: Page, number: Int) throws {
        // PDFKit lists a page's annotations in /Annots order.
        let owned = try ownedIDs(on: page)
        let theirs = pdfPage.annotations.filter { $0.type.map { ownedTypes.contains(PDFName($0)) } ?? false }
        guard theirs.count == owned.count else {
            throw PalimpsestError.refused("PDFKit reads \(theirs.count) owned annotations on page \(number), the file has \(owned.count)")
        }
        for (annotation, id) in zip(theirs, owned) {
            let d = document.object(id).dictionaryValue ?? [:]
            let subtype = document.value("Subtype", in: d)?.nameValue?.string
            let rect = document.value("Rect", in: d)?.rectValue?.standardized
            guard annotation.type == subtype, rect.map({ FileBridge.sameplace(annotation, $0) }) ?? true else {
                throw PalimpsestError.refused("PDFKit reads another annotation than object \(id.number) on page \(number)")
            }
        }
        guard !theirs.isEmpty else { return try pair(pdfPage, with: page) }
        // Each stand-in where its annotation was: PDFKit lists and draws annotations in
        // /Annots order, and a save writes them as PDFKit lists them. PDFKit only adds
        // at the end, so the annotations from the first owned one on are added again.
        let listed = pdfPage.annotations
        let first = listed.firstIndex { $0 === theirs[0] } ?? listed.endIndex
        var made = zip(theirs, owned).reduce(into: [ObjectIdentifier: StoreAnnotation]()) { made, pair in
            made[ObjectIdentifier(pair.0)] = makeStandIn(for: pair.1)
        }
        // The popups PDFKit keeps for them (its own, or the file's) go with them: a
        // stand-in has none, and the file's stay in the file as they are.
        let replaced = Set(theirs.map(ObjectIdentifier.init))
        let popups = Set(listed.compactMap { a in a.popup.flatMap { replaced.contains(ObjectIdentifier(a)) ? ObjectIdentifier($0) : nil } })
        for annotation in listed[first...] { pdfPage.removeAnnotation(annotation) }
        for popup in listed[..<first] where popups.contains(ObjectIdentifier(popup)) { pdfPage.removeAnnotation(popup) }
        for annotation in listed[first...] where !popups.contains(ObjectIdentifier(annotation)) {
            Self.place(made.removeValue(forKey: ObjectIdentifier(annotation)) ?? annotation, on: pdfPage)
        }
        try pair(pdfPage, with: page)
    }

    /// Pairs PDFKit's own annotations on a page with the file's, in order.
    private func pair(_ pdfPage: PDFPage, with page: Page) throws {
        let ids = try page.annotationIDs.filter { !isStandIn($0) }
        let listed = pdfPage.annotations.filter { !($0 is StoreAnnotation) }
        let types = ids.map { document.object($0).dictionaryValue.flatMap { document.value("Subtype", in: $0)?.nameValue?.string } }
        guard let pairs = FileBridge.align(types, listed.map(\.type)) else {
            throw PalimpsestError.refused("PDFKit lists other annotations than page \(page.id.number) has")
        }
        var count = 0
        for case let (i?, k?) in pairs {
            let annotation = listed[k]
            count += 1
            paired[ObjectIdentifier(annotation)] = (annotation, ids[i])
            if annotation.type == "Widget", widgets[ids[i].number]?.contains(where: { $0 === annotation }) != true {
                widgets[ids[i].number, default: []].append(annotation)
            }
        }
        pairedCounts[ObjectIdentifier(pdfPage)] = count
    }

    /// The file's object for an annotation PDFKit shows: a stand-in's, or one of PDFKit's own.
    public func objectID(of annotation: PDFAnnotation) -> ObjectID? {
        if let standIn = annotation as? StoreAnnotation { return standIn.objectID }
        return paired[ObjectIdentifier(annotation)].flatMap { $0.annotation === annotation ? $0.id : nil }
    }

    func pairedCount(on page: PDFPage) -> Int { pairedCounts[ObjectIdentifier(page)] ?? 0 }

    /// How the store made one of PDFKit's annotations show the file, if it did since the
    /// last save.
    func shown(_ annotation: PDFAnnotation) -> (id: ObjectID, version: Int, fingerprint: [String: String])? {
        guard let id = objectID(of: annotation), let shown = shownAs[ObjectIdentifier(annotation)] else { return nil }
        return (id, shown.version, shown.fingerprint)
    }

    private func noteShown(_ annotation: PDFAnnotation) {
        shownAs[ObjectIdentifier(annotation)] = (annotation.editVersion, FileBridge.fingerprint(annotation))
    }

    /// Adds an annotation to a page. PDFKit gives a text note added to a page a popup of
    /// its own, which it lists and saves: it's taken off, since the file has the note's
    /// popups as they are.
    private static func place(_ annotation: PDFAnnotation, on page: PDFPage) {
        let had = annotation.popup
        page.addAnnotation(annotation)
        guard let popup = annotation.popup, annotation is StoreAnnotation || had == nil else { return }
        page.removeAnnotation(popup)
        // PDFKit takes the note's text away with its popup.
        let contents = annotation.contents
        annotation.popup = nil
        annotation.contents = contents
    }

    /// A stand-in for annotation `id`, showing it, not yet on a page.
    private func makeStandIn(for id: ObjectID) -> StoreAnnotation {
        let dictionary = values(of: id)
        let rect = dictionary["Rect"]?.rectValue?.standardized ?? .zero
        let standIn = StoreAnnotation(id: id, subtype: dictionary.name("Subtype") ?? "Square", rect: rect)
        show(dictionary, on: standIn)
        standIns[id.number, default: []].append(standIn)
        return standIn
    }

    /// Annotation `id`'s dictionary, its values that the file gives by reference in place.
    private func values(of id: ObjectID) -> PDFDictionary {
        document.object(id).dictionaryValue.map(document.directValues) ?? [:]
    }

    /// The properties a stand-in had before an app edited them, on an annotation that is
    /// on no page: what the file's dictionary `d` is shown as. An app tells by it which of
    /// the stand-in's properties were changed.
    public func unedited(_ standIn: StoreAnnotation, dictionary d: PDFDictionary) -> StoreAnnotation {
        let original = StoreAnnotation(id: standIn.objectID, subtype: d.name("Subtype") ?? "Square",
                                       rect: d["Rect"]?.rectValue?.standardized ?? .zero)
        original.showProperties(d, in: document)
        mirror?(original, d, document)
        return original
    }

    /// Makes a change to the file's objects (`body` gets the document), shows it, and
    /// returns it for undo. A change that throws leaves the file as it was.
    @discardableResult
    public func edit(_ body: (Document) throws -> Void) throws -> Document.Change {
        let change = try document.recordingChange { try body(document) }
        show(change)
        return change
    }

    public func undo(_ change: Document.Change) {
        document.undo(change)
        show(change)
    }

    public func redo(_ change: Document.Change) {
        document.redo(change)
        show(change)
    }

    /// The file with the changes added as an incremental update (the file as it is if
    /// nothing changed). Changes made before can still be undone: they are kept by object
    /// number, which updates keep.
    public func save() throws -> Data {
        let data = try document.savedData()
        try didSave(data)
        return data
    }

    /// The file was saved as `data`, this document's changes included (by `FileBridge`,
    /// say): later changes build on it.
    public func didSave(_ data: Data) throws {
        document = try document.rebased(onto: data)
        shownAs = [:]
        foreign = []
        try pairPages()
        for number in order {
            guard let pdfPage = pdfPages[number] else { continue }
            let page = Page(document: document, id: document.reference(to: number))
            for id in try ownedIDs(on: page) where standIns[id.number] == nil { foreign.insert(id.number) }
            // (What PDFKit's copy brought in is PDFKit's.)
            try pair(pdfPage, with: page)
        }
        // The bridge knows those of the pages the file lists now; a page taken out may come back.
        for (number, pdfPage) in pdfPages where !listedPages.contains(number) {
            for annotation in pdfPage.annotations where !(annotation is StoreAnnotation) { noteShown(annotation) }
        }
    }

    /// Whether annotation `id` is shown by a stand-in (and so is the store's).
    public func isStandIn(_ id: ObjectID) -> Bool { standIns[id.number] != nil }

    /// Pairs PDFKit's pages with the file's, by index: when the file is read, or saved
    /// from what PDFKit shows.
    private func pairPages() throws {
        let ids = try document.pageIDs
        guard ids.count == pdf.pageCount else { throw PalimpsestError.refused("PDFKit shows another number of pages") }
        for (index, id) in ids.enumerated() {
            guard let page = pdf.page(at: index) else { continue }
            pageIDs[ObjectIdentifier(page)] = (page, id)
            pdfPages[id.number] = page
        }
        setOrder(ids)
    }

    private func setOrder(_ ids: [ObjectID]) {
        order = ids.map(\.number)
        listedPages = Set(order)
    }

    // MARK: Pages

    /// Inserts pages of other files before the page now at `index` (after the last one at
    /// the page count), as their files have them, and shows them: `pages` are PDFKit's
    /// copies of them, on no document yet, each with its file and its index there. Copy them
    /// from a document opened for this insertion only: PDFKit's copies of a page share its
    /// annotations in part, so that edits to one show in later ones, and are saved with the
    /// document copied from. Returns the change, for undo. Throws, with nothing changed, when a page can't be taken.
    public func insertPages(_ pages: [(page: PDFPage, source: PageSource, index: Int)], at index: Int,
                            then body: (Document, [ObjectID]) throws -> Void = { _, _ in }) throws -> Document.Change {
        var ids: [ObjectID] = []
        let change = try document.recordingChange {
            var start = 0
            while start < pages.count {
                // Pages of one file together, so that links between them hold.
                let end = pages[start...].firstIndex { $0.source !== pages[start].source } ?? pages.count
                let result = try document.importPages(pages[start..<end].map(\.index), of: pages[start].source.document, at: index + start)
                ids += result.pageIDs
                start = end
            }
            try body(document, ids)
        }
        do {
            for (item, id) in zip(pages, ids) {
                pageIDs[ObjectIdentifier(item.page)] = (item.page, id)
                pdfPages[id.number] = item.page
                try adopt(item.page, as: Page(document: document, id: id), number: item.index + 1)
            }
        } catch {
            for (item, id) in zip(pages, ids) {
                pageIDs[ObjectIdentifier(item.page)] = nil
                pdfPages[id.number] = nil
            }
            document.undo(change)
            throw error
        }
        // Each field with its name in this document before PDFKit has the page: it takes
        // fields of one name for one field, and gives them one value.
        let names = Dictionary((document.acroForm?.fields ?? []).flatMap { field in field.widgetIDs.map { ($0.number, field.fullName) } },
                               uniquingKeysWith: { first, _ in first })
        for annotation in pages.flatMap(\.page.annotations) where annotation.type == "Widget" {
            if let name = objectID(of: annotation).flatMap({ names[$0.number] }), annotation.fieldName != name { annotation.setFieldName(name) }
        }
        show(change)
        FileBridge.correctChoices(in: pdf, from: document)
        for item in pages {
            for annotation in item.page.annotations where !(annotation is StoreAnnotation) { noteShown(annotation) }
        }
        return change
    }

    /// Shows a change made to the file (or undone).
    private func show(_ change: Document.Change) {
        let numbers = change.objectNumbers
        var moved = false
        if let ids = try? document.pageIDs, ids.map(\.number) != order {
            setOrder(ids)
            showOrder()
            moved = true
        }
        for number in order where numbers.contains(number) {
            guard let page = pdfPages[number],
                  let rotation = try? Page(document: document, id: document.reference(to: number)).rotation else { continue }
            if (page.rotation - rotation) % 360 != 0 { page.rotation = (rotation % 360 + 360) % 360 }
        }
        refresh(change)
        // (A page put back may show values of another's fields: see `insertPage`.)
        showFields(all: moved, changed: numbers)
    }

    /// Makes PDFKit's document list the file's pages, in order. (Pages only PDFKit has,
    /// which the store couldn't take, stay behind the page they follow.)
    private func showOrder() {
        var target: [PDFPage] = order.compactMap { pdfPages[$0] }
        guard target.count == order.count else { return }
        let current = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
        for (index, page) in current.enumerated() where pageIDs[ObjectIdentifier(page)]?.page !== page {
            let before = index > 0 ? target.firstIndex { $0 === current[index - 1] } : nil
            target.insert(page, at: before.map { $0 + 1 } ?? (index == 0 ? 0 : target.count))
        }
        pdf.setPages(target)
    }

    // MARK: Form fields

    /// The field a widget PDFKit shows belongs to, and the fields that share its name
    /// (PDFKit takes them for one); empty when the form doesn't list it.
    private func fields(of widget: PDFAnnotation) -> [FormField] {
        guard let id = objectID(of: widget), let all = document.acroForm?.fields,
              let field = all.first(where: { $0.widgetIDs.contains { $0.number == id.number } }) else { return [] }
        return all.filter { $0.fullName == field.fullName && $0.kind == field.kind }
    }

    /// Gives the field of `widget` the text `text`: a text field's, or for a choice field
    /// the option shown as that text, or the text itself. Its widgets are drawn by PDFKit,
    /// as it draws them on screen. Throws, with nothing changed, when it can't be done here.
    public func fill(_ widget: PDFAnnotation, with text: String) throws -> Document.Change {
        let fields = fields(of: widget)
        guard let kind = fields.first?.kind, kind == .text || kind == .choice else { throw PalimpsestError.refused("not a text or choice field of the form") }
        // PDFKit can show one choice of several only.
        guard !fields.contains(where: { document.value(of: $0)?.arrayValue != nil }) else { throw PalimpsestError.refused("a field with several values") }
        // (No longer than the field takes, /MaxLen, as PDFKit saves it.)
        let limit = kind == .text ? widget.maximumLength : 0
        let text = limit > 0 ? String(text.prefix(limit)) : text
        return try filling(fields) { field in
            for id in field.widgetIDs { for shown in widgets[id.number] ?? [] { shown.widgetStringValue = text } }
            guard kind == .choice else { return .text(text) }
            let options = document.options(of: field)
            return .choice(text.isEmpty ? [] : [options.first { $0.text == text }?.export ?? text])
        }
    }

    /// Turns on the button `widget` (and those of its field with the same state), the
    /// others of its field off; or turns its field off. Throws when the field's buttons
    /// have no drawing by state, so that the file can't say which is on.
    public func press(_ widget: PDFAnnotation, on: Bool) throws -> Document.Change {
        let fields = fields(of: widget)
        guard let id = objectID(of: widget), let kind = fields.first?.kind, kind == .checkbox || kind == .radio,
              fields.allSatisfy({ $0.widgetIDs.allSatisfy { document.onState(ofWidget: $0) != nil } }),
              let state = document.onState(ofWidget: id) else { throw PalimpsestError.refused("not a button with drawings of its states") }
        return try filling(fields) { _ in on ? .state(state) : .off }
    }

    private func filling(_ fields: [FormField], value: (FormField) -> FieldValue) throws -> Document.Change {
        let numbers = Set(fields.flatMap { $0.widgetIDs.map(\.number) + [$0.id.number] })
        do {
            return try edit { document in
                for field in fields {
                    for id in try document.setValue(value(field), of: field) {
                        guard let shown = widgets[id.number]?.first, let picture = StoreAnnotation.pdfKitPicture(of: shown) else {
                            throw PalimpsestError.refused("widget \(id.number) can't be drawn")
                        }
                        let drawing = try Appearance.importing(page: 0, of: picture, into: document)
                        try document.setAppearance(Self.variableText(drawing, in: document), ofWidget: id)
                    }
                }
            }
        } catch {
            showFields(all: false, changed: numbers)
            throw error
        }
    }

    /// A field's drawing, its text marked as the part a reader that changes the value
    /// replaces (12.7.4.3: /Tx BMC … EMC).
    private static func variableText(_ drawing: ObjectID, in document: Document) -> ObjectID {
        let box = document.object(drawing).streamValue?.dictionary["BBox"]?.rectValue ?? .zero
        return Appearance.form(bbox: box, content: Data("/Tx BMC q /Fm0 Do Q EMC".utf8),
                               resources: ["XObject": .dictionary(["Fm0": .reference(drawing)])], in: document)
    }

    /// Makes PDFKit's widgets show the values of the fields among `changed` (or all).
    private func showFields(all: Bool, changed: Set<Int>) {
        guard !widgets.isEmpty, all || changed.contains(where: { widgets[$0] != nil }) || changed.contains(where: isField),
              let fields = document.acroForm?.fields else { return }
        for field in fields where all || changed.contains(field.id.number) || field.widgetIDs.contains(where: { changed.contains($0.number) }) {
            let shown = field.widgetIDs.flatMap { id in (widgets[id.number] ?? []).map { (id, $0) } }
            switch field.kind {
            case .text, .choice:
                let value = document.value(of: field)
                let raw = value?.textValue ?? value?.arrayValue?.compactMap { document.resolve($0).textValue }.first ?? ""
                let text = field.kind == .choice ? document.options(of: field).first { $0.export == raw }?.text ?? raw : raw
                for (_, widget) in shown where (widget.widgetStringValue ?? "") != text { widget.widgetStringValue = text }
            case .checkbox, .radio:
                let states = shown.map { id, widget in
                    (widget, document.object(id).dictionaryValue?.name("AS")?.string ?? "Off")
                }
                // Those off first: PDFKit keeps one state for a group of radio buttons, so
                // turning one off later would turn off the one that's on.
                for on in [false, true] {
                    for (widget, state) in states where (state != "Off") == on {
                        widget.buttonWidgetState = on ? .onState : .offState
                        widget.setValue("/" + state, forAnnotationKey: .appearanceState)
                    }
                }
            default: continue
            }
            for (_, widget) in shown {
                noteShown(widget)
                if let page = widget.page { pageChanged?(page) }
            }
        }
    }

    private func isField(_ number: Int) -> Bool {
        document.object(ObjectID(number)).dictionaryValue.map { $0["FT"] != nil || $0["V"] != nil } ?? false
    }

    /// The file's page that PDFKit's `page` shows; nil for a page added since the file was
    /// read or saved.
    public func pageID(of page: PDFPage) -> ObjectID? {
        pageIDs[ObjectIdentifier(page)].flatMap { $0.page === page && listedPages.contains($0.id.number) ? $0.id : nil }
    }

    /// Whether `type` (a subtype, as PDFKit's `type` gives it) is Palimpsest's.
    public func owns(type: String?) -> Bool {
        guard let type else { return false }
        return ownedTypes.contains(PDFName(type.hasPrefix("/") ? String(type.dropFirst()) : type))
    }

    /// Shows the stand-in as the file has it again, dropping what was done to its PDFKit
    /// properties (an edit that couldn't be made a change).
    public func revert(_ standIn: StoreAnnotation) {
        guard document.object(standIn.objectID).dictionaryValue != nil else { return }
        let dictionary = values(of: standIn.objectID)
        show(dictionary, on: standIn)
        if let page = standIn.page { pageChanged?(page) }
    }

    /// The stand-in showing annotation `id` (on `page`, when given).
    public func standIn(for id: ObjectID, on page: PDFPage? = nil) -> StoreAnnotation? {
        standIns[id.number]?.first { page == nil || $0.page === page }
    }

    // MARK: Stand-ins

    private func ownedIDs(on page: Page) throws -> [ObjectID] {
        try page.annotationIDs.filter { id in
            guard !foreign.contains(id.number),
                  let subtype = document.object(id).dictionaryValue.flatMap({ document.value("Subtype", in: $0)?.nameValue }) else { return false }
            return ownedTypes.contains(subtype)
        }
    }

    private func refresh(_ change: Document.Change) {
        let numbers = change.objectNumbers
        for number in order {
            guard let page = pdfPages[number] else { continue }
            let pageID = document.reference(to: number)
            let shown = page.annotations.compactMap { $0 as? StoreAnnotation }
            let owned = (try? ownedIDs(on: Page(document: document, id: pageID))) ?? []
            guard numbers.contains(pageID.number) || owned.contains(where: { numbers.contains($0.number) })
                    || shown.contains(where: { numbers.contains($0.objectID.number) }) else { continue }
            try? sync(page, changed: numbers)
            pageChanged?(page)
        }
    }

    /// Makes the page's stand-ins the owned annotations its /Annots lists, and draws again
    /// those whose objects are among `changed` (all when nil).
    private func sync(_ pdfPage: PDFPage, changed: Set<Int>? = nil) throws {
        guard let pageID = pageID(of: pdfPage) else { return }
        let owned = try ownedIDs(on: Page(document: document, id: pageID))
        let numbers = Set(owned.map(\.number))
        for shown in pdfPage.annotations.compactMap({ $0 as? StoreAnnotation }) where !numbers.contains(shown.objectID.number) {
            pdfPage.removeAnnotation(shown)
            let others = standIns[shown.objectID.number]?.filter { $0 !== shown } ?? []
            standIns[shown.objectID.number] = others.isEmpty ? nil : others
        }
        var here = Dictionary(grouping: pdfPage.annotations.compactMap { $0 as? StoreAnnotation }, by: \.objectID.number)
        for id in owned {
            if let standIn = here[id.number]?.first {
                here[id.number]?.removeFirst()
                if let changed, !changed.contains(id.number), !(standIn.formNumber.map(changed.contains) ?? false) { continue }
                show(values(of: id), on: standIn)
            } else {
                Self.place(makeStandIn(for: id), on: pdfPage)
            }
        }
        // PDFKit adds at the end: one put back by an undo goes where /Annots has it, among
        // PDFKit's own annotations too.
        let listed = pdfPage.annotations
        var left = Dictionary(grouping: listed.filter { objectID(of: $0) != nil }, by: { objectID(of: $0)!.number })
        let ordered = try Page(document: document, id: pageID).annotationIDs.compactMap {
            left[$0.number]?.isEmpty == false ? left[$0.number]?.removeFirst() : nil
        }
        let members = Set(ordered.map(ObjectIdentifier.init))
        let shown = listed.filter { members.contains(ObjectIdentifier($0)) }
        guard let first = zip(shown, ordered).enumerated().first(where: { $1.0 !== $1.1 })?.offset else { return }
        for annotation in ordered[first...] { pdfPage.removeAnnotation(annotation) }
        for annotation in ordered[first...] { Self.place(annotation, on: pdfPage) }
    }

    /// Gives a stand-in the annotation's properties, then its drawing (which, for an
    /// annotation without one, PDFKit makes from those properties).
    private func show(_ dictionary: PDFDictionary, on standIn: StoreAnnotation) {
        standIn.showProperties(dictionary, in: document)
        mirror?(standIn, dictionary, document)
        standIn.show(drawing(for: standIn.objectID, dictionary: dictionary, standIn: standIn))
    }

    /// What a stand-in draws for annotation `id`: its normal appearance, or, if it has
    /// none (12.5.5 allows that for most types), one drawn from its keys and not added to
    /// the file: by Palimpsest for areas, by PDFKit from the stand-in's properties for the rest.
    private func drawing(for id: ObjectID, dictionary: PDFDictionary, standIn: StoreAnnotation) -> StoreAnnotation.Drawing {
        let flags = AnnotationFlags(rawValue: dictionary.integer("F") ?? 0)
        let rect = dictionary["Rect"]?.rectValue?.standardized ?? .zero
        var form: ObjectID?
        var data: Data?
        if let n = dictionary["AP"]?.dictionaryValue?["N"] {
            var appearance = n
            if case .dictionary(let states) = document.resolve(n) {
                appearance = dictionary.name("AS").flatMap { states[$0] } ?? .null
            }
            if case .reference(let ref) = appearance {
                form = ref
                data = try? Appearance.standalonePage(of: ref, in: document)
            }
        } else {
            let scratch = Document()
            if let drawn = try? Appearance.drawShape(Annotation(id: id, dictionary: dictionary), in: scratch) {
                data = try? Appearance.standalonePage(of: drawn, in: scratch)
            } else {
                data = StoreAnnotation.picture(of: standIn.bounds) { context in
                    if drawsItself?(standIn, context) != true { standIn.drawAsPDFKit(in: context) }
                }
            }
        }
        let page = data.flatMap { CGDataProvider(data: $0 as CFData) }.flatMap { CGPDFDocument($0)?.page(at: 1) }
        return .init(rect: rect, page: flags.contains(.hidden) || flags.contains(.noView) ? nil : page, formNumber: form?.number)
    }
}

/// What PDFKit shows for an annotation Palimpsest owns: its appearance as the file has it,
/// drawn into its /Rect (12.5.5). Change it through `EditableFile.edit`, not its properties.
public final class StoreAnnotation: PDFAnnotation {
    public let objectID: ObjectID

    /// What it draws, made from the file when it changes: PDFKit draws on other threads,
    /// and a stand-in never reads the file while drawing.
    struct Drawing {
        let rect: CGRect
        let page: CGPDFPage?
        let formNumber: Int?
    }

    private let lock = NSLock()
    private var drawing: Drawing?
    private var drawnFromProperties = false

    /// Whether it's drawn from its PDFKit properties, as PDFKit draws them, rather than
    /// with its file's drawing: while an app changes them live (a point of a line
    /// dragged), before the change is made one to the file and drawn.
    public var isBeingEdited: Bool {
        get { lock.lock(); defer { lock.unlock() }; return drawnFromProperties }
        set { lock.lock(); drawnFromProperties = newValue; lock.unlock() }
    }

    init(id: ObjectID, subtype: PDFName, rect: CGRect) {
        objectID = id
        super.init(bounds: rect, forType: PDFAnnotationSubtype(rawValue: "/" + subtype.string), withProperties: nil)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ drawing: Drawing) {
        lock.lock(); defer { lock.unlock() }
        self.drawing = drawing
    }

    var formNumber: Int? {
        lock.lock(); defer { lock.unlock() }
        return drawing?.formNumber
    }

    /// Gives it the PDFKit properties the dictionary describes: bounds, colours (the
    /// line's with /CA as its alpha), border, contents and author. They are what an app
    /// reads; changing them changes nothing in the file.
    func showProperties(_ d: PDFDictionary, in document: Document) {
        var rect = d["Rect"]?.rectValue?.standardized ?? .zero
        // A text note's icon, as PDFKit shows one: 24 points wide, its top left corner
        // where the file's is.
        if d.name("Subtype") == "Text" { rect = CGRect(x: rect.minX, y: rect.maxY - 24, width: 24, height: 24) }
        if bounds != rect { bounds = rect }
        let alpha = CGFloat(d.number("CA") ?? 1)
        color = Self.color(d["C"]?.arrayValue?.compactMap(\.numberValue))?.withAlphaComponent(alpha) ?? .clear
        interiorColor = Self.color(d["IC"]?.arrayValue?.compactMap(\.numberValue))
        let bs = d["BS"].flatMap { document.resolve($0).dictionaryValue }
        let border = PDFBorder()
        border.lineWidth = CGFloat(bs?.number("W") ?? d["Border"]?.arrayValue?.dropFirst(2).first?.numberValue ?? 1)
        if bs?.name("S") == "D" {
            border.style = .dashed
            border.dashPattern = (bs?["D"]?.arrayValue?.compactMap(\.numberValue) ?? [3]).map { NSNumber(value: $0) }
        }
        self.border = border
        contents = d["Contents"].flatMap { document.resolve($0).textValue }
        userName = d["T"].flatMap { document.resolve($0).textValue }
        let subtype = d.name("Subtype")
        if let subtype, type != subtype.string { type = subtype.string }
        // Ink strokes and a line's ends are relative to the bounds' origin in PDFKit.
        if subtype == "Ink" {
            for old in paths ?? [] { remove(old) }
            let strokes = d["InkList"].flatMap { document.resolve($0).arrayValue } ?? []
            for stroke in strokes {
                let numbers = document.resolve(stroke).arrayValue?.compactMap(\.numberValue) ?? []
                guard numbers.count >= 2 else { continue }
                let path = KitBezierPath()
                for i in stride(from: 0, to: numbers.count - 1, by: 2) {
                    let p = CGPoint(x: numbers[i] - rect.minX, y: numbers[i + 1] - rect.minY)
                    if i == 0 { path.move(to: p) } else { path.addLineSegment(to: p) }
                }
                path.lineWidth = border.lineWidth
                add(path)
            }
        } else if let subtype, Self.textMarkup.contains(subtype) {
            // Quad points are relative to the bounds' origin in PDFKit.
            let numbers = d["QuadPoints"].flatMap { document.resolve($0).arrayValue }?.compactMap(\.numberValue) ?? []
            quadrilateralPoints = stride(from: 0, to: numbers.count - 1, by: 2).map {
                NSValue(kitPoint: CGPoint(x: numbers[$0] - rect.minX, y: numbers[$0 + 1] - rect.minY))
            }
        } else if subtype == "Text" {
            iconType = Self.iconType(d.name("Name"))
        } else if subtype == "FreeText" {
            showDefaultAppearance(d["DA"].flatMap { document.resolve($0).stringValue }.map { String(decoding: $0.bytes, as: UTF8.self) })
            switch d.integer("Q") ?? 0 {
            case 1: alignment = .center
            case 2: alignment = .right
            default: alignment = .left
            }
            let key = PDFAnnotationKey(rawValue: "/Rotate")
            if let turn = d.integer("Rotate"), turn % 360 != 0 {
                setValue(NSNumber(value: turn), forAnnotationKey: key)
            } else {
                removeValue(forAnnotationKey: key)
            }
        } else if subtype == "Stamp" {
            if let name = d.name("Name") { stampName = name.string }
        } else if subtype == "Line", let l = d["L"]?.arrayValue?.compactMap(\.numberValue), l.count == 4 {
            startPoint = CGPoint(x: l[0] - rect.minX, y: l[1] - rect.minY)
            endPoint = CGPoint(x: l[2] - rect.minX, y: l[3] - rect.minY)
            let ends = d["LE"]?.arrayValue?.compactMap(\.nameValue) ?? []
            startLineStyle = ends.count == 2 ? Self.lineStyle(ends[0]) : .none
            endLineStyle = ends.count == 2 ? Self.lineStyle(ends[1]) : .none
        }
    }

    /// A text note's icon (12.5.6.4, Table 175).
    static func iconType(_ name: PDFName?) -> PDFTextAnnotationIconType {
        switch name?.string {
        case "Comment": return .comment
        case "Key": return .key
        case "Help": return .help
        case "NewParagraph": return .newParagraph
        case "Paragraph": return .paragraph
        case "Insert": return .insert
        default: return .note
        }
    }

    /// A text box's font and text colour from its /DA (12.7.4.3): "/Helvetica 14 Tf 0 g".
    /// A font this system doesn't have by that name is Helvetica at that size.
    func showDefaultAppearance(_ da: String?) {
        let tokens = (da ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" }).map(String.init)
        var size: CGFloat = 12, name = "Helvetica"
        var color = KitColor.black
        for (i, token) in tokens.enumerated() {
            let operands = { (n: Int) -> [CGFloat]? in
                guard i >= n else { return nil }
                let values = tokens[(i - n)..<i].compactMap { Double($0) }.map { CGFloat($0) }
                return values.count == n ? values : nil
            }
            switch token {
            case "Tf" where i >= 2:
                if tokens[i - 2].hasPrefix("/") { name = String(tokens[i - 2].dropFirst()) }
                if let s = Double(tokens[i - 1]), s > 0 { size = CGFloat(s) }
            case "g": if let v = operands(1) { color = KitColor(white: v[0], alpha: 1) }
            case "rg": if let v = operands(3) { color = KitColor(red: v[0], green: v[1], blue: v[2], alpha: 1) }
            case "k": if let v = operands(4) { color = Self.color(v.map(Double.init)) ?? color }
            default: break
            }
        }
        font = KitFont(name: name, size: size) ?? KitFont(name: "Helvetica", size: size)
        fontColor = color
    }

    /// Text markup annotations (12.5.6.10).
    static let textMarkup: Set<PDFName> = ["Highlight", "Underline", "Squiggly", "StrikeOut"]

    /// A line ending's name (12.5.6.7, Table 179) as PDFKit's style.
    public static func lineStyle(_ name: PDFName) -> PDFLineStyle {
        switch name.string {
        case "Square": return .square
        case "Circle": return .circle
        case "Diamond": return .diamond
        case "OpenArrow": return .openArrow
        case "ClosedArrow": return .closedArrow
        default: return .none
        }
    }

    /// PDFKit's line ending style as its name.
    public static func lineStyleName(_ style: PDFLineStyle) -> PDFName {
        switch style {
        case .square: return "Square"
        case .circle: return "Circle"
        case .diamond: return "Diamond"
        case .openArrow: return "OpenArrow"
        case .closedArrow: return "ClosedArrow"
        default: return "None"
        }
    }

    /// The annotation as PDFKit draws it from its properties, into a one-page PDF the size
    /// of its bounds (in page coordinates): an appearance for `Appearance.importing`, for
    /// types Palimpsest doesn't draw yet. PDFKit then decides only how it looks.
    public static func pdfKitPicture(of annotation: PDFAnnotation) -> Data? {
        // On a turned page PDFKit turns most types' drawing by the page's turn (ink,
        // lines, squares, underlines…, not highlights), as it shows them; an appearance is
        // drawn in the page's space, and turns with the page when shown (12.5.5). Off any
        // page, PDFKit draws it so: a copy, of the properties PDFKit holds.
        let isPDFKits = annotation is StoreAnnotation || Swift.type(of: annotation) == PDFAnnotation.self
        if isPDFKits, let page = annotation.page, page.rotation % 360 != 0, let subtype = annotation.type {
            var properties = annotation.annotationKeyValues
            properties.removeValue(forKey: PDFAnnotationKey.appearanceDictionary.rawValue)
            properties.removeValue(forKey: PDFAnnotationKey.page.rawValue)
            let copy = PDFAnnotation(bounds: annotation.bounds, forType: PDFAnnotationSubtype(rawValue: subtype),
                                     withProperties: properties)
            copy.bounds = annotation.bounds
            return picture(of: annotation.bounds) { copy.draw(with: .mediaBox, in: $0) }
        }
        // A widget isn't to be copied (its value is its field's): drawn back as it was turned.
        if annotation.type == "Widget", let page = annotation.page, page.rotation % 360 != 0 {
            return picture(of: annotation.bounds) { context in
                context.concatenate(page.transform(for: .mediaBox).inverted())
                annotation.draw(with: .mediaBox, in: context)
            }
        }
        return picture(of: annotation.bounds) { context in
            if let standIn = annotation as? StoreAnnotation {
                standIn.drawAsPDFKit(in: context)
            } else {
                annotation.draw(with: .mediaBox, in: context)
            }
        }
    }

    /// What `draw` draws (in page coordinates) inside `bounds`, as a one-page PDF the size
    /// of `bounds`: an appearance for `Appearance.importing`.
    public static func picture(of bounds: CGRect, draw: (CGContext) -> Void) -> Data? {
        var box = bounds.standardized
        guard box.width > 0, box.height > 0 else { return nil }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// PDFKit's own drawing of its properties, not the file's appearance.
    func drawAsPDFKit(in context: CGContext) {
        super.draw(with: .mediaBox, in: context)
    }

    /// An annotation colour (12.5.2: gray, RGB or CMYK components).
    static func color(_ c: [Double]?) -> KitColor? {
        guard let c else { return nil }
        switch c.count {
        case 1: return KitColor(red: c[0], green: c[0], blue: c[0], alpha: 1)
        case 3: return KitColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
        case 4: return KitColor(red: (1 - c[0]) * (1 - c[3]), green: (1 - c[1]) * (1 - c[3]), blue: (1 - c[2]) * (1 - c[3]), alpha: 1)
        default: return nil
        }
    }

    /// Draws a stand-in on screen in place of its drawing from the file, when it returns
    /// true: an app's own look for a type (Postilla's post-it notes), or nothing for one
    /// being edited in place. Called on PDFKit's drawing threads.
    public static var screenDrawing: ((StoreAnnotation, PDFDisplayBox, CGContext) -> Bool)?

    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        if let hook = Self.screenDrawing, hook(self, box, context) { return }
        lock.lock()
        let drawing = self.drawing, live = drawnFromProperties
        lock.unlock()
        if live { return super.draw(with: box, in: context) }
        // Its bounds, which follow a drag before the drag is made a change.
        let rect = bounds.standardized
        guard let drawing, let page = drawing.page, rect.width > 0, rect.height > 0 else { return }
        let form = page.getBoxRect(.mediaBox)
        context.saveGState()
        // PDFKit gives a subclass's drawing the page's space as it is, not turned and
        // cropped as the page is shown (it does that for its own annotations).
        self.page?.transform(context, for: box)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / form.width, y: rect.height / form.height)
        context.translateBy(x: -form.minX, y: -form.minY)
        context.drawPDFPage(page)
        context.restoreGState()
    }
}
