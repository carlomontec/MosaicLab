import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public struct SourceImageCandidate: Sendable {
    public let identifier: String
    public let url: URL
    public let thumbnailPixels: Data // 16x16 RGBA (1024 bytes)
    public let edgeDescriptor: MosaicEdgeDescriptor
    public let meanR: Float
    public let meanG: Float
    public let meanB: Float
    
    public init(identifier: String, url: URL, thumbnailPixels: Data, edgeDescriptor: MosaicEdgeDescriptor? = nil) {
        self.identifier = identifier
        self.url = url
        self.thumbnailPixels = thumbnailPixels
        
        var sumR: Float = 0
        var sumG: Float = 0
        var sumB: Float = 0
        let count = 256
        
        thumbnailPixels.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                for i in 0..<count {
                    let off = i * 4
                    sumR += Float(base[off])
                    sumG += Float(base[off + 1])
                    sumB += Float(base[off + 2])
                }
            }
        }
        let invCount = 1.0 / Float(count)
        self.meanR = sumR * invCount
        self.meanG = sumG * invCount
        self.meanB = sumB * invCount
        
        if let ed = edgeDescriptor {
            self.edgeDescriptor = ed
        } else {
            self.edgeDescriptor = thumbnailPixels.withUnsafeBytes { ptr -> MosaicEdgeDescriptor in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return MosaicEdgeDescriptor()
                }
                return MacOSaiXComputeEdgeDescriptor(base, 16, 16)
            }
        }
    }
}

public final class ImageLoader: @unchecked Sendable {
    private let supportedExtensions: Set<String> = [
        "heic", "heif", "hif", "avif", "jpg", "jpeg", "png", "tiff", "tif", "webp", "bmp", "gif"
    ]
    
    public init() {}
    
    /// Finds all image URLs in the given directory recursively.
    public func findImages(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        
        var urls: [URL] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if supportedExtensions.contains(ext) {
                urls.append(fileURL)
            }
        }
        return urls
    }
    
    /// Loads the matcher's 16x16 RGBA thumbnail for an image file (including HEIC).
    ///
    /// The photo is center-cropped to `tileAspect` (tile width / height) before resampling, which is
    /// exactly the part of the photo the renderer shows when it aspect-fills the tile. Matching the
    /// whole, squashed photo instead would score content that is never displayed.
    public func loadThumbnail(from url: URL, targetSize: Int = 16, tileAspect: CGFloat = 1.0) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }
        
        // Decode a little larger than the output so the crop still has real pixels to resample.
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(targetSize * 4, 64),
            kCGImageSourceCreateThumbnailWithTransform: true, // Auto-rotate for HEIC / EXIF orientation!
            kCGImageSourceShouldCacheImmediately: true
        ]
        
        guard let thumbImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        
        return Self.candidatePixels(from: thumbImage, tileAspect: tileAspect, size: targetSize)
    }
    
    /// Center-crops `image` to `tileAspect` and resamples it to `size`x`size` RGBA bytes in sRGB.
    /// Shared by every photo source so all candidates are prepared identically.
    public static func candidatePixels(from image: CGImage, tileAspect: CGFloat, size: Int = 16) -> Data? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        guard w > 0, h > 0, size > 0 else { return nil }
        let aspect = tileAspect > 0 && tileAspect.isFinite ? tileAspect : 1.0
        
        var crop = CGRect(x: 0, y: 0, width: w, height: h)
        if w / h > aspect {
            crop.size.width = (h * aspect).rounded()
            crop.origin.x = ((w - crop.width) / 2).rounded(.down)
        } else {
            crop.size.height = (w / aspect).rounded()
            crop.origin.y = ((h - crop.height) / 2).rounded(.down)
        }
        let cropped = image.cropping(to: crop.integral) ?? image
        
        let bytesPerRow = size * 4
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        
        let success = buffer.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress,
                  let context = CGContext(
                    data: baseAddress, width: size, height: size, bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        return success ? Data(buffer) : nil
    }
}
