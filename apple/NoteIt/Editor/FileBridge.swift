import Foundation
import OSLog
import Palimpsest
import PDFKit

/// Saves a document opened from a file as an incremental update of that file (ISO 32000-2,
/// 7.5.6): the file's bytes stay as they were, and what changed is added at its end. What
/// NoteIt didn't change (annotations, form fields' drawings, the file's structure,
/// signatures) is never written anew, so PDFKit can't damage it.
///
/// - Opening: each PDFKit page and annotation is matched to its object in the file (PDFKit
///   lists a page's annotations in /Annots order), and a fingerprint of each annotation is
///   kept.
/// - Saving: PDFKit writes the document as it does today (`ReplaceLinks.standardData`);
///   from that copy Palimpsest takes only what changed (`Document.adoptEdits`): pages
///   added, removed, moved or rotated, annotations whose fingerprint differs, new ones.
///
/// Anything Palimpsest refuses (an encrypted file, a file whose annotations PDFKit
/// doesn't list as the file has them, a button state with no drawing) throws: the caller
/// then saves PDFKit's copy, as before.
final class FileBridge {
    static let log = Logger(subsystem: "NoteIt", category: "Save")

    /// The file's bytes, as read or last saved.
    private(set) var data: Data
    /// PDFKit's pages and annotations read from the file, with their objects. The PDFKit
    /// objects are held, so none is freed and its address taken by a new one.
    private var pages: [ObjectIdentifier: (page: PDFPage, id: ObjectID)] = [:]
    private var annotations: [ObjectIdentifier: (annotation: PDFAnnotation, id: ObjectID, fingerprint: String)] = [:]

    enum Unmatched: LocalizedError {
        case encrypted, pageCount(file: Int, pdfKit: Int), annotations(page: Int)
        var errorDescription: String? {
            switch self {
            case .encrypted: return "the file is encrypted"
            case .pageCount(let file, let pdfKit): return "the file has \(file) pages, PDFKit \(pdfKit)"
            case .annotations(let page): return "PDFKit doesn't list page \(page + 1)'s annotations as the file has them"
            }
        }
    }

    /// Matches `document` (PDFKit's, just opened from `data`) to the file. Throws when it
    /// can't be matched object for object.
    init(data: Data, document: PDFDocument) throws {
        self.data = data
        try match(document)
    }

    /// The document's pages and annotations as PDFKit lists them now, each with what it is
    /// in the file.
    struct Plan {
        struct Page {
            var id: ObjectID?
            var annotations: [(type: String?, correspondence: AnnotationCorrespondence)]
        }
        var pages: [Page]
    }

    /// What changed since the file was read or saved. Widgets of a field count as changed
    /// together (choosing a radio button turns its siblings off).
    func plan(for document: PDFDocument) -> Plan {
        var changedFields = Set<String>()
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] {
                if let known = annotations[ObjectIdentifier(annotation)], known.annotation === annotation,
                   known.fingerprint != Self.fingerprint(annotation), let name = Self.fieldName(of: annotation) {
                    changedFields.insert(name)
                }
            }
        }
        return Plan(pages: (0..<document.pageCount).map { index in
            let page = document.page(at: index)
            let known = page.flatMap { pages[ObjectIdentifier($0)] }
            return Plan.Page(
                id: known?.page === page ? known?.id : nil,
                annotations: (page?.annotations ?? []).map { annotation in
                    guard let original = annotations[ObjectIdentifier(annotation)], original.annotation === annotation else {
                        return (annotation.type, .new)
                    }
                    let changed = original.fingerprint != Self.fingerprint(annotation)
                        || Self.fieldName(of: annotation).map(changedFields.contains) == true
                    return (annotation.type, changed ? .changed(original.id) : .unchanged(original.id))
                })
        })
    }

    /// The file with `plan`'s changes, taken from `copy` (PDFKit's save of the document),
    /// added as an incremental update; the file as it is when nothing changed.
    func savedData(plan: Plan, copy: Data) throws -> Data {
        let edited = try Palimpsest.Document(data: copy)
        let document = try Palimpsest.Document(data: data)
        try document.adoptEdits(from: edited, pages: Self.correspondences(plan, copy: edited, original: document))
        guard document.hasChanges else { return data }
        document.setModificationDate(Date())
        return try document.savedData()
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
                    result[position] = planned.annotations[plannedIndex].correspondence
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
            return PageCorrespondence(page: planned.id, annotations: result.map { $0 ?? .new })
        }
    }

    /// `document` as a file: with a bridge, the file it was read from with the changes
    /// added at its end; else, or if Palimpsest refuses, PDFKit's copy, written anew
    /// (`incremental` false). nil if PDFKit can't write it.
    static func fileData(of document: PDFDocument, bridge: FileBridge?) -> (data: Data, incremental: Bool)? {
        // Which annotations changed is read before PDFKit writes its copy, which touches
        // links (`LinkTargets.keepDestinations`).
        let plan = bridge?.plan(for: document)
        guard let copy = ReplaceLinks.standardData(of: document) else { return nil }
        guard let bridge, let plan else { return (copy, false) }
        do {
            let data = try bridge.savedData(plan: plan, copy: copy)
            log.info("Saved \(data.count - bridge.data.count) bytes as an update of a \(bridge.data.count)-byte file")
            return (data, true)
        } catch {
            log.notice("Saving the whole file: \(String(describing: error), privacy: .public)")
            return (copy, false)
        }
    }

    /// The document was saved as `saved` (by this bridge or by PDFKit): later saves build
    /// on it. Throws when it can't be matched, and the bridge is not to be used again.
    func didSave(_ saved: Data, document: PDFDocument) throws {
        data = saved
        try match(document)
    }

    private func match(_ pdf: PDFDocument) throws {
        pages = [:]
        annotations = [:]
        let file = try Palimpsest.Document(data: data)
        if file.isEncrypted { throw Unmatched.encrypted }
        let ids = try file.pageIDs
        guard ids.count == pdf.pageCount else { throw Unmatched.pageCount(file: ids.count, pdfKit: pdf.pageCount) }
        for (index, id) in ids.enumerated() {
            guard let page = pdf.page(at: index) else { throw Unmatched.pageCount(file: ids.count, pdfKit: index) }
            pages[ObjectIdentifier(page)] = (page, id)
            let filePage = Palimpsest.Page(document: file, id: id)
            let annotationIDs = try filePage.annotationIDs
            let listed = page.annotations
            // Every entry of /Annots must be a reference PDFKit lists, in order; but for
            // popups of notes on the page (PDFKit doesn't list a popup it wrote itself for
            // a note made in this session).
            let entries = file.value("Annots", in: try filePage.dictionary)?.arrayValue?.count ?? 0
            guard entries == annotationIDs.count else { throw Unmatched.annotations(page: index) }
            let types = annotationIDs.map { file.object($0).dictionaryValue?.name("Subtype")?.string }
            guard let pairs = Self.align(types, listed.map(\.type)) else { throw Unmatched.annotations(page: index) }
            for (position, listedIndex) in pairs {
                if let position, let listedIndex {
                    let annotation = listed[listedIndex]
                    annotations[ObjectIdentifier(annotation)] = (annotation, annotationIDs[position], Self.fingerprint(annotation))
                } else if let position {
                    // A popup in the file PDFKit doesn't list: it must belong to a note here.
                    guard let parent = file.object(annotationIDs[position]).dictionaryValue?.reference("Parent"),
                          annotationIDs.contains(where: { $0.number == parent.number }) else {
                        throw Unmatched.annotations(page: index)
                    }
                }
            }
        }
    }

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

    // MARK: Fingerprints

    /// Everything PDFKit holds of an annotation, as text: two fingerprints differ when
    /// anything that would be saved does. Values are described by their contents, never
    /// by their address in memory.
    static func fingerprint(_ annotation: PDFAnnotation) -> String {
        annotation.annotationKeyValues.map { "\($0.key)=\(describe($0.value))" }.sorted().joined(separator: "|")
    }

    private static func describe(_ value: Any, depth: Int = 0) -> String {
        guard depth < 8 else { return "…" }
        switch value {
        case let string as String:
            return "(\(string))"
        case let number as NSNumber:
            return number.stringValue
        case let date as Date:
            return "D\(date.timeIntervalSince1970)"
        case let data as Data:
            return "<\(data.count) \(data.hashValue)>"
        case let annotation as PDFAnnotation:
            return "A\(UInt(bitPattern: ObjectIdentifier(annotation).hashValue))"
        case let page as PDFPage:
            return "P\(UInt(bitPattern: ObjectIdentifier(page).hashValue))"
        case let color as PlatformColor:
            return "C" + colorComponents(color)
        case let border as PDFBorder:
            return "B\(border.style.rawValue) \(border.lineWidth) \(describe(border.dashPattern ?? [], depth: depth + 1))"
        case let mk as PDFAppearanceCharacteristics:
            return "MK" + [describe(mk.controlType.rawValue), mk.backgroundColor.map { describe($0) } ?? "-",
                           mk.borderColor.map { describe($0) } ?? "-", "\(mk.rotation)",
                           describe(mk.caption ?? ""), describe(mk.rolloverCaption ?? ""),
                           describe(mk.downCaption ?? "")].joined(separator: " ")
        case let destination as PDFDestination:
            return "Dest(\(destination.page.map { describe($0) } ?? "-") \(destination.point) \(destination.zoom))"
        case let action as PDFActionURL:
            return "URL(\(action.url?.absoluteString ?? ""))"
        case let action as PDFActionGoTo:
            return "GoTo" + describe(action.destination, depth: depth + 1)
        case let action as PDFActionNamed:
            return "Named(\(action.name.rawValue))"
        case let action as PDFActionRemoteGoTo:
            return "GoToR(\(action.url) \(action.pageIndex) \(action.point))"
        case let action as PDFActionResetForm:
            return "Reset(\(action.fields ?? []) \(action.fieldsIncludedAreCleared))"
        case let action as PDFAction:
            return "Action(\(action.type))"
        case let value as NSValue:
            return "V(\(value))"
        case let array as [Any]:
            return "[" + array.map { describe($0, depth: depth + 1) }.joined(separator: " ") + "]"
        case let dictionary as [AnyHashable: Any]:
            return "<<" + dictionary.map { "\($0.key)=\(describe($0.value, depth: depth + 1))" }.sorted()
                .joined(separator: " ") + ">>"
        default:
            // Nothing else is known to be in an annotation's keys; its type at least.
            return "?\(type(of: value))"
        }
    }

    private static func colorComponents(_ color: PlatformColor) -> String {
        #if os(macOS)
        guard let c = color.usingColorSpace(.sRGB) else { return color.description }
        return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { "\($0)" }.joined(separator: " ")
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color.description }
        return [r, g, b, a].map { "\($0)" }.joined(separator: " ")
        #endif
    }
}
