import Foundation
import CoreGraphics
import ImageIO
import os

/// Immutable pre-rasterized tile snippet representation for thread-safe concurrent evaluation
public struct PreparedTile: Sendable {
    public let tileIndex: Int
    public let targetBytes: [UInt8]
    public let maskBytes: [UInt8]
    public let totalWeight: Float
    public let edgeDescriptor: MosaicEdgeDescriptor
    public let meanR: Float
    public let meanG: Float
    public let meanB: Float
    public let gridX: Int
    public let gridY: Int
}

public final class MosaicEngine: @unchecked Sendable {
    public let shapeType: MosaicShapeType
    public let tilesAcross: Int
    public let tilesDown: Int
    public let maxReuse: Int
    public let minDistance: Int
    public var metric: MosaicColorMetric {
        didSet {
            if metric != oldValue {
                planarStore = nil
            }
        }
    }
    
    public private(set) var tiles: [MosaicTile] = []
    private var preparedTiles: [PreparedTile] = []
    public private(set) var planarStore: PlanarTileStore?
    public private(set) var mosaicSize: CGSize = .zero
    public private(set) var targetImage: CGImage?
    
    /// In-memory cache of tested source candidates (16x16 snippets + edge descriptors).
    /// Memory footprint is only ~1 KB per image (10 MB for 10,000 photos).
    /// Enables instantaneous (<10ms) single-tile recomputation.
    public private(set) var candidateStore: [String: SourceImageCandidate] = [:]
    private let candidateStoreLock = NSLock()
    
    /// O(1) tracking of image assignment counts to prevent expensive full-tile array scans
    private var candidateUsageCounts: [String: Int] = [:]
    /// O(K) spatial location tracking: maps candidate identifier to set of assigned tile indices
    private var candidateTileLocations: [String: Set<Int>] = [:]
    
    /// Run-control flags are written from the main thread and read from matching worker threads,
    /// so they live behind a lock instead of being plain stored properties.
    private let runFlags = OSAllocatedUnfairLock(initialState: (cancelled: false, paused: false))
    public var isCancelled: Bool {
        get { runFlags.withLock { $0.cancelled } }
        set { runFlags.withLock { $0.cancelled = newValue } }
    }
    public var isPaused: Bool {
        get { runFlags.withLock { $0.paused } }
        set { runFlags.withLock { $0.paused = newValue } }
    }
    public var edgeWeight: Float = 0.0 {
        didSet {
            if edgeWeight != oldValue {
                planarStore = nil
            }
        }
    }
    public var quadtreeMaxDepth: Int = 3
    public var quadtreeThreshold: Float = 0.15
    public var quadtreeBalanced: Bool = true
    public var quadtreeDetailAlpha: Float = 0.5
    public var quadtreeAlgorithm: MosaicQuadtreeAlgorithm = .juliaRange
    public var quadtreeMinTileDim: Float = 16.0
    
    /// Optional callback called on match updates (for live GUI rendering).
    public var onTileUpdated: ((_ tileIndex: Int) -> Void)?
    
    /// Width / height of the tiles. Every tile shares it: grid cells, quadtree splits (halving keeps
    /// the ratio) and whole-canvas quadtrees alike. Candidate photos are cropped to this ratio.
    public var tileAspect: CGFloat {
        guard let b = tiles.first?.geometry.bounds, b.width > 0, b.height > 0 else { return 1.0 }
        return b.width / b.height
    }
    
    /// Version of the candidate-thumbnail format. Bump it whenever candidate preparation changes so
    /// stale cached thumbnails are not reused.
    public static let candidateFormatVersion = 2
    
    /// Candidate cache variant for this engine's tile shape (see `SourceCandidateCache.storageKey`).
    public var candidateCacheVariant: String {
        "v\(Self.candidateFormatVersion)-a\(Int((tileAspect * 1000).rounded()))"
    }
    
    public init(
        shapeType: MosaicShapeType,
        tilesAcross: Int,
        tilesDown: Int,
        maxReuse: Int = 0,
        minDistance: Int = 0,
        metric: MosaicColorMetric = .riemersma,
        edgeWeight: Float = 0.0,
        quadtreeMaxDepth: Int = 3,
        quadtreeThreshold: Float = 0.15,
        quadtreeBalanced: Bool = true,
        quadtreeDetailAlpha: Float = 0.5,
        quadtreeAlgorithm: MosaicQuadtreeAlgorithm = .juliaRange,
        quadtreeMinTileDim: Float = 16.0
    ) {
        self.shapeType = shapeType
        self.tilesAcross = tilesAcross
        self.tilesDown = tilesDown
        self.maxReuse = maxReuse
        self.minDistance = minDistance
        self.metric = metric
        self.edgeWeight = edgeWeight
        self.quadtreeMaxDepth = quadtreeMaxDepth
        self.quadtreeThreshold = quadtreeThreshold
        self.quadtreeBalanced = quadtreeBalanced
        self.quadtreeDetailAlpha = quadtreeDetailAlpha
        self.quadtreeAlgorithm = quadtreeAlgorithm
        self.quadtreeMinTileDim = quadtreeMinTileDim
    }
    
    /// Loads the target image from a URL and prepares tile geometries, masks, and snippets.
    /// Downsamples images larger than maxDimension (default 2048) to avoid memory spikes and freezes.
    public func prepare(targetURL: URL, maxDimension: Int = 2048) throws {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(targetURL as CFURL, options as CFDictionary) else {
            throw NSError(domain: "MosaicEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to open target image: \(targetURL.path)"])
        }
        
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw NSError(domain: "MosaicEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to load target image: \(targetURL.path)"])
        }
        
        try prepare(with: img)
    }
    
    /// Normalizes any input CGImage (including 10-bit AVIF, HDR HEIC, IOSurface wrappers)
    /// into a standard 8-bit per channel sRGB in-memory raster CGImage.
    public static func normalizeToStandardSRGB(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = width * 4
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
    
    /// Prepares tile geometries, masks, and snippets using an in-memory CGImage.
    public func prepare(
        with image: CGImage,
        progressHandler: ((Double, String) -> Void)? = nil
    ) throws {
        let normalizedImage = Self.normalizeToStandardSRGB(image)
        self.targetImage = normalizedImage
        self.mosaicSize = CGSize(width: normalizedImage.width, height: normalizedImage.height)
        self.isCancelled = false
        self.isPaused = false
        
        progressHandler?(0.1, "Subdividing tile geometries...")
        
        // Generate tile shapes using battle-tested geometry formulas
        let geometries = MosaicShapes.generateShapes(
            for: shapeType,
            targetImage: normalizedImage,
            mosaicSize: mosaicSize,
            across: tilesAcross,
            down: tilesDown,
            maxDepth: quadtreeMaxDepth,
            detailThreshold: quadtreeThreshold,
            balanced: quadtreeBalanced,
            detailAlpha: quadtreeDetailAlpha,
            algorithm: quadtreeAlgorithm,
            minTileDim: quadtreeMinTileDim
        )
        
        progressHandler?(0.35, "Rasterizing masks and metrics for \(geometries.count) tiles in parallel...")
        
        // Build tile objects and extract thumbnails & masks concurrently across CPU cores
        let totalCount = geometries.count
        let mSize = self.mosaicSize
        let tileArray = geometries.map { MosaicTile(geometry: $0) }
        
        DispatchQueue.concurrentPerform(iterations: totalCount) { idx in
            autoreleasepool {
                let tile = tileArray[idx]
                tile.rasterizeMask(withResolution: 16)
                tile.extractTargetThumbnail(from: normalizedImage, mosaicSize: mSize)
            }
        }
        
        self.tiles = tileArray
        self.preparedTiles = tileArray.enumerated().map { (idx, tile) in
            PreparedTile(
                tileIndex: idx,
                targetBytes: tile.targetBuffer,
                maskBytes: tile.maskBuffer,
                totalWeight: tile.totalPixelWeight,
                edgeDescriptor: tile.edgeDescriptor,
                meanR: tile.meanR,
                meanG: tile.meanG,
                meanB: tile.meanB,
                gridX: tile.geometry.gridX,
                gridY: tile.geometry.gridY
            )
        }
        
        self.planarStore = PlanarTileStore(tiles: tileArray, metric: self.metric, edgeWeight: self.edgeWeight)
        progressHandler?(1.0, "Generated \(totalCount) tile shapes.")
    }
    
    /// Clears existing match results from all tiles without regenerating geometries.
    public func resetMatches() {
        for tile in tiles {
            tile.assignment = MosaicTile.Assignment()
        }
        candidateUsageCounts.removeAll(keepingCapacity: true)
        candidateTileLocations.removeAll(keepingCapacity: true)
        candidateStoreLock.lock()
        candidateStore.removeAll()
        candidateStoreLock.unlock()
    }
    
    /// Evaluates a batch of candidate images concurrently across all CPU cores.
    /// Returns true if any tile was updated with a new best match.
    @discardableResult
    public func testCandidatesBatch(_ candidates: [SourceImageCandidate]) -> Bool {
        if isCancelled || candidates.isEmpty { return false }
        
        for cand in candidates {
            registerCandidate(cand)
        }
        
        if self.preparedTiles.isEmpty && !self.tiles.isEmpty {
            self.preparedTiles = self.tiles.enumerated().map { (idx, tile) in
                PreparedTile(
                    tileIndex: idx,
                    targetBytes: tile.targetBuffer,
                    maskBytes: tile.maskBuffer,
                    totalWeight: tile.totalPixelWeight,
                    edgeDescriptor: tile.edgeDescriptor,
                    meanR: tile.meanR,
                    meanG: tile.meanG,
                    meanB: tile.meanB,
                    gridX: tile.geometry.gridX,
                    gridY: tile.geometry.gridY
                )
            }
        }
        
        if self.planarStore == nil && !self.tiles.isEmpty {
            self.planarStore = PlanarTileStore(tiles: self.tiles, metric: self.metric, edgeWeight: self.edgeWeight)
        }
        guard let store = self.planarStore else { return false }
        
        let keepTopK = (maxReuse > 0 || minDistance > 0) ? 8 : 1
        let currentBestScores = tiles.map { $0.bestScore }
        
        let simdTiles = FastTileMatcher.match(
            store: store,
            candidates: candidates,
            metric: self.metric,
            edgeWeight: self.edgeWeight,
            currentBestScores: currentBestScores,
            keepTopK: keepTopK
        )
        
        struct CandidateMatch {
            let tileIndex: Int
            let candidateIndex: Int
            let score: Float
        }
        
        var allMatches: [CandidateMatch] = []
        for (tIdx, results) in simdTiles.enumerated() {
            for res in results {
                allMatches.append(CandidateMatch(tileIndex: tIdx, candidateIndex: Int(res.candidateIndex), score: res.score))
            }
        }
        
        if allMatches.isEmpty { return false }
        
        // Sort candidate matches best first (lowest score = best)
        allMatches.sort { $0.score < $1.score }
        
        var anyUpdated = false
        var winnerURLs: Set<URL> = []
        
        for match in allMatches {
            let tile = tiles[match.tileIndex]
            if match.score >= tile.bestScore {
                continue // Already improved by an earlier match in this batch
            }
            
            let cand = candidates[match.candidateIndex]
            
            if !placementAllowed(cand.identifier, at: match.tileIndex) { continue }
            
            assign(tileIndex: match.tileIndex, identifier: cand.identifier, url: cand.url, score: match.score)
            winnerURLs.insert(cand.url)
            anyUpdated = true
            onTileUpdated?(match.tileIndex)
        }
        
        if anyUpdated && !winnerURLs.isEmpty {
            let urlsToPreheat = Array(winnerURLs)
            Task.detached(priority: .utility) {
                for url in urlsToPreheat {
                    MosaicThumbnailCache.shared.preheatThumbnail(for: url, maxPixelSize: 256)
                }
            }
        }
        
        return anyUpdated
    }
    
    // MARK: - Assignment bookkeeping
    
    /// The single place a tile's match changes, keeping the reuse counts and placement index used by
    /// `maxReuse` / `minDistance` in sync with the tiles.
    private func assign(tileIndex: Int, identifier: String, url: URL, score: Float) {
        let tile = tiles[tileIndex]
        if let oldID = tile.bestImageIdentifier {
            removeUsage(of: oldID, at: tileIndex)
        }
        tile.assignment = MosaicTile.Assignment(score: score, identifier: identifier, url: url)
        candidateUsageCounts[identifier, default: 0] += 1
        candidateTileLocations[identifier, default: []].insert(tileIndex)
    }
    
    private func removeUsage(of identifier: String, at tileIndex: Int) {
        guard candidateTileLocations[identifier]?.remove(tileIndex) != nil else { return }
        let remaining = (candidateUsageCounts[identifier] ?? 1) - 1
        if remaining > 0 {
            candidateUsageCounts[identifier] = remaining
        } else {
            candidateUsageCounts.removeValue(forKey: identifier)
            candidateTileLocations.removeValue(forKey: identifier)
        }
    }
    
    /// Recomputes the reuse index from the tiles. Call after setting matches directly on tiles
    /// (for example when restoring a saved project).
    public func rebuildAssignmentIndex() {
        candidateUsageCounts.removeAll(keepingCapacity: true)
        candidateTileLocations.removeAll(keepingCapacity: true)
        for (index, tile) in tiles.enumerated() {
            guard let id = tile.bestImageIdentifier else { continue }
            candidateUsageCounts[id, default: 0] += 1
            candidateTileLocations[id, default: []].insert(index)
        }
    }
    
    /// Whether placing `identifier` on `tileIndex` respects `maxReuse` and `minDistance`,
    /// ignoring the tile's own current match.
    private func placementAllowed(_ identifier: String, at tileIndex: Int) -> Bool {
        let others = (candidateTileLocations[identifier] ?? []).subtracting([tileIndex])
        if maxReuse > 0 && others.count >= maxReuse { return false }
        if minDistance > 0 {
            let g = tiles[tileIndex].geometry
            let minDistSq = minDistance * minDistance
            for other in others {
                let o = tiles[other].geometry
                let dx = o.gridX - g.gridX
                let dy = o.gridY - g.gridY
                if dx * dx + dy * dy < minDistSq { return false }
            }
        }
        return true
    }
    
    /// Processes an image candidate and tests it against all tiles. Returns true if any tile was updated.
    @discardableResult
    public func testCandidate(_ candidate: SourceImageCandidate) -> Bool {
        return testCandidatesBatch([candidate])
    }
    
    public func registerCandidate(_ candidate: SourceImageCandidate) {
        candidateStoreLock.lock()
        defer { candidateStoreLock.unlock() }
        #if os(iOS)
        if candidateStore.count >= 15_000 && candidateStore[candidate.identifier] == nil {
            return
        }
        #endif
        candidateStore[candidate.identifier] = candidate
    }
    
    public func clearCandidateStore() {
        candidateStoreLock.lock()
        candidateStore.removeAll()
        candidateStoreLock.unlock()
    }
    
    private func getCachedCandidates() -> [SourceImageCandidate] {
        candidateStoreLock.lock()
        defer { candidateStoreLock.unlock() }
        return Array(candidateStore.values)
    }
    
    private func isCandidateCached(path: String) -> Bool {
        candidateStoreLock.lock()
        defer { candidateStoreLock.unlock() }
        return candidateStore[path] != nil
    }
    
    /// The planar tile store for the current metric and edge weight, built on demand.
    private func currentStore() -> PlanarTileStore? {
        if planarStore == nil && !tiles.isEmpty {
            planarStore = PlanarTileStore(tiles: tiles, metric: metric, edgeWeight: edgeWeight)
        }
        return planarStore
    }
    
    /// Finds the best alternative photo for one tile among the candidates seen so far, skipping
    /// `excludedIdentifiers` and anything `maxReuse` / `minDistance` forbid. If none qualifies, the
    /// photos in `candidateURLs` that were never loaded are loaded and tried as well.
    public func findSubstitute(
        for tile: MosaicTile,
        candidateURLs: [URL],
        excludedIdentifiers: Set<String>
    ) async -> (url: URL, score: Float)? {
        let tileIndex = tile.geometry.tileIndex
        guard let store = currentStore(), tileIndex < store.tileCount else { return nil }
        let aspect = self.tileAspect
        
        func eligible(_ cands: [SourceImageCandidate]) -> [SourceImageCandidate] {
            cands.filter { !excludedIdentifiers.contains($0.identifier) && placementAllowed($0.identifier, at: tileIndex) }
        }
        func best(of cands: [SourceImageCandidate]) -> (SourceImageCandidate, Float)? {
            let scores = FastTileMatcher.scores(store: store, tile: tileIndex, candidates: cands, metric: metric)
            return zip(cands, scores).min { $0.1 < $1.1 }
        }
        
        // 1. Candidates already decoded during matching (fast, in memory).
        var winner = best(of: eligible(getCachedCandidates()))
        
        // 2. Nothing usable yet: decode the photos that were never loaded, then try those.
        if winner == nil {
            func identifierForURL(_ url: URL) -> String {
                if url.scheme == "applephotos",
                   let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let id = comps.queryItems?.first(where: { $0.name == "id" })?.value {
                    return id
                }
                return url.path
            }
            let variant = self.candidateCacheVariant
            let missingURLs = candidateURLs.filter { !isCandidateCached(path: identifierForURL($0)) }
            if !missingURLs.isEmpty {
                let loader = ImageLoader()
                let concurrency = max(16, ProcessInfo.processInfo.activeProcessorCount * 4)
                var loaded: [SourceImageCandidate] = []
                await withTaskGroup(of: SourceImageCandidate?.self) { group in
                    var submitted = 0
                    for url in missingURLs {
                        if submitted >= concurrency, let cand = await group.next() ?? nil {
                            loaded.append(cand)
                        }
                        group.addTask {
                            if url.scheme == "applephotos" {
                                let id = identifierForURL(url)
                                if let cached = SourceCandidateCache.shared.get(identifier: id, modTime: 0, fileSize: 0, variant: variant) {
                                    return cached
                                }
                                let item = MosaicCandidateItem(id: id, displayName: id, sourceProviderID: "apple-photos", originalURL: nil)
                                guard let thumbData = try? await ApplePhotosSource.shared.loadCandidateThumbnail(for: item, tileAspect: aspect) else { return nil }
                                return SourceImageCandidate(identifier: id, url: url, thumbnailPixels: thumbData)
                            } else {
                                guard let thumbData = loader.loadThumbnail(from: url, targetSize: 16, tileAspect: aspect) else { return nil }
                                return SourceImageCandidate(identifier: url.path, url: url, thumbnailPixels: thumbData)
                            }
                        }
                        submitted += 1
                    }
                    for await cand in group {
                        if let cand = cand { loaded.append(cand) }
                    }
                }
                loaded.forEach(registerCandidate)
                winner = best(of: eligible(loaded))
            }
        }
        
        guard let (cand, score) = winner else { return nil }
        assign(tileIndex: tileIndex, identifier: cand.identifier, url: cand.url, score: score)
        MosaicThumbnailCache.shared.preheatThumbnail(for: cand.url, maxPixelSize: 256)
        onTileUpdated?(tileIndex)
        return (cand.url, score)
    }
    
    /// Manually assigns an arbitrary image file to a tile and returns its match score.
    /// A manual choice deliberately ignores `maxReuse` / `minDistance`, but still counts toward them.
    public func manuallyAssignImage(from url: URL, to tile: MosaicTile) -> Float? {
        let tileIndex = tile.geometry.tileIndex
        guard let store = currentStore(), tileIndex < store.tileCount,
              let thumbData = ImageLoader().loadThumbnail(from: url, targetSize: 16, tileAspect: tileAspect) else {
            return nil
        }
        let cand = SourceImageCandidate(identifier: url.path, url: url, thumbnailPixels: thumbData)
        guard let score = FastTileMatcher.scores(store: store, tile: tileIndex, candidates: [cand], metric: metric).first else {
            return nil
        }
        assign(tileIndex: tileIndex, identifier: cand.identifier, url: url, score: score)
        MosaicThumbnailCache.shared.preheatThumbnail(for: url, maxPixelSize: 256)
        onTileUpdated?(tileIndex)
        return score
    }
}
