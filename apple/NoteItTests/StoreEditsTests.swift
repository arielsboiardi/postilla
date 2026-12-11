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
        }

        /// One undo step, as one event of the app makes.
        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        func save(as name: String) throws -> FileBridge.Saved {
            let saved = try XCTUnwrap(bridge.save(pdf))
            XCTAssertEqual(bridge.unrecordedChanges, [])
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
        let back = try XCTUnwrap(PDFDocument(data: again.data))
        XCTAssertEqual(back.pageCount, session.pdf.pageCount)
        XCTAssertEqual(back.page(at: 0)!.annotations.filter { $0.type == "Square" }.count, 1)
        XCTAssertEqual(back.page(at: back.pageCount - 1)!.annotations.filter { $0.type == "Square" }.count, 1)
        // Pages copied out keep their areas, as PDFKit writes them.
        let copied = try XCTUnwrap(editor.pdfData(ofPages: [0]).flatMap(PDFDocument.init(data:)))
        XCTAssertEqual(copied.page(at: 0)!.annotations.filter { $0.type == "Square" }.count, 1)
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
