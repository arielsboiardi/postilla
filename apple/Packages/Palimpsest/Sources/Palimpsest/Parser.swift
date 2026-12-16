// SPDX-License-Identifier: GPL-3.0-or-later
//
// PDF syntax (ISO 32000-2, 7.2 and 7.3), read from raw bytes.

import Foundation

enum Bytes {
    static func isWhitespace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x0C || b == 0x00 }
    static func isDelimiter(_ b: UInt8) -> Bool {
        b == 0x28 || b == 0x29 || b == 0x3C || b == 0x3E || b == 0x5B || b == 0x5D || b == 0x7B || b == 0x7D
            || b == 0x2F || b == 0x25
    }
    static func isRegular(_ b: UInt8) -> Bool { !isWhitespace(b) && !isDelimiter(b) }
    static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x41...0x46: return b - 0x41 + 10
        case 0x61...0x66: return b - 0x61 + 10
        default: return nil
        }
    }

    /// The first index of `pattern` in `bytes[range]`, or nil.
    static func find(_ pattern: [UInt8], in bytes: [UInt8], range: Range<Int>) -> Int? {
        guard !pattern.isEmpty, range.count >= pattern.count else { return nil }
        let first = pattern[0]
        var i = range.lowerBound
        let last = range.upperBound - pattern.count
        while i <= last {
            if bytes[i] == first {
                var k = 1
                while k < pattern.count && bytes[i + k] == pattern[k] { k += 1 }
                if k == pattern.count { return i }
            }
            i += 1
        }
        return nil
    }

    /// The last index of `pattern` in `bytes[range]`, or nil.
    static func findLast(_ pattern: [UInt8], in bytes: [UInt8], range: Range<Int>) -> Int? {
        guard !pattern.isEmpty, range.count >= pattern.count else { return nil }
        var i = range.upperBound - pattern.count
        while i >= range.lowerBound {
            var k = 0
            while k < pattern.count && bytes[i + k] == pattern[k] { k += 1 }
            if k == pattern.count { return i }
            i -= 1
        }
        return nil
    }
}

/// A token of PDF syntax.
enum Token: Equatable {
    case integer(Int)
    case real(Double)
    case name(PDFName)
    case string(PDFString)
    case arrayOpen, arrayClose, dictionaryOpen, dictionaryClose
    /// Any other run of regular characters: true, false, null, R, obj, stream, xref…
    case keyword(String)
    case end
}

/// Reads tokens and objects from bytes. Never reads outside `bytes`; every error is
/// thrown, never a trap.
struct Parser {
    let bytes: [UInt8]
    var position: Int
    /// Reads an indirect /Length (stream lengths may be references).
    var resolveLength: ((ObjectID) -> Int?)?
    /// Syntax that isn't PDF's and was read as other readers do (a number such as 1.2.3):
    /// what was met, for a warning.
    private(set) var tolerated: [String] = []

    static let maximumDepth = 64

    init(bytes: [UInt8], position: Int = 0, resolveLength: ((ObjectID) -> Int?)? = nil) {
        self.bytes = bytes
        self.position = position
        self.resolveLength = resolveLength
    }

    var atEnd: Bool { position >= bytes.count }

    mutating func skipWhitespace() {
        while position < bytes.count {
            let b = bytes[position]
            if Bytes.isWhitespace(b) {
                position += 1
            } else if b == 0x25 { // % comment, to the end of the line
                while position < bytes.count && bytes[position] != 0x0A && bytes[position] != 0x0D { position += 1 }
            } else {
                return
            }
        }
    }

    // MARK: Tokens

    mutating func nextToken() throws -> Token {
        skipWhitespace()
        guard position < bytes.count else { return .end }
        let b = bytes[position]
        switch b {
        case 0x5B: position += 1; return .arrayOpen
        case 0x5D: position += 1; return .arrayClose
        case 0x3C:
            if position + 1 < bytes.count && bytes[position + 1] == 0x3C { position += 2; return .dictionaryOpen }
            return .string(try hexString())
        case 0x3E:
            if position + 1 < bytes.count && bytes[position + 1] == 0x3E { position += 2; return .dictionaryClose }
            position += 1
            throw PalimpsestError.malformed("stray '>' at \(position - 1)")
        case 0x28: return .string(try literalString())
        case 0x2F: return .name(name())
        case 0x29, 0x7B, 0x7D:
            position += 1
            return .keyword(String(UnicodeScalar(b)))
        default:
            let start = position
            while position < bytes.count && Bytes.isRegular(bytes[position]) { position += 1 }
            let word = bytes[start..<position]
            if let number = Self.number(word) { return number }
            if let number = Self.malformedNumber(word) {
                tolerated.append("'\(String(decoding: word, as: UTF8.self))' read as a number at \(start)")
                return number
            }
            return .keyword(String(decoding: word, as: UTF8.self))
        }
    }

    /// A number token (7.3.3): +17, -98, 34.5, -.002, 4., or nil if `word` isn't one.
    static func number(_ word: ArraySlice<UInt8>) -> Token? {
        var i = word.startIndex
        guard i < word.endIndex else { return nil }
        var negative = false
        if word[i] == 0x2B || word[i] == 0x2D {
            negative = word[i] == 0x2D
            i += 1
            // Some writers produce "--5"; read it as -5, as Acrobat does.
            while i < word.endIndex && (word[i] == 0x2D || word[i] == 0x2B) { i += 1 }
        }
        var digits = 0, sawDot = false, overflow = false
        let start = i
        var exact = 0
        while i < word.endIndex {
            let c = word[i]
            if Bytes.isDigit(c) {
                digits += 1
                if !sawDot {
                    let (m, o1) = exact.multipliedReportingOverflow(by: 10)
                    let (s, o2) = m.addingReportingOverflow(Int(c - 0x30))
                    if o1 || o2 { overflow = true } else { exact = s }
                }
            } else if c == 0x2E && !sawDot {
                sawDot = true
            } else {
                return nil
            }
            i += 1
        }
        guard digits > 0 else { return nil }
        if !sawDot && !overflow { return .integer(negative ? -exact : exact) }
        // The nearest double to the digits as written, so that it's written back the same.
        guard let value = Double("0" + String(decoding: word[start...], as: UTF8.self) + (sawDot ? "0" : "")) else { return nil }
        return .real(negative ? -value : value)
    }

    /// A number token written wrong, read as other readers do: an exponent (1.2e-5) as
    /// what it means, else the number it starts with (1.2.3 is 1.2, 12-34 is 12), a sign
    /// or a point alone as 0. nil if `word` isn't made of a number's characters.
    static func malformedNumber(_ word: ArraySlice<UInt8>) -> Token? {
        guard let first = word.first, isNumeric(first) else { return nil }
        let text = String(decoding: word, as: UTF8.self)
        if word.contains(where: { $0 == 0x65 || $0 == 0x45 }) {
            guard word.allSatisfy({ isNumeric($0) || $0 == 0x65 || $0 == 0x45 }), let value = Double(text), value.isFinite else { return nil }
            return .real(value)
        }
        guard word.allSatisfy(isNumeric) else { return nil }
        var end = word.endIndex
        while end > word.startIndex {
            if let token = number(word[word.startIndex..<end]) { return token }
            end -= 1
        }
        return .integer(0)
    }

    private static func isNumeric(_ b: UInt8) -> Bool { Bytes.isDigit(b) || b == 0x2B || b == 0x2D || b == 0x2E }

    private mutating func name() -> PDFName {
        position += 1 // "/"
        var out: [UInt8] = []
        while position < bytes.count && Bytes.isRegular(bytes[position]) {
            let b = bytes[position]
            if b == 0x23, position + 2 < bytes.count,
               let h = Bytes.hexValue(bytes[position + 1]), let l = Bytes.hexValue(bytes[position + 2]) {
                out.append(h << 4 | l)
                position += 3
            } else {
                out.append(b)
                position += 1
            }
        }
        return PDFName(bytes: out)
    }

    private mutating func literalString() throws -> PDFString {
        position += 1 // "("
        var out: [UInt8] = []
        var depth = 1
        while position < bytes.count {
            let b = bytes[position]
            position += 1
            switch b {
            case 0x5C: // backslash
                guard position < bytes.count else { break }
                let e = bytes[position]
                position += 1
                switch e {
                case 0x6E: out.append(0x0A)
                case 0x72: out.append(0x0D)
                case 0x74: out.append(0x09)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x0D: // line continuation
                    if position < bytes.count && bytes[position] == 0x0A { position += 1 }
                case 0x0A: break
                case 0x30...0x37:
                    var value = Int(e - 0x30)
                    var count = 1
                    while count < 3, position < bytes.count, bytes[position] >= 0x30, bytes[position] <= 0x37 {
                        value = value * 8 + Int(bytes[position] - 0x30)
                        position += 1
                        count += 1
                    }
                    out.append(UInt8(value & 0xFF))
                default: out.append(e) // \( \) \\ and unknown escapes: the character itself
                }
            case 0x28:
                depth += 1
                out.append(b)
            case 0x29:
                depth -= 1
                if depth == 0 { return PDFString(bytes: out) }
                out.append(b)
            case 0x0D: // an end of line not escaped is read as \n (7.3.4.2)
                if position < bytes.count && bytes[position] == 0x0A { position += 1 }
                out.append(0x0A)
            default:
                out.append(b)
            }
        }
        throw PalimpsestError.malformed("unterminated string")
    }

    private mutating func hexString() throws -> PDFString {
        position += 1 // "<"
        var out: [UInt8] = []
        var high: UInt8?
        while position < bytes.count {
            let b = bytes[position]
            position += 1
            if b == 0x3E {
                if let high { out.append(high << 4) }
                return PDFString(bytes: out, isHex: true)
            }
            guard let v = Bytes.hexValue(b) else {
                if Bytes.isWhitespace(b) { continue }
                throw PalimpsestError.malformed("bad hex string at \(position - 1)")
            }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        throw PalimpsestError.malformed("unterminated hex string")
    }

    // MARK: Objects

    /// The next direct object (an "n g R" reference included).
    mutating func parseObject(depth: Int = 0) throws -> PDFObject {
        guard depth < Self.maximumDepth else { throw PalimpsestError.malformed("objects nested too deep") }
        let token = try nextToken()
        return try object(from: token, depth: depth)
    }

    private mutating func object(from token: Token, depth: Int) throws -> PDFObject {
        guard depth < Self.maximumDepth else { throw PalimpsestError.malformed("objects nested too deep") }
        switch token {
        case .integer(let n):
            // "n g R"?
            let save = position
            if n >= 0, case .integer(let g)? = try? nextToken(), g >= 0, case .keyword("R")? = try? nextToken() {
                return .reference(ObjectID(n, g))
            }
            position = save
            return .integer(n)
        case .real(let v): return .real(v)
        case .name(let n): return .name(n)
        case .string(let s): return .string(s)
        case .arrayOpen:
            var items: [PDFObject] = []
            while true {
                let t = try nextToken()
                if t == .arrayClose { return .array(items) }
                if t == .end { throw PalimpsestError.malformed("unterminated array") }
                if case .keyword(let k) = t, k == "endobj" || k == "stream" {
                    throw PalimpsestError.malformed("unterminated array")
                }
                items.append(try object(from: t, depth: depth + 1))
            }
        case .dictionaryOpen:
            return .dictionary(try dictionaryBody(depth: depth))
        case .keyword("true"): return .bool(true)
        case .keyword("false"): return .bool(false)
        case .keyword("null"): return .null
        case .keyword(let k): throw PalimpsestError.malformed("unexpected '\(k)' at \(position)")
        case .arrayClose, .dictionaryClose: throw PalimpsestError.malformed("unexpected close at \(position)")
        case .end: throw PalimpsestError.malformed("unexpected end of data")
        }
    }

    /// A dictionary's entries, after its "<<". Entries whose key isn't a name are skipped,
    /// and a /Key with no value before ">>" is dropped.
    private mutating func dictionaryBody(depth: Int) throws -> PDFDictionary {
        var dictionary = PDFDictionary()
        while true {
            let t = try nextToken()
            switch t {
            case .dictionaryClose: return dictionary
            case .end: throw PalimpsestError.malformed("unterminated dictionary")
            case .name(let key):
                let save = position
                let valueToken = try nextToken()
                if valueToken == .dictionaryClose { return dictionary }
                if case .keyword(let k) = valueToken, k == "endobj" || k == "stream" {
                    position = save
                    throw PalimpsestError.malformed("unterminated dictionary")
                }
                let value = try object(from: valueToken, depth: depth + 1)
                // A null value is the same as no entry (7.3.7).
                if !value.isNull { dictionary[key] = value }
            case .keyword(let k) where k == "endobj" || k == "stream":
                throw PalimpsestError.malformed("unterminated dictionary")
            default:
                _ = try? object(from: t, depth: depth + 1) // a value with no name: skip it
            }
        }
    }

    /// An indirect object at the current position: "n g obj … endobj". A stream's data is
    /// read with its /Length, or up to "endstream" if /Length is wrong.
    mutating func parseIndirectObject() throws -> (ObjectID, PDFObject) {
        guard case .integer(let n) = try nextToken(), case .integer(let g) = try nextToken(),
              case .keyword("obj") = try nextToken() else {
            throw PalimpsestError.malformed("no object at \(position)")
        }
        let id = ObjectID(n, g)
        let save = position
        let first = try nextToken()
        if case .keyword("endobj") = first { return (id, .null) } // an empty object is null
        position = save
        let value = try parseObject()
        let afterValue = position
        let keyword = try nextToken()
        if case .keyword("stream") = keyword, case .dictionary(let dictionary) = value {
            let data = try streamData(dictionary: dictionary)
            return (id, .stream(PDFStream(dictionary: dictionary, encodedData: data)))
        }
        // "endobj" is expected; tolerate its absence.
        if case .keyword("endobj") = keyword {} else { position = afterValue }
        return (id, value)
    }

    /// A stream's data, just after the "stream" keyword (7.3.8.1).
    private mutating func streamData(dictionary: PDFDictionary) throws -> Data {
        // The keyword is followed by CRLF or LF (a lone CR is tolerated).
        if position < bytes.count && bytes[position] == 0x0D { position += 1 }
        if position < bytes.count && bytes[position] == 0x0A { position += 1 }
        let start = position
        var length: Int?
        switch dictionary["Length"] {
        case .integer(let n)?: length = n
        case .reference(let id)?: length = resolveLength?(id)
        default: break
        }
        if let length, length >= 0, length <= bytes.count - start, endstreamFollows(start + length) {
            position = start + length
            skipEndstream()
            return Data(bytes[start..<(start + length)])
        }
        // /Length is wrong or missing: up to "endstream", without the end of line before it.
        guard let end = Bytes.find(Array("endstream".utf8), in: bytes, range: start..<bytes.count) else {
            throw PalimpsestError.malformed("stream without endstream at \(start)")
        }
        var dataEnd = end
        if dataEnd > start && bytes[dataEnd - 1] == 0x0A { dataEnd -= 1 }
        if dataEnd > start && bytes[dataEnd - 1] == 0x0D { dataEnd -= 1 }
        position = end
        skipEndstream()
        return Data(bytes[start..<dataEnd])
    }

    private func endstreamFollows(_ at: Int) -> Bool {
        var i = at
        while i < bytes.count && Bytes.isWhitespace(bytes[i]) && i < at + 4 { i += 1 }
        let keyword = Array("endstream".utf8)
        return i + keyword.count <= bytes.count && Array(bytes[i..<(i + keyword.count)]) == keyword
    }

    private mutating func skipEndstream() {
        skipWhitespace()
        let keyword = Array("endstream".utf8)
        if position + keyword.count <= bytes.count && Array(bytes[position..<(position + keyword.count)]) == keyword {
            position += keyword.count
        }
        let save = position
        if case .keyword("endobj")? = try? nextToken() {} else { position = save }
    }
}
