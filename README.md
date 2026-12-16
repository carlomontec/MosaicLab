# MosaicLab

<p align="center">
  <img src="docs/screenshot.png" alt="MosaicLab" width="850">
</p>

<p align="center">
  A native macOS app and CLI for creating high-resolution photomosaics using adaptive quadtree decomposition, edge-aware matching, and perceptual color transfer.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#cli">CLI</a> ·
  <a href="#build-from-source">Build from Source</a> ·
  <a href="MANUAL.md">User Manual</a>
</p>

---

## Install

**Requires:** Apple Silicon Mac (M1 or newer) running macOS 13 Ventura or later.

1. Download the `-AppleSilicon.zip` archive from the **[latest release](https://github.com/carlomontec/MosaicLab/releases/latest)**, unzip it, and drag **MosaicLab** into **Applications**.
2. **First launch:** Because the app is ad-hoc signed, macOS blocks it the first time. Click **Done**, go to **System Settings → Privacy & Security**, and click **Open Anyway** (or run `xattr -cr /Applications/MosaicLab.app`).
3. Drop a target photo, select **Apple Photos** or a local folder of tile images, click **Start**, and export with `⌘E`.

MosaicLab opens in **Simple** mode with tuned defaults; switch to **Advanced** in the sidebar for full control. See the [User Manual](MANUAL.md) for a guide to every setting.

---

## Features

<p align="center">
  <img src="docs/screenshot_advanced.png" alt="MosaicLab Advanced Mode" width="850"><br>
  <sub><em>Advanced mode exposes quadtree, matching, and color-transfer controls.</em></sub>
</p>

- **Adaptive Quadtree & Grid Tiling** — Uniform rectangular grids or 2:1-balanced adaptive quadtrees (error-driven OKLab, Julia extrema, RGB range, or $O(1)$ summed-area table variance) that concentrate smaller tiles on fine detail.
- **Edge-Aware Matching** — 3×3 Sobel gradient orientation histograms (HOG) align candidate photo contours with target image structure.
- **Perceptual Color Science** — Riemersma perceptual color distance, Reinhard OKLab color transfer, and configurable tile reuse and spacing limits.
- **Native macOS Pipeline** — Built with Swift, CoreGraphics, ImageIO, and PhotoKit. Includes a multi-threaded SIMD16 planar matcher, persistent SQLite descriptor cache, hardware decoding (AVIF, HEIC, WebP, JPEG, PNG, TIFF, BMP), and memory-guarded high-resolution exports.

---

## CLI

Build the headless CLI (`swift build -c release`) to run batch jobs from `.build/release/mosaiclab-cli`:

```bash
.build/release/mosaiclab-cli \
  --target "~/Pictures/Sample.heic" \
  --sources "~/Pictures/2025" \
  --shape quadtree \
  --quadtree-algo adaptive \
  --color-transfer 0.30 \
  --output "~/Desktop/mosaic.png"
```

You can also export a `.toml` config directly from the GUI (**File → Export CLI Config…** or `⌘⇧C`) and override flags on the command line:

```bash
.build/release/mosaiclab-cli --config run.toml --edge-weight 0.50 --output out.heic
```

Full flag reference and parameter recipes are documented in the [User Manual](MANUAL.md).

---

## Build from Source

Requires Xcode 16 or newer.

```bash
swift build -c release
bash scripts/bundle_app.sh
open MosaicLab.app
```

Run the test suite with `swift test`.

---

## Credits

Engineered by **Carlo Monjaraz-Tec**. Inspired by classic macOS software *MacOSaiX* by Frank M. Midgley.
