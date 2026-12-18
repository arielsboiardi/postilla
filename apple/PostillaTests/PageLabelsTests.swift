import PDFKit
import XCTest
@testable import Postilla

final class PageLabelsTests: XCTestCase {
    /// Six pages numbered i, ii, iii, 1, 2, A-1, which the desktop app's tests read too
    /// (desktop/tests/data/make-fixtures.sh makes it).
    private static let labeled = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("desktop/tests/data/labels.pdf")

    func testLabelsAsTheDocumentNumbersItsPages() throws {
        let document = try XCTUnwrap(PDFDocument(url: Self.labeled))
        XCTAssertEqual((0..<document.pageCount).map(document.pageLabel(at:)), ["i", "ii", "iii", "1", "2", "A-1"])
        XCTAssertEqual(document.pageDescription(at: 1), "Page ii (2 of 6)")
        XCTAssertTrue(document.hasOwnLabel(at: 3))
    }

    func testTypedPagesFindLabelsFirst() throws {
        let document = try XCTUnwrap(PDFDocument(url: Self.labeled))
        XCTAssertEqual(document.pageIndex(typed: "III"), 2)
        XCTAssertEqual(document.pageIndex(typed: " 1 "), 3)
        XCTAssertEqual(document.pageIndex(typed: "a-1"), 5)
        XCTAssertEqual(document.pageIndex(typed: "6"), 5) // no such label: the place
        XCTAssertNil(document.pageIndex(typed: "7"))
        XCTAssertNil(document.pageIndex(typed: "iv"))
    }

    /// Moved, a page would take its new place's number (the labels go by place, not with
    /// the page): numbered by place instead, as PDFKit saves the file, even once the pages
    /// are back in order.
    @MainActor
    func testMovedPagesAreNumberedByPlace() throws {
        let document = try XCTUnwrap(PDFDocument(url: Self.labeled))
        let editor = EditorState(document: document)
        editor.movePages([5], to: 0)
        XCTAssertEqual((0..<document.pageCount).map(document.pageLabel(at:)), ["1", "2", "3", "4", "5", "6"])
        XCTAssertNil(document.pageIndex(typed: "ii"))
        XCTAssertEqual(AnnotationExport.pageHeading(0, in: document), "Page 1")
        editor.movePages([0], to: 6)
        XCTAssertEqual(document.pageLabel(at: 5), "6")

        // So the file saved: its numbering left out.
        let saved = try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
        XCTAssertEqual((0..<saved.pageCount).map(saved.pageLabel(at:)), ["1", "2", "3", "4", "5", "6"])

        // Pages only turned keep their numbers.
        let turned = try XCTUnwrap(PDFDocument(url: Self.labeled))
        EditorState(document: turned).rotatePages([0], by: 90)
        XCTAssertEqual(turned.pageLabel(at: 0), "i")
    }

    func testUnlabeledDocumentsCountFromOne() {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        document.insert(PDFPage(), at: 1)
        XCTAssertEqual(document.pageLabel(at: 1), "2")
        XCTAssertFalse(document.hasOwnLabel(at: 1))
        XCTAssertEqual(document.pageDescription(at: 0), "Page 1 of 2")
    }
}
