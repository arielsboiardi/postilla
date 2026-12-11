// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
import XCTest
@testable import Palimpsest

enum Fixtures {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    /// Tests/Output: every test's results, to open in Preview, Acrobat or mutool.
    static let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Output")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func document(_ name: String) throws -> Document {
        try Document(data: data(name))
    }

    /// Fixtures that read without repair and aren't encrypted.
    static let writable = ["classic.pdf", "classic-subsections.pdf", "xref-stream.pdf", "xref-stream-predictor.pdf",
                           "hybrid.pdf", "updated-classic.pdf", "updated-stream.pdf", "inherited.pdf",
                           "annots-indirect.pdf", "form.pdf", "signed.pdf", "links.pdf", "coregraphics.pdf",
                           "pdfkit-saved.pdf"]
    static let damaged = ["broken-offsets.pdf", "broken-no-xref.pdf", "broken-truncated.pdf"]

    @discardableResult
    static func write(_ data: Data, _ name: String) -> URL {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = output.appendingPathComponent(name)
        try? data.write(to: url)
        return url
    }
}

enum Mutool {
    static let path = ["/opt/homebrew/bin/mutool", "/usr/local/bin/mutool", "/usr/bin/mutool"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// What mutool prints on stderr when it reads the whole file and writes it again; nil
    /// if mutool isn't installed.
    static func complaints(about url: URL) -> String? {
        guard let path else { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: out) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["clean", url.path, out.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = Pipe()
        try? process.run()
        process.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines) + (process.terminationStatus == 0 ? "" : " (exit \(process.terminationStatus))")
    }
}

/// Renders each page's content (not its annotations) with Core Graphics.
func renderPages(_ data: Data) -> [Data] {
    guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return [] }
    return (0..<document.numberOfPages).compactMap { index in
        guard let page = document.page(at: index + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let width = 120, height = 160
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / max(box.width, 1), y: CGFloat(height) / max(box.height, 1))
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.data.map { Data(bytes: $0, count: width * height * 4) }
    }
}

extension XCTestCase {
    /// The checks every written file must pass (DESIGN.md, test plan):
    /// 1. the original bytes are untouched; 2. Palimpsest reads it back without repair;
    /// 3. mutool reads it without complaint; 4. PDFKit and Core Graphics open it, with
    /// `pages` pages; 5. page content renders as before (when `samePages`); 6. it keeps the
    /// rules every save must keep (`SaveAudit`).
    func checkSaved(_ saved: Data, original: Data, name: String, pages: Int? = nil, samePages: Bool = true,
                    incremental: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = Fixtures.write(saved, name)
        if incremental {
            XCTAssertEqual(saved.prefix(original.count), original, "original bytes changed", file: file, line: line)
        }
        let reread = try PDFFile(data: saved)
        XCTAssertFalse(reread.wasRepaired, "needed repair: \(reread.warnings)", file: file, line: line)
        assertSound(saved, after: incremental ? original : nil, name, file: file, line: line)
        let count = try Document(file: reread).pageCount
        if let pages { XCTAssertEqual(count, pages, file: file, line: line) }
        if let complaints = Mutool.complaints(about: url) {
            XCTAssertEqual(complaints, "", "mutool complained about \(name)", file: file, line: line)
        }
        guard let provider = CGDataProvider(data: saved as CFData), let cg = CGPDFDocument(provider) else {
            return XCTFail("Core Graphics can't open \(name)", file: file, line: line)
        }
        XCTAssertEqual(cg.numberOfPages, count, file: file, line: line)
        #if canImport(PDFKit)
        XCTAssertEqual(PDFDocument(data: saved)?.pageCount, count, "PDFKit can't open \(name)", file: file, line: line)
        #endif
        if samePages {
            XCTAssertEqual(renderPages(saved), renderPages(original), "page content changed", file: file, line: line)
        }
    }
}

/// A save that keeps the rules every save must keep (`SaveAudit`): `saved` as an update of
/// `previous`, or as a new file.
func assertSound(_ saved: Data, after previous: Data?, _ name: String = "the save",
                 file: StaticString = #filePath, line: UInt = #line) {
    let problems = SaveAudit.problems(saved: saved, previous: previous)
    XCTAssertTrue(problems.isEmpty, "\(name): " + problems.map(\.description).joined(separator: "; "), file: file, line: line)
}
