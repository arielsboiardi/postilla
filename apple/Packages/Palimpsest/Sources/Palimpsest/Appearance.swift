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
    /// A source object something copied refers to that can't be read.
    private var unreadable: ObjectID?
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
        guard !value.isNull else {
            if source.isUnreadable(id) { unreadable = unreadable ?? id }
            return nil
        }
        let key = Self.contentKey(value)
        if let key, let existing = shared[key] ?? target.sharedStream(key, length: value.streamValue?.encodedData.count ?? 0) {
            copies[id.number] = existing
            return existing
        }
        let new = target.add(.null)
        copies[id.number] = new
        if let key { shared[key] = new; target.share(new, as: key) }
        pending.append((id.number, new))
        return new
    }

    /// Offers the target's objects `ids` to be used instead of identical copies.
    func reuse(_ ids: [ObjectID]) {
        for id in ids {
            if let key = Self.contentKey(target.object(id)), shared[key] == nil { shared[key] = id; target.share(id, as: key) }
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

    /// Throws if something that was to be copied can't be read, and so is missing.
    func requireComplete() throws {
        if let unreadable { throw PalimpsestError.badObject(unreadable, "it can't be read") }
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
            let filters = source.resolvingFilters(streams[0].dictionary)
            form.dictionary["Filter"] = filters["Filter"]
            form.dictionary["DecodeParms"] = filters["DecodeParms"]
        } else {
            var joined = Data()
            for s in streams {
                // (What there is of one cut short, as readers draw it.)
                joined.append(try Filters.decoding(s.encodedData, dictionary: source.resolvingFilters(s.dictionary)).data)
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
        try importer.requireComplete()
        document.adoptLayers(from: importer)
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

// MARK: Drawing appearances

extension Appearance {
    /// Draws a square or circle annotation's appearance from its keys (12.5.6.8): its
    /// border (/BS /W, default 1; /BS /S /D with /D for a dashed one), /C for the line,
    /// /IC for the inside, /CA for the opacity, /RD for the space between /Rect and the
    /// shape. Returns the new Form XObject; set it as the annotation's /AP /N.
    ///
    /// `lineOpacity` and `fillOpacity`, when given, are drawn instead of /CA, for an app
    /// that keeps the line's and the inside's opacity apart (in keys of its own).
    public static func drawShape(_ annotation: Annotation, lineOpacity: Double? = nil, fillOpacity: Double? = nil,
                                 in document: Document) throws -> ObjectID {
        guard let subtype = annotation.subtype, subtype == "Square" || subtype == "Circle" else {
            throw PalimpsestError.unsupported("drawing a \(annotation.subtype?.string ?? "untyped") annotation")
        }
        let annotation = Annotation(id: annotation.id, dictionary: document.directValues(of: annotation.dictionary))
        let rect = annotation.rect.standardized
        let bs = annotation.dictionary["BS"]?.dictionaryValue
        let width = max(0, bs?.number("W") ?? annotation.dictionary["Border"]?.arrayValue?.dropFirst(2).first?.numberValue ?? 1)
        let rd = annotation.dictionary["RD"]?.arrayValue?.compactMap(\.numberValue) ?? []
        let inset = rd.count == 4 ? rd : [0, 0, 0, 0]
        // The shape in the form's space, which is the annotation's /Rect moved to 0 0.
        let shape = CGRect(x: inset[0] + width / 2, y: inset[3] + width / 2,
                           width: rect.width - inset[0] - inset[2] - width,
                           height: rect.height - inset[1] - inset[3] - width)
        var ops = ContentWriter()
        var resources = PDFDictionary()
        ops.line("q")
        let lineAlpha = lineOpacity ?? annotation.opacity ?? 1, fillAlpha = fillOpacity ?? annotation.opacity ?? 1
        if lineAlpha < 1 || fillAlpha < 1 {
            let gs: PDFDictionary = ["Type": .name("ExtGState"), "CA": .number(lineAlpha), "ca": .number(fillAlpha)]
            resources["ExtGState"] = .dictionary(["GS0": .dictionary(gs)])
            ops.line("/GS0 gs")
        }
        let stroke = width > 0 ? ops.color(annotation.color, stroking: true) : false
        let fill = ops.color(annotation.interiorColor, stroking: false)
        if stroke {
            ops.line(ops.numbers([width]) + " w")
            if bs?.name("S") == "D" {
                let dash = bs?["D"]?.arrayValue?.compactMap(\.numberValue) ?? [3]
                ops.line("[" + ops.numbers(dash) + "] 0 d")
            }
        }
        if shape.width > 0, shape.height > 0, stroke || fill {
            let effect = annotation.dictionary["BE"]?.dictionaryValue
            if effect?.name("S") == "C", let intensity = effect?.number("I"), intensity > 0 {
                // A cloudy border (Table 169): outside the shape where /RD leaves room for it.
                let size = min(4 * intensity, shape.width / 4, shape.height / 4)
                let room = max(0, size - (inset.min() ?? 0))
                ops.cloud(around: shape.insetBy(dx: room, dy: room), ellipse: subtype == "Circle", radius: size)
            } else if subtype == "Square" {
                ops.line(ops.numbers([shape.minX, shape.minY, shape.width, shape.height]) + " re")
            } else {
                ops.ellipse(in: shape)
            }
            ops.line(stroke && fill ? "B" : stroke ? "S" : "f")
        }
        ops.line("Q")
        return form(bbox: CGRect(origin: .zero, size: rect.size), content: ops.data, resources: resources, in: document)
    }

    /// Form XObject `form` of `source` as a one-page PDF whose page is the form's
    /// bounding box after its /Matrix (12.5.5): the page drawn into an annotation's /Rect
    /// is the annotation as a reader shows it. For drawing an appearance with Core Graphics.
    public static func standalonePage(of form: ObjectID, in source: ObjectSource) throws -> Data {
        guard case .stream(let stream) = source.object(form) else { throw PalimpsestError.badObject(form, "not a form") }
        let bbox = source.rect("BBox", in: stream.dictionary) ?? .zero
        let m = source.numbers("Matrix", in: stream.dictionary) ?? []
        let matrix = m.count == 6 ? CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]) : .identity
        let box = bbox.applying(matrix)
        guard box.width > 0, box.height > 0 else { throw PalimpsestError.badObject(form, "its box is empty") }
        let page = Document()
        let importer = ObjectImporter(source: source, target: page)
        guard let copy = importer.copy(of: form) else { throw PalimpsestError.badObject(form, "not a form") }
        importer.finish()
        page.adoptLayers(from: importer)
        let content = page.add(.stream(PDFStream(dictionary: [:], data: Data("/F0 Do".utf8))))
        let root = try page.pageTreeRoot
        let pageID = page.add(.dictionary(["Type": .name("Page"), "Parent": .reference(root), "MediaBox": .rect(box),
                                           "Contents": .reference(content),
                                           "Resources": .dictionary(["XObject": .dictionary(["F0": .reference(copy)])])]))
        page.set(root, to: .dictionary(["Type": .name("Pages"), "Kids": .array([.reference(pageID)]), "Count": .integer(1)]))
        return try page.rewrittenData()
    }
}

/// Content stream operators (8.2), written with Palimpsest's number syntax.
struct ContentWriter {
    private(set) var data = Data()

    mutating func line(_ text: String) {
        data.append(contentsOf: Array(text.utf8))
        data.append(0x0A)
    }

    func numbers(_ values: [Double]) -> String {
        values.map { String(decoding: Serializer.bytes(of: .number($0)), as: UTF8.self) }.joined(separator: " ")
    }

    func numbers(_ values: [CGFloat]) -> String { numbers(values.map(Double.init)) }

    /// Sets the colour from an annotation colour array (12.5.2: 1, 3 or 4 components);
    /// false if there's none (no array, or 0 components: transparent).
    mutating func color(_ components: [Double]?, stroking: Bool) -> Bool {
        guard let components else { return false }
        let op: String
        switch components.count {
        case 1: op = stroking ? "G" : "g"
        case 3: op = stroking ? "RG" : "rg"
        case 4: op = stroking ? "K" : "k"
        default: return false
        }
        line(numbers(components) + " " + op)
        return true
    }

    /// Half circles of about `radius` outside a rectangle or the ellipse in it.
    mutating func cloud(around r: CGRect, ellipse: Bool, radius: CGFloat) {
        var points: [CGPoint] = []
        if ellipse {
            let length = CGFloat.pi * (r.width + r.height) / 2
            let count = max(8, Int((length / (2 * radius)).rounded()))
            points = (0..<count).map { i in
                let t = 2 * CGFloat.pi * CGFloat(i) / CGFloat(count)
                return CGPoint(x: r.midX + r.width / 2 * cos(t), y: r.midY + r.height / 2 * sin(t))
            }
        } else {
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            for (i, a) in corners.enumerated() {
                let b = corners[(i + 1) % 4]
                let count = max(1, Int((hypot(b.x - a.x, b.y - a.y) / (2 * radius)).rounded()))
                points += (0..<count).map { k in
                    let t = CGFloat(k) / CGFloat(count)
                    return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                }
            }
        }
        line(numbers([points[0].x, points[0].y]) + " m")
        for (i, a) in points.enumerated() {
            let b = points[(i + 1) % points.count]
            // Outwards: to the right, going anticlockwise. A half circle is (nearly) the
            // curve whose handles are 2/3 of its width long.
            let out = CGPoint(x: (b.y - a.y) * 2 / 3, y: (a.x - b.x) * 2 / 3)
            line(numbers([a.x + out.x, a.y + out.y, b.x + out.x, b.y + out.y, b.x, b.y]) + " c")
        }
        line("h")
    }

    /// An ellipse from four Bézier curves.
    mutating func ellipse(in r: CGRect) {
        let k = 0.5523
        let (cx, cy, rx, ry) = (r.midX, r.midY, r.width / 2, r.height / 2)
        line(numbers([cx + rx, cy]) + " m")
        line(numbers([cx + rx, cy + k * ry, cx + k * rx, cy + ry, cx, cy + ry]) + " c")
        line(numbers([cx - k * rx, cy + ry, cx - rx, cy + k * ry, cx - rx, cy]) + " c")
        line(numbers([cx - rx, cy - k * ry, cx - k * rx, cy - ry, cx, cy - ry]) + " c")
        line(numbers([cx + k * rx, cy - ry, cx + rx, cy - k * ry, cx + rx, cy]) + " c")
        line("h")
    }
}
