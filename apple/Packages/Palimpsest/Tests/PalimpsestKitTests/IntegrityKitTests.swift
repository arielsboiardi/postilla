// SPDX-License-Identifier: GPL-3.0-or-later

import PDFKit
import XCTest
@testable import Palimpsest
@testable import PalimpsestKit

/// What saves through PDFKit and stand-ins once got wrong.
final class IntegrityKitTests: XCTestCase {
    private func build(_ objects: [(Int, String)]) -> Data {
        var out = "%PDF-1.7\n", at: [Int] = []
        for (number, body) in objects {
            at.append(out.utf8.count)
            out += "\(number) 0 obj\n\(body)\nendobj\n"
        }
        let table = out.utf8.count
        out += "xref\n0 1\n0000000000 65535 f\r\n"
        for (object, offset) in zip(objects, at) { out += "\(object.0) 1\n" + String(format: "%010ld 00000 n\r\n", offset) }
        out += "trailer\n<</Size \(objects.map(\.0).max()! + 1)/Root 1 0 R>>\nstartxref\n\(table)\n%%EOF\n"
        return Data(out.utf8)
    }

    private func onePage(_ keys: String, _ more: [(Int, String)]) -> Data {
        build([(1, "<</Type/Catalog/Pages 2 0 R>>"), (2, "<</Type/Pages/Kids[3 0 R]/Count 1>>"),
               (3, "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]\(keys)>>")] + more)
    }

    /// Rich text is the text it was made for: it goes when the text changes, and only then.
    func testRichTextGoesWhenTheTextChanges() throws {
        let data = onePage("/Annots[4 0 R]", [(4, "<</Type/Annot/Subtype/FreeText/Rect[10 10 110 60]/Contents(old)/DA(/Helv 12 Tf 0 g)/RC(<body><p>old</p></body>)/F 4>>")])
        for edit in [{ $0.contents = "edited" }, { $0.bounds = $0.bounds.offsetBy(dx: 20, dy: 0) }] as [(PDFAnnotation) -> Void] {
            let pdf = try XCTUnwrap(PDFDocument(data: data))
            let bridge = try FileBridge(data: data, document: pdf)
            let annotation = try XCTUnwrap(pdf.page(at: 0)?.annotations.first)
            edit(annotation)
            annotation.markEdited()
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertTrue(saved.incremental)
            let d = try XCTUnwrap(Document(data: saved.data).object(ObjectID(4)).dictionaryValue)
            XCTAssertEqual(d["RC"] == nil, d["Contents"]?.textValue == "edited")
        }
    }

    /// A page taken out of a file keeps a font with a number written wrong.
    func testExtractedPagesKeepMalformedObjects() throws {
        let data = onePage("/Resources<</Font<</F1 4 0 R>>>>/Contents 5 0 R", [
            (4, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica/XHeight 1.2.3>>"), (5, "<</Length 36>>\nstream\nBT /F1 40 Tf 50 100 Td (Hello) Tj ET\nendstream")])
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        // As Postilla does it (`pdfData(ofPages:of:)`).
        let page = Document()
        _ = try page.importPages([0], of: FileBridge(data: data, document: pdf).currentDocument(of: pdf), at: 0)
        XCTAssertEqual(PDFDocument(data: try page.rewrittenData())?.page(at: 0)?.string, "Hello")
    }

    /// A callout line goes with its box, which PDFKit moves alone; a reply stays when its
    /// note goes, and refers to nothing.
    func testCalloutsAndReplies() throws {
        let data = onePage("/Annots[4 0 R 5 0 R 6 0 R]", [
            (4, "<</Type/Annot/Subtype/FreeText/IT/FreeTextCallout/Rect[100 100 200 160]/CL[100 100 130 130]/RD[30 0 0 30]/Contents(c)/DA(/Helv 12 Tf 0 g)/F 4>>"),
            (5, "<</Type/Annot/Subtype/Text/Rect[10 10 34 34]/Contents(note)/NM(n)/F 4>>"),
            (6, "<</Type/Annot/Subtype/Text/Rect[10 10 34 34]/Contents(reply)/NM(r)/IRT 5 0 R/RT/R/F 4>>")])
        let pdf = try XCTUnwrap(PDFDocument(data: data)), page = try XCTUnwrap(pdf.page(at: 0))
        let bridge = try FileBridge(data: data, document: pdf)
        let box = try XCTUnwrap(page.annotations.first { $0.type == "FreeText" })
        box.bounds = box.bounds.offsetBy(dx: 50, dy: -10)
        box.markEdited()
        page.removeAnnotation(try XCTUnwrap(page.annotations.first { $0.contents == "note" }))
        let saved = try XCTUnwrap(bridge.save(pdf))
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        let document = try Document(data: saved.data)
        XCTAssertEqual(document.object(ObjectID(4)).dictionaryValue?["CL"], .numbers([150, 90, 180, 120]))
        let reply = try XCTUnwrap(document.object(ObjectID(6)).dictionaryValue)
        XCTAssertEqual(reply["Contents"]?.textValue, "reply")
        XCTAssertNil(reply["IRT"])
        XCTAssertNil(reply["RT"])
        // Saved again from the same session: nothing more to write.
        try bridge.didSave(saved.data, document: pdf)
        XCTAssertEqual(bridge.save(pdf)?.data, saved.data)
    }

    /// PDFKit empties a note whose popup is taken off it: a stand-in's text stays, and no
    /// popup comes back.
    func testStandInNotesKeepTheirText() throws {
        let note = "<</Type/Annot/Subtype/Text/Rect[10 10 34 34]/Contents(A note)/F 4"
        for data in [onePage("/Annots[4 0 R]", [(4, note + ">>")]),
                     onePage("/Annots[4 0 R 5 0 R]", [(4, note + "/Popup 5 0 R>>"), (5, "<</Type/Annot/Subtype/Popup/Rect[50 50 90 90]/Parent 4 0 R>>")])] {
            let file = try EditableFile(data: data, ownedTypes: ["Text"])
            let standIn = try XCTUnwrap(file.standIn(for: ObjectID(4)))
            XCTAssertEqual(standIn.contents, "A note")
            XCTAssertEqual(file.pdf.page(at: 0)?.annotations.count, 1)
            // Shown again after a change, and after one undone.
            let change = try file.edit { $0.set(ObjectID(4), to: .dictionary(["Type": .name("Annot"), "Subtype": .name("Text"), "Contents": .text("Other"),
                                                                              "Rect": .rect(CGRect(x: 20, y: 20, width: 24, height: 24))])) }
            XCTAssertEqual(standIn.contents, "Other")
            file.undo(change)
            XCTAssertEqual(standIn.contents, "A note")
            XCTAssertEqual(file.pdf.page(at: 0)?.annotations.count, 1)
        }
    }

    /// Values given by reference are shown as any other.
    func testStandInsFollowReferences() throws {
        let form = "<</Type/XObject/Subtype/Form/BBox[0 0 40 40]/Length 25>>\nstream\n1 0 0 rg 5 5 30 30 re f  \nendstream"
        let data = onePage("/Annots[4 0 R]", [(4, "<</Type/Annot/Subtype/Square/Rect 7 0 R/C 8 0 R/AP 9 0 R/F 4>>"), (5, form),
                                               (7, "[10 10 50 50]"), (8, "[1 0 0]"), (9, "<</N 5 0 R>>")])
        let standIn = try XCTUnwrap(EditableFile(data: data).standIn(for: ObjectID(4)))
        XCTAssertEqual(standIn.bounds, CGRect(x: 10, y: 10, width: 40, height: 40))
        XCTAssertEqual(standIn.color.cgColor.alpha, 1)
        XCTAssertEqual(standIn.formNumber, 5)
    }
}
