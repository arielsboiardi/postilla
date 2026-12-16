// SPDX-License-Identifier: GPL-3.0-or-later
//
// The filters that carry text and structure (ISO 32000-2, 7.4.2–7.4.5), with their
// predictors: what an object stream may use. Image filters are never decoded: streams
// that use them are copied as they are.

import Compression
import Foundation

enum Flate {
    /// zlib data (RFC 1950) inflated. Raw deflate data without the zlib header is accepted
    /// too. Data cut short gives what could be inflated, if anything.
    static func inflate(_ data: Data) throws -> Data { try inflating(data).data }

    /// `inflate`, saying whether the data ended as Flate data does.
    static func inflating(_ data: Data) throws -> (data: Data, complete: Bool) {
        var body = data
        if data.count >= 2 {
            let cmf = data[data.startIndex], flg = data[data.startIndex + 1]
            if cmf & 0x0F == 8, (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0 {
                body = data.dropFirst(flg & 0x20 != 0 ? 6 : 2)
            }
        }
        return try run(COMPRESSION_STREAM_DECODE, body)
    }

    /// `data` deflated as zlib data (header, deflate, Adler-32).
    static func deflate(_ data: Data) throws -> Data {
        var out = Data([0x78, 0x9C])
        out.append(try run(COMPRESSION_STREAM_ENCODE, data).data)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = b << 16 | a
        out.append(contentsOf: [UInt8(adler >> 24), UInt8(adler >> 16 & 0xFF), UInt8(adler >> 8 & 0xFF), UInt8(adler & 0xFF)])
        return out
    }

    private static func run(_ operation: compression_stream_operation, _ input: Data) throws -> (data: Data, complete: Bool) {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw PalimpsestError.unsupported("compression unavailable")
        }
        defer { compression_stream_destroy(stream) }
        let bufferSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        var output = Data()
        let source = [UInt8](input)
        return try source.withUnsafeBufferPointer { pointer -> (data: Data, complete: Bool) in
            stream.pointee.src_ptr = pointer.baseAddress ?? UnsafePointer(buffer)
            stream.pointee.src_size = source.count
            stream.pointee.dst_ptr = buffer
            stream.pointee.dst_size = bufferSize
            let flags = operation == COMPRESSION_STREAM_ENCODE ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            while true {
                let status = compression_stream_process(stream, flags)
                let produced = bufferSize - stream.pointee.dst_size
                if produced > 0 { output.append(buffer, count: produced) }
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = bufferSize
                switch status {
                case COMPRESSION_STATUS_OK:
                    // Decoding: input used up without the end marker means the data was
                    // cut short.
                    if operation == COMPRESSION_STREAM_DECODE && stream.pointee.src_size == 0 && produced == 0 {
                        return (output, false)
                    }
                case COMPRESSION_STATUS_END:
                    return (output, true)
                default:
                    if operation == COMPRESSION_STREAM_DECODE && !output.isEmpty { return (output, false) }
                    throw PalimpsestError.malformed("bad Flate data")
                }
            }
        }
    }
}

enum Filters {
    private static func filterNames(_ dictionary: PDFDictionary) -> [PDFName] {
        switch dictionary["Filter"] {
        case .name(let n)?: return [n]
        case .array(let items)?: return items.compactMap(\.nameValue)
        default: return []
        }
    }

    private static func parameters(_ dictionary: PDFDictionary, _ index: Int) -> PDFDictionary? {
        switch dictionary["DecodeParms"] {
        case .dictionary(let d)?: return index == 0 ? d : nil
        case .array(let items)?: return index < items.count ? items[index].dictionaryValue : nil
        default: return nil
        }
    }

    private static let decodable: Set<PDFName> = ["FlateDecode", "Fl", "LZWDecode", "LZW", "ASCIIHexDecode", "AHx",
                                                  "ASCII85Decode", "A85", "RunLengthDecode", "RL"]

    /// Whether /Filter or /DecodeParms holds references, which only the stream's file can
    /// follow.
    private static func needsResolving(_ dictionary: PDFDictionary) -> Bool {
        func hasReference(_ value: PDFObject?) -> Bool {
            switch value {
            case .reference?: return true
            case .array(let items)?: return items.contains { hasReference($0) }
            case .dictionary(let d)?: return d.contains { hasReference($0.value) }
            default: return false
            }
        }
        return hasReference(dictionary["Filter"]) || hasReference(dictionary["DecodeParms"])
    }

    static func canDecode(_ dictionary: PDFDictionary) -> Bool {
        !needsResolving(dictionary) && filterNames(dictionary).allSatisfy(decodable.contains)
    }

    static func decode(_ data: Data, dictionary: PDFDictionary) throws -> Data {
        let (decoded, complete) = try decoding(data, dictionary: dictionary)
        guard complete else { throw PalimpsestError.malformed("stream data cut short") }
        return decoded
    }

    /// The data decoded, as far as it goes, and whether it was all there.
    static func decoding(_ data: Data, dictionary: PDFDictionary) throws -> (data: Data, complete: Bool) {
        guard !needsResolving(dictionary) else { throw PalimpsestError.unsupported("a filter given by reference") }
        var data = data, complete = true
        for (i, filter) in filterNames(dictionary).enumerated() {
            let parameters = parameters(dictionary, i)
            switch filter {
            case "FlateDecode", "Fl":
                let inflated = try Flate.inflating(data)
                data = inflated.data
                complete = complete && inflated.complete
            case "LZWDecode", "LZW":
                let expanded = lzw([UInt8](data), earlyChange: parameters?.integer("EarlyChange") != 0)
                data = expanded.data
                complete = complete && expanded.complete
            case "ASCIIHexDecode", "AHx": data = try asciiHex(data)
            case "ASCII85Decode", "A85": data = try ascii85(data)
            case "RunLengthDecode", "RL": data = runLength([UInt8](data))
            default: throw PalimpsestError.unsupported("filter \(filter)")
            }
            if let parameters, ["FlateDecode", "Fl", "LZWDecode", "LZW"].contains(filter) {
                data = try unpredict(data, parameters)
            }
        }
        return (data, complete)
    }

    /// 7.4.2: pairs of hex digits, up to ">".
    private static func asciiHex(_ data: Data) throws -> Data {
        var out = Data(), high: UInt8?
        for b in data {
            if b == 0x3E { break }
            if Bytes.isWhitespace(b) { continue }
            guard let v = Bytes.hexValue(b) else { throw PalimpsestError.malformed("bad ASCIIHex data") }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        if let high { out.append(high << 4) }
        return out
    }

    /// 7.4.3: groups of five digits in base 85, up to "~>"; "z" is four zeros.
    private static func ascii85(_ data: Data) throws -> Data {
        var out = Data(), group: [UInt32] = []
        func flush(_ count: Int) throws {
            var value: UInt64 = 0
            for digit in group + Array(repeating: 84, count: 5 - group.count) { value = value * 85 + UInt64(digit) }
            guard value <= UInt64(UInt32.max) else { throw PalimpsestError.malformed("bad ASCII85 data") }
            for k in 0..<count { out.append(UInt8(value >> (24 - 8 * UInt64(k)) & 0xFF)) }
            group = []
        }
        for b in data {
            if b == 0x7E { break }
            if Bytes.isWhitespace(b) { continue }
            if b == 0x7A, group.isEmpty { out.append(contentsOf: [0, 0, 0, 0]); continue }
            guard b >= 0x21, b <= 0x75 else { throw PalimpsestError.malformed("bad ASCII85 data") }
            group.append(UInt32(b - 0x21))
            if group.count == 5 { try flush(4) }
        }
        if group.count == 1 { throw PalimpsestError.malformed("bad ASCII85 data") }
        if !group.isEmpty { try flush(group.count - 1) }
        return out
    }

    /// 7.4.5: runs of bytes, up to 128.
    private static func runLength(_ input: [UInt8]) -> Data {
        var out = Data(), i = 0
        while i < input.count, input[i] != 128 {
            let length = Int(input[i])
            i += 1
            if length < 128 {
                let end = min(i + length + 1, input.count)
                out.append(contentsOf: input[i..<end])
                i = end
            } else if i < input.count {
                out.append(contentsOf: repeatElement(input[i], count: 257 - length))
                i += 1
            }
        }
        return out
    }

    /// 7.4.4: codes of 9 to 12 bits, 256 clearing the table and 257 ending the data.
    private static func lzw(_ input: [UInt8], earlyChange: Bool) -> (data: Data, complete: Bool) {
        var out = Data()
        let start: [[UInt8]] = (0..<258).map { $0 < 256 ? [UInt8($0)] : [] }
        var table = start, previous: [UInt8]?, width = 9
        var bits = 0, held = 0
        for byte in input {
            bits = (bits << 8 | Int(byte)) & 0xFFFFFF
            held += 8
            guard held >= width else { continue }
            held -= width
            let code = bits >> held & (1 << width - 1)
            if code == 257 { return (out, true) }
            if code == 256 { table = start; previous = nil; width = 9; continue }
            let entry: [UInt8]
            if code < table.count { entry = table[code] } else if code == table.count, let p = previous { entry = p + [p[0]] } else { return (out, false) }
            out.append(contentsOf: entry)
            if let p = previous, table.count < 4096 { table.append(p + [entry[0]]) }
            previous = entry
            let next = table.count + (earlyChange ? 1 : 0)
            width = next >= 2048 ? 12 : next >= 1024 ? 11 : next >= 512 ? 10 : 9
        }
        return (out, false)
    }

    /// PNG (10–15) and TIFF (2) predictors undone (7.4.4.4).
    static func unpredict(_ data: Data, _ parameters: PDFDictionary) throws -> Data {
        let predictor = parameters.integer("Predictor") ?? 1
        guard predictor > 1, !data.isEmpty else { return data }
        let colors = max(1, parameters.integer("Colors") ?? 1)
        let bits = max(1, parameters.integer("BitsPerComponent") ?? 8)
        let columns = max(1, parameters.integer("Columns") ?? 1)
        // (A row can't be wider than any image's: a size that isn't one would overflow.)
        guard colors <= 64, bits <= 32, columns <= 1 << 28 else { throw PalimpsestError.malformed("bad predictor parameters") }
        let rowLength = (colors * bits * columns + 7) / 8
        guard rowLength <= max(data.count, 1) * 2 + 64 else { throw PalimpsestError.malformed("predictor rows longer than the data") }
        let bytesPerPixel = max(1, (colors * bits + 7) / 8)
        let input = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)

        if predictor == 2 {
            guard bits == 8 else { throw PalimpsestError.unsupported("TIFF predictor with \(bits) bits") }
            var i = 0
            while i < input.count {
                let row = Array(input[i..<min(i + rowLength, input.count)])
                var decoded = row
                for k in bytesPerPixel..<max(bytesPerPixel, row.count) {
                    decoded[k] = row[k] &+ decoded[k - bytesPerPixel]
                }
                output += decoded
                i += rowLength
            }
            return Data(output)
        }

        var previous = [UInt8](repeating: 0, count: rowLength)
        var i = 0
        while i < input.count {
            let type = input[i]
            i += 1
            let end = min(i + rowLength, input.count)
            var row = [UInt8](repeating: 0, count: rowLength)
            for k in 0..<(end - i) { row[k] = input[i + k] }
            for k in 0..<rowLength {
                let left: UInt8 = k >= bytesPerPixel ? row[k - bytesPerPixel] : 0
                let up = previous[k]
                let upLeft: UInt8 = k >= bytesPerPixel ? previous[k - bytesPerPixel] : 0
                switch type {
                case 0: break
                case 1: row[k] = row[k] &+ left
                case 2: row[k] = row[k] &+ up
                case 3: row[k] = row[k] &+ UInt8((Int(left) + Int(up)) / 2)
                case 4:
                    let p = Int(left) + Int(up) - Int(upLeft)
                    let pa = abs(p - Int(left)), pb = abs(p - Int(up)), pc = abs(p - Int(upLeft))
                    let predicted = pa <= pb && pa <= pc ? left : (pb <= pc ? up : upLeft)
                    row[k] = row[k] &+ predicted
                default: throw PalimpsestError.malformed("bad PNG predictor row type \(type)")
                }
            }
            output += row[0..<(end - i)]
            previous = row
            i = end
        }
        return Data(output)
    }
}
