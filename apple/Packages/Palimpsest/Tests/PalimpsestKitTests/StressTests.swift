// SPDX-License-Identifier: GPL-3.0-or-later
//
// Random edits, undos, redos and saves, each save read again and compared with what was
// on screen and in the store. The runs are the same each time (a number names each);
// PALIMPSEST_STRESS_SECONDS=300 runs more of them.

import PDFKit
import XCTest
@testable import Palimpsest
@testable import PalimpsestKit

final class StressTests: XCTestCase {
    /// The same numbers for the same seed.
    struct Numbers: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int { Int.random(in: 0..<max(n, 1), using: &self) }
    }

    static let owned: Set<PDFName> = ["Square", "Circle", "Ink", "Line", "Highlight", "Underline", "Squiggly", "StrikeOut",
                                     "Caret", "Text", "FreeText", "Stamp"]
    static let options = FileBridge.Options(ignoredChanges: { $0.type == "Link" ? ["/A", "/Dest"] : [] })

    /// A form with a field of each kind, a nested one with widgets on two pages, a choice
    /// whose options only partly have values of their own, a shape under a link, and the
    /// link to the last page.
    static func form(pages: Int = 2, value: String) -> Data {
        let drawing = "<</Type/XObject/Subtype/Form/BBox[0 0 10 10]/Length 23>>\nstream\n0 0 1 rg 2 2 6 6 re f  \nendstream"
        func button(_ parent: Int, _ state: String, _ y: Int) -> String {
            "<</Type/Annot/Subtype/Widget/Parent \(parent) 0 R/Rect[20 \(y) 30 \(y + 10)]/F 4/AS/Off/AP<</N<</\(state) 6 0 R/Off 6 0 R>>>>>>"
        }
        func text(_ entries: String, _ rect: String) -> String {
            "<</Type/Annot/Subtype/Widget\(entries)/Rect[\(rect)]/F 4/DA(/Helv 12 Tf 0 g)>>"
        }
        let kids = (0..<pages).map { "\(40 + $0) 0 R" }.joined(separator: " ")
        var objects: [(Int, String)] = [
            (1, "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[11 0 R 12 0 R 13 0 R 14 0 R 22 0 R 26 0 R]"
                + "/DA(/Helv 12 Tf 0 g)/DR<</Font<</Helv 5 0 R>>>>>>>>"),
            (2, "<</Type/Pages/Kids[\(kids)]/Count \(pages)/MediaBox[0 0 300 300]>>"),
            (5, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"), (6, drawing),
            (11, text("/FT/Tx/T(name)/V(\(value))", "20 20 120 40")),
            (12, text("/FT/Ch/Ff 131072/T(pick)/V(a)/Opt[[(a)(Apple)][(b)(Banana)]]", "20 60 120 80")),
            (13, "<</FT/Btn/T(tick)/V/Off/Kids[15 0 R]>>"), (14, "<</FT/Btn/Ff 49152/T(radio)/V/Off/Kids[16 0 R 17 0 R]>>"),
            (15, button(13, "Yes", 100)), (16, button(14, "One", 120)), (17, button(14, "Two", 140)),
            (20, "<</Type/Annot/Subtype/Square/Rect[200 10 220 30]/C[1 0 0]/F 4/NM(s)>>"),
            (21, "<</Type/Annot/Subtype/Link/Rect[200 50 220 70]/Dest[\(39 + pages) 0 R/Fit]/F 4/NM(l)>>"),
            (22, "<</T(group)/FT/Tx/Kids[23 0 R]>>"), (23, "<</T(inner)/Parent 22 0 R/V(\(value) in)/Kids[24 0 R 25 0 R]>>"),
            (24, text("/Parent 23 0 R", "20 200 120 220")), (25, text("/Parent 23 0 R", "20 230 120 250")),
            (26, text("/FT/Ch/Ff 131072/T(land)/V(fr)/Opt[(Italy)[(fr)(France)](Spain)]", "150 60 250 80"))
        ]
        for i in 0..<pages {
            let annotations = i == 0 ? "/Annots[11 0 R 12 0 R 15 0 R 16 0 R 17 0 R 20 0 R 21 0 R 24 0 R 26 0 R]" : i == 1 ? "/Annots[25 0 R]" : ""
            objects.append((40 + i, "<</Type/Page/Parent 2 0 R\(annotations)>>"))
        }
        var out = "%PDF-1.7\n", offsets: [(Int, Int)] = []
        for (number, body) in objects {
            offsets.append((number, out.utf8.count))
            out += "\(number) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 1\n0000000000 65535 f\r\n"
        for (number, offset) in offsets { out += "\(number) 1\n" + String(format: "%010ld 00000 n\r\n", offset) }
        return Data((out + "trailer\n<</Size \(40 + pages)/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF\n").utf8)
    }

    static func files() throws -> [(name: String, data: Data)] {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PalimpsestTests/Fixtures")
        return try [("two-page form", form(value: "old")), ("three-page form", form(pages: 3, value: "x"))]
            + FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter { $0.hasSuffix(".pdf") }.sorted()
                .map { ($0, try Data(contentsOf: fixtures.appendingPathComponent($0))) }
    }

    /// A document's pages, annotations and field values, without object numbers.
    static func contents(_ document: Palimpsest.Document) throws -> [String] {
        let pages = try document.pageIDs
        let left: Set<String> = ["Parent", "P", "Popup", "IRT", "M", "StructParent"]
        func text(_ value: PDFObject, _ depth: Int) -> String {
            switch value {
            case .reference(let id):
                if let page = pages.firstIndex(where: { $0.number == id.number }) { return "page\(page)" }
                return depth > 0 ? text(document.object(id), depth - 1) : "…"
            case .array(let items): return "[" + items.map { text($0, depth) }.joined(separator: " ") + "]"
            case .dictionary(let d):
                return "<" + d.map { ($0.key.string, $0.value) }.filter { !left.contains($0.0) }.sorted { $0.0 < $1.0 }
                    .map { "\($0.0)=\(text($0.1, depth))" }.joined(separator: " ") + ">"
            case .stream(let s): return "stream \(s.encodedData.hashValue)"
            default: return String(decoding: Serializer.bytes(of: value), as: UTF8.self)
            }
        }
        return try pages.enumerated().map { index, id in
            let page = Page(document: document, id: id)
            return try "\(index) turned \(page.rotation) " + page.annotations.map { text(.dictionary($0.dictionary), 3) }.joined(separator: "|")
        } + (document.acroForm?.fields ?? []).map { field in
            "\(field.fullName) \(field.widgetIDs.count) " + (document.value(of: field).map { text($0, 1) } ?? "-")
        }.sorted()
    }

    /// What PDFKit shows of each page.
    static func shown(_ pdf: PDFDocument) -> [String] {
        (0..<pdf.pageCount).map { index in
            let page = pdf.page(at: index)!
            return "\(index) turned \(page.rotation) " + page.annotations.filter { $0.type != "Popup" }.map { a in
                var value = ""
                if a.type == "Widget" {
                    value = a.widgetFieldType == .button ? "\(a.buttonWidgetState.rawValue)" : a.widgetStringValue ?? ""
                    value = ["a": "Apple", "b": "Banana", "fr": "France"][value] ?? value
                }
                // (PDFKit gives a note's icon a size of its own.)
                let width = a.type == "Text" ? 0 : Int(a.bounds.width.rounded())
                return "\(a.type ?? "?") \(Int(a.bounds.minX.rounded())) \(Int(a.bounds.maxY.rounded())) \(width) \(value)"
            }.joined(separator: "|")
        }
    }

    static func difference(_ a: [String], _ b: [String]) -> String {
        guard a.count == b.count else { return "\(a.count) entries, not \(b.count)" }
        for (x, y) in zip(a, b) where x != y {
            let xs = x.split(separator: "|"), ys = y.split(separator: "|")
            for (p, q) in zip(xs, ys) where p != q { return "\(p.prefix(250)) ≠ \(q.prefix(250))" }
            return "\(xs.count) annotations, not \(ys.count)"
        }
        return "the same"
    }

    static func reopened(_ data: Data) throws -> [String] {
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        FileBridge.correctChoices(in: pdf, from: try Document(data: data))
        return shown(pdf)
    }

    /// Runs `session` with one seed after another: `runs` of them, or for as long as asked.
    private func sessions(_ runs: UInt64, _ session: (inout Numbers, UInt64) throws -> Void) rethrows {
        let seconds = ProcessInfo.processInfo.environment["PALIMPSEST_STRESS_SECONDS"].flatMap(Double.init)
        let end = Date().addingTimeInterval(seconds ?? 0)
        var run: UInt64 = 0
        while seconds == nil ? run < runs : Date() < end {
            run += 1
            var numbers = Numbers(state: run)
            try autoreleasepool { try session(&numbers, run) }
        }
        print("\(name): \(run) sessions")
    }

    private static func widgets(_ pdf: PDFDocument) -> [PDFAnnotation] {
        (0..<pdf.pageCount).flatMap { pdf.page(at: $0)!.annotations.filter { $0.type == "Widget" } }
    }

    func testEditsInTheStore() throws {
        let files = try Self.files()
        let opened = files.filter { (try? EditableFile(data: $0.data)) != nil }
        let sources = files.compactMap { file in
            (try? PageSource(data: file.data)).flatMap { source in PDFDocument(data: file.data).map { (file.name, source, $0.pageCount, file.data) } }
        }
        XCTAssertGreaterThan(opened.count, 10)
        try sessions(250) { numbers, run in
            let (name, data) = opened[numbers.below(opened.count)]
            var log = ["run \(run), \(name)"]
            func fail(_ what: String) { XCTFail(what + "\n" + log.joined(separator: ", ")) }
            let file = try EditableFile(data: data, ownedTypes: Self.owned), pdf = file.pdf
            let bridge = try FileBridge(data: data, document: pdf, options: Self.options, store: file)
            typealias Step = (change: Document.Change, contents: [String], shown: [String])
            let start = try Self.contents(file.document)
            var undo: [Step] = [], redo: [Step] = []
            for _ in 0..<(8 + numbers.below(14)) {
                let count = pdf.pageCount, before = try Self.contents(file.document), shown = Self.shown(pdf)
                var change: Document.Change?
                switch numbers.below(13) {
                case 0:
                    let i = numbers.below(count)
                    log.append("turn \(i)")
                    change = try file.edit { try $0.setRotation(try $0.page(at: i).rotation + 90, ofPage: i) }
                case 1 where count > 1:
                    let i = numbers.below(count), j = numbers.below(count)
                    log.append("move \(i) to \(j)")
                    change = try file.edit { try $0.movePages(at: [i], to: j) }
                case 2 where count > 1:
                    let i = numbers.below(count)
                    log.append("delete \(i)")
                    change = try file.edit { try $0.takeOutPages(at: [i]) }
                case 3, 4:
                    let (name, source, pageCount, data) = sources[numbers.below(sources.count)]
                    // (Opened for this insertion, as the app does: see `insertPages`.)
                    let theirs = try XCTUnwrap(PDFDocument(data: data))
                    let first = numbers.below(pageCount), at = numbers.below(count + 1)
                    let indexes = pageCount > 1 && numbers.below(2) == 0 ? [first, (first + 1) % pageCount] : [first]
                    log.append("insert \(name) \(indexes) at \(at)")
                    do { change = try file.insertPages(indexes.map { (theirs.page(at: $0)!.copy() as! PDFPage, source, $0) }, at: at) } catch { fail("Not inserted: \(error)") }
                case 5, 6, 7:
                    let all = Self.widgets(pdf)
                    guard !all.isEmpty else { continue }
                    let widget = all[numbers.below(all.count)]
                    log.append("fill \(widget.fieldName ?? "-")")
                    do {
                        switch widget.widgetFieldType {
                        case .text: change = try file.fill(widget, with: "v\(numbers.below(1000))")
                        case .choice: change = try file.fill(widget, with: widget.choices?.randomElement(using: &numbers) ?? "z")
                        default: change = try file.press(widget, on: widget.widgetControlType == .radioButtonControl || numbers.below(2) == 0)
                        }
                    } catch PalimpsestError.refused { log.append("(refused)") }
                case 8:
                    let i = numbers.below(count), x = numbers.below(200)
                    log.append("add on \(i)")
                    change = try file.edit { _ = try $0.page(at: i).addAnnotation(.shape(rect: CGRect(x: x, y: 5, width: 30, height: 20), color: [1, 0, 0])) }
                case 9:
                    let all = (0..<count).flatMap { i in pdf.page(at: i)!.annotations.compactMap { a in (a as? StoreAnnotation).map { (i, $0.objectID) } } }
                    guard !all.isEmpty else { continue }
                    let (i, id) = all[numbers.below(all.count)]
                    log.append("remove \(id.number)")
                    change = try file.edit { try $0.page(at: i).removeAnnotation(id) }
                case 10:
                    guard let step = undo.popLast() else { continue }
                    log.append("undo")
                    file.undo(step.change)
                    redo.append(step)
                    let now = try Self.contents(file.document), nowShown = Self.shown(pdf)
                    if now != step.contents { fail("Undone, the file differs: \(Self.difference(now, step.contents))") }
                    if nowShown != step.shown { fail("Undone, the screen differs: \(Self.difference(nowShown, step.shown))") }
                    continue
                case 11:
                    guard let step = redo.popLast() else { continue }
                    log.append("redo")
                    file.redo(step.change)
                    undo.append(step)
                    continue
                default:
                    log.append("save")
                    guard let saved = bridge.save(pdf) else { fail("Not saved"); return }
                    XCTAssertTrue(saved.data.starts(with: bridge.data), log.joined(separator: ", "))
                    if !saved.incremental { fail("Saved whole: \(saved.whyWhole ?? "")"); return }
                    if let why = bridge.savedThroughCopy { fail("Saved through PDFKit's copy: \(why)") }
                    if !saved.problems.isEmpty { fail("\(saved.problems)") }
                    if !bridge.unrecordedChanges.isEmpty { fail("Not recorded: \(bridge.unrecordedChanges)"); return }
                    let written = try Self.contents(Document(data: saved.data)), again = try Self.reopened(saved.data)
                    if written != before { fail("The saved file differs: \(Self.difference(written, before))") }
                    if again != shown { fail("Opened again, it looks otherwise: \(Self.difference(again, shown))") }
                    try bridge.didSave(saved.data, document: pdf)
                    continue
                }
                guard let change else {
                    if try Self.contents(file.document) != before { fail("A refused edit left changes") }
                    continue
                }
                undo.append((change, before, shown))
                redo = []
            }
            while let step = undo.popLast() { file.undo(step.change) }
            let end = try Self.contents(file.document)
            if end != start { fail("All undone, the file differs: \(Self.difference(end, start))") }
        }
    }

    /// The same with the edits made to PDFKit's document, as with the store turned off.
    func testEditsInPDFKit() throws {
        FileBridge.checksSaves = true
        let files = try Self.files()
        let opened = files.filter { file in PDFDocument(data: file.data).map { (try? FileBridge(data: file.data, document: $0)) != nil } ?? false }
        XCTAssertGreaterThan(opened.count, 10)
        try sessions(250) { numbers, run in
            let (name, data) = opened[numbers.below(opened.count)]
            var log = ["run \(run), \(name)"]
            func fail(_ what: String) { XCTFail(what + "\n" + log.joined(separator: ", ")) }
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let bridge = try FileBridge(data: data, document: pdf, options: Self.options)
            var deleted: (page: PDFPage, index: Int)?
            for _ in 0..<(6 + numbers.below(10)) {
                let count = pdf.pageCount
                switch numbers.below(12) {
                case 0:
                    let i = numbers.below(count)
                    log.append("turn \(i)")
                    pdf.page(at: i)!.rotation += 90
                case 1 where count > 1:
                    let i = numbers.below(count)
                    log.append("delete \(i)")
                    deleted = (pdf.page(at: i)!, i)
                    pdf.removePage(at: i)
                case 2 where count > 1:
                    let i = numbers.below(count), j = numbers.below(count - 1), page = pdf.page(at: i)!
                    log.append("move \(i) to \(j)")
                    pdf.removePage(at: i)
                    pdf.insertPage(page, at: j)
                case 3:
                    // As the app does.
                    let (name, data) = files[numbers.below(files.count)]
                    guard let theirs = PDFDocument(data: data), let source = try? PageSource(data: data) else { continue }
                    let i = numbers.below(theirs.pageCount), at = numbers.below(count + 1), page = theirs.page(at: i)!.copy() as! PDFPage
                    log.append("insert \(name) \(i) at \(at)")
                    let others = Self.shown(pdf)
                    pdf.separateFields(on: [page])
                    pdf.insertPage(page, at: at)
                    if let why = bridge.noteInserted(page, from: source, index: i) { fail("Not noted: \(why)") }
                    var now = Self.shown(pdf)
                    now.remove(at: at)
                    let values = { (pages: [String]) in pages.map { $0.drop { $0 != " " } } }
                    if values(now) != values(others) { fail("The page inserted changed others: \(Self.difference(now, others))") }
                case 4, 5:
                    let all = Self.widgets(pdf).filter { $0.widgetFieldType == .text }
                    guard !all.isEmpty else { continue }
                    let widget = all[numbers.below(all.count)]
                    log.append("fill \(widget.fieldName ?? "-")")
                    let value = "v\(numbers.below(1000))"
                    for each in all where each.fieldName == widget.fieldName { each.widgetStringValue = value; each.markEdited() }
                case 6:
                    let all = Self.widgets(pdf).filter { $0.widgetFieldType == .button }
                    guard !all.isEmpty else { continue }
                    let button = all[numbers.below(all.count)], isRadio = button.widgetControlType == .radioButtonControl
                    log.append("press \(button.fieldName ?? "-") \(button.buttonWidgetStateString)")
                    let on = isRadio || button.buttonWidgetState != .onState
                    let group = all.filter { $0.fieldName == button.fieldName }.map { ($0, $0.buttonWidgetStateString) }
                    let chosen = button.buttonWidgetStateString
                    // Those off first, and /AS with the state, as the app does.
                    for turningOn in [false, true] {
                        for (each, state) in group where (on && state == chosen) == turningOn {
                            each.buttonWidgetState = turningOn ? .onState : .offState
                            each.setValue(turningOn ? "/" + state : "/Off", forAnnotationKey: .appearanceState)
                            each.markEdited()
                        }
                    }
                case 7 where count > 1:
                    // A page taken out, another form's put in, and both undone.
                    let i = numbers.below(count), page = pdf.page(at: i)!, before = Self.shown(pdf)
                    let other = try XCTUnwrap(PDFDocument(data: Self.form(value: "other")))
                    log.append("delete \(i), insert, undo both")
                    pdf.removePage(at: i)
                    let inserted = other.page(at: 0)!.copy() as! PDFPage
                    pdf.separateFields(on: [inserted])
                    pdf.insertPage(inserted, at: 0)
                    pdf.removePage(at: 0)
                    pdf.insertPage(page, at: i)
                    if Self.shown(pdf) != before { fail("Undone, the screen differs: \(Self.difference(Self.shown(pdf), before))") }
                case 8:
                    // Back, after a save perhaps.
                    guard let (page, i) = deleted else { continue }
                    log.append("put back")
                    deleted = nil
                    pdf.insertPage(page, at: min(i, count))
                case 9:
                    let i = numbers.below(count)
                    log.append("add on \(i)")
                    let square = PDFAnnotation(bounds: CGRect(x: numbers.below(200), y: 5, width: 30, height: 20), forType: .square, withProperties: nil)
                    square.color = .red
                    pdf.page(at: i)!.addAnnotation(square)
                    square.markEdited()
                default:
                    log.append("save")
                    let shown = Self.shown(pdf)
                    guard let saved = bridge.save(pdf) else { fail("Not saved"); return }
                    if !saved.incremental { fail("Saved whole: \(saved.whyWhole ?? "")"); return }
                    if !saved.problems.isEmpty { fail("\(saved.problems)") }
                    let again = try Self.reopened(saved.data)
                    if again != shown { fail("Opened again, it looks otherwise: \(Self.difference(again, shown))") }
                    try bridge.didSave(saved.data, document: pdf)
                }
            }
        }
    }
}
