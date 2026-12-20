// SPDX-License-Identifier: GPL-3.0-or-later
//
// Saving a PDFKit document as an incremental update of the file it was read from.

import Foundation
import OSLog
import Palimpsest
import PDFKit

/// Saves a PDFKit document opened from a file as an incremental update of that file
/// (ISO 32000-2, 7.5.6): the file's bytes stay as they were, and what changed is added at
/// its end. What the app didn't change (annotations, form fields' drawings, the file's
/// structure, signatures) is never written anew, so PDFKit's writer can't damage it.
///
/// What the app does:
/// - open the file with PDFKit and make a bridge from the same bytes (`init`);
/// - call `markEdited()` on every annotation it changes (and see `EditStamp` for undo);
/// - save with `save(_:)`, write the bytes it returns, and call `didSave(_:document:)`.
///
/// What the bridge does:
/// - Opening: each PDFKit page and annotation is matched to its object in the file (PDFKit
///   lists a page's annotations in /Annots order; each pair must agree on its subtype,
///   /Rect and /NM), and each annotation's edit version and fingerprint are kept.
/// - Saving: an annotation changed if the app marked it edited since (its `editVersion`
///   differs) or, as a safety net, if anything PDFKit holds of it differs (reported in
///   `unrecordedChanges`). PDFKit writes the document (`Options.writeCopy`); from that copy
///   Palimpsest takes only what changed (`Document.adoptEdits`): pages added, removed,
///   moved or rotated, changed annotations, new ones. The result is then read back
///   (`Options.prepareReadBack`) and must show what the document shows.
///
/// Anything Palimpsest refuses (an encrypted or damaged file, a file whose annotations
/// PDFKit doesn't list as the file has them, a button state with no drawing) or a
/// read-back that differs makes `save` return PDFKit's copy instead, saying why
/// (`Saved.whyWhole`): the app decides whether to write it.
public final class FileBridge {
    public static let log = Logger(subsystem: "Palimpsest", category: "FileBridge")

    /// What an app adds to saving.
    public struct Options {
        /// Writes PDFKit's copy of the document, the source of what changed and the file
        /// written when an update can't be (default: `dataRepresentation()`). It runs after
        /// what changed has been worked out, so it may adjust the document for writing.
        public var writeCopy: (PDFDocument) -> Data?
        /// Prepares a document read back from a save as the app prepares one it opens
        /// (default: nothing), so that it can be compared with the document on screen.
        public var prepareReadBack: (PDFDocument) -> Void
        /// Keys (as PDFKit names them, "/A") whose changes in an annotation aren't edits:
        /// what PDFKit changes on its own (default: none).
        public var ignoredChanges: (PDFAnnotation) -> Set<String>

        public init(writeCopy: @escaping (PDFDocument) -> Data? = { $0.dataRepresentation() },
                    prepareReadBack: @escaping (PDFDocument) -> Void = { _ in },
                    ignoredChanges: @escaping (PDFAnnotation) -> Set<String> = { _ in [] }) {
            self.writeCopy = writeCopy
            self.prepareReadBack = prepareReadBack
            self.ignoredChanges = ignoredChanges
        }
    }

    public let options: Options
    /// The file Palimpsest keeps, when the app edits some annotations there: their
    /// stand-ins are left to it, and updates are built on its document.
    public let store: EditableFile?
    /// The file's bytes, as read or last saved.
    public private(set) var data: Data
    /// PDFKit's pages and annotations read from the file, with their objects. The PDFKit
    /// objects are held, so none is freed and its address taken by a new one.
    private var pages: [ObjectIdentifier: (page: PDFPage, id: ObjectID, annotationCount: Int)] = [:]
    private var annotations: [ObjectIdentifier: Known] = [:]
    /// Pages a save took out, which the file keeps outside its page tree: one that comes
    /// back (its deletion undone) is the file's page again, with its annotations (theirs
    /// stay in `annotations`).
    private var takenOut: [ObjectIdentifier: (page: PDFPage, id: ObjectID)] = [:]

    /// The file's pages as read or last saved, and its numbering of them
    /// (`Document.pageLabels`).
    private var numbering: (pages: [ObjectID], labels: [String]?) = ([], nil)

    /// Pages inserted from other files since the last save (`noteInserted`).
    private var inserted: [ObjectIdentifier: Inserted] = [:]

    /// Popups PDFKit gave the notes of inserted pages, which their files don't have: not
    /// saved. (Held, as the rest are.)
    private var madePopups: [ObjectIdentifier: PDFAnnotation] = [:]

    private struct Inserted {
        let page: PDFPage
        let source: PageSource
        let index: Int
        /// Its annotations, their objects the source's.
        var annotations: [ObjectIdentifier: Known]
        /// The keys PDFKit held of each when it was inserted: no edit can have removed another.
        var held: [ObjectIdentifier: Set<String>]
    }

    private func known(_ annotation: PDFAnnotation) -> Known? {
        // One of a page the store inserted, or a field it filled: as the store shows it.
        if let shown = store?.shown(annotation) {
            return Known(annotation: annotation, id: shown.id, version: shown.version, fingerprint: shown.fingerprint)
        }
        let found = annotations[ObjectIdentifier(annotation)]
            ?? annotation.page.flatMap { inserted[ObjectIdentifier($0)]?.annotations[ObjectIdentifier(annotation)] }
        return found?.annotation === annotation ? found : nil
    }

    private struct Known {
        let annotation: PDFAnnotation
        let id: ObjectID
        /// `editVersion` and fingerprint when read or last saved.
        let version: Int
        let fingerprint: [String: String]
    }

    /// Changes that no edit recorded but the fingerprint saw (logged; saved all the same).
    /// Each is a bug in recording edits, or something PDFKit changed on its own.
    public private(set) var unrecordedChanges: [String] = []

    /// With a store: why the last save took changes from PDFKit's copy all the same (what
    /// PDFKit's document had that the store lacked); nil when it was the store's alone.
    public private(set) var savedThroughCopy: String?

    public enum Unmatched: LocalizedError {
        case encrypted, damaged, pageCount(file: Int, pdfKit: Int), annotations(page: Int)
        case page(Int), annotation(page: Int, String), readBack(page: Int?, String)
        public var errorDescription: String? {
            switch self {
            case .encrypted: return "the file is encrypted"
            case .damaged: return "the file is damaged"
            case .pageCount(let file, let pdfKit): return "the file has \(file) pages, PDFKit \(pdfKit)"
            case .annotations(let page): return "PDFKit doesn't list page \(page + 1)'s annotations as the file has them"
            case .page(let page): return "PDFKit reads page \(page + 1) otherwise than the file has it"
            case .annotation(let page, let what): return "on page \(page + 1), PDFKit's \(what) isn't the file's"
            case .readBack(let page, let what):
                return "the saved file doesn't show what the document shows" + (page.map { " on page \($0 + 1)" } ?? "") + ": \(what)"
            }
        }
    }

    /// Matches `document` (PDFKit's, just opened from `data`) to the file. Throws when it
    /// can't be matched object for object.
    ///
    /// With a `store` (whose `pdf` is `document`), the store's annotations are its own:
    /// the bridge takes the rest from PDFKit, and adds both in one update.
    public init(data: Data, document: PDFDocument, options: Options = Options(), store: EditableFile? = nil) throws {
        self.data = data
        self.options = options
        self.store = store
        try match(document, opening: true)
    }

    /// The document's pages and annotations as PDFKit lists them now, each with what it is
    /// in the file.
    struct Plan {
        struct Page {
            var id: ObjectID?
            /// A page inserted from another file: its annotations' objects are that file's.
            var isInserted = false
            /// `owned`: a stand-in of the store's.
            var annotations: [(type: String?, correspondence: AnnotationCorrespondence, owned: Bool)]
        }
        var pages: [Page]
    }

    /// What changed since the file was read or saved: what the app marked edited (see
    /// `EditStamp`), and anything else PDFKit now holds differently (but for
    /// `Options.ignoredChanges`). Widgets of a field count as
    /// changed together (choosing a radio button turns its siblings off).
    func plan(for document: PDFDocument, reporting: Bool = true) -> Plan {
        var changed = Set<ObjectIdentifier>()
        var changedFields = Set<String>()
        // Annotations the app marked edited: a note's popup changes with it (PDFKit gives
        // it the note's colour).
        var edited = Set<ObjectIdentifier>()
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] {
                if let known = known(annotation), annotation.editVersion != known.version {
                    edited.insert(ObjectIdentifier(annotation))
                }
            }
        }
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] {
                guard let known = known(annotation) else { continue }
                let isEdited = edited.contains(ObjectIdentifier(annotation))
                // /P is where the annotation is, which PDFKit sets when it's put (back) on
                // its page: not an edit. Nor is a field's name, which PDFKit may forget then.
                let differing = Self.differences(known.fingerprint, Self.fingerprint(annotation))
                    .filter { $0 != "/P" && !(annotation.type == "Widget" && $0 == "/T") && !options.ignoredChanges(annotation).contains($0) }
                guard isEdited || !differing.isEmpty else { continue }
                let parentEdited = (annotation.value(forAnnotationKey: .parent) as? PDFAnnotation).map { edited.contains(ObjectIdentifier($0)) } ?? false
                if !isEdited, !parentEdited, reporting {
                    let note = "\(annotation.type ?? "?") \(known.id.number): \(differing.joined(separator: " "))"
                    unrecordedChanges.append(note)
                    Self.log.notice("A change no edit recorded: \(note, privacy: .public)")
                }
                changed.insert(ObjectIdentifier(annotation))
                if let name = Self.fieldName(of: annotation) { changedFields.insert(name) }
            }
        }
        return Plan(pages: (0..<document.pageCount).map { index in
            let page = document.page(at: index)
            let known = page.flatMap { pages[ObjectIdentifier($0)] }
            return Plan.Page(
                id: page.flatMap { store?.pageID(of: $0) }
                    ?? (known?.page === page ? known?.id : page.flatMap { takenOut[ObjectIdentifier($0)]?.id }),
                isInserted: page.map { store?.pageID(of: $0) == nil && inserted[ObjectIdentifier($0)] != nil } ?? false,
                annotations: (page?.annotations ?? []).map { annotation in
                    // The store's: kept as the store has it.
                    if let standIn = annotation as? StoreAnnotation { return (annotation.type, .unchanged(standIn.objectID), true) }
                    guard let original = self.known(annotation) else {
                        return (annotation.type, madePopups[ObjectIdentifier(annotation)] == nil ? .new : .omitted, false)
                    }
                    let isChanged = changed.contains(ObjectIdentifier(annotation))
                        || Self.fieldName(of: annotation).map(changedFields.contains) == true
                    return (annotation.type, isChanged ? .changed(original.id) : .unchanged(original.id), false)
                })
        })
    }

    /// The file with `plan`'s changes, taken from `copy` (PDFKit's save of the document),
    /// added as an incremental update; the file as it is when nothing changed.
    func savedData(plan: Plan, copy: Data, of pdf: PDFDocument) throws -> Data {
        let document = try edited(plan: plan, copy: copy, of: pdf)
        guard document.hasChanges else { return data }
        document.setModificationDate(Date())
        do {
            return try document.savedData()
        } catch PalimpsestError.damaged {
            throw Unmatched.damaged
        }
    }

    /// The file with `plan`'s changes taken from `copy`, not yet written.
    private func edited(plan: Plan, copy: Data, of pdf: PDFDocument) throws -> Palimpsest.Document {
        let edited = try Palimpsest.Document(data: copy)
        let document = try store?.document.copy() ?? Palimpsest.Document(data: data)
        let (plan, imported) = try importInserted(plan, of: pdf, into: document)
        try document.adoptEdits(from: edited, pages: Self.correspondences(plan, copy: edited, original: document))
        for (id, before, held) in imported { Self.restore(before, to: id, held: held, in: document) }
        try Self.writeTextBoxFonts(of: pdf, plan: plan, into: document)
        return document
    }

    // MARK: Pages from other files

    /// Tells the bridge that `page`, inserted into the document, is a copy of page `index`
    /// of `source`: a save takes it from that file, with the changes made to it since.
    /// Returns why it can't (PDFKit's copy is saved then), or nil.
    @discardableResult
    public func noteInserted(_ page: PDFPage, from source: PageSource, index: Int) -> String? {
        do {
            let filePage = try source.document.page(at: index)
            let ids = try filePage.annotationIDs
            // A page that can't be copied whole is found out now.
            try Palimpsest.Document().importPages([index], of: source.document, at: 0)
            var entry = Inserted(page: page, source: source, index: index, annotations: [:], held: [:])
            Self.correctChoices(on: [page], from: source.document)
            let listed = page.annotations
            for (position, annotation) in try pairs(ids, listed, in: source.document, page: index) {
                guard let annotation else { continue }
                let key = ObjectIdentifier(annotation)
                let values = Self.fingerprint(annotation)
                entry.annotations[key] = Known(annotation: annotation, id: ids[position], version: annotation.editVersion, fingerprint: values)
                entry.held[key] = Set(values.keys)
            }
            inserted[ObjectIdentifier(page)] = entry
            for popup in listed where popup.type == "Popup" && entry.annotations[ObjectIdentifier(popup)] == nil {
                madePopups[ObjectIdentifier(popup)] = popup
            }
            return nil
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            Self.log.notice("An inserted page is saved from PDFKit's copy: \(why, privacy: .public)")
            return why
        }
    }

    /// Imports the plan's inserted pages into `document` from their files; returns the plan
    /// with their new objects, and the inserted annotations that were changed, each as
    /// imported and with the keys PDFKit held of it.
    private func importInserted(_ plan: Plan, of pdf: PDFDocument, into document: Palimpsest.Document) throws
        -> (Plan, [(id: ObjectID, before: PDFDictionary, held: Set<String>)]) {
        var plan = plan
        var changed: [(id: ObjectID, before: PDFDictionary, held: Set<String>)] = []
        // Pages of one file together, so that links between them hold.
        // But for those put in at different times whose fields got different names.
        struct Group: Hashable { let source: ObjectIdentifier, fields: [String: String] }
        var bySource: [Group: [(planned: Int, entry: Inserted)]] = [:]
        var order: [Group] = []
        var copied: [ObjectIdentifier: [Int: ObjectID]] = [:]
        for (index, planned) in plan.pages.enumerated() where planned.isInserted {
            guard let page = pdf.page(at: index), let entry = inserted[ObjectIdentifier(page)] else { continue }
            let key = Group(source: ObjectIdentifier(entry.source), fields: page.fieldRenames)
            if bySource[key] == nil { order.append(key) }
            bySource[key, default: []].append((index, entry))
        }
        for key in order {
            let items = bySource[key]!, source = items[0].entry.source.document
            let result = try document.importPages(items.map(\.entry.index), of: source, at: document.pageCount, linkingTo: copied[key.source] ?? [:])
            for (item, id) in zip(items, result.pageIDs) {
                copied[key.source, default: [:]][try source.page(at: item.entry.index).id.number] = id
                let theirs = try source.page(at: item.entry.index).annotationIDs
                let ours = try Palimpsest.Page(document: document, id: id).annotationIDs
                guard theirs.count == ours.count else { throw Unmatched.annotations(page: item.planned) }
                let copies = Dictionary(zip(theirs.map(\.number), ours)) { first, _ in first }
                let shown = pdf.page(at: item.planned)?.annotations ?? []
                plan.pages[item.planned].id = id
                for (i, annotation) in plan.pages[item.planned].annotations.enumerated() where i < shown.count {
                    let name = shown[i].value(forAnnotationKey: .name) as? String
                    func copy(_ id: ObjectID) throws -> ObjectID {
                        guard let copy = copies[id.number] else { throw Unmatched.annotations(page: item.planned) }
                        // Renamed by the app, for a name of its own in this document.
                        if let name, var d = document.object(copy).dictionaryValue, let old = document.value("NM", in: d)?.textValue, old != name {
                            d["NM"] = .text(name)
                            document.set(copy, to: .dictionary(d))
                        }
                        return copy
                    }
                    switch annotation.correspondence {
                    case .unchanged(let id): plan.pages[item.planned].annotations[i].correspondence = .unchanged(try copy(id))
                    case .changed(let id):
                        let copy = try copy(id)
                        plan.pages[item.planned].annotations[i].correspondence = .changed(copy)
                        changed.append((copy, document.object(copy).dictionaryValue ?? [:], item.entry.held[ObjectIdentifier(shown[i])] ?? []))
                    default: break
                    }
                }
            }
        }
        return (plan, changed)
    }

    /// Puts back the keys of an inserted page's annotation that an edit can't have changed:
    /// those PDFKit never held, and so didn't write.
    private static func restore(_ before: PDFDictionary, to id: ObjectID, held: Set<String>, in document: Palimpsest.Document) {
        guard var d = document.object(id).dictionaryValue else { return }
        // Its drawing is the new one, and rich text goes with the text (`adoptEdits`).
        let decided: Set<PDFName> = ["AP", "AS", "RC", "DS", "Popup"]
        for (key, value) in before where d[key] == nil && !held.contains("/" + key.string) && !decided.contains(key) {
            d[key] = value
        }
        Annotation.moveCallout(in: &d, from: document.value("Rect", in: before)?.rectValue)
        document.set(id, to: .dictionary(d))
    }

    /// What the file calls each page of `pdf`, as PDFKit lists them now ("" where its
    /// numbering says nothing): its /PageLabels. nil when the pages are numbered by place:
    /// the file has no numbering, or the pages were moved, added or taken out since, which
    /// drops it (`Document.pageLabels`: the store's file at once, with undo; otherwise the
    /// save does, unless the pages are back in the file's order by then).
    public func pageLabels(of pdf: PDFDocument) -> [String]? {
        if let store {
            guard let ids = try? store.document.pageIDs, ids.count == pdf.pageCount,
                  (0..<pdf.pageCount).allSatisfy({ pdf.page(at: $0).flatMap(store.pageID(of:)) == ids[$0] }) else { return nil }
            return try? store.document.pageLabels()
        }
        guard let labels = numbering.labels, numbering.pages.count == pdf.pageCount else { return nil }
        for (index, id) in numbering.pages.enumerated() {
            guard let page = pdf.page(at: index), let known = pages[ObjectIdentifier(page)],
                  known.page === page, known.id == id else { return nil }
        }
        return labels
    }

    /// What saving `document` would write, as a Palimpsest document, without saving: to
    /// take pages from (a new file of some of them, say) with the store's annotations as
    /// the store has them and the rest as PDFKit does. Throws when it can't be made.
    public func currentDocument(of document: PDFDocument) throws -> Palimpsest.Document {
        let plan = plan(for: document, reporting: false)
        if let store, outsideStore(plan, of: document) == nil { return store.document.copy() }
        guard let copy = options.writeCopy(document) else { throw Unmatched.readBack(page: nil, "PDFKit can't write it") }
        return try edited(plan: plan, copy: copy, of: document)
    }

    /// Gives each text box taken from PDFKit's copy its font and colour as /DA, a string
    /// (12.5.6.6, 12.7.4.3), where the copy has none or not a string. (PDFKit 27.2 writes a
    /// new text box's /DA as a name in a file read from disk: other readers, and PDFKit
    /// reading it back, lose the box's font.)
    static func writeTextBoxFonts(of pdf: PDFDocument, plan: Plan, into document: Palimpsest.Document) throws {
        let pageIDs = try document.pageIDs
        guard pageIDs.count == plan.pages.count else { return }
        for (index, planned) in plan.pages.enumerated() where planned.annotations.contains(where: {
            if $0.type == "FreeText", case .unchanged = $0.correspondence { return false }
            return $0.type == "FreeText"
        }) {
            guard let shown = pdf.page(at: index)?.annotations, shown.count == planned.annotations.count else { continue }
            let ids = try Palimpsest.Page(document: document, id: pageIDs[index]).annotationIDs
            let types = ids.map { document.object($0).dictionaryValue?.name("Subtype")?.string }
            guard let pairs = align(types, shown.map(\.type)) else { continue }
            for case let (position?, s?) in pairs where shown[s].type == "FreeText" {
                if case .unchanged = planned.annotations[s].correspondence { continue }
                guard var d = document.object(ids[position]).dictionaryValue,
                      document.value("DA", in: d)?.stringValue == nil,
                      let appearance = defaultAppearance(of: shown[s]) else { continue }
                d["DA"] = .string(PDFString(bytes: Array(appearance.utf8)))
                document.set(ids[position], to: .dictionary(d))
            }
        }
    }

    /// A text box's /DA as PDFKit writes it: its font, size and text colour.
    public static func defaultAppearance(of annotation: PDFAnnotation) -> String? {
        guard let font = annotation.font else { return nil }
        func number(_ x: CGFloat) -> String {
            var text = String(format: "%.4f", Double(x))
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text == "-0" ? "0" : text
        }
        // The colour's own components, as PDFKit writes them; others in sRGB.
        let color: String
        let cg = annotation.fontColor?.cgColor
        let own = cg?.components ?? []
        switch cg?.colorSpace?.model {
        case .monochrome? where own.count >= 1: color = "\(number(own[0])) g"
        case .rgb? where own.count >= 3: color = "\(number(own[0])) \(number(own[1])) \(number(own[2])) rg"
        case .cmyk? where own.count >= 4: color = "\(number(own[0])) \(number(own[1])) \(number(own[2])) \(number(own[3])) k"
        default:
            let c = annotation.fontColor.map(colorComponents) ?? []
            color = c.count >= 3 ? "\(number(c[0])) \(number(c[1])) \(number(c[2])) rg" : "0 g"
        }
        return "/\(font.fontName) \(number(font.pointSize)) Tf \(color)"
    }

    /// `plan` lined up with the copy's /Annots. PDFKit writes a popup for a note that has
    /// none in memory: such a popup is the note's own popup in the file if it has one, is
    /// left out if the note didn't change, and is new with a changed or new note.
    static func correspondences(_ plan: Plan, copy: Palimpsest.Document,
                                original: Palimpsest.Document) throws -> [PageCorrespondence] {
        let copyPages = try copy.pageIDs
        guard copyPages.count == plan.pages.count else {
            throw Unmatched.pageCount(file: copyPages.count, pdfKit: plan.pages.count)
        }
        return try zip(plan.pages, copyPages).enumerated().map { index, pair in
            let (planned, pageID) = pair
            let ids = try Palimpsest.Page(document: copy, id: pageID).annotationIDs
            var result = [AnnotationCorrespondence?](repeating: nil, count: ids.count)
            var extraPopups: [Int] = []
            let types = ids.map { copy.object($0).dictionaryValue?.name("Subtype")?.string }
            guard let pairs = Self.align(types, planned.annotations.map(\.type)) else { throw Unmatched.annotations(page: index) }
            for (position, plannedIndex) in pairs {
                guard let position else { continue }   // a popup PDFKit lists but didn't write
                if let plannedIndex {
                    let correspondence = planned.annotations[plannedIndex].correspondence
                    switch correspondence {
                    case .unchanged(let id), .changed(let id):
                        // A stand-in is written by PDFKit with names of its own.
                        if planned.annotations[plannedIndex].owned { break }
                        // The copy's annotation must be the one planned: same name, if both
                        // have one.
                        if let theirs = copy.object(ids[position]).dictionaryValue?["NM"].flatMap({ copy.resolve($0).textValue }),
                           let ours = original.object(id).dictionaryValue?["NM"].flatMap({ original.resolve($0).textValue }),
                           theirs != ours {
                            throw Unmatched.annotation(page: index, "annotation \(position + 1) in its copy")
                        }
                    default: break
                    }
                    result[position] = correspondence
                } else {
                    extraPopups.append(position)
                }
            }
            var used = Set(result.compactMap { c -> Int? in
                switch c {
                case .unchanged(let id)?, .changed(let id)?: return id.number
                default: return nil
                }
            })
            for position in extraPopups {
                let parent = copy.object(ids[position]).dictionaryValue?.reference("Parent")
                let note = parent.flatMap { p in ids.firstIndex { $0.number == p.number } }.flatMap { result[$0] }
                // The note's popup in the file, if it has one not otherwise listed.
                func ownPopup(_ noteID: ObjectID) -> ObjectID? {
                    guard let popup = original.object(noteID).dictionaryValue?.reference("Popup"),
                          !used.contains(popup.number),
                          original.object(popup).dictionaryValue?.name("Subtype") == "Popup" else { return nil }
                    used.insert(popup.number)
                    return popup
                }
                switch note {
                case .unchanged(let noteID)?:
                    result[position] = ownPopup(noteID).map { .unchanged($0) } ?? .omitted
                case .changed(let noteID)?:
                    result[position] = ownPopup(noteID).map { .changed($0) } ?? .new
                case nil:
                    // Its parent isn't on the page (PDFKit writes a popup it keeps for an
                    // annotation it no longer lists): taken, it would bring that parent in
                    // as an object nothing lists, and a popup no annotation here has.
                    result[position] = .omitted
                default:
                    result[position] = .new
                }
            }
            return PageCorrespondence(page: planned.id, annotations: result.map { $0 ?? .new })
        }
    }

    /// A document as a file.
    public struct Saved {
        public let data: Data
        /// Whether it's the file it was read from with the changes added at its end.
        public let incremental: Bool
        /// Why it couldn't be: nil when it is, or when there was no file to add to.
        public let whyWhole: String?
        /// What's wrong with it (`SaveAudit`), when saves are checked (`checksSaves`).
        public internal(set) var problems: [SaveAudit.Problem] = []

        public init(data: Data, incremental: Bool, whyWhole: String?) {
            self.data = data
            self.incremental = incremental
            self.whyWhole = whyWhole
        }
    }

    /// Whether every save is checked for what a save shouldn't do (`SaveAudit`), its
    /// problems logged as faults and given in `Saved.problems`: in debug builds, so
    /// that tests and trying the app out catch them.
    #if DEBUG
    public static var checksSaves = true
    #else
    public static var checksSaves = false
    #endif

    private func checked(_ saved: Saved) -> Saved {
        guard Self.checksSaves else { return saved }
        var saved = saved
        saved.problems = SaveAudit.problems(saved: saved.data, previous: saved.incremental ? data : nil)
        for problem in saved.problems {
            Self.log.fault("The save \(saved.incremental ? "update" : "copy", privacy: .public) has a problem: \(problem.description, privacy: .public)")
        }
        return saved
    }

    /// `document` as a file: the file it was read from with the changes added at its end,
    /// checked by reading it back; if that fails, PDFKit's copy, written anew
    /// (`incremental` false, `whyWhole` saying why). nil if PDFKit can't write it.
    public func save(_ document: PDFDocument) -> Saved? {
        // What changed is worked out before the copy is written, which may adjust the
        // document for writing.
        var plan = plan(for: document)
        savedThroughCopy = nil
        if let store {
            if let what = outsideStore(plan, of: document) {
                savedThroughCopy = what
                Self.log.notice("Saving through PDFKit's copy: \(what, privacy: .public)")
            } else {
                do {
                    return checked(Saved(data: try savedAlone(store, plan: plan, of: document), incremental: true, whyWhole: nil))
                } catch {
                    savedThroughCopy = String(describing: error)
                    Self.log.error("The store couldn't be saved by itself: \(String(describing: error), privacy: .public)")
                }
            }
        }
        guard let copy = options.writeCopy(document) else { return nil }
        do {
            var saved = try savedData(plan: plan, copy: copy, of: document)
            if saved != data {
                let misread = try checkReadBack(saved, of: document, plan: plan, copy: copy)
                // Annotations kept as the file has them, that it shows otherwise than the
                // screen (and PDFKit's copy) do: written again, from the copy.
                if !misread.isEmpty {
                    for (page, index, what) in misread {
                        guard case .unchanged(let id) = plan.pages[page].annotations[index].correspondence else { continue }
                        plan.pages[page].annotations[index].correspondence = .changed(id)
                        Self.log.notice("Writing again what the file showed otherwise: \(what, privacy: .public)")
                    }
                    saved = try savedData(plan: plan, copy: copy, of: document)
                    if let (page, _, what) = try checkReadBack(saved, of: document, plan: plan, copy: copy).first {
                        throw Unmatched.readBack(page: page, what)
                    }
                }
            }
            Self.log.info("Saved \(saved.count - self.data.count) bytes as an update of a \(self.data.count)-byte file")
            return checked(Saved(data: saved, incremental: true, whyWhole: nil))
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            Self.log.notice("Can't save as an update: \(why, privacy: .public)")
            return checked(Saved(data: copy, incremental: false, whyWhole: why))
        }
    }

    /// What PDFKit's document holds that the store doesn't, so that a save must take it
    /// from PDFKit's copy; nil when the store has everything.
    private func outsideStore(_ plan: Plan, of pdf: PDFDocument) -> String? {
        guard let store else { return "there's no store" }
        guard let ids = try? store.document.pageIDs, ids.count == plan.pages.count else { return "another number of pages" }
        for (index, planned) in plan.pages.enumerated() {
            guard let page = pdf.page(at: index), planned.id?.number == ids[index].number, store.pageID(of: page) != nil else {
                return "page \(index + 1) isn't the store's"
            }
            guard let rotation = try? Palimpsest.Page(document: store.document, id: ids[index]).rotation,
                  (page.rotation - rotation) % 360 == 0 else { return "page \(index + 1) is turned" }
            var paired = 0
            for annotation in planned.annotations where !annotation.owned {
                switch annotation.correspondence {
                case .unchanged: paired += 1
                case .omitted: break
                case .changed(let id): return "\(annotation.type ?? "annotation") \(id.number) changed"
                case .new: return "a new \(annotation.type ?? "annotation") on page \(index + 1)"
                }
            }
            if paired != store.pairedCount(on: page) { return "an annotation taken off page \(index + 1)" }
        }
        return nil
    }

    /// The store's document as a file, without PDFKit's copy: PDFKit's writer isn't used.
    private func savedAlone(_ store: EditableFile, plan: Plan, of pdf: PDFDocument) throws -> Data {
        guard store.document.hasChanges else { return data }
        let document = store.document.copy()
        document.setModificationDate(Date())
        let saved = try document.savedData()
        // PDFKit reads the same pages and annotations in it.
        try checkReadBack(saved, of: pdf, plan: plan, copy: saved)
        #if DEBUG
        // What PDFKit would have saved and this save lacks, if anything: an edit that
        // never reached the store.
        if Self.checksSaves, let copy = options.writeCopy(pdf) {
            let missed = (try? checkReadBack(saved, of: pdf, plan: plan, copy: copy)) ?? [(0, 0, "it can't be compared with PDFKit's copy")]
            for (page, _, what) in missed {
                unrecordedChanges.append("page \(page + 1): \(what)")
                Self.log.fault("The store lacks what PDFKit shows on page \(page + 1): \(what, privacy: .public)")
            }
        }
        #endif
        Self.log.info("Saved \(saved.count - self.data.count) bytes from the store")
        return saved
    }

    /// The document was saved as `saved` (by this bridge or by PDFKit): later saves build
    /// on it. Throws when it can't be matched, and the bridge is not to be used again.
    public func didSave(_ saved: Data, document: PDFDocument) throws {
        let earlier = (data: data, pages: pages, annotations: annotations)
        data = saved
        try store?.didSave(saved)
        try match(document)
        if store == nil { keepFormPages(of: earlier.data, pages: earlier.pages, annotations: earlier.annotations, notIn: document) }
    }

    /// Pages with form fields taken out by the save: their fields left the form with them,
    /// so one that comes back (an undo) is taken from the file as it was, like a page
    /// inserted from another.
    private func keepFormPages(of earlier: Data, pages before: [ObjectIdentifier: (page: PDFPage, id: ObjectID, annotationCount: Int)],
                               annotations known: [ObjectIdentifier: Known], notIn pdf: PDFDocument) {
        let shown = Set((0..<pdf.pageCount).compactMap { pdf.page(at: $0).map(ObjectIdentifier.init) })
        let gone = before.filter { !shown.contains($0.key) && takenOut[$0.key] == nil && inserted[$0.key] == nil }
        guard !gone.isEmpty, let source = try? PageSource(data: earlier), let ids = try? source.document.pageIDs else { return }
        for (key, old) in gone {
            guard let index = ids.firstIndex(where: { $0.number == old.id.number }) else { continue }
            var entry = Inserted(page: old.page, source: source, index: index, annotations: [:], held: [:])
            for annotation in old.page.annotations {
                guard let one = known[ObjectIdentifier(annotation)], one.annotation === annotation else { continue }
                entry.annotations[ObjectIdentifier(annotation)] = one
                entry.held[ObjectIdentifier(annotation)] = Set(one.fingerprint.keys)
            }
            inserted[key] = entry
        }
    }

    private func match(_ pdf: PDFDocument, opening: Bool = false) throws {
        let before = (pages: pages, annotations: annotations)
        pages = [:]
        annotations = [:]
        let file = try store?.document ?? Palimpsest.Document(data: data)
        if file.isEncrypted { throw Unmatched.encrypted }
        if opening, store == nil { Self.correctChoices(in: pdf, from: file) }
        let ids = try file.pageIDs
        guard ids.count == pdf.pageCount else { throw Unmatched.pageCount(file: ids.count, pdfKit: pdf.pageCount) }
        numbering = (ids, try? file.pageLabels())
        for (index, id) in ids.enumerated() {
            guard let page = pdf.page(at: index) else { throw Unmatched.pageCount(file: ids.count, pdfKit: index) }
            let filePage = Palimpsest.Page(document: file, id: id)
            guard Self.near(page.bounds(for: .mediaBox), try filePage.mediaBox),
                  (page.rotation % 360 + 360) % 360 == (try filePage.rotation % 360 + 360) % 360 else {
                throw Unmatched.page(index)
            }
            let allIDs = try filePage.annotationIDs
            pages[ObjectIdentifier(page)] = (page, id, page.annotations.count)
            // The store's annotations are paired by the store.
            let annotationIDs = allIDs.filter { store?.isStandIn($0) != true }
            let listed = page.annotations.filter { !($0 is StoreAnnotation) }
            // Every entry of /Annots must be a reference PDFKit lists, in order; but for
            // popups of notes on the page (PDFKit doesn't list a popup it wrote itself for
            // a note made in this session).
            let entries = file.value("Annots", in: try filePage.dictionary)?.arrayValue?.count ?? 0
            guard entries == allIDs.count else { throw Unmatched.annotations(page: index) }
            for (position, annotation) in try pairs(annotationIDs, listed, in: file, page: index, checkingNames: true) {
                if let annotation {
                    annotations[ObjectIdentifier(annotation)] = Known(annotation: annotation, id: annotationIDs[position],
                                                                      version: annotation.editVersion,
                                                                      fingerprint: Self.fingerprint(annotation))
                } else {
                    // A popup in the file PDFKit doesn't list: it must belong to a note here.
                    guard let parent = file.object(annotationIDs[position]).dictionaryValue?.reference("Parent"),
                          allIDs.contains(where: { $0.number == parent.number }) else {
                        throw Unmatched.annotations(page: index)
                    }
                }
            }
        }
        // Inserted pages that were saved are the file's now.
        for index in 0..<pdf.pageCount { if let page = pdf.page(at: index) { inserted[ObjectIdentifier(page)] = nil } }
        // Pages taken out: kept in the file outside the tree, but for those with form
        // fields, which leave the form.
        let shown = Set((0..<pdf.pageCount).compactMap { pdf.page(at: $0).map(ObjectIdentifier.init) })
        for (key, old) in before.pages where !shown.contains(key) {
            let hasWidgets = (try? Palimpsest.Page(document: file, id: old.id).annotations.contains { $0.subtype == "Widget" }) ?? true
            if file.isTakenOutPage(old.id), !hasWidgets { takenOut[key] = (old.page, old.id) }
        }
        for key in shown { takenOut[key] = nil }
        takenOut = takenOut.filter { file.isTakenOutPage($0.value.id) }
        for (key, known) in before.annotations {
            if let page = known.annotation.page, takenOut[ObjectIdentifier(page)] != nil { annotations[key] = known }
        }
        // Reading may have needed a repair, which no update can be added to.
        if file.file?.wasRepaired == true { throw Unmatched.damaged }
    }

    /// Pairs a page's annotations in a file with those PDFKit lists: by order and subtype;
    /// their place must agree too, and (`checkingNames`) their name. A popup PDFKit doesn't
    /// list comes alone.
    private func pairs(_ ids: [ObjectID], _ listed: [PDFAnnotation], in file: Palimpsest.Document, page: Int,
                       checkingNames: Bool = false) throws -> [(position: Int, annotation: PDFAnnotation?)] {
        let types = ids.map { file.object($0).dictionaryValue?.name("Subtype")?.string }
        guard let pairs = Self.align(types, listed.map(\.type)) else { throw Unmatched.annotations(page: page) }
        return try pairs.compactMap { position, listedIndex in
            guard let position else { return nil }
            guard let listedIndex else { return (position, nil) }
            let annotation = listed[listedIndex]
            let d = file.object(ids[position]).dictionaryValue
            if let rect = d?["Rect"].flatMap({ file.resolve($0).rectValue })?.standardized, !Self.sameplace(annotation, rect) {
                throw Unmatched.annotation(page: page, "\(annotation.type ?? "annotation") at \(annotation.bounds)")
            }
            if checkingNames, let name = d?["NM"].flatMap({ file.resolve($0).textValue }),
               let theirs = annotation.value(forAnnotationKey: .name) as? String, theirs != name {
                throw Unmatched.annotation(page: page, "\(annotation.type ?? "annotation") \(theirs)")
            }
            return (position, annotation)
        }
    }

    /// Whether `annotation` is where `rect` (its /Rect in the file) says. PDFKit shows
    /// the icons of notes (and of attachments and sounds) 24 points wide, at their top left
    /// corner.
    static func sameplace(_ annotation: PDFAnnotation, _ rect: CGRect) -> Bool {
        guard ["Text", "FileAttachment", "Sound"].contains(annotation.type ?? "") else { return near(annotation.bounds, rect) }
        let bounds = annotation.bounds.standardized
        return abs(bounds.minX - rect.minX) < 0.5 && abs(bounds.maxY - rect.maxY) < 0.5
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        let a = a.standardized, b = b.standardized
        return abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.maxX - b.maxX) < 0.5 && abs(a.maxY - b.maxY) < 0.5
    }

    // MARK: Reading back

    /// Reads `saved` back as the app opens a file (`Options.prepareReadBack`) and checks that it shows what `document`
    /// shows wherever `copy` (PDFKit's save of it, the alternative) does: the same pages,
    /// and on every page `plan` changes (or that lost annotations), the same annotations
    /// with the same properties. (What PDFKit's own save doesn't keep either, such as the
    /// size PDFKit gives a new note, no save can.) Throws `Unmatched.readBack`; returns the
    /// annotations kept as the file had them that it shows otherwise (page, index on it,
    /// what differs), which a save can write again.
    @discardableResult
    func checkReadBack(_ saved: Data, of document: PDFDocument, plan: Plan, copy: Data) throws -> [(page: Int, index: Int, what: String)] {
        var misread: [(page: Int, index: Int, what: String)] = []
        guard let reread = PDFDocument(data: saved) else { throw Unmatched.readBack(page: nil, "PDFKit can't open it") }
        guard reread.pageCount == document.pageCount else {
            throw Unmatched.readBack(page: nil, "\(reread.pageCount) pages instead of \(document.pageCount)")
        }
        let alternative = PDFDocument(data: copy)
        // Whether the file's choice field has the value of the option shown: asked of the
        // file, as PDFKit (27.2) takes a value for another option's when only some options
        // have a value of their own.
        var form: Document?
        func choiceHolds(_ shown: String, fieldNamed name: String?) -> Bool {
            if form == nil { form = try? Document(data: saved) }
            guard let form, let field = form.acroForm?.fields.first(where: { $0.fullName == name && $0.kind == .choice }),
                  let value = form.value(of: field)?.textValue else { return false }
            return value == shown || form.options(of: field).contains { $0.text == shown && $0.export == value }
        }
        options.prepareReadBack(reread)
        alternative.map(options.prepareReadBack)
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let back = reread.page(at: index) else { continue }
            guard Self.near(page.bounds(for: .mediaBox), back.bounds(for: .mediaBox)), page.rotation == back.rotation else {
                throw Unmatched.readBack(page: index, "its size or rotation")
            }
            let planned = plan.pages[index]
            let kept = planned.annotations.filter { if case .unchanged = $0.correspondence { return true } else { return false } }
            let touched = planned.id == nil || kept.count != planned.annotations.count
                || pages[ObjectIdentifier(page)].map { kept.count != $0.annotationCount } ?? true
            guard touched else { continue }
            let shown = page.annotations, read = back.annotations
            guard let pairs = Self.align(read.map(\.type), shown.map(\.type)) else {
                throw Unmatched.readBack(page: index, "its annotations are \(read.compactMap(\.type)), not \(shown.compactMap(\.type))")
            }
            // The copy's reading of each annotation shown, where it can be told.
            var inCopy: [Int: PDFAnnotation] = [:]
            if let other = alternative?.page(at: index)?.annotations,
               let copyPairs = Self.align(other.map(\.type), shown.map(\.type)) {
                for case let (c?, s?) in copyPairs { inCopy[s] = other[c] }
            }
            for case let (r?, s?) in pairs where !(shown[s] is StoreAnnotation) {
                var screen = Self.fingerprint(shown[s], comparable: true)
                var file = Self.fingerprint(read[r], comparable: true)
                var copied = inCopy[s].map { Self.fingerprint($0, comparable: true) }
                // A button shows its state (/AS). Its /V is its field's, which PDFKit keeps
                // in each widget its own way.
                if Self.isButton(shown[s]) {
                    screen["/V"] = nil; file["/V"] = nil; copied?["/V"] = nil
                }
                // A difference counts where the copy shows the annotation as on screen, or
                // where the bridge writes the key itself (in an annotation it writes).
                let ignored = options.ignoredChanges(shown[s])
                // What PDFKit's copy of an inserted page never had, its file does.
                let held = inserted[ObjectIdentifier(page)].map { $0.held[ObjectIdentifier(shown[s])] ?? [] }
                let lost = Self.differences(screen, file).filter { key in
                    if ignored.contains(key) { return false }
                    // A field is renamed where the document has one of its name, and only then.
                    if key == "/T", shown[s].type == "Widget" { return false }
                    if let held {
                        if screen[key] == nil, !held.contains(key) { return false }
                    }
                    if let a = screen[key], let b = file[key] {
                        if Self.sameButForRounding(a, b) { return false }
                        if key == "/V", shown[s].type == "Widget", shown[s].widgetFieldType == .choice,
                           choiceHolds(shown[s].widgetStringValue ?? "", fieldNamed: read[r].fieldName) { return false }
                    }
                    if screen[key] == nil, Self.addedBySaving.contains(key) { return false }
                    if Self.writtenByTheBridge[shown[s].type ?? ""]?.contains(key) == true { return true }
                    return copied.map { $0[key] == screen[key] } ?? true
                }
                if let key = lost.first {
                    let what = "\(shown[s].type ?? "?") \(s + 1) has \(key) \(file[key] ?? "none") "
                        + "instead of \(screen[key] ?? "none")" + (lost.count > 1 ? " (and \(lost.dropFirst().joined(separator: " ")))" : "")
                    if s < planned.annotations.count, case .unchanged = planned.annotations[s].correspondence {
                        misread.append((index, s, what))
                    } else {
                        throw Unmatched.readBack(page: index, what)
                    }
                }
            }
        }
        return misread
    }

    /// A checkbox or a radio button.
    private static func isButton(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Widget" && annotation.widgetFieldType == .button
            && [.checkBoxControl, .radioButtonControl].contains(annotation.widgetControlType)
    }

    /// Keys the bridge writes itself, by subtype, in annotations it takes from the copy
    /// (see `writeTextBoxFonts`).
    private static let writtenByTheBridge: [String: Set<String>] = ["FreeText": ["/DA"]]

    /// Keys a saved annotation may have that it didn't have in memory.
    private static let addedBySaving: Set<String> = ["/NM", "/CreationDate", "/Type", "/AP", "/AAPL:AKExtras", "/F"]

    // MARK: Pairing

    /// A widget's field name. (PDFKit's `fieldName` reads /T, which in other annotations
    /// is their author.)
    static func fieldName(of annotation: PDFAnnotation) -> String? {
        annotation.type == "Widget" ? annotation.fieldName : nil
    }

    /// Pairs a page's annotations in a file (`file`, their subtypes in /Annots order) with
    /// PDFKit's list of them (`listed`): in order, the same subtypes, but that a popup may
    /// be missing on either side (PDFKit writes popups for notes that have none in memory,
    /// and leaves out some it lists). nil if they can't be paired so.
    static func align(_ file: [String?], _ listed: [String?]) -> [(file: Int?, listed: Int?)]? {
        var pairs: [(file: Int?, listed: Int?)] = []
        var i = 0, k = 0
        while i < file.count || k < listed.count {
            if i < file.count, k < listed.count, file[i] == listed[k] {
                pairs.append((i, k)); i += 1; k += 1
            } else if i < file.count, file[i] == "Popup" {
                pairs.append((i, nil)); i += 1
            } else if k < listed.count, listed[k] == "Popup" {
                pairs.append((nil, k)); k += 1
            } else {
                return nil
            }
        }
        return pairs
    }

    // MARK: Fingerprints

    /// Everything PDFKit holds of an annotation, as text by key: two fingerprints differ
    /// when anything that would be saved does. Values are described by their contents,
    /// never by their address in memory; `comparable` ones also leave out what can only
    /// differ between two documents (other annotations and pages are told by their kind and
    /// place, numbers are rounded as a file rounds them).
    static func fingerprint(_ annotation: PDFAnnotation, comparable: Bool = false) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in annotation.annotationKeyValues {
            let key = "\(key)"
            // (A field's default, /DV, isn't edited; PDFKit makes one up of the value it reads.)
            if comparable, ["/P", "/Popup", "/Parent", "/AAPL:AKExtras", "/AP", "/DV"].contains(key) { continue }
            result[key] = describe(value, comparable: comparable)
        }
        if annotation.type == "Widget", [.text, .choice].contains(annotation.widgetFieldType), let shown = annotation.widgetStringValue {
            // What it shows: a value set through another widget of the field reaches this
            // one's keys only when it's asked for.
            // (No value and an empty one are shown alike.)
            result["/V"] = shown.isEmpty ? nil : describe(shown, comparable: comparable)
            // PDFKit holds a choice as the value it stands for until something asks for it, and
            // as the text it's shown as from then on: the value either way.
            if annotation.widgetFieldType == .choice, let texts = annotation.choices, let values = annotation.values,
               texts.count == values.count, !values.contains(shown), let index = texts.firstIndex(of: shown) {
                result["/V"] = describe(values[index], comparable: comparable)
            }
        }
        return result
    }

    /// Whether two descriptions differ only in their numbers, and those by less than a
    /// hundredth (PDFKit rounds what it writes: 215.4365 shown, 215.436 written).
    static func sameButForRounding(_ a: String, _ b: String) -> Bool {
        let number = try! NSRegularExpression(pattern: "-?[0-9]+(\\.[0-9]+)?")
        func split(_ s: String) -> (String, [Double]) {
            let range = NSRange(s.startIndex..., in: s)
            let numbers = number.matches(in: s, range: range).compactMap { Range($0.range, in: s).flatMap { Double(s[$0]) } }
            return (number.stringByReplacingMatches(in: s, range: range, withTemplate: "#"), numbers)
        }
        let (x, y) = (split(a), split(b))
        return x.0 == y.0 && x.1.count == y.1.count && zip(x.1, y.1).allSatisfy { abs($0 - $1) < 0.01 }
    }

    /// The keys whose values differ.
    static func differences(_ a: [String: String], _ b: [String: String]) -> [String] {
        Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted()
    }

    private static func describe(_ value: Any, comparable: Bool, depth: Int = 0) -> String {
        guard depth < 8 else { return "…" }
        func number(_ x: CGFloat) -> String { comparable ? String(format: "%.3f", Double(x)) : "\(x)" }
        func describe(_ value: Any) -> String { Self.describe(value, comparable: comparable, depth: depth + 1) }
        switch value {
        case let string as String:
            return "(\(string))"
        case let number as NSNumber:
            guard comparable, CFNumberIsFloatType(number) else { return number.stringValue }
            return String(format: "%.3f", number.doubleValue)
        case let date as Date:
            // Files keep whole seconds (7.9.4).
            return "D\(Int(date.timeIntervalSince1970.rounded(.down)))"
        case let data as Data:
            return "<\(data.count) \(data.hashValue)>"
        case let annotation as PDFAnnotation:
            return comparable ? "A(\(annotation.type ?? ""))" : "A\(UInt(bitPattern: ObjectIdentifier(annotation).hashValue))"
        case let page as PDFPage:
            return comparable ? "P\(page.document?.index(for: page) ?? -1)" : "P\(UInt(bitPattern: ObjectIdentifier(page).hashValue))"
        case let color as KitColor:
            return "C" + colorComponents(color).map(number).joined(separator: " ")
        case let border as PDFBorder:
            return "B\(border.style.rawValue) \(number(border.lineWidth)) \(describe(border.dashPattern ?? []))"
        case let mk as PDFAppearanceCharacteristics:
            return "MK" + [describe(mk.controlType.rawValue), mk.backgroundColor.map { describe($0) } ?? "-",
                           mk.borderColor.map { describe($0) } ?? "-", "\(mk.rotation)",
                           describe(mk.caption ?? ""), describe(mk.rolloverCaption ?? ""),
                           describe(mk.downCaption ?? "")].joined(separator: " ")
        case let destination as PDFDestination:
            return "Dest(\(destination.page.map { describe($0) } ?? "-") \(number(destination.point.x)) \(number(destination.point.y)) \(destination.zoom))"
        case let action as PDFActionURL:
            return "URL(\(action.url?.absoluteString ?? ""))"
        case let action as PDFActionGoTo:
            // PDFKit declares it never nil, but it is once the page it names is taken out:
            // read as that, Swift stops the app.
            return "GoTo" + ((action.value(forKey: "destination") as? PDFDestination).map { describe($0) } ?? "(nowhere)")
        case let action as PDFActionNamed:
            return "Named(\(action.name.rawValue))"
        case let action as PDFActionRemoteGoTo:
            return "GoToR(\(action.url) \(action.pageIndex) \(action.point))"
        case let action as PDFActionResetForm:
            return "Reset(\(action.fields ?? []) \(action.fieldsIncludedAreCleared))"
        case let action as PDFAction:
            return "Action(\(action.type))"
        case let path as KitBezierPath:
            // Ink strokes: every point of the path.
            return "Path(" + pathElements(path).map { element in
                element.map { "\(number($0.x)) \(number($0.y))" }.joined(separator: " ")
            }.joined(separator: ",") + ")"
        case let value as NSValue:
            let type = String(cString: value.objCType)
            if type.contains("Rect") {
                let r = value.kitRect
                return "R(\(number(r.minX)) \(number(r.minY)) \(number(r.width)) \(number(r.height)))"
            }
            if type.contains("Point") {
                let p = value.kitPoint
                return "Pt(\(number(p.x)) \(number(p.y)))"
            }
            return "V(\(value))"
        case let array as [Any]:
            return "[" + array.map { describe($0) }.joined(separator: " ") + "]"
        case let dictionary as [AnyHashable: Any]:
            return "<<" + dictionary.map { "\($0.key)=\(describe($0.value))" }.sorted()
                .joined(separator: " ") + ">>"
        default:
            // Nothing else is known to be in an annotation's keys; its type at least (an
            // edit to it is still saved: edits are recorded, see `EditStamp`).
            return "?\(type(of: value))"
        }
    }

    private static func colorComponents(_ color: KitColor) -> [CGFloat] {
        #if canImport(AppKit)
        guard let c = color.usingColorSpace(.sRGB) else { return [] }
        return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return [] }
        return [r, g, b, a]
        #endif
    }
}

#if canImport(AppKit)
import AppKit
typealias KitColor = NSColor
typealias KitBezierPath = NSBezierPath
typealias KitFont = NSFont

extension NSBezierPath {
    func addLineSegment(to point: CGPoint) { line(to: point) }
}

extension NSValue {
    var kitRect: CGRect { rectValue }
    var kitPoint: CGPoint { pointValue }
    convenience init(kitPoint: CGPoint) { self.init(point: kitPoint) }
}

/// A path's elements, each as its points (a closing element has none).
func pathElements(_ path: NSBezierPath) -> [[CGPoint]] {
    var points = [CGPoint](repeating: .zero, count: 3)
    return (0..<path.elementCount).map { index in
        // By raw value: move, line, cubic curve, close, quadratic curve (macOS 14).
        switch path.element(at: index, associatedPoints: &points).rawValue {
        case 0, 1: return [points[0]]
        case 2: return Array(points[0..<3])
        case 4: return Array(points[0..<2])
        default: return []
        }
    }
}
#else
import UIKit
typealias KitColor = UIColor
typealias KitBezierPath = UIBezierPath
typealias KitFont = UIFont

extension UIBezierPath {
    func addLineSegment(to point: CGPoint) { addLine(to: point) }
}

extension NSValue {
    var kitRect: CGRect { cgRectValue }
    var kitPoint: CGPoint { cgPointValue }
    convenience init(kitPoint: CGPoint) { self.init(cgPoint: kitPoint) }
}

/// A path's elements, each as its points (a closing element has none).
func pathElements(_ path: UIBezierPath) -> [[CGPoint]] {
    var elements: [[CGPoint]] = []
    path.cgPath.applyWithBlock { element in
        let e = element.pointee
        switch e.type {
        case .moveToPoint, .addLineToPoint: elements.append([e.points[0]])
        case .addQuadCurveToPoint: elements.append([e.points[0], e.points[1]])
        case .addCurveToPoint: elements.append([e.points[0], e.points[1], e.points[2]])
        default: elements.append([])
        }
    }
    return elements
}
#endif
