import Foundation
import CoreGraphics
import Photos
import os
#if os(iOS)
import UIKit
import PhotosUI
#endif

public final class ApplePhotosSource: MosaicImageSource, @unchecked Sendable {
    public static let shared = ApplePhotosSource()
    
    public let id: String = "apple-photos"
    public let displayName: String = "Apple Photos"
    public let iconName: String = "photo.stack"
    
    public var selectedAlbumID: String = "all"
    
    // In-memory cache for asset display thumbnails to avoid redundant PhotoKit fetches during canvas drawing
    private let displayThumbCache = NSCache<NSString, CGImage>()
    
    public init() {
        #if os(iOS)
        let physGB = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
        displayThumbCache.countLimit = physGB >= 6 ? 1500 : 800
        displayThumbCache.totalCostLimit = (physGB >= 6 ? 48 : 32) * 1024 * 1024
        #else
        displayThumbCache.countLimit = 5000
        displayThumbCache.totalCostLimit = 150 * 1024 * 1024 // 150 MB
        #endif
    }
    
    public func clearCache() {
        displayThumbCache.removeAllObjects()
    }
    
    // MARK: - Authorization
    
    public static func authorizationStatus() -> PHAuthorizationStatus {
        return PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }
    
    public static func requestAuthorization() async -> PHAuthorizationStatus {
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }
    
    public var isConfigured: Bool {
        let status = Self.authorizationStatus()
        return status == .authorized || status == .limited
    }
    
    // MARK: - Albums
    
    public func fetchAvailableAlbums() -> [MosaicAlbumItem] {
        guard isConfigured else { return [] }
        
        var albums: [MosaicAlbumItem] = []
        
        // 1. All Photos
        let allOptions = PHFetchOptions()
        allOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        let allAssets = PHAsset.fetchAssets(with: allOptions)
        albums.append(MosaicAlbumItem(
            id: "all",
            title: "All Photos",
            count: allAssets.count,
            iconName: "photo.on.rectangle.angled"
        ))
        
        // 2. Favorites Smart Album
        let favCollections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumFavorites,
            options: nil
        )
        if let fav = favCollections.firstObject {
            let favAssets = PHAsset.fetchAssets(in: fav, options: allOptions)
            albums.append(MosaicAlbumItem(
                id: "favorites",
                title: fav.localizedTitle ?? "Favorites",
                count: favAssets.count,
                iconName: "heart.fill"
            ))
        }
        
        // 3. User Albums
        let userAlbums = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: nil
        )
        userAlbums.enumerateObjects { collection, _, _ in
            let assets = PHAsset.fetchAssets(in: collection, options: allOptions)
            let title = collection.localizedTitle ?? "Album"
            albums.append(MosaicAlbumItem(
                id: collection.localIdentifier,
                title: title,
                count: assets.count,
                iconName: "folder"
            ))
        }
        
        return albums
    }
    
    // MARK: - Candidate Enumeration
    
    public func enumerateCandidates(progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> [MosaicCandidateItem] {
        guard isConfigured else { return [] }
        
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        
        let fetchResult: PHFetchResult<PHAsset>
        if selectedAlbumID == "all" {
            fetchResult = PHAsset.fetchAssets(with: fetchOptions)
        } else if selectedAlbumID == "favorites" {
            let favs = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum,
                subtype: .smartAlbumFavorites,
                options: nil
            )
            if let fav = favs.firstObject {
                fetchResult = PHAsset.fetchAssets(in: fav, options: fetchOptions)
            } else {
                fetchResult = PHAsset.fetchAssets(with: fetchOptions)
            }
        } else {
            let collections = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [selectedAlbumID],
                options: nil
            )
            if let coll = collections.firstObject {
                fetchResult = PHAsset.fetchAssets(in: coll, options: fetchOptions)
            } else {
                fetchResult = PHAsset.fetchAssets(with: fetchOptions)
            }
        }
        
        let total = fetchResult.count
        var items: [MosaicCandidateItem] = []
        items.reserveCapacity(total)
        
        for i in 0..<total {
            let asset = fetchResult.object(at: i)
            let item = MosaicCandidateItem(
                id: asset.localIdentifier,
                displayName: "Photo \(i + 1)",
                sourceProviderID: id,
                originalURL: nil
            )
            items.append(item)
            
            if (i + 1) % 500 == 0 || i == total - 1 {
                progress?(i + 1, total)
            }
        }
        
        return items
    }
    
    // MARK: - Fast 16x16 Candidate Thumbnail Loading
    
    public func loadCandidateThumbnail(for item: MosaicCandidateItem, tileAspect: CGFloat) async throws -> Data? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let asset = assets.firstObject else { return nil }
        
        return try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = false // ⚡️ Local thumbnail database only! Zero network traffic!
            options.deliveryMode = .fastFormat
            options.resizeMode = .fast
            options.isSynchronous = false
            
            let resumed = OSAllocatedUnfairLock(initialState: false)
            // Ask for the whole photo (aspect fit) and crop it ourselves, exactly like local files,
            // so both sources match against the region the renderer will actually show.
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 64, height: 64),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let shouldResume = resumed.withLock { state -> Bool in
                    if state { return false }
                    state = true
                    return true
                }
                guard shouldResume else { return }
                
                if (info?[PHImageCancelledKey] as? Bool) == true {
                    continuation.resume(returning: nil)
                    return
                }
                guard let cgImg = image?.cgImageBridge else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: ImageLoader.candidatePixels(from: cgImg, tileAspect: tileAspect))
            }
        }
    }
    
    // MARK: - Display Thumbnail Loading (64px - 140px)
    
    public func loadDisplayThumbnail(for item: MosaicCandidateItem, maxPixelSize: Int = 140) async throws -> CGImage? {
        return try await loadDisplayThumbnail(byIdentifier: item.id, maxPixelSize: maxPixelSize)
    }
    
    public func loadDisplayThumbnail(byIdentifier id: String, maxPixelSize: Int = 140) async throws -> CGImage? {
        let key = "\(id)_\(maxPixelSize)" as NSString
        if let cached = displayThumbCache.object(forKey: key) {
            return cached
        }
        
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let asset = assets.firstObject else { return nil }
        
        return try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true // Allow low-res cloud download if local thumbnail missing
            options.deliveryMode = .fastFormat
            options.resizeMode = .fast
            options.isSynchronous = false
            
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let targetSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { [weak self] image, info in
                let shouldResume = resumed.withLock { state -> Bool in
                    if state { return false }
                    state = true
                    return true
                }
                guard shouldResume else { return }
                
                if (info?[PHImageCancelledKey] as? Bool) == true {
                    continuation.resume(returning: nil)
                    return
                }
                guard let cgImg = image?.cgImageBridge else {
                    continuation.resume(returning: nil)
                    return
                }
                let cost = cgImg.bytesPerRow * cgImg.height
                self?.displayThumbCache.setObject(cgImg, forKey: key, cost: cost)
                continuation.resume(returning: cgImg)
            }
        }
    }
    
    // Synchronous display thumbnail fetch (returns cached version or schedules request)
    public func cachedDisplayThumbnail(byIdentifier id: String, maxPixelSize: Int = 140) -> CGImage? {
        let key = "\(id)_\(maxPixelSize)" as NSString
        if let cached = displayThumbCache.object(forKey: key) {
            return cached
        }
        
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let asset = assets.firstObject else { return nil }
        
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isSynchronous = true
        
        var result: CGImage? = nil
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: maxPixelSize, height: maxPixelSize),
            contentMode: .aspectFill,
            options: options
        ) { [weak self] image, _ in
            guard let cgImg = image?.cgImageBridge else {
                return
            }
            let cost = cgImg.bytesPerRow * cgImg.height
            self?.displayThumbCache.setObject(cgImg, forKey: key, cost: cost)
            result = cgImg
        }
        return result
    }
    
    // MARK: - Full Resolution Loading (Winning Tiles & High-Res Export)
    
    public func loadFullResolutionImage(for item: MosaicCandidateItem) async throws -> CGImage? {
        return try await loadFullResolutionImage(byIdentifier: item.id)
    }
    
    public func loadFullResolutionImage(byIdentifier id: String) async throws -> CGImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let asset = assets.firstObject else { return nil }
        
        return try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true // Download full res from iCloud if needed
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            
            let resumed = OSAllocatedUnfairLock(initialState: false)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: PHImageManagerMaximumSize,
                contentMode: .default,
                options: options
            ) { image, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true {
                    return
                }
                let shouldResume = resumed.withLock { state -> Bool in
                    if state { return false }
                    state = true
                    return true
                }
                guard shouldResume else { return }
                
                if (info?[PHImageCancelledKey] as? Bool) == true {
                    continuation.resume(returning: nil)
                    return
                }
                guard let cgImg = image?.cgImageBridge else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: cgImg)
            }
        }
    }
    
    /// Synchronous high-quality fetch for export rendering (supports iCloud download without polluting L1 thumbnail cache).
    public func loadExportImage(byIdentifier id: String, targetPixelSize: Int) -> CGImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let asset = assets.firstObject else { return nil }
        
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isSynchronous = true
        
        var result: CGImage? = nil
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: targetPixelSize, height: targetPixelSize),
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            result = image?.cgImageBridge
        }
        return result
    }
    
    #if os(iOS)
    @MainActor
    public static func presentLimitedLibraryPicker(completion: (@MainActor @Sendable () -> Void)? = nil) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              let root = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController else {
            return
        }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in
            Task { @MainActor in
                completion?()
            }
        }
    }
    #endif
}
