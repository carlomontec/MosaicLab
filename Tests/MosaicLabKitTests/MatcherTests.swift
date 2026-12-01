import Testing
import Foundation
import CoreGraphics
@testable import MosaicLabKit

/// The SIMD matcher (used for batch matching) and the scalar matcher (used for substitutions and
/// manual assignment) must agree, or scores from the two paths cannot be compared.
@Suite("Matcher scoring")
struct MatcherTests {

    /// An engine prepared on a random-block target, giving tiles with varied content.
    static func preparedEngine(metric: MosaicColorMetric, across: Int = 4, down: Int = 3, seed: UInt64 = 1) throws -> MosaicEngine {
        var rng = SplitMix64(seed: seed)
        let blocks = (0..<64).map { _ in RGB(UInt8.random(in: 0...255, using: &rng), UInt8.random(in: 0...255, using: &rng), UInt8.random(in: 0...255, using: &rng)) }
        let target = TestImages.image(width: 256, height: 192) { x, y in blocks[(y / 24 % 8) * 8 + (x / 32 % 8)] }
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: across, tilesDown: down, metric: metric)
        try engine.prepare(with: target)
        return engine
    }

    static func randomCandidates(count: Int, seed: UInt64) -> [SourceImageCandidate] {
        var rng = SplitMix64(seed: seed)
        return (0..<count).map { i in
            // 4x4 blocks of random color: structured enough for block-mean pruning to matter.
            let blocks = (0..<16).map { _ in RGB(UInt8.random(in: 0...255, using: &rng), UInt8.random(in: 0...255, using: &rng), UInt8.random(in: 0...255, using: &rng)) }
            return TestImages.candidate("c\(i)") { x, y in blocks[(y / 4) * 4 + x / 4] }
        }
    }

    /// Exact score of one candidate for one tile through the SIMD path (no pruning: best = +inf).
    static func fastScore(_ engine: MosaicEngine, tile: Int, candidate: SourceImageCandidate) -> Float {
        let store = engine.planarStore!
        var best = [Float](repeating: .infinity, count: engine.tiles.count)
        best[tile] = .infinity
        let results = FastTileMatcher.match(
            store: store, candidates: [candidate], metric: engine.metric, edgeWeight: engine.edgeWeight,
            currentBestScores: best, keepTopK: 1
        )
        return results[tile].first!.score
    }

    /// Plain, unoptimized reference for the color metrics, written straight from their definitions.
    /// It exists only in tests, as an independent check of the single production scorer.
    static func referenceScore(_ engine: MosaicEngine, tile: Int, candidate: SourceImageCandidate) -> Float {
        let t = engine.tiles[tile]
        let target = t.targetBuffer, mask = t.maskBuffer
        let cand = [UInt8](candidate.thumbnailPixels)
        var sum = 0.0, weight = 0.0
        let maxDiff: Double
        switch engine.metric {
        case .rgb: maxDiff = 3 * 255 * 255
        case .riemersma: maxDiff = 9 * 255 * 255
        case .monochrome: maxDiff = 255 * 255
        }
        for p in 0..<256 {
            let w = Double(mask[p]) / 255
            let r1 = Double(target[p * 4]), g1 = Double(target[p * 4 + 1]), b1 = Double(target[p * 4 + 2])
            let r2 = Double(cand[p * 4]), g2 = Double(cand[p * 4 + 1]), b2 = Double(cand[p * 4 + 2])
            let d: Double
            switch engine.metric {
            case .rgb:
                d = (r1 - r2) * (r1 - r2) + (g1 - g2) * (g1 - g2) + (b1 - b2) * (b1 - b2)
            case .monochrome:
                let dy = 0.2126 * (r1 - r2) + 0.7152 * (g1 - g2) + 0.0722 * (b1 - b2)
                d = dy * dy
            case .riemersma:
                let rmean = (r1 + r2) / 2 / 255
                d = (2 + rmean) * (r1 - r2) * (r1 - r2) + 4 * (g1 - g2) * (g1 - g2) + (3 - rmean) * (b1 - b2) * (b1 - b2)
            }
            sum += w * d
            weight += w
        }
        return Float(min(1, sum / (max(weight, 0.0001) * maxDiff)))
    }
    
    @Test("Scorer matches the reference definition of each metric", arguments: [MosaicColorMetric.rgb, .riemersma, .monochrome])
    func scorerMatchesReference(metric: MosaicColorMetric) throws {
        let engine = try Self.preparedEngine(metric: metric)
        let candidates = Self.randomCandidates(count: 20, seed: 7)
        for tile in 0..<engine.tiles.count {
            for cand in candidates {
                let fast = Self.fastScore(engine, tile: tile, candidate: cand)
                let reference = Self.referenceScore(engine, tile: tile, candidate: cand)
                #expect(abs(fast - reference) <= 1e-4, "tile \(tile) \(cand.identifier): \(fast) vs reference \(reference)")
            }
        }
    }
    
    @Test("Single-tile scoring equals batch scoring", arguments: [MosaicColorMetric.rgb, .riemersma, .monochrome])
    func singleTileMatchesBatch(metric: MosaicColorMetric) throws {
        let engine = try Self.preparedEngine(metric: metric)
        engine.edgeWeight = 0.5
        let store = PlanarTileStore(tiles: engine.tiles, metric: metric, edgeWeight: 0.5)
        let candidates = Self.randomCandidates(count: 15, seed: 8)
        for tile in 0..<engine.tiles.count {
            let single = FastTileMatcher.scores(store: store, tile: tile, candidates: candidates, metric: metric)
            for (c, cand) in candidates.enumerated() {
                var best = [Float](repeating: .infinity, count: engine.tiles.count)
                best[tile] = .infinity
                let batch = FastTileMatcher.match(store: store, candidates: [cand], metric: metric, edgeWeight: 0.5, currentBestScores: best, keepTopK: 1)
                #expect(abs(batch[tile].first!.score - single[c]) < 1e-6)
            }
        }
    }

    @Test("Identical images score 0, opposite colors score near 1")
    func scoreRange() throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 1, tilesDown: 1, metric: .rgb)
        try engine.prepare(with: TestImages.solid((0, 0, 0)))
        #expect(Self.fastScore(engine, tile: 0, candidate: TestImages.solidCandidate("black", (0, 0, 0))) < 1e-6)
        #expect(Self.fastScore(engine, tile: 0, candidate: TestImages.solidCandidate("white", (255, 255, 255))) > 0.99)
    }

    /// Block-mean (Jensen) pruning must only skip candidates that cannot win, so the pruned search
    /// has to find exactly the brute-force best candidate for every tile.
    @Test("Lower-bound pruning never drops the true best candidate", arguments: [MosaicColorMetric.rgb, .riemersma, .monochrome])
    func pruningIsExact(metric: MosaicColorMetric) throws {
        let engine = try Self.preparedEngine(metric: metric, across: 6, down: 4, seed: 3)
        let candidates = Self.randomCandidates(count: 300, seed: 11)
        let pruned = FastTileMatcher.match(
            store: engine.planarStore!, candidates: candidates, metric: metric, edgeWeight: 0,
            currentBestScores: [Float](repeating: 1.0, count: engine.tiles.count), keepTopK: 1
        )
        for tile in 0..<engine.tiles.count {
            let scores = candidates.map { Self.fastScore(engine, tile: tile, candidate: $0) }
            let bruteBest = scores.min()!
            guard bruteBest < 1.0 else { continue }
            let found = try #require(pruned[tile].first, "tile \(tile) lost its best match")
            #expect(abs(found.score - bruteBest) < 1e-6, "tile \(tile): pruned \(found.score) vs brute \(bruteBest)")
        }
    }

    @Test("A flat image has no edges")
    func flatImageHasNoEdges() {
        let thumb = TestImages.thumbnail { _, _ in (120, 80, 40) }
        let desc = thumb.withUnsafeBytes { MacOSaiXComputeEdgeDescriptor($0.baseAddress!.assumingMemoryBound(to: UInt8.self), 16, 16) }
        #expect(!desc.hasEdges)
        #expect(desc.energy == 0)
    }
}
