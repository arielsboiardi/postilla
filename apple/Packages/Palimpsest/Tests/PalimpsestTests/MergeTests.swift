// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import XCTest
@testable import Palimpsest

/// Merging a session's saves into one update (`Document.mergingUpdates`).
final class MergeTests: XCTestCase {
    /// A session of saves on `name`: a square added, moved (its first drawing left
    /// unused), a page turned and turned back, a second square added then deleted.
    private func session(on name: String) throws -> (start: Data, saves: [Data], square: ObjectID) {
        let start = try Fixtures.data(name)
        var saves: [Data] = []
        var current = start
        func save(_ edit: (Document) throws -> Void) throws {
            let document = try Document(data: current)
            try edit(document)
            current = try document.savedData()
            saves.append(current)
        }
        var square = ObjectID(0)
        try save { document in
            var a = Annotation.shape(rect: CGRect(x: 100, y: 500, width: 120, height: 80), color: [1, 0, 0], width: 4)
            a.setAppearance(normal: try Appearance.drawShape(a, in: document))
            square = try document.page(at: 0).addAnnotation(a)
        }
        try save { document in
            let page = try document.page(at: 0)
            var a = try page.annotation(square)
            a.rect = a.rect.offsetBy(dx: 50, dy: 0)
            a.setAppearance(normal: try Appearance.drawShape(a, in: document))
            try page.setAnnotation(a)
        }
        try save { try $0.setRotation(90, ofPage: 0) }
        try save { try $0.setRotation(0, ofPage: 0) }
        var other = ObjectID(0)
        try save { document in
            var a = Annotation.shape(rect: CGRect(x: 300, y: 300, width: 50, height: 50), color: [0, 0, 1], width: 2)
            a.setAppearance(normal: try Appearance.drawShape(a, in: document))
            other = try document.page(at: 0).addAnnotation(a)
        }
        try save { try $0.page(at: 0).removeAnnotation(other) }
        return (start, saves, square)
    }

    func testASessionsSavesBecomeOneUpdate() throws {
        for name in ["classic.pdf", "xref-stream.pdf", "updated-stream.pdf"] {
            let (start, saves, square) = try session(on: name)
            let current = saves.last!
            let merged = try Document.mergingUpdates(of: current, since: start)
            XCTAssertLessThan(merged.count, current.count, name)
            XCTAssertEqual(merged.prefix(start.count), start, "the file as opened is kept: \(name)")
            XCTAssertEqual(SaveAudit.problems(saved: merged, previous: start).map(\.description), [], name)

            // One update: one more cross-reference section than the opened file.
            let sections = { (d: Data) in d.split(separator: UInt8(ascii: "\n")).filter { $0.starts(with: Array("startxref".utf8)) }.count }
            XCTAssertEqual(sections(merged), sections(start) + 1, name)

            // What a reader sees is the same: the square where it was moved, no rotation,
            // the deleted square gone, the same annotations under the same numbers.
            let a = try Document(data: current), b = try Document(data: merged)
            XCTAssertEqual(try b.page(at: 0).annotationIDs, try a.page(at: 0).annotationIDs, name)
            XCTAssertEqual(try b.page(at: 0).annotation(square).rect.minX, 150, name)
            XCTAssertEqual(try b.page(at: 0).rotation, 0, name)
            XCTAssertEqual(try b.page(at: 0).annotation(square).dictionary, try a.page(at: 0).annotation(square).dictionary, name)
            // An object changed and set back isn't written: it stays the opened file's.
            let opened = try PDFFile(data: start), mergedFile = try PDFFile(data: merged), last = try PDFFile(data: current)
            for number in opened.objectNumbers where Serializer.bytes(of: last.object(number: number)) == Serializer.bytes(of: opened.object(number: number)) {
                XCTAssertEqual(mergedFile.entry(number), opened.entry(number), "\(name): object \(number)")
            }
            if let complaints = Mutool.complaints(about: Fixtures.write(merged, "merged \(name)")) {
                XCTAssertEqual(complaints, "", name)
            }
        }
    }

    /// A file that is no longer the one opened with updates added isn't merged.
    func testOnlyUpdatesAddedToTheOpenedFileAreMerged() throws {
        let (start, saves, _) = try session(on: "classic.pdf")
        // Written anew (as PDFKit or Rewriter would).
        let rewritten = try Document(data: saves.last!).rewrittenData()
        XCTAssertThrowsError(try Document.mergingUpdates(of: rewritten, since: start))
        // Another file entirely.
        XCTAssertThrowsError(try Document.mergingUpdates(of: try Fixtures.data("form.pdf"), since: start))
        // Nothing saved.
        XCTAssertThrowsError(try Document.mergingUpdates(of: start, since: start))
        // A damaged file.
        var damaged = saves.last!
        damaged.insert(contentsOf: Data("   ".utf8), at: start.count + 1)
        XCTAssertThrowsError(try Document.mergingUpdates(of: damaged, since: start))
    }

    /// One save can't be made smaller: the file is returned as it is.
    func testASingleSaveIsLeftAsItIs() throws {
        let (start, saves, _) = try session(on: "classic.pdf")
        XCTAssertEqual(try Document.mergingUpdates(of: saves[0], since: start), saves[0])
    }

    /// After a merge, later sessions merge on top of it: each closing leaves one update.
    func testSessionsMergeOneAfterAnother() throws {
        let (start, saves, square) = try session(on: "classic.pdf")
        let first = try Document.mergingUpdates(of: saves.last!, since: start)
        var current = first
        for dx in [10.0, 20.0] {
            let document = try Document(data: current)
            let page = try document.page(at: 0)
            var a = try page.annotation(square)
            a.rect = a.rect.offsetBy(dx: dx, dy: 0)
            a.setAppearance(normal: try Appearance.drawShape(a, in: document))
            try page.setAnnotation(a)
            current = try document.savedData()
        }
        let second = try Document.mergingUpdates(of: current, since: first)
        XCTAssertEqual(second.prefix(first.count), first)
        XCTAssertEqual(try Document(data: second).page(at: 0).annotation(square).rect.minX, 180)
        XCTAssertEqual(SaveAudit.problems(saved: second, previous: first).map(\.description), [])
    }
}
