# Loopsmith

A small native Apple Silicon macOS app for turning local videos into GIF, animated WebP, and APNG files.

## Run

Build the app (see [Build and verify](#build-and-verify)), then open `dist/Loopsmith.app` in Finder. Requires an Apple Silicon Mac and macOS 14 or newer. The locally built app is ad-hoc signed, not notarized for public distribution.

1. Choose **Open Video…** (⌘O) or drop a video into the window. Supported codecs are those readable by the installed AVFoundation/QuickTime stack.
2. Scrub the timeline and set start/end times using the green **S** and red **E** markers, the time fields, or **Set Start / Set End**. The initial selection covers the full video. When a file's video starts after 0 s (an empty edit, common in remuxed transport streams), the timeline before the first frame cannot be selected: Start, the S marker, seeks and frame stepping stop at the first frame, because a Start inside that lead-in would only export the first frame frozen. **Set Start** and **Set End** use the start of the frame on screen, so Start includes that frame and End excludes it: to include a frame, set End on the frame after it. At the clip's end, Set End includes the last frame. For variable-frame-rate footage, whose frame starts are not on a regular grid, Set Start and Set End use the playhead time as is. Times typed into the fields or set by dragging the **S**/**E** markers are also used as given, so the selection ends exactly at End, subject to the final-frame rule below.
3. Use the **Crop** controls below the timeline. Enter exact source-pixel **X, Y, W, H** values, or turn on the **Crop** toggle and draw a rectangle. Drag inside it to move it or drag any of its eight handles to resize. Drag outside (or Option-drag anywhere) to draw a new rectangle. Editing crop values or choosing a ratio turns the toggle on; turn it off to see the cropped output.
   - The ratio menu (lock icon) offers **Free**, **Lock current ratio**, **Original**, common ratios (1:1, 4:3, 3:2, 16:9 and their portrait forms), and an **iPad** submenu of device display ratios. Choosing a ratio fits the largest matching rectangle inside the current crop, keeps its center, and locks that ratio for numeric size edits and mouse resizing; linked pixel dimensions round to the nearest pixel. **Free** only unlocks.
   - **Reset** (circular arrow) asks for confirmation, then restores the full frame; a retained lock becomes **Original**.
   - The **→** button copies the crop's pixel size to the output dimensions, scaling down proportionally only if needed to stay within 4096 pixels.
4. Set output dimensions (or use the 320 / 480 / 640 width presets) and frame rate. With the output lock on, dimensions follow the crop's proportions, and both sides scale down together if one would exceed 4096 pixels; turn the lock off to stretch to custom dimensions.
5. Choose **GIF**, **WebP**, or **APNG** in the right panel, adjust its settings, then choose **Export…** and a destination. APNG uses the `.png` extension. The completed file opens in an animated **Export Preview** window (reopen it with **Preview**), with a **Show in Finder** button in the main window.

Playback uses the native video player at the source frame rate and silently loops the selected time range. Use Play/Pause (or Space), Left/Right arrows, the previous/next frame buttons, or the timeline to navigate. Frame stepping uses AVPlayerItem's native frame-step operation. While editing a text field, arrows navigate its text. The two rows beside the timeline show source time and source frame position; frame numbers start at 1 and are estimated from the nominal source frame rate for variable-frame-rate footage. Exports use the selected output frame rate; the animation preview displays the encoded result. The loaded filename appears in the title bar; Open and Export are in the bottom bar.

Start and end controls are stacked below the timeline, beside crop and output size controls. The right sidebar scrolls when needed and includes these controls for all three formats:

- **Calculate count & delay**: enabled by default; FPS determines source sampling and playback timing. Turn it off to set **Frame count** (source samples across the whole selection) and **Frame delay (ms)** (milliseconds per frame at 100% speed) independently. The disabled FPS field updates from the manual delay (80 ms = 12.5 FPS), before speed and format rounding; changing sample count changes duration rather than FPS. Palindrome can increase the final output frame count.
- **Loop type**: Normal, Reverse, or Palindrome. Palindrome exports forward then backward with no duplicate turnaround frame. Repeating exports omit a duplicate first frame at the seam; a single play returns to the first frame.
- **Loop count**: 0 means forever, 1 plays once, and larger values specify total plays (up to 65,535). Loopsmith translates this into each format's loop metadata. Automatic GIF is limited to 32,767 plays, because ImageIO writes no loop metadata for larger totals.
- **Loop delay**: milliseconds added to the final output frame, holding it before a restart (or before stopping on a single play).
- **Final frame**: with calculated count & delay, a remainder that would play shorter than 20 ms (after Speed) following the last full frame interval (common with 29.97/23.976 fps sources) is added to the previous frame rather than exported as a frame of its own, which viewers would stretch.
- **Speed**: 25–400% on a logarithmic slider with 100% at the center; adjusts frame timing without changing source samples. Loop delay is unaffected. GIF timing still rounds to 10 ms with a 20 ms minimum per frame; WebP/APNG use millisecond timing.

The summary shows output frames and encoded duration **per play**, including the final pause. Source preview stays forward-only at the source speed; the exported preview shows the actual timing and loop type.

The app includes a generated icon (an amber film strip twisted into an infinity loop with a ball bouncing across its frames), explicitly loaded as the runtime Dock icon on launch and displayed in About Loopsmith. Its master image and provenance notes are in `Resources/`; the build packages all standard macOS icon sizes.

## Build and verify

No package installation, network services, or API keys are needed to build or run the app. ARM64 libwebp 1.6.0 static libraries are included with their BSD license and patent grant in `Vendor/libwebp`; the app bundles these notices. `scripts/build-webp.sh` can regenerate the libraries from the checksum-pinned official source for macOS 14+. Apple's Command Line Tools with Swift 5.9+ build the app. The media tests use Swift Testing, requiring Swift 6+.

```sh
bash scripts/build-app.sh
bash scripts/test.sh
```

The build script emits a standalone ARM64 app in `dist`. The app uses SwiftUI/AppKit, AVFoundation, Core Graphics, ImageIO, WebKit for local animation previews, and statically linked libwebp. There is no runtime Homebrew or FFmpeg dependency. `LoopsmithCore` contains the media pipeline independently of the UI: `Video` (source loading and frame cropping/scaling), `ExportSettings` (validation, frame selection, timing), `AnimationExporter` (frame extraction and the three encoders), `Palette` (median-cut palette and dithering), `GIFWriter`, and `CropGeometry`. `Sources/CWebP` wraps libwebp's animation encoder. Tests generate synthetic videos, decode the actual GIF/WebP/APNG output, and check crop-movement and handle-resizing geometry. The test script explicitly loads the bundled Swift Testing macro plug-in when present to accommodate Command Line Tools versions that omit automatic discovery.

## Current scope and limits

- Video file input, trim, rectangular crop with ratio presets, resize, frame rate or manual frame count/delay, Normal/Reverse/Palindrome loops, finite or infinite loop counts, loop delay, speed, animation preview, progress, cancellation, GIF/WebP/APNG export.
- No network import, GIF input, project files, overlays, or filters.
- GIF has an **Automatic** checkbox: enable it for the original macOS ImageIO encoder with automatic palette/dithering choices; leave it off for explicit Loopsmith controls. Automatic hides the color-count, optimization, and dither controls; their stored values do not affect that export. Custom remains the default: optimized palette, up to 256 colors, Ordered dithering. Color choices: 16/32/64/128/256; dithering, in increasing computation order: None, Ordered, Floyd–Steinberg, Sierra. Optimization samples up to 60 evenly spaced frames at up to 160 pixels on the longest side after crop/resize, builds a weighted median-cut palette from a 5-bit RGB histogram, and shares that palette across all frames. A 5-bit lookup maps pixels to palette entries; Ordered applies a canvas-aligned 8×8 Bayer pattern. Sierra uses the standard three-row error-diffusion kernel; Floyd–Steinberg uses its four-neighbor kernel. Both diffuse RGB error with alternating scan directions, reset error per frame, and use three rows of working memory. Their grain can change between video frames. Disabling optimization uses a fixed RGB palette.
- Custom GIF mode uses an explicit global palette and LZW compression. Full-canvas frames preserve predictable rendering; delta-frame compression remains future work.
- WebP defaults to lossy quality 80, with a 0–100 quality slider and a lossless option. libwebp optimizes animation frames internally and can combine identical frames while preserving timing.
- APNG defaults to full-color lossless ImageIO encoding. Enable **Reduce colors** to use indexed APNG with one palette shared across all frames. This reveals the same color-count, Optimize palette, and dithering controls used for custom GIF. Quantization can reduce file size but sacrifices color fidelity; PNG compression then preserves the quantized pixels losslessly. Full-color APNG bypasses these controls. GIF Automatic and APNG Reduce colors are independent switches; the palette settings themselves are shared. WebP always bypasses palette/dithering settings.
- Dimensions are limited to 1–4096 pixels per side, the FPS field to 1–50 fps, manual frame delay to 1–60,000 ms, and an export to 15,000 frames. Typed values outside a control's range are clamped. Large exports can still consume significant time and memory. Custom GIF and WebP encode frame by frame; APNG and Automatic GIF are assembled by ImageIO, which keeps every frame in memory uncompressed (about 4 bytes per pixel per frame, roughly twice that for Automatic GIF) and encodes them all at the end. The bottom bar then shows **Finishing…**, and Cancel or Quit take effect only once ImageIO is done. Prefer Custom GIF or WebP for very long or large exports.
- GIF timings have centisecond precision with a 20 ms minimum per frame. WebP and APNG use millisecond timing; APNG limits each frame, including its loop delay, to 65.535 seconds. Playback can differ between viewers.
- Export writes into a hidden temporary folder beside the destination and replaces the selected destination only after encoding succeeds. Cancellation, an encoding error, or quitting during an export cleans up the partial output. Only the video track's duration is selectable, even when the file's audio runs longer.
- Native UI smoke testing was completed on the development Mac on 2026-11-01; see `QA.md` for coverage. Broader testing with real-world codecs and long clips remains future work.

## Next iterations

Use real clips to tune palette quality, dithering strength, performance, and file size. Optional text overlays and filters remain outside the current priority.
