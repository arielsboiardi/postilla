// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(PDFKit)
import PDFKit
import XCTest
@testable import Palimpsest

/// A document opened in PDFKit, with each PDFKit page and annotation matched to its object
/// (as Postilla's FileBridge does), edited, and saved through `adoptEdits`.
private final class Opened {
    let data: Data
    let pdf: PDFDocument
    private(set) var pages: [ObjectIdentifier: ObjectID] = [:]
    private(set) var annotations: [ObjectIdentifier: ObjectID] = [:]

    init(_ name: String) throws {
        data = try Fixtures.data(name)
        pdf = try XCTUnwrap(PDFDocument(data: data))
        let document = try Document(data: data)
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index))
            let file = try document.page(at: index)
            pages[ObjectIdentifier(page)] = file.id
            let ids = try file.annotationIDs
            XCTAssertEqual(page.annotations.count, ids.count)
            for (annotation, id) in zip(page.annotations, ids) { annotations[ObjectIdentifier(annotation)] = id }
        }
    }

    func id(of annotation: PDFAnnotation) -> ObjectID? { annotations[ObjectIdentifier(annotation)] }

    func plan(changed: [PDFAnnotation]) -> [PageCorrespondence] {
        let changed = Set(changed.map(ObjectIdentifier.init))
        return (0..<pdf.pageCount).map { index in
            let page = pdf.page(at: index)!
            return PageCorrespondence(page: pages[ObjectIdentifier(page)], annotations: page.annotations.map { a in
                guard let id = annotations[ObjectIdentifier(a)] else { return .new }
                return changed.contains(ObjectIdentifier(a)) ? .changed(id) : .unchanged(id)
            })
        }
    }

    func save(changed: [PDFAnnotation] = []) throws -> Data {
        let copy = try Document(data: try XCTUnwrap(pdf.dataRepresentation()))
        let document = try Document(data: data)
        try document.adoptEdits(from: copy, pages: plan(changed: changed))
        return try document.savedData()
    }
}

final class EditedCopyTests: XCTestCase {
    /// The original's objects for these ids, compared with a saved file's.
    private func assertKept(_ ids: [ObjectID], from original: Data, in saved: Data,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let before = try Document(data: original), after = try Document(data: saved)
        for id in ids { XCTAssertEqual(after.object(id), before.object(id), "\(id) changed", file: file, line: line) }
    }

    func testNewAnnotationLeavesTheOthersAsTheyWere() throws {
        let opened = try Opened("classic.pdf")
        let page = try XCTUnwrap(opened.pdf.page(at: 1))
        let kept = page.annotations.compactMap(opened.id)
        let square = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 80, height: 40), forType: .square, withProperties: nil)
        square.color = .red
        page.addAnnotation(square)
        let saved = try opened.save()
        try checkSaved(saved, original: opened.data, name: "adopt new annotation.pdf")

        let back = try Document(data: saved)
        let ids = try back.page(at: 1).annotationIDs
        XCTAssertEqual(Array(ids.prefix(kept.count)), kept)
        XCTAssertEqual(ids.count, kept.count + 1)
        XCTAssertEqual(try back.page(at: 1).annotation(ids.last!).subtype, "Square")
        // Completed as other readers expect: its page, a name, a creation date.
        let added = try XCTUnwrap(back.object(ids.last!).dictionaryValue)
        XCTAssertEqual(added["Type"], .name("Annot"))
        XCTAssertEqual(added.reference("P"), try back.page(at: 1).id)
        XCTAssertNotNil(added["NM"]?.textValue)
        XCTAssertEqual(added["CreationDate"]?.textValue?.hasPrefix("D:"), true)
        let all = try (0..<2).flatMap { try Document(data: opened.data).page(at: $0).annotationIDs }
        try assertKept(all + [try back.page(at: 0).id], from: opened.data, in: saved)
    }

    func testChangedAnnotationKeepsItsObjectAndPopup() throws {
        let opened = try Opened("classic.pdf")
        let page = try XCTUnwrap(opened.pdf.page(at: 0))
        let note = try XCTUnwrap(page.annotations.first { $0.type == "Text" })
        let noteID = try XCTUnwrap(opened.id(of: note))
        note.contents = "Changed in the editor"
        let saved = try opened.save(changed: [note])
        try checkSaved(saved, original: opened.data, name: "adopt changed note.pdf")

        let back = try Document(data: saved)
        XCTAssertEqual(try back.page(at: 0).annotationIDs, try Document(data: opened.data).page(at: 0).annotationIDs)
        let changed = try back.page(at: 0).annotation(noteID)
        XCTAssertEqual(changed.contents, "Changed in the editor")
        let popup = try XCTUnwrap(changed.popup)
        try assertKept([popup], from: opened.data, in: saved)
        XCTAssertEqual(back.object(popup).dictionaryValue?.reference("Parent"), noteID)
    }

    func testRemovedAnnotationIsTakenOff() throws {
        let opened = try Opened("classic.pdf")
        let page = try XCTUnwrap(opened.pdf.page(at: 1))
        let highlight = try XCTUnwrap(page.annotations.first)
        let id = try XCTUnwrap(opened.id(of: highlight))
        page.removeAnnotation(highlight)
        let saved = try opened.save()
        try checkSaved(saved, original: opened.data, name: "adopt removed annotation.pdf")
        let back = try Document(data: saved)
        XCTAssertEqual(try back.page(at: 1).annotationIDs, [])
        XCTAssertFalse(back.exists(id))
    }

    func testKeysPDFKitDropsAreKept() throws {
        let opened = try Opened("annots-indirect.pdf")
        let original = try Document(data: opened.data)
        let page = try XCTUnwrap(opened.pdf.page(at: 0))
        let strike = try XCTUnwrap(page.annotations.first { $0.type == "StrikeOut" })
        let id = try XCTUnwrap(opened.id(of: strike))
        let before = try XCTUnwrap(original.object(id).dictionaryValue)
        XCTAssertNotNil(before["IRT"])
        strike.color = .green
        let saved = try opened.save(changed: [strike])
        try checkSaved(saved, original: opened.data, name: "adopt kept keys.pdf")
        let after = try XCTUnwrap(try Document(data: saved).object(id).dictionaryValue)
        XCTAssertEqual(after["IRT"], before["IRT"])
        XCTAssertEqual(after["RT"], before["RT"])
        XCTAssertNotEqual(after["C"], before["C"])
    }

    func testFilledTextFieldGetsItsValueAndDrawing() throws {
        let opened = try Opened("form.pdf")
        let page = try XCTUnwrap(opened.pdf.page(at: 0))
        let title = try XCTUnwrap(page.annotations.first { opened.id(of: $0)?.number == 10 })
        title.widgetStringValue = "Prof"
        let saved = try opened.save(changed: [title])
        try checkSaved(saved, original: opened.data, name: "adopt text field.pdf")

        let back = try Document(data: saved)
        let widget = try XCTUnwrap(back.object(ObjectID(10)).dictionaryValue)
        XCTAssertEqual(widget["V"]?.textValue, "Prof")
        XCTAssertEqual(widget["T"]?.textValue, "title")
        XCTAssertNotEqual(widget["AP"], try Document(data: opened.data).object(ObjectID(10)).dictionaryValue?["AP"])
        try assertKept([11, 12, 13, 20, 21, 22, 23, 30, 31].map { ObjectID($0) }, from: opened.data, in: saved)
        XCTAssertEqual(PDFDocument(data: saved)?.page(at: 0)?.annotations
            .first { $0.fieldName == "title" }?.widgetStringValue, "Prof")
    }

    func testRadioChoiceKeepsEachButtonsDrawings() throws {
        // A copy where the choice moved from B to C, written by Palimpsest (an editor
        // that names states as the file does).
        let data = try Fixtures.data("form.pdf")
        let editor = try Document(data: data)
        let choice = try XCTUnwrap(editor.acroForm?.fields.first { $0.fullName == "choice" })
        _ = try editor.setValue(.state("C"), of: choice)
        let copy = try Document(data: try editor.savedData())

        let document = try Document(data: data)
        let ids = try document.page(at: 0).annotationIDs
        let radios = Set([21, 22, 23])
        try document.adoptEdits(from: copy, pages: [PageCorrespondence(page: try document.page(at: 0).id,
            annotations: ids.map { radios.contains($0.number) ? .changed($0) : .unchanged($0) })])
        let saved = try document.savedData()
        try checkSaved(saved, original: data, name: "adopt radio choice.pdf")

        let back = try Document(data: saved)
        XCTAssertEqual(back.object(ObjectID(20)).dictionaryValue?["V"], .name("C"))
        XCTAssertEqual(back.object(ObjectID(22)).dictionaryValue?["AS"], .name("Off"))
        XCTAssertEqual(back.object(ObjectID(23)).dictionaryValue?["AS"], .name("C"))
        let original = try Document(data: data)
        for number in radios {
            XCTAssertEqual(back.object(ObjectID(number)).dictionaryValue?["AP"],
                           original.object(ObjectID(number)).dictionaryValue?["AP"], "widget \(number)'s drawings")
            XCTAssertNil(back.object(ObjectID(number)).dictionaryValue?["V"])
        }
    }

    func testRadioChoiceThroughPDFKitNeverWritesAStateWithoutDrawing() throws {
        let opened = try Opened("form.pdf")
        let page = try XCTUnwrap(opened.pdf.page(at: 0))
        let radios = page.annotations.filter { [21, 22, 23].contains(opened.id(of: $0)?.number) }
        XCTAssertEqual(radios.count, 3)
        radios[1].buttonWidgetState = .offState
        radios[2].buttonWidgetState = .onState
        do {
            let saved = try opened.save(changed: radios)
            try checkSaved(saved, original: opened.data, name: "adopt radio through PDFKit.pdf")
            let back = try Document(data: saved)
            for number in [21, 22, 23] {
                let w = try XCTUnwrap(back.object(ObjectID(number)).dictionaryValue)
                let states = back.value("AP", in: w)?.dictionaryValue.flatMap { back.value("N", in: $0)?.dictionaryValue }
                XCTAssertNotNil(states?[try XCTUnwrap(w.name("AS"))], "widget \(number) has no drawing for its state")
            }
        } catch PalimpsestError.refused {
            // PDFKit named a state the buttons have no drawing for: Postilla saves the old way.
        }
    }

    func testPageEditsAndAPageFromAnotherFile() throws {
        let opened = try Opened("links.pdf")
        let original = try Document(data: opened.data)
        let originalPages = try original.pageIDs
        opened.pdf.page(at: 0)!.rotation = 90
        opened.pdf.removePage(at: 1)
        let other = try XCTUnwrap(PDFDocument(data: try Fixtures.data("classic.pdf")))
        let inserted = try XCTUnwrap(other.page(at: 1)?.copy() as? PDFPage)
        opened.pdf.insert(inserted, at: 0)
        let saved = try opened.save()
        try checkSaved(saved, original: opened.data, name: "adopt page edits.pdf", pages: 3, samePages: false)

        let back = try Document(data: saved)
        let pages = try back.pageIDs
        XCTAssertEqual(Array(pages.suffix(2)), [originalPages[0], originalPages[2]])
        XCTAssertFalse(originalPages.contains(pages[0]))
        XCTAssertEqual(try back.page(at: 1).rotation, 90)
        // The page taken out stays in the file, outside the tree, should it come back.
        XCTAssertFalse(pages.contains(originalPages[1]))
        XCTAssertTrue(back.isTakenOutPage(originalPages[1]))
        // The new page brings its highlight. (A page with a popup isn't used: PDFKit's
        // page.copy() links the copied note and popup to stray objects, not each other.)
        XCTAssertEqual(try back.page(at: 0).annotations.map(\.subtype), ["Highlight"])
        let after = renderPages(saved), before = renderPages(opened.data)
        XCTAssertEqual(after[1], before[0])
        XCTAssertEqual(after[2], before[2])
    }

    /// A copy whose page 1 has `count` more squares, each drawn with its own copy of the
    /// same colour profile (as PDFKit gives each drawing one).
    private func copyAddingSquares(_ count: Int, to data: Data) throws -> (copy: Document, plan: [PageCorrespondence]) {
        let editor = try Document(data: data)
        let page = try editor.page(at: 0)
        let before = try page.annotationIDs
        var ids = before
        for n in 0..<count {
            let profile = editor.add(.stream(PDFStream(dictionary: ["N": .integer(3), "Alternate": .name("DeviceRGB")],
                                                       data: Data(repeating: 0x2A, count: 3_000), compress: true)))
            let form = editor.add(.stream(PDFStream(dictionary: [
                "Type": .name("XObject"), "Subtype": .name("Form"),
                "BBox": .array([.integer(0), .integer(0), .integer(20), .integer(20)]),
                "Resources": .dictionary(["ColorSpace": .dictionary(["CS1": .array([.name("ICCBased"), .reference(profile)])])]),
            ], data: Data("/CS1 cs 1 0 0 sc 0 0 20 20 re f".utf8), compress: false)))
            ids.append(editor.add(.dictionary([
                "Subtype": .name("Square"),
                "Rect": .array([.integer(100 + 30 * n), .integer(100), .integer(120 + 30 * n), .integer(120)]),
                "AP": .dictionary(["N": .reference(form)]),
            ])))
        }
        try page.setAnnotationIDs(ids)
        let copy = try Document(data: try editor.savedData())
        let plan = try Document(data: data).pageIDs.enumerated().map { index, id in
            PageCorrespondence(page: id, annotations: index == 0
                ? before.map { .unchanged($0) } + Array(repeating: .new, count: count)
                : try Document(data: data).page(at: index).annotationIDs.map { .unchanged($0) })
        }
        return (copy, plan)
    }

    private func profiles(in data: Data) throws -> Int {
        let file = try PDFFile(data: data)
        let document = Document(file: file)
        return file.objectNumbers.filter { document.object(document.reference(to: $0)).dictionaryValue?.name("Alternate") == "DeviceRGB" }.count
    }

    func testIdenticalStreamsAreCopiedOnceAndUsedAgainLater() throws {
        let original = try Fixtures.data("classic.pdf")
        // Two drawings with the same profile, in one save: one copy.
        let (copy, plan) = try copyAddingSquares(2, to: original)
        let document = try Document(data: original)
        try document.adoptEdits(from: copy, pages: plan)
        let first = try document.savedData()
        try checkSaved(first, original: original, name: "adopt shared profile.pdf")
        XCTAssertEqual(try profiles(in: first), 1)

        // A later save with another such drawing: the profile already in the file is used.
        let (copy2, plan2) = try copyAddingSquares(1, to: first)
        let again = try Document(data: first)
        try again.adoptEdits(from: copy2, pages: plan2)
        let second = try again.savedData()
        try checkSaved(second, original: first, name: "adopt shared profile twice.pdf")
        XCTAssertEqual(try profiles(in: second), 1)
        XCTAssertEqual(try Document(data: second).page(at: 0).annotationIDs.count,
                       try Document(data: original).page(at: 0).annotationIDs.count + 3)
    }

    func testRefusesAPlanThatDoesntDescribeTheCopy() throws {
        let data = try Fixtures.data("classic.pdf")
        let document = try Document(data: data)
        let copy = try Document(data: data)
        XCTAssertThrowsError(try document.adoptEdits(from: copy, pages: [])) {
            guard case PalimpsestError.refused = $0 else { return XCTFail("\($0)") }
        }
        let first = try document.page(at: 0)
        XCTAssertThrowsError(try document.adoptEdits(from: copy, pages: [
            PageCorrespondence(page: first.id, annotations: []),
            PageCorrespondence(page: try document.page(at: 1).id, annotations: [.new]),
        ]))
        XCTAssertThrowsError(try document.adoptEdits(from: copy, pages: [
            PageCorrespondence(page: first.id, annotations: try first.annotationIDs.map { .unchanged($0) }),
            PageCorrespondence(page: first.id, annotations: [.new]),
        ]), "a page listed twice")
    }

    /// A copy made from `data` by `edit` (through Palimpsest, so object numbers stay), and
    /// the original with the copy's changes to `changed` adopted.
    private func adopt(_ data: Data, changed: Set<Int>, edit: (Document) throws -> Void) throws -> Document {
        let editor = try Document(data: data)
        try edit(editor)
        let copy = try Document(data: try editor.savedData())
        let document = try Document(data: data)
        try document.adoptEdits(from: copy, pages: try copy.pages.map { page in
            PageCorrespondence(page: page.id, annotations: try page.annotationIDs.map {
                changed.contains($0.number) ? .changed($0) : .unchanged($0)
            })
        })
        return document
    }

    private func setKey(_ key: PDFName, of number: Int, to value: PDFObject?, in document: Document) {
        var d = document.object(ObjectID(number)).dictionaryValue!
        d[key] = value
        document.set(ObjectID(number), to: .dictionary(d))
    }

    func testPopupsOpenFlagIsABoolean() throws {
        let data = try Fixtures.data("classic.pdf")
        let popup = try XCTUnwrap(try Document(data: data).page(at: 0).annotations.first { $0.subtype == "Popup" }?.id)
        let document = try adopt(data, changed: [popup.number]) { setKey("Open", of: popup.number, to: .integer(1), in: $0) }
        XCTAssertEqual(document.object(popup).dictionaryValue?["Open"], .bool(true))
    }

    func testChoiceFieldsSelectionFollowsItsValue() throws {
        let opened = try Opened("form.pdf")
        let country = try XCTUnwrap(opened.pdf.page(at: 0)?.annotations.first { opened.id(of: $0)?.number == 30 })
        country.widgetStringValue = "Italy"
        let saved = try opened.save(changed: [country])
        try checkSaved(saved, original: opened.data, name: "adopt choice.pdf")
        let field = try XCTUnwrap(try Document(data: saved).object(ObjectID(30)).dictionaryValue)
        XCTAssertEqual(field["V"]?.textValue, "Italy")
        XCTAssertEqual(field["I"], .array([.integer(0)]))

        XCTAssertEqual(Document.selectedIndices(of: .text("fr"), options: [.text("Italy"), .array([.text("fr"), .text("France")])]),
                       .array([.integer(1)]))
        XCTAssertNil(Document.selectedIndices(of: .text("Spain"), options: [.text("Italy")]))
        XCTAssertNil(Document.selectedIndices(of: nil, options: [.text("Italy")]))
    }

    func testRichTextValueGoesWithTheOldValue() throws {
        let original = try Document(data: try Fixtures.data("form.pdf"))
        setKey("RV", of: 10, to: .text("<body><p>Dr</p></body>"), in: original)
        let data = try original.savedData()
        let document = try adopt(data, changed: [10]) { setKey("V", of: 10, to: .text("Prof"), in: $0) }
        let field = try XCTUnwrap(document.object(ObjectID(10)).dictionaryValue)
        XCTAssertEqual(field["V"]?.textValue, "Prof")
        XCTAssertNil(field["RV"])
    }

    func testRefusesToChangeASignatureField() throws {
        let data = try Fixtures.data("signed.pdf")
        XCTAssertThrowsError(try adopt(data, changed: [39]) { setKey("V", of: 39, to: nil, in: $0) }) { error in
            XCTAssertEqual(error as? PalimpsestError, .refused("signature fields can't be changed"))
        }
    }

    func testRefusesToRemoveAFormField() throws {
        let data = try Fixtures.data("form.pdf")
        let document = try Document(data: data)
        let editor = try Document(data: data)
        let page = try editor.page(at: 0)
        try page.setAnnotationIDs(try page.annotationIDs.filter { $0.number != 10 })
        let copy = try Document(data: try editor.savedData())
        let ids = try copy.page(at: 0).annotationIDs
        XCTAssertThrowsError(try document.adoptEdits(from: copy, pages: [
            PageCorrespondence(page: page.id, annotations: ids.map { .unchanged($0) }),
        ])) { error in
            XCTAssertEqual(error as? PalimpsestError, .refused("form fields can't be removed"))
        }
    }
}
#endif
