// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The history tree's rules (Tonalité's), and the store: plain Swift, so these run on Linux too.

import ColorScience
import Cut
import Develop
import Foundation
import History
import Testing

@Suite("History")
struct HistoryTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func recipe(exposure: Double = 0, whites: Double = 0, temperature: Double? = nil) -> EditRecipe {
        var r = EditRecipe()
        r.exposure = exposure
        r.whites = whites
        if let temperature { r.whiteBalance = WhiteBalance(temperature: temperature, tint: 0) }
        return r
    }

    @Test("A new history is the original; an edit Photos held becomes its child")
    func begin() {
        #expect(History().nodes.count == 1 && History().head == History.original)
        let h = History(current: recipe(exposure: 1), now: t0)
        #expect(h.nodes.count == 2 && h.headNode.kind == .imported && h.headNode.parent == History.original)
    }

    @Test("Checkpoints on the same setting fold into one step; another setting starts the next")
    func folding() {
        var h = History(now: t0)
        #expect(h.commit(recipe(exposure: 0.3), base: h.head, checkpoint: true, session: "s", now: t0) == .added(forked: false))
        #expect(h.commit(recipe(exposure: 0.6), base: h.head, checkpoint: true, session: "s", now: t0 + 10) == .amended)
        // Exposure again, with Whites nudged in the same pause: still the same step.
        #expect(h.commit(recipe(exposure: 0.7, whites: 5), base: h.head, checkpoint: true, session: "s", now: t0 + 20) == .amended)
        #expect(h.nodes.count == 2)
        // Only white balance: a new step.
        let wb = recipe(exposure: 0.7, whites: 5, temperature: 4000)
        #expect(h.commit(wb, base: h.head, checkpoint: true, session: "s", now: t0 + 30) == .added(forked: false))
        #expect(h.nodes.count == 3)
        // Temperature then tint: one white balance.
        var tint = wb
        tint.whiteBalance?.tint = 10
        #expect(h.commit(tint, base: h.head, checkpoint: true, session: "s", now: t0 + 40) == .amended)
    }

    @Test("A step stops folding after three minutes, for another session, a label, or a save")
    func sealing() {
        var h = History(now: t0)
        h.commit(recipe(exposure: 0.3), base: h.head, checkpoint: true, session: "s", now: t0)
        #expect(h.commit(recipe(exposure: 0.4), base: h.head, checkpoint: true, session: "s", now: t0 + 181) == .added(forked: false))
        #expect(h.commit(recipe(exposure: 0.5), base: h.head, checkpoint: true, session: "other", now: t0 + 182) == .added(forked: false))
        h.setLabel(h.head, "  Warm  ")
        #expect(h.headNode.label == "Warm")
        #expect(h.commit(recipe(exposure: 0.6), base: h.head, checkpoint: true, session: "other", now: t0 + 183) == .added(forked: false))
        h.commit(recipe(exposure: 0.6), base: h.head, checkpoint: false, session: "other", now: t0 + 184)
        #expect(h.headNode.kind == .save)
        #expect(h.commit(recipe(exposure: 0.7), base: h.head, checkpoint: true, session: "other", now: t0 + 185) == .added(forked: false))
    }

    @Test("Folding back to where the step began removes the step")
    func undone() {
        var h = History(now: t0)
        h.commit(recipe(exposure: 0.3), base: h.head, checkpoint: true, session: "s", now: t0)
        #expect(h.commit(recipe(), base: h.head, checkpoint: true, session: "s", now: t0 + 5) == .undone)
        #expect(h.nodes.count == 1 && h.head == History.original)
    }

    @Test("Saving from an older version branches; checkout and delete-after")
    func branches() {
        var h = History(now: t0)
        h.commit(recipe(exposure: 1), base: h.head, checkpoint: false, session: "s", now: t0)
        let first = h.head
        h.commit(recipe(exposure: 1, whites: 20), base: h.head, checkpoint: false, session: "s", now: t0 + 1)
        let second = h.head
        #expect(h.checkout(first) == recipe(exposure: 1))
        #expect(h.commit(recipe(exposure: 1, whites: -20), base: first, checkpoint: false, session: "s", now: t0 + 2)
            == .added(forked: false))
        #expect(h.children(of: first).count == 2)
        // Checked out elsewhere, then saving from a stale base: a fork.
        h.checkout(second)
        #expect(h.commit(recipe(exposure: 2), base: first, checkpoint: false, session: "s", now: t0 + 3) == .added(forked: true))
        h.setLabel(second, "Keep")
        let deleted = h.deleteAfter(first)
        #expect(deleted.count == 3 && deleted.labels == ["Keep"])
        #expect(h.head == first && h.nodes.count == 2)
        #expect(h.deleteAfter(History.original).count == 1 && h.nodes.count == 1)
    }

    @Test("Past 300 nodes the oldest plain steps are squashed; the original, labels and exports stay")
    func prune() {
        var h = History(now: t0)
        h.commit(recipe(exposure: 0.01), base: h.head, checkpoint: false, session: "s", now: t0)
        h.setLabel(h.head, "First")
        h.commit(recipe(exposure: 0.02), base: h.head, checkpoint: false, session: "s", now: t0)
        h.markExported()
        let exported = h.head
        for i in 3...400 {
            h.commit(recipe(exposure: Double(i) / 100), base: h.head, checkpoint: false, session: "s", now: t0 + Double(i))
        }
        #expect(h.nodes.count == History.maxNodes)
        #expect(h.node(History.original) != nil && h.nodes.contains { $0.label == "First" } && h.node(exported) != nil)
        #expect(h.headNode.recipe.exposure == 4)
        // Still a tree: every parent exists and comes before its child.
        for (i, n) in h.nodes.enumerated() where n.parent != nil {
            #expect(h.nodes[..<i].contains { $0.id == n.parent })
        }
    }

    @Test("Summaries name what a step changed")
    func summary() {
        #expect(Setting.summary(from: EditRecipe(), to: recipe(exposure: 0.3, whites: -12)) == "Exposure +0.30 EV · Whites −12")
        var presence = EditRecipe()
        presence.presence = Presence(clarity: 25, dehaze: -5)
        #expect(Setting.summary(from: EditRecipe(), to: presence) == "Clarity +25 · Dehaze −5")
        var many = recipe(exposure: 1, whites: 1)
        many.contrast = 5
        many.saturation = 10
        #expect(Setting.summary(from: EditRecipe(), to: many) == "Exposure +1.00 EV · Contrast +5 · Whites +1 · 1 more")
        #expect(Setting.summary(from: many, to: many) == "No changes")
        var primaries = EditRecipe()
        primaries.primaries = Primaries(redHue: 12, blueSaturation: -30)
        #expect(Setting.summary(from: EditRecipe(), to: primaries) == "Red hue +12 · Blue strength −30")
        // Lens blur and haze by distance, in the web's words (edit-view.ts `describeChanges`).
        var blurred = EditRecipe()
        blurred.lensBlur = LensBlur(amount: 40, focus: 100, range: 10)
        #expect(Setting.summary(from: EditRecipe(), to: blurred) == "Lens blur 40")
        #expect(Setting.summary(from: blurred, to: EditRecipe()) == "No lens blur")
        var refocused = blurred
        refocused.lensBlur = LensBlur(amount: 60, focus: 35, range: 20)
        refocused.haze = -25
        #expect(Setting.summary(from: blurred, to: refocused, limit: 4) == "Lens blur 60 · Focus distance 35 · Depth of field 20 · Haze −25")
        #expect(Setting.changed(from: blurred, to: refocused) == ["lensBlur", "lensBlur.focus", "lensBlur.range", "haze"])
        var off = EditRecipe()
        off.cameraToneMap = false
        #expect(Setting.summary(from: EditRecipe(), to: off) == "ProRAW tone map off")
        var profiled = EditRecipe()
        profiled.cameraProfile = EditRecipe.fileProfile
        #expect(Setting.summary(from: EditRecipe(), to: profiled) == "The file’s camera profile")
        #expect(Setting.summary(from: profiled, to: EditRecipe()) == "Camera matrix")
        var stocked = EditRecipe()
        stocked.film = Film()
        var slide = stocked
        slide.film?.stock = "a-slide"
        slide.film?.light = "tungsten"
        #expect(Setting.summary(from: stocked, to: slide) == "Stock a-slide · Tungsten light")
        #expect(Setting.summary(from: slide, to: stocked) == "No stock · Daylight")
        var film = EditRecipe()
        film.film = Film()
        #expect(Setting.summary(from: EditRecipe(), to: film) == "Colour film")
        var less = film
        less.film?.amount = 60
        #expect(Setting.summary(from: film, to: less) == "Film 60 %")
        #expect(Setting.summary(from: less, to: EditRecipe()) == "No film rendering")
        // Black and white and grain, in Tonalité's words.
        var mono = EditRecipe()
        mono.monochrome = Monochrome()
        #expect(Setting.summary(from: EditRecipe(), to: mono) == "Black and white")
        var red = mono
        red.monochrome = Monochrome(film: "orthochromatic", filter: "red")
        red.monochrome?.development = 1
        red.monochrome?.process = "cyanotype"
        #expect(Setting.summary(from: mono, to: red, limit: 4)
            == "Orthochromatic · Development N+1.0 · Print cyanotype · Red filter")
        var back = red
        back.monochrome?.process = ""
        #expect(Setting.summary(from: red, to: back) == "Print silver gelatin")
        var grain = EditRecipe()
        grain.grain = Grain(amount: 40, size: 0)
        #expect(Setting.summary(from: EditRecipe(), to: grain) == "Grain 40 · Grain size 5 µm")
        // Crop and straighten, in the crop tool's words (the web's `describeGeometry`): one setting.
        var straight = EditRecipe()
        straight.geometry = Geometry()
        straight.geometry?.angle = 2.5
        straight.geometry?.crop = Crop(left: 0.05, top: 0.05, right: 0.95, bottom: 0.95)
        #expect(Setting.summary(from: EditRecipe(), to: straight) == "Straightened +2.5°")
        var cropped = EditRecipe()
        cropped.geometry = Geometry()
        cropped.geometry?.crop = Crop(left: 0.2, top: 0, right: 1, bottom: 1)
        #expect(Setting.summary(from: EditRecipe(), to: cropped) == "Cropped")
        var turned = cropped
        turned.geometry?.rotate = 1
        turned.geometry?.flip = true
        turned.geometry?.vertical = -10
        #expect(Setting.summary(from: cropped, to: turned, limit: 4) == "Turned")
        #expect(Setting.changed(from: cropped, to: turned) == ["geometry"])
        #expect(Setting.summary(from: turned, to: EditRecipe()) == "Crop and straighten reset")
        // A frame placed in a panorama's view, sized, curved and taken away.
        let around = Surround(projection: .sphere, left: -2, top: -1, right: 2, bottom: 1)
        var framed = EditRecipe(), wider = EditRecipe(), curved = EditRecipe()
        framed.geometry = Geometry().with(pane: Pane(around: around, yaw: 0, across: 70, top: 20, bottom: -15))
        wider.geometry = Geometry().with(pane: Pane(around: around, yaw: 5, across: 80, top: 20, bottom: -15))
        curved.geometry = Geometry().with(pane: Pane(around: around, yaw: 5, across: 80, top: 20, bottom: -15, arc: 40))
        #expect(Setting.summary(from: cropped, to: framed) == "Cropped with a frame in the view")
        #expect(Setting.summary(from: framed, to: wider) == "Frame changed")
        #expect(Setting.summary(from: wider, to: curved) == "Arc +40" && Setting.summary(from: curved, to: wider) == "Arc automatic")
        var flat = curved
        flat.geometry?.pane?.arc = 0
        #expect(Setting.summary(from: curved, to: flat) == "Frame flat")
        flat.geometry?.pane?.arc = 100
        #expect(Setting.summary(from: curved, to: flat) == "Frame curved")
        #expect(Setting.summary(from: framed, to: cropped) == "Frame removed")
        #expect(Setting.summary(from: framed, to: EditRecipe()) == "Crop and straighten reset")
    }

    @Test("A mask layer's curve, mixer, detail and edge in the web's words")
    func maskLayerWords() {
        var before = EditRecipe()
        before.masks = [MaskLayer.new(.linear)]
        // One step is one control: the summary names a setting once.
        func step(_ change: (inout MaskLayer) -> Void) -> String {
            let from = before
            change(&before.masks[0])
            return Setting.summary(from: from, to: before)
        }
        #expect(step { $0.highlights = -40 } == "Gradient highlights −40")
        #expect(step { $0.shadows = 25 } == "Gradient shadows +25")
        #expect(step { $0.sharpness = 30 } == "Gradient sharpness +30")
        #expect(step { $0.noise = -20 } == "Gradient noise reduction −20")
        // Highlights and Shadows have their own words: only a point of the curve's own is "curve edited".
        #expect(step { $0.curve.append(CurvePoint(0.5, 0.6)) } == "Gradient curve edited")
        #expect(step { $0.mixer.bands[2].saturation = 40 } == "Gradient colour mixer")
        // An edge: a first one has a width (and the default softness); none again is width 0.
        #expect(step { $0.edge = MaskEdge(width: 35) } == "Gradient edge width 35")
        #expect(step { $0.edge?.feather = 40 } == "Gradient edge feather 40 %")
        #expect(step { $0.edge?.shift = -25 } == "Gradient edge shift 25 in")
        #expect(step { $0.edge?.shift = 10 } == "Gradient edge shift 10 out")
        // A depth layer's band, by its sliders' names.
        var depth = EditRecipe()
        depth.masks = [MaskLayer(mask: "depth")]
        var banded = depth
        banded.masks[0].range = MaskRange(from: 50, to: 100, feather: 15)
        #expect(Setting.summary(from: depth, to: banded) == "Depth far edge 50")
        // A person's own mask, as the web names it (`maskLabel`): "Person 2".
        var person = EditRecipe()
        person.masks = [MaskLayer(mask: "person-2")]
        var brighter = person
        brighter.masks[0].exposure = 0.5
        #expect(Setting.summary(from: person, to: brighter) == "Person 2 exposure +0.50 EV")
        #expect(Setting.changed(from: EditRecipe(), to: before) == ["masks"])
    }

    @Test("Sections are described as the web describes them")
    func describe() {
        #expect(EditSection.describe([]) == "nothing")
        #expect(EditSection.describe([.light]) == "Light")
        #expect(EditSection.describe([.curve, .wb, .light]) == "White balance, Light and Curve")
    }

    @Test("Sections between them cover the whole recipe but its spots")
    func sections() {
        var source = recipe(exposure: 1, whites: 3, temperature: 4000)
        source.curve = [CurvePoint(0, 0), CurvePoint(0.5, 0.6), CurvePoint(1, 1)]
        source.perChannel = 80
        source.mixer.bands[2].hue = 10
        source.primaries = Primaries(greenHue: -15)
        source.grading.balance = 20
        source.cameraToneMap = false
        source.film = Film(amount: 60, interlayer: 20)
        source.monochrome = Monochrome(film: "orthochromatic", filter: "green")
        source.grain = Grain(amount: 30, size: 70)
        source.geometry = Geometry()
        source.geometry?.angle = 3
        var target = EditRecipe()
        source.lut = LookLut(id: "0123456789abcdef", name: "Warm", space: .rec709)
        source.negative = Negative(base: [0.5, 0.3, 0.2], gamma: 1)
        source.process = 1
        source.masks = [MaskLayer.new(.brush)]
        source.spots = [Spot()]
        source.lensBlur = LensBlur(amount: 40, focus: 70, range: 20)
        source.haze = -15
        EditSection.take(EditSection.allCases, from: source, into: &target)
        // Everything but the retouch's spots, which belong to the photo they were made on.
        target.spots = source.spots
        #expect(target == source)
        var light = EditRecipe()
        EditSection.light.take(from: source, into: &light)
        #expect(light.exposure == 1 && light.whiteBalance == nil && light.perChannel == 50 && light.curve == CurvePoint.identity)
        var look = EditRecipe()
        EditSection.take(EditSection.look, from: source, into: &look)
        #expect(look.geometry == nil && look.masks.isEmpty && look.lut == nil && look.negative == source.negative)
        #expect(look.lensBlur == nil && look.haze == 0)
    }

    @Test("A file that asks for a crop opens cropped: its first version on this phone, unsaved on a server")
    func startingCrop() {
        let crop = Crop(left: 0.1, top: 0.05, right: 0.9, bottom: 0.95)
        // On this phone, opened for the first time: the original stays all of the picture, its child is cropped.
        var edit = PhotoEdit(history: History(now: t0))
        edit.start(cropped: crop, session: "s", now: t0)
        #expect(edit.history.nodes.count == 2 && edit.history.headNode.parent == History.original)
        #expect(edit.current.geometry?.crop == crop && edit.current.geometry?.isIdentity == false)
        #expect(edit.history.node(History.original)?.recipe == EditRecipe())
        // The crop tool's Reset is a version of its own, even at once: opened again, nothing is cropped anew.
        var reset = edit.current
        reset.geometry = Geometry.kept(nil, fileAsksForACrop: true)
        #expect(edit.history.commit(reset, base: edit.history.head, checkpoint: true, session: "s", now: t0 + 5) == .added(forked: false))
        let was = edit
        edit.start(cropped: crop, session: "t", now: t0 + 200)
        #expect(edit == was && edit.current.geometry == Geometry() && edit.history.nodes.count == 3)
        // Opened before (a version, or a draft): left as it is. No crop asked, or all of the picture: nothing.
        var edited = PhotoEdit(history: History(current: recipe(exposure: 1), now: t0))
        edited.start(cropped: crop, session: "s", now: t0)
        #expect(edited.current == recipe(exposure: 1))
        var drafted = PhotoEdit(history: History(now: t0), draft: .init(recipe: recipe(exposure: 2), base: History.original, saved: t0))
        drafted.start(cropped: crop, session: "s", now: t0)
        #expect(drafted.history.nodes.count == 1 && drafted.current == recipe(exposure: 2))
        var none = PhotoEdit(history: History(now: t0))
        none.start(cropped: nil, session: "s", now: t0)
        none.start(cropped: Crop(), session: "s", now: t0)
        none.start(cropped: Crop(left: 0.6, top: 0, right: 0.4, bottom: 1), session: "s", now: t0)
        #expect(none.history.nodes.count == 1)
        // On a server: shown cropped while its history is at the original, and nothing added to the history.
        let server = PhotoEdit(history: History(now: t0))
        #expect(server.opening(cropped: crop).geometry?.crop == crop && server.history.nodes.count == 1)
        #expect(server.opening(cropped: nil) == EditRecipe())
        #expect(edited.opening(cropped: crop) == recipe(exposure: 1), "edited there already: as it was left")
    }

    @Test("The store keeps a history and a draft, and opens the draft only on its own version")
    func store() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = EditStore(directory: dir)
        var h = History(now: t0)
        h.commit(recipe(exposure: 1), base: h.head, checkpoint: false, session: "s", now: t0)
        var edit = PhotoEdit(history: h, draft: .init(recipe: recipe(exposure: 2), base: h.head, saved: t0))
        try store.save(edit, for: "ABC/L0/001")
        #expect(store.url(for: "ABC/L0/001").lastPathComponent == "ABC_L0_001.json")
        let back = try #require(try store.load("ABC/L0/001"))
        #expect(back == edit && back.current == recipe(exposure: 2))
        edit.draft?.base = History.original
        #expect(edit.current == recipe(exposure: 1))
        try store.remove("ABC/L0/001")
        #expect(try store.load("ABC/L0/001") == nil)
    }

    @Test("A photo's virtual copies are kept with its edit, each copy's edit under its own key")
    func virtualCopies() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-copies-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = EditStore(directory: dir)
        var main = PhotoEdit(history: History(current: recipe(exposure: 1), now: t0))
        let copy = PhotoEdit.VirtualCopy(id: "c1", name: "Copy 1")
        main.copies = [copy]
        try store.save(main, for: "ABC/L0/001")
        try store.save(PhotoEdit(history: History(current: recipe(exposure: -1), now: t0)), for: PhotoEdit.copyKey("ABC/L0/001", "c1"))
        #expect(try store.load("ABC/L0/001")?.copies == [copy])
        #expect(try store.load(PhotoEdit.copyKey("ABC/L0/001", "c1"))?.current == recipe(exposure: -1))
        // An edit kept before copies existed reads with none.
        let old = try JSONEncoder().encode(PhotoEdit(history: History(current: EditRecipe(), now: t0)))
        var tree = try JSONSerialization.jsonObject(with: old) as! [String: Any]
        tree["copies"] = nil
        let back = try JSONDecoder().decode(PhotoEdit.self, from: JSONSerialization.data(withJSONObject: tree))
        #expect(back.copies.isEmpty)
    }
}

/// The server's masks arrive as a branch from the original (the owner, 2026-12-18): a step for the masks, then the
/// steps of the version open when they were asked for, each made again with them; the branch they were asked from
/// stays as it was.
@Test func theServersMasksBranchFromTheOriginalAndRepeatTheSteps() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var h = History(now: t0)
    var a = EditRecipe(); a.exposure = 0.5
    var b = a; b.contrast = 20
    h.commit(a, base: h.head, checkpoint: false, session: nil, now: t0.addingTimeInterval(10))
    h.commit(b, base: h.head, checkpoint: false, session: nil, now: t0.addingTimeInterval(400))
    let asked = h.head
    let before = h.nodes
    let head = h.branch(from: asked, label: "Your server's masks", now: t0.addingTimeInterval(800)) {
        var r = $0; r.masksFrom = "server"; return r
    }
    #expect(head == h.head)
    // What was there is untouched.
    #expect(Array(h.nodes.prefix(before.count)) == before)
    let added = Array(h.nodes.dropFirst(before.count))
    #expect(added.count == 3)
    #expect(added[0].parent == History.original && added[0].label == "Your server's masks")
    #expect(added.map(\.recipe.masksFrom) == ["server", "server", "server"])
    #expect(added[1].recipe.exposure == 0.5 && added[1].recipe.contrast == a.contrast)
    #expect(added[2].recipe == { var r = b; r.masksFrom = "server"; return r }())
    #expect(added[2].parent == added[1].id && added[1].parent == added[0].id)
    #expect(Setting.summary(from: EditRecipe(), to: added[0].recipe) == "Your server's masks")
    // From the original itself: the masks' step alone.
    var plain = History(now: t0)
    plain.branch(from: History.original, label: "Your server's masks") { var r = $0; r.masksFrom = "server"; return r }
    #expect(plain.nodes.count == 2 && plain.headNode.recipe.masksFrom == "server")
    #expect(h.branch(from: "nowhere", label: "x") { $0 } == nil)
}

@Test func aRecipeKeepsWhoseMasksItUses() throws {
    var r = EditRecipe(); r.masksFrom = "server"
    #expect(try EditRecipe.decoded(r.encoded()).masksFrom == "server")
    // A recipe stored before the field: the phone's own.
    #expect(try EditRecipe.decoded(EditRecipe().encoded()).masksFrom == nil)
    #expect(!String(decoding: try EditRecipe().encoded(), as: UTF8.self).contains("masksFrom"))
}

/// A film's grade opened on any of its frames (the owner, 2026-12-26: "it still opens a new photo with an empty editor
/// history"): the history goes on from the settings the clip has.
@Suite("A grade's history") struct GradeHistoryTests {
    private func recipe(_ ev: Double) -> EditRecipe {
        var r = EditRecipe()
        r.exposure = ev
        return r
    }

    @Test("Where the settings are the history's own, nothing is added") func same() {
        var e = PhotoEdit(history: History(current: recipe(1)))
        let before = e
        e.goOn(from: recipe(1))
        #expect(e == before)
        // A change not yet a version counts as where the history stands.
        e.draft = .init(recipe: recipe(2), base: e.history.head, saved: Date())
        let drafted = e
        e.goOn(from: recipe(2))
        #expect(e == drafted)
    }

    @Test("Settings changed elsewhere are the next version, and what was here stays before them") func elsewhere() {
        var e = PhotoEdit(history: History(current: recipe(1)))
        e.draft = .init(recipe: recipe(2), base: e.history.head, saved: Date())
        e.goOn(from: recipe(3))
        #expect(e.current == recipe(3) && e.draft == nil)
        #expect(e.history.nodes.map(\.recipe.exposure) == [0, 1, 2, 3], "a version was lost")
    }

    @Test("Settings taken back to a version it has make that one current") func undone() {
        var e = PhotoEdit(history: History(current: recipe(1)))
        e.history.commit(recipe(2), base: e.history.head, checkpoint: false, session: nil)
        e.goOn(from: recipe(1))
        #expect(e.current == recipe(1) && e.history.nodes.count == 3)
        e.goOn(from: EditRecipe())
        #expect(e.current == EditRecipe() && e.history.head == History.original && e.history.nodes.count == 3)
    }
}

@Test func aTimelinesVersionsAreRewrittenInPlace() {
    var p = Project.create(name: "T")
    p.add(key: "a", duration: 4)
    var h = VersionTree(original: Project.create(name: "T"), current: p)
    p.add(key: "a", duration: 2)
    h.commit(p, base: h.head, checkpoint: false, session: nil)
    let (head, count) = (h.head, h.nodes.count)
    h.rewrite { var q = $0; q.keepGrades(of: "a", as: nil); return q }
    #expect(h.head == head && h.nodes.count == count)
    #expect(h.nodes.map { $0.recipe.items.filter { $0.grade != nil }.count } == [0, 1, 2])
}
