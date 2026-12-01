import Foundation
import CoreGraphics
import Accelerate

public enum MosaicColorMetric: Int, Codable, CaseIterable, Sendable {
    case riemersma = 0
    case rgb = 1
    case monochrome = 2
    
    public static let RGB = MosaicColorMetric.rgb
    public static let Monochrome = MosaicColorMetric.monochrome
    public static let Riemersma = MosaicColorMetric.riemersma
}

public typealias ColorMetric = MosaicColorMetric

public struct MosaicEdgeDescriptor: Sendable, Equatable {
    public var bins: (Float, Float, Float, Float, Float, Float, Float, Float)
    public var energy: Float
    public var hasEdges: Bool
    
    public init(
        bins: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0),
        energy: Float = 0,
        hasEdges: Bool = false
    ) {
        self.bins = bins
        self.energy = energy
        self.hasEdges = hasEdges
    }
    
    public static func == (lhs: MosaicEdgeDescriptor, rhs: MosaicEdgeDescriptor) -> Bool {
        return lhs.energy == rhs.energy &&
            lhs.hasEdges == rhs.hasEdges &&
            lhs.bins.0 == rhs.bins.0 &&
            lhs.bins.1 == rhs.bins.1 &&
            lhs.bins.2 == rhs.bins.2 &&
            lhs.bins.3 == rhs.bins.3 &&
            lhs.bins.4 == rhs.bins.4 &&
            lhs.bins.5 == rhs.bins.5 &&
            lhs.bins.6 == rhs.bins.6 &&
            lhs.bins.7 == rhs.bins.7
    }
}

public typealias EdgeDescriptor = MosaicEdgeDescriptor

public func MacOSaiXComputeEdgeDescriptor(
    _ rgba: UnsafePointer<UInt8>,
    _ width: Int,
    _ height: Int
) -> MosaicEdgeDescriptor {
    return MacOSaiXComputeEdgeDescriptor(rgba: rgba, width: width, height: height)
}

public func MacOSaiXComputeEdgeDescriptor(
    rgba: UnsafePointer<UInt8>,
    width: Int,
    height: Int
) -> MosaicEdgeDescriptor {
    guard width >= 3 && height >= 3 else {
        return MosaicEdgeDescriptor()
    }
    
    let totalPixels = width * height
    var luma = [Float](repeating: 0, count: totalPixels)
    
    for i in 0..<totalPixels {
        let idx = i * 4
        let r = Float(rgba[idx])
        let g = Float(rgba[idx + 1])
        let b = Float(rgba[idx + 2])
        luma[i] = 0.299 * r + 0.587 * g + 0.114 * b
    }
    
    var rawBins = [Float](repeating: 0, count: 8)
    var totalEnergy: Float = 0
    var edgeCount: Int = 0
    
    let pi: Float = .pi
    let binWidth = pi / 8.0
    
    for y in 1..<(height - 1) {
        let rowPrev = (y - 1) * width
        let rowCurr = y * width
        let rowNext = (y + 1) * width
        
        for x in 1..<(width - 1) {
            let gx = (luma[rowPrev + x + 1] - luma[rowPrev + x - 1]) +
                     2.0 * (luma[rowCurr + x + 1] - luma[rowCurr + x - 1]) +
                     (luma[rowNext + x + 1] - luma[rowNext + x - 1])
            
            let gy = (luma[rowNext + x - 1] - luma[rowPrev + x - 1]) +
                     2.0 * (luma[rowNext + x] - luma[rowPrev + x]) +
                     (luma[rowNext + x + 1] - luma[rowPrev + x + 1])
            
            let mag = sqrt(gx * gx + gy * gy)
            totalEnergy += mag
            edgeCount += 1
            
            var angle = atan2(gy, gx)
            if angle < 0 { angle += pi }
            if angle >= pi { angle -= pi }
            
            var binIdx = (angle / binWidth) - 0.5
            if binIdx < 0 { binIdx += 8.0 }
            let b0 = Int(binIdx) % 8
            let b1 = (b0 + 1) % 8
            let frac = binIdx - floor(binIdx)
            
            rawBins[b0] += mag * (1.0 - frac)
            rawBins[b1] += mag * frac
        }
    }
    
    let energy = (edgeCount > 0) ? (totalEnergy / Float(edgeCount)) : 0.0
    let hasEdges = (energy >= 8.0)
    
    var normSq: Float = 0
    for val in rawBins {
        normSq += val * val
    }
    let norm = sqrt(normSq)
    
    var finalBins: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0)
    if norm > 0.0001 {
        finalBins = (
            rawBins[0] / norm,
            rawBins[1] / norm,
            rawBins[2] / norm,
            rawBins[3] / norm,
            rawBins[4] / norm,
            rawBins[5] / norm,
            rawBins[6] / norm,
            rawBins[7] / norm
        )
    }
    
    return MosaicEdgeDescriptor(bins: finalBins, energy: energy, hasEdges: hasEdges)
}

public func MosaicCompareEdgeDescriptors(
    _ a: MosaicEdgeDescriptor,
    _ b: MosaicEdgeDescriptor
) -> Float {
    if !a.hasEdges {
        return 0.0
    }
    if !b.hasEdges {
        return 1.0
    }
    
    // ARM NEON vectorized dot product (128-bit SIMD8<Float>)
    let aVec = SIMD8<Float>(a.bins.0, a.bins.1, a.bins.2, a.bins.3, a.bins.4, a.bins.5, a.bins.6, a.bins.7)
    let bVec = SIMD8<Float>(b.bins.0, b.bins.1, b.bins.2, b.bins.3, b.bins.4, b.bins.5, b.bins.6, b.bins.7)
    var dot = (aVec * bVec).sum()
    
    if dot > 1.0 { dot = 1.0 }
    if dot < 0.0 { dot = 0.0 }
    
    return 1.0 - dot
}
