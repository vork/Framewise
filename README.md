# Framewise

A native macOS app for side-by-side video and image comparison with a split-view slider and error visualization. Built with Swift, Metal, AVFoundation, and Core Image.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.9-orange)
![Metal](https://img.shields.io/badge/GPU-Metal-purple)

## Features

- **Side-by-side comparison** with draggable slider — videos, still images, or any mix of the two
- **Error visualization mode** — view the difference between the two sources with multiple error metrics and tonemapping options (inspired by [tev](https://github.com/Tom94/tev))
- **HDR-aware error exploration** — tile-based analysis surfaces the top-error regions by category (highlight bias, shadow bias, color shift, fireflies, denoising blur, texture loss, ringing). Click a tile to zoom in
- **Comprehensive metrics** — MAE, MSE, RMSE, PSNR (linear and log-domain), SSIM, MS-SSIM, CIE ΔE, relative error, max / P99 outliers, and per-luminance-bucket breakdowns
- **Drag-and-drop** — drop a video or image onto the left or right half of the window to load it as A or B
- **HDR support** — HDR videos, EXR/HDR HEIC stills, and wide-gamut images flow through Core Image and display on EDR-capable screens; SDR falls back automatically
- **4K and beyond** — handles any resolution your hardware supports
- **Deep zoom** — zoom up to 2000× to inspect individual pixels
- **Pixel inspection** — when zoomed in close, shows pixel grid lines and per-channel RGB values overlaid on each pixel (HDR-aware, inspired by [tev](https://github.com/Tom94/tev)). Works in both Split and Error modes.
- **Exposure & gamma control** — adjust in both split and error modes, available even with a single video
- **Shared timeline** — seek through videos and image sequences together, using the longest source as the clock
- **Color scrubber** — find scene changes by hue, preview a time on hover, and drag to seek
- **HDR Inspector** — compare luminance, exposure and gamut with a linked pixel loupe and draggable diagnostic overlays
- **Video scopes** — dock, float or detach five plots with single-source and combined A/B traces
- **Jog and shuttle** — turn a dial to step frames, scan either direction up to 50× or zoom the color strip down to frame ticks
- **Frame stepping** — navigate frame by frame with arrow keys
- **Go to frame** — jump to any frame number directly
- **Persistent settings** — display mode, error metric, and visualization mode are remembered across sessions
- **Multiple windows** — `⌘N` opens an independent comparison window; compare as many pairs as your hardware allows
- **All modern formats**
  - **Video:** H.264, HEVC, ProRes, AV1, VP9, and anything AVFoundation supports
  - **Image:** PNG, JPEG, WebP, HEIC/HEIF, TIFF, BMP, OpenEXR, Radiance HDR, and Camera RAW (via ImageIO)
- **In-app help** — press `?` to see all keyboard shortcuts

## Finding a scene by color

The strip below the viewer follows the longest video or image sequence. A wins ties. Hover to preview a time, click to jump, or drag to scrub. Playback resumes on release if the clip was playing. The amber line marks an active loop.

Right-click the strip or open **Viewing Options** to choose how each sample is represented.

- **Dominant Hue** is the default. It averages pixels near the strongest hue, giving more weight to vivid colors. Opposing colors stay separate, and nearly neutral frames retain their average brightness.
- **Whole Frame Mean** averages the red, green, and blue channels across the entire frame.
- **Boost Timeline Colors** increases saturation and contrast for either mode. This only changes the strip.

Framewise builds both versions together from downsampled sRGB previews. It samples up to 1,024 positions in the background, so very short shots in long clips may be missed. Sampling is independent of the viewer’s exposure, tone mapping, and error analysis.

## Jogging and shuttling

Press **G** to open the wheel. The inner dial moves 48 frames per turn, or 12 with **Shift** held. Hold the outer ring to shuttle, moving clockwise from the top for forward playback or counterclockwise for reverse. Release to stop. Use the rate buttons for hands-free playback. Press **J** or **L** repeatedly to increase reverse or forward speed up to 50×. **K** stops. **Shift-L** toggles the loop between **I** and **O**.

Use the minus and plus buttons beside the color strip to zoom around the playhead. The middle button restores the full timeline. At high zoom, ticks mark individual frames. The timeline uses the nominal frame rate for variable-rate video. Fast shuttling can skip preview frames depending on the decoder.

## Video scopes

Press **S** to open a resizable dock beside the viewer. Use the panel menu to float the scopes over the picture or move them to a separate window on another display. Drag the floating panel by its top grip and resize from the lower right. Closing the separate window returns the scopes to the dock.

Choose **Quad**, **Single**, or **Stack** and double-click a plot to focus or restore it. Quad combines the RGB parade, waveform, histogram and either the vectorscope or the CIE 1931 xy diagram. The diagram outlines Rec.709, Display P3 and Rec.2020. Select A or B to see individual traces, or A+B to compare sources by color. The sliders button controls gain, grid intensity, trace color and the skin-tone guide.

**Source** analyzes the decoded image. **Output** measures each side after exposure, tone mapping and channel selection, before overlays. **IRE** uses a normalized 0–100 scale derived from the sRGB-encoded working image. **Nits** uses a logarithmic 0–10,000 scale for the waveform, parade and histogram. The plots sample large frames for responsiveness. Minimum, average and peak luminance use every pixel of each analyzed frame.

## HDR Inspector

Press **H** to see frame statistics and the nit scale. Choose **Nit map**, **Clipping**, **Gamut** or **False color**. Enable **50/50**, choose a side and drag the divider to compare its original image with the overlay. Hover over the picture with the jog wheel closed to inspect both source pixels and compare luminance and stops. Overlay and loupe readings always refer to the source.

Expand **Reference & tone mapping** for signal metadata, peak, diffuse white, black floor and highlight rolloff. Tagged PQ media uses a calibrated Core Image conversion. Relative inputs including HLG and linear EXR use the chosen reference white, initially 203 nits at linear 1.0. A tilde marks estimates. PQ values are derived from decoded luminance. Output estimates describe the rendering pipeline before the display applies its own limits.

## Display Modes

### Blink Mode

Press **B** to switch between sources in place. In **Viewing Options**, enable automatic blinking and choose an interval. When comparing two videos, use the A/B offset controls to advance or delay B in single-frame increments.

### Split Mode
Side-by-side comparison with a draggable slider. Video A is shown on the left, video B on the right. Drag the handle to reveal more of either side.

### Error Mode
Visualizes the pixel-level difference between the two videos. Toggle with `E` or the segmented control in the toolbar.

**Error Metrics** (cycle with `M`):

| Metric | Formula | Use case |
|--------|---------|----------|
| Error | `A - B` | Signed difference — see direction of change |
| Absolute Error | `abs(A - B)` | Magnitude of difference |
| Squared Error | `(A - B)²` | Emphasizes larger differences |
| Relative Absolute | `abs(A - B) / (abs(B) + ε)` | Normalized by reference brightness |
| Relative Squared | `(A - B)² / (B² + ε)` | Normalized squared difference |
| Log-Luminance | `log₁₀(|A|+ε) − log₁₀(|B|+ε)` | Scale-aware for HDR — a 2× exposure shift shows up as a constant ≈0.30 offset everywhere instead of being dominated by bright pixels |

**Visualization Modes** (cycle with `F`):

| Mode | Description |
|------|-------------|
| Gamma | Sign-preserving gamma curve with adjustable γ parameter |
| False Color | Logarithmic heatmap (black → blue → cyan → green → yellow → red → white) |
| Pos/Neg | Green = positive difference, Red = negative difference |

**Exposure & Gamma:**
- **Exposure (EV):** -10 to +10 stops. Scales the image by `2^EV`. Works in both split and error modes.
- **Gamma (γ):** 0.1 to 5.0. Controls the display gamma curve.

## HDR Error Exploration

Press `X` (or click **Explore** in the toolbar) to open the exploration
panel. It runs tile-based analysis on the currently-displayed frame and
surfaces the highest-error regions, grouped by *kind* of error rather than
a single global PSNR number.

**Categories** (each ranks tiles using a fitting loss tuned to the
phenomenon):

| Category | Fitting loss | Catches |
|----------|--------------|---------|
| Overall | mean `|A − B|` | Generic regression |
| Highlight bias | `|A − B| / max(|B|, ε)` in bright pixels | Clipped / mis-mapped highlights |
| Shadow bias | mean signed `(A − B)` in dark pixels | Lifted blacks, crushed shadows |
| Color shift | CIE76 ΔE in L\*a\*b\* (D65) | Hue / saturation drift |
| Fireflies | `max-error / mean-error` ratio × max | Sparse hot pixels, denoiser outliers |
| Denoising blur | `(‖∇A‖ − ‖∇B‖) / ‖∇A‖` | Lost high-frequency detail in B |
| Texture loss | `1 − SSIM` (luma) | Structural detail loss |
| Ringing | edge-weighted `|∇²A − ∇²B|` | Overshoot near sharp edges |

**Global metrics** the panel reports alongside the regions:

- **Linear-domain:** MAE, MSE, RMSE, PSNR, relative error, max / P99 error
- **Scale-aware (HDR):** log-space MAE, log-space PSNR (10-stop reference range)
- **Structural:** SSIM, MS-SSIM (averaged over 3 scales)
- **Perceptual:** mean CIE76 ΔE in L\*a\*b\*
- **Error by luminance bucket:** shadows (≤0.05), mid-tones (0.05–0.5),
  highlights (0.5–1.0), HDR super-highlights (>1.0). Lets you tell at a
  glance whether the model fails in shadows vs. bright pixels — a naive
  MSE on HDR data is usually dominated by a few peak-luminance outliers.

**Highlight modes** for the on-image overlay:

| Mode | Behaviour |
|------|-----------|
| Off | Hidden |
| Outline | Outlined rectangles only — image untouched |
| Spotlight | Everything outside top regions is dimmed |
| Focus | After clicking a tile, dim everything except the clicked region |

Click any region card in the panel to zoom the comparison view onto that
tile and surface a white focus outline.

> **Multi-channel EXR / AOVs:** Framewise reads EXR files via Apple's
> ImageIO, which only exposes the default RGBA layer. Custom AOVs (Z,
> normals, motion vectors, named render-element layers) are not currently
> reachable — they would require an OpenEXR-aware loader and a layer
> picker. Standard RGB/RGBA EXRs (including HDR linear scene-referred
> values, which the analyzer keeps in linear extended-sRGB throughout) are
> fully supported and flow into all the metrics above.

## Controls

| Action | Input |
|--------|-------|
| Play / Pause | `Space` |
| Step forward / back | `Right` / `Left` arrow |
| Zoom in / out | Scroll wheel, pinch, or `Up` / `Down` arrow |
| Zoom presets | `1` `2` `4` `8` |
| Pan | Click and drag |
| Move slider | Drag the comparison handle |
| Reset view | `R` |
| Go to start / end | `Home` / `End` |
| Cycle Split / Blink / Error | `E` |
| Cycle error metric | `M` |
| Cycle visualization mode | `F` |
| Increase / decrease exposure | `]` / `[` |
| Increase / decrease gamma | `}` / `{` (Shift + `]` / `[`) |
| Reset exposure & gamma | `0` |
| Toggle pixel inspection | `P` |
| Blink between A and B | `B` |
| Cycle channels | `C` |
| Toggle scopes | `S` |
| Toggle error over time | `T` |
| Set loop in / out | `I` / `O` |
| Toggle loop | `Shift-L` |
| Toggle HDR Inspector | `H` |
| Toggle jog wheel | `G` |
| Reverse / stop / forward | `J` / `K` / `L` |
| Toggle error exploration | `X` |
| Show keyboard shortcuts | `?` |

**Drag-and-drop:** Drop a video or image file onto the left half of the window to load it as A, or onto the right half for B. A blue or orange highlight indicates which side will receive the file. **Drop two files at once** and they'll be loaded into A and B as a fresh comparison pair (drop position is ignored for multi-file drops). You can mix kinds — e.g. compare a rendered EXR against the encoded video, or two stills against each other.

**Open With Framewise:** Framewise registers as a viewer for video and image types, so it appears in Finder's _Open With_ menu. Selecting two files and choosing _Open With → Framewise_ loads them as a comparison pair. You can also drag files onto the app icon in the Dock or run `open -a Framewise file1.exr file2.exr` from the terminal.

## Building

Requires **Xcode Command Line Tools** on macOS 14+. Use Xcode 26 or newer to build with Liquid Glass. Earlier macOS versions use standard SwiftUI materials.

```bash
./build.sh
open "Framewise.app"
```

The build script compiles Swift sources, generates the app icon from `App Exports/`, and creates a signed `.app` bundle.

Run `Tests/run-timeline.sh` to check the Metal scopes and overlays, transport, color strip, media replacement and analysis using generated fixtures. The tests require Metal and ffmpeg with libx264. With libx265 they also check a 10-bit PQ pattern and its mastering metadata. After a build with libvmaf, run `FRAMEWISE_VMAF=1 Tests/run-timeline.sh` to include perceptual metrics.

### Code-signed build

To build with a Developer ID certificate (required for notarization):

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

### Building with VMAF

The build script compiles and statically links libvmaf by default. Install Meson, Ninja, and NASM for the first build with `brew install meson ninja nasm`. Later builds reuse the cached library. For a build without VMAF, run `FRAMEWISE_VMAF=0 ./build.sh`.

When compiled in, **VMAF** appears as a third metric in the **Error over time**
graph (`T`) and runs an every-frame pass through libvmaf (A = distorted,
B = reference), using the built-in `vmaf_v0.6.1` model. Without the flag the
metric is shown but reports that VMAF wasn't compiled in.

> The libvmaf glue in `VMAFEngine.swift` targets the libvmaf v2.x / v3 C API.
> If your installed libvmaf differs, adjust the calls in that file (it's fully
> isolated behind `#if FRAMEWISE_VMAF`).

## GitHub Actions

The included workflow (`.github/workflows/build.yml`) builds a **universal binary** (Apple Silicon + Intel), with optional code-signing and notarization.

### Required secrets for notarization

| Secret | Description |
|--------|-------------|
| `MACOS_CERTIFICATE_P12` | Base64-encoded `.p12` certificate |
| `MACOS_CERTIFICATE_PASSWORD` | Password for the `.p12` file |
| `MACOS_CERT_NAME` | Certificate name, e.g. `Developer ID Application: Name (TEAMID)` |
| `APPLE_ID` | Apple ID email for notarization |
| `APPLE_APP_PASSWORD` | App-specific password from appleid.apple.com |
| `APPLE_TEAM_ID` | Apple Developer Team ID |

Without these secrets, the workflow still builds and produces an ad-hoc signed artifact.

### Versioning

`CFBundleShortVersionString` and `CFBundleVersion` are stamped at build time by `scripts/apply-version.sh` (called from both `build.sh` and the GitHub Actions workflow):

| Plist key | Source |
|-----------|--------|
| `CFBundleShortVersionString` | Latest `v*` git tag with the leading `v` stripped, falling back to `0.0.0` on a tag-less repo. |
| `CFBundleVersion` | `git rev-list --count HEAD` — a monotonic build number. Falls back to `1`. |

Either can be overridden by exporting `MARKETING_VERSION` / `BUILD_VERSION` before invoking the build:

```bash
MARKETING_VERSION=2.5.0 BUILD_VERSION=99 ./build.sh
```

The source `Info.plist` keeps placeholder values (`1.0` / `1`); the stamping touches only the copy inside the built `.app`, so `git status` stays clean.

### Creating a release

Push a version tag to trigger the full build + release pipeline. The bundled version automatically picks up the tag.

```bash
git tag v1.0.0
git push origin v1.0.0
```

## Architecture

| File | Purpose |
|------|---------|
| `FramewiseApp.swift` | App entry point |
| `ColorTimeline.swift` | Background color sampling, dominant hue and RGB means, interactive scrubber |
| `JogControl.swift` | Jog wheel, shuttle controls and timeline zoom calculations |
| `Scopes.swift` | Inspector, scope layouts, plots and loupe |
| `HDRAnalysis.swift` | Signal metadata, PQ calibration and Metal scope readback |
| `SpectrumLocus.swift` | Sampled spectral boundary for the chromaticity diagram |
| `ContentView.swift` | SwiftUI UI layout, controls, and help overlay |
| `MediaEngine.swift` | Per-side media state (videos via AVPlayer, images via CIImage), playback synchronization, hover-sample readback, persisted settings, error-exploration state |
| `MetalComparisonView.swift` | Metal rendering pipeline, CIImage color management, drag-and-drop |
| `ShaderSource.swift` | Metal shaders — split view, error metrics, tonemapping, drop highlight, analyzer-region outlines |
| `ErrorAnalyzer.swift` | Tile-based HDR-aware error analysis: category fitting losses, SSIM/MS-SSIM, ΔE in L\*a\*b\*, log-space PSNR, per-luminance-bucket stats |
| `ExplorerView.swift` | Explorer panel UI — category chips, top-N% slider, global metrics, luminance buckets, region cards |

The rendering pipeline uses **CIImage** for color-managed pixel buffer conversion (handling HDR/SDR automatically) and a **Metal** shader for both the split-view composition and error visualization with zoom/pan support.

## License

MIT

The data in `SpectrumLocus.swift` is a subset of [CIE 1931 chromaticity coordinates of spectrum loci, 2 degree observer](https://doi.org/10.25039/CIE.DS.mifmy4x4), International Commission on Illumination (CIE), Vienna, 2019. The xy coordinates were sampled every 5 nm from 360 to 705 nm. This data subset is shared under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
