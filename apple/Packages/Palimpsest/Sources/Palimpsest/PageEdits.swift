// SPDX-License-Identifier: GPL-3.0-or-later
//
// Rotating, removing, reordering and importing pages (ISO 32000-2, 7.7.3).

import Foundation

/// What `importPages` did.
public struct PageImport {
    /// The new pages, in the order they were imported.
    public let pageIDs: [ObjectID]
    /// Links on the new pages whose destination was a page not imported: their /Dest or
    /// /A was removed.
    public let droppedLinks: [ObjectID]
    /// Fields renamed because the document already had a field of that name: new full
    /// name by old one.
    public let renamedFields: [String: String]
}

extension Document {
    /// Sets /Rotate on the page itself (a multiple of 90, normalized to 0–270).
    public func setRotation(_ degrees: Int, ofPage index: Int) throws {
        let page = try page(at: index)
        var d = try page.dictionary
        let normalized = ((degrees % 360) + 360) % 360 / 90 * 90
        d["Rotate"] = .integer(normalized)
        set(page.id, to: .dictionary(d))
    }

    /// Removes the pages at `indexes`. Their objects and annotations are freed, and their
    /// widgets are taken out of the form's field tree (fields left with no widgets go too).
    public func removePages(at indexes: IndexSet) throws {
        let ids = try pageIDs
        guard indexes.allSatisfy({ ids.indices.contains($0) }) else {
            throw PalimpsestError.noSuchPage(indexes.first { !ids.indices.contains($0) } ?? -1)
        }
        let removed = indexes.map { ids[$0] }
        let kept = ids.enumerated().filter { !indexes.contains($0.offset) }.map(\.element)
        // (A file may list one annotation on several pages.)
        let shared = Set(kept.flatMap { (try? Page(document: self, id: $0).annotationIDs) ?? [] }.map(\.number))
        try rebuildPageTree(kept)
        for pageID in removed {
            let page = Page(document: self, id: pageID)
            for annotation in (try? page.annotationIDs) ?? [] where !shared.contains(annotation.number) {
                if object(annotation).dictionaryValue?.name("Subtype") == "Widget" {
                    try detachFromFieldTree(annotation)
                }
                free(annotation)
            }
            if case .reference(let annots)? = object(pageID).dictionaryValue?["Annots"] { free(annots) }
            free(pageID)
        }
    }

    /// Moves the pages at `indexes` (keeping their order) so that they start at
    /// `destination`, an index among the pages that aren't moved.
    public func movePages(at indexes: IndexSet, to destination: Int) throws {
        let ids = try pageIDs
        let moved = indexes.filter { ids.indices.contains($0) }.map { ids[$0] }
        var rest = ids.enumerated().filter { !indexes.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moved, at: min(max(0, destination), rest.count))
        try rebuildPageTree(rest)
    }

    /// Puts the pages in a new order: `order[i]` is the current index of the page that
    /// becomes page i. It must hold every index once.
    public func setPageOrder(_ order: [Int]) throws {
        let ids = try pageIDs
        guard order.sorted() == Array(ids.indices) else { throw PalimpsestError.refused("not an order of the pages") }
        try rebuildPageTree(order.map { ids[$0] })
    }

    /// Copies pages of `source` (with their annotations, and the form fields of their
    /// widgets) into this document, starting at `destination`.
    ///
    /// Inherited attributes become the copies' own. Links to pages of `source` that are
    /// copied too go to the copies; other links lose their destination. Fields whose full
    /// name the document already has are renamed (a suffix on their partial name).
    @discardableResult
    public func importPages(_ indexes: [Int], of source: Document, at destination: Int) throws -> PageImport {
        try importPages(indexes, of: source, at: destination, linkingTo: [:])
    }

    /// As above; `copied`: pages of `source` copied before, by object number, for links to
    /// them to go to.
    public func importPages(_ indexes: [Int], of source: Document, at destination: Int,
                            linkingTo copied: [Int: ObjectID]) throws -> PageImport {
        if source.isEncrypted { throw PalimpsestError.encrypted }
        let sourcePages = try source.pageIDs
        guard indexes.allSatisfy({ sourcePages.indices.contains($0) }) else {
            throw PalimpsestError.noSuchPage(indexes.first { !sourcePages.indices.contains($0) } ?? -1)
        }
        if Set(indexes).count < indexes.count {
            return try importRepeatedPages(indexes, of: source, at: destination, linkingTo: copied)
        }
        let chosen = indexes.map { sourcePages[$0] }
        let root = try pageTreeRoot
        let importer = ObjectImporter(source: source, target: self)
        // Nothing outside the chosen pages comes along: not the other pages, not the page
        // tree, not widgets on other pages (reached through their fields).
        let chosenNumbers = Set(chosen.map(\.number))
        for page in sourcePages where !chosenNumbers.contains(page.number) {
            importer.excluded.insert(page.number)
            for annotation in (try? Page(document: source, id: page).annotationIDs) ?? [] {
                importer.excluded.insert(annotation.number)
            }
        }
        importer.excluded.formUnion(source.pageTreeNodes())
        if let catalogID = source.catalogID { importer.excluded.insert(catalogID.number) }

        for (number, copy) in copied where !chosenNumbers.contains(number) { importer.map(number, to: copy) }
        var copies: [ObjectID] = []
        for page in chosen {
            let copy = add(.null)
            importer.map(page.number, to: copy)
            copies.append(copy)
        }
        for (page, copy) in zip(chosen, copies) {
            let sourcePage = Page(document: source, id: page)
            var d = try sourcePage.dictionary
            for key in inheritableKeys where d[key] == nil {
                if let value = try sourcePage.inherited(key) { d[key] = value }
            }
            for key: PDFName in ["Parent", "StructParents", "B"] { d[key] = nil }
            guard var copied = importer.importValue(.dictionary(d)).dictionaryValue else { continue }
            copied["Parent"] = .reference(root)
            set(copy, to: .dictionary(copied))
        }
        importer.finish()
        try importer.requireComplete()
        adoptLayers(from: importer)

        // Annotations: drop tagged-structure links, fix links, gather fields.
        var droppedLinks: [ObjectID] = []
        var fieldRoots: [ObjectID] = []
        for copy in copies {
            for annotationID in try Page(document: self, id: copy).annotationIDs {
                guard var a = object(annotationID).dictionaryValue else { continue }
                var changedAnnotation = a["StructParent"] != nil || a.reference("P") != copy
                a["StructParent"] = nil
                a["P"] = .reference(copy)
                if a.name("Subtype") == "Link" {
                    let (fixed, dropped) = fixLink(a, source: source, importer: importer)
                    if dropped { droppedLinks.append(annotationID) }
                    if fixed != a { a = fixed; changedAnnotation = true }
                }
                if a.name("Subtype") == "Widget" {
                    var top = annotationID
                    var seen = Set<Int>()
                    while let parent = object(top).dictionaryValue?.reference("Parent"), !seen.contains(parent.number),
                          object(parent).dictionaryValue != nil {
                        seen.insert(parent.number)
                        top = parent
                    }
                    if !fieldRoots.contains(top) { fieldRoots.append(top) }
                }
                if changedAnnotation { set(annotationID, to: .dictionary(a)) }
            }
        }

        var renamed: [String: String] = [:]
        if !fieldRoots.isEmpty {
            renamed = try addFields(fieldRoots, from: source, importer: importer)
        }

        var order = try pageIDs
        order.insert(contentsOf: copies, at: min(max(0, destination), order.count))
        try rebuildPageTree(order)
        return PageImport(pageIDs: copies, droppedLinks: droppedLinks, renamedFields: renamed)
    }

    /// `importPages` when a page is asked for more than once: each time is an import of its
    /// own, so that the copies share no annotation or field. Links go to the page copied in
    /// the same round, or else to its first copy.
    private func importRepeatedPages(_ indexes: [Int], of source: Document, at destination: Int,
                                     linkingTo copied: [Int: ObjectID]) throws -> PageImport {
        var rounds: [[(position: Int, index: Int)]] = []
        var times: [Int: Int] = [:]
        for (position, index) in indexes.enumerated() {
            let round = times[index, default: 0]
            times[index] = round + 1
            if round == rounds.count { rounds.append([]) }
            rounds[round].append((position, index))
        }
        let before = try pageIDs, sourcePages = try source.pageIDs
        var copies: [Int: ObjectID] = [:]
        var first = copied
        var dropped: [ObjectID] = [], renamed: [String: String] = [:]
        for round in rounds {
            let result = try importPages(round.map(\.index), of: source, at: try pageCount, linkingTo: first)
            for (item, id) in zip(round, result.pageIDs) {
                copies[item.position] = id
                if first[sourcePages[item.index].number] == nil { first[sourcePages[item.index].number] = id }
            }
            dropped += result.droppedLinks
            renamed.merge(result.renamedFields) { $1 }
        }
        let inOrder = indexes.indices.compactMap { copies[$0] }
        var order = before
        order.insert(contentsOf: inOrder, at: min(max(0, destination), order.count))
        try rebuildPageTree(order)
        return PageImport(pageIDs: inOrder, droppedLinks: dropped, renamedFields: renamed)
    }

    /// Lists the layers (optional content groups, 8.11) that came with imported objects in
    /// /OCProperties, each on or off as in their source: a layer not listed is drawn, and
    /// would show what the source hides.
    func adoptLayers(from importer: ObjectImporter) {
        let source = importer.source
        guard let sourceCatalog = source.catalogID.flatMap({ source.object($0).dictionaryValue }),
              let theirs = source.value("OCProperties", in: sourceCatalog)?.dictionaryValue,
              let catalogID, var catalog = object(catalogID).dictionaryValue else { return }
        func references(_ key: PDFName, in d: PDFDictionary) -> [ObjectID] {
            source.value(key, in: d)?.arrayValue?.compactMap(\.referenceValue) ?? []
        }
        var ours = value("OCProperties", in: catalog)?.dictionaryValue ?? ["OCGs": .array([])]
        var groups = value("OCGs", in: ours)?.arrayValue ?? []
        let known = Set(groups.compactMap { $0.referenceValue?.number })
        let brought = references("OCGs", in: theirs).filter { importer.copies[$0.number].map { !known.contains($0.number) } ?? false }
        guard !brought.isEmpty else { return }
        let numbers = Set(brought.map(\.number))
        groups += brought.map { .reference(importer.copies[$0.number]!) }
        ours["OCGs"] = .array(groups)

        /// `value` with only the layers brought here, under their new numbers; nil if it
        /// has none.
        func translated(_ value: PDFObject, depth: Int = 0) -> PDFObject? {
            if case .reference(let id) = value, numbers.contains(id.number) { return .reference(importer.copies[id.number]!) }
            guard depth < 16 else { return nil }
            switch source.resolve(value) {
            case .array(let items):
                let kept = items.compactMap { translated($0, depth: depth + 1) }
                // (A label alone, 8.11.4.3, names nothing.)
                return kept.contains { $0.stringValue == nil } ? .array(kept) : nil
            case .string(let label): return .string(label)
            default: return nil
            }
        }
        let theirSettings = source.value("D", in: theirs)?.dictionaryValue ?? [:]
        var settings = value("D", in: ours)?.dictionaryValue ?? [:]
        let on = Set(references("ON", in: theirSettings).map(\.number)), off = Set(references("OFF", in: theirSettings).map(\.number))
        let startsOff = source.value("BaseState", in: theirSettings)?.nameValue == "OFF"
        func append(_ items: [PDFObject], to key: PDFName) {
            guard !items.isEmpty else { return }
            settings[key] = .array((value(key, in: settings)?.arrayValue ?? []) + items)
        }
        for group in brought {
            let isOff = off.contains(group.number) || (startsOff && !on.contains(group.number))
            append([.reference(importer.copies[group.number]!)], to: isOff ? "OFF" : "ON")
        }
        for key: PDFName in ["Order", "RBGroups", "Locked"] {
            if case .array(let items)? = theirSettings[key].flatMap({ translated($0) }) { append(items, to: key) }
        }
        // Layers that follow zooming, printing or exporting (8.11.4.4).
        for item in source.value("AS", in: theirSettings)?.arrayValue ?? [] {
            guard var usage = source.resolve(item).dictionaryValue, let layers = usage["OCGs"].flatMap({ translated($0) }) else { continue }
            usage["OCGs"] = layers
            for key in usage.keys where key != "OCGs" { usage[key] = source.value(key, in: usage) }
            append([.dictionary(usage)], to: "AS")
        }
        ours["D"] = .dictionary(settings)
        if case .reference(let id)? = catalog["OCProperties"], object(id).dictionaryValue != nil {
            set(id, to: .dictionary(ours))
        } else {
            catalog["OCProperties"] = .dictionary(ours)
            set(catalogID, to: .dictionary(catalog))
        }
    }

    /// Outline items whose destination isn't one of the document's pages (after pages
    /// were removed, for example).
    public func danglingDestinations() throws -> [ObjectID] {
        let pages = Set(try pageIDs.map(\.number))
        guard let outlines = try value("Outlines", in: catalog)?.dictionaryValue else { return [] }
        var dangling: [ObjectID] = []
        var seen = Set<Int>()
        func walk(_ first: ObjectID?) {
            var item = first
            while let id = item, !seen.contains(id.number), let d = object(id).dictionaryValue {
                seen.insert(id.number)
                var destination = d["Dest"].map(resolve)
                if destination == nil, let action = value("A", in: d)?.dictionaryValue, action.name("S") == "GoTo" {
                    destination = action["D"].map(resolve)
                }
                if let destination {
                    let explicit = explicitDestination(destination, in: self)
                    if let target = explicit?.first?.referenceValue, !pages.contains(target.number) {
                        dangling.append(id)
                    } else if explicit == nil || explicit?.first?.isNull == true {
                        dangling.append(id)
                    }
                }
                walk(d.reference("First"))
                item = d.reference("Next")
            }
        }
        walk(outlines.reference("First"))
        return dangling
    }

    // MARK: Helpers

    /// The page tree's inner nodes (not the root, not pages).
    func pageTreeNodes() -> Set<Int> {
        guard let root = try? pageTreeRoot else { return [] }
        var nodes = Set<Int>()
        var seen = Set<Int>()
        func walk(_ id: ObjectID, depth: Int) {
            guard depth < 64, !seen.contains(id.number), let d = object(id).dictionaryValue,
                  let kids = value("Kids", in: d)?.arrayValue, d.name("Type") != "Page" else { return }
            seen.insert(id.number)
            nodes.insert(id.number)
            for kid in kids { if let k = kid.referenceValue { walk(k, depth: depth + 1) } }
        }
        walk(root, depth: 0)
        return nodes
    }

    /// Makes the page tree one root node listing `order`. Pages that inherited an
    /// attribute from an inner node get it as their own first; inner nodes are freed.
    /// Pages put in another order, added or taken out drop the document's numbering
    /// (/PageLabels, a table by place): they are numbered by place.
    func rebuildPageTree(_ order: [ObjectID]) throws {
        try requireWholePageTree()
        if try order != pageIDs { try dropPageLabels() }
        let root = try pageTreeRoot
        var inner = pageTreeNodes()
        inner.remove(root.number)
        for pageID in order {
            guard var d = object(pageID).dictionaryValue else { continue }
            guard d.reference("Parent")?.number != root.number else { continue }
            // Attributes inherited from nodes below the root (the root stays the parent).
            var node = d.reference("Parent")
            var seen = Set<Int>()
            while let n = node, n.number != root.number, !seen.contains(n.number), let nd = object(n).dictionaryValue {
                seen.insert(n.number)
                for key in inheritableKeys where d[key] == nil {
                    if let v = nd[key] { d[key] = v }
                }
                node = nd.reference("Parent")
            }
            d["Parent"] = .reference(root)
            set(pageID, to: .dictionary(d))
        }
        guard var rootDictionary = object(root).dictionaryValue else { throw PalimpsestError.malformed("no page tree") }
        if case .reference(let kidsArray)? = rootDictionary["Kids"] { free(kidsArray) }
        rootDictionary["Kids"] = .array(order.map { .reference($0) })
        rootDictionary["Count"] = .integer(order.count)
        rootDictionary["Parent"] = nil
        set(root, to: .dictionary(rootDictionary))
        for number in inner { free(reference(to: number)) }
        cachedPageIDs = nil
    }

    /// Takes a widget (or field) out of its parent's /Kids, or out of /AcroForm /Fields,
    /// and parents left empty along with it.
    func detachFromFieldTree(_ id: ObjectID) throws {
        let d = object(id).dictionaryValue
        if let parent = d?.reference("Parent"), var p = object(parent).dictionaryValue {
            let kids = (value("Kids", in: p)?.arrayValue ?? []).filter { $0.referenceValue?.number != id.number }
            if kids.isEmpty {
                try detachFromFieldTree(parent)
                free(parent)
            } else {
                if case .reference(let kidsID)? = p["Kids"] { set(kidsID, to: .array(kids)) } else {
                    p["Kids"] = .array(kids)
                    set(parent, to: .dictionary(p))
                }
            }
        } else {
            try updateFields { $0.filter { $0.referenceValue?.number != id.number } }
        }
    }

    /// Changes /AcroForm /Fields where it is (creating /AcroForm if needed).
    func updateFields(_ change: ([PDFObject]) -> [PDFObject]) throws {
        try updateAcroForm { form in
            let fields = change(value("Fields", in: form)?.arrayValue ?? [])
            if case .reference(let fieldsID)? = form["Fields"] { set(fieldsID, to: .array(fields)) } else {
                form["Fields"] = .array(fields)
            }
        }
    }

    /// Changes the /AcroForm dictionary where it is: an object of its own, or in the
    /// catalog (created there if the document has none).
    func updateAcroForm(_ change: (inout PDFDictionary) throws -> Void) throws {
        guard let catalogID else { throw PalimpsestError.malformed("no catalog") }
        var catalog = try catalog
        if case .reference(let formID)? = catalog["AcroForm"], var form = object(formID).dictionaryValue {
            try change(&form)
            set(formID, to: .dictionary(form))
        } else {
            var form = catalog["AcroForm"]?.dictionaryValue ?? ["Fields": .array([])]
            try change(&form)
            catalog["AcroForm"] = .dictionary(form)
            set(catalogID, to: .dictionary(catalog))
        }
    }

    /// Adds copied top-level fields to /AcroForm /Fields, renaming those whose name is
    /// taken, and merges /DR fonts the document lacks.
    func addFields(_ roots: [ObjectID], from source: Document, importer: ObjectImporter) throws -> [String: String] {
        let existing = (acroForm.map { form in
            (value("Fields", in: form.dictionary)?.arrayValue ?? []).compactMap { resolve($0).dictionaryValue?["T"]?.textValue }
        } ?? [])
        var taken = Set(existing)
        var renamed: [String: String] = [:]
        for root in roots {
            guard var d = object(root).dictionaryValue else { continue }
            if let name = d["T"]?.textValue {
                if taken.contains(name) {
                    var n = 2
                    while taken.contains("\(name)_\(n)") { n += 1 }
                    d["T"] = .text("\(name)_\(n)")
                    renamed[name] = "\(name)_\(n)"
                    set(root, to: .dictionary(d))
                }
                taken.insert(d["T"]?.textValue ?? name)
            }
        }
        let sourceForm = source.acroForm?.dictionary
        let sourceFonts = sourceForm.flatMap { source.value("DR", in: $0)?.dictionaryValue }
            .flatMap { source.value("Font", in: $0)?.dictionaryValue }
        try updateAcroForm { form in
            var fields = value("Fields", in: form)?.arrayValue ?? []
            for root in roots where !fields.contains(where: { $0.referenceValue?.number == root.number }) {
                fields.append(.reference(root))
            }
            if case .reference(let fieldsID)? = form["Fields"] { set(fieldsID, to: .array(fields)) } else {
                form["Fields"] = .array(fields)
            }
            if form["DA"] == nil, let da = sourceForm?["DA"] { form["DA"] = source.resolve(da) }
            if let sourceFonts {
                var dr = value("DR", in: form)?.dictionaryValue ?? [:]
                var fonts = value("Font", in: dr)?.dictionaryValue ?? [:]
                var added = false
                for (name, font) in sourceFonts where fonts[name] == nil {
                    fonts[name] = importer.importAll(font)
                    added = true
                }
                if added {
                    dr["Font"] = .dictionary(fonts)
                    if case .reference(let drID)? = form["DR"] { set(drID, to: .dictionary(dr)) } else {
                        form["DR"] = .dictionary(dr)
                    }
                }
            }
        }
        return renamed
    }

    /// A copied link with its destination made explicit, or dropped if it was a page not
    /// copied. Returns the link and whether its destination was dropped.
    private func fixLink(_ link: PDFDictionary, source: Document, importer: ObjectImporter) -> (PDFDictionary, Bool) {
        var a = link
        func fix(_ destination: PDFObject?) -> PDFObject? {
            guard let destination else { return nil }
            // A named destination of the source, copied as an explicit one.
            if destination.arrayValue == nil, destination.dictionaryValue == nil {
                guard let sourceKey = originalDestinationKey(destination),
                      let explicit = explicitDestination(sourceKey, in: source) else { return .null }
                return importer.importAll(.array(explicit))
            }
            if let d = destination.dictionaryValue, let inner = d["D"] { return fix(resolve(inner)) }
            return destination
        }
        var dropped = false
        if let dest = a["Dest"] {
            let fixed = fix(resolve(dest))
            if fixed?.arrayValue?.first?.isNull ?? true { a["Dest"] = nil; dropped = true } else { a["Dest"] = fixed }
        }
        if var action = value("A", in: a)?.dictionaryValue, action.name("S") == "GoTo", let d = action["D"] {
            let fixed = fix(resolve(d))
            if fixed?.arrayValue?.first?.isNull ?? true { a["A"] = nil; dropped = true } else {
                action["D"] = fixed
                a["A"] = .dictionary(action)
            }
        }
        return (a, dropped)
    }

    private func originalDestinationKey(_ destination: PDFObject) -> PDFObject? {
        switch destination {
        case .name, .string: return destination
        default: return nil
        }
    }
}

/// An explicit destination (12.3.2.2) for `destination`: an array as it is, or a named
/// one looked up in the catalog's /Dests or /Names /Dests.
func explicitDestination(_ destination: PDFObject, in document: ObjectSource) -> [PDFObject]? {
    let destination = document.resolve(destination)
    if let array = destination.arrayValue { return array }
    if let d = destination.dictionaryValue, let inner = d["D"] { return explicitDestination(inner, in: document) }
    guard let catalogID = document.catalogID, let catalog = document.object(catalogID).dictionaryValue else { return nil }
    var found: PDFObject?
    switch destination {
    case .name(let name):
        found = document.value("Dests", in: catalog)?.dictionaryValue?[name]
    case .string(let key):
        if let names = document.value("Names", in: catalog)?.dictionaryValue,
           let tree = document.value("Dests", in: names)?.dictionaryValue {
            found = nameTreeLookup(key, in: tree, document: document, depth: 0)
        }
        if found == nil {
            found = document.value("Dests", in: catalog)?.dictionaryValue?[PDFName(bytes: key.bytes)]
        }
    default: break
    }
    guard let found else { return nil }
    let resolved = document.resolve(found)
    if let array = resolved.arrayValue { return array }
    if let d = resolved.dictionaryValue, let inner = d["D"] { return document.resolve(inner).arrayValue }
    return nil
}

/// A name tree's value for `key` (7.9.6).
func nameTreeLookup(_ key: PDFString, in node: PDFDictionary, document: ObjectSource, depth: Int) -> PDFObject? {
    guard depth < 32 else { return nil }
    if let names = document.value("Names", in: node)?.arrayValue {
        var i = 0
        while i + 1 < names.count {
            if document.resolve(names[i]).stringValue?.bytes == key.bytes { return names[i + 1] }
            i += 2
        }
    }
    for kid in document.value("Kids", in: node)?.arrayValue ?? [] {
        guard let k = document.resolve(kid).dictionaryValue else { continue }
        if let limits = document.value("Limits", in: k)?.arrayValue, limits.count == 2,
           let low = document.resolve(limits[0]).stringValue?.bytes, let high = document.resolve(limits[1]).stringValue?.bytes,
           key.bytes.lexicographicallyPrecedes(low) || high.lexicographicallyPrecedes(key.bytes) {
            continue
        }
        if let v = nameTreeLookup(key, in: k, document: document, depth: depth + 1) { return v }
    }
    return nil
}
