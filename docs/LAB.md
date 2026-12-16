# Tonalité Lab, the test app

*Part of Tonalité for iPhone. Brought in 2026-12-16 from Tonalité NLE (now archived), where it was OpenGateLab
(docs/ONE-APP.md, step 5). Its history came with it: `git log --follow App/TonaliteLab` shows OpenGateLab's commits.*

Tonalité Lab measures what the camera and the phone can do, and drives the camera with no hand on the phone. It never
ships on the App Store. It is a second app in this repository: `App/TonaliteLab/TonaliteLab.xcodeproj`, bundle
`com.leosavard.tonalite.lab`, shown on the phone as **Tonalité Lab**. It links the same package as Tonalité
(`Packages/TonaliteKit`: `Capture`, `Video`, `MetalKernels`, `RawIngest`, `Server`) and compiles Tonalité's own
`App/Tonalite/YourServer.swift` for its pairing, so that there is one pairing store, not a copy. Tonalité never links
the lab. A fix or feature found while testing goes into the package or the app, never into the lab: the lab only
measures and drives, and the camera's code knows nothing of it.

## What is in it

| File | What it does |
|---|---|
| `TonaliteLabApp.swift` | The app: the camera, the takes, the server and Settings; the lab (plans, single tests, results, the log) when Settings → Lab is on. A plan started from a Mac runs either way. |
| `Autopilot.swift` | Runs a plan: steps one after another, a queue of plans, a plan resumed after the app was closed. Its header says what a plan holds. |
| `Lab.swift` | The lab's state: the output folder (an SSD, or the phone), the log (`log.txt`, kept across launches and crashes), the sweeps that record one setting after another. |
| `Settings.swift` | The recorder's settings (`Capture`'s `RecordSettings`) and the lab's sweeps of them. |
| `Survey.swift` | Test 1: every format of every back camera, the LiDAR's among them, and what the settings depend on. |
| `RawCapture.swift` | Test 2: the main camera's open-gate Bayer frames in memory, beside Apple's ProRes RAW of the same frames. |
| `EncoderTest.swift` | Test 3: the hardware encoder at open-gate sizes, and every codec test 4 offers. |
| `Results.swift` | Each plan's and each run's results on the phone, shared as a zip of their logs (no movies). |
| `ServerView.swift` | Pairing with your own server, by its QR code or typed (the lab's own scanner; it does not claim `tonalite://` links, which Tonalité opens). |
| `Plans/*.json` | The plans built in (below). |

## The plans

A plan runs from the phone (Tests), anywhere: no Mac, charger or SSD needed, unless it is marked *desk*. Each plan's
`comment` says how long it takes and how much it stores; the app checks the space before it starts.

| Plan | Where | For |
|---|---|---|
| `quick` | anywhere | Does everything work? A short take with reference frames and its quality check. Run it first. |
| `anywhere` | anywhere | The capture and develop stages as they would be used. |
| `controls` | anywhere | Each of the camera's controls in a short take. |
| `daylight-arrangements` | anywhere, by day | The three ways to record the mosaic, on one scene. |
| `develop-at-once` | anywhere | The develop with one frame on the GPU at a time against three. |
| `picture` | anywhere | The mosaic as two planes against the mosaic as a picture. |
| `red-blue` | anywhere | Red and blue kept as they are against kept as differences from their greens. |
| `profiles` | anywhere | Every develop setting timed on the same frame. |
| `two-tracks-workstation` | anywhere | The mosaic kept small, for a workstation to develop. |
| `two-tracks-phone` | anywhere | The picture made on the phone at half size. |
| `mosaic` | desk | A one-minute take of the mosaic, then its develop on the phone. |
| `screen-cost` | desk | What the camera screen costs at 30 fps, from as cool as the phone gets. |
| `smoke` | desk | Each kind of step once, to see that the autopilot and the logs work. |
| `worst-case`, `worst-case-mosaic` | desk | The recorder at the phone's hottest: on the charger, the screen on, long takes, the SSD. |

A new plan is a JSON file: put it in `Plans/` to build it in (the project takes every file in the folder as it finds
it), or import it into the app's Documents/plans from Files.

## Building it onto your own phone

You need a Mac with Xcode 26, an Apple ID under Xcode's Settings, Accounts, and an iPhone on iOS 26 (the open-gate
tests want an iPhone 17 Pro).

1. Put your Apple developer team in `App/Signing.local.xcconfig`, which git ignores (`App/Signing.xcconfig` says
   how). A free team works; its apps last seven days, and installing again renews them.
2. With the phone on the cable and unlocked, from the Mac's own Terminal (over SSH, signing fails: the login keychain
   is not open there):

   ```sh
   DEVICE=<identifier> dev/install-on-phone          # xcrun devicectl list devices gives the identifier
   ```

   `dev/install-on-phone app` installs Tonalité itself the same way.
3. The first time: Settings, Privacy & Security, Developer Mode on (the phone restarts); with a free team, Settings,
   General, VPN & Device Management, your name, Trust. Allow the camera and the microphone on the first launch.

**What a free team can't sign.** The GPU in the background
(`com.apple.developer.background-tasks.continued-processing.gpu`, in `TonaliteLab.entitlements`), which the develop
after a take uses. Without it the develop still runs as a
continued processing task, and where iOS gives the background no GPU it waits for the app to come back, from its last
checkpoint. With a paid team, `BACKGROUND_GPU=1 dev/install-on-phone` signs it in.

**Takes from OpenGateLab.** OpenGateLab was installed under a bundle identifier of your own; Tonalité Lab is a new
app beside it, with none of its takes. Take what you want to keep off the phone (Files, On My iPhone) before deleting
OpenGateLab.

## Running a plan from the Mac

```sh
DEVICE=<identifier> dev/run-plan App/TonaliteLab/TonaliteLab/Plans/quick.json
```

The phone unlocked, on the cable or, once paired, on the same network. It copies the plan into the app's Documents,
launches the app with it (`--plan plans/<name>.json --run <id>`, as OpenGateLab read them), shows each step as it
starts, and copies the run's logs (not its movies) into `~/.cache/tonalite-lab/autopilot/`.

## Reading the results

Each plan's run is in the app's Documents, `autopilot/<id>/`: `status.json`, the session's `log.txt` and, at the end,
`summary.txt`; each run folder where the takes went holds `stats.json`, `develop.json` and `quality.json`. Results in
the app shows them and shares them as a zip. How to read the open-gate tests is in tonality-editor's
`docs/research/OPEN-GATE.md` ("Two tracks"; on its branch video-research for now); `docs/NLE-INSTALL.md` is
OpenGateLab's own install guide as it was.

## Still to do

- The plan puts the lab's code in a `Lab` library in the package (ONE-APP.md, "Where each piece goes"). It is still
  the app's own code here.
- The plan makes the lab a second target of `App/Tonalite.xcodeproj`, as `TonaliteCrawl` is. It is its own project
  for now, so that it can compile `YourServer.swift` without a change to the app's project.
- The lab is Swift 5 mode, as it came; it moves to Swift 6 with the camera's code (ONE-APP.md, step 9).
