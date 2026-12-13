import SwiftUI
import UniformTypeIdentifiers

// The Signature and Stamp tools' menus, and the sheets that make signatures and stamps.

/// A menu row showing a stamp or signature, with a button to delete it if it's the user's own.
struct StampMenuRow: View {
    let content: StampContent
    var title: String?
    var checked = false
    var onDelete: (() -> Void)?
    let action: () -> Void
    @Environment(\.closeDropDown) private var dismiss
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                action()
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .opacity(checked ? 1 : 0)
                        .frame(width: 14)
                    Image(platformImage: StampDrawing.image(of: content, height: 26))
                        .frame(maxWidth: 170, maxHeight: 26, alignment: .leading)
                    if let title { Text(title).font(.system(size: 13)).lineLimit(1) }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .opacity(hovered ? 1 : 0.35)
                .help("Delete")
                .accessibilityLabel("Delete")
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5).fill(hovered ? Theme.hover : .clear))
        .onHover { hovered = $0 }
    }
}

/// The Signature tool's menu: the saved signatures, and New Signature.
struct SignatureMenu: View {
    @ObservedObject var editor: EditorState
    @ObservedObject private var library = StampLibrary.shared

    var body: some View {
        let active = editor.activeSignature ?? library.signatures.first
        ForEach(library.signatures) { signature in
            StampMenuRow(content: .signature(signature), checked: signature.id == active?.id,
                         onDelete: {
                             library.remove(signature)
                             if editor.activeSignature?.id == signature.id { editor.activeSignature = nil }
                         }) {
                editor.activeSignature = signature
                editor.tool = .signature
            }
        }
        if !library.signatures.isEmpty { DropMenuDivider() }
        DropMenuRow("New Signature…", systemImage: "plus") { editor.showsSignatureCreator = true }
    }
}

/// The Stamp tool's menu: the standard stamps, the user's text and image stamps, and
/// ways to make more.
struct StampMenu: View {
    @ObservedObject var editor: EditorState
    @ObservedObject private var library = StampLibrary.shared

    var body: some View {
        DropMenuHeader("Standard")
        ForEach(StandardStamp.allCases) { stamp in
            StampMenuRow(content: .standard(stamp), checked: editor.activeStamp == .standard(stamp)) {
                pick(.standard(stamp))
            }
        }
        if !library.textStamps.isEmpty {
            DropMenuDivider()
            DropMenuHeader("Yours")
            ForEach(library.textStamps) { stamp in
                StampMenuRow(content: .text(stamp.text, date: stamp.dated ? "Date" : nil, color: stamp.color),
                             checked: editor.activeStamp == .text(stamp),
                             onDelete: { library.remove(stamp); forget(.text(stamp)) }) {
                    pick(.text(stamp))
                }
            }
        }
        DropMenuDivider()
        DropMenuRow("New Text Stamp…", systemImage: "textformat") { editor.showsTextStampCreator = true }
    }

    private func pick(_ choice: StampChoice) {
        editor.activeStamp = choice
        editor.tool = .stamp
    }

    private func forget(_ choice: StampChoice) {
        if editor.activeStamp == choice { editor.activeStamp = .standard(.approved) }
    }
}

// MARK: - Making a signature

/// Draw a signature (mouse, trackpad, finger or Pencil) or type one in a handwriting font.
struct SignatureCreator: View {
    @ObservedObject var editor: EditorState
    @Environment(\.dismiss) private var dismiss

    private enum Mode: String, CaseIterable, Identifiable {
        case draw = "Draw", type = "Type", file = "Image"
        var id: String { rawValue }
    }

    @State private var mode = Mode.draw
    @State private var strokes: [[CGPoint]] = []
    @State private var current: [CGPoint] = []
    @State private var name = ""
    @State private var fontName = Signature.fonts.first ?? "SnellRoundhand"
    @State private var color = StampColor.black
    /// Image: the art made from the picked file, and whether the last file couldn't be read.
    @State private var art: SignatureArt.Made?
    @State private var choosingFile = false
    @State private var unreadable = false

    private let padSize = CGSize(width: 460, height: 170)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Signature").font(.headline)
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch mode {
            case .draw: drawingPad
            case .type: typing
            case .file: filePicker
            }

            HStack(spacing: 8) {
                // Vector art keeps its own colours.
                if !(mode == .file && art?.kind == .vector) {
                Text("Colour").foregroundStyle(.secondary)
                StampColorRow(color: $color, presets: [.black, .navy, .blue])
                }
                Spacer()
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(mode == .file ? art == nil : signature == nil)
            }
        }
        .padding(20)
        .frame(width: padSize.width + 40)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: SignatureArt.fileTypes) { result in
            if case .success(let url) = result { read(url) }
        }
    }

    /// Image: a scan or photo of a signature (its strokes become ink in the colour below,
    /// the paper see-through), or a PDF or SVG (kept as vectors, in its own colours).
    private var filePicker: some View {
        ZStack {
            if let art {
                Canvas { context, size in
                    context.withCGContext { cg in
                        // The canvas runs y down; the art is drawn y up.
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                        SignatureArt.draw(art.preview, in: CGRect(origin: .zero, size: size).insetBy(dx: 24, dy: 20),
                                          context: cg, ink: color.platformColor)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "signature").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text(unreadable ? "That file couldn't be read as a picture, PDF or SVG."
                                    : "A scan or photo of your signature, or a PDF or SVG")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Drop it here, or").font(.callout).foregroundStyle(.secondary)
                }
                .padding(.bottom, 30)
            }
        }
        .frame(width: padSize.width, height: padSize.height)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: art == nil ? [5, 4] : [])))
        .overlay(alignment: art == nil ? .bottom : .topTrailing) {
            Button(art == nil ? "Choose File…" : "Choose Another…") { choosingFile = true }
                .padding(art == nil ? 16 : 8)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            read(url)
            return true
        }
    }

    private func read(_ url: URL) {
        art = SignatureArt.make(from: url)
        unreadable = art == nil
    }

    private var drawingPad: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { context, _ in
                let path = Path(StampDrawing.signaturePath(drawn(strokes + [current])).path)
                // signaturePath turns y up; the pad draws y down.
                var flip = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -padSize.height)
                let shown = Path(path.cgPath.copy(using: &flip) ?? path.cgPath)
                context.stroke(shown, with: .color(Color(color.platformColor)),
                               style: StrokeStyle(lineWidth: padSize.height / 60, lineCap: .round, lineJoin: .round))
            }
            .frame(width: padSize.width, height: padSize.height)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
            .overlay(alignment: .bottom) {
                VStack(spacing: 2) {
                    Rectangle().fill(Color.gray.opacity(0.4)).frame(height: 1)
                    if strokes.isEmpty && current.isEmpty {
                        Text("Sign here").font(.caption).foregroundStyle(.gray)
                    }
                }
                .padding(.horizontal, 30)
                .padding(.bottom, strokes.isEmpty && current.isEmpty ? 12 : 30)
                .allowsHitTesting(false)
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.2)))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let point = CGPoint(x: min(max(value.location.x, 0), padSize.width),
                                            y: min(max(value.location.y, 0), padSize.height))
                        if let last = current.last, hypot(last.x - point.x, last.y - point.y) < 1 { return }
                        current.append(point)
                    }
                    .onEnded { _ in
                        if !current.isEmpty { strokes.append(current) }
                        current = []
                    }
            )
            if !strokes.isEmpty {
                Button("Clear") { strokes = [] }
                    .padding(8)
            }
        }
    }

    private var typing: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Your name", text: $name)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Signature.fonts, id: \.self) { font in
                        Button { fontName = font } label: {
                            Text(name.isEmpty ? "Your name" : name)
                                .font(.custom(font, size: 30))
                                .foregroundStyle(Color(color.platformColor).opacity(name.isEmpty ? 0.35 : 1))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                .padding(.horizontal, 10)
                                .background(RoundedRectangle(cornerRadius: 6)
                                    .fill(fontName == font ? Color.accentColor.opacity(0.15) : Color.clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: padSize.height - 30)
        }
    }

    private func drawn(_ strokes: [[CGPoint]]) -> Signature {
        Signature(strokes: strokes.filter { !$0.isEmpty }, size: padSize, color: color)
    }

    /// The signature as it stands, if there's anything to save.
    private var signature: Signature? {
        switch mode {
        case .draw:
            return strokes.isEmpty ? nil : drawn(strokes)
        case .type:
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : Signature(text: trimmed, fontName: fontName, color: color)
        case .file:
            return nil
        }
    }

    private func save() {
        let made: Signature?
        if mode == .file {
            made = art.flatMap { StampLibrary.shared.addSignature(art: $0, color: color) }
        } else {
            made = signature
            if let made { StampLibrary.shared.add(made) }
        }
        guard let signature = made else { return }
        editor.activeSignature = signature
        if let field = editor.fieldAwaitingSignature, field.page != nil {
            editor.sign(field, with: signature)
        } else {
            editor.tool = .signature
        }
        close()
    }

    private func close() {
        editor.fieldAwaitingSignature = nil
        dismiss()
    }
}

// MARK: - Making a text stamp

struct TextStampCreator: View {
    @ObservedObject var editor: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var color = StampColor.red
    @State private var dated = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Text Stamp").font(.headline)
            TextField("Text, e.g. RECEIVED", text: $text)
                .textFieldStyle(.roundedBorder)
            Toggle("Add the date and time it's placed", isOn: $dated)
            HStack(spacing: 8) {
                Text("Colour").foregroundStyle(.secondary)
                StampColorRow(color: $color, presets: StampColor.allCases)
            }
            HStack {
                Spacer()
                Image(platformImage: StampDrawing.image(of: preview, height: 44))
                Spacer()
            }
            .frame(height: 60)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var preview: StampContent {
        .text(trimmed.isEmpty ? "TEXT" : trimmed,
              date: dated ? Date().formatted(date: .abbreviated, time: .shortened) : nil, color: color)
    }

    private func save() {
        let stamp = TextStamp(text: trimmed, color: color, dated: dated)
        StampLibrary.shared.add(stamp)
        editor.activeStamp = .text(stamp)
        editor.tool = .stamp
        dismiss()
    }
}

/// The Image tool's menu: the images used before, and a way to add one.
struct ImageMenu: View {
    @ObservedObject var editor: EditorState
    @ObservedObject private var library = StampLibrary.shared

    var body: some View {
        ForEach(library.imageStamps) { stamp in
            if let image = library.image(of: stamp) {
                StampMenuRow(content: .image(image), title: stamp.name,
                             checked: (editor.activeImage ?? library.imageStamps.first) == stamp,
                             onDelete: {
                                 library.remove(stamp)
                                 if editor.activeImage == stamp { editor.activeImage = nil }
                             }) {
                    editor.activeImage = stamp
                    editor.pick(.image)
                }
            }
        }
        if !library.imageStamps.isEmpty { DropMenuDivider() }
        DropMenuRow("Add Image…", systemImage: "plus") { editor.showsImageStampPicker = true }
    }
}

/// The Date tool's menu: how the date is written.
struct DateMenu: View {
    @ObservedObject var editor: EditorState

    var body: some View {
        ForEach(DateStyle.allCases) { style in
            DropMenuRow(style.string(), checked: editor.dateStyle == style) {
                editor.dateStyle = style
                editor.pick(.date)
            }
        }
    }
}

/// The sheets and file picker the Signature and Stamp tools open.
struct StampSheets: ViewModifier {
    @ObservedObject var editor: EditorState

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $editor.showsSignatureCreator, onDismiss: { editor.fieldAwaitingSignature = nil }) {
                SignatureCreator(editor: editor)
            }
            .sheet(isPresented: $editor.showsTextStampCreator) {
                TextStampCreator(editor: editor)
            }
            .fileImporter(isPresented: $editor.showsImageStampPicker, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result, let stamp = StampLibrary.shared.addImage(from: url) else { return }
                editor.activeImage = stamp
                editor.pick(.image)
            }
    }
}

/// A dialog's ink choice: preset circles, then a well for any other colour.
private struct StampColorRow: View {
    @Binding var color: StampColor
    let presets: [StampColor]

    var body: some View {
        ForEach(presets) { option in
            Button { color = option } label: {
                Circle().fill(Color(option.platformColor)).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.primary.opacity(color == option ? 0.8 : 0.15),
                                             lineWidth: color == option ? 2 : 0.5).padding(-3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(option.title)
        }
        ColorPicker("Other Colour", selection: Binding(
            get: { Color(color.platformColor) },
            set: { color = StampColor(PlatformColor($0)) }
        ), supportsOpacity: false)
        .labelsHidden()
        .help("Other Colour")
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(Color.primary.opacity(0.8), lineWidth: 2)
            .opacity(color.name == nil ? 1 : 0))
    }
}
