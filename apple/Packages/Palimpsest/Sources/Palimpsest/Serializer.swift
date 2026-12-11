// SPDX-License-Identifier: GPL-3.0-or-later
//
// Writing objects (ISO 32000-2, 7.3) in a canonical form that reads back equal.

import Foundation

enum Serializer {
    /// `object` as PDF syntax.
    static func bytes(of object: PDFObject) -> [UInt8] {
        var out: [UInt8] = []
        write(object, to: &out)
        return out
    }

    /// "n g obj", the object, "endobj", with line breaks.
    static func indirect(_ id: ObjectID, _ object: PDFObject, to out: inout [UInt8]) {
        out += Array("\(id.number) \(id.generation) obj\n".utf8)
        write(object, to: &out)
        out += Array("\nendobj\n".utf8)
    }

    static func write(_ object: PDFObject, to out: inout [UInt8]) {
        switch object {
        case .null: out += Array("null".utf8)
        case .bool(let v): out += Array((v ? "true" : "false").utf8)
        case .integer(let v): out += Array(String(v).utf8)
        case .real(let v): out += Array(real(v).utf8)
        case .name(let n): writeName(n, to: &out)
        case .string(let s): writeString(s, to: &out)
        case .reference(let id): out += Array("\(id.number) \(id.generation) R".utf8)
        case .array(let items):
            out.append(0x5B)
            for (i, item) in items.enumerated() {
                if i > 0 { out.append(0x20) }
                write(item, to: &out)
            }
            out.append(0x5D)
        case .dictionary(let d): writeDictionary(d, to: &out)
        case .stream(let s):
            var dictionary = s.dictionary
            dictionary["Length"] = .integer(s.encodedData.count)
            writeDictionary(dictionary, to: &out)
            out += Array("\nstream\n".utf8)
            out += s.encodedData
            out += Array("\nendstream".utf8)
        }
    }

    private static func writeDictionary(_ d: PDFDictionary, to out: inout [UInt8]) {
        out += [0x3C, 0x3C]
        for (key, value) in d where !value.isNull {
            writeName(key, to: &out)
            out.append(0x20)
            write(value, to: &out)
            out.append(0x20)
        }
        if out.last == 0x20 { out.removeLast() }
        out += [0x3E, 0x3E]
    }

    /// A real with at most 6 decimals and no exponent (7.3.3).
    static func real(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        if text == "-0" || text.isEmpty { text = "0" }
        return text
    }

    static func writeName(_ name: PDFName, to out: inout [UInt8]) {
        out.append(0x2F)
        for b in name.bytes {
            if b < 0x21 || b > 0x7E || b == 0x23 || Bytes.isDelimiter(b) {
                out += Array(String(format: "#%02X", b).utf8)
            } else {
                out.append(b)
            }
        }
    }

    static func writeString(_ s: PDFString, to out: inout [UInt8]) {
        if s.isHex {
            out.append(0x3C)
            for b in s.bytes { out += Array(String(format: "%02X", b).utf8) }
            out.append(0x3E)
            return
        }
        out.append(0x28)
        for b in s.bytes {
            switch b {
            case 0x28, 0x29, 0x5C: out += [0x5C, b]
            case 0x0D: out += [0x5C, 0x72] // a raw CR would be read back as LF
            case 0x0A: out += [0x5C, 0x6E]
            default: out.append(b)
            }
        }
        out.append(0x29)
    }
}
