import XCTest
import PDFKit

/// Links stay as they came through everything the app does with them (hovering, following,
/// previews, saving, saving again, copying pages), and go where the file says, even in
/// files PDFKit has already damaged (see `LinkTargets`).
///
/// PDFKit (macOS 27.2) gives a link that has a /Dest a new /A as soon as its `action` is
/// read, and saves it with a name where the page's reference belongs, which no reader can
/// follow. So the saves here are compared, object by object (`PDFComparison`), with a save
/// of the document as it opened: PDFKit writes the keys of links whose actions were taken
/// off again in another order, so their bytes differ. (That a save without edits keeps the
/// file is `SaveIntegrityTests`.)
///
/// PDFKit before macOS 27 writes a file anew when it saves it, links too (see the README):
/// there links are written anew, to where their file says, and saves are compared by what
/// a reader sees.
///
/// The documents are `links.pdf` and `links-damaged.pdf` in `apple/TestData` (see its
/// README), written by `testMakeFixtures`; what the saves wrote goes to
/// `apple/TestData/Output`.
final class LinkTargetsTests: XCTestCase {

    /// The links of `links.pdf`, top to bottom on page 1, then page 3's: where each goes.
    struct Expected {
        let label: String
        let page: Int        // 0-based page the link is on
        let minY: CGFloat    // its rect's bottom
        let target: Int      // 0-based page it goes to
        let y: CGFloat?      // the point's top, if the destination gives one
        let isInternal: Bool
        /// Whether PDFKit follows it itself: it doesn't read a /Dest that is a name (looked
        /// up in the catalog's /Dests, as PDF 1.1 had it), in any file.
        var pdfKitFollows = true
    }

    static let expected: [Expected] = [
        Expected(label: "named destination", page: 0, minY: 640, target: 1, y: 500, isInternal: true),
        Expected(label: "named destination with byte-order marks inside", page: 0, minY: 600, target: 2, y: 300, isInternal: true),
        Expected(label: "explicit destination", page: 0, minY: 560, target: 1, y: 650, isInternal: true),
        Expected(label: "destination by name", page: 0, minY: 520, target: 2, y: 600, isInternal: true,
                 pdfKitFollows: false),
        Expected(label: "go-to action", page: 0, minY: 480, target: 2, y: 200, isInternal: true),
        Expected(label: "web address", page: 0, minY: 440, target: -1, y: nil, isInternal: false),
        Expected(label: "back to page 1", page: 2, minY: 100, target: 0, y: nil, isInternal: true),
    ]

    // MARK: Following

    func testLinksGoWhereTheFileSays() throws {
        let document = try Self.open("links.pdf")
        try Self.checkTargets(in: document)
    }

    /// Links PDFKit saved with a page it can't find again still go where they pointed: by
    /// the /Dest beside the action, or by the page number in PDFKit's name.
    func testDamagedLinksStillGoWhereTheyPointed() throws {
        let document = try Self.open("links-damaged.pdf")
        // PDFKit itself can't follow them (or this test no longer tests anything).
        let link = try XCTUnwrap(Self.link(Self.expected[0], in: document))
        XCTAssertNil(link.destination?.page, "PDFKit follows the damaged link on its own now")
        try Self.checkTargets(in: document)
    }

    /// A standard destination wins over PDFKit's name: a link whose bad name says page 1
    /// and whose /Dest says page 2 goes to page 2.
    func testStandardDestinationWinsOverPDFKitsName() throws {
        let document = try Self.open("links-damaged.pdf")
        let conflicting = Expected(label: "conflicting", page: 2, minY: 140, target: 1, y: 650, isInternal: true)
        let link = try XCTUnwrap(Self.link(conflicting, in: document))
        let destination = try XCTUnwrap(LinkTargets.destination(of: link, in: document))
        XCTAssertEqual(destination.page.map(document.index(for:)), 1)
        XCTAssertEqual(destination.point.y, 650, accuracy: 0.5)
    }

    // MARK: Saving

    /// Using the links (reading their actions as PDFKit's view does, following them,
    /// previewing them) changes nothing in the saved file: it has the same objects as a save
    /// of the untouched document.
    func testUsingLinksDoesNotChangeTheSavedFile() throws {
        let untouched = try XCTUnwrap(ReplaceLinks.standardData(of: try Self.open("links.pdf")))
        try Self.write(untouched, as: "links saved.pdf")
        try Self.checkSaved(untouched, pages: 3)

        let document = try Self.open("links.pdf")
        Self.use(document)
        let used = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        try Self.write(used, as: "links saved after use.pdf")
        PDFComparison.assertSameSave(used, untouched, "a save after using the links")
        // The document still follows them after the save.
        try Self.checkTargets(in: document)
    }

    /// Opened, used and saved, again and again: each save keeps the links, and saving
    /// what was saved writes the same file.
    func testRepeatedSavesKeepTheLinks() throws {
        var data = try Data(contentsOf: Self.data.appendingPathComponent("links.pdf"))
        var saves: [Data] = []
        for round in 1...3 {
            let document = try XCTUnwrap(PDFDocument(data: data))
            _ = EditorState(document: document)
            Self.use(document)
            data = try XCTUnwrap(ReplaceLinks.standardData(of: document))
            try Self.write(data, as: "links saved \(round) times.pdf")
            try Self.checkSaved(data, pages: 3)
            saves.append(data)
        }
        PDFComparison.assertSameSave(saves[2], saves[1], "the third save and the second")
        PDFComparison.assertSameSave(saves[1], saves[0], "the second save and the first")
    }

    /// Pages duplicated in the document, inserted from another, and copied out as a
    /// document of their own, after their links were used: every link is saved so that it
    /// works. (With pages added, PDFKit writes every link anew: named destinations become
    /// page references, which every reader follows; links on the copies go to the pages
    /// the originals go to.)
    func testCopiedPagesKeepTheirLinks() throws {
        let document = try XCTUnwrap(PDFDocument(url: Self.data.appendingPathComponent("links.pdf")))
        let editor = EditorState(document: document)
        Self.use(document)
        editor.insertPages(from: document, pages: nil, at: 3)
        let other = try EditorState.openSource(Self.data.appendingPathComponent("links.pdf"))
        Self.use(other)
        editor.insertPages(from: other, pages: nil, at: 6)
        XCTAssertEqual(document.pageCount, 9)
        Self.use(document)
        let saved = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        try Self.write(saved, as: "links with copied pages.pdf")
        try Self.checkSaved(saved, pages: 9, pagesCopied: true)

        let copy = try XCTUnwrap(editor.pdfData(ofPages: [0, 1, 2]))
        try Self.write(copy, as: "links copied out.pdf")
        try Self.checkSaved(copy, pages: 3, pagesCopied: true)
    }

    // MARK: Checks

    /// What the app and PDFKit's view do with links: read their actions, destinations and
    /// addresses, follow them, preview them.
    static func use(_ document: PDFDocument) {
        let view = AnnotatingPDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        view.document = document
        // Following a link has PDFKit post an accessibility "page changed" notice later.
        // Fired after the test, with the view gone, it crashes the test run
        // (NSRangeException in -[PDFView _axPostPageChangeNotification:]).
        defer {
            NSObject.cancelPreviousPerformRequests(withTarget: view)
            view.document = nil
        }
        let previewer = LinkPreviewer(document: document)
        for index in 0..<document.pageCount {
            for link in document.page(at: index)?.annotations ?? [] where link.type == "Link" {
                _ = link.action
                _ = link.destination
                _ = link.url
                _ = previewer.content(for: link)
                if link.url == nil { view.follow(link) }
            }
        }
    }

    /// Every link of `links.pdf` goes to its page and point.
    static func checkTargets(in document: PDFDocument, file: StaticString = #filePath, line: UInt = #line) throws {
        for expected in expected {
            let link = try XCTUnwrap(link(expected, in: document), expected.label, file: file, line: line)
            let destination = LinkTargets.destination(of: link, in: document)
            guard expected.isInternal else {
                XCTAssertNotNil(link.url, expected.label, file: file, line: line)
                continue
            }
            let page = try XCTUnwrap(destination?.page, expected.label, file: file, line: line)
            XCTAssertEqual(document.index(for: page), expected.target, expected.label, file: file, line: line)
            if let y = expected.y {
                XCTAssertEqual(destination?.point.y ?? 0, y, accuracy: 0.5, expected.label, file: file, line: line)
            }
        }
    }

    /// A saved file whose links are all as in `links.pdf`, on every copy of its three
    /// pages: no destination names its page (PDFKit's damage), those that came with a /Dest
    /// have it and no /A, and PDFKit, opening the file anew, follows each to a page with the
    /// text of the one it went to (the app, where PDFKit can't: see
    /// `Expected.pdfKitFollows`). With `pagesCopied`, or before macOS 27 (which writes
    /// every link anew), every link has both a /Dest and an /A to the page; with
    /// `pagesCopied`, the destination by name is lost: PDFKit can't read it, so it drops it
    /// (before macOS 27, only on pages from another file: see `LinkTargets`).
    static func checkSaved(_ data: Data, pages: Int, pagesCopied: Bool = false,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        let document = try XCTUnwrap(PDFDocument(data: data), file: file, line: line)
        let original = try XCTUnwrap(PDFDocument(url: Self.data.appendingPathComponent("links.pdf")), file: file, line: line)
        XCTAssertEqual(document.pageCount, pages, file: file, line: line)
        XCTAssertNil(data.range(of: Data("/#2323".utf8)), "a destination names its page instead of referring to it",
                     file: file, line: line)
        let filePDF = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!), file: file, line: line)
        for copy in 0..<pages / 3 {
            for expected in expected {
                let index = copy * 3 + expected.page
                let what = "\(expected.label) on page \(index + 1)"
                let link = try XCTUnwrap(link(expected, in: document, page: index), what, file: file, line: line)
                let object = try XCTUnwrap(fileObject(of: expected, on: index, in: filePDF), what, file: file, line: line)
                guard expected.isInternal else {
                    XCTAssertNotNil(link.url, what, file: file, line: line)
                    continue
                }
                if pagesCopied && !expected.pdfKitFollows {
                    let options = XCTExpectedFailure.Options()
                    options.isStrict = PDFComparison.pdfKitKeepsFiles
                    XCTExpectFailure("PDFKit drops a /Dest that is a name when it writes links anew", options: options) {
                        XCTAssertTrue(has(object, "Dest"), what)
                    }
                    continue
                }
                if pagesCopied || !PDFComparison.pdfKitKeepsFiles {
                    // Written anew: PDFKit gives each link a /Dest and an /A, both to the page.
                } else if expected.label == "go-to action" {
                    XCTAssertTrue(has(object, "A") && !has(object, "Dest"), "\(what): /A only", file: file, line: line)
                } else {
                    XCTAssertTrue(has(object, "Dest") && !has(object, "A"), "\(what): /Dest only", file: file, line: line)
                }
                // PDFKit's own reading, as Preview has it, where it has one.
                let destination = expected.pdfKitFollows ? link.destination : LinkTargets.destination(of: link, in: document)
                let page = try XCTUnwrap(destination?.page, what, file: file, line: line)
                XCTAssertEqual(page.string, original.page(at: expected.target)?.string, "\(what): goes to another page",
                               file: file, line: line)
            }
        }
    }

    static func link(_ expected: Expected, in document: PDFDocument, page: Int? = nil) -> PDFAnnotation? {
        document.page(at: page ?? expected.page)?.annotations
            .first { $0.type == "Link" && abs($0.bounds.minY - expected.minY) < 0.5 }
    }

    /// The link's dictionary in the file, by its /Rect.
    static func fileObject(of expected: Expected, on page: Int, in file: CGPDFDocument) -> CGPDFDictionaryRef? {
        var annots: CGPDFArrayRef?
        guard let dictionary = file.page(at: page + 1)?.dictionary,
              CGPDFDictionaryGetArray(dictionary, "Annots", &annots), let annots else { return nil }
        for i in 0..<CGPDFArrayGetCount(annots) {
            var entry: CGPDFDictionaryRef?
            var rect: CGPDFArrayRef?
            var y: CGPDFReal = 0
            guard CGPDFArrayGetDictionary(annots, i, &entry), let entry,
                  CGPDFDictionaryGetArray(entry, "Rect", &rect), let rect, CGPDFArrayGetNumber(rect, 1, &y)
            else { continue }
            if abs(y - expected.minY) < 0.5 { return entry }
        }
        return nil
    }

    static func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var object: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, key, &object)
    }

    // MARK: Files

    static let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestData")

    /// A document from `apple/TestData`, opened as the app opens one.
    static func open(_ name: String) throws -> PDFDocument {
        let document = try XCTUnwrap(PDFDocument(url: data.appendingPathComponent(name)),
                                     "\(name) is missing: make it with POSTILLA_MAKE_FIXTURES=1 (see TestData/README.md)")
        _ = EditorState(document: document)
        return document
    }

    /// Writes a save to `apple/TestData/Output`.
    static func write(_ save: Data, as name: String) throws {
        let folder = data.appendingPathComponent("Output")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try save.write(to: folder.appendingPathComponent(name))
    }

    /// Makes `links.pdf` and `links-damaged.pdf` again, when POSTILLA_MAKE_FIXTURES is set.
    func testMakeFixtures() throws {
        guard ProcessInfo.processInfo.environment["POSTILLA_MAKE_FIXTURES"] != nil else {
            throw XCTSkip("Set POSTILLA_MAKE_FIXTURES to make the test documents again")
        }
        try Self.linksPDF(damaged: false).write(to: Self.data.appendingPathComponent("links.pdf"))
        try Self.linksPDF(damaged: true).write(to: Self.data.appendingPathComponent("links-damaged.pdf"))
    }

    // MARK: Making the documents

    /// Three Letter pages, written out by hand (PDFKit can't write a /Dest that works).
    ///
    /// Page 1 lists the links of `expected`, one under the other, each over its label;
    /// pages 2 and 3 have a line of text where each destination points; page 3 links back
    /// to page 1. Damaged, the links with a /Dest also have the /A a PDFKit save gives them
    /// (its page a name: `/#2323` and the page number), and the go-to action has only that.
    static func linksPDF(damaged: Bool) -> Data {
        func text(_ lines: [(String, CGFloat)]) -> String {
            lines.map { "BT /F1 14 Tf 72 \(Int($0.1 + 5)) Td (\($0.0)) Tj ET" }.joined(separator: "\n")
        }
        func bad(_ page: Int, _ rest: String) -> String {
            damaged ? " /A << /S /GoTo /D [ /#2323\(page) \(rest) ] >>" : ""
        }
        func link(_ y: Int, _ entries: String) -> String {
            "<< /Type /Annot /Subtype /Link /Rect [ 72 \(y) 400 \(y + 20) ] /Border [ 0 0 0 ]\(entries) >>"
        }
        // Text-string name with byte-order marks inside, as some layout programs write.
        let marks = "<FEFF0072006500660065FEFF00720065006E0063FEFFFEFF0065002000330029>"
        let page1 = text(expected.filter { $0.page == 0 }.map { ("\(Int(($0.minY - 440) / -40 + 6)). \($0.label)", $0.minY) })
        let page2 = text([("Page 2", 740), ("Explicit destination lands here", 650), ("Chapter two", 500)])
        let page3 = text([("Page 3", 740), ("Section three", 600), ("Reference 3", 300), ("Figure 1", 200),
                          ("Back to page 1", 100)])
        let goTo = damaged ? " /A << /S /GoTo /D [ /#23233 /XYZ 72 200 null ] >>"
                           : " /A << /S /GoTo /D [ 5 0 R /XYZ 72 200 null ] >>"
        let objects: [String] = [
            /* 1 */ "<< /Type /Catalog /Pages 2 0 R /Names << /Dests 10 0 R >> /Dests 11 0 R >>",
            /* 2 */ "<< /Type /Pages /Kids [ 3 0 R 4 0 R 5 0 R ] /Count 3 >>",
            /* 3 */ "<< /Type /Page /Parent 2 0 R /MediaBox [ 0 0 612 792 ] /Contents 6 0 R /Resources << /Font << /F1 9 0 R >> >> /Annots [ 13 0 R 14 0 R 15 0 R 16 0 R 17 0 R 18 0 R ] >>",
            /* 4 */ "<< /Type /Page /Parent 2 0 R /MediaBox [ 0 0 612 792 ] /Contents 7 0 R /Resources << /Font << /F1 9 0 R >> >> >>",
            /* 5 */ "<< /Type /Page /Parent 2 0 R /MediaBox [ 0 0 612 792 ] /Contents 8 0 R /Resources << /Font << /F1 9 0 R >> >> /Annots [ 19 0 R\(damaged ? " 20 0 R" : "") ] >>",
            /* 6 */ stream(page1),
            /* 7 */ stream(page2),
            /* 8 */ stream(page3),
            /* 9 */ "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            /* 10 */ "<< /Names [ (chapter-two) [ 4 0 R /XYZ 72 500 null ] \(marks) [ 5 0 R /XYZ 72 300 null ] ] >>",
            /* 11 */ "<< /section-three [ 5 0 R /FitH 600 ] >>",
            /* 12 */ "<< /Title (Postilla link tests) /Producer (Postilla tests) >>",
            /* 13 */ link(640, " /Dest (chapter-two)" + bad(2, "/XYZ 72 500 null")),
            /* 14 */ link(600, " /Dest \(marks)" + bad(3, "/XYZ 72 300 null")),
            /* 15 */ link(560, " /Dest [ 4 0 R /XYZ 72 650 null ]" + bad(2, "/XYZ 72 650 null")),
            /* 16 */ link(520, " /Dest /section-three" + bad(3, "/FitH 600")),
            /* 17 */ link(480, goTo),
            /* 18 */ link(440, " /A << /S /URI /URI (https://example.com/) >>"),
            /* 19 */ link(100, " /Dest [ 3 0 R /Fit ]" + bad(1, "/Fit")),
        ] + (damaged ? [
            // Its two destinations disagree: the standard /Dest (page 2) wins.
            /* 20 */ link(140, " /Dest [ 4 0 R /XYZ 72 650 null ] /A << /S /GoTo /D [ /#23231 /Fit ] >>"),
        ] : [])
        var file = "%PDF-1.7\n%\u{E2}\u{E3}\u{CF}\u{D3}\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(file.unicodeScalars.count)
            file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let table = file.unicodeScalars.count
        file += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { file += String(format: "%010d 00000 n \n", offset) }
        file += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 12 0 R "
            + "/ID [ <4E6F7465497420746573747320312E30> <4E6F7465497420746573747320312E30> ] >>\n"
            + "startxref\n\(table)\n%%EOF\n"
        return Data(file.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
    }

    private static func stream(_ content: String) -> String {
        "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }
}
