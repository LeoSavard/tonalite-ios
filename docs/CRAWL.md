# The crawler

*Added 2026-12-07, when the owner asked to "investigate the use of a crawler to find bugs out faster".*

`dev/crawl` walks the app on a simulator the way a person would, and writes down what goes wrong. It is Tonalité's
`web/scripts/crawl.mjs` translated to iOS (docs/PORT.md): the same walk, the same report, with Apple's own tools.
It tests the screens; the engine under them has its own tests, fuzz and stress test, run by `dev/regress`
(docs/TESTING.md).

```sh
dev/crawl                                   # the simulator's sample photos
dev/crawl ~/copies/a.dng ~/copies/b.heic    # these photos (copies: the crawl edits them)
dev/crawl --server http://127.0.0.1:8092    # and pair with a server, end to end
```

The report, screenshots and the result bundle go to `~/.cache/tonalite-crawl/<time>-<simulator>/` (`TONALITE_CRAWL_OUT`; the simulator by the first eight characters of its identifier). `TONALITE_CRAWL_ONLY="LutTool MaskTool/testModelMasks"` runs those tests alone, without the walk: for checking one tool after a change.
It prints `report.md`, the stress test's `stress.md` where there is one, each failed test with its message, and any crash logs of the app from the run, and exits 1 if there was a problem or a crash.

Two crawls can run at once, each on its own simulator (2026-12-17, when two sessions shared the Mac):

- `TONALITE_SIMULATOR` names the simulator. With one booted it is the default; with several, `dev/crawl` stops and
  lists them rather than choose.
- One crawl a simulator: a second on the same one stops at once (a lock, `~/.cache/tonalite-crawl/.lock-<simulator>`,
  holding the first's process; one left by a crawl that was killed is replaced).
- Each simulator builds in its own folder, `~/.cache/tonalite-ios-crawl-dd-<simulator>` (`TONALITE_DERIVED_DATA`), and
  reports into its own. Only crash logs that name this simulator are counted.
- A whole walk with all of a simulator's photos takes over an hour: give it one photo (a copy) for a whole walk.

The stress test, the memory test, the screens' own walk and the regression tests (`Stress`, `Memory`,
`ScreensCrawl`, `Regress` below; docs/TESTING.md, "The app's screens") are run through `dev/crawl` and are not part
of the walk. They don't use the simulator's library: each launches the app on a folder made for the launch, every
setting at its default and no server, and leaves the simulator's photos, settings and pairing as they were. They
need no photos given to `dev/crawl`. What they measured and what failed is in `stress.md` and the folder `stress/`
beside the report.

```sh
TONALITE_CRAWL_ONLY="Regress ScreensCrawl" dev/crawl                             # after a change to the screens
TONALITE_CRAWL_ONLY=Stress dev/crawl                                             # six places, a seed from the clock
TONALITE_STRESS_SEED=7 TONALITE_STRESS_ACTIONS=200 TONALITE_CRAWL_ONLY=Stress/testTimeline dev/crawl
TONALITE_CRAWL_ONLY=Memory dev/crawl
```

## Only what changed

`dev/crawl --changed [BASE]` runs the tests `dev/crawl-map` names for the files changed since BASE (`origin/main` unless given);
`--list` says which, and about how long (docs/TESTING.md, "An everyday change").

## What it is

An XCUITest bundle, `App/TonaliteCrawl`, with its own scheme, `TonaliteCrawl`. XCUITest drives the real app on a
simulator, through the accessibility tree, and `performAccessibilityAudit` checks each screen against Apple's own
rules. Both come with Xcode, so there is nothing to install and no licence to check. Maestro and Appium were the
alternatives: each needs a runtime of its own (a JVM, or Node and WebDriverAgent) and gives less than Xcode's own
audit.

| Test | What it does |
|---|---|
| `Crawl.testCrawl` | The walk below, then `report.json` and `report.md`, even when a step fails. |
| `PhotoAlone` | The photo alone, then back with a tap in the same place; the open group's button hides its sheet and brings it back (the owner's report, 2026-12-07). |
| `OnThePhoto` | Pinch and double-tap zoom; the histogram hidden, shown again and counted; with a DNG among the photos, a ProRAW's tone map on and off (the owner's reports, 2026-12-07). The last is skipped where the simulator can't open the DNG in two minutes: an Intel Mac's never opened a 36-megapixel ProRAW. Export: its button in the sheet's top bar, every choice in sight, one step to the share sheet; and, with `TONALITE_CRAWL_LIBRARY_WRITES=1`, one step into Photos through iOS's question (the owner's report, 2026-12-08). That last one adds a photo to the simulator's library, where the crawl's photos come from, so it runs on a copy: `xcrun simctl clone`, then the test with `-destination id=<copy>`, then `xcrun simctl delete`. |
| `FromAnotherApp` | The share sheet, for real: in the Files app, the first photo (put there by `dev/crawl` under an extension that doesn't match it) is shared to Tonalité, which opens it named for what it holds; Export says it is a shared photo; an edit, back to Home, and the photo opens from Recent with its edit (the owner's ask, 2026-12-08). Skipped like `OnThePhoto`'s DNG where the simulator can't open the photo in two minutes. |
| `SelectionCrawl` | Recent's Select, the first photo ticked, Paste look (the look `LookToolsCrawl` copied): "Applied to 1 of 1.", and within a minute that photo's picture in Recent shows its new look without the photo being opened. Skipped when run alone (nothing in Recent, nothing copied). |
| `GlossaryPage` | The Glossary's first entry opened while WebKit starts, the screen looked at until its page has drawn: no white before it (the owner's report, 2026-12-08: a short bright flash). Before the fix every frame was white for the 6.6 s the page took; after it, none. |
| `OwnerNotes` | The owner's notes from the iPhone (2026-12-08), each as the owner met it: a vertical swipe over the sliders scrolls the sheet and a sideways drag still moves one; fine mode ends at a touch elsewhere and at a second hold; the tone pad's X and Y take typing and Fine narrows the pad; View's split (its line drags) and the camera's rendering beside the edit, for a RAW; View's focus peaking on, off and on again, measured once, and Subject where Vision gives the photo a subject (2026-12-16); a version edited again branches in History; Home opens From Photos and From Files; left-handed on its side puts the tools on the left; Effects → B&W and film turns colour film on and off; black and white's film type, filter, developer and print, and grain, on a RAW. |
| `SeriesCrawl` | Photo mode's HDR and Burst alone (docs/PHOTO-MODE.md, "Brackets and bursts"): the walk's steps for them, two to four minutes, for checking them after a change. It fails on a problem; what the audit found is in the log. |
| `CameraCrawl` | The walk's camera alone (step 2's Video, Takes and Videos): the stand-in take recorded, developed and played in a timeline, a few minutes instead of the walk's hours. It fails on a problem. Run before the tests that want a clip of the camera's with its sound: `TONALITE_CRAWL_ONLY="CameraCrawl LevelCrawl/testAPiecesLevelAndTheMeter"`. Skipped without a stand-in take. |
| `GradeCrawl` | A film's grade as settings (the owner, 2026-12-26), on a library of its own: a clip graded on one frame, then opened on another with its Exposure and its history; the timeline that uses it unchanged; a piece graded there, the page back as it was left, Undo and Redo; cut, each half with a grade of its own. |
| `VideoLibraryCrawl` | Videos laid out as Photos is (the owner, 2026-12-26), on a library of its own holding two copies of the stand-in take: the takes first in Recent and in the Library with a picture of their own, Develop on each tile, the second waiting for the first, the films then in their place; Remove from Recent; a take deleted on its page and by its tile's bin. |
| `BackSwipeCrawl` | Back by a swipe from the left edge in both cameras, on a photo in the editor and on a develop watched, and not by a slow drag, one from the middle, or on a zoomed photo; a tap under the cameras' way back (docs/UX-REVIEW.md, "Watched in use") |
| `LookCrawl` | The look of the photo camera's picture (docs/PHOTO-MODE.md, "The look"): a preset saved in the editor, chosen on the camera, its chips in one row at their longest values; a photo and a burst merged behind the camera open with it, named in History, one Undo from without; Developed, nothing is added |
| `WhereFilesGoCrawl` | Before anything goes to your server, where it goes (the server's S-72), against the stand-in server on a library of its own: the one sheet, from Takes, a take's page, a video's menu and Export on your server, by the day of what goes; another folder once the server is set another way; nothing sent by Cancel; no place listed in Settings or on the pages |
| `LibraryCrawl` | The library on Photos (docs/PHOTO-MODE.md, "The library"): a burst merging behind the camera, then listed, opened and deleted; on a library and a drive of its own, searched, filtered, two chosen and moved to the drive, the drive pulled out and put back with one of them gone; the merges' dark screen. |
| `PhoneTestCrawl` | Settings → Test this phone (docs/PHONE-TEST.md), with the made-up camera: the camera's own run to its end, its photos gone and the lens put back; the drive's, a folder standing in for one that pulls itself out; a step tried over the camera, moved aside, answered, and the next; a question from a plan put in Files; the report with the answers. |
| `ReportCrawl` | Settings → Report a problem (docs/DESIGN.md, "Report a problem"): a report is made; the app stopped on purpose by a trap and by an exception nobody catches, on the main thread and off it, and the next report says so; its shared workers all taken for a while, and the diary has where they stood. |
| `Stress` | The stress test (docs/TESTING.md, "The app's screens"): seeded random touches in each place of the app, on a library of its own, with checks every few of them. `TONALITE_STRESS_SEED`, `TONALITE_STRESS_ACTIONS`, `TONALITE_STRESS_HANG` and `TONALITE_STRESS_MEMORY_MB` are passed on to it. Not part of the walk: `TONALITE_CRAWL_ONLY=Stress`. |
| `Memory` | Each screen opened and closed again and again, the app's footprint read after each closing; growth that doesn't stop fails (`TONALITE_STRESS_ROUNDS`, `TONALITE_STRESS_MB_A_ROUND`). `TONALITE_CRAWL_ONLY=Memory`. |
| `ScreensCrawl` | The screens, sheets and menus the walk and the tests above don't reach, on a library of its own: the import menu's sources, the waiting area, the timeline's settings and History, an export and the exports list, the Videos page's names and menus, Settings' Library with a drive, the camera's settings, Photos' Recent, a clip's page. `TONALITE_CRAWL_ONLY=ScreensCrawl`. |
| `Regress` | The bugs found on the screens, each as the fewest steps that show it; each fails on the app before its fix. `TONALITE_CRAWL_ONLY=Regress`. |
| `Pairing` | With `--server`: a code from the server, the `tonalite://pair` link opened, confirmed; Settings → Your server ready; unpaired, and gone from the server's list. |
| `ServerPanoramasCrawl` | Panoramas on your server (docs/PANORAMA.md, "The same merge on the server"), against the stand-in server with its `panoramas` on, the app on a library of its own and paired by its link. A package in the library's Shots is listed, sent in pieces with its record last, merged there as it arrives and opened in the editor, as a server before S-59 has it; and of a package the server already holds, each way is asked for: the server's own merge given up and asked for again, the one the stand-in hasn't the memory for failing in the server's words with Try again, the larger made and opened. `TONALITE_CRAWL_ONLY=ServerPanoramasCrawl`, no photo needed. Written on Linux; run on the Mac the same day (2026-12-23, the iPhone 17 Pro simulator): both pass, in about a minute each. Two more (2026-12-24, in place of the one for the camera's button for the server; written on Linux, not yet run, nor the first since it changed): a panorama of two frames taken in the stand-in camera, whose screen offers the phone's merge alone, is merged on this phone from the page and sent as its picture with what the merge decided and its record, no frame going nor offered (`testAPanoramaMergedHereFromThePageIsSentFinished`); and of one the phone drew at 0.6 of its frames' size, the frames are offered, sent after, and the larger comes on offer (`testTheFramesOfAPanoramaDrawnSmallerAreSentAfterIt`). |

## The walk

1. **Pages:** Home and Settings, upright and on their side; every choice in Settings, then back as it was; every
   glossary entry.
2. **The camera:** Settings → Camera; the camera button held, then Photo (Three cameras on, the shutter, which on the simulator
   writes a made-up chart, and the shot opened in the editor; a panorama of three frames, merged and opened; then
   HDR and Burst, each lit in the exposure row's third chip, the chart's bracket or burst taken, its merge opened in
   the editor, and the chip put back to Single; HDR lit and a shutter of 30 s chosen, then Burst lit over it: the one
   chosen last puts the other out) and Video; then Videos, the video editor, with
   the take developed in Takes added to the storyline, chosen and played. The
   simulator has no camera, so video mode is a **stand-in camera** (`App/Tonalite/Camera.swift`, simulator builds
   only): it plays a recorded take and Record puts a copy of it where the camera puts a take, its movie named by the
   time, as if just recorded. `dev/crawl` makes that take on the Mac, a made-up scene in the iPhone's RAW frame format
   recorded as the phone records the mosaic (`take-develop synthetic`, then `take-develop mosaic-take`: 48 frames of
   512 × 384, the mosaic as a picture in HEVC Main 10: a Mac's encoders lack HEVC 4:2:2, and the simulator has no
   ProRes decoder; with `--sound aac`, a sound as the phone's microphone gives it, a 1 kHz tone at −12 dBFS: docs/TESTING.md,
   "The stand-in take's sound"), and passes it as `TONALITE_STAND_IN_TAKE`.
   Then Takes: the take listed, opened, and developed on the simulator's GPU, its developed movie shown.
3. **Each photo:** the time to the first picture; every group of the strip and every tab; every slider dragged (the
   other way at the end of its range), back, then double-tapped to its default (scrolling the sheet to reach it); every
   choice, brought up from under the strip first, a value opened for typing submitted as it stands; undo and redo in bursts; the
   histogram and the loupe; the photo alone and back; View; Export (a JPEG, then Add to Photos is not pressed);
   away and back; on its side; back to Home.
4. **After every step:** the app still running (relaunched if not, and counted), no alert left open, and a
   screenshot.

Nothing destructive is pressed: delete, revert, remove, reset, discard, forget, add to Photos, save to Photos, save
the edit, share, free up space, send anyway, and the panel height are skipped by name.

## What it reports

- **Problems:** a step that failed, a control that didn't answer, a control with no name, a slider it couldn't
  reach, a crash. These are bugs until shown otherwise.
- **Accessibility:** the audit's findings per screen: contrast, hit areas, clipped text, missing descriptions,
  traits. Read them against the screenshot. Under iOS 26's materials, the audit misjudges some contrast (light text
  on the frosted sheet) and some clipping (a status line made of several texts), so a finding there is a question,
  not a bug.

## The stand-in server

*Begun 2026-12-15, while the owner was away and the phone with them.* `App/TonaliteCrawl/StandInServer.swift` is a
Tonalité server in miniature, run inside the test process on this machine's loopback (plain HTTP, which a debug build
may pair with): pairing, capabilities with the `library` grant, one root with one folder and two files, a recent
photo, its metadata (a developed sRGB picture), a made-up `rgba16f` proxy and JPEG thumbnail, its edit and history,
and saves. `POST /stand-in/conflict` makes the next save answer a conflict on the exposure, the way the server does
when the same setting was set two ways, so the conflict sheet can be walked. Its device-asset routes (claims, uploads checked by SHA-1, a made-up subject and sky) are walked by
`ServerMasksCrawl` (2026-12-19), which pairs with it by its link. Not yet wired in: the walk through
Photos → From your server, the recent tile, the folders, a photo opened, a slider moved, the conflict and Keep these,
and unpairing, is still to write in `Crawl.swift` (run when `TONALITE_SERVER` is empty), then `dev/crawl` on the
simulator.

Its panorama routes (2026-12-23; `panoramas`, off unless a test asks, so that the other tests' server stays one
older than them) are the server's S-41, S-45 and S-59 in miniature, with the rules the engine's own stand-in keeps
(`Tests/ServerTests/PanoramasTests.swift`): `push/plan`, `push/uploads` and each file's pieces at `Upload-Offset`,
the packages it holds, one package with the ways on offer and the memory free, a way asked for and a way given up.
A package is whole once every file its record names is there, a burst's kept frames waited for only where the plan
listed them, and is then merged the first way; one whose plan lists the picture the phone made is whole with that,
filed at once, and its further ways wait for its frames (`finishedPanoramas`; off, it waits for every file, as a server
before S-59). A merge goes by the clock (`mergeSeconds`: a quarter of it
waiting its turn, the rest merging, then filed), so a test that stops one makes it long first. The ways are the ones
the server's example in this repository names
(`contract/server/capabilities-panoramas.json`), so the stand-in follows the server the phone was written against
whatever that server calls them; the fourth needs more memory than the stand-in says is free, and fails when its
turn comes. A merge filed is a photo like the stand-in's others, and its metadata says where it is whole
(`info.userCrop`). `ServerPanoramasCrawl` walks them on a library of its own (`StandIn.swift`), which begins with no
server: the test pairs by the stand-in's link for its run, and the settings put back at its end hold none of it.
A package it sends is the record the phone's tests keep (`contract/phone/panorama.json`) with a made-up file for
each file it names: nothing in it is a picture.

## Making the app crawlable

The crawler finds controls by what VoiceOver reads and by accessibility identifiers. When adding a control:
- give an icon button a title (`Label("Undo", systemImage: …)`): `TonaliteIconLabelStyle` keeps it as the name;
- give repeated controls an identifier of the form `kind.name`: `group.light`, `tab.curve`, `slider.Exposure`,
  `glossary.3`, `export.start`, `server.pair`;
- keep a button's own modifiers on its label: `.opacity` on the button made it ignore taps (found by the crawler,
  2026-12-07);
- a picture that fills its box and is cut to it (`scaledToFill`, then `clipped`) is cut for the eye only: give the
  picture `.allowsHitTesting(false)` and `.accessibilityHidden(true)`, and the box `.contentShape(Rectangle())`, or
  it takes the touches of what is beside it and widens the frame VoiceOver draws (a panorama's tile in Recent,
  found by `ScreensCrawl`, 2026-12-18).

For a test: a lazy row or grid holds only the cards near the screen, so what a library holds is counted from its
files, not from the row; and a menu held open can be all that the tree shows, the page under it gone until it
closes.

## What it found first (2026-12-07)

- The tools didn't come back after the photo alone: the faint button ignored taps.
- Glossary entries opened blank.
- Icon buttons had no names; the Luminance sliders of Grading's four wheels shared one.
- Export failed for a photo opened from a file.
- Its own bugs: the switch knob of a named toggle taken for a nameless switch; a drag that started on the strip bar
  and scrolled nothing, then one that flung past; sliders visited in the tree's order, so Grading's lower ones were
  scrolled out of the lazy grid before their turn; a slider half under the tabs, whose drag chose a tab; a tap on a button that had stopped being tappable, which ended
  the walk; choices tapped while partly under the strip, or with the keyboard still up, which opened History once
  the strip sat at the right hand's edge; a slider at the top of its range taken for one that didn't move; five seconds for the Glossary's first page, which starts WebKit (6.6 s on this Mac's simulator).
