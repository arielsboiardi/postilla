// SPDX-License-Identifier: GPL-3.0-or-later
//
// Copying objects between files, and appearance streams made from a page of another PDF
// (ISO 32000-2, 8.10 and 12.5.5).

import CoreGraphics
import CryptoKit
import Foundation

/// Copies objects from one file (or document) into a document: each source object once,
/// under a new number, with the references between them kept.
final class ObjectImporter {
    let source: ObjectSource
    let target: Document
    /// Source object number → its copy.
    private(set) var copies: [Int: ObjectID] = [:]
    /// Source objects that aren't copied: references to them become null, and are left
    /// out of /Kids, /Annots and /Fields arrays.
    var excluded: Set<Int> = []
    private var pending: [(source: Int, copy: ObjectID)] = []
    /// Streams that refer to no other object (colour profiles, embedded fonts, images),
    /// by content: an identical one is copied once, and not at all when the target
    /// already has it (see `reuse(_:)`).
    private var shared: [SHA256.Digest: ObjectID] = [:]

    init(source: ObjectSource, target: Document) {
        self.source = source
        self.target = target
    }

    /// Says that source object `number` is copied as `copy` (made by the caller).
    func map(_ number: Int, to copy: ObjectID) { copies[number] = copy }

    /// The copy of source object `id`, made (and queued for filling in) the first time.
    func copy(of id: ObjectID) -> ObjectID? {
        if let c = copies[id.number] { return c }
        guard !excluded.contains(id.number) else { return nil }
        let value = source.object(id)
        guard !value.isNull else { return nil }
        let key = Self.contentKey(value)
        if let key, let existing = shared[key] {
            copies[id.number] = existing
            return existing
        }
        let new = target.add(.null)
        copies[id.number] = new
        if let key { shared[key] = new }
        pending.append((id.number, new))
        return new
    }

    /// Offers the target's objects `ids` to be used instead of identical copies.
    func reuse(_ ids: [ObjectID]) {
        for id in ids {
            if let key = Self.contentKey(target.object(id)), shared[key] == nil { shared[key] = id }
        }
    }

    /// A stream's content (its dictionary but /Length, in sorted order, and its bytes),
    /// when it refers to no other object; nil otherwise.
    static func contentKey(_ value: PDFObject) -> SHA256.Digest? {
        guard case .stream(let stream) = value else { return nil }
        func refersToNothing(_ v: PDFObject, depth: Int) -> Bool {
            guard depth < 16 else { return false }
            switch v {
            case .reference: return false
            case .array(let items): return items.allSatisfy { refersToNothing($0, depth: depth + 1) }
            case .dictionary(let d): return d.allSatisfy { refersToNothing($0.value, depth: depth + 1) }
            case .stream: return false
            default: return true
            }
        }
        var hasher = SHA256()
        for key in stream.dictionary.map(\.key).filter({ $0 != "Length" }).sorted(by: { $0.string < $1.string }) {
            let value = stream.dictionary[key] ?? .null
            guard refersToNothing(value, depth: 0) else { return nil }
            hasher.update(data: Serializer.bytes(of: .name(key)) + [0x20] + Serializer.bytes(of: value) + [0x0A])
        }
        hasher.update(data: Array("stream\n".utf8))
        hasher.update(data: stream.encodedData)
        return hasher.finalize()
    }

    /// `value` with its references turned into references to copies.
    func importValue(_ value: PDFObject, depth: Int = 0) -> PDFObject {
        guard depth < Parser.maximumDepth else { return .null }
        switch value {
        case .reference(let id):
            return copy(of: id).map { .reference($0) } ?? .null
        case .array(let items):
            return .array(items.map { importValue($0, depth: depth + 1) })
        case .dictionary(let d):
            return .dictionary(importDictionary(d, depth: depth))
        case .stream(var s):
            s.dictionary = importDictionary(s.dictionary, depth: depth)
            return .stream(s)
        default:
            return value
        }
    }

    private func importDictionary(_ d: PDFDictionary, depth: Int) -> PDFDictionary {
        var out = PDFDictionary()
        for (key, value) in d {
            var copied = importValue(value, depth: depth + 1)
            if ["Kids", "Annots", "Fields"].contains(key), case .array(let items) = copied {
                copied = .array(items.filter { !$0.isNull })
            }
            if !copied.isNull { out[key] = copied }
        }
        return out
    }

    /// Copies everything queued, and everything that needs in turn.
    func finish() {
        while let (number, copy) = pending.popLast() {
            target.set(copy, to: importValue(source.object(ObjectID(number))))
        }
    }

    /// Copies `value` and what it refers to; returns the copied value.
    func importAll(_ value: PDFObject) -> PDFObject {
        let result = importValue(value)
        finish()
        return result
    }
}

/// Appearance streams (Form XObjects) for annotations and widgets.
public enum Appearance {
    /// Page `index` of the PDF `pdf` as a Form XObject in `document`: its content, its
    /// resources and every object they need are copied. /BBox is the page's crop box;
    /// `matrix` is the form's /Matrix. Returns the form's object.
    ///
    /// This is how an app gives an annotation an appearance it drew itself: draw it with
    /// Core Graphics into a one-page PDF the size of the annotation's /Rect, then import it.
    public static func importing(page index: Int = 0, of pdf: Data, into document: Document,
                                 matrix: CGAffineTransform = .identity) throws -> ObjectID {
        let source = try Document(data: pdf)
        if source.isEncrypted { throw PalimpsestError.encrypted }
        return try importing(page: index, of: source, into: document, matrix: matrix)
    }

    /// Page `index` of `source` as a Form XObject in `document`.
    public static func importing(page index: Int, of source: Document, into document: Document,
                                 matrix: CGAffineTransform = .identity) throws -> ObjectID {
        let page = try source.page(at: index)
        let pageDictionary = try page.dictionary
        let streams: [PDFStream] = {
            switch source.value("Contents", in: pageDictionary) {
            case .stream(let s)?: return [s]
            case .array(let items)?: return items.compactMap { source.resolve($0).streamValue }
            default: return []
            }
        }()
        var form: PDFStream
        if streams.count == 1 {
            form = PDFStream(dictionary: [:], encodedData: streams[0].encodedData)
            form.dictionary["Filter"] = streams[0].dictionary["Filter"]
            form.dictionary["DecodeParms"] = streams[0].dictionary["DecodeParms"]
        } else {
            var joined = Data()
            for s in streams {
                guard s.canDecode else { throw PalimpsestError.unsupported("joining content streams with other filters") }
                joined.append(try s.decodedData())
                joined.append(0x0A)
            }
            form = PDFStream(dictionary: [:], data: joined)
        }
        let importer = ObjectImporter(source: source, target: document)
        var d = form.dictionary
        d["Type"] = .name("XObject")
        d["Subtype"] = .name("Form")
        d["FormType"] = .integer(1)
        d["BBox"] = .rect(try page.cropBox)
        if matrix != .identity {
            d["Matrix"] = .numbers([matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty].map(Double.init))
        }
        if let resources = try page.inherited("Resources") {
            d["Resources"] = importer.importValue(resources)
        } else {
            d["Resources"] = .dictionary([:])
        }
        if let group = pageDictionary["Group"] { d["Group"] = importer.importValue(group) }
        importer.finish()
        form.dictionary = d
        return document.add(.stream(form))
    }

    /// A Form XObject made from content stream operators (8.10), for simple appearances.
    public static func form(bbox: CGRect, content: Data, resources: PDFDictionary = [:],
                            in document: Document) -> ObjectID {
        let d: PDFDictionary = ["Type": .name("XObject"), "Subtype": .name("Form"), "FormType": .integer(1),
                                "BBox": .rect(bbox), "Resources": .dictionary(resources)]
        return document.add(.stream(PDFStream(dictionary: d, data: content)))
    }
}
