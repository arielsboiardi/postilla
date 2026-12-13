import Foundation

/// Spots digitally signed PDFs.
///
/// PDFKit rewrites the whole file when saving, so saving a signed PDF always breaks its
/// signatures. That is correct for a changed document, but it must never happen behind
/// the user's back (autosave, closing a tab, quitting).
enum SignedPDF {
    /// Whether the file contains a digital signature.
    ///
    /// Every signature dictionary has a `/ByteRange [...]` entry naming the bytes it covers.
    /// It can't sit in a compressed object stream (the signed bytes have to be readable as
    /// they are in the file), so a plain search of the raw bytes finds every signature.
    /// Empty signature fields have no signature dictionary and don't count.
    static func isSigned(_ data: Data) -> Bool {
        let key = Data("/ByteRange".utf8)
        var searchStart = data.startIndex
        while let found = data.range(of: key, in: searchStart..<data.endIndex) {
            var index = found.upperBound
            while index < data.endIndex, isWhitespace(data[index]) { index += 1 }
            if index < data.endIndex, data[index] == UInt8(ascii: "[") { return true }
            searchStart = found.upperBound
        }
        return false
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        // PDF whitespace: NUL, tab, line feed, form feed, carriage return, space.
        [0, 9, 10, 12, 13, 32].contains(byte)
    }
}
