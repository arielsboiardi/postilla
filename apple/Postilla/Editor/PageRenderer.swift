import PDFKit
import CoreGraphics

/// Renders part of a page to an image (link previews, the loupe).
enum PageRenderer {
    /// `region` is in page space; the result is `pixelSize` pixels, on white.
    static func image(of page: PDFPage, region: CGRect, pixelSize: CGSize) -> CGImage? {
        let width = Int(pixelSize.width.rounded()), height = Int(pixelSize.height.rounded())
        guard region.width > 0.5, region.height > 0.5, width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / region.width, y: CGFloat(height) / region.height)
        // `draw(with:to:)` puts the crop box's origin at (0, 0).
        let box = page.bounds(for: .cropBox)
        context.translateBy(x: box.minX - region.minX, y: box.minY - region.minY)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
