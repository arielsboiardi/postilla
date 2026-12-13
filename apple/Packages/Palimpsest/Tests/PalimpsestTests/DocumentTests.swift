// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
#if canImport(PDFKit)
import PDFKit
#endif
@testable import Palimpsest

final class AnnotationTests: XCTestCase {
    /// DESIGN.md's first example: a sticky note with a drawn appearance and a popup.
    func testStickyNoteWithAppearance() throws {
        let original = try Fixtures.data("classic.pdf")
        let document = try Document(data: original)
        let page = try document.page(at: 0)
        var note = Annotation.text(rect: CGRect(x: 72, y: 700, width: 24, height: 24), contents: "Check this figure",
                                   color: [1, 0.85, 0.2], author: "NoteIt tests", icon: "Comment")
        note.setAppearance(normal: try Appearance.importing(of: try Fixtures.data("appearance-drawing.pdf"), into: document))
        let noteID = try page.addAnnotation(note)
        let popupID = try page.addAnnotation(Annotation.popup(parent: noteID, rect: CGRect(x: 100, y: 620, width: 200, height: 100)))
        var withPopup = try page.annotation(noteID)
        withPopup.popup = popupID
        try page.setAnnotation(withPopup)
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "sticky note.pdf")

        let back = try Document(data: saved)
        let annotation = try back.page(at: 0).annotation(noteID)
        XCTAssertEqual(annotation.popup, popupID)
        let form = back.object(annotation.normalAppearance!).streamValue
        XCTAssertEqual(form?.dictionary.name("Subtype"), "Form")
        XCTAssertEqual(form?.dictionary["BBox"]?.rectValue, CGRect(x: 0, y: 0, width: 24, height: 24))
        XCTAssertNotNil(back.resolve(form!.dictionary["Resources"]!).dictionaryValue?["ExtGState"], "the drawing's transparency came along")
        XCTAssertFalse(try form!.decodedData().isEmpty)
        #if canImport(PDFKit)
        let kit = PDFDocument(data: saved)!.page(at: 0)!.annotations.first { $0.contents == "Check this figure" }
        XCTAssertNotNil(kit)
        XCTAssertEqual(kit?.popup?.bounds, CGRect(x: 100, y: 620, width: 200, height: 100))
        #endif
    }

    /// DESIGN.md's third example: delete an annotation with its popup.
    func testDeleteWithPopup() throws {
        let original = try Fixtures.data("annots-indirect.pdf")
        let document = try Document(data: original)
        let page = try document.page(at: 0)
        try page.removeAnnotation(ObjectID(7), options: [.withPopup])
        XCTAssertEqual(try page.annotationIDs.map(\.number), [9, 10, 11])
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "deleted with popup.pdf")
        let reread = try PDFFile(data: saved)
        XCTAssertTrue(reread.object(number: 7).isNull)
        XCTAssertTrue(reread.object(number: 8).isNull)
        // /Annots was an indirect array: it is changed where it is.
        XCTAssertEqual(reread.object(number: 6).arrayValue?.count, 3)
    }

    func testDeleteWithReplies() throws {
        let document = try Fixtures.document("annots-indirect.pdf")
        let page = try document.page(at: 0)
        XCTAssertEqual(try page.replies(to: ObjectID(7)).map(\.name), ["a"])
        try page.removeAnnotation(ObjectID(7), options: [.withPopup, .withReplies])
        XCTAssertEqual(try page.annotationIDs.map(\.number), [10, 11])
    }

    /// The Replace pair Postilla needs: a strikeout grouped with its caret by /IRT.
    func testReplacePair() throws {
        let original = try Fixtures.data("classic.pdf")
        let document = try Document(data: original)
        let page = try document.page(at: 1)
        var caret = Annotation.caret(rect: CGRect(x: 160, y: 695, width: 10, height: 10), color: [0, 0, 1])
        caret.intent = "Replace"
        caret.contents = "new text"
        let caretID = try page.addAnnotation(caret)
        var strike = Annotation.markup("StrikeOut", quads: [CGPoint(x: 70, y: 725), CGPoint(x: 160, y: 725),
                                                            CGPoint(x: 70, y: 695), CGPoint(x: 160, y: 695)], color: [0, 0, 1])
        strike.replyTo = caretID
        strike.replyType = "Group"
        strike.intent = "StrikeOutTextEdit"
        try page.addAnnotation(strike)
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "replace pair.pdf")
        let strikeBack = try Document(data: saved).page(at: 1).annotations.first { $0.subtype == "StrikeOut" }
        XCTAssertEqual(strikeBack?.replyTo, caretID)
        XCTAssertEqual(strikeBack?.replyType, "Group")
        XCTAssertEqual(strikeBack?.quadPoints?.count, 4)
    }

    func testEveryBuilder() throws {
        let original = try Fixtures.data("coregraphics.pdf")
        let document = try Document(data: original)
        let page = try document.page(at: 0)
        let quads = [CGPoint(x: 72, y: 700), CGPoint(x: 200, y: 700), CGPoint(x: 72, y: 680), CGPoint(x: 200, y: 680)]
        let annotations: [Annotation] = [
            .text(rect: CGRect(x: 20, y: 20, width: 20, height: 20), contents: "text"),
            .freeText(rect: CGRect(x: 72, y: 500, width: 200, height: 40), contents: "a text box", defaultAppearance: "/Helv 12 Tf 0 g"),
            .markup("Highlight", quads: quads, color: [1, 1, 0]),
            .markup("Underline", quads: quads, color: [0, 0, 1]),
            .markup("Squiggly", quads: quads, color: [1, 0, 0]),
            .caret(rect: CGRect(x: 200, y: 690, width: 8, height: 10), color: [0, 0, 1]),
            .ink(strokes: [[CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 140)], [CGPoint(x: 160, y: 100), CGPoint(x: 170, y: 90)]],
                 color: [1, 0, 0], width: 2),
            .shape(rect: CGRect(x: 300, y: 300, width: 50, height: 50), color: [0, 1, 0]),
            .shape("Circle", rect: CGRect(x: 360, y: 300, width: 50, height: 50), color: [0, 1, 0], interior: [1, 1, 1]),
            .stamp(rect: CGRect(x: 400, y: 600, width: 120, height: 40), name: "Approved"),
            .link(rect: CGRect(x: 72, y: 72, width: 100, height: 20), toPage: try document.page(at: 1).id),
        ]
        for a in annotations { try page.addAnnotation(a) }
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "every builder.pdf")
        #if canImport(PDFKit)
        let types = PDFDocument(data: saved)!.page(at: 0)!.annotations.compactMap(\.type)
        for subtype in ["Text", "FreeText", "Highlight", "Underline", "Squiggly", "Caret", "Ink", "Square", "Circle", "Stamp", "Link"] {
            XCTAssertTrue(types.contains(subtype), "PDFKit doesn't see the \(subtype)")
        }
        #endif
        let ink = try Document(data: saved).page(at: 0).annotations.first { $0.subtype == "Ink" }
        XCTAssertEqual(ink?.inkList?.map(\.count), [2, 2])
        XCTAssertEqual(ink?.borderWidth, 2)
    }

    func testWidgetsCantBeRemoved() throws {
        let document = try Fixtures.document("form.pdf")
        XCTAssertThrowsError(try document.page(at: 0).removeAnnotation(ObjectID(10)))
    }
}

final class FormTests: XCTestCase {
    func testFields() throws {
        let document = try Fixtures.document("form.pdf")
        let fields = try XCTUnwrap(document.acroForm).fields
        XCTAssertEqual(fields.map(\.fullName), ["title", "agree", "applicant.name", "applicant.email", "choice", "country"])
        XCTAssertEqual(fields.map(\.kind), [.text, .checkbox, .text, .text, .radio, .choice])
        let radio = fields[4]
        XCTAssertEqual(radio.widgetIDs.map(\.number), [21, 22, 23])
        XCTAssertEqual(document.exportStates(of: radio), ["A", "B", "C"])
        XCTAssertEqual(document.value(of: radio), .name("B"))
        XCTAssertEqual(document.value(of: fields[0])?.textValue, "Dr")
    }

    /// DESIGN.md's second example, and every kind of field.
    func testSetValues() throws {
        let original = try Fixtures.data("form.pdf")
        let document = try Document(data: original)
        let form = try XCTUnwrap(document.acroForm)

        try document.setValue(.on, of: try XCTUnwrap(form.field(named: "agree")))
        try document.setValue(.state("C"), of: try XCTUnwrap(form.field(named: "choice")))
        try document.setValue(.choice(["fr"]), of: try XCTUnwrap(form.field(named: "country")))
        let name = try XCTUnwrap(form.field(named: "applicant.name"))
        let needAppearance = try document.setValue(.text("Jane Doe"), of: name)
        XCTAssertEqual(needAppearance, name.widgetIDs)
        for widget in needAppearance {
            let drawn = Appearance.form(bbox: CGRect(x: 0, y: 0, width: 200, height: 20),
                                        content: Data("/Tx BMC BT /Helv 12 Tf 0 g 2 5 Td (Jane Doe) Tj ET EMC".utf8),
                                        resources: ["Font": .dictionary(["Helv": .reference(ObjectID(6))])], in: document)
            try document.setAppearance(drawn, ofWidget: widget)
        }
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "form filled.pdf")

        let back = try Document(data: saved)
        let backForm = try XCTUnwrap(back.acroForm)
        let agree = back.object(ObjectID(11)).dictionaryValue!
        XCTAssertEqual(agree["V"], .name("Yes"))
        XCTAssertEqual(agree["AS"], .name("Yes"))
        XCTAssertEqual(back.resolve(agree["AP"]!).dictionaryValue?["N"]?.dictionaryValue?.keys, ["Yes", "Off"],
                       "the appearance dictionary is untouched")
        XCTAssertEqual(back.value(of: backForm.field(named: "choice")!), .name("C"))
        XCTAssertEqual([21, 22, 23].map { back.object(ObjectID($0)).dictionaryValue?["AS"] }, [.name("Off"), .name("Off"), .name("C")])
        let country = back.object(ObjectID(30)).dictionaryValue!
        XCTAssertEqual(country["V"]?.textValue, "fr")
        XCTAssertEqual(country["I"], .array([.integer(2)]))
        XCTAssertEqual(back.value(of: backForm.field(named: "applicant.name")!)?.textValue, "Jane Doe")

        #if canImport(PDFKit)
        let widgets = PDFDocument(data: saved)!.page(at: 0)!.annotations
        XCTAssertEqual(widgets.first { $0.fieldName == "agree" }?.buttonWidgetState, .onState)
        XCTAssertEqual(widgets.first { $0.fieldName?.hasSuffix("name") == true }?.widgetStringValue, "Jane Doe")
        #endif
    }

    func testTurningOff() throws {
        let document = try Fixtures.document("form.pdf")
        let form = try XCTUnwrap(document.acroForm)
        try document.setValue(.off, of: try XCTUnwrap(form.field(named: "choice")))
        XCTAssertEqual([21, 22, 23].map { document.object(ObjectID($0)).dictionaryValue?["AS"] }, [.name("Off"), .name("Off"), .name("Off")])
        XCTAssertThrowsError(try document.setValue(.text("x"), of: try XCTUnwrap(form.field(named: "agree"))))
    }

    func testSignatures() throws {
        let original = try Fixtures.data("signed.pdf")
        let document = try Document(data: original)
        let signatures = document.signatures
        XCTAssertEqual(signatures.count, 1)
        XCTAssertEqual(signatures.first?.fieldName, "signature")
        XCTAssertEqual(signatures.first?.isCertification, true)
        XCTAssertEqual(signatures.first?.signedLength, original.count)
        XCTAssertEqual(document.changePermission, 2)
        XCTAssertEqual(try Fixtures.document("form.pdf").signatures, [])

        // Filling a field (allowed by /P 2) leaves the signed bytes as they were.
        try document.setValue(.on, of: try XCTUnwrap(document.acroForm?.field(named: "agree")))
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "signed then filled.pdf")
        let range = try XCTUnwrap(signatures.first?.byteRange)
        XCTAssertEqual(saved[range[0]..<(range[0] + range[1])], original[range[0]..<(range[0] + range[1])])
        XCTAssertEqual(saved[range[2]..<(range[2] + range[3])], original[range[2]..<(range[2] + range[3])])
    }
}

final class PageEditTests: XCTestCase {
    func testRotate() throws {
        let original = try Fixtures.data("inherited.pdf")
        let document = try Document(data: original)
        try document.setRotation(-90, ofPage: 0)
        try document.setRotation(450, ofPage: 3)
        XCTAssertEqual(try document.pages.map { try $0.rotation }, [270, 0, 90, 90])
        try checkSaved(try document.savedData(), original: original, name: "rotated.pdf", samePages: false)
    }

    func testRemovePagesKeepsInheritedAttributes() throws {
        let original = try Fixtures.data("inherited.pdf")
        let document = try Document(data: original)
        let before = try document.pages
        let attributes = try before.map { (try $0.rotation, try $0.cropBox, try $0.mediaBox) }
        try document.removePages(at: [2])
        let after = try document.pages
        XCTAssertEqual(after.map(\.id), [before[0].id, before[1].id, before[3].id])
        for (page, want) in zip(after, [attributes[0], attributes[1], attributes[3]]) {
            XCTAssertEqual(try page.rotation, want.0)
            XCTAssertEqual(try page.cropBox, want.1)
            XCTAssertEqual(try page.mediaBox, want.2)
            XCTAssertNotNil(try page.inherited("Resources"))
        }
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "page removed.pdf", pages: 3, samePages: false)
        let reread = try PDFFile(data: saved)
        for inner in [3, 4, 5] { XCTAssertTrue(reread.object(number: inner).isNull, "object \(inner) freed") }
        XCTAssertEqual(renderPages(saved), [0, 1, 3].map { renderPages(original)[$0] })
    }

    func testRemovePageWithFields() throws {
        let original = try Fixtures.data("links.pdf")
        let document = try Document(data: original)
        try document.removePages(at: [1])
        XCTAssertEqual(try document.danglingDestinations().map(\.number), [32])
        try checkSaved(try document.savedData(), original: original, name: "links page removed.pdf", pages: 2, samePages: false)

        let formDocument = try Fixtures.document("form.pdf")
        // Add a second page so that one can go.
        try formDocument.importPages([0], of: try Fixtures.document("classic.pdf"), at: 1)
        try formDocument.removePages(at: [0])
        XCTAssertEqual(formDocument.acroForm?.fields.count, 0)
        XCTAssertNotNil(try formDocument.savedData())
    }

    func testMoveAndReorder() throws {
        let original = try Fixtures.data("links.pdf")
        let document = try Document(data: original)
        let ids = try document.pageIDs
        try document.movePages(at: [0], to: 2)
        XCTAssertEqual(try document.pageIDs, [ids[1], ids[2], ids[0]])
        try document.setPageOrder([2, 0, 1])
        XCTAssertEqual(try document.pageIDs, ids)
        try document.movePages(at: [2], to: 0)
        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "pages moved.pdf", pages: 3, samePages: false)
        XCTAssertEqual(renderPages(saved), [2, 0, 1].map { renderPages(original)[$0] })
    }

    func testImportPages() throws {
        let original = try Fixtures.data("classic.pdf")
        let document = try Document(data: original)
        let links = try Fixtures.document("links.pdf")
        // Page 1 links to pages 2 (not imported) and 3 (imported, by a named destination).
        let result = try document.importPages([0, 2], of: links, at: 1)
        XCTAssertEqual(result.pageIDs.count, 2)
        XCTAssertEqual(try document.pageCount, 4)
        XCTAssertEqual(result.droppedLinks.count, 1)
        let kept = try document.page(at: 1).annotations.first { $0.dictionary["A"] != nil }
        let destination = document.resolve(kept!.dictionary["A"]!).dictionaryValue?["D"]?.arrayValue
        XCTAssertEqual(destination?.first?.referenceValue, result.pageIDs[1], "the named destination now goes to the copy")

        // A form's page: its fields come along, renamed where they clash.
        let form = try Fixtures.document("form.pdf")
        let formImport = try document.importPages([0], of: form, at: 4)
        XCTAssertEqual(formImport.renamedFields, [:])
        let again = try document.importPages([0], of: form, at: 5)
        XCTAssertEqual(again.renamedFields["title"], "title_2")
        let names = try XCTUnwrap(document.acroForm).fields.map(\.fullName)
        XCTAssertTrue(names.contains("applicant_2.name"), "\(names)")
        XCTAssertNotNil(document.acroForm?.dictionary["DR"])

        let saved = try document.savedData()
        try checkSaved(saved, original: original, name: "pages imported.pdf", pages: 6, samePages: false)
        let rendered = renderPages(saved)
        let linksRendered = renderPages(try Fixtures.data("links.pdf"))
        XCTAssertEqual(rendered[1], linksRendered[0])
        XCTAssertEqual(rendered[2], linksRendered[2])
        XCTAssertEqual(rendered[4], renderPages(try Fixtures.data("form.pdf"))[0])
        #if canImport(PDFKit)
        XCTAssertEqual(PDFDocument(data: saved)?.page(at: 4)?.annotations.filter { $0.type == "Widget" }.count, 8)
        #endif
    }

    func testImportFromInheritedTree() throws {
        let document = try Fixtures.document("classic.pdf")
        let source = try Fixtures.document("inherited.pdf")
        let result = try document.importPages([0, 3], of: source, at: 0)
        let first = Page(document: document, id: result.pageIDs[0])
        XCTAssertEqual(try first.rotation, 90)
        XCTAssertEqual(try first.cropBox, CGRect(x: 36, y: 36, width: 540, height: 720))
        let saved = try document.savedData()
        try checkSaved(saved, original: try Fixtures.data("classic.pdf"), name: "imported inherited.pdf", pages: 4, samePages: false)
        // Nothing else of the source came along: one page tree, four pages.
        let reread = try Document(data: saved)
        let pageObjects = reread.file!.objectNumbers.filter { reread.object(ObjectID($0)).dictionaryValue?.name("Type") == "Page" }
        XCTAssertEqual(pageObjects.count, 4)
    }
}

final class RewriteTests: XCTestCase {
    /// An untitled document: pages taken from other files.
    func testNewDocumentFromOtherFiles() throws {
        let document = Document()
        XCTAssertEqual(try document.pageCount, 0)
        try document.importPages([1], of: try Fixtures.document("classic.pdf"), at: 0)
        try document.importPages([0], of: try Fixtures.document("form.pdf"), at: 1)
        try document.importPages([0, 1], of: try Fixtures.document("xref-stream.pdf"), at: 0)
        let data = try document.savedData()
        try checkSaved(data, original: Data(), name: "new document.pdf", pages: 4, samePages: false, incremental: false)
        XCTAssertEqual(try Document(data: data).acroForm?.fields.count, 6)
        let rendered = renderPages(data)
        XCTAssertEqual(rendered[2], renderPages(try Fixtures.data("classic.pdf"))[1])
    }

    func testCompacting() throws {
        let original = try Fixtures.data("updated-classic.pdf")
        let data = try Document(data: original).rewrittenData()
        try checkSaved(data, original: original, name: "compacted.pdf", pages: 2, incremental: false)
        XCTAssertLessThan(data.count, original.count)
        XCTAssertEqual(try Document(data: data).page(at: 0).annotations.compactMap(\.name), ["note-1", "square-added"])
    }
}
