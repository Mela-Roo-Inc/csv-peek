# Contributing to CSV Peek

Start with a small, reproducible example. Please use invented data, including in screenshots and issue titles. For security concerns, use [private reporting](SECURITY.md).

## Run locally

Use a Mac with macOS 14 or later, Xcode with Swift 6 and the Metal toolchain. Run these commands at the root of this repository.

```sh
swift test -c release --filter PeekCoreTests
swift test -c release
./build.zsh
```

The last command prints the path to a locally signed app. Open that bundle and try [Sample Orders](Examples/Sample%20Orders.csv). For a universal build, set `UNIVERSAL=1`. Full grid tests use AppKit and a Metal-capable display session. CI runs the reader tests and builds the executable. The [benchmark commands](README.md#build-and-test) use optional synthetic fixtures.

## Before opening a pull request

- Keep parsing, indexing, queries and file writes in `Sources/PeekCore`. Keep window behavior and drawing in `Sources/CSVPeek`.
- Add a regression test for changed behavior. For file handling, check quoted newlines, delimiters, Unicode, blank fields, leading zeros and pending edits. Verify saved bytes on a copy.
- For interface changes, check keyboard navigation and accessibility as well as the rendered result. For performance changes, report the file shape, hardware, cache state and the interval you timed.
- Submit a focused change and describe what you tested. Keep generated apps, sample data from actual users and signing material out of Git.

## Maintainer releases

Update the marketing version and build number in `Resources/Info.plist`. Test a clean checkout, then run `Tools/release.zsh` with `SIGNING_IDENTITY` and `NOTARY_PROFILE` supplied through the environment. The latter names a local Keychain profile. The script submits the signed universal app and disk image to Apple's notary service and writes the DMG, ZIP and SHA256SUMS to a new directory under `.build`.

Mount the disk image read-only, check its Applications link and verify the extracted app from both formats with Gatekeeper and `xcrun stapler validate`. Publish the matching Git tag and those three files on GitHub Releases. Download the published files, verify the checksums, then update the [official Homebrew cask](https://github.com/Mela-Roo-Inc/homebrew-tap) using the published disk image digest.
