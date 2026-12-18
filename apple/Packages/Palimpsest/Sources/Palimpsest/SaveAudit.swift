// SPDX-License-Identifier: GPL-3.0-or-later
//
// Checks a saved file for what a save shouldn't do, whoever made the save: the rules
// every save must keep, so that tests (and debug builds of an app) can check every
// save, not only what a test thinks of.

import Foundation

/// What's wrong with a save: `problems(saved:previous:)` reads a file as an incremental
/// update of `previous` (or, without one, as a whole new file) and reports
///
/// - an update that changes the earlier bytes, or a file that needs repair to be read;
/// - objects the save wrote that nothing in the file uses, objects it wrote again as they
///   were, and streams it wrote twice (or that the file already has);
/// - in the annotations of the pages the save touched: an /Annots entry that isn't an
///   annotation, a /P that isn't the page listing it, an update's new annotation without /P, a link
///   with both /A and /Dest (12.5.6.5) or that goes nowhere in the file (12.3.2), a /DA that isn't a string (12.7.4.3), a FreeText
///   without /DA (12.5.6.6), an appearance (/AP /N) that is missing a stream, has an empty
///   /BBox or draws nothing;
/// - a page tree whose /Count or /Parent don't agree with its /Kids (7.7.3).
public enum SaveAudit {
    public struct Problem: CustomStringConvertible, Equatable {
        /// The object it's about, if one.
        public let object: Int?
        public let message: String
        public var description: String { object.map { "object \($0): \(message)" } ?? message }
    }

    public static func problems(saved: Data, previous: Data?) -> [Problem] {
        var problems: [Problem] = []
        func report(_ object: Int?, _ message: String) { problems.append(Problem(object: object, message: message)) }

        if let previous, saved.prefix(previous.count) != previous {
            report(nil, "the earlier file's bytes changed")
            return problems
        }
        let file: PDFFile
        do { file = try PDFFile(data: saved) } catch {
            report(nil, "unreadable: \(error)")
            return problems
        }
        if file.wasRepaired { report(nil, "needs repair to be read: \(file.warnings.first ?? "")") }
        let document = Document(file: file)
        let before = previous.flatMap { try? Document(data: $0) }

        // What this save wrote: objects at offsets past the earlier file (all, for a new one).
        let start = previous?.count ?? 0
        var written = Set<Int>()
        for (number, entry) in file.entries {
            switch entry {
            case .inUse(let offset, _) where offset >= start: written.insert(number)
            case .compressed(let stream, _) where previous == nil || (file.entry(stream).map { if case .inUse(let o, _) = $0 { return o >= start } else { return false } } ?? false):
                written.insert(number)
            default: break
            }
        }
        written = written.filter { document.object(ObjectID($0, file.generation(of: $0))).streamValue?.dictionary.name("Type") != "XRef"
            && document.object(ObjectID($0, file.generation(of: $0))).streamValue?.dictionary.name("Type") != "ObjStm" }
        func id(_ number: Int) -> ObjectID { ObjectID(number, file.generation(of: number)) }

        // Reachable from the trailer, and from pages the file had that were taken out of the
        // tree: they stay in it, should they come back.
        var reached = Set<Int>()
        var queue: [PDFObject] = document.trailer.filter { $0.key != "Prev" && $0.key != "XRefStm" }.map(\.value)
        if let before {
            queue += (before.file?.objectNumbers ?? []).map { ObjectID($0, before.generation(of: $0)) }
                .filter { before.object($0).dictionaryValue?.name("Type") == "Page" }.map(PDFObject.reference)
        }
        while let value = queue.popLast() {
            switch value {
            case .reference(let r):
                if reached.insert(r.number).inserted { queue.append(document.object(r)) }
            case .array(let items): queue += items
            case .dictionary(let d): d.forEach { queue.append($0.value) }
            case .stream(let s): s.dictionary.forEach { queue.append($0.value) }
            default: break
            }
        }
        for number in written.sorted() where !reached.contains(number) {
            report(number, "written, but nothing in the file uses it")
        }

        // Written again as it was.
        if let before {
            for number in written.sorted() {
                guard let old = before.file?.entry(number), case .inUse = old, before.file?.generation(of: number) == file.generation(of: number) else { continue }
                if before.object(id(number)) == document.object(id(number)) { report(number, "written again as it was") }
            }
        }

        // Streams written twice, or that the file already had.
        func key(_ s: PDFStream) -> String {
            var d = s.dictionary
            d["Length"] = nil
            return d.map { "\($0.key.string)=\($0.value)" }.sorted().joined(separator: ";") + "#" + s.encodedData.base64EncodedString()
        }
        var streams: [String: Int] = [:]
        if let before {
            let sizes = Set(written.compactMap { document.object(id($0)).streamValue?.encodedData.count })
            // (Not one this save freed.)
            let kept = Set(file.objectNumbers)
            for number in before.file?.objectNumbers ?? [] where !written.contains(number) && kept.contains(number) {
                guard let s = before.object(ObjectID(number, before.generation(of: number))).streamValue, sizes.contains(s.encodedData.count) else { continue }
                streams[key(s)] = number
            }
        }
        // (Drawings may repeat: two annotations that look alike each have their own. What
        // they use, profiles, fonts and pictures, mustn't.)
        for number in written.sorted() {
            guard let s = document.object(id(number)).streamValue, s.dictionary.name("Subtype") != "Form" else { continue }
            let k = key(s)
            if let other = streams[k] { report(number, "the same stream as object \(other)") } else { streams[k] = number }
        }

        // Annotations on the pages the save touched.
        let pageIDs = (try? document.pageIDs) ?? []
        if pageIDs.isEmpty { report(nil, "no pages can be read") }
        let previousNumbers = Set(before?.file?.objectNumbers ?? [])
        let pageNumbers = Set(pageIDs.map(\.number))
        for pageID in pageIDs {
            let page = Page(document: document, id: pageID)
            guard let pageDictionary = try? page.dictionary else { report(pageID.number, "a page that isn't a dictionary"); continue }
            let annotsValue = pageDictionary["Annots"]
            let annotsWritten = written.contains(pageID.number) || annotsValue?.referenceValue.map { written.contains($0.number) } == true
            guard let entries = annotsValue.map({ document.resolve($0) })?.arrayValue else { continue }
            for entry in entries {
                guard let ref = entry.referenceValue else {
                    if annotsWritten { report(pageID.number, "an /Annots entry that isn't a reference to an annotation") }
                    continue
                }
                guard written.contains(ref.number) || annotsWritten && !previousNumbers.contains(ref.number) else { continue }
                guard let a = document.object(ref).dictionaryValue, let subtype = a.name("Subtype") else {
                    report(ref.number, "listed in page \(pageID.number)'s /Annots but not an annotation")
                    continue
                }
                // (/P is optional (12.5.2); an update's new annotations have it, as Postilla
                // writes them, but files written whole may well not.)
                checkAnnotation(a, subtype: subtype, number: ref.number, page: pageID,
                                // (One the file had once comes back as it was.)
                                isNew: before.map { $0.file?.entry(ref.number) == nil } ?? false,
                                pages: pageNumbers, in: document, report: report)
            }
        }

        // The page tree, if the save wrote any of it.
        if let root = try? document.pageTreeRoot,
           written.contains(root.number) || pageIDs.contains(where: { written.contains($0.number) }) {
            var seen = Set<Int>()
            func count(_ node: ObjectID, parent: ObjectID?) -> Int {
                guard seen.insert(node.number).inserted else { report(node.number, "the page tree goes round"); return 0 }
                guard let d = document.object(node).dictionaryValue else { report(node.number, "a page tree node that isn't a dictionary"); return 0 }
                if let parent, d.reference("Parent")?.number != parent.number { report(node.number, "its /Parent isn't the node listing it") }
                if d.name("Type") == "Page" { return 1 }
                let kids = document.value("Kids", in: d)?.arrayValue ?? []
                let total = kids.compactMap(\.referenceValue).reduce(0) { $0 + count($1, parent: node) }
                if d.integer("Count").map(abs) != total { report(node.number, "/Count \(d.integer("Count") ?? -1) for \(total) pages") }
                return total
            }
            _ = count(root, parent: nil)
        }
        return problems
    }

    private static func checkAnnotation(_ a: PDFDictionary, subtype: PDFName, number: Int, page: ObjectID, isNew: Bool,
                                        pages: Set<Int>, in document: Document, report: (Int?, String) -> Void) {
        if let p = a.reference("P"), p.number != page.number { report(number, "/P is object \(p.number), not the page listing it") }
        if isNew, a["P"] == nil, subtype != "Popup" { report(number, "a new \(subtype.string) without /P") }
        if subtype == "Link", a["A"] != nil, a["Dest"] != nil { report(number, "a link with both /A and /Dest") }
        if subtype == "Link" {
            // Where it goes (12.3.2): a page of this file.
            let action = a["A"].flatMap { document.resolve($0).dictionaryValue }
            if let destination = a["Dest"] ?? (action?.name("S") == "GoTo" ? action?["D"] : nil) {
                if let explicit = explicitDestination(destination, in: document) {
                    if let target = explicit.first?.referenceValue, !pages.contains(target.number) {
                        report(number, "a link to object \(target.number), which isn't a page of the file")
                    } else if explicit.first?.referenceValue == nil {
                        report(number, "a link whose destination names no page")
                    }
                } else {
                    report(number, "a link to a named destination the file doesn't have")
                }
            }
        }
        if let da = a["DA"], document.resolve(da).stringValue == nil { report(number, "/DA isn't a string") }
        if subtype == "FreeText", a["DA"] == nil { report(number, "a FreeText without /DA") }
        guard (document.value("Rect", in: a)?.rectValue).map({ $0.width > 0 && $0.height > 0 }) == true else {
            if subtype != "Popup" && subtype != "Link" && subtype != "Widget" { report(number, "no /Rect, or an empty one") }
            return
        }
        // A link or popup draws nothing of its own; PDFKit gives them empty appearances.
        let hidden = (a.integer("F") ?? 0) & 2 != 0 || subtype == "Link" || subtype == "Popup"
        guard !hidden, let ap = a["AP"].map({ document.resolve($0) }), let normal = ap.dictionaryValue?["N"].map({ document.resolve($0) }) else { return }
        var forms: [(PDFStream, String)] = []
        switch normal {
        case .stream(let s): forms = [(s, "")]
        case .dictionary(let states):
            for (state, value) in states {
                guard let s = document.resolve(value).streamValue else { report(number, "/AP /N /\(state.string) isn't a stream"); continue }
                forms.append((s, " /\(state.string)"))
            }
        default:
            report(number, "/AP /N isn't a stream or a dictionary of them")
        }
        // What may draw nothing: a text box with no text, a link, a popup, a field's off state.
        let mayBeEmpty = ["Link", "Popup", "Widget"].contains(subtype)
            || subtype == "FreeText" && (a["Contents"].flatMap { document.resolve($0).textValue } ?? "").isEmpty
        for (s, state) in forms {
            guard let bbox = s.dictionary["BBox"].flatMap({ document.resolve($0).rectValue }), bbox.width > 0, bbox.height > 0 else {
                report(number, "its appearance\(state) has an empty /BBox")
                continue
            }
            guard !mayBeEmpty, s.canDecode, let content = try? s.decodedData() else { continue }
            let text = String(decoding: content, as: UTF8.self).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            if text.allSatisfy({ $0 == "q" || $0 == "Q" }) { report(number, "its appearance\(state) draws nothing") }
        }
    }
}
