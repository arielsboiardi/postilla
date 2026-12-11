// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import Palimpsest

final class ReaderTests: XCTestCase {
    func testEveryFixtureReads() throws {
        let expected: [String: (pages: Int, kind: SectionKind)] = [
            "classic.pdf": (2, .table), "classic-subsections.pdf": (1, .table), "xref-stream.pdf": (2, .stream),
            "xref-stream-predictor.pdf": (1, .stream), "hybrid.pdf": (1, .hybrid), "updated-classic.pdf": (2, .table),
            "updated-stream.pdf": (1, .stream), "inherited.pdf": (4, .table), "annots-indirect.pdf": (1, .table),
            "form.pdf": (1, .table), "signed.pdf": (1, .table), "links.pdf": (3, .table),
        ]
        for (name, want) in expected {
            let file = try PDFFile(data: Fixtures.data(name))
            XCTAssertFalse(file.wasRepaired, "\(name): \(file.warnings)")
            XCTAssertEqual(file.lastSectionKind, want.kind, name)
            XCTAssertEqual(try Document(file: file).pageCount, want.pages, name)
            // Every object listed reads.
            for number in file.objectNumbers {
                XCTAssertFalse(file.object(number: number).isNull, "\(name): object \(number)")
            }
        }
        for name in ["coregraphics.pdf", "pdfkit-saved.pdf"] {
            let document = try Fixtures.document(name)
            XCTAssertFalse(document.file!.wasRepaired, name)
            XCTAssertEqual(try document.pageCount, 2, name)
        }
    }

    func testObjectStreams() throws {
        let document = try Fixtures.document("xref-stream-predictor.pdf")
        let note = try document.page(at: 0).annotations.first
        XCTAssertEqual(note?.contents, "In an object stream")
        XCTAssertEqual(note?.name, "note-os")
        let hybrid = try Fixtures.document("hybrid.pdf")
        XCTAssertEqual(try hybrid.page(at: 0).annotations.first?.contents, "Hybrid note")
        let mutool = try Fixtures.document("xref-stream.pdf")
        XCTAssertEqual(try mutool.page(at: 0).annotations.first?.contents, "A note")
    }

    func testEarlierUpdates() throws {
        let classic = try Fixtures.document("updated-classic.pdf")
        let first = try classic.page(at: 0)
        XCTAssertEqual(try first.annotations.map(\.name), ["note-1", nil, "square-added"])
        XCTAssertEqual(try first.annotations.first?.contents, "A note, changed")
        XCTAssertEqual(try classic.page(at: 1).annotationIDs, [])
        XCTAssertTrue(classic.object(ObjectID(10)).isNull, "freed in the last update")

        let stream = try Fixtures.document("updated-stream.pdf")
        XCTAssertEqual(try stream.page(at: 0).annotations.map(\.contents), ["Updated outside the object stream", nil])
    }

    func testGenerations() throws {
        let document = try Fixtures.document("classic-subsections.pdf")
        XCTAssertEqual(try document.pageIDs, [ObjectID(10, 1)])
        XCTAssertEqual(try document.page(at: 0).mediaBox, CGRect(x: 0, y: 0, width: 595, height: 842))
    }

    func testInheritance() throws {
        let document = try Fixtures.document("inherited.pdf")
        let pages = try document.pages
        XCTAssertEqual(try pages.map { try $0.rotation }, [90, 0, 90, 0])
        XCTAssertEqual(try pages[0].cropBox, CGRect(x: 36, y: 36, width: 540, height: 720))
        XCTAssertEqual(try pages[2].cropBox, CGRect(x: 0, y: 0, width: 612, height: 792))
        XCTAssertEqual(try pages[3].mediaBox, CGRect(x: 0, y: 0, width: 400, height: 400))
        XCTAssertNotNil(try pages[1].inherited("Resources"))
    }

    func testDamagedFilesAreRepaired() throws {
        for name in Fixtures.damaged {
            let file = try PDFFile(data: Fixtures.data(name))
            XCTAssertTrue(file.wasRepaired, name)
            let document = Document(file: file)
            XCTAssertEqual(try document.pageCount, 2, name)
            XCTAssertEqual(try document.page(at: 0).annotations.first?.contents, "A note", name)
        }
    }

    func testEncrypted() throws {
        let document = try Fixtures.document("encrypted.pdf")
        XCTAssertTrue(document.isEncrypted)
        XCTAssertEqual(try document.pageCount, 2)
        try document.page(at: 0).addAnnotation(Annotation.text(rect: CGRect(x: 0, y: 0, width: 10, height: 10), contents: "x"))
        XCTAssertThrowsError(try document.savedData()) { XCTAssertEqual($0 as? PalimpsestError, .encrypted) }
        XCTAssertThrowsError(try document.rewrittenData()) { XCTAssertEqual($0 as? PalimpsestError, .encrypted) }
    }

    func testGarbageIsRefusedWithoutCrashing() {
        XCTAssertThrowsError(try PDFFile(data: Data("not a pdf".utf8)))
        XCTAssertThrowsError(try PDFFile(data: Data()))
    }
}
