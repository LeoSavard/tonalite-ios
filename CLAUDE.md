# Tonalité for iPhone — working rules

Read `docs/DESIGN.md` before changing behaviour: it records the architecture and why. This is a new app, not a port
of Tonalité (LeoSavard/tonality-editor): use the platform's own idioms, not Tonalité's server and browser patterns.
The exception is the look and the controls' behaviour, which follow Tonalité's style guide (its docs/STYLE.md) by the
owner's choice, built natively in SwiftUI (`App/Tonalite/Style.swift`).

## Platform

- iOS 26 minimum, Swift 6 with strict concurrency, SwiftUI. No UIKit unless SwiftUI can't do it, and then wrapped.
- Apple frameworks first: Metal (rendering), Core Image's `CIRAWFilter` (RAW decode), Vision and Core ML (neural),
  PhotoKit (library and edits), ImageIO (export and metadata). They ship with the OS and need no licence work.
- The app is complete on its own: all image and neural processing happens on the device by default. The user's own
  Tonalité server is an optional helper for heavy work (docs/DESIGN.md, "Your own server"): never a third-party
  server, and nothing leaves the phone until the user has paired a server and turned the feature on.
- Engine code lives in `Packages/TonaliteKit` and must build and test with `swift test` without the app or a
  simulator where possible. Keep the app target thin.

## Licensing — non-negotiable

- The app is Apache-2.0. Every source file starts with `// SPDX-License-Identifier: Apache-2.0`.
- Third-party code only under MIT, Apache-2.0, BSD (2/3-clause), ISC, Zlib or CC0. Nothing copyleft (GPL, LGPL,
  AGPL, MPL, CDDL, EPL), nothing "non-commercial", nothing with a custom or unclear licence. When in doubt, write it
  ourselves. Every addition goes in NOTICE.
- Model weights count as dependencies: only weights whose own licence is explicitly permissive (check the weights,
  not just the code), or models we train ourselves on data we may use.
- Never copy, translate or closely paraphrase code from LibRaw, darktable, RawTherapee, or any copyleft project.
  Published papers and specifications (DNG, ICC, CIE) are always fine; cite them in NOTICE.
- From Tonalité (the owner's own Apache-2.0 work), the math may be reused. A Tonalité file ported from someone else
  (vkdt, ACES, …) keeps its origin's credit, and only if that origin is permissive.

## Releases

- Release and TestFlight builds are built and signed by GitHub Actions on a major-release tag, never on a
  developer's Mac. GitHub Actions runs nothing else: everyday CI is on the owner's Linux machine (docs/CI.md).
- Engine reference code stays plain Swift (no Apple-only frameworks) so it tests on Linux; see docs/CI.md.
- Colour and tone are the owner's call by eye: build an A/B, propose photos, wait for the choice.
