import XCTest
import PDFKit

/// Saving without edits keeps a file as it was: what Save, Save As and Save a Copy write
/// (`ReplaceLinks.standardData`) for a document opened as the app opens one.
///
/// Every PDF in `apple/TestData` is checked, so a new test document is checked too:
///
/// - copies saved without edits are the same byte for byte, but for the file's /ID
///   (PDFKit makes a new one on every save), from one opened document or from two (not
///   checked before macOS 27, where PDFKit also writes the time it opens and saves);
/// - a save has the same objects as the file it came from, and so does a save of a save
///   (PDFKit lays a file out anew each time it writes it, so those bytes differ). Before
///   macOS 27, where PDFKit writes a file anew when it saves it, the same for a reader
///   (`PDFComparison.assertSameSave`).
///
/// The copies go to `apple/TestData/Output` (git ignores it), to compare with other tools.
final class SaveIntegrityTests: XCTestCase {

    /// Save a Copy, three times from one opened document, and once from another opening:
    /// the same bytes but the /ID.
    func testCopiesWithoutEditsAreTheSameButTheirID() throws {
        try XCTSkipUnless(PDFComparison.pdfKitKeepsFiles,
                          "PDFKit before macOS 27 writes the time it opens and saves a file into it")
        for name in try Self.documents() {
            let document = try Self.open(name)
            var copies: [Data] = []
            for number in 1...3 {
                let copy = try XCTUnwrap(ReplaceLinks.standardData(of: document), name)
                try Self.write(copy, as: "\(Self.stem(name)) copy \(number).pdf")
                copies.append(copy)
            }
            let elsewhere = try XCTUnwrap(ReplaceLinks.standardData(of: try Self.open(name)), name)
            try Self.write(elsewhere, as: "\(Self.stem(name)) copy from another opening.pdf")
            for (number, copy) in copies.enumerated().dropFirst() {
                PDFComparison.assertSameBytes(copy, copies[0], "\(name): copies 1 and \(number + 1)")
            }
            PDFComparison.assertSameBytes(elsewhere, copies[0], "\(name): copies from two openings")
        }
    }

    /// A save without edits has every object of the file it came from.
    func testSaveWithoutEditsKeepsTheFile() throws {
        for name in try Self.documents() {
            let original = try Data(contentsOf: Self.data.appendingPathComponent(name))
            let saved = try XCTUnwrap(ReplaceLinks.standardData(of: try Self.open(name)), name)
            try Self.write(saved, as: "\(Self.stem(name)) saved.pdf")
            PDFComparison.assertSameSave(saved, original, "\(name): the save and the file")
        }
    }

    /// Opening a save and saving it again, without edits, keeps it too.
    func testSavingASaveKeepsIt() throws {
        for name in try Self.documents() {
            let saved = try XCTUnwrap(ReplaceLinks.standardData(of: try Self.open(name)), name)
            let reopened = try XCTUnwrap(PDFDocument(data: saved), name)
            _ = EditorState(document: reopened)
            let again = try XCTUnwrap(ReplaceLinks.standardData(of: reopened), name)
            try Self.write(again, as: "\(Self.stem(name)) saved twice.pdf")
            PDFComparison.assertSameSave(again, saved, "\(name): the second save and the first")
        }
    }

    // MARK: The comparisons themselves

    /// Leaving out the file's /ID leaves out nothing else.
    func testOnlyTheFileIDIsLeftOut() {
        let data = Data("1 0 obj << /ID [ <AB> <CD> ] >> endobj\ntrailer << /Size 2 /ID [ <0123> <4567> ] >>".utf8)
        let other = Data("1 0 obj << /ID [ <AB> <CD> ] >> endobj\ntrailer << /Size 2 /ID [ <89AB> <CDEF> ] >>".utf8)
        let changed = Data("1 0 obj << /ID [ <AB> <CD> ] >> endobj\ntrailer << /Size 3 /ID [ <89AB> <CDEF> ] >>".utf8)
        XCTAssertEqual(PDFComparison.withoutFileID(data), PDFComparison.withoutFileID(other))
        XCTAssertNotEqual(PDFComparison.withoutFileID(data), PDFComparison.withoutFileID(changed))
    }

    /// Comparing objects finds an edit, and a change of one key in one annotation.
    func testObjectComparisonFindsChanges() throws {
        let links = try Data(contentsOf: Self.data.appendingPathComponent("links.pdf"))
        let damaged = try Data(contentsOf: Self.data.appendingPathComponent("links-damaged.pdf"))
        XCTAssertNotNil(PDFComparison.difference(links, damaged))

        let document = try Self.open("export-marks.pdf")
        let saved = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        document.page(at: 1)?.annotations.first?.contents = "Changed"
        let edited = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        XCTAssertNotNil(PDFComparison.difference(edited, saved))
        XCTAssertNil(PDFComparison.difference(saved, saved))

        // And for a reader: an edit, and a link more (on page 3 of the damaged file).
        XCTAssertNotNil(PDFComparison.readerDifference(edited, saved))
        XCTAssertNotNil(PDFComparison.readerDifference(links, damaged))
        XCTAssertNil(PDFComparison.readerDifference(saved, saved))
    }

    // MARK: Files

    static let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestData")

    /// The PDFs in `apple/TestData`.
    static func documents() throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: data.path).filter { $0.hasSuffix(".pdf") }.sorted()
        XCTAssertFalse(names.isEmpty, "no test documents in \(data.path)")
        return names
    }

    /// A document from `apple/TestData`, opened as the app opens one.
    static func open(_ name: String) throws -> PDFDocument {
        let document = try XCTUnwrap(PDFDocument(url: data.appendingPathComponent(name)), name)
        _ = EditorState(document: document)
        return document
    }

    static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// Writes a save to `apple/TestData/Output`.
    static func write(_ save: Data, as name: String) throws {
        let folder = data.appendingPathComponent("Output")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try save.write(to: folder.appendingPathComponent(name))
    }
}
