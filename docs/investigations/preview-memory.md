# Export preview memory

The preview opens after the encoder finishes. These measurements isolate the preview from the editor, encoder and player. They cover local files on an Apple Silicon Mac with 16 GiB of RAM and macOS 27.3.1.

An AppKit harness opened a fresh 500 × 400 WebKit view for each run. After an empty page warmed up, it displayed a 1024 × 1024 animation for three seconds. The 22-frame APNG contained random RGB pixels with uncompressed deflate blocks. GIF and lossless WebP used the same pictures. A separate 64-frame APNG tested a larger payload. These are stress cases.

The table shows **host / WebContent** peak resident size in MiB. The host used the process high-water mark from `getrusage`. WebContent used sampled RSS for newly started content processes, so brief peaks may be missed. The empty page used about 70 / 30 MiB. Peaks can occur at different times and include shared or file-backed pages. Do not add them to estimate physical memory.

| Animation | File MiB | Current single response | Synchronous 1 MiB chunks | Direct file load |
|---|---:|---:|---:|---:|
| GIF | 30 | 130 / 179 | 101 / 210 | 70 / 134 |
| WebP | 66 | 202 / 299 | 137 / 365 | 70 / 219 |
| APNG | 66 | 202 / 216 | 137 / 284 | 70 / 207 |
| APNG | 192 | 454 / 337 | 263 / 529 | 70 / 244 |

With the 192 MiB APNG, extending the observation to eight seconds gave 454 / 345 for the current response and 70 / 565 for direct loading. The shorter direct measurement missed substantial later growth. Direct loading used `loadFileURL` with read access limited to the exported file, bypassing the app's HTML layout. The experiment verified image width, not playback fidelity or reload behavior.

The existing response took 4–28 ms to send in these runs. Host RSS settled back near 70 MiB after delivery. Synchronous chunking reduced the host peak but raised WebContent usage by roughly the same amount. Neither alternative demonstrated a reliable overall memory saving. For very large files, consider offering an explicit preview action after saving. File size alone cannot bound decoded frame memory.
