import XCTest
import PDFKit

/// Files saved before the app was renamed have NoteIt's keys (/NoteItOpacity and so on):
/// they read as before, and an edit writes Postilla's in their place.
final class NoteItKeysTests: XCTestCase {

    func testNoteItKeysReadAndAreReplacedOnEdit() throws {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let square = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 200, height: 100),
                                   forType: .square, withProperties: nil)
        square.color = .red
        square.interiorColor = .red
        square.setValue(NSNumber(value: 0.5), forAnnotationKey: PDFAnnotationKey(rawValue: "/NoteItOpacity"))
        square.setValue(NSNumber(value: true), forAnnotationKey: PDFAnnotationKey(rawValue: "/NoteItNoOutline"))
        document.page(at: 0)?.addAnnotation(square)

        let old = try Self.reopen(document)
        let read = try Self.square(in: old)
        XCTAssertEqual(read.opacity, 0.5, accuracy: 0.001)
        XCTAssertFalse(read.hasOutline)

        read.setOpacity(0.3)
        read.setOutline(true, width: 2)
        let edited = try Self.square(in: try Self.reopen(old))
        XCTAssertEqual(edited.opacity, 0.3, accuracy: 0.001)
        XCTAssertTrue(edited.hasOutline)
        XCTAssertNotNil(edited.value(forAnnotationKey: .postillaOpacity))
        XCTAssertNil(edited.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NoteItOpacity")))
        XCTAssertNil(edited.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NoteItNoOutline")))
    }

    private static func reopen(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    private static func square(in document: PDFDocument) throws -> PDFAnnotation {
        try XCTUnwrap(document.page(at: 0)?.annotations.first { $0.subtypeName == "Square" })
    }
}
