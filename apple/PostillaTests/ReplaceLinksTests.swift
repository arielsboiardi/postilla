import XCTest
import PDFKit

/// Replace marks (a StrikeOut grouped with a Caret by the strikeout's /IRT) keep each
/// strikeout with the caret its /IRT names, through opening, copying pages and saving,
/// even when several marks share their bounds (see `ReplaceLinks`).
///
/// The tests run without the app: its sources are compiled into this bundle, so nothing
/// is launched and the app's own settings and saved tabs aren't touched.
final class ReplaceLinksTests: XCTestCase {

    // MARK: Pairing on open

    /// Two Replace marks whose strikeouts share one rect and carets another, both carets
    /// named alike, linked crosswise: each strikeout must get the caret its /IRT names,
    /// whatever order PDFKit lists the annotations in (`orders(of:)`).
    func testCrossedPairsWithTheSameBoundsKeepTheirOwnCarets() throws {
        let document = try XCTUnwrap(PDFDocument(data: Self.crossedPairs(strikeNotes: true, caretNames: true)))
        let page = try XCTUnwrap(document.page(at: 0))
        let filePage = try XCTUnwrap(document.documentRef?.page(at: 1))
        for annotations in Self.orders(of: page.annotations) {
            let pairs = ReplaceLinks.filePairs(among: annotations, in: filePage)
            XCTAssertEqual(pairs.count, 2)
            for (strike, caret) in pairs {
                // "strike for A" goes with caret "A".
                XCTAssertEqual(strike.contents?.last.map(String.init), caret.contents)
            }
        }
    }

    /// Strikeouts alike in everything, carets told apart only by their notes: each caret
    /// is paired once, in either order.
    func testIdenticalStrikeoutsPairEachCaretOnce() throws {
        let document = try XCTUnwrap(PDFDocument(data: Self.crossedPairs(strikeNotes: false, caretNames: false)))
        let page = try XCTUnwrap(document.page(at: 0))
        let filePage = try XCTUnwrap(document.documentRef?.page(at: 1))
        for annotations in Self.orders(of: page.annotations) {
            let pairs = ReplaceLinks.filePairs(among: annotations, in: filePage)
            XCTAssertEqual(pairs.count, 2)
            XCTAssertEqual(Set(pairs.map { ObjectIdentifier($0.0) }).count, 2)
            XCTAssertEqual(Set(pairs.compactMap { $0.1.contents }), ["A", "B"])
        }
    }

    /// Opened and saved as the app does: linked in memory to its own caret, carets given
    /// distinct names, and each strikeout's /IRT in the saved file the right caret.
    func testOpeningAndSavingKeepsEachLink() throws {
        let document = try XCTUnwrap(PDFDocument(data: Self.crossedPairs(strikeNotes: true, caretNames: true)))
        ReplaceLinks.linkPairs(in: document)
        let page = try XCTUnwrap(document.page(at: 0))
        let strikes = page.annotations.filter { $0.subtypeName == "StrikeOut" }
        XCTAssertEqual(strikes.count, 2)
        for strike in strikes {
            XCTAssertEqual(strike.contents?.last.map(String.init), strike.replacingCaret?.contents)
        }
        let names = page.annotations.filter(\.isCaret).compactMap(\.annotationName)
        XCTAssertEqual(Set(names).count, 2, "carets sharing an /NM get distinct names")

        let saved = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        let links = try Self.savedLinks(in: saved)
        XCTAssertEqual(links.count, 2)
        for link in links {
            XCTAssertEqual(link.page, link.caretPage)
            XCTAssertEqual(link.strikeNote.last.map(String.init), link.caretNote)
        }
    }

    /// Two strikeouts grouped with one caret (another app's file): the caret pairs with
    /// the first; the second is an ordinary strikeout. And a paired strikeout's own note
    /// (other apps write one) isn't listed or given a post-it: the group's note is its caret's.
    func testCaretPairsWithOneStrikeout() throws {
        let data = Self.pdf(pages: [[4, 5, 6]], objects: [
            4: Self.strike(irt: 6, note: "first"),
            5: Self.strike(irt: 6, note: "second"),
            6: "<< /Type /Annot /Subtype /Caret /Rect \(Self.caretRect) /C [1 0 0] /F 4 /IT /Replace /Contents (new) >>",
        ])
        let document = try XCTUnwrap(PDFDocument(data: data))
        ReplaceLinks.linkPairs(in: document)
        let annotations = try XCTUnwrap(document.page(at: 0)?.annotations)
        let first = try XCTUnwrap(annotations.first { $0.contents == "first" })
        let second = try XCTUnwrap(annotations.first { $0.contents == "second" })
        let caret = try XCTUnwrap(annotations.first(where: \.isCaret))
        XCTAssertTrue(first.replacingCaret === caret)
        XCTAssertTrue(caret.replacedText === first)
        XCTAssertNil(second.replacingCaret)
        XCTAssertFalse(first.isListed)
        XCTAssertTrue(second.isListed)
    }

    // MARK: Edge cases

    /// The repo's file of Replace marks that are easy to read wrongly, which the desktop
    /// app's tests read too (desktop/tests/data/make-fixtures.sh says what each page has).
    private static let edgeCases = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("desktop/tests/data/replace-edge-cases.pdf")

    /// Each page's marks by note, with their partner's note ("" for none), as read.
    private static let edgeCasePairs: [[String: String]] = [
        ["Strike A": "REPLACE ALPHA", "REPLACE ALPHA": "Strike A",
         "Strike B": "REPLACE BETA", "REPLACE BETA": "Strike B"],
        ["Strike C": "REPLACE CHARLIE", "REPLACE CHARLIE": "Strike C",
         "Strike D": "REPLACE DELTA", "REPLACE DELTA": "Strike D"],
        ["Strike E": "REPLACE ECHO", "REPLACE ECHO": "Strike E"],
        ["Strike F": "REPLACE FOXTROT", "REPLACE FOXTROT": "Strike F"],
        ["Strike G1": "REPLACE GOLF", "Strike G2": "", "REPLACE GOLF": "Strike G1"],
        ["ORPHAN INSERT": "", "Ordinary strikeout": "", "Wrong target type": "",
         "Cross-page target": "", "Not a caret": ""],
    ]

    /// Every case read as the desktop app reads it; carets given names unique in the
    /// document; and after saving, each pair's strikeout linked to its caret on its page.
    func testEdgeCasesReadAndSaveAsExpected() throws {
        let document = try XCTUnwrap(PDFDocument(url: Self.edgeCases), "missing \(Self.edgeCases.path)")
        ReplaceLinks.linkPairs(in: document)
        XCTAssertEqual(document.pageCount, Self.edgeCasePairs.count)
        var names: [String] = []
        for index in 0..<document.pageCount {
            let annotations = try XCTUnwrap(document.page(at: index)?.annotations)
            var found: [String: String] = [:]
            for annotation in annotations {
                found[annotation.contents ?? ""] = annotation.textEditPartner?.contents ?? ""
                if annotation.isCaret, let name = annotation.annotationName { names.append(name) }
            }
            XCTAssertEqual(found, Self.edgeCasePairs[index], "page \(index + 1)")
        }
        XCTAssertEqual(Set(names).count, names.count, "caret names unique in the document")

        let links = try Self.savedLinks(in: XCTUnwrap(ReplaceLinks.standardData(of: document)))
        for (index, pairs) in Self.edgeCasePairs.enumerated() {
            for (strike, caret) in pairs where strike.hasPrefix("Strike") && !caret.isEmpty {
                XCTAssertTrue(links.contains {
                    $0.page == index + 1 && $0.strikeNote == strike && $0.caretPage == index + 1 && $0.caretNote == caret
                }, "saved: \(strike) → \(caret) on page \(index + 1)")
            }
        }
    }

    // MARK: Copying pages

    /// A page duplicated within its document (as Duplicate or Paste does) brings its
    /// carets' names along: they're renamed, and each copy's strikeout is saved linked to
    /// the caret on its own page.
    func testDuplicatedPageLinksToItsOwnCaret() throws {
        let original = try XCTUnwrap(PDFDocument(data: Self.onePair()))
        ReplaceLinks.linkPairs(in: original)
        let copy = try XCTUnwrap(original.page(at: 0)?.copy() as? PDFPage)
        ReplaceLinks.renameCarets(on: [copy], joining: original)
        original.insert(copy, at: 1)

        let first = try XCTUnwrap(original.page(at: 0)?.annotations.first { $0.isCaret })
        let second = try XCTUnwrap(original.page(at: 1)?.annotations.first { $0.isCaret })
        XCTAssertNotEqual(first.annotationName, second.annotationName)
        XCTAssertTrue(original.page(at: 1)?.annotations.contains { $0.replacingCaret === second } == true)

        let links = try Self.savedLinks(in: XCTUnwrap(ReplaceLinks.standardData(of: original)))
        XCTAssertEqual(links.map(\.page).sorted(), [1, 2])
        for link in links { XCTAssertEqual(link.page, link.caretPage) }
    }

    /// PDFKit's annotations in their order, and as PDFKit might list them otherwise: all
    /// reversed, and only the strikeouts or only the carets reversed (which pairs marks
    /// wrongly if they're matched by order alone).
    private static func orders(of annotations: [PDFAnnotation]) -> [[PDFAnnotation]] {
        let strikes = annotations.filter { $0.subtypeName == "StrikeOut" }
        let carets = annotations.filter(\.isCaret)
        return [annotations, annotations.reversed(), strikes.reversed() + carets, strikes + carets.reversed()]
    }

    // MARK: Files

    private static let strikeRect = "[30 146 94 162]"
    private static let caretRect = "[90 141.84 98.8 149.84]"
    private static let quads = "[30 162 94 162 30 146 94 146]"

    /// Two Replace marks with identical bounds: strikeouts (objects 4 and 5) and carets
    /// "A" (6) and "B" (7), the first strikeout linked to "B" and the second to "A".
    private static func crossedPairs(strikeNotes: Bool, caretNames: Bool) -> Data {
        let name = caretNames ? " /NM (SAME)" : ""
        return pdf(pages: [[4, 5, 6, 7]], objects: [
            4: strike(irt: 7, note: strikeNotes ? "strike for B" : nil),
            5: strike(irt: 6, note: strikeNotes ? "strike for A" : nil),
            6: "<< /Type /Annot /Subtype /Caret /Rect \(caretRect) /C [1 0 0] /F 4 /IT /Replace /Contents (A)\(name) >>",
            7: "<< /Type /Annot /Subtype /Caret /Rect \(caretRect) /C [1 0 0] /F 4 /IT /Replace /Contents (B)\(name) >>",
        ])
    }

    /// One Replace mark: strikeout 4 linked to caret 5.
    private static func onePair() -> Data {
        pdf(pages: [[4, 5]], objects: [
            4: strike(irt: 5, note: nil),
            5: "<< /Type /Annot /Subtype /Caret /Rect \(caretRect) /C [1 0 0] /F 4 /IT /Replace /NM (ONE) /Contents (new) >>",
        ])
    }

    private static func strike(irt: Int, note: String?) -> String {
        let contents = note.map { " /Contents (\($0))" } ?? ""
        return "<< /Type /Annot /Subtype /StrikeOut /Rect \(strikeRect) /QuadPoints \(quads) /C [1 0 0] /F 4"
            + " /IRT \(irt) 0 R /RT /Group /IT /StrikeOutTextEdit\(contents) >>"
    }

    /// A PDF whose pages (200 × 200, objects 3, 103, …) list the given annotation objects.
    private static func pdf(pages: [[Int]], objects annotations: [Int: String]) -> Data {
        var objects: [Int: String] = annotations
        let pageNumbers = pages.indices.map { 3 + 100 * $0 }
        objects[1] = "<< /Type /Catalog /Pages 2 0 R >>"
        objects[2] = "<< /Type /Pages /Kids [\(pageNumbers.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pages.count) >>"
        for (number, annots) in zip(pageNumbers, pages) {
            objects[number] = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [\(annots.map { "\($0) 0 R" }.joined(separator: " "))] >>"
        }
        var data = Data("%PDF-1.7\n".utf8)
        var offsets: [Int: Int] = [:]
        for number in objects.keys.sorted() {
            offsets[number] = data.count
            data.append(Data("\(number) 0 obj\n\(objects[number]!)\nendobj\n".utf8))
        }
        let size = (objects.keys.max() ?? 0) + 1
        let xref = data.count
        var table = "xref\n0 \(size)\n0000000000 65535 f \n"
        for number in 1..<size {
            table += offsets[number].map { String(format: "%010d 00000 n \n", $0) } ?? "0000000000 65535 f \n"
        }
        table += "trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(table.utf8))
        return data
    }

    /// Each Replace strikeout in a saved file, read by Core Graphics: its page, its note,
    /// and the page and note of the caret its /IRT names.
    private struct SavedLink {
        let page: Int
        let strikeNote: String
        let caretPage: Int?
        let caretNote: String?
    }

    private static func savedLinks(in data: Data) throws -> [SavedLink] {
        let file = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        // Every annotation object, with the page that lists it. Core Graphics hands out
        // one dictionary per object, so an /IRT target is found among these.
        var listed: [(dictionary: CGPDFDictionaryRef, page: Int)] = []
        for number in 1...max(1, file.numberOfPages) {
            guard let dictionary = file.page(at: number)?.dictionary else { continue }
            var annots: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "Annots", &annots), let annots else { continue }
            for i in 0..<CGPDFArrayGetCount(annots) {
                var entry: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(annots, i, &entry), let entry { listed.append((entry, number)) }
            }
        }
        return listed.compactMap { strike -> SavedLink? in
            guard name(strike.dictionary, "Subtype") == "StrikeOut" else { return nil }
            var target: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(strike.dictionary, "IRT", &target), let caret = target else { return nil }
            return SavedLink(page: strike.page, strikeNote: text(strike.dictionary, "Contents") ?? "",
                             caretPage: listed.first { $0.dictionary == caret }?.page,
                             caretNote: text(caret, "Contents"))
        }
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
}
