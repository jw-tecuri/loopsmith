libwebp 1.6.0 ARM64 static libraries for macOS 14+, rebuilt from the official release source. Upstream: https://chromium.googlesource.com/webm/libwebp/

BSD license: COPYING; patent grant: PATENTS; contributor list: AUTHORS. Headers live in Sources/CWebP/webp. No dynamic Homebrew dependency is needed at runtime. Regenerate with `bash scripts/build-webp.sh` (downloads the official source and verifies its pinned SHA-256). The C wrapper in Sources/CWebP is Loopsmith code.
