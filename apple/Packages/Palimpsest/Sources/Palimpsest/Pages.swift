// SPDX-License-Identifier: GPL-3.0-or-later
//
// The page tree (ISO 32000-2, 7.7.3).

import CoreGraphics
import Foundation

/// Page attributes a page may inherit from its ancestors (7.7.3.4).
let inheritableKeys: [PDFName] = ["Resources", "MediaBox", "CropBox", "Rotate"]

extension Document {
    /// The catalog's dictionary.
    public var catalog: PDFDictionary {
        get throws {
            guard let id = catalogID, let d = object(id).dictionaryValue else {
                throw PalimpsestError.malformed("no catalog")
            }
            return d
        }
    }

    /// The root of the page tree.
    public var pageTreeRoot: ObjectID {
        get throws {
            guard let id = try catalog.reference("Pages"), object(id).dictionaryValue != nil else {
                throw PalimpsestError.malformed("no page tree")
            }
            return id
        }
    }

    /// The pages, in order: the leaves of the page tree.
    public var pageIDs: [ObjectID] {
        get throws {
            if let cached = cachedPageIDs { return cached }
            var pages: [ObjectID] = []
            var seen = Set<Int>()
            func walk(_ id: ObjectID, depth: Int) {
                guard depth < 64, !seen.contains(id.number), let node = object(id).dictionaryValue else { return }
                seen.insert(id.number)
                let kids = resolve(node["Kids"] ?? .null).arrayValue
                if node.name("Type") == "Page" || (kids == nil && node.name("Type") != "Pages") {
                    pages.append(reference(to: id.number))
                    return
                }
                for kid in kids ?? [] {
                    if let kidID = kid.referenceValue { walk(kidID, depth: depth + 1) }
                }
            }
            walk(try pageTreeRoot, depth: 0)
            cachedPageIDs = pages
            return pages
        }
    }

    public var pageCount: Int { get throws { try pageIDs.count } }

    public func page(at index: Int) throws -> Page {
        let ids = try pageIDs
        guard ids.indices.contains(index) else { throw PalimpsestError.noSuchPage(index) }
        return Page(document: self, id: ids[index])
    }

    public var pages: [Page] { get throws { try pageIDs.map { Page(document: self, id: $0) } } }

    /// The index of the page `id`, if it's one of the document's pages.
    public func pageIndex(of id: ObjectID) throws -> Int? {
        try pageIDs.firstIndex { $0.number == id.number }
    }
}

/// One page of a document.
public struct Page {
    public let document: Document
    public let id: ObjectID

    public init(document: Document, id: ObjectID) {
        self.document = document
        self.id = id
    }

    /// The page object's dictionary, as changed so far.
    public var dictionary: PDFDictionary {
        get throws {
            guard let d = document.object(id).dictionaryValue else { throw PalimpsestError.badObject(id, "not a page") }
            return d
        }
    }

    /// An inheritable attribute (7.7.3.4): the page's own, or its nearest ancestor's.
    /// Resolved.
    public func inherited(_ key: PDFName) throws -> PDFObject? {
        var node = try dictionary
        for _ in 0..<64 {
            if let value = document.value(key, in: node) { return value }
            guard let parent = node.reference("Parent"), let d = document.object(parent).dictionaryValue else { return nil }
            node = d
        }
        return nil
    }

    /// /MediaBox (default US Letter, as readers assume).
    public var mediaBox: CGRect {
        get throws { try inherited("MediaBox")?.rectValue ?? CGRect(x: 0, y: 0, width: 612, height: 792) }
    }

    /// /CropBox, or the media box.
    public var cropBox: CGRect {
        get throws { try inherited("CropBox")?.rectValue?.intersection(try mediaBox) ?? (try mediaBox) }
    }

    /// /Rotate, normalized to 0, 90, 180 or 270.
    public var rotation: Int {
        get throws { ((try inherited("Rotate")?.integerValue ?? 0) % 360 + 360) % 360 / 90 * 90 }
    }

    /// The page's annotations, in /Annots order (/Annots may be an indirect array).
    /// Entries that aren't references are skipped.
    public var annotationIDs: [ObjectID] {
        get throws {
            let d = try dictionary
            return (document.value("Annots", in: d)?.arrayValue ?? []).compactMap(\.referenceValue)
        }
    }

    public var annotations: [Annotation] {
        get throws { try annotationIDs.map(annotation) }
    }

    public func annotation(_ id: ObjectID) throws -> Annotation {
        guard let d = document.object(id).dictionaryValue else { throw PalimpsestError.badObject(id, "not an annotation") }
        return Annotation(id: id, dictionary: d)
    }

    /// Replaces the page's annotation references with `ids`, keeping direct entries where
    /// they were relative to the references that remain.
    func setAnnotationIDs(_ ids: [ObjectID]) throws {
        var page = try dictionary
        let current = page["Annots"]
        let entries = document.resolve(current ?? .null).arrayValue ?? []
        let retained = Set(ids)
        var directBefore: [ObjectID: [PDFObject]] = [:]
        var pending: [PDFObject] = []
        for entry in entries {
            if let id = entry.referenceValue {
                if retained.contains(id) {
                    directBefore[id, default: []].append(contentsOf: pending)
                    pending.removeAll(keepingCapacity: true)
                }
            } else {
                pending.append(entry)
            }
        }
        var rebuilt: [PDFObject] = []
        for id in ids {
            rebuilt.append(contentsOf: directBefore.removeValue(forKey: id) ?? [])
            rebuilt.append(.reference(id))
        }
        rebuilt.append(contentsOf: pending)
        let array = PDFObject.array(rebuilt)
        if case .reference(let arrayID)? = current, document.object(arrayID).arrayValue != nil {
            document.set(arrayID, to: array)
        } else {
            page["Annots"] = ids.isEmpty && entries.isEmpty ? nil : array
            document.set(id, to: .dictionary(page))
        }
    }
}
