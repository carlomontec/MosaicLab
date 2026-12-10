import Foundation
import Testing
@testable import MosaicLabKit

@Suite("CLI RunConfig TOML")
struct RunConfigTests {
    @Test("Round-trip TOML serialization and parsing preserves all fields")
    func roundTripFullConfig() throws {
        let original = MosaicRunConfig(
            target: "/Users/carlo/My Photos/portrait \"final\".jpg",
            sources: [
                "/Volumes/External Drive/Camera Roll/2025",
                "/Volumes/External Drive/Camera Roll/2026\\Selected"
            ],
            output: "/tmp/out/mosaic_4k.heic",
            shape: "quadtree",
            across: 24,
            down: 16,
            quadtreeDepth: 4,
            quadtreeThreshold: 0.22,
            quadtreeBalance: false,
            quadtreeAlgorithm: "variance",
            quadtreeMinTile: 8,
            quadtreeMode: "texture",
            maxReuse: 5,
            minDistance: 4,
            metric: "monochrome",
            edgeWeight: 0.45,
            colorTransfer: 0.65,
            width: 3840,
            stroke: 1.5,
            strokeColor: "white"
        )

        let toml = original.toTOML()
        let parsed = try MosaicRunConfig.parseTOML(toml)
        #expect(parsed == original)
    }

    @Test("Hand-written TOML with comments, single-line arrays, literal strings, and defaults")
    func parseHandWrittenTOML() throws {
        let toml = """
        # Custom sweep config
        target = '/Users/carlo/literal\\path\\photo.png' # inline comment
        sources = ["/tmp/photos 1", '/tmp/photos 2']

        [grid]
        shape = "quadtree"
        across = 18

        [matching]
        metric = "rgb" # comment with = inside
        edge_weight = 0.35
        """

        let parsed = try MosaicRunConfig.parseTOML(toml)
        #expect(parsed.target == "/Users/carlo/literal\\path\\photo.png")
        #expect(parsed.sources == ["/tmp/photos 1", "/tmp/photos 2"])
        #expect(parsed.shape == "quadtree")
        #expect(parsed.across == 18)
        #expect(parsed.down == 20) // default
        #expect(parsed.metric == "rgb")
        #expect(parsed.edgeWeight == 0.35)
        #expect(parsed.width == 2400) // default
    }

    @Test("Invalid TOML throws RunConfigError")
    func invalidTOMLThrows() {
        let badKey = """
        target = "a.png"
        unknown_setting = 42
        """
        #expect(throws: RunConfigError.self) {
            _ = try MosaicRunConfig.parseTOML(badKey)
        }

        let badArray = """
        sources = [
          "/tmp/a",
        """
        #expect(throws: RunConfigError.self) {
            _ = try MosaicRunConfig.parseTOML(badArray)
        }
    }

    @Test("CLI command formatting escapes paths and repeats --sources")
    func cliCommandFormatting() {
        let rectConfig = MosaicRunConfig(
            target: "/Users/carlo/My Photos/it's me.jpg",
            sources: ["/tmp/folder one", "/tmp/folder two"],
            output: "out.png",
            shape: "rect",
            across: 20,
            down: 15,
            maxReuse: 3,
            minDistance: 2,
            metric: "riemersma",
            width: 3000
        )

        let cmd = rectConfig.toCLICommand()
        #expect(cmd.contains("--target '/Users/carlo/My Photos/it'\\''s me.jpg'"))
        #expect(cmd.contains("--sources '/tmp/folder one' --sources '/tmp/folder two'"))
        #expect(!cmd.contains("--quadtree-"))
        #expect(!cmd.contains("--stroke"))
    }
}
