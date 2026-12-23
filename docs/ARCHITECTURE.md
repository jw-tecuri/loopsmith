# Architecture

Loopsmith is a Swift Package with a macOS application target, a media library and a small C interface to libwebp. The exporter can run without opening an editor window.

## From a video to a selection

1. [Video.swift](../Sources/LoopsmithCore/Video.swift) reads the video track, timing and displayed dimensions. A regular timeline maps user positions onto the actual source pictures, including held frames.
2. [App.swift](../Sources/Loopsmith/App.swift) owns the editor state, player and export task. [ContentView.swift](../Sources/Loopsmith/ContentView.swift) binds the controls to that state. [Timeline.swift](../Sources/Loopsmith/Timeline.swift) handles zoom, navigation and marker interaction.
3. [PlayerSurface.swift](../Sources/Loopsmith/PlayerSurface.swift) displays playback and the crop overlay. [CropGeometry.swift](../Sources/LoopsmithCore/CropGeometry.swift) maps normalized coordinates to source pixels.
4. [ExportSettings.swift](../Sources/LoopsmithCore/ExportSettings.swift) resolves the selection, sampling interval, loop order, palette and delays. Keep preview summaries and export validation tied to this model.

## From a selection to a file

[AnimationExporter.swift](../Sources/LoopsmithCore/AnimationExporter.swift) requests decoded pictures in bounded batches. It crops and scales each output frame, then converts it to grayscale if requested. An optional palette pass samples the selected clip first.

- **Custom GIF and indexed APNG** share [palette construction and dithering](../Sources/LoopsmithCore/Palette.swift). [TwoColorMixer.swift](../Sources/LoopsmithCore/TwoColorMixer.swift) searches for low-contrast pairs for Ordered 2. [AdaptiveBayer.swift](../Sources/LoopsmithCore/AdaptiveBayer.swift) scales the Ordered 3 pattern to local palette spacing.
- **GIF** uses [GIFWriter](../Sources/LoopsmithCore/GIFWriter.swift) for custom encoding. Automatic GIF uses ImageIO and [validates the resulting stream](../Sources/LoopsmithCore/GIFValidation.swift).
- **APNG** uses [APNGWriter](../Sources/LoopsmithCore/APNGWriter.swift) and [PNGDelta](../Sources/LoopsmithCore/PNGDelta.swift) for row filtering, changed rectangles and transparent differences.
- **WebP** uses the [C wrapper](../Sources/CWebP/LoopsmithWebP.c) and [vendored libraries](../Vendor/libwebp/README.md).

The exporter writes beside the destination in a temporary directory. It only reports completion after the finished file is in place. The preview reads the exported file locally.

## Further reading

[Testing checklist](QA.md) · [Benchmark history](TEST_HISTORY.md) · [Image scaling](IMAGE_SCALING.md) · [Automatic GIF](IMAGEIO_AUTOMATIC.md)
