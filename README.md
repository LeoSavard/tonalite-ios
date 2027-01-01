# Tonalité for iPhone

A RAW photo editor for iPhone. Every pixel is processed on the phone: rendering on the GPU with Metal, and masks,
depth and subject detection on the Neural Engine. Edits are non-destructive and live in your Photos library, so
they show up in Apple's Photos app and can be reverted at any time.

**Status:** foundation. Nothing to install yet. See [docs/DESIGN.md](docs/DESIGN.md) for the plan.

## Requirements

- iPhone with iOS 26 or later (iPhone 11 and newer).
- To build: Xcode 26 on a Mac. To run it on your own iPhone, put your Apple developer team in
  `App/Signing.local.xcconfig` (`DEVELOPMENT_TEAM = …`; git ignores it, see `App/Signing.xcconfig`).

## Layout

| Path | What it is |
|---|---|
| `Packages/TonaliteKit` | The engine, as Swift packages that build and test without the app: `ColorScience` (colour spaces, adaptation, colour difference), `Render` (Metal kernels and the photo view), `Decode` (files to linear Rec. 2020 textures, through Core Image), `Library` (PhotoKit), `Evidence` (checkable results of Mac-only tests). On-device models (`Neural`, Vision and Core ML) follow. |
| `App/` | The iPhone app (`Tonalite.xcodeproj`): SwiftUI screens and wiring only. Its files are picked up from `App/Tonalite/` automatically. |
| `docs/CI.md` | Where tests run, and the signed evidence from Mac-only tests. |
| `docs/DESIGN.md` | Architecture and the decisions behind it. |
| `docs/PHONE-TEST.md` | The tests done on the phone itself: the camera by the app, and by whoever holds it. |

Run the engine's tests: `dev/test` (through Xcode on a Mac, `swift test` on Linux).

## Licence

Apache-2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE). Third-party code is admitted only under plainly
permissive licences (MIT, Apache-2.0, BSD, ISC, Zlib, CC0), and is listed in NOTICE.
