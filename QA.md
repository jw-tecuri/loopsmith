# Native UI smoke test — 2026-11-01

Tested the ARM64 release build on this Mac through Computer Use. Screen capture, accessibility inspection, mouse clicks, keyboard input, file selection, and saving all worked.

Generate the synthetic fixtures with `bash scripts/generate-test-clips.sh` (requires a current FFmpeg with libx264). Generated media and UI exports are kept in ignored `test-media/`.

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
