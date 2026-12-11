import Palimpsest
import PDFKit
import XCTest

/// Saves as incremental updates (`FileBridge`): the file's bytes are kept and the changes
/// added at its end, for every edit NoteIt makes. Documents are opened as the app opens
/// them (`EditorState`, then drawn), edited through `EditorState`, and saved as
/// `OpenDocument` saves. The saves go to `apple/TestData/Output`.
final class IncrementalSaveTests: XCTestCase {

    /// A document opened from a file in `apple/TestData`, as `OpenDocument` opens one.
    private final class Session {
        let original: Data
        let pdf: PDFDocument
        let editor: EditorState
        let bridge: FileBridge

        convenience init(_ name: String) throws {
            try self.init(data: Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent(name)))
        }

        init(data: Data) throws {
            original = data
            pdf = try XCTUnwrap(PDFDocument(data: data))
            editor = EditorState(document: pdf)
            bridge = try FileBridge(data: data, document: pdf)
            draw()
        }

        /// Draws every page, as showing it does (PDFKit may change its objects meanwhile).
        func draw() {
            for index in 0..<pdf.pageCount {
                _ = pdf.page(at: index)?.thumbnail(of: CGSize(width: 200, height: 260), for: .mediaBox)
            }
        }

        /// Saves as the app does; then later saves build on it.
        func save(as name: String) throws -> (data: Data, incremental: Bool) {
            draw()
            let saved = try XCTUnwrap(FileBridge.fileData(of: pdf, bridge: bridge))
            try SaveIntegrityTests.write(saved.data, as: name)
            try bridge.didSave(saved.data, document: pdf)
            return saved
        }
    }

    private func assertUpdate(_ saved: Data, of original: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertGreaterThan(saved.count, original.count, file: file, line: line)
        XCTAssertEqual(saved.prefix(original.count), original, "the file's bytes changed", file: file, line: line)
        let reread = try PDFFile(data: saved)
        XCTAssertFalse(reread.wasRepaired, "\(reread.warnings)", file: file, line: line)
        XCTAssertNotNil(PDFDocument(data: saved), file: file, line: line)
        XCTAssertNotNil(CGDataProvider(data: saved as CFData).flatMap(CGPDFDocument.init), file: file, line: line)
    }

    // MARK: Without edits

    /// Every test document is matched object for object, and a save without edits writes
    /// the file as it was, byte for byte: nothing PDFKit reads, draws or saves is taken
    /// for an edit.
    func testSavesWithoutEditsKeepEveryFileAsItWas() throws {
        for name in try SaveIntegrityTests.documents() {
            let session = try Session(name)
            let saved = try session.save(as: "\(SaveIntegrityTests.stem(name)) saved as update.pdf")
            XCTAssertTrue(saved.incremental, name)
            XCTAssertEqual(saved.data, session.original, "\(name): a save without edits changed the file")
        }
    }

    // MARK: Annotations

    func testAnnotationEditsAreAddedToTheFile() throws {
        let session = try Session("readme-example.pdf")
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        let file = try Palimpsest.Document(data: session.original)
        let ids = try file.page(at: 0).annotationIDs
        let before = page.annotations
        XCTAssertEqual(before.count, ids.count)

        let changed = try XCTUnwrap(before.first { $0.type == "Highlight" })
        let changedID = ids[try XCTUnwrap(before.firstIndex { $0 === changed })]
        session.editor.edit(changed, actionName: "Colour") { $0.color = .systemGreen }
        let deleted = try XCTUnwrap(before.first { $0.type == "Text" && $0 !== changed })
        let deletedID = ids[try XCTUnwrap(before.firstIndex { $0 === deleted })]
        session.editor.delete(deleted)
        session.editor.addNote(at: CGPoint(x: 300, y: 300), on: page)
        session.editor.addArea(CGRect(x: 100, y: 100, width: 120, height: 60), on: page)

        let saved = try session.save(as: "readme-example edited as update.pdf")
        XCTAssertTrue(saved.incremental)
        try assertUpdate(saved.data, of: session.original)

        let back = try Palimpsest.Document(data: saved.data)
        let after = try back.page(at: 0).annotationIDs
        // (PDFKit lists a popup for the new note, but doesn't write it.)
        XCTAssertEqual(after.count, page.annotations.filter { $0.type != "Popup" }.count)
        XCTAssertTrue(after.contains(changedID))
        XCTAssertFalse(after.contains(deletedID))
        // Every annotation not edited is its object as the file had it.
        let deletedObjects = Set([deletedID.number] + (file.object(deletedID).dictionaryValue?.reference("Popup").map { [$0.number] } ?? []))
        for id in ids where id != changedID && !deletedObjects.contains(id.number) {
            XCTAssertEqual(back.object(id), file.object(id), "\(id) was written anew")
        }
        XCTAssertNotEqual(back.object(changedID), file.object(changedID))
        let reopened = try XCTUnwrap(PDFDocument(data: saved.data)?.page(at: 0)?.annotations)
        XCTAssertEqual(reopened.map(\.type), page.annotations.map(\.type).filter { $0 != "Popup" })
    }

    /// Each save adds one update to the one before.
    func testSavesBuildOnEachOther() throws {
        let session = try Session("readme-example.pdf")
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        session.editor.addNote(at: CGPoint(x: 300, y: 300), on: page)
        let first = try session.save(as: "readme-example saved once as update.pdf")
        session.editor.addArea(CGRect(x: 100, y: 100, width: 120, height: 60), on: page)
        let second = try session.save(as: "readme-example saved twice as update.pdf")
        XCTAssertTrue(first.incremental && second.incremental)
        try assertUpdate(first.data, of: session.original)
        try assertUpdate(second.data, of: first.data)
        func updates(_ data: Data) -> Int { data.ranges(of: Data("%%EOF".utf8)).count }
        XCTAssertEqual(updates(second.data), updates(session.original) + 2)
        // And a third save, without edits, adds nothing.
        XCTAssertEqual(try session.save(as: "readme-example saved thrice as update.pdf").data, second.data)
    }

    /// PDFKit gives each drawing its own copy of a colour profile: a file gets one copy,
    /// however many annotations and saves.
    func testDrawingsShareOneColourProfile() throws {
        let session = try Session("readme-example.pdf")
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        func highlight(_ y: CGFloat) -> (PDFPage, PDFAnnotation) {
            let a = PDFAnnotation(bounds: CGRect(x: 72, y: y, width: 200, height: 14), forType: .highlight, withProperties: nil)
            AnnotationFactory.setLines([CGRect(x: 72, y: y, width: 200, height: 14)], of: a)
            a.color = .systemRed
            return (page, a)
        }
        let profilesBefore = try Self.profiles(in: session.original)
        session.editor.add([highlight(600), highlight(560)], actionName: "Highlight")
        let first = try session.save(as: "readme-example highlights as update.pdf")
        session.editor.add([highlight(520)], actionName: "Highlight")
        let second = try session.save(as: "readme-example more highlights as update.pdf")
        XCTAssertTrue(first.incremental && second.incremental)
        XCTAssertLessThanOrEqual(try Self.profiles(in: second.data), profilesBefore + 1)

        // And the new ones say which page they're on, with a name and a creation date.
        let back = try Palimpsest.Document(data: second.data)
        let pageID = try back.page(at: 0).id
        let added = try back.page(at: 0).annotations.filter { $0.subtype == "Highlight" }.suffix(3)
        for a in added {
            let d = try XCTUnwrap(back.object(try XCTUnwrap(a.id)).dictionaryValue)
            XCTAssertEqual(d.reference("P"), pageID)
            XCTAssertEqual(d["Type"], .name("Annot"))
            XCTAssertNotNil(d["NM"])
            XCTAssertNotNil(d["CreationDate"])
        }
    }

    /// ICC-based colour profiles in a file.
    private static func profiles(in data: Data) throws -> Int {
        let file = try PDFFile(data: data)
        let document = Palimpsest.Document(file: file)
        return file.objectNumbers.filter { number in
            guard case .stream(let s) = document.object(document.reference(to: number)) else { return false }
            return s.dictionary["Alternate"] != nil && s.dictionary["N"] != nil
        }.count
    }

    // MARK: Forms

    /// The file from the bug report: choosing a radio button keeps every button's drawings,
    /// and the file's bytes.
    func testChosenButtonsAreAddedToTheFile() throws {
        let session = try Session("buttons.pdf")
        session.editor.pressButton(try Self.widget("size", 1, in: session.pdf))   // B
        session.editor.pressButton(try Self.widget("agree", 0, in: session.pdf))
        let saved = try session.save(as: "buttons filled as update.pdf")
        XCTAssertTrue(saved.incremental)
        try assertUpdate(saved.data, of: session.original)
        try ButtonAppearancesTests.check(saved.data, chosen: "B")
        // The drawings are the file's own, not copies.
        let file = try Palimpsest.Document(data: session.original), back = try Palimpsest.Document(data: saved.data)
        for id in try file.page(at: 0).annotationIDs {
            XCTAssertEqual(back.object(id).dictionaryValue?["AP"], file.object(id).dictionaryValue?["AP"], "\(id)")
        }

        session.editor.pressButton(try Self.widget("size", 2, in: session.pdf))   // C
        let again = try session.save(as: "buttons filled twice as update.pdf")
        XCTAssertTrue(again.incremental)
        try assertUpdate(again.data, of: saved.data)
        try ButtonAppearancesTests.check(again.data, chosen: "C")
    }

    // MARK: Pages

    func testPageEditsAreAddedToTheFile() throws {
        let session = try Session("export-rotated.pdf")
        let file = try Palimpsest.Document(data: session.original)
        let pages = try file.pageIDs
        XCTAssertEqual(pages.count, 4)
        session.editor.rotatePages([0], by: 90)
        session.editor.deletePages([1])
        session.editor.movePages([2], to: 0)          // the last page first
        XCTAssertNotNil(session.editor.insertBlankPage(at: 1))
        let saved = try session.save(as: "export-rotated pages edited as update.pdf")
        XCTAssertTrue(saved.incremental)
        try assertUpdate(saved.data, of: session.original)

        let back = try Palimpsest.Document(data: saved.data)
        let order = try back.pageIDs
        XCTAssertEqual(order.count, 4)
        XCTAssertEqual(order[0], pages[3])
        XCTAssertFalse(pages.contains(order[1]), "the blank page is new")
        XCTAssertEqual(Array(order[2...]), [pages[0], pages[2]])
        XCTAssertEqual(try back.page(at: 2).rotation, 90)
        XCTAssertEqual(try back.page(at: 0).rotation, try file.page(at: 3).rotation)
        let reopened = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertEqual((0..<4).map { reopened.page(at: $0)!.rotation }, (0..<4).map { session.pdf.page(at: $0)!.rotation })
    }

    func testPagesFromAnotherFileAreAddedToTheFile() throws {
        let session = try Session("readme-example.pdf")
        let other = SaveIntegrityTests.data.appendingPathComponent("export-marks.pdf")
        let range = try session.editor.insertPages(fromFiles: [other], at: 1)
        XCTAssertEqual(range, 1..<3)
        let saved = try session.save(as: "readme-example with pages added as update.pdf")
        XCTAssertTrue(saved.incremental)
        try assertUpdate(saved.data, of: session.original)
        let reopened = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertEqual(reopened.pageCount, 3)
        let source = try XCTUnwrap(PDFDocument(url: other))
        for index in 0..<2 {
            // (PDFKit writes a popup for each note that has none.)
            func types(_ page: PDFPage?) -> [String?] { (page?.annotations ?? []).map(\.type).filter { $0 != "Popup" } }
            XCTAssertEqual(types(reopened.page(at: index + 1)), types(source.page(at: index)))
            XCTAssertEqual(reopened.page(at: index + 1)?.string, source.page(at: index)?.string)
        }
    }

    // MARK: Falling back

    /// A file whose annotations PDFKit doesn't list as the file has them (one written in
    /// the page, not as an object of its own) isn't matched: it's saved whole, as before.
    func testUnmatchedFilesAreSavedWhole() throws {
        let original = try Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent("readme-example.pdf"))
        let file = try Palimpsest.Document(data: original)
        let page = try file.page(at: 0)
        var d = try page.dictionary
        let direct: PDFObject = .dictionary(["Type": .name("Annot"), "Subtype": .name("Square"),
                                             "Rect": .array([.integer(10), .integer(10), .integer(50), .integer(50)])])
        d["Annots"] = .array((try page.annotationIDs).map { .reference($0) } + [direct])
        file.set(page.id, to: .dictionary(d))
        let data = try file.savedData()

        let pdf = try XCTUnwrap(PDFDocument(data: data))
        _ = EditorState(document: pdf)
        XCTAssertThrowsError(try FileBridge(data: data, document: pdf))
        let saved = try XCTUnwrap(FileBridge.fileData(of: pdf, bridge: nil))
        XCTAssertFalse(saved.incremental)
    }

    // MARK: Helpers

    /// The `index`th widget of the field `name`.
    private static func widget(_ name: String, _ index: Int, in document: PDFDocument) throws -> PDFAnnotation {
        let widgets = (0..<document.pageCount).flatMap { document.page(at: $0)?.annotations ?? [] }
            .filter { $0.fieldName == name }
        XCTAssertGreaterThan(widgets.count, index, name)
        return widgets[index]
    }
}
