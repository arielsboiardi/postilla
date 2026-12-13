import PDFKit
import CoreText
import UniformTypeIdentifiers

/// File ▸ Export Annotations: the document's annotations written out, as a Markdown list
/// or as a proof: a PDF in which each page sits, unchanged, on a wider page and every
/// annotation is written out in the margin beside it, numbered and tied to its mark by a
/// leader line. Proofreading marks read as instructions ("Replace “teh” → “the”").
///
/// Both outputs number the annotations alike, through the whole document, so "see 12" in
/// the Markdown is note 12 in the margin. The document itself is only read.
enum AnnotationExport {

    enum Kind {
        case replace, delete, insert, highlight, underline, squiggly, note, textBox, drawing, line, area, oval

        var title: String {
            switch self {
            case .replace: "Replace"
            case .delete: "Delete"
            case .insert: "Insert"
            case .highlight: "Highlight"
            case .underline: "Underline"
            case .squiggly: "Squiggly"
            case .note: "Note"
            case .textBox: "Text box"
            case .drawing: "Drawing"
            case .line: "Line"
            case .area: "Area"
            case .oval: "Oval"
            }
        }

        var isTextEdit: Bool { [.replace, .delete, .insert].contains(self) }
    }

    /// One annotation as exported.
    struct Entry {
        /// From 1, through the whole document.
        var number: Int
        let pageIndex: Int
        let kind: Kind
        let color: PlatformColor
        /// The text marked: for a Replace or Delete, the text to go.
        let marked: String
        /// For a Replace or Insert: the new text. For a text box: its text.
        let text: String
        /// For an Insert: the words either side of it, to say where it goes.
        let before: String?
        let after: String?
        /// The annotation's note (for a Replace, a note on its strikeout).
        let comment: String
        /// Where the number goes beside the mark, in page space.
        let anchor: CGPoint
        /// Where the mark is, for putting the marks in reading order: the middle of its
        /// (first) line of text, at its left; for a caret, its point.
        let place: CGPoint
    }

    /// What File ▸ Export Annotations writes.
    enum Format: String, CaseIterable, Identifiable {
        case marginPDF, markdown
        var id: Self { self }

        var title: String {
            switch self {
            case .marginPDF: "PDF with Notes in Margin"
            case .markdown: "Markdown"
            }
        }

        var contentType: UTType {
            switch self {
            case .marginPDF: .pdf
            case .markdown: UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") ?? .plainText
            }
        }

        var fileExtension: String { self == .marginPDF ? "pdf" : "md" }

        /// The file's name for a document titled `title`.
        func fileName(for title: String) -> String {
            "\(title) annotations.\(fileExtension)"
        }
    }

    /// The export of `document` in `format`.
    static func data(for document: PDFDocument, format: Format, title: String) -> Data? {
        switch format {
        case .marginPDF: marginPDF(for: document, title: title)
        case .markdown: Data(markdown(for: document, title: title).utf8)
        }
    }

    // MARK: Entries

    /// The annotations worth writing out, page by page, top to bottom: everything listed
    /// in the sidebar but drawings and shapes with no note, and empty notes.
    static func entries(in document: PDFDocument) -> [Entry] {
        var entries: [Entry] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let annotations = page.annotations.filter(\.isListed)
                .compactMap { annotation in entry(for: annotation, on: page, index: index) }
                // Top to bottom, then left to right along a line.
                .sorted { a, b in
                    abs(a.place.y - b.place.y) > 3 ? a.place.y > b.place.y : a.place.x < b.place.x
                }
            for var entry in annotations {
                entry.number = entries.count + 1
                entries.append(entry)
            }
        }
        return entries
    }

    private static func entry(for annotation: PDFAnnotation, on page: PDFPage, index: Int) -> Entry? {
        let comment = clean(annotation.contents)
        var kind: Kind
        var marked = "", text = "", before: String?, after: String?, note = comment
        var anchor = CGPoint(x: annotation.bounds.maxX, y: annotation.bounds.maxY)
        var place = CGPoint(x: annotation.bounds.minX, y: annotation.bounds.maxY)
        var color = annotation.color

        switch annotation.subtypeName {
        case "Caret":
            let caret = AnnotationFactory.displayBounds(of: annotation, on: page)
            anchor = CGPoint(x: caret.maxX, y: caret.minY)
            // Its point, raised to the middle of the line it points into (a caret is half as
            // tall as its line, its point a little above the line's foot).
            place = CGPoint(x: caret.midX, y: caret.maxY + caret.height * 0.56)
            text = comment
            note = ""
            if let strike = annotation.replacedText {
                kind = .replace
                marked = EditorState.text(for: strike, on: page)
                color = strike.color
                let strikeNote = clean(strike.contents)
                if strikeNote != comment { note = strikeNote }
            } else {
                kind = .insert
                (before, after) = words(around: annotation, on: page)
            }
        case "StrikeOut":
            kind = .delete
            marked = EditorState.text(for: annotation, on: page)
        case "Highlight": kind = .highlight
        case "Underline": kind = .underline
        case "Squiggly": kind = .squiggly
        case "Text":
            kind = .note
            anchor = CGPoint(x: annotation.bounds.maxX, y: annotation.bounds.maxY)
        case "FreeText":
            kind = .textBox
            text = comment
            note = ""
        case "Ink": kind = annotation.isSpline ? .line : .drawing
        case "Line": kind = .line
        case "Square": kind = .area
        case "Circle": kind = .oval
        default: return nil
        }

        if annotation.isTextMarkup {
            if marked.isEmpty { marked = EditorState.text(for: annotation, on: page) }
            if let first = annotation.lineRects.first {
                anchor = CGPoint(x: first.maxX, y: first.maxY)
                place = CGPoint(x: first.minX, y: first.midY)
            }
        }
        switch kind {
        case .note where note.isEmpty, .textBox where text.isEmpty: return nil
        case .drawing, .line, .area, .oval: if note.isEmpty { return nil }
        default: break
        }
        return Entry(number: 0, pageIndex: index, kind: kind, color: color, marked: marked, text: text,
                     before: before, after: after, comment: note, anchor: anchor, place: place)
    }

    /// A note's text, trimmed, with its line breaks as "\n".
    private static func clean(_ text: String?) -> String {
        (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The word just before an Insert caret and the one just after it, on its line.
    static func words(around caret: PDFAnnotation, on page: PDFPage) -> (before: String?, after: String?) {
        let bounds = AnnotationFactory.displayBounds(of: caret, on: page)
        for dy: CGFloat in [-1, 2, -3] {
            guard let spot = AnnotationFactory.insertionPoint(near: CGPoint(x: bounds.midX, y: bounds.maxY + dy), on: page)
            else { continue }
            let band = spot.line.insetBy(dx: 0, dy: spot.line.height * 0.3)
            func read(_ rect: CGRect) -> String {
                page.selection(for: rect)?.string?.replacingOccurrences(of: "\n", with: " ") ?? ""
            }
            let left = read(CGRect(x: spot.x - 120, y: band.minY, width: 119.5, height: band.height))
            let right = read(CGRect(x: spot.x + 0.5, y: band.minY, width: 120, height: band.height))
            let before = left.split(whereSeparator: \.isWhitespace).last.map(String.init)
            let after = right.split(whereSeparator: \.isWhitespace).first.map(String.init)
            return (before, after)
        }
        return (nil, nil)
    }

    // MARK: Markdown

    /// The annotations as Markdown: a heading per page, then a list numbered as the
    /// margin notes are.
    static func markdown(for document: PDFDocument, title: String) -> String {
        markdown(entries(in: document), document: document, title: title)
    }

    static func markdown(_ entries: [Entry], document: PDFDocument, title: String) -> String {
        var lines = ["# \(title): annotations", ""]
        if entries.isEmpty { lines.append("No annotations.") }
        var page = -1
        for (position, entry) in entries.enumerated() {
            if entry.pageIndex != page {
                page = entry.pageIndex
                lines.append("## \(pageHeading(page, in: document))")
                lines.append("")
            }
            let indent = String(repeating: " ", count: "\(entry.number). ".count)
            var body = ["\(entry.number). **\(entry.kind.title)**" + markdownSummary(of: entry)]
            for line in entry.comment.split(separator: "\n", omittingEmptySubsequences: false) where !entry.comment.isEmpty {
                body.append(indent + escaped(String(line)))
            }
            // A hard line break (CommonMark's backslash) between the lines of one item.
            lines.append(body.joined(separator: "\\\n"))
            // A blank line closes the page's list.
            if position + 1 == entries.count || entries[position + 1].pageIndex != page { lines.append("") }
        }
        return lines.joined(separator: "\n")
    }

    /// "Page 3", with its label when the document numbers it otherwise: "Page 3 (iii)".
    static func pageHeading(_ index: Int, in document: PDFDocument) -> String {
        let label = document.page(at: index)?.label
        if let label, !label.isEmpty, label != "\(index + 1)" { return "Page \(index + 1) (\(label))" }
        return "Page \(index + 1)"
    }

    private static func markdownSummary(of entry: Entry) -> String {
        func quote(_ text: String) -> String { "“\(escaped(text.replacingOccurrences(of: "\n", with: " ")))”" }
        switch entry.kind {
        case .replace:
            return " \(quote(entry.marked)) → \(quote(entry.text))"
        case .delete:
            return " \(quote(entry.marked))"
        case .insert:
            return " \(quote(entry.text))" + placement(of: entry).map { " \($0.0) \(quote($0.1))" }.orEmpty
        case .highlight, .underline, .squiggly:
            return entry.marked.isEmpty ? "" : " \(quote(entry.marked))"
        case .textBox:
            return " \(quote(entry.text))"
        default:
            return ""
        }
    }

    /// Where an insertion goes, in words: after the word before it, else before the one
    /// after it.
    static func placement(of entry: Entry) -> (String, String)? {
        if let before = entry.before { return ("after", before) }
        if let after = entry.after { return ("before", after) }
        return nil
    }

    /// The user's text with what Markdown would read as formatting escaped.
    static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`*_<[]".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    // MARK: Margin PDF

    /// The layout of a proof page; all sizes in points.
    enum Layout {
        /// The margin added to the right of a page: 60% of its width, at least 3 inches.
        static func marginWidth(forPageWidth width: CGFloat) -> CGFloat { max(216, (width * 0.6).rounded()) }
        static let padding: CGFloat = 14
        static let header: CGFloat = 26
        static let gap: CGFloat = 6
        static let badge: CGFloat = 11
        static let pageBadge: CGFloat = 9
        static let titleSize: CGFloat = 7.5
        static let bodySize: CGFloat = 9.5
    }

    /// The proof: each page of `document` on a page wider by `Layout.marginWidth`, its
    /// annotations written out in that margin. Notes that don't fit beside their page go
    /// on a page of their own right after it.
    static func marginPDF(for document: PDFDocument, title: String? = nil) -> Data? {
        let entries = entries(in: document)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return nil }
        var info: [CFString: Any] = [kCGPDFContextCreator: "Postilla"]
        if let title { info[kCGPDFContextTitle] = "\(title): annotations" }
        guard let context = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else { return nil }
        let byPage = Dictionary(grouping: entries, by: \.pageIndex)
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            drawProofPages(for: page, number: index + 1, entries: byPage[index] ?? [], in: context)
        }
        context.closePDF()
        return data as Data
    }

    /// A note laid out for the margin.
    private struct Note {
        let entry: Entry
        let text: NSAttributedString
        let height: CGFloat
    }

    /// The page's display size and the transform from page space to it (rotation and the
    /// crop box's origin taken out).
    static func displayGeometry(of page: PDFPage) -> (size: CGSize, transform: CGAffineTransform) {
        let box = page.bounds(for: .cropBox)
        let rotation = ((page.rotation % 360) + 360) % 360
        var transform = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        let size: CGSize
        switch rotation {
        case 90:
            // Turned clockwise: page x runs down the display, page y across it.
            transform = transform.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: box.width))
            size = CGSize(width: box.height, height: box.width)
        case 180:
            transform = transform.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.width, ty: box.height))
            size = box.size
        case 270:
            transform = transform.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.height, ty: 0))
            size = CGSize(width: box.height, height: box.width)
        default:
            size = box.size
        }
        return (size, transform)
    }

    private static func drawProofPages(for page: PDFPage, number: Int, entries: [Entry], in context: CGContext) {
        let (size, transform) = displayGeometry(of: page)
        let margin = Layout.marginWidth(forPageWidth: size.width)
        var mediaBox = CGRect(x: 0, y: 0, width: size.width + margin, height: size.height)
        let noteX = size.width + Layout.padding
        let noteWidth = margin - 2 * Layout.padding
        let textWidth = noteWidth - Layout.badge - 5
        let top = size.height - Layout.header, bottom = Layout.padding
        let notes = entries.map { entry -> Note in
            let text = attributedNote(for: entry)
            return Note(entry: entry, text: text, height: max(Layout.badge, measure(text, width: textWidth)))
        }

        // The notes that fit beside the page, in order, and where each goes (its top).
        var fitted: [(note: Note, top: CGFloat, anchor: CGPoint)] = []
        var used: CGFloat = 0
        for note in notes {
            let needed = used + (fitted.isEmpty ? 0 : Layout.gap) + note.height
            guard needed <= top - bottom else { break }
            used = needed
            let anchor = note.entry.anchor.applying(transform)
            fitted.append((note, min(top, anchor.y + Layout.badge / 2 + 1), anchor))
        }
        // Each below the one before it, then pushed up from the bottom if they run over.
        for i in fitted.indices {
            if i > 0 { fitted[i].top = min(fitted[i].top, fitted[i - 1].top - fitted[i - 1].note.height - Layout.gap) }
        }
        var floor = bottom
        for i in fitted.indices.reversed() {
            fitted[i].top = max(fitted[i].top, floor + fitted[i].note.height)
            floor = fitted[i].top + Layout.gap
        }
        let overflow = Array(notes.dropFirst(fitted.count))

        context.beginPage(mediaBox: &mediaBox)
        // The page as it is, annotations drawn as on screen.
        context.saveGState()
        page.draw(with: .cropBox, to: context)
        context.restoreGState()
        // The margin.
        context.setFillColor(CGColor(gray: 0.965, alpha: 1))
        context.fill(CGRect(x: size.width, y: 0, width: margin, height: size.height))
        context.setFillColor(CGColor(gray: 0.78, alpha: 1))
        context.fill(CGRect(x: size.width, y: 0, width: 0.5, height: size.height))
        drawText(header(page: number, continued: false), in: CGRect(x: noteX, y: size.height - Layout.header + 6,
                                                                width: noteWidth, height: Layout.header - 10), context: context)

        // Leader lines, then the numbers over them.
        for (note, noteTop, anchor) in fitted {
            let badgeCenter = pageBadgeCenter(for: anchor, pageSize: size)
            let target = CGPoint(x: noteX, y: noteTop - Layout.badge / 2)
            let path = CGMutablePath()
            path.move(to: badgeCenter)
            path.addLine(to: CGPoint(x: size.width + 2, y: badgeCenter.y))
            path.addLine(to: CGPoint(x: noteX - 5, y: target.y))
            path.addLine(to: target)
            context.addPath(path)
            context.setStrokeColor(ink(note.entry.color).copy(alpha: 0.85) ?? ink(note.entry.color))
            context.setLineWidth(0.6)
            context.setLineJoin(.round)
            context.strokePath()
        }
        for (note, noteTop, anchor) in fitted {
            drawBadge(note.entry, center: pageBadgeCenter(for: anchor, pageSize: size), diameter: Layout.pageBadge, context: context)
            drawNote(note, at: CGPoint(x: noteX, y: noteTop), width: noteWidth, context: context)
        }
        if !overflow.isEmpty {
            let more = NSAttributedString(string: "\(overflow.count) more on the next page",
                                          attributes: attributes(size: Layout.titleSize, color: CGColor(gray: 0.4, alpha: 1)))
            drawText(more, in: CGRect(x: noteX, y: 2, width: noteWidth, height: bottom), context: context)
        }
        context.endPage()

        // What didn't fit: in columns on pages of the same size.
        var remaining = overflow
        while !remaining.isEmpty {
            context.beginPage(mediaBox: &mediaBox)
            drawText(header(page: number, continued: true),
                     in: CGRect(x: Layout.padding, y: mediaBox.height - Layout.header + 6,
                                width: mediaBox.width - 2 * Layout.padding, height: Layout.header - 10), context: context)
            var x = Layout.padding, y = top
            var placed = 0
            for note in remaining {
                let height = min(note.height, top - bottom)
                if y - height < bottom, y < top {
                    x += noteWidth + 2 * Layout.padding
                    y = top
                }
                guard x + noteWidth <= mediaBox.width - Layout.padding + 0.5 || placed == 0 else { break }
                drawNote(note, at: CGPoint(x: x, y: y), width: noteWidth, maxHeight: top - bottom, context: context)
                y -= height + Layout.gap
                placed += 1
            }
            remaining.removeFirst(max(1, placed))
            context.endPage()
        }
    }

    /// The number by the mark: just above and right of `anchor`, kept on the page.
    private static func pageBadgeCenter(for anchor: CGPoint, pageSize: CGSize) -> CGPoint {
        let r = Layout.pageBadge / 2
        return CGPoint(x: min(max(anchor.x + r + 0.5, r + 1), pageSize.width - r - 1),
                       y: min(max(anchor.y + r * 0.6, r + 1), pageSize.height - r - 1))
    }

    private static func header(page: Int, continued: Bool) -> NSAttributedString {
        NSAttributedString(string: continued ? "Page \(page): notes continued" : "Page \(page)",
                           attributes: attributes(size: continued ? 10 : 8, color: CGColor(gray: 0.45, alpha: 1), bold: true))
    }

    /// A note's box: a stripe in its mark's colour, its number, and its text.
    private static func drawNote(_ note: Note, at topLeft: CGPoint, width: CGFloat, maxHeight: CGFloat = .infinity,
                                 context: CGContext) {
        let height = min(note.height, maxHeight)
        let box = CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box.insetBy(dx: -3, dy: -2))
        context.setFillColor(note.entry.color.cgColor.copy(alpha: 1) ?? note.entry.color.cgColor)
        context.fill(CGRect(x: box.maxX + 1, y: box.minY - 2, width: 2, height: box.height + 4))
        drawBadge(note.entry, center: CGPoint(x: box.minX + Layout.badge / 2, y: box.maxY - Layout.badge / 2),
                  diameter: Layout.badge, context: context)
        let textX = box.minX + Layout.badge + 5
        drawText(note.text, in: CGRect(x: textX, y: box.minY, width: box.maxX - textX, height: height + 1), context: context)
    }

    /// A numbered disc in the mark's colour.
    private static func drawBadge(_ entry: Entry, center: CGPoint, diameter: CGFloat, context: CGContext) {
        let fill = entry.color.cgColor.copy(alpha: 1) ?? entry.color.cgColor
        let rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        let label = "\(entry.number)"
        let width = max(diameter, diameter * 0.55 * CGFloat(label.count) + 2)
        let shape = CGRect(x: center.x - width / 2, y: rect.minY, width: width, height: diameter)
        context.addPath(CGPath(roundedRect: shape, cornerWidth: diameter / 2, cornerHeight: diameter / 2, transform: nil))
        context.setFillColor(fill)
        context.fillPath()
        context.addPath(CGPath(roundedRect: shape, cornerWidth: diameter / 2, cornerHeight: diameter / 2, transform: nil))
        context.setStrokeColor(ink(entry.color))
        context.setLineWidth(0.4)
        context.strokePath()
        let text = NSAttributedString(string: label, attributes: attributes(size: diameter * 0.62,
                                                                          color: isLight(fill) ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1),
                                                                          bold: true))
        let line = CTLineCreateWithAttributedString(text)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: center.x - advance / 2, y: center.y - bounds.midY)
        CTLineDraw(line, context)
    }

    // MARK: Text

    private static let strikeKey = NSAttributedString.Key("PostillaStrike")

    /// What a margin note says: its kind, then the edit or the note.
    static func attributedNote(for entry: Entry) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let dark = CGColor(gray: 0.1, alpha: 1), grey = CGColor(gray: 0.42, alpha: 1)
        let body = attributes(size: Layout.bodySize, color: dark)
        let bold = attributes(size: Layout.bodySize, color: dark, bold: true)
        let quoted = attributes(size: Layout.bodySize, color: grey, italic: true)
        var struck = attributes(size: Layout.bodySize, color: grey)
        struck[strikeKey] = ink(entry.color)
        func add(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
            result.append(NSAttributedString(string: text, attributes: attributes))
        }

        add(entry.kind.title.uppercased() + "\n", attributes(size: Layout.titleSize, color: ink(entry.color), bold: true, tracking: 0.6))
        switch entry.kind {
        case .replace:
            add(entry.marked, struck)
            add("  →  ", body)
            add(entry.text.isEmpty ? "(nothing)" : entry.text, bold)
        case .delete:
            add(entry.marked.isEmpty ? "(marked text)" : entry.marked, struck)
        case .insert:
            add(entry.text.isEmpty ? "(nothing yet)" : entry.text, bold)
            if case let (place, word)? = placement(of: entry) {
                add("  \(place) “\(word)”", attributes(size: Layout.bodySize - 1, color: grey))
            }
        case .highlight, .underline, .squiggly:
            if entry.comment.isEmpty || entry.marked.count <= 60 {
                add("“\(shortened(entry.marked, to: entry.comment.isEmpty ? 160 : 60))”", quoted)
            }
        case .textBox:
            add(entry.text, body)
        default:
            break
        }
        if !entry.comment.isEmpty {
            if result.string.last != "\n" { add("\n", body) }
            add(entry.comment, body)
        }
        // No trailing break.
        while result.string.last == "\n" { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
        return result
    }

    private static func shortened(_ text: String, to length: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count <= length ? flat : String(flat.prefix(length - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func attributes(size: CGFloat, color: CGColor, bold: Bool = false, italic: Bool = false,
                                   tracking: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        var font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        if italic, let slanted = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitItalic, .traitItalic) {
            font = slanted
        }
        let style = paragraphStyle()
        var result: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ]
        if tracking != 0 { result[NSAttributedString.Key(kCTKernAttributeName as String)] = tracking }
        return result
    }

    private static func paragraphStyle() -> CTParagraphStyle {
        var spacing: CGFloat = 1.5
        var breakMode = CTLineBreakMode.byWordWrapping
        return withUnsafeBytes(of: &spacing) { spacingBytes in
            withUnsafeBytes(of: &breakMode) { breakBytes in
                let settings = [
                    CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: MemoryLayout<CGFloat>.size,
                                            value: spacingBytes.baseAddress!),
                    CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size,
                                            value: breakBytes.baseAddress!),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
    }

    /// The height `text` takes at `width`.
    static func measure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return ceil(size.height) + 1
    }

    /// Draws `text` from the top of `rect`, with its struck runs struck through.
    private static func drawText(_ text: NSAttributedString, in rect: CGRect, context: CGContext) {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        context.saveGState()
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let color = attributes[strikeKey] else { continue }
                let range = CTRunGetStringRange(run)
                let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
                let end = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
                let font = attributes[kCTFontAttributeName as String] as! CTFont
                let y = rect.minY + origin.y + CTFontGetXHeight(font) * 0.55
                context.setStrokeColor(color as! CGColor)
                context.setLineWidth(max(0.6, CTFontGetSize(font) * 0.08))
                context.move(to: CGPoint(x: rect.minX + origin.x + start, y: y))
                context.addLine(to: CGPoint(x: rect.minX + origin.x + end, y: y))
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    // MARK: Colour

    /// A mark's colour made dark enough for lines and text on white.
    static func ink(_ color: PlatformColor) -> CGColor {
        let rgb = components(color.cgColor)
        let luminance = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
        let factor = luminance > 0.55 ? 0.55 / luminance : 1
        return CGColor(srgbRed: rgb[0] * factor, green: rgb[1] * factor, blue: rgb[2] * factor, alpha: 1)
    }

    private static func isLight(_ color: CGColor) -> Bool {
        let rgb = components(color)
        return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2] > 0.55
    }

    private static func components(_ color: CGColor) -> [CGFloat] {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil) ?? color
        let c = converted.components ?? [0, 0, 0, 1]
        return c.count >= 3 ? Array(c.prefix(3)) : [c[0], c[0], c[0]]
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
