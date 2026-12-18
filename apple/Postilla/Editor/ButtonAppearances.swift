import PalimpsestKit
import PDFKit
import Compression

/// Keeps a saved checkbox or radio button drawn the way its form draws it, in each state.
///
/// ISO 32000 (12.7.4.2.3 and 12.7.4.2.4) gives such a button one normal appearance per
/// state: its /AP /N is a dictionary holding its on state (by name) and /Off, and its /AS
/// says which one shows. The field's value /V is a name too. PDFKit (as of macOS 27.2)
/// saves a button it has changed, whichever way it was changed, with /N as one drawing of
/// the state it was in, and with /V as a string; once the file is opened again PDFKit and
/// Preview draw a radio button that was turned off as nothing. No API reads or sets an
/// appearance dictionary, so this can't be prevented before saving. Instead:
///
/// - on opening a document or adding pages, `noteSources(on:)` copies each button's
///   appearance dictionary from the file its page came from: PDFKit changes its copy of
///   that file as soon as it draws a changed button, and as it saves;
/// - after, `restoring(_:in:)` finds each button PDFKit saved with one drawing, matched to
///   its source by field name and rectangle, gives it those drawings as /N again (added
///   to the file as new objects), and writes the values of the buttons' fields as names.
///
/// Buttons PDFKit left as they were, and files PDFKit writes in another layout, come back
/// as they are. So does a button whose state has no drawing in its form.
enum ButtonAppearances {
    /// A button's normal appearances, copied from its file.
    struct Source {
        let name: String
        let rect: CGRect
        /// Its states with a drawing.
        let states: Set<String>
        /// The dictionary, as `ObjectCopier` wrote it.
        let normal: String
    }

    /// A page's buttons, and the objects their appearances need.
    final class PageSources {
        let buttons: [Source]
        fileprivate let copier: ObjectCopier

        fileprivate init(buttons: [Source], copier: ObjectCopier) {
            self.buttons = buttons
            self.copier = copier
        }
    }

    /// The buttons of a document's pages.
    struct Sources {
        let pages: [PageSources]
        var buttons: [Source] { pages.flatMap(\.buttons) }
    }

    /// Each page's buttons as its file had them when it was opened (pages weakly held).
    private static let noted = NSMapTable<PDFPage, PageSources>.weakToStrongObjects()

    // MARK: On opening

    /// Copies the appearances of the buttons on `pages`, as their file has them: on
    /// opening a document or adding pages, before any button is changed.
    static func noteSources(on pages: [PDFPage]) {
        for page in pages {
            if let sources = copies(of: page) { noted.setObject(sources, forKey: page) }
        }
    }

    /// The buttons of `document`'s pages, as noted, or else (for a page that wasn't) as
    /// its file has them now.
    static func sources(in document: PDFDocument) -> Sources {
        Sources(pages: (0..<document.pageCount).compactMap { index in
            guard let page = document.page(at: index) else { return nil }
            return noted.object(forKey: page) ?? copies(of: page)
        })
    }

    /// The checkboxes and radio buttons of `page` whose file gives them an appearance per
    /// state, copied.
    private static func copies(of page: PDFPage) -> PageSources? {
        guard page.annotations.contains(where: { $0.isCheckbox || $0.isRadioButton }),
              let filePage = page.pageRef, let file = filePage.document,
              let annots = annotations(of: filePage, in: file) else { return nil }
        let copier = ObjectCopier()
        var buttons: [Source] = []
        for i in 0..<CGPDFArrayGetCount(annots) {
            var entry: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, i, &entry), let widget = entry,
                  name(widget, "Subtype") == "Widget", isToggle(widget),
                  let rect = rect(widget), let normal = normalAppearances(of: widget),
                  let copy = copier.copy(normal) else { continue }
            buttons.append(Source(name: page.fieldName(for: fullName(of: widget)), rect: rect, states: copy.states, normal: copy.text))
        }
        return buttons.isEmpty ? nil : PageSources(buttons: buttons, copier: copier)
    }

    /// A page's /Annots. (A page's own dictionary may lack it; then the page is looked up
    /// in its file's page tree.)
    private static func annotations(of page: CGPDFPage, in file: CGPDFDocument) -> CGPDFArrayRef? {
        var annots: CGPDFArrayRef?
        if let dictionary = page.dictionary, CGPDFDictionaryGetArray(dictionary, "Annots", &annots) { return annots }
        var pages: CGPDFDictionaryRef?
        guard let catalog = file.catalog, CGPDFDictionaryGetDictionary(catalog, "Pages", &pages), let pages,
              let leaf = pageTreeLeaf(page.pageNumber - 1, in: pages, depth: 0),
              CGPDFDictionaryGetArray(leaf, "Annots", &annots) else { return nil }
        return annots
    }

    private static func pageTreeLeaf(_ index: Int, in node: CGPDFDictionaryRef, depth: Int) -> CGPDFDictionaryRef? {
        var kids: CGPDFArrayRef?
        guard depth < 32 else { return nil }
        guard CGPDFDictionaryGetArray(node, "Kids", &kids), let kids else { return index == 0 ? node : nil }
        var remaining = index
        for i in 0..<CGPDFArrayGetCount(kids) {
            var kid: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(kids, i, &kid), let kid else { continue }
            var count: CGPDFInteger = 1
            if name(kid, "Type") != "Page" { CGPDFDictionaryGetInteger(kid, "Count", &count) }
            if remaining < count { return pageTreeLeaf(remaining, in: kid, depth: depth + 1) }
            remaining -= count
        }
        return nil
    }

    /// A checkbox or radio button: a button field (/FT, maybe inherited) that isn't a push
    /// button.
    private static func isToggle(_ widget: CGPDFDictionaryRef) -> Bool {
        guard inherited(widget, { name($0, "FT") }) == "Btn" else { return false }
        let flags = inherited(widget) { dictionary -> CGPDFInteger? in
            var value: CGPDFInteger = 0
            return CGPDFDictionaryGetInteger(dictionary, "Ff", &value) ? value : nil
        } ?? 0
        return flags & (1 << 16) == 0
    }

    /// /AP /N when it's a dictionary with a drawing for at least one state.
    private static func normalAppearances(of widget: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var ap: CGPDFDictionaryRef?, normal: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(widget, "AP", &ap), let ap,
              CGPDFDictionaryGetDictionary(ap, "N", &normal), let normal else { return nil }
        var hasDrawing = false
        CGPDFDictionaryApplyBlock(normal, { _, value, _ in
            if CGPDFObjectGetType(value) == .stream { hasDrawing = true }
            return !hasDrawing
        }, nil)
        return hasDrawing ? normal : nil
    }

    /// The field's full name: its own /T and those of its parents, joined by periods.
    private static func fullName(of widget: CGPDFDictionaryRef) -> String {
        var parts: [String] = []
        var node: CGPDFDictionaryRef? = widget
        for _ in 0..<32 {
            guard let current = node else { break }
            var string: CGPDFStringRef?
            if CGPDFDictionaryGetString(current, "T", &string), let string,
               let text = CGPDFStringCopyTextString(string) as String? {
                parts.insert(text, at: 0)
            }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        return parts.joined(separator: ".")
    }

    private static func inherited<T>(_ widget: CGPDFDictionaryRef, _ read: (CGPDFDictionaryRef) -> T?) -> T? {
        var node: CGPDFDictionaryRef? = widget
        for _ in 0..<32 {
            guard let current = node else { return nil }
            if let value = read(current) { return value }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        return nil
    }

    private static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    private static func rect(_ dictionary: CGPDFDictionaryRef) -> CGRect? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Rect", &array), let array, CGPDFArrayGetCount(array) == 4 else { return nil }
        var v = [CGPDFReal](repeating: 0, count: 4)
        for i in 0..<4 where !CGPDFArrayGetNumber(array, i, &v[i]) { return nil }
        return CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
    }

    // MARK: After saving

    /// `data` (PDFKit's output, one classic cross-reference table) with each button saved
    /// with one normal drawing given its source's drawings again, and its field's value
    /// written as a name. `data` as it is if nothing needs it, or if the result wouldn't
    /// open as the same document.
    static func restoring(_ sources: Sources, in data: Data) -> Data {
        guard !sources.buttons.isEmpty, let table = CrossReference(data) else { return data }
        var objects: [Int: SavedObject] = [:]
        func object(_ number: Int) -> SavedObject? {
            if let known = objects[number] { return known }
            guard let found = table.object(number: number, in: data), let parsed = SavedObject(found) else { return nil }
            objects[number] = parsed
            return parsed
        }
        var changed = Set<Int>()
        var used: [(widget: Int, normal: String, page: Int)] = []

        for number in table.annotationNumbers(in: data).sorted() {
            guard let widget = object(number), widget.name("Subtype") == "Widget" else { continue }
            // The widget and the fields above it, nearest first.
            var chain = [widget]
            while chain.count < 32, let parent = chain.last?.reference("Parent"), let next = object(parent) { chain.append(next) }
            let flags = Int(chain.lazy.compactMap { $0.number("Ff") }.first ?? 0)
            guard chain.lazy.compactMap({ $0.name("FT") }).first == "Btn", flags & (1 << 16) == 0 else { continue }

            // Values as names (PDFKit writes strings), on the field and its widgets.
            for link in chain {
                if let value = link.string("V") {
                    objects[link.number]!.set("V", to: ObjectCopier.nameText(value))
                    changed.insert(link.number)
                }
            }

            // Its appearances, if PDFKit saved one drawing.
            guard let appearance = widget.dictionary("AP"), appearance.reference("N") != nil,
                  let rect = widget.rect, let state = widget.name("AS") else { continue }
            let fieldName = chain.reversed().compactMap { $0.text("T") }.joined(separator: ".")
            guard let (page, source) = sources.pages.enumerated().lazy.compactMap({ page in
                      page.element.buttons.first { $0.name == fieldName && close($0.rect, rect) }.map { (page.offset, $0) }
                  }).first,
                  source.states.contains(state) else { continue }
            used.append((widget.number, source.normal, page))
        }

        // The copies those buttons need, numbered after the file's objects.
        var added: [Data] = []
        for (index, page) in sources.pages.enumerated() {
            let uses = used.filter { $0.page == index }
            guard !uses.isEmpty else { continue }
            let (resolve, copies) = page.copier.objects(for: uses.map(\.normal), numberedFrom: table.size + added.count)
            added += copies
            for use in uses {
                guard let appearance = objects[use.widget]?.dictionary("AP") else { continue }
                objects[use.widget]!.set("AP", to: appearance.replacing("N", with: resolve(use.normal)))
                changed.insert(use.widget)
            }
        }

        guard !changed.isEmpty else { return data }
        let edits = changed.compactMap { objects[$0] }.compactMap { object -> (span: Range<Int>, bytes: Data)? in
            object.text.data(using: .isoLatin1).map { (object.span, $0) }
        }
        guard edits.count == changed.count,
              let output = table.rewriting(data, with: edits, adding: added),
              let check = CGDataProvider(data: output as CFData).flatMap(CGPDFDocument.init),
              check.numberOfPages == CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)?.numberOfPages
        else { return data }
        return output
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.maxX - b.maxX) < 0.5 && abs(a.maxY - b.maxY) < 0.5
    }
}

// MARK: - PDFKit's output, object by object

/// An object of a saved file whose value is a dictionary, read with `PDFSyntax`, and
/// written again with some entries set.
private struct SavedObject {
    let number: Int
    let generation: Int
    let span: Range<Int>
    private(set) var dictionary: PDFSyntax.Dictionary

    init?(_ object: (number: Int, generation: Int, span: Range<Int>, text: String)) {
        guard let data = object.text.data(using: .isoLatin1),
              let header = data.range(of: Data("obj".utf8)) else { return nil }
        let syntax = PDFSyntax(Array(data))
        var position = header.upperBound - data.startIndex
        guard let value = syntax.value(at: &position), case .dictionary(let dictionary) = value.kind else { return nil }
        number = object.number
        generation = object.generation
        span = object.span
        self.dictionary = dictionary
    }

    func name(_ key: String) -> String? { dictionary.name(key) }
    func number(_ key: String) -> Double? { dictionary.number(key) }
    func reference(_ key: String) -> Int? { dictionary.reference(key) }
    func string(_ key: String) -> [UInt8]? { dictionary.string(key) }
    func dictionary(_ key: String) -> PDFSyntax.Dictionary? { dictionary.dictionary(key) }
    var rect: CGRect? { dictionary.rect }

    /// A text string (/T): UTF-16 with a byte-order mark, or PDFDocEncoding.
    func text(_ key: String) -> String? {
        guard let bytes = string(key) else { return nil }
        if bytes.starts(with: [0xFE, 0xFF]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16BigEndian) }
        return String(bytes: bytes, encoding: .isoLatin1)
    }

    mutating func set(_ key: String, to text: String) {
        dictionary = PDFSyntax.Dictionary(text: dictionary.replacing(key, with: text), parsedFrom: dictionary)
    }

    /// The object as it's written: "n g obj", its dictionary, "endobj".
    var text: String { "\(number) \(generation) obj\n\(dictionary.text)\nendobj" }
}

/// Just enough of PDF's syntax (ISO 32000, 7.3) to read and rewrite the dictionaries of a
/// file's objects: values are kept as the text they were written as.
private struct PDFSyntax {
    let bytes: [UInt8]
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    struct Value {
        let kind: Kind
        let text: String
    }

    indirect enum Kind {
        case dictionary(Dictionary), array([Value]), string([UInt8]), name(String), reference(Int), number(Double), other
    }

    struct Dictionary {
        /// Keys (without the slash, as written) and values, in order.
        var entries: [(key: String, value: Value)]

        init(entries: [(key: String, value: Value)]) { self.entries = entries }

        /// A dictionary whose text is `text`, read again.
        init(text: String, parsedFrom old: Dictionary) {
            var position = 0
            if let value = PDFSyntax(Array(text.utf8)).value(at: &position), case .dictionary(let parsed) = value.kind {
                self = parsed
            } else {
                self = old
            }
        }

        func value(_ key: String) -> Value? { entries.first { $0.key == key }?.value }
        func name(_ key: String) -> String? { if case .name(let n) = value(key)?.kind { return n }; return nil }
        func number(_ key: String) -> Double? { if case .number(let n) = value(key)?.kind { return n }; return nil }
        func reference(_ key: String) -> Int? { if case .reference(let n) = value(key)?.kind { return n }; return nil }
        func string(_ key: String) -> [UInt8]? { if case .string(let s) = value(key)?.kind { return s }; return nil }
        func dictionary(_ key: String) -> Dictionary? { if case .dictionary(let d) = value(key)?.kind { return d }; return nil }

        var rect: CGRect? {
            guard case .array(let items) = value("Rect")?.kind, items.count == 4 else { return nil }
            let v = items.compactMap { item -> Double? in if case .number(let n) = item.kind { return n }; return nil }
            guard v.count == 4 else { return nil }
            return CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1]))
        }

        var text: String { "<<" + entries.map { "/\($0.key) \($0.value.text)" }.joined(separator: " ") + ">>" }

        /// The dictionary's text with `key` set to `text` (added at the end if it wasn't there).
        func replacing(_ key: String, with text: String) -> String {
            var entries = self.entries.map { ($0.key, $0.value.text) }
            if let index = entries.firstIndex(where: { $0.0 == key }) {
                entries[index].1 = text
            } else {
                entries.append((key, text))
            }
            return "<<" + entries.map { "/\($0.0) \($0.1)" }.joined(separator: " ") + ">>"
        }
    }

    private static let delimiters = Set("()<>[]{}/%".utf8)
    private static func isSpace(_ byte: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(byte) }
    private static func isRegular(_ byte: UInt8) -> Bool { !isSpace(byte) && !delimiters.contains(byte) }

    private func skipSpace(_ i: inout Int) {
        while i < bytes.count {
            if Self.isSpace(bytes[i]) {
                i += 1
            } else if bytes[i] == UInt8(ascii: "%") {
                while i < bytes.count, bytes[i] != 10, bytes[i] != 13 { i += 1 }
            } else {
                return
            }
        }
    }

    private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: Unicode.ASCII.self) }

    /// The value starting at `i` (after any space), and `i` moved past it.
    func value(at i: inout Int) -> Value? {
        skipSpace(&i)
        guard i < bytes.count else { return nil }
        let start = i
        let byte = bytes[i]
        func done(_ kind: Kind) -> Value {
            Value(kind: kind, text: String(bytes: bytes[start..<i], encoding: .isoLatin1) ?? "")
        }
        switch byte {
        case UInt8(ascii: "<") where i + 1 < bytes.count && bytes[i + 1] == UInt8(ascii: "<"):
            i += 2
            var entries: [(key: String, value: Value)] = []
            while true {
                skipSpace(&i)
                guard i + 1 < bytes.count else { return nil }
                if bytes[i] == UInt8(ascii: ">"), bytes[i + 1] == UInt8(ascii: ">") { i += 2; break }
                guard bytes[i] == UInt8(ascii: "/") else { return nil }
                i += 1
                let keyStart = i
                while i < bytes.count, Self.isRegular(bytes[i]) { i += 1 }
                let key = String(bytes: bytes[keyStart..<i], encoding: .isoLatin1) ?? ""
                guard let item = value(at: &i) else { return nil }
                entries.append((key, item))
            }
            return done(.dictionary(Dictionary(entries: entries)))
        case UInt8(ascii: "<"):
            i += 1
            var digits: [UInt8] = []
            while i < bytes.count, bytes[i] != UInt8(ascii: ">") {
                if !Self.isSpace(bytes[i]) { digits.append(bytes[i]) }
                i += 1
            }
            guard i < bytes.count else { return nil }
            i += 1
            if digits.count % 2 == 1 { digits.append(UInt8(ascii: "0")) }
            var decoded: [UInt8] = []
            for k in stride(from: 0, to: digits.count, by: 2) {
                guard let b = UInt8(String(decoding: digits[k...k + 1], as: Unicode.ASCII.self), radix: 16) else { return nil }
                decoded.append(b)
            }
            return done(.string(decoded))
        case UInt8(ascii: "("):
            i += 1
            var depth = 1
            var decoded: [UInt8] = []
            while i < bytes.count {
                let b = bytes[i]
                i += 1
                if b == UInt8(ascii: "\\") {
                    guard i < bytes.count else { return nil }
                    let e = bytes[i]
                    i += 1
                    switch e {
                    case UInt8(ascii: "n"): decoded.append(10)
                    case UInt8(ascii: "r"): decoded.append(13)
                    case UInt8(ascii: "t"): decoded.append(9)
                    case UInt8(ascii: "b"): decoded.append(8)
                    case UInt8(ascii: "f"): decoded.append(12)
                    case 13: if i < bytes.count, bytes[i] == 10 { i += 1 }
                    case 10: break
                    case UInt8(ascii: "0")...UInt8(ascii: "7"):
                        var octal = Int(e - UInt8(ascii: "0"))
                        for _ in 0..<2 where i < bytes.count && (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(bytes[i]) {
                            octal = octal * 8 + Int(bytes[i] - UInt8(ascii: "0"))
                            i += 1
                        }
                        decoded.append(UInt8(truncatingIfNeeded: octal))
                    default: decoded.append(e)
                    }
                } else if b == UInt8(ascii: "(") {
                    depth += 1
                    decoded.append(b)
                } else if b == UInt8(ascii: ")") {
                    depth -= 1
                    if depth == 0 { return done(.string(decoded)) }
                    decoded.append(b)
                } else {
                    decoded.append(b)
                }
            }
            return nil
        case UInt8(ascii: "["):
            i += 1
            var items: [Value] = []
            while true {
                skipSpace(&i)
                guard i < bytes.count else { return nil }
                if bytes[i] == UInt8(ascii: "]") { i += 1; break }
                guard let item = value(at: &i) else { return nil }
                items.append(item)
            }
            return done(.array(items))
        case UInt8(ascii: "/"):
            i += 1
            var decoded: [UInt8] = []
            while i < bytes.count, Self.isRegular(bytes[i]) {
                if bytes[i] == UInt8(ascii: "#"), i + 2 < bytes.count,
                   let b = UInt8(String(decoding: bytes[(i + 1)...(i + 2)], as: Unicode.ASCII.self), radix: 16) {
                    decoded.append(b)
                    i += 3
                } else {
                    decoded.append(bytes[i])
                    i += 1
                }
            }
            return done(.name(String(bytes: decoded, encoding: .isoLatin1) ?? ""))
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."):
            while i < bytes.count, Self.isRegular(bytes[i]) { i += 1 }
            guard let number = Double(text(start..<i)) else { return nil }
            // "n g R": a reference.
            var look = i
            skipSpace(&look)
            let generationStart = look
            while look < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[look]) { look += 1 }
            if look > generationStart, Int(text(start..<i)) != nil {
                skipSpace(&look)
                if look < bytes.count, bytes[look] == UInt8(ascii: "R"),
                   look + 1 == bytes.count || !Self.isRegular(bytes[look + 1]) {
                    i = look + 1
                    return done(.reference(Int(number)))
                }
            }
            return done(.number(number))
        default:
            guard Self.isRegular(byte) else { return nil }
            while i < bytes.count, Self.isRegular(bytes[i]) { i += 1 }
            return done(.other)
        }
    }
}

// MARK: - Copying from the form's file

/// Copies objects of a file read with Core Graphics, as text for another file:
/// dictionaries and arrays in place, streams (which must be objects of their own) as
/// objects to add, each copied once. Until the other file is known, a copied stream is
/// referred to by a placeholder; `objects(for:numberedFrom:)` numbers the ones needed.
private final class ObjectCopier {
    /// A copied stream: its dictionary's text (with placeholders) and its data.
    private struct Stream {
        var head: String
        var body: Data
    }

    private var copies: [Stream] = []
    private var streams: [CGPDFStreamRef: Int] = [:]
    private static let mark: Character = "\u{1}"

    /// A copy of the appearance dictionary `dictionary` (state name → drawing), and its
    /// states with a drawing. Nil if something in it can't be copied.
    func copy(_ dictionary: CGPDFDictionaryRef) -> (text: String, states: Set<String>)? {
        var states = Set<String>()
        CGPDFDictionaryApplyBlock(dictionary, { key, value, _ in
            if CGPDFObjectGetType(value) == .stream { states.insert(String(cString: key)) }
            return true
        }, nil)
        guard !states.isEmpty, let text = text(ofDictionary: dictionary, depth: 0) else { return nil }
        // Every stream it needs was copied whole (one that couldn't be has no dictionary).
        var seen = Set<Int>()
        var pending = Self.placeholders(in: text)
        while let index = pending.popLast() {
            guard seen.insert(index).inserted else { continue }
            guard !copies[index].head.isEmpty else { return nil }
            pending += Self.placeholders(in: copies[index].head)
        }
        return (text, states)
    }

    /// The copied streams `texts` need (and those they need in turn), as whole objects
    /// numbered from `first` on, and a function writing their numbers into a text.
    func objects(for texts: [String], numberedFrom first: Int) -> (resolve: (String) -> String, objects: [Data]) {
        var order: [Int] = []
        var numbers: [Int: Int] = [:]
        var pending = texts.flatMap(Self.placeholders)
        while let index = pending.popLast() {
            guard numbers[index] == nil else { continue }
            numbers[index] = first + order.count
            order.append(index)
            pending += Self.placeholders(in: copies[index].head)
        }
        let resolve = { (text: String) -> String in
            var result = ""
            var parts = text.split(separator: Self.mark, omittingEmptySubsequences: false).makeIterator()
            var inside = false
            while let part = parts.next() {
                if inside, let index = Int(part), let number = numbers[index] { result += "\(number) 0 R" } else { result += part }
                inside.toggle()
            }
            return result
        }
        let objects = order.map { index -> Data in
            var object = Data("\(numbers[index]!) 0 obj\n\(resolve(copies[index].head))\nstream\n".utf8)
            object.append(copies[index].body)
            object.append(Data("\nendstream\nendobj\n".utf8))
            return object
        }
        return (resolve, objects)
    }

    private static func placeholders(in text: String) -> [Int] {
        text.split(separator: mark, omittingEmptySubsequences: false).enumerated()
            .compactMap { $0.offset % 2 == 1 ? Int($0.element) : nil }
    }

    private func text(ofDictionary dictionary: CGPDFDictionaryRef, depth: Int, skipping skipped: Set<String> = []) -> String? {
        guard depth < 32 else { return nil }
        var parts: [String] = []
        var ok = true
        CGPDFDictionaryApplyBlock(dictionary, { key, value, _ in
            let name = String(cString: key)
            // Links up to a page or a field would bring the whole document along.
            guard !skipped.contains(name), name != "Parent", name != "P" else { return true }
            guard let text = self.text(of: value, depth: depth + 1) else { ok = false; return false }
            parts.append(Self.nameText(Array(name.utf8)) + " " + text)
            return true
        }, nil)
        return ok ? "<<" + parts.joined(separator: " ") + ">>" : nil
    }

    private func text(of object: CGPDFObjectRef, depth: Int) -> String? {
        guard depth < 32 else { return nil }
        switch CGPDFObjectGetType(object) {
        case .null:
            return "null"
        case .boolean:
            var value: CGPDFBoolean = 0
            return CGPDFObjectGetValue(object, .boolean, &value) ? (value != 0 ? "true" : "false") : nil
        case .integer:
            var value: CGPDFInteger = 0
            return CGPDFObjectGetValue(object, .integer, &value) ? String(value) : nil
        case .real:
            var value: CGPDFReal = 0
            guard CGPDFObjectGetValue(object, .real, &value) else { return nil }
            return Self.numberText(Double(value))
        case .name:
            var value: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .name, &value), let value else { return nil }
            return Self.nameText(Array(String(cString: value).utf8))
        case .string:
            var value: CGPDFStringRef?
            guard CGPDFObjectGetValue(object, .string, &value), let value, let start = CGPDFStringGetBytePtr(value) else {
                return "<>"
            }
            let bytes = UnsafeBufferPointer(start: start, count: CGPDFStringGetLength(value))
            return "<" + bytes.map { String(format: "%02X", $0) }.joined() + ">"
        case .array:
            var value: CGPDFArrayRef?
            guard CGPDFObjectGetValue(object, .array, &value), let array = value else { return nil }
            var items: [String] = []
            for i in 0..<CGPDFArrayGetCount(array) {
                var item: CGPDFObjectRef?
                guard CGPDFArrayGetObject(array, i, &item), let item, let text = text(of: item, depth: depth + 1) else { return nil }
                items.append(text)
            }
            return "[" + items.joined(separator: " ") + "]"
        case .dictionary:
            var value: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &value), let dictionary = value else { return nil }
            return text(ofDictionary: dictionary, depth: depth)
        case .stream:
            var value: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &value), let stream = value else { return nil }
            return reference(to: stream, depth: depth)
        @unknown default:
            return nil
        }
    }

    /// A placeholder for a copy of `stream`, copied the first time.
    private func reference(to stream: CGPDFStreamRef, depth: Int) -> String? {
        if let index = streams[stream] { return "\(Self.mark)\(index)\(Self.mark)" }
        guard copies.count < 4096, let dictionary = CGPDFStreamGetDictionary(stream) else { return nil }
        var format = CGPDFDataFormat.raw
        guard let decoded = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
        // Noted first, so a stream reached again from inside itself isn't copied twice.
        let index = copies.count
        streams[stream] = index
        copies.append(Stream(head: "", body: Data()))
        guard let entries = text(ofDictionary: dictionary, depth: depth,
                                 skipping: ["Length", "Filter", "DecodeParms", "DL", "F", "FFilter", "FDecodeParms"])
        else { return nil }

        var body = decoded
        var filter = ""
        switch format {
        case .jpegEncoded: filter = " /Filter /DCTDecode"
        case .JPEG2000: filter = " /Filter /JPXDecode"
        default:
            if let compressed = Self.flate(decoded) {
                body = compressed
                filter = " /Filter /FlateDecode"
            }
        }
        copies[index] = Stream(head: String(entries.dropLast(2)) + filter + " /Length \(body.count)>>", body: body)
        return "\(Self.mark)\(index)\(Self.mark)"
    }

    /// `data` compressed as FlateDecode reads it (zlib: deflate with a header and an
    /// Adler-32 checksum). Nil if it doesn't get smaller.
    private static func flate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var deflated = [UInt8](repeating: 0, count: data.count + 64)
        let count = data.withUnsafeBytes { source in
            compression_encode_buffer(&deflated, deflated.count, source.bindMemory(to: UInt8.self).baseAddress!,
                                      data.count, nil, COMPRESSION_ZLIB)
        }
        guard count > 0, count + 6 < data.count else { return nil }
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = (b << 16) | a
        var output = Data([0x78, 0x9C])
        output.append(contentsOf: deflated[0..<count])
        output.append(contentsOf: [UInt8(adler >> 24), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF), UInt8(adler & 0xFF)])
        return output
    }

    /// A name written as PDF writes names: characters outside printable ASCII, and
    /// delimiters, as #xx.
    static func nameText(_ bytes: [UInt8]) -> String {
        let delimiters = Set("()<>[]{}/%#".utf8)
        return "/" + bytes.map { byte in
            byte < 0x21 || byte > 0x7E || delimiters.contains(byte) ? String(format: "#%02X", byte) : String(UnicodeScalar(byte))
        }.joined()
    }

    private static func numberText(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int(value)) }
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}
