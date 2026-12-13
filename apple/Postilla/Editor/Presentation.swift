#if os(macOS)
import AppKit
import PDFKit

/// Shows a document one page at a time, filling the screen, for presenting it.
///
/// A window of its own over the whole screen, with a plain PDF view: black around the
/// page, no bars, no editing. The pages are the editor's own, annotations included.
///
/// Next page: → ↓ Space Return Page Down, or a click.
/// Previous page: ← ↑ Delete Page Up, or a right-click.
/// First and last page: Home, End. A page number and Return goes to that page.
/// B or . blacks the screen out, W or , whites it out; any other key brings the page back.
/// Esc, ⌘. or ⌘W ends the presentation, back in the editor on the page last shown.
@MainActor
final class Presentation {
    static let shared = Presentation()

    private var window: PresentationWindow?
    private var savedOptions: NSApplication.PresentationOptions = []
    private var onEnd: ((PDFPage?) -> Void)?

    var isActive: Bool { window != nil }

    /// Starts presenting `document` from `page` on `screen`. `onEnd` gets the page shown last.
    func start(_ document: PDFDocument, from page: PDFPage?, on screen: NSScreen,
               onEnd: @escaping (PDFPage?) -> Void) {
        guard window == nil else { return }
        self.onEnd = onEnd

        let view = PresentationPDFView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.document = document
        if let page { view.go(to: page) }
        view.onEnd = { [weak self] in self?.end() }

        let window = PresentationWindow(contentRect: screen.frame, styleMask: [.borderless],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.acceptsMouseMovedEvents = true
        window.contentView = view
        window.onEnd = { [weak self] in self?.end() }
        window.setFrame(screen.frame, display: false)
        self.window = window

        // A window in macOS full screen already has the menu bar and Dock out of the way
        // (and options can't be set there).
        savedOptions = NSApp.presentationOptions
        if !savedOptions.contains(.fullScreen) {
            NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        }

        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    func end() {
        guard let window else { return }
        self.window = nil
        let page = (window.contentView as? PDFView)?.currentPage
        if !savedOptions.contains(.fullScreen) {
            NSApp.presentationOptions = savedOptions
        }
        window.orderOut(nil)
        window.contentView = nil
        let onEnd = self.onEnd
        self.onEnd = nil
        onEnd?(page)
    }
}

/// A borderless window that can take the keyboard, and keeps the app's menu shortcuts
/// (Close Tab, Save...) from reaching the document hidden behind it.
private final class PresentationWindow: NSWindow {
    var onEnd: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.contains(.command) else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w", ".":
            onEnd?()
            return true
        case "q", "h", "m":
            // Quit, Hide and Minimize still work (quitting ends the presentation too).
            return super.performKeyEquivalent(with: event)
        default:
            return true
        }
    }

    override func cancelOperation(_ sender: Any?) { onEnd?() }
}

/// The page view: one page at a time, scaled to fit, on black.
private final class PresentationPDFView: PDFView {
    var onEnd: (() -> Void)?

    /// Digits typed so far, for going to a page.
    private var typedNumber = "" { didSet { updateNumberLabel() } }
    private let numberLabel = NSTextField(labelWithString: "")
    /// The rounded box behind the page number.
    private let numberBox = NSView()
    /// Covers the page while the screen is blacked or whited out.
    private let blank = NSView()
    private var cursorTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        displayMode = .singlePage
        displayDirection = .vertical
        displaysPageBreaks = false
        displayBox = .cropBox
        pageShadowsEnabled = false
        backgroundColor = .black
        autoScales = true

        blank.wantsLayer = true
        blank.isHidden = true
        blank.autoresizingMask = [.width, .height]
        blank.frame = bounds
        addSubview(blank)

        numberLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .medium)
        numberLabel.textColor = .white
        numberLabel.alignment = .center
        numberBox.wantsLayer = true
        numberBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        numberBox.layer?.cornerRadius = 12
        numberBox.isHidden = true
        numberBox.addSubview(numberLabel)
        addSubview(numberBox)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        layoutNumberLabel()
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        NSCursor.setHiddenUntilMouseMoves(true)
        if !blank.isHidden {
            // Any key brings the page back, except the other colour's, which switches to it.
            if let color = blankColor(for: event.charactersIgnoringModifiers?.lowercased()),
               color.cgColor != blank.layer?.backgroundColor {
                showBlank(color)
            } else {
                blank.isHidden = true
            }
            return
        }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return super.keyDown(with: event) }

        switch Int(event.keyCode) {
        case 53: // Esc
            if typedNumber.isEmpty { onEnd?() } else { typedNumber = "" }
            return
        case 36, 76: // Return, Enter
            if let number = Int(typedNumber) {
                typedNumber = ""
                goToPage(number: number)
            } else {
                typedNumber = ""
                goToNextPage(nil)
            }
            return
        case 124, 125, 121, 49: // →, ↓, Page Down, Space
            typedNumber = ""
            event.modifierFlags.contains(.shift) && event.keyCode == 49 ? goToPreviousPage(nil) : goToNextPage(nil)
            return
        case 123, 126, 116: // ←, ↑, Page Up
            typedNumber = ""
            goToPreviousPage(nil)
            return
        case 51: // Delete
            if typedNumber.isEmpty { goToPreviousPage(nil) } else { typedNumber.removeLast() }
            return
        case 115: // Home
            typedNumber = ""
            goToFirstPage(nil)
            return
        case 119: // End
            typedNumber = ""
            goToLastPage(nil)
            return
        default:
            break
        }

        guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else { return }
        if key.allSatisfy(\.isNumber) {
            if typedNumber.count < 6 { typedNumber += key }
        } else if let color = blankColor(for: key) {
            typedNumber = ""
            showBlank(color)
        }
        // Other keys do nothing (and don't beep).
    }

    /// Goes to page `number`, counted from 1.
    private func goToPage(number: Int) {
        guard let document, document.pageCount > 0 else { return }
        let index = min(max(number, 1), document.pageCount) - 1
        if let page = document.page(at: index) { go(to: page) }
    }

    private func blankColor(for key: String?) -> NSColor? {
        switch key {
        case "b", ".": .black
        case "w", ",": .white
        default: nil
        }
    }

    private func showBlank(_ color: NSColor) {
        blank.layer?.backgroundColor = color.cgColor
        blank.isHidden = false
    }

    private func updateNumberLabel() {
        numberBox.isHidden = typedNumber.isEmpty
        guard !typedNumber.isEmpty else { return }
        let count = document?.pageCount ?? 0
        numberLabel.stringValue = "Page \(typedNumber) of \(count)"
        layoutNumberLabel()
    }

    private func layoutNumberLabel() {
        numberLabel.sizeToFit()
        let padding = CGSize(width: 20, height: 10)
        let label = numberLabel.frame.size
        numberLabel.setFrameOrigin(CGPoint(x: padding.width, y: padding.height))
        let size = CGSize(width: label.width + 2 * padding.width, height: label.height + 2 * padding.height)
        numberBox.frame = CGRect(x: (bounds.width - size.width) / 2, y: 48,
                                 width: size.width, height: size.height)
    }

    // MARK: Mouse

    /// A click on a link follows it; anywhere else it goes to the next page.
    override func mouseDown(with event: NSEvent) {
        if !blank.isHidden {
            blank.isHidden = true
            return
        }
        if isOverLink(event) {
            super.mouseDown(with: event)
        } else {
            typedNumber = ""
            goToNextPage(nil)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isOverLink(event) { super.mouseUp(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {}

    override func rightMouseDown(with event: NSEvent) {
        if !blank.isHidden {
            blank.isHidden = true
            return
        }
        typedNumber = ""
        goToPreviousPage(nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    /// The pointer hides again after a moment of not moving.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        cursorTimer?.invalidate()
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { _ in
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cursorTimer?.invalidate()
            cursorTimer = nil
        }
    }

    private func isOverLink(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false) else { return false }
        let pagePoint = convert(point, to: page)
        guard let annotation = page.annotation(at: pagePoint) else { return false }
        return annotation.type == "Link" || annotation.url != nil || annotation.action != nil
    }
}
#endif
