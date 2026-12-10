import Foundation
import CoreGraphics
import MosaicLabKit

func printUsage() {
    print("""
    MosaicLab CLI v0.2.0 (Apple Silicon Native)
    A tool for creating high-resolution photomosaics using modern image processing algorithms.
    Engineered by Carlo Monjaraz-Tec (2026). Inspired by classic MacOSaiX.
    
    Usage:
      mosaiclab-cli --target <image> --sources <folder> [--sources <folder> ...] [options]
      mosaiclab-cli --config <run.toml> [override options]
      
    Options:
      --config <file.toml>   Load run configuration from a TOML file (CLI flags override)
      --target <path>        Target image to turn into a mosaic (HEIC, JPEG, PNG, etc.)
      --sources <folder>     Folder of source photos (repeatable for multiple folders)
      --output <path>        Output image path (default: mosaic.png)
      --shape <type>         Tile shape: rect | quadtree (default: rect)
      --across <N>           Tiles horizontally (default: 30, or base across for quadtree)
      --down <N>             Tiles vertically (default: 20, or base down for quadtree)
      --quadtree-depth <N>   Max quadtree subdivision depth 1 - 5 (default: 3)
      --quadtree-thresh <f>  Quadtree detail sensitivity threshold 0.02 - 0.50 (default: 0.15)
      --quadtree-balance <b> Enforce 2:1 balanced transitions true|false (default: true)
      --quadtree-algo <a>    Segmentation algorithm: adaptive | julia | color | variance | whole (default: julia)
      --quadtree-min-tile <N> Smallest tile dimension in pixels (default: 16)
      --quadtree-mode <m>    Detail mode for variance: edge | balanced | texture (default: balanced)
      --max-reuse <N>        Maximum times any photo can be reused (default: 0 = unlimited)
      --min-distance <N>     Minimum tile distance between identical photos (default: 2)
      --width <pixels>       Output mosaic pixel width (default: 2400)
      --stroke <pixels>      Tile border stroke width (default: 0.0)
      --stroke-color <c>     Tile outline stroke color: black | white (default: black)
      --color-transfer <f>   Reinhard perceptual color transfer 0.0 - 1.0 (default: 0.0)
      --edge-weight <f>      Edge-aware directional matching 0.0 - 1.0 (default: 0.0)
      --metric <type>        Color metric: riemersma | rgb | monochrome (default: riemersma)
      --force                Bypass memory safety check if estimated RAM is very high
      --help                 Show this help message
    """)
}

struct ParsedArguments {
    var values: [String: String] = [:]
    var sources: [String] = []
    var flags: Set<String> = []
}

func parseArguments() -> ParsedArguments {
    var parsed = ParsedArguments()
    var key: String? = nil

    for arg in CommandLine.arguments.dropFirst() {
        if arg.hasPrefix("--") {
            let name = String(arg.dropFirst(2))
            parsed.flags.insert(name)
            key = name
        } else if let k = key {
            if k == "sources" {
                parsed.sources.append(arg)
            } else {
                parsed.values[k] = arg
            }
            key = nil
        }
    }
    return parsed
}

func main() async {
    let parsed = parseArguments()
    let args = parsed.values

    if parsed.flags.contains("help") || (args.isEmpty && parsed.sources.isEmpty && parsed.flags.isEmpty) {
        printUsage()
        exit(0)
    }

    var config = MosaicRunConfig()
    if let configPath = args["config"] {
        let configURL = URL(fileURLWithPath: configPath)
        do {
            let tomlText = try String(contentsOf: configURL, encoding: .utf8)
            config = try MosaicRunConfig.parseTOML(tomlText)
        } catch {
            print("Error loading config '\(configPath)': \(error.localizedDescription)")
            exit(1)
        }
    }

    // Apply CLI overrides on top of TOML configuration
    if let v = args["target"] { config.target = v }
    if !parsed.sources.isEmpty { config.sources = parsed.sources }
    if let v = args["output"] { config.output = v }
    if let v = args["shape"] { config.shape = v }
    if let v = args["across"], let n = Int(v) { config.across = n }
    if let v = args["down"], let n = Int(v) { config.down = n }
    if let v = args["max-reuse"], let n = Int(v) { config.maxReuse = n }
    if let v = args["min-distance"], let n = Int(v) { config.minDistance = n }
    if let v = args["width"], let n = Int(v) { config.width = n }
    if let v = args["stroke"], let n = Double(v) { config.stroke = n }
    if let v = args["stroke-color"] { config.strokeColor = v }
    if let v = args["color-transfer"], let n = Double(v) { config.colorTransfer = n }
    if let v = args["edge-weight"], let n = Double(v) { config.edgeWeight = n }
    if let v = args["quadtree-depth"], let n = Int(v) { config.quadtreeDepth = n }
    if let v = (args["quadtree-thresh"] ?? args["quadtree-threshold"]), let n = Double(v) { config.quadtreeThreshold = n }
    if let v = args["quadtree-balance"] {
        config.quadtreeBalance = (v.lowercased() != "false" && v != "0")
    }
    if let v = args["quadtree-algo"] { config.quadtreeAlgorithm = v }
    if let v = args["quadtree-min-tile"], let n = Int(v) { config.quadtreeMinTile = n }
    if let v = args["quadtree-mode"] { config.quadtreeMode = v }
    if let v = args["metric"] { config.metric = v }

    guard !config.target.isEmpty else {
        print("Error: --target (or 'target' in --config) is required.")
        printUsage()
        exit(1)
    }

    guard !config.sources.isEmpty else {
        print("Error: at least one --sources folder (or 'sources' in --config) is required.")
        printUsage()
        exit(1)
    }

    let targetPath = config.target
    let outputPath = config.output
    let shapeStr = config.shape.lowercased()
    let across = config.across
    let down = config.down
    let maxReuse = config.maxReuse
    let minDistance = config.minDistance
    let outputWidth = config.width
    let strokeWidth = Float(config.stroke)
    let strokeColor = config.strokeColor.lowercased() == "white" ? "white" : "black"
    let colorTransfer = max(0.0, min(1.0, Float(config.colorTransfer)))
    let edgeWeight = max(0.0, min(1.0, Float(config.edgeWeight)))
    let quadtreeDepth = max(1, min(5, config.quadtreeDepth))
    let quadtreeThreshold = max(0.01, min(1.0, Float(config.quadtreeThreshold)))
    let quadtreeBalanced = config.quadtreeBalance
    let quadtreeAlgoStr = config.quadtreeAlgorithm.lowercased()
    let quadtreeAlgo: MosaicQuadtreeAlgorithm = {
        switch quadtreeAlgoStr {
        case "color", "colorrange", "rgb": return .colorRange
        case "variance", "hybrid": return .variance
        case "whole", "wholecanvas", "canvas": return .wholeCanvas
        case "adaptive", "error", "auto": return .adaptive
        default: return .juliaRange
        }
    }()
    let quadtreeMinTileDim = max(4.0, min(128.0, Float(config.quadtreeMinTile)))
    let quadtreeModeStr = config.quadtreeMode.lowercased()
    let quadtreeDetailAlpha: Float = {
        switch quadtreeModeStr {
        case "edge", "edge-aware": return 0.2
        case "texture", "texture-sensitive": return 0.8
        default: return 0.5
        }
    }()
    let metricStr = config.metric.lowercased()
    
    let shapeType: MosaicShapeType
    switch shapeStr {
    case "quadtree", "adaptive":
        shapeType = .quadtree
    default:
        shapeType = .rectangular
    }
    
    let colorMetric: MosaicColorMetric
    switch metricStr {
    case "rgb":
        colorMetric = .RGB
    case "monochrome", "mono", "bw":
        colorMetric = .monochrome
    default:
        colorMetric = .riemersma
    }
    
    let targetURL = URL(fileURLWithPath: targetPath)
    let sourceURLs = config.sources.map { URL(fileURLWithPath: $0) }
    let outputURL = URL(fileURLWithPath: outputPath)
    
    print("==================================================")
    print("  MosaicLab Engine v0.2.0")
    print("==================================================")
    print("Target:        \(targetURL.lastPathComponent)")
    if sourceURLs.count == 1 {
        print("Sources dir:   \(sourceURLs[0].path)")
    } else {
        print("Sources dirs:  \(sourceURLs.count) folders")
        for sURL in sourceURLs {
            print("               - \(sURL.path)")
        }
    }
    print("Shape:         \(shapeStr.uppercased())")
    if shapeType == .quadtree {
        if quadtreeAlgo == .wholeCanvas {
            print("Canvas root:   Single top-down decomposition")
        } else {
            print("Base grid:     \(across) x \(down)")
        }
        let algoName: String = {
            switch quadtreeAlgo {
            case .colorRange: return "RGB Color Range"
            case .variance: return "Variance / Hybrid"
            case .wholeCanvas: return "Whole Canvas Quadtree"
            case .adaptive: return "Adaptive (Error-Driven)"
            default: return "Julia Range (max - min)"
            }
        }()
        print("Algorithm:     \(algoName)")
        print("Min tile size: \(Int(quadtreeMinTileDim)) px")
        print("Subdivision:   Max Depth \(quadtreeDepth), Sensitivity \(Int(quadtreeThreshold * 100))%, 2:1 Balanced: \(quadtreeBalanced ? "Yes" : "No")")
        if quadtreeAlgo == .variance {
            print("Detail mode:   \(quadtreeModeStr) (α=\(String(format: "%.1f", quadtreeDetailAlpha)))")
        }
    } else {
        print("Grid:          \(across) x \(down) tiles")
    }
    print("Max reuse:     \(maxReuse == 0 ? "Unlimited" : "\(maxReuse)")")
    print("Min distance:  \(minDistance) tiles")
    print("Color metric:  \(metricStr)")
    if strokeWidth > 0.001 {
        print("Cutlines:      \(strokeWidth) px (\(strokeColor))")
    }
    if colorTransfer > 0.001 {
        print("Color transfer: \(Int(colorTransfer * 100))%")
    }
    if edgeWeight > 0.001 {
        print("Edge weight:   \(Int(edgeWeight * 100))%")
    }
    print("Output width:  \(outputWidth) px")
    print("Output file:   \(outputURL.path)")
    print("--------------------------------------------------")
    
    let engine = MosaicEngine(
        shapeType: shapeType,
        tilesAcross: across,
        tilesDown: down,
        maxReuse: maxReuse,
        minDistance: minDistance,
        metric: colorMetric,
        edgeWeight: edgeWeight,
        quadtreeMaxDepth: quadtreeDepth,
        quadtreeThreshold: quadtreeThreshold,
        quadtreeBalanced: quadtreeBalanced,
        quadtreeDetailAlpha: quadtreeDetailAlpha,
        quadtreeAlgorithm: quadtreeAlgo,
        quadtreeMinTileDim: quadtreeMinTileDim
    )
    
    do {
        print("Preparing target image and tile geometries...")
        let prepStart = Date()
        try engine.prepare(targetURL: targetURL)
        print(String(format: "Tiles prepared in %.2f seconds.", Date().timeIntervalSince(prepStart)))
    } catch {
        print("Error preparing mosaic: \(error.localizedDescription)")
        exit(1)
    }
    
    let loader = ImageLoader()
    print("Scanning source folder\(sourceURLs.count == 1 ? "" : "s") for images...")
    var imageURLs: [URL] = []
    var seenImagePaths = Set<String>()
    for sURL in sourceURLs {
        for imgURL in loader.findImages(in: sURL) {
            let stdPath = imgURL.standardizedFileURL.path
            if seenImagePaths.insert(stdPath).inserted {
                imageURLs.append(imgURL)
            }
        }
    }
    if imageURLs.isEmpty {
        print("Error: No supported images found in the specified source folder(s).")
        exit(1)
    }
    
    let heicCount = imageURLs.filter {
        let ext = $0.pathExtension.lowercased()
        return ext == "heic" || ext == "heif" || ext == "hif"
    }.count
    print("Found \(imageURLs.count) photos (\(heicCount) HEIC/HIF).")
    
    // RAM & Memory Pre-Flight Check
    let scale = CGFloat(outputWidth) / engine.mosaicSize.width
    let outputHeight = max(1, Int(engine.mosaicSize.height * scale))
    let memEstimate = MemoryChecker.estimate(
        sourceImageCount: imageURLs.count,
        tileCount: engine.tiles.count,
        outputWidth: outputWidth,
        outputHeight: outputHeight
    )
    MemoryChecker.printReport(
        estimate: memEstimate,
        sourceCount: imageURLs.count,
        tileCount: engine.tiles.count,
        width: outputWidth,
        height: outputHeight
    )
    
    if memEstimate.isDangerous && !parsed.flags.contains("force") {
        print("\n[ABORTED] The estimated peak RAM exceeds 80% of your system's physical memory.")
        print("To run anyway, add --force to your command line, or reduce --width.")
        exit(1)
    }
    
    print("Extracting thumbnails and running matching...")
    
    let matchStart = Date()
    var processedCount = 0
    let totalImages = imageURLs.count
    
    let tileAspect = engine.tileAspect
    for url in imageURLs {
        if let thumbPixels = loader.loadThumbnail(from: url, targetSize: 16, tileAspect: tileAspect) {
            let candidate = SourceImageCandidate(
                identifier: url.path,
                url: url,
                thumbnailPixels: thumbPixels
            )
            engine.testCandidate(candidate)
        }
        
        processedCount += 1
        if processedCount % 25 == 0 || processedCount == totalImages {
            let percent = Double(processedCount) / Double(totalImages) * 100.0
            let matchedTiles = engine.tiles.filter { $0.bestImageURL != nil }.count
            print(String(format: "\r[%3.0f%%] Processed %d/%d photos | Matched tiles: %d/%d",
                         percent, processedCount, totalImages, matchedTiles, engine.tiles.count),
                  terminator: "")
            fflush(stdout)
        }
    }
    print("")
    print(String(format: "Matching completed in %.2f seconds.", Date().timeIntervalSince(matchStart)))
    
    let matchedTiles = engine.tiles.filter { $0.bestImageURL != nil }.count
    let avgScore: Float
    if matchedTiles > 0 {
        let totalScore = engine.tiles.compactMap { $0.bestImageURL != nil ? $0.bestScore : nil }.reduce(0.0, +)
        avgScore = totalScore / Float(matchedTiles)
    } else {
        avgScore = 1.0
    }
    print(String(format: "Tiles filled: %d / %d (Avg match score: %.3f - lower is better)",
                 matchedTiles, engine.tiles.count, avgScore))
    
    print("Rendering high-resolution mosaic...")
    let renderStart = Date()
    let renderer = MosaicRenderer()
    do {
        try renderer.render(
            tiles: engine.tiles,
            mosaicSize: engine.mosaicSize,
            outputWidth: outputWidth,
            strokeWidth: strokeWidth,
            strokeColor: strokeColor,
            colorTransferStrength: colorTransfer,
            isMonochrome: (colorMetric == .monochrome),
            outputURL: outputURL
        )
        print(String(format: "Rendered and saved to \(outputURL.path) in %.2f seconds.",
                     Date().timeIntervalSince(renderStart)))
        print("Success! Mosaic is ready.")
    } catch {
        print("Error rendering mosaic: \(error.localizedDescription)")
        exit(1)
    }
}

await main()
