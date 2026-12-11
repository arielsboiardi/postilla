import Palimpsest
import PalimpsestKit
import PDFKit
import XCTest

/// A text box reads upright on screen as it's made, whatever its page's turn, and turns
/// with its page afterwards: as it's typed, shown, saved and read again.
final class TextBoxTurnTests: XCTestCase {
    override func setUp() {
        StickyNoteDrawing.install()
    }
    /// A blank 400 × 300 page.
    static func blank() -> Data {
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let data = NSMutableData()
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Where `page` has ink when drawn as shown (turned), in pixels from its top left.
    static func ink(on page: PDFPage) -> CGRect? {
        let box = page.bounds(for: .cropBox)
        let size = TextBoxLayout.upright(box.size, turns: page.quarterTurns)
        let (w, h) = (Int(size.width), Int(size.height))
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        let context = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        page.draw(with: .cropBox, to: context)
        var found: CGRect?
        for y in 0..<h {
            for x in 0..<w where (0..<3).contains(where: { bytes[(y * w + x) * 4 + $0] < 160 }) {
                found = found?.union(CGRect(x: x, y: y, width: 1, height: 1)) ?? CGRect(x: x, y: y, width: 1, height: 1)
            }
        }
        return found
    }

    /// The text is drawn on one line, across the screen or (`across` false) down it.
    private func assertReads(_ page: PDFPage, across: Bool = true, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let ink = Self.ink(on: page) else { return XCTFail("\(label): nothing drawn", file: file, line: line) }
        if across {
            XCTAssertGreaterThan(ink.width, 4 * ink.height, "\(label): the text isn't on one line across (\(ink))", file: file, line: line)
        } else {
            XCTAssertGreaterThan(ink.height, 4 * ink.width, "\(label): the text isn't on one line down (\(ink))", file: file, line: line)
        }
    }

    func testTextBoxesAreUprightAsMadeAndTurnWithTheirPage() throws {
        for degrees in [0, 90, 180, 270] {
            let session = try SaveWorkflowTests.Session(name: "text box turned \(degrees)", data: Self.blank(), trial: false)
            let page = try XCTUnwrap(session.pdf.page(at: 0))
            session.step { session.editor.rotatePages([0], by: degrees) }
            let topLeft = CGPoint(x: 200, y: 150)
            session.step {
                session.editor.addTextBox(topLeft: topLeft, width: nil, text: "ABCDEFGHIJ KLMNOP", on: page)
                session.editor.endTextEditing()
            }
            let box = try XCTUnwrap(page.annotations.first { $0.isTextBox })
            XCTAssertEqual(box.textBoxTurns, degrees / 90)
            let corner = TextBoxLayout.screenTopLeft(of: box.bounds, turns: page.quarterTurns)
            XCTAssertEqual(corner.x, topLeft.x, accuracy: 0.01, "\(degrees)°: its top left on screen")
            XCTAssertEqual(corner.y, topLeft.y, accuracy: 0.01, "\(degrees)°: its top left on screen")
            XCTAssertGreaterThan(box.uprightSize.width, 4 * box.uprightSize.height, "\(degrees)°: one line")
            assertReads(page, "\(degrees)° on screen")
            let saved = try session.save("made")
            let savedPage = try XCTUnwrap(PDFDocument(data: saved)?.page(at: 0))
            assertReads(savedPage, "\(degrees)° saved")
            XCTAssertEqual(savedPage.annotations.first?.textBoxTurns, degrees / 90, "\(degrees)°: its turn saved")

            // The page turned again: the box turns with it.
            let before = box.bounds
            session.step { session.editor.rotatePages([0], by: 90) }
            XCTAssertEqual(box.bounds, before)
            assertReads(page, across: false, "\(degrees)° turned again, on screen")
            let turned = try session.save("turned again")
            assertReads(try XCTUnwrap(PDFDocument(data: turned)?.page(at: 0)), across: false, "\(degrees)° turned again, saved")

            // Retyped on the turned page: still turned with it, its text where it was.
            session.step {
                session.editor.beginTextEditing(box)
                session.editor.textEditorChanged("ABCDEFGHIJ KLMNOP QRS")
                session.editor.endTextEditing()
            }
            XCTAssertEqual(TextBoxLayout.screenTopLeft(of: box.bounds, turns: box.textBoxTurns).x,
                           TextBoxLayout.screenTopLeft(of: before, turns: box.textBoxTurns).x, accuracy: 0.01)
            XCTAssertEqual(TextBoxLayout.screenTopLeft(of: box.bounds, turns: box.textBoxTurns).y,
                           TextBoxLayout.screenTopLeft(of: before, turns: box.textBoxTurns).y, accuracy: 0.01)
            assertReads(page, across: false, "\(degrees)° retyped, on screen")
            let retyped = try session.save("retyped")
            assertReads(try XCTUnwrap(PDFDocument(data: retyped)?.page(at: 0)), across: false, "\(degrees)° retyped, saved")

            // A box read from the file turns with its page too.
            let opened = try SaveWorkflowTests.Session(name: "text box turned \(degrees) opened", data: retyped, trial: false)
            let openedPage = try XCTUnwrap(opened.pdf.page(at: 0))
            opened.step { opened.editor.rotatePages([0], by: 270) }
            assertReads(openedPage, "\(degrees)° opened and turned back, on screen")
            let reopened = try opened.save("turned back")
            assertReads(try XCTUnwrap(PDFDocument(data: reopened)?.page(at: 0)), "\(degrees)° opened and turned back, saved")
            // And when it's changed there.
            let openedBox = try XCTUnwrap(openedPage.annotations.first { $0.isTextBox })
            opened.step { opened.editor.edit(openedBox, actionName: "Change Color") { $0.fontColor = .blue } }
            assertReads(openedPage, "\(degrees)° opened, turned back and recoloured, on screen")
            let recoloured = try opened.save("recoloured")
            assertReads(try XCTUnwrap(PDFDocument(data: recoloured)?.page(at: 0)), "\(degrees)° opened, turned back and recoloured, saved")
        }
    }
}
