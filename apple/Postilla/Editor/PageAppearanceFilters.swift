#if os(macOS)
import AppKit
import CoreImage

/// Core Image filters that recolour pages for each `PageAppearance`.
///
/// Each style maps black (text) to an ink colour and white (paper) to a paper colour,
/// channel by channel, so figures and highlights keep their colours roughly rather than
/// being flattened to two tones. Dark styles first invert brightness and turn hues back
/// half a turn, so yellow stays yellow.
enum PageAppearanceFilters {
    /// The appearance form fields are drawn and saved in (`StickyNoteDrawing`): the light
    /// one, whatever the system's. Pages are paper: their colours come from the filters
    /// below alone.
    static let paper = NSAppearance(named: .aqua)!

    static func filters(for appearance: PageAppearance) -> [CIFilter] {
        switch appearance {
        case .normal:
            return []
        case .dark:
            return (invertKeepingHue() + [mapInverted(text: rgb(0.88, 0.88, 0.88), paper: rgb(0.11, 0.11, 0.12))])
                .compactMap { $0 }
        case .night:
            // Dark with warm tones for long reading in dim light: warm charcoal paper,
            // soft cream text (about 12:1, no pure black or white, less blue light).
            return (invertKeepingHue() + [mapInverted(text: rgb(0xe6, 0xdc, 0xc8, scale: 255), paper: rgb(0x1c, 0x1a, 0x17, scale: 255))])
                .compactMap { $0 }
        case .sepia:
            return [map(ink: rgb(0.30, 0.22, 0.14), paper: rgb(0.96, 0.91, 0.80))].compactMap { $0 }
        case .solarizedLight:
            // Solarized base3 paper; base02 for text (the palette's base00 is too faint for
            // the thin, small type of most PDFs).
            return [map(ink: rgb(0x07, 0x36, 0x42, scale: 255), paper: rgb(0xfd, 0xf6, 0xe3, scale: 255))]
                .compactMap { $0 }
        case .solarizedDark:
            // Solarized base03 paper; base2 for text (base0 is too faint for small PDF type).
            return (invertKeepingHue() + [mapInverted(text: rgb(0xee, 0xe8, 0xd5, scale: 255), paper: rgb(0x00, 0x2b, 0x36, scale: 255))])
                .compactMap { $0 }
        }
    }

    /// `image` recoloured like the pages, for things drawn outside the PDF view (link
    /// previews), which its filters don't reach.
    static func apply(_ appearance: PageAppearance, to image: CGImage) -> CGImage {
        let filters = filters(for: appearance)
        guard !filters.isEmpty else { return image }
        let input = CIImage(cgImage: image)
        var output = input
        for filter in filters {
            filter.setValue(output, forKey: kCIInputImageKey)
            output = filter.outputImage ?? output
        }
        return context.createCGImage(output, from: input.extent) ?? image
    }

    /// Core Image's default linear working space: the same one macOS uses for the page
    /// view's filters, so previews come out the same as the pages.
    private static let context = CIContext()

    /// The canvas around the pages (and under the islands): a shade off the paper —
    /// darker for light styles, lighter for dark ones. Not filtered: given as it shows.
    static func canvasColor(for appearance: PageAppearance) -> NSColor {
        switch appearance {
        case .normal: Theme.canvasColor
        case .sepia: NSColor(srgbRed: 0.86, green: 0.80, blue: 0.68, alpha: 1)
        case .solarizedLight: NSColor(srgbRed: 0xee / 255, green: 0xe8 / 255, blue: 0xd5 / 255, alpha: 1) // base2
        case .dark: NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1)
        case .night: NSColor(srgbRed: 0x27 / 255, green: 0x24 / 255, blue: 0x1f / 255, alpha: 1)
        case .solarizedDark: NSColor(srgbRed: 0x07 / 255, green: 0x36 / 255, blue: 0x42 / 255, alpha: 1) // base02
        }
    }

    /// PDFKit's drop shadows around pages. The dark styles invert them into a light glow
    /// around the page edges, so they're off there.
    static func showsPageShadows(for appearance: PageAppearance) -> Bool {
        switch appearance {
        case .normal, .sepia, .solarizedLight: true
        case .dark, .night, .solarizedDark: false
        }
    }

    // MARK: - Building blocks

    private typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, scale: CGFloat = 1) -> RGB {
        (r / scale, g / scale, b / scale)
    }

    /// Black → `ink`, white → `paper`, linearly per channel.
    ///
    /// The filters run in linear light (on the page view and in `apply`), while the colours
    /// here are written as sRGB, as they should look: convert them, or every style comes
    /// out lighter than written.
    private static func map(ink sRGBInk: RGB, paper sRGBPaper: RGB) -> CIFilter? {
        guard let filter = CIFilter(name: "CIColorMatrix") else { return nil }
        let ink = linear(sRGBInk)
        let paper = linear(sRGBPaper)
        filter.setValue(CIVector(x: paper.r - ink.r, y: 0, z: 0, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: 0, y: paper.g - ink.g, z: 0, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: 0, y: 0, z: paper.b - ink.b, w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        filter.setValue(CIVector(x: ink.r, y: ink.g, z: ink.b, w: 0), forKey: "inputBiasVector")
        return filter
    }

    private static func linear(_ c: RGB) -> RGB {
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return (channel(c.r), channel(c.g), channel(c.b))
    }

    /// For use after `invertKeepingHue()`: the page is now black and text white, so
    /// black → `paper` and white → `text`.
    private static func mapInverted(text: RGB, paper: RGB) -> CIFilter? {
        map(ink: paper, paper: text)
    }

    private static func invertKeepingHue() -> [CIFilter?] {
        let hue = CIFilter(name: "CIHueAdjust")
        hue?.setValue(Double.pi, forKey: kCIInputAngleKey)
        return [CIFilter(name: "CIColorInvert"), hue]
    }
}
#endif
