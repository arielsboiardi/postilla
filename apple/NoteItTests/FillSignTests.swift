import XCTest
import PalimpsestKit
import PDFKit
import UniformTypeIdentifiers

/// Fill & Sign: its tools and their modes, stamp and signature colours (the presets, one
/// of the user's own, and files saved before custom colours), the date styles, signatures
/// made from a picture or a vector file, and recolouring placed stamps. Pictures and
/// vector files are made here, in a temporary folder.
final class FillSignTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("FillSignTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Tools

    func testSignToolsBelongToFillAndSign() {
        XCTAssertEqual(AnnotationTool.signTools, [.formText, .signature, .date, .check, .cross, .stamp, .image])
        for tool in AnnotationTool.signTools {
            XCTAssertEqual(tool.mode, .sign, "\(tool)")
        }
        XCTAssertEqual(AnnotationTool.text.mode, .annotate)
        // Text and Date make text boxes, in the Text tool's style.
        XCTAssertTrue(AnnotationTool.formText.placesText)
        XCTAssertTrue(AnnotationTool.date.placesText)
        XCTAssertEqual(AnnotationTool.date.styleTool, .text)
        XCTAssertEqual(AnnotationTool.formText.styleTool, .text)
        // The others place stamps; none of them fills in fields with a click.
        for tool: AnnotationTool in [.signature, .check, .cross, .stamp, .image] {
            XCTAssertTrue(tool.placesStamps, "\(tool)")
            XCTAssertFalse(tool.fillsForms, "\(tool)")
        }
        XCTAssertFalse(AnnotationTool.date.fillsForms)
    }

    func testDateStylesWriteTheDateOnly() throws {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 3; parts.day = 7; parts.hour = 15; parts.minute = 42
        let date = try XCTUnwrap(Calendar.current.date(from: parts))
        XCTAssertEqual(DateStyle.iso.string(from: date), "2026-03-07")
        for style in DateStyle.allCases {
            let text = style.string(from: date)
            XCTAssertFalse(text.isEmpty, "\(style)")
            XCTAssertTrue(text.contains("2026") || text.contains("26"), "\(style): \(text)")
            XCTAssertFalse(text.contains("42"), "\(style) has the time: \(text)")
        }
    }

    // MARK: - Colours

    func testPresetColoursSaveByName() throws {
        let stamp = TextStamp(text: "PAID", color: .green, dated: false)
        let json = String(decoding: try JSONEncoder().encode(stamp), as: UTF8.self)
        XCTAssertTrue(json.contains("\"color\":\"green\""), json)
        XCTAssertEqual(try JSONDecoder().decode(TextStamp.self, from: Data(json.utf8)).color, .green)
    }

    func testFilesFromBeforeCustomColoursStillRead() throws {
        // As Stamps.json and Signatures.json were written before.
        let stamp = #"{"id":"6F1C2A3B-0000-4000-8000-000000000001","text":"RECEIVED","color":"navy","dated":true}"#
        let read = try JSONDecoder().decode(TextStamp.self, from: Data(stamp.utf8))
        XCTAssertEqual(read.color, .navy)
        XCTAssertTrue(read.dated)
        let signature = #"{"id":"6F1C2A3B-0000-4000-8000-000000000002","strokes":[],"size":[10,10],"text":"Ada","color":"blue"}"#
        XCTAssertEqual(try JSONDecoder().decode(Signature.self, from: Data(signature.utf8)).color, .blue)
    }

    func testCustomColourRoundTrips() throws {
        let picked = StampColor(PlatformColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        XCTAssertNil(picked.name)
        XCTAssertEqual(picked.title, "Custom")
        XCTAssertEqual(picked.id, "#336699")
        let stamp = TextStamp(text: "LATE", color: picked, dated: false)
        let data = try JSONEncoder().encode(stamp)
        let read = try JSONDecoder().decode(TextStamp.self, from: data)
        XCTAssertEqual(read.color.red, 0.2, accuracy: 0.001)
        XCTAssertEqual(read.color.green, 0.4, accuracy: 0.001)
        XCTAssertEqual(read.color.blue, 0.6, accuracy: 0.001)
        XCTAssertNil(read.color.name)
        // Picked colours are kept as sRGB, whatever space they come in.
        let grey = StampColor(PlatformColor(white: 0.5, alpha: 1))
        XCTAssertEqual(grey.red, grey.green, accuracy: 0.001)
        XCTAssertEqual(grey.green, grey.blue, accuracy: 0.001)
    }

    func testUnknownColourNameReadsAsBlack() throws {
        let stamp = #"{"id":"6F1C2A3B-0000-4000-8000-000000000003","text":"X","color":"mauve","dated":false}"#
        XCTAssertEqual(try JSONDecoder().decode(TextStamp.self, from: Data(stamp.utf8)).color, .black)
    }

    // MARK: - Stamps drawn

    func testMarksAreDrawnInTheirInk() throws {
        let red = PlatformColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        let check = StampAnnotation(content: .mark(.check), bounds: CGRect(x: 0, y: 0, width: 40, height: 40), ink: red)
        XCTAssertTrue(check.isRecolourable)
        let pixels = try render { context in
            StampDrawing.draw(check.content, in: CGRect(x: 0, y: 0, width: 40, height: 40), context: context,
                              ink: check.color)
        }
        XCTAssertGreaterThan(count(pixels, near: (204, 26, 26)), 20)
        XCTAssertEqual(count(pixels, near: (20, 20, 20)), 0)
        // Without one, black.
        let plain = try render { context in
            StampDrawing.draw(.mark(.cross), in: CGRect(x: 0, y: 0, width: 40, height: 40), context: context)
        }
        XCTAssertGreaterThan(count(plain, near: (20, 20, 20)), 20)
    }

    func testImagesKeepTheirColours() throws {
        let image = try XCTUnwrap(makePicture().cgImage(forProposedRect: nil, context: nil, hints: nil))
        let stamp = StampAnnotation(content: .image(image), bounds: CGRect(x: 0, y: 0, width: 60, height: 30))
        XCTAssertFalse(stamp.isRecolourable)
        XCTAssertEqual(StampContent.image(image).inkKey, "image")
        XCTAssertEqual(StampContent.mark(.check).inkKey, "mark")
        XCTAssertEqual(StampContent.standard(.approved).inkKey, "stamp")
    }

    // MARK: - Stamps on turned pages

    /// A stamp on a turned page (90°, 180°, 270°, and its crop box off the media box's
    /// corner) is shown where it is on the page, turned with it, and the saved file shows it
    /// in the same place: where PDFKit draws a Square of its own at the same bounds. PDFKit
    /// (macOS 27.2) gives a subclass's drawing the page's space unturned, which
    /// `StampAnnotation.draw` turns (`AnnotationSpace`); the appearance PDFKit saves from
    /// that drawing is in the stamp's own space. (Made directly, the stamp has no turn of
    /// its own: it turns with its page.) If PDFKit starts turning a subclass's drawing itself, the stamp
    /// shown is turned twice and this fails. What it saved and showed is written to
    /// `TestData/Output`.
    func testStampsOnTurnedPagesShowWhereTheyAreSaved() throws {
        let red = PlatformColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)
        let document = try SaveIntegrityTests.open("export-rotated.pdf")
        // Wider than high and off the page's centre, so a stamp drawn unturned is told apart.
        let bounds = CGRect(x: 170, y: 110, width: 90, height: 40)
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            page.setBounds(CGRect(x: 15, y: 10, width: 270, height: 185), for: .cropBox)
            page.addAnnotation(StampAnnotation(content: .mark(.cross), bounds: bounds, ink: red))
            let square = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
            square.color = PlatformColor(srgbRed: 0.1, green: 0.1, blue: 0.9, alpha: 1)
            page.addAnnotation(square)
        }
        XCTAssertEqual(document.page(at: 1)?.rotation, 90)
        let data = try XCTUnwrap(ReplaceLinks.standardData(of: document))
        try SaveIntegrityTests.write(data, as: "export-rotated with stamps.pdf")
        let saved = try XCTUnwrap(PDFDocument(data: data))
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index)), again = try XCTUnwrap(saved.page(at: index))
            let turn = "\(page.rotation)°"
            let shown = try ink(of: page, as: "export-rotated with stamps, \(turn) shown.png")
            let read = try ink(of: again, as: "export-rotated with stamps, \(turn) saved.png")
            let square = try XCTUnwrap(shown.blue, "\(turn): no square")
            let stamp = try XCTUnwrap(shown.red, "\(turn): the stamp isn't shown on the page")
            let savedStamp = try XCTUnwrap(read.red, "\(turn): the saved stamp isn't shown")
            XCTAssertTrue(square.insetBy(dx: -1, dy: -1).contains(stamp), "\(turn): stamp shown at \(stamp), outside \(square)")
            XCTAssertEqual(stamp.midX, square.midX, accuracy: 2, "\(turn): stamp shown at \(stamp), square at \(square)")
            XCTAssertEqual(stamp.midY, square.midY, accuracy: 2, "\(turn): stamp shown at \(stamp), square at \(square)")
            XCTAssertEqual(read.blue, square, "\(turn): the saved square moved")
            XCTAssertEqual(savedStamp.minX, stamp.minX, accuracy: 1, "\(turn): saved at \(savedStamp), shown at \(stamp)")
            XCTAssertEqual(savedStamp.minY, stamp.minY, accuracy: 1, "\(turn): saved at \(savedStamp), shown at \(stamp)")
            XCTAssertEqual(savedStamp.width, stamp.width, accuracy: 1, "\(turn): saved at \(savedStamp), shown at \(stamp)")
            XCTAssertEqual(savedStamp.height, stamp.height, accuracy: 1, "\(turn): saved at \(savedStamp), shown at \(stamp)")
        }
    }

    /// Where a page as shown (`draw(with: .cropBox)`: turned and cropped) has red ink and
    /// blue ink, in points from the bottom left of the page as shown. Writes the picture
    /// to `TestData/Output` as `name`.
    private func ink(of page: PDFPage, as name: String) throws -> (red: CGRect?, blue: CGRect?) {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let width = Int(turned ? box.height : box.width), height = Int(turned ? box.width : box.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        page.draw(with: .cropBox, to: context)
        let image = try XCTUnwrap(context.makeImage())
        try SaveIntegrityTests.write(try pngData(of: NSImage(cgImage: image, size: .zero)), as: name)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var red: CGRect?, blue: CGRect?
        for row in 0..<height {
            for x in 0..<width {
                let i = (row * width + x) * 4
                let (r, g, b) = (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
                // The first row of the bitmap is the top of the page.
                let pixel = CGRect(x: x, y: height - 1 - row, width: 1, height: 1)
                if r > 180, g < 90, b < 90 { red = red?.union(pixel) ?? pixel }
                if b > 180, r < 90, g < 90 { blue = blue?.union(pixel) ?? pixel }
            }
        }
        return (red, blue)
    }

    /// What the trial setting keeps of a stamp, PDFKit's picture of it in its own space
    /// (`StoreAnnotation.pdfKitPicture`), is the stamp at every turn of its page, not blank.
    func testAStampsPictureIsItsDrawingAtEveryTurn() throws {
        for degrees in [0, 90, 180, 270] {
            let document = try XCTUnwrap(PDFDocument(data: TextBoxTurnTests.blank()))
            let page = try XCTUnwrap(document.page(at: 0))
            page.rotation = degrees
            let stamp = StampAnnotation(content: .mark(.cross), bounds: CGRect(x: 170, y: 110, width: 90, height: 40),
                                        ink: PlatformColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
            page.addAnnotation(stamp)
            let picture = try XCTUnwrap(StoreAnnotation.pdfKitPicture(of: stamp), "\(degrees)°")
            let drawn = try XCTUnwrap(PDFDocument(data: picture)?.page(at: 0), "\(degrees)°")
            let ink = try XCTUnwrap(TextBoxTurnTests.ink(on: drawn), "\(degrees)°: the picture is blank")
            // The cross, a square as high as the stamp, in its middle.
            XCTAssertEqual(ink.midX, 45, accuracy: 2, "\(degrees)°: \(ink)")
            XCTAssertEqual(ink.midY, 20, accuracy: 2, "\(degrees)°: \(ink)")
            XCTAssertGreaterThan(ink.height, 20, "\(degrees)°: \(ink)")
        }
    }

    // MARK: - Signatures from files

    func testPictureBecomesInk() throws {
        let url = folder.appendingPathComponent("signature.png")
        try pngData(of: makePicture()).write(to: url)
        let made = try XCTUnwrap(SignatureArt.make(from: url))
        XCTAssertEqual(made.kind, .mask)
        guard case .mask(let mask) = made.preview else { return XCTFail("not a mask") }
        // Cropped to the ink, the paper left out.
        XCTAssertLessThan(mask.width, 340)
        XCTAssertGreaterThan(mask.width, 280)
        XCTAssertLessThan(mask.height, 160)
        // Its corner is paper (clear); somewhere is solid ink.
        let pixels = try grey(of: mask)
        XCTAssertEqual(pixels[0], 0)
        XCTAssertEqual(pixels.max(), 255)
        // A drawn signature, recolourable.
        let signature = Signature(color: .navy, artFile: "x.mask.png", artKind: .mask)
        XCTAssertTrue(signature.isRecolourable)
    }

    /// A picture signature placed on a page, saved and opened again, still shows its strokes:
    /// ink where the signature is, not a block of ink over its whole box.
    func testSavedPictureSignatureShowsItsStrokes() throws {
        let url = folder.appendingPathComponent("signature.png")
        try pngData(of: makePicture()).write(to: url)
        let made = try XCTUnwrap(SignatureArt.make(from: url))
        let file = UUID().uuidString + ".mask.png"
        try made.data.write(to: folder.appendingPathComponent(file))
        let saved = SignatureArt.folder
        SignatureArt.folder = folder
        defer { SignatureArt.folder = saved }

        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let page = try XCTUnwrap(document.page(at: 0))
        let box = CGRect(x: 100, y: 300, width: 300, height: 120)
        let signature = Signature(color: .blue, artFile: file, artKind: .mask)
        page.addAnnotation(StampAnnotation(content: .signature(signature), bounds: box,
                                           ink: StampColor.blue.platformColor))
        let data = try XCTUnwrap(document.dataRepresentation())
        try data.write(to: folder.appendingPathComponent("picture signature.pdf"))

        // Saved once more, as the next save after opening it does.
        let again = try XCTUnwrap(PDFDocument(data: data)?.dataRepresentation())
        try again.write(to: folder.appendingPathComponent("picture signature, saved again.pdf"))
        // Moved and resized after opening it again, then saved: PDFKit redraws its
        // appearance.
        var changed: [Data] = []
        for change in [CGPoint(x: 10, y: 0), CGPoint(x: 0, y: -20)] {
            let document = try XCTUnwrap(PDFDocument(data: data))
            let stamp = try XCTUnwrap(document.page(at: 0)?.annotations.first)
            stamp.bounds = CGRect(x: box.minX + change.x, y: box.minY, width: box.width, height: box.height + change.y)
            changed.append(try XCTUnwrap(document.dataRepresentation()))
        }
        for saved in [data, again] + changed {
            try checkStrokes(in: saved, box: box)
        }
    }

    private func checkStrokes(in data: Data, box: CGRect) throws {
        let reopened = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        XCTAssertEqual(reopened.annotations.count, 1)
        let width = Int(box.width), height = Int(box.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: -box.minX, y: -box.minY)
        reopened.draw(with: .mediaBox, to: context)
        let bytes = try XCTUnwrap(context.data)
        let rgba = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self),
                                             count: width * height * 4))
        let white = count(rgba, near: (255, 255, 255), tolerance: 10)
        // The strokes are a small part of the box; most of it stays paper.
        XCTAssertGreaterThan(white, width * height / 2, "the signature is drawn as a block")
        XCTAssertGreaterThan(width * height - white, 200, "the signature is not drawn")
    }

    func testVectorFilesStayVectors() throws {
        let svg = folder.appendingPathComponent("signature.svg")
        try Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="80" viewBox="0 0 200 80">
        <path d="M10 60 C 50 0, 90 80, 130 30 S 180 60, 190 20" fill="none" stroke="#0a8a3a" stroke-width="8"/>
        </svg>
        """.utf8).write(to: svg)
        let made = try XCTUnwrap(SignatureArt.make(from: svg))
        XCTAssertEqual(made.kind, .vector)
        XCTAssertTrue(made.data.starts(with: Array("%PDF".utf8)))
        guard case .page(let page) = made.preview else { return XCTFail("not a page") }
        XCTAssertEqual(page.getBoxRect(.mediaBox).width, 200, accuracy: 1)
        XCTAssertEqual(page.getBoxRect(.mediaBox).height, 80, accuracy: 1)
        // A PDF is taken as it is.
        let pdf = folder.appendingPathComponent("signature.pdf")
        try made.data.write(to: pdf)
        XCTAssertEqual(SignatureArt.make(from: pdf)?.kind, .vector)
        // Vectors keep their own colours.
        XCTAssertFalse(Signature(color: .black, artFile: "x.pdf", artKind: .vector).isRecolourable)
    }

    func testUnreadableFilesMakeNoSignature() throws {
        let junk = folder.appendingPathComponent("junk.png")
        try Data("not a picture".utf8).write(to: junk)
        XCTAssertNil(SignatureArt.make(from: junk))
        // A blank page has no ink.
        let blank = NSImage(size: NSSize(width: 200, height: 100))
        blank.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 100).fill()
        blank.unlockFocus()
        let url = folder.appendingPathComponent("blank.png")
        try pngData(of: blank).write(to: url)
        XCTAssertNil(SignatureArt.make(from: url))
    }

    // MARK: - Menu pictures

    /// The pictures in the signature and stamp menus (and the "Sign here" one) show the
    /// signature, in its ink.
    func testMenuPicturesShowTheSignature() throws {
        let drawn = Signature(strokes: [[CGPoint(x: 10, y: 60), CGPoint(x: 60, y: 10), CGPoint(x: 110, y: 60),
                                         CGPoint(x: 160, y: 10)]],
                              size: CGSize(width: 200, height: 80), color: .blue)
        let typed = Signature(text: "Ada Lovelace", fontName: "Helvetica", color: .navy)
        for signature in [drawn, typed] {
            let image = StampDrawing.image(of: .signature(signature), height: 28)
            XCTAssertGreaterThan(image.size.width, 20)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            var inked = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                    inked += 1
                }
            }
            XCTAssertGreaterThan(inked, 20, "\(signature.text ?? "drawn") shows nothing")

            // The "Sign here" menu's (an AppKit menu): already in pixels, sharp on the screen.
            let menuImage = StampDrawing.bitmapImage(of: .signature(signature), height: 28, scale: 2)
            XCTAssertEqual(menuImage.size, image.size)
            let rep = try XCTUnwrap(menuImage.representations.first as? NSBitmapImageRep ?? NSBitmapImageRep(
                cgImage: try XCTUnwrap(menuImage.cgImage(forProposedRect: nil, context: nil, hints: nil))))
            XCTAssertEqual(rep.pixelsHigh, 56)
            var menuInked = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                    menuInked += 1
                }
            }
            XCTAssertGreaterThan(menuInked, 40, "\(signature.text ?? "drawn") shows nothing in the menu")
        }
    }

    // MARK: - Form fields

    /// A list box's chosen row is shown, saved and printed in the light selection grey,
    /// also in Dark Mode: pages are paper, the viewer's page colours come from its filters.
    func testListBoxRowIsDrawnAsOnPaperInDarkMode() throws {
        StickyNoteDrawing.install()
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let list = PDFAnnotation(bounds: CGRect(x: 150, y: 380, width: 150, height: 60), forType: .widget,
                                 withProperties: nil)
        list.widgetFieldType = .choice
        list.isListChoice = true
        list.choices = ["Red", "Green", "Blue", "Yellow"]
        list.fieldName = "colour"
        list.font = NSFont(name: "Helvetica", size: 12)
        list.widgetStringValue = "Blue"
        document.page(at: 0)?.addAnnotation(list)

        var saved: Data?
        var printed: Data?
        var shown: UInt8 = 0
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            saved = ReplaceLinks.standardData(of: document)
            printed = Printing.flattened(document)
            shown = Self.listBand(drawing: { document.page(at: 0)?.draw(with: .mediaBox, to: $0) })
        }
        // Shown: PDFKit draws the field live.
        XCTAssertEqual(Int(shown), 220, accuracy: 4)
        // Saved: the field's appearance stream.
        let appearance = try XCTUnwrap(Self.appearanceStream(of: "colour", in: try XCTUnwrap(saved)))
        XCTAssertTrue(appearance.contains("0.8627451 0.8627451 0.8627451 sc"), appearance)
        XCTAssertFalse(appearance.contains("0.2745098"), appearance)
        // Printed: drawn into the page.
        let page = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: try XCTUnwrap(printed) as CFData)!)?.page(at: 1))
        XCTAssertEqual(Int(Self.listBand(drawing: { $0.drawPDFPage(page) })), 220, accuracy: 4)
    }

    /// A signature field is signed once a signature covers its middle (then it isn't drawn,
    /// and has no tint or "Sign here"); one beside it doesn't count.
    func testSignatureOverAFieldSignsIt() throws {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        let page = try XCTUnwrap(document.page(at: 0))
        let field = PDFAnnotation(bounds: CGRect(x: 150, y: 200, width: 200, height: 50), forType: .widget,
                                  withProperties: nil)
        field.widgetFieldType = .signature
        page.addAnnotation(field)
        XCTAssertFalse(field.isSignedField)
        let signature = Signature(strokes: [[CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 30)]],
                                  size: CGSize(width: 100, height: 40), color: .blue)
        let beside = StampAnnotation(content: .signature(signature), bounds: CGRect(x: 400, y: 205, width: 100, height: 40))
        page.addAnnotation(beside)
        XCTAssertFalse(field.isSignedField)
        page.addAnnotation(StampAnnotation(content: .signature(signature), bounds: CGRect(x: 200, y: 205, width: 100, height: 40)))
        XCTAssertTrue(field.isSignedField)
    }

    /// The red of the list box's chosen row (its third, "Blue"), right of the text, or of
    /// another point of the page, as `draw` draws the page.
    private static func listBand(drawing draw: (CGContext) -> Void,
                                 at point: CGPoint = CGPoint(x: 270, y: 402)) -> UInt8 {
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.translateBy(x: -point.x, y: -point.y)
        draw(context)
        return pixels[0]
    }

    /// The decoded normal appearance stream of a form field on the first page, by name.
    private static func appearanceStream(of field: String, in data: Data) -> String? {
        // The first page through the catalog: a CGPDFPage's dictionary leaves out /Annots.
        var pages: CGPDFDictionaryRef?
        var kids: CGPDFArrayRef?
        var first: CGPDFDictionaryRef?
        // Kept while its dictionaries are read: they belong to it.
        guard let document = CGPDFDocument(CGDataProvider(data: data as CFData)!) else { return nil }
        defer { withExtendedLifetime(document) {} }
        guard let catalog = document.catalog,
              CGPDFDictionaryGetDictionary(catalog, "Pages", &pages), let pages,
              CGPDFDictionaryGetArray(pages, "Kids", &kids), let kids,
              CGPDFArrayGetDictionary(kids, 0, &first), let page = first else { return nil }
        var annotations: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations else { return nil }
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?
            var name: CGPDFStringRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  CGPDFDictionaryGetString(annotation, "T", &name), let name,
                  CGPDFStringCopyTextString(name) as String? == field else { continue }
            var ap: CGPDFDictionaryRef?
            var normal: CGPDFStreamRef?
            guard CGPDFDictionaryGetDictionary(annotation, "AP", &ap), let ap,
                  CGPDFDictionaryGetStream(ap, "N", &normal), let normal else { return nil }
            var format = CGPDFDataFormat.raw
            guard let bytes = CGPDFStreamCopyData(normal, &format) else { return nil }
            return String(decoding: bytes as Data, as: UTF8.self)
        }
        return nil
    }

    // MARK: - Helpers

    /// A photo of a signature: off-white paper, a dark grey scrawl, margins to crop. 600 by
    /// 300 pixels, whatever the screen's scale.
    private func makePicture() -> NSImage {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 300, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(srgbRed: 236 / 255, green: 232 / 255, blue: 224 / 255, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 600, height: 300).fill()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 150, y: 100))
        path.curve(to: NSPoint(x: 320, y: 160), controlPoint1: NSPoint(x: 200, y: 220), controlPoint2: NSPoint(x: 260, y: 60))
        path.curve(to: NSPoint(x: 450, y: 150), controlPoint1: NSPoint(x: 360, y: 210), controlPoint2: NSPoint(x: 420, y: 80))
        path.lineWidth = 9
        path.lineCapStyle = .round
        NSColor(srgbRed: 40 / 255, green: 40 / 255, blue: 50 / 255, alpha: 1).setStroke()
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: 600, height: 300))
        image.addRepresentation(bitmap)
        return image
    }

    private func pngData(of image: NSImage) throws -> Data {
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep
                                   ?? image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    /// RGBA bytes of a 40 × 40 sRGB drawing on white.
    private func render(_ draw: (CGContext) -> Void) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        draw(context)
        let data = try XCTUnwrap(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 40 * 40 * 4))
    }

    private func count(_ rgba: [UInt8], near colour: (Int, Int, Int), tolerance: Int = 40) -> Int {
        var matches = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let red = abs(Int(rgba[i]) - colour.0)
            let green = abs(Int(rgba[i + 1]) - colour.1)
            let blue = abs(Int(rgba[i + 2]) - colour.2)
            if max(red, green, blue) <= tolerance { matches += 1 }
        }
        return matches
    }

    private func grey(of image: CGImage) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: image.width * image.height))
    }
}
