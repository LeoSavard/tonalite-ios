# Test this phone

Settings, Test this phone. The owner, 2026-12-31: "Is it possible to run a stress test or a guided test on the phone directly instead
of in a simulator?", and then "sifting through those memories and including all the unanswered questions and tests in that test".
The simulator has no camera, and what it cannot show is asked of whoever holds the phone. No web counterpart.

Four parts, in `App/Tonalite/PhoneTest.swift` (the steps), `PhoneTestRun.swift` (the camera's own run), `PhoneTestDrive.swift` (the drive's) and `PhoneTestView.swift`
(the screen); the plan and the answers are `Library/PhoneTest.swift`, plain Swift with tests.

## The camera, by itself

The app opens its real cameras and does what a person does, as fast as a person could: it sets the camera's own choices (the
defaults the screen follows) and calls the shutter's function. Nothing stands in for anything. A card says what is being tried, with
Stop, and lets no touch through. About three minutes, or ten, with the lenses and the modes gone through 24 times.

| What is tried | What is right |
|---|---|
| The camera left 0.05 to 1.6 s after it opens | no camera kept five seconds later (`CameraHandover`): the phone's green light is out |
| Low light at once: just opened, opened again, from video | a photo each time |
| Each lens; two others asked for before the last one (Two lenses at once) | its picture on the screen in 6 s, then moving; the time from the tap to the picture |
| HDR, Burst, Low light, Single with one lens | the camera is not opened again, and the picture moves |
| Photo to video and back | both ready in 10 s; both times |
| Single photos with each lens, depth three in a row, HDR, a burst, low light at 4× | a photo written, and the picture moving after |
| Each lens while the burst merges | as above (what hung the app on 2026-12-30) |
| The print's camera: the whole, then a close-up | open in 10 s, both taken, every frame followed meanwhile (what stopped the app on 2027-01-02) |
| The merges | all ended in five minutes, none failed |
| The memory, cameras closed | under 300 MB more than before |

- **Written before it is tried**: a run the app stopped in says "the app stopped in …" the next time.
- **Its photos are deleted** once they are merged, by the names it wrote down, in the library's folders and nowhere else; those of a run
  the app stopped in, when the page is next opened.
- **The camera's choices are put back**: written in the defaults before the first is changed, put back at the end, or at the app's
  next start.
- **It stops** for a phone at `serious` heat, a battery under 10 % and not charging, under 3 GB free, or the app left.
- No video is recorded: a take may be sent to the person's server by itself.

## The drive, with you

The owner, 2027-01-02: "Add a test to the on-device suite that tests the external drive discovery, failure recovery after disconnecting the
drive whilst its working, and any other relevant tests". With a folder on a drive chosen in Settings, Library. The card asks for the drive
to be pulled out, and back in, and goes on by itself once the app has seen it. About five minutes. It makes up its own photos (four of 200 MB,
three bursts), writes down each file's sum, and deletes them after, on both sides; nobody's own are touched.

| What is tried | What is right |
|---|---|
| Finding the drive | there, its format and room said |
| Writing and reading 1 GB | read back from the drive itself, the same; how fast |
| Photos moved to it, and back | every file the same, its dates kept, gone from the other side, and the library says where it is |
| A burst merged on it | merged, and the library knows |
| Pulled out at rest | noticed; the photos still listed, as away, each with its picture; new ones go to the phone |
| Pulled out while photos move | the move ends within 20 s and says so; every photo is whole on one side at least |
| Pulled out while photos merge | the merges end within 90 s and say so; no frame harmed, no half merge left |
| Plugged back in, after each | found with nothing chosen again; what failed is done again |
| A photo deleted on the drive | the library says it is gone from it, and lets go of it |

It does not record: a take with the drive pulled out of it is a step to try by hand ("The drive pulled out of a take"). In the simulator a folder stands in
for the drive and pulls itself out, which a file already open there does not notice: what iOS does to one, only the phone shows.

## To try, and questions

A step says what to do and opens the camera as it needs it. Its title then stands over every screen, with Done; a finger moves it out
of the way. Done asks what was seen: a choice for each thing asked, and a note. Then the next one, in the same sheet, or enough for
now. A question only asks. Any of them can be passed over, and answered again.

One step (Steadying) has the app take the photos itself while the phone is held: three low light photos with each way iOS may steady
the frames (`photo.steady`). They stay in the library, for they are what is measured.

## The plan

`App/Tonalite/Resources/phone-test.json` is the app's own. Any other `.json` in Files, On My iPhone, Tonalité, Tests, is added to it
when the page opens, so that something is asked with no new build; a step with an id there already takes its place.

```json
{"steps": [{"id": "lens-change", "kind": "try", "title": "Changing lens", "since": "2026-12-31",
            "lines": ["Go through 0.5×, 1×, 4× and the front lens, a few times."],
            "asks": [{"id": "speed", "text": "Is changing lens quick enough?", "choices": ["Yes", "Almost", "Too slow"]}],
            "open": {"screen": "photo", "lens": "main", "mode": "single"}}]}
```

- `kind`: `try`, or `question`. `since`: when it was first asked.
- `open`, if the step is on a camera: `screen` `photo` or `video`; for photo `lens` (`main`, `telephoto`, `ultraWide`, `front`), `mode`
  (`single`, `bracket`, `burst`, `low-light`, `panorama`), `depth`, `horizon`. What is left out stays as it was.
- A line has fifteen words at most (`PhoneTestTests`).
- **What is asked of one person, about their own files or the project, goes in a plan in Files, not in the app's.**

From a Mac, over the cable or Wi-Fi:

```sh
xcrun devicectl device copy to --device <id> --domain-type appDataContainer --domain-identifier com.leosavard.tonalite \
  --source plan-owner.json --destination Documents/Tests/plan-owner.json
```

## The answers

`answers.json`, in the same folder: each step's choices, note, build and time, and the last five runs (the camera's and the drive's) with every thing tried and its
time. The report (Settings, Report a problem) begins with them in words. Nothing is sent by itself.

`PhoneTestCrawl` walks it all in the simulator, with the made-up camera (`-phoneTest.short YES`: fewer things; `-phoneTest.fresh YES`:
nothing answered; `-phoneTest.plan <file>`: a plan more).

## What it has found

- **2027-01-01 and 02, the first runs**, the owner's: five of the camera's own, 24 steps. By day every check passed: 0.35 to 0.40 s for a
  lens, 0.38 for photo to video and back, low light 1.1 s from the camera's opening to the photo, 84 s for six merges. By night, the same
  but for 2.2 s a lens, and once the app stopped: both in docs/PHOTO-MODE.md, "Changing lens or mode". What the answers led to is
  beside each subject there and in docs/PANORAMA.md.
