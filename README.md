# Tonalité for iPhone

A RAW photo editor for iPhone. Every pixel is processed on the phone: rendering on the GPU with Metal, and masks,
depth and subject detection on the Neural Engine. Edits are non-destructive and live in your Photos library, so
they show up in Apple's Photos app and can be reverted at any time.

**Status:** foundation. Nothing to install yet. See [docs/DESIGN.md](docs/DESIGN.md) for the plan.

## Requirements

- iPhone with iOS 26 or later (iPhone 11 and newer).
- To build: Xcode 26 on a Mac.

## Layout

| Path | What it is |
|---|---|
| `Packages/TonaliteKit` | The engine, as Swift packages that build and test without the app: `ColorScience` (colour spaces, adaptation, colour difference). Rendering (`Render`, Metal), the photo library (`Library`, PhotoKit) and on-device models (`Neural`, Vision and Core ML) follow. |
| `docs/DESIGN.md` | Architecture and the decisions behind it. |

Run the engine's tests on a Mac: `swift test --package-path Packages/TonaliteKit`.

## Licence

Apache-2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE). Third-party code is admitted only under plainly
permissive licences (MIT, Apache-2.0, BSD, ISC, Zlib, CC0), and is listed in NOTICE.
