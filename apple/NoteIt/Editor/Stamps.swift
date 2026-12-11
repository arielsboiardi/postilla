import PDFKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

// Stamps and signatures are PDF stamp annotations (/Stamp) carrying their own picture
// (an /AP appearance stream). The app draws that picture (`StampAnnotation`) and PDFKit
// saves the drawing into the file, so every PDF app shows the same thing: text as glyph
// outlines (no fonts to embed), signatures as strokes, images as images. Opened again,
// PDFKit draws the saved picture, scaled to the annotation's bounds.
//
// The Windows and Linux app writes the same: a /Stamp with NoteIt's key /NoteItStamp
// saying what it is (Signature, Text, Image or the name of a standard stamp).

/// The standard stamp names of the PDF specification, as Acrobat offers them.
enum StandardStamp: String, CaseIterable, Identifiable, Codable {
    case approved = "Approved", notApproved = "NotApproved", draft = "Draft", final = "Final"
    case confidential = "Confidential", forComment = "ForComment", forPublicRelease = "ForPublicRelease"
    case notForPublicRelease = "NotForPublicRelease", asIs = "AsIs", departmental = "Departmental"
    case experimental = "Experimental", expired = "Expired", sold = "Sold", topSecret = "TopSecret"

    var id: String { rawValue }

    /// The words on the stamp.
    var title: String {
        switch self {
        case .approved: "APPROVED"
        case .notApproved: "NOT APPROVED"
        case .draft: "DRAFT"
        case .final: "FINAL"
        case .confidential: "CONFIDENTIAL"
        case .forComment: "FOR COMMENT"
        case .forPublicRelease: "FOR PUBLIC RELEASE"
        case .notForPublicRelease: "NOT FOR PUBLIC RELEASE"
        case .asIs: "AS IS"
        case .departmental: "DEPARTMENTAL"
        case .experimental: "EXPERIMENTAL"
        case .expired: "EXPIRED"
        case .sold: "SOLD"
        case .topSecret: "TOP SECRET"
        }
    }

    /// Green for approval, red for warnings, blue otherwise.
    var color: StampColor {
        switch self {
        case .approved, .final, .forPublicRelease, .sold: .green
        case .notApproved, .confidential, .notForPublicRelease, .expired, .topSecret: .red
        default: .blue
        }
    }
}

/// The colours stamps and signatures come in.
struct StampColor: Hashable, Identifiable, Codable {
    /// sRGB components.
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    /// A preset's name; nil for a colour the user picked.
    var name: String?

    static let red = StampColor(red: 0.80, green: 0.12, blue: 0.12, name: "red")
    static let green = StampColor(red: 0.10, green: 0.55, blue: 0.22, name: "green")
    static let blue = StampColor(red: 0.12, green: 0.30, blue: 0.75, name: "blue")
    static let black = StampColor(red: 0.08, green: 0.08, blue: 0.08, name: "black")
    static let navy = StampColor(red: 0.07, green: 0.13, blue: 0.42, name: "navy")
    static let allCases = [red, green, blue, black, navy]

    init(red: CGFloat, green: CGFloat, blue: CGFloat, name: String? = nil) {
        self.red = red; self.green = green; self.blue = blue; self.name = name
    }

    /// A colour the user picked, in sRGB.
    init(_ color: PlatformColor) {
        let srgb = color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           intent: .defaultIntent, options: nil)
        let c = srgb?.components ?? [0, 0, 0, 1]
        if c.count >= 3 {
            self.init(red: c[0], green: c[1], blue: c[2])
        } else {
            self.init(red: c[0], green: c[0], blue: c[0])
        }
    }

    var id: String { name ?? String(format: "#%02X%02X%02X", Int(red * 255), Int(green * 255), Int(blue * 255)) }
    var title: String { name?.capitalized ?? "Custom" }

    var platformColor: PlatformColor {
        #if os(macOS)
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        #else
        UIColor(red: red, green: green, blue: blue, alpha: 1)
        #endif
    }

    // A preset is saved by name (as before custom colours), a picked colour as [r, g, b].
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let name = try? container.decode(String.self) {
            self = Self.allCases.first { $0.name == name } ?? .black
        } else {
            let c = try container.decode([CGFloat].self)
            guard c.count == 3 else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected [r, g, b]")
            }
            self.init(red: c[0], green: c[1], blue: c[2])
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let name { try container.encode(name) } else { try container.encode([red, green, blue]) }
    }
}

/// A saved signature: drawn strokes, or a name typed in a handwriting font.
struct Signature: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Drawn: strokes in a box `size` big, y down (as drawn on screen).
    var strokes: [[CGPoint]] = []
    var size = CGSize(width: 1, height: 1)
    /// Typed: the name and its font's PostScript name.
    var text: String?
    var fontName: String?
    var color: StampColor = .black
    /// Made from a file: its art's file name in the library's Stamps folder, and what it is.
    var artFile: String?
    var artKind: SignatureArtKind?

    /// Vector art keeps its own colours; everything else is drawn in `color`.
    var isRecolourable: Bool { artKind != .vector }

    /// Fonts offered for typed signatures, those installed.
    static let fonts = ["SnellRoundhand", "BradleyHandITCTT-Bold", "Zapfino", "Noteworthy-Light", "SavoyeLetPlain"]
        .filter { CTFontCopyPostScriptName(CTFontCreateWithName($0 as CFString, 12, nil)) as String == $0 }
}

/// A text stamp of the user's: their words, optionally with the date and time it's placed.
struct TextStamp: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var color: StampColor = .red
    var dated = false
}

/// An image stamp of the user's: a picture file kept in the library.
struct ImageStamp: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var fileName: String
}

/// What a stamp annotation shows.
enum StampContent: Equatable {
    case standard(StandardStamp)
    /// Text lines (the second, if any, smaller: the date).
    case text(String, date: String?, color: StampColor)
    case image(CGImage)
    case signature(Signature)
    /// A tick or a cross, for a form's boxes.
    case mark(FormMark)

    /// NoteIt's /NoteItStamp value.
    var kind: String {
        switch self {
        case .standard(let stamp): stamp.rawValue
        case .text: "Text"
        case .image: "Image"
        case .signature: "Signature"
        case .mark(let mark): mark.rawValue
        }
    }

    /// Which recolouring the next one of its kind takes on: signatures, stamps (standard
    /// and text) and marks each remember their own.
    var inkKey: String {
        switch self {
        case .standard, .text: "stamp"
        case .image: "image"
        case .signature: "signature"
        case .mark: "mark"
        }
    }

    /// The colour it's drawn in, unless recoloured; nil for an image.
    var ownColor: PlatformColor? {
        switch self {
        case .standard(let stamp): stamp.color.platformColor
        case .text(_, _, let color): color.platformColor
        case .image: nil
        case .signature(let signature): signature.isRecolourable ? signature.color.platformColor : nil
        case .mark: StampColor.black.platformColor
        }
    }

    /// Width over height, which the stamp keeps.
    var aspectRatio: CGFloat {
        let size = StampDrawing.naturalSize(of: self)
        return size.width / max(size.height, 1)
    }

    /// The size a click places it at, in points.
    var defaultSize: CGSize {
        switch self {
        case .image:
            let ratio = aspectRatio
            return ratio >= 1 ? CGSize(width: 150, height: 150 / ratio) : CGSize(width: 150 * ratio, height: 150)
        default:
            return StampDrawing.naturalSize(of: self)
        }
    }

    static func == (lhs: StampContent, rhs: StampContent) -> Bool {
        switch (lhs, rhs) {
        case let (.standard(a), .standard(b)): a == b
        case let (.text(a, d1, c1), .text(b, d2, c2)): a == b && d1 == d2 && c1 == c2
        case let (.image(a), .image(b)): a === b
        case let (.signature(a), .signature(b)): a == b
        case let (.mark(a), .mark(b)): a == b
        default: false
        }
    }
}

/// Draws stamps and signatures (page space, y up).
enum StampDrawing {
    static let stampTextSize: CGFloat = 20
    private static let stampFontName = "Helvetica-Bold"

    /// The size a stamp or signature is drawn at by default.
    static func naturalSize(of content: StampContent) -> CGSize {
        switch content {
        case .standard(let stamp):
            return boxSize(lines: [stamp.title], date: nil)
        case let .text(text, date, _):
            return boxSize(lines: [text], date: date)
        case .image(let image):
            return CGSize(width: image.width, height: image.height)
        case .signature(let signature):
            let size = SignatureArt.size(of: signature) ?? signatureBounds(signature).size
            let scale = 40 / max(size.height, 1) // signatures start 40 pt tall
            return CGSize(width: max(size.width * scale, 20), height: 40)
        case .mark:
            return CGSize(width: 14, height: 14)
        }
    }

    private static func boxSize(lines: [String], date: String?) -> CGSize {
        let font = CTFontCreateWithName(stampFontName as CFString, stampTextSize, nil)
        let small = CTFontCreateWithName(stampFontName as CFString, stampTextSize * 0.5, nil)
        var width = lines.map { lineWidth($0, font: font) }.max() ?? 0
        var height = stampTextSize * 1.15
        if let date {
            width = max(width, lineWidth(date, font: small))
            height += stampTextSize * 0.6
        }
        return CGSize(width: width + stampTextSize * 1.2, height: height + stampTextSize * 0.6)
    }

    private static func lineWidth(_ text: String, font: CTFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// `ink`: the colour to draw it in, instead of its own (not for images).
    static func draw(_ content: StampContent, in rect: CGRect, context: CGContext, ink: PlatformColor? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        switch content {
        case .standard(let stamp):
            drawBox(lines: [stamp.title], date: nil, color: ink ?? stamp.color.platformColor, in: rect, context: context)
        case let .text(text, date, color):
            drawBox(lines: [text], date: date, color: ink ?? color.platformColor, in: rect, context: context)
        case .image(let image):
            context.interpolationQuality = .high
            context.draw(image, in: rect)
        case .signature(let signature):
            drawSignature(signature, in: rect, context: context, ink: ink)
        case .mark(let mark):
            drawMark(mark, in: rect, context: context, ink: ink)
        }
    }

    /// A tick or a cross filling `rect`, in dark ink.
    private static func drawMark(_ mark: FormMark, in rect: CGRect, context: CGContext, ink: PlatformColor?) {
        let side = min(rect.width, rect.height)
        let r = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * side, y: r.minY + y * side) }
        let path = CGMutablePath()
        switch mark {
        case .check:
            path.move(to: p(0.12, 0.52))
            path.addLine(to: p(0.38, 0.22))
            path.addLine(to: p(0.88, 0.84))
        case .cross:
            path.move(to: p(0.18, 0.18)); path.addLine(to: p(0.82, 0.82))
            path.move(to: p(0.18, 0.82)); path.addLine(to: p(0.82, 0.18))
        }
        context.addPath(path)
        context.setStrokeColor((ink ?? StampColor.black.platformColor).cgColor)
        context.setLineWidth(side * 0.13)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }

    /// A rounded frame round centred text, scaled to fill `rect`.
    private static func drawBox(lines: [String], date: String?, color: PlatformColor, in rect: CGRect, context: CGContext) {
        let natural = boxSize(lines: lines, date: date)
        let scale = min(rect.width / natural.width, rect.height / natural.height)
        context.translateBy(x: rect.midX - natural.width * scale / 2, y: rect.midY - natural.height * scale / 2)
        context.scaleBy(x: scale, y: scale)
        let unit = stampTextSize
        let frame = CGRect(origin: .zero, size: natural).insetBy(dx: unit * 0.12, dy: unit * 0.12)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(unit * 0.15)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: unit * 0.35, cornerHeight: unit * 0.35, transform: nil))
        context.strokePath()

        let font = CTFontCreateWithName(stampFontName as CFString, unit, nil)
        let small = CTFontCreateWithName(stampFontName as CFString, unit * 0.5, nil)
        var baseline = natural.height - unit * 0.3 - unit * 0.95
        for line in lines {
            fillText(line, font: font, centredAt: natural.width / 2, baseline: baseline, context: context)
            baseline -= unit * 1.15
        }
        if let date {
            fillText(date, font: small, centredAt: natural.width / 2, baseline: unit * 0.55, context: context)
        }
    }

    /// Text as filled glyph outlines.
    static func fillText(_ text: String, font: CTFont, centredAt x: CGFloat, baseline: CGFloat, context: CGContext) {
        let path = textPath(text, font: font)
        let width = path.boundingBoxOfPath.isNull ? 0 : lineWidth(text, font: font)
        context.saveGState()
        context.translateBy(x: x - width / 2, y: baseline)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    /// The glyph outlines of one line of text, its baseline at y = 0, starting at x = 0.
    static func textPath(_ text: String, font: CTFont) -> CGPath {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                if let outline = CTFontCreatePathForGlyph(runFont, glyph, nil) {
                    path.addPath(outline, transform: CGAffineTransform(translationX: position.x, y: position.y))
                }
            }
        }
        return path
    }

    /// A signature's shape in its own space (y up), and the stroke width drawn strokes get.
    static func signaturePath(_ signature: Signature) -> (path: CGPath, strokeWidth: CGFloat?) {
        if let text = signature.text, !text.isEmpty {
            let font = CTFontCreateWithName((signature.fontName ?? "SnellRoundhand") as CFString, 48, nil)
            return (textPath(text, font: font), nil)
        }
        let path = CGMutablePath()
        let height = signature.size.height
        for stroke in signature.strokes {
            let points = stroke.map { CGPoint(x: $0.x, y: height - $0.y) }
            guard let first = points.first else { continue }
            path.move(to: first)
            if points.count == 1 {
                path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y))
                continue
            }
            // Smoothed through the midpoints between samples.
            for i in 1..<points.count {
                let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
                path.addQuadCurve(to: mid, control: points[i - 1])
            }
            path.addLine(to: points[points.count - 1])
        }
        return (path, max(signature.size.height / 60, 1))
    }

    /// The part of a signature's space it covers, its strokes' width included.
    static func signatureBounds(_ signature: Signature) -> CGRect {
        let (path, width) = signaturePath(signature)
        let box = path.boundingBoxOfPath
        guard !box.isNull, box.width > 0 || box.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let pad = (width ?? 0) / 2 + 1
        return box.insetBy(dx: -pad, dy: -pad)
    }

    private static func drawSignature(_ signature: Signature, in rect: CGRect, context: CGContext, ink: PlatformColor?) {
        if signature.artFile != nil {
            SignatureArt.draw(signature, in: rect, context: context, ink: ink ?? signature.color.platformColor)
            return
        }
        let (path, width) = signaturePath(signature)
        let box = signatureBounds(signature)
        let scale = min(rect.width / box.width, rect.height / box.height)
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.midX, y: -box.midY)
        context.addPath(path)
        let color = (ink ?? signature.color.platformColor).cgColor
        if let width {
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        } else {
            context.setFillColor(color)
            context.fillPath()
        }
    }

    /// A menu picture's size: `height` tall, in proportion, at most six times as wide.
    private static func menuSize(of content: StampContent, height: CGFloat) -> CGSize {
        let natural = content.defaultSize
        return CGSize(width: max(min(natural.width * height / max(natural.height, 1), height * 6), 1), height: height)
    }

    #if os(macOS)
    /// The same picture drawn now, `scale` pixels a point: for AppKit menus, which show
    /// a picture drawn on demand as an empty row.
    static func bitmapImage(of content: StampContent, height: CGFloat, scale: CGFloat) -> NSImage {
        let size = menuSize(of: content, height: height)
        let scale = max(scale, 1)
        guard let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)),
                                      height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image(of: content, height: height)
        }
        context.scaleBy(x: scale, y: scale)
        draw(content, in: CGRect(origin: .zero, size: size), context: context)
        guard let picture = context.makeImage() else { return image(of: content, height: height) }
        // Its pixels as they are: NSImage(cgImage:size:) can redraw them at the screen's scale.
        let bitmap = NSBitmapImageRep(cgImage: picture)
        bitmap.size = size
        let result = NSImage(size: size)
        result.addRepresentation(bitmap)
        return result
    }
    #endif

    /// A small picture of a stamp or signature, for menus.
    static func image(of content: StampContent, height: CGFloat) -> PlatformImage {
        let size = menuSize(of: content, height: height)
        #if os(macOS)
        return NSImage(size: size, flipped: false) { rect in
            if let context = NSGraphicsContext.current?.cgContext { draw(content, in: rect, context: context) }
            return true
        }
        #else
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            draw(content, in: CGRect(origin: .zero, size: size), context: context)
        }
        #endif
    }
}

/// A stamp or signature placed in this session: drawn by the app, and PDFKit saves the
/// drawing as its appearance. (Read back from a file, a stamp is PDFKit's own and is
/// drawn from that saved appearance.)
final class StampAnnotation: PDFAnnotation {
    let content: StampContent
    /// The turn of its page (quarter turns) when it was placed: it reads upright as it
    /// was placed, and turns with its page afterwards.
    let quarterTurns: Int

    /// Whether it can be recoloured: images keep their own colours.
    var isRecolourable: Bool { content.ownColor != nil }

    /// `ink`: its colour, if not its own. Its colour (/C) is the ink it's drawn in, so
    /// recolouring it is an ordinary, undoable colour change.
    init(content: StampContent, bounds: CGRect, ink: PlatformColor? = nil, quarterTurns: Int = 0) {
        self.content = content
        self.quarterTurns = quarterTurns
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        if let own = content.ownColor { color = ink ?? own }
        if case .standard(let stamp) = content { stampName = stamp.rawValue }
        setValue("/" + content.kind, forAnnotationKey: .noteItStamp)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard shouldDisplay else { return }
        context.saveGState()
        AnnotationSpace.showPage(of: self, box: box, in: context)
        let rect = AnnotationSpace.turn(context, about: bounds, quarterTurns: quarterTurns)
        StampDrawing.draw(content, in: rect, context: context, ink: isRecolourable ? color : nil)
        context.restoreGState()
    }
}

extension PDFAnnotationKey {
    /// What a stamp is: Signature, Text, Image, or a standard stamp's name.
    static let noteItStamp = PDFAnnotationKey(rawValue: "/NoteItStamp")
}

extension PDFAnnotation {
    var isStamp: Bool { subtypeName == "Stamp" }

    /// A signature placed with NoteIt.
    var isSignature: Bool { isStamp && stampKind == "Signature" }

    /// NoteIt's note of what a stamp is, if it has one.
    var stampKind: String? {
        guard let raw = value(forAnnotationKey: .noteItStamp) as? String else { return nil }
        return raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
    }

    /// Width over height, which resizing keeps.
    var stampAspectRatio: CGFloat { bounds.width / max(bounds.height, 1) }
}

/// The user's signatures and stamps, kept in the app's Application Support folder (not
/// in preferences): Signatures.json, Stamps.json and the image stamps' files.
@MainActor
final class StampLibrary: ObservableObject {
    static let shared = StampLibrary()

    @Published private(set) var signatures: [Signature] = []
    @Published private(set) var textStamps: [TextStamp] = []
    @Published private(set) var imageStamps: [ImageStamp] = []

    private let folder: URL

    private struct StampFile: Codable {
        var text: [TextStamp] = []
        var images: [ImageStamp] = []
    }

    init(folder: URL? = nil) {
        let base = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoteIt", isDirectory: true)
        self.folder = base
        SignatureArt.folder = base.appendingPathComponent("Stamps")
        try? FileManager.default.createDirectory(at: base.appendingPathComponent("Stamps"), withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: base.appendingPathComponent("Signatures.json")),
           let saved = try? decoder.decode([Signature].self, from: data) {
            signatures = saved
        }
        if let data = try? Data(contentsOf: base.appendingPathComponent("Stamps.json")),
           let saved = try? decoder.decode(StampFile.self, from: data) {
            textStamps = saved.text
            imageStamps = saved.images
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        try? encoder.encode(signatures).write(to: folder.appendingPathComponent("Signatures.json"), options: .atomic)
        try? encoder.encode(StampFile(text: textStamps, images: imageStamps))
            .write(to: folder.appendingPathComponent("Stamps.json"), options: .atomic)
    }

    func add(_ signature: Signature) { signatures.append(signature); save() }
    func remove(_ signature: Signature) {
        if let file = signature.artFile {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("Stamps").appendingPathComponent(file))
        }
        signatures.removeAll { $0.id == signature.id }
        save()
    }

    /// Keeps a signature made from a file: its art (from `SignatureArt.make`) is written to
    /// the Stamps folder. Returns nil if it can't be written.
    func addSignature(art: SignatureArt.Made, color: StampColor) -> Signature? {
        let file = UUID().uuidString + (art.kind == .vector ? ".pdf" : ".mask.png")
        guard (try? art.data.write(to: folder.appendingPathComponent("Stamps").appendingPathComponent(file))) != nil
        else { return nil }
        let signature = Signature(color: color, artFile: file, artKind: art.kind)
        add(signature)
        return signature
    }

    func add(_ stamp: TextStamp) { textStamps.append(stamp); save() }
    func remove(_ stamp: TextStamp) { textStamps.removeAll { $0.id == stamp.id }; save() }

    /// Keeps a copy of a picture as an image stamp. Returns nil if it isn't an image.
    @discardableResult
    func addImage(from url: URL) -> ImageStamp? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), Self.cgImage(from: data) != nil else { return nil }
        let stamp = ImageStamp(name: url.deletingPathExtension().lastPathComponent,
                               fileName: UUID().uuidString + "." + (url.pathExtension.isEmpty ? "png" : url.pathExtension))
        guard (try? data.write(to: folder.appendingPathComponent("Stamps").appendingPathComponent(stamp.fileName))) != nil
        else { return nil }
        imageStamps.append(stamp)
        save()
        return stamp
    }

    func remove(_ stamp: ImageStamp) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("Stamps").appendingPathComponent(stamp.fileName))
        imageStamps.removeAll { $0.id == stamp.id }
        save()
    }

    func image(of stamp: ImageStamp) -> CGImage? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("Stamps").appendingPathComponent(stamp.fileName))
        else { return nil }
        return Self.cgImage(from: data)
    }

    /// A saved mask, as it is (grey, no redrawing).
    nonisolated static func cgImage(fromPNG data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    nonisolated static func cgImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // Turned upright, as photos are shown.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2048]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap(eightBit)
    }

    /// The image redrawn with 8 bits per component in sRGB. PDFKit saves a 16-bit image
    /// declared as 16-bit but with 8-bit data, which other apps then show garbled.
    nonisolated private static func eightBit(_ image: CGImage) -> CGImage? {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }
}

/// The stamp the Stamp tool places.
enum StampChoice: Equatable {
    case standard(StandardStamp)
    case text(TextStamp)
}

/// The Checkmark and Cross tools' marks (/NoteItStamp Check or Cross).
enum FormMark: String {
    case check = "Check", cross = "Cross"
}

/// How the Date tool writes today's date.
enum DateStyle: String, CaseIterable, Identifiable {
    case numeric, abbreviated, long, iso

    static let key = "FillSignDateStyle"
    var id: String { rawValue }

    func string(from date: Date = Date()) -> String {
        switch self {
        case .numeric: date.formatted(date: .numeric, time: .omitted)
        case .abbreviated: date.formatted(date: .abbreviated, time: .omitted)
        case .long: date.formatted(date: .long, time: .omitted)
        case .iso: date.formatted(.iso8601.year().month().day())
        }
    }
}

extension EditorState {
    /// What the Signature or Stamp tool would place now, if anything is picked.
    @MainActor
    func pendingStampContent(for tool: AnnotationTool) -> StampContent? {
        switch tool {
        case .signature:
            guard let signature = activeSignature ?? StampLibrary.shared.signatures.first else { return nil }
            return .signature(signature)
        case .stamp:
            switch activeStamp {
            case .standard(let stamp): return .standard(stamp)
            case .text(let stamp):
                let date = stamp.dated ? Date().formatted(date: .abbreviated, time: .shortened) : nil
                return .text(stamp.text, date: date, color: stamp.color)
            case nil: return nil
            }
        case .check: return .mark(.check)
        case .cross: return .mark(.cross)
        case .image:
            guard let stamp = activeImage ?? StampLibrary.shared.imageStamps.first else { return nil }
            return StampLibrary.shared.image(of: stamp).map { .image($0) }
        default:
            return nil
        }
    }

    /// Places a stamp or signature: in `rect` (page space; it keeps its proportions,
    /// centred there), or at its own size centred on `point`; upright on screen. Selected
    /// afterwards.
    @discardableResult
    func placeStamp(_ content: StampContent, at point: CGPoint, in rect: CGRect? = nil, on page: PDFPage) -> PDFAnnotation {
        let ratio = content.aspectRatio
        let turns = page.quarterTurns
        var size: CGSize
        if let rect, rect.width > 0, rect.height > 0 {
            let shown = TextBoxLayout.upright(rect.size, turns: turns)
            size = shown.width / shown.height > ratio
                ? CGSize(width: shown.height * ratio, height: shown.height)
                : CGSize(width: shown.width, height: shown.width / ratio)
        } else {
            size = content.defaultSize
        }
        // In the page's space.
        size = TextBoxLayout.upright(size, turns: turns)
        let pageBox = page.bounds(for: .cropBox)
        // No bigger than the page.
        let fit = min(1, pageBox.width / size.width, pageBox.height / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        let centre = rect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? point
        var frame = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, pageBox.minX), pageBox.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, pageBox.minY), pageBox.maxY - frame.height)
        let stamp = StampAnnotation(content: content, bounds: frame, ink: stampInks[content.inkKey], quarterTurns: turns)
        stamp.modificationDate = Date()
        switch content {
        case .signature: add([(page, stamp)], actionName: "Add Signature")
        case .mark(.check): add([(page, stamp)], actionName: "Add Checkmark")
        case .mark(.cross): add([(page, stamp)], actionName: "Add Cross")
        case .image: add([(page, stamp)], actionName: "Add Image")
        default: add([(page, stamp)], actionName: "Add Stamp")
        }
        selectedAnnotation = stamp
        return stamp
    }

    /// Signs a signature field with a saved signature: placed over the field, filling it.
    @MainActor
    func sign(_ field: PDFAnnotation, with signature: Signature) {
        guard let page = field.page else { return }
        let rect = field.bounds.insetBy(dx: field.bounds.width * 0.04, dy: field.bounds.height * 0.08)
        placeStamp(.signature(signature), at: CGPoint(x: rect.midX, y: rect.midY), in: rect, on: page)
    }
}


// MARK: - Signatures from files

/// What a signature made from a file is.
enum SignatureArtKind: String, Codable {
    /// A scan or photo, turned into an ink mask: its strokes are drawn in the signature's
    /// colour and the paper shows through.
    case mask
    /// A vector drawing (PDF, or SVG turned into PDF), drawn as it is, in its own colours.
    case vector
}

/// Signatures from files: making their art, and drawing it.
enum SignatureArt {
    /// The library's Stamps folder, where the art files are (set by `StampLibrary`).
    nonisolated(unsafe) static var folder: URL?
    /// A signature's art: an ink mask, or a PDF page.
    enum Art {
        case mask(CGImage)
        case page(CGPDFPage)
    }

    /// Loaded art, by file name.
    private static let cache = NSCache<NSString, Box>()
    private final class Box {
        let art: Art
        init(_ art: Art) { self.art = art }
    }

    /// Art ready to keep: the file's data and what it is.
    struct Made {
        let data: Data
        let kind: SignatureArtKind
        /// For the preview.
        let preview: Art
    }

    /// The file types a signature can be made from: any picture macOS reads, PDF and SVG.
    static let fileTypes: [UTType] = [.image, .pdf, .svg]

    /// Reads a picked file. PDFs and SVGs stay vector (an SVG is turned into a PDF once,
    /// here); pictures become an ink mask. Nil if it can't be read.
    static func make(from url: URL) -> Made? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .pdf) == true || data.starts(with: Array("%PDF".utf8)) {
            guard let page = pdfPage(from: data) else { return nil }
            return Made(data: data, kind: .vector, preview: .page(page))
        }
        #if os(macOS)
        if type?.conforms(to: .svg) == true, let pdf = pdfData(fromSVG: data), let page = pdfPage(from: pdf) {
            return Made(data: pdf, kind: .vector, preview: .page(page))
        }
        #endif
        guard let picture = StampLibrary.cgImage(from: data), let mask = mask(from: picture),
              let png = pngData(of: mask) else { return nil }
        return Made(data: png, kind: .mask, preview: .mask(mask))
    }

    /// Its natural size (width over height as drawn), if it's made from a file.
    static func size(of signature: Signature) -> CGSize? {
        switch art(of: signature) {
        case .page(let page)?:
            let box = page.getBoxRect(.cropBox)
            let turned = page.rotationAngle % 180 != 0
            return turned ? CGSize(width: box.height, height: box.width) : box.size
        case .mask(let image)?:
            return CGSize(width: image.width, height: image.height)
        case nil:
            return nil
        }
    }

    static func draw(_ signature: Signature, in rect: CGRect, context: CGContext, ink: PlatformColor) {
        guard let art = art(of: signature) else { return }
        draw(art, in: rect, context: context, ink: ink)
    }

    /// Draws art (a mask image or a PDF page), fitted into `rect`.
    static func draw(_ art: Art, in rect: CGRect, context: CGContext, ink: PlatformColor) {
        context.saveGState()
        defer { context.restoreGState() }
        let mask: CGImage
        switch art {
        case .page(let page):
            context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            context.clip(to: page.getBoxRect(.cropBox))
            context.drawPDFPage(page)
            return
        case .mask(let image):
            mask = image
        }
        let size = CGSize(width: mask.width, height: mask.height)
        let scale = min(rect.width / size.width, rect.height / size.height)
        let fitted = CGRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2,
                            width: size.width * scale, height: size.height * scale)
        context.interpolationQuality = .high
        guard let inked = inkImage(mask, ink: ink.cgColor) else {
            context.clip(to: fitted, mask: mask)
            context.setFillColor(ink.cgColor)
            context.fill(fitted)
            return
        }
        context.draw(inked, in: fitted)
    }

    /// The ink as an image, with the mask as its soft mask (an image's own /SMask in a
    /// saved file). Not a clip: PDFKit saves a clip to a mask as a soft mask in the
    /// graphics state, and drops it when it redraws the appearance of a stamp read from a
    /// file that's then moved or resized, which leaves a block of ink. The ink image is as
    /// big as the mask: a smaller one loses its mask the same way.
    private static func inkImage(_ mask: CGImage, ink: CGColor) -> CGImage? {
        let components = ink.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?
            .components ?? []
        let key = "\(ObjectIdentifier(mask).hashValue) \(mask.width)x\(mask.height) \(components)" as NSString
        if let cached = inkCache.object(forKey: key) { return cached.image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: mask.width, height: mask.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(ink)
        context.fill(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        // A grey image as the mask: white shows the ink, black leaves the paper.
        guard let image = context.makeImage()?.masking(mask) else { return nil }
        inkCache.setObject(InkImage(image, mask: mask), forKey: key)
        return image
    }

    /// Ink images, by mask and colour. Each keeps its mask, so the key's mask is never a
    /// new one at the same address.
    private static let inkCache = NSCache<NSString, InkImage>()
    private final class InkImage {
        let image: CGImage
        let mask: CGImage
        init(_ image: CGImage, mask: CGImage) { self.image = image; self.mask = mask }
    }

    private static func art(of signature: Signature) -> Art? {
        guard let file = signature.artFile, let folder else { return nil }
        if let cached = cache.object(forKey: file as NSString) { return cached.art }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { return nil }
        let art: Art?
        switch signature.artKind {
        case .vector: art = pdfPage(from: data).map { .page($0) }
        default: art = StampLibrary.cgImage(fromPNG: data).map { .mask($0) }
        }
        if let art { cache.setObject(Box(art), forKey: file as NSString) }
        return art
    }

    private static func pdfPage(from data: Data) -> CGPDFPage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)?.page(at: 1)
    }

    /// A picture's ink: grey levels where white is ink and black is paper, cropped to the
    /// ink. The paper's shade is the picture's most common brightness (its median), so a
    /// grey or yellowed scan comes out clean too.
    static func mask(from picture: CGImage) -> CGImage? {
        let w = picture.width, h = picture.height
        guard w > 0, h > 0,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // See-through parts count as paper.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        let count = w * h
        var histogram = [Int](repeating: 0, count: 256)
        for i in 0..<count { histogram[Int(pixels[i])] += 1 }
        var seen = 0, paper = 255
        for level in 0..<256 {
            seen += histogram[level]
            if seen * 2 >= count { paper = level; break }
        }
        // Ink fades in from a little darker than the paper to fully dark well below it.
        let start = Double(paper) - 25, full = max(Double(paper) * 0.45, 1)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let value = min(max((start - Double(pixels[i])) / max(start - full, 1), 0), 1)
                pixels[i] = UInt8(value * 255)
                if pixels[i] > 24 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY, let full = context.makeImage() else { return nil }
        // Rows in the bitmap run top down.
        let pad = 2
        let crop = CGRect(x: max(minX - pad, 0), y: max(minY - pad, 0),
                          width: min(maxX + pad, w - 1) - max(minX - pad, 0) + 1,
                          height: min(maxY + pad, h - 1) - max(minY - pad, 0) + 1)
        return full.cropping(to: crop)
    }

    private static func pngData(of image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    #if os(macOS)
    /// An SVG drawn into a one-page PDF, as vectors.
    private static func pdfData(fromSVG data: Data) -> Data? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let pdf = NSMutableData()
        var box = CGRect(origin: .zero, size: image.size)
        guard let consumer = CGDataConsumer(data: pdf),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: box)
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        return pdf as Data
    }
    #endif
}
