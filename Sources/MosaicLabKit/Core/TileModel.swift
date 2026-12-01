import Foundation
import CoreGraphics
import os

public final class MosaicTile: @unchecked Sendable {
    public let geometry: MosaicTileGeometry
    public private(set) var targetPixels: Data?
    public private(set) var maskPixels: Data?
    public private(set) var targetBuffer: [UInt8] = []
    public private(set) var maskBuffer: [UInt8] = []
    public private(set) var totalPixelWeight: Float = 256.0
    public private(set) var meanR: Float = 0.0
    public private(set) var meanG: Float = 0.0
    public private(set) var meanB: Float = 0.0
    public private(set) var edgeDescriptor: MosaicEdgeDescriptor
    
    /// The tile's current match. Written by the matching thread while the canvas renders on another
    /// thread, so it is guarded by a lock; use `assignment` to read all three fields consistently.
    public struct Assignment: Sendable {
        public var score: Float = 1.0
        public var identifier: String?
        public var url: URL?
    }
    private let assignmentLock = OSAllocatedUnfairLock(initialState: Assignment())

    public var assignment: Assignment {
        get { assignmentLock.withLock { $0 } }
        set { assignmentLock.withLock { $0 = newValue } }
    }
    public var bestScore: Float {
        get { assignmentLock.withLock { $0.score } }
        set { assignmentLock.withLock { $0.score = newValue } }
    }
    public var bestImageIdentifier: String? {
        get { assignmentLock.withLock { $0.identifier } }
        set { assignmentLock.withLock { $0.identifier = newValue } }
    }
    public var bestImageURL: URL? {
        get { assignmentLock.withLock { $0.url } }
        set { assignmentLock.withLock { $0.url = newValue } }
    }

    /// Lazily computed OKLab statistics of the target snippet (see `targetColorStatistics`).
    let colorStatsLock = OSAllocatedUnfairLock<ColorStatistics?>(initialState: nil)

    public init(geometry: MosaicTileGeometry) {
        self.geometry = geometry
        self.edgeDescriptor = MosaicEdgeDescriptor()
    }
    
    public func extractTargetThumbnail(from targetImage: CGImage, mosaicSize: CGSize) {
        let size = 16
        let bytesPerRow = size * 4
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        
        // Same color space as candidate thumbnails, so target and photos are compared like for like.
        let rgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        
        let imgWidth = targetImage.width
        let imgHeight = targetImage.height
        guard imgWidth > 0 && imgHeight > 0 && mosaicSize.width > 0 && mosaicSize.height > 0 else {
            return
        }
        
        let success = buffer.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress else { return false }
            guard let context = CGContext(
                data: baseAddress,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: rgbColorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            
            context.interpolationQuality = .high
            
            let bounds = geometry.bounds
            let scaleX = Double(imgWidth) / Double(mosaicSize.width)
            let scaleY = Double(imgHeight) / Double(mosaicSize.height)
            
            var rawX = Double(bounds.origin.x) * scaleX
            var rawY = Double(bounds.origin.y) * scaleY
            var rawW = Double(bounds.size.width) * scaleX
            var rawH = Double(bounds.size.height) * scaleY
            
            if rawX < 0.0 { rawW += rawX; rawX = 0.0 }
            if rawY < 0.0 { rawH += rawY; rawY = 0.0 }
            if rawX + rawW > Double(imgWidth) { rawW = Double(imgWidth) - rawX }
            if rawY + rawH > Double(imgHeight) { rawH = Double(imgHeight) - rawY }
            
            if rawW > 0.5 && rawH > 0.5 {
                var intX = Int(floor(rawX))
                var intY = Int(floor(rawY))
                var intW = Int(ceil(rawW))
                var intH = Int(ceil(rawH))
                
                if intX >= imgWidth { intX = imgWidth - 1 }
                if intY >= imgHeight { intY = imgHeight - 1 }
                if intX + intW > imgWidth { intW = imgWidth - intX }
                if intY + intH > imgHeight { intH = imgHeight - intY }
                
                if intW > 0 && intH > 0 {
                    let cropRect = CGRect(x: intX, y: intY, width: intW, height: intH)
                    if let subImage = targetImage.cropping(to: cropRect) {
                        context.draw(subImage, in: CGRect(x: 0, y: 0, width: size, height: size))
                    } else {
                        context.draw(targetImage, in: CGRect(x: 0, y: 0, width: size, height: size))
                    }
                } else {
                    context.draw(targetImage, in: CGRect(x: 0, y: 0, width: size, height: size))
                }
            } else {
                context.draw(targetImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            }
            return true
        }
        guard success else { return }
        
        self.targetBuffer = buffer
        self.targetPixels = Data(buffer)
        
        var sumR: Float = 0.0
        var sumG: Float = 0.0
        var sumB: Float = 0.0
        let total = size * size
        for i in 0..<total {
            let offset = i * 4
            sumR += Float(buffer[offset])
            sumG += Float(buffer[offset + 1])
            sumB += Float(buffer[offset + 2])
        }
        let invTotal = 1.0 / Float(total)
        self.meanR = sumR * invTotal
        self.meanG = sumG * invTotal
        self.meanB = sumB * invTotal
        
        buffer.withUnsafeBufferPointer { ptr in
            if let baseAddress = ptr.baseAddress {
                self.edgeDescriptor = MacOSaiXComputeEdgeDescriptor(rgba: baseAddress, width: size, height: size)
            }
        }
    }
    
    public func rasterizeMask(resolution: Int32 = 16) {
        rasterizeMask(withResolution: resolution)
    }
    
    public func rasterizeMask(withResolution resolution: Int32 = 16) {
        let size = Int(resolution > 0 ? resolution : 16)
        let bytesPerRow = size
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        
        let graySpace = CGColorSpaceCreateDeviceGray()
        let success = buffer.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress else { return false }
            guard let context = CGContext(
                data: baseAddress,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            
            context.setFillColor(gray: 0.0, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            
            context.setFillColor(gray: 1.0, alpha: 1.0)
            let bounds = geometry.bounds
            if bounds.size.width > 0.001 && bounds.size.height > 0.001 {
                context.scaleBy(x: CGFloat(size) / bounds.size.width, y: CGFloat(size) / bounds.size.height)
                context.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
                context.addPath(geometry.outline)
                context.fillPath()
            }
            return true
        }
        guard success else { return }
        
        self.maskBuffer = buffer
        self.maskPixels = Data(buffer)
        
        var totalW: Float = 0.0
        let maskMultiplier: Float = 1.0 / 255.0
        for i in 0..<(size * size) {
            let m = buffer[i]
            if m > 0 {
                totalW += Float(m) * maskMultiplier
            }
        }
        self.totalPixelWeight = totalW > 0.0001 ? totalW : 1.0
    }
}

public typealias Tile = MosaicTile
