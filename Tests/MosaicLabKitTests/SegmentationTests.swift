import Testing
import Foundation
import CoreGraphics
@testable import MosaicLabKit

@Suite("Tile segmentation")
struct SegmentationTests {

    static let size = CGSize(width: 640, height: 480)

    /// Flat background with a busy checkerboard in the top-left quarter, so detail is localized.
    static func detailTarget() -> CGImage {
        TestImages.image(width: 640, height: 480) { x, y in
            if x < 320 && y < 240 {
                return ((x / 8 + y / 8) % 2 == 0) ? (250, 250, 250) : (10, 10, 10)
            }
            return (120, 140, 160)
        }
    }

    static func shapes(_ algorithm: MosaicQuadtreeAlgorithm, target: CGImage?, balanced: Bool = true) -> [MosaicTileGeometry] {
        MosaicShapes.generateShapes(
            for: .quadtree, targetImage: target, mosaicSize: size, across: 8, down: 6,
            maxDepth: 3, detailThreshold: 0.15, balanced: balanced, detailAlpha: 0.5,
            algorithm: algorithm, minTileDim: 8
        )
    }

    /// Tiles must tile the canvas exactly: total area equals the canvas and no two tiles overlap.
    static func expectExactCover(_ tiles: [MosaicTileGeometry], sourceLocation: SourceLocation = #_sourceLocation) {
        let total = tiles.reduce(0.0) { $0 + Double($1.bounds.width * $1.bounds.height) }
        #expect(abs(total - Double(size.width * size.height)) < 1.0, "covered area \(total)", sourceLocation: sourceLocation)
        var overlap = 0.0
        for i in tiles.indices {
            for j in tiles.indices where j > i {
                let r = tiles[i].bounds.intersection(tiles[j].bounds)
                if !r.isNull { overlap += Double(r.width * r.height) }
            }
        }
        #expect(overlap < 1.0, "overlapping area \(overlap)", sourceLocation: sourceLocation)
    }

    @Test("Rectangular grid covers the canvas exactly")
    func rectangularCover() {
        let tiles = MosaicShapes.generateShapes(for: .rectangular, mosaicSize: Self.size, across: 7, down: 5)
        #expect(tiles.count == 35)
        Self.expectExactCover(tiles)
    }

    @Test("Quadtree covers the canvas exactly", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .colorRange, .variance, .wholeCanvas, .adaptive])
    func quadtreeCover(algorithm: MosaicQuadtreeAlgorithm) {
        Self.expectExactCover(Self.shapes(algorithm, target: Self.detailTarget()))
    }

    @Test("A flat image is not subdivided", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .colorRange, .variance, .adaptive])
    func flatImageStaysCoarse(algorithm: MosaicQuadtreeAlgorithm) {
        let tiles = Self.shapes(algorithm, target: TestImages.solid((120, 140, 160), width: 640, height: 480))
        #expect(tiles.count == 8 * 6)
    }

    @Test("Detail attracts smaller tiles", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .colorRange, .variance, .adaptive])
    func detailIsLocalized(algorithm: MosaicQuadtreeAlgorithm) {
        let tiles = Self.shapes(algorithm, target: Self.detailTarget())
        let detailed = tiles.filter { $0.bounds.midX < 320 && $0.bounds.midY < 240 }
        let flat = tiles.filter { $0.bounds.midX >= 320 || $0.bounds.midY >= 240 }
        let meanArea: ([MosaicTileGeometry]) -> Double = { ts in ts.reduce(0) { $0 + Double($1.bounds.width * $1.bounds.height) } / Double(max(ts.count, 1)) }
        #expect(meanArea(detailed) < meanArea(flat) / 2)
    }

    @Test("Balanced quadtree keeps neighbouring tiles within a 2:1 size ratio", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .wholeCanvas, .adaptive])
    func balancedTransitions(algorithm: MosaicQuadtreeAlgorithm) {
        let tiles = Self.shapes(algorithm, target: Self.detailTarget(), balanced: true)
        for i in tiles.indices {
            for j in tiles.indices where j > i {
                let a = tiles[i].bounds, b = tiles[j].bounds
                let touch = a.insetBy(dx: -0.5, dy: -0.5).intersection(b)
                // Shared edge (not just a corner): the touching strip is longer than a point.
                guard !touch.isNull, max(touch.width, touch.height) > 1 else { continue }
                let ratio = max(a.width, b.width) / min(a.width, b.width)
                #expect(ratio <= 2.0 + 1e-6, "tiles \(i) (\(a.width)) and \(j) (\(b.width))")
            }
        }
    }
    
    // MARK: - Adaptive (error-driven) quadtree
    
    /// Random-noise target: every region has detail, so the budget is the only thing that stops splitting.
    static func noiseTarget(width: Int = 640, height: Int = 480, seed: UInt64 = 5) -> CGImage {
        var rng = SplitMix64(seed: seed)
        let cells = (0..<(80 * 60)).map { _ in RGB(UInt8.random(in: 0...255, using: &rng), UInt8.random(in: 0...255, using: &rng), UInt8.random(in: 0...255, using: &rng)) }
        return TestImages.image(width: width, height: height) { x, y in cells[(y * 60 / height) * 80 + (x * 80 / width)] }
    }
    
    @Test("Adaptive tile count follows the sensitivity budget", arguments: [0.15, 0.45, 0.75] as [Float])
    func adaptiveBudget(threshold: Float) {
        let tiles = MosaicShapes.generateShapes(
            for: .quadtree, targetImage: Self.noiseTarget(), mosaicSize: Self.size, across: 8, down: 6,
            maxDepth: 3, detailThreshold: threshold, balanced: false, algorithm: .adaptive, minTileDim: 4
        )
        let budget = MosaicShapes.adaptiveTileBudget(
            baseTiles: 48, maxDepth: 3, sensitivity: MosaicShapes.sensitivity(forThreshold: threshold)
        )
        #expect(tiles.count <= budget)
        #expect(tiles.count > budget - 3, "noise has detail everywhere, so the budget should be used up: \(tiles.count) of \(budget)")
        Self.expectExactCover(tiles)
    }
    
    @Test("Budget grows with sensitivity, from the base grid upward")
    func adaptiveBudgetMonotonic() {
        let budgets = stride(from: 0.0, through: 1.0, by: 0.25).map {
            MosaicShapes.adaptiveTileBudget(baseTiles: 48, maxDepth: 3, sensitivity: $0)
        }
        #expect(budgets == budgets.sorted())
        #expect(budgets.first == 48)
        #expect(budgets.last! <= 48 * 64)
    }
    
    @Test("Adaptive splits go to the detailed region first")
    func adaptivePrefersDetail() {
        // Small budget: every split should land in the checkerboard quarter.
        let tiles = MosaicShapes.generateShapes(
            for: .quadtree, targetImage: Self.detailTarget(), mosaicSize: Self.size, across: 8, down: 6,
            maxDepth: 3, detailThreshold: 0.65, balanced: false, algorithm: .adaptive, minTileDim: 4
        )
        let baseArea = (640.0 / 8) * (480.0 / 6)
        let small = tiles.filter { Double($0.bounds.width * $0.bounds.height) < baseArea - 1 }
        #expect(!small.isEmpty)
        #expect(small.allSatisfy { $0.bounds.midX < 320 && $0.bounds.midY < 240 })
    }
    
    /// The old balancing compared every leaf with every other leaf (quadratic); with point lookup a
    /// dense 60x45 grid at depth 4 must finish quickly.
    @Test("Balancing a large quadtree is fast", .timeLimit(.minutes(1)))
    func balancingScales() {
        let size = CGSize(width: 1920, height: 1440)
        let start = Date()
        let tiles = MosaicShapes.generateShapes(
            for: .quadtree, targetImage: Self.noiseTarget(width: 1920, height: 1440), mosaicSize: size, across: 60, down: 45,
            maxDepth: 4, detailThreshold: 0.02, balanced: true, algorithm: .juliaRange, minTileDim: 1
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(tiles.count > 5_000, "expected a dense tree, got \(tiles.count) tiles")
        // Generous so slow CI runners pass; the old quadratic balancing took minutes at this size.
        #expect(elapsed < 45, "took \(elapsed)s for \(tiles.count) tiles")
    }
}
