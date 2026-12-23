# Timelines on your server: export there, and one timeline on every device

*Scoped 2026-12-16 at the owner's ask: "the phone does not send a timeline to the server for rendering. That would be
a very good addition to the project in my opinion, this and sharing timelines across devices. This probably needs the
phone's full resolution videos to all be synched to the server, so scope it." Nothing here is built. The owner's
calls are under "The owner's calls" (decided the same day); the server's answers to five questions under "What the server says".*

## What there is to work with

| Piece | Server (tonality-editor, `video-prores-raw`) | Phone (this app) |
|---|---|---|
| A clip's key | SHA-1 of its size and its first and last 4 MiB (`crates/video/src/media.rs` `key`): content, not path; a moved file keeps its key | A path under Documents (`Takes/<run>/<take>/developed.mov`, `Videos/<name>.mov`), or `Server/<key>.mp4` for a server clip opened on its preview |
| Full-size footage | The videos folder ("Videos"); a take arrives by resumable footage uploads (`/api/device/footage/uploads`); the server develops its own film of a take from its mosaic (`…/video/takes/develop`, full or half size, AV1 or HEVC) | Takes' Send: the take's mosaic and its sidecars, in the background, by the person's network rules (Wi-Fi, charger), with the space left shown. **Never the phone's own develop** (`developed.mov`): the mosaic is the full-resolution original, and the server makes its film from it |
| Videos from Photos or Files | With Immich, handed to the person's Immich (`footage.inImmich`); else filed in `<day>/imported/` | Copied into `Documents/Videos`; sent on demand as take `imported` (step 3, built) |
| Timelines | Versioned documents with merging: `PUT` with `If-Match` (a save from a version since moved past is merged, or kept apart with its conflict), history, restore, named versions; under the device prefix with the library grant (`/api/device/library/video/timelines…`) | `Documents/Projects`, one JSON each, the same format (Cut's `Project`, with the phone's `grade`, `grade_from`, and the sounds apart agreed today) |
| Export | `POST /api/device/video/timelines/export` `{project, edits, codec}`: the whole project, each clip's edit, AV1 or HEVC, sounds apart rendered; `404` for a clip it hasn't got | `StorylineComposition` on the phone; the server's route never called |
| A clip's edit | `GET/PUT …/library/video/clips/{key}/edit` | `ClipEditStore`, by the phone's key; translated both ways for your server's clips (`ServerClipDocument`) |
| Opening a clip the device hasn't got | Proxies, `POST …/clips/{key}/proxy` then `proxy.mp4` | Built for your server's clips (ServerVideos.swift): downloaded into Caches and edited there |

**A take's clip is matched by its take, not its content.** The phone's `developed.mov` and the server's film of the
same take are two develops of one mosaic (the same kernels since the phone's come from tonality-editor, within the
parity bounds), with different bytes and different keys. A timeline item on a take's film means "this take, at this
size": on the server, the server's film of it (`GET …/clips?day&take` gives its key; a develop there first where it
has none); on the phone, its own film of the take, or the server's brought back (`developed-server.mov`). Videos
from Photos and Files are matched by content (their key), since they are the same file on both.

The two pieces that make the rest simple:

- **The key is the content.** The phone can compute the server's key of any file it holds, with the same 8 MiB read,
  in plain Swift, and know without asking whether a clip is the same film as one on the server. A clip sent once is
  never sent again, under any name.
- **The server already versions and merges timelines.** One person on two devices needs no new server rule: each
  save names the version it was made from, and the server merges.

## What each feature needs

### 1. Export on your server

1. **Keys.** For each clip of the timeline: a video from Photos or Files, its key computed on the phone (`ClipKey`);
   a take's film, the server's film of that take at that size (`GET …/clips?day&take`).
2. **Is it there?** A video: `GET …/library/video/clips/{key}`, 200 there, 404 to send. A take: its mosaic sent
   (Takes' marks) and the server's film of it at the item's size; a take sent but not developed there is developed
   there first (a job, as the clip page's "develop it there first").
3. **Send what's missing.** A take's mosaic as Takes' Send already sends it; a video from Photos or Files by the same
   resumable uploads, to its place (the owner's call 2). The page says what will be sent and how much (`2 takes,
   3.1 GB; 1.1 GB left on your server`), the send follows the person's network rules, and Export on your server waits
   for it.
4. **The project, in the server's terms.** Items and sounds keyed by server keys; each item's `grade` translated
   into `EditParams` (the phone's `EditRecipe` translation, as a render's); each clip's `ClipEdit` as a render's
   `edit`; a steadying only where the server has `video-steady`; `grade_from` left out (the phone's still).
5. **Export.** `POST …/video/timelines/export` (or by the timeline's id, if the server adds it, question 3), the job
   followed as a render's (`ServerJobs`, its progress on the page), the film downloaded into the timeline's Exports
   when done, even with the app closed (the background session renders already use).
6. **Where it shows.** Export becomes a menu: On this iPhone, On your server (where `video.timelines` is offered and
   the library grant is given). The same sizes and codecs as the timeline's settings, where the server has them
   (AV1, or HEVC with `video-formats`).

Server work: none needed for a first version (questions 1–3 may add small routes).

### 2. One timeline on every device

1. **A timeline lives on the server once shared.** Its items and sounds are keyed by server keys, so it means the same
   on every device. A device opens each clip from its own file where it holds one with that key, else from the
   server's preview (built). A browser opens it on the web's timeline page; another phone in its Videos.
2. **Sharing a phone timeline** is step 1's keys and sends, then `POST …/timelines` and `PUT` with the phone's
   version, kept beside the local copy (`ProjectStore` gains the server's id and `head`).
3. **Saving.** Each change saved as now, and sent with `If-Match: <head>` and the editing session
   (`X-Tonality-Session`), so a run of trims is one version. `merged` answers are applied to the open timeline;
   a `conflict` is shown per setting as the photo editor's `ConflictSheet` shows an edit's (question 5).
4. **Seeing the other side's changes.** On opening a timeline and on coming back to the app, `GET` it and apply a
   newer `head`. Live updates while both are open come with SYNC.md's stream (its step 4), not here.
5. **Versions.** The server's history in the timeline's ⋯ menu: list, restore, name, as History does for a photo.
6. **Clip edits.** A shared timeline's clips keep their edit on the server (`PUT …/clips/{key}/edit`), so a grade,
   a level, a steadying made on the phone shows in the browser and the other way; the phone's local edit of a sent
   clip moves there once.
7. **Videos the phone hasn't got.** Opened on their previews (built), edited there; an export on the phone of a
   timeline with previews in it says so (the export is of previews) and offers the server's export instead.

Server work: none for the first steps, if the answers to the questions hold; later, the stream (SYNC.md step 4).

### What "all the phone's full-resolution videos synced" means, and whether it is needed

Two ways, and the first is enough for both features:

| | **On demand** (proposed) | **Everything, always** |
|---|---|---|
| What goes | The clips of a timeline exported on the server or shared, when that is asked | Every take developed and every video brought in, as it arrives |
| When | When asked, following the network rules; a shared timeline's new clips as they are added | In the background, as Takes' "send automatically" does for takes today |
| Space on the server | What the timelines use | Everything the phone records |
| Phone space | Free up space after (Takes' rule: only what is on both) | The same, for everything |
| Built on | Takes' Send, extended to any clip | The same, plus a rule for imported videos |

Rough sizes, at the app's own rates: an open-gate film developed on the phone about 570 MB a minute (HEVC, 10-bit,
60 fps); 4K at 60 fps about 375 MB a minute; an iPhone video from Photos 375–750 MB a minute (HEVC) or several GB
a minute (ProRes). A take's mosaic, which Send also sends, is larger still. On home Wi-Fi to a server on the same
network a gigabyte is about a minute; through the internet, what the home's upload allows.

## Steps

| # | Step | Done when |
|---|---|---|
| 1 | **Keys.** `ClipKey` in `Server`, plain Swift, equal to `media.rs` `key` (SHA-1 written for Linux, CryptoKit on Apple); each clip's key kept beside it | the server's own keys of three films match the phone's, tested on Linux and the Mac |
| 2 | **What's on the server.** A timeline's clips checked by key, the page saying which are there and what remains to send | a timeline of sent takes reads "on your server"; one with a video from Photos says what to send |
| 3 | **Sending any clip.** Takes' Send for a single film; a video from Photos or Files sent by the server's path; with Immich, its SHA-1 checked first and films handed to Immich's upload library by the server ("Immich, and a server without it") | a video from Photos that Immich backed up is found without sending; one it hasn't is sent once and the Immich app doesn't send it again (*built 2026-12-16 for videos from Photos and Files*: `ImportedFootage.swift`, Server's `ImportedQueue` and `ServerClient.sendFootage`, the take queue's per-file upload factored out; take `imported` under the movie's day, its name cleaned; with `footage.inImmich` its whole SHA-1 checked first (`footage/immich/check`), nothing sent when Immich has it, else the server's hand-over followed to `sent`; without, the day's listing checked. Export on your server's `.video` clip reads "Send it to your server", then "Being sent… 40 %"; a shared timeline's missing video goes on its own by the network rules; Free up space once on the server, the clip then on the server's preview in each timeline. Tested against a stand-in of both modes; on the owner's server, read only: the mode is off there (`inImmich` false, the check `404`), nothing sent. Not yet: Immich's app not sending it again is the server's and Immich's, unchecked) |
| 4 | **Export on your server.** The menu, the project translated, the job, the film back in Exports | the owner's timeline exported on the server plays like the phone's export (the grade within the parity bounds), sounds apart in place (*built 2026-12-16, steps 2 and 4 for takes and your server's clips*: Export → On your server, `TimelineOnServer.swift`, `ServerTimeline`; checked by hand against the owner's server, a 3 s timeline of one of its clips with a sound apart exported in 48 s, 4K HEVC with its sound) |
| 5 | **Shared timelines.** Every timeline on the server; saves with `If-Match`, merges applied, conflicts per setting, refresh on open and return; clips by key, previews where the device hasn't the file; a missing clip says which device holds it and what to tap there, and that device sends it | a cut made on the phone opens in the browser, trimmed there, and the phone shows the trim when it comes back; a clip only on the phone reads "On Léo's iPhone" in the browser (*built 2026-12-16*: `TimelineSync.swift`, Server's `ServerTimelines`/`ServerTimeline.local`/`shared`, Cut's `Source`; checked against the owner's server by `TimelineSyncCrawl` in two steps: a timeline made on the simulator with a clip the server hasn't got, saved there with its `from` and listed as missing; renamed on the server from its version as another device would; the rename came to the phone, and its delete there deleted it on the server. Per-item merging and live updates came after, below, "Ids, the event stream, export by id"; videos from Photos and Files are sent by step 3, a missing one queued on the iPhone that holds it) |
| 6 | **Versions, clip edits, Free up space.** The history in the menu; clip edits kept on the server; Free up space for clips on both | a grade made on the phone shows in the browser's export; a clip freed on the phone opens from its preview |
| 7 | **Live** (SYNC.md step 4, both sides) | a trim in the browser shows on the open phone within seconds (*the phone's side built 2026-12-16*: the event stream, below; the stream checked to connect and say `ready` against the owner's server, the trim from a browser not yet tried by hand) |

Steps 1–4 are the export, steps 1–3 and 5–6 the sharing; step 7 is later. Each is a pull request here; steps 3 and 7
may need the server's.

## What the server says

*Answered by the server session the same day, from tonality-editor `video-prores-raw` as it is. Nothing built.*

- **The key.** SHA-1 over the size as a little-endian `u64`, then the first `min(4 MiB, size)` bytes, then, when the
  size is over 4 MiB, the bytes from `max(size − 4 MiB, 4 MiB)` to the end (head and tail never overlap); lowercase
  hex. Matched exactly, a film's key is known with no lookup.
- **A film sent is not known to the library at once.** A filed upload counts toward the footage allowance but the
  video library learns of it only when its folder is listed, a scan reaches it, its take is developed, or
  `GET /api/device/video/clips?day&take` reads the take. Until then `…/library/video/clips/{key}` answers 404. *The
  server will read a filed film into the library at once, in the background, if the scope is taken.* Until it does,
  step 2 asks `clips?day&take` for a take the phone sent.
- **Videos from Photos or Files.** They could go as takes (`imported/IMG_1234.MOV`, under their day; counted in the
  allowance). But on the owner's server the videos folder is the one Immich's external library scans, so each would
  also become an Immich asset, and a video from Photos is likely in Immich already through its iPhone backup, into its
  upload library, which the video library doesn't see: duplicated on disk and in Immich. The owner's answer of
  2026-12-15 points to uploading through Immich instead: the server sends it with the person's own Immich key, Immich
  deduplicates by checksum, and the server reads Immich's upload library as a folder of films. *A design choice for
  the owner: through Immich, a folder of their own, or as takes.*
- **Export of a saved timeline by its id.** Worth it and cheap: `POST /api/device/library/video/timelines/{id}/export
  {codec}`, the web's export of the saved timeline, the job polled at `/api/device/video/jobs/{id}`. *Added with the
  rest if the scope is taken.* Until then the phone sends the whole project.
- **`grade_from`.** The server drops it today (its `Item` has no such field). The server proposes keeping unknown
  fields of a timeline and its items as they came, so phone-only fields survive a round trip, other devices ignoring
  them. *The phone wants that*: its `grade_from` (the still a grade follows) would then come back to the phone that
  made it.
- **A conflicting save.** `forked: true` with `conflict {base, theirs, yours, settings: [{path, base, theirs,
  yours}]}`; the paths are the timeline's settings, grouped: `name`; `size` (`{width, height}`); `rate` (`{fps_num,
  fps_den}`); `items` (the whole storyline); `audio` (all the sounds apart); any other top-level key by its name;
  `null` for unset. A clean merge answers `merged {node, from: [theirs, yours]}`. A base the server no longer holds
  answers `412 {timeline, head}`. Saves send `If-Match: "<head>"` and `X-Tonality-Session: <id>`.

So a conflict on a timeline is coarse: the whole storyline is one setting, so two devices both trimming clips clash
rather than merge. For one person on two devices, that is rare (one device at a time); a finer merge (by item) is
SYNC.md's later operation log.

**Server work the scope would bring:** the film read into the library on arrival; the export by id; unknown fields
kept; and, if the owner chooses it, imported videos through Immich. Each is small by the server's account.

## Ids, the event stream, export by id (built 2026-12-16)

The server's next answers (tonality-editor `video-prores-raw`: docs/VIDEO.md "A timeline's history", "Item ids",
"Merging by id", "Develop before export"; docs/DEVICES.md "The event stream"), and the phone's side of each:

- **Item ids.** Each item and sound apart has an `id` (Cut's `Project.Item.id`, `Project.Sound.id`): a lowercase UUID
  made with it, kept through every edit, the second half of a cut and a sound separated each a new one; one read is
  kept as it came (1 to 64 bytes), and a timeline saved before ids is given them once, in its file. `ServerTimeline`
  carries them both ways and keeps another device's own fields of an item or sound by its id; a save's answer whose
  ids differ from those sent is taken here.
- **Clashes by path.** The server now merges item by item, so a clash is `items/<id>/<field>`, `audio/<id>/<field>`,
  `items/<id>` (removed on one side) or `items/order`, besides the settings as before. The conflict sheet names each by
  this iPhone's storyline ("The in point of clip 2", "Sound 1's start", "Clip 3, removed on one side", "The order of the
  storyline"), and `TimelineSync.resolve` puts the other side's chosen values into the version it saves
  (Server's `ServerTimelineState.Conflict.name` and `choose`, tested on Linux).
- **The event stream.** `GET /api/device/library/events` (Server's `ServerEvents.swift`: Server-Sent Events over
  URLSession's bytes, parsed as the HTML standard says, resumed by `Last-Event-ID` and `?since`), named in the
  capabilities as `events`. `TimelineSync` opens it while the app is in front and sync is on, closes it in the
  background, opens it again after 1, 2, 4… up to 60 seconds, and keeps the last id heard. A `timeline` event whose
  `head` and `updated` are what the link holds is its own save (or one seen); another pulls the linked timeline, brings
  in a new one, or deletes it here (`deleted`, unless changed here since: then sent again); one heard while a save of
  it is on its way waits for that save's answer. `reset` lists everything again (`syncAll`). The same stream carries
  photos' `edit` events (the server's S-42), handed to the editor (docs/SYNC.md, section 3), so it is open with the
  library grant alone. Checked against the
  owner's server: the capabilities name the stream, it connects with the device's token and says `ready` with its id,
  and picking up from that id brings nothing and no reset.
- **Export by id.** A timeline linked and with nothing waiting to be sent goes by its id
  (`POST …/library/video/timelines/{id}/export`); `GET`'s `pending` names the clips whose takes the server has but
  hasn't developed: each reads "Your server develops its take first, then exports." and doesn't hold the export back;
  the job's first stage is `develop`. The body export stays for a timeline not linked or changed since. **One limit:**
  the export by id takes each clip's edit as the server holds it, and the phone's edits of its own clips (a grade, a
  level, a steadying) aren't on the server until step 6; so a timeline with such an edit is sent whole, as before,
  where a pending take still needs "Develop on your server" first. The server could take the phone's `edits` in the
  export by id's body to lift this.

## The owner's calls

*Decided 2026-12-16.*

1. **On demand.** A timeline's full-size clips are sent when it is exported on the server or shared, not everything
   as it arrives.
2. **Through Immich on the owner's server, with a path for a server without it** (below, "Immich, and a server
   without it"). A take, with its mosaic and sidecars, still goes by the server's own path; Immich should know its
   films were uploaded, so its iPhone app doesn't send them a second time.
3. **Every timeline shared.** Where a clip of a shared timeline isn't on the server yet, the device showing it says
   how to get it there: which device holds it and what to tap there.
4. **Free up space** for a clip on both, as Takes does for takes.

## Immich, and a server without it

**What Immich checks** (its source, `main`, read 2026-12-16): the iPhone app asks
`POST /api/assets/bulk-upload-check` with each file's SHA-1, and the server rejects as a duplicate any asset of the
same person with that checksum (`AssetRepository.getByChecksums`: owner and checksum, any library). But an asset found
by an **external library**'s scan of a folder stores the SHA-1 of its *path* (`checksum: sha1("path:" + path)`,
`sha1Path`, in `LibraryService`), not of its content. So a film the server files into the videos folder, which
Immich's external library scans on the owner's server, is **not** recognised: if the same film is also in the
iPhone's Photos (saved there from the app), Immich's app uploads it again, and Immich shows it twice. A file sent into
Immich's *upload* library through its API (`POST /api/assets`, the person's own key) stores its content's SHA-1 and is
recognised, either way round.

**What goes where:**

| What | With Immich (the owner's server) | Without Immich |
|---|---|---|
| A take's mosaic, sidecars, logs | The server's footage path into the videos folder, as now | The same |
| A take's films | **Never sent from the phone**: the server develops its own from the mosaic. With Immich, the server's films of a take are **handed to Immich's upload library by the server** (`POST /api/assets` with the person's key) instead of written into the take's folder; the take records each film by its key, and the video library reads Immich's upload library as a folder of films. One copy on disk, known to Immich by its content | Into the take's folder, as now |
| A take's film the person saves to Photos | The phone saves the server's film of the take when it has it back (`developed-server.mov`): the Immich app then finds it by its SHA-1 and doesn't send it. A phone develop saved before the server's is a different film (other bytes), which Immich keeps as its own | The phone's own, as now |
| A video brought in from Photos or Files | The phone sends its SHA-1 first; if Immich has it (its iPhone backup), nothing is sent and the server reads Immich's copy; else it goes by the server's path into Immich's upload library, as a film | The videos folder, under its day, in `imported/` |
| Films the server develops or renders | The take's folder, or the server's cache, as now (they never pass through the iPhone's Photos) | The same |

So a take never reaches Immich through its iPhone app unless the person saves one of its films to Photos, and then
the film saved is the one the server already handed to Immich. The take's mosaic, sidecars and logs go only by the
server's path, which Immich's app never sees (they are in the app's own files, not in Photos).

For a video from Photos or Files the phone computes both keys: the video library's sampled key (step 1) and the whole
file's SHA-1 for Immich (a second read, about a second a gigabyte on an iPhone 17 Pro, in the background before the
send). Films the server developed before Immich was set up stay where they are.

**Server work:** films handed to Immich's upload library from the footage path; a check of a SHA-1 against Immich for
the phone (`bulk-upload-check` with the person's key, behind the device prefix); Immich's upload library read as a
folder of films; the take's listing (`footage/take`) counting a film kept in Immich as on the server.

## Shared timelines and clips not on the server yet

Every timeline is shared (call 3). A clip of it a device can't play (not on the server, not on that device) shows on
the timeline with its name and where it is: each item keeps, as a field the server keeps without reading (the
server's answer 4), the device that brought it in and its name there (`"from": {"device": "Léo's iPhone",
"name": "IMG_1234.MOV"}`). The page says, per clip: *On Léo's iPhone: open Tonalité there; it sends it when it's on
Wi-Fi* (or *tap Send there now*); a clip from Photos that Immich already backed up needs nothing (the server finds it
by its SHA-1). On the device that holds it, a shared timeline's missing clips join the send queue on their own,
following the network rules.
