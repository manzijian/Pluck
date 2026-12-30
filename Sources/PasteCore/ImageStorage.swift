import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

public struct SavedImageResult: Sendable {
    public let originalPath: String
    public let thumbnailPath: String
    public let width: Int
    public let height: Int
    public let byteSize: Int64
    public let contentHash: String
}

public enum ImageStorage {
    /// Saves original image bytes and generates a compact downsampled thumbnail directly via ImageIO
    /// without decoding the full-resolution bitmap into an NSImage in memory.
    public static func persistImageData(_ data: Data, paths: StoragePaths, maxThumbnailPixel: Int = 400) throws -> SavedImageResult {
        try paths.ensureDirectories()
        let hash = ClipboardClassifier.sha256Hex(data)
        let idToken = String(hash.prefix(16)) + "-" + UUID().uuidString.prefix(8)

        let originalURL = paths.blobsDirectory.appendingPathComponent("\(idToken).png")
        let thumbURL = paths.thumbnailsDirectory.appendingPathComponent("\(idToken)-thumb.jpg")

        var width = 0
        var height = 0
        var finalOriginalData = data

        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            }

            // If incoming clipboard data is TIFF, transcode to PNG on disk to save space
            if let uti = CGImageSourceGetType(source) as String?, uti == UTType.tiff.identifier {
                if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    let mutableData = NSMutableData()
                    if let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, cgImage, nil)
                        if CGImageDestinationFinalize(dest) {
                            finalOriginalData = mutableData as Data
                        }
                    }
                }
            }

            // Generate lightweight thumbnail via CGImageSource (subsampled decode)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: maxThumbnailPixel
            ]
            if let thumbCG = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
               let dest = CGImageDestinationCreateWithURL(thumbURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                let jpegProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
                CGImageDestinationAddImage(dest, thumbCG, jpegProps as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
        }

        try finalOriginalData.write(to: originalURL, options: .atomic)

        return SavedImageResult(
            originalPath: originalURL.path,
            thumbnailPath: FileManager.default.fileExists(atPath: thumbURL.path) ? thumbURL.path : originalURL.path,
            width: width,
            height: height,
            byteSize: Int64(finalOriginalData.count),
            contentHash: hash
        )
    }
}

public final class ThumbnailCache: @unchecked Sendable {
    public static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 20 * 1024 * 1024 // 20 MB hard cap
    }

    public func image(forPath path: String) -> NSImage? {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        let cost = estimatedCost(image)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    @MainActor
    public func loadImageAsync(forPath path: String) async -> NSImage? {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let cgImage: CGImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeCGImage(atPath: path)
        }.value
        guard let cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let cost = estimatedCost(image)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    public static func decodeCGImage(atPath path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary)
    }

    public func trimAll() {
        cache.removeAllObjects()
    }

    private func estimatedCost(_ image: NSImage) -> Int {
        let size = image.size
        return max(1024, Int(size.width * size.height * 4))
    }
}
