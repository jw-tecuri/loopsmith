# Development

## Build and verify

No package installation, network services, or API keys are needed to build or run the app. ARM64 libwebp 1.6.0 static libraries are included with their BSD license and patent grant in `Vendor/libwebp`; the app bundles these notices. `scripts/build-webp.sh` can regenerate the libraries from the checksum-pinned official source for macOS 14+, applying the bundled animation size-limit patch. Each rebuild uses a fresh temporary directory and takes the app build lock while copying the libraries and headers into the project. For both the app and tests, use Xcode or Apple’s Command Line Tools with Swift 6.2 or newer and the macOS 15 SDK or newer. The SDK provides SwiftUI’s pointer styling API. On macOS 14 the app uses AppKit for the pointing hand.

```sh
bash scripts/build-app.sh
bash scripts/test.sh
```

The build script emits a standalone ARM64 app in `dist`. It links with the active macOS SDK version and a macOS 14 deployment target. This keeps local builds from falling back to legacy AppKit controls when Command Line Tools report the deployment target as the SDK. Pass `--clean` to clear the app’s SwiftPM build cache before compiling. The cache is also cleared whenever the contents of the private build snapshot change. The app uses SwiftUI/AppKit, AVFoundation, Accelerate (vImage), Core Graphics, ImageIO, zlib, WebKit for local animation previews, and statically linked libwebp. There is no runtime Homebrew or FFmpeg dependency. See [Architecture](ARCHITECTURE.md) for the source layout.

Most tests generate synthetic videos. The filter removal regression also uses the checked-in [comic clip](../test-media/comic.mp4). The suite decodes GIF, WebP and APNG output, checks crop geometry and drives the editor model without a window.

The build script compiles a private snapshot of the inputs. A system-managed lock (`dist/.artifact.lock`) serializes cleaning, compiling and packaging. The script verifies the signed bundle before replacing `dist/Loopsmith.app`. If installation fails or is interrupted, the script restores the previous app. If another process occupies the destination or restoration fails, the script prints the location of the saved `previous.app`. Inspect the destination before moving the saved bundle back.

`.github/workflows/test.yml` runs the tests and the build on `macos-latest`, recording the OS and toolchain versions (see [QA](QA.md) for results). The test script explicitly loads the bundled Swift Testing macro plug-in when present to accommodate Command Line Tools versions that omit automatic discovery.

## Releases

From **main**, choose **Actions → Release → Run workflow** and enter a three-part version such as `0.8.0`. The read-only macOS job tests and packages that revision. A separate Linux job with write access downloads the DMG, ZIP and notes, creates the tag and publishes the release. The build number is the commit count.

To verify packaging locally without publishing, run the following from the repository root.

```sh
LOOPSMITH_VERSION=0.8.0 bash scripts/build-app.sh
RELEASE_EXPECTED_REVISION="$(git rev-parse HEAD)" bash scripts/package-release.sh
```

The app builder strips debug symbols from the bundled executable before signing so the linker’s debug map does not expose local build paths. The original SwiftPM executable remains available for debugging.

The package script checks the signature and revision embedded in the app. It packages the same app in a read-only DMG with an Applications shortcut and a ZIP. The release notes under `dist/` include a SHA-256 checksum for each file. A separate build can have a different checksum.

The release workflow requires a clean build whose recorded revision matches the release target. After packaging it creates the remote version tag at that exact commit and refuses to publish if that tag already exists. Release repositories must protect `v*` tags from updates and deletions so both downloads and the GitHub source archives remain tied to the same revision. If publication fails after tag creation, check for existing drafts and published releases and verify the tag's commit. Finish a draft only after checking its tag, notes and both downloads, or remove the abandoned draft. If neither a draft nor a published release exists, an authorized maintainer can remove only that failed run's tag and rerun the original workflow run from the same commit. Never move an existing release tag.

Local and release builds use ad-hoc signing. See [installation](../README.md#installation) for the macOS warning. Local builds use the latest reachable release tag. Without Git metadata, the build recognizes GitHub archive folders such as `loopsmith-0.9.4` or `loopsmith-v0.9.4` and reports the revision as unavailable. Other unversioned builds use `0.0.0`. Set `LOOPSMITH_VERSION` to override the version, for example after renaming an extracted folder.
