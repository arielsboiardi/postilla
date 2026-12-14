import Palimpsest
import PalimpsestKit
import PDFKit
import XCTest

/// The saves made while a document is open are merged into one update when it closes
/// (`OpenDocument.mergeSessionSaves`).
final class SessionMergeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SessionMergeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A copy of a file from `apple/TestData`, opened as the app opens one.
    private func open(_ name: String) throws -> (OpenDocument, URL, Data) {
        let url = folder.appendingPathComponent(name)
        let original = try Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent(name))
        try original.write(to: url)
        return (try OpenDocument(url: url, scopedAccess: false), url, original)
    }

    private func updates(_ data: Data) -> Int { data.ranges(of: Data("%%EOF".utf8)).count }

    func testClosingMergesTheSessionsSaves() throws {
        let (document, url, original) = try open("readme-example.pdf")
        let page = try XCTUnwrap(document.editor.document.page(at: 0))
        document.editor.addArea(CGRect(x: 100, y: 100, width: 120, height: 60), on: page)
        document.save()
        let area = try XCTUnwrap(page.annotations.last)
        document.editor.edit(area, actionName: "Move") { $0.bounds = $0.bounds.offsetBy(dx: 40, dy: 0) }
        document.save()
        document.editor.addNote(at: CGPoint(x: 300, y: 300), on: page)
        document.save()
        let saved = try Data(contentsOf: url)
        XCTAssertEqual(updates(saved), updates(original) + 3)

        document.close()
        let merged = try Data(contentsOf: url)
        XCTAssertEqual(updates(merged), updates(original) + 1, "one update for the session")
        XCTAssertLessThan(merged.count, saved.count)
        XCTAssertEqual(merged.prefix(original.count), original, "the file as opened is kept")
        XCTAssertEqual(SaveAudit.problems(saved: merged, previous: original).map(\.description), [])
        try SaveIntegrityTests.write(merged, as: "readme-example session merged.pdf")

        // It reads as the last save did.
        let before = try XCTUnwrap(PDFDocument(data: saved)), after = try XCTUnwrap(PDFDocument(data: merged))
        let shown = { (pdf: PDFDocument) in pdf.page(at: 0)!.annotations.map { "\($0.type ?? "") \($0.bounds)" } }
        XCTAssertEqual(shown(after), shown(before))
    }

    /// When another app changed the file, closing leaves it as that app wrote it.
    func testClosingLeavesAFileAnotherAppChanged() throws {
        let (document, url, _) = try open("readme-example.pdf")
        let page = try XCTUnwrap(document.editor.document.page(at: 0))
        document.editor.addArea(CGRect(x: 100, y: 100, width: 120, height: 60), on: page)
        document.save()
        document.editor.addNote(at: CGPoint(x: 300, y: 300), on: page)
        document.save()
        var theirs = try Data(contentsOf: url)
        theirs.append(Data("\n% another app\n".utf8))
        try theirs.write(to: url)
        document.close()
        XCTAssertEqual(try Data(contentsOf: url), theirs)
    }

    /// One save has nothing to merge: the file is left as saved.
    func testASingleSaveIsLeftAsSaved() throws {
        let (document, url, _) = try open("readme-example.pdf")
        let page = try XCTUnwrap(document.editor.document.page(at: 0))
        document.editor.addArea(CGRect(x: 100, y: 100, width: 120, height: 60), on: page)
        document.save()
        let saved = try Data(contentsOf: url)
        document.close()
        XCTAssertEqual(try Data(contentsOf: url), saved)
    }
}
