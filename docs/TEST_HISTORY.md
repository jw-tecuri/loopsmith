# Testing history

These notes describe earlier builds. Run numbers refer to the original development repository. For the current procedure see [QA](QA.md).

## Anamorphic preview and export safety

A 40:33 pixel aspect fixture produced an 80 × 48 composition image and a 96 × 48 decoded still. On a 120 × 60 canvas, the moving picture originally ended 16 pixels early. After correcting display geometry, both paths covered columns 12 through 107 inclusive. [Canvas tests](../Tests/LoopsmithTests/CanvasTests.swift) check the same margins with and without cropping.

[Editor tests](../Tests/LoopsmithTests/EditorTests.swift) deliver a late file drop while the export destination is being chosen and simulate an interrupted seek with Play pending. [Export tests](../Tests/LoopsmithTests/ExportTests.swift) check dangling destinations, WebP staging links and selections entirely before the first frame. The separate [preview memory investigation](investigations/preview-memory.md) compares three ways of opening large exports.

## Canvas geometry and export

The default SwiftUI menu drew a narrower bezel for short titles even in an 84-point frame. The native pull-down keeps its width as the title changes. The menu test checks every preset and distinguishes the visible Free option from the hidden item that supplies the button title. An offscreen player test checks the gray guide against the unused area and the picture before and after zooming.

Rounding the left and right edges independently made an odd-width video alternate between two widths when moved at half scale. The renderer and hit targets now use a fixed rounded size and clamp the rounded origin. [Canvas tests](../Tests/LoopsmithTests/CanvasTests.swift) cover every offset of a 79 × 47 video inside a 100 × 68 canvas at half scale, plus the 1 × 1 output limit.

A second fixture places a white overlay wholly in the green top margin above an off-center crop. The tests decode GIF, APNG and lossless WebP and check the overlay, margins and video colors. A separate test checks playback transitions when adding and removing a canvas without filters or overlays, and verifies that the clock advances while moving the video.

## Filtered export memory

On an M2 with 16 GB of RAM, an optimized command-line harness exported the 1080p gradient fixture with Color Controls at 12 fps. A single 192-frame, 960 × 540 full-color APNG reached 1,591 MiB peak process RSS with direct CGImage input. Clearing caches, recreating the context or wrapping the pixels in another CGImage did not stop growth. With bitmap input the same export peaked at 100 MiB and produced an identical file. Resident memory after twelve eight-frame exports dropped from 803 to 50 MiB and stayed at 50 MiB after forty exports. At 480 × 270, separate 768-frame exports peaked at 96 MiB for full-color APNG and 94 MiB for optimized GIF.

A repeat after adding grayscale input conversion peaked at 104 MiB for the 192-frame export. Resident memory was 56 MiB after forty short exports. The long export and the P3, HLG and PQ charts still matched byte for byte.

At a 320-pixel long edge, 11 of 14 repository APNG comparisons matched byte for byte. Color, detail and shadow differed by at most one channel level on fewer than 0.02% of pixels per clip. Passing the original BGRX bytes directly to the bitmap initializer produced the same differences. The P3, HLG and PQ charts matched byte for byte, as did 640-pixel comic GIF and WebP exports.

## Exposure toggles during playback

A muted comic playback probe toggled Exposure 90 times, first alone, then with Gaussian Blur, then alone again. It sampled AVPlayerLayer readiness roughly every 10 ms. With Exposure alone, the original code replaced the playing item on each toggle and the layer reported 113 samples without a ready picture. The middle 30 toggles had no such samples. Keeping the same composition while bypassing the effects produced zero unready samples across all 90 toggles. Neither run reproduced a permanent blackout. The regression test checks actual pixel changes at −4 EV and unchanged player item and composition identity while the clock advances.

## Playback color

The comic clip exposed oversaturation on the main player layer. Capturing decoded buffers alone understated the change. A temporary window displayed the same repeated source frame through native playback, neutral Tone Curve with and without explicit composition color tags, and a decoded full-color APNG. The figures below are mean absolute RGB differences from the displayed APNG, in 8-bit levels after converting the window capture to sRGB. They include scaling differences. At a 640-pixel long edge the comic result improved from 9.54 to 1.60 with Rec. 709 primaries and matrix and the sRGB transfer function. Native playback measured 3.15.

Synthetic 10-bit HEVC charts used a neutral ramp and saturated and muted color patches. At 960 × 540 during playback, error dropped from 9.25 to 0.61 for Rec. 709, from 3.72 to 1.43 for Display P3 and from 3.25 to 2.76 for Rec. 2020 SDR. Repeated at 640 × 360 with similar results.

On Rec. 2020 PQ and HLG, forcing SDR tags made the first paused picture after attaching a composition differ sharply from subsequent playback. At 640 pixels the error went from 57.22 to 2.84 on Play for PQ and from 26.93 to 0.74 for HLG. Leaving HDR color settings to AVFoundation kept the paused and playing pictures consistent in that test, though the SDR export still differed. The track HDR characteristic distinguished PQ and HLG from all three SDR charts.

## Short-loop playback on CI

[The zoom build](https://github.com/jw-tecuri/loopsmith/actions/runs/52512607562) timed out preparing a marker-crossing check and waiting for the third filtered pass. The marker test had targeted one specific queued item for a 130 ms sampling interval. Setup now follows queued replicas until it observes a decoded picture in the interval. The test still requires the same item to survive the pause and steps, verifies picture timestamps and watches layer readiness.

The filter timeout reported a ready picture at 0.333334333 s, rate 1 and no player error, consistent with a previously observed stalled replacement. A single timeout snapshot cannot prove the clock stayed fixed. The recovery test simulates a stationary clock by pausing the underlying player while the editor still requests playback. It checks that a fresh filtered item advances and that an explicit editor pause prevents recovery.

[The following run](https://github.com/jw-tecuri/loopsmith/actions/runs/52514444817) passed both cases but timed out after pausing a one-picture loop. The clock read 87.8 ms inside the expected 67–100 ms picture. The log did not record whether the seek had settled. The check now requires a completed seek, zero player rate, both the player clock and decoded picture inside that presentation interval, and the exact raster playhead. It passed eleven consecutive local runs.

## Hard cuts and filter changes

Two synthetic clips used different solid colors before, inside and after a 1.00–1.25 s selection. Seeking exactly to Start sometimes exposed the preceding picture on both native and filtered wraps. Replacing the player item also produced brief black samples. After moving the queued seek just inside Start and holding the displayed picture beneath the player during replacement, all 1,176 window samples showed the selected color. Runs covered native playback, neutral Tone Curve and repeated removal and addition of the filter.

A repeat during automated testing found one black sample among 1,396 captures. It was the last sample of a filter replacement run. The cause remains unconfirmed. Follow-up runs marked missing buffers and unready layers with distinct colors, then repeated the original capture during another full test run without the diagnostic colors. Across 434 filter changes, all 4,686 follow-up samples showed the middle shot. Repeat [manual check 28](QA.md#manual-checks) when changing player item replacement or loop timing.

A temporary test build delayed the first filtered pictures by 600 ms while switching between native playback and Tone Curve on two-second loops. The clock advanced while the player layer was unready. With a fixed 250 ms hold, the center of the captured window went black in 42 of 320 samples on the hard-cut clip and 43 of 321 on the comic. Waiting for sustained display readiness produced no black center samples in 320 captures per clip. The timing was injected to test slow swaps. It does not establish the cause of the earlier isolated black sample.

A separate probe simulated a renderer failure on the first wrap of each new HDR still. Across PQ and HLG clips it exercised 14 retries while switching between Tone Curve and Invert. The opening still followed the filter changes, and none of 481 sampled frames had a black test patch. This checks the retry path without reproducing a hardware failure.

## HDR loop transitions

A temporary window used the editor and PlayerView with 960 × 540 static 10-bit HEVC charts at 24 fps, a 640 × 360 output and a half-second selection. ScreenCaptureKit captured that window at 320 × 180 in sRGB for six wraps per case. A corner marker identified the opening still. The table shows mean absolute RGB differences in 8-bit levels between the still and ordinary playback, sampled away from the marker. These measurements describe the captured image, not physical HDR display luminance.

| Chart | No filters | Neutral Tone Curve |
| --- | ---: | ---: |
| Rec. 709 SDR | 0.13 | 0.36 |
| Rec. 2020 PQ | 12.31 | 12.42 |
| Rec. 2020 HLG | 16.56 | 16.69 |

A second probe added a patch that changed brightness each frame. Clearing the still's contents while keeping its timing marker removed the color shift in the static patches, but the prior loop's last picture remained visible for roughly two display refreshes at 60 Hz. Check both color and first-frame timing when testing a replacement.

With neutral Tone Curve, both HDR patch clips also held their last picture after the second wrap while the clock kept advancing. Native playback continued updating. The PQ clip showed the same behavior with the opening still restored. The same freeze appeared on the comic clip. AVPlayerLooper queued 22 items in the half-second test. Two pre-positioned successors restored motion in short runs but occasionally held one picture for an entire pass under load. With just one successor, every complete half-second pass in a longer window capture showed motion during a concurrent build and test run. The comic clip completed 22 measured passes, PQ completed 23 and HLG completed 22. Each pass contained 11 or 12 distinct sampled pictures at 24 fps. The regression test checks for advancing picture timestamps on four successive filtered items. A separate probe starting filtered playback from an already positioned frame advanced on 24 of 24 starts when the redundant seek was skipped.

### HDR still prototypes

On macOS 27, matching the source dynamic range in AVAssetImageGenerator and drawing the result in an HDR CALayer reduced the neutral Tone Curve difference to 2.99 for PQ and 6.01 for HLG. Rendering to extended linear Display P3 without retaining the source transfer function increased the difference to over 22 for both.

The closest temporary prototype preserved the source PQ or HLG color space through filtering, rendered a 10-bit video-range buffer with Rec. 2020 metadata and presented it immediately using AVSampleBufferDisplayLayer. Median differences across marked captures were 0.20 for PQ and 0.22 for HLG without filters, 0.20 for both with neutral Tone Curve and 0.45 and 0.43 with Invert. These are sRGB window captures on one Mac. The integrated implementation was then checked with the same charts. Median differences were 0.18 (PQ) and 0.14 (HLG) without filters, 0.46 and 0.16 with neutral Tone Curve, 0.48 and 0.54 with Invert and 0.18 for both at 639 × 359 with neutral Tone Curve. The PQ Tone Curve run included a transient shift in the underlying player as well as the overlay. Rapidly toggling Invert 62 times per clip produced no blank captures across 613 samples. Physical HDR luminance and the macOS 14 fallback have not been tested on separate hardware.

## Neutral adjustments and additional effects

The nine Light & Color filters preserved every channel of a grayscale and RGB ramp at their defaults on the M2. Tone Curve, Shadows & Highlights and Temperature & Tint previously used non-neutral demonstration settings.

Bokeh Blur and Edge Work were enabled for testing despite the playback and preview limitations below. Each filter ran on comic, landscape and portrait for one second at 12 fps with a 640-pixel long edge. All 18 files decoded to the expected 12 nonblank frames each. Full-color APNG and lossless WebP decoded identically at every frame. GIF introduced the expected palette differences. This comparison checks the encoders independently of playback smoothness. It does not establish that Edge Work matches live preview.

## Playback transitions and drawing filters

During repeated switches between Gaussian Blur plus Invert and native playback on a short comic loop, the player sometimes reported rate 1 while the clock stayed at 0.333334333 seconds. Retaining the outgoing looper or clearing the queue still reproduced the stall. Setting the replacement item’s initial seek before enqueueing passed six runs of 24 cycles. The regression test uses three cycles, waits for the next native loop item to advance and checks pause and resume. A separate test switches filtering on and off beyond End and checks that the replacement starts at the displayed frame or later, advances and retains the end of the video as its first boundary.

Line Drawing produces black lines on transparency. Compositing over white before the next effect restored visible lines. Across the same 14 clips and seven sizes as the catalog study, all 98 playback captures contained black and white pixels. Median first-frame luma SSIM against full-color APNG was 0.9913, with some fine contour differences. Edge Work produces white contours. A white background gave blank images and a misleading perfect match. Over black its median SSIM was 0.7708, with 74 of 98 cases below 0.95. Both probes observed all 1,113 expected frames per effect.

A one-pixel stripe confirmed that Box Blur inputs 1, 3, 5 and 7 spread over exactly that many pixels. Input 8 also spread over seven. The control now maps radius to odd kernel width, preserving the original default appearance.

## Filter catalog and preview bounds

Playback could crash when AVFoundation supplied a Core Image frame with infinite extent. Its width and height can be finite numbers too large to convert to integers. The renderer now bounds that frame to the source video before calculating the crop. A regression test uses an unbounded red image and inverts the right half. It checks the filtered output size, the original and inverted pixels while editing the crop, and an empty input.

The filter study covered 14 clips at seven long-edge sizes from 320 to 1920 pixels on an Apple M2. Across the 25 selected additions, short playback probes observed 27,805 of 27,825 expected frames. Median first-frame luma SSIM against decoded full-color APNG was 0.9991. Edge Work showed large preview differences. Bokeh Blur dropped frames in the full sweep, though isolated repeats played smoothly. Both were left out.

At default settings all 25 additions matched their prototypes byte for byte in RGBA on 320 × 180 and 540 × 960 checkerboards. Both slider extremes rendered at each size. These checks used macOS 27.3.1. The macOS 14 check covered SDK availability only.

## Live filter playback and export

On the Apple M2, changing the composition on a playing item sometimes left the clock frozen while the player reported rate 1. Removing a composition directly from the paused item could also fail with “Operation Stopped”. During playback, parameter edits now update the renderer snapshot. Changes that require a different composition prepare a new item and resume at the displayed frame. A paused item redraws in place after any pending scrub. The three filter playback tests passed 12 consecutive runs after this change. They check actual pixel changes, scrubbing, clip replacement, crop adjustment, a complete filtered wrap and restoring native playback.

A 72-frame filtered GIF exposed a sampling error. Cached exports included more than the intended 60 palette samples. The regression test compares the global GIF color table with one built independently from the 60 selected positions. Cancellation during filtered palette preparation preserved the destination. With filters off, 74 optimized-build GIF and APNG files matched the saved cache study baselines byte for byte.

## Playback after a loop

[The Swift 6 CI run](https://github.com/jw-tecuri/loopsmith/actions/runs/52279416718) timed out during the setup seek before the forward marker step. [The next run](https://github.com/jw-tecuri/loopsmith/actions/runs/52281301012) passed both marker cases but timed out during the equivalent setup seek before the jump sequence. Neither log identified which seek condition failed.

Both tests now wait for playback to reach an interior frame on a new loop item without a separate setup seek. The marker test attaches the video output between the two starting frames and still checks the decoded pictures on both sides of each marker. The jump test starts its first jump during playback, just like the six that follow. Both tests still monitor display readiness and item continuity.

## Rendered frame cache budgets

Compared 64, 128, 256 and 512 MiB cache budgets using the Swift 6 exporter at `5ab45ff` on an Apple M2. Each budget ran once per setting in a fresh process, in shuffled order. All four outputs matched byte for byte in each of 1,196 settings. The 64 MiB threshold for sampling rendered pixels stayed fixed so the palette would not change.

The main matrix used 72 samples at 12 fps from each of the 14 test videos, repeating shorter clips by stream copy. It covered all palette sizes for optimized GIF and indexed APNG in all loop types, plus fixed palettes and Automatic GIF for palindromes. Both color and grayscale were included. Rotating the long edge among 672, 960 and 1344 pixels put 350 settings in each of three groups that first fit at 128, 256 or 512 MiB. The comparison below uses only the newly cached group at each step. Positive time savings mean faster exports.

| Budget change | Median time saved | Total time saved | Median increase in peak process memory |
| --- | ---: | ---: | ---: |
| 64 to 128 MiB | 10.86% | 14.51% | 62 MiB |
| 128 to 256 MiB | −0.55% | 2.37% | 130 MiB |
| 256 to 512 MiB | −6.26% | −5.72% | 272 MiB |

The 128 MiB limit gave the strongest gain for its memory cost. These cases deliberately cross cache thresholds. Individual timings can vary and the mix does not represent typical usage.

An additional 90 settings used the same 72-sample Landscape, Comic and Gradient selections at 640, 672, 960, 1344 and 1920 pixels, in all three loop types with 256-color optimized GIF and indexed APNG. The remaining 56 used eight samples from each original video, with both formats at 640 pixels in palindrome order and 2048 pixels in normal order.

After integrating the 128 MiB cache, all 56 short exports and 18 six-second exports at 672 pixels matched the 64 MiB baseline byte for byte. The longer cases covered each applicable combination of format, palette mode and loop type.

The Swift 6 Thread Sanitizer check ran four rounds of concurrent exports through a shared exporter. Each round exported Landscape as a 672-pixel fixed-palette palindrome GIF, 320-pixel indexed and RGB APNG, and 320-pixel lossy WebP. The test cancelled a different export in each round, checked that the original file survived, compared the remaining files across rounds and checked for leftover staging folders. No races were reported.

## Bounded export concurrency and palette reuse

Compared the optimized exporter at `caf0a1d` with `9e02507` on an Apple M2. All 349 output hashes matched. The first 308 cases used the first eight samples at 12 fps from all 14 repository MP4s, scaled to 320 and 640 pixels on the long edge. Each size covered RGB APNG and optimized GIF and indexed APNG at 16, 32, 64, 128 and 256 slots, with Bayer 3 and PNG compression level 6.

The remaining 41 cases used the same frame rate. Landscape and Lead-in at 320 pixels and Portrait at 640 used 72 samples and all 11 settings. Fractal at 320 pixels and Comic at 640 used 24 and 48 samples respectively, with RGB APNG and both 256-slot formats. Two 72-sample Landscape GIFs at 640 pixels tested reverse and palindrome playback at 256 slots.

Eleven additional Landscape comparisons matched byte for byte. They covered optimized and fixed grayscale palettes, direct grayscale APNG, single frames, a 72-frame 960-pixel GIF above the rendered cache budget, 2880-pixel GIF and indexed APNG above the mapping and compression budgets, and 1920-pixel RGB APNG above the compression budget.

## Direct scaling and output-based palette sampling

Compared the optimized exporter at `994c603` against saved [direct vImage prototype](IMAGE_SCALING.md) files. All 532 short exports matched byte for byte. The input set comprised the eight MP4s from `6d863a1` and the six original ProRes scaling patterns. Each used eight samples at 12 fps. Full-color APNG, 256-color indexed APNG and 256-color custom GIF covered seven long-edge sizes (320, 480, 640, 960, 1280, 1440 and 1920) and an off-center crop scaled to 341 × 215. The 320-pixel tests also covered smaller palettes, fixed and optimized 64-shade grayscale, and lossy and lossless WebP.

Five longer exports also matched. Landscape GIF at 320 pixels used 60 and 72 frames to cross the frame-count limit. Landscape GIF at 1280 pixels used 24 frames to exceed the rendered-frame memory limit. Orbit and Landscape indexed APNG exports used 48 frames at 640 and 720 pixels respectively, within the cache budget. All five used 256 colors, optimized palettes, Bayer 3 and 12 fps.

Separately, all six [compact MP4s](QA.md#scaling-clips) decoded and exported eight full-color APNG frames at 1280 × 720. The two-pixel stripe band retained the same 1.5-level residual standard deviation as the ProRes version on the first frame in both directions. Use the same input encoding for both sides of any pixel comparison.

## Palette sampling overlap and parallel compression

Compared release exports with the reference files from `9550588` on an Apple M2. Each of the 84 cases ran three times. All 252 files matched byte for byte. The eight MP4 fixtures covered GIF and indexed APNG at 16, 32, 64, 128 and 256 colors with Bayer 3 and APNG level 6. The checks used 12 fps and 320 × 180 (180 × 320 for Portrait), starting at the first picture and covering two seconds per clip or four for Comic. The four additional cases used Landscape at 256 colors and 15 fps, with 30 frames at 960 × 540 and 90 frames at 320 × 180.

Six further comparisons with `750d62e` covered direct RGB and grayscale APNG, indexed grayscale APNG, custom GIF and 2560 × 1440 GIF and indexed APNG above the parallel compression budget. All matched. A focused Thread Sanitizer run reported no races in 1,000 parallel candidate selections.

## Parallel palette mapping

Compared release-mode exports with the serial mapper at `c7faf76`. All 62 files matched byte for byte. GIF and indexed APNG used optimized color palettes and Bayer 3. The six MP4 fixtures covered all five palette sizes at 320 × 180 and 12 fps, using the first two seconds of each clip and four seconds for `comic.mp4`. Two additional exports used the first two seconds of `landscape.mp4` at 960 × 540, 15 fps and 256 colors.

A focused Thread Sanitizer run reported no races across 1,050 synthetic cases with repeated mappings. These covered all five palette sizes, both transparency settings, all seven dithering settings, random and duplicate colors, and frame heights of 1, 2, 3, 7 and 31 pixels.

## Export batching and frame reuse

Compared release-mode exports against `7c62ab9` using the same explicit Bayer 3 setting. All 18 output files matched byte for byte. The check used `landscape.mp4` at 211 × 119 and 15 fps, with 24, 60 and 61 source frames. Each length covered grayscale reverse and RGB palindrome in custom GIF, indexed APNG and lossy WebP. The palette formats used 32 optimized entries. The 61-frame selection exceeds the palette sampling limit and exercises the second decoding pass.

A separate comparison isolated overlapping decoding on the six-second landscape clip at 640 × 360 and 15 fps. Median times over three trials fell from 1,816 to 1,486 ms for custom GIF, 1,957 to 1,620 ms for indexed APNG and 2,343 to 1,939 ms for lossy WebP. Both palette formats used 256 colors and Bayer 3. Short clips that reused all rendered frames saw little change from overlapping decoding.

Offscreen checks at 990 × 480 and 1120 × 790 confirmed that the 57-point crop fields fit four-digit values including 1800 and 6888. The earlier 48-point height field was narrower than the 52.4 points needed for 1800.

## Import, PNG verification and build recovery

- Tested extreme seeks and duplicate timestamps with an unknown frame rate. The import probe now uses the same nanosecond bounds as export without deriving the frame cadence twice.
- Tested PNG verification with incorrect frame delays, invalid disposal and blend values, a mismatched color mode and a missing palette. Compared 60 release-mode exports with `970302d`. GIF and indexed APNG files matched byte for byte across six clips at 320 × 180, 12 fps and all five palette sizes.
- Exercised the build script’s installation and cleanup steps with temporary bundles. Fresh installation and replacement succeeded. A failed move and a termination signal restored the previous app. A conflicting directory left the previous app in staging with a recovery message. A regular file and a dangling symlink at the destination were both left untouched.

## K-means pruning and row-by-row palette mapping

Compared release-mode exports against `1f0d7da` on an Apple M2 with macOS 27.3.1. All 60 files in the Oklab comparison below matched byte for byte. The mapper kept its 2 MiB cache.

A separate release-mode comparison with `1f0d7da` checked 2,100 synthetic frame mappings. It covered all five palette sizes, both transparency settings, five histogram sizes including the pruning threshold and one color above it, six widths (1, 3, 7, 8, 13 and 257) and all seven dithering settings. Palette bytes and mapped indices matched throughout.

The initial optimization benchmark ran each version three times per format with optimized colors and Bayer 2, before the final cleanup of the initialization and sparse search loops. Values below are medians in milliseconds, including palette sampling and file writing. The 960 × 540 test pattern uses the first two seconds of `landscape.mp4` at 15 fps. The other clips use the settings below. These synthetic clips illustrate how the gains vary with the number of distinct colors.

| Clip | Colors | GIF before | GIF after | APNG before | APNG after |
|---|---:|---:|---:|---:|---:|
| Test pattern | 256 | 975 | 842 | 1,073 | 931 |
| Test pattern | 16 | 816 | 711 | 936 | 837 |
| Orbit | 256 | 1,235 | 1,041 | 1,307 | 1,082 |
| Moving fractal | 256 | 562 | 444 | 616 | 511 |
| Dark gradient | 256 | 226 | 215 | 259 | 245 |

## Optimized color palettes in Oklab

Compared the native implementation with the D8 prototype using the dark gradient, color gradient, chart, moving fractal, localized motion and Orbit clips. The release-mode check used 320 × 180 at 12 fps, 24 frames per clip (48 for Orbit), Bayer 2, all five palette sizes and both custom GIF and reduced-color APNG. All 60 exports matched the prototype’s decoded RGB pixels and file sizes. The decoded frames were fully opaque, including after applying delta frames.

A separate exhaustive check converted every 8-bit RGB triplet to floating-point Oklab and back without a byte change. All 16,777,216 triplets had distinct fixed-point Oklab coordinates. This checks exact matches. The nearest-color regression test separately compares the search tree with a full scan.

## Crop action spacing

The earlier offscreen layout check used a different SDK version from the app build. Native button widths changed with the SDK, so the fixed 26-point column looked correct in that check even though the buttons extended past its edges in the app.

Repeated the offscreen check using the packaged app’s SDK and deployment target. At 970 × 480 and 1120 × 790, with both Free and 41:59 crops, the visible gaps on either side of Reset Crop and Use Crop Size for Output matched the gap from the divider to Crop. Each measured 10 pixels at 2× scale (5 points).

## Editor layout and floating preview

On 2026-12-26, rendered the editor offscreen at 970 × 480 and 1120 × 790 with a 7680 × 4320 source size, the 41:59 crop preset and four-digit output dimensions. The zoom button and output controls share the original 12-point trailing margin.

A temporary test build opened the sample sunset GIF. The preview stayed above the active editor, disappeared when Finder became active and returned with its frame unchanged. Closing it with ⌘W kept it closed across another app switch. After reopening it, Return invoked Done and closed it.

## Immediate playback after a wrap — 2026-12-26

[The first Bayer CI run](https://github.com/jw-tecuri/loopsmith/actions/runs/51863815052) timed out waiting for the first playing clock after a jump in the post-wrap case. The log did not identify the target or player state, so the cause is unconfirmed. The test now waits for the replica to display and advance and for the setup pause to finish. Each of the seven jumps still presses Play immediately after seeking and checks the first playing clock against the requested frame. A timeout now reports the target, actual clock, rate, waiting reason, seek state and any editor error.

[The next run](https://github.com/jw-tecuri/loopsmith/actions/runs/51864332425) passed the jump test. The separate marker test timed out before the forward step with no decoded timestamp at 0.8 s. The test now attaches one output to the visible item before seeking. After each seek finishes, it copies the picture for the paused item time directly. A paused frame can already have been delivered, so requiring a new buffer at the host clock is inappropriate. The test still checks frame identity, the seek clock, layer readiness and item continuity.

## Native Bayer strength slider — 2026-12-26

Compared Off and all six Bayer scales with the native benchmark prototype using a dark gradient, a color gradient, a chart, a moving fractal, localized motion and a comic scene. The comic contributed 48 frames and the others 24 each at 320 × 180 and 12 fps. With optimized RGB palettes of 16, 32, 64, 128 and 256 entries, all 420 decoded GIF and indexed APNG exports matched the prototype pixel for pixel.

The benchmark width is divisible by eight, so it cannot detect a pattern that drifts horizontally between rows. A separate regression test constructs the expected Bayer ranks recursively and checks every pixel of 16 rows at widths 1, 2, 3, 8, 13 and 16 in RGB and grayscale.

## Marker stepping after looping — 2026-12-23

[The first Ordered 3 CI run](https://github.com/jw-tecuri/loopsmith/actions/runs/51297057460) timed out waiting for the decoded picture at 0.5 s before the backward step. The log did not distinguish a missing buffer from a display timestamp inside the frame. The test now attaches the video output before seeking and checks the decoded picture against the 10 fps fixture’s frame interval. It still checks the exact player seek position, layer readiness and item identity. Timeouts include the last observed display time.

## Ordered 3 — 2026-12-23

Compared the Adaptive Bayer implementation with its prototype on five synthetic clips (dark gradient, color gradient, chart, moving fractal and localized motion). Each clip contained 24 frames at 320 × 180 and 12 fps. Optimized custom GIF and reduced-color APNG exports at 16, 32, 64, 128 and 256 palette slots matched all 50 prototype files byte for byte. Decoded frames also matched. A separate local comparison against exhaustive palette search matched all 100,000 seeded random inputs across the same palette sizes.

In three timed runs per setting, the prototype averaged 239 ms per GIF and 279 ms per APNG, compared with 276 and 325 ms for Ordered 1 and 317 and 358 ms for Ordered 2. These are means of per-clip, per-size median times. Ordered 1 had the lowest RGB error after averaging complete 8×8 tiles. Ordered 2 had the lowest error in frame-to-frame luma changes. These synthetic clips do not predict every video's trade-off between speed, banding and shimmer.

## WebP format selection — 2026-12-22

In 0.8.0, selecting WebP could abort the app before export. The crash reports showed that measuring the native slider knob inside a SwiftUI layout pass triggered another layout update. The editor now defers the measurement until the slider appears and reuses the result for Quality and Effort.

The automated alignment check covers both defaults. For the first-use path, a local test opened the Format menu on three fresh launches with the landscape fixture, selected WebP and completed eight rounds of mode and format changes per launch. The original build also passed some runs, so keep the fresh-launch step in manual check 21.

## Export safety, progress and edited movies — 2026-12-22

The preceding CI run sampled 0 s instead of 3 s at the first positive player rate. The failure did not recur in 480 local starts. The resume test now waits for the paused seek to complete. It and the immediate-play tests capture the first [playing transition](https://developer.apple.com/documentation/avfoundation/avplayer/timecontrolstatus-swift.property) synchronously and require the clock to be inside the requested frame. A separate local run passed 120 starts alternating settled seeks and immediate play after a burst. The cause of the original 0 s reading remains unconfirmed.

Destination checks cover the source video itself, another name for the same file via a hard link, and a directory at publication time. Check that the input and existing output survive rejection. Both GIF modes, APNG and WebP must reach 100% exactly once after publication. Automatic GIF must reach its finishing threshold exactly, including with three frames where floating-point operation order matters.

The edit-list test covers a mid-picture cut, reordered and repeated ranges, different playback rates, duplicate timestamps, a held final picture and an empty sample list. To compare mapping cost, use an optimized build with 18,000 sorted samples at 30 fps. Divide them into equal contiguous edits in reverse edit order at normal speed. Median mapping times over three runs on Apple Silicon were 2.6 → 2.9 ms for one edit, 15.2 → 2.6 ms for 100 and 41.8 → 2.6 ms for 300. All timestamps matched. This measures mapping only, excluding file I/O and decoding.

## Knoll and Two-color — 2026-12-22

Compared the bounded caches and accelerated searches with the original full-RGB prototypes using a dark gradient, a color gradient, a chart and a moving fractal. Each clip had 24 frames at 320 × 180. Ran three release exports per setting for optimized custom GIF and reduced-color APNG at 16, 32, 64, 128 and 256 slots. All 80 files matched the corresponding prototype bytes. The table compares means of per-case median times.

| Dithering | GIF prototype | GIF optimized | APNG prototype | APNG optimized |
| --- | ---: | ---: | ---: | ---: |
| Knoll | 316 ms | 304 ms | 372 ms | 357 ms |
| Two-color | 507 ms | 353 ms | 550 ms | 396 ms |

On the 256-slot moving fractal, Two-color GIF fell from 2,352 ms to 1,205 ms. Inspect this clip for grain in motion, then check smooth gradients for banding. Two-color can trade local color accuracy for less texture. The former RGB default, now removed, averaged 257 ms for GIF and 312 ms for APNG in the original comparison.

Tests compare the Two-color search with exhaustive scoring of all palette pairs and 16-dot ratios. They also cover mixing near index 255, cache collisions at opaque index zero, switching methods on the same palette, restoring the RGB selection after grayscale, canvas alignment and palindrome playback order in exports.

After deferring the RGB nearest-color lookup for Two-color, repeated all 80 file comparisons with identical results. A separate release-mode check compared the chosen cost with a full search of solids and every pair at all 15 intermediate ratios. It covered 160 pseudorandom input colors per palette size with and without reserved transparency. The largest excess cost in double precision was below 1e-12.

## Full-precision RGB matching — 2026-12-21

Compared None, Floyd–Steinberg and Sierra against `99d365a` on a dark gradient, a color gradient, a chart and a moving fractal. Each clip contributed 24 frames at 320 × 180. Tested optimized custom GIF at 16, 32, 64, 128 and 256 palette slots. Measured RGB RMSE against full-color renders both per pixel and after averaging 4 × 4 blocks. The percentages below compare means across the 20 cases per mode. Export times include palette preparation and writing and use the median of three release runs per case.

| Mode | Pixel RMSE | Block RMSE | File size | Export time |
| --- | ---: | ---: | ---: | ---: |
| None | −5.9% | −9.6% | +9.3% | +9.5% |
| Floyd–Steinberg | −4.0% | −3.1% | −7.4% | +9.5% |
| Sierra | −3.5% | −3.0% | −6.1% | +8.7% |

With None, the 64-slot chart now reproduces all 202,561 pixels of RGB (0, 221, 0) exactly. Previously the lookup replaced them with (6, 216, 0). Preserving finer distinctions also increased the dark gradient GIF from 66,655 to 124,187 bytes at 256 slots. Error diffusion can still change an exact source color when neighboring pixels contribute error.

All 60 GIFs matched the initial full-precision implementation byte for byte after compacting cached palette indices. Allocating the range table explicitly on first use avoided a slowdown with Swift's lazy array property on detailed clips.

## Ordered RGB dithering within occupied palette cells — 2026-12-21

Compared against `bfb4f82` on a dark gradient, a color gradient, a test chart and a moving fractal. Each synthetic clip contributed 24 frames at 320 × 180. Ran three release exports per setting with 16, 32, 64, 128 and 256 palette slots, fixed and optimized RGB palettes, custom GIF and reduced-color APNG (480 exports). All 80 GIF/APNG pairs decoded to matching pixels. Times include palette preparation and writing. Each scene uses the median of three runs.

With a 256-entry limit and optimization enabled, RGB RMSE measured on 4 × 4 block averages fell 27.2% against full-color renders. Individual pixel RMSE rose 1.4% from added texture. Mean GIF size grew 37.4% and time grew 3.9%. Mean APNG size grew 31.5% and time grew 13.5%. The dark gradient previously showed solid bands with Ordered. Its GIF grew from 66,655 to 243,219 bytes as local error fell 81%. The test chart's local error rose 0.4%. Fixed palettes changed little across sizes. Check smooth gradients and fine detail separately at native scale.

## Optimized RGB palettes — 2026-12-21

Compared median cut alone with 1, 2, 3, 5 and 10 weighted K-means iterations in an isolated release build based on `c51de22`. Ran two passes in opposite iteration order at each palette size for custom GIF and indexed APNG with Ordered dithering (480 exports). The inputs were a moving box on a grid, two related test patterns and a textured pan, each rendered at 640 × 360 for 45 frames. All 120 GIF/APNG pairs decoded to matching RGB pixels.

Five iterations reduced mean absolute pixel error by 12.3% against the full-color references. Ten reduced it by 12.4%. File sizes fell by about 1.1% and 1.4% respectively. At 256 entries the refinement step averaged 7.2 ms for five iterations and 13.9 ms for ten. Individual clips varied, and local color error at 16 entries increased slightly on average. These measurements used fixed iteration counts before the early exit and sparse palette shortcut.

The final implementation preserved the prototype's decoded pixels in all 40 five-iteration comparisons. The two 256-entry grid exports changed palette order because every occupied bin fit. The other 38 files matched byte for byte. An instrumented check confirmed that a three-bin example stabilized on the second pass with two palette slots and skipped refinement with three.

## Palette-aware Ordered dithering — 2026-12-21

On a textured pan (640 × 360, 45 frames at 15 fps), compared the previous fixed-offset Ordered pattern with the cached color mixes. Median of three release exports per setting, including palette preparation and file writing. With optimized RGB palettes of 16, 32 and 256 entries, GIF time changed by −1% to +3% and file size increased 14–27%. Indexed APNG time changed by −7% to −3% and file size increased 16–23%. Grayscale at 16 entries stayed within 1% in time and size. Results depend on content.

On a synthetic RGB gradient, mean absolute channel error between source and output averages over 8 × 8 tiles fell from 9.21 to 4.10 at 16 entries and from 3.31 to 1.62 at 32 entries. This measures local color accuracy on a 0–255 scale. Inspect texture and motion separately.

## Direct APNG encoding

Compared the release exporter with commit `70f894a` on four 45-frame clips at 640 × 360, with full RGB, 256 and 64 colors at levels 1, 6 and 9. Also tested 1920 × 1080 motion at level 6 in RGB and 256 colors. ImageIO and FFmpeg decoded matching pixels for all 1,710 frames across 38 cases. Checked PNG chunk CRCs, sequence numbers, frame delays and loop counts. A separate 45-frame synthetic clip introduced the active RGB transparency key after 42 frames. The opaque retry preserved every pixel and delay. FFprobe decoded all 450 frames of a 30-second desktop animation at 15 fps.

## Export compression — 2026-12-20

In an instrumented release build, exported landscape.mp4 at 640 × 360 and 15 fps. Custom GIF went from 4,074,809 bytes with full frames to 1,974,858 bytes with Delta frames. Full-color APNG went from 5,689,580 bytes with System compression to 4,872,274 bytes at level 6. FFmpeg frame checksums with timestamps matched for all 90 frames of each pair. The WebP round-trip test covers lossless Method 6 with Minimize size and Effort 90 as well as the defaults. Savings vary by clip.

For APNG delta frames, tested four 45-frame clips at 640 × 360, 15 fps, level 6, in full color and with 256 and 64 colors. ImageIO and FFmpeg decoded the same pictures as the System exports. Frame timings and loop counts matched. Compared with level 6 full frames, a moving box on a grid saved 82–85%, landscape and motion saved 0.2–10%, and a textured pan saved nothing. These measurements used the earlier encoder that searched for an unused palette index before quantization was changed to reserve one.

With automatic delta encoding and reserved transparency, compared custom GIF and reduced-color APNG at 16, 64 and 256 entries on the same four clips. FFmpeg decoded all 1,080 frames across 24 exports identically to the reserved-palette references. APNG delays matched and the transparency chunk appeared only in the seven APNGs that used transparent differences.

## Bidirectional seeking and crop steppers — 2026-12-20

Ran check 20 on the 24-second HD clip. Simulated 20 seek-and-play cycles each with the full and trimmed timeline. All landed within one frame. ScreenCaptureKit found no black samples in the video region during jumps, dragging or arrow repeats. Both runs moved exactly 60 frames each way. The capture showed 39–40 picture changes going backward and 60 going forward. Fast sweeps showed fewer intermediate pictures with seeks combined in both directions. Check the final frame after release and reverse direction mid-drag to catch stale targets.

At 940 × 480, clicked both arrows for each crop field while playing. Each moved one pixel in Free mode. To check rounding, lock 16:9 on a 1920 × 1080 clip, set W to 53 and Y to 1050. W can step to 54 because both widths round to 30 pixels high. Another increment must stop at 54. Decrementing returns to 53.

## HD seeking — 2026-12-19

Used a six-second 1080p30 H.264 moving test pattern. Alternated 20 random seeks and Play clicks on the full clip, then 20 with a trim. ScreenCaptureKit sampled the center of the video in the test window. Before the fix, four queue replacements coincided with seven black samples. Preserving the visible player item until the first wrap eliminated those flashes in the repeated run. Each drag sweep used 210 motion events. For each range, 66 left key presses including repeats moved from frame 91 to 25, and 66 right presses returned to 91. No black samples appeared during dragging or stepping.

Repeated the window test with a 24-second 1080p60 H.264 pattern with keyframes up to four seconds apart. All 40 seek-and-play cycles landed within one frame and showed no black samples. During rapid scrubbing and repeated Left events, the display skipped some intermediate pictures. At roughly 30 repeats per second the capture showed 34 picture changes for 66 backward steps and 65–66 for 66 forward steps. The counter moved all 66 frames in each direction and the preview returned to the same picture. These checks used simulated AppKit mouse and autorepeat events, with the video region sampled from the window.

After unifying seek completion, one 1080p60 run missed eight of 20 full-clip targets with no black samples. The cause was unresolved. Two further runs logged mouse-down delivery and the time requested by the timeline. All 120 clicks across full and trimmed ranges landed within one frame, playback advanced each time, and the capture showed no black samples. If a click appears lost, compare the mouse location, timeline seek request and playhead at Play before attributing it to decoding.

## Playback and export performance — 2026-12-19

Used optimized Swift builds on the same Mac. Compared with `06d9401` using two exports per case at 640 × 360 and 15 fps. On the six-second landscape clip, custom GIF averaged 3.93 s before and 1.35 s after, WebP 3.17 s and 1.71 s, and APNG 2.69 s and 1.41 s. Final files matched byte for byte for these formats, Automatic GIF, reverse and palindrome custom GIF, and custom GIF and WebP from a synthetic 1080p H.264 clip. These timings are local measurements and can vary by source and hardware.

AVFoundation rejected batches containing several requests for one held picture. The exporter groups those requests by presentation interval. A test with a 10 fps file and a denser timestamp list reproduced a batch decode failure. Retrying individual times produced the expected pixels for all 16 output samples. Tests also check dense samples, rotated variable-rate footage across a palindrome turnaround, the source pixel budget, cancellation during palette and output passes, and GIF code-width changes and table resets.

During two four-second offscreen playback intervals, the timeline and readout each updated about 120 times. The export settings panel went from about 120 evaluations to zero. Process CPU averaged about 39% of one core before and 26% after. This test measures editor work. Use manual checks 13 and 17–19 to assess visible playback.

## Timeline and playback review — 2026-12-18

The export safety limit also truncated visible timeline ticks after 15,000 samples. The timeline now calculates only the visible subset using the requested sample count. Cancelling an import also used to reset zoom. Timeline navigation now follows the loaded asset. Regression tests cover both cases and changing the queued loop while paused beyond End.

## Release GUI pass — 2026-12-17

Started with 0.7.0 build 101 (`bd6dcb1`) and rebuilt the release app to retest the fixes in `39fa059`. Used a German decimal separator and the tracked MP4s.

- **Trim and focus (1–5, 16).** Frame 39 gave End 1.267, four samples and 0.27 s. Clicking away preserved the values. Both halves of the video released focus, and arrows advanced one frame. Go to End showed frame 47 at 1.533 s. The lead-in stopped at 1.523 s. Dragging Start past End gave a one-frame selection. At the clip boundary, steps 1 and 7 produced 180 and 26 samples.
- **Crop and rotation (6–7).** Drew outside a resized crop and moved it three times from (81, 80) to (87, 83). The crop stayed 522 × 283 and the cropped preview matched the selected region. The GUI driver could not hold Option through a drag. A separate test delivers Option-modified mouse events to the actual crop overlay and checks those pixel bounds. Portrait opened at 540 × 960.
- **Validation (8–9).** Start 5 and End 2 produced a single sample. Fixed the summary to say “1 frame” and verified it after rebuilding. Automatic GIF at 4096 × 2304 and 180 frames disabled Export with a 12.66 GB estimate against an 8 GB limit. The damaged MP4 produced the decode alert and preserved the previous selection.
- **Export and window lifecycle (10–12).** Observed moving counters in GIF, WebP and full-color APNG previews. Quit with preview open and relaunched into the editor alone. Closing the editor during export opened a preview on success (decoded 180 frames at 960 × 540). Making the parent read-only after encoding began reopened the editor with a permission alert and “Export failed.” Only an empty scratch directory remained. Cancel and Quit during “Finishing APNG…” both left the writable test folder free of partial files and scratch directories.
- **Playback (13).** Two initial recordings showed the displayed counter holding 45 and skipping 30 at every wrap. The player now covers the item transition with the opening picture. In two four-second recordings after the fix, the counter advanced through 30–45 in order, including 45 → 30 → 31, with no 46 or black frame. Pausing on counter 43 showed frame 44, and Set Start followed by Go to Start retained that picture. Rechecked changing End during playback, crop activation, and cropped and rotated playback.
- **Frame step and speed (14–15).** Matched decoded GIF counters to the source for all six combinations of loop type and count 0 or 1. End stayed at 0.4 s. The repeating orders were 1, 5, 9 and its reverse, and 1, 5, 9, 13, 9, 5 for Palindrome. Single plays included 13. At 200%, 800% and 12.5%, nine frames lasted 0.30, 0.18 and 4.80 s respectively. The 800% warning showed the 20 ms minimum and 333% effective speed.

## Whole-project review — 2026-12-17

Added coverage for truncated PNG output, mismatched APNG frame counts, GIF loop delays halfway between centiseconds, cancelling an active import, crop changes during playback, and a 1 × 4096 preview. Regenerating the three QA clips produced byte-identical files.

## Native UI smoke test — 2026-11-01

Tested the ARM64 release build on this Mac through Computer Use. Screen capture, accessibility inspection, mouse clicks, keyboard input, file selection, and saving all worked.

The synthetic fixtures in `test-media/` are tracked for manual testing and regenerated with the command under Manual checks. UI exports and other generated media in `test-media/` are ignored. The automated tests do not use these files; they synthesize their own clips.

| Check | Result |
| --- | --- |
| Open generated 960 × 540, 30 fps, six-second MP4 | Passed |
| Trim from 1 to 3 seconds | Passed |
| Resize preset and drag rectangular crop | Passed; crop reported approximately 470 × 282 source pixels |
| Linked output proportions | Passed; 320 × 192 after crop |
| Cropped source preview playback | Passed; playhead advances within selected range |
| Landscape export through Save dialog | Passed; FFprobe confirms 320 × 192, 30 frames, 2.00 seconds |
| Exported GIF preview | Passed; GIF is visible in animated image sheet |
| Portrait MP4 with 90-degree display matrix | Passed; source recognized as 540 × 960 |
| Type custom width with linked height | Passed; 240 × 427 |
| Invalid trim start after end | Passed; export disabled and validation message shown |
| Single-play portrait export | Passed; 240 × 427, 15 frames, 1.00 second; no looping extension in GIF bytes |
| Infinite-loop landscape export | Passed; looping extension present |
| Cancel active six-second export | Passed; editor reports cancellation and controls re-enable; no destination or temporary file remains |

Found and fixed a presentation issue: during encoding, the settings summary incorrectly displayed a validation warning because export availability also included the busy state. Settings validity is now separate from the enabled state of the Export button.

The four automated media integration tests also cover crop direction, timing, portrait dimensions, successful replacement, cancellation preserving an existing destination, and invalid settings.

## Playback and layout revision

Replaced the timer-driven still-frame preview with AVPlayer / AVPlayerLayer. Confirmed that the synthetic video's embedded frame counter and moving shapes advance while playing, and that playback loops within the selection. The timeline now has green start and red end handles as well as a distinct playhead; dragging the handles updates the numeric fields.

Verified the filename in the title bar, Open/Export in the bottom bar, and trim/crop controls below the video. Tested crop corner resizing, moving the rectangle, right-edge resizing, and the cropped playback view. Exported the edited selection through the revised UI: FFprobe confirms 320 × 187, 30 frames, and 2.00 seconds.

Relaunched the final packaged build and verified Space starts and pauses playback. Seeking to 5.79 seconds in a six-second full-video selection then playing correctly restarts at the beginning after EOF. Confirmed drawing the initial crop directly inside the full frame works.

Added three automated geometry checks for bounds-clamped crop movement, preserving opposite corners, and all eight handles resisting inversion or out-of-bounds resizing. All seven automated tests pass using `bash scripts/test.sh`.

## Sidebar, palindrome, and icon revision

Verified in the running release build that end-time controls sit below start-time controls and crop controls sit above output settings in the right sidebar.

Exported a one-second selection at 15 fps with Palindrome enabled and infinite looping: FFprobe confirms 320 × 180, 28 frames, 1.86 seconds. Decoded frame hashes confirm all 13 reverse frames match their forward counterparts. The two new automated tests verify actual reverse-frame pixels and timings, short selections, the output-frame limit, and the different loop seams for single-play versus infinite-loop GIFs. All nine tests pass.

The generated icon master has a real alpha channel. The build generates the standard macOS icon sizes and packages `AppIcon.icns` under the app's Resources directory with the matching Info.plist icon entry. The rebuilt app passes code-signature verification. Icon prompt and provenance are in `Resources/ICON.md`.

## Exact crop, frame readout, keyboard, and runtime icon revision

Removed Full Video and moved crop/output sizing beside the stacked start/end controls below the timeline. Verified the new two-row time/frame display shows frame 1 of 180 for the generated six-second 30 fps source. Right advances to frame 2; Left returns to frame 1. Native frame stepping uses AVPlayerItem; keyboard shortcuts forward arrow events to the active text editor when a field is being edited. Verified field arrows leave the video position unchanged.

Verified exact source-pixel crop X=100, Y=50, W=480, H=270 with Keep ratio enabled, and output size 320 × 180. Exported a one-second selection through the UI; FFprobe confirms 15 frames and 1.00 second. The save panel temporarily disabled Save for its remembered destination; re-selecting the existing output directory restored Save and the export completed.

Three new automated checks cover integer pixel inputs, coordinate clamping, linked numeric dimensions, and aspect-preserving resize/draw operations at frame edges. All twelve automated tests pass. Frame counters use nominal source FPS and are approximate for variable-frame-rate media.

Fixed explicit runtime icon loading on window creation and launch. Verified the generated icon in Finder and in the running app's About panel using the actual application icon image. Direct inspection of the Dock itself timed out, so the Dock tile was not visually checked. The icon is assigned through NSApplication.applicationIconImage and its Dock tile is refreshed. Code-signature verification passes.

An accessibility connection timeout after closing About was recovered by reopening the existing app from Finder. A diagnostic process sample showed the application idle in its normal event loop, and UI verification continued successfully after reconnecting.

## Compact bottom controls

Crop and output sizing now use two rows alongside Start/End. The trim controls determine the pane height; crop and output controls occupy an overlay within that height. Verified the rebuilt app with the landscape fixture: both rows fit, the video has more vertical space, and exact crop width 480 with ratio locking produces height 270. The output preset still sets 320 × 180.

## Persistent controls and focus revision

The bottom controls now span the window in a persistent two-row panel, including before a video is loaded (disabled until available). Replaced the previous overlay with matching 22-point rows for trim, crop, and output controls. Verified the final release layout: equal Set Start/End widths, labeled navigation buttons, matching Crop/lock widths, aligned X/W and Y/H fields, output presets aligned with the input group, and vertically aligned time/frame slash separators.

Verified focusing the start field, pressing Escape, then Right advances from frame 1 to frame 2. Focusing output width, clicking the GIF Settings heading, then Right advances to frame 3. A window-scoped event monitor releases the field editor on Escape or clicks outside text fields while preserving the original mouse event for its intended control. The rebuilt app passes signature verification.

Not covered by this smoke test: Finder drag-and-drop, exhaustive codecs/HDR/color profiles, very long or large exports, minimum-size window layout, other macOS versions, and distribution/notarization.

## GIF palette, WebP, and APNG revision

Loopsmith now defaults to optimized 256-color GIF with Ordered dithering and exposes format-specific controls in the right panel. The initial selection now covers the full video; crop/output controls remain inside the video pane.

Exported a one-second 320 × 180 selection at 15 fps through the native Save dialog in all three formats. GIF: 15 frames, 1.00 s, 215 KB (decimal). WebP quality 80: 15 frames, 1.00 s, infinite loop, 55 KB. APNG: 15 frames, 1.00 s, 295 KB. FFprobe independently decoded GIF/APNG, and upstream webpmux inspected the animated WebP. All three exported animations displayed in the app's WebKit preview. These synthetic-clip sizes are examples, not general compression guarantees.

Sixteen automated tests pass. Added coverage for GIF LZW code-width transitions and dictionary resets at every supported palette size, optimized-palette error versus a fixed palette, Ordered versus None mapping, actual decoded WebP/APNG dimensions, timing, loops, lossless pixels and palindrome reversal, and cancellation preserving existing destinations. Existing GIF media and crop tests also pass.

libwebp 1.6.0 was rebuilt from official source for ARM64 macOS 14; release linkage contains only system frameworks/libraries. The pinned source checksum and regeneration script are included. License, authors, and patent notices are bundled with the app. Other macOS versions and large real-world clips remain untested.

## Automatic GIF colors and timing controls

Added Automatic color mode using the previous ImageIO GIF path; Custom retains optimized 256-color/Ordered defaults. Added automatic FPS timing or independent manual sample count/frame delay, Normal/Reverse/Palindrome loop type, total play count (0 forever, 1 once), end pause, and speed. The right panel scrolls; the bottom controls remain confined to the video pane.

All 19 tests pass. New tests cover manual source sampling, speed and pause duration, reverse/palindrome order, limits, Automatic and Custom GIF frame delays and finite looping, single-play omission of the GIF loop extension, and finite-loop/delay metadata for WebP/APNG. GIF loop metadata is checked in both ImageIO properties and raw Netscape repeat bytes; ImageIO's writer accepts total plays while GIF's wire value counts additional repeats.

Verified in the running app that disabling Calculate count & delay enables manual fields, and Automatic hides custom color controls. Exported a 320 × 180 Automatic GIF using 4 samples across a six-second source, 80 ms delay, 200% speed, Reverse, 3 total plays, and 250 ms final pause. FFprobe confirms 4 frames and 0.410 s per play. The raw GIF repeat count is 2, corresponding to 3 total plays. The animation preview opens successfully.

## Timing alignment and Automatic checkbox

Renamed the row to Frame delay (ms) and removed the suffix beside its input, aligning the timing fields. Manual timing now displays the requested FPS derived from delay at 100% speed; verified 80 ms updates the disabled FPS field to 12.5. Frame count changes duration without changing FPS. Replaced Color mode with an Automatic checkbox; verified checking it hides the custom color controls. All 19 tests pass, including manual-rate assertions. Rebuilt and restarted the app for UI verification.

## Sierra and Floyd–Steinberg dithering

Removed history from Automatic's on-screen explanation and tooltip. Palette and dithering now have separate explanations beside their controls. Added Sierra (three-row kernel) and Floyd–Steinberg, both with alternating scan directions and per-frame error reset.

All 20 tests pass. The new tone test verifies that both algorithms preserve the average intensity of a gray image quantized to black/white, differ from None and each other, remain deterministic, preserve black/white endpoints, and handle 1-pixel-wide/high images. Actual GIF palindrome pixel/timing tests now run with Ordered, Sierra, and Floyd–Steinberg.

Verified both new menu choices in the running release build and exported one-second GIFs through the Save dialog. FFprobe confirms both Sierra and Floyd–Steinberg files decode as 320 × 180, 15 frames, 1.00 second. The Sierra animation preview was visually inspected; the palette and algorithm explanations are separate in the sidebar. The rebuilt app is running with Floyd–Steinberg selected for inspection.

## Wider numeric inputs and unit labels

Expanded all right-panel numeric fields from 48 to 76 points, including the calculated FPS field, to fit values shaped like 999,99. Moved loop-delay and speed units into Loop delay (ms) and Speed (%) and removed the suffix columns. Rebuilt and restarted; visually verified 333,33 is fully visible and the timing/loop fields align. Restored automatic timing after the check. This revision changes layout only.

## Reduced-color APNG

Added Reduce colors for APNG, disabled by default. Enabling it reuses the same color-count, Optimize palette, and dithering controls as custom GIF. The GIF Automatic switch remains independent. The exporter shares palette sampling, optimization, and dithering, then passes indexed CGImages with the same color table to ImageIO's APNG encoder. Full-color APNG continues through the existing lossless path.

All 22 tests pass. New APNG tests cover every dither at 16 and 256 colors with optimized and fixed palettes, including an Automatic GIF mode setting to verify format independence. Raw PNG chunks confirm indexed color type 3 and exactly one PLTE chunk. Decoded frames use only that palette, retain the intended crop and dimensions, preserve palindrome pixels, finite loops and end-pause timing, and cancellation preserves an existing destination and cleans up partial output. Existing full-color APNG lossless pixel tests continue to pass.

Verified APNG initially shows Reduce colors off and full-color text. Enabling it reveals the shared controls (256 colors, Optimize palette on, Ordered default). Exported through the native Save dialog and visually inspected the animated preview. Raw file inspection confirms 8-bit indexed color type 3, one PLTE with 256 entries, 15 fcTL frames and exactly 1.00 s total at 320 × 180. This synthetic example is 126,035 bytes versus 295,193 bytes for the earlier full-color export of the same range/settings; savings vary with content. Rebuilt and restarted Loopsmith 0.6.0 and left the APNG palette controls visible.

## Crop cursor crash regression

The crash report identified an AppKit exception in CropOverlay.resetCursorRects. Cursor registration now clips to the visible bounds and skips null, empty, and nonfinite rectangles, including the null inset produced by crops narrower than 14 display points. Dragging inside a full-frame crop now uses the normal bounded move operation instead of starting a new crop.

Rebuilt and restarted the release app. Verified dragging the full-frame 960 × 540 crop leaves its dimensions unchanged; entered one-pixel width and height without a crash, drew a small replacement crop, and moved it while preserving its dimensions. Reset to the full frame afterward. Code signature verification passes.

## Initial playback controls and larger labels

The playback buttons, timeline, and time/frame readout now remain visible before import, with interaction disabled until a source is available. Empty readouts show zero duration and frames. Small SwiftUI labels, explanations, status text, and time/frame text now use 12-point type; numeric row labels stay on one line. Rebuilt and restarted, and visually verified the empty window, disabled playback controls, aligned readouts, and sidebar label layout. The compact bottom editing rows retain their height. Build, diff whitespace check, and code signature verification pass.

## Crop actions and separate input/export status

Restored 12-point small text and hid the playback row until a video is loaded. Moved crop reset to the first row and added a second-row arrow that copies crop pixel dimensions to output dimensions, proportionally scaling only if necessary to stay within the existing 4096-pixel limit. Simplified the crop-lock tooltip to describe preserving the width/height proportion.

Input status and export status now have separate model properties; export progress, saved messages, cancellation, and errors appear on the right, while source dimensions/duration remain on the left. Loading a new input clears the previous export status.

Rebuilt and restarted. Verified no playback row in the initial window, playback row after import, 480 × 270 crop copied exactly to output by the arrow, and top-row reset restored 960 × 540. Exported a one-second 320 × 180 GIF and visually confirmed input details on the left and the saved filename/size beside export actions on the right. Diff whitespace and code signature checks pass.

## Crop reset confirmation and loop ordering

Crop reset now asks before restoring the full frame. Verified Cancel preserves a 480-pixel-wide crop and Reset Crop restores the 960 × 540 source. Loop type now precedes Loop count. Expanded Speed help to explain its multiplier on the timing above, unchanged source samples, unchanged loop delay, and normal-speed source preview. Rebuilt and restarted; build, diff whitespace, and code signature verification pass.

## Speed slider

Replaced the Speed numeric stepper with a slider, current percentage above the track, and explicit 25% / 400% endpoint labels. Values remain whole percentages and use the existing speed calculation. Verified the active slider updates both its percentage and duration summary, then restored 100%. Removed dense per-percent tick marks for a clean continuous track. Rebuilt and restarted the final app; diff whitespace and signature checks pass.

## Centered logarithmic speed ticks

Inspected GIF Brewery's running settings panel and native slider. Replaced the linear SwiftUI slider with a native NSSlider with five tick positions corresponding to 25%, 50%, 100%, 200%, and 400%. The logarithmic mapping places 100% at the center and each doubling one tick apart; intermediate percentages remain selectable. Added labels at each position and kept endpoint text inside the scroll viewport.

Verified the centered default visually and set the next tick to 200%, which changed the six-second duration summary to three seconds with the same 90 frames. Rebuilt and restarted the final label adjustment. Build, diff whitespace, and signature verification pass.

## Settings scrollbar clearance

Extended the settings scroll viewport into its existing 14-point right margin, and placed that same margin inside the scroll content. The controls retain their 208-point width, right-edge gap, and total sidebar width; the overlay scrollbar now occupies the margin instead of covering controls. Rebuilt and restarted. Used the macOS Top window arrangement to reduce height, loaded the test video, and scrolled the settings while inspecting the visible bar. Confirmed the scrollbar sits to the right of steppers, pickers, and slider. Returned settings to the top. Build, diff whitespace, and signature verification pass.

## Crop aspect-ratio presets

Replaced the crop lock toggle with a compact ratio menu showing Free, Original, Lock current ratio, 1:1, 16:9, 9:16, 4:3, 3:4, 3:2, 2:3, and iPad Air 4 landscape/portrait. Apple specifies 2360 × 1640 pixels (https://support.apple.com/en-lk/111905), giving exact ratios 59:41 and 41:59. Presets fit the largest matching rectangle within the existing crop, preserving its center, and lock subsequent resizing. Free only unlocks. Reset restores the full frame and identifies a retained lock as Original. New inputs update the menu consistently with the retained lock state.

All 23 tests pass, including new center, containment, largest-fit, source orientation, and exact iPad ratio checks. Rebuilt and restarted. In the UI, square produced a centered 540 × 540 crop from 960 × 540; iPad landscape then produced approximately 540 × 375, and Free preserved those coordinates/dimensions. Restored the locked iPad landscape preset and verified the compact bottom rows fit at the existing minimum width/height. Also made the reopen delegate leave an already-visible window alone, preventing activation from dismissing its open menu. Diff whitespace and code signature checks pass.

## Crop menu label alignment

Switched preset items to native checked menu entries, reserving the checkmark gutter for every item so selected text does not indent. Swapped Lock current ratio and Original. Added Square / Landscape / Portrait descriptions and moved the iPad ratios to the front of their menu labels. Compact button titles stay unchanged. Rebuilt and restarted, visually verified all menu text aligns with Free checked, and selected 59:41 iPad Air 4 Landscape to confirm it still applies a locked ratio. Build, diff whitespace, and signature verification pass.

## Grouped iPad crop presets

Moved device presets into an iPad submenu, retaining the usual ratios at the top level. The Air 4/5/11-inch and iPad 10/A16 family retains exact 59:41 and 41:59. Grouped the other displays by their closest choice among 4:3, 3:2, and 10:7: standard iPad 8/9 plus large Air/Pro use 4:3; all 11-inch Pros introduced from 2020 onward use 10:7; mini 6/A17 Pro use 3:2. Both orientations are available and compact titles show only the ratio.

Verified best-fit choices numerically by minimizing crop area loss. All 23 geometry/export tests pass, including fitting every new preset on landscape and portrait sources. Rebuilt and restarted, inspected the top-level menu and iPad submenu, and selected the 11-inch Pro landscape option: control shows locked 10:7 with a centered approximately 771 × 540 crop from 960 × 540. Diff whitespace and signature checks pass.

## Code review cleanup — 2026-11-02

Automated checks only; no new native UI walkthrough. Fixed Ordered dithering so the 8 × 8 Bayer pattern is canvas-aligned for widths that are not multiples of 8; trim duration now comes from the video track, so audio that outlasts the video no longer selects missing frames (verified by exporting a 1 s video with 2 s of audio); locked-ratio crops at the top/left edge stay valid; integer crops map to exact source pixels instead of rounding one pixel outward; quitting during an export cancels it and removes the temporary file; typed numeric settings are clamped to their ranges. Renamed leftover types and the C wrapper to Loopsmith names and removed the redundant loop/palindrome settings. Removed the unreferenced, unrotated `test-media/portrait-rotated.mp4`.

Later review rounds the same day: the export preview is served to WebKit from the app process through a custom URL scheme (memory-mapped, no base64 copy, no file names in HTML), verified with offscreen WKWebView snapshots including names containing `&copy`, `&not`, spaces, and `#`, and a re-export to the same path; APNG exports reject frames longer than 65.535 s, which ImageIO otherwise wraps silently (a 70 s delay read back as 4.464 s); crop fields, linked output proportions, and the crop-to-output button use the exported pixel rectangle; Lock current ratio snaps to the exported pixels instead of refitting; typed Start/End times are clamped; export limits are named once in `ExportSettings` and shared with the UI; with the output lock on, reaching the 4096-pixel limit scales both sides instead of stretching the frame, and linked sizes are recomputed from the side the user last set so a momentarily narrow crop never shrinks the output for later crops; focusing a crop, output, or Start/End field without typing no longer counts as an edit (Start/End previously rounded frame-exact times to the displayed milliseconds, which could shift the first exported frame or add a flash frame at the end) (SwiftUI calls the setter with the unchanged value on focus changes). The shared test fixture now creates standalone pixel buffers and fails a single test instead of crashing the run (one pool failure had been seen in 23 runs; 26 subsequent runs, 20 under CPU load, passed).

Final round: Ordered dithering offsets are now zero-mean and symmetric; the test-only WebP decoders live in a separate `CWebPTestSupport` target that the app never links; the inert manual-mode FPS stepper is hidden (it only reserves width). Exports now encode inside a hidden `.loopsmith-<UUID>` folder beside the destination: a cancelled or quit ImageIO export (APNG, Automatic GIF) previously left ImageIO's own `..loopsmith-….png-XXXX` scratch file behind, which the earlier tests missed because they only matched one prefix. The cancellation tests now reject any leftover containing "loopsmith" and cancel mid-ImageIO-write as well; they fail on the previous exporter.

28 tests passed at that point. Native UI check of the rebuilt release app, driven with System Events and verified by screenshots: opened `test-media/landscape.mp4`; exported a 640 × 360 GIF through the save panel and confirmed the preview sheet shows the animation centered on the dark background with Preview GIF / Show in Finder in the bottom bar; exported a full-color 960 × 540 APNG (11 MB) and confirmed its animated preview; started a 300-frame APNG export, pressed ⌘Q at 30% progress, and confirmed the app exited promptly and left neither a partial output nor any temporary file in the destination folder.

Interaction checks in the same app, read back through accessibility: with Start 1 s, stepping 38 frames and pressing Set End first showed 5 frames · 0.29 s instead of 4 frames · 0.27 s. AVPlayer reports nanosecond-rounded times (1.266666667 s for frame 39), just past the 38/30 s boundary, and the frame-count tolerance was a billionth of a frame; it is now a millionth, covered by a unit test. After the fix, Set End shows 4 frames · 0.27 s and stays exactly so after End gains and loses focus without typing. Output anchoring with the lock on: 640 × 360 → crop W 50 gives 379 × 4096 → focusing the output fields without typing keeps 379 × 4096 → crop W 500 gives 640 × 691 (the earlier bug produced 379 × 409).

Frame-boundary accuracy: `CMTime(seconds:preferredTimescale:)` truncates, so sample times a hair below a frame boundary exported the previous source frame — sample 65 of a default 15 fps export of `landscape.mp4` (65/15 s → 259999/60000), and every sample after a Start copied from a player time that AVPlayer rounded down (frame 11 reports 0.333333333 s). Two intermediate fixes (a fixed 1/120000 s grid, then rounding to the track's own clock) still missed frames: millisecond-clock clips with a rounded-down Start repeated and dropped every third frame, and edit-list offsets put frame times between ticks. Exact rounding cannot be guaranteed for every container, so frame requests and player seeks now aim `VideoInfo.timeTolerance` (2 ms, more than any container or player rounding) after the intended time and stay inside the clip and, for exports, before the selection End (dense manual samples 1.67 ms apart otherwise took the frame after End); the editor keeps the requested time as the playhead while its seek is pending, so Go to Start / Set Start cannot drift. The same 2 ms tolerance decides frame counts and frame numbers (a 5%-of-a-frame rule briefly dropped real frames at 1 fps). The source rate uses the track's exact frame duration only when it matches the Float nominal rate to 1e-5 (a 0.1% rule briefly took the shorter of alternating 90 kHz frame durations). Lossless export tests decode every frame of synthetic millisecond-clock clips (Start 0 and a rounded-down 0.033 s) and a 23.976 fps 90 kHz clip, and fail with the truncating call, the 1/120000 grid, exact track-clock rounding, or the 0.1% rule. ffmpeg 23.976 and 29.97 fps clips report 72 and 90 frames, matching ffprobe. Re-checked in the rebuilt app: stepping lands on frame 39 of 180, Set End shows 4 frames · 0.27 s, five Go to Start + Set Start cycles leave Start at exactly 1 s on frame 31, and playback loops inside the selection.

Video that starts after 0 s: an ordinary `ffmpeg -c copy` remux of an H.264/AAC transport stream gives the video track an empty edit (first frame at 0.0232 s); the default export failed with "Cannot Open" because the first request preceded any frame, and the frame total read 181. `VideoInfo.firstFrameTime` (the first non-empty segment) now bounds frame requests and frame counting; verified in the app with that clip (180 frames, default export succeeds) and by a fixture test with an empty edit, which fails without the bound.

Export preview window: the preview was a sheet, and AppKit refuses to quit while a sheet is attached — ⌘Q, Dock Quit and logout did nothing until Done was pressed (the terminate delegate was never called). It is now an ordinary Export Preview window that is never restored empty. Verified in the app: only the editor opens at launch (including with saved window state), an export opens the preview, Done closes it, Preview reopens it, ⌘Q and an Apple-event quit both exit with the preview open, and relaunching after that shows only the editor. Follow-ups found by review and checked in the app: the default selection now starts at the first frame (the remuxed clip showed 91 frames · 6.02 s with a held first sample; now Start 0.023 s and 90 frames · 6.00 s), and a Dock reopen brings back a closed editor even while the preview window is open. Loading such a clip now also seeks the player to the first frame (it stayed at 0 inside the lead-in: blank picture, the first Play ran the lead-in, and → jumped back to 0.25 s); with a 1.47 s lead-in, load shows 1.47 s / frame 1, → gives 1.50 s / frame 2, and playback runs from the first frame. A finished export opens its preview even if the editor window was closed during the export (it was opened from the editor's view, which no longer existed); verified by closing the editor during a 300-frame APNG export. A failed export likewise brings the editor back to show its error: closing the editor during an export into a folder made read-only mid-export reopened the editor with the "couldn’t be moved … permission" alert and "Export failed." status. Automatic GIF loop counts: ImageIO writes no NETSCAPE loop extension for 32,768 or more total plays (checked: 32,767 → 32,766 repeats; 32,768 and 40,000 → none), so such GIFs silently played once; Automatic GIF is now limited to 32,767 plays (typed 40000 clamps to 32767 in the app; validation rejects more), while Custom GIF and APNG keep the full range. The README now states that the selection End is exclusive. With a lead-in, the selectable range now starts at the first frame everywhere: typed Start 0 clamps to 1.467 s, ← anywhere in the first frame stays there (also from 1.48 s, inside frame 1; ← still steps normally later in the clip), Set Start copies the exact first-frame time (1.467 / 0.023 s on the two lead-in clips, unchanged after repeated Go to Start + Set Start), and validation rejects an earlier Start. APNG and Automatic GIF report 80% once all frames are added and show "Finishing APNG…" while ImageIO encodes (observed: Encoding → Finishing → Saved for a 300-frame 960 × 540 APNG); the README documents that these formats keep every frame in memory and that Cancel/Quit wait for ImageIO. Set Start / Set End now snap to the start of the frame on screen (clip end at the end), so End reliably excludes the frame shown: scrubbed to 1.53 s (frame 46), Set End stored 1.5 and Go to End shows the excluded frame 46; at 6.00 s Set End stores 6 and includes the last frame. (Timeline clicks were driven with real CGEvents; System Events clicks do not reach that custom view.) Timing rules, simplified after review: every format has a 20 ms minimum frame delay (browsers stretch WebP/APNG frames of 10 ms or less to 100 ms, so 50 fps at 400 % previously played about 10× too slow); with calculated timing, only a final *partial* interval that would play under 20 ms after Speed joins the previous frame (10.01 s of 29.97 fps at 15 fps gives 150 frames ending on 77 ms; 1 s at 50 fps keeps 50 frames at any Speed; 2 s at 15 fps and 400 % keeps 30). Set Start / Set End no longer assume a frame-rate grid at all: they look up the start of the frame actually shown (AVAssetImageGenerator's actual time), which is correct for constant-rate, millisecond/90 kHz clocks, variable-rate footage and dropped frames alike (a grid check that only bounded the shortest frame classified dropped-frame clips as constant-rate and snapped 515 of 600 positions wrongly). Checked in the app: a scrubbed 1.53 s gives End 1.5 on landscape.mp4, the clip end gives 6, and after 40 frame steps on a clip with every 30th frame doubled, Set Start gives the real frame start 1.367 s (the nominal grid would give 1.373). Tests cover constant, 30→60 fps and dropped-frame fixtures. Each edge has its own lookup, owned by the editor: a newer press, typed time or marker drag for that edge replaces it, loading a video cancels both, and Export waits for both (Set Start, ten quick frame steps, then Set End right away keeps both: Start 0.667 s, End 1.0 s). Lossless WebP now uses a fixed libwebp effort instead of the hidden Quality slider (which libwebp reads as effort for lossless; Quality 0 made lossless files about twice as large), and the invalid-settings hint names the trim range (checked in the app with Start 3 s, End 1 s). Clicking outside a text field now always releases it: the focus-dismissal hit test used content-view coordinates on a flipped view and so tested the vertically mirrored point (clicking the upper video while the Start field was focused kept it focused and → did not step). Verified with real clicks: after focusing Start, clicks on the video at screen y 209 and 400 both release it and → steps; typing into fields still works. The source size now comes from one decoded frame rather than the pixel-aspect-scaled naturalSize, which is a pixel wider than the decoded frames on anamorphic sources (a 40:33 fixture reported 97 × 48 for 96 × 48 frames), so full-frame crops and "use crop size for output" match the exported pixels; landscape.mp4 and the rotated portrait.mp4 still show 960 × 540 and 540 × 960. The Previous-frame guard no longer uses the nominal frame number; instead the paused player never rests in a lead-in (← at the first frame of the 1.47 s lead-in clip returns to 1.47 s / frame 1). Set Start at the clip end stores the last frame's start (5.967 s on landscape.mp4, a valid one-frame selection) instead of an empty selection. Frame decoding for size measurement, Set Start/End lookups, the exporter and the tests now shares one generator configuration (VideoInfo.frameGenerator). All 35 tests pass.

## Second review — 2026-11-02

Fixed the findings of an outside review. Each fix has a test and all 40 tests pass. In the rebuilt app, checks 6, 8 and 9 were run in full, plus the pause and Set Start part of check 2 and the opening part of check 3.

- **End after rounding:** frame requests now stay strictly before the selection End *after* rounding to the track clock. Three samples from 0.099 to 0.100 s on a 1,000-tick clip requested ticks 99, 99 and 100, so the last one was the excluded frame.
- **Frame shown:** Set Start and Set End look up the frame the player actually shows. That is the pending seek's aim while a seek runs, and otherwise the player's own time with only nanosecond slack. Before, they added the 2 ms forward aim to the playhead, so a pause within 2 ms before a boundary picked the next frame (0.099 s gave 0.1). Positions just before the clip end no longer count as the end.
- **Unreadable files:** a file whose metadata reads but whose frames don't decode is rejected at import, and a later playback failure is reported. Before, it loaded as an 80 × 48 video and failed only at export.
- **Crop moves and preview:** a crop now moves by whole source pixels, so a fractional crop keeps its exported size (it changed from 21 to 20 px wide when moved 0.2 px). The cropped preview shows exactly the exported pixel rectangle.
- **Validation and errors:** validation names the problem, and the sidebar shows it, for example the WebP duration limit, which the old checklist omitted. APNG and Automatic GIF exports are refused when ImageIO would hold more than half of the Mac's memory (4,096² × 15,000 APNG frames passed before, about 937.5 GiB). Encoder and file-system errors keep their reason, and folder-creation errors are no longer replaced by a generic message.
- **Editor model:** the editor keeps its own rules (linked size follows the crop, re-locking re-links, editing the crop pauses playback) instead of relying on view observers. The tests drive it through the app target.
- **Test fixtures:** the fixture writer fails fast, with a deadline and status checks, instead of possibly waiting forever.
- **Build and CI:** `build-app.sh` builds into a staging bundle and replaces the app only after the signature verifies; a forced failure left the previous app intact. A CI workflow covers macOS 14 and the latest macOS.
- **Docs:** the README documents the opaque 8-bit sRGB conversion behind "lossless" export, and this checklist replaces reading the history for current checks.

## Third review — 2026-11-02

- **Frames between track ticks:** frame requests and Set Start/End lookups now use a nanosecond clock instead of the track's own ticks. The movie timeline can offset frames by a fraction of a tick: with a 600 Hz movie clock, a 1,000 Hz track and a 1/600 s lead-in, every lookup found the previous frame, and a sample at 0.10175 s with End 0.1018 s was clamped to 0.101 s. A fixture built with `AVMutableMovie` covers lookups and export sampling, and fails on the previous code.
- **Negative Start:** a Start below 0 is rejected again; the rounding tolerance applies only below a first frame after 0. This was a regression from the second review.
- **App handoff:** `build-app.sh` builds in a unique staging folder and swaps the app in with two renames, putting the previous app back if the move fails or the build is interrupted. Both cases were forced, and the previous app was intact each time.
- **QA wording:** the automated tests cancel while frames are being added, not during ImageIO's finalization, and the coverage above now says so.
- **CI:** the first CI run failed on both runners because older compilers could not type-check one test expression in time. It and the slowest similar expressions now have explicit types, and the next run passed on both runners: 41 tests and the release build on macOS 14.8.9 (Swift 6.0.3) and 26.6.2 (Swift 6.3.3).

## Fourth review — 2026-11-02

- **Explicit Start just before a frame:** every frame request used to aim 2 ms past the requested time, so an export from 0.099 s on a 10 fps clip exported frames 1, 2, 3 instead of 0, 1, 2 (the preview's seek aimed the same way and hid it). Seeks, Set Start/End lookups and the Start itself are now requested as given. Export samples aim only as far as needed to sit 2 ms into a frame of the grid that starts at Start's frame (`VideoInfo.samplingAim`): the full 2 ms from a frame-exact Start, for millisecond clocks whose frames sit up to 0.5 ms after the nominal grid, and nothing from 0.099 s. A new test decodes the 0.099–0.399 s export. It fails with a fixed 2 ms aim, and the millisecond and 90 kHz tests fail with no aim. In the app, typing Start 0.066 s on `landscape.mp4` and pressing Go to Start shows the picture's frame 1 (0.033 s), the frame containing that time. The nominal frame readout next to the timeline still allows 2 ms and reads one frame high there, as it already did after pausing within 2 ms of a boundary.
- **Concurrent builds:** `build-app.sh` takes turns at the handoff under an atomic `mkdir` lock and refuses to move into an existing app. With a 2 s pause injected between the two moves, two concurrent builds without the lock produced `Loopsmith.app/Loopsmith.app`. With the lock, both finished one after the other, leaving one verified bundle and no lock or staging folder.

## Fifth review — 2026-11-03

- **Samples never take a later frame:** the sampling aim from the fourth review is gone. Each sample is the frame whose presentation interval contains its time, with only nanosecond and floating-point slack, and sample 0 reuses the decoded frame containing Start. The aim had taken frames that start after the sample: 24 fps exported at 50 fps took the frame at 0.0417 s for the sample at 0.040 s, and a variable-rate clip with a 1 ms first frame started on its second frame. Both cases fail with the aim and pass now. One consequence follows from the file's own timestamps: where frame times are rounded to whole milliseconds (frames 2, 5, 8, … of 30 fps start 0.33 ms late), a same-rate export repeats the previous frame there and skips that one. The test now expects that (`[0, 1, 1, 3, 4, 4, …]`) instead of the earlier frame-per-frame output.
- **Frame counter:** while paused, the counter now names the frame on screen. It looks that frame up in the file and rounds its start time to a frame number. During playback it estimates from the playhead, without the 2 ms allowance. An editor test seeks 1 ms before, a nanosecond before, exactly at, and 1 ms after two frame boundaries, on a plain clip and behind a 1/600 s lead-in. It fails with the old counter. In the app, typed Start 0.066 s and 0.067 s on `landscape.mp4` show picture frames 1 and 2 with counters 2 and 3 (1-based), and → steps keep them in agreement.

## Frame-time rounding allowance — 2026-11-03

The fifth review's sampling repeated and skipped frames on files whose clock rounds frame times. On the user's request, samples again take every frame once at the source rate on those files, without the blanket aim.

- **What is allowed for:** `VideoInfo.frameTimeRounding` is one tick of the track clock when a frame is not a whole number of ticks (30 fps on 1,000 Hz, 23.976 fps on 90 kHz). It is 0 when frames fit the clock exactly (30 fps on 600, 15,360 or 90,000 Hz; 24 fps on 24,000 Hz).
- **How samples use it:** samples after the first aim just under that much late, measured from Start's own frame. A Start that is already a tick or more into its frame gets no aim, so a typed Start just before a boundary still samples exactly.
- **Results:** the reviewer's cases still pass (24 → 50 fps on exact and millisecond clocks, the 1 ms first frame), and so do the explicit-Start and edit-offset tests. The same-rate test expects one output per source frame again: without the allowance, the millisecond and 90 kHz cases both repeat frames.

## Frame-based positions and selection — 2026-11-03

On the user's request, every position and selection edge is now a frame boundary, and the frame readout comes first.

- **Frame list:** at import, `VideoInfo.frameTimes` reads every frame's presentation start from the file's sample tables (an `AVSampleCursor`, about 1 ms for `landscape.mp4`), mapped through the edit list. Reading the compressed samples is the fallback for formats without sample tables. On `landscape.mp4`, `portrait.mp4` and `lead-in.mp4` the first 60 entries matched the decoder's actual frame times. Unmapped stream times would have been wrong: x264's B-frame delay puts the first one at 0.067 s.
- **Snapping:** seeks, timeline clicks and drags, Go to Start/End, and pausing land on the nearest frame start or the clip end. A typed or dragged Start lands on the nearest frame start, End on the nearest boundary after the first frame or the clip end. Set Start/End and the frame counter are exact, synchronous lookups in the list, so the asynchronous lookups and Export's wait for them are gone. Stepping still uses the player's own one-frame step.
- **Readout:** the frame number and frame count are the first row, with the time below in the secondary style.
- **Tests:** editor tests cover nearest-frame landing just before, at and after boundaries (plain and behind a lead-in), the clip end, Start/End snapping, Set Start/End and pausing after playback.
- **In the app** (manual check 4, `landscape.mp4`): the readout shows "1 / 180 frames" above "0.00 / 6.00 s"; typed Start 0.04 → 0.033 and End 0.99 → 1; a timeline click at 2.345 s → frame 71 at 2.333 s; pausing during playback → frame 17 at 0.533 s, and Set Start there → 0.533; → and ← moved one frame each; dragging the S marker to about 0.71 s → Start 0.7. The frame number matched the picture's own counter every time.

## Inclusive End and exact selection loop — 2026-11-03

On the user's request, End now names the last exported frame, and playback loops exactly the selected frames.

- **End is inclusive:** the End field, the E marker and Go to End show the selection's last frame (`Editor.lastFrame`). A typed or dragged End lands on the nearest frame start and becomes that frame's end internally, so `ExportSettings.end` stays exclusive and the exporter is unchanged. Set End includes the frame on screen, which removes the clip-end special case: positions are always frame starts. The timeline highlights the selection to the end of its last frame. On a one-frame selection the S and E markers coincide, and the side of the pointer picks which one to drag.
- **Exact loop:** the old loop restarted from observers once the player reached End and seeked back asynchronously, so the excluded frame at End flashed briefly. Playback now uses `AVPlayerLooper` over Start up to End on an `AVQueuePlayer`. On pause, looping is disabled but the looper is kept until the next play or load: releasing it removes its items, including the one on screen, which left the paused player empty in a first attempt.
- **Stepping:** `AVPlayerItem.step` on a paused looper copy landed mid-frame (0.1 s → 0.35 s), so the step controls now seek to the previous or next entry of the frame list.
- **Tests and app check:** a new editor test attaches a video output to every queued copy during a 0.3–0.6 s loop and records the presentation time of each frame delivered for display, until every selected frame was seen and the loop wrapped twice. Those are exactly frames 3, 4 and 5, never the frame at 0.6 s, and the loop wraps. The player's clock itself runs up to about 1 ms past End at each wrap, which is why the test checks the frames rather than the clock. The paused item still seeks and steps past the selection. In the app, the End field reads 5,967 for the full clip and Go to End shows frame 180 of 180. A screen recording of a 1.0–1.5 s loop (manual check 13) showed counters 30–45 six times in order, never 46, and no black frame at the start of playback.

## Equal frame delays — 2026-11-03

With End including its whole last frame, a selection that is not a whole number of output frames ended on a short frame (17 frames of 30 fps at 15 fps: eight 67 ms frames and a 33 ms one), which shows as a hitch at the loop point. On the user's request, calculated timing now gives every output frame the same interval, the last included, rounding the frame count up to the next whole frame. This replaces the final-frame rule, which merged a final interval under 20 ms into the previous frame and so could drop the last selected frame. Timing tests cover the 17-frame case (nine frames, 0.60 s), a partial interval (1.0–1.3 s: five frames of 67 ms), 300 frames of 29.97 fps (151 frames of 67 ms), GIF's alternating 70/60 ms steps for 15 fps, and Speed scaling every interval alike.

## Output controls: raster, frame step, speed range — 2026-11-03

On the user's request, the timing controls are minimal and frame-based, and motion stays uniform.

- **Raster:** positions, the selection and frame numbers use a regular raster (`VideoInfo.frameInterval`). For constant-rate footage it is the frame duration, so the real frames. For variable-rate footage it is the most common frame duration, with durations grouped within the clock's rounding. The user rejected the shortest duration, since one stray frame would make the raster very fine. Seeks aim `positionAim` past a raster point, so a frame the clock stores a little late still shows there. A Start's phase for sampling is measured from both the raster and the real frame, which keeps a Start taken from a clock-rounded frame time sampling every frame once.
- **Frame step:** "every N frames" replaces Calculate count & delay, FPS, Frame count and Frame delay. The output rate is the raster rate / N, sampled by time, so long frames of variable-rate footage keep their duration. Rates that are not a whole step of the source, and rates above it, are no longer offered. The timeline draws ticks at the exported frames, and the summary says whether the export ends on End or how many frames before it. Manual count and delay are gone from `ExportSettings`. With them went the WebP duration limit, which can no longer be reached: the slowest export, 15,000 frames of 16 s plus one loop delay, is under 3 days.
- **Speed and minimum delays:** Speed spans 12.5–800%. Browsers stretch frames of 10 ms or less, so WebP and APNG now go down to 11 ms; GIF keeps 20 ms, its shortest representable delay above that. When Speed asks for shorter frames, they are held at the minimum, and an orange note gives the speed actually played.
- **Checks:** timing tests cover the raster (screen-recording-like timing with a held frame and an outlier, 23.976 fps on 90 kHz, ties), the per-format minimum and the effective speed. An editor test covers the frame step and the End note, and the export tests now use rate-based sampling. In the app, checks 14 and 15 passed as listed above.

Follow-up the same day: Speed moved directly under Frame step, and the rate note now shows the rate and delay as played, after Speed and after holding at the format's minimum (`ExportSettings.playedFrameDelay`). Checked in the app: 204% gave "30,6 fps · 33 ms per frame", and 800% gave "50 fps · 20 ms per frame" with the orange note. On the user's second thought, the timeline highlight still runs to the end of the last selected frame.

Second follow-up: for 180 frames at step 10, the note said "Ends on frame 171, 9 before End", which suggested an export missing its end. It loops perfectly, though: the samples 1, 11, … 171 continue with 1 at a full step of 10. Forcing frame 180 in would leave a 1-frame step across the seam. The note now depends on the export: whether a looping Normal or Reverse export loops evenly (the selection is a whole number of steps); whether a single play ends on End (Normal) or starts on it (Reverse); and whether a palindrome, which always loops evenly, turns around on End. An editor test covers each case. It was not checked in the app, since UI scripting access was unavailable at the time.
