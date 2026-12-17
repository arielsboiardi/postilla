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

        convenience init(_ name: String) throws {
            try self.init(data: Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent(name)))
        }

        /// A file opened from its bytes (one saved earlier: reopened).
        init(data: Data) throws {
            original = data
            store = try EditableFile.postilla(data: original)
            editor = EditorState(document: store.pdf)
            editor.store = store
            undo.groupsByEvent = false
            editor.undoManager = undo
            bridge = try FileBridge(data: original, document: store.pdf, options: .postilla, store: store)
            // As the document sets it.
            editor.writePages = { [bridge, pdf = store.pdf] indices in try bridge.pdfData(ofPages: indices, of: pdf) }
        }

        /// One undo step, as one event of the app makes.
        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        /// One undo step that returns what it made.
        func step2<T>(_ body: () -> T) -> T {
            undo.beginUndoGrouping()
            defer { undo.endUndoGrouping() }
            return body()
        }

        func save(as name: String, file: StaticString = #filePath, line: UInt = #line) throws -> FileBridge.Saved {
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertEqual(bridge.unrecordedChanges, [], file: file, line: line)
            XCTAssertNil(bridge.savedThroughCopy, "\(name): saved from the store alone", file: file, line: line)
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
        session.step { editor.edit(area, actionName: "Colour", .color(.systemGreen)) }
        session.step { editor.edit(area, actionName: "Fill", .fill(true, opacity: 0.4, color: nil)) }
        session.step { editor.edit(area, actionName: "Opacity", .opacity(0.6)) }
        session.step {
            editor.beginLiveEdit(area)
            for dx in stride(from: 10, through: 60, by: 10) {
                editor.liveEdit(area, .bounds(area.bounds.offsetBy(dx: 10, dy: 0)))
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
        // As the app reads it back with PDFKit alone: Postilla's style, as edited.
        EditorState.readAppState(of: reread)
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations.filter { $0.type == "Square" }.last)
        XCTAssertEqual(back.bounds.minX, x, accuracy: 0.01)
        XCTAssertTrue(back.isFilled)
        XCTAssertEqual(back.opacity, 0.6, accuracy: 0.001)
        XCTAssertEqual(back.fillOpacity, 0.4, accuracy: 0.001)
        XCTAssertTrue(PDFAnnotation.sameColor(back.color, .systemGreen))
        // And with the store: the same.
        let again = try EditableFile.postilla(data: saved.data)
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
        session.step { editor.edit(area, actionName: "Colour", .color(.systemRed)) }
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
        session.step { editor.edit(ink, actionName: "Colour", .color(.systemBlue)) }
        session.step { editor.edit(ink, actionName: "Width", .width(5)) }

        session.step { editor.addLine(through: [CGPoint(x: 300, y: 20), CGPoint(x: 360, y: 90), CGPoint(x: 450, y: 40)], on: page) }
        let line = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        XCTAssertTrue(line.isSpline)
        session.step { editor.edit(line, actionName: "Arrows", .line(line.splinePoints!, arrows: .end)) }
        // Straight: a Line annotation now, in the file too.
        session.step { editor.edit(line, actionName: "Straighten", .line([CGPoint(x: 300, y: 20), CGPoint(x: 450, y: 40)], arrows: nil)) }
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
        // Postilla reads the line back as a line it can edit.
        EditorState.readAppState(of: reread)
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations.last { $0.isSpline })
        XCTAssertEqual(back.splinePoints?.count, 3)
        XCTAssertEqual(back.lineArrows, .end)
        XCTAssertEqual(back.lineWidth, line.lineWidth)
        let drawing = try XCTUnwrap(reread.page(at: 0)?.annotations.first { $0.type == "Ink" && !$0.isSpline })
        XCTAssertTrue(PDFAnnotation.sameColor(drawing.color, .systemBlue))
        XCTAssertEqual(drawing.lineWidth, 5)

        // Straight, saved: a Line annotation with its arrow.
        session.step { editor.edit(line, actionName: "Straighten", .line([CGPoint(x: 300, y: 20), CGPoint(x: 450, y: 40)], arrows: nil)) }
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
        EditorState.readAppState(of: arrowlessBack)
        let curveBack = try XCTUnwrap(arrowlessBack.page(at: 0)?.annotations.last { $0.isSpline })
        XCTAssertEqual(curveBack.lineArrows, .none)

        // The page copied out as a new file, with a highlight PDFKit keeps: all of it
        // there, drawn as on screen; the line still a line Postilla edits.
        let highlight = PDFAnnotation(bounds: CGRect(x: 70, y: 200, width: 120, height: 14), forType: .highlight, withProperties: nil)
        highlight.color = .systemYellow
        session.step { editor.add([(page, highlight)], actionName: "Highlight") }
        let copiedData = try XCTUnwrap(editor.pdfData(ofPages: [0]))
        let copied = try XCTUnwrap(PDFDocument(data: copiedData))
        // (Less the popup PDFKit makes up for a note it reads, which the screen's note, a
        // stand-in, doesn't have.)
        XCTAssertEqual(copied.page(at: 0)?.annotations.compactMap(\.type).filter { $0 != "Popup" }.sorted(),
                       page.annotations.compactMap(\.type).filter { $0 != "Popup" }.sorted())
        XCTAssertLessThan(Self.difference(session.pdf, copied), 0.001, "PDFKit")
        if let baseline, let muPDF = Self.muPDFDifference(copiedData, screen: session.pdf, in: region) {
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
        }
        EditorState.readAppState(of: copied)
        XCTAssertEqual(copied.page(at: 0)?.annotations.last { $0.isSpline }?.splinePoints?.count, 3)
        try SaveIntegrityTests.write(copiedData, as: "readme-example store pages copied.pdf")
    }

    func testHighlightsAndUnderlinesAreEditedAndSaved() throws {
        let session = try Session("readme-example.pdf")
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        // Text on one line of the page (as PDFKit finds it), from x to x.
        // "scholarly communication…", clear of the file's own marks.
        let lineY = 192.0
        func selection(_ from: Double, _ to: Double) -> PDFSelection {
            page.selection(from: CGPoint(x: from, y: lineY), to: CGPoint(x: to, y: lineY))!
        }
        func marks(_ type: String) -> [StoreAnnotation] {
            page.annotations.compactMap { $0 as? StoreAnnotation }.filter { $0.type == type }
        }
        let before = Set(page.annotations.map(ObjectIdentifier.init))
        func added(_ type: String) -> [StoreAnnotation] { marks(type).filter { !before.contains(ObjectIdentifier($0)) } }

        // A highlight, then one that overlaps it: they join, as with PDFKit's.
        session.step { editor.applyMarkup(.highlight, subtype: .highlight, to: selection(100, 150)) }
        let highlight = try XCTUnwrap(added("Highlight").first)
        let shortWidth = highlight.bounds.width
        session.step { editor.applyMarkup(.highlight, subtype: .highlight, to: selection(130, 200)) }
        XCTAssertEqual(added("Highlight").count, 1)
        XCTAssertGreaterThan(highlight.bounds.width, shortWidth)
        // The file's keys: quad points in page space for each line, no border.
        let d = try XCTUnwrap(session.store.document.object(highlight.objectID).dictionaryValue)
        XCTAssertEqual(d["QuadPoints"]?.arrayValue?.count, highlight.lineRects.count * 8)
        let quads = d["QuadPoints"]?.arrayValue?.compactMap(\.numberValue) ?? []
        XCTAssertEqual(quads.first ?? 0, Double(highlight.lineRects[0].minX), accuracy: 0.01)
        XCTAssertNil(d["BS"])
        XCTAssertNotNil(d["AP"])

        session.step { editor.edit(highlight, actionName: "Colour", .color(.systemGreen)) }
        session.step { editor.setNote("Check this", of: highlight) }
        session.step { editor.applyMarkup(.underline, subtype: .underline, to: selection(100, 150)) }
        session.step { editor.applyMarkup(.underline, subtype: .squiggly, to: selection(160, 200)) }
        XCTAssertEqual(added("Underline").count, 1)
        XCTAssertEqual(added("Squiggly").count, 1)
        // Undone and redone: the same marks.
        session.undo.undo()
        XCTAssertEqual(added("Squiggly").count, 0)
        session.undo.redo()
        XCTAssertEqual(added("Squiggly").count, 1)

        let region = (added("Underline") + added("Squiggly")).map(\.bounds).reduce(highlight.bounds) { $0.union($1) }.insetBy(dx: -2, dy: -2)
        let unedited = try XCTUnwrap(PDFDocument(data: session.original))
        let baseline = Self.muPDFDifference(session.original, screen: unedited, in: region)
        let saved = try session.save(as: "readme-example store markup.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(try Self.waste(in: saved.data, after: session.original).unreferenced, [])
        XCTAssertEqual(try Self.waste(in: saved.data, after: session.original).repeated, 0)
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertLessThan(Self.difference(session.pdf, reread), 0.001, "PDFKit")
        if let baseline, let muPDF = Self.muPDFDifference(saved.data, screen: session.pdf, in: region),
           let drawn = Self.muPDFDifference(saved.data, screen: unedited, in: region) {
            print("Where the marks are: MuPDF against PDFKit \(baseline) unedited, \(muPDF) edited; MuPDF's edit changed \(drawn)")
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
            XCTAssertGreaterThan(drawn, 0.01, "MuPDF doesn't draw them")
        }
        // Read back as Postilla reads a file: the marks, their lines, colour and note.
        EditorState.readAppState(of: reread)
        func near(_ a: PDFAnnotation) -> Bool { abs(a.bounds.minX - highlight.bounds.minX) < 0.5 && abs(a.bounds.minY - highlight.bounds.minY) < 0.5 }
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations.first { $0.type == "Highlight" && near($0) })
        XCTAssertEqual(back.contents, "Check this")
        XCTAssertTrue(PDFAnnotation.sameColor(back.color, .systemGreen))
        XCTAssertEqual(back.lineRects.count, highlight.lineRects.count)
        for (a, b) in zip(back.lineRects, highlight.lineRects) {
            XCTAssertEqual(a.minX, b.minX, accuracy: 0.01)
            XCTAssertEqual(a.maxY, b.maxY, accuracy: 0.01)
        }
        XCTAssertNotNil(reread.page(at: 0)?.annotations.first { $0.type == "Squiggly" })

        // The note undone after the save: the next save writes the highlight without it.
        session.undo.undo() // squiggly
        session.undo.undo() // underline
        session.undo.undo() // note
        XCTAssertNil(highlight.contents)
        let undone = try session.save(as: "readme-example store markup undone.pdf")
        XCTAssertTrue(undone.incremental, undone.whyWhole ?? "")
        let undoneBack = try XCTUnwrap(PDFDocument(data: undone.data)?.page(at: 0)?.annotations)
        XCTAssertNil(undoneBack.first { $0.type == "Highlight" && near($0) }?.contents)
        XCTAssertNotNil(undoneBack.first { $0.type == "Highlight" && near($0) })
        XCTAssertEqual(undoneBack.filter { $0.type == "Underline" }.count, unedited.page(at: 0)!.annotations.filter { $0.type == "Underline" }.count)
        XCTAssertLessThan(Self.difference(session.pdf, PDFDocument(data: undone.data)!), 0.001, "PDFKit")
    }

    /// A highlight another app wrote without an appearance (12.5.5 allows it) is shown,
    /// drawn from its keys, and an edit gives it one.
    /// Replace marks (a strikeout and its caret, linked by /IRT) and Insert carets.
    func testReplaceAndInsertMarksAreEditedAndSaved() throws {
        let session = try Session("readme-example.pdf")
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        let document = { session.store.document }
        func dictionary(_ a: PDFAnnotation) throws -> PDFDictionary {
            try XCTUnwrap(document().object(try XCTUnwrap(a as? StoreAnnotation).objectID).dictionaryValue)
        }
        func irt(_ strike: PDFAnnotation) throws -> ObjectID? {
            if case .reference(let id)? = try dictionary(strike)["IRT"] { return id }
            return nil
        }

        // The file's Replace marks are stand-ins, paired as PDFKit's are.
        let fileCarets = page.annotations.filter { $0.isReplaceCaret }
        XCTAssertFalse(fileCarets.isEmpty)
        for caret in fileCarets {
            XCTAssertTrue(caret is StoreAnnotation)
            let strike = try XCTUnwrap(caret.replacedText, "a file caret without its strikeout")
            XCTAssertTrue(strike is StoreAnnotation)
            XCTAssertEqual(try irt(strike), (caret as? StoreAnnotation)?.objectID)
        }
        let unchanged = try dictionary(fileCarets[0].replacedText!)

        // A new Replace: its caret selected, its note the new text.
        let lineY = 135.0
        let selection = try XCTUnwrap(page.selection(from: CGPoint(x: 100, y: lineY), to: CGPoint(x: 150, y: lineY)))
        session.step { editor.replaceText(selection) }
        let caret = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        XCTAssertTrue(caret.isReplaceCaret)
        XCTAssertIdentical(editor.noteEditingAnnotation, caret)
        session.step { editor.setNote("new words", of: caret) }
        let strike = try XCTUnwrap(caret.replacedText as? StoreAnnotation)
        XCTAssertEqual(try irt(strike), caret.objectID)
        XCTAssertEqual(try dictionary(strike).name("RT"), "Group")
        XCTAssertEqual(try dictionary(strike).name("IT"), "StrikeOutTextEdit")
        XCTAssertEqual(try dictionary(caret).name("IT"), "Replace")
        XCTAssertEqual(try dictionary(caret)["NM"]?.textValue, caret.annotationName)
        XCTAssertEqual(try dictionary(caret)["Contents"]?.textValue, "new words")
        XCTAssertNotNil(try dictionary(caret)["AP"])

        // An Insert caret.
        session.step { _ = editor.insertText(at: CGPoint(x: 200, y: lineY), on: page) }
        let insert = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        XCTAssertTrue(insert.isCaret && !insert.isReplaceCaret)
        session.step { editor.setNote("inserted", of: insert) }
        XCTAssertNil(try dictionary(insert)["IT"])

        // Recoloured, both halves; the link stays.
        session.step {
            for member in [caret, strike] as [PDFAnnotation] { editor.edit(member, actionName: "Colour", .color(.systemPurple)) }
        }
        XCTAssertEqual(try irt(strike), caret.objectID)
        // A file mark deleted, both halves; undone, both back and paired.
        let fileCaret = fileCarets[0]
        session.step { editor.delete(fileCaret) }
        XCTAssertFalse(page.annotations.contains { $0.annotationName == fileCaret.annotationName })
        session.undo.undo()
        let back = try XCTUnwrap(page.annotations.first { $0.isCaret && $0.annotationName == fileCaret.annotationName })
        XCTAssertNotNil(back.replacedText)
        XCTAssertEqual(try dictionary(try XCTUnwrap(back.replacedText)), unchanged)

        let saved = try session.save(as: "readme-example store replace.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(try Self.waste(in: saved.data, after: session.original).unreferenced, [])
        for marker in [ReplaceLinks.caretMarker, ReplaceLinks.strikeMarker] {
            XCTAssertNil(saved.data.range(of: Data(marker.dropFirst().utf8)), "\(marker) reached the file")
        }
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertLessThan(Self.difference(session.pdf, reread), 0.001, "PDFKit")
        // Read back as Postilla reads a file: the new mark paired, with its note.
        EditorState.readAppState(of: reread)
        ReplaceLinks.linkPairs(in: reread)
        let readPage = try XCTUnwrap(reread.page(at: 0))
        let newCaret = try XCTUnwrap(readPage.annotations.first { $0.isCaret && $0.contents == "new words" })
        XCTAssertTrue(newCaret.isReplaceCaret)
        XCTAssertNotNil(newCaret.replacedText)
        XCTAssertTrue(PDFAnnotation.sameColor(try XCTUnwrap(newCaret.replacedText).color, .systemPurple))
        XCTAssertNotNil(readPage.annotations.first { $0.isCaret && $0.contents == "inserted" && !$0.isReplaceCaret })
        XCTAssertEqual(readPage.annotations.filter(\.isReplaceCaret).count, fileCarets.count + 1)
        let unedited = try XCTUnwrap(PDFDocument(data: session.original))
        let region = [caret, strike, insert].map(\.bounds).reduce(caret.bounds) { $0.union($1) }.insetBy(dx: -2, dy: -2)
        if let baseline = Self.muPDFDifference(session.original, screen: unedited, in: region),
           let muPDF = Self.muPDFDifference(saved.data, screen: session.pdf, in: region),
           let drawn = Self.muPDFDifference(saved.data, screen: unedited, in: region) {
            print("Where the Replace marks are: MuPDF against PDFKit \(baseline) unedited, \(muPDF) edited; MuPDF's edit changed \(drawn)")
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
            XCTAssertGreaterThan(drawn, 0.01, "MuPDF doesn't draw them")
        }
    }

    /// On a turned page: drawings and lines from the file moved, and new ones, are saved
    /// as drawn. (PDFKit turns most annotations' drawings by their page's turn; drawn so
    /// for their appearance, they came out turned, beyond their own box and cut off.)
    func testDrawingsOnATurnedPageAreSavedAsDrawn() throws {
        // A curve drawn and saved, and the file opened again.
        let first = try Session("readme-example.pdf")
        let firstPage = try XCTUnwrap(first.pdf.page(at: 0))
        let squiggle = (0..<30).map { CGPoint(x: 80 + Double($0) * 6, y: 50 + sin(Double($0) / 3) * 25) }
        first.step { first.editor.addLine(through: Array(squiggle.enumerated().filter { $0.offset % 5 == 0 }.map(\.element)), closed: true, on: firstPage) }
        let session = try Session(data: try first.save(as: "readme-example store curve.pdf").data)
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        session.step { editor.rotatePages([0], by: 90) }
        XCTAssertEqual(page.rotation, 90)
        let fileInk = try XCTUnwrap(page.annotations.first { $0.type == "Ink" } as? StoreAnnotation)
        XCTAssertTrue(fileInk.isSpline)
        session.step { editor.edit(fileInk, actionName: "Move", .bounds(fileInk.bounds.offsetBy(dx: 15, dy: -10))) }
        session.step { editor.addLine(through: [CGPoint(x: 300, y: 20), CGPoint(x: 360, y: 90), CGPoint(x: 450, y: 40)], on: page) }
        let line = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        session.step { editor.edit(line, actionName: "Move", .bounds(line.bounds.offsetBy(dx: -20, dy: 5))) }
        session.step { editor.addArea(CGRect(x: 100, y: 30, width: 60, height: 40), on: page) }

        let saved = try session.save(as: "readme-example store turned page.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertEqual(reread.page(at: 0)?.rotation, 90)
        XCTAssertLessThan(Self.difference(session.pdf, reread), 0.001, "PDFKit")
        // Each drawing is drawn unturned, in the page's space (its turn is the page's).
        for annotation in [fileInk, line] {
            let d = try XCTUnwrap(session.store.document.object(annotation.objectID).dictionaryValue)
            let drawing = try XCTUnwrap(d["AP"]?.dictionaryValue?.reference("N"))
            let content = String(decoding: try XCTUnwrap(session.store.document.object(drawing).streamValue).decodedData(), as: UTF8.self)
            XCTAssertFalse(content.contains("0 -1 1 0 "), "\(annotation.type ?? "") drawn turned")
        }
        let region = fileInk.bounds.union(line.bounds).insetBy(dx: -4, dy: -4)
        let unedited = try XCTUnwrap(PDFDocument(data: session.original))
        if let baseline = Self.muPDFDifference(session.original, screen: unedited, in: region),
           let muPDF = Self.muPDFDifference(saved.data, screen: session.pdf, in: region) {
            print("Where the drawings on the turned page are: MuPDF against PDFKit \(baseline) unedited, \(muPDF) edited")
        }
    }

    /// A point of a line dragged: the line is drawn as it changes, not only once the drag
    /// ends (a stand-in draws its file's drawing, made when the change is).
    func testALineFollowsItsPointWhileDragged() throws {
        let first = try Session("readme-example.pdf")
        let firstPage = try XCTUnwrap(first.pdf.page(at: 0))
        first.step { first.editor.addLine(through: [CGPoint(x: 80, y: 40), CGPoint(x: 150, y: 90), CGPoint(x: 230, y: 30)], on: firstPage) }
        let session = try Session(data: try first.save(as: "readme-example store line to drag.pdf").data)
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        let line = try XCTUnwrap(page.annotations.first { $0.isSpline } as? StoreAnnotation)
        var points = try XCTUnwrap(line.splinePoints)
        let pageBox = page.bounds(for: .mediaBox)
        func picture() -> [UInt8] {
            let (w, h) = (Int(pageBox.width), Int(pageBox.height))
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                line.draw(with: .mediaBox, in: context)
            }
            return bytes
        }
        func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
            stride(from: 0, to: a.count, by: 4).filter { i in (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > 60 } }.count
        }
        let before = picture()
        points[1] = CGPoint(x: 150, y: 20)   // the middle point pulled down
        session.editor.beginLiveEdit(line)
        session.editor.liveEdit(line, .line(points, arrows: nil))
        let dragging = picture()
        session.step { session.editor.endLiveEdit(actionName: "Move Point") }
        XCTAssertFalse(line.isBeingEdited)
        let made = picture()
        XCTAssertGreaterThan(differing(before, made), 200, "the line didn't change")
        // While dragged, it's drawn as it is once the change is made.
        XCTAssertLessThan(differing(dragging, made), differing(before, made) / 10, "the line didn't follow its point")
    }

    /// A highlight another app gave a popup (Acrobat gives one to markup it edits): saved
    /// again and again, nothing PDFKit's copy writes for the popup is taken. (A popup it
    /// wrote whose parent isn't on the page was taken as new, with that parent, which no
    /// page lists; the next save was refused, the file no longer matching the page.)
    func testAPopupAnotherAppGaveAHighlightDoesntStopSaves() throws {
        let readme = try Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent("readme-example.pdf"))
        let doc = try Palimpsest.Document(data: readme)
        let pageID = try doc.pageIDs[0]
        let filePage = Palimpsest.Page(document: doc, id: pageID)
        let highlightID = try XCTUnwrap(try filePage.annotationIDs.first { doc.object($0).dictionaryValue?.name("Subtype") == "Highlight" })
        var highlight = try XCTUnwrap(doc.object(highlightID).dictionaryValue)
        let rect = try XCTUnwrap(highlight["Rect"]?.rectValue)
        let popupID = try filePage.addAnnotation(["Type": .name("Annot"), "Subtype": .name("Popup"), "Parent": .reference(highlightID),
                                                  "Open": .bool(false), "F": .integer(28),
                                                  "Rect": .rect(CGRect(x: rect.maxX, y: rect.minY - 90, width: 180, height: 90))])
        highlight["Popup"] = .reference(popupID)
        doc.set(highlightID, to: .dictionary(highlight))
        let withPopup = try doc.savedData()

        let session = try Session(data: withPopup)
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        let shown = try XCTUnwrap(page.annotations.first { $0.type == "Highlight" } as? StoreAnnotation)
        var last = withPopup
        for step in 1...3 {
            session.step { session.editor.edit(shown, actionName: "Colour", .color(step % 2 == 0 ? .systemYellow : .systemGreen)) }
            session.step { session.editor.addArea(CGRect(x: 60 + Double(step) * 50, y: 20, width: 40, height: 25), on: page) }
            let saved = try session.save(as: "readme-example store popup \(step).pdf")
            XCTAssertTrue(saved.incremental, "save \(step): \(saved.whyWhole ?? "")")
            XCTAssertEqual(saved.problems, [], "save \(step)")
            XCTAssertEqual(try Self.waste(in: saved.data, after: last).unreferenced, [], "save \(step)")
            last = saved.data
        }
        // The popup is still the highlight's, and the only one.
        let file = try Palimpsest.Document(data: last)
        let ids = try Palimpsest.Page(document: file, id: try file.pageIDs[0]).annotationIDs
        let popups = ids.filter { file.object($0).dictionaryValue?.name("Subtype") == "Popup" }
        XCTAssertEqual(popups.map(\.number), [popupID.number])

        // Deleted, it goes with its popup, and nothing of it comes back (PDFKit's copy still
        // has a popup for it, which was taken, with a copy of the highlight as its parent).
        session.step { session.editor.delete(shown) }
        let deleted = try session.save(as: "readme-example store popup deleted.pdf")
        XCTAssertTrue(deleted.incremental, deleted.whyWhole ?? "")
        XCTAssertEqual(try Self.waste(in: deleted.data, after: last).unreferenced, [])
        let after = try Palimpsest.Document(data: deleted.data)
        let listed = try Palimpsest.Page(document: after, id: try after.pageIDs[0]).annotationIDs
        XCTAssertFalse(listed.contains(highlightID))
        XCTAssertEqual(listed.filter { after.object($0).dictionaryValue?.name("Subtype") == "Popup" }, [])
        let written = String(decoding: deleted.data[last.count...], as: UTF8.self)
        XCTAssertFalse(written.contains("Highlight"), "a copy of the deleted highlight was written")
    }

    /// Notes, text boxes and stamps: every type Postilla makes is now the file's.
    func testNotesTextBoxesAndStampsAreEditedAndSaved() throws {
        let session = try Session("readme-example.pdf")
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        func dictionary(_ a: PDFAnnotation) throws -> PDFDictionary {
            try XCTUnwrap(session.store.document.object(try XCTUnwrap(a as? StoreAnnotation).objectID).dictionaryValue)
        }

        // A note: a post-it, its text in /Contents.
        session.step { editor.addNote(at: CGPoint(x: 80, y: 120), on: page) }
        let note = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        XCTAssertIdentical(editor.noteEditingAnnotation, note)
        session.step { editor.setNote("A note", of: note) }
        XCTAssertEqual(try dictionary(note)["Contents"]?.textValue, "A note")
        XCTAssertEqual(try dictionary(note).name("Name"), "Note")
        XCTAssertNotNil(try dictionary(note)["AP"])
        // The file's note, shown 24 points wide as PDFKit shows it, its text changed.
        let fileNote = try XCTUnwrap(page.annotations.first { $0.type == "Text" && $0 !== note } as? StoreAnnotation)
        XCTAssertEqual(fileNote.bounds.width, 24)
        session.step { editor.setNote("Changed", of: fileNote) }
        XCTAssertEqual(try dictionary(fileNote)["Contents"]?.textValue, "Changed")

        // A text box, typed in.
        editor.addTextBox(topLeft: CGPoint(x: 300, y: 120), width: nil, on: page)
        editor.textEditorChanged("Hello box")
        session.step { editor.endTextEditing() }
        let box = try XCTUnwrap(editor.selectedAnnotation as? StoreAnnotation)
        XCTAssertTrue(box.isTextBox)
        var d = try dictionary(box)
        XCTAssertEqual(d["Contents"]?.textValue, "Hello box")
        let da = try XCTUnwrap(d["DA"]?.stringValue.map { String(decoding: $0.bytes, as: UTF8.self) })
        XCTAssertTrue(da.contains(" Tf "), da)
        XCTAssertEqual(d.integer("Q"), 0)
        XCTAssertEqual(d["BS"]?.dictionaryValue?.integer("W"), 0)
        XCTAssertNil(d["C"], "no background")
        XCTAssertNotNil(d["AP"])
        // Typed in again, and made bold.
        editor.beginTextEditing(box)
        editor.textEditorChanged("Hello again, box")
        session.step { editor.endTextEditing() }
        XCTAssertEqual(try dictionary(box)["Contents"]?.textValue, "Hello again, box")
        var bold = box.textBoxFont
        bold.bold = true
        session.step { editor.styleTextBox(box, actionName: "Bold", .font(bold)) }
        d = try dictionary(box)
        let boldDA = try XCTUnwrap(d["DA"]?.stringValue.map { String(decoding: $0.bytes, as: UTF8.self) })
        XCTAssertTrue(boldDA.contains("Bold"), boldDA)
        // Read back onto the stand-in: the same font.
        XCTAssertEqual(box.font?.fontName, bold.platformFont.fontName)

        // A stamp placed, then moved: it keeps its drawing.
        let stamp = try XCTUnwrap(session.step2 { editor.placeStamp(.mark(.check), at: CGPoint(x: 450, y: 120), on: page) } as? StoreAnnotation)
        let drawing = try dictionary(stamp)["AP"]?.dictionaryValue?["N"]
        XCTAssertNotNil(drawing)
        XCTAssertEqual(try dictionary(stamp).name("PostillaStamp"), "Check")
        session.step { editor.edit(stamp, actionName: "Move", .bounds(stamp.bounds.offsetBy(dx: 20, dy: 0))) }
        XCTAssertEqual(try dictionary(stamp)["AP"]?.dictionaryValue?["N"], drawing)
        XCTAssertEqual(try dictionary(stamp)["Rect"]?.rectValue?.minX ?? 0, Double(stamp.bounds.minX), accuracy: 0.01)

        // Undone and redone: the text box's typing.
        session.undo.undo() // move
        session.undo.undo() // stamp
        session.undo.undo() // bold
        session.undo.undo() // typing
        XCTAssertEqual(try dictionary(box)["Contents"]?.textValue, "Hello box")
        session.undo.redo(); session.undo.redo(); session.undo.redo(); session.undo.redo()
        XCTAssertEqual(try dictionary(box)["Contents"]?.textValue, "Hello again, box")

        let saved = try session.save(as: "readme-example store notes boxes stamps.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(try Self.waste(in: saved.data, after: session.original).unreferenced, [])
        let reread = try XCTUnwrap(PDFDocument(data: saved.data))
        XCTAssertLessThan(Self.difference(session.pdf, reread), 0.001, "PDFKit")
        EditorState.readAppState(of: reread)
        let back = try XCTUnwrap(reread.page(at: 0)?.annotations)
        XCTAssertNotNil(back.first { $0.type == "Text" && $0.contents == "A note" })
        XCTAssertNotNil(back.first { $0.type == "Text" && $0.contents == "Changed" })
        let boxBack = try XCTUnwrap(back.first { $0.type == "FreeText" && $0.contents == "Hello again, box" })
        XCTAssertEqual(boxBack.font?.fontName, bold.platformFont.fontName)
        XCTAssertNotNil(back.first { $0.type == "Stamp" && $0.stampKind == "Check" })
        let unedited = try XCTUnwrap(PDFDocument(data: session.original))
        let region = [note, box, stamp].map(\.bounds).reduce(box.bounds) { $0.union($1) }.insetBy(dx: -2, dy: -2)
        if let baseline = Self.muPDFDifference(session.original, screen: unedited, in: region),
           let muPDF = Self.muPDFDifference(saved.data, screen: session.pdf, in: region),
           let drawn = Self.muPDFDifference(saved.data, screen: unedited, in: region) {
            print("Where the notes, boxes and stamps are: MuPDF against PDFKit \(baseline) unedited, \(muPDF) edited; MuPDF's edit changed \(drawn)")
            XCTAssertLessThan(muPDF - baseline, 0.01, "MuPDF draws them otherwise than the screen")
            XCTAssertGreaterThan(drawn, 0.01, "MuPDF doesn't draw them")
        }
    }

    func testMarkupWithoutAnAppearanceIsShownAndDrawnOnEdit() throws {
        let original = try Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent("readme-example.pdf"))
        let document = try Palimpsest.Document(data: original)
        let pageID = try document.pageIDs[0]
        var bare = Annotation.markup("Highlight", quads: [CGPoint(x: 70, y: 220), CGPoint(x: 190, y: 220),
                                                          CGPoint(x: 70, y: 206), CGPoint(x: 190, y: 206)],
                                     color: [1, 0.8, 0])
        bare.dictionary["AP"] = nil
        _ = try Palimpsest.Page(document: document, id: pageID).addAnnotation(bare)
        let withBare = try document.savedData()

        let store = try EditableFile.postilla(data: withBare)
        let page = try XCTUnwrap(store.pdf.page(at: 0))
        let standIn = try XCTUnwrap(page.annotations.first { $0.type == "Highlight" } as? StoreAnnotation)
        XCTAssertEqual(standIn.lineRects.count, 1)
        // Drawn: the highlight's colour where it is.
        let reference = try XCTUnwrap(PDFDocument(data: original))
        XCTAssertGreaterThan(Self.difference(store.pdf, reference), 0.001, "the bare highlight isn't drawn")

        let editor = EditorState(document: store.pdf)
        editor.store = store
        editor.undoManager = UndoManager()
        editor.edit(standIn, actionName: "Colour", .color(.systemPink))
        let d = try XCTUnwrap(store.document.object(standIn.objectID).dictionaryValue)
        XCTAssertNotNil(d["AP"], "an edit draws it")
    }

    /// What PDFKit's properties can't hold stays as the file has it when something else is
    /// edited: another app's line ends, colours, icons and drawings.
    func testEditsKeepWhatTheyDontChange() throws {
        let document = try Palimpsest.Document(data: Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent("readme-example.pdf")))
        let filePage = try document.page(at: 0)
        let drawing = Appearance.form(bbox: CGRect(x: 0, y: 0, width: 100, height: 40), content: Data("1 0 0 rg 10 10 20 20 re f".utf8), in: document)
        func add(_ subtype: PDFName, _ keys: PDFDictionary) throws -> ObjectID {
            var d: PDFDictionary = ["Type": .name("Annot"), "Subtype": .name(subtype), "Rect": .rect(CGRect(x: 100, y: 300, width: 100, height: 40)),
                                    "F": .integer(4), "AP": .dictionary(["N": .reference(drawing)])]
            for (key, value) in keys { d[key] = value }
            return try filePage.addAnnotation(d)
        }
        let cmyk = PDFObject.numbers([0.1, 0.9, 0.2, 0.05])
        let line = try add("Line", ["L": .numbers([110, 310, 190, 330]), "LE": .array([.name("Slash"), .name("ROpenArrow")]), "C": cmyk,
                                    "CA": .number(0.5), "BS": .dictionary(["W": .integer(3), "S": .name("S")])])
        let note = try add("Text", ["Name": .name("Acme_Pin"), "Contents": .text("old"), "RC": .text("<body><p>old</p></body>"), "C": .numbers([0.5])])
        let box = try add("FreeText", ["DA": .string(PDFString(bytes: Array("/Helv 12 Tf 0 g".utf8))), "Contents": .text("box"), "RC": .text("<body><p>box</p></body>"),
                                       "BS": .dictionary(["W": .integer(2)]), "CL": .numbers([100, 300, 130, 330])])
        let area = try add("Square", ["C": cmyk, "IC": .numbers([0.3]), "BE": .dictionary(["S": .name("C"), "I": .integer(1)])])
        let session = try Session(data: document.savedData())
        let editor = session.editor
        func now(_ id: ObjectID) throws -> PDFDictionary { try XCTUnwrap(session.store.document.object(id).dictionaryValue) }
        func standIn(_ id: ObjectID) throws -> StoreAnnotation { try XCTUnwrap(session.store.standIn(for: id)) }

        // Moved: only the place changes, and each keeps its drawing.
        for id in [line, note, box, area] {
            let before = try now(id)
            session.step { let shown = (try? standIn(id))!; editor.edit(shown, actionName: "Move", .bounds(shown.bounds.offsetBy(dx: 15, dy: 5))) }
            let after = try now(id)
            XCTAssertEqual(after["Rect"]?.rectValue, CGRect(x: 115, y: 305, width: 100, height: 40))
            for key in Set(before.keys + after.keys) where !["Rect", "L", "CL", "M"].contains(key) && !key.string.hasPrefix("Postilla") {
                XCTAssertEqual(after[key], before[key], "/\(key.string) of \(before.name("Subtype")!.string)")
            }
        }
        XCTAssertEqual(try now(line)["L"], .numbers([125, 315, 205, 335]))
        XCTAssertEqual(try now(box)["CL"], .numbers([115, 305, 145, 335]))

        // Recoloured: the new colour and drawing, the rest the file's.
        session.step { editor.edit((try? standIn(line))!, actionName: "Colour", .color(.systemGreen)) }
        XCTAssertNotEqual(try now(line)["C"], cmyk)
        XCTAssertEqual(try now(line)["LE"], .array([.name("Slash"), .name("ROpenArrow")]))
        XCTAssertNotEqual(try now(line)["AP"]?.dictionaryValue?["N"], .reference(drawing))
        // One end changed: the other stays.
        session.step { let shown = (try? standIn(line))!; editor.edit(shown, actionName: "Arrow", .line(shown.splinePoints!, arrows: .end)) }
        XCTAssertEqual(try now(line)["LE"], .array([.name("Slash"), .name("OpenArrow")]))
        // Another opacity replaces the file's.
        session.step { editor.edit((try? standIn(line))!, actionName: "Opacity", .opacity(0.8)) }
        XCTAssertNil(try now(line)["CA"])
        XCTAssertEqual(try now(line).number("PostillaOpacity") ?? 0, 0.8, accuracy: 0.001)

        // Another text: the rich text of the old one goes, the icon stays.
        session.step { editor.setNote("new", of: (try? standIn(note))!) }
        XCTAssertEqual(try now(note)["Contents"]?.textValue, "new")
        XCTAssertNil(try now(note)["RC"])
        XCTAssertEqual(try now(note).name("Name"), "Acme_Pin")
        XCTAssertEqual(try now(note)["C"], .numbers([0.5]))

        let saved = try session.save(as: "readme-example store kept.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
    }

    /// Pages inserted from another file are the store's at once: their annotations keep all
    /// their keys, are edited and undone as the others, and the pages move.
    func testInsertedPagesAreTheStores() throws {
        let session = try Session("readme-example.pdf"), editor = session.editor
        let other = IncrementalSaveTests.manyKinds()
        let count = session.pdf.pageCount
        session.step { _ = try? editor.insertPages(fromData: other, at: count) }
        XCTAssertEqual(session.pdf.pageCount, count + 2)
        let page = try XCTUnwrap(session.pdf.page(at: count))
        let square = try XCTUnwrap(page.annotations.first { $0.type == "Square" } as? StoreAnnotation)
        let box = try XCTUnwrap(page.annotations.first { $0.type == "FreeText" } as? StoreAnnotation)
        session.step { editor.edit(square, actionName: "Colour", .color(.systemGreen)) }
        session.step { editor.edit(box, actionName: "Move", .bounds(box.bounds.offsetBy(dx: 20, dy: 10))) }
        session.step { editor.addArea(CGRect(x: 400, y: 400, width: 50, height: 50), on: page) }
        session.step { _ = editor.insertBlankPage(at: 0) }
        session.step { _ = editor.movePages([session.pdf.index(for: page)], to: 0) }
        XCTAssertTrue(session.pdf.page(at: 0) === page)
        let saved = try session.save(as: "readme-example store pages inserted.pdf")
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        let back = try Palimpsest.Document(data: saved.data), source = try Palimpsest.Document(data: other)
        XCTAssertEqual(try back.pageCount, count + 3)
        let now = Dictionary(uniqueKeysWithValues: try back.page(at: 0).annotations.map { ($0.name ?? "", $0.dictionary) })
        XCTAssertEqual(now.count, 8)
        for was in try source.page(at: 0).annotations {
            let name = try XCTUnwrap(was.name), d = try XCTUnwrap(now[name], name)
            let changed: Set<PDFName> = name == "square" ? ["C", "AP", "M"] : name == "box" ? ["Rect", "CL", "AP", "M"] : []
            for (key, value) in was.dictionary where !changed.contains(key) && !["P", "Dest", "IRT"].contains(key) {
                XCTAssertEqual(d[key], value, "\(name) /\(key.string)")
            }
        }
        XCTAssertEqual(now["box"]?["CL"], .numbers([220, 110, 250, 140]))
        // All undone after the save: the file's pages as they were.
        while session.undo.canUndo { session.undo.undo() }
        XCTAssertEqual(session.pdf.pageCount, count)
        let undone = try session.save(as: "readme-example store pages inserted undone.pdf")
        XCTAssertEqual(try Palimpsest.Document(data: undone.data).pageIDs, try Palimpsest.Document(data: session.original).pageIDs)
    }

    /// Every field of real forms filled, in the store and (the trial setting off) through
    /// PDFKit's copy: the same values in the file, and the same look; undone, the file's own.
    func testFormsAreFilledAsWithoutTheTrial() throws {
        let apple = SaveIntegrityTests.data.deletingLastPathComponent()
        for path in ["TestData/buttons.pdf", "Packages/Palimpsest/Tests/PalimpsestTests/Fixtures/form.pdf", "../desktop/tests/data/form.pdf"] {
            let data = try Data(contentsOf: apple.appendingPathComponent(path))
            let name = path.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "..-", with: "")
            func values(_ data: Data) throws -> [String: String] {
                let d = try Palimpsest.Document(data: data)
                return Dictionary(try XCTUnwrap(d.acroForm).fields.map { field in
                    (field.fullName, "\(String(describing: d.value(of: field))) \(field.widgetIDs.map { d.object($0).dictionaryValue?.name("AS")?.string ?? "-" })")
                }, uniquingKeysWith: { a, _ in a })
            }
            func fill(_ editor: EditorState, _ pdf: PDFDocument, step: (() -> Void) -> Void) -> Int {
                var count = 0
                for index in 0..<pdf.pageCount {
                    for widget in pdf.page(at: index)!.annotations where widget.isWidget && widget.isFillableField {
                        count += 1
                        if widget.isCheckbox || widget.isRadioButton { step { editor.pressButton(widget) } }
                        else if widget.isChoiceField { step { editor.setFieldValue(widget.choices?.last ?? "x", of: widget) } }
                        else { step { editor.setFieldValue("Typed \(count)", of: widget) } }
                    }
                }
                return count
            }
            let session = try Session(data: data)
            XCTAssertGreaterThan(fill(session.editor, session.pdf, step: session.step), 0, path)
            let saved = try session.save(as: "\(name) store filled.pdf")
            XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")

            let plain = try XCTUnwrap(PDFDocument(data: data)), editor = EditorState(document: plain)
            let bridge = try FileBridge(data: data, document: plain, options: .postilla)
            _ = fill(editor, plain) { $0() }
            let usual = try XCTUnwrap(bridge.save(plain))
            XCTAssertTrue(usual.incremental, usual.whyWhole ?? "")
            let (now, before) = (try values(saved.data), try values(usual.data))
            for key in Set(now.keys).union(before.keys).sorted() { XCTAssertEqual(now[key], before[key], "\(path): \(key)") }
            let (a, b) = (try XCTUnwrap(PDFDocument(data: saved.data)), try XCTUnwrap(PDFDocument(data: usual.data)))
            XCTAssertLessThan(Self.difference(a, b), 0.002, "\(path): it looks otherwise")
            let box = a.page(at: 0)!.bounds(for: .mediaBox)
            if let muPDF = Self.muPDFDifference(saved.data, screen: session.pdf, in: box) { XCTAssertLessThan(muPDF, 0.02, "\(path): in MuPDF") }

            while session.undo.canUndo { session.undo.undo() }
            let undone = try session.save(as: "\(name) store filled undone.pdf")
            XCTAssertEqual(try values(undone.data), try values(data), path)
        }
    }

    /// A save while a new text box is typed in (an autosave) doesn't leave it there twice.
    func testASaveWhileTypingKeepsOneBox() throws {
        let session = try Session("readme-example.pdf"), editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: 0))
        func boxes(_ data: Data) throws -> [String] {
            try Palimpsest.Document(data: data).page(at: 0).annotations.filter { $0.subtype == "FreeText" }.map { $0.contents ?? "" }
        }
        let before = try boxes(session.original)
        editor.addTextBox(topLeft: CGPoint(x: 100, y: 300), width: nil, on: page)
        editor.textEditorChanged("Half")
        let during = try XCTUnwrap(session.bridge.save(session.pdf))
        try session.bridge.didSave(during.data, document: session.pdf)
        editor.textEditorChanged("Half and the rest")
        session.step { editor.endTextEditing() }
        let after = try XCTUnwrap(session.bridge.save(session.pdf))
        XCTAssertEqual(after.problems, [])
        XCTAssertEqual(try boxes(after.data), before + ["Half and the rest"])
        try session.bridge.didSave(after.data, document: session.pdf)
        session.step { editor.addArea(CGRect(x: 50, y: 50, width: 60, height: 60), on: page) }
        _ = try session.save(as: "readme-example store typed.pdf")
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
