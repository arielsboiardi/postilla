import SwiftUI

extension View {
    /// Shows `content` under this view while `isPresented` is true. On the Mac it hangs from
    /// the button like a menu (the menu background, no arrow), follows the button when it
    /// moves (a selected annotation's bar, as the page scrolls) and closes on a click
    /// elsewhere or Escape; on iPad it's a popover.
    func dropDown<Content: View>(isPresented: Binding<Bool>,
                                 @ViewBuilder content: @escaping () -> Content) -> some View {
        let close = CloseDropDown { isPresented.wrappedValue = false }
        #if os(macOS)
        return modifier(DropDownModifier(isPresented: isPresented) {
            content().environment(\.closeDropDown, close)
        })
        #else
        return popover(isPresented: isPresented, arrowEdge: .bottom) {
            content().environment(\.closeDropDown, close)
        }
        #endif
    }
}

/// A drop-down drawn in the view itself instead of a window of its own: the selected
/// annotation's bar sets this, so its menus scroll with the page and go under the
/// toolbar and out of the window with it. The view showing them needs
/// `inlineDropDowns()`.
extension EnvironmentValues {
    @Entry var dropDownInline = false
}

extension View {
    /// Draws the inline drop-downs opened inside this view, centred on their buttons
    /// (moved sideways to stay inside the view). They open above their bar, which sits
    /// above its annotation, so the annotation stays in sight while it's styled; where
    /// there's no room above (under `topInset`, the floating toolbar), just below the bar.
    func inlineDropDowns(topInset: CGFloat = 0) -> some View {
        overlayPreferenceValue(InlineDropDownKey.self) { items in
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    // Holds the stack to the whole view, so the guides below place the
                    // drop-downs in it (alone, a drop-down would become the stack).
                    Color.clear.allowsHitTesting(false)
                    ForEach(items) { item in
                        let button = proxy[item.anchor]
                        item.content
                            .fixedSize()
                            .menuSurface()
                            .alignmentGuide(.leading) { d in
                                -min(max(button.midX - d.width / 2, 8), proxy.size.width - d.width - 8)
                            }
                            .alignmentGuide(.top) { d in
                                -DropDownPlacement.top(height: d.height, button: button, topInset: topInset)
                            }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
    }

    fileprivate func menuSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: DropDownStyle.radius, style: .continuous)
        #if os(macOS)
        return background(MaterialBlur(material: .menu))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        #else
        return background(.regularMaterial, in: shape)
        #endif
    }
}

enum DropDownPlacement {
    static let margin: CGFloat = 8

    /// Where a drop-down `height` tall goes: its top edge, in the view. Above its bar if
    /// there's room under `topInset` (the floating toolbar); otherwise just below the
    /// bar, over the annotation, rather than jumping across it.
    static func top(height: CGFloat, button: CGRect, topInset: CGFloat) -> CGFloat {
        let gap = DropDownStyle.gap
        // The bar's buttons sit in a bar with some padding round them.
        let bar = button.insetBy(dx: 0, dy: -6)
        let above = bar.minY - gap - height
        if above >= topInset + margin { return above }
        return bar.maxY + gap
    }
}

enum DropDownStyle {
    static let gap: CGFloat = 4
    static let radius: CGFloat = 8
}

struct InlineDropDownItem: Identifiable {
    let id: UUID
    let anchor: Anchor<CGRect>
    let content: AnyView
}

struct InlineDropDownKey: PreferenceKey {
    static let defaultValue: [InlineDropDownItem] = []
    static func reduce(value: inout [InlineDropDownItem], nextValue: () -> [InlineDropDownItem]) {
        value.append(contentsOf: nextValue())
    }
}

/// Closes the drop-down a view is in (a menu row, once picked).
struct CloseDropDown {
    let action: () -> Void
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var closeDropDown = CloseDropDown {}
}

#if os(macOS)
import AppKit

/// Keeps the button's place in the window, so the drop-down moves with it.
private struct DropDownModifier<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let panel: () -> Panel
    @State private var frame = CGRect.zero
    @State private var id = UUID()
    @State private var outside = ClickOutside()
    @Environment(\.dropDownInline) private var inline

    func body(content: Content) -> some View {
        if inline {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { outside.areas[0] = $0 }
                .anchorPreference(key: InlineDropDownKey.self, value: .bounds) { anchor in
                    guard isPresented else { return [] }
                    let shown = panel()
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { outside.areas[1] = $0 }
                    return [InlineDropDownItem(id: id, anchor: anchor, content: AnyView(shown))]
                }
                .onChange(of: isPresented, initial: true) { _, shows in
                    if shows {
                        outside.start { isPresented = false }
                    } else {
                        outside.stop()
                    }
                }
                .onDisappear { outside.stop() }
        } else {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .background(DropDownAnchor(isPresented: $isPresented, frame: frame, content: panel))
        }
    }
}

/// For an inline drop-down: closes it on a click outside it and its button (in this
/// window, except in the colour panel), a click in another app, or Escape.
private final class ClickOutside {
    /// The button and the drop-down, in the window's SwiftUI coordinates.
    var areas: [CGRect] = [.zero, .zero]
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?

    func start(onClose: @escaping () -> Void) {
        stop()
        let window = NSApp.keyWindow
        let close = { DispatchQueue.main.async(execute: onClose) }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, !(event.window is NSColorPanel) else { return event }
            guard let window, event.window === window, let root = window.contentView else {
                close()
                return event
            }
            let point = CGPoint(x: event.locationInWindow.x, y: root.bounds.height - event.locationInWindow.y)
            if !self.areas.contains(where: { $0.contains(point) }) { close() }
            return event
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event } // Escape
            close()
            return nil
        } as Any)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { _ in close() }) {
            monitors.append(global)
        }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                          object: nil, queue: .main) { _ in close() }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    deinit { stop() }
}

private struct DropDownAnchor<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    /// Not read: a change in it updates the view, which moves the drop-down.
    let frame: CGRect
    let content: () -> Content

    func makeCoordinator() -> DropDownController { DropDownController() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ anchor: NSView, context: Context) {
        let controller = context.coordinator
        controller.onClose = { [$isPresented] in $isPresented.wrappedValue = false }
        if isPresented {
            controller.show(AnyView(content()), under: anchor)
        } else {
            controller.close()
        }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: DropDownController) {
        coordinator.close()
    }
}

/// A borderless panel that can still take typing (the thickness field).
private final class DropDownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class DropDownController {
    var onClose: () -> Void = {}
    private var panel: DropDownPanel?
    private var hosting: NSHostingView<AnyView>?
    private weak var anchor: NSView?
    private var contentSize = CGSize.zero
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    private static let gap = DropDownStyle.gap
    private static let radius = DropDownStyle.radius
    /// The least height left for it above the bottom of the screen; it scrolls below that.
    private static let minHeight: CGFloat = 80

    func show(_ content: AnyView, under anchor: NSView) {
        self.anchor = anchor
        // Scrolls when the screen cuts it off below.
        let root = AnyView(ScrollView(.vertical) {
            content
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] size in
                    self?.contentSize = size
                    self?.place()
                }
        }
        .scrollBounceBehavior(.basedOnSize))
        if let hosting {
            hosting.rootView = root
            place()
            return
        }
        guard let parent = anchor.window else { return }

        contentSize = NSHostingView(rootView: content.fixedSize()).fittingSize
        let hosting = NSHostingView(rootView: root)
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: contentSize))
        background.material = .menu
        background.state = .active
        background.blendingMode = .behindWindow
        background.maskImage = Self.roundedMask(radius: Self.radius)
        hosting.frame = background.bounds
        hosting.autoresizingMask = [.width, .height]
        background.addSubview(hosting)

        let panel = DropDownPanel(contentRect: background.frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = background
        self.panel = panel
        self.hosting = hosting

        place()
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        watch(parent: parent)
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        hosting = nil
    }

    /// Always centred under the anchor, even past the window's edge; shorter (and
    /// scrolling) where the screen ends, so it never jumps to the other side.
    private func place() {
        guard let panel, let anchor, let window = anchor.window else { return }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? rect
        let top = rect.minY - Self.gap
        let room = max(top - screen.minY - 4, Self.minHeight)
        let size = CGSize(width: contentSize.width, height: min(contentSize.height, room))
        let x = min(max(rect.midX - size.width / 2, screen.minX + 4), screen.maxX - size.width - 4)
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func watch(parent: NSWindow) {
        // A click outside closes it, except on its own button (which toggles it) and in
        // the colour panel its colour well opens.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window === panel || event.window is NSColorPanel { return event }
            if let anchor = self.anchor, event.window === anchor.window,
               anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
                return event
            }
            self.dismiss()
            return event
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event } // Escape
            self?.dismiss()
            return nil
        } as Any)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.dismiss()
        }) {
            monitors.append(global)
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.dismiss()
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
            self?.dismiss()
        })
    }

    private func dismiss() {
        close()
        let onClose = onClose
        DispatchQueue.main.async { onClose() }
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
#endif
