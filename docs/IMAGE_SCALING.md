# Export image scaling

## Current export path

Active [filters or overlays](ARCHITECTURE.md#live-filters-and-overlays) and [canvas margins](ARCHITECTURE.md#canvas) use Core Image Lanczos scaling to the video rectangle at output resolution. The paths and measurements below describe exports without these features.

[FrameRenderer](../Sources/LoopsmithCore/FrameRenderer.swift) uses standard vImage resampling on opaque resized frames. It converts the source crop to encoded sRGB with `vImageBuffer_InitWithCGImage` and `kvImageNoAllocate`, then scales all four channels with `vImageScale_ARGB8888`. The output is opaque RGBA. Grayscale uses linear-light luminance after scaling. Each export reuses one conversion buffer up to 64 MiB while decoding can proceed in parallel. Core Graphics handles 1:1, alpha, larger crops and conversion or scaling failures.

[AnimationExporter](../Sources/LoopsmithCore/AnimationExporter.swift) samples optimized palettes from the rendered output for selections of 2–60 source frames totaling at most 64 MiB of RGBA. Smaller samples use Core Graphics high-quality interpolation. Otherwise the exporter takes up to 60 small samples directly from the source crop. It can still cache all rendered frames during that pass for encoding, provided the complete set fits within 128 MiB of RGBA. The cache is independent of the decoder’s batch budget.

## Comparison with 0.9.1

On an Apple M2 with macOS 27.3.1 and Swift 6.4.4, three export paths were compared in the same optimized build. The baseline was Core Graphics at revision `6d863a1`. Both prototypes combined standard vImage scaling with output-based palette sampling. One drew a full source bitmap using Core Graphics first. The other converted directly with vImage. The two prototypes produced byte-identical files across 532 settings on eight repository clips and six [scaling patterns](QA.md#scaling-clips), and the direct path reduced median peak process memory by 36.8% relative to the intermediate bitmap approach.

The table shows paired median changes from the baseline for the eight repository MP4s, using the first eight samples at 12 fps and the median of three export times per setting. Peak RSS is the high-water mark over those three runs. GIF and indexed APNG used optimized palettes of 16, 32, 64, 128 and 256 slots, Bayer 3 and a 320-pixel long edge. APNG used compression level 6. Full-color reductions use the smaller targets among 320, 480, 640, 960, 1280, 1440 and 1920 pixels on the long edge at 16:9 or its portrait equivalent.

| Output | Cases | Export time | Peak RSS | File size |
| --- | ---: | ---: | ---: | ---: |
| Custom GIF | 40 | −26.1% | −1.0% | +2.1% |
| Indexed APNG | 40 | −22.1% | −1.2% | +2.9% |
| Full-color APNG reductions | 18 | −7.3% | −25.2% | +7.8% |

These short-loop results vary by clip, scale and machine. A 1920 × 1080 moving stripe test reduced to 1280 × 720 showed a reduction in first-frame residual contrast from about 13 to 1.5 levels. Sharper edges can also increase halos and file size. Check the portrait clip at 64 colors for a case where palette changes reduced structural similarity. For longer selections, exercise both cache limits and the separate sampling pass.

## Original Core Graphics investigation, 2026-12-22

The original measurements used `47d635c` on Apple Silicon with macOS 27.3 (26C62). The original `FrameProcessor.render` cropped to rounded source-pixel edges, drew into an opaque 8-bit sRGB bitmap using Core Graphics `.high` interpolation, then optionally converted to grayscale. [AnimationExporter](../Sources/LoopsmithCore/AnimationExporter.swift) used this path for GIF, APNG, WebP and the smaller samples used to build optimized palettes. Live playback uses [AVPlayerLayer](../Sources/Loopsmith/PlayerSurface.swift). Judge exported pixels from decoded files to avoid display scaling.

Apple describes [interpolation quality](https://developer.apple.com/documentation/coregraphics/cgcontext/interpolationquality) as a hint. The following measurements characterize this Mac and OS. The exact filter and its behavior on other systems remain unknown.

## What passed

- An off-center 681 × 415 crop at (137, 73) in a 1920 × 1080 synthetic image preserved every tested value at 1:1. A uniform crop surrounded by white stayed uniform at widths 160, 341, 681 and 1300.
- The first decoded full-color APNG frame matched the renderer byte for byte at widths 160, 320, 640, 960 and 1440 using the 960 × 540 QA clip `test-media/landscape.mp4`.
- One-pixel horizontal and vertical stripes gave similar results. A checkerboard alone understated the problem at 720p, with an RMS deviation of 1.5 levels versus about 13 for stripes.

## Downscaling measurements

The source alternates black and white columns one pixel wide at 1920 × 1080. The table shows RMS deviation from 127.5 in 8-bit code values on an interior row, excluding ten output pixels at each end. Lower means less residual contrast for this pattern. The minimum possible value is 0.5. The three comparison filters are mathematical references with conventional pixel-center sampling.

| Output | Core Graphics high | Catmull–Rom | Lanczos2 | Lanczos3 |
| --- | ---: | ---: | ---: | ---: |
| 1280 × 720 | 13.24 | 11.50 | 8.50 | 1.50 |
| 960 × 540 | 3.19 | 0.50 | 0.50 | 0.50 |
| 640 × 360 | 1.10 | 1.50 | 0.50 | 0.50 |
| 480 × 270 | 0.50 | 0.50 | 0.50 | 0.50 |
| 320 × 180 | 0.50 | 0.50 | 0.50 | 0.50 |

At 720p, Lanczos3 also retained 88% of the contrast of a four-source-pixel sinusoid versus 77% for Core Graphics. The tradeoff was slightly more ringing around a 64-to-192 step, with two levels of overshoot versus one. These static tests leave temporal stability, file size and export speed open.

### Separating alignment from filtering

For source width W, output width w and zero-based output column i, compare the [pixel-center measurements](investigations/scaling-center-2026-12-22.csv) using `(i + 0.5) × W / w − 0.5` with the [endpoint measurements](investigations/scaling-endpoints-2026-12-22.csv) using `i × (W − 1) / (w − 1)`. The Core Graphics rows are identical in both files. Only the reference sampling coordinates change.

During reduction, the observed phase of paired sine and cosine waves with a 32-pixel period tracked endpoint alignment to within 0.1 source pixels. At 640 × 360, aligning endpoints reduced the Lanczos2 difference from Core Graphics on a mixed-frequency row from 8.97 to 0.46 RMS levels. This suggests Lanczos2-like behavior for substantial reductions. Enlargement behaved differently.

To repeat the reference calculations, widen each kernel by `max(1, W / w)`, normalize the weights over available source pixels and round each output to an integer. The CSV period columns give RMS contrast relative to a sinusoid of amplitude 100 centered on 127.5. Interpret contrast relative to the output resolution because frequencies above its Nyquist limit can alias. The final column measures similarity to Core Graphics on the deterministic row `40 + ((7307x + 31x² + floor(x / 3)) mod 176)`. It does not measure image quality.
