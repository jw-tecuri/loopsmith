# Export settings

[User guide](USER_GUIDE.md) · [Timing and playback](USER_GUIDE.md#loop-and-timing-controls)

## Choosing a format

| Format | Good fit | First adjustment |
|---|---|---|
| GIF | Simple graphics and services requiring GIF | Try fewer colors and inspect gradients |
| WebP | Short video clips where file size matters | Start at quality 80 and compare the exported preview |
| APNG | Sharp text, line art and exact rendered colors | Leave Reduce colors off for lossless output |

- A hollow star (☆) marks the default in the Colors or Shades, Compression and Method dropdowns. The checkmark shows the current selection.

## Grayscale

- **Grayscale** preserves relative luminance by converting rendered sRGB to linear light, weighting red, green and blue by 0.2126, 0.7152 and 0.0722, then encoding the gray value back to sRGB before compression. Grayscale is export-only. The main preview shows active filters and overlays in color. APNG stores all 256 gray levels directly with **Reduce colors** off. With it on, choose 16, 32, 64 or 128 palette entries (default 128). Animations reserve one entry for transparency, leaving 127 visible shades at the default. Custom GIF and reduced-color APNG default to evenly spaced shades from black through white. Below 256 shades, **Optimize palette** can choose shades from the cropped selection. This can reduce grain but takes extra time and may increase file size. Grayscale palette optimization is off by default and has its own setting, independent of RGB optimization. Automatic GIF lets macOS choose the shades. Lossless WebP preserves the converted pixels.

## GIF and shared palettes

- GIF has an **Automatic** checkbox: enable it for the original macOS ImageIO encoder with automatic palette/dithering choices; leave it off for explicit Loopsmith controls. Automatic hides the color-count, optimization, and dither controls; their stored values do not affect that export. Custom GIF defaults to an optimized palette of up to 256 colors. Custom GIF and reduced-color APNG default to **Bayer 3** for RGB and grayscale below 256 shades. Palette sizes range from 16 to 256 in powers of two, with a maximum of 128 for indexed grayscale APNG.

- **Optimize palette** in custom GIF and reduced-color APNG samples up to 60 evenly spaced frames, each cropped and scaled to at most 160 pixels on its longest side. With filters, overlays or canvas margins, the samples include the background and any layers visible at the sampled times. A brief overlay can fall between samples and lose color accuracy. For plain video, when 2–60 rendered source frames fit within 64 MiB, Loopsmith samples those frames and reuses them for encoding. Otherwise it samples the source crop directly. For plain video, crossing either threshold can change the palette. For RGB, it counts distinct colors at eight bits per channel and preserves them exactly if they fit. Otherwise, weighted median cut in Oklab builds the initial palette. Up to five weighted K-means iterations refine the Oklab centers, stopping when assignments stabilize. All frames share the resulting palette. Disabling RGB optimization uses a fixed RGB palette.

- Grayscale optimization counts all 256 gray values in the samples. It keeps black and white and scores intermediate shades by the expected squared error of mixing neighboring shades in proportion to the input tone. This guides palette selection independently of the slider. Each gray value starts with a count of one to give unsampled tones some weight. All frames share the same shades. For custom GIF at 256 shades, Loopsmith hides **Optimize palette** and **Dithering**, skips palette sampling and maps each pixel to the nearest available shade. Animated exports reserve one palette entry for transparency, so gray 127 maps to 128. Single frames retain all 256 shades. Choosing fewer shades restores both settings.

- Custom GIF and reduced-color APNG reserve one palette entry for transparency in multi-frame exports. For example, a 256-entry palette allows up to 255 visible colors. This applies to both optimized and fixed palettes. Single pictures keep the full palette.

Graphics Interchange Format © CompuServe Incorporated. GIF is a service mark of CompuServe Incorporated. See [credits and third-party notices](../THIRD_PARTY_NOTICES.md#gif).

## Dithering

- Moving right increases dithering strength. The current value appears above the slider. The seven stops are **Disabled**, **Almost imperceptible** (Bayer 5), **Very subtle** (4), **Subtle** (3), **Moderate** (2), **Strong** (1) and **Very strong** (0). Subtle is the default at every adjustable palette size. Custom GIF and reduced-color APNG share the setting across RGB and grayscale. Switching to a mode that hides the slider preserves the selected strength.
- Try a stronger pattern to break up bands in gradients. Move left if you see too much texture or stray dots in flat areas. **Disabled** selects the nearest opaque palette entry without adjusting the pixel.
- An 8×8 Bayer pattern stays fixed to the output canvas across frames. From weakest to strongest, the offsets range from −1…0, −2…1, −4…3, −8…7, −16…15 and −32…31. Loopsmith adds the same offset to each RGB channel or to the gray value, clamps to 0–255 and selects the nearest opaque palette entry. Even an exact palette match can shift. Optimized color palettes use fixed-point Oklab distance and a k-d tree for nearest-color search. Fixed palettes use RGB distance with a five-bit cell index and eight-bit comparisons.

## WebP

- WebP defaults to lossy **Quality** 80. Lossless replaces Quality with **Effort** (0–100, default 50), which affects encoding time and size while preserving pixels. The longer tick below each WebP slider marks its default. **Method** (0–6, default 4) is shared across modes and controls how much work the encoder does. Higher settings can take much longer for small savings.
- WebP **Minimize size** defaults to on for lossy and off for lossless. Each mode remembers its own choice while the app is open. When possible, libwebp considers whether to keep the previous frame or clear its rectangle before drawing the next frame. With **Minimize size** on, it encodes both and keeps the smaller result. With it off, it chooses based on the area that changed. Neither setting inserts periodic keyframes. Changing Method or Minimize size can affect lossy pixels even at the same Quality. libwebp can combine identical frames while preserving timing.

## APNG

- APNG defaults to full color. **Compression** ranges from 1 to 9 and defaults to 6. Higher levels generally take longer and may reduce file size. All levels preserve the rendered or quantized pixels. Loopsmith chooses a PNG filter per RGB or grayscale row. For full RGB or grayscale frames that compress poorly at higher levels, it also tries level 1 and keeps the smaller stream. A single frame is saved as a still PNG.

- APNG palette options apply before compression. Enable **Reduce colors** to use indexed APNG with one palette shared across all frames. Grayscale replaces Colors with Shades. Quantization can reduce file size but sacrifices color fidelity; PNG compression then preserves the quantized pixels losslessly. Full-color APNG bypasses these controls. GIF Automatic and APNG Reduce colors are independent switches. Grayscale APNG remembers its shade count separately. RGB APNG and custom GIF share their palette size. WebP always bypasses palette/dithering settings.

- Custom GIF and APNG automatically compare full frames, changed rectangles and versions with unchanged pixels marked transparent. Repeated frames keep their delays. APNG adds transparency metadata only when a frame saves enough bytes to cover it. Non-indexed APNG uses an RGB value or gray level absent from the frames encoded so far, when available. If that color appears later, Loopsmith retries once using opaque rectangles to preserve every pixel. Automatic GIF uses macOS frame encoding.

## Color and scaling

- Loopsmith produces opaque, 8-bit sRGB frames. With [filters](USER_GUIDE.md#filters), [overlays](USER_GUIDE.md#overlays) or [canvas margins](USER_GUIDE.md#canvas), Core Image scales the video with Lanczos before applying filters, placing the video on the background and drawing overlays. For plain video, Loopsmith uses [vImage scaling](IMAGE_SCALING.md) for resized opaque video. Core Graphics handles native-size crops, images with alpha, crops requiring more than 64 MiB of conversion storage and unsupported vImage operations. Grayscale conversion follows scaling.
- Lossless WebP and full-color APNG preserve the rendered pixels. Source transparency is composited over black, higher bit depths are reduced to 8 bits per channel and wide-gamut colors are converted to sRGB. AVFoundation decodes HDR video to standard dynamic range. Transparent, HDR and wide-gamut video still need end-to-end testing.

## Export limits and recovery

- Dimensions are limited to 1–4096 pixels per side and an export to 15,000 frames. Typed values outside a control's range are clamped. Large exports can still consume significant time and memory.
- The vImage path can use up to 64 MiB for one converted source crop. Core Image manages its own working memory for filters. A separate 128 MiB cache holds rendered frames when the entire selection fits. Optimized palettes use this cache for all loop types, including unfiltered exports that sample the original crop. With Automatic GIF or a fixed palette in GIF or indexed APNG, only palindromes that revisit frames use the cache. Neither limit covers the entire export process.
- Loopsmith requests up to 12 source pictures per batch. During palette sampling and encoding it can decode the next batch while processing the current one. Both batches and the first retained picture share a 96 MiB source pixel budget, estimated from the first picture’s row stride and height. Very large frames can exceed this target because the exporter needs room for the first picture and one more. If the decoder rejects a batch, Loopsmith switches to individual requests at the same sample times.
- Custom GIF and reduced-color APNG can map the next frame while writing the current one when the extra index buffer fits within 4 MiB. Custom GIF and all APNG modes can compress up to three versions of a frame concurrently. When the estimated extra memory exceeds 16 MiB, they compare the same versions one at a time. Cancellation waits for in-flight compression to finish.
- Custom GIF and APNG write frames directly to disk and can stop between frames. WebP encodes frame by frame but retains compressed data for assembly. If its compressed data and container overhead exceed a quarter of the Mac's memory or the WebP file-size limit, export stops without replacing the destination. Automatic GIF uses ImageIO, which holds the frames in memory until finalization. During **Finishing GIF…**, Cancel and Quit wait for ImageIO. Loopsmith blocks Automatic GIF exports when the estimate (about 8 bytes per pixel per frame) exceeds half the Mac's memory. Reduce the size or frame count, or switch formats.
- Each frame lasts at least 20 ms in GIF and 11 ms in WebP and APNG. GIF timings have centisecond precision; WebP and APNG use millisecond timing. Slow time-lapses are supported as long as their encoded frame delays fit. Including any loop delay on the last frame, the maximum per frame is 655.35 seconds for GIF, 65.535 seconds for APNG, and 16,777.215 seconds for WebP. A WebP export is also limited to about 24.9 days per play by the encoder timestamp range. Loopsmith reports settings that exceed these limits instead of shortening the delays. Playback can differ between viewers.
- Export writes into a hidden temporary folder beside the destination. Progress reaches 100% only after the finished file is in place. Choose a new file or an existing regular file distinct from the source video. Automatic GIF also verifies the canvas, frame count, and compressed pixel data after ImageIO finishes. If that check fails, the existing file is preserved and Loopsmith suggests Custom GIF. PNG verification checks the canvas, bit depth, color type, indexed palette structure, chunk boundaries and image data presence through the final chunk. For animations it also checks frame rectangles, sequence numbers, delays, disposal and blending values, and frame and loop counts. Cancellation, an encoding error, or quitting during an export cleans up the partial output. Only the video track's duration is selectable, even when the file's audio runs longer.
