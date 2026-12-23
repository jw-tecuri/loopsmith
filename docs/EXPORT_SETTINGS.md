# Export settings

[User guide](USER_GUIDE.md) · [Timing and playback](USER_GUIDE.md#loop-and-timing-controls)

## Choosing a format

| Format | Good fit | First adjustment |
|---|---|---|
| GIF | Simple graphics and services requiring GIF | Try fewer colors and inspect gradients |
| WebP | Short video clips where file size matters | Start at quality 80 and compare the exported preview |
| APNG | Sharp text, line art and exact rendered colors | Leave Reduce colors off for lossless output |

- A hollow star (☆) marks the default in the Colors or Shades, Dithering, Compression and Method dropdowns. The checkmark shows the current selection.

## Grayscale

- **Grayscale** preserves relative luminance by converting rendered sRGB to linear light, weighting red, green and blue by 0.2126, 0.7152 and 0.0722, then encoding the gray value back to sRGB before compression. The source preview stays in color. APNG stores all 256 gray levels directly with **Reduce colors** off. With it on, choose 16, 32, 64 or 128 palette entries (default 128). Animations reserve one entry for transparency, leaving 127 visible shades at the default. Custom GIF and reduced-color APNG default to evenly spaced shades from black through white. Below 256 shades, **Optimize palette** can choose shades from the cropped selection. This can reduce grain but takes extra time and may increase file size. Grayscale palette optimization is off by default and has its own setting, independent of RGB optimization. Automatic GIF lets macOS choose the shades. Lossless WebP preserves the converted pixels.

## GIF and shared palettes

- GIF has an **Automatic** checkbox: enable it for the original macOS ImageIO encoder with automatic palette/dithering choices; leave it off for explicit Loopsmith controls. Automatic hides the color-count, optimization, and dither controls; their stored values do not affect that export. Custom GIF defaults to an optimized palette of up to 256 colors. Custom GIF and reduced-color APNG default to **Ordered 1** for RGB and **Ordered** for grayscale below 256 shades. Palette sizes range from 16 to 256 in powers of two, with a maximum of 128 for indexed grayscale APNG.

- **Optimize palette** in custom GIF and reduced-color APNG samples up to 60 evenly spaced frames, each cropped and scaled to at most 160 pixels on its longest side. For RGB, a histogram groups colors using five bits per channel and retains the original RGB sums and pixel counts. If all occupied bins fit, each contributes its average color. Otherwise, weighted median cut builds an initial palette. Up to five K-means iterations refine it using the same histogram, stopping when no bin changes clusters. All frames share the resulting palette. Disabling RGB optimization uses a fixed RGB palette.

- Grayscale optimization counts all 256 gray values in the samples. It keeps black and white and chooses the intermediate shades that minimize expected squared error when dithering between neighbors. Each gray value starts with a count of one to give unsampled tones some weight. All frames share the same shades, regardless of dithering method. For custom GIF at 256 shades, Loopsmith hides **Optimize palette** and **Dithering**, skips palette sampling and maps each pixel to the nearest available shade. Animated exports reserve one palette entry for transparency, so gray 127 maps to 128. Single frames retain all 256 shades. Choosing fewer shades restores both settings.

- Custom GIF and reduced-color APNG reserve one palette entry for transparency in multi-frame exports. For example, a 256-entry palette allows up to 255 visible colors. This applies to both optimized and fixed palettes. Single pictures keep the full palette.

Graphics Interchange Format © CompuServe Incorporated. GIF is a service mark of CompuServe Incorporated. See [credits and third-party notices](../THIRD_PARTY_NOTICES.md#gif).

## Dithering

- None, Ordered 1, Floyd–Steinberg and Sierra select the nearest opaque RGB color using all eight bits per channel. A five-bit lookup narrows the search to colors that can win within each cell. Ordered 1 uses the lookup within each mix. The diffusion modes use it after adding the accumulated error and rounding to eight bits.
- **Ordered 1** (Knoll) and **Ordered 2** (Two-color) use all eight bits of each RGB channel to choose a 16-sample mix for a fixed Bayer pattern. [Knoll](https://patents.google.com/patent/US6606166B1/en) feeds the error from each sample into the next within that mix. **Two-color** limits the mix for each input color to two palette entries and penalizes high contrast, following [Yliluoma’s first algorithm](https://bisqwit.iki.fi/story/howto/dither/jy/). It can reduce shimmering and file size on detailed clips at the cost of longer exports and more visible bands on gradients. The full output palette remains available.
- Ordered 1 and Ordered 2 cache up to 524,288 exact mixes (10 MiB of keys and samples). Two-color also caches up to 8 MiB of candidate pairs. Eviction only affects speed.
- **Ordered 3** (Adaptive Bayer) uses a centered 4×4 pattern. It adjusts the strength according to the gap between the nearest palette color and its closest distinct neighbor. It can reduce export time and file size, especially with larger palettes, but may show more banding than Ordered 1. It caches the nearest color by RGB and the final color by RGB and pattern position (7.5 MiB of keys and indices).
- Below 256 shades, switching to grayscale maps all three ordered methods to Ordered. Switching back restores the RGB selection if you leave dithering unchanged. Grayscale **Ordered** uses all 64 thresholds of the canvas-aligned Bayer pattern to interpolate between neighboring shades.
- Sierra uses the standard three-row error-diffusion kernel. Floyd–Steinberg uses its four-neighbor kernel. Both diffuse RGB error with alternating scan directions, reset error per frame, and use three rows of working memory. Their grain can change between video frames.

## WebP

- WebP defaults to lossy **Quality** 80. Lossless replaces Quality with **Effort** (0–100, default 50), which affects encoding time and size while preserving pixels. The longer tick below each WebP slider marks its default. **Method** (0–6, default 4) is shared across modes and controls how much work the encoder does. Higher settings can take much longer for small savings.
- WebP **Minimize size** defaults to on for lossy and off for lossless. Each mode remembers its own choice while the app is open. When possible, libwebp considers whether to keep the previous frame or clear its rectangle before drawing the next frame. With **Minimize size** on, it encodes both and keeps the smaller result. With it off, it chooses based on the area that changed. Neither setting inserts periodic keyframes. Changing Method or Minimize size can affect lossy pixels even at the same Quality. libwebp can combine identical frames while preserving timing.

## APNG

- APNG defaults to full color. **Compression** ranges from 1 to 9 and defaults to 6. Higher levels generally take longer and may reduce file size. All levels preserve the rendered or quantized pixels. Loopsmith chooses a PNG filter per RGB or grayscale row. For full RGB or grayscale frames that compress poorly at higher levels, it also tries level 1 and keeps the smaller stream. A single frame is saved as a still PNG.

- APNG palette options apply before compression. Enable **Reduce colors** to use indexed APNG with one palette shared across all frames. Grayscale replaces Colors with Shades. Quantization can reduce file size but sacrifices color fidelity; PNG compression then preserves the quantized pixels losslessly. Full-color APNG bypasses these controls. GIF Automatic and APNG Reduce colors are independent switches. Grayscale APNG remembers its shade count separately. RGB APNG and custom GIF share their palette size. WebP always bypasses palette/dithering settings.

- Custom GIF and APNG automatically compare full frames, changed rectangles and versions with unchanged pixels marked transparent. Repeated frames keep their delays. APNG adds transparency metadata only when a frame saves enough bytes to cover it. Non-indexed APNG uses an RGB value or gray level absent from the frames encoded so far, when available. If that color appears later, Loopsmith retries once using opaque rectangles to preserve every pixel. Automatic GIF uses macOS frame encoding.

## Color and scaling

- Every frame is first cropped and scaled into an opaque 8-bit sRGB image using [Core Graphics high-quality interpolation](IMAGE_SCALING.md). Lossless WebP and full-color APNG preserve that image exactly, not the source: transparency is dropped (all formats export opaque frames), higher bit depths are reduced to 8 bits per channel, and wide-gamut colors are converted to sRGB. HDR sources are reduced to standard dynamic range by AVFoundation's frame decoding. Transparent, HDR, and wide-gamut sources have no test fixtures yet, so their results are unverified.

## Export limits and recovery

- Dimensions are limited to 1–4096 pixels per side and an export to 15,000 frames. Typed values outside a control's range are clamped. Large exports can still consume significant time and memory.
- Loopsmith requests up to 12 source pictures per batch. It sizes batches from the first decoded picture, targeting 96 MiB of source pixels including that picture. Very large frames can exceed this target because the exporter needs room for the first picture and one more. If the decoder rejects a batch, Loopsmith switches to individual requests at the same sample times.
- Custom GIF and APNG write frames directly to disk and can stop between frames. WebP encodes frame by frame but retains compressed data for assembly. If its compressed data and container overhead exceed a quarter of the Mac's memory or the WebP file-size limit, export stops without replacing the destination. Automatic GIF uses ImageIO, which holds the frames in memory until finalization. During **Finishing GIF…**, Cancel and Quit wait for ImageIO. Loopsmith blocks Automatic GIF exports when the estimate (about 8 bytes per pixel per frame) exceeds half the Mac's memory. Reduce the size or frame count, or switch formats.
- Each frame lasts at least 20 ms in GIF and 11 ms in WebP and APNG. GIF timings have centisecond precision; WebP and APNG use millisecond timing. Slow time-lapses are supported as long as their encoded frame delays fit. Including any loop delay on the last frame, the maximum per frame is 655.35 seconds for GIF, 65.535 seconds for APNG, and 16,777.215 seconds for WebP. A WebP export is also limited to about 24.9 days per play by the encoder timestamp range. Loopsmith reports settings that exceed these limits instead of shortening the delays. Playback can differ between viewers.
- Export writes into a hidden temporary folder beside the destination. Progress reaches 100% only after the finished file is in place. Choose a new file or an existing regular file distinct from the source video. Automatic GIF also verifies the canvas, frame count, and compressed pixel data after ImageIO finishes. If that check fails, the existing file is preserved and Loopsmith suggests Custom GIF. PNG verification checks the canvas, chunk boundaries, frame rectangles, sequence numbers, frame and loop counts, and presence of image data through the final chunk. Cancellation, an encoding error, or quitting during an export cleans up the partial output. Only the video track's duration is selectable, even when the file's audio runs longer.
