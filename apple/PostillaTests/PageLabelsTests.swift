import Palimpsest
import PalimpsestKit
import PDFKit
import XCTest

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

    private static func labels(_ document: PDFDocument) -> [String] {
        (0..<document.pageCount).map(document.pageLabel(at:))
    }
    private static let own = ["i", "ii", "iii", "1", "2", "A-1"]
    private static let byPlace = ["1", "2", "3", "4", "5", "6"]

    /// The numbering a saved file has, as Palimpsest and PDFKit read it.
    private static func savedLabels(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> [String]? {
        let labels = try Palimpsest.Document(data: data).pageLabels()
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual((0..<pdf.pageCount).map(pdf.pageLabel(at:)),
                       labels ?? (0..<pdf.pageCount).map { "\($0 + 1)" }, "PDFKit reads it so", file: file, line: line)
        return labels
    }

    /// The file opened as the app opens it with the trial setting: pages changed in the
    /// file first, with a bridge for the rest.
    @MainActor
    private final class Session {
        let store: EditableFile
        let bridge: FileBridge
        let editor: EditorState
        let undo = UndoManager()
        var pdf: PDFDocument { editor.document }

        init(store kept: Bool) throws {
            let data = try Data(contentsOf: PageLabelsTests.labeled)
            store = try EditableFile.postilla(data: data)
            let pdf = kept ? store.pdf : try XCTUnwrap(PDFDocument(data: data))
            editor = EditorState(document: pdf)
            if kept { editor.store = store }
            undo.groupsByEvent = false
            editor.undoManager = undo
            bridge = try FileBridge(data: data, document: pdf, options: .postilla, store: kept ? store : nil)
            editor.numberingFile = bridge
        }

        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        func save() throws -> Data {
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertEqual(saved.problems, [])
            XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
            try bridge.didSave(saved.data, document: pdf)
            editor.refreshPageLabels()
            return saved.data
        }
    }

    /// Moved, a page would take its new place's number (the labels go by place, not with
    /// the page): the numbering is taken out of the file with the move, and the pages are
    /// numbered by place. Undoing the move puts it back, and a save keeps it.
    @MainActor
    func testPageEditsDropTheNumberingUntilUndone() throws {
        let session = try Session(store: true)
        let editor = session.editor, document = session.pdf
        XCTAssertEqual(Self.labels(document), Self.own)

        session.step { editor.movePages([5], to: 0) }
        XCTAssertEqual(Self.labels(document), Self.byPlace)
        XCTAssertNil(try session.store.document.pageLabels(), "taken out of the file")
        XCTAssertNil(document.pageIndex(typed: "ii"))
        XCTAssertEqual(AnnotationExport.pageHeading(0, in: document), "Page 1")
        session.undo.undo()
        XCTAssertEqual(Self.labels(document), Self.own)
        XCTAssertEqual(document.pageIndex(typed: "ii"), 1)

        session.step { _ = editor.insertBlankPage(at: 1) }
        XCTAssertEqual(Self.labels(document), Self.byPlace + ["7"])
        session.undo.undo()
        XCTAssertEqual(Self.labels(document), Self.own)

        session.step { editor.deletePages([0]) }
        XCTAssertEqual(Self.labels(document), ["1", "2", "3", "4", "5"])
        session.undo.undo()
        XCTAssertEqual(Self.labels(document), Self.own)

        // Undone, the save keeps the numbering.
        XCTAssertEqual(try Self.savedLabels(try session.save()), Self.own)

        // Saved after a deletion, the file numbers its pages by place...
        session.step { editor.deletePages([0]) }
        XCTAssertNil(try Self.savedLabels(try session.save()))
        XCTAssertEqual(Self.labels(document), ["1", "2", "3", "4", "5"])
        // ...until the deletion is undone, after the save too.
        session.undo.undo()
        XCTAssertEqual(Self.labels(document), Self.own)
        XCTAssertEqual(try Self.savedLabels(try session.save()), Self.own)

        // Pages only turned keep their numbers.
        session.step { editor.rotatePages([0], by: 90) }
        XCTAssertEqual(Self.labels(document), Self.own)
        XCTAssertEqual(try Self.savedLabels(try session.save()), Self.own)
    }

    /// Without the trial setting PDFKit changes the pages, and the save takes the numbering
    /// out of the file when the pages aren't in its order.
    @MainActor
    func testPagesChangedByPDFKitAreNumberedAsSaved() throws {
        let session = try Session(store: false)
        let editor = session.editor, document = session.pdf
        XCTAssertEqual(Self.labels(document), Self.own)

        session.step { editor.movePages([5], to: 0) }
        XCTAssertEqual(Self.labels(document), Self.byPlace)
        session.undo.undo()
        XCTAssertEqual(Self.labels(document), Self.own)
        XCTAssertEqual(try Self.savedLabels(try session.save()), Self.own)

        session.step { editor.movePages([0], to: 6) }
        XCTAssertEqual(Self.labels(document), Self.byPlace)
        XCTAssertNil(try Self.savedLabels(try session.save()))
        XCTAssertEqual(Self.labels(document), Self.byPlace)
    }

    /// A document with no file (a new one): PDFKit's numbers while its pages are as read.
    @MainActor
    func testDocumentsWithoutAFileNumberByPlaceOnceChanged() throws {
        let document = try XCTUnwrap(PDFDocument(url: Self.labeled))
        let editor = EditorState(document: document)
        editor.movePages([5], to: 0)
        XCTAssertEqual(Self.labels(document), Self.byPlace)
        editor.movePages([0], to: 6)
        XCTAssertEqual(Self.labels(document), Self.own)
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
