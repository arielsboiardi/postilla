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

/// Shown the first time a save had to write a document's whole file anew, rather than
/// add the changes at its end (see `FileBridge`).
struct WholeSaveBar: View {
    @ObservedObject var document: OpenDocument

    var body: some View {
        ZStack {
            if let why = document.wholeSaveNotice { bar(why) }
        }
        .animation(.snappy(duration: 0.2), value: document.wholeSaveNotice)
    }

    private func bar(_ why: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.secondary)
            Text("“\(document.title)” was saved by writing the whole file anew: \(why).")
                .font(.callout)
                .lineLimit(2)
                .help("Changes are normally added at the end of the file, which keeps everything else as it was.")
            Button("OK") { document.dismissWholeSaveNotice() }
                .buttonStyle(.chrome(active: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .island()
        .padding(.bottom, 20)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
#endif
