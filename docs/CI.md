# Continuous integration

*Tonalité for iPhone. Decided by the owner, 2026-12-07.*

| Where | When | What |
|---|---|---|
| **GitHub Actions** (macOS) | Only a release: a tag `vX.Y.Z` (`.github/workflows/release.yml`; every release since the owner tagged 0.1.0, 2026-12-09, major ones only before), or by hand | The full test suite, the Metal kernels against their Swift references included. |
| **Xcode Cloud** | The same tag `vX.Y.Z`, and nothing else (the owner, 2026-12-18) | The signed build, to TestFlight and then the App Store: one archive, no tests (docs/TESTFLIGHT.md). |
| **The owner's Beelink** (Linux, on the tailnet) | Every push to the owner's branches | Every engine module that builds on Linux: `swift test` in a rootless Podman container from the official Swift image. The result goes back to GitHub as a commit status. |
| **A developer's Mac** (Xcode) | The tests of what a change touched, before pushing: `dev/test --changed` (the test targets the diff reaches through the package graph; docs/TESTING.md, "An everyday change"); everything (`dev/regress`, the tests of the screens) before a release tag only (the owner, 2026-12-19) | What only Apple platforms can run: Metal kernels against their Swift references, Vision and Core ML, PhotoKit, the app. Never release builds. Before a tag, `dev/regress` is the one command (docs/TESTING.md): the engine's tests, the timeline's fuzz for longer, the memory check; `--linux` adds the Beelink's run in a container. |

## The Beelink

- It **pulls** from GitHub and posts a commit status; nothing on it listens for GitHub. It is not a GitHub
  self-hosted runner: on a public repository, a stranger's pull request could then run code on the machine.
- It builds **only the owner's own branches**, never a fork's code.
- Each run is a throwaway rootless container, with no access to the rest of the machine.
- The token it posts statuses with is fine-grained: this repository only, "commit statuses: write", nothing else.

### Running it

- `dev/beelink-ci` is the runner. `dev/beelink-ci install`, from a checkout on the Beelink, copies it to
  `~/tonalite-ci/bin/tonalite-ci` and starts a systemd user timer that runs a pass every two minutes (lingering is
  on, so it runs with nobody logged in). Reinstall after changing the script: the timer never runs the repository's
  copy directly.
- Each pass fetches, then for every branch head runs `dev/test` and, once the Mac's note exists,
  `dev/check-mac-evidence`, each in a fresh `swift:6.3-noble` container with no network. Results post as the commit
  statuses `beelink/linux-tests` and `beelink/mac-evidence`.
- **One run at a time on the machine** (2026-12-22, with tonality-editor's runner, its PEER S-35): each container run
  takes `~/ci-machine.lock` with `flock`, waiting up to 6 h; tonality-editor's runner takes the same lock, so two
  runs of 10 GB never share the machine's 12 GB. A run that can't get it is logged and tried again at the next pass,
  never posted as a failure.
- State and logs: `~/tonalite-ci/state/<commit>.{linux,evidence}` (delete one to rerun it) and
  `~/tonalite-ci/logs/` (`ci.log`, and one log per run). `journalctl --user -u tonalite-ci` for the service.
- The GitHub token, if installed, is `~/.config/tonalite-ci/github-token` (mode 600). Without it the runner still
  tests and logs, and posts nothing.
- The machine's trusted Mac keys: `~/.config/tonalite/allowed_signers`.

## Keeping modules testable on Linux

The engine's reference code (colour science, the develop steps' Swift references, the recipe) is plain Swift:
standard library and Foundation, no Apple-only frameworks, so the Beelink tests it. For example, `ColorScience` uses
its own `Matrix3`, not `simd_double3x3`. Modules that need Metal, Vision, Core ML or PhotoKit sit in their own
targets, and only a Mac builds them.

A file that needs an Apple framework is wrapped whole in `#if canImport(…)`, its last line the `#endif`: what is left
after it is compiled on Linux, where its imports are not (2026-12-18: `Filler` after `StorylineComposition`'s, a PNG
reader after `ModelMasks`', and `ProxyDecode` and `TitleRenderer` with no guard at all had kept the whole package
from building there since 14 December, so the Beelink ran no test). A file that speaks HTTP imports
`FoundationNetworking` where it can be imported. To run the Linux tests on a Mac as the Beelink does, with Docker
(or Podman) and the official image: `docker run --rm --network=none -v "$PWD":/src:ro -v <a folder>:/build
swift:6.3-noble bash -c 'cd /src && ./dev/test --build-path /build'`.

A loop over a picture's rows on every core is `Parallel.each` (Still), not `DispatchQueue.concurrentPerform`: the
closure Dispatch asks for may not capture a pointer, which is a warning on a Mac and an error on Linux (Swift 6.3.3;
found 2026-12-17, when Still's and Stitch's loops stopped them compiling there).

## Evidence from Mac-only tests

A test only a Mac can run (Metal, Vision, Core ML, PhotoKit) leaves evidence that any machine can check, so the
Beelink can vouch for a commit without a Mac.

**On the Mac:** `dev/mac-evidence` on a clean checkout of a commit. It:

1. runs every test (`dev/test`, through Xcode). Each Mac-only test case in `EvidenceCatalog` writes its raw output
   (Float32, from fixed inputs) to the evidence directory;
2. checks those outputs itself with `evidence-check`;
3. writes `MANIFEST` (commit, tree, time, machine, macOS, Xcode, GPU) and `SHA256SUMS` over every file, signs the
   archive with an SSH key used for nothing else (`~/.ssh/tonalite_mac_evidence`, namespace
   `tonalite-mac-evidence`), and attaches it to the commit as a git note in `refs/notes/mac-evidence`, pushed to
   GitHub. The note is under a megabyte (about 700 KB in December 2026); nothing is added to the branch's files.

**Anywhere else:** `dev/check-mac-evidence <commit>`:

1. verifies the signature against `~/.config/tonalite/allowed_signers`, which lives on the checking machine and
   never in the repository, so no commit can change who is trusted;
2. checks the evidence names exactly this commit and tree, and every file's hash;
3. recomputes every case's reference in plain Swift and compares it with the Mac's output (CIEDE2000, per-case
   limits).

The signature says which machine produced the outputs; the recomputation says they are right. The second matters as
much as the first: it catches a wrong kernel, and a machine with faulty hardware.

**Adding a Mac-only test:** add an `EvidenceCase` (inputs, a plain-Swift reference, the output's colour space, the
limits) to `EvidenceCatalog`, and in the Mac test call `run(case) { kernel($0) }`. The checker picks it up; a
missing output fails the check.

**Trusting a Mac:** on the checking machine, add a line to the allowed-signers file:
`<machine> namespaces="tonalite-mac-evidence" <the Mac's tonalite_mac_evidence.pub key>`.
