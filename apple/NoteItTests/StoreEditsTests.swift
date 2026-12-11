import Palimpsest
import PalimpsestKit
import PDFKit
import XCTest

/// The trial setting "Edit areas without PDFKit": areas kept by Palimpsest, edited through
/// `EditorState` as the app edits them, and saved with the rest in one update.
final class StoreEditsTests: XCTestCase {
    private final class Session {
        let original: Data
        let store: EditableFile
        let editor: EditorState
        let bridge: FileBridge
        let undo = UndoManager()
        var pdf: PDFDocument { store.pdf }

        init(_ name: String) throws {
            original = try Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent(name))
            store = try EditableFile.noteIt(data: original)
            editor = EditorState(document: store.pdf)
            editor.store = store
            undo.groupsByEvent = false
            editor.undoManager = undo
            bridge = try FileBridge(data: original, document: store.pdf, options: .noteIt, store: store)
            // As the document sets it.
            editor.writePages = { [bridge, pdf = store.pdf] indices in try bridge.pdfData(ofPages: indices, of: pdf) }
        }

        /// One undo step, as one event of the app makes.
        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        func save(as name: String, file: StaticString = #filePath, line: UInt = #line) throws -> FileBridge.Saved {
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertEqual(bridge.unrecordedChanges, [], file: file, line: line)
            XCTAssertEqual(saved.problems, [], "\(name): what a save shouldn't do", file: file, line: line)
            try SaveIntegrityTests.write(saved.data, as: name)
            try bridge.didSave(saved.data, document: pdf)
            return saved
        }

        var areas: [PDFAnnotation] { pdf.page(at: 0)!.annotations.filter { $0.type == "Square" } }
    }

    func testEveryTestDocumentOpensAndSavesUnchanged() throws {
        for name in try SaveIntegrityTests.documents() {
            let session = try Session(name)
            let saved = try session.save(as: "\(SaveIntegrityTests.stem(name)) store unchanged.pdf")
            XCTAssertTrue(saved.incremental, "\(name): \(saved.whyWhole ?? "")")
            XCTAssertEqual(saved.data, session.original, name)
        }
    }

    func testAreasAreEditedUndoneAndSaved() throws {
        let session = try Session("readme-example.pdf")
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        let before = session.areas.count

        session.step { editor.addArea(CGRect(x: 100, y: 200, width: 150, height: 90), on: page) }
        let area = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        let x = area.bounds.minX + 60
        XCTAssertEqual(session.areas.count, before + 1)
        session.step { editor.edit(area, actionName: "Colour") { $0.setColor(.systemGreen) } }
        session.step { editor.edit(area, actionName: "Fill") { $0.setFill(true, opacity: 0.4) } }
        session.step { editor.edit(area, actionName: "Opacity") { $0.setOpacity(0.6) } }
        session.step {
            editor.beginLiveEdit(area)
            for dx in stride(from: 10, through: 60, by: 10) {
                editor.liveEdit(area) { $0.bounds = $0.bounds.offsetBy(dx: 10, dy: 0) }
                _ = dx
            }
            editor.endLiveEdit(actionName: "Move")
        }
        XCTAssertEqual(area.bounds.minX, x, accuracy: 0.01)
        XCTAssertTrue(area.isFilled)
        XCTAssertEqual(area.opacity, 0.6, accuracy: 0.001)
        XCTAssertEqual(area.fillOpacity, 0.4, accuracy: 0.001)

        // Undone entirely: nothing to write.
        for _ in 0..<5 { session.undo.undo() }
        XCTAssertEqual(session.areas.count, before)
        XCTAssertNil(editor.selectedAnnotation)
        XCTAssertEqual(try session.save(as: "readme-example store undone.pdf").data, session.original)

        for _ in 0..<5 { session.undo.redo() }
        let redone = try XCTUnwrap(session.areas.last as? StoreAnnotation)
        XCTAssertEqual(redone.bounds.minX, x, accuracy: 0.01)
        let saved = try session.save(as: "readme-example store edited.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        XCTAssertEqual(saved.data.prefix(session.original.count), session.original)

        // The saved file looks as the document did.
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertLessThan(Self.difference(session.pdf, reread), 0.001)
        // As the app reads it back with PDFKit alone: NoteIt's style, as edited.
        EditorState.readNoteItState(of: reread)
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations.filter { $0.type == "Square" }.last)
        XCTAssertEqual(back.bounds.minX, x, accuracy: 0.01)
        XCTAssertTrue(back.isFilled)
        XCTAssertEqual(back.opacity, 0.6, accuracy: 0.001)
        XCTAssertEqual(back.fillOpacity, 0.4, accuracy: 0.001)
        XCTAssertTrue(PDFAnnotation.sameColor(back.color, .systemGreen))
        // And with the store: the same.
        let again = try EditableFile.noteIt(data: saved.data)
        let standIn = try XCTUnwrap(again.pdf.page(at: 0)?.annotations.filter { $0.type == "Square" }.last)
        XCTAssertEqual(standIn.opacity, 0.6, accuracy: 0.001)
        XCTAssertTrue(PDFAnnotation.sameColor(standIn.color, .systemGreen))

        // Deleted after the save, then undone and saved again.
        session.step { editor.delete(redone) }
        XCTAssertEqual(session.areas.count, before)
        let deleted = try session.save(as: "readme-example store deleted.pdf")
        XCTAssertFalse(PDFDocument(data: deleted.data)!.page(at: 0)!.annotations.contains { $0.type == "Square" && abs($0.bounds.minX - x) < 0.01 })
        session.undo.undo()
        XCTAssertEqual(session.areas.count, before + 1)
        let restored = try session.save(as: "readme-example store restored.pdf")
        XCTAssertTrue(PDFDocument(data: restored.data)!.page(at: 0)!.annotations.contains { $0.type == "Square" && abs($0.bounds.minX - x) < 0.01 })
    }

    /// An area and a note edited together are saved in one update.
    func testAreasAndOtherEditsAreSavedTogether() throws {
        let session = try Session("readme-example.pdf")
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        session.step { session.editor.addArea(CGRect(x: 300, y: 400, width: 80, height: 40), on: page) }
        session.step { session.editor.addNote(at: CGPoint(x: 50, y: 50), on: page) }
        let note = try XCTUnwrap(page.annotations.last { $0.type == "Text" })
        session.step { session.editor.setNote("Next to an area", of: note) }
        let saved = try session.save(as: "readme-example store and note.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        let reread = try XCTUnwrap(PDFDocument(data: saved.data)?.page(at: 0))
        XCTAssertTrue(reread.annotations.contains { $0.type == "Text" && $0.contents == "Next to an area" })
        XCTAssertTrue(reread.annotations.contains { $0.type == "Square" && abs($0.bounds.minX - (300 - $0.lineWidth / 2)) < 1 })
    }

    /// Areas stay with their page when pages are deleted, moved and put back; pages
    /// copied out (a new document of some pages) take them along.
    func testAreasFollowTheirPages() throws {
        let session = try Session("export-marks.pdf")
        let editor = session.editor
        XCTAssertGreaterThan(session.pdf.pageCount, 1)
        let last = try XCTUnwrap(session.pdf.page(at: session.pdf.pageCount - 1))
        session.step { editor.addArea(CGRect(x: 100, y: 200, width: 150, height: 90), on: last) }
        let area = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        session.step { editor.deletePages([0]) }
        session.step { editor.edit(area, actionName: "Colour") { $0.setColor(.systemRed) } }
        XCTAssertTrue(PDFAnnotation.sameColor(area.color, .systemRed))
        let saved = try session.save(as: "export-marks store page deleted.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertEqual(reread.pageCount, session.pdf.pageCount)
        XCTAssertTrue(reread.page(at: reread.pageCount - 1)!.annotations.contains {
            $0.type == "Square" && PDFAnnotation.sameColor($0.color, .systemRed)
        })
        // The page back after the save, and an area on it: on the page.
        session.undo.undo()   // the colour
        session.undo.undo()   // the deletion
        let first = try XCTUnwrap(session.pdf.page(at: 0))
        session.step { editor.addArea(CGRect(x: 50, y: 50, width: 60, height: 60), on: first) }
        let again = try session.save(as: "export-marks store page restored.pdf")
        XCTAssertTrue(again.incremental, again.whyWhole ?? "")
        XCTAssertEqual(again.problems, [])
        let back = try XCTUnwrap(PDFDocument(data: again.data))
        XCTAssertEqual(back.pageCount, session.pdf.pageCount)
        XCTAssertEqual(back.page(at: 0)!.annotations.filter { $0.type == "Square" }.count, 1)
        XCTAssertEqual(back.page(at: back.pageCount - 1)!.annotations.filter { $0.type == "Square" }.count, 1)
        // Pages copied out keep their areas, drawn: written by Palimpsest, they look as
        // on screen, in PDFKit and in MuPDF.
        let copiedData = try XCTUnwrap(editor.pdfData(ofPages: [0]))
        let copied = try XCTUnwrap(PDFDocument(data: copiedData))
        XCTAssertEqual(copied.pageCount, 1)
        XCTAssertEqual(copied.page(at: 0)!.annotations.filter { $0.type == "Square" }.count, 1)
        XCTAssertLessThan(Self.difference(session.pdf, copied), 0.001, "PDFKit")
        let region = try XCTUnwrap(first.annotations.first { $0.type == "Square" }).bounds
        if let muPDF = Self.muPDFDifference(copiedData, screen: session.pdf, in: region) {
            XCTAssertLessThan(muPDF, 0.02, "MuPDF draws the area otherwise than the screen")
        }
    }

    /// Drawings and lines: drawn, restyled, reshaped (a curve made straight and back),
    /// undone, saved; the saved page looks as the screen did, in PDFKit and in MuPDF.
    func testDrawingsAndLinesAreEditedAndSaved() throws {
        let session = try Session("readme-example.pdf")
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        // Below the text (the page is 300 points tall).
        let squiggle = (0..<30).map { CGPoint(x: 80 + Double($0) * 6, y: 50 + sin(Double($0) / 3) * 25) }
        session.step { editor.addInk(points: squiggle, on: page) }
        let ink = try XCTUnwrap(page.annotations.last as? StoreAnnotation)
        XCTAssertEqual(ink.type, "Ink")
        session.step { editor.edit(ink, actionName: "Colour") { $0.setColor(.systemBlue) } }
        session.step { editor.edit(ink, actionName: "Width") { $0.changeLineWidth(5) } }

        session.step { editor.addLine(through: [CGPoint(x: 300, y: 20), CGPoint(x: 360, y: 90), CGPoint(x: 450, y: 40)], on: page) }
        let line = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        XCTAssertTrue(line.isSpline)
        session.step { editor.edit(line, actionName: "Arrows") { AnnotationFactory.setSpline(line.splinePoints!, arrows: .end, of: $0) } }
        // Straight: a Line annotation now, in the file too.
        session.step { editor.edit(line, actionName: "Straighten") { AnnotationFactory.setSpline([CGPoint(x: 300, y: 20), CGPoint(x: 450, y: 40)], of: $0) } }
        XCTAssertEqual(line.type, "Line")
        XCTAssertEqual(session.store.document.object(line.objectID).dictionaryValue?.name("Subtype"), "Line")
        // Undone: a curve again.
        session.undo.undo()
        XCTAssertEqual(line.type, "Ink")
        XCTAssertEqual(line.lineArrows, .end)
        XCTAssertEqual(line.splinePoints?.count, 3)

        // Where the drawings are. MuPDF and PDFKit draw the page's text a little
        // differently: as much as they do there unedited is allowed.
        let region = ink.bounds.union(line.bounds)
        let unedited = try XCTUnwrap(PDFDocument(data: session.original))
        let baseline = Self.muPDFDifference(session.original, screen: unedited, in: region)
        let saved = try session.save(as: "readme-example store ink.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        // The drawings replaced before the save aren't written, nor a colour profile twice.
        XCTAssertEqual(try Self.waste(in: saved.data, after: session.original).unreferenced, [])
        XCTAssertEqual(try Self.waste(in: saved.data, after: session.original).repeated, 0)
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertLessThan(Self.difference(session.pdf, reread), 0.001, "PDFKit")
        if let baseline, let muPDF = Self.muPDFDifference(saved.data, screen: session.pdf, in: region),
           let drawn = Self.muPDFDifference(saved.data, screen: unedited, in: region) {
            print("Where the drawings are: MuPDF against PDFKit \(baseline) unedited, \(muPDF) edited; MuPDF's edit changed \(drawn)")
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
            XCTAssertGreaterThan(drawn, 0.02, "MuPDF doesn't draw them")
        }
        // NoteIt reads the line back as a line it can edit.
        EditorState.readNoteItState(of: reread)
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations.last { $0.isSpline })
        XCTAssertEqual(back.splinePoints?.count, 3)
        XCTAssertEqual(back.lineArrows, .end)
        XCTAssertEqual(back.lineWidth, line.lineWidth)
        let drawing = try XCTUnwrap(reread.page(at: 0)?.annotations.first { $0.type == "Ink" && !$0.isSpline })
        XCTAssertTrue(PDFAnnotation.sameColor(drawing.color, .systemBlue))
        XCTAssertEqual(drawing.lineWidth, 5)

        // Straight, saved: a Line annotation with its arrow.
        session.step { editor.edit(line, actionName: "Straighten") { AnnotationFactory.setSpline([CGPoint(x: 300, y: 20), CGPoint(x: 450, y: 40)], of: $0) } }
        let straight = try session.save(as: "readme-example store line.pdf")
        let lineBack = try XCTUnwrap(PDFDocument(data: straight.data)?.page(at: 0)?.annotations.first { $0.type == "Line" })
        XCTAssertEqual(lineBack.endLineStyle, .openArrow)
        XCTAssertLessThan(Self.difference(session.pdf, PDFDocument(data: straight.data)!), 0.001, "PDFKit")
        if let baseline, let muPDF = Self.muPDFDifference(straight.data, screen: session.pdf, in: region) {
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
        }

        // Undone after the saves: a curve again, then without its arrow, whose drawing
        // the first save left out (it was replaced before) and the undo brings back.
        session.undo.undo()
        session.undo.undo()
        XCTAssertEqual(line.type, "Ink")
        XCTAssertEqual(line.lineArrows, .none)
        let arrowless = try session.save(as: "readme-example store line undone.pdf")
        XCTAssertTrue(arrowless.incremental, arrowless.whyWhole ?? "")
        XCTAssertEqual(arrowless.problems, [])
        XCTAssertEqual(try Self.waste(in: arrowless.data, after: straight.data).unreferenced, [])
        XCTAssertLessThan(Self.difference(session.pdf, PDFDocument(data: arrowless.data)!), 0.001, "PDFKit")
        let arrowlessBack = try XCTUnwrap(PDFDocument(data: arrowless.data))
        EditorState.readNoteItState(of: arrowlessBack)
        let curveBack = try XCTUnwrap(arrowlessBack.page(at: 0)?.annotations.last { $0.isSpline })
        XCTAssertEqual(curveBack.lineArrows, .none)

        // The page copied out as a new file, with a highlight PDFKit keeps: all of it
        // there, drawn as on screen; the line still a line NoteIt edits.
        let highlight = PDFAnnotation(bounds: CGRect(x: 70, y: 200, width: 120, height: 14), forType: .highlight, withProperties: nil)
        highlight.color = .systemYellow
        session.step { editor.add([(page, highlight)], actionName: "Highlight") }
        let copiedData = try XCTUnwrap(editor.pdfData(ofPages: [0]))
        let copied = try XCTUnwrap(PDFDocument(data: copiedData))
        XCTAssertEqual(copied.page(at: 0)?.annotations.compactMap(\.type).sorted(), page.annotations.compactMap(\.type).sorted())
        XCTAssertLessThan(Self.difference(session.pdf, copied), 0.001, "PDFKit")
        if let baseline, let muPDF = Self.muPDFDifference(copiedData, screen: session.pdf, in: region) {
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
        }
        EditorState.readNoteItState(of: copied)
        XCTAssertEqual(copied.page(at: 0)?.annotations.last { $0.isSpline }?.splinePoints?.count, 3)
        try SaveIntegrityTests.write(copiedData, as: "readme-example store pages copied.pdf")
    }

    /// What an update writes that nothing uses: objects nothing the file uses refers to,
    /// and streams with the same bytes as another it adds.
    static func waste(in saved: Data, after original: Data) throws -> (unreferenced: [Int], repeated: Int) {
        let before = Set(try PDFFile(data: original).objectNumbers)
        let document = try Palimpsest.Document(data: saved)
        let added = Set(try PDFFile(data: saved).objectNumbers.filter { !before.contains($0) })
        var reached = Set<Int>()
        var queue: [PDFObject] = document.trailer.map(\.value)
        while let value = queue.popLast() {
            switch value {
            case .reference(let id): if reached.insert(id.number).inserted { queue.append(document.object(id)) }
            case .array(let items): queue += items
            case .dictionary(let d): d.forEach { queue.append($0.value) }
            case .stream(let s): s.dictionary.forEach { queue.append($0.value) }
            default: break
            }
        }
        var seen = Set<Data>(), repeated = 0
        for number in added {
            guard case .stream(let s) = document.object(ObjectID(number, 0)), s.dictionary["Type"]?.nameValue != "XRef" else { continue }
            if !seen.insert(Data(s.encodedData)).inserted { repeated += 1 }
        }
        return (added.subtracting(reached).sorted(), repeated)
    }

    /// The share of page 1's pixels that differ clearly between MuPDF's drawing of `data`
    /// and PDFKit's of `screen`; nil without mutool.
    static func muPDFDifference(_ data: Data, screen: PDFDocument, in region: CGRect) -> Double? {
        guard let mutool = ["/opt/homebrew/bin/mutool", "/usr/local/bin/mutool"].first(where: FileManager.default.isExecutableFile) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("in.pdf"), png = folder.appendingPathComponent("out.png")
        try? data.write(to: pdf)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: mutool)
        process.arguments = ["draw", "-q", "-r", "72", "-c", "rgb", "-o", png.path, pdf.path, "1"]
        try? process.run()
        process.waitUntilExit()
        guard let source = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let page = screen.page(at: 0)!
        let box = page.bounds(for: .mediaBox)
        let (w, h) = (Int(box.width), Int(box.height))
        func pixels(_ draw: (CGContext) -> Void) -> [UInt8] {
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                draw(context)
            }
            return bytes
        }
        let theirs = pixels { $0.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        let ours = pixels { page.draw(with: .mediaBox, to: $0) }
        let r = region.offsetBy(dx: -box.minX, dy: -box.minY).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        var differing = 0
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) {
                let i = ((h - 1 - y) * w + x) * 4
                if (0..<3).contains(where: { abs(Int(ours[i + $0]) - Int(theirs[i + $0])) > 64 }) { differing += 1 }
            }
        }
        return Double(differing) / Double(max(1, r.width * r.height))
    }

    /// The share of page 1's pixels that differ by more than a little, as PDFKit draws them.
    static func difference(_ a: PDFDocument, _ b: PDFDocument) -> Double {
        func render(_ pdf: PDFDocument) -> [UInt8] {
            let page = pdf.page(at: 0)!
            let box = page.bounds(for: .mediaBox)
            let (w, h) = (Int(box.width), Int(box.height))
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                page.draw(with: .mediaBox, to: context)
            }
            return bytes
        }
        let (x, y) = (render(a), render(b))
        guard x.count == y.count else { return 1 }
        var differing = 0
        for i in stride(from: 0, to: x.count, by: 4) where (0..<3).contains(where: { abs(Int(x[i + $0]) - Int(y[i + $0])) > 8 }) {
            differing += 1
        }
        return Double(differing) / Double(x.count / 4)
    }
}
