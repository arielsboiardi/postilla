#if os(macOS)
import SwiftUI

/// Offers to turn on a form's fields: a document with form fields opens as a static page
/// (see `EditorState.formFieldsEnabled`).
struct FormFieldsBar: View {
    @ObservedObject var editor: EditorState

    private var shown: Bool { editor.hasFormFields && !editor.formFieldsEnabled && !editor.formFieldsBarDismissed }

    var body: some View {
        ZStack {
            if shown { bar }
        }
        .animation(.snappy(duration: 0.2), value: shown)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.and.pencil.and.ellipsis")
                .foregroundStyle(Color.accentColor)
            Text("This document has form fields.")
                .font(.callout)
                .lineLimit(1)
            Button("Fill In") { editor.formFieldsEnabled = true }
                .buttonStyle(.chrome(active: true))
                .help("Turn on the form fields, to type in them, tick boxes and sign")
            Button("Not Now") { editor.formFieldsBarDismissed = true }
                .buttonStyle(.chrome(active: false))
                .help("Keep the form as a static page (Annotate ▸ Fill In Form Fields turns the fields on)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .island()
        .padding(.bottom, 20)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
#endif
