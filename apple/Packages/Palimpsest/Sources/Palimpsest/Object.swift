// SPDX-License-Identifier: GPL-3.0-or-later
//
// PDF objects (ISO 32000-2, 7.3).

import CoreGraphics
import Foundation

/// An indirect object's number and generation (7.3.10).
public struct ObjectID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var number: Int
    public var generation: Int

    public init(_ number: Int, _ generation: Int = 0) {
        self.number = number
        self.generation = generation
    }

    public init(number: Int, generation: Int = 0) {
        self.init(number, generation)
    }

    public static func < (a: ObjectID, b: ObjectID) -> Bool {
        (a.number, a.generation) < (b.number, b.generation)
    }

    public var description: String { "\(number) \(generation) R" }
}

/// A name object (7.3.5): its bytes, after any #xx escapes are decoded.
public struct PDFName: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var bytes: [UInt8]

    public init(bytes: [UInt8]) { self.bytes = bytes }
    public init(_ string: String) { bytes = Array(string.utf8) }
    public init(stringLiteral value: String) { self.init(value) }

    /// The name as text (names are UTF-8 by convention).
    public var string: String { String(decoding: bytes, as: UTF8.self) }
    public var description: String { "/" + string }
}

/// A string object (7.3.4): its bytes, and whether it was written in hex.
public struct PDFString: Hashable, Sendable, CustomStringConvertible {
    public var bytes: [UInt8]
    /// Written as <…> rather than (…). Only a matter of form: equal strings compare equal.
    public var isHex: Bool

    public init(bytes: [UInt8], isHex: Bool = false) {
        self.bytes = bytes
        self.isHex = isHex
    }

    /// A text string (7.9.2.2): PDFDocEncoding when every character has a code there,
    /// UTF-16BE with a byte-order mark otherwise.
    public init(text: String) {
        if let encoded = PDFDocEncoding.encode(text) {
            self.init(bytes: encoded)
        } else {
            var bytes: [UInt8] = [0xFE, 0xFF]
            for unit in text.utf16 { bytes.append(UInt8(unit >> 8)); bytes.append(UInt8(unit & 0xFF)) }
            self.init(bytes: bytes)
        }
    }

    /// A date string (7.9.4): D:YYYYMMDDHHmmSS+HH'mm'.
    public init(date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : (offset == 0 ? "Z" : "+")
        var text = String(format: "D:%04d%02d%02d%02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        text += sign
        if offset != 0 {
            text += String(format: "%02d'%02d'", abs(offset) / 3600, (abs(offset) % 3600) / 60)
        }
        self.init(bytes: Array(text.utf8))
    }

    /// The string read as a text string (7.9.2.2): UTF-16BE or UTF-8 with a byte-order
    /// mark, or PDFDocEncoding.
    public var text: String {
        if bytes.starts(with: [0xFE, 0xFF]) {
            var units: [UInt16] = []
            var i = 2
            while i + 1 < bytes.count {
                units.append(UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]))
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(decoding: bytes.dropFirst(3), as: UTF8.self)
        }
        return PDFDocEncoding.decode(bytes)
    }

    public static func == (a: PDFString, b: PDFString) -> Bool { a.bytes == b.bytes }
    public func hash(into hasher: inout Hasher) { hasher.combine(bytes) }

    public var description: String { "(" + text + ")" }
}

/// A dictionary object (7.3.7). Keeps its keys in the order they were read or set, so
/// that objects are written back in a recognizable form; equality ignores the order.
public struct PDFDictionary: Hashable, Sendable, ExpressibleByDictionaryLiteral, Sequence {
    private var storage: [PDFName: PDFObject] = [:]
    private var order: [PDFName] = []

    public init() {}

    public init(dictionaryLiteral elements: (PDFName, PDFObject)...) {
        for (key, value) in elements { self[key] = value }
    }

    public init(_ pairs: [(PDFName, PDFObject)]) {
        for (key, value) in pairs { self[key] = value }
    }

    /// The value for `key`, as written: a reference is not resolved. Setting nil removes
    /// the entry.
    public subscript(key: PDFName) -> PDFObject? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { order.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                order.removeAll { $0 == key }
            }
        }
    }

    public var keys: [PDFName] { order }
    public var count: Int { order.count }
    public var isEmpty: Bool { order.isEmpty }

    public func makeIterator() -> AnyIterator<(key: PDFName, value: PDFObject)> {
        var index = 0
        let order = order, storage = storage
        return AnyIterator {
            guard index < order.count else { return nil }
            defer { index += 1 }
            return (order[index], storage[order[index]]!)
        }
    }

    public static func == (a: PDFDictionary, b: PDFDictionary) -> Bool { a.storage == b.storage }
    public func hash(into hasher: inout Hasher) { hasher.combine(storage) }

    // Typed reads of direct values (references are not resolved: see `Document.resolve`).
    public func name(_ key: PDFName) -> PDFName? { self[key]?.nameValue }
    public func integer(_ key: PDFName) -> Int? { self[key]?.integerValue }
    public func number(_ key: PDFName) -> Double? { self[key]?.numberValue }
    public func reference(_ key: PDFName) -> ObjectID? { self[key]?.referenceValue }
}

/// A stream object (7.3.8): its dictionary, and its data as it is in the file (still
/// encoded with its /Filter). /Length is written from the data when the stream is saved.
public struct PDFStream: Hashable, Sendable {
    public var dictionary: PDFDictionary
    public var encodedData: Data

    public init(dictionary: PDFDictionary, encodedData: Data) {
        self.dictionary = dictionary
        self.encodedData = encodedData
    }

    /// A stream holding `data`, compressed with FlateDecode if that makes it smaller.
    public init(dictionary: PDFDictionary = [:], data: Data, compress: Bool = true) {
        var dictionary = dictionary
        if compress, let deflated = try? Flate.deflate(data), deflated.count < data.count {
            dictionary["Filter"] = .name("FlateDecode")
            dictionary["DecodeParms"] = nil
            self.init(dictionary: dictionary, encodedData: deflated)
        } else {
            dictionary["Filter"] = nil
            dictionary["DecodeParms"] = nil
            self.init(dictionary: dictionary, encodedData: data)
        }
    }

    /// The data with its filters undone. Palimpsest decodes FlateDecode and LZWDecode
    /// (with PNG and TIFF predictors), ASCIIHexDecode, ASCII85Decode and RunLengthDecode;
    /// other filters, and ones that are references, throw `PalimpsestError.unsupported`
    /// (`ObjectSource.decodedData(of:)` follows references). Data cut short throws too.
    public func decodedData() throws -> Data {
        try Filters.decode(encodedData, dictionary: dictionary)
    }

    /// Whether `decodedData()` can undo this stream's filters.
    public var canDecode: Bool { Filters.canDecode(dictionary) }
}

/// Any PDF object (7.3).
public indirect enum PDFObject: Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case string(PDFString)
    case name(PDFName)
    case array([PDFObject])
    case dictionary(PDFDictionary)
    /// Only as the value of an indirect object.
    case stream(PDFStream)
    case reference(ObjectID)

    public var isNull: Bool { if case .null = self { return true } else { return false } }
    public var boolValue: Bool? { if case .bool(let v) = self { return v } else { return nil } }
    public var integerValue: Int? {
        switch self {
        case .integer(let v): return v
        case .real(let v) where v == v.rounded() && abs(v) < 1e15: return Int(v)
        default: return nil
        }
    }
    public var numberValue: Double? {
        switch self {
        case .integer(let v): return Double(v)
        case .real(let v): return v
        default: return nil
        }
    }
    public var nameValue: PDFName? { if case .name(let v) = self { return v } else { return nil } }
    public var stringValue: PDFString? { if case .string(let v) = self { return v } else { return nil } }
    /// A text string's text (7.9.2.2).
    public var textValue: String? { stringValue?.text }
    public var arrayValue: [PDFObject]? { if case .array(let v) = self { return v } else { return nil } }
    /// A dictionary, or a stream's dictionary.
    public var dictionaryValue: PDFDictionary? {
        switch self {
        case .dictionary(let v): return v
        case .stream(let v): return v.dictionary
        default: return nil
        }
    }
    public var streamValue: PDFStream? { if case .stream(let v) = self { return v } else { return nil } }
    public var referenceValue: ObjectID? { if case .reference(let v) = self { return v } else { return nil } }

    /// A text string (7.9.2.2).
    public static func text(_ text: String) -> PDFObject { .string(PDFString(text: text)) }
    /// A date string (7.9.4).
    public static func date(_ date: Date) -> PDFObject { .string(PDFString(date: date)) }
    /// An array of numbers, written as integers when they are whole.
    public static func numbers(_ values: [Double]) -> PDFObject { .array(values.map(number)) }
    /// A number an app computed, rounded to 6 decimals, and an integer when it's whole.
    public static func number(_ value: Double) -> PDFObject {
        guard value.isFinite else { return .integer(0) }
        let value = abs(value) < 1e9 ? (value * 1e6).rounded() / 1e6 : value
        return value == value.rounded() && abs(value) < 1e15 ? .integer(Int(value)) : .real(value)
    }
    /// A rectangle (7.9.5): [llx lly urx ury].
    public static func rect(_ rect: CGRect) -> PDFObject {
        let r = rect.standardized
        return numbers([Double(r.minX), Double(r.minY), Double(r.maxX), Double(r.maxY)])
    }

    /// The value as a rectangle (7.9.5), normalized.
    public var rectValue: CGRect? {
        guard let values = arrayValue?.compactMap(\.numberValue), values.count == 4 else { return nil }
        return CGRect(x: min(values[0], values[2]), y: min(values[1], values[3]),
                      width: abs(values[2] - values[0]), height: abs(values[3] - values[1]))
    }
}

extension PDFObject: ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral {
    public init(integerLiteral value: Int) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .real(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: PDFObject...) { self = .array(elements) }
}

/// Palimpsest's errors.
public enum PalimpsestError: Error, Equatable, CustomStringConvertible {
    /// The file is encrypted: Palimpsest v1 doesn't write encrypted files.
    case encrypted
    /// The file can't be read, even by the repair scan.
    case malformed(String)
    /// Something valid that Palimpsest doesn't handle.
    case unsupported(String)
    /// A page index outside the document.
    case noSuchPage(Int)
    /// An object that should be there isn't, or isn't of the kind needed.
    case badObject(ObjectID, String)
    /// The change isn't allowed (for example removing a form field's widget).
    case refused(String)
    /// The written file didn't read back as written; nothing should be saved.
    case verificationFailed(String)
    /// The file needed repair to be read: it can't take an incremental update
    /// (`rewrittenData()` writes it whole).
    case damaged(String)

    public var description: String {
        switch self {
        case .encrypted: return "The file is encrypted."
        case .malformed(let why): return "The file is damaged: \(why)"
        case .unsupported(let what): return "Not supported: \(what)"
        case .noSuchPage(let index): return "There is no page \(index)."
        case .badObject(let id, let why): return "Object \(id.number) \(id.generation): \(why)"
        case .refused(let why): return "Refused: \(why)"
        case .verificationFailed(let why): return "The saved file didn't check out: \(why)"
        case .damaged(let why): return "The file is damaged (\(why)): it can only be written whole."
        }
    }
}
