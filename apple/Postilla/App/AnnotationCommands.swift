import SwiftUI

/// Menu bar commands (macOS, and iPad with a hardware keyboard).
struct AnnotationCommands: Commands {
    @FocusedObject private var editor: EditorState?

    /// One way a tool works (Squiggly, Replace Text...), ticked while the tool is in use
    /// that way. Picking it picks the tool set that way; picking it again puts the tool
    /// down. ⌃⌘ and the tool's key for the first way, ⌃⌥⌘ for the second.
    private func choice(_ title: String, tool: AnnotationTool, isSet: Bool, shortcut: KeyEquivalent?,
                        optionShortcut: KeyEquivalent?, set: @escaping () -> Void) -> some View {
        let isActive = isSet && editor?.tool == tool && editor?.mode == .annotate
        return Toggle(title, isOn: Binding(get: { isActive }, set: { _ in
            guard let editor else { return }
            if isActive {
                editor.toggle(tool)
            } else {
                set()
                editor.pick(tool)
            }
        }))
        .modifier(MenuShortcut(key: shortcut ?? optionShortcut,
                               modifiers: shortcut != nil ? [.command, .control] : [.command, .control, .option]))
    }

    var body: some Commands {
        CommandMenu("Annotate") {
            Button(editor?.mode == .annotate ? "Stop Annotating" : "Start Annotating") {
                guard let editor else { return }
                editor.mode = editor.mode == .annotate ? .read : .annotate
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(editor == nil)

            Divider()

            ForEach(AnnotationTool.annotateTools) { tool in
                if tool == .underline {
                    // Each way the tool works, ticked when it's the one in use.
                    Menu(tool.title) {
                        ForEach(UnderlineStyle.allCases) { style in
                            choice(style.title, tool: tool, isSet: editor?.underlineStyle == style,
                                   shortcut: style == .straight ? tool.shortcut : nil,
                                   optionShortcut: style == .squiggly ? tool.shortcut : nil) {
                                editor?.underlineStyle = style
                            }
                        }
                    }
                    .disabled(editor == nil)
                } else if tool == .strikeOut {
                    Menu(tool.title) {
                        ForEach(TextEdit.allCases) { edit in
                            choice(edit.title, tool: tool, isSet: editor?.textEdit == edit,
                                   shortcut: edit == .strikeOut ? tool.shortcut : nil,
                                   optionShortcut: edit == .replace ? tool.shortcut : nil) {
                                editor?.textEdit = edit
                            }
                        }
                    }
                    .disabled(editor == nil)
                } else if let key = tool.shortcut {
                    Button(tool.title) { editor?.toggle(tool) }
                        .keyboardShortcut(key, modifiers: [.command, .control])
                        .disabled(editor == nil)
                }
            }

            Divider()

            Section(EditorMode.sign.title) {
                Button(editor?.mode == .sign ? "Close Fill & Sign" : "Fill & Sign") {
                    guard let editor else { return }
                    editor.mode = editor.mode == .sign ? .read : .sign
                }
                .disabled(editor == nil)
                Toggle("Fill In Form Fields", isOn: Binding(
                    get: { editor?.formFieldsEnabled ?? false },
                    set: { editor?.formFieldsEnabled = $0 }
                ))
                .disabled(editor?.hasFormFields != true)
                ForEach(AnnotationTool.signTools) { tool in
                    if let key = tool.shortcut {
                        Button(tool.title) { editor?.toggle(tool) }
                            .keyboardShortcut(key, modifiers: [.command, .control])
                            .disabled(editor == nil)
                    }
                }
            }
        }

        CommandGroup(after: .sidebar) {
            Button("Toggle Sidebar") { editor?.toggleSidebar() }
                // iPadOS puts its own "Show Sidebar" item on ⌃⌘S in the View menu
                // and throws at launch if another command uses the same keys.
                #if os(macOS)
                .keyboardShortcut("s", modifiers: [.command, .control])
                #else
                .keyboardShortcut("s", modifiers: [.command, .option])
                #endif
            Button("Page Overview") { editor?.showsPageOverview.toggle() }
                .keyboardShortcut("g", modifiers: [.command, .option])
            Divider()
            Button("Back") { editor?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!(editor?.canGoBack ?? false))
            Button("Forward") { editor?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!(editor?.canGoForward ?? false))
            #if os(macOS)
            Divider()
            Button("Hand Tool") { editor?.toggle(.hand) }
            Button("Loupe") { editor?.showsLoupe.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .control])
            Button("Page Colors") { editor?.togglePageAppearance() }
                .keyboardShortcut("i", modifiers: [.command, .control])
            Divider()
            Button("Start Presentation") { editor?.startPresentation() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(editor == nil)
            #endif
            Divider()
            Button("Zoom In") { editor?.zoom(by: 1.25) }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { editor?.zoom(by: 0.8) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Zoom to Fit") { editor?.zoomToFit() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            ForEach(PageLayout.allCases) { layout in
                Toggle(layout.title, isOn: Binding(
                    get: { editor?.pageLayout == layout },
                    set: { if $0 { editor?.pageLayout = layout } }
                ))
                .keyboardShortcut(layout.shortcut, modifiers: [.command, .option])
                .disabled(editor == nil)
            }
            Divider()
        }

        CommandGroup(after: .textEditing) {
            Button("Find in Document") { editor?.beginSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(editor == nil)
        }
    }
}

/// A keyboard shortcut, if there is one.
private struct MenuShortcut: ViewModifier {
    let key: KeyEquivalent?
    let modifiers: EventModifiers

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key, modifiers: modifiers)
        } else {
            content
        }
    }
}
