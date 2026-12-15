// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(PDFKit)
import Palimpsest
@testable import PalimpsestKit
import PDFKit
import XCTest

/// `FileBridge` as an app uses it: PDFKit opens a fixture, the app changes it and marks
/// what it changed, the bridge saves. Saves go to `Tests/Output`.
final class FileBridgeTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("PalimpsestTests/Fixtures")
    private static let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Tests/Output")

    func testAnnotationAlignmentPreservesUnlistedDistinctTypes() throws {
        let pairs = try XCTUnwrap(FileBridge.alignPreservingUnlisted(
            ["Square", "PostillaOpaque", "Text"], ["Square", "Text"]))
        XCTAssertEqual(pairs.count, 3)
        XCTAssertEqual(pairs[0].file, 0)
        XCTAssertEqual(pairs[0].listed, 0)
        XCTAssertEqual(pairs[1].file, 1)
        XCTAssertNil(pairs[1].listed)
        XCTAssertEqual(pairs[2].file, 2)
        XCTAssertEqual(pairs[2].listed, 1)
    }

    func testAnnotationAlignmentRefusesAmbiguousUnlistedDuplicates() {
        XCTAssertNil(FileBridge.alignPreservingUnlisted(["Square", "Square"], ["Square"]))
        XCTAssertNil(FileBridge.alignPreservingUnlisted(["Square", "Square", "Text"], ["Square", "Text"]))
    }

    func testAnnotationAlignmentPreservesAnUnlistedReplacePartner() throws {
        let pairs = try XCTUnwrap(FileBridge.alignPreservingUnlisted(["StrikeOut", "Caret"], ["Caret"]))
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(pairs[0].file, 0)
        XCTAssertNil(pairs[0].listed)
        XCTAssertEqual(pairs[1].file, 1)
        XCTAssertEqual(pairs[1].listed, 0)
    }

    func testUnlistedPopupsWithParentsOutsidePageArePreserved() throws {
        let source = try Data(contentsOf: Self.fixtures.appendingPathComponent("classic.pdf"))
        let file = try Palimpsest.Document(data: source)
        let page = try file.page(at: 0)
        let parent = file.add(.dictionary([
            "Type": .name("Annot"), "Subtype": .name("Highlight"),
            "Rect": .rect(CGRect(x: 10, y: 10, width: 30, height: 10)),
        ]))
        let popup = try page.addAnnotation([
            "Type": .name("Annot"), "Subtype": .name("Popup"),
            "Rect": .rect(CGRect(x: 500, y: 500, width: 100, height: 80)),
            "Parent": .reference(parent),
        ])
        let original = try file.savedData()
        let pdf = try XCTUnwrap(PDFDocument(data: original))
        let pdfPage = try XCTUnwrap(pdf.page(at: 0))
        for annotation in pdfPage.annotations where annotation.type == "Popup"
            && annotation.bounds == CGRect(x: 500, y: 500, width: 100, height: 80) {
            pdfPage.removeAnnotation(annotation)
        }
        let bridge = try FileBridge(data: original, document: pdf)
        var previous = original
        for index in 0..<2 {
            let note = PDFAnnotation(bounds: CGRect(x: 150 + CGFloat(index) * 40, y: 300, width: 20, height: 20),
                                     forType: .text, withProperties: nil)
            note.contents = "New note"
            pdfPage.addAnnotation(note)
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
            XCTAssertEqual(saved.data.prefix(previous.count), previous)
            let back = try Palimpsest.Document(data: saved.data)
            XCTAssertTrue(try back.page(at: 0).annotationIDs.contains(popup))
            XCTAssertEqual(back.object(popup), file.object(popup))
            XCTAssertEqual(back.object(parent), file.object(parent))
            try bridge.didSave(saved.data, document: pdf)
            previous = saved.data
        }
    }

    /// A fixture opened in PDFKit, with its bridge.
    private final class Opened {
        let original: Data
        let pdf: PDFDocument
        let bridge: FileBridge

        init(_ name: String, options: FileBridge.Options = .init()) throws {
            original = try Data(contentsOf: FileBridgeTests.fixtures.appendingPathComponent(name))
            pdf = try XCTUnwrap(PDFDocument(data: original))
            bridge = try FileBridge(data: original, document: pdf, options: options)
        }

        func annotation(_ type: String, page: Int = 0) throws -> PDFAnnotation {
            try XCTUnwrap(pdf.page(at: page)?.annotations.first { $0.type == type })
        }

        func save(as name: String, file: StaticString = #filePath, line: UInt = #line) throws -> FileBridge.Saved {
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertEqual(saved.problems, [], "\(name): what a save shouldn't do", file: file, line: line)
            try? FileManager.default.createDirectory(at: FileBridgeTests.output, withIntermediateDirectories: true)
            try saved.data.write(to: FileBridgeTests.output.appendingPathComponent("kit " + name))
            try bridge.didSave(saved.data, document: pdf)
            return saved
        }
    }

    /// A text box as Postilla makes one.
    private static func textBox(at point: CGPoint) -> PDFAnnotation {
        let box = PDFAnnotation(bounds: CGRect(origin: point, size: CGSize(width: 80, height: 24)), forType: .freeText, withProperties: nil)
        box.font = NSFont(name: "Helvetica-Bold", size: 14)
        box.fontColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        box.contents = "Okay"
        return box
    }

    /// The /DA of the saved file's first text box on page 1.
    private static func savedDA(_ data: Data) throws -> PDFObject? {
        let back = try Palimpsest.Document(data: data)
        let box = try XCTUnwrap(try back.page(at: 0).annotations.first { $0.subtype == "FreeText" })
        return box.dictionary["DA"].map { back.resolve($0) }
    }

    /// A new text box keeps its font and colour, as a string /DA (which PDFKit 27.2
    /// writes as a name).
    func testANewTextBoxKeepsItsFont() throws {
        let opened = try Opened("classic.pdf")
        try XCTUnwrap(opened.pdf.page(at: 0)).addAnnotation(Self.textBox(at: CGPoint(x: 100, y: 300)))
        let saved = try opened.save(as: "classic text box.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        // As PDFKit holds the colour (0.998 for 1, say).
        let da = try XCTUnwrap(try Self.savedDA(saved.data)?.stringValue.map { String(decoding: $0.bytes, as: UTF8.self) })
        let parts = da.split(separator: " ")
        XCTAssertEqual(parts.prefix(3), ["/Helvetica-Bold", "14", "Tf"], da)
        XCTAssertEqual(parts.last, "rg", da)
        XCTAssertEqual(parts.dropFirst(3).dropLast().compactMap { Double($0) }.map { ($0 * 100).rounded() / 100 }, [0, 0, 1], da)
        let back = try XCTUnwrap(PDFDocument(data: saved.data)?.page(at: 0)?.annotations.first { $0.type == "FreeText" })
        XCTAssertEqual(back.font?.fontName, "Helvetica-Bold")
        XCTAssertEqual(back.font?.pointSize, 14)
    }

    /// A kept text box the file shows otherwise than the screen (its /DA a name) is
    /// written again when its page is saved, rather than the save refused.
    func testAKeptAnnotationTheFileShowsOtherwiseIsWrittenAgain() throws {
        let document = try Palimpsest.Document(data: try Data(contentsOf: Self.fixtures.appendingPathComponent("classic.pdf")))
        try document.page(at: 0).addAnnotation([
            "Subtype": .name("FreeText"), "Rect": .rect(CGRect(x: 100, y: 300, width: 80, height: 24)),
            "Contents": .text("Okay"), "DA": .name("Helvetica-Bold 14 Tf 0 g")])
        let original = try document.savedData()
        let pdf = try XCTUnwrap(PDFDocument(data: original))
        // As after a save in the session that made it: the screen has its font.
        let box = try XCTUnwrap(pdf.page(at: 0)?.annotations.first { $0.type == "FreeText" })
        box.font = NSFont(name: "Helvetica-Bold", size: 14)
        box.fontColor = .black
        let bridge = try FileBridge(data: original, document: pdf)
        let note = PDFAnnotation(bounds: CGRect(x: 300, y: 300, width: 20, height: 20), forType: .text, withProperties: nil)
        note.contents = "New"
        try XCTUnwrap(pdf.page(at: 0)).addAnnotation(note)
        let saved = try XCTUnwrap(bridge.save(pdf))
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        XCTAssertEqual(saved.data.prefix(original.count), original)
        XCTAssertNotNil(try Self.savedDA(saved.data)?.stringValue)
    }

    func testNothingChangedWritesNothing() throws {
        for name in ["classic.pdf", "form.pdf", "links.pdf", "annots-indirect.pdf", "pdfkit-saved.pdf"] {
            let opened = try Opened(name)
            let saved = try opened.save(as: name)
            XCTAssertTrue(saved.incremental, "\(name): \(saved.whyWhole ?? "")")
            XCTAssertEqual(saved.data, opened.original, name)
        }
    }

    func testAMarkedEditIsAdded() throws {
        let opened = try Opened("classic.pdf")
        let note = try opened.annotation("Text")
        note.contents = "Changed"
        note.markEdited()
        let saved = try opened.save(as: "classic edited.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        XCTAssertEqual(saved.data.prefix(opened.original.count), opened.original)
        XCTAssertEqual(opened.bridge.unrecordedChanges, [])
        let back = try Palimpsest.Document(data: saved.data)
        XCTAssertEqual(try back.page(at: 0).annotations.first { $0.subtype == "Text" }?.contents, "Changed")
    }

    /// An edit undone (its stamp applied again) writes nothing.
    func testAnEditUndoneWritesNothing() throws {
        let opened = try Opened("classic.pdf")
        let note = try opened.annotation("Text")
        let before = EditStamp(note), contents = note.contents
        note.contents = "Changed"
        note.modificationDate = Date()
        note.markEdited()
        note.contents = contents
        before.apply(to: note)
        XCTAssertEqual(try opened.save(as: "classic undone.pdf").data, opened.original)
    }

    /// A change the app didn't mark is saved all the same, and reported.
    func testAnUnmarkedChangeIsSavedAndReported() throws {
        let opened = try Opened("classic.pdf")
        try opened.annotation("Text").contents = "Changed behind the app's back"
        let saved = try opened.save(as: "classic unmarked.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        XCTAssertNotEqual(saved.data, opened.original)
        XCTAssertEqual(opened.bridge.unrecordedChanges.count, 1)
        XCTAssertTrue(opened.bridge.unrecordedChanges.first?.hasPrefix("Text") == true)
    }

    /// Changes the app says aren't edits aren't saved.
    func testIgnoredChangesAreNotSaved() throws {
        let opened = try Opened("classic.pdf", options: .init(ignoredChanges: { $0.type == "Text" ? ["/Contents"] : [] }))
        try opened.annotation("Text").contents = "Not an edit"
        XCTAssertEqual(try opened.save(as: "classic ignored.pdf").data, opened.original)
    }

    /// Every point of an ink stroke counts.
    func testInkStrokesAreFingerprinted() {
        let ink = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 100, height: 100), forType: .ink, withProperties: nil)
        func stroke(_ y: CGFloat) -> KitBezierPath {
            let path = KitBezierPath()
            path.move(to: CGPoint(x: 10, y: y))
            #if canImport(AppKit)
            path.line(to: CGPoint(x: 90, y: y + 20))
            #else
            path.addLine(to: CGPoint(x: 90, y: y + 20))
            #endif
            return path
        }
        ink.add(stroke(5))
        let before = FileBridge.fingerprint(ink)
        for old in ink.paths ?? [] { ink.remove(old) }
        ink.add(stroke(6))
        XCTAssertEqual(FileBridge.differences(before, FileBridge.fingerprint(ink)), ["/InkList"])
    }

    /// A change the update can't carry (a field moved: only its value and state are taken)
    /// is caught by reading the file back, and PDFKit's copy is returned, saying why.
    func testWhatTheUpdateDropsIsCaughtByReadingBack() throws {
        let opened = try Opened("form.pdf")
        let field = try XCTUnwrap(opened.pdf.page(at: 0)?.annotations.first { $0.fieldName == "title" })
        field.bounds = field.bounds.offsetBy(dx: 40, dy: 0)
        field.markEdited()
        let saved = try XCTUnwrap(opened.bridge.save(opened.pdf))
        XCTAssertFalse(saved.incremental)
        XCTAssertTrue(saved.whyWhole?.contains("/Rect") == true, saved.whyWhole ?? "")
    }

    /// A file that needs repair to be read takes no update.
    func testDamagedFilesHaveNoBridge() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("classic.pdf"))
        var damaged = data
        let header = try XCTUnwrap(damaged.firstIndex(of: 0x0A))
        damaged.insert(contentsOf: Data("   ".utf8), at: header + 1)
        let pdf = try XCTUnwrap(PDFDocument(data: damaged))
        XCTAssertThrowsError(try FileBridge(data: damaged, document: pdf)) { error in
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "the file is damaged")
        }
    }

    func testEncryptedFilesHaveNoBridge() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("encrypted.pdf"))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertThrowsError(try FileBridge(data: data, document: pdf))
    }
}
#endif
