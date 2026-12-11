// SPDX-License-Identifier: GPL-3.0-or-later
//
// FlateDecode and its predictors (ISO 32000-2, 7.4.4). Other filters are never decoded:
// streams that use them are copied as they are.

import Compression
import Foundation

enum Flate {
    /// zlib data (RFC 1950) inflated. Raw deflate data without the zlib header is accepted
    /// too. Data cut short gives what could be inflated, if anything.
    static func inflate(_ data: Data) throws -> Data {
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
        out.append(try run(COMPRESSION_STREAM_ENCODE, data))
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = b << 16 | a
        out.append(contentsOf: [UInt8(adler >> 24), UInt8(adler >> 16 & 0xFF), UInt8(adler >> 8 & 0xFF), UInt8(adler & 0xFF)])
        return out
    }

    private static func run(_ operation: compression_stream_operation, _ input: Data) throws -> Data {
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
        return try source.withUnsafeBufferPointer { pointer -> Data in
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
                        return output
                    }
                case COMPRESSION_STATUS_END:
                    return output
                default:
                    if operation == COMPRESSION_STREAM_DECODE && !output.isEmpty { return output }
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

    static func canDecode(_ dictionary: PDFDictionary) -> Bool {
        filterNames(dictionary).allSatisfy { $0 == "FlateDecode" || $0 == "Fl" }
    }

    static func decode(_ data: Data, dictionary: PDFDictionary) throws -> Data {
        var data = data
        for (i, filter) in filterNames(dictionary).enumerated() {
            guard filter == "FlateDecode" || filter == "Fl" else {
                throw PalimpsestError.unsupported("filter \(filter)")
            }
            data = try Flate.inflate(data)
            if let parameters = parameters(dictionary, i) {
                data = try unpredict(data, parameters)
            }
        }
        return data
    }

    /// PNG (10–15) and TIFF (2) predictors undone (7.4.4.4).
    static func unpredict(_ data: Data, _ parameters: PDFDictionary) throws -> Data {
        let predictor = parameters.integer("Predictor") ?? 1
        guard predictor > 1 else { return data }
        let colors = max(1, parameters.integer("Colors") ?? 1)
        let bits = max(1, parameters.integer("BitsPerComponent") ?? 8)
        let columns = max(1, parameters.integer("Columns") ?? 1)
        let bytesPerPixel = max(1, (colors * bits + 7) / 8)
        let rowLength = (colors * bits * columns + 7) / 8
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
