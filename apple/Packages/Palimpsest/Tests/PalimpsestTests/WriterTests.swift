// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
#if canImport(PDFKit)
import PDFKit
#endif
@testable import Palimpsest

final class WriterTests: XCTestCase {
    /// On every fixture: add a note, change an existing annotation, delete another.
    func testAddChangeDeleteOnEveryFixture() throws {
        for name in Fixtures.writable {
            let original = try Fixtures.data(name)
            let document = try Document(data: original)
            let kind = document.file!.lastSectionKind
            let page = try document.page(at: 0)
            let existing = try page.annotations.filter { $0.subtype != "Widget" && $0.subtype != "Popup" }

            let added = try page.addAnnotation(Annotation.text(rect: CGRect(x: 500, y: 700, width: 24, height: 24),
                                                               contents: "Added by Palimpsest", author: "NoteIt tests"))
            if var first = existing.first {
                first.contents = "Changed by Palimpsest"
                try page.setAnnotation(first)
            }
            if existing.count > 1 {
                try page.removeAnnotation(existing.last!.id!)
            }
            document.setModificationDate(Date())
            let saved = try document.savedData()
            try checkSaved(saved, original: original, name: "write " + name)

            let reread = try PDFFile(data: saved)
            XCTAssertEqual(reread.lastSectionKind == .stream, kind == .stream, "\(name): section kind")
            let back = try Document(file: reread).page(at: 0)
            XCTAssertEqual(try back.annotation(added).contents, "Added by Palimpsest", name)
            if let first = existing.first {
                XCTAssertEqual(try back.annotation(first.id!).contents, "Changed by Palimpsest", name)
            }
            if existing.count > 1 {
                XCTAssertFalse(try back.annotationIDs.contains(existing.last!.id!), name)
                XCTAssertTrue(reread.object(existing.last!.id!).isNull, name)
            }
            #if canImport(PDFKit)
            let kit = PDFDocument(data: saved)?.page(at: 0)?.annotations ?? []
            XCTAssertTrue(kit.contains { $0.contents == "Added by Palimpsest" }, "\(name): PDFKit doesn't see the new note")
            #endif
        }
    }

    func testFreedObjectsAreFreeWithNextGeneration() throws {
        let original = try Fixtures.data("classic.pdf")
        let document = try Document(data: original)
        try document.page(at: 1).removeAnnotation(ObjectID(10))
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "freed.pdf")
        let tail = String(decoding: saved.suffix(from: original.count), as: UTF8.self)
        XCTAssertTrue(tail.contains("0000000000 00001 f\r\n"), tail)
        XCTAssertTrue(tail.contains("/Prev "), tail)
    }

    func testNothingChangedWritesNothing() throws {
        let original = try Fixtures.data("form.pdf")
        XCTAssertEqual(try Document(data: original).savedData(), original)
    }

    /// A file that needed repair gets no update (other readers may read it otherwise than
    /// the scan did); it can be written whole.
    func testDamagedFilesAreOnlyWrittenWhole() throws {
        for name in Fixtures.damaged {
            let original = try Fixtures.data(name)
            let document = try Document(data: original)
            try document.page(at: 0).addAnnotation(Annotation.text(rect: CGRect(x: 10, y: 10, width: 20, height: 20), contents: "after repair"))
            XCTAssertThrowsError(try document.savedData(), name) { error in
                guard case PalimpsestError.damaged = error else { return XCTFail("\(name): \(error)") }
            }
            let whole = try document.rewrittenData()
            let back = try Document(data: whole)
            XCTAssertFalse(back.file!.wasRepaired, name)
            XCTAssertEqual(try back.page(at: 0).annotations.compactMap(\.contents), ["A note", "after repair"], name)
        }
    }

    func testRepeatedSaves() throws {
        let original = try Fixtures.data("xref-stream.pdf")
        var data = original
        var previous: ObjectID?
        for round in 1...10 {
            let document = try Document(data: data)
            let page = try document.page(at: 0)
            if let previous { try page.removeAnnotation(previous) }
            previous = try page.addAnnotation(Annotation.text(rect: CGRect(x: 10 * round, y: 10, width: 20, height: 20),
                                                              contents: "round \(round)"))
            let saved = try document.savedData()
            XCTAssertEqual(saved.prefix(data.count), data)
            data = saved
        }
        try checkSaved(data, original: original, name: "ten saves.pdf")
        // Eleven sections: back through /Prev.
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "startxref").count - 1, 11)
        let page = try Document(data: data).page(at: 0)
        XCTAssertEqual(try page.annotations.compactMap(\.contents).filter { $0.hasPrefix("round") }, ["round 10"])
    }

    func testIdentifierKeepsItsFirstString() throws {
        let document = try Fixtures.document("classic.pdf")
        document.setModificationDate(Date())
        let saved = try document.savedData()
        let id = try PDFFile(data: saved).trailer["ID"]?.arrayValue
        XCTAssertEqual(id?.first?.stringValue?.bytes, Array(repeating: [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF], count: 2).flatMap { $0 })
        XCTAssertNotEqual(id?.first, id?.last)
    }

    func testModificationDate() throws {
        let document = try Fixtures.document("classic.pdf")
        let date = Date(timeIntervalSince1970: 1_796_126_400)
        document.setModificationDate(date)
        let saved = try document.savedData()
        let reread = try Document(data: saved)
        let info = reread.resolve(reread.trailer["Info"]!).dictionaryValue
        XCTAssertEqual(info?["ModDate"]?.textValue, PDFString(date: date).text)
        XCTAssertEqual(info?["Author"]?.textValue, "NoteIt tests")
    }

    func testFuzzedFilesNeverCrash() throws {
        var generator = SystemRandomNumberGenerator()
        for name in ["classic.pdf", "xref-stream.pdf", "form.pdf", "hybrid.pdf"] {
            let original = [UInt8](try Fixtures.data(name))
            for _ in 0..<60 {
                var bytes = original
                for _ in 0..<Int.random(in: 1...8, using: &generator) {
                    bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
                }
                if Bool.random(using: &generator) { bytes = Array(bytes.prefix(Int.random(in: 0..<bytes.count, using: &generator))) }
                let start = Date()
                if let document = try? Document(data: Data(bytes)) {
                    _ = try? document.pages.map { try $0.annotations }
                    _ = document.acroForm?.fields
                    if let page = try? document.page(at: 0) {
                        _ = try? page.addAnnotation(Annotation.text(rect: .zero, contents: "fuzz"))
                        _ = try? document.savedData()
                    }
                }
                XCTAssertLessThan(Date().timeIntervalSince(start), 5, "\(name): too slow on damaged input")
            }
        }
    }
}
