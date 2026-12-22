# Export image scaling

**Decision on 2026-12-22 — keep Core Graphics for now.** The checks found no crop or export correctness defect. The strongest reason to revisit scaling is residual striping when reducing 1080p to 720p. Start there with moving fine detail before considering a replacement.

Baseline `47d635c`, Apple Silicon, macOS 27.3 (26C62). [FrameProcessor.render](../Sources/LoopsmithCore/Video.swift) crops to rounded source-pixel edges, draws into an opaque 8-bit sRGB bitmap using Core Graphics `.high` interpolation, then optionally converts to grayscale. [AnimationExporter](../Sources/LoopsmithCore/AnimationExporter.swift) uses this path for GIF, APNG, WebP and the smaller samples used to build optimized palettes. Live playback uses [AVPlayerLayer](../Sources/Loopsmith/PlayerSurface.swift). Judge exported pixels from decoded files to avoid display scaling.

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

## Next experiment

1. Compare three independent prototypes against the current renderer. Use pixel-center Lanczos2, pixel-center Lanczos3, then the same Lanczos3 in linear light with sRGB decoding before filtering and encoding afterward. Hold edge handling and alignment constant across prototypes.
2. Repeat the crop, stripe and step checks above. Add moving fractals, scrolling small text, gradients and fine bright lines on dark backgrounds. Include 720p, 540p and 360p reductions from 1080p, a 1:1 control and a separate enlargement case.
3. Inspect full-color APNG first to isolate scaling. Then measure custom GIF, reduced-color APNG and WebP with identical settings per variant. For optimized palettes, separate changes in palette sampling from changes in final rendering. Check grayscale as well.
4. Compare edge detail, halos, brightness, frame-to-frame flicker and loop seams alongside output bytes and median end-to-end release export time over at least three runs. With linear light, measure stripe variation around its own mean and report brightness separately. A balanced black/white average in linear light encodes near 188 in sRGB, so the 127.5 reference above would penalize the intended brightness change.

Keep the current path unless a representative animation comparison shows a visible improvement worth the export cost and added maintenance.
