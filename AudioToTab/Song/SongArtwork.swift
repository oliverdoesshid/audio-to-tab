import Foundation
import ImageIO
import SwiftUI
import UIKit

/// Limits shared by the image pipeline and the library. The UI downscales to a
/// reasonable cover size; the library still checks the byte count it receives.
enum SongArtworkLimits {
    static let maxBytes = 8 * 1024 * 1024
    static let maxSourceBytes = 25 * 1024 * 1024
    static let maxPixelDimension: CGFloat = 1_400
}

/// Prepares a picked or downloaded image for the tab library. The original may
/// be a 12-megapixel HEIC or a PNG with transparency; the app stores one
/// reasonably sized JPEG so a cover cannot blow the library's storage cap.
enum SongArtwork {
    enum ArtworkError: LocalizedError {
        case sourceTooLarge
        case unreadable
        case encodingFailed
        case resultTooLarge

        var errorDescription: String? {
            switch self {
            case .sourceTooLarge:
                return "That image is larger than 25 MB. Choose a smaller photo."
            case .unreadable:
                return "That image couldn't be read. Try another photo."
            case .encodingFailed:
                return "That image couldn't be prepared for saving. Try another photo."
            case .resultTooLarge:
                return "That image is still too large after resizing. Choose a simpler photo."
            }
        }
    }

    static func prepare(_ data: Data) throws -> Data {
        guard data.count <= SongArtworkLimits.maxSourceBytes else {
            throw ArtworkError.sourceTooLarge
        }
        guard let image = UIImage(data: data) else {
            throw ArtworkError.unreadable
        }

        let pixelWidth = image.cgImage?.width ?? Int(image.size.width)
        let pixelHeight = image.cgImage?.height ?? Int(image.size.height)
        guard pixelWidth > 0, pixelHeight > 0 else { throw ArtworkError.unreadable }

        let longestSide = max(pixelWidth, pixelHeight)
        let scale = min(1, SongArtworkLimits.maxPixelDimension / CGFloat(longestSide))
        let targetWidth = max(1, Int((CGFloat(pixelWidth) * scale).rounded()))
        let targetHeight = max(1, Int((CGFloat(pixelHeight) * scale).rounded()))
        let targetSize = CGSize(width: targetWidth, height: targetHeight)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        guard let jpeg = resized.jpegData(compressionQuality: 0.82) else {
            throw ArtworkError.encodingFailed
        }
        guard jpeg.count <= SongArtworkLimits.maxBytes else {
            throw ArtworkError.resultTooLarge
        }
        return jpeg
    }
}

/// A cover held in memory, used by the result screen and the editor preview.
struct SongArtworkView: View {
    let data: Data?
    var cornerRadius: CGFloat = 10

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.06))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(image == nil ? "No cover art" : "Cover art")
        .task(id: data) {
            image = data.flatMap(UIImage.init(data:))
        }
    }
}

/// Decodes a stored cover straight to thumbnail size. A Recent row is 36 points
/// wide, so reading a 1400-pixel JPEG into it would decode thirty full covers
/// on the main thread for no visible gain.
enum SavedArtworkThumbnailLoader {
    static func image(at url: URL, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}

/// A cover read from a saved tab's folder. Kept separate from `SongArtworkView`
/// so the Recent list does not keep every full image in memory.
struct SavedArtworkThumbnail: View {
    let url: URL?
    var cornerRadius: CGFloat = 8

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "guitars")
                    .font(.subheadline)
                    .foregroundStyle(.tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.accentColor.opacity(0.1))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(image == nil ? "No cover art" : "Cover art")
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            image = await Task.detached(priority: .utility) {
                SavedArtworkThumbnailLoader.image(at: url, maxPixelSize: 144)
            }.value
        }
    }
}
