// SPDX-License-Identifier: GPL-3.0-or-later
//
// Taking an editor's changes from a copy of the document that another library wrote
// (PDFKit, for Postilla), as an incremental update of the original (ISO 32000-2, 7.5.6).
//
// The copy is trusted only for what the editor changed: the caller says which of its
// pages and annotations are the original's, and which of those changed. Everything else
// in the original (unchanged annotations, form fields' drawings for each state, the
// document's structure, outlines, metadata) is kept as it is.

import Foundation

/// How one page of an edited copy relates to the original document.
public struct PageCorrespondence: Equatable {
    /// The original's page this is; nil for a page that is new in the copy.
    public var page: ObjectID?
    /// One entry per annotation reference in the copy's page /Annots, in order.
    public var annotations: [AnnotationCorrespondence]

    public init(page: ObjectID?, annotations: [AnnotationCorrespondence]) {
        self.page = page
        self.annotations = annotations
    }
}

/// How one annotation of an edited copy relates to the original document.
public enum AnnotationCorrespondence: Equatable {
    /// The original's annotation, not changed: the original's object is kept.
    case unchanged(ObjectID)
    /// The original's annotation, changed: its object takes the copy's contents.
    case changed(ObjectID)
    /// An annotation the original doesn't have.
    case new
    /// An annotation of the copy that isn't taken (a popup the copy's writer made up for a
    /// note that has none, say).
    case omitted
}

extension Document {
    /// Makes this document show what `copy` shows, changing only what `pages` says changed.
    ///
    /// - Pages: the original's pages listed in `pages` are kept (with the copy's rotation),
    ///   in the copy's order; the others are removed; new ones are copied in.
    /// - Annotations on kept pages: unchanged ones keep their object, changed ones take the
    ///   copy's dictionary in the same object (keys the copy lacks that it can't have
    ///   changed, like /StructParent and /OC, are kept), new ones are copied in, and those
    ///   the copy doesn't list are removed, but for popups whose note stays.
    /// - Form fields: a changed widget keeps its own drawings when they have one for its
    ///   new state (/AS); otherwise it takes the copy's. Its field takes the copy's value.
    ///
    /// Refuses (throwing, with nothing worth saving left) when `pages` doesn't describe
    /// `copy`, when a widget would be removed, or when a new page shares a form field
    /// with a kept one.
    public func adoptEdits(from copy: Document, pages plan: [PageCorrespondence]) throws {
        if isEncrypted || copy.isEncrypted { throw PalimpsestError.encrypted }
        let copyPages = try copy.pageIDs
        guard copyPages.count == plan.count else {
            throw PalimpsestError.refused("the copy has \(copyPages.count) pages, the plan \(plan.count)")
        }
        let originalPages = try pageIDs
        let original = Set(originalPages.map(\.number))
        var copyAnnotations: [[ObjectID]] = []
        var keptPages = Set<Int>()
        for (index, entry) in plan.enumerated() {
            let ids = try Page(document: copy, id: copyPages[index]).annotationIDs
            guard ids.count == entry.annotations.count else {
                throw PalimpsestError.refused("page \(index + 1) of the copy has \(ids.count) annotations, the plan \(entry.annotations.count)")
            }
            if let page = entry.page {
                guard original.contains(page.number) || isTakenOutPage(page), keptPages.insert(page.number).inserted else {
                    throw PalimpsestError.refused("page \(page) isn't a page of the document, or is listed twice")
                }
            } else if entry.annotations.contains(where: { $0 != .new && $0 != .omitted }) {
                throw PalimpsestError.refused("a new page can only have new annotations")
            }
            copyAnnotations.append(ids)
        }

        let importer = ObjectImporter(source: copy, target: self)
        importer.excluded.formUnion(copy.pageTreeNodes())
        if let catalogID = copy.catalogID { importer.excluded.insert(catalogID.number) }
        var newPages: [Int: ObjectID] = [:]
        var mappedAnnotations = Set<Int>()
        for (index, entry) in plan.enumerated() {
            if let page = entry.page {
                importer.map(copyPages[index].number, to: page)
            } else {
                let id = add(.null)
                importer.map(copyPages[index].number, to: id)
                newPages[index] = id
            }
            for (annotation, correspondence) in zip(copyAnnotations[index], entry.annotations) {
                switch correspondence {
                case .unchanged(let id), .changed(let id):
                    importer.map(annotation.number, to: id)
                    mappedAnnotations.insert(annotation.number)
                case .new, .omitted:
                    break
                }
            }
        }
        try checkNewPagesKeepTheirOwnFields(newPages.keys.map { copyAnnotations[$0] }, in: copy,
                                            mapped: mappedAnnotations)
        // What earlier saves added for annotations' drawings (PDFKit gives each drawing
        // its own copy of a colour profile, say) is used again rather than copied anew.
        importer.reuse(appearanceResources(of: plan.compactMap(\.page)))

        // Kept pages: rotation and annotations.
        var removedAnnotations: [ObjectID] = []
        var newAnnotations: [(annotation: ObjectID, page: ObjectID)] = []
        var keptAnnotations = Set<Int>()
        for (index, entry) in plan.enumerated() {
            guard let pageID = entry.page else { continue }
            let page = Page(document: self, id: pageID)
            let copyPage = Page(document: copy, id: copyPages[index])
            if try copyPage.rotation != page.rotation {
                var d = try page.dictionary
                d["Rotate"] = .integer(try copyPage.rotation)
                set(pageID, to: .dictionary(d))
            }
            var list: [ObjectID] = []
            for (copyAnnotation, correspondence) in zip(copyAnnotations[index], entry.annotations) {
                switch correspondence {
                case .unchanged(let id):
                    list.append(id)
                case .changed(let id):
                    try adoptAnnotation(copyAnnotation, of: copy, into: id, importer: importer)
                    list.append(id)
                case .new:
                    guard let id = importer.copy(of: copyAnnotation) else {
                        throw PalimpsestError.badObject(copyAnnotation, "not an annotation of the copy")
                    }
                    list.append(id)
                    newAnnotations.append((id, pageID))
                case .omitted:
                    break
                }
            }
            let current = try page.annotationIDs
            // A popup stays with its note, listed or not.
            for id in current where !list.contains(where: { $0.number == id.number }) {
                guard let d = object(id).dictionaryValue, d.name("Subtype") == "Popup",
                      let parent = d.reference("Parent"), list.contains(where: { $0.number == parent.number }) else { continue }
                list.append(id)
            }
            keptAnnotations.formUnion(list.map(\.number))
            for id in current where !list.contains(where: { $0.number == id.number }) {
                if object(id).dictionaryValue?.name("Subtype") == "Widget" {
                    throw PalimpsestError.refused("form fields can't be removed")
                }
                removedAnnotations.append(id)
            }
            if current != list { try page.setAnnotationIDs(list) }
        }

        // New pages, with inherited attributes made their own.
        let root = try pageTreeRoot
        for (index, id) in newPages {
            let copyPage = Page(document: copy, id: copyPages[index])
            var d = try copyPage.dictionary
            for key in inheritableKeys where d[key] == nil {
                if let value = try copyPage.inherited(key) { d[key] = value }
            }
            for key: PDFName in ["Parent", "StructParents", "B"] { d[key] = nil }
            let omitted = zip(copyAnnotations[index], plan[index].annotations).filter { $0.1 == .omitted }.map(\.0.number)
            if !omitted.isEmpty {
                d["Annots"] = .array(copyAnnotations[index].filter { !omitted.contains($0.number) }.map { .reference($0) })
            }
            guard var copied = importer.importValue(.dictionary(d)).dictionaryValue else { continue }
            copied["Parent"] = .reference(root)
            set(id, to: .dictionary(copied))
        }
        importer.finish()
        try importer.requireComplete()
        if !newPages.isEmpty { adoptLayers(from: importer) }
        for id in newPages.values {
            for annotation in try Page(document: self, id: id).annotationIDs { newAnnotations.append((annotation, id)) }
        }
        completeNewAnnotations(newAnnotations)

        // The new pages' widgets join the form.
        var fieldRoots: [ObjectID] = []
        for id in newPages.values.sorted() {
            for annotationID in try Page(document: self, id: id).annotationIDs {
                guard var a = object(annotationID).dictionaryValue else { continue }
                if a["StructParent"] != nil {
                    a["StructParent"] = nil
                    set(annotationID, to: .dictionary(a))
                }
                guard a.name("Subtype") == "Widget" else { continue }
                var top = annotationID
                var seen = Set<Int>()
                while let parent = object(top).dictionaryValue?.reference("Parent"), seen.insert(parent.number).inserted,
                      object(parent).dictionaryValue != nil {
                    top = parent
                }
                if !fieldRoots.contains(top) { fieldRoots.append(top) }
            }
        }
        if !fieldRoots.isEmpty { _ = try addFields(fieldRoots, from: copy, importer: importer) }

        // Page order, and pages taken out. A page taken out is left as it is, outside the
        // page tree (its attributes inherited from the tree made its own), with its
        // annotations: the file's earlier revisions have its bytes anyway, and an editor
        // that brings it back (undoing the deletion after a save) brings back the file's
        // own page, its links and drawings as they were. Its widgets leave the form.
        let order = plan.enumerated().map { $0.element.page ?? newPages[$0.offset]! }
        if order != originalPages {
            try takeOutPages(originalPages.filter { !keptPages.contains($0.number) }, leaving: order)
        }
        let gone = removedAnnotations.filter { !keptAnnotations.contains($0.number) }
        if !gone.isEmpty { unlinkReplies(keptAnnotations.sorted().map(reference(to:)), to: Set(gone.map(\.number))) }
        for id in gone { free(id) }
    }

    /// Takes the pages at `indexes` out of the document, leaving them in the file as they
    /// are, outside the page tree, where an undo finds them (even after a save) with
    /// nothing to write again; their widgets leave the form. (`removePages` frees them: for
    /// a file written anew.)
    public func takeOutPages(at indexes: IndexSet) throws {
        let ids = try pageIDs
        guard indexes.allSatisfy({ ids.indices.contains($0) }) else {
            throw PalimpsestError.noSuchPage(indexes.first { !ids.indices.contains($0) } ?? -1)
        }
        try takeOutPages(indexes.map { ids[$0] }, leaving: ids.enumerated().filter { !indexes.contains($0.offset) }.map(\.element))
    }

    private func takeOutPages(_ removed: [ObjectID], leaving order: [ObjectID]) throws {
        let root = try pageTreeRoot
        let shared = removed.isEmpty ? [] : Set(order.flatMap { (try? Page(document: self, id: $0).annotationIDs) ?? [] }.map(\.number))
        for pageID in removed {
            let page = Page(document: self, id: pageID)
            for annotation in (try? page.annotationIDs) ?? [] where !shared.contains(annotation.number) {
                if object(annotation).dictionaryValue?.name("Subtype") == "Widget" {
                    try detachFromFieldTree(annotation)
                }
            }
            if var d = object(pageID).dictionaryValue, d.reference("Parent")?.number != root.number {
                for key in inheritableKeys where d[key] == nil {
                    if let value = try page.inherited(key) { d[key] = value }
                }
                if d != object(pageID).dictionaryValue { set(pageID, to: .dictionary(d)) }
            }
        }
        try dropLinks(toUnsaved: removed, onPages: order)
        try rebuildPageTree(order)
    }

    /// Takes the destination from links to pages that were never in the file: a link would
    /// have the page, taken out, written with it all the same. (One that is in the file
    /// stays there, for its links as for an undo.)
    private func dropLinks(toUnsaved removed: [ObjectID], onPages order: [ObjectID]) throws {
        let unsaved = Set(removed.map(\.number).filter { file?.entry($0) == nil })
        guard !unsaved.isEmpty else { return }
        func isGone(_ destination: PDFObject?) -> Bool {
            destination.flatMap { resolve($0).arrayValue?.first?.referenceValue }.map { unsaved.contains($0.number) } ?? false
        }
        for page in order {
            for id in (try? Page(document: self, id: page).annotationIDs) ?? [] {
                guard var link = object(id).dictionaryValue, link.name("Subtype") == "Link" else { continue }
                let before = link
                if isGone(link["Dest"]) { link["Dest"] = nil }
                if let action = value("A", in: link)?.dictionaryValue, action.name("S") == "GoTo", isGone(action["D"]) { link["A"] = nil }
                if link != before { set(id, to: .dictionary(link)) }
            }
        }
    }

    /// Whether `id` is a page taken out of the page tree by an earlier save (see
    /// `adoptEdits`): a page dictionary the tree doesn't list.
    public func isTakenOutPage(_ id: ObjectID) -> Bool {
        guard exists(id), object(id).dictionaryValue?.name("Type") == "Page" else { return false }
        return (try? pageIDs.contains(id)) == false
    }

    /// Keys of an annotation that an editor writing through PDFKit drops without meaning
    /// to: kept when the copy's dictionary lacks them.
    static let keysKeptFromOriginal: [PDFName] = ["Type", "P", "NM", "CreationDate", "Subj", "StructParent", "OC", "AF",
                                                  "Lang", "IRT", "RT", "ExData", "BM"]

    /// Gives new annotations what other readers expect and an editor writing through
    /// PDFKit leaves out (12.5.2, 12.5.6.2): /Type, their page (/P), a unique name (/NM)
    /// and, for markup annotations, a creation date (their /M when they have one).
    private func completeNewAnnotations(_ annotations: [(annotation: ObjectID, page: ObjectID)]) {
        let now = PDFObject.string(PDFString(date: Date()))
        for (id, page) in annotations {
            guard var a = object(id).dictionaryValue else { continue }
            let subtype = a.name("Subtype")?.string ?? ""
            if a["Type"] == nil { a["Type"] = .name("Annot") }
            a["P"] = .reference(page)
            if !["Popup", "Widget"].contains(subtype), a["NM"] == nil {
                a["NM"] = .string(PDFString(text: UUID().uuidString.lowercased()))
            }
            if !["Popup", "Widget", "Link"].contains(subtype), a["CreationDate"] == nil {
                a["CreationDate"] = a["M"] ?? now
            }
            set(id, to: .dictionary(a))
        }
    }

    /// The objects the drawings of these pages' annotations use (their resources, and what
    /// those refer to), to be used again by later copies.
    private func appearanceResources(of pages: [ObjectID]) -> [ObjectID] {
        var found: [ObjectID] = []
        var seen = Set<Int>()
        func collect(_ value: PDFObject, depth: Int) {
            guard depth < 8, found.count < 5_000 else { return }
            switch value {
            case .reference(let id):
                guard seen.insert(id.number).inserted else { return }
                found.append(id)
                collect(object(id), depth: depth + 1)
            case .array(let items): items.forEach { collect($0, depth: depth + 1) }
            case .dictionary(let d): d.forEach { collect($0.value, depth: depth + 1) }
            case .stream(let s): collect(s.dictionary["Resources"] ?? .null, depth: depth + 1)
            default: break
            }
        }
        for page in pages {
            for id in (try? Page(document: self, id: page).annotationIDs) ?? [] {
                guard let ap = object(id).dictionaryValue?["AP"] else { continue }
                // /N, /R, /D: a drawing, or drawings by state; of each, its resources.
                for (_, entry) in resolve(ap).dictionaryValue ?? [:] {
                    let drawings: [PDFObject]
                    if case .dictionary(let states) = resolve(entry) { drawings = states.map(\.value) } else { drawings = [entry] }
                    for drawing in drawings {
                        if case .stream(let s) = resolve(drawing) { collect(s.dictionary["Resources"] ?? .null, depth: 0) }
                    }
                }
            }
        }
        return found
    }

    /// Gives annotation `id` the contents of the copy's annotation `source`.
    private func adoptAnnotation(_ source: ObjectID, of copy: Document, into id: ObjectID,
                                 importer: ObjectImporter) throws {
        guard let ours = object(id).dictionaryValue, let theirs = copy.object(source).dictionaryValue else {
            throw PalimpsestError.badObject(id, "not an annotation")
        }
        if ours.name("Subtype") == "Widget" {
            return try adoptWidget(theirs, of: copy, into: id, ours: ours, importer: importer)
        }
        guard var adopted = importer.importValue(.dictionary(theirs)).dictionaryValue else { return }
        for key in Self.keysKeptFromOriginal where adopted[key] == nil {
            if let value = ours[key] { adopted[key] = value }
        }
        // /Open is a boolean (Table 186); some writers put 1 or 0, which others read as
        // closed.
        if let open = adopted["Open"], open.boolValue == nil {
            adopted["Open"] = .bool((resolve(open).numberValue ?? 0) != 0)
        }
        // Rich text is kept only while the plain text it goes with is the same.
        if adopted["RC"] == nil, let rc = ours["RC"],
           resolve(ours["Contents"] ?? .null).textValue == copy.resolve(theirs["Contents"] ?? .null).textValue {
            adopted["RC"] = rc
        }
        // PDFKit leaves rich text it didn't make as it was when the plain text is changed;
        // a reader that shows /RC would show the old text (12.5.6.2).
        if let theirText = theirs["RC"], let ourText = ours["RC"],
           Self.richText(theirText, in: copy) == Self.richText(ourText, in: self),
           Self.plainText(theirs, in: copy) != Self.plainText(ours, in: self) {
            adopted["RC"] = nil
        }
        // (PDFKit moves the box alone.)
        if adopted["CL"] != nil, numbers("CL", in: adopted) == numbers("CL", in: ours) {
            adopted["CL"] = numbers("CL", in: adopted).map(PDFObject.numbers)
            Annotation.moveCallout(in: &adopted, from: rect("Rect", in: ours))
        }
        set(id, to: .dictionary(adopted))
    }

    /// Rich text (/RC: a string or a stream) as bytes.
    private static func richText(_ value: PDFObject, in source: ObjectSource) -> [UInt8]? {
        switch source.resolve(value) {
        case .stream(let s): return (try? source.decodedData(of: s)).map { Array($0) }
        case let v: return v.textValue.map { Array($0.utf8) }
        }
    }

    /// An annotation's /Contents, its line ends written one way.
    private static func plainText(_ d: PDFDictionary, in source: ObjectSource) -> String {
        (source.value("Contents", in: d)?.textValue ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// A filled-in widget: its state, its drawing when it has none for that state, and its
    /// field's value. The rest of the widget and its field stay the original's.
    private func adoptWidget(_ theirs: PDFDictionary, of copy: Document, into id: ObjectID, ours: PDFDictionary,
                             importer: ObjectImporter) throws {
        // A signature's value is the signature: never taken from a copy.
        if fieldValue("FT", of: ours)?.nameValue == "Sig" {
            throw PalimpsestError.refused("signature fields can't be changed")
        }
        var widget = ours
        widget["AS"] = theirs["AS"].map { copy.resolve($0) }.flatMap { $0.nameValue.map(PDFObject.name) }
        let states = stateDrawings(ours, in: self)
        let hasOwnDrawing = widget.name("AS").map { states?[$0] != nil } ?? false
        if !hasOwnDrawing, let ap = theirs["AP"] {
            // A button (drawings per state) must get a drawing for its new state, or a
            // reader shows nothing there: PDFKit names states it has no drawing for.
            if states != nil {
                guard let state = widget.name("AS"), stateDrawings(theirs, in: copy)?[state] != nil else {
                    throw PalimpsestError.refused("button state \(widget.name("AS")?.description ?? "none") has no drawing")
                }
            }
            widget["AP"] = importer.importValue(copy.resolve(ap))
        }

        // The value is the field's: the widget's own when they are merged (it has /T), else
        // its parent's; inherited. (PDFKit also writes /V in widgets that aren't fields.)
        func inheritedValue(from widget: PDFDictionary, in source: ObjectSource) -> PDFObject? {
            let isField = widget["T"] != nil || widget.reference("Parent") == nil
            var d: PDFDictionary? = isField ? widget : widget.reference("Parent").flatMap { source.object($0).dictionaryValue }
            var depth = 0
            while let current = d, depth < 32 {
                if let v = current["V"] { return source.resolve(v) }
                d = current.reference("Parent").flatMap { source.object($0).dictionaryValue }
                depth += 1
            }
            return nil
        }
        var newValue = inheritedValue(from: theirs, in: copy).map { importer.importValue($0) }
        if fieldValue("FT", of: ours)?.nameValue == "Ch", let value = newValue {
            newValue = exportValue(of: value, options: fieldValue("Opt", of: ours).map(resolve)?.arrayValue ?? [])
        }
        if newValue != inheritedValue(from: ours, in: self) {
            // What else describes the value goes with it (12.7.5): a rich-text value
            // (/RV) is the old text's, and a choice field's selected items (/I) are
            // worked out again from the new value.
            func setValue(in field: inout PDFDictionary) {
                field["V"] = newValue
                field["RV"] = nil
                if field["I"] != nil || fieldValue("FT", of: ours)?.nameValue == "Ch" {
                    let options = fieldValue("Opt", of: ours).map(resolve)?.arrayValue ?? []
                    field["I"] = Self.selectedIndices(of: newValue.map(resolve), options: options.map(resolve))
                }
            }
            if ours["T"] != nil || ours.reference("Parent") == nil {
                setValue(in: &widget)
            } else if let parent = ours.reference("Parent"), var field = object(parent).dictionaryValue {
                setValue(in: &field)
                set(parent, to: .dictionary(field))
            }
        }
        set(id, to: .dictionary(widget))
    }

    /// A field attribute of a widget, inherited from its field and that field's parents
    /// (12.7.4.1, Table 226).
    private func fieldValue(_ key: PDFName, of widget: PDFDictionary) -> PDFObject? {
        var d: PDFDictionary? = widget
        var depth = 0
        while let current = d, depth < 32 {
            if let v = current[key] { return v }
            d = current.reference("Parent").flatMap { object($0).dictionaryValue }
            depth += 1
        }
        return nil
    }

    /// A choice field's value as the standard has it, the options' export values (12.7.5.4),
    /// where it gives the texts they're shown as (PDFKit writes those).
    private func exportValue(of value: PDFObject, options: [PDFObject]) -> PDFObject {
        let pairs = options.compactMap { option -> (export: PDFObject, text: String)? in
            guard let pair = resolve(option).arrayValue, pair.count == 2, let text = resolve(pair[1]).textValue else { return nil }
            return (resolve(pair[0]), text)
        }
        func export(_ value: PDFObject) -> PDFObject {
            guard let text = value.textValue, !pairs.contains(where: { $0.export.textValue == text }) else { return value }
            return pairs.first { $0.text == text }?.export ?? value
        }
        if case .array(let items) = value { return .array(items.map { export(resolve($0)) }) }
        return export(value)
    }

    /// /I for a choice field with `value` (Table 233): the indices, in ascending order, of
    /// the options whose export value is the value or one of its values; nil when the value
    /// is none of them (a combo box's own text) or there is no value.
    static func selectedIndices(of value: PDFObject?, options: [PDFObject]) -> PDFObject? {
        let values: [String]
        switch value {
        case .array(let items)?: values = items.compactMap(\.textValue)
        case let v?: values = v.textValue.map { [$0] } ?? []
        case nil: values = []
        }
        guard !values.isEmpty else { return nil }
        // An option is a text, or an array of its export value and its text.
        let exports = options.map { option -> String? in
            if case .array(let pair) = option { return pair.first?.textValue }
            return option.textValue
        }
        let indices = exports.enumerated().filter { $0.element.map(values.contains) == true }.map(\.offset)
        guard indices.count == values.count else { return nil }
        return .array(indices.map { .integer($0) })
    }

    /// A widget's normal drawings by state (/AP /N as a dictionary, not a single stream).
    private func stateDrawings(_ widget: PDFDictionary, in source: ObjectSource) -> PDFDictionary? {
        guard let ap = source.value("AP", in: widget)?.dictionaryValue,
              case .dictionary(let states)? = source.value("N", in: ap) else { return nil }
        return states
    }

    /// Refuses new pages whose widgets belong to a field that also has widgets kept from
    /// the original (a page duplicated in the editor, say): copying that field would
    /// give the original's widgets a second parent.
    private func checkNewPagesKeepTheirOwnFields(_ annotationLists: [[ObjectID]], in copy: Document,
                                                 mapped: Set<Int>) throws {
        for id in annotationLists.joined() {
            guard let d = copy.object(id).dictionaryValue, d.name("Subtype") == "Widget" else { continue }
            var top = id
            var seen = Set<Int>()
            while let parent = copy.object(top).dictionaryValue?.reference("Parent"), seen.insert(parent.number).inserted {
                top = parent
            }
            var stack = [top]
            var visited = Set<Int>()
            while let node = stack.popLast(), visited.insert(node.number).inserted, visited.count < 10_000 {
                if mapped.contains(node.number) {
                    throw PalimpsestError.refused("a new page shares a form field with a page of the original")
                }
                for kid in copy.object(node).dictionaryValue.flatMap({ copy.value("Kids", in: $0)?.arrayValue }) ?? [] {
                    if let k = kid.referenceValue { stack.append(k) }
                }
            }
        }
    }
}
