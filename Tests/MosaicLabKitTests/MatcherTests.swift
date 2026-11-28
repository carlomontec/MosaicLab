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

    static func scalarScore(_ engine: MosaicEngine, tile: Int, candidate: SourceImageCandidate) -> Float {
        let t = engine.tiles[tile]
        return t.targetBuffer.withUnsafeBufferPointer { target in
            t.maskBuffer.withUnsafeBufferPointer { mask in
                candidate.thumbnailPixels.withUnsafeBytes { cand in
                    MosaicMatcher.shared().compareTargetPixels(
                        target.baseAddress!,
                        targetEdgeDesc: t.edgeDescriptor,
                        candidatePixels: cand.baseAddress!.assumingMemoryBound(to: UInt8.self),
                        candidateEdgeDesc: candidate.edgeDescriptor,
                        maskPixels: mask.baseAddress!,
                        metric: engine.metric,
                        edgeWeight: engine.edgeWeight
                    )
                }
            }
        }
    }

    @Test("SIMD and scalar scorers agree", arguments: [MosaicColorMetric.rgb, .riemersma, .monochrome])
    func scorersAgree(metric: MosaicColorMetric) throws {
        let engine = try Self.preparedEngine(metric: metric)
        let candidates = Self.randomCandidates(count: 20, seed: 7)
        // The scalar monochrome path rounds luma to integers, so allow a little slack there.
        let tolerance: Float = metric == .monochrome ? 0.005 : 1e-4
        for tile in 0..<engine.tiles.count {
            for cand in candidates {
                let fast = Self.fastScore(engine, tile: tile, candidate: cand)
                let scalar = Self.scalarScore(engine, tile: tile, candidate: cand)
                #expect(abs(fast - scalar) <= tolerance, "tile \(tile) \(cand.identifier): fast \(fast) vs scalar \(scalar)")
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
