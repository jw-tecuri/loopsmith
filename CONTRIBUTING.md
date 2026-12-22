# Contributing to Loopsmith

Small, focused changes are welcome. For a new feature or dependency, open an issue first so we can discuss the use case and its effect on the app.

## Reporting problems

Include the Loopsmith version, macOS version, Mac model, reproduction steps and expected result. For export issues, include the format, frame step, output dimensions and relevant settings. A short synthetic clip is ideal. Remove personal filenames and metadata before sharing screenshots or videos. Follow [SECURITY.md](SECURITY.md) for security issues.

## Preparing a change

1. Read the [architecture overview](docs/ARCHITECTURE.md) and [build instructions](docs/DEVELOPMENT.md).
2. Create a branch from `main`. Keep unrelated cleanups separate.
3. Add a regression test for behavior changes. For encoder changes, compare decoded pixels, frame timing, loop metadata and output size. Include the clip and settings used for performance claims.
4. Run `bash scripts/test.sh` and `bash scripts/build-app.sh` on an Apple Silicon Mac. Follow the relevant [manual checks](docs/QA.md). Tell us which checks you could run.
5. Update the user guide if controls change. Include a screenshot for visible changes and describe any limitations in the pull request.

## Design principles

- **Simple.** Prefer a clear default and a small set of controls that solve common tasks.
- **Durable.** Keep media decisions in the shared model. Document dependencies and important trade-offs.
- **Reliable.** Preserve existing files on failures, respect cancellation and verify the actual exported animation.

Loopsmith has been developed with AI assistance. Review all code you submit, check the rights to any borrowed material and credit its source. Submit only work you can contribute under the [MIT license](LICENSE).
