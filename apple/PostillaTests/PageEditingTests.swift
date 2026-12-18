import PDFKit
import XCTest
@testable import Palimpsest
@testable import PalimpsestKit
@testable import Postilla

/// Pages deleted from and inserted into documents with links and form fields, then saved:
/// with annotations edited without PDFKit (the trial) and with it.
@MainActor
final class PageEditingTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func open(_ path: String, trial: Bool) throws -> (data: Data, editor: EditorState, bridge: FileBridge) {
        let data = try Data(contentsOf: Self.root.appendingPathComponent(path))
        let store = trial ? try EditableFile.postilla(data: data) : nil
        let pdf = try XCTUnwrap(store?.pdf ?? PDFDocument(data: data))
        let editor = EditorState(document: pdf)
        editor.store = store
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        let bridge = try FileBridge(data: data, document: pdf, options: .postilla, store: store)
        editor.noteInserted = { [weak bridge] page, source, index in bridge?.noteInserted(page, from: source, index: index) }
        return (data, editor, bridge)
    }

    private func save(_ editor: EditorState, _ bridge: FileBridge, file: StaticString = #filePath, line: UInt = #line) throws -> Document {
        let saved = try XCTUnwrap(bridge.save(editor.document), file: file, line: line)
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "", file: file, line: line)
        XCTAssertTrue(saved.problems.isEmpty, "\(saved.problems)", file: file, line: line)
        try bridge.didSave(saved.data, document: editor.document)
        return try Document(data: saved.data)
    }

    private func step(_ editor: EditorState, _ body: () throws -> Void) rethrows {
        editor.undoManager?.beginUndoGrouping()
        defer { editor.undoManager?.endUndoGrouping() }
        try body()
    }

    /// Once stopped the app: PDFKit empties the destination of a link to a page taken out.
    func testDeletingAPageLinksGoTo() throws {
        for trial in [false, true] {
            for page in 0..<3 {
                let (_, editor, bridge) = try open("TestData/links.pdf", trial: trial)
                let count = editor.document.pageCount
                step(editor) { editor.deletePages([page]) }
                step(editor) { editor.addArea(CGRect(x: 40, y: 40, width: 50, height: 30), on: editor.document.page(at: 0)!) }
                XCTAssertEqual(try save(editor, bridge).pageCount, count - 1)
            }
        }
    }

    /// Once took the typed value away (the trial), or gave it to the page inserted.
    func testAFormInsertedIntoItselfKeepsItsOwnValues() throws {
        for trial in [false, true] {
            let (data, editor, bridge) = try open("Packages/Palimpsest/Tests/PalimpsestTests/Fixtures/form.pdf", trial: trial)
            func shown(_ page: Int) -> [String: String] {
                Dictionary((editor.document.page(at: page)?.annotations ?? []).compactMap { a in a.fieldName.map { ($0, a.widgetStringValue ?? "") } },
                           uniquingKeysWith: { first, _ in first })
            }
            func value(_ name: String, in document: Document) -> String? {
                document.acroForm?.fields.first { $0.fullName == name }.map { document.value(of: $0)?.textValue ?? "" }
            }
            let email = try XCTUnwrap(editor.document.page(at: 0)?.annotations.first { $0.fieldName == "applicant.email" })
            step(editor) { editor.setFieldValue("typed", of: email) }
            try step(editor) { _ = try editor.insertPages(fromData: data, at: 1) }
            XCTAssertEqual(shown(0)["applicant.email"], "typed", "trial \(trial)")
            XCTAssertEqual(shown(1)["applicant_2.email"], "", "trial \(trial)")
            var saved = try save(editor, bridge)
            XCTAssertEqual(value("applicant.email", in: saved), "typed", "trial \(trial)")
            XCTAssertEqual(value("applicant_2.email", in: saved), "", "trial \(trial)")

            // Each is filled alone.
            let other = try XCTUnwrap(editor.document.page(at: 1)?.annotations.first { $0.fieldName == "applicant_2.email" })
            step(editor) { editor.setFieldValue("second", of: other) }
            saved = try save(editor, bridge)
            XCTAssertEqual(value("applicant.email", in: saved), "typed", "trial \(trial)")
            XCTAssertEqual(value("applicant_2.email", in: saved), "second", "trial \(trial)")

            // So is a radio button pressed there, which keeps a drawing for each state.
            let choice = try XCTUnwrap(editor.document.page(at: 1)?.annotations.first { $0.fieldName == "choice_2" && !$0.isButtonOn })
            step(editor) { editor.pressButton(choice) }
            saved = try save(editor, bridge)
            let states = try saved.page(at: 1).annotations.filter { $0.dictionary.name("AS") != nil }
            XCTAssertGreaterThan(states.count, 3)
            for button in states {
                let drawings = saved.value("AP", in: button.dictionary)?.dictionaryValue.flatMap { saved.value("N", in: $0)?.dictionaryValue }
                XCTAssertNotNil(drawings, "trial \(trial): a button with one drawing for all its states")
            }

            step(editor) { editor.deletePages([1]) }
            XCTAssertEqual(shown(0)["applicant.email"], "typed", "trial \(trial)")
            XCTAssertEqual(value("applicant.email", in: try save(editor, bridge)), "typed", "trial \(trial)")
            editor.undoManager?.undo()
            XCTAssertEqual(shown(1)["applicant_2.email"], "second", "trial \(trial)")
            XCTAssertEqual(value("applicant_2.email", in: try save(editor, bridge)), "second", "trial \(trial)")
        }
    }
}
