import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MosaicLabKit

@Suite("Candidate preparation and assignment bookkeeping")
struct CandidatePreparationTests {

    static func pixel(_ data: Data, x: Int, y: Int) -> RGB {
        let i = (y * 16 + x) * 4
        return (data[i], data[i + 1], data[i + 2])
    }

    static func writePNG(_ image: CGImage) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mosaiclab-test-\(UUID().uuidString).png")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    /// A wide photo: red left quarter, green middle half, blue right quarter.
    static let widePhoto = TestImages.image(width: 64, height: 32) { x, _ in
        x < 16 ? (255, 0, 0) : (x < 48 ? (0, 255, 0) : (0, 0, 255))
    }

    @Test("Square tiles see only the center of a wide photo")
    func centerCropSquare() throws {
        let data = try #require(ImageLoader.candidatePixels(from: Self.widePhoto, tileAspect: 1.0))
        #expect(data.count == 16 * 16 * 4)
        for x in [0, 8, 15] {
            let p = Self.pixel(data, x: x, y: 8)
            #expect(p.g > 200 && p.r < 40 && p.b < 40, "x=\(x): \(p)")
        }
    }

    @Test("Tiles as wide as the photo see all of it")
    func noCropWhenAspectMatches() throws {
        let data = try #require(ImageLoader.candidatePixels(from: Self.widePhoto, tileAspect: 2.0))
        #expect(Self.pixel(data, x: 1, y: 8).r > 200)
        #expect(Self.pixel(data, x: 8, y: 8).g > 200)
        #expect(Self.pixel(data, x: 14, y: 8).b > 200)
    }

    @Test("Loading from a file applies the same crop")
    func fileLoadingCrops() throws {
        let url = try Self.writePNG(Self.widePhoto)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try #require(ImageLoader().loadThumbnail(from: url, targetSize: 16, tileAspect: 1.0))
        let edge = Self.pixel(data, x: 0, y: 8)
        #expect(edge.g > 200 && edge.r < 40, "left edge should be green after cropping, got \(edge)")
    }

    @Test("Cache variant depends on tile shape")
    func cacheVariantTracksAspect() throws {
        let square = MosaicEngine(shapeType: .rectangular, tilesAcross: 4, tilesDown: 4)
        try square.prepare(with: TestImages.solid((1, 2, 3), width: 128, height: 128))
        let wide = MosaicEngine(shapeType: .rectangular, tilesAcross: 4, tilesDown: 8)
        try wide.prepare(with: TestImages.solid((1, 2, 3), width: 128, height: 128))
        #expect(abs(square.tileAspect - 1.0) < 1e-6)
        #expect(abs(wide.tileAspect - 2.0) < 1e-6)
        #expect(square.candidateCacheVariant != wide.candidateCacheVariant)
        #expect(SourceCandidateCache.storageKey(id: "a", variant: "") == "a")
        #expect(SourceCandidateCache.storageKey(id: "a", variant: square.candidateCacheVariant) != "a")
    }

    /// After "Find Substitute" moves a photo off a tile, that photo must count as free again.
    @Test("Substitution releases the replaced photo for reuse")
    func substitutionKeepsCountsInSync() async throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 1, maxReuse: 1, metric: .rgb)
        try engine.prepare(with: TestImages.solid((230, 20, 20), width: 128, height: 64))
        let a = TestImages.solidCandidate("redA", (230, 20, 20))
        let b = TestImages.solidCandidate("redB", (215, 30, 30))
        let c = TestImages.solidCandidate("redC", (190, 45, 45))
        engine.testCandidatesBatch([a, b, c])
        let tile0 = engine.tiles[0]
        let firstOnTile0 = try #require(tile0.bestImageIdentifier)

        let result = await engine.findSubstitute(for: tile0, candidateURLs: [], excludedIdentifiers: [firstOnTile0])
        #expect(result != nil)
        #expect(tile0.bestImageIdentifier != firstOnTile0)

        // The released photo is better than the substitute, so a new batch must be allowed to put it back.
        let released = [a, b].first { $0.identifier == firstOnTile0 }!
        engine.testCandidatesBatch([released])
        let ids = engine.tiles.compactMap(\.bestImageIdentifier)
        #expect(ids.contains(firstOnTile0), "released photo was still counted as used: \(ids)")
        #expect(Set(ids).count == ids.count, "max reuse 1 violated: \(ids)")
    }

    /// A photo placed by hand counts toward max reuse, so matching cannot place it a second time.
    @Test("Manual assignment counts toward max reuse")
    func manualAssignmentIsCounted() throws {
        let color: RGB = (40, 160, 90)
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 1, maxReuse: 1, metric: .rgb)
        try engine.prepare(with: TestImages.solid(color, width: 128, height: 64))
        let url = try Self.writePNG(TestImages.solid(color, width: 32, height: 32))
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(engine.manuallyAssignImage(from: url, to: engine.tiles[0]) != nil)
        let sameFile = SourceImageCandidate(
            identifier: url.path, url: url,
            thumbnailPixels: try #require(ImageLoader().loadThumbnail(from: url, tileAspect: engine.tileAspect))
        )
        engine.testCandidatesBatch([sameFile])
        #expect(engine.tiles[1].bestImageIdentifier != url.path)
    }

    @Test("Rebuilding the index from restored tiles enforces max reuse")
    func rebuildAfterRestore() throws {
        let engine = MosaicEngine(shapeType: .rectangular, tilesAcross: 2, tilesDown: 1, maxReuse: 1, metric: .rgb)
        try engine.prepare(with: TestImages.solid((10, 10, 200), width: 128, height: 64))
        // Simulate a project restore: matches written straight onto tiles.
        engine.tiles[0].assignment = MosaicTile.Assignment(score: 0.5, identifier: "blue", url: URL(fileURLWithPath: "/nonexistent/blue.png"))
        engine.rebuildAssignmentIndex()
        engine.testCandidatesBatch([TestImages.solidCandidate("blue", (10, 10, 200))])
        #expect(engine.tiles[1].bestImageIdentifier != "blue")
    }
}
