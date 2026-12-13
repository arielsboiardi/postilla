import SwiftUI
import PDFKit
import CoreImage

/// Drawn over the PDF: the outline of the selected annotation and the floating markup bar.
struct CanvasOverlay: View {
    @ObservedObject var overlay: OverlayState
    let editor: EditorState
    /// Which parts to draw. The Mac draws page marks with the page (under the floating
    /// sidebar) and popups in a separate copy above it.
    var parts: Parts = .all
    /// How much of the top the floating toolbar covers: drop-downs open below their bar
    /// rather than under it.
    var topInset: CGFloat = 0

    enum Parts {
        /// Everything.
        case all
        /// Things that belong to the page: the text selection, the selected annotation's
        /// outline and grips, note markers, and the loupe.
        case pageMarks
        /// Things that float above it: link previews, bars and the note card.
        case popups
    }

    private var showsMarks: Bool { parts != .popups }
    private var showsPopups: Bool { parts != .pageMarks }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if showsMarks {
                    pageMarks
                    lens
                }
                if showsPopups { popups(in: geometry.size) }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .inlineDropDowns(topInset: topInset)
        }
        // Keep the lens and previews inside the page area, off the toolbars.
        .clipped()
    }

    @ViewBuilder
    private var pageMarks: some View {
        ForEach(Array(overlay.selectionLines.enumerated()), id: \.offset) { _, line in
            Rectangle()
                .fill(Color.accentColor.opacity(0.28))
                .frame(width: line.width, height: line.height)
                .position(x: line.midX, y: line.midY)
        }
        .allowsHitTesting(false)

        if let frame = overlay.annotationFrame {
            RoundedRectangle(cornerRadius: 3)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: frame.width + 8, height: frame.height + 8)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
        }

        // Resize grips on a selected area or text box (dragging them is handled by the PDF view).
        if let frame = overlay.annotationFrame, let selected = editor.selectedAnnotation {
            ForEach(ResizeHandle.handles(for: selected), id: \.self) { handle in
                // Page space has y up; the overlay has y down.
                let point = CGPoint(x: frame.midX + handle.x * frame.width / 2,
                                    y: frame.midY - handle.y * frame.height / 2)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(Color.accentColor, lineWidth: 1.5))
                    .frame(width: 8, height: 8)
                    .position(point)
            }
            .allowsHitTesting(false)
        }

        // The points of a Line, selected or being drawn (dragging them is handled by the
        // PDF view).
        if let line = overlay.linePoints {
            // Smaller and fainter, between the points: drag one to bend the line there.
            ForEach(Array(line.midpoints.enumerated()), id: \.offset) { _, point in
                Circle()
                    .fill(Color.white.opacity(0.9))
                    .overlay(Circle().stroke(Color(line.color.withAlphaComponent(0.6)), lineWidth: 1.5))
                    .frame(width: 7, height: 7)
                    .position(point)
            }
            .allowsHitTesting(false)
            ForEach(Array(line.points.enumerated()), id: \.offset) { _, point in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color(line.color.withAlphaComponent(1)), lineWidth: 2))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .frame(width: 9, height: 9)
                    .position(point)
            }
            .allowsHitTesting(false)
        }

        // Range handles on selected text markup (dragging them is handled by the PDF view):
        // a bracket-like bar at the start and at the end.
        if let ends = overlay.markupEnds, let color = editor.selectedAnnotation?.color {
            RangeHandle(line: ends.start, isStart: true, color: color)
            RangeHandle(line: ends.end, isStart: false, color: color)
        }

        // A faint tint on the fields to fill in, as the Windows and Linux app shows them:
        // PDFKit draws fields as on paper (`StickyNoteDrawing`), plain white. Clicks go
        // through to the field.
        ForEach(overlay.fieldTints) { tint in
            RoundedRectangle(cornerRadius: tint.isRound ? min(tint.frame.width, tint.frame.height) / 2 : 1)
                .fill(Color.accentColor.opacity(0.08))
                .frame(width: tint.frame.width, height: tint.frame.height)
                .position(x: tint.frame.midX, y: tint.frame.midY)
                .allowsHitTesting(false)
        }

        // "Sign here" on empty signature fields: a click opens the signatures (as a click
        // on the field does).
        ForEach(overlay.signHere) { flag in
            Button {
                editor.pdfView?.signField(flag.field)
            } label: {
                SignHereTag()
            }
            .buttonStyle(.plain)
            .help("Sign here")
            .fixedSize()
            .position(x: flag.frame.minX + SignHereTag.size.width / 2,
                      y: flag.frame.minY + SignHereTag.size.height / 2)
        }

        // Post-its beside the text for annotations with a note; a Replace or Insert shows
        // its own symbol, its note being the text to put in.
        ForEach(overlay.noteMarkers) { marker in
            let annotation = marker.annotation
            let color = Color((annotation.isCaret ? annotation.caretColor : annotation.color).withAlphaComponent(1))
            Button {
                editor.noteEditingAnnotation = annotation
            } label: {
                if annotation.isCaret {
                    TextEditIcon(color: color, replaces: annotation.isReplaceCaret, size: marker.size.width)
                } else {
                    PostItIcon(color: color, size: marker.size.width)
                }
            }
            .buttonStyle(.plain)
            .help(markerHelp(for: annotation))
            .position(marker.center)
        }
    }

    /// A marker's tooltip: the note, or for a Replace "old → new".
    private func markerHelp(for annotation: PDFAnnotation) -> String {
        let note = editor.note(of: annotation)
        guard annotation.isCaret else { return note }
        if let page = annotation.page, let struck = annotation.replacedText {
            return "\(EditorState.text(for: struck, on: page)) → \(note)"
        }
        return "Insert: \(note)"
    }

    /// The loupe sits on the page, under the floating toolbar and sidebar.
    @ViewBuilder
    private var lens: some View {
        if let loupe = overlay.loupe {
            LoupeLens(loupe: loupe)
                .position(loupe.center)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func popups(in size: CGSize) -> some View {
        if let preview = overlay.linkPreview {
            LinkPreviewCard(content: preview.content)
                .fixedSize()
                .position(previewPosition(for: preview, in: size))
                .allowsHitTesting(false)
                .transition(.opacity)
        }

        // Clicked annotation: colour, note, delete (not while its note is open, nor while
        // typing in it).
        if let frame = overlay.annotationFrame, let annotation = editor.selectedAnnotation,
           overlay.noteCardAnchor == nil, editor.textEditingAnnotation !== annotation {
            AnnotationBar(editor: editor, annotation: annotation)
                .environment(\.dropDownInline, true)
                .fixedSize()
                .position(barPosition(for: frame, in: size))
                .transition(.opacity)
        }

        // The open note: a post-it card next to its marker.
        if let anchor = overlay.noteCardAnchor, let annotation = editor.noteEditingAnnotation {
            NoteCard(editor: editor, annotation: annotation)
                .id(ObjectIdentifier(annotation))
                .position(cardPosition(next: anchor, in: size))
        }

        if let frame = overlay.textSelectionFrame {
            SelectionBar(editor: editor)
                .fixedSize()
                .position(barPosition(for: frame, in: size))
                .transition(.opacity)
        }
    }

    /// To the right of the marker, top-aligned with it; kept inside the view.
    private func cardPosition(next anchor: CGRect, in size: CGSize) -> CGPoint {
        let card = NoteCard.size, margin: CGFloat = 8
        var x = anchor.maxX + 6 + card.width / 2
        if x + card.width / 2 > size.width - margin { x = anchor.minX - 6 - card.width / 2 }
        x = min(max(x, card.width / 2 + margin), size.width - card.width / 2 - margin)
        let y = min(max(anchor.minY + card.height / 2, card.height / 2 + margin), size.height - card.height / 2 - margin)
        return CGPoint(x: x, y: y)
    }

    /// Below the link, or above it if there's no room; kept inside the view.
    private func previewPosition(for preview: LinkPreviewState, in size: CGSize) -> CGPoint {
        let card = LinkPreviewCard.cardSize(for: preview.content)
        let anchor = preview.anchor, gap: CGFloat = 8, margin: CGFloat = 8
        var y = anchor.maxY + gap + card.height / 2
        if y + card.height / 2 > size.height - margin, anchor.minY - gap - card.height > margin {
            y = anchor.minY - gap - card.height / 2
        }
        let halfWidth = card.width / 2
        let x = min(max(anchor.midX, halfWidth + margin), max(size.width - halfWidth - margin, halfWidth + margin))
        return CGPoint(x: x, y: max(y, card.height / 2 + margin))
    }

    /// Above the selection, across from its middle (kept inside the view sideways).
    private func barPosition(for frame: CGRect, in size: CGSize) -> CGPoint {
        let halfWidth: CGFloat = 150, gap: CGFloat = 24
        let x = min(max(frame.midX, halfWidth), max(size.width - halfWidth, halfWidth))
        // Always above, moving with the page (under the toolbar, out of the window)
        // rather than jumping below or sticking to the edge.
        return CGPoint(x: x, y: frame.minY - gap)
    }
}

/// Quick markup for selected text: highlight colours, underline, strikethrough, copy.
private struct SelectionBar: View {
    let editor: EditorState

    var body: some View {
        HStack(spacing: 2) {
            ForEach([MarkupColor.yellow, .green, .blue, .pink], id: \.self) { color in
                Button {
                    editor.markupSelection(.highlight, color: color)
                } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: 15, height: 15)
                        .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                }
                .buttonStyle(.chrome)
                .help("Highlight \(color.title)")
            }

            Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)

            // As the Underline tool is set: straight or squiggly.
            Button { editor.markupSelection(.underline) } label: { Image(symbol: editor.underlineStyle.systemImage) }
                .buttonStyle(.chrome)
                .help(editor.underlineStyle.title)
            Button { editor.markupSelection(.strikeOut) } label: { Image(systemName: "strikethrough") }
                .buttonStyle(.chrome)
                .help("Strikethrough")

            Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)

            Button { editor.copySelection() } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.chrome)
                .help("Copy")
        }
        .padding(5)
        .island(cornerRadius: 11)
    }
}

/// Hover card for a link: a crop of the target (equation, reference, page) or a web address.
private struct LinkPreviewCard: View {
    let content: LinkPreviewContent

    static let captionHeight: CGFloat = 22

    /// The card's size, used for positioning before layout.
    static func cardSize(for content: LinkPreviewContent) -> CGSize {
        if content.image == nil { return CGSize(width: min(420, CGFloat(content.caption.count) * 6.5 + 40), height: 30) }
        return CGSize(width: content.size.width + 2, height: content.size.height + captionHeight + 2)
    }

    var body: some View {
        Group {
            if let image = content.image {
                VStack(spacing: 0) {
                    Image(decorative: image, scale: content.renderScale)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: content.size.width, height: content.size.height)
                    Separator()
                    Text(content.caption)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .frame(height: Self.captionHeight - 1)
                        .background(Theme.bar)
                }
                .frame(width: content.size.width)
            } else {
                Label(content.caption, systemImage: "link")
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: 420, minHeight: 28)
                    .background(Theme.bar)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.separator))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }
}

/// The magnifying lens: a magnified view of the page centred on the pointer.
private struct LoupeLens: View {
    let loupe: LoupeState

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: loupe.cornerRadius, style: .continuous)
        Image(decorative: lensImage, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: loupe.size.width, height: loupe.size.height)
            .clipShape(shape)
            .overlay(shape.stroke(Color.primary.opacity(0.35), lineWidth: 1))
            .overlay(shape.stroke(Color.white.opacity(0.6), lineWidth: 3).padding(1))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
    }

    /// The page render, recoloured like the page view (sepia, dark, …).
    private var lensImage: CGImage {
        #if os(macOS)
        let filters = PageAppearanceFilters.filters(for: loupe.appearance)
        guard !filters.isEmpty else { return loupe.image }
        var image = CIImage(cgImage: loupe.image)
        for filter in filters {
            filter.setValue(image, forKey: kCIInputImageKey)
            image = filter.outputImage ?? image
        }
        return CIContext().createCGImage(image, from: CIImage(cgImage: loupe.image).extent) ?? loupe.image
        #else
        return loupe.image
        #endif
    }
}

/// Shown above a clicked annotation: its colour (with opacity, for marks and notes), a
/// line's style or an area's outline and fill, its note, and delete.
private struct AnnotationBar: View {
    @ObservedObject var editor: EditorState
    let annotation: PDFAnnotation

    var body: some View {
        let _ = editor.revision // refresh after colour or note changes
        let hasNote = !editor.note(of: annotation).isEmpty
        if annotation.isTextBox {
            TextBoxBar(editor: editor, annotation: annotation)
        } else {
            bar(hasNote: hasNote)
        }
    }

    private func bar(hasNote: Bool) -> some View {
        HStack(spacing: 2) {
            // Stamps, signatures and marks placed here can be recoloured (ink colours);
            // images, and stamps read from a file (drawn from their saved picture), can't.
            if let stamp = annotation as? StampAnnotation {
                if stamp.isRecolourable {
                    ColorDots(selection: stamp.color.withAlphaComponent(1), size: 15, presets: ColorPreset.stampInks) { color in
                        let ink = color.withAlphaComponent(1)
                        editor.edit(stamp, actionName: "Change Color") { $0.color = ink }
                        editor.stampInks[stamp.content.inkKey] = ink
                    }
                    .padding(.horizontal, 4)

                    Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)
                }
            } else if !annotation.isStamp {
                // Marks and notes have no line style: their opacity is part of the colour.
                ColorDots(selection: annotation.supportsWidth ? annotation.color.withAlphaComponent(1) : annotation.color,
                          size: 15, allowsOpacity: !annotation.supportsWidth) { color in
                    editor.edit(annotation, actionName: "Change Color") {
                        $0.setColor(color.withAlphaComponent(1))
                        if !$0.supportsWidth { $0.setOpacity(color.alphaValue) }
                        $0.applyStoredStyle()
                    }
                }
                .padding(.horizontal, 4)

                Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)
            }

            // On the Mac, the rest of its settings are in the format bar under the toolbar.
            #if os(iOS)
            if annotation.isArea {
                AnnotationAreaParts(editor: editor, annotation: annotation)
            } else if annotation.supportsWidth {
                LineStyleButton(
                    width: annotation.lineWidth, dash: annotation.lineDash, opacity: Double(annotation.opacity),
                    // An open Line can have arrows; a drawing or a closed Line can't.
                    arrows: annotation.isSpline && !annotation.splineIsClosed ? annotation.lineArrows : nil,
                    onWidth: { width in
                        editor.edit(annotation, actionName: "Change Thickness") { $0.changeLineWidth(width) }
                    },
                    onDash: { dash in
                        editor.edit(annotation, actionName: "Change Line Style") { $0.setLineDash(dash) }
                    },
                    onOpacity: { opacity in
                        editor.edit(annotation, actionName: "Change Opacity") { $0.setOpacity(opacity) }
                    },
                    onArrows: { arrows in
                        guard let points = annotation.splinePoints else { return }
                        editor.edit(annotation, actionName: "Change Arrows") {
                            AnnotationFactory.setSpline(points, arrows: arrows, of: $0)
                        }
                    })
            }
            #endif

            // What Fill & Sign places (signatures, stamps, marks, images) takes no note.
            if !annotation.isStamp {
                Button {
                    editor.noteEditingAnnotation = annotation
                } label: {
                    Image(systemName: hasNote ? "note.text" : "note.text.badge.plus")
                }
                .buttonStyle(.chrome)
                .help(hasNote ? "Edit Note" : "Add Note")
            }

            Button {
                editor.delete(annotation)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.chrome)
            .help("Delete \(annotation.displayName)")
        }
        .padding(5)
        .island(cornerRadius: 11)
    }
}

/// A selected text box's bar: its text colour, typing in it, and delete (on iOS its text
/// style too; on the Mac that's in the format bar).
private struct TextBoxBar: View {
    @ObservedObject var editor: EditorState
    let annotation: PDFAnnotation

    var body: some View {
        let _ = editor.revision // refresh after changes
        HStack(spacing: 2) {
            ColorDots(selection: annotation.textColor, size: 15, presets: ColorPreset.text) { color in
                editor.edit(annotation, actionName: "Change Text Colour") { $0.fontColor = color.withAlphaComponent(1) }
            }
            .padding(.horizontal, 4)

            Separator(vertical: true).frame(height: 16).padding(.horizontal, 3)

            #if os(iOS)
            // The system's popover holds its text style (on the Mac, the format bar does).
            TextStyleButton(
                font: annotation.textBoxFont, alignment: annotation.textBoxAlignment,
                background: annotation.textBoxBackground,
                onFont: { font in editor.edit(annotation, actionName: "Change Font") { $0.setTextBoxFont(font) } },
                onAlignment: { alignment in
                    editor.edit(annotation, actionName: "Change Alignment") { $0.setTextBoxAlignment(alignment) }
                },
                onBackground: { background in
                    editor.edit(annotation, actionName: "Change Background") { $0.setTextBoxBackground(background) }
                })
            #endif

            Button {
                editor.beginTextEditing(annotation)
            } label: {
                Image(systemName: "character.cursor.ibeam")
            }
            .buttonStyle(.chrome)
            .help("Edit Text")

            Button {
                editor.delete(annotation)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.chrome)
            .help("Delete Text Box")
        }
        .padding(5)
        .island(cornerRadius: 11)
    }
}

/// The "Sign here" flag: a tab pointing right, in a warm colour that stands out on forms.
private struct SignHereTag: View {
    static let size = CGSize(width: 66, height: 17)

    var body: some View {
        Text("Sign here")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.leading, 6)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
            .background(FlagShape().fill(Color(red: 0.86, green: 0.33, blue: 0.24)))
            .contentShape(FlagShape())
    }

    private struct FlagShape: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let tip = rect.height / 2
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - tip, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - tip, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

/// A small post-it: a square note with a folded corner, in the annotation's colour.
/// One end of a text range: a vertical line the height of the line of text, with a small
/// triangle outside it pointing into the range: above the line at the start (▶), below
/// it at the end (◀). Drawn in a deeper shade of the mark's own colour.
private struct RangeHandle: View {
    /// The line it ends, in overlay coordinates.
    let line: CGRect
    /// The start of the range (triangle on top, pointing right) or its end (triangle
    /// below, pointing left).
    let isStart: Bool
    let color: PlatformColor

    /// Triangle size: how far it reaches along the line, and its height.
    static let triangle = CGSize(width: 6, height: RangeHandleMetrics.triangleHeight)
    /// The line's thickness.
    private let barWidth: CGFloat = 2

    var body: some View {
        let x = isStart ? line.minX : line.maxX
        let t = Self.triangle
        Path { path in
            // The vertical line, through the line of text.
            path.addRect(CGRect(x: x - barWidth / 2, y: line.minY, width: barWidth, height: line.height))
            // The triangle beyond it, its upright side continuing the line.
            let base = x - (isStart ? barWidth / 2 : -barWidth / 2)
            let (top, bottom) = isStart ? (line.minY - t.height, line.minY) : (line.maxY, line.maxY + t.height)
            let tip = isStart ? base + t.width : base - t.width
            path.move(to: CGPoint(x: base, y: top))
            path.addLine(to: CGPoint(x: tip, y: (top + bottom) / 2))
            path.addLine(to: CGPoint(x: base, y: bottom))
            path.closeSubpath()
        }
        .fill(Color(handleColor))
        .allowsHitTesting(false)
    }

    /// The mark's colour, opaque and a little darker so it shows over the mark itself.
    private var handleColor: PlatformColor {
        let opaque = color.withAlphaComponent(1)
        #if os(macOS)
        return opaque.blended(withFraction: 0.3, of: .black) ?? opaque
        #else
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard opaque.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return opaque }
        return PlatformColor(hue: h, saturation: s, brightness: b * 0.7, alpha: 1)
        #endif
    }
}

/// The margin marker of a Replace or Insert: a rounded tile in its colour with the
/// edit's symbol drawn as a line icon, as the Windows and Linux app draws it (Lucide's
/// text cursor for Replace; a caret below a line of text for Insert).
struct TextEditIcon: View {
    let color: Color
    let replaces: Bool
    var size: CGFloat = 18

    var body: some View {
        RoundedRectangle(cornerRadius: size / 4)
            .fill(color)
            .overlay(RoundedRectangle(cornerRadius: size / 4).stroke(Color.black.opacity(0.25), lineWidth: 0.5))
            .overlay(
                TextEditSymbol(replaces: replaces)
                    .stroke(.white, style: StrokeStyle(lineWidth: size * 0.75 / 12, lineCap: .round, lineJoin: .round))
                    .frame(width: size * 0.75, height: size * 0.75))
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
            .contentShape(Rectangle())
    }
}

/// The symbol's strokes, on Lucide's 24-point grid scaled to fit.
private struct TextEditSymbol: Shape {
    let replaces: Bool

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale) }
        var path = Path()
        if replaces {
            // An I-beam: a stem with curved ends opening left and right.
            path.move(to: p(17, 22)); path.addLine(to: p(16, 22))
            path.addQuadCurve(to: p(12, 18), control: p(12, 22))
            path.addLine(to: p(12, 6))
            path.addQuadCurve(to: p(16, 2), control: p(12, 2))
            path.addLine(to: p(17, 2))
            path.move(to: p(7, 22)); path.addLine(to: p(8, 22))
            path.addQuadCurve(to: p(12, 18), control: p(12, 22))
            path.move(to: p(7, 2)); path.addLine(to: p(8, 2))
            path.addQuadCurve(to: p(12, 6), control: p(12, 2))
        } else {
            path.move(to: p(4, 6)); path.addLine(to: p(20, 6))
            path.move(to: p(6, 19)); path.addLine(to: p(12, 10)); path.addLine(to: p(18, 19))
        }
        return path
    }
}

struct PostItIcon: View {
    let color: Color
    var size: CGFloat = 18

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            PostItShape()
                .fill(color.opacity(0.9))
                .overlay(PostItShape().stroke(Color.black.opacity(0.25), lineWidth: 0.5))
            // Folded corner.
            Path { p in
                let fold = size * 0.3
                p.move(to: CGPoint(x: size - fold, y: size))
                p.addLine(to: CGPoint(x: size - fold, y: size - fold))
                p.addLine(to: CGPoint(x: size, y: size - fold))
                p.closeSubpath()
            }
            .fill(Color.black.opacity(0.18))
            // Two "lines of writing".
            VStack(alignment: .leading, spacing: size * 0.14) {
                Capsule().frame(width: size * 0.55, height: 1.2)
                Capsule().frame(width: size * 0.4, height: 1.2)
            }
            .foregroundStyle(Color.black.opacity(0.35))
            .frame(width: size, height: size, alignment: .topLeading)
            .padding(.top, size * 0.28)
            .padding(.leading, size * 0.2)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
        .contentShape(Rectangle())
    }
}

/// A square with its bottom-right corner cut off (the fold).
private struct PostItShape: Shape {
    func path(in rect: CGRect) -> Path {
        let fold = rect.width * 0.3
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - fold))
        p.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// A selected area's outline and fill: a button showing which it has, and its menu.
#if os(iOS)
private struct AnnotationAreaParts: View {
    @ObservedObject var editor: EditorState
    let annotation: PDFAnnotation
    @State private var shows = false

    var body: some View {
        let _ = editor.revision // refresh after changes
        Button { shows.toggle() } label: {
            Image(systemName: !annotation.isFilled ? "rectangle.dashed"
                  : annotation.hasOutline ? "rectangle.inset.filled" : "rectangle.fill")
                .frame(width: 20)
        }
        .buttonStyle(.chrome(active: shows))
        .help("Outline and fill")
        .dropDown(isPresented: $shows) { parts.padding(14) }
    }

    private var parts: some View {
        let _ = editor.revision
        let tool = editor.style(for: .area)
        return AreaParts(
            outlined: annotation.hasOutline,
            filled: annotation.isFilled,
            // Without an outline: the Area tool's, for when it's turned back on.
            width: annotation.hasOutline ? annotation.lineWidth : tool.width,
            dash: annotation.hasOutline ? annotation.lineDash : tool.dash,
            opacity: Double(annotation.opacity),
            // Not filled yet: the Area tool's fill opacity.
            fillOpacity: annotation.isFilled ? Double(annotation.fillOpacity) : tool.fillOpacity,
            fillColor: annotation.fillFollowsOutline ? nil : annotation.fillColor,
            outlineColor: annotation.color.withAlphaComponent(1),
            onOutline: { outlined in
                editor.edit(annotation, actionName: outlined ? "Add Outline" : "Remove Outline") {
                    $0.setOutline(outlined, width: tool.width, dash: tool.dash)
                }
            },
            onFill: { filled in
                editor.edit(annotation, actionName: filled ? "Add Fill" : "Remove Fill") {
                    $0.setFill(filled, opacity: tool.fillOpacity, color: tool.fillColor)
                }
            },
            onWidth: { width in
                editor.edit(annotation, actionName: "Change Thickness") { $0.changeLineWidth(width) }
            },
            onDash: { dash in
                editor.edit(annotation, actionName: "Change Line Style") { $0.setLineDash(dash) }
            },
            onOpacity: { opacity in
                editor.edit(annotation, actionName: "Change Opacity") { $0.setOpacity(opacity) }
            },
            onFillOpacity: { opacity in
                editor.edit(annotation, actionName: "Change Fill") { $0.setFill(true, opacity: opacity) }
            },
            onFillColor: { fill in
                editor.edit(annotation, actionName: "Change Fill Colour") { $0.setFillColor(fill) }
            })
    }
}
#endif

