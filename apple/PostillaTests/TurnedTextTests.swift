import XCTest
import PDFKit
import CoreText

/// Marks on text that runs up or down the page (an axis label in a chart).
///
/// Every run saves the marked page to `apple/TestData/Output/turned-marks.pdf`, which git
/// ignores, to look at in other readers.
final class TurnedTextTests: XCTestCase {

    func testQuadsFollowTheText() throws {
        for (degrees, direction) in [(0, TextDirection.right), (90, .up), (-90, .down)] {
            let page = try Self.page(turned: CGFloat(degrees))
            let mark = try Self.mark(.highlight, "Centre distance (mm)", on: page)
            let lines = mark.textLines
            XCTAssertEqual(lines.count, 1, "\(degrees)°")
            XCTAssertEqual(lines[0].direction, direction, "\(degrees)°")
            XCTAssertGreaterThan(lines[0].upright.width, 140, "\(degrees)°")
            XCTAssertLessThan(lines[0].upright.height, 25, "\(degrees)°")

            // Upper left, upper right, lower left, lower right, as the text reads.
            let q = try XCTUnwrap(mark.quadrilateralPoints).map { direction.upright(CGRect(origin: $0.pdfPoint, size: .zero)).origin }
            XCTAssertLessThan(q[0].x, q[1].x)
            XCTAssertLessThan(q[2].x, q[3].x)
            XCTAssertGreaterThan(q[0].y, q[2].y)
            XCTAssertGreaterThan(q[1].y, q[3].y)
        }
    }

    func testTurningIsUndone() {
        let rect = CGRect(x: 10, y: 20, width: 30, height: 5)
        for direction in [TextDirection.right, .up, .down] {
            XCTAssertEqual(direction.onPage(direction.upright(rect)), rect)
            XCTAssertEqual(direction.upright(rect).applying(direction.transform), rect)
        }
    }

    func testMarkedTextIsReadWhole() throws {
        for degrees in [0, 90, -90] as [CGFloat] {
            let page = try Self.page(turned: degrees)
            let mark = try Self.mark(.highlight, "Centre distance (mm)", on: page)
            XCTAssertEqual(EditorState.text(for: mark, on: page), "Centre distance (mm)", "\(degrees)°")
        }
    }

    func testMarksJoinAlongTheText() throws {
        for degrees in [0, 90, -90] as [CGFloat] {
            let page = try Self.page(turned: degrees)
            let first = try Self.mark(.highlight, "Centre dist", on: page)
            let next = try Self.mark(.highlight, "distance", on: page)
            let apart = try Self.mark(.highlight, "(mm)", on: page)
            let below = try Self.mark(.highlight, "Second", on: page)
            XCTAssertTrue(AnnotationFactory.canMerge(first, with: next), "\(degrees)°")
            XCTAssertFalse(AnnotationFactory.canMerge(first, with: apart), "\(degrees)°")
            XCTAssertFalse(AnnotationFactory.canMerge(first, with: below), "\(degrees)°")
        }
    }

    func testRangeHandlesFollowTheText() throws {
        for (degrees, rotation) in [(0, 0), (90, 0), (-90, 0), (0, 90), (90, 90), (-90, 180)] as [(CGFloat, Int)] {
            let name = "\(degrees)° on a page turned \(rotation)°"
            let page = try Self.page(turned: degrees)
            page.rotation = rotation
            let document = try XCTUnwrap(page.document)
            let editor = EditorState(document: document)
            let view = AnnotatingPDFView(frame: CGRect(x: 0, y: 0, width: 700, height: 700))
            view.editor = editor
            view.document = document
            defer {
                NSObject.cancelPreviousPerformRequests(withTarget: view)
                view.document = nil
            }
            let mark = try Self.mark(.highlight, "Centre", on: page)
            page.addAnnotation(mark)
            editor.selectedAnnotation = mark

            // On the edges the text starts and ends at, not the middle or the long sides.
            let line = mark.textLines[0], box = line.upright
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                view.convert(line.direction.onPage(CGPoint(x: x, y: y)), from: page)
            }
            XCTAssertEqual(view.markupEnd(at: point(box.minX, box.midY)), .start, name)
            XCTAssertEqual(view.markupEnd(at: point(box.maxX, box.midY)), .end, name)
            XCTAssertNil(view.markupEnd(at: point(box.midX, box.midY)), name)
            XCTAssertNil(view.markupEnd(at: point(box.midX, box.maxY)), name)

            // The end, dragged along the text to the next word, then back to one letter.
            XCTAssertTrue(view.beginRangeEdit(at: point(box.maxX, box.midY)), name)
            let all = try Self.mark(.highlight, "Centre distance", on: page).textLines[0].upright
            view.continueRangeEdit(to: point(all.maxX - 1, all.midY))
            XCTAssertEqual(EditorState.text(for: mark, on: page), "Centre distance", name)
            XCTAssertEqual(mark.textLines.map(\.direction), [line.direction], name)
            view.continueRangeEdit(to: point(box.minX + 9, box.midY))
            XCTAssertEqual(mark.textLines.map(\.direction), [line.direction], name)
            XCTAssertLessThan(mark.textLines[0].upright.width, 20, name)
            view.endRangeEdit()
        }
    }

    func testSaveForOtherReaders() throws {
        let document = PDFDocument()
        for degrees in [90, -90, 0] as [CGFloat] {
            for subtype in [PDFAnnotationSubtype.highlight, .underline, .strikeOut] {
                let page = try Self.page(turned: degrees)
                document.insert(page, at: document.pageCount)
                page.addAnnotation(try Self.mark(subtype, "Centre distance (mm)", on: page))
                page.addAnnotation(try Self.mark(subtype, "Second", on: page))
            }
        }
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TestData/Output")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = output.appendingPathComponent("turned-marks.pdf")
        XCTAssertTrue(document.write(to: url))
        let saved = try XCTUnwrap(PDFDocument(url: url)?.page(at: 0)?.annotations.first)
        XCTAssertEqual(saved.textLines.map(\.direction), [.up])
    }

    // MARK: Making pages

    private static var documents: [PDFDocument] = []

    /// Two lines of text about the middle of a page, turned anticlockwise.
    private static func page(turned degrees: CGFloat) throws -> PDFPage {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.translateBy(x: 150, y: 150)
        context.rotate(by: degrees * .pi / 180)
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        for (text, y) in [("Centre distance (mm)", 0), ("Second line here", -20)] as [(String, CGFloat)] {
            let string = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: -75, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        documents.append(document) // a page doesn't keep its document
        return try XCTUnwrap(document.page(at: 0))
    }

    private static func mark(_ subtype: PDFAnnotationSubtype, _ text: String, on page: PDFPage) throws -> PDFAnnotation {
        let range = ((page.string ?? "") as NSString).range(of: text)
        let selection = try XCTUnwrap(page.selection(for: range))
        return try XCTUnwrap(AnnotationFactory.markup(subtype, for: selection, color: .systemPink).first).1
    }
}
