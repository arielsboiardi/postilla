// SPDX-License-Identifier: GPL-3.0-or-later
//
// Files that once lost something, or stopped the reader: each made here, byte by byte.

import XCTest
@testable import Palimpsest

/// A file with a classic cross-reference table, from objects' numbers and bodies.
private func build(_ objects: [(Int, String)], trailer: String = "", size: Int? = nil, offsets: [Int: Int] = [:]) -> Data {
    var out = "%PDF-1.7\n", at: [Int: Int] = [:]
    for (number, body) in objects {
        at[number] = out.utf8.count
        out += "\(number) 0 obj\n\(body)\nendobj\n"
    }
    at.merge(offsets) { $1 }
    let table = out.utf8.count
    out += "xref\n0 1\n0000000000 65535 f\r\n"
    for number in at.keys.sorted() { out += "\(number) 1\n" + String(format: "%010ld 00000 n\r\n", at[number]!) }
    out += "trailer\n<</Size \(size ?? at.keys.max()! + 1) /Root 1 0 R \(trailer)>>\nstartxref\n\(table)\n%%EOF\n"
    return Data(out.utf8)
}

private func stream(_ keys: String, _ content: String) -> String {
    "<<\(keys)/Length \(content.utf8.count)>>\nstream\n\(content)\nendstream"
}

private let catalog = (1, "<</Type/Catalog/Pages 2 0 R>>")
private let tree = (2, "<</Type/Pages/Kids[3 0 R]/Count 1>>")
private func page(_ keys: String = "") -> (Int, String) { (3, "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]\(keys)>>") }

final class IntegrityTests: XCTestCase {
    private let square = Annotation.shape(rect: CGRect(x: 10, y: 10, width: 20, height: 20), color: [1, 0, 0])

    // MARK: Reading

    /// Numbers so large that sums of them overflow.
    func testHugeNumbersDontCrash() throws {
        let huge = "9223372036854775807"
        let files = [
            build([catalog, tree, page("/Contents 4 0 R"), (4, "<</Length \(huge)>>\nstream\nq Q\nendstream")]),
            Data("%PDF-1.4\n1 0 obj\n<</Type/Catalog>>\nendobj\nxref\n\(huge) 2\n0000000009 00000 n\r\n0000000009 00000 n\r\ntrailer\n<</Root 1 0 R/Size \(huge)>>\nstartxref\n44\n%%EOF".utf8),
            Data("%PDF-1.5\n1 0 obj<</Type/Catalog>>endobj 4 0 obj\(stream("/Type/ObjStm/N 1/First 4", "9 \(huge) null"))endobj trailer<</Root 1 0 R>>".utf8),
            Data("%PDF-1.5\n1 0 obj<</Type/Catalog>>endobj 4 0 obj\(stream("/Type/ObjStm/N 1/First 4", "\(huge) 0 null"))endobj \(huge) 0 obj null endobj trailer<</Root 1 0 R>>".utf8),
            build([catalog, tree, page()], trailer: "/Prev \(huge)"),
            build([catalog, tree, page()], size: Int.max),
        ]
        for data in files {
            guard let document = try? Document(data: data) else { continue }
            for number in document.file!.objectNumbers { _ = document.object(ObjectID(number)) }
            _ = document.add(.null)
        }
        for key: PDFName in ["Columns", "Colors", "BitsPerComponent"] {
            let s = PDFStream(dictionary: ["Filter": .name("FlateDecode"), "DecodeParms": .dictionary(["Predictor": 12, key: .integer(.max)])],
                              encodedData: try Flate.deflate(Data([0, 1, 2])))
            XCTAssertThrowsError(try s.decodedData())
        }
    }

    /// A file whose object 4 is in object stream 5.
    private func compressed(_ keys: String, _ payload: String, more: [(Int, String)] = []) -> Data {
        var out = "%PDF-1.7\n", at: [Int: Int] = [:]
        for (number, body) in [catalog, tree, page("/PieceInfo 4 0 R"), (5, stream("/Type/ObjStm" + keys, payload))] + more {
            at[number] = out.utf8.count
            out += "\(number) 0 obj\n\(body)\nendobj\n"
        }
        let start = out.utf8.count
        at[7] = start
        var rows = "00000000"
        for number in 1...7 {
            rows += number == 4 ? "02000500" : at[number].map { String(format: "01%04X00", $0) } ?? "00000000"
        }
        out += "7 0 obj\n" + stream("/Type/XRef/Size 8/W[1 2 1]/Root 1 0 R/Filter/ASCIIHexDecode", rows + ">") + "\nendobj\nstartxref\n\(start)\n%%EOF\n"
        return Data(out.utf8)
    }

    func testObjectStreamsWithOtherFiltersAndReferences() throws {
        let plain = "4 0 <</Keep(yes)>>"
        let hex = plain.utf8.map { String(format: "%02X", $0) }.joined() + ">"
        for data in [compressed("/N 1/First 4", plain), compressed("/N 1/First 4/Filter/ASCIIHexDecode", hex),
                     compressed("/N 6 0 R/First 4", plain, more: [(6, "1")]),
                     compressed("/N 1/First 4/Filter 6 0 R", hex, more: [(6, "/ASCIIHexDecode")])] {
            let document = try Document(data: data)
            XCTAssertFalse(document.file!.wasRepaired, "\(document.file!.warnings)")
            XCTAssertEqual(document.object(ObjectID(4)).dictionaryValue?["Keep"]?.textValue, "yes")
        }
    }

    /// An object that can't be read reads as null, but a new file isn't written without it.
    func testUnreadableObjectsArentLostSilently() throws {
        for data in [compressed("/N 1/First 4/Filter/Unheard", "4 0 <</Keep(yes)>>"),
                     build([catalog, tree, page("/PieceInfo 4 0 R"), (4, "<</A > /Keep(yes)>>")])] {
            let document = try Document(data: data)
            XCTAssertTrue(document.object(ObjectID(4)).isNull)
            XCTAssertTrue(document.isUnreadable(ObjectID(4)))
            XCTAssertFalse(document.file!.warnings.isEmpty)
            XCTAssertThrowsError(try document.rewrittenData())
            XCTAssertThrowsError(try Document().importPages([0], of: document, at: 0))
            // An update leaves it where it is.
            try document.page(at: 0).addAnnotation(square)
            let saved = try document.savedData()
            XCTAssertEqual(try Document(data: saved).page(at: 0).dictionary["PieceInfo"], .reference(ObjectID(4)))
        }
    }

    /// A wrong offset for an object nothing uses doesn't stop updates, at once or later;
    /// for one the document uses, the file is damaged from the start.
    func testWrongOffsets() throws {
        let unused = try Document(data: build([catalog, tree, page(), (4, "<</Unused true>>")], offsets: [4: 12]))
        try unused.page(at: 0).addAnnotation(square)
        _ = try unused.importPages([0], of: Fixtures.document("coregraphics.pdf"), at: 1)
        XCTAssertNoThrow(try unused.savedData())
        XCTAssertFalse(unused.file!.wasRepaired)
        let used = try PDFFile(data: build([catalog, tree, page("/PieceInfo 4 0 R"), (4, "<</Used true>>")], offsets: [4: 12]))
        XCTAssertTrue(used.wasRepaired)
        XCTAssertEqual(used.object(ObjectID(4)).dictionaryValue?["Used"], .bool(true))
    }

    /// 7.5.2: other data before the header, offsets counting from the header or the start.
    func testBytesBeforeTheHeader() throws {
        let plain = build([catalog, tree, page()])
        let data = Data("JUNKJUNK\n".utf8) + plain
        let document = try Document(data: data)
        XCTAssertFalse(document.file!.wasRepaired, "\(document.file!.warnings)")
        let id = try document.page(at: 0).addAnnotation(square)
        let saved = try document.savedData()
        let back = try Document(data: saved)
        XCTAssertFalse(back.file!.wasRepaired)
        XCTAssertEqual(try back.page(at: 0).annotationIDs, [id])
        // Other readers find the update where it says.
        XCTAssertFalse(try PDFFile(data: saved.dropFirst(9).reduce(into: Data()) { $0.append($1) }).wasRepaired)
    }

    /// 7.5.8.4: the table's entry, then its /XRefStm's.
    func testHybridTableComesFirst() throws {
        var out = "%PDF-1.5\n", at: [Int: Int] = [:]
        for (number, body) in [catalog, tree, page("/PieceInfo 4 0 R"), (4, "<</V(table)>>")] {
            at[number] = out.utf8.count
            out += "\(number) 0 obj\n\(body)\nendobj\n"
        }
        let other = out.utf8.count
        out += "4 0 obj\n<</V(stream)>>\nendobj\n"
        let xrefStream = out.utf8.count
        out += "6 0 obj\n" + stream("/Type/XRef/Size 7/W[1 2 1]/Index[4 1]/Filter/ASCIIHexDecode", String(format: "01%04X00>", other)) + "\nendobj\n"
        let table = out.utf8.count
        out += "xref\n0 5\n0000000000 65535 f\r\n" + (1...4).map { String(format: "%010ld 00000 n\r\n", at[$0]!) }.joined()
        out += "trailer\n<</Size 7/Root 1 0 R/XRefStm \(xrefStream)>>\nstartxref\n\(table)\n%%EOF\n"
        XCTAssertEqual(try Document(data: Data(out.utf8)).object(ObjectID(4)).dictionaryValue?["V"]?.textValue, "table")
    }

    /// Of an object's copies, a scan takes the last in the file, in a stream or not.
    func testRepairTakesTheNewestCopy() throws {
        func inStream(_ number: Int, _ value: String) -> (Int, String) { (number, stream("/Type/ObjStm/N 1/First 4", "4 0 <</V(\(value))>>")) }
        for (objects, newest) in [([inStream(5, "old"), inStream(6, "new")], "new"), ([(4, "<</V(old)>>"), inStream(5, "new")], "new"),
                                  ([inStream(5, "old"), (4, "<</V(new)>>")], "new")] {
            var out = "%PDF-1.7\n"
            for (number, body) in [catalog, tree, page("/PieceInfo 4 0 R")] + objects { out += "\(number) 0 obj\n\(body)\nendobj\n" }
            let document = try Document(data: Data((out + "trailer\n<</Root 1 0 R>>\n").utf8))
            XCTAssertTrue(document.file!.wasRepaired)
            XCTAssertEqual(document.object(ObjectID(4)).dictionaryValue?["V"]?.textValue, newest)
        }
    }

    /// An update whose /Prev, or /XRefStm, leads nowhere: the older objects are found by a scan.
    func testLostSectionsAreDamage() throws {
        for lost in ["/Prev 99999999", "/Prev 5", "/Prev 0", "/XRefStm 99999999"] {
            var out = "%PDF-1.7\n", at: [Int] = []
            for (number, body) in [catalog, tree, page("/Annots[4 0 R]"), (4, "<</Type/Annot/Subtype/Text/Rect[0 0 9 9]/Contents(old)>>")] {
                at.append(out.utf8.count)
                out += "\(number) 0 obj\n\(body)\nendobj\n"
            }
            let table = out.utf8.count
            out += "xref\n0 4\n0000000000 65535 f\r\n" + at.prefix(3).map { String(format: "%010ld 00000 n\r\n", $0) }.joined()
            out += "trailer\n<</Size 5/Root 1 0 R\(lost)>>\nstartxref\n\(table)\n%%EOF\n"
            let document = try Document(data: Data(out.utf8))
            XCTAssertTrue(document.file!.wasRepaired, lost)
            XCTAssertEqual(try document.page(at: 0).annotations.first?.contents, "old", lost)
        }
    }

    /// What a repaired file can't have read is known too: a new file isn't written without it.
    func testRepairedFilesKnowWhatTheyLost() throws {
        let inStream = stream("/Type/ObjStm/N 1/First 4/Filter/Unheard", "4 0 <</Keep(yes)>>")
        for lost in [(4, "<</A > /Keep(yes)>>"), (5, inStream)] {
            var out = "%PDF-1.7\n"
            for (number, body) in [catalog, tree, page("/PieceInfo 4 0 R"), lost] { out += "\(number) 0 obj\n\(body)\nendobj\n" }
            let document = try Document(data: Data((out + "trailer\n<</Root 1 0 R>>\n").utf8))
            XCTAssertTrue(document.file!.wasRepaired)
            XCTAssertTrue(document.isUnreadable(ObjectID(4)))
            XCTAssertThrowsError(try document.rewrittenData())
            XCTAssertThrowsError(try Document().importPages([0], of: document, at: 0))
        }
    }

    /// Flate data without its final block: what is in it is whole.
    func testObjectStreamsWithoutAnEndMarker() throws {
        for (value, readable) in [("<</Keep(yes)>>", true), ("12", false)] {
            let plain = Array("4 0 \(value)".utf8)
            // A stored block, not marked the last one (RFC 1951, 3.2.4).
            let deflated = [0x78, 0x9C, 0x00, UInt8(plain.count), 0, ~UInt8(plain.count), 0xFF] + plain
            let hex = deflated.map { String(format: "%02X", $0) }.joined() + ">"
            let document = try Document(data: compressed("/N 1/First 4/Filter[/ASCIIHexDecode/FlateDecode]", hex))
            XCTAssertEqual(document.object(ObjectID(4)).isNull, !readable)
            XCTAssertEqual(document.isUnreadable(ObjectID(4)), !readable)
        }
    }

    // MARK: Writing

    /// A reference to an object the file doesn't have stays one: no new object takes its number.
    func testDanglingReferencesStayDangling() throws {
        let document = try Document(data: build([catalog, tree, page("/Annots[4 0 R]/PieceInfo 6 0 R")], size: 4))
        let id = document.add(.dictionary(["Private": .text("unrelated")]))
        XCTAssertEqual(id, ObjectID(5))
        XCTAssertEqual(document.add(.null), ObjectID(7))
        var catalog = try document.catalog
        catalog["PieceInfo"] = .reference(id)
        document.set(document.catalogID!, to: .dictionary(catalog))
        let saved = try Document(data: try document.savedData())
        XCTAssertTrue(saved.object(try saved.page(at: 0).annotationIDs[0]).isNull)
    }

    func testRealsKeepTheirDigits() throws {
        let document = try Document(data: build([catalog, tree, page("/Tiny[1.23456789 0.0000001]")]))
        try document.setRotation(90, ofPage: 0)
        let saved = try Document(data: try document.savedData())
        XCTAssertEqual(try saved.page(at: 0).dictionary["Tiny"], .array([.real(1.23456789), .real(0.0000001)]))
    }

    /// /Size is the highest number + 1 (Table 15), and the free list keeps earlier entries.
    func testSizeAndFreeList() throws {
        let document = try Document(data: Fixtures.data("updated-classic.pdf"))
        let page = try document.page(at: 0)
        try page.removeAnnotation(try XCTUnwrap(page.annotations.last?.id))
        _ = document.add(.text("unused"))
        let saved = try document.savedData()
        let file = try PDFFile(data: saved)
        XCTAssertEqual(file.trailer.integer("Size"), file.entries.keys.max()! + 1)
        let tail = String(decoding: saved.suffix(from: document.file!.data.count), as: UTF8.self)
        XCTAssertTrue(tail.contains("0000000012 65535 f"), tail)
        XCTAssertTrue(tail.contains("0000000010 00001 f"), "12 leads to 10, freed before: \(tail)")
        if let complaints = Mutool.complaints(about: Fixtures.write(saved, "free list.pdf")) { XCTAssertEqual(complaints, "") }
    }

    func testIdentifierGivenByReference() throws {
        let document = try Document(data: build([catalog, tree, page(), (4, "[<01> <02>]")], trailer: "/ID 4 0 R"))
        try document.setRotation(90, ofPage: 0)
        let id = try PDFFile(data: try document.savedData()).trailer["ID"]?.arrayValue
        XCTAssertEqual(id?.first?.stringValue?.bytes, [1])
    }

    /// PDF/A: /Info's date and the metadata's agree (ISO 19005-1, 6.7.3).
    func testModificationDateInMetadataWithoutOne() throws {
        let xmp = "<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about=''/></rdf:RDF></x:xmpmeta>"
        let document = try Document(data: build([(1, "<</Type/Catalog/Pages 2 0 R/Metadata 4 0 R>>"), tree, page(), (4, stream("/Type/Metadata/Subtype/XML", xmp))]))
        document.setModificationDate(Date())
        let saved = try Document(data: document.savedData())
        let metadata = try saved.decodedData(of: try XCTUnwrap(saved.object(ObjectID(4)).streamValue))
        XCTAssertTrue(String(decoding: metadata, as: UTF8.self).contains("<xmp:ModifyDate>"))
        XCTAssertTrue(XMLParser(data: metadata).parse())
    }

    /// The dates metadata has are changed where they are, under whatever prefix and in
    /// either kind of quotes: none is added beside them.
    func testModificationDateInOlderMetadata() throws {
        let old = "2001-01-01T00:00:00Z"
        for (attributes, content) in [("xmlns:xap='http://ns.adobe.com/xap/1.0/'", "<xap:ModifyDate>\(old)</xap:ModifyDate><xap:MetadataDate>\(old)</xap:MetadataDate>"),
                                      ("xmlns:xmp='http://ns.adobe.com/xap/1.0/' xmp:ModifyDate='\(old)'", ""),
                                      ("xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:ModifyDate=\"\(old)\"", ""),
                                      ("xmlns:xmp='http://ns.adobe.com/xap/1.0/'", "<xmp:ModifyDate/>")] {
            let xmp = "<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about='' \(attributes)>\(content)</rdf:Description></rdf:RDF></x:xmpmeta>"
            let document = try Document(data: build([(1, "<</Type/Catalog/Pages 2 0 R/Metadata 4 0 R>>"), tree, page(), (4, stream("/Type/Metadata/Subtype/XML", xmp))]))
            document.setModificationDate(Date(timeIntervalSince1970: 1_796_126_400))
            let data = try document.decodedData(of: try XCTUnwrap(document.object(ObjectID(4)).streamValue))
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(XMLParser(data: data).parse(), text)
            XCTAssertFalse(text.contains("2001"), text)
            XCTAssertTrue(text.contains("2026-12-01"), text)
            XCTAssertEqual(text.components(separatedBy: "ModifyDate").count - 1, content.isEmpty ? 1 : 2, text)
        }
    }

    /// A small file with high object numbers: the free list's links don't fit an offset's width.
    func testFreeListOfHighNumbers() throws {
        var out = "%PDF-1.5\n", at: [Int: Int] = [:]
        for (number, body) in [catalog, tree, page("/Annots[70000 0 R 70001 0 R]"), (70000, "<</Type/Annot/Subtype/Square/Rect[0 0 9 9]>>"),
                               (70001, "<</Type/Annot/Subtype/Square/Rect[0 0 9 9]>>")] {
            at[number] = out.utf8.count
            out += "\(number) 0 obj\n\(body)\nendobj\n"
        }
        let start = out.utf8.count
        at[4] = start
        let rows = "00000000" + [1, 2, 3, 4, 70000, 70001].map { String(format: "01%04X00", at[$0]!) }.joined() + ">"
        out += "4 0 obj\n" + stream("/Type/XRef/Size 70002/W[1 2 1]/Index[0 5 70000 2]/Root 1 0 R/Filter/ASCIIHexDecode", rows) + "\nendobj\nstartxref\n\(start)\n%%EOF\n"
        let document = try Document(data: Data(out.utf8))
        try document.page(at: 0).removeAnnotation(ObjectID(70000))
        try document.page(at: 0).removeAnnotation(ObjectID(70001))
        XCTAssertEqual(try PDFFile(data: document.savedData()).freeListHead, 70000)
    }

    // MARK: Pages, forms, drawings

    func testAPageImportedTwiceSharesNothing() throws {
        let source = try Fixtures.document("classic.pdf"), document = Document()
        let result = try document.importPages([0, 1, 0], of: source, at: 0)
        XCTAssertEqual(try document.pageIDs, result.pageIDs)
        let first = try document.page(at: 0).annotationIDs, again = try document.page(at: 2).annotationIDs
        XCTAssertEqual(first.count, again.count)
        XCTAssertFalse(first.isEmpty)
        XCTAssertTrue(Set(first).isDisjoint(with: again))
        XCTAssertEqual(SaveAudit.problems(saved: try document.rewrittenData(), previous: nil).map(\.message), [])
    }

    /// The second copy of a page has its links too, to the first copies of the others.
    func testAPageImportedTwiceKeepsItsLinks() throws {
        let source = try Fixtures.document("links.pdf"), document = Document()
        let pages = Array(0..<(try source.pageCount))
        XCTAssertEqual(try document.importPages(pages, of: source, at: 0).droppedLinks, [])
        let again = Document()
        let result = try again.importPages(pages + [0], of: source, at: 0)
        XCTAssertEqual(result.droppedLinks, [])
        func targets(_ page: Int) throws -> [Int] {
            try again.page(at: page).annotations.filter { $0.subtype == "Link" }.compactMap { link in
                let destination = link.dictionary["Dest"] ?? again.value("A", in: link.dictionary)?.dictionaryValue?["D"]
                return try destination.flatMap { again.resolve($0).arrayValue?.first?.referenceValue }.flatMap { try again.pageIndex(of: $0) }
            }
        }
        let last = pages.count
        XCTAssertFalse(try targets(0).isEmpty)
        XCTAssertEqual(try targets(last), try targets(0).map { $0 == 0 ? last : $0 })
    }

    /// Replies to a removed comment stay, as comments of their own; a status set on it doesn't show.
    func testRepliesOutliveTheirComment() throws {
        let document = try Fixtures.document("classic.pdf"), page = try document.page(at: 0)
        let note = try page.addAnnotation(.text(rect: CGRect(x: 0, y: 0, width: 20, height: 20), contents: "note"))
        var reply = Annotation.text(rect: CGRect(x: 0, y: 0, width: 20, height: 20), contents: "reply")
        reply.replyTo = note
        reply.replyType = "R"
        let replyID = try page.addAnnotation(reply)
        reply.contents = "reply to the reply"
        reply.replyTo = replyID
        let second = try page.addAnnotation(reply)
        try page.removeAnnotation(note)
        XCTAssertEqual(try page.annotation(replyID).contents, "reply")
        XCTAssertNil(try page.annotation(replyID).replyTo)
        XCTAssertNil(try page.annotation(replyID).replyType)
        XCTAssertEqual(try page.annotation(second).replyTo, replyID)
    }

    func testHiddenLayersStayHidden() throws {
        let source = try Document(data: build([
            (1, "<</Type/Catalog/Pages 2 0 R/OCProperties<</OCGs[5 0 R 6 0 R 7 0 R]/D<</OFF[5 0 R]/Order[(All)[5 0 R 6 0 R 7 0 R]]/Locked[6 0 R]>>>>>>"), tree,
            page("/Contents 4 0 R/Resources<</Properties<</L 5 0 R/M 6 0 R>>>>"), (4, stream("", "/OC /L BDC 1 0 0 rg 0 0 300 300 re f EMC")),
            (5, "<</Type/OCG/Name(Hidden)>>"), (6, "<</Type/OCG/Name(Shown)>>"), (7, "<</Type/OCG/Name(Elsewhere)>>")]))
        for target in [Document(), try Fixtures.document("classic.pdf"), source] {
            let at = try target.pageCount
            try target.importPages([0], of: source, at: at)
            let saved = try target.savedData(), back = try Document(data: saved)
            let properties = try XCTUnwrap(back.value("OCProperties", in: back.catalog)?.dictionaryValue)
            let names = properties["OCGs"]?.arrayValue?.compactMap { back.resolve($0).dictionaryValue?["Name"]?.textValue } ?? []
            XCTAssertEqual(names.suffix(2), ["Hidden", "Shown"])
            let off = properties["D"]?.dictionaryValue?["OFF"]?.arrayValue?.compactMap { back.resolve($0).dictionaryValue?["Name"]?.textValue }
            XCTAssertEqual(Set(off ?? []), ["Hidden"])
            let pixels = renderPages(saved)[at]
            XCTAssertEqual(pixels[pixels.startIndex + 60 * 4 + 80 * 480 + 1], 255, "the hidden layer is drawn")
        }
    }

    /// A page that can't be read isn't dropped by a new page tree.
    func testUnreadablePagesArentDropped() throws {
        let document = try Document(data: build([catalog, (2, "<</Type/Pages/Kids[3 0 R 9 0 R 4 0 R]/Count 3>>"), page(),
                                                 (4, "<</Type/Page/Parent 2 0 R/MediaBox[0 0 10 10]>>"), (9, "<</Type/Page > >>")]))
        XCTAssertThrowsError(try document.setPageOrder([1, 0]))
    }

    func testDirectAnnotationsKeepTheirPlace() throws {
        let document = try Document(data: build([catalog, tree, page("/Annots[<</Subtype/Square/Rect[0 0 5 5]/NM(direct)>> 4 0 R]"),
                                                 (4, "<</Type/Annot/Subtype/Square/Rect[0 0 9 9]/NM(ref)>>")]))
        let added = try document.page(at: 0).addAnnotation(square)
        let list = try document.page(at: 0).dictionary["Annots"]?.arrayValue
        XCTAssertEqual(list?.first?.dictionaryValue?["NM"]?.textValue, "direct")
        XCTAssertEqual(list?.dropFirst().compactMap(\.referenceValue), [ObjectID(4), added])
    }

    func testRichTextValueGoesWithTheText() throws {
        let document = try Document(data: build([(1, "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R]>>>>"), tree, page("/Annots[4 0 R]"),
                                                 (4, "<</Type/Annot/Subtype/Widget/FT/Tx/T(a)/V(old)/RV(<p>old</p>)/Ff 33554432/Rect[0 0 9 9]>>")]))
        _ = try document.setValue(.text("new"), of: try XCTUnwrap(document.acroForm?.field(named: "a")))
        XCTAssertNil(document.object(ObjectID(4)).dictionaryValue?["RV"])
    }

    func testDrawingsWithValuesByReference() throws {
        let source = try Document(data: build([catalog, tree, page("/Contents 4 0 R"), (4, stream("/Filter 5 0 R", "30203020313020313020726520660A>")),
                                               (5, "/ASCIIHexDecode"), (6, stream("/Type/XObject/Subtype/Form/BBox 7 0 R", "0 0 10 10 re f")), (7, "[0 0 8 0 R 10]"), (8, "10")]))
        let document = try Fixtures.document("classic.pdf")
        let id = try Appearance.importing(page: 0, of: source, into: document)
        XCTAssertEqual(document.object(id).streamValue?.dictionary["Filter"], .name("ASCIIHexDecode"))
        XCTAssertEqual(try Document(data: Appearance.standalonePage(of: ObjectID(6), in: source)).page(at: 0).mediaBox,
                       CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    func testCloudyBordersAreDrawn() throws {
        let document = Document()
        for subtype: PDFName in ["Square", "Circle"] {
            var shape = Annotation.shape(subtype, rect: CGRect(x: 0, y: 0, width: 100, height: 60), color: [1, 0, 0])
            shape.dictionary["BE"] = .dictionary(["S": .name("C"), "I": .integer(1)])
            let content = try XCTUnwrap(document.object(try Appearance.drawShape(shape, in: document)).streamValue).decodedData()
            XCTAssertGreaterThan(String(decoding: content, as: UTF8.self).components(separatedBy: " c\n").count, 20)
        }
    }
}
