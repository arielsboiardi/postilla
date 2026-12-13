import SwiftUI

// The toolbar's menus, drawn by the app so they drop down the same way and on the same
// background as the style panels (DropDown). A row closes its menu when picked.

/// A button that opens a menu of rows under it.
struct DropMenuButton<Label: View, Content: View>: View {
    var help: String = ""
    /// nil: the toolbar's usual padding.
    var horizontalPadding: CGFloat?
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: () -> Content
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: { label() }
            .buttonStyle(ChromeButtonStyle(isActive: shows, horizontalPadding: horizontalPadding))
            .fixedSize()
            .help(help)
            .dropDown(isPresented: $shows) {
                DropMenu(content: content)
            }
    }
}

/// The rows of a menu.
struct DropMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(5)
        .fixedSize()
    }
}

/// A choice in an menu: a checkmark when it's the current one, an optional icon.
struct DropMenuRow: View {
    let title: String
    var systemImage: String?
    var checked = false
    /// Picking it closes the menu. Off for settings tried one after another (a text
    /// box's size), which stay open until a click elsewhere or Escape.
    var closes = true
    /// The title's font (a font's name in that font); nil: the menu's.
    var titleFont: Font?
    let action: () -> Void
    @Environment(\.closeDropDown) private var dismiss
    @State private var hovered = false

    init(_ title: String, systemImage: String? = nil, checked: Bool = false, closes: Bool = true,
         titleFont: Font? = nil, action: @escaping () -> Void) {
        self.title = title
        self.titleFont = titleFont
        self.systemImage = systemImage
        self.checked = checked
        self.closes = closes
        self.action = action
    }

    var body: some View {
        Button {
            action()
            if closes { dismiss() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(checked ? 1 : 0)
                    .frame(width: 14)
                if let systemImage {
                    Image(symbol: systemImage).frame(width: 18)
                }
                Text(title).font(titleFont).lineLimit(1)
                Spacer(minLength: 16)
            }
            .font(.system(size: 13))
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(hovered ? Theme.hover : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A section's title in an menu.
struct DropMenuHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }
}

struct DropMenuDivider: View {
    var body: some View {
        Separator().padding(.vertical, 4).padding(.horizontal, 8)
    }
}
