import XCTest
import CoreGraphics
@testable import MosaicLabKit

final class ProjectSaveTests: XCTestCase {
    func testSaveProjectEmitsMonotonicProgressAndRoundTrips() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mosaiclab_test_save_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let destinationURL = tempDir.appendingPathComponent("sample.mosaiclab")

        let thumbCount = 40
        var thumbnails: [String: CGImage] = [:]
        var tileRecords: [MosaicLabProject.TileMatchRecord] = []
        for idx in 0..<thumbCount {
            let filename = String(format: "thumb_%05d.heic", idx)
            let color: RGB = (UInt8((idx * 17) % 255), UInt8((idx * 37) % 255), UInt8((idx * 53) % 255))
            thumbnails[filename] = TestImages.solid(color, width: 32, height: 32)
            tileRecords.append(
                MosaicLabProject.TileMatchRecord(
                    index: idx,
                    imagePath: "/tmp/img_\(idx).jpg",
                    score: Float(idx) * 0.01,
                    thumbnailFile: filename
                )
            )
        }

        let settings = MosaicLabProject.ProjectSettings(
            shapeType: "rectangular",
            tilesAcross: 8,
            tilesDown: 5,
            strokeWidth: 0.5,
            maxReuse: 2,
            minDistance: 1,
            colorMetric: "riemersma",
            blendOpacity: 0.0
        )
        let project = MosaicLabProject(
            targetImagePath: "/tmp/target.jpg",
            sourceFolders: ["/tmp/pool"],
            settings: settings,
            tiles: tileRecords
        )
        let targetImage = TestImages.solid((120, 140, 160), width: 64, height: 64)
        let previewImage = TestImages.solid((200, 100, 50), width: 64, height: 64)

        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [ProjectSaveProgress] = []
            func append(_ item: ProjectSaveProgress) {
                lock.lock()
                items.append(item)
                lock.unlock()
            }
            func snapshot() -> [ProjectSaveProgress] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let recorder = ProgressRecorder()

        try MosaicProjectManager.shared.saveProject(
            project,
            targetImage: targetImage,
            previewImage: previewImage,
            thumbnails: thumbnails,
            to: destinationURL,
            onProgress: { progress in
                recorder.append(progress)
            }
        )

        let updates = recorder.snapshot()
        XCTAssertGreaterThan(updates.count, 5, "Expected multiple progress updates during save")
        var previousFraction = -1.0
        for update in updates {
            XCTAssertGreaterThanOrEqual(update.fraction, 0.0)
            XCTAssertLessThanOrEqual(update.fraction, 1.0)
            XCTAssertGreaterThanOrEqual(update.fraction, previousFraction, "Progress fraction must be non-decreasing")
            XCTAssertFalse(update.status.isEmpty)
            previousFraction = update.fraction
        }
        XCTAssertEqual(updates.last?.fraction ?? 0.0, 1.0, accuracy: 0.0001)

        let bundle = try MosaicProjectManager.shared.loadProjectBundle(from: destinationURL)
        XCTAssertEqual(bundle.project.tiles.count, thumbCount)
        XCTAssertEqual(bundle.thumbnails.count, thumbCount)
        XCTAssertNotNil(bundle.targetImage)
        XCTAssertNotNil(bundle.previewImage)
    }

    func testConvenienceSaveProjectOverloadWithoutProgress() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mosaiclab_test_save_simple_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let destinationURL = tempDir.appendingPathComponent("minimal.mosaiclab")
        let settings = MosaicLabProject.ProjectSettings(
            shapeType: "rectangular",
            tilesAcross: 4,
            tilesDown: 4,
            strokeWidth: 0.0,
            maxReuse: 0,
            minDistance: 0,
            colorMetric: "rgb",
            blendOpacity: 0.0
        )
        let project = MosaicLabProject(
            targetImagePath: "/tmp/target.jpg",
            sourceFolders: [],
            settings: settings,
            tiles: []
        )

        try MosaicProjectManager.shared.saveProject(project, to: destinationURL)
        let loaded = try MosaicProjectManager.shared.loadProject(from: destinationURL)
        XCTAssertEqual(loaded.targetImagePath, "/tmp/target.jpg")
        XCTAssertEqual(loaded.settings.tilesAcross, 4)
    }
}
