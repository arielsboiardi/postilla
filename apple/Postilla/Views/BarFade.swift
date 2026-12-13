#if os(macOS)
import SwiftUI
import AppKit

/// Settings for how the top of the pages fades out under the Mac tab bar and toolbar.
/// Change these to experiment; everything else follows from them.
enum BarFadeSettings {
    enum Style {
        /// No fade: pages run up to the tab bar at full contrast.
        case none
        /// A short fade just under the tab bar (`TabEdgeFade`); the toolbar floats over
        /// the pages at full contrast.
        case tabEdge
        /// Blur and fade over the whole toolbar height (`BarFade`).
        case full
    }

    /// Which fade is drawn.
    static let style: Style = .full

    // MARK: Short fade (.tabEdge)

    /// How tall the short fade is, in points.
    static let tabEdgeHeight: CGFloat = 22
    /// The canvas colour over the pages in the short fade: each stop is a position
    /// (0 top, 1 bottom) and how opaque the canvas is there.
    static let tabEdgeStops: [(location: CGFloat, opacity: Double)] = [
        (0, 1),
        (0.35, 0.75),
        (1, 0),
    ]

    // MARK: Full fade (.full)

    /// How far below the toolbar the effect reaches, in points. The band starts at the
    /// top of the page area and is `TopBar.height + reachBelowBar` tall.
    static let reachBelowBar: CGFloat = 3

    // MARK: Blur

    /// Turns the blur on or off; the fade below works on its own.
    static let blurEnabled = true

    /// The system material doing the blur. Its tint must match the canvas, or it shows
    /// as a band over bare canvas: `.underPageBackground` is the one that does.
    /// Others to try: `.headerView`, `.contentBackground`, `.windowBackground`, `.sidebar`.
    static let blurMaterial: NSVisualEffectView.Material = .underPageBackground

    /// Where the blur starts fading out, as a fraction of the band: 0 is the top,
    /// 1 the bottom. Above it the blur is at full strength; below it fades to nothing.
    static let blurFullUntil: CGFloat = 0.2

    // MARK: Fade

    /// The canvas colour laid over the pages, top to bottom: each stop is a position in
    /// the band (0 top, 1 bottom) and how opaque the canvas is there (1 hides the page,
    /// 0 shows it). Lower opacities let more of the page show under the bar.
    static let fadeStops: [(location: CGFloat, opacity: Double)] = [
        (0, 1),
        (0.3, 0.85),
        (0.65, 0.45),
        (1, 0),
    ]

    /// The band's full height.
    static var height: CGFloat { TopBar.height + reachBelowBar }
}

/// The band over the top of the pages: a blur, then the canvas colour fading out, so
/// pages soften and melt away under the toolbar instead of meeting it at full contrast.
struct BarFade: View {
    let appearance: PageAppearance

    var body: some View {
        ZStack {
            // The blur's tint only matches the canvas in normal page colours, and only
            // from macOS 27 (before, the under-page material is a darker grey than
            // `Theme.canvasColor`); otherwise the fade alone.
            if BarFadeSettings.blurEnabled && appearance == .normal && Self.blurMatchesCanvas {
                MaterialBlur(material: BarFadeSettings.blurMaterial)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: BarFadeSettings.blurFullUntil),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
            // The canvas itself (already in the page colours), masked into a fade.
            CanvasBackdrop(appearance: appearance)
                .mask {
                    LinearGradient(
                        stops: BarFadeSettings.fadeStops.map {
                            .init(color: .black.opacity($0.opacity), location: $0.location)
                        },
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
        .frame(height: BarFadeSettings.height)
        .allowsHitTesting(false)
    }
    private static var blurMatchesCanvas: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }
}

/// A short fade at the very top of the pages, under the tab bar: pages melt into the
/// canvas there, so the selected tab (in the canvas colour) runs into canvas rather
/// than meeting page text cut off at the edge. The toolbar still floats over the pages.
struct TabEdgeFade: View {
    let appearance: PageAppearance
    var body: some View {
        CanvasBackdrop(appearance: appearance)
            .mask {
                LinearGradient(
                    stops: BarFadeSettings.tabEdgeStops.map {
                        .init(color: .black.opacity($0.opacity), location: $0.location)
                    },
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(height: BarFadeSettings.tabEdgeHeight)
            .allowsHitTesting(false)
    }
}

/// A blur of whatever is behind it in the window.
struct MaterialBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .withinWindow
        view.state = .active
        view.material = material
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}
#endif
