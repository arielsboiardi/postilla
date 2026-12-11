// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import XCTest
@testable import Palimpsest

/// Undo by journal (`recordingChange`, `undo`, `redo`) and appearances Palimpsest draws.
final class JournalTests: XCTestCase {
    private func addSquare(to document: Document, rect: CGRect = CGRect(x: 100, y: 500, width: 120, height: 80)) throws -> (Document.Change, ObjectID) {
        var id = ObjectID(0)
        let change = try document.recordingChange {
            var square = Annotation.shape(rect: rect, color: [1, 0, 0], interior: [0, 0, 1], width: 4)
            square.setAppearance(normal: try Appearance.drawShape(square, in: document))
            id = try document.page(at: 0).addAnnotation(square)
        }
        return (change, id)
    }

    func testAnEditUndoneWritesNothing() throws {
        let original = try Fixtures.data("classic.pdf")
        let document = try Document(data: original)
        let (change, id) = try addSquare(to: document)
        XCTAssertTrue(change.objectNumbers.contains(id.number))
        XCTAssertTrue(try document.page(at: 0).annotationIDs.contains(id))
        document.undo(change)
        XCTAssertFalse(try document.page(at: 0).annotationIDs.contains(id))
        XCTAssertEqual(try document.savedData(), original)
        document.redo(change)
        XCTAssertTrue(try document.page(at: 0).annotationIDs.contains(id))
        Fixtures.write(try document.savedData(), "journal redo.pdf")
    }

    func testAChangeMadeBeforeASaveIsUndoneAfterIt() throws {
        let document = try Fixtures.document("classic.pdf")
        let (added, id) = try addSquare(to: document)
        let moved = try document.recordingChange {
            let page = try document.page(at: 0)
            var square = try page.annotation(id)
            square.rect = square.rect.offsetBy(dx: 50, dy: 0)
            square.setAppearance(normal: try Appearance.drawShape(square, in: document))
            try page.setAnnotation(square)
        }
        let saved = try document.savedData()
        let reopened = try Document(data: saved)
        reopened.undo(moved)
        XCTAssertEqual(try reopened.page(at: 0).annotation(id).rect.minX, 100)
        reopened.undo(added)
        XCTAssertFalse(try reopened.page(at: 0).annotationIDs.contains(id))
        let undone = try reopened.savedData()
        Fixtures.write(undone, "journal undone after save.pdf")
        let back = try Document(data: undone)
        XCTAssertFalse(try back.page(at: 0).annotationIDs.contains(id))
        XCTAssertTrue(back.object(id).isNull)
        if let complaints = Mutool.complaints(about: Fixtures.write(undone, "journal undone after save.pdf")) {
            XCTAssertEqual(complaints, "")
        }
        // Redo after the undo was saved: the object comes back under its number.
        let again = try Document(data: undone)
        again.redo(added)
        again.redo(moved)
        let redone = try Document(data: try again.savedData())
        XCTAssertEqual(try redone.page(at: 0).annotation(id).rect.minX, 150)
    }

    func testAnEditThatFailsChangesNothing() throws {
        let document = try Fixtures.document("classic.pdf")
        struct Stop: Error {}
        XCTAssertThrowsError(try document.recordingChange {
            _ = try document.page(at: 0).addAnnotation(Annotation.shape(rect: CGRect(x: 0, y: 0, width: 10, height: 10), color: [0]))
            throw Stop()
        })
        XCTAssertFalse(document.hasChanges)
    }

    func testDrawnShapesShowTheirColours() throws {
        let document = Document()
        for subtype: PDFName in ["Square", "Circle"] {
            var shape = Annotation.shape(subtype, rect: CGRect(x: 10, y: 10, width: 100, height: 60), color: [1, 0, 0], interior: [0, 0, 1], width: 6)
            let form = try Appearance.drawShape(shape, in: document)
            shape.setAppearance(normal: form)
            let pdf = try Appearance.standalonePage(of: form, in: document)
            let page = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: pdf as CFData)!)?.page(at: 1))
            XCTAssertEqual(page.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: 100, height: 60))
            let pixels = Raster(page: page)
            // Middle: the inside colour; middle of the left edge: the line's.
            XCTAssertEqual(pixels.rgb(x: 50, y: 30), [0, 0, 255], subtype.string)
            XCTAssertEqual(pixels.rgb(x: 2, y: 30), [255, 0, 0], subtype.string)
            // A circle leaves the corners empty.
            XCTAssertEqual(pixels.rgb(x: 1, y: 1), subtype == "Circle" ? [255, 255, 255] : [255, 0, 0], subtype.string)
        }
    }
}

/// A page drawn into an RGB bitmap at 72 dpi on white, origin bottom left.
struct Raster {
    let width: Int, height: Int
    var bytes: [UInt8]

    init(page: CGPDFPage) {
        let box = page.getBoxRect(.mediaBox)
        width = Int(box.width.rounded()); height = Int(box.height.rounded())
        bytes = [UInt8](repeating: 255, count: width * height * 4)
        let (w, h) = (width, height)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
        }
    }

    func rgb(x: Int, y: Int) -> [UInt8] {
        let i = ((height - 1 - y) * width + x) * 4
        return Array(bytes[i..<i + 3])
    }

}

extension JournalTests {
    /// A drawing replaced before a save isn't written; undoing the replacement after the
    /// save brings it back.
    func testADrawingReplacedBeforeASaveIsLeftOutAndBroughtBackByUndo() throws {
        let original = try Fixtures.data("classic.pdf")
        let document = try Document(data: original)
        let (_, id) = try addSquare(to: document)
        let first = try XCTUnwrap(try document.page(at: 0).annotation(id).dictionary["AP"]?.dictionaryValue?.reference("N"))
        let redrawn = try document.recordingChange {
            let page = try document.page(at: 0)
            var square = try page.annotation(id)
            square.dictionary["C"] = .numbers([0, 0.5, 0])
            square.setAppearance(normal: try Appearance.drawShape(square, in: document))
            try page.setAnnotation(square)
        }
        XCTAssertEqual(document.unreferencedNewObjects, [first.number])
        let saved = try document.savedData()
        let update = try PDFFile(data: saved)
        XCTAssertNil(update.entry(first.number), "the first drawing is written")
        XCTAssertNotNil(update.entry(id.number))

        let after = try document.rebased(onto: saved)
        after.undo(redrawn)
        let square = try after.page(at: 0).annotation(id)
        XCTAssertEqual(square.dictionary["AP"]?.dictionaryValue?.reference("N"), first)
        XCTAssertNotNil(after.object(first).streamValue, "the first drawing isn't back")
        let again = try after.savedData()
        XCTAssertNotNil(try PDFFile(data: again).entry(first.number))
        Fixtures.write(again, "journal drawing back.pdf")
    }

    /// Streams that refer to nothing (a colour profile) are imported once, also across a
    /// save.
    func testImportsShareColourProfiles() throws {
        func picture(_ color: CGColor) -> Data {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 40, height: 20)
            let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
            context.beginPDFPage(nil)
            context.setFillColor(color)
            context.fill(box)
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let document = try Fixtures.document("classic.pdf")
        func streams(_ form: ObjectID, in document: Document) -> Set<Int> {
            var found = Set<Int>()
            func visit(_ value: PDFObject) {
                switch value {
                case .reference(let id):
                    if case .stream = document.object(id) { guard found.insert(id.number).inserted else { return } }
                    visit(document.object(id))
                case .array(let items): items.forEach(visit)
                case .dictionary(let d): d.forEach { visit($0.value) }
                case .stream(let s): s.dictionary.forEach { visit($0.value) }
                default: break
                }
            }
            visit(.reference(form))
            found.remove(form.number)
            return found
        }
        let a = try Appearance.importing(of: picture(CGColor(colorSpace: srgb, components: [1, 0, 0, 1])!), into: document)
        let b = try Appearance.importing(of: picture(CGColor(colorSpace: srgb, components: [0, 0, 1, 1])!), into: document)
        let profiles = streams(a, in: document)
        XCTAssertFalse(profiles.isEmpty, "no colour profile to share")
        XCTAssertEqual(streams(b, in: document), profiles)
        let page = try document.page(at: 0)
        var keep = try page.annotations[0]
        keep.setAppearance(normal: a)
        try page.setAnnotation(keep)
        let after = try document.rebased(onto: try document.savedData())
        let c = try Appearance.importing(of: picture(CGColor(colorSpace: srgb, components: [0, 1, 0, 1])!), into: after)
        XCTAssertEqual(streams(c, in: after), profiles)
    }
}
