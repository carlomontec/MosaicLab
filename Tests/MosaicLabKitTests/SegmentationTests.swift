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

    @Test("Quadtree covers the canvas exactly", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .colorRange, .variance, .wholeCanvas])
    func quadtreeCover(algorithm: MosaicQuadtreeAlgorithm) {
        Self.expectExactCover(Self.shapes(algorithm, target: Self.detailTarget()))
    }

    @Test("A flat image is not subdivided", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .colorRange, .variance])
    func flatImageStaysCoarse(algorithm: MosaicQuadtreeAlgorithm) {
        let tiles = Self.shapes(algorithm, target: TestImages.solid((120, 140, 160), width: 640, height: 480))
        #expect(tiles.count == 8 * 6)
    }

    @Test("Detail attracts smaller tiles", arguments: [MosaicQuadtreeAlgorithm.juliaRange, .colorRange, .variance])
    func detailIsLocalized(algorithm: MosaicQuadtreeAlgorithm) {
        let tiles = Self.shapes(algorithm, target: Self.detailTarget())
        let detailed = tiles.filter { $0.bounds.midX < 320 && $0.bounds.midY < 240 }
        let flat = tiles.filter { $0.bounds.midX >= 320 || $0.bounds.midY >= 240 }
        let meanArea: ([MosaicTileGeometry]) -> Double = { ts in ts.reduce(0) { $0 + Double($1.bounds.width * $1.bounds.height) } / Double(max(ts.count, 1)) }
        #expect(meanArea(detailed) < meanArea(flat) / 2)
    }

    @Test("Balanced quadtree keeps neighbouring tiles within a 2:1 size ratio")
    func balancedTransitions() {
        let tiles = Self.shapes(.juliaRange, target: Self.detailTarget(), balanced: true)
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
}
