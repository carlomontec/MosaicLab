import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CoreGraphics
import ImageIO
import Photos
import UserNotifications
import MosaicLabKit
import UniformTypeIdentifiers

public enum SidebarMode: String, CaseIterable, Sendable {
    case simple
    case advanced
}

public enum SimpleDetailLevel: String, CaseIterable, Sendable {
    case coarse = "Coarse"
    case balanced = "Balanced"
    case fine = "Fine"
}

public enum SimpleOutlineStyle: String, CaseIterable, Sendable {
    case off = "Off"
    case dark = "Dark"
    case white = "White"
}

public enum ImageSourceMode: String, CaseIterable, Identifiable {
    case localFolders = "Local Folders"
    case applePhotos = "Apple Photos"
    
    public var id: String { rawValue }
    public var iconName: String {
        switch self {
        case .localFolders: return "folder"
        case .applePhotos: return "photo.stack"
        }
    }
}

@MainActor
public final class MosaicViewModel: ObservableObject {
    // MARK: - Target Image State
    @Published public var targetImageURL: URL?
    @Published public var targetCGImage: CGImage?
    #if os(macOS)
    @Published public var targetNSImage: NSImage?
    #endif
    @Published public var targetResolutionText: String = "No image loaded"
    
    public var targetSwiftUIImage: Image? {
        guard let cg = targetCGImage else { return nil }
        #if os(macOS)
        return Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
        #else
        return Image(decorative: cg, scale: 1.0, orientation: .up)
        #endif
    }
    
    // Platform file picker & sheet presentation flags for iOS / iPadOS
    @Published public var isFolderPickerPresented: Bool = false
    @Published public var isTargetFileImporterPresented: Bool = false
    @Published public var isProjectImporterPresented: Bool = false
    @Published public var isProjectExporterPresented: Bool = false
    @Published public var pendingProjectDocument: MosaicProjectFileDocument?
    @Published public var pendingProjectDefaultFilename: String = "Mosaic"
    @Published public var isControlsSheetPresented: Bool = false
    private var pendingProjectTempURL: URL?
    private var pendingSaveCompletion: ((Bool) -> Void)?
    
    // MARK: - Settings State
    private let sidebarModeKey = "mosaiclab_sidebar_mode"
    private var isApplyingPreset: Bool = false
    
    @Published public var sidebarMode: SidebarMode = .simple {
        didSet {
            UserDefaults.standard.set(sidebarMode.rawValue, forKey: sidebarModeKey)
        }
    }
    @Published public var simpleDetailLevel: SimpleDetailLevel = .balanced
    
    @Published public var shapeType: MosaicShapeType = .rectangular {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if shapeType != oldValue {
                if shapeType == .quadtree && tilesAcross > 20 {
                    tilesAcross = 12
                    if let img = targetCGImage {
                        tilesDown = max(2, Int(round(Double(tilesAcross) * Double(img.height) / Double(img.width))))
                    } else {
                        tilesDown = 8
                    }
                }
                prepareTiles()
            }
        }
    }
    @Published public var tilesAcross: Int = 30 {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if tilesAcross != oldValue { prepareTiles() }
        }
    }
    @Published public var tilesDown: Int = 20 {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if tilesDown != oldValue { prepareTiles() }
        }
    }
    @Published public var strokeWidth: Double = 0.5 {
        didSet { canvasVersion += 1 }
    }
    @Published public var strokeColor: String = "black" {
        didSet { canvasVersion += 1 }
    }
    /// Whether tile outlines are drawn on the canvas. Purely a viewing aid: it never changes
    /// the outline style, the matching, or what gets exported.
    @Published public var showTileOutlines: Bool = true {
        didSet { canvasVersion += 1 }
    }
    /// Whether the exported image includes tile outlines. Chosen in the export sheet, where it
    /// starts out matching what the canvas currently shows.
    @Published public var exportIncludesOutlines: Bool = true
    
    /// Outline width actually drawn on the canvas.
    public var canvasStrokeWidth: Double { showTileOutlines ? strokeWidth : 0 }
    @Published public var maxReuse: Int = 0
    @Published public var minDistance: Int = 2
    @Published public var colorMetric: MosaicColorMetric = .riemersma {
        didSet {
            engine?.metric = colorMetric
            canvasVersion += 1
        }
    }
    
    // Blend with Original (0.0 = 100% Mosaic, 1.0 = 100% Original Photo)
    @Published public var blendOpacity: Double = 0.0
    
    // Reinhard Perceptual Color Transfer (0.0 = untouched photos, 1.0 = full statistical color transfer)
    @Published public var colorTransferStrength: Double = 0.0
    @Published public var showingColorTransferInfo: Bool = false
    
    // Edge-Aware / Directional Matching (0.0 = color only, 1.0 = maximum edge orientation alignment)
    @Published public var edgeWeight: Double = 0.0 {
        didSet {
            engine?.edgeWeight = Float(edgeWeight)
        }
    }
    @Published public var showingEdgeMatchingInfo: Bool = false
    
    // Adaptive Multi-Resolution Quadtree Tiling
    @Published public var quadtreeMaxDepth: Int = 3 {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if quadtreeMaxDepth != oldValue && shapeType == .quadtree { prepareTiles() }
        }
    }
    @Published public var quadtreeThreshold: Double = 0.08 {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if quadtreeThreshold != oldValue && shapeType == .quadtree { prepareTiles() }
        }
    }
    @Published public var quadtreeBalanced: Bool = true {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if quadtreeBalanced != oldValue && shapeType == .quadtree { prepareTiles() }
        }
    }
    @Published public var quadtreeDetailAlpha: Double = 0.5 {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if quadtreeDetailAlpha != oldValue && shapeType == .quadtree { prepareTiles() }
        }
    }
    @Published public var quadtreeAlgorithm: String = "adaptive" {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if quadtreeAlgorithm != oldValue && shapeType == .quadtree { prepareTiles() }
        }
    }
    @Published public var quadtreeMinTileDim: Double = 16.0 {
        didSet {
            guard !isLoadingProject, !isApplyingPreset else { return }
            if quadtreeMinTileDim != oldValue && shapeType == .quadtree { prepareTiles() }
        }
    }
    @Published public var showingQuadtreeInfo: Bool = false
    @Published public var quadtreeSizeSummary: String = ""
    
    // MARK: - Image Sources State
    #if os(macOS)
    @Published public var useApplePhotos: Bool = false {
        didSet {
            if useApplePhotos != oldValue {
                if useApplePhotos && !isPhotosAuthorized {
                    requestPhotosAccess()
                } else {
                    if useApplePhotos && applePhotosCandidateItems.isEmpty {
                        loadApplePhotosCandidates()
                    } else {
                        recomputeCombinedCandidates()
                    }
                }
            }
        }
    }
    @Published public var useLocalFolders: Bool = true {
        didSet {
            if useLocalFolders != oldValue {
                recomputeCombinedCandidates()
            }
        }
    }
    #else
    @Published public var useApplePhotos: Bool = true {
        didSet {
            if useApplePhotos != oldValue {
                if useApplePhotos && !isPhotosAuthorized {
                    requestPhotosAccess()
                } else {
                    if useApplePhotos && applePhotosCandidateItems.isEmpty {
                        loadApplePhotosCandidates()
                    } else {
                        recomputeCombinedCandidates()
                    }
                }
            }
        }
    }
    @Published public var useLocalFolders: Bool = false {
        didSet {
            if useLocalFolders != oldValue {
                recomputeCombinedCandidates()
            }
        }
    }
    #endif
    
    @Published public var sourceFolders: [URL] = []
    @Published public var localCandidateItems: [MosaicCandidateItem] = []
    @Published public var applePhotosCandidateItems: [MosaicCandidateItem] = []
    @Published public var candidateItems: [MosaicCandidateItem] = []
    @Published public var foundImageURLs: [URL] = []
    @Published public var heicCount: Int = 0
    @Published public var formatBreakdownText: String = ""
    
    // Apple Photos State
    @Published public var photosAuthStatus: PHAuthorizationStatus = .notDetermined
    @Published public var availableAlbums: [MosaicAlbumItem] = []
    @Published public var selectedAlbumID: String = "all" {
        didSet {
            if selectedAlbumID != oldValue && useApplePhotos {
                loadApplePhotosCandidates()
            }
        }
    }
    @Published public var isLoadingPhotos: Bool = false
    
    // MARK: - Execution & Matching State
    @Published public var engine: MosaicEngine?
    @Published public var isRunning: Bool = false
    @Published public var isPaused: Bool = false
    /// True between pressing Stop and the matching task actually finishing its in-flight chunk.
    @Published public var isStopping: Bool = false
    @Published public var processedImagesCount: Int = 0
    @Published public var totalImagesCount: Int = 0
    @Published public var matchedTilesCount: Int = 0
    @Published public var totalTilesCount: Int = 0
    @Published public var averageScore: Float = 1.0
    #if os(macOS)
    @Published public var statusMessage: String = "Drag an image to begin"
    #else
    @Published public var statusMessage: String = "Pick a target image to begin"
    #endif
    
    // Canvas Redraw Trigger
    @Published public var canvasVersion: Int = 0
    
    // Selected Tile for Inspection Popover
    @Published public var selectedTile: MosaicTile?
    @Published public var isFindingSubstitute: Bool = false
    private var tileExcludedIdentifiers: [Int: Set<String>] = [:]
    
    @Published public var isExportSheetPresented: Bool = false
    @Published public var isAboutPresented: Bool = false
    
    // Layout Change Warning & Confirmation
    @Published public var showingLayoutChangeWarning: Bool = false
    @Published public var pendingLayoutDescription: String = ""
    public var pendingLayoutAction: (() -> Void)?
    
    // Project Disk Safety
    @Published public var hasDiscardedMatchesFromSavedFile: Bool = false
    @Published public var showingOverwriteSavedWarning: Bool = false
    @Published public var hasUnsavedChanges: Bool = false {
        didSet {
            #if os(macOS)
            NSApplication.shared.windows.first?.isDocumentEdited = hasUnsavedChanges
            #endif
        }
    }
    @Published public var showingUnsavedChangesAlert: Bool = false
    private var pendingUnsavedAction: (() -> Void)?
    
    // Recent Projects
    @Published public var recentProjectURLs: [URL] = []
    private let recentProjectsKey = "mosaiclab_recent_projects"
    private let recentProjectBookmarksKey = "mosaiclab_recent_project_bookmarks"
    
    // Memory Estimation
    @Published public var estimatedRAMText: String = "0 MB"
    @Published public var isMemorySafe: Bool = true
    
    // Two-Tier Candidate Cache Statistics
    @Published public var ramCacheSizeText: String = "0 KB"
    @Published public var ramCachePhotosCount: Int = 0
    @Published public var diskCacheSizeText: String = "0 KB"
    @Published public var diskCachePhotosCount: Int = 0
    @Published public var isSettingsPresented: Bool = false
    @Published public var maxDiskBytesLimit: Int = Int(SourceCandidateCache.shared.maxDiskBytes) {
        didSet {
            SourceCandidateCache.shared.maxDiskBytes = Int64(maxDiskBytesLimit)
        }
    }
    @Published public var showingClearDiskConfirm: Bool = false
    @Published public var showingClearRAMConfirm: Bool = false
    
    /// Reads cache sizes off the main thread: the SQLite count waits on the same lock the matching
    /// run holds during batch transactions, and sizing the thumbnail cache walks its whole directory.
    public func updateCacheStatistics() {
        Task.detached(priority: .utility) { [weak self] in
            let ramCount = SourceCandidateCache.shared.ramPhotoCount
            let ramBytes = SourceCandidateCache.shared.ramSizeBytes
            let diskCount = SourceCandidateCache.shared.diskPhotoCount
            let diskBytes = SourceCandidateCache.shared.diskSizeBytes + MosaicThumbnailCache.shared.diskSizeBytes
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.ramCachePhotosCount = ramCount
                self.ramCacheSizeText = ByteCountFormatter.string(fromByteCount: ramBytes, countStyle: .file)
                self.diskCachePhotosCount = diskCount
                self.diskCacheSizeText = ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file)
            }
        }
    }
    
    /// Runs a cache-clearing operation in the background, then refreshes statistics and the canvas.
    private func performCacheMaintenance(status: String, _ work: @escaping @Sendable () -> Void) {
        guard !isRunning else {
            statusMessage = "Stop matching before clearing caches."
            return
        }
        statusMessage = "Clearing cache..."
        Task.detached(priority: .userInitiated) { [weak self] in
            work()
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.statusMessage = status
                self.canvasVersion += 1
                self.updateCacheStatistics()
            }
        }
    }
    
    public func clearRAMCache() {
        performCacheMaintenance(status: "RAM cache cleared.") {
            SourceCandidateCache.shared.clearRAM()
            MosaicThumbnailCache.shared.clear()
            ApplePhotosSource.shared.clearCache()
        }
    }
    
    public func clearDiskCache() {
        performCacheMaintenance(status: "Disk cache purged.") {
            SourceCandidateCache.shared.clearDisk()
            MosaicThumbnailCache.shared.clearDisk()
        }
    }
    
    public func clearAllCaches() {
        performCacheMaintenance(status: "All caches cleared.") {
            SourceCandidateCache.shared.clearAll()
            MosaicThumbnailCache.shared.clear()
            MosaicThumbnailCache.shared.clearDisk()
            ApplePhotosSource.shared.clearCache()
        }
    }
    
    public func handleMemoryWarning() {
        MosaicThumbnailCache.shared.clear()
        ApplePhotosSource.shared.clearCache()
        SourceCandidateCache.shared.clearRAM()
        if !isRunning {
            engine?.clearCandidateStore()
        }
        updateCacheStatistics()
    }
    
    // Canvas interaction state
    @Published public var zoomScale: CGFloat = 1.0
    @Published public var panOffset: CGSize = .zero
    @Published public var dragBaseOffset: CGSize = .zero
    
    // Drag & drop highlight state
    @Published public var isTargetDropTargeted: Bool = false
    @Published public var isSourcesDropTargeted: Bool = false
    @Published public var isCanvasDropTargeted: Bool = false
    
    // Export Sheet state
    @Published public var exportPreset: Int = 3000
    @Published public var exportCustomWidth: Int = 3000
    @Published public var exportIsCustom: Bool = false
    @Published public var exportFormat: String = "HEIC"
    @Published public var isExporting: Bool = false
    @Published public var exportProgress: Double = 0.0
    @Published public var exportErrorMessage: String?
    @Published public var exportedTempFileURL: URL?
    @Published public var isSavingToPhotos: Bool = false
    @Published public var savedToPhotosSuccess: Bool = false
    private var exportTask: Task<Void, Never>?
    #if os(iOS)
    private var matchingBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var exportBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif
    @Published public var isLoadingProject: Bool = false
    @Published public var loadingProjectName: String = ""
    @Published public var projectLoadingLogs: [String] = []
    @Published public var projectLoadingProgress: Double = 0.0
    
    private var matchingTask: Task<Void, Never>?
    /// Incremented for every run (and whenever a run is abandoned) so a finishing task can tell
    /// whether it still owns the UI state, or was superseded by Stop/New/Open.
    private var matchingRunID: Int = 0
    private var tilePrepTask: Task<Void, Never>?
    private var sourcesScanTask: Task<Void, Never>?
    private let loader = ImageLoader()
    
    @MainActor
    public func appendLoadingLog(_ message: String, progress: Double? = nil) {
        projectLoadingLogs.append(message)
        if let progress = progress {
            projectLoadingProgress = progress
        }
        statusMessage = message
    }
    
    public init() {
        self.photosAuthStatus = ApplePhotosSource.authorizationStatus()
        if self.photosAuthStatus == .authorized || self.photosAuthStatus == .limited {
            self.availableAlbums = ApplePhotosSource.shared.fetchAvailableAlbums()
        }
        if let saved = UserDefaults.standard.string(forKey: sidebarModeKey),
           let mode = SidebarMode(rawValue: saved) {
            self.sidebarMode = mode
        }
        if self.sidebarMode == .simple {
            applySimplePreset(detailLevel: .balanced, triggerPrepare: false)
            self.simpleOutlineStyle = .dark
        }
        loadRecentProjects()
        updateCacheStatistics()
        #if !os(macOS)
        if useApplePhotos && isPhotosAuthorized {
            loadApplePhotosCandidates()
        }
        #endif
    }
    
    // MARK: - Simple Mode Presets
    public var simpleOutlineStyle: SimpleOutlineStyle {
        get {
            guard showTileOutlines && strokeWidth > 0.01 else { return .off }
            return (strokeColor == "white") ? .white : .dark
        }
        set {
            switch newValue {
            case .off:
                strokeWidth = 0.0
                showTileOutlines = false
                exportIncludesOutlines = false
            case .dark:
                strokeWidth = 0.5
                strokeColor = "black"
                showTileOutlines = true
                exportIncludesOutlines = true
            case .white:
                strokeWidth = 0.5
                strokeColor = "white"
                showTileOutlines = true
                exportIncludesOutlines = true
            }
        }
    }
    
    public func setSidebarMode(_ mode: SidebarMode) {
        guard sidebarMode != mode else { return }
        sidebarMode = mode
        if mode == .simple && matchedTilesCount == 0 {
            applySimplePreset(detailLevel: simpleDetailLevel, triggerPrepare: targetCGImage != nil)
        }
    }
    
    public func applySimplePreset(detailLevel: SimpleDetailLevel, triggerPrepare: Bool = true) {
        isApplyingPreset = true
        simpleDetailLevel = detailLevel
        
        shapeType = .quadtree
        quadtreeAlgorithm = "adaptive"
        quadtreeBalanced = true
        quadtreeMinTileDim = 12.0
        
        switch detailLevel {
        case .coarse:
            tilesAcross = 10
            tilesDown = 8
            quadtreeMaxDepth = 2
            quadtreeThreshold = 0.14
        case .balanced:
            tilesAcross = 16
            tilesDown = 10
            quadtreeMaxDepth = 3
            quadtreeThreshold = 0.18
        case .fine:
            tilesAcross = 20
            tilesDown = 14
            quadtreeMaxDepth = 4
            quadtreeThreshold = 0.28
        }
        
        edgeWeight = 0.25
        colorTransferStrength = 0.15
        maxReuse = 4
        minDistance = 4
        exportPreset = 3000
        exportIsCustom = false
        exportFormat = MosaicExportFormat.heic.isSupported
            ? MosaicExportFormat.heic.rawValue
            : MosaicExportFormat.png.rawValue
        
        isApplyingPreset = false
        
        if triggerPrepare && targetCGImage != nil {
            prepareTiles()
        }
    }
    
    // MARK: - Recent Projects
    private func loadRecentProjects() {
        let paths = UserDefaults.standard.stringArray(forKey: recentProjectsKey) ?? []
        let bookmarks = UserDefaults.standard.dictionary(forKey: recentProjectBookmarksKey) as? [String: Data] ?? [:]
        var valid: [URL] = []
        for path in paths {
            if let data = bookmarks[path],
               let resolved = SecurityScopedAccessManager.shared.resolveBookmark(data) {
                let accessed = SecurityScopedAccessManager.shared.startAccessing(resolved.url)
                let exists = FileManager.default.fileExists(atPath: resolved.url.path)
                if accessed {
                    SecurityScopedAccessManager.shared.stopAccessing(resolved.url)
                }
                if exists {
                    valid.append(resolved.url)
                }
            } else {
                let url = URL(fileURLWithPath: path)
                if FileManager.default.fileExists(atPath: url.path) {
                    valid.append(url)
                }
            }
            if valid.count >= 10 { break }
        }
        self.recentProjectURLs = valid
    }
    
    public func recordRecentProject(_ url: URL) {
        let standardized = url.standardizedFileURL
        var updated = recentProjectURLs.filter { $0.standardizedFileURL.path != standardized.path }
        updated.insert(standardized, at: 0)
        if updated.count > 10 {
            updated = Array(updated.prefix(10))
        }
        recentProjectURLs = updated
        let paths = updated.map { $0.path }
        UserDefaults.standard.set(paths, forKey: recentProjectsKey)
        
        var bookmarks = UserDefaults.standard.dictionary(forKey: recentProjectBookmarksKey) as? [String: Data] ?? [:]
        if let bookmark = SecurityScopedAccessManager.shared.createBookmark(for: standardized, readOnly: false) {
            bookmarks[standardized.path] = bookmark
        }
        let allowed = Set(paths)
        bookmarks = bookmarks.filter { allowed.contains($0.key) }
        UserDefaults.standard.set(bookmarks, forKey: recentProjectBookmarksKey)
        
        #if os(macOS)
        NSDocumentController.shared.noteNewRecentDocumentURL(standardized)
        #endif
    }
    
    public func clearRecentProjects() {
        recentProjectURLs = []
        UserDefaults.standard.removeObject(forKey: recentProjectsKey)
        UserDefaults.standard.removeObject(forKey: recentProjectBookmarksKey)
        #if os(macOS)
        NSDocumentController.shared.clearRecentDocuments(nil)
        #endif
    }
    
    // MARK: - Canvas Zoom Helpers
    public func zoomIn() {
        zoomScale = min(4.0, zoomScale + 0.25)
    }
    
    public func zoomOut() {
        zoomScale = max(0.25, zoomScale - 0.25)
    }
    
    public func zoomToFit() {
        zoomScale = 1.0
        panOffset = .zero
        dragBaseOffset = .zero
    }
    
    public var canStart: Bool {
        return targetCGImage != nil && !foundImageURLs.isEmpty && !isRunning
    }
    
    public var hasCompletedTiles: Bool {
        return matchedTilesCount > 0
    }
    
    // MARK: - Target Image Handling
    public nonisolated static func readSecurityScopedFileData(from url: URL) throws -> Data {
        let accessed = SecurityScopedAccessManager.shared.startAccessing(url)
        defer {
            if accessed {
                SecurityScopedAccessManager.shared.stopAccessing(url)
            }
        }
        var coordError: NSError?
        var readData: Data?
        var readError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordinatedURL in
            do {
                readData = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }
        if let err = readError ?? coordError {
            throw err
        }
        return readData ?? Data()
    }
    
    private nonisolated static func persistImportedImageData(
        _ data: Data,
        suggestedFilename: String,
        subdirectory: String,
        keepRecentCount: Int = 10
    ) throws -> URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = appSupport.appendingPathComponent("MosaicLab/\(subdirectory)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        
        let sanitized = suggestedFilename.replacingOccurrences(of: "/", with: "_")
        let filename = "\(UUID().uuidString)_\(sanitized.isEmpty ? "image.jpg" : sanitized)"
        let destURL = dir.appendingPathComponent(filename)
        try data.write(to: destURL, options: .atomic)
        
        if let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ), files.count > keepRecentCount {
            let sorted = files.sorted { a, b in
                let dA = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let dB = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return dA > dB
            }
            for oldURL in sorted.dropFirst(keepRecentCount) {
                try? fm.removeItem(at: oldURL)
            }
        }
        return destURL
    }
    
    public func setTargetImage(data: Data, suggestedFilename: String = "target.jpg") {
        guard !isExporting else { return }
        statusMessage = "Importing \(suggestedFilename)..."
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let savedURL = try Self.persistImportedImageData(
                    data,
                    suggestedFilename: suggestedFilename,
                    subdirectory: "ImportedTargets"
                )
                await MainActor.run { [weak self] in
                    self?.setTargetImage(from: savedURL)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Failed to import target image: \(error.localizedDescription)"
                }
            }
        }
    }
    
    public func importTargetImageFromFiles(_ url: URL) {
        guard !isExporting else { return }
        statusMessage = "Importing \(url.lastPathComponent)..."
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let data = try Self.readSecurityScopedFileData(from: url)
                await MainActor.run { [weak self] in
                    self?.setTargetImage(data: data, suggestedFilename: url.lastPathComponent)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Could not open image: \(error.localizedDescription)"
                }
            }
        }
    }
    
    public func setTargetImage(from url: URL) {
        guard !isExporting else { return }
        SecurityScopedAccessManager.shared.startAccessing(url)
        self.statusMessage = "Loading \(url.lastPathComponent)..."
        
        Task.detached(priority: .userInitiated) { [weak self] in
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else {
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Could not open image: \(url.lastPathComponent)"
                }
                return
            }
            
            // Fast metadata read without full pixel decoding
            var origW: Int = 0
            var origH: Int = 0
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                origW = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                origH = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            }
            
            // Downsample large images to max 2048 px to avoid memory spikes and freezes
            let maxDim: Int = 2048
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            
            guard let rawCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Could not decode image: \(url.lastPathComponent)"
                }
                return
            }
            
            // Normalize image (including 10-bit AVIF, HDR HEIC, IOSurface) to standard 8-bit sRGB bitmap
            let cgImage = MosaicEngine.normalizeToStandardSRGB(rawCGImage)
            
            let loadedW = cgImage.width
            let loadedH = cgImage.height
            let resText: String
            if origW > maxDim || origH > maxDim {
                resText = "\(origW) × \(origH) px (optimized to \(loadedW) × \(loadedH))"
            } else {
                resText = "\(loadedW) × \(loadedH) px"
            }
            
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.targetImageURL = url
                self.targetCGImage = cgImage
                self.targetResolutionText = resText
                self.statusMessage = "Target image loaded (\(loadedW) × \(loadedH) px)."
                self.prepareTiles()
            }
        }
    }
    
    // MARK: - Tile Preparation
    public func prepareTiles() {
        guard !isExporting, !isLoadingProject, let cgImg = targetCGImage else { return }
        
        tilePrepTask?.cancel()
        self.tileExcludedIdentifiers.removeAll()
        
        let shape = self.shapeType
        let across = self.tilesAcross
        let down = self.tilesDown
        let reuse = self.maxReuse
        let minDist = self.minDistance
        let metric = self.colorMetric
        let edgeW = Float(self.edgeWeight)
        let qDepth = self.quadtreeMaxDepth
        let qThresh = Float(self.quadtreeThreshold)
        let qBalanced = self.quadtreeBalanced
        let qDetailAlpha = Float(self.quadtreeDetailAlpha)
        let qAlgo: MosaicQuadtreeAlgorithm = {
            switch self.quadtreeAlgorithm {
            case "colorRange": return .colorRange
            case "variance": return .variance
            case "wholeCanvas": return .wholeCanvas
            case "adaptive": return .adaptive
            default: return .juliaRange
            }
        }()
        let qMinTileDim = Float(self.quadtreeMinTileDim)
        
        tilePrepTask = Task.detached(priority: .userInitiated) { [weak self, cgImg] in
            let newEngine = MosaicEngine(
                shapeType: shape,
                tilesAcross: across,
                tilesDown: down,
                maxReuse: reuse,
                minDistance: minDist,
                metric: metric,
                edgeWeight: edgeW,
                quadtreeMaxDepth: qDepth,
                quadtreeThreshold: qThresh,
                quadtreeBalanced: qBalanced,
                quadtreeDetailAlpha: qDetailAlpha,
                quadtreeAlgorithm: qAlgo,
                quadtreeMinTileDim: qMinTileDim
            )
            
            do {
                try newEngine.prepare(with: cgImg)
                if Task.isCancelled { return }
                
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.engine = newEngine
                    self.totalTilesCount = newEngine.tiles.count
                    self.matchedTilesCount = 0
                    self.processedImagesCount = 0
                    self.averageScore = 1.0
                    self.canvasVersion += 1
                    
                    if shape == .quadtree && !newEngine.tiles.isEmpty {
                        let minW = newEngine.tiles.map { $0.geometry.bounds.width }.min() ?? 0
                        let minH = newEngine.tiles.map { $0.geometry.bounds.height }.min() ?? 0
                        let maxW = newEngine.tiles.map { $0.geometry.bounds.width }.max() ?? 0
                        let maxH = newEngine.tiles.map { $0.geometry.bounds.height }.max() ?? 0
                        self.quadtreeSizeSummary = "Tile sizes: \(Int(round(maxW)))×\(Int(round(maxH))) px down to \(Int(round(minW)))×\(Int(round(minH))) px"
                    } else {
                        self.quadtreeSizeSummary = ""
                    }
                    
                    self.statusMessage = "Ready: \(newEngine.tiles.count) tile shapes generated."
                    self.updateMemoryEstimate()
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Error generating tiles: \(error.localizedDescription)"
                }
            }
        }
    }
    
    // MARK: - Source Folder Handling
    public func addSourceFolder(_ url: URL) {
        SecurityScopedAccessManager.shared.startAccessing(url)
        if !sourceFolders.contains(url) {
            sourceFolders.append(url)
        }
        rescanSources()
    }
    
    public func removeSourceFolder(_ url: URL) {
        sourceFolders.removeAll { $0 == url }
        SecurityScopedAccessManager.shared.stopAccessing(url)
        rescanSources()
    }
    
    public func rescanSources() {
        sourcesScanTask?.cancel()
        let folders = self.sourceFolders
        sourcesScanTask = Task.detached(priority: .utility) { [weak self, folders] in
            var allItems: [MosaicCandidateItem] = []
            let localLoader = ImageLoader()
            for folder in folders {
                if Task.isCancelled { return }
                let found = localLoader.findImages(in: folder)
                for url in found {
                    allItems.append(MosaicCandidateItem(
                        id: url.path,
                        displayName: url.lastPathComponent,
                        sourceProviderID: "local",
                        originalURL: url
                    ))
                }
            }
            if Task.isCancelled { return }
            let finalItems = allItems
            let countHeic = finalItems.filter { 
                let ext = ($0.originalURL?.pathExtension ?? "").lowercased()
                return ext == "heic" || ext == "heif" || ext == "hif"
            }.count
            
            await MainActor.run { [weak self, finalItems] in
                guard let self = self else { return }
                self.localCandidateItems = finalItems
                self.heicCount = countHeic
                self.recomputeCombinedCandidates()
            }
        }
    }
    
    public func recomputeCombinedCandidates() {
        var combined: [MosaicCandidateItem] = []
        
        if useLocalFolders {
            combined.append(contentsOf: localCandidateItems)
        }
        if useApplePhotos && isPhotosAuthorized {
            combined.append(contentsOf: applePhotosCandidateItems)
        }
        
        self.candidateItems = combined
        self.foundImageURLs = combined.map { $0.canonicalURL }
        self.totalImagesCount = combined.count
        
        // Multi-format breakdown text
        if useLocalFolders && useApplePhotos && isPhotosAuthorized {
            self.formatBreakdownText = "\(applePhotosCandidateItems.count) Photos • \(localCandidateItems.count) Folder items (Total: \(combined.count))"
        } else if useApplePhotos && isPhotosAuthorized {
            let albumTitle = self.availableAlbums.first(where: { $0.id == self.selectedAlbumID })?.title ?? "Photos"
            self.formatBreakdownText = "\(applePhotosCandidateItems.count) photos in \(albumTitle)"
        } else if useLocalFolders {
            var counts: [String: Int] = [:]
            for item in localCandidateItems {
                let ext = (item.originalURL?.pathExtension ?? "").lowercased()
                switch ext {
                case "heic", "heif", "hif":
                    counts["HEIC/HIF", default: 0] += 1
                case "avif":
                    counts["AVIF", default: 0] += 1
                case "jpg", "jpeg":
                    counts["JPEG", default: 0] += 1
                case "png":
                    counts["PNG", default: 0] += 1
                case "tiff", "tif":
                    counts["TIFF", default: 0] += 1
                case "webp":
                    counts["WebP", default: 0] += 1
                case "gif":
                    counts["GIF", default: 0] += 1
                case "bmp":
                    counts["BMP", default: 0] += 1
                default:
                    if !ext.isEmpty {
                        counts[ext.uppercased(), default: 0] += 1
                    }
                }
            }
            let sorted = counts.filter { $0.value > 0 }.sorted { $0.value > $1.value }
            self.formatBreakdownText = sorted.map { "\($0.value) \($0.key)" }.joined(separator: " • ")
        } else {
            self.formatBreakdownText = "No active image sources selected"
        }
        
        updateMemoryEstimate()
        if targetCGImage != nil && !foundImageURLs.isEmpty {
            statusMessage = "Ready to start! Found \(foundImageURLs.count) photos in pool."
        }
    }
    
    private func updateMemoryEstimate() {
        let est = MemoryChecker.estimate(
            sourceImageCount: foundImageURLs.count,
            tileCount: totalTilesCount,
            outputWidth: 3000,
            outputHeight: 2000
        )
        self.estimatedRAMText = MemoryChecker.formatBytes(est.totalPeakBytes)
        self.isMemorySafe = est.isSafe
    }
    
    // MARK: - Image Source Providers Handling
    public var isPhotosAuthorized: Bool {
        return photosAuthStatus == .authorized || photosAuthStatus == .limited
    }
    
    public func refreshPhotosAuthorization() {
        self.photosAuthStatus = ApplePhotosSource.authorizationStatus()
        if isPhotosAuthorized {
            self.availableAlbums = ApplePhotosSource.shared.fetchAvailableAlbums()
            loadApplePhotosCandidates()
        } else {
            self.applePhotosCandidateItems = []
            recomputeCombinedCandidates()
        }
    }
    
    public func requestPhotosAccess() {
        Task { @MainActor in
            let status = await ApplePhotosSource.requestAuthorization()
            self.photosAuthStatus = status
            if self.isPhotosAuthorized {
                self.availableAlbums = ApplePhotosSource.shared.fetchAvailableAlbums()
                self.loadApplePhotosCandidates()
            } else {
                self.useApplePhotos = false
            }
        }
    }
    
    public func loadApplePhotosCandidates() {
        guard isPhotosAuthorized else { return }
        self.isLoadingPhotos = true
        self.statusMessage = "Loading Photos library..."
        
        ApplePhotosSource.shared.selectedAlbumID = selectedAlbumID
        
        Task { @MainActor in
            do {
                let items = try await ApplePhotosSource.shared.enumerateCandidates()
                self.applePhotosCandidateItems = items
                self.isLoadingPhotos = false
                self.recomputeCombinedCandidates()
            } catch {
                self.isLoadingPhotos = false
                self.statusMessage = "Error loading photos: \(error.localizedDescription)"
            }
        }
    }
    
    public func cgImageForTile(_ tile: MosaicTile) -> CGImage? {
        guard let url = tile.bestImageURL else { return nil }
        if url.scheme == "applephotos" {
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let idItem = comps.queryItems?.first(where: { $0.name == "id" })?.value {
                return ApplePhotosSource.shared.cachedDisplayThumbnail(byIdentifier: idItem, maxPixelSize: 480)
            }
        } else if url.isFileURL {
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) {
                let thumbOpts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 480,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
            }
        }
        return nil
    }
    
    #if os(macOS)
    public func imageForTile(_ tile: MosaicTile) -> NSImage? {
        guard let cgImg = cgImageForTile(tile) else { return nil }
        return NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
    }
    #endif
    
    #if os(iOS)
    private func beginMatchingBackgroundTask() {
        endMatchingBackgroundTask()
        matchingBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MosaicMatching") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.isRunning && !self.isPaused {
                    self.pauseMatching()
                }
                self.endMatchingBackgroundTask()
            }
        }
    }
    
    private func endMatchingBackgroundTask() {
        if matchingBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(matchingBackgroundTaskID)
            matchingBackgroundTaskID = .invalid
        }
    }
    
    private func beginExportBackgroundTask() {
        endExportBackgroundTask()
        exportBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MosaicExport") { [weak self] in
            Task { @MainActor [weak self] in
                self?.cancelExport()
                self?.endExportBackgroundTask()
            }
        }
    }
    
    private func endExportBackgroundTask() {
        if exportBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(exportBackgroundTaskID)
            exportBackgroundTaskID = .invalid
        }
    }
    #endif
    
    // MARK: - Matching Execution
    public func toggleMatching() {
        guard !isExporting else { return }
        if isRunning {
            pauseMatching()
        } else {
            startMatching()
        }
    }
    
    public func startMatching() {
        // Never start a second run while a previous task (even a stopping one) still touches the engine.
        guard !isExporting, matchingTask == nil, let engine = self.engine, !candidateItems.isEmpty else { return }

        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #endif
        
        #if os(iOS)
        beginMatchingBackgroundTask()
        #endif

        // A previous Stop leaves the engine cancelled; clear it or every batch is skipped.
        engine.isCancelled = false
        engine.isPaused = false
        matchingRunID += 1
        let runID = matchingRunID

        self.isRunning = true
        self.isPaused = false
        self.isStopping = false
        self.statusMessage = "Matching photos..."

        let items = self.candidateItems
        // Candidates are cropped to the tile shape, so cached thumbnails are keyed by it too.
        let tileAspect = engine.tileAspect
        let cacheVariant = engine.candidateCacheVariant

        matchingTask = Task.detached(priority: .userInitiated) { [weak self, engine, items] in
            let total = items.count
            var count = 0
            let loader = ImageLoader()
            let chunkSize = max(64, min(128, ProcessInfo.processInfo.activeProcessorCount * 8))
            var lastUIUpdateTime = ContinuousClock.now
            var lastCanvasUpdateTime = ContinuousClock.now
            var hadUpdatesSinceLastCanvasRefresh = false
            var totalCacheHits = 0
            var totalCacheMisses = 0
            
            var index = 0
            while index < total {
                if Task.isCancelled { break }
                
                // Check pause state
                while engine.isPaused && !Task.isCancelled && !engine.isCancelled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if Task.isCancelled { break }
                
                let endIndex = min(index + chunkSize, total)
                let currentChunk = Array(items[index..<endIndex])
                index = endIndex
                
                // 1. Gather metadata concurrently for all items in the chunk
                struct CandidateMeta {
                    let item: MosaicCandidateItem
                    let modTime: TimeInterval
                    let fileSize: Int64
                }
                
                let currentChunkMeta: [CandidateMeta] = await withTaskGroup(of: CandidateMeta.self) { group in
                    for item in currentChunk {
                        group.addTask {
                            let modTime: TimeInterval
                            let fileSize: Int64
                            if let url = item.originalURL {
                                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                                modTime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                                fileSize = Int64(values?.fileSize ?? 0)
                            } else {
                                modTime = 0
                                fileSize = 0
                            }
                            return CandidateMeta(item: item, modTime: modTime, fileSize: fileSize)
                        }
                    }
                    var metas: [CandidateMeta] = []
                    metas.reserveCapacity(currentChunk.count)
                    for await meta in group {
                        metas.append(meta)
                    }
                    return metas
                }
                
                // 2. Query SourceCandidateCache in a single batch call upfront
                let batchQuery = currentChunkMeta.map { (id: $0.item.id, modTime: $0.modTime, fileSize: $0.fileSize) }
                let cachedHits = SourceCandidateCache.shared.getBatch(items: batchQuery, variant: cacheVariant)
                
                var chunkCandidates: [SourceImageCandidate] = []
                chunkCandidates.reserveCapacity(currentChunk.count)
                
                var misses: [CandidateMeta] = []
                for meta in currentChunkMeta {
                    if let cached = cachedHits[meta.item.id] {
                        chunkCandidates.append(cached)
                    } else {
                        misses.append(meta)
                    }
                }
                
                totalCacheHits += cachedHits.count
                totalCacheMisses += misses.count
                
                // 3. Decode only cache misses in parallel
                if !misses.isEmpty {
                    var newlyDecoded: [(candidate: SourceImageCandidate, modTime: TimeInterval, fileSize: Int64)] = []
                    newlyDecoded.reserveCapacity(misses.count)
                    
                    await withTaskGroup(of: (SourceImageCandidate, TimeInterval, Int64)?.self) { group in
                        for miss in misses {
                            group.addTask {
                                if Task.isCancelled { return nil }
                                
                                let item = miss.item
                                let thumbData: Data?
                                if item.sourceProviderID == "apple-photos" {
                                    thumbData = try? await ApplePhotosSource.shared.loadCandidateThumbnail(for: item, tileAspect: tileAspect)
                                } else if let url = item.originalURL {
                                    thumbData = loader.loadThumbnail(from: url, targetSize: 16, tileAspect: tileAspect)
                                } else {
                                    thumbData = nil
                                }
                                
                                guard let data = thumbData else { return nil }
                                let cand = SourceImageCandidate(
                                    identifier: item.id,
                                    url: item.canonicalURL,
                                    thumbnailPixels: data
                                )
                                return (cand, miss.modTime, miss.fileSize)
                            }
                        }
                        for await result in group {
                            if let result = result {
                                newlyDecoded.append(result)
                                chunkCandidates.append(result.0)
                            }
                        }
                    }
                    
                    // 4. Batch insert misses into two-tier cache in a single transaction
                    if !newlyDecoded.isEmpty && !Task.isCancelled {
                        SourceCandidateCache.shared.putBatch(newlyDecoded, variant: cacheVariant)
                    }
                }
                
                if Task.isCancelled { break }
                
                let anyChunkUpdated = engine.testCandidatesBatch(chunkCandidates)
                if anyChunkUpdated {
                    hadUpdatesSinceLastCanvasRefresh = true
                }
                
                count = endIndex
                let currentCount = count
                let now = ContinuousClock.now
                let isBatchFinal = (currentCount >= total)
                
                // Throttle heavy canvas re-renders to at most once every 1.5 seconds during active matching,
                // or immediately upon batch completion. This keeps the Main Thread and macOS WindowServer 100% responsive,
                // completely eliminating beachballing and Dock activation stalls.
                let shouldRefreshCanvas = isBatchFinal || (hadUpdatesSinceLastCanvasRefresh && (now - lastCanvasUpdateTime >= .milliseconds(1500)))
                if shouldRefreshCanvas {
                    hadUpdatesSinceLastCanvasRefresh = false
                    lastCanvasUpdateTime = now
                }
                
                // Keep progress bar and status text smooth (~10 Hz / 100ms)
                if (now - lastUIUpdateTime >= .milliseconds(100)) || isBatchFinal {
                    lastUIUpdateTime = now
                    
                    let matched = engine.tiles.filter { $0.bestImageURL != nil }.count
                    let avgScore: Float
                    if matched > 0 {
                        let totalScore = engine.tiles.compactMap { $0.bestImageURL != nil ? $0.bestScore : nil }.reduce(0.0, +)
                        avgScore = totalScore / Float(matched)
                    } else {
                        avgScore = 1.0
                    }
                    let pct = Int(Double(currentCount) / Double(total) * 100.0)
                    let hitRate = (totalCacheHits + totalCacheMisses > 0) ? Int(Double(totalCacheHits) / Double(totalCacheHits + totalCacheMisses) * 100.0) : 0
                    let status = "Matching: \(currentCount)/\(total) (\(pct)%) [Cache: \(totalCacheHits) hits, \(hitRate)%] | \(matched)/\(engine.tiles.count) tiles"
                    
                    await MainActor.run { [weak self] in
                        guard let self = self, self.matchingRunID == runID, !self.isStopping else { return }
                        if shouldRefreshCanvas {
                            self.canvasVersion += 1
                        }
                        self.processedImagesCount = currentCount
                        self.matchedTilesCount = matched
                        if matched > 0 {
                            self.averageScore = avgScore
                        }
                        // An update that was already in flight when Pause was pressed must not
                        // overwrite the "Paused" status.
                        if !self.isPaused {
                            self.statusMessage = status
                        }
                    }
                }
            }
            
            let finalMatched = engine.tiles.filter { $0.bestImageURL != nil }.count
            let finalTotal = engine.tiles.count
            let finalHits = totalCacheHits
            let finalMisses = totalCacheMisses
            let hitRate = (finalHits + finalMisses > 0) ? Int(Double(finalHits) / Double(finalHits + finalMisses) * 100.0) : 0
            
            if finalMisses > 0 {
                SourceCandidateCache.shared.pruneDiskIfNeeded()
            }

            let wasStopped = Task.isCancelled || engine.isCancelled
            let processed = count

            await MainActor.run { [weak self] in
                guard let self = self else { return }
                #if os(iOS)
                self.endMatchingBackgroundTask()
                #endif
                // A newer run, New Project or Open Project has taken over: leave its state alone.
                guard self.matchingRunID == runID else { return }
                self.matchingTask = nil
                self.isRunning = false
                self.isPaused = false
                self.isStopping = false
                self.canvasVersion += 1
                self.updateCacheStatistics()
                if finalMatched > 0 {
                    self.hasUnsavedChanges = true
                }
                if wasStopped {
                    self.statusMessage = "Stopped after \(processed)/\(total) photos. Filled \(finalMatched)/\(finalTotal) tiles."
                } else {
                    self.statusMessage = "Completed! Filled \(finalMatched)/\(finalTotal) tiles (Cache: \(finalHits) hits, \(finalMisses) misses, \(hitRate)% hit rate)."
                    self.sendCompletionNotification(matched: finalMatched, total: finalTotal)
                }
            }
        }
    }
    
    // MARK: - Notifications
    private func sendCompletionNotification(matched: Int, total: Int) {
        #if os(macOS)
        NSSound(named: "Glass")?.play()
        #endif
        
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = "Mosaic Ready"
        content.body = "Mosaic complete! Filled \(matched) of \(total) tiles."
        content.sound = .default
        
        let request = UNNotificationRequest(
            identifier: "com.carlomontec.mosaiclab.matching-complete-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        #endif
    }
    
    public func pauseMatching() {
        guard isRunning, !isStopping else { return }
        self.isPaused.toggle()
        self.engine?.isPaused = isPaused
        if isPaused {
            statusMessage = "Paused"
        } else {
            statusMessage = "Resuming matching..."
        }
    }

    /// User-initiated stop. The task finishes its in-flight chunk and then resets the run state itself,
    /// so `isRunning` stays true (and Start stays unavailable) until the engine is no longer being touched.
    public func stopMatching() {
        guard let task = matchingTask, !isStopping else { return }
        task.cancel()
        engine?.isCancelled = true
        engine?.isPaused = false
        isPaused = false
        isStopping = true
        statusMessage = "Stopping..."
    }

    /// Drops the current run immediately, for New/Open Project where the engine is about to be replaced.
    /// The old task keeps a reference to the old engine and its completion is ignored via `matchingRunID`.
    private func abandonMatching() {
        matchingTask?.cancel()
        engine?.isCancelled = true
        engine?.isPaused = false
        matchingTask = nil
        matchingRunID += 1
        isRunning = false
        isPaused = false
        isStopping = false
        #if os(iOS)
        endMatchingBackgroundTask()
        #endif
    }
    
    // MARK: - Canvas Preview Refresh
    public func refreshPreview() {
        guard !isRunning, let engine = self.engine else { return }
        statusMessage = "Refreshing preview..."
        
        let matchedURLs = Array(Set(engine.tiles.compactMap { $0.bestImageURL }))
        guard !matchedURLs.isEmpty else {
            self.canvasVersion += 1
            statusMessage = "Preview refreshed."
            return
        }
        
        Task.detached(priority: .userInitiated) { [weak self] in
            MosaicThumbnailCache.shared.clearTransferred()
            // Parallel refresh and preheating across all CPU cores
            await withTaskGroup(of: Void.self) { group in
                for url in matchedURLs {
                    group.addTask {
                        MosaicThumbnailCache.shared.refreshThumbnail(for: url, maxPixelSize: 256)
                    }
                }
            }
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.canvasVersion += 1
                self.statusMessage = "Preview refreshed (\(matchedURLs.count) photos)."
            }
        }
    }
    
    // MARK: - Single-Tile Substitution
    public func findSubstitute(for tile: MosaicTile) {
        guard let engine = self.engine else { return }
        // The engine's tile assignments are not safe to mutate from two places at once.
        guard !isRunning else {
            statusMessage = "Stop matching before substituting tiles."
            return
        }
        let tileIndex = tile.geometry.tileIndex
        var excluded = tileExcludedIdentifiers[tileIndex] ?? Set<String>()
        if let currentID = tile.bestImageIdentifier {
            excluded.insert(currentID)
        }
        tileExcludedIdentifiers[tileIndex] = excluded
        
        self.isFindingSubstitute = true
        
        Task.detached(priority: .userInitiated) { [weak self, engine, tile, excluded] in
            let candidates = await self?.foundImageURLs ?? []
            let result = await engine.findSubstitute(
                for: tile,
                candidateURLs: candidates,
                excludedIdentifiers: excluded
            )
            
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isFindingSubstitute = false
                if result != nil {
                    self.hasUnsavedChanges = true
                    self.canvasVersion += 1
                    // Re-trigger SwiftUI state update for the popover
                    let inspected = self.selectedTile
                    self.selectedTile = nil
                    self.selectedTile = inspected
                }
            }
        }
    }
    
    public func manuallySubstitute(tile: MosaicTile, imageData: Data, suggestedFilename: String = "tile.jpg") {
        guard !isRunning else {
            statusMessage = "Stop matching before substituting tiles."
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let savedURL = try Self.persistImportedImageData(
                    imageData,
                    suggestedFilename: suggestedFilename,
                    subdirectory: "ImportedTiles",
                    keepRecentCount: 50
                )
                await MainActor.run { [weak self] in
                    self?.manuallySubstitute(tile: tile, imageURL: savedURL)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Could not load photo: \(error.localizedDescription)"
                }
            }
        }
    }
    
    public func manuallySubstitute(tile: MosaicTile, imageURL: URL) {
        guard let engine = self.engine else { return }
        guard !isRunning else {
            statusMessage = "Stop matching before substituting tiles."
            return
        }
        // Decoding the dropped image can take tens of milliseconds (HEIC/RAW): keep it off the main thread.
        Task.detached(priority: .userInitiated) { [weak self, engine, tile] in
            let score = engine.manuallyAssignImage(from: imageURL, to: tile)
            guard score != nil else { return }
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.hasUnsavedChanges = true
                self.canvasVersion += 1
                let inspected = self.selectedTile
                self.selectedTile = nil
                self.selectedTile = inspected
            }
        }
    }
    
    // MARK: - Export
    public func exportMosaic(outputWidth: Int, format: String, destinationURL: URL) {
        guard !isExporting else {
            statusMessage = "Export already in progress."
            return
        }
        guard let engine = self.engine else { return }
        
        self.isExporting = true
        self.exportProgress = 0.0
        self.statusMessage = "Exporting \(outputWidth)px mosaic (\(format.uppercased()))..."
        
        #if os(iOS)
        beginExportBackgroundTask()
        #endif
        
        let tilesCopy = engine.tiles
        let mosaicSizeCopy = engine.mosaicSize
        let stroke = self.exportIncludesOutlines ? Float(self.strokeWidth) : 0
        let strokeCol = self.strokeColor
        let isMono = (self.colorMetric == .monochrome)
        let transfer = Float(self.colorTransferStrength)
        
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            let renderer = MosaicRenderer()
            do {
                try renderer.render(
                    tiles: tilesCopy,
                    mosaicSize: mosaicSizeCopy,
                    outputWidth: outputWidth,
                    strokeWidth: stroke,
                    strokeColor: strokeCol,
                    colorTransferStrength: transfer,
                    isMonochrome: isMono,
                    outputURL: destinationURL,
                    isCancelled: { Task.isCancelled },
                    progress: { value in
                        Task { @MainActor [weak self] in
                            self?.exportProgress = value
                        }
                    }
                )
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    #if os(iOS)
                    self.endExportBackgroundTask()
                    #endif
                    self.isExporting = false
                    self.exportProgress = 1.0
                    self.exportTask = nil
                    self.statusMessage = "Export complete: \(destinationURL.lastPathComponent)"
                    #if os(macOS)
                    NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
                    #endif
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: destinationURL)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    #if os(iOS)
                    self.endExportBackgroundTask()
                    #endif
                    self.isExporting = false
                    self.exportProgress = 0.0
                    self.exportTask = nil
                    self.statusMessage = "Export cancelled."
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    #if os(iOS)
                    self.endExportBackgroundTask()
                    #endif
                    self.isExporting = false
                    self.exportProgress = 0.0
                    self.exportTask = nil
                    self.statusMessage = "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }
    
    public func cancelExport() {
        exportTask?.cancel()
        statusMessage = "Cancelling export..."
    }
    
    #if !os(macOS)
    public func renderExportToTempFile(outputWidth: Int, format: String, saveToPhotosWhenDone: Bool = false) {
        guard !isExporting else {
            statusMessage = "Export already in progress."
            return
        }
        guard let engine = self.engine else { return }
        
        clearExportedTempFile()
        savedToPhotosSuccess = false
        exportErrorMessage = nil
        
        let stem = targetImageURL?.deletingPathExtension().lastPathComponent ?? "Mosaic"
        let ext: String
        switch format.uppercased() {
        case "HEIC": ext = "heic"
        case "AVIF": ext = "avif"
        case "JPG", "JPEG": ext = "jpg"
        default: ext = "png"
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mosaiclab_rendered_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let destURL = tempDir.appendingPathComponent("\(stem)_mosaic.\(ext)")
        
        isExporting = true
        exportProgress = 0.0
        statusMessage = "Rendering \(outputWidth)px mosaic (\(format.uppercased()))..."
        
        #if os(iOS)
        beginExportBackgroundTask()
        #endif
        
        let tilesCopy = engine.tiles
        let mosaicSizeCopy = engine.mosaicSize
        let stroke = self.exportIncludesOutlines ? Float(self.strokeWidth) : 0
        let strokeCol = self.strokeColor
        let isMono = (self.colorMetric == .monochrome)
        let transfer = Float(self.colorTransferStrength)
        
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            let renderer = MosaicRenderer()
            do {
                try renderer.render(
                    tiles: tilesCopy,
                    mosaicSize: mosaicSizeCopy,
                    outputWidth: outputWidth,
                    strokeWidth: stroke,
                    strokeColor: strokeCol,
                    colorTransferStrength: transfer,
                    isMonochrome: isMono,
                    outputURL: destURL,
                    isCancelled: { Task.isCancelled },
                    progress: { value in
                        Task { @MainActor [weak self] in
                            self?.exportProgress = value
                        }
                    }
                )
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    #if os(iOS)
                    self.endExportBackgroundTask()
                    #endif
                    self.isExporting = false
                    self.exportProgress = 1.0
                    self.exportTask = nil
                    self.exportedTempFileURL = destURL
                    self.statusMessage = "Render ready: \(destURL.lastPathComponent)"
                    if saveToPhotosWhenDone {
                        self.saveExportedFileToPhotos()
                    }
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: tempDir)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    #if os(iOS)
                    self.endExportBackgroundTask()
                    #endif
                    self.isExporting = false
                    self.exportProgress = 0.0
                    self.exportTask = nil
                    self.statusMessage = "Export cancelled."
                }
            } catch {
                try? FileManager.default.removeItem(at: tempDir)
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    #if os(iOS)
                    self.endExportBackgroundTask()
                    #endif
                    self.isExporting = false
                    self.exportProgress = 0.0
                    self.exportTask = nil
                    self.exportErrorMessage = error.localizedDescription
                    self.statusMessage = "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }
    
    public func saveExportedFileToPhotos() {
        guard let url = exportedTempFileURL else { return }
        isSavingToPhotos = true
        exportErrorMessage = nil
        
        Task { @MainActor in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                self.isSavingToPhotos = false
                self.exportErrorMessage = "Photos add permission was denied. Enable Photos access in Settings."
                return
            }
            
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    if PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url) == nil,
                       let uiImg = UIImage(contentsOfFile: url.path) {
                        PHAssetChangeRequest.creationRequestForAsset(from: uiImg)
                    }
                }
                self.isSavingToPhotos = false
                self.savedToPhotosSuccess = true
                self.statusMessage = "Saved photomosaic to Photos."
            } catch {
                // Fallback for formats (such as AVIF) that Photos may not ingest directly by file URL
                if let uiImg = UIImage(contentsOfFile: url.path) {
                    do {
                        try await PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAsset(from: uiImg)
                        }
                        self.isSavingToPhotos = false
                        self.savedToPhotosSuccess = true
                        self.statusMessage = "Saved photomosaic to Photos."
                        return
                    } catch {}
                }
                self.isSavingToPhotos = false
                self.exportErrorMessage = "Could not save to Photos: \(error.localizedDescription)"
            }
        }
    }
    
    public func clearExportedTempFile() {
        if let url = exportedTempFileURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        exportedTempFileURL = nil
        savedToPhotosSuccess = false
    }
    #endif
    
    // MARK: - CLI Run Config & Command Export
    public func buildRunConfig() -> MosaicRunConfig {
        let stem = targetImageURL?.deletingPathExtension().lastPathComponent ?? "mosaic"
        let ext = exportFormat.lowercased()
        let defaultOut = "\(stem)_mosaic.\(ext)"
        
        let shapeStr = (shapeType == .quadtree) ? "quadtree" : "rect"
        let algoStr: String = {
            switch quadtreeAlgorithm {
            case "adaptive": return "adaptive"
            case "juliaRange": return "julia"
            case "colorRange": return "color"
            case "variance": return "variance"
            case "wholeCanvas": return "whole"
            default: return "adaptive"
            }
        }()
        let modeStr: String = {
            if quadtreeDetailAlpha <= 0.35 { return "edge" }
            if quadtreeDetailAlpha >= 0.65 { return "texture" }
            return "balanced"
        }()
        let metricStr: String = {
            switch colorMetric {
            case .RGB: return "rgb"
            case .monochrome: return "monochrome"
            default: return "riemersma"
            }
        }()
        
        let outWidth = exportIsCustom ? exportCustomWidth : exportPreset
        let outStroke = exportIncludesOutlines ? strokeWidth : 0.0
        
        return MosaicRunConfig(
            target: targetImageURL?.path ?? "",
            sources: sourceFolders.map { $0.path },
            output: defaultOut,
            shape: shapeStr,
            across: tilesAcross,
            down: tilesDown,
            quadtreeDepth: quadtreeMaxDepth,
            quadtreeThreshold: quadtreeThreshold,
            quadtreeBalance: quadtreeBalanced,
            quadtreeAlgorithm: algoStr,
            quadtreeMinTile: Int(quadtreeMinTileDim),
            quadtreeMode: modeStr,
            maxReuse: maxReuse,
            minDistance: minDistance,
            metric: metricStr,
            edgeWeight: edgeWeight,
            colorTransfer: colorTransferStrength,
            width: outWidth,
            stroke: outStroke,
            strokeColor: strokeColor
        )
    }
    
    public func copyCLICommandToClipboard() {
        #if os(macOS)
        let cmd = buildRunConfig().toCLICommand()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        if useApplePhotos {
            statusMessage = "Copied CLI command (local folders only; Apple Photos is GUI-only)."
        } else {
            statusMessage = "Copied CLI command to clipboard."
        }
        #endif
    }
    
    #if os(macOS)
    public func exportCLIConfigPrompt() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let baseName = targetImageURL?.deletingPathExtension().lastPathComponent ?? "mosaic"
        panel.nameFieldStringValue = "\(baseName).toml"
        if let tomlType = UTType(filenameExtension: "toml") {
            panel.allowedContentTypes = [tomlType]
        }
        panel.allowsOtherFileTypes = true
        panel.prompt = "Export Config"
        
        let tomlText = buildRunConfig().toTOML()
        panel.begin { [weak self] response in
            guard let self = self, response == .OK, var url = panel.url else { return }
            if url.pathExtension.lowercased() != "toml" {
                url = url.appendingPathExtension("toml")
            }
            do {
                try tomlText.write(to: url, atomically: true, encoding: .utf8)
                if self.useApplePhotos {
                    self.statusMessage = "Saved \(url.lastPathComponent) (local folders only; Apple Photos is GUI-only)."
                } else {
                    self.statusMessage = "Saved CLI config: \(url.lastPathComponent)"
                }
            } catch {
                self.statusMessage = "Failed to save CLI config: \(error.localizedDescription)"
            }
        }
    }
    #endif
    
    #if os(macOS)
    public func presentSavePanelAndExport(outputWidth: Int, format: String) {
        guard !isExporting else {
            statusMessage = "Export already in progress."
            return
        }
        guard self.engine != nil else { return }
        
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let defaultBase = targetImageURL?.deletingPathExtension().lastPathComponent ?? "Mosaic"
        panel.nameFieldStringValue = defaultBase
        
        let utType: UTType
        switch format.uppercased() {
        case "HEIC":
            utType = .heic
        case "AVIF":
            utType = UTType(filenameExtension: "avif") ?? .png
        case "JPG", "JPEG":
            utType = .jpeg
        default:
            utType = .png
        }
        panel.allowedContentTypes = [utType]
        
        panel.begin { [weak self] response in
            guard let self = self, response == .OK, let destinationURL = panel.url else { return }
            
            var finalURL = destinationURL
            let ext = (utType.preferredFilenameExtension ?? format).lowercased()
            while finalURL.pathExtension.lowercased() == ext,
                  finalURL.deletingPathExtension().pathExtension.lowercased() == ext {
                finalURL = finalURL.deletingPathExtension()
            }
            if finalURL.pathExtension.lowercased() != ext {
                finalURL = finalURL.appendingPathExtension(ext)
            }
            
            self.exportMosaic(outputWidth: outputWidth, format: format, destinationURL: finalURL)
        }
    }
    #endif
    
    // MARK: - Layout Change Confirmation & Project Safety
    public func resetMatches() {
        engine?.resetMatches()
        matchedTilesCount = 0
        processedImagesCount = 0
        averageScore = 1.0
        canvasVersion += 1
        statusMessage = "Matches cleared. Ready to start matching."
    }
    
    public func proposeLayoutChange(description: String, action: @escaping () -> Void) {
        if matchedTilesCount == 0 {
            action()
        } else {
            guard !showingLayoutChangeWarning else { return }
            self.pendingLayoutDescription = description
            self.pendingLayoutAction = action
            self.showingLayoutChangeWarning = true
        }
    }
    
    public func confirmLayoutChange() {
        showingLayoutChangeWarning = false
        if currentProjectURL != nil {
            hasDiscardedMatchesFromSavedFile = true
        }
        let action = pendingLayoutAction
        pendingLayoutAction = nil
        action?()
        if matchedTilesCount > 0 {
            resetMatches()
        }
    }
    
    public func cancelLayoutChange() {
        showingLayoutChangeWarning = false
        pendingLayoutAction = nil
        canvasVersion += 1
        objectWillChange.send()
    }
    
    public func saveAsBeforeLayoutChange() {
        showingLayoutChangeWarning = false
        saveProjectAsPrompt { [weak self] saved in
            guard let self = self else { return }
            if saved {
                self.confirmLayoutChange()
            } else {
                self.cancelLayoutChange()
            }
        }
    }
    
    // MARK: - Project Save & Open (.macosaix)
    @Published public var currentProjectURL: URL?
    
    public func requestNewProject() {
        guard !isExporting else {
            statusMessage = "Cannot create new project while export is in progress."
            return
        }
        if hasUnsavedChanges && matchedTilesCount > 0 {
            pendingUnsavedAction = { [weak self] in
                self?.newProject()
            }
            showingUnsavedChangesAlert = true
        } else {
            newProject()
        }
    }
    
    public func requestOpenProjectPrompt() {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot open project while an operation is in progress."
            return
        }
        if hasUnsavedChanges && matchedTilesCount > 0 {
            pendingUnsavedAction = { [weak self] in
                self?.openProjectPrompt()
            }
            showingUnsavedChangesAlert = true
        } else {
            openProjectPrompt()
        }
    }
    
    public func requestOpenProject(from url: URL) {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot open project while an operation is in progress."
            return
        }
        if hasUnsavedChanges && matchedTilesCount > 0 {
            pendingUnsavedAction = { [weak self] in
                self?.openProject(from: url)
            }
            showingUnsavedChangesAlert = true
        } else {
            openProject(from: url)
        }
    }
    
    public func saveAndContinuePendingAction() {
        let action = pendingUnsavedAction
        pendingUnsavedAction = nil
        showingUnsavedChangesAlert = false
        saveProject { saved in
            if saved {
                action?()
            }
        }
    }
    
    public func discardAndContinuePendingAction() {
        let action = pendingUnsavedAction
        pendingUnsavedAction = nil
        showingUnsavedChangesAlert = false
        hasUnsavedChanges = false
        action?()
    }
    
    public func cancelPendingUnsavedAction() {
        pendingUnsavedAction = nil
        showingUnsavedChangesAlert = false
    }
    
    public func newProject() {
        guard !isExporting else {
            statusMessage = "Cannot create new project while export is in progress."
            return
        }
        abandonMatching()
        tilePrepTask?.cancel()
        sourcesScanTask?.cancel()
        isLoadingProject = false
        engine = nil
        targetImageURL = nil
        targetCGImage = nil
        targetResolutionText = "No image loaded"
        for folder in sourceFolders {
            SecurityScopedAccessManager.shared.stopAccessing(folder)
        }
        sourceFolders = []
        localCandidateItems = []
        recomputeCombinedCandidates()
        matchedTilesCount = 0
        totalTilesCount = 0
        currentProjectURL = nil
        hasDiscardedMatchesFromSavedFile = false
        showingOverwriteSavedWarning = false
        showingLayoutChangeWarning = false
        hasUnsavedChanges = false
        zoomScale = 1.0
        panOffset = .zero
        dragBaseOffset = .zero
        canvasVersion += 1
        #if os(macOS)
        statusMessage = "New project. Drag a picture to begin."
        #else
        statusMessage = "New project. Pick a target image to begin."
        #endif
    }
    
    public func saveProject(completion: ((Bool) -> Void)? = nil) {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot save while export or loading is in progress."
            completion?(false)
            return
        }
        if hasDiscardedMatchesFromSavedFile, let _ = currentProjectURL {
            showingOverwriteSavedWarning = true
            completion?(false)
            return
        }
        if let currentURL = currentProjectURL {
            #if os(macOS)
            saveProject(to: currentURL, completion: completion)
            #else
            let accessed = SecurityScopedAccessManager.shared.startAccessing(currentURL)
            if FileManager.default.isWritableFile(atPath: currentURL.path) {
                saveProject(to: currentURL, completion: completion)
            } else {
                if accessed {
                    SecurityScopedAccessManager.shared.stopAccessing(currentURL)
                }
                saveProjectAsPrompt(completion: completion)
            }
            #endif
        } else {
            saveProjectAsPrompt(completion: completion)
        }
    }
    
    private func cleanProjectBaseName() -> String {
        var cleanName = currentProjectURL?.deletingPathExtension().lastPathComponent
            ?? targetImageURL?.deletingPathExtension().lastPathComponent
            ?? "Mosaic"
        while cleanName.lowercased().hasSuffix(".mosaiclab") || cleanName.lowercased().hasSuffix(".macosaix") {
            if cleanName.lowercased().hasSuffix(".mosaiclab") {
                cleanName = String(cleanName.dropLast(10))
            } else if cleanName.lowercased().hasSuffix(".macosaix") {
                cleanName = String(cleanName.dropLast(9))
            }
        }
        return cleanName.isEmpty ? "Mosaic" : cleanName
    }
    
    #if os(macOS)
    public func saveProjectAsPrompt(completion: ((Bool) -> Void)? = nil) {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot save while export or loading is in progress."
            completion?(false)
            return
        }
        guard targetCGImage != nil else {
            statusMessage = "Cannot save project: No target image loaded."
            completion?(false)
            return
        }
        
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = cleanProjectBaseName()
        var types = [UTType]()
        if let mosaiclabType = UTType(filenameExtension: "mosaiclab") {
            types.append(mosaiclabType)
        }
        if let macosaixType = UTType(filenameExtension: "macosaix") {
            types.append(macosaixType)
        }
        panel.allowedContentTypes = types
        panel.allowsOtherFileTypes = true
        panel.prompt = "Save Project"
        
        panel.begin { [weak self] response in
            guard let self = self else {
                completion?(false)
                return
            }
            guard response == .OK, let destinationURL = panel.url else {
                completion?(false)
                return
            }
            var finalURL = destinationURL
            let ext = finalURL.pathExtension.lowercased()
            if ext != "mosaiclab" && ext != "macosaix" {
                finalURL = finalURL.appendingPathExtension("mosaiclab")
            }
            self.saveProject(to: finalURL, completion: completion)
        }
    }
    #else
    public func saveProjectAsPrompt(completion: ((Bool) -> Void)? = nil) {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot save while export or loading is in progress."
            completion?(false)
            return
        }
        guard targetCGImage != nil else {
            statusMessage = "Cannot save project: No target image loaded."
            completion?(false)
            return
        }
        
        let baseName = cleanProjectBaseName()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mosaiclab_export_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempArchiveURL = tempDir.appendingPathComponent("\(baseName).mosaiclab")
        
        statusMessage = "Packaging project archive..."
        pendingSaveCompletion = completion
        
        buildAndWriteProjectArchive(to: tempArchiveURL, updateCurrentProjectState: false) { [weak self] success in
            guard let self = self else { return }
            if success {
                self.pendingProjectTempURL = tempArchiveURL
                self.pendingProjectDocument = MosaicProjectFileDocument(archiveURL: tempArchiveURL)
                self.pendingProjectDefaultFilename = baseName
                self.isControlsSheetPresented = false
                self.isProjectExporterPresented = true
            } else {
                try? FileManager.default.removeItem(at: tempDir)
                let cb = self.pendingSaveCompletion
                self.pendingSaveCompletion = nil
                cb?(false)
            }
        }
    }
    
    public func handleProjectExporterResult(_ result: Result<URL, Error>) {
        if let tempURL = pendingProjectTempURL {
            try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
        }
        pendingProjectTempURL = nil
        pendingProjectDocument = nil
        let cb = pendingSaveCompletion
        pendingSaveCompletion = nil
        
        switch result {
        case .success(let url):
            SecurityScopedAccessManager.shared.startAccessing(url)
            self.currentProjectURL = url
            self.hasDiscardedMatchesFromSavedFile = false
            self.showingOverwriteSavedWarning = false
            self.hasUnsavedChanges = false
            self.recordRecentProject(url)
            self.statusMessage = "Project saved: \(url.lastPathComponent)"
            cb?(true)
        case .failure(let error):
            self.statusMessage = "Failed to save project: \(error.localizedDescription)"
            cb?(false)
        }
    }
    
    public func handleProjectExporterDismissed() {
        // When the user cancels .fileExporter, SwiftUI sets isPresented = false without calling onCompletion.
        guard pendingSaveCompletion != nil || pendingProjectTempURL != nil else { return }
        if let tempURL = pendingProjectTempURL {
            try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
        }
        pendingProjectTempURL = nil
        pendingProjectDocument = nil
        let cb = pendingSaveCompletion
        pendingSaveCompletion = nil
        cb?(false)
    }
    #endif
    
    public func saveProject(to destinationURL: URL, completion: ((Bool) -> Void)? = nil) {
        buildAndWriteProjectArchive(to: destinationURL, updateCurrentProjectState: true, completion: completion)
    }
    
    private func buildAndWriteProjectArchive(
        to destinationURL: URL,
        updateCurrentProjectState: Bool,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard !isExporting else {
            statusMessage = "Cannot save while export is in progress."
            completion?(false)
            return
        }
        guard let engine = self.engine, let targetURL = self.targetImageURL else {
            statusMessage = "No active mosaic to save."
            completion?(false)
            return
        }
        
        let shapeStr: String
        switch shapeType {
        case .quadtree: shapeStr = "quadtree"
        case .rectangular: shapeStr = "rectangular"
        }
        
        let metricStr: String
        switch colorMetric {
        case .RGB: metricStr = "rgb"
        case .monochrome: metricStr = "monochrome"
        default: metricStr = "riemersma"
        }
        
        let settings = MosaicLabProject.ProjectSettings(
            shapeType: shapeStr,
            tilesAcross: tilesAcross,
            tilesDown: tilesDown,
            curviness: nil,
            strokeWidth: strokeWidth,
            strokeColor: strokeColor,
            maxReuse: maxReuse,
            minDistance: minDistance,
            colorMetric: metricStr,
            blendOpacity: blendOpacity,
            colorTransferStrength: colorTransferStrength,
            edgeWeight: edgeWeight,
            quadtreeMaxDepth: quadtreeMaxDepth,
            quadtreeThreshold: quadtreeThreshold,
            quadtreeBalanced: quadtreeBalanced,
            quadtreeDetailAlpha: quadtreeDetailAlpha,
            quadtreeAlgorithm: quadtreeAlgorithm,
            quadtreeMinTileDim: quadtreeMinTileDim
        )
        
        var uniqueThumbnails: [String: CGImage] = [:]
        var pathToThumbFile: [String: String] = [:]
        var thumbCounter = 0
        
        var tileRecords: [MosaicLabProject.TileMatchRecord] = []
        tileRecords.reserveCapacity(engine.tiles.count)
        for (idx, tile) in engine.tiles.enumerated() {
            var thumbFilename: String? = nil
            var savedPath: String? = nil
            if let imageURL = tile.bestImageURL {
                let path = imageURL.isFileURL ? imageURL.path : imageURL.absoluteString
                savedPath = path
                if let existing = pathToThumbFile[path] {
                    thumbFilename = existing
                } else {
                    let fn = String(format: "thumb_%05d.heic", thumbCounter)
                    thumbCounter += 1
                    if let thumb = MosaicThumbnailCache.shared.thumbnail(for: imageURL, maxPixelSize: 256) {
                        uniqueThumbnails[fn] = thumb
                        pathToThumbFile[path] = fn
                        thumbFilename = fn
                    }
                }
            }
            tileRecords.append(
                MosaicLabProject.TileMatchRecord(
                    index: idx,
                    imagePath: savedPath,
                    score: tile.bestScore,
                    thumbnailFile: thumbFilename
                )
            )
        }
        
        let mosaicSize = CGSize(
            width: targetCGImage?.width ?? 1280,
            height: targetCGImage?.height ?? 960
        )
        let preview = MosaicRenderer().renderToImage(
            tiles: engine.tiles,
            mosaicSize: mosaicSize,
            outputWidth: min(Int(mosaicSize.width), 1280),
            strokeWidth: Float(strokeWidth),
            strokeColor: strokeColor,
            colorTransferStrength: Float(colorTransferStrength),
            isMonochrome: (colorMetric == .monochrome)
        )
        let targetForEmbedding = targetCGImage
        
        let targetBookmark = SecurityScopedAccessManager.shared.createBookmark(for: targetURL, readOnly: true)
        let folderBookmarks = sourceFolders.compactMap {
            SecurityScopedAccessManager.shared.createBookmark(for: $0, readOnly: true)
        }
        
        let project = MosaicLabProject(
            version: "3.0.0",
            createdAt: Date(),
            targetImagePath: targetURL.path,
            targetImageBookmark: targetBookmark,
            sourceFolders: sourceFolders.map { $0.path },
            sourceFolderBookmarks: folderBookmarks.isEmpty ? nil : folderBookmarks,
            settings: settings,
            tiles: tileRecords
        )
        
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try MosaicProjectManager.shared.saveProject(
                    project,
                    targetImage: targetForEmbedding,
                    previewImage: preview,
                    thumbnails: uniqueThumbnails,
                    to: destinationURL
                )
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if updateCurrentProjectState {
                        self.currentProjectURL = destinationURL
                        self.hasDiscardedMatchesFromSavedFile = false
                        self.showingOverwriteSavedWarning = false
                        self.hasUnsavedChanges = false
                        self.recordRecentProject(destinationURL)
                        self.statusMessage = "Project saved: \(destinationURL.lastPathComponent)"
                    }
                    completion?(true)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.statusMessage = "Failed to save project: \(error.localizedDescription)"
                    completion?(false)
                }
            }
        }
    }
    
    public func openProjectPrompt() {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot open project while an operation is in progress."
            return
        }
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.json]
        if let mosaiclabType = UTType(filenameExtension: "mosaiclab") {
            types.append(mosaiclabType)
        }
        if let macosaixType = UTType(filenameExtension: "macosaix") {
            types.append(macosaixType)
        }
        panel.allowedContentTypes = types
        panel.allowsOtherFileTypes = true
        panel.prompt = "Open Project"
        
        if panel.runModal() == .OK, let url = panel.url {
            openProject(from: url)
        }
        #else
        isProjectImporterPresented = true
        #endif
    }
    
    public func openProject(from projectURL: URL) {
        guard !isExporting, !isLoadingProject else {
            statusMessage = "Cannot open project while an operation is in progress."
            return
        }
        self.abandonMatching()
        self.tilePrepTask?.cancel()
        self.sourcesScanTask?.cancel()
        self.isLoadingProject = true
        let projName = projectURL.lastPathComponent
        self.loadingProjectName = projName
        self.projectLoadingProgress = 0.05
        self.projectLoadingLogs = ["Opening \(projName)..."]
        self.statusMessage = "Opening \(projName)..."
        
        let recentBookmarks = UserDefaults.standard.dictionary(forKey: recentProjectBookmarksKey) as? [String: Data] ?? [:]
        let effectiveProjectURL: URL
        if let bookmarkData = recentBookmarks[projectURL.standardizedFileURL.path],
           let resolved = SecurityScopedAccessManager.shared.resolveBookmark(bookmarkData) {
            effectiveProjectURL = resolved.url
        } else {
            effectiveProjectURL = projectURL
        }
        SecurityScopedAccessManager.shared.startAccessing(effectiveProjectURL)
        
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                await MainActor.run { [weak self] in
                    self?.appendLoadingLog("Reading project bundle...", progress: 0.15)
                }
                let localArchiveURL: URL
                var tempCopyDir: URL?
                #if os(macOS)
                localArchiveURL = effectiveProjectURL
                #else
                let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mosaiclab_open_\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                let tmpFile = tmpDir.appendingPathComponent(effectiveProjectURL.lastPathComponent)
                var coordError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: effectiveProjectURL, options: [], error: &coordError) { coordinatedURL in
                    do {
                        try FileManager.default.copyItem(at: coordinatedURL, to: tmpFile)
                    } catch {
                        copyError = error
                    }
                }
                if let err = copyError ?? coordError {
                    try? FileManager.default.removeItem(at: tmpDir)
                    throw err
                }
                localArchiveURL = tmpFile
                tempCopyDir = tmpDir
                #endif
                defer {
                    if let dir = tempCopyDir {
                        try? FileManager.default.removeItem(at: dir)
                    }
                }
                let bundle = try MosaicProjectManager.shared.loadProjectBundle(from: localArchiveURL)
                let project = bundle.project
                
                await MainActor.run { [weak self] in
                    self?.appendLoadingLog("Locating target photo...", progress: 0.25)
                }
                let targetURL: URL
                if let bookmarkData = project.targetImageBookmark,
                   let resolvedTarget = SecurityScopedAccessManager.shared.resolveBookmark(bookmarkData) {
                    SecurityScopedAccessManager.shared.startAccessing(resolvedTarget.url)
                    targetURL = resolvedTarget.url
                } else {
                    targetURL = URL(fileURLWithPath: project.targetImagePath)
                    SecurityScopedAccessManager.shared.startAccessing(targetURL)
                }
                var resolvedCGImage: CGImage? = nil
                
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    await MainActor.run { [weak self] in
                        self?.appendLoadingLog("Decoding original target image (\(targetURL.lastPathComponent))...", progress: 0.35)
                    }
                    let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
                    if let source = CGImageSourceCreateWithURL(targetURL as CFURL, opts as CFDictionary) {
                        let maxDim: Int = 2048
                        let thumbOpts: [CFString: Any] = [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: maxDim,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true
                        ]
                        resolvedCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                    }
                }
                
                // Fallback to embedded target image if original file is missing
                if resolvedCGImage == nil, let embeddedTarget = bundle.targetImage {
                    await MainActor.run { [weak self] in
                        self?.appendLoadingLog("Original photo path not found; using embedded target image.", progress: 0.35)
                    }
                    resolvedCGImage = embeddedTarget
                }
                
                guard let rawCGImage = resolvedCGImage else {
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        self.isLoadingProject = false
                        self.statusMessage = "Could not open target image: \(targetURL.lastPathComponent)"
                    }
                    return
                }
                
                let cgImage = MosaicEngine.normalizeToStandardSRGB(rawCGImage)
                let loadedW = cgImage.width
                let loadedH = cgImage.height
                
                await MainActor.run { [weak self] in
                    self?.appendLoadingLog("Target image normalized (\(loadedW) × \(loadedH) px)", progress: 0.45)
                }
                
                let shape: MosaicShapeType
                switch project.settings.shapeType.lowercased() {
                case "quadtree", "adaptive":
                    shape = .quadtree
                default:
                    shape = .rectangular
                }
                
                let metric: MosaicColorMetric
                switch project.settings.colorMetric.lowercased() {
                case "rgb":
                    metric = .RGB
                case "monochrome", "mono", "bw":
                    metric = .monochrome
                default:
                    metric = .riemersma
                }
                
                let qAlgo: MosaicQuadtreeAlgorithm = {
                    switch project.settings.quadtreeAlgorithm {
                    case "colorRange": return .colorRange
                    case "variance": return .variance
                    case "wholeCanvas": return .wholeCanvas
            case "adaptive": return .adaptive
                    default: return .juliaRange
                    }
                }()
                
                let newEngine = MosaicEngine(
                    shapeType: shape,
                    tilesAcross: project.settings.tilesAcross,
                    tilesDown: project.settings.tilesDown,
                    maxReuse: project.settings.maxReuse,
                    minDistance: project.settings.minDistance,
                    metric: metric,
                    edgeWeight: Float(project.settings.edgeWeight),
                    quadtreeMaxDepth: project.settings.quadtreeMaxDepth,
                    quadtreeThreshold: Float(project.settings.quadtreeThreshold),
                    quadtreeBalanced: project.settings.quadtreeBalanced,
                    quadtreeDetailAlpha: Float(project.settings.quadtreeDetailAlpha),
                    quadtreeAlgorithm: qAlgo,
                    quadtreeMinTileDim: Float(project.settings.quadtreeMinTileDim)
                )
                
                await MainActor.run { [weak self] in
                    self?.appendLoadingLog("Generating tile shapes and rasterizing masks in parallel...", progress: 0.55)
                }
                
                try newEngine.prepare(with: cgImage) { [weak self] subProgress, status in
                    Task { @MainActor [weak self] in
                        self?.appendLoadingLog(status, progress: 0.55 + subProgress * 0.25)
                    }
                }
                
                await MainActor.run { [weak self] in
                    self?.appendLoadingLog("Restoring tile match history (\(project.tiles.count) records)...", progress: 0.80)
                }
                
                MosaicThumbnailCache.shared.clearTransferred()
                var restoredCount = 0
                var uniquePaths = Set<String>()
                var missingThumbURLs: [URL] = []
                for record in project.tiles {
                    if record.index >= 0 && record.index < newEngine.tiles.count,
                       let path = record.imagePath {
                        let tile = newEngine.tiles[record.index]
                        tile.bestImageIdentifier = path
                        let tileURL: URL
                        if path.hasPrefix("applephotos://"), let u = URL(string: path) {
                            tileURL = u
                        } else {
                            tileURL = URL(fileURLWithPath: path)
                        }
                        tile.bestImageURL = tileURL
                        tile.bestScore = record.score
                        restoredCount += 1
                        uniquePaths.insert(path)
                        
                        // Seed thumbnail cache immediately if embedded in bundle!
                        if let thumbFile = record.thumbnailFile, let thumbImg = bundle.thumbnails[thumbFile] {
                            MosaicThumbnailCache.shared.setThumbnail(thumbImg, for: tileURL)
                        } else {
                            missingThumbURLs.append(tileURL)
                        }
                    }
                }
                
                if !bundle.thumbnails.isEmpty {
                    await MainActor.run { [weak self] in
                        self?.appendLoadingLog("Loaded \(bundle.thumbnails.count) embedded thumbnails (Instant cache)...", progress: 0.90)
                    }
                }
                
                // Pre-heat any missing thumbnails across all CPU cores from source files
                let uniqueMissing = Array(Set(missingThumbURLs))
                if !uniqueMissing.isEmpty {
                    await MainActor.run { [weak self] in
                        self?.appendLoadingLog("Preheating \(uniqueMissing.count) thumbnails across CPU cores...", progress: 0.92)
                    }
                    await withTaskGroup(of: Void.self) { group in
                        for url in uniqueMissing {
                            group.addTask {
                                MosaicThumbnailCache.shared.preheatThumbnail(for: url, maxPixelSize: 256)
                            }
                        }
                    }
                }
                
                var validSourceFolders: [URL] = []
                var seenFolderPaths = Set<String>()
                if let folderBookmarks = project.sourceFolderBookmarks {
                    for bookmarkData in folderBookmarks {
                        if let resolved = SecurityScopedAccessManager.shared.resolveBookmark(bookmarkData) {
                            SecurityScopedAccessManager.shared.startAccessing(resolved.url)
                            let stdPath = resolved.url.standardizedFileURL.path
                            if FileManager.default.fileExists(atPath: stdPath),
                               seenFolderPaths.insert(stdPath).inserted {
                                validSourceFolders.append(resolved.url)
                            }
                        }
                    }
                }
                for path in project.sourceFolders {
                    let url = URL(fileURLWithPath: path)
                    let stdPath = url.standardizedFileURL.path
                    if !seenFolderPaths.contains(stdPath) {
                        SecurityScopedAccessManager.shared.startAccessing(url)
                        if FileManager.default.fileExists(atPath: stdPath),
                           seenFolderPaths.insert(stdPath).inserted {
                            validSourceFolders.append(url)
                        }
                    }
                }
                
                // Matches were set directly on tiles; rebuild the reuse index from them.
                newEngine.rebuildAssignmentIndex()
                let finalRestoredCount = restoredCount
                let resolvedSourceFolders = validSourceFolders
                await MainActor.run { [weak self, finalRestoredCount, resolvedSourceFolders] in
                    guard let self = self else { return }
                    
                    self.shapeType = shape
                    self.tilesAcross = project.settings.tilesAcross
                    self.tilesDown = project.settings.tilesDown
                    self.strokeWidth = project.settings.strokeWidth
                    self.strokeColor = project.settings.strokeColor
                    self.maxReuse = project.settings.maxReuse
                    self.minDistance = project.settings.minDistance
                    self.colorMetric = metric
                    self.blendOpacity = project.settings.blendOpacity
                    self.colorTransferStrength = project.settings.colorTransferStrength
                    self.edgeWeight = project.settings.edgeWeight
                    self.quadtreeMaxDepth = project.settings.quadtreeMaxDepth
                    self.quadtreeThreshold = project.settings.quadtreeThreshold
                    self.quadtreeBalanced = project.settings.quadtreeBalanced
                    self.quadtreeDetailAlpha = project.settings.quadtreeDetailAlpha
                    self.quadtreeAlgorithm = project.settings.quadtreeAlgorithm
                    self.quadtreeMinTileDim = project.settings.quadtreeMinTileDim
                    
                    self.targetImageURL = targetURL
                    self.targetCGImage = cgImage
                    self.targetResolutionText = "\(loadedW) × \(loadedH) px"
                    
                    self.engine = newEngine
                    self.totalTilesCount = newEngine.tiles.count
                    self.matchedTilesCount = finalRestoredCount
                    self.currentProjectURL = projectURL
                    self.hasDiscardedMatchesFromSavedFile = false
                    self.showingOverwriteSavedWarning = false
                    self.hasUnsavedChanges = false
                    self.recordRecentProject(projectURL)
                    
                    if shape == .quadtree && !newEngine.tiles.isEmpty {
                        let minW = newEngine.tiles.map { $0.geometry.bounds.width }.min() ?? 0
                        let minH = newEngine.tiles.map { $0.geometry.bounds.height }.min() ?? 0
                        let maxW = newEngine.tiles.map { $0.geometry.bounds.width }.max() ?? 0
                        let maxH = newEngine.tiles.map { $0.geometry.bounds.height }.max() ?? 0
                        self.quadtreeSizeSummary = "Tile sizes: \(Int(round(maxW)))×\(Int(round(maxH))) px down to \(Int(round(minW)))×\(Int(round(minH))) px"
                    } else {
                        self.quadtreeSizeSummary = ""
                    }
                    
                    self.sourceFolders = resolvedSourceFolders
                    self.canvasVersion += 1
                    self.updateMemoryEstimate()
                    
                    self.appendLoadingLog("Completed! Restored \(finalRestoredCount) / \(newEngine.tiles.count) matched tiles.", progress: 1.0)
                    self.statusMessage = "Project loaded! \(finalRestoredCount)/\(newEngine.tiles.count) tiles matched."
                    
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        self?.isLoadingProject = false
                    }
                    
                    self.rescanSources()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    self.isLoadingProject = false
                    self.statusMessage = "Could not open project: \(error.localizedDescription)"
                }
            }
        }
    }
}
