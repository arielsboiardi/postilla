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

        func save(as name: String) throws -> FileBridge.Saved {
            let saved = try XCTUnwrap(bridge.save(pdf))
            try? FileManager.default.createDirectory(at: FileBridgeTests.output, withIntermediateDirectories: true)
            try saved.data.write(to: FileBridgeTests.output.appendingPathComponent("kit " + name))
            try bridge.didSave(saved.data, document: pdf)
            return saved
        }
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
