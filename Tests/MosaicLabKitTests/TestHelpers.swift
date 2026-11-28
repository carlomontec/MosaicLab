import Foundation
import CoreGraphics
@testable import MosaicLabKit

typealias RGB = (r: UInt8, g: UInt8, b: UInt8)

enum TestImages {
    /// An sRGB image whose pixel color is chosen per pixel. (0,0) is the top-left pixel.
    static func image(width: Int, height: Int, color: (Int, Int) -> RGB) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                let i = (y * width + x) * 4
                bytes[i] = c.r
                bytes[i + 1] = c.g
                bytes[i + 2] = c.b
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    static func solid(_ c: RGB, width: Int = 64, height: Int = 64) -> CGImage {
        image(width: width, height: height) { _, _ in c }
    }

    /// 16x16 RGBA thumbnail bytes, as the matcher consumes them.
    static func thumbnail(_ color: (Int, Int) -> RGB) -> Data {
        var bytes = [UInt8](repeating: 255, count: 16 * 16 * 4)
        for y in 0..<16 {
            for x in 0..<16 {
                let c = color(x, y)
                let i = (y * 16 + x) * 4
                bytes[i] = c.r
                bytes[i + 1] = c.g
                bytes[i + 2] = c.b
            }
        }
        return Data(bytes)
    }

    static func candidate(_ id: String, _ color: @escaping (Int, Int) -> RGB) -> SourceImageCandidate {
        SourceImageCandidate(
            identifier: id,
            url: URL(fileURLWithPath: "/nonexistent/mosaiclab-tests/\(id).png"),
            thumbnailPixels: thumbnail(color)
        )
    }

    static func solidCandidate(_ id: String, _ c: RGB) -> SourceImageCandidate {
        candidate(id) { _, _ in c }
    }
}

/// Small deterministic PRNG so "random" tests are reproducible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
