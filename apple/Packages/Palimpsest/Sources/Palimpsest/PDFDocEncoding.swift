// SPDX-License-Identifier: GPL-3.0-or-later
//
// PDFDocEncoding (ISO 32000-2, Annex D.2), for text strings without a byte-order mark.

enum PDFDocEncoding {
    /// Codes 0x18–0x1F and 0x80–0xAD where they differ from Latin-1 (Annex D, Table D.2).
    private static let special: [UInt8: UInt32] = [
        0x18: 0x02D8, 0x19: 0x02C7, 0x1A: 0x02C6, 0x1B: 0x02D9, 0x1C: 0x02DD, 0x1D: 0x02DB, 0x1E: 0x02DA, 0x1F: 0x02DC,
        0x80: 0x2022, 0x81: 0x2020, 0x82: 0x2021, 0x83: 0x2026, 0x84: 0x2014, 0x85: 0x2013, 0x86: 0x0192, 0x87: 0x2044,
        0x88: 0x2039, 0x89: 0x203A, 0x8A: 0x2212, 0x8B: 0x2030, 0x8C: 0x201E, 0x8D: 0x201C, 0x8E: 0x201D, 0x8F: 0x2018,
        0x90: 0x2019, 0x91: 0x201A, 0x92: 0x2122, 0x93: 0xFB01, 0x94: 0xFB02, 0x95: 0x0141, 0x96: 0x0152, 0x97: 0x0160,
        0x98: 0x0178, 0x99: 0x017D, 0x9A: 0x0131, 0x9B: 0x0142, 0x9C: 0x0153, 0x9D: 0x0161, 0x9E: 0x017E,
        0xA0: 0x20AC,
    ]
    /// Codes PDFDocEncoding leaves undefined.
    private static let undefined: Set<UInt8> = [0x7F, 0x9F, 0xAD]

    private static let reverse: [UInt32: UInt8] = {
        var map: [UInt32: UInt8] = [:]
        for (code, scalar) in special { map[scalar] = code }
        return map
    }()

    static func decode(_ bytes: [UInt8]) -> String {
        var text = String.UnicodeScalarView()
        for byte in bytes {
            let value = special[byte] ?? UInt32(byte)
            text.append(Unicode.Scalar(value) ?? "\u{FFFD}")
        }
        return String(text)
    }

    /// The text's codes, or nil if a character has none.
    static func encode(_ text: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        for scalar in text.unicodeScalars {
            if let code = reverse[scalar.value] {
                bytes.append(code)
            } else if scalar.value < 0x100, special[UInt8(scalar.value)] == nil, !undefined.contains(UInt8(scalar.value)),
                      scalar.value >= 0x20 || [0x09, 0x0A, 0x0D].contains(scalar.value) {
                bytes.append(UInt8(scalar.value))
            } else {
                return nil
            }
        }
        return bytes
    }
}
