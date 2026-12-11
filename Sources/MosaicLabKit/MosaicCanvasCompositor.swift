import Foundation
import CoreGraphics
import os

/// Visual settings that affect the composited canvas image.
public struct MosaicCanvasSettings: Equatable, Sendable {
    public var isMonochrome: Bool
    public var colorTransferStrength: Double
    public var strokeWidth: Double
    public var strokeColor: String

    public init(isMonochrome: Bool, colorTransferStrength: Double, strokeWidth: Double, strokeColor: String) {
        self.isMonochrome = isMonochrome
        self.colorTransferStrength = colorTransferStrength
        self.strokeWidth = strokeWidth
        self.strokeColor = strokeColor
    }

    /// Color transfer is quantized to 5% steps so slider drags hit the transferred-thumbnail cache.
    var quantizedTransferPercent: Int { Int((colorTransferStrength * 20.0).rounded()) * 5 }
}

/// Builds the full-resolution mosaic canvas image on a background queue.
///
/// Platform-neutral (CoreGraphics only) so the AppKit and UIKit canvas views share one implementation.
/// Views ask for `currentImage(...)` from `draw`, which never blocks: it returns the most recent finished
/// image (possibly one version behind) and schedules a rebuild when the request has changed. Rebuild
/// requests that arrive while one is running are coalesced into a single follow-up pass.
public final class MosaicCanvasCompositor: @unchecked Sendable {

    public struct Request {
        public let engine: MosaicEngine
        public let target: CGImage
        public let canvasVersion: Int
        public let settings: MosaicCanvasSettings
        /// View points per mosaic pixel; used only to keep tile strokes a constant on-screen width.
        public let displayScale: CGFloat

        public init(engine: MosaicEngine, target: CGImage, canvasVersion: Int, settings: MosaicCanvasSettings, displayScale: CGFloat) {
            self.engine = engine
            self.target = target
            self.canvasVersion = canvasVersion
            self.settings = settings
            self.displayScale = displayScale
        }
    }

    private struct Key: Equatable {
        let engineID: ObjectIdentifier
        let targetID: ObjectIdentifier
        let canvasVersion: Int
        let tilesCount: Int
        let isMonochrome: Bool
        let quantizedTransfer: Int
        let strokeWidth: Double
        let strokeColor: String
        let thumbnailGeneration: Int
        let cacheGeneration: Int
    }

    private struct State {
        var displayed: (key: Key, image: CGImage)?
        var inFlight: Key?
        var pending: (request: Request, key: Key)?
        /// Bumped whenever asynchronously loaded thumbnails arrive, so the next request re-renders.
        var thumbnailGeneration = 0
        /// URLs whose thumbnails could not be produced; not retried until `resetFailedThumbnails()`.
        var failedURLs = Set<URL>()
        var loadingURLs = Set<URL>()
        var monoTarget: (sourceID: ObjectIdentifier, image: CGImage)?
        /// Thumbnail-cache generation the failure list belongs to; a cache clear/refresh retries failures.
        var failuresCacheGeneration = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let renderQueue = DispatchQueue(label: "com.carlomontec.mosaiclab.canvas-compositor", qos: .userInitiated)
    private let thumbnailCache: MosaicThumbnailCache
    private let onUpdate: () -> Void

    /// - Parameter onUpdate: called on the main queue whenever a newer image is available.
    public init(thumbnailCache: MosaicThumbnailCache = .shared, onUpdate: @escaping () -> Void) {
        self.thumbnailCache = thumbnailCache
        self.onUpdate = onUpdate
    }

    // MARK: - Public API

    /// Returns the latest composited image for this engine and target without blocking, and schedules a
    /// rebuild if it is out of date. Returns nil until the first image for this engine/target exists.
    public func currentImage(for request: Request) -> CGImage? {
        let key = makeKey(for: request)
        let (image, shouldStart): (CGImage?, Bool) = state.withLock { s in
            var start = false
            let displayedImage: CGImage?
            if let shown = s.displayed, shown.key.engineID == key.engineID, shown.key.targetID == key.targetID {
                displayedImage = shown.image
            } else {
                displayedImage = nil
            }

            if s.displayed?.key != key && s.inFlight != key {
                if s.inFlight == nil {
                    s.inFlight = key
                    start = true
                } else {
                    s.pending = (request, key)
                }
            }
            return (displayedImage, start)
        }
        if shouldStart {
            renderQueue.async { [self] in render(request, key: key) }
        }
        return image
    }

    /// The target image as it should appear under the mosaic (monochrome-converted when needed), cached.
    public func displayTarget(_ target: CGImage, monochrome: Bool) -> CGImage {
        guard monochrome else { return target }
        let id = ObjectIdentifier(target)
        if let cached = state.withLock({ $0.monoTarget }), cached.sourceID == id {
            return cached.image
        }
        let mono = ColorTransfer.convertToMonochrome(target)
        state.withLock { $0.monoTarget = (id, mono) }
        return mono
    }

    /// Forgets thumbnails that previously failed to load so the next render tries them again.
    public func resetFailedThumbnails() {
        state.withLock {
            $0.failedURLs.removeAll()
            $0.thumbnailGeneration += 1
        }
    }

    // MARK: - Rendering

    private func makeKey(for request: Request) -> Key {
        let cacheGen = thumbnailCache.generation
        let thumbGen: Int = state.withLock { s in
            if s.failuresCacheGeneration != cacheGen {
                s.failuresCacheGeneration = cacheGen
                s.failedURLs.removeAll()
            }
            return s.thumbnailGeneration
        }
        return Key(
            engineID: ObjectIdentifier(request.engine),
            targetID: ObjectIdentifier(request.target),
            canvasVersion: request.canvasVersion,
            tilesCount: request.engine.tiles.count,
            isMonochrome: request.settings.isMonochrome,
            quantizedTransfer: request.settings.quantizedTransferPercent,
            strokeWidth: (request.settings.strokeWidth * 1000).rounded() / 1000,
            strokeColor: request.settings.strokeColor,
            thumbnailGeneration: thumbGen,
            cacheGeneration: cacheGen
        )
    }

    private func render(_ request: Request, key: Key) {
        let image = autoreleasepool { composite(request) }

        let next: (request: Request, key: Key)? = state.withLock { s in
            if let image = image {
                s.displayed = (key, image)
            }
            s.inFlight = nil
            guard let pending = s.pending else { return nil }
            s.pending = nil
            if s.displayed?.key == pending.key { return nil }
            s.inFlight = pending.key
            return pending
        }

        DispatchQueue.main.async { [onUpdate] in onUpdate() }

        if let next = next {
            render(next.request, key: next.key)
        }
    }

    private func composite(_ request: Request) -> CGImage? {
        let engine = request.engine
        let mSize = engine.mosaicSize
        let width = Int(mSize.width)
        let height = Int(mSize.height)
        guard width > 0, height > 0 else { return nil }

        let settings = request.settings
        let transferStrength = Float(settings.quantizedTransferPercent) / 100.0
        let isMono = settings.isMonochrome

        // Snapshot assignments once so the whole frame is consistent while matching keeps writing.
        let tiles = engine.tiles
        let assignments = tiles.map { $0.assignment }
        let failed = state.withLock { $0.failedURLs }

        // Resolve (and, if needed, decode or color-transfer) every tile thumbnail in parallel.
        // Cold decodes are the expensive part; this keeps them off the main thread and on all cores.
        var thumbs = [CGImage?](repeating: nil, count: tiles.count)
        thumbs.withUnsafeMutableBufferPointer { buffer in
            let out = buffer
            DispatchQueue.concurrentPerform(iterations: tiles.count) { i in
                autoreleasepool {
                    guard let url = assignments[i].url, !failed.contains(url) else { return }
                    let stats = transferStrength > 0.001 ? tiles[i].targetColorStatistics : nil
                    out[i] = thumbnailCache.thumbnail(
                        for: url,
                        targetStats: stats,
                        colorTransferStrength: transferStrength,
                        isMonochrome: isMono
                    )
                }
            }
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high

        // Top-left origin, matching tile geometry.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1.0, y: -1.0)

        let fullRect = CGRect(origin: .zero, size: mSize)
        let displayTarget = self.displayTarget(request.target, monochrome: isMono)

        // Base substrate: the target, dimmed while some tiles are still unmatched.
        Self.drawUpright(displayTarget, in: fullRect, context: ctx)
        if assignments.contains(where: { $0.url == nil }) {
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
            ctx.fill(fullRect)
        }

        let strokeW = CGFloat(settings.strokeWidth)
        let strokeLineWidth = request.displayScale > 0 ? strokeW / request.displayScale : strokeW
        let strokeColor = settings.strokeColor == "white"
            ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.6)
            : CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)

        var missing = Set<URL>()
        for (i, tile) in tiles.enumerated() {
            if let url = assignments[i].url {
                if let img = thumbs[i] {
                    ctx.saveGState()
                    ctx.addPath(tile.geometry.outline)
                    ctx.clip()
                    let b = tile.geometry.bounds
                    let imgW = CGFloat(img.width)
                    let imgH = CGFloat(img.height)
                    let fillScale = max(b.width / imgW, b.height / imgH)
                    let drawW = imgW * fillScale
                    let drawH = imgH * fillScale
                    Self.drawUpright(img, in: CGRect(x: b.midX - drawW / 2, y: b.midY - drawH / 2, width: drawW, height: drawH), context: ctx)
                    ctx.restoreGState()
                } else {
                    // Undimmed target shows through until the thumbnail arrives.
                    ctx.saveGState()
                    ctx.addPath(tile.geometry.outline)
                    ctx.clip()
                    Self.drawUpright(displayTarget, in: fullRect, context: ctx)
                    ctx.restoreGState()
                    if !failed.contains(url) { missing.insert(url) }
                }
            }

            if strokeW > 0.01 {
                ctx.saveGState()
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(strokeLineWidth)
                ctx.addPath(tile.geometry.outline)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        if !missing.isEmpty {
            loadMissingThumbnails(missing)
        }

        return ctx.makeImage()
    }

    /// Local files were already tried synchronously during compositing, so a miss there is a real failure.
    /// Apple Photos assets may still need an async fetch; each URL is attempted once, never in a loop.
    private func loadMissingThumbnails(_ urls: Set<URL>) {
        let toFetch: [URL] = state.withLock { s in
            var fetch: [URL] = []
            for url in urls where !s.loadingURLs.contains(url) {
                if url.scheme == "applephotos" {
                    s.loadingURLs.insert(url)
                    fetch.append(url)
                } else {
                    s.failedURLs.insert(url)
                }
            }
            return fetch
        }
        guard !toFetch.isEmpty else { return }

        let cache = thumbnailCache
        Task.detached(priority: .utility) { [weak self] in
            var loaded = [URL]()
            var failed = [URL]()
            for url in toFetch {
                if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let id = comps.queryItems?.first(where: { $0.name == "id" })?.value,
                   let img = try? await ApplePhotosSource.shared.loadDisplayThumbnail(byIdentifier: id, maxPixelSize: 256) {
                    cache.setThumbnail(img, for: url)
                    loaded.append(url)
                } else {
                    failed.append(url)
                }
            }
            guard let self = self else { return }
            let failedURLs = failed
            let anyLoaded = !loaded.isEmpty
            self.state.withLock { s in
                for url in toFetch { s.loadingURLs.remove(url) }
                s.failedURLs.formUnion(failedURLs)
                if anyLoaded { s.thumbnailGeneration += 1 }
            }
            if anyLoaded {
                DispatchQueue.main.async { [onUpdate = self.onUpdate] in onUpdate() }
            }
        }
    }

    private static func drawUpright(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1.0, y: -1.0)
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }
}
