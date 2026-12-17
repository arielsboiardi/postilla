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

    /// An annotation listed by two pages is one object, shown on both; taken off one page,
    /// it stays the other's.
    func testSharedAnnotations() throws {
        func square(_ x: Int) -> String { "<</Type/Annot/Subtype/Square/Rect[\(x) 10 \(x + 20) 30]/C[1 0 0]/F 4/NM(s\(x))>>" }
        let page = "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]/Annots[5 0 R 6 0 R]>>"
        let data = build([(1, "<</Type/Catalog/Pages 2 0 R>>"), (2, "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>"), (3, page), (4, page),
                          (5, square(10)), (6, square(50))])
        let file = try EditableFile(data: data)
        let bridge = try FileBridge(data: data, document: file.pdf, store: file)
        func shown() -> [[Int]] { (0..<2).map { file.pdf.page(at: $0)!.annotations.map { ($0 as! StoreAnnotation).objectID.number } } }
        for x in [100, 120, 140] {
            try file.edit { d in
                var square = try XCTUnwrap(d.object(ObjectID(5)).dictionaryValue)
                square["Rect"] = .rect(CGRect(x: x, y: 10, width: 20, height: 20))
                d.set(ObjectID(5), to: .dictionary(square))
            }
            XCTAssertEqual(shown(), [[5, 6], [5, 6]])
            for page in 0..<2 { XCTAssertEqual(file.standIn(for: ObjectID(5), on: file.pdf.page(at: page))?.bounds.minX, CGFloat(x)) }
        }
        let change = try file.edit { try $0.page(at: 0).removeAnnotation(ObjectID(5)) }
        XCTAssertEqual(shown(), [[6], [5, 6]])
        XCTAssertNotNil(file.document.object(ObjectID(5)).dictionaryValue)
        let saved = try XCTUnwrap(bridge.save(file.pdf))
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        for data in [try file.document.savedData(), saved.data] {
            let back = try Document(data: data)
            XCTAssertEqual(try (0..<2).map { try back.page(at: $0).annotationIDs.map(\.number) }, [[6], [5, 6]])
            XCTAssertEqual(back.object(ObjectID(5)).dictionaryValue?["Rect"]?.rectValue?.minX, 140)
        }
        // Put back where it was, not at the end.
        file.undo(change)
        XCTAssertEqual(shown(), [[5, 6], [5, 6]])
    }

    // MARK: Pages and forms in the store

    func form(_ name: String, pages: Int = 1, value: String = "old") -> Data {
        let drawing = "<</Type/XObject/Subtype/Form/BBox[0 0 10 10]/Length 23>>\nstream\n0 0 1 rg 2 2 6 6 re f  \nendstream"
        func button(_ parent: Int, _ state: String, _ y: Int) -> String {
            "<</Type/Annot/Subtype/Widget/Parent \(parent) 0 R/Rect[20 \(y) 30 \(y + 10)]/F 4/AS/Off/AP<</N<</\(state) 6 0 R/Off 6 0 R>>>>>>"
        }
        let kids = (0..<pages).map { "\(30 + $0) 0 R" }.joined(separator: " ")
        var objects = [(1, "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[11 0 R 12 0 R 13 0 R 14 0 R]/DA(/Helv 12 Tf 0 g)/DR<</Font<</Helv 5 0 R>>>>>>>>"),
                       (2, "<</Type/Pages/Kids[\(kids)]/Count \(pages)/MediaBox[0 0 300 300]>>"),
                       (5, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"), (6, drawing),
                       (11, "<</Type/Annot/Subtype/Widget/FT/Tx/T(\(name))/V(\(value))/Rect[20 20 120 40]/F 4/MK<</BC[1 0 0]/BG[1 1 0]>>/DA(/Helv 12 Tf 0 g)>>"),
                       (12, "<</Type/Annot/Subtype/Widget/FT/Ch/Ff 131072/T(pick)/V(a)/Opt[[(a)(Apple)][(b)(Banana)]]/Rect[20 60 120 80]/F 4/DA(/Helv 12 Tf 0 g)>>"),
                       (13, "<</FT/Btn/T(tick)/V/Off/Kids[15 0 R]>>"), (14, "<</FT/Btn/Ff 49152/T(radio)/V/Off/Kids[16 0 R 17 0 R]>>"),
                       (15, button(13, "Yes", 100)), (16, button(14, "One", 120)), (17, button(14, "Two", 140)),
                       (20, "<</Type/Annot/Subtype/Square/Rect[200 10 220 30]/C[1 0 0]/F 4/NM(s)>>"),
                       (21, "<</Type/Annot/Subtype/Link/Rect[200 50 220 70]/Dest[\(29 + pages) 0 R/Fit]/F 4/NM(l)>>")]
        for i in 0..<pages {
            let annotations = i == 0 ? "/Annots[11 0 R 12 0 R 15 0 R 16 0 R 17 0 R 20 0 R 21 0 R]" : ""
            objects.append((30 + i, "<</Type/Page/Parent 2 0 R\(annotations)>>"))
        }
        return build(objects)
    }

    private func open(_ data: Data) throws -> (EditableFile, FileBridge) {
        let file = try EditableFile(data: data)
        // (PDFKit gives links an action of its own when their page moves: no edit.)
        let options = FileBridge.Options(ignoredChanges: { $0.type == "Link" ? ["/A", "/Dest"] : [] })
        let bridge = try FileBridge(data: data, document: file.pdf, options: options, store: file)
        return (file, bridge)
    }

    private func value(_ data: Data, _ name: String) throws -> PDFObject? {
        let document = try Document(data: data)
        return try document.value(of: XCTUnwrap(document.acroForm?.field(named: name)))
    }

    func testFieldsAreFilledInTheStore() throws {
        for turn in [0, 90] {
            let (file, bridge) = try open(form("name"))
            try file.edit { try $0.setRotation(turn, ofPage: 0) }
            let page = file.pdf.page(at: 0)!
            XCTAssertEqual(page.rotation, turn)
            func widget(_ number: Int) throws -> PDFAnnotation { try XCTUnwrap(page.annotations.first { file.objectID(of: $0)?.number == number }) }
            let typed = try file.fill(widget(11), with: "New text")
            let picked = try file.fill(widget(12), with: "Banana")
            let ticked = try file.press(widget(15), on: true)
            let one = try file.press(widget(16), on: true)
            _ = try file.press(widget(17), on: true)
            XCTAssertEqual(try widget(11).widgetStringValue, "New text")
            let saved = try XCTUnwrap(bridge.save(file.pdf))
            XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
            XCTAssertEqual(saved.problems, [])
            XCTAssertEqual(bridge.unrecordedChanges, [])
            XCTAssertNil(bridge.savedThroughCopy)
            XCTAssertEqual(try value(saved.data, "name"), .text("New text"))
            XCTAssertEqual(try value(saved.data, "pick"), .text("b"))
            XCTAssertEqual(try value(saved.data, "tick"), .name("Yes"))
            XCTAssertEqual(try value(saved.data, "radio"), .name("Two"))
            let document = try Document(data: saved.data)
            XCTAssertEqual([15, 16, 17].map { document.object(ObjectID($0)).dictionaryValue?.name("AS") }, ["Yes", "Off", "Two"])
            // The new text is what the field draws, inside it, whatever the page's turn.
            for (number, text) in [(11, "New text"), (12, "Banana")] {
                let drawing = try XCTUnwrap(document.object(ObjectID(number)).dictionaryValue?["AP"]?.dictionaryValue?.reference("N"))
                let picture = try XCTUnwrap(PDFDocument(data: Appearance.standalonePage(of: drawing, in: document)))
                XCTAssertEqual(picture.string?.trimmingCharacters(in: .whitespacesAndNewlines), text)
                let drawn = try XCTUnwrap(picture.page(at: 0)?.selection(for: picture.page(at: 0)!.bounds(for: .mediaBox)))
                XCTAssertTrue(picture.page(at: 0)!.bounds(for: .mediaBox).insetBy(dx: -2, dy: -2).contains(drawn.bounds(for: picture.page(at: 0)!)), "\(turn)°: \(text)")
            }
            let back = PDFDocument(data: saved.data)!.page(at: 0)!.annotations
            // (PDFKit gives a choice as its value or as its text.)
            XCTAssertEqual(back[0].widgetStringValue, "New text")
            XCTAssertTrue(["b", "Banana"].contains(back[1].widgetStringValue))
            // Undone, after the save: the file's values again, on screen too.
            try bridge.didSave(saved.data, document: file.pdf)
            file.undo(one); file.undo(ticked); file.undo(picked); file.undo(typed)
            XCTAssertEqual(try widget(11).widgetStringValue, "old")
            XCTAssertEqual(try widget(12).widgetStringValue, "Apple")
            XCTAssertEqual(try widget(15).buttonWidgetState, .offState)
            let undone = try XCTUnwrap(bridge.save(file.pdf))
            XCTAssertEqual(try value(undone.data, "name"), .text("old"))
            XCTAssertEqual(try value(undone.data, "pick"), .text("a"))
            XCTAssertEqual(try value(undone.data, "tick"), .name("Off"))
        }
    }

    /// With everything in the store, PDFKit isn't asked to write the document at all.
    func testTheStoreSavesWithoutPDFKitsCopy() throws {
        FileBridge.checksSaves = false
        defer { FileBridge.checksSaves = true }
        let data = form("name", pages: 2), file = try EditableFile(data: data)
        let bridge = try FileBridge(data: data, document: file.pdf, options: .init(writeCopy: { _ in XCTFail("PDFKit wrote the document"); return nil }), store: file)
        _ = try file.fill(file.pdf.page(at: 0)!.annotations[0], with: "filled")
        try file.edit { try $0.setRotation(90, ofPage: 1) }
        let saved = try XCTUnwrap(bridge.save(file.pdf))
        XCTAssertTrue(saved.incremental)
        XCTAssertEqual(try value(saved.data, "name"), .text("filled"))
        XCTAssertEqual(try bridge.currentDocument(of: file.pdf).page(at: 1).rotation, 90)
    }

    /// PDFKit writes an option's text as the value; the file gets what it stands for.
    func testChoicesSavedThroughPDFKitKeepTheirExportValue() throws {
        let data = form("name"), pdf = PDFDocument(data: data)!
        let bridge = try FileBridge(data: data, document: pdf)
        let widget = pdf.page(at: 0)!.annotations[1]
        widget.widgetStringValue = "Banana"
        widget.markEdited()
        let saved = try XCTUnwrap(bridge.save(pdf))
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(try value(saved.data, "pick"), .text("b"))
        XCTAssertEqual(try Document(data: saved.data).object(ObjectID(12)).dictionaryValue?["I"], .array([.integer(1)]))
    }

    /// Pages inserted, moved, turned and removed in the file first, PDFKit showing them;
    /// the inserted page's annotations are the store's at once, and its field, named as one
    /// here, its own.
    func testPagesAreChangedInTheStore() throws {
        let (file, bridge) = try open(form("name", pages: 3))
        let other = form("name", pages: 2, value: "theirs")
        let source = try PageSource(data: other), shown = PDFDocument(data: other)!
        func texts() -> [String] { (0..<file.pdf.pageCount).map { file.pdf.page(at: $0)!.annotations.first?.widgetStringValue ?? "-" } }
        func saved() throws -> Data {
            let saved = try XCTUnwrap(bridge.save(file.pdf))
            XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
            XCTAssertEqual(saved.problems, [])
            XCTAssertEqual(bridge.unrecordedChanges, [])
            XCTAssertNil(bridge.savedThroughCopy)
            XCTAssertEqual(saved.data.count, file.document.hasChanges ? saved.data.count : bridge.data.count)
            return saved.data
        }
        var changes = [try file.insertPages((0..<2).map { (shown.page(at: $0)!.copy() as! PDFPage, source, $0) }, at: 1)]
        XCTAssertEqual(texts(), ["old", "theirs", "-", "-", "-"])
        let inserted = file.pdf.page(at: 1)!
        let square = try XCTUnwrap(inserted.annotations.compactMap { $0 as? StoreAnnotation }.first)
        changes.append(try file.edit { d in
            var s = try XCTUnwrap(d.object(square.objectID).dictionaryValue)
            s["C"] = .numbers([0, 1, 0])
            d.set(square.objectID, to: .dictionary(s))
        })
        let field = inserted.annotations[0]
        XCTAssertNotEqual(field.fieldName, "name")
        changes.append(try file.fill(field, with: "filled"))
        XCTAssertEqual(texts(), ["old", "filled", "-", "-", "-"])
        changes.append(try file.edit { try $0.movePages(at: [0], to: 4) })
        XCTAssertEqual(texts(), ["filled", "-", "-", "-", "old"])
        changes.append(try file.edit { try $0.setRotation(90, ofPage: 0) })
        XCTAssertEqual(inserted.rotation, 90)
        changes.append(try file.edit { try $0.takeOutPages(at: [4]) })
        XCTAssertEqual(texts(), ["filled", "-", "-", "-"])
        let data = try saved()
        let back = try Document(data: data)
        XCTAssertEqual(try back.pageCount, 4)
        XCTAssertEqual(back.acroForm?.fields.count, 4)
        XCTAssertEqual(back.acroForm?.fields.filter { $0.kind == .text }.compactMap { back.value(of: $0)?.textValue }, ["filled"])
        let link = try XCTUnwrap(back.page(at: 0).annotations.first { $0.name == "l" })
        XCTAssertEqual(try link.dictionary["Dest"]?.arrayValue?.first?.referenceValue.flatMap { try back.pageIndex(of: $0) }, 1)

        // Every step undone after that save, then made again.
        try bridge.didSave(data, document: file.pdf)
        for change in changes.reversed() { file.undo(change) }
        XCTAssertEqual(texts(), ["old", "-", "-"])
        let undone = try saved()
        XCTAssertEqual(try value(undone, "name"), .text("old"))
        XCTAssertEqual(try Document(data: undone).acroForm?.fields.map(\.fullName).sorted(), ["name", "pick", "radio", "tick"])
        try bridge.didSave(undone, document: file.pdf)
        for change in changes { file.redo(change) }
        XCTAssertEqual(texts(), ["filled", "-", "-", "-"])
        XCTAssertEqual(try Document(data: saved()).acroForm?.fields.count, 4)
    }
}
