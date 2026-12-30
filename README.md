<p align="center">
  <img src="Resources/AppIcon.png" alt="" width="112">
</p>

<h1 align="center">Loopsmith</h1>

<p align="center">
  Turn a video clip into a looping GIF, animated WebP or APNG on your Mac.<br>
  <strong>Apple Silicon · macOS 14 or later · MIT</strong>
</p>

<p align="center">
  <a href="https://github.com/jw-tecuri/loopsmith/releases/latest"><strong>Download latest release</strong></a> ·
  <a href="docs/USER_GUIDE.md">User guide</a> ·
  <a href="docs/EXPORT_SETTINGS.md">Export settings</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

![Loopsmith editing a sunset over a lake, with a two-second selection and GIF palette controls](docs/images/editor.png)

Drag a video into the window, set the green start and red end markers, then press **Space** to watch the loop. Use **←** and **→** to find the frame where the motion lines up. Choose a format and click **Export** to see how the finished file plays.

Loopsmith runs locally. Your video stays on your Mac. Preview and exports are silent.

## Find the loop

- **Trim a short moment from a long recording.** Zoom the timeline to the selection and step through one frame at a time.
- **Crop while watching.** Drag the handles, lock an aspect ratio or type exact pixel dimensions. Use ⌘+ to inspect details and ⌘0 to fit the picture again.
- **Extend the [canvas](docs/USER_GUIDE.md#canvas).** Add a solid background and position the video to leave room for captions or artwork.
- **Add [overlays](docs/USER_GUIDE.md#overlays).** Arrange text, stickers, transparent images and animated GIF, APNG or WebP layers on the video. Preview timing, fades and blend modes as you edit.
- **Preview filters live.** Stack [57 filters](docs/USER_GUIDE.md#filters), adjust them during playback or on a paused frame, and reorder or disable them before export.
- **Make the turn seamless.** Palindrome plays forward and back without repeating the endpoints. You can also reverse playback, adjust speed or add a pause between plays.

<table>
  <thead>
    <tr>
      <th width="50%">Crop to a square</th>
      <th width="50%">Zoom into a half-second selection</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><a href="docs/images/crop.png"><img src="docs/images/crop.png" width="1000" alt="Square crop with a rule-of-thirds grid"></a></td>
      <td><a href="docs/images/zoom.png"><img src="docs/images/zoom.png" width="1000" alt="Zoomed timeline with the playhead at frame 31"></a></td>
    </tr>
  </tbody>
</table>

## One clip, three formats

These are actual Loopsmith exports of the same three-second animation at 224 × 126 pixels and 10 frames per second. Click an example to open the file.

| GIF | Animated WebP | APNG |
|:---:|:---:|:---:|
| [![Sunset in GIF](docs/examples/sunset.gif)](docs/examples/sunset.gif) | [![Sunset in WebP](docs/examples/sunset.webp)](docs/examples/sunset.webp) | [![Sunset in APNG](docs/examples/sunset.png)](docs/examples/sunset.png) |
| 242 KiB | 64 KiB | 819 KiB |
| Optimized palette (legacy Ordered 1) | Lossy, quality 80 | Full color, lossless |

Start with **WebP** for a small file, **GIF** where the destination requires it, or **APNG** to keep sharp text and exact rendered colors. The sizes above depend on this scene. Try a smaller output width or a larger frame step before sacrificing color detail.

The [export guide](docs/EXPORT_SETTINGS.md) covers grayscale, palette optimization, dithering and compression. A hollow star (☆) marks default choices in the relevant menus.

## Installation

1. Download `Loopsmith.dmg` or `Loopsmith.zip` from [the latest release](https://github.com/jw-tecuri/loopsmith/releases/latest). In the download folder, run `shasum -a 256 Loopsmith.dmg` (or use the ZIP filename) and compare the result with the matching checksum in the release notes.
2. Open the DMG, drag **Loopsmith.app** to the **Applications** shortcut and eject the disk image. For the ZIP, unzip it and move the app to **Applications**.
3. Open the app. Releases are ad-hoc signed and have no Apple notarization. If macOS blocks launch, review [Apple’s guidance](https://support.apple.com/en-us/102445). Only use **System Settings → Privacy & Security → Open Anyway** if you trust the download.

Loopsmith reads local video formats supported by AVFoundation on your Mac. It requires no account, Homebrew installation or external video encoder.

## Build from source

On an Apple Silicon Mac with Swift 6.2 or later and the macOS 15 SDK or later, run

```sh
git clone https://github.com/jw-tecuri/loopsmith.git
cd loopsmith
bash scripts/build-app.sh
open dist/Loopsmith.app
```

See [Development](docs/DEVELOPMENT.md) for testing and releases, or explore the [architecture](docs/ARCHITECTURE.md).

## Contributing

[Report a bug](https://github.com/jw-tecuri/loopsmith/issues/new/choose) or read the [contribution guide](CONTRIBUTING.md). Please report security concerns [privately](SECURITY.md).

Loopsmith is available under the [MIT license](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for libwebp, algorithm credits and artwork.
