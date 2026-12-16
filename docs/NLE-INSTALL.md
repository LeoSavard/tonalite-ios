# Installing: the recorder on the iPhone, the developer on a Linux machine

*Imported 2026-12-16 from Tonalité NLE (archived), with its history, as its docs/INSTALL.md: how OpenGateLab was
installed. For Tonalité Lab now, read docs/LAB.md; `ios/OpenGateLab/build-and-install` and `run-plan` are
`dev/install-on-phone` and `dev/run-plan`, and the team goes in App/Signing.local.xcconfig. Paths in it are tonality-
nle's.*

*Part of Tonalité NLE, by LeoSavard on GitHub. Written 2026-12-11 with the branch `opengate-two-tracks`, on a Linux
machine with no Mac. The Linux part was run as written. The Mac part follows the scripts that built and installed the
app before this branch; this branch's Swift has not been through Xcode yet, so its first build may stop
([HANDOFF.md](https://github.com/LeoSavard/tonality-nle/blob/main/docs/HANDOFF.md), "To do first", says where and what to do about it).*

Three things are installed, each on its own machine:

| What | Where | From |
|---|---|---|
| **OpenGateLab**, the recorder | an iPhone 17 Pro, built on a Mac | `ios/OpenGateLab`, with the package `ios/NLEKit` |
| **`opengate-develop`**, the same develop as a command | the Mac | `ios/NLEKit` |
| **`nle-develop`**, a take's mosaic developed with no Apple hardware | a Linux machine | `crates/nle-develop` |

## 1. Bringing the branch in from a bundle

A git bundle is the whole repository in one file, for a machine that cannot reach the repository's host. It holds
the branches `opengate-two-tracks` and `opengate-recorder` and all their history. Below, `BUNDLE` is where the file
is.

```sh
BUNDLE=~/Downloads/tonality-nle-opengate-two-tracks.bundle
```

**The machine already has a clone** (the Mac):

```sh
cd <the clone>
git bundle verify "$BUNDLE"                   # "… is okay"; git checks a bundle from inside a repository only
git fetch "$BUNDLE" opengate-two-tracks:opengate-two-tracks
git checkout opengate-two-tracks
git push -u origin opengate-two-tracks        # the push the machine that wrote the branch could not make
```

A later bundle of the same branch, once the branch is there: `git checkout opengate-two-tracks`, then
`git pull --ff-only "$BUNDLE" opengate-two-tracks`.

**The machine has no clone** (a Linux machine, or a new Mac):

```sh
git clone "$BUNDLE" tonality-nle && cd tonality-nle      # on the branch opengate-two-tracks; a damaged file stops here
git remote set-url origin <the repository's address>     # else `origin` stays the bundle file
```

**The submodule.** Tonalité (`third_party/tonality`) is public and comes from its own address, so it needs the
network once: `git submodule update --init`. The Linux developer needs it, for it runs Tonalité's WGSL. The app and
the Mac's command do not: the kernels they run are already in the tree, translated to Metal
(`ios/NLEKit/Sources/TonalityMetal/Kernels/`), and a test keeps them current. The branch has not moved the submodule.

## 2. The recorder, on the iPhone

**It needs:** a Mac with Xcode 26 or later (the package asks for Swift 6.2, the app for iOS 26) and an Apple ID
signed in under Xcode's Settings, Accounts; an iPhone 17 Pro on iOS 26 or later, on the cable the first time. No
Rust and no ffmpeg on the Mac.

**Three values are the owner's and stay out of the repository.** They are passed in each time, and the Mac's own
`CLAUDE.local.md` keeps them:

| Value | What it is | Where it is found |
|---|---|---|
| `TEAM` | the signing team's identifier | `security find-identity -v -p codesigning`, and Xcode's Settings, Accounts |
| `BUNDLE` | a bundle identifier nobody else uses, the same each time (a new one installs a second app, with none of the first one's takes) | chosen once |
| `DEVICE` | the phone's identifier | `xcrun devicectl list devices` |

**Build the package first.** It is the faster way to find what stops the build, since most of the new Swift is
there, and it makes the Mac's command:

```sh
cd ios/NLEKit && swift build          # → .build/debug/opengate-develop
```

**Then the app,** from the Mac's own Terminal (over SSH, signing fails with `errSecInternalComponent`: the login
keychain is not open there), with the phone unlocked:

```sh
cd <the clone>
TEAM=… BUNDLE=… DEVICE=… ios/OpenGateLab/build-and-install
```

It builds through Xcode's command line (`xcodebuild`, which also builds the package), signs, and installs with
`devicectl`. Nothing is added to the Xcode project for a new file: the project takes every Swift file and every
plan in `ios/OpenGateLab/OpenGateLab/` as it finds them. `BACKGROUND_GPU=1` before the command signs in the GPU's
use in the background, for the develop stage; a paid team only.

**The first time on a phone:**

1. Settings, Privacy & Security, Developer Mode: on; the phone restarts. The switch appears once the phone has been
   connected to Xcode.
2. With a free team: Settings, General, VPN & Device Management, the developer's name, Trust.
3. On the app's first launch, allow the camera and the microphone.

**A free team's app lasts 7 days.** Installing again renews it; the takes in the app's Documents stay, as long as
`BUNDLE` is the same and the app is not deleted from the phone.

**If the build stops,** the message names a file and a line. The likeliest places and the reason for each are in
[HANDOFF.md](https://github.com/LeoSavard/tonality-nle/blob/main/docs/HANDOFF.md), "To do first". The Swift was checked on Linux against stand-ins for Apple's frameworks,
which shows it agrees with their documented names and not that Xcode accepts it.

### What to run first on the phone

In this order; each says what it found in its log, and [research/OPEN-GATE.md](https://github.com/LeoSavard/tonality-editor/blob/video-research/docs/research/OPEN-GATE.md), "Two tracks",
says how to read it.

1. **Tests, "Survey the camera's formats".** Its last lines say whether the open gate can be recorded with the
   LiDAR's depth, and from which camera.
2. **Tests, the plan `quick check`.** Nothing of the path that worked before should have changed.
3. **Tests, "LiDAR depth alone, 5 seconds".** What the scanner sees at the working distance, whatever the survey
   said.
4. **Settings: Record: developed, Size: half; then a short take** from the camera screen: the half size, live.
5. **The plans `two tracks: for the workstation`** (about 12 minutes, 3 GB) **and `two tracks: on the phone
   alone`** (about 30 minutes, 12 GB).

A plan can also be started from the Mac, with the phone unlocked, on the cable or the same network:

```sh
BUNDLE=… DEVICE=… ios/OpenGateLab/run-plan ios/OpenGateLab/OpenGateLab/Plans/two-tracks-workstation.json
```

It shows each step as it starts and copies each run's logs (not its movies) into `testdata/cache/autopilot/`.

### Taking the takes off the phone

A take is a folder. Takes are in the app's Documents ("This iPhone") or on the folder chosen on the main screen (an
SSD). The app's Documents show in the phone's Files app, under On My iPhone, and in the Mac's Finder with the phone
on the cable (the phone, then Files). For a workstation, the mosaic and its sidecars are enough:
`nle-develop info <take>` lists them and their size.

## 3. The same develop as a command, on the Mac

`swift build` above made it. It is the way to see the half size on Metal before the phone has run it:

```sh
cd ios/NLEKit
.build/debug/opengate-develop develop-take <take folder> --size half     # or full, or half-highlights
.build/debug/opengate-develop still <frame.data.bin> <frame.json> out --size half
```

The top of `ios/NLEKit/Sources/opengate-develop/main.swift` lists every command.

## 4. The developer, on a Linux machine

**It needs:** Rust (a current stable one, as rustup installs), a Vulkan driver, and ffmpeg with ffprobe beside it.
ffmpeg stays a separate program: found on the `PATH`, or given with `--ffmpeg` or `NLE_FFMPEG`. On Debian or Ubuntu:

```sh
sudo apt install git ffmpeg mesa-vulkan-drivers      # an NVIDIA or AMD driver brings its own Vulkan
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

Then, in the clone (section 1), with the submodule:

```sh
git submodule update --init
cargo install --locked --path crates/nle-develop     # → ~/.cargo/bin/nle-develop
```

**To check it,** with no take from the phone:

```sh
nle-develop gpus                                     # the GPUs it can use
nle-develop synth /tmp/drawn                         # a drawn take, in the phone's format
nle-develop develop /tmp/drawn --size half           # → /tmp/drawn/developed-half.mov
```

**Then a real take:**

```sh
nle-develop info <take folder>                       # what it holds, and what had to be carried
nle-develop develop <take folder>                    # → developed-full.mov, 4216 × 3016
nle-develop develop <take folder> --size half        # → developed-half.mov, 2112 × 1512
```

`--codec nvenc` uses an NVIDIA card's encoder, `--gpu software` (or `NLE_GPU=software`) Mesa's software Vulkan,
slow but exact. Every command and option is in [CAPTURE.md](https://github.com/LeoSavard/tonality-editor/blob/video-research/docs/CAPTURE.md), "On a Linux machine"; the depth maps are
read by the Python in its "Depth". **To update** after a new bundle or a pull: the `cargo install` line again.
**To remove:** `cargo uninstall nle-develop`.

## 5. Checking a clone

What the branch was checked with before it was bundled, on Linux, with the submodule in place:

```sh
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
NLE_GPU=software cargo test --workspace              # 34 tests; they need ffmpeg, and Vulkan's software driver
```
