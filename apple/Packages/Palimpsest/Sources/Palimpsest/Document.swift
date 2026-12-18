// SPDX-License-Identifier: GPL-3.0-or-later
//
// A file and the changes made to it.

import CryptoKit
import Foundation

/// Something objects can be read from: a file as it is, or a document with its changes.
public protocol ObjectSource: AnyObject {
    func object(_ id: ObjectID) -> PDFObject
    var trailer: PDFDictionary { get }
    /// Whether object `id` is there but can't be read (it reads as null).
    func isUnreadable(_ id: ObjectID) -> Bool
}

extension ObjectSource {
    /// `object` itself, or the object it refers to.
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

    /// The value for `key` in `dictionary`, resolved.
    public func value(_ key: PDFName, in dictionary: PDFDictionary) -> PDFObject? {
        guard let value = dictionary[key] else { return nil }
        let resolved = resolve(value)
        return resolved.isNull ? nil : resolved
    }

    /// A stream's dictionary with the references in /Filter and /DecodeParms followed.
    func resolvingFilters(_ dictionary: PDFDictionary) -> PDFDictionary {
        func followed(_ value: PDFObject, depth: Int = 0) -> PDFObject {
            guard depth < 8 else { return .null }
            switch resolve(value) {
            case .array(let items): return .array(items.map { followed($0, depth: depth + 1) })
            case .dictionary(let d): return .dictionary(PDFDictionary(d.map { ($0.key, followed($0.value, depth: depth + 1)) }))
            case .stream: return value // (a stream is always given by reference)
            case let v: return v
            }
        }
        var d = dictionary
        for key: PDFName in ["Filter", "DecodeParms"] {
            guard let value = d[key] else { continue }
            let direct = followed(value)
            d[key] = direct.isNull ? nil : direct
        }
        return d
    }

    /// A stream's data with its filters undone, its filters given by reference or not.
    public func decodedData(of stream: PDFStream) throws -> Data {
        try Filters.decode(stream.encodedData, dictionary: resolvingFilters(stream.dictionary))
    }

    /// The numbers of an array, the array or its items given by reference or not.
    func numbers(_ key: PDFName, in dictionary: PDFDictionary) -> [Double]? {
        value(key, in: dictionary)?.arrayValue?.compactMap { resolve($0).numberValue }
    }

    /// A rectangle (7.9.5), it or its items given by reference or not.
    func rect(_ key: PDFName, in dictionary: PDFDictionary) -> CGRect? {
        numbers(key, in: dictionary).flatMap { PDFObject.numbers($0).rectValue }
    }

    /// Throws if `value` refers to an object that's there but can't be read: changing what
    /// holds the reference as if there were nothing would lose the object.
    func requireReadable(_ value: PDFObject?) throws {
        if case .reference(let id)? = value, isUnreadable(id) {
            throw PalimpsestError.badObject(id, "it can't be read")
        }
    }

    /// The catalog (7.7.2).
    public var catalogID: ObjectID? { trailer.reference("Root") }
}

extension PDFFile: ObjectSource {}

/// A PDF file and the changes made to it, which are written as an incremental update
/// (`savedData()`), or with the rest of the file as a new one (`rewrittenData()`).
///
/// Every change goes through `set`, `add` or `free`; the helpers (pages, annotations,
/// forms, page edits) are built on those. Not thread-safe: use one document from one
/// thread at a time.
public final class Document: ObjectSource {
    /// The file the document was read from; nil for a new document.
    public let file: PDFFile?
    /// Objects changed or added, by number.
    private(set) var changed: [Int: (generation: Int, object: PDFObject)] = [:]
    /// Objects freed, by number, with the generation they had.
    private(set) var freed: [Int: Int] = [:]
    /// Trailer entries set here (/Root of a new document, /Info).
    var trailerChanges: [PDFName: PDFObject] = [:]
    private(set) var nextNumber: Int
    private var pageCache: [ObjectID]?
    /// Objects added before a save that it didn't write (nothing it wrote referred to
    /// them), by number: an undo that brings back what refers to one brings it back too.
    private var keptAside: [Int: (generation: Int, object: PDFObject)] = [:]
    /// Streams that refer to nothing (colour profiles, fonts, images), by content, that
    /// imports share (see `ObjectImporter`).
    private var sharedStreams: [SHA256.Digest: ObjectID] = [:]

    public convenience init(file: PDFFile) {
        self.init(file: Optional(file))
    }

    public convenience init(data: Data) throws {
        try self.init(file: PDFFile(data: data))
    }

    /// A new, empty document: a catalog and a page tree with no pages. It can only be
    /// written with `rewrittenData()`.
    public init() {
        file = nil
        nextNumber = 1
        let pages = add(.dictionary(["Type": .name("Pages"), "Kids": .array([]), "Count": .integer(0)]))
        let catalog = add(.dictionary(["Type": .name("Catalog"), "Pages": .reference(pages)]))
        trailerChanges["Root"] = .reference(catalog)
    }

    /// The trailer, with the changes made here.
    public var trailer: PDFDictionary {
        var t = file?.trailer ?? [:]
        for (key, value) in trailerChanges { t[key] = value }
        return t
    }

    public var isEncrypted: Bool { file?.isEncrypted ?? false }

    /// Object `id`'s value with the changes made here; null if there's no such object.
    public func object(_ id: ObjectID) -> PDFObject {
        if let c = changed[id.number] { return c.object }
        if freed[id.number] != nil { return .null }
        return file?.object(number: id.number) ?? .null
    }

    public func isUnreadable(_ id: ObjectID) -> Bool {
        changed[id.number] == nil && freed[id.number] == nil && file?.isUnreadable(id) == true
    }

    /// The generation object `number` has now.
    public func generation(of number: Int) -> Int {
        if let c = changed[number] { return c.generation }
        return file?.generation(of: number) ?? 0
    }

    /// The reference to object `number`, with its generation.
    public func reference(to number: Int) -> ObjectID { ObjectID(number, generation(of: number)) }

    /// Whether `id` names an object that exists (not freed, not missing).
    public func exists(_ id: ObjectID) -> Bool {
        if changed[id.number] != nil { return true }
        if freed[id.number] != nil { return false }
        guard let entry = file?.entry(id.number) else { return false }
        if case .free = entry { return false }
        return true
    }

    /// Replaces object `id`'s value.
    public func set(_ id: ObjectID, to object: PDFObject) {
        record(id.number)
        freed[id.number] = nil
        changed[id.number] = (changed[id.number]?.generation ?? file?.generation(of: id.number) ?? id.generation, object)
        pageCache = nil
    }

    /// Adds a new object and returns its reference. Numbers are never reused: they follow
    /// the file's /Size, and leave out those the file refers to without having.
    @discardableResult
    public func add(_ object: PDFObject) -> ObjectID {
        let id = ObjectID(takeNumber(), 0)
        record(id.number)
        changed[id.number] = (0, object)
        pageCache = nil
        return id
    }

    private func takeNumber() -> Int {
        if let dangling = file?.danglingNumbers { while dangling.contains(nextNumber) { nextNumber += 1 } }
        defer { nextNumber += 1 }
        return nextNumber
    }

    /// New objects get numbers from `size` on: the numbers below it are set by number
    /// (merging updates keeps the numbers they gave).
    func reserveNumbers(below size: Int) {
        nextNumber = max(nextNumber, size)
    }

    /// Deletes object `id`: it becomes a free entry, with its generation raised by one.
    /// An object added here and never written is simply dropped.
    public func free(_ id: ObjectID) {
        record(id.number)
        let wasInFile = file?.entry(id.number).map { if case .free = $0 { return false } else { return true } } ?? false
        changed[id.number] = nil
        if wasInFile { freed[id.number] = file?.generation(of: id.number) ?? 0 }
        pageCache = nil
    }

    /// Another document with the same file and the same changes, to change apart.
    public func copy() -> Document {
        let other = file.map(Document.init(file:)) ?? Document(file: nil)
        other.changed = changed
        other.freed = freed
        other.trailerChanges = trailerChanges
        other.nextNumber = nextNumber
        other.keptAside = keptAside
        other.sharedStreams = sharedStreams
        return other
    }

    /// The document read from `data`, the file this document was saved as, with what
    /// undo needs of this one: the objects added here that the save left out, and the
    /// streams imports share.
    public func rebased(onto data: Data) throws -> Document {
        let next = try Document(data: data)
        var aside = keptAside
        if let file {
            for (number, change) in changed where file.entry(number) == nil { aside[number] = change }
        }
        // Numbers given here stay taken: an undo may bring back an object not saved.
        next.nextNumber = max(next.nextNumber, nextNumber)
        next.keptAside = aside.filter { next.file?.entry($0.key) == nil }
        // (One not there now may come back with an undo: `sharedStream` looks.)
        next.sharedStreams = sharedStreams
        return next
    }

    /// The stream shared under `key`, if the document still has it as it was; else one
    /// of the file's, `length` bytes long, that has that content (a colour profile or a
    /// font an imported drawing or page brings, that the file has already).
    func sharedStream(_ key: SHA256.Digest, length: Int) -> ObjectID? {
        if let id = sharedStreams[key], exists(id), ObjectImporter.contentKey(object(id)) == key { return id }
        for number in fileStreams[length] ?? [] {
            let id = ObjectID(number, generation(of: number))
            guard changed[number] == nil, freed[number] == nil else { continue }
            if ObjectImporter.contentKey(object(id)) == key {
                sharedStreams[key] = id
                return id
            }
        }
        return nil
    }

    /// The file's streams that aren't drawings (forms), by the length of their bytes:
    /// found when an import first asks.
    private lazy var fileStreams: [Int: [Int]] = {
        guard let file else { return [:] }
        var streams: [Int: [Int]] = [:]
        for number in file.objectNumbers {
            guard let s = file.object(number: number).streamValue, s.dictionary.name("Subtype") != "Form",
                  s.dictionary.name("Type") != "XRef", s.dictionary.name("Type") != "ObjStm" else { continue }
            streams[s.encodedData.count, default: []].append(number)
        }
        return streams
    }()

    /// Offers `id`, a stream that refers to nothing, to later imports.
    func share(_ id: ObjectID, as key: SHA256.Digest) { sharedStreams[key] = id }

    private init(file: PDFFile?) {
        self.file = file
        nextNumber = max(1, file?.size ?? 1)
    }

    // MARK: Undo (a journal of changes)

    /// What one edit did to a document's objects: each object it touched as it was before
    /// and after. Undoing puts the objects back as they were; it doesn't depend on the
    /// document, so a change made before a save can be undone in the document read from the
    /// saved file (object numbers are kept by updates).
    public struct Change {
        enum State { case absent, object(generation: Int, PDFObject) }
        var before: [Int: State] = [:]
        var after: [Int: State] = [:]
        var trailerBefore: [PDFName: PDFObject] = [:]
        var trailerAfter: [PDFName: PDFObject] = [:]

        /// The numbers of the objects it changed.
        public var objectNumbers: Set<Int> { Set(before.keys) }
        public var isEmpty: Bool { before.isEmpty && trailerBefore == trailerAfter }
    }

    private var recording: Change?

    /// Runs `body`, which changes the document, and returns what it changed. Changes
    /// can't be recorded inside one another.
    @discardableResult
    public func recordingChange(_ body: () throws -> Void) rethrows -> Change {
        precondition(recording == nil, "changes are recorded one at a time")
        recording = Change(trailerBefore: trailerChanges)
        defer { recording = nil }
        do { try body() } catch {
            // Put back what the failed edit did, so an edit is all or nothing.
            let partial = finishRecording()
            undo(partial)
            throw error
        }
        return finishRecording()
    }

    private func finishRecording() -> Change {
        guard var change = recording else { return Change() }
        recording = nil
        for number in change.before.keys { change.after[number] = state(of: number) }
        change.trailerAfter = trailerChanges
        // An object set to what it was isn't a change.
        for number in change.before.keys where Self.same(change.before[number]!, change.after[number]!) {
            change.before[number] = nil
            change.after[number] = nil
        }
        return change
    }

    /// Puts the objects `change` touched back as they were before it.
    public func undo(_ change: Change) { apply(change.before, trailer: change.trailerBefore) }

    /// Makes `change` again, after it was undone.
    public func redo(_ change: Change) { apply(change.after, trailer: change.trailerAfter) }

    private func apply(_ states: [Int: Change.State], trailer: [PDFName: PDFObject]) {
        for (number, state) in states {
            record(number)
            switch state {
            case .absent:
                free(ObjectID(number, generation(of: number)))
            case .object(let generation, let value):
                freed[number] = nil
                // Back as the file has it: nothing to write.
                if let file, file.generation(of: number) == generation, file.entry(number).map({ if case .free = $0 { return false } else { return true } }) == true,
                   Serializer.bytes(of: file.object(number: number)) == Serializer.bytes(of: value) {
                    changed[number] = nil
                    continue
                }
                // With the generation it had: the references to it name that one, even if a
                // save in between wrote it as free (when it would be reused with the next).
                changed[number] = (generation, value)
                nextNumber = max(nextNumber, number + 1)
            }
        }
        trailerChanges = trailer
        // What's back may refer to objects a save in between left out.
        var queue: [PDFObject] = states.values.compactMap { if case .object(_, let v) = $0 { return v } else { return nil } }
        while let value = queue.popLast() {
            switch value {
            case .reference(let id):
                guard !exists(id), let kept = keptAside[id.number] else { continue }
                changed[id.number] = kept
                freed[id.number] = nil
                nextNumber = max(nextNumber, id.number + 1)
                queue.append(kept.object)
            case .array(let items): queue += items
            case .dictionary(let d): d.forEach { queue.append($0.value) }
            case .stream(let s): s.dictionary.forEach { queue.append($0.value) }
            default: break
            }
        }
        pageCache = nil
    }

    private func record(_ number: Int) {
        guard recording != nil, recording!.before[number] == nil else { return }
        recording!.before[number] = state(of: number)
    }

    private func state(of number: Int) -> Change.State {
        let id = reference(to: number)
        return exists(id) ? .object(generation: id.generation, object(id)) : .absent
    }

    private static func same(_ a: Change.State, _ b: Change.State) -> Bool {
        switch (a, b) {
        case (.absent, .absent): return true
        case let (.object(g1, v1), .object(g2, v2)): return g1 == g2 && Serializer.bytes(of: v1) == Serializer.bytes(of: v2)
        default: return false
        }
    }

    /// Whether anything was changed.
    public var hasChanges: Bool { !changed.isEmpty || !freed.isEmpty || !trailerChanges.isEmpty }

    // MARK: Page list (cached between changes)

    var cachedPageIDs: [ObjectID]? {
        get { pageCache }
        set { pageCache = newValue }
    }

    // MARK: Saving

    /// The bytes to append to the file: changed and new objects, a cross-reference section
    /// of the kind the file's last one is, and a trailer pointing back at it (7.5.6).
    public func incrementalUpdate() throws -> Data {
        guard let file else { throw PalimpsestError.refused("a new document has no file to update: use rewrittenData()") }
        if file.isEncrypted { throw PalimpsestError.encrypted }
        // Other readers may read a damaged file otherwise than the repair scan did (an
        // older revision of an object, say). An update on top would make every reader
        // take the scan's reading, objects the editor never touched included; a file
        // that needed repair is written whole, when the app decides to.
        if file.wasRepaired { throw PalimpsestError.damaged(file.warnings.first ?? "its cross-reference is damaged") }
        return Data(IncrementalWriter(document: self, file: file, leavingOut: leftOut).write())
    }

    /// Changed objects an update doesn't write: new ones nothing uses
    /// (`unreferencedNewObjects`), and ones set to what the file already has (a radio
    /// button set /Off that was off), which would only make the file bigger.
    var leftOut: Set<Int> {
        guard let file else { return [] }
        var left = unreferencedNewObjects
        for (number, change) in changed where file.entry(number) != nil && change.generation == file.generation(of: number) {
            if file.object(number: number) == change.object { left.insert(number) }
        }
        return left
    }

    /// Whether an update would write anything.
    var updateWritesSomething: Bool {
        !freed.isEmpty || !trailerChanges.isEmpty || !Set(changed.keys).subtracting(leftOut).isEmpty
    }

    /// Objects added here (numbers the file has no entry for) that nothing else to be
    /// written refers to, such as a drawing replaced before the save: an update leaves
    /// them out. (No object in the file refers to one: see `add`.)
    var unreferencedNewObjects: Set<Int> {
        guard let file else { return [] }
        let added = Set(changed.keys.filter { file.entry($0) == nil })
        guard !added.isEmpty else { return [] }
        var reached = Set<Int>()
        var queue: [PDFObject] = changed.filter { !added.contains($0.key) }.map(\.value.object) + Array(trailerChanges.values)
        while let value = queue.popLast() {
            switch value {
            case .reference(let id):
                if added.contains(id.number), reached.insert(id.number).inserted, let c = changed[id.number] { queue.append(c.object) }
            case .array(let items): queue += items
            case .dictionary(let d): d.forEach { queue.append($0.value) }
            case .stream(let s): s.dictionary.forEach { queue.append($0.value) }
            default: break
            }
        }
        return added.subtracting(reached)
    }

    /// The file's bytes followed by `incrementalUpdate()`, checked by reading them back.
    /// A new document is written whole.
    public func savedData() throws -> Data {
        guard let file else { return try rewrittenData() }
        guard hasChanges, updateWritesSomething else { return file.data }
        var data = file.data
        data.append(try incrementalUpdate())
        try verify(data)
        return data
    }

    /// A new file holding only the objects reachable from the catalog and /Info,
    /// renumbered from 1, with one classic cross-reference table.
    public func rewrittenData() throws -> Data {
        if isEncrypted { throw PalimpsestError.encrypted }
        let data = Data(try Rewriter(source: self, version: file?.headerVersion ?? "1.7").write())
        _ = try check(data, expectingPages: try pageCount)
        return data
    }

    /// Reads `data` back: every changed object must read back as written and every freed
    /// one as free, and the page count must be the document's.
    private func verify(_ data: Data) throws {
        let reread = try check(data, expectingPages: try pageCount)
        let leftOut = leftOut
        for (number, change) in changed where !leftOut.contains(number) {
            let back = reread.object(number: number)
            guard Serializer.bytes(of: back) == Serializer.bytes(of: change.object) else {
                throw PalimpsestError.verificationFailed("object \(number) reads back differently")
            }
        }
        for number in freed.keys where !reread.object(number: number).isNull {
            throw PalimpsestError.verificationFailed("object \(number) is still in use")
        }
    }

    private func check(_ data: Data, expectingPages pages: Int) throws -> PDFFile {
        let reread: PDFFile
        do { reread = try PDFFile(data: data) } catch {
            throw PalimpsestError.verificationFailed("unreadable: \(error)")
        }
        guard !reread.wasRepaired else { throw PalimpsestError.verificationFailed("its cross-reference is damaged") }
        let count = try Document(file: reread).pageCount
        guard count == pages else {
            throw PalimpsestError.verificationFailed("\(count) pages instead of \(pages)")
        }
        return reread
    }

    // MARK: Writing helpers

    /// Changed and added objects, by number.
    var changedObjects: [(ObjectID, PDFObject)] {
        changed.keys.sorted().map { (ObjectID($0, changed[$0]!.generation), changed[$0]!.object) }
    }

    var freedObjects: [(number: Int, generation: Int)] {
        freed.keys.sorted().map { ($0, freed[$0]!) }
    }

    /// A number for an object only the writer adds (the cross-reference stream).
    func reserveNumber() -> Int { takeNumber() }

    // MARK: Metadata

    /// Sets /ModDate in /Info (creating /Info if there is none) and xmp:ModifyDate and
    /// xmp:MetadataDate in the catalog's XMP metadata, if it has any that can be read
    /// (14.3).
    public func setModificationDate(_ date: Date) {
        let stamp = PDFObject.date(date)
        if let infoID = trailer.reference("Info"), var info = object(infoID).dictionaryValue {
            info["ModDate"] = stamp
            set(infoID, to: .dictionary(info))
        } else {
            var info = trailer["Info"]?.dictionaryValue ?? [:]
            info["ModDate"] = stamp
            trailerChanges["Info"] = .reference(add(.dictionary(info)))
        }
        guard let catalogID, let catalog = object(catalogID).dictionaryValue,
              let metadataID = catalog.reference("Metadata"),
              case .stream(var metadata) = object(metadataID),
              // (Read as far as it goes: Flate data without its end marker is common.)
              let decoded = try? Filters.decoding(metadata.encodedData, dictionary: resolvingFilters(metadata.dictionary)).data,
              var xml = String(data: decoded, encoding: .utf8), let end = xml.range(of: "</rdf:RDF>", options: .backwards) else { return }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        let iso = formatter.string(from: date)
        let original = xml
        // Metadata without the date, beside an /Info with one, would disagree with it, which
        // PDF/A forbids (ISO 19005-1, 6.7.3).
        let prefixes = Self.prefixes(of: "http://ns.adobe.com/xap/1.0/", in: xml)
        if !prefixes.contains(where: { xml.range(of: "[<\\s]\($0):ModifyDate[\\s=/>]", options: .regularExpression) != nil }) {
            var about = "rdf:about=\"\""
            if let first = xml.range(of: "rdf:about=(\"[^\"]*\"|'[^']*')", options: .regularExpression) { about = String(xml[first]) }
            xml.insert(contentsOf: "<rdf:Description \(about) xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\">"
                + "<xmp:ModifyDate>\(iso)</xmp:ModifyDate></rdf:Description>\n", at: end.lowerBound)
        }
        // As an element, empty or not, or an attribute in either kind of quotes.
        for prefix in prefixes {
            for key in ["\(prefix):ModifyDate", "\(prefix):MetadataDate"] {
                for (pattern, new) in [("<\(key)\\s*/>", "<\(key)>\(iso)</\(key)>"), ("(<\(key)(?:\\s[^>/]*)?>)[^<]*(</\(key)\\s*>)", "$1\(iso)$2"),
                                       ("(\\s\(key)\\s*=\\s*\")[^\"]*(\")", "$1\(iso)$2"), ("(\\s\(key)\\s*=\\s*')[^']*(')", "$1\(iso)$2")] {
                    xml = xml.replacingOccurrences(of: pattern, with: new, options: .regularExpression)
                }
            }
        }
        guard xml != original else { return }
        metadata.dictionary["Filter"] = nil
        metadata.dictionary["DecodeParms"] = nil
        metadata.encodedData = Data(xml.utf8)
        set(metadataID, to: .stream(metadata))
    }

    /// The prefixes an XML text binds to `namespace` (older files write xap: for xmp:).
    private static func prefixes(of namespace: String, in xml: String) -> [String] {
        let pattern = "xmlns:([A-Za-z_][A-Za-z0-9_-]*)\\s*=\\s*[\"']\(NSRegularExpression.escapedPattern(for: namespace))[\"']"
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let found = expression.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
            .compactMap { Range($0.range(at: 1), in: xml).map { String(xml[$0]) } }
        return Array(Set(found)).sorted()
    }
}
