#if os(macOS)
import XCTest
import PDFKit
import SwiftUI

/// With a mode open the toolbar hangs further down over the pages: they don't move for
/// it, but can be scrolled clear of it (`AnnotatingPDFView.extraTopScroll`).
final class ToolbarScrollTests: XCTestCase {
    private let bar: CGFloat = 68
    private let extra: CGFloat = 72

    func testPagesScrollClearOfOpenToolbar() throws {
        let document = try SaveIntegrityTests.open("export-marks.pdf")
        let view = AnnotatingPDFView(frame: CGRect(x: 0, y: 0, width: 700, height: 500))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.document = document
        view.autoScales = true
        view.topContentInset = bar
        defer {
            NSObject.cancelPreviousPerformRequests(withTarget: view)
            view.document = nil
            window.close()
        }
        settle(view)
        let page = try XCTUnwrap(document.page(at: 0))
        func pageTop() -> CGFloat { view.swiftUIRect(fromPage: page.bounds(for: view.displayBox), on: page).minY }

        scrollToTop(view)
        let resting = pageTop()
        let scale = view.scaleFactor
        XCTAssertGreaterThanOrEqual(resting, bar - 1)

        // Opening the toolbar leaves the page where it is...
        view.extraTopScroll = extra
        settle(view)
        XCTAssertEqual(pageTop(), resting, accuracy: 1)
        XCTAssertEqual(view.scaleFactor, scale, accuracy: 0.001)

        // ...but it can be scrolled clear of it, and stays there.
        scrollToTop(view)
        settle(view)
        XCTAssertEqual(pageTop(), resting + extra, accuracy: 1)

        // Closing takes the room away again.
        view.extraTopScroll = 0
        settle(view)
        XCTAssertEqual(pageTop(), resting, accuracy: 1)
    }

    /// The document's view gives the pages that room as modes open and close.
    func testOpeningModeGivesRoom() throws {
        let editor = EditorState(document: try SaveIntegrityTests.open("export-marks.pdf"))
        let host = NSHostingView(rootView: DocumentView(editor: editor))
        host.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        settle(host)
        let view = try XCTUnwrap(editor.pdfView)
        waitForTopInset(TopBar.height, of: view, "just opened")

        editor.mode = .annotate
        let formatBarBottom = TopBar.topPadding + TopBar.openModeHeight + FormatBar.gap + FormatBar.height
        waitForTopInset(formatBarBottom + TopBar.bottomPadding, of: view, "mode open")

        editor.mode = .read
        waitForTopInset(TopBar.height, of: view, "mode closed")
    }

    /// The insets are set a turn after SwiftUI's update (`PDFKitView`), and PDFKit may
    /// still be setting up its scroll view: give them time on a slow machine.
    private func waitForTopInset(_ wanted: CGFloat, of view: AnnotatingPDFView, _ state: String,
                                 line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while view.internalScrollView?.contentInsets.top != wanted, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(view.internalScrollView?.contentInsets.top, wanted,
                       "\(state); asked for \(view.topContentInset) + \(view.extraTopScroll)", line: line)
    }

    private func settle(_ view: NSView) {
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    /// As far as the scroll view lets the pages come down.
    private func scrollToTop(_ view: AnnotatingPDFView) {
        guard let scroll = view.internalScrollView else { return XCTFail("no scroll view") }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += clip.isFlipped ? -10_000 : 10_000
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}
#endif
