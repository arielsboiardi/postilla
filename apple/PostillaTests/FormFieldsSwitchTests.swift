import XCTest
import PDFKit

/// A document with form fields opens as a static page: its fields take no clicks until
/// they're turned on (`EditorState.formFieldsEnabled`, offered by `FormFieldsBar`).
final class FormFieldsSwitchTests: XCTestCase {

    func testFormsOpenWithFieldsOff() throws {
        let form = EditorState(document: try SaveIntegrityTests.open("buttons.pdf"))
        XCTAssertTrue(form.hasFormFields)
        XCTAssertFalse(form.formFieldsEnabled)
        XCTAssertFalse(form.formFieldsBarDismissed)

        let page = EditorState(document: try SaveIntegrityTests.open("export-marks.pdf"))
        XCTAssertFalse(page.hasFormFields, "no form, so nothing to offer")
    }

    func testFieldsTakeClicksOnlyOnceTurnedOn() throws {
        let document = try SaveIntegrityTests.open("buttons.pdf")
        let editor = EditorState(document: document)
        let view = AnnotatingPDFView(frame: CGRect(x: 0, y: 0, width: 700, height: 850))
        view.editor = editor
        view.document = document
        defer {
            NSObject.cancelPreviousPerformRequests(withTarget: view)
            view.document = nil
        }
        let page = try XCTUnwrap(document.page(at: 0))
        let box = try XCTUnwrap(page.annotations.first { $0.fieldName == "agree" })
        let point = view.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), from: page)
        XCTAssertTrue(view.widget(at: point) === box, "the point is on the checkbox")

        // Off: the checkbox is part of the page.
        XCTAssertNil(view.fillableField(at: point))
        XCTAssertFalse(view.fillField(at: point))
        XCTAssertNotEqual(box.buttonWidgetState, .onState)

        // On: a click ticks it.
        editor.formFieldsEnabled = true
        XCTAssertTrue(view.fillableField(at: point) === box)
        XCTAssertTrue(view.fillField(at: point))
        XCTAssertTrue(box.isButtonOn)
    }
}
