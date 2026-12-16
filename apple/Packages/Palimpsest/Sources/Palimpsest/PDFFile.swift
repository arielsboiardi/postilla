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
    /// Where the file's offsets count from: its "%PDF-", which other data may come before
    /// (7.5.2). 0 for a file whose offsets count from its first byte. `entries` are
    /// positions in `data`, this included.
    public private(set) var origin = 0
    /// The object the newest entry for object 0 names: the first free one (7.5.4).
    private(set) var freeListHead = 0
    /// The cross-reference was damaged and had to be rebuilt by scanning the file.
    public private(set) var wasRepaired = false
    /// What was wrong and worked around, for logging.
    public private(set) var warnings: [String] = []
    /// The version in the file's header, such as "1.7".
    public private(set) var headerVersion = "1.4"

    private(set) var entries: [Int: XrefEntry] = [:]
    private var cache: [Int: PDFObject] = [:]
    private var objectStreams: [Int: ObjectStream] = [:]
    private var loading: Set<Int> = []
    private var headerPosition = 0
    /// Objects the file has whose syntax can't be read. They read as null, but aren't: a
    /// file written without them would lose them (see `isUnreadable`).
    private(set) var unreadable: Set<Int> = []

    /// An object stream couldn't be read while repairing: which objects it held isn't known,
    /// so any the file refers to and doesn't have may be one of them.
    private var lostObjectStream = false

    /// No object number or count in a file is higher than this: more would be damage.
    static let maximumObjectNumber = 1 << 31

    /// What an object stream holds: its objects, and those in it that can't be read.
    private struct ObjectStream {
        var objects: [Int: PDFObject] = [:]
        var unreadable: Set<Int> = []
        /// Nothing in it can be told: it's missing, or its data can't be decoded.
        var isUnreadable = false
    }

    public init(data: Data) throws {
        self.data = data
        bytes = [UInt8](data)
        readHeader()
        do {
            do { try readStructure(from: 0) } catch {
                // Offsets count from the header, which needn't be at the start (7.5.2).
                guard headerPosition > 0 else { throw error }
                try readStructure(from: headerPosition)
            }
        } catch {
            warnings.append("cross-reference unreadable (\(error)); scanning the file")
            try repair()
        }
    }

    private func readStructure(from origin: Int) throws {
        self.origin = origin
        trailer = [:]
        entries = [:]
        forgetObjects()
        try readCrossReferences()
        try check()
    }

    private func forgetObjects() {
        cache = [:]
        objectStreams = [:]
        unreadable = []
    }

    /// The file has an /Encrypt dictionary. Palimpsest v1 reads its structure but writes
    /// nothing to it.
    public var isEncrypted: Bool { trailer["Encrypt"] != nil }

    /// One more than the highest object number in use or listed (/Size).
    public var size: Int {
        let listed = trailer.integer("Size") ?? 0
        return max(listed <= Self.maximumObjectNumber ? listed : 0, (entries.keys.max() ?? 0) + 1)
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

    /// Whether the file has object `id`, or may have, but it can't be read: it reads as null.
    public func isUnreadable(_ id: ObjectID) -> Bool {
        _ = object(id)
        return unreadable.contains(id.number) || (lostObjectStream && entries[id.number] == nil)
    }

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
            } else {
                unreadable.insert(number)
                warnings.append("object \(number), at \(offset), can't be read")
            }
        case .compressed(let streamNumber, _):
            let stream = objectStream(streamNumber)
            if let found = stream.objects[number] {
                value = found
            } else if stream.isUnreadable || stream.unreadable.contains(number) {
                unreadable.insert(number)
                warnings.append("object \(number), in object stream \(streamNumber), can't be read")
            }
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
        let result = try parser.parseIndirectObject()
        for what in parser.tolerated { warnings.append("object \(result.0.number): \(what)") }
        return result
    }

    private func objectStream(_ number: Int) -> ObjectStream {
        if let known = objectStreams[number] { return known }
        let stream = (try? readObjectStream(number)) ?? ObjectStream(isUnreadable: true)
        objectStreams[number] = stream
        return stream
    }

    /// The objects of an object stream (7.5.7), by number.
    private func readObjectStream(_ number: Int) throws -> ObjectStream {
        guard case .stream(let stream) = object(number: number) else {
            throw PalimpsestError.malformed("object stream \(number) is missing")
        }
        // Its values may be references, as any stream's.
        let (data, complete) = try Filters.decoding(stream.encodedData, dictionary: resolvingFilters(stream.dictionary))
        let decoded = [UInt8](data)
        guard let count = value("N", in: stream.dictionary)?.integerValue,
              let first = value("First", in: stream.dictionary)?.integerValue,
              count >= 0, first >= 0, first <= decoded.count else { throw PalimpsestError.malformed("bad object stream \(number)") }
        var header = Parser(bytes: decoded, position: 0)
        var pairs: [(Int, Int)] = []
        for _ in 0..<count {
            guard case .integer(let n) = try header.nextToken(), case .integer(let o) = try header.nextToken() else { break }
            pairs.append((n, o))
        }
        var result = ObjectStream()
        for (n, o) in pairs where result.objects[n] == nil {
            guard o >= 0, o < decoded.count - first else { result.unreadable.insert(n); continue }
            var parser = Parser(bytes: decoded, position: first + o)
            // In data cut short, an object at its very end may be too, unless it's of a kind
            // that says where it ends. (Flate data without its end marker is common.)
            if let value = try? parser.parseObject(), complete || parser.position < decoded.count || Self.closesItself(value) {
                result.objects[n] = value
                for what in parser.tolerated { warnings.append("object \(n): \(what)") }
            } else {
                result.unreadable.insert(n)
            }
        }
        if !complete {
            warnings.append("object stream \(number) is cut short")
            if pairs.count < count { throw PalimpsestError.malformed("object stream \(number) is cut short") }
        }
        return result
    }

    private static func closesItself(_ value: PDFObject) -> Bool {
        switch value {
        case .array, .dictionary, .string: return true
        default: return false
        }
    }

    /// The numbers that references in the file name but that no object has (7.3.10: they
    /// are null). A new object mustn't take one, or the file's references would become
    /// references to it. Found by looking for "n g R" in the file's bytes and its object
    /// streams; what only looks like a reference, in a picture's data say, does no harm.
    private(set) lazy var danglingNumbers: Set<Int> = {
        var found = Set<Int>()
        func scan(_ bytes: [UInt8]) {
            bytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                var from = 0
                while from < buffer.count, let hit = memchr(base + from, 0x52, buffer.count - from) {
                    let at = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    from = at + 1
                    if from < buffer.count, Bytes.isRegular(buffer[from]) { continue }
                    var i = at - 1
                    func skipSpace() -> Bool {
                        let start = i
                        while i >= 0, Bytes.isWhitespace(buffer[i]) { i -= 1 }
                        return i < start
                    }
                    func digits() -> Int? {
                        var value = 0, scale = 1, count = 0
                        while i >= 0, Bytes.isDigit(buffer[i]), count < 11 {
                            value += Int(buffer[i] - 0x30) * scale
                            scale *= 10
                            count += 1
                            i -= 1
                        }
                        return count > 0 ? value : nil
                    }
                    guard skipSpace(), digits() != nil, skipSpace(), let number = digits() else { continue }
                    if number > 0, entries[number] == nil { found.insert(number) }
                }
            }
        }
        scan(bytes)
        let streams = Set(entries.values.compactMap { entry -> Int? in
            if case .compressed(let stream, _) = entry { return stream } else { return nil }
        })
        for number in streams {
            guard case .stream(let s) = object(number: number),
                  let data = try? Filters.decoding(s.encodedData, dictionary: resolvingFilters(s.dictionary)).data else { continue }
            scan([UInt8](data))
        }
        return found
    }()

    // MARK: Cross-reference sections

    private func readHeader() {
        let limit = min(bytes.count, 1024)
        if let at = Bytes.find(Array("%PDF-".utf8), in: bytes, range: 0..<limit) {
            var end = at + 5
            while end < bytes.count && end < at + 12 && (Bytes.isDigit(bytes[end]) || bytes[end] == 0x2E) { end += 1 }
            let version = String(decoding: bytes[(at + 5)..<end], as: UTF8.self)
            if !version.isEmpty { headerVersion = version }
            headerPosition = at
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
        freeListHead = 0
        sawObjectZero = false

        var visited = Set<Int>()
        var next: Int? = position(offset)
        var newest = true
        while let at = next {
            guard at >= 0, at < bytes.count else {
                // The earlier sections are lost with it: only a scan finds their objects.
                throw PalimpsestError.malformed(newest ? "startxref outside the file" : "/Prev outside the file")
            }
            guard !visited.contains(at) else {
                warnings.append("/Prev \(at) loops")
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
            next = sectionTrailer.integer("Prev").map(position)
        }
        for key in Self.structuralKeys where key != "Size" { trailer[key] = nil }
    }

    /// Where in the bytes an offset the file gives is; -1 if outside.
    private func position(_ offset: Int) -> Int {
        offset >= 0 && offset <= bytes.count - origin ? offset + origin : -1
    }

    private var sawObjectZero = false

    /// The newest entry for object 0 heads the list of free objects (7.5.4).
    private func noteObjectZero(next: Int) {
        guard !sawObjectZero else { return }
        sawObjectZero = true
        freeListHead = next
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
                      first <= Self.maximumObjectNumber, count >= 0, count <= Self.maximumObjectNumber else {
                    parser.position = save
                    throw PalimpsestError.malformed("bad cross-reference table at \(offset)")
                }
                for k in 0..<count {
                    guard case .integer(let value) = try parser.nextToken(),
                          case .integer(let listed) = try parser.nextToken(),
                          case .keyword(let type) = try parser.nextToken() else {
                        throw PalimpsestError.malformed("bad cross-reference entry at \(parser.position)")
                    }
                    let number = first + k
                    let generation = min(max(listed, 0), 65535)
                    if type == "n" {
                        tableEntries.append((number, .inUse(offset: position(value), generation: generation)))
                    } else if type == "f" {
                        if number == 0 { noteObjectZero(next: value) }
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
            // Hybrid file (7.5.8.4): an object is looked for in the table, then in the
            // stream. But one the table marks free and the stream has is the stream's:
            // that is how the table hides it from readers that don't know the stream.
            func add(free: Bool) {
                for (number, entry) in tableEntries where number > 0 && entries[number] == nil {
                    if case .free = entry { if free { entries[number] = entry } } else if !free { entries[number] = entry }
                }
            }
            add(free: false)
            if let streamOffset = sectionTrailer.integer("XRefStm") {
                kind = .hybrid
                if let (_, value) = try? parse(at: position(streamOffset)), case .stream(let stream) = value {
                    try addStreamEntries(stream)
                } else {
                    throw PalimpsestError.malformed("/XRefStm \(streamOffset) is unreadable")
                }
            }
            add(free: true)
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
        let data = [UInt8](try Filters.decoding(stream.encodedData, dictionary: d).data)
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
        for (first, count) in ranges where first >= 0 && first <= Self.maximumObjectNumber && count <= Self.maximumObjectNumber {
            for k in 0..<max(0, count) {
                guard row + rowLength <= data.count else { return }
                let type = widths[0] == 0 ? 1 : field(row, 0, widths[0])
                let two = field(row, widths[0], widths[1])
                let three = field(row, widths[0] + widths[1], widths[2])
                let generation = min(max(three, 0), 65535)
                row += rowLength
                let number = first + k
                if number == 0, type == 0 { noteObjectZero(next: two) }
                guard number > 0, entries[number] == nil else { continue }
                switch type {
                case 0: entries[number] = .free(generation: generation)
                case 1: entries[number] = .inUse(offset: position(two), generation: generation)
                case 2: entries[number] = .compressed(stream: two, index: three)
                default: break // unknown types are ignored (7.5.8.3)
                }
            }
        }
    }

    /// The cross-reference must lead to a catalog, and to every object the document uses:
    /// other readers rebuild it when it doesn't, so it's known to be damaged from the start.
    /// (Wrong entries for objects nothing uses are common, and no reader meets them.)
    private func check() throws {
        let wrong = Set(entries.compactMap { number, entry -> Int? in
            if case .inUse(let offset, _) = entry, !startsObject(number, at: offset) { return number }
            return nil
        })
        defer { if !wrong.isEmpty { forgetObjects() } }
        if !wrong.isEmpty {
            var seen = Set<Int>()
            var queue = trailer.map(\.value)
            while let value = queue.popLast() {
                switch value {
                case .reference(let id):
                    guard seen.insert(id.number).inserted else { continue }
                    if case .compressed(let stream, _)? = entries[id.number] { queue.append(.reference(ObjectID(stream))) }
                    if wrong.contains(id.number) { throw PalimpsestError.malformed("object \(id.number) isn't where the cross-reference says") }
                    queue.append(object(id))
                case .array(let items): queue += items
                case .dictionary(let d): d.forEach { queue.append($0.value) }
                case .stream(let s): s.dictionary.forEach { queue.append($0.value) }
                default: break
                }
            }
        }
        guard let root = trailer.reference("Root"), resolve(.reference(root)).dictionaryValue != nil else {
            throw PalimpsestError.malformed("no catalog")
        }
    }

    /// Whether "number g obj" is at `offset`.
    private func startsObject(_ number: Int, at offset: Int) -> Bool {
        guard offset >= 0, offset < bytes.count else { return false }
        var parser = Parser(bytes: bytes, position: offset)
        guard case .integer(number)? = try? parser.nextToken(), case .integer? = try? parser.nextToken(),
              case .keyword("obj")? = try? parser.nextToken() else { return false }
        return true
    }

    // MARK: Repair

    /// Rebuilds the cross-reference by reading every "n g obj" in the file (each object
    /// read whole, so that stream data isn't searched), and the trailer from the last
    /// "trailer" or cross-reference stream that names a catalog.
    private func repair() throws {
        wasRepaired = true
        origin = 0
        freeListHead = 0
        trailer = [:]
        entries = [:]
        forgetObjects()
        var found: [Int: XrefEntry] = [:]
        var trailers: [PDFDictionary] = []
        var catalog: Int?
        var failedAt: [Int: Int] = [:] // object number → where a copy that can't be read is
        var foundAt: [Int: Int] = [:] // object number → where its newest copy is
        var objectStreamPositions: [Int: Int] = [:]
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
            if let (id, value) = try? parser.parseIndirectObject(), id.number > 0, id.number <= Self.maximumObjectNumber {
                found[id.number] = .inUse(offset: start, generation: min(id.generation, 65535))
                foundAt[id.number] = start
                objectStreamPositions[id.number] = nil
                if let d = value.dictionaryValue {
                    if d.name("Type") == "Catalog" { catalog = id.number }
                    if d.name("Type") == "XRef", d["Root"] != nil { trailers.append(d) }
                    if d.name("Type") == "ObjStm" { objectStreamPositions[id.number] = start }
                }
                position = max(parser.position, at + 3)
            } else {
                var number = Parser(bytes: bytes, position: start)
                if case .integer(let n)? = try? number.nextToken(), n > 0, n <= Self.maximumObjectNumber { failedAt[n] = start }
                position = at + 3
            }
        }
        scanTrailers(in: position..<bytes.count, keyword: trailerKeyword, into: &trailers)
        entries = found
        // Objects in object streams, oldest first: of the copies of an object, in the file
        // itself or in a stream, the last in the file is the newest (7.5.6).
        for (streamNumber, start) in objectStreamPositions.sorted(by: { $0.value < $1.value }) {
            guard let stream = try? readObjectStream(streamNumber) else {
                warnings.append("object stream \(streamNumber) can't be read")
                lostObjectStream = true
                continue
            }
            objectStreams[streamNumber] = stream
            for (index, number) in stream.objects.keys.sorted().enumerated() where number > 0 && number <= Self.maximumObjectNumber && (foundAt[number] ?? -1) < start {
                entries[number] = .compressed(stream: streamNumber, index: index)
                foundAt[number] = start
                if stream.objects[number]?.dictionaryValue?.name("Type") == "Catalog" { catalog = number }
            }
            for number in stream.unreadable where number > 0 && number <= Self.maximumObjectNumber && entries[number] == nil {
                entries[number] = .compressed(stream: streamNumber, index: 0)
            }
        }
        // Listed, so that they are known to be there and unreadable (`isUnreadable`).
        for (number, start) in failedAt {
            if entries[number] == nil {
                entries[number] = .inUse(offset: start, generation: 0)
            } else if let good = foundAt[number], good < start {
                warnings.append("object \(number), at \(start), can't be read; an older copy is used")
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
        forgetObjects()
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
