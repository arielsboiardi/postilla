import Palimpsest
import PalimpsestKit
import PDFKit
import XCTest

/// Documents worked on as people work on them, saved again and again: every tool, links
/// used, pages moved, turned, added and deleted, edits undone across saves, pages made
/// into a new file. Each save must be an update that keeps the rules every save must keep
/// (`SaveAudit`: nothing written that nothing uses or that the file has already, nothing
/// rewritten that no edit asked for, annotations as the standard has them), that mutool
/// reads without complaint, and that PDFKit shows as the screen did.
///
/// Every workflow runs on each document in `apple/TestData` made by another program
/// (pdfLaTeX's slides, XeLaTeX's article, PDFKit's saves), with and without the trial
/// setting "Edit annotations without PDFKit". The saves go to `apple/TestData/Output`,
/// named after the document, the setting and the step.
final class SaveWorkflowTests: XCTestCase {

    /// A document and where on it to work: the page with text, and words on it.
    struct Subject {
        let file: String
        let page: Int
        let highlight: String
        let strike: String
        let replace: String
        let insertAfter: String
    }

    override func setUp() {
        super.setUp()
        // As the app draws: carets and squiggles, which PDFKit doesn't draw, and notes.
        StickyNoteDrawing.install()
    }

    static let subjects = [
        Subject(file: "beamer.pdf", page: 2, highlight: "Gaussian", strike: "orthonormal", replace: "hyperplane", insertAfter: "basis"),
        Subject(file: "article.pdf", page: 0, highlight: "quick brown fox", strike: "lazy", replace: "Pack", insertAfter: "footnotes"),
        Subject(file: "readme-example.pdf", page: 0, highlight: "common currency", strike: "fact", replace: "recieve", insertAfter: "Yet"),
        Subject(file: "export-marks.pdf", page: 0, highlight: "weather", strike: "verbose", replace: "today", insertAfter: "sky"),
    ]

    /// A document opened as `OpenDocument` opens one, with the trial setting or without.
    final class Session {
        let name: String
        let original: Data
        let pdf: PDFDocument
        let editor: EditorState
        let bridge: FileBridge
        let store: EditableFile?
        let undo = UndoManager()
        private(set) var last: Data

        convenience init(_ file: String, trial: Bool) throws {
            try self.init(name: SaveIntegrityTests.stem(file), data: Data(contentsOf: SaveIntegrityTests.data.appendingPathComponent(file)),
                          trial: trial)
        }

        init(name: String, data: Data, trial: Bool) throws {
            self.name = name + (trial ? " trial" : "")
            original = data
            last = original
            if trial {
                let store = try EditableFile.noteIt(data: original)
                self.store = store
                pdf = store.pdf
                editor = EditorState(document: pdf)
                editor.store = store
                bridge = try FileBridge(data: original, document: pdf, options: .noteIt, store: store)
            } else {
                store = nil
                pdf = try XCTUnwrap(PDFDocument(data: original))
                editor = EditorState(document: pdf)
                bridge = try FileBridge(data: original, document: pdf, options: .noteIt)
            }
            // As the document sets it.
            editor.writePages = { [bridge, pdf] indices in try bridge.pdfData(ofPages: indices, of: pdf) }
            undo.groupsByEvent = false
            editor.undoManager = undo
            draw()
        }

        /// Draws every page, as showing it does.
        func draw() {
            for index in 0..<pdf.pageCount {
                _ = pdf.page(at: index)?.thumbnail(of: CGSize(width: 200, height: 260), for: .mediaBox)
            }
        }

        /// One undo step, as one event of the app makes.
        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        /// Saves as the app does and checks the save; later saves build on it.
        @discardableResult
        func save(_ what: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
            draw()
            let label = "\(name) \(what)"
            let saved = try XCTUnwrap(bridge.save(pdf), label, file: file, line: line)
            try SaveIntegrityTests.write(saved.data, as: "\(label).pdf")
            XCTAssertTrue(saved.incremental, "\(label): \(saved.whyWhole ?? "")", file: file, line: line)
            XCTAssertEqual(bridge.unrecordedChanges, [], "\(label): changes no edit recorded", file: file, line: line)
            // Checked whether or not the bridge checks its saves.
            let problems = SaveAudit.problems(saved: saved.data, previous: last)
            XCTAssertEqual(problems, [], "\(label): what a save shouldn't do", file: file, line: line)
            SaveWorkflowTests.assertMutoolReads(saved.data, label, file: file, line: line)
            let reread = try XCTUnwrap(PDFDocument(data: saved.data), label, file: file, line: line)
            XCTAssertEqual(reread.pageCount, pdf.pageCount, label, file: file, line: line)
            SaveWorkflowTests.assertLooksTheSame(pdf, reread, label, file: file, line: line)
            try bridge.didSave(saved.data, document: pdf)
            last = saved.data
            return saved.data
        }
    }

    /// Every page of `saved`, drawn by PDFKit, looks as on `screen`: where they differ,
    /// both pictures are written to the Output folder. Left out: links (PDFKit gives them
    /// a drawing in memory once used, and NoteIt keeps them as the file has them), and
    /// slight differences: PDFKit draws soft shadows (Beamer's) a little
    /// differently once a page has been shown, and an edge drawn from a saved drawing a
    /// little otherwise than the annotation drew it.
    static func assertLooksTheSame(_ screen: PDFDocument, _ saved: PDFDocument, _ label: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        func picture(_ page: PDFPage) -> (bytes: [UInt8], width: Int, height: Int) {
            let box = page.bounds(for: .cropBox)
            let turned = (page.rotation / 90) % 2 != 0
            let (w, h) = (Int((turned ? box.height : box.width).rounded(.up)), Int((turned ? box.width : box.height).rounded(.up)))
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                page.draw(with: .cropBox, to: context)
            }
            return (bytes, w, h)
        }
        func write(_ p: (bytes: [UInt8], width: Int, height: Int), _ name: String) {
            var bytes = p.bytes
            let image = bytes.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: p.width, height: p.height, bitsPerComponent: 8, bytesPerRow: p.width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
            }
            let url = SaveIntegrityTests.data.appendingPathComponent("Output/\(name).png") as CFURL
            guard let destination = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
        for index in 0..<min(screen.pageCount, saved.pageCount) {
            let (a, b) = (picture(screen.page(at: index)!), picture(saved.page(at: index)!))
            let transform = screen.page(at: index)!.transform(for: .cropBox)
            let links = (screen.page(at: index)!.annotations + saved.page(at: index)!.annotations)
                .filter { $0.type == "Link" }.map { $0.bounds.insetBy(dx: -2, dy: -2).applying(transform) }
            guard a.bytes.count == b.bytes.count else {
                XCTFail("\(label): page \(index + 1) has another size", file: file, line: line)
                continue
            }
            var differing = 0
            for i in stride(from: 0, to: a.bytes.count, by: 4) where (0..<3).contains(where: { abs(Int(a.bytes[i + $0]) - Int(b.bytes[i + $0])) > 96 }) {
                let point = CGPoint(x: Double((i / 4) % a.width) + 0.5, y: Double(a.height - 1 - (i / 4) / a.width) + 0.5)
                if !links.contains(where: { $0.contains(point) }) { differing += 1 }
            }
            let share = Double(differing) / Double(a.bytes.count / 4)
            if share >= 0.001 {
                // Known: on a turned page, PDFKit draws a text box made before the turn
                // upright (and wrapped) on screen; its saved drawing turns with the page.
                let page = screen.page(at: index)!
                let options = XCTExpectedFailure.Options()
                options.isEnabled = page.rotation % 360 != 0 && page.annotations.contains { $0.isTextBox }
                XCTExpectFailure("A text box on a turned page shows otherwise on screen than saved", options: options) {
                    XCTFail("\(label): PDFKit shows page \(index + 1) otherwise than the screen (\(share))", file: file, line: line)
                }
                write(a, "\(label) page \(index + 1) screen")
                write(b, "\(label) page \(index + 1) saved")
            }
        }
    }

    /// Writes PDFKit's picture of `page` to the Output folder, as `name`.png.
    static func writePicture(of page: PDFPage, _ name: String) {
        let box = page.bounds(for: .cropBox)
        let turned = (page.rotation / 90) % 2 != 0
        let (w, h) = (Int((turned ? box.height : box.width).rounded(.up)), Int((turned ? box.width : box.height).rounded(.up)))
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        page.draw(with: .cropBox, to: context)
        let url = SaveIntegrityTests.data.appendingPathComponent("Output/\(name).png") as CFURL
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    static func assertMutoolReads(_ data: Data, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let mutool = ["/opt/homebrew/bin/mutool", "/usr/local/bin/mutool"].first(where: FileManager.default.isExecutableFile) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.pdf")
        try? data.write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: mutool)
        process.arguments = ["clean", input.path, dir.appendingPathComponent("out.pdf").path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        guard (try? process.run()) != nil else { return }
        let complaints = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(complaints, "", "\(label): mutool complained", file: file, line: line)
        XCTAssertEqual(process.terminationStatus, 0, "\(label): mutool can't read it", file: file, line: line)
    }

    private static func selection(_ text: String, on page: PDFPage) throws -> PDFSelection {
        let document = try XCTUnwrap(page.document)
        return try XCTUnwrap(document.findString(text, withOptions: .literal).first { $0.pages.first == page },
                             "\"\(text)\" isn't on the page")
    }

    // MARK: Workflows

    /// Every tool on one page, links used, saved; then each kind of thing edited again,
    /// some deleted, and saved; then edits undone across the saves, and saved again; and a
    /// save without edits writes nothing.
    private func annotate(_ subject: Subject, trial: Bool) throws {
        let session = try Session(subject.file, trial: trial)
        let editor = session.editor
        let page = try XCTUnwrap(session.pdf.page(at: subject.page))
        let box = page.bounds(for: .cropBox)
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height) }

        LinkTargetsTests.use(session.pdf)
        session.step { editor.applyMarkup(.highlight, subtype: .highlight, to: try! Self.selection(subject.highlight, on: page)) }
        session.step { editor.applyMarkup(.underline, subtype: .underline, to: try! Self.selection(subject.strike, on: page)) }
        session.step { editor.replaceText(try! Self.selection(subject.replace, on: page)) }
        let caret = try XCTUnwrap(editor.noteEditingAnnotation)
        session.step { caret.contents = "the new text"; editor.noteEditingAnnotation = nil }
        let after = try Self.selection(subject.insertAfter, on: page).bounds(for: page)
        session.step { XCTAssertTrue(editor.insertText(at: CGPoint(x: after.maxX - 1, y: after.midY), on: page)) }
        session.step { editor.addNote(at: at(0.9, 0.9), on: page) }
        let squiggle = (0..<30).map { at(0.1 + Double($0) * 0.01, 0.15 + sin(Double($0) / 3) * 0.05) }
        session.step { editor.addInk(points: squiggle, on: page) }
        session.step { editor.addLine(through: [at(0.5, 0.1), at(0.6, 0.2), at(0.7, 0.12)], on: page) }
        let line = try XCTUnwrap(editor.selectedAnnotation)
        session.step { editor.edit(line, actionName: "Arrows") { AnnotationFactory.setSpline(line.splinePoints!, arrows: .end, of: $0) } }
        session.step { editor.addLine(through: [at(0.75, 0.1), at(0.9, 0.2)], on: page) }
        session.step { editor.addArea(CGRect(origin: at(0.6, 0.6), size: CGSize(width: 60, height: 40)), on: page) }
        session.step {
            editor.addTextBox(topLeft: at(0.1, 0.35), width: nil, text: "A text box", on: page)
            editor.endTextEditing()
        }
        let textBox = try XCTUnwrap(page.annotations.last { $0.isTextBox })
        try session.save("annotated")

        // Again: each kind edited, the text retyped, some deleted.
        let ink = try XCTUnwrap(page.annotations.last { $0.type == "Ink" && !$0.isSpline })
        session.step { editor.edit(ink, actionName: "Colour") { $0.setColor(.systemBlue) } }
        session.step { editor.edit(ink, actionName: "Width") { $0.changeLineWidth(4) } }
        session.step {
            editor.beginTextEditing(textBox)
            editor.textEditorChanged("A text box, typed again")
            editor.endTextEditing()
        }
        let area = try XCTUnwrap(page.annotations.last { $0.type == "Square" })
        session.step { editor.edit(area, actionName: "Colour") { $0.setColor(.systemRed) } }
        let note = try XCTUnwrap(page.annotations.last { $0.type == "Text" })
        session.step { editor.delete(note) }
        let highlight = try XCTUnwrap(page.annotations.first { $0.type == "Highlight" })
        session.step { editor.edit(highlight, actionName: "Colour") { $0.setColor(.systemGreen) } }
        try session.save("edited again")

        // Undone across the saves: the highlight's colour, the note's deletion, the
        // area's colour; then a save without edits.
        session.undo.undo()
        session.undo.undo()
        session.undo.undo()
        XCTAssertTrue(page.annotations.contains { $0.type == "Text" })
        let undone = try session.save("undone")
        XCTAssertEqual(try session.save("saved again"), undone, "a save without edits wrote something")
    }

    /// Pages turned, moved, added and deleted, links used, a note on a moved page; then
    /// undone across the save; then pages made into a new file.
    private func reorganize(_ subject: Subject, trial: Bool) throws {
        let session = try Session(subject.file, trial: trial)
        let editor = session.editor
        let count = session.pdf.pageCount
        XCTAssertGreaterThan(count, 1)
        let page = try XCTUnwrap(session.pdf.page(at: subject.page))
        session.step { editor.addArea(CGRect(x: 40, y: 40, width: 50, height: 30), on: page) }
        session.step { editor.addInk(points: (0..<10).map { CGPoint(x: 60 + Double($0) * 8, y: 90 + Double($0 % 3) * 6) }, on: page) }
        try session.save("before pages")

        session.step { editor.rotatePages([0], by: 90) }
        session.step { _ = editor.movePages([count - 1], to: 0) }
        LinkTargetsTests.use(session.pdf)
        session.step { _ = editor.insertBlankPage(at: 1) }
        let moved = try XCTUnwrap(session.pdf.page(at: 0))
        session.step { editor.addNote(at: CGPoint(x: 30, y: 30), on: moved) }
        if count > 2 { session.step { editor.deletePages([count]) } }   // the last one now
        let pagesEdited = try session.save("pages edited")

        // Undone across the save: the deletion and the note.
        if count > 2 { session.undo.undo() }
        session.undo.undo()
        XCTAssertEqual(session.pdf.pageCount, count + 1)
        let undone = try session.save("pages undone")
        // The page whose deletion was saved is the file's own again, its links as they were.
        let originalPages = try Palimpsest.Document(data: session.original).pageIDs
        let pagesNow = try Palimpsest.Document(data: undone).pageIDs
        if count > 2 {
            XCTAssertTrue(pagesNow.contains(originalPages[count - 2]), "the page brought back is a new one")
        }
        XCTAssertLessThan(undone.count - pagesEdited.count, 20_000, "bringing pages back wrote them anew")

        // Two pages, the one worked on among them, made into a new file.
        let index = session.pdf.index(for: page)
        let made = try XCTUnwrap(editor.pdfData(ofPages: [index, 0]))
        let label = "\(session.name) pages made into a file"
        try SaveIntegrityTests.write(made, as: "\(label).pdf")
        XCTAssertEqual(SaveAudit.problems(saved: made, previous: nil), [], label)
        Self.assertMutoolReads(made, label)
        let copy = try XCTUnwrap(PDFDocument(data: made))
        XCTAssertEqual(copy.pageCount, 2)
        // In the document's order.
        let kinds = { (p: PDFPage) in p.annotations.map(\.type).filter { $0 != "Link" && $0 != "Popup" }.compactMap { $0 }.sorted() }
        XCTAssertEqual(kinds(try XCTUnwrap(copy.page(at: index == 0 ? 0 : 1))), kinds(page), "\(label): the page's annotations")
    }

    // MARK: Each document, with and without the trial setting

    func testBeamerAnnotated() throws { try annotate(Self.subjects[0], trial: false) }
    func testBeamerAnnotatedTrial() throws { try annotate(Self.subjects[0], trial: true) }
    func testBeamerReorganized() throws { try reorganize(Self.subjects[0], trial: false) }
    func testBeamerReorganizedTrial() throws { try reorganize(Self.subjects[0], trial: true) }

    func testArticleAnnotated() throws { try annotate(Self.subjects[1], trial: false) }
    func testArticleAnnotatedTrial() throws { try annotate(Self.subjects[1], trial: true) }
    func testArticleReorganized() throws { try reorganize(Self.subjects[1], trial: false) }
    func testArticleReorganizedTrial() throws { try reorganize(Self.subjects[1], trial: true) }

    func testPDFKitSavedAnnotated() throws { try annotate(Self.subjects[2], trial: false) }
    func testPDFKitSavedAnnotatedTrial() throws { try annotate(Self.subjects[2], trial: true) }
    func testPDFKitSavedReorganized() throws { try reorganize(Self.subjects[3], trial: false) }
    func testPDFKitSavedReorganizedTrial() throws { try reorganize(Self.subjects[3], trial: true) }
}

/// Random sequences of edits, undos, redos and saves, the same ones every run (from a
/// seed): every save must pass `SaveWorkflowTests.Session.save`'s checks. They find
/// combinations no one thought to write a test for. A failure names the seed and the
/// steps, to replay them.
final class RandomEditsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        StickyNoteDrawing.install()
    }

    /// A small fast generator (SplitMix64), so a seed gives the same steps everywhere.
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func run(_ file: String, trial: Bool, seed: UInt64, steps: Int = 30) throws {
        let session = try SaveWorkflowTests.Session(file, trial: trial)
        let editor = session.editor
        var random = Random(state: seed)
        var log: [String] = []
        func page() -> PDFPage { session.pdf.page(at: Int.random(in: 0..<session.pdf.pageCount, using: &random))! }
        func point(on page: PDFPage) -> CGPoint {
            let box = page.bounds(for: .cropBox)
            return CGPoint(x: box.minX + Double.random(in: 0.1...0.8, using: &random) * box.width,
                           y: box.minY + Double.random(in: 0.1...0.8, using: &random) * box.height)
        }
        func editable() -> PDFAnnotation? {
            let all = (0..<session.pdf.pageCount).flatMap { session.pdf.page(at: $0)!.annotations }
                .filter { ["Ink", "Square", "Text", "FreeText", "Highlight", "Line"].contains($0.type ?? "") }
            return all.isEmpty ? nil : all[Int.random(in: 0..<all.count, using: &random)]
        }
        let colours: [PlatformColor] = [.systemRed, .systemBlue, .systemGreen, .systemOrange]
        for step in 1...steps {
            let roll = Int.random(in: 0..<100, using: &random)
            let p = page()
            let index = session.pdf.index(for: p)
            switch roll {
            case 0..<12:
                let start = point(on: p)
                let points = (0..<12).map { CGPoint(x: start.x + Double($0) * 5, y: start.y + Double.random(in: -8...8, using: &random)) }
                log.append("ink on page \(index + 1)")
                session.step { editor.addInk(points: points, on: p) }
            case 12..<22:
                log.append("area on page \(index + 1)")
                session.step { editor.addArea(CGRect(origin: point(on: p), size: CGSize(width: 40, height: 25)), on: p) }
            case 22..<30:
                let a = point(on: p)
                log.append("line on page \(index + 1)")
                session.step { editor.addLine(through: [a, CGPoint(x: a.x + 30, y: a.y + 20), CGPoint(x: a.x + 60, y: a.y)], on: p) }
            case 30..<36:
                log.append("note on page \(index + 1)")
                session.step { editor.addNote(at: point(on: p), on: p) }
            case 36..<42:
                log.append("text box on page \(index + 1)")
                session.step {
                    editor.addTextBox(topLeft: point(on: p), width: nil, text: "Box \(step)", on: p)
                    editor.endTextEditing()
                }
            case 42..<56:
                guard let a = editable() else { continue }
                let colour = colours[Int.random(in: 0..<colours.count, using: &random)]
                log.append("colour of a \(a.type ?? "?")")
                session.step { editor.edit(a, actionName: "Colour") { $0.setColor(colour) } }
            case 56..<62:
                guard let a = editable(), a.isTextBox else { continue }
                log.append("text box typed again")
                session.step {
                    editor.beginTextEditing(a)
                    editor.textEditorChanged((a.contents ?? "") + " and more")
                    editor.endTextEditing()
                }
            case 62..<70:
                guard let a = editable() else { continue }
                log.append("delete a \(a.type ?? "?")")
                session.step { editor.delete(a) }
            case 70..<78:
                log.append("undo")
                session.undo.undo()
            case 78..<82:
                log.append("redo")
                session.undo.redo()
            case 82..<85:
                log.append("turn page \(index + 1)")
                session.step { editor.rotatePages([index], by: 90) }
            case 85..<88:
                let to = Int.random(in: 0..<session.pdf.pageCount, using: &random)
                log.append("move page \(index + 1) to \(to + 1)")
                session.step { _ = editor.movePages([index], to: to) }
            case 88..<90:
                log.append("blank page at \(index + 1)")
                session.step { _ = editor.insertBlankPage(at: index) }
            default:
                log.append("save")
                try XCTContext.runActivity(named: "seed \(seed): " + log.joined(separator: ", ")) { _ in
                    try session.save("random \(seed) step \(step)")
                }
            }
        }
        log.append("save")
        print("STEPS \(session.name) seed \(seed): " + log.joined(separator: ", "))
        try XCTContext.runActivity(named: "seed \(seed): " + log.joined(separator: ", ")) { _ in
            try session.save("random \(seed) end")
        }
    }

    func testRandomEditsReadme() throws {
        for seed: UInt64 in [1, 2, 3] { try run("readme-example.pdf", trial: false, seed: seed) }
    }
    func testRandomEditsReadmeTrial() throws {
        for seed: UInt64 in [1, 2, 3] { try run("readme-example.pdf", trial: true, seed: seed) }
    }
    func testRandomEditsBeamer() throws {
        for seed: UInt64 in [4, 5] { try run("beamer.pdf", trial: false, seed: seed) }
    }
    func testRandomEditsBeamerTrial() throws {
        for seed: UInt64 in [4, 5] { try run("beamer.pdf", trial: true, seed: seed) }
    }
    func testRandomEditsArticleTrial() throws {
        for seed: UInt64 in [6, 7] { try run("article.pdf", trial: true, seed: seed) }
    }
}
