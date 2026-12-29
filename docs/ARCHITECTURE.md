# Architecture

Loopsmith is a Swift Package with a macOS application target, a media library and a small C interface to libwebp. The exporter can run without opening an editor window.

## From a video to a selection

1. [Video.swift](../Sources/LoopsmithCore/Video.swift) reads the video track, timing and displayed dimensions. A regular timeline maps user positions onto the actual source pictures, including held frames.
2. [App.swift](../Sources/Loopsmith/App.swift) owns the editor state, player and export task. [ContentView.swift](../Sources/Loopsmith/ContentView.swift) binds the controls to that state. [Timeline.swift](../Sources/Loopsmith/Timeline.swift) handles zoom, navigation and marker interaction.
3. [PlayerSurface.swift](../Sources/Loopsmith/PlayerSurface.swift) displays playback and the crop overlay. [CropGeometry.swift](../Sources/LoopsmithCore/CropGeometry.swift) maps normalized coordinates to source pixels.
4. [ExportSettings.swift](../Sources/LoopsmithCore/ExportSettings.swift) resolves the selection, sampling interval, loop order, palette and delays. Keep preview summaries and export validation tied to this model.

## Live filters

[FilterCatalog.swift](../Sources/LoopsmithCore/FilterCatalog.swift) defines both filter menus, title tooltips, controls, defaults and edge handling. The renderer converts angles from degrees to radians, distortion radii from percentages to pixels and the tone curve and white balance controls to Core Image vectors.

[VideoFilter.swift](../Sources/LoopsmithCore/VideoFilter.swift) defines the stack and shared Core Image renderer. For unbounded playback images, the renderer uses the video’s source dimensions before calculating the crop. Active filters use the rounded source crop, Lanczos resizing, then the enabled effects in order. [FilterPreview.swift](../Sources/Loopsmith/FilterPreview.swift) supplies the video composition to filtered player items. During playback, slider and checkbox edits update a thread-safe snapshot. If every effect is unchecked, the same composition still crops and scales the video. This keeps the visible player item attached. Exports skip the filter pipeline when all effects are unchecked. Adding the first filter, removing the last filter or changing render dimensions during filtered playback sets the start time on a replacement item before putting it in the queue. Seeking the player after the replacement can freeze its clock at the resume position. A paused player redraws on the same item with a fresh composition after the latest seek finishes. When removing the last filter while paused, the visible item passes through the source image until native playback takes over on the next loop. The loop opening still uses the same renderer. Crop editing places the filtered output back inside the original frame for the handles.

Plain playback uses AVPlayerLooper. For filtered playback and the transition back to native playback, the editor keeps the visible item and one successor in AVQueuePlayer. Each successor seeks to Start before insertion. Paused filter changes discard the cached opening frame and defer recreating it until Play. The editor replenishes the queue when the current item changes and removes pending successors when the selection changes. This bounds the number of compositions prepared for short loops, where preloading many replicas could leave the picture frozen despite an advancing clock.

For SDR inputs, the live composition and paused bypass use Rec. 709 primaries and matrix with the sRGB transfer function. Explicit output tags keep the player layer close to the sRGB export on wide-gamut screens. The video track’s HDR characteristic is read once during import. HDR compositions retain AVFoundation’s color settings to avoid a change in tone mapping when paused playback starts. On macOS 15 and later the opening frame generator requests the original dynamic range for HDR tracks. Rec. 2100 PQ and HLG stills use a 10-bit video buffer with the source transfer function and Rec. 2020 primaries and matrix. A sample buffer display layer presents the still using video tone mapping. Other color spaces, unavailable video buffers and macOS 14 use the image overlay. Export remains 8-bit sRGB. See [display measurements](TEST_HISTORY.md#playback-color).

## From a selection to a file

[AnimationExporter.swift](../Sources/LoopsmithCore/AnimationExporter.swift) requests decoded pictures in bounded batches. Its serial consumer uses one [FrameRenderer](../Sources/LoopsmithCore/FrameRenderer.swift) per export. For opaque resized frames without active filters, vImage converts the rounded source crop to 8-bit sRGB in a reusable buffer, then scales directly into the encoder’s RGBA array. Grayscale conversion follows scaling. Core Graphics handles native-size crops, input with alpha, failed vImage conversions and source crops over the separate 64 MiB conversion limit. See [scaling measurements](IMAGE_SCALING.md).

For optimized palettes, the exporter samples up to 60 evenly spaced source positions. For selections with at least two source frames, it caches all rendered frames if their RGBA data fits within 128 MiB. Reverse and palindrome exports reuse the same cache by source index. Active filters always sample the processed pictures so that the palette represents the effects. With filters off, the exporter samples rendered pixels only for 2–60 source frames totaling at most 64 MiB. Otherwise it samples the source crop directly, even when it caches the rendered frames for encoding. Both sampling paths use Core Graphics for any remaining reduction to a 160-pixel maximum side.

For Automatic GIF and for GIF or indexed APNG with a fixed palette, only palindromes with a return leg use the same 128 MiB cache. They render the source frames once in forward order and encode both directions from those pixels. Indexed exports map pixels to palette indices on each visit. WebP and non-indexed APNG continue to stream frames in output order.

During palette sampling and output encoding, a child task can decode one batch ahead. The first picture and both batches share a 96 MiB source pixel target. If two batches cannot fit, decoding runs serially. The first picture and one more are always allowed, even if they exceed the target. If a batch is incomplete, the exporter retries from its first sample with individual requests. Cancellation or an encoding error stops the child before cleanup.

- **Custom GIF and indexed APNG** share [palette construction and dithering](../Sources/LoopsmithCore/Palette.swift). The Bayer slider controls the strength of a fixed 8×8 pattern applied before nearest-color lookup.
- **GIF** uses [GIFWriter](../Sources/LoopsmithCore/GIFWriter.swift) for custom encoding. Automatic GIF uses ImageIO and [validates the resulting stream](../Sources/LoopsmithCore/GIFValidation.swift).
- **APNG** uses [APNGWriter](../Sources/LoopsmithCore/APNGWriter.swift) and [PNGDelta](../Sources/LoopsmithCore/PNGDelta.swift) for row filtering, changed rectangles and transparent differences.
- **WebP** uses the [C wrapper](../Sources/CWebP/LoopsmithWebP.c) and [vendored libraries](../Vendor/libwebp/README.md). Lossy exports enable libwebp’s internal threading.

For indexed animations with at most 4 MiB of indices per frame, one child task writes the current frame while the serial consumer maps the next one. The mapper owns the palette lookup cache. A dedicated actor owns the file and delta state and receives the mapped indices in order. The exporter joins the task before submitting another write, finalizing the file or cleaning up after cancellation.

[FrameCandidate](../Sources/LoopsmithCore/FrameCandidate.swift) compares the full frame, changed rectangle and transparent differences in that order. Custom GIF and all APNG modes can compress eligible candidates concurrently. Each extra worker is charged five times the uncompressed frame size (including PNG row filter bytes) plus 512 KiB for workspace against a shared 16 MiB estimate per export. Above that limit candidates run serially. Workers finish before the writer checks cancellation and selects the smallest payload. Ties favor the earlier candidate. The first transparent APNG frame must also pay for the transparency chunk.

Optimized color palettes use [Oklab](../Sources/LoopsmithCore/Oklab.swift). Weighted median cut partitions each box around a pivot, falling back to sorting the remaining range for small boxes or after a bounded amount of work. Sorting each final box along its parent’s split axis preserves the original order of floating-point sums. K-means uses floating-point coordinates and starts each search at the sample’s previous center. When there are more than eight distinct samples per center, the triangle inequality lets the search skip distant centers. Smaller histograms use a full scan to avoid sorting neighbors.

For optimized color palettes, the mapper splits each frame into up to four horizontal bands. Workers share a read-only search tree and each writes its own output rows and 512 KiB slice of the export’s 2 MiB cache. Bayer offsets use absolute canvas coordinates. All workers finish before the encoder consumes the frame. Cache hits require the full RGB key. On a miss, the mapper searches a fixed-point Oklab tree. Both searches resolve equal distances in favor of the lower palette index.

The exporter writes beside the destination in a temporary directory. It only reports completion after the finished file is in place. The preview reads the exported file locally.

## Further reading

[Testing checklist](QA.md) · [Benchmark history](TEST_HISTORY.md) · [Image scaling](IMAGE_SCALING.md) · [Automatic GIF](IMAGEIO_AUTOMATIC.md)
