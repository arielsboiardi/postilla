import XCTest
import PDFKit

/// Saved checkboxes and radio buttons keep a drawing for each state (`ButtonAppearances`):
/// PDFKit alone saves a changed button with one drawing, and then shows a radio button
/// that was turned off as nothing.
///
/// The form is `apple/TestData/buttons.pdf`; the saves go to `apple/TestData/Output`.
final class ButtonAppearancesTests: XCTestCase {

    func testChosenButtonsKeepTheirDrawings() throws {
        let document = try SaveIntegrityTests.open("buttons.pdf")
        let editor = EditorState(document: document)
        editor.pressButton(try Self.button("size", 1, in: document))   // B
        editor.pressButton(try Self.button("agree", 0, in: document))
        // Shown, as the app shows them (PDFKit then draws the changed buttons anew).
        _ = try Self.inkedPixels(of: try XCTUnwrap(document.page(at: 0)), in: CGRect(x: 0, y: 0, width: 612, height: 792))
        let saved = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        try SaveIntegrityTests.write(saved, as: "buttons filled.pdf")
        try Self.check(saved, chosen: "B")

        // A save of that save, after choosing C: the drawings come from the first save.
        let reopened = try XCTUnwrap(PDFDocument(data: saved))
        EditorState(document: reopened).pressButton(try Self.button("size", 2, in: reopened))
        _ = try Self.inkedPixels(of: try XCTUnwrap(reopened.page(at: 0)), in: CGRect(x: 0, y: 0, width: 612, height: 792))
        let again = try XCTUnwrap(ReplaceLinks.standardData(of: reopened))
        try SaveIntegrityTests.write(again, as: "buttons filled twice.pdf")
        try Self.check(again, chosen: "C")
    }

    /// As in the app: the buttons changed in a view, which PDFKit redraws at once (and
    /// in doing so changes its copy of the file), and the file opened from its data.
    func testButtonsChangedInAViewKeepTheirDrawings() throws {
        let data = try Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent("buttons.pdf"))
        let document = try XCTUnwrap(PDFDocument(data: data))
        let editor = EditorState(document: document)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 850), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = PDFView(frame: try XCTUnwrap(window.contentView).bounds)
        window.contentView?.addSubview(view)
        view.document = document
        defer {
            // Off screen first, and nothing left for PDFKit to draw or announce later.
            window.orderOut(nil)
            view.removeFromSuperview()
            NSObject.cancelPreviousPerformRequests(withTarget: view)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        editor.pressButton(try Self.button("size", 1, in: document))   // B
        editor.pressButton(try Self.button("agree", 0, in: document))
        view.needsDisplay = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let saved = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        try SaveIntegrityTests.write(saved, as: "buttons filled in a view.pdf")
        try Self.check(saved, chosen: "B")
    }

    /// The buttons in `data`: each with its form's drawings for on and off, the one chosen
    /// on, the values names, and every radio button drawn by PDFKit once opened again.
    private static func check(_ data: Data, chosen: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let pdf = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
        let widgets = try annotations(of: pdf)
        var radios = 0
        for widget in widgets {
            let name = string(widget, "T") ?? string(parent(widget), "T") ?? ""
            let normal = try XCTUnwrap(dictionary(dictionary(widget, "AP"), "N"), "\(name): /N isn't a dictionary of states",
                                       file: file, line: line)
            let states = keys(of: normal).sorted()
            let state = try XCTUnwrap(self.name(widget, "AS"), file: file, line: line)
            if name == "agree" {
                XCTAssertEqual(states, ["Off", "Yes"], file: file, line: line)
                XCTAssertEqual(state, "Yes", file: file, line: line)
                XCTAssertEqual(self.name(widget, "V"), "Yes", "a button's value is a name", file: file, line: line)
            } else {
                radios += 1
                let own = states.first { $0 != "Off" } ?? ""
                XCTAssertEqual(states.count, 2, "\(own): \(states)", file: file, line: line)
                XCTAssertEqual(state, own == chosen ? own : "Off", "\(own)", file: file, line: line)
                XCTAssertEqual(self.name(parent(widget), "V"), chosen, "a button's value is a name", file: file, line: line)
            }
        }
        XCTAssertEqual(radios, 3, file: file, line: line)

        // Opened again: PDFKit reads the choice back, and draws each radio button's circle.
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        let size = page.annotations.filter { $0.fieldName == "size" }.sorted { $0.bounds.minX < $1.bounds.minX }
        XCTAssertEqual(size.map { $0.buttonWidgetState == .onState }, ["A", "B", "C"].map { $0 == chosen },
                       file: file, line: line)
        XCTAssertEqual(page.annotations.first { $0.fieldName == "agree" }?.buttonWidgetState, .onState,
                       file: file, line: line)
        for button in size {
            XCTAssertGreaterThan(try inkedPixels(of: page, in: button.bounds), 20,
                                 "radio button at \(button.bounds.minX) drawn as nothing", file: file, line: line)
        }
    }

    /// The dark pixels PDFKit draws in `box` of `page`, at 4×.
    private static func inkedPixels(of page: PDFPage, in box: CGRect) throws -> Int {
        let scale: CGFloat = 4
        let width = Int(box.width * scale), height = Int(box.height * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        page.draw(with: .mediaBox, to: context)
        let pixels = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height)
        return pixels.filter { $0 < 128 }.count
    }

    private static func button(_ field: String, _ index: Int, in document: PDFDocument) throws -> PDFAnnotation {
        let buttons = try XCTUnwrap(document.page(at: 0)).annotations.filter { $0.fieldName == field }
        return try XCTUnwrap(buttons.sorted { $0.bounds.minX < $1.bounds.minX }.dropFirst(index).first)
    }

    // MARK: Reading the saved file

    /// Page 1's widgets. (A page's own dictionary lacks /Annots: read through the catalog.)
    private static func annotations(of pdf: CGPDFDocument) throws -> [CGPDFDictionaryRef] {
        let pages = try XCTUnwrap(dictionary(pdf.catalog, "Pages"))
        var kids: CGPDFArrayRef?, page: CGPDFDictionaryRef?, annots: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(pages, "Kids", &kids))
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(kids), 0, &page))
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(page), "Annots", &annots))
        let array = try XCTUnwrap(annots)
        return (0..<CGPDFArrayGetCount(array)).compactMap { i in
            var widget: CGPDFDictionaryRef?
            return CGPDFArrayGetDictionary(array, i, &widget) ? widget : nil
        }
    }

    private static func dictionary(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        guard let dictionary, CGPDFDictionaryGetDictionary(dictionary, key, &value) else { return nil }
        return value
    }

    private static func parent(_ widget: CGPDFDictionaryRef) -> CGPDFDictionaryRef? { dictionary(widget, "Parent") }

    private static func name(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard let dictionary, CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    private static func string(_ dictionary: CGPDFDictionaryRef?, _ key: String) -> String? {
        var value: CGPDFStringRef?
        guard let dictionary, CGPDFDictionaryGetString(dictionary, key, &value), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }

    /// The keys of a dictionary whose values are streams.
    private static func keys(of dictionary: CGPDFDictionaryRef) -> [String] {
        var keys: [String] = []
        CGPDFDictionaryApplyBlock(dictionary, { key, value, _ in
            if CGPDFObjectGetType(value) == .stream { keys.append(String(cString: key)) }
            return true
        }, nil)
        return keys
    }
}
