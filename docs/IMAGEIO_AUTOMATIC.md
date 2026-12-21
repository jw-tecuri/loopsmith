# What Automatic GIF export does

Investigated 2026-11-01 on **macOS 27.2, build 26B123; ImageIO 2851.1.8** (the environment recorded in the raw data). Re-running the script on 2026-11-02 under macOS 27.0.1 (26A434), ImageIO 2851, reproduced every measurement and hash; only the version strings and timings differed. These are observed implementation details, not promises about other macOS versions or other applications' GIF encoders.

Loopsmith's Automatic mode passes its cropped/resized, opaque sRGB frames to `CGImageDestination` as GIF images, supplies playback timing and looping metadata, and finalizes the destination. Loopsmith supplies no custom palette or dithering option in this mode.

Before replacing the destination, Loopsmith checks the canvas dimensions, frame count, and compressed pixel stream of each frame. If an ImageIO delta extends beyond the canvas, Loopsmith also checks that ImageIO decodes that frame. If verification fails, the existing destination is preserved and the app suggests Custom GIF.

## Findings

**The palette is adaptive and shared across frames.** All 17 controlled GIFs had a global color table and no local frame palettes. Adding a blue scene to a red scene changed the global palette. Adding a second complex scene also changed the first scene's decoded pixels. Reversing the two scenes preserved their shared palette; repeating one scene eight times changed the palette again. This demonstrates that multiple frames and their frequency influence the result. It does not establish Apple's exact internal sampling policy.

**ImageIO uses a Wu quantization routine on the tested path.** A three-second process sample during repeated synthetic GIF encoding recorded `ColorQuantization::generateFromRGBImageWu`, `hist3d`, `m3d`, `cut`, and `maximize`, called from `GIFWritePlugin::writeAllFramesWithGlobalColorMap`. This is strong direct evidence of a Wu quantization implementation. Apple does not document this as a stable API contract or expose its complete parameters.

**It does not always use 256 colors, even when the source has 256 colors.**

| Synthetic input | Distinct input colors | Distinct decoded colors | Global table capacity |
| --- | ---: | ---: | ---: |
| Solid arbitrary color | 1 | 1 | 4 |
| Sixteen arbitrary colors | 16 | 16 | 32 |
| Grayscale ramp, 0 through 255 | 256 | 32 | 32 |
| Complex RGB test image | 65,536 | 256 | 256 |

A table's capacity is not its used-color count. Some tested palettes included unused black/white entries and padding. The grayscale result had roughly eight-input-level steps; it is consistent with coarse color histogram bins in the quantizer, but that binning explanation is an inference, not an Apple specification.

**No spatial dithering was detected.** Repeated input colors in the gradient and tiled rich-color tests always mapped to one output color within a frame. Every row in the horizontal gradient decoded identically. A second encoding produced byte-for-byte identical output. These observations show neither Ordered patterns, diffusion grain, nor randomized grain for these fixtures. They support describing the tested default as undithered quantization; they do not prove that every ImageIO input, pixel format, or OS release must behave identically.

**ImageIO optimizes frame differences.** The moving-patch animation had a full 128 × 96 first frame and 18 × 8 subsequent image rectangles, with transparency used to retain unchanged pixels. Three identical 512 × 96 frames remained three frames, but the second and third were encoded as transparent 2 × 2 rectangles. The process sample also recorded `GIFWritePlugin::reduceFrame`. This optimization is independent of palette selection and can substantially reduce animation size. Loopsmith’s current custom GIF writer also compares full frames, changed rectangles and transparent differences.

## Practical interpretation

On the tested systems, Automatic is best summarized as **a shared adaptive Wu palette, variable table size up to 256 entries, no detected dithering, and frame-difference optimization**. It is not equivalent to Loopsmith's Custom / 256 colors / Ordered combination.

Automatic can work well for flat graphics and can produce compact animations. Smooth gradients can band: the 256-level grayscale ramp is a concrete example. Custom mode gives predictable palette/dither choices; Automatic gives ImageIO control over encoding decisions. This investigation did not benchmark overall quality or speed against custom modes, and does not establish a universal winner.

Only frames submitted for the export are inputs to this path, so Loopsmith's trim, crop, output dimensions, frame sampling, and loop direction affect what ImageIO receives. Original unselected video pixels are not supplied to the GIF encoder.

## Evidence and reproduction

On 2026-12-17, a repeat run on macOS 27.3 (26C62), ImageIO 2851.2.5, matched all 17 stored samples in every field except encoding time.

- [Raw measurements](investigations/imageio-automatic-2026-11-01.json): palettes, hashes, pixel error, used-color counts, frame rectangles, and spatial-mapping measurements for all fixtures.
- [Observed native routines](investigations/imageio-profile-symbols-2026-11-01.txt).
- Generator/inspector: `scripts/investigate-imageio.swift`. Uses synthetic inputs only. Media outputs and the full process sample are in ignored `test-media/imageio-investigation/`.

```sh
swiftc -O -module-cache-path .build/investigation-module-cache \
  scripts/investigate-imageio.swift -o .build/investigate-imageio
.build/investigate-imageio test-media/imageio-investigation
```

The optional `--profile` mode runs synthetic GIF encodes for 15 seconds and prints its PID, allowing `sample <PID> 3 1` to inspect the encoder's stack. Per-export seconds in the JSON are single observations, not a performance benchmark.

## Public documentation boundary

Apple documents [adding images and per-image properties](https://developer.apple.com/documentation/imageio/cgimagedestinationaddimage(_:_:_:)), the [GIF color map](https://developer.apple.com/documentation/imageio/kcgimagepropertygifimagecolormap), and [global color-map presence](https://developer.apple.com/documentation/imageio/kcgimagepropertygifhasglobalcolormap). The inspected public GIF documentation and SDK headers do not specify a named default quantizer, named default dither, or a stable internal palette-building recipe. Therefore the implementation findings above are explicitly scoped to the tested system. Other macOS apps can use different encoders and settings.

## Comparison before palette-aware Ordered dithering

On an Apple M2, two release runs per clip at 640 × 360 and 15 fps covered a moving box on a grid, landscape, motion and a textured pan (45 frames each). Automatic averaged 0.53 s and 1.94 MB per export. Custom with 256 entries and Ordered dithering averaged 0.94 s and 2.07 MB. Turning off dithering in Custom gave 0.88 s and 1.81 MB. Automatic was fastest on all four clips. These runs used the previous fixed-offset Ordered pattern. The current palette-aware pattern can increase file sizes. These are size and time comparisons only. The palette and dithering differ, so the results do not imply equal visual quality.
