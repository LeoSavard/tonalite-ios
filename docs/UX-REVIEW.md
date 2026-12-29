# Usability study of the phone (2026-12-25)

The owner asked: "Take the time to also run the usability study and check for style consistency. We also discussed why some
settings should behave differently than the single "one tap to set, one tap to reset" logic we have used before, I would like
you to look at other instances where it could be beneficial to go for the other approach of offering the default option in the
menu as well as the additional options. […] Look at UI and UI consistency, taking the latest panorama UI as the best one we have
and applying its logic to the other interfaces to the extent that it makes them more usable, not just doing it for the sake of
doing it."

The web had two (tonality-editor, docs/UX-REVIEW.md and UX-REVIEW-2.md); this follows the second's questions: what takes many
taps, what is said in more words than needed, what looks or behaves unlike the rest.

**How.** Every screen of the app was looked at as the release's walk photographs it (`dev/crawl`: 172 pictures), and every control
that chooses something was read in the code (`App/Tonalite`, `Packages/TonaliteKit/Sources/Capture`; 28,500 lines). Taps are counted
from the code, from the place a person would start. Nobody was watched using it: Settings → Usage recording (docs/USAGE.md) is
there for that, and the next study should begin from its files.

## What matters most

1. **"Chosen" had four looks**: blue in the editor and the cameras, white in Settings and Export, grey in Merge and the video
   camera's panels, a tick in menus. White is also what the main buttons look like, so a chosen sRGB read as a button to press.
   *Done: the one blue everywhere.*
2. **A second tap did two different things.** On a chip that stays in view it turns the thing off, as it should. In a menu that closes
   on a choice it went back to a default nobody had named. *Done: "Switches and choices", below.*
3. **About 150 explanations ran over 15 words**, one of 150. The web's were cut on 2026-12-17; the phone's never were. *Done: see "Words".*
4. **Takes were named for their folders** ("take-01", "run-20261223-161955-camera"), all alike and with no picture; a clip's name
   cut short in the middle lost its day. *Done: "Dec 23 at 4:19 PM · take 1", with a picture once developed.*
5. **Merge photos asked for everything at once**: 50 words, three switches and 110 more words before the first photo. *Done.*

## What the panorama's screen does, and where else it helps

The panorama's screen is the reference because the owner's tests reshaped it until it stopped being noticed. Its logic, taken apart:

| It | So | Applied to |
|---|---|---|
| says the next step in a few words, by the thumb | there is one thing to read, and it is what to do | Merge photos ("Choose photos that overlap, taken from one place."), the retouch and mask tools' lines |
| keeps the rest behind a glyph | who knows is not slowed, who asks is told | `Hint` and the ⓘ in the editor; photo mode's glyph had it already |
| folds its options behind one chip, two taps deep, which says what is lit | nothing to decide before beginning | Merge photos' Options ("Automatic, smooth tones, cut around moving things") |
| names the lit one in full, the others by their sign | the state is read at a glance | the lenses and mode chips had it; Automatic in the microphone's row now names the one it chose |
| shows pictures of what was taken rather than a count | progress is seen, not read | Takes' pictures, before they are developed too (2026-12-26) |
| gives the picture the whole screen | the photo first | photo and video since this morning (docs/PHOTO-MODE.md, "The screen") |

Left as they are, where it would only have been for its own sake:

- **The editor's tools stay under the photo**, not floating over it: a slider is judged by what it does to the picture behind it.
- **The video camera's eight controls stay in view.** They are changed during a take, one tap each; folded, each would cost two. The
  monitoring view is there for a clean screen.
- **The timeline page** already gives one line of status and icons with names; its tools change with what is chosen.
- **Settings and the camera's settings stay lists**: they are read, seldom used, and iOS's own lists are what people expect there.

## Switches and choices

The rule had been one: tap the chosen option again and it is off, with no Off or None button (the owner, 2026-12-12). Photo mode's
Single, HDR and Burst showed where it stops working ("the logic of pressing again to go back does not apply here", 2026-12-25). Two
kinds of control had been treated as one:

- **A switch** is on or not: an aid over the picture, a tool in the hand. One chip, lit while it is on; a second tap turns it off. There
  is no Off beside it: unlit says it.
- **A choice** is one of several, and one always stands. All of them are in the row or the menu, the resting one first and by its name;
  the lit one, tapped, stays. This matters most where the menu closes on a choice, since nothing then shows that a second tap would do
  anything, and where the control's own label names what stands ("Mode Single", "Shutter auto"): what is named can be chosen.

| Where | Was | Is |
|---|---|---|
| Photo mode: shutter, ISO | Auto first, and the value again was Auto too | Auto first; the lit value stays |
| Photo mode: histogram and waveform | the lit one again | None first |
| Lenses, photo and panorama | 4× tapped again went to 1× | the lit lens stays |
| Video: microphone | the chosen one again was iOS's choice, said nowhere | Automatic first, naming the one it picked |
| Film: Medium | No film first, and the ticked one again was No film too | the ticked one stays |
| Colour stock | the chosen one again was none | None first, as black and white's stocks already had |
| Colour stock: the scene's light | the lit one again was Daylight | the lit one stays; Daylight is in the row |
| A negative, rendered as | neither lit meant colour, and a line said so | Colour first; the line is gone |
| White balance: camera profile | the file's again was the matrix | both are in the row; the lit one stays |
| Your server's videos: tags | the ticked value again | Any first |
| Lens correction, ProRAW tone map | Off and On, two chips for a switch | one chip, lit while on |

**Kept as switches**, looked at and right as they are: zebras, false colour and the waveforms in video (aids, in a panel that stays
open), Depth, Panorama, Auto and Keep frames, Paint and Erase, Heal, Clone and Red eye, On skin, Mirror, Split, Focus peaking, a mask's
Show and Invert, Dye layers. **Hold and Vary** in the panorama's options are a choice of three, one of them unnamed (neither: the camera
follows). They were settled by the owner on the phone on 2026-12-24 and are left; if they ever puzzle, Follow, Hold, Vary would name it.

Colour stock had no None by the owner's word of 2026-12-21, given under the old rule; it is back under the new one.

## Taps

| Task | From | Taps | |
|---|---|---|---|
| Take a photo | Home | 2 | camera, shutter |
| Photo to video, or back | a camera | 1 | was 3: close, hold the camera button, choose |
| HDR or Burst | photo mode | 2 | Mode, HDR |
| The photo just taken, in the editor, and back to the camera | photo mode | 1 and 1 | Back was Home, then the camera again |
| Focus by hand | a camera | 2 | tap, drag |
| The light, at a level | video | 1, 2 | |
| Merge three cameras, a series | photo mode | 1, 0 | a series merges by itself |
| Change the exposure | the editor | 1 | the slider is in view |
| Black and white | the editor | 3 | Effects, Medium, Black & white |
| Blur by depth | the editor | 3, then 2 | Effects, Depth, drag; a group reopens on its last tool |
| Crop to 1:1 | the editor | 3 | Crop, Free, 1:1 |
| Focus peaking | the editor | 2 | View, Focus peaking |
| The next photo | the editor | 1 | where it was opened from a list |
| Export with what was chosen last | the editor | 2 | Export, Export |
| Develop every new take | Home | 4 | Videos, Develop or send all, Develop all, Develop |
| Develop one take | Home | 3 | Videos, Develop on its tile, Develop (4 before 2026-12-26, its settings elsewhere) |
| Change what a take is developed into | a take's tile | 2 | Develop, the size (6 before, through Settings) |
| Merge photos into a panorama | Home | 4 and the picker | Photos, Merge photos into a panorama, From Photos, …, Merge |
| A clip into a timeline | a timeline | 3, then 1 each | +, Import from takes, + on each |

Nothing frequent takes more than three. **Focus peaking** stays in View (the owner, 2026-12-25; the web's study had suggested a button on
the photo). **Develop** is on each take's own tile in Videos since 2026-12-26, when the owner asked for the video library to be as the
photos' is (docs/VIDEO-EDITOR.md, "What it is"): what was recorded is looked for in Recent, not in a page named for how it is stored.

## Words

The web's rule since 2026-12-17: an explanation always on the screen is 15 words or fewer, and the rest is behind an ⓘ. The phone had
222 longer strings; some 80 were errors, questions before something is lost, logs and file formats, which stay whole. Of the rest, 140
were cut to the web's short words where the web has the same line, or moved:

- **What a term means** is the glossary's, behind the ⓘ beside the control or the caption.
- **What no entry says**, but someone may want, is behind the glyph of a `Hint`: a short line, and the rest opens under it.
- **The camera's settings** explain only what is chosen, not every choice there is; the video camera's Tools only the aid that is lit. The
  longest footer had 150 words.
- **Said whole all the same**: what leaves the phone and what is recorded (a server's masks, pairing, Usage recording), errors, and
  what is asked before something is deleted.

**Retouch** keeps its fuller words, a tap away: the owner had found one line too vague (2026-11-19). `StyleTests` holds captions and
hints to 15 words. The web had kept its
long text for the same reason, and takes this form too.


## Style

Held to the guide (tonality-editor, docs/STYLE.md) by a new test, `StyleTests`: corners come from the tokens (22 files had numbers of
their own), no pill stands behind words (5 did), and what is chosen has the one look. Read and found right: type sizes (all from iOS's text
styles but the timeline's small marks), greys and the accent (from the tokens; the raw colours left are the histogram's, the scopes',
the masks' and the overlays' on the photo), touch targets (44 points around a 36-point control).

**What to press is white, what is chosen is blue** (the owner, 2026-12-25). The guide drew a screen's one strong action in the same blue
as what is chosen, and the app drew half of them white (From Photos, New timeline, Export) and half blue (the timeline's +, Grade, Pair).
All are white now, from one style (`ControlButtonStyle`'s primary, `WideButton`), and so are the words and signs in the bars. In Merge
photos the white moves with the next step: From Photos and From Files until two photos are chosen, then Merge. The tick on a
photo chosen in Recent had stayed white; it is blue since 2026-12-27, dark on the blue (white on it is 1.9 to 1), as on the web.

## Watched in use (2026-12-28)

The first files of Usage recording: the owner's own two days, 654 touches, most of them in the cameras. What they showed:

- **Back by the edge.** Seven swipes from the left edge to go back; one was answered, in Settings, where iOS does it. Three on a develop
  watched, two on the video camera and one on the photo in the editor did nothing. *Done: `BackSwipe` (Capture), told from a slider
  moved from its end by its speed (650 points a second and more, against 130 at most). Not while a take records, a photo is taken or
  a panorama is under way, nor on a photo that is zoomed or under a tool.*
- **Back in the cameras stands 45 points higher than on every other screen** (beside the island), and coming from the editor two
  taps in a row fell under it. *Done: the ground around it, to the corner and down to the picture, goes back too (`BackArea`); the button is as it was.*
- **A develop watched dims after 8 seconds**, and was touched every 9, ten times in a row. It read as a screen that goes dark too
  soon; it was not that. *Left at 8 seconds (the owner, 2026-12-28).* A file says what fingers did, not why: ask.
- **A pinch on the camera's picture**, three times, does nothing. *Left so (the owner, 2026-12-28): a lens takes long to open, so one is
  not changed on the fly.*
- **The lens was changed in the camera's Settings** until the lens buttons came, and never since.
- What is iOS's own (its bars' buttons, menus, pickers) has no name in the files: 123 of 418 taps.

## For the next study

Watch one: turn on Usage recording for a week. The questions its files can answer that reading could not: which tools are opened and
left without a change, where fingers land beside a control, how often a second tap follows a first on the same choice, and
whether the words that were cut are looked for behind the ⓘ.
