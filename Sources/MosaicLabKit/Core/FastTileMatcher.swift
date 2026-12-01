import Foundation
import CoreGraphics
import simd

public struct FastMatchResult {
    public var candidateIndex: Int32
    public var score: Float
}

public final class FastTileMatcher {
    public static func match(
        store: PlanarTileStore,
        candidates: [SourceImageCandidate],
        metric: MosaicColorMetric,
        edgeWeight: Float,
        currentBestScores: [Float],
        keepTopK: Int
    ) -> [[FastMatchResult]] {
        let m = candidates.count
        guard m > 0 else { return [] }
        
        let n = store.tileCount
        
        var cR = [Float](repeating: 0, count: m * 256)
        var cG = [Float](repeating: 0, count: m * 256)
        var cB = [Float](repeating: 0, count: m * 256)
        var cBlk = [Float](repeating: 0, count: m * 48)
        let cEdge = candidates.map { $0.edgeDescriptor }
        
        for (c, cand) in candidates.enumerated() {
            cand.thumbnailPixels.withUnsafeBytes { raw in
                guard let px = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for p in 0..<256 {
                    cR[c * 256 + p] = Float(px[p * 4])
                    cG[c * 256 + p] = Float(px[p * 4 + 1])
                    cB[c * 256 + p] = Float(px[p * 4 + 2])
                }
            }
            // Fill blocks
            for by in 0..<4 {
                for bx in 0..<4 {
                    var sr: Float = 0, sg: Float = 0, sb: Float = 0
                    for y in 0..<4 {
                        for x in 0..<4 {
                            let p = c * 256 + (by * 4 + y) * 16 + bx * 4 + x
                            sr += cR[p]
                            sg += cG[p]
                            sb += cB[p]
                        }
                    }
                    let k = by * 4 + bx
                    cBlk[c * 48 + k] = sr / 16.0
                    cBlk[c * 48 + 16 + k] = sg / 16.0
                    cBlk[c * 48 + 32 + k] = sb / 16.0
                }
            }
        }
        
        let lbScale: Float = metric == .rgb ? 1 : 2
        let gScale: Float = metric == .rgb ? 1 : 4
        
        // Minimize GCD overhead by dispatching exactly one chunk per CPU core
        let coreCount = ProcessInfo.processInfo.activeProcessorCount
        let chunks = max(1, coreCount)
        let chunk = (n + chunks - 1) / chunks
        
        let isMono = metric == .monochrome
        let lumaR: Float = 0.2126, lumaG: Float = 0.7152, lumaB: Float = 0.0722
        
        var results = [[FastMatchResult]](repeating: [], count: n)
        let resultsLock = NSLock()
        
        cR.withUnsafeBufferPointer { cRBuf in
        cG.withUnsafeBufferPointer { cGBuf in
        cB.withUnsafeBufferPointer { cBBuf in
        cBlk.withUnsafeBufferPointer { cBlkBuf in
        currentBestScores.withUnsafeBufferPointer { bestBuf in
            DispatchQueue.concurrentPerform(iterations: chunks) { ch in
                let startTile = ch * chunk
                let endTile = min(n, startTile + chunk)
                // With fewer tiles than cores the trailing chunks are empty (start can exceed n).
                guard startTile < endTile else { return }

                var localResults = [[FastMatchResult]](repeating: [], count: endTile - startTile)
                
                for t in startTile..<endTile {
                    let localT = t - startTile
                    var bs = bestBuf[t]
                    let inv = store.invNorm[t]
                    let e = store.effectiveEdgeWeight[t]
                    let ef = 1.0 - e
                    let full = store.isFullyOpaque[t]
                    
                    let tb = store.tBlk.advanced(by: t * 48)
                    let tEd = store.edgeDescriptors[t]
                    
                    var topMatches = [FastMatchResult]()
                    topMatches.reserveCapacity(keepTopK + 1)
                    
                    for c in 0..<m {
                        // Jensen block mean pruning
                        if full {
                            let cb = cBlkBuf.baseAddress!.advanced(by: c * 48)
                            let dR = UnsafeRawPointer(tb).loadUnaligned(as: SIMD16<Float>.self) - UnsafeRawPointer(cb).loadUnaligned(as: SIMD16<Float>.self)
                            let dG = UnsafeRawPointer(tb + 16).loadUnaligned(as: SIMD16<Float>.self) - UnsafeRawPointer(cb + 16).loadUnaligned(as: SIMD16<Float>.self)
                            let dB = UnsafeRawPointer(tb + 32).loadUnaligned(as: SIMD16<Float>.self) - UnsafeRawPointer(cb + 32).loadUnaligned(as: SIMD16<Float>.self)
                            
                            // Kept as small typed steps: long SIMD expressions with literals are
                            // too slow for older Swift compilers to type-check.
                            var blockSq: SIMD16<Float>
                            if isMono {
                                var dY: SIMD16<Float> = lumaR * dR
                                dY += lumaG * dG
                                dY += lumaB * dB
                                blockSq = dY * dY
                            } else {
                                let rb: SIMD16<Float> = dR * dR + dB * dB
                                blockSq = lbScale * rb
                                blockSq += gScale * (dG * dG)
                            }
                            let lb: Float = blockSq.sum() * 16.0 * inv * ef
                            
                            let candidateLimit = min(bs, topMatches.last?.score ?? bs)
                            if keepTopK == 1 {
                                if lb >= bs { continue }
                            } else {
                                if topMatches.count == keepTopK && lb >= candidateLimit { continue }
                            }
                        }
                        
                        var s = exactScore(
                            store: store, tile: t,
                            cr: cRBuf.baseAddress!.advanced(by: c * 256),
                            cg: cGBuf.baseAddress!.advanced(by: c * 256),
                            cb: cBBuf.baseAddress!.advanced(by: c * 256),
                            metric: metric
                        )
                        if e > 0 {
                            s = ef * s + e * MosaicCompareEdgeDescriptors(tEd, cEdge[c])
                        }
                        
                        // Only consider candidates that strictly improve this tile's current score
                        if s < bs {
                            if keepTopK == 1 {
                                bs = s
                                if topMatches.isEmpty { topMatches.append(FastMatchResult(candidateIndex: Int32(c), score: s)) }
                                else { topMatches[0] = FastMatchResult(candidateIndex: Int32(c), score: s) }
                            } else {
                                if topMatches.count < keepTopK || s < topMatches.last!.score {
                                    topMatches.append(FastMatchResult(candidateIndex: Int32(c), score: s))
                                    topMatches.sort { $0.score < $1.score }
                                    if topMatches.count > keepTopK { topMatches.removeLast() }
                                }
                            }
                        }
                    }
                    localResults[localT] = topMatches
                }
                
                resultsLock.lock()
                for t in startTile..<endTile {
                    results[t] = localResults[t - startTile]
                }
                resultsLock.unlock()
            }
        }}}}}
        
        return results
    }
    
    /// The color score (0 = identical, 1 = maximally different) of one tile against one candidate,
    /// given as planar 0...255 channels. This is the single implementation of every color metric;
    /// batch matching, substitution and manual assignment all score through it.
    @inline(__always)
    static func exactScore(
        store: PlanarTileStore, tile t: Int,
        cr: UnsafePointer<Float>, cg: UnsafePointer<Float>, cb: UnsafePointer<Float>,
        metric: MosaicColorMetric
    ) -> Float {
        let tr = store.tR.advanced(by: t * 256)
        let tg = store.tG.advanced(by: t * 256)
        let tb = store.tB.advanced(by: t * 256)
        let tw = store.tW.advanced(by: t * 256)
        // One loop per metric so the metric is chosen once, not per pixel block.
        @inline(__always) func load(_ p: UnsafePointer<Float>, _ k: Int) -> SIMD16<Float> {
            UnsafeRawPointer(p + k).loadUnaligned(as: SIMD16<Float>.self)
        }
        // Written as small, explicitly typed steps: long SIMD expressions mixing literals are too
        // slow for older Swift compilers (Xcode 16) to type-check.
        var acc = SIMD16<Float>(repeating: 0)
        switch metric {
        case .rgb:
            for k in stride(from: 0, to: 256, by: 16) {
                let dr: SIMD16<Float> = load(tr, k) - load(cr, k)
                let dg: SIMD16<Float> = load(tg, k) - load(cg, k)
                let db: SIMD16<Float> = load(tb, k) - load(cb, k)
                var sq: SIMD16<Float> = dr * dr
                sq += dg * dg
                sq += db * db
                acc += load(tw, k) * sq
            }
        case .monochrome:
            let kR: Float = 0.2126, kG: Float = 0.7152, kB: Float = 0.0722
            for k in stride(from: 0, to: 256, by: 16) {
                var dy: SIMD16<Float> = kR * (load(tr, k) - load(cr, k))
                dy += kG * (load(tg, k) - load(cg, k))
                dy += kB * (load(tb, k) - load(cb, k))
                acc += load(tw, k) * (dy * dy)
            }
        case .riemersma:
            let halfPer255: Float = 0.5 / 255.0
            let two: Float = 2.0, three: Float = 3.0, four: Float = 4.0
            for k in stride(from: 0, to: 256, by: 16) {
                let r1 = load(tr, k), r2 = load(cr, k)
                let dr: SIMD16<Float> = r1 - r2
                let dg: SIMD16<Float> = load(tg, k) - load(cg, k)
                let db: SIMD16<Float> = load(tb, k) - load(cb, k)
                // Redmean weighting: red/blue weights shift with the mean red level.
                let ravg: SIMD16<Float> = (r1 + r2) * halfPer255
                let redWeight: SIMD16<Float> = ravg + two
                let blueWeight: SIMD16<Float> = three - ravg
                var d: SIMD16<Float> = redWeight * (dr * dr)
                d += four * (dg * dg)
                d += blueWeight * (db * db)
                acc += load(tw, k) * d
            }
        }
        return min(1.0, acc.sum() * store.invNorm[t])
    }
    
    /// Exact scores of one tile against each candidate (edge term included, no pruning, no
    /// constraints). Used for single-tile work such as Find Substitute and manual assignment.
    public static func scores(
        store: PlanarTileStore,
        tile t: Int,
        candidates: [SourceImageCandidate],
        metric: MosaicColorMetric
    ) -> [Float] {
        let e = store.effectiveEdgeWeight[t]
        var cR = [Float](repeating: 0, count: 256)
        var cG = cR
        var cB = cR
        return candidates.map { cand in
            cand.thumbnailPixels.withUnsafeBytes { raw in
                let px = raw.bindMemory(to: UInt8.self)
                for p in 0..<256 {
                    cR[p] = Float(px[p * 4])
                    cG[p] = Float(px[p * 4 + 1])
                    cB[p] = Float(px[p * 4 + 2])
                }
            }
            var s = cR.withUnsafeBufferPointer { r in
                cG.withUnsafeBufferPointer { g in
                    cB.withUnsafeBufferPointer { b in
                        exactScore(store: store, tile: t, cr: r.baseAddress!, cg: g.baseAddress!, cb: b.baseAddress!, metric: metric)
                    }
                }
            }
            if e > 0 {
                s = (1 - e) * s + e * MosaicCompareEdgeDescriptors(store.edgeDescriptors[t], cand.edgeDescriptor)
            }
            return s
        }
    }
}
