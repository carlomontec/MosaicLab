import Foundation
import Testing
@testable import MosaicLabKit

@Suite("Security-scoped access & project bookmarks")
struct SecurityScopedAccessTests {
    @Test("Bookmark creation and resolution round-trip on file and directory")
    func bookmarkRoundTrip() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("mosaiclab_bookmark_test_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("target.txt")
        try Data("hello".utf8).write(to: fileURL)

        let manager = SecurityScopedAccessManager.shared
        let fileBookmark = try #require(manager.createBookmark(for: fileURL, readOnly: true))
        let resolvedFile = try #require(manager.resolveBookmark(fileBookmark))
        #expect(resolvedFile.url.standardizedFileURL.path == fileURL.standardizedFileURL.path)

        let dirBookmark = try #require(manager.createBookmark(for: tempDir, readOnly: true))
        let resolvedDir = try #require(manager.resolveBookmark(dirBookmark))
        #expect(resolvedDir.url.standardizedFileURL.path == tempDir.standardizedFileURL.path)
    }

    @Test("MosaicLabProject Codable round-trip preserves bookmarks and stays backwards compatible")
    func projectBookmarkCodable() throws {
        let settings = MosaicLabProject.ProjectSettings(
            shapeType: "quadtree",
            tilesAcross: 16,
            tilesDown: 10,
            strokeWidth: 0.5,
            maxReuse: 4,
            minDistance: 4,
            colorMetric: "riemersma",
            blendOpacity: 0.0
        )

        let projectWithBookmarks = MosaicLabProject(
            targetImagePath: "/tmp/target.jpg",
            targetImageBookmark: Data([1, 2, 3, 4]),
            sourceFolders: ["/tmp/photos"],
            sourceFolderBookmarks: [Data([5, 6, 7, 8])],
            settings: settings,
            tiles: []
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(projectWithBookmarks)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(MosaicLabProject.self, from: data)
        #expect(decoded.targetImageBookmark == Data([1, 2, 3, 4]))
        #expect(decoded.sourceFolderBookmarks == [Data([5, 6, 7, 8])])

        // Legacy JSON without bookmark keys must still decode cleanly
        let legacyJSON = """
        {
          "version": "3.0.0",
          "targetImagePath": "/tmp/legacy.jpg",
          "sourceFolders": ["/tmp/legacy_photos"],
          "tiles": []
        }
        """
        let legacyDecoded = try decoder.decode(MosaicLabProject.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.targetImagePath == "/tmp/legacy.jpg")
        #expect(legacyDecoded.targetImageBookmark == nil)
        #expect(legacyDecoded.sourceFolderBookmarks == nil)
    }
}
