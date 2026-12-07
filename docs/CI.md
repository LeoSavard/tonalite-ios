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
   GitHub. The note is about 60 KB; nothing is added to the branch's files.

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
