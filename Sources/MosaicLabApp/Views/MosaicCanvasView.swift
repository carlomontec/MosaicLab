import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import PhotosUI
#endif
import CoreGraphics
import ImageIO
import MosaicLabKit

public struct MosaicCanvasView: View {
    @EnvironmentObject private var viewModel: MosaicViewModel
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var emptyCanvasPhotoItem: PhotosPickerItem?
    @State private var isCanvasTargetFileImporterPresented = false
    #endif
    
    public init() {}
    
    public var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.platformCanvasBackground
                    .edgesIgnoringSafeArea(.all)
                
                if viewModel.targetCGImage != nil {
                    MosaicRepresentable(
                        canvasVersion: viewModel.canvasVersion,
                        engine: viewModel.engine,
                        targetImage: viewModel.targetCGImage,
                        blendOpacity: viewModel.blendOpacity,
                        strokeWidth: viewModel.canvasStrokeWidth,
                        strokeColor: viewModel.strokeColor,
                        colorTransferStrength: viewModel.colorTransferStrength,
                        isMonochrome: (viewModel.colorMetric == .monochrome),
                        onTileTapped: { tile in
                            viewModel.selectedTile = tile
                        },
                        onPan: { delta in
                            viewModel.panOffset = CGSize(
                                width: viewModel.panOffset.width + delta.width,
                                height: viewModel.panOffset.height + delta.height
                            )
                            viewModel.dragBaseOffset = viewModel.panOffset
                        },
                        onMagnify: { factor in
                            viewModel.zoomScale = max(0.25, min(4.0, viewModel.zoomScale * (1.0 + factor)))
                        },
                        onZoomToFit: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                viewModel.zoomToFit()
                            }
                        }
                    )
                    // Click vs. drag is told apart inside the platform view: a click opens the
                    // tile, a drag pans (reported through onPan).
                    .scaleEffect(viewModel.zoomScale)
                    .offset(viewModel.panOffset)
                    .padding(20)
                    .shadow(color: .black.opacity(0.2), radius: 8, x: 0, y: 3)
                    
                    // Floating Controls Bar (Zoom + Blend + Color Transfer)
                    VStack {
                        Spacer()
                        #if os(macOS)
                        regularSingleRowHUD
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 2)
                            .padding(.bottom, 16)
                        #else
                        if horizontalSizeClass == .compact {
                            compactTwoRowHUD
                        } else {
                            ViewThatFits(in: .horizontal) {
                                regularSingleRowHUD
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 2)
                                    .padding(.bottom, 16)
                                
                                compactTwoRowHUD
                            }
                        }
                        #endif
                    }
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary.opacity(0.5))
                        Text("No Mosaic Loaded")
                            .font(.title3)
                            .foregroundColor(.secondary)
                        #if os(macOS)
                        Text("Drag a picture or a .mosaiclab project here to start.")
                            .font(.callout)
                            .foregroundColor(.secondary.opacity(0.8))
                        #else
                        Text("Pick a target photo or open a .mosaiclab project to start.")
                            .font(.callout)
                            .foregroundColor(.secondary.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        
                        VStack(spacing: 10) {
                            PhotosPicker(selection: $emptyCanvasPhotoItem, matching: .images) {
                                Label("Pick Target Photo", systemImage: "photo.badge.plus")
                            }
                            .buttonStyle(.borderedProminent)
                            
                            HStack(spacing: 10) {
                                Button {
                                    isCanvasTargetFileImporterPresented = true
                                } label: {
                                    Label("Choose from Files...", systemImage: "folder")
                                }
                                .buttonStyle(.bordered)
                                
                                Button {
                                    viewModel.requestOpenProjectPrompt()
                                } label: {
                                    Label("Open Project...", systemImage: "doc")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.top, 4)
                        #endif
                    }
                }
                
                if viewModel.isCanvasDropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .background(Color.accentColor.opacity(0.08))
                        .padding(12)
                        .overlay(
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 40))
                                    .foregroundColor(.accentColor)
                                Text("Drop Project (.mosaiclab) or Target Image")
                                    .font(.headline)
                                    .foregroundColor(.accentColor)
                            }
                        )
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $viewModel.isCanvasDropTargeted) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let fileURL = url else { return }
                    DispatchQueue.main.async {
                        let ext = fileURL.pathExtension.lowercased()
                        if ext == "mosaiclab" || ext == "macosaix" {
                            viewModel.openProject(from: fileURL)
                        } else {
                            viewModel.proposeLayoutChange(description: "New Target Image (\(fileURL.lastPathComponent))") {
                                viewModel.setTargetImage(from: fileURL)
                            }
                        }
                    }
                }
                return true
            }
            #if !os(macOS)
            .onChange(of: emptyCanvasPhotoItem) { newItem in
                guard let item = newItem else { return }
                emptyCanvasPhotoItem = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                        await MainActor.run {
                            viewModel.proposeLayoutChange(description: "New Target Photo") {
                                viewModel.setTargetImage(data: data, suggestedFilename: "target.\(ext)")
                            }
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $isCanvasTargetFileImporterPresented,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    viewModel.proposeLayoutChange(description: "New Target Image (\(url.lastPathComponent))") {
                        viewModel.importTargetImageFromFiles(url)
                    }
                }
            }
            #endif
        }
    }
    
    @ViewBuilder
    private var regularSingleRowHUD: some View {
        HStack(spacing: 14) {
            // Zoom Section
            HStack(spacing: 6) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        viewModel.zoomScale = max(0.25, viewModel.zoomScale - 0.25)
                    }
                }) {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
                .help("Zoom Out")
                
                Slider(value: $viewModel.zoomScale, in: 0.25...4.0)
                    .frame(width: 90)
                
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        viewModel.zoomScale = min(4.0, viewModel.zoomScale + 0.25)
                    }
                }) {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
                .help("Zoom In")
                
                Text("\(Int(viewModel.zoomScale * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 36, alignment: .trailing)
                
                Button("Fit") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewModel.zoomToFit()
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help("Reset Zoom & Centering")
            }
            
            Divider()
                .frame(height: 16)
            
            // Blend Slider Section
            HStack(spacing: 6) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Blend:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Slider(value: $viewModel.blendOpacity, in: 0.0...1.0)
                    .frame(width: 70)
                Text("\(Int(viewModel.blendOpacity * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 30, alignment: .trailing)
            }
            
            Divider()
                .frame(height: 16)
            
            // Color Transfer Slider Section
            HStack(spacing: 6) {
                Image(systemName: "paintpalette")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Transfer:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Slider(value: $viewModel.colorTransferStrength, in: 0.0...1.0)
                    .frame(width: 70)
                Text("\(Int(viewModel.colorTransferStrength * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 30, alignment: .trailing)
                
                if viewModel.colorTransferStrength > 0.0 {
                    Button(action: {
                        viewModel.colorTransferStrength = 0.0
                    }) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Reset color transfer to 0%")
                }
                
                Button(action: {
                    viewModel.showingColorTransferInfo.toggle()
                }) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Learn about Reinhard Perceptual Color Transfer & Academic Citations")
                .popover(isPresented: $viewModel.showingColorTransferInfo, arrowEdge: .top) {
                    ColorTransferInfoView {
                        viewModel.showingColorTransferInfo = false
                    }
                }
            }
            .help("Reinhard Perceptual Color Transfer: statistically harmonizes photo colors with the target image")
            
            Divider()
                .frame(height: 16)
            
            // Tile outline visibility (canvas only; export decides separately)
            Button(action: {
                viewModel.showTileOutlines.toggle()
            }) {
                Image(systemName: viewModel.showTileOutlines ? "square.grid.3x3.fill" : "square.grid.3x3")
                    .font(.caption)
                    .foregroundColor(viewModel.showTileOutlines && viewModel.strokeWidth > 0 ? .accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.strokeWidth <= 0)
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .help(viewModel.strokeWidth <= 0
                  ? "Tile outlines are off (set a width under Tile Outlines in the sidebar)"
                  : (viewModel.showTileOutlines ? "Hide tile outlines on the canvas (⇧⌘L)" : "Show tile outlines on the canvas (⇧⌘L)"))
            
            // Refresh Preview Button
            Button(action: {
                viewModel.refreshPreview()
            }) {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
                    .foregroundColor(viewModel.isRunning ? .secondary.opacity(0.3) : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isRunning)
            .help(viewModel.isRunning ? "Matching in progress..." : "Refresh Preview (re-cache thumbnails)")
        }
    }
    
    #if !os(macOS)
    @ViewBuilder
    private var compactTwoRowHUD: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        viewModel.zoomScale = max(0.25, viewModel.zoomScale - 0.25)
                    }
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
                
                Text("\(Int(viewModel.zoomScale * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(minWidth: 36)
                
                Button("Fit") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewModel.zoomToFit()
                    }
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
                
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        viewModel.zoomScale = min(4.0, viewModel.zoomScale + 0.25)
                    }
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
                
                Spacer()
                
                Button {
                    viewModel.showTileOutlines.toggle()
                } label: {
                    Image(systemName: viewModel.showTileOutlines ? "square.grid.3x3.fill" : "square.grid.3x3")
                        .font(.subheadline)
                        .foregroundColor(viewModel.showTileOutlines && viewModel.strokeWidth > 0 ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.strokeWidth <= 0)
                
                Button {
                    viewModel.refreshPreview()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline)
                        .foregroundColor(viewModel.isRunning ? .secondary.opacity(0.3) : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isRunning)
                
                Button {
                    viewModel.showingColorTransferInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $viewModel.showingColorTransferInfo) {
                    ColorTransferInfoView {
                        viewModel.showingColorTransferInfo = false
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Slider(value: $viewModel.blendOpacity, in: 0.0...1.0)
                    Text("\(Int(viewModel.blendOpacity * 100))%")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }
                
                Divider()
                    .frame(height: 16)
                
                HStack(spacing: 4) {
                    Image(systemName: "paintpalette")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Slider(value: $viewModel.colorTransferStrength, in: 0.0...1.0)
                    Text("\(Int(viewModel.colorTransferStrength * 100))%")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 2)
        .frame(maxWidth: 420)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
    #endif
}

/// Draws the mosaic into a top-left-origin view context (flipped NSView or UIView), aspect-fit.
/// Never builds the mosaic itself: it blits the compositor's latest image, or the target while the
/// first image is still being composited, so drawing stays cheap on the main thread.
private func drawMosaicCanvas(
    in context: CGContext,
    bounds: CGRect,
    compositor: MosaicCanvasCompositor,
    engine: MosaicEngine?,
    target: CGImage?,
    canvasVersion: Int,
    blendOpacity: Double,
    strokeWidth: Double,
    strokeColor: String,
    colorTransferStrength: Double,
    isMonochrome: Bool
) {
    guard let engine = engine, let target = target else { return }
    let mSize = engine.mosaicSize
    guard mSize.width > 0, mSize.height > 0 else { return }
    
    let scale = min(bounds.width / mSize.width, bounds.height / mSize.height)
    let originX = (bounds.width - mSize.width * scale) / 2.0
    let originY = (bounds.height - mSize.height * scale) / 2.0
    let isMono = isMonochrome || engine.metric == .monochrome
    
    let request = MosaicCanvasCompositor.Request(
        engine: engine,
        target: target,
        canvasVersion: canvasVersion,
        settings: MosaicCanvasSettings(
            isMonochrome: isMono,
            colorTransferStrength: colorTransferStrength,
            strokeWidth: strokeWidth,
            strokeColor: strokeColor
        ),
        displayScale: scale
    )
    let displayTarget = compositor.displayTarget(target, monochrome: isMono)
    let mosaicImage = compositor.currentImage(for: request) ?? displayTarget
    let fullRect = CGRect(origin: .zero, size: mSize)
    
    context.saveGState()
    context.translateBy(x: originX, y: originY)
    context.scaleBy(x: scale, y: scale)
    drawUpright(mosaicImage, in: fullRect, context: context)
    if blendOpacity > 0.01 {
        context.saveGState()
        context.setAlpha(CGFloat(blendOpacity))
        drawUpright(displayTarget, in: fullRect, context: context)
        context.restoreGState()
    }
    context.restoreGState()
}

private func drawUpright(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1.0, y: -1.0)
    context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    context.restoreGState()
}

#if os(macOS)
private struct MosaicRepresentable: NSViewRepresentable {
    let canvasVersion: Int
    let engine: MosaicEngine?
    let targetImage: CGImage?
    let blendOpacity: Double
    let strokeWidth: Double
    let strokeColor: String
    let colorTransferStrength: Double
    let isMonochrome: Bool
    let onTileTapped: (MosaicTile) -> Void
    let onPan: (CGSize) -> Void
    let onMagnify: (CGFloat) -> Void
    let onZoomToFit: () -> Void
    
    func makeNSView(context: Context) -> NSMosaicView {
        let view = NSMosaicView()
        view.onTileTapped = onTileTapped
        view.onPan = onPan
        view.onMagnify = onMagnify
        return view
    }
    
    func updateNSView(_ nsView: NSMosaicView, context: Context) {
        nsView.canvasVersion = canvasVersion
        nsView.engine = engine
        nsView.targetImage = targetImage
        nsView.blendOpacity = blendOpacity
        nsView.strokeWidth = strokeWidth
        nsView.strokeColor = strokeColor
        nsView.colorTransferStrength = colorTransferStrength
        nsView.isMonochrome = isMonochrome
        nsView.onTileTapped = onTileTapped
        nsView.onPan = onPan
        nsView.onMagnify = onMagnify
        nsView.needsDisplay = true
    }
}

private final class NSMosaicView: NSView {
    var canvasVersion: Int = 0
    var engine: MosaicEngine?
    var targetImage: CGImage?
    var blendOpacity: Double = 0.0
    var strokeWidth: Double = 0.5
    var strokeColor: String = "black"
    var colorTransferStrength: Double = 0.0
    var isMonochrome: Bool = false
    var onTileTapped: ((MosaicTile) -> Void)?
    var onPan: ((CGSize) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    
    /// Shared, off-main-thread canvas renderer; `draw` only blits its latest image.
    private lazy var compositor = MosaicCanvasCompositor { [weak self] in
        self?.needsDisplay = true
    }
    
    override var isFlipped: Bool { true }
    
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }
    
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let factor = event.scrollingDeltaY * 0.005
            onMagnify?(factor)
        } else {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            onPan?(CGSize(width: dx, height: dy))
        }
    }
    
    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }
    
    // MARK: Click vs. drag
    
    /// Movement (in points) after which a press counts as a drag (pan) instead of a click.
    private static let dragThreshold: CGFloat = 4
    private var pressLocation: CGPoint?
    private var lastDragLocation: CGPoint?
    private var isPanning = false
    
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
    
    override func mouseDown(with event: NSEvent) {
        pressLocation = event.locationInWindow
        lastDragLocation = event.locationInWindow
        isPanning = false
    }
    
    override func mouseDragged(with event: NSEvent) {
        guard let start = pressLocation, let last = lastDragLocation else { return }
        let p = event.locationInWindow
        if !isPanning {
            guard hypot(p.x - start.x, p.y - start.y) >= Self.dragThreshold else { return }
            isPanning = true
            NSCursor.closedHand.push()
        }
        // Window coordinates grow upward; the canvas offset grows downward.
        onPan?(CGSize(width: p.x - last.x, height: -(p.y - last.y)))
        lastDragLocation = p
    }
    
    override func mouseUp(with event: NSEvent) {
        defer {
            pressLocation = nil
            lastDragLocation = nil
        }
        if isPanning {
            isPanning = false
            NSCursor.pop()
            return
        }
        selectTile(at: convert(event.locationInWindow, from: nil))
    }
    
    /// Opens the tile under `location` (view coordinates), if any.
    private func selectTile(at location: CGPoint) {
        guard let engine = self.engine else { return }
        let mSize = engine.mosaicSize
        guard mSize.width > 0, mSize.height > 0 else { return }
        let scale = min(bounds.width / mSize.width, bounds.height / mSize.height)
        let drawOriginX = (bounds.width - mSize.width * scale) / 2.0
        let drawOriginY = (bounds.height - mSize.height * scale) / 2.0
        let mosaicPoint = CGPoint(
            x: (location.x - drawOriginX) / scale,
            y: (location.y - drawOriginY) / scale
        )
        if let tile = engine.tiles.first(where: { $0.geometry.outline.contains(mosaicPoint) }) {
            onTileTapped?(tile)
        }
    }
    
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawMosaicCanvas(
            in: context, bounds: bounds, compositor: compositor, engine: engine, target: targetImage,
            canvasVersion: canvasVersion, blendOpacity: blendOpacity, strokeWidth: strokeWidth,
            strokeColor: strokeColor, colorTransferStrength: colorTransferStrength, isMonochrome: isMonochrome
        )
    }
}
#else
private struct MosaicRepresentable: UIViewRepresentable {
    let canvasVersion: Int
    let engine: MosaicEngine?
    let targetImage: CGImage?
    let blendOpacity: Double
    let strokeWidth: Double
    let strokeColor: String
    let colorTransferStrength: Double
    let isMonochrome: Bool
    let onTileTapped: (MosaicTile) -> Void
    let onPan: (CGSize) -> Void
    let onMagnify: (CGFloat) -> Void
    let onZoomToFit: () -> Void
    
    func makeUIView(context: Context) -> UIMosaicView {
        let view = UIMosaicView()
        view.onTileTapped = onTileTapped
        view.onPan = onPan
        view.onMagnify = onMagnify
        view.onZoomToFit = onZoomToFit
        return view
    }
    
    func updateUIView(_ uiView: UIMosaicView, context: Context) {
        uiView.canvasVersion = canvasVersion
        uiView.engine = engine
        uiView.targetImage = targetImage
        uiView.blendOpacity = blendOpacity
        uiView.strokeWidth = strokeWidth
        uiView.strokeColor = strokeColor
        uiView.colorTransferStrength = colorTransferStrength
        uiView.isMonochrome = isMonochrome
        uiView.onTileTapped = onTileTapped
        uiView.onPan = onPan
        uiView.onMagnify = onMagnify
        uiView.onZoomToFit = onZoomToFit
        uiView.setNeedsDisplay()
    }
}

private final class UIMosaicView: UIView, UIGestureRecognizerDelegate {
    var canvasVersion: Int = 0
    var engine: MosaicEngine?
    var targetImage: CGImage?
    var blendOpacity: Double = 0.0
    var strokeWidth: Double = 0.5
    var strokeColor: String = "black"
    var colorTransferStrength: Double = 0.0
    var isMonochrome: Bool = false
    var onTileTapped: ((MosaicTile) -> Void)?
    var onPan: ((CGSize) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    var onZoomToFit: (() -> Void)?
    
    /// Shared, off-main-thread canvas renderer; `draw` only blits its latest image.
    private lazy var compositor = MosaicCanvasCompositor { [weak self] in
        self?.setNeedsDisplay()
    }
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        
        let doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTapGesture)
        
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tapGesture.require(toFail: doubleTapGesture)
        addGestureRecognizer(tapGesture)
        
        // One- or two-finger drag pans simultaneously with pinch-to-zoom.
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.minimumNumberOfTouches = 1
        panGesture.maximumNumberOfTouches = 2
        panGesture.delegate = self
        addGestureRecognizer(panGesture)
        
        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let isPanOrPinchA = gestureRecognizer is UIPinchGestureRecognizer || gestureRecognizer is UIPanGestureRecognizer
        let isPanOrPinchB = otherGestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPanGestureRecognizer
        return isPanOrPinchA && isPanOrPinchB
    }
    
    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        let factor = gesture.scale - 1.0
        gesture.scale = 1.0
        onMagnify?(factor)
    }
    
    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        onZoomToFit?()
    }
    
    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        // Report incremental movement in window coordinates (unaffected by the canvas zoom).
        let coordView = window ?? superview
        let t = gesture.translation(in: coordView)
        onPan?(CGSize(width: t.x, height: t.y))
        gesture.setTranslation(.zero, in: coordView)
    }
    
    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let engine = self.engine else { return }
        let location = gesture.location(in: self)
        let mSize = engine.mosaicSize
        guard mSize.width > 0, mSize.height > 0 else { return }
        let scale = min(bounds.width / mSize.width, bounds.height / mSize.height)
        let drawOriginX = (bounds.width - mSize.width * scale) / 2.0
        let drawOriginY = (bounds.height - mSize.height * scale) / 2.0
        
        let mosaicPoint = CGPoint(
            x: (location.x - drawOriginX) / scale,
            y: (location.y - drawOriginY) / scale
        )
        for tile in engine.tiles {
            if tile.geometry.outline.contains(mosaicPoint) {
                onTileTapped?(tile)
                return
            }
        }
    }
    
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        drawMosaicCanvas(
            in: context, bounds: bounds, compositor: compositor, engine: engine, target: targetImage,
            canvasVersion: canvasVersion, blendOpacity: blendOpacity, strokeWidth: strokeWidth,
            strokeColor: strokeColor, colorTransferStrength: colorTransferStrength, isMonochrome: isMonochrome
        )
    }
}
#endif
