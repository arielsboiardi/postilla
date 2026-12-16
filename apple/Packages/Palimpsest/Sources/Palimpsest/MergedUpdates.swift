// Merging the updates of one editing session into one (DESIGN.md, "Merging a session's
// saves"). Saves while a file is open are working saves: when it closes, the file can
// be its bytes as opened plus one update with what they changed in all.

import Foundation

extension Document {
    /// `current`, which is `start` with updates added at its end (7.5.6), as `start` with
    /// one update holding what those updates changed in all. A reader sees the same
    /// objects under the same numbers; objects the updates added that nothing uses any
    /// more, and objects changed and then set back, are left out. `start`'s bytes are kept.
    ///
    /// Returns `current` itself when merging wouldn't make it smaller. Throws when
    /// `current` isn't `start` with updates added, or when either can't take an update
    /// (damaged, encrypted), or when the merged file doesn't read as `current` does.
    public static func mergingUpdates(of current: Data, since start: Data) throws -> Data {
        guard current.count > start.count, current.starts(with: start) else {
            throw PalimpsestError.refused("the file isn't the one opened with updates added")
        }
        let before = try PDFFile(data: start), after = try PDFFile(data: current)
        if before.isEncrypted || after.isEncrypted { throw PalimpsestError.encrypted }
        if before.wasRepaired || after.wasRepaired {
            throw PalimpsestError.damaged("its cross-reference is damaged")
        }
        // Whether an entry of `current` is one `start` already has (its bytes are in
        // `start`), rather than one an update wrote.
        func inStart(_ entry: XrefEntry) -> Bool {
            switch entry {
            case .free: return false
            case .inUse(let offset, _): return offset < start.count
            case .compressed(let stream, _):
                if case .inUse(let offset, _)? = after.entry(stream) { return offset < start.count }
                return false
            }
        }

        let merged = try Document(data: start)
        merged.reserveNumbers(below: after.size)
        var written: [Int] = []
        for number in after.entries.keys.sorted() {
            let now = after.entry(number)!, was = before.entry(number)
            if now == was { continue }
            // An entry pointing into `start` that isn't `start`'s own: the updates aren't
            // added to `start` the way an update is.
            if inStart(now) { throw PalimpsestError.refused("an update points at object \(number) as an older version had it") }
            switch now {
            case .free:
                if was?.isFree ?? true { continue }
                do { merged.free(ObjectID(number, before.generation(of: number))) }
            case .inUse, .compressed:
                if let was, !was.isFree, was.generation != now.generation {
                    throw PalimpsestError.unsupported("object \(number) was given a new generation")
                }
                let value = after.object(number: number)
                try after.requireReadable(.reference(ObjectID(number, now.generation)))
                // The updates' own cross-reference streams and object streams aren't objects
                // of the document: the merged update writes its own.
                if Self.isCrossReferenceStream(value) { continue }
                merged.set(ObjectID(number, now.generation), to: value)
                written.append(number)
            }
        }
        for key in after.trailer.keys where !PDFFile.structuralKeys.contains(key) && key != "Size" && key != "ID" {
            guard after.trailer[key] != before.trailer[key] else { continue }
            guard key == "Root" || key == "Info" else {
                throw PalimpsestError.unsupported("the updates change the trailer's /\(key.string)")
            }
            merged.trailerChanges[key] = after.trailer[key]
        }

        let data = try merged.savedData()
        guard data.count < current.count else { return current }

        // The merged file reads as `current`: every object the same, under the same number.
        let result = try PDFFile(data: data)
        let leftOut = merged.leftOut
        for number in Set(after.entries.keys).union(result.entries.keys) {
            if let now = after.entry(number), inStart(now) {
                // Untouched by the updates: where `start` has it.
                guard result.entry(number) == now else { throw PalimpsestError.verificationFailed("object \(number) moved") }
            } else if written.contains(number), !leftOut.contains(number) {
                guard Serializer.bytes(of: result.object(number: number)) == Serializer.bytes(of: after.object(number: number)) else {
                    throw PalimpsestError.verificationFailed("object \(number) differs")
                }
            } else if let entry = result.entry(number), !entry.isFree, !Self.isCrossReferenceStream(result.object(number: number)) {
                // Set back to what `start` has, or else not in use.
                guard entry == before.entry(number),
                      Serializer.bytes(of: before.object(number: number)) == Serializer.bytes(of: after.object(number: number)) else {
                    throw PalimpsestError.verificationFailed("object \(number) is in use")
                }
            }
        }
        for key in ["Root", "Info"] as [PDFName] where result.trailer[key] != after.trailer[key] {
            throw PalimpsestError.verificationFailed("the trailer's /\(key.string) differs")
        }
        return data
    }

    /// A cross-reference stream or an object stream: part of how a file is stored, not an
    /// object of the document. A merged update writes its own.
    private static func isCrossReferenceStream(_ value: PDFObject) -> Bool {
        guard case .stream(let s) = value, let type = s.dictionary["Type"]?.nameValue else { return false }
        return type == "XRef" || type == "ObjStm"
    }
}

private extension XrefEntry {
    var isFree: Bool { if case .free = self { true } else { false } }
}
