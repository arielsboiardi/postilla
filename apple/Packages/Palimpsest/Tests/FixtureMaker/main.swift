// SPDX-License-Identifier: GPL-3.0-or-later
//
// Writes Palimpsest's test fixtures, byte by byte, without Palimpsest itself: the writer
// is never tested against its own output. Run from the package folder:
//
//     swift run palimpsest-fixtures Tests/PalimpsestTests/Fixtures
//
// A few fixtures are made with mutool (xref-stream.pdf, encrypted.pdf), Core Graphics
// (coregraphics.pdf, appearance-drawing.pdf) and PDFKit (pdfkit-saved.pdf). Everything
// written here has fixed dates and IDs and a neutral author, so running it again gives
// the same bytes (the mutool, Core Graphics and PDFKit files excepted).

import Compression
import CoreGraphics
import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/PalimpsestTests/Fixtures")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func save(_ name: String, _ data: Data) {
    try! data.write(to: folder.appendingPathComponent(name))
    print("wrote \(name) (\(data.count) bytes)")
}

func find(_ pattern: String, in bytes: [UInt8], from start: Int = 0) -> Int? {
    let p = Array(pattern.utf8)
    guard bytes.count >= p.count else { return nil }
    var i = start
    while i <= bytes.count - p.count {
        if Array(bytes[i..<(i + p.count)]) == p { return i }
        i += 1
    }
    return nil
}

// MARK: A raw file builder

final class Builder {
    var out: [UInt8] = []
    /// Objects written since the last cross-reference section: number → (offset, generation).
    var section: [Int: (offset: Int, generation: Int)] = [:]
    /// Where the last cross-reference section starts.
    var lastXref = 0

    init(version: String = "1.7") {
        raw("%PDF-\(version)\n%")
        out += [0xE2, 0xE3, 0xCF, 0xD3, 0x0A]
    }

    init(continuing data: Data, lastXref: Int) {
        out = [UInt8](data)
        self.lastXref = lastXref
    }

    func raw(_ text: String) { out += Array(text.utf8) }

    func obj(_ n: Int, _ body: String, generation: Int = 0) {
        section[n] = (out.count, generation)
        raw("\(n) \(generation) obj\n\(body)\nendobj\n")
    }

    func stream(_ n: Int, _ dictionary: String, _ data: [UInt8]) {
        section[n] = (out.count, 0)
        raw("\(n) 0 obj\n<<\(dictionary) /Length \(data.count)>>\nstream\n")
        out += data
        raw("\nendstream\nendobj\n")
    }

    /// A classic table listing the section's objects and object 0, plus `free` entries;
    /// then the trailer and startxref. `shift` moves every offset (to damage the file).
    func table(trailer: String, free: [(number: Int, next: Int, generation: Int)] = [], shift: Int = 0) {
        let offset = out.count
        var lines: [Int: String] = [:]
        lines[0] = String(format: "%010d %05d f\r\n", free.first?.number ?? 0, 65535)
        for (n, e) in section { lines[n] = String(format: "%010d %05d n\r\n", e.offset + shift, e.generation) }
        for f in free { lines[f.number] = String(format: "%010d %05d f\r\n", f.next, f.generation) }
        raw("xref\n")
        for run in runs(lines.keys.sorted()) {
            raw("\(run[0]) \(run.count)\n")
            for n in run { raw(lines[n]!) }
        }
        raw("trailer\n\(trailer)\nstartxref\n\(offset)\n%%EOF\n")
        section = [:]
        lastXref = offset
    }

    enum Row { case free(next: Int, generation: Int), used(offset: Int, generation: Int), compressed(stream: Int, index: Int) }

    /// A cross-reference stream object `n` listing the section's objects, `extra` rows and
    /// itself, with field widths `w`. With `predictor`: Flate with a PNG Up predictor;
    /// otherwise uncompressed. Writes startxref when `finish`.
    @discardableResult
    func xrefStream(_ n: Int, extra: [Int: Row], w: [Int], keys: String, predictor: Bool = false, finish: Bool = true) -> Int {
        let offset = out.count
        var rows = extra
        for (number, e) in section { rows[number] = .used(offset: e.offset, generation: e.generation) }
        rows[n] = .used(offset: offset, generation: 0)
        var data: [UInt8] = []
        var index: [Int] = []
        for run in runs(rows.keys.sorted()) {
            index += [run[0], run.count]
            for number in run {
                let fields: [Int]
                switch rows[number]! {
                case .free(let next, let g): fields = [0, next, g]
                case .used(let o, let g): fields = [1, o, g]
                case .compressed(let s, let i): fields = [2, s, i]
                }
                for (value, width) in zip(fields, w) {
                    for k in stride(from: width - 1, through: 0, by: -1) { data.append(UInt8((value >> (8 * k)) & 0xFF)) }
                }
            }
        }
        var dictionary = "/Type /XRef /W [\(w.map(String.init).joined(separator: " "))] /Index [\(index.map(String.init).joined(separator: " "))] \(keys)"
        if predictor {
            let columns = w.reduce(0, +)
            var predicted: [UInt8] = []
            var previous = [UInt8](repeating: 0, count: columns)
            for start in stride(from: 0, to: data.count, by: columns) {
                let row = Array(data[start..<(start + columns)])
                predicted.append(2) // Up
                for k in 0..<columns { predicted.append(row[k] &- previous[k]) }
                previous = row
            }
            data = zlib(predicted)
            dictionary += " /Filter /FlateDecode /DecodeParms <</Predictor 12 /Columns \(columns)>>"
        }
        stream(n, dictionary, data)
        section = [:]
        if finish {
            raw("startxref\n\(offset)\n%%EOF\n")
            lastXref = offset
        }
        return offset
    }

    var data: Data { Data(out) }
}

func runs(_ sorted: [Int]) -> [[Int]] {
    var result: [[Int]] = []
    for n in sorted {
        if let last = result.last?.last, last + 1 == n { result[result.count - 1].append(n) } else { result.append([n]) }
    }
    return result
}

/// zlib data: header, raw deflate (Compression), Adler-32.
func zlib(_ input: [UInt8]) -> [UInt8] {
    let capacity = input.count + 1024
    var buffer = [UInt8](repeating: 0, count: capacity)
    let count = compression_encode_buffer(&buffer, capacity, input, input.count, nil, COMPRESSION_ZLIB)
    var a: UInt32 = 1, b: UInt32 = 0
    for byte in input { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
    let adler = b << 16 | a
    return [0x78, 0x9C] + buffer[0..<count] + [UInt8(adler >> 24), UInt8(adler >> 16 & 0xFF), UInt8(adler >> 8 & 0xFF), UInt8(adler & 0xFF)]
}

let fixedID = "[<0123456789ABCDEF0123456789ABCDEF> <0123456789ABCDEF0123456789ABCDEF>]"
let info = "<</Title (Palimpsest test) /Author (NoteIt tests) /Producer (palimpsest-fixtures) /CreationDate (D:20261201120000Z)>>"
func content(_ text: String) -> [UInt8] { Array("BT /F1 24 Tf 72 700 Td (\(text)) Tj ET".utf8) }
let font = "<</Type /Font /Subtype /Type1 /BaseFont /Helvetica>>"

// MARK: classic.pdf

/// Two pages, a sticky note with a popup on page 1, a highlight on page 2. Info is last.
func classic(shift: Int = 0) -> Builder {
    let b = Builder(version: "1.4")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792]>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 7 0 R>>>> /Contents 5 0 R /Annots [8 0 R 9 0 R]>>")
    b.obj(4, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 7 0 R>>>> /Contents 6 0 R /Annots [10 0 R]>>")
    b.stream(5, "", content("Page 1"))
    b.stream(6, "", content("Page 2"))
    b.obj(7, font)
    b.obj(8, "<</Type /Annot /Subtype /Text /Rect [72 600 96 624] /Contents (A note) /T (NoteIt tests) /NM (note-1) /C [1 1 0] /P 3 0 R /Popup 9 0 R /F 28>>")
    b.obj(9, "<</Type /Annot /Subtype /Popup /Rect [100 500 300 600] /Parent 8 0 R>>")
    b.obj(10, "<</Type /Annot /Subtype /Highlight /Rect [70 695 160 725] /QuadPoints [70 725 160 725 70 695 160 695] /C [1 0.9 0.2] /NM (highlight-1) /P 4 0 R /F 4>>")
    b.obj(11, info)
    b.table(trailer: "<</Size 12 /Root 1 0 R /Info 11 0 R /ID \(fixedID)>>", shift: shift)
    return b
}
let classicBuilder = classic()
let classicData = classicBuilder.data
save("classic.pdf", classicData)

// MARK: classic-subsections.pdf

do {
    let b = Builder(version: "1.4")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [10 1 R] /Count 1 /MediaBox [0 0 595 842]>>")
    b.stream(3, "", content("Subsections"))
    b.obj(4, font)
    b.obj(10, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 4 0 R>>>> /Contents 3 0 R /Annots [11 0 R]>>", generation: 1)
    b.obj(11, "<</Type /Annot /Subtype /Square /Rect [100 100 200 200] /C [0 0 1] /NM (square-1) /P 10 1 R>>")
    b.obj(12, info)
    b.table(trailer: "<</Size 13 /Root 1 0 R /Info 12 0 R /ID \(fixedID)>>", free: [(5, 0, 1)])
    save("classic-subsections.pdf", b.data)
}

// MARK: xref-stream-predictor.pdf: an object stream, and a predictor

func objectStream(_ o10: String, _ o11: String) -> (dictionary: String, data: [UInt8]) {
    let header = "10 0 11 \(o10.utf8.count + 1) "
    return ("/Type /ObjStm /N 2 /First \(header.utf8.count)", Array((header + o10 + " " + o11).utf8))
}

let streamBuilder: Builder = {
    let b = Builder(version: "1.5")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792]>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 10 0 R>>>> /Contents 4 0 R /Annots [11 0 R]>>")
    b.stream(4, "", content("Object streams"))
    b.obj(5, info)
    let os = objectStream(font, "<</Type /Annot /Subtype /Text /Rect [72 600 96 624] /Contents (In an object stream) /NM (note-os) /P 3 0 R>>")
    b.stream(6, os.dictionary, os.data)
    b.xrefStream(7, extra: [0: .free(next: 0, generation: 65535), 10: .compressed(stream: 6, index: 0),
                            11: .compressed(stream: 6, index: 1)],
                 w: [1, 3, 1], keys: "/Size 12 /Root 1 0 R /Info 5 0 R /ID \(fixedID)", predictor: true)
    return b
}()
let streamData = streamBuilder.data
save("xref-stream-predictor.pdf", streamData)

// MARK: hybrid.pdf

do {
    let b = Builder(version: "1.4")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792]>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 10 0 R>>>> /Contents 4 0 R /Annots [11 0 R]>>")
    b.stream(4, "", content("Hybrid"))
    b.obj(5, info)
    let os = objectStream(font, "<</Type /Annot /Subtype /Text /Rect [72 600 96 624] /Contents (Hybrid note) /NM (note-hybrid) /P 3 0 R>>")
    b.stream(6, os.dictionary, os.data)
    let classicObjects = b.section
    b.section = [:]
    // The stream lists the compressed objects; the table marks them free.
    let streamOffset = b.xrefStream(7, extra: [10: .compressed(stream: 6, index: 0), 11: .compressed(stream: 6, index: 1)],
                                    w: [1, 2, 1], keys: "/Size 12", finish: false)
    b.section = classicObjects
    b.table(trailer: "<</Size 12 /Root 1 0 R /Info 5 0 R /XRefStm \(streamOffset) /ID \(fixedID)>>",
            free: [(10, 11, 0), (11, 0, 0)])
    save("hybrid.pdf", b.data)
}

// MARK: updated-classic.pdf: classic.pdf and two updates

do {
    let b = Builder(continuing: classicData, lastXref: classicBuilder.lastXref)
    // Update 1: the note's text changes; a square is added on page 1.
    b.obj(8, "<</Type /Annot /Subtype /Text /Rect [72 600 96 624] /Contents (A note, changed) /T (NoteIt tests) /NM (note-1) /C [1 1 0] /P 3 0 R /Popup 9 0 R /F 28>>")
    b.obj(12, "<</Type /Annot /Subtype /Square /Rect [300 300 400 400] /C [1 0 0] /NM (square-added) /P 3 0 R>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 7 0 R>>>> /Contents 5 0 R /Annots [8 0 R 9 0 R 12 0 R]>>")
    b.table(trailer: "<</Size 13 /Root 1 0 R /Info 11 0 R /Prev \(b.lastXref) /ID \(fixedID)>>")
    // Update 2: the highlight is deleted.
    b.obj(4, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 7 0 R>>>> /Contents 6 0 R>>")
    b.table(trailer: "<</Size 13 /Root 1 0 R /Info 11 0 R /Prev \(b.lastXref) /ID \(fixedID)>>", free: [(10, 0, 1)])
    save("updated-classic.pdf", b.data)
}

// MARK: updated-stream.pdf: xref-stream-predictor.pdf and an update in a stream

do {
    let b = Builder(continuing: streamData, lastXref: streamBuilder.lastXref)
    // The compressed note is replaced by an uncompressed one; a square is added.
    b.obj(11, "<</Type /Annot /Subtype /Text /Rect [72 600 96 624] /Contents (Updated outside the object stream) /NM (note-os) /P 3 0 R>>")
    b.obj(12, "<</Type /Annot /Subtype /Square /Rect [300 300 400 400] /C [1 0 0] /NM (square-added) /P 3 0 R>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 10 0 R>>>> /Contents 4 0 R /Annots [11 0 R 12 0 R]>>")
    b.xrefStream(13, extra: [:], w: [1, 4, 2], keys: "/Size 14 /Root 1 0 R /Info 5 0 R /Prev \(b.lastXref) /ID \(fixedID)")
    save("updated-stream.pdf", b.data)
}

// MARK: inherited.pdf: a page tree three levels deep

do {
    let b = Builder(version: "1.4")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R 10 0 R] /Count 4 /MediaBox [0 0 612 792] /Resources <</Font <</F1 9 0 R>>>>>>")
    b.obj(3, "<</Type /Pages /Parent 2 0 R /Kids [4 0 R 5 0 R] /Count 3 /Rotate 90>>")
    b.obj(4, "<</Type /Pages /Parent 3 0 R /Kids [6 0 R 7 0 R] /Count 2 /CropBox [36 36 576 756]>>")
    b.obj(5, "<</Type /Page /Parent 3 0 R /Contents 13 0 R>>")
    b.obj(6, "<</Type /Page /Parent 4 0 R /Contents 11 0 R>>")
    b.obj(7, "<</Type /Page /Parent 4 0 R /Contents 12 0 R /Rotate 0>>")
    b.obj(9, font)
    b.obj(10, "<</Type /Page /Parent 2 0 R /Contents 14 0 R /MediaBox [0 0 400 400]>>")
    b.stream(11, "", content("Page 1: rotated, cropped"))
    b.stream(12, "", content("Page 2: cropped"))
    b.stream(13, "", content("Page 3: rotated"))
    b.stream(14, "", content("Page 4: small"))
    b.obj(15, info)
    b.table(trailer: "<</Size 16 /Root 1 0 R /Info 15 0 R /ID \(fixedID)>>", free: [(8, 0, 1)])
    save("inherited.pdf", b.data)
}

// MARK: annots-indirect.pdf: /Annots as an indirect array, a reply, a Replace pair

do {
    let b = Builder(version: "1.6")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792]>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 5 0 R>>>> /Contents 4 0 R /Annots 6 0 R>>")
    b.stream(4, "", content("Replace this word"))
    b.obj(5, font)
    b.obj(6, "[7 0 R 8 0 R 9 0 R 10 0 R 11 0 R]")
    b.obj(7, "<</Type /Annot /Subtype /Text /Rect [400 700 424 724] /Contents (Question) /T (NoteIt tests) /NM (q) /P 3 0 R /Popup 8 0 R>>")
    b.obj(8, "<</Type /Annot /Subtype /Popup /Rect [430 600 600 700] /Parent 7 0 R>>")
    b.obj(9, "<</Type /Annot /Subtype /Text /Rect [400 700 424 724] /Contents (Answer) /T (NoteIt tests) /NM (a) /IRT 7 0 R /RT /R /P 3 0 R>>")
    b.obj(10, "<</Type /Annot /Subtype /Caret /Rect [228 695 240 705] /C [0 0 1] /NM (caret-1) /IT /Replace /Contents (word) /P 3 0 R>>")
    b.obj(11, "<</Type /Annot /Subtype /StrikeOut /Rect [180 695 230 725] /QuadPoints [180 725 230 725 180 695 230 695] /C [0 0 1] /NM (strike-1) /IRT 10 0 R /RT /Group /IT /StrikeOutTextEdit /P 3 0 R>>")
    b.obj(12, info)
    b.table(trailer: "<</Size 13 /Root 1 0 R /Info 12 0 R /ID \(fixedID)>>")
    save("annots-indirect.pdf", b.data)
}

// MARK: form.pdf: text, checkbox, radio and choice fields, and a field tree

func formFile(signed: Bool) -> Builder {
    let b = Builder(version: "1.7")
    let perms = signed ? " /Perms <</DocMDP 40 0 R>>" : ""
    let sig = signed ? " 39 0 R" : ""
    b.obj(1, "<</Type /Catalog /Pages 2 0 R /AcroForm 5 0 R\(perms)>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792]>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Resources <</Font <</F1 6 0 R>>>> /Contents 4 0 R /Annots [10 0 R 11 0 R 13 0 R 31 0 R 21 0 R 22 0 R 23 0 R 30 0 R\(sig)]>>")
    b.stream(4, "", content("Form"))
    b.obj(5, "<</Fields [10 0 R 11 0 R 12 0 R 20 0 R 30 0 R\(sig)] /DA (/Helv 0 Tf 0 g) /DR <</Font <</Helv 6 0 R>>>>>>")
    b.obj(6, "<</Type /Font /Subtype /Type1 /BaseFont /Helvetica /Name /Helv>>")
    // A text field, merged with its widget.
    b.obj(10, "<</Type /Annot /Subtype /Widget /FT /Tx /T (title) /V (Dr) /DA (/Helv 12 Tf 0 g) /Rect [72 650 272 670] /P 3 0 R /F 4 /AP <</N 14 0 R>>>>")
    b.stream(14, "/Type /XObject /Subtype /Form /BBox [0 0 200 20] /Resources <</Font <</Helv 6 0 R>>>>",
             Array("/Tx BMC BT /Helv 12 Tf 0 g 2 5 Td (Dr) Tj ET EMC".utf8))
    // A checkbox, off.
    b.obj(11, "<</Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /Off /AS /Off /Rect [72 600 90 618] /P 3 0 R /F 4 /AP <</N <</Yes 15 0 R /Off 16 0 R>>>>>>")
    b.stream(15, "/Type /XObject /Subtype /Form /BBox [0 0 18 18]", Array("0 0 1 rg 3 3 12 12 re f 0 g 1 1 16 16 re S".utf8))
    b.stream(16, "/Type /XObject /Subtype /Form /BBox [0 0 18 18]", Array("0 g 1 1 16 16 re S".utf8))
    // A field tree: applicant (/FT /Tx) with two text fields, name and email.
    b.obj(12, "<</T (applicant) /FT /Tx /Kids [13 0 R 31 0 R]>>")
    b.obj(13, "<</Type /Annot /Subtype /Widget /T (name) /Parent 12 0 R /DA (/Helv 12 Tf 0 g) /Rect [72 550 272 570] /P 3 0 R /F 4>>")
    b.obj(31, "<</Type /Annot /Subtype /Widget /T (email) /Parent 12 0 R /DA (/Helv 12 Tf 0 g) /Rect [72 520 272 540] /P 3 0 R /F 4>>")
    // A radio group with three widgets: A, B (on), C.
    b.obj(20, "<</FT /Btn /Ff 49152 /T (choice) /V /B /Kids [21 0 R 22 0 R 23 0 R]>>")
    for (n, state, x) in [(21, "A", 72), (22, "B", 102), (23, "C", 132)] {
        b.obj(n, "<</Type /Annot /Subtype /Widget /Parent 20 0 R /AS /\(state == "B" ? state : "Off") /Rect [\(x) 480 \(x + 18) 498] /P 3 0 R /F 4 /AP <</N <</\(state) 24 0 R /Off 25 0 R>>>>>>")
    }
    b.stream(24, "/Type /XObject /Subtype /Form /BBox [0 0 18 18]", Array("0 g 1 1 16 16 re S 6 6 6 6 re f".utf8))
    b.stream(25, "/Type /XObject /Subtype /Form /BBox [0 0 18 18]", Array("0 g 1 1 16 16 re S".utf8))
    // A combo box.
    b.obj(30, "<</Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (country) /Opt [(Italy) (Japan) [(fr) (France)]] /V (Japan) /I [1] /DA (/Helv 12 Tf 0 g) /Rect [72 420 272 440] /P 3 0 R /F 4>>")
    b.obj(7, info)
    return b
}

do {
    let b = formFile(signed: false)
    b.table(trailer: "<</Size 32 /Root 1 0 R /Info 7 0 R /ID \(fixedID)>>", free: [(8, 9, 1), (9, 0, 1)])
    save("form.pdf", b.data)
}

// MARK: signed.pdf: form.pdf with a certification signature (structure only, no real signature)

do {
    let b = formFile(signed: true)
    b.obj(39, "<</Type /Annot /Subtype /Widget /FT /Sig /T (signature) /V 40 0 R /Rect [0 0 0 0] /P 3 0 R /F 132>>")
    let placeholder = "[0 0000000000 0000000000 0000000000]"
    let start = b.out.count
    b.obj(40, "<</Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange \(placeholder) /Contents <\(String(repeating: "0", count: 512))> /M (D:20261201120000Z) /Reference [<</Type /SigRef /TransformMethod /DocMDP /TransformParams <</Type /TransformParams /P 2 /V /1.2>>>>]>>")
    b.table(trailer: "<</Size 41 /Root 1 0 R /Info 7 0 R /ID \(fixedID)>>", free: [(8, 9, 1), (9, 0, 1)])
    var bytes = b.out
    // The signed ranges: everything but the /Contents hex string.
    let contentsAt = find("/Contents <", in: bytes, from: start)! + "/Contents ".utf8.count
    let contentsEnd = contentsAt + 512 + 2
    let range = String(format: "[0 %010d %010d %010d]", contentsAt, contentsEnd, bytes.count - contentsEnd)
    let rangeAt = find(placeholder, in: bytes, from: start)!
    bytes.replaceSubrange(rangeAt..<(rangeAt + placeholder.utf8.count), with: Array(range.utf8))
    save("signed.pdf", Data(bytes))
}

// MARK: links.pdf: three pages, links (explicit and named destinations), outlines

do {
    let b = Builder(version: "1.7")
    b.obj(1, "<</Type /Catalog /Pages 2 0 R /Names <</Dests 20 0 R>> /Outlines 30 0 R>>")
    b.obj(2, "<</Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 /MediaBox [0 0 612 792] /Resources <</Font <</F1 9 0 R>>>>>>")
    b.obj(3, "<</Type /Page /Parent 2 0 R /Contents 6 0 R /Annots [10 0 R 11 0 R]>>")
    b.obj(4, "<</Type /Page /Parent 2 0 R /Contents 7 0 R>>")
    b.obj(5, "<</Type /Page /Parent 2 0 R /Contents 8 0 R>>")
    b.stream(6, "", content("Links: to page 2, to page 3"))
    b.stream(7, "", content("Page 2"))
    b.stream(8, "", content("Page 3"))
    b.obj(9, font)
    b.obj(10, "<</Type /Annot /Subtype /Link /Rect [72 690 200 720] /Border [0 0 0] /Dest [4 0 R /XYZ null null null] /P 3 0 R>>")
    b.obj(11, "<</Type /Annot /Subtype /Link /Rect [220 690 400 720] /Border [0 0 0] /A <</S /GoTo /D (third)>> /P 3 0 R>>")
    b.obj(20, "<</Names [(third) [5 0 R /Fit]]>>")
    b.obj(30, "<</Type /Outlines /First 31 0 R /Last 33 0 R /Count 3>>")
    b.obj(31, "<</Title (One) /Parent 30 0 R /Next 32 0 R /Dest [3 0 R /Fit]>>")
    b.obj(32, "<</Title (Two) /Parent 30 0 R /Prev 31 0 R /Next 33 0 R /Dest [4 0 R /Fit]>>")
    b.obj(33, "<</Title (Three) /Parent 30 0 R /Prev 32 0 R /A <</S /GoTo /D (third)>>>>")
    b.obj(34, info)
    b.table(trailer: "<</Size 35 /Root 1 0 R /Info 34 0 R /ID \(fixedID)>>")
    save("links.pdf", b.data)
}

// MARK: Damaged files

do {
    // Every offset in the table is 7 bytes off.
    save("broken-offsets.pdf", classic(shift: 7).data)
    // No cross-reference table, no trailer, no startxref.
    save("broken-no-xref.pdf", Data(classicData[..<classicBuilder.lastXref]))
    // Cut off in the middle of the last object (Info).
    let infoAt = find("11 0 obj", in: [UInt8](classicData))!
    save("broken-truncated.pdf", Data(classicData[..<(infoAt + 30)]))
}

// MARK: Made by other tools

func run(_ tool: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    try! process.run()
    process.waitUntilExit()
}

if let mutool = ["/opt/homebrew/bin/mutool", "/usr/local/bin/mutool", "/usr/bin/mutool"]
    .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
    let source = folder.appendingPathComponent("classic.pdf").path
    run(mutool, ["clean", "-Z", source, folder.appendingPathComponent("xref-stream.pdf").path])
    print("wrote xref-stream.pdf (mutool clean -Z)")
    run(mutool, ["clean", "-E", "aes-256", "-O", "owner", source, folder.appendingPathComponent("encrypted.pdf").path])
    print("wrote encrypted.pdf (mutool clean -E aes-256)")
} else {
    print("mutool not found: xref-stream.pdf and encrypted.pdf not written")
}

/// A PDF drawn with Core Graphics.
func drawPDF(size: CGSize, pages: Int, draw: (CGContext, Int) -> Void) -> Data {
    let data = NSMutableData()
    var box = CGRect(origin: .zero, size: size)
    let auxiliary: [CFString: Any] = [kCGPDFContextCreator: "palimpsest-fixtures", kCGPDFContextAuthor: "NoteIt tests"]
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, auxiliary as CFDictionary)!
    for page in 0..<pages {
        context.beginPDFPage(nil)
        draw(context, page)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

let coreGraphics = drawPDF(size: CGSize(width: 612, height: 792), pages: 2) { context, page in
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 72, y: 600 - CGFloat(page) * 100, width: 200, height: 100))
}
save("coregraphics.pdf", coreGraphics)

// An annotation appearance as an app draws one: a yellow, half-transparent circle.
save("appearance-drawing.pdf", drawPDF(size: CGSize(width: 24, height: 24), pages: 1) { context, _ in
    context.setAlpha(0.5)
    context.setFillColor(CGColor(red: 1, green: 0.85, blue: 0, alpha: 1))
    context.fillEllipse(in: CGRect(x: 2, y: 2, width: 20, height: 20))
})

#if canImport(PDFKit)
if let document = PDFDocument(data: coreGraphics), let page = document.page(at: 0) {
    let note = PDFAnnotation(bounds: CGRect(x: 300, y: 700, width: 24, height: 24), forType: .text, withProperties: nil)
    note.contents = "Added by PDFKit"
    note.userName = "NoteIt tests"
    page.addAnnotation(note)
    document.documentAttributes = [PDFDocumentAttribute.authorAttribute: "NoteIt tests"]
    if let data = document.dataRepresentation() { save("pdfkit-saved.pdf", data) }
}
#endif
