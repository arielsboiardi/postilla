import Palimpsest
import PDFKit
import XCTest

/// What PDFKit does that Postilla works around, each checked as PDFKit does it now (macOS
/// 27.2). A test here failing means PDFKit changed: the workaround it names may no longer
/// be needed, or may now do harm. Check it, then change the test to what PDFKit does.
final class PDFKitQuirksTests: XCTestCase {

    private func document(_ name: String) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent(name))))
    }

    /// A new text box in a document opened from data is saved with its /DA as a name
    /// (`/Helvetica-Bold#2014#20Tf…`), which readers can't read: its font is lost.
    /// Worked around by `FileBridge.writeTextBoxFonts`.
    func testANewTextBoxsFontIsSavedAsAName() throws {
        let pdf = try document("readme-example.pdf")
        let box = PDFAnnotation(bounds: CGRect(x: 60, y: 60, width: 80, height: 24), forType: .freeText, withProperties: nil)
        box.font = NSFont(name: "Helvetica-Bold", size: 14)
        box.contents = "Box"
        pdf.page(at: 0)!.addAnnotation(box)
        let saved = try Palimpsest.Document(data: try XCTUnwrap(pdf.dataRepresentation()))
        let da = try saved.page(at: 0).annotations.last { $0.subtype == "FreeText" }?.dictionary["DA"]
        XCTAssertNotNil(da?.nameValue, "PDFKit now saves a new text box's /DA as \(String(describing: da)): FileBridge.writeTextBoxFonts may be unneeded")
    }

    /// Once a page moves, PDFKit gives every link that goes to a named destination (as
    /// LaTeX writes them) a page reference, as /Dest and in /A: saved, those links have
    /// both, which ISO 32000 forbids (12.5.6.5), and the names are lost. Worked around by
    /// never taking a link's /A or /Dest for an edit (`FileBridge.Options.postilla`).
    func testMovingAPageGivesLinksADestination() throws {
        let pdf = try document("beamer.pdf")
        let editor = EditorState(document: pdf)
        _ = editor.movePages([pdf.pageCount - 1], to: 0)
        let saved = try Palimpsest.Document(data: try XCTUnwrap(pdf.dataRepresentation()))
        let links = try (0..<saved.pageCount).flatMap { try saved.page(at: $0).annotations.filter { $0.subtype == "Link" } }
        XCTAssertTrue(links.contains { $0.dictionary["A"] != nil && $0.dictionary["Dest"] != nil },
                      "PDFKit no longer gives links both /A and /Dest when pages move: the bridge's ignored link changes may be unneeded")
    }

    /// A subclass's drawing (`draw(with:in:)`) is given the page's space as it is: not
    /// turned and cropped as the page is shown, as PDFKit does for its own annotations.
    /// Worked around in `StoreAnnotation.draw` and, for Postilla's own drawings (stamps,
    /// notes' post-its, squiggly underlines, carets), in `AnnotationSpace`.
    func testASubclassDrawsInThePagesSpaceUnturned() throws {
        final class Red: PDFAnnotation {
            override func draw(with box: PDFDisplayBox, in context: CGContext) {
                context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
                context.fill(bounds)
            }
        }
        let pdf = try document("export-marks.pdf")
        let page = try XCTUnwrap(pdf.page(at: 0))
        page.rotation = 90
        page.addAnnotation(Red(bounds: CGRect(x: 40, y: 40, width: 50, height: 30), forType: .square, withProperties: nil))
        let box = page.bounds(for: .cropBox)
        let (w, h) = (Int(box.height), Int(box.width))   // turned
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            page.draw(with: .cropBox, to: context)
        }
        // Unturned, the rectangle is 50 wide at x 40 (from the left), 30 high at y 40
        // (from the bottom); turned it would be 30 wide.
        func isRed(_ x: Int, _ y: Int) -> Bool {
            let i = ((h - 1 - y) * w + x) * 4
            return bytes[i] > 200 && bytes[i + 1] < 60 && bytes[i + 2] < 60
        }
        XCTAssertTrue(isRed(85, 55), "PDFKit now turns a subclass's drawing with its page: StoreAnnotation.draw and AnnotationSpace turn it twice")
    }

    /// A note (Text annotation) smaller than 24 points is read as 24 points, keeping its
    /// top-left corner. Postilla's notes are 24 points (`AnnotationFactory.note`), so they
    /// look the same once their file is opened again; were PDFKit to stop, they could be
    /// any size.
    func testSmallNotesAreReadAs24Points() throws {
        let pdf = try document("readme-example.pdf")
        let note = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 22, height: 22), forType: .text, withProperties: nil)
        pdf.page(at: 0)!.addAnnotation(note)
        let reread = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(pdf.dataRepresentation())))
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations.last { $0.type == "Text" })
        XCTAssertEqual(back.bounds.size, CGSize(width: 24, height: 24),
                       "PDFKit now reads small notes at their size: AnnotationFactory.note's notes needn't be 24 points")
    }
}
