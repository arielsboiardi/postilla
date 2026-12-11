import XCTest
import PDFKit

/// Comparing PDF files: byte for byte but the file's /ID (which PDFKit makes anew on every
/// save), and object by object, for files that hold the same but are laid out differently
/// (PDFKit numbers objects and orders keys its own way each time it writes a file).
enum PDFComparison {
    /// Whether this system's PDFKit keeps a file when it saves it, as from macOS 27. Before,
    /// it writes the file anew (see "Saving on macOS 26 and earlier" in the README).
    static var pdfKitKeepsFiles: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    /// Two saves, or a save and its file, that hold the same: the same objects (see
    /// `difference(_:_:)`) where PDFKit keeps files; before macOS 27, where it writes them
    /// anew, the same for a reader (see `readerDifference(_:_:)`).
    static func assertSameSave(_ data: Data, _ other: Data, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if pdfKitKeepsFiles {
            assertSameContent(data, other, what, file: file, line: line)
        } else {
            XCTAssertNil(readerDifference(data, other), "\(what) differ for a reader (see TestData/Output)", file: file, line: line)
        }
    }

    /// Where two files first differ for a reader, nil if they don't: their pages (boxes,
    /// rotation, text), annotations (kind, rect, text, author, colour, where a link goes
    /// as the app follows it, a Replace's halves linked) and the document's title,
    /// author, subject and keywords. Not the named destinations, which PDFKit before
    /// macOS 27 drops (see the README), nor how the file is written.
    static func readerDifference(_ data: Data, _ other: Data) -> String? {
        guard let a = PDFDocument(data: data), let b = PDFDocument(data: other) else { return "not PDF" }
        guard a.pageCount == b.pageCount else { return "page counts \(a.pageCount) and \(b.pageCount)" }
        for index in 0..<a.pageCount {
            let readA = read(page: index, of: a), readB = read(page: index, of: b)
            guard readA != readB else { continue }
            let first = zip(readA, readB).first { $0.0 != $0.1 }
            return "page \(index + 1): " + (first.map { "\($0.0) and \($0.1)" } ?? "\(readA.count) and \(readB.count) things")
        }
        for key in [PDFDocumentAttribute.titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute] {
            let x = a.documentAttributes?[key].map { "\($0)" }, y = b.documentAttributes?[key].map { "\($0)" }
            if x != y { return "\(key.rawValue): \(x ?? "none") and \(y ?? "none")" }
        }
        return nil
    }

    /// What a reader sees of a page, one thing a line.
    private static func read(page index: Int, of document: PDFDocument) -> [String] {
        guard let page = document.page(at: index) else { return ["unreadable"] }
        func r(_ x: CGFloat) -> String { String(format: "%.1f", Double(x)) }
        func box(_ rect: CGRect) -> String { "[\(r(rect.minX)) \(r(rect.minY)) \(r(rect.maxX)) \(r(rect.maxY))]" }
        func text(_ string: String?) -> String {
            (string ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        var things: [String] = []
        for annotation in page.annotations {
            let colour = annotation.color.usingColorSpace(.sRGB)
                .map { "\(r($0.redComponent)) \(r($0.greenComponent)) \(r($0.blueComponent)) \(r($0.alphaComponent))" } ?? ""
            var line = "\(annotation.type ?? "?") \(box(annotation.bounds)) contents \(text(annotation.contents))"
                + " author \(annotation.userName ?? "") colour \(colour)"
            if annotation.type == "Link" {
                if let url = annotation.url {
                    line += " to \(url)"
                } else if let destination = LinkTargets.destination(of: annotation, in: document), let target = destination.page {
                    line += " to page \(document.index(for: target) + 1) at \(r(destination.point.x)) \(r(destination.point.y))"
                } else {
                    line += " to nowhere"
                }
            }
            things.append(line)
        }
        // A Replace's halves: the strikeout's /IRT is the caret, its /RT /Group, and their /IT.
        var annots: CGPDFArrayRef?
        if let object = document.documentRef?.page(at: index + 1)?.dictionary,
           CGPDFDictionaryGetArray(object, "Annots", &annots), let annots {
            for i in 0..<CGPDFArrayGetCount(annots) {
                var entry: CGPDFDictionaryRef?, target: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(annots, i, &entry), let entry,
                      CGPDFDictionaryGetDictionary(entry, "IRT", &target), let target else { continue }
                things.append("\(name(entry, "Subtype")) in reply to \(name(target, "Subtype")) /RT \(name(entry, "RT"))"
                              + " /IT \(name(entry, "IT")), its /IT \(name(target, "IT"))")
            }
        }
        return ["media box \(box(page.bounds(for: .mediaBox)))", "crop box \(box(page.bounds(for: .cropBox)))",
                "rotation \(page.rotation)", "text \(text(page.string))"] + things.sorted()
    }

    private static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return "none" }
        return String(cString: value)
    }

    /// Two files the same byte for byte, but for their /ID.
    static func assertSameBytes(_ data: Data, _ other: Data, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(data.count, other.count, "\(what): sizes differ", file: file, line: line)
        XCTAssertTrue(withoutFileID(data) == withoutFileID(other), "\(what): the bytes differ (see TestData/Output)",
                      file: file, line: line)
    }

    /// Two files with the same objects (see `difference(_:_:)`).
    static func assertSameContent(_ data: Data, _ other: Data, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(difference(data, other), "\(what) differ (see TestData/Output)", file: file, line: line)
    }

    /// Where two files' objects first differ, as a path of keys and indices from the
    /// catalog or the document info; nil if they don't. Every value reached from the
    /// catalog is compared: dictionaries by key, whatever their order; streams by their
    /// (decoded) data; indirect objects by what they hold, not their numbers. The trailer's
    /// /ID isn't among them.
    static func difference(_ data: Data, _ other: Data) -> String? {
        guard let a = CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init),
              let b = CGDataProvider(data: other as CFData).flatMap(CGPDFDocument.init),
              let catalogA = a.catalog, let catalogB = b.catalog else { return "not PDF" }
        var seen = Set<String>()
        if let found = difference(catalogA, catalogB, at: "catalog", seen: &seen) { return found }
        switch (a.info, b.info) {
        case let (infoA?, infoB?): return difference(infoA, infoB, at: "info", seen: &seen)
        case (nil, nil): return nil
        default: return "info: only in one"
        }
    }

    /// Where two dictionaries first differ, as a path of keys and indices; nil if nowhere.
    private static func difference(_ a: CGPDFDictionaryRef, _ b: CGPDFDictionaryRef, at path: String,
                                   seen: inout Set<String>) -> String? {
        // Objects referring back (a page's /Parent) are compared once.
        guard seen.insert("\(a)|\(b)").inserted else { return nil }
        let entriesA = entries(a), entriesB = entries(b)
        guard entriesA.keys.sorted() == entriesB.keys.sorted() else {
            return "\(path): keys \(entriesA.keys.sorted()) and \(entriesB.keys.sorted())"
        }
        for key in entriesA.keys.sorted() {
            if let found = difference(entriesA[key]!, entriesB[key]!, at: "\(path)/\(key)", seen: &seen) { return found }
        }
        return nil
    }

    private static func difference(_ a: CGPDFObjectRef, _ b: CGPDFObjectRef, at path: String,
                                   seen: inout Set<String>) -> String? {
        let type = CGPDFObjectGetType(a)
        // A number written as an integer in one and a real in the other (0 and 0.0).
        let numbers: Set<CGPDFObjectType> = [.integer, .real]
        if type != CGPDFObjectGetType(b), numbers.contains(type), numbers.contains(CGPDFObjectGetType(b)) {
            var x: CGPDFReal = 0, y: CGPDFReal = 0
            CGPDFObjectGetValue(a, .real, &x); CGPDFObjectGetValue(b, .real, &y)
            return abs(x - y) <= 1e-6 * max(1, abs(x)) ? nil : "\(path): \(x) and \(y)"
        }
        guard type == CGPDFObjectGetType(b) else { return "\(path): types differ" }
        switch type {
        case .boolean:
            var x: CGPDFBoolean = 0, y: CGPDFBoolean = 0
            CGPDFObjectGetValue(a, .boolean, &x); CGPDFObjectGetValue(b, .boolean, &y)
            return x == y ? nil : "\(path): \(x) and \(y)"
        case .integer:
            var x: CGPDFInteger = 0, y: CGPDFInteger = 0
            CGPDFObjectGetValue(a, .integer, &x); CGPDFObjectGetValue(b, .integer, &y)
            return x == y ? nil : "\(path): \(x) and \(y)"
        case .real:
            var x: CGPDFReal = 0, y: CGPDFReal = 0
            CGPDFObjectGetValue(a, .real, &x); CGPDFObjectGetValue(b, .real, &y)
            // PDFKit writes some numbers again with more digits (272.12600000000003 for
            // 272.126): the same number to a reader.
            return abs(x - y) <= 1e-6 * max(1, abs(x)) ? nil : "\(path): \(x) and \(y)"
        case .name:
            var x: UnsafePointer<CChar>?, y: UnsafePointer<CChar>?
            CGPDFObjectGetValue(a, .name, &x); CGPDFObjectGetValue(b, .name, &y)
            let nx = x.map { String(cString: $0) }, ny = y.map { String(cString: $0) }
            return nx == ny ? nil : "\(path): /\(nx ?? "") and /\(ny ?? "")"
        case .string:
            var x: CGPDFStringRef?, y: CGPDFStringRef?
            CGPDFObjectGetValue(a, .string, &x); CGPDFObjectGetValue(b, .string, &y)
            return bytes(x) == bytes(y) ? nil : "\(path): strings differ"
        case .array:
            var x: CGPDFArrayRef?, y: CGPDFArrayRef?
            CGPDFObjectGetValue(a, .array, &x); CGPDFObjectGetValue(b, .array, &y)
            guard let x, let y else { return nil }
            guard CGPDFArrayGetCount(x) == CGPDFArrayGetCount(y) else { return "\(path): lengths differ" }
            for i in 0..<CGPDFArrayGetCount(x) {
                var ex: CGPDFObjectRef?, ey: CGPDFObjectRef?
                guard CGPDFArrayGetObject(x, i, &ex), CGPDFArrayGetObject(y, i, &ey), let ex, let ey else {
                    return "\(path)[\(i)]: unreadable"
                }
                if let found = difference(ex, ey, at: "\(path)[\(i)]", seen: &seen) { return found }
            }
            return nil
        case .dictionary:
            var x: CGPDFDictionaryRef?, y: CGPDFDictionaryRef?
            CGPDFObjectGetValue(a, .dictionary, &x); CGPDFObjectGetValue(b, .dictionary, &y)
            guard let x, let y else { return nil }
            return difference(x, y, at: path, seen: &seen)
        case .stream:
            var x: CGPDFStreamRef?, y: CGPDFStreamRef?
            CGPDFObjectGetValue(a, .stream, &x); CGPDFObjectGetValue(b, .stream, &y)
            guard let x, let y else { return nil }
            var formatX = CGPDFDataFormat.raw, formatY = CGPDFDataFormat.raw
            let dataX = CGPDFStreamCopyData(x, &formatX) as Data?, dataY = CGPDFStreamCopyData(y, &formatY) as Data?
            guard dataX == dataY else { return "\(path): stream data differs" }
            guard let dx = CGPDFStreamGetDictionary(x), let dy = CGPDFStreamGetDictionary(y) else { return nil }
            return difference(dx, dy, at: path, seen: &seen)
        default:
            return nil
        }
    }

    private static func entries(_ dictionary: CGPDFDictionaryRef) -> [String: CGPDFObjectRef] {
        var result: [String: CGPDFObjectRef] = [:]
        CGPDFDictionaryApplyBlock(dictionary, { key, value, _ in
            result[String(cString: key)] = value
            return true
        }, nil)
        return result
    }

    private static func bytes(_ string: CGPDFStringRef?) -> Data? {
        guard let string, let pointer = CGPDFStringGetBytePtr(string) else { return nil }
        return Data(bytes: pointer, count: CGPDFStringGetLength(string))
    }

    /// `data` with every /ID array emptied (PDFKit writes one, in the trailer).
    static func withoutFileID(_ data: Data) -> Data {
        let text = String(data: data, encoding: .isoLatin1) ?? ""
        let blank = text.replacingOccurrences(of: #"/ID\s*\[\s*<[0-9A-Fa-f]*>\s*<[0-9A-Fa-f]*>\s*\]"#, with: "/ID []",
                                              options: .regularExpression)
        return blank.data(using: .isoLatin1) ?? Data()
    }
}
