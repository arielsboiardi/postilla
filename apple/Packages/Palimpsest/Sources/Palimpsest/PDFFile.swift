// SPDX-License-Identifier: GPL-3.0-or-later
//
// Reading a file's structure (ISO 32000-2, 7.5): its cross-reference sections and
// trailers back through /Prev, object streams, and a repair scan for damaged files.

import Foundation

/// The kind of a cross-reference section (7.5.4, 7.5.8).
public enum SectionKind: Sendable, Equatable {
    /// A classic "xref" table.
    case table
    /// A cross-reference stream.
    case stream
    /// A classic table whose trailer has /XRefStm (7.5.8.4).
    case hybrid
}

/// Where an object is, by the newest cross-reference entry for its number.
enum XrefEntry: Equatable {
    case free(generation: Int)
    case inUse(offset: Int, generation: Int)
    case compressed(stream: Int, index: Int)

    var generation: Int {
        switch self {
        case .free(let g), .inUse(_, let g): return g
        case .compressed: return 0
        }
    }
}

/// A PDF file as read: its original bytes, which are never changed, and its objects,
/// parsed when first asked for.
public final class PDFFile {
    /// The file's bytes.
    public let data: Data
    let bytes: [UInt8]
    /// The newest trailer, with keys only older trailers have filled in (7.5.6).
    public private(set) var trailer: PDFDictionary = [:]
    /// The kind of the newest cross-reference section.
    public private(set) var lastSectionKind: SectionKind = .table
    /// Where the newest section starts: what "startxref" says.
    public private(set) var lastSectionOffset: Int = 0
    /// The cross-reference was damaged and had to be rebuilt by scanning the file.
    public private(set) var wasRepaired = false
    /// What was wrong and worked around, for logging.
    public private(set) var warnings: [String] = []
    /// The version in the file's header, such as "1.7".
    public private(set) var headerVersion = "1.4"

    private(set) var entries: [Int: XrefEntry] = [:]
    private var cache: [Int: PDFObject] = [:]
    private var objectStreams: [Int: [Int: PDFObject]] = [:]
    private var loading: Set<Int> = []

    public init(data: Data) throws {
        self.data = data
        bytes = [UInt8](data)
        readHeader()
        do {
            try readCrossReferences()
            try check()
        } catch {
            warnings.append("cross-reference unreadable (\(error)); scanning the file")
            try repair()
        }
    }

    /// The file has an /Encrypt dictionary. Palimpsest v1 reads its structure but writes
    /// nothing to it.
    public var isEncrypted: Bool { trailer["Encrypt"] != nil }

    /// One more than the highest object number in use or listed (/Size).
    public var size: Int {
        max(trailer.integer("Size") ?? 0, (entries.keys.max() ?? 0) + 1)
    }

    /// The numbers of all objects in use.
    public var objectNumbers: [Int] {
        entries.compactMap { number, entry in
            if case .free = entry { return nil }
            return number
        }.sorted()
    }

    func entry(_ number: Int) -> XrefEntry? { entries[number] }

    /// The generation the file gives object `number` (0 if it has none).
    public func generation(of number: Int) -> Int { entries[number]?.generation ?? 0 }

    // MARK: Objects

    /// Object `id`'s value, or null if the file has no such object (7.3.10). The
    /// generation isn't checked: damaged files often get it wrong.
    public func object(_ id: ObjectID) -> PDFObject { object(number: id.number) }

    public func object(number: Int) -> PDFObject {
        if let cached = cache[number] { return cached }
        guard let entry = entries[number], !loading.contains(number) else { return .null }
        loading.insert(number)
        defer { loading.remove(number) }
        var value = PDFObject.null
        switch entry {
        case .free: break
        case .inUse(let offset, _):
            if let (id, parsed) = try? parse(at: offset), id.number == number {
                value = parsed
            } else if !wasRepaired {
                warnings.append("object \(number) isn't at \(offset); scanning the file")
                if (try? repair()) != nil, let again = entries[number], case .inUse(let o, _) = again,
                   let (id, parsed) = try? parse(at: o), id.number == number {
                    value = parsed
                }
            }
        case .compressed(let stream, _):
            value = compressedObject(number, in: stream) ?? .null
        }
        cache[number] = value
        return value
    }

    /// `object` itself, or the object it refers to (followed through chains of references).
    public func resolve(_ object: PDFObject) -> PDFObject {
        var current = object
        var seen = 0
        while case .reference(let id) = current, seen < 32 {
            current = self.object(id)
            seen += 1
        }
        if case .reference = current { return .null }
        return current
    }

    func parse(at offset: Int) throws -> (ObjectID, PDFObject) {
        guard offset >= 0, offset < bytes.count else { throw PalimpsestError.malformed("offset \(offset) outside the file") }
        var parser = Parser(bytes: bytes, position: offset, resolveLength: { [unowned self] id in
            self.resolve(.reference(id)).integerValue
        })
        return try parser.parseIndirectObject()
    }

    private func compressedObject(_ number: Int, in streamNumber: Int) -> PDFObject? {
        if objectStreams[streamNumber] == nil {
            objectStreams[streamNumber] = (try? readObjectStream(streamNumber)) ?? [:]
        }
        return objectStreams[streamNumber]?[number]
    }

    /// The objects of an object stream (7.5.7), by number.
    private func readObjectStream(_ number: Int) throws -> [Int: PDFObject] {
        guard case .stream(let stream) = object(number: number) else {
            throw PalimpsestError.malformed("object stream \(number) is missing")
        }
        let decoded = [UInt8](try stream.decodedData())
        let count = stream.dictionary.integer("N") ?? 0
        let first = stream.dictionary.integer("First") ?? 0
        guard count >= 0, first >= 0, first <= decoded.count else { throw PalimpsestError.malformed("bad object stream \(number)") }
        var header = Parser(bytes: decoded, position: 0)
        var pairs: [(Int, Int)] = []
        for _ in 0..<count {
            guard case .integer(let n) = try header.nextToken(), case .integer(let o) = try header.nextToken() else { break }
            pairs.append((n, o))
        }
        var objects: [Int: PDFObject] = [:]
        for (n, o) in pairs {
            var parser = Parser(bytes: decoded, position: first + o)
            guard first + o < decoded.count, let value = try? parser.parseObject() else { continue }
            if objects[n] == nil { objects[n] = value }
        }
        return objects
    }

    // MARK: Cross-reference sections

    private func readHeader() {
        let limit = min(bytes.count, 1024)
        if let at = Bytes.find(Array("%PDF-".utf8), in: bytes, range: 0..<limit) {
            var end = at + 5
            while end < bytes.count && end < at + 12 && (Bytes.isDigit(bytes[end]) || bytes[end] == 0x2E) { end += 1 }
            let version = String(decoding: bytes[(at + 5)..<end], as: UTF8.self)
            if !version.isEmpty { headerVersion = version }
        }
    }

    private func readCrossReferences() throws {
        let tail = max(0, bytes.count - 4096)
        guard let keyword = Bytes.findLast(Array("startxref".utf8), in: bytes, range: tail..<bytes.count) else {
            throw PalimpsestError.malformed("no startxref")
        }
        var parser = Parser(bytes: bytes, position: keyword + 9)
        guard case .integer(let offset) = try parser.nextToken() else { throw PalimpsestError.malformed("bad startxref") }
        lastSectionOffset = offset

        var visited = Set<Int>()
        var next: Int? = offset
        var newest = true
        while let at = next {
            guard at >= 0, at < bytes.count, !visited.contains(at) else {
                if newest { throw PalimpsestError.malformed("startxref outside the file") }
                warnings.append("/Prev \(at) is outside the file or loops")
                break
            }
            visited.insert(at)
            let (sectionTrailer, kind) = try readSection(at: at)
            if newest {
                trailer = sectionTrailer
                lastSectionKind = kind
                newest = false
            } else {
                for (key, value) in sectionTrailer where trailer[key] == nil && !Self.structuralKeys.contains(key) {
                    trailer[key] = value
                }
            }
            next = sectionTrailer.integer("Prev")
        }
        for key in Self.structuralKeys where key != "Size" { trailer[key] = nil }
    }

    /// Trailer keys that describe one section, not the document.
    static let structuralKeys: Set<PDFName> = ["Prev", "XRefStm", "Type", "W", "Index", "Filter", "DecodeParms",
                                               "Length", "F", "FFilter", "FDecodeParms", "DL", "N", "First", "Extends"]

    /// Reads the section at `offset`, adding the entries not already set by a newer one.
    private func readSection(at offset: Int) throws -> (PDFDictionary, SectionKind) {
        var parser = Parser(bytes: bytes, position: offset)
        let save = parser.position
        if case .keyword("xref") = try parser.nextToken() {
            var tableEntries: [(Int, XrefEntry)] = []
            while true {
                let save = parser.position
                let token = try parser.nextToken()
                if case .keyword("trailer") = token { break }
                guard case .integer(let first) = token, case .integer(let count) = try parser.nextToken(), first >= 0,
                      count >= 0 else {
                    parser.position = save
                    throw PalimpsestError.malformed("bad cross-reference table at \(offset)")
                }
                for k in 0..<count {
                    guard case .integer(let value) = try parser.nextToken(),
                          case .integer(let generation) = try parser.nextToken(),
                          case .keyword(let type) = try parser.nextToken() else {
                        throw PalimpsestError.malformed("bad cross-reference entry at \(parser.position)")
                    }
                    let number = first + k
                    if type == "n" {
                        tableEntries.append((number, .inUse(offset: value, generation: generation)))
                    } else if type == "f" {
                        tableEntries.append((number, .free(generation: generation)))
                    } else {
                        throw PalimpsestError.malformed("bad cross-reference entry type '\(type)'")
                    }
                }
            }
            guard case .dictionary(let sectionTrailer) = try parser.parseObject() else {
                throw PalimpsestError.malformed("bad trailer at \(offset)")
            }
            var kind = SectionKind.table
            // Hybrid file (7.5.8.4): the stream's entries come before the table's.
            if let streamOffset = sectionTrailer.integer("XRefStm") {
                kind = .hybrid
                if let (_, value) = try? parse(at: streamOffset), case .stream(let stream) = value {
                    try addStreamEntries(stream)
                } else {
                    warnings.append("/XRefStm \(streamOffset) is unreadable")
                }
            }
            for (number, entry) in tableEntries where number > 0 && entries[number] == nil {
                entries[number] = entry
            }
            return (sectionTrailer, kind)
        }
        parser.position = save
        let (_, value) = try parse(at: offset)
        guard case .stream(let stream) = value, stream.dictionary.name("Type") == "XRef" else {
            throw PalimpsestError.malformed("no cross-reference section at \(offset)")
        }
        try addStreamEntries(stream)
        return (stream.dictionary, .stream)
    }

    /// A cross-reference stream's entries (7.5.8.2–7.5.8.3).
    private func addStreamEntries(_ stream: PDFStream) throws {
        let d = stream.dictionary
        guard let widths = d["W"]?.arrayValue?.compactMap(\.integerValue), widths.count == 3,
              widths.allSatisfy({ $0 >= 0 && $0 <= 8 }) else {
            throw PalimpsestError.malformed("bad /W in cross-reference stream")
        }
        let data = [UInt8](try stream.decodedData())
        let size = d.integer("Size") ?? 0
        var ranges: [(Int, Int)] = []
        if let index = d["Index"]?.arrayValue?.compactMap(\.integerValue), index.count % 2 == 0 {
            for i in stride(from: 0, to: index.count, by: 2) { ranges.append((index[i], index[i + 1])) }
        } else {
            ranges = [(0, size)]
        }
        let rowLength = widths.reduce(0, +)
        guard rowLength > 0 else { throw PalimpsestError.malformed("empty /W") }
        func field(_ row: Int, _ start: Int, _ width: Int) -> Int {
            var value = 0
            for k in 0..<width { value = value << 8 | Int(data[row + start + k]) }
            return value
        }
        var row = 0
        for (first, count) in ranges {
            for k in 0..<max(0, count) {
                guard row + rowLength <= data.count else { return }
                let type = widths[0] == 0 ? 1 : field(row, 0, widths[0])
                let two = field(row, widths[0], widths[1])
                let three = field(row, widths[0] + widths[1], widths[2])
                row += rowLength
                let number = first + k
                guard number > 0, entries[number] == nil else { continue }
                switch type {
                case 0: entries[number] = .free(generation: three)
                case 1: entries[number] = .inUse(offset: two, generation: three)
                case 2: entries[number] = .compressed(stream: two, index: three)
                default: break // unknown types are ignored (7.5.8.3)
                }
            }
        }
    }

    /// The cross-reference must lead to a catalog.
    private func check() throws {
        guard let root = trailer.reference("Root"), resolve(.reference(root)).dictionaryValue != nil else {
            throw PalimpsestError.malformed("no catalog")
        }
    }

    // MARK: Repair

    /// Rebuilds the cross-reference by reading every "n g obj" in the file (each object
    /// read whole, so that stream data isn't searched), and the trailer from the last
    /// "trailer" or cross-reference stream that names a catalog.
    private func repair() throws {
        wasRepaired = true
        entries = [:]
        cache = [:]
        objectStreams = [:]
        var found: [Int: XrefEntry] = [:]
        var trailers: [PDFDictionary] = []
        var catalog: Int?
        var objectStreamNumbers: [Int] = []
        let objKeyword = Array("obj".utf8)
        let trailerKeyword = Array("trailer".utf8)
        var position = 0
        while position < bytes.count {
            guard let at = Bytes.find(objKeyword, in: bytes, range: position..<bytes.count) else { break }
            // "trailer" dictionaries met before this object.
            scanTrailers(in: position..<at, keyword: trailerKeyword, into: &trailers)
            guard let start = objectStart(before: at) else {
                position = at + 3
                continue
            }
            var parser = Parser(bytes: bytes, position: start, resolveLength: nil)
            if let (id, value) = try? parser.parseIndirectObject() {
                found[id.number] = .inUse(offset: start, generation: id.generation)
                if let d = value.dictionaryValue {
                    if d.name("Type") == "Catalog" { catalog = id.number }
                    if d.name("Type") == "XRef", d["Root"] != nil { trailers.append(d) }
                    if d.name("Type") == "ObjStm" { objectStreamNumbers.append(id.number) }
                }
                position = max(parser.position, at + 3)
            } else {
                position = at + 3
            }
        }
        scanTrailers(in: position..<bytes.count, keyword: trailerKeyword, into: &trailers)
        entries = found
        // Objects in object streams, where no object of that number is in the file itself.
        for streamNumber in objectStreamNumbers {
            guard let objects = try? readObjectStream(streamNumber) else { continue }
            objectStreams[streamNumber] = objects
            for (index, number) in objects.keys.sorted().enumerated() where entries[number] == nil {
                entries[number] = .compressed(stream: streamNumber, index: index)
                if objects[number]?.dictionaryValue?.name("Type") == "Catalog" { catalog = number }
            }
        }
        var newTrailer: PDFDictionary = [:]
        for t in trailers.reversed() {
            for (key, value) in t where newTrailer[key] == nil && !Self.structuralKeys.contains(key) {
                newTrailer[key] = value
            }
        }
        if let root = newTrailer.reference("Root"), resolveDirect(root.number)?.dictionaryValue?.name("Type") == "Catalog" {
            // The trailer's catalog is there.
        } else if let catalog {
            newTrailer["Root"] = .reference(ObjectID(catalog, entries[catalog]?.generation ?? 0))
        } else {
            throw PalimpsestError.malformed("no catalog found")
        }
        newTrailer["Size"] = .integer((entries.keys.max() ?? 0) + 1)
        trailer = newTrailer
        lastSectionKind = entries.values.contains { if case .compressed = $0 { return true } else { return false } }
            ? .stream : .table
        cache = [:]
    }

    private func resolveDirect(_ number: Int) -> PDFObject? {
        let value = object(number: number)
        return value.isNull ? nil : value
    }

    private func scanTrailers(in range: Range<Int>, keyword: [UInt8], into trailers: inout [PDFDictionary]) {
        var from = range.lowerBound
        while from < range.upperBound, let at = Bytes.find(keyword, in: bytes, range: from..<range.upperBound) {
            var parser = Parser(bytes: bytes, position: at + keyword.count)
            if case .dictionary(let d)? = try? parser.parseObject(), d["Root"] != nil { trailers.append(d) }
            from = at + keyword.count
        }
    }

    /// Where "n g obj" starts, given where its "obj" is; nil if it isn't that.
    private func objectStart(before obj: Int) -> Int? {
        // "obj" must be followed by a delimiter or white space ("endobj" isn't one).
        if obj + 3 < bytes.count, Bytes.isRegular(bytes[obj + 3]) { return nil }
        var i = obj - 1
        func skipSpace() -> Bool {
            let start = i
            while i >= 0 && Bytes.isWhitespace(bytes[i]) { i -= 1 }
            return i < start
        }
        func digits() -> Bool {
            let start = i
            while i >= 0 && Bytes.isDigit(bytes[i]) && start - i < 10 { i -= 1 }
            return i < start
        }
        guard skipSpace(), digits(), skipSpace(), digits() else { return nil }
        // The number must start a token.
        if i >= 0 && Bytes.isRegular(bytes[i]) { return nil }
        return i + 1
    }
}
