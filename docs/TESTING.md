# Testing

*Tonalité for iPhone. Asked for by the owner, 2026-12-17: "Build a crawler, a stress test and a regression test for
the app. The goal is to break it before a user does and fix the bugs they uncover."*

Before every push:

```sh
dev/regress            # everything below for the engine; PASSED or FAILED with each failing test's name
dev/regress --linux    # and the engine's tests as the Beelink runs them (Docker or Podman, the official Swift image)
```

It exits with 1 on any failure and keeps each step's whole log in `~/.cache/tonalite-regress/<time>/`
(`TONALITE_REGRESS_OUT`). There is no list of failures known in advance: a test that fails is fixed, or the push
waits. A bug found is cut down to the fewest steps that show it, written as a test that fails, fixed in the engine,
and the test kept.

## The engine

What `dev/regress` runs, in order:

| Step | What | Where it is |
|---|---|---|
| The engine's tests | `dev/test`: every module's tests. On a Mac with Xcode, all of them; on Linux, the plain-Swift modules (docs/CI.md). | `Packages/TonaliteKit/Tests` |
| The fuzz's soak | The timeline's fuzz for longer: 12 seeds from 20261218, 400 changes each, once from an empty timeline and once from a crowded one (`TONALITE_REGRESS_SOAK="<first seed> <changes> <seeds>"`). | `Tests/FuzzTests` |
| The memory check | On a Mac with Xcode, alone in its process. | `Tests/RenderTests/CompositionStressTests.swift`, `CompositionMemory` |

### The fuzz of the timeline

`Sources/TimelineFuzz` is the timeline's page without its screen: every change a person can make to a timeline is a
value (`TimelineOp`: a clip added, a cut and what its bubble was told, a trim, a move, a speed, a fade, a sound
separated or brought back, overlays and titles added, moved, trimmed and removed, a clip moved between the storyline
and the lanes, the box's moves and removals, the settings), applied as the page applies it. A seed gives a sequence
of them (`TimelineGenerator`, on SplitMix64, the same on every machine), which mostly asks for what a person would
and sometimes for what the page must refuse (a time before 0, a lane past the last, a speed of 0).

After every change the timeline must keep every rule written at the top of `TimelineInvariants.swift`, each with a
name: of the timeline as it stands (no piece empty or backwards, cuts inside their clips, fades within their pieces,
no two overlays over one another on a lane, lanes closed up and within -16 to 16, a sound apart's owner, the length,
the file read back equal to itself) and of the change (a cut's two ends, its fades as chosen and its sounds cut with
it; bringing a sound back takes that clip's and no other's; a trim moves only the edge dragged; the box's pieces
move together). History must have words for the change, the right ones (`Fuzz.words` in the tests), and a timeline
sent to your server's form and read back must be the timeline.

- Every run (`Tests/FuzzTests/TimelineFuzzTests.swift`): seeds 1 to 24, 250 changes each from an empty timeline, and
  seeds 101 to 112 from a crowded one (`TimelineGenerator.crowded`: every lane of both sides taken, which a run from
  nothing seldom reaches). A few seconds. Plain Swift: the Beelink runs it too.
- A soak: `TONALITE_FUZZ_SEED=<first seed> TONALITE_FUZZ_STEPS=<changes a seed> TONALITE_FUZZ_RUNS=<seeds>
  TONALITE_FUZZ_START=<empty|crowded|both> dev/test -only-testing:FuzzTests`. Without a seed it takes the clock's and
  prints it. Thirty seeds of 2000 changes from both starts take about ten minutes on the Intel Mac.

**A failure, and how to see it again.** A failure prints its seed, the change it broke on, the rule's name and what
was wrong, then the fewest changes found that still break that rule (delta debugging: the run is cut down by taking
changes out while the rule still breaks), written as Swift to paste into a test, and a line to run it again:

```
timeline fuzz, seed 20261220, 2000 changes: words at change 1505 …
the fewest changes that still break it (4):
  .addOverlay(kind: .picture, key: "0f3a9c5e7b1d", at: 650.94, lane: -17),
  …
again: TONALITE_FUZZ_SEED=20261220 TONALITE_FUZZ_STEPS=2000 TONALITE_FUZZ_START=empty dev/test -only-testing:FuzzTests
```

The same seed gives the same changes on any machine, until the generator itself is changed (a new kind of change, or
a new draw in an old one, moves every seed's sequence: the changes printed are what to keep, in a test, not the
seed). `TONALITE_FUZZ_TRACE=1` prints each change before it is made, for a run that stops the process. The test to
keep is the few changes applied to a timeline and what must be true after, in `Tests/CutTests/TimelineRulesTests.swift`
beside the others, with the seed in its comment.

### The stress test of composing and exporting

`Tests/RenderTests/CompositionStressTests.swift`, on Apple platforms: timelines from the same generator, made into
what AVFoundation plays and exports (`StorylineComposition.make`) from a small library of movies and pictures the
test writes itself (a clip of two frames, one without sound, one whose sound stops before its picture and one
whose sound goes on after it), and read back against the timeline:

- the composition is as long as the timeline, to a tick of its clock (1/600 s);
- its stretches run from the start to the end with nothing between them, and each shows the pieces the timeline has
  there and no other, in their order (lanes under the storyline, the storyline, lanes over it), each from where the
  timeline has it to a tick, from the right second of the right file at its speed (its last frame, where its
  picture has ended and its sound goes on);
- every sound is where the timeline has it, from the right second of its file, and nothing else is heard; its level
  through its fades is the timeline's (`Project.faded`);
- the mix's ramps are in order and none is over another (`MixRamps`: AVFoundation stops the app over one that is);
- a few frames are drawn through the grading compositor, and a timeline of six seconds or less is exported and the
  movie's length, frame and sound checked. The frames are small (256 on the long side: the test is of what is laid
  where, not of pixels), and a frame under 144 on its short side is not exported (HEVC refuses 128 × 72 on the Intel
  Mac).

Every run composes seeds 1 to 24 (120 changes each, composed every sixth change) and six seeds from a crowded
timeline, then the worst cases on purpose: one frame (and one a third of a tick long), two hundred clips cut at no
tick, clips on all thirty-three lanes at once, 4× then ¼×, fades that cover their whole piece, an overlay past the
storyline's end, a clip whose sound outlasts its picture, pictures only, titles only, a sound apart whose clip was
removed.

A failure prints the seed, the rule and the fewest changes that still break it, as the fuzz does, and its line:
`TONALITE_FUZZ_SEED=<seed> TONALITE_FUZZ_STEPS=<changes> dev/test -only-testing:RenderTests/CompositionStress`.

### The memory check

`CompositionMemory`, in the same file, runs only with `TONALITE_MEMORY=1` and alone
(`TONALITE_MEMORY=1 dev/test -only-testing:RenderTests/CompositionMemory`; `dev/regress` does): the number it reads
is the whole process's, and the other tests' memory would be counted with its own. It prints what it measured.

- A crowded timeline composed, a frame drawn and all of it let go, 120 times: after the first 20 the process is no
  larger (less than 0.3 MB a round).
- The grader's textures: eight graded layers, then one for a while, and the seven no longer shown have given theirs
  back.
- A graded timeline of three layers exported at 1280 × 720: the process is no larger at the end than a quarter of
  the way in.

It says whether memory comes back, on a Mac. It does not say how much an iPhone has, nor how many clips an iPhone
decodes at once: thirty-three lanes of clips compose and export on a Mac, and that many decoders on a phone are
untested. Memory is judged on the phone (docs/VIDEO-EDITOR.md).

## The app's screens

The crawler: docs/CRAWL.md.
