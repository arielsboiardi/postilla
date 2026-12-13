import SwiftUI
import PDFKit

/// An annotation's note as a post-it card next to its marker: type straight into it,
/// change the colour with the wheel, or delete the note. It saves when it closes
/// (clicking elsewhere on the page, Esc, or opening another note).
struct NoteCard: View {
    static let size = CGSize(width: 340, height: 210)

    @ObservedObject var editor: EditorState
    let annotation: PDFAnnotation
    @State private var text: String
    @State private var showsColors = false
    @FocusState private var focused: Bool

    init(editor: EditorState, annotation: PDFAnnotation) {
        self.editor = editor
        self.annotation = annotation
        _text = State(initialValue: annotation.contents ?? "")
    }

    private var tint: Color { Color(annotation.color.withAlphaComponent(1)) }

    var body: some View {
        let _ = editor.revision // colour changes
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: $text)
                .font(.system(size: 14.5))
                .foregroundStyle(Color.black)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(.horizontal, 12)
                .padding(.top, 12)

            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showsColors.toggle() }
                } label: {
                    ColorWheel(size: 22)
                }
                .buttonStyle(.plain)
                .help("Colour")

                if showsColors {
                    ColorDots(selection: annotation.isCaret ? annotation.caretColor : annotation.color, size: 13) { color in
                        // Both halves of a Replace mark change together.
                        for member in [annotation, annotation.textEditPartner].compactMap({ $0 }) {
                            editor.edit(member, actionName: "Change Color") {
                                $0.color = color.withAlphaComponent($0.color.alphaValue)
                            }
                        }
                    }
                    .transition(.opacity)
                }

                Spacer()

                Button {
                    // An empty note is removed on close (a sticky note entirely).
                    text = ""
                    editor.noteEditingAnnotation = nil
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 18.5))
                        .foregroundStyle(Color(red: 0.9, green: 0.3, blue: 0.3))
                }
                .buttonStyle(.plain)
                .help(annotation.subtypeName == "Text" ? "Delete Note" : "Remove Note")
            }
            .padding(12)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            // Paper tinted with the annotation's colour.
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.white)
                .overlay(RoundedRectangle(cornerRadius: 5).fill(tint.opacity(0.3)))
        }
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(tint.opacity(0.9), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .environment(\.colorScheme, .light) // a paper note, also in dark mode
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onDisappear {
            editor.setNote(text, of: annotation)
            editor.noteEditorClosed(for: annotation)
        }
        #if os(macOS)
        .onExitCommand { editor.noteEditingAnnotation = nil }
        #endif
    }
}

/// A small colour wheel, for the note's colour button.
private struct ColorWheel: View {
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red],
                                  center: .center))
            .overlay(Circle().stroke(Color.black.opacity(0.15), lineWidth: 0.5))
            .frame(width: size, height: size)
    }
}
