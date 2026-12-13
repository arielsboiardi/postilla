#if os(macOS)
import SwiftUI

/// Shown when another app changed a document's file and it wasn't read again on its own
/// (Save and Reload Automatically is off, or there are unsaved changes here).
struct ChangedOnDiskBar: View {
    @ObservedObject var document: OpenDocument

    var body: some View {
        ZStack {
            if document.changedOnDisk { bar }
        }
        .animation(.snappy(duration: 0.2), value: document.changedOnDisk)
    }

    private var bar: some View {
        HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(edited ? "This file was changed by another app."
                            : "“\(document.title)” was changed by another app.")
                    .font(.callout)
                    .lineLimit(1)
                Button(edited ? "Use Theirs" : "Reload") { document.reload() }
                    .buttonStyle(.chrome(active: !edited))
                    .help(edited ? "Read the file again, dropping your latest changes" : "Read the file again")
                Button(edited ? "Keep Mine" : "Ignore") { document.keepChanges() }
                    .buttonStyle(.chrome(active: edited))
                    .help(edited ? "Keep your version; saving writes it over theirs" : "Keep showing this version")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .island()
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var edited: Bool { document.isEdited }
}
#endif
