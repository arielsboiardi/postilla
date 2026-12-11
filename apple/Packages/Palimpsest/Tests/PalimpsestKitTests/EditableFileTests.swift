// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(PDFKit)
import Palimpsest
@testable import PalimpsestKit
import PDFKit
import XCTest

/// Squares and circles owned by Palimpsest and shown by PDFKit through stand-ins.
final class EditableFileTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("PalimpsestTests/Fixtures")
    private static let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Tests/Output")

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixtures.appendingPathComponent(name))
    }

    private func write(_ data: Data, _ name: String) {
        try? FileManager.default.createDirectory(at: Self.output, withIntermediateDirectories: true)
        try? data.write(to: Self.output.appendingPathComponent("kit " + name))
    }

    /// Adds a square drawn by Palimpsest to page `index`.
    @discardableResult
    private func addSquare(_ file: EditableFile, page index: Int = 0, rect: CGRect,
                           color: [Double] = [0.9, 0.1, 0.1], interior: [Double]? = [0.1, 0.3, 0.9]) throws -> (Document.Change, ObjectID) {
        var id = ObjectID(0)
        let change = try file.edit { document in
            var square = Annotation.shape(rect: rect, color: color, interior: interior, width: 3)
            square.setAppearance(normal: try Appearance.drawShape(square, in: document))
            id = try document.page(at: index).addAnnotation(square)
        }
        return (change, id)
    }

    private func move(_ file: EditableFile, _ id: ObjectID, by dx: CGFloat) throws -> Document.Change {
        try file.edit { document in
            let page = try document.page(at: 0)
            var square = try page.annotation(id)
            square.rect = square.rect.offsetBy(dx: dx, dy: 0)
            square.setModified()
            square.setAppearance(normal: try Appearance.drawShape(square, in: document))
            try page.setAnnotation(square)
        }
    }

    /// Page `index` as PDFKit draws it, annotations included, in RGBA.
    private func render(_ pdf: PDFDocument, page index: Int = 0) -> (width: Int, height: Int, bytes: [UInt8]) {
        let page = pdf.page(at: index)!
        let box = page.bounds(for: .mediaBox)
        let (w, h) = (Int(box.width), Int(box.height))
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            page.draw(with: .mediaBox, to: context)
        }
        return (w, h, bytes)
    }

    private func rgb(_ r: (width: Int, height: Int, bytes: [UInt8]), _ x: Int, _ y: Int) -> [UInt8] {
        let i = ((r.height - 1 - y) * r.width + x) * 4
        return Array(r.bytes[i..<i + 3])
    }

    /// The share of pixels that differ by more than a little.
    private func difference(_ a: (width: Int, height: Int, bytes: [UInt8]), _ b: (width: Int, height: Int, bytes: [UInt8])) -> Double {
        guard a.width == b.width, a.height == b.height else { return 1 }
        var differing = 0
        for i in stride(from: 0, to: a.bytes.count, by: 4) where (0..<3).contains(where: { abs(Int(a.bytes[i + $0]) - Int(b.bytes[i + $0])) > 8 }) {
            differing += 1
        }
        return Double(differing) / Double(a.width * a.height)
    }

    func testStandInsShowTheFilesSquares() throws {
        // updated-classic.pdf has a square added by an update, with no appearance.
        let file = try EditableFile(data: try fixture("updated-classic.pdf"))
        let shown = (0..<file.pdf.pageCount).flatMap { file.pdf.page(at: $0)!.annotations }.filter { $0.type == "Square" }
        XCTAssertFalse(shown.isEmpty)
        XCTAssertTrue(shown.allSatisfy { $0 is StoreAnnotation })
    }

    func testEditUndoRedoAndSave() throws {
        let original = try fixture("classic.pdf")
        let file = try EditableFile(data: original)
        let rect = CGRect(x: 100, y: 300, width: 120, height: 80)
        let (added, id) = try addSquare(file, rect: rect)
        let standIn = try XCTUnwrap(file.standIn(for: id))
        XCTAssertTrue(file.pdf.page(at: 0)!.annotations.contains(standIn))

        var screen = render(file.pdf)
        XCTAssertEqual(rgb(screen, 160, 340), [26, 77, 230], "inside")
        let moved = try move(file, id, by: 200)
        XCTAssertEqual(standIn.bounds.minX, 300)
        screen = render(file.pdf)
        XCTAssertEqual(rgb(screen, 160, 340), [255, 255, 255], "where it was")
        XCTAssertEqual(rgb(screen, 360, 340), [26, 77, 230], "where it is")

        file.undo(moved)
        XCTAssertEqual(standIn.bounds.minX, 100)
        file.undo(added)
        XCTAssertNil(file.standIn(for: id))
        XCTAssertEqual(try file.save(), original, "undone: nothing written")
        file.redo(added)
        file.redo(moved)

        let saved = try file.save()
        write(saved, "editable file.pdf")
        XCTAssertEqual(saved.prefix(original.count), original)
        // What PDFKit shows of the saved file is what the stand-ins showed.
        let reopened = try XCTUnwrap(PDFDocument(data: saved))
        let fromFile = render(reopened)
        screen = render(file.pdf)
        XCTAssertLessThan(difference(screen, fromFile), 0.001)
        XCTAssertEqual(rgb(fromFile, 360, 340), [26, 77, 230])
        // PDFKit reads the square as Palimpsest wrote it.
        let square = try XCTUnwrap(reopened.page(at: 0)?.annotations.first { $0.type == "Square" })
        XCTAssertEqual(square.bounds, CGRect(x: 300, y: 300, width: 120, height: 80))
        XCTAssertEqual(square.border?.lineWidth, 3)

        // Undone after the save: the next save removes it.
        file.undo(moved)
        file.undo(added)
        let removed = try file.save()
        write(removed, "editable file undone after save.pdf")
        XCTAssertEqual(removed.prefix(saved.count), saved)
        XCTAssertFalse(PDFDocument(data: removed)!.page(at: 0)!.annotations.contains { $0.type == "Square" })
    }

    /// Stand-ins against PDFKit's own drawing, for a page full of them.
    func testDrawingTime() throws {
        let file = try EditableFile(data: try fixture("classic.pdf"))
        for i in 0..<400 {
            try addSquare(file, rect: CGRect(x: 20 + Double(i % 20) * 28, y: 20 + Double(i / 20) * 38, width: 24, height: 30),
                          interior: i % 2 == 0 ? nil : [0.2, 0.6, 0.3])
        }
        let saved = try XCTUnwrap(PDFDocument(data: try file.save()))
        func time(_ pdf: PDFDocument) -> Double {
            _ = render(pdf)
            let start = Date()
            for _ in 0..<5 { _ = render(pdf) }
            return Date().timeIntervalSince(start) / 5
        }
        let standIns = time(file.pdf), pdfKit = time(saved)
        print(String(format: "400 squares: stand-ins %.1f ms a page, PDFKit %.1f ms", standIns * 1000, pdfKit * 1000))
        XCTAssertLessThan(difference(render(file.pdf), render(saved)), 0.001)
    }

    /// Squares edited in the store and a note edited in PDFKit, saved in one update by a
    /// bridge built on the store.
    func testABridgeSavesTheStoresChangesWithPDFKits() throws {
        let original = try fixture("updated-classic.pdf")
        let file = try EditableFile(data: original)
        let bridge = try FileBridge(data: original, document: file.pdf, store: file)
        let unchanged = try XCTUnwrap(bridge.save(file.pdf))
        XCTAssertEqual(unchanged.data, original, unchanged.whyWhole ?? "")

        let (_, id) = try addSquare(file, rect: CGRect(x: 100, y: 300, width: 120, height: 80))
        let note = try XCTUnwrap(file.pdf.page(at: 0)?.annotations.first { $0.type == "Text" })
        note.contents = "Changed in PDFKit"
        note.markEdited()
        let saved = try XCTUnwrap(bridge.save(file.pdf))
        XCTAssertTrue(saved.incremental, saved.whyWhole ?? "")
        XCTAssertEqual(saved.problems, [])
        write(saved.data, "bridge and store.pdf")
        XCTAssertEqual(saved.data.prefix(original.count), original)
        try bridge.didSave(saved.data, document: file.pdf)

        let back = try Document(data: saved.data)
        XCTAssertEqual(try back.page(at: 0).annotation(id).rect, CGRect(x: 100, y: 300, width: 120, height: 80))
        XCTAssertEqual(try back.page(at: 0).annotations.first { $0.subtype == "Text" }?.contents, "Changed in PDFKit")
        // The file's own square is kept as it was.
        let originalDocument = try Document(data: original)
        let fileSquares = try originalDocument.pages.flatMap { try $0.annotations }.filter { $0.subtype == "Square" }
        XCTAssertFalse(fileSquares.isEmpty)
        for square in fileSquares {
            XCTAssertEqual(back.object(square.id!).dictionaryValue, originalDocument.object(square.id!).dictionaryValue)
        }

        // Then a change to the store alone, and an undo after the save.
        let moved = try move(file, id, by: 50)
        let second = try XCTUnwrap(bridge.save(file.pdf))
        XCTAssertTrue(second.incremental, second.whyWhole ?? "")
        XCTAssertEqual(second.problems, [])
        try bridge.didSave(second.data, document: file.pdf)
        XCTAssertEqual(try Document(data: second.data).page(at: 0).annotation(id).rect.minX, 150)
        file.undo(moved)
        let third = try XCTUnwrap(bridge.save(file.pdf))
        XCTAssertTrue(third.incremental, third.whyWhole ?? "")
        XCTAssertEqual(third.problems, [])
        XCTAssertEqual(try Document(data: third.data).page(at: 0).annotation(id).rect.minX, 100)
        XCTAssertEqual(bridge.unrecordedChanges, [])
    }
}
#endif
