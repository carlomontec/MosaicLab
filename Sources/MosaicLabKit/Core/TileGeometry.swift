import Foundation
import CoreGraphics

public enum MosaicShapeType: Int, Codable, CaseIterable, Sendable {
    case rectangular = 0
    case quadtree = 1
}

public typealias ShapeType = MosaicShapeType

public enum MosaicQuadtreeAlgorithm: Int, Codable, CaseIterable, Sendable {
    case juliaRange = 0
    case colorRange = 1
    case variance = 2
    case wholeCanvas = 3
    /// Error-driven: repeatedly splits the tile whose split best reduces color error (OKLab), until a
    /// tile budget derived from the detail sensitivity is reached. Flat areas stay coarse, detail gets
    /// tiles where it matters most, and the tile count is predictable.
    case adaptive = 4
}

public typealias QuadtreeAlgorithm = MosaicQuadtreeAlgorithm

public final class MosaicTileGeometry: @unchecked Sendable {
    public let tileIndex: Int
    public let gridX: Int
    public let gridY: Int
    public let bounds: CGRect
    public let outline: CGPath
    
    public init(index: Int, gridX: Int, gridY: Int, bounds: CGRect, outline: CGPath) {
        self.tileIndex = index
        self.gridX = gridX
        self.gridY = gridY
        self.bounds = bounds
        self.outline = outline
    }
}

public typealias TileGeometry = MosaicTileGeometry

// MARK: - Integral Image for Fast Quadtree Variance & Gradients

private final class IntegralImage {
    let width: Int
    let height: Int
    let sum: [Double]
    let sumSq: [Double]
    let sumGrad: [Double]?
    let smoothedGray: [UInt8]?
    let rgbBuffer: [UInt8]?
    
    init?(image: CGImage) {
        let origW = image.width
        let origH = image.height
        guard origW > 0 && origH > 0 else { return nil }
        
        let maxDim = 1024
        var w = origW
        var h = origH
        if w > maxDim || h > maxDim {
            if w > h {
                h = max(16, (h * maxDim) / w)
                w = maxDim
            } else {
                w = max(16, (w * maxDim) / h)
                h = maxDim
            }
        }
        self.width = w
        self.height = h
        
        var grayBuffer = [UInt8](repeating: 0, count: w * h)
        var rgbData = [UInt8](repeating: 0, count: w * h * 4)
        
        let graySpace = CGColorSpaceCreateDeviceGray()
        grayBuffer.withUnsafeMutableBytes { ptr in
            guard let baseAddress = ptr.baseAddress else { return }
            if let grayCtx = CGContext(
                data: baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                grayCtx.interpolationQuality = .low
                grayCtx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        let rgbBitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        rgbData.withUnsafeMutableBytes { ptr in
            guard let baseAddress = ptr.baseAddress else { return }
            if let rgbCtx = CGContext(
                data: baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: rgbSpace,
                bitmapInfo: rgbBitmapInfo
            ) {
                rgbCtx.interpolationQuality = .low
                rgbCtx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        self.rgbBuffer = rgbData
        
        // 3x3 box blur on gray for Julia Range
        var smooth = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                if y == 0 || y == h - 1 || x == 0 || x == w - 1 {
                    smooth[y * w + x] = grayBuffer[y * w + x]
                } else {
                    let s = Int(grayBuffer[(y - 1) * w + (x - 1)]) + Int(grayBuffer[(y - 1) * w + x]) + Int(grayBuffer[(y - 1) * w + (x + 1)]) +
                            Int(grayBuffer[y * w + (x - 1)])       + Int(grayBuffer[y * w + x])       + Int(grayBuffer[y * w + (x + 1)]) +
                            Int(grayBuffer[(y + 1) * w + (x - 1)]) + Int(grayBuffer[(y + 1) * w + x]) + Int(grayBuffer[(y + 1) * w + (x + 1)])
                    smooth[y * w + x] = UInt8(s / 9)
                }
            }
        }
        self.smoothedGray = smooth
        
        // Sobel gradient magnitude
        var gradBuffer = [Double](repeating: 0, count: w * h)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let p00 = Double(grayBuffer[(y - 1) * w + (x - 1)])
                let p01 = Double(grayBuffer[(y - 1) * w + x])
                let p02 = Double(grayBuffer[(y - 1) * w + (x + 1)])
                let p10 = Double(grayBuffer[y * w + (x - 1)])
                let p12 = Double(grayBuffer[y * w + (x + 1)])
                let p20 = Double(grayBuffer[(y + 1) * w + (x - 1)])
                let p21 = Double(grayBuffer[(y + 1) * w + x])
                let p22 = Double(grayBuffer[(y + 1) * w + (x + 1)])
                
                let gx = -p00 + p02 - 2.0 * p10 + 2.0 * p12 - p20 + p22
                let gy = -p00 - 2.0 * p01 - p02 + p20 + 2.0 * p21 + p22
                gradBuffer[y * w + x] = sqrt(gx * gx + gy * gy) / 1442.0
            }
        }
        
        let tableW = w + 1
        let tableH = h + 1
        var tableSum = [Double](repeating: 0, count: tableW * tableH)
        var tableSumSq = [Double](repeating: 0, count: tableW * tableH)
        var tableSumGrad = [Double](repeating: 0, count: tableW * tableH)
        
        for y in 0..<h {
            var rowSum = 0.0
            var rowSumSq = 0.0
            var rowSumGrad = 0.0
            let rowOffset = y * w
            
            for x in 0..<w {
                let val = Double(grayBuffer[rowOffset + x]) / 255.0
                rowSum += val
                rowSumSq += val * val
                rowSumGrad += gradBuffer[rowOffset + x]
                
                let idx = (y + 1) * tableW + (x + 1)
                let aboveIdx = y * tableW + (x + 1)
                
                tableSum[idx] = tableSum[aboveIdx] + rowSum
                tableSumSq[idx] = tableSumSq[aboveIdx] + rowSumSq
                tableSumGrad[idx] = tableSumGrad[aboveIdx] + rowSumGrad
            }
        }
        
        self.sum = tableSum
        self.sumSq = tableSumSq
        self.sumGrad = tableSumGrad
    }
    
    func evaluateVariance(rect: CGRect, mosaicSize: CGSize) -> Double {
        guard width > 0 && height > 0 && mosaicSize.width > 0 && mosaicSize.height > 0 else { return 0 }
        
        let scaleX = Double(width) / Double(mosaicSize.width)
        let scaleY = Double(height) / Double(mosaicSize.height)
        
        let x0 = max(0.0, Double(rect.origin.x) * scaleX)
        let y0 = max(0.0, Double(rect.origin.y) * scaleY)
        let x1 = min(Double(width), Double(rect.origin.x + rect.size.width) * scaleX)
        let y1 = min(Double(height), Double(rect.origin.y + rect.size.height) * scaleY)
        
        let ix0 = Int(floor(x0))
        let iy0 = Int(floor(y0))
        var ix1 = Int(ceil(x1))
        var iy1 = Int(ceil(y1))
        
        if ix1 <= ix0 { ix1 = ix0 + 1 }
        if iy1 <= iy0 { iy1 = iy0 + 1 }
        if ix1 > width { ix1 = width }
        if iy1 > height { iy1 = height }
        
        let tableW = width + 1
        let a = sum[iy0 * tableW + ix0]
        let b = sum[iy0 * tableW + ix1]
        let c = sum[iy1 * tableW + ix0]
        let d = sum[iy1 * tableW + ix1]
        let s = d - b - c + a
        
        let asq = sumSq[iy0 * tableW + ix0]
        let bsq = sumSq[iy0 * tableW + ix1]
        let csq = sumSq[iy1 * tableW + ix0]
        let dsq = sumSq[iy1 * tableW + ix1]
        let sSq = dsq - bsq - csq + asq
        
        let count = Double((ix1 - ix0) * (iy1 - iy0))
        if count <= 1.0 { return 0 }
        
        let mean = s / count
        let variance = (sSq / count) - (mean * mean)
        return variance > 0 ? sqrt(variance) : 0
    }
    
    func evaluateGradient(rect: CGRect, mosaicSize: CGSize) -> Double {
        guard let sGrad = sumGrad, width > 0 && height > 0 && mosaicSize.width > 0 && mosaicSize.height > 0 else { return 0 }
        
        let scaleX = Double(width) / Double(mosaicSize.width)
        let scaleY = Double(height) / Double(mosaicSize.height)
        
        let x0 = max(0.0, Double(rect.origin.x) * scaleX)
        let y0 = max(0.0, Double(rect.origin.y) * scaleY)
        let x1 = min(Double(width), Double(rect.origin.x + rect.size.width) * scaleX)
        let y1 = min(Double(height), Double(rect.origin.y + rect.size.height) * scaleY)
        
        let ix0 = Int(floor(x0))
        let iy0 = Int(floor(y0))
        var ix1 = Int(ceil(x1))
        var iy1 = Int(ceil(y1))
        
        if ix1 <= ix0 { ix1 = ix0 + 1 }
        if iy1 <= iy0 { iy1 = iy0 + 1 }
        if ix1 > width { ix1 = width }
        if iy1 > height { iy1 = height }
        
        let tableW = width + 1
        let a = sGrad[iy0 * tableW + ix0]
        let b = sGrad[iy0 * tableW + ix1]
        let c = sGrad[iy1 * tableW + ix0]
        let d = sGrad[iy1 * tableW + ix1]
        let s = d - b - c + a
        
        let count = Double((ix1 - ix0) * (iy1 - iy0))
        return count > 1.0 ? (s / count) : 0
    }
    
    func evaluateHybrid(rect: CGRect, mosaicSize: CGSize, alpha: Float) -> Double {
        let sigma = evaluateVariance(rect: rect, mosaicSize: mosaicSize)
        let edgeDensity = evaluateGradient(rect: rect, mosaicSize: mosaicSize)
        let normSigma = min(1.0, sigma / 0.30)
        let normEdge = min(1.0, edgeDensity / 0.25)
        return Double(alpha) * normSigma + (1.0 - Double(alpha)) * normEdge
    }
    
    func evaluateJuliaRange(rect: CGRect, mosaicSize: CGSize) -> Double {
        guard let buf = smoothedGray, width > 0 && height > 0 && mosaicSize.width > 0 && mosaicSize.height > 0 else { return 0 }
        
        let scaleX = Double(width) / Double(mosaicSize.width)
        let scaleY = Double(height) / Double(mosaicSize.height)
        
        let ix0 = Int(floor(max(0.0, Double(rect.origin.x) * scaleX)))
        let iy0 = Int(floor(max(0.0, Double(rect.origin.y) * scaleY)))
        var ix1 = Int(ceil(min(Double(width), Double(rect.origin.x + rect.size.width) * scaleX)))
        var iy1 = Int(ceil(min(Double(height), Double(rect.origin.y + rect.size.height) * scaleY)))
        
        if ix1 <= ix0 { ix1 = ix0 + 1 }
        if iy1 <= iy0 { iy1 = iy0 + 1 }
        if ix1 > width { ix1 = width }
        if iy1 > height { iy1 = height }
        
        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0
        
        for y in iy0..<iy1 {
            let rowOffset = y * width
            for x in ix0..<ix1 {
                let v = buf[rowOffset + x]
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
            }
        }
        
        return Double(maxVal - minVal) / 255.0
    }
    
    func evaluateColorRange(rect: CGRect, mosaicSize: CGSize) -> Double {
        guard let buf = rgbBuffer, width > 0 && height > 0 && mosaicSize.width > 0 && mosaicSize.height > 0 else { return 0 }
        
        let scaleX = Double(width) / Double(mosaicSize.width)
        let scaleY = Double(height) / Double(mosaicSize.height)
        
        let ix0 = Int(floor(max(0.0, Double(rect.origin.x) * scaleX)))
        let iy0 = Int(floor(max(0.0, Double(rect.origin.y) * scaleY)))
        var ix1 = Int(ceil(min(Double(width), Double(rect.origin.x + rect.size.width) * scaleX)))
        var iy1 = Int(ceil(min(Double(height), Double(rect.origin.y + rect.size.height) * scaleY)))
        
        if ix1 <= ix0 { ix1 = ix0 + 1 }
        if iy1 <= iy0 { iy1 = iy0 + 1 }
        if ix1 > width { ix1 = width }
        if iy1 > height { iy1 = height }
        
        var minR: UInt8 = 255, maxR: UInt8 = 0
        var minG: UInt8 = 255, maxG: UInt8 = 0
        var minB: UInt8 = 255, maxB: UInt8 = 0
        
        for y in iy0..<iy1 {
            let rowOffset = y * width * 4
            for x in ix0..<ix1 {
                let px = rowOffset + x * 4
                let r = buf[px]
                let g = buf[px + 1]
                let b = buf[px + 2]
                if r < minR { minR = r }; if r > maxR { maxR = r }
                if g < minG { minG = g }; if g > maxG { maxG = g }
                if b < minB { minB = b }; if b > maxB { maxB = b }
            }
        }
        
        let diffR = maxR - minR
        let diffG = maxG - minG
        let diffB = maxB - minB
        let maxDiff = max(diffR, max(diffG, diffB))
        return Double(maxDiff) / 255.0
    }
}

// MARK: - Quadtree Data Structure & 2:1 Balancing

private final class QuadNode {
    var bounds: CGRect
    var depth: Int
    var isLeaf: Bool = true
    var children: [QuadNode]?
    
    init(bounds: CGRect, depth: Int) {
        self.bounds = bounds
        self.depth = depth
    }
    
    func split() {
        guard isLeaf else { return }
        let halfW = bounds.size.width * 0.5
        let halfH = bounds.size.height * 0.5
        let x = bounds.origin.x
        let y = bounds.origin.y
        
        isLeaf = false
        children = [
            QuadNode(bounds: CGRect(x: x, y: y, width: halfW, height: halfH), depth: depth + 1),
            QuadNode(bounds: CGRect(x: x + halfW, y: y, width: halfW, height: halfH), depth: depth + 1),
            QuadNode(bounds: CGRect(x: x, y: y + halfH, width: halfW, height: halfH), depth: depth + 1),
            QuadNode(bounds: CGRect(x: x + halfW, y: y + halfH, width: halfW, height: halfH), depth: depth + 1)
        ]
    }
    
    func collectLeaves(into list: inout [QuadNode]) {
        if isLeaf {
            list.append(self)
        } else if let ch = children {
            for c in ch {
                c.collectLeaves(into: &list)
            }
        }
    }
}

private func buildQuadTree(
    rect: CGRect,
    depth: Int,
    maxDepth: Int,
    threshold: Float,
    minDimension: Float,
    ii: IntegralImage?,
    mosaicSize: CGSize,
    alpha: Float,
    algorithm: MosaicQuadtreeAlgorithm
) -> QuadNode {
    let node = QuadNode(bounds: rect, depth: depth)
    
    var score: Double = 0.0
    if let imageAnalysis = ii {
        switch algorithm {
        case .juliaRange:
            score = imageAnalysis.evaluateJuliaRange(rect: rect, mosaicSize: mosaicSize)
        case .colorRange:
            score = imageAnalysis.evaluateColorRange(rect: rect, mosaicSize: mosaicSize)
        case .variance, .wholeCanvas, .adaptive:
            score = imageAnalysis.evaluateHybrid(rect: rect, mosaicSize: mosaicSize, alpha: alpha)
        }
    }
    
    let canSubdivide = (depth < maxDepth) &&
                       (Float(rect.size.width) >= (minDimension * 2.0)) &&
                       (Float(rect.size.height) >= (minDimension * 2.0)) &&
                       (score >= Double(threshold))
    
    if canSubdivide {
        node.split()
        if let ch = node.children {
            node.children = ch.map { c in
                buildQuadTree(
                    rect: c.bounds,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    threshold: threshold,
                    minDimension: minDimension,
                    ii: ii,
                    mosaicSize: mosaicSize,
                    alpha: alpha,
                    algorithm: algorithm
                )
            }
        }
    }
    
    return node
}

// MARK: - Quadtree Forest (point lookup, balancing, error-driven building)

/// The quadtree roots laid out as a regular grid (one root for whole-canvas mode). Roots are aligned
/// and equally sized, so any leaf is found by descending from the root under a point, and a neighbor
/// that is larger than a leaf always covers that leaf's whole side.
private final class QuadForest {
    let roots: [QuadNode]
    let cols: Int
    let rows: Int
    let rootW: CGFloat
    let rootH: CGFloat
    let canvas: CGRect
    
    init(canvas: CGSize, cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        self.rootW = canvas.width / CGFloat(cols)
        self.rootH = canvas.height / CGFloat(rows)
        self.canvas = CGRect(origin: .zero, size: canvas)
        var roots: [QuadNode] = []
        roots.reserveCapacity(cols * rows)
        for y in 0..<rows {
            for x in 0..<cols {
                roots.append(QuadNode(bounds: CGRect(x: CGFloat(x) * rootW, y: CGFloat(y) * rootH, width: rootW, height: rootH), depth: 0))
            }
        }
        self.roots = roots
    }
    
    init(existingRoots: [QuadNode], canvas: CGSize, cols: Int, rows: Int) {
        self.roots = existingRoots
        self.cols = cols
        self.rows = rows
        self.rootW = canvas.width / CGFloat(cols)
        self.rootH = canvas.height / CGFloat(rows)
        self.canvas = CGRect(origin: .zero, size: canvas)
    }
    
    func leaves() -> [QuadNode] {
        var list: [QuadNode] = []
        for r in roots { r.collectLeaves(into: &list) }
        return list
    }
    
    /// The leaf containing `p`, or nil outside the canvas.
    func leaf(at p: CGPoint) -> QuadNode? {
        guard canvas.contains(p) else { return nil }
        let cx = min(cols - 1, max(0, Int(p.x / rootW)))
        let cy = min(rows - 1, max(0, Int(p.y / rootH)))
        var node = roots[cy * cols + cx]
        while !node.isLeaf, let ch = node.children {
            let right = p.x >= node.bounds.midX
            let bottom = p.y >= node.bounds.midY
            node = ch[(bottom ? 2 : 0) + (right ? 1 : 0)]
        }
        return node
    }
    
    /// Leaves just outside the middle of each side of `node` (at most 4).
    func sideNeighbors(of node: QuadNode) -> [QuadNode] {
        let b = node.bounds
        let e: CGFloat = 0.25
        let probes = [
            CGPoint(x: b.minX - e, y: b.midY), CGPoint(x: b.maxX + e, y: b.midY),
            CGPoint(x: b.midX, y: b.minY - e), CGPoint(x: b.midX, y: b.maxY + e),
        ]
        return probes.compactMap { leaf(at: $0) }
    }
    
    /// Splits `node`, first splitting any neighbor that would otherwise end up more than one level
    /// coarser than the new children (2:1 balance). Returns the number of tiles added.
    /// Every node split (the target and any forced neighbors) is appended to `splitNodes`.
    @discardableResult
    func balancedSplit(_ node: QuadNode, splitNodes: inout [QuadNode]) -> Int {
        guard node.isLeaf else { return 0 }
        var added = 0
        for n in sideNeighbors(of: node) where n.depth < node.depth {
            added += balancedSplit(n, splitNodes: &splitNodes)
        }
        // A neighbor split may have recursed back into this node.
        guard node.isLeaf else { return added }
        node.split()
        splitNodes.append(node)
        return added + 3
    }
    
    /// Splits leaves until no two side-adjacent leaves differ by more than one level.
    func balance() {
        var queue = leaves()
        while let node = queue.popLast() {
            guard node.isLeaf else { continue }
            for n in sideNeighbors(of: node) where n.isLeaf && n.depth < node.depth - 1 {
                n.split()
                queue.append(contentsOf: n.children ?? [])
                // Splitting the neighbor can expose new imbalances for this node too.
                queue.append(node)
            }
        }
    }
}

/// Prefix sums of OKLab channels (perceptually uniform), downsampled, for O(1) region means.
private final class OKLabIntegral {
    let width: Int
    let height: Int
    private let sumL: [Double]
    private let sumA: [Double]
    private let sumB: [Double]
    
    init?(image: CGImage, maxDimension: Int = 768) {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(1.0, Double(maxDimension) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        width = w
        height = h
        
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        
        // sRGB byte -> linear lookup table.
        let toLinear: [Double] = (0..<256).map { v in
            let c = Double(v) / 255.0
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        
        let tw = w + 1
        var sL = [Double](repeating: 0, count: tw * (h + 1))
        var sA = sL
        var sB = sL
        for y in 0..<h {
            var rowL = 0.0, rowA = 0.0, rowB = 0.0
            for x in 0..<w {
                let i = (y * w + x) * 4
                let r = toLinear[Int(rgba[i])], g = toLinear[Int(rgba[i + 1])], b = toLinear[Int(rgba[i + 2])]
                // Linear sRGB -> OKLab (Björn Ottosson).
                let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
                let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
                let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
                rowL += 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
                rowA += 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
                rowB += 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
                let idx = (y + 1) * tw + (x + 1)
                sL[idx] = sL[idx - tw] + rowL
                sA[idx] = sA[idx - tw] + rowA
                sB[idx] = sB[idx - tw] + rowB
            }
        }
        sumL = sL
        sumA = sA
        sumB = sB
    }
    
    /// Mean OKLab color and pixel count of `rect` (in mosaic coordinates).
    func mean(of rect: CGRect, mosaicSize: CGSize) -> (l: Double, a: Double, b: Double, n: Double) {
        let sx = Double(width) / Double(mosaicSize.width)
        let sy = Double(height) / Double(mosaicSize.height)
        var x0 = Int((Double(rect.minX) * sx).rounded()), x1 = Int((Double(rect.maxX) * sx).rounded())
        var y0 = Int((Double(rect.minY) * sy).rounded()), y1 = Int((Double(rect.maxY) * sy).rounded())
        x0 = min(max(x0, 0), width - 1); y0 = min(max(y0, 0), height - 1)
        x1 = min(max(x1, x0 + 1), width); y1 = min(max(y1, y0 + 1), height)
        let tw = width + 1
        func box(_ t: [Double]) -> Double {
            t[y1 * tw + x1] - t[y0 * tw + x1] - t[y1 * tw + x0] + t[y0 * tw + x0]
        }
        let n = Double((x1 - x0) * (y1 - y0))
        return (box(sumL) / n, box(sumA) / n, box(sumB) / n, n)
    }
    
    /// Error removed by splitting `rect` into quadrants, when each tile is approximated by its mean
    /// color: the between-quadrant sum of squares, sum(n_i * |mean_i - mean|^2), in mosaic pixels.
    func splitGain(of rect: CGRect, mosaicSize: CGSize) -> Double {
        let hw = rect.width / 2, hh = rect.height / 2
        let quads = [
            CGRect(x: rect.minX, y: rect.minY, width: hw, height: hh),
            CGRect(x: rect.minX + hw, y: rect.minY, width: hw, height: hh),
            CGRect(x: rect.minX, y: rect.minY + hh, width: hw, height: hh),
            CGRect(x: rect.minX + hw, y: rect.minY + hh, width: hw, height: hh),
        ]
        let parent = mean(of: rect, mosaicSize: mosaicSize)
        var gain = 0.0
        for q in quads {
            let m = mean(of: q, mosaicSize: mosaicSize)
            let dl = m.l - parent.l, da = m.a - parent.a, db = m.b - parent.b
            gain += m.n * (dl * dl + da * da + db * db)
        }
        // Integral pixels -> mosaic pixels, so gains are comparable whatever the downsampling.
        let pixelScale = Double(mosaicSize.width * mosaicSize.height) / Double(width * height)
        return gain * pixelScale
    }
}

/// Minimal binary max-heap.
private struct MaxHeap<Element> {
    private var items: [(priority: Double, element: Element)] = []
    var isEmpty: Bool { items.isEmpty }
    
    mutating func push(_ element: Element, priority: Double) {
        items.append((priority, element))
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard items[parent].priority < items[i].priority else { break }
            items.swapAt(parent, i)
            i = parent
        }
    }
    
    mutating func pop() -> (priority: Double, element: Element)? {
        guard !items.isEmpty else { return nil }
        items.swapAt(0, items.count - 1)
        let top = items.removeLast()
        var i = 0
        while true {
            let l = 2 * i + 1, r = l + 1
            var largest = i
            if l < items.count && items[l].priority > items[largest].priority { largest = l }
            if r < items.count && items[r].priority > items[largest].priority { largest = r }
            if largest == i { break }
            items.swapAt(i, largest)
            i = largest
        }
        return top
    }
}

extension MosaicShapes {
    /// Tile budget for the adaptive quadtree. `sensitivity` 0...1 interpolates geometrically from the
    /// base grid (no subdivision) toward `base * 4^maxDepth`, reaching 4^(0.6 * maxDepth) times the
    /// base grid at full sensitivity (about 12x at depth 3).
    public static func adaptiveTileBudget(baseTiles: Int, maxDepth: Int, sensitivity: Double) -> Int {
        let s = max(0.0, min(1.0, sensitivity))
        let factor = pow(4.0, 0.6 * Double(max(0, maxDepth)) * s)
        return max(baseTiles, Int((Double(baseTiles) * factor).rounded()))
    }
    
    /// The sidebar's "detail sensitivity" (0...1) for a quadtree detail threshold.
    public static func sensitivity(forThreshold threshold: Float) -> Double {
        max(0.0, min(1.0, (0.85 - Double(threshold)) / 0.80))
    }
}

/// Greedily splits the leaf with the largest error reduction until the budget is reached. Splits
/// that are too deep, too small or remove (almost) no error are never taken, so flat images stay at
/// the base grid however large the budget.
private func buildAdaptiveForest(
    _ forest: QuadForest,
    image: OKLabIntegral,
    mosaicSize: CGSize,
    budget: Int,
    maxDepth: Int,
    minDimension: Float,
    balanced: Bool
) {
    // Ignore gains below ~1% of an OKLab unit squared per pixel of a base tile.
    let minGain = 1e-4 * Double(forest.rootW * forest.rootH)
    func canSplit(_ n: QuadNode) -> Bool {
        n.isLeaf && n.depth < maxDepth
            && Float(n.bounds.width) >= minDimension * 2
            && Float(n.bounds.height) >= minDimension * 2
    }
    
    var heap = MaxHeap<QuadNode>()
    func consider(_ n: QuadNode) {
        guard canSplit(n) else { return }
        let gain = image.splitGain(of: n.bounds, mosaicSize: mosaicSize)
        if gain > minGain { heap.push(n, priority: gain) }
    }
    forest.roots.forEach(consider)
    
    var count = forest.roots.count
    while count + 3 <= budget, let top = heap.pop() {
        let node = top.element
        guard canSplit(node) else { continue }
        if balanced {
            // Forced neighbor splits create leaves too; score all of them as future candidates.
            var splitNodes: [QuadNode] = []
            count += forest.balancedSplit(node, splitNodes: &splitNodes)
            for split in splitNodes {
                for child in split.children ?? [] { consider(child) }
            }
        } else {
            node.split()
            count += 3
            for child in node.children ?? [] { consider(child) }
        }
    }
    
    if balanced {
        // Forced neighbor splits were not scored; a final pass guarantees the 2:1 invariant.
        forest.balance()
    }
}

// MARK: - Shapes Generator

public final class MosaicShapes: @unchecked Sendable {
    
    public static func generateShapes(
        for type: MosaicShapeType,
        mosaicSize: CGSize,
        across: Int,
        down: Int
    ) -> [MosaicTileGeometry] {
        return generateShapes(
            for: type,
            targetImage: nil,
            mosaicSize: mosaicSize,
            across: across,
            down: down,
            maxDepth: 3,
            detailThreshold: 0.15,
            balanced: true,
            detailAlpha: 0.5,
            algorithm: .juliaRange,
            minTileDim: 16.0
        )
    }
    
    public static func generateShapes(
        for type: MosaicShapeType,
        targetImage: CGImage?,
        mosaicSize: CGSize,
        across: Int,
        down: Int,
        maxDepth: Int = 3,
        detailThreshold: Float = 0.15,
        balanced: Bool = true,
        detailAlpha: Float = 0.5,
        algorithm: MosaicQuadtreeAlgorithm = .juliaRange,
        minTileDim: Float = 16.0
    ) -> [MosaicTileGeometry] {
        let xCount = across > 0 ? across : 30
        let yCount = down > 0 ? down : 20
        var results = [MosaicTileGeometry]()
        results.reserveCapacity(xCount * yCount)
        
        switch type {
        case .rectangular:
            let xSize = mosaicSize.width / CGFloat(xCount)
            let ySize = mosaicSize.height / CGFloat(yCount)
            var index = 0
            
            for y in 0..<yCount {
                for x in 0..<xCount {
                    let tileRect = CGRect(x: CGFloat(x) * xSize, y: CGFloat(y) * ySize, width: xSize, height: ySize)
                    let rectPath = CGPath(rect: tileRect, transform: nil)
                    let geom = MosaicTileGeometry(index: index, gridX: x, gridY: y, bounds: tileRect, outline: rectPath)
                    index += 1
                    results.append(geom)
                }
            }
            
        case .quadtree:
            let xSize = mosaicSize.width / CGFloat(xCount)
            let ySize = mosaicSize.height / CGFloat(yCount)
            let ii = algorithm == .adaptive ? nil : targetImage.flatMap { IntegralImage(image: $0) }
            
            let effectiveMinDim = minTileDim > 1.0 ? minTileDim : 16.0
            let wholeMaxDepth = maxDepth > 0 ? (maxDepth + 3) : 6
            let effDepth = maxDepth > 0 ? Float(maxDepth) : 3.0
            let minUnitW = (algorithm == .wholeCanvas) ?
                (Float(mosaicSize.width) / pow(2.0, Float(wholeMaxDepth))) :
                (Float(xSize) / pow(2.0, effDepth))
            let minUnitH = (algorithm == .wholeCanvas) ?
                (Float(mosaicSize.height) / pow(2.0, Float(wholeMaxDepth))) :
                (Float(ySize) / pow(2.0, effDepth))
            
            let forest: QuadForest
            switch algorithm {
            case .wholeCanvas:
                let root = buildQuadTree(
                    rect: CGRect(origin: .zero, size: mosaicSize),
                    depth: 0,
                    maxDepth: wholeMaxDepth,
                    threshold: detailThreshold,
                    minDimension: effectiveMinDim,
                    ii: ii,
                    mosaicSize: mosaicSize,
                    alpha: detailAlpha,
                    algorithm: .juliaRange
                )
                forest = QuadForest(existingRoots: [root], canvas: mosaicSize, cols: 1, rows: 1)
                if balanced { forest.balance() }
                
            case .adaptive:
                forest = QuadForest(canvas: mosaicSize, cols: xCount, rows: yCount)
                if let target = targetImage, let lab = OKLabIntegral(image: target) {
                    let budget = adaptiveTileBudget(
                        baseTiles: xCount * yCount,
                        maxDepth: maxDepth,
                        sensitivity: sensitivity(forThreshold: detailThreshold)
                    )
                    buildAdaptiveForest(
                        forest, image: lab, mosaicSize: mosaicSize, budget: budget,
                        maxDepth: maxDepth, minDimension: effectiveMinDim, balanced: balanced
                    )
                }
                
            case .juliaRange, .colorRange, .variance:
                var roots: [QuadNode] = []
                roots.reserveCapacity(xCount * yCount)
                for y in 0..<yCount {
                    for x in 0..<xCount {
                        let baseRect = CGRect(x: CGFloat(x) * xSize, y: CGFloat(y) * ySize, width: xSize, height: ySize)
                        roots.append(buildQuadTree(
                            rect: baseRect,
                            depth: 0,
                            maxDepth: maxDepth,
                            threshold: detailThreshold,
                            minDimension: effectiveMinDim,
                            ii: ii,
                            mosaicSize: mosaicSize,
                            alpha: detailAlpha,
                            algorithm: algorithm
                        ))
                    }
                }
                forest = QuadForest(existingRoots: roots, canvas: mosaicSize, cols: xCount, rows: yCount)
                if balanced { forest.balance() }
            }
            let leavesList = forest.leaves()
            
            var tileIndex = 0
            for leaf in leavesList {
                let rect = leaf.bounds
                let rectPath = CGPath(rect: rect, transform: nil)
                let gx = minUnitW > 0 ? Int(round(Float(rect.midX) / minUnitW)) : 0
                let gy = minUnitH > 0 ? Int(round(Float(rect.midY) / minUnitH)) : 0
                
                let geom = MosaicTileGeometry(index: tileIndex, gridX: gx, gridY: gy, bounds: rect, outline: rectPath)
                tileIndex += 1
                results.append(geom)
            }
        }
        
        return results
    }
}
