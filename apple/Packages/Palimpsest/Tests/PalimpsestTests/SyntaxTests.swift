// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import Palimpsest

final class SyntaxTests: XCTestCase {
    private func parse(_ text: String) throws -> PDFObject {
        var parser = Parser(bytes: Array(text.utf8))
        return try parser.parseObject()
    }

    private func roundTrip(_ object: PDFObject, file: StaticString = #filePath, line: UInt = #line) throws {
        let bytes = Serializer.bytes(of: object)
        var parser = Parser(bytes: bytes)
        XCTAssertEqual(try parser.parseObject(), object, String(decoding: bytes, as: UTF8.self), file: file, line: line)
    }

    func testNumbers() throws {
        XCTAssertEqual(try parse("17"), .integer(17))
        XCTAssertEqual(try parse("-98"), .integer(-98))
        XCTAssertEqual(try parse("+3"), .integer(3))
        XCTAssertEqual(try parse("34.5"), .real(34.5))
        XCTAssertEqual(try parse("-.002"), .real(-0.002))
        XCTAssertEqual(try parse("4."), .real(4))
        XCTAssertEqual(try parse("--5"), .integer(-5))
        XCTAssertEqual(try parse("99999999999999999999999").numberValue ?? 0, 1e23, accuracy: 1e9)
        XCTAssertEqual(Serializer.real(0.1 + 0.2), "0.3")
        XCTAssertEqual(Serializer.real(-0.0000001), "0")
        XCTAssertEqual(Serializer.real(612), "612")
    }

    func testStrings() throws {
        XCTAssertEqual(try parse("(a (nested) string)").stringValue?.bytes, Array("a (nested) string".utf8))
        XCTAssertEqual(try parse(#"(\n\r\t\b\f\(\)\\\101\7)"#).stringValue?.bytes, [10, 13, 9, 8, 12, 40, 41, 92, 65, 7])
        XCTAssertEqual(try parse("(line\\\ncontinued)").stringValue?.bytes, Array("linecontinued".utf8))
        XCTAssertEqual(try parse("(cr\r\nlf)").stringValue?.bytes, Array("cr\nlf".utf8))
        XCTAssertEqual(try parse("<48 65 6c6C 6>").stringValue?.bytes, [0x48, 0x65, 0x6C, 0x6C, 0x60])
        XCTAssertEqual(PDFString(text: "Caffè").bytes, Array("Caff".utf8) + [0xE8])
        XCTAssertEqual(PDFString(text: "Caffè").text, "Caffè")
        XCTAssertEqual(PDFString(text: "東京").bytes.prefix(2), [0xFE, 0xFF])
        XCTAssertEqual(PDFString(text: "東京").text, "東京")
        XCTAssertEqual(PDFString(bytes: [0xEF, 0xBB, 0xBF] + Array("ü".utf8)).text, "ü")
        XCTAssertEqual(PDFString(text: "“quoted” – €").text, "“quoted” – €")
        XCTAssertEqual(PDFString(text: "“quoted”").bytes.count, 8)
    }

    func testNames() throws {
        XCTAssertEqual(try parse("/A#20B"), .name(PDFName(bytes: Array("A B".utf8))))
        XCTAssertEqual(try parse("/Type"), .name("Type"))
        var out: [UInt8] = []
        Serializer.writeName(PDFName(bytes: Array("A B#(".utf8)), to: &out)
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "/A#20B#23#28")
    }

    func testContainers() throws {
        let d = try parse("<</Type /Annot /Rect [0 0 10.5 20] /Kid 12 0 R /N null /Empty <<>> % comment\n /S (x)>>")
        guard case .dictionary(let dictionary) = d else { return XCTFail() }
        XCTAssertEqual(dictionary.keys, ["Type", "Rect", "Kid", "Empty", "S"])
        XCTAssertEqual(dictionary["Kid"], .reference(ObjectID(12, 0)))
        XCTAssertNil(dictionary["N"], "a null value is no entry")
        XCTAssertEqual(try parse("[1 2 R 3]"), .array([.reference(ObjectID(1, 2)), .integer(3)]))
    }

    func testReferencesInArrays() throws {
        XCTAssertEqual(try parse("[1 0 R 2 0 R]"), .array([.reference(ObjectID(1)), .reference(ObjectID(2))]))
        XCTAssertEqual(try parse("[1 0 2]"), .array([.integer(1), .integer(0), .integer(2)]))
    }

    func testRoundTrips() throws {
        try roundTrip(.dictionary(["Type": .name("Annot"), "Rect": .rect(CGRect(x: 1.5, y: 2, width: 3, height: 4)),
                                   "Contents": .text("Hello (world) \\ \r\n end"), "NM": .text("東京"),
                                   "Hex": .string(PDFString(bytes: [0, 1, 255], isHex: true)),
                                   "Flag": .bool(false), "Ref": .reference(ObjectID(5, 2)), "Odd": .name(PDFName(bytes: [0x23, 0x20, 0xFF])),
                                   "Nested": .array([.array([]), .dictionary([:]), .real(-0.25)])]))
        var out: [UInt8] = []
        Serializer.indirect(ObjectID(3), .stream(PDFStream(dictionary: ["Length": 999], encodedData: Data("abc endstream".utf8))), to: &out)
        var parser = Parser(bytes: out)
        let (id, value) = try parser.parseIndirectObject()
        XCTAssertEqual(id, ObjectID(3))
        XCTAssertEqual(value.streamValue?.encodedData, Data("abc endstream".utf8))
    }

    func testStreamWithWrongLength() throws {
        let text = "7 0 obj\n<</Length 3>>\nstream\nhello world\nendstream\nendobj"
        var parser = Parser(bytes: Array(text.utf8))
        let (_, value) = try parser.parseIndirectObject()
        XCTAssertEqual(value.streamValue?.encodedData, Data("hello world".utf8))
    }

    func testMalformedInputThrows() {
        for text in ["<</A", "[1 2", "(open", "<4142", ">", "<</A 1 0 R", "]"] {
            XCTAssertThrowsError(try parse(text), "should throw: " + text)
        }
        var deep = String(repeating: "[", count: 200)
        deep += String(repeating: "]", count: 200)
        XCTAssertThrowsError(try parse(deep))
    }

    func testFlate() throws {
        let text = Data(String(repeating: "Palimpsest ", count: 200).utf8)
        let deflated = try Flate.deflate(text)
        XCTAssertLessThan(deflated.count, text.count)
        XCTAssertEqual(try Flate.inflate(deflated), text)
        let stream = PDFStream(data: text)
        XCTAssertEqual(stream.dictionary.name("Filter"), "FlateDecode")
        XCTAssertEqual(try stream.decodedData(), text)
        // Cut short: what could be inflated.
        XCTAssertNoThrow(try Flate.inflate(deflated.prefix(deflated.count / 2)))
    }

    func testPNGPredictor() throws {
        // Two rows of 3 columns, Up filter on the second.
        let raw: [UInt8] = [0, 1, 2, 3, 2, 1, 1, 1]
        let decoded = try Filters.unpredict(Data(raw), ["Predictor": 12, "Columns": 3])
        XCTAssertEqual([UInt8](decoded), [1, 2, 3, 2, 3, 4])
    }

    func testDates() {
        let date = Date(timeIntervalSince1970: 1_796_126_400) // 2026-12-01 12:00:00 UTC
        XCTAssertEqual(PDFString(date: date, timeZone: TimeZone(identifier: "UTC")!).text, "D:20261201120000Z")
        XCTAssertEqual(PDFString(date: date, timeZone: TimeZone(identifier: "Asia/Tokyo")!).text, "D:20261201210000+09'00'")
    }
}
