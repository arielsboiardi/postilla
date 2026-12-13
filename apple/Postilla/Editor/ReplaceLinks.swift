import PDFKit

/// Keeps a Replace mark's two halves linked as the PDF standard links them, which PDFKit
/// can't do on its own.
///
/// ISO 32000 links the strikeout to its caret by reference: the strikeout's /IRT is the
/// caret (an indirect reference) and its /RT is /Group. PDFKit neither reads /IRT (it isn't
/// among an annotation's keys) nor writes one for a new annotation, and it drops /NM from
/// annotations of a new document. So:
///
/// - On open, `linkPairs(in:)` reads the links with Core Graphics' parser and marks each
///   pair in memory: the caret with `/PostillaCaret` and the strikeout with
///   `/PostillaReplacedBy`, both holding the caret's /NM, which is kept unique in the
///   document (`renameCarets` does so for pages copied in).
/// - On save, `standardize(_:)` edits PDFKit's output: each marked strikeout gets
///   `/IRT <caret> R`, `/RT /Group` and `/IT /StrikeOutTextEdit`, its caret `/IT /Replace`,
///   every marked caret its /NM, and the markers go. (PDFKit writes those names itself,
///   but drops some of them, and /NM, when a page is copied to a new document.)
///
/// The markers never reach a file. Opening a document and pairing its marks isn't an
/// edit, so a file that isn't changed isn't written.
enum ReplaceLinks {
    static let caretMarker = "/PostillaCaret"
    static let strikeMarker = "/PostillaReplacedBy"

    // MARK: Open

    /// Marks every Replace pair of `document` (a strikeout whose /IRT is a caret, with /RT
    /// /Group), so the app treats each as one mark; and every caret, so it keeps its /NM.
    /// Caret names are made unique in the document (as /NM should be), since saving finds
    /// a strikeout's caret by name.
    static func linkPairs(in document: PDFDocument) {
        var names = Set<String>()
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            // Paired before carets are renamed: the match reads their /NM.
            let pairs = document.documentRef?.page(at: index + 1).map { filePairs(among: page.annotations, in: $0) } ?? []
            for caret in page.annotations where caret.isCaret {
                name(caret, avoiding: &names)
            }
            for (strike, caret) in pairs {
                guard let id = caret.annotationName else { continue }
                strike.setValue(id, forAnnotationKey: .postillaReplacedBy)
            }
        }
    }

    /// Gives the carets on `pages` (about to be added to `document`) names no other caret
    /// there has, and their strikeouts the new names: pages copied within a document bring
    /// the same /NM along.
    static func renameCarets(on pages: [PDFPage], joining document: PDFDocument) {
        var names = Set<String>()
        for index in 0..<document.pageCount {
            for caret in document.page(at: index)?.annotations ?? [] where caret.isCaret {
                if let name = caret.annotationName { names.insert(name) }
            }
        }
        for page in pages {
            for caret in page.annotations where caret.isCaret {
                let old = caret.annotationName
                let strikes = page.annotations.filter {
                    $0.subtypeName == "StrikeOut" && old != nil && ($0.value(forAnnotationKey: .postillaReplacedBy) as? String) == old
                }
                let new = name(caret, avoiding: &names)
                strikes.forEach { $0.setValue(new, forAnnotationKey: .postillaReplacedBy) }
            }
        }
    }

    /// Gives `caret` its /NM, or a new one if `names` has it already, and the marker that
    /// keeps it; adds the name to `names`.
    @discardableResult
    private static func name(_ caret: PDFAnnotation, avoiding names: inout Set<String>) -> String {
        var id = caret.annotationName ?? UUID().uuidString
        if names.contains(id) { id = UUID().uuidString }
        names.insert(id)
        caret.setValue(id, forAnnotationKey: .annotationName)
        caret.setValue(id, forAnnotationKey: .postillaCaret)
        return id
    }

    /// The Replace pairs among `annotations` (PDFKit's for a page), as `filePage` (the
    /// same page, read by Core Graphics) links them: the strikeout whose /IRT is the caret
    /// object itself.
    ///
    /// PDFKit doesn't say which file object an annotation came from, so each object is
    /// matched to the annotation that agrees with it on what PDFKit reads of both: subtype,
    /// /Rect, /Contents and /NM. Only annotations alike in all of those are told apart by
    /// their order (the k-th such object in /Annots is PDFKit's k-th), and those are
    /// interchangeable in everything the app shows or saves of a pair. If PDFKit's
    /// /Contents reads differently, an object is matched by /Rect alone, and only when no
    /// other object of its subtype has that rect. Anything else is left unpaired rather
    /// than risk pairing the wrong marks. A caret pairs with one strikeout.
    static func filePairs(among annotations: [PDFAnnotation], in filePage: CGPDFPage) -> [(PDFAnnotation, PDFAnnotation)] {
        guard let pageDictionary = filePage.dictionary else { return [] }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(pageDictionary, "Annots", &array), let annots = array else { return [] }
        // Core Graphics hands out one dictionary per object, so an /IRT target is the same
        // dictionary as its entry in /Annots.
        var fileBySubtype: [String: [CGPDFDictionaryRef]] = [:]
        for i in 0..<CGPDFArrayGetCount(annots) {
            var entry: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, i, &entry), let entry, let subtype = name(entry, "Subtype") else { continue }
            fileBySubtype[subtype, default: []].append(entry)
        }

        func close(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.maxX - b.maxX) < 0.5 && abs(a.maxY - b.maxY) < 0.5
        }
        func normalized(_ text: String?) -> String {
            (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        func annotation(for object: CGPDFDictionaryRef) -> PDFAnnotation? {
            guard let subtype = name(object, "Subtype"), let objects = fileBySubtype[subtype],
                  let bounds = rect(object) else { return nil }
            let kit = annotations.filter { $0.subtypeName == subtype }
            let contents = normalized(text(object, "Contents")), nm = text(object, "NM")
            // Alike in subtype, /Rect, /Contents and /NM: matched in order.
            let alike = objects.filter {
                rect($0).map { close($0, bounds) } == true && normalized(text($0, "Contents")) == contents && text($0, "NM") == nm
            }
            let agreeing = kit.filter {
                close($0.bounds, bounds) && normalized($0.contents) == contents && $0.annotationName == nm
            }
            if agreeing.count == alike.count, let k = alike.firstIndex(of: object) { return agreeing[k] }
            // By /Rect alone, if it's the only one with that rect.
            let sameRect = objects.filter { rect($0).map { close($0, bounds) } == true }
            let kitSameRect = kit.filter { close($0.bounds, bounds) }
            return sameRect.count == 1 && kitSameRect.count == 1 ? kitSameRect[0] : nil
        }

        var pairs: [(PDFAnnotation, PDFAnnotation)] = []
        var paired = Set<ObjectIdentifier>()
        for strike in fileBySubtype["StrikeOut"] ?? [] where name(strike, "RT") == "Group" {
            var target: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(strike, "IRT", &target), let caret = target,
                  name(caret, "Subtype") == "Caret",
                  let strikeAnnotation = annotation(for: strike), let caretAnnotation = annotation(for: caret),
                  !paired.contains(ObjectIdentifier(strikeAnnotation)),
                  !paired.contains(ObjectIdentifier(caretAnnotation)) else { continue }
            paired.insert(ObjectIdentifier(strikeAnnotation))
            paired.insert(ObjectIdentifier(caretAnnotation))
            pairs.append((strikeAnnotation, caretAnnotation))
        }
        return pairs
    }

    private static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    private static func text(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, key, &value), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }

    private static func rect(_ dictionary: CGPDFDictionaryRef) -> CGRect? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Rect", &array), let array, CGPDFArrayGetCount(array) == 4
        else { return nil }
        var n = [CGPDFReal](repeating: 0, count: 4)
        for i in 0..<4 { guard CGPDFArrayGetNumber(array, i, &n[i]) else { return nil } }
        return CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1]))
    }

    // MARK: Save

    /// The document as PDF data with its Replace marks linked as the standard says, and its
    /// links as they came (see `LinkTargets.keepDestinations`), or before macOS 27 where
    /// their file says (`LinkTargets.savingLinksWhereTheFileSays`), and its checkboxes and
    /// radio buttons with all their appearances (`ButtonAppearances`).
    static func standardData(of document: PDFDocument) -> Data? {
        LinkTargets.keepDestinations(in: document)
        let buttons = ButtonAppearances.sources(in: document)
        return LinkTargets.savingLinksWhereTheFileSays(in: document) { document.dataRepresentation() }
            .map(standardize).map { ButtonAppearances.restoring(buttons, in: $0) }
    }

    /// Turns the in-memory markers in PDFKit's output into standard keys (see above).
    /// Data without markers comes back as it was. Should PDFKit ever write a file this
    /// can't edit safely (not one classic cross-reference table), or the result not open,
    /// the data comes back as PDFKit wrote it.
    static func standardize(_ data: Data) -> Data {
        guard data.range(of: Data(caretMarker.utf8)) != nil || data.range(of: Data(strikeMarker.utf8)) != nil,
              let table = CrossReference(data) else { return data }
        let annotations = table.annotationNumbers(in: data)

        // The objects holding a marker, and what each marker says.
        var carets: [String: (number: Int, generation: Int)] = [:]
        var objects: [Int: (span: Range<Int>, text: String, generation: Int)] = [:]
        var strikes: [(number: Int, id: String)] = []
        var ambiguous = Set<String>()
        for marker in [caretMarker, strikeMarker] {
            var from = data.startIndex
            while let found = data.range(of: Data(marker.utf8), in: from..<data.endIndex) {
                from = found.upperBound
                guard let object = table.object(containing: found.lowerBound, in: data) else { return data }
                if objects[object.number] == nil { objects[object.number] = (object.span, object.text, object.generation) }
                guard let id = value(after: marker, in: object.text) else { return data }
                if marker == caretMarker {
                    // The caret a page lists (not a stray copy of it). Two listed carets
                    // with one name can't be told apart: their strikeouts stay unlinked.
                    let listed = annotations.contains(object.number)
                    if let other = carets[id], other.number != object.number, listed,
                       annotations.contains(other.number) {
                        ambiguous.insert(id)
                    }
                    if listed || carets[id] == nil {
                        carets[id] = (object.number, object.generation)
                    }
                } else {
                    strikes.append((object.number, id))
                }
            }
        }

        carets = carets.filter { !ambiguous.contains($0.key) }

        // The new text of each of those objects.
        var edits: [(span: Range<Int>, bytes: Data)] = []
        for (number, object) in objects {
            var text = removing(caretMarker, from: removing(strikeMarker, from: object.text))
            if let id = carets.first(where: { $0.value.number == number })?.key,
               text.range(of: #"/NM[\s(<]"#, options: .regularExpression) == nil {
                text = inserting(" /NM \(literal(id))", into: text)
            }
            if let id = strikes.first(where: { $0.number == number })?.id, let caret = carets[id] {
                text = removingEntry("IRT", from: text)
                text = removingEntry("RT", from: text)
                text = removingEntry("IT", from: text)
                text = inserting(" /IRT \(caret.number) \(caret.generation) R /RT /Group /IT /StrikeOutTextEdit", into: text)
            }
            // A Replace's caret.
            if let id = carets.first(where: { $0.value.number == number })?.key,
               strikes.contains(where: { $0.id == id }) {
                text = removingEntry("IT", from: text)
                text = inserting(" /IT /Replace", into: text)
            }
            guard !text.contains(caretMarker), !text.contains(strikeMarker),
                  let bytes = text.data(using: .isoLatin1) else { return data }
            edits.append((object.span, bytes))
        }
        guard let output = table.rewriting(data, with: edits),
              let check = CGDataProvider(data: output as CFData).flatMap(CGPDFDocument.init),
              check.numberOfPages == CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)?.numberOfPages
        else { return data }
        return output
    }

    /// The string after `key` in an object's text: a literal (…) or a hex <…> string.
    private static func value(after key: String, in text: String) -> String? {
        guard let match = text.range(of: NSRegularExpression.escapedPattern(for: key) + #"\s*(\((?:[^()\\]|\\.)*\)|<[0-9A-Fa-f\s]*>)"#,
                                     options: .regularExpression) else { return nil }
        let token = text[match].drop(while: { $0 != "(" && $0 != "<" })
        if token.hasPrefix("<") {
            let hex = token.dropFirst().dropLast().filter { !$0.isWhitespace }
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return decode(bytes)
        }
        var bytes: [UInt8] = []
        var escaped = false
        for scalar in token.dropFirst().dropLast().unicodeScalars {
            if escaped {
                bytes.append(UInt8(truncatingIfNeeded: scalar.value))
                escaped = false
            } else if scalar == "\\" {
                escaped = true
            } else {
                bytes.append(UInt8(truncatingIfNeeded: scalar.value))
            }
        }
        return decode(bytes)
    }

    /// A PDF text string's bytes: UTF-16 with a byte-order mark, or PDFDocEncoding (ASCII
    /// for the IDs written here).
    private static func decode(_ bytes: [UInt8]) -> String? {
        if bytes.starts(with: [0xFE, 0xFF]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16BigEndian) }
        return String(bytes: bytes, encoding: .isoLatin1)
    }

    /// `key` and its string value taken out of an object's text.
    private static func removing(_ key: String, from text: String) -> String {
        text.replacingOccurrences(of: #"\s*"# + NSRegularExpression.escapedPattern(for: key)
                                      + #"\s*(\((?:[^()\\]|\\.)*\)|<[0-9A-Fa-f\s]*>)"#,
                                  with: "", options: .regularExpression)
    }

    /// The entry for `key` (a reference, a name or a string) taken out of an object's text.
    private static func removingEntry(_ key: String, from text: String) -> String {
        text.replacingOccurrences(of: #"\s*/"# + key + #"(?=[\s/(<])\s*(\d+\s+\d+\s+R|/[^\s/()<>\[\]]+|\((?:[^()\\]|\\.)*\))"#,
                                  with: "", options: .regularExpression)
    }

    /// `entry` added at the end of the object's dictionary (before its last ">>").
    private static func inserting(_ entry: String, into text: String) -> String {
        guard let end = text.range(of: ">>", options: .backwards) else { return text }
        return text.replacingCharacters(in: end.lowerBound..<end.lowerBound, with: entry + " ")
    }

    private static func literal(_ string: String) -> String {
        "(" + string.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)") + ")"
    }
}

extension PDFAnnotationKey {
    /// On a caret, in memory only: its /NM (see `ReplaceLinks`).
    static let postillaCaret = PDFAnnotationKey(rawValue: ReplaceLinks.caretMarker)
}

/// A file's one classic cross-reference table (as PDFKit writes it): where each object
/// starts, and how to write the file again with some objects' text changed and objects
/// added.
struct CrossReference {
    struct Entry {
        let number: Int
        var offset: Int
        let generation: Int
        let inUse: Bool
    }

    /// Sections of the table: first object number and entries.
    private var sections: [(first: Int, entries: [Entry])] = []
    /// Where the table ("xref") starts, and where its trailer starts.
    private let tableOffset: Int
    private let trailerOffset: Int
    /// Objects in use, by where they start.
    private let starts: [Entry]

    init?(_ data: Data) {
        // The last "startxref" names where the table is.
        let tailStart = max(data.startIndex, data.endIndex - 1024)
        guard let keyword = data.range(of: Data("startxref".utf8), options: .backwards, in: tailStart..<data.endIndex),
              let tail = String(data: data[keyword.upperBound...], encoding: .isoLatin1),
              let offset = Int(tail.split(whereSeparator: { $0.isWhitespace }).first ?? ""),
              offset >= 0, offset < data.count,
              let text = String(data: data[(data.startIndex + offset)...], encoding: .isoLatin1),
              text.hasPrefix("xref"),
              let trailer = text.range(of: "trailer") else { return nil }
        tableOffset = offset
        trailerOffset = offset + text.distance(from: text.startIndex, to: trailer.lowerBound)
        // A file updated incrementally has more than one table: not PDFKit's output.
        let trailerText = text[trailer.lowerBound...].prefix(4096)
        guard !trailerText.contains("/Prev"), !trailerText.contains("/XRefStm") else { return nil }

        let tokens = text[text.index(text.startIndex, offsetBy: 4)..<trailer.lowerBound]
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var i = 0
        while i + 1 < tokens.count {
            guard let first = Int(tokens[i]), let count = Int(tokens[i + 1]), i + 2 + count * 3 <= tokens.count
            else { return nil }
            i += 2
            var entries: [Entry] = []
            for k in 0..<count {
                guard let entryOffset = Int(tokens[i]), let generation = Int(tokens[i + 1]),
                      tokens[i + 2] == "n" || tokens[i + 2] == "f" else { return nil }
                entries.append(Entry(number: first + k, offset: entryOffset, generation: generation,
                                     inUse: tokens[i + 2] == "n"))
                i += 3
            }
            sections.append((first, entries))
        }
        guard i == tokens.count, !sections.isEmpty else { return nil }
        starts = sections.flatMap(\.entries).filter { $0.inUse && $0.offset > 0 }.sorted { $0.offset < $1.offset }
    }

    /// The object (number, generation, its bytes from "n g obj" to "endobj", their text)
    /// holding the byte at `position`. Nil if it's not an object's dictionary.
    func object(containing position: Int, in data: Data) -> (number: Int, generation: Int, span: Range<Int>, text: String)? {
        guard position < tableOffset, let entry = starts.last(where: { $0.offset <= position }),
              let end = data.range(of: Data("endobj".utf8), in: (data.startIndex + entry.offset)..<data.endIndex),
              position < end.lowerBound else { return nil }
        let span = entry.offset..<(end.upperBound - data.startIndex)
        guard let text = String(data: data[(data.startIndex + span.lowerBound)..<(data.startIndex + span.upperBound)],
                                encoding: .isoLatin1),
              text.hasPrefix("\(entry.number) \(entry.generation) obj"),
              text.range(of: #">>\s*stream[\r\n]"#, options: .regularExpression) == nil else { return nil }
        return (entry.number, entry.generation, span, text)
    }

    /// The number the first added object gets: one past the highest in the table.
    var size: Int { (sections.flatMap(\.entries).map(\.number).max() ?? 0) + 1 }

    /// Object `number` (as `object(containing:in:)` gives it), if the table has it in use.
    func object(number: Int, in data: Data) -> (number: Int, generation: Int, span: Range<Int>, text: String)? {
        guard let entry = starts.first(where: { $0.number == number }) else { return nil }
        return object(containing: entry.offset, in: data)
    }

    /// The numbers of the objects that pages list as their annotations (/Annots, an array
    /// or a reference to one).
    func annotationNumbers(in data: Data) -> Set<Int> {
        var numbers = Set<Int>()
        func references(in text: Substring) {
            guard let open = text.firstIndex(of: "["), let close = text[open...].firstIndex(of: "]") else { return }
            let tokens = text[text.index(after: open)..<close].split(whereSeparator: { $0.isWhitespace })
            var i = 0
            while i + 2 < tokens.count {
                if tokens[i + 2] == "R", let number = Int(tokens[i]) {
                    numbers.insert(number)
                    i += 3
                } else {
                    i += 1
                }
            }
        }
        var from = data.startIndex
        let key = Data("/Annots".utf8)
        while let found = data.range(of: key, in: from..<min(data.endIndex, data.startIndex + tableOffset)) {
            from = found.upperBound
            let end = min(data.endIndex, found.upperBound + 65536)
            guard let text = String(data: data[found.upperBound..<end], encoding: .isoLatin1) else { continue }
            let rest = text.drop(while: { $0.isWhitespace })
            if rest.hasPrefix("[") {
                references(in: rest)
            } else {
                // A reference to the array: "n g R".
                let tokens = rest.split(whereSeparator: { $0.isWhitespace }).prefix(3)
                guard tokens.count == 3, tokens[2].hasPrefix("R"), let number = Int(tokens[0]),
                      let entry = sections.flatMap(\.entries).first(where: { $0.number == number && $0.inUse }),
                      let arrayEnd = data.range(of: Data("endobj".utf8), in: (data.startIndex + entry.offset)..<data.endIndex),
                      let array = String(data: data[(data.startIndex + entry.offset)..<arrayEnd.lowerBound], encoding: .isoLatin1)
                else { continue }
                references(in: Substring(array))
            }
        }
        return numbers
    }

    /// `data` with each span (an object, from its offset) replaced, `added` objects (each
    /// written out whole, numbered from `size` on) after the others, and the table
    /// rewritten for the new offsets. Nil if an edit isn't before the table.
    func rewriting(_ data: Data, with edits: [(span: Range<Int>, bytes: Data)], adding added: [Data] = []) -> Data? {
        let edits = edits.sorted { $0.span.lowerBound < $1.span.lowerBound }
        guard edits.allSatisfy({ $0.span.upperBound <= tableOffset }) else { return nil }
        for (a, b) in zip(edits, edits.dropFirst()) where a.span.upperBound > b.span.lowerBound { return nil }

        var output = Data()
        var position = 0
        for edit in edits {
            output.append(data[(data.startIndex + position)..<(data.startIndex + edit.span.lowerBound)])
            output.append(edit.bytes)
            position = edit.span.upperBound
        }
        output.append(data[(data.startIndex + position)..<(data.startIndex + tableOffset)])
        var addedOffsets: [Int] = []
        for object in added {
            if output.last != 0x0A && output.last != 0x0D { output.append(0x0A) }
            addedOffsets.append(output.count)
            output.append(object)
        }

        // An object's new offset: moved by the edits before it.
        func moved(_ offset: Int) -> Int {
            offset + edits.filter { $0.span.upperBound <= offset }.reduce(0) { $0 + $1.bytes.count - $1.span.count }
        }
        let newTable = output.count
        var table = "xref\n"
        for section in sections {
            table += "\(section.first) \(section.entries.count)\n"
            for entry in section.entries {
                let offset = entry.inUse ? moved(entry.offset) : entry.offset
                table += String(format: "%010d %05d ", offset, entry.generation) + (entry.inUse ? "n" : "f") + "\r\n"
            }
        }
        if !added.isEmpty {
            table += "\(size) \(added.count)\n"
            for offset in addedOffsets { table += String(format: "%010d 00000 n", offset) + "\r\n" }
        }
        output.append(Data(table.utf8))
        // The trailer as it was, then where the table now is.
        guard let trailer = data.range(of: Data("startxref".utf8), options: .backwards,
                                       in: (data.startIndex + trailerOffset)..<data.endIndex) else { return nil }
        var trailerText = data[(data.startIndex + trailerOffset)..<trailer.lowerBound]
        if !added.isEmpty {
            guard let text = String(data: trailerText, encoding: .isoLatin1),
                  let sizeEntry = text.range(of: #"/Size\s+\d+"#, options: .regularExpression),
                  let bytes = text.replacingCharacters(in: sizeEntry, with: "/Size \(size + added.count)").data(using: .isoLatin1)
            else { return nil }
            trailerText = bytes
        }
        output.append(trailerText)
        output.append(Data("startxref\n\(newTable)\n%%EOF\n".utf8))
        return output
    }
}
