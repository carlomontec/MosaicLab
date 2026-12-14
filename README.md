# MosaicLab

<p align="center">
  <img src="docs/screenshot.png" alt="MosaicLab in Action" width="850">
</p>

<p align="center">
  <strong>A native macOS application and command-line tool for creating high-resolution photomosaics using modern image processing algorithms.</strong><br>
  Engineered by <strong>Carlo Monjaraz-Tec</strong> (2026). Inspired by classic Mac software <em>MacOSaiX</em> by Frank M. Midgley.
</p>

<p align="center">
  <a href="#download-and-install"><strong>⬇️ Download</strong></a> |
  <a href="MANUAL.md"><strong>📖 User Manual & Algorithmic Handbook</strong></a> |
  <a href="#build-from-source"><strong>🛠️ Build from Source</strong></a> |
  <a href="#core-algorithms--features"><strong>⚙️ Algorithms</strong></a> |
  <a href="#command-line-interface-cli"><strong>💻 CLI</strong></a>
</p>

---

## Overview

**MosaicLab** is a native macOS tool for generating photomosaics using modern computer vision and image processing algorithms. It combines multi-scale quadtree decomposition, edge-aware directional matching, and perceptual color transfer into an interactive desktop application and headless CLI—designed for both creative experimentation and large-scale, high-resolution printing.

---

## Download and Install

No coding needed. This takes about two minutes.

### 1. Check your Mac

Open the  Apple menu → **About This Mac** and look for:

- **Chip: Apple M1, M2, M3, M4** (or newer). Macs with an Intel processor can't run this version yet.
- **macOS 13 Ventura** or newer.

### 2. Download

Go to the **[latest release](https://github.com/carlomontec/MosaicLab/releases/latest)** and click the file ending in **`-AppleSilicon.zip`** under *Assets*.

### 3. Install

1. Open your **Downloads** folder and double-click the zip. A **MosaicLab** app appears next to it.
2. Drag **MosaicLab** into your **Applications** folder.

### 4. Open it the first time (one-time security step)

The first time you open MosaicLab, macOS shows a warning like *"MosaicLab" Not Opened* or *Apple could not verify "MosaicLab" is free of malware*. This is expected:

> **Why the warning?** Apple only skips it for apps from developers in its paid developer program. MosaicLab isn't enrolled yet, so macOS asks you to confirm once. Nothing is wrong with the app, and the full source code is in this repository.

To allow it:

1. Click **Done** (or **OK**) to close the warning. Don't click *Move to Trash*.
2. Open  → **System Settings** → **Privacy & Security**.
3. Scroll down to the **Security** section. You'll see *"MosaicLab" was blocked to protect your Mac*. Click **Open Anyway**.
4. Confirm with **Open Anyway** again, then enter your Mac password or use Touch ID.

That's it. From now on MosaicLab opens like any other app.

> [!TIP]
> Don't see **Open Anyway**? Try opening MosaicLab once more from Applications, then go back to **Privacy & Security**. The button only appears for about an hour after a blocked attempt.

### 5. Make your first mosaic

MosaicLab opens in **Simple** mode by default with tuned Adaptive Quadtree settings—you can switch to **Advanced** at the top of the sidebar anytime for full control.

1. **Choose a picture:** drag a photo onto the left panel, or click **Choose Picture…**. This is the image the mosaic will recreate.
2. **Add your photos:** tick **Apple Photos** to use your library, or click **+ Add Folder…** to use a folder of pictures. More photos (a few hundred or more) give better results.
3. **Pick a style (optional):** choose a Detail Level (`Coarse`, `Balanced`, `Fine`), `Color` or `Black & White`, and Tile Outlines (`Off`, `Dark`, `White`).
4. Click **▶ Start** in the toolbar and watch the mosaic fill in.
5. Click **Export…** (`⌘E`) to save a full-resolution image.

The [User Manual](MANUAL.md) explains every setting if you want to fine-tune.

---

## Core Algorithms & Features

<p align="center">
  <img src="docs/screenshot_advanced.png" alt="MosaicLab Advanced Mode" width="850"><br>
  <sub><em>Advanced mode exposes every quadtree, matching, and color-transfer control.</em></sub>
</p>

### 🔲 Adaptive Multi-Resolution Quadtree Tiling
Instead of restricting the canvas to a uniform grid, MosaicLab can recursively subdivide regions based on local image complexity:
- **Adaptive (Error-Driven, default)**: Greedily splits the tile whose subdivision removes the most OKLab color error, until a tile budget set by Detail Sensitivity is reached. Flat areas stay coarse and the tile count is predictable.
- **Julia Extrema Range**: Homogeneity test (`max - min < threshold`) inspired by `ImageSegmentation.jl`, isolating fine contours (eyes, lips, high-contrast borders) without area dilution.
- **RGB Color Range**: Multi-channel Chebyshev divergence test that captures chromatic boundaries even when luminance is identical.
- **$O(1)$ Summed-Area Table Variance**: Constant-time evaluation of local luminance standard deviation via Crow (1984) Integral Images.
- **2:1 Balanced Transitions**: Enforces that adjacent quadtree cells differ by at most one subdivision level, preventing harsh scale steps across tile boundaries.
- **Whole Canvas Mode**: Single top-down root decomposition for macro-scale compositions.

### 🧭 Edge-Aware Directional Matching (Sobel HOG)
To preserve the visual flow of lines, strokes, and contours:
- Evaluates local gradient vectors via 3×3 Sobel operators.
- Computes an $L_2$-normalized 8-bin gradient orientation histogram (HOG) with bilinear angular interpolation.
- Aligns candidate photo line flow with target contours using saliency-gated angular distance.

### 🎨 Color Science & Perceptual Matching
- **Riemersma Color Metric**: Weights RGB differences based on human eye spectral sensitivities rather than unweighted Euclidean distance.
- **Reinhard OKLab Color Transfer**: Statistical palette transfer in OKLab space (Reinhard et al. 2001), shifting candidate color distributions toward target tiles while preserving internal image contrast.
- **Placement Controls**: Enforce single-use mode (`--max-reuse 1`) or space identical photos apart using minimum grid distance constraints.

### 🧩 Geometric Tessellations
- **Uniform Rectangles (`rect`)**: Classic grid tessellation with configurable horizontal and vertical tile density.
- **Adaptive Multi-Scale Quadtrees (`quadtree`)**: Dynamic multi-resolution hierarchical subdivision driven by Julia extrema range, RGB Chebyshev divergence, or summed-area table variance, with strict 2:1 neighbor balancing.

### ⚡ Native Performance & Media Pipeline
- **Modern Apple Stack**: Built with Swift, CoreGraphics, ImageIO, and PhotoKit targeting macOS (with iOS/iPadOS support in progress).
- **SIMD16 Planar Matcher & Multi-Threaded Solver**: Evaluates 16 pixels per vector instruction over cache-aligned planar buffers across CPU cores, with Jensen lower-bound pruning.
- **Two-Tier Descriptor Cache**: Retains 16×16 photo descriptors in RAM and persistent SQLite (`~/Library/Caches`) so layout tweaks and re-runs match in milliseconds without re-decoding source files.
- **Hardware-Accelerated Codecs**: Direct decoding for AVIF, HEIC/HEIF (with hardware EXIF rotation), WebP, JPEG, PNG, TIFF, and BMP.
- **Memory Safety Guard**: Pre-flight RAM verification bounds working memory to safely handle ultra-high-resolution 12,000+ pixel exports.
- **Source Pooling**: Simultaneously pool photos from Apple Photos albums and local file directories.

---

## Build from Source

For developers. Requires Xcode 16 or newer.

```bash
swift build -c release
bash scripts/bundle_app.sh
open "MosaicLab.app"
```

Run the tests with `swift test`.

> [!NOTE]
> **Ad-Hoc Signing Notice**  
> Local builds are ad-hoc signed. If macOS blocks a copy you downloaded or moved from another Mac, use **Open Anyway** as described in [Download and Install](#download-and-install), or clear the quarantine flag:
> ```bash
> xattr -cr "MosaicLab.app"
> ```

---

## Command-Line Interface (`cli`)

For automation, batch processing, and scripting:

### 1. Build
```bash
swift build -c release
```
The executable is located at `.build/release/mosaiclab-cli`.

### 2. Generate a Mosaic
```bash
.build/release/mosaiclab-cli \
  --target "~/Pictures/Sample.heic" \
  --sources "~/Pictures/2025" \
  --sources "~/Pictures/2026" \
  --shape quadtree \
  --quadtree-algo adaptive \
  --quadtree-depth 4 \
  --quadtree-thresh 0.15 \
  --quadtree-min-tile 8 \
  --color-transfer 0.30 \
  --output "~/Desktop/mosaic.png"
```

You can also run from a TOML config file (exportable directly from the GUI via **File → Export CLI Config (.toml)...** or **Copy CLI Command** `⌘⇧C`), overriding individual flags as needed:

```bash
.build/release/mosaiclab-cli --config run.toml --edge-weight 0.50 --output out.heic
```

*For complete flag descriptions and parameter recipes, see the [User Manual](MANUAL.md).*

---

## Project Structure

```
MosaicLab/
├── MosaicLab.app/           # Bundled macOS application
├── Package.swift            # Swift Package manifest
├── MANUAL.md                # User manual & algorithmic details
├── README.md                # Project overview
├── docs/                    # Screenshots and assets
├── scripts/                 # App bundle packaging scripts
└── Sources/
    ├── MosaicLabKit/        # Computational engine, geometry, matcher, PhotoKit
    ├── MosaicLabApp/        # SwiftUI desktop application
    └── mosaiclab-cli/       # Command-line tool
```

---

## Background & Inspiration

**MosaicLab** was inspired by *MacOSaiX*, a classic Mac OS X application created by **Frank M. Midgley** (2002–2007). 

MosaicLab is a native implementation built using modern macOS technologies (Swift, CoreGraphics, ImageIO, and PhotoKit), extending classical mosaic generation with multi-scale quadtree decomposition, edge-aware matching, and perceptual color science.
