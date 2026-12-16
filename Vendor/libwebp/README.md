libwebp 1.6.0 ARM64 static libraries for macOS 14+, rebuilt from the official release source. Upstream: https://chromium.googlesource.com/webm/libwebp/

`animation-output-budget.patch` adds an opt-in byte budget to the animation muxer. It charges the selected compressed frame plus overhead before making a retained copy, so repeated frames that libwebp merges are not charged repeatedly. Loopsmith leaves headroom for the assembly buffer rather than treating frame-at-a-time encoding as streaming output.

BSD license: COPYING; patent grant: PATENTS; contributor list: AUTHORS. Headers live in Sources/CWebP/webp. No dynamic Homebrew dependency is needed at runtime. Regenerate with `bash scripts/build-webp.sh` (downloads the official source and verifies its pinned SHA-256). The C wrapper in Sources/CWebP is Loopsmith code.
