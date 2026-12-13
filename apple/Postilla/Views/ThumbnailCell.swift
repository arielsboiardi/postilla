import SwiftUI
import PDFKit

/// A page thumbnail with its number underneath. Re-renders when `revision` changes.
struct ThumbnailCell: View {
    let page: PDFPage?
    let label: String
    let isSelected: Bool
    let revision: Int
    var maxWidth: CGFloat = 130
    var annotationCount = 0

    @State private var image: PlatformImage?

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Rectangle()
                        .fill(Color.white)
                        .aspectRatio(0.77, contentMode: .fit)
                }
            }
            .frame(maxWidth: maxWidth, maxHeight: maxWidth * 1.4)
            .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            .padding(4)
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.accentColor, lineWidth: 2.5)
                    .opacity(isSelected ? 1 : 0)
            }

            HStack(spacing: 4) {
                Text(label)
                if annotationCount > 0 {
                    Image(systemName: "highlighter")
                        .font(.system(size: 10))
                }
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
        }
        .task(id: revision) {
            let size = CGSize(width: maxWidth * 2, height: maxWidth * 2.8)
            image = page?.thumbnail(of: size, for: .cropBox)
        }
    }
}
