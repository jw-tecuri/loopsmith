# Verification checklist

Run this before a release and after changes to timing, selection, crop, focus, or export. Record each run in the platform table, and add a [history entry](TEST_HISTORY.md) for anything new that was found.

## Release downloads

Check both SHA-256 checksums against the release notes. Mount the DMG and verify its Applications shortcut. Compare the app inside with the unzipped copy, verify both signatures and confirm the version and revision match the release tag. Launch a copy outside the disk image and eject the image.

## README screenshots

Before committing a screenshot, use a standard color profile such as Display P3 and check for personal details in both the pixels and metadata. A macOS screenshot can embed a display serial number in its ICC profile. Check the embedded profile even if the image viewer reports Display P3.

## Platforms

| Date | Mac | macOS | Toolchain | Scope |
| --- | --- | --- | --- | --- |
| 2026-12-28 | Apple M2 | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | Swift 6 migration and [rendered frame cache budgets](TEST_HISTORY.md#rendered-frame-cache-budgets). All 176 tests passed. The integrated exporter matched 74 baseline files. Four concurrent export rounds passed under Thread Sanitizer. No manual GUI pass. |
| 2026-12-27 | Apple M2 | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Bounded export concurrency and palette reuse](TEST_HISTORY.md#bounded-export-concurrency-and-palette-reuse) at `caf0a1d`. All 172 tests passed, including 10 cancellation cases. All 360 export comparisons matched. No manual GUI pass. |
| 2026-12-27 | Apple M2 | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Direct scaling](TEST_HISTORY.md#direct-scaling-and-output-based-palette-sampling) at `994c603`. All 168 tests passed locally. All 537 optimized export comparisons matched the prototype. Decoded and exported the six new scaling MP4s at 720p. No manual GUI pass. |
| 2026-12-27 | Apple M2 | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | 0.9.1 release candidate. All 161 tests passed locally. Repeated both loop-replica jump cases three more times with a fixed starting frame. Checked the three README screenshots for metadata and equal WebKit column widths at 320, 600, 838 and 930 pixels in both loading orders. No full manual GUI pass. |
| 2026-12-27 | Apple Silicon | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Export batching and frame reuse](TEST_HISTORY.md#export-batching-and-frame-reuse). All 153 tests passed, plus 78 release-mode tests. Compared 18 files against the prior commit. Checked crop fields offscreen. |
| 2026-12-26 | Apple Silicon | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Crop action spacing](TEST_HISTORY.md#crop-action-spacing). All 148 tests passed. Measured both rows offscreen at both window sizes with Free and 41:59 crops. |
| 2026-12-26 | Apple Silicon | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Import, PNG verification and build recovery](TEST_HISTORY.md#import-png-verification-and-build-recovery). All 148 tests passed twice. No manual GUI pass. |
| 2026-12-26 | Apple Silicon | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Editor layout and floating preview](TEST_HISTORY.md#editor-layout-and-floating-preview). All 142 tests passed. Checked both window sizes and preview behavior with a sample GIF. |
| 2026-12-26 | Apple Silicon | 27.3.1 (26C91) | Command Line Tools, Swift 6.4.4 | [Bayer slider](TEST_HISTORY.md#native-bayer-strength-slider--2026-12-26). All 141 tests passed. Compared 420 decoded exports with the benchmark prototype. |
| 2026-12-22 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | 0.8.0 release candidate. All 149 tests passed locally and in GitHub Actions. Verified the downloaded ZIP checksum, app signature, build revision and bundled notices. Launched the app and confirmed the editor window opened. No full manual GUI pass. |
| 2026-12-22 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | 146 tests passed, including destination protection, export progress and edit-list mapping. No manual GUI pass. |
| 2026-12-22 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | [Export scaling investigation](IMAGE_SCALING.md). Checked crop boundaries, pixel alignment, aliasing and five full-color APNG first frames. |
| 2026-12-22 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | RGB dithering review. 142 tests passed. Checked 80 exports against prototype bytes and 1,600 samples against exhaustive search. No manual GUI pass. |
| 2026-12-22 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Knoll and Two-color. 140 tests passed. Release build and 240 benchmark exports completed. No manual GUI pass. |
| 2026-12-21 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Full-precision RGB matching. 137 tests passed. Release build and custom GIF benchmarks completed. |
| 2026-12-21 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Ordered RGB dithering. 135 tests passed. Release build and 480 benchmark exports completed. |
| 2026-12-21 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | 128 tests passed with serialized editor cases and the simplified Ordered brightness calculation. |
| 2026-12-21 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Weighted K-means refinement. 128 tests passed. Compared release exports with the five-iteration prototype. |
| 2026-12-21 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Selection readout, locked crops, grayscale and palette-aware dithering. 125 tests passed. No manual GUI pass. |
| 2026-12-20 | Apple M2 | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Compression controls. All 112 tests passed. Checked sidebar layout and compared release exports. |
| 2026-12-20 | Apple M2 | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Bidirectional seeking and crop steppers. All 108 tests passed three consecutive times. Instrumented release window checks at 1080p60 and at the minimum editor size. |
| 2026-12-19 | Apple M2 | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | HD seek and playback regression. 106 tests passed. Window capture and simulated mouse and key events in an instrumented release build. |
| 2026-12-19 | Apple M2 | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Playback and export performance. All 105 automated tests passed. Compared release exports and offscreen playback against the previous version. |
| 2026-12-18 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Timeline and playback review. All 100 automated tests passed. Release build and signature verification passed. Manual GUI checks pending. |
| 2027-01-22 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Automated tests (50 pass). Overlapping clean and incremental app builds completed in sequence. A forced clean failure preserved the signed bundle and cleared the staging folder and lock. |
| 2026-12-17 | Apple Silicon, 16 GB | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Release GUI pass, checks 1–16. Check 6 used an outside drag in the GUI and an AppKit event test for Option-drag. All 89 automated tests passed. |
| 2026-12-17 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Whole-project review (88 tests passed). Regenerated all three QA clips in a temporary checkout and reproduced the 17 ImageIO samples. |
| 2026-12-17 | Apple Silicon | 27.3 (26C62) | Command Line Tools, Swift 6.4.4 | Automated tests (84 pass). Tested release publication with a mocked GitHub CLI for new, existing, and mismatched tags. |
| 2026-12-11 | Apple Silicon | 27.2.1 (26B131) | Command Line Tools, Swift 6.4.2 | Automated tests (48 pass) and release build of an earlier trim revision that restored End when the grid changed |
| 2026-11-02 | Apple M3, 24 GB | 27.0.1 (26A434) | Xcode, Swift 6.4.2 | Automated tests (47 pass); release build; manual checks 4, 6, 8, 9, 13, 14 and 15, plus the pause and Set Start part of 2 and the opening part of 3 |
| 2026-11-02 | GitHub `macos-14` runner | 14.8.9 | Xcode 16.2, Swift 6.0.3 | `.github/workflows/test.yml`: automated tests (41 pass) and release build (run 41540404261). The first run had failed to compile one test expression. |
| 2026-11-02 | GitHub `macos-latest` runner | 26.6.2 | Xcode 26.6, Swift 6.3.3 | Same workflow and result as macos-14 |

macOS 14 is still the declared minimum. The table records a historical build and automated test run on macOS 14; the app has not been checked there manually. GitHub retired `macos-14`, so hosted CI now targets `macos-latest`. Ongoing verification on the minimum OS would require a separate macOS 14 environment. ImageIO behavior (loop metadata, APNG timing, finalization) was investigated on macOS 27 only (`docs/IMAGEIO_AUTOMATIC.md`).

## Automated

The editor suite runs one test case at a time, including parameterized playback cases. While a test awaits the main queue, AVPlayer keeps advancing. Concurrent players can cause a test to miss the first pass or sample a different queue item. Other suites still run in parallel.

`bash scripts/test.sh` synthesizes its own clips and decodes the real GIF, WebP and APNG output: frame boundaries on millisecond, 90 kHz and variable-rate clocks, frames presented between track ticks (a movie clock and edit-list offset independent of the track clock), samples taking the frame whose interval contains them (24 → 50 fps on exact and millisecond clocks, a 1 ms first frame, an explicit Start just before a boundary), same-rate exports taking every frame once on rounded clocks, stable cadence and correct late export samples after a one-tick timestamp outlier, lead-ins, sub-millisecond sample spacing, crop geometry, palettes and dithering, cancellation while frames are added (including after ImageIO has started writing its scratch file; cancelling during ImageIO's finalization is manual check 12), validation reasons and the Automatic GIF memory limit, the WebP byte budget (size refusal preserves the previous file and merged samples fit a small budget), and the editor model without a window (import supersession, undecodable files, linked output size, frame-based positions, Start and End snapping, fixed End markers, loop boundaries and sample order, the frame counter around boundaries with and without a lead-in, and pausing onto a frame start).

Grayscale tests cover sRGB primaries, secondaries, dark and midtone colors, all 256 neutral shades, and decoded exports in each format. An exhaustive comparison of the lookup conversion with the direct sRGB transfer functions matched for all 16,777,216 8-bit RGB inputs.

APNG checks cover all nine compression levels, sparse and repeated frames, RGB and grayscale transparency collisions, moving more than 1 MiB of existing frame data to insert transparency, and rejecting invalid frame sequences, bounds and loop counts. The test parser checks PNG chunk CRCs.

Clip-end cases cover rounded durations with a real final picture, held pictures at larger frame steps, coarse clocks, and high source frame rates. Automatic GIF cases cover readable clipped deltas and preservation of an existing destination when the canvas or compressed frame data fails verification. Editor tests cover marker grabs, frame tooltips, sub-millisecond positions, zoom and pan gestures, automatic scrolling, visible sample ticks on long clips, and live crop edits. Playback tests check repeated pauses, picture readiness across both markers, starting outside the selection, and replacing the loop while paused past End. Hover tests check the one-second delay, cancellation and repeated updates during playback.

Decoder tests count live batches, check the source memory budget and verify that cancellation and encoder errors release in-flight work. Test both sides of the 60-frame and 64 MiB palette sampling thresholds, the 128 MiB rendered cache limit and the 4 MiB index buffer limit. Verify that a selection between 64 and 128 MiB keeps its original source-crop palette and that cancellation after caching more than 64 MiB preserves the destination. Include a small output with more than 240 source frames. Cancel during sampling, while filling the palindrome cache, on the return leg and near the final indexed write. Verify that the previous destination survives and that no staging folder remains.

Optimized palette tests cover sRGB round trips, weighted Oklab refinement, the five-iteration cap, exact preservation of sparse RGB colors, tie-breaking with transparency reserved and agreement with an exhaustive fixed-point Oklab search. Both K-means search paths are checked against a full scan, including coincident centers and ties at the pruning boundary. Cache tests reuse colliding keys across frames. Bayer tests check the strength labels, slider order, all 64 offsets at each scale for gray and RGB, channel clipping and canvas alignment at narrow and odd widths. With dithering off, two colors in the same five-bit cell stay distinct, including opaque index 255 with transparency reserved. The nearest-color test compares all 6,144 RGB values in 12 adjacent cells with a full search of the opaque palette.

## Rechecking performance

Use release builds on the same Mac and OS, with other builds stopped. For export, use the whole `test-media/landscape.mp4` clip at 640 × 360, frame step 2, 100% speed, loop count 0 and no delay. Compare custom GIF (optimized 256 colors, Bayer 3), Automatic GIF, WebP (lossy, quality 80) and full-color APNG. Also run reverse and palindrome custom GIF. Time at least two runs per case from the start of encoding through the final file write. Compare output files with `cmp` and investigate differences in decoded pictures, order, timing and loop metadata.

For playback, loop 0.5–2.5 seconds of the same clip. After a one-second warmup, sample process CPU over two four-second intervals. Check that the timeline and position advance together while export settings remain idle. Keep window size and visibility consistent between runs. The offscreen benchmark below used a 1120 × 790 editor and measured process CPU time divided by elapsed time.

## Palette benchmark inputs

Use these six synthetic clips in `test-media/` for palette comparisons. The playback clip generator only recreates the three clips listed under [Manual checks](#manual-checks).

| Benchmark ID | Source | Content | Source size | Source fps |
| --- | --- | --- | --- | ---: |
| shadow | [shadow.mp4](../test-media/shadow.mp4) | Dark gradient | 640 × 360 | 24 |
| color | [color.mp4](../test-media/color.mp4) | Color gradient | 640 × 360 | 24 |
| chart | [landscape.mp4](../test-media/landscape.mp4) | Test pattern with counter | 960 × 540 | 30 |
| detail | [detail.mp4](../test-media/detail.mp4) | Moving fractal | 640 × 360 | 24 |
| localized | [localized.mp4](../test-media/localized.mp4) | Localized motion over a gradient | 320 × 180 | 12 |
| comic | [comic.mp4](../test-media/comic.mp4) | Orbit comic, H.264 | 960 × 540 | 24 |

The original Ordered 3 and Bayer studies used a ProRes 4444 version of Orbit. The smaller MP4 has the same dimensions, frame rate and duration, but compression changes pixel values. Rerun both methods on the MP4 when comparing Orbit results.

Export from the start without cropping at 320 × 180 and 12 fps. Use four seconds for Orbit (48 frames) and two seconds for each other clip (24 frames). The original `chart.mp4` is byte-identical to the tracked `landscape.mp4`. For custom GIF and reduced-color APNG (compression level 6), use optimized color palettes with 16, 32, 64, 128 and 256 slots, including the reserved transparent entry.

## Scaling clips

These silent H.264 inputs are 1920 × 1080 at 12 fps, with eight frames each. Export the entire clip at 12 fps to full-color APNG first. Compare 1280 × 720, 960 × 540 and 640 × 360 at native pixel size. Check both motion and paused frames. See [export scaling](IMAGE_SCALING.md) for the renderer and benchmark settings.

| Input | What to inspect |
| --- | --- |
| [stripes.mp4](../test-media/stripes.mp4) | Horizontal and vertical variation at periods of 2, 3, 4, 5, 6 and 8 source pixels. Look for residual stripes in the leftmost band at 720p. |
| [sweep.mp4](../test-media/sweep.mp4) | Frequency sweep, zone plate and checkerboard. Watch for moving moiré patterns. |
| [text.mp4](../test-media/text.mp4) | Scrolling type on light and dark backgrounds. Check readability, halos and shimmer. |
| [lines.mp4](../test-media/lines.mp4) | Thin bright lines and rings. Check brightness, broken strokes and flicker. |
| [shapes.mp4](../test-media/shapes.mp4) | Rotating polygons. Check diagonal edges and fine outlines. |
| [gradient.mp4](../test-media/gradient.mp4) | Moving gray and black-to-white steps plus a ramp. Check edge overshoot and banding. |

The original scaling benchmark used ProRes 4444. These compact MP4s were encoded from the same generated frames. Compression and 4:2:0 chroma sampling change some pixel values, especially on thin colored edges. Use the same input files on both sides of any comparison.

## Manual checks

Use the release app (`bash scripts/build-app.sh`, then `dist/Loopsmith.app`) and the clips in `test-media/`. To regenerate the three playback clips below on macOS, run `bash scripts/generate-test-clips.sh` with the Swift toolchain and a current FFmpeg with libx264. The script overlays its own counters; no FFmpeg `drawtext` support is needed.

- `landscape.mp4`: 960 × 540, 30 fps, 6 s, with source time and a zero-based frame number in the upper-left corner. Add one to compare it with the absolute frame number in the timeline tooltip.
- `portrait.mp4`: the same stream, tagged with a 90° rotation.
- `lead-in.mp4`: the same video starting 1.523 s after its audio, so it has an empty edit before the first frame.

For check 20, generate an HD clip with long gaps between keyframes in a temporary directory. For the shorter variant, use 30 fps, six seconds and a GOP of 120 frames.

```sh
ffmpeg -f lavfi -i testsrc2=size=1920x1080:rate=60 -t 24 -c:v libx264 -preset veryfast -crf 20 -g 240 -pix_fmt yuv420p hd60.mp4
```

Use the playhead tooltip and arrow keys to reach exact source positions, then click the green S or red E button to set the corresponding marker. Save test exports in a new disposable folder.

When driving the app by script, the timeline and crop overlay need mouse events (CGEvent or in-process AppKit events). System Events clicks do not reach them. CGEvents posted with a modifier flag keep that modifier for later events unless the flags are reset.

| # | Area | Clip | Steps | Expected |
| --- | --- | --- | --- | --- |
| 1 | Frame boundaries | landscape | Use Normal, loop count 0, and step 2. Set Start to 1 s and go to Start. Step → to source frame 39 of 180, then Set End. Hover over E. | The hollow E tick shows only 39 in its tooltip. Go to Start shows frame 1 of 8 at 0.00 of 0.27 s. One step back shows −1 and −0.03 s. The export has 4 frames and lasts about 0.27 s. |
| 2 | Frame shown | landscape | Play, pause mid-frame, Set Start, Go to Start. Set Start back to 0 and use step 2. Click the timeline at 1.53 s, Set End, then Go to End. Go to the last frame and Set End. | Go to Start shows the same picture frame as the pause. Go to End shows the frame at the snapped 1.533 s tick. Set End on the final source frame snaps to the 6 s video boundary. |
| 3 | Lead-in | lead-in | Open. Press ← on the first frame. Drag S all the way left. | Opens at source time 1.52 s with the readout at 0.00 s, frame 1 of 180, 90 frames · 6.00 s. ← stays on frame 1. The Start tooltip shows 1. |
| 4 | Frame snapping | landscape | Use Normal, loop count 0, and step 2. Drag S to frame 2 and E to frame 30. Set Start to frame 3, then switch Frame step to 4. Click the E handle without dragging. Drag Start past End. Click between frames, pause mid-frame, then Set Start. Step ← and → a few times. | Start initially shows 2 and End 30. End remains at 30 when Start and Frame step change and when clicking the E handle without a drag. Repeating Normal reports a shorter seam after moving Start to frame 3. Dragging Start past End stops it at End and gives one frame. The playhead moves in whole frames and the absolute playhead tooltip matches the picture counter plus one. |
| 5 | Focus | landscape | Focus crop X, then click the upper and the lower video area. Focus crop W and output width, then click elsewhere without typing. | Every click releases the field, and → then steps a frame. No value changes. |
| 6 | Crop | landscape | Start playback, turn on Crop and Option-drag a rectangle. Drag it in small steps. Click both arrows beside each of X, Y, W and H. Check one-pixel steps in Free mode. Lock 1:1, resize from each edge and corner, then Option-drag a new square. W and H must remain equal. Repeat for 16:9 with the shorter side rounded to the nearest pixel. Turn Crop off. | Playback continues throughout. W and H stay constant while moving. With Crop off, the preview shows exactly the X/Y/W/H region. |
| 7 | Rotation | portrait | Open. | 540 × 960. |
| 8 | Validation | landscape | Open the clip, then drag S to 5 s and E toward 2 s. Select the full clip at frame step 1 with Automatic GIF and output width 4096 (on a 16 or 24 GB Mac). | End snaps to Start and the selection has one frame. The larger export needs about 12.66 GB. Export is disabled when the estimate exceeds half of physical RAM. |
| 9 | Unreadable file | a copy of `landscape.mp4` with every `avc1` replaced by `zzzz` | Open. | Alert "This video's frames cannot be decoded on this Mac…"; the previous clip stays loaded. |
| 10 | Export and preview | landscape | Export GIF, WebP, and full-color APNG. Move and resize the preview, click the editor and change a setting. Switch apps and return. Close the active preview with ⌘W, reopen it and try Done. Press ⌘Q with the preview open. | The animated preview stays above the usable editor, hides while another app is active and returns at the same size and position. Both close actions work. Quit exits. Relaunching shows only the editor. |
| 11 | Closed-window export | landscape | Start a 180-frame APNG export (960 × 540, frame step 1, full clip), close the editor, and wait. Repeat into a folder made read-only during the export. | The preview opens when done. On failure the editor reopens with the permission error and "Export failed." The temporary folder may remain empty if the parent is still read-only. Restore write access after the check. |
| 12 | Cancel an export | landscape | Start the same APNG export at level 6. Press Cancel during encoding, then repeat with ⌘Q. Repeat during “Finishing GIF…” with Automatic GIF. | APNG progress advances between frames and can stop before completion. Automatic GIF waits for ImageIO to finish. No partial output or staging directory remains. |
| 13 | Selection loop | landscape | With Normal, loop count 0, and frame step 2, set Start at frame 31 and End at frame 47. Click Go to Start. Replace the rectangle with the counter's screen bounds and run `screencapture -x -v -V 4 -R 0,0,100,100 seam.mov`, then start playback during the recording and pause afterward. This command was verified to accept the rectangle and destination on macOS 27.3. The process that runs it must itself be allowed to record the screen; permission granted to another application does not cover it. | The video counter repeats 30 → 45 (absolute frames 31–46, selection frames 1–16), never 46, and no black frame. The pause rests on a frame start. |
| 14 | Frame step | landscape | Set Start to 0, Frame step to 4, End to the tick at frame 13 (0.4 s), and loop count to 0. Switch between Normal, Reverse, and Palindrome, then set loop count to 1. | End stays at 0.4 s. Normal exports frames 1, 5, 9. Reverse exports 9, 5, 1. Both show a hollow End tick and report an even loop. Palindrome exports 1, 5, 9, 13, 9, 5 and reports a turnaround on End. A single play includes frame 13 in all three modes. |
| 15 | Speed range | landscape | Use Normal, loop count 0, frame step 2, and GIF. Set Start to 0 and End to 0.6 s. Check the rate note around 200%, then drag Speed to each end. | Around 200%, the note shows about "30 fps · 33 ms per frame". 800% shows "50 fps · 20 ms per frame", the orange note (8.3 ms frames held at 20 ms, plays at 333%) and 9 frames · 0.18 s; 12.5% shows 12,5% (or 12.5%), 4.80 s, and no note. |
| 16 | Clip boundary | landscape | Use Normal, loop count 0, and step 1. Drag **E** all the way right, then click Go to End and Set End. Change to step 7, move End earlier, then drag E fully right again. | The first selection keeps all 180 frames after Go to End and Set End. At step 7, dragging to the edge restores the hollow tick to 6 s, even though 6 s is off the step grid, and the export has 26 samples. |
| 17 | Play outside selection | landscape | Set Start at frame 31 and End at frame 47 in Normal with loop count 0. Play from frame 10, then from frame 60. Pause and resume outside the range each time. | Playback resumes at the displayed frame. From 10 it wraps at End. From 60 it runs to the end of the file. Both then loop the selection with unchanged trim markers. |
| 18 | Zoom and follow | landscape | Set Start at frame 31 and End at frame 47. Zoom to the selection. Pan with the gray thumb, then click the magnifying glass twice. Pinch or use ⌘ and vertical scrolling to zoom in again. Play or step across a visible edge. | The first click refits the selection and the second shows the whole clip. The view follows the playhead at the same zoom level. Neither marker changes. |
| 19 | Hover and playback | landscape | Hover over each marker and drag. During playback hover over Pause, a picker and a numeric field for a second each. Switch windows with a tooltip visible. Pause and resume several times, then step across both markers after three loops. | Frame numbers appear immediately and follow the drag. Button and settings help waits a second and disappears on window switch. Buttons show a pointing hand and text fields retain their text cursor. No black flash appears during pauses or steps. |
| 20 | HD seeking | 1080p H.264 with no black frames | Start with the full clip. Click random timeline positions and immediately press Play. Repeat after trimming, alternating between positions before Start, inside the range and beyond End. Drag back and forth across both markers. Hold each arrow key to repeat. | The picture remains visible. Playback continues from the chosen frame and wraps at the correct boundary. Dragging and stepping pause playback. The final picture and counter agree. |
| 21 | Compression | landscape | Launch a fresh app instance, open the clip and select WebP from the Format menu. Confirm Quality appears without a crash, then toggle Lossless and check Effort. Switch back to GIF. Export custom GIF and APNG with fixed and optimized palettes at 16 and 256 colors. Compare APNG levels 1, 6 and 9 with and without Reduce colors. Check that Format and Loop type have no default marker. Look for a hollow star (☆) beside 256 RGB colors, 256 GIF shades or 128 APNG shades, APNG level 6 and WebP method 4. Switch WebP between lossy and lossless. In the built app, check that each longer tick is centered under the thumb at Quality 80 or Effort 50 and stays fixed as you drag. Change Method and toggle Minimize size in each mode. | GIF and PNG retain identical decoded pictures, frame delays and loop counts across compression settings for a given palette. Lossless WebP preserves the same pixels. Lossy starts at Quality 80 with Minimize size on. Lossless starts at Effort 50 with Minimize size off. Each mode retains its slider and checkbox values when switching back. The Method dropdown offers 0–6, defaults to 4 and stays shared across modes. Delta encoding is automatic. Custom GIF and reduced-color APNG reserve one palette slot for animated exports. APNG offers levels 1–9 and defaults to 6. |
| 22 | Grayscale | landscape | Enable Grayscale and export each format, including both GIF modes and APNG with and without Reduce colors. In custom GIF, try 16 shades, enable Optimize palette, set Dithering to Strong and switch to 256 and back. Switch to reduced-color grayscale APNG, select 32 shades, turn Reduce colors off and back on, then switch to GIF and back. | The source preview stays in color. Export Preview shows shades of gray. Grayscale optimization starts off. At 256 GIF shades, both Optimize palette and Dithering disappear. At 16 shades, the checkbox returns checked and the previous dithering selection returns. APNG offers 16, 32, 64 and 128 shades with 128 marked as default. Turning Reduce colors off hides the palette controls and preserves all 256 levels. Turning it back on restores 32 shades. GIF still has 16 selected. |
| 23 | Editor layout | landscape | Open the packaged app. Compare 990 × 480 and 1120 × 790 content sizes with Free and 41:59 crops and four-digit output dimensions. Enter 1800 in H and verify that all four digits remain visible after moving focus. Scroll to Dithering and move through all seven stops. Switch between RGB and reduced grayscale in custom GIF and reduced-color APNG. | Playback buttons clear the divider. The visible gaps on both sides of each crop action button match the 5-point gap between Crop and its divider. Crop and output controls fit without clipping and the output fields align with the zoom button. Dithering starts at Subtle (Bayer 3). The right-aligned value fits even at Almost imperceptible. The six active tooltips show Bayer 5 through 0. Changing color modes preserves the strength. |
| 24 | Live filters | landscape, portrait | Pause and adjust Color Controls, then add Invert and change their order. Play through three wraps, toggle both effects, change output size and adjust the crop. Export each format. Open another clip. | Edits update the paused picture without moving the playhead. Playback continues with the active stack, including at the seam. The crop and effect order match the exported picture. A new clip starts with no filters. |

[Historical test results and benchmarks](TEST_HISTORY.md)
