# Edits and timelines between the phone and the server

*An investigation (2026-12-14), asked for by the owner: "the more deeply integrated the two projects become, the
more I want the two to communicate edits and timelines freely. Investigate a space-efficient and flexible system to
enable near real-time updates between the two." Nothing here is built. The owner's calls are at the end.*

## What there is to work with

The two projects already agree on more than it looks. The pieces below exist; the design that follows reuses them.

| Piece | Server (tonality-editor, modules `devices` and `video`) | Phone (this app) |
|---|---|---|
| The edit | `EditParams` JSON, versioned by `processVersion`; unknown fields kept | `EditRecipe`, translated field for field (`Server/EditTranslation.swift`); unknown fields carried through |
| A photo's history | A tree in the sidecar (`crates/xmp/src/history.rs`): the root holds the whole edit, every other node only the fields that differ from its parent (`delta`) and the ones it clears; at most 300 nodes; a checkpoint folds later checkpoints of the same editing session; virtual copies are further heads in the same tree | A tree in `EditStore` (one JSON file per photo, `History/History.swift`): the same kinds, the same 300-node limit and session folding, but every node holds the whole recipe |
| Saving | `PUT /api/assets/{key}/edit` with `{edit, base, checkpoint, session}`: a save from a node that is no longer the head **forks instead of failing**; the ETag of an edit is a hash of its content | A draft half a second after a change, a checkpoint four seconds after a gesture, a save when the screen is left; Photos gets the recipe as adjustment data on save |
| Timelines | `/api/video/timelines`: one JSON each, `PUT` whole, `updated` set by the server, no version check | `Documents/Projects`: the same JSON, with `grade` and `grade_from` added (`Cut/Project.swift`) |
| Keys | A photo by its SHA-1; a take by its size and its first and last 4 MiB; a timeline by its id | The same |
| Live updates | `text/event-stream` for an export's progress; nothing else | Jobs polled every two seconds (`ServerJobs`); nothing else |
| Reaching the server | HTTPS behind the owner's login proxy; `/api/device/` passes with the device token | A background `URLSession` for transfers; no push (the server holds no APNs key, DEVICES.md) |
| Phone photos on the server | Helper mode: uploads under the cache, no folder, **no sidecar**; library mode (planned): the phone edits a photo in the server's folders with `If-Match` | The owner's open call on where photo mode's shots go (PARITY.md) |

Two facts shape the design. **An edit's history is already a tree of small deltas on the server, and a fork is the
only "conflict" it knows**: two devices saving from the same version make two branches, nothing is lost, the person
picks. **The phone holds the same tree with whole recipes**, so the wire form and the compact form are the server's
node, and the phone's part is to speak it.

## What "near real-time, both ways" needs

- A change made on either side shows on the other within seconds while both are up; a change made offline shows
  when the phone comes back, in the order it was made.
- No edit is ever overwritten: a save from a stale version is a branch, as the server does today.
- No image data moves for an edit: each side renders from its own decode (the phone's `CIRAWFilter`, the server's
  worker) and already agrees within the parity bounds.
- Small at rest and on the wire: a step of editing costs bytes, not kilobytes; a photo's whole history fits in a
  single small request.
- Flexible: a field one side doesn't know passes through; a node from a newer editor is kept and shown as "missing
  fields", never rendered as something else; a new kind of thing (a timeline, a preset) rides the same channel.
- The phone sleeps. Whatever streams must resume from where it stopped, and a long absence must cost one request.

## The design: a journal of commits, synced like git, delivered over one stream

### 1. The unit is the server's history node

A commit is `{ id, parent, delta, cleared, kind, session, created, label }`, the server's `Node`, with the edit as
the fields that differ from the parent. A node is about a hundred bytes (one slider moved) to a few hundred (a
curve), against about a kilobyte and a half for a whole recipe. The phone adopts it:

- `EditStore` keeps deltas too, with the head's whole recipe cached beside them so opening a photo costs no fold. A
  `delta(parent, child)` and `apply(parent, delta, cleared)` pair in plain Swift, equal to `history.rs`'s (arrays and
  scalars replaced whole, objects recursed, a field at its default removed), with the server's cases as tests on
  Linux.
- The translation already maps `EditRecipe` to `EditParams`; a delta is a delta of the translated form, so the wire
  carries the server's dotted paths (`tone.exposure`, `mixer.orange.saturation`) and the server's `delta` function
  reads it unchanged.

Identity stays the server's: a node id unique within one photo, the ETag a hash of the full edit. Two devices never
make the same id. **A node's content does change, though** (the server's reading of this document, 2026-12-14,
from `history.rs`): a checkpoint from the same session within 180 s rewrites the head in place (new delta, etag and
kind, same id) when it is an unforked, unlabelled, unexported, childless auto node touching the same controls, and
an amend back to the parent deletes it; past 300 nodes, `prune` squashes the oldest plain node into its only child,
which keeps its id but gets a new parent and delta; a save equal to its base seals an auto node into a save; labels
and "delete after" change or drop nodes. So a node's identity on the wire is **(id, etag, parent)**, not the id
alone, and for a node the server made, the server's copy is the truth. A node sent twice is still harmless: the
receiver compares all three before keeping it.

### 2. Pushing: every checkpoint goes up as it is made

The phone's checkpoint (four seconds after a gesture) becomes `PUT /api/assets/{key}/edit` with `{edit, base,
checkpoint, session}` — the body the web's editor already sends — over the background session, so it goes even if
the app is put away. One request, one small body, the server's fork rule applies — to become its merge rule
(below, "The owner's calls", 2026-12-15). The web editor needs no change
for this half; its own saves are already commits. The server mints the id; the phone sends whole edits and reads
`head`, `etag` and `forked` from each answer, never assuming its last id is still the head (the server may have
rewritten or pruned it). *Built 2026-12-14 for library mode, without the background session yet:
`EditorModel.saveToServer`, which reads the history back after each save.*

*A save is not dropped (built 2026-12-22, branch `edit-events`; P-45).* A save the server can't be reached for (a
lost connection, not an answer of the server's) is kept, one a photo, the newest replacing the older since each
carries the whole edit, as `{key, edit, base, checkpoint, session}` in Application Support (`pending-edit-saves.json`,
nothing of the photo but its key and the edit's JSON; Server's `PendingEditSaves`, `EditSaveQueue.swift`), and sent
again a second later, then two, four… up to a minute, then every minute while the app is in front; at once when the
app comes to the front and when the event stream connects again (`ready`). The person is told once, when the first
save is kept ("Couldn't reach your server to save… The save is kept and will be sent again"); the saves after it take
its place quietly. A new save of a photo whose save waits sends the waiting one first, so it goes from the head that
made; still unreachable, it takes its place. A retried save is answered as any save: `merged`, `forked` or `conflict`
reach the editor when the photo is open (the ConflictSheet for a conflict); a photo not open keeps the server's
answer (a fork is on the server, nothing lost). A save the server refuses once reached is let go, and said. The queue's
count is there for a line in Settings one day; no screen shows it yet.

For a photo the server doesn't hold in a folder (the phone's library photos, helper mode) the server has no sidecar
to commit into. The one addition on the server: **a device-owned history per asset key**, the same `History` type
(it is plain data, driven without a sidecar), kept **in the server's state directory, not with the uploads under
its cache**, which its compose file calls safe to delete (the server's note). The browser can open "the phone's
photos" through the device's view, and the sidecar can be made from it the day the photo lands in a folder. This is the owner's open call on where
photos go (below); until then, pushing works for photos in the server's folders (library mode).

### 3. Delivery: one resumable stream per device

`GET /api/device/events?since=<seq>` as `text/event-stream`, the SSE the server already uses for exports and the
proxy already lets through under `/api/device/`. Each event is `{ seq, kind, key, head, etag, node? }`:

- `edit`: a node on a photo the device may see, **the node inline** (a few hundred bytes), so the receiver applies
  it without a round trip; a known id with a new etag means *replaced*, not a new node, and a `dropped` list names
  ids the server pruned;
- `timeline`: a timeline's new version (its id, ETag, and the document when small);
- `job`: a job's progress, which retires the two-second polling;
- `asset`: a photo or take the device claimed, uploaded or was granted, now present or gone.

The server keeps a ring of the last few thousand events per device (hundreds of kilobytes at most), in memory, so
the cursor is `{epoch, seq}` with the epoch changing at each server start: a cursor from another epoch, or older
than the ring, is answered with a reconciliation (4) instead of a replay, never a silent gap. The server filters
each device's stream to the keys it may see (its uploads and claims; with library mode, the library). Whether the
owner's login proxy streams without buffering is to be checked. The web editor reads the same events on
`/api/events` through `EventSource`, so a save on the phone appears in an open browser tab, and a save in the
browser appears on an open photo on the phone, each within the checkpoint delay plus the network.

On the phone the stream is open while the app is in the foreground (a background `URLSession` can't hold a stream
while suspended, and there is no push). On return to the foreground the app resumes from its last `seq`; after a
long absence it reconciles. Offline is normal, as DEVICES.md says: nothing waits on the stream.

*Built for photos (2026-12-22, branch `edit-events`; the server's S-43, answered by P-45): the `edit` event as the
server sends it, without the node inline.* `GET /api/device/library/events` carries `edit {key, head, etag, at}` after
every write to a photo's history (a save, a merge, a fork, a version made current, named or cut after, a virtual copy
made, renamed or removed; `key` is `<photo>~<copy>` for a copy's); `capabilities.events.kinds` lists `edit`
(`contract/server/event-edit.json`, `capabilities.json`). `TimelineSync` hears it and hands it to the editor
(`EditorModel.hearServerEdit`), whose rule is Server's `EditRefresh.decide`, tested on Linux: not the open photo's key
(a copy's is not the photo's), or the head the phone holds already (its own save's answer, which comes with the head),
nothing; the head moved with nothing unsaved and no save on its way, the edit and history are read again
(`GET …/edit`, `…/history`) and the head's recipe shown, the view (zoom, tool) kept, as one undo step back to what was
shown, the same as a version opened from History (the owner, 2026-12-23: "an undo step, for consistency"; before
that the in-session undo started again as on opening); the head moved while a change is unsaved or a save is on its
way, only `behindServer` is set (no
screen shows it) and the next save's three-way merge puts both sides together, the answer saying `merged` or
`conflict` as before. The stream is open with the library grant alone now, timelines synced or not. Without a server
that sends `edit` events, nothing changes.

### 4. Reconciliation: have/want in one round trip

For each photo open on both sides, or after a long absence for every photo the device touched: the phone sends
what it has (`POST /api/assets/{key}/history/sync` with each node's `(id, etag, parent)`, a few kilobytes at most
for 300 nodes); the server answers with the nodes the phone lacks or holds in an older form, **the ids it has
dropped** (so the phone drops them too and never grows a pruned history back), and takes the nodes the server
lacks, in one body each way. Git's have/want, without packs: the nodes are already the smallest unit. The heads are
then compared, and what follows is the owner's rule (2026-12-15): **the server holds the master history while it
is reachable; every device pulls from it and pushes to it, and edits made apart are merged when the connection
comes back.** The merge is three-way against the common ancestor node, field by field over the dotted paths. Edits
that touch different settings merge on their own into a *merge node*. Edits that set the same setting to different
values are a *conflict*, shown to the person as a per-setting diff (base, theirs, yours) to resolve, as git does,
never resolved by a machine. This replaces "a stale save is always a fork": the server does the same merge for its
own stale-base saves, so the web and the phone behave alike. Pruning runs on the server only.

A node the phone made is taken only after the server re-derives it (the server's conditions): the parent exists,
the id is 12 lowercase hex characters unused in that photo; the delta is folded onto the parent to get the full
edit, whose etag and delta the server recomputes with its own functions and stores (never the phone's bytes), a
mismatched etag refused; the edit is validated as the `PUT` validates one; then `prune`.

### 5. Timelines as versioned documents, on the same channel

A timeline is small (an item is about a hundred bytes; a hundred-clip cut, a few kilobytes). The owner decided
(2026-12-15) that its history is the same kind as a photo's: deltas, at most 300 nodes, a node a hundred to three
hundred bytes, a whole history at most about 100 KB per timeline. What it lacks today is a version. The change: `PUT /api/video/timelines/{id}` takes `If-Match` with
the ETag it was edited from (a hash of the document, as an edit's), answers `412` with the current document when
stale, and keeps the last versions as a short history of the document (the same `History` type with the timeline's
JSON as the "edit", so a timeline can be compared and restored as a photo's edit can). A `timeline` event carries
the new version. The phone's `ProjectStore` sends each save the same way and applies incoming versions to a cut that
isn't being dragged at that moment.

A clip's grade (`grade`, `grade_from`) links to a photo edit's version; with photo histories synced, the server can
resolve `grade_from` to that edit's head at export, and the phone's "graded as it came" reads the same on both.

If two people cut one timeline at once, whole-document versions fork too often. The next step then is the one-server
plan's "operations" (ONE-SERVER.md step 9: the timeline's model and operations as the phone reads them): a log of
small operations (place, trim, move, grade) that both sides apply, which merge well for independent items. It is
listed as a later step, not needed for one person on two devices.

### 6. What it costs

| Thing | Size |
|---|---|
| One commit (a slider moved), on the wire and at rest | ~100–300 B |
| A whole recipe (the root, or the phone's cached head) | ~1.5 KB |
| A photo's whole history at the 300-node limit | ≤ 100 KB |
| The phone's `EditStore` today, at the limit (whole recipes) | ~450 KB |
| A device's event ring (a few thousand events) | < 1 MB |
| A timeline version (a hundred clips) | ~10 KB |
| Image data moved for an edit | none |

### 7. Flexibility

- A delta is dotted paths over JSON: a module's new field passes through both sides untouched; the server's
  "fields this build can't render" rule holds on the phone too (the edit shown as missing, with the panel).
- Event kinds are open; a client ignores kinds it doesn't know. `GET /api/device/capabilities` lists `sync`, and
  the app offers it only then (the rule for every server feature).
- Virtual copies are heads in the same tree; they sync as nodes and a `copies` list, nothing new.
- A second phone, or the browser on two machines, are more devices with their own cursors and sessions; the fork
  rule covers them.

### 8. Security

Only keys the device holds (uploaded, claimed with the nonce challenge, or granted in library mode) appear in its
stream, as DEVICES.md's proof-of-possession rule demands. The device token guards the stream as it guards every
route; the stream carries edits, never files.

## Alternatives weighed

- **A CRDT library** (Automerge is MIT, licence-wise fine). It solves concurrent edits to one document by merging
  fields; our histories are trees of immutable commits where a concurrent save is meant to be a branch the person
  sees, not a silent merge. A CRDT would add a large dependency (and a Swift binding) for a rule the server already
  has in forty lines. Not now; the operation log (5) is the lighter answer if timelines need merging.
- **WebSocket** in place of SSE: two-way, but uploads already go by HTTP, the proxy and the server already do SSE, and
  one-way delivery plus HTTP requests is simpler to resume. SSE.
- **Polling** every open photo: wasteful and never quite live; the stream replaces the job polling too.
- **iCloud or CloudKit** for the phone's edits: a third-party service between the phone and the owner's server, which
  the design rules exclude.
- **Push notifications** to wake the phone: excluded (the server holds no APNs key); resuming on return is enough.
- **Whole-recipe nodes on the wire** (what the phone stores today): ten times the bytes for the same information and
  a delta function the server would have to compute anyway. The phone computes it once.

## Steps, feature-first

| # | Step | Done when |
|---|---|---|
| 1 | **Deltas on the phone.** `delta`/`apply` in plain Swift equal to `history.rs`; `EditStore` stores nodes as deltas with the head cached; the wire form is the server's `Node` | the server's delta cases pass on Linux; a photo's store is a tenth of its size; nothing changes on screen |
| 2 | **Push** (*the phone's half built 2026-12-14, library mode; a save never dropped since 2026-12-22: kept in Application Support, one a photo, and sent again after 1, 2, 4… up to 60 s, then every minute in front, at once on coming to the front and when the stream connects — section 2; the background session still to come*). Each checkpoint is a `PUT …/edit` with `base`, `checkpoint`, `session`, for photos the server holds (library mode's grant, DEVICES.md step 4) | a photo edited on the phone shows its new version in the browser on reload, and a stale save is a fork there; a save made with the server out of reach lands when it is back |
| 3 | **The phone's photos and footage on the server**, where the owner decided (2026-12-15, below): Immich's library, a chosen folder, or limited server storage; capabilities report the space left and the limit, shown on the phone's upload screen (`TakesView`) | the phone's own photos have a history on the server that the browser can open; the upload screen shows the space left |
| 4 | **The stream.** `/api/device/events` with `since`; the web's `/api/events` and `EventSource`; jobs on it instead of polling. *Photos' `edit` events heard since 2026-12-22 (section 3): the open photo is read again when its head moves and nothing is unsaved here* | a save in the browser appears on the open photo on the phone within seconds, and the other way |
| 5 | **Reconciliation.** have/want per photo by `(id, etag, parent)`, dropped ids answered, phone-made nodes re-derived by the server; the long-absence path | a phone off for a day comes back with every version from both sides, in one request per photo touched |
| 6 | **Timelines** with `If-Match` and `412` (new on the server, for the web's `PUT` too), versions and the `timeline` event; `ProjectStore` speaks it | a cut moved on the phone shows in the browser's timeline page live; a stale save forks |
| 7 | **Merging**, the owner's rule (2026-12-15): three-way, field by field, on the server for photos and timelines; merge nodes; conflicts shown per setting (base, theirs, yours) on the phone and the web. *The phone's half is built (2026-12-15, `ConflictSheet`, `EditorModel.resolveConflict`) against the server's settled answer: a save's state with `merged {node, from}` or `conflict {base, theirs, yours, settings[{path, base, theirs, yours}]}`, resolved by a `PUT` with `base: theirs`, `resolves: yours`; the server's half is its next piece* | edits made apart on different settings merge on their own; the same setting changed both ways is shown as a diff to resolve |

Steps 1 and 2 are the phone's alone and need only what the server has today. Step 3 waits on the owner. Steps 4 to 6
are both sides, each a pull request on the server (`devices` module) and one here.

## The owner's calls

*Decided 2026-12-15, in the home server's chat, relayed here by the Mac's channel session.*

- **Where the phone's photos and footage live on the server.** With Immich: in the person's Immich library, under
  its upload path and storage template; the phone needs no Immich token, since a paired device already holds its
  person's Immich API key, sealed, so the server uploads on its behalf (as intake does for photos) and opens the file
  from where Immich filed it. Without Immich: a folder chosen at install (a compose field, mounted or a Docker
  volume); if none is set, the phone's media goes into server storage with a size limit set at install, holding only
  the working files, and uploads are refused once it is full. The space left shows somewhere obvious: the phone's
  upload screen, and the web's Videos and Settings. Capabilities report the space left and the limit.
- **Timeline history:** the same kind as a photo's (section 5).
- **Sync and merging:** the server holds the master history while reachable; devices pull and push; offline edits
  merge on return, three-way and field by field, into merge nodes; a conflict is a per-setting diff for the person
  (section 4). This replaces "a stale save is always a fork", on the web too. have/want stays the transport.
- **The stream on the web too:** follows from the master-history rule (every device pulls from the server).

What the phone builds from this, in order: the upload screen's space left (from capabilities, step 3); the merge
rule in `saveToServer` once the server answers a save with a merge or a conflict (the notice becomes a per-setting
diff screen, step 7); timeline versions (step 6).
