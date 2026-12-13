# The video editor

The owner's direction (2026-12-13): "Use the web NLE as a base. In the context of the video editor, use the tonality
editor as a colour grading pass." The base is Tonalité NLE's web editor (tonality-nle `crates/nle/web`, and
`crates/nle/src/project.rs` for projects and exports), since the editor part has not landed in tonality-editor yet
(docs/ONE-APP.md).

## What it is

Home → **Videos** (`App/Tonalite/VideoEditor.swift`), the web's page on a phone, in its words:

- **The project**, one at a time, chosen in the menu at the top right, or **New** ("Name of the new project", "New
  edit"). The first is "First edit", as the web makes it.
- **The viewer**: a clip of the footage plays whole; a clip of the storyline plays whole and graded, from its in
  point, so that **Set in** and **Set out** take the playhead. **Earlier**, **Remove** and **Later** move it.
- **Storyline**: the clips in order, its length and "60 fps HLG"; **Play** plays it all, graded; **Export** writes it.
- **Exports**: what was exported, to play or share.
- **Footage**: on the phone, what it developed of its takes (Takes, `developed.mov` and the rest of Capture's
  `MosaicDevelop.filmNames`), the newest first; **+** adds a clip whole to the storyline; **Rescan**.

## Projects

`Cut/Project.swift` (plain Swift, tested on Linux) reads and writes the web's JSON as it is: `id`, `name`, `width`,
`height`, `fps_num`, `fps_den`, `items` (`key`, `in_s`, `out_s`), `updated`, a missing field taking the web's default
(3840 × 2160, 60 fps). The checks before a save or an export are the web's (`validate`). The phone keeps them in
Documents/Projects, which the Files app shows. A clip's key on the phone is its path under Documents; the server's
library keys are its own, so a project moved between the two needs its keys matched (with Takes' sending, later).

The phone adds two fields the server's reader ignores: `grade`, the clip's recipe, and `grade_from`, the still it is
edited on.

## The grade

**Grade** keeps the frame under the playhead, ungraded, as a 10-bit HLG HEIF and opens it in the photo editor, as a
file shared with the app is opened. Whatever is done to that still in the editor is the clip's grade: when the video
editor opens again, each clip takes its still's edit as it now is (the editor's `EditStore`). **Clear the grade**
forgets it.

Each frame of a graded clip goes through the photo editor's own develop, the same kernel an exported photo goes
through (`Export/VideoGrade.swift`: Render's `DevelopKernel`, Develop.metal), in the editor's working space (linear
Rec. 2020, 1 the reference white), developed for an HLG screen's headroom (1000 cd/m² over 203, ITU-R BT.2408), and
written back as HLG. A test on the Mac's GPU exports a grey HLG movie cut in two, the second clip graded a stop
brighter: the first comes out within 3 % of its source, the second twice as bright, and the file is tagged HLG
(`Tests/RenderTests/StorylineTests.swift`).

## Export

`Export/StorylineComposition.swift`: the clips cut by their in and out points one after another, each frame fitted
into the project's frame (letterboxed where the shapes differ) at the project's rate, through the grade, into an HEVC
movie tagged HLG (Rec. 2020), the sound in AAC, as the web's export conforms its clips (`segment_args`). Exports go to
Documents/Exports.

## Open questions for the owner

- **An SDR clip in the HLG storyline.** AVFoundation converts a clip that isn't HLG into the storyline's HLG before
  the grade sees it: an SDR clip's white stays where it was and its mid-grey comes out darker (about its level to the
  power 1.2, HLG's system gamma). The web places SDR white at 203 cd/m² by libplacebo. Which is right is a tone call,
  by eye. The phone's own footage is HLG and passes unconverted.
- **The grade's still.** One still a clip, the frame under the playhead when Grade was pressed. A grade that changes
  along a clip, or one grade for several clips, is to decide.

## Next

- The photo editor's tools that read the whole frame (Highlights by region, a developer's adjacency) run on each
  video frame as on a photo; their cost a frame on the iPhone is to measure.
- Trimming on the storyline by dragging, as the web's next steps have it.
- The footage from the Photos library, beside the takes.
