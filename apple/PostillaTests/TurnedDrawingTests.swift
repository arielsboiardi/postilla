import PDFKit
import XCTest

/// What Postilla draws itself (stamps and signatures, notes' post-its, squiggly
/// underlines, carets) is drawn where the annotation is, turned with its page, at every
/// turn: on screen, and in the drawing PDFKit saves for it.
final class TurnedDrawingTests: XCTestCase {
    override func setUp() {
        StickyNoteDrawing.install()
    }

    /// Where `rect` (page space) is when `page` is drawn as shown, in pixels from its top left.
    static func shown(_ rect: CGRect, on page: PDFPage) -> CGRect {
        let r = rect.applying(page.transform(for: .cropBox))
        let height = TextBoxLayout.upright(page.bounds(for: .cropBox).size, turns: page.quarterTurns).height
        return CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
    }

    private static let kinds: [(String, (CGRect) -> PDFAnnotation)] = [
        ("stamp", { StampAnnotation(content: .standard(.draft), bounds: $0) }),
        ("note", { AnnotationFactory.note(at: CGPoint(x: $0.midX, y: $0.midY), color: .orange) }),
        ("squiggly", { rect in
            let a = PDFAnnotation(bounds: rect, forType: .squiggly, withProperties: nil)
            a.color = .blue
            AnnotationFactory.setLines([rect], of: a)
            return a
        }),
        ("caret", { AnnotationFactory.caret(bounds: $0, replace: false, color: .red) }),
    ]

    func testCustomDrawingsTurnWithTheirPage() throws {
        for (kind, make) in Self.kinds {
            for degrees in [0, 90, 180, 270] {
                let pdf = try XCTUnwrap(PDFDocument(data: TextBoxTurnTests.blank()))
                let page = try XCTUnwrap(pdf.page(at: 0))
                page.rotation = degrees
                let annotation = make(CGRect(x: 120, y: 100, width: 60, height: 24))
                page.addAnnotation(annotation)
                let label = "\(kind) at \(degrees)°"
                let expected = Self.shown(annotation.bounds, on: page).insetBy(dx: -3, dy: -3)
                let screen = try XCTUnwrap(TextBoxTurnTests.ink(on: page), "\(label): nothing drawn")
                XCTAssertTrue(expected.contains(screen), "\(label) on screen: drawn at \(screen), not in \(expected)")
                let saved = try XCTUnwrap(pdf.dataRepresentation().flatMap(PDFDocument.init(data:))?.page(at: 0))
                let back = try XCTUnwrap(saved.annotations.first)
                let savedExpected = Self.shown(back.bounds, on: saved).insetBy(dx: -3, dy: -3)
                let ink = try XCTUnwrap(TextBoxTurnTests.ink(on: saved), "\(label): nothing saved")
                XCTAssertTrue(savedExpected.contains(ink), "\(label) saved: drawn at \(ink), not in \(savedExpected)")
                XCTAssertGreaterThan(ink.width * ink.height, 0.25 * screen.width * screen.height, "\(label): saved smaller than shown")
            }
        }
    }

    /// A stamp placed on a turned page reads upright there, on screen and saved.
    @MainActor
    func testStampsAreUprightAsPlaced() throws {
        for degrees in [0, 90, 180, 270] {
            let pdf = try XCTUnwrap(PDFDocument(data: TextBoxTurnTests.blank()))
            let page = try XCTUnwrap(pdf.page(at: 0))
            page.rotation = degrees
            let editor = EditorState(document: pdf)
            let stamp = editor.placeStamp(.standard(.draft), at: CGPoint(x: 200, y: 150), on: page)
            let expected = Self.shown(stamp.bounds, on: page).insetBy(dx: -3, dy: -3)
            let screen = try XCTUnwrap(TextBoxTurnTests.ink(on: page))
            XCTAssertTrue(expected.contains(screen), "\(degrees)° on screen: drawn at \(screen), not in \(expected)")
            XCTAssertGreaterThan(screen.width, 1.5 * screen.height, "\(degrees)°: not upright on screen")
            let saved = try XCTUnwrap(pdf.dataRepresentation().flatMap(PDFDocument.init(data:))?.page(at: 0))
            let ink = try XCTUnwrap(TextBoxTurnTests.ink(on: saved))
            XCTAssertEqual(ink.midX, screen.midX, accuracy: 3, "\(degrees)° saved")
            XCTAssertEqual(ink.midY, screen.midY, accuracy: 3, "\(degrees)° saved")
            XCTAssertEqual(ink.width, screen.width, accuracy: 4, "\(degrees)° saved")
            XCTAssertEqual(ink.height, screen.height, accuracy: 4, "\(degrees)° saved")
        }
    }
}
