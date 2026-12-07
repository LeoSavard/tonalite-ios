# Continuous integration

*Tonalité for iPhone. Decided by the owner, 2026-12-07.*

| Where | When | What |
|---|---|---|
| **GitHub Actions** (macOS) | Only a major release: a tag `vN.0.0` (`.github/workflows/release.yml`) | The full test suite, then (from milestone 7) the signed App Store build. |
| **The owner's Beelink** (Linux, on the tailnet) | Every push to the owner's branches | Every engine module that builds on Linux: `swift test` in a rootless Podman container from the official Swift image. The result goes back to GitHub as a commit status. |
| **A developer's Mac** (Xcode) | Before pushing | What only Apple platforms can run: Metal kernels against their Swift references, Vision and Core ML, PhotoKit, the app. Never release builds. |

## The Beelink

- It **pulls** from GitHub and posts a commit status; nothing on it listens for GitHub. It is not a GitHub
  self-hosted runner: on a public repository, a stranger's pull request could then run code on the machine.
- It builds **only the owner's own branches**, never a fork's code.
- Each run is a throwaway rootless container, with no access to the rest of the machine.
- The token it posts statuses with is fine-grained: this repository only, "commit statuses: write", nothing else.

## Keeping modules testable on Linux

The engine's reference code (colour science, the develop steps' Swift references, the recipe) is plain Swift:
standard library and Foundation, no Apple-only frameworks, so the Beelink tests it. For example, `ColorScience` uses
its own `Matrix3`, not `simd_double3x3`. Modules that need Metal, Vision, Core ML or PhotoKit sit in their own
targets, and only a Mac builds them.
