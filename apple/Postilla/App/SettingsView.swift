#if os(macOS)
import SwiftUI

/// Postilla → Settings… (⌘,)
struct SettingsView: View {
    @AppStorage(ReadingSettings.handSelectsTextKey) private var handSelectsText = true
    @AppStorage(ReadingSettings.handSelectsAnnotationsKey) private var handSelectsAnnotations = false
    @AppStorage(ReadingSettings.autosaveKey) private var autosave = false
    @AppStorage(ReadingSettings.autoReloadKey) private var autoReload = false

    var body: some View {
        Form {
            Section("Saving") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Save changes automatically", isOn: $autosave)
                    Text(autosave
                         ? "Changes are written to the file shortly after you make them. Digitally signed PDFs are still saved only when you choose Save."
                         : "Changes are written when you choose Save (⌘S). Closing a document asks about unsaved changes.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Reload files changed by other apps", isOn: $autoReload)
                    Text(autoReload
                         ? "A file changed by another app is read again at once, unless you have unsaved changes in it."
                         : "When another app changes a file, a bar asks whether to read it again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Hand Tool") {
                Toggle("Select text under the pointer", isOn: $handSelectsText)
                Text(handSelectsText
                     ? "Over text, the hand selects it; elsewhere it moves the page."
                     : "The hand always moves the page.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Select annotations", isOn: $handSelectsAnnotations)
                Text(handSelectsAnnotations
                     ? "A click on an annotation selects it; a drag still moves the page."
                     : "Clicks on annotations go through to the page.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
