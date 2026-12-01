import Testing
import Foundation
import CoreGraphics
@testable import MosaicLabKit

@Suite("Engine matching")
struct EngineTests {

    static let red: RGB = (230, 20, 20)
    static let green: RGB = (20, 200, 40)
    static let blue: RGB = (30, 40, 220)
    static let white: RGB = (245, 245, 245)

    /// Target with four solid quadrants: red top-left, green top-right, blue bottom-left, white bottom-right.
    static func quadrantTarget() -> CGImage {
        TestImages.image(width: 128, height: 96) { x, y in
            switch (x < 64, y < 48) {
            case (true, true): return red
            case (false, true): return green
            case (true, false): return blue
            case (false, false): return white
            }
        }
    }

    static let palette: [SourceImageCandidate] = [
        TestImages.solidCandidate("red", red),
        TestImages.solidCandidate("green", green),
        TestImages.solidCandidate("blue", blue),
        TestImages.solidCandidate("white", white),
        TestImages.solidCandidate("black", (0, 0, 0)),
    ]

    @Test("Each tile gets the photo matching its region, in the right orientation", arguments: [MosaicColorMetric.rgb, .riemersma])
    func quadrantsMatch(metric: MosaicColorMetric) throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 2, metric: metric)
        try engine.prepare(with: Self.quadrantTarget())
        #expect(engine.tiles.count == 4)
        #expect(engine.testCandidatesBatch(Self.palette))

        let byGrid = Dictionary(uniqueKeysWithValues: engine.tiles.map { ("\($0.geometry.gridX),\($0.geometry.gridY)", $0.bestImageIdentifier) })
        #expect(byGrid["0,0"] == "red")
        #expect(byGrid["1,0"] == "green")
        #expect(byGrid["0,1"] == "blue")
        #expect(byGrid["1,1"] == "white")
        for tile in engine.tiles {
            #expect(tile.bestScore < 0.01)
        }
    }

    @Test("Feeding candidates in several batches gives the same result as one batch")
    func batchingIsStable() throws {
        let one = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 2, metric: .riemersma)
        try one.prepare(with: Self.quadrantTarget())
        one.testCandidatesBatch(Self.palette)

        let many = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 2, metric: .riemersma)
        try many.prepare(with: Self.quadrantTarget())
        for cand in Self.palette.reversed() { many.testCandidatesBatch([cand]) }

        #expect(one.tiles.map(\.bestImageIdentifier) == many.tiles.map(\.bestImageIdentifier))
    }

    @Test("Max reuse caps how many tiles a photo fills")
    func maxReuse() throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 4, tilesDown: 2, maxReuse: 2, metric: .rgb)
        try engine.prepare(with: TestImages.solid(Self.red, width: 128, height: 64))
        let candidates = (0..<6).map { i in TestImages.solidCandidate("r\(i)", (UInt8(230 - i * 10), 20, 20)) }
        engine.testCandidatesBatch(candidates)

        let uses = Dictionary(grouping: engine.tiles.compactMap(\.bestImageIdentifier), by: { $0 }).mapValues(\.count)
        #expect(engine.tiles.allSatisfy { $0.bestImageIdentifier != nil })
        #expect(uses.values.allSatisfy { $0 <= 2 }, "uses: \(uses)")
    }

    @Test("Min distance keeps repeats of a photo apart")
    func minDistance() throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 6, tilesDown: 1, minDistance: 2, metric: .rgb)
        try engine.prepare(with: TestImages.solid(Self.red, width: 192, height: 32))
        let candidates = [
            TestImages.solidCandidate("best", Self.red),
            TestImages.solidCandidate("second", (210, 30, 30)),
            TestImages.solidCandidate("third", (190, 40, 40)),
        ]
        engine.testCandidatesBatch(candidates)

        let tiles = engine.tiles
        for a in tiles.indices {
            for b in tiles.indices where b > a && tiles[a].bestImageIdentifier != nil && tiles[a].bestImageIdentifier == tiles[b].bestImageIdentifier {
                let dx = tiles[a].geometry.gridX - tiles[b].geometry.gridX
                let dy = tiles[a].geometry.gridY - tiles[b].geometry.gridY
                #expect(dx * dx + dy * dy >= 4, "\(tiles[a].bestImageIdentifier!) at tiles \(a) and \(b)")
            }
        }
    }

    @Test("A cancelled engine ignores batches; resetting the flag resumes matching")
    func cancellation() throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 2, metric: .rgb)
        try engine.prepare(with: Self.quadrantTarget())
        engine.isCancelled = true
        #expect(!engine.testCandidatesBatch(Self.palette))
        engine.isCancelled = false
        #expect(engine.testCandidatesBatch(Self.palette))
    }

    @Test("Reset clears every match")
    func resetMatches() throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 2, metric: .rgb)
        try engine.prepare(with: Self.quadrantTarget())
        engine.testCandidatesBatch(Self.palette)
        engine.resetMatches()
        #expect(engine.tiles.allSatisfy { $0.bestImageURL == nil && $0.bestScore == 1.0 })
    }
}
