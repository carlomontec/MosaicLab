# MosaicLab iOS & iPadOS 16+ Port — Architecture & Implementation Plan

> **Branch**: `feat/ios-ipados-port` (branched from `main` at `908717d`, right after `v0.3.0` + App Sandbox prep)
> **Minimum Target**: iOS / iPadOS 16.0 (`TARGETED_DEVICE_FAMILY = "1,2"`, Universal iPhone & iPad)
> **Status**: **Phase 1 Complete** (green iOS Simulator build + 35/35 macOS tests passing)

---

## 1. Current State & Build Topology

### Project Structure
- [`Package.swift`](../Package.swift) remains intact for macOS `swift test`, `mosaiclab-cli`, and [`scripts/bundle_app.sh`](../scripts/bundle_app.sh).
- [`MosaicLab.xcodeproj`](../MosaicLab.xcodeproj/project.pbxproj) wraps the local Swift package `MosaicLabKit` (`relativePath = "."`) and compiles [`Sources/MosaicLabApp`](../Sources/MosaicLabApp) for iOS & iPadOS (`IPHONEOS_DEPLOYMENT_TARGET = 16.0`, `SUPPORTS_MACCATALYST = NO`).
- iOS-only resources live outside `Sources/` under [`AppStore/iOS/`](../AppStore/iOS) so SwiftPM on macOS never warns about unhandled resources:
  - [`AppStore/iOS/Info.plist`](../AppStore/iOS/Info.plist): `NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription` (required for Save to Photos), `UILaunchScreen`, `LSRequiresIPhoneOS`, `LSSupportsOpeningDocumentsInPlace`, `UIFileSharingEnabled`, iPhone & iPad orientations, `.mosaiclab` `UTExportedTypeDeclarations`, and `ITSAppUsesNonExemptEncryption = false`.
  - [`AppStore/iOS/MosaicLab-iOS.entitlements`](../AppStore/iOS/MosaicLab-iOS.entitlements): Empty iOS entitlements plist. **Do not** reuse [`AppStore/MosaicLab.entitlements`](../AppStore/MosaicLab.entitlements) for iOS—it contains macOS-only App Sandbox keys (`com.apple.security.app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `personal-information.photos-library`) that fail iOS provisioning and App Store validation.
  - [`AppStore/PrivacyInfo.xcprivacy`](../AppStore/PrivacyInfo.xcprivacy): Shared privacy manifest (`UserDefaults` `CA92.1`, `SystemBootTime` `35F9.1`, `FileTimestamp` `C617.1`, `NSPrivacyTracking = false`) included in the iOS Copy Bundle Resources phase.
  - [`AppStore/iOS/Assets.xcassets`](../AppStore/iOS/Assets.xcassets): Universal `1024×1024` `AppIcon` generated from [`docs/AppIcon.png`](../docs/AppIcon.png).

### Phase 1 Completed Fixes
- Replaced `Color(nsColor: .windowBackgroundColor)` with `Color.platformWindowBackground` in `MainWindowView.swift`.
- Added `#else` `saveProjectAsPrompt(completion:)` stub in `MosaicViewModel.swift` (to be backed by `.fileExporter` in Phase 2).
- Guarded `.toggleStyle(.checkbox)` (`#if os(macOS)` / `#else .toggleStyle(.switch)`) in `SidebarView.swift`.
- Guarded `NSWorkspace.shared.activateFileViewerSelecting` in `TileDetailPopover.swift` with `#if os(macOS)`.
- Replaced `NSWorkspace.shared.open` + `.buttonStyle(.link)` with cross-platform SwiftUI `Link` in `AboutView.swift`.

---

## 2. Phase 2: Core iOS System Integration & Memory Safety

### 2.1 `PlatformCompatibility.swift` & `ApplePhotosSource.swift`
1. **Image Orientation & `CIImage` Fix** (`Sources/MosaicLabKit/Platform/PlatformCompatibility.swift`):
   - Currently `uiImage.cgImage` drops `UIImage.imageOrientation` (rotating portrait iPhone photos sideways) and returns `nil` for `CIImage`-backed `UIImage`s.
   - Normalize via `CGContext` / `UIGraphicsImageRenderer` when `imageOrientation != .up` (and render `CIImage` via `CIContext`) so `cgImageBridge` always returns an upright `CGImage`.
2. **PhotoKit Hardening** (`Sources/MosaicLabKit/ApplePhotosSource.swift`):
   - Guard all `withCheckedThrowingContinuation` closures against duplicate callbacks or `PHImageCancelledKey` so continuations are never resumed twice.
   - Add a helper for `PHPhotoLibrary.shared().presentLimitedLibraryPicker(from:)` when `PHAuthorizationStatus == .limited`.
   - In `cachedDisplayThumbnail` / high-res export fetch (`MosaicRenderer.swift`), allow `.highQualityFormat` + `resizeMode = .exact` + `isNetworkAccessAllowed = true` during export so iCloud-optimized photos render sharply rather than failing or using low-res placeholders.

### 2.2 Jetsam & Memory Hardening (Critical on 4 GB–8 GB iOS Devices)
1. **Real Jetsam Headroom in `MemoryChecker.swift`**:
   - `host_statistics64` reports global device free pages, not the per-app iOS jetsam limit.
   - Under `#if os(iOS)`, import `os.proc` and use `os_proc_available_memory()` to compute remaining app memory headroom.
2. **Bounded L1 Caches**:
   - Currently `ThumbnailCache.swift` (`512 MB + 256 MB`) + `ApplePhotosSource.swift` (`150 MB`) = `918 MB`, which triggers jetsam kills on iOS.
   - Under `#if os(iOS)`, scale limits conservatively based on physical RAM (`cache`: `64–96 MB` on `<= 4 GB` / `128 MB` on `>= 6 GB`; `transferredCache`: `32–64 MB`; `ApplePhotosSource.displayThumbCache`: `32–48 MB`).
   - Lower `SourceCandidateCache.swift` iOS defaults (`maxRAMEntries = 15_000`, `maxDiskBytes = 500 MB`).
   - Bound or clear `MosaicEngine.candidateStore` after matching completes / on memory warnings when idle.
3. **Decode & Compositor Tightening**:
   - Wrap the body of `DispatchQueue.concurrentPerform` in `MosaicCanvasCompositor.swift` inside `autoreleasepool { ... }` so worker threads do not accumulate CoreGraphics/ImageIO temporaries.
   - In `MosaicViewModel.cgImageForTile(_:)`, replace full-res `CGImageSourceCreateImageAtIndex(src, 0, nil)` with `CGImageSourceCreateThumbnailAtIndex` (`maxPixelSize: 480`, `kCGImageSourceCreateThumbnailWithTransform: true`) so inspecting a 48 MP photo does not spike ~192 MB.
   - Gate/cap export pixel dimensions in `ExportSheetView.swift` / `MosaicRenderer.swift` based on `os_proc_available_memory()` on iOS.
4. **App Lifecycle & Background Tasks** (`Sources/MosaicLabApp/MosaicLabApp.swift`):
   - Add `#if os(iOS)` `UIApplicationDelegateAdaptor` handling:
     - `UNUserNotificationCenterDelegate` (foreground banner/sound notifications).
     - `UIApplication.didReceiveMemoryWarningNotification` -> purge L1 caches (`MosaicThumbnailCache.shared.clear()`, `ApplePhotosSource` cache, idle `candidateStore`).
     - `UIApplication.shared.beginBackgroundTask` wrapping active matching & export tasks so backgrounding does not corrupt SQLite WAL transactions or temp export writes.

### 2.3 Photo Sources, File Pickers, Save/Open & Export Flows
1. **Default Sources on iOS / iPadOS** (`MosaicViewModel.swift`):
   - Default `useApplePhotos = true` and `useLocalFolders = false` on iOS/iPadOS so casual users pick a target photo + an album and press **Start** immediately.
   - Keep **Files Folders** available via `.fileImporter(isPresented: $viewModel.isFolderPickerPresented, allowedContentTypes: [.folder], allowsMultipleSelection: true)` backed by `SecurityScopedAccessManager.shared.startAccessing` + persistent bookmarks (supports On My iPhone/iPad, iCloud Drive, and USB-C drives).
   - Add a `"Manage Selected Photos..."` button in `SidebarView.swift` when `photosAuthStatus == .limited`.
2. **Target Image Picking** (`TargetImageWell.swift`, `MosaicViewModel.swift`):
   - Primary: `PhotosPicker` (`PhotosUI`, iOS 16+) loading image `Data` via `loadTransferable(type: Data.self)`.
   - Add `MosaicViewModel.setTargetImage(data:suggestedFilename:)` persisting imported bytes to `Library/Application Support/MosaicLab/ImportedTargets/<uuid>.<ext>` and setting `targetImageURL` so `.mosaiclab` saving/reopening stays consistent.
   - Secondary: `.fileImporter(isPresented: $viewModel.isTargetFileImporterPresented, allowedContentTypes: [.image])` calling `SecurityScopedAccessManager.shared.startAccessing` + `setTargetImage(from:)`.
3. **Manual Tile Substitution** (`TileDetailPopover.swift`):
   - Wire `PhotosPicker` / `.fileImporter` for `chooseManualPhoto()` on iOS.
4. **Project Open / Save** (`MosaicViewModel.swift`, `MainWindowView.swift`, `MosaicLabApp.swift`):
   - Route `.onOpenURL` in `MosaicLabApp.swift` through `viewModel.requestOpenProject(from: url)` (so unsaved-changes guard applies).
   - Wire `.fileImporter` for `.mosaiclab` / `.macosaix` / `.json` projects using `SecurityScopedAccessManager` + `NSFileCoordinator` (needed for iCloud Drive files).
   - Wire `.fileExporter` for saving `.mosaiclab` archives (build archive in `tmp` asynchronously via `MosaicProjectManager.shared.saveProject`, then present `.fileExporter` via a lightweight `FileDocument`).
5. **iOS Export Destinations** (`ExportSheetView.swift`, `MosaicViewModel.swift`):
   - Render to a temporary file in `FileManager.default.temporaryDirectory`, then offer:
     - **Save to Photos**: `PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: tempURL) }`.
     - **Share / AirDrop**: `ShareLink(item: tempURL)` or `UIActivityViewController`.
     - **Save to Files**: `.fileExporter`.

---

## 3. Phase 3: Adaptive iPhone / iPad UX & Touch Canvas

### 3.1 Touch Canvas (`MosaicCanvasView.swift`)
- Add `UIPinchGestureRecognizer` to `UIMosaicView` forwarding incremental scale deltas (`let factor = gesture.scale - 1.0; gesture.scale = 1.0; onMagnify?(factor)`), plus `UIGestureRecognizerDelegate` for simultaneous pinch + pan, and double-tap `zoomToFit()`.
- Replace the wide (~680pt) single-row floating HUD bar on compact widths (`horizontalSizeClass == .compact`) with a scrollable or compact two-row HUD so Blend, Color Transfer, Zoom, Outlines, and Refresh never clip on iPhone.
- Update empty-canvas prompt copy (replace `.macosaix` references with `.mosaiclab`) and add touch-friendly `"Pick Target Photo"` / `"Open Project"` buttons.

### 3.2 Adaptive Navigation & Sheets
- **Main Navigation (`MainWindowView.swift`)**:
  - Do **not** use a 2-column `NavigationSplitView` without `selection`/`NavigationLink` on compact iPhone (it traps users on `SidebarView` with no way to reach `MosaicCanvasView`, and `preferredCompactColumn` requires iOS 17+).
  - Branch on `@Environment(\.horizontalSizeClass)`:
    - `.regular` (iPad full screen / landscape): `NavigationSplitView` with toolbars placed inside column views.
    - `.compact` (iPhone / iPad Slide Over): `NavigationStack` with `MosaicCanvasView` as root, compact top toolbar (`Controls` sheet toggle, `Play/Pause/Stop`, overflow `Menu` for Open/Save/Export/Settings/About), compact status pill, and a resizable `.sheet` (`.presentationDetents([.medium, .large])`) hosting `SidebarView`.
- **Responsive Sheets & Popovers**:
  - `MainWindowView.swift`: Use `.popover(item:)` on regular width / iPad and `.sheet(item:)` with `.presentationDetents([.medium])` on compact iPhone for `TileDetailPopover`.
  - Remove fixed desktop widths across `AboutView.swift` (`width: 480`), `SettingsView.swift` (`minWidth: 460, minHeight: 380`), `ExportSheetView.swift` (`width: 380`), `ColorTransferInfoView.swift`, `EdgeMatchingInfoView.swift`, and `QuadtreeInfoView.swift` (`width: 440`) in favor of `maxWidth` + `ScrollView` + `NavigationStack` on iOS, and update desktop-only copy (`"on your Mac"`, `~/Library/Caches`).

---

## 4. Verification Commands

```bash
# 1. Build iOS/iPadOS App for Simulator
xcodebuild build \
  -project /Users/carlo/code/Proj_MosaicLab/MosaicLab/MosaicLab.xcodeproj \
  -scheme MosaicLab \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO

# 2. Run MosaicLabKit tests on iOS Simulator
xcodebuild test \
  -scheme MosaicLabKit \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO

# 3. Verify macOS regression stays intact
swift test --package-path /Users/carlo/code/Proj_MosaicLab/MosaicLab
./MosaicLab/scripts/bundle_app.sh --sandbox
```
