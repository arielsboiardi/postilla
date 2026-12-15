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
/// - Opening: each PDFKit page and annotation is matched to its object in the file
///   (PDFKit lists a page's annotations in /Annots order; each pair must agree on its
///   subtype, /Rect and /NM). Distinct-subtype entries PDFKit omits are kept by Palimpsest.
///   Ambiguous matches and direct entries are refused.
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
    /// File annotations PDFKit doesn't list; retained unchanged when the page is saved.
    private var unlistedAnnotations: [ObjectIdentifier: [ObjectID]] = [:]
    /// Pages a save took out, which the file keeps outside its page tree: one that comes
    /// back (its deletion undone) is the file's page again, with its annotations (theirs
    /// stay in `annotations`).
    private var takenOut: [ObjectIdentifier: (page: PDFPage, id: ObjectID)] = [:]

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
        try match(document)
    }

    /// The document's pages and annotations as PDFKit lists them now, each with what it is
    /// in the file.
    struct Plan {
        struct Page {
            var id: ObjectID?
            /// `owned`: a stand-in of the store's.
            var annotations: [(type: String?, correspondence: AnnotationCorrespondence, owned: Bool)]
            var preservedAnnotations: [ObjectID]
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
                if let known = annotations[ObjectIdentifier(annotation)], annotation.editVersion != known.version {
                    edited.insert(ObjectIdentifier(annotation))
                }
            }
        }
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] {
                guard let known = annotations[ObjectIdentifier(annotation)], known.annotation === annotation else { continue }
                let isEdited = edited.contains(ObjectIdentifier(annotation))
                // /P is where the annotation is, which PDFKit sets when it's put (back) on
                // its page: not an edit.
                let differing = Self.differences(known.fingerprint, Self.fingerprint(annotation))
                    .filter { $0 != "/P" && !options.ignoredChanges(annotation).contains($0) }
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
                id: known?.page === page ? known?.id : page.flatMap { takenOut[ObjectIdentifier($0)]?.id },
                annotations: (page?.annotations ?? []).map { annotation in
                    // The store's: kept as the store has it.
                    if let standIn = annotation as? StoreAnnotation { return (annotation.type, .unchanged(standIn.objectID), true) }
                    guard let original = annotations[ObjectIdentifier(annotation)], original.annotation === annotation else {
                        return (annotation.type, .new, false)
                    }
                    let isChanged = changed.contains(ObjectIdentifier(annotation))
                        || Self.fieldName(of: annotation).map(changedFields.contains) == true
                    return (annotation.type, isChanged ? .changed(original.id) : .unchanged(original.id), false)
                },
                preservedAnnotations: page.flatMap { unlistedAnnotations[ObjectIdentifier($0)] } ?? []
            )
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
        try document.adoptEdits(from: edited, pages: Self.correspondences(plan, copy: edited, original: document))
        try Self.writeTextBoxFonts(of: pdf, plan: plan, into: document)
        return document
    }

    /// What saving `document` would write, as a Palimpsest document, without saving: to
    /// take pages from (a new file of some of them, say) with the store's annotations as
    /// the store has them and the rest as PDFKit does. Throws when it can't be made.
    public func currentDocument(of document: PDFDocument) throws -> Palimpsest.Document {
        let plan = plan(for: document, reporting: false)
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
    static func defaultAppearance(of annotation: PDFAnnotation) -> String? {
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
                default:
                    result[position] = .new
                }
            }
            return PageCorrespondence(page: planned.id, annotations: result.map { $0 ?? .new },
                                      preservedAnnotations: planned.preservedAnnotations)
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

    /// The document was saved as `saved` (by this bridge or by PDFKit): later saves build
    /// on it. Throws when it can't be matched, and the bridge is not to be used again.
    public func didSave(_ saved: Data, document: PDFDocument) throws {
        data = saved
        try store?.didSave(saved)
        try match(document)
    }

    private func match(_ pdf: PDFDocument) throws {
        let before = (pages: pages, annotations: annotations, unlistedAnnotations: unlistedAnnotations)
        pages = [:]
        annotations = [:]
        unlistedAnnotations = [:]
        let file = try store?.document ?? Palimpsest.Document(data: data)
        if file.isEncrypted { throw Unmatched.encrypted }
        let ids = try file.pageIDs
        guard ids.count == pdf.pageCount else { throw Unmatched.pageCount(file: ids.count, pdfKit: pdf.pageCount) }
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
            // Direct entries have no indirect object identity. PDFKit may list them, so
            // don't pair them with unrelated references or treat them as new annotations.
            let entries = file.value("Annots", in: try filePage.dictionary)?.arrayValue?.count ?? 0
            guard entries == allIDs.count else { throw Unmatched.annotations(page: index) }
            let types = annotationIDs.map { file.object($0).dictionaryValue?.name("Subtype")?.string }
            guard let pairs = Self.alignPreservingUnlisted(types, listed.map(\.type)) else {
                throw Unmatched.annotations(page: index)
            }
            for (position, listedIndex) in pairs {
                if let position, let listedIndex {
                    let annotation = listed[listedIndex]
                    let id = annotationIDs[position]
                    // Order and subtype pair them; their place and name must agree too.
                    let d = file.object(id).dictionaryValue
                    let rect = d?["Rect"].flatMap { file.resolve($0).rectValue }?.standardized
                    let name = d?["NM"].flatMap { file.resolve($0).textValue }
                    if let rect, !Self.sameplace(annotation, rect) {
                        throw Unmatched.annotation(page: index, "\(annotation.type ?? "annotation") at \(annotation.bounds)")
                    }
                    if let name, let theirs = annotation.value(forAnnotationKey: .name) as? String, theirs != name {
                        throw Unmatched.annotation(page: index, "\(annotation.type ?? "annotation") \(theirs)")
                    }
                    annotations[ObjectIdentifier(annotation)] = Known(annotation: annotation, id: id,
                                                                      version: annotation.editVersion,
                                                                      fingerprint: Self.fingerprint(annotation))
                } else if let position {
                    let id = annotationIDs[position]
                    if file.object(id).dictionaryValue?.name("Subtype") == "Popup" {
                        // Popups belonging to a listed annotation follow that annotation's
                        // deletion. Other popups remain file-owned, even if their parent
                        // is absent from the page's annotation list.
                        if let parent = file.object(id).dictionaryValue?.reference("Parent"),
                           allIDs.contains(where: { $0 == parent }) {
                            continue
                        }
                    }
                    unlistedAnnotations[ObjectIdentifier(page), default: []].append(id)
                }
            }
        }
        // Pages taken out: kept in the file outside the tree, but for those with form
        // fields, which leave the form.
        let shown = Set((0..<pdf.pageCount).compactMap { pdf.page(at: $0).map(ObjectIdentifier.init) })
        for (key, old) in before.pages where !shown.contains(key) {
            let hasWidgets = (try? Palimpsest.Page(document: file, id: old.id).annotations.contains { $0.subtype == "Widget" }) ?? true
            if file.isTakenOutPage(old.id), !hasWidgets {
                takenOut[key] = (old.page, old.id)
                unlistedAnnotations[key] = before.unlistedAnnotations[key]
            }
        }
        for key in shown { takenOut[key] = nil }
        takenOut = takenOut.filter { file.isTakenOutPage($0.value.id) }
        for (key, known) in before.annotations {
            if let page = known.annotation.page, takenOut[ObjectIdentifier(page)] != nil { annotations[key] = known }
        }
        // Reading may have needed a repair, which no update can be added to.
        if file.file?.wasRepaired == true { throw Unmatched.damaged }
    }

    /// Whether `annotation` is where `rect` (its /Rect in the file) says. PDFKit shows
    /// the icons of notes (and of attachments and sounds) 24 points wide, at their top left
    /// corner.
    private static func sameplace(_ annotation: PDFAnnotation, _ rect: CGRect) -> Bool {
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
                let lost = Self.differences(screen, file).filter { key in
                    if ignored.contains(key) { return false }
                    if let a = screen[key], let b = file[key], Self.sameButForRounding(a, b) { return false }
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
    private static func fieldName(of annotation: PDFAnnotation) -> String? {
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

    /// Like `align`, but permits a file-only non-popup annotation when its subtype cannot
    /// belong to any PDFKit-listed annotation. Ambiguous same-subtype omissions still fail.
    static func alignPreservingUnlisted(_ file: [String?], _ listed: [String?]) -> [(file: Int?, listed: Int?)]? {
        var pairs: [(file: Int?, listed: Int?)] = []
        var i = 0, k = 0
        while i < file.count || k < listed.count {
            if i < file.count, k < listed.count, file[i] == listed[k] {
                pairs.append((i, k)); i += 1; k += 1
            } else if i < file.count, file[i] == "Popup" {
                pairs.append((i, nil)); i += 1
            } else if k < listed.count, listed[k] == "Popup" {
                pairs.append((nil, k)); k += 1
            } else if i < file.count, k == listed.count {
                guard !listed.contains(file[i]) else { return nil }
                pairs.append((i, nil)); i += 1
            } else if i < file.count, k < listed.count,
                      !listed.contains(file[i]),
                      file.dropFirst(i + 1).contains(listed[k]) {
                pairs.append((i, nil)); i += 1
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
            if comparable, ["/P", "/Popup", "/Parent", "/AAPL:AKExtras", "/AP"].contains(key) { continue }
            result[key] = describe(value, comparable: comparable)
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
            return "GoTo" + describe(action.destination)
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

extension NSBezierPath {
    func addLineSegment(to point: CGPoint) { line(to: point) }
}

extension NSValue {
    var kitRect: CGRect { rectValue }
    var kitPoint: CGPoint { pointValue }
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

extension UIBezierPath {
    func addLineSegment(to point: CGPoint) { addLine(to: point) }
}

extension NSValue {
    var kitRect: CGRect { cgRectValue }
    var kitPoint: CGPoint { cgPointValue }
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
