import Foundation
import CoreGraphics

/// Capture in backing pixels, using the same aspect-fit bounds as the preview.
/// The native source scale and pixel budget bound the work for very large displays.
enum WindowSwitcherThumbnailPolicy {
    /// Some screenshot paths return native pixels despite the requested size.
    /// Enforce the cache budget after capture without ever enlarging a source.
    static func preparedImage(_ image: CGImage, pixelSize: CGSize) -> CGImage {
        guard pixelSize.width.isFinite, pixelSize.height.isFinite,
              pixelSize.width > 0, pixelSize.height > 0 else { return image }
        let scale = min(1, pixelSize.width / CGFloat(image.width), pixelSize.height / CGFloat(image.height))
        guard scale < 1 else { return image }
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    static func pixelSize(source: CGSize, preview: CGSize, displayScale: CGFloat,
                          sourceScale: CGFloat, maximumPixels: CGFloat = 2_000_000) -> CGSize {
        guard source.width.isFinite, source.height.isFinite, source.width > 0, source.height > 0,
              preview.width.isFinite, preview.height.isFinite, preview.width > 0, preview.height > 0 else { return .zero }
        let backing = displayScale.isFinite ? max(1, displayScale) : 1
        let native = sourceScale.isFinite ? max(1, sourceScale) : 1
        let fitted = min(preview.width / source.width, preview.height / source.height)
        let budget = sqrt(max(1, maximumPixels) / (source.width * source.height))
        let scale = min(native, fitted * backing, budget)
        return CGSize(width: max(1, ceil(source.width * scale)), height: max(1, ceil(source.height * scale)))
    }
}
