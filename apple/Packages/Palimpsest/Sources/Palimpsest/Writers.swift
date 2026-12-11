// SPDX-License-Identifier: GPL-3.0-or-later
//
// Incremental updates (ISO 32000-2, 7.5.6) and whole new files.

import CryptoKit
import Foundation

/// Writes a document's changes as an incremental update.
struct IncrementalWriter {
    let document: Document
    let file: PDFFile

    func write() -> [UInt8] {
        var out: [UInt8] = []
        let base = file.bytes.count
        if let last = file.bytes.last, last != 0x0A && last != 0x0D { out.append(0x0A) }

        enum Entry { case used(offset: Int, generation: Int), free(next: Int, generation: Int) }
        var entries: [Int: Entry] = [:]

        for (id, object) in document.changedObjects {
            entries[id.number] = .used(offset: base + out.count, generation: id.generation)
            Serializer.indirect(id, object, to: &out)
        }

        // A file whose cross-reference was rebuilt: list every object in use, so that
        // readers never consult the damaged section (no /Prev).
        let complete = file.wasRepaired
        var compressed: [Int: (stream: Int, index: Int)] = [:]
        if complete {
            for number in file.objectNumbers where entries[number] == nil && document.freedObjects.first(where: { $0.number == number }) == nil {
                switch file.entry(number) {
                case .inUse(let offset, let generation)?: entries[number] = .used(offset: offset, generation: generation)
                case .compressed(let stream, let index)?: compressed[number] = (stream, index)
                default: break
                }
            }
        }

        // Freed objects: generation + 1, linked through object 0 (7.5.4).
        let freed = document.freedObjects
        for (i, f) in freed.enumerated() {
            let next = i + 1 < freed.count ? freed[i + 1].number : 0
            entries[f.number] = .free(next: next, generation: min(f.generation + 1, 65535))
        }
        entries[0] = .free(next: freed.first?.number ?? 0, generation: 65535)

        var trailer = PDFDictionary()
        let t = document.trailer
        for (key, value) in t where !PDFFile.structuralKeys.contains(key) && key != "Size" && key != "ID" {
            trailer[key] = value
        }
        trailer["ID"] = Self.identifier(previous: t["ID"], seed: out)
        if !complete { trailer["Prev"] = .integer(file.lastSectionOffset) }

        let useStream = file.lastSectionKind == .stream || !compressed.isEmpty
        let sectionOffset = base + out.count
        if useStream {
            let number = document.reserveNumber()
            entries[number] = .used(offset: sectionOffset, generation: 0)
            let size = max(document.size, file.size)
            let maxOffset = sectionOffset
            var width = 1
            while maxOffset >> (8 * width) > 0 { width += 1 }
            width = max(width, (compressed.values.map(\.stream).max() ?? 0) > 0xFFFF ? 4 : width)
            var rows: [UInt8] = []
            var index: [PDFObject] = []
            let numbers = Set(entries.keys).union(compressed.keys).sorted()
            for run in Self.runs(numbers) {
                index += [.integer(run.first!), .integer(run.count)]
                for number in run {
                    func put(_ value: Int, _ bytes: Int) {
                        for k in stride(from: bytes - 1, through: 0, by: -1) { rows.append(UInt8((value >> (8 * k)) & 0xFF)) }
                    }
                    if let c = compressed[number] {
                        put(2, 1); put(c.stream, width); put(c.index, 2)
                    } else {
                        switch entries[number]! {
                        case .used(let offset, let generation): put(1, 1); put(offset, width); put(generation, 2)
                        case .free(let next, let generation): put(0, 1); put(next, width); put(generation, 2)
                        }
                    }
                }
            }
            var d = trailer
            d["Type"] = .name("XRef")
            d["Size"] = .integer(size)
            d["W"] = .array([1, .integer(width), 2])
            d["Index"] = .array(index)
            let stream = PDFStream(dictionary: d, data: Data(rows))
            Serializer.indirect(ObjectID(number, 0), .stream(stream), to: &out)
        } else {
            out += Array("xref\n".utf8)
            for run in Self.runs(entries.keys.sorted()) {
                out += Array("\(run.first!) \(run.count)\n".utf8)
                for number in run {
                    switch entries[number]! {
                    case .used(let offset, let generation):
                        out += Array(String(format: "%010d %05d n\r\n", offset, generation).utf8)
                    case .free(let next, let generation):
                        out += Array(String(format: "%010d %05d f\r\n", next, generation).utf8)
                    }
                }
            }
            var d = PDFDictionary()
            d["Size"] = .integer(max(document.size, file.size))
            for (key, value) in trailer { d[key] = value }
            out += Array("trailer\n".utf8)
            Serializer.write(.dictionary(d), to: &out)
            out.append(0x0A)
        }
        out += Array("startxref\n\(sectionOffset)\n%%EOF\n".utf8)
        return out
    }

    /// Runs of consecutive numbers.
    static func runs(_ sorted: [Int]) -> [[Int]] {
        var runs: [[Int]] = []
        for n in sorted {
            if let last = runs.last?.last, last + 1 == n { runs[runs.count - 1].append(n) } else { runs.append([n]) }
        }
        return runs
    }

    /// /ID (14.4): the first string kept, the second new for this version of the file.
    static func identifier(previous: PDFObject?, seed: [UInt8]) -> PDFObject {
        var hasher = Insecure.MD5()
        hasher.update(data: Data(String(Date().timeIntervalSince1970).utf8))
        hasher.update(data: Data(UUID().uuidString.utf8))
        hasher.update(data: Data(seed.prefix(4096)))
        let new = PDFString(bytes: Array(hasher.finalize()), isHex: true)
        if let items = previous?.arrayValue, items.count == 2, let first = items[0].stringValue {
            return .array([.string(first), .string(new)])
        }
        return .array([.string(new), .string(new)])
    }
}

/// Writes a whole new file from the objects reachable from the catalog and /Info.
struct Rewriter {
    let source: Document
    let version: String

    func write() -> [UInt8] {
        let trailer = source.trailer
        var numbers: [Int: Int] = [:] // old → new
        var order: [ObjectID] = []
        var queue: [ObjectID] = []
        func visit(_ object: PDFObject) {
            switch object {
            case .reference(let id):
                guard numbers[id.number] == nil, source.exists(id) else { return }
                numbers[id.number] = order.count + 1
                order.append(id)
                queue.append(id)
            case .array(let items): items.forEach(visit)
            case .dictionary(let d): d.forEach { visit($0.value) }
            case .stream(let s): s.dictionary.forEach { visit($0.value) }
            default: break
            }
        }
        if let root = trailer["Root"] { visit(root) }
        if let info = trailer["Info"] { visit(info) }
        var i = 0
        while i < queue.count {
            visit(source.object(queue[i]))
            i += 1
        }

        func renumber(_ object: PDFObject) -> PDFObject {
            switch object {
            case .reference(let id):
                guard let n = numbers[id.number] else { return .null }
                return .reference(ObjectID(n, 0))
            case .array(let items): return .array(items.map(renumber))
            case .dictionary(let d): return .dictionary(PDFDictionary(d.map { ($0.key, renumber($0.value)) }))
            case .stream(var s):
                s.dictionary = PDFDictionary(s.dictionary.map { ($0.key, renumber($0.value)) })
                return .stream(s)
            default: return object
            }
        }

        let headerVersion = (Double(version) ?? 0) > 1.7 ? version : "1.7"
        var out: [UInt8] = Array("%PDF-\(headerVersion)\n%".utf8) + [0xE2, 0xE3, 0xCF, 0xD3, 0x0A]
        var offsets: [Int] = []
        for (k, id) in order.enumerated() {
            offsets.append(out.count)
            Serializer.indirect(ObjectID(k + 1, 0), renumber(source.object(id)), to: &out)
        }
        let tableOffset = out.count
        out += Array("xref\n0 \(order.count + 1)\n0000000000 65535 f\r\n".utf8)
        for offset in offsets { out += Array(String(format: "%010d 00000 n\r\n", offset).utf8) }
        var d = PDFDictionary()
        d["Size"] = .integer(order.count + 1)
        if let root = trailer["Root"] { d["Root"] = renumber(root) }
        if let info = trailer["Info"] { d["Info"] = renumber(info) }
        let id = IncrementalWriter.identifier(previous: nil, seed: Array(out.prefix(4096)))
        d["ID"] = id
        out += Array("trailer\n".utf8)
        Serializer.write(.dictionary(d), to: &out)
        out += Array("\nstartxref\n\(tableOffset)\n%%EOF\n".utf8)
        return out
    }
}
